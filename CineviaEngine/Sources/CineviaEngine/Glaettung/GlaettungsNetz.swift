import Foundation

/// Sicherheitsnetz der Glaettung: kommt das Geraet nicht nach (Ausgabebilder erreichen den Renderer nach ihrer Zeit),
/// schaltet die Engine die Glaettung fuer die Datei ab und spielt normal weiter.
///
/// Befund des Owners (Debug-Build 8051163, MacBook Pro 120 Hz): die Glaettung schaltete sich sofort wieder ab, "92 von
/// 232 Bildern zu spaet". Bis dahin zaehlte jedes zu spaete Bild seit dem Start, auch die des Anlaufs (Wandler fuellt
/// sich, Anzeigemodus schaltet um, Takt springt an) und vereinzelte Ausreisser einer langen Wiedergabe. Jetzt:
/// - Anlauf: nach Start, Spulen, Weiterlaufen nach Pause oder Puffern und Wechsel des Anzeigemodus urteilt das Netz
///   `anlaufS` Sekunden lang nicht.
/// - Danach zaehlt ein gleitendes Fenster von `fensterS` Sekunden: abgeschaltet wird erst, wenn darin mindestens
///   `grenzeSpaet` Bilder und mindestens `grenzeAnteil` aller ausgegebenen zu spaet kamen.
/// - Stand und Grund stehen in `diagnose_lesen` unter `glaettung_zahlen.sicherheitsnetz`.
///
/// Zweiter Befund (Debug-Build 20c9adf): "90 von 90 Bildern in 2 s zu spaet", der Renderer verwarf nichts. Darum:
/// - "zu spaet" zaehlt nur, wer mehr als eine eigene Bilddauer nach seiner PTS beim Renderer ankam (gegen dessen Takt);
///   knapp verspaetete Bilder zeigt der Renderer im naechsten Takt, sie stehen nur in der Diagnose.
/// - Der Anlauf endet erst, wenn auch `anlaufMinBilder` Bilder ausgegeben sind (der Wandler liefert sonst noch nicht).
/// Dritter Befund (36bca63): die Messung beim Einreihen (PTS gegen Takt) zeigte die Latenz der Pipeline (140 ms), nicht
/// ob ein Bild beim Darstellungstakt fehlte; nach 7,5 Minuten verwarf der Renderer 28 Bilder/s. Darum:
/// - "zu spaet" heisst jetzt: der Renderer hat das Bild verworfen (`AVVideoPerformanceMetrics.numberOfDroppedFrames`,
///   dieselbe Quelle wie `renderer_verworfen` im HUD). Ohne diese Zaehler urteilt das Netz nicht.
/// - Die Messung beim Einreihen steht getrennt als Pipeline-Latenz in der Diagnose.
/// - Das Netz schaltet wieder ab; `GLAETTUNG_NETZ=melden` (Umgebung der App) meldet nur.
///
/// Automatik (Auftrag Engine 18): "abschalten" heisst jetzt **ruhen**, ohne Neustart und ohne Aussetzer. Der Wandler gibt
/// jedes Quellbild zu seiner eigenen Zeit aus (Originalrate, die Anzeige folgt mit passender Kadenz), der Prozessor ruht.
/// Ist das Geraet danach `ruhigS` Sekunden ruhig (keine Fremdlast, Thermik hoechstens fair), laeuft die Glaettung
/// wieder an (neuer Anlauf). Verworfene Bilder des Renderers zaehlen in der Ruhe nicht: der Prozessor laeuft dort nicht,
/// sie sagen ueber ihn nichts (Befund 206b016: der Ruhe-Weg verwarf selbst, `ruhig_s` blieb 8 Minuten bei 0, der
/// Wiederanlauf kam nie). Nach `maxRueckfaelle` Rueckfaellen in einer Wiedergabe bleibt es bei der Originalrate
/// (`abgeschaltet`).
public struct GlaettungsNetz: Sendable {
    public enum Modus: String, Sendable, Codable { case melden, abschalten }
    public static let standardModus: Modus = ProcessInfo.processInfo.environment["GLAETTUNG_NETZ"] == "melden" ? .melden : .abschalten
    public static let anlaufS = 3.0
    public static let anlaufMinBilder = 60
    public static let fensterS = 6.0
    public static let grenzeSpaet = 90
    public static let grenzeAnteil = 0.25
    /// Ruhe: so lange ruhig, dann Wiederanlauf; was als unruhig gilt; ab dem wievielten Rueckfall endgueltig
    public static let ruhigS = 120.0
    public static let maxRueckfaelle = 3
    /// Kadenz bricht (zweiter Befund des Owners mit 68af257 unter Fremdlast: 6 verworfen/s, 422-506 uebersprungene Paare
    /// in 15 s, gezeigt 36-47 von 60/s, hoechster Anteil verworfen 0,187, das 25-%-Urteil griff nie): in einem Fenster
    /// von `kadenzFensterS` Sekunden mindestens `kadenzAnteil` der Ausgabebilder verworfen oder ohne Zwischenbild
    /// (Latenzgrenze), und mindestens `kadenzMinBilder`. Ruhige Laeufe hatten 0 und 0 (10 Minuten, Befund 1), der Schub
    /// bei 853 s 93 verworfene in 6 s (25 %), Fremdlast 10 % verworfen plus 30-50 % ohne Zwischenbild.
    ///
    /// Fenster 10 s statt 3 s (Befund 206b016 am Mac, hoheQualitaet mit 67-74 % des Budgets): ein kurzer Stoss von 12 % in
    /// 3 s (22 von 176, Spotlight nach dem Neustart; danach 19 von 164 kurz nach einem Neustart der Wiedergabe) riss die
    /// Glaettung ab, waehrend derselbe Titel mit 68af257 14 Minuten lief. Ueber 10 s sind das 3-4 %; anhaltende Fremdlast
    /// mit 30-50 % defekten Bildern erreicht 10 % des Fensters nach 2-3 s. Das Fenster ist die Hysterese.
    ///
    /// Ursache noetig (Befund 671e162 am Mac, ruhiges Geraet, Fremdlast 9-16 %): "60 von 599 Bildern in 10 s" (10,0 %) waren
    /// allein vom Renderer verworfene Bilder; im selben Abschnitt 0 Bilder ohne Zwischenbild, Prozessor hoechstens 58 ms,
    /// kleinster Vorsprung 333 ms. Die Pipeline war rechtzeitig, die Ruhe hilft gegen solches Verwerfen nicht (sie geht
    /// durch denselben Renderer; 206b016 verwarf die Ruhe selbst). Darum zaehlen verworfene Bilder nur, wenn im Fenster
    /// auch die Glaettung Not zeigt: mindestens `kadenzUrsacheBilder` Bilder ohne Zwischenbild (Latenzgrenze; eine
    /// einzelne Aufholphase hat 2-5), ebenso viele mehr als eine Bilddauer zu spaet eingereiht, oder Fremdlast/Thermik
    /// (`lastUrsache`). Ohne Ursache urteilt nur das Renderer-Fenster
    /// (`grenzeAnteil` 25 % in `fensterS`), die verworfenen Bilder stehen in `kadenzOhneUrsache`. Alle Befunde mit echter
    /// Not hatten Ursache: Schub 68af257 (12 Paare, rund 30 Bilder in 10 s), Fremdlast (422-506 in 15 s, System 100 %).
    public static let kadenzFensterS = 10.0
    public static let kadenzAnteil = 0.10
    public static let kadenzMinBilder = 30
    public static let kadenzUrsacheBilder = 10

    /// Fuer Diagnose und HUD
    public struct Stand: Sendable, Codable, Equatable {
        /// "melden" (Standard) oder "abschalten"
        public var modus = GlaettungsNetz.standardModus.rawValue
        /// "anlauf", "beobachtet", "wuerde_abschalten" (nur gemeldet), "ruht" (Originalrate, Wiederanlauf nach `ruhigS`),
        /// "abgeschaltet" (Originalrate bis zum Ende der Wiedergabe)
        public var urteil = "anlauf"
        /// So oft haette das Netz abgeschaltet (Modus melden)
        public var meldungen = 0
        /// Vom Renderer verworfen (seit seinem Start) und ob er Zaehler liefert
        public var rendererVerworfen: Int?
        public var rendererZaehler = false
        /// Pipeline-Latenz beim Einreihen, seit dem letzten Start des Feeders: Bilder, die nach ihrer PTS eingereiht wurden,
        /// davon mehr als eine Bilddauer, mittlere und groesste Verspaetung, mittlerer und kleinster Vorsprung der
        /// rechtzeitig eingereihten (ms). Kein Urteil daraus: der Renderer zeigt knapp verspaetete im naechsten Takt.
        public var spaetAlle = 0
        public var spaetDeutlich = 0
        public var verspaetungMsMittel = 0.0
        public var verspaetungMsMax = 0.0
        public var vorsprungMsMittel: Double?
        public var vorsprungMsMin: Double?
        /// Warum der letzte Anlauf begann (start, weiter, anzeigemodus ...)
        public var anlaufGrund = "start"
        /// Restdauer des Anlaufs in Sekunden (0 ausserhalb)
        public var anlaufRestS = 0.0
        /// Im gleitenden Fenster (nach dem Anlauf): zu spaet und ausgegeben
        public var fensterSpaet = 0
        public var fensterAusgegeben = 0
        /// Zu spaete Bilder waehrend der Anlaeufe (nicht gewertet)
        public var spaetImAnlauf = 0
        /// Hoechster Anteil zu spaeter Bilder in einem vollen Fenster bisher (0...1)
        public var hoechsterAnteil = 0.0
        /// Grund der Abschaltung
        public var grund: String?
        public var grenzeSpaet = GlaettungsNetz.grenzeSpaet
        public var grenzeAnteil = GlaettungsNetz.grenzeAnteil
        public var anlaufS = GlaettungsNetz.anlaufS
        public var fensterS = GlaettungsNetz.fensterS
        /// Rueckfaelle auf die Originalrate und Wiederanlaeufe in dieser Wiedergabe
        public var rueckfaelle = 0
        public var wiederanlaeufe = 0
        /// Moduswechsel ohne Neustart (Weiche)
        public var wechsel = 0
        /// Kadenz im Fenster `kadenzFensterS`: verworfen plus ohne Zwischenbild, gegen ausgegeben; hoechster Anteil bisher
        public var kadenzDefekt = 0
        public var kadenzAusgegeben = 0
        public var kadenzHoechsterAnteil = 0.0
        /// Im Fenster: davon verworfen und ohne Zwischenbild; ob eine Ursache vorlag (sonst zaehlen verworfene nicht)
        public var kadenzVerworfen = 0
        public var kadenzOhneZwischenbild = 0
        public var kadenzUrsache: String?
        /// Wie oft verworfene Bilder ohne Ursache die Grenze erreicht haetten (frueher ein Rueckfall), und der
        /// hoechste Anteil verworfener Bilder ohne Ursache
        public var kadenzOhneUrsache = 0
        public var kadenzOhneUrsacheHoechsterAnteil = 0.0
        /// Last des Geraets (System, App, Fremdlast, Thermik) und die Ursache, wenn sie eine ist
        public var last: GlaettungsLast?
        public var lastUrsache: String?
        /// In Ruhe: seit wann ruhig (Sekunden) und wie lange noch bis zum Wiederanlauf
        public var ruhigS: Double?
        public var wiederanlaufInS: Double?
        public var ruhigNoetigS = GlaettungsNetz.ruhigS
        /// Grund des letzten Rueckfalls (bleibt nach dem Wiederanlauf stehen)
        public var letzterRueckfall: String?
    }

    public private(set) var stand = Stand()
    /// Melden oder abschalten (Standard aus `GLAETTUNG_NETZ`)
    public var modus: Modus = GlaettungsNetz.standardModus { didSet { stand.modus = modus.rawValue } }
    private var anlaufBis = 0.0
    /// Zaehlerstand am Ende des letzten Anlaufs bzw. Proben (Zeit, zu spaet, ausgegeben) danach
    private var proben: [(t: Double, spaet: Int, ausgegeben: Int)] = []
    private var anlaufBasis: (spaet: Int, ausgegeben: Int)?
    /// Ausgegebene Bilder beim ersten Pruefen im Anlauf (der Anlauf endet erst `anlaufMinBilder` danach)
    private var anlaufStartAusgegeben: Int?
    /// Ruhe: seit wann ruhig, Proben der verworfenen Bilder im Fenster
    private var ruhigSeit = 0.0
    private var kadenzProben: [(t: Double, v: Int, u: Int, s: Int, a: Int)] = []
    private var ohneUrsacheUeber = false

    public init() {}

    /// Zaehler des Feeders seit seinem Start
    public struct Messung: Sendable {
        public var ausgegeben = 0
        public var spaetAlle = 0
        public var spaetDeutlich = 0
        public var spaetMsSumme = 0.0
        public var spaetMsMax = 0.0
        public var vorsprungMsSumme = 0.0
        public var vorsprungMsMin: Double?
        /// Vom Renderer verworfen (kumuliert), nil ohne Zaehler
        public var verworfen: Int?
        /// Ausgabebilder ohne Zwischenbild wegen der Latenzgrenze (kumuliert, `uebersprungeneBilder` des Wandlers)
        public var uebersprungen: Int?
        public init(ausgegeben: Int = 0, spaetAlle: Int = 0, spaetDeutlich: Int = 0, spaetMsSumme: Double = 0, spaetMsMax: Double = 0,
                    vorsprungMsSumme: Double = 0, vorsprungMsMin: Double? = nil, verworfen: Int? = nil, uebersprungen: Int? = nil) {
            self.verworfen = verworfen
            self.uebersprungen = uebersprungen
            self.ausgegeben = ausgegeben; self.spaetAlle = spaetAlle; self.spaetDeutlich = spaetDeutlich
            self.spaetMsSumme = spaetMsSumme; self.spaetMsMax = spaetMsMax
            self.vorsprungMsSumme = vorsprungMsSumme; self.vorsprungMsMin = vorsprungMsMin
        }
    }

    /// Prueft mit allen Zahlen: "zu spaet" sind die vom Renderer verworfenen Bilder, gegen die eingereichten. Die Zahlen
    /// beim Einreihen gehen nur in die Diagnose (Pipeline-Latenz). Ohne Renderer-Zaehler kein Urteil.
    public mutating func pruefe(_ m: Messung, jetzt: Double) -> Bool {
        stand.rendererVerworfen = m.verworfen
        stand.rendererZaehler = m.verworfen != nil
        stand.spaetAlle = m.spaetAlle
        stand.spaetDeutlich = m.spaetDeutlich
        stand.verspaetungMsMittel = m.spaetAlle > 0 ? (m.spaetMsSumme / Double(m.spaetAlle) * 10).rounded() / 10 : 0
        stand.verspaetungMsMax = (m.spaetMsMax * 10).rounded() / 10
        let puenktlich = m.ausgegeben - m.spaetAlle
        stand.vorsprungMsMittel = puenktlich > 0 ? (m.vorsprungMsSumme / Double(puenktlich) * 10).rounded() / 10 : nil
        stand.vorsprungMsMin = m.vorsprungMsMin.map { ($0 * 10).rounded() / 10 }
        guard let v = m.verworfen else { return false }
        if pruefe(spaet: v, ausgegeben: m.ausgegeben, jetzt: jetzt) { return true }
        return pruefeKadenz(verworfen: v, ohneZwischenbild: m.uebersprungen ?? 0, spaetEingereiht: m.spaetDeutlich,
                            ausgegeben: m.ausgegeben, jetzt: jetzt)
    }

    /// Kadenz nach dem Anlauf: Fenster von `kadenzFensterS` Sekunden ueber verworfene und ohne Zwischenbild ausgegebene
    /// Bilder (beide kumuliert). Verworfene zaehlen nur mit Ursache (siehe `kadenzUrsacheBilder`). true: Rueckfall (bzw.
    /// im Modus melden nur gemeldet, dann false).
    mutating func pruefeKadenz(verworfen: Int, ohneZwischenbild: Int, spaetEingereiht: Int = 0, ausgegeben: Int, jetzt: Double) -> Bool {
        guard stand.urteil == "beobachtet" || stand.urteil == "wuerde_abschalten" else { kadenzProben = []; return false }
        if let l = kadenzProben.last, verworfen < l.v || ohneZwischenbild < l.u || spaetEingereiht < l.s || ausgegeben < l.a {
            kadenzProben = []
        }
        kadenzProben.append((jetzt, verworfen, ohneZwischenbild, spaetEingereiht, ausgegeben))
        while kadenzProben.count > 2, jetzt - kadenzProben[1].t >= Self.kadenzFensterS { kadenzProben.removeFirst() }
        guard let erste = kadenzProben.first, jetzt - erste.t >= Self.kadenzFensterS * 0.9 else { return false }
        let v = verworfen - erste.v, u = ohneZwischenbild - erste.u, sp = spaetEingereiht - erste.s, a = ausgegeben - erste.a
        // Ursachen: Latenzgrenze griff, Bilder kamen mehr als eine Bilddauer zu spaet beim Renderer an, Geraet belastet
        let ursachen = [u >= Self.kadenzUrsacheBilder ? "\(u) ohne Zwischenbild" : nil,
                        sp >= Self.kadenzUrsacheBilder ? "\(sp) zu spaet eingereiht" : nil,
                        stand.lastUrsache].compactMap { $0 }
        let ursache: String? = ursachen.isEmpty ? nil : ursachen.joined(separator: "; ")
        let d = ursache != nil ? v + u : u
        stand.kadenzDefekt = d; stand.kadenzAusgegeben = a
        stand.kadenzVerworfen = v; stand.kadenzOhneZwischenbild = u; stand.kadenzUrsache = ursache
        let anteil = a > 0 ? Double(d) / Double(a) : 0
        stand.kadenzHoechsterAnteil = max(stand.kadenzHoechsterAnteil, (anteil * 1000).rounded() / 1000)
        if ursache == nil {
            let nurVerworfen = a > 0 ? Double(v + u) / Double(a) : 0
            stand.kadenzOhneUrsacheHoechsterAnteil = max(stand.kadenzOhneUrsacheHoechsterAnteil, (nurVerworfen * 1000).rounded() / 1000)
            // Frueher ein Rueckfall; jetzt nur gezaehlt, einmal je Ueberschreiten (das Fenster laeuft weiter, damit eine
            // Ursache, die gleich danach kommt, nicht 10 s auf ein neues Fenster wartet)
            let ueber = v + u >= Self.kadenzMinBilder && nurVerworfen >= Self.kadenzAnteil
            if ueber && !ohneUrsacheUeber { stand.kadenzOhneUrsache += 1 }
            ohneUrsacheUeber = ueber
        } else {
            ohneUrsacheUeber = false
        }
        guard d >= Self.kadenzMinBilder, anteil >= Self.kadenzAnteil else { return false }
        let text = String(format: "Kadenz bricht: %d von %d Bildern in %.0f s verworfen oder ohne Zwischenbild (%.0f %%, Grenze %.0f %%)",
                          d, a, jetzt - erste.t, anteil * 100, Self.kadenzAnteil * 100)
            + (ursache.map { "; \($0)" } ?? "")
        kadenzProben = [(jetzt, verworfen, ohneZwischenbild, spaetEingereiht, ausgegeben)]
        if modus == .melden {
            stand.urteil = "wuerde_abschalten"
            stand.meldungen += 1
            stand.grund = text + ", nur gemeldet (GLAETTUNG_NETZ=melden)"
            return false
        }
        ruhen(text, jetzt: jetzt, verworfen: nil)
        return true
    }

    /// Last des Geraets fuer Diagnose und Gruende (die Engine misst etwa jede Sekunde)
    public mutating func last(_ l: GlaettungsLast?) {
        stand.last = l
        stand.lastUrsache = l?.ursache
    }

    /// Neuer Anlauf ab `jetzt` (Sekunden, monoton). Die Zaehler des Feeders laufen weiter; gewertet wird erst danach.
    public mutating func anlauf(_ grund: String, jetzt: Double) {
        guard stand.urteil != "abgeschaltet", stand.urteil != "ruht" else { return }
        anlaufBis = jetzt + Self.anlaufS
        anlaufStartAusgegeben = nil
        kadenzProben = []
        stand.anlaufGrund = grund
        stand.urteil = "anlauf"
        proben = []
        anlaufBasis = nil
    }

    /// Zuruecksetzen fuer eine neue Datei oder einen neuen Glaettungsmodus
    public mutating func neu() {
        self = GlaettungsNetz()
    }

    /// Prueft die Zaehler des Feeders (seit dessen Start). true: Glaettung abschalten (einmal; danach "abgeschaltet").
    public mutating func pruefe(spaet: Int, ausgegeben: Int, jetzt: Double) -> Bool {
        guard stand.urteil != "abgeschaltet", stand.urteil != "ruht" else { return false }
        if stand.urteil == "anlauf", anlaufStartAusgegeben == nil || ausgegeben < (anlaufStartAusgegeben ?? 0) {
            anlaufStartAusgegeben = ausgegeben
        }
        let wenigAusgegeben = stand.urteil == "anlauf" && ausgegeben - (anlaufStartAusgegeben ?? ausgegeben) < Self.anlaufMinBilder
        if jetzt < anlaufBis || wenigAusgegeben {
            stand.anlaufRestS = anlaufBis - jetzt
            // Basis: was bis hier zu spaet war, zaehlt nicht
            if let b = anlaufBasis { stand.spaetImAnlauf += max(0, spaet - b.spaet) }
            anlaufBasis = (spaet, ausgegeben)
            return false
        }
        if stand.urteil == "anlauf" {
            if let b = anlaufBasis { stand.spaetImAnlauf += max(0, spaet - b.spaet) }
            stand.urteil = "beobachtet"
            stand.anlaufRestS = 0
            proben = [(jetzt, spaet, ausgegeben)]
            anlaufBasis = nil
            return false
        }
        // Zaehler kleiner als zuletzt: neuer Feeder ohne Anlauf (sollte nicht vorkommen), Fenster neu
        if let l = proben.last, spaet < l.spaet || ausgegeben < l.ausgegeben { proben = [] }
        proben.append((jetzt, spaet, ausgegeben))
        // Fenster: aelteste Probe, die hoechstens `fensterS` zurueckliegt
        while proben.count > 2, jetzt - proben[1].t >= Self.fensterS { proben.removeFirst() }
        guard let erste = proben.first else { return false }
        let s = max(0, spaet - erste.spaet), a = max(0, ausgegeben - erste.ausgegeben)
        stand.fensterSpaet = s
        stand.fensterAusgegeben = a
        let anteil = a > 0 ? Double(s) / Double(a) : 0
        if jetzt - erste.t >= Self.fensterS * 0.5 { stand.hoechsterAnteil = max(stand.hoechsterAnteil, anteil) }
        guard s >= Self.grenzeSpaet, anteil >= Self.grenzeAnteil else {
            if stand.urteil == "wuerde_abschalten" { stand.urteil = "beobachtet" }
            return false
        }
        let text = "Geraet kommt nicht nach: Renderer verwarf \(s) von \(a) Bildern in \(Int((jetzt - erste.t).rounded())) s"
            + " (Pipeline-Latenz beim Einreihen im Mittel \(stand.verspaetungMsMittel) ms, hoechstens \(stand.verspaetungMsMax) ms;"
            + " nach \(stand.anlaufGrund), Anlauf \(Int(Self.anlaufS)) s nicht gewertet)"
            + (stand.lastUrsache.map { "; \($0)" } ?? "")
        if modus == .melden {
            // nur melden: einmal je Fenster zaehlen, Fenster neu beginnen
            stand.urteil = "wuerde_abschalten"
            stand.meldungen += 1
            stand.grund = text + ", nur gemeldet (GLAETTUNG_NETZ=melden)"
            proben = [(jetzt, spaet, ausgegeben)]
            return false
        }
        ruhen(text, jetzt: jetzt, verworfen: spaet)
        return true
    }

    /// Rueckfall auf die Originalrate (Wandler ruht). Ab `maxRueckfaelle` endgueltig fuer diese Wiedergabe.
    public mutating func ruhen(_ text: String, jetzt: Double, verworfen: Int?) {
        stand.rueckfaelle += 1
        stand.letzterRueckfall = text
        ruhigSeit = jetzt
        stand.ruhigS = 0
        if stand.rueckfaelle >= Self.maxRueckfaelle {
            stand.urteil = "abgeschaltet"
            stand.wiederanlaufInS = nil
            stand.grund = text + ", Originalrate bis zum Ende (\(stand.rueckfaelle). Rueckfall)"
        } else {
            stand.urteil = "ruht"
            stand.wiederanlaufInS = Self.ruhigS
            stand.grund = text + ", Originalrate; neuer Versuch nach \(Int(Self.ruhigS / 60)) Minuten ruhig"
        }
    }

    /// In Ruhe: true, wenn das Geraet `ruhigS` Sekunden lang ruhig war (Wiederanlauf; das Netz beginnt einen Anlauf).
    /// Ruhig heisst: keine Fremdlast, Thermik hoechstens fair, kein Stromsparmodus (`GlaettungsLast.ruhig`). Ohne
    /// Lastmessung zaehlt nur die Zeit. Verworfene Bilder werden nur mitgeschrieben, nicht gezaehlt (siehe oben).
    public mutating func pruefeRuhe(verworfen: Int?, jetzt: Double) -> Bool {
        guard stand.urteil == "ruht" else { return false }
        stand.rendererVerworfen = verworfen
        // Wiederanlauf erst, wenn das Geraet ruhig ist: sonst kippt es gleich wieder (zweiter Befund: Fremdlast ueber
        // Minuten). Die Ursache des Rueckfalls ist damit weg; die Kadenz pruefen Anlauf und Fenster danach wieder.
        if let l = stand.last, !l.ruhig { ruhigSeit = jetzt }
        let ruhig = jetzt - ruhigSeit
        stand.ruhigS = (ruhig * 10).rounded() / 10
        stand.wiederanlaufInS = max(0, ((Self.ruhigS - ruhig) * 10).rounded() / 10)
        guard ruhig >= Self.ruhigS else { return false }
        stand.wiederanlaeufe += 1
        stand.urteil = "beobachtet"
        stand.grund = nil
        stand.ruhigS = nil
        stand.wiederanlaufInS = nil
        anlauf("wiederanlauf", jetzt: jetzt)
        return true
    }

    /// Moduswechsel fertig (Weiche, etwa hoheQualitaet -> niedrigeLatenz nach einem Schub): aus der Ruhe in einen neuen
    /// Anlauf, die Zahl der Rueckfaelle bleibt
    public mutating func nachWechsel(_ grund: String, jetzt: Double) {
        guard stand.urteil != "abgeschaltet" else { return }
        stand.wechsel += 1
        stand.urteil = "beobachtet"
        stand.grund = nil; stand.ruhigS = nil; stand.wiederanlaufInS = nil
        anlauf(grund, jetzt: jetzt)
    }

    /// Prozessor scheitert: ebenfalls abgeschaltet, Grund von aussen
    public mutating func abgeschaltet(_ grund: String) {
        stand.urteil = "abgeschaltet"
        stand.grund = grund
    }
}
