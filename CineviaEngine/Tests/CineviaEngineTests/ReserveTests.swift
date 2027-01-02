import Foundation
import Testing
@testable import CineviaEngine

/// The reserve of the block reader decides who is blamed for a stall (playback log): with data at hand it was the player.
@Suite("Reserve behind the read position")
struct ReserveTests {
    /// Eight blocks of 16 bytes; those in `late` arrive only after `release`
    private actor Source: ByteSource {
        nonisolated var isRemote: Bool { true }
        nonisolated var description: String { "eight blocks" }
        private var late: Set<Int64>
        private var waiting: [CheckedContinuation<Void, Never>] = []
        init(late: Set<Int64>) { self.late = late }
        func length() async throws -> Int64? { 128 }
        func read(at offset: Int64, count: Int) async throws -> Data {
            if late.contains(offset / 16) { await withCheckedContinuation { waiting.append($0) } }
            return Data(repeating: UInt8(offset / 16), count: min(count, Int(128 - offset)))
        }
        func release() { late = []; waiting.forEach { $0.resume() }; waiting = [] }
    }

    private actor Owner {
        private let reader: BufferedReader
        init(_ s: Source) async throws { reader = try await BufferedReader(source: s, blockSize: 16, readAhead: 2) }
        func read(_ block: Int64) async throws { _ = try await reader.read(at: block * 16, count: 16) }
        var reserve: Int64 { reader.reserve }
    }

    private static func until(_ seconds: Double = 10, _ done: () async -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 100) {
            if await done() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// The index at the end of the file is read while opening. It is no reserve as long as the film before it is missing.
    @Test func blocksBehindAGapDoNotCount() async throws {
        let s = Source(late: [2, 3]), o = try await Owner(s)
        try await o.read(0)
        try await o.read(7)
        try await o.read(0)
        try await o.read(1)
        #expect(await o.reserve == 0)
        await s.release()
        // Both blocks of the read-ahead arrive: now they are the reserve, up to the gap before the last block
        #expect(await Self.until { try? await o.read(1); return await o.reserve == 32 })
    }

    /// While a read waits for its block there is nothing in reserve, whatever was reported before.
    @Test func nothingInReserveWhileWaiting() async throws {
        let s = Source(late: [3, 4]), o = try await Owner(s)
        try await o.read(0)
        try await o.read(1)
        #expect(await Self.until { try? await o.read(1); return await o.reserve == 16 })
        // Block 2 has arrived but was not picked up: skip to 3, which is still on its way
        let t = Task { try await o.read(3) }
        #expect(await Self.until { await o.reserve == 0 })
        await s.release()
        try await t.value
    }
}
