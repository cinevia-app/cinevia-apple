#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation

/// Mac: der Ton folgt dem Standard-Ausgabegeraet des Systems (Kopfhoerer eingesteckt, AirPods, anderes Geraet in den
/// Systemeinstellungen), ohne die Wiedergabe neu zu starten. Der Renderer bliebe sonst beim Geraet, das beim Oeffnen
/// galt. Ein CoreAudio-Beobachter auf `kAudioHardwarePropertyDefaultOutputDevice` setzt die UID des neuen Geraets am
/// Renderer; der leert sich dabei selbst (`WasFlushedAutomatically`), und die Engine speist ab der aktuellen Zeit neu
/// ein. Leert er sich nicht innerhalb von 0,3 s, speist die Engine selbst neu ein (`neuEinspeisen`).
final class TonAusgabe: @unchecked Sendable {
    private var adresse = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
    private var block: AudioObjectPropertyListenerBlock?
    private(set) var wechsel = 0
    /// Auftrag Engine 22, Punkt 4: auch das aktuelle Geraet beobachten; meldet es sich ab (`DeviceIsAlive` 0, etwa ein
    /// Kopfhoerer, dessen Treiber haengt), gilt das wie ein Wechsel: der Renderer geht auf das Standardgeraet
    private var lebtAdresse = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive,
                                                         mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
    private var lebtBlock: AudioObjectPropertyListenerBlock?
    private var beobachtet = AudioObjectID(0)

    /// `geaendert` laeuft auf dem Hauptthread mit der UID des neuen Geraets (nil: nicht lesbar)
    init(_ geaendert: @escaping @MainActor (String?, String?) -> Void) {
        let melden: @Sendable () -> Void = {
            let g = Self.standardGeraet()
            DispatchQueue.main.async { MainActor.assumeIsolated { geaendert(g?.uid, g?.name) } }
        }
        let b: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.wechsel += 1
            self?.geraetBeobachten()
            melden()
        }
        block = b
        lebtBlock = { [weak self] _, _ in
            guard let self, Self.lebt(self.beobachtet) == false else { return }
            self.wechsel += 1
            melden()
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &adresse, .main, b)
        geraetBeobachten()
    }

    deinit {
        if let block { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &adresse, .main, block) }
        if beobachtet != 0, let lebtBlock { AudioObjectRemovePropertyListenerBlock(beobachtet, &lebtAdresse, .main, lebtBlock) }
    }

    /// Beobachter fuer "lebt" auf das aktuelle Standardgeraet setzen (beim Start und nach jedem Wechsel; auf .main)
    private func geraetBeobachten() {
        guard let lebtBlock else { return }
        let neu = Self.standardID() ?? 0
        guard neu != beobachtet else { return }
        if beobachtet != 0 { AudioObjectRemovePropertyListenerBlock(beobachtet, &lebtAdresse, .main, lebtBlock) }
        beobachtet = neu
        if neu != 0 { AudioObjectAddPropertyListenerBlock(neu, &lebtAdresse, .main, lebtBlock) }
    }

    private static func standardID() -> AudioObjectID? {
        var id = AudioDeviceID(0)
        var groesse = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &groesse, &id) == noErr, id != 0 else { return nil }
        return id
    }

    private static func lebt(_ id: AudioObjectID) -> Bool? {
        guard id != 0 else { return nil }
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        var v = UInt32(0)
        var groesse = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &groesse, &v) == noErr else { return nil }
        return v != 0
    }

    /// UID und Name des Standard-Ausgabegeraets
    static func standardGeraet() -> (uid: String, name: String)? {
        var id = AudioDeviceID(0)
        var groesse = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &groesse, &id) == noErr, id != 0 else { return nil }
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
