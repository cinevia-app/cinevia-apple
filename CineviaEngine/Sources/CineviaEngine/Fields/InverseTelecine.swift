import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Common shape of the secondary video paths (smoothing, inverse telecine): compressed frames in, uncompressed frames
/// with their own times out. The feeder addresses both the same way.
public protocol SecondaryVideoPath: AnyObject, Sendable {
    var onOutput: (@Sendable () -> Void)? { get set }
    var isReadyForMoreMediaData: Bool { get }
    var isDrained: Bool { get }
    func submit(_ sb: CMSampleBuffer)
    func finish()
    func dequeue() -> CMSampleBuffer?
    /// PTS of the next output frame without dequeuing it; nil: none ready or the path does not report it (no preroll limit)
    var nextPTS: CMTime? { get }
    /// The path is still being set up (`ConverterPromise`): no preroll, even if the feeder's queue is full
    var isAwaitingSetup: Bool { get }
    /// Preroll at the renderer in seconds (only with `nextPTS`); the converter computes it from the frame size (Engine 33)
    var prerollS: Double { get }
}

public extension SecondaryVideoPath {
    var nextPTS: CMTime? { nil }
    var isAwaitingSetup: Bool { false }
    var prerollS: Double { Feeder.converterPrerollS }
}

extension FrameRateConverter: SecondaryVideoPath {}

/// Hard telecine as 24p (see `Telecine`): own VTDecompressionSession (8 bit 4:2:0), frames sorted by PTS, per frame
/// field matching with predecessor and successor, one duplicate frame removed per five frames, output on the 24p grid
/// from the first frame of the cycle. When not locked in (video, still image at the start, cut) the frames pass through
/// unchanged with their times.
public final class InverseTelecine: SecondaryVideoPath, @unchecked Sendable {
    public struct Stats: Sendable, Codable, Equatable {
        public var submitted = 0
        public var decoded = 0
        public var decoderErrors = 0
        public var matched = 0
        /// Frames with the bottom field of a neighbor (previous or next)
        public var wovenPrevious = 0
        public var wovenNext = 0
        public var omitted = 0
        public var emitted = 0
        public var cycles = 0
        public var telecineCycles = 0
        public var isLockedIn = false
        public var msPerFrame = 0.0
        public var lastError: String?
    }

    public let format: VideoFormat
    public static let filmDuration = CMTime(value: 1001, timescale: 24000)
    public static let videoDuration = CMTime(value: 1001, timescale: 30000)
    static let sortDepth = 4
    static let maxOutput = 12
    static let maxDecodesInFlight = 8

    private let session: VTDecompressionSession
    private let lock = NSLock()
    private let work = DispatchQueue(label: "engine.telecine", qos: .userInitiated)
    private var stat = Stats()
    private var generation = 0
    private var decodesInProgress = 0
    private var inputEnded = false
    private var output: [CMSampleBuffer] = []
    private var _onOutput: (@Sendable () -> Void)?
    private var msSum = 0.0

    // Only on `work`
    private struct Frame { let buffer: CVPixelBuffer; let pts: CMTime }
    private struct Matched { let up: CVPixelBuffer; let down: CVPixelBuffer; let pts: CMTime; let difference: Int; let comb: Bool }
    private var sortBuffer: [Frame] = []
    private var window: [Frame] = []
    private var startProcessed = false
    private var previousPTS = CMTime.invalid
    private var cycle: [Matched] = []
    private var last: (up: CVPixelBuffer, down: CVPixelBuffer)?
    private var detection = Telecine.Detection()
    private var pool: CVPixelBufferPool?
    private var formatDesc: CMVideoFormatDescription?

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set { lock.withLock { _onOutput = newValue } }
    }

    /// Only meant for MPEG-2 at 29.97 fps; does not check that itself.
    public init(format: VideoFormat) throws {
        self.format = format
        let attribute: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
        ]
        var s: VTDecompressionSession?
        let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format.formatDescription,
                                              decoderSpecification: nil, imageBufferAttributes: attribute as CFDictionary,
                                              outputCallback: nil, decompressionSessionOut: &s)
        guard st == noErr, let s else { throw SmoothingError.decoder(st) }
        session = s
    }

    deinit { invalidate() }

    public func invalidate() {
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        VTDecompressionSessionInvalidate(session)
    }

    public var statsSnapshot: Stats {
        lock.withLock {
            var s = stat
            s.msPerFrame = stat.matched > 0 ? msSum / Double(stat.matched) : 0
            return s
        }
    }

    public var isReadyForMoreMediaData: Bool {
        lock.withLock { !inputEnded && decodesInProgress < Self.maxDecodesInFlight && output.count < Self.maxOutput }
    }

    public var isDrained: Bool {
        lock.withLock { inputEnded && output.isEmpty && decodesInProgress == 0 }
    }

    /// Seeking: discard everything; the detection locks in again (two cycles, about a third of a second at 29.97).
    public func reset() {
        lock.withLock {
            generation += 1
            decodesInProgress = 0
            output.removeAll()
            inputEnded = false
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        work.sync {
            sortBuffer.removeAll(); window.removeAll(); cycle.removeAll(); last = nil
            startProcessed = false; previousPTS = .invalid
            detection.reset()
            lock.withLock { stat.isLockedIn = false }
        }
    }

    // MARK: - Input

    public func submit(_ sb: CMSampleBuffer) {
        let hidden = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?
            .first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
        let gen = lock.withLock { decodesInProgress += 1; stat.submitted += 1; return generation }
        var info = VTDecodeInfoFlags()
        let st = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression],
                                                   infoFlagsOut: &info) { [weak self] status, _, image, pts, _ in
            self?.decoded(gen: gen, status: status, image: image, pts: pts, hidden: hidden)
        }
        if st != noErr {
            lock.withLock { decodesInProgress = max(0, decodesInProgress - 1); stat.decoderErrors += 1; stat.lastError = "DecodeFrame \(st)" }
        }
    }

    public func finish() {
        VTDecompressionSessionFinishDelayedFrames(session)
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        work.sync {
            while !sortBuffer.isEmpty { next(sortBuffer.removeFirst()) }
            if window.count >= 2 {
                process(before: window[window.count - 2], frame: window[window.count - 1], after: nil)
            } else if window.count == 1, !startProcessed {
                process(before: nil, frame: window[0], after: nil)
            }
            window.removeAll()
            // Incomplete cycle: unchanged with the source times
            for a in cycle { give(a.up, down: a.up, pts: a.pts, duration: Self.videoDuration) }
            cycle.removeAll()
        }
        let cb = lock.withLock { () -> (@Sendable () -> Void)? in inputEnded = true; return _onOutput }
        cb?()
    }

    private func decoded(gen: Int, status: OSStatus, image: CVImageBuffer?, pts: CMTime, hidden: Bool) {
        let applies = lock.withLock { () -> Bool in
            guard gen == generation else { return false }
            decodesInProgress = max(0, decodesInProgress - 1)
            if status != noErr || image == nil {
                if status != kVTVideoDecoderReferenceMissingErr { stat.decoderErrors += 1; stat.lastError = "decoder callback \(status)" }
                return false
            }
            stat.decoded += 1
            return true
        }
        guard applies, let image, !hidden else { return }
        let frame = Frame(buffer: image, pts: pts)
        work.async { [weak self] in
            guard let self, self.lock.withLock({ gen == self.generation }) else { return }
            let i = self.sortBuffer.firstIndex { $0.pts > pts } ?? self.sortBuffer.endIndex
            self.sortBuffer.insert(frame, at: i)
            while self.sortBuffer.count > Self.sortDepth { self.next(self.sortBuffer.removeFirst()) }
        }
    }

    // MARK: - Matching (on `work`)

    private func next(_ b: Frame) {
        if previousPTS.isValid, CMTimeCompare(b.pts, previousPTS) <= 0 { return }
        previousPTS = b.pts
        window.append(b)
        if window.count == 2, !startProcessed {
            process(before: nil, frame: window[0], after: window[1])
            startProcessed = true
        } else if window.count == 3 {
            process(before: window[0], frame: window[1], after: window[2])
            window.removeFirst()
        }
    }

    private static func layerView(_ pb: CVPixelBuffer) -> Telecine.Plane? {
        guard CVPixelBufferGetPlaneCount(pb) >= 1, let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return nil }
        return Telecine.Plane(base: UnsafePointer(p.assumingMemoryBound(to: UInt8.self)),
                              rowStride: CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                              width: CVPixelBufferGetWidthOfPlane(pb, 0), height: CVPixelBufferGetHeightOfPlane(pb, 0))
    }

    private func process(before: Frame?, frame: Frame, after: Frame?) {
        let t0 = Date()
        var buffer = [frame.buffer]
        if let v = before { buffer.append(v.buffer) }
        if let n = after { buffer.append(n.buffer) }
        if let l = last { buffer += [l.up, l.down] }
        for p in buffer { CVPixelBufferLockBaseAddress(p, .readOnly) }
        defer { for p in buffer { CVPixelBufferUnlockBaseAddress(p, .readOnly) } }
        guard let e = Self.layerView(frame.buffer) else { return }
        let ev = before.flatMap { Self.layerView($0.buffer) }, en = after.flatMap { Self.layerView($0.buffer) }
        let kc = Telecine.comb(up: e, down: e)
        let kp = ev.map { Telecine.comb(up: e, down: $0) }
        let kn = en.map { Telecine.comb(up: e, down: $0) }
        // At least 0.1 % of the samples, otherwise the frame counts as clean
        let sampleCount = (e.width / Telecine.columnStep) * e.height
        let choice = Telecine.choose(own: kc, priorFrame: kp, next: kn, minimum: sampleCount / 1000)
        let down: CVPixelBuffer
        switch choice {
        case .own: down = frame.buffer
        case .priorFrame: down = before!.buffer
        case .next: down = after!.buffer
        }
        let eu = Self.layerView(down) ?? e
        var diff = Int.max / 8
        if let l = last, let lo = Self.layerView(l.up), let lu = Self.layerView(l.down) {
            diff = Telecine.difference((e, eu), (lo, lu))
        }
        last = (frame.buffer, down)
        cycle.append(Matched(up: frame.buffer, down: down, pts: frame.pts, difference: diff, comb: choice != .own))
        lock.withLock {
            stat.matched += 1
            if choice == .priorFrame { stat.wovenPrevious += 1 }
            if choice == .next { stat.wovenNext += 1 }
            msSum += Date().timeIntervalSince(t0) * 1000
        }
        if cycle.count == 5 { closeCycle(sampleCount: sampleCount) }
    }

    private func closeCycle(sampleCount: Int) {
        // Motion: on average more than half a brightness level per sample (below that, coding noise)
        let method = detection.cycle(differences: cycle.map(\.difference), combs: cycle.filter(\.comb).count,
                                   fileMotion: sampleCount / 2)
        lock.withLock {
            stat.cycles = detection.cycles; stat.telecineCycles = detection.telecineCycles; stat.isLockedIn = detection.isLockedIn
        }
        if let method {
            let start = cycle[0].pts
            var k: Int32 = 0
            for (i, a) in cycle.enumerated() where i != method {
                give(a.up, down: a.down, pts: CMTimeAdd(start, CMTimeMultiply(Self.filmDuration, multiplier: k)), duration: Self.filmDuration)
                k += 1
            }
            lock.withLock { stat.omitted += 1 }
        } else {
            for a in cycle { give(a.up, down: a.up, pts: a.pts, duration: Self.videoDuration) }
        }
        cycle.removeAll()
    }

    // MARK: - Output

    /// Frame from top and bottom field (same buffer: unchanged) as a CMSampleBuffer into the output
    private func give(_ up: CVPixelBuffer, down: CVPixelBuffer, pts: CMTime, duration: CMTime) {
        var pb = up
        if down !== up, let new = weave(up, down) { pb = new }
        if formatDesc == nil || !CMVideoFormatDescriptionMatchesImageBuffer(formatDesc!, imageBuffer: pb) {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &f)
            formatDesc = f
        }
        guard let fd = formatDesc else { return }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescription: fd,
                                                 sampleTiming: &timing, sampleBufferOut: &sb)
        guard let sb else { lock.withLock { stat.lastError = "CMSampleBufferCreateReadyWithImageBuffer" }; return }
        let cb = lock.withLock { () -> (@Sendable () -> Void)? in
            output.append(sb)
            return _onOutput
        }
        cb?()
    }

    /// New frame: even lines (per plane) from `up`, odd ones from `down`. The chroma plane also alternates line by
    /// line, as with interlaced 4:2:0 (every chroma line belongs to one field).
    private func weave(_ up: CVPixelBuffer, _ down: CVPixelBuffer) -> CVPixelBuffer? {
        if pool == nil {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: CVPixelBufferGetPixelFormatType(up),
                kCVPixelBufferWidthKey as String: CVPixelBufferGetWidth(up),
                kCVPixelBufferHeightKey as String: CVPixelBufferGetHeight(up),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
            ]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey as String: 8] as CFDictionary,
                                    attrs as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var target: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &target)
        guard let target, CVPixelBufferGetPlaneCount(target) == CVPixelBufferGetPlaneCount(up) else { return nil }
        CVPixelBufferLockBaseAddress(up, .readOnly); CVPixelBufferLockBaseAddress(down, .readOnly)
        CVPixelBufferLockBaseAddress(target, [])
        defer {
            CVPixelBufferUnlockBaseAddress(target, [])
            CVPixelBufferUnlockBaseAddress(down, .readOnly); CVPixelBufferUnlockBaseAddress(up, .readOnly)
        }
        for layerView in 0..<CVPixelBufferGetPlaneCount(target) {
            guard let z = CVPixelBufferGetBaseAddressOfPlane(target, layerView), let o = CVPixelBufferGetBaseAddressOfPlane(up, layerView),
                  let u = CVPixelBufferGetBaseAddressOfPlane(down, layerView) else { return nil }
            let zb = CVPixelBufferGetBytesPerRowOfPlane(target, layerView), ob = CVPixelBufferGetBytesPerRowOfPlane(up, layerView)
            let ub = CVPixelBufferGetBytesPerRowOfPlane(down, layerView)
            let n = min(zb, ob, ub)
            for y in 0..<CVPixelBufferGetHeightOfPlane(target, layerView) {
                if y & 1 == 0 { memcpy(z + y * zb, o + y * ob, n) } else { memcpy(z + y * zb, u + y * ub, n) }
            }
        }
        CVBufferPropagateAttachments(up, target)
        return target
    }

    public func dequeue() -> CMSampleBuffer? {
        lock.withLock {
            guard !output.isEmpty else { return nil }
            stat.emitted += 1
            return output.removeFirst()
        }
    }
}
