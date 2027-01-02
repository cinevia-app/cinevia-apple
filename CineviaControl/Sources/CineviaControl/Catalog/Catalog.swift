import CineviaMCP
import CineviaProtocol
import Foundation

/// What the service says about itself (for `get_device_info`).
public struct ServiceInfo: Sendable, Equatable, Codable {
    public var version: String
    public var mcp: [String]
    public var api: [String]
    public var fingerprint: String?
    public var lan: Bool
    public var bonjour: String?

    enum CodingKeys: String, CodingKey { case version, mcp, api, fingerprint = "fingerprint", lan, bonjour }

    public init(version: String, mcp: [String], api: [String], fingerprint: String?, lan: Bool, bonjour: String?) {
        self.version = version
        self.mcp = mcp
        self.api = api
        self.fingerprint = fingerprint
        self.lan = lan
        self.bonjour = bonjour
    }
}

/// The tool catalog: single source for `tools/list`, the REST routes and the OpenAPI description.
public struct ControlCatalog: Sendable {
    public static let maxTools = 100
    public static let maxNameLength = 63

    public let tools: [ControlTool]

    public init(tools: [ControlTool]) { self.tools = tools }

    public func tool(_ name: String) -> ControlTool? { tools.first { $0.name == name } }

    /// Tool and path parameters for a REST request (path without `/api/v2`). `nil` = unknown path; an empty list in
    /// `methods` = path known, method not.
    func route(_ method: String, _ path: String) -> (ControlTool, [String: String])? {
        for w in tools where w.route.method == method {
            if let p = w.route.matches(path) { return (w, p) }
        }
        return nil
    }

    func methods(forValue path: String) -> [String] {
        tools.filter { $0.route.matches(path) != nil }.map(\.route.method)
    }

    /// The tools for the MCP core.
    public var mcpTools: [Tool] { tools.map(\.mcp) }
}

extension ControlCatalog {
    /// The app's catalog.
    public static func app(_ app: any AppControl, accessGrants: AccessGrantList, pairing: Pairing,
                           info: @escaping @Sendable () async -> ServiceInfo,
                           controlSettings: @escaping @Sendable () async -> [Setting]) -> ControlCatalog {
        typealias S = Schemas
        let stateText: @Sendable (PlaybackState) -> String = { z in
            var t = z.status.rawValue
            if let p = z.position { t += " at \(clock(p))" }
            if let d = z.duration, d > 0 { t += " of \(clock(d))" }
            if let a = z.audioTrack { t += ", audio track \(a)" }
            if let m = z.message { t += ": \(m)" }
            return t
        }
        var w: [ControlTool] = []

        // MARK: Playback

        w.append(ControlTool(
            name: "get_state", title: "Get playback state",
            description: "What is playing: status (empty, loading, playing, paused, finished, error), position and duration in seconds, selected audio track. Same shape as PlaybackState in the media library protocol; the text also names the app's own audio path when Dolby Digital is decoded by the app (app.audio_pcm, -audio-pcm; details under ton_pcm in diagnose).",
            level: .read, output: S.playbackState, route: Route("GET", "/state")
        ) { _ in
            let z = await app.state()
            let audio = await app.ownAudioPath().map { " · " + $0 } ?? ""
            return try result(z, stateText(z) + audio)
        })

        w.append(ControlTool(
            name: "start_playback", title: "Start playback",
            description: "Starts exactly one source: address (file, http(s) URL, .mpls or Blu-ray folder, via HTTP with a trailing /), title_id (title from the connected server, see search) or playlist (several addresses one after another). Returns when the source is open. If the server is not (yet) reachable for title_id, e.g. right after the app started, it waits up to 20 s and otherwise answers 503 server_not_connected with Retry-After.",
            level: .interaction,
            input: S.object([
                "address": S.text("File path, file://, http(s)://, .mpls or Blu-ray folder"),
                "title_id": S.text("Title id from the server (from search)"),
                "file_id": S.text("A specific version of the title, otherwise the app negotiates"),
                "playlist": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": 500,
                             "description": "Addresses, played one after another"],
                "position": S.number("Start position in seconds, default 0", min: 0),
                "audio_track": S.whole("Audio track (number from list_tracks)", min: 0),
                "audio_language": S.text("Preferred audio language (de, deu, ger, en-US …) when audio_track is missing"),
                "autoplay": S.bool("Play right away (default true), otherwise open paused"),
            ]),
            output: S.playbackState, route: Route("POST", "/playback"), deadline: .seconds(60)
        ) { a in
            let sources = [a["address"] != nil, a["title_id"] != nil, a["playlist"] != nil].filter { $0 }.count
            guard sources == 1 else { throw ToolError("Give exactly one source: address, title_id or playlist.") }
            let source: PlaybackRequest.Source
            if let s = a["address"]?.text {
                source = .address(s)
            } else if let t = a["title_id"]?.text {
                source = .title(id: t, file: a["file_id"]?.text)
            } else {
                source = .playlist(a["playlist"]?.list?.compactMap(\.text) ?? [])
            }
            let job = PlaybackRequest(source: source, position: a["position"]?.number, audioTrack: a["audio_track"]?.whole,
                                            audioLanguage: a["audio_language"]?.text, autoplay: a["autoplay"]?.bool ?? true)
            let z = try await app.start(job)
            return try result(z, "Started: " + stateText(z))
        })

        w.append(ControlTool(
            name: "control_playback", title: "Control playback",
            description: "A control command as on the server (POST /devices/{id}/commands), in the protocol's form: command pause, next (play), stop (close), jump (position), relative (seconds, seek), chapters (chapters), audio_track (track), subtitles (track, without = off), volume (value 0..1). Returns receipt and new state.",
            level: .interaction, input: S.controlCommand,
            output: S.output(["receipt": S.commandReceipt, "state": S.playbackState], required: ["receipt", "state"]),
            route: Route("POST", "/commands"), deadline: .seconds(30)
        ) { a in
            let command = try readInto(a, ControlCommand.self)
            guard command.command.isKnown else {
                throw ToolError("Unknown command \(command.command.rawValue); allowed: \(DeviceCommand.known.map(\.rawValue).joined(separator: ", "))")
            }
            let z = try await app.control(command)
            let device = await app.device()
            let q = CommandAck(commandId: "cmd-" + Random.hex(4), deviceId: device.id, deliveredAt: TimeFormat.text(Date()))
            return try result(Executed(receipt: q, state: z), "\(command.command.rawValue): " + stateText(z))
        })

        w.append(ControlTool(
            name: "set_speed", title: "Set speed",
            description: "Playback rate from 0.75 to 2 (1 = normal), the pitch stays (time stretching of the audio renderer). Applies until the next change, also after pause and seeking; the user interface offers 0.75, 1, 1.25, 1.5, 1.75 and 2.",
            level: .interaction,
            input: S.object(["rate": S.number("0.75 to 2", min: 0.75, max: 2)], required: ["rate"]),
            output: S.output(["rate": S.number(), "state": S.playbackState], required: ["rate", "state"]),
            route: Route("POST", "/speed"), idempotent: true
        ) { a in
            guard let r = a["rate"]?.number else { throw ToolError("rate missing") }
            let z = try await app.setSpeed(r)
            let actual = await app.speed()
            return ToolResult(structure: ["rate": .number(actual), "state": try JSONValue.off(z)], text: "Rate \(actual)x: " + stateText(z))
        })

        w.append(ControlTool(
            name: "select_audio_track", title: "Select audio track",
            description: "Selects an audio track by number (list_tracks) or language (de, deu, ger, en-US …; the first playable one, default track first). Playable are AC-3, E-AC-3, AAC, LPCM, DTS (core) and TrueHD with AC-3 core; other tracks: error not_supported.",
            level: .interaction,
            input: S.object(["track": S.whole("Number from list_tracks", min: 0), "language": S.text("Language code")]),
            output: S.output(["track": S.track, "state": S.playbackState], required: ["track", "state"]),
            route: Route("POST", "/audio-track"), idempotent: true
        ) { a in
            let s = try await choose(app, kind: "audio", track: a["track"]?.whole, language: a["language"]?.text)
            guard let s else { throw ToolError("Give track or language.") }
            let z = try await app.control(ControlCommand(command: .audioTrack, track: s.number))
            let now = await app.tracks().first { $0.number == s.number } ?? s
            return ToolResult(structure: ["track": try JSONValue.off(now), "state": try JSONValue.off(z)],
                                    text: "Audio track \(s.number): \(s.codec) \(s.language)")
        })

        w.append(ControlTool(
            name: "select_angle", title: "Select angle",
            description: "Angle of the current playback (Blu-ray with angles in the PlayItem, DVD with an angle block): without angle only read, with angle (from 1) switch; playback continues at the same position (tracks and chapters stay). Playback always starts with angle 1. Without playback 409 nothing_playing, with a single angle 409 no_angles, out of range 400 invalid_request. Returns angle, angle_count and error (last switch).",
            level: .interaction,
            input: S.object(["angle": S.whole("Angle from 1; omit: only read", min: 1)]),
            output: S.output(["angle": S.whole(), "angle_count": S.whole(), "error": ["type": ["string", "null"]]],
                               required: ["angle", "angle_count"]),
            route: Route("PUT", "/angle"), idempotent: true
        ) { a in
            let s = try await app.selectAngle(a["angle"]?.whole)
            return ToolResult(structure: s, text: "Angle \(s["angle"]?.whole ?? 1) of \(s["angle_count"]?.whole ?? 1)")
        })

        w.append(ControlTool(
            name: "press_key", title: "Press key",
            description: "A playback key as on the keyboard of the Mac or iPad (Playback menu): space (pause/play), left/right (seek step app.seek_step), up/down (volume in tenths), f (full screen, Mac only), escape (close list, leave full screen, then end playback), s (next subtitle track or off), a (next audio track), i (diagnostics HUD for this launch). Only during playback (409 nothing_playing); on the Mac f and escape also without (full screen of the window; escape without full screen 409). tvOS (since build 12): space, left, right, i as above; escape like the Menu button (card, list, end playback, otherwise one step back, also without playback); up, down, f, s, a 409 not_supported. Returns key, effect and the state afterwards (volume, audio_track, subtitle_track, fullscreen, hud).",
            level: .interaction,
            input: S.object(["key": S.text("Key", enumeration: ["space", "left", "right", "up", "down", "f", "escape", "s", "a", "i"])],
                              required: ["key"]),
            output: S.output(["key": S.text(), "effect": S.text()], required: ["key", "effect"]),
            route: Route("POST", "/key")
        ) { a in
            guard let t = a["key"]?.text else { throw ControlError("invalid_request", "key missing.", status: 400) }
            var s = try await app.pressKey(WireValues.into(t, WireValues.key))
            if case .object(var o) = s, let k = o["key"]?.text { o["key"] = .text(WireValues.out(k, WireValues.key)); s = .object(o) }
            return ToolResult(structure: s, text: "\(t): \(s["effect"]?.text ?? "-")")
        })

        w.append(ControlTool(
            name: "select_subtitles", title: "Select subtitles",
            description: "Selects subtitles by number or language, or turns them off (without track and language, or off: true). Text subtitles (SRT, ASS as text) are shown; image subtitles (PGS) only when list_tracks lists them as playable, otherwise error not_supported. Subtitle files next to the movie (source file, track from 10001) are fetched from the server when selected. By language: default track first, then not forced ones, tracks of the file before subtitle files.",
            level: .interaction,
            input: S.object(["track": S.whole("Number from list_tracks", min: 0), "language": S.text("Language code"),
                               "off": S.bool("Subtitles off")]),
            output: S.output(["track": ["anyOf": [S.track, ["type": "null"]]], "state": S.playbackState], required: ["state"]),
            route: Route("POST", "/subtitles"), idempotent: true
        ) { a in
            let s = a["off"]?.bool == true ? nil : try await choose(app, kind: "subtitles", track: a["track"]?.whole, language: a["language"]?.text)
            let z = try await app.control(ControlCommand(command: .subtitles, track: s?.number))
            var track: JSONValue = .null
            if let s { track = try JSONValue.off(await app.tracks().first { $0.number == s.number } ?? s) }
            return ToolResult(structure: ["track": track, "state": try JSONValue.off(z)],
                                    text: s.map { "Subtitles \($0.number): \($0.codec) \($0.language)" } ?? "Subtitles off")
        })

        let smoothingText: @Sendable (SmoothingState) -> String = { g in
            "Smoothing \(WireValues.out(g.mode, WireValues.smoothingMode)), active \(WireValues.out(g.active, WireValues.smoothingMode))"
                + (g.problem.map { " (\($0))" } ?? "")
        }

        w.append(ControlTool(
            name: "get_smoothing", title: "Get motion smoothing",
            description: "Motion smoothing (intermediate frames to 50/59.94 fps): request (default automatic), the mode chosen for the current playback with reason, the mode really active, idle after a fallback, the modes available on this device and the smoothing probe (ms per frame pair per mode and 1080p/2160p).",
            level: .read, output: S.smoothing, route: Route("GET", "/smoothing")
        ) { _ in
            let g = await app.smoothing()
            return try result(g, smoothingText(g))
        })

        w.append(ControlTool(
            name: "set_smoothing", title: "Set motion smoothing",
            description: "Expert choice (in the app under Diagnostics): automatic (default; the app chooses per playback by device, smoothing probe and source), off, low_latency (VideoToolbox intermediate frames with little delay) or high_quality (frame rate conversion, not on tvOS). A change during playback restarts at the current position if the mode changes. Unavailable modes: error not_supported (see get_smoothing.available).",
            level: .interaction,
            input: S.object(["mode": S.text(enumeration: SmoothingState.wireRequestableModes)], required: ["mode"]),
            output: S.smoothing, route: Route("POST", "/smoothing"), idempotent: true
        ) { a in
            guard let m = a["mode"]?.text, SmoothingState.wireRequestableModes.contains(m) else {
                throw ToolError("mode: \(SmoothingState.wireRequestableModes.joined(separator: ", ")).")
            }
            let g = try await app.setSmoothing(WireValues.into(m, WireValues.smoothingMode))
            return try result(g, smoothingText(g))
        })

        w.append(ControlTool(
            name: "toggle_smoothing", title: "Compare smoothing A/B",
            description: "Test builds only (Debug, Release test), for visual checks: during playback turns the intermediate frames off or on again, without restart and without switching the display (source frames at their time, like idle), and shows state and numbers over the picture for 3 s. The same as key G (Mac, iPad with keyboard), triple tap (iPad, iPhone) and holding Play/Pause 2 s (Apple TV). Applies to the current file, also across seeking; the next open starts with intermediate frames. Answer: off, mode, working_size, processor_ms (moving) and processor_ms_mean, output_fps, source_fps, idle, problem, switch_count, overlay. Without playback nothing_playing, without running smoothing not_possible, in release builds test_mode_only.",
            level: .interaction, output: S.smoothingComparison, route: Route("POST", "/smoothing/toggle")
        ) { _ in
            let v = try await app.toggleSmoothing()
            return try result(v, v.overlay)
        })

        w.append(ControlTool(
            name: "list_tracks", title: "List tracks",
            description: "Video, audio and subtitle tracks of the open source with number, codec, language, whether playable and whether selected.",
            level: .read, output: S.output(["tracks": S.list(S.track)], required: ["tracks"]), route: Route("GET", "/tracks")
        ) { _ in
            let s = await app.tracks()
            return try result(["tracks": s], "\(s.count) tracks")
        })

        w.append(ControlTool(
            name: "list_chapters", title: "List chapters",
            description: "Chapters of the open source (number 1-based, start and end in seconds). Jump with control_playback command chapters.",
            level: .read, output: S.output(["chapters": S.list(S.chapters)], required: ["chapters"]), route: Route("GET", "/chapters")
        ) { _ in
            let k = await app.chapters()
            return try result(["chapters": k], "\(k.count) chapters")
        })

        w.append(ControlTool(
            name: "get_queue", title: "Get queue",
            description: "Addresses still coming after the current source (from start_playback with playlist).",
            level: .read, output: S.output(["entries": S.list(S.text())], required: ["entries"]), route: Route("GET", "/queue")
        ) { _ in
            let l = await app.waitQueue()
            return try result(["entries": l], "\(l.count) entries")
        })

        w.append(ControlTool(
            name: "diagnose", title: "Get engine diagnostics",
            description: "Numbers of the playback engine (keys as the engine and app report them, a few still German): state, time, rate, enqueued and dropped frames, renderer status, displayed pixel format, color information, read accesses. Under display the active display mode: resolution, measured output frame rate (measured_hz), HDR active (hdr_active, EDR headroom), the display criteria set (criteria: frame_rate, dynamic_range), on tvOS whether a switch is running (switch_running), whether adjusting is allowed (adjust_allowed) and the number of switches (switches). Under ui the fluidity of scrolling the library (CADisplayLink): missed ticks per second, longest hitch in ms, hitch time in ms/s, total since launch and last for the last scroll. Under ton_pcm the app's own audio path for Dolby Digital: active (applies to the next open), source (setting, launch_argument, environment, off), setting, launch_argument, environment; audioFormat names what is playing. Under cadence the numbers on judder: display_hz, content_frames_s, output_frames_s (50 after deinterlacing, target rate of smoothing), target_hz, display_follows_output (match frame rate follows the current output rate, also after smoothing was toggled during playback), discarded_frames_s, spread_ms, muster (ticks per frame), interlaced and interlacing_method; the HUD measures the cadence (set_diagnostics_overlay on), otherwise measurement off. Under frame_rate_adjust setting, target_hz, reason and whether the display is a multiple (matches). Under playback_start per open and seek: ready_ms, resume[] with converter_ms, setup_ms and converter_parallel (the converter was set up next to the buffer), seek_ms, reserve_ms, first_frame_ms, play_ms, shown_ms and with smoothing interpolated_frame_shown_ms and startup; the last one also as smoothing_numbers.start; prewarmed: processor configurations the detail page prewarmed for the versions, with duration. Under smoothing_numbers (as long as smoothing is requested; after turning it off the last numbers with converter_active false) the cut detection: cuts_detected, brightness_jumps, overrun, interpolated, repeated (output frames showing the old frame at a cut instead of a blend), last_cut_s, signature_us and signature_us_max (compute time per frame), latency limit (skipped_pairs and skipped_frames, catch_up_phases, processor_ms_mean/_max/_estimate, latency_ms_mean, lead_ms_last/_min), history (per 10 s: pairs, interpolated, skipped, processor_ms, latency_ms, signature_us, lead_ms_min, queues waiting_pairs and waiting_output, memory_mb), plus safety_net: mode (disable or report), verdict (startup, observed, would_disable, disabled), messages, renderer_discarded and renderer_counter (the measure: frames dropped by the renderer), startup_reason, too_late_in_startup (not scored), window_too_late and window_output, pipeline latency when enqueuing (pipeline_late_queued, pipeline_late_over_one_frame, pipeline_lateness_ms_mean/_max, pipeline_lead_ms_mean/_min), highest_share, limits (limit_too_late, limit_share) and reason; under interlaced the numbers of deinterlacing. Under memory.ranges the process memory per region, also without smoothing: footprint_mb, intern_mb, compressed_mb, graphics_mb, media_mb, neural_mb, purgeable_mb (non-volatile: counts in the footprint, but partly already lies in intern_mb or graphics_mb, do not add), purgeable_volatile_mb (does not count) and regions by tag (malloc, iosurface, ioaccelerator, coremedia, ...) with mb (dirty) and resident_mb; with smoothing the same under smoothing_numbers.memory.ranges, there with halter, pools (live surfaces, free, new) and pools_purged. audioProblem says why playback runs without sound (responding_not: output device without IO cycle even after reselecting; stopped_repeated: clock stood three times), audioDeviceChecks the last checks of the output device (cause: finding, device, samples in the window, duration). audioOff says that playback runs without sound (text of the reason, in test mode \"Audio off (test mode)\"); ton_aus the test mode without sound (Debug and Release test only, -ton off or app.audio_off): test_mode, source (launch_argument, setting, environment for ENGINE_TON_AUS=1, off), text. Under listening_test (run AM) the audio path (dts_kern, dolby_system, dolby_self, system), underruns, late, purged, discarded, jumps, interventions of the last 60 s per kind, calm_s since start or jump, check per item (null: not a quiet minute yet) and numbers_good. For troubleshooting without a screen.",
            level: .read, output: S.output(["state": S.text(), "time": S.number(), "duration": S.number(), "display": S.object(["measured_hz": S.number("Measured output frame rate"), "hdr_active": S.bool(), "switches": S.whole()], open: true)], required: ["state", "time"]),
            route: Route("GET", "/diagnostics")
        ) { _ in
            let d = await app.diagnosis()
            return ToolResult(structure: d, text: "Engine: \(d["state"]?.text ?? "?") at \(d["time"]?.number.map(clock) ?? "?")")
        })

        w.append(ControlTool(
            name: "help", title: "Help: how something is done with Cinevia",
            description: "Answers questions about Cinevia from texts inside the app, without internet: app, pairing, playback, picture, sound, subtitles, profiles, watching away from home, server setup and operation, discs, files, privacy, error messages. question searches (best in the user's own words); topic returns one topic; without both it lists the sections. Look here before answering a question about Cinevia instead of answering from memory. Changes nothing.",
            level: .read,
            input: S.object(["question": S.text("The question, in English or German"), "topic": S.text("A topic or section, also one named in an earlier answer"),
                             "language": S.text("Language of the answer", enumeration: ["en", "de"])]),
            output: S.output(["language": S.text(), "topic": S.text("The topic that fits best"), "text": S.text("Markdown")], required: ["language", "text"]),
            route: Route("GET", "/help")
        ) { a in
            let r = HelpAnswer(question: a["question"]?.text, topic: a["topic"]?.text, language: a["language"]?.text)
            return try result(r, r.text)
        })

        // MARK: User interface

        w.append(ControlTool(
            name: "get_view", title: "Read view",
            description: "Which screen is shown, what is revealed and which elements exist (with ids for navigate). Numbers instead of an image.",
            level: .read, output: S.viewNode, route: Route("GET", "/view")
        ) { _ in
            let v = await app.viewNode()
            return try result(v, "\(v.display), \(v.elements.count) elements")
        })

        w.append(ControlTool(
            name: "move_focus", title: "Move focus",
            description: "Moves the focus by one element to the left, right, up or down: the replacement for the arrows of the remote (since build 12). tvOS: the neighbor of the focused element among the focusable elements of the focus engine, then a focus request; Mac and iPad: the neighbor by the frames of the elements (get_view frame), otherwise by the order of the elements. The answer says honestly whether the focus arrived: direction, before, focus, moved, method (focus_engine, focus_request, frames, order), focus_frame and hint. These are not real keys of the remote (those only exist from outside).",
            level: .interaction,
            input: S.object(["direction": S.text("Direction", enumeration: ["left", "right", "up", "down"])], required: ["direction"]),
            output: S.output(["direction": S.text(), "before": S.text("Element with focus before"), "focus": S.text("Element with focus after"),
                                "moved": S.bool("The focus is somewhere else than before"), "method": S.text(), "hint": S.text(),
                                "focus_frame": S.frame("Rectangle of the element with focus after")],
                               required: ["direction", "moved"]),
            route: Route("POST", "/view/focus")
        ) { a in
            guard let r = a["direction"]?.text else { throw ControlError("invalid_request", "direction missing.", status: 400) }
            let raw = try await app.moveFocus(WireValues.into(r, WireValues.direction))
            // ViewFrame.swift (App) answers with internal names; rename them for the wire
            let names = ["direction": "direction", "before": "before", "focus": "focus", "moved": "moved", "mode": "method",
                         "hint": "hint", "focus_frame": "focus_frame"]
            var o: [String: JSONValue] = [:]
            for (k, v) in raw.object ?? [:] { o[names[k] ?? k] = v }
            if let d = o["direction"]?.text { o["direction"] = .text(WireValues.out(d, WireValues.direction)) }
            if let m = o["method"]?.text { o["method"] = .text(WireValues.out(m, WireValues.focusMethod)) }
            let s = JSONValue.object(o)
            return ToolResult(structure: s, text: "Focus \(r): \(s["focus"]?.text ?? "-")\(s["moved"]?.bool == true ? "" : " (not moved)")\(s["hint"]?.text.map { "; \($0)" } ?? "")")
        })

        w.append(ControlTool(
            name: "navigate", title: "Guide view",
            description: "Guides the user interface like a human. In this order: screen (selection, server = server choice and connecting, library, playback, settings, control, jobs, not_playable, damaged = files with unreadable places, performance = performance check with results and playback log (performance_start runs it, about a minute; performance_report:<id> shows an earlier check; performance_export opens the export, there performance_scope:shown/checks/playbacks/all and performance_anonymous; on Apple TV performance_export_link is the address of the files in the home network, open as long as the page), server_state = Settings > Server status with sources and links (source_links:<id> expands them), server_choice = paired servers with traffic light, switching and removing, back = one step back), title_id (open a title of the server), address (address field), search (library), reveal/hide (controls, tracks, chapters, scenes, sound), load_more (next page), select (highlight element), focus (tvOS: set focus), activate (like a click). Ids from get_view. Returns the new view.",
            level: .interaction,
            input: S.object([
                "screen": S.text(enumeration: ["selection", "server", "library", "playback", "settings", "control", "jobs", "not_playable", "damaged", "performance", "server_state", "server_choice", "back"]),
                "title_id": S.text("Open a title of the server (from get_view, search or the library)"),
                "address": S.text("Text for the address field of the start screen"),
                "search": S.text("Search text of the library, empty = all"),
                "reveal": S.list(S.text(enumeration: ["controls", "tracks", "chapters", "scenes", "sound"])),
                "hide": S.list(S.text(enumeration: ["controls", "tracks", "chapters", "scenes", "sound"])),
                "load_more": S.bool("Load the next page of the library"),
                "select": S.text("Highlight element id without activating it"),
                "focus": S.text("Focus element id (tvOS: focus engine)"),
                "activate": S.text("Element id from get_view"),
                "scroll": S.number("Scroll the library grid evenly (measurement; Mac, iPhone, iPad): points per second, negative upwards, 0 stops. Returns at once; end in diagnose library_last.scroll"),
                "scroll_seconds": S.number("How long to scroll (default 10, at most 120)"),
            ]),
            output: S.viewNode, route: Route("POST", "/view"), deadline: .seconds(30)
        ) { a in
            let n = try readInto(a, Navigation.self)
            let v = try await app.navigate(n)
            return try result(v, "Now: \(v.display)\(v.focus.map { ", focus \($0)" } ?? "")")
        })

        w.append(ControlTool(
            name: "get_age_rating", title: "Read age rating",
            description: "Parental control of the app (fields as produced by the app): level (highest FSK 0, 6, 12, 16, 18; null = off), show_without_fsk (show titles without a known FSK), pin_set, metadata (server knows FSK), with_fsk and free (titles of the server with FSK, or up to the limit), hidden (library entries), unlocked (titles unlocked with the PIN in this launch), pin_locked_s after failed attempts, profile_fsk and profile (limit of the active profile). Titles above the limit are hidden in all lists and the Top Shelf and locked when opened directly.",
            level: .read,
            output: S.output(["level": ["type": ["integer", "null"]], "show_without_fsk": S.bool(), "pin_set": S.bool(),
                                "metadata": S.bool(), "with_fsk": S.whole(), "free": S.whole(), "hidden": S.whole(),
                                "unlocked": S.list(S.text()), "pin_locked_s": S.whole(), "message": S.text()],
                               required: ["level", "show_without_fsk", "pin_set"]),
            route: Route("GET", "/age-rating")
        ) { _ in
            let f = await app.ageRating()
            return ToolResult(structure: f, text: "Age rating: \(f["level"]?.whole.map { "up to FSK \($0)" } ?? "off")")
        })

        w.append(ControlTool(
            name: "set_age_rating", title: "Set age rating",
            description: "Changes parental control, always with pin (once one is set): level (0, 6, 12, 16, 18), off (true turns it off and deletes the PIN), show_unrated, new_pin (4 to 8 digits; required for the first limit). With title_id instead: unlock this locked title for this launch. Wrong PIN 403 wrong_pin, after 5 failed attempts 429 pin_locked (60 s, then doubled), without PIN 400 pin_required. The values cannot be changed with set_setting. Returns the state as get_age_rating.",
            level: .interaction, role: .manage,
            input: S.object(["pin": S.text("PIN of the age rating"),
                               "level": S.whole("Highest FSK level: 0, 6, 12, 16 or 18", min: 0, max: 18),
                               "off": S.bool("Turn the age rating off (deletes the PIN)"),
                               "show_unrated": S.bool("Show titles without a known FSK"),
                               "new_pin": S.text("New PIN, 4 to 8 digits"),
                               "title_id": S.text("Unlock a locked title for this launch")]),
            output: S.output(["level": ["type": ["integer", "null"]], "show_without_fsk": S.bool(), "pin_set": S.bool(),
                                "unlocked": S.list(S.text())], required: ["level", "show_without_fsk", "pin_set"]),
            route: Route("PUT", "/age-rating"), idempotent: true, deadline: .seconds(30)
        ) { a in
            if let t = a["title_id"]?.text {
                guard let pin = a["pin"]?.text else { throw ControlError("wrong_pin", "PIN missing.", status: 403) }
                let f = try await app.unlockTitle(t, pin: pin)
                return ToolResult(structure: f, text: "\(t) unlocked for this launch")
            }
            let f = try await app.setAgeRating(a)
            return ToolResult(structure: f, text: "Age rating: \(f["level"]?.whole.map { "up to FSK \($0)" } ?? "off")")
        })

        w.append(ControlTool(
            name: "list_profiles", title: "List profiles",
            description: "Profiles on the server (GET /profile, active one from GET /me), fields as produced by the app: snapshot (present, not_supported = server without profiles, unknown, failure), profile[] with profile_id, name, color, symbol, fsk (age rating of the profile, takes precedence over the device's), show_without_fsk, pin (switching needs the PIN), standard, active; plus active (profile of this device), card (profile choice \"Who's watching?\" open), selected (chosen in this launch), switch (number of switches). Reloads.",
            level: .read,
            output: S.output(["snapshot": S.text(enumeration: ["present", "not_supported", "unknown", "error"]),
                                "profile": S.list(S.object(["profile_id": S.text(), "name": S.text(), "color": ["type": ["string", "null"]],
                                                             "symbol": ["type": ["string", "null"]], "fsk": ["type": ["integer", "null"]],
                                                             "pin": S.bool(), "standard": S.bool(), "active": S.bool()])),
                                "active": ["type": ["string", "null"]], "card": S.bool(), "selected": S.bool()],
                               required: ["snapshot", "profile", "active"]),
            route: Route("GET", "/profile")
        ) { _ in
            let p = await app.profile()
            let active = p["profile"]?.list?.first { $0["active"]?.bool == true }?["name"]?.text
            return ToolResult(structure: p, text: active.map { "Profile: \($0) (\(p["profile"]?.list?.count ?? 0) profiles)" }
                ?? "No profiles (\(p["snapshot"]?.text ?? "-"))")
        })

        w.append(ControlTool(
            name: "select_profile", title: "Select profile",
            description: "Selects the profile of this device (PATCH /me with profile_id): afterwards continue watching, watchlist and offset come from the server for this profile, and the profile's age rating applies. A profile with a PIN needs pin (the server checks: 403 wrong_pin, after 5 failed attempts 429 pin_locked). Without profile_id and with show_card true: show the \"Who's watching?\" card. Server without profiles 409 no_profiles, unknown profile 404. Returns the state as list_profiles.",
            level: .interaction, role: .control,
            input: S.object(["profile_id": S.text("Profile, e.g. pro-2"), "pin": S.text("PIN of the profile, if it has one"),
                               "show_card": S.bool("Show the \"Who's watching?\" card instead of selecting")]),
            output: S.output(["snapshot": S.text(), "profile": S.list(S.object([:])), "active": ["type": ["string", "null"]]],
                               required: ["snapshot", "profile", "active"]),
            route: Route("PUT", "/profile"), idempotent: true, deadline: .seconds(30)
        ) { a in
            let p = try await app.selectProfile(a["profile_id"]?.text, pin: a["pin"]?.text, map: a["show_card"]?.bool == true)
            let active = p["profile"]?.list?.first { $0["active"]?.bool == true }?["name"]?.text
            return ToolResult(structure: p, text: a["profile_id"] == nil ? "Profile choice shown" : "Profile: \(active ?? "-")")
        })

        w.append(ControlTool(
            name: "list_unavailable", title: "List unplayable titles",
            description: "Titles the server cannot play right now (GET /titles?available=false), like Settings > Not playable, fields as produced by the app: snapshot (unknown, present, failure), count (total according to the server), filter (false: the server does not know ?available=, then only the unavailable ones of the first page), per_reason (count per available_reason of the loaded ones), items (title_id, title, year, reason: disc_image_missing = image moved, progress and watchlist stay; being_copied = copy running, try again later; source_unreachable = mount gone; text as on screen), further (next page with navigate activate not_playable_more), hidden (age rating). Playing such a title: 409 title_unavailable with the reason. Reloads.",
            level: .read,
            output: S.output(["snapshot": S.text(enumeration: ["unknown", "present", "error"]), "count": ["type": ["integer", "null"]],
                                "filter": S.bool(), "further": S.bool(), "per_reason": S.object([:], open: true),
                                "items": S.list(S.object(["title_id": S.text(), "title": S.text(), "year": S.whole(),
                                                               "reason": ["type": ["string", "null"]], "text": S.text()])),
                                "hidden": S.whole(), "message": S.text()],
                               required: ["snapshot", "count", "items"]),
            route: Route("GET", "/unavailable")
        ) { _ in
            let n = try await app.notAvailable()
            let a = n["count"]?.whole.map(String.init) ?? "?"
            return ToolResult(structure: n, text: "Not playable: \(a) titles")
        })

        w.append(ControlTool(
            name: "get_connection", title: "Read connection to the server",
            description: "Server gone and back, fields as produced by the app: state (connected; separated = the last request failed, the library shows the last state with the bar \"Server not reachable, trying again\"; check = probe running), server, probe (probe path: /health without token, servers without that endpoint /server; probe_path unknown, health, server; samples_per_path), last_error, seit, next_attempt and next_attempt_in (seconds; intervals 2, 4, 8, 16, 32, 60 s, then every 60 s), attempts (probes since the disconnect), rejected (requests rejected without network: no loops), interruptions, return and last_duration of the last one, progress_pending and progress_reported_late (progress reports sent after the return), playback (engine: connecting, attempts, reconnected, gave_up after 60 s), motion (file on the server in motion, 503 file_moving: waiting, file, responses, next_attempt_in, deadline 300 s, per outcome next = the same id delivers again, mode = 404 afterwards and back to the library, gave_up; paths per fetch: stream, content, subtitles, chapters), restart (announcement of the server, event server.restart_announced: state none, announced = notice \"Server restarts in n s\" above playback and library, running = server restarting, playback keeps the position and reconnects; in_seconds, scheduled_at, version, reason, announced/cancelled/again_present as counters, last_duration, strom = where the events come from: device, own, off), deprecation (Deprecation header of the server per method and path: old names, count). check true: probe at once (disconnected: instead of on schedule; connected: a failing probe reports the disconnect).",
            level: .read,
            input: S.object(["check": S.bool("Probe at once (GET /health or GET /server)")]),
            output: S.output(["state": S.text(enumeration: ["connected", "separated", "check"]), "last_error": ["type": ["string", "null"]],
                                "since": ["type": ["string", "null"]], "next_attempt": ["type": ["string", "null"]],
                                "next_attempt_in": ["type": ["number", "null"]], "attempts": S.whole(), "interruptions": S.whole(),
                                "rejected": S.whole(), "progress_pending": S.whole(), "playback": S.object([:], open: true)],
                               required: ["state", "attempts"]),
            route: Route("GET", "/connection")
        ) { a in
            let v = try await app.connection(check: a["check"]?.bool == true)
            let z = v["state"]?.text ?? "?"
            let text = z == "connected" ? "Server connected" : "Server \(z), next attempt in \(v["next_attempt_in"]?.number.map { String(format: "%.0f", $0) } ?? "-") s"
            return ToolResult(structure: v, text: text)
        })

        w.append(ControlTool(
            name: "get_server_status", title: "Read server status",
            description: "Like Settings > Server status (GET /server), fields as produced by the app: snapshot, name, version and software of the server, protocol, traffic_light of the load (ruhig, loaded from iowait 20 % or load per core 1, overloaded from iowait 40 %, load per core 2 or catalog 3 s; unknown without load) with traffic_light_reason, last (load as text) and last_values (loadavg, cores, iowait_percent, catalog_ms, stream_running), app_version, backup (snapshot: present, no_access without the manage right, not_supported; daily HH:MM or null, last = time and folder since the start, next, origin, restored, may_change), update (like get_server_update, without reloading), setup (open/done, if the server reports it), status and reasons from GET /health (per reason code and text like the notice on the page: space_low, backup_space_low, restart_after_crash, converter_without_tool; missing on older servers), capabilities: what the page offers of the newer operations (per: findings, update, sources_runtime, setup, angle, match_reason each true/false; origin: list if the server names them in extensions or capabilities, reference_version for cinevia-server and the sample server from 0.3.0 without a list, older, unknown; aus_404: offered, but answered by the server with 404 path_unknown and hidden since). Reloads.",
            level: .read,
            output: S.output(["snapshot": S.text(), "version": ["type": ["string", "null"]], "protocol": ["type": ["string", "null"]],
                                "traffic_light": S.text(enumeration: ["calm", "loaded", "overloaded", "unknown"]),
                                "traffic_light_reason": ["type": ["string", "null"]], "last": S.text(), "app_version": S.text(),
                                "backup": S.object([:], open: true), "capabilities": S.object([:], open: true)],
                               required: ["snapshot", "traffic_light", "backup"]),
            route: Route("GET", "/server/status")
        ) { _ in
            let v = try await app.serverStatus()
            return ToolResult(structure: v, text: "Server \(v["version"]?.text ?? "?"), load \(v["traffic_light"]?.text ?? "?")")
        })

        w.append(ControlTool(
            name: "get_server_update", title: "Read server update",
            description: "Like Settings > Server status > Update, fields as produced by the app: snapshot (present, no_access without the manage right, not_supported for servers without self-update according to get_server_status capabilities, then without a request to the server), available_according_to_server (update_available from GET /server, for every access grant), with manage from GET /update: version (running), channel (null = off), last_checked, state (none, available, running, done, failed), available (version, date, hint), step (load, check, wait, announcement, install, restart) with percent, reason with reason_text, detail, mode (automatic, self, manual), restart_needed, waiting_until, restart_at, hint (command for the operator), text; may_install, tracked (the page reads the progress every 2 s), restart_waiting (server gone during the restart), stream_confirmation; setup_address, if the server reports setup open (web setup). check_now true: first POST /update/review (read the release list now instead of in the night window). Reloads.",
            level: .read,
            input: S.object(["check_now": S.bool("Have the release list read now (manage right)")]),
            output: S.output(["snapshot": S.text(), "state": S.text(), "version": S.text(), "may_install": S.bool(),
                                "available_according_to_server": ["type": ["string", "null"]], "available": S.object([:], open: true)],
                               required: ["snapshot", "may_install"]),
            route: Route("GET", "/server/update"), deadline: .seconds(60)
        ) { a in
            let v = try await app.serverUpdate(now: a["check_now"]?.bool == true)
            return ToolResult(structure: v, text: "Update: \(v["text"]?.text ?? v["snapshot"]?.text ?? "?")")
        })

        w.append(ControlTool(
            name: "install_server_update", title: "Install server update",
            description: "Installs the offered version (POST /update/install, manage right of the app's access grant), like \"Install …\" on the server page after the confirmation. version must be the offered one (get_server_update, available.version) and counts as the confirmation; otherwise 409 version_mismatch, without an offer 409 no_update (also on the sample server without a channel), without manage 403 no_permission. The server answers at once (state running); get_server_update shows the progress (step, percent, after the restart done with the new version or failed with reason). With mode automatic the server restarts and is briefly unreachable.",
            level: .destructive,
            input: S.object(["version": S.text("Offered version (confirmation)"),
                               "ignore_streams": S.bool("Do not wait for running playbacks to end (like \"Install despite running playback\" after the confirmation): the server announces the restart to all viewers 30 s before. Without: the server waits up to 10 minutes (step wait, waiting_until), then failed with reason stream_running, or at once 409 stream_running")],
                              required: ["version"]),
            output: S.output(["snapshot": S.text(), "state": S.text(), "may_install": S.bool()], required: ["snapshot", "may_install"]),
            route: Route("POST", "/server/update/install"), deadline: .seconds(60)
        ) { a in
            guard let v = a["version"]?.text, !v.isEmpty else { throw ToolError("version missing.") }
            let r = try await app.installServerUpdate(version: v, despiteStream: a["ignore_streams"]?.bool == true)
            return ToolResult(structure: r, text: "Installing \(v): \(r["text"]?.text ?? r["state"]?.text ?? "?")")
        })

        w.append(ControlTool(
            name: "get_update_channel", title: "Read the server's update channel",
            description: "Update channel of the paired server as seen by the app, fields as produced by the app. Nothing is built into the app: default and fingerprint_fixed are null; fingerprint (SPKI SHA-256, Base64) and fingerprint_source (isSet = via set_update_channel on this device; missing). With a paired server and the manage right: snapshot (da, no_access, not_supported, no_server), server_channel (channel of the server, null = off), channel_is_default (the channel is an https address), server_channel_project (GitLab project in the channel, only a hint), channel_trust (kind, source, fingerprint of the server), zertifikat (what the channel presents: computer, port, fingerprint, self_signed, system_trusted, trusted, valid_until; GET /update/channel/certificate) and matches (does it present the app's fingerprint; null without fingerprint), otherwise certificate_error.",
            level: .read,
            output: S.output(["default": ["type": ["object", "null"]], "fingerprint": ["type": ["string", "null"]],
                                "fingerprint_source": S.text(), "snapshot": S.text()],
                               required: ["default", "fingerprint_source", "snapshot"]),
            route: Route("GET", "/update/channel"), deadline: .seconds(30)
        ) { _ in
            let v = await app.updateChannel()
            return ToolResult(structure: v, text: "Default channel: fingerprint \(v["fingerprint_source"]?.text ?? "?")"
                                        + (v["matches"]?.bool.map { $0 ? ", certificate matches" : ", certificate does NOT match" } ?? ""))
        })

        w.append(ControlTool(
            name: "set_update_channel", title: "Set fingerprint for the update channel",
            description: "Set (fingerprint) or remove (reset) the fingerprint for the server's channel (SPKI SHA-256, Base64, 44 characters) on this device; invalid: 400. confirm_on_server true stores it on the paired server as trust for its channel (PUT /update/channel/trust, manage right): only for an https channel (otherwise 409 channel_not_default) and if its certificate presents exactly this key (otherwise 409 channel_fingerprint_mismatch from the server); without fingerprint 409 fingerprint_missing, without channel 409 no_update. Answer like get_update_channel.",
            level: .interaction,
            input: S.object(["fingerprint": S.text("SPKI SHA-256, Base64"), "reset": S.bool("Remove the fingerprint that was set"),
                               "confirm_on_server": S.bool("Store on the server as channel trust (manage right)")]),
            output: S.output(["default": ["type": ["object", "null"]], "fingerprint_source": S.text(), "snapshot": S.text()],
                               required: ["fingerprint_source"]),
            route: Route("PATCH", "/update/channel"), deadline: .seconds(30)
        ) { a in
            let v = try await app.setUpdateChannel(fingerprint: a["fingerprint"]?.text, reset: a["reset"]?.bool == true,
                                                           confirmOnServer: a["confirm_on_server"]?.bool == true)
            return ToolResult(structure: v, text: "Default channel: fingerprint \(v["fingerprint_source"]?.text ?? "?")")
        })

        w.append(ControlTool(
            name: "set_backup", title: "Set daily backup",
            description: "Daily backup of the server (PATCH /settings backup_daily, manage right of the app's access grant): time \"HH:MM\" (local time of the server, e.g. 03:30) turns it on, off true turns it off. Invalid time: 400 with the server message time_format; without manage 403. Returns the backup as get_server_status (fields as produced by the app).",
            level: .interaction,
            input: S.object(["time": S.text("HH:MM, local time of the server"), "off": S.bool("Turn the daily backup off")]),
            output: S.output(["snapshot": S.text(), "daily": ["type": ["string", "null"]], "last": ["type": ["string", "null"]],
                                "may_change": S.bool(),
                                "restored": S.object(["snapshot": S.text("Time of the backup state (ISO 8601)"), "at": S.text("When it was restored"),
                                                               "version": S.text("Version of the server that created the state"),
                                                               "text": S.text("As the app shows it")],
                                                              required: ["snapshot", "at", "version"])],
                               required: ["snapshot", "daily"]),
            route: Route("PATCH", "/server/backup"), idempotent: true, deadline: .seconds(30)
        ) { a in
            let off = a["off"]?.bool == true
            guard off || a["time"]?.text != nil else { throw ToolError("Give time or off.") }
            let v = try await app.setBackup(off ? nil : a["time"]?.text)
            return ToolResult(structure: v, text: "Backup: \(v["daily"]?.text ?? "off")")
        })

        w.append(ControlTool(
            name: "list_sources", title: "List the server's sources",
            description: "Like Settings > Server status > Sources (GET /sources, per source GET /sources/{id}), fields as produced by the app: snapshot, may_cleanup (maintain right), items (id, name, kind, reachable, files, last_scanned, root only with maintain/manage, links = symbolic links of the source with path, target only with maintain/manage, kind folder/file, tracked, reason outside/locked/foreign_owner/loop/target_missing, text; plus links_text, links_not_followed, links_open, only if the server names links; unreadable and not_readable_text = files the server may not read (permissions), only if there are any; navigate activate source_links:<id> expands and collapses them on screen; orphaned_sidecars = count, orphaned = path and title with in_catalog and attached). preview true: for each source with orphaned sidecars the cleanup as a preview (POST /sources/{id}/cleanup?probe=1, changes nothing): cleanup (probe, target, moved, title_removed, remains, text). Running it is only possible on screen after confirmation. Per source also scan (job_id, status waiting/running/done/error, message_code, progress, text), if \"Scan now\" ran on screen (maintain right, may_import; 409 scan_running takes over the running one; via the control API only a preview: activate source_scan:<id> gives 409 confirmation_required), and files_list (filter, items with path, size, media_kind, file_ids, sidecar, available_reason, text, warning; more), if the files of the source are open (manage right, may_files; navigate activate source_content:<id>, source_filter:<id> switches all/no_sidecar/orphaned/video/discImage, source_more:<id>). Reloads.",
            level: .read,
            input: S.object(["preview": S.bool("Cleanup as a preview per source with orphaned sidecars")]),
            output: S.output(["snapshot": S.text(), "may_cleanup": S.bool(), "items": S.list(S.object([:], open: true))],
                               required: ["snapshot", "items"]),
            route: Route("GET", "/server/sources"), deadline: .seconds(60)
        ) { a in
            let v = try await app.sources(preview: a["preview"]?.bool == true)
            return ToolResult(structure: v, text: "\(v["items"]?.list?.count ?? 0) sources")
        })

        w.append(ControlTool(
            name: "get_source_findings", title: "Read findings of a source",
            description: "Like Settings > Server status > Sources > Show findings (GET /sources/{id}/findings, manage right; server from 51709bd), fields as produced by the app: what matches the orphaned sidecars of the source. Counters disc_image_missing (file missing, title in the catalog), sidecar_orphaned (no title), titles_in_catalog, with_candidate, suggestions (count per move, recompute, keep, sidecar_orphan), text; per finding path, reason, kind, size, missing_since, title (id, title, year, in_catalog), candidate (source_id, path, size, matches name_and_size/name/size, file_ids), candidates, suggestion, suggestion_code, suggestion_values and text/suggestion_display in the app's language. Read only: nothing can be executed; sidecars without a title are cleaned up by Cleanup on screen (preview: list_sources preview). Without the manage right 403; if the server cannot report findings (get_server_status capabilities.per.findings false) 409 not_supported, without asking the server. Reloads.",
            level: .read,
            input: S.object(["source": S.text("Id of the source (list_sources items[].id)")], required: ["source"]),
            output: S.output(["source_id": S.text(), "disc_image_missing": S.whole(), "sidecar_orphaned": S.whole(), "titles_in_catalog": S.whole(),
                                "with_candidate": S.whole(), "suggestions": S.object([:], open: true),
                                "findings": S.list(S.object([:], open: true))],
                               required: ["source_id", "findings"]),
            route: Route("GET", "/server/sources/findings"), deadline: .seconds(60)
        ) { a in
            guard let q = a["source"]?.text, !q.isEmpty else { throw ControlError("invalid_request", "source missing.", status: 400) }
            let v = try await app.getSourceFindings(q)
            return ToolResult(structure: v, text: "\(v["findings"]?.list?.count ?? 0) findings in \(q)")
        })

        w.append(ControlTool(
            name: "get_watchlist", title: "Read watchlist",
            description: "Watchlist of the device account on the server (GET /lists/watchlist), newest first, fields as produced by the app: available (false: server without a watchlist, then there is no heart and no row), snapshot, items (title_id, title, year; without those hidden by the age rating), hidden. Reloads.",
            level: .read,
            output: S.output(["available": S.bool(), "snapshot": S.text(enumeration: ["unknown", "present", "not_present"]),
                                "items": S.list(S.object(["title_id": S.text(), "title": S.text(), "year": S.whole()])),
                                "hidden": S.whole(), "message": ["type": ["string", "null"]]],
                               required: ["available", "items"]),
            route: Route("GET", "/watchlist")
        ) { _ in
            let m = try await app.watchlist()
            return ToolResult(structure: m, text: m["available"]?.bool == true ? "Watchlist: \(m["items"]?.list?.count ?? 0) titles" : "Server without watchlist")
        })

        w.append(ControlTool(
            name: "set_watchlist", title: "Set watchlist",
            description: "Adds a title to the watchlist (watchlisted true, PUT /lists/watchlist/{title_id}) or removes it (false, DELETE), like the heart on the detail page. Server without a watchlist 409 no_watchlist, unknown title 404. Returns the watchlist afterwards (as get_watchlist).",
            level: .interaction,
            input: S.object(["title_id": S.text("Title of the server"), "watchlisted": S.bool("true to add, false to remove")],
                              required: ["title_id", "watchlisted"]),
            output: S.output(["available": S.bool(), "items": S.list(S.object([:]))], required: ["available", "items"]),
            route: Route("PUT", "/watchlist"), idempotent: true
        ) { a in
            guard let t = a["title_id"]?.text, let g = a["watchlisted"]?.bool else {
                throw ControlError("invalid_request", "title_id and watchlisted missing.", status: 400)
            }
            let m = try await app.setWatchlist(t, g)
            return ToolResult(structure: m, text: "\(t) \(g ? "added to the watchlist" : "removed from the watchlist")")
        })

        w.append(ControlTool(
            name: "change_matching", title: "Change matching",
            description: "Changes the matching of a title like the form \"Change matching\" on the detail page (opens the title, PUT /titles/{id}/identity; the app's token needs the maintain right): title is the search term, year (empty: unknown), kind movie or episode, for episode series, season and episode. Fields not given stay as prefilled (state of the title). The previous TMDB and Wikidata ids are dropped, status suggestion; the server looks for new candidates at the next sync. Afterwards the detail page shows \"Undo\" (navigate activate matching_undo). Choosing a candidate, confirming and undoing go through navigate (candidate:<n>, matching_confirm, matching_undo). Errors: 403 no_access, 400 with the text of the form (title empty, year outside 1870 to 2100, season/episode not a number) or of the server. Returns title_id, status, message, undo_available and identity (the server's identity object).",
            level: .interaction, role: .control,
            input: S.object(["title_id": S.text("Title of the server"), "title": S.text("Search term (title; for an episode its episode title or the name of the series)"),
                               "year": S.text("Year, empty: unknown"), "kind": S.text("movie or episode", enumeration: ["movie", "episode"]),
                               "series": S.text("Name of the series (kind episode)"), "season": S.whole("Season (kind episode)"), "episode": S.whole("Episode from 1 (kind episode)")],
                              required: ["title_id"]),
            output: S.output(["title_id": S.text(), "status": S.text(), "message": ["type": ["string", "null"]], "undo_available": S.bool(),
                                "identity": S.object([:])], required: ["title_id", "status"]),
            route: Route("PUT", "/matching")
        ) { a in
            guard let t = a["title_id"]?.text, !t.isEmpty else { throw ControlError("invalid_request", "title_id missing.", status: 400) }
            var fields: [String: JSONValue] = [:]
            for k in ["title", "year", "kind", "series", "season", "episode"] { if let v = a[k] { fields[k] = v } }
            // kind goes to the app with its internal value (film, folge)
            if let k = fields["kind"]?.text { fields["kind"] = .text(WireValues.into(k, WireValues.matchingKind)) }
            let z = try await app.changeMatching(t, fields)
            return ToolResult(structure: z, text: z["message"]?.text ?? "\(t): \(z["status"]?.text ?? "-")")
        })

        w.append(ControlTool(
            name: "list_jobs", title: "List jobs",
            description: "Jobs of the server (GET /jobs, newest first), like the app's job list (Settings > Jobs), fields as produced by the app: snapshot (present, not_supported, no_access, failure), items[] with job_id, kind (convert_video, convert_audio, smooth, scan …), art_text, title_id, title, file_id, status (waiting, running, done, error, canceled), snapshot (text as on screen), progress (0 to 1), space (when waiting, 1 = next), remaining_time (seconds, when running), message (in the app's language), message_code (e.g. waiting_on_night_window, result_inconsistent, space_low, dvd_unreadable), details (for result_inconsistent one line per finding of the self-check: joint, track, time, kind, value), retryable (error or canceled: retry_job), own (created by this device, only those can be cancelled), probe (only_seconds). With title_id also convert: card of the detail page (required: DVD without MPEG-2 and without a transcoded version, file_id, job, playing_next, may_create; otherwise transcoded, can_mpeg2). Reloads.",
            level: .read,
            input: S.object(["title_id": S.text("Only jobs of this title, plus the state of the \"Transcode DVD\" card")]),
            output: S.output(["snapshot": S.text(enumeration: ["unknown", "present", "not_supported", "no_access", "error"]),
                                "items": S.list(S.object(["job_id": S.text(), "kind": S.text(), "status": S.text(), "snapshot": S.text(),
                                                               "title_id": S.text(), "progress": ["type": "number"], "space": S.whole(),
                                                               "remaining_time": S.whole(), "message": S.text(), "message_code": S.text(), "own": S.bool(),
                                                               "details": S.list(S.text()), "retryable": S.bool()])),
                                "convert": ["type": ["object", "null"]]],
                               required: ["snapshot", "items"]),
            route: Route("GET", "/jobs")
        ) { a in
            let l = try await app.jobs(title: a["title_id"]?.text)
            let n = l["items"]?.list?.count ?? 0
            return ToolResult(structure: l, text: "\(n) jobs (\(l["snapshot"]?.text ?? "-"))")
        })

        w.append(ControlTool(
            name: "create_job", title: "Create job",
            description: "Creates a job on the server (POST /jobs, the app's token needs the maintain right). kind convert_video (default) like the button \"Have it transcoded\" on the card: the DVD of the title (image with MPEG-2) is converted once to H.264 and added as the version converted; afterwards the app plays it on tvOS and iOS instead of the original; without file_id the DVD original of the title. kind recognize_subtitles like the button \"Recognize subtitles\" on the detail page (server from ad55d70): file_id and track (image track PGS or VobSub from tech.subtitles), language optional (otherwise that of the track); the transcoder reads the images with tesseract, the result appears as subtitles from track 10001 with \"recognized\". If an identical job is already open, the server returns it (no second one). Never as a probe (only_seconds). Errors: 403 no_access (without maintain), 400 from the server (convert_video_only_dvd, video_already, track_unknown, track_no_image, recognize_subtitles_only_file, language_code). Returns the job as list_jobs (fields as produced by the app).",
            level: .interaction, role: .control,
            input: S.object(["title_id": S.text("Title of the server (convert_video)"), "file_id": S.text("DVD version (otherwise that of the title) or file with the image track"),
                               "kind": S.text("convert_video (default) or recognize_subtitles (job kinds of the server)", enumeration: ["convert_video", "recognize_subtitles"]),
                               "track": S.whole("Image track for recognize_subtitles"), "language": S.text("ISO 639-2/B for recognize_subtitles (otherwise that of the track)")]),
            output: S.output(["job_id": S.text(), "status": S.text(), "kind": S.text(), "track": S.whole()], required: ["job_id", "status"]),
            route: Route("POST", "/jobs"), deadline: .seconds(30)
        ) { a in
            let kind = a["kind"]?.text ?? "convert_video"
            switch kind {
            case "convert_video":
                guard let t = a["title_id"]?.text else { throw ControlError("invalid_request", "title_id missing.", status: 400) }
                let r = try await app.createJobOn(title: t, file: a["file_id"]?.text)
                return ToolResult(structure: r, text: "Job \(r["job_id"]?.text ?? "-"): \(r["snapshot"]?.text ?? "-")")
            case "recognize_subtitles":
                guard let d = a["file_id"]?.text else { throw ControlError("invalid_request", "file_id missing (recognize_subtitles).", status: 400) }
                guard let n = a["track"]?.whole, n >= 1 else { throw ControlError("invalid_request", "track missing or not a number from 1.", status: 400) }
                let r = try await app.createDetectTask(file: d, track: n, language: a["language"]?.text)
                return ToolResult(structure: r, text: "Job \(r["job_id"]?.text ?? "-"): \(r["snapshot"]?.text ?? "-")")
            default:
                throw ControlError("invalid_request", "The app only creates convert_video and recognize_subtitles (kind \(kind)).", status: 400)
            }
        })

        w.append(ControlTool(
            name: "create_jobs", title: "Create jobs (batch)",
            description: "Creates one convert_video job per title on the server (POST /jobs/batch, maintain right), like the button \"Transcode season for this device\" in the series view: exactly one of title_ids (at most 500) and series_id (all episodes, with season only that season). The server returns jobs that are already open (no second one). Returns, as produced by the app, new (how many were created), text (as on screen), items (as list_jobs) and rejected (title_id, reason, reason_code, e.g. already_converted, convert_video_only_dvd). Errors: 403 no_access (without maintain), 400 season_without_series, batch_title_or_series, 404 series_unknown.",
            level: .interaction, role: .control,
            input: S.object(["title_ids": S.list(S.text(), "Titles of the server"), "series_id": S.text("Series from GET /series, e.g. ser-1408"),
                               "season": S.whole("Only this season (with series_id)"),
                               "kind": S.text("Only convert_video", enumeration: ["convert_video"])]),
            output: S.output(["new": S.whole(), "text": S.text(), "items": S.list(S.object([:])), "rejected": S.list(S.object([:]))],
                               required: ["new", "items", "rejected"]),
            route: Route("POST", "/jobs/batch"), deadline: .seconds(60)
        ) { a in
            if let kind = a["kind"]?.text, kind != "convert_video" {
                throw ControlError("invalid_request", "The app only creates convert_video (kind \(kind)).", status: 400)
            }
            let title = a["title_ids"]?.list?.compactMap(\.text)
            let series = a["series_id"]?.text
            let season = a["season"]?.whole
            if season != nil, series == nil {
                throw ControlError("season_without_series", "season only together with series_id.", status: 400)
            }
            guard (title?.isEmpty == false) != (series != nil) else {
                throw ControlError("batch_titles_or_series", "Exactly one of title_ids and series_id.", status: 400)
            }
            if let title, title.count > 500 {
                throw ControlError("invalid_request", "At most 500 title_ids (\(title.count)).", status: 400)
            }
            let r = try await app.createTasks(title: title, series: series, season: season)
            return ToolResult(structure: r, text: r["text"]?.text ?? "")
        })

        w.append(ControlTool(
            name: "list_pending_transcodes", title: "List DVDs to transcode",
            description: "DVDs that still have to be transcoded for this device (GET /titles?conversion=possible: DVD version with MPEG-2, no transcoded version, no open job), like the section at the top of Settings > Jobs: count (all, from total) and titles (first page: title_id, title, year, series_id, season, episode). On the Mac (plays MPEG-2) count 0. Reloads.",
            level: .read,
            input: S.object([:]),
            output: S.output(["count": S.whole(), "titles": S.list(S.object(["title_id": S.text(), "title": S.text()]))],
                               required: ["count", "titles"]),
            route: Route("GET", "/pending-transcodes")
        ) { _ in
            let r = try await app.pendingTranscodes()
            return ToolResult(structure: r, text: "\(r["count"]?.whole ?? 0) DVDs to transcode")
        })

        w.append(ControlTool(
            name: "enqueue_dvds", title: "Enqueue all DVDs",
            description: "Transcode all DVDs for this device (POST /jobs/enqueue, maintain right), like the button \"Transcode all DVDs for this device\" in Settings > Jobs. Without dry_run or with dry_run true only the preview (the server counts, creates nothing). Returns, as produced by the app: probe, possible, new (this many would be created, at most 500 per call), remaining, movies, episodes, hours (movie), compute_hours and nights (estimate from the server's speed and the night window), text, lines (as on the sheet), skipped (per reason_code: text, count, episodes; e.g. skipped_disc_image_missing), rejected, night_window, night_window_open. With dry_run false the server creates the jobs (title with job_id and space; they count as own jobs). Errors: 403 no_access (without maintain), 404 not_supported (server without enqueueing).",
            level: .interaction, role: .control,
            input: S.object(["dry_run": S.bool("true (default): preview only; false: create jobs")]),
            output: S.output(["probe": S.bool(), "possible": S.whole(), "new": S.whole(), "remaining": S.whole(), "lines": S.list(S.text()),
                                "skipped": S.list(S.object([:], open: true)), "rejected": S.list(S.object([:], open: true))],
                               required: ["probe", "possible", "new", "remaining"]),
            route: Route("POST", "/jobs/enqueue"), deadline: .seconds(120)
        ) { a in
            let probe = a["dry_run"]?.bool ?? true
            let r = try await app.enqueueDVDs(probe: probe)
            return ToolResult(structure: r, text: r["text"]?.text ?? "")
        })

        w.append(ControlTool(
            name: "jobs_overview", title: "Read job queue",
            description: "State of the transcoder queue (server GET /jobs/overview, server right read), like the section \"Queue\" in Settings > Jobs. Fields as produced by the app from the server's overview: count (per status, all kinds), video (only convert_video), next_start, waiting_on (night_window, concurrent, daily_limit), started_today, per_day, concurrent, movie_seconds, speed, remaining_time (seconds of computing time), eta, running_since (start of the longest running transcode), next_done (expected end of the next one), used, space_estimated, night_window, lines (as on screen), text (message of the server), converter (transcoders that reported in the last 15 minutes: name, program, last, kinds, missing with missing tools like ffmpeg) and hint (why nothing is transcoded when a transcoder lacks a tool). Reloads.",
            level: .read,
            input: S.object([:]),
            output: S.output(["count": S.object([:], open: true), "video": S.object([:], open: true), "lines": S.list(S.text()), "text": S.text()],
                               required: ["count", "video", "lines"]),
            route: Route("GET", "/transcoder/overview")
        ) { _ in
            let r = try await app.jobsOverview()
            return ToolResult(structure: r, text: r["text"]?.text ?? "")
        })

        w.append(ControlTool(
            name: "get_transcoder_settings", title: "Read transcoder settings",
            description: "Transcoder settings on the server (server GET /settings; the app's access needs the server right manage), like the section \"Transcoder\" in Settings > Jobs. Server field names: conversion_night_window (HH:MM-HH:MM or null = any time), conversion_order (continue_watching, created), conversion_concurrent, conversion_per_day (null = no limit), origin per field (standard, configuration, api), night_window_open. Without manage 403 no_access (the app then shows window and limits from the overview, read only).",
            level: .read,
            input: S.object([:]),
            output: S.output(["conversion_order": S.text(), "origin": S.object([:], open: true)], required: ["conversion_order"]),
            route: Route("GET", "/transcoder/settings")
        ) { _ in
            let r = try await app.transcoderSettings()
            return ToolResult(structure: r, text: "Night window \(r["conversion_night_window"]?.text ?? "any time"), order \(r["conversion_order"]?.text ?? "-")")
        })

        w.append(ControlTool(
            name: "set_transcoder_settings", title: "Set transcoder settings",
            description: "Changes transcoder settings on the server (server PATCH /settings, server right manage), like the switches in Settings > Jobs; applies to all devices from the next job on. Only the given fields change; null switches off (no night window, no limit). Server field names: conversion_night_window \"HH:MM-HH:MM\" (also across midnight), conversion_order continue_watching or created (not null), conversion_concurrent 1 to 16, conversion_per_day 1 to 1000. Returns the settings afterwards like get_transcoder_settings. Errors: 403 no_access, 400 from the server (invalid value, e.g. night_window_format).",
            level: .interaction, role: .control,
            input: S.object(["conversion_night_window": ["type": ["string", "null"], "description": "HH:MM-HH:MM or null"],
                               "conversion_order": S.text("continue_watching or created", enumeration: ["continue_watching", "created"]),
                               "conversion_concurrent": ["type": ["integer", "null"], "minimum": 1, "maximum": 16],
                               "conversion_per_day": ["type": ["integer", "null"], "minimum": 1, "maximum": 1000]]),
            output: S.output(["conversion_order": S.text(), "origin": S.object([:], open: true)], required: ["conversion_order"]),
            route: Route("PATCH", "/transcoder/settings"), idempotent: true, deadline: .seconds(30)
        ) { a in
            let fields = ["conversion_night_window", "conversion_order", "conversion_concurrent", "conversion_per_day"]
            var change: [String: JSONValue] = [:]
            for f in fields { if let v = a[f] { change[f] = v } }
            guard !change.isEmpty else {
                throw ControlError("invalid_request", "At least one field: \(fields.joined(separator: ", ")).", status: 400)
            }
            let r = try await app.setTranscoderSettings(change)
            return ToolResult(structure: r, text: "Settings changed")
        })

        w.append(ControlTool(
            name: "cancel_job", title: "Cancel job",
            description: "Cancels a waiting or running job that this app created (server DELETE /jobs/{id}, server right maintain), like \"Cancel job\" in the job list. Jobs of others 403 not_own, finished ones 409 already_finished, unknown ones 404. Returns the list afterwards (fields as in list_jobs).",
            level: .interaction, role: .control,
            input: S.object(["job_id": S.text("job_id of a job from list_jobs")], required: ["job_id"]),
            output: S.output(["snapshot": S.text(), "items": S.list(S.object([:]))], required: ["snapshot", "items"]),
            route: Route("DELETE", "/jobs/{job_id}"), idempotent: true, deadline: .seconds(30)
        ) { a in
            guard let id = a["job_id"]?.text else { throw ControlError("invalid_request", "job_id missing.", status: 400) }
            let l = try await app.cancelTask(id)
            return ToolResult(structure: l, text: "\(id) cancelled")
        })

        w.append(ControlTool(
            name: "retry_job", title: "Retry job",
            description: "Creates a job again after error or canceled (server POST /jobs/{id}/retry, server right maintain), like the button \"Retry\" in the job list; also jobs of others. The reason of the failure is in message, message_code (e.g. result_inconsistent, space_low, dvd_unreadable) and details in list_jobs. The old one stays; if an equal one is already open, that one is returned. The new one counts as own (cancel_job). Errors: 409 job_not_retryable (waiting, running, done), 403 no_access (without maintain), 404 unknown or not_supported (server without the route). Returns new and the list afterwards.",
            level: .interaction, role: .control,
            input: S.object(["job_id": S.text("job_id of a job from list_jobs with retryable true")], required: ["job_id"]),
            output: S.output(["new": S.object([:], open: true), "snapshot": S.text(), "items": S.list(S.object([:]))],
                               required: ["new", "snapshot", "items"]),
            route: Route("POST", "/jobs/{job_id}/retry"), deadline: .seconds(30)
        ) { a in
            guard let id = a["job_id"]?.text else { throw ControlError("invalid_request", "job_id missing.", status: 400) }
            let l = try await app.retryTask(id)
            return ToolResult(structure: l, text: "\(id) retried: \(l["new"]?["job_id"]?.text ?? "-")")
        })

        w.append(ControlTool(
            name: "get_next_episode", title: "Read next episode",
            description: "Automatically continue with the next episode: an (setting app.next_episode), title_id (current title), candidate (title_id, name like S01E02 · episode title) or reason (film, last_of_season, last_of_series, hidden, unknown), card (visible at the end of the episode: title_id, name, rest_s until the start), canceled, wait_time_s.",
            level: .read,
            output: S.output(["on": S.bool(), "title_id": ["type": ["string", "null"]], "reason": ["type": ["string", "null"]],
                                "candidate": ["type": ["object", "null"]], "card": ["type": ["object", "null"]],
                                "canceled": S.bool(), "wait_time_s": S.whole()], required: ["on", "candidate", "card"]),
            route: Route("GET", "/playback/next-episode")
        ) { _ in
            let n = await app.nextEpisode()
            let k = n["card"]?.object
            return ToolResult(structure: n, text: k.map { "Card: \($0["name"]?.text ?? "") in \($0["remaining_s"]?.whole ?? 0) s" }
                ?? (n["candidate"]?.object?["name"]?.text).map { "Next episode: \($0)" } ?? "No next episode (\(n["reason"]?.text ?? "-"))")
        })

        w.append(ControlTool(
            name: "control_next_episode", title: "Control next episode",
            description: "Operates the card \"Next episode in 10 s\" at the end of an episode: action now (play right away) or cancel (stays at the end). Without a card 409 no_card. Returns the state like get_next_episode.",
            level: .interaction,
            input: S.object(["action": S.text("now or cancel", enumeration: ["now", "cancel"])], required: ["action"]),
            output: S.output(["on": S.bool(), "card": ["type": ["object", "null"]]], required: ["on", "card"]),
            route: Route("POST", "/playback/next-episode")
        ) { a in
            guard let action = a["action"]?.text else { throw ControlError("invalid_request", "action missing.", status: 400) }
            let n = try await app.controlNextEpisode(WireValues.into(action, WireValues.nextEpisodeAction))
            return ToolResult(structure: n, text: action == "now" ? "Next episode started" : "Cancelled")
        })

        w.append(ControlTool(
            name: "get_display_matching", title: "Read display matching",
            description: "Whether the device matches frame rate and dynamic range to the film (tvOS: Settings > Video and Audio > Match Content; no app may switch that on itself) and the state of the setup notices: hints[] with id (content_adjust, hdr_output), title, state (erledigt, open, unknown = not detectable), missing (frame_rate, dynamic_range; only when measured during a playback), never_ask, later (deferred for this launch). Also adjust_allowed (AVDisplayManager.isDisplayCriteriaMatchingEnabled, null outside tvOS), hdr_possible, hdr_active, card (id of the open card) and done (check mark after returning from the settings).",
            level: .read,
            output: S.output(["hints": S.list(S.object(["id": S.text(), "state": S.text(enumeration: ["done", "open", "unknown"]),
                                                               "missing": S.list(S.text()), "never_ask": S.bool(),
                                                               "later": S.bool(), "title": S.text()])),
                                "adjust_allowed": ["type": ["boolean", "null"]], "hdr_possible": S.bool(), "hdr_active": S.bool(),
                                "card": ["type": ["string", "null"]], "done": S.bool()],
                               required: ["hints", "adjust_allowed"]),
            route: Route("GET", "/display/matching")
        ) { _ in
            let e = await app.setup()
            let open = e["hints"]?.list?.filter { $0["state"]?.text == "open" }.compactMap { $0["id"]?.text } ?? []
            return ToolResult(structure: e, text: open.isEmpty ? "Setup: nothing open" : "Setup open: \(open.joined(separator: ", "))")
        })

        w.append(ControlTool(
            name: "handle_setup_notice", title: "Handle setup notice",
            description: "Operates a setup notice (card like \"Match frame rate and HDR\"): action show (open the card, only while open), later (close the card, not again for this launch), check (read the state again, closes the card with a check mark when it fits now), never_ask or ask_again (permanent, as in the app's settings). No app can change the device setting itself. Unknown id 404 unknown_notice. Returns the state like get_display_matching.",
            level: .interaction,
            input: S.object(["id": S.text("Notice: content_adjust or hdr_output"),
                               "action": S.text(enumeration: ["show", "later", "check", "never_ask", "ask_again"])],
                              required: ["id", "action"]),
            output: S.output(["hints": S.list(S.object([:])), "adjust_allowed": ["type": ["boolean", "null"]],
                                "card": ["type": ["string", "null"]]], required: ["hints"]),
            route: Route("POST", "/setup/notice")
        ) { a in
            guard let id = a["id"]?.text, let action = a["action"]?.text else {
                throw ControlError("invalid_request", "id and action missing.", status: 400)
            }
            let e = try await app.confirmNotice(id, action: WireValues.into(action, WireValues.noticeAction))
            return ToolResult(structure: e, text: "\(id): \(action)")
        })

        w.append(ControlTool(
            name: "set_library_filter", title: "Filter library",
            description: "Filters the library like the filter bar and switches to it: kind (all, movies, series), genre (id from the elements genre:<id> of get_view, i.e. the Wikidata Q-ID from the server's GET /genres, or the name; \"\" = all genres), year_from/year_to (four digits, 0 = no limit), sort (name, year, added, runtime, with - in front descending; \"\" = catalog), search. Missing fields stay. Genre, years and a sort other than name ask the server (titles one by one, episodes grouped by series); without them the library shows the catalog. Returns the library afterwards (elements genre:<id> with count, sort, years).",
            level: .interaction,
            input: S.object([
                "kind": S.text(enumeration: ["all", "movies", "series"]),
                "genre": S.text("Q-ID or name; empty = all genres"),
                "year_from": S.whole("From this year (0 = none)", min: 0, max: 9999),
                "year_to": S.whole("Up to and including this year (0 = none)", min: 0, max: 9999),
                "sort": S.text(enumeration: ["", "name", "-name", "year", "-year", "added", "-added", "runtime", "-runtime"]),
                "search": S.text("Search text, empty = all"),
            ]),
            output: S.viewNode, route: Route("PATCH", "/library/filter"), idempotent: true, deadline: .seconds(30)
        ) { a in
            let f = try readInto(a, LibraryFilter.self)
            let v = try await app.setLibraryFilter(f)
            return try result(v, "Library: \(v.hint ?? "\(v.elements.count) elements")")
        })

        w.append(ControlTool(
            name: "screenshot", title: "Screenshot",
            description: "PNG of the app window (macOS, iOS, tvOS) in points (width, height; full pixels via get_view_image with pixel); display_pixels names the screen in real pixels with scaling. Via MCP as image content (plus png_base64 in structuredContent). During playback with the last shown video frame in the computed video rectangle (like get_view_image); for states get_view and diagnose are better. REST returns image/png. Since build 12: format jpeg with quality (smaller, faster; mime and REST then image/jpeg, the data stays in png_base64), duration_ms and main_thread_ms; via REST with role read at most 10 images in 10 s (else 429 too_many_images, more often only with role control).",
            level: .read,
            input: S.object(["max_width": S.whole("Scale down to at most this many pixels wide", min: 64, max: 3840),
                               "format": S.text("png (default) or jpeg", enumeration: ["png", "jpeg"]),
                               "quality": S.number("JPEG quality 0.1 to 1 (default 0.6)", min: 0.1, max: 1)]),
            output: S.output(["mime": S.text(), "width": S.whole(), "height": S.whole(), "png_base64": S.text(), "hint": S.text(), "display_pixels": S.text(),
                                "duration_ms": S.number("Duration in the app"), "main_thread_ms": S.number("of which on the main thread")],
                               required: ["mime", "width", "height", "png_base64"]),
            route: Route("GET", "/screenshot", response: .binary(field: "png_base64", type: "image/png", header: Self.imageHeader)), deadline: .seconds(15)
        ) { a in
            try FramePacer.shared.check()
            var choice = ImageChoice.off(a)
            choice.maxHeight = nil
            choice.pixel = false
            let f = try await choice.jpeg ? app.viewImage(choice) : app.screenCapture(maxWidth: choice.maxWidth)
            var o = Self.imageStructure(f)
            o["link"] = nil
            o["screen"] = nil
            o["scale"] = nil
            return ToolResult(structure: .object(o), text: "Screenshot \(f.width)x\(f.height)\(f.displayPixels.map { " (screen \($0))" } ?? ""), \(f.png.count) bytes\(f.hint.map { "; \($0)" } ?? "")",
                                    images: [ToolImage(data: f.png, mimeType: f.mime)])
        })

        w.append(ControlTool(
            name: "get_top_shelf", title: "Read Top Shelf",
            description: "tvOS: what the Top Shelf shows (row Continue Watching from the app's snapshot): per entry title_id, title, episode, position, duration, frame (poster file, frame_bytes) and the deep links play and show (for open_link). On iOS and macOS not_supported (422).",
            level: .read,
            output: S.output(["heading": S.text(), "server": S.text(), "created": S.text(), "hint": S.text(),
                                "items": S.list(S.object([:], open: true))], required: ["items"]),
            route: Route("GET", "/top-shelf")
        ) { _ in
            let t = try await app.topShelf()
            return ToolResult(structure: t, text: "Top Shelf: \(t["items"]?.list?.count ?? 0) entries")
        })

        w.append(ControlTool(
            name: "get_sleep_timer", title: "Read sleep timer",
            description: "State of the sleep timer: active, kind (minutes, chapter_end, title_end), remaining_s until pausing, ends_at (point in time for minutes).",
            level: .read, output: S.sleepTimer, route: Route("GET", "/sleep-timer")
        ) { _ in
            let s = await app.sleepTimer()
            return try result(s, s.active ? "Sleep timer \(s.kind.map { WireValues.out($0, WireValues.sleepKind) } ?? "") \(s.remainingS.map { "\(Int($0)) s left" } ?? "")" : "Sleep timer off")
        })

        w.append(ControlTool(
            name: "set_diagnostics_overlay", title: "Switch diagnostics overlay",
            description: "Switches the diagnostics overlay (HUD) at the top left of the playback on or off, only for this launch (the setting Diagnostics stays). The HUD shows display refresh (measured, CADisplayLink), display mode (system value), on tvOS display criteria, content rate and shown frames per second (counted at the display layer), dynamic range, audio, offset and lead. Answer: on and values (the same numbers, field names of the HUD; they fill while the HUD is visible in the playback).",
            level: .interaction,
            input: S.object(["on": S.bool("Show the HUD")], required: ["on"]),
            output: S.output(["on": S.bool(), "values": S.object([:], open: true)], required: ["on"]),
            route: Route("PATCH", "/diagnostics/overlay"), idempotent: true
        ) { a in
            guard let on = a["on"]?.bool else { throw ControlError("invalid_request", "on missing.", status: 400) }
            let s = await app.setDiagnosticsDisplay(on: on)
            return ToolResult(structure: s, text: on ? "Diagnostics overlay on" : "Diagnostics overlay off")
        })

        w.append(ControlTool(
            name: "get_frame_edges", title: "Read frame edges",
            description: "Check frame edges (Settings > Diagnostics). Field names of the app's check: active, muster (grid and arrows at all four edges of the picture), offset_x and offset_y (points, to the right or down), size (percent of the window), modified (values differ from default); overscan compensation per device: saved (offset_x, offset_y, size, standard), compensation_saved (a correction is saved and applies to all playbacks of this device), unsaved (values differ from it), effective (what the layer uses right now: during the check the values, otherwise the saved correction); plus, like diagnose geometry: source, par, aperture, shown (display size) and shown_short, window, layer and video (x, y, width, height in points of the window), edges (links = left, right, top, bottom), cropped (what of the picture lies outside the window, per side), nothing_cropped, centered and screen (pixels and scaling). The frame in the playback lies exactly on video; screenshot shows it.",
            level: .read, output: S.output(["active": S.bool(), "pattern": S.bool(), "offset_x": S.number(), "offset_y": S.number(), "size": S.number(),
                                               "edges": S.object([:], open: true), "cropped": S.object([:], open: true)],
                                              required: ["active", "offset_x", "offset_y", "size"]),
            route: Route("GET", "/frame-edges")
        ) { _ in
            let s = await app.frameEdges()
            let o = s.object ?? [:]
            return ToolResult(structure: s, text: (o["active"]?.bool == true ? "Frame edge check on" : "Frame edge check off")
                                        + ((o["nothing_cropped"]?.bool == false) ? ", picture cut off" : "")
                                        + (o["compensation_saved"]?.bool == true ? ", overscan compensation saved" : ""))
        })

        w.append(ControlTool(
            name: "set_frame_edges", title: "Set frame edge check",
            description: "Switches the frame edge check and moves or scales the video layer for inspection: active, pattern, offset_x and offset_y (points, -500 to 500), size (percent, 50 to 150), reset (offset 0, size 100 and the saved correction deleted; before the values), save (save the values as overscan compensation of this device; then applies to all playbacks, also without the check). Order: switch on, reset, values, save, switch off. Switching off discards unsaved values; the layer then lies like the saved correction (default: exactly in the window). Answer like get_frame_edges.",
            level: .interaction,
            input: S.object(["active": S.bool("Show the check"), "pattern": S.bool("Grid and arrows"),
                               "offset_x": S.number("Points to the right (negative: left)", min: -500, max: 500),
                               "offset_y": S.number("Points down (negative: up)", min: -500, max: 500),
                               "size": S.number("Percent of the window", min: 50, max: 150),
                               "reset": S.bool("Default: offset 0, size 100, saved correction deleted"),
                               "save": S.bool("Save the values as overscan compensation of this device")]),
            output: S.output(["active": S.bool(), "offset_x": S.number(), "offset_y": S.number(), "size": S.number()], required: ["active"]),
            route: Route("PATCH", "/frame-edges"), idempotent: true
        ) { a in
            let s = await app.setPictureEdges(active: a["active"]?.bool, pattern: a["pattern"]?.bool, offsetX: a["offset_x"]?.number,
                                               offsetY: a["offset_y"]?.number, size: a["size"]?.number,
                                               reset: a["reset"]?.bool ?? false, save: a["save"]?.bool ?? false)
            let o = s.object ?? [:]
            return ToolResult(structure: s, text: "Frame edges: \(o["active"]?.bool == true ? "on" : "off"), offset \(o["offset_x"]?.number ?? 0), \(o["offset_y"]?.number ?? 0), size \(o["size"]?.number ?? 100) %"
                                        + (o["compensation_saved"]?.bool == true ? ", compensation saved" : "")
                                        + (o["unsaved"]?.bool == true ? ", not saved" : ""))
        })

        w.append(ControlTool(
            name: "export_diagnostics", title: "Export diagnostics",
            description: "One file for device runs: stutter (stutter log), cadence, listening_test and feedback_anhang at the top, plus app (version, build, platform, system), device, playback and the rest of diagnose under diagnose (field names of the diagnostics). With path (macOS only; folder or file; the app runs in the sandbox, downloads writes to the Downloads folder) the app writes the file there and answers with path; without path it is in the answer under content (iOS, tvOS). Always file_name (cinevia-diagnose-<device>-<time>.json) and bytes. On the Mac also via Help > Export Diagnostics … (save dialog).",
            level: .interaction,
            input: S.object(["path": S.text("Target on the Mac: downloads, folder or file; without: content in the answer")]),
            output: S.output(["file_name": S.text(), "bytes": S.whole(), "path": S.text(), "content": S.object([:], open: true)],
                               required: ["file_name", "bytes"]),
            route: Route("POST", "/diagnostics/export")
        ) { a in
            let e = try await app.exportDiagnostics(path: a["path"]?.text)
            let o = e.object ?? [:]
            return ToolResult(structure: e, text: "Diagnostics \(o["file_name"]?.text ?? "?") (\(o["bytes"]?.whole ?? 0) bytes)"
                                        + (o["path"]?.text.map { " to \($0)" } ?? " in the answer"))
        })

        w.append(ControlTool(
            name: "set_sleep_timer", title: "Set sleep timer",
            description: "Pauses the playback: after minutes (1 to 600; the audio fades during the last 10 s), until chapter_end (end of the current chapter) or title_end (end of the file, without starting the next one from the queue). off: true switches it off. Exactly one of them.",
            level: .interaction,
            input: S.object(["minutes": S.whole("Minutes until pausing", min: 1, max: 600),
                               "until": S.text(enumeration: ["chapter_end", "title_end"]),
                               "off": S.bool("Switch the timer off")]),
            output: S.sleepTimer, route: Route("POST", "/sleep-timer"), idempotent: true
        ) { a in
            let m = a["minutes"]?.whole, b = a["until"]?.text, off = a["off"]?.bool ?? false
            guard [m != nil, b != nil, off].filter({ $0 }).count == 1 else {
                throw ControlError("invalid_request", "Exactly one of: minutes, until or off.", status: 400)
            }
            let s = try await app.setSleepTimer(minutes: m, to: b.map { WireValues.into($0, WireValues.sleepKind) }, off: off)
            return try result(s, s.active ? "Sleep timer \(s.kind.map { WireValues.out($0, WireValues.sleepKind) } ?? "")" : "Sleep timer off")
        })

        w.append(ControlTool(
            name: "get_picture_in_picture", title: "Read picture in picture",
            description: "Picture in picture (iOS, macOS): supported, possible (video ready), active, automatic (iOS: start when switching to the Home Screen), last error. The picture-in-picture window shows only the video, without subtitles; smoothing rests.",
            level: .read, output: S.pictureInPicture, route: Route("GET", "/picture-in-picture")
        ) { _ in
            let s = await app.pictureInPicture()
            return try result(s, s.active ? "Picture in picture on" : (s.supported ? "Picture in picture off" : "Picture in picture not supported"))
        })

        w.append(ControlTool(
            name: "set_picture_in_picture", title: "Set picture in picture",
            description: "on: true starts picture in picture (409 not_possible while no video is ready), false ends it and returns to the app. automatic (iOS) switches the start when switching to the Home Screen. tvOS: not_supported.",
            level: .interaction,
            input: S.object(["on": S.bool("Picture in picture on or off"), "automatic": S.bool("iOS: start when switching to the Home Screen")]),
            output: S.pictureInPicture, route: Route("PATCH", "/picture-in-picture"), idempotent: true
        ) { a in
            let on = a["on"]?.bool, auto = a["automatic"]?.bool
            guard on != nil || auto != nil else { throw ControlError("invalid_request", "Give on or automatic.", status: 400) }
            let s = try await app.setPictureInPicture(on: on, automatic: auto)
            return try result(s, s.active ? "Picture in picture on" : "Picture in picture off")
        })

        w.append(ControlTool(
            name: "get_subtitle_style", title: "Read subtitle style",
            description: "Look of the subtitles: effective (size as factor, color #RRGGBB, background none/half/full, position bottom/top, image_size for PGS/VobSub), per field the source (system = Apple setting for subtitles, setting, playback) and the values of each layer.",
            level: .read, output: S.subtitleAppearance, route: Route("GET", "/subtitles/style")
        ) { _ in
            let d = await app.subtitleAppearance()
            return try result(d, "Size \(d.effective.size ?? 1), \(d.effective.color ?? "-"), \(d.effective.backdrop.map { WireValues.out($0, WireValues.subtitleBackground) } ?? "-"), \(d.effective.position.map { WireValues.out($0, WireValues.subtitlePosition) } ?? "-")")
        })

        w.append(ControlTool(
            name: "set_subtitle_style", title: "Set subtitle style",
            description: "Set the look of the subtitles: size (0.5 to 2), color (#RRGGBB or white, yellow, green, cyan, magenta, red, blue, black), background (none, half, full), position (bottom, top), image_size (0.5 to 1.5, image subtitles). \"system\" takes the value of the layer below. persistent = true changes the setting (like set_setting app.subtitle_*), otherwise only the current playback.",
            level: .interaction,
            input: S.object([
                "size": ["description": "Factor 0.5 to 2 or \"system\"", "type": ["number", "string"]],
                "color": S.text("#RRGGBB, color name or system"),
                "background": S.text(enumeration: ["none", "half", "full", "system"]),
                "position": S.text(enumeration: ["bottom", "top", "system"]),
                "image_size": ["description": "Factor 0.5 to 1.5 or \"system\"", "type": ["number", "string"]],
                "persistent": S.bool("Keep as setting instead of only for this playback"),
            ]),
            output: S.subtitleAppearance, route: Route("PATCH", "/subtitles/style"), idempotent: true
        ) { a in
            guard case .object(var o) = a else { throw ControlError("invalid_request", "Object expected.", status: 400) }
            let persistent = o.removeValue(forKey: "persistent")?.bool ?? false
            guard !o.isEmpty else { throw ControlError("invalid_request", "At least one field (\(SubtitleStyleValues.fields.joined(separator: ", "))).", status: 400) }
            let d = try await app.setSubtitleAppearance(o, persistent: persistent)
            return try result(d, "Size \(d.effective.size ?? 1), \(d.effective.color ?? "-"), \(d.effective.backdrop.map { WireValues.out($0, WireValues.subtitleBackground) } ?? "-"), \(d.effective.position.map { WireValues.out($0, WireValues.subtitlePosition) } ?? "-")")
        })

        w.append(ControlTool(
            name: "get_offset", title: "Read offset",
            description: "Audio and subtitle offset of the current playback in milliseconds (positive = later), kept per version: on this device and, for versions from the server, there for all devices (on_server; the server's value wins over the local one). Without playback nothing_playing (409).",
            level: .read,
            output: S.offset, route: Route("GET", "/playback/offset")
        ) { _ in
            let v = try await app.offset()
            return try result(v, "Audio \(v.audioMs) ms, subtitles \(v.subtitleMs) ms")
        })

        w.append(ControlTool(
            name: "set_offset", title: "Set offset",
            description: "Set audio and/or subtitle offset in milliseconds (-5000 to 5000, rounded to 10 ms; positive = later). The engine shifts the timestamps (no resampling); a new audio offset restarts at the current position. Kept per version (locally and, for versions from the server, half a second later via server PUT /files/{id}/offset) and applied again at the next playback; 0 and 0 deletes the entry.",
            level: .interaction,
            input: S.object(["audio_ms": S.whole("Audio offset in ms, positive = audio later", min: -5000, max: 5000),
                               "subtitle_ms": S.whole("Subtitle offset in ms, positive = subtitles later", min: -5000, max: 5000)]),
            output: S.offset, route: Route("PATCH", "/playback/offset"), idempotent: true
        ) { a in
            let t = a["audio_ms"]?.whole, u = a["subtitle_ms"]?.whole
            guard t != nil || u != nil else { throw ControlError("invalid_request", "Give audio_ms or subtitle_ms.", status: 400) }
            for x in [t, u].compactMap({ $0 }) where !(-5000...5000).contains(x) {
                throw ControlError("invalid_request", "Offset \(x) ms outside -5000 to 5000.", status: 400)
            }
            let v = try await app.setOffset(audioMs: t, subtitleMs: u)
            return try result(v, "Audio \(v.audioMs) ms, subtitles \(v.subtitleMs) ms")
        })

        w.append(ControlTool(
            name: "get_view_image", title: "Image of the view",
            description: "PNG of the user interface in a chosen size (max_width, max_height, aspect ratio kept; pixel = full resolution instead of points), with the deep link to the shown view (link, for open_link or openurl). macOS, iOS and tvOS. During playback the app puts the last shown video frame into the computed video rectangle (blended lighten, the user interface stays readable; hint names rectangle and edges, numbers in diagnose geometry). REST returns image/png, link and screen in the headers X-View-Link and X-Screen; MCP the PNG as image content, png_base64 and link in structuredContent. Since build 12: format jpeg with quality (for frequent images: smaller and faster; mime and REST then image/jpeg, the data stays in png_base64); duration_ms and main_thread_ms (REST X-Image-Ms, X-Image-Main-Thread-Ms), parts (main thread: draw, video_buffer, rest; besides: convert, downscale16, scale, encode, source; in ms, REST X-Image-Parts), hint also as X-Image-Hint; only drawing the user interface runs on the main thread. Via REST with role read at most 10 images in 10 s (else 429 too_many_images, more often only with role control).",
            level: .read,
            input: S.object([
                "max_width": S.whole("At most this many pixels wide", min: 64, max: 7680),
                "max_height": S.whole("At most this many pixels high", min: 64, max: 4320),
                "pixel": S.bool("Full resolution of the screen (Retina) instead of points"),
                "format": S.text("png (default) or jpeg", enumeration: ["png", "jpeg"]),
                "quality": S.number("JPEG quality 0.1 to 1 (default 0.6)", min: 0.1, max: 1),
            ]),
            output: S.output(["mime": S.text(), "width": S.whole(), "height": S.whole(), "png_base64": S.text(), "hint": S.text(), "display_pixels": S.text(),
                                "link": S.text("Deep link to the view"), "screen": S.text(), "scale": S.number("Pixels per point in the image"),
                                "duration_ms": S.number("Duration in the app"), "main_thread_ms": S.number("of which on the main thread")],
                               required: ["mime", "width", "height", "png_base64", "link"]),
            route: Route("GET", "/view/image", response: .binary(field: "png_base64", type: "image/png",
                                                                header: Self.imageHeader.merging(["link": "X-View-Link", "screen": "X-Screen"]) { a, _ in a })),
            deadline: .seconds(15)
        ) { a in
            try FramePacer.shared.check()
            let f = try await app.viewImage(ImageChoice.off(a))
            var o = Self.imageStructure(f)
            o["link"] = .text(f.link ?? "")
            return ToolResult(structure: .object(o), text: "Image \(f.width)x\(f.height), \(f.png.count) bytes, \(o["link"]?.text ?? "")",
                                    images: [ToolImage(data: f.png, mimeType: f.mime)])
        })

        w.append(ControlTool(
            name: "open_link", title: "Open deep link",
            description: "Opens a deep link of the app like the system does (Top Shelf, openurl): <scheme>://library, ://title/<title_id>, ://series/<key>, ://play/<title_id>?file=<file_id>&position=<s> (without position from the server's state), ://selection, ://server, ://settings, ://playback. The scheme is named by get_settings (app.url_scheme) or the link of get_view_image. Answer like get_view.",
            level: .interaction,
            input: S.object(["url": S.text("Deep link")], required: ["url"]),
            output: S.viewNode, route: Route("POST", "/link"), deadline: .seconds(45)
        ) { a in
            guard let u = a["url"]?.text else { throw ControlError("invalid_request", "url missing.", status: 400) }
            let v = try await app.openLink(u)
            return try result(v, "Now: \(v.display)\(v.title.map { " (\($0))" } ?? "")")
        })

        // MARK: Search and server

        w.append(ControlTool(
            name: "search", title: "Search",
            description: "Searches the files on the device, the recently played addresses and (when connected) the server's catalog. Results carry address or title_id for start_playback. Server titles in its order (relevance) with match_reason, original_title, series and hint as on the library tile.",
            level: .read,
            input: S.object(["text": S.text("Search text, empty = everything"), "limit": S.whole("At most this many results (default 20)", min: 1, max: 200)]),
            output: S.output(["results": S.list(S.hit)], required: ["results"]), route: Route("GET", "/search"), deadline: .seconds(20)
        ) { a in
            let t = try await app.search(a["text"]?.text ?? "", limit: a["limit"]?.whole ?? 20)
            return try result(["results": t], "\(t.count) results")
        })

        w.append(ControlTool(
            name: "list_servers", title: "List servers",
            description: "Media library servers on the network (Bonjour), the configured one and the other paired ones (origin other), with fingerprint, whether connected/paired, server_id, key (for switch_server and preview_server_removal) and traffic_light (reachability: green, yellow, red, grey; the parked ones are probed once without a token for this).",
            level: .read, output: S.output(["servers": S.list(S.serverEntry)], required: ["servers"]), route: Route("GET", "/server"),
            deadline: .seconds(15)
        ) { _ in
            let l = await app.serverList()
            return try result(["servers": l], "\(l.count) servers")
        })

        w.append(ControlTool(
            name: "connect_server", title: "Connect to server",
            description: "Configures a media library server (https://host:port) and checks it via its self-description. fingerprint (SHA-256 from Bonjour) pins the certificate.",
            level: .interaction, role: .manage,
            input: S.object(["address": S.text("https://host:port"), "fingerprint": S.text("SHA-256 of the server certificate, hex")], required: ["address"]),
            output: S.serverEntry, route: Route("POST", "/server"), idempotent: true, deadline: .seconds(20)
        ) { a in
            guard let address = a["address"]?.text else { throw ToolError("address missing") }
            let s = try await app.connectServer(address: address, fingerprint: a["fingerprint"]?.text)
            return try result(s, "Connected to \(s.name) (\(s.address))")
        })

        w.append(ControlTool(
            name: "pair_server", title: "Pair with server",
            description: "Pairing with the configured server: request without code (the server shows a code), then confirm with code. The server's token stays in the app's keychain.",
            level: .interaction, role: .manage,
            input: S.object(["code": S.text("Code the server shows")]),
            output: S.output(["status": S.text()], required: ["status"]), route: Route("POST", "/server/pairing"), deadline: .seconds(20)
        ) { a in
            let e = try await app.pairServer(code: a["code"]?.text)
            return ToolResult(structure: e, text: "Pairing: \(e["status"]?.text ?? "?")")
        })

        w.append(ControlTool(
            name: "switch_server", title: "Switch to another paired server",
            description: "Server choice (stage A, docs/spike-12-multiple-servers.md): makes another paired server (list_servers, origin other) the configured one, like switching on the server_choice screen. A running playback ends; the previous server stays paired with its token; the library empties and loads from the new one (progress, watchlist, cache separate per server). Another server is added with connect_server and pair_server (the previous one is parked, not forgotten). Nothing is merged.",
            level: .interaction, role: .manage,
            input: S.object(["address": S.text("Address or server_id (key from list_servers) of the other server")], required: ["address"]),
            output: S.serverEntry, route: Route("POST", "/server/switch"), idempotent: true, deadline: .seconds(20)
        ) { a in
            guard let address = a["address"]?.text else { throw ToolError("address missing") }
            let s = try await app.switchServer(address: address)
            return try result(s, "Switched to \(s.name) (\(s.address))")
        })

        w.append(ControlTool(
            name: "preview_server_removal", title: "Preview removing a server",
            description: "Preview of what removing a paired server would do (screen server_choice, server_remove:<key>): token, cache, profile choice and not yet reported progress of this server are deleted on the device (pending gives their number); if it was the configured one, the library then shows the next one (next) or none is configured. Changes nothing: removing only works on the screen after confirmation (via the control API 409 confirmation_required). Output keys as the app reports them (probe, name, address, key, server_id, active, pending, cache_bytes, next, text).",
            level: .read, role: .manage,
            input: S.object(["server": S.text("key, server_id or address from list_servers; without: the configured one")]),
            output: S.output(["probe": S.bool(), "name": S.text(), "address": S.text(), "key": S.text(), "server_id": S.text(),
                                "active": S.bool("the configured one (the library shows it)"),
                                "pending": S.whole("not yet reported progress that would be lost"),
                                "cache_bytes": S.whole(), "next": S.object([:], open: true), "text": S.text()],
                               required: ["probe", "name", "address", "active", "text"]),
            route: Route("GET", "/server/removal"), deadline: .seconds(10)
        ) { a in
            let v = try await app.removeServerPreview(a["server"]?.text ?? "")
            return ToolResult(structure: v, text: v["text"]?.text ?? "Preview")
        })

        w.append(ControlTool(
            name: "forget_server", title: "Forget server",
            description: "Forgets the configured server including its token. Back only with a new pairing.",
            level: .destructive, output: S.output(["forgotten": S.bool()], required: ["forgotten"]), route: Route("DELETE", "/server"),
            idempotent: true
        ) { _ in
            try await app.disconnectServer()
            return ToolResult(structure: ["forgotten": true], text: "Server forgotten")
        })

        // MARK: Device, settings, log

        w.append(ControlTool(
            name: "get_device_info", title: "Device and app",
            description: "Self-description: device in protocol format (id, name, kind, platform, capabilities, state), app version, addresses of MCP and REST, TLS fingerprint and the caller's role.",
            level: .read,
            output: S.output([
                "device": S.device,
                "control": S.output(["version": S.text(), "mcp": S.list(S.text()), "api": S.list(S.text()),
                                      "fingerprint": S.text(), "lan": S.bool(), "bonjour": S.text()], required: ["version", "mcp", "api", "lan"]),
                "role": S.text(enumeration: Role.allCases.map(\.rawValue)),
            ], required: ["device", "control", "role"]),
            route: Route("GET", "/device")
        ) { _ in
            let g = await app.device()
            let d = await info()
            let o: JSONValue = ["device": try JSONValue.off(g), "control": try JSONValue.off(d),
                               "role": .text((Caller.current?.access.role ?? .read).rawValue)]
            return ToolResult(structure: o, text: "\(g.name) (\(g.platform)), control API \(d.version)")
        })

        w.append(ControlTool(
            name: "get_settings", title: "Get settings",
            description: "Settings of the app (app.*) and of the control API (control.*, only changeable in the app).",
            level: .read, output: S.output(["settings": S.list(S.settings)], required: ["settings"]),
            route: Route("GET", "/settings")
        ) { _ in
            let l = await app.settings() + (await controlSettings())
            return try result(["settings": l], l.map { "\($0.name)=\($0.value.jsonText())" }.joined(separator: ", "))
        })

        w.append(ControlTool(
            name: "set_setting", title: "Set setting",
            description: "Sets a setting of the app (name from get_settings). control.* (on/off, LAN) can only be changed in the app, so a client cannot open itself further.",
            level: .interaction, role: .manage,
            input: S.object(["name": S.text("e.g. app.autoplay"), "value": ["description": "New value, type as in get_settings"]],
                              required: ["name", "value"]),
            output: S.settings, route: Route("PATCH", "/settings"), idempotent: true
        ) { a in
            guard let name = a["name"]?.text, let value = a["value"] else { throw ToolError("name and value required") }
            if name.hasPrefix("control.") {
                throw ControlError("app_only", "\(name) can only be changed in the app (Settings, API & MCP).", status: 403)
            }
            let e = try await app.setSetting(name, value: value)
            return try result(e, "\(e.name)=\(e.value.jsonText())")
        })

        w.append(ControlTool(
            name: "clear_recent", title: "Clear history",
            description: "Clears the list of recently played addresses.",
            level: .destructive, output: S.output(["cleared": S.bool()], required: ["cleared"]), route: Route("DELETE", "/recent"),
            idempotent: true
        ) { _ in
            await app.clearRecent()
            return ToolResult(structure: ["cleared": true], text: "History cleared")
        })

        w.append(ControlTool(
            name: "get_log", title: "Get log",
            description: "Last lines of the log of app and control API (tool calls, authentication errors, pairings, playback), newest last.",
            level: .read,
            input: S.object(["count": S.whole("Default 50", min: 1, max: 500), "filter": S.text("Only lines containing this text")]),
            output: S.output(["lines": S.list(S.logLine)], required: ["lines"]), route: Route("GET", "/log")
        ) { a in
            let z = Audit.last(a["count"]?.whole ?? 50, filter: a["filter"]?.text)
            return try result(["lines": z], z.suffix(5).map { "\($0.time) \(WireValues.out($0.level, WireValues.logLevel)) \($0.text)" }.joined(separator: "\n"))
        })

        // MARK: Access grants

        let accessGrantJSON: @Sendable (AccessGrant) -> JSONValue = { z in
            var o: [String: JSONValue] = ["id": .text(z.id), "name": .text(z.name), "role": .text(z.role.rawValue),
                                         "created": .text(TimeFormat.text(z.created)),
                                         "origin": .text(WireValues.out(z.origin, WireValues.grantOrigin))]
            if let a = z.expiry { o["expires"] = .text(TimeFormat.text(a)) }
            if let n = accessGrants.usage(z.id) {
                o["last_used"] = .text(TimeFormat.text(n.last))
                if let ad = n.address { o["address"] = .text(ad) }
            }
            return .object(o)
        }

        w.append(ControlTool(
            name: "list_access_grants", title: "List access grants",
            description: "Paired clients with role, expiry and last use (without tokens).",
            level: .read, role: .manage, output: S.output(["access_grants": S.list(S.access)], required: ["access_grants"]),
            route: Route("GET", "/access-grants")
        ) { _ in
            let l = accessGrants.all
            return ToolResult(structure: ["access_grants": .list(l.map(accessGrantJSON))], text: l.map { "\($0.id) \($0.name) (\($0.role.rawValue))" }.joined(separator: ", "))
        })

        w.append(ControlTool(
            name: "set_access_role", title: "Set role of an access grant",
            description: "Changes the role of an access grant (read, control, manage).",
            level: .interaction, role: .manage,
            input: S.object(["id": S.text("Access grant id from list_access_grants"), "role": S.text(enumeration: Role.allCases.map(\.rawValue))],
                              required: ["id", "role"]),
            output: S.access, route: Route("PATCH", "/access-grants/{id}"), idempotent: true
        ) { a in
            guard let id = a["id"]?.text, let r = a["role"]?.text.flatMap(Role.init(rawValue:)) else { throw ToolError("id and role required") }
            try accessGrants.setRole(id, r)
            guard let z = accessGrants.all.first(where: { $0.id == id }) else { throw ToolError("Access grant \(id) missing") }
            return ToolResult(structure: accessGrantJSON(z), text: "\(z.name): \(z.role.rawValue)")
        })

        w.append(ControlTool(
            name: "revoke_access", title: "Revoke access grant",
            description: "Revokes an access grant; its token stops working immediately. The caller's own access grant can be revoked as well.",
            level: .destructive,
            input: S.object(["id": S.text("Access grant id from list_access_grants")], required: ["id"]),
            output: S.access, route: Route("DELETE", "/access-grants/{id}")
        ) { a in
            guard let id = a["id"]?.text else { throw ToolError("id missing") }
            let z = try accessGrants.revoke(id)
            return ToolResult(structure: accessGrantJSON(z), text: "Revoked: \(z.name)")
        })

        w.append(ControlTool(
            name: "renew_token", title: "Renew own token",
            description: "Gives the caller's own access grant a new token with the same role and the same validity from now on; the previous one stops working immediately. Call before it expires (expires is in access_grant); an expired token means pairing again.",
            level: .interaction, role: .read,
            output: S.output(["access_grant": S.access, "token": S.text("New bearer token, shown only this once")], required: ["access_grant", "token"]),
            route: Route("POST", "/tokens/renew")
        ) { _ in
            guard let who = Caller.current else { throw ToolError("No authenticated caller") }
            let (z, token) = try accessGrants.renew(who.access.id)
            Audit.info("\(who.method) token renewed: \(z.name) (\(who.access.id) -> \(z.id))")
            return ToolResult(structure: ["access_grant": accessGrantJSON(z), "token": .text(token)],
                                    text: "New token for \(z.name)\(z.expiry.map { ", valid until " + TimeFormat.text($0) } ?? ""); the old one no longer works.")
        })

        w.append(ControlTool(
            name: "get_pairing", title: "Get pending pairing",
            description: "Whether a pairing is waiting for its PIN right now (the PIN itself is only on the screen).",
            level: .read, role: .manage,
            output: S.output(["pending": S.bool(), "id": S.text(), "device_name": S.text(), "valid_until": S.text(), "failed_attempts": S.whole()],
                               required: ["pending"]),
            route: Route("GET", "/pairing")
        ) { _ in
            guard let o = pairing.pendingRequest else { return ToolResult(structure: ["pending": false], text: "No pairing pending") }
            return ToolResult(structure: ["pending": true, "id": .text(o.id), "device_name": .text(o.deviceName),
                                               "valid_until": .text(TimeFormat.text(o.validUntil)), "failed_attempts": .whole(o.failedAttempts)],
                                    text: "Waiting: \(o.deviceName)")
        })

        w.append(ControlTool(
            name: "cancel_pairing", title: "Cancel pending pairing",
            description: "Discards a waiting pairing (the PIN disappears from the screen).",
            level: .interaction, role: .manage,
            output: S.output(["cancelled": S.bool()], required: ["cancelled"]), route: Route("DELETE", "/pairing"), idempotent: true
        ) { _ in
            let was = pairing.pendingRequest != nil
            pairing.cancel()
            return ToolResult(structure: ["cancelled": .bool(was)], text: was ? "Pairing discarded" : "No pairing pending")
        })

        return ControlCatalog(tools: w)
    }
}

struct Executed: Encodable {
    var receipt: CommandAck
    var state: PlaybackState
    enum CodingKeys: String, CodingKey { case receipt = "receipt", state = "state" }
}

/// Track of a kind by number or language; nil when both are missing. Tracks that cannot play: not_supported.
@MainActor
func choose(_ app: any AppControl, kind: String, track: Int?, language: String?) throws -> TrackInfo? {
    let all = app.tracks().filter { $0.kind == kind }
    let word = kind == "audio" ? "Audio track" : "Subtitle track"
    if let n = track {
        guard let s = all.first(where: { $0.number == n }) else {
            throw ControlError("invalid_request", "\(word) \(n) does not exist (\(all.map { String($0.number) }.joined(separator: ", ")); see list_tracks).", status: 400)
        }
        guard s.playable else { throw ControlError("not_supported", "\(word) \(n) (\(s.codec)) cannot be played on this device: \(s.details)") }
        return s
    }
    guard let language, !language.isEmpty else { return nil }
    let matching = all.filter { Language.equal($0.language, language) }
    guard !matching.isEmpty else {
        throw ControlError("not_found", "No \(word.lowercased()) in \(language) (available: \(Set(all.map(\.language)).sorted().joined(separator: ", "))).", status: 404)
    }
    // Default track first, then not forced ones (who picks a language wants the full text); otherwise track order
    let rank = { (s: TrackInfo) in (s.standard ? 0 : 2) + (s.forced == true ? 1 : 0) }
    guard let s = matching.filter(\.playable).enumerated().sorted(by: { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) })
        .first?.element else {
        throw ControlError("not_supported", "\(word) in \(language) only exists as \(matching.map(\.codec).joined(separator: ", ")), which cannot be played here.")
    }
    return s
}

func result<T: Encodable>(_ value: T, _ text: String) throws -> ToolResult {
    ToolResult(structure: try JSONValue.off(value), text: text)
}

/// Arguments into a type; errors as tool errors with the field path.
func readInto<T: Decodable>(_ a: JSONValue, _ type: T.Type) throws -> T {
    do { return try a.asValue(T.self) } catch let f as DecodingError {
        func path(_ p: [CodingKey]) -> String { p.isEmpty ? "(root)" : p.map(\.stringValue).joined(separator: ".") }
        switch f {
        case .keyNotFound(let k, let c): throw ToolError("Argument \(path(c.codingPath + [k])) missing.")
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c):
            throw ToolError("Argument \(path(c.codingPath)) does not fit: \(c.debugDescription)")
        @unknown default: throw ToolError("Arguments do not fit: \(f)")
        }
    }
}

func clock(_ s: Double) -> String {
    let t = Int(s.isFinite ? max(0, s) : 0)
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

extension ControlCatalog {
    /// Fields of `screenCapture`/`get_view_image` that REST names as headers next to the image.
    static let imageHeader = ["hint": "X-Image-Hint", "duration_ms": "X-Image-Ms", "main_thread_ms": "X-Image-Main-Thread-Ms",
                              "parts": "X-Image-Parts"]

    static func imageStructure(_ f: Screenshot) -> [String: JSONValue] {
        var o: [String: JSONValue] = ["mime": .text(f.mime), "width": .whole(f.width), "height": .whole(f.height),
                                     "png_base64": .text(f.png.base64EncodedString())]
        if let h = f.hint { o["hint"] = .text(h) }
        if let b = f.display { o["screen"] = .text(b) }
        if let k = f.scale { o["scale"] = .number(k) }
        if let b = f.displayPixels { o["display_pixels"] = .text(b) }
        if let d = f.durationMs { o["duration_ms"] = .number((d * 10).rounded() / 10) }
        if let d = f.mainThreadMs { o["main_thread_ms"] = .number((d * 10).rounded() / 10) }
        if let t = f.parts { o["parts"] = .text(t) }
        return o
    }
}
