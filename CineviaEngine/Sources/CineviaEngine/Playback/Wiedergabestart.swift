import Foundation

/// Messung von Start und Spulen (Auftrag Engine 20, Punkt 3): vom Oeffnen bzw. Spulen bis zum ersten gezeigten Bild und
/// bis zum ersten Zwischenbild der Glaettung. Zeiten in Millisekunden seit `open()` bzw. `seek(to:)`.
///
/// "Gezeigt" ist gerechnet, nicht abgetastet: ein Bild mit der PTS p steht auf dem Schirm, sobald es beim Renderer ist und
/// der Takt p erreicht, also bei max(eingereiht, Takt laeuft + (p - Taktzeit beim Anlaufen)). Die Abtastung des HUD
/// (`displayedPixelBuffer`) ist nicht auf jedem Weg lesbar (docs/offen.md 0v (1)); der Takt schon.
public struct Wiedergabestart: Sendable, Codable, Equatable {
    /// "oeffnen", "spulen" oder der Grund eines Neuaufsetzens ausserhalb eines Starts (Tonspur, Versatz, Rueckfall …)
    public var art: String
    public var zielS: Double
    /// Demuxer bereit (nur beim Oeffnen)
    public var bereitMs: Double?
    /// Jedes Aufsetzen in diesem Start: Grund, Ziel, Beginn, Wandler (Einrichten oder Reset), Spulen im Demuxer, Vorrat da
    public var aufsetzen: [Aufsetzen] = []
    /// "normal" oder "glaettung <modus>" beim letzten Aufsetzen
    public var weg = ""
    /// Erstes sichtbares Bild beim Renderer (letztes Aufsetzen)
    public var erstesBildMs: Double?
    /// Takt laeuft (Rate > 0) nach dem letzten Aufsetzen
    public var spielenMs: Double?
    /// Erstes Bild gezeigt (gerechnet, siehe oben); nil, solange der Takt steht
    public var gezeigtMs: Double?
    /// Erstes Zwischenbild beim Renderer und gezeigt (nur mit Glaettung)
    public var paarEingereihtMs: Double?
    public var paarMs: Double?
    /// Anlauf des Wandlers nach dem letzten Aufsetzen (Quellbilder zuerst oder sofort, Vorwaermen, versteckte Bilder)
    public var anlauf: BildratenWandler.Anlauf?

    public struct Aufsetzen: Sendable, Codable, Equatable {
        public var grund: String
        public var zielS: Double
        public var beginnMs: Double
        /// Vom Beginn der Wahl bis der Wandler bereit war (Reset, Uebernahme oder Warten auf das Einrichten)
        public var wandlerMs: Double?
        /// Dauer des Einrichtens selbst (im Hintergrund ab dem Oeffnen, sobald das Format feststand); nur wenn das
        /// Aufsetzen darauf warten musste
        public var einrichtenMs: Double?
        /// true: der Feeder las und puffte, waehrend der Wandler eingerichtet wurde (WandlerZusage); wandlerMs lief dann
        /// neben dem Vorrat, nicht davor
        public var wandlerParallel: Bool?
        public var spulenMs: Double?
        public var vorratMs: Double?
    }

    public init(art: String, zielS: Double) {
        self.art = art
        self.zielS = zielS
    }

    /// Eine Zeile fuer HUD und Protokoll: "spulen 1234,5 s: Bild 210 ms, glatt 450 ms (2× aufgesetzt)"
    public var kurz: String {
        var t = String(format: "%@ %.1f s: ", art, zielS)
        if let g = gezeigtMs { t += String(format: "Bild %.0f ms", g) } else if let e = erstesBildMs { t += String(format: "Bild bereit %.0f ms", e) } else { t += "Bild …" }
        if weg.hasPrefix("glaettung") {
            if let p = paarMs { t += String(format: ", glatt %.0f ms", p) } else { t += ", glatt …" }
        }
        if aufsetzen.count > 1 { t += " (\(aufsetzen.count)× aufgesetzt)" }
        return t
    }
}

/// Fuehrt `Wiedergabestart` mit (Engine, Hauptthread). Zeiten aus `systemUptime`.
final class StartMesser {
    private(set) var aktuell: Wiedergabestart?
    private(set) var verlauf: [Wiedergabestart] = []
    private var beginn = 0.0
    /// Takt angelaufen: Systemzeit und Taktzeit dabei
    private var takt: (uptime: Double, zeit: Double)?
    private var abgeschlossen = false
    static let verlaufMax = 8

    private func ms(_ uptime: Double) -> Double { ((uptime - beginn) * 10000).rounded() / 10 }

    /// Oeffnen oder Spulen beginnt einen neuen Start
    func beginne(_ art: String, ziel: Double, jetzt: Double = ProcessInfo.processInfo.systemUptime) {
        ablegen()
        aktuell = Wiedergabestart(art: art, zielS: (ziel * 10).rounded() / 10)
        beginn = jetzt
        takt = nil
        abgeschlossen = false
    }

    /// `seek(to:)`: ein neuer Start, ausser der laufende hat sein erstes Bild noch nicht gezeigt (dann gehoert das
    /// Aufsetzen zu ihm, etwa der Sprung zur Weiterschauen-Stelle direkt nach dem Oeffnen)
    func spulenAngefordert(ziel: Double, jetzt: Double = ProcessInfo.processInfo.systemUptime) {
        if aktuell == nil || abgeschlossen { beginne("spulen", ziel: ziel, jetzt: jetzt) }
    }

    func bereit(jetzt: Double = ProcessInfo.processInfo.systemUptime) {
        aktuell?.bereitMs = ms(jetzt)
    }

    /// Aufsetzen (restart): gehoert zum laufenden Start, solange dessen erstes Bild nicht gezeigt ist; sonst ein neuer
    func aufsetzen(_ grund: String, ziel: Double, jetzt: Double = ProcessInfo.processInfo.systemUptime) {
        if aktuell == nil || abgeschlossen { beginne(grund, ziel: ziel, jetzt: jetzt) }
        aktuell?.aufsetzen.append(.init(grund: grund, zielS: (ziel * 10).rounded() / 10, beginnMs: ms(jetzt)))
        aktuell?.erstesBildMs = nil; aktuell?.spielenMs = nil; aktuell?.gezeigtMs = nil
        aktuell?.paarEingereihtMs = nil; aktuell?.paarMs = nil; aktuell?.anlauf = nil
        takt = nil
    }

    /// Letztes Aufsetzen aendern
    private func letztes(_ f: (inout Wiedergabestart.Aufsetzen) -> Void) {
        guard var a = aktuell, !a.aufsetzen.isEmpty else { return }
        f(&a.aufsetzen[a.aufsetzen.count - 1])
        aktuell = a
    }

    func wandler(_ dauer: Double, weg: String, einrichten: Double? = nil, parallel: Bool = false) {
        letztes {
            $0.wandlerMs = (dauer * 10000).rounded() / 10
            $0.einrichtenMs = einrichten.map { ($0 * 10000).rounded() / 10 }
            $0.wandlerParallel = parallel ? true : nil
        }
        aktuell?.weg = weg
    }

    func spulen(_ dauer: Double) {
        letztes { $0.spulenMs = (dauer * 10000).rounded() / 10 }
    }

    func vorrat(jetzt: Double = ProcessInfo.processInfo.systemUptime) {
        let m = ms(jetzt)
        letztes { $0.vorratMs = m }
    }

    /// Takt laeuft an (Rate von 0 auf > 0 oder Takt mit Rate gesetzt)
    func taktLaeuft(zeit: Double, jetzt: Double = ProcessInfo.processInfo.systemUptime) {
        guard aktuell != nil, takt == nil, zeit.isFinite else { return }
        takt = (jetzt, zeit)
        aktuell?.spielenMs = ms(jetzt)
    }

    func taktSteht() {
        if !abgeschlossen { takt = nil; aktuell?.spielenMs = nil }
    }

    /// Stand mit den Zahlen des Feeders (erstes sichtbares Bild) und des Wandlers (Anlauf) nachrechnen
    func aktualisieren(erstesSichtbar: (uptime: Double, pts: Double)?, anlauf: BildratenWandler.Anlauf?,
                       jetzt: Double = ProcessInfo.processInfo.systemUptime) {
        guard var a = aktuell, !abgeschlossen else { return }
        if let e = erstesSichtbar { a.erstesBildMs = ms(e.uptime) }
        if let anlauf { a.anlauf = anlauf }
        if let t = takt, let e = erstesSichtbar {
            a.gezeigtMs = ms(max(e.uptime, t.uptime + max(0, e.pts - t.zeit)))
        }
        if let l = anlauf, let z = l.erstesZwischenbildMs, let p = l.erstesZwischenbildPTS {
            let eingereiht = l.resetUptime + z / 1000
            a.paarEingereihtMs = ms(eingereiht)
            if let t = takt { a.paarMs = ms(max(eingereiht, t.uptime + max(0, p - t.zeit))) }
        }
        aktuell = a
        // Fertig, wenn das erste Bild (und mit Glaettung das erste Zwischenbild) gezeigt ist, oder nach 30 s
        let glatt = a.weg.hasPrefix("glaettung") && a.anlauf?.ersterAufrufFehler == nil
        if a.gezeigtMs != nil, !glatt || a.paarMs != nil { abgeschlossen = true }
        if jetzt - beginn > 30 { abgeschlossen = true }
    }

    private func ablegen() {
        guard let a = aktuell else { return }
        verlauf.append(a)
        if verlauf.count > Self.verlaufMax { verlauf.removeFirst(verlauf.count - Self.verlaufMax) }
        aktuell = nil
    }

    /// Letzte Starts, der laufende zuletzt
    var alle: [Wiedergabestart] { verlauf + (aktuell.map { [$0] } ?? []) }
}
