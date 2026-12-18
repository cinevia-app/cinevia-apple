import CineviaProtocol
import Foundation

/// Imitates the app without engine and user interface: for tests, the golden file and the probe service
/// (`control-tool service`). Behaves like the app, only with made-up time.
@MainActor
public final class AppMock: AppControl {
    public var status: PlaybackStatus = .empty
    public var position: Double = 0
    public var duration: Double = 0
    public var address: String?
    public var audio: Int? = nil
    public var subtitles: Int?
    public var volume: Double = 1
    public var display = "selection"
    public var revealed: [String] = []
    public var focus: String?
    public var field = ""
    public var queue: [String] = []
    public var last: [String] = []
    public var autoplay = true
    public var server: ServerEntry?

    public init() {}

    public func device() -> Device {
        Device(id: "app-test", name: "Test device", kind: .computer, platform: "macos", connected: true, controllable: true,
               capabilities: Capabilities(container: ["mkv", "m2ts"], video: ["hevc", "h264"], audio: ["ac3", "eac3", "aac"]),
               state: state())
    }

    public func state() -> PlaybackState {
        PlaybackState(status: status, position: address == nil ? nil : position, duration: address == nil ? nil : duration,
                          audioTrack: audio, subtitleTrack: subtitles, volume: volume, time: TimeFormat.text(Date()))
    }

    public func tracks() -> [TrackInfo] {
        guard address != nil else { return [] }
        return [TrackInfo(number: 1, kind: "video", codec: "HEVC", language: "und", standard: true, playable: true, selected: true, details: "3840x2160"),
                TrackInfo(number: 2, kind: "audio", codec: "E-AC-3", language: "deu", standard: true, playable: true, selected: audio == 2, details: "5.1"),
                TrackInfo(number: 3, kind: "audio", codec: "AC-3", language: "eng", standard: false, playable: true, selected: audio == 3, details: "5.1"),
                TrackInfo(number: 4, kind: "audio", codec: "DTS", language: "fre", standard: false, playable: true, selected: audio == 4, details: "5.1 core"),
                TrackInfo(number: 5, kind: "audio", codec: "TrueHD", language: "jpn", standard: false, playable: false, selected: false,
                     details: "not playable, no AC-3 core"),
                TrackInfo(number: 6, kind: "subtitles", codec: "SRT", language: "ger", standard: false, playable: true, selected: subtitles == 6, details: "Text"),
                TrackInfo(number: 7, kind: "subtitles", codec: "PGS", language: "eng", standard: false, playable: false, selected: false,
                     details: "Image subtitles: display follows"),
                TrackInfo(number: 10001, kind: "subtitles", codec: "SRT", language: "eng", name: "Example (2024).en.sdh.srt", standard: false,
                     playable: true, selected: subtitles == 10001, details: "File (SRT, server) · SDH", source: "file",
                     forced: false, sdh: true, file: "Example (2024).en.sdh.srt"),
                TrackInfo(number: 10002, kind: "subtitles", codec: "SRT", language: "ger", name: "Example (2024).de.forced.srt", standard: false,
                     playable: true, selected: subtitles == 10002, details: "File (SRT, server) · forced", source: "file",
                     forced: true, sdh: false, file: "Example (2024).de.forced.srt"),
                TrackInfo(number: 10003, kind: "subtitles", codec: "WEBVTT", language: "eng", name: "Example (2024).en.ocr.vtt", standard: false,
                     playable: true, selected: subtitles == 10003, details: "File (WEBVTT, server) · recognized", source: "file",
                     forced: false, sdh: false, file: "Example (2024).en.ocr.vtt", detected: true)]
    }

    public func chapters() -> [ChapterInfo] {
        guard address != nil else { return [] }
        return [ChapterInfo(number: 1, title: "Beginning", start: 0, end: 600), ChapterInfo(number: 2, title: "Middle", start: 600, end: 1200),
                ChapterInfo(number: 3, title: "End", start: 1200, end: duration)]
    }

    public func ownAudioPath() -> String? { nil }

    public func diagnosis() async -> JSONValue {
        ["state": .text(status.rawValue), "time": .number(position), "rate": .number(status == .playing ? 1 : 0), "duration": .number(duration)]
    }

    public func start(_ a: PlaybackRequest) async throws -> PlaybackState {
        switch a.source {
        case .address(let s): address = s
        case .title(let id, _):
            guard server?.paired == true else { throw ControlError("no_server", "No paired server; first connect_server and pair_server.") }
            address = "title:" + id
        case .playlist(let l):
            address = l.first
            queue = Array(l.dropFirst())
        }
        if let s = address { last.removeAll { $0 == s }; last.insert(s, at: 0) }
        duration = 1800
        position = a.position ?? 0
        audio = a.audioTrack ?? a.audioLanguage.flatMap { sp in
            tracks().first { $0.kind == "audio" && $0.playable && Language.equal($0.language, sp) }?.number
        } ?? 2
        subtitles = nil
        status = a.autoplay ? .playing : .paused
        display = "playback"
        return state()
    }

    public func control(_ b: ControlCommand) async throws -> PlaybackState {
        guard address != nil || b.command == .stop else { throw ControlError("nothing_playing", "Nothing is playing.", status: 409) }
        switch b.command {
        case .pause: status = .paused
        case .next: status = .playing
        case .stop:
            address = nil
            status = .empty
            display = "selection"
        case .jump:
            guard let p = b.position else { throw ControlError("invalid_request", "jump needs position.", status: 400) }
            position = min(max(0, p), duration)
        case .relative:
            guard let s = b.seconds else { throw ControlError("invalid_request", "relative needs seconds.", status: 400) }
            position = min(max(0, position + s), duration)
        case .chapters:
            guard let k = b.chapters, let c = chapters().first(where: { $0.number == k }) else {
                throw ControlError("invalid_request", "Chapter does not exist.", status: 400)
            }
            position = c.start
        case .audioTrack:
            guard let s = b.track, tracks().contains(where: { $0.number == s && $0.kind == "audio" }) else {
                throw ControlError("invalid_request", "Audio track does not exist.", status: 400)
            }
            audio = s
        case .subtitles: subtitles = b.track
        case .volume:
            guard let w = b.value else { throw ControlError("invalid_request", "volume needs value.", status: 400) }
            volume = w
        default: throw ControlError("unknown", "Command \(b.command.rawValue) unknown.", status: 400)
        }
        return state()
    }

    public var rate: Double = 1

    public func setSpeed(_ r: Double) async throws -> PlaybackState {
        rate = min(max(r, 0.5), 2)
        return state()
    }

    public func speed() -> Double { rate }

    public var smoothingMode = "automatic"
    /// Like a device without highQuality (tvOS).
    public var smoothingAvailable = ["off", "lowLatency"]

    public func smoothing() -> SmoothingState {
        // Automatic mode of the mock: like an Apple TV whose probe allows lowLatency
        let selected = smoothingMode == "automatic" ? "lowLatency" : smoothingMode
        return SmoothingState(mode: smoothingMode, active: address == nil ? "off" : selected,
                               problem: address == nil && selected != "off" ? "nothing open" : nil, available: smoothingAvailable,
                               selected: address == nil ? nil : selected, automatic: smoothingMode == "automatic",
                               reason: smoothingMode == "automatic" ? "Mock: lowLatency 1080p" : "fixed choice",
                               isIdle: false, isProbeRunning: false, probeDevice: "Mock", probeSystem: "-",
                               probe: [.init(mode: "lowLatency", resolutionClass: "1080p", isRunnable: true, ms: 20, msRunning: nil,
                                             realTime: true, tenBit: false, reason: nil)],
                               stream: .init(lowPowerMode: false, batteryPercent: nil, onPower: nil, reason: nil, isIdle: false),
                               powerSaving: .init(display: nil, thermal: "nominal", reasons: [], isIdle: false))
    }

    public func setSmoothing(_ mode: String) async throws -> SmoothingState {
        guard mode == "automatic" || smoothingAvailable.contains(mode) else {
            throw ControlError("not_supported", "Smoothing \(WireValues.out(mode, WireValues.smoothingMode)) is not available on this device (\(smoothingAvailable.map { WireValues.out($0, WireValues.smoothingMode) }.joined(separator: ", "))).")
        }
        smoothingMode = mode
        return smoothing()
    }

    /// A/B comparison of the mock: toggle while something is open
    public var smoothingComparisonOff = false
    public var smoothingToggles = 0

    public func toggleSmoothing() async throws -> SmoothingComparisonState {
        guard address != nil else { throw ControlError("nothing_playing", "Nothing is playing.", status: 409) }
        smoothingComparisonOff.toggle()
        smoothingToggles += 1
        let off = smoothingComparisonOff
        return SmoothingComparisonState(off: off, mode: "lowLatency", workingSize: nil, processorMs: 20, processorMsMean: 20,
                                        outputFramesPerS: 59.94, sourceFramesS: 23.976, isIdle: false, problem: nil,
                                        switchCount: smoothingToggles,
                                        overlay: off ? "Intermediate frames OFF (comparison) · source 23.976/s"
                                            : "Intermediate frames ON · lowLatency · full size · 20 ms per pair · 59.94/s")
    }

    public func waitQueue() -> [String] { queue }

    /// Library of the mock (like a paired server).
    public var titleList: [(id: String, title: String, year: Int)] = [("tit-1", "Alien Covenant", 2017), ("tit-2", "Amélie", 2001),
                                                                      ("tit-3", "Arrival", 2016)]
    /// Navigation path below the start screen: "library", "title:<id>", "server".
    public var path: [String] = []
    public var searchText = ""
    public var selection: String?

    var visibleTitles: [(id: String, title: String, year: Int)] {
        titleList.filter { searchText.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText) }
    }

    public func viewNode() -> ViewState {
        var e: [ViewState.Element] = []
        var b = display
        var title: String?
        if display == "selection", let up = path.last {
            if up == "library" {
                b = "library"
                title = "Library"
                e.append(.init(id: "search", kind: "text_field", text: searchText))
                for t in visibleTitles { e.append(.init(id: "title:\(t.id)", kind: "entry", text: t.title, details: String(t.year))) }
            } else if up.hasPrefix("title:") {
                b = "title"
                let id = String(up.dropFirst(6))
                title = titleList.first { $0.id == id }?.title ?? id
                e.append(.init(id: "play:dat-\(id)", kind: "button", text: "Play"))
            } else {
                b = "server"
                title = "Server"
            }
            e.insert(.init(id: "back", kind: "button", text: "Back"), at: 0)
        } else if display == "selection" {
            e.append(.init(id: "library", kind: "entry", text: server?.paired == true ? "Library" : "Connect Server …"))
            e.append(.init(id: "address", kind: "text_field", text: field))
            e.append(.init(id: "play", kind: "button", text: "Play", active: !field.isEmpty))
            for (i, z) in last.enumerated() { e.append(.init(id: "recent:\(i)", kind: "entry", text: z)) }
        } else if display == "playback" {
            e.append(.init(id: "back", kind: "button", text: "Back"))
            e.append(.init(id: "play_pause", kind: "button", text: status == .playing ? "Pause" : "Play"))
        }
        return ViewState(display: b, revealed: revealed, focus: focus, elements: e, width: 1280, height: 800, title: title,
                       path: [display] + (display == "selection" ? path : []), selection: selection,
                       search: b == "library" ? searchText : nil, more: b == "library" ? false : nil)
    }

    public var parentalLevel: Int?
    public var parentalPin: String?
    public func ageRating() async -> JSONValue {
        ["level": parentalLevel.map { .whole($0) } ?? .null, "show_without_fsk": false, "pin_set": .bool(parentalPin != nil)]
    }

    public func setAgeRating(_ w: JSONValue) async throws -> JSONValue {
        if let p = parentalPin, w["pin"]?.text != p { throw ControlError("wrong_pin", "Wrong PIN.", status: 403) }
        if w["off"]?.bool == true { parentalLevel = nil; parentalPin = nil; return await ageRating() }
        if let n = w["new_pin"]?.text { parentalPin = n }
        if let s = w["level"]?.whole {
            guard parentalPin != nil else { throw ControlError("pin_required", "Set a PIN first.", status: 400) }
            parentalLevel = s
        }
        return await ageRating()
    }

    public func unlockTitle(_ title: String, pin: String) throws -> JSONValue {
        guard pin == parentalPin else { throw ControlError("wrong_pin", "Wrong PIN.", status: 403) }
        return ["level": parentalLevel.map { .whole($0) } ?? .null, "show_without_fsk": false, "pin_set": true, "unlocked": [.text(title)]]
    }

    /// Profiles of the mock: none (server without /profile)
    public func profile() async -> JSONValue {
        ["snapshot": "not_supported", "profile": [], "active": .null, "card": .bool(false), "selected": .bool(false)]
    }

    /// Mock: two angles while something is open
    public var angle = 1
    public func selectAngle(_ w: Int?) async throws -> JSONValue {
        guard address != nil else { throw ControlError("nothing_playing", "Nothing is playing.", status: 409) }
        if let w {
            guard (1...2).contains(w) else { throw ControlError("invalid_request", "Angle \(w) does not exist (1 to 2).", status: 400) }
            angle = w
        }
        return ["angle": .whole(angle), "angle_count": .whole(2), "error": .null]
    }

    public func pressKey(_ key: String) async throws -> JSONValue {
        guard address != nil else { throw ControlError("nothing_playing", "Nothing is playing.", status: 409) }
        guard ["space", "left", "right", "up", "down", "f", "escape", "s", "a", "i"].contains(key) else {
            throw ControlError("invalid_request", "Key \(WireValues.out(key, WireValues.key)) does not exist.", status: 400)
        }
        return ["key": .text(key), "effect": .text("mock")]
    }

    public func selectProfile(_ id: String?, pin: String?, map: Bool) async throws -> JSONValue {
        throw ControlError("no_profiles", "The server has no profiles.", status: 409)
    }

    /// Jobs of the mock: none; creating needs a server
    public func jobs(title: String?) async throws -> JSONValue {
        ["snapshot": .text(server?.paired == true ? "present" : "unknown"), "items": [], "convert": .null]
    }

    public func createJobOn(title: String, file: String?) async throws -> JSONValue {
        throw ControlError("no_server", "No paired server.", status: 409)
    }

    public func createDetectTask(file: String, track: Int, language: String?) async throws -> JSONValue {
        throw ControlError("no_server", "No paired server.", status: 409)
    }

    public func createTasks(title: [String]?, series: String?, season: Int?) async throws -> JSONValue {
        throw ControlError("no_server", "No paired server.", status: 409)
    }

    /// The mock plays everything (like the Mac): nothing to transcode
    public func pendingTranscodes() async throws -> JSONValue {
        ["count": 0, "titles": []]
    }

    public func enqueueDVDs(probe: Bool) async throws -> JSONValue {
        throw ControlError("no_server", "No paired server.", status: 409)
    }

    public func retryTask(_ id: String) async throws -> JSONValue {
        throw ControlError("no_server", "No paired server.", status: 409)
    }

    /// Server of the mock: calm, backup at 03:30
    public func serverStatus() async throws -> JSONValue {
        ["snapshot": "present", "name": "Library", "version": "0.2.0", "software": "cinevia-server", "protocol": "1.0.0-draft.1",
         "traffic_light": "calm", "traffic_light_reason": .null, "last": "Load 0,42 / 0,61 / 0,58 · 4 cores", "app_version": "0.2.0",
         "backup": ["snapshot": "present", "daily": "03:30", "last": .null, "may_change": true]]
    }

    /// Mock: channel off, nothing offered (like the example server)
    public func serverUpdate(now: Bool) async throws -> JSONValue {
        .object(["snapshot": .text("present"), "version": .text("0.3.0"), "channel": .null, "state": .text("none"), "mode": .text("manual"),
                 "may_install": .bool(true), "available_according_to_server": .null, "tracked": .bool(false), "restart_waiting": .bool(false)])
    }

    public func installServerUpdate(version: String, despiteStream: Bool) async throws -> JSONValue {
        throw ControlError("no_update", "The server offers no newer version (state none).", status: 409)
    }

    /// Channel like the app: nothing built in, fingerprint settable per device; the example server has no channel
    private var channelFingerprint: String?

    public func updateChannel() async -> JSONValue {
        ["default": .null,
         "fingerprint": channelFingerprint.map(JSONValue.text) ?? .null,
         "fingerprint_source": .text(channelFingerprint == nil ? "missing" : "set"),
         "fingerprint_fixed": .null,
         "snapshot": "present", "server_channel": .null, "server_channel_project": .null, "channel_is_default": false, "channel_trust": .null]
    }

    public func setUpdateChannel(fingerprint: String?, reset: Bool, confirmOnServer: Bool) async throws -> JSONValue {
        if reset { channelFingerprint = nil }
        if let f = fingerprint {
            guard Data(base64Encoded: f)?.count == 32 else {
                throw ControlError("invalid_request", "fingerprint: SPKI SHA-256 as Base64 (44 characters).", status: 400)
            }
            channelFingerprint = f
        }
        if confirmOnServer {
            throw ControlError("no_update", "The server has no update channel.", status: 409)
        }
        return await updateChannel()
    }

    public func setBackup(_ time: String?) async throws -> JSONValue {
        if let u = time, u.count != 5 || u.dropFirst(2).first != ":" {
            throw ControlError("invalid_request", "Time HH:MM, e.g. 03:30", status: 400)
        }
        return ["snapshot": "present", "daily": time.map(JSONValue.text) ?? .null, "last": .null, "may_change": true]
    }

    /// One source with an orphaned sidecar
    public func sources(preview: Bool) async throws -> JSONValue {
        var q: [String: JSONValue] = ["id": "qu-1", "name": "RAID", "kind": "local", "reachable": true, "files": 512,
                                     "orphaned_sidecars": 1, "text": "reachable · 512 files"]
        if preview { q["cleanup"] = ["probe": true, "target": ".orphaned", "moved": ["Alt.iso"], "title_removed": [], "remains": []] }
        return ["snapshot": "present", "may_cleanup": true, "items": [.object(q)]]
    }

    /// Two findings: one with a candidate (move), one sidecar without a title
    public func getSourceFindings(_ source: String) async throws -> JSONValue {
        guard source == "qu-1" else { throw ControlError("not_found", "Source \(source) unknown.", status: 404) }
        return ["source_id": "qu-1", "snapshot": "present", "read_at": "2026-11-11T08:00:00Z", "disc_image_missing": 1, "sidecar_orphaned": 1,
                "titles_in_catalog": 1, "with_candidate": 1, "suggestions": ["move": 1, "sidecar_orphan": 1],
                "text": "1 file missing · 1 sidecar without a title · 1 title in the catalog affected · 1 with a candidate",
                "findings": [["path": "Alt.iso", "reason": "sidecar_orphaned", "title": [], "candidates": 0, "suggestion": "sidecar_orphan",
                             "suggestion_code": "finding_sidecar_orphan", "suggestion_text": "Sidecar to .orphaned (cleanup)"],
                            ["path": "Movies/Example.mkv", "reason": "disc_image_missing",
                             "title": [["id": "tit-48", "title": "Example", "in_catalog": true]], "candidates": 1,
                             "candidate": ["source_id": "qu-1", "path": "New/Example.mkv", "matches": "name_and_size"],
                             "suggestion": "move", "suggestion_code": "finding_move",
                             "suggestion_text": "qu-1:New/Example.mkv has the name and size of the missing file: move it back to Movies/Example.mkv"]]]
    }

    /// Connected, one earlier interruption of 12 s
    public func connection(check: Bool) async throws -> JSONValue {
        ["state": "connected", "last_error": .null, "since": .null, "next_attempt": .null, "next_attempt_in": .null,
         "attempts": 3, "interruptions": 1, "intervals": [2, 4, 8, 16, 32, 60], "return": "2026-11-10T08:00:12Z",
         "last_duration": 12.0, "rejected": 0, "progress_pending": 0, "server": "http://127.0.0.1:8799"]
    }

    /// One moved disc image (as on the Pi: disc_image_missing)
    public func notAvailable() async throws -> JSONValue {
        ["snapshot": "present", "count": 1, "filter": true, "further": false, "per_reason": ["disc_image_missing": 1],
         "items": [["title_id": "tit-48", "title": "Example S01E13", "reason": "disc_image_missing",
                        "text": "Disc image is gone, progress is kept"]]]
    }

    /// Empty queue (the mock has no transcoder)
    public func jobsOverview() async throws -> JSONValue {
        ["count": [:], "video": [:], "started_today": 0, "movie_seconds": 0, "used": 0, "lines": [], "text": "0 waiting"]
    }

    /// Server default (no window, no limits)
    public func transcoderSettings() async throws -> JSONValue {
        ["conversion_order": "continue_watching", "conversion_night_window": .null, "conversion_concurrent": .null,
         "conversion_per_day": .null, "origin": ["conversion_order": "standard"]]
    }

    public func setTranscoderSettings(_ change: [String: JSONValue]) async throws -> JSONValue {
        throw ControlError("no_server", "No paired server.", status: 409)
    }

    public func cancelTask(_ id: String) async throws -> JSONValue {
        throw ControlError("not_found", "Job \(id) does not exist.", status: 404)
    }

    /// Watchlist of the mock (nil: server without watchlist)
    public var watchlisted: [String]? = []
    public func watchlist() async throws -> JSONValue {
        let g = server?.paired == true ? watchlisted : nil
        return ["available": .bool(g != nil), "snapshot": .text(g == nil ? "not_present" : "present"),
                "items": .list((g ?? []).map { ["title_id": .text($0), "title": .text($0)] }), "hidden": 0, "message": .null]
    }

    public func nextEpisode() async -> JSONValue {
        ["on": .bool(true), "title_id": .null, "reason": .null, "candidate": .null, "card": .null, "canceled": .bool(false), "wait_time_s": .whole(10)]
    }

    public func controlNextEpisode(_ action: String) async throws -> JSONValue {
        guard ["now", "cancel"].contains(action) else { throw ControlError("invalid_request", "action: now or cancel.", status: 400) }
        throw ControlError("no_card", "No \"Next episode\" card open.", status: 409)
    }

    public func setWatchlist(_ title: String, _ on: Bool) async throws -> JSONValue {
        guard server?.paired == true else { throw ControlError("no_server", "No paired server.", status: 409) }
        guard var g = watchlisted else { throw ControlError("no_watchlist", "The server has no watchlist.", status: 409) }
        g.removeAll { $0 == title }
        if on { g.insert(title, at: 0) }
        watchlisted = g
        return try await watchlist()
    }

    /// Matchings of the mock (change_matching): per title the fields set last
    public var matchings: [String: [String: JSONValue]] = [:]

    public func changeMatching(_ title: String, _ fields: [String: JSONValue]) async throws -> JSONValue {
        guard server?.paired == true else { throw ControlError("no_server", "No paired server.", status: 409) }
        guard let t = fields["title"]?.text, !t.isEmpty else { throw ControlError("invalid_request", "Please enter a title.", status: 400) }
        matchings[title] = fields
        return .object(["title_id": .text(title), "status": .text("suggestion"), "message": .text("Search term \(t) set (suggestion)"),
                        "undo_available": .bool(true), "identity": .object(["title": .text(t)])])
    }

    /// Setup notices of the mock: matching off (as in the tvOS simulator)
    public var adjustmentAllowed: Bool? = false
    public var hintsOff: Set<String> = []
    public var hintsLater: Set<String> = []
    public var hintCard: String?
    public func setup() async -> JSONValue {
        func h(_ id: String, _ title: String, _ state: String) -> JSONValue {
            ["id": .text(id), "title": .text(title), "state": .text(state), "missing": [],
             "never_ask": .bool(hintsOff.contains(id)), "later": .bool(hintsLater.contains(id))]
        }
        return ["hints": [h("content_adjust", "Match frame rate and HDR", adjustmentAllowed == true ? "done" : adjustmentAllowed == nil ? "unknown" : "open"),
                             h("hdr_output", "HDR output", "unknown")],
                "adjust_allowed": adjustmentAllowed.map { .bool($0) } ?? .null, "hdr_possible": false, "hdr_active": false,
                "card": hintCard.map { .text($0) } ?? .null, "done": false]
    }

    public func confirmNotice(_ id: String, action: String) async throws -> JSONValue {
        guard ["content_adjust", "hdr_output"].contains(id) else { throw ControlError("unknown_notice", "Unknown notice.", status: 404) }
        switch action {
        case "show": if adjustmentAllowed == false, id == "content_adjust" { hintCard = id }
        case "later": hintsLater.insert(id); if hintCard == id { hintCard = nil }
        case "check": if adjustmentAllowed == true, hintCard == id { hintCard = nil }
        case "never_ask": hintsOff.insert(id); if hintCard == id { hintCard = nil }
        case "ask_again": hintsOff.remove(id)
        default: throw ControlError("invalid_request", "action: show, later, check, never_ask or ask_again.", status: 400)
        }
        return await setup()
    }

    public var libraryFilter = LibraryFilter()
    public func setLibraryFilter(_ f: LibraryFilter) async throws -> ViewState {
        guard server?.paired == true else { throw ControlError("no_server", "No paired server.", status: 409) }
        if let a = f.kind, !["all", "movies", "series"].contains(a) { throw ControlError("invalid_request", "kind: all, movies or series.", status: 400) }
        libraryFilter = f
        if let s = f.search { searchText = s }
        display = "selection"
        path = ["library"]
        return viewNode()
    }

    /// Mock: by the order of the enabled elements (right/down the next one, left/up the previous one).
    public func moveFocus(_ direction: String) async throws -> JSONValue {
        guard ["left", "right", "up", "down"].contains(direction) else {
            throw ControlError("invalid_request", "direction: left, right, up or down.", status: 400)
        }
        let e = viewNode().elements.filter { $0.active && $0.kind != "text" }
        let before = focus
        var o: [String: JSONValue] = ["direction": .text(direction), "mode": "order", "before": before.map(JSONValue.text) ?? .null]
        guard !e.isEmpty else {
            o["moved"] = false
            o["hint"] = "No elements."
            return .object(o)
        }
        let forward = direction == "right" || direction == "down"
        let i = e.firstIndex { $0.id == before }
        let target = i.map { min(e.count - 1, max(0, $0 + (forward ? 1 : -1))) } ?? (forward ? 0 : e.count - 1)
        focus = e[target].id
        o["focus"] = .text(e[target].id)
        o["moved"] = .bool(e[target].id != before)
        if e[target].id == before { o["hint"] = .text("No element in direction \(direction).") }
        return .object(o)
    }

    public func navigate(_ n: Navigation) async throws -> ViewState {
        if let b = n.display {
            switch b {
            case "back":
                if !path.isEmpty { path.removeLast() } else { display = "selection" }
            case "selection", "playback", "settings", "control":
                display = b
                path = []
            case "library":
                guard server?.paired == true else { throw ControlError("no_server", "No paired server; first connect_server and pair_server.", status: 409) }
                display = "selection"
                path = ["library"]
            case "server":
                display = "selection"
                path = ["server"]
            default: throw ControlError("invalid_request", "Screen \(b) does not exist.", status: 400)
            }
            selection = nil
        }
        if let id = n.titleId {
            guard server?.paired == true else { throw ControlError("no_server", "No paired server.", status: 409) }
            display = "selection"
            if path.first != "library" { path = ["library"] }
            path = ["library", "title:" + id]
        }
        if let a = n.address { field = a }
        if let s = n.search {
            guard viewNode().display == "library" else { throw ControlError("invalid_request", "search only exists in the library.", status: 409) }
            searchText = s
        }
        for t in n.reveal ?? [] where !revealed.contains(t) { revealed.append(t) }
        revealed.removeAll { (n.hide ?? []).contains($0) }
        for (fieldName, id) in [("selection", n.selection), ("focus", n.focus)] {
            guard let id else { continue }
            guard viewNode().elements.contains(where: { $0.id == id }) else {
                throw ControlError("invalid_request", "\(fieldName): element \(id) does not exist here.", status: 400)
            }
            selection = id
            focus = id
        }
        if let id = n.toActivate {
            guard viewNode().elements.contains(where: { $0.id == id }) else { throw ControlError("invalid_request", "Element \(id) does not exist here.", status: 400) }
            focus = id
            switch id {
            case "play": _ = try await start(PlaybackRequest(source: .address(field)))
            case "back": if !path.isEmpty { path.removeLast() } else { _ = try await control(ControlCommand(command: .stop)) }
            case "library": path = [server?.paired == true ? "library" : "server"]
            default:
                if id.hasPrefix("title:") { path.append(id) }
                if id.hasPrefix("play:"), let t = path.last?.dropFirst(6) {
                    _ = try await start(PlaybackRequest(source: .title(id: String(t), file: String(id.dropFirst(10)))))
                    path = []
                }
            }
        }
        return viewNode()
    }

    public func screenCapture(maxWidth: Int?) async throws -> Screenshot {
        // 1x1 PNG, black.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==")!
        return Screenshot(png: png, width: 1, height: 1, hint: "Mock")
    }

    public func viewImage(_ choice: ImageChoice) async throws -> Screenshot {
        var f = try await screenCapture(maxWidth: choice.maxWidth)
        if choice.jpeg {
            // 1x1 JPEG, grey (smallest valid file with Huffman tables)
            f.png = Data(base64Encoded: "/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/yQALCAABAAEBAREA/8wABgAQEAX/2gAIAQEAAD8A0s8g/9k=")!
            f.mime = "image/jpeg"
            f.hint = "Mock (JPEG, quality \(choice.jpegQuality))"
        }
        f.durationMs = 0.1
        f.mainThreadMs = 0.1
        f.parts = "draw 0.1, video_buffer 0, rest 0; convert 0, scale 0, encode 0"
        f.link = viewLink()
        f.display = viewNode().display
        f.scale = 1
        return f
    }

    private var offsetState = OffsetState(audioMs: 0, subtitleMs: 0, variant: "url:mock", saved: false)

    public func offset() throws -> OffsetState { offsetState }

    public func setOffset(audioMs: Int?, subtitleMs: Int?) async throws -> OffsetState {
        if let t = audioMs { offsetState.audioMs = t }
        if let u = subtitleMs { offsetState.subtitleMs = u }
        offsetState.saved = offsetState.audioMs != 0 || offsetState.subtitleMs != 0
        return offsetState
    }

    private var styleSetting = SubtitleStyleValues()
    private var playbackStyle = SubtitleStyleValues()
    static let systemStyle = SubtitleStyleValues(size: 1, color: "#FFFFFF", backdrop: "none", position: "bottom", imageSize: 1)

    public func subtitleAppearance() -> SubtitleAppearance {
        SubtitleAppearance(system: Self.systemStyle, settings: styleSetting, playback: playbackStyle)
    }

    public func setSubtitleAppearance(_ values: [String: JSONValue], persistent: Bool) throws -> SubtitleAppearance {
        var z = persistent ? styleSetting : playbackStyle
        for (f, w) in values { try z.set(f, w) }
        if persistent { styleSetting = z } else { playbackStyle = z }
        return subtitleAppearance()
    }

    public func topShelf() throws -> JSONValue {
        ["heading": "Continue Watching", "items": [["title_id": "t1", "title": "Mock", "play": "mock://play/t1",
                                                        "show": "mock://title/t1"]]]
    }

    private var sleepTimerState = SleepTimerState(active: false)
    private var pipState = PictureInPictureState(supported: true, possible: false, active: false, automatic: true)

    public func pictureInPicture() -> PictureInPictureState {
        var s = pipState
        s.possible = address != nil
        return s
    }

    public func setPictureInPicture(on: Bool?, automatic: Bool?) async throws -> PictureInPictureState {
        if let automatic { pipState.automatic = automatic }
        if let on {
            if on, address == nil { throw ControlError("not_possible", "Picture in picture is not possible right now.", status: 409) }
            pipState.active = on
        }
        return pictureInPicture()
    }

    public func sleepTimer() -> SleepTimerState { sleepTimerState }

    public var isHUDOn = false
    public func exportDiagnostics(path: String?) async throws -> JSONValue {
        let d = await diagnosis()
        let data = try JSONEncoder().encode(d)
        var o: [String: JSONValue] = ["file_name": .text("cinevia-diagnose-mock.json"), "bytes": .whole(data.count)]
        if let path, !path.isEmpty {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            try data.write(to: url, options: .atomic)
            o["path"] = .text(url.path)
        } else {
            o["content"] = d
        }
        return .object(o)
    }

    private var frameEdgesState: [String: JSONValue] = ["active": false, "pattern": true, "offset_x": 0, "offset_y": 0, "size": 100]
    /// Overscan compensation of the mock (like the app: stored until reset)
    private var frameEdgesSaved: [String: JSONValue] = ["offset_x": 0, "offset_y": 0, "size": 100]

    private static func compensationJSON(_ a: [String: JSONValue]) -> JSONValue {
        var o = a
        o["standard"] = .bool(a["offset_x"]?.number == 0 && a["offset_y"]?.number == 0 && a["size"]?.number == 100)
        return .object(o)
    }

    public func frameEdges() async -> JSONValue {
        var o = frameEdgesState
        let current = ["offset_x": o["offset_x"] ?? 0, "offset_y": o["offset_y"] ?? 0, "size": o["size"] ?? 100]
        let saved = Self.compensationJSON(frameEdgesSaved)
        o["modified"] = .bool(Self.compensationJSON(current).object?["standard"]?.bool == false)
        o["saved"] = saved
        o["unsaved"] = .bool(current != frameEdgesSaved)
        o["compensation_saved"] = .bool(saved.object?["standard"]?.bool == false)
        o["effective"] = o["active"]?.bool == true ? Self.compensationJSON(current) : saved
        o["edges"] = ["left": 0, "right": 0, "top": 0, "bottom": 0]
        o["cropped"] = ["left": 0, "right": 0, "top": 0, "bottom": 0]
        o["nothing_cropped"] = true
        return .object(o)
    }

    public func setPictureEdges(active: Bool?, pattern: Bool?, offsetX: Double?, offsetY: Double?, size: Double?,
                                 reset: Bool, save: Bool) async -> JSONValue {
        if active == true { frameEdgesState["active"] = true }
        if reset {
            frameEdgesState.merge(["offset_x": 0, "offset_y": 0, "size": 100]) { $1 }
            frameEdgesSaved = ["offset_x": 0, "offset_y": 0, "size": 100]
        }
        if let pattern { frameEdgesState["pattern"] = .bool(pattern) }
        if let offsetX { frameEdgesState["offset_x"] = .number(min(max(offsetX, -500), 500)) }
        if let offsetY { frameEdgesState["offset_y"] = .number(min(max(offsetY, -500), 500)) }
        if let size { frameEdgesState["size"] = .number(min(max(size, 50), 150)) }
        if save {
            for k in ["offset_x", "offset_y", "size"] { frameEdgesSaved[k] = frameEdgesState[k] }
        }
        if active == false {
            frameEdgesState["active"] = false
            frameEdgesState.merge(frameEdgesSaved) { $1 }
        }
        return await frameEdges()
    }

    public func setDiagnosticsDisplay(on: Bool) async -> JSONValue {
        isHUDOn = on
        return ["on": .bool(on), "values": on ? ["output_hz_measured": 60, "hdmi_readable": false] : [:]]
    }

    public func setSleepTimer(minutes: Int?, to: String?, off: Bool) throws -> SleepTimerState {
        if off { sleepTimerState = SleepTimerState(active: false) }
        else if let m = minutes { sleepTimerState = SleepTimerState(active: true, kind: "minutes", remainingS: Double(m * 60)) }
        else if let b = to { sleepTimerState = SleepTimerState(active: true, kind: b) }
        return sleepTimerState
    }

    public func viewLink() -> String {
        let l: ViewLink
        switch viewNode().display {
        case "playback": l = .playback
        case "settings": l = .settings
        case "library": l = .library(search: nil)
        default: l = .selection
        }
        return l.text(schema: "mock")
    }

    public func openLink(_ link: String) async throws -> ViewState {
        guard let l = ViewLink(link, schema: "mock") else {
            throw ControlError("invalid_request", "Link \(link) does not fit (mock://…).", status: 400)
        }
        switch l {
        case .playback: return try await navigate(Navigation(display: "playback"))
        case .settings: return try await navigate(Navigation(display: "settings"))
        default: return try await navigate(Navigation(display: "selection"))
        }
    }

    public func search(_ text: String, limit: Int) async throws -> [Hit] {
        let all = last.map { Hit(kind: "last", name: $0, address: $0) }
        return Array((text.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(text) }).prefix(limit))
    }

    public func serverList() async -> [ServerEntry] { server.map { [$0] } ?? [] }

    public func connectServer(address: String, fingerprint: String?) async throws -> ServerEntry {
        guard address.hasPrefix("https://") || address.hasPrefix("http://") else {
            throw ControlError("invalid_request", "address must start with https://.", status: 400)
        }
        let s = ServerEntry(name: "Library", address: address, origin: "registered", fingerprint: fingerprint, connected: true, paired: false)
        server = s
        return s
    }

    public func pairServer(code: String?) async throws -> JSONValue {
        guard server != nil else { throw ControlError("no_server", "First connect_server.") }
        if code == nil { return ["status": "waiting", "id": "pair-test"] }
        server?.paired = true
        return ["status": "paired"]
    }

    public func disconnectServer() async throws { server = nil }

    public func switchServer(address: String) async throws -> ServerEntry {
        throw ControlError("not_found", "No other paired server with this address.", status: 404)
    }

    public func removeServerPreview(_ identifier: String) async throws -> JSONValue {
        let s = server ?? ServerEntry(name: "Library", address: "https://127.0.0.1:48443", origin: "registered", connected: true,
                                        paired: true)
        guard identifier.isEmpty || s.address == identifier else {
            throw ControlError("not_found", "No paired server with this address or id.", status: 404)
        }
        return ["probe": true, "name": .text(s.name), "address": .text(s.address), "active": true, "pending": 0,
                "text": "Preview (mock)"]
    }

    public func settings() -> [Setting] {
        [Setting(name: "app.autoplay", value: .bool(autoplay), type: "boolean", description: "Play right after opening")]
    }

    public func setSetting(_ name: String, value: JSONValue) throws -> Setting {
        guard name == "app.autoplay" else { throw ControlError("unknown", "Setting \(name) does not exist.", status: 404) }
        guard let b = value.bool else { throw ControlError("invalid_request", "app.autoplay is boolean.", status: 400) }
        autoplay = b
        return settings()[0]
    }

    public func clearRecent() { last = [] }
}
