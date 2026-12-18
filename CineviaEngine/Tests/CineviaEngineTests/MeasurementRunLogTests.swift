import Foundation
import Testing
@testable import CineviaEngine

@Suite("Diagnostics log (Engine 53)")
struct MeasurementRunLogTests {
    func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func values(position: Double = 10, state: String = "playing", hitches: Int = 0, hitchMs: Double = 0,
               discarded: Int? = 0, lead: Double? = 3, demux: Double? = 20, demuxMBs: Double = 10,
               network: Double = 80, cpu: Double? = 50, wasBuffering: Bool = false) -> PlaybackMetrics {
        let a = PlaybackCounter.Status()
        var w = PlaybackMeter.values(PlaybackMeter.Engine(position: position, state: state), old: a, new: a, dt: 1,
                                       cpu: cpu, droppedBefore: nil)
        w.hitches = hitches; w.hitchMs = hitchMs; w.discarded = discarded; w.frameLead = lead
        w.audioLead = lead.map { $0 + 1 }; w.demuxMsPerMB = demux; w.demuxMBs = demuxMBs; w.receivedMbit = network
        w.wasBuffering = wasBuffering
        return w
    }

    func lines(_ u: URL) throws -> [[String: Any]] {
        try String(contentsOf: u, encoding: .utf8).split(separator: "\n").map {
            try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    @Test func jsonLinesWithHeaderMeasurementsEvents() throws {
        let o = try folder()
        let beginning = Date(timeIntervalSince1970: 1_800_000_000)
        let p = try MeasurementRunLog(folder: o, name: MeasurementRunLog.name(time: beginning, title: "The Odyssey (UHD)"),
                                      beginning: beginning)
        #expect(p.file.lastPathComponent.hasSuffix("-The-Odyssey-UHD.jsonl"))
        let header = DiagnosticsHeader(device: "Buero", model: "AppleTV6,2", system: "tvOS 26.2", appVersion: "0.3.0", appBuild: "13",
                                appCommit: "abc1234", configuration: "Release-Test", serverName: "Pi", serverVersion: "0.9",
                                titleId: "tit-1", title: "The Odyssey",
                                variant: .init(file: "dat-1", container: "img", resolution: "3840x2160", codec: "hevc",
                                               hdr: ["hdr10"], audio: ["truehd 8ch de"]),
                                hlsDiscImage: false, arguments: ["-diag.play", "tit-1"])
        p.header(header, now: beginning)
        p.event(DiagnosticsEvent("start", text: "tit-1"), now: beginning.addingTimeInterval(0.5))
        p.measuredValues(values(), now: beginning.addingTimeInterval(1.04))
        p.event(DiagnosticsEvent("hitch", position: 12, durationMs: 850), now: beginning.addingTimeInterval(2))
        p.closeNow()
        #expect(!p.open)
        p.event(DiagnosticsEvent("after closing"))
        let z = try lines(p.file)
        #expect(z.count == 4 && p.lines == 4)
        #expect(z[0]["kind"] as? String == "header" && z[0]["model"] as? String == "AppleTV6,2" && z[0]["app_commit"] as? String == "abc1234")
        #expect((z[0]["variant"] as? [String: Any])?["resolution"] as? String == "3840x2160")
        #expect(z[1]["event"] as? String == "start" && z[1]["t"] as? Double == 0.5)
        // Measurements with the keys of the log line from Engine 52
        #expect(z[2]["kind"] as? String == "metrics" && z[2]["t"] as? Double == 1.0)
        for k in ["pos", "network_received_mbit", "demux_ms_per_mb", "demux_mb_s", "full_ms", "starvation", "frame_lead_s", "hitch",
                  "hitch_ms", "discarded_s", "cpu_percent", "thermal", "network_wait_ms", "network_buffer_mb"] {
            #expect(z[2][k] != nil, "key \(k) missing")
        }
        #expect(z[2]["demux_ms_per_mb"] as? Double == 20 && z[2]["network_received_mbit"] as? Double == 80)
        #expect(z[3]["duration_ms"] as? Double == 850 && z[3]["position"] as? Double == 12)
        #expect(z.allSatisfy { ($0["clock"] as? String)?.contains("T") == true })
    }

    @Test func cleanupKeepsNewest() throws {
        let o = try folder()
        for i in 0..<25 { FileManager.default.createFile(atPath: o.appendingPathComponent(String(format: "20261212-1200%02d-x.jsonl", i)).path, contents: nil) }
        FileManager.default.createFile(atPath: o.appendingPathComponent("last-run.json").path, contents: nil)
        // New log: 19 old ones stay, plus the new one = 20
        let p = try MeasurementRunLog(folder: o, name: "20261212-130000-new")
        p.closeNow()
        let names = try FileManager.default.contentsOfDirectory(atPath: o.path)
        let jsonl = names.filter { $0.hasSuffix(".jsonl") }.sorted()
        #expect(jsonl.count == 20)
        #expect(jsonl.first == "20261212-120006-x.jsonl" && jsonl.last == "20261212-130000-new.jsonl")
        #expect(names.contains("last-run.json"))
        // Images: at most 50
        let b = o.appendingPathComponent("images")
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        for i in 0..<53 { FileManager.default.createFile(atPath: b.appendingPathComponent(String(format: "b-%03d.png", i)).path, contents: nil) }
        #expect(MeasurementRunLog.cleanup(folder: b, suffix: "png", keep: 50) == ["b-000.png", "b-001.png", "b-002.png"])
    }

    @Test func summaryAcrossMultipleFiles() throws {
        var a = DiagnosticsEvaluation(kind: "play", titleId: "tit-1", fileId: "dat-1")
        // Loading does not count toward lead/network
        a.measuredValues(values(position: 0, state: "loading", lead: 0, network: 300))
        a.measuredValues(values(position: 1, hitches: 0, discarded: 2, lead: 4, demux: 10, network: 60, cpu: 40))
        a.measuredValues(values(position: 2, hitches: 1, hitchMs: 400, discarded: 5, lead: 0.2, demux: 30, network: 100, cpu: 60, wasBuffering: true))
        a.measuredValues(values(position: 3, hitches: 1, hitchMs: 900, discarded: 6, lead: 2, demux: 20, network: 80, cpu: 50))
        // Fallback: new file, the engine's counters start at 0 again
        a.measuredValues(values(position: 3, state: "loading", hitches: 0, hitchMs: 0, discarded: 0, demux: nil, demuxMBs: 0))
        a.measuredValues(values(position: 4, hitches: 1, hitchMs: 300, discarded: 1, lead: 3, demux: 0.4, demuxMBs: 0.2, network: 90, cpu: 70))
        a.hitchEnded(ms: 950)
        a.method = "own"
        a.fallback = "HLS: -12927"
        a.failure = ["example"]
        let beginning = Date(timeIntervalSince1970: 1_800_000_000)
        let z = a.result("ok", beginning: beginning, end: beginning.addingTimeInterval(65.04))
        #expect(z.seconds == 6 && z.durationS == 65)
        #expect(z.hitchCount == 2 && z.hitchSumMs == 1200 && z.longestHitchMs == 950)
        #expect(z.discarded == 7)
        // Lead from the three playing seconds without buffering: 4, 2, 3
        #expect(z.frameLeadS == DiagnosticsMetric(medium: 3, min: 2, max: 4, n: 3))
        #expect(z.networkMbit?.medium == 76.667 && z.networkMbit?.min == 60)
        // Demux only from seconds with at least 0.5 MB (loading at 10 MB/s counts, 0.2 MB/s does not)
        #expect(z.demuxMsPerMB?.n == 4 && z.demuxMsPerMB?.min == 10 && z.demuxMsPerMB?.max == 30)
        #expect(z.cpuPercent?.min == 40 && z.cpuPercent?.max == 70)
        #expect(z.positionStart == 0 && z.positionEnd == 4)
        let text = z.lines.joined(separator: "\n")
        #expect(text.contains("Hitches 2") && text.contains("fallback: HLS: -12927") && text.contains("Error: example"))

        let o = try folder().appendingPathComponent("Diagnostics/last-run.json")
        try DiagnosticsEvaluation.writeFile(z, after: o)
        let raw = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: o)) as? [String: Any])
        for k in ["result", "duration_s", "hitch_count", "hitch_sum_ms", "frame_lead_s", "demux_ms_per_mb", "demux_mb_s",
                  "network_mbit", "discarded", "cpu_percent", "method", "failure"] {
            #expect(raw[k] != nil, "key \(k) missing: \(raw.keys.sorted())")
        }
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        #expect(try d.decode(DiagnosticsSummary.self, from: Data(contentsOf: o)) == z)
    }

    @Test func startupHitchesSeparateAndInterimState() {
        var a = DiagnosticsEvaluation(kind: "play", titleId: "tit-1887")
        // As on the A10X (Blu-ray from 900 s): one long and eight short ones during startup
        a.hitchEnded(ms: 800, inWarmup: true)
        for _ in 0..<8 { a.hitchEnded(ms: 12.5, inWarmup: true) }
        a.hitchEnded(ms: 300)
        a.phase = "running"
        a.appState = "active"
        let z = a.result("running", beginning: Date(timeIntervalSince1970: 1_800_000_000), end: nil,
                           now: Date(timeIntervalSince1970: 1_800_000_042))
        #expect(z.startupHitchCount == 9 && z.startupHitchMs == 900 && z.longestHitchMs == 800)
        #expect(z.durationS == 42 && z.phase == "running" && z.updated == "2027-01-15T08:00:42Z")
        let text = z.lines.joined(separator: "\n")
        #expect(text.contains("of those during startup 9 (0.9 s)") && text.contains("Phase running"))
    }

    @Test func noMetricsNoKeyFigures() {
        var a = DiagnosticsEvaluation(kind: "play", titleId: "tit-1")
        a.systemSlept = true
        a.appStateAtStart = "background"
        a.failure = ["Start gescheitert"]
        let z = a.result("no_start", beginning: Date(), end: nil)
        #expect(z.frameLeadS == nil && z.discarded == nil && z.hitchCount == 0 && z.seconds == 0)
        #expect(z.lines.contains { $0.contains("System was asleep") })
    }
}

@Suite("Diagnostics launch arguments (Engine 53)")
struct DiagnosticsTaskTests {
    @Test func nothingWithoutDiagArguments() {
        #expect(DiagnosticsTask.off(["Cinevia", "-app.hls_disc_image", "NO", "-title", "x"]) == nil)
    }

    @Test func playbackWithEverything() throws {
        let a = try #require(DiagnosticsTask.off(["F", "-diag.play", "tit-7", "-diag.version", "dat-9", "-diag.from", "600",
                                                  "-diag.duration", "120", "-diag.log", "1", "-diag.frames", "15", "-app.hls_disc_image", "NO"]))
        #expect(a.title == "tit-7" && a.variant == "dat-9" && a.fromPoint == 600 && a.duration == 120 && a.proto && a.framesEvery == 15)
        #expect(a.kind == "play" && a.defects.isEmpty && !a.progress && a.waitFor == 20)
    }

    @Test func pageAndIssues() throws {
        let a = try #require(DiagnosticsTask.off(["F", "-diag.page", "library", "-diag.frames", "0.1", "-diag.duration", "0"]))
        #expect(a.kind == "page" && a.framesEvery == nil && a.duration == nil && !a.proto && a.defects.isEmpty)
        #expect(DiagnosticsTask.off(["F", "-diag.page", "title:tit-1"])?.defects.isEmpty == true)
        #expect(DiagnosticsTask.off(["F", "-diag.page", "basement"])?.defects.first?.contains("unknown page") == true)
        #expect(DiagnosticsTask.off(["F", "-diag.version", "dat-1"])?.defects == ["-diag.version without -diag.play"])
        #expect(DiagnosticsTask.off(["F", "-diag.log", "1"])?.kind == "protocol")
    }
}

@Suite("Measurement run companion audio (Engine 54)")
struct MeasurementRunCompanionAudioTests {
    @Test func stepsAndAwake() throws {
        let a = try #require(DiagnosticsTask.off(["App", "-diag.play", "tit-1888", "-diag.seek", "4000", "-diag.chapter", "12",
                                                  "-diag.step", "25", "-diag.awake", "30"]))
        #expect(a.scrubTo == 4000 && a.chapters == 12 && a.step == 25 && a.keepAwake == 30 && a.measureOffset)
        let b = try #require(DiagnosticsTask.off(["App", "-diag.play", "tit-1", "-diag.chapter", "0", "-diag.offset", "0"]))
        #expect(b.chapters == nil && b.keepAwake == 15 && b.step == 20 && !b.measureOffset)
        #expect(try #require(DiagnosticsTask.off(["App", "-diag.page", "start", "-diag.seek", "10"])).defects.count == 1)
        #expect(try #require(DiagnosticsTask.off(["App", "-diag.page", "start", "-diag.awake", "0"])).keepAwake == 0)
    }

    /// Offset per event: within target no error, over 20 ms or uncertain an error; audio from the same file does not count
    @Test func offsetInSummary() throws {
        var a = DiagnosticsEvaluation(kind: "play", titleId: "tit-1888")
        a.audioPath = "companion_audio_own"
        a.awakeMin = 15
        a.offset(DiagnosticsOffset(event: "start", measurement: .init(position: 900.04, offsetMs: 0.67, fitQuality: 0.99,
                                                                    method: "companion_audio_versus_original"),
                                  audioPath: "companion_audio_own", audioStartMs: 3.2))
        a.offset(DiagnosticsOffset(event: "seek", measurement: .init(position: 4000, offsetMs: -34.5, fitQuality: 0.97,
                                                                     method: "companion_audio_versus_original"), audioPath: "companion_audio_own"))
        a.offset(DiagnosticsOffset(event: "chapters", measurement: .init(position: 5000, offsetMs: 2, fitQuality: 0.1,
                                                                      method: "companion_audio_versus_original"), audioPath: "companion_audio_own"))
        a.offset(DiagnosticsOffset(event: "clip_switch", measurement: .init(position: 6000, method: "own_power"),
                                  audioPath: "dts_core_estimated"))
        let z = a.result("ok", beginning: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 120))
        #expect(z.offset?.map(\.inTarget) == [true, false, false, nil])
        #expect(z.offsetMaxMs == 34.5 && z.audioPath == "companion_audio_own" && z.awakeMin == 15)
        #expect(z.failure.count == 2 && z.failure[0].contains("seek") && z.failure[0].contains("-34.5 ms"))
        let json = String(decoding: try MeasurementRunLog.encoder.encode(z), as: UTF8.self)
        #expect(json.contains("\"audio_path\":\"companion_audio_own\"") && json.contains("\"offset_max_ms\":34.5")
                && json.contains("\"audio_start_ms\":3.2") && json.contains("\"in_target\":true"))
        #expect(z.lines.contains { $0.hasPrefix("Audio path companion_audio_own · offset max 34.5 ms") })
    }
}
