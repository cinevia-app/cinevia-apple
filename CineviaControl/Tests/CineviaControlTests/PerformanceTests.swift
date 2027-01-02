import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

@Suite struct TransferMeterTests {
    /// 100 Mbit/s = 1.25 MB per tenth
    private func meter(_ seconds: Int, without gap: Range<Int> = 0..<0) -> TransferMeter {
        var m = TransferMeter()
        for i in 0..<seconds * 10 where !gap.contains(i) { m.received(1_250_000, at: Double(i) / 10 + 0.05) }
        return m
    }

    @Test func steady() throws {
        let p = try #require(meter(10).result(duration: 10, idle: [5, 1, 3, 4], loaded: [20], interrupted: false))
        #expect(p.averageMbit == 100 && p.worstSecondMbit == 100 && p.seconds == 10 && p.bytes == 125_000_000)
        #expect(p.idleMs == 4 && p.loadedMs == 20 && p.jitterMs == 2.3)
    }

    /// The gap lies across two whole seconds
    @Test func gap() throws {
        let p = try #require(meter(10, without: 45..<55).result(duration: 10, interrupted: false))
        #expect(p.worstSecondMbit == 0 && p.averageMbit > 85 && p.averageMbit < 95)
    }

    @Test func slowStartDoesNotCount() throws {
        let p = try #require(meter(10, without: 0..<10).result(duration: 10, interrupted: false))
        #expect(p.averageMbit == 100 && p.worstSecondMbit == 100)
    }

    /// Nothing arrives any more: the silence until the end counts
    @Test func silenceAtTheEnd() throws {
        let p = try #require(meter(5).result(duration: 10, interrupted: true))
        #expect(p.worstSecondMbit == 0 && p.averageMbit < 50 && p.interrupted)
        #expect(meter(1).result(duration: 1, interrupted: true) == nil)
    }
}

@Suite struct PlaybackRecorderTests {
    @Test("A slow start is kept even without stalls, a quick one is not")
    func slowStart() {
        var r = PlaybackRecorder(titleId: "tit-1", fileId: nil, startedAt: "2026-12-31T10:00:00Z", player: PlayerStatus())
        r.start(ms: 900)
        #expect(r.result() == nil)
        r = PlaybackRecorder(titleId: "tit-1", fileId: nil, startedAt: "2026-12-31T10:00:00Z", player: PlayerStatus())
        r.start(ms: 32_000)
        #expect(r.result()?.startMs == 32_000)
    }

    /// A reference, because `#expect` cannot call mutating functions
    private final class Recorder {
        var r = PlaybackRecorder(titleId: "tit-1", fileId: "dat-1", startedAt: "s", player: PlayerStatus(link: .wifi),
                                 demand: Demand(kind: .bluray, averageMbit: 28, peakMbit: 48))
        func tick(_ t: PlaybackRecorder.Tick, now: String) -> Bool { r.tick(t, now: now) }
        func server(_ m: MachineStatus?, answered: Bool, stallAt: String) { r.server(m, answered: answered, stallAt: stallAt) }
        func result() -> PlaybackLog? { r.result() }
    }
    private func recorder() -> Recorder { Recorder() }
    private func tick(_ s: Double, stalls: Int = 0, ms: Double = 0, stalling: Bool = false, mbit: Double = 30, buffer: Double = 20) -> PlaybackRecorder.Tick {
        .init(sample: PlaybackSample(position: s, receivedMbit: mbit, networkBufferMB: buffer), stalls: stalls, stalledMs: ms, stalling: stalling, playing: true)
    }

    @Test func undisturbed() throws {
        let r = recorder()
        for i in 0..<59 { #expect(!r.tick(tick(Double(i)), now: "t\(i)")) }
        #expect(r.result() == nil)
        _ = r.tick(tick(59), now: "t59")
        let l = try #require(r.result())
        #expect(l.seconds == 60 && l.stalls.isEmpty && l.averageMbit == 30)
    }

    @Test func stallWithCause() throws {
        let r = recorder()
        for i in 0..<40 { _ = r.tick(tick(Double(i)), now: "t\(i)") }
        for i in 40..<45 { _ = r.tick(tick(Double(i), mbit: 5, buffer: 0), now: "t\(i)") }
        #expect(r.tick(tick(45, stalls: 1, ms: 400, stalling: true, mbit: 5, buffer: 0), now: "t45"))
        #expect(!r.tick(tick(45, stalls: 1, ms: 1400, stalling: true, mbit: 5, buffer: 0), now: "t46"))
        r.server(MachineStatus(foreignCPUPercent: 5, background: ["ingest"]), answered: true, stallAt: "t45")
        #expect(!r.tick(tick(45, stalls: 1, ms: 2100, mbit: 40, buffer: 5), now: "t47"))
        let s = try #require(r.result()?.stalls.first)
        #expect(s.cause == .wifi && s.seconds == 2.1 && s.position == 45 && s.background == ["ingest"] && s.samples.count == 30)
    }

    /// Over before the server answered
    @Test func answerComesLate() throws {
        let r = recorder()
        _ = r.tick(tick(0), now: "t0")
        #expect(r.tick(tick(1, stalls: 1, ms: 300, mbit: 5, buffer: 0), now: "t1"))
        #expect(r.result()?.stalls.first?.cause == .unknown)
        r.server(nil, answered: false, stallAt: "t1")
        #expect(r.result()?.stalls.first?.cause == .serverUnreachable)
        // An answer to a stall that is not known changes nothing
        r.server(MachineStatus(foreignCPUPercent: 99), answered: true, stallAt: "x")
        #expect(r.result()?.stalls.map(\.cause) == [.serverUnreachable])
    }

    @Test func countersStartOver() throws {
        let r = recorder()
        _ = r.tick(tick(0, stalls: 3, ms: 5000), now: "t0")
        // Stalls from before the recording do not belong to it
        #expect(r.result() == nil)
        _ = r.tick(tick(1, stalls: 0, ms: 0), now: "t1")
        #expect(r.tick(tick(2, stalls: 1, ms: 100, stalling: true), now: "t2"))
        #expect(r.result()?.stalls.count == 1)
    }

    @Test func limits() throws {
        let r = recorder()
        _ = r.tick(tick(0), now: "t")
        for i in 1...25 { _ = r.tick(tick(Double(i), stalls: i, ms: Double(i) * 100), now: "t\(i)") }
        let l = try #require(r.result())
        #expect(l.stalls.count == 20 && l.moreStalls == 5)
    }

    @Test func store() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("logs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: f) }
        let s = PlaybackLogStore(folder: f)
        for i in 0..<25 { s.add(PlaybackLog(startedAt: "\(i)", seconds: 1), server: "a/../b") }
        #expect(s.waiting("a/../b").map(\.startedAt) == (5..<25).map(String.init) && s.waiting("c").isEmpty)
        s.add(PlaybackLog(startedAt: "24", seconds: 9), server: "a/../b")
        #expect(s.waiting("a/../b").last?.seconds == 9 && s.waiting("a/../b").count == 20)
        for l in s.waiting("a/../b") { s.remove(l, server: "a/../b") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.path).isEmpty)
    }
}
