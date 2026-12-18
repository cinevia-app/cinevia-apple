import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Compact input of smoothing (finding 405b2b6, testmac: 864-936 MB with compact output, target below 800 MB).
///
/// highQuality only takes `RGhA` (16.6 MB per 1080p frame). Until now the decoder decoded straight into this format:
/// every source frame in the sort buffer, in the waiting pairs and in the decoder's pool was held at 8 bytes per pixel,
/// on the Mac around 12 distinct source frames (190 MB) plus the decoder's pool, which sits in the remainder outside the
/// counted holders. For SDR with 8 bit 4:2:0 the decoder now decodes to `420v` (3.1 MB); only right before the
/// processor call are the two frames of the pair converted to RGhA. The following frame b is frame a of the next pair,
/// so the stage remembers the last two conversions: one conversion per source frame, in steady flow two to three
/// RGhA source frames instead of around twelve. Source frames that go out without an interpolated frame (startup,
/// idle, cut, catching up) stay 420v and no longer need a conversion for the compact output.
///
/// HDR and 10 bit (task Engine 22, item 3): the decoder delivers `x420` (10 bit 4:2:0, 6.2 MB per 1080p frame instead
/// of 16.6 MB RGhA), the conversion to RGhA keeps the encoding (PQ/HLG stay PQ/HLG, only matrix BT.2020 to RGB;
/// `HDRCompactTests`: deviation below 0.001 against the computation from the 10-bit codes). More than 10 bit stays RGhA.
/// Color information of the source stays on the buffer (the processor reads it).
/// If a conversion fails, the call fails (source frames instead of interpolated frames, as with a processor error);
/// errors and a mean above `limitMs` show up with a reason in the diagnostics. The decoder format is fixed when
/// opening, so there is no way back within a playback; `SMOOTHING_INPUT_FORMAT=RGhA` decodes to RGhA again for
/// comparison.
final class CompactInput: @unchecked Sendable {
    static let on = ProcessInfo.processInfo.environment["SMOOTHING_INPUT_FORMAT"] != "RGhA"
    /// HDR and 10 bit compact (x420); `SMOOTHING_HDR_COMPACT=0` keeps them at RGhA for comparison (input and output)
    static let isHDROn = ProcessInfo.processInfo.environment["SMOOTHING_HDR_COMPACT"] != "0"
    /// Decoder format for SDR with 8 bit
    static let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    /// Decoder format for HDR and 10 bit
    static let format10 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

    /// Bits per component according to the format description (nil: not specified, counts as 8 except for HDR)
    static func bits(_ format: VideoFormat) -> Int? {
        (format.extensions[kCMFormatDescriptionExtension_BitsPerComponent as String] as? NSNumber)?.intValue
    }

    /// 10-bit path (x420) for this material? HDR (PQ, HLG) or more than 8 bit
    static func tenBit(_ format: VideoFormat) -> Bool { format.isHDR || (bits(format) ?? 8) > 8 }

    /// Format the decoder decodes to for the compact input
    static func decoderFormat(forValue format: VideoFormat) -> OSType { tenBit(format) ? format10 : Self.format }
    static let limitMs = 4.0

    typealias Status = CompactOutput.Status

    private let lock = NSLock()
    /// Only around the conversion (the session is not thread-safe); never held together with `lock`
    private let convertLock = NSLock()
    /// Under `convertLock`; `clearPool` installs a new one (the old one retains every target surface it ever wrote)
    private var session: VTPixelTransferSession
    private let pool: CVPixelBufferPool
    /// Free buffers volatile (task Engine 24, item 3); set by the converter
    var volatile: VolatilePools?
    static let poolName = "inbound"
    private var snapshot = Status()
    private var msSum = 0.0
    /// The last two conversions (source retained, compared by identity)
    private var last: [(source: CVPixelBuffer, target: CVPixelBuffer)] = []

    /// nil if the input may be compact; otherwise the reason (then the decoder decodes to the processor's source format)
    static func reason(forValue format: VideoFormat, sourceFormat: OSType) -> String? {
        guard on else { return "SMOOTHING_INPUT_FORMAT=RGhA" }
        guard sourceFormat == kCVPixelFormatType_64RGBAHalf else { return "processor takes \(DecoderProbe.fourCC(sourceFormat))" }
        if let b = bits(format), b > 10 { return "\(b) bit (stays RGhA)" }
        if tenBit(format), !isHDROn { return "HDR/10 bit (stays RGhA, SMOOTHING_HDR_COMPACT=0)" }
        return nil
    }

    /// Format of the decoder frames this stage converts (420v or x420)
    let sourceFormat: OSType
    /// Width of the processor frames (0: unknown)
    private let targetWidth: Int

    /// `targetAttributes`: source attributes of the processor (RGhA, size); IOSurface and Metal are added. `sourceFormat`:
    /// what the decoder delivers (`decoderFormat(forValue:)`)
    ///
    /// `scaling` (working size): the target is smaller than the source; the session averages when downscaling
    /// (`kVTDownsamplingMode_Average` instead of skipping), otherwise fine patterns of a 4K source flicker in the 720p
    /// pair and the processor sees motion where there is none.
    init?(targetAttributes: [String: Any], sourceFormat: OSType = CompactInput.format, scaling: Bool = false) {
        self.sourceFormat = sourceFormat
        self.scaling = scaling
        var s: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &s) == noErr, let s else { return nil }
        if scaling { Self.average(s) }
        session = s
        var attrs = targetAttributes
        attrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
        attrs[kCVPixelBufferMetalCompatibilityKey as String] = true
        var p: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &p)
        guard let p else { VTPixelTransferSessionInvalidate(s); return nil }
        pool = p
        targetWidth = (targetAttributes[kCVPixelBufferWidthKey as String] as? NSNumber)?.intValue ?? 0
        snapshot.active = true
        snapshot.format = DecoderProbe.fourCC(sourceFormat)
    }

    deinit { VTPixelTransferSessionInvalidate(session) }

    /// Does the stage downscale (working size)?
    let scaling: Bool

    private static func average(_ s: VTPixelTransferSession) {
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DownsamplingMode, value: kVTDownsamplingMode_Average)
    }

    /// Releases the pool's free buffers (idle, rest; `FrameRateConverter.clearPools`); new session first, see
    /// `CompactOutput.clearPool`. The remembered conversions stay (the following pair reuses b).
    func clearPool() {
        var new: VTPixelTransferSession?
        if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &new) == noErr, let new {
            if scaling { Self.average(new) }
            let old = convertLock.withLock { () -> VTPixelTransferSession in let a = session; session = new; return a }
            VTPixelTransferSessionInvalidate(old)
        }
        CVPixelBufferPoolFlush(pool, [.excessBuffers])
    }

    var state: Status {
        lock.withLock {
            var s = snapshot
            s.msMean = s.images > 0 ? (msSum / Double(s.images) * 100).rounded() / 100 : 0
            s.msMax = (s.msMax * 100).rounded() / 100
            return s
        }
    }

    /// After reset and seeking: release remembered conversions
    func empty() { lock.withLock { last.removeAll() } }

    /// Frame for the processor: 420v or x420 to RGhA, already RGhA unchanged; nil if the conversion fails.
    ///
    /// The conversion (GPU) runs outside the state lock, only under `convertLock`. Finding f657137-2 (testmac, main thread
    /// blocked for 16 s): `reset()` took the converter's lock and waited in `empty()` for this lock, which another
    /// thread held during a conversion that was waiting for the GPU behind a stalled processor call (6.6 s).
    /// `empty()` now never waits for a conversion.
    func forProcessor(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        if CVPixelBufferGetPixelFormatType(source) != sourceFormat { return source }
        if scaling, CVPixelBufferGetWidth(source) == targetWidth { return source }
        let watchlisted = lock.withLock { () -> CVPixelBuffer? in
            guard let l = last.first(where: { $0.source === source }) else { return nil }
            snapshot.reused += 1
            return l.target
        }
        if let watchlisted { return watchlisted }
        let z: CVPixelBuffer?
        if let f = volatile { z = f.fetch(Self.poolName, pool) } else {
            var n: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &n)
            z = n
        }
        guard let z else { return lock.withLock { fail("no buffer") } }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let st = convertLock.withLock { VTPixelTransferSessionTransferImage(session, from: source, to: z) }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        guard st == noErr else { return lock.withLock { fail("VTPixelTransferSessionTransferImage \(st)") } }
        // Color information and other attachments of the source (the processor and the target buffers follow them)
        CVBufferPropagateAttachments(source, z)
        return lock.withLock { () -> CVPixelBuffer? in
            snapshot.images += 1
            msSum += ms
            snapshot.msMax = max(snapshot.msMax, ms)
            if snapshot.images >= CompactOutput.minimumFrames, msSum / Double(snapshot.images) > Self.limitMs, snapshot.reason == nil {
                snapshot.reason = String(format: "slow: %.1f ms per frame on average (limit %.0f ms)", msSum / Double(snapshot.images), Self.limitMs)
            }
            last.append((source, z))
            if last.count > 2 { last.removeFirst() }
            return z
        }
    }

    private func fail(_ g: String) -> CVPixelBuffer? {
        snapshot.failure += 1
        snapshot.reason = "error: \(g)"
        return nil
    }
}
