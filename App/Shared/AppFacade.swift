import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI
#if os(tvOS)
import AVKit
#endif
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The app for the control API: the same functions as the user interface (session, engine, UI).
@MainActor
final class AppFacade: AppControl {
    let engine: PlaybackEngine
    let session: AppSession
    let ui: AppUI
    let appSettings: AppSettings
    let server: ServerConnection
    let deviceName: String
    var deviceID: () -> String = { "app" }
    var isPairingPending: () -> Bool = { false }
    /// Shared services (feedback, update) for get_settings
    weak var services: Services?
    weak var pip: PictureInPicture?
    /// Progress (pending positions for get_connection)
    weak var reporter: ProgressReporter?

    init(engine: PlaybackEngine, session: AppSession, ui: AppUI, settings: AppSettings,
         server: ServerConnection, deviceName: String) {
        self.engine = engine
        self.session = session
        self.ui = ui
        appSettings = settings
        self.server = server
        self.deviceName = deviceName
        // Display mode switch: smoothing safety net with a new warm-up (finding 8051163: the frames during
        // the dark switch counted as "device cannot keep up")
        var names: [Notification.Name] = [.cineviaDisplayModeSwitched]
        #if os(tvOS)
        names.append(.AVDisplayManagerModeSwitchStart)
        #endif
        for n in names {
            modeObservers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.engine.displaySwitched() }
            })
        }
    }

    private var modeObservers: [NSObjectProtocol] = []
    /// Test mode without sound set via the control API (`app.audio_off`): source in diagnose
    private var audioOffSource: String?
    /// Library elements for `get_view` per entry (Engine task 33, point 3), see `viewNode()`
    private var libraryElements: [String: (LibraryEntry, ViewState.Element)] = [:]
    private var libraryList: (key: String, elements: [ViewState.Element])?

    // MARK: Device and state

    static var platform: String {
        #if os(tvOS)
        "tvos"
        #elseif os(iOS)
        "ios"
        #else
        "macos"
        #endif
    }

    static var kind: DeviceKind {
        #if os(tvOS)
        .tv
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? .tablet : .phone
        #else
        .computer
        #endif
    }

    /// What the engine can do (analysis 7.2). Video as VideoToolbox reports it (VideoDecoderSupport): MPEG-2 only on the
    /// Mac (spike 3). VC-1 everywhere, decoded by the engine itself (VC1Core).
    nonisolated static var capabilities: Capabilities {
        var video: [VideoCodec] = [.hevc, .h264]
        if VideoDecoderSupport.isAvailable(.mpeg2) { video.append(.mpeg2) }
        if VideoDecoderSupport.isAvailable(.vc1) { video.append(.vc1) }
        // Dolby Vision separately per profile: 5 and 8.1 directly, 7 (BL+EL+RPU) the engine converts to 8.1, but only
        // in MKV. UHD discs (M2TS, also in an image) carry the EL as a second PID; there the engine shows HDR10 (spike 4).
        // The rule `dvFromDisc` says so: dv7 does not apply to these containers, the server takes the HDR10 base.
        // Frame rates: what the engine plays without conversion; 60p versions of the transcoder included.
        // img/iso: Blu-ray and DVD image (UDF) directly via /files/{id}/stream, mpeg_ps: VOB (spike 10).
        // DVDs are MPEG-2: tvOS/iOS lack the decoder, so the version cannot play because of its video.
        // mp4/mov (MP4, M4V, MOV): the engine's own ISO BMFF reader (MP4Demuxer, Engine task 36), subtitles tx3g
        // mp3: MP3 audio via AudioToolbox (Engine task 37), from MP4/MOV and MKV
        return Capabilities(container: [.mkv, .m2ts, .img, .iso, .mpegPs, .mp4, Container(rawValue: "mov")], video: video,
                            hdr: [.sdr, .hdr10, .hlg, .dv5, .dv7, .dv8],
                            audio: [.ac3, .eac3, .aac, .pcm, .dts, AudioCodec(rawValue: "mp3")], audioPassThrough: [], subtitles: [.srt, .pgs, .vobsub, .tx3g],
                            maxResolution: Resolution(width: 3840, height: 2160),
                            frameRates: [23.976, 24, 25, 29.97, 30, 50, 59.94, 60], rules: [dvFromDisc])
    }

    /// Dolby Vision profile 7 only from MKV; from M2TS, Blu-ray image and folder the HDR10 base remains.
    nonisolated static let dvFromDisc = CapabilityRule(
        when: RuleCondition(container: [.m2ts, .img, .iso]),
        only: RuleOutcome(hdr: [.sdr, .hdr10, .hlg, .dv5, .dv8]),
        hint: "Dolby Vision profile 7 from disc only as HDR10 (7 -> 8.1 only in MKV)")

    /// Device with capabilities for negotiation when the facade is not at hand (library, launch arguments).
    static var deviceForNegotiation: Device {
        Device(id: "", name: "", kind: kind, platform: platform, connected: true, controllable: true, capabilities: capabilities)
    }

    func device() -> Device {
        Device(id: deviceID(), name: deviceName, kind: Self.kind, platform: Self.platform, connected: true, controllable: true,
               capabilities: Self.capabilities, state: state())
    }

    func state() -> PlaybackState {
        let open = engine.state != .idle
        var message: String?
        let status: PlaybackStatus
        switch engine.state {
        case .idle: status = .empty
        case .loading: status = .loading
        case .ready, .paused: status = .paused
        case .playing: status = engine.isBuffering ? .loading : .playing
        case .ended: status = .finished
        case .failed(let m):
            status = .failure
            message = m
        }
        return PlaybackState(status: status, titleId: session.titleID, fileId: session.fileID,
                                 position: open ? engine.pendingJump?.target ?? engine.currentTime : nil, duration: open && engine.duration > 0 ? engine.duration : nil,
                                 audioTrack: engine.selectedAudioTrack.map { Int($0) }, subtitleTrack: engine.selectedSubtitleTrack.map { Int($0) },
                                 message: message ?? engine.videoProblem, volume: (Double(engine.volume) * 1000).rounded() / 1000, time: Self.now())
    }

    static func now() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date())
    }

    func tracks() -> [TrackInfo] {
        engine.tracks.map { t in
            TrackInfo(number: Int(t.number), kind: t.kind == "subtitle" ? "subtitles" : (["video", "audio"].contains(t.kind) ? t.kind : "other"),
                 codec: t.codec, language: t.language, name: t.name, standard: t.isDefault, playable: t.isPlayable,
                 selected: t.number == engine.selectedAudioTrack || t.number == engine.selectedSubtitleTrack || t.number == engine.videoTrack,
                 details: t.note.map { t.detail.isEmpty ? $0 : "\(t.detail); \($0)" } ?? t.detail,
                 source: t.kind == "subtitle" ? (t.isServerFile ? "file" : t.isServerImages ? "server_frames" : "container") : nil,
                 forced: t.kind == "subtitle" ? t.detail.contains("forced") : nil,
                 sdh: t.kind == "subtitle" ? t.isSDH : nil,
                 file: t.isServerFile ? t.name : nil,
                 detected: t.isServerFile ? t.isRecognized : nil)
        }
    }

    func chapters() -> [CineviaControl.ChapterInfo] {
        engine.chapters.enumerated().map { i, c in CineviaControl.ChapterInfo(number: i + 1, title: c.title, start: c.start.seconds, end: c.end?.seconds) }
    }

    func setup() async -> JSONValue { ui.setup.json() }

    func nextEpisode() async -> JSONValue { ui.nextEpisode.json(on: appSettings.nextEpisode) }

    func controlNextEpisode(_ action: String) async throws -> JSONValue {
        let n = ui.nextEpisode
        guard ["now", "cancel"].contains(action) else { throw ControlError("invalid_request", "action: now or cancel.", status: 400) }
        guard n.map != nil else { throw ControlError("no_card", "No \"next episode\" card open.", status: 409) }
        if action == "now" {
            await n.now()
            for _ in 0..<200 where session.isStarting { try await Task.sleep(for: .milliseconds(50)) }
        } else {
            n.cancel()
        }
        return n.json(on: appSettings.nextEpisode)
    }

    func profile() async -> JSONValue {
        await ui.profile.load(server)
        return ui.profile.json()
    }

    // MARK: Angles and keys (Engine session 16)

    func selectAngle(_ w: Int?) async throws -> JSONValue {
        guard session.playing else { throw ControlError("nothing_playing", "Nothing is playing.", status: 409) }
        if let w {
            guard engine.angleCount > 1 else {
                throw ControlError("no_angles", "This file has only one angle.", status: 409)
            }
            guard (1...engine.angleCount).contains(w) else {
                throw ControlError("invalid_request", "Angle \(w) does not exist (1 to \(engine.angleCount)).", status: 400)
            }
            engine.selectAngle(w)
            // The switch reopens the source: wait until it is through (at most 15 s)
            for _ in 0..<300 where engine.angle != w && engine.angleError == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        return ["angle": .whole(engine.angle), "angle_count": .whole(engine.angleCount),
                "error": engine.angleError.map { .text($0) } ?? .null]
    }

    func pressKey(_ key: String) async throws -> JSONValue {
        #if os(tvOS)
        // Build 12 (Engine task 47): the same shortcuts as Mac and iPad mapped onto the existing paths of the Siri Remote,
        // so a cockpit can send the same thing on all devices. These are not real remote buttons
        // (focus engine); for that use move_focus or pyatv from outside.
        let o = ui
        let effect: String
        switch key {
        case "space":
            guard session.playing else { throw ControlError("nothing_playing", "Nothing is playing.", status: 409) }
            o.input()
            engine.togglePlayPause()
            effect = engine.state == .playing ? "playing" : "paused"
        case "left", "right":
            guard session.playing else { throw ControlError("nothing_playing", "Nothing is playing.", status: 409) }
            let r = key == "left" ? -1 : 1
            o.input()
            engine.skip(by: Double(r * appSettings.skipStep))
            effect = "\(r * appSettings.skipStep) s"
        case "escape":
            // Like the Menu button: card, list, playback, otherwise one step back
            if o.nextEpisode.map != nil { o.nextEpisode.cancel(); effect = "next episode cancelled" }
            else if o.areTracksVisible { o.areTracksVisible = false; effect = "list closed" }
            else if engine.pendingJump != nil { engine.cancelJump(); effect = "jump canceled" }
            else if o.isPanelOpen { _ = o.panelBack(); effect = "panel back" }
            else if session.playing { session.closeNow(engine: engine); effect = "playback ended" }
            else {
                let before = display
                back()
                effect = display == before && o.path.isEmpty ? "already at the start" : "back"
            }
        case "i":
            guard session.playing else { throw ControlError("nothing_playing", "Nothing is playing.", status: 409) }
            appSettings.hud.toggle()
            effect = appSettings.hud ? "diagnostics on" : "diagnostics off"
        case "up", "down", "f", "s", "a":
            throw ControlError("not_supported", "Key \(WireValues.out(key, WireValues.key)) does not exist on tvOS (the TV controls the volume; tracks: navigate, "
                               + "select_audio_track, select_subtitles). On tvOS: space, left, right, escape, i.", status: 409)
        default:
            throw ControlError("invalid_request", "Key \(WireValues.out(key, WireValues.key)) does not exist.", status: 400)
        }
        return .object(["key": .text(key), "effect": .text(effect),
                        "volume": .number(Double((engine.volume * 100).rounded()) / 100),
                        "audio_track": engine.selectedAudioTrack.map { .whole(Int($0)) } ?? .null,
                        "subtitle_track": engine.selectedSubtitleTrack.map { .whole(Int($0)) } ?? .null,
                        "hud": .bool(appSettings.hud)])
        #else
        // Full screen belongs to the window, not to playback: f and Escape work without it too (run AL: after the "stopp" of
        // cadence-check.py the window was still in full screen, Escape gave 409 nothing_playing)
        #if os(macOS)
        let window = ["f", "escape"].contains(key)
        #else
        let window = false
        #endif
        guard session.playing || window else { throw ControlError("nothing_playing", "Nothing is playing.", status: 409) }
        let o = ui
        var effect: String
        switch key {
        case "space":
            o.input()
            engine.togglePlayPause()
            effect = engine.state == .playing ? "playing" : "paused"
        case "left", "right":
            let r = key == "left" ? -1 : 1
            o.input()
            engine.skip(by: Double(r * appSettings.skipStep))
            effect = "\(r * appSettings.skipStep) s"
        case "up", "down":
            PlaybackKeys.volume(engine, o, key == "up" ? 0.1 : -0.1)
            effect = o.keyHint ?? ""
        case "s":
            PlaybackKeys.subtitles(engine, o, session)
            effect = o.keyHint ?? "no subtitles"
        case "a":
            PlaybackKeys.audioTrack(engine, o, session)
            effect = o.keyHint ?? "only one audio track"
        case "i":
            appSettings.hud.toggle()
            effect = appSettings.hud ? "diagnostics on" : "diagnostics off"
        case "f":
            #if os(macOS)
            guard let w = PlaybackKeys.primaryWindow else { throw ControlError("not_possible", "No window.", status: 409) }
            let before = w.styleMask.contains(.fullScreen)
            w.toggleFullScreen(nil)
            effect = before ? "full screen off" : "full screen on"
            #else
            throw ControlError("not_supported", "Full screen only exists on the Mac.", status: 409)
            #endif
        case "escape":
            #if os(macOS)
            if !session.playing {
                guard let w = PlaybackKeys.primaryWindow, w.styleMask.contains(.fullScreen) else {
                    throw ControlError("nothing_playing", "Nothing is playing, and the window is not in full screen.", status: 409)
                }
                w.toggleFullScreen(nil)
                effect = "left full screen"
                break
            }
            #endif
            effect = PlaybackKeys.esc(engine, session, o)
        default:
            throw ControlError("invalid_request", "Key \(WireValues.out(key, WireValues.key)) does not exist.", status: 400)
        }
        var r: [String: JSONValue] = ["key": .text(key), "effect": .text(effect),
                                     "volume": .number(Double((engine.volume * 100).rounded()) / 100),
                                     "audio_track": engine.selectedAudioTrack.map { .whole(Int($0)) } ?? .null,
                                     "subtitle_track": engine.selectedSubtitleTrack.map { .whole(Int($0)) } ?? .null,
                                     "hud": .bool(appSettings.hud)]
        #if os(macOS)
        // Full screen switches with an animation: wait briefly, then read the state
        if key == "f" || key == "escape" { try? await Task.sleep(for: .milliseconds(1200)) }
        r["fullscreen"] = .bool(PlaybackKeys.primaryWindow?.styleMask.contains(.fullScreen) ?? false)
        #endif
        return .object(r)
        #endif
    }

    func selectProfile(_ id: String?, pin: String?, map: Bool) async throws -> JSONValue {
        let p = ui.profile
        if p.snapshot != .present { await p.load(server) }
        guard p.snapshot == .present else { throw ControlError("no_profiles", "The server has no profiles.", status: 409) }
        if let id {
            try await p.choose(id, pin: pin, server: server)
        } else if map {
            ui.settings = false
            p.cardOpen = true
            try? await Task.sleep(for: .milliseconds(400))
        } else {
            throw ControlError("invalid_request", "profile_id or show_card: true.", status: 400)
        }
        return p.json()
    }

    func jobs(title: String?) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.jobs
        await l.load(server)
        let list = l.list.filter { title == nil || $0.titleId == title }
        var o: [String: JSONValue] = ["snapshot": .text(l.snapshot.rawValue), "items": .list(list.map(l.structure))]
        if let m = l.message { o["message"] = .text(m) }
        if let title {
            let s = ui.titleState(title)
            await s.loadIfNeeded(server)
            if let dvd = s.convert {
                let a = l.conversion(title: title)
                o["convert"] = ["required": true, "file_id": .text(dvd.id), "job": a.map(l.structure) ?? .null,
                                  "playing_next": .bool(l.playAfterTranscoding.contains(title)),
                                  "may_create": server.canMaintain.map { .bool($0) } ?? .null]
            } else {
                let all = s.title?.variants ?? []
                o["convert"] = ["required": false, "transcoded": all.first { DVDVersion.isTranscoded($0, in: all) }.map { .text($0.id) } ?? .null,
                                  "can_mpeg2": .bool(DVDVersion.supportsMPEG2)]
            }
        }
        return .object(o)
    }

    func createJobOn(title: String, file: String?) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let s = ui.titleState(title)
        await s.loadIfNeeded(server)
        let d = file ?? (s.title?.variants ?? []).first(where: DVDVersion.isDVDOriginal)?.id
        let a = try await Transcoding.create(title: title, file: d, cache: ui.jobs, server: server)
        return ui.jobs.structure(a)
    }

    func createDetectTask(file: String, track: Int, language: String?) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let a = try await ui.jobs.detect(file: file, title: nil, track: track, language: language, server: server)
        return ui.jobs.structure(a)
    }

    func createTasks(title: [String]?, series: String?, season: Int?) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.jobs
        if l.snapshot == .unknown { await l.load(server) }
        let e = try await l.batch(JobBatch(kind: .convertVideo, titleIds: title, seriesId: series, season: season), server: server)
        ui.titleList.setTranscoding(Set(e.items.compactMap(\.titleId)), .waiting)
        return l.structure(e)
    }

    func enqueueDVDs(probe: Bool) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let u = ui.converter
        if probe {
            let e = try await u.loadPreview(server)
            return u.structure(e)
        }
        let e = try await u.enqueue(server, jobs: ui.jobs)
        ui.titleList.setTranscoding(Set(e.title.map(\.titleId)), .waiting)
        await ui.jobs.load(server)
        await ui.jobs.loadTranscodeCandidates(server)
        await u.loadOverview(server)
        return u.structure(e)
    }

    func jobsOverview() async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let u = ui.converter
        await u.loadOverview(server)
        switch u.overviewState {
        case .present: if let x = u.overview { return u.structure(overview: x) }
        case .not_supported: throw ControlError("not_supported", "The server does not know GET /jobs/overview.", status: 404)
        case .no_access: throw ControlError("no_access", "The access lacks the read permission.", status: 403)
        default: break
        }
        throw ControlError("server_error", "Overview not readable.", status: 502)
    }

    func transcoderSettings() async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let u = ui.converter
        await u.loadSettings(server)
        switch u.settingsState {
        case .present: if let e = u.settings { return u.structure(settings: e) }
        case .not_supported: throw ControlError("not_supported", "The server does not know GET /settings.", status: 404)
        case .no_access: throw ControlError("no_access", "The access lacks the right verwalten.", status: 403)
        default: break
        }
        throw ControlError("server_error", u.settingsError ?? "Settings not readable.", status: 502)
    }

    func setTranscoderSettings(_ change: [String: JSONValue]) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let a: SettingsChange
        do {
            a = try JSONDecoder().decode(SettingsChange.self, from: JSONEncoder().encode(JSONValue.object(change)))
        } catch {
            throw ControlError("invalid_request", "Invalid settings: \(error)", status: 400)
        }
        let u = ui.converter
        return u.structure(settings: try await u.set(a, server: server))
    }

    func pendingTranscodes() async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.jobs
        await l.loadTranscodeCandidates(server)
        return ["count": .whole(l.pendingTranscodeCount ?? 0), "titles": .list(l.pendingTranscodes.map { t in
            var o: [String: JSONValue] = ["title_id": .text(t.id), "title": .text(TasksView.name(t))]
            if let j = t.year { o["year"] = .whole(j) }
            if let s = t.series {
                o["series_id"] = .text(Series.key(s))
                o["season"] = .whole(s.season)
                o["episode"] = .whole(s.episode)
            }
            return .object(o)
        })]
    }

    func cancelTask(_ id: String) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.jobs
        if l.snapshot == .unknown { await l.load(server) }
        guard l.list.contains(where: { $0.id == id }) else { throw ControlError("not_found", "Job \(id) does not exist.", status: 404) }
        try await l.cancel(id, server: server)
        return ["snapshot": .text(l.snapshot.rawValue), "items": .list(l.list.map(l.structure))]
    }

    func serverStatus() async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.serverPage
        await l.loadServer(server)
        await l.loadHealth(server)
        if l.reasons.contains(.converterWithoutTool) { await ui.converter.loadOverview(server) }
        if server.canManage != false { await ui.converter.loadSettings(server) }
        return l.json(server, converter: ui.converter)
    }

    /// The server cannot do the operation (capabilities, checklist 1.0.0 section 4): 409 instead of a 404 from the server
    static func notSupported(_ was: String) -> ControlError {
        ControlError("not_supported", "\(was): this server cannot do that (get_server_status.capabilities).", status: 409)
    }

    /// Read the self-update (`GET /update`, with `now` first `POST /update/check`)
    func serverUpdate(now: Bool) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.serverPage
        await l.loadServer(server)
        if now, server.canManage == true { await l.checkForUpdate(server) } else { await l.loadUpdate(server) }
        return l.updateJSON(server)
    }

    /// Install the offered version; `version` must be the offered one (confirmation via the control API)
    func installServerUpdate(version: String, despiteStream: Bool) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        guard server.canManage != false else {
            throw ControlError("no_permission", "Installing needs the right verwalten for the app's access.", status: 403)
        }
        let l = ui.serverPage
        await l.loadUpdate(server)
        guard let a = l.update else {
            throw ControlError(l.updateStatus == .no_access ? "no_permission" : "not_supported",
                               "Update status not readable (\(l.updateStatus.rawValue)).",
                               status: l.updateStatus == .no_access ? 403 : 409)
        }
        guard let v = a.available?.version else {
            throw ControlError("no_update", "The server offers no newer version (state \(a.state.rawValue)).", status: 409)
        }
        guard v == version else {
            throw ControlError("version_mismatch", "Offered is \(v), not \(version).", status: 409)
        }
        try await l.installUpdate(server, version: v, despiteStream: despiteStream)
        return l.updateJSON(server)
    }

    func setBackup(_ time: String?) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.serverPage
        do {
            try await l.setBackup(time, server: server, converter: ui.converter)
        } catch let f as ControlError where f.code == "invalid_request" {
            // The server rejects the time (400, LibraryClient turns it into 502): the input came from the caller, so 400
            // with the server's message time_format ("time HH:MM, e.g. 03:30") in the app's language
            throw ControlError("invalid_request", f.message, status: 400, serverMessage: f.serverMessage, display: ErrorText.display(f))
        }
        return l.backupJSON(server, converter: ui.converter)
    }

    func sources(preview: Bool) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.serverPage
        await l.loadSources(server)
        if preview {
            for q in l.sources where !(l.orphaned(q.id) ?? []).isEmpty { _ = try? await l.preview(q.id, server) }
        }
        return l.sourcesJSON(server)
    }

    func getSourceFindings(_ source: String) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.serverPage
        if l.sources.isEmpty { await l.loadSources(server) }
        guard l.sources.contains(where: { $0.id == source }) else {
            throw ControlError("not_found", "Source \(source) unknown (list_sources).", status: 404)
        }
        if l.info == nil { await l.loadServer(server) }
        guard l.capabilities.supports(.findings) else { throw Self.notSupported("Findings (GET /sources/{id}/findings)") }
        await l.loadFindings(source, server)
        guard l.capabilities.supports(.findings) else { throw Self.notSupported("Findings (GET /sources/{id}/findings)") }
        guard let b = l.findings[source] else { throw ControlError("not_found", "Source \(source) unknown.", status: 404) }
        guard b.data != nil else {
            let permission = server.canManage == false
            throw ControlError(permission ? "no_access" : "server_error", b.message ?? "Findings not readable.", status: permission ? 403 : 502)
        }
        return l.findingsJSON(source)
    }

    /// Preview for the source scan via the control API: source, files, last scanned, running scan
    func scanPreview(_ id: String) -> String {
        let l = ui.serverPage
        guard let q = l.sources.first(where: { $0.id == id }) else { return "Source \(id) unknown (sources_read)" }
        var t = ["\(q.name): \(ServerPageStore.sourceText(q))"]
        if let a = l.scan[id] { t.append("Scan \(a.id) \(a.status.rawValue)") }
        if server.canMaintain == false { t.append("without the maintain permission") }
        return t.joined(separator: "; ")
    }

    func connection(check: Bool) async throws -> JSONValue {
        let w = ui.connection
        if check { await w.tryNow() }
        var o = w.json(playback: NetworkReconnect.shared.current)
        if case .object(var x) = o {
            x["restart"] = ui.restart.json()
            x["progress_pending"] = .whole(reporter?.pendingCount ?? 0)
            x["progress_reported_late"] = .whole(reporter?.reportedLater ?? 0)
            o = .object(x)
        }
        return o
    }

    func notAvailable() async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.unplayable
        await l.load(server)
        return l.json(ui.approval)
    }

    func retryTask(_ id: String) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let l = ui.jobs
        if l.snapshot == .unknown { await l.load(server) }
        guard l.list.contains(where: { $0.id == id }) else { throw ControlError("not_found", "Job \(id) does not exist.", status: 404) }
        let new = try await l.retry(id, server: server)
        return ["new": l.structure(new), "snapshot": .text(l.snapshot.rawValue), "items": .list(l.list.map(l.structure))]
    }

    func watchlist() async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        await ui.watchlist.loadIfStale(server, list: ui.titleList, alter: 5)
        return ui.watchlist.json()
    }

    func setWatchlist(_ title: String, _ on: Bool) async throws -> JSONValue {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        let m = ui.watchlist
        if m.snapshot == .unknown { await m.load(server, list: ui.titleList) }
        try await m.set(title, on, server: server, list: ui.titleList)
        return m.json()
    }

    func changeMatching(_ title: String, _ fields: [String: JSONValue]) async throws -> JSONValue {
        if case .title(let open)? = ui.path.last, open == title, !session.playing {} else { try await openTitle(title) }
        guard server.canMaintain == true else { throw ControlError("no_access", "The access lacks the maintain permission.", status: 403) }
        let s = ui.titleState(title)
        s.openEditor()
        func text(_ k: String) -> String? {
            switch fields[k] {
            case .text(let t)?: t
            case .whole(let n)?: String(n)
            case .number(let z)?: String(Int(z))
            case .null?: ""
            default: nil
            }
        }
        // Keys arrive in English (change_matching); kind carries the internal value film/folge
        if let t = text("title") { s.matchingInput.title = t }
        if let j = text("year") { s.matchingInput.year = j }
        if let a = text("kind") {
            guard a == "film" || a == "episode" else { throw ControlError("invalid_request", "kind: movie or episode.", status: 400) }
            s.matchingInput.episode = a == "episode"
        }
        if let v = text("series") { s.matchingInput.series = v }
        if let v = text("season") { s.matchingInput.season = v }
        if let v = text("episode") { s.matchingInput.number = v }
        if let f = await s.applyChange(server, ui: ui) { throw ControlError("matching_failed", f, status: 400) }
        let i = s.title?.identity
        return .object(["title_id": .text(title), "status": .text(i?.status.rawValue ?? "-"),
                        "message": s.matchingNotice.map { .text($0) } ?? .null, "undo_available": .bool(s.matchingUndo != nil),
                        "identity": i.flatMap { try? JSONValue.off($0) } ?? .null])
    }

    func confirmNotice(_ id: String, action: String) async throws -> JSONValue {
        try ui.setup.confirm(id, action: action)
    }

    func ageRating() async -> JSONValue {
        await ui.approval.loadIfNeeded(server)
        return ui.approval.json(hiddenCount: ui.titleList.hiddenCount)
    }

    func setAgeRating(_ a: JSONValue) async throws -> JSONValue {
        let f = ui.approval
        // Input keys of set_age_rating: level, off, show_unrated, new_pin, pin
        let level = a["level"]?.whole
        if a["level"] != nil, a["level"] != .null, level == nil { throw ControlError("invalid_request", "level: number (0, 6, 12, 16, 18) or null.", status: 400) }
        let off = a["off"]?.bool == true || a["level"] == .null
        try f.set(pin: a["pin"]?.text, level: level, off: off, showUnrated: a["show_unrated"]?.bool, newPin: a["new_pin"]?.text)
        await f.load(server)
        if case .title(let id)? = ui.path.last, let t = ui.titleState(id).title, !f.shows(f.verdict(t)) {
            if session.playing, session.titleID == id { session.closeNow(engine: engine) }
        }
        return f.json(hiddenCount: ui.titleList.hiddenCount)
    }

    func unlockTitle(_ title: String, pin: String) throws -> JSONValue {
        try ui.approval.unlock(title, pin: pin)
        return ui.approval.json(hiddenCount: ui.titleList.hiddenCount)
    }

    func setLibraryFilter(_ f: LibraryFilter) async throws -> ViewState {
        guard server.paired else { throw ControlError("no_server", "No paired server; first connect_server and pair_server.", status: 409) }
        let l = ui.titleList
        var k = l.criteria
        var kind = l.filter
        if let a = f.kind {
            guard let new = TitleList.Filter(rawValue: a) else { throw ControlError("invalid_request", "kind: all, movies or series.", status: 400) }
            kind = new
        }
        if let g = f.genre {
            let t = g.trimmingCharacters(in: .whitespaces)
            // Name instead of id: take the id from GET /genres when the name matches (the server also takes names)
            k.genre = t.isEmpty ? nil : l.genreID(name: t) ?? t
        }
        for (value, path) in [(f.yearFrom, \TitleList.Criteria.yearFrom), (f.yearTo, \TitleList.Criteria.yearTo)] {
            guard let j = value else { continue }
            guard j == 0 || (1000...9999).contains(j) else { throw ControlError("invalid_request", "Year with four digits or 0.", status: 400) }
            k[keyPath: path] = j == 0 ? nil : j
        }
        if let v = k.yearFrom, let b = k.yearTo, v > b { throw ControlError("invalid_request", "year_from is after year_to.", status: 400) }
        if let o = f.sort {
            guard o.isEmpty || TitleList.Criteria.sortOrders.contains(o) || o == "-name" else {
                throw ControlError("invalid_request", "sort: name, year, added, runtime, with - descending, or empty.", status: 400)
            }
            k.sort = o.isEmpty || o == "name" ? nil : o
        }
        ui.settings = false
        if session.playing { session.closeNow(engine: engine) }
        if ui.path != [.library] { ui.path = [.library] }
        l.filter = kind
        ui.range = .from(kind)
        l.criteria = k
        if let s = f.search { l.search = s }
        await l.loadIfNeeded(server)
        await ui.continueWatching.loadIfStale(server, list: l)
        return viewNode()
    }

    func setDiagnosticsDisplay(on: Bool) async -> JSONValue {
        appSettings.hud = on
        // Wait briefly so a measurement that was just shown has first values
        if on, session.playing { try? await Task.sleep(for: .milliseconds(1200)) }
        return ["on": .bool(appSettings.hud), "values": on ? await hudValues() : [:]]
    }

    func frameEdges() async -> JSONValue {
        FrameEdgesCheck.shared.snapshot(wasShown: await engine.diagnostics().displayedGeometry)
    }

    func setPictureEdges(active: Bool?, pattern: Bool?, offsetX: Double?, offsetY: Double?, size: Double?,
                          reset: Bool, save: Bool) async -> JSONValue {
        let p = FrameEdgesCheck.shared
        // Turn on first, turn off last (discards unsaved changes): so values and saving of a request
        // with active false still apply
        if active == true { p.active = true }
        if reset { p.reset() }
        if let pattern { p.pattern = pattern }
        p.set(offsetX: offsetX, offsetY: offsetY, size: size)
        if save { p.save() }
        if active == false { p.active = false }
        // layer placed again and wait for a measurement of the panel
        try? await Task.sleep(for: .milliseconds(300))
        return await frameEdges()
    }

    /// Numbers of the HUD (empty while it does not measure during playback)
    func hudValues() async -> JSONValue {
        guard HUDMeasurement.shared.running else { return [:] }
        return .object(HUDState.readInto(engine, await engine.diagnostics()).values)
    }

    func diagnosis() async -> JSONValue {
        StutterLog.shared.work("diagnose_read")
        let raw = await engine.diagnostics()
        var d = (try? JSONValue.off(raw)) ?? [:]
        if case .object(var o) = d {
            // Listening test (run AM): audio path, counters and interventions with a check per item
            o["listening_test"] = ListeningTest.snapshot(raw, titleID: session.titleID, fileID: session.fileID,
                                           audioPCM: appSettings.decodeAudioInApp)
            if HUDMeasurement.shared.running { o["hud"] = await hudValues() }
            o["display"] = DisplayMode.shared.snapshot()
            // navigate title_id: how often the detail page had to be set again (docs/offen.md 1r)
            // and who wrote the path last (app or stapel = NavigationStack), the last 40 changes
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            o["control"] = .object(["path_updated": .whole(pathReapplied),
                                      "path_log": .list(ui.pathLog.map {
                                          ["time": .text(f.string(from: $0.time)), "from": .text($0.from), "location": .list($0.spot.map(JSONValue.text)),
                                           "alt": .list($0.old.map(JSONValue.text)), "new": .list($0.new.map(JSONValue.text))]
                                      })])
            // Position of the video layer and geometry of the frames (finding Apple TV 13, bar on the left)
            o["geometry"] = VideoPlacement.shared.snapshot(wasShown: raw.displayedGeometry, kinds: raw.frameGeometry)
            // Match frame rate and cadence (docs/offen.md 0s (1)): display Hz, content rate, dropped per s, jitter
            let measured = HUDMeasurement.shared.displayHz ?? DisplayMode.shared.snapshot().object?["measured_hz"]?.number
            o["frame_rate_adjust"] = MatchFrameRate.shared.snapshot(measuredHz: measured)
            o["cadence"] = cadenceState(measuredHz: measured, hud: o["hud"]?.object)
            // Memory per region also without smoothing (comparison; with smoothing also in the converter counters, memory)
            o["memory"] = .object(["ranges": Self.memoryRegionsJSON(MemoryRegions.measureBuffered())])
            // Energy (Engine task 26, point 4): battery, consumption per minute with and without smoothing, range, thermal state
            // over time; also without smoothing (comparison run), with smoothing also in the converter counters, power
            let stream = Energy.json(engine, service: SmoothingService.shared)
            o["power"] = stream
            if var g = Self.smoothingStats(raw.converter, last: raw.lastConverter, network: raw.smoothingSafetyNet)?.object {
                // Automatic (Engine task 18): request, choice with reason, idle, fallbacks and switches with position
                g["preference"] = .text(SmoothingService.shared.wish.rawValue)
                if let e = raw.smoothingChoice {
                    g["selected"] = .text(e.mode.rawValue); g["automatic"] = .bool(e.automatic); g["choice_reason"] = .text(e.reason)
                }
                g["idle"] = .bool(raw.smoothingIdle ?? false)
                if let p = raw.smoothingLog { g["protocol"] = .list(p.map { .text($0) }) }
                // Start and seek (Engine task 20, point 3): the last one, with first frame and first intermediate frame
                if let st = raw.playbackStarts?.last { g["start"] = Self.startJSON(st) }
                g["power"] = stream
                o["smoothing_numbers"] = .object(g)
            }
            // All starts of this playback (open, seek, restart), also without smoothing; the app startup sequence
            // (requests at app launch) stays under "startfolge"
            if let j = engine.lastJump { o["last_jump"] = .text(j) }
            // Jumps the viewer may make next, their data is fetched in advance: steps "+10", positions "600"
            o["jump_targets"] = .list(engine.jumpHints.positions.map { .text(String(format: "%.0f", $0)) }
                + engine.jumpHints.steps.map { .text(String(format: "%+.0f", $0)) })
            o["playback_start"] = .list((raw.playbackStarts ?? []).map(Self.startJSON))
            // Prewarmed processor configurations (detail page, Engine task 28): "niedrigeLatenz 720x576 n=1: 1440 ms"
            o["prewarmed"] = .list((raw.prewarmed ?? []).map { .text($0) })
            if let w = session.versionChoice, session.titleID != nil { o["version_picker"] = .text(w) }
            // Matching changes applied (own ones and match.changed from the server)
            o["match"] = ui.matchingFollowUp.snapshot
            // Settings > Jobs: per open the ms until it appears and evaluations of body (offen.md 1m)
            o["jobs_open"] = TasksMeasurement.json()
            // with the focus (like get_view.focus, but without the element list: with 10,000 titles 1 MB and 200 ms on the
            // main thread, which disturbs a measurement while scrolling)
            var fl = Fluidity.shared.json()
            if case .object(var f) = fl {
                f["focus"] = ui.focus.map { .text($0) } ?? .null
                // Finding 14/16: plain magnification (default) or the system's card effect (`-tile-style card`)
                f["tile_style"] = .text(LaunchArguments.useSimpleTiles ? "simple" : "card")
                fl = .object(f)
            }
            o["ui"] = fl
            o["library_last"] = CatalogLoad.json(list: ui.titleList, poster: PosterCache.current)
            o["audio_pcm"] = Self.audioPCMState(settings: appSettings.decodeAudioInApp)
            o["audio_off"] = audioOffState()
            o["server_last"] = ServerLoadWatchdog.shared.json()
            // 429 from the server: rejections, given up, waited (request limit, never a loop)
            if let g = try? JSONValue.off(await RequestLimit.shared.snapshot()) { o["request_limit"] = g }
            // Staggered start: when the core was done and when the secondary requests started (StartupSequence.swift)
            o["startup_sequence"] = .list(StartupSequence.proto.map { .text($0) })
            o["restore"] = ui.restoration.json()
            // Scene changes with time, context and guess; how the previous run ended (finding 11)
            o["lifecycle"] = Lifecycle.json()
            // What Feedback & Support would attach (checkbox on or off), to check for tokens and names
            o["feedback_attachment"] = .text(await DiagnosticsAttachment.create(engine: engine, server: server))
            // Hitch log of the last minute (run AL): main thread, dropped frames, network, periodic work
            o["stutter"] = StutterLog.shared.json()
            #if os(macOS)
            // Mac in everyday use: sleep blocked, window remembered, full screen, audio output device
            var mac: [String: JSONValue] = [:]
            for (k, v) in MacEveryday.snapshot() {
                if let b = v as? Bool { mac[k] = .bool(b) } else if let t = v as? String { mac[k] = .text(t) }
            }
            mac["audio_device"] = raw.audioDevice.map { .text($0) } ?? .null
            mac["audio_device_switch"] = .whole(raw.audioDeviceChanges)
            o["mac"] = .object(mac)
            #endif
            o["search"] = searchState()
            d = .object(o)
        }
        return d
    }

    /// Library search while typing: requests, cancelled ones (new input), most in flight at once (should be 1)
    func searchState() -> JSONValue {
        let z = ui.titleList.searchCounts
        return .object(["requests": .whole(z.requests), "reloaded": .whole(z.loadedLater), "canceled": .whole(z.canceled), "in_flight": .whole(z.inFlightCount),
                        "at_most_in_flight": .whole(z.maxInFlight), "last_ms": z.lastMs.map { .number($0) } ?? .null,
                        "last_text": z.lastText.map { .text($0) } ?? .null,
                        "last_hits": z.lastHits.map { .whole($0) } ?? .null,
                        "delay_ms": .whole(250)])
    }

    /// Mac: switch the display mode in full screen (only there)
    func switchDisplaySetting() -> [Setting] {
        #if os(macOS)
        [Setting(name: "app.display_toggle", value: .bool(appSettings.switchDisplay), type: "boolean",
                     description: "Mac: in full screen switch the display mode to a fixed rate with an integer multiple (25 frames/s → 50 Hz), back when leaving; state in diagnose under frame_rate_adjust.modus")]
        #else
        []
        #endif
    }

    // MARK: Diagnostics export (device runs)

    /// One file for device runs: hitch log, cadence, listening test and feedback attachment at the top, plus app, device,
    /// playback and the rest of diagnose. On the Mac via the save dialog (Help ▸ Export Diagnostics …) or
    /// `export_diagnostics` with `path`; on iOS and tvOS it comes back in the answer of `export_diagnostics`.
    func diagnosticsPackage() async -> (name: String, data: Data, content: JSONValue) {
        let d = await diagnosis()
        var rest = d.object ?? [:]
        var o: [String: JSONValue] = ["kind": .text("cinevia-diagnose"), "version": .whole(1)]
        let now = Date()
        o["created"] = .text(ISO8601DateFormatter().string(from: now))
        let info = Bundle.main.infoDictionary ?? [:]
        o["app"] = .object(["version": .text(info["CFBundleShortVersionString"] as? String ?? "?"),
                            "build": .text(info["CFBundleVersion"] as? String ?? "?"), "platform": .text(Self.platform),
                            "system": .text(ProcessInfo.processInfo.operatingSystemVersionString)])
        if let g = try? JSONValue.off(device()) { o["device"] = g }
        if let z = try? JSONValue.off(state()) { o["playback"] = z }
        for k in ["stutter", "cadence", "listening_test", "feedback_attachment"] {
            o[k] = rest.removeValue(forKey: k) ?? .null
        }
        o["diagnose"] = .object(rest)
        let content = JSONValue.object(o)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = (try? e.encode(content)) ?? Data()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let device = deviceName.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "-" }.joined()
        return ("cinevia-diagnose-\(device)-\(f.string(from: now)).json", data, content)
    }

    func exportDiagnostics(path: String?) async throws -> JSONValue {
        let p = await diagnosticsPackage()
        var o: [String: JSONValue] = ["file_name": .text(p.name), "bytes": .whole(p.data.count)]
        guard let path, !path.isEmpty else {
            o["content"] = p.content
            return .object(o)
        }
        #if os(macOS)
        // Sandbox: writing works into the container and (entitlement files.downloads) into the Downloads folder;
        // "downloads" is the shortcut for it
        var url = path.lowercased() == "downloads"
            ? (FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory()))
            : URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        var folder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &folder), folder.boolValue {
            url.appendPathComponent(p.name)
        }
        do {
            try p.data.write(to: url, options: .atomic)
        } catch {
            throw ControlError("not_possible", "Diagnostics not written to \(url.path): \(error.localizedDescription) "
                               + "(the app runs in the sandbox: path \"downloads\" writes into the Downloads folder; without path "
                               + "the file is in the answer)", status: 409)
        }
        // In the sandbox Container/Data/Downloads is a link to the real Downloads folder
        o["path"] = .text(url.resolvingSymlinksInPath().path)
        return .object(o)
        #else
        throw ControlError("not_supported", "path only exists on the Mac; without path the file is in the answer (content, file_name).",
                           status: 422)
        #endif
    }

    #if os(macOS)
    /// Help ▸ Export Diagnostics …: save dialog with a suggested name
    func saveDiagnostics() async {
        let p = await diagnosticsPackage()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = p.name
        panel.allowedContentTypes = [.json]
        panel.message = String(localized: "Stutter log, cadence, listening test and feedback attachment in one file")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try p.data.write(to: url, options: .atomic)
            LaunchArguments.log("DIAGNOSTICS exported \(url.path) (\(p.data.count) bytes)")
        } catch {
            let a = NSAlert(error: error)
            a.runModal()
        }
    }
    #endif

    /// Converter counters for diagnostics (smoothing counters, only while it runs): cuts at which it repeated the
    /// old frame instead of blending, and what it interpolated (owner's finding: blended frames at cuts)
    /// Smoothing counters in diagnostics: converter counters (after turning off the last ones, converter active false)
    /// and the safety net (warm-up, window, verdict, reason)
    /// Playback start as JSON (ms since open or seek; "gezeigt" computed from the clock, PlaybackStart.swift)
    static func startJSON(_ st: CineviaEngine.PlaybackStart) -> JSONValue {
        func z(_ v: Double?) -> JSONValue { v.map { .number(($0 * 10).rounded() / 10) } ?? .null }
        var o: [String: JSONValue] = ["kind": .text(st.kind), "target_s": .number(st.targetS), "mode": .text(st.method), "text": .text(st.short),
                                     "ready_ms": z(st.readyMs), "first_frame_ms": z(st.firstFrameMs), "play_ms": z(st.playMs),
                                     "shown_ms": z(st.shownMs), "interpolated_frame_queued_ms": z(st.pairQueuedMs),
                                     "interpolated_frame_shown_ms": z(st.pairMs), "resumed": .whole(st.resumes.count)]
        o["resume"] = .list(st.resumes.map { a in
            ["reason": .text(a.reason), "target_s": .number(a.targetS), "start_ms": z(a.beginMs), "converter_ms": z(a.converterMs),
             "setup_ms": z(a.setupMs), "converter_parallel": a.converterParallel.map { .bool($0) } ?? .null,
             "seek_ms": z(a.seekMs), "reserve_ms": z(a.reserveMs), "stopped_ms": z(a.stoppedMs), "flushed_ms": z(a.flushedMs),
             "first_audio_ms": z(a.firstAudioMs), "clock_ms": z(a.clockMs), "read_wait_ms": z(a.readWaitMs), "audio_joined_ms": z(a.audioJoinedMs),
             "audio_difference_ms": z(a.audioDifferenceMs)]
        })
        if let l = st.warmup {
            o["startup"] = ["mode": .text(l.mode), "hidden": .whole(l.hidden), "first_decoded_ms": z(l.firstDecodedMs),
                           "first_output_ms": z(l.firstOutputMs), "source_frames": .whole(l.sourceFrames),
                           "first_call_start_ms": z(l.firstCallStartMs), "first_call_ms": z(l.firstCallMs),
                           "first_call_error": l.firstCallError.map(JSONValue.text) ?? .null,
                           "first_interpolated_frame_ms": z(l.firstInterpolatedFrameMs), "wait_from_ms": z(l.waitStartMs)]
        }
        return .object(o)
    }

    /// Process memory per region: ledger (footprint, anonymous, graphics/media/neural, purgeable) and regions by tag.
    /// purgeable (non-volatile) counts in the footprint, but partly already lies in intern/grafik (do not add)
    static func memoryRegionsJSON(_ b: MemoryRegions) -> JSONValue {
        .object([
            "footprint_mb": .number(b.footprintMB), "footprint_peak_mb": .number(b.footprintPeakMB),
            "intern_mb": .number(b.internalMB), "compressed_mb": .number(b.compressedMB), "graphics_mb": .number(b.graphicsMB),
            "media_mb": .number(b.mediaMB), "neural_mb": .number(b.neuralMB), "purgeable_mb": .number(b.purgeableMB),
            "purgeable_volatile_mb": .number(b.purgeableVolatileMB),
            "regions": .object(Dictionary(uniqueKeysWithValues: b.ranges.map { r in
                (r.name, JSONValue.object(["mb": .number(r.mb), "resident_mb": .number(r.residentMB), "count": .whole(r.regions)]))
            })),
            "measurement_ms": .number(b.measurementMs)])
    }

    static func smoothingStats(_ active: FrameRateConverter.Stats?, last: FrameRateConverter.Stats? = nil,
                                network: SmoothingSafetyNet.Status? = nil) -> JSONValue? {
        var sn: JSONValue?
        if let n = network {
            var o: [String: JSONValue] = [
                "verdict": .text(n.verdict), "startup_reason": .text(n.startupReason), "startup_rest_s": .number((n.startupRemainingS * 10).rounded() / 10),
                "window_too_late": .whole(n.windowsLate), "window_output": .whole(n.windowsOutput),
                "too_late_in_startup": .whole(n.lateDuringStartup), "highest_share": .number((n.highestShare * 1000).rounded() / 1000),
                "limit_too_late": .whole(n.limitLate), "limit_share": .number(n.limitShare),
                "startup_s": .number(n.startupS), "window_s": .number(n.windowS),
                "mode": .text(n.mode), "messages": .whole(n.messages), "renderer_counter": .bool(n.rendererCounter),
                // Pipeline latency: when enqueuing, against the clock (no verdict from it; finding 36bca63)
                "pipeline_late_queued": .whole(n.lateTotal), "pipeline_late_over_one_frame": .whole(n.lateSignificant),
                "pipeline_lateness_ms_mean": .number(n.delayMsMean), "pipeline_lateness_ms_max": .number(n.delayMsMax)]
            if let v = n.rendererDropped { o["renderer_discarded"] = .whole(v) }
            // Cadence verdict (second finding 68af257), idle and restart, switches, device load
            o["cadence_broken"] = .whole(n.cadenceDefect); o["cadence_output"] = .whole(n.cadenceOutput)
            o["cadence_highest_share"] = .number(n.cadenceHighestShare)
            o["cadence_limit_share"] = .number(SmoothingSafetyNet.cadenceShare); o["cadence_window_s"] = .number(SmoothingSafetyNet.cadenceWindowS)
            // Dropped frames count only with a cause (finding 671e162); without a cause only counted
            o["cadence_discarded"] = .whole(n.cadenceDropped); o["cadence_without_interpolated_frame"] = .whole(n.cadenceWithoutInterpolatedFrame)
            if let u = n.cadenceCause { o["cadence_cause"] = .text(u) }
            o["cadence_without_cause"] = .whole(n.cadenceWithoutCause)
            o["cadence_without_cause_highest_share"] = .number(n.cadenceWithoutCauseHighestShare)
            o["cadence_cause_frames"] = .whole(SmoothingSafetyNet.cadenceCauseFrames)
            o["fallbacks"] = .whole(n.fallbacks); o["restarts"] = .whole(n.restarts); o["switch"] = .whole(n.change)
            if let v = n.calmS { o["calm_s"] = .number(v) }
            if let v = n.restartInS { o["restart_in_s"] = .number(v) }
            if let v = n.lastFallback { o["last_fallback"] = .text(v) }
            if let l = n.last {
                o["last"] = .object(["system_percent": .number(l.systemPercent), "app_percent": .number(l.ownPercent),
                                     "foreign_percent": .number((l.foreignPercent * 10).rounded() / 10), "cores": .whole(l.cores),
                                     "thermal": .text(l.thermal), "power_saving": .bool(l.lowPowerMode)])
            }
            if let u = n.loadCause { o["cause"] = .text(u) }
            if let v = n.leadMsMean { o["pipeline_lead_ms_mean"] = .number(v) }
            if let v = n.leadMsMin { o["pipeline_lead_ms_min"] = .number(v) }
            if let g = n.reason { o["reason"] = .text(g) }
            sn = .object(o)
        }
        // Memory per region (Engine task 22): freshly measured, not from the converter's last numbers
        let ranges = memoryRegionsJSON(MemoryRegions.measureBuffered())
        guard let w = active ?? last else { return sn.map { .object(["converter_active": .bool(false), "safety_net": $0]) } }
        var o: [String: JSONValue] = [
            "converter_active": .bool(active != nil), "signature_us_max": .number((w.signatureUsMax * 10).rounded() / 10),
            "cut_detection": .bool(w.cutDetection), "cuts_detected": .whole(w.cutsDetected),
            "brightness_jumps": .whole(w.brightnessJumps), "overrun": .whole(w.tail),
            "interpolated": .whole(w.interpolatedFrames), "repeated": .whole(w.retried), "passed_through": .whole(w.passedThrough),
            "without_signature": .whole(w.withoutSignature), "signature_us": .number((w.signatureUsMean * 10).rounded() / 10)]
        if let t = w.lastCutS { o["last_cut_s"] = .number((t * 1000).rounded() / 1000) }
        if let v = w.lastCutValue { o["last_cut_value"] = .number((v * 1000).rounded() / 1000) }
        if let m = w.lastCutMedian { o["last_cut_median"] = .number((m * 1000).rounded() / 1000) }
        // Latency limit (finding 36bca63) and history every 10 s
        o["skipped_pairs"] = .whole(w.skippedPairs)
        o["skipped_frames"] = .whole(w.skippedFrames)
        o["catch_up_phases"] = .whole(w.catchUpPhases)
        o["processor_ms_mean"] = .number((w.processorMsMean * 10).rounded() / 10)
        o["processor_ms_max"] = .number((w.processorMsMax * 10).rounded() / 10)
        o["processor_ms_estimate"] = .number(w.processorMsEstimate)
        // If the processor fails (finding 206b016: niedrigeLatenz on the Mac), with code
        o["processor_calls"] = .whole(w.processorCalls)
        o["processor_error"] = .whole(w.processorErrors)
        if let f = w.lastError { o["last_error"] = .text(f) }
        o["latency_ms_mean"] = .number((w.latencyMsMean * 10).rounded() / 10)
        o["rest"] = .bool(w.idle); o["rest_frames"] = .whole(w.idleFrames)
        if let v = w.leadMsLast { o["lead_ms_last"] = .number(v) }
        if let v = w.leadMsMin { o["lead_ms_min"] = .number((v * 10).rounded() / 10) }
        // Processor spikes with kind (finding 671e162: 485 ms) and calls without continuity (submissionMode random)
        o["peaks_total"] = .whole(w.peaksTotal); o["not_continuous"] = .whole(w.nonContiguous)
        // Warm-ups after a gap without calls (pause, idle, buffering; finding f657137) and the last warm-up
        o["cold_startups"] = .whole(w.coldStartups)
        // Watchdog (finding f657137-2): calls over the limit, pairs in emergency mode with source frames
        o["overdue_calls"] = .whole(w.overdueCalls)
        o["emergency_pairs"] = .whole(w.emergencyPairs)
        o["call_limit_ms"] = .number(FrameRateConverter.callLimitS * 1000)
        if let ms = w.lastOverdueCallMs { o["last_overdue_call_ms"] = .number(ms) }
        let on = w.warmup
        var startupInfo: [String: JSONValue] = ["mode": .text(on.mode), "source_frames": .whole(on.sourceFrames)]
        if let v = on.afterGapS { startupInfo["after_gap_s"] = .number(v) }
        if let v = on.firstCallMs { startupInfo["first_call_ms"] = .number(v) }
        if let v = on.waitStartMs { startupInfo["wait_from_ms"] = .number(v) }
        if let v = on.firstInterpolatedFrameMs { startupInfo["first_interpolated_frame_ms"] = .number(v) }
        o["startup"] = .object(startupInfo)
        o["peaks"] = .list(w.peaks.map { sp in
            var e: [String: JSONValue] = ["t": .number(sp.t), "pts": .number(sp.pts), "ms": .number(sp.ms), "kind": .text(sp.kind),
                                         "waiting_output": .whole(sp.pendingOutput), "memory_mb": .number(sp.memoryMB)]
            if let v = sp.leadMs { e["lead_ms"] = .number(v) }
            return .object(e)
        })
        // Memory per holder (Engine task 19 (c)) and compact output (420v instead of RGhA)
        let sp = w.memory
        o["memory"] = .object([
            "process_mb": .number(sp.processMB), "reason_mb": .number(sp.baseMB), "setup_mb": .number(sp.setupMB),
            "frame_buffer_count": .whole(sp.uniqueCount), "frame_buffer_mb": .number(sp.uniqueMB), "rest_mb": .number(sp.remainderMB),
            "holder": .object(Dictionary(uniqueKeysWithValues: sp.holders.map { h in
                (h.name, JSONValue.object(["count": .whole(h.count), "mb": .number(h.mb), "formats": .text(h.formats)]))
            })),
            // Pools in flux (finding f657137: rest 608 MB): distinct surfaces of the last 10 s per pool
            // live surfaces per pool, of which free in the pool, and new allocations since setup (Engine 22)
            "pools": .object(Dictionary(uniqueKeysWithValues: sp.pools.map { h in
                (h.name, JSONValue.object(["count": .whole(h.count), "mb": .number(h.mb), "formats": .text(h.formats),
                                          "free": .whole(h.freeSpace), "free_mb": .number(h.freeMB), "new": .whole(h.new),
                                          // Engine 24, point 3: of which volatile (does not count in the footprint)
                                          "volatile": .whole(h.volatile), "volatile_mb": .number(h.volatileMB)]))
            })),
            "with_pools_mb": .number(sp.withPoolsMB), "rest_without_pools_mb": .number(sp.remainderWithoutPoolsMB),
            "pools_volatile": .object(["on": .bool(sp.volatilePoolsOn), "mb": .number(sp.volatilePoolsMB),
                                        "set": .whole(sp.volatileSet), "fixed": .whole(sp.volatileFixed),
                                        "by_kernel_purged": .whole(sp.volatileEmptied)]),
            "pools_purged": .whole(w.poolsCleared), "pools_purged_reason": w.poolsClearedReason.map { .text($0) } ?? .null,
            "decoder_pool_flush": w.decoderPoolDrain.map { .text($0) } ?? .null,
            "ranges": ranges])
        var k: [String: JSONValue] = ["active": .bool(w.compactActive), "images": .whole(w.compactFrames),
                                     "ms_mean": .number(w.compactMsMean), "ms_max": .number(w.compactMsMax), "error": .whole(w.compactErrors)]
        if let f = w.compactFormat { k["format"] = .text(f) }
        if let g = w.compactReason { k["reason"] = .text(g) }
        o["compact"] = .object(k)
        // Working size of the processor ("1280x720 instead of 1920x1080"), missing at source size (finding Apple TV 10, point 3)
        if let a = w.workingSize { o["working_size"] = .text(a) }
        // Source, upscaling of the intermediate frames and memory frame (Engine task 33: 4K at working size)
        if let q = w.source { o["source"] = .text(q) }
        if let h = w.upscaling { o["upscaling"] = .text(h) }
        if let m = w.msPerPairWithScaling { o["ms_per_pair_with_scaling"] = .number(m) }
        o["memory_budget"] = .object(["output_frames": .whole(w.outputLimit), "preroll_ms": .number(w.prerollMs), "frame_mb": .number(w.frameMB)])
        // A/B comparison for visual checks (Engine task 27, point 3): source frames without intermediate frames, not as idle
        o["comparison"] = .object(["off": .bool(w.comparisonOff), "images": .whole(w.comparisonFrames),
                                  "switches": .whole(w.comparisonSwitches)])
        // Compact input (finding 405b2b6): decoder 420v, RGhA only before the processor
        var e: [String: JSONValue] = ["active": .bool(w.isInputActive), "decoder_format": .text(w.decoderFormat),
                                     "images": .whole(w.inputFrames), "reused": .whole(w.inputReused),
                                     "ms_mean": .number(w.inputMsMean), "ms_max": .number(w.inputMsMax), "error": .whole(w.inputErrors)]
        if let g = w.inputReason { e["reason"] = .text(g) }
        o["inbound"] = .object(e)
        o["history"] = .list(w.history.map { p in
            var e: [String: JSONValue] = ["t": .number(p.t), "pairs": .whole(p.pairs), "interpolated": .whole(p.interpolated),
                                         "skipped": .whole(p.skipped), "processor_ms": .number(p.processorMsMean),
                                         "processor_ms_max": .number(p.processorMsMax), "latency_ms": .number(p.latencyMsMean),
                                         "signature_us": .number(p.signatureUsMean), "waiting_pairs": .whole(p.pendingPairs),
                                         "waiting_output": .whole(p.pendingOutput), "decodes": .whole(p.decodesInProgress),
                                         "sort_buffer": .whole(p.sortBuffer), "memory_mb": .number(p.memoryMB),
                                         "rest": .whole(p.idle), "frame_buffer_mb": .number(p.framesMB),
                                         "renderer_frames": .whole(p.rendererFrames)]
            if let v = p.leadMsMin { e["lead_ms_min"] = .number(v) }
            return .object(e)
        })
        if let sn { o["safety_net"] = sn }
        return .object(o)
    }

    /// Short form for run AL and cadence-check.py: the numbers judder depends on. The HUD measures the cadence
    /// (set_diagnostics_overlay on), without HUD only display and content are there (`measurement: off`).
    func cadenceState(measuredHz: Double?, hud: [String: JSONValue]?) -> JSONValue {
        var k: [String: JSONValue] = ["measurement": .text(hud == nil ? "off" : "hud")]
        if let hz = measuredHz { k["display_hz"] = .number((hz * 100).rounded() / 100) }
        if let i = engine.videoFormat?.frameRate { k["content_frames_s"] = .number((i * 1000).rounded() / 1000) }
        if let a = HUDMeasurement.expectedRate(engine) { k["output_frames_s"] = .number((a * 1000).rounded() / 1000) }
        if let z = MatchFrameRate.shared.target { k["target_hz"] = .number((z * 1000).rounded() / 1000) }
        // Does "match frame rate" agree with the rate the engine outputs now? (Owner's finding: smoothing turned on during
        // playback, the display stayed on the mode for 23.976)
        if let expected = contentRate(engine) {
            let actual = MatchFrameRate.shared.content
            k["display_follows_output"] = .bool(actual.map { abs($0 - expected) < 0.01 } ?? false)
            if let actual { k["display_tuned_to_frames_s"] = .number((actual * 1000).rounded() / 1000) }
        }
        for (from, after) in [("renderer_discarded_frames_s", "discarded_frames_s"), ("renderer_discarded", "discarded"),
                            ("cadence_spread_ms", "spread_ms"), ("cadence_mean_ms", "mean_ms"),
                            ("cadence_pattern", "pattern"), ("cadence_episode", "episode"), ("cadence_frames_s", "shown_frames_s"),
                            ("cadence_even", "even"), ("ticks_per_frame", "ticks_per_frame"),
                            ("interlaced", "interlaced"), ("interlacing_method", "interlacing_method"),
                            ("target_spread_ms", "target_spread_ms"), ("target_pattern", "target_pattern"), ("target_offset", "target_offset"),
                            ("target_limit_min_ms", "target_limit_min_ms"), ("target_limit_mean_ms", "target_limit_mean_ms"),
                            ("target_deviating_share", "target_deviating_share"), ("target_deviating", "target_deviating"),
                            ("target_sample_matching_ms", "target_sample_matching_ms"), ("target_sample_deviating_ms", "target_sample_deviating_ms")] {
            if let v = hud?[from] { k[after] = v }
        }
        return .object(k)
    }

    /// Own audio path for Dolby Digital (comparison path spike AC-3): what the next open uses and where from
    nonisolated static func audioPCMState(settings: Bool) -> JSONValue {
        let start = ProcessInfo.processInfo.arguments.contains("-audio-pcm")
        let environment = ProcessInfo.processInfo.environment["ENGINE_AUDIO_PATH"] == "pcm"
        let saved = UserDefaults.standard.bool(forKey: "app.audio_pcm")
        let active = AC3PCM.active
        let source = !active ? "off" : saved && settings ? "setting" : start ? "launch_argument"
            : environment ? "environment" : "setting"
        return ["active": .bool(active), "source": .text(source), "setting": .bool(settings),
                "launch_argument": .bool(start), "environment": .bool(environment), "valid": .text("from the next open")]
    }

    func ownAudioPath() -> String? {
        guard AC3PCM.active else { return nil }
        return "Dolby Digital decoded by the app (own audio path, from the next open)"
    }

    // MARK: Playback

    /// How long `start_playback` with `title_id` waits for the server when it is not reachable (yet)
    static let serverWaitS = 20.0

    /// Runs `op`; if the server is not reachable (502 server not reachable, e.g. right after the app started),
    /// again every second, at most `serverWaitS` seconds. Then 503 `server_not_connected` with a hint
    /// (the control API sets `Retry-After`).
    func withServerConnection<T>(_ op: () async throws -> T) async throws -> T {
        let end = Date().addingTimeInterval(Self.serverWaitS)
        while true {
            do { return try await op() } catch let f as ControlError where f.isConnectionError {
                guard Date() < end else {
                    throw ControlError("server_not_connected",
                                       "Server not connected yet (after \(Int(Self.serverWaitS)) s: \(f.message)). Try again in a few seconds.",
                                       status: 503)
                }
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    func start(_ a: PlaybackRequest) async throws -> PlaybackState {
        var header: [String: String] = [:]
        var network: URLSession?
        let url: URL
        var playlist: String?
        var display: (width: Int, height: Int)?
        var subtitleOffer: [Offer.Subtitle]?
        var hls: URL?
        var companionAudio: [CompanionAudioTrack] = []
        var title: (String, String?)?
        var series: String?
        switch a.source {
        case .address(let s):
            url = try Self.url(s)
            session.waitQueue = []
        case .playlist(let l):
            let urls = try l.map(Self.url)
            guard let first = urls.first else { throw ControlError("invalid_request", "playlist is empty.", status: 400) }
            url = first
            session.waitQueue = Array(urls.dropFirst())
        case .title(let id, let file):
            // Right after the app starts the server is often not connected yet (finding: 502 after 12 s, 200 after 32 s)
            try await withServerConnection { try await AgeRating.checkPlayAllowed(id, server: self.server) }
            // Time rules of a child: question and goodbye are on the screen, also for a start from outside
            let start = KidsTime.Start(title: id, file: file, position: a.position)
            try await KidsTime.beforeStart(start, server: server)
            // A language asked for explicitly is for this playback only
            if a.audioLanguage == nil, a.audioTrack == nil { series = await session.seriesOf(id) }
            let remembered = session.seriesTracks.choice(series)?.audio ?? ""
            let z: ServerConnection.PlaybackTarget
            do {
                z = try await withServerConnection {
                    try await self.server.playbackAddress(title: id, file: file, device: self.device(),
                                                                languages: [remembered, a.audioLanguage ?? self.appSettings.audioLang].filter { !$0.isEmpty },
                                                                smoothing: self.engine.requestedSmoothing)
                }
            } catch let f as ControlError where f.code == "server_not_connected" {
                throw f
            } catch let f as ControlError where f.code == "transcode_required" {
                // Like a play attempt in the UI: detail page with the card, afterwards it plays by itself
                ui.jobs.playAfterTranscoding.insert(id)
                try? await openTitle(id)
                throw f
            } catch {
                await KidsTime.refused(error, start, server: server)
                // Unavailable title (available_reason): 409 title_unavailable with the reason
                throw Availability.message(error, title: id)
            }
            url = z.url
            header = z.header
            network = z.session
            playlist = z.playlist
            display = z.display
            subtitleOffer = z.subtitles
            hls = z.hls
            companionAudio = z.companionAudio
            title = (id, z.fileID ?? file)
            session.waitQueue = []
            session.versionChoice = z.choice
            print("LIBRARY \(id) \(z.choice)")
        }
        ui.settings = false
        session.openFile(url, engine: engine, autoplay: a.autoplay, header: header, network: network, position: a.position,
                        audioTrack: a.audioTrack.map { UInt64($0) }, audioLang: a.audioLanguage ?? appSettings.audioLang,
                        playlist: playlist, file: title?.1, display: display, subtitleOffer: subtitleOffer, hls: hls,
                        companionAudio: companionAudio, series: series)
        session.titleID = title?.0
        session.fileID = title?.1
        // Wait until the source is open (disc over the network up to 30 s) and start position/autoplay took effect.
        for _ in 0..<1300 where session.isStarting { try await Task.sleep(for: .milliseconds(50)) }
        if case .failed(let m) = engine.state {
            // 404 file_missing on the stream: image moved (the engine does not retry)
            if let id = title?.0, m.contains("file_missing") { throw Availability.notAvailable(title: id, reason: "disc_image_missing") }
            throw ControlError("file_unreadable", m)
        }
        return state()
    }

    static func url(_ s: String) throws -> URL {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let u = URL(string: t), let schema = u.scheme?.lowercased() {
            guard ["http", "https", "file"].contains(schema) else {
                throw ControlError("invalid_request", "Only files, http and https.", status: 400)
            }
            return u
        }
        guard t.hasPrefix("/") || t.hasPrefix("~") else {
            // Relative: in the app's Documents folder (tvOS/iOS: placed via simctl or file sharing).
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            return docs.appendingPathComponent(t)
        }
        return URL(fileURLWithPath: (t as NSString).expandingTildeInPath)
    }

    func control(_ b: ControlCommand) async throws -> PlaybackState {
        if engine.state == .idle, b.command != .stop {
            throw ControlError("nothing_playing", "Nothing is playing; first start_playback.", status: 409)
        }
        switch b.command {
        case .pause: engine.pause()
        case .next: engine.play()
        case .stop: session.closeNow(engine: engine)
        case .jump:
            guard let p = b.position else { throw ControlError("invalid_request", "jump needs position.", status: 400) }
            engine.jump(to: p)
        case .relative:
            guard let s = b.seconds else { throw ControlError("invalid_request", "relativ needs seconds.", status: 400) }
            engine.skip(by: s)
        case .chapters:
            guard let n = b.chapters, n >= 1, n <= engine.chapters.count else {
                throw ControlError("invalid_request", "Chapter \(b.chapters ?? 0) does not exist (1 to \(engine.chapters.count)).", status: 400)
            }
            engine.jump(to: engine.chapters[n - 1].start.seconds)
        case .audioTrack:
            guard let n = b.track, let t = engine.tracks.first(where: { $0.number == UInt64(n) && $0.kind == "audio" }) else {
                throw ControlError("invalid_request", "Audio track \(b.track ?? -1) does not exist; see list_tracks.", status: 400)
            }
            guard t.isPlayable else { throw ControlError("not_supported", "Audio track \(n) (\(t.codec)) cannot be played.") }
            session.selectAudio(t.number, engine: engine)
        case .subtitles:
            if let n = b.track {
                guard let t = engine.tracks.first(where: { $0.number == UInt64(n) && $0.kind == "subtitle" }) else {
                    throw ControlError("invalid_request", "Subtitle track \(n) does not exist.", status: 400)
                }
                guard t.isPlayable else { throw ControlError("not_supported", "Subtitle \(n) (\(t.codec)) cannot be shown.") }
                session.selectSubtitle(t.number, engine: engine)
            } else {
                session.selectSubtitle(nil, engine: engine)
            }
        case .volume:
            guard let w = b.value else { throw ControlError("invalid_request", "lautstaerke needs wert (0 to 1).", status: 400) }
            engine.volume = Float(w)
        default:
            throw ControlError("invalid_request", "Command \(b.command.rawValue) unknown.", status: 400)
        }
        await waitForIdle()
        return state()
    }

    // MARK: Smoothing

    func smoothing() -> SmoothingState {
        let d = SmoothingService.shared
        let e = engine.smoothingDecision
        return SmoothingState(
            mode: d.wish.rawValue, active: engine.activeSmoothing.rawValue, problem: engine.smoothingProblem,
            available: Smoothing.allCases.filter(FrameRateConverter.available).map(\.rawValue),
            selected: e?.mode.rawValue, automatic: e?.automatic, reason: e?.reason, isIdle: engine.smoothingIdle,
            isProbeRunning: d.running, probeDevice: d.probe?.device, probeSystem: d.probe?.system,
            probe: d.probe.map { p in p.items.map {
                .init(mode: $0.mode, resolutionClass: $0.resolutionClass, isRunnable: $0.isRunnable, ms: $0.msMean, msRunning: $0.msRunning,
                      msRunningFrom: $0.msRunningDate?.formatted(.iso8601), msRunningDiscarded: $0.msRunningDiscarded,
                      msBlocks: $0.msBlocks, warmupCalls: $0.warmupCalls, msScaling: $0.msScaling,
                      realTime: $0.realtime24, tenBit: $0.tenBit, reason: $0.reason)
            } },
            stream: engine.smoothingPower.map { s in
                .init(lowPowerMode: s.lowPowerMode, batteryPercent: s.battery.map { Int(($0 * 100).rounded()) }, onPower: s.onPower,
                      reason: engine.smoothingPowerReason, isIdle: engine.smoothingPowerIdle)
            },
            powerSaving: engine.smoothingPowerSaving.map { s in
                .init(display: s.display, thermal: s.thermal, reasons: s.reasons, isIdle: engine.smoothingPowerSavingIdle)
            })
    }

    func setSmoothing(_ mode: String) async throws -> SmoothingState {
        guard let w = SmoothingPreference(rawValue: mode) else {
            throw ControlError("invalid_request", "mode: \(SmoothingPreference.allCases.map { WireValues.out($0.rawValue, WireValues.smoothingMode) }.joined(separator: ", ")).", status: 400)
        }
        if let m = w.fixed, !FrameRateConverter.available(m) {
            throw ControlError("not_supported", "Smoothing \(WireValues.out(mode, WireValues.smoothingMode)) is not available on this device (\(smoothing().available.map { WireValues.out($0, WireValues.smoothingMode) }.joined(separator: ", "))).")
        }
        SmoothingService.shared.setPreference(w)
        // A switch restarts at the current position; wait briefly so `active` is right.
        await waitForIdle()
        return smoothing()
    }

    /// A/B comparison (test builds only, SmoothingComparison.swift): like key G, triple tap, holding Play/Pause 2 s
    func toggleSmoothing() async throws -> SmoothingComparisonState {
        #if DEBUG || TESTMODE
        guard session.playing else { throw ControlError("nothing_playing", "Nothing is playing.", status: 409) }
        let t = SmoothingComparisonInput.switchOver(engine, ui, touchGesture: "control")
        guard let v = engine.smoothingComparison else { throw ControlError("not_possible", t, status: 409) }
        return SmoothingComparisonState(off: v.off, mode: v.mode, workingSize: v.workingSize, processorMs: v.processorMs,
                                        processorMsMean: v.processorMsMean, outputFramesPerS: v.outputFramesPerS,
                                        sourceFramesS: v.sourceFramesS, isIdle: v.isIdle, problem: v.problem,
                                        switchCount: v.switchCount, overlay: t)
        #else
        throw ControlError("test_mode_only", "toggle_smoothing only exists in test builds (Debug, Release test).", status: 409)
        #endif
    }

    func setSpeed(_ rate: Double) async throws -> PlaybackState {
        engine.setPlaybackRate(Float(rate))
        return state()
    }

    func speed() -> Double { Double(engine.playbackRate) }

    // MARK: Speed and sleep timer

    /// Rates of the UI (menu, track list); the control API takes any from 0.75 to 2
    static let rates = [0.75, 1, 1.25, 1.5, 1.75, 2]
    static func rateText(_ r: Float) -> String { "\(Double(r).formatted(.number.precision(.fractionLength(0...2))))x" }

    func topShelf() throws -> JSONValue { try TopShelfWriter.snapshot() }

    func sleepTimer() -> SleepTimerState { session.sleepTimer.snapshot(engine: engine) }

    func pictureInPicture() -> PictureInPictureState {
        guard let b = pip else { return PictureInPictureState(supported: false, possible: false, active: false, automatic: false) }
        return PictureInPictureState(supported: PictureInPicture.supported, possible: b.possible, active: b.active,
                               automatic: Self.platform == "ios" && b.automatic, failure: b.failure)
    }

    func setPictureInPicture(on: Bool?, automatic: Bool?) async throws -> PictureInPictureState {
        guard let b = pip, PictureInPicture.supported else { throw ControlError.notAvailable("Picture in Picture") }
        if let automatic { b.setAutomatic(automatic) }
        if let on, on != b.active {
            if on { try b.start() } else { b.stop() }
            // Start and end are animated; wait up to 3 s for the new state
            for _ in 0..<60 where b.active != on && b.failure == nil { try? await Task.sleep(for: .milliseconds(50)) }
            if let f = b.failure, on { throw ControlError("not_possible", "Picture in picture does not start: \(f)", status: 409) }
        }
        return pictureInPicture()
    }

    func setSleepTimer(minutes: Int?, to: String?, off: Bool) throws -> SleepTimerState {
        let s = session.sleepTimer
        if off {
            s.off(engine: engine)
            return sleepTimer()
        }
        guard session.playing else { throw ControlError("nothing_playing", "Nothing is playing; first start_playback.", status: 409) }
        switch (minutes, to) {
        case (let m?, nil):
            guard (1...600).contains(m) else { throw ControlError("invalid_request", "minutes: 1 to 600.", status: 400) }
            s.start(minutes: m, engine: engine)
        case (nil, "chapter_end"?): try s.startUntilChapterEnd(engine: engine)
        case (nil, "title_end"?): s.startUntilTitleEnd(engine: engine)
        default: throw ControlError("invalid_request", "Exactly one: minutes, until (chapter_end, title_end) or off.", status: 400)
        }
        return sleepTimer()
    }

    // MARK: Subtitle style

    /// By wire field name (`SubtitleStyleValues.fields`)
    static let subtitleDescriptions = [
        "size": "Font size of the subtitles as a factor (0.5 to 2; 1 = 4.5 % of the picture height)",
        "color": "Font color #RRGGBB or white, yellow, green, cyan, magenta, red, blue, black",
        "background": "Background: none (shadow), half (box 50 %), full (opaque box)",
        "position": "Text subtitles bottom or top",
        "image_size": "Scale image subtitles (PGS, VobSub), 0.5 to 1.5",
    ]

    /// Setting names keep their persisted keys (app subtitle prefix plus suffix); wire field name -> suffix
    static let subtitleSettingSuffix = ["size": "size", "color": "color", "background": "background", "position": "position",
                                        "image_size": "frame_size"]

    /// Value of a subtitle field (wire name) of a layer for get_settings: number, text (wire value) or "system"
    static func subtitleSettingValue(_ w: SubtitleStyleValues, _ f: String) -> JSONValue {
        ((try? JSONValue.off(w))?[f]).flatMap { $0 == .null ? nil : $0 } ?? "system"
    }

    func subtitleAppearance() -> SubtitleAppearance {
        SubtitleAppearance(system: SystemSubtitles.shared.values, settings: appSettings.subtitleStyle, playback: session.subtitleStyle)
    }

    func setSubtitleAppearance(_ values: [String: JSONValue], persistent: Bool) throws -> SubtitleAppearance {
        var w = persistent ? appSettings.subtitleStyle : session.subtitleStyle
        for (f, x) in values.sorted(by: { $0.key < $1.key }) { try w.set(f, x) }
        if persistent { appSettings.subtitleStyle = w } else {
            guard session.playing else { throw ControlError("nothing_playing", "Nothing is playing; for the setting persistent: true.", status: 409) }
            session.subtitleStyle = w
        }
        return subtitleAppearance()
    }

    // MARK: Offset

    func offset() throws -> OffsetState {
        guard engine.state != .idle else { throw ControlError("nothing_playing", "Nothing is playing; first start_playback.", status: 409) }
        return OffsetState(audioMs: OffsetStore.ms(engine.audioOffset), subtitleMs: OffsetStore.ms(engine.subtitleOffset),
                            variant: session.variant, saved: session.offset.saved(session.variant), onServer: session.isOffsetOnServer)
    }

    func setOffset(audioMs: Int?, subtitleMs: Int?) async throws -> OffsetState {
        guard engine.state != .idle else { throw ControlError("nothing_playing", "Nothing is playing; first start_playback.", status: 409) }
        let audioChanged = audioMs.map { OffsetStore.seconds($0) != engine.audioOffset } ?? false
        session.setOffset(audioMs: audioMs, subtitleMs: subtitleMs, engine: engine)
        // A new audio offset restarts at the position; afterwards the state is right
        if audioChanged { await waitForIdle() }
        return try offset()
    }

    /// Seeking and track switches run one after another in the engine; wait briefly so the state is right.
    private func waitForIdle() async {
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(50))
            if !engine.isSeeking { return }
        }
    }

    func waitQueue() -> [String] { session.waitQueue.map(\.absoluteString) }

    // MARK: User interface

    var display: String {
        // The card of a setup notice lies above everything (also the settings)
        if ui.setup.map != nil { return "setup" }
        if ui.profile.cardOpen, !ui.settings, !session.playing { return "profile_picker" }
        if ui.restoration.map != nil, !ui.settings, !session.playing { return "restore" }
        if ui.settings {
            return ui.tasksOpen ? "jobs" : ui.unplayable.open ? "not_playable" : ui.damaged.open ? "damaged" : ui.performance.open ? "performance"
                : ui.serverPage.open ? "server_state" : ui.serverPicker.open ? "server_choice" : "settings"
        }
        if session.playing { return "playback" }
        switch ui.path.last {
        case .server?: return "server"
        case .library?: return "library"
        case .series?: return "series"
        case .title?: return "title"
        case nil: return "selection"
        }
    }

    func viewNode() -> ViewState {
        // Location of hitches (finding 12): how long the control API needs the main thread for the view
        let beginning = CACurrentMediaTime()
        defer { Fluidity.shared.event("control", "view \(String(format: "%.1f", (CACurrentMediaTime() - beginning) * 1000)) ms") }
        var e: [ViewState.Element] = []
        var visible: [String] = []
        var title: String?
        var search: String?
        var more: Bool?
        var hint: String?
        switch display {
        case "profile_picker":
            let p = ui.profile
            title = String(localized: "Who's watching?")
            for x in p.list {
                var d: [String] = []
                if let f = x.fsk { d.append("bis \(MetadataRows.fskText(f))") }
                if x.pinSet { d.append("with PIN") }
                if x.id == p.active { d.append("active") }
                e.append(.init(id: "profile:\(x.id)", kind: "button", text: x.name, details: d.isEmpty ? nil : d.joined(separator: ", ")))
            }
        case "restore":
            if let w = ui.restoration.map {
                title = w.name
                e.append(.init(id: "restore", kind: "card", text: "Resume at \(TimeFormat.text(w.position))?", active: false,
                               details: "\(w.titleID) · \(w.name)"))
                e.append(.init(id: "restore_resume", kind: "button", text: "Resume"))
                e.append(.init(id: "restore_library", kind: "button", text: "Library"))
            }
        case "setup":
            let r = ui.setup
            if let h = r.map.flatMap(SetupHint.with) {
                title = h.title
                if r.done {
                    e.append(.init(id: "hint_done", kind: "text", text: String(localized: "Completed"), active: false))
                } else {
                    e.append(.init(id: "hint:\(h.id)", kind: "text", text: h.title, active: false, details: h.rationale))
                    if let f = r.missingText(h.id) { e.append(.init(id: "hint_measured", kind: "text", text: f, active: false)) }
                    for (i, t) in h.steps.enumerated() { e.append(.init(id: "hint_step:\(i + 1)", kind: "text", text: t, active: false)) }
                    e.append(.init(id: "hint_frame", kind: "image", text: h.image.header, active: false,
                                   details: h.image.lines.map { "\($0.0) \($0.1)" }.joined(separator: ", ")))
                    e.append(.init(id: "hint_settings", kind: "button", text: String(localized: "Open Settings")))
                    e.append(.init(id: "hint_later", kind: "button", text: String(localized: "Later")))
                }
            }
        case "jobs":
            let l = ui.jobs
            title = String(localized: "Jobs")
            e.append(.init(id: "back", kind: "button", text: "Back"))
            if let m = l.message { e.append(.init(id: "jobs_message", kind: "text", text: m, active: false)) }
            let u = ui.converter
            if u.overviewState == .present, let x = u.overview {
                e.append(.init(id: "transcoder_overview", kind: "text", text: String(localized: "Queue"), active: false))
                if let h = TranscoderText.missingToolHint(x.converter) {
                    e.append(.init(id: "converter_without_tool", kind: "text", text: h, active: false))
                }
                for (i, z) in TranscoderText.overviewLines(x).enumerated() {
                    e.append(.init(id: "transcoder_overview:\(i + 1)", kind: "text", text: z, active: false))
                }
            }
            if let t = u.enqueueText { e.append(.init(id: "enqueue_result", kind: "text", text: t, active: false)) }
            if u.isPreviewOpen {
                e.append(.init(id: "enqueue_preview", kind: "text", text: String(localized: "Convert All DVDs"), active: false))
                if let f = u.enqueueError { e.append(.init(id: "enqueue_message", kind: "text", text: f, active: false)) }
                if let v = u.preview {
                    for (i, z) in TranscoderText.previewLines(v, u.overview).enumerated() {
                        e.append(.init(id: "enqueue_line:\(i + 1)", kind: "text", text: z, active: false))
                    }
                    if v.new > 0 {
                        e.append(.init(id: "enqueue_confirm", kind: "button", text: String(localized: "Convert \(v.new) DVD titles")))
                    }
                    for g in TranscoderText.skippedGroups(v) {
                        e.append(.init(id: "enqueue_skipped:\(g.code)", kind: "text", text: g.text, active: false,
                                       details: g.episodes > 0 ? "\(g.count) (\(g.episodes) episodes)" : "\(g.count)"))
                    }
                }
                e.append(.init(id: "enqueue_cancel", kind: "button", text: String(localized: "Cancel")))
            }
            if let n = l.pendingTranscodeCount, n > 0 {
                if server.canMaintain != false {
                    e.append(.init(id: "dvds_enqueue", kind: "button", text: String(localized: "Convert all DVDs for this device …")))
                }
                e.append(.init(id: "to_transcode", kind: "text", text: String(localized: "DVDs that need converting for this device (\(n))"),
                               active: false))
                for t in l.pendingTranscodes {
                    e.append(.init(id: "to_transcode:\(t.id)", kind: "entry", text: TasksView.name(t), details: t.year.map(String.init)))
                }
            }
            if u.settingsState == .present, let x = u.settings {
                e.append(.init(id: "transcoder_settings", kind: "text", text: String(localized: "Converter"), active: false,
                               details: TranscoderText.settingsSummary(x)))
                let f = TranscoderText.window(x.conversionNightWindow)
                e.append(.init(id: "transcoder_night_window", kind: "toggle", text: "Convert only at night: \(f == nil ? "off" : "on")"))
                if let f {
                    e.append(.init(id: "transcoder_window_from", kind: "selection", text: "Start \(f.from)"))
                    e.append(.init(id: "transcoder_window_until", kind: "selection", text: "End \(f.to)"))
                }
                e.append(.init(id: "transcoder_order", kind: "selection", text: "Order \(x.conversionOrder)"))
                e.append(.init(id: "transcoder_concurrent", kind: "selection", text: "Concurrent \(x.conversionConcurrent.map(String.init) ?? "no limit")"))
                e.append(.init(id: "transcoder_per_day", kind: "selection", text: "Per day \(x.conversionsPerDay.map(String.init) ?? "no limit")"))
            }
            if l.snapshot == .present, l.list.isEmpty { e.append(.init(id: "jobs_empty", kind: "text", text: "No jobs", active: false)) }
            for a in l.list {
                var d = [TaskText.kind(a.kind), TaskText.status(a.status)]
                if TaskText.snapshot(a) != TaskText.status(a.status) { d.append(TaskText.snapshot(a)) }
                if let m = TaskText.addition(a) { d.append(m) }
                if l.isOwn(a) { d.append("own") }
                e.append(.init(id: "job:\(a.id)", kind: "text", text: a.titleId.map { l.names[$0] ?? $0 } ?? TaskText.kind(a.kind), active: false,
                               details: d.joined(separator: " · ")))
                for (i, z) in TaskText.detailItems(a).enumerated() {
                    e.append(.init(id: "job_detail:\(a.id):\(i + 1)", kind: "text", text: z, active: false))
                }
                if server.canMaintain != false, TaskText.isRetryable(a) {
                    e.append(.init(id: "job_retry:\(a.id)", kind: "button", text: String(localized: "Retry")))
                }
                if l.isOwn(a), server.canMaintain != false, a.status == .waiting || a.status == .running {
                    e.append(.init(id: "job_cancel:\(a.id)", kind: "button", text: "Cancel job"))
                }
            }
        case "not_playable":
            let l = ui.unplayable
            title = String(localized: "Not playable")
            e.append(.init(id: "back", kind: "button", text: "Back"))
            if let m = l.message { e.append(.init(id: "not_playable_message", kind: "text", text: m, active: false)) }
            if l.snapshot == .present, l.items.isEmpty {
                e.append(.init(id: "not_playable_empty", kind: "text", text: "All titles are playable", active: false))
            }
            if !l.items.isEmpty {
                e.append(.init(id: "not_playable", kind: "text", text: "Not playable", active: false,
                               details: l.count.map(String.init) ?? "?"))
                for t in l.items where ui.approval.visible(t.id) {
                    e.append(.init(id: "not_playable:\(t.id)", kind: "entry", text: TasksView.name(t),
                                   details: [t.year.map(String.init), Availability.text(t.availableReason)].compactMap { $0 }.joined(separator: " · ")))
                }
                if l.next != nil { e.append(.init(id: "not_playable_more", kind: "button", text: "Load more")) }
            }
        case "damaged":
            let l = ui.damaged
            title = String(localized: "Read again")
            e.append(.init(id: "back", kind: "button", text: "Back"))
            if let m = l.message { e.append(.init(id: "damaged_message", kind: "text", text: m, active: false)) }
            if l.snapshot == .present, l.items.isEmpty {
                e.append(.init(id: "damaged_empty", kind: "text", text: l.isSupported ? "No damaged files found" : "Server does not check files", active: false))
            }
            if !l.items.isEmpty {
                e.append(.init(id: "damaged", kind: "text", text: "Read again", active: false, details: String(l.count ?? l.items.count)))
                for t in l.items where ui.approval.visible(t.id) {
                    e.append(.init(id: "damaged:\(t.id)", kind: "entry", text: TasksView.name(t), details: t.year.map(String.init)))
                }
                if l.next != nil { e.append(.init(id: "damaged_more", kind: "button", text: "Load more")) }
            }
            if let p = DamagedStore.progress(ui.converter.overview?.integrity) {
                e.append(.init(id: "damaged_progress", kind: "text", text: p, active: false))
            }
        case "performance":
            title = String(localized: "Performance")
            e.append(.init(id: "back", kind: "button", text: "Back"))
            e += ui.performance.exportOpen ? PerformanceExport.elements(ui.performance) : ui.performance.elements
        case "server_state":
            let l = ui.serverPage
            title = String(localized: "Server Status")
            e.append(.init(id: "back", kind: "button", text: "Back"))
            if let a = l.info {
                e.append(.init(id: "server_version", kind: "text", text: [a.software?.name, a.software?.version].compactMap { $0 }.joined(separator: " ").nilIfEmpty ?? "-", active: false))
                e.append(.init(id: "server_log", kind: "text", text: a.protocolVersion, active: false))
                let (trafficLight, reason) = LoadTrafficLight.assess(a.last)
                e.append(.init(id: "server_last", kind: "text", text: trafficLight.rawValue, active: false,
                               details: [ServerPageStore.loadText(a.last), reason].compactMap { $0 }.joined(separator: " — ")))
            }
            e.append(.init(id: "app_version", kind: "text", text: Product.version, active: false))
            for g in l.reasons {
                e.append(.init(id: "server_hint:\(g.rawValue)", kind: "text",
                               text: ServerNotice.text(g, converter: ui.converter.overview?.converter), active: false))
            }
            if let m = l.message { e.append(.init(id: "server_message", kind: "text", text: m, active: false)) }
            // Setup pending, self-update (ServerUpdate.swift)
            if l.info?.setup == .open {
                e.append(.init(id: "setup_open", kind: "text", text: "Server not set up yet (web setup)", active: false,
                               details: ServerPageStore.setupAddress(server)))
            }
            if let a = l.update {
                e.append(.init(id: "update_state", kind: "text", text: ServerPageStore.updateStateText(a), active: false,
                               details: [a.state.rawValue, a.step, a.percent.map { "\($0) %" }, a.reason?.rawValue].compactMap { $0 }.joined(separator: " ")))
                if server.canManage == true {
                    e.append(.init(id: "update_check", kind: "button", text: "Check now",
                                   active: !l.updateInProgress && a.state != .running && a.channel != nil))
                    if a.available != nil, a.state != .running {
                        e.append(.init(id: "update_install", kind: "button",
                                       text: "Install (only with confirmation on the screen; via the control API install_server_update)",
                                       active: !l.updateInProgress))
                        if l.updateStreamConfirmation {
                            e.append(.init(id: "update_despite_stream", kind: "button",
                                           text: "Install despite running playback (only with confirmation on the screen; via the control API install_server_update with ignore_streams)",
                                           active: !l.updateInProgress))
                        }
                    }
                }
            } else if let v = l.info?.updateAvailable {
                e.append(.init(id: "update_state", kind: "text", text: "Version \(v) available", active: false))
            }
            let u = ui.converter
            if server.canManage == false || u.settingsState == .no_access {
                e.append(.init(id: "backup_no_access", kind: "text", text: "Backup only with the manage permission", active: false))
            } else if let x = u.settings {
                e.append(.init(id: "backup_daily", kind: "toggle", text: x.backupDaily.map { "an \($0)" } ?? "off",
                               active: server.canManage == true))
                if let z = x.backupDaily { e.append(.init(id: "backup_time_of_day", kind: "selection", text: z, active: server.canManage == true)) }
                e.append(.init(id: "last_backup", kind: "text", text: ServerPageStore.lastBackup(x.lastBackup) ?? "none", active: false))
                if let n = ServerPageStore.nextBackup(x.nextBackup) {
                    e.append(.init(id: "backup_next", kind: "text", text: n, active: false, details: x.nextBackup))
                }
                if let w = x.backupRestored, let t = ServerPageStore.restoredText(w) {
                    e.append(.init(id: "backup_restored", kind: "text", text: t, active: false,
                                   details: ServerPageStore.restoredDetail(w)))
                }
                if let m = l.backupMessage { e.append(.init(id: "backup_message", kind: "text", text: m, active: false)) }
            }
            // TMDB (server session 59): only when the server names the setting. Only the screen enters the key.
            if let t = u.tmdb {
                e.append(.init(id: "tmdb_state", kind: "text", text: t.isSet ? "set" : "empty", active: false,
                               details: t.origin.map { "origin \($0)" }))
                if server.canManage == true {
                    e.append(.init(id: "tmdb_save", kind: "button", text: "Save key (on screen only)", active: false))
                    if t.isSet { e.append(.init(id: "tmdb_remove", kind: "button", text: "Remove key", active: !u.isSaving)) }
                }
                if let m = u.tmdbError { e.append(.init(id: "tmdb_message", kind: "text", text: m, active: false)) }
            }
            for q in l.sources {
                let v = l.orphaned(q.id)
                e.append(.init(id: "source:\(q.id)", kind: "text", text: q.name, active: false,
                               details: ServerPageStore.sourceText(q) + (v.map { $0.isEmpty ? "" : " · " + String(localized: "\($0.count) orphaned sidecars") } ?? "")))
                if let n = ServerPageStore.unreadable(l, q) {
                    e.append(.init(id: "unreadable:\(q.id)", kind: "text", text: ServerPageStore.unreadableText(n), active: false,
                                   details: "unreadable \(n)"))
                }
                if let a = l.cleanup[q.id] {
                    e.append(.init(id: "cleanup_text:\(q.id)", kind: "text", text: ServerPageStore.cleanupText(a), active: false))
                }
                let ls = l.links(q.id)
                if !ls.isEmpty {
                    let open = l.openLinks.contains(q.id)
                    e.append(.init(id: "links:\(q.id)", kind: "text", text: ServerPageStore.linksText(ls).text, active: false))
                    e.append(.init(id: "source_links:\(q.id)", kind: "button", text: open ? "Hide links" : "Show links"))
                    if open {
                        for (n, k) in ls.enumerated() {
                            let z = ServerPageStore.linkText(k)
                            e.append(.init(id: "link:\(q.id):\(n + 1)", kind: "text", text: z.path, active: false, details: z.text))
                        }
                    }
                }
                if let v, !v.isEmpty, server.canMaintain != false {
                    e.append(.init(id: "cleanup_preview:\(q.id)", kind: "button", text: "Clean up: preview"))
                    if let a = l.cleanup[q.id], a.probe, !a.moved.isEmpty {
                        e.append(.init(id: "cleanup:\(q.id)", kind: "button", text: "Clean up (only with confirmation on screen)"))
                    }
                }
                if server.canMaintain != false {
                    let a = l.scan[q.id]
                    e.append(.init(id: "source_checksums:\(q.id)", kind: "toggle", text: "With checksums",
                                   active: !(a.map(ServerPageStore.isScanPending) ?? false), details: l.withChecksums[q.id] == true ? "on" : "off"))
                    e.append(.init(id: "source_scan:\(q.id)", kind: "button", text: "Scan now (only on the screen; via the control API a preview)",
                                   active: !(a.map(ServerPageStore.isScanPending) ?? false) && q.reachable))
                    if let a {
                        e.append(.init(id: "scan_state:\(q.id)", kind: "text", text: ServerPageStore.scanText(a), active: false,
                                       details: "\(a.id) \(a.status.rawValue)" + (a.progress.map { String(format: " %.0f %%", $0 * 100) } ?? "")))
                        if ServerPageStore.isScanPending(a) {
                            e.append(.init(id: "source_scan_cancel:\(q.id)", kind: "button", text: "Cancel scan", active: l.cancel[q.id] != true))
                        }
                    }
                    if let m = l.scanMessages[q.id] { e.append(.init(id: "scan_message:\(q.id)", kind: "text", text: m, active: false)) }
                }
                if server.canManage != false {
                    let i = l.content[q.id]
                    e.append(.init(id: "source_content:\(q.id)", kind: "button", text: i == nil ? "Show files" : "Hide files"))
                    if let i {
                        e.append(.init(id: "source_filter:\(q.id)", kind: "selection", text: i.filter.text, active: !i.loading, details: i.filter.rawValue))
                        if let m = i.message { e.append(.init(id: "content_message:\(q.id)", kind: "text", text: m, active: false)) }
                        if i.loaded, i.items.isEmpty { e.append(.init(id: "content_empty:\(q.id)", kind: "text", text: "No files", active: false)) }
                        for (n, x) in i.items.enumerated() {
                            e.append(.init(id: "file:\(q.id):\(n + 1)", kind: "text", text: x.path, active: false, details: ServerPageStore.contentText(x).text))
                        }
                        if i.next != nil { e.append(.init(id: "source_more:\(q.id)", kind: "button", text: "More", active: !i.loading)) }
                    }
                    // Findings (read only): like the view, only when the server supports them (capabilities)
                    let b = l.findings[q.id]
                    if l.capabilities.supports(.findings) {
                        e.append(.init(id: "source_findings:\(q.id)", kind: "button", text: b == nil ? "Show findings" : "Hide findings",
                                       active: b?.loading != true))
                    }
                    if let b {
                        if let m = b.message { e.append(.init(id: "findings_message:\(q.id)", kind: "text", text: m, active: false)) }
                        if let d = b.data {
                            e.append(.init(id: "findings_counter:\(q.id)", kind: "text", text: ServerPageStore.findingsText(d), active: false,
                                           details: ServerPageStore.suggestionsText(d)))
                            for (n, x) in d.findings.enumerated() {
                                e.append(.init(id: "finding:\(q.id):\(n + 1)", kind: "text", text: x.path, active: false,
                                               details: ServerPageStore.findingText(x) + " · " + ServerPageStore.suggestionText(x)))
                            }
                        }
                    }
                }
            }
            if l.sourcesState == .present, server.canManage != false, l.capabilities.supports(.sourcesRuntime) {
                e.append(.init(id: "source_new_folder", kind: "text_field", text: l.newFolder, active: false,
                               details: "Folder on the server; on screen only"))
                e.append(.init(id: "source_create", kind: "button", text: "Add as source (on screen only)",
                               active: !l.isCreating && !l.newFolder.isEmpty))
                if let m = l.createNotice { e.append(.init(id: "source_create_message", kind: "text", text: m, active: false)) }
            }
        case "server_choice":
            let l = ui.serverPicker
            title = String(localized: "Server")
            e.append(.init(id: "back", kind: "button", text: "Back"))
            for g in server.pairedEntries {
                let active = g.key == server.key
                let a = l.trafficLight(g, server: server, watchdog: ui.connection)
                e.append(.init(id: "server_choice:" + g.key, kind: "text", text: g.name, active: false,
                               details: ([g.address, a.rawValue, ServerPickerStore.text(a)] + (active ? ["active"] : [])).joined(separator: " · ")))
                if !active {
                    e.append(.init(id: "server_toggle:" + g.key, kind: "button", text: String(localized: "Switch to \(g.name)")))
                }
                e.append(.init(id: "server_remove:" + g.key, kind: "button",
                               text: "Remove \(g.name) (only with confirmation on the screen; preview: preview_server_removal)"))
            }
            e.append(.init(id: "server_add", kind: "button", text: String(localized: "Pair Another Server …")))
            if let m = l.message { e.append(.init(id: "server_choice_message", kind: "text", text: m, active: false)) }
            if let k = l.removalPrompt {
                e.append(.init(id: "server_remove_confirm", kind: "button", text: "Remove (dialog on screen)", active: false,
                               details: k))
            }
        case "settings":
            e.append(.init(id: "close", kind: "button", text: "Done"))
            if server.paired {
                e.append(.init(id: "server_state_open", kind: "button", text: String(localized: "Server Status …")))
                e.append(.init(id: "jobs", kind: "button", text: String(localized: "Jobs …")))
                let n = ui.unplayable.count
                e.append(.init(id: "not_playable_open", kind: "button", text: String(localized: "Not playable …"), details: n.map(String.init)))
                e.append(.init(id: "damaged_open", kind: "button", text: String(localized: "Read again …"), details: ui.damaged.count.map(String.init)))
                e.append(.init(id: "performance_open", kind: "button", text: String(localized: "Check Performance …")))
            }
            e.append(.init(id: "over_app_version", kind: "text", text: "\(Product.name) \(Product.version)", active: false))
            if let s = server.entered {
                e.append(.init(id: "over_server_version", kind: "text", text: s.name, active: false,
                               details: ServerPageStore.aboutText(ui.serverPage.info)))
            }
            if server.isDemo {
                e.append(.init(id: "demo_quit", kind: "button", text: String(localized: "End Demo")))
            }
            if server.entered != nil {
                e.append(.init(id: "server_choice_open", kind: "button", text: String(localized: "Choose Server …"),
                               details: "\(server.pairedEntries.count) paired"))
            }
            if ui.profile.hasSeveral, let a = ui.profile.activeProfile {
                e.append(.init(id: "profile_active", kind: "text", text: a.name, active: false,
                               details: a.fsk.map { "Profile age rating: up to \(MetadataRows.fskText($0))" }))
                e.append(.init(id: "profile_switch", kind: "button", text: String(localized: "Switch Profile…")))
            }
            for h in SetupHint.all {
                let z = ui.setup.state(h.id)
                guard z == .open || (z == .done && h.id == "content_adjust") else { continue }
                e.append(.init(id: "setup:\(h.id)", kind: "text", text: h.short, active: false,
                               details: z == .open ? h.shortOpen : h.shortDone))
                if z == .open {
                    e.append(.init(id: "setup_show:\(h.id)", kind: "button", text: String(localized: "Show instructions")))
                    e.append(.init(id: "setup_off:\(h.id)", kind: "toggle",
                                   text: "Don't ask again: \(ui.setup.off.contains(h.id) ? "on" : "off")"))
                }
            }
            e.append(.init(id: "app.autoplay", kind: "toggle", text: "Autoplay: \(appSettings.autoplay ? "on" : "off")"))
            e.append(.init(id: "app.next_episode", kind: "toggle", text: "Next episode automatically: \(appSettings.nextEpisode ? "on" : "off")"))
            e.append(.init(id: "app.age_rating", kind: "text", text: "Highest age rating", active: false, details: ui.approval.display))
            e.append(.init(id: "age_rating_change", kind: "button", text: "Change age rating (PIN; via the control API set_age_rating)", active: false))
        case "playback":
            // Header of the control bar: title from the server (episode title), otherwise of the file
            title = session.header?.title ?? engine.title
            if let u = session.header?.subLine { e.append(.init(id: "header_subtitle_line", kind: "text", text: u, active: false)) }
            // Confirmation of a deep link to another server (lies above playback)
            if let r = ui.linkConfirmation {
                e.append(.init(id: "link_confirmation", kind: "card", text: "Switch to \(r.server)? Playback ends.", active: false,
                               details: "\(r.serverID) · \(r.link)"))
                e.append(.init(id: "link_switch", kind: "button", text: "Switch"))
                e.append(.init(id: "link_cancel", kind: "button", text: "Cancel"))
            }
            if ui.isBarVisible(engine, session) { visible.append("controls") }
            if ui.areTracksVisible { visible.append("tracks") }
            if ui.chaptersVisible { visible.append("chapters") }
            if ui.scenesVisible { visible.append("scenes") }
            if ui.soundVisible { visible.append("sound") }
            // Control bar: visible yes/no; details, when it hides without input (or why it stays)
            let bar = ui.isBarVisible(engine, session)
            let rest = ui.controlsHideAt.map { max(0, $0.timeIntervalSinceNow) }
            e.append(.init(id: "control_bar_visible", kind: "text", text: bar ? "yes" : "no", active: false,
                           details: !bar ? "input (remote, tap, show: controls) shows it"
                                : rest.map { String(format: "blendet aus in %.1f s", $0) }
                                ?? (engine.state != .playing ? "remains: not playing" : "remains: list open")))
            e += [.init(id: "back", kind: "button", text: "Back"), .init(id: "tracks", kind: "button", text: "Tracks"),
                  .init(id: "seek-60", kind: "button", text: "-60 s"), .init(id: "seek-\(appSettings.skipStep)", kind: "button", text: "-\(appSettings.skipStep) s"),
                  .init(id: "play_pause", kind: "button", text: engine.state == .playing ? "Pause" : "Play"),
                  .init(id: "seek+\(appSettings.skipStep)", kind: "button", text: "+\(appSettings.skipStep) s"),
                  .init(id: "seek+60", kind: "button", text: "+60 s")]
            for s in [300, 1800] {
                e.append(.init(id: "seek-\(s)", kind: "button", text: "-\(s / 60) min"))
                e.append(.init(id: "seek+\(s)", kind: "button", text: "+\(s / 60) min"))
            }
            if !engine.chapters.isEmpty { e.append(.init(id: "chapter_menu", kind: "button", text: "Chapters")) }
            e.append(.init(id: "scenes", kind: "button", text: "Scenes"))
            e.append(.init(id: "sound", kind: "button", text: engine.isAudioLimited ? "Repair Sound" : "Sound",
                           details: "\(ui.soundRepair.phase(session.fileID))"))
            if let p = engine.returnPoint { e.append(.init(id: "jump_back", kind: "button", text: "Back to \(TimeFormat.text(p))")) }
            if let j = engine.pendingJump, j.waits {
                e.append(.init(id: "jump_card", kind: "text", text: "\(FilmMap.jumpText(j.target - j.origin)) → \(TimeFormat.text(j.target))", active: false,
                               details: "waits for OK"))
            }
            if let n = ui.jumpNote, n.isShown(barVisible: bar) {
                e.append(.init(id: "jump_indicator", kind: "text", text: "\(n.text) → \(TimeFormat.text(n.target))", active: false,
                               details: engine.isJumping ? "jumping" : "playing"))
            }
            if ui.isPanelOpen { e.append(.init(id: "panel_close", kind: "button", text: "Close")) }
            if ui.scenesVisible {
                for (i, t) in FilmMap.sceneStarts(zoom: ui.sceneZoom, duration: engine.duration).enumerated() {
                    e.append(.init(id: "scene:\(i + 1)", kind: "entry", text: TimeFormat.text(t)))
                }
            }
            if ui.soundVisible, engine.isAudioLimited, session.fileID != nil, server.canMaintain != false, !ui.soundRepair.isOpen(session.fileID) {
                e.append(.init(id: "sound_create", kind: "button", text: "Create Dolby Audio Now"))
            }
            // Server gone: the engine reconnects (up to 60 s), then an error with "Try again"
            let network = NetworkReconnect.shared.current
            // File in motion: the engine waits for the server's time (hint "file is being moved")
            let fileMotion = ui.fileMotion
            if fileMotion.waiting(file: session.fileID) {
                e.append(.init(id: "file_moving", kind: "text", text: FileMotionDisplay.text(rest: fileMotion.rest()), active: false,
                               details: "\(fileMotion.snapshot.file ?? "-"), responses \(fileMotion.snapshot.responses)"))
            } else if engine.isBuffering {
                e.append(.init(id: "buffering", kind: "text", text: network.isConnecting ? "connecting new" : "buffering", active: false,
                               details: network.isConnecting ? "Versuch \(network.attempts), \(network.lastError ?? "-")" : nil))
            }
            if case .failed(let m) = engine.state {
                e.append(.init(id: "error", kind: "text", text: m, active: false, details: PlaybackRetry.text(m)))
                if session.titleID != nil, Availability.playbackError(m) == nil {
                    e.append(.init(id: "retry", kind: "button", text: "Try again"))
                }
            }
            #if os(tvOS)
            if ui.setup.state("content_adjust") == .open {
                e.append(.init(id: "display_adjustment", kind: "text", text: "Frame rate and HDR: Apple TV does not match", active: false))
                e.append(.init(id: "why_60hz", kind: "button", text: "Why 60 Hz?"))
            }
            #endif
            #if os(tvOS)
            if engine.state == .ended, let t = session.titleID {
                e.append(.init(id: "background", kind: "image", text: "Backdrop at the end", active: false, details: ui.backdrop.statusText(t)))
            }
            #endif
            let ts = TouchSeeking.shared
            if let d = ts.doubleTap {
                e.append(.init(id: "double_tap", kind: "text", text: "\(d.direction > 0 ? "+" : "-")\(d.seconds) s", active: false,
                               details: "Sprung per \(d.touchGesture)"))
            }
            #if os(tvOS)
            if let v = ts.preview {
                e.append(.init(id: "seek_preview", kind: "text", text: TimeFormat.text(v), active: false,
                               details: "\(ts.direction > 0 ? "before" : "back"), \(Int(ts.tempo)) s je s"))
            }
            e.append(.init(id: "touch_surface", kind: "text", text: ts.active ? "seeking" : "off", active: false,
                           details: ts.last.map { "recent \($0)" }))
            #else
            // iOS: double tap and swipe, macOS/iPad: arrow keys (last gesture)
            if let v = ts.preview {
                e.append(.init(id: "seek_preview", kind: "text", text: TimeFormat.text(v), active: false, details: ts.direction > 0 ? "before" : "back"))
            }
            e.append(.init(id: "touch_surface", kind: "text", text: "gestures", active: false, details: ts.last.map { "recent \($0)" }))
            #endif
            if let k = ui.nextEpisode.map {
                e.append(.init(id: "next_episode", kind: "card", text: NextEpisode.name(k), active: false,
                               details: "startet in \(ui.nextEpisode.rest() ?? 0) s"))
                e.append(.init(id: "next_episode_now", kind: "button", text: "Play now"))
                e.append(.init(id: "next_episode_cancel", kind: "button", text: "Cancel"))
            }
            if ui.watchlist.available, let t = session.titleID {
                let on = ui.watchlist.contains(t)
                e.append(.init(id: "remember", kind: "toggle", text: on ? "On Watchlist" : "Add to Watchlist", details: on ? "watchlisted" : "not watchlisted"))
            }
            e.append(.init(id: "speed", kind: "button", text: "Speed \(Self.rateText(engine.playbackRate))"))
            e.append(.init(id: "sleep_timer", kind: "button", text: session.sleepTimer.rest(engine: engine).map { "Sleep timer \(TimeFormat.text($0)) left" } ?? "Sleep timer off",
                           details: session.sleepTimer.kind?.rawValue))
            if let b = pip, PictureInPicture.supported {
                e.append(.init(id: "frame_in_frame", kind: "button", text: b.active ? "Stop Picture in Picture" : "Picture in Picture",
                               details: b.active ? "active" : (b.possible ? "possible" : "not possible")))
            }
            if ui.chaptersVisible && !ui.areTracksVisible {
                for (i, c) in engine.chapters.enumerated() {
                    e.append(.init(id: "chapter:\(i + 1)", kind: "entry", text: "\(c.title ?? "Chapter") · \(Int(c.start.seconds))s"))
                }
            }
            // Offset display in the controls (only when one is set), as in the UI
            let audio = OffsetStore.ms(engine.audioOffset), ut = OffsetStore.ms(engine.subtitleOffset)
            if audio != 0 || ut != 0 {
                e.append(.init(id: "offset", kind: "text", text: OffsetState.display(audio: audio, subtitles: ut), active: false))
            }
            if ui.areTracksVisible {
                for t in engine.tracks {
                    let isSelectable = ["audio", "subtitle"].contains(t.kind) && t.isPlayable
                    let selected = t.number == engine.selectedAudioTrack || t.number == engine.selectedSubtitleTrack
                    e.append(.init(id: "track:\(t.number)", kind: "entry", text: "\(t.codec) · \(t.language)\(selected ? " ✓" : "")", active: isSelectable))
                }
                for (i, c) in engine.chapters.enumerated() {
                    e.append(.init(id: "chapter:\(i + 1)", kind: "entry", text: "\(c.title ?? "Chapter") · \(Int(c.start.seconds))s"))
                }
                for (kind, value) in [("audio", audio), ("subtitles", ut)] {
                    e.append(.init(id: "offset:\(kind)", kind: "text", text: "\(kind == "audio" ? "Audio" : "Subtitles") \(OffsetState.ms(value))", active: false))
                    for step in OffsetSlider.steps {
                        e.append(.init(id: "offset:\(kind)\(step > 0 ? "+" : "")\(step)", kind: "button", text: "\(step > 0 ? "+" : "")\(step) ms",
                                       active: abs(value + step) <= 5000))
                    }
                }
                e.append(.init(id: "offset:zero", kind: "button", text: "Reset offset", active: audio != 0 || ut != 0))
                for r in Self.rates {
                    e.append(.init(id: "speed:\(r)", kind: "entry", text: Self.rateText(Float(r)) + (Float(r) == engine.playbackRate ? " ✓" : "")))
                }
                for m in SleepTimer.minuteChoices { e.append(.init(id: "sleep_timer:\(m)", kind: "entry", text: "Sleep timer \(m) min")) }
                e += [.init(id: "sleep_timer:chapter_end", kind: "entry", text: "Sleep timer to end of chapter", active: !engine.chapters.isEmpty),
                      .init(id: "sleep_timer:title_end", kind: "entry", text: "Sleep timer to end of title"),
                      .init(id: "sleep_timer:off", kind: "entry", text: "Sleep timer off", active: session.sleepTimer.active)]
                let st = subtitleAppearance().effective
                e += [.init(id: "subtitle:size-", kind: "button", text: "Subtitles smaller", active: (st.size ?? 1) > 0.5,
                            details: "\(Int(((st.size ?? 1) * 100).rounded())) %"),
                      .init(id: "subtitle:size+", kind: "button", text: "Subtitles larger", active: (st.size ?? 1) < 2),
                      .init(id: "subtitle:position", kind: "button", text: "Position: \(st.position ?? "bottom")"),
                      .init(id: "subtitle:background", kind: "button", text: "Background: \(st.backdrop ?? "none")")]
                if session.subtitleStyle != SubtitleStyleValues() {
                    e.append(.init(id: "subtitle:standard", kind: "button", text: "As in Settings"))
                }
            }
        case "server":
            title = "Server"
            e.append(.init(id: "back", kind: "button", text: "Back"))
            if let s = server.entered, !server.paired {
                e.append(.init(id: "registered", kind: "text", text: s.name, active: false, details: s.address))
                if server.pendingPairing == nil {
                    e.append(.init(id: "pairing_requests", kind: "button", text: "Pairing requests"))
                } else {
                    e.append(.init(id: "code", kind: "text_field", text: "", active: false, details: "Send the code with pair_server"))
                    e.append(.init(id: "new_code", kind: "button", text: String(localized: "Request New Code")))
                    if let url = PairingHelp.serverPage(s.address) {
                        e.append(.init(id: "server_page_open", kind: "link", text: String(localized: "Open Server Page"), active: false,
                                       details: url.absoluteString))
                    }
                    e.append(.init(id: "command_pairing", kind: "text", text: PairingHelp.command, active: false))
                    hint = "Send the code with pair_server. The server shows it for the device \"\(ServerDiscoveryView.device.name)\" "
                        + "(Web #/pairing, \(PairingHelp.command), server MCP pending_pairings)."
                }
            }
            for (i, g) in server.found.enumerated() {
                e.append(.init(id: "found:\(i)", kind: "entry", text: g.name,
                               details: [g.address, ServerDiscoveryView.known(g, server)].compactMap { $0 }.joined(separator: " · ")))
            }
            if !server.pairedEntries.isEmpty {
                e.append(.init(id: "server_choice_open", kind: "button", text: String(localized: "Choose Server …"),
                               details: "\(server.pairedEntries.count) paired"))
            }
            if !server.paired {
                e.append(.init(id: "demo", kind: "button", text: String(localized: "View Demo"), details: "built-in demo catalog without a server"))
            }
            if server.found.isEmpty { hint = hint ?? "Searching the network …; enter an address with connect_server." }
        case "library":
            let l = ui.titleList
            title = server.entered?.name ?? "Library"
            search = l.search
            more = l.next != nil
            hint = l.loading ? "loading" : l.message ?? l.countText
            let p = ui.poster
            if p.fetched + p.fromDisk + p.confirmed + p.withoutImage + p.failure > 0 {
                hint = (hint.map { $0 + " · " } ?? "") + "Poster \(p.fetched) loaded, \(p.fromDisk) from disk, "
                    + "\(p.confirmed) confirmed, \(p.withoutImage) without image, \(p.failure) failed, \(p.evicted) evicted, \(p.renewedCount) renewed, "
                    + "\(p.used >> 10) KiB used, \(PosterCache.width) px"
            }
            e.append(.init(id: "back", kind: "button", text: "Back"))
            if let m = l.measurement ?? l.measurementOnDisk {
                let d = [l.measurement == nil ? nil : l.measurementOnDisk?.text, l.episodeRequests > 0 ? "Episodes loaded later: \(l.episodeRequests) requests" : nil]
                e.append(.init(id: "catalog", kind: "text", text: m.text, details: d.compactMap { $0 }.joined(separator: " · ").nilIfEmpty))
            }
            e.append(.init(id: "search", kind: "text_field", text: l.search))
            // Sections (Engine 51): tabs on tvOS, pills on the iPhone, sidebar on iPad/Mac
            let b = ui.range
            e.append(.init(id: "section", kind: "selection", text: b.rawValue,
                           details: AppUI.LibrarySection.allCases.map(\.rawValue).joined(separator: ", ")))
            for x in AppUI.LibrarySection.allCases {
                e.append(.init(id: "range:\(x.rawValue)", kind: "button", text: x.name + (x == b ? " ✓" : "")))
            }
            if b == .start && l.search.isEmpty {
                if let k = ui.startHeader, let t = ui.titleStates[k]?.title ?? nil {
                    e.append(.init(id: "header_title", kind: "text", text: TitleView.header(t).title, active: false,
                                   details: t.images?.logo != nil ? "logo" : "text"))
                    e.append(.init(id: "start_play", kind: "button", text: "Play", details: k))
                    e.append(.init(id: "start_details", kind: "button", text: "Details", details: k))
                }
                for n in ui.new.visible.prefix(40) {
                    e.append(.init(id: n.id, kind: "entry", text: n.short.title, details: n.short.year.map(String.init)))
                }
            } else {
                let formats = ui.formatChips()
                if !formats.isEmpty {
                    e.append(.init(id: "format:all", kind: "entry", text: "All" + (l.formatFilter == nil ? " ✓" : "")))
                    for f in formats {
                        e.append(.init(id: "format:\(f.identifier)", kind: "entry", text: f.name + (l.formatFilter == f ? " ✓" : "")))
                    }
                }
            }
            // Tiles whose image is not a poster and is therefore shown in full (origin kandidat, vorschaubild), with
            // the area shown; only the ones currently visible
            let fitted = ui.poster.fittings("tile")
            if !fitted.isEmpty {
                e.append(.init(id: "poster_fitted", kind: "text", text: "\(fitted.count) posters fitted", active: false,
                               details: fitted.prefix(40).joined(separator: "; ")))
            }
            if l.showsContinueWatching {
                for w in ui.continueWatching.visible {
                    e.append(.init(id: "continue_watching:\(w.titleID)", kind: "entry", text: w.name, details: w.subLine))
                }
                let m = ui.watchlist
                if m.available {
                    for id in m.visible {
                        e.append(.init(id: "watchlist:\(id)", kind: "entry", text: m.name(id), details: m.year(id).map(String.init)))
                    }
                }
            }
            e.append(.init(id: "filter", kind: "selection", text: l.filter.rawValue, details: "all, movies, series"))
            // Server filter (only with metadata on the server, GET /genres): like the filter bar
            if l.genresAvailable == true {
                let k = l.criteria
                e.append(.init(id: "sort", kind: "selection", text: k.sort ?? "name",
                               details: TitleList.Criteria.sortOrderName(k.sort) + " · " + TitleList.Criteria.sortOrders.joined(separator: ", ")))
                e.append(.init(id: "years", kind: "selection", text: [k.yearFrom, k.yearTo].map { $0.map(String.init) ?? "" }.joined(separator: "-"),
                               details: k.yearRangeName))
                e.append(.init(id: "genre:all", kind: "entry", text: "All genres\(k.genre == nil ? " ✓" : "")"))
                // Families; "sonstiges" expands its single genres (activate toggles), which then follow
                for g in l.genreButtons {
                    switch g.kind {
                    case .disclosure:
                        let open = l.genreButtons.contains { $0.kind == .under }
                        e.append(.init(id: "genre:\(g.id)", kind: "disclosure", text: g.name,
                                       details: "\(open ? "expanded" : "collapsed"), \(g.count) titles"))
                    case .genre, .under:
                        e.append(.init(id: "genre:\(g.id)", kind: "entry", text: g.name + (k.genre == g.id ? " ✓" : ""),
                                       details: "\(g.count) titles" + (g.kind == .under ? " (Other)" : "")))
                    }
                }
            }
            // With 10,000 titles the view needed 60-70 ms of main thread per query (tvOS simulator), two per step of
            // run W: the tool measured its own hitches. So remember the whole list as long as `isGrouped` and
            // filter are unchanged (without age rating; with it `visible` depends on server sets), otherwise per entry,
            // as long as it is unchanged (text and details depend only on the entry).
            let key = "\(l.groupedRevision)/\(l.filter.rawValue)/\(l.formatFilter?.identifier ?? "-")/\(l.isStartVisible)"
            let withoutApproval = l.approval?.active != true
            if withoutApproval, let m = libraryList, m.key == key {
                e.append(contentsOf: m.elements)
                break
            }
            let visibleEntries = l.visible
            var list: [ViewState.Element] = []
            list.reserveCapacity(visibleEntries.count)
            var watchlisted: [String: (LibraryEntry, ViewState.Element)] = [:]
            watchlisted.reserveCapacity(visibleEntries.count)
            for g in visibleEntries {
                let el: ViewState.Element
                if let (old, a) = libraryElements[g.id], old == g {
                    el = a
                } else {
                    switch g {
                    // Search result: what matched (as on the tile) before the details
                    case .title(let t):
                        el = .init(id: g.id, kind: "entry", text: t.title,
                                   details: [MatchHint.text(t), t.details].compactMap { $0 }.joined(separator: " · ").nilIfEmpty)
                    case .series(let r):
                        el = .init(id: g.id, kind: "entry", text: r.title,
                                   details: [MatchHint.text(r), r.subLine].compactMap { $0 }.joined(separator: " · "))
                    }
                }
                watchlisted[g.id] = (g, el)
                list.append(el)
            }
            libraryElements = watchlisted
            libraryList = withoutApproval ? (key, list) : nil
            e.append(contentsOf: list)
        case "series":
            guard case .series(let id)? = ui.path.last else { break }
            let r = ui.titleList.series(id)
            let st = ui.continueWatching.statuses
            title = r?.title ?? id
            hint = r == nil ? "Series not in the list" : r!.subLine + (r!.episodesMissing ? " · loading episodes" : "")
            e.append(.init(id: "back", kind: "button", text: "Back"))
            if let r, let n = r.next(st), ui.approval.visible(n.episode.id) {
                e.append(.init(id: "next:\(n.episode.id)", kind: "button", text: "Continue with \(Series.short(n.episode.series))",
                               details: EpisodeRow.name(n.episode)))
            }
            let texts = ui.episodeTexts.texts
            for f in (r?.episodes ?? []).filter({ ui.approval.visible($0.id) }) {
                // details: SxxEyy, status, reachability; after that the episode description once loaded
                e.append(.init(id: "episode:\(f.id)", kind: "entry", text: EpisodeRow.name(f, texts[f.id]),
                               details: [EpisodeRow.details(f, st[f.id]), texts[f.id]?.description].compactMap { $0 }.joined(separator: " · ")))
            }
            for season in r?.seasons ?? [] {
                let open = SeriesView.pendingTranscodes(season.episodes)
                if !open.isEmpty, server.canMaintain != false {
                    e.append(.init(id: "season_transcode:\(season.number)", kind: "button",
                                   text: String(localized: "Convert season for this device (\(open.count) DVDs)"),
                                   active: ui.jobs.runningBatch == nil, details: "Staffel \(season.number)"))
                }
                if let r, let t = ui.jobs.batchText["\(r.id)/\(season.number)"] {
                    e.append(.init(id: "season_transcode_state:\(season.number)", kind: "text", text: t, active: false))
                }
            }
        case "title":
            guard case .title(let id)? = ui.path.last else { break }
            let s = ui.titleState(id)
            // Like the bar: episode title as heading, "Series · S01E02" as its own element (title view header)
            let k = s.header
            #if os(tvOS)
            title = k.singleLine
            #else
            title = k.title
            #endif
            hint = s.message ?? s.noticeWhilePlaying ?? (s.title == nil ? "loading" : nil)
            e.append(.init(id: "back", kind: "button", text: "Back"))
            if let u = k.subLine { e.append(.init(id: "header_subtitle_line", kind: "text", text: u, active: false)) }
            // Age rating: locked shows only reason and unlock (like the page)
            if let t = s.title, case let u = ui.approval.verdict(t), !ui.approval.shows(u) {
                e.append(.init(id: "locked", kind: "text", text: "Locked by the Age Rating", active: false,
                               details: ui.approval.reason(u, fsk: t.metadata?.fsk)))
                e.append(.init(id: "rating_unlock", kind: "button", text: "Unlock with PIN (set_age_rating with title_id)", active: false))
                break
            }
            // Metadata as in the page header: name in text, value in details (language of the app)
            for z in s.title.map(MetadataRows.lines) ?? [] {
                e.append(.init(id: "meta:\(z.id)", kind: "text", text: z.name, active: false, details: z.value))
            }
            if s.title != nil {
                // Poster: status in the cache; if it is not a poster (origin kandidat, vorschaubild), plus the area shown
                // ("kandidat eingepasst 240×93 in 240×360 pt"), otherwise the server's origin when it names it
                let images = s.title?.images
                let posterID = images?.poster.flatMap(PosterCache.series(off:)) ?? id
                let origin = ui.poster.fittingText("detail", posterID) ?? images?.posterOrigin.map { "origin \($0)" }
                // Without poster: why the server shows none (`poster_reason`, server session 64; only for check views,
                // the screen shows the placeholder like for every title without poster)
                let reason = images?.poster == nil ? images?.posterReason.map { "reason \($0)" } : nil
                e.append(.init(id: "poster", kind: "image", text: "Poster", active: false,
                               details: ([ui.poster.statusText(posterID)] + [origin, reason].compactMap { $0 }).joined(separator: " · ")))
                if images?.poster != nil, let n = images?.posterAttribution {
                    e.append(.init(id: "image_credits", kind: "text", text: ImageCredits.text(n), active: false,
                                   details: ImageCredits.details(n, origin: images?.posterOrigin)))
                }
                e.append(.init(id: "background", kind: "image", text: "Backdrop", active: false, details: ui.backdrop.statusText(id)))
                if images?.backdrop != nil, let n = images?.backdropAttribution {
                    e.append(.init(id: "image_credits_background", kind: "text", text: ImageCredits.text(n, backdrop: true), active: false,
                                   details: ImageCredits.details(n, origin: nil)))
                }
            }
            if ui.watchlist.available, s.title != nil {
                let on = ui.watchlist.contains(id)
                e.append(.init(id: "remember", kind: "toggle", text: on ? "On Watchlist" : "Add to Watchlist", details: on ? "watchlisted" : "not watchlisted"))
            }
            if s.title != nil, !ui.continueWatching.notSupported {
                let on = s.snapshot?.watched == true
                e.append(.init(id: "watched", kind: "toggle", text: on ? "Mark as Unwatched" : "Mark as Watched", details: on ? "watched" : "not watched"))
            }
            // Not playable (available_reason) as on the screen (Availability.swift)
            if let g = s.notAvailable {
                e.append(.init(id: "not_available", kind: "text", text: Availability.text(g.isEmpty ? nil : g), active: false,
                               details: g.isEmpty ? "unknown" : g))
            }
            if let m = Damaged.text(s.selectedVersion) {
                e.append(.init(id: "file_damaged", kind: "text", text: m, active: false))
            }
            if let t = s.title, EncryptedDisc.isAlone(t.variants) {
                e.append(.init(id: "disc_encrypted", kind: "text", text: EncryptedDisc.text, active: false))
                for o in s.otherDiscs where ui.approval.visible(o.id) {
                    e.append(.init(id: "other_disc:\(o.id)", kind: "button", text: EncryptedDisc.offer(o)))
                }
            }
            // Card "convert DVD" as on the screen (Transcoding.swift)
            if let dvd = s.convert {
                let a = ui.jobs.conversion(title: id)
                let open = a.map { $0.status == .waiting || $0.status == .running } ?? false
                e.append(.init(id: "convert", kind: "card", text: String(localized: "This DVD needs to be converted once for this device"),
                               active: false, details: "\(dvd.id)" + (a.map { " · \($0.id) \($0.status.rawValue)" } ?? " · no job")))
                if let a, a.status != .canceled {
                    var d: [String] = []
                    if let p = a.space { d.append("position \(p)") }
                    if let r = a.remainingTime { d.append("restzeit \(r) s") }
                    if let f = a.progress { d.append(String(format: "progress %.3f", f)) }
                    if let c = a.messageCode { d.append(c) }
                    e.append(.init(id: "transcode_state", kind: "text", text: TaskText.snapshot(a), active: false, details: d.joined(separator: ", ")))
                    if open, ui.jobs.playAfterTranscoding.contains(id) {
                        e.append(.init(id: "transcode_playing_next", kind: "text", text: String(localized: "Plays automatically as soon as the version is ready."), active: false))
                    }
                }
                if a == nil, let old = ui.jobs.withoutResult(title: id) {
                    e.append(.init(id: "transcode_result_missing", kind: "text", text: String(localized: "Conversion \(old.id) is finished, but its version is missing on the server. Please convert again."),
                                   active: false, details: old.resultFileId.map { "result \($0) fehlt" }))
                }
                if !open, a?.status != .done {
                    switch server.canMaintain {
                    case true?: e.append(.init(id: "transcode_create", kind: "button", text: a?.status == .failure ? "Try again" : "Convert",
                                               details: "POST /jobs art convert_video file_id \(dvd.id)"))
                    case false?: e.append(.init(id: "transcode_hint", kind: "text", text: String(localized: "Converting requires the permission maintain. Ask the server administrator to start the conversion."), active: false))
                    case nil: e.append(.init(id: "transcode_rights", kind: "text", text: "Checking permissions", active: false))
                    }
                }
            }
            // Limited sound of the chosen version (SoundRepair.swift)
            if let f = s.selectedVersion, let t = CompanionAudio.limitedChoice(f.tech.audio, language: appSettings.audioTrackLanguage) {
                e.append(.init(id: "sound_limited", kind: "text", text: "Limited audio", active: false,
                               details: "\(t.language ?? "und") \(t.codec.rawValue), \(ui.soundRepair.phase(f.id))"))
                if !ui.soundRepair.isOpen(f.id), server.canMaintain != false {
                    e.append(.init(id: "sound_create", kind: "button", text: "Create Dolby Audio Now"))
                }
            }
            // Version choice and header columns (Engine 51): audio, subtitles and matching follow the chosen version
            if let g = s.selectedVersion, let t = s.title {
                for f in s.variants {
                    e.append(.init(id: "version:\(f.id)", kind: "selection", text: TechBadges.versionName(f) + (f.id == g.id ? " ✓" : ""),
                                   details: [TechBadges.variantTech(f), TechBadges.versionFile(f)].filter { !$0.isEmpty }.joined(separator: " · ")))
                }
                e.append(.init(id: "badge", kind: "text", text: TechBadges.forVersion(g).joined(separator: ", "), active: false))
                e.append(.init(id: "column:audio", kind: "text", text: "Audio", active: false, details: TechBadges.audioText(g.tech)))
                e.append(.init(id: "column:subtitle", kind: "text", text: "Subtitles", active: false, details: TechBadges.subtitleText(g.tech)))
                e.append(.init(id: "column:matching", kind: "text", text: "Matching", active: false, details: DetailHeader.matchingText(t, g)))
                if !(s.chapters[g.id] ?? []).isEmpty {
                    e.append(.init(id: "chapter_show", kind: "button", text: "Chapters", details: s.chaptersOpen ? "open" : "too"))
                }
                if DetailHeader.hasTMDB(t) { e.append(.init(id: "tmdb_hint", kind: "text", text: TMDB.hint, active: false)) }
            }
            for f in s.variants {
                let sp = Playability(f.tech)
                let reasons = sp.reasons.isEmpty ? nil : sp.reasons.joined(separator: "; ")
                // As on the screen: not playable means no "resume from", but the hint (aktiv: false)
                if let w = s.resumePosition(f.id), sp.variant {
                    e.append(.init(id: "continue:\(f.id)", kind: "button", text: "Resume from \(TimeFormat.text(w))", active: sp.variant, details: f.headerText))
                }
                e.append(.init(id: "play:\(f.id)", kind: "button", text: !sp.variant ? (sp.needsConversion && s.convert != nil ? "Convert before playing" : "Not playable on this device")
                               : s.snapshot(forValue: f.id) == nil ? "Play" : "From the beginning", active: sp.variant,
                               details: [f.headerText, reasons].compactMap { $0 }.joined(separator: " · ")))
                for k in s.chapters[f.id] ?? [] {
                    e.append(.init(id: "chapter_start:\(f.id):\(k.number)", kind: "button", text: k.title ?? "Chapter \(k.number)",
                                   active: sp.variant, details: TimeFormat.text(k.start)))
                }
                for z in TechLines.lines(f.tech) {
                    e.append(.init(id: "technical:\(f.id):\(z.id)", kind: "text", text: z.name, active: false, details: z.value))
                }
                for track in [sp.video].compactMap({ $0 }) + sp.audio + sp.subtitles {
                    e.append(.init(id: "track:\(f.id):\(track.id)", kind: "text", text: [track.language, track.text].compactMap { $0 }.joined(separator: " · "),
                                   active: false, details: (track.canPlay ? "playable" : "not playable") + (track.hint.map { ", \($0)" } ?? "")))
                }
                // Recognize subtitles per image track of a file (only with the maintain permission, as on the screen; TextRecognition.swift)
                if server.canMaintain == true {
                    let recognized = ui.recognized.recognized(f.id)
                    for b in TextRecognition.imageTracks(f) {
                        let a = TextRecognition.job(ui.jobs.list, file: f.id, track: b.track)
                        let erg = TextRecognition.result(forValue: b, in: recognized)
                        let open = a.map { $0.status == .waiting || $0.status == .running } ?? false
                        let name = TextRecognition.name(b)
                        if !open && erg == nil && a?.status != .done {
                            e.append(.init(id: "recognize:\(f.id):\(b.track)", kind: "button",
                                           text: a?.status == .failure ? String(localized: "Recognise subtitles again: \(name)") : String(localized: "Recognise subtitles: \(name)"),
                                           details: "POST /jobs art recognize_subtitles file_id \(f.id) track \(b.track) language \(b.language ?? "und")"))
                        }
                        if let t = TextRecognition.snapshot(a, result: erg) {
                            var d = ["track \(b.track)", b.format.rawValue]
                            if let a {
                                d.append("\(a.id) \(a.status.rawValue)")
                                if let p = a.space { d.append("position \(p)") }
                                if let r = a.remainingTime { d.append("restzeit \(r) s") }
                                if let fo = a.progress { d.append(String(format: "progress %.3f", fo)) }
                                if let c = a.messageCode { d.append(c) }
                            }
                            if let erg { d.append("detected \(erg.track) \(erg.file ?? "")") }
                            e.append(.init(id: "recognize_state:\(f.id):\(b.track)", kind: "text", text: t, active: false, details: d.joined(separator: ", ")))
                        }
                        if let a, a.status == .waiting, TextRecognition.isTesseractMissing(ui.converter.overview?.converter) {
                            e.append(.init(id: "recognize_hint:\(f.id):\(b.track)", kind: "text", text: TextRecognition.tesseractHint, active: false,
                                           details: "fehlt tesseract"))
                        }
                    }
                }
                for o in f.locations {
                    e.append(.init(id: "location:\(f.id):\(o.id)", kind: "text", text: StorageLocations.name(o), active: false,
                                   details: StorageLocations.state(o, file: f, session: session)))
                }
                if session.fileID == f.id, let w = session.locationChange {
                    e.append(.init(id: "location_change:\(f.id)", kind: "text", text: w, active: false))
                }
            }
            if let t = s.title {
                let ident = t.identity
                e.append(.init(id: "match", kind: "text", text: MatchingSection.status(ident), active: false,
                               details: ui.reviewList.item(t.id)?.reasonDisplay))
                if let h = ident.origin {
                    e.append(.init(id: "matching_origin", kind: "text", text: MatchingSection.origin(h), active: false, details: h.rawValue))
                }
                for (n, b) in ident.evidence.enumerated() {
                    e.append(.init(id: "evidence:\(n)", kind: "text", text: b.field.rawValue, active: false,
                                   details: (b.matches == true ? "matches" : b.matches == false ? "does not match" : "not compared")
                                       + (b.field == .runtime ? " · wert \(EvidenceRow.value(b.value, b.field))"
                                          + (b.comparisonValue.map { " gegen \(EvidenceRow.value($0, b.field))" } ?? "") : "")
                                       + (b.hintDisplay.map { " · hint \(b.hintCode ?? "-") \($0)" } ?? "")))
                }
                let may = server.canMaintain == true
                let pl = ui.reviewList
                e.append(.init(id: "permissions", kind: "text",
                               text: server.canMaintain.map { $0 ? "maintain" : "no maintain" } ?? "Checking permissions",
                               active: false,
                               details: "Source \(server.permissionsSource.rawValue) · review list \(pl.unfiltered ? "whole" : "per title"), \(pl.requests) requests"))
                let candidates = ui.reviewList.item(t.id)?.candidates ?? []
                if !candidates.isEmpty, t.images?.posterOrigin == "candidate", let n = t.images?.posterAttribution {
                    e.append(.init(id: "image_credits_matching", kind: "text", text: ImageCredits.text(n), active: false,
                                   details: ImageCredits.page(n)))
                }
                if candidates.isEmpty, pl.loaded(t.id), ident.status != .confirmed {
                    e.append(.init(id: "candidates_none", kind: "text", text: "No candidates", active: false,
                                   details: "Change: search term, year or series and episode"))
                }
                for (n, k) in candidates.enumerated() {
                    let current = MatchingSection.current(k, ident)
                    // Fields of the candidate (server session 54): year, original title, source, image (cache status), reasons
                    // as codes and in the app's language, plus the text VoiceOver reads
                    let image = k.image.map { "frame \(ui.candidateImages.statusText($0)) \($0)" } ?? "frame none"
                    let reasons = (k.reasons ?? []).map { $0.textCode ?? "-" }
                    let fields: [String?] = [
                        k.tmdbId.map { "TMDB \($0)" }, k.wikidataId.map { "Wikidata \($0)" }, k.points.map { "\(Int(($0 * 100).rounded())) %" },
                        k.year.map { "jahr \($0)" } ?? "jahr -", k.originalTitle.map { "originaltitel \($0)" },
                        "source \(k.source?.rawValue ?? "-")", image,
                        "gruende \(reasons.isEmpty ? "-" : reasons.joined(separator: ","))",
                        MatchingSection.reasons(k).isEmpty ? nil : "grund_text \(MatchingSection.reasons(k).joined(separator: " | "))",
                        "vorgelesen \(MatchingSection.candidateText(k, current: current))",
                    ]
                    e.append(.init(id: "candidate:\(n)", kind: "button", text: "\(k.title)\(k.year.map { " (\($0))" } ?? "")\(current ? " ✓" : "")",
                                   active: may && !current, details: fields.compactMap { $0 }.joined(separator: " · ")))
                }
                for g in pl.duplicates(t.id) {
                    e.append(.init(id: "same:\(g.key)", kind: "text",
                                   text: g.title.map { "\($0.title)\($0.year.map { " (\($0))" } ?? "")" }.joined(separator: " / "),
                                   active: false, details: g.reasonDisplay))
                    if may {
                        e.append(.init(id: "same_merge:\(g.key)", kind: "button", text: "Merge",
                                       active: !s.isMatchingBusy, details: "remains \(g.title[0].id)"))
                        e.append(.init(id: "same_separate:\(g.key)", kind: "button", text: "Keep separate", active: !s.isMatchingBusy))
                    }
                }
                if ident.status != .confirmed, server.canMaintain != nil {
                    e.append(.init(id: "matching_confirm", kind: "button", text: "Confirm matching", active: may && !s.isMatchingBusy))
                }
                if may {
                    e.append(.init(id: "matching_change", kind: "button", text: "Change …", active: !s.isMatchingBusy,
                                   details: "Search term, year, movie or episode (change_matching)"))
                    if let r = s.matchingUndo {
                        e.append(.init(id: "matching_undo", kind: "button", text: "Undo", active: !s.isMatchingBusy, details: r.text))
                    }
                }
                if let z = MatchingSection.doubts(ident) {
                    let best = MatchingSection.doubtCandidate(ui.reviewList.item(t.id))
                    e.append(.init(id: "matching_hint", kind: "button", text: z + (best.map { " · " + $0 } ?? ""), active: true,
                                   details: "jumps to " + TitleView.matchingHintTarget(ui, t.id, may: may)))
                }
                if s.isMatchingBusy { e.append(.init(id: "matching_working", kind: "text", text: "Sending to the server", active: false)) }
                if s.matchingAwaitsSync {
                    e.append(.init(id: "matching_reconcile", kind: "text", text: "New candidates with the next sync", active: false))
                }
                if s.isChangeMatchingOpen {
                    let z = s.matchingInput
                    e.append(.init(id: "matching_field_title", kind: "input", text: z.title, active: true, details: "Title (search term)"))
                    e.append(.init(id: "matching_field_year", kind: "input", text: z.year, active: true, details: "Year"))
                    e.append(.init(id: "matching_field_kind", kind: "selection", text: z.episode ? "episode" : "film", active: true, details: "film or episode"))
                    if z.episode {
                        e.append(.init(id: "matching_field_series", kind: "input", text: z.series, active: true, details: "Series"))
                        e.append(.init(id: "matching_field_season", kind: "input", text: z.season, active: true, details: "Season"))
                        e.append(.init(id: "matching_field_episode", kind: "input", text: z.number, active: true, details: "Episode"))
                    }
                    if let f = s.matchingInputError { e.append(.init(id: "matching_error", kind: "text", text: f, active: false)) }
                    e.append(.init(id: "matching_send", kind: "button", text: "Apply", active: !s.isMatchingBusy))
                    e.append(.init(id: "matching_cancel", kind: "button", text: "Cancel", active: true))
                }
                if let m = s.matchingNotice { hint = m }
                if let lp = t.lastCheck {
                    e.append(.init(id: "last_check", kind: "text", text: lp.result.rawValue, active: false, details: "\(lp.model), \(lp.checkedAt)"))
                }
            }
        default:
            #if os(tvOS)
            // Toolbar at the top: in front as on the screen. tvOS reports neither id nor frame there, move_focus
            // then guesses by order; at the back the button stood "below" the address (run AQ, offen.md 2a (4))
            e.append(.init(id: "settings", kind: "button", text: "Settings"))
            #endif
            e.append(.init(id: "library", kind: "entry", text: LibraryEntryPoint.text(server)))
            if !server.paired && server.entered == nil {
                e.append(.init(id: "demo", kind: "button", text: String(localized: "View Demo"), details: "built-in demo catalog without a server"))
            }
            e.append(.init(id: "address", kind: "text_field", text: ui.address))
            e.append(.init(id: "play", kind: "button", text: "Play", active: URL(string: ui.address)?.scheme != nil))
            for (i, u) in session.localFiles.enumerated() { e.append(.init(id: "file:\(i)", kind: "entry", text: u.lastPathComponent)) }
            for (i, u) in session.last.enumerated() {
                e.append(.init(id: "recent:\(i)", kind: "entry", text: u.isFileURL ? u.lastPathComponent : u.absoluteString))
            }
            #if !os(tvOS)
            e.append(.init(id: "settings", kind: "button", text: "Settings"))
            #endif
        }
        if case .failed(let m) = engine.state, display == "selection" { e.append(.init(id: "error", kind: "text", text: m, active: false)) }
        // Quiet bar "server unreachable, retrying" (Connection.swift), above the library
        if ui.connection.separated, !session.playing, server.paired, !ui.restart.active {
            let w = ui.connection
            e.insert(.init(id: "connection-bar", kind: "text", text: w.barText, active: false,
                           details: w.nextAttempt.map { String(format: "next Versuch in %.0f s", max(0, $0.timeIntervalSinceNow)) }
                               ?? "Probe running"), at: 0)
        }
        // Announced server restart: hint above playback and library (Restart.swift)
        if let t = ui.restart.text(), server.paired {
            let n = ui.restart
            e.insert(.init(id: "restart_announced", kind: "text", text: t, active: false,
                           details: [n.state.rawValue, n.version.map { "Version \($0)" }, n.reason].compactMap { $0 }.joined(separator: ", ")), at: 0)
        }
        // Short message above the library (e.g. "the file is no longer on the server")
        if let m = ui.message, !session.playing {
            e.insert(.init(id: m.identifier, kind: "text", text: m.text, active: false), at: 0)
        }
        if isPairingPending() { visible.append("pairing") }
        let path = session.playing || ui.settings ? [display] : ["selection"] + ui.path.map(\.name)
        return withFrames(ViewState(display: display, revealed: visible, focus: ui.focus, elements: e,
                                 width: ui.size.width, height: ui.size.height, title: title, path: path,
                                 selection: ui.selection, search: search, more: more, hint: hint))
    }

    func navigate(_ n: Navigation) async throws -> ViewState {
        if let b = n.display {
            switch b {
            case "selection":
                ui.settings = false
                if session.playing { session.closeNow(engine: engine) }
                ui.path = []
            case "server":
                ui.settings = false
                if session.playing { session.closeNow(engine: engine) }
                ui.path = [.server]
                server.startSearch()
            case "library":
                guard server.paired else {
                    throw ControlError("no_server", "No paired server; screen server or connect_server/pair_server.", status: 409)
                }
                ui.settings = false
                if session.playing { session.closeNow(engine: engine) }
                ui.path = [.library]
                await ui.titleList.loadIfNeeded(server)
                await ui.continueWatching.loadIfStale(server, list: ui.titleList)
            case "playback":
                guard session.playing else { throw ControlError("nothing_playing", "Nothing is playing; first start_playback.", status: 409) }
                ui.settings = false
            case "settings", "control":
                ui.settings = true
                ui.tasksOpen = false
                ui.unplayable.open = false
                ui.damaged.open = false
                ui.performance.open = false
                ui.serverPage.open = false
                ui.serverPicker.open = false
                // About shows the server version: the view loads it when it appears; wait here so get_view has it
                if server.paired, ui.serverPage.info == nil { await ui.serverPage.loadServer(server) }
            case "server_state":
                guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
                ui.settings = true
                ui.tasksOpen = false
                ui.unplayable.open = false
                ui.damaged.open = false
                ui.performance.open = false
                ui.serverPicker.open = false
                ui.serverPage.open = true
                await ui.serverPage.load(server, converter: ui.converter)
            case "server_choice":
                guard !server.pairedEntries.isEmpty else { throw ControlError("no_server", "No paired server.", status: 409) }
                ui.settings = true
                ui.tasksOpen = false
                ui.unplayable.open = false
                ui.damaged.open = false
                ui.performance.open = false
                ui.serverPage.open = false
                ui.serverPicker.open = true
                await ui.serverPicker.check(server)
            case "not_playable":
                guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
                ui.settings = true
                ui.tasksOpen = false
                ui.serverPage.open = false
                ui.serverPicker.open = false
                ui.damaged.open = false
                ui.performance.open = false
                ui.unplayable.open = true
                await ui.unplayable.load(server)
            case "damaged":
                guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
                ui.settings = true
                ui.tasksOpen = false
                ui.unplayable.open = false
                ui.serverPage.open = false
                ui.serverPicker.open = false
                ui.damaged.open = true
                await ui.damaged.load(server)
            case "performance":
                guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
                ui.settings = true
                ui.tasksOpen = false
                ui.unplayable.open = false
                ui.damaged.open = false
                ui.serverPage.open = false
                ui.serverPicker.open = false
                ui.performance.open = true
                await ui.performance.load(server)
            case "jobs":
                guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
                ui.settings = true
                ui.tasksOpen = true
                ui.unplayable.open = false
                ui.damaged.open = false
                ui.performance.open = false
                ui.serverPage.open = false
                ui.serverPicker.open = false
                await ui.jobs.load(server)
            case "back":
                back()
            default:
                throw ControlError("invalid_request", "Screen \(b) does not exist.", status: 400)
            }
            ui.selection = nil
        }
        if let id = n.titleId { try await openTitle(id) }
        if let a = n.address { ui.address = a }
        if let s = n.search {
            guard display == "library" else { throw ControlError("invalid_request", "search only exists in the library (screen library).", status: 409) }
            ui.titleList.search = s
            await ui.titleList.loadIfNeeded(server)
        }
        for t in n.reveal ?? [] { try part(t, true) }
        for t in n.hide ?? [] { try part(t, false) }
        if n.loadMore == true {
            guard display == "library" else { throw ControlError("invalid_request", "load_more only exists in the library.", status: 409) }
            await ui.titleList.load(server, new: false)
        }
        if let v = n.scroll {
            #if os(tvOS)
            throw ControlError("not_supported", "scroll does not exist on tvOS (there the focus scrolls; FluidityTests with the remote).")
            #else
            guard display == "library" else { throw ControlError("invalid_request", "scroll only exists in the library.", status: 409) }
            let nr = CatalogLoad.scrollState.nr + 1
            CatalogLoad.scrollState = .init(nr: nr, running: v != 0)
            ui.scrollJob = v == 0 ? nil : .init(pointsPerS: v, seconds: min(max(n.scrollSeconds ?? 10, 0.5), 120), nr: nr)
            #endif
        }
        if let id = n.selection {
            try checkElement(id, "selection")
            ui.selection = id
            #if os(tvOS)
            ui.focusTarget = id
            #endif
        }
        if let id = n.focus {
            try checkElement(id, "focus")
            ui.focusTarget = id
            #if !os(tvOS)
            ui.focus = id
            #endif
        }
        if let id = n.toActivate { try await activate(id) }
        // Give the UI a tick so viewNode() shows the new state (and the focus arrives).
        try? await Task.sleep(for: .milliseconds(n.focus != nil || n.selection != nil ? 900 : 150))
        #if os(tvOS)
        // If the focus did not arrive within 900 ms (the grid scrolls there first, FokusAbgleich sets it last at 830 ms), look
        // until 1.5 s instead of reporting "missed" too early (finding 12). The rhythm of run W stays 0.9 s per step.
        if let id = n.focus ?? n.selection {
            for _ in 0..<12 where ui.focus != id { try? await Task.sleep(for: .milliseconds(50)) }
        }
        #endif
        var v = viewNode()
        #if os(tvOS)
        if let id = n.focus ?? n.selection, ui.focus != id {
            v.hint = "Focus on \(id) not set (not focusable); focus is \(ui.focus ?? "-")."
        }
        #endif
        return v
    }

    private func checkElement(_ id: String, _ field: String) throws {
        guard viewNode().elements.contains(where: { $0.id == id }) else {
            throw ControlError("invalid_request", "\(field): element \(id) does not exist on \(display); see get_view.", status: 400)
        }
    }

    /// One step back, like the back button or Menu on the remote.
    private func back() {
        if ui.settings, ui.tasksOpen { ui.tasksOpen = false }
        else if ui.settings, ui.unplayable.open { ui.unplayable.open = false }
        else if ui.settings, ui.damaged.open { ui.damaged.open = false }
        else if ui.settings, ui.performance.exportOpen { ui.performance.exportOpen = false }
        else if ui.settings, ui.performance.open { ui.performance.open = false }
        else if ui.settings, ui.serverPage.open { ui.serverPage.open = false }
        else if ui.settings, ui.serverPicker.open { ui.serverPicker.open = false }
        else if ui.settings { ui.settings = false }
        else if ui.areTracksVisible { ui.areTracksVisible = false }
        else if ui.isPanelOpen { _ = ui.panelBack() }
        else if session.playing { session.closeNow(engine: engine) }
        else if !ui.path.isEmpty { ui.path.removeLast() }
        ui.selection = nil
    }

    /// Open a server title, like a click in the library; waits until the versions are loaded.
    private func openTitle(_ id: String) async throws {
        guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
        ui.settings = false
        ui.unplayable.open = false
        ui.damaged.open = false
        ui.performance.open = false
        ui.serverPage.open = false
        ui.serverPicker.open = false
        if session.playing { session.closeNow(engine: engine) }
        ui.showTitle(id)
        ui.selection = nil
        let s = ui.titleState(id)
        await s.loadIfNeeded(server)
        if let m = s.message { throw ControlError("not_found", "Title \(id): \(m)", status: 404) }
        await s.loadChapters(server)
        await ui.reviewList.loadIfNeeded(server, title: id)
        await keepPath(on: id)
    }

    /// Counts how often `keepPath` had to set the detail page again (diagnose `control.pfad_nachgesetzt`)
    private(set) var pathReapplied = 0

    /// After `openTitle` the path must stay on the title. If `title_id` comes right after a change of
    /// screen (e.g. `screen: library`), its transition in the NavigationStack is still running; at its end
    /// the stack writes back its own state, and the detail page just appended is gone again (tvOS under
    /// load, docs/offen.md 1q (7)). So watch briefly and set it again until the path holds.
    private func keepPath(on id: String) async {
        var quiet = 0
        for _ in 0..<20 where quiet < 3 {
            if ui.path.last == .title(id) {
                quiet += 1
            } else {
                quiet = 0
                pathReapplied += 1
                ui.showTitle(id)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func part(_ t: String, _ on: Bool) throws {
        switch t {
        case "controls": if on { ui.input() } else { ui.controlsVisible = false }
        case "tracks": ui.areTracksVisible = on
        case "chapters": on ? ui.openPanel(.chapters) : ui.closePanel()
        case "scenes": on ? ui.openPanel(.scenes) : ui.closePanel()
        case "sound": on ? ui.openPanel(.sound) : ui.closePanel()
        default: throw ControlError("invalid_request", "Part \(t) does not exist (controls, tracks, chapters, scenes, sound).", status: 400)
        }
    }

    /// Like a click on the element. The same calls as the buttons in the views.
    private func activate(_ id: String) async throws {
        guard let el = viewNode().elements.first(where: { $0.id == id }) else {
            throw ControlError("invalid_request", "Element \(id) does not exist on \(display); see get_view.", status: 400)
        }
        guard el.active else { throw ControlError("invalid_request", "Element \(id) is not enabled.", status: 409) }
        // tvOS: activating via the control API does not move the focus engine; `focus` stays what the FocusState reports
        // (docs/offen.md 1t (3), 1u (7): otherwise get_view named the last activated element, and a following
        // focus request on the same element reported success without the focus arriving). Mac and iOS as before.
        #if !os(tvOS)
        ui.focus = id
        #endif
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        switch (parts[0], parts.count > 1 ? parts[1] : nil) {
        case ("address", _), ("search", _): break
        case ("hint_later", _): ui.setup.laterPressed()
        case ("hint_settings", _): ui.setup.openSettings()
        case ("why_60hz", _): ui.setup.show("content_adjust")
        case ("setup_show", let h?): ui.setup.show(h)
        case ("setup_off", let h?): ui.setup.setDisabled(h, !ui.setup.off.contains(h))
        case ("section", nil):
            let all = AppUI.LibrarySection.allCases
            ui.range = all[(all.firstIndex(of: ui.range)! + 1) % all.count]
        case ("section", let b?), ("range", let b?):
            guard let x = AppUI.LibrarySection(rawValue: b) else { break }
            ui.range = x
        case ("format", let f?):
            ui.titleList.formatFilter = TechBadges.Format.allCases.first { $0.identifier == f }
        case ("start_details", nil):
            if let k = ui.startHeader { ui.path.append(.title(k)) }
        case ("start_play", nil):
            if let k = ui.startHeader { ui.startPlayback?(k) }
        case ("new", let rest?):
            if rest.hasPrefix("series:") { ui.path.append(.series(String(rest.dropFirst(7)))) }
            else { ui.path.append(.title(rest)) }
        case ("filter", _):
            let all = TitleList.Filter.allCases
            let l = ui.titleList
            l.filter = all[(all.firstIndex(of: l.filter)! + 1) % all.count]
            ui.range = .from(l.filter)
        case ("genre", TitleList.miscellaneous?) where ui.titleList.genreButtons.contains(where: { $0.kind == .disclosure }):
            let l = ui.titleList
            l.otherExpanded = !l.genreButtons.contains { $0.kind == .under }
        case ("genre", let g?):
            // Like a click on the button: selects the genre, a second click clears the selection
            let l = ui.titleList
            l.criteria.genre = g == "all" || l.criteria.genre == g ? nil : g
            await l.loadIfNeeded(server)
        case ("sort", _):
            // Steps on like filter: catalog, then the sort orders in turn
            let l = ui.titleList
            let all: [String?] = [nil] + TitleList.Criteria.sortOrders.filter { $0 != "name" }
            l.criteria.sort = all[((all.firstIndex(of: l.criteria.sort) ?? 0) + 1) % all.count]
            await l.loadIfNeeded(server)
        case ("years", _):
            // All years, then the decades of the selection
            let l = ui.titleList
            let all: [Int?] = [nil] + TitleList.Criteria.decades
            let i = all.firstIndex(of: l.criteria.yearFrom) ?? 0
            let new = all[(i + 1) % all.count]
            l.criteria.yearFrom = new
            l.criteria.yearTo = new.map { $0 + 9 }
            await l.loadIfNeeded(server)
        case ("play", nil):
            session.openFile(try Self.url(ui.address), engine: engine, autoplay: appSettings.autoplay, audioLang: appSettings.audioLang, subtitleLanguage: appSettings.subtitleLanguage)
        case ("play", let file?), ("next", let file?):
            guard case .title(let t)? = ui.path.last else { break }
            let fromPoint = parts[0] == "next" ? ui.titleState(t).resumePosition(file) : nil
            try await LibraryPlayback.startPlaying(title: t, file: file, fromPoint: fromPoint, server: server, session: session, engine: engine, settings: appSettings)
        case ("library", _):
            if server.paired {
                ui.path = [.library]
                await ui.titleList.loadIfNeeded(server)
            } else {
                ui.path = [.server]
                server.startSearch()
            }
        case ("title", let t?), ("continue_watching", let t?), ("watchlist", let t?), ("episode", let t?), ("next", let t?),
             ("to_transcode", let t?), ("not_playable", let t?), ("damaged", let t?): try await openTitle(t)
        case ("server_toggle", let a?):
            _ = try await switchServer(address: a)
        case ("server_choice_open", nil):
            ui.settings = true
            ui.serverPicker.open = true
            await ui.serverPicker.check(server)
        case ("server_add", nil):
            ui.addServer(server)
        case ("server_remove", let k?):
            // Removing only on the screen after confirmation (deletes token and cache of this server)
            let v = try await removeServerPreview(k)
            throw ControlError("confirmation_required", "Only the UI removes, after confirmation; preview: \(v["text"]?.text ?? "") (preview_server_removal).", status: 409)
        case ("server_remove_confirm", _):
            throw ControlError("confirmation_required", "Confirming only works on the screen.", status: 409)
        case ("server_state_open", nil):
            ui.serverPage.open = true
            await ui.serverPage.load(server, converter: ui.converter)
        case ("cleanup_preview", let q?):
            _ = try await ui.serverPage.preview(q, server)
        case ("source_content", let q?):
            let l = ui.serverPage
            if l.content[q] == nil { await l.loadContent(q, server) } else { l.closeContent(q) }
        case ("source_links", let q?):
            let l = ui.serverPage
            guard !l.links(q).isEmpty else { throw ControlError("not_found", "Source \(q) names no links (list_sources).", status: 404) }
            l.toggleLinks(q)
        case ("source_filter", let q?):
            let l = ui.serverPage
            await l.loadContent(q, filter: (l.content[q]?.filter ?? .all).next, server)
        case ("source_more", let q?):
            await ui.serverPage.loadContent(q, more: true, server)
        case ("source_findings", let q?):
            let l = ui.serverPage
            guard l.capabilities.supports(.findings) else { throw Self.notSupported("Findings") }
            if l.findings[q] == nil { await l.loadFindings(q, server) } else { l.closeFindings(q) }
        case ("tmdb_save", _):
            throw ControlError("confirmation_required", "Only the UI enters the TMDB key (field on the server page); a key never goes through the control API.", status: 409)
        case ("tmdb_remove", nil):
            let u = ui.converter
            guard u.tmdb?.isSet == true else { throw ControlError("not_possible", "No TMDB key entered.", status: 409) }
            if !(await u.setTMDB(nil, server: server)) {
                throw ControlError("server_error", u.tmdbError ?? "TMDB key not removed.", status: 502)
            }
        case ("source_create", _):
            // As on the server (MCP without POST /sources): the operator chooses the folder, not a language model
            throw ControlError("confirmation_required", "Only the UI adds a source (enter folder, add as source); read with get_source_findings and list_sources.", status: 409)
        case ("source_checksums", let q?):
            let l = ui.serverPage
            l.withChecksums[q] = !(l.withChecksums[q] ?? false)
        case ("source_scan_cancel", let q?):
            // Cancelling only stops server work (checksums already computed stay): also via the control API
            await ui.serverPage.cancelScan(q, server)
        case ("source_scan", let q?):
            // Scanning starts only on the screen (rereads the source, removes titles of missing files from the catalog);
            // via the control API the preview: what would be scanned and whether a scan is already running
            throw ControlError("confirmation_required", "Only the UI starts a scan (Scan now); preview: \(scanPreview(q)).", status: 409)
        case ("cleanup", _):
            // Run only on the screen with confirmation (moves sidecars on the server)
            throw ControlError("confirmation_required", "Only the UI cleans up, after confirmation; via the control API there is the preview (cleanup_preview:<source>, list_sources preview).", status: 409)
        case ("update_check", nil):
            await ui.serverPage.checkForUpdate(server)
        case ("update_despite_stream", nil):
            throw ControlError("confirmation_required", "Installing despite running playback asks on the screen; via the control API install_server_update with version and ignore_streams.", status: 409)
        case ("update_install", nil):
            // Like cleanup: the button on the screen asks; via the control API with the version as confirmation
            throw ControlError("confirmation_required", "Installing asks on the screen; via the control API install_server_update with version.", status: 409)
        case ("backup_daily", _):
            let u = ui.converter
            _ = try await ui.serverPage.setBackup(u.settings?.backupDaily == nil ? "03:30" : nil, server: server, converter: u)
        case ("not_playable_open", nil):
            ui.unplayable.open = true
            await ui.unplayable.load(server)
        case ("damaged_open", nil):
            ui.damaged.open = true
            await ui.damaged.load(server)
        case ("performance_open", nil):
            ui.performance.open = true
        case ("performance_start", nil):
            ui.performance.start(server, matchFrameRate: appSettings.matchFrameRate)
        case ("performance_cancel", nil):
            ui.performance.cancel()
        case ("performance_export", nil):
            ui.performance.open = true
            ui.performance.exportOpen = true
        case ("performance_scope", let s?):
            guard ui.performance.exportOpen, let c = PerformanceExport.Scope(rawValue: s) else { throw ControlError("not_found", "No such selection.", status: 404) }
            ui.performance.export.scope = c
        case ("performance_anonymous", nil):
            ui.performance.export.anonymous.toggle()
        case ("performance_report", let id?):
            ui.performance.selected = id
        case ("damaged_more", nil):
            await ui.damaged.load(server, new: false)
        case ("not_playable_more", nil):
            await ui.unplayable.load(server, new: false)
        case ("season_transcode", let n?):
            guard case .series(let r)? = ui.path.last, let series = ui.titleList.series(r), let nr = Int(n) else { break }
            guard try await SeriesView.convert(series, season: nr, ui: ui, server: server) != nil else {
                throw ControlError("not_found", "Season \(n) has no DVD that needs converting.", status: 404)
            }
        case ("version", let file?):
            guard case .title(let t)? = ui.path.last else { break }
            ui.titleState(t).selected = file
        case ("chapter_show", nil):
            guard case .title(let t)? = ui.path.last else { break }
            ui.titleState(t).chaptersOpen.toggle()
        case ("remember", nil):
            // Detail page or playback: add the shown title to the watchlist or remove it
            let t: String? = { if case .title(let x)? = ui.path.last, !session.playing { return x }; return session.titleID }()
            guard let t else { throw ControlError("invalid_request", "No title.", status: 409) }
            try await ui.watchlist.set(t, !ui.watchlist.contains(t), server: server, list: ui.titleList)
        case ("watched", nil):
            guard case .title(let t)? = ui.path.last else { throw ControlError("invalid_request", "No title page open.", status: 409) }
            try await ui.continueWatching.setWatched(t, ui.titleState(t).snapshot?.watched != true, ui: ui, server: server)
        case ("continue_watching_remove", let t?):
            guard let e = ui.continueWatching.visible.first(where: { $0.titleID == t }) else { throw ControlError("not_found", "Not in Continue Watching: \(t)", status: 404) }
            try await ui.continueWatching.remove(e, ui: ui, server: server)
        case ("series", let r?):
            ui.path = [.library, .series(r)]
            await ui.titleList.episodes(r, server)
            await ui.continueWatching.loadIfStale(server, list: ui.titleList)
        case ("chapter_start", let rest?):
            guard case .title(let t)? = ui.path.last else { break }
            let x = rest.split(separator: ":")
            guard x.count == 2, let n = Int(x[1]), let k = ui.titleState(t).chapters[String(x[0])]?.first(where: { $0.number == n }) else { break }
            try await LibraryPlayback.startPlaying(title: t, file: String(x[0]), fromPoint: k.start, server: server, session: session, engine: engine,
                                                settings: appSettings)
        case ("jobs", nil):
            ui.tasksOpen = true
            await ui.jobs.load(server)
            await ui.jobs.loadTranscodeCandidates(server)
        case ("dvds_enqueue", nil):
            ui.converter.isPreviewOpen = true
            try await ui.converter.loadPreview(server)
        case ("enqueue_confirm", nil):
            guard ui.converter.preview != nil else {
                throw ControlError("nothing_playing", "No preview open; first activate dvds_enqueue.", status: 409)
            }
            _ = try await enqueueDVDs(probe: false)
        case ("enqueue_cancel", nil):
            ui.converter.closePreview()
        case ("job_cancel", let a?):
            try await ui.jobs.cancel(a, server: server)
        case ("job_retry", let a?):
            try await ui.jobs.retry(a, server: server)
        case ("recognize", let k?):
            // erkennen:<file>:<track> on the detail page (TextRecognition.swift)
            let t = k.split(separator: ":")
            guard t.count == 2, let n = Int(t[1]) else { throw ControlError("invalid_request", "recognize:<file>:<track>.", status: 400) }
            let d = String(t[0])
            guard case .title(let title)? = ui.path.last,
                  let f = ui.titleState(title).variants.first(where: { $0.id == d }),
                  let b = TextRecognition.imageTracks(f).first(where: { $0.track == n }) else {
                throw ControlError("not_found", "No image track \(n) of file \(d) on this page.", status: 404)
            }
            try await ui.jobs.detect(file: d, title: title, track: n, language: b.language, server: server)
        case ("transcode_create", _):
            guard case .title(let t)? = ui.path.last, let dvd = ui.titleState(t).convert else { break }
            try await Transcoding.create(title: t, file: dvd.id, cache: ui.jobs, server: server)
        case ("matching_confirm", _):
            guard case .title(let t)? = ui.path.last else { break }
            let st = ui.titleState(t)
            if await !st.confirm(server, ui: ui) {
                throw ControlError("matching_failed", st.matchingNotice ?? "failed", status: 409)
            }
        case ("matching_undo", _):
            guard case .title(let t)? = ui.path.last else { break }
            let st = ui.titleState(t)
            guard st.matchingUndo != nil else { throw ControlError("nothing_playing", "Nothing to undo.", status: 409) }
            await st.undo(server, ui: ui)
            if st.matchingUndo != nil { throw ControlError("matching_failed", st.matchingNotice ?? "failed", status: 409) }
        case ("matching_change", _):
            guard case .title(let t)? = ui.path.last else { break }
            guard server.canMaintain == true else { throw ControlError("no_access", "The access lacks the maintain permission.", status: 403) }
            ui.titleState(t).openEditor()
        case ("matching_cancel", _):
            guard case .title(let t)? = ui.path.last else { break }
            ui.titleState(t).isChangeMatchingOpen = false
        case ("matching_send", _):
            guard case .title(let t)? = ui.path.last else { break }
            let st = ui.titleState(t)
            guard st.isChangeMatchingOpen else { throw ControlError("nothing_playing", "The change matching form is not open.", status: 409) }
            if let f = await st.applyChange(server, ui: ui) { throw ControlError("matching_failed", f, status: 400) }
        case ("other_disc", let o?):
            ui.showTitle(o)
        case ("matching_hint", _):
            guard case .title(let t)? = ui.path.last else { break }
            let target = TitleView.matchingHintTarget(ui, t, may: server.canMaintain == true)
            ui.selection = target
            ui.focusTarget = target
            // Like the button: the page scrolls to the matching (iOS, macOS; on tvOS the focus scrolls anyway)
            ui.matchingJump = .init(title: t, number: (ui.matchingJump?.number ?? 0) + 1)
        case ("same_merge", let k?), ("same_separate", let k?):
            guard case .title(let t)? = ui.path.last,
                  let g = ui.reviewList.duplicates(t).first(where: { $0.key == k }) else {
                throw ControlError("not_found", "No group \(k) on this page.", status: 404)
            }
            guard server.canMaintain == true else { throw ControlError("no_access", "The access lacks the maintain permission.", status: 403) }
            let st = ui.titleState(t)
            let choice: DuplicatesDecision.Choice = id.hasPrefix("same_merge") ? .consolidate : .separated
            if !(await ui.sameDecide(g, choice, server: server, snapshot: st)) {
                throw ControlError("same_movies", st.matchingNotice ?? "", status: 409)
            }
        case ("candidate", let n?):
            guard case .title(let t)? = ui.path.last, let i = Int(n),
                  let k = ui.reviewList.item(t)?.candidates?[safe: i] else { break }
            let st = ui.titleState(t)
            if await !st.choose(k, server, ui: ui) { throw ControlError("matching_failed", st.matchingNotice ?? "failed", status: 409) }
        case ("found", let i?):
            guard let n = Int(i), n < server.found.count else { break }
            let g = server.found[n]
            _ = try await connectServer(address: g.address, fingerprint: g.fingerprint)
        case ("pairing_requests", _): try await ServerDiscoveryView.requestPairing(server)
        case ("new_code", nil): try await ServerDiscoveryView.requestPairing(server)
        case ("demo_quit", nil):
            guard server.isDemo else { throw ControlError("invalid_request", "No demo active.", status: 409) }
            if session.playing { session.closeNow(engine: engine) }
            server.disconnect()
            ui.clearLibrary()
            ui.settings = false
            ui.path = [.server]
            server.startSearch()
        case ("demo", nil):
            guard !server.paired else { throw ControlError("invalid_request", "Already connected to a server.", status: 409) }
            try await DemoMode.start(server)
            ui.clearLibrary()
            ui.path = [.library]
            await ui.titleList.loadIfNeeded(server)
        case ("file", let i?): session.openFile(session.localFiles[Int(i)!], engine: engine, autoplay: appSettings.autoplay, audioLang: appSettings.audioLang, subtitleLanguage: appSettings.subtitleLanguage)
        case ("last", let i?): session.openFile(session.last[Int(i)!], engine: engine, autoplay: appSettings.autoplay, audioLang: appSettings.audioLang, subtitleLanguage: appSettings.subtitleLanguage)
        case ("settings", _): ui.settings = true
        case ("close", _): ui.settings = false
        case ("app.autoplay", _): appSettings.autoplay.toggle()
        case ("app.next_episode", _): appSettings.nextEpisode.toggle()
        case ("next_episode_now", _): await ui.nextEpisode.now()
        case ("next_episode_cancel", _): ui.nextEpisode.cancel()
        case ("restore_resume", _):
            await ui.restoration.resume()
            for _ in 0..<200 where session.isStarting { try await Task.sleep(for: .milliseconds(50)) }
        case ("profile_switch", _):
            ui.settings = false
            ui.profile.cardOpen = true
        case ("profile", let id?):
            // Profile with PIN: the card asks for it; via the control API use select_profile with pin
            if ui.profile.list.first(where: { $0.id == id })?.pinSet == true, id != ui.profile.active {
                throw ControlError("pin_required", "Profile with PIN: select_profile with pin.", status: 409)
            }
            try await ui.profile.choose(id, pin: nil, server: server)
        case ("restore_library", _): ui.restoration.goToLibrary(ui)
        case ("link_switch", _):
            try await answerLinkConfirmation(shouldSwitch: true)
            for _ in 0..<200 where session.isStarting { try await Task.sleep(for: .milliseconds(50)) }
        case ("link_cancel", _): try await answerLinkConfirmation(shouldSwitch: false)
        case ("back", _): back()
        case ("tracks", _): ui.areTracksVisible.toggle()
        case ("play_pause", _): engine.togglePlayPause()
        case ("retry", _):
            PlaybackRetry.retry(server: server, session: session, engine: engine, settings: appSettings,
                                       connection: ui.connection)
        case ("subtitle", let was?): SubtitleControls.change(session, appSettings, was)
        case ("chapter_menu", _): ui.chaptersVisible ? ui.closePanel() : ui.openPanel(.chapters, from: "chapter_menu")
        case ("scenes", _): ui.scenesVisible ? ui.closePanel() : ui.openPanel(.scenes, from: "scenes")
        case ("sound", _): ui.soundVisible ? ui.closePanel() : ui.openPanel(.sound, from: "sound")
        case ("panel_close", _): ui.closePanel()
        case ("jump_back", _): engine.jumpBack()
        case ("sound_create", _):
            // In the player the running version, on the detail page the chosen one
            var file = session.fileID
            if file == nil, case .title(let t)? = ui.path.last { file = ui.titleState(t).selectedVersion?.id }
            if let f = file { await ui.soundRepair.start(file: f, server: server, cache: ui.jobs) }
        case ("scene", let n?):
            guard let i = Int(n), (1...FilmMap.scenes).contains(i) else { break }
            if ui.sceneZoom == nil { ui.sceneZoom = i - 1 } else {
                engine.jump(to: FilmMap.sceneStarts(zoom: ui.sceneZoom, duration: engine.duration)[i - 1])
                ui.closePanel()
                engine.play()
            }
        case ("frame_in_frame", _): _ = try await setPictureInPicture(on: !(pip?.active ?? false), automatic: nil)
        case ("speed", let r?): if let x = Float(r) { engine.setPlaybackRate(x) }
        case ("sleep_timer", let w?): _ = try setSleepTimer(minutes: Int(w), to: Int(w) == nil && w != "off" ? w : nil, off: w == "off")
        case ("offset", "zero"?): session.setOffset(audioMs: 0, subtitleMs: 0, engine: engine)
        case ("offset", let r?):
            // offset:audio+10, offset:subtitle-100
            guard let i = r.firstIndex(where: { $0 == "+" || $0 == "-" }), let d = Int(r[i...]) else { break }
            if r.hasPrefix("audio") { session.setOffset(audioMs: OffsetStore.ms(engine.audioOffset) + d, engine: engine) }
            else { session.setOffset(subtitleMs: OffsetStore.ms(engine.subtitleOffset) + d, engine: engine) }
        case ("track", let n?):
            guard let t = engine.tracks.first(where: { $0.number == UInt64(n) }) else { break }
            if t.kind == "audio" { session.selectAudio(t.number, engine: engine) }
            if t.kind == "subtitle" { session.selectSubtitle(engine.selectedSubtitleTrack == t.number ? nil : t.number, engine: engine) }
        case ("chapter", let n?):
            if let k = Int(n), k >= 1, k <= engine.chapters.count { engine.jump(to: engine.chapters[k - 1].start.seconds); ui.closePanel() }
        default:
            if id.hasPrefix("seek"), let s = Double(id.dropFirst("seek".count)) { engine.skip(by: s) }
        }
    }

    // MARK: Screenshot

    func screenCapture(maxWidth: Int?) async throws -> Screenshot {
        try await viewImage(ImageChoice(maxWidth: maxWidth))
    }

    /// Image of the window: in points (default) or pixels, then reduced to `choice`; plus the deep link of the view.
    /// Only drawing the UI and grabbing the video buffer run on the main thread; a detached task does the converting,
    /// blending, downscaling and encoding (PNG or JPEG) (Engine task 47, build 12).
    func viewImage(_ choice: ImageChoice) async throws -> Screenshot {
        let beginning = ContinuousClock.now
        #if DEBUG || TESTMODE
        RemoteControlDisplay.shared.imageFetched()
        #endif
        // The PIN is on the screen; an image of it would give it to anyone with read access.
        if isPairingPending() {
            throw ControlError("pairing_pending", "No screenshot while a pairing is pending (the PIN would be visible).", status: 409)
        }
        if ui.isSecretShown {
            throw ControlError("invitation_shown", "No screenshot while an invitation is on the screen.", status: 409)
        }
        let cg: CGImage
        let points: CGSize
        let target: (Int, Int)
        #if os(macOS)
        // An open sheet (settings) is what the user sees, as on iOS
        let main = NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.sheetParent == nil } ?? NSApp.windows.first { $0.isVisible && $0.contentView != nil }
        guard let window = main?.attachedSheet ?? main, let v = window.contentView else {
            throw ControlError("no_window", "No visible window.", status: 409)
        }
        points = v.bounds.size
        // First to points (without pixel), then to the requested maximum size
        let full = choice.pixel ? max(1, window.backingScaleFactor) : 1
        target = choice.targetSize(width: Int((points.width * full).rounded()), height: Int((points.height * full).rounded()))
        // Draw right at the target size (fewer pixels on the main thread than the Retina image of
        // bitmapImageRepForCachingDisplay); the size in points tells AppKit how to scale
        guard target.0 > 0, target.1 > 0,
              let raw = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: target.0, pixelsHigh: target.1, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw ControlError("internal", "Image could not be created.", status: 500) }
        let rep = raw.retagging(with: window.colorSpace ?? .sRGB) ?? raw
        rep.size = points
        v.cacheDisplay(in: v.bounds, to: rep)
        guard let b = rep.cgImage else { throw ControlError("internal", "Image could not be created.", status: 500) }
        cg = b
        #else
        guard let scenePhaseChanged = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scenePhaseChanged.windows.first(where: \.isKeyWindow) ?? scenePhaseChanged.windows.first else {
            throw ControlError("no_window", "No window (app in the background?).", status: 409)
        }
        points = window.bounds.size
        let full = choice.pixel ? scenePhaseChanged.screen.scale : 1
        target = choice.targetSize(width: Int((points.width * full).rounded()), height: Int((points.height * full).rounded()))
        let format = UIGraphicsImageRendererFormat()
        // Always draw at the screen's resolution: then drawHierarchy need not scale on the main thread
        // (in the tvOS simulator 70 instead of 85 to 95 ms); the computation next to it reduces to the target size
        format.scale = scenePhaseChanged.screen.scale
        format.opaque = true
        // Keep the screen's default (on the 4K TV and in the simulator 16 bit ExtendedSRGB): `.standard` saved the conversion
        // next to it, but cost about 15 ms more on the main thread; in the simulator during playback almost
        // every image was a hang then (5 to 6 of 6 instead of 1; Engine task 50, build log of check 53)
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { ctx in
            #if os(tvOS)
            // tvOS does not draw the dark background (transparent, white text would be invisible)
            UIColor.black.setFill()
            ctx.fill(window.bounds)
            #endif
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        guard let b = image.cgImage else { throw ControlError("internal", "Image could not be created.", status: 500) }
        cg = b
        #endif
        let drawn = ContinuousClock.now
        // Finding Apple TV 13: put the last shown video frame where the layer places it
        var video: (buffer: DisplayedFrameBuffer, rect: CGRect, hint: String)?
        let buffer = engine.displayedFrameBuffer()
        let grabbed = ContinuousClock.now
        if let p = buffer, let (m, _) = VideoPlacement.shared.measurement() {
            let geo = p.geometry
            let situation = VideoPlacement.situation(m, display: CGSize(width: geo.displayWidth, height: geo.displayHeight))
            video = (p, situation.video, "Video frame inserted: last shown frame (\(geo.short)) in the computed rectangle "
                + "\(Int(situation.video.width))x\(Int(situation.video.height)) @ \(Int(situation.video.minX)),\(Int(situation.video.minY)) points; "
                + "margins l\(situation.left) r\(situation.right) t\(situation.up) b\(situation.down). Numbers in diagnose.geometrie.")
        }
        let link = viewLink(), screenInfo = display, screenPixelCount = FrameEdgesCheck.display()
        let end = ContinuousClock.now
        let mainThreadMs = Self.ms(end - beginning)
        let parts = [("draw", drawn - beginning), ("video_buffer", grabbed - drawn), ("rest", end - grabbed)]
        let job = ImageTask(ui: cg, video: video?.buffer, rect: video?.rect, points: points, width: target.0, height: target.1,
                                  jpeg: choice.jpeg, quality: choice.jpegQuality)
        let e = try await Task.detached(priority: .userInitiated) { try job.compute() }.value
        var f = Screenshot(png: e.data, width: e.width, height: e.height,
                               hint: e.withVideo ? video?.hint : "Video frame missing (no shown frame or no video layer); numbers in diagnose.")
        f.mime = choice.jpeg ? "image/jpeg" : "image/png"
        f.link = link
        f.display = screenInfo
        f.displayPixels = screenPixelCount
        f.scale = points.width > 0 ? (Double(f.width) / Double(points.width) * 1000).rounded() / 1000 : nil
        f.mainThreadMs = mainThreadMs
        f.parts = Self.partsText(parts) + "; " + Self.partsText(e.parts)
            + "; source \(cg.width)x\(cg.height) \(cg.bitsPerComponent) bit \(cg.colorSpace?.name.map { $0 as String } ?? "-")"
        f.durationMs = Self.ms(since: beginning)
        return f
    }

    nonisolated static func ms(since beginning: ContinuousClock.Instant) -> Double { ms(ContinuousClock.now - beginning) }

    nonisolated static func partsText(_ t: [(String, Duration)]) -> String {
        t.map { "\($0.0) \(String(format: "%.1f", ms($0.1)))" }.joined(separator: ", ")
    }

    nonisolated static func ms(_ duration: Duration) -> Double {
        let d = duration.components
        return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
    }

    /// The computation for an image off the main thread: convert the video frame, blend it under the UI, bring it to the
    /// target size (one pass) and encode. CGImage and pixel buffer are only read.
    struct ImageTask: @unchecked Sendable {
        var ui: CGImage
        var video: DisplayedFrameBuffer?
        /// Video rectangle in points, origin top left
        var rect: CGRect?
        var points: CGSize
        var width: Int
        var height: Int
        var jpeg: Bool
        var quality: Double

        func compute() throws -> (data: Data, width: Int, height: Int, withVideo: Bool, parts: [(String, Duration)]) {
            var cg = ui
            var withVideo = false
            let clock = ContinuousClock(), t0 = clock.now
            let videoFrame = video.flatMap { PlaybackEngine.videoFrame(off: $0) }
            let t1 = clock.now
            let r = rect ?? .zero
            let shouldBlend = videoFrame != nil && points.width > 0 && points.height > 0 && r.width > 0 && r.height > 0
            // 16 bit (screen with a wide color space): first to the target size in its own format, then the next step
            // converts only the small pixels (otherwise about 60 ms for 3840x2160 in the simulator)
            var wasDownscaled = false
            if cg.bitsPerComponent == 16, width < cg.width, let room = cg.colorSpace,
               let small = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: 0, space: room,
                                     bitmapInfo: cg.bitmapInfo.rawValue) {
                small.interpolationQuality = .medium
                small.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
                if let k = small.makeImage() { cg = k; wasDownscaled = true }
            }
            let t1a = clock.now
            if shouldBlend || width != cg.width || height != cg.height || wasDownscaled {
                guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { throw ControlError("internal", "Image could not be created.", status: 500) }
                let whole = CGRect(x: 0, y: 0, width: width, height: height)
                ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
                ctx.fill(whole)
                // JPEG is the common image (cockpit): medium quality is enough and computes faster
                ctx.interpolationQuality = width < cg.width && !jpeg ? .high : .medium
                ctx.draw(cg, in: whole)
                if shouldBlend, let videoFrame {
                    // Blended with lighten (per channel the lighter one): the UI stays readable over the video and black
                    // outside the rectangle stays black. CGContext counts from the bottom
                    let sx = CGFloat(width) / points.width, sy = CGFloat(height) / points.height
                    ctx.setBlendMode(.lighten)
                    ctx.interpolationQuality = .medium
                    ctx.draw(videoFrame, in: CGRect(x: r.minX * sx, y: CGFloat(height) - r.maxY * sy, width: r.width * sx, height: r.height * sy))
                    withVideo = true
                }
                guard let k = ctx.makeImage() else { throw ControlError("internal", "Image could not be created.", status: 500) }
                cg = k
            }
            let t2 = clock.now
            let data = NSMutableData()
            guard let target = CGImageDestinationCreateWithData(data, (jpeg ? "public.jpeg" : "public.png") as CFString, 1, nil) else {
                throw ControlError("internal", "Image could not be encoded.", status: 500)
            }
            let options = jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary : nil
            CGImageDestinationAddImage(target, cg, options)
            guard CGImageDestinationFinalize(target) else { throw ControlError("internal", "Image could not be encoded.", status: 500) }
            return (data as Data, cg.width, cg.height, withVideo, [("convert", t1 - t0), ("downscale16", t1a - t1), ("scale", t2 - t1a), ("encode", clock.now - t2)])
        }
    }

    // MARK: Search and server

    func search(_ text: String, limit: Int) async throws -> [Hit] {
        session.loadLocalFiles()
        let matches: (String) -> Bool = { text.isEmpty || $0.localizedCaseInsensitiveContains(text) }
        var t: [Hit] = session.localFiles.filter { matches($0.lastPathComponent) }
            .map { Hit(kind: "file", name: $0.lastPathComponent, address: $0.path) }
        t += session.last.filter { matches($0.absoluteString) }
            .map { Hit(kind: "last", name: $0.isFileURL ? $0.lastPathComponent : $0.absoluteString, address: $0.isFileURL ? $0.path : $0.absoluteString) }
        if t.count < limit {
            let f = ui.approval
            t += ((try? await server.search(text, limit: limit - t.count)) ?? []).filter { $0.titleId.map(f.visible) ?? true }
        }
        return Array(t.prefix(limit))
    }

    func serverList() async -> [ServerEntry] {
        server.startSearch()
        // Probe parked servers once (traffic light), in parallel with waiting for Bonjour
        async let probe: Void = ui.serverPicker.check(server)
        if server.found.isEmpty { try? await Task.sleep(for: .seconds(2)) }
        await probe
        return server.list.map { e in
            var x = e
            if let g = server.pairedEntry(e.address), e.paired {
                x.trafficLight = ui.serverPicker.trafficLight(g, server: server, watchdog: ui.connection).rawValue
            }
            return x
        }
    }

    func connectServer(address: String, fingerprint: String?) async throws -> ServerEntry {
        // Already paired (parked): `connectTo` switches; then reload the library like switch_server
        let before = server.key, wasPaired = server.paired
        let e = try await server.connectTo(address: address, fingerprint: fingerprint)
        if server.paired, wasPaired, server.key != before {
            if session.playing { session.closeNow(engine: engine) }
            await ui.serverChanged(server)
        }
        return e
    }

    func pairServer(code: String?) async throws -> JSONValue {
        try await server.pair(code: code, device: device())
    }

    func disconnectServer() async throws { server.disconnect() }

    func switchServer(address: String) async throws -> ServerEntry {
        // A running playback ends (its position still goes to the old server); first check that the target exists
        guard server.pairedEntry(address) != nil else {
            throw ControlError("not_found", "No other paired server with this address or id.", status: 404)
        }
        if server.pairedEntry(address)?.key != server.key, session.playing { session.closeNow(engine: engine) }
        let was = server.key
        let e = try server.switchOver(address: address)
        if e.key != was { await ui.serverChanged(server) }
        return server.list.first { $0.address == e.address }
            ?? ServerEntry(name: e.name, address: e.address, origin: "registered", connected: true, paired: true,
                             serverId: e.serverID, key: e.key)
    }

    func removeServerPreview(_ identifier: String) async throws -> JSONValue {
        let identifier = identifier.isEmpty ? server.key ?? "" : identifier
        let k = server.pairedEntry(identifier)?.key ?? identifier
        let v = try server.removalPreview(identifier, pending: reporter?.pending(k) ?? 0)
        return ServerFacadeText.preview(v)
    }

    // MARK: Settings

    func settings() -> [Setting] {
        [Setting(name: "app.autoplay", value: .bool(appSettings.autoplay), type: "boolean", description: "Play right after opening"),
         Setting(name: "app.next_episode", value: .bool(appSettings.nextEpisode), type: "boolean",
                     description: "At the end of an episode start the next one of the same season after 10 s (card with cancel)"),
         Setting(name: "app.feedback_diagnostics", value: .bool(appSettings.feedbackDiagnostics), type: "boolean",
                     description: "Feedback & Support: diagnostics (last minute of playback, versions, device model) as a second message to the ticket"),
         Setting(name: "app.playback_log", value: .bool(appSettings.playbackLog), type: "boolean",
                     description: "After every playback a summary goes to the user's own server: played time, stalls and their cause (kept for 30 days)"),
         Setting(name: "app.seek_step", value: .whole(appSettings.skipStep), type: "integer", description: "Seconds for small seek steps (1 to 120)"),
         Setting(name: "app.audio_language", value: .text(appSettings.audioLang), type: "string",
                     description: "Preferred audio language as ISO 639-2/B (ger, eng …; de, deu, en-US are converted), empty = system language (now \(AppSettings.systemLanguage().nilIfEmpty ?? "none"))"),
         Setting(name: "app.subtitle_language", value: .text(appSettings.subtitleLanguage), type: "string",
                     description: "Subtitles as ISO 639-2/B, empty = off (forced only), system = system language when the audio differs"),
         Setting(name: "app.home", value: .text(appSettings.startPage), type: "string",
                     description: "Library at launch: continue_watching (everything with the continue watching row), filme (movies), serien (series)"),
         Setting(name: "app.diagnose", value: .bool(appSettings.diagnosis), type: "boolean",
                     description: "Show technical details during playback and write them to the log (like -diagnose)"),
         ] + audioPCMSetting(visibleOnly: true) + audioOffSetting() + [
         Setting(name: "app.frame_rate_adjust", value: .bool(appSettings.matchFrameRate), type: "boolean",
                     description: "Match frame rate: display during playback at a multiple of the content rate (tvOS display criteria, Mac/iPad ProMotion); state in diagnose under frame_rate_adjust"),
         ] + switchDisplaySetting() + [
         Setting(name: "app.smoothing", value: .text(appSettings.smoothing), type: "string",
                     description: "Motion smoothing as stored: automatic (default), off, lowLatency, highQuality (in get_smoothing/set_smoothing: automatic, off, low_latency, high_quality); change with set_smoothing",
                     changeable: false),
         Setting(name: "app.age_rating", value: ui.approval.level.map { .whole($0) } ?? .null, type: "integer",
                     description: "Highest FSK level (0, 6, 12, 16, 18), null = off; change only with PIN via set_age_rating", changeable: false),
         Setting(name: "app.age_rating_without_fsk", value: .bool(ui.approval.showUnrated), type: "boolean",
                     description: "Show titles without a known FSK rating when the age rating is active; change with set_age_rating", changeable: false),
         ] + SubtitleStyleValues.fields.map { f in
            Setting(name: "app.subtitle_\(Self.subtitleSettingSuffix[f] ?? f)", value: Self.subtitleSettingValue(appSettings.subtitleStyle, f),
                    type: ["size", "image_size"].contains(f) ? "number" : "string",
                    description: (Self.subtitleDescriptions[f] ?? f) + "; system = Apple's subtitle setting (now \(Self.subtitleSettingValue(SystemSubtitles.shared.values, f).jsonText()))")
         } + [
         Setting(name: "app.url_scheme", value: .text(Product.urlScheme), type: "string",
                     description: "Scheme of the deep links (open_link, link in get_view_image, Top Shelf): <scheme>://title/<title_id> …", changeable: false)]
            + servicesSettings()
    }

    /// Decode Dolby Digital in the app: as in the app only visible with diagnostics or when on (setting always works)
    private func audioPCMSetting(visibleOnly: Bool) -> [Setting] {
        guard !visibleOnly || appSettings.diagnosis || appSettings.decodeAudioInApp else { return [] }
        return [Setting(name: "app.audio_pcm", value: .bool(appSettings.decodeAudioInApp), type: "boolean",
                            description: "Decode Dolby Digital (AC-3, E-AC-3) in the engine and output finished audio (LPCM) instead of the Dolby frames; for listening comparisons, applies from the next open (like -ton-pcm). Visible with app.diagnose or when on")]
    }

    /// Test mode without sound (Engine task 23, point 2): Debug and Release test only; not saved, applies until the
    /// app ends (a Release test kept for everyday use starts with sound again)
    private func audioOffSetting() -> [Setting] {
        #if DEBUG || TESTMODE
        return [Setting(name: "app.audio_off", value: .bool(engine.audioOffTestMode), type: "boolean",
                            description: "Test mode without sound: no audio renderer, no AudioQueue, no access to the audio system; the picture runs on the synchronizer's clock (for measurement runs on a device with a broken audio system). Applies immediately (restarts at the position) and until the app ends, like -audio off; Debug and Release test only")]
        #else
        return []
        #endif
    }

    /// Block `audio_off` for diagnose: test mode without sound and where it comes from
    func audioOffState() -> JSONValue {
        let source: String
        if !engine.audioOffTestMode { source = "off" }
        else if let q = audioOffSource { source = q }
        else if LaunchArguments.audioOff { source = "launch_argument" }
        else { source = "environment" }
        var o: [String: JSONValue] = ["test_mode": .bool(engine.audioOffTestMode), "source": .text(source)]
        if engine.audioOffTestMode { o["text"] = .text(PlaybackEngine.audioOffTestModeText) }
        return .object(o)
    }

    /// Read only: channel and optional services (keys stable, values fixed since Cinevia 1.0; control API docs)
    private func servicesSettings() -> [Setting] {
        [
            Setting(name: "services.channel", value: .text(SharedComponents.channelName), type: "string",
                        description: "Distribution channel of this build: appstore (iOS, tvOS, Mac App Store)", changeable: false),
            Setting(name: "services.feedback", value: .bool(Services.isFeedbackAvailable), type: "boolean",
                        description: "Feedback & Support built in (optional package; not in the App Store targets)", changeable: false),
            Setting(name: "services.update", value: .bool(false), type: "boolean",
                        description: "Own update check: never (updates come via the App Store)", changeable: false),
            Setting(name: "services.update_result", value: .text(""), type: "string",
                        description: "Always empty (no own update check)", changeable: false),
            Setting(name: "services.feedback_attachment", value: .text(services?.attachmentResult ?? ""), type: "string",
                        description: "Diagnostics attachment of the last feedback: gesendet (sent), fehlgeschlagen (failed), no_ticket (no ticket); empty = none", changeable: false),
            Setting(name: "services.license", value: .text("purchase_upfront"), type: "string",
                        description: "License: paid up front in the App Store, no in-app purchase, no license check", changeable: false),
        ]
    }

    func setSetting(_ name: String, value: JSONValue) throws -> Setting {
        switch name {
        case "app.autoplay":
            guard let b = value.bool else { throw ControlError("invalid_request", "\(name) is boolean.", status: 400) }
            appSettings.autoplay = b
        case "app.next_episode":
            guard let b = value.bool else { throw ControlError("invalid_request", "\(name) is boolean.", status: 400) }
            appSettings.nextEpisode = b
        case "app.feedback_diagnostics":
            guard let b = value.bool else { throw ControlError("invalid_request", "\(name) is boolean.", status: 400) }
            appSettings.feedbackDiagnostics = b
        case "app.playback_log":
            guard let b = value.bool else { throw ControlError("invalid_request", "\(name) is boolean.", status: 400) }
            appSettings.playbackLog = b
        case "app.seek_step":
            guard let i = value.whole, (1...120).contains(i) else { throw ControlError("invalid_request", "\(name): 1 to 120.", status: 400) }
            appSettings.skipStep = i
        case "app.audio_language":
            guard let s = value.text, s.isEmpty || Language.short(s).count == 2, let b = s.isEmpty ? "" : LanguageCode.normalize(s) else {
                throw ControlError("invalid_request", "\(name): language code (de, deu, ger, en-US …) or empty.", status: 400)
            }
            appSettings.audioLang = b
        case "app.subtitle_language":
            guard let s = value.text else { throw ControlError("invalid_request", "\(name) is string.", status: 400) }
            if s.isEmpty || s == AppSettings.systemSubtitleSetting {
                appSettings.subtitleLanguage = s
            } else if Language.short(s).count == 2, let b = LanguageCode.normalize(s) {
                appSettings.subtitleLanguage = b
            } else {
                throw ControlError("invalid_request", "\(name): language code (ger, eng, de …), system or empty.", status: 400)
            }
        case "app.home":
            guard let s = value.text, AppSettings.startPages.contains(s) else {
                throw ControlError("invalid_request", "\(name): \(AppSettings.startPages.joined(separator: ", ")).", status: 400)
            }
            appSettings.startPage = s
        case "app.diagnose":
            guard let b = value.bool else { throw ControlError("invalid_request", "\(name) is boolean.", status: 400) }
            appSettings.diagnosis = b
        case "app.audio_pcm":
            guard let b = value.bool else { throw ControlError("invalid_request", "\(name) is boolean.", status: 400) }
            appSettings.decodeAudioInApp = b
            return audioPCMSetting(visibleOnly: false)[0]
        #if DEBUG || TESTMODE
        case "app.audio_off":
            guard let b = value.bool else { throw ControlError("invalid_request", "\(name) is boolean.", status: 400) }
            engine.setAudioOffTestMode(b)
            audioOffSource = b ? "setting" : nil
            return audioOffSetting()[0]
        #endif
        case "app.frame_rate_adjust":
            guard let b = value.bool else { throw ControlError("invalid_request", "\(name) is boolean.", status: 400) }
            appSettings.matchFrameRate = b
        #if os(macOS)
        case "app.display_toggle":
            guard let b = value.bool else { throw ControlError("invalid_request", "\(name) is boolean.", status: 400) }
            appSettings.switchDisplay = b
        #endif
        case "app.smoothing":
            throw ControlError("tool_only", "Change \(name) with set_smoothing.", status: 409)
        case "app.age_rating", "app.age_rating_without_fsk":
            throw ControlError("tool_only", "Change \(name) with set_age_rating (with PIN).", status: 409)
        case _ where name.hasPrefix("app.subtitle_"):
            var w = appSettings.subtitleStyle
            let suffix = String(name.dropFirst("app.subtitle_".count))
            try w.set(Self.subtitleSettingSuffix.first { $0.value == suffix }?.key ?? suffix, value)
            appSettings.subtitleStyle = w
        case "app.url_scheme":
            throw ControlError("read_only", "\(name) is read only (build setting CINEVIA_URL_SCHEME).", status: 409)
        case _ where name.hasPrefix("services."):
            throw ControlError("read_only", "\(name) is read only (state of the built-in services).", status: 409)
        default:
            throw ControlError("not_found", "Setting \(name) does not exist; see get_settings.", status: 404)
        }
        return settings().first { $0.name == name }!
    }

    func clearRecent() { session.last = [] }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
