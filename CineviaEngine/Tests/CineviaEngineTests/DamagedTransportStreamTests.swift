import Foundation
import Testing
@testable import CineviaEngine

@Suite("Damaged transport streams")
struct DamagedTransportStreamTests {
    /// AC-3 stream (48 kHz, 192 kbit/s, 32 ms per frame) in 192-byte packets, 5 packets per frame
    static func stream(frames: Int, from first: Int = 0) -> [UInt8] {
        var w = DolbyVisionTSTests.TSWriter()
        w.section(0, [0x00, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0x00])
        let it: [UInt8] = [0x81, 0xF0, 0x11, 0xF0, 0x00]
        w.section(0x100, [0x02, 0xB0, UInt8(9 + it.count + 4), 0, 1, 0xC1, 0, 0, 0xF0, 0x11, 0xF0, 0x00] + it)
        let frame: [UInt8] = [0x0B, 0x77, 0, 0, 0x14, 0x40, 0x43, 0xE1] + [UInt8](repeating: 0x55, count: 760)
        for n in first..<(first + frames) { w.pes(0x1011, frame, pts: 90_000 + Int64(n) * 2880, dts: 90_000 + Int64(n) * 2880) }
        return w.out
    }
    static let step: Int64 = 32_000_000

    @Test("DIS-005: a damaged spot is skipped and playback goes on after it", arguments: [
        10 << 10, 300 << 10, 300 << 10 | 1, 2000 * 192, 40 << 20, 40 << 20 | 5])
    func deadRegionIsSkipped(size: Int) async throws {
        let all = Self.stream(frames: 1400)
        let half = all.count / 192 / 2 * 192
        // the rest goes on at any distance, not only at a multiple of the packet size
        let data = Data(all[..<half] + [UInt8](repeating: 0, count: size) + all[half...])
        let source = CountingByteSource(data: data)
        let done = await Damaged.finishes(5) {
            do {
                let d = try await TransportStreamDemuxer.open(source, packetSize: 192)
                let before = source.bytes
                let p = await Damaged.readAll(d).packets
                #expect(p.count >= 1398 && p.first?.timestamp == 0 && p.last?.timestamp == 1399 * Self.step, "\(p.count) packets")
                #expect(zip(p, p.dropFirst()).allSatisfy { $0.timestamp < $1.timestamp })
                // Bounded effort: the large spot is not read completely
                if size > 30 << 20 { #expect(source.bytes - before < 24 << 20, "\((source.bytes - before) >> 20) MiB read") }
                #expect(await d.info.duration == 1399 * Self.step)
                for t in [2, 20, 30, 44] as [Int64] {
                    let landed = try await d.seek(to: t * 1_000_000_000, track: nil)
                    // The search narrows the place down to 2 MiB, here more than the whole readable part: what counts is that it
                    // finds the part behind a large spot
                    #expect(landed <= t * 1_000_000_000 && (size < 30 << 20 || t < 30 || landed > 22_000_000_000), "seek \(t) s landed at \(Double(landed) / 1e9) s")
                    let next = try await d.nextPacket()
                    #expect(next != nil && abs(next!.timestamp - landed) < 200_000_000)
                }
            } catch { Issue.record(error) }
        }
        #expect(done, "the reader does not get past \(size) dead bytes")
    }

    @Test("DIS-005: a dead end of the file ends the stream, and the duration is that of the live part", arguments: [1, 192, 300 << 10, 12 << 20])
    func deadEnd(size: Int) async throws {
        let data = Data(Self.stream(frames: 700) + [UInt8](repeating: 0, count: size))
        let done = await Damaged.finishes(5) {
            do {
                let d = try await TransportStreamDemuxer.open(MemoryByteSource(data: data), packetSize: 192)
                #expect(await Damaged.readAll(d).packets.count == 700)
                #expect(await d.info.duration == 699 * Self.step)
                let landed = try await d.seek(to: 20_000_000_000, track: nil)
                #expect(landed <= 20_000_000_000)
                #expect(try await d.nextPacket()?.timestamp == landed)
            } catch { Issue.record(error) }
        }
        #expect(done, "endless loop at the end of the file")
    }

    @Test("DIS-005: the packet that was being assembled does not take in data from behind the spot")
    func partialPacketIsNotMixed() async throws {
        let all = Self.stream(frames: 60)
        let cut = (2 + 30 * 5 + 2) * 192   // in the middle of frame 30
        let resume = (2 + 40 * 5 + 2) * 192 // in the middle of frame 40
        let data = Data(all[..<cut] + [UInt8](repeating: 0, count: 200 * 192) + all[resume...])
        let done = await Damaged.finishes(5) {
            do {
                let p = await Damaged.readAll(try await TransportStreamDemuxer.open(MemoryByteSource(data: data), packetSize: 192)).packets
                #expect(p.last?.timestamp == 59 * Self.step)
                for x in p { #expect(x.frames.reduce(0) { $0 + $1.count } <= 768) }
                // frame 40 begins before the spot ends: its rest must not be added to frame 30
                if let half = p.first(where: { $0.timestamp == 30 * Self.step }) { #expect(half.frames[0].count < 768) }
                #expect(!p.contains { $0.timestamp == 40 * Self.step })
            } catch { Issue.record(error) }
        }
        #expect(done)
    }
}
