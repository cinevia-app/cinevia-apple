import CineviaEngine
import FilmhortProtokoll
import Foundation

// Energie am iPad messen und schonen (Auftrag Engine 26, Punkt 4). Die Engine merkt waehrend der Wiedergabe Akku, Netz,
// Thermik und ob die Glaettung rechnet (`StromVerlauf`); daraus der Verbrauch in Prozent je Minute mit und ohne
// Glaettung. Die App merkt ihn je Geraet (`app.glaettung.verbrauch`) und gibt ihn der Engine zurueck: ohne Netz ruht die
// Glaettung, wenn der Akku mit ihr nicht bis zum Ende des Films reicht (`StromReichweite`, Entscheidung in docs/offen.md
// 1d). Lauf AP in docs/geraetetest.md liest die Zahlen aus `diagnose_lesen` (`strom`, auch unter `glaettung_zahlen.strom`).

extension GlaettungsDienst {
    static let schluesselVerbrauch = "app.glaettung.verbrauch"

    /// Gemerkten Verbrauch laden und der Engine geben; danach jede Minute aus dem Verlauf der laufenden Wiedergabe lernen
    func verbrauchVerbinden(engine: PlaybackEngine, defaults: UserDefaults) {
        if let d = defaults.data(forKey: Self.schluesselVerbrauch), let v = try? JSONDecoder().decode(StromVerbrauch.self, from: d) {
            verbrauchBasis = v
        }
        if let t = Startargumente.wert("-strom-verbrauch") { verbrauchBasis = Self.verbrauchAus(t) ?? verbrauchBasis }
        verbrauch = verbrauchBasis
        engine.stromVerbrauch = verbrauch
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.verbrauchLernen(defaults: defaults)
            }
        }
    }

    /// Zum Pruefen: `-strom-verbrauch mit=0.4,ohne=0.2` (Prozent je Minute, gilt als lange gemessen)
    static func verbrauchAus(_ t: String) -> StromVerbrauch? {
        var v = StromVerbrauch()
        for teil in t.split(separator: ",") {
            let kv = teil.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2, let x = Double(kv[1]), x > 0 else { continue }
            let r = StromVerbrauch.Rate(prozentJeMinute: x, minuten: 60, vom: Date())
            if kv[0] == "mit" { v.mit = r } else if kv[0] == "ohne" { v.ohne = r }
        }
        return v.mit == nil && v.ohne == nil ? nil : v
    }

    /// Verbrauch dieser App-Sitzung (Verlauf der Engine) mit dem gemerkten verrechnen; merken, wenn sich etwas tat
    func verbrauchLernen(defaults: UserDefaults = .standard, jetzt: Date = Date()) {
        guard let engine = verbrauchEngine else { return }
        let lauf = engine.stromVerlauf
        let neu = verbrauchBasis.mit(messung: lauf.verbrauch(glatt: true), glatt: true, jetzt: jetzt)
            .mit(messung: lauf.verbrauch(glatt: false), glatt: false, jetzt: jetzt)
        func zahlen(_ v: StromVerbrauch) -> [Double?] { [v.mit?.prozentJeMinute, v.mit?.minuten, v.ohne?.prozentJeMinute, v.ohne?.minuten] }
        guard zahlen(neu) != zahlen(verbrauch) else { return }
        verbrauch = neu
        engine.stromVerbrauch = neu
        if let d = try? JSONEncoder().encode(neu) { defaults.set(d, forKey: Self.schluesselVerbrauch) }
        Startargumente.log(String(format: "STROM Verbrauch gelernt: mit %@ %%/min (%.0f min), ohne %@ %%/min (%.0f min), gilt %@",
                                  neu.mit.map { String(format: "%.3f", $0.prozentJeMinute) } ?? "-", neu.mit?.minuten ?? 0,
                                  neu.ohne.map { String(format: "%.3f", $0.prozentJeMinute) } ?? "-", neu.ohne?.minuten ?? 0,
                                  neu.gilt ? "ja" : "nein"))
    }
}

@MainActor
enum Energie {
    private static func r(_ x: Double, _ stellen: Double = 1000) -> JSONWert { .zahl((x * stellen).rounded() / stellen) }

    private static func rate(_ x: StromVerbrauch.Rate?) -> JSONWert {
        guard let x else { return .null }
        return ["prozent_je_minute": r(x.prozentJeMinute), "minuten": r(x.minuten, 10), "vom": .text(VerbindungsWaechter.iso(x.vom))]
    }

    /// Fuer `diagnose_lesen` (`strom`): Stand jetzt, gelernter Verbrauch, Reichweite, Abschnitte, Thermik, Verlauf
    static func json(_ engine: PlaybackEngine, dienst: GlaettungsDienst) -> JSONWert {
        let jetzt = GlaettungsStrom.jetzt()
        let lauf = engine.stromVerlauf
        let v = dienst.verbrauch
        let beginn = lauf.proben.first?.zeit ?? Date()
        func t(_ d: Date) -> JSONWert { .zahl(d.timeIntervalSince(beginn).rounded()) }
        func prozent(_ a: Double?) -> JSONWert { a.map { .ganz(Int(($0 * 100).rounded())) } ?? .null }
        var o: [String: JSONWert] = [
            "jetzt": ["akku_prozent": prozent(jetzt.akku), "am_netz": jetzt.amNetz.map(JSONWert.bool) ?? .null,
                      "stromsparen": .bool(jetzt.stromsparen), "thermik": .text(GlaettungsSchonung.thermikJetzt())],
            // Auf diesem Geraet gelernt (ueber die Starts der App gemerkt); gilt ab 15 min je Lage und wenn Glaettung mehr kostet
            "verbrauch": ["mit": rate(v.mit), "ohne": rate(v.ohne), "mehr_prozent_je_minute": v.mehr.map { r($0) } ?? .null,
                          "gilt": .bool(v.gilt), "mindest_minuten": .zahl(StromVerbrauch.mindestMinuten)],
            "proben": .ganz(lauf.proben.count),
        ]
        // Diese App-Sitzung allein (Lauf AP: zwei Abschnitte, mit und ohne Glaettung)
        func gemessen(_ glatt: Bool) -> JSONWert {
            guard let m = lauf.verbrauch(glatt: glatt) else { return .null }
            return ["prozent_je_minute": r(m.prozentJeMinute), "minuten": r(m.minuten, 10)]
        }
        o["lauf"] = ["mit": gemessen(true), "ohne": gemessen(false)]
        // Reichweite: was der Akku jetzt noch traegt, und ob die Glaettung deswegen ruht
        var reich: [String: JSONWert] = ["ruht": .bool(engine.glaettungReichweiteRuht), "reserve_prozent": .zahl(StromReichweite.reserve * 100)]
        if let a = jetzt.akku {
            reich["mit_glaettung_min"] = StromReichweite.minutenMitGlaettung(akku: a, verbrauch: v).map { r($0, 1) } ?? .null
            reich["ohne_glaettung_min"] = StromReichweite.minutenOhneGlaettung(akku: a, verbrauch: v).map { r($0, 1) } ?? .null
        }
        if engine.duration > 0 { reich["rest_min"] = r(max(0, engine.duration - engine.currentTime) / 60, 10) }
        o["reichweite"] = .objekt(reich)
        o["abschnitte"] = .liste(lauf.abschnitte.map { a in
            ["beginn_s": t(a.beginn), "minuten": r(a.minuten, 10), "glatt": .bool(a.glatt), "am_netz": a.amNetz.map(JSONWert.bool) ?? .null,
             "akku_von": prozent(a.akkuVon), "akku_bis": prozent(a.akkuBis),
             "prozent_je_minute": a.prozentJeMinute.map { r($0) } ?? .null, "mess_minuten": r(a.messMinuten, 10)]
        })
        o["thermik"] = ["wechsel": .liste(lauf.thermikWechsel.map { ["t_s": t($0.zeit), "thermik": .text($0.thermik), "glatt": .bool($0.glatt)] }),
                        "minuten_mit": .objekt(lauf.thermikMinuten(glatt: true).mapValues { r($0, 10) }),
                        "minuten_ohne": .objekt(lauf.thermikMinuten(glatt: false).mapValues { r($0, 10) })]
        // Die letzten 120 Proben (bei 30 s Abstand eine Stunde)
        o["verlauf"] = .liste(lauf.proben.suffix(120).map { p in
            ["t_s": t(p.zeit), "akku_prozent": prozent(p.akku), "am_netz": p.amNetz.map(JSONWert.bool) ?? .null,
             "thermik": .text(p.thermik), "glatt": .bool(p.glatt)]
        })
        return .objekt(o)
    }
}
