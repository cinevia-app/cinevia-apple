import CoreMedia
import CoreVideo
import Foundation
import FieldMath
import VideoToolbox

/// Interlaced MPEG-2 at 25 fps (PAL DVD) as progressive frames (docs/offen.md 0s (1)).
///
/// Without this path the renderer gets the MPEG-2 frames compressed, decodes them itself to 2vuy (4:2:2) and shows
/// both fields woven: real 50i combs, and on the Mac at 120 Hz the renderer dropped 5 of 25 frames per second.
/// Here a dedicated VTDecompressionSession decodes to 4:2:0 (420v), the frames come out finished with fixed times.
///
/// Per frame the detection decides (comb measure as in `Telecine`, plus `progressive_frame` from the stream):
/// - **Film** (both fields from the same moment, like feature films on PAL DVD): the frame stays, 25p.
/// - **Video** (every field its own moment, 50i): one output frame per field, 50p. Method
///   `motionAdaptive` (default): still areas woven (full resolution), moving ones averaged from the own field;
///   `fieldDoubling`: averaged everywhere.
/// Video mode starts after two combed frames among the last twelve, and only ends after 50 frames (2 s) without
/// combing, so the output rate does not flicker.
public final class Deinterlacer: SecondaryVideoPath, @unchecked Sendable {
    public enum DeinterlaceMethod: String, Sendable, Codable, CaseIterable {
        case motionAdaptive, fieldDoubling
    }

    public struct Stats: Sendable, Codable, Equatable {
        public var procedure: DeinterlaceMethod = .motionAdaptive
        /// "film" (25p, woven), "video" (50p from fields)
        public var mode = "film"
        public var submitted = 0
        public var decoded = 0
        public var decoderErrors = 0
        public var emitted = 0
        public var framesFilm = 0
        public var framesVideo = 0
        /// Input frames with clear combing or with progressive_frame in the stream
        public var combed = 0
        public var progressiveFlagged = 0
        public var change = 0
        /// Field order from the stream (top_field_first of the last frame)
        public var topFirst: Bool?
        /// Share of averaged (moving) pixels in the missing lines in video mode
        public var motionFraction = 0.0
        public var outputRate = 25.0
        public var msPerFrame = 0.0
        public var lastError: String?
    }

    public let format: VideoFormat
    public let procedure: DeinterlaceMethod
    static let sortDepth = 4
    static let maxOutput = 16
    static let maxDecodesInFlight = 8
    /// Motion threshold (luma/chroma, 8 bit): below it a pixel counts as still
    static let threshold = 10

    private let session: VTDecompressionSession
    private let lock = NSLock()
    private let work = DispatchQueue(label: "engine.interlacing", qos: .userInitiated)
    private var stat = Stats()
    private var generation = 0
    private var decodesInProgress = 0
    private var inputEnded = false
    private var output: [CMSampleBuffer] = []
    private var _onOutput: (@Sendable () -> Void)?
    private var msSum = 0.0
    private var motionSum = 0.0, missingSum = 0.0
    /// Field information per PTS (from the stream at submission)
    private var fieldInfos: [CMTimeValue: FieldInfo] = [:]

    // Only on `work`
    private struct Frame { let buffer: CVPixelBuffer; let pts: CMTime; let duration: CMTime; let fieldDesc: FieldInfo? }
    private var sortBuffer: [Frame] = []
    private var previousPTS = CMTime.invalid
    private var before: CVPixelBuffer?
    private var combs: [Bool] = []
    private var withoutComb = 0
    private var video = false
    private var pool: CVPixelBufferPool?
    private var formatDesc: CMVideoFormatDescription?

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set { lock.withLock { _onOutput = newValue } }
    }

    /// Meant for MPEG-2 at 25 fps (PAL); does not check that itself.
    public init(format: VideoFormat, procedure: DeinterlaceMethod = .motionAdaptive) throws {
        self.format = format
        self.procedure = procedure
        stat.procedure = procedure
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
            s.msPerFrame = stat.decoded > 0 ? msSum / Double(max(1, stat.framesFilm + stat.framesVideo)) : 0
            s.motionFraction = missingSum > 0 ? (motionSum / missingSum * 1000).rounded() / 1000 : 0
            return s
        }
    }

    public var isReadyForMoreMediaData: Bool {
        lock.withLock { !inputEnded && decodesInProgress < Self.maxDecodesInFlight && output.count < Self.maxOutput }
    }

    public var isDrained: Bool {
        lock.withLock { inputEnded && output.isEmpty && decodesInProgress == 0 }
    }

    /// Seeking: discard everything; the mode stays (same movie), motion starts without a previous frame.
    public func reset() {
        lock.withLock {
            generation += 1
            decodesInProgress = 0
            output.removeAll()
            fieldInfos.removeAll()
            inputEnded = false
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        work.sync {
            sortBuffer.removeAll(); before = nil; previousPTS = .invalid
        }
    }

    // MARK: - Input

    public func submit(_ sb: CMSampleBuffer) {
        let hidden = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?
            .first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
        let fieldDesc = Self.fieldDescription(sb)
        let pts = sb.presentationTimeStamp
        let duration = sb.duration
        let gen = lock.withLock { () -> Int in
            decodesInProgress += 1
            stat.submitted += 1
            if let fieldDesc, pts.isValid { fieldInfos[CMTimeConvertScale(pts, timescale: 90000, method: .roundHalfAwayFromZero).value] = fieldDesc }
            return generation
        }
        var info = VTDecodeInfoFlags()
        let st = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression],
                                                   infoFlagsOut: &info) { [weak self] status, _, image, pts, _ in
            self?.decoded(gen: gen, status: status, image: image, pts: pts, duration: duration, hidden: hidden)
        }
        if st != noErr {
            lock.withLock { decodesInProgress = max(0, decodesInProgress - 1); stat.decoderErrors += 1; stat.lastError = "DecodeFrame \(st)" }
        }
    }

    public func finish() {
        VTDecompressionSessionFinishDelayedFrames(session)
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        work.sync {
            while !sortBuffer.isEmpty { process(sortBuffer.removeFirst()) }
        }
        let cb = lock.withLock { () -> (@Sendable () -> Void)? in inputEnded = true; return _onOutput }
        cb?()
    }

    private func decoded(gen: Int, status: OSStatus, image: CVImageBuffer?, pts: CMTime, duration: CMTime, hidden: Bool) {
        let fieldDesc = lock.withLock { () -> FieldInfo?? in
            guard gen == generation else { return nil }
            decodesInProgress = max(0, decodesInProgress - 1)
            if status != noErr || image == nil {
                if status != kVTVideoDecoderReferenceMissingErr { stat.decoderErrors += 1; stat.lastError = "decoder callback \(status)" }
                return nil
            }
            stat.decoded += 1
            return .some(fieldInfos.removeValue(forKey: CMTimeConvertScale(pts, timescale: 90000, method: .roundHalfAwayFromZero).value))
        }
        guard let fieldDesc, let image, !hidden else { return }
        let d = duration.isValid && duration.seconds > 0 ? duration : CMTime(value: 1, timescale: 25)
        let frame = Frame(buffer: image, pts: pts, duration: d, fieldDesc: fieldDesc)
        work.async { [weak self] in
            guard let self, self.lock.withLock({ gen == self.generation }) else { return }
            let i = self.sortBuffer.firstIndex { $0.pts > pts } ?? self.sortBuffer.endIndex
            self.sortBuffer.insert(frame, at: i)
            while self.sortBuffer.count > Self.sortDepth { self.process(self.sortBuffer.removeFirst()) }
        }
    }

    // MARK: - Detection and output (on `work`)

    private func process(_ b: Frame) {
        if previousPTS.isValid, CMTimeCompare(b.pts, previousPTS) <= 0 { return }
        previousPTS = b.pts
        let t0 = Date()
        let progressive = b.fieldDesc?.progressive == true
        var combed = false
        if !progressive {
            CVPixelBufferLockBaseAddress(b.buffer, .readOnly)
            if let e = Self.layerView(b.buffer) {
                let sampleCount = (e.width / Telecine.columnStep) * e.height
                // clear combing: over 1/60 of the samples (progressive about 1/140 from fine edges, combed 1/23)
                combed = Telecine.comb(up: e, down: e) * 60 > sampleCount
            }
            CVPixelBufferUnlockBaseAddress(b.buffer, .readOnly)
        }
        combs.append(combed)
        if combs.count > 12 { combs.removeFirst(combs.count - 12) }
        withoutComb = combed ? 0 : withoutComb + 1
        let wasVideo = video
        if !video, combs.filter({ $0 }).count >= 2 { video = true }
        if video, withoutComb >= 50 { video = false }
        let topFirst = b.fieldDesc?.topFirst ?? true
        lock.withLock {
            if combed { stat.combed += 1 }
            if progressive { stat.progressiveFlagged += 1 }
            if wasVideo != video { stat.change += 1 }
            stat.mode = video ? "video" : "film"
            stat.topFirst = b.fieldDesc?.topFirst ?? stat.topFirst
            stat.outputRate = video ? 2 / b.duration.seconds : 1 / b.duration.seconds
            if video { stat.framesVideo += 1 } else { stat.framesFilm += 1 }
        }
        if video, !progressive {
            let half = CMTimeMultiplyByRatio(b.duration, multiplier: 1, divisor: 2)
            let first = topFirst ? 0 : 1
            if let a = field(b.buffer, before: before, parity: first) { give(a, pts: b.pts, duration: half) }
            if let z = field(b.buffer, before: before, parity: 1 - first) { give(z, pts: CMTimeAdd(b.pts, half), duration: half) }
        } else {
            give(b.buffer, pts: b.pts, duration: b.duration)
        }
        before = b.buffer
        lock.withLock { msSum += Date().timeIntervalSince(t0) * 1000 }
    }

    private static func layerView(_ pb: CVPixelBuffer) -> Telecine.Plane? {
        guard CVPixelBufferGetPlaneCount(pb) >= 1, let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return nil }
        return Telecine.Plane(base: UnsafePointer(p.assumingMemoryBound(to: UInt8.self)),
                              rowStride: CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                              width: CVPixelBufferGetWidthOfPlane(pb, 0), height: CVPixelBufferGetHeightOfPlane(pb, 0))
    }

    /// A field as a full frame into a buffer from the pool (all planes; with interlaced 4:2:0 the chroma plane also
    /// alternates fields line by line)
    private func field(_ frame: CVPixelBuffer, before: CVPixelBuffer?, parity: Int) -> CVPixelBuffer? {
        if pool == nil {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: CVPixelBufferGetPixelFormatType(frame),
                kCVPixelBufferWidthKey as String: CVPixelBufferGetWidth(frame),
                kCVPixelBufferHeightKey as String: CVPixelBufferGetHeight(frame),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
            ]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey as String: 12] as CFDictionary,
                                    attrs as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var target: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &target)
        guard let target, CVPixelBufferGetPlaneCount(target) == CVPixelBufferGetPlaneCount(frame) else { return nil }
        let v = procedure == .motionAdaptive ? before : nil
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        if let v { CVPixelBufferLockBaseAddress(v, .readOnly) }
        CVPixelBufferLockBaseAddress(target, [])
        defer {
            CVPixelBufferUnlockBaseAddress(target, [])
            if let v { CVPixelBufferUnlockBaseAddress(v, .readOnly) }
            CVPixelBufferUnlockBaseAddress(frame, .readOnly)
        }
        var isMoving = 0, missing = 0
        for e in 0..<CVPixelBufferGetPlaneCount(target) {
            guard let z = CVPixelBufferGetBaseAddressOfPlane(target, e), let a = CVPixelBufferGetBaseAddressOfPlane(frame, e) else { return nil }
            let h = CVPixelBufferGetHeightOfPlane(target, e)
            let n = min(CVPixelBufferGetBytesPerRowOfPlane(target, e), CVPixelBufferGetBytesPerRowOfPlane(frame, e),
                        CVPixelBufferGetWidthOfPlane(target, e) * (e == 0 ? 1 : 2))
            let vp = v.flatMap { CVPixelBufferGetBaseAddressOfPlane($0, e) }
            isMoving += FieldMath.field(
                target: z.assumingMemoryBound(to: UInt8.self), targetStride: CVPixelBufferGetBytesPerRowOfPlane(target, e),
                current: UnsafePointer(a.assumingMemoryBound(to: UInt8.self)), currentStride: CVPixelBufferGetBytesPerRowOfPlane(frame, e),
                before: vp.map { UnsafePointer($0.assumingMemoryBound(to: UInt8.self)) },
                previousStride: v.map { CVPixelBufferGetBytesPerRowOfPlane($0, e) } ?? 0,
                bytesPerRow: n, height: h, parity: parity, threshold: v == nil ? -1 : Self.threshold)
            missing += n * (h / 2)
        }
        CVBufferPropagateAttachments(frame, target)
        CVBufferSetAttachment(target, kCVImageBufferFieldCountKey, 1 as CFNumber, .shouldPropagate)
        lock.withLock { motionSum += Double(isMoving); missingSum += Double(missing) }
        return target
    }

    private func give(_ pb: CVPixelBuffer, pts: CMTime, duration: CMTime) {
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

    public func dequeue() -> CMSampleBuffer? {
        lock.withLock {
            guard !output.isEmpty else { return nil }
            stat.emitted += 1
            return output.removeFirst()
        }
    }

    // MARK: - Information from the stream

    /// From the picture coding extension (MPEG-2): top field first, frame progressive
    public struct FieldInfo: Sendable, Equatable {
        public var topFirst: Bool
        public var progressive: Bool
    }

    /// Looks for the picture coding extension (00 00 01 B5, ID 8) in the frame
    public static func fieldDescription(_ data: [UInt8]) -> FieldInfo? {
        var i = 0
        while i + 9 <= data.count {
            if data[i] == 0, data[i + 1] == 0, data[i + 2] == 1, data[i + 3] == 0xB5, data[i + 4] >> 4 == 8 {
                return FieldInfo(topFirst: data[i + 7] >> 7 == 1, progressive: data[i + 8] >> 7 == 1)
            }
            // From the first slice (00 00 01 01..AF) on no more extensions follow
            if data[i] == 0, data[i + 1] == 0, data[i + 2] == 1, data[i + 3] >= 0x01, data[i + 3] <= 0xAF { return nil }
            i += 1
        }
        return nil
    }

    static func fieldDescription(_ sb: CMSampleBuffer) -> FieldInfo? {
        guard let bb = sb.dataBuffer else { return nil }
        let n = min(CMBlockBufferGetDataLength(bb), 512)
        var header = [UInt8](repeating: 0, count: n)
        guard CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: n, destination: &header) == noErr else { return nil }
        return fieldDescription(header)
    }
}
