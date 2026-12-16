import AVFoundation
import Foundation

/// Eingriffe in den Ton waehrend der Wiedergabe zaehlen (Spike AC-3, Knacken am Apple TV): jede Aenderung der Rate des
/// Synchronizers (Start, Pause, Puffern, Wiedergaberate), jedes Setzen des Takts (Spulen, Neuaufsetzen), jede Aenderung
/// der Lautstaerke des Renderers (Schlummer blendet aus) und des Tonversatzes. Jede ist ein moeglicher Knackser; im
/// ruhigen Lauf soll keine vorkommen. `ENGINE_TONPROTOKOLL=1` druckt jede Aenderung.
public struct TonRegelung: Sendable, Codable, Equatable {
    public enum Art: String, Sendable, Codable, CaseIterable {
        case rate, takt, lautstaerke, versatz
    }

    /// Seit dem Oeffnen der Engine je Art
    public var gesamt: [String: Int] = [:]
    /// In den letzten 60 s je Art
    public var minute: [String: Int] = [:]
    /// Davon waehrend der Wiedergabe: Rate auf 0 und zurueck, weil der Vorsprung fehlte (Puffern), in den letzten 60 s
    public var pufferMinute = 0
    /// Time-Pitch-Algorithmus des Audio-Renderers (`spectral` ist bei Rate 1,0 bitgenau, Spike AC-3)
    public var algorithmus = ""
    /// Die letzten Eingriffe ("12.3 s rate 1→0 puffern")
    public var letzte: [String] = []

    /// Kurzform fuer HUD und Log: "Rate 2 · Takt 1 · Lautst. 0 · Versatz 0 je min (Puffern 0) · spectral"
    public var zeile: String {
        let m = { (a: Art) in self.minute[a.rawValue] ?? 0 }
        return "Rate \(m(.rate)) · Takt \(m(.takt)) · Lautst. \(m(.lautstaerke)) · Versatz \(m(.versatz)) je min"
            + " (Puffern \(pufferMinute)) · \(algorithmus)"
    }
}

/// Zaehler der Engine (MainActor) fuer `TonRegelung`
struct TonRegelungZaehler {
    private var ereignisse: [(zeit: Date, art: TonRegelung.Art, puffern: Bool)] = []
    private var gesamt: [TonRegelung.Art: Int] = [:]
    private var letzte: [String] = []
    var algorithmus = ""
    let protokoll = ProcessInfo.processInfo.environment["ENGINE_TONPROTOKOLL"] == "1"

    mutating func zaehle(_ art: TonRegelung.Art, bei stelle: Double, _ text: String, puffern: Bool = false) {
        let jetzt = Date()
        ereignisse.append((jetzt, art, puffern))
        ereignisse.removeAll { jetzt.timeIntervalSince($0.zeit) > 60 }
        gesamt[art, default: 0] += 1
        let zeile = String(format: "%.1f s ", stelle.isFinite ? stelle : 0) + "\(art.rawValue) \(text)"
        letzte.append(zeile)
        if letzte.count > 8 { letzte.removeFirst(letzte.count - 8) }
        if protokoll { print("[Ton] \(zeile)") }
    }

    var stand: TonRegelung {
        let jetzt = Date()
        let frisch = ereignisse.filter { jetzt.timeIntervalSince($0.zeit) <= 60 }
        var r = TonRegelung()
        for a in TonRegelung.Art.allCases {
            r.gesamt[a.rawValue] = gesamt[a] ?? 0
            r.minute[a.rawValue] = frisch.filter { $0.art == a }.count
        }
        r.pufferMinute = frisch.filter(\.puffern).count
        r.algorithmus = algorithmus
        r.letzte = letzte
        return r
    }

    /// `ENGINE_TONALGORITHMUS=spectral|timeDomain|varispeed` (Messung); Standard `spectral`
    static func algorithmusAusUmgebung() -> AVAudioTimePitchAlgorithm {
        switch ProcessInfo.processInfo.environment["ENGINE_TONALGORITHMUS"] {
        case "timeDomain": .timeDomain
        case "varispeed": .varispeed
        default: .spectral
        }
    }
}
