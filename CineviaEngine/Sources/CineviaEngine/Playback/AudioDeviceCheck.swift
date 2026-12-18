import Foundation
#if os(macOS)
import CoreAudio
#endif

/// Detect an audio device without IO cycles earlier (task Engine 22, item 4; finding 3 c730204 and cb857cb on testmac):
/// the Mac's audio system no longer delivered IO cycles, the clock stood still, the watchdog needed three stalls (around
/// 15 s and more) before it chose "continue without audio", and told the user nothing.
///
/// The check asks the output device itself: is it alive, is it running, and **does its sample time advance**
/// (`AudioDeviceGetCurrentTime` twice, `windowS` apart)? If it stands still although the device is running, no IO cycle
/// comes. Every access to the audio system runs on its own queue with a time limit: a hanging `coreaudiod` blocks these
/// calls too (testmac: `afplay` 12 s), which is then the finding itself ("not responding"). If an earlier access is still
/// hanging, the answer comes immediately without queuing another one.
public enum AudioDeviceFinding: String, Sendable, Equatable, Codable {
    /// Sample time advances
    case ok
    /// Device running, sample time stands still: no IO cycle
    case noIOCycle = "no_io_cycle"
    /// Device not running for this process (no sample time) although audio should be playing
    case notRunning = "running_not"
    /// Device reports itself as no longer present
    case tot
    /// No default output device
    case noDevice = "no_device"
    /// An access to the audio system did not return within the limit
    case notResponding = "responding_not"
    /// Platform without this check (iOS, tvOS: no access to the device)
    case unknown

    /// Does the finding count against the device?
    public var isImpaired: Bool { self != .ok && self != .unknown }
}

/// Why audio is missing, for the notice to the user (the app shows the text in its language)
public enum AudioProblem: String, Sendable, Equatable {
    /// Audio output not responding (device without IO cycle, even after reselection): playback without audio
    case notResponding = "responding_not"
    /// Clock stood still three times in one minute, device not checkable or fine: playback without audio
    case stallsRepeatedly = "stopped_repeated"
}

/// An output device as the check sees it
public struct AudioDeviceInfo: Sendable, Equatable {
    public var id: UInt32
    public var uid: String
    public var name: String
}

/// Access to the audio system; CoreAudio on the Mac, a mock in tests (for example one that delivers no IO cycle)
protocol AudioDeviceAccess: Sendable {
    func defaultDevice() -> AudioDeviceInfo?
    func isAlive(_ g: AudioDeviceInfo) -> Bool?
    /// Sample time of the device, nil if it is not running
    func sampleTime(_ g: AudioDeviceInfo) -> Double?
}

/// Result of a check with numbers for diagnostics
public struct AudioDeviceCheck: Sendable, Equatable {
    public var finding: AudioDeviceFinding
    public var device: String?
    public var uid: String?
    /// Advance of the sample time within the window (samples), nil without measurement
    public var samples: Double?
    public var durationMs: Double
    /// Why the check ran (first_io_cycle, forward_audio_new, forward_without_audio, after_reselection)
    public var occasion: String
}

public final class AudioDeviceChecker: @unchecked Sendable {
    /// Interval between the two sample times; at 48 kHz 250 ms are about 12,000 samples, one IO cycle 512
    static let windowS = 0.25
    /// Time limit per access to the audio system
    static let limitS = 1.0

    private let access: AudioDeviceAccess
    private let queue = DispatchQueue(label: "cinevia.ton.device", qos: .userInitiated)
    private final class State: @unchecked Sendable { let lock = NSLock(); var attached = false }
    private let state = State()

    /// Time limit of this checker (tests under load give more; the app uses `limitS`)
    let limit: Double

    init(access: AudioDeviceAccess, limitS: Double = AudioDeviceChecker.limitS) { self.access = access; limit = limitS }

    /// Checker for this platform: CoreAudio on the Mac, otherwise nil (finding `unknown`)
    public static func standard() -> AudioDeviceChecker? {
        #if os(macOS)
        return AudioDeviceChecker(access: CoreAudioAccess())
        #else
        return nil
        #endif
    }

    /// One access with a time limit; nil if it did not return (the audio system then counts as hanging until it returns)
    private func access<T: Sendable>(_ op: @escaping @Sendable () -> T) async -> Response<T>? {
        if state.lock.withLock({ state.attached }) { return nil }
        let k = AccessBox<T>()
        let z = state, q = queue
        // Directly on its own queue, not via a Task (that needs a free thread from the pool, see
        // `ClockControl.onQueue`)
        let ok = await ClockControl.onQueue(q, limit: limit) {
            z.lock.withLock { z.attached = true }
            let w = op()
            z.lock.withLock { z.attached = false }
            k.lock.withLock { k.value = w }
        }
        guard ok, let w = k.lock.withLock({ k.value }) else { return nil }
        return Response(value: w)
    }

    /// Answer of an access (nil values like "no device" are an answer too)
    struct Response<T> { let value: T }

    /// Checks the default output device; takes about `windowS`, at most about 2 x `limitS`
    public func check(occasion: String) async -> AudioDeviceCheck {
        let t0 = Date()
        func result(_ b: AudioDeviceFinding, _ g: AudioDeviceInfo? = nil, samples: Double? = nil) -> AudioDeviceCheck {
            AudioDeviceCheck(finding: b, device: g?.name, uid: g?.uid, samples: samples,
                              durationMs: (Date().timeIntervalSince(t0) * 10000).rounded() / 10, occasion: occasion)
        }
        let z = access
        guard let a0 = await access({ z.defaultDevice() }) else { return result(.notResponding) }
        guard let g = a0.value else { return result(.noDevice) }
        guard let isAlive = await access({ z.isAlive(g) }) else { return result(.notResponding, g) }
        if isAlive.value == false { return result(.tot, g) }
        guard let a1 = await access({ z.sampleTime(g) }) else { return result(.notResponding, g) }
        try? await Task.sleep(for: .milliseconds(Int(Self.windowS * 1000)))
        guard let a2 = await access({ z.sampleTime(g) }) else { return result(.notResponding, g) }
        // No sample time: the device is not running for this process (`AudioDeviceGetCurrentTime` only answers when
        // our own process drives it; `IsRunningSomewhere` applies to any process and does not help here). The engine
        // only checks during playback with audio, where this means: the audio path did not get going
        guard let t1 = a1.value, let t2 = a2.value else { return result(.notRunning, g) }
        // Less than a tenth of what is expected (at 48 kHz 1200 samples in 250 ms): no IO cycle
        let progress = t2 - t1
        return result(progress > 1000 ? .ok : .noIOCycle, g, samples: progress)
    }
}

/// Result of an access between the queues
private final class AccessBox<T>: @unchecked Sendable {
    var value: T?
    let lock = NSLock()
}

/// What the watchdog does with the finding (pure, testable)
enum AudioDeviceStep: String, Sendable, Equatable {
    /// Device fine or not checkable: as before (watchdog stages)
    case unchanged = "as_before"
    /// Device impaired, not yet reselected: reselect the output device (fresh UID, new renderer), then check again
    case reselectDevice = "device_new_choose"
    /// Device impaired even after reselection: continue without audio, with a notice to the user
    case withoutAudioWithNotice = "without_audio_with_message"

    static func forValue(_ finding: AudioDeviceFinding, alreadyReselected: Bool) -> AudioDeviceStep {
        guard finding.isImpaired else { return .unchanged }
        return alreadyReselected ? .withoutAudioWithNotice : .reselectDevice
    }
}

#if os(macOS)
/// CoreAudio: default output device, alive, sample time
struct CoreAudioAccess: AudioDeviceAccess {
    private static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    func defaultDevice() -> AudioDeviceInfo? {
        guard let g = AudioOutput.defaultDevice() else { return nil }
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr else { return nil }
        return AudioDeviceInfo(id: id, uid: g.uid, name: g.name)
    }

    private func flag(_ g: AudioDeviceInfo, _ s: AudioObjectPropertySelector) -> Bool? {
        var a = Self.address(s)
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(g.id, &a, 0, nil, &size, &v) == noErr else { return nil }
        return v != 0
    }

    func isAlive(_ g: AudioDeviceInfo) -> Bool? { flag(g, kAudioDevicePropertyDeviceIsAlive) }

    func sampleTime(_ g: AudioDeviceInfo) -> Double? {
        var ts = AudioTimeStamp()
        guard AudioDeviceGetCurrentTime(g.id, &ts) == noErr, ts.mFlags.contains(.sampleTimeValid) else { return nil }
        return ts.mSampleTime
    }
}
#endif
