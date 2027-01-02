import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import CineviaEngine

/// Finding f657137-2 (testmac): a processor call took 6.6 s, the main thread stood still for 16 s, the clock stood still,
/// the engine restarted every 5 s (stall loop). Reproduced without frame processor (VM): real H.264 frames through the
/// decoder, compact input (420v -> RGhA), pools and compact output; instead of VTFrameProcessor a mock whose call hangs
/// on request (blocking, like a hanging `process` on its queue).
@Suite("Hanging processor call", .serialized)
struct StallTests {
    /// State of the mock
    final class Mock: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        private var _attached = false
        private var _hasHung = false
        private var _keyReleased = false
        private var _hangAt: Int?
        var hangAt: Int? { get { lock.withLock { _hangAt } } set { lock.withLock { _hangAt = newValue } } }
        let hangS: Double
        init(hangAt: Int?, hangS: Double = 3) { _hangAt = hangAt; self.hangS = hangS }
        var attached: Bool { lock.withLock { _attached } }
        var hasHung: Bool { lock.withLock { _hasHung } }
        var count: Int { lock.withLock { calls } }
        /// Ends the stall before `hangS`. Tests that check several steps during the stall hang for a long time and
        /// release it themselves: with a fixed duration the stall was over under load before the test checked it
        /// (check run 51, evidence3/4: `stillStalled`, `waitFor { mock.attached }`)
        func release() { lock.withLock { _keyReleased = true } }
        /// Hangs only if this holds (from `hangAt`, on the first call for which it holds)
        var condition: (@Sendable () -> Bool)?

        var processor: FrameRateConverter.ProcessorMock {
            { [self] a, b, targets, done in
                #expect(CVPixelBufferGetPixelFormatType(a) == kCVPixelFormatType_64RGBAHalf, "compact input: RGhA for the processor")
                #expect(CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_64RGBAHalf)
                let n = lock.withLock { calls += 1; return calls }
                if let h = hangAt, n >= h, !hasHung, condition?() ?? true {
                    lock.withLock { _attached = true; _hasHung = true }
                    let to = Date().addingTimeInterval(hangS)
                    while Date() < to, !lock.withLock({ _keyReleased }) { Thread.sleep(forTimeInterval: 0.005) }
                    lock.withLock { _attached = false }
                } else {
                    Thread.sleep(forTimeInterval: 0.005)
                }
                done(nil)
            }
        }
    }

    /// `count` H.264 frames (640x360) at 23.976 frames/s, brightness changes per frame (no cut: small steps)
    static func h264(count: Int, w: Int = 640, h: Int = 360, frameDuration: CMTime = CMTime(value: 1001, timescale: 24000),
                     par: (h: Int, v: Int)? = nil) throws -> [CMSampleBuffer] {
        var session: VTCompressionSession?
        let st = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_H264,
                                            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                            outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        let s = try #require(session, "VTCompressionSessionCreate \(st)")
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 24 as CFNumber)
        if let par {
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_PixelAspectRatio, value: [
                kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: par.h,
                kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: par.v] as CFDictionary)
        }
        final class Collector: @unchecked Sendable { var images: [CMSampleBuffer] = []; let lock = NSLock() }
        let collector = Collector()
        for i in 0..<count {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
            let p = try #require(pb)
            CVPixelBufferLockBaseAddress(p, [])
            memset(CVPixelBufferGetBaseAddressOfPlane(p, 0), Int32(60 + (i % 40) * 2), CVPixelBufferGetBytesPerRowOfPlane(p, 0) * h)
            memset(CVPixelBufferGetBaseAddressOfPlane(p, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(p, 1) * h / 2)
            CVPixelBufferUnlockBaseAddress(p, [])
            let pts = CMTime(value: CMTimeValue(i) * frameDuration.value, timescale: frameDuration.timescale)
            VTCompressionSessionEncodeFrame(s, imageBuffer: p, presentationTimeStamp: pts, duration: frameDuration,
                                            frameProperties: nil, infoFlagsOut: nil) { status, _, sb in
                if status == noErr, let sb { collector.lock.withLock { collector.images.append(sb) } }
            }
        }
        VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(s)
        let images = collector.lock.withLock { collector.images }
        try #require(images.count == count, "encoded \(images.count) of \(count)")
        return images
    }

    static func converter(_ images: [CMSampleBuffer], _ mock: Mock) throws -> FrameRateConverter {
        let fd = try #require(CMSampleBufferGetFormatDescription(images[0]))
        let format = VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_H264, configuration: nil, colourSource: .none,
                                 masteringSource: .none, lightLevelSource: .none,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 24000.0 / 1001)
        return try FrameRateConverter(format: format, mode: .highQuality, mock: mock.processor)
    }

    /// Like the feeder: submit as soon as the converter takes more, and dequeue; `during` runs on every pass
    static func drive(_ w: FrameRateConverter, _ images: some Sequence<CMSampleBuffer>, output: inout [CMSampleBuffer],
                      during: (Int) -> Void = { _ in }) async throws {
        var n = 0
        for sb in images {
            let to = Date().addingTimeInterval(20)
            while !w.isReadyForMoreMediaData {
                while let o = w.dequeue() { output.append(o); during(output.count) }
                try #require(Date() < to, "converter has accepted nothing for 20 s")
                try await Task.sleep(for: .milliseconds(1))
            }
            w.submit(sb)
            n += 1
            while let o = w.dequeue() { output.append(o); during(output.count) }
        }
    }

    static func complete(_ w: FrameRateConverter, output: inout [CMSampleBuffer]) async throws {
        w.finish()
        let to = Date().addingTimeInterval(20)
        while !w.isDrained {
            while let o = w.dequeue() { output.append(o) }
            try #require(Date() < to, "converter does not drain")
            try await Task.sleep(for: .milliseconds(2))
        }
        while let o = w.dequeue() { output.append(o) }
    }

    static func isMonotonic(_ output: [CMSampleBuffer]) -> Bool {
        zip(output, output.dropFirst()).allSatisfy { CMTimeCompare($0.presentationTimeStamp, $1.presentationTimeStamp) < 0 }
    }

    /// Duration of a call on this thread in ms
    static func ms(_ f: () -> Void) -> Double {
        let t = Date(); f(); return Date().timeIntervalSince(t) * 1000
    }

    @Test func hangingCallDoesNotStopOutput() async throws {
        Timing.observe()
        let images = try Self.h264(count: 240)
        // Hang only two calls after the first interpolated frame, i.e. after the startup. Formerly fixed at the 6th call:
        // under load (check run 52, evidence1-engine-3, load 51) the startup was still running, which passes source frames
        // through and has no emergency mode (overdue 0, emergency 0, 11 frames during the stall)
        // The call hangs until the test releases it: once the output has visibly gone on. With a fixed 3 s a busy machine
        // did not get far enough in that time (pipeline 51489); an output that stands still never gets there and is red
        let mock = Mock(hangAt: nil, hangS: 60)
        let w = try Self.converter(images, mock)
        // Not during the prewarm of a new startup: if nothing came for more than `coldAfterS` between two frames (under
        // load, evidence2-engine-2), a startup after the gap begins; without a running clock it waits for the prewarm
        // (intended, nothing is due), and if that call hangs, the output stands still (0 frames during the stall)
        mock.condition = { [weak w] in w?.statsSnapshot.warmup.firstInterpolatedFrameMs != nil }
        var output: [CMSampleBuffer] = []
        var stalledAt: Date?
        var duringStall = 0
        var slowestAccessMs = 0.0
        var scharf = false
        func look(_: Int) {
            if !scharf, w.statsSnapshot.warmup.firstInterpolatedFrameMs != nil {
                scharf = true
                mock.hangAt = mock.count + 2
            }
            guard mock.attached else { return }
            if stalledAt == nil { stalledAt = Date() }
            duringStall += 1
            // Accesses as from the main thread (display, network) must not wait for the call
            slowestAccessMs = max(slowestAccessMs, Self.ms { _ = w.statsSnapshot }, Self.ms { _ = w.isReadyForMoreMediaData })
        }
        // Submit until the call hangs (under load the startup takes more frames), then 72 more behind it
        var submitted = 0
        while submitted < images.count - 72, !mock.attached {
            try await Self.drive(w, images[submitted...submitted], output: &output, during: look)
            submitted += 1
            // Let the calls catch up with the frames
            if submitted >= 24, !mock.attached { try await Task.sleep(for: .milliseconds(20)) }
        }
        try #require(mock.attached, "no call hangs after \(submitted) frames, \(mock.count) calls, \(Timing.loadText)")
        try await Self.drive(w, images[submitted..<submitted + 72], output: &output, during: look)
        submitted += 72
        // While the call still hangs, the output goes on in emergency mode. It hangs for at least 3 s (far beyond the
        // 500 ms of the watchdog)
        let to = Date().addingTimeInterval(50)
        while mock.attached, Date() < to {
            while let o = w.dequeue() { output.append(o); look(output.count) }
            if let s = stalledAt, Date().timeIntervalSince(s) >= 3, duringStall >= 40, w.statsSnapshot.emergencyPairs >= 20 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        let stillStalled = mock.attached
        let emergencyDuringStall = w.statsSnapshot.emergencyPairs
        mock.release()
        let beforeEnd = output.count
        try await Self.complete(w, output: &output)
        let s = w.statsSnapshot
        print(String(format: "STALL: %d calls, hangs at call %d, overdue %d (%.0f ms), emergency mode %d pairs, %d frames during the stall, %d before the end, %d total, slowest access %.1f ms, startup %@ with %d source frames",
                     mock.count, mock.hangAt ?? -1, s.overdueCalls, s.lastOverdueCallMs ?? -1, s.emergencyPairs, duringStall,
                     beforeEnd, output.count, slowestAccessMs, s.warmup.mode, s.warmup.sourceFrames))
        #expect(mock.hasHung)
        #expect(s.overdueCalls == 1)
        #expect((s.lastOverdueCallMs ?? 0) >= 2900, "the late result came back and was discarded")
        #expect(stillStalled, "everything up to here happened while the call was hanging")
        #expect(emergencyDuringStall >= 20, "the pairs behind the hanging call go out with source frames")
        #expect(duringStall >= 40, "the output keeps running during the stall")
        // 100 ms, under load 1000 ms (below the 3 s of the stall, see `Zeitmessung.limit`)
        #expect(slowestAccessMs < Timing.limit(100, underLoad: 1000), "\(slowestAccessMs) ms, \(Timing.loadText)")
        #expect(Self.isMonotonic(output))
        // To 59.94, 2.5 per source frame (96 frames: 232) as without a stall (`gapAndPause`), no gap at the abandoned pair
        #expect(output.count >= submitted * 5 / 2 - 10, "output \(output.count) from \(submitted) source frames")
        #expect(s.isInputActive && s.inputFrames > 0, "pool path of the compact input exercised")
    }

    @Test func idleAndResetDoNotWaitForCall() async throws {
        Timing.observe()
        let images = try Self.h264(count: 72)
        let mock = Mock(hangAt: 4, hangS: 30)
        let w = try Self.converter(images, mock)
        var output: [CMSampleBuffer] = []
        try await Self.drive(w, images.prefix(24), output: &output)
        let to = Date().addingTimeInterval(20)
        while !mock.attached, Date() < to {
            while let o = w.dequeue() { output.append(o) }
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(mock.attached)
        // Like the engine on fallback and restart on the main thread
        let idleMs = Self.ms { w.idle = true }
        try await Self.drive(w, images[24..<48], output: &output)
        let idleFrames = w.statsSnapshot.idleFrames
        let resetMs = Self.ms { w.reset() }
        let stillStalled = mock.attached
        let idleOffMs = Self.ms { w.idle = false }
        mock.release()
        print(String(format: "IDLE: set %.1f ms, %d idle frames, reset %.1f ms (call still hanging: %@), idle off %.1f ms",
                     idleMs, idleFrames, resetMs, stillStalled ? "yes" : "no", idleOffMs))
        let limitMs = Timing.limit(100, underLoad: 1000)
        #expect(idleMs < limitMs && resetMs < limitMs && idleOffMs < limitMs, "\(idleMs)/\(resetMs)/\(idleOffMs) ms, \(Timing.loadText)")
        #expect(stillStalled, "reset came back while the call was still hanging")
        #expect(idleFrames >= 20, "in idle the source frames keep running")
        // After the reset (seeking) it continues; the new call waits behind the hanging one and runs into emergency mode
        var afterReset: [CMSampleBuffer] = []
        try await Self.drive(w, images[48...], output: &afterReset)
        try await Self.complete(w, output: &afterReset)
        #expect(afterReset.count >= 50, "after the reset \(afterReset.count)")
        #expect(Self.isMonotonic(afterReset))
    }

    /// Gap and pause (finding f657137): after more than `coldAfterS` without a call a startup with prewarm begins
    @Test func gapAndPause() async throws {
        Timing.observe()
        let images = try Self.h264(count: 96)
        let mock = Mock(hangAt: nil)
        let w = try Self.converter(images, mock)
        var tb: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb)
        let tick = try #require(tb)
        CMTimebaseSetTime(tick, time: .zero)
        CMTimebaseSetRate(tick, rate: 0)
        w.tick = tick
        var output: [CMSampleBuffer] = []
        try await Self.drive(w, images.prefix(48), output: &output)
        CMTimebaseSetRate(tick, rate: 1)
        try await Task.sleep(for: .milliseconds(300))
        while let o = w.dequeue() { output.append(o) }
        // Pause: clock stands still, nothing follows
        CMTimebaseSetRate(tick, rate: 0)
        try await Task.sleep(for: .seconds(FrameRateConverter.coldAfterS + 0.3))
        CMTimebaseSetRate(tick, rate: 1)
        try await Self.drive(w, images[48...], output: &output)
        try await Self.complete(w, output: &output)
        let s = w.statsSnapshot
        print("GAP: cold \(s.coldStartups), startup \(s.warmup.mode) after \(s.warmup.afterGapS ?? -1) s, \(output.count) frames, pools \(s.memory.pools.map { "\($0.name) \($0.count)" })")
        #expect(s.coldStartups >= 1)
        #expect(s.warmup.mode == "after_gap")
        // The watchdog measures the wall clock (500 ms, intended: on the device such a long call is a stall); under load
        // (evidence4-engine-2, load 24 to 30) a call of the mock (5 ms) waited longer for CPU time. There only print,
        // otherwise check
        if s.overdueCalls > 0, Timing.isBusy {
            print("GAP as measurement: \(s.overdueCalls) overdue, last \(s.lastOverdueCallMs ?? -1) ms, first call \(s.warmup.firstCallMs ?? -1) ms, \(Timing.loadText)")
        } else {
            #expect(s.overdueCalls == 0, "last \(s.lastOverdueCallMs ?? -1) ms, \(Timing.loadText)")
        }
        #expect(Self.isMonotonic(output))
        #expect(s.isInputActive && s.inputFrames > 0)
    }
}
