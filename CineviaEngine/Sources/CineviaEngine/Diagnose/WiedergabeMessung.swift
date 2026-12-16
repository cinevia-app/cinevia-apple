import Foundation
import os

// Messwerte der Wiedergabe (Auftrag Engine 52, Teil 1): wo bremst es, wenn ein UHD-Abbild am Netz stockt? Netz (angefordert
// gegen erhalten, offene Anfragen), Demuxer (Zeit je MB ohne Warten aufs Netz), Puffer (Netz und vor den Renderern),
// Stocker, verworfene Bilder, CPU der App. Einmal je Sekunde als Zeile ueber `Logger` (Kategorie `wiedergabe`) und als
// `PlaybackEngine.messwerte` fuer die Einblendung.

/// Prozessweite Zaehler, die E/A, Blockleser und Feeder fortschreiben. Es laeuft immer nur eine Wiedergabe; die Engine
/// bildet je Sekunde die Unterschiede (`WiedergabeMesser`).
public final class WiedergabeZaehler: @unchecked Sendable {
    public static let geteilt = WiedergabeZaehler()
    private let lock = NSLock()

    public struct Stand: Sendable, Equatable {
        /// HTTP: angeforderte und erhaltene Bytes, Zahl der Anfragen, ihre Dauer (ns)
        public var angefordert: Int64 = 0
        public var erhalten: Int64 = 0
        public var anfragen = 0
        public var anfragenFertig = 0
        public var anfrageNs: UInt64 = 0
        public var anfrageNsMax: UInt64 = 0
        /// Gerade offene Anfragen und ihre angeforderte Groesse
        public var offen = 0
        public var offenBytes: Int64 = 0
        /// Blockleser: Warten auf Daten der Quelle (ns, nur ueber 1 ms) und schon gelesener bzw. angeforderter Vorrat
        /// hinter der Leseposition (Bytes) des zuletzt lesenden Blocklesers
        public var leseWarteNs: UInt64 = 0
        public var netzVorrat: Int64 = 0
        public var netzVorratUnterwegs: Int64 = 0
        /// Feeder: Zeit in `nextPacket` (ns, mit Warten aufs Netz), Nutzdaten der Pakete (Bytes), Zeit fuers Bauen der
        /// Sample-Buffer (ns), Zeit, in der er wegen voller Warteschlangen schlief (ns)
        public var demuxNs: UInt64 = 0
        public var demuxWarteNs: UInt64 = 0
        public var demuxBytes: Int64 = 0
        public var aufbereitenNs: UInt64 = 0
        public var vollNs: UInt64 = 0
        /// Renderer fragte nach Bildern, die Warteschlange war leer (Feeder kam nicht nach)
        public var bildHunger = 0
    }

    private var s = Stand()

    public var stand: Stand { lock.withLock { s } }

    func anfrageBeginn(_ bytes: Int) {
        lock.withLock { s.angefordert += Int64(bytes); s.anfragen += 1; s.offen += 1; s.offenBytes += Int64(bytes) }
    }

    func anfrageEnde(angefordert: Int, erhalten: Int, ns: UInt64) {
        lock.withLock {
            s.erhalten += Int64(erhalten); s.anfragenFertig += 1; s.anfrageNs += ns; s.anfrageNsMax = max(s.anfrageNsMax, ns)
            s.offen = max(0, s.offen - 1); s.offenBytes = max(0, s.offenBytes - Int64(angefordert))
        }
    }

    func leseWarten(_ ns: UInt64) {
        guard ns >= 1_000_000 else { return }
        lock.withLock { s.leseWarteNs += ns }
    }

    func vorrat(_ bytes: Int64, unterwegs: Int64) {
        lock.withLock { s.netzVorrat = bytes; s.netzVorratUnterwegs = unterwegs }
    }

    func demux(ns: UInt64, warteNs: UInt64, bytes: Int, aufbereitenNs: UInt64) {
        lock.withLock { s.demuxNs += ns; s.demuxWarteNs += warteNs; s.demuxBytes += Int64(bytes); s.aufbereitenNs += aufbereitenNs }
    }

    func voll(_ ns: UInt64) { lock.withLock { s.vollNs += ns } }

    /// Laengste Anfrage seit dem letzten Abholen (ns), danach von vorn (je Sekunde)
    func anfrageMaxAbholen() -> UInt64 { lock.withLock { defer { s.anfrageNsMax = 0 }; return s.anfrageNsMax } }
    func hunger() { lock.withLock { s.bildHunger += 1 } }

    /// Nur die Warte-Summe des Blocklesers (fuer den Feeder: Demux-Zeit ohne Netz)
    var leseWarteNsJetzt: UInt64 { lock.withLock { s.leseWarteNs } }
}

/// Werte einer Sekunde, fuer Log und Einblendung
public struct WiedergabeMesswerte: Sendable, Codable, Equatable {
    /// Stelle im Film (s) und Zustand der Engine
    public var position: Double
    public var zustand: String
    /// Mbit/s, die die App in dieser Sekunde angefordert bzw. erhalten hat
    public var angefordertMbit: Double
    public var erhaltenMbit: Double
    /// Offene Anfragen und ihre Groesse (MB), fertige Anfragen dieser Sekunde, mittlere und laengste Dauer (ms)
    public var offen: Int
    public var offenMB: Double
    public var anfragen: Int
    public var anfrageMs: Double?
    public var anfrageMsMax: Double?
    /// Groesse eines Leseblocks (MB) und vorausgelesene Bloecke laut Pufferung
    public var blockMB: Double
    public var vorausBloecke: Int
    /// Netzpuffer: gelesen hinter der Leseposition und noch unterwegs (MB)
    public var netzpufferMB: Double
    public var netzUnterwegsMB: Double
    /// Demuxer: ms reine Rechenzeit (ohne Warten aufs Netz) je MB Nutzdaten, MB/s Nutzdaten, ms Warten aufs Netz in
    /// dieser Sekunde, ms Sample-Buffer bauen, ms Schlaf wegen voller Warteschlangen
    public var demuxMsJeMB: Double?
    public var demuxMBs: Double
    public var netzWarteMs: Double
    public var aufbereitenMs: Double
    public var vollMs: Double
    /// Renderer fand die Bild-Warteschlange leer (Feeder kam nicht nach), Zahl in dieser Sekunde
    public var bildHunger: Int
    /// Dekodierpuffer: Warteschlangen vor den Renderern (Pakete) und Vorsprung von Bild und Ton vor dem Takt (s)
    public var bildWarteschlange: Int
    public var tonWarteschlange: Int
    public var vorsprungBild: Double?
    public var vorsprungTon: Double?
    /// Stocker (Puffern) seit dem Oeffnen, ihre Gesamtdauer und die Dauer des letzten (ms); laeuft gerade einer
    public var stocker: Int
    public var stockerMs: Double
    public var stockerLetzterMs: Double?
    public var puffert: Bool
    /// Vom Renderer verworfene Bilder seit dem Oeffnen und in dieser Sekunde (AVVideoPerformanceMetrics)
    public var verworfen: Int?
    public var verworfenSekunde: Int?
    /// CPU der App in Prozent eines Kerns (kann ueber 100 liegen), Kerne, Thermik
    public var cpu: Double?
    public var kerne: Int
    public var thermik: String

    /// Eine Zeile fuers Log: Schluessel=Wert, Einheiten im Schluessel
    public var zeile: String {
        func f(_ v: Double?, _ n: Int = 1) -> String { v.map { String(format: "%.\(n)f", $0) } ?? "-" }
        var t = "pos=\(f(position)) zustand=\(zustand)"
        t += " netz_an_mbit=\(f(angefordertMbit)) netz_er_mbit=\(f(erhaltenMbit))"
        t += " offen=\(offen) offen_mb=\(f(offenMB)) anfragen=\(anfragen) anfrage_ms=\(f(anfrageMs, 0)) anfrage_ms_max=\(f(anfrageMsMax, 0))"
        t += " block_mb=\(f(blockMB)) voraus=\(vorausBloecke) netzpuffer_mb=\(f(netzpufferMB)) unterwegs_mb=\(f(netzUnterwegsMB))"
        t += " demux_ms_je_mb=\(f(demuxMsJeMB, 2)) demux_mb_s=\(f(demuxMBs, 2)) netz_warte_ms=\(f(netzWarteMs, 0))"
        t += " aufbereiten_ms=\(f(aufbereitenMs, 0)) voll_ms=\(f(vollMs, 0)) hunger=\(bildHunger)"
        t += " bild_q=\(bildWarteschlange) ton_q=\(tonWarteschlange) vorsprung_bild_s=\(f(vorsprungBild, 2)) vorsprung_ton_s=\(f(vorsprungTon, 2))"
        t += " stocker=\(stocker) stocker_ms=\(f(stockerMs, 0)) stocker_letzter_ms=\(f(stockerLetzterMs, 0)) puffert=\(puffert ? 1 : 0)"
        t += " verworfen=\(verworfen.map(String.init) ?? "-") verworfen_s=\(verworfenSekunde.map(String.init) ?? "-")"
        t += " cpu_prozent=\(f(cpu, 0)) kerne=\(kerne) thermik=\(thermik)"
        return t
    }

    /// Kurze Zeilen fuer die Einblendung (tvOS, aus 3 m lesbar)
    public var anzeige: [String] {
        func f(_ v: Double?, _ n: Int = 1) -> String { v.map { String(format: "%.\(n)f", $0) } ?? "–" }
        return [
            "Netz  angefordert \(f(angefordertMbit)) · erhalten \(f(erhaltenMbit)) Mbit/s",
            "Anfragen offen \(offen) (\(f(offenMB)) MB) · fertig \(anfragen) · \(f(anfrageMs, 0)) ms (max \(f(anfrageMsMax, 0)))",
            "Netzpuffer \(f(netzpufferMB)) MB · unterwegs \(f(netzUnterwegsMB)) MB · Block \(f(blockMB)) MB × \(vorausBloecke)",
            "Demux \(f(demuxMsJeMB, 2)) ms/MB · \(f(demuxMBs, 2)) MB/s · Netz-Warten \(f(netzWarteMs, 0)) ms · voll \(f(vollMs, 0)) ms",
            "Puffer Bild \(bildWarteschlange) (\(f(vorsprungBild, 2)) s) · Ton \(tonWarteschlange) (\(f(vorsprungTon, 2)) s) · leer \(bildHunger)",
            "Stocker \(stocker) · \(f(stockerMs / 1000)) s · letzter \(f(stockerLetzterMs.map { $0 / 1000 })) s\(puffert ? " · PUFFERT" : "")",
            "Verworfen \(verworfen.map(String.init) ?? "–") (+\(verworfenSekunde.map(String.init) ?? "–")) · CPU \(f(cpu, 0)) % (\(kerne) Kerne) · \(thermik)",
        ]
    }

    /// Log der Wiedergabe: Subsystem der App, Kategorie `wiedergabe`
    public static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "software.juergenkoller.cinevia", category: "wiedergabe")
}

/// Rechnet aus zwei Staenden der Zaehler die Werte einer Sekunde (gehoert der Engine)
struct WiedergabeMesser {
    private var letzter: (stand: WiedergabeZaehler.Stand, zeit: Double, cpu: Double, verworfen: Int?)?

    /// Engine-Seite einer Messung
    struct Engine {
        var position: Double
        var zustand: String
        var bildWarteschlange = 0
        var tonWarteschlange = 0
        var vorsprungBild: Double?
        var vorsprungTon: Double?
        var stocker = 0
        var stockerMs = 0.0
        var stockerLetzterMs: Double?
        var puffert = false
        var verworfen: Int?
        var blockMB = 4.0
        var vorausBloecke = 0
    }

    mutating func zuruecksetzen() { letzter = nil }

    /// nil beim ersten Aufruf (noch kein Vergleich)
    mutating func messen(_ e: Engine, stand: WiedergabeZaehler.Stand = WiedergabeZaehler.geteilt.stand,
                         jetzt: Double = ProcessInfo.processInfo.systemUptime,
                         cpuZeit: Double = GlaettungsLast.Messer.prozessZeit(),
                         anfrageNsMax: UInt64 = WiedergabeZaehler.geteilt.anfrageMaxAbholen()) -> WiedergabeMesswerte? {
        defer { letzter = (stand, jetzt, cpuZeit, e.verworfen) }
        guard let l = letzter, jetzt - l.zeit > 0.2 else { return nil }
        var n = stand
        n.anfrageNsMax = anfrageNsMax
        return Self.werte(e, alt: l.stand, neu: n, dt: jetzt - l.zeit, cpu: (cpuZeit - l.cpu) / (jetzt - l.zeit) * 100,
                          verworfenVorher: l.verworfen)
    }

    static func werte(_ e: Engine, alt a: WiedergabeZaehler.Stand, neu n: WiedergabeZaehler.Stand, dt: Double, cpu: Double?,
                      verworfenVorher: Int?) -> WiedergabeMesswerte {
        func d<T: BinaryInteger>(_ x: T, _ y: T) -> Double { x >= y ? Double(x - y) : 0 }
        let mb = 1_048_576.0
        let fertig = max(0, n.anfragenFertig - a.anfragenFertig)
        let demuxBytes = d(n.demuxBytes, a.demuxBytes)
        let demuxRein = max(0, d(n.demuxNs, a.demuxNs) - d(n.demuxWarteNs, a.demuxWarteNs))
        let kurz = { (v: Double) in (v * 10).rounded() / 10 }
        return WiedergabeMesswerte(
            position: kurz(e.position), zustand: e.zustand,
            angefordertMbit: kurz(d(n.angefordert, a.angefordert) * 8 / 1e6 / dt),
            erhaltenMbit: kurz(d(n.erhalten, a.erhalten) * 8 / 1e6 / dt),
            offen: n.offen, offenMB: kurz(Double(n.offenBytes) / mb), anfragen: fertig,
            anfrageMs: fertig > 0 ? (d(n.anfrageNs, a.anfrageNs) / Double(fertig) / 1e6).rounded() : nil,
            anfrageMsMax: n.anfrageNsMax > 0 ? (Double(n.anfrageNsMax) / 1e6).rounded() : nil,
            blockMB: e.blockMB, vorausBloecke: e.vorausBloecke,
            netzpufferMB: kurz(Double(n.netzVorrat) / mb), netzUnterwegsMB: kurz(Double(n.netzVorratUnterwegs) / mb),
            demuxMsJeMB: demuxBytes >= 65536 ? (demuxRein / 1e6 / (demuxBytes / mb) * 100).rounded() / 100 : nil,
            demuxMBs: (demuxBytes / mb / dt * 100).rounded() / 100,
            netzWarteMs: (d(n.demuxWarteNs, a.demuxWarteNs) / 1e6 / dt).rounded(),
            aufbereitenMs: (d(n.aufbereitenNs, a.aufbereitenNs) / 1e6 / dt).rounded(),
            vollMs: (d(n.vollNs, a.vollNs) / 1e6 / dt).rounded(),
            bildHunger: max(0, n.bildHunger - a.bildHunger),
            bildWarteschlange: e.bildWarteschlange, tonWarteschlange: e.tonWarteschlange,
            vorsprungBild: e.vorsprungBild.map { ($0 * 100).rounded() / 100 }, vorsprungTon: e.vorsprungTon.map { ($0 * 100).rounded() / 100 },
            stocker: e.stocker, stockerMs: e.stockerMs.rounded(), stockerLetzterMs: e.stockerLetzterMs?.rounded(), puffert: e.puffert,
            verworfen: e.verworfen,
            verworfenSekunde: e.verworfen.flatMap { v in verworfenVorher.map { max(0, v - $0) } },
            cpu: cpu.map { $0.rounded() }, kerne: ProcessInfo.processInfo.activeProcessorCount,
            thermik: GlaettungsLast.Messer.thermik())
    }
}
