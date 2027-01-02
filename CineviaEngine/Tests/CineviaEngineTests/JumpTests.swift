import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import CineviaEngine

/// A film without sound that names the time: eight vertical stripes, black or white, are the second in binary.
/// Keyframe every second.
enum CodedFilm {

    static func make(seconds: Int = 90, fps: Int = 10) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("coded-\(UUID().uuidString).mp4")
        let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: fps, AVVideoAllowFrameReorderingKey: true]])
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640,
            kCVPixelBufferHeightKey as String: 360])
        w.add(input)
        #expect(w.startWriting())
        w.startSession(atSourceTime: .zero)
        for i in 0..<(seconds * fps) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, a.pixelBufferPool!, &pb)
            CVPixelBufferLockBaseAddress(pb!, [])
            let base = CVPixelBufferGetBaseAddress(pb!)!, row = CVPixelBufferGetBytesPerRow(pb!)
            for y in 0..<360 {
                for bit in 0..<8 { memset(base + y * row + bit * 320, (i / fps) >> bit & 1 == 1 ? 235 : 16, 320) }
            }
            CVPixelBufferUnlockBaseAddress(pb!, [])
            #expect(a.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))))
        }
        input.markAsFinished()
        await w.finishWriting()
        return url
    }

    /// Second of the film that a picture shows
    static func second(_ image: CGImage) -> Double {
        var px = [UInt8](repeating: 0, count: 8 * 4)
        let c = CGContext(data: &px, width: 8, height: 1, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .none
        c.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 1))
        return Double((0..<8).reduce(0) { $0 | (px[$1 * 4] > 127 ? 1 << $1 : 0) })
    }
}

@Suite("Jumps and scene pictures", .serialized)
struct JumpTests {
    @Test("Jump target: inside the film, never backwards at the end")
    func target() {
        #expect(PlaybackEngine.jumpTarget(from: 100, by: 60, duration: 1000) == 160)
        #expect(PlaybackEngine.jumpTarget(from: 30, by: -60, duration: 1000) == 0)
        #expect(PlaybackEngine.jumpTarget(from: 900, by: 1800, duration: 1000) == 995)
        #expect(PlaybackEngine.jumpTarget(from: 998, by: 10, duration: 1000) == 998)
        #expect(PlaybackEngine.jumpTarget(from: 10, by: 5, duration: 0) == 15)
    }

    @Test("Frames leave the sorter in display order")
    func sorter() {
        var s = FrameSorter<Int>(depth: 3)
        var out: [Int] = []
        for t in [0, 4, 2, 1, 3, 8, 6, 5, 7, 12, 10, 9, 11] { if let f = s.add(t, at: Double(t)) { out.append(f.frame) } }
        #expect(out == Array(0..<10))
    }

    @Test("The cache keeps the last used pictures")
    func cache() throws {
        let i = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        let c = SceneCache(limit: 2)
        c[1] = i; c[2] = i
        _ = c[1]
        c[3] = i
        #expect(c[1] != nil && c[2] == nil && c[3] != nil)
    }

    @Test("Stills and motion show the requested position")
    func pictures() async throws {
        let url = try await CodedFilm.make()
        defer { try? FileManager.default.removeItem(at: url) }
        let s = SceneFrames { try await MediaOpener.open(url: url) }
        // Requested all at once, as a grid does
        try await withThrowingTaskGroup(of: (Int, Double, Int).self) { g in
            for t in stride(from: 0, to: 88, by: 8) {
                g.addTask { let i = try #require(await s.still(at: Double(t) + 0.5)); return (t, CodedFilm.second(i), i.width) }
            }
            for try await (t, shown, width) in g {
                // The entry point before the position: at most a second earlier in this film
                #expect(shown == Double(t) || shown == Double(t) - 1, "\(t) shows \(shown)")
                #expect(width == SceneFrames.width)
            }
        }
        #expect(s.cached(at: 8.5) != nil && s.cached(at: 9.5) == nil)
        var seen: [Double] = []
        let start = ContinuousClock.now
        for await i in s.motion(at: 40, length: 5) {
            seen.append(CodedFilm.second(i))
            if ContinuousClock.now - start > .seconds(3) { break }
        }
        #expect(seen.count > 8, "\(seen.count) pictures")
        #expect(seen.first == 40 && (seen.last ?? 0) >= 41, "\(seen)")
        #expect(zip(seen, seen.dropFirst()).allSatisfy { $1 >= $0 }, "backwards: \(seen)")
    }

    @MainActor private func ready(_ url: URL) async throws -> PlaybackEngine {
        let e = PlaybackEngine()
        e.open(url: url)
        for _ in 0..<300 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
        e.volume = 0
        return e
    }

    @Test("The reader gives its decoder back when idle and opens again for the next picture")
    func idleReader() async throws {
        let url = try await CodedFilm.make()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = SceneReader(idle: .milliseconds(200)) { try await MediaOpener.open(url: url) }
        #expect(await r.still(at: 10, known: { nil }) != nil)
        #expect(await r.isOpen)
        try await Task.sleep(for: .seconds(1))
        #expect(await !r.isOpen)
        #expect(await r.still(at: 20, known: { nil }) != nil)
    }

    @Test("Jumps start at the first press, several in a row add up, and they can be undone")
    @MainActor
    func series() async throws {
        let url = try await CodedFilm.make()
        defer { try? FileManager.default.removeItem(at: url) }
        let e = try await ready(url)
        e.play()
        try await Task.sleep(for: .milliseconds(300))
        let origin = e.currentTime
        e.skip(by: 10)
        #expect(e.lastJumpTarget == origin + 10 && e.isJumping, "nothing is waited for")
        for _ in 0..<4 { e.skip(by: 10); try await Task.sleep(for: .milliseconds(60)) }
        let j = try #require(e.jumpSeries)
        #expect(j.origin == origin && abs(j.target - origin - 50) < 2.5, "\(j)")
        #expect(e.pendingJump == nil)
        for _ in 0..<150 where e.isJumping || e.currentTime < 45 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(abs(e.currentTime - j.target) < 2.5, "\(e.currentTime) instead of \(j.target)")
        #expect(abs((e.returnPoint ?? -99) - origin) < 0.5)
        try await Task.sleep(for: .milliseconds(1900))
        #expect(e.jumpSeries == nil, "the series ends by itself")
        e.jumpBack()
        for _ in 0..<150 where e.isSeeking || e.currentTime > 40 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(abs(e.currentTime - origin) < 2)
        #expect(e.returnPoint == nil)
        e.close()
    }

    @Test("Several seeks in a row: the last target wins, the ones in between are skipped")
    @MainActor
    func lastWins() async throws {
        let url = try await CodedFilm.make()
        defer { try? FileManager.default.removeItem(at: url) }
        let e = try await ready(url)
        e.play()
        let before = e.restarts
        for t in [10.0, 20, 30, 40, 50, 60] { e.seek(to: t) }
        var positions: [Double] = []
        for _ in 0..<100 { positions.append(e.currentTime); try await Task.sleep(for: .milliseconds(20)) }
        #expect(positions.allSatisfy { $0 >= 59.9 }, "display jumped back: \(positions.min() ?? 0)")
        #expect(e.currentTime > 60 && e.currentTime < 64)
        #expect(e.restarts - before <= 2, "\(e.restarts - before) restarts")
        e.close()
    }

    @Test("Searching waits for a confirmation; cancelling leaves the film where it is")
    @MainActor
    func waiting() async throws {
        let url = try await CodedFilm.make()
        defer { try? FileManager.default.removeItem(at: url) }
        let e = try await ready(url)
        let before = e.restarts
        e.collectJump(by: 30, waits: true)
        e.collectJump(by: 30, waits: true)
        try await Task.sleep(for: .milliseconds(700))
        #expect(e.pendingJump?.target == 60 && e.restarts == before)
        e.cancelJump()
        #expect(e.pendingJump == nil && e.currentTime < 1)
        e.collectJump(by: 30, waits: true)
        e.commitJump()
        for _ in 0..<100 where e.isSeeking || e.currentTime < 29 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(abs(e.currentTime - 30) < 0.5)
        // Closing while collecting: nothing is carried out afterwards
        e.collectJump(by: 10, waits: true)
        e.close()
        try await Task.sleep(for: .milliseconds(600))
        #expect(e.pendingJump == nil && e.jumpSeries == nil && e.returnPoint == nil && e.scenes == nil)
    }

    @Test("H.264 entry points without IDR (open GOP on Blu-ray) count as key frames")
    func openGOP() {
        let sps: [UInt8] = [0, 0, 1, 0x67, 100, 0, 41, 1], pps: [UInt8] = [0, 0, 1, 0x68, 1]
        // first_mb 0 (1), slice_type: 7 (0001000) I, 5 (00110) P
        let i: [UInt8] = [0, 0, 1, 0x61, 0b1000_1000, 0x80, 1], p: [UInt8] = [0, 0, 1, 0x41, 0b1001_1000, 0x80, 1]
        #expect(AnnexB.toLengthPrefixed(sps + pps + i, codec: .avc).isKeyframe)
        #expect(!AnnexB.toLengthPrefixed(i, codec: .avc).isKeyframe, "an I picture alone is no entry point")
        #expect(!AnnexB.toLengthPrefixed(sps + pps + p, codec: .avc).isKeyframe)
    }

    /// Remote source that counts and delays its requests
    private final class SlowSource: ByteSource, @unchecked Sendable {
        let lock = NSLock()
        private var asked: [Int64] = []
        var offsets: [Int64] { lock.withLock { asked } }
        let delay: Duration
        var isRemote: Bool { true }
        var description: String { "slow" }
        init(delay: Duration) { self.delay = delay }
        func length() async throws -> Int64? { 100_000 }
        func read(at offset: Int64, count: Int) async throws -> Data {
            lock.withLock { asked.append(offset) }
            try await Task.sleep(for: delay)
            return Data(repeating: UInt8(offset / 1000), count: count)
        }
    }

    @Test("Held blocks are there without a second request, and a cancelled reader does not wait for the source")
    func held() async throws {
        let s = SlowSource(delay: .milliseconds(150))
        let r = try await BufferedReader(source: s, blockSize: 1000, maxBlocks: 4, readAhead: 0)
        r.hold([50_100..<51_500])
        try await Task.sleep(for: .milliseconds(600))
        #expect(s.offsets.sorted() == [50_000, 51_000])
        let start = ContinuousClock.now
        #expect(try await r.read(at: 50_500, count: 1000) == [UInt8](repeating: 50, count: 500) + [UInt8](repeating: 51, count: 500))
        #expect(ContinuousClock.now - start < .milliseconds(100))
        #expect(s.offsets.count == 2)

        let slow = SlowSource(delay: .seconds(3))
        let box = NonSendableBox(try await BufferedReader(source: slow, blockSize: 1000, maxBlocks: 4, readAhead: 0))
        let t = Task { _ = try await box.value.read(at: 0, count: 10) }
        try await Task.sleep(for: .milliseconds(100))
        let cancelled = ContinuousClock.now
        t.cancel()
        _ = try? await t.value
        #expect(ContinuousClock.now - cancelled < .seconds(1))
    }

    @Test("Changing the held blocks does not break a read that waits for one of them; a queued one is fetched only once")
    func heldChanges() async throws {
        let s = SlowSource(delay: .milliseconds(200))
        let r = try await BufferedReader(source: s, blockSize: 1000, maxBlocks: 4, readAhead: 0)
        let first = r.hold((50...55).map { Int64($0 * 1000)..<Int64($0 * 1000 + 100) })
        await first?.value
        #expect(s.offsets.contains(50_000) && s.offsets.count <= 4, "the task ends with the first range")
        // The last one still waits behind the others: read it at once
        #expect(try await r.read(at: 55_000, count: 1) == [55])
        try await Task.sleep(for: .milliseconds(500))
        #expect(s.offsets.filter { $0 == 55_000 }.count == 1, "\(s.offsets)")
        // On its way and waited for, then no longer wanted: still arrives
        r.hold([80_100..<80_200])
        try await Task.sleep(for: .milliseconds(50))
        let box = NonSendableBox(r)
        async let waiting = box.value.read(at: 80_000, count: 1)
        try await Task.sleep(for: .milliseconds(50))
        r.hold([90_100..<90_200])
        #expect(try await waiting == [80])
        #expect(s.offsets.filter { $0 == 80_000 }.count == 1, "\(s.offsets)")
    }

    @Test("Reading from held data requests what follows it at once; a held start needs only the quarters asked for")
    func behindHeld() async throws {
        let s = SlowSource(delay: .milliseconds(100))
        let r = try await BufferedReader(source: s, blockSize: 1000, maxBlocks: 6, readAhead: 1)
        await r.hold([30_300..<30_700])?.value
        #expect(s.offsets == [30_250], "quarters, not whole blocks: \(s.offsets)")
        let start = ContinuousClock.now
        #expect(try await r.read(at: 30_300, count: 100).count == 100)
        #expect(ContinuousClock.now - start < .milliseconds(50))
        try await Task.sleep(for: .milliseconds(20))
        #expect(s.offsets == [30_250, 30_000], "block behind the slices is on its way: \(s.offsets)")
        #expect(try await r.read(at: 30_700, count: 600) == [UInt8](repeating: 30, count: 300) + [UInt8](repeating: 31, count: 300))
        // Taken over from the held ones when they are given up
        r.hold([])
        #expect(try await r.read(at: 30_300, count: 10).count == 10)
        #expect(s.offsets.filter { $0 == 30_250 }.count == 1)

        let t = PreloadTarget(0, length: 300_000_000)
        #expect(t.bytes(from: 100, to: 1100, lasting: 1_000_000_000) == 100..<600)
        #expect(t.bytes(from: 100, to: 1100, lasting: 200_000_000) == 100..<1100)
    }

    /// Endless sound, counts its packets
    private actor EndlessSound: MediaDemuxer {
        var info = MediaInfo()
        var tracks: [MediaTrack] = []
        var chapters: [Chapter] = []
        var ioStatistics: (reads: Int, bytes: Int64) { (0, 0) }
        private(set) var count = 0
        func nextPacket() async throws -> MediaPacket? {
            count += 1
            try await Task.sleep(for: .milliseconds(1))
            return MediaPacket(track: 1, timestamp: Int64(count) * 32_000_000, duration: 32_000_000, isKeyframe: true,
                               isInvisible: false, isDiscardable: false, frames: [Data([0])], offset: 0, fromBlockGroup: false)
        }
        func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds { time }
    }

    @Test("Closing playback ends reading its sound file")
    func soundFileEnds() async throws {
        let d = EndlessSound()
        var ahead: AudioReadAhead? = AudioReadAhead()
        ahead?.start(d, track: 1, number: 20_001, codecDelay: 0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await d.count > 0)
        ahead = nil
        try await Task.sleep(for: .milliseconds(100))
        let n = await d.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(await d.count == n, "still reading")
    }

    @Test("Fetched in advance: the steps around the position, in a series the next targets in its direction")
    func plan() {
        let hints = PlaybackEngine.JumpHints(steps: [10, -10, 20, -20], positions: [500])
        let rest = PlaybackEngine.preloadPlan(now: 100, duration: 1000, hints: hints, waiting: nil, series: nil, step: 0)
        #expect(rest.map(\.position) == [500, 110, 90, 120, 80] && rest.map(\.length) == [2, 0.3, 0.3, 0.3, 0.3])
        let back = PlaybackEngine.preloadPlan(now: 100, duration: 1000, hints: hints, waiting: nil, series: 80, step: -10)
        #expect(back.map(\.position) == [80, 70, 60, 50, 90])
        #expect(PlaybackEngine.nearest([5_000_000_000, 7_000_000_000], to: 5_900_000_000) == 5_000_000_000)
        #expect(PlaybackEngine.nearest([5_000_000_000], to: 6_100_000_000) == nil)
        let load = PlaybackEngine.preloadPlan(now: 100, duration: 1000, hints: hints, waiting: nil, series: nil, step: 0, saves: true)
        #expect(load.map(\.position) == [500, 110, 90] && load.map(\.length) == [2, 0.3, 0.3])
    }

    /// Remote view of bytes in memory
    private struct Remote: ByteSource {
        let bytes: ProgramStreamSynthTests.Bytes
        var isRemote: Bool { true }
        var description: String { "remote" }
        func length() async throws -> Int64? { try await bytes.length() }
        func read(at offset: Int64, count: Int) async throws -> Data { try await bytes.read(at: offset, count: count) }
    }

    @Test("Transport stream: jumps start at the nearest entry point, without the pictures that lead it")
    func entryPoints() async throws {
        let start: [UInt8] = [0, 0, 0, 1]
        let sps: [UInt8] = [0x67, 0x64, 0x00, 0x28, 0xAC, 0xD9, 0x40, 0x78, 0x02, 0x27, 0xE5, 0x84, 0, 0, 3, 0, 4, 0, 0, 3, 0, 0xC0, 0x3C, 0x60, 0xC6, 0x58]
        let pps: [UInt8] = [0x68, 0xEB, 0xE3, 0xCB, 0x22, 0xC0]
        var w = DolbyVisionTSTests.TSWriter()
        w.section(0, [0x00, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0x00])
        w.section(0x100, [0x02, 0xB0, 18, 0, 1, 0xC1, 0, 0, 0xF0, 0x11, 0xF0, 0x00, 0x1B, 0xF0, 0x11, 0xF0, 0x00])
        var o = TransportStreamDemuxer.Options()
        o.timeZero = 90_000
        var list: [(pts: Int64, offset: Int64)] = []
        for k in 0..<8 {
            let t = 90_000 + Int64(k) * 90_000
            list.append((t, Int64(w.out.count)))
            // Second in display order after two B pictures that need the previous group
            w.pes(0x1011, start + sps + start + pps + start + [0x61, 0x88, 0x80, 1], pts: t, dts: t - 7200)
            w.pes(0x1011, start + [0x01, 0x9C, 0x80, 1], pts: t - 3600, dts: t - 3600)
            w.pes(0x1011, start + [0x41, 0x98, 0x80, 1], pts: t + 7200, dts: t)
            w.pes(0x1011, start + [0x01, 0x9C, 0x80, 1], pts: t + 3600, dts: t + 3600)
        }
        o.entryPoints[0x1011] = list
        let d = try await TransportStreamDemuxer.open(Remote(bytes: .init(data: Data(w.out))), packetSize: 192, options: o)
        // On the concrete type from outside the actor: must not fall back to the empty defaults of the protocol
        let e = try #require(await d.entryPoint(near: 2_600_000_000, within: 1_000_000_000, track: 0x1011))
        #expect(e == 3_000_000_000)
        #expect(await d.entryPoint(near: 20_000_000_000, within: 1_000_000_000, track: 0x1011) == nil)
        #expect(try await d.seek(to: e, track: 0x1011) == e)
        var times: [Double] = []
        while times.count < 5, let p = try await d.nextPacket() {
            if times.isEmpty { #expect(p.isKeyframe) }
            times.append((p.timestamp.seconds * 100).rounded() / 100)
        }
        #expect(times == [3, 3.08, 3.04, 4, 3.96], "\(times)")
    }

    @Test("Picture clock: free after a jump, then in step with the sound")
    func videoClock() {
        let master = VideoClock(), v = VideoClock()
        master.run(from: CMTime(value: 100, timescale: 1), rate: 1)
        v.follow(master.timebase)
        #expect(!v.isFree && abs(v.time.seconds - master.time.seconds) < 0.002)
        v.run(from: CMTime(value: 50, timescale: 1), rate: 0)
        #expect(v.isFree && v.time.seconds == 50)
        v.run(from: v.time, rate: 1)
        usleep(50_000)
        #expect(v.time.seconds > 50.045 && v.time.seconds < 50.5)
        v.follow(master.timebase)
        master.run(from: CMTime(value: 7, timescale: 1), rate: 0)
        #expect(abs(v.time.seconds - 7) < 0.001, "pauses and steps of the sound apply to the picture")
        #expect(VideoClock.approach(0.005) == .follow && VideoClock.approach(-0.9) == .follow)
        #expect(VideoClock.approach(0.05) == .speed(1.05) && VideoClock.approach(-0.3) == .speed(0.92))
    }
}
