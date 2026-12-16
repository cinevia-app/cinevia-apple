import CineviaEngine
import FilmhortProtokoll
import Foundation
import Observation

/// Automatik der Bewegungsglaettung in der App (Auftrag Engine 18): der Kunde stellt nichts ein.
///
/// - Probe beim ersten Start je Geraet und nach jedem OS-Update (`GlaettungsEchtzeitProbe`, im Hintergrund, mit
///   Zeitgrenze), Ergebnis in `app.glaettung.probe`; unvollstaendig (Zeitgrenze) misst sie beim naechsten Start neu.
/// - Wunsch `app.glaettung`: `automatisch` (Standard) gibt der Engine die Automatik mit der Probe; die festen Werte
///   gibt es nur unter Diagnose (Expertenwahl) und ueber die Steuerung.
/// - Laufende Messung: die Engine meldet je Wiedergabe die mittlere Prozessorzeit; sie steht als `msLaufend` an der
///   Probe, die naechste Wahl nimmt die hoehere Zahl (Befund 68af257: 35 ms je Paar in der Wiedergabe).
/// - Befund testmac 11.11.2026 (eine kranke Nacht hielt die Automatik dauerhaft auf aus): kranke Laeufe zaehlen nicht
///   (`GlaettungsMessung.krank`), die laufende Messung altert (Neustart des Geraets, 7 Tage, ohne Datum), und sperrt sie
///   einen Modus, den die Probe erlaubt, versucht die Automatik nach 12 Stunden einen Messlauf (`GlaettungsMesslauf`).
@MainActor @Observable
final class GlaettungsDienst {
    static let geteilt = GlaettungsDienst()
    static let schluesselProbe = "app.glaettung.probe"
    /// Verzoegerung nach dem Start: der Start der App (Mediathek, Poster) bekommt die GPU zuerst
    static let startVerzugS = 3.0

    private(set) var probe: GlaettungsProbeErgebnis?
    private(set) var laeuft = false
    @ObservationIgnored private weak var engine: PlaybackEngine?
    /// Energie (Energie.swift): gelernter Verbrauch dieses Geraets mit und ohne Glaettung; `Basis` = Stand beim Start der App
    var verbrauch = StromVerbrauch()
    @ObservationIgnored var verbrauchBasis = StromVerbrauch()
    var verbrauchEngine: PlaybackEngine? { engine }
    @ObservationIgnored private weak var einstellungen: AppEinstellungen?
    @ObservationIgnored private var defaults: UserDefaults = .standard

    /// Gilt die gemerkte Probe fuer dieses Geraet und System?
    var probeGilt: Bool {
        probe?.gilt(geraet: GlaettungsEchtzeitProbe.geraet, system: GlaettungsEchtzeitProbe.system) == true
    }

    /// Wunsch nur fuer diesen Start (Startargument `-glaettung`), nicht gemerkt; gilt vor dem gemerkten, bis die
    /// Expertenwahl oder die Steuerung einen setzt (sonst setzte die Probe nach ihrem Ende den gemerkten wieder)
    private(set) var startWunsch: GlaettungsWunsch?

    var wunsch: GlaettungsWunsch { startWunsch ?? GlaettungsWunsch(rawValue: einstellungen?.glaettung ?? "") ?? .automatisch }

    /// Beim Start der App: gemerkte Probe laden, Wunsch an die Engine, Probe planen, laufende Messung empfangen
    func verbinden(engine: PlaybackEngine, einstellungen: AppEinstellungen, defaults: UserDefaults = .standard) {
        self.engine = engine
        self.einstellungen = einstellungen
        self.defaults = defaults
        if Startargumente.glaettungHDRAchtBit {
            GlaettungsAutomatik.hdrAchtBitInArbeitsgroesse = true
            Startargumente.log("GLAETTUNG Testbetrieb: HDR aus 2160p mit 8-Bit-Zwischenbildern erlaubt")
        }
        if let d = defaults.data(forKey: Self.schluesselProbe) { probe = try? JSONDecoder().decode(GlaettungsProbeErgebnis.self, from: d) }
        if var p = probe {
            let weg = p.laufendeAltern(boot: GlaettungsMesslauf.geraetStart)
            if !weg.isEmpty {
                probe = p
                speichern()
                for w in weg { Startargumente.log("GLAETTUNG laufende Messung verworfen: \(w)") }
            }
        }
        engine.prozessorMessung = { [weak self] m in self?.messungMerken(m) }
        verbrauchVerbinden(engine: engine, defaults: defaults)
        anwenden()
        if !probeGilt || Startargumente.gesetzt("-glaettungsprobe-neu") {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.startVerzugS))
                self?.probeStarten()
            }
        }
    }

    /// Wunsch an die Engine (bei automatisch mit der Probe). Reihenfolge: erst den festen Modus, dann die Automatik
    /// setzen bzw. loesen, damit die Engine hoechstens einmal neu aufsetzt.
    func anwenden() {
        guard let engine else { return }
        let w = wunsch
        if let fest = w.fest {
            engine.glaettung = BildratenWandler.verfuegbar(fest) ? fest : .aus
            engine.automatik = nil
        } else {
            engine.automatik = GlaettungsAutomatik(probe: probeGilt ? probe : nil, probeLaeuft: laeuft)
        }
    }

    /// Wunsch fuer diesen Start, ohne den gemerkten zu aendern (Startargument `-glaettung`)
    func nurDiesenStart(_ w: GlaettungsWunsch) {
        startWunsch = w
        anwenden()
    }

    /// Wunsch setzen (Expertenwahl, Steuerung)
    func setzeWunsch(_ w: GlaettungsWunsch) {
        startWunsch = nil
        einstellungen?.glaettung = w.rawValue
        anwenden()
    }

    /// Detailseite: Prozessor-Modelle fuer die Fassungen des Titels vorwaermen (Engine `vorwaermen`, Auftrag Engine 28
    /// Punkt 2). Die erste Einrichtung einer Groesse dauert (Apple TV 1,44 s fuer 720x576, das System uebersetzt das
    /// Modell); bis zum Druck auf Abspielen ist sie meist durch, und das System merkt sie sich ueber Neustarts der App.
    /// Nur Fassungen, die dieses Geraet selbst dekodiert; Dolby Vision und Quellen ab 48 Bildern/s waehlt die Automatik ab.
    func vorwaermen(_ fassungen: [Datei]) {
        guard let engine, !laeuft else { return }
        let quellen = fassungen.compactMap(Self.quelle)
        let neu = engine.vorwaermen(quellen)
        if !neu.isEmpty { Startargumente.log("GLAETTUNG vorwaermen: \(neu.map(\.description).joined(separator: ", "))") }
    }

    static func quelle(_ d: Datei) -> GlaettungsQuelle? {
        guard let v = d.technik.video, v.breite > 0, v.hoehe > 0,
              v.codec == .h264 || v.codec == .hevc || (v.codec == .mpeg2 && DVDFassung.kannMPEG2) else { return nil }
        let dv = v.hdr.contains { $0 == .dv5 || $0 == .dv7 || $0 == .dv8 }
        let hdr = !dv && v.hdr.contains { $0 == .hdr10 || $0 == .hdr10plus || $0 == .hlg }
        return GlaettungsQuelle(breite: v.breite, hoehe: v.hoehe, fps: v.bildrate, hdr: hdr, dolbyVision: dv)
    }

    /// Probe im Hintergrund (Zeitgrenze in `GlaettungsEchtzeitProbe`); laeuft schon eine, nichts tun
    func probeStarten() {
        guard !laeuft else { return }
        laeuft = true
        anwenden()
        Startargumente.log("GLAETTUNGSPROBE Start (\(GlaettungsEchtzeitProbe.geraet), \(GlaettungsEchtzeitProbe.system))")
        Task.detached(priority: .utility) {
            let ergebnis = GlaettungsEchtzeitProbe.laufen()
            await MainActor.run { GlaettungsDienst.geteilt.probeFertig(ergebnis) }
        }
    }

    private func probeFertig(_ e: GlaettungsProbeErgebnis) {
        laeuft = false
        // Laufende Messungen der alten Probe uebernehmen, wenn Geraet und System gleich sind (nur die Probe ist neu)
        var neu = e
        if let alt = probe, alt.geraet == e.geraet, alt.system == e.system {
            for i in neu.eintraege.indices {
                guard let a = alt.eintraege.first(where: { $0.modus == neu.eintraege[i].modus && $0.klasse == neu.eintraege[i].klasse }) else { continue }
                neu.eintraege[i].msLaufend = a.msLaufend
                neu.eintraege[i].msLaufendDatum = a.msLaufendDatum
                neu.eintraege[i].msLaufendBoot = a.msLaufendBoot
                neu.eintraege[i].msLaufendGeprueft = a.msLaufendGeprueft
                neu.eintraege[i].msLaufendVerworfen = a.msLaufendVerworfen
            }
        }
        probe = neu
        speichern()
        for z in e.eintraege {
            Startargumente.log("GLAETTUNGSPROBE \(z.modus) \(z.klasse): lauffaehig=\(z.lauffaehig) ms=\(z.msMittel.map { String(format: "%.1f", $0) } ?? "-")"
                               + " echtzeit=\(z.echtzeit24) 10bit=\(z.zehnBit)\(z.grund.map { " (\($0))" } ?? "")")
        }
        Startargumente.log("GLAETTUNGSPROBE fertig in \(e.dauerS) s, vollstaendig=\(e.vollstaendig)")
        anwenden()
    }

    /// Laufende Messung einer Wiedergabe an der Probe merken; eine kranke nur als verworfen (Diagnose), sie zaehlt nicht
    func messungMerken(_ m: GlaettungsMessung, jetzt: Date = Date()) {
        // Zeile der Probe: Klasse, in Arbeitsgroesse aus 2160p "2160p@720p" (mit Skalierung gemessen, Engine 33)
        guard var p = probe, let i = p.eintraege.firstIndex(where: { $0.modus == m.modus.rawValue && $0.klasse == m.zeile }) else { return }
        p.eintraege[i].msLaufendGeprueft = jetzt
        if let krank = m.krank {
            p.eintraege[i].msLaufendVerworfen = String(format: "%.1f ms: %@", m.ms, krank)
            Startargumente.log("GLAETTUNG laufende Messung \(m.modus.rawValue) \(m.zeile): \(m.ms) ms je Paar verworfen (\(krank))")
        } else {
            p.eintraege[i].msLaufend = m.ms
            p.eintraege[i].msLaufendDatum = jetzt
            p.eintraege[i].msLaufendBoot = GlaettungsMesslauf.geraetStart
            Startargumente.log("GLAETTUNG laufende Messung \(m.modus.rawValue) \(m.zeile): \(m.ms) ms je Paar (\(m.aufrufe) Aufrufe)")
        }
        probe = p
        speichern()
        // Fuer die naechste Wiedergabe; die laufende entscheidet selbst (Weiche)
        if wunsch == .automatisch, let engine, engine.automatik != nil {
            engine.automatikOhneNeustart(GlaettungsAutomatik(probe: probeGilt ? p : nil, probeLaeuft: laeuft))
        }
    }

    private func speichern() {
        if let p = probe, let d = try? JSONEncoder().encode(p) { defaults.set(d, forKey: Self.schluesselProbe) }
    }

    /// Zeilen fuer die Diagnose-Ansicht und die Steuerung
    var probeZeilen: [GlaettungsProbeErgebnis.Eintrag] { probe?.eintraege ?? [] }
}
