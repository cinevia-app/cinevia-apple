@testable import CineviaEngine
import Testing

/// Start measurement (task Engine 20, item 3): times from `systemUptime`, here with fixed points in time.
@Suite("Measure start and seeking")
struct PlaybackStartTests {
    /// Opening at the continue-watching position: one resume, shown = clock + (PTS - clock time) if the frame was there before
    @Test func openAtPosition() {
        let m = StartMeter()
        m.begin("open", target: 1234.5, now: 100)
        m.ready(now: 100.08)
        m.resumes("Start", target: 1234.5, now: 100.08)
        m.converter(0.03, method: "smoothing lowLatency")
        m.scrubTo(0.01)
        m.burst(now: 100.2)
        m.clockRunning(time: 1234.5, now: 100.21)
        var warmup = FrameRateConverter.Warmup()
        warmup.mode = "source"
        warmup.resetUptime = 100.1
        warmup.firstInterpolatedFrameMs = 300          // at the renderer at 100.4
        warmup.firstInterpolatedFramePTS = 1234.8      // due at 100.21 + 0.3 = 100.51
        m.update(firstVisible: (100.15, 1234.52), warmup: warmup, now: 100.6)
        let s = m.all.last!
        #expect(s.resumes.count == 1)
        #expect(s.readyMs == 80)
        #expect(s.firstFrameMs == 150)
        #expect(s.playMs == 210)
        #expect(abs(s.shownMs! - 230) < 0.2)     // clock 210 ms + 20 ms until PTS 1234.52
        #expect(abs(s.pairQueuedMs! - 400) < 0.2)
        #expect(abs(s.pairMs! - 510) < 0.2)
        #expect(s.short.contains("frame 230 ms") && s.short.contains("smooth 510 ms"))
    }

    /// If the frame reaches the renderer only after its time, the time of enqueueing counts
    @Test func lateFrame() {
        let m = StartMeter()
        m.begin("seek", target: 60, now: 10)
        m.resumes("Sprung", target: 60, now: 10)
        m.converter(0, method: "normal")
        m.clockRunning(time: 60, now: 10.1)
        m.update(firstVisible: (10.3, 60.0), warmup: nil, now: 10.4)
        #expect(abs(m.all.last!.shownMs! - 300) < 0.2)
    }

    /// A jump before the first frame is shown belongs to the start (second resume); after that a new one begins
    @Test func seekDuringStart() {
        let m = StartMeter()
        m.begin("open", target: 0, now: 0)
        m.resumes("Sprung", target: 0, now: 0.05)
        m.burst(now: 0.2)
        m.seekRequested(target: 300, now: 0.25)
        m.resumes("Sprung", target: 300, now: 0.25)
        m.converter(0, method: "normal")
        m.clockRunning(time: 300, now: 0.4)
        m.update(firstVisible: (0.35, 300), warmup: nil, now: 0.45)
        #expect(m.all.count == 1)
        #expect(m.all[0].resumes.count == 2)
        #expect(m.all[0].short.contains("2× restarted"))
        // Frame shown: the start is done, seeking begins a new one
        m.seekRequested(target: 500, now: 5)
        #expect(m.all.count == 2)
        #expect(m.all.last!.kind == "seek")
    }

    /// With smoothing the start is done only once the first interpolated frame is shown (unless the processor fails)
    @Test func smoothingWaitsForInterpolatedFrame() {
        let m = StartMeter()
        m.begin("open", target: 0, now: 0)
        m.resumes("Sprung", target: 0, now: 0)
        m.converter(0.03, method: "smoothing highQuality")
        m.clockRunning(time: 0, now: 0.3)
        var warmup = FrameRateConverter.Warmup()
        warmup.resetUptime = 0
        m.update(firstVisible: (0.25, 0), warmup: warmup, now: 0.35)
        m.seekRequested(target: 10, now: 0.4)
        #expect(m.all.count == 1, "no interpolated frame yet: seeking belongs to the start")
        warmup.firstCallError = "-19740"
        m.update(firstVisible: (0.25, 0), warmup: warmup, now: 0.35)
        m.seekRequested(target: 20, now: 0.5)
        #expect(m.all.count == 2, "processor fails: done with the first frame")
    }

    @Test func startPointPastEndBeginsAtZero() {
        #expect(PlaybackEngine.startPoint(fromPoint: 2310, duration: 10.015) == 0)
        #expect(PlaybackEngine.startPoint(fromPoint: 9.5, duration: 10.015) == 0)
        #expect(PlaybackEngine.startPoint(fromPoint: 5, duration: 10.015) == 5)
        #expect(PlaybackEngine.startPoint(fromPoint: 120, duration: 0) == 120)
        #expect(PlaybackEngine.startPoint(fromPoint: nil, duration: 100) == 0)
        #expect(PlaybackEngine.startPoint(fromPoint: -3, duration: 100) == 0)
    }
}
