import Foundation
import os

// Playback metrics (task Engine 52, part 1): where is the bottleneck when a UHD image hitches on the network? Network
// (requested vs. received, open requests), demuxer (time per MB without waiting for the network), buffers (network and in
// front of the renderers), hitches, dropped frames, app CPU. Once per second as a line via `Logger` (category
// `playback`) and as `PlaybackEngine.measuredValues` for the overlay.

/// Process-wide counters that I/O, block reader and feeder update. Only one playback runs at a time; the engine
/// computes the differences per second (`PlaybackMeter`).
public final class PlaybackCounter: @unchecked Sendable {
    public static let shared = PlaybackCounter()
    private let lock = NSLock()

    public struct Status: Sendable, Equatable {
        /// HTTP: requested and received bytes, number of requests, their duration (ns)
        public var requested: Int64 = 0
        public var preserved: Int64 = 0
        public var requests = 0
        public var requestsDone = 0
        public var requestNs: UInt64 = 0
        public var requestNsMax: UInt64 = 0
        /// Currently open requests and their requested size
        public var open = 0
        public var pendingBytes: Int64 = 0
        /// Block reader: waiting for source data (ns, only above 1 ms) and the already read or requested reserve
        /// behind the read position (bytes) of the most recently reading block reader
        public var readWaitNs: UInt64 = 0
        public var networkBuffered: Int64 = 0
        public var networkBufferedInFlight: Int64 = 0
        /// Feeder: time in `nextPacket` (ns, including waiting for the network), packet payload (bytes), time for building
        /// the sample buffers (ns), time it slept because of full queues (ns)
        public var demuxNs: UInt64 = 0
        public var demuxWaitNs: UInt64 = 0
        public var demuxBytes: Int64 = 0
        public var prepareNs: UInt64 = 0
        public var fullNs: UInt64 = 0
        /// Renderer asked for frames, the queue was empty (feeder could not keep up)
        public var frameStarvation = 0
    }

    private var s = Status()

    public var snapshot: Status { lock.withLock { s } }

    func requestBegin(_ bytes: Int) {
        lock.withLock { s.requested += Int64(bytes); s.requests += 1; s.open += 1; s.pendingBytes += Int64(bytes) }
    }

    func requestEnd(requested: Int, preserved: Int, ns: UInt64) {
        lock.withLock {
            s.preserved += Int64(preserved); s.requestsDone += 1; s.requestNs += ns; s.requestNsMax = max(s.requestNsMax, ns)
            s.open = max(0, s.open - 1); s.pendingBytes = max(0, s.pendingBytes - Int64(requested))
        }
    }

    func addReadWait(_ ns: UInt64) {
        guard ns >= 1_000_000 else { return }
        lock.withLock { s.readWaitNs += ns }
    }

    func burst(_ bytes: Int64, inFlight: Int64) {
        lock.withLock { s.networkBuffered = bytes; s.networkBufferedInFlight = inFlight }
    }

    func demux(ns: UInt64, waitNs: UInt64, bytes: Int, prepareNs: UInt64) {
        lock.withLock { s.demuxNs += ns; s.demuxWaitNs += waitNs; s.demuxBytes += Int64(bytes); s.prepareNs += prepareNs }
    }

    func full(_ ns: UInt64) { lock.withLock { s.fullNs += ns } }

    /// Longest request since the last fetch (ns), then starts over (per second)
    func takeRequestMax() -> UInt64 { lock.withLock { defer { s.requestNsMax = 0 }; return s.requestNsMax } }
    func starvation() { lock.withLock { s.frameStarvation += 1 } }

    /// Only the block reader's total wait (for the feeder: demux time without network)
    var readWaitNsNow: UInt64 { lock.withLock { s.readWaitNs } }
}

/// Values of one second, for log and overlay
public struct PlaybackMetrics: Sendable, Codable, Equatable {
    /// Position in the movie (s) and engine state
    public var position: Double
    public var state: String
    /// Mbit/s the app requested or received in this second
    public var requestedMbit: Double
    public var receivedMbit: Double
    /// Open requests and their size (MB), completed requests of this second, mean and longest duration (ms)
    public var open: Int
    public var pendingMB: Double
    public var requests: Int
    public var requestMs: Double?
    public var requestMsMax: Double?
    /// Size of a read block (MB) and read-ahead blocks according to buffering
    public var blockMB: Double
    public var aheadBlocks: Int
    /// Network buffer: read behind the read position and still in flight (MB)
    public var networkBufferMB: Double
    public var networkInFlightMB: Double
    /// Demuxer: ms of pure compute time (without waiting for the network) per MB of payload, MB/s of payload, ms waiting
    /// for the network in this second, ms building sample buffers, ms sleeping because of full queues
    public var demuxMsPerMB: Double?
    public var demuxMBs: Double
    public var networkWaitMs: Double
    public var prepareMs: Double
    public var fullMs: Double
    /// Renderer found the video queue empty (feeder could not keep up), count in this second
    public var frameStarvation: Int
    /// Decode buffer: queues in front of the renderers (packets) and lead of video and audio ahead of the clock (s)
    public var frameQueue: Int
    public var audioQueueDepth: Int
    public var frameLead: Double?
    public var audioLead: Double?
    /// Hitches (buffering) since opening, their total duration and the duration of the last one (ms); whether one is ongoing
    public var hitches: Int
    public var hitchMs: Double
    public var lastHitchMs: Double?
    public var wasBuffering: Bool
    /// Frames dropped by the renderer since opening and in this second (AVVideoPerformanceMetrics)
    public var discarded: Int?
    public var droppedLastSecond: Int?
    /// App CPU in percent of one core (can exceed 100), cores, thermal state
    public var cpu: Double?
    public var cores: Int
    public var thermal: String

    /// One line for the log: key=value, units in the key
    public var line: String {
        func f(_ v: Double?, _ n: Int = 1) -> String { v.map { String(format: "%.\(n)f", $0) } ?? "-" }
        var t = "pos=\(f(position)) state=\(state)"
        t += " netz_an_mbit=\(f(requestedMbit)) netz_er_mbit=\(f(receivedMbit))"
        t += " offen=\(open) offen_mb=\(f(pendingMB)) requests=\(requests) request_ms=\(f(requestMs, 0)) request_ms_max=\(f(requestMsMax, 0))"
        t += " block_mb=\(f(blockMB)) voraus=\(aheadBlocks) netzpuffer_mb=\(f(networkBufferMB)) unterwegs_mb=\(f(networkInFlightMB))"
        t += " demux_ms_je_mb=\(f(demuxMsPerMB, 2)) demux_mb_s=\(f(demuxMBs, 2)) netz_warte_ms=\(f(networkWaitMs, 0))"
        t += " aufbereiten_ms=\(f(prepareMs, 0)) voll_ms=\(f(fullMs, 0)) hunger=\(frameStarvation)"
        t += " frame_q=\(frameQueue) audio_q=\(audioQueueDepth) lead_frame_s=\(f(frameLead, 2)) lead_audio_s=\(f(audioLead, 2))"
        t += " hitch=\(hitches) hitch_ms=\(f(hitchMs, 0)) hitch_last_ms=\(f(lastHitchMs, 0)) puffert=\(wasBuffering ? 1 : 0)"
        t += " verworfen=\(discarded.map(String.init) ?? "-") verworfen_s=\(droppedLastSecond.map(String.init) ?? "-")"
        t += " cpu_prozent=\(f(cpu, 0)) kerne=\(cores) thermik=\(thermal)"
        return t
    }

    /// Short lines for the overlay (tvOS, readable from 3 m)
    public var display: [String] {
        func f(_ v: Double?, _ n: Int = 1) -> String { v.map { String(format: "%.\(n)f", $0) } ?? "–" }
        return [
            "Network  requested \(f(requestedMbit)) · received \(f(receivedMbit)) Mbit/s",
            "Requests open \(open) (\(f(pendingMB)) MB) · done \(requests) · \(f(requestMs, 0)) ms (max \(f(requestMsMax, 0)))",
            "Network buffer \(f(networkBufferMB)) MB · in flight \(f(networkInFlightMB)) MB · Block \(f(blockMB)) MB × \(aheadBlocks)",
            "Demux \(f(demuxMsPerMB, 2)) ms/MB · \(f(demuxMBs, 2)) MB/s · network wait \(f(networkWaitMs, 0)) ms · full \(f(fullMs, 0)) ms",
            "Buffer video \(frameQueue) (\(f(frameLead, 2)) s) · audio \(audioQueueDepth) (\(f(audioLead, 2)) s) · empty \(frameStarvation)",
            "Hitches \(hitches) · \(f(hitchMs / 1000)) s · last \(f(lastHitchMs.map { $0 / 1000 })) s\(wasBuffering ? " · BUFFERING" : "")",
            "Dropped \(discarded.map(String.init) ?? "–") (+\(droppedLastSecond.map(String.init) ?? "–")) · CPU \(f(cpu, 0)) % (\(cores) cores) · \(thermal)",
        ]
    }

    /// Playback log: app subsystem, category `playback`
    public static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "software.juergenkoller.cinevia", category: "playback")
}

/// Computes the values of one second from two counter states (owned by the engine)
struct PlaybackMeter {
    private var last: (snapshot: PlaybackCounter.Status, time: Double, cpu: Double, discarded: Int?)?

    /// Engine side of a measurement
    struct Engine {
        var position: Double
        var state: String
        var frameQueue = 0
        var audioQueueDepth = 0
        var frameLead: Double?
        var audioLead: Double?
        var hitches = 0
        var hitchMs = 0.0
        var lastHitchMs: Double?
        var wasBuffering = false
        var discarded: Int?
        var blockMB = 4.0
        var aheadBlocks = 0
    }

    mutating func reset() { last = nil }

    /// nil on the first call (nothing to compare yet)
    mutating func measure(_ e: Engine, snapshot: PlaybackCounter.Status = PlaybackCounter.shared.snapshot,
                         now: Double = ProcessInfo.processInfo.systemUptime,
                         cpuTime: Double = SmoothingLoad.Meter.processTime(),
                         requestNsMax: UInt64 = PlaybackCounter.shared.takeRequestMax()) -> PlaybackMetrics? {
        defer { last = (snapshot, now, cpuTime, e.discarded) }
        guard let l = last, now - l.time > 0.2 else { return nil }
        var n = snapshot
        n.requestNsMax = requestNsMax
        return Self.values(e, old: l.snapshot, new: n, dt: now - l.time, cpu: (cpuTime - l.cpu) / (now - l.time) * 100,
                          droppedBefore: l.discarded)
    }

    static func values(_ e: Engine, old a: PlaybackCounter.Status, new n: PlaybackCounter.Status, dt: Double, cpu: Double?,
                      droppedBefore: Int?) -> PlaybackMetrics {
        func d<T: BinaryInteger>(_ x: T, _ y: T) -> Double { x >= y ? Double(x - y) : 0 }
        let mb = 1_048_576.0
        let done = max(0, n.requestsDone - a.requestsDone)
        let demuxBytes = d(n.demuxBytes, a.demuxBytes)
        let demuxNet = max(0, d(n.demuxNs, a.demuxNs) - d(n.demuxWaitNs, a.demuxWaitNs))
        let short = { (v: Double) in (v * 10).rounded() / 10 }
        return PlaybackMetrics(
            position: short(e.position), state: e.state,
            requestedMbit: short(d(n.requested, a.requested) * 8 / 1e6 / dt),
            receivedMbit: short(d(n.preserved, a.preserved) * 8 / 1e6 / dt),
            open: n.open, pendingMB: short(Double(n.pendingBytes) / mb), requests: done,
            requestMs: done > 0 ? (d(n.requestNs, a.requestNs) / Double(done) / 1e6).rounded() : nil,
            requestMsMax: n.requestNsMax > 0 ? (Double(n.requestNsMax) / 1e6).rounded() : nil,
            blockMB: e.blockMB, aheadBlocks: e.aheadBlocks,
            networkBufferMB: short(Double(n.networkBuffered) / mb), networkInFlightMB: short(Double(n.networkBufferedInFlight) / mb),
            demuxMsPerMB: demuxBytes >= 65536 ? (demuxNet / 1e6 / (demuxBytes / mb) * 100).rounded() / 100 : nil,
            demuxMBs: (demuxBytes / mb / dt * 100).rounded() / 100,
            networkWaitMs: (d(n.demuxWaitNs, a.demuxWaitNs) / 1e6 / dt).rounded(),
            prepareMs: (d(n.prepareNs, a.prepareNs) / 1e6 / dt).rounded(),
            fullMs: (d(n.fullNs, a.fullNs) / 1e6 / dt).rounded(),
            frameStarvation: max(0, n.frameStarvation - a.frameStarvation),
            frameQueue: e.frameQueue, audioQueueDepth: e.audioQueueDepth,
            frameLead: e.frameLead.map { ($0 * 100).rounded() / 100 }, audioLead: e.audioLead.map { ($0 * 100).rounded() / 100 },
            hitches: e.hitches, hitchMs: e.hitchMs.rounded(), lastHitchMs: e.lastHitchMs?.rounded(), wasBuffering: e.wasBuffering,
            discarded: e.discarded,
            droppedLastSecond: e.discarded.flatMap { v in droppedBefore.map { max(0, v - $0) } },
            cpu: cpu.map { $0.rounded() }, cores: ProcessInfo.processInfo.activeProcessorCount,
            thermal: SmoothingLoad.Meter.thermal())
    }
}
