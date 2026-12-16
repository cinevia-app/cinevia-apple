import Foundation

// Diagnose-Protokoll fuer Geraetetests ohne Menschen (Auftrag Engine 53): Der Owner-Vertreter startet die App per
// `devicectl device process launch` mit Startargumenten (`-diag.abspielen`, `-diag.protokoll 1`, …), laesst sie laufen und
// holt danach `Documents/Diagnose` aus dem App-Container. Hier liegt der Teil ohne Oberflaeche: JSON-Lines-Datei (Kopf,
// Messwerte je Sekunde, Ereignisse), Aufraeumen auf eine Hoechstzahl Dateien und die Zusammenfassung `letzter-lauf.json`.
// Die App (DiagnoseLauf.swift, nur Debug und Release-Test) fuellt beides.

/// Kopfzeile eines Protokolls: Geraet, App, Server, Fassung
public struct DiagnoseKopf: Codable, Sendable, Equatable {
    public struct Fassung: Codable, Sendable, Equatable {
        public var datei: String?
        public var container: String?
        public var aufloesung: String?
        public var codec: String?
        public var profil: String?
        public var bildrate: Double?
        public var hdr: [String]?
        public var ton: [String]?
        public var dauer: Double?
        public var bitrateMbit: Double?
        public init(datei: String? = nil, container: String? = nil, aufloesung: String? = nil, codec: String? = nil,
                    profil: String? = nil, bildrate: Double? = nil, hdr: [String]? = nil, ton: [String]? = nil,
                    dauer: Double? = nil, bitrateMbit: Double? = nil) {
            self.datei = datei; self.container = container; self.aufloesung = aufloesung; self.codec = codec
            self.profil = profil; self.bildrate = bildrate; self.hdr = hdr; self.ton = ton; self.dauer = dauer
            self.bitrateMbit = bitrateMbit
        }
    }

    public var geraet: String
    public var modell: String
    public var system: String
    public var appVersion: String
    public var appBuild: String
    public var appCommit: String?
    public var konfiguration: String
    public var serverName: String?
    public var serverVersion: String?
    public var serverProtokoll: String?
    public var titelId: String?
    public var titel: String?
    public var fassung: Fassung?
    public var hlsAbbild: Bool
    public var argumente: [String]

    public init(geraet: String, modell: String, system: String, appVersion: String, appBuild: String, appCommit: String?,
                konfiguration: String, serverName: String? = nil, serverVersion: String? = nil, serverProtokoll: String? = nil,
                titelId: String? = nil, titel: String? = nil, fassung: Fassung? = nil, hlsAbbild: Bool, argumente: [String]) {
        self.geraet = geraet; self.modell = modell; self.system = system; self.appVersion = appVersion
        self.appBuild = appBuild; self.appCommit = appCommit; self.konfiguration = konfiguration
        self.serverName = serverName; self.serverVersion = serverVersion; self.serverProtokoll = serverProtokoll
        self.titelId = titelId; self.titel = titel; self.fassung = fassung; self.hlsAbbild = hlsAbbild
        self.argumente = argumente
    }
}

/// Ein Ereignis des Laufs (start, weg, aushandeln, stocker, rueckfall, fehler, ende, …)
public struct DiagnoseEreignis: Codable, Sendable, Equatable {
    public var ereignis: String
    public var text: String?
    public var position: Double?
    public var dauerMs: Double?
    public init(_ ereignis: String, text: String? = nil, position: Double? = nil, dauerMs: Double? = nil) {
        self.ereignis = ereignis; self.text = text; self.position = position; self.dauerMs = dauerMs
    }
}

/// Schreibt eine JSON-Lines-Datei: je Zeile ein Objekt mit `art` (kopf, messwerte, ereignis, zusammenfassung), `t`
/// (Sekunden seit Beginn des Laufs) und `uhr` (ISO 8601). Jede Zeile geht sofort in die Datei (kein Puffer): bricht die
/// App ab (`--terminate-existing`, Absturz), steht alles bis zur letzten Sekunde darin.
public final class MesslaufProtokoll {
    public let datei: URL
    private var handle: FileHandle?
    private let beginn: Date
    private let uhr = ISO8601DateFormatter()
    public private(set) var zeilen = 0

    /// Legt `ordner` an, raeumt alte Protokolle bis auf `behalten - 1` weg und oeffnet `<name>.jsonl`.
    public init(ordner: URL, name: String, behalten: Int = 20, beginn: Date = Date()) throws {
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        Self.aufraeumen(ordner: ordner, endung: "jsonl", behalten: max(behalten - 1, 0))
        datei = ordner.appendingPathComponent(name).appendingPathExtension("jsonl")
        FileManager.default.createFile(atPath: datei.path, contents: nil)
        handle = try FileHandle(forWritingTo: datei)
        self.beginn = beginn
        uhr.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    deinit { try? handle?.close() }

    public func kopf(_ k: DiagnoseKopf, jetzt: Date = Date()) { schreibe("kopf", k, jetzt: jetzt) }
    /// Messwerte mit denselben Schluesseln wie die Log-Zeile aus Engine 52 (`WiedergabeMesswerte.zeile`)
    public func messwerte(_ m: WiedergabeMesswerte, jetzt: Date = Date()) { schreibe("messwerte", m.felder, jetzt: jetzt) }
    public func ereignis(_ e: DiagnoseEreignis, jetzt: Date = Date()) { schreibe("ereignis", e, jetzt: jetzt) }
    public func zusammenfassung(_ z: DiagnoseZusammenfassung, jetzt: Date = Date()) { schreibe("zusammenfassung", z, jetzt: jetzt) }

    /// Schliesst die Datei (danach schreibt nichts mehr)
    public func schliessen() {
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
    }

    public var offen: Bool { handle != nil }

    private func schreibe<T: Encodable>(_ art: String, _ wert: T, jetzt: Date) {
        guard let handle, let json = try? Self.encoder.encode(wert),
              var zeile = Self.zeile(art: art, json: json, t: jetzt.timeIntervalSince(beginn), uhr: uhr.string(from: jetzt))
        else { return }
        zeile.append(0x0A)
        do { try handle.write(contentsOf: zeile); zeilen += 1 } catch { schliessen() }
    }

    /// Eine Zeile ohne Zeilenende: art, t (0,1 s) und uhr vorn, danach die Felder des Werts (JSON-Objekt) in snake_case.
    /// Zusammengesetzt statt ueber JSONSerialization, damit Zahlen kurz bleiben (23.976 statt 23.975999999999999).
    public static func zeile(art: String, json: Data, t: Double, uhr: String) -> Data? {
        guard json.first == UInt8(ascii: "{"), json.last == UInt8(ascii: "}") else { return nil }
        var d = Data("{\"art\":\"\(art)\",\"t\":\(String(format: "%.1f", t)),\"uhr\":\"\(uhr)\"".utf8)
        let rest = json.dropFirst()
        if rest.count > 1 { d.append(UInt8(ascii: ",")) }
        d.append(contentsOf: rest)
        return d
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return e
    }

    /// Haelt im Ordner hoechstens `behalten` Dateien mit der Endung; die Namen beginnen mit dem Zeitstempel, also fallen
    /// die alphabetisch ersten weg. Gibt die geloeschten Namen zurueck.
    @discardableResult
    public static func aufraeumen(ordner: URL, endung: String, behalten: Int) -> [String] {
        let fm = FileManager.default
        guard let namen = try? fm.contentsOfDirectory(atPath: ordner.path) else { return [] }
        let passende = namen.filter { ($0 as NSString).pathExtension == endung }.sorted()
        guard passende.count > behalten else { return [] }
        let weg = Array(passende.prefix(passende.count - behalten))
        for n in weg { try? fm.removeItem(at: ordner.appendingPathComponent(n)) }
        return weg
    }

    /// Dateiname: `<yyyyMMdd-HHmmss>-<titel>`, Titel auf Buchstaben, Ziffern und `-` gekuerzt (hoechstens 40 Zeichen)
    public static func name(zeit: Date, titel: String?) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyyMMdd-HHmmss"
        var s = f.string(from: zeit)
        let t = (titel ?? "").unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? String($0) : "-" }
            .joined().split(separator: "-").joined(separator: "-")
        if !t.isEmpty { s += "-" + String(t.prefix(40)) }
        return s
    }
}

/// Ein Feld einer Messwerte-Zeile (Zahl, ganze Zahl, Text oder null)
public enum MessFeld: Encodable, Sendable, Equatable {
    case zahl(Double), ganz(Int), text(String), leer

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .zahl(let v): try c.encode(v)
        case .ganz(let v): try c.encode(v)
        case .text(let v): try c.encode(v)
        case .leer: try c.encodeNil()
        }
    }
}

extension WiedergabeMesswerte {
    /// Felder fuer JSON mit den Schluesseln der Log-Zeile (`zeile`); fehlende Werte als null
    public var felder: [String: MessFeld] {
        func w(_ v: Double?, _ n: Double = 10) -> MessFeld { v.map { $0.isFinite ? .zahl(($0 * n).rounded() / n) : .leer } ?? .leer }
        func i(_ v: Int?) -> MessFeld { v.map { .ganz($0) } ?? .leer }
        return [
            "pos": w(position), "zustand": .text(zustand), "netz_an_mbit": w(angefordertMbit), "netz_er_mbit": w(erhaltenMbit),
            "offen": .ganz(offen), "offen_mb": w(offenMB), "anfragen": .ganz(anfragen), "anfrage_ms": w(anfrageMs, 1),
            "anfrage_ms_max": w(anfrageMsMax, 1), "block_mb": w(blockMB), "voraus": .ganz(vorausBloecke),
            "netzpuffer_mb": w(netzpufferMB), "unterwegs_mb": w(netzUnterwegsMB), "demux_ms_je_mb": w(demuxMsJeMB, 100),
            "demux_mb_s": w(demuxMBs, 100), "netz_warte_ms": w(netzWarteMs, 1), "aufbereiten_ms": w(aufbereitenMs, 1),
            "voll_ms": w(vollMs, 1), "hunger": .ganz(bildHunger), "bild_q": .ganz(bildWarteschlange), "ton_q": .ganz(tonWarteschlange),
            "vorsprung_bild_s": w(vorsprungBild, 100), "vorsprung_ton_s": w(vorsprungTon, 100), "stocker": .ganz(stocker),
            "stocker_ms": w(stockerMs, 1), "stocker_letzter_ms": w(stockerLetzterMs, 1), "puffert": .ganz(puffert ? 1 : 0),
            "verworfen": i(verworfen), "verworfen_s": i(verworfenSekunde), "cpu_prozent": w(cpu, 1), "kerne": .ganz(kerne),
            "thermik": .text(thermik),
        ]
    }
}

/// Kennzahl einer Reihe von Sekundenwerten
public struct DiagnoseKennzahl: Codable, Sendable, Equatable {
    public var mittel: Double
    public var min: Double
    public var max: Double
    public var n: Int
}

/// Ton-Bild-Versatz an einem Ereignis des Laufs (Auftrag Engine 54, Punkt 5)
public struct DiagnoseVersatz: Codable, Sendable, Equatable {
    /// start, spulen, kapitel, clip_wechsel, rueckfall
    public var ereignis: String
    public var position: Double
    /// Tonweg dabei (begleitton_eigene, begleitton_hls, dts_kern_geschaetzt, selbe_datei, hls, ohne)
    public var tonweg: String
    /// Gemessener Versatz (ms, positiv = Ton spaeter als das Bild): Begleitton gegen die Originalspur des Abbilds
    public var versatzMs: Double?
    public var guete: Double?
    public var methode: String
    /// Erstes Tonpaket gegen erstes sichtbares Bild nach dem Aufsetzen (ms; Zeitstempel an die Renderer, mit Tonversatz)
    public var tonStartMs: Double?
    /// Im Ziel (|Versatz| <= 20 ms bei Guete >= 0,3); nil: nicht anwendbar (Ton aus derselben Datei)
    public var imZiel: Bool?
    public var fehler: String?

    public init(ereignis: String, messung m: TonBildVersatzMessung, tonweg: String, tonStartMs: Double? = nil) {
        self.ereignis = ereignis
        position = (m.position * 10).rounded() / 10
        self.tonweg = tonweg
        versatzMs = m.versatzMs
        guete = m.guete
        methode = m.methode
        self.tonStartMs = tonStartMs
        imZiel = m.imZiel
        fehler = m.fehler
    }
}

/// Inhalt von `letzter-lauf.json` (und letzte Zeile des Protokolls)
public struct DiagnoseZusammenfassung: Codable, Sendable, Equatable {
    /// laeuft (Zwischenstand, alle 5 s neu), ok, fehler, kein_start, haengt (Hauptthread steht, Waechter schrieb),
    /// abgebrochen (vom System angehalten, App im Hintergrund)
    public var ergebnis: String
    /// Wo der Lauf gerade ist (start, server, aktiv_warten, abspielen, laeuft, beenden, startseite, fertig)
    public var phase: String?
    /// Zeitpunkt dieses Stands (Uhr des Geraets) und App-Zustand dabei
    public var aktualisiert: String?
    public var appZustand: String?
    /// Nur bei haengt: so lange kein Lebenszeichen vom Hauptthread (s)
    public var hauptthreadStillS: Double?
    public var art: String
    public var titelId: String?
    public var dateiId: String?
    public var seite: String?
    public var beginn: String
    public var ende: String?
    public var dauerS: Double
    /// Gewaehlter Weg zuletzt (eigene, hls) und warum (Aushandeln); Rueckfall von HLS auf die eigene Engine
    public var weg: String?
    public var wegGrund: String?
    public var aushandeln: String?
    public var rueckfall: String?
    public var sekunden: Int
    public var stockerAnzahl: Int
    public var stockerSummeMs: Double
    public var stockerLaengsterMs: Double?
    /// Davon im Anlauf (erste 5 s nach Beginn der Wiedergabe: Puffer fuellt sich nach dem Sprung an die Startstelle)
    public var stockerAnlaufAnzahl: Int
    public var stockerAnlaufMs: Double
    public var vorsprungBildS: DiagnoseKennzahl?
    public var vorsprungTonS: DiagnoseKennzahl?
    public var demuxMsJeMB: DiagnoseKennzahl?
    public var demuxMBs: DiagnoseKennzahl?
    public var netzMbit: DiagnoseKennzahl?
    public var verworfen: Int?
    public var verworfenJeS: DiagnoseKennzahl?
    public var cpuProzent: DiagnoseKennzahl?
    public var hunger: Int
    public var thermik: String?
    public var positionStart: Double?
    public var positionEnde: Double?
    /// App-Zustand beim Start (aktiv, inaktiv, hintergrund) und ob das System schlief (Start gescheitert)
    public var appZustandBeimStart: String?
    public var systemSchlief: Bool?
    public var fehler: [String]
    public var protokoll: String?
    public var bilder: Int?
    /// Tonweg zuletzt (Auftrag Engine 54): begleitton_eigene, begleitton_hls, dts_kern_geschaetzt, selbe_datei, hls, ohne
    public var tonweg: String?
    /// Ton-Bild-Versatz je Ereignis (Start, Spulen, Kapitel, Clip-Wechsel) und der groesste Betrag
    public var versatz: [DiagnoseVersatz]?
    public var versatzMaxMs: Double?
    /// Nach dem Lauf so lange wach im Vordergrund (Minuten, -diag.wach)
    public var wachMin: Double?

    enum CodingKeys: String, CodingKey {
        case ergebnis, phase, aktualisiert, appZustand, hauptthreadStillS, stockerAnlaufAnzahl, stockerAnlaufMs, art, titelId, dateiId, seite, beginn, ende, dauerS, weg, wegGrund, aushandeln, rueckfall, sekunden
        case stockerAnzahl, stockerSummeMs, stockerLaengsterMs, vorsprungBildS, vorsprungTonS
        case demuxMsJeMB = "demuxMsJeMb", demuxMBs = "demuxMbS", netzMbit, verworfen, verworfenJeS, cpuProzent
        case hunger, thermik, positionStart, positionEnde, appZustandBeimStart, systemSchlief, fehler, protokoll, bilder
        case tonweg, versatz, versatzMaxMs, wachMin
    }

    /// Lesbare Zeilen fuer das Host-Skript und das Log
    public var zeilen: [String] {
        func f(_ v: Double?, _ n: Int = 1) -> String { v.map { String(format: "%.\(n)f", $0) } ?? "-" }
        func k(_ x: DiagnoseKennzahl?, _ n: Int = 1) -> String {
            x.map { "mittel \(f($0.mittel, n)) min \(f($0.min, n)) max \(f($0.max, n))" } ?? "-"
        }
        var z = ["Ergebnis \(ergebnis) · \(art)\(titelId.map { " \($0)" } ?? "")\(dateiId.map { " Fassung \($0)" } ?? "")"
                 + "\(seite.map { " Seite \($0)" } ?? "") · \(f(dauerS, 0)) s"]
        if let weg { z.append("Weg \(weg)\(wegGrund.map { " (\($0))" } ?? "")\(rueckfall.map { " · Rueckfall: \($0)" } ?? "")") }
        if art == "abspielen" {
            z.append("Stocker \(stockerAnzahl) · Summe \(f(stockerSummeMs / 1000)) s · laengster \(f(stockerLaengsterMs.map { $0 / 1000 })) s"
                     + " · davon im Anlauf \(stockerAnlaufAnzahl) (\(f(stockerAnlaufMs / 1000)) s)")
            z.append("Vorsprung Bild s: \(k(vorsprungBildS, 2)) · Ton s: \(k(vorsprungTonS, 2))")
            z.append("Demux ms/MB: \(k(demuxMsJeMB, 2)) · MB/s: \(k(demuxMBs, 2))")
            z.append("Netz Mbit/s: \(k(netzMbit)) · leer (hunger) \(hunger)")
            z.append("Verworfen \(verworfen.map(String.init) ?? "-") · je s: \(k(verworfenJeS)) · CPU %: \(k(cpuProzent, 0)) · \(thermik ?? "-")")
            if let tonweg {
                let v = (versatz ?? []).map { v in
                    "\(v.ereignis)@\(f(v.position, 0)) " + (v.versatzMs.map { "\(f($0, 1)) ms" } ?? v.methode)
                        + (v.imZiel == false ? " (!)" : "")
                }
                z.append("Tonweg \(tonweg) · Versatz max \(f(versatzMaxMs, 1)) ms" + (v.isEmpty ? "" : " · " + v.joined(separator: ", ")))
            }
        }
        if let w = wachMin, w > 0 { z.append("Danach \(f(w, 0)) min wach im Vordergrund") }
        if ergebnis == "laeuft" || ergebnis == "haengt" || ergebnis == "abgebrochen" {
            z.append("Phase \(phase ?? "-") · Stand \(aktualisiert ?? "-") · App \(appZustand ?? "-")"
                     + (hauptthreadStillS.map { " · Hauptthread steht seit \(f($0, 0)) s" } ?? ""))
        }
        if systemSchlief == true { z.append("System schlief beim Start (App-Zustand \(appZustandBeimStart ?? "-"))") }
        for e in fehler { z.append("Fehler: \(e)") }
        return z
    }
}

/// Sammelt Messwerte und Ereignisse eines Laufs fuer die Zusammenfassung
public struct DiagnoseAuswertung: Sendable {
    public var art: String
    public var titelId: String?
    public var dateiId: String?
    public var seite: String?
    public var weg: String?
    public var wegGrund: String?
    public var aushandeln: String?
    public var rueckfall: String?
    public var appZustandBeimStart: String?
    public var systemSchlief: Bool?
    public var fehler: [String] = []
    public var protokoll: String?
    public var bilder: Int?
    public var phase: String?
    public var appZustand: String?
    public var tonweg: String?
    public var wachMin: Double?
    public private(set) var versatz: [DiagnoseVersatz] = []
    public private(set) var sekunden = 0
    private var stockerAnlauf = 0
    private var stockerAnlaufMs = 0.0

    private var vorsprungBild: [Double] = []
    private var vorsprungTon: [Double] = []
    private var demux: [Double] = []
    private var demuxRate: [Double] = []
    private var netz: [Double] = []
    private var verworfenSek: [Double] = []
    private var cpu: [Double] = []
    private var hunger = 0
    private var thermik: String?
    private var positionStart: Double?
    private var positionEnde: Double?
    /// Zaehler der Engine laufen je geoeffneter Datei; nach einem Neuoeffnen (Rueckfall, Ortswechsel) beginnen sie bei 0
    private var stocker = Fortschreiber()
    private var stockerMs = Fortschreiber()
    private var verworfen = Fortschreiber()
    private var stockerLaengster: Double?

    public init(art: String, titelId: String? = nil, dateiId: String? = nil, seite: String? = nil) {
        self.art = art; self.titelId = titelId; self.dateiId = dateiId; self.seite = seite
    }

    struct Fortschreiber: Sendable {
        var letzter: Double?
        var summe = 0.0
        /// Laufender Zaehler: Zuwachs zaehlt; faellt er (neue Datei), zaehlt der neue Wert ganz
        mutating func neu(_ w: Double) {
            if let l = letzter { summe += w >= l ? w - l : w } else { summe += w }
            letzter = w
        }
    }

    public mutating func messwerte(_ m: WiedergabeMesswerte) {
        sekunden += 1
        if positionStart == nil { positionStart = m.position }
        positionEnde = m.position
        // Nur waehrend der Wiedergabe: beim Laden und im Stocker sind Vorsprung und Netz keine Kennzahl des Laufs
        let spielt = m.zustand.hasSuffix("spielt") && !m.puffert
        if spielt {
            if let v = m.vorsprungBild, v.isFinite { vorsprungBild.append(v) }
            if let v = m.vorsprungTon, v.isFinite { vorsprungTon.append(v) }
            netz.append(m.erhaltenMbit)
            if let c = m.cpu { cpu.append(c) }
            if let v = m.verworfenSekunde { verworfenSek.append(Double(v)) }
        }
        // Demux-Rechenzeit nur aus Sekunden mit genug Daten (sonst schwankt ms/MB stark)
        if let d = m.demuxMsJeMB, m.demuxMBs >= 0.5 { demux.append(d); demuxRate.append(m.demuxMBs) }
        hunger += m.bildHunger
        thermik = m.thermik
        stocker.neu(Double(m.stocker))
        stockerMs.neu(m.stockerMs)
        if let v = m.verworfen { verworfen.neu(Double(v)) }
        if let l = m.stockerLetzterMs { stockerLaengster = Swift.max(stockerLaengster ?? 0, l) }
    }

    /// Stocker mit Dauer aus den Ereignissen (genauer als der Sekundentakt)
    public mutating func stockerEnde(ms: Double, imAnlauf: Bool = false) {
        stockerLaengster = Swift.max(stockerLaengster ?? 0, ms)
        if imAnlauf { stockerAnlauf += 1; stockerAnlaufMs += ms }
    }

    /// Versatz eines Ereignisses; ausserhalb des Ziels (> 20 ms oder nicht messbar beim Begleitton) ein Fehler des Laufs
    public mutating func versatz(_ v: DiagnoseVersatz) {
        versatz.append(v)
        if v.imZiel == false {
            let was = v.versatzMs.map { String(format: "%.1f ms", $0) + (v.guete.map { String(format: ", Guete %.2f", $0) } ?? "") }
                ?? (v.fehler ?? v.methode)
            fehler.append("Ton-Bild-Versatz bei \(v.ereignis) (\(String(format: "%.1f", v.position)) s): \(was) (Ziel <= \(Int(TonBildVersatzMessung.grenzeMs)) ms)")
        }
    }

    /// Anlauf: bis 5 s nach dem ersten Spielen zaehlt ein Stocker als Fuellen des Puffers, nicht als Aussetzer im Film
    public static let anlaufS = 5.0

    public static func kennzahl(_ w: [Double]) -> DiagnoseKennzahl? {
        guard let mi = w.min(), let ma = w.max() else { return nil }
        func r(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
        return DiagnoseKennzahl(mittel: r(w.reduce(0, +) / Double(w.count)), min: r(mi), max: r(ma), n: w.count)
    }

    public func ergebnis(_ e: String, beginn: Date, ende: Date?, jetzt: Date = Date()) -> DiagnoseZusammenfassung {
        let uhr = ISO8601DateFormatter()
        return DiagnoseZusammenfassung(
            ergebnis: e, phase: phase, aktualisiert: uhr.string(from: jetzt), appZustand: appZustand, hauptthreadStillS: nil, art: art, titelId: titelId, dateiId: dateiId, seite: seite, beginn: uhr.string(from: beginn),
            ende: ende.map(uhr.string(from:)), dauerS: ((ende ?? jetzt).timeIntervalSince(beginn) * 10).rounded() / 10,
            weg: weg, wegGrund: wegGrund, aushandeln: aushandeln, rueckfall: rueckfall, sekunden: sekunden,
            stockerAnzahl: Int(stocker.summe), stockerSummeMs: stockerMs.summe.rounded(), stockerLaengsterMs: stockerLaengster?.rounded(), stockerAnlaufAnzahl: stockerAnlauf, stockerAnlaufMs: stockerAnlaufMs.rounded(),
            vorsprungBildS: Self.kennzahl(vorsprungBild), vorsprungTonS: Self.kennzahl(vorsprungTon),
            demuxMsJeMB: Self.kennzahl(demux), demuxMBs: Self.kennzahl(demuxRate), netzMbit: Self.kennzahl(netz),
            verworfen: verworfen.letzter == nil ? nil : Int(verworfen.summe), verworfenJeS: Self.kennzahl(verworfenSek),
            cpuProzent: Self.kennzahl(cpu), hunger: hunger, thermik: thermik, positionStart: positionStart,
            positionEnde: positionEnde, appZustandBeimStart: appZustandBeimStart, systemSchlief: systemSchlief, fehler: fehler,
            protokoll: protokoll, bilder: bilder, tonweg: tonweg, versatz: versatz.isEmpty ? nil : versatz,
            versatzMaxMs: versatz.compactMap { $0.versatzMs.map(abs) }.max(), wachMin: wachMin)
    }

    /// `letzter-lauf.json` schreiben (atomar, lesbar eingerueckt)
    public static func schreibe(_ z: DiagnoseZusammenfassung, nach url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = MesslaufProtokoll.encoder
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(z).write(to: url, options: .atomic)
    }
}

/// Startargumente eines Messlaufs (docs/geraetetest.md, Abschnitt „Messlauf ohne Menschen“). nil ohne `-diag.`-Argument.
public struct DiagnoseAuftrag: Sendable, Equatable {
    /// `-diag.abspielen <titel_id>`, `-diag.fassung <datei_id>`, `-diag.ab <s>`, `-diag.dauer <s>`
    public var titel: String?
    public var fassung: String?
    public var ab: Double?
    public var dauer: Double?
    /// `-diag.seite start|filme|serien|bibliothek|suche|einstellungen|titel:<id>`
    public var seite: String?
    /// `-diag.protokoll 1`: JSON Lines und Zusammenfassung (ohne: nur `letzter-lauf.json`)
    public var protokoll: Bool
    /// `-diag.bilder <s>`: alle s Sekunden ein Bild der App-Oberflaeche
    public var bilderAlle: Double?
    /// `-diag.fortschritt 1`: Wiedergabestand doch an den Server melden (Standard: nicht)
    public var fortschritt: Bool
    /// `-diag.warten <s>`: so lange auf einen aktiven App-Zustand warten (Standard 20; danach haelt das System eine App im Hintergrund bald an)
    public var warten: Double
    /// `-diag.spulen <s>`: nach `schritt` Sekunden Wiedergabe einmal an diese Stelle springen (Auftrag Engine 54)
    public var spulen: Double?
    /// `-diag.kapitel <n>`: danach (wieder nach `schritt` Sekunden) an den Anfang von Kapitel n (ab 1)
    public var kapitel: Int?
    /// `-diag.schritt <s>`: Abstand der Schritte Spulen und Kapitel (Standard 20)
    public var schritt: Double = 20
    /// `-diag.wach <min>`: nach dem Lauf so lange im Vordergrund bleiben und Bildschirmschoner/Ruhezustand verhindern
    /// (Standard 15; 0 = aus). Gegen das Einschlafen zwischen zwei Laeufen (Buero-Apple-TV 12.12.2026, zweiter Lauf kein_start)
    public var wach: Double = 15
    /// `-diag.versatz 0`: Ton-Bild-Versatz nicht messen (Standard: messen, wenn Begleitton spielt)
    public var versatzMessen = true

    public static let seiten = ["start", "filme", "serien", "bibliothek", "suche", "einstellungen"]
    /// Seitenlauf ohne -diag.dauer: so lange Bilder und Ansicht, dann Zusammenfassung
    public static let seitenDauer = 10.0

    public var art: String { titel != nil ? "abspielen" : seite != nil ? "seite" : "protokoll" }

    public static func aus(_ argumente: [String]) -> DiagnoseAuftrag? {
        guard argumente.contains(where: { $0.hasPrefix("-diag.") }) else { return nil }
        func wert(_ n: String) -> String? {
            guard let i = argumente.lastIndex(of: n), i + 1 < argumente.count else { return nil }
            return argumente[i + 1]
        }
        func zahl(_ n: String) -> Double? { wert(n).flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) }.flatMap { $0 >= 0 && $0.isFinite ? $0 : nil } }
        func an(_ n: String) -> Bool { wert(n).map { ["1", "yes", "YES", "ja", "an", "true"].contains($0) } ?? false }
        return DiagnoseAuftrag(titel: wert("-diag.abspielen"), fassung: wert("-diag.fassung"), ab: zahl("-diag.ab"),
                               dauer: zahl("-diag.dauer").flatMap { $0 > 0 ? $0 : nil }, seite: wert("-diag.seite"),
                               protokoll: an("-diag.protokoll"),
                               bilderAlle: zahl("-diag.bilder").flatMap { $0 >= 0.5 ? $0 : nil }, fortschritt: an("-diag.fortschritt"),
                               warten: zahl("-diag.warten") ?? 20, spulen: zahl("-diag.spulen"),
                               kapitel: zahl("-diag.kapitel").map { Int($0) }.flatMap { $0 >= 1 ? $0 : nil },
                               schritt: zahl("-diag.schritt").flatMap { $0 >= 3 ? $0 : nil } ?? 20,
                               wach: zahl("-diag.wach") ?? 15, versatzMessen: wert("-diag.versatz") != "0")
    }

    /// Fehler im Auftrag (unbekannte Seite, Fassung ohne Titel), leer = gut
    public var maengel: [String] {
        var m: [String] = []
        if let s = seite, !Self.seiten.contains(s), !s.hasPrefix("titel:") {
            m.append("unbekannte Seite \(s) (\(Self.seiten.joined(separator: ", ")), titel:<id>)")
        }
        if fassung != nil, titel == nil { m.append("-diag.fassung ohne -diag.abspielen") }
        if spulen != nil || kapitel != nil, titel == nil { m.append("-diag.spulen/-diag.kapitel ohne -diag.abspielen") }
        return m
    }
}
