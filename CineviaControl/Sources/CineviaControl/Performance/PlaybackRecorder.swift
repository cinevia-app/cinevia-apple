import CineviaProtocol
import Foundation

/// Turns the player's one-second values into the summary of a playback: played time, stalls with cause and the seconds before.
public struct PlaybackRecorder: Sendable {
    /// One second of the player
    public struct Tick: Sendable, Equatable {
        public var sample: PlaybackSample
        /// Stalls since opening and their duration in ms, an ongoing one included
        public var stalls: Int
        public var stalledMs: Double
        public var stalling: Bool
        public var playing: Bool
        public var dropped: Int?

        public init(sample: PlaybackSample, stalls: Int, stalledMs: Double, stalling: Bool, playing: Bool, dropped: Int? = nil) {
            self.sample = sample
            self.stalls = stalls
            self.stalledMs = stalledMs
            self.stalling = stalling
            self.playing = playing
            self.dropped = dropped
        }
    }

    private struct Open: Sendable {
        var at: String
        var position: Double
        var samples: [PlaybackSample]
        var stalledMsBefore: Double
        var machine: MachineStatus?
        var answered: Bool?
    }

    private var log: PlaybackLog
    private var samples: [PlaybackSample] = []
    private var open: Open?
    private var stalls = 0
    private var stalledMs = 0.0
    private var received = (sum: 0.0, count: 0)
    private var isFirst = true

    public init(titleId: String?, fileId: String?, startedAt: String, player: PlayerStatus, demand: Demand? = nil) {
        log = PlaybackLog(titleId: titleId, fileId: fileId, startedAt: startedAt, seconds: 0, demand: demand, player: player)
    }

    public var fileId: String? { log.fileId }

    /// True when a stall has just begun: now is the moment to ask the server for its state (`server`).
    public mutating func tick(_ t: Tick, now: String) -> Bool {
        defer { stalls = t.stalls; stalledMs = t.stalledMs; isFirst = false }
        if let d = t.dropped { log.droppedFrames = d }
        if let r = t.sample.receivedMbit, t.playing { received.sum += r; received.count += 1 }
        // Counters start over when a file is opened again (other version, after an error)
        if t.stalls < stalls || t.stalledMs < stalledMs { close(at: stalledMs); stalls = 0; stalledMs = 0 }
        if t.playing, !t.stalling { log.seconds += 1 }
        samples.append(t.sample)
        if samples.count > PlaybackLog.samplesKept { samples.removeFirst(samples.count - PlaybackLog.samplesKept) }
        let new = t.stalls > stalls && !isFirst
        if new {
            // A short stall may have come and gone between two ticks: finish the previous one first
            close(at: stalledMs)
            open = Open(at: now, position: t.sample.position, samples: samples, stalledMsBefore: stalledMs)
        }
        if open != nil, !t.stalling { close(at: t.stalledMs) }
        return new
    }

    /// State of the server right after the stall began; `answered` false: no answer within the deadline.
    public mutating func server(_ m: MachineStatus?, answered: Bool, stallAt: String) {
        if open?.at == stallAt {
            open?.machine = m
            open?.answered = answered
        } else if let i = log.stalls.lastIndex(where: { $0.at == stallAt }) {
            // The stall was over before the answer came
            log.stalls[i].cause = PlaybackRules.cause(samples: log.stalls[i].samples, machine: m, answered: answered, player: log.player, demand: log.demand)
            log.stalls[i].background = m?.background ?? []
        }
    }

    private mutating func close(at ms: Double) {
        guard let o = open else { return }
        open = nil
        guard log.stalls.count < PlaybackLog.stallsKept else { log.moreStalls += 1; return }
        let cause = PlaybackRules.cause(samples: o.samples, machine: o.machine, answered: o.answered ?? true, player: log.player, demand: log.demand)
        log.stalls.append(PlaybackStall(at: o.at, position: o.position, seconds: TransferMeter.round(max(0, ms - o.stalledMsBefore) / 1000), cause: cause,
                                        background: o.machine?.background ?? [], samples: o.samples))
    }

    public mutating func player(_ p: PlayerStatus) { log.player = p }
    public mutating func demand(_ d: Demand?) { log.demand = d }
    /// From here on a start is slow enough to be kept and shown
    public static let slowStartMs = 10_000.0
    public var hasStart: Bool { log.startMs != nil }
    public mutating func start(ms: Double?) { if log.startMs == nil { log.startMs = ms } }

    /// The summary so far; nil while there is nothing worth keeping (looked in briefly, no stall, started quickly).
    public func result() -> PlaybackLog? {
        var c = self
        c.close(at: stalledMs)
        guard c.log.seconds >= 60 || !c.log.stalls.isEmpty || (c.log.startMs ?? 0) >= Self.slowStartMs else { return nil }
        if received.count > 0 { c.log.averageMbit = TransferMeter.round(received.sum / Double(received.count)) }
        return c.log
    }
}

/// Summaries that could not be handed in yet (away from home, server switched off): a file, per server, the newest 20.
public final class PlaybackLogStore: @unchecked Sendable {
    public static let kept = 20
    private let folder: URL
    private let lock = NSLock()

    public init(folder: URL) { self.folder = folder }

    private func file(_ server: String) -> URL {
        let name = server.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" }
        return folder.appendingPathComponent("playbacks-\(String(name)).json")
    }

    private func read(_ server: String) -> [PlaybackLog] {
        (try? Data(contentsOf: file(server))).flatMap { try? JSONDecoder().decode([PlaybackLog].self, from: $0) } ?? []
    }

    private func write(_ l: [PlaybackLog], _ server: String) {
        guard !l.isEmpty else { try? FileManager.default.removeItem(at: file(server)); return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(l).write(to: file(server), options: .atomic)
    }

    public func waiting(_ server: String) -> [PlaybackLog] { lock.withLock { read(server) } }

    /// Also replaces an earlier state of the same playback.
    public func add(_ l: PlaybackLog, server: String) {
        lock.withLock { write(Array((read(server).filter { $0.startedAt != l.startedAt } + [l]).suffix(Self.kept)), server) }
    }

    public func remove(_ l: PlaybackLog, server: String) { lock.withLock { write(read(server).filter { $0.startedAt != l.startedAt }, server) } }
    public func removeAll() { lock.withLock { try? FileManager.default.removeItem(at: folder) } }

    /// Hands in everything that waits; stops at the first failure. A server without the feature gets nothing and keeps nothing.
    public func handIn(server: String, client: LibraryClient) async {
        for l in waiting(server) {
            do {
                try await PerformanceCheck(client: client).send(PerformanceReport(kind: .playback, playback: l))
                remove(l, server: server)
            } catch let e as ControlError where e.status == 400 || e.status == 413 || PerformanceCheck.isUnsupported(e) {
                remove(l, server: server)
            } catch { return }
        }
    }
}
