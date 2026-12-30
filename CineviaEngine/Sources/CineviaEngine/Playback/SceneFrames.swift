import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import os
import VideoToolbox

/// Small pictures of a film at any position, next to the running playback: chapters, scenes, the target of a jump, and a
/// moving picture for the selected one. Reads the same source with its own demuxer and decodes only entry points
/// (keyframes), so a still costs one seek and one frame. HDR is converted to BT.709.
///
/// Stills run one after another (`gate`); the moving picture has its own reader, so a grid being filled does not stop it.
public final class SceneFrames: Sendable {
    public typealias Opener = @Sendable () async throws -> any MediaDemuxer

    /// Width of the pictures in pixels
    public static let width = 480
    static let cacheLimit = 120

    private let stills: SceneReader
    private let motion: SceneReader
    private let cache = SceneCache(limit: SceneFrames.cacheLimit)
    private let pausedUntil = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    public init(_ open: @escaping Opener) {
        stills = SceneReader(open)
        motion = SceneReader(open)
    }

    /// Read no new pictures until `resume`, at most this long: the film itself needs the line
    static let longestPause = Duration.seconds(1)
    func pause() { pausedUntil.withLock { $0 = .now + Self.longestPause } }
    func resume() { pausedUntil.withLock { $0 = nil } }

    private func waitForPause() async {
        while let end = pausedUntil.withLock({ $0 }), .now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(15)) }
    }

    /// A still already read
    public func cached(at seconds: Double) -> CGImage? { cache[Self.key(seconds)] }

    /// The picture at the last entry point up to `seconds`; nil if the codec has no decoder here or the source is gone.
    /// Cancelled requests that are still waiting read nothing.
    public func still(at seconds: Double) async -> CGImage? {
        let k = Self.key(seconds)
        if let c = cache[k] { return c }
        let image = await stills.still(at: seconds, wait: { await self.waitForPause() }) { [cache] in cache[k] }
        if let image { cache[k] = image }
        return image
    }

    /// Moving picture without sound from `seconds` on, at the film's speed, `length` seconds and then from the start again.
    /// Ends when the consumer stops or the source delivers nothing.
    public func motion(at seconds: Double, length: Double = 12) -> AsyncStream<CGImage> {
        let reader = motion
        return AsyncStream(bufferingPolicy: .bufferingNewest(2)) { c in
            let t = Task(priority: .utility) {
                await self.waitForPause()
                while !Task.isCancelled {
                    guard await reader.play(at: seconds, length: length, show: { c.yield($0) }) else { break }
                }
                c.finish()
            }
            c.onTermination = { _ in t.cancel() }
        }
    }

    static func key(_ seconds: Double) -> Int { Int((max(0, seconds) * 2).rounded()) }
}

/// Last used pictures, by half seconds
final class SceneCache: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var images: [Int: CGImage] = [:]
    private var order: [Int] = []

    init(limit: Int) { self.limit = limit }

    subscript(_ k: Int) -> CGImage? {
        get {
            lock.withLock {
                guard let i = images[k] else { return nil }
                order.removeAll { $0 == k }
                order.append(k)
                return i
            }
        }
        set {
            lock.withLock {
                order.removeAll { $0 == k }
                images[k] = newValue
                guard newValue != nil else { return }
                order.append(k)
                while order.count > limit { images[order.removeFirst()] = nil }
            }
        }
    }
}

/// Puts decoded frames into display order: a frame leaves once `depth` later ones have arrived
struct FrameSorter<Frame> {
    let depth: Int
    private var waiting: [(time: Double, frame: Frame)] = []

    init(depth: Int = 6) { self.depth = depth }

    mutating func add(_ frame: Frame, at time: Double) -> (time: Double, frame: Frame)? {
        let i = waiting.firstIndex { $0.time > time } ?? waiting.count
        waiting.insert((time, frame), at: i)
        return waiting.count > depth ? waiting.removeFirst() : nil
    }
}

/// One demuxer with its decoder. Requests exclude each other (an actor alone would let them interleave at every await).
actor SceneReader {
    private let open: SceneFrames.Opener
    private var demuxer: (any MediaDemuxer)?
    private var track: MediaTrack?
    private var decoder: SceneDecoder?
    private var isBroken = false
    private var isBusy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    private var rest: Task<Void, Never>?
    private let idle: Duration

    init(idle: Duration = .seconds(5), _ open: @escaping SceneFrames.Opener) {
        self.idle = idle
        self.open = open
    }

    private func enter() async {
        rest?.cancel()
        rest = nil
        if !isBusy { isBusy = true; return }
        await withCheckedContinuation { queue.append($0) }
    }

    private func leave() {
        // The newest request first: it belongs to what is visible now
        if let n = queue.popLast() { n.resume(); return }
        isBusy = false
        rest = Task { [weak self, idle] in
            try? await Task.sleep(for: idle)
            guard !Task.isCancelled else { return }
            await self?.release()
        }
    }

    /// A decoder for 4K holds some 300 MB: nobody has asked for a while, so give it back. The next request opens again.
    private func release() {
        guard !isBusy else { return }
        demuxer = nil
        track = nil
        decoder = nil
    }

    var isOpen: Bool { decoder != nil }

    private func prepare() async throws -> (any MediaDemuxer, MediaTrack, SceneDecoder)? {
        guard !isBroken else { return nil }
        if let demuxer, let track, let decoder { return (demuxer, track, decoder) }
        let d = try await open()
        guard let t = await d.tracks.first(where: { $0.kind == .video && $0.isEnabled }),
              let f = try? VideoFormatFactory.make(for: t), let x = SceneDecoder(f, width: SceneFrames.width) else {
            isBroken = true
            return nil
        }
        demuxer = d
        track = t
        decoder = x
        return (d, t, x)
    }

    func still(at seconds: Double, wait: @Sendable () async -> Void = {}, known: @Sendable () -> CGImage?) async -> CGImage? {
        await enter()
        defer { leave() }
        await wait()
        guard !Task.isCancelled else { return nil }
        if let k = known() { return k }
        do {
            guard let (d, t, x) = try await prepare() else { return nil }
            _ = try await d.seek(to: .from(seconds: max(0, seconds)), track: t.number)
            x.reset()
            var tries = 0
            var hasKey = false
            // One frame is normally enough; field pictures need the second field, some streams a few more
            while tries < 12, !Task.isCancelled, let p = try await d.nextPacket() {
                guard p.track == t.number else { continue }
                hasKey = hasKey || p.isKeyframe
                guard hasKey else { continue }
                tries += 1
                if let b = x.decode(p, track: t, wait: true).first?.buffer { return x.image(b) }
            }
        } catch {
            // Source gone or cancelled: the next request opens it again
            demuxer = nil
        }
        return nil
    }

    /// Plays once through; false if nothing could be shown
    func play(at seconds: Double, length: Double, show: @Sendable (CGImage) -> Void) async -> Bool {
        await enter()
        defer { leave() }
        guard !Task.isCancelled else { return false }
        var shown = 0
        do {
            guard let (d, t, x) = try await prepare() else { return false }
            _ = try await d.seek(to: .from(seconds: max(0, seconds)), track: t.number)
            x.reset()
            var sorter = FrameSorter<CVPixelBuffer>()
            var first: Double?
            var last = -1.0
            var beginning = ContinuousClock.now
            var hasKey = false
            while !Task.isCancelled, let p = try await d.nextPacket() {
                guard p.track == t.number else { continue }
                hasKey = hasKey || p.isKeyframe
                guard hasKey else { continue }
                for f in x.decode(p, track: t, wait: false) {
                    guard let (time, buffer) = sorter.add(f.buffer, at: f.time) else { continue }
                    // Entry point before the position: decode the way there, but show nothing of it
                    guard time >= seconds - 0.02 else { continue }
                    if first == nil { first = time; beginning = .now }
                    let at = time - first!
                    if at > length { return shown > 1 }
                    // About 15 pictures per second are enough for a miniature
                    guard at - last >= 0.06 else { continue }
                    last = at
                    try await Task.sleep(until: beginning + .seconds(at))
                    if let i = x.image(buffer) { show(i); shown += 1 }
                }
            }
        } catch {
            demuxer = nil
            return false
        }
        // End of the film within the section: from the start again
        return shown > 1 && !Task.isCancelled
    }
}

/// Decoder and conversion to a small BT.709 picture. Used by one `SceneReader` at a time.
private final class SceneDecoder {
    struct Frame { let buffer: CVPixelBuffer; let time: Double }

    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [Frame] = []
        func add(_ f: Frame) { lock.withLock { frames.append(f) } }
        func take() -> [Frame] { lock.withLock { defer { frames = [] }; return frames } }
    }

    private let format: VideoFormat
    private let size: (width: Int, height: Int)
    private var session: VTDecompressionSession?
    private let transfer: VTPixelTransferSession
    private let output = Output()

    init?(_ format: VideoFormat, width: Int) {
        self.format = format
        let par = format.pixelAspect ?? (1, 1)
        let w = Double(format.dimensions.width) * Double(par.h) / Double(par.v), h = Double(format.dimensions.height)
        guard w > 0, h > 0 else { return nil }
        size = (width, max(2, Int((Double(width) * h / w / 2).rounded()) * 2))
        var t: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &t) == noErr, let t else { return nil }
        transfer = t
        for (k, v) in [(kVTPixelTransferPropertyKey_DestinationColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
                       (kVTPixelTransferPropertyKey_DestinationTransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
                       (kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
                       (kVTPixelTransferPropertyKey_ScalingMode, kVTScalingMode_Normal)] {
            VTSessionSetProperty(t, key: k, value: v)
        }
        guard makeSession() else { return nil }
    }

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
        VTPixelTransferSessionInvalidate(transfer)
    }

    private func makeSession() -> Bool {
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        var s: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format.formatDescription,
                                           decoderSpecification: nil, imageBufferAttributes: attributes, outputCallback: nil,
                                           decompressionSessionOut: &s) == noErr, let s else { return false }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanFalse)
        session = s
        return true
    }

    /// Before a new position: let the old frames finish and forget them
    func reset() {
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        _ = output.take()
    }

    /// Frames that are finished so far, in decode order. `wait`: including this one.
    func decode(_ packet: MediaPacket, track: MediaTrack, wait: Bool) -> [Frame] {
        guard let session else { return [] }
        var p = packet
        if let w = format.sampleRewriter { p.frames = p.frames.map(w.rewrite) }
        guard let sb = try? SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: track.defaultDuration) else { return [] }
        var info = VTDecodeInfoFlags()
        let flags: VTDecodeFrameFlags = wait ? [] : [._EnableAsynchronousDecompression]
        let st = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: flags, infoFlagsOut: &info) { [output] status, _, image, pts, _ in
            if status == noErr, let image { output.add(Frame(buffer: image, time: pts.seconds)) }
        }
        // The system took the decoder away (app in the background): a new one for the next picture
        if st == kVTInvalidSessionErr {
            VTDecompressionSessionInvalidate(session)
            self.session = nil
            _ = makeSession()
            return []
        }
        if wait { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        return output.take()
    }

    func image(_ source: CVPixelBuffer) -> CGImage? {
        var target: CVPixelBuffer?
        let a = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, size.width, size.height, kCVPixelFormatType_32BGRA, a, &target) == kCVReturnSuccess,
              let target, VTPixelTransferSessionTransferImage(transfer, from: source, to: target) == noErr else { return nil }
        var cg: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(target, options: nil, imageOut: &cg) == noErr else { return nil }
        return cg
    }
}
