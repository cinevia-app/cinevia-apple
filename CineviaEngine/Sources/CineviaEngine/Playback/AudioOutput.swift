#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation

/// Mac: audio follows the system's default output device (headphones plugged in, AirPods, another device in System
/// Settings) without restarting playback. Otherwise the renderer would stay on the device that was current when opening.
/// A CoreAudio observer on `kAudioHardwarePropertyDefaultOutputDevice` sets the UID of the new device on the renderer;
/// the renderer flushes itself in the process (`WasFlushedAutomatically`), and the engine re-feeds from the current
/// time. If it does not flush within 0.3 s, the engine re-feeds by itself (`neuEinspeisen`).
final class AudioOutput: @unchecked Sendable {
    private var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
    private var block: AudioObjectPropertyListenerBlock?
    private(set) var change = 0
    /// Task Engine 22, item 4: also observe the current device; if it signs off (`DeviceIsAlive` 0, for example
    /// headphones whose driver hangs), that counts as a switch: the renderer moves to the default device
    private var aliveAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive,
                                                         mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
    private var aliveBlock: AudioObjectPropertyListenerBlock?
    private var isObserving = AudioObjectID(0)

    /// `changed` runs on the main thread with the UID of the new device (nil: not readable)
    init(_ changed: @escaping @MainActor (String?, String?) -> Void) {
        let report: @Sendable () -> Void = {
            let g = Self.defaultDevice()
            DispatchQueue.main.async { MainActor.assumeIsolated { changed(g?.uid, g?.name) } }
        }
        let b: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.change += 1
            self?.observeDevice()
            report()
        }
        block = b
        aliveBlock = { [weak self] _, _ in
            guard let self, Self.isAlive(self.isObserving) == false else { return }
            self.change += 1
            report()
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, b)
        observeDevice()
    }

    deinit {
        if let block { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block) }
        if isObserving != 0, let aliveBlock { AudioObjectRemovePropertyListenerBlock(isObserving, &aliveAddress, .main, aliveBlock) }
    }

    /// Set the "alive" observer on the current default device (at start and after every switch; on .main)
    private func observeDevice() {
        guard let aliveBlock else { return }
        let new = Self.defaultDeviceID() ?? 0
        guard new != isObserving else { return }
        if isObserving != 0 { AudioObjectRemovePropertyListenerBlock(isObserving, &aliveAddress, .main, aliveBlock) }
        isObserving = new
        if new != 0 { AudioObjectAddPropertyListenerBlock(new, &aliveAddress, .main, aliveBlock) }
    }

    private static func defaultDeviceID() -> AudioObjectID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    private static func isAlive(_ id: AudioObjectID) -> Bool? {
        guard id != 0 else { return nil }
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr else { return nil }
        return v != 0
    }

    /// UID and name of the default output device
    static func defaultDevice() -> (uid: String, name: String)? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        func text(_ sel: AudioObjectPropertySelector) -> String? {
            var p = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var s: Unmanaged<CFString>?
            var g = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &p, 0, nil, &g, &s) == noErr, let s else { return nil }
            return s.takeRetainedValue() as String
        }
        guard let uid = text(kAudioDevicePropertyDeviceUID) else { return nil }
        return (uid, text(kAudioObjectPropertyName) ?? uid)
    }
}
#endif
