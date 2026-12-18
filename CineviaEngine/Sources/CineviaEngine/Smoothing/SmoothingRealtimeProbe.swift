import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Smoothing probe with a time limit: does this device's frame processor manage a frame pair per mode and size class
/// faster than the source interval? Measures with two generated frames (pattern, shifted by 8 points per frame) as the
/// converter submits them (2 interpolated frames per pair, like 23.976 -> 59.94), one after another as in the converter
/// (`maxInFlight` 1).
///
/// Runs in the app in the background on first launch per device and after every OS update (`AutoSmoothing` chooses
/// based on it). Each configuration has its own deadline (the first setup per size takes 10-13 s on the Mac, the system
/// compiles the model); if it is missed, the probe ends incomplete and runs again on the next launch.
public enum SmoothingRealtimeProbe {
    /// Increment when the measurement or evaluation changes: stored results then no longer apply
    /// 2: row 720p, lowLatency with a cross-check on grid phases (finding iPad 377e001)
    /// 3: warm-up by time, median of three blocks (finding iPad 7: 720p 83.1 ms and 540p 58.7 ms slower than
    ///    1080p 51.6 ms, in the finding before 1080p 67.3 ms; a single measurement series was not reliable)
    /// 4: rows "2160p@1080p" and "2160p@720p" (task Engine 33: 4K sources at working size, measured with downscaling and
    ///    upscaling)
    public static let version = 4
    /// Source size of the rows "2160p@…"
    public static let source2160 = (3840, 2160)
    /// Warm-up: this many calls and this long, unscored (after `startSession` GPU/ANE first ramp up)
    public static let warmup = 4
    public static let startupS = 0.5
    /// At most this many warm-up calls (otherwise a slow processor waits too long)
    public static let warmupAtMost = 16
    /// Scored: `blocks` blocks of `jeBlock` calls; the time per pair is the median of the block means
    public static let blocks = 3
    public static let jeBlock = 8
    /// Calls per configuration without warm-up (limit for "fails": more than half errors)
    public static var calls: Int { blocks * jeBlock }
    /// Deadline per configuration (setup and calls) and for the whole probe
    public static let deadlinePerConfigurationS = 40.0
    public static let totalDeadlineS = 150.0

    /// Device model (iOS/tvOS `hw.machine`, e.g. AppleTV14,1; macOS `hw.model`, e.g. Mac16,1), with a suffix in the
    /// Simulator
    public static var device: String {
        #if os(macOS)
        let key = "hw.model"
        #else
        let key = "hw.machine"
        #endif
        var n = 0
        sysctlbyname(key, nil, &n, nil, 0)
        var b = [CChar](repeating: 0, count: max(n, 1))
        sysctlbyname(key, &b, &n, nil, 0)
        let m = String(decoding: b.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #if targetEnvironment(simulator)
        return m + " (Simulator)"
        #else
        return m
        #endif
    }

    /// OS version with build ("Version 27.1 (Build 25B5042a)")
    public static var system: String { ProcessInfo.processInfo.operatingSystemVersionString }

    /// Runs the probe (blocking, not on the main thread). `cancel` is asked between the configurations.
    public static func runLoop(platform: AutoSmoothing.Platform = .current, classes: [ResolutionClass] = ResolutionClass.allCases,
                              modes only: [Smoothing]? = nil, cancel: @Sendable () -> Bool = { false }) -> SmoothingProbeResult {
        let t0 = Date()
        var e = SmoothingProbeResult(device: device, system: system)
        // `only`: comparison whether a mode alone measures differently than after the others (finding 206b016:
        // lowLatency on the Mac)
        let modes = only ?? AutoSmoothing(platform: platform, probe: nil).order
        for m in modes {
            for k in classes {
                if cancel() || Date().timeIntervalSince(t0) > totalDeadlineS {
                    e.complete = false
                    e.items.append(.init(mode: m.rawValue, resolutionClass: k.rawValue, reason: cancel() ? "cancelled" : "total deadline reached"))
                    continue
                }
                let r = configuration(m, k)
                e.items.append(r.item)
                if r.deadlineMissed { e.complete = false }
            }
            // 2160p at working size (task Engine 33, item 2): only if 2160p itself does not run in real time. Measured
            // as in the converter: downscale one 4K source frame per pair, processor, upscale two interpolated frames
            // to 4K.
            // If the working size already fails real time without scaling, the row is listed with a reason, without
            // measurement.
            if classes.contains(.p2160), e.item(m, .p2160)?.realtime24 != true {
                for a in ResolutionClass.p2160.workingSizes(m) where classes.contains(a) {
                    let line = ResolutionClass.p2160.line(work: a)
                    if cancel() || Date().timeIntervalSince(t0) > totalDeadlineS {
                        e.complete = false
                        e.items.append(.init(mode: m.rawValue, resolutionClass: line, reason: cancel() ? "cancelled" : "total deadline reached"))
                        continue
                    }
                    let without = e.items.first { $0.mode == m.rawValue && $0.resolutionClass == a.rawValue }
                    guard let without, without.isRunnable, without.realtime24 else {
                        var z = SmoothingProbeResult.Entry(mode: m.rawValue, resolutionClass: line, pixelFormat: without?.pixelFormat,
                                                                tenBit: without?.tenBit ?? false)
                        z.reason = "not measured: \(a.rawValue) " + (without.map { $0.isRunnable
                            ? String(format: "already %.1f ms per pair without scaling", $0.msMean ?? 0)
                            : ($0.reason ?? "does not run") } ?? "not probed")
                        e.items.append(z)
                        continue
                    }
                    var r = configuration(m, a, source: source2160)
                    r.item.resolutionClass = line
                    e.items.append(r.item)
                    if r.deadlineMissed { e.complete = false }
                }
            }
            // Measurement only (finding iPad 6, M1: highQuality 1080p 67 ms): does the mode run in real time at a
            // smaller
            // working size (960x540, upscaling afterwards)? Only if 1080p does not make it; the automatic mode does not
            // read
            // the row (there is no class "540p"), it is listed in get_smoothing for the decision.
            if m == .highQuality, classes.contains(.p1080), let z = e.item(m, .p1080), z.isRunnable, !z.realtime24,
               !cancel(), Date().timeIntervalSince(t0) <= totalDeadlineS {
                var r = configuration(m, .p1080, size: (960, 540))
                r.item.resolutionClass = "540p"
                r.item.reason = "measurement only (working size 960x540)" + (r.item.reason.map { "; " + $0 } ?? "")
                e.items.append(r.item)
            }
        }
        e.durationS = (Date().timeIntervalSince(t0) * 10).rounded() / 10
        return e
    }

    /// One configuration on its own thread with a deadline. If the deadline is missed, the thread stays behind
    /// (VideoToolbox cannot be cancelled); the result counts as not runnable.
    static func configuration(_ m: Smoothing, _ k: ResolutionClass, size: (Int, Int)? = nil, source: (Int, Int)? = nil)
        -> (item: SmoothingProbeResult.Entry, deadlineMissed: Bool) {
        final class Box: @unchecked Sendable { var e: SmoothingProbeResult.Entry? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let t = Thread {
            box.e = measure(m, k, size: size, source: source)
            done.signal()
        }
        t.qualityOfService = .userInitiated
        t.start()
        if done.wait(timeout: .now() + deadlinePerConfigurationS) == .timedOut {
            return (.init(mode: m.rawValue, resolutionClass: k.rawValue, reason: "time limit \(Int(deadlinePerConfigurationS)) s reached"), true)
        }
        return (box.e ?? .init(mode: m.rawValue, resolutionClass: k.rawValue, reason: "no result"), false)
    }

    /// Measures one configuration (blocking). With `source` (working size): the test frames have the source size in the
    /// decoder format (420v), each call downscales the new frame of the pair, computes in `size`/`k` and scales the
    /// interpolated frames back to the source size; the time per pair includes both (`msScaling` the share).
    static func measure(_ m: Smoothing, _ k: ResolutionClass, size: (Int, Int)? = nil, source: (Int, Int)? = nil) -> SmoothingProbeResult.Entry {
        var e = SmoothingProbeResult.Entry(mode: m.rawValue, resolutionClass: k.rawValue)
        #if targetEnvironment(simulator)
        e.reason = "Simulator (no API)"
        return e
        #else
        guard FrameRateConverter.available(m) else { e.reason = "not available on this device (API or isSupported)"; return e }
        let (w, h) = size ?? k.probeSize
        guard #available(macOS 15.4, iOS 26, tvOS 26, *) else { e.reason = "OS version too old"; return e }
        let p = VTFrameProcessor()
        var sourceAttributes: [String: Any] = [:], targetAttributes: [String: Any] = [:]
        let t0 = Date()
        switch m {
        case .off:
            e.reason = "mode off"; return e
        case .highQuality:
            #if os(macOS) || os(iOS)
            guard let c = VTFrameRateConversionConfiguration(frameWidth: w, frameHeight: h, usePrecomputedFlow: false,
                                                             qualityPrioritization: .normal, revision: .revision1) else {
                e.reason = "configuration rejected"; return e
            }
            sourceAttributes = c.sourcePixelBufferAttributes; targetAttributes = c.destinationPixelBufferAttributes
            do { try p.startSession(configuration: c) } catch { e.reason = "startSession \((error as NSError).code)"; return e }
            #else
            e.reason = "not available on tvOS"; return e
            #endif
        case .lowLatency:
            guard #available(macOS 26, iOS 26, tvOS 26, *) else { e.reason = "needs 26"; return e }
            if #available(macOS 27, iOS 27, tvOS 27, *) {
                if let maxPx = VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 1), w * h > maxPx {
                    e.reason = "at most \(maxPx) pixels"; return e
                }
            } else if w * h > 2_073_600 {
                e.reason = "at most 1080p"; return e
            }
            guard let c = VTLowLatencyFrameInterpolationConfiguration(frameWidth: w, frameHeight: h, numberOfInterpolatedFrames: 2) else {
                e.reason = "configuration rejected"; return e
            }
            sourceAttributes = c.sourcePixelBufferAttributes; targetAttributes = c.destinationPixelBufferAttributes
            do { try p.startSession(configuration: c) } catch { e.reason = "startSession \((error as NSError).code)"; return e }
        }
        e.setupDurationMs = (Date().timeIntervalSince(t0) * 1000).rounded()
        defer {
            // As in the converter: endSession only some time after the last call (otherwise a crash in VideoToolbox)
            Thread.sleep(forTimeInterval: 0.5)
            p.endSession()
        }
        let format = (sourceAttributes[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value
            ?? (sourceAttributes[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber])?.first?.uint32Value
        guard let format else { e.reason = "no pixel format"; return e }
        e.pixelFormat = DecoderProbe.fourCC(format)
        e.tenBit = Self.tenBit(format)
        let scaler: ProbeScaler?
        if let (qw, qh) = source {
            guard let s = ProbeScaler(source: (qw, qh), work: (w, h), processorFormat: format, processorAttributes: sourceAttributes)
            else { e.reason = "scaler for \(qw)x\(qh) -> \(w)x\(h) not set up"; return e }
            scaler = s
        } else { scaler = nil }
        guard let a = scaler?.a ?? image(format, w, h, shift: 0, attribute: sourceAttributes),
              let b = scaler?.b ?? image(format, w, h, shift: 8, attribute: sourceAttributes) else { e.reason = "test frame not created"; return e }
        var targets: [CVPixelBuffer] = []
        for _ in 0..<2 {
            var pb: CVPixelBuffer?
            var attr = targetAttributes
            attr[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
            CVPixelBufferCreate(kCFAllocatorDefault, w, h,
                                (targetAttributes[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value ?? format,
                                attr as CFDictionary, &pb)
            guard let pb else { e.reason = "target buffer not created"; return e }
            targets.append(pb)
        }
        let duration = CMTime(value: 1001, timescale: 24000)
        var times: [Double] = []
        var blockMeans: [Double] = []
        var errorKinds: [String: Int] = [:]
        var i = 0
        // Warm-up (unscored): at least `warmup` calls and `startupS`
        let warmupBegin = Date()
        var succeeded = 0
        while i < warmupAtMost, i < warmup || Date().timeIntervalSince(warmupBegin) < startupS {
            let (x, y) = i % 2 == 0 ? (a, b) : (b, a)
            switch scaled(scaler, x, y, targets, { x, y in call(p, m, x, y, pts: CMTimeMultiply(duration, multiplier: Int32(i)), duration: duration, targets: targets, first: i == 0) }) {
            case .success: succeeded += 1
            case .failure(let f): errorKinds[f.text, default: 0] += 1
            }
            i += 1
            // If every call fails (-19730 at 1080p on the iPad M1), stop warming up
            if i >= warmup, succeeded == 0 { break }
        }
        e.warmupCalls = i
        for _ in 0..<blocks {
            var block: [Double] = []
            for _ in 0..<jeBlock {
                let (x, y) = i % 2 == 0 ? (a, b) : (b, a)
                switch scaled(scaler, x, y, targets, { x, y in call(p, m, x, y, pts: CMTimeMultiply(duration, multiplier: Int32(i)), duration: duration, targets: targets, first: i == 0) }) {
                case .success(let ms):
                    e.calls += 1
                    block.append(ms)
                case .failure(let f):
                    e.failure += 1
                    errorKinds[f.text, default: 0] += 1
                }
                i += 1
            }
            times += block
            if !block.isEmpty { blockMeans.append(block.reduce(0, +) / Double(block.count)) }
        }
        // Reason with the processor's error code (finding 206b016: lowLatency on the Mac "fails", without a code)
        let codes = errorKinds.sorted { $0.value > $1.value }.map { "\($0.key) x\($0.value)" }.joined(separator: ", ")
        guard !times.isEmpty, e.failure * 2 <= calls else {
            e.reason = "processor fails (\(e.failure) of \(calls) calls\(codes.isEmpty ? "" : ": " + codes))"
            if m == .lowLatency {
                // Finding iPad 377e001 and testmac: -19730 on every call. With 2 interpolated frames the processor only
                // offers
                // the points 0.25/0.5/0.75 (2^n - 1, header); 0.4/0.8 ran on the M5 Max. Cross-check on the grid so the
                // device tells whether the phases are the cause (row stays not runnable, playback uses 0.4/0.8).
                var ok = 0, ms: [Double] = [], gf: [String: Int] = [:]
                for i in 0..<8 {
                    let (x, y) = i % 2 == 0 ? (a, b) : (b, a)
                    switch call(p, m, x, y, pts: CMTimeMultiply(duration, multiplier: Int32(calls + i)), duration: duration, targets: targets,
                                  first: i == 0, phases: [0.25, 0.75]) {
                    case .success(let t): ok += 1; if i >= 2 { ms.append(t) }
                    case .failure(let f): gf[f.text, default: 0] += 1
                    }
                }
                e.reason! += ok > 0
                    ? String(format: "; grid phases 0.25/0.75: %d of 8 ok, %.1f ms", ok, ms.isEmpty ? 0 : ms.reduce(0, +) / Double(ms.count))
                    : "; grid phases 0.25/0.75: same (" + gf.map { "\($0.key) x\($0.value)" }.joined(separator: ", ") + ")"
            }
            return e
        }
        if !codes.isEmpty { e.reason = "individual errors: " + codes }
        if let sk = scaler, sk.n > 0 { e.msScaling = (sk.msSum / Double(sk.n) * 10).rounded() / 10 }
        // Median of the block means: a block with a spike, clock change or thermals does not shift the number
        let medium = Self.median(blockMeans.isEmpty ? [times.reduce(0, +) / Double(times.count)] : blockMeans)
        e.msBlocks = blockMeans.map { ($0 * 10).rounded() / 10 }
        e.msMean = (medium * 10).rounded() / 10
        e.msMax = ((times.max() ?? 0) * 10).rounded() / 10
        e.isRunnable = true
        let limit24 = 1000 / 23.976 * AutoSmoothing.realtimeShare
        e.realtime24 = medium <= limit24
        if !e.realtime24 { e.reason = String(format: "%.1f ms per pair, at most %.1f ms for 23.976 frames/s", medium, limit24) }
        return e
        #endif
    }

    /// One call with scaling (rows "2160p@…"): `x`/`y` are 4K source frames, `y` is downscaled (`x` was downscaled by
    /// the
    /// call before, as in the converter b of the pair becomes a of the next), then the interpolated frames are upscaled.
    /// Without a scaler, the call itself.
    #if !targetEnvironment(simulator)
    private static func scaled(_ s: ProbeScaler?, _ x: CVPixelBuffer, _ y: CVPixelBuffer, _ targets: [CVPixelBuffer],
                                 _ f: (CVPixelBuffer, CVPixelBuffer) -> Result<Double, CallError>) -> Result<Double, CallError> {
        guard let s else { return f(x, y) }
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let (xa, ya) = s.downscale(x, y) else { return .failure(.init(text: "downscaling failed")) }
        let ms0 = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        switch f(xa, ya) {
        case .failure(let fe): return .failure(fe)
        case .success(let ms):
            let t1 = DispatchTime.now().uptimeNanoseconds
            guard s.upscale(targets) else { return .failure(.init(text: "upscaling failed")) }
            let ms1 = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1_000_000
            s.msSum += ms0 + ms1; s.n += 1
            return .success(ms + ms0 + ms1)
        }
    }
    #endif

    /// Downscaling and upscaling for the rows "2160p@…", with the same stages as the converter (`CompactInput`
    /// with averaging when downscaling, `CompactOutput` to the source size)
    final class ProbeScaler {
        let a: CVPixelBuffer, b: CVPixelBuffer
        let intake: CompactInput
        let output: CompactOutput
        var msSum = 0.0
        var n = 0

        let width: Int
        /// Downscaled version of the new frame from the call before (the first frame in the next pair)
        private var before: CVPixelBuffer?

        init?(source: (Int, Int), work: (Int, Int), processorFormat: OSType, processorAttributes: [String: Any]) {
            let qf = CompactInput.format
            guard let a = SmoothingRealtimeProbe.image(qf, source.0, source.1, shift: 0, attribute: [:]),
                  let b = SmoothingRealtimeProbe.image(qf, source.0, source.1, shift: 8, attribute: [:]) else { return nil }
            var target = processorAttributes
            target[kCVPixelBufferPixelFormatTypeKey as String] = processorFormat
            target[kCVPixelBufferWidthKey as String] = work.0
            target[kCVPixelBufferHeightKey as String] = work.1
            guard let e = CompactInput(targetAttributes: target, sourceFormat: qf, scaling: true) else { return nil }
            var fd: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: a, formatDescriptionOut: &fd)
            guard let fd, let k = CompactOutput(width: source.0, height: source.1, formatDescription: fd, targetFormat: qf, required: true)
            else { return nil }
            self.a = a; self.b = b; intake = e; output = k; width = source.0
        }

        /// Pair for the processor. The test frames alternate, in a movie every frame is new: so the new frame is
        /// converted every time (the stage's cached conversions are discarded first), the first comes from the call
        /// before.
        func downscale(_ x: CVPixelBuffer, _ y: CVPixelBuffer) -> (CVPixelBuffer, CVPixelBuffer)? {
            intake.empty()
            guard let ya = intake.forProcessor(y), let xa = before ?? intake.forProcessor(x) else { return nil }
            before = ya
            return (xa, ya)
        }

        func upscale(_ targets: [CVPixelBuffer]) -> Bool {
            targets.allSatisfy { output.convert($0).map { CVPixelBufferGetWidth($0) == width } == true }
        }
    }

    /// Median (for an even count, the mean of the two middle values)
    static func median(_ x: [Double]) -> Double {
        let s = x.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    #if !targetEnvironment(simulator)
    /// One call with two interpolated frames (phases 0.4 and 0.8 like 23.976 -> 59.94); duration in ms or nil on error
    @available(macOS 15.4, iOS 26, tvOS 26, *)
    private static func call(_ p: VTFrameProcessor, _ m: Smoothing, _ a: CVPixelBuffer, _ b: CVPixelBuffer, pts: CMTime,
                               duration: CMTime, targets: [CVPixelBuffer], first: Bool,
                               phases: [Float] = [0.4, 0.8]) -> Result<Double, CallError> {
        guard let source = VTFrameProcessorFrame(buffer: a, presentationTimeStamp: pts),
              let next = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: CMTimeAdd(pts, duration)) else { return .failure(.init(text: "frames not built")) }
        let targetFrames = zip(targets, phases).compactMap { pb, ph in
            VTFrameProcessorFrame(buffer: pb, presentationTimeStamp: CMTimeAdd(pts, CMTimeMultiplyByFloat64(duration, multiplier: Double(ph))))
        }
        guard targetFrames.count == targets.count else { return .failure(.init(text: "target frames not built")) }
        final class Box: @unchecked Sendable { var failure: Error? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let t0 = DispatchTime.now().uptimeNanoseconds
        switch m {
        case .highQuality:
            #if os(macOS) || os(iOS)
            guard let params = VTFrameRateConversionParameters(sourceFrame: source, nextFrame: next, opticalFlow: nil,
                                                               interpolationPhase: phases, submissionMode: first ? .random : .sequential,
                                                               destinationFrames: targetFrames) else { return .failure(.init(text: "parameters rejected")) }
            p.process(parameters: params) { _, error in box.failure = error; done.signal() }
            #else
            return .failure(.init(text: "not available"))
            #endif
        case .lowLatency:
            guard #available(macOS 26, iOS 26, tvOS 26, *),
                  let params = VTLowLatencyFrameInterpolationParameters(sourceFrame: next, previousFrame: source,
                                                                        interpolationPhase: phases, destinationFrames: targetFrames) else {
                return .failure(.init(text: "parameters rejected"))
            }
            p.process(parameters: params) { _, error in box.failure = error; done.signal() }
        case .off:
            return .failure(.init(text: "off"))
        }
        guard done.wait(timeout: .now() + 2) == .success else { return .failure(.init(text: "time limit 2 s")) }
        if let f = box.failure as NSError? {
            // Code and underlying code (VM: -19740 with -6), so that a failure on the device has a reason
            var t = "\(f.code)"
            if let u = f.userInfo[NSUnderlyingErrorKey] as? NSError { t += "/\(u.code)" }
            return .failure(.init(text: t))
        }
        return .success(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
    }
    #endif

    /// Error of a call as a short text (processor code, time limit, building the parameters)
    struct CallError: Error { let text: String }

    /// Does the pixel format hold 10 bit or more per channel (for HDR10)?
    static func tenBit(_ f: OSType) -> Bool {
        [kCVPixelFormatType_64RGBAHalf, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
         kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
         kCVPixelFormatType_128RGBAFloat, kCVPixelFormatType_30RGBLEPackedWideGamut].contains(f)
    }

    /// Test frame: diagonal pattern, offset by `shift` points per frame (the processor sees motion)
    static func image(_ format: OSType, _ w: Int, _ h: Int, shift: Int, attribute: [String: Any]) -> CVPixelBuffer? {
        var attr = attribute
        attr[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
        attr.removeValue(forKey: kCVPixelBufferPixelFormatTypeKey as String)
        attr.removeValue(forKey: kCVPixelBufferWidthKey as String)
        attr.removeValue(forKey: kCVPixelBufferHeightKey as String)
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, format, attr as CFDictionary, &pb) == kCVReturnSuccess, let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let levels = max(1, CVPixelBufferGetPlaneCount(pb))
        for e in 0..<levels {
            let planar = CVPixelBufferIsPlanar(pb)
            guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pb, e) : CVPixelBufferGetBaseAddress(pb) else { continue }
            let line = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, e) : CVPixelBufferGetBytesPerRow(pb)
            let height = planar ? CVPixelBufferGetHeightOfPlane(pb, e) : CVPixelBufferGetHeight(pb)
            // Template of a row, longer than the row; each row copies from a different offset (diagonal)
            let period = 256
            var template = [UInt8](repeating: 0, count: line + period * 8)
            if format == kCVPixelFormatType_64RGBAHalf {
                // Half floats 0 ... 1 per channel (8 bytes per point)
                template.withUnsafeMutableBytes { raw in
                    let h16 = raw.bindMemory(to: UInt16.self)
                    for i in 0..<(h16.count / 4) {
                        let v = half(Float((i + shift) % period) / Float(period))
                        h16[i * 4] = v; h16[i * 4 + 1] = v; h16[i * 4 + 2] = v; h16[i * 4 + 3] = half(1)
                    }
                }
            } else if e == 0 {
                for i in 0..<template.count { template[i] = UInt8(16 + ((i + shift) % period) * 219 / period) }
            } else {
                for i in 0..<template.count { template[i] = 128 }
            }
            let step = format == kCVPixelFormatType_64RGBAHalf ? 8 : 1
            template.withUnsafeBytes { v in
                for y in 0..<height {
                    let fromPoint = ((y / 4) % period) * step
                    memcpy(base + y * line, v.baseAddress! + fromPoint, line)
                }
            }
        }
        return pb
    }

    /// Float -> IEEE 754 half (only 0 ... 1, without special cases; Float16 is missing on Intel Macs)
    static func half(_ f: Float) -> UInt16 {
        if f <= 0 { return 0 }
        let bits = f.bitPattern
        let exp = Int((bits >> 23) & 0xFF) - 127 + 15
        if exp <= 0 { return 0 }
        return UInt16(exp << 10) | UInt16((bits >> 13) & 0x3FF)
    }
}
