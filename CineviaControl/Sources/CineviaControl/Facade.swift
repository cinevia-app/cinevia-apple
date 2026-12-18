import CineviaProtocol
import Foundation

/// What the app offers the control API. The app implements it once (on the main thread) and calls the same
/// functions as its user interface; the catalog only knows this protocol.
///
/// The app throws domain errors as `ControlError` (or `ToolError` from CineviaMCP); clients get them as a tool
/// result with `isError` or as a REST problem.
///
/// Arguments and results are wire data of the control API (`/api/v2`, English). Some implementations still use
/// German values internally (smoothing modes, key names, sleep timer kinds); the catalog translates them at the
/// boundary, see `WireValues`.
@MainActor
public protocol AppControl: AnyObject, Sendable {
    /// Self description in protocol format (`Device`, with capabilities and playback state).
    func device() -> Device
    func state() -> PlaybackState
    func tracks() -> [TrackInfo]
    func chapters() -> [ChapterInfo]
    /// Engine numbers (PlaybackDiagnostics) as JSON.
    func diagnosis() async -> JSONValue
    /// Own audio path (Dolby Digital decoded in the engine, `app.ton_pcm`/`-audio-pcm`) as a sentence for get_state;
    /// nil = the system's audio path
    func ownAudioPath() -> String?

    /// Starts playback. Returns as soon as the source is open (or fails).
    func start(_ job: PlaybackRequest) async throws -> PlaybackState
    /// A command like `POST /devices/{id}/commands` at the server (one command, two paths).
    func control(_ command: ControlCommand) async throws -> PlaybackState
    /// Motion smoothing of the engine (interpolated frames): requested and active mode, available modes.
    func smoothing() -> SmoothingState
    /// Mode from `SmoothingState.requestableModes` (internal names); unavailable modes: ControlError `not_supported`.
    func setSmoothing(_ mode: String) async throws -> SmoothingState
    /// A/B comparison for visual checks (test builds only): interpolated frames off or on again, without restart, with
    /// an overlay. Without playback `nothing_playing`, without running smoothing `not_possible`, in release
    /// `test_mode_only`.
    func toggleSmoothing() async throws -> SmoothingComparisonState
    /// Playback rate 0.75 to 2 (pitch is kept). Not a protocol command, hence its own tool.
    func setSpeed(_ rate: Double) async throws -> PlaybackState
    /// Selected playback rate (1 = normal).
    func speed() -> Double
    /// Audio and subtitle offset of the current playback (stored per version). Without playback: nothing_playing.
    func offset() throws -> OffsetState
    /// Set offsets (nil = unchanged), milliseconds, 10 ms steps, ±5000; stored per version.
    func setOffset(audioMs: Int?, subtitleMs: Int?) async throws -> OffsetState
    /// tvOS Top Shelf: the "Continue watching" snapshot (entries with deep links and posters); otherwise not_supported.
    func topShelf() throws -> JSONValue
    /// Sleep timer: state (off, after minutes, at chapter or title end).
    func sleepTimer() -> SleepTimerState
    /// Exactly one: `minutes` (1 to 600), `to` (chapter_end, title_end) or `off`.
    func setSleepTimer(minutes: Int?, to: String?, off: Bool) throws -> SleepTimerState
    /// Diagnostics overlay (HUD) on/off, for this launch only; result `on` and the HUD numbers (`values`).
    func setDiagnosticsDisplay(on: Bool) async -> JSONValue
    /// Frame edges check (finding Apple TV 15): settings (active, pattern, offset_x/_y, size), position of layer and
    /// picture, margins, clipped parts, shown picture, screen
    func frameEdges() async -> JSONValue
    /// Order: switch on, `reset` (default, also the stored correction), the given values, `save`
    /// (overscan compensation per device, Engine task 36), switch off (drops unsaved values)
    func setPictureEdges(active: Bool?, pattern: Bool?, offsetX: Double?, offsetY: Double?, size: Double?,
                          reset: Bool, save: Bool) async -> JSONValue
    /// Diagnostics as one file (stutter log, cadence, listening test, feedback attachment, rest of the diagnostics): with
    /// `path` (macOS only) written there, otherwise in the result (`content`). Result: `file_name`, `bytes`, `path` or
    /// `content`.
    func exportDiagnostics(path: String?) async throws -> JSONValue
    /// Picture in picture (iOS, macOS): state; tvOS reports supported = false.
    func pictureInPicture() -> PictureInPictureState
    /// Picture in picture on or off; automatic (iOS): start by itself when switching to the home screen. tvOS: not_supported.
    func setPictureInPicture(on: Bool?, automatic: Bool?) async throws -> PictureInPictureState
    /// Subtitle appearance: effective, from the system (MACaptionAppearance), the setting and the current playback.
    func subtitleAppearance() -> SubtitleAppearance
    /// Set fields (wire names, `SubtitleStyleValues.fields`); text "system" or "default" takes the value of the next
    /// layer. `persistent`: the setting, otherwise only the current playback.
    func setSubtitleAppearance(_ values: [String: JSONValue], persistent: Bool) throws -> SubtitleAppearance
    func waitQueue() -> [String]

    /// What the user interface shows right now, as numbers and identifiers (no image).
    func viewNode() -> ViewState
    func navigate(_ target: Navigation) async throws -> ViewState
    /// Move the focus by one element in a direction (`move_focus`; internal names as in
    /// `WireValues.direction`), the replacement for the arrows of the remote. Result: direction, before, focus, moved,
    /// mode, focus_frame, hint.
    func moveFocus(_ direction: String) async throws -> JSONValue
    /// Angle of the current playback (Blu-ray, DVD): angle, angle_count, error. With `angle` (from 1) switch and continue
    /// at the same position; 409 nothing_playing without playback, 409 no_angles with one angle, 400 out of range.
    func selectAngle(_ angle: Int?) async throws -> JSONValue
    /// A playback key like on the keyboard (Mac, iPad); internal names as in `WireValues.key` plus f, escape,
    /// s, a, i. Returns what the key did (key, effect, volume, audio_track, subtitle_track, fullscreen, hud).
    func pressKey(_ key: String) async throws -> JSONValue
    /// Age rating: level (null = off), show_without_fsk, pin_set, numbers from the server, unlocked titles.
    func ageRating() async -> JSONValue
    /// With PIN: wire fields of `set_age_rating` (level, off, show_unrated, new_pin, pin). Errors wrong_pin (403),
    /// pin_locked (429), pin_required (400).
    func setAgeRating(_ values: JSONValue) async throws -> JSONValue
    /// Unlock a locked title with the PIN for this launch.
    func unlockTitle(_ title: String, pin: String) throws -> JSONValue
    /// Profiles at the server: snapshot (da, not_supported, unknown, error), profile (profile_id, name, color, symbol,
    /// fsk, pin, standard, active), active, card (profile picker open), selected, switch. Reloads.
    func profile() async -> JSONValue
    /// Select this device's profile (PATCH /me); a profile with PIN needs pin (the server checks: 403 pin_wrong,
    /// 429 pin_locked). Without an id and with card: true show the "Who's watching?" card.
    func selectProfile(_ id: String?, pin: String?, map: Bool) async throws -> JSONValue
    /// Jobs of the server: snapshot, items (job_id, kind, title_id, status, progress, space, remaining_time, message,
    /// own); with a title only that title's jobs and the state of the "Transcode DVD" card (convert). Reloads.
    func jobs(title: String?) async throws -> JSONValue
    /// Create a convert_video job for the title's DVD (POST /jobs, server right maintain); returns the job
    func createJobOn(title: String, file: String?) async throws -> JSONValue
    /// Create an recognize_subtitles job for a picture track (PGS, VobSub) of a file (POST /jobs, server right
    /// maintain, server from ad55d70); returns the job like list_jobs (with track, language)
    func createDetectTask(file: String, track: Int, language: String?) async throws -> JSONValue
    /// Batch of convert_video (POST /jobs/batch, server right maintain): title_ids or series_id (with season only that
    /// season); returns new, text, items (like list_jobs) and rejected (title_id, reason, reason_code)
    func createTasks(title: [String]?, series: String?, season: Int?) async throws -> JSONValue
    /// DVDs that still need transcoding for this device (GET /titles?conversion=possible): count, titles
    func pendingTranscodes() async throws -> JSONValue
    /// Enqueue all DVDs (POST /jobs/enqueue, server right maintain): probe only counts (preview like the app's sheet),
    /// otherwise creates; returns possible, new, remaining, movies, episodes, hours, lines, skipped, rejected
    func enqueueDVDs(probe: Bool) async throws -> JSONValue
    /// State of the queue (GET /jobs/overview): count, video, next_start, waiting_on, remaining_time, lines
    func jobsOverview() async throws -> JSONValue
    /// Transcoder settings (GET /settings, server right manage of the app's access)
    func transcoderSettings() async throws -> JSONValue
    /// Change transcoder settings (PATCH /settings); only the given fields, JSON null switches off
    func setTranscoderSettings(_ change: [String: JSONValue]) async throws -> JSONValue
    /// Cancel an own waiting or running job (DELETE /jobs/{id}); returns the list afterwards
    func cancelTask(_ id: String) async throws -> JSONValue
    /// Retry a job after an error or cancellation (POST /jobs/{id}/retry, server right maintain); returns new
    /// (the new or already open job) and the list afterwards
    func retryTask(_ id: String) async throws -> JSONValue
    /// Titles that cannot be played (GET /titles?available=false), like Settings > Unavailable: snapshot, count, filter
    /// (server knows ?available=), per_reason, items (title_id, title, year, reason, text). Reloads.
    func notAvailable() async throws -> JSONValue
    /// Connection to the paired server (server gone and back): state (connected, separated, checking), last_error,
    /// seit, next_attempt(_in), attempts, interruptions, return, last_duration, rejected, progress_pending, playback
    /// (reconnect of the engine). `check`: probe now instead of on schedule.
    func connection(check: Bool) async throws -> JSONValue
    /// State of the server (GET /server): name, version, software, protocol, traffic_light (calm, busy, overloaded,
    /// unknown) with traffic_light_reason, last and last_values, app_version, backup (snapshot, daily, last, may_change)
    func serverStatus() async throws -> JSONValue
    /// Set the server's daily backup ("HH:MM") or switch it off (nil); server right manage. Returns the backup
    func setBackup(_ time: String?) async throws -> JSONValue
    /// Read the server's self update (`now`: let it check first) or install the offered version
    func serverUpdate(now: Bool) async throws -> JSONValue
    /// `despiteStream`: do not wait for running streams to end (`ignore_streams`; the restart is announced)
    func installServerUpdate(version: String, despiteStream: Bool) async throws -> JSONValue
    /// Default channel (Engine task 36): default and fingerprint of the app, with a server also its channel, trust and
    /// certificate (`matches`: the certificate shows the app's fingerprint)
    func updateChannel() async -> JSONValue
    /// Set/remove the app's fingerprint; `confirmOnServer`: store it at the server as channel trust
    func setUpdateChannel(fingerprint: String?, reset: Bool, confirmOnServer: Bool) async throws -> JSONValue
    /// Sources of the server (GET /sources, per source GET /sources/{id}): snapshot, may_cleanup, items (id, name,
    /// kind, reachable, files, last_scanned, orphaned_sidecars, orphaned); `preview`: clean-up as a preview per
    /// source with orphaned sidecars (?probe=1, changes nothing)
    func sources(preview: Bool) async throws -> JSONValue
    /// Findings of a source (GET /sources/{id}/findings, server right manage), read only: counters and per finding
    /// path, reason, title, candidate, suggestion with text in the app's language
    func getSourceFindings(_ source: String) async throws -> JSONValue
    /// Watchlist of the device account: available, items (title_id, title, year), newest first
    func watchlist() async throws -> JSONValue
    /// Add (on) or remove; server without watchlist 409 no_watchlist, unknown title 404
    func setWatchlist(_ title: String, _ on: Bool) async throws -> JSONValue
    /// Change the matching of a title like the form on the detail page (opens the title): `fields` with the wire keys
    /// title, year, kind (movie/episode), series, season, episode; fields not given stay as prefilled. Without server
    /// right maintain 403, invalid input 400. Returns title_id, status, identity, message, undo_available
    func changeMatching(_ title: String, _ fields: [String: JSONValue]) async throws -> JSONValue
    /// Next episode: setting, candidate for the current episode (or reason), visible card with remaining time
    func nextEpisode() async -> JSONValue
    /// Card at the end of an episode: now (play now) or cancel; without a card 409 no_card
    func controlNextEpisode(_ action: String) async throws -> JSONValue
    /// Setup notices (tvOS: match content, HDR output) and state of display matching
    func setup() async -> JSONValue
    /// action: show, later, check, never_ask, ask_again. Error unknown_notice (404).
    func confirmNotice(_ id: String, action: String) async throws -> JSONValue
    /// Filter the library (server filter, like the filter bar): nil = unchanged. Returns the library afterwards.
    func setLibraryFilter(_ filter: LibraryFilter) async throws -> ViewState
    /// PNG of the own window, where the platform allows it.
    func screenCapture(maxWidth: Int?) async throws -> Screenshot
    /// Image of the view in a chosen size, with the deep link to the shown view (`get_view_image`).
    func viewImage(_ choice: ImageChoice) async throws -> Screenshot
    /// Deep link to the view shown right now (URL scheme of the app).
    func viewLink() -> String
    /// Open a deep link like the system (Top Shelf, openurl); returns the view afterwards.
    func openLink(_ link: String) async throws -> ViewState

    /// Local files, recently played addresses and (when connected) the server's catalog.
    func search(_ text: String, limit: Int) async throws -> [Hit]

    func serverList() async -> [ServerEntry]
    func connectServer(address: String, fingerprint: String?) async throws -> ServerEntry
    /// Without code: request pairing at the server (the server shows the code). With code: confirm.
    func pairServer(code: String?) async throws -> JSONValue
    func disconnectServer() async throws
    /// Switch to another paired server (server choice, stage A; address or `server_id`); the previous one stays
    /// paired, a running playback ends
    func switchServer(address: String) async throws -> ServerEntry
    /// Preview: what removing a paired server would do. Removing itself only happens on screen after confirmation.
    func removeServerPreview(_ identifier: String) async throws -> JSONValue

    /// Settings of the app (without those of the control API; the package manages them itself).
    func settings() -> [Setting]
    func setSetting(_ name: String, value: JSONValue) throws -> Setting
    func clearRecent()
}

/// Domain error of the app with a stable code (REST `code`, MCP error data `code`).
public struct ControlError: Error, Sendable, Equatable {
    /// Stable code, the same on the wire (REST problem `code`, MCP error data)
    public var code: String
    public var message: String
    /// HTTP status for REST; 422 = understood, but not executable.
    public var status: Int
    /// Server message as a code with values (`detail_code`, `detail_values`; protocol/messages.md), so the user
    /// interface can translate it. `message` stays the text for the control API and logs.
    public var serverMessage: Message?
    /// Text already translated for the user interface (set by the app), otherwise nil.
    public var display: String?
    /// With 429: seconds until the next attempt (REST `Retry-After`).
    public var waitS: Int?

    public init(_ code: String, _ message: String, status: Int = 422, serverMessage: Message? = nil, display: String? = nil,
                waitS: Int? = nil) {
        self.waitS = waitS
        self.code = code
        self.message = message
        self.status = status
        self.serverMessage = serverMessage
        self.display = display
    }

    public static func notAvailable(_ was: String) -> ControlError {
        .init("not_supported", "\(was) is not available on this platform.", status: 501)
    }
}

// MARK: - Data types

public struct TrackInfo: Codable, Sendable, Equatable {
    public var number: Int
    /// video, audio, subtitles, other (internal; on the wire video, audio, subtitle, other)
    public var kind: String
    public var codec: String
    public var language: String
    public var name: String?
    public var standard: Bool
    public var playable: Bool
    public var selected: Bool
    public var details: String
    /// Subtitles only: `container` (in the file), `server_frames` (PNG from the server), `file` (subtitle file next to
    /// the movie, track from 10001, `GET /files/{id}/subtitles`); on the wire container, server_images, file
    public var source: String?
    /// Subtitles only: only captions for foreign-language parts (forced)
    public var forced: Bool?
    /// Subtitles only: for the hard of hearing (SDH, so far only from the name of a subtitle file)
    public var sdh: Bool?
    /// Subtitle files only: name next to the movie ("Film (2001).de.srt")
    public var file: String?
    /// Subtitle files only: recognized by the server via OCR from a picture track (`recognize_subtitles`, name
    /// `….ocr.vtt`); may contain reading errors
    public var detected: Bool?

    public init(number: Int, kind: String, codec: String, language: String, name: String? = nil, standard: Bool,
                playable: Bool, selected: Bool, details: String, source: String? = nil, forced: Bool? = nil,
                sdh: Bool? = nil, file: String? = nil, detected: Bool? = nil) {
        self.detected = detected
        self.source = source
        self.forced = forced
        self.sdh = sdh
        self.file = file
        self.number = number
        self.kind = kind
        self.codec = codec
        self.language = language
        self.name = name
        self.standard = standard
        self.playable = playable
        self.selected = selected
        self.details = details
    }

    enum CodingKeys: String, CodingKey {
        case number = "number", kind = "kind", codec, language = "language", name, standard = "default", playable
        case selected = "selected", details, source = "source", forced = "forced", sdh, file = "file", detected = "recognized"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.decode(Int.self, forKey: .number)
        kind = WireValues.into(try c.decode(String.self, forKey: .kind), WireValues.trackKind)
        codec = try c.decode(String.self, forKey: .codec)
        language = try c.decode(String.self, forKey: .language)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        standard = try c.decode(Bool.self, forKey: .standard)
        playable = try c.decode(Bool.self, forKey: .playable)
        selected = try c.decode(Bool.self, forKey: .selected)
        details = try c.decode(String.self, forKey: .details)
        source = try c.decodeIfPresent(String.self, forKey: .source).map { WireValues.into($0, WireValues.trackSource) }
        forced = try c.decodeIfPresent(Bool.self, forKey: .forced)
        sdh = try c.decodeIfPresent(Bool.self, forKey: .sdh)
        file = try c.decodeIfPresent(String.self, forKey: .file)
        detected = try c.decodeIfPresent(Bool.self, forKey: .detected)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(number, forKey: .number)
        try c.encode(WireValues.out(kind, WireValues.trackKind), forKey: .kind)
        try c.encode(codec, forKey: .codec)
        try c.encode(language, forKey: .language)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(standard, forKey: .standard)
        try c.encode(playable, forKey: .playable)
        try c.encode(selected, forKey: .selected)
        try c.encode(details, forKey: .details)
        try c.encodeIfPresent(source.map { WireValues.out($0, WireValues.trackSource) }, forKey: .source)
        try c.encodeIfPresent(forced, forKey: .forced)
        try c.encodeIfPresent(sdh, forKey: .sdh)
        try c.encodeIfPresent(file, forKey: .file)
        try c.encodeIfPresent(detected, forKey: .detected)
    }
}

public struct ChapterInfo: Codable, Sendable, Equatable {
    /// 1-based, like `ControlCommand.chapters`.
    public var number: Int
    public var title: String?
    public var start: Double
    public var end: Double?

    public init(number: Int, title: String?, start: Double, end: Double?) {
        self.number = number
        self.title = title
        self.start = start
        self.end = end
    }

    enum CodingKeys: String, CodingKey { case number = "number", title = "title", start, end = "end" }
}

/// What should be played. Exactly one source.
public struct PlaybackRequest: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// File, URL, .mpls or Blu-ray folder (via HTTP with "/" at the end).
        case address(String)
        /// Title from the connected server (`title_id`, optionally `file_id`).
        case title(id: String, file: String?)
        /// Several addresses one after another.
        case playlist([String])
    }

    public var source: Source
    /// Seconds; nil = from the start.
    public var position: Double?
    public var audioTrack: Int?
    /// Preferred audio language (ISO 639-1/-2 or BCP 47) when no track is given.
    public var audioLanguage: String?
    public var autoplay: Bool

    public init(source: Source, position: Double? = nil, audioTrack: Int? = nil, audioLanguage: String? = nil, autoplay: Bool = true) {
        self.source = source
        self.position = position
        self.audioTrack = audioTrack
        self.audioLanguage = audioLanguage
        self.autoplay = autoplay
    }
}

/// Wire names of values that the app still keeps in German internally. `out` translates an internal value for the
/// wire, `into` a wire value back to the internal one; unknown values pass unchanged (also the internal names, so a
/// caller with an internal name still works inside the app, e.g. the server path).
public enum WireValues {
    public static func out(_ v: String, _ m: [String: String]) -> String { m[v] ?? v }
    public static func into(_ v: String, _ m: [String: String]) -> String { m.first { $0.value == v }?.key ?? v }

    /// Smoothing modes (internal -> wire)
    public static let smoothingMode = ["automatic": "automatic", "off": "off", "lowLatency": "low_latency",
                                       "highQuality": "high_quality"]
    public static let trackKind = ["subtitles": "subtitle", "other": "other"]
    public static let trackSource = ["server_frames": "server_images", "file": "file"]
    public static let sleepKind = ["minutes": "minutes", "chapter_end": "chapter_end", "title_end": "title_end"]
    public static let hitKind = ["file": "file", "last": "recent", "title": "title"]
    public static let serverOrigin = ["registered": "configured", "another": "other"]
    public static let trafficLight = ["green": "green", "yellow": "yellow", "red": "red", "gray": "grey"]
    public static let subtitleBackground = ["none": "none", "half": "half", "full": "full"]
    public static let subtitlePosition = ["bottom": "bottom", "top": "top"]
    public static let subtitleSource = ["setting": "setting", "playback": "playback"]
    public static let key = ["space": "space", "left": "left", "right": "right", "up": "up", "down": "down"]
    public static let direction = ["left": "left", "right": "right", "up": "up", "down": "down"]
    public static let focusMethod = ["focus_engine": "focus_engine", "focus_request": "focus_request", "frame": "frames",
                                     "order": "order"]
    public static let nextEpisodeAction = ["now": "now", "cancel": "cancel"]
    public static let noticeAction = ["show": "show", "later": "later", "check": "check", "never_ask": "never_ask",
                                      "ask_again": "ask_again"]
    public static let libraryKind = ["all": "all", "movies": "movies", "series": "series"]
    public static let librarySort = ["year": "year", "added": "added", "runtime": "runtime"]
    public static let matchingKind = ["film": "movie", "episode": "episode"]
    public static let logLevel = ["warning": "warning", "error": "error"]
    public static let grantOrigin = ["pairing": "pairing"]

    /// Sort order of the library filter: "-jahr" <-> "-year"
    public static func sortOut(_ s: String) -> String {
        s.hasPrefix("-") ? "-" + out(String(s.dropFirst()), librarySort) : out(s, librarySort)
    }

    public static func sortInto(_ s: String) -> String {
        s.hasPrefix("-") ? "-" + into(String(s.dropFirst()), librarySort) : into(s, librarySort)
    }
}

/// Motion smoothing: `mode` is the request (default `automatic`: the app chooses per playback by device, probe and
/// source), `selected` the mode of the current playback with `reason`, `active` what really runs (off when the device or
/// the source does not fit; reason in `problem`), `isIdle` after a fallback (original rate, restart later).
/// `probe`: result of this device's smoothing probe (at the first launch and after an OS update). Modes are internal
/// names; on the wire they go through `WireValues.smoothingMode`.
public struct SmoothingState: Codable, Sendable, Equatable {
    /// Modes of the processor (active, selected) and requests (mode), internal names
    public static let modes = ["off", "lowLatency", "highQuality"]
    public static let requestableModes = ["automatic", "off", "lowLatency", "highQuality"]
    /// The same as wire names
    public static var wireModes: [String] { modes.map { WireValues.out($0, WireValues.smoothingMode) } }
    public static var wireRequestableModes: [String] { requestableModes.map { WireValues.out($0, WireValues.smoothingMode) } }

    public struct ProbeRow: Codable, Sendable, Equatable {
        public var mode: String
        public var resolutionClass: String
        public var isRunnable: Bool
        public var ms: Double?
        public var msRunning: Double?
        /// When `ms_running` was measured (ISO 8601); valid until the device restarts, at most 7 days
        public var msRunningFrom: String?
        /// Last discarded running measurement with reason (unhealthy run, aged)
        public var msRunningDiscarded: String?
        /// Block means of the probe (from probe 3: three blocks, `ms` is their median)
        public var msBlocks: [Double]?
        /// Unscored warm-up calls (from probe 3)
        public var warmupCalls: Int?
        /// Rows "2160p@1080p" and "2160p@720p" (from probe 4): share of downscaling and upscaling in `ms`
        public var msScaling: Double?
        public var realTime: Bool
        public var tenBit: Bool
        public var reason: String?
        enum CodingKeys: String, CodingKey {
            case mode = "mode", resolutionClass = "class", isRunnable = "runnable", ms, realTime = "realtime", reason = "reason"
            case msRunning = "ms_running", msRunningFrom = "ms_running_since", msRunningDiscarded = "ms_running_discarded"
            case msBlocks = "ms_blocks", warmupCalls = "warmup_calls", msScaling = "ms_scaling"
            case tenBit = "ten_bit"
        }
        public init(mode: String, resolutionClass: String, isRunnable: Bool, ms: Double?, msRunning: Double?, msRunningFrom: String? = nil,
                    msRunningDiscarded: String? = nil, msBlocks: [Double]? = nil, warmupCalls: Int? = nil,
                    msScaling: Double? = nil, realTime: Bool, tenBit: Bool, reason: String?) {
            self.msBlocks = msBlocks; self.warmupCalls = warmupCalls; self.msScaling = msScaling
            self.mode = mode; self.resolutionClass = resolutionClass; self.isRunnable = isRunnable; self.ms = ms; self.msRunning = msRunning
            self.msRunningFrom = msRunningFrom; self.msRunningDiscarded = msRunningDiscarded
            self.realTime = realTime; self.tenBit = tenBit; self.reason = reason
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            mode = WireValues.into(try c.decode(String.self, forKey: .mode), WireValues.smoothingMode)
            resolutionClass = try c.decode(String.self, forKey: .resolutionClass)
            isRunnable = try c.decode(Bool.self, forKey: .isRunnable)
            ms = try c.decodeIfPresent(Double.self, forKey: .ms)
            msRunning = try c.decodeIfPresent(Double.self, forKey: .msRunning)
            msRunningFrom = try c.decodeIfPresent(String.self, forKey: .msRunningFrom)
            msRunningDiscarded = try c.decodeIfPresent(String.self, forKey: .msRunningDiscarded)
            msBlocks = try c.decodeIfPresent([Double].self, forKey: .msBlocks)
            warmupCalls = try c.decodeIfPresent(Int.self, forKey: .warmupCalls)
            msScaling = try c.decodeIfPresent(Double.self, forKey: .msScaling)
            realTime = try c.decode(Bool.self, forKey: .realTime)
            tenBit = try c.decode(Bool.self, forKey: .tenBit)
            reason = try c.decodeIfPresent(String.self, forKey: .reason)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(WireValues.out(mode, WireValues.smoothingMode), forKey: .mode)
            try c.encode(resolutionClass, forKey: .resolutionClass)
            try c.encode(isRunnable, forKey: .isRunnable)
            try c.encodeIfPresent(ms, forKey: .ms)
            try c.encodeIfPresent(msRunning, forKey: .msRunning)
            try c.encodeIfPresent(msRunningFrom, forKey: .msRunningFrom)
            try c.encodeIfPresent(msRunningDiscarded, forKey: .msRunningDiscarded)
            try c.encodeIfPresent(msBlocks, forKey: .msBlocks)
            try c.encodeIfPresent(warmupCalls, forKey: .warmupCalls)
            try c.encodeIfPresent(msScaling, forKey: .msScaling)
            try c.encode(realTime, forKey: .realTime)
            try c.encode(tenBit, forKey: .tenBit)
            try c.encodeIfPresent(reason, forKey: .reason)
        }
    }

    public var mode: String
    public var active: String
    public var problem: String?
    /// Modes possible on this device (always with "aus").
    public var available: [String]
    public var selected: String?
    public var automatic: Bool?
    public var reason: String?
    public var isIdle: Bool?
    public var isProbeRunning: Bool?
    public var probeDevice: String?
    public var probeSystem: String?
    public var probe: [ProbeRow]?
    /// Power for the automatic choice (iPhone/iPad, Engine task 21 point 4): low power mode, battery, power, reason
    /// without smoothing or for idling; on the Mac and Apple TV without a reason
    public var stream: MediaStream?
    /// Idling without fallback (Engine task 24, point 2): display hidden, thermal state, power; the converter starts
    /// again without restart as soon as no reason is left
    public var powerSaving: PowerSaving?

    public struct PowerSaving: Codable, Sendable, Equatable {
        /// Why nobody sees the picture (window covered, screen off, app in the background ...), nil: visible
        public var display: String?
        /// nominal, fair, serious, critical (serious and critical: idle)
        public var thermal: String
        /// All reasons right now, empty: nothing holds the smoothing
        public var reasons: [String]
        /// The converter idles for one of these reasons
        public var isIdle: Bool
        public init(display: String?, thermal: String, reasons: [String], isIdle: Bool) {
            self.display = display; self.thermal = thermal; self.reasons = reasons; self.isIdle = isIdle
        }
        enum CodingKeys: String, CodingKey { case display = "display", thermal, reasons = "reasons", isIdle = "idle" }
    }

    public struct MediaStream: Codable, Sendable, Equatable {
        public var lowPowerMode: Bool
        public var batteryPercent: Int?
        public var onPower: Bool?
        public var reason: String?
        /// The converter idles because of it (playback already ran with smoothing)
        public var isIdle: Bool
        enum CodingKeys: String, CodingKey {
            case lowPowerMode = "low_power_mode", reason = "reason", isIdle = "idle"
            case batteryPercent = "battery_percent", onPower = "on_power"
        }
        public init(lowPowerMode: Bool, batteryPercent: Int?, onPower: Bool?, reason: String?, isIdle: Bool) {
            self.lowPowerMode = lowPowerMode; self.batteryPercent = batteryPercent; self.onPower = onPower; self.reason = reason; self.isIdle = isIdle
        }
    }

    enum CodingKeys: String, CodingKey {
        case mode = "mode", active = "active", problem, available = "available", selected = "selected", automatic = "automatic"
        case reason = "reason", isIdle = "idle", probe, stream = "power", powerSaving = "power_saving"
        case isProbeRunning = "probe_running", probeDevice = "probe_device", probeSystem = "probe_system"
    }

    public init(mode: String, active: String, problem: String? = nil, available: [String], selected: String? = nil,
                automatic: Bool? = nil, reason: String? = nil, isIdle: Bool? = nil, isProbeRunning: Bool? = nil,
                probeDevice: String? = nil, probeSystem: String? = nil, probe: [ProbeRow]? = nil, stream: MediaStream? = nil,
                powerSaving: PowerSaving? = nil) {
        self.stream = stream
        self.powerSaving = powerSaving
        self.mode = mode
        self.active = active
        self.problem = problem
        self.available = available
        self.selected = selected; self.automatic = automatic; self.reason = reason; self.isIdle = isIdle
        self.isProbeRunning = isProbeRunning; self.probeDevice = probeDevice; self.probeSystem = probeSystem; self.probe = probe
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let m = { (s: String) in WireValues.into(s, WireValues.smoothingMode) }
        mode = m(try c.decode(String.self, forKey: .mode))
        active = m(try c.decode(String.self, forKey: .active))
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
        available = try c.decode([String].self, forKey: .available).map(m)
        selected = try c.decodeIfPresent(String.self, forKey: .selected).map(m)
        automatic = try c.decodeIfPresent(Bool.self, forKey: .automatic)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        isIdle = try c.decodeIfPresent(Bool.self, forKey: .isIdle)
        isProbeRunning = try c.decodeIfPresent(Bool.self, forKey: .isProbeRunning)
        probeDevice = try c.decodeIfPresent(String.self, forKey: .probeDevice)
        probeSystem = try c.decodeIfPresent(String.self, forKey: .probeSystem)
        probe = try c.decodeIfPresent([ProbeRow].self, forKey: .probe)
        stream = try c.decodeIfPresent(MediaStream.self, forKey: .stream)
        powerSaving = try c.decodeIfPresent(PowerSaving.self, forKey: .powerSaving)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let m = { (s: String) in WireValues.out(s, WireValues.smoothingMode) }
        try c.encode(m(mode), forKey: .mode)
        try c.encode(m(active), forKey: .active)
        try c.encodeIfPresent(problem, forKey: .problem)
        try c.encode(available.map(m), forKey: .available)
        try c.encodeIfPresent(selected.map(m), forKey: .selected)
        try c.encodeIfPresent(automatic, forKey: .automatic)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(isIdle, forKey: .isIdle)
        try c.encodeIfPresent(isProbeRunning, forKey: .isProbeRunning)
        try c.encodeIfPresent(probeDevice, forKey: .probeDevice)
        try c.encodeIfPresent(probeSystem, forKey: .probeSystem)
        try c.encodeIfPresent(probe, forKey: .probe)
        try c.encodeIfPresent(stream, forKey: .stream)
        try c.encodeIfPresent(powerSaving, forKey: .powerSaving)
    }
}

/// Compare language codes: ISO 639-1 ("de"), 639-2/T ("deu"), 639-2/B ("ger", Matroska) and BCP 47 ("de-AT") count as
/// equal when they mean the same language.
public enum Language {
    /// 639-2/B codes that Locale does not know.
    static let bibliographic: [String: String] = [
        "ger": "de", "fre": "fr", "dut": "nl", "chi": "zh", "cze": "cs", "gre": "el", "per": "fa", "rum": "ro", "slo": "sk",
        "alb": "sq", "arm": "hy", "baq": "eu", "bur": "my", "geo": "ka", "ice": "is", "mac": "mk", "mao": "mi", "may": "ms",
        "tib": "bo", "wel": "cy",
    ]

    /// Two-letter code or the input in lower case.
    public static func short(_ code: String) -> String {
        let c = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        if let b = bibliographic[c] { return b }
        if c.count == 3, let a = Locale.LanguageCode(c).identifier(.alpha2) { return a }
        return c
    }

    public static func equal(_ a: String, _ b: String) -> Bool {
        let x = short(a), y = short(b)
        return !x.isEmpty && x != "und" && x == y
    }
}

/// State of the user interface. Screen names, revealed parts, path entries, element ids and element kinds are view
/// identifiers (still German, a separate pass renames them together with the accessibility identifiers).
public struct ViewState: Codable, Sendable, Equatable {
    /// selection, server, library, title, playback, settings, …
    public var display: String
    /// Parts that can be shown and hidden: controls, tracks, pairing …
    public var revealed: [String]
    /// Element with focus: on tvOS the focus of the focus engine, otherwise the last activated or set one.
    public var focus: String?
    public var elements: [Element]
    /// Window or screen size in points.
    public var width: Double
    public var height: Double
    /// Heading of the screen (name of the server, of the title …).
    public var title: String?
    /// Path to the screen, e.g. ["selection", "library", "title:tit-7"]; `back` goes back one step.
    public var path: [String]?
    /// Selected element (highlighted, not activated).
    public var selection: String?
    /// Search text of the list (library).
    public var search: String?
    /// The list has more entries (`loadMore`).
    public var more: Bool?
    /// Loading, server error and the like.
    public var hint: String?
    /// Rectangle of the element with focus in the window (build 12): on tvOS the frame of the focused element of the
    /// focus engine, otherwise the frame of the element `focus` when the view reports it.
    public var focusFrame: ViewFrame?
    /// Size of the window in points that `focus_frame` and `frame` refer to (the image from get_view_image shows exactly
    /// this window). `width`/`height` instead give the area of the view (tvOS without the safe area).
    public var windowWidth: Double?
    public var windowHeight: Double?

    enum CodingKeys: String, CodingKey {
        case display = "screen", revealed, focus, elements, width = "width", height = "height", title = "title", path = "path"
        case selection = "selection", search = "search", more = "more", hint = "hint"
        case focusFrame = "focus_frame", windowWidth = "window_width", windowHeight = "window_height"
    }

    /// Rectangle in points of the window, origin top left.
    public struct ViewFrame: Codable, Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = (x * 10).rounded() / 10
            self.y = (y * 10).rounded() / 10
            self.width = (width * 10).rounded() / 10
            self.height = (height * 10).rounded() / 10
        }

        enum CodingKeys: String, CodingKey { case x, y, width = "width", height = "height" }

        public var centerX: Double { x + width / 2 }
        public var centerY: Double { y + height / 2 }

        /// Best neighbor in a direction (internal values as in `WireValues.direction`), like a focus engine chooses: only
        /// candidates whose center lies in the direction; the distance along the direction counts once, the offset
        /// across it twice, and candidates that overlap the origin across the direction come first.
        public func neighbor<T>(_ direction: String, under candidates: [(T, ViewFrame)]) -> T? {
            var best: (T, Double)?
            for (k, r) in candidates {
                let dx = r.centerX - centerX, dy = r.centerY - centerY
                let along: Double, across: Double, overlaps: Bool
                switch direction {
                case "left": along = -dx; across = abs(dy); overlaps = r.y < y + height && y < r.y + r.height
                case "right": along = dx; across = abs(dy); overlaps = r.y < y + height && y < r.y + r.height
                case "up": along = -dy; across = abs(dx); overlaps = r.x < x + width && x < r.x + r.width
                case "down": along = dy; across = abs(dx); overlaps = r.x < x + width && x < r.x + r.width
                default: return nil
                }
                guard along > 1 else { continue }
                let value = along + 2 * across + (overlaps ? 0 : 10_000)
                if best == nil || value < best!.1 { best = (k, value) }
            }
            return best?.0
        }
    }

    public struct Element: Codable, Sendable, Equatable {
        /// Identifier for `navigate` (`activate`, `select`, `focus`).
        public var id: String
        /// button, entry, text_field, toggle, text, selection, card, image, input, …
        public var kind: String
        public var text: String
        public var active: Bool
        /// Addition to the row (year, runtime, playability …).
        public var details: String?
        /// Rectangle of the element in the window, as far as the view reports it and it lies in the window (build 12).
        public var frame: ViewFrame?

        public init(id: String, kind: String, text: String, active: Bool = true, details: String? = nil) {
            self.id = id
            self.kind = kind
            self.text = text
            self.active = active
            self.details = details
        }

        enum CodingKeys: String, CodingKey { case id, kind = "kind", text, active = "enabled", details, frame = "frame" }
    }

    public init(display: String, revealed: [String], focus: String?, elements: [Element], width: Double, height: Double,
                title: String? = nil, path: [String]? = nil, selection: String? = nil, search: String? = nil, more: Bool? = nil,
                hint: String? = nil) {
        self.display = display
        self.revealed = revealed
        self.focus = focus
        self.elements = elements
        self.width = width
        self.height = height
        self.title = title
        self.path = path
        self.selection = selection
        self.search = search
        self.more = more
        self.hint = hint
    }
}

/// Where the user interface should go. Everything optional, executed in this order:
/// change screen, open title, enter text, search, show/hide parts, load more,
/// set selection, set focus, activate element.
public struct Navigation: Codable, Sendable, Equatable {
    /// selection, server, library, playback, settings, control, back (view identifiers)
    public var display: String?
    /// Open a title of the server (screen title), like a click on the entry in the library.
    public var titleId: String?
    /// Text for the address field of the selection screen.
    public var address: String?
    /// Search text of the library ("" = all).
    public var search: String?
    public var reveal: [String]?
    public var hide: [String]?
    /// Load the next page of the list (library).
    public var loadMore: Bool?
    /// Highlight an element without activating it (on tvOS it also gets the focus).
    public var selection: String?
    /// Focus on an element (tvOS: focus engine; otherwise like select).
    public var focus: String?
    /// Element id from `get_view`.
    public var toActivate: String?
    /// Scroll the library grid evenly (measurement, Mac and iPhone/iPad): points per second, negative upwards, 0 stops
    public var scroll: Double?
    /// How long to scroll (default 10 s); at the end of the grid it stops earlier
    public var scrollSeconds: Double?

    enum CodingKeys: String, CodingKey {
        case display = "screen", address = "address", search = "search", reveal, hide, loadMore = "load_more", selection = "select"
        case focus, toActivate = "activate", scroll = "scroll"
        case titleId = "title_id"
        case scrollSeconds = "scroll_seconds"
    }

    public init(display: String? = nil, titleId: String? = nil, address: String? = nil, search: String? = nil,
                reveal: [String]? = nil, hide: [String]? = nil, loadMore: Bool? = nil, selection: String? = nil,
                focus: String? = nil, toActivate: String? = nil, scroll: Double? = nil, scrollSeconds: Double? = nil) {
        self.scroll = scroll
        self.scrollSeconds = scrollSeconds
        self.display = display
        self.titleId = titleId
        self.address = address
        self.search = search
        self.reveal = reveal
        self.hide = hide
        self.loadMore = loadMore
        self.selection = selection
        self.focus = focus
        self.toActivate = toActivate
    }
}

/// Library filter for `set_library_filter`. A missing field stays as it is. `kind` and `sort` hold the internal
/// values (`WireValues.libraryKind`, `WireValues.librarySort`); the wire uses all, movies, series and name, year, added,
/// runtime, translated when decoding.
public struct LibraryFilter: Codable, Sendable, Equatable {
    /// all, movies, series (internal values as in `WireValues.libraryKind`)
    public var kind: String?
    /// Wikidata Q-ID from `GET /genres` (element `genre:<id>`) or name; "" = all genres
    public var genre: String?
    /// Four digits; 0 = no limit
    public var yearFrom: Int?
    public var yearTo: Int?
    /// name, year, added, runtime, with - descending; "" = catalog (like name)
    public var sort: String?
    /// Search text ("" = all)
    public var search: String?

    enum CodingKeys: String, CodingKey {
        case kind = "kind", genre, sort = "sort", search = "search"
        case yearFrom = "year_from", yearTo = "year_to"
    }

    public init(kind: String? = nil, genre: String? = nil, yearFrom: Int? = nil, yearTo: Int? = nil, sort: String? = nil, search: String? = nil) {
        self.kind = kind; self.genre = genre; self.yearFrom = yearFrom; self.yearTo = yearTo; self.sort = sort; self.search = search
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind).map { WireValues.into($0, WireValues.libraryKind) }
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        yearFrom = try c.decodeIfPresent(Int.self, forKey: .yearFrom)
        yearTo = try c.decodeIfPresent(Int.self, forKey: .yearTo)
        sort = try c.decodeIfPresent(String.self, forKey: .sort).map(WireValues.sortInto)
        search = try c.decodeIfPresent(String.self, forKey: .search)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(kind.map { WireValues.out($0, WireValues.libraryKind) }, forKey: .kind)
        try c.encodeIfPresent(genre, forKey: .genre)
        try c.encodeIfPresent(yearFrom, forKey: .yearFrom)
        try c.encodeIfPresent(yearTo, forKey: .yearTo)
        try c.encodeIfPresent(sort.map(WireValues.sortOut), forKey: .sort)
        try c.encodeIfPresent(search, forKey: .search)
    }
}

public struct Screenshot: Sendable, Equatable {
    public var png: Data
    public var width: Int
    public var height: Int
    /// What is missing, e.g. "video frame not included (display layer)".
    public var hint: String?
    /// Deep link to the view the image shows.
    public var link: String?
    /// Screen like in `get_view`.
    public var display: String?
    /// Pixels per point (scale of the screen).
    public var scale: Double?
    /// Screen in real pixels with scaling ("3840x2160 px (scale 2)"; finding Apple TV 16: the screenshot has points,
    /// 1920x1080 on a 4K screen)
    public var displayPixels: String?
    /// Type of the data in `png`: image/png (default) or image/jpeg (`format: jpeg`, build 12). The name `png` stays.
    public var mime = "image/png"
    /// Duration in the app in ms: total and the share on the main thread (drawing the user interface, grabbing the video
    /// frame).
    public var durationMs: Double?
    public var mainThreadMs: Double?
    /// Duration by parts in ms, e.g. "draw 150, video_buffer 55, rest 2; convert 20, downscale16 40, scale 5,
    /// encode 2; source 3840x2160 16 bit …" (before the semicolon the main thread, after it the computation next to it;
    /// Engine task 50: which part costs about 210 ms per image during playback on the Apple TV?)
    public var parts: String?

    public init(png: Data, width: Int, height: Int, hint: String? = nil, link: String? = nil, display: String? = nil,
                scale: Double? = nil) {
        self.png = png
        self.width = width
        self.height = height
        self.hint = hint
        self.link = link
        self.display = display
        self.scale = scale
    }
}

/// State of picture in picture (`get_picture_in_picture`, `set_picture_in_picture`).
public struct PictureInPictureState: Codable, Sendable, Equatable {
    /// Device and platform support picture in picture (AVPictureInPictureController.isPictureInPictureSupported)
    public var supported: Bool
    /// Can be started right now (video runs and is ready)
    public var possible: Bool
    public var active: Bool
    /// iOS: starts by itself when switching to the home screen
    public var automatic: Bool
    /// Last error when starting
    public var failure: String?

    public init(supported: Bool, possible: Bool, active: Bool, automatic: Bool, failure: String? = nil) {
        self.supported = supported
        self.possible = possible
        self.active = active
        self.automatic = automatic
        self.failure = failure
    }

    enum CodingKeys: String, CodingKey {
        case supported = "supported", possible = "possible", active = "active", automatic = "automatic", failure = "error"
    }
}

/// State of the smoothing A/B comparison (`toggle_smoothing`, test builds only).
public struct SmoothingComparisonState: Codable, Sendable, Equatable {
    /// Interpolated frames off right now (comparison)
    public var off: Bool
    public var mode: String
    /// "1280x720 instead of 1920x1080"; nil = source size
    public var workingSize: String?
    /// Processor time per frame pair, moving and mean (ms)
    public var processorMs: Double
    public var processorMsMean: Double
    public var outputFramesPerS: Double?
    public var sourceFramesS: Double?
    public var isIdle: Bool
    public var problem: String?
    public var switchCount: Int
    /// Text of the overlay above the picture
    public var overlay: String

    enum CodingKeys: String, CodingKey {
        case off = "off", mode = "mode", workingSize = "working_size", isIdle = "idle", problem, switchCount = "switch_count", overlay
        case processorMs = "processor_ms", processorMsMean = "processor_ms_mean"
        case outputFramesPerS = "output_fps", sourceFramesS = "source_fps"
    }

    public init(off: Bool, mode: String, workingSize: String?, processorMs: Double, processorMsMean: Double,
                outputFramesPerS: Double?, sourceFramesS: Double?, isIdle: Bool, problem: String?, switchCount: Int,
                overlay: String) {
        self.off = off; self.mode = mode; self.workingSize = workingSize; self.processorMs = processorMs
        self.processorMsMean = processorMsMean; self.outputFramesPerS = outputFramesPerS; self.sourceFramesS = sourceFramesS
        self.isIdle = isIdle; self.problem = problem; self.switchCount = switchCount; self.overlay = overlay
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        off = try c.decode(Bool.self, forKey: .off)
        mode = WireValues.into(try c.decode(String.self, forKey: .mode), WireValues.smoothingMode)
        workingSize = try c.decodeIfPresent(String.self, forKey: .workingSize)
        processorMs = try c.decode(Double.self, forKey: .processorMs)
        processorMsMean = try c.decode(Double.self, forKey: .processorMsMean)
        outputFramesPerS = try c.decodeIfPresent(Double.self, forKey: .outputFramesPerS)
        sourceFramesS = try c.decodeIfPresent(Double.self, forKey: .sourceFramesS)
        isIdle = try c.decode(Bool.self, forKey: .isIdle)
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
        switchCount = try c.decode(Int.self, forKey: .switchCount)
        overlay = try c.decode(String.self, forKey: .overlay)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(off, forKey: .off)
        try c.encode(WireValues.out(mode, WireValues.smoothingMode), forKey: .mode)
        try c.encodeIfPresent(workingSize, forKey: .workingSize)
        try c.encode(processorMs, forKey: .processorMs)
        try c.encode(processorMsMean, forKey: .processorMsMean)
        try c.encodeIfPresent(outputFramesPerS, forKey: .outputFramesPerS)
        try c.encodeIfPresent(sourceFramesS, forKey: .sourceFramesS)
        try c.encode(isIdle, forKey: .isIdle)
        try c.encodeIfPresent(problem, forKey: .problem)
        try c.encode(switchCount, forKey: .switchCount)
        try c.encode(overlay, forKey: .overlay)
    }
}

/// State of the sleep timer (`get_sleep_timer`, `set_sleep_timer`).
public struct SleepTimerState: Codable, Sendable, Equatable {
    public var active: Bool
    /// minutes, chapter_end, title_end
    public var kind: String?
    /// Seconds until playback stops (at chapter and title end from the playback position), otherwise nil
    public var remainingS: Double?
    /// Time of the stop (ISO 8601), for minutes
    public var ends: String?

    enum CodingKeys: String, CodingKey { case active = "active", kind = "kind", remainingS = "remaining_s", ends = "ends_at" }

    public init(active: Bool, kind: String? = nil, remainingS: Double? = nil, ends: String? = nil) {
        self.active = active
        self.kind = kind
        self.remainingS = remainingS
        self.ends = ends
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        active = try c.decode(Bool.self, forKey: .active)
        kind = try c.decodeIfPresent(String.self, forKey: .kind).map { WireValues.into($0, WireValues.sleepKind) }
        remainingS = try c.decodeIfPresent(Double.self, forKey: .remainingS)
        ends = try c.decodeIfPresent(String.self, forKey: .ends)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(active, forKey: .active)
        try c.encodeIfPresent(kind.map { WireValues.out($0, WireValues.sleepKind) }, forKey: .kind)
        try c.encodeIfPresent(remainingS, forKey: .remainingS)
        try c.encodeIfPresent(ends, forKey: .ends)
    }
}

/// Subtitle appearance. nil = from the next layer (playback -> setting -> system). `backdrop` and `position` hold
/// the internal values (they are also the stored settings): none, half, full and bottom, top, the same as on the wire.
public struct SubtitleStyleValues: Codable, Sendable, Equatable {
    /// Factor on the base size (4.5 % of the picture height), 0.5 to 2
    public var size: Double?
    /// Text color #RRGGBB
    public var color: String?
    /// none (shadow only), half (box 50 %), full (opaque box)
    public var backdrop: String?
    /// bottom, top (text subtitles; picture subtitles stay where the stream puts them)
    public var position: String?
    /// Factor for picture subtitles (PGS, VobSub), 0.5 to 1.5
    public var imageSize: Double?

    public init(size: Double? = nil, color: String? = nil, backdrop: String? = nil, position: String? = nil, imageSize: Double? = nil) {
        self.size = size
        self.color = color
        self.backdrop = backdrop
        self.position = position
        self.imageSize = imageSize
    }

    enum CodingKeys: String, CodingKey { case size = "size", color = "color", backdrop = "background", position, imageSize = "image_size" }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = try c.decodeIfPresent(Double.self, forKey: .size)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        backdrop = try c.decodeIfPresent(String.self, forKey: .backdrop).map { WireValues.into($0, WireValues.subtitleBackground) }
        position = try c.decodeIfPresent(String.self, forKey: .position).map { WireValues.into($0, WireValues.subtitlePosition) }
        imageSize = try c.decodeIfPresent(Double.self, forKey: .imageSize)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(backdrop.map { WireValues.out($0, WireValues.subtitleBackground) }, forKey: .backdrop)
        try c.encodeIfPresent(position.map { WireValues.out($0, WireValues.subtitlePosition) }, forKey: .position)
        try c.encodeIfPresent(imageSize, forKey: .imageSize)
    }

    /// Wire names of the fields
    public static let fields = ["size", "color", "background", "position", "image_size"]
    /// Internal values (stored settings, user interface)
    public static let backgrounds = ["none", "half", "full"]
    public static let positions = ["bottom", "top"]
    /// Color names that `set_subtitle_style` accepts besides #RRGGBB
    public static let colorNames: [String: String] = ["white": "#FFFFFF", "yellow": "#FFE600", "green": "#4CFF4C", "cyan": "#00FFFF",
                                                     "magenta": "#FF4CFF", "red": "#FF4C4C", "blue": "#4C9CFF", "black": "#000000"]

    /// Value of this layer, otherwise that of `below`
    public func over(_ below: SubtitleStyleValues) -> SubtitleStyleValues {
        SubtitleStyleValues(size: size ?? below.size, color: color ?? below.color, backdrop: backdrop ?? below.backdrop,
                            position: position ?? below.position, imageSize: imageSize ?? below.imageSize)
    }

    /// Is the field (wire name) set in this layer?
    func has(_ field: String) -> Bool {
        switch field {
        case "size": size != nil
        case "color": color != nil
        case "background": backdrop != nil
        case "position": position != nil
        case "image_size": imageSize != nil
        default: false
        }
    }

    /// Set a field (wire name) from JSON and check it; "system"/"default"/null clears it. Errors as ControlError 400.
    public mutating func set(_ field: String, _ value: JSONValue) throws {
        let empty = value == .null || ["system", "default", "standard", ""].contains(value.text ?? "-")
        func number(_ range: ClosedRange<Double>) throws -> Double? {
            if empty { return nil }
            guard let z = value.number ?? value.whole.map(Double.init), range.contains(z) else {
                throw ControlError("invalid_request", "\(field): number \(range.lowerBound) to \(range.upperBound) or system.", status: 400)
            }
            return (z * 100).rounded() / 100
        }
        func choice(_ values: [String: String]) throws -> String? {
            if empty { return nil }
            guard let t = value.text, let internalValue = values.first(where: { $0.value == t })?.key else {
                throw ControlError("invalid_request", "\(field): \(values.values.sorted().joined(separator: ", ")) or system.", status: 400)
            }
            return internalValue
        }
        switch field {
        case "size": size = try number(0.5...2)
        case "image_size": imageSize = try number(0.5...1.5)
        case "background": backdrop = try choice(WireValues.subtitleBackground)
        case "position": position = try choice(WireValues.subtitlePosition)
        case "color":
            if empty { color = nil; return }
            guard let t = value.text?.lowercased(), let hex = Self.colorNames[t] ?? Self.hex(t) else {
                throw ControlError("invalid_request", "color: #RRGGBB, \(Self.colorNames.keys.sorted().joined(separator: ", ")) or system.", status: 400)
            }
            color = hex
        default:
            throw ControlError("invalid_request", "There is no field \(field) (\(Self.fields.joined(separator: ", "))).", status: 400)
        }
    }

    /// "#rrggbb" -> "#RRGGBB", otherwise nil
    public static func hex(_ s: String) -> String? {
        let t = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard t.count == 6, t.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + t.uppercased()
    }
}

/// Result of `get_subtitle_style` and `set_subtitle_style`.
public struct SubtitleAppearance: Codable, Sendable, Equatable {
    /// What applies right now (all fields set)
    public var effective: SubtitleStyleValues
    /// Per field (wire name) where the value comes from: system, setting, playback
    public var source: [String: String]
    public var system: SubtitleStyleValues
    public var settings: SubtitleStyleValues
    public var playback: SubtitleStyleValues

    public init(system: SubtitleStyleValues, settings: SubtitleStyleValues, playback: SubtitleStyleValues) {
        self.system = system
        self.settings = settings
        self.playback = playback
        effective = playback.over(settings.over(system))
        var q: [String: String] = [:]
        for f in SubtitleStyleValues.fields { q[f] = playback.has(f) ? "playback" : settings.has(f) ? "setting" : "system" }
        source = q
    }

    enum CodingKeys: String, CodingKey { case effective = "effective", source = "source", system, settings = "setting", playback = "playback" }
}

/// Audio and subtitle offset (`get_offset`, `set_offset`).
public struct OffsetState: Codable, Sendable, Equatable {
    /// Milliseconds, positive = later
    public var audioMs: Int
    public var subtitleMs: Int
    /// Key of the version (`file:<id>` or `url:<address>`) under which the offset is stored
    public var variant: String?
    /// A stored offset exists for this version
    public var saved: Bool
    /// Version from the server: the offset is stored there (true, applies to all devices), the server does not know it
    /// (false, only local), unknown or not a version from the server (nil)
    public var onServer: Bool?
    public var minMs = -5000
    public var maxMs = 5000
    public var stepMs = 10

    enum CodingKeys: String, CodingKey {
        case audioMs = "audio_ms", subtitleMs = "subtitle_ms", variant = "version_key", saved = "saved", onServer = "on_server"
        case minMs = "min_ms", maxMs = "max_ms", stepMs = "step_ms"
    }

    public init(audioMs: Int, subtitleMs: Int, variant: String?, saved: Bool, onServer: Bool? = nil) {
        self.onServer = onServer
        self.audioMs = audioMs
        self.subtitleMs = subtitleMs
        self.variant = variant
        self.saved = saved
    }
}

/// Size for `get_view_image`: scaled down with the same aspect ratio until width and height fit.
public struct ImageChoice: Sendable, Equatable {
    public var maxWidth: Int?
    public var maxHeight: Int?
    /// true: full resolution of the screen (pixels), otherwise points (Retina half the size).
    public var pixel: Bool
    /// true: JPEG instead of PNG (build 12; smaller and faster to encode, for frequent images like in the cockpit).
    public var jpeg: Bool
    /// JPEG quality 0.1 to 1 (default 0.6); no effect with PNG.
    public var quality: Double?

    public init(maxWidth: Int? = nil, maxHeight: Int? = nil, pixel: Bool = false, jpeg: Bool = false, quality: Double? = nil) {
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.pixel = pixel
        self.jpeg = jpeg
        self.quality = quality
    }

    /// From the arguments of `screenshot`/`get_view_image` (`format`: png or jpeg).
    public static func off(_ a: JSONValue) -> ImageChoice {
        ImageChoice(maxWidth: a["max_width"]?.whole, maxHeight: a["max_height"]?.whole, pixel: a["pixel"]?.bool ?? false,
                 jpeg: a["format"]?.text == "jpeg", quality: a["quality"]?.number)
    }

    public var jpegQuality: Double { min(1, max(0.1, quality ?? 0.6)) }

    /// Target size for an image of `width` x `height`: never larger than the image.
    public func targetSize(width: Int, height: Int) -> (Int, Int) {
        guard width > 0, height > 0 else { return (width, height) }
        var f = 1.0
        if let m = maxWidth, m < width { f = min(f, Double(m) / Double(width)) }
        if let m = maxHeight, m < height { f = min(f, Double(m) / Double(height)) }
        return (max(1, Int((Double(width) * f).rounded())), max(1, Int((Double(height) * f).rounded())))
    }
}

public struct Hit: Codable, Sendable, Equatable {
    /// file, last, title (internal; on the wire file, recent, title)
    public var kind: String
    public var name: String
    /// For `start_playback` with `address`.
    public var address: String?
    /// For `start_playback` with `title_id`.
    public var titleId: String?
    public var year: Int?
    /// Title from the server: what the search matched (`match_reason` of the server: title, title_start, original_title,
    /// series, cast, director, typo, content, ...), original title, series with episode and the hint of the tile
    public var matchReason: String?
    public var originalTitle: String?
    public var series: String?
    public var hint: String?

    public init(kind: String, name: String, address: String? = nil, titleId: String? = nil, year: Int? = nil) {
        self.kind = kind
        self.name = name
        self.address = address
        self.titleId = titleId
        self.year = year
    }

    enum CodingKeys: String, CodingKey {
        case kind = "kind", name, address = "address", titleId = "title_id", year = "year", matchReason = "match_reason"
        case originalTitle = "original_title", series = "series", hint = "hint"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = WireValues.into(try c.decode(String.self, forKey: .kind), WireValues.hitKind)
        name = try c.decode(String.self, forKey: .name)
        address = try c.decodeIfPresent(String.self, forKey: .address)
        titleId = try c.decodeIfPresent(String.self, forKey: .titleId)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        matchReason = try c.decodeIfPresent(String.self, forKey: .matchReason)
        originalTitle = try c.decodeIfPresent(String.self, forKey: .originalTitle)
        series = try c.decodeIfPresent(String.self, forKey: .series)
        hint = try c.decodeIfPresent(String.self, forKey: .hint)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(WireValues.out(kind, WireValues.hitKind), forKey: .kind)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(address, forKey: .address)
        try c.encodeIfPresent(titleId, forKey: .titleId)
        try c.encodeIfPresent(year, forKey: .year)
        try c.encodeIfPresent(matchReason, forKey: .matchReason)
        try c.encodeIfPresent(originalTitle, forKey: .originalTitle)
        try c.encodeIfPresent(series, forKey: .series)
        try c.encodeIfPresent(hint, forKey: .hint)
    }
}

public struct ServerEntry: Codable, Sendable, Equatable {
    public var name: String
    public var address: String
    /// bonjour, registered, another (paired, parked; `switch_server`); on the wire bonjour, configured, other
    public var origin: String
    public var fingerprint: String?
    public var connected: Bool
    public var paired: Bool
    /// Id of this device at the server (from the pairing).
    public var deviceId: String?
    /// Server path: connecting, connected, disconnected (…), paused (…), rejected (…), off (status text of the server path).
    public var serverRoute: String?
    /// Id of the server (`GET /server`), when known
    public var serverId: String?
    /// Key for `switch_server`, `preview_server_removal` and the elements of the screen `server_choice` (`server_id`,
    /// otherwise the address)
    public var key: String?
    /// Reachability of paired servers: green, yellow (probe running), red, grey (not probed yet); internal values as in
    /// `WireValues.trafficLight`
    public var trafficLight: String?

    public init(name: String, address: String, origin: String, fingerprint: String? = nil, connected: Bool, paired: Bool,
                deviceId: String? = nil, serverRoute: String? = nil, serverId: String? = nil, key: String? = nil,
                trafficLight: String? = nil) {
        self.name = name
        self.address = address
        self.origin = origin
        self.fingerprint = fingerprint
        self.connected = connected
        self.paired = paired
        self.deviceId = deviceId
        self.serverRoute = serverRoute
        self.serverId = serverId
        self.key = key
        self.trafficLight = trafficLight
    }

    enum CodingKeys: String, CodingKey {
        case name, address = "address", origin = "origin", fingerprint = "fingerprint", connected = "connected", paired = "paired"
        case deviceId = "device_id", serverRoute = "server_path", serverId = "server_id", key = "key", trafficLight = "traffic_light"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        address = try c.decode(String.self, forKey: .address)
        origin = WireValues.into(try c.decode(String.self, forKey: .origin), WireValues.serverOrigin)
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint)
        connected = try c.decode(Bool.self, forKey: .connected)
        paired = try c.decode(Bool.self, forKey: .paired)
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId)
        serverRoute = try c.decodeIfPresent(String.self, forKey: .serverRoute)
        serverId = try c.decodeIfPresent(String.self, forKey: .serverId)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        trafficLight = try c.decodeIfPresent(String.self, forKey: .trafficLight).map { WireValues.into($0, WireValues.trafficLight) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(address, forKey: .address)
        try c.encode(WireValues.out(origin, WireValues.serverOrigin), forKey: .origin)
        try c.encodeIfPresent(fingerprint, forKey: .fingerprint)
        try c.encode(connected, forKey: .connected)
        try c.encode(paired, forKey: .paired)
        try c.encodeIfPresent(deviceId, forKey: .deviceId)
        try c.encodeIfPresent(serverRoute, forKey: .serverRoute)
        try c.encodeIfPresent(serverId, forKey: .serverId)
        try c.encodeIfPresent(key, forKey: .key)
        try c.encodeIfPresent(trafficLight.map { WireValues.out($0, WireValues.trafficLight) }, forKey: .trafficLight)
    }
}

public struct Setting: Codable, Sendable, Equatable {
    public var name: String
    public var value: JSONValue
    /// boolean, integer, number, string
    public var type: String
    public var description: String
    /// false: can only be changed in the app (e.g. LAN access of the control API).
    public var changeable: Bool

    public init(name: String, value: JSONValue, type: String, description: String, changeable: Bool = true) {
        self.name = name
        self.value = value
        self.type = type
        self.description = description
        self.changeable = changeable
    }

    enum CodingKeys: String, CodingKey { case name, value = "value", type = "type", description = "description", changeable = "editable" }
}
