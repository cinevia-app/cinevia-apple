import CineviaEngine
import FilmhortProtokoll
import Foundation

/// Hoertest (Lauf AM, docs/geraetetest.md): was ein Mensch am Fernseher hoert, belegen die Zahlen unter
/// `diagnose_lesen` → `hoertest`. Welcher Tonweg laeuft (DTS-Kern in der App, Dolby beim System oder selbst dekodiert),
/// die Zaehler seit dem Oeffnen (Unterlaeufe, spaet, geleert, verworfen, Spruenge) und die Eingriffe in den Ton der
/// letzten 60 s (HUD-Zeile "Eingriffe je min"). `pruefung` sagt je Punkt, ob die Zahlen stimmen; ob es knackt, sagt
/// nur das Ohr (`ohr` bleibt offen und steht im Bericht des Owners).
enum Hoertest {
    /// Tonweg aus dem Format der Engine ("DTS-Kern (Software) 48000 Hz 6 ch", "AC-3 (selbst dekodiert) …", "AC-3 …")
    static func tonweg(_ format: String?) -> String {
        guard let f = format else { return "kein_ton" }
        if f.hasPrefix("DTS-Kern") { return "dts_kern" }
        if f.contains("(selbst dekodiert)") { return "dolby_selbst" }
        if f.hasPrefix("AC-3") || f.hasPrefix("E-AC-3") { return "dolby_system" }
        return "system"
    }

    /// Block fuer `diagnose_lesen`. `tonPCM`: Einstellung "Dolby Digital selbst dekodieren" (gilt ab dem naechsten Oeffnen).
    static func stand(_ d: PlaybackDiagnostics, titelID: String?, dateiID: String?, tonPCM: Bool) -> JSONWert {
        let weg = tonweg(d.audioFormat)
        var o: [String: JSONWert] = [
            "tonweg": .text(weg), "zustand": .text(d.state), "position_s": .zahl((d.time * 10).rounded() / 10),
            "dolby_selbst_einstellung": .bool(tonPCM),
            "hinweis": .text("Zahlen seit dem Oeffnen; Eingriffe ueber die letzten 60 s (erst nach einer Minute ruhiger Wiedergabe aussagekraeftig). Ob es knackt, hoert nur ein Mensch."),
        ]
        if let t = titelID { o["titel_id"] = .text(t) }
        if let t = dateiID { o["datei_id"] = .text(t) }
        if let f = d.audioFormat { o["ton_format"] = .text(f) }
        if let dec = d.audioDecoder { o["ton_decoder"] = .text(dec) }
        // Ruhig gelaufen seit dem letzten Start oder Sprung (erstes Tonpaket danach)
        let ruhig = d.audioStart.map { max(0, d.time - $0) }
        if let r = ruhig { o["ruhig_s"] = .zahl((r * 10).rounded() / 10) }
        // Einstellung und laufender Weg passen nicht zusammen: der Film wurde vor dem Umschalten geoeffnet
        let dolby = weg == "dolby_system" || weg == "dolby_selbst"
        if dolby, tonPCM != (weg == "dolby_selbst") {
            o["neu_oeffnen"] = .text("Einstellung \(tonPCM ? "an" : "aus"), es laeuft noch \(weg): Wiedergabe neu starten")
        }
        let verworfen = d.audioBroken + d.audioDuplicate
        o["verworfen"] = .ganz(verworfen)
        var p: [String: JSONWert] = [:]
        if let ab = d.audioBuffer {
            o["unterlaeufe"] = .ganz(ab.underruns)
            o["spaet"] = .ganz(ab.late)
            o["geleert"] = .ganz(ab.autoFlushes)
            o["puffern"] = .ganz(ab.bufferingStops)
            o["spruenge"] = .ganz(ab.discontinuities)
            o["angeglichen"] = .ganz(ab.retimed)
            if let s = ab.seconds { o["tonpuffer_s"] = .zahl((s * 10).rounded() / 10) }
            p["unterlaeufe_0"] = .bool(ab.underruns == 0 && ab.late == 0)
            p["nie_geleert"] = .bool(ab.autoFlushes == 0)
            // Ein echter Sprung je paar Minuten kommt im Strom vor (Blade Runner: einer in 10 min, Lauf AG)
            p["spruenge_hoechstens_2"] = .bool(ab.discontinuities <= 2)
        }
        p["nichts_verworfen"] = .bool(verworfen == 0)
        if let r = d.tonRegelung {
            var m: [String: JSONWert] = [:]
            for a in TonRegelung.Art.allCases { m[a.rawValue] = .ganz(r.minute[a.rawValue] ?? 0) }
            m["puffern"] = .ganz(r.pufferMinute)
            o["eingriffe_min"] = .objekt(m)
            o["eingriffe_gesamt"] = .objekt(r.gesamt.mapValues { .ganz($0) })
            o["algorithmus"] = .text(r.algorithmus)
            if !r.letzte.isEmpty { o["eingriffe_letzte"] = .liste(r.letzte.suffix(5).map { .text($0) }) }
            // Start und Sprung zaehlen selbst als Eingriff: erst nach gut einer Minute ruhiger Wiedergabe pruefen
            p["eingriffe_letzte_minute_0"] = (ruhig ?? 0) < 65 ? .null
                : .bool(r.minute.values.allSatisfy { $0 == 0 } && r.pufferMinute == 0)
        }
        o["pruefung"] = .objekt(p)
        // null (noch nicht pruefbar) zaehlt nicht dagegen
        o["zahlen_gut"] = .bool(d.audioBuffer != nil && p.values.allSatisfy { $0.bool != false })
        return .objekt(o)
    }
}
