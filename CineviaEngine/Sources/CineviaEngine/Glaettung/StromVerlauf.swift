import Foundation

/// Energie messen (Auftrag Engine 26, Punkt 4): waehrend der Wiedergabe merkt die Engine alle 30 s Akkustand, Netz, Thermik
/// und ob der Wandler rechnet. Daraus: Verbrauch in Prozent je Minute mit und ohne Glaettung (nur ohne Netz) und die
/// Thermik ueber die Zeit. Lauf AP in docs/geraetetest.md liest die Zahlen aus `glaettung_lesen.strom`.
public struct StromProbe: Sendable, Equatable, Codable {
    public var zeit: Date
    /// 0 … 1, nil: unbekannt (Simulator, Mac ohne Akku, Apple TV)
    public var akku: Double?
    public var amNetz: Bool?
    /// nominal, fair, serious, critical
    public var thermik: String
    /// Der Wandler rechnet Zwischenbilder (nicht: aus, nicht: ruht)
    public var glatt: Bool

    public init(zeit: Date, akku: Double?, amNetz: Bool?, thermik: String, glatt: Bool) {
        self.zeit = zeit; self.akku = akku; self.amNetz = amNetz; self.thermik = thermik; self.glatt = glatt
    }
}

public struct StromVerlauf: Sendable, Equatable {
    /// Abstand der Proben; ein Wechsel (Glaettung, Netz, Thermik, Akkustufe) wird sofort gemerkt
    public static let abstand = 30.0
    /// Hoechstens so viele Proben (bei 30 s rund 6 Stunden Wiedergabe)
    public static let grenze = 720
    /// Eine Luecke ueber dieser Dauer (Pause, App im Hintergrund, andere Datei) trennt Abschnitte
    public static let luecke = 120.0
    /// Ein Abschnitt zaehlt erst, wenn zwischen der ersten und der letzten Akkustufe so viel Zeit liegt
    public static let mindestMessung = 300.0

    public private(set) var proben: [StromProbe] = []

    public init() {}

    /// Probe merken, wenn `abstand` um ist oder sich etwas geaendert hat
    public mutating func merke(_ p: StromProbe) {
        if let l = proben.last {
            let gleich = l.akku == p.akku && l.amNetz == p.amNetz && l.thermik == p.thermik && l.glatt == p.glatt
            if gleich, p.zeit.timeIntervalSince(l.zeit) < Self.abstand { return }
        }
        proben.append(p)
        if proben.count > Self.grenze { proben.removeFirst(proben.count - Self.grenze) }
    }

    /// Zusammenhaengende Wiedergabe in gleicher Lage (Glaettung, Netz)
    public struct Abschnitt: Sendable, Equatable {
        public var beginn: Date
        public var ende: Date
        public var glatt: Bool
        public var amNetz: Bool?
        public var akkuVon: Double?
        public var akkuBis: Double?
        /// Verbrauch zwischen der ersten und der letzten Akkustufe (Prozent je Minute); nil: am Netz, zu kurz oder keine
        /// zwei Stufen
        public var prozentJeMinute: Double?
        /// Dauer zwischen der ersten und der letzten Stufe in Minuten (0 ohne Messung)
        public var messMinuten: Double
        public var minuten: Double { ende.timeIntervalSince(beginn) / 60 }
    }

    public var abschnitte: [Abschnitt] {
        var r: [Abschnitt] = []
        var start = 0
        func schliesse(_ bis: Int) {
            guard bis > start else { return }
            let teil = Array(proben[start..<bis])
            var a = Abschnitt(beginn: teil[0].zeit, ende: teil[teil.count - 1].zeit, glatt: teil[0].glatt, amNetz: teil[0].amNetz,
                              akkuVon: teil[0].akku, akkuBis: teil[teil.count - 1].akku, prozentJeMinute: nil, messMinuten: 0)
            // Der Akkustand kommt in Stufen (1 %): von der ersten bis zur letzten Stufe messen, sonst zaehlte der
            // angebrochene Rest der ersten Stufe mit
            if teil[0].amNetz == false {
                var stufen: [(Date, Double)] = []
                for i in 1..<teil.count {
                    if let v = teil[i - 1].akku, let n = teil[i].akku, n != v { stufen.append((teil[i].zeit, n)) }
                }
                if let erste = stufen.first, let letzte = stufen.last {
                    let dauer = letzte.0.timeIntervalSince(erste.0)
                    let fall = erste.1 - letzte.1
                    if dauer >= Self.mindestMessung, fall > 0 {
                        a.prozentJeMinute = fall * 100 / (dauer / 60)
                        a.messMinuten = dauer / 60
                    }
                }
            }
            r.append(a)
        }
        for i in proben.indices.dropFirst() {
            let v = proben[i - 1], n = proben[i]
            if n.glatt != v.glatt || n.amNetz != v.amNetz || n.zeit.timeIntervalSince(v.zeit) > Self.luecke {
                schliesse(i)
                start = i
            }
        }
        schliesse(proben.count)
        return r
    }

    /// Verbrauch ueber alle gemessenen Abschnitte dieser Lage: (Prozent je Minute, gemessene Minuten)
    public func verbrauch(glatt: Bool) -> (prozentJeMinute: Double, minuten: Double)? {
        let a = abschnitte.filter { $0.glatt == glatt && $0.prozentJeMinute != nil }
        let minuten = a.reduce(0) { $0 + $1.messMinuten }
        guard minuten > 0 else { return nil }
        let fall = a.reduce(0) { $0 + ($1.prozentJeMinute ?? 0) * $1.messMinuten }
        return (fall / minuten, minuten)
    }

    /// Thermik ueber die Zeit: jeder Wechsel
    public struct ThermikWechsel: Sendable, Equatable {
        public var zeit: Date
        public var thermik: String
        public var glatt: Bool
    }

    public var thermikWechsel: [ThermikWechsel] {
        var r: [ThermikWechsel] = []
        for p in proben where r.last?.thermik != p.thermik { r.append(.init(zeit: p.zeit, thermik: p.thermik, glatt: p.glatt)) }
        return r
    }

    /// Minuten je Thermik-Zustand, getrennt nach mit und ohne Glaettung (Luecken zaehlen nicht)
    public func thermikMinuten(glatt: Bool) -> [String: Double] {
        var r: [String: Double] = [:]
        for i in proben.indices.dropFirst() {
            let v = proben[i - 1], d = proben[i].zeit.timeIntervalSince(v.zeit)
            if v.glatt == glatt, d <= Self.luecke { r[v.thermik, default: 0] += d / 60 }
        }
        return r
    }
}

/// Was die Wiedergabe auf diesem Geraet an Akku kostet, gelernt aus den Verlaeufen (die App merkt es je Geraet)
public struct StromVerbrauch: Sendable, Equatable, Codable {
    public struct Rate: Sendable, Equatable, Codable {
        public var prozentJeMinute: Double
        /// Gemessene Minuten, auf denen die Zahl beruht
        public var minuten: Double
        public var vom: Date

        public init(prozentJeMinute: Double, minuten: Double, vom: Date) {
            self.prozentJeMinute = prozentJeMinute; self.minuten = minuten; self.vom = vom
        }
    }

    public var mit: Rate?
    public var ohne: Rate?

    public init(mit: Rate? = nil, ohne: Rate? = nil) { self.mit = mit; self.ohne = ohne }

    /// Erst ab so vielen gemessenen Minuten je Lage gilt die Zahl (zwei bis drei Akkustufen sind noch Zufall)
    public static let mindestMinuten = 15.0
    /// Aeltere Messungen zaehlen hoechstens so viele Minuten (Helligkeit und Inhalt wechseln; Neues soll durchkommen)
    public static let gedaechtnis = 120.0

    /// Beide Lagen gemessen und Glaettung kostet mehr: dann laesst sich die Reichweite rechnen
    public var gilt: Bool {
        guard let m = mit, let o = ohne, m.minuten >= Self.mindestMinuten, o.minuten >= Self.mindestMinuten else { return false }
        return o.prozentJeMinute > 0 && m.prozentJeMinute > o.prozentJeMinute
    }

    /// Mehrverbrauch der Glaettung in Prozent je Minute (nil ohne beide Messungen)
    public var mehr: Double? {
        guard let m = mit, let o = ohne else { return nil }
        return m.prozentJeMinute - o.prozentJeMinute
    }

    /// Eine neue Messung dazunehmen: Mittel nach Minuten, das Alte hoechstens mit `gedaechtnis`
    public func mit(messung: (prozentJeMinute: Double, minuten: Double)?, glatt: Bool, jetzt: Date) -> StromVerbrauch {
        guard let n = messung, n.minuten > 0, n.prozentJeMinute > 0 else { return self }
        var r = self
        let alt = glatt ? mit : ohne
        let gewicht = min(alt?.minuten ?? 0, Self.gedaechtnis)
        let summe = gewicht + n.minuten
        let rate = ((alt?.prozentJeMinute ?? 0) * gewicht + n.prozentJeMinute * n.minuten) / summe
        let neu = Rate(prozentJeMinute: rate, minuten: summe, vom: jetzt)
        if glatt { r.mit = neu } else { r.ohne = neu }
        return r
    }
}

/// Reichweite statt Schwelle (Auftrag Engine 26, Punkt 4, Entscheidung in docs/offen.md 1d): ohne Netz ruht die Glaettung
/// nicht ab einem festen Akkustand, sondern wenn der Akku mit Glaettung nicht bis zum Ende des Films reicht. Gerechnet
/// mit dem auf diesem Geraet gemessenen Verbrauch; ohne Messung gilt nur die alte Regel (unter 20 %, Stromsparmodus).
public enum StromReichweite {
    /// Am Ende des Films soll so viel uebrig sein
    public static let reserve = 0.05
    /// Sicherheit auf die Restdauer (Spulen, Abspann, Messfehler)
    public static let aufschlag = 1.1
    /// Nach dem Ruhen erst wieder anlaufen, wenn so viele Minuten Luft sind (kein Pendeln an der Grenze)
    public static let luftMinuten = 3.0

    /// Minuten, die der Akku mit Glaettung noch traegt: bis zur 20-%-Grenze mit, danach (dort ruht sie ohnehin) ohne,
    /// bis zur Reserve
    public static func minutenMitGlaettung(akku: Double, verbrauch v: StromVerbrauch) -> Double? {
        guard let m = v.mit?.prozentJeMinute, let o = v.ohne?.prozentJeMinute, m > 0, o > 0 else { return nil }
        let grenze = GlaettungsStrom.akkuGrenze
        let oben = max(0, akku - grenze) * 100 / m
        let unten = max(0, min(akku, grenze) - reserve) * 100 / o
        return oben + unten
    }

    public static func minutenOhneGlaettung(akku: Double, verbrauch v: StromVerbrauch) -> Double? {
        guard let o = v.ohne?.prozentJeMinute, o > 0 else { return nil }
        return max(0, akku - reserve) * 100 / o
    }

    /// Grund, die Glaettung ruhen zu lassen, nil: der Akku reicht (oder es laesst sich nicht rechnen). `ruht`: sie ruht
    /// schon deswegen (dann erst mit `luftMinuten` Luft wieder anlaufen).
    public static func grund(akku: Double?, amNetz: Bool?, verbrauch: StromVerbrauch?, restMinuten: Double, ruht: Bool) -> String? {
        guard let akku, akku >= 0, amNetz == false, let v = verbrauch, v.gilt, restMinuten > 1,
              let traegt = minutenMitGlaettung(akku: akku, verbrauch: v) else { return nil }
        let braucht = restMinuten * aufschlag + (ruht ? luftMinuten : 0)
        guard traegt < braucht else { return nil }
        return String(format: "Akku %.0f %% reicht mit Glaettung nicht bis zum Ende (noch %.0f min, Akku fuer %.0f min)",
                      akku * 100, restMinuten, traegt)
    }
}
