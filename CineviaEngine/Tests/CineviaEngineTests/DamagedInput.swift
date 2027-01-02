import Foundation
@testable import CineviaEngine

/// Damaged files end in an error, or playback goes on after the damaged spot; they never end the process and never
/// hang (regression list DIS-002 to DIS-005). Everything is built in memory.
enum Damaged {
    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    /// Runs `work` on its own; false if it is not done after `seconds` (an endless loop cannot be cancelled)
    static func finishes(_ seconds: Double, _ work: @escaping @Sendable () async -> Void) async -> Bool {
        let done = Flag()
        Task.detached { await work(); done.set() }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !done.isSet { try? await Task.sleep(for: .milliseconds(10)) }
        return done.isSet
    }

    /// All packets up to the end or the first error
    static func readAll(_ d: any MediaDemuxer, limit: Int = 200_000) async -> (packets: [MediaPacket], error: (any Error)?) {
        var out: [MediaPacket] = []
        do {
            while out.count < limit, let p = try await d.nextPacket() { out.append(p) }
            return (out, nil)
        } catch { return (out, error) }
    }

    static func be64(_ v: UInt64) -> [UInt8] { (0..<8).reversed().map { UInt8(v >> (UInt64($0) * 8) & 0xFF) } }
}

/// In-memory source that counts the bytes read
final class CountingByteSource: ByteSource, @unchecked Sendable {
    let data: Data
    private let lock = NSLock()
    private var count = 0
    private var last: Int64 = 0
    init(data: Data) { self.data = data }
    var bytes: Int { lock.withLock { count } }
    /// End of the furthest range read
    var furthest: Int64 { lock.withLock { last } }
    var description: String { "Memory, counted" }
    func length() async throws -> Int64? { Int64(data.count) }
    func read(at offset: Int64, count n: Int) async throws -> Data {
        guard offset < data.count else { return Data() }
        let end = min(data.count, Int(offset) + n)
        lock.withLock { count += end - Int(offset); last = max(last, Int64(end)) }
        return data.subdata(in: Int(offset)..<end)
    }
}
