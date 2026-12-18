import Foundation
import Testing
@testable import CineviaEngine

/// Finding iPad 7: 720p 83.1 ms and 540p 58.7 ms slower than 1080p 51.6 ms (67.3 ms in the finding before). Probe 3 warms
/// up by time and takes the median of three blocks; remembered probes of an older version are no longer valid.
@Suite("Smoothing probe: warm-up and median of three blocks")
struct SmoothingProbeBlocksTests {
    @Test func median() {
        #expect(SmoothingRealtimeProbe.median([51.6, 83.1, 49.0]) == 51.6)
        #expect(SmoothingRealtimeProbe.median([20, 22]) == 21)
        #expect(SmoothingRealtimeProbe.median([]) == 0)
        #expect(SmoothingRealtimeProbe.blocks == 3 && SmoothingRealtimeProbe.calls == 24)
    }

    @Test func oldProbeNoLongerValid() throws {
        var p = SmoothingProbeResult(device: "iPad13,8", system: "26.6")
        p.complete = true
        #expect(p.applies(device: "iPad13,8", system: "26.6"))
        p.version = 2
        #expect(!p.applies(device: "iPad13,8", system: "26.6"), "Probe 2 is measured again")
        // Block fields are optional (old entries stay readable)
        let old = #"{"mode":"highQuality","resolutionClass":"1080p","isRunnable":true,"realtime24":false,"msMean":51.6,"calls":30,"failure":0,"tenBit":true}"#
        let e = try JSONDecoder().decode(SmoothingProbeResult.Entry.self, from: Data(old.utf8))
        #expect(e.msBlocks == nil && e.warmupCalls == nil)
    }
}
