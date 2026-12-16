import Foundation
#if os(macOS)
import CoreAudio
#endif

/// Ton-Geraet ohne IO-Zyklus frueher erkennen (Auftrag Engine 22, Punkt 4; Befund 3 c730204 und cb857cb auf testmac): das
/// Tonsystem des Macs lieferte keine IO-Zyklen mehr, der Takt stand, der Waechter brauchte drei Haenger (rund 15 s und
/// mehr), bis er "ohne Ton weiter" waehlte, und sagte dem Nutzer nichts.
///
/// Die Pruefung fragt das Ausgabegeraet selbst: lebt es, laeuft es, und **schreitet seine Sample-Zeit fort**
/// (`AudioDeviceGetCurrentTime` zweimal im Abstand `fensterS`)? Steht sie, obwohl das Geraet laeuft, kommt kein IO-Zyklus.
/// Jeder Zugriff auf das Tonsystem laeuft auf einer eigenen Queue mit Zeitgrenze: ein haengendes `coreaudiod` blockiert
/// auch diese Aufrufe (testmac: `afplay` 12 s), das ist dann selbst der Befund ("antwortet nicht"). Haengt ein frueherer
/// Zugriff noch, kommt die Antwort sofort, ohne einen weiteren einzureihen.
public enum TonGeraetBefund: String, Sendable, Equatable, Codable {
    /// Sample-Zeit schreitet fort
    case ok
    /// Geraet laeuft, Sample-Zeit steht: kein IO-Zyklus
    case keinIOZyklus = "kein_io_zyklus"
    /// Geraet laeuft fuer diesen Prozess nicht (keine Sample-Zeit), obwohl der Ton spielen soll
    case laeuftNicht = "laeuft_nicht"
    /// Geraet meldet sich als nicht mehr vorhanden
    case tot
    /// Kein Standard-Ausgabegeraet
    case keinGeraet = "kein_geraet"
    /// Ein Zugriff auf das Tonsystem kam nicht innerhalb der Grenze zurueck
    case antwortetNicht = "antwortet_nicht"
    /// Plattform ohne diese Pruefung (iOS, tvOS: kein Zugriff auf das Geraet)
    case unbekannt

    /// Spricht der Befund gegen das Geraet?
    public var gestoert: Bool { self != .ok && self != .unbekannt }
}

/// Warum der Ton fehlt, fuer die Meldung an den Nutzer (die App zeigt den Text in ihrer Sprache)
public enum TonProblem: String, Sendable, Equatable {
    /// Tonausgabe antwortet nicht (Geraet ohne IO-Zyklus, auch nach der Neuwahl): Wiedergabe ohne Ton
    case antwortetNicht = "antwortet_nicht"
    /// Takt stand dreimal in einer Minute, Geraet nicht pruefbar oder in Ordnung: Wiedergabe ohne Ton
    case stehtWiederholt = "steht_wiederholt"
}

/// Ein Ausgabegeraet, wie die Pruefung es sieht
public struct TonGeraetInfo: Sendable, Equatable {
    public var id: UInt32
    public var uid: String
    public var name: String
}

/// Zugang zum Tonsystem; am Mac CoreAudio, in Tests eine Attrappe (etwa eine, die keinen IO-Zyklus liefert)
protocol TonGeraetZugang: Sendable {
    func standardGeraet() -> TonGeraetInfo?
    func lebt(_ g: TonGeraetInfo) -> Bool?
    /// Sample-Zeit des Geraets, nil wenn es nicht laeuft
    func sampleZeit(_ g: TonGeraetInfo) -> Double?
}

/// Ergebnis einer Pruefung mit Zahlen fuer die Diagnose
public struct TonGeraetPruefung: Sendable, Equatable {
    public var befund: TonGeraetBefund
    public var geraet: String?
    public var uid: String?
    /// Fortschritt der Sample-Zeit im Fenster (Samples), nil ohne Messung
    public var samples: Double?
    public var dauerMs: Double
    /// Wozu geprueft wurde (erster_io_zyklus, vor_ton_neu, vor_ohne_ton, nach_neuwahl)
    public var anlass: String
}

public final class TonGeraetPruefer: @unchecked Sendable {
    /// Abstand der beiden Sample-Zeiten; bei 48 kHz sind 250 ms rund 12 000 Samples, ein IO-Zyklus 512
    static let fensterS = 0.25
    /// Zeitgrenze je Zugriff auf das Tonsystem
    static let grenzeS = 1.0

    private let zugang: TonGeraetZugang
    private let queue = DispatchQueue(label: "filmhort.ton.geraet", qos: .userInitiated)
    private final class Zustand: @unchecked Sendable { let lock = NSLock(); var haengt = false }
    private let zustand = Zustand()

    /// Zeitgrenze dieses Pruefers (Tests unter Last geben mehr; die App nutzt `grenzeS`)
    let grenze: Double

    init(zugang: TonGeraetZugang, grenzeS: Double = TonGeraetPruefer.grenzeS) { self.zugang = zugang; grenze = grenzeS }

    /// Pruefer fuer diese Plattform: am Mac CoreAudio, sonst nil (Befund `unbekannt`)
    public static func standard() -> TonGeraetPruefer? {
        #if os(macOS)
        return TonGeraetPruefer(zugang: CoreAudioZugang())
        #else
        return nil
        #endif
    }

    /// Ein Zugriff mit Zeitgrenze; nil, wenn er nicht zurueckkam (dann gilt das Tonsystem als haengend, bis er zurueck ist)
    private func zugriff<T: Sendable>(_ op: @escaping @Sendable () -> T) async -> Antwort<T>? {
        if zustand.lock.withLock({ zustand.haengt }) { return nil }
        let k = ZugriffKasten<T>()
        let z = zustand, q = queue
        // Direkt auf der eigenen Queue, nicht ueber einen Task (der braucht einen freien Thread des Pools, siehe
        // `TaktSteuerung.aufQueue`)
        let ok = await TaktSteuerung.aufQueue(q, grenze: grenze) {
            z.lock.withLock { z.haengt = true }
            let w = op()
            z.lock.withLock { z.haengt = false }
            k.lock.withLock { k.wert = w }
        }
        guard ok, let w = k.lock.withLock({ k.wert }) else { return nil }
        return Antwort(wert: w)
    }

    /// Antwort eines Zugriffs (auch nil-Werte wie "kein Geraet" sind eine Antwort)
    struct Antwort<T> { let wert: T }

    /// Prueft das Standard-Ausgabegeraet; dauert rund `fensterS`, hoechstens etwa 2 x `grenzeS`
    public func pruefe(anlass: String) async -> TonGeraetPruefung {
        let t0 = Date()
        func ergebnis(_ b: TonGeraetBefund, _ g: TonGeraetInfo? = nil, samples: Double? = nil) -> TonGeraetPruefung {
            TonGeraetPruefung(befund: b, geraet: g?.name, uid: g?.uid, samples: samples,
                              dauerMs: (Date().timeIntervalSince(t0) * 10000).rounded() / 10, anlass: anlass)
        }
        let z = zugang
        guard let a0 = await zugriff({ z.standardGeraet() }) else { return ergebnis(.antwortetNicht) }
        guard let g = a0.wert else { return ergebnis(.keinGeraet) }
        guard let lebt = await zugriff({ z.lebt(g) }) else { return ergebnis(.antwortetNicht, g) }
        if lebt.wert == false { return ergebnis(.tot, g) }
        guard let a1 = await zugriff({ z.sampleZeit(g) }) else { return ergebnis(.antwortetNicht, g) }
        try? await Task.sleep(for: .milliseconds(Int(Self.fensterS * 1000)))
        guard let a2 = await zugriff({ z.sampleZeit(g) }) else { return ergebnis(.antwortetNicht, g) }
        // Keine Sample-Zeit: das Geraet laeuft fuer diesen Prozess nicht (`AudioDeviceGetCurrentTime` antwortet nur, wenn
        // der eigene Prozess es betreibt; `IsRunningSomewhere` gilt fuer irgendeinen und hilft hier nicht). Die Engine
        // prueft nur waehrend der Wiedergabe mit Ton, dort heisst das: der Ton-Weg kam nicht in Gang
        guard let t1 = a1.wert, let t2 = a2.wert else { return ergebnis(.laeuftNicht, g) }
        // Weniger als ein Zehntel des Erwarteten (bei 48 kHz 1200 Samples in 250 ms): kein IO-Zyklus
        let fortschritt = t2 - t1
        return ergebnis(fortschritt > 1000 ? .ok : .keinIOZyklus, g, samples: fortschritt)
    }
}

/// Ergebnis eines Zugriffs zwischen den Queues
private final class ZugriffKasten<T>: @unchecked Sendable {
    var wert: T?
    let lock = NSLock()
}

/// Was der Waechter mit dem Befund tut (rein, testbar)
enum TonGeraetSchritt: String, Sendable, Equatable {
    /// Geraet in Ordnung oder nicht pruefbar: wie bisher (Stufen des Waechters)
    case wieBisher = "wie_bisher"
    /// Geraet gestoert, noch nicht neu gewaehlt: Ausgabegeraet neu waehlen (frische UID, neuer Renderer), dann neu pruefen
    case geraetNeuWaehlen = "geraet_neu_waehlen"
    /// Geraet gestoert, auch nach der Neuwahl: ohne Ton weiter, mit Meldung an den Nutzer
    case ohneTonMitMeldung = "ohne_ton_mit_meldung"

    static func fuer(_ befund: TonGeraetBefund, schonNeuGewaehlt: Bool) -> TonGeraetSchritt {
        guard befund.gestoert else { return .wieBisher }
        return schonNeuGewaehlt ? .ohneTonMitMeldung : .geraetNeuWaehlen
    }
}

#if os(macOS)
/// CoreAudio: Standard-Ausgabegeraet, lebt, Sample-Zeit
struct CoreAudioZugang: TonGeraetZugang {
    private static func adresse(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    func standardGeraet() -> TonGeraetInfo? {
        guard let g = TonAusgabe.standardGeraet() else { return nil }
        var id = AudioDeviceID(0)
        var groesse = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = Self.adresse(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &groesse, &id) == noErr else { return nil }
        return TonGeraetInfo(id: id, uid: g.uid, name: g.name)
    }

    private func flag(_ g: TonGeraetInfo, _ s: AudioObjectPropertySelector) -> Bool? {
        var a = Self.adresse(s)
        var v = UInt32(0)
        var groesse = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(g.id, &a, 0, nil, &groesse, &v) == noErr else { return nil }
        return v != 0
    }

    func lebt(_ g: TonGeraetInfo) -> Bool? { flag(g, kAudioDevicePropertyDeviceIsAlive) }

    func sampleZeit(_ g: TonGeraetInfo) -> Double? {
        var ts = AudioTimeStamp()
        guard AudioDeviceGetCurrentTime(g.id, &ts) == noErr, ts.mFlags.contains(.sampleTimeValid) else { return nil }
        return ts.mSampleTime
    }
}
#endif
