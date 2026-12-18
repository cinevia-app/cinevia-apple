import Foundation

// Diagnostics log for device tests without humans (task Engine 53): an agent acting for the owner launches the app via
// `devicectl device process launch` with launch arguments (`-diag.play`, `-diag.log 1`, …), lets it run and
// then fetches `Documents/Diagnostics` from the app container. This is the part without UI: JSON Lines file (header,
// metrics per second, events), cleanup down to a maximum number of files and the summary `last-run.json`.
// The app (DiagnosticsRun.swift, Debug and release test only) fills both.

/// Header line of a log: device, app, server, version
public struct DiagnosticsHeader: Codable, Sendable, Equatable {
    public struct MovieVersion: Codable, Sendable, Equatable {
        public var file: String?
        public var container: String?
        public var resolution: String?
        public var codec: String?
        public var profile: String?
        public var frameRate: Double?
        public var hdr: [String]?
        public var audio: [String]?
        public var duration: Double?
        public var bitrateMbit: Double?
        public init(file: String? = nil, container: String? = nil, resolution: String? = nil, codec: String? = nil,
                    profile: String? = nil, frameRate: Double? = nil, hdr: [String]? = nil, audio: [String]? = nil,
                    duration: Double? = nil, bitrateMbit: Double? = nil) {
            self.file = file; self.container = container; self.resolution = resolution; self.codec = codec
            self.profile = profile; self.frameRate = frameRate; self.hdr = hdr; self.audio = audio; self.duration = duration
            self.bitrateMbit = bitrateMbit
        }
    }

    public var device: String
    public var model: String
    public var system: String
    public var appVersion: String
    public var appBuild: String
    public var appCommit: String?
    public var configuration: String
    public var serverName: String?
    public var serverVersion: String?
    public var serverProtocol: String?
    public var titleId: String?
    public var title: String?
    public var variant: MovieVersion?
    public var hlsDiscImage: Bool
    public var arguments: [String]

    public init(device: String, model: String, system: String, appVersion: String, appBuild: String, appCommit: String?,
                configuration: String, serverName: String? = nil, serverVersion: String? = nil, serverProtocol: String? = nil,
                titleId: String? = nil, title: String? = nil, variant: MovieVersion? = nil, hlsDiscImage: Bool, arguments: [String]) {
        self.device = device; self.model = model; self.system = system; self.appVersion = appVersion
        self.appBuild = appBuild; self.appCommit = appCommit; self.configuration = configuration
        self.serverName = serverName; self.serverVersion = serverVersion; self.serverProtocol = serverProtocol
        self.titleId = titleId; self.title = title; self.variant = variant; self.hlsDiscImage = hlsDiscImage
        self.arguments = arguments
    }
}

/// An event of the run (start, hitch_start, fallback, error, end, …)
public struct DiagnosticsEvent: Codable, Sendable, Equatable {
    public var event: String
    public var text: String?
    public var position: Double?
    public var durationMs: Double?
    public init(_ event: String, text: String? = nil, position: Double? = nil, durationMs: Double? = nil) {
        self.event = event; self.text = text; self.position = position; self.durationMs = durationMs
    }
}

/// Writes a JSON Lines file: per line one object with `art` (the kind: header, metrics, event, summary), `t`
/// (seconds since the start of the run) and `uhr` (the clock time, ISO 8601). Every line goes straight into the file (no buffer): if the
/// app is terminated (`--terminate-existing`, crash), everything up to the last second is in it.
public final class MeasurementRunLog {
    public let file: URL
    private var handle: FileHandle?
    private let beginning: Date
    private let clock = ISO8601DateFormatter()
    public private(set) var lines = 0

    /// Creates `folder`, removes old logs down to `keep - 1` and opens `<name>.jsonl`.
    public init(folder: URL, name: String, keep: Int = 20, beginning: Date = Date()) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Self.cleanup(folder: folder, suffix: "jsonl", keep: max(keep - 1, 0))
        file = folder.appendingPathComponent(name).appendingPathExtension("jsonl")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        handle = try FileHandle(forWritingTo: file)
        self.beginning = beginning
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    deinit { try? handle?.close() }

    public func header(_ k: DiagnosticsHeader, now: Date = Date()) { writeFile("header", k, now: now) }
    /// Metrics with the same keys as the log line from Engine 52 (`PlaybackMetrics.line`)
    public func measuredValues(_ m: PlaybackMetrics, now: Date = Date()) { writeFile("metrics", m.fields, now: now) }
    public func event(_ e: DiagnosticsEvent, now: Date = Date()) { writeFile("event", e, now: now) }
    public func summary(_ z: DiagnosticsSummary, now: Date = Date()) { writeFile("summary", z, now: now) }

    /// Closes the file (nothing writes afterwards)
    public func closeNow() {
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
    }

    public var open: Bool { handle != nil }

    private func writeFile<T: Encodable>(_ kind: String, _ value: T, now: Date) {
        guard let handle, let json = try? Self.encoder.encode(value),
              var line = Self.line(kind: kind, json: json, t: now.timeIntervalSince(beginning), clock: clock.string(from: now))
        else { return }
        line.append(0x0A)
        do { try handle.write(contentsOf: line); lines += 1 } catch { closeNow() }
    }

    /// One line without line ending: art, t (0.1 s) and uhr first, then the fields of the value (JSON object) in snake_case.
    /// Assembled by hand instead of via JSONSerialization so numbers stay short (23.976 instead of 23.975999999999999).
    public static func line(kind: String, json: Data, t: Double, clock: String) -> Data? {
        guard json.first == UInt8(ascii: "{"), json.last == UInt8(ascii: "}") else { return nil }
        var d = Data("{\"kind\":\"\(kind)\",\"t\":\(String(format: "%.1f", t)),\"clock\":\"\(clock)\"".utf8)
        let rest = json.dropFirst()
        if rest.count > 1 { d.append(UInt8(ascii: ",")) }
        d.append(contentsOf: rest)
        return d
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return e
    }

    /// Keeps at most `keep` files with the extension in the folder; the names start with the timestamp, so the
    /// alphabetically first ones go. Returns the deleted names.
    @discardableResult
    public static func cleanup(folder: URL, suffix: String, keep: Int) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        let matching = names.filter { ($0 as NSString).pathExtension == suffix }.sorted()
        guard matching.count > keep else { return [] }
        let method = Array(matching.prefix(matching.count - keep))
        for n in method { try? fm.removeItem(at: folder.appendingPathComponent(n)) }
        return method
    }

    /// File name: `<yyyyMMdd-HHmmss>-<title>`, title reduced to letters, digits and `-` (at most 40 characters)
    public static func name(time: Date, title: String?) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyyMMdd-HHmmss"
        var s = f.string(from: time)
        let t = (title ?? "").unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? String($0) : "-" }
            .joined().split(separator: "-").joined(separator: "-")
        if !t.isEmpty { s += "-" + String(t.prefix(40)) }
        return s
    }
}

/// A field of a metrics line (number, integer, text or null)
public enum MeasurementField: Encodable, Sendable, Equatable {
    case number(Double), whole(Int), text(String), empty

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .number(let v): try c.encode(v)
        case .whole(let v): try c.encode(v)
        case .text(let v): try c.encode(v)
        case .empty: try c.encodeNil()
        }
    }
}

extension PlaybackMetrics {
    /// Fields for JSON with the keys of the log line (`line`); missing values as null
    public var fields: [String: MeasurementField] {
        func w(_ v: Double?, _ n: Double = 10) -> MeasurementField { v.map { $0.isFinite ? .number(($0 * n).rounded() / n) : .empty } ?? .empty }
        func i(_ v: Int?) -> MeasurementField { v.map { .whole($0) } ?? .empty }
        return [
            "pos": w(position), "state": .text(state), "network_requested_mbit": w(requestedMbit), "network_received_mbit": w(receivedMbit),
            "open": .whole(open), "open_mb": w(pendingMB), "requests": .whole(requests), "request_ms": w(requestMs, 1),
            "request_ms_max": w(requestMsMax, 1), "block_mb": w(blockMB), "ahead": .whole(aheadBlocks),
            "network_buffer_mb": w(networkBufferMB), "in_flight_mb": w(networkInFlightMB), "demux_ms_per_mb": w(demuxMsPerMB, 100),
            "demux_mb_s": w(demuxMBs, 100), "network_wait_ms": w(networkWaitMs, 1), "prepare_ms": w(prepareMs, 1),
            "full_ms": w(fullMs, 1), "starvation": .whole(frameStarvation), "frame_q": .whole(frameQueue), "audio_q": .whole(audioQueueDepth),
            "frame_lead_s": w(frameLead, 100), "audio_lead_s": w(audioLead, 100), "hitch": .whole(hitches),
            "hitch_ms": w(hitchMs, 1), "hitch_last_ms": w(lastHitchMs, 1), "buffering": .whole(wasBuffering ? 1 : 0),
            "discarded": i(discarded), "discarded_s": i(droppedLastSecond), "cpu_percent": w(cpu, 1), "cores": .whole(cores),
            "thermal": .text(thermal),
        ]
    }
}

/// Metric of a series of per-second values
public struct DiagnosticsMetric: Codable, Sendable, Equatable {
    public var medium: Double
    public var min: Double
    public var max: Double
    public var n: Int
}

/// Audio/video offset at an event of the run (task Engine 54, item 5)
public struct DiagnosticsOffset: Codable, Sendable, Equatable {
    /// start, seek, chapter, switch, fallback
    public var event: String
    public var position: Double
    /// Audio path at that point (`AudioPath`: companion_audio_own, companion_audio_hls, dts_core_estimated, same_file, hls, without)
    public var audioPath: String
    /// Measured offset (ms, positive = audio later than video): companion audio against the original track of the image
    public var offsetMs: Double?
    public var fitQuality: Double?
    public var method: String
    /// First audio packet against first visible frame after resuming (ms; timestamps sent to the renderers, with audio offset)
    public var audioStartMs: Double?
    /// Within target (|offset| <= 20 ms at fit quality >= 0.3); nil: not applicable (audio from the same file)
    public var inTarget: Bool?
    public var failure: String?

    public init(event: String, measurement m: AudioVideoOffsetMeasurement, audioPath: String, audioStartMs: Double? = nil) {
        self.event = event
        position = (m.position * 10).rounded() / 10
        self.audioPath = audioPath
        offsetMs = m.offsetMs
        fitQuality = m.fitQuality
        method = m.method
        self.audioStartMs = audioStartMs
        inTarget = m.inTarget
        failure = m.failure
    }
}

/// Contents of `last-run.json` (and last line of the log)
public struct DiagnosticsSummary: Codable, Sendable, Equatable {
    /// running (interim state, renewed every 5 s), ok, error, no_start, hung (main thread stuck, the watchdog wrote it),
    /// canceled (suspended by the system, app in the background)
    public var result: String
    /// Where the run currently is (start, server, active_wait, play, page, running, quit, home, done)
    public var phase: String?
    /// Time of this state (device clock) and app state at that time
    public var updated: String?
    public var appState: String?
    /// Only for a hung run: how long there was no sign of life from the main thread (s)
    public var mainThreadStillS: Double?
    public var kind: String
    public var titleId: String?
    public var fileId: String?
    public var page: String?
    public var beginning: String
    public var end: String?
    public var durationS: Double
    /// Last chosen path (eigene, hls) and why (negotiation); fallback from HLS to the own engine
    public var method: String?
    public var pathReason: String?
    public var negotiate: String?
    public var fallback: String?
    public var seconds: Int
    public var hitchCount: Int
    public var hitchSumMs: Double
    public var longestHitchMs: Double?
    /// Of those during startup (first 5 s after playback begins: buffer fills after the jump to the start position)
    public var startupHitchCount: Int
    public var startupHitchMs: Double
    public var frameLeadS: DiagnosticsMetric?
    public var audioLeadS: DiagnosticsMetric?
    public var demuxMsPerMB: DiagnosticsMetric?
    public var demuxMBs: DiagnosticsMetric?
    public var networkMbit: DiagnosticsMetric?
    public var discarded: Int?
    public var droppedPerS: DiagnosticsMetric?
    public var cpuPercent: DiagnosticsMetric?
    public var starvation: Int
    public var thermal: String?
    public var positionStart: Double?
    public var positionEnd: Double?
    /// App state at start (active, inactive, background) and whether the system was asleep (start failed)
    public var appStateAtStart: String?
    public var systemSlept: Bool?
    public var failure: [String]
    public var proto: String?
    public var images: Int?
    /// Last audio path (task Engine 54, `AudioPath`): companion_audio_own, companion_audio_hls, dts_core_estimated, same_file, hls, without
    public var audioPath: String?
    /// Audio/video offset per event (start, seek, chapter, clip change) and the largest magnitude
    public var offset: [DiagnosticsOffset]?
    public var offsetMaxMs: Double?
    /// Stays awake in the foreground this long after the run (minutes, -diag.awake)
    public var awakeMin: Double?

    enum CodingKeys: String, CodingKey {
        case result, phase, updated, appState, mainThreadStillS, startupHitchCount, startupHitchMs, kind, titleId, fileId, page, beginning, end, durationS, method, pathReason, negotiate, fallback, seconds
        case hitchCount, hitchSumMs, longestHitchMs, frameLeadS, audioLeadS
        case demuxMsPerMB = "demuxMsPerMb", demuxMBs = "demuxMbS", networkMbit, discarded, droppedPerS, cpuPercent
        case starvation, thermal, positionStart, positionEnd, appStateAtStart, systemSlept, failure, proto, images
        case audioPath, offset, offsetMaxMs, awakeMin
    }

    /// Readable lines for the host script and the log
    public var lines: [String] {
        func f(_ v: Double?, _ n: Int = 1) -> String { v.map { String(format: "%.\(n)f", $0) } ?? "-" }
        func k(_ x: DiagnosticsMetric?, _ n: Int = 1) -> String {
            x.map { "mean \(f($0.medium, n)) min \(f($0.min, n)) max \(f($0.max, n))" } ?? "-"
        }
        var z = ["Result \(result) · \(kind)\(titleId.map { " \($0)" } ?? "")\(fileId.map { " version \($0)" } ?? "")"
                 + "\(page.map { " page \($0)" } ?? "") · \(f(durationS, 0)) s"]
        if let method { z.append("Path \(method)\(pathReason.map { " (\($0))" } ?? "")\(fallback.map { " · fallback: \($0)" } ?? "")") }
        if kind == "play" {
            z.append("Hitches \(hitchCount) · total \(f(hitchSumMs / 1000)) s · longest \(f(longestHitchMs.map { $0 / 1000 })) s"
                     + " · of those during startup \(startupHitchCount) (\(f(startupHitchMs / 1000)) s)")
            z.append("Video lead s: \(k(frameLeadS, 2)) · audio s: \(k(audioLeadS, 2))")
            z.append("Demux ms/MB: \(k(demuxMsPerMB, 2)) · MB/s: \(k(demuxMBs, 2))")
            z.append("Network Mbit/s: \(k(networkMbit)) · empty (starvation) \(starvation)")
            z.append("Dropped \(discarded.map(String.init) ?? "-") · per s: \(k(droppedPerS)) · CPU %: \(k(cpuPercent, 0)) · \(thermal ?? "-")")
            if let audioPath {
                let v = (offset ?? []).map { v in
                    "\(v.event)@\(f(v.position, 0)) " + (v.offsetMs.map { "\(f($0, 1)) ms" } ?? v.method)
                        + (v.inTarget == false ? " (!)" : "")
                }
                z.append("Audio path \(audioPath) · offset max \(f(offsetMaxMs, 1)) ms" + (v.isEmpty ? "" : " · " + v.joined(separator: ", ")))
            }
        }
        if let w = awakeMin, w > 0 { z.append("Afterwards \(f(w, 0)) min awake in the foreground") }
        if result == "running" || result == "attached" || result == "canceled" {
            z.append("Phase \(phase ?? "-") · as of \(updated ?? "-") · App \(appState ?? "-")"
                     + (mainThreadStillS.map { " · main thread stuck for \(f($0, 0)) s" } ?? ""))
        }
        if systemSlept == true { z.append("System was asleep at start (app state \(appStateAtStart ?? "-"))") }
        for e in failure { z.append("Error: \(e)") }
        return z
    }
}

/// Collects metrics and events of a run for the summary
public struct DiagnosticsEvaluation: Sendable {
    public var kind: String
    public var titleId: String?
    public var fileId: String?
    public var page: String?
    public var method: String?
    public var pathReason: String?
    public var negotiate: String?
    public var fallback: String?
    public var appStateAtStart: String?
    public var systemSlept: Bool?
    public var failure: [String] = []
    public var proto: String?
    public var images: Int?
    public var phase: String?
    public var appState: String?
    public var audioPath: String?
    public var awakeMin: Double?
    public private(set) var offset: [DiagnosticsOffset] = []
    public private(set) var seconds = 0
    private var startupHitches = 0
    private var startupHitchMs = 0.0

    private var frameLead: [Double] = []
    private var audioLead: [Double] = []
    private var demux: [Double] = []
    private var demuxRate: [Double] = []
    private var network: [Double] = []
    private var droppedSeconds: [Double] = []
    private var cpu: [Double] = []
    private var starvation = 0
    private var thermal: String?
    private var positionStart: Double?
    private var positionEnd: Double?
    /// Engine counters run per opened file; after reopening (fallback, location change) they start at 0
    private var hitches = RunningCounter()
    private var hitchMs = RunningCounter()
    private var discarded = RunningCounter()
    private var longestHitch: Double?

    public init(kind: String, titleId: String? = nil, fileId: String? = nil, page: String? = nil) {
        self.kind = kind; self.titleId = titleId; self.fileId = fileId; self.page = page
    }

    struct RunningCounter: Sendable {
        var last: Double?
        var sum = 0.0
        /// Running counter: the increase counts; if it drops (new file), the new value counts in full
        mutating func new(_ w: Double) {
            if let l = last { sum += w >= l ? w - l : w } else { sum += w }
            last = w
        }
    }

    public mutating func measuredValues(_ m: PlaybackMetrics) {
        seconds += 1
        if positionStart == nil { positionStart = m.position }
        positionEnd = m.position
        // Only during playback: while loading and during a hitch, lead and network are not metrics of the run
        let playing = m.state.hasSuffix("playing") && !m.wasBuffering
        if playing {
            if let v = m.frameLead, v.isFinite { frameLead.append(v) }
            if let v = m.audioLead, v.isFinite { audioLead.append(v) }
            network.append(m.receivedMbit)
            if let c = m.cpu { cpu.append(c) }
            if let v = m.droppedLastSecond { droppedSeconds.append(Double(v)) }
        }
        // Demux compute time only from seconds with enough data (otherwise ms/MB fluctuates a lot)
        if let d = m.demuxMsPerMB, m.demuxMBs >= 0.5 { demux.append(d); demuxRate.append(m.demuxMBs) }
        starvation += m.frameStarvation
        thermal = m.thermal
        hitches.new(Double(m.hitches))
        hitchMs.new(m.hitchMs)
        if let v = m.discarded { discarded.new(Double(v)) }
        if let l = m.lastHitchMs { longestHitch = Swift.max(longestHitch ?? 0, l) }
    }

    /// Hitch with duration from the events (more precise than the per-second tick)
    public mutating func hitchEnded(ms: Double, inWarmup: Bool = false) {
        longestHitch = Swift.max(longestHitch ?? 0, ms)
        if inWarmup { startupHitches += 1; startupHitchMs += ms }
    }

    /// Offset of an event; outside the target (> 20 ms or not measurable with companion audio) an error of the run
    public mutating func offset(_ v: DiagnosticsOffset) {
        offset.append(v)
        if v.inTarget == false {
            let was = v.offsetMs.map { String(format: "%.1f ms", $0) + (v.fitQuality.map { String(format: ", fit quality %.2f", $0) } ?? "") }
                ?? (v.failure ?? v.method)
            failure.append("Audio/video offset at \(v.event) (\(String(format: "%.1f", v.position)) s): \(was) (target <= \(Int(AudioVideoOffsetMeasurement.limitMs)) ms)")
        }
    }

    /// Startup: up to 5 s after first playing, a hitch counts as filling the buffer, not as a dropout in the movie
    public static let startupS = 5.0

    public static func metric(_ w: [Double]) -> DiagnosticsMetric? {
        guard let mi = w.min(), let ma = w.max() else { return nil }
        func r(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
        return DiagnosticsMetric(medium: r(w.reduce(0, +) / Double(w.count)), min: r(mi), max: r(ma), n: w.count)
    }

    public func result(_ e: String, beginning: Date, end: Date?, now: Date = Date()) -> DiagnosticsSummary {
        let clock = ISO8601DateFormatter()
        return DiagnosticsSummary(
            result: e, phase: phase, updated: clock.string(from: now), appState: appState, mainThreadStillS: nil, kind: kind, titleId: titleId, fileId: fileId, page: page, beginning: clock.string(from: beginning),
            end: end.map(clock.string(from:)), durationS: ((end ?? now).timeIntervalSince(beginning) * 10).rounded() / 10,
            method: method, pathReason: pathReason, negotiate: negotiate, fallback: fallback, seconds: seconds,
            hitchCount: Int(hitches.sum), hitchSumMs: hitchMs.sum.rounded(), longestHitchMs: longestHitch?.rounded(), startupHitchCount: startupHitches, startupHitchMs: startupHitchMs.rounded(),
            frameLeadS: Self.metric(frameLead), audioLeadS: Self.metric(audioLead),
            demuxMsPerMB: Self.metric(demux), demuxMBs: Self.metric(demuxRate), networkMbit: Self.metric(network),
            discarded: discarded.last == nil ? nil : Int(discarded.sum), droppedPerS: Self.metric(droppedSeconds),
            cpuPercent: Self.metric(cpu), starvation: starvation, thermal: thermal, positionStart: positionStart,
            positionEnd: positionEnd, appStateAtStart: appStateAtStart, systemSlept: systemSlept, failure: failure,
            proto: proto, images: images, audioPath: audioPath, offset: offset.isEmpty ? nil : offset,
            offsetMaxMs: offset.compactMap { $0.offsetMs.map(abs) }.max(), awakeMin: awakeMin)
    }

    /// Writes `last-run.json` (atomically, readably indented)
    public static func writeFile(_ z: DiagnosticsSummary, after url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = MeasurementRunLog.encoder
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(z).write(to: url, options: .atomic)
    }
}

/// Launch arguments of a measurement run (device test guide in docs, section 2a). nil without a `-diag.` argument.
public struct DiagnosticsTask: Sendable, Equatable {
    /// `-diag.play <title_id>`, `-diag.version <file_id>`, `-diag.from <s>` (start position), `-diag.duration <s>`
    public var title: String?
    public var variant: String?
    public var fromPoint: Double?
    public var duration: Double?
    /// `-diag.page start|movies|series|library|search|settings|title:<id>`
    public var page: String?
    /// `-diag.log 1`: JSON Lines and summary (without: only `last-run.json`)
    public var proto: Bool
    /// `-diag.frames <s>`: an image of the app UI every s seconds
    public var framesEvery: Double?
    /// `-diag.progress 1`: report playback progress to the server after all (default: no)
    public var progress: Bool
    /// `-diag.wait <s>`: wait this long for an active app state (default 20; after that the system soon suspends an app in the background)
    public var waitFor: Double
    /// `-diag.seek <s>`: after `step` seconds of playback jump to this position once (task Engine 54)
    public var scrubTo: Double?
    /// `-diag.chapter <n>`: then (again after `step` seconds) to the start of chapter n (from 1)
    public var chapters: Int?
    /// `-diag.step <s>`: interval between the seek and chapter steps (default 20)
    public var step: Double = 20
    /// `-diag.awake <min>`: stay in the foreground this long after the run and prevent screen saver/sleep
    /// (default 15; 0 = off). Against falling asleep between two runs (office Apple TV 12.12.2026, second run no_start)
    public var keepAwake: Double = 15
    /// `-diag.offset 0`: do not measure audio/video offset (default: measure when companion audio plays)
    public var measureOffset = true

    public static let pages = ["start", "movies", "series", "library", "search", "settings"]
    /// Page run without -diag.duration: images and view for this long, then summary
    public static let pageDuration = 10.0

    public var kind: String { title != nil ? "play" : page != nil ? "page" : "protocol" }

    public static func off(_ arguments: [String]) -> DiagnosticsTask? {
        guard arguments.contains(where: { $0.hasPrefix("-diag.") }) else { return nil }
        func value(_ n: String) -> String? {
            guard let i = arguments.lastIndex(of: n), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        func number(_ n: String) -> Double? { value(n).flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) }.flatMap { $0 >= 0 && $0.isFinite ? $0 : nil } }
        func on(_ n: String) -> Bool { value(n).map { ["1", "yes", "YES", "on", "an", "true"].contains($0) } ?? false }
        return DiagnosticsTask(title: value("-diag.play"), variant: value("-diag.version"), fromPoint: number("-diag.from"),
                               duration: number("-diag.duration").flatMap { $0 > 0 ? $0 : nil }, page: value("-diag.page"),
                               proto: on("-diag.log"),
                               framesEvery: number("-diag.frames").flatMap { $0 >= 0.5 ? $0 : nil }, progress: on("-diag.progress"),
                               waitFor: number("-diag.wait") ?? 20, scrubTo: number("-diag.seek"),
                               chapters: number("-diag.chapter").map { Int($0) }.flatMap { $0 >= 1 ? $0 : nil },
                               step: number("-diag.step").flatMap { $0 >= 3 ? $0 : nil } ?? 20,
                               keepAwake: number("-diag.awake") ?? 15, measureOffset: value("-diag.offset") != "0")
    }

    /// Errors in the task (unknown page, version without title), empty = good
    public var defects: [String] {
        var m: [String] = []
        if let s = page, !Self.pages.contains(s), !s.hasPrefix("title:") {
            m.append("unknown page \(s) (\(Self.pages.joined(separator: ", ")), title:<id>)")
        }
        if variant != nil, title == nil { m.append("-diag.version without -diag.play") }
        if scrubTo != nil || chapters != nil, title == nil { m.append("-diag.seek/-diag.chapter without -diag.play") }
        return m
    }
}
