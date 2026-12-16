import AVFoundation
import os
import CineviaEngine
import FilmhortProtokoll
import QuartzCore
#if os(tvOS)
import AVKit
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Aktiver Anzeigemodus fuer die Diagnose (`diagnose_lesen` unter "anzeige", DIAGNOSE-Zeilen im Protokoll), damit
/// niemand am Fernseher nachsehen muss.
///
/// Nur oeffentliche Schnittstellen. Was der HDMI-Ausgang wirklich faehrt (Bildrate, Dynamikumfang), gibt tvOS nicht
/// direkt heraus: `AVDisplayCriteria` hat keine lesbaren Eigenschaften, `displayedHz`/`displayedRange` sind kein
/// oeffentliches API. Deshalb:
/// - Bildrate: gemessen am Abstand der Bildwiederholungen (CADisplayLink), das ist die Rate des Ausgangs;
///   dazu `maximumFramesPerSecond` des Bildschirms.
/// - Dynamikumfang: `currentEDRHeadroom` > 1 heisst, der Ausgang laeuft gerade im HDR-Modus (SDR liefert 1);
///   `potentialEDRHeadroom` und `AVPlayer.eligibleForHDRPlayback` sagen, ob Fernseher und Geraet HDR koennen.
/// - Kriterien: was die App selbst als `preferredDisplayCriteria` gesetzt hat (aus dem Videoformat), dazu
///   `isDisplayCriteriaMatchingEnabled` (Einstellung "Bildrate/Dynamikumfang anpassen") und
///   `isDisplayModeSwitchInProgress` samt Zahl und Dauer der Umschaltungen.
/// `AVPlayer.eligibleForHDRPlayback`, aber nie auf dem Hauptthread. Die erste Abfrage fuellt in VideoToolbox das
/// Decoder-Verzeichnis (`pthread_once`) und wartet, solange ein anderer Faden es gerade fuellt: am Mac hielt so die
/// erste `diagnose_lesen` nach dem Start den Hauptthread ueber 1 s fest, ein laufender Rollauftrag der Steuerung lief
/// dabei ab und "brach nach einer Zeile ab" (Engine 29, geklaert in Engine 30 mit `sample`). Gelesen einmal beim Start
/// im Hintergrund und neu, wenn das System eine Aenderung meldet (anderer Fernseher, HDR am Ausgang an/aus); bis dahin
/// `nil` (Diagnose: null, Einrichtungshinweis HDR: unbekannt, danach neu geprueft).
enum HDRFaehigkeit {
    private static let lager = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    nonisolated(unsafe) private static var beobachter: NSObjectProtocol?

    static var wert: Bool? { lager.withLock { $0 } }

    /// Beim Start der App (einmal)
    @MainActor static func starten() {
        guard beobachter == nil else { return }
        beobachter = NotificationCenter.default.addObserver(forName: AVPlayer.eligibleForHDRPlaybackDidChangeNotification,
                                                            object: nil, queue: nil) { _ in lesen() }
        lesen()
    }

    private static func lesen() {
        Task.detached(priority: .utility) {
            let w = AVPlayer.eligibleForHDRPlayback
            let alt = lager.withLock { x -> Bool? in defer { x = w }; return x }
            guard alt != w else { return }
            await MainActor.run { Einrichtung.geteilt?.pruefe() }
        }
    }
}

@MainActor final class Anzeigemodus {
    static let geteilt = Anzeigemodus()

    /// Was die App als Anzeigekriterien gewuenscht hat (nil: keine, also Modus fuer die Oberflaeche)
    struct Wunsch {
        let bildrate: Double
        let dynamik: String
        let breite: Int
        let hoehe: Int
    }
    private(set) var wunsch: Wunsch?
    private var wunschSeit: Date?

    private var umschaltungen = 0
    private var umschaltungBeginn: Date?
    private var letzteUmschaltungDauer: Double?
    private var letzteUmschaltungEnde: Date?

    private var messung: Messung?
    private var beobachter: [NSObjectProtocol] = []

    #if canImport(UIKit)
    /// Fenster der Videoebene (tvOS: dessen avDisplayManager); sonst das erste Fenster der App
    weak var fenster: UIWindow?
    #endif

    private init() {
        #if os(tvOS)
        let nc = NotificationCenter.default
        beobachter.append(nc.addObserver(forName: .AVDisplayManagerModeSwitchStart, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Anzeigemodus.geteilt.umschaltungBegonnen() }
        })
        beobachter.append(nc.addObserver(forName: .AVDisplayManagerModeSwitchEnd, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Anzeigemodus.geteilt.umschaltungBeendet() }
        })
        #endif
    }

    /// Letzte Ereignisse der Anzeigekriterien (Setzen, Loeschen, Umschaltung) mit Grund, fuer die Diagnose
    private(set) var ereignisse: [String] = []
    private let beginn = Date()

    private func ereignis(_ text: String) {
        Startargumente.log("ANZEIGE " + text)
        ereignisse.append(String(format: "%.1f s ", Date().timeIntervalSince(beginn)) + text)
        if ereignisse.count > 20 { ereignisse.removeFirst(ereignisse.count - 20) }
    }

    /// Laeuft gerade eine Umschaltung des HDMI-Modus? Waehrenddessen liest die App nichts vom Bildschirm und keine
    /// Pixel der Video-Ebene (Absturz am Geraet mit -hud). Ohne Ende-Meldung gilt sie nach 15 s als vorbei.
    var umschaltungLaeuft: Bool {
        if let b = umschaltungBeginn, Date().timeIntervalSince(b) < 15 { return true }
        #if os(tvOS)
        if let f = gesetztFenster, f.avDisplayManager.isDisplayModeSwitchInProgress { return true }
        #endif
        return false
    }

    private func umschaltungBegonnen() {
        umschaltungen += 1
        umschaltungBeginn = Date()
        #if os(tvOS)
        let gesetzt = gesetztFenster.map { $0.avDisplayManager.preferredDisplayCriteria != nil }
        ereignis("Umschaltung beginnt (\(umschaltungen)), Kriterien \(gesetzt == true ? "gesetzt" : "keine")")
        #else
        ereignis("Umschaltung beginnt (\(umschaltungen))")
        #endif
    }

    private func umschaltungBeendet() {
        let ende = Date()
        if let b = umschaltungBeginn { letzteUmschaltungDauer = ende.timeIntervalSince(b) }
        umschaltungBeginn = nil
        letzteUmschaltungEnde = ende
        messung?.zuruecksetzen()
        ereignis("Umschaltung beendet nach \(letzteUmschaltungDauer.map { String(format: "%.2f s", $0) } ?? "?")")
        let nummer = umschaltungen
        if messung == nil { messung = Messung() }
        messung?.abgefragt()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.nachUmschaltungPruefen()
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.umschaltungen == nummer, !self.umschaltungLaeuft else { return }
            self.messung?.abgefragt()
            let hz = self.messung?.hz.map { String(format: "%.3f Hz", $0) } ?? "keine Messung"
            self.ereignis("Nach Umschaltung \(nummer): gemessen \(hz), \(self.modusText() ?? "Modus ?")")
        }
    }

    #if os(tvOS)
    /// Was die Kriterien ausmacht; gleicher Schluessel = nichts tun (kein neues AVDisplayCriteria-Objekt, keine Umschaltung)
    private struct Schluessel: Equatable {
        let milliHz: Int, breite: Int, hoehe: Int, dynamik: String, codec: CMVideoCodecType
    }
    private var gesetzt: Schluessel?
    private var gesetztFormat: VideoFormat?
    private weak var gesetztFenster: UIWindow?
    private var loeschAuftrag: Task<Void, Never>?
    private var nachgesetzt = false
    private var setzVorgaenge = 0
    private var loeschVorgaenge = 0
    /// Aufrufe von kriterienWuenschen, auch die ohne Wirkung (frueher setzte jeder davon ein neues AVDisplayCriteria)
    private var wunschAufrufe = 0

    /// `rate`: Ausgaberate (Zielrate der Glaettung), sonst die Bildrate des Formats
    private static func schluessel(_ f: VideoFormat, rate: Double?) -> Schluessel {
        let d = f.extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        return Schluessel(milliHz: Int(((rate ?? f.frameRate ?? 0) * 1000).rounded()), breite: Int(f.dimensions.width),
                          hoehe: Int(f.dimensions.height), dynamik: dynamik(format: f, transfer: d), codec: f.codecType)
    }

    /// Kriterien fuer die laufende Wiedergabe. Genau einmal je Videoformat: Aenderungen der Oberflaeche (Leiste, Karte,
    /// Diagnose, Neuaufbau der Ansicht) rufen das wieder auf und aendern dann nichts. Ein vorgemerktes Loeschen bricht ab.
    /// `rate`: Ausgaberate, wenn sie von der Bildrate des Formats abweicht (Glaettung an: 59,94 statt 23,976); aendert
    /// sie sich waehrend der Wiedergabe, gilt das wie ein anderes Videoformat (Befund des Owners, Glaettung am Mac).
    func kriterienWuenschen(_ format: VideoFormat, rate: Double? = nil, fenster f: UIWindow, anlass: String) {
        wunschAufrufe += 1
        // Einstellung "Bildrate anpassen" aus: keine Kriterien (der Fernseher bleibt im Modus der Oberflaeche)
        guard BildrateAnpassen.eingeschaltet else {
            if gesetzt != nil { kriterienLoeschen("Einstellung Bildrate anpassen aus") }
            return
        }
        if let a = loeschAuftrag {
            a.cancel()
            loeschAuftrag = nil
            ereignis("Loeschen abgebrochen (\(anlass))")
        }
        fenster = f
        let s = Self.schluessel(format, rate: rate)
        guard s != gesetzt || gesetztFenster !== f else { return }
        let grund: String
        if let alt = gesetztFenster, alt !== f {
            alt.avDisplayManager.preferredDisplayCriteria = nil
            grund = "anderes Fenster"
        } else {
            grund = gesetzt == nil ? "Wiedergabe beginnt"
                : gesetzt.map { Schluessel(milliHz: s.milliHz, breite: $0.breite, hoehe: $0.hoehe, dynamik: $0.dynamik, codec: $0.codec) } == s
                    ? "andere Ausgaberate" : "anderes Videoformat"
        }
        setzen(format, s, f, grund: "\(grund), \(anlass)")
    }

    private func setzen(_ format: VideoFormat, _ s: Schluessel, _ f: UIWindow, grund: String) {
        if s != gesetzt { nachgesetzt = false }
        let m = f.avDisplayManager
        m.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: Float(Double(s.milliHz) / 1000),
                                                       formatDescription: format.formatDescription)
        gesetzt = s
        gesetztFormat = format
        gesetztFenster = f
        setzVorgaenge += 1
        merkeWunsch(format, rate: Double(s.milliHz) / 1000)
        ereignis(String(format: "Kriterien gesetzt %.3f Hz %@ %dx%d (Grund: %@; anpassen %@, Umschaltung %@)",
                        Double(s.milliHz) / 1000, s.dynamik, s.breite, s.hoehe, grund,
                        m.isDisplayCriteriaMatchingEnabled ? "an" : "aus", umschaltungLaeuft ? "laeuft" : "keine"))
        // Simulator: Umschaltung wie am Geraet nachstellen (Meldungen Start/Ende, 2,9 s), fuer HUD und Diagnose
        if Startargumente.gesetzt("-anzeige-umschaltung-nachstellen") {
            NotificationCenter.default.post(name: .AVDisplayManagerModeSwitchStart, object: m)
            Task {
                try? await Task.sleep(for: .seconds(2.9))
                NotificationCenter.default.post(name: .AVDisplayManagerModeSwitchEnd, object: m)
            }
        }
    }

    /// Video-Ebene aus dem Fenster, Wiedergabe-Ansicht aber noch da (Karte im Vollbild darueber): nur ins Protokoll
    func ebeneAusDemFenster() {
        guard gesetzt != nil else { return }
        ereignis("Video-Ebene aus dem Fenster (Karte darueber), Kriterien bleiben")
    }

    /// Kriterien abgeben (Wiedergabe-Ansicht geschlossen). Verzoegert um 2 s: kommt die
    /// Ebene in der Zeit zurueck (SwiftUI baut sie neu), bleibt alles, wie es ist.
    func kriterienFreigeben(grund: String, verzoegert: Bool = true) {
        guard gesetzt != nil else { return }
        loeschAuftrag?.cancel()
        guard verzoegert else { kriterienLoeschen(grund); return }
        ereignis("Loeschen in 2 s vorgemerkt (\(grund))")
        loeschAuftrag = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.kriterienLoeschen(grund)
        }
    }

    private func kriterienLoeschen(_ grund: String) {
        loeschAuftrag = nil
        gesetztFenster?.avDisplayManager.preferredDisplayCriteria = nil
        gesetzt = nil
        gesetztFormat = nil
        gesetztFenster = nil
        loeschVorgaenge += 1
        merkeWunsch(nil)
        ereignis("Kriterien geloescht (Grund: \(grund))")
    }

    /// Nach einer Umschaltung: sind die Kriterien noch da? Die App loescht sie nur ueber kriterienLoeschen (mit
    /// Logzeile); fehlen sie trotzdem, setzt sie sie einmal je Format neu und schreibt das ins Protokoll.
    private func nachUmschaltungPruefen() {
        guard let f = gesetztFenster, let s = gesetzt, let format = gesetztFormat, !umschaltungLaeuft else { return }
        guard f.avDisplayManager.preferredDisplayCriteria == nil else { return }
        if nachgesetzt {
            ereignis("Kriterien nach der Umschaltung leer (nicht von der App), schon einmal neu gesetzt: bleibt so")
        } else {
            nachgesetzt = true
            setzen(format, s, f, grund: "nach der Umschaltung leer, nicht von der App geloescht")
        }
    }
    #else
    private func nachUmschaltungPruefen() {}
    #endif

    /// Wunsch fuer die Diagnose merken
    private func merkeWunsch(_ format: VideoFormat?, rate: Double? = nil) {
        if let format {
            let d = format.extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String
            wunsch = Wunsch(bildrate: rate ?? format.frameRate ?? 0, dynamik: Self.dynamik(format: format, transfer: d),
                            breite: Int(format.dimensions.width), hoehe: Int(format.dimensions.height))
        } else {
            wunsch = nil
        }
        wunschSeit = Date()
    }

    private func modusText() -> String? {
        guard case .objekt(let m)? = bildschirm()["modus"], let b = m["breite"]?.ganz, let h = m["hoehe"]?.ganz else { return nil }
        return "Modus \(b)x\(h)"
    }

    private static func dynamik(format: VideoFormat, transfer: String?) -> String {
        if format.dolbyVision?.output != nil { return "dolby_vision" }
        if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { return "hdr10" }
        if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { return "hlg" }
        return "sdr"
    }

    /// Stand fuer die Diagnose. Startet beim ersten Abruf die Messung der Bildrate (laeuft, solange abgefragt wird).
    func stand() -> JSONWert {
        var o: [String: JSONWert] = [:]
        if messung == nil { messung = Messung() }
        messung?.abgefragt()
        if let hz = messung?.hz { o["gemessen_hz"] = .zahl((hz * 1000).rounded() / 1000) }

        let schirm = bildschirm()
        o.merge(schirm) { _, neu in neu }
        // Gemerkt statt auf dem Hauptthread gefragt (Engine 30: hielt diagnose_lesen nach dem Start ueber 1 s fest)
        o["hdr_moeglich"] = HDRFaehigkeit.wert.map { .bool($0) } ?? .null

        o["umschaltung_laeuft"] = .bool(umschaltungLaeuft)
        #if os(tvOS)
        if let fenster = gesetztFenster ?? fenster ?? Self.erstesFenster() {
            let m = fenster.avDisplayManager
            o["umschaltung_system"] = .bool(m.isDisplayModeSwitchInProgress)
            o["anpassen_erlaubt"] = .bool(m.isDisplayCriteriaMatchingEnabled)
            o["kriterien_gesetzt"] = .bool(m.preferredDisplayCriteria != nil)
        }
        o["kriterien_app"] = .bool(gesetzt != nil)
        o["kriterien_gesetzt_anzahl"] = .ganz(setzVorgaenge)
        o["kriterien_geloescht_anzahl"] = .ganz(loeschVorgaenge)
        o["kriterien_wunsch_aufrufe"] = .ganz(wunschAufrufe)
        o["kriterien_loeschen_vorgemerkt"] = .bool(loeschAuftrag != nil)
        #endif
        o["ereignisse"] = .liste(ereignisse.map { .text($0) })
        if let w = wunsch {
            o["kriterien"] = ["bildrate": .zahl((w.bildrate * 1000).rounded() / 1000), "dynamik": .text(w.dynamik),
                              "breite": .ganz(w.breite), "hoehe": .ganz(w.hoehe),
                              "seit_s": .zahl(Self.runde(wunschSeit.map { Date().timeIntervalSince($0) } ?? 0))]
        }
        o["umschaltungen"] = .ganz(umschaltungen)
        if let d = letzteUmschaltungDauer { o["letzte_umschaltung_s"] = .zahl(Self.runde(d)) }
        if let e = letzteUmschaltungEnde { o["seit_umschaltung_s"] = .zahl(Self.runde(Date().timeIntervalSince(e))) }
        return .objekt(o)
    }

    /// Kurzform fuer die Diagnoseanzeige
    func zeile() -> String? {
        guard case .objekt(let o) = stand() else { return nil }
        var t: [String] = []
        if case .objekt(let m)? = o["modus"], let b = m["breite"]?.ganz, let h = m["hoehe"]?.ganz { t.append("\(b)x\(h)") }
        if let hz = o["gemessen_hz"]?.zahl { t.append(String(format: "%.3f Hz", hz)) }
        if let a = o["hdr_aktiv"]?.bool { t.append(a ? "HDR" : "SDR") }
        if case .objekt(let k)? = o["kriterien"], let r = k["bildrate"]?.zahl, let d = k["dynamik"]?.text {
            t.append(String(format: "Wunsch %.3f %@", r, d))
        }
        if o["umschaltung_laeuft"]?.bool == true { t.append("schaltet um") }
        return t.isEmpty ? nil : "Anzeige " + t.joined(separator: " · ")
    }

    /// Werte des Bildschirms. Waehrend einer Umschaltung der zuletzt gelesene Stand (bildschirm_veraltet), damit nichts
    /// auf UIScreen zugreift, solange tvOS den HDMI-Modus wechselt.
    private var bildschirmZuletzt: [String: JSONWert] = [:]
    private func bildschirm() -> [String: JSONWert] {
        if umschaltungLaeuft {
            var o = bildschirmZuletzt
            o["bildschirm_veraltet"] = .bool(true)
            return o
        }
        var o: [String: JSONWert] = [:]
        #if canImport(UIKit)
        let fenster = self.fenster ?? Self.erstesFenster()
        let screen = fenster?.windowScene?.screen ?? UIScreen.main
        if let m = screen.currentMode {
            o["modus"] = ["breite": .ganz(Int(m.size.width)), "hoehe": .ganz(Int(m.size.height)),
                          "pixel_seitenverhaeltnis": .zahl(Double(m.pixelAspectRatio))]
        }
        o["max_bilder_s"] = .ganz(screen.maximumFramesPerSecond)
        o["native_groesse"] = .text("\(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height))")
        o["edr_aktuell"] = .zahl(Self.runde(screen.currentEDRHeadroom))
        o["edr_moeglich"] = .zahl(Self.runde(screen.potentialEDRHeadroom))
        o["hdr_aktiv"] = .bool(screen.currentEDRHeadroom > 1.001)
        o["farbraum"] = .text(screen.traitCollection.displayGamut == .P3 ? "p3" : "srgb")
        #elseif canImport(AppKit)
        if let s = NSScreen.main {
            o["modus"] = ["breite": .ganz(Int(s.frame.width * s.backingScaleFactor)),
                          "hoehe": .ganz(Int(s.frame.height * s.backingScaleFactor))]
            o["max_bilder_s"] = .ganz(s.maximumFramesPerSecond)
            o["edr_aktuell"] = .zahl(Self.runde(s.maximumExtendedDynamicRangeColorComponentValue))
            o["edr_moeglich"] = .zahl(Self.runde(s.maximumPotentialExtendedDynamicRangeColorComponentValue))
            o["hdr_aktiv"] = .bool(s.maximumExtendedDynamicRangeColorComponentValue > 1.001)
        }
        #endif
        bildschirmZuletzt = o
        return o
    }

    private static func runde(_ x: Double) -> Double { (x * 100).rounded() / 100 }
    private static func runde(_ x: CGFloat) -> Double { runde(Double(x)) }

    #if canImport(UIKit)
    private static func erstesFenster() -> UIWindow? {
        let szenen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return szenen.flatMap(\.windows).first { $0.isKeyWindow } ?? szenen.first?.windows.first
    }
    #endif
}

/// Misst die Rate der Bildwiederholungen am Ausgang. Laeuft nur, solange die Diagnose abgefragt wird (endet 10 s nach
/// dem letzten Abruf), und nimmt den Median der letzten Abstaende.
@MainActor private final class Messung: NSObject {
    private var abstaende: [Double] = []
    private var letzter: CFTimeInterval?
    private var letzterAbruf = Date()
    private var link: CADisplayLink?

    override init() {
        super.init()
        starte()
    }

    private func starte() {
        #if canImport(UIKit)
        let l = CADisplayLink(target: self, selector: #selector(takt(_:)))
        #else
        guard let l = NSScreen.main?.displayLink(target: self, selector: #selector(takt(_:))) else { return }
        #endif
        BildrateAnpassen.geteilt.anwenden(auf: l)
        l.add(to: .main, forMode: .common)
        link = l
    }

    func abgefragt() {
        letzterAbruf = Date()
        if link == nil { starte() }
    }

    func zuruecksetzen() {
        abstaende.removeAll()
        letzter = nil
    }

    var hz: Double? {
        guard abstaende.count >= 10 else { return nil }
        let s = abstaende.sorted()
        let m = s[s.count / 2]
        return m > 0 ? 1 / m : nil
    }

    @objc private func takt(_ l: CADisplayLink) {
        if let v = letzter {
            let d = l.timestamp - v
            // Ausreisser (verpasste Takte, Umschaltung) nicht mitzaehlen
            if d > 0.004, d < 0.1 {
                abstaende.append(d)
                if abstaende.count > 120 { abstaende.removeFirst(abstaende.count - 120) }
            }
        }
        letzter = l.timestamp
        if Date().timeIntervalSince(letzterAbruf) > 10 {
            l.invalidate()
            link = nil
            letzter = nil
        }
    }
}
