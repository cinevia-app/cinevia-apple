import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Compact output of smoothing (finding 671e162, testmac: memory 1.2-1.35 GB with smoothing, 670 MB at rest).
///
/// highQuality only takes and delivers `RGhA` (64-bit half-float RGBA, 16.6 MB per 1080p frame; spike-7). Until now
/// all output frames waited in this format: up to 16 in the converter and around 24 at the renderer (400 ms at 59.94),
/// i.e. around 40 frames or 660 MB just for the preroll. For SDR with 8 bit 4:2:0 (the source has no more than that)
/// this stage converts every output frame to `420v` (3.1 MB) before the queue: the same buffers (output 16, preroll
/// 400 ms, 6 decodes as in 68af257), a fifth of the memory. The RGhA buffers go straight back to the decoder and target
/// pool.
///
/// HDR and 10 bit (task Engine 22, item 3): to `x420` (10 bit 4:2:0, 6.2 MB per 1080p frame instead of 16.6 MB),
/// matrix, primaries and transfer as in the source (PQ stays PQ, HLG stays HLG), HDR metadata (mastering, CLL) travels
/// along; `SMOOTHING_HDR_COMPACT=0` keeps RGhA. More than 10 bit stays RGhA (the converter does not smooth Dolby Vision).
/// The conversion runs via `VTPixelTransferSession` (GPU or scaler), matrix, primaries and transfer as in the source, so
/// without a color space change. Time per frame is in the diagnostics (`kompakt.ms_mittel`); if it takes more than
/// `limitMs` on average (after `minimumFrames`) or fails, it switches itself off for this playback and RGhA stays.
/// `SMOOTHING_OUTPUT_FORMAT=RGhA` switches it off completely for comparison.
final class CompactOutput: @unchecked Sendable {
    static let on = ProcessInfo.processInfo.environment["SMOOTHING_OUTPUT_FORMAT"] != "RGhA"
    static let limitMs = 4.0
    static let minimumFrames = 120

    struct Status: Sendable, Codable, Equatable {
        var active = false
        var format = ""
        var images = 0
        var msMean = 0.0
        var msMax = 0.0
        var failure = 0
        var reused = 0
        /// Why it is off (HDR, environment, too slow, error)
        var reason: String?
    }

    private let lock = NSLock()
    /// Only around the conversion (the session is not thread-safe); never held together with `lock`
    private let convertLock = NSLock()
    /// Under `convertLock`; `clearPool` installs a new one (the old one retains every target surface it ever wrote)
    private var session: VTPixelTransferSession
    private let pool: CVPixelBufferPool
    /// Free buffers volatile (task Engine 24, item 3); set by the converter
    var volatile: VolatilePools?
    static let poolName = "compact"
    private let targetFormat: OSType
    /// Target size; a buffer in the target format with a different size is scaled (smoothing working size)
    let width: Int
    /// Working size: does not switch off because of slowness (see `init`)
    let required: Bool
    private let color: [CFString: Any]
    private var snapshot = Status()
    private var msSum = 0.0
    /// Last conversion (a source frame sits on the grid several times when repeating and catching up). The source stays
    /// retained so its address does not go to a new buffer (compared by identity).
    private var last: (source: CVPixelBuffer, target: CVPixelBuffer)?

    /// What does the stage apply to? Returns the reason if not, nil otherwise (then RGhA stays)
    static func reason(forValue format: VideoFormat, sourceFormat: OSType) -> String? {
        guard on else { return "SMOOTHING_OUTPUT_FORMAT=RGhA" }
        guard sourceFormat == kCVPixelFormatType_64RGBAHalf else { return nil }
        if let b = CompactInput.bits(format), b > 10 { return "\(b) bit (stays RGhA)" }
        if CompactInput.tenBit(format), !CompactInput.isHDROn { return "HDR/10 bit (stays RGhA, SMOOTHING_HDR_COMPACT=0)" }
        return nil
    }

    /// Target format for this material: x420 for HDR and 10 bit, otherwise 420v
    static func targetFormat(forValue format: VideoFormat) -> OSType { CompactInput.decoderFormat(forValue: format) }

    /// `required` (working size): without this stage the interpolated frames would not match the originals; it therefore
    /// does not switch off because of slowness (the time is in the diagnostics and counts in the running measurement of
    /// the "2160p@…" row). If a conversion fails, the converter discards the interpolated frames of the pair.
    init?(width: Int, height: Int, formatDescription: CMFormatDescription,
          targetFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, required: Bool = false) {
        self.required = required
        var s: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &s) == noErr, let s else { return nil }
        self.targetFormat = targetFormat
        self.width = width
        // Color information as in the source (format description), otherwise BT.709 (HD) or BT.601 (SD); for 10 bit
        // with PQ/HLG without information BT.2020
        let ext = CMFormatDescriptionGetExtensions(formatDescription) as? [CFString: Any] ?? [:]
        let hd = height >= 720
        let tf = ext[kCVImageBufferTransferFunctionKey] as? String
        let hdr = tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) || tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        var f: [CFString: Any] = [:]
        f[kCVImageBufferYCbCrMatrixKey] = ext[kCVImageBufferYCbCrMatrixKey]
            ?? (hdr ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : hd ? kCVImageBufferYCbCrMatrix_ITU_R_709_2 : kCVImageBufferYCbCrMatrix_ITU_R_601_4)
        f[kCVImageBufferColorPrimariesKey] = ext[kCVImageBufferColorPrimariesKey]
            ?? (hdr ? kCVImageBufferColorPrimaries_ITU_R_2020 : hd ? kCVImageBufferColorPrimaries_ITU_R_709_2 : kCVImageBufferColorPrimaries_SMPTE_C)
        f[kCVImageBufferTransferFunctionKey] = ext[kCVImageBufferTransferFunctionKey] ?? kCVImageBufferTransferFunction_ITU_R_709_2
        color = f
        Self.setColor(s, f)
        session = s
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: targetFormat,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey as String: true]
        var p: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &p)
        guard let p else { VTPixelTransferSessionInvalidate(s); return nil }
        pool = p
        snapshot.active = true
        snapshot.format = DecoderProbe.fourCC(targetFormat)
    }

    deinit { VTPixelTransferSessionInvalidate(session) }

    private static func setColor(_ s: VTPixelTransferSession, _ f: [CFString: Any]) {
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: f[kCVImageBufferYCbCrMatrixKey] as CFTypeRef?)
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: f[kCVImageBufferColorPrimariesKey] as CFTypeRef?)
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: f[kCVImageBufferTransferFunctionKey] as CFTypeRef?)
    }

    /// Releases the pool's free buffers (idle, rest; `FrameRateConverter.clearPools`). First a new session, then the
    /// pool: a `VTPixelTransferSession` retains every target surface it has ever written until it is released itself
    /// (`invalidate` is not enough; `MemoryRegionsTests.transferSessionKeepsTargets`). Without a new session flushing
    /// would release nothing, and newly created buffers would come on top.
    func clearPool() {
        var new: VTPixelTransferSession?
        if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &new) == noErr, let new {
            Self.setColor(new, color)
            let old = convertLock.withLock { () -> VTPixelTransferSession in let a = session; session = new; return a }
            VTPixelTransferSessionInvalidate(old)
        }
        lock.withLock { last = nil }
        CVPixelBufferPoolFlush(pool, [.excessBuffers])
    }

    var active: Bool { lock.withLock { snapshot.active } }
    var state: Status {
        lock.withLock {
            var s = snapshot
            s.msMean = s.images > 0 ? (msSum / Double(s.images) * 100).rounded() / 100 : 0
            s.msMax = (s.msMax * 100).rounded() / 100
            return s
        }
    }

    /// Converts an RGhA frame; nil if the stage is off or fails (then the original applies).
    ///
    /// The conversion (GPU) runs outside the state lock, only under `convertLock` (the session is not thread-safe).
    /// Finding f657137-2: whoever only wanted to check (a frame already 420v, under the converter's lock) otherwise
    /// waited behind a conversion that was waiting for the GPU behind a stalled processor call.
    func convert(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        // Already in the target format and size (source frame with compact input, original at working size): without lock
        if CVPixelBufferGetPixelFormatType(source) == targetFormat, CVPixelBufferGetWidth(source) == width { return source }
        let next = lock.withLock { () -> CVPixelBuffer?? in
            guard snapshot.active else { return .some(nil) }
            if let l = last, l.source === source { snapshot.reused += 1; return .some(l.target) }
            return .none
        }
        if let w = next { return w }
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
        // Propagatable attachments of the source (field, aspect ratio ...), then the color information of the target
        CVBufferPropagateAttachments(source, z)
        for (k, v) in color { CVBufferSetAttachment(z, k, v as CFTypeRef, .shouldPropagate) }
        return lock.withLock { () -> CVPixelBuffer? in
            snapshot.images += 1
            msSum += ms
            snapshot.msMax = max(snapshot.msMax, ms)
            if !required, snapshot.images >= Self.minimumFrames, msSum / Double(snapshot.images) > Self.limitMs {
                snapshot.active = false
                snapshot.reason = String(format: "too slow: %.1f ms per frame on average (limit %.0f ms)", msSum / Double(snapshot.images), Self.limitMs)
            }
            last = (source, z)
            return z
        }
    }

    private func fail(_ g: String) -> CVPixelBuffer? {
        snapshot.failure += 1
        if !required { snapshot.active = false }
        snapshot.reason = "error: \(g)"
        return nil
    }

    /// Bytes of a pixel buffer (IOSurface, otherwise data length)
    static func bytes(_ pb: CVPixelBuffer) -> Int {
        if let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() { return IOSurfaceGetAllocSize(s) }
        return CVPixelBufferGetDataSize(pb)
    }
}
