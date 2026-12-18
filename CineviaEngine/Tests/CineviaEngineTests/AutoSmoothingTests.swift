@testable import CineviaEngine
import CoreVideo
import Foundation
import Testing

/// Automatic smoothing (task Engine 18): choice per platform, probe, size, frame rate, HDR and Dolby Vision.
/// The probe numbers are those from Spike 7 (M5 Max) and assumed ones for the Apple TV.
@Suite("Automatic smoothing")
struct AutoSmoothingTests {
    typealias E = SmoothingProbeResult.Entry

    /// "RGhA" -> OSType
    static func value(_ s: String) -> OSType { s.utf8.reduce(0) { $0 << 8 | OSType($1) } }

    static func item(_ m: Smoothing, _ k: ResolutionClass, ms: Double?, format: String, reason: String? = nil) -> E {
        E(mode: m.rawValue, resolutionClass: k.rawValue, isRunnable: ms != nil, realtime24: (ms ?? 999) <= 37.5, msMean: ms,
          msMax: ms.map { $0 * 1.5 }, calls: ms == nil ? 0 : 30, pixelFormat: format,
          tenBit: SmoothingRealtimeProbe.tenBit(Self.value(format)), reason: reason)
    }

    /// Mac as in Spike 7: highQuality 1080p 17 ms, 2160p 50 ms; lowLatency 1080p 36 ms, 2160p above the limit
    static let mac = SmoothingProbeResult(device: "Mac16,1", system: "27.1", items: [
        item(.highQuality, .p1080, ms: 17, format: "RGhA"),
        item(.highQuality, .p2160, ms: 50.4, format: "RGhA"),
        item(.lowLatency, .p1080, ms: 36.1, format: "420v"),
        item(.lowLatency, .p2160, ms: nil, format: "420v", reason: "at most 2073600 pixels"),
    ])
    /// Apple TV assumed: lowLatency 1080p 30 ms, 2160p above the limit
    static let tv = SmoothingProbeResult(device: "AppleTV14,1", system: "27.1", items: [
        item(.lowLatency, .p1080, ms: 30, format: "420v"),
        item(.lowLatency, .p2160, ms: nil, format: "420v", reason: "at most 2073600 pixels"),
    ])

    static let film1080 = SmoothingSource(width: 1920, height: 1080, fps: 23.976)
    static let film1080HDR = SmoothingSource(width: 1920, height: 1080, fps: 23.976, hdr: true)
    static let film2160HDR = SmoothingSource(width: 3840, height: 2160, fps: 23.976, hdr: true)
    static let widescreen = SmoothingSource(width: 1920, height: 800, fps: 23.976)
    static let dvd = SmoothingSource(width: 720, height: 576, fps: 25)

    @Test func macChoosesHighQualityFor1080p() {
        let a = AutoSmoothing(platform: .macOS, probe: Self.mac)
        for q in [Self.film1080, Self.film1080HDR, Self.widescreen, Self.dvd] {
            let w = a.choice(q)
            #expect(w.mode == .highQuality && w.automatic, "\(q): \(w.reason)")
        }
        #expect(a.choice(Self.film1080HDR).reason.contains("10 bit"))
    }

    @Test func mac2160pTooSlowWithoutSmoothing() {
        let w = AutoSmoothing(platform: .macOS, probe: Self.mac).choice(Self.film2160HDR)
        #expect(w.mode == .off, "\(w.reason)")
        #expect(w.reason.contains("50.4 ms") && w.reason.contains("pixels"), "\(w.reason)")
    }

    /// iPad like Mac; if highQuality is too slow, SDR takes lowLatency, HDR does not (8 bit)
    @Test func iPadFallsBackToLowLatencyOnlyWithoutHDR() {
        var p = Self.mac
        p.items[0] = Self.item(.highQuality, .p1080, ms: 45, format: "RGhA")
        p.items[2] = Self.item(.lowLatency, .p1080, ms: 20, format: "420v")
        let a = AutoSmoothing(platform: .iOS, probe: p)
        #expect(a.choice(Self.film1080).mode == .lowLatency)
        let hdr = a.choice(Self.film1080HDR)
        #expect(hdr.mode == .off && hdr.reason.contains("8 bit"), "\(hdr.reason)")
    }

    @Test func appleTVOnlyLowLatencyAndWithoutHDR() {
        let a = AutoSmoothing(platform: .tvOS, probe: Self.tv)
        #expect(a.order == [.lowLatency])
        #expect(a.choice(Self.film1080).mode == .lowLatency)
        #expect(a.choice(Self.film1080HDR).mode == .off)
        #expect(a.choice(Self.film2160HDR).mode == .off)
        // if the probe reports a 10-bit format, HDR10 may come along
        var p = Self.tv
        p.items[0] = Self.item(.lowLatency, .p1080, ms: 30, format: "x420")
        #expect(AutoSmoothing(platform: .tvOS, probe: p).choice(Self.film1080HDR).mode == .lowLatency)
    }

    @Test func dolbyVisionAndFastSourcesNever() {
        let a = AutoSmoothing(platform: .macOS, probe: Self.mac)
        let dv = a.choice(SmoothingSource(width: 1920, height: 1080, fps: 23.976, dolbyVision: true))
        #expect(dv.mode == .off && dv.reason.contains("Dolby Vision"))
        let f50 = a.choice(SmoothingSource(width: 1920, height: 1080, fps: 50))
        #expect(f50.mode == .off && f50.reason.contains("50.00"))
    }

    @Test func noProbeNoSmoothing() {
        let a = AutoSmoothing(platform: .macOS, probe: nil, isProbeRunning: true)
        let w = a.choice(Self.film1080)
        #expect(w.mode == .off && w.reason.contains("running"))
        #expect(AutoSmoothing(platform: .macOS, probe: nil).choice(Self.film1080).reason.contains("no smoothing probe"))
    }

    /// The limit depends on the source frame rate: 36 ms is enough for 24p (37.5), just not quite for 25p (36.0), not for 30p
    @Test func limitPerFrameRate() {
        var p = Self.tv
        p.items[0] = Self.item(.lowLatency, .p1080, ms: 36.5, format: "420v")
        let a = AutoSmoothing(platform: .tvOS, probe: p)
        #expect(a.choice(SmoothingSource(width: 1920, height: 1080, fps: 23.976)).mode == .lowLatency)
        #expect(a.choice(SmoothingSource(width: 1920, height: 1080, fps: 25)).mode == .off)
        #expect(a.choice(SmoothingSource(width: 1920, height: 1080, fps: 29.97)).mode == .off)
    }

    @Test func resolutionClass() {
        #expect(ResolutionClass.from(width: 1920, height: 1080) == .p1080)
        #expect(ResolutionClass.from(width: 1920, height: 800) == .p1080)
        #expect(ResolutionClass.from(width: 2048, height: 858) == .p2160)
        #expect(ResolutionClass.from(width: 3840, height: 1600) == .p2160)
        #expect(ResolutionClass.from(width: 1280, height: 720) == .p720)
        #expect(ResolutionClass.from(width: 720, height: 576) == .p720)
        #expect(ResolutionClass.from(width: 1440, height: 1080) == .p1080)
    }

    /// 720p (finding iPad 377e001): its own row when runnable; otherwise the 1080p row as before probe 2
    @Test func ownRowFor720p() {
        let film720 = SmoothingSource(width: 1280, height: 720, fps: 23.976)
        // iPad M1: highQuality 1080p 67.3 ms, lowLatency 1080p fails
        var p = SmoothingProbeResult(device: "iPad13,8", system: "26.6", items: [
            Self.item(.highQuality, .p1080, ms: 67.3, format: "RGhA"),
            Self.item(.lowLatency, .p1080, ms: nil, format: "420v", reason: "processor fails (30 of 30 calls: -19730 x30)"),
        ])
        let a = AutoSmoothing(platform: .iOS, probe: p)
        #expect(a.choice(film720).mode == .off)
        p.items.append(Self.item(.lowLatency, .p720, ms: 9, format: "420v"))
        p.items.append(Self.item(.highQuality, .p720, ms: 41, format: "RGhA"))
        let b = AutoSmoothing(platform: .iOS, probe: p)
        let w = b.choice(film720)
        #expect(w.mode == .lowLatency && w.reason.contains("720p"), "\(w.reason)")
        // 1080p: lowLatency at working size 720p (finding iPad 7, `WorkingSizeTests`)
        #expect(b.choice(Self.film1080).mode == .lowLatency && b.workingSize(forValue: .lowLatency, Self.film1080) == .p720)
        // Mac with an old probe (without 720p): 720p takes the 1080p row
        #expect(AutoSmoothing(platform: .macOS, probe: Self.mac).choice(film720).mode == .highQuality)
    }

    /// A stored probe is valid only for the same device, the same system and the same probe; incomplete ones never
    @Test func isProbeValid() throws {
        var p = Self.mac
        #expect(p.applies(device: "Mac16,1", system: "27.1"))
        #expect(!p.applies(device: "Mac16,1", system: "27.2"))
        #expect(!p.applies(device: "Mac15,3", system: "27.1"))
        p.complete = false
        #expect(!p.applies(device: "Mac16,1", system: "27.1"))
        // Codable (UserDefaults)
        let d = try JSONEncoder().encode(Self.mac)
        #expect(try JSONDecoder().decode(SmoothingProbeResult.self, from: d) == Self.mac)
    }

    @Test func wish() {
        #expect(SmoothingPreference.automatic.fixed == nil)
        #expect(SmoothingPreference.highQuality.fixed == .highQuality)
        #expect(SmoothingPreference.off.fixed == .off)
    }

    /// Probe test frame and half-float conversion (without processor)
    @Test func testFrameAndHalf() throws {
        #expect(SmoothingRealtimeProbe.half(1) == 0x3C00)
        #expect(SmoothingRealtimeProbe.half(0.5) == 0x3800)
        #expect(SmoothingRealtimeProbe.half(0) == 0)
        let a = try #require(SmoothingRealtimeProbe.image(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, 64, 32, shift: 0, attribute: [:]))
        let b = try #require(SmoothingRealtimeProbe.image(kCVPixelFormatType_64RGBAHalf, 64, 32, shift: 8, attribute: [:]))
        #expect(CVPixelBufferGetWidth(a) == 64 && CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_64RGBAHalf)
        #expect(SmoothingRealtimeProbe.tenBit(kCVPixelFormatType_64RGBAHalf))
        #expect(!SmoothingRealtimeProbe.tenBit(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange))
    }

    /// Finding 68af257: highQuality on the Mac 35 of 41.7 ms (84 %) without reserve. If lowLatency is faster, the
    /// automatic mode takes it; if it is not faster, highQuality stays (a switch would gain nothing)
    @Test func reserveSeventyPercent() {
        var p = Self.mac
        p.items[0] = Self.item(.highQuality, .p1080, ms: 35, format: "RGhA")
        p.items[2] = Self.item(.lowLatency, .p1080, ms: 22, format: "420v")
        let w = AutoSmoothing(platform: .macOS, probe: p).choice(Self.film1080)
        #expect(w.mode == .lowLatency && w.reason.contains("instead of highQuality"), "\(w.reason)")
        p.items[2] = Self.item(.lowLatency, .p1080, ms: 36, format: "420v")
        let w2 = AutoSmoothing(platform: .macOS, probe: p).choice(Self.film1080)
        #expect(w2.mode == .highQuality && w2.reason.contains("no reserve"), "\(w2.reason)")
        // HDR: lowLatency does not hold 10 bit, so highQuality despite the missing reserve
        p.items[2] = Self.item(.lowLatency, .p1080, ms: 22, format: "420v")
        #expect(AutoSmoothing(platform: .macOS, probe: p).choice(Self.film1080HDR).mode == .highQuality)
    }

    /// The running measurement (`msRunning`) counts if it is higher than the probe
    @Test func ongoingMeasurementCounts() {
        var p = Self.mac
        p.items[2] = Self.item(.lowLatency, .p1080, ms: 22, format: "420v")
        #expect(AutoSmoothing(platform: .macOS, probe: p).choice(Self.film1080).mode == .highQuality)
        p.items[0].msRunning = 35
        #expect(AutoSmoothing(platform: .macOS, probe: p).choice(Self.film1080).mode == .lowLatency)
    }

    /// Fallback during playback: only a mode that according to the probe is faster than the current one is now
    @Test func fallbackOnBurst() {
        var p = Self.mac
        p.items[2] = Self.item(.lowLatency, .p1080, ms: 30, format: "420v")
        let a = AutoSmoothing(platform: .macOS, probe: p)
        #expect(a.fallback(forValue: .highQuality, Self.film1080, runningMs: 58) == .lowLatency)
        #expect(a.fallback(forValue: .highQuality, Self.film1080, runningMs: 25) == nil)
        #expect(a.fallback(forValue: .highQuality, Self.film1080HDR, runningMs: 58) == nil)
        #expect(a.fallback(forValue: .lowLatency, Self.film1080, runningMs: 58) == .highQuality)
        #expect(AutoSmoothing(platform: .tvOS, probe: Self.tv).fallback(forValue: .lowLatency, Self.film1080, runningMs: 60) == nil)
    }

    /// Item 4: iPhone/iPad in Low Power Mode or below 20 % off power: no smoothing; Mac and Apple TV unchanged
    @Test func powerOnIPhoneAndIPad() {
        var a = AutoSmoothing(platform: .iOS, probe: Self.mac)
        #expect(a.choice(Self.film1080).mode == .highQuality)
        a.stream = SmoothingPower(lowPowerMode: true, battery: 0.8, onPower: true)
        var w = a.choice(Self.film1080)
        #expect(w.mode == .off && w.dueToPower == true && w.reason.hasPrefix("Low Power Mode"), "\(w.reason)")
        a.stream = SmoothingPower(battery: 0.15, onPower: false)
        w = a.choice(Self.film1080)
        #expect(w.mode == .off && w.dueToPower == true && w.reason.contains("battery 15 %"), "\(w.reason)")
        // on power, at 20 % or unknown (simulator): as without power info
        for s in [SmoothingPower(battery: 0.15, onPower: true), SmoothingPower(battery: 0.20, onPower: false), SmoothingPower(battery: nil, onPower: nil),
                  SmoothingPower(battery: 0.1, onPower: nil)] {
            a.stream = s
            #expect(a.choice(Self.film1080).mode == .highQuality, "\(s)")
        }
        // Dolby Vision and fast sources keep their reason
        a.stream = SmoothingPower(lowPowerMode: true)
        #expect(a.choice(SmoothingSource(width: 1920, height: 1080, fps: 59.94)).dueToPower == nil)
    }

    @Test func powerOnMacAndAppleTVHasNoEffect() {
        let empty = SmoothingPower(lowPowerMode: true, battery: 0.05, onPower: false)
        var m = AutoSmoothing(platform: .macOS, probe: Self.mac)
        m.stream = empty
        #expect(m.choice(Self.film1080).mode == .highQuality)
        var t = AutoSmoothing(platform: .tvOS, probe: Self.tv)
        t.stream = empty
        #expect(t.choice(Self.film1080).mode == .lowLatency)
        #expect(empty.reason(.macOS) == nil && empty.reason(.tvOS) == nil && empty.reason(.iOS) == "Low Power Mode")
    }

    @Test func powerDuringPlayback() {
        let s = SmoothingPower.step
        // smoothing running, Low Power Mode on: idle (without restart); off again: resume
        #expect(s("Low Power Mode", false, true, false) == .resting)
        #expect(s("Low Power Mode", true, true, false) == .none)
        #expect(s(nil, true, true, false) == .warmRestart)
        #expect(s(nil, false, true, false) == .none)
        // file without smoothing because of power: reselect on power; for another reason never
        #expect(s(nil, false, false, true) == .reselect)
        #expect(s("battery 15 %", false, false, true) == .none)
        #expect(s(nil, false, false, false) == .none)
    }

    @Test func powerFromEnvironment() {
        #expect(SmoothingPower.fromEnvironment("power_saving") == SmoothingPower(lowPowerMode: true))
        #expect(SmoothingPower.fromEnvironment("battery=0.15,mains=0") == SmoothingPower(battery: 0.15, onPower: false))
    }
}
