import CineviaEngine
import CineviaProtocol
import CineviaControl
import SwiftUI
#if os(macOS)
import AppKit
import SystemConfiguration
#else
import UIKit
#endif

@main
struct PlaybackApp: App {
    @State private var engine: PlaybackEngine
    @State private var session: AppSession
    @State private var ui: AppUI
    @State private var settings: AppSettings
    @State private var server: ServerConnection
    @State private var hub: ControlHub
    @State private var method: DevicePath
    @State private var reporter: ProgressReporter
    @State private var services: Services
    @State private var pictureInPicture: PictureInPicture
    #if os(iOS)
    @State private var remote: RemoteHandset
    #endif
    private let facade: AppFacade
    @Environment(\.scenePhase) private var phase

    init() {
        Speed.mark(.appInit)
        defer { Speed.mark(.appReady) }
        LegacyBuild18.migrateDefaults()
        LegacyBuild18.migrateCaches()
        // -audio off: test mode without audio right from creation (no audio renderer on the synchronizer, no access to the audio system)
        let e = PlaybackEngine(audioOff: LaunchArguments.audioOff), s = AppSession(), o = AppUI(), a = AppSettings()
        DiagnosticsHUD.switchOver = { [weak a] in a?.hud.toggle(); LaunchArguments.log("HUD \(a?.hud == true ? "on" : "off")") }
        SmoothingComparisonInput.trigger = { [weak e, weak o] touchGesture in
            guard let e, let o else { return }
            SmoothingComparisonInput.switchOver(e, o, touchGesture: touchGesture)
        }
        // Motion smoothing: automatic (default) with this device's probe, or the expert choice under Diagnostics
        SmoothingService.shared.connectTo(engine: e, settings: a)
        // Occluded, screen off, background: smoothing rests (task Engine 24, item 2)
        DisplayWatchdog.connectTo(e)
        // Scene changes with time and context (finding 11: control gone after the run, reason unclear)
        Lifecycle.start(e)
        // Read the output's HDR capability in the background (never on the main thread, Engine 30)
        HDRCapability.start()
        let bundle = Bundle.main.bundleIdentifier ?? "software.juergenkoller.cinevia"
        let v = ServerConnection(keychain: bundle)
        let name = Self.deviceName
        let f = AppFacade(engine: e, session: s, ui: o, settings: a, server: v, deviceName: name)
        s.offsetServer = v
        let b = PictureInPicture(engine: e)
        f.pip = b
        _pictureInPicture = State(initialValue: b)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let z = ControlHub(basics: .init(serviceName: Product.serviceName, productName: Product.name, version: version,
                                                bonjourType: Product.bonjourService, keychain: bundle,
                                                deviceName: name, platform: AppFacade.platform), app: f)
        #if DEBUG || TESTMODE
        // Cockpit page from the app (/cockpit/): only in test mode; the customer build knows neither page nor route
        z.pages = CockpitPage.files
        #endif
        #if os(iOS)
        let remote = RemoteHandset(ownID: z.deviceID, keychain: bundle)
        _remote = State(initialValue: remote)
        #endif
        f.deviceID = { [weak z] in z?.deviceID ?? "app" }
        f.isPairingPending = { [weak z] in z?.pendingPairing != nil }
        // Server path: commands from the library server, executed via the same catalog as the direct control
        let w = DevicePath(app: f) { z.catalog() }
        v.method = w
        _engine = State(initialValue: e)
        _session = State(initialValue: s)
        // Lower-priority queries at launch wait for a running playback start (startup sequence, Engine 21)
        StartupSequence.isPlaybackStarting = { [weak s] in s?.isStarting ?? false }
        _ui = State(initialValue: o)
        _settings = State(initialValue: a)
        _server = State(initialValue: v)
        _hub = State(initialValue: z)
        _method = State(initialValue: w)
        let m = ProgressReporter()
        m.afterReport = { [weak o] in o?.continueWatching.stale() }
        s.onClose = { [weak o] title, file, position, duration in
            guard !ProgressReporter.isIdle else { return }
            o?.openTitleStates[title]?.closed(file: file, position: position, duration: duration)
        }
        s.seriesOf = { [weak o, weak v] title in
            guard let o, let v, let key = v.key else { return nil }
            let reference: SeriesReference?
            if let t = o.openTitleStates[title]?.title { reference = t.identity.series }
            else if let t = o.titleList.items.first(where: { $0.id == title }) { reference = t.series }
            else { reference = (try? await v.title(title))?.identity.series }
            return reference.map { "\(key)|\(o.profile.active ?? "")|\(Series.key($0))" }
        }
        s.isServerAway = { [weak v] in v?.entered?.away == true }
        m.start(server: v, session: s, engine: e)
        // Server gone and back (Connection.swift): probes, then report progress afterwards and fetch fresh lists
        o.connection.start(v)
        if let f = LaunchArguments.value("-connection-interval").flatMap(Double.init), f > 0 { o.connection.intervalFactor = f }
        if let f = LaunchArguments.value("-reconnect-deadline").flatMap(Double.init), f > 0 { NetworkReconnect.shared.deadline = f }
        // File in motion (FileMotion.swift): engine state for hint and control; tests set a shorter deadline
        o.fileMotion.start()
        // Server restart announcement (Restart.swift): events from the server path or a stream of its own
        o.restart.start(server: v, ui: o, method: w, session: s)
        if let t = LaunchArguments.value("-restart-clock").flatMap(Double.init), t > 0 { o.restart.tick = t }
        if let f = LaunchArguments.value("-motion-deadline").flatMap(Double.init), f > 0 { FileMotion.shared.deadline = f }
        // Before the first picture: a child's device is one from the start, even without the server
        o.profile.recall(v)
        v.isChild = { [weak o] in o?.profile.isChild ?? false }
        o.connection.onReturn = [{ [weak o] in await o?.profile.back(v) }, { [weak m] in await m?.reportLater(v) }, { [weak o] in await o?.serverBack(v) },
                                     { [weak o] in o?.restart.checkStream() }]
        _reporter = State(initialValue: m)
        f.reporter = m
        o.progress = m
        let d = Services()
        f.services = d
        _services = State(initialValue: d)
        facade = f
        // Not tied to a window: on macOS the app (and the control) also runs without an open window.
        // Not at home: use the address from outside before anything is asked (only after an invitation)
        v.settleAddress()
        let control = Task { @MainActor in
            if !(await LaunchArguments.control(z)) {
                #if DEBUG || TESTMODE
                if let name = LaunchArguments.value("-pairing-pin-file") { LaunchArguments.pinFile(z, name: name) }
                #endif
                Self.offerRemote(z, v)
                await z.restart()
            }
            #if os(iOS)
            Self.lookForDevices(remote, v)
            #if DEBUG || TESTMODE
            RemoteTrial.run(remote)
            #endif
            #endif
            await v.addressSettled()
            v.startRoute()
        }
        Task { @MainActor in
            // Test runs rely on the control and the address before their arguments apply; the customer does not wait for either
            if LaunchArguments.isControlInTest { await control.value }
            await LaunchArguments.run(engine: e, session: s, server: v)
            // State from an earlier run that no longer reached the server
            Task {
                await StartupSequence.deferred("progress")
                await m.reportLater(v)
            }
            // Server identifier (server_id) for entries from before the server picker: GET /server once, then move the
            // caches from the address to the identifier
            Task {
                await StartupSequence.deferred("identifier")
                await v.backfillID()
            }
            // Rights of the token (GET /me), without holding up the launch; the maintenance buttons appear afterwards
            Task {
                await StartupSequence.deferred("permissions")
                await v.loadPermissions()
            }
            o.firstLaunch(server: v, session: s, startPage: a.startPage)
            d.start()
            #if DEBUG || TESTMODE
            Speed.start(ui: o, server: v)
            // Measurement run without people (-diag.play, -diag.page, -diag.log …; DiagnosticsRun.swift)
            DiagnosticsRun.start(facade: f, engine: e, session: s, server: v, ui: o)
            #endif
            #if os(macOS)
            MacEveryday.onClose = { if s.playing { s.closeNow(engine: e) } }
            MacEveryday.onEscape = {
                guard s.playing else { return false }
                PlaybackKeys.esc(e, s, o)
                return true
            }
            MacEveryday.watchEscape()
            Self.ensureWindow()
            #endif
        }
    }

    #if os(macOS)
    /// If the app is launched with arguments that AppKit reads as files (e.g. the number in `-without-server -control-port
    /// 47894`), SwiftUI creates no window: the launch counts as "open document". Then open one ourselves.
    static func ensureWindow() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return }
            LaunchArguments.log("WINDOW none after launch, new window")
            // Like a second "open": the reopen event to the running app creates the WindowGroup's window
            let c = NSWorkspace.OpenConfiguration()
            c.activates = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { _, f in
                if let f { LaunchArguments.log("WINDOW reopen failed: \(f)") }
            }
        }
    }
    #endif

    /// Being controllable by another Cinevia app: on the Apple TV right away; on iPhone and iPad only once a server is
    /// paired, because listening makes the system ask for the local network.
    static func offerRemote(_ hub: ControlHub, _ server: ServerConnection) {
        #if os(iOS)
        hub.remoteReady = withObservationTracking { server.paired } onChange: {
            Task { @MainActor in offerRemote(hub, server) }
        }
        #else
        hub.remoteReady = true
        #endif
    }

    #if os(iOS)
    /// Looking for controllable devices also needs the local network, hence not before a server or a device is paired either.
    static func lookForDevices(_ remote: RemoteHandset, _ server: ServerConnection) {
        let paired = withObservationTracking { server.paired } onChange: {
            Task { @MainActor in lookForDevices(remote, server) }
        }
        if paired || !remote.pairings.isEmpty { remote.start() }
    }
    #endif

    static var deviceName: String {
        #if os(macOS)
        // Not Host.current(): resolves names via DNS and blocks.
        SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }

    /// The Apple TV this iPhone controls, for an invitation opened here but meant for there
    private var handOver: (name: String, send: @MainActor (InvitationLink) async -> String?)? {
        #if os(iOS)
        guard let p = remote.available else { return nil }
        return (p.name, { await remote.invite($0) })
        #else
        return nil
        #endif
    }

    var body: some Scene {
        WindowGroup {
            MainView()
                #if os(macOS)
                // Remember window size and position (MacEveryday.swift)
                .background(WindowRememberer())
                // Before the environments: the sheet (feedback with diagnostics attachment) needs engine, server, settings
                .modifier(ServicesSheets(services: services))
                #endif
                .environment(engine)
                .environment(session)
                .environment(ui)
                .environment(settings)
                .environment(server)
                .environment(hub)
                #if os(iOS)
                .environment(remote)
                #endif
                .environment(method)
                .environment(reporter)
                .environment(services)
                .environment(pictureInPicture)
                .environment(ui.setup)
                // Deep links (Top Shelf, openurl, other apps): the same path as the control's link_oeffnen
                .onOpenURL { url in
                    Task { @MainActor in
                        do { _ = try await facade.openLink(url.absoluteString) } catch { LaunchArguments.log("LINK \(url.scheme ?? "")://\(url.host() ?? "") error: \(error)") }
                    }
                }
                .modifier(InvitationQuestion(ui: ui, server: server, session: session, engine: engine, there: handOver))
                // Link to another server while playback is running (server picker stage B)
                // presenting: SwiftUI resets the binding on dismiss before the button action, the confirmation comes with
                .alert(ui.linkConfirmation.map { String(localized: "Switch to \($0.server)?") } ?? "",
                       isPresented: Binding(get: { ui.linkConfirmation != nil }, set: { if !$0 { ui.linkConfirmation = nil } }),
                       presenting: ui.linkConfirmation) { r in
                    Button("Switch") { Task { @MainActor in try? await facade.answerLinkConfirmation(shouldSwitch: true, r) } }
                        .identifier("link_switch")
                    Button("Cancel", role: .cancel) { Task { @MainActor in try? await facade.answerLinkConfirmation(shouldSwitch: false, r) } }
                        .identifier("link_cancel")
                } message: { _ in
                    Text("The link belongs to another server. Playback will stop.")
                }
                #if os(macOS)
                // No second window for a link: the open one takes it
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
                #if os(iOS)
                // Accent with 4.5:1 on white and list gray (Colors.swift); macOS uses the user's accent color
                .tint(.accent)
                #endif
        }
        .onChange(of: phase) { _, new in
            DisplayWatchdog.scenePhaseChanged(new)
            Lifecycle.scenePhaseChanged(new)
            switch new {
            case .active:
                #if os(iOS) || os(tvOS)
                engine.enterForeground()
                #endif
                // Launched in the background before the device was unlocked: the pairing is readable now
                if server.readTokenAgain() { ui.pairingRead(server: server, session: session, startPage: settings.startPage) }
                // Back from the device settings: re-check the setup hint immediately
                ui.setup.backInApp()
                // Listener anew (Bonjour re-announces), reconnect the server path
                Task {
                    await hub.wakeUp()
                    #if os(iOS)
                    remote.readAgain()
                    if server.paired || !remote.pairings.isEmpty { remote.start() }
                    #endif
                    if await server.chooseAddress() { ui.connection.addressChanged() }
                    if !method.running { server.startRoute() }
                    ui.restart.checkStream()
                }
            case .background:
                #if os(iOS)
                remote.pause()
                #endif
                #if os(tvOS)
                // Nobody watches: the film waits at this position (iOS: below, because of Picture in Picture)
                engine.enterBackground()
                #endif
                #if os(iOS) || os(tvOS)
                // iOS/tvOS close sockets in the background anyway. Stop cleanly first: listener closed,
                // Bonjour withdrawn, report the last state to the server and close the event connection
                // (there the device then counts as unreachable, commands get 409).
                Background.perform("Pause control") {
                    #if os(tvOS)
                    await ProgressReporter.shared?.reportNow(server: server, session: session, engine: engine)
                    #endif
                    await hub.pauseControl("background")
                    await method.pauseControl("background")
                    ui.restart.pauseControl()
                }
                #endif
                #if os(iOS)
                // Background audio (UIBackgroundModes audio) is there for Picture in Picture: without Picture in Picture, pause.
                // The automatic start (Home gesture) reports shortly after the switch, hence one second of slack.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    if UIApplication.shared.applicationState == .background, !pictureInPicture.active { engine.enterBackground() }
                }
                #endif
            default:
                break
            }
        }
        #if os(macOS)
        .defaultSize(width: 1280, height: 800)
        .commands {
            ServicesCommands(services: services)
            PlaybackCommands(engine: engine, session: session, ui: ui, settings: settings,
                              pictureInPicture: pictureInPicture, server: server, facade: facade)
        }
        #elseif os(iOS)
        // iPad with keyboard: the same commands (iPadOS menu bar, overview when holding the Command key)
        .commands {
            PlaybackCommands(engine: engine, session: session, ui: ui, settings: settings,
                              pictureInPicture: pictureInPicture, server: server, facade: facade)
        }
        #endif
    }
}

#if os(iOS) || os(tvOS)
/// Work that should still finish when moving to the background (the system grants a few seconds).
@MainActor
enum Background {
    final class Identifier: @unchecked Sendable {
        var id = UIBackgroundTaskIdentifier.invalid
    }

    static func perform(_ name: String, _ work: @escaping @MainActor () async -> Void) {
        let k = Identifier()
        k.id = UIApplication.shared.beginBackgroundTask(withName: name) {
            Task { @MainActor in stop(k) }
        }
        Task { @MainActor in
            await work()
            stop(k)
        }
    }

    private static func stop(_ k: Identifier) {
        guard k.id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(k.id)
        k.id = .invalid
    }
}
#endif

/// What is currently shown: picker or playback.
@Observable @MainActor
final class AppSession {
    var playing = false
    /// Playback of a server title is about to close: title, version, position, duration
    @ObservationIgnored var onClose: ((String, String?, Double, Double) -> Void)?
    /// Whether the server is reached over the internet right now (more buffering)
    @ObservationIgnored var isServerAway: () -> Bool = { false }
    /// Languages chosen per series (SeriesTracks.swift)
    @ObservationIgnored let seriesTracks = SeriesTracks()
    /// Key of the series an episode belongs to, nil for movies
    @ObservationIgnored var seriesOf: (String) async -> String? = { _ in nil }
    /// Series of the current playback and what the settings say, to compare a choice with
    @ObservationIgnored var series: String?
    @ObservationIgnored private(set) var standardLanguages = (audio: "", subtitle: "")
    var last: [URL] = []
    /// What comes after the end of the current file (control: start_playback with playlist).
    var waitQueue: [URL] = []
    /// Files and Blu-ray folders in the app's Documents folder.
    var localFiles: [URL] = []
    /// Title and file from the server, if playback comes from there.
    var titleID: String?
    var fileID: String?
    /// Header of the control bar for `titleID` (episode title, "Series · S01E02"); nil: title of the file (`engine.title`)
    var header: TitleView.Header?
    /// How the version was chosen ("Negotiation: dat-9005 conversion full …, converted version of the DVD"), for
    /// diagnose (version_picker) and run AF
    var versionChoice: String?
    /// Storage location currently being read from (nil: unknown, the server chooses)
    var storageLocationID: String?
    /// Locations of this file that already failed in this playback (location switch tries each at most once)
    var failedLocations: Set<String> = []
    /// Last location switch, for display and `get_view`
    var locationChange: String?
    /// Key of the current version for the offset (`file:<id>` or `url:<address>`), nil without playback
    private(set) var variant: String?
    /// Audio and subtitle offset per version (local, for versions from the server also there: Offset.swift)
    @ObservationIgnored let offset = OffsetStore()
    @ObservationIgnored weak var offsetServer: (any ServerOffsetStore)?
    @ObservationIgnored var offsetSendTask: Task<Void, Never>?
    /// File ID of the current version from the server (for the offset on the server)
    private(set) var offsetFile: String?
    /// The current version's offset is on the server (true), the server does not know it (false), unknown (nil)
    var isOffsetOnServer: Bool?
    /// Sleep timer (applies beyond opening the next file, not after closing)
    let sleepTimer = SleepTimer()
    /// Subtitle style only for this playback (over the setting); empty after every open
    var subtitleStyle = SubtitleStyleValues()
    /// Start position, audio track and autoplay are still being applied.
    private(set) var isStarting = false
    /// For files from the file picker (iOS/macOS) access must stay open.
    private var securityScope: URL?
    private var start: Task<Void, Never>?
    private(set) var generation = 0

    func openFile(_ url: URL, engine: PlaybackEngine, autoplay: Bool = true, header: [String: String] = [:],
                 network: URLSession? = nil, position: Double? = nil, audioTrack: UInt64? = nil, audioLang: String = "",
                 subtitleLanguage: String = "", playlist: String? = nil, file: String? = nil,
                 display: (width: Int, height: Int)? = nil, subtitleOffer: [Offer.Subtitle]? = nil, hls: URL? = nil,
                 companionAudio: [CompanionAudioTrack] = [], series: String? = nil) {
        self.series = series
        standardLanguages = (audioLang, subtitleLanguage)
        let chosen = seriesTracks.choice(series)
        start?.cancel()
        securityScope?.stopAccessingSecurityScopedResource()
        securityScope = nil
        if url.isFileURL, url.startAccessingSecurityScopedResource() { securityScope = url }
        // With a token in the header (server) not in "Recent": the address alone does not play.
        if header.isEmpty {
            last.removeAll { $0 == url }
            last.insert(url, at: 0)
        }
        titleID = nil
        fileID = nil
        storageLocationID = nil
        // Offset per version: from the server by file ID (the address carries token and location), otherwise by address
        variant = OffsetStore.variant(file: file, url: header.isEmpty || file != nil ? url : nil)
        offsetFile = file
        isOffsetOnServer = nil
        offsetSendTask?.cancel()
        subtitleStyle = SubtitleStyleValues()
        let v = offset.value(variant)
        // Continue watching: start right at the position (one start instead of two, task Engine 20, item 3)
        engine.isServerAway = isServerAway()
        engine.open(url: url, headers: header, session: network, playlist: playlist,
                    audioOffset: OffsetStore.seconds(v.audioMs), subtitleOffset: OffsetStore.seconds(v.subtitleMs),
                    display: display, fromPoint: position, hls: hls, companionAudio: companionAudio)
        // From the server (token in the header): watch its load so the engine prebuffers more under load
        if !header.isEmpty {
            ServerLoadWatchdog.shared.observe(server: offsetServer as? ServerConnection, engine: engine)
        } else {
            ServerLoadWatchdog.shared.stop(engine: engine)
        }
        playing = true
        isStarting = true
        generation += 1
        let g = generation
        // Ask the server for offset and image tracks right on opening, not only when the engine is ready: otherwise
        // the clock waited for two requests in a row after the buffer (task Engine 20, item 3: on the demo server
        // buffer at 123 ms, clock only at 335 ms)
        let imageServer = header.isEmpty ? nil : offsetServer as? ServerConnection
        var offsetPrefetch: Task<OffsetStore.Value??, Never>?
        if let d = file, let s = offsetServer { offsetPrefetch = Task { @MainActor in await s.getOffset(file: d) } }
        var tracksPrefetch: Task<[SubtitleTrack]?, Never>?
        if let d = file, let s = imageServer { tracksPrefetch = Task { @MainActor in await s.subtitleTracks(file: d) } }
        start = Task {
            // An aborted start must not reset the state of the new one.
            defer { if generation == g { isStarting = false } }
            // open() runs sequentially in the engine; until then the state of the previous file is still there.
            for _ in 0..<300 where engine.state != .loading {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
            // Wait until the engine is ready (disc over network: playlists, CLPI, probe – up to 30 s). If the engine is waiting for
            // a file in motion (503 file_moving, up to 5 min), the time does not run: otherwise
            // playback would stay still after the move without start position, track selection and autoplay
            var waited = 0
            while waited < 600 {
                if Task.isCancelled { return }
                if case .failed = engine.state { return }
                if engine.state == .paused || engine.state == .ready { break }
                if !FileMotion.shared.current.waiting { waited += 1 }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard engine.state == .paused || engine.state == .ready else { return }
            // Offset from the server before the local one (before track selection and seek, so it restarts only once)
            if let file { await syncOffset(file: file, engine: engine, upfront: offsetPrefetch) }
            if Task.isCancelled { return }
            // Image tracks the engine does not show itself, as images from the server (before the selection by language)
            if let file, !header.isEmpty, let server = offsetServer as? ServerConnection {
                await imageSubtitlesFromServer(file: file, server: server, url: url, header: header, network: network, engine: engine,
                                              upfront: tracksPrefetch, offer: subtitleOffer)
            }
            if Task.isCancelled { return }
            if let n = audioTrack {
                engine.selectAudioTrack(n)
            } else if let t = [chosen?.audio ?? "", audioLang].lazy.filter({ !$0.isEmpty })
                          .compactMap({ Self.audioForLanguage(engine.tracks, $0) }).first,
                      t.number != engine.selectedAudioTrack {
                engine.selectAudioTrack(t.number)
            }
            // "system": subtitles in the system language, but only if the audio has a different language
            var ut = chosen?.subtitle ?? subtitleLanguage
            if ut == AppSettings.systemSubtitleSetting {
                let system = AppSettings.systemLanguage()
                let audio = engine.tracks.first { $0.number == engine.selectedAudioTrack }?.language ?? ""
                ut = Language.equal(audio, system) ? "" : system
            }
            // User's language: before the automatic selection of forced subtitles (engine on open); the full track
            // before a forced one, otherwise order (embedded, subtitle files, images from the server)
            let automatic = engine.selectedSubtitleTrack.flatMap { n in engine.tracks.first { $0.number == n } }
                .map { $0.detail.contains("forced") } ?? true
            if !ut.isEmpty, automatic,
               let u = Self.subtitleForLanguage(engine.tracks, ut) {
                engine.selectSubtitleTrack(u)
            }
            // Without a selection only forced: a server track marked as forced like the own ones (engine)
            if engine.selectedSubtitleTrack == nil,
               let n = ImageSubtitlesFromServer.forced(engine.tracks, audioSpokenLanguage: engine.tracks.first { $0.number == engine.selectedAudioTrack }?.language) {
                engine.selectSubtitleTrack(n)
            }
            // The engine already starts at the position (open ab:); only seek if it is elsewhere (end of file)
            if let p = position, p > 0, abs(engine.currentTime - p) > 1.5, p < engine.duration - 1 {
                engine.seek(to: p)
                for _ in 0..<200 where engine.isSeeking { try? await Task.sleep(for: .milliseconds(50)) }
            }
            if autoplay {
                engine.play()
                // play() runs sequentially in the engine; only after that is the state right for the control.
                for _ in 0..<100 where engine.state != .playing && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }
    }

    /// Subtitle track in the user's language: playable, the full track before a forced one, otherwise the first in
    /// the engine's order (tracks of the file, then subtitle files, then images from the server)
    nonisolated static func subtitleForLanguage(_ tracks: [TrackSummary], _ language: String) -> UInt64? {
        let all = tracks.filter { $0.kind == "subtitle" && $0.isPlayable && Language.equal($0.language, language) }
        // Recognized tracks (text recognition) only if no other one of this language plays: the image track stays the reference
        let unrecognized = all.filter { !$0.isRecognized }
        let matching = unrecognized.isEmpty ? all : unrecognized
        return (matching.first { !$0.detail.contains("forced") } ?? matching.first)?.number
    }

    /// Next file from the queue; false if it is empty.
    /// Audio track in the user's language, by the engine's rule: companion audio, then an equivalent full track, then DTS
    /// via the own core decoder; never silently a stereo track in place of DTS 5.1 (task Engine 54)
    static func audioForLanguage(_ tracks: [TrackSummary], _ language: String) -> TrackSummary? {
        AudioTrackChoice.best(tracks.filter { $0.kind == "audio" && $0.isPlayable && Language.equal($0.language, language) })
    }

    func next(engine: PlaybackEngine, autoplay: Bool, audioLang: String) -> Bool {
        guard !waitQueue.isEmpty else { return false }
        // Sleep until the end of the title: this is where it stops, the queue stays for later
        if sleepTimer.kind == .titleEnd { return false }
        if let a = sleepTimer.triggered, Date().timeIntervalSince(a) < 3 { return false }
        openFile(waitQueue.removeFirst(), engine: engine, autoplay: autoplay, audioLang: audioLang)
        return true
    }

    func closeNow(engine: PlaybackEngine) {
        if let t = titleID { onClose?(t, fileID, engine.currentTime, engine.duration) }
        sleepTimer.off(engine: engine)
        start?.cancel()
        isStarting = false
        generation += 1
        engine.close()
        ServerLoadWatchdog.shared.stop(engine: engine)
        playing = false
        titleID = nil
        fileID = nil
        storageLocationID = nil
        variant = nil
        offsetFile = nil
        isOffsetOnServer = nil
        offsetSendTask = nil
        subtitleStyle = SubtitleStyleValues()
        failedLocations = []
        locationChange = nil
        waitQueue = []
        securityScope?.stopAccessingSecurityScopedResource()
        securityScope = nil
    }

    func loadLocalFiles() {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let content = try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) else { return }
        let fm = FileManager.default
        localFiles = content.filter { url in
            ["mkv", "webm", "mka", "m2ts", "mts", "ts"].contains(url.pathExtension.lowercased())
                || fm.fileExists(atPath: url.appendingPathComponent("BDMV/index.bdmv").path)
                || fm.fileExists(atPath: url.appendingPathComponent("index.bdmv").path)
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

struct MainView: View {
    /// Changes with search, filter and criteria of the library (restore state)
    private var libraryKey: String {
        let l = ui.titleList, k = l.criteria
        return [l.search, l.filter.rawValue, k.genre ?? "", k.yearFrom.map(String.init) ?? "", k.yearTo.map(String.init) ?? "",
                k.sort ?? ""].joined(separator: "|")
    }

    private func rememberPlayback(_ t: String, _ name: String) {
        guard engine.state != .ended, engine.currentTime > 1, !StutterLog.off("restore") else { return }
        ui.restoration.rememberPlayback(.init(titleID: t, fileID: session.fileID, name: name, position: engine.currentTime,
                                                             duration: engine.duration > 0 ? engine.duration : nil))
    }

    private var topShelfWatchlist: [TopShelfWriter.Tile] {
        let m = ui.watchlist
        return m.visible.map { .init(titleID: $0, name: m.name($0), series: m.series($0)) }
    }

    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSession.self) private var session
    @Environment(AppUI.self) private var ui
    @Environment(AppSettings.self) private var settings
    @Environment(ControlHub.self) private var hub
    @Environment(ServerConnection.self) private var server
    @Environment(\.scenePhase) private var scenePhaseChanged
    #if os(iOS)
    @Environment(RemoteHandset.self) private var remote
    #endif

    var body: some View {
        @Bindable var o = ui
        GeometryReader { geo in
            Group {
                if session.playing {
                    PlaybackView()
                } else {
                    #if os(iOS)
                    // Not as a safe area inset: the search field at the bottom of the library does not move out of its way
                    VStack(spacing: 0) {
                        SelectionView()
                        RemoteBar()
                    }
                    #else
                    SelectionView()
                    #endif
                }
            }
            #if os(iOS)
            // Nothing on this device can be pressed or reached by VoiceOver behind the remote
            .disabled(remote.isOpen)
            .accessibilityHidden(remote.isOpen)
            #endif
            #if os(tvOS)
            // The remote belongs to the pairing code while it is shown
            .disabled(hub.pendingPairing != nil)
            #endif
            .onAppear { ui.size = geo.size; Speed.mark(.window) }
            .onChange(of: geo.size) { _, new in ui.size = new }
            #if !os(tvOS)
            // Help > Keyboard Shortcuts (Cmd-?); not next to the settings sheet on the same node
            .sheet(isPresented: $o.keyboardShortcutsShown) { KeyboardShortcutsView() }
            #endif
        }
        #if os(iOS)
        .onAppear { remote.mayAsk = { [weak session, weak ui] in session?.playing != true && ui?.settings != true && ui?.profile.cardOpen != true } }
        .onChange(of: session.playing || ui.settings || ui.profile.cardOpen) { _, busy in if !busy { remote.ask() } }
        .overlay { if remote.isOpen { RemoteCard().transition(.move(edge: .bottom)) } }
        .animation(.snappy, value: remote.isOpen)
        #endif
        .overlay {
            if let k = hub.pendingPairing { PairingHint(open: k) }
        }
        #if DEBUG || TESTMODE
        .overlay(alignment: .topLeading) { RemoteControlBadge() }
        #endif
        // Server gone: quiet bar over the library (Connection.swift); during playback the engine buffers
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                // Announced server restart: "Server restarting in n s", also over playback; meanwhile
                // it replaces the bar "Server unreachable" (the reason is known)
                if ui.restart.active, server.paired {
                    RestartBar(display: ui.restart, overVideo: session.playing)
                } else if ui.connection.separated, !session.playing, server.paired {
                    ConnectionBar(watchdog: ui.connection)
                }
                // Short notice, e.g. after a playback whose file is permanently gone (FileMotion.swift)
                if let m = ui.message, !session.playing { NoticeBar(text: m.text, identifier: m.identifier) }
            }
        }
        .animation(.default, value: ui.connection.separated)
        .animation(.default, value: ui.message)
        .animation(.default, value: ui.restart.active)
        // Pair, unpair, switch server: keep the event stream for the restart announcement in step
        .onChange(of: "\(server.entered?.address ?? "")|\(server.paired)") { _, _ in ui.restart.checkStream() }
        // Setup hint: step after pairing before the library, after that on every launch (while open)
        .setupCard(active: !ui.settings && !ui.profile.cardOpen)
        // With several profiles on the server: "Who's watching?" card at launch (before setup and restore)
        .profilePickerCard(active: !ui.settings && !session.playing)
        // Time rules of a child: account, natural end, goodbye (KidsTimeViews.swift)
        .kidsTime()
        // After a restart: last view, card "Continue watching …?" (after profile selection and setup card)
        .restoreCard(active: !ui.settings && ui.setup.map == nil && !session.playing
                                   && !ui.profile.cardOpen)
        // Profiles: load at launch and after every pairing or server switch; every switch reloads the lists
        .task(id: "\(server.entered?.address ?? "")|\(server.paired)") {
            let o = ui
            o.profile.afterSwitch = { [server] p in await o.profileChanged(p, server: server) }
            await o.profile.atStart(server)
        }
        .task(id: server.entered != nil) {
            guard server.entered != nil else { return TopShelfWriter.clear() }
            try? await Task.sleep(for: .milliseconds(600))
            ui.setup.showAtLaunch()
            let w = ui.restoration
            w.play = { [server, session, engine, settings] z in
                do {
                    try await LibraryPlayback.startPlaying(title: z.titleID, file: z.fileID, fromPoint: z.position, server: server, session: session,
                                                        engine: engine, settings: settings)
                } catch {
                    print("RESTORE \(z.titleID): \(error)")
                }
            }
            await w.atStart(ui) { [server, session, engine, ui] k in
                await ui.switchServer(k, server: server, session: session, engine: engine) != nil
            }
        }
        .onChange(of: ui.path) { _, new in ui.restoration.rememberPath(new) }
        // Remember search, filter and criteria of the library (search only after 1 s of quiet; the grid remembers the scroll position)
        .task(id: libraryKey) {
            ui.restoration.listChanged()
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            ui.restoration.rememberLibrary(ui.titleList)
        }
        // Remember the running playback from the server every 5 s (for the restart); closed or finished: forget
        .task(id: session.titleID) {
            session.header = nil
            guard let t = session.titleID else { return }
            let title = try? await server.title(t)
            if session.titleID == t { session.header = title.map(TitleView.header) }
            let name = title.map(TitleView.heading) ?? engine.title ?? t
            while !Task.isCancelled, session.titleID == t {
                rememberPlayback(t, name)
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .onChange(of: session.playing) { _, playing in if !playing { ui.restoration.rememberPlayback(nil) } }
        .onChange(of: scenePhaseChanged) { _, new in
            if new != .active, let t = session.titleID { rememberPlayback(t, ui.restoration.snapshot.playback?.name ?? t) }
            if new != .active { ui.restoration.rememberLibrary(ui.titleList) }
            ui.profile.used(active: new == .active)
        }
        #if os(macOS)
        // Prevent screensaver and sleep only during playback (pause releases)
        .onChange(of: engine.state == .playing, initial: true) { _, playing in MacEveryday.preventSleep(playing) }
        #endif
        // Playback log: one summary per film from the server, with stalls and their cause
        .task(id: session.playing ? session.titleID.map { [$0, session.fileID ?? ""] } : nil) {
            guard session.playing, let t = session.titleID else { return }
            await ui.performance.record(title: t, file: session.fileID, server: server, engine: engine, settings: settings)
        }
        // The path monitor needs a moment for its first answer; start it before anybody asks
        .onAppear { _ = DeviceStatus.shared }
        // What could not be handed in: once per launch and server
        .task(id: server.key) { await ui.performance.handIn(server) }
        // Diagnostics attachment for feedback: during playback one DIAGNOSE line per second into the ring buffer
        .task(id: engine.state == .playing) {
            guard engine.state == .playing else { return }
            await DiagnosticsLog.shared.startRecording(engine)
        }
        // A few seconds after the start of every playback: did the device really switch?
        .task(id: engine.state == .playing ? session.titleID ?? engine.title ?? "" : nil) {
            guard engine.state == .playing else { return }
            await ui.setup.checkPlayback()
        }
        // tvOS: rewrite Top Shelf "Continue Watching" after every load of the row
        .onChange(of: ui.continueWatching.visible) { _, new in
            TopShelfWriter.update(new, watchlist: topShelfWatchlist, poster: ui.poster, server: server)
        }
        // ... and after every change of the watchlist (second row)
        .onChange(of: ui.watchlist.visible) { _, _ in
            TopShelfWriter.update(ui.continueWatching.visible, watchlist: topShelfWatchlist, poster: ui.poster,
                                           server: server)
        }
        // Next episode: look for a candidate at the start of every playback
        .task(id: session.titleID) {
            let n = ui.nextEpisode
            n.play = { [server, session, engine, settings] f in
                do {
                    try await LibraryPlayback.startPlaying(title: f.id, file: nil, fromPoint: nil, server: server, session: session, engine: engine,
                                                        settings: settings)
                } catch {
                    print("NEXT_EPISODE \(f.id): \(error)")
                }
            }
            await n.determine(session.titleID, server: server, approval: ui.approval)
        }
        .onChange(of: engine.state) { old, new in
            if new == .ended { ui.restoration.rememberPlayback(nil) }
            if new == .ended, !session.next(engine: engine, autoplay: true, audioLang: settings.audioTrackLanguage) {
                // Not if the sleep timer is running or has just stopped: that is meant to be the end
                let sleepTimer = session.sleepTimer.active || session.sleepTimer.triggered.map { Date().timeIntervalSince($0) < 5 } == true
                ui.nextEpisode.onEnd(on: settings.nextEpisode && !ui.profile.isChild && session.titleID != nil && !sleepTimer)
            }
            if new == .playing || new == .loading { ui.nextEpisode.dismiss() }
            // Read error with a version from the server: continue at another storage location of the same file (move)
            if case .failed = new, session.titleID != nil {
                let position = engine.currentTime
                Task {
                    let switched = await LibraryPlayback.changeLocation(position: position, server: server, session: session,
                                                                          engine: engine, settings: settings)
                    // No other location, and it was a 404 after "File is being moved": permanent, back to the library
                    if !switched,
                       !(await FileMotionEnd.check(server: server, session: session, engine: engine, ui: ui)) {
                        // During or shortly after an announced server restart: after the return reopen by itself
                        // at the same position (Restart.swift)
                        await RestartBridge.check(server: server, session: session, engine: engine,
                                                            settings: settings, ui: ui)
                    }
                }
            }
        }
        #if os(tvOS)
        // On tvOS a sheet is a small window in the center; PIN and QR code need the whole screen.
        .fullScreenCover(isPresented: $o.settings) {
            SettingsView()
                .background(Color.black.ignoresSafeArea())
                .preferredColorScheme(.dark)
        }
        .fullScreenCover(item: $o.release) {
            ReleaseSheet(target: $0)
                .background(Color.black.ignoresSafeArea())
                .preferredColorScheme(.dark)
        }
        #else
        .sheet(isPresented: $o.settings) {
            SettingsView()
                #if os(macOS)
                .frame(minWidth: 640, minHeight: 560)
                #endif
        }
        .sheet(item: $o.release) { ReleaseSheet(target: $0) }
        #endif
    }
}
