import CineviaProtocol

/// JSON schemas of the tools. What exists in the protocol (PlaybackState, ControlCommand, Device, Capabilities,
/// CommandAck) is written here in the same form as in protocol/openapi.yaml; a test checks the fields against the
/// types from CineviaProtocol.
public enum Schemas {
    static func object(_ e: [String: JSONValue], required: [String] = [], open: Bool = false) -> JSONValue {
        var o: [String: JSONValue] = ["type": "object", "properties": .object(e)]
        if !required.isEmpty { o["required"] = .list(required.sorted().map { .text($0) }) }
        if !open { o["additionalProperties"] = false }
        return .object(o)
    }

    /// Output: unknown fields are allowed (extensibility within v2).
    static func output(_ e: [String: JSONValue], required: [String]) -> JSONValue { object(e, required: required, open: true) }

    static func list(_ items: JSONValue, _ description: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": "array", "items": items]
        if let description { o["description"] = .text(description) }
        return .object(o)
    }

    static func text(_ description: String? = nil, enumeration: [String]? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": "string"]
        if let description { o["description"] = .text(description) }
        if let enumeration { o["enum"] = .list(enumeration.map { .text($0) }) }
        return .object(o)
    }

    static func number(_ description: String? = nil, min: Double? = nil, max: Double? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": "number"]
        if let description { o["description"] = .text(description) }
        if let min { o["minimum"] = .number(min) }
        if let max { o["maximum"] = .number(max) }
        return .object(o)
    }

    static func whole(_ description: String? = nil, min: Int? = nil, max: Int? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": "integer"]
        if let description { o["description"] = .text(description) }
        if let min { o["minimum"] = .whole(min) }
        if let max { o["maximum"] = .whole(max) }
        return .object(o)
    }

    static func bool(_ description: String? = nil) -> JSONValue {
        description.map { ["type": "boolean", "description": .text($0)] } ?? ["type": "boolean"]
    }

    public static let empty: JSONValue = object([:])

    // MARK: From protocol/openapi.yaml

    /// `PlaybackState` (no `null` at the top level: the app always has a state).
    public static let playbackState: JSONValue = output([
        "status": text(enumeration: PlaybackStatus.known.map(\.rawValue)),
        "title_id": ["type": ["string", "null"]],
        "file_id": ["type": ["string", "null"]],
        "position": ["type": ["number", "null"], "description": "Seconds"],
        "duration": ["type": ["number", "null"], "description": "Seconds"],
        "audio_track": ["type": ["integer", "null"]],
        "subtitle_track": ["type": ["integer", "null"]],
        "message": ["type": ["string", "null"], "description": "With status error"],
        "volume": ["type": ["number", "null"], "minimum": 0, "maximum": 1],
        "time": text("RFC 3339, UTC"),
    ], required: ["status", "time"])

    /// `ControlCommand`.
    public static let controlCommand: JSONValue = object([
        "command": text("pause, next, stop, jump (position), relative (seconds), chapters (chapters), audio_track (track), subtitles (track, without = off), volume (value)",
                       enumeration: DeviceCommand.known.map(\.rawValue)),
        "position": number("With jump: target in seconds", min: 0),
        "seconds": number("With relative: forward (+) or back (-)"),
        "chapters": whole("With chapters: number (1-based, see list_chapters)", min: 1),
        "track": ["type": ["integer", "null"], "description": "With audio_track/subtitles: track number from list_tracks; with subtitles without track (or null) off"],
        "value": number("With volume: 0 to 1", min: 0, max: 1),
    ], required: ["command"])

    public static let commandReceipt: JSONValue = output([
        "command_id": text(), "device_id": text(), "delivered_at": text("RFC 3339, UTC"),
    ], required: ["command_id", "device_id", "delivered_at"])

    public static let capabilities: JSONValue = output([
        "container": list(text()), "video": list(text()), "hdr": list(text()), "audio": list(text()),
        "audio_pass_through": list(text()), "subtitles": list(text()),
        "max_bitrate": ["type": ["integer", "null"]],
        "max_resolution": ["type": ["object", "null"], "properties": ["width": ["type": "integer"], "height": ["type": "integer"]]],
        "frame_rates": list(["type": "number"]),
    ], required: ["container", "video", "audio"])

    public static let device: JSONValue = output([
        "id": text(), "name": text(), "kind": text(enumeration: DeviceKind.known.map(\.rawValue)), "platform": text(),
        "connected": bool(), "last_connected": ["type": ["string", "null"]], "controllable": bool(),
        "capabilities": capabilities, "state": playbackState,
    ], required: ["id", "name", "kind", "platform", "connected"])

    // MARK: Own types (facade)

    static let track: JSONValue = output([
        "number": whole(), "kind": text(enumeration: ["video", "audio", "subtitle", "other"]), "codec": text(),
        "language": text(), "name": text(), "default": bool(), "playable": bool(), "selected": bool(), "details": text(),
        "source": text("Subtitles only: container (in the file), server_images (PNG from the server), file (subtitle file next to the movie, track from 10001)",
                       enumeration: ["container", "server_images", "file"]),
        "forced": bool("Subtitles only: only foreign-language passages (forced)"),
        "sdh": bool("Subtitles only: for the deaf and hard of hearing"),
        "file": text("Subtitle files only: name next to the movie"),
        "recognized": bool("Subtitle files only: recognized by the server via OCR from an image track (recognize_subtitles, ….ocr.vtt)"),
    ], required: ["number", "kind", "codec", "language", "default", "playable", "selected", "details"])

    static let smoothing: JSONValue = output([
        "mode": text("Request; automatic is the default", enumeration: SmoothingState.wireRequestableModes),
        "active": text(enumeration: SmoothingState.wireModes),
        "problem": text("Why smoothing does not apply"), "available": list(text(enumeration: SmoothingState.wireModes)),
        "selected": text("Mode of the current playback", enumeration: SmoothingState.wireModes),
        "automatic": bool("Chosen automatically"), "reason": text("Why this mode (probe, budget, HDR, Dolby Vision)"),
        "idle": bool("Fallback to the original rate, restart after 2 quiet minutes"),
        "probe_running": bool(), "probe_device": text(), "probe_system": text(),
        "probe": list(object([
            "mode": text(enumeration: SmoothingState.wireModes), "class": text("720p, 1080p, 2160p; 2160p@1080p and 2160p@720p: 4K source at working size, measured with downscaling and upscaling (from probe 4); 540p measurement only (working size, high_quality on slow devices)", enumeration: ["540p", "720p", "1080p", "2160p", "2160p@1080p", "2160p@720p"]),
            "runnable": bool(), "ms": number("Per frame pair in the probe (from probe 3 median of the three block means)"),
            "ms_blocks": list(number(), "Block means of the probe (from probe 3, 8 calls each after warm-up)"),
            "warmup_calls": whole("Unscored warm-up calls (at least 4 and 0.5 s)"),
            "ms_scaling": number("Rows 2160p@…: share of downscaling (one source frame) and upscaling (two intermediate frames) in ms"), "ms_running": number("Mean per pair of the last healthy playback"),
            "ms_running_since": text("Time of ms_running (ISO 8601); valid until the device restarts, at most 7 days"),
            "ms_running_discarded": text("Last discarded running measurement with reason (display hidden, audio problem, load, emergency mode, idle share, aged)"),
            "realtime": bool("Real time for 23.976 frames/s"), "ten_bit": bool("Keeps 10 bit (HDR10)"), "reason": text(),
        ], required: ["mode", "class", "runnable", "realtime", "ten_bit"]), "Smoothing probe of this device"),
        "power": object([
            "low_power_mode": bool(), "battery_percent": whole("Charge, missing when unknown"), "on_power": bool("Charging or full"),
            "reason": text("iPhone/iPad: low power mode or battery below 20 % without power, then no smoothing or idle"),
            "idle": bool("Converter idles because of power, restarts when the condition ends"),
        ], required: ["low_power_mode", "idle"]),
        "power_saving": object([
            "display": text("Why nobody sees the picture (window hidden, screen off, app in the background); missing: visible"),
            "thermal": text("Thermal state of the device; serious and critical: idle", enumeration: ["nominal", "fair", "serious", "critical", "?"]),
            "reasons": list(text(), "All reasons for idling without fallback (display, thermal, power); empty: none"),
            "idle": bool("Converter idles because of this (source frames, no processor); restarts without reopening once no reason is left"),
        ], required: ["thermal", "reasons", "idle"]),
    ], required: ["mode", "active", "available"])

    static let chapters: JSONValue = output([
        "number": whole("1-based"), "title": text(), "start": number("Seconds"), "end": number("Seconds"),
    ], required: ["number", "start"])

    static func frame(_ description: String) -> JSONValue {
        var o = output(["x": number("Points, origin top left"), "y": number(), "width": number(), "height": number()],
                        required: ["x", "y", "width", "height"])
        if case .object(var e) = o { e["description"] = .text(description); o = .object(e) }
        return o
    }

    static let viewNode: JSONValue = output([
        "screen": text("server = server choice (found on the network, address, connect); server_state = Settings > server status "
                       + "with sources and their links; server_choice = paired servers with traffic light",
                       enumeration: ["selection", "server", "library", "series", "title", "playback", "settings", "control",
                                     "jobs", "not_playable", "damaged", "performance", "server_state", "server_choice", "profile_picker", "restore",
                                     "setup"]),
        "revealed": list(text(), "Revealed parts, e.g. bedienung, tracks, pairing"),
        "focus": text("Element with focus (tvOS: focus engine) or last activated"),
        "elements": list(output([
            "id": text("For navigate (activate, select, focus)"),
            "kind": text(enumeration: ["button", "entry", "text_field", "toggle", "text"]),
            "text": text(), "enabled": bool(), "details": text("Extra: year, runtime, playability …"),
            "frame": frame("Rectangle in the window, when the view reports it and the element lies in the window (build 12)"),
        ], required: ["id", "kind", "text", "enabled"])),
        "focus_frame": frame("Rectangle of the focused element in the window (tvOS: focus engine; build 12)"),
        "window_width": number("Window in points: reference for frame and focus_frame, area of the image from get_view_image"),
        "window_height": number("Points"),
        "width": number("Points"), "height": number("Points"),
        "title": text("Heading of the screen"),
        "path": list(text(), "Way there, e.g. selection, library, title:tit-7"),
        "selection": text("Highlighted element"),
        "search": text("Search text of the library"),
        "more": bool("More entries with load_more"),
        "hint": text("Loading, server error …"),
    ], required: ["screen", "revealed", "elements", "width", "height"])

    static let hit: JSONValue = output([
        "kind": text(enumeration: ["file", "recent", "title"]), "name": text(),
        "address": text("For start_playback.address"), "title_id": text("For start_playback.title_id"), "year": whole(),
        "match_reason": text("Only server titles with search text: what the search matched (the server's match_reason; open list of values)"),
        "original_title": text(), "series": text("Episode: series and SxxEyy"),
        "hint": text("Hint as on the tile (original title, cast, director, episode of a series, ...); missing for matches in the title"),
    ], required: ["kind", "name"])

    static let serverEntry: JSONValue = output([
        "name": text(), "address": text(), "origin": text(enumeration: ["bonjour", "configured", "other"]),
        "fingerprint": text("SHA-256 of the TLS certificate"), "connected": bool(), "paired": bool(),
        "device_id": text("Id of this device at the server"),
        "server_path": text("Commands via the server: connecting, connected, disconnected (…), paused (…), rejected (…), off"),
        "server_id": text("Id of the server (GET /server), when known"),
        "key": text("For switch_server and preview_server_removal: server_id, otherwise address"),
        "traffic_light": text("Reachability of paired servers", enumeration: ["green", "yellow", "red", "grey"]),
    ], required: ["name", "address", "origin", "connected", "paired"])

    static let settings: JSONValue = output([
        "name": text(), "value": [:], "type": text(enumeration: ["boolean", "integer", "number", "string"]),
        "description": text(), "editable": bool("false: only changeable in the app"),
    ], required: ["name", "value", "type", "description", "editable"])

    static let access: JSONValue = output([
        "id": text(), "name": text(), "role": text(enumeration: (Role.allCases + [.remote]).map(\.rawValue)),
        "created": text(), "expires": text(), "origin": text(enumeration: ["pairing", "app", "start"]),
        "last_used": text(), "address": text(),
    ], required: ["id", "name", "role", "created", "origin"])

    static let logLine: JSONValue = output([
        "time": text(), "level": text(enumeration: ["info", "warning", "error"]), "text": text(),
    ], required: ["time", "level", "text"])

    static let offset = output(["audio_ms": whole("Audio offset, positive = later"), "subtitle_ms": whole("Subtitle offset, positive = later"),
                                  "version_key": text("Key under which the offset is remembered"), "saved": bool(),
                                  "on_server": bool("Version from the server: the offset is stored there (for all devices); false = the server does not know it, local only"),
                                  "min_ms": whole(), "max_ms": whole(), "step_ms": whole()],
                                 required: ["audio_ms", "subtitle_ms", "saved"])

    static let subtitleStyle = object(["size": number(), "color": text(), "background": text(), "position": text(), "image_size": number()], open: true)
    static let subtitleAppearance = output(["effective": subtitleStyle, "source": object([:], open: true), "system": subtitleStyle,
                                             "setting": subtitleStyle, "playback": subtitleStyle],
                                            required: ["effective", "source"])

    static let smoothingComparison = output([
        "off": bool("Intermediate frames currently off (comparison)"),
        "mode": text("Mode of the converter", enumeration: SmoothingState.wireModes),
        "working_size": text("Working size of the processor, missing at source size"),
        "processor_ms": number("Processor time per frame pair, moving (0 before the first call)"),
        "processor_ms_mean": number("Processor time per frame pair, mean since creation"),
        "output_fps": number("Output rate with intermediate frames"), "source_fps": number("Frame rate of the source"),
        "idle": bool("Smoothing idles anyway (power saving, fallback)"), "problem": text(),
        "switch_count": whole("Switches with this converter"), "overlay": text("Text over the picture")],
        required: ["off", "mode", "processor_ms", "processor_ms_mean", "idle", "switch_count", "overlay"])
    static let sleepTimer = output(["active": bool(), "kind": text(enumeration: ["minutes", "chapter_end", "title_end"]),
                                     "remaining_s": number("Seconds until stopping"), "ends_at": text("ISO 8601")], required: ["active"])
    static let pictureInPicture = output(["supported": bool("Platform and device support picture in picture"),
                                           "possible": bool("Can start now"), "active": bool(),
                                           "automatic": bool("iOS: start when switching to the home screen"),
                                           "error": text("Last error when starting")],
                                          required: ["supported", "possible", "active", "automatic"])
}
