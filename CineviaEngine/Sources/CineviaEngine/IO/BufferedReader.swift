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
    /// Slices held for likely jump targets (`hold`), outside the LRU list and the read-ahead window; their open requests
    private var held: [Int64: HeldSlice] = [:]
    private var open: [HeldRequest] = []
    /// Request a read is waiting for right now
    private var awaited: HeldRequest?
    /// Slices no longer held, oldest first in `spareOrder`
    private var spare: [Int64: Data] = [:]
    private var spareOrder: [Int64] = []
    /// Slice read last (`requestBehindHeld`)
    private var lastSlice: Int64?
    private var lastIndex: Int64?
    private(set) var length: Int64?
    /// Statistics for diagnostics
    private(set) var sourceReads = 0
    private(set) var sourceBytes: Int64 = 0
    /// Bytes at hand behind the read position, as last reported (`reportReserve`)
    private(set) var reserve: Int64 = 0

    init(source: any ByteSource, blockSize: Int? = nil, maxBlocks: Int = 12, readAhead: Int? = nil) async throws {
        self.source = source
        let http = source.isRemote
        self.blockSize = blockSize ?? (http ? 4 << 20 : 1 << 20)
        self.maxBlocks = maxBlocks
        self.fixedReadAhead = readAhead
        self.length = try await source.length()
    }

    deinit {
        for t in inFlight.values { t.cancel() }
        for r in open { r.task.cancel() }
    }

    /// One request for likely jump targets: up to one block long, it fills several slices
    private final class HeldRequest: Sendable {
        struct State { var requested = false; var data: Data? }
        let state: OSAllocatedUnfairLock<State>
        let task: Task<Data, Error>
        init(_ state: OSAllocatedUnfairLock<State>, _ task: Task<Data, Error>) { self.state = state; self.task = task }
        var data: Data? { state.withLock { $0.data } }
        /// On its way or here; otherwise it still waits for other requests
        var requested: Bool { state.withLock { $0.requested } }
    }
    private struct HeldSlice { let request: HeldRequest; let offset: Int }

    /// Slices that `hold` keeps at most (40 MiB with 4 MiB blocks), and slices no longer wanted that playback may still reach
    static let maxHeld = 40, maxSpare = 32
    /// `hold` works in quarters of a block: at 100 Mbit/s the first pictures of a target need far less than two blocks
    private var sliceSize: Int { max(1, blockSize / 4) }

    /// Slice from a block already read or from the spare ones
    private func knownSlice(_ i: Int64) -> Data? {
        if let d = spare[i] { return d }
        guard let b = blocks[i / Int64(blockSize / sliceSize)] else { return nil }
        let from = Int(i * Int64(sliceSize) % Int64(blockSize))
        guard from < b.count else { return nil }
        return b.subdata(in: (b.startIndex + from)..<(b.startIndex + min(b.count, from + sliceSize)))
    }

    private func keepSpare(_ i: Int64, _ d: Data) {
        if spare.updateValue(d, forKey: i) == nil { spareOrder.append(i) }
        while spareOrder.count > Self.maxSpare { spare.removeValue(forKey: spareOrder.removeFirst()) }
    }

    /// Fetch these byte ranges in the background, two requests at a time, and keep them until the next call. Data already
    /// here is only kept. The task returned ends once the first range is there.
    @discardableResult
    func hold(_ ranges: [Range<Int64>]) -> Task<Void, Never>? {
        guard source.isRemote else { return nil }
        let size = Int64(sliceSize)
        var wanted: [Int64] = [], known = Set<Int64>(), first = 0
        for r in ranges where !r.isEmpty {
            for i in (r.lowerBound / size)...((r.upperBound - 1) / size) where !known.contains(i) && known.count < Self.maxHeld {
                if let length, i * size >= length { continue }
                known.insert(i)
                wanted.append(i)
            }
            if first == 0 { first = wanted.count }
        }
        for (i, h) in held where !known.contains(i) {
            held[i] = nil
            if let d = h.request.data, h.offset < d.count {
                keepSpare(i, d.subdata(in: (d.startIndex + h.offset)..<(d.startIndex + min(d.count, h.offset + sliceSize))))
            }
        }
        // Requests nobody wants any more; one a read is waiting for goes on
        let used = Set(held.values.map { ObjectIdentifier($0.request) })
        for r in open where !used.contains(ObjectIdentifier(r)) && r !== awaited { r.task.cancel() }
        open.removeAll { $0.data != nil || !used.contains(ObjectIdentifier($0)) && $0 !== awaited }
        // Each request waits for the last but one before it
        var last: Task<Data, Error>?, lastButOne: Task<Data, Error>?
        var n = 0
        while n < wanted.count {
            let i = wanted[n]
            n += 1
            if let h = held[i] {
                if h.request.task != last { (lastButOne, last) = (last, h.request.task) }
                continue
            }
            if let d = knownSlice(i) {
                held[i] = HeldSlice(request: HeldRequest(.init(initialState: .init(requested: true, data: d)), Task { d }), offset: 0)
                continue
            }
            var count = 1
            while n < wanted.count, wanted[n] == i + Int64(count), count < blockSize / sliceSize, held[wanted[n]] == nil, knownSlice(wanted[n]) == nil {
                count += 1
                n += 1
            }
            let box = OSAllocatedUnfairLock(initialState: HeldRequest.State())
            let source = self.source, bytes = count * sliceSize, before = lastButOne
            let t = Task(priority: .utility) {
                _ = try? await before?.value
                try Task.checkCancellation()
                box.withLock { $0.requested = true }
                let d = try await source.read(at: i * size, count: bytes)
                box.withLock { $0.data = d }
                return d
            }
            let request = HeldRequest(box, t)
            for k in 0..<count { held[i + Int64(k)] = HeldSlice(request: request, offset: k * sliceSize) }
            open.append(request)
            (lastButOne, last) = (last, t)
        }
        let awaitedFirst = wanted.prefix(first).compactMap { held[$0]?.request.task }
        return Task { for t in awaitedFirst { _ = try? await t.value } }
    }

    /// Bytes from `offset` on out of the held or spare slices, at most to the end of the slice; nil: read the block
    nonisolated(nonsending) private func heldBytes(at offset: Int64) async throws -> Data? {
        let size = Int64(sliceSize), i = offset / size, from = Int(offset % size)
        guard blocks[offset / Int64(blockSize)] == nil, held[i] != nil || spare[i] != nil else { return nil }
        requestBehindHeld(i)
        guard let h = held[i] else { return spare[i].flatMap { from < $0.count ? $0.dropFirst(from) : nil } }
        var data = h.request.data
        if data == nil {
            guard h.request.requested else {
                // Still queued behind others: needed now, so do not fetch it a second time later
                for (k, x) in held where x.request === h.request { held[k] = nil }
                h.request.task.cancel()
                return nil
            }
            awaited = h.request
            defer { awaited = nil }
            let begin = DispatchTime.now().uptimeNanoseconds
            do { data = try await Self.value(h.request.task) } catch {
                if Task.isCancelled { throw error }
                for (k, x) in held where x.request === h.request { held[k] = nil }
                return nil
            }
            let waited = DispatchTime.now().uptimeNanoseconds - begin
            IOMeter.shared.waited(waited)
            PlaybackCounter.shared.addReadWait(waited)
        }
        guard let data, h.offset + from < data.count else { return nil }
        return data[(data.startIndex + h.offset + from)..<(data.startIndex + min(data.count, h.offset + sliceSize))]
    }

    /// Playback runs into the held slices: request what follows them right away, not only when they are used up
    private func requestBehindHeld(_ i: Int64) {
        guard i != lastSlice else { return }
        lastSlice = i
        var end = i
        while held[end] != nil || spare[end] != nil { end += 1 }
        let next = end / Int64(blockSize / sliceSize)
        lastIndex = next - 1
        prefetch(after: next - 1)
    }

    /// Value of a request, or `CancellationError` as soon as the waiting task is cancelled. The request itself goes on:
    /// after a jump its block is often still needed, and the jump does not have to wait for it.
    nonisolated(nonsending) private static func value(_ request: Task<Data, Error>) async throws -> Data {
        let waiter = OSAllocatedUnfairLock<(done: Bool, c: CheckedContinuation<Data, Error>?)>(initialState: (false, nil))
        @Sendable func finish(_ r: Result<Data, Error>) {
            let c = waiter.withLock { w -> CheckedContinuation<Data, Error>? in
                defer { w = (true, nil) }
                return w.c
            }
            c?.resume(with: r)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let late = waiter.withLock { w -> Bool in
                    if w.done { return true }
                    w.c = c
                    return false
                }
                if late { c.resume(throwing: CancellationError()); return }
                Task { finish(await request.result) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    /// Reads exactly `count` bytes, or fewer at the end of the source.
    nonisolated(nonsending) func read(at offset: Int64, count: Int) async throws -> [UInt8] {
        guard count > 0, offset >= 0 else { return [] }
        if let length, offset >= length { return [] }
        // `count` can come from a damaged file: never reserve more than the source can deliver
        let (sum, overflow) = offset.addingReportingOverflow(Int64(count))
        let end = overflow ? .max : sum
        var out = [UInt8]()
        out.reserveCapacity(Int(min(end - offset, length.map { $0 - offset } ?? Int64(blockSize))))
        var pos = offset
        while pos < end {
            if !held.isEmpty || !spare.isEmpty, let d = try await heldBytes(at: pos) {
                let take = min(d.count, Int(end - pos))
                out.append(contentsOf: d.prefix(take))
                pos += Int64(take)
                continue
            }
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
        if arrived.withLock({ !$0.contains(index) }) { reportReserve(waiting: true) }
        let begin = DispatchTime.now().uptimeNanoseconds
        let data: Data
        do {
            data = try await Self.value(task)
        } catch {
            if error is CancellationError, Task.isCancelled { throw error }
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

    /// Network buffer for the playback metrics (HTTP only): what is at hand behind the read position without a gap, and what is on
    /// its way. Blocks behind a gap, such as the index at the end of the file, do not help playback. `waiting`: the block being
    /// read is itself still missing.
    private func reportReserve(waiting: Bool = false) {
        guard source.isRemote, let l = lastIndex else { return }
        let open = Set(inFlight.keys)
        let done = arrived.withLock { a in
            a.formIntersection(open)   // forget picked-up and cancelled ones
            return a
        }
        var read = Int64(0), next = l + 1
        while !waiting {
            if let b = blocks[next] { read += Int64(b.count) } else if done.contains(next) { read += Int64(blockSize) } else { break }
            next += 1
        }
        let inFlight = Int64(inFlight.keys.count { $0 > l && !done.contains($0) }) * Int64(blockSize)
        reserve = read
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
