import Foundation
import os

/// I/O settings, switchable for measurements (engine-probe: ENGINE_READ_AHEAD=0).
public enum IOSettings {
    /// How many blocks beyond the last one read are already requested via HTTP. Also applies to readers already open
    /// from the next block on (the engine raises it when the server is under load, `PlaybackEngine.serverLast`).
    nonisolated(unsafe) public static var httpReadAheadBlocks = 2
}

/// Process-wide counters of the block readers (diagnostics, measuring the read-ahead).
public final class IOMeter: @unchecked Sendable {
    public static let shared = IOMeter()
    private let lock = NSLock()
    private var _wait: UInt64 = 0, _waits = 0, _started = 0, _used = 0, _cancelled = 0
    /// Wait times of the last minute (point in time, duration in ns), for `waitsLastMinute`/`waitMsLastMinute`
    private var recent: [(at: UInt64, ns: UInt64)] = []

    public struct Snapshot: Sendable, Codable {
        /// Time readers spent waiting for data from the source (ms), and how often
        public var waitMs: Double
        public var waits: Int
        public var prefetchStarted: Int
        public var prefetchUsed: Int
        public var prefetchCancelled: Int
        /// The same for the last 60 s (network wait times per minute, run AG); only waits over 1 ms count
        public var waitsLastMinute = 0
        public var waitMsLastMinute = 0.0
        /// Longest wait of the last minute (ms)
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

    /// Wait times of the last minute from `fromMs` (point in time in seconds since system start like `CACurrentMediaTime`,
    /// duration in ms), for the app's stutter log: does a dropout coincide with waiting for the network?
    public func recentWaits(fromMs: Double = 20) -> [(at: Double, ms: Double)] {
        lock.withLock {
            prune(DispatchTime.now().uptimeNanoseconds)
            return recent.filter { Double($0.ns) / 1e6 >= fromMs }.map { (Double($0.at) / 1e9, Double($0.ns) / 1e6) }
        }
    }

    public func reset() { lock.withLock { _wait = 0; _waits = 0; _started = 0; _used = 0; _cancelled = 0; recent = [] } }
    func waited(_ ns: UInt64) {
        lock.withLock {
            _wait += ns; _waits += 1
            // Cache hits cost microseconds and are no waiting for the network
            guard ns >= 1_000_000 else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            recent.append((now, ns))
            if recent.count > 256 { prune(now) }
        }
    }
    /// Under lock
    private func prune(_ now: UInt64) {
        let limit = now > 60_000_000_000 ? now - 60_000_000_000 : 0
        if let i = recent.firstIndex(where: { $0.at >= limit }) { recent.removeFirst(i) } else { recent.removeAll() }
    }
    func started() { lock.withLock { _started += 1 } }
    func used() { lock.withLock { _used += 1 } }
    func cancelled(_ n: Int) { lock.withLock { _cancelled += n } }
}

/// Block-wise cache in front of a `ByteSource`.
/// The demuxer reads many small header ranges; over HTTP each of them would be a request of its own.
/// Here reads happen in fixed blocks (default 1 MiB local, 4 MiB HTTP) and a small
/// LRU list is kept. Not thread-safe: belongs to exactly one demuxer (actor).
///
/// Read-ahead (HTTP): with sequential reading the next `readAhead` blocks are requested in the background,
/// one after another (each request starts only when the previous one is done): in parallel
/// they would share the line, and the block needed next would arrive later than without read-ahead.
/// Whoever needs a block that is already on its way waits for that request instead of making a second one.
/// After a jump, requests far outside the new window are cancelled.
/// That way transfer and demuxing run side by side, and the pipeline keeps moving while the
/// queues in front of the renderers are full.
final class BufferedReader {
    let source: any ByteSource
    let blockSize: Int
    let maxBlocks: Int
    /// Fixed (tests) or nil: then `IOSettings.httpReadAheadBlocks` for HTTP, 0 locally
    private let fixedReadAhead: Int?
    var readAhead: Int {
        max(0, min(fixedReadAhead ?? (source.isRemote ? IOSettings.httpReadAheadBlocks : 0), maxBlocks / 2))
    }
    private var blocks: [Int64: Data] = [:]
    private var order: [Int64] = []
    private var inFlight: [Int64: Task<Data, Error>] = [:]
    /// Arrived blocks under `inFlight` not yet picked up (network buffer of the metrics); set by the read tasks
    private let arrived = OSAllocatedUnfairLock(initialState: Set<Int64>())
    private var lastIndex: Int64?
    private(set) var length: Int64?
    /// Statistics for diagnostics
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

    /// Reads exactly `count` bytes, or fewer at the end of the source.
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
            if inBlock >= block.count { break } // end of the source
            let take = min(block.count - inBlock, Int(end - pos))
            block.withUnsafeBytes { raw in
                let p = raw.bindMemory(to: UInt8.self)
                out.append(contentsOf: p[inBlock..<(inBlock + take)])
            }
            pos += Int64(take)
            if block.count < blockSize { break } // last block
        }
        return out
    }

    /// Large payloads (video frames) directly as Data, without a detour via [UInt8], when they span blocks.
    nonisolated(nonsending) func readData(at offset: Int64, count: Int) async throws -> Data {
        let bytes = try await read(at: offset, count: count)
        return Data(bytes)
    }

    /// Discarding blocks beyond `offset` is not necessary; after a jump the LRU is enough.
    nonisolated(nonsending) private func block(_ index: Int64) async throws -> Data {
        if let b = blocks[index] {
            if order.last != index, let i = order.firstIndex(of: index) {
                order.remove(at: i)
                order.append(index)
            }
            prefetch(after: index)
            reportReserve()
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
        let waited = DispatchTime.now().uptimeNanoseconds - begin
        IOMeter.shared.waited(waited)
        if source.isRemote { PlaybackCounter.shared.addReadWait(waited) }
        inFlight[index] = nil
        store(index, data)
        reportReserve()
        return data
    }

    /// `after`: only request once this request is done (read-ahead one after another)
    private func start(_ index: Int64, after previous: Task<Data, Error>?) -> Task<Data, Error> {
        let source = self.source
        let offset = index * Int64(blockSize), count = blockSize
        let arrived = self.arrived
        let t = Task {
            _ = try? await previous?.value
            try Task.checkCancellation()
            let d = try await source.read(at: offset, count: count)
            arrived.withLock { _ = $0.insert(index) }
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

    /// Network buffer for the playback metrics: blocks read beyond the last one read and in flight (HTTP only)
    private func reportReserve() {
        guard source.isRemote, let l = lastIndex else { return }
        let open = Set(inFlight.keys)
        let done = arrived.withLock { a in
            a.formIntersection(open)   // forget picked-up and cancelled ones
            return a
        }
        let ahead = inFlight.keys.filter { $0 > l }
        let read = blocks.reduce(Int64(0)) { $0 + ($1.key > l ? Int64($1.value.count) : 0) }
            + Int64(ahead.filter { done.contains($0) }.count) * Int64(blockSize)
        let inFlight = Int64(ahead.filter { !done.contains($0) }.count) * Int64(blockSize)
        PlaybackCounter.shared.burst(read, inFlight: inFlight)
    }

    /// Request the window [index+1, index+readAhead]. Cancel requests far outside (jump); small
    /// look-backs (element across a block boundary) leave the running read-ahead alone.
    private func prefetch(after index: Int64) {
        let readAhead = self.readAhead
        guard readAhead > 0 else { return }
        // Only with sequential reading (same or next block); jumps while opening
        // (header, cues at the end of the file, back) should not request blocks that are then discarded.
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
