import Darwin
import Foundation
#if os(iOS)
import UIKit
#endif

/// Wunsch der App fuer die Bewegungsglaettung (Einstellung `app.glaettung`). Standard ist `automatisch`: der Kunde stellt
/// nichts ein, die App waehlt je Wiedergabe nach Geraet, Probe und Quelle (Auftrag Engine 18, Produktziel des Owners).
/// Die festen Werte gibt es nur noch unter Diagnose (Expertenwahl) und ueber die Steuerung.
public enum GlaettungsWunsch: String, Sendable, CaseIterable, Codable {
    case automatisch, aus, niedrigeLatenz, hoheQualitaet

    /// Fester Modus, nil bei `automatisch`
    public var fest: Glaettung? { self == .automatisch ? nil : Glaettung(rawValue: rawValue) }
}

/// Groessenklasse fuer die Probe: bis 1280 x 720 (720p, auch DVD), bis 1920 Punkte Kante und
/// 2 073 600 (1080p) oder darueber (2160p). 720p hat eine eigene Zeile seit Befund iPad 377e001 (M1: hoheQualitaet
/// 1080p 67 ms, niedrigeLatenz 1080p -19730 bei jedem Aufruf): ob ein Modus kleiner geht, misst die Probe selbst.
/// Fehlt die 720p-Zeile oder laeuft sie nicht, gilt die 1080p-Zeile (dort braucht der Prozessor nie weniger).
public enum Bildklasse: String, Sendable, Codable, CaseIterable {
    case p1080 = "1080p", p2160 = "2160p", p720 = "720p"

    public static func von(breite: Int, hoehe: Int) -> Bildklasse {
        if breite > 1920 || hoehe > 1080 || breite * hoehe > 2_073_600 { return .p2160 }
        return breite <= 1280 && hoehe <= 720 ? .p720 : .p1080
    }

    /// Zeile der Probe fuer eine Quelle dieser Klasse, die in `arbeit` rechnet (Auftrag Engine 33, Punkt 2): fuer 2160p eine
    /// eigene Zeile "2160p@1080p" bzw. "2160p@720p", gemessen mit Verkleinern und Hochskalieren; 1080p in Arbeitsgroesse
    /// 720p nutzt wie bisher die 720p-Zeile (nur Prozessor). Ohne Arbeitsgroesse die Klasse selbst.
    public func zeile(arbeit: Bildklasse?) -> String {
        guard let arbeit, arbeit != self else { return rawValue }
        return self == .p2160 ? "\(rawValue)@\(arbeit.rawValue)" : arbeit.rawValue
    }

    /// Arbeitsgroessen, die fuer eine Quelle dieser Klasse in Frage kommen, groesste zuerst (2160p: 1080p, dann 720p;
    /// 1080p: 720p nur fuer niedrigeLatenz, Befund iPad 7 und Befund iPad 8 "keine Arbeitsgroesse fuer hoheQualitaet")
    public func arbeitsgroessen(_ m: Glaettung) -> [Bildklasse] {
        switch self {
        case .p2160: [.p1080, .p720]
        case .p1080: m == .niedrigeLatenz ? [.p720] : []
        case .p720: []
        }
    }

    /// Groesse, mit der die Probe misst
    public var probeGroesse: (Int, Int) {
        switch self {
        case .p720: (1280, 720)
        case .p1080: (1920, 1080)
        case .p2160: (3840, 2160)
        }
    }
}

/// Ergebnis der Glaettungsprobe (`GlaettungsEchtzeitProbe`), je Geraet und Systemversion gemerkt. Die App fuehrt sie
/// beim ersten Start und nach jedem OS-Update aus; `glaettung_lesen` nennt sie.
public struct GlaettungsProbeErgebnis: Sendable, Codable, Equatable {
    public struct Eintrag: Sendable, Codable, Equatable {
        public var modus: String
        public var klasse: String
        /// Konnte der Prozessor ueberhaupt laufen (API, isSupported, Groessengrenze, Sitzung, keine Fehler)?
        public var lauffaehig: Bool
        /// Bei 23,976 Bildern/s in Echtzeit (Mittel hoechstens `GlaettungsAutomatik.echtzeitAnteil` des Quellabstands)
        public var echtzeit24: Bool
        /// Mittlere und groesste Zeit je Bildpaar (2 Zwischenbilder), ohne die ersten Aufrufe (Anlauf)
        public var msMittel: Double?
        public var msMax: Double?
        public var aufrufe: Int
        public var fehler: Int
        /// startSession (beim ersten Mal je Groesse uebersetzt das System das Modell, 10-13 s am Mac)
        public var einrichtungMs: Double?
        /// Pixelformat, in dem der Prozessor arbeitet, und ob es 10 Bit (oder mehr) haelt (HDR10 ohne Stufen)
        public var pixelformat: String?
        public var zehnBit: Bool
        /// Mittel je Block der Probe (ab Version 3: drei Bloecke, `msMittel` ist ihr Median)
        public var msBloecke: [Double]?
        /// Ungewertete Aufrufe zum Aufwaermen (ab Version 3)
        public var aufwaermAufrufe: Int?
        /// Zeilen "2160p@1080p" und "2160p@720p" (ab Version 4): Anteil von Verkleinern (ein Quellbild je Paar) und
        /// Hochskalieren (zwei Zwischenbilder) an `msMittel`
        public var msSkalierung: Double?
        /// Warum nicht lauffaehig oder nicht in Echtzeit (deutsch, fuer die Diagnose)
        public var grund: String?
        /// Laufende Messung (Mittel je Paar ueber eine ganze Wiedergabe, die App merkt sie sich): zaehlt, wenn sie hoeher
        /// ist als die Probe (Befund des Owners: Probe misst den leeren Prozessor, die Wiedergabe braucht mehr)
        public var msLaufend: Double?
        /// Wann und in welcher Geraetelaufzeit (Startzeit des Systems, `kern.boottime`) `msLaufend` gemessen wurde. Ohne
        /// Datum, nach einem Neustart des Geraets oder nach `GlaettungsMesslauf.alterS` gilt sie nicht mehr
        /// (`GlaettungsProbeErgebnis.laufendeAltern`).
        public var msLaufendDatum: Date?
        public var msLaufendBoot: Date?
        /// Letzte Wiedergabe mit diesem Modus, auch eine kranke (fuer den Abstand der Messlaeufe)
        public var msLaufendGeprueft: Date?
        /// Zuletzt verworfene laufende Messung mit Grund (Diagnose), etwa "103.3 ms: Fenster verdeckt"
        public var msLaufendVerworfen: String?
        /// Massgebliche Zeit je Paar: die hoehere aus Probe und laufender Messung
        public var msWirksam: Double? { msMittel.map { max($0, msLaufend ?? 0) } }

        /// Messlauf faellig (Selbstheilung, Befund testmac 11.11.2026): die laufende Messung haelt den Modus ueber der
        /// Grenze, die Probe nicht, und die letzte Wiedergabe mit dem Modus liegt `GlaettungsMesslauf.abstandS` zurueck.
        /// Dann darf die naechste Wiedergabe den Modus mit der Zahl der Probe noch einmal versuchen; das Sicherheitsnetz
        /// faengt einen wirklich zu langsamen Lauf wie sonst ab, und seine Messung ersetzt die alte.
        public func messlaufFaellig(grenze: Double, jetzt: Date) -> Bool {
            guard let l = msLaufend, l > grenze, let p = msMittel, p <= grenze else { return false }
            let zuletzt = max(msLaufendDatum ?? .distantPast, msLaufendGeprueft ?? .distantPast)
            return jetzt.timeIntervalSince(zuletzt) >= GlaettungsMesslauf.abstandS
        }

        public init(modus: String, klasse: String, lauffaehig: Bool = false, echtzeit24: Bool = false, msMittel: Double? = nil,
                    msMax: Double? = nil, aufrufe: Int = 0, fehler: Int = 0, einrichtungMs: Double? = nil, pixelformat: String? = nil,
                    zehnBit: Bool = false, grund: String? = nil) {
            self.modus = modus; self.klasse = klasse; self.lauffaehig = lauffaehig; self.echtzeit24 = echtzeit24
            self.msMittel = msMittel; self.msMax = msMax; self.aufrufe = aufrufe; self.fehler = fehler
            self.einrichtungMs = einrichtungMs; self.pixelformat = pixelformat; self.zehnBit = zehnBit; self.grund = grund
        }
    }

    /// Geraetemodell (`hw.machine`, z. B. AppleTV14,1) und Systemversion: aendert sich eins, misst die App neu
    public var geraet: String
    public var system: String
    /// Version der Probe; eine neue Version (andere Messung, andere Schwelle) misst neu
    public var version: Int
    public var datum: Date
    public var dauerS: Double
    /// false: Zeitgrenze erreicht oder abgebrochen; die App misst beim naechsten Start noch einmal
    public var vollstaendig: Bool
    public var eintraege: [Eintrag]

    public init(geraet: String, system: String, version: Int = GlaettungsEchtzeitProbe.version, datum: Date = Date(),
                dauerS: Double = 0, vollstaendig: Bool = true, eintraege: [Eintrag] = []) {
        self.geraet = geraet; self.system = system; self.version = version; self.datum = datum
        self.dauerS = dauerS; self.vollstaendig = vollstaendig; self.eintraege = eintraege
    }

    /// Laufende Messungen verwerfen, die nicht mehr gelten: ohne Datum (vor dieser Regel gemerkt), aelter als
    /// `GlaettungsMesslauf.alterS` oder aus einer frueheren Laufzeit des Geraets (Neustart; `boot` mit 60 s Spiel,
    /// die Startzeit verschiebt sich mit der Uhrzeit). Gibt die verworfenen als Text zurueck (Protokoll).
    @discardableResult
    public mutating func laufendeAltern(jetzt: Date = Date(), boot: Date?) -> [String] {
        var weg: [String] = []
        for i in eintraege.indices {
            guard let ms = eintraege[i].msLaufend else { continue }
            let e = eintraege[i]
            let grund: String? = if let d = e.msLaufendDatum {
                if jetzt.timeIntervalSince(d) > GlaettungsMesslauf.alterS {
                    String(format: "aelter als %.0f Tage", GlaettungsMesslauf.alterS / 86400)
                } else if let b = boot, let mb = e.msLaufendBoot, abs(b.timeIntervalSince(mb)) > 60 {
                    "Geraet neu gestartet"
                } else if boot != nil, e.msLaufendBoot == nil { "ohne Startzeit des Geraets" } else { nil }
            } else { "ohne Datum" }
            guard let grund else { continue }
            eintraege[i].msLaufend = nil
            eintraege[i].msLaufendDatum = nil
            eintraege[i].msLaufendBoot = nil
            eintraege[i].msLaufendVerworfen = String(format: "%.1f ms: %@", ms, grund)
            weg.append("\(e.modus) \(e.klasse) \(eintraege[i].msLaufendVerworfen!)")
        }
        return weg
    }

    /// Zeile nach Schluessel ("1080p", "2160p@720p"); fuer Bildklassen wie `eintrag(_:_:)`
    public func eintrag(_ modus: Glaettung, zeile: String) -> Eintrag? {
        if let k = Bildklasse(rawValue: zeile) { return eintrag(modus, k) }
        return eintraege.first { $0.modus == modus.rawValue && $0.klasse == zeile }
    }

    public func eintrag(_ modus: Glaettung, _ klasse: Bildklasse) -> Eintrag? {
        let e = eintraege.first { $0.modus == modus.rawValue && $0.klasse == klasse.rawValue }
        // 720p ohne eigene lauffaehige Zeile (Probe vor Version 2, Zeitgrenze): die 1080p-Zeile wie bisher
        if klasse == .p720, e?.lauffaehig != true, let g = eintrag(modus, .p1080), g.lauffaehig { return g }
        return e
    }

    /// Gilt die gemerkte Probe noch fuer dieses Geraet, dieses System und diese Probe?
    public func gilt(geraet: String, system: String) -> Bool {
        vollstaendig && self.geraet == geraet && self.system == system && version == GlaettungsEchtzeitProbe.version
    }
}

/// Quelle, so weit die Wahl sie braucht (aus `VideoFormat`, in Tests direkt)
public struct GlaettungsQuelle: Sendable, Equatable {
    public var breite: Int
    public var hoehe: Int
    public var fps: Double?
    /// HDR mit PQ oder HLG (HDR10, HLG), ohne Dolby Vision
    public var hdr: Bool
    /// Dolby Vision, das die Engine als Dolby Vision ausgibt (RPU)
    public var dolbyVision: Bool

    public init(breite: Int, hoehe: Int, fps: Double?, hdr: Bool = false, dolbyVision: Bool = false) {
        self.breite = breite; self.hoehe = hoehe; self.fps = fps; self.hdr = hdr; self.dolbyVision = dolbyVision
    }

    public init(_ f: VideoFormat) {
        let dv = f.dolbyVision?.output != nil
        self.init(breite: Int(f.dimensions.width), hoehe: Int(f.dimensions.height), fps: f.frameRate,
                  hdr: !dv && f.isHDR, dolbyVision: dv)
    }
}

/// Was die Automatik (oder der feste Wunsch) fuer eine Wiedergabe gewaehlt hat und warum
public struct GlaettungsEntscheidung: Sendable, Equatable, Codable {
    public var modus: Glaettung
    /// true: von der Automatik gewaehlt; false: fester Wunsch (Expertenwahl)
    public var automatisch: Bool
    public var grund: String
    /// aus wegen Stromsparmodus oder Akku (`GlaettungsStrom`): endet der Zustand, waehlt die Engine neu
    public var wegenStrom: Bool?

    public init(modus: Glaettung, automatisch: Bool, grund: String, wegenStrom: Bool? = nil) {
        self.modus = modus; self.automatisch = automatisch; self.grund = grund; self.wegenStrom = wegenStrom
    }
}

/// Strom des Geraets fuer die Automatik (Auftrag Engine 21, Punkt 4): auf iPhone und iPad keine Glaettung im
/// Stromsparmodus oder mit weniger als 20 % Akku ohne Netz. Der Prozessor rechnet je Bildpaar auf GPU/ANE (Mac: 25-30 ms
/// je 41,7 ms); das kostet Akku, waehrend die Originalrate mit passender Kadenz ohne ihn auskommt. Am Netz, am Mac und am
/// Apple TV unveraendert. Begruendung der Schwellen in docs/offen.md 0y (4).
public struct GlaettungsStrom: Sendable, Equatable, Codable {
    public var stromsparen: Bool
    /// 0 ... 1, nil: unbekannt (Simulator, Mac ohne Akku)
    public var akku: Double?
    /// Am Netz (laedt oder voll); nil: unbekannt
    public var amNetz: Bool?

    /// Unter dieser Ladung ohne Netz keine Glaettung. 20 %: dort bietet iOS selbst den Stromsparmodus an; wer ihn
    /// ablehnt, soll trotzdem nicht fuer Zwischenbilder Akku zahlen. Ohne Netz faellt die Ladung nur, ein Pendeln um die
    /// Schwelle gibt es nicht (am Netz gilt sie nicht).
    public static let akkuGrenze = 0.20

    public init(stromsparen: Bool = false, akku: Double? = nil, amNetz: Bool? = nil) {
        self.stromsparen = stromsparen; self.akku = akku; self.amNetz = amNetz
    }

    /// Grund fuer keine Glaettung bzw. Ruhe, nil: Strom spielt keine Rolle
    public func grund(_ p: GlaettungsAutomatik.Plattform) -> String? {
        guard p == .iOS else { return nil }
        if stromsparen { return "Stromsparmodus" }
        if let a = akku, a >= 0, a < Self.akkuGrenze, amNetz == false {
            return String(format: "Akku %.0f %% ohne Netz (unter %.0f %%)", a * 100, Self.akkuGrenze * 100)
        }
        return nil
    }

    /// Was die Engine waehrend einer Wiedergabe tut, wenn sich der Strom aendert (ohne Geraet testbar)
    public enum Schritt: String, Sendable, Equatable { case keiner, ruhen, wiederanlauf, neuWaehlen }

    /// `grund`: jetzt; `ruht`: Wandler ruht schon wegen Strom; `wandler`: Glaettung laeuft (oder ruht);
    /// `ausWegenStrom`: die Wahl dieser Datei war "aus" wegen Strom
    public static func schritt(grund: String?, ruht: Bool, wandler: Bool, ausWegenStrom: Bool) -> Schritt {
        if wandler {
            if grund != nil, !ruht { return .ruhen }
            if grund == nil, ruht { return .wiederanlauf }
            return .keiner
        }
        return grund == nil && ausWegenStrom ? .neuWaehlen : .keiner
    }

    /// Zum Pruefen im Simulator (dort gibt es weder Akku noch Stromsparmodus): `GLAETTUNG_STROM` mit
    /// `stromsparen` oder `akku=0.15,netz=0`
    static func ausUmgebung(_ t: String) -> GlaettungsStrom {
        var s = GlaettungsStrom()
        for teil in t.split(separator: ",") {
            let kv = teil.split(separator: "=", maxSplits: 1).map(String.init)
            switch kv[0] {
            case "stromsparen": s.stromsparen = kv.count < 2 || kv[1] != "0"
            case "akku": s.akku = kv.count > 1 ? Double(kv[1]) : nil
            case "netz": s.amNetz = kv.count > 1 ? kv[1] != "0" : nil
            default: break
            }
        }
        return s
    }

    /// Stand des Geraets jetzt
    @MainActor public static func jetzt() -> GlaettungsStrom {
        if let t = ProcessInfo.processInfo.environment["GLAETTUNG_STROM"] { return ausUmgebung(t) }
        #if os(iOS)
        let d = UIDevice.current
        if !d.isBatteryMonitoringEnabled { d.isBatteryMonitoringEnabled = true }
        let akku = d.batteryLevel < 0 ? nil : Double(d.batteryLevel)
        let netz: Bool? = switch d.batteryState {
        case .unknown: nil
        case .unplugged: false
        default: true
        }
        return GlaettungsStrom(stromsparen: ProcessInfo.processInfo.isLowPowerModeEnabled, akku: akku, amNetz: netz)
        #elseif os(macOS)
        return GlaettungsStrom(stromsparen: ProcessInfo.processInfo.isLowPowerModeEnabled)
        #else
        return GlaettungsStrom()
        #endif
    }
}

/// Wahl der Glaettung je Wiedergabe, ohne Einstellung des Kunden.
///
/// Regeln (Auftrag Engine 18, Begruendung in docs/offen.md 0v):
/// - Dolby Vision nie (der zweite Weg dekodiert selbst, die RPU ginge verloren).
/// - Quellen ab 48 Bildern/s nie (schon fluessig).
/// - Je Plattform eine bevorzugte Reihenfolge: Mac und iPad/iPhone `hoheQualitaet`, dann `niedrigeLatenz`; Apple TV nur
///   `niedrigeLatenz` (`VTFrameRateConversionConfiguration` gibt es auf tvOS nicht).
/// - Ein Modus kommt nur in Frage, wenn die Probe fuer die Groessenklasse (1080p/2160p) gelaufen ist und der Prozessor
///   je Bildpaar hoechstens `echtzeitAnteil` des Quellabstands braucht (Rest fuer Dekoder und Darstellung).
/// - Reserve (Befund des Owners mit 68af257: hoheQualitaet am Mac mit 35 von 41,7 ms, ein Schub schaltete ab): der
///   bevorzugte Modus nur, wenn er hoechstens `reserveAnteil` braucht; sonst der schnellste der moeglichen Modi.
///   Massgeblich ist die hoehere Zahl aus Probe und laufender Messung (`msWirksam`).
/// - HDR nur ueber einen Weg, der 10 Bit haelt (`hoheQualitaet` rechnet in RGBA Half-Float; `niedrigeLatenz` gibt
///   8 Bit 4:2:0 aus und kaeme nur in Frage, wenn die Probe ein 10-Bit-Format meldet).
/// - Ohne gueltige Probe (laeuft noch, Zeitgrenze, Simulator) keine Glaettung: lieber die Originalrate mit passender
///   Kadenz als ein Versuch, der ruckelt.
public struct GlaettungsAutomatik: Sendable, Equatable {
    public enum Plattform: String, Sendable, Codable { case macOS, iOS, tvOS }

    /// Anteil des Quellabstands, den der Prozessor je Paar im Mittel brauchen darf (0,9 x 41,7 ms = 37,5 ms bei 23,976)
    public static let echtzeitAnteil = 0.9
    /// Anteil, bis zu dem der bevorzugte Modus ohne Vergleich gilt (Reserve fuer Schuebe, Owner: etwa 70 %)
    public static let reserveAnteil = 0.7

    /// Nur Testbetrieb (Sichtpruefung am Apple TV, Auftrag Engine 33): HDR aus 2160p auch mit einem 8-Bit-Prozessor, wenn
    /// er in Arbeitsgroesse rechnet. Die Originale bleiben 10 Bit (x420), nur die hochskalierten Zwischenbilder haben 8 Bit
    /// je Kanal (Stufen in dunklen Verlaeufen moeglich). Standard aus; `GLAETTUNG_HDR_8BIT=1` oder App `-glaettung-hdr-8bit`.
    nonisolated(unsafe) public static var hdrAchtBitInArbeitsgroesse = ProcessInfo.processInfo.environment["GLAETTUNG_HDR_8BIT"] == "1"

    public var plattform: Plattform
    public var probe: GlaettungsProbeErgebnis?
    /// Strom des Geraets bei der Wahl (setzt die Engine je Wahl); nil: spielt keine Rolle
    public var strom: GlaettungsStrom?
    /// Probe laeuft gerade (fuer den Grund)
    public var probeLaeuft: Bool
    /// Zeitpunkt der Wahl (Messlauf faellig?); nil: jetzt. Fuer Tests.
    public var jetzt: Date?

    public init(plattform: Plattform = .aktuell, probe: GlaettungsProbeErgebnis?, probeLaeuft: Bool = false) {
        self.plattform = plattform; self.probe = probe; self.probeLaeuft = probeLaeuft
    }

    /// Reihenfolge der Modi je Plattform
    public var reihenfolge: [Glaettung] {
        switch plattform {
        case .macOS, .iOS: [.hoheQualitaet, .niedrigeLatenz]
        case .tvOS: [.niedrigeLatenz]
        }
    }

    public func wahl(_ q: GlaettungsQuelle) -> GlaettungsEntscheidung {
        func aus(_ g: String) -> GlaettungsEntscheidung { .init(modus: .aus, automatisch: true, grund: g) }
        if q.dolbyVision { return aus("Dolby Vision bleibt auf dem normalen Weg (RPU)") }
        let fps = q.fps ?? 24
        if fps >= 48 { return aus(String(format: "Quelle hat schon %.2f Bilder/s", fps)) }
        if let g = strom?.grund(plattform) {
            return .init(modus: .aus, automatisch: true, grund: "\(g): keine Glaettung (Akku schonen)", wegenStrom: true)
        }
        guard let probe else {
            return aus(probeLaeuft ? "Glaettungsprobe laeuft noch" : "keine Glaettungsprobe fuer dieses Geraet")
        }
        let (moeglich, gruende) = kandidaten(q, probe)
        guard let erster = moeglich.first else {
            return aus(gruende.isEmpty ? "kein Modus auf dieser Plattform" : gruende.joined(separator: "; "))
        }
        let abstandMs = 1000 / max(fps, 1)
        let klasse = Bildklasse.von(breite: q.breite, hoehe: q.hoehe)
        func text(_ k: (modus: Glaettung, ms: Double, arbeitsgroesse: Bildklasse?), _ zusatz: String) -> String {
            let arbeit = k.arbeitsgroesse.map {
                " in Arbeitsgroesse \($0.rawValue)" + (klasse == .p2160 ? " (Zwischenbilder hochskaliert, mit Skalierung gemessen)" : "")
            } ?? ""
            let zehn = probe.eintrag(k.modus, zeile: klasse.zeile(arbeit: k.arbeitsgroesse))?.zehnBit ?? true
            let hdr = !q.hdr ? "" : zehn ? ", HDR mit 10 Bit" : ", HDR: Zwischenbilder 8 Bit, Originale 10 Bit (Testbetrieb)"
            var t = String(format: "%@ %@%@: %.1f ms je Paar = %.0f %% des Budgets %.1f ms%@%@", k.modus.rawValue,
                           klasse.rawValue, arbeit, k.ms, k.ms / abstandMs * 100, abstandMs, hdr, zusatz)
            if let e = probe.eintrag(k.modus, zeile: klasse.zeile(arbeit: k.arbeitsgroesse)), let l = e.msLaufend,
               e.messlaufFaellig(grenze: abstandMs * Self.echtzeitAnteil, jetzt: jetzt ?? Date()) {
                t += String(format: "; Messlauf: laufende Messung %.1f ms%@ wird neu gemessen", l,
                            e.msLaufendDatum.map { " vom " + $0.formatted(.iso8601) } ?? "")
            }
            return t
        }
        // Bevorzugter Modus mit Reserve, sonst der schnellste (bei Gleichstand die Reihenfolge der Plattform)
        if erster.modus == reihenfolge.first, erster.ms <= abstandMs * Self.reserveAnteil {
            return .init(modus: erster.modus, automatisch: true, grund: text(erster, ""))
        }
        let schnellster = moeglich.min { $0.ms < $1.ms } ?? erster
        let bevorzugt = moeglich.first { $0.modus == reihenfolge.first }
        let zusatz: String
        if schnellster.modus == reihenfolge.first {
            zusatz = " (ohne Reserve, kein schnellerer Modus)"
        } else if let b = bevorzugt {
            zusatz = String(format: " (statt %@ mit %.1f ms, ueber %.0f %%)", b.modus.rawValue, b.ms, Self.reserveAnteil * 100)
        } else {
            zusatz = " (statt \(reihenfolge.first?.rawValue ?? "-"): \(gruende.first ?? "nicht moeglich"))"
        }
        return .init(modus: schnellster.modus, automatisch: true, grund: text(schnellster, zusatz))
    }

    /// Modi, die fuer die Quelle in Echtzeit gehen (Reihenfolge der Plattform, mit wirksamer Zeit je Paar und
    /// Arbeitsgroesse), und Gruende fuer die anderen.
    ///
    /// Arbeitsgroesse (Befund iPad 7, iPad M1): `niedrigeLatenz` 1080p scheitert dort an der Groessengrenze des
    /// Prozessors (-19730, auch mit anderen Phasen), 720p laeuft in 22,5 ms. Geht ein 1080p-Modus `niedrigeLatenz` nicht
    /// (scheitert oder zu langsam), rechnet er in 720p, wenn die eigene 720p-Zeile der Probe lauffaehig und in Echtzeit
    /// ist; die Originalbilder bleiben 1080p. Aus 1080p nur fuer `niedrigeLatenz` (hoheQualitaet war am iPad in 720p
    /// nicht schneller).
    ///
    /// 2160p (Auftrag Engine 33, Punkt 2): dieselbe Logik in beiden Modi mit den Zeilen "2160p@1080p" und "2160p@720p",
    /// die Verkleinern und Hochskalieren mitmessen; 1080p vor 720p, die erste mit Reserve, sonst die erste in Echtzeit.
    /// HDR nur, wenn der Prozessor 10 Bit haelt (wie bei 1080p); Dolby Vision nie.
    public func kandidaten(_ q: GlaettungsQuelle, _ probe: GlaettungsProbeErgebnis)
        -> ([(modus: Glaettung, ms: Double, arbeitsgroesse: Bildklasse?)], [String]) {
        let klasse = Bildklasse.von(breite: q.breite, hoehe: q.hoehe)
        let abstandMs = 1000 / max(q.fps ?? 24, 1)
        let grenze = abstandMs * Self.echtzeitAnteil
        var gruende: [String] = []
        var moeglich: [(modus: Glaettung, ms: Double, arbeitsgroesse: Bildklasse?)] = []
        /// Zeit je Paar, wenn der Modus in dieser Zeile geht; sonst der Grund
        func pruefen(_ m: Glaettung, _ k: Bildklasse, _ e: GlaettungsProbeErgebnis.Eintrag?, arbeit: Bool = false) -> (ms: Double?, grund: String?) {
            guard let e else { return (nil, "\(m.rawValue) \(k.rawValue) nicht geprobt") }
            guard e.lauffaehig, let wirksam = e.msWirksam else { return (nil, "\(m.rawValue) \(k.rawValue): \(e.grund ?? "laeuft nicht")") }
            // Selbstheilung: nur die laufende Messung liegt ueber der Grenze und ist alt genug, dann mit der Probe
            let ms = e.messlaufFaellig(grenze: grenze, jetzt: jetzt ?? Date()) ? (e.msMittel ?? wirksam) : wirksam
            guard ms <= grenze else {
                return (nil, String(format: "%@ %@: %.1f ms je Paar, Grenze %.1f ms", m.rawValue, k.rawValue, ms, grenze))
            }
            if q.hdr, !e.zehnBit, !(arbeit && klasse == .p2160 && Self.hdrAchtBitInArbeitsgroesse) {
                return (nil, "\(m.rawValue): HDR, aber nur 8 Bit (\(e.pixelformat ?? "?"))")
            }
            return (ms, nil)
        }
        for m in reihenfolge {
            let voll = pruefen(m, klasse, probe.eintrag(m, klasse))
            if let ms = voll.ms { moeglich.append((m, ms, nil)); continue }
            // Arbeitsgroessen, groesste zuerst; die erste mit Reserve, sonst die erste in Echtzeit (Auftrag Engine 33:
            // "Prozessorbudget mit Reserve wie bisher"). Nur eigene Zeilen der Probe (720p ohne Rueckfall auf 1080p).
            var arbeit: [(k: Bildklasse, ms: Double)] = []
            var arbeitGruende: [String] = []
            for a in klasse.arbeitsgroessen(m) {
                let z = klasse.zeile(arbeit: a)
                let r = pruefen(m, a, probe.eintraege.first { $0.modus == m.rawValue && $0.klasse == z }, arbeit: true)
                if let ms = r.ms { arbeit.append((a, ms)) } else if klasse == .p2160 {
                    arbeitGruende.append((r.grund ?? "geht nicht").replacingOccurrences(of: " \(a.rawValue)", with: " \(z)"))
                }
            }
            if let a = arbeit.first(where: { $0.ms <= abstandMs * Self.reserveAnteil }) ?? arbeit.first {
                moeglich.append((m, a.ms, a.k))
                continue
            }
            gruende.append(([voll.grund ?? "\(m.rawValue) \(klasse.rawValue) geht nicht"] + arbeitGruende).joined(separator: ", "))
        }
        return (moeglich, gruende)
    }

    /// Arbeitsgroesse fuer einen Modus und eine Quelle, wie `kandidaten` sie waehlt (nil: Quellgroesse); fuer jeden
    /// Wandler der Engine (Start, Wechsel ueber die Weiche)
    public func arbeitsgroesse(fuer modus: Glaettung, _ q: GlaettungsQuelle) -> Bildklasse? {
        guard let probe else { return nil }
        return kandidaten(q, probe).0.first { $0.modus == modus }?.arbeitsgroesse
    }

    /// Ersatz waehrend der Wiedergabe (Schub oder laufende Messung ueber der Reserve): ein anderer moeglicher Modus, der
    /// laut Probe schneller ist als der laufende jetzt (`laufendMs`). nil: keiner, dann ruht die Glaettung.
    public func ersatz(fuer modus: Glaettung, _ q: GlaettungsQuelle, laufendMs: Double) -> Glaettung? {
        guard let probe else { return nil }
        return kandidaten(q, probe).0.filter { $0.modus != modus && $0.ms < laufendMs }.min { $0.ms < $1.ms }?.modus
    }
}

public extension GlaettungsAutomatik.Plattform {
    static var aktuell: Self {
        #if os(tvOS)
        .tvOS
        #elseif os(iOS)
        .iOS
        #else
        .macOS
        #endif
    }
}

/// Taugt eine Wiedergabe als laufende Messung (`msLaufend`)? Befund testmac 11.11.2026: eine kranke Nacht (Fenster verdeckt,
/// Ton kaputt, Prozessor 103 ms im Mittel statt 30,9 ms der Probe) hielt die Automatik dauerhaft auf aus; ohne Glaettung
/// entsteht keine neue Messung, der Wert blieb fuer immer. Die Engine sammelt je Wandler die Gruende, die App verwirft
/// eine kranke Messung, laesst gesunde altern und versucht nach `abstandS` einen Messlauf (`Eintrag.messlaufFaellig`).
public struct GlaettungsMesslauf: Sendable, Equatable {
    /// Ruhe-Anteil der Ausgabebilder, ab dem die Messung nicht zaehlt (die Zeit je Paar stammt dann aus wenigen,
    /// oft kalten Aufrufen um die Ruhe herum)
    public static let ruheAnteilGrenze = 0.25
    /// Anteil der Sekunden mit Last-Ursache (Fremdlast, System voll, Thermik, Stromsparen), ab dem sie nicht zaehlt
    public static let lastAnteilGrenze = 0.1
    /// So alt darf eine laufende Messung werden (7 Tage: Systemdienste, Indizierung, Updates aendern die Lage)
    public static let alterS: Double = 7 * 86400
    /// Abstand der Messlaeufe, solange die laufende Messung einen Modus sperrt (12 Stunden: hoechstens ein Versuch je
    /// Abend, ein wirklich zu langsames Geraet faellt im Messlauf wie sonst ueber das Sicherheitsnetz zurueck)
    public static let abstandS: Double = 12 * 3600

    public private(set) var gruende: [String] = []
    public private(set) var sekunden = 0
    public private(set) var lastSekunden = 0
    public private(set) var letzteLast: String?

    public init() {}

    /// Startzeit des Geraets (`kern.boottime`): aendert sie sich, gilt eine laufende Messung nicht mehr
    public static let geraetStart: Date? = {
        var tv = timeval()
        var groesse = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &groesse, nil, 0) == 0, tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
    }()

    /// Ein Grund fuer den ganzen Lauf (Anzeige verborgen, Ton-Problem); doppelte zaehlen einmal
    public mutating func merken(_ g: String) { if !gruende.contains(g) { gruende.append(g) } }

    /// Last-Messung etwa jede Sekunde (`GlaettungsLast.ursache`, nil: ruhig)
    public mutating func sekunde(lastUrsache: String?) {
        sekunden += 1
        if let u = lastUrsache { lastSekunden += 1; letzteLast = u }
    }

    /// Urteil ueber den Lauf mit den Zaehlern des Wandlers; nil: gesund
    public func krank(ueberfaellig: Int, notlaufPaare: Int, ruheBilder: Int, ausgegeben: Int) -> String? {
        var g = gruende
        if ueberfaellig > 0 || notlaufPaare > 0 {
            g.append("Notlauf (\(ueberfaellig) ueberfaellige Aufrufe, \(notlaufPaare) Paare)")
        }
        if ausgegeben > 0, Double(ruheBilder) / Double(ausgegeben) >= Self.ruheAnteilGrenze {
            g.append(String(format: "Ruhe-Anteil %.0f %%", Double(ruheBilder) / Double(ausgegeben) * 100))
        }
        if sekunden > 0, Double(lastSekunden) / Double(sekunden) >= Self.lastAnteilGrenze {
            g.append(String(format: "Last in %d von %d s (%@)", lastSekunden, sekunden, letzteLast ?? "?"))
        }
        return g.isEmpty ? nil : g.joined(separator: "; ")
    }
}

/// Laufende Messung einer Wiedergabe fuer die App (`PlaybackEngine.prozessorMessung`)
public struct GlaettungsMessung: Sendable, Equatable {
    public var modus: Glaettung
    public var klasse: Bildklasse
    /// Zeile der Probe, fuer die die Messung gilt ("720p", "2160p@720p"); ohne Angabe die Klasse
    public var zeile: String
    /// Mittel je Paar in Millisekunden (Zeilen "2160p@…": mit Verkleinern und Hochskalieren, wie die Probe)
    public var ms: Double
    public var aufrufe: Int
    /// Warum der Lauf nicht taugt (nil: gesund); die App verwirft die Zahl dann
    public var krank: String?

    public init(modus: Glaettung, klasse: Bildklasse, zeile: String? = nil, ms: Double, aufrufe: Int, krank: String? = nil) {
        self.modus = modus; self.klasse = klasse; self.zeile = zeile ?? klasse.rawValue; self.ms = ms; self.aufrufe = aufrufe
        self.krank = krank
    }
}
