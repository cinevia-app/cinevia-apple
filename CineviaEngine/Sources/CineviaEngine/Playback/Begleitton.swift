import Foundation

/// Begleitton (Auftrag Engine 54, Server 70): Tonspuren einer Fassung, die in einer eigenen Tondatei liegen
/// (`<Abbild>.p800.eac3.mka`, E-AC-3 640 kbit/s, vom Server aus DTS/DTS-HD erzeugt). Das Bild (und die Untertitel)
/// kommen weiter aus dem Abbild, der Ton aus der Tondatei, beide auf derselben Zeitachse (Sekunden ab Beginn der
/// Playlist, je PlayItem IN bis OUT).
///
/// Eine Angabe je Spur, wie sie das Aushandeln liefert (`angebote[].audio[]` mit `datei_id` der Tondatei und `url`).
public struct BegleittonSpur: Sendable, Equatable, Hashable {
    /// Range-Adresse der Tondatei (`/dateien/{id}/stream`, mit `zugang` oder Token im Kopf)
    public var url: URL
    /// Spurnummer in der Tondatei (Matroska `TrackNumber`)
    public var spur: UInt64
    /// Datei-ID der Tondatei (Diagnose)
    public var dateiID: String?
    /// ISO 639-2 wie die Spuren des Servers ("ger", "eng"); nil: aus der Tondatei
    public var sprache: String?
    /// Quellspur im Original (Spurnummer, bei Blu-ray die PID), aus der sie abgeleitet ist: Bezug fuer die
    /// Versatzmessung und Rueckfall, wenn die Tondatei ausfaellt
    public var abgeleitetVon: UInt64?

    public init(url: URL, spur: UInt64, dateiID: String? = nil, sprache: String? = nil, abgeleitetVon: UInt64? = nil) {
        self.url = url
        self.spur = spur
        self.dateiID = dateiID
        self.sprache = sprache
        self.abgeleitetVon = abgeleitetVon
    }
}

/// Wie der Ton gerade laeuft (Messlauf, Diagnose; Auftrag Engine 54 Punkt 5)
public enum Tonweg: String, Sendable, Codable {
    /// Begleitton aus der Tondatei in der eigenen Engine
    case begleittonEigene = "begleitton_eigene"
    /// Begleitton als HLS-Rendition (AVPlayer)
    case begleittonHLS = "begleitton_hls"
    /// DTS mit dem eigenen Kern-Decoder (Praediktor geschaetzt, Ton eingeschraenkt)
    case dtsKernGeschaetzt = "dts_kern_geschaetzt"
    /// Ton aus derselben Datei wie das Bild (AC-3, E-AC-3, AAC, LPCM, TrueHD-Kern ...)
    case selbeDatei = "selbe_datei"
    /// HLS-Rendition aus der Fassung selbst
    case hls = "hls"
    case ohne = "ohne"
}

/// Nummernraum der Begleitton-Spuren in der Engine: weit weg von PIDs (bis 0x1FFF), Matroska-Nummern und den
/// Untertiteldateien des Servers (ab 10001)
public enum BegleittonNummer {
    public static let basis: UInt64 = 1 << 32
    /// Engine-Nummer aus Quelle (Index der Tondatei) und Spur in der Tondatei
    public static func nummer(quelle: Int, spur: UInt64) -> UInt64 { basis + (UInt64(quelle) << 16) + (spur & 0xFFFF) }
    public static func istBegleitton(_ n: UInt64?) -> Bool { (n ?? 0) >= basis }
    static func zerlege(_ n: UInt64) -> (quelle: Int, spur: UInt64)? {
        guard n >= basis else { return nil }
        let r = n - basis
        return (Int(r >> 16), r & 0xFFFF)
    }
}

/// Was mit dem Begleitton nicht geht, fuer die Oberflaeche (lokalisiert dort; Einzelheiten in `begleittonProblem`)
public enum BegleittonStoerung: String, Sendable, Equatable {
    /// Tondatei liess sich beim Oeffnen nicht lesen: die Quellspuren spielen (DTS eingeschraenkt)
    case tondateiFehlt = "tondatei_fehlt"
    /// Tondatei fiel waehrend der Wiedergabe aus, weiter mit der Quellspur (eingeschraenkt)
    case ausgefallenOriginal = "ausgefallen_original"
    /// Tondatei fiel aus, keine Quellspur spielbar: weiter ohne Ton
    case ausgefallenOhneTon = "ausgefallen_ohne_ton"
}

/// Fehler der Tonquelle (sichtbar in der App, `PlaybackEngine.begleittonProblem`)
public struct BegleittonAusfall: Error, Sendable, Equatable, CustomStringConvertible {
    public var grund: String
    public var description: String { grund }
}

/// Liest eine Tondatei in einer eigenen Task voraus (eigener Leser, eigener Puffer, eigene HTTP-Verbindung), damit ein
/// Warten auf die Tonquelle das Lesen des Bildes nicht aufhaelt und umgekehrt. Haelt hoechstens `vorratNs` Ton vor
/// dem zuletzt abgeholten Paket. Liefert nur die gewaehlte Spur, schon mit Engine-Nummer und ohne Encoder-Verzoegerung.
final class TonVorleser: @unchecked Sendable {
    private let lock = NSLock()
    private var puffer: [MediaPacket] = []
    private var ende = false
    private var fehler: BegleittonAusfall?
    private var warter: CheckedContinuation<Void, Never>?
    private var task: Task<Void, Never>?
    /// Ton, der hoechstens vorausgelesen wird (Zeit); 640 kbit/s je Sprache sind wenig Speicher
    let vorratNs: Nanoseconds
    private(set) var gelesen = 0

    init(vorratNs: Nanoseconds = 20_000_000_000) { self.vorratNs = vorratNs }

    /// Ab `start` (schon gesucht) lesen
    func starte(_ demuxer: any MediaDemuxer, spur: UInt64, nummer: UInt64, codecDelay: Nanoseconds) {
        stoppe()
        lock.withLock { puffer = []; ende = false; fehler = nil }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                while !Task.isCancelled {
                    // Vorrat voll: warten, bis abgeholt wurde
                    while let s = self, s.voll, !Task.isCancelled { try await Task.sleep(for: .milliseconds(20)) }
                    guard let p = try await demuxer.nextPacket() else { break }
                    guard p.track == spur, let self else { continue }
                    var q = p
                    q.track = nummer
                    // Matroska CodecDelay: abziehen, dann liegt das erste hoerbare Sample auf seiner Zeit (Server 70,
                    // Vorgabe 3; ffmpeg schreibt bei E-AC-3 256 Abtastwerte = 5,333 ms)
                    q.timestamp -= codecDelay
                    self.lock.withLock {
                        self.puffer.append(q)
                        self.gelesen += 1
                    }
                    self.wecke()
                }
            } catch is CancellationError {
            } catch {
                self?.lock.withLock { self?.fehler = BegleittonAusfall(grund: "Tonquelle: \(error)") }
            }
            self?.lock.withLock { self?.ende = true }
            self?.wecke()
        }
    }

    func stoppe() {
        task?.cancel()
        task = nil
        wecke()
    }

    private var voll: Bool {
        lock.withLock {
            guard let a = puffer.first, let b = puffer.last else { return false }
            return b.timestamp - a.timestamp >= vorratNs
        }
    }

    private func wecke() {
        let w = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            let w = warter
            warter = nil
            return w
        }
        w?.resume()
    }

    enum Stand {
        case paket(MediaPacket)
        case ende
        case fehler(BegleittonAusfall)
    }

    /// Erstes Paket ansehen; wartet, bis eines da ist (oder Ende/Fehler), hoechstens `frist`
    func ansehen(frist: Double) async -> Stand? {
        let grenze = DispatchTime.now().uptimeNanoseconds + UInt64(frist * 1e9)
        while true {
            if let s = lock.withLock({ () -> Stand? in
                if let p = puffer.first { return .paket(p) }
                if let f = fehler { return .fehler(f) }
                if ende { return .ende }
                return nil
            }) { return s }
            if Task.isCancelled || DispatchTime.now().uptimeNanoseconds >= grenze { return nil }
            // Warten mit Zeitgrenze: ein Wecker nach 50 ms, falls kein Paket kommt
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let sofort = lock.withLock { () -> Bool in
                    if !puffer.isEmpty || fehler != nil || ende { return true }
                    warter = c
                    return false
                }
                if sofort { c.resume(); return }
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.wecke() }
            }
        }
    }

    func nimm() -> MediaPacket? {
        lock.withLock { puffer.isEmpty ? nil : puffer.removeFirst() }
    }

    var vorratSekunden: Double {
        lock.withLock {
            guard let a = puffer.first, let b = puffer.last else { return 0 }
            return (b.timestamp - a.timestamp).seconds
        }
    }
}

/// Fuegt Bild (und Untertitel) aus dem Abbild und Ton aus einer oder mehreren Tondateien zu einem Strom zusammen. Fuer
/// den Feeder sieht das aus wie eine Datei mit weiteren Tonspuren; gelesen wird die Tondatei nur, wenn eine ihrer
/// Spuren gewaehlt ist (`waehleTon`). Pakete kommen nach Zeit verschraenkt, damit weder Bild noch Ton leer laufen.
///
/// Faellt die Tonquelle aus (Fehler nach den Wiederholungen des Lesers, oder `fristS` ohne ein Paket), meldet der
/// Demuxer das in `ausfall` und liefert weiter Bild: Die Engine schaltet dann sichtbar auf die Quellspur zurueck
/// (`abgeleitetVon`) oder spielt ohne Ton weiter, statt stumm stehen zu bleiben.
public actor BegleittonDemuxer: MediaDemuxer {
    struct Quelle {
        var url: URL
        var demuxer: any MediaDemuxer
        /// Engine-Nummer -> (Spur in der Tondatei, CodecDelay)
        var spuren: [UInt64: (spur: UInt64, codecDelay: Nanoseconds)]
    }

    nonisolated public let haupt: any MediaDemuxer
    private var quellen: [Quelle]
    public private(set) var tracks: [MediaTrack]
    public private(set) var info: MediaInfo
    public private(set) var chapters: [Chapter]
    /// Gewaehlte Begleitton-Spur (Engine-Nummer) oder nil (dann wird keine Tondatei gelesen)
    public private(set) var gewaehlt: UInt64?
    /// Ausfall der Tonquelle seit dem letzten `waehleTon`/`seek`
    public private(set) var ausfall: BegleittonAusfall?
    /// Wie lange ein fehlendes Tonpaket das Bild hoechstens aufhaelt, bevor die Quelle als ausgefallen gilt
    public var fristS: Double = 15
    private let vorleser = TonVorleser()
    private var hauptNaechstes: MediaPacket?
    private var hauptEnde = false
    private var position: Nanoseconds = 0
    /// Bei Ausfall gerufen (einmal je Ausfall), etwa um in der Engine auf die Quellspur umzuschalten
    private var beiAusfall: (@Sendable (BegleittonAusfall, UInt64) -> Void)?

    public var ioStatistics: (reads: Int, bytes: Int64) { (0, 0) }

    /// Oeffnet die Tondateien (eine je Adresse) und haengt ihre Spuren an die des Abbilds an. Spuren, die in der
    /// Tondatei fehlen, fallen weg; laesst sich eine Tondatei nicht oeffnen, wirft `open` (die Engine spielt dann ohne).
    /// Wie lange das Oeffnen einer Tondatei (Kopf, Spuren) dauern darf
    public static var oeffnenFrist: Double { 8 }

    struct FristAbgelaufen: Error, CustomStringConvertible {
        let sekunden: Double
        var description: String { "keine Antwort in \(Int(sekunden)) s" }
    }

    /// Fuehrt `arbeit` aus, wirft nach `sekunden` `FristAbgelaufen` und bricht die Arbeit ab, ohne auf sie zu warten
    /// (eine Task-Gruppe wartete auf das Ende aller Kinder, auch wenn die Netzschicht den Abbruch erst spaet bemerkt)
    static func mitFrist<T: Sendable>(_ sekunden: Double, _ arbeit: @escaping @Sendable () async throws -> T) async throws -> T {
        let einmal = Einmal<T>()
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<T, Error>) in
            einmal.setze(k)
            let t = Task {
                do { einmal.fertig(.success(try await arbeit())) } catch { einmal.fertig(.failure(error)) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(sekunden * 1e9))
                if einmal.fertig(.failure(FristAbgelaufen(sekunden: sekunden))) { t.cancel() }
            }
        }
    }

    final class Einmal<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var k: CheckedContinuation<T, Error>?
        private var erledigt = false
        func setze(_ k: CheckedContinuation<T, Error>) { lock.withLock { self.k = k } }
        @discardableResult func fertig(_ r: Result<T, Error>) -> Bool {
            let k: CheckedContinuation<T, Error>? = lock.withLock {
                guard !erledigt else { return nil }
                erledigt = true
                defer { self.k = nil }
                return self.k
            }
            k?.resume(with: r)
            return k != nil
        }
    }

    public static func open(haupt: any MediaDemuxer, spuren: [BegleittonSpur], headers: [String: String] = [:],
                            session: URLSession? = nil,
                            quelle oeffnen: (@Sendable (URL) throws -> any ByteSource)? = nil) async throws -> BegleittonDemuxer {
        var quellen: [Quelle] = []
        var neu: [MediaTrack] = []
        let original = await haupt.tracks
        var adressen: [URL] = []
        for s in spuren where !adressen.contains(s.url) { adressen.append(s.url) }
        for (qi, url) in adressen.enumerated() {
            let quelle = try oeffnen?(url) ?? ByteSources.make(for: url, headers: headers, session: session)
            // Mit Frist: die Netzschicht wiederholt 502/503 mit wachsendem Abstand (bis gut 40 s); so lange soll der
            // Start nicht stehen. Danach spielt die Engine die Originalspur und meldet "nicht erreichbar".
            let d = try await Self.mitFrist(oeffnenFrist) { try await Demuxers.open(quelle) }
            let mtracks = await d.tracks
            var zuordnung: [UInt64: (UInt64, Nanoseconds)] = [:]
            for s in spuren where s.url == url {
                guard var t = Self.spur(s.spur, in: mtracks) else { continue }
                let mkaNummer = t.number
                let n = BegleittonNummer.nummer(quelle: qi, spur: s.spur)
                zuordnung[n] = (mkaNummer, t.codecDelay)
                t.number = n
                t.isDefault = false
                t.begleitton = true
                // Quellspur: vom Server (`abgeleitet_von`), sonst die DTS-Spur derselben Sprache im Abbild (dann TrueHD,
                // dann irgendeine Tonspur der Sprache)
                let gleich = original.filter {
                    $0.kind == .audio && AudioTrackChoice.languageCode(of: $0) == AudioTrackChoice.languageCode(s.sprache ?? t.language)
                }
                t.abgeleitetVon = s.abgeleitetVon ?? (gleich.first { $0.codecID == "A_DTS" } ?? gleich.first { $0.codecID == "A_TRUEHD" }
                    ?? gleich.first)?.number
                if let l = s.sprache, !l.isEmpty, t.languageBCP47 == nil || t.language == "und" { t.language = l }
                // Name wie die Quellspur, damit die Spurliste "Deutsch" zeigt und nicht den Namen aus dem Umwandler
                if t.name == nil, let q = t.abgeleitetVon, let o = original.first(where: { $0.number == q }) { t.name = o.name }
                t.codecDelay = 0
                neu.append(t)
            }
            quellen.append(Quelle(url: url, demuxer: d, spuren: zuordnung))
        }
        return BegleittonDemuxer(haupt: haupt, quellen: quellen, tracks: original + neu, info: await haupt.info,
                                 chapters: await haupt.chapters)
    }

    /// Spur der Tondatei zur Nummer des Servers: ab 20001 die k-te Tonspur (`20000 + k`, wie `a20001` im HLS; Server 70),
    /// sonst die Matroska-Spurnummer selbst
    static func spur(_ nummer: UInt64, in tracks: [MediaTrack]) -> MediaTrack? {
        let ton = tracks.filter { $0.kind == .audio }
        if nummer > 20000, nummer - 20000 <= UInt64(ton.count) { return ton[Int(nummer - 20001)] }
        return ton.first { $0.number == nummer }
    }

    init(haupt: any MediaDemuxer, quellen: [Quelle], tracks: [MediaTrack], info: MediaInfo, chapters: [Chapter]) {
        self.haupt = haupt
        self.quellen = quellen
        self.tracks = tracks
        self.info = info
        self.chapters = chapters
    }

    public func beiAusfallMelden(_ f: @escaping @Sendable (BegleittonAusfall, UInt64) -> Void) { beiAusfall = f }

    /// Welche Tonspur der Feeder spielt; nur eine Begleitton-Spur laesst die Tondatei lesen. Gilt ab dem naechsten
    /// `seek` (die Engine sucht nach jeder Wahl neu).
    public func waehleTon(_ nummer: UInt64?) {
        gewaehlt = BegleittonNummer.istBegleitton(nummer) ? nummer : nil
        if gewaehlt == nil { vorleser.stoppe() }
    }

    public var vorratTonSekunden: Double { vorleser.vorratSekunden }

    public func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds {
        hauptNaechstes = nil
        hauptEnde = false
        ausfall = nil
        let gelandet = try await haupt.seek(to: time, track: BegleittonNummer.istBegleitton(track) ? nil : track)
        position = gelandet
        try await tonStarten(ab: gelandet)
        return gelandet
    }

    private func tonStarten(ab t: Nanoseconds) async throws {
        vorleser.stoppe()
        guard let n = gewaehlt, let (qi, _) = BegleittonNummer.zerlege(n), quellen.indices.contains(qi),
              let s = quellen[qi].spuren[n] else { return }
        do {
            // Etwas frueher ansetzen: die Encoder-Verzoegerung verschiebt die Zeit, und der Feeder verwirft Ton vor dem Ziel
            _ = try await quellen[qi].demuxer.seek(to: max(0, t + s.codecDelay - 100_000_000), track: s.spur)
            vorleser.starte(quellen[qi].demuxer, spur: s.spur, nummer: n, codecDelay: s.codecDelay)
        } catch {
            melde(BegleittonAusfall(grund: "Tonquelle: Suchen gescheitert (\(error))"))
        }
    }

    private func melde(_ a: BegleittonAusfall) {
        guard ausfall == nil else { return }
        ausfall = a
        vorleser.stoppe()
        if let n = gewaehlt { beiAusfall?(a, n) }
    }

    public func nextPacket() async throws -> MediaPacket? {
        if hauptNaechstes == nil, !hauptEnde {
            hauptNaechstes = try await haupt.nextPacket()
            if hauptNaechstes == nil { hauptEnde = true }
        }
        if gewaehlt != nil, ausfall == nil {
            switch await vorleser.ansehen(frist: fristS) {
            case .paket(let a)?:
                // Ton zuerst, solange er nicht hinter dem naechsten Bildpaket liegt (Zeit der Darstellung; die
                // Decodierzeit eines Bildes liegt hoechstens wenige Bilder davor, das gleicht der Vorrat aus)
                if let h = hauptNaechstes {
                    if a.timestamp <= (h.decodeTimestamp ?? h.timestamp) { return vorleser.nimm() }
                } else {
                    return vorleser.nimm()
                }
            case .fehler(let f)?:
                melde(f)
            case .ende?:
                break
            case nil:
                if !Task.isCancelled {
                    melde(BegleittonAusfall(grund: "Tonquelle antwortet nicht (\(Int(fristS)) s ohne Daten)"))
                }
            }
        }
        let p = hauptNaechstes
        hauptNaechstes = nil
        if let p { position = p.timestamp }
        return p
    }
}
