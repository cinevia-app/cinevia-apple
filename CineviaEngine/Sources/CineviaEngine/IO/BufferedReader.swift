import Foundation
import os

/// Einstellungen der E/A, fuer Messungen umschaltbar (engine-probe: ENGINE_VORAUSLESEN=0).
public enum IOSettings {
    /// Wie viele Bloecke hinter dem zuletzt gelesenen per HTTP schon angefordert werden. Gilt auch fuer schon offene
    /// Leser ab dem naechsten Block (die Engine hebt es an, wenn der Server unter Last steht, `PlaybackEngine.serverLast`).
    nonisolated(unsafe) public static var httpReadAheadBlocks = 2
}

/// Prozessweite Zaehler der Blockleser (Diagnose, Messung des Vorauslesens).
public final class IOMeter: @unchecked Sendable {
    public static let shared = IOMeter()
    private let lock = NSLock()
    private var _wait: UInt64 = 0, _waits = 0, _started = 0, _used = 0, _cancelled = 0
    /// Wartezeiten der letzten Minute (Zeitpunkt, Dauer in ns), fuer `waitsLastMinute`/`waitMsLastMinute`
    private var recent: [(at: UInt64, ns: UInt64)] = []

    public struct Snapshot: Sendable, Codable {
        /// Zeit, die Leser auf Daten der Quelle gewartet haben (ms), und wie oft
        public var waitMs: Double
        public var waits: Int
        public var prefetchStarted: Int
        public var prefetchUsed: Int
        public var prefetchCancelled: Int
        /// Dasselbe fuer die letzten 60 s (Netz-Wartezeiten je Minute, Lauf AG); nur Wartezeiten ueber 1 ms zaehlen
        public var waitsLastMinute = 0
        public var waitMsLastMinute = 0.0
        /// Laengste Wartezeit der letzten Minute (ms)
        public var longestWaitMsLastMinute = 0.0
    }

    public var snapshot: Snapshot {
        lock.withLock {
            prune(DispatchTime.now().uptimeNanoseconds)
            return Snapshot(waitMs: Double(_wait) / 1e6, waits: _waits, prefetchStarted: _started, prefetchUsed: _used,
                            prefetchCancelled: _cancelled, waitsLastMinute: recent.count,
                            waitMsLastMinute: Double(recent.reduce(0) { $0 + $1.ns }) / 1e6,
                            longestWaitMsLastMinute: Double(recent.map(\.ns).max() ?? 0) / 1e6)
        }
    }

    /// Wartezeiten der letzten Minute ab `abMs` (Zeitpunkt in Sekunden seit Systemstart wie `CACurrentMediaTime`, Dauer
    /// in ms), fuer das Ruckel-Protokoll der App: faellt ein Aussetzer auf ein Warten aufs Netz?
    public func recentWaits(abMs: Double = 20) -> [(at: Double, ms: Double)] {
        lock.withLock {
            prune(DispatchTime.now().uptimeNanoseconds)
            return recent.filter { Double($0.ns) / 1e6 >= abMs }.map { (Double($0.at) / 1e9, Double($0.ns) / 1e6) }
        }
    }

    public func reset() { lock.withLock { _wait = 0; _waits = 0; _started = 0; _used = 0; _cancelled = 0; recent = [] } }
    func waited(_ ns: UInt64) {
        lock.withLock {
            _wait += ns; _waits += 1
            // Treffer im Zwischenspeicher kosten Mikrosekunden und sind kein Warten aufs Netz
            guard ns >= 1_000_000 else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            recent.append((now, ns))
            if recent.count > 256 { prune(now) }
        }
    }
    /// Unter lock
    private func prune(_ now: UInt64) {
        let grenze = now > 60_000_000_000 ? now - 60_000_000_000 : 0
        if let i = recent.firstIndex(where: { $0.at >= grenze }) { recent.removeFirst(i) } else { recent.removeAll() }
    }
    func started() { lock.withLock { _started += 1 } }
    func used() { lock.withLock { _used += 1 } }
    func cancelled(_ n: Int) { lock.withLock { _cancelled += n } }
}

/// Blockweiser Zwischenspeicher vor einer `ByteSource`.
/// Der Demuxer liest viele kleine Kopfbereiche; ueber HTTP waere jeder davon eine eigene Anfrage.
/// Hier wird in festen Bloecken (Standard 1 MiB lokal, 4 MiB HTTP) gelesen und eine kleine
/// LRU-Liste gehalten. Nicht threadsicher: gehoert genau einem Demuxer (Actor).
///
/// Vorauslesen (HTTP): bei fortlaufendem Lesen werden die naechsten `readAhead` Bloecke im Hintergrund
/// angefordert, und zwar nacheinander (jede Anfrage startet erst, wenn die vorige fertig ist): parallel
/// teilten sie sich die Leitung, und der als naechstes gebrauchte Block kaeme spaeter als ohne Vorauslesen.
/// Wer einen Block braucht, der schon unterwegs ist, wartet auf diese Anfrage statt eine zweite zu stellen.
/// Nach einem Sprung werden Anfragen weit ausserhalb des neuen Fensters abgebrochen.
/// So laufen Uebertragung und Demuxen nebeneinander, und die Leitung steht nicht still, waehrend die
/// Warteschlangen vor den Renderern voll sind.
final class BufferedReader {
    let source: any ByteSource
    let blockSize: Int
    let maxBlocks: Int
    /// Fest vorgegeben (Tests) oder nil: dann `IOSettings.httpReadAheadBlocks` bei HTTP, lokal 0
    private let fixedReadAhead: Int?
    var readAhead: Int {
        max(0, min(fixedReadAhead ?? (source.isRemote ? IOSettings.httpReadAheadBlocks : 0), maxBlocks / 2))
    }
    private var blocks: [Int64: Data] = [:]
    private var order: [Int64] = []
    private var inFlight: [Int64: Task<Data, Error>] = [:]
    /// Angekommene, noch nicht abgeholte Bloecke unter `inFlight` (Netzpuffer der Messwerte); von den Lese-Tasks gesetzt
    private let angekommen = OSAllocatedUnfairLock(initialState: Set<Int64>())
    private var lastIndex: Int64?
    private(set) var length: Int64?
    /// Statistik fuer Diagnose
    private(set) var sourceReads = 0
    private(set) var sourceBytes: Int64 = 0

    init(source: any ByteSource, blockSize: Int? = nil, maxBlocks: Int = 16, readAhead: Int? = nil) async throws {
        self.source = source
        let http = source.isRemote
        self.blockSize = blockSize ?? (http ? 4 << 20 : 1 << 20)
        self.maxBlocks = maxBlocks
        self.fixedReadAhead = readAhead
        self.length = try await source.length()
    }

    deinit {
        for t in inFlight.values { t.cancel() }
    }

    /// Liest genau `count` Bytes oder weniger am Ende der Quelle.
    nonisolated(nonsending) func read(at offset: Int64, count: Int) async throws -> [UInt8] {
        guard count > 0 else { return [] }
        if let length, offset >= length { return [] }
        var out = [UInt8]()
        out.reserveCapacity(count)
        var pos = offset
        let end = offset + Int64(count)
        while pos < end {
            let index = pos / Int64(blockSize)
            let block = try await block(index)
            let inBlock = Int(pos - index * Int64(blockSize))
            if inBlock >= block.count { break } // Ende der Quelle
            let take = min(block.count - inBlock, Int(end - pos))
            block.withUnsafeBytes { raw in
                let p = raw.bindMemory(to: UInt8.self)
                out.append(contentsOf: p[inBlock..<(inBlock + take)])
            }
            pos += Int64(take)
            if block.count < blockSize { break } // letzter Block
        }
        return out
    }

    /// Grosse Nutzdaten (Videobilder) direkt als Data, ohne Umweg ueber [UInt8], wenn sie Bloecke ueberspannen.
    nonisolated(nonsending) func readData(at offset: Int64, count: Int) async throws -> Data {
        let bytes = try await read(at: offset, count: count)
        return Data(bytes)
    }

    /// Bloecke hinter `offset` verwerfen ist nicht noetig; nach einem Sprung genuegt die LRU.
    nonisolated(nonsending) private func block(_ index: Int64) async throws -> Data {
        if let b = blocks[index] {
            if order.last != index, let i = order.firstIndex(of: index) {
                order.remove(at: i)
                order.append(index)
            }
            prefetch(after: index)
            vorratMelden()
            return b
        }
        let task: Task<Data, Error>
        if let t = inFlight[index] {
            task = t
            IOMeter.shared.used()
        } else {
            task = start(index, after: nil)
        }
        prefetch(after: index)
        let begin = DispatchTime.now().uptimeNanoseconds
        let data: Data
        do {
            data = try await task.value
        } catch {
            inFlight[index] = nil
            throw error
        }
        let gewartet = DispatchTime.now().uptimeNanoseconds - begin
        IOMeter.shared.waited(gewartet)
        if source.isRemote { WiedergabeZaehler.geteilt.leseWarten(gewartet) }
        inFlight[index] = nil
        store(index, data)
        vorratMelden()
        return data
    }

    /// `after`: erst anfragen, wenn diese Anfrage fertig ist (Vorauslesen nacheinander)
    private func start(_ index: Int64, after previous: Task<Data, Error>?) -> Task<Data, Error> {
        let source = self.source
        let offset = index * Int64(blockSize), count = blockSize
        let angekommen = self.angekommen
        let t = Task {
            _ = try? await previous?.value
            try Task.checkCancellation()
            let d = try await source.read(at: offset, count: count)
            angekommen.withLock { _ = $0.insert(index) }
            return d
        }
        inFlight[index] = t
        return t
    }

    private func store(_ index: Int64, _ data: Data) {
        guard blocks[index] == nil else { return }
        sourceReads += 1
        sourceBytes += Int64(data.count)
        blocks[index] = data
        order.append(index)
        while order.count > maxBlocks {
            blocks.removeValue(forKey: order.removeFirst())
        }
    }

    /// Netzpuffer fuer die Messwerte der Wiedergabe: gelesene Bloecke hinter dem zuletzt gelesenen und unterwegs (nur HTTP)
    private func vorratMelden() {
        guard source.isRemote, let l = lastIndex else { return }
        let offen = Set(inFlight.keys)
        let fertig = angekommen.withLock { a in
            a.formIntersection(offen)   // abgeholte und abgebrochene vergessen
            return a
        }
        let voraus = inFlight.keys.filter { $0 > l }
        let gelesen = blocks.reduce(Int64(0)) { $0 + ($1.key > l ? Int64($1.value.count) : 0) }
            + Int64(voraus.filter { fertig.contains($0) }.count) * Int64(blockSize)
        let unterwegs = Int64(voraus.filter { !fertig.contains($0) }.count) * Int64(blockSize)
        WiedergabeZaehler.geteilt.vorrat(gelesen, unterwegs: unterwegs)
    }

    /// Fenster [index+1, index+readAhead] anfordern. Anfragen weit ausserhalb abbrechen (Sprung); kleine
    /// Rueckgriffe (Element ueber eine Blockgrenze) lassen das laufende Vorauslesen stehen.
    private func prefetch(after index: Int64) {
        let readAhead = self.readAhead
        guard readAhead > 0 else { return }
        // Nur bei fortlaufendem Lesen (gleicher oder naechster Block); Spruenge beim Oeffnen
        // (Kopf, Cues am Dateiende, zurueck) sollen keine Bloecke anfordern, die dann verworfen werden.
        let sequential = lastIndex.map { index == $0 || index == $0 + 1 } ?? false
        lastIndex = index
        let window = (index - 1)...(index + Int64(readAhead) * 2 + 1)
        let stale = inFlight.keys.filter { !window.contains($0) }
        if !stale.isEmpty {
            for k in stale { inFlight.removeValue(forKey: k)?.cancel() }
            IOMeter.shared.cancelled(stale.count)
        }
        guard sequential else { return }
        for k in (index + 1)...(index + Int64(readAhead)) {
            if let length, k * Int64(blockSize) >= length { break }
            if blocks[k] == nil, inFlight[k] == nil {
                _ = start(k, after: inFlight[k - 1])
                IOMeter.shared.started()
            }
        }
    }
}
