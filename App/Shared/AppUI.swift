import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

/// UI state that the views previously held themselves (`@State`). It lives here so that
/// operation and control (get_view, navigate) share the same source.
@Observable @MainActor
final class AppUI {
    /// Settings ("API & MCP" and app) are open.
    var settings = false

    /// Library section (design Engine 51): home, movies, series, library, search. tvOS: tabs at the top (`TabView`),
    /// iPad/Mac: sidebar, iPhone: pills at the top. Movies, series and library are the grid with `titleList.filter`
    /// movies, series or all; the filter follows the section (and the control's `filter` sets the section).
    enum LibrarySection: String, CaseIterable, Identifiable {
        case start, movies, series, library, search
        var id: String { rawValue }
        var name: String {
            switch self {
            case .start: String(localized: "Start")
            case .movies: String(localized: "Movies")
            case .series: String(localized: "Shows")
            case .library: String(localized: "Collection")
            case .search: String(localized: "Search")
            }
        }
        var symbol: String {
            switch self {
            case .start: "house"
            case .movies: "film"
            case .series: "tv"
            case .library: "square.grid.3x3"
            case .search: "magnifyingglass"
            }
        }
        /// Grid filter in this section (home: the grid is not visible, the list stays unfiltered)
        var filter: TitleList.Filter {
            switch self {
            case .movies: .movies
            case .series: .series
            default: .all
            }
        }
        /// Section for the filter of the control or sidebar
        static func from(_ f: TitleList.Filter) -> LibrarySection {
            switch f {
            case .movies: .movies
            case .series: .series
            case .all: .library
            }
        }
        /// Section for the setting `app.home` (continue_watching counts as start)
        static func from(startPage: String) -> LibrarySection {
            switch startPage {
            case "movies": .movies
            case "series": .series
            case "library": .library
            case "search": .search        // only via launch argument (UI tests), the setting does not offer it
            default: .start
            }
        }
    }
    var range: LibrarySection = .start {
        didSet {
            if isSettingsTab { isSettingsTab = false }
            guard range != oldValue else { return }
            if titleList.filter != range.filter { titleList.filter = range.filter }
            // Genre, years, sorting and format belong to the section they were chosen in: they used to stay active
            // everywhere (a genre from Movies emptied the search and hid rows of the start page)
            sectionFilters[oldValue] = SectionFilter(criteria: titleList.criteria, format: titleList.formatFilter)
            let own = range == .start ? SectionFilter() : sectionFilters[range] ?? SectionFilter()
            if titleList.criteria != own.criteria { titleList.criteria = own.criteria }
            if titleList.formatFilter != own.format { titleList.formatFilter = own.format }
            titleList.isStartVisible = range == .start
            // Search belongs to the search section; going back in another section the grid shows everything again
            if oldValue == .search {
                sectionBeforeSearch = nil
                if !titleList.search.isEmpty { titleList.search = "" }
            }
            restoration.rememberLibrary(titleList, range: range)
        }
    }
    /// Section in which typing a search began (iPhone, iPad, Mac: the search field is there in every section)
    @ObservationIgnored private var sectionBeforeSearch: LibrarySection?

    /// Text typed into the search field. A search covers everything, as in the Search tab on the Apple TV: in Movies a show
    /// used to be "Nothing found", and a genre chosen before hid results. Emptying the field leads back.
    func typeSearch(_ text: String) {
        if !text.isEmpty, titleList.search.isEmpty, ![.start, .search].contains(range) {
            let before = range
            range = .search
            sectionBeforeSearch = before
        }
        titleList.search = text
        if text.isEmpty, let before = sectionBeforeSearch { range = before }
    }
    /// Filters of a library section while another one is shown
    private struct SectionFilter {
        var criteria = TitleList.Criteria()
        var format: TechBadges.Format?
    }
    @ObservationIgnored private var sectionFilters: [LibrarySection: SectionFilter] = [:]
    /// tvOS: the "Settings" tab is selected (`range` keeps the section shown before)
    var isSettingsTab = false
    /// "Recently added" (home page)
    let new = NewItemsList()
    /// Title in the home page header and its playback (set by StartPageView; for the control)
    @ObservationIgnored var startHeader: String?
    @ObservationIgnored var startPlayback: ((String) -> Void)?
    /// Overview of the keyboard shortcuts (macOS, iPad: Help > Keyboard Shortcuts, Cmd-?)
    var keyboardShortcutsShown = false
    /// File > Open File (Cmd-O): the picker shows the file dialog
    var openFile = false
    #if os(tvOS)
    private static let barAtStart = false
    #else
    private static let barAtStart = true
    #endif
    var controlsVisible = AppUI.barAtStart { didSet { if !controlsVisible, oldValue { barNumber += 1 } } }
    /// Identity of the bar, a new one each time it hides. A press while it fades out would otherwise revive the fading view,
    /// which does not start its focus again (tvOS: focus on the timeline instead of Play/Pause). Not when it comes back: at the
    /// end of the film it is already there, and the first arrow would lose its focus
    private(set) var barNumber = 0
    /// Input during playback (remote, tap, mouse, control `einblenden: bedienung`); each shows the
    /// control bar and restarts the hiding (PlaybackView, hide timer)
    private(set) var inputs = 0
    /// Whether the control bar is on screen: after an input, and always while the film stands (pause, end, error).
    /// tvOS: a film that is starting also stands (loading, buffering), but nobody asked for the bar
    func isBarVisible(_ engine: PlaybackEngine, _ session: AppSession) -> Bool {
        controlsVisible || engine.state != .playing && !isQuietStart(engine, session)
    }

    /// tvOS: a film is starting by itself and has not failed
    func isQuietStart(_ engine: PlaybackEngine, _ session: AppSession) -> Bool {
        #if os(tvOS)
        switch engine.state {
        case .playing, .failed: false
        case .ready, .paused: session.isStarting || engine.wantsPlay
        case .idle, .loading, .ended: session.isStarting
        }
        #else
        false
        #endif
    }

    /// When the control bar hides without further input; nil while it stays (pause, list open)
    var controlsHideAt: Date?
    @ObservationIgnored private var lastInput = Date.distantPast
    /// Seconds without input until hiding (Apple: a few seconds; tvOS a bit longer, the bar is further away)
    static let hideAfter: Double = {
        #if os(tvOS)
        5
        #else
        4
        #endif
    }()

    /// An input during playback: show the bar, reschedule hiding. Mouse movements come often; reschedule at most
    /// twice per second.
    /// Short hint over the picture after a key (volume, track), 1.5 s
    var keyHint: String?
    /// Jump that runs by itself, until the film goes on at its target (`JumpIndicator`)
    var jumpNote: JumpNote?
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    func showHint(_ text: String, duration: Double = 1.5) {
        keyHint = text
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.keyHint = nil
        }
    }

    func input(isFrequent: Bool = false) {
        let now = Date()
        if isFrequent, controlsVisible, now.timeIntervalSince(lastInput) < 0.5 { return }
        lastInput = now
        controlsVisible = true
        inputs &+= 1
    }
    var areTracksVisible = false
    /// Chapter list during playback (tvOS: swipe down; control: einblenden kapitel)
    var chaptersVisible = false
    /// The whole film as pictures, and the cell zoomed into
    var scenesVisible = false
    var sceneZoom: Int?
    @ObservationIgnored var sceneFocus = 0
    /// Sound panel (state, repair, audio tracks)
    var soundVisible = false
    /// The focus is in the sections of a chapter (Back leads to the chapter first)
    var inSections = false
    /// The panel was opened from the bar: closing leads back there, to its button
    @ObservationIgnored private var panelButton: String?
    /// Button of the bar that gets the focus when the bar appears; nil = Play/Pause
    @ObservationIgnored var barFocus: String?
    let soundRepair = SoundRepair()

    enum PlayerPanel { case chapters, scenes, sound }

    var isPanelOpen: Bool { chaptersVisible || scenesVisible || soundVisible }

    /// `button`: identifier of the bar's button it was opened with; nil from the film
    func openPanel(_ p: PlayerPanel, from button: String? = nil) {
        areTracksVisible = false
        chaptersVisible = p == .chapters
        scenesVisible = p == .scenes
        soundVisible = p == .sound
        sceneZoom = nil
        inSections = false
        panelButton = button
    }

    /// Back to where the panel was opened from
    func closePanel() {
        guard isPanelOpen else { return }
        chaptersVisible = false
        scenesVisible = false
        soundVisible = false
        sceneZoom = nil
        inSections = false
        barFocus = panelButton
        if panelButton != nil { input() } else { controlsVisible = false }
        panelButton = nil
    }

    /// One level up inside a panel, otherwise close it; false without a panel
    func panelBack() -> Bool {
        if scenesVisible, sceneZoom != nil { sceneZoom = nil; return true }
        if chaptersVisible, inSections { inSections = false; return true }
        guard isPanelOpen else { return false }
        closePanel()
        return true
    }

    func dismissPanels() {
        chaptersVisible = false; scenesVisible = false; soundVisible = false
        sceneZoom = nil; inSections = false; panelButton = nil; barFocus = nil
    }
    /// Text in the address field of the picker.
    var address = ""
    /// Most recently activated element (operation or control).
    var focus: String?
    /// Window or screen size in points.
    var size: CGSize = .zero

    /// Screens below the picker (NavigationStack).
    enum Target: Hashable {
        case server
        case library
        case series(String)
        case title(String)
    }

    var path: [Target] = [] {
        didSet {
            guard path != oldValue else { return }
            // What is stored of the title is there for the first picture already (a second pass builds the list again).
            // Not for a child: what the parents have blocked since then must not appear
            if case .title(let id)? = path.last, let storedFrom, !profile.isChild { titleState(id).showStored(storedFrom) }
            pathLog.append(PathWrite(time: Date(), from: pathWriter, caller: Thread.callStackReturnAddresses, old: oldValue.map(\.name), new: path.map(\.name)))
            if pathLog.count > 40 { pathLog.removeFirst(pathLog.count - 40) }
        }
    }

    /// Who last changed the path (diagnose `path_log`): "app" (operation, control,
    /// restoration) or "stack" (the NavigationStack writes its state back via the binding: Back
    /// with the Menu button or a swipe, but also the end of a transition). The last 40.
    struct PathWrite: Sendable {
        let time: Date
        let from: String
        /// Call stack; the names are looked up only when somebody asks (20 ms on the Apple TV, on every page change)
        let caller: [NSNumber]
        /// The nearest callers in the app (function names from the call stack), so the place is known
        var spot: [String] { AppUI.names(caller) }
        let old: [String]
        let new: [String]
    }
    @ObservationIgnored private(set) var pathLog: [PathWrite] = []
    @ObservationIgnored private var pathWriter = "app"

    /// Binding for the NavigationStack: like `$ui.path`, except the log records that the stack wrote.
    var stackPath: Binding<[Target]> {
        Binding { self.path } set: { new in self.setPathFromStack(new) }
    }

    /// Up to three callers above the setter, shortened to the name
    private nonisolated static func names(_ stack: [NSNumber]) -> [String] {
        var addresses = stack.map { UnsafeMutableRawPointer(bitPattern: $0.uintValue) }
        guard let symbols = backtrace_symbols(&addresses, Int32(addresses.count)) else { return [] }
        defer { free(symbols) }
        return (0..<addresses.count).compactMap { symbols[$0].map { String(cString: $0) } }.dropFirst(1).compactMap { z -> String? in
            let t = z.split(separator: " ", omittingEmptySubsequences: true)
            guard t.count > 3 else { return nil }
            let name = t[3...].joined(separator: " ").components(separatedBy: " + ").first ?? ""
            // Leave out accesses to `path` itself (setter, modify): what we look for is who calls them
            if name.contains("11UiC4path") || name.contains("11UiC5_path") { return nil }
            if name.contains("ObservationRegistrar") || name.contains("withMutation") { return nil }
            return String(name.prefix(110))
        }.prefix(3).map { $0 }
    }

    func setPathFromStack(_ new: [Target]) {
        pathWriter = "stack"
        path = new
        pathWriter = "app"
    }

    /// Detail page of a title over the library (control `navigate` title_id, task list)
    func showTitle(_ id: String) {
        guard path.last != .title(id) else { return }
        if path.first != .library { path = [.library] }
        // Other titles gone, keep a series only if the title is one of its episodes
        path.removeAll { z in
            switch z {
            case .title: return true
            case .series(let k): return titleList.series(k)?.episodes.contains { $0.id == id } != true
            default: return false
            }
        }
        path.append(.title(id))
    }
    /// Highlighted element (navigate select), without activating it.
    var selection: String?
    /// Control `navigate scroll`: scroll the library grid evenly (measuring large catalogs)
    var scrollJob: CatalogLoad.ScrollJob?
    /// Focus the control wants to set; the views take it over into their @FocusState.
    var focusTarget: String?
    /// tvOS: the app sets the initial focus (first tile or Play) only once after launch. Otherwise, when paging through the
    /// tab bar the focus did not stay in the bar but jumped into the content on the first visit of each tab.
    @ObservationIgnored var initialFocusAssigned = false
    /// Jump "Check matching" at the control's request: title and sequence number (each request a new value)
    var matchingJump: MatchingJump?
    struct MatchingJump: Equatable { let title: String; let number: Int }
    /// Title list of the library (search, pages).
    let titleList = TitleList()
    /// Age rating: hides titles above the limit in all lists (AgeRating.swift)
    let approval: AgeRating
    /// Setup hints (match content, HDR output), Setup.swift
    let setup = Setup()
    /// Watchlist of the device account on the server (Watchlist.swift)
    let watchlist = WatchlistModel()
    /// At the end of an episode: card "Next episode in 10 s"
    let nextEpisode = NextEpisode()
    /// State across an app restart (path, interrupted playback)
    let restoration = Restoration()
    /// Profiles on the server, card "Who's watching?" (Profiles.swift)
    let profile: ProfilesModel
    /// Server tasks: card "Convert DVD" and task list (Transcoding.swift)
    let jobs = TaskStore()
    /// Overview, converter settings and "queue all DVDs" (Settings > Tasks)
    let converter = TranscoderStore()
    /// Recognized subtitles per file for the detail page (TextRecognition.swift)
    let recognized = RecognizedStore()
    /// Settings > Tasks open
    var tasksOpen = false
    /// Settings > Kids open (KidsViews.swift)
    var kidsOpen = false
    /// "For Kids" of a film or show open
    var release: ReleaseTarget?
    /// Settings > Not playable (`GET /title?available=false`, Availability.swift); `open` shows the page
    let unplayable = UnplayableStore()
    /// Settings > Read again (`GET /titles?damaged=true`, Damaged.swift)
    let damaged = DamagedStore()
    /// Settings > Performance: check, results and playback log (Performance.swift)
    let performance = PerformanceStore()
    /// Settings > Server status: version, load, backup, sources (ServerPage.swift); `open` shows the page
    let serverPage = ServerPageStore()
    /// Server gone and back: state, probes, bar (Connection.swift)
    let connection = ConnectionWatchdog()
    /// File in motion (503 file_moving): state for the hint during playback and the control (FileMotion.swift)
    let fileMotion = FileMotionDisplay()
    /// Server restart announcement: hint "Server restarting in n s", bridging (Restart.swift)
    let restart = RestartDisplay()
    /// Short notice over the library (`NoticeBar`), disappears by itself after a few seconds
    struct BarNotice: Equatable {
        var text: String
        var identifier: String
    }
    private(set) var message: BarNotice?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    func showNotice(_ text: String, identifier: String, seconds: Double = 12) {
        message = BarNotice(text: text, identifier: identifier)
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }
    /// Server picker (ServerChoice.swift): status lights of the paired servers, removal; `open` shows the page in the settings
    let serverPicker = ServerPickerStore()
    /// Deep link to another paired server while playback is running: ask first (server picker stage B)
    var linkConfirmation: LinkConfirmation?
    /// Invitation from a link, waiting for "Connect" (Invitations.swift)
    var invitation: InvitationInput?
    /// The page the link came with, for passing it on
    var invitationPage: String?
    /// QR code on this screen that takes an invitation from an iPhone
    var receiving: String?
    /// Invitation just made on this device; link and code are on the screen
    var invited: NewInvitation?
    /// Something on the screen lets others in: no picture of it for the control interface
    var isSecretShown: Bool { receiving != nil || invited != nil || isPassingOn || isInvitationTyped }
    /// "Set Up an Apple TV" or the share sheet is open
    var isPassingOn = false
    /// The invitation field is not empty
    var isInvitationTyped = false
    /// The invitation is being redeemed
    var isRedeeming = false
    /// The app's progress reporter (pending states per server, preview on removal)
    @ObservationIgnored weak var progress: ProgressReporter?

    init(profile: ProfilesModel = ProfilesModel(), approval: AgeRating = AgeRating()) {
        self.profile = profile
        self.approval = approval
        titleList.approval = approval
        continueWatching.approval = approval
        watchlist.approval = approval
        new.approval = approval
        titleList.formatOf = { [unowned self] t in self.format(t) }
        titleList.matchesFormat = { [unowned self] t, f in self.hasFormat(t, f) }
    }
    /// "Continue Watching" row (GET /progress).
    let continueWatching = ContinueWatchingList()
    /// Episode titles and descriptions (GET /titles/{id}, only for opened series).
    let episodeTexts = EpisodeTexts()
    /// Posters of the titles (GET /titles/{id}/images/poster).
    let poster = PosterCache()
    /// Background images (GET /titles/{id}/images/backdrop): detail page and end of playback
    let backdrop = PosterCache(kind: .backdrop)
    /// Background in card size (Continue Watching row)
    let cards = PosterCache(kind: .map)
    /// Wordmarks (image type `logo`): home and detail page, only if `Title.images.logo` names them
    let logos = PosterCache(kind: .logo)
    /// Images of the candidates in the matching (`candidates[].image`, via the server), cached like posters
    let candidateImages = PosterCache(kind: .candidate)
    /// The server's review list (matching in the detail page).
    let reviewList = ChecklistStore()
    /// Apply matching changes collectively (Matching.swift)
    @ObservationIgnored let matchingFollowUp = MatchingFollowUp()
    /// tvOS: first-launch guide (find server or straight to the library) has run.
    var firstLaunchGuided = false
    /// Opened titles, per ID (the view and the control read the same state).
    private(set) var titleStates: [String: TitleState] = [:]

    /// After merging: rebuild the states of the titles involved; if the detail page of a title that went away
    /// was on top, it then shows the one that remains
    func titlesMerged(remains: String, removed: [String]) {
        for id in removed { titleStates[id] = nil }
        if case .title(let id)? = path.last, removed.contains(id) { path[path.count - 1] = .title(remains) }
    }

    /// After loading the profiles and after every switch: remember the profile's limit; if it is a different profile than the
    /// one the lists are loaded for, clear everything and reload (titles, Continue Watching, watchlist; Top Shelf
    /// rewrites itself afterwards). After a switch an open detail page goes back to the library.
    /// At launch (no switch yet; the remembered profile just does not match the one the server keeps for this device)
    /// it stays and fetches its title fresh: it was opened in this launch
    /// (restoration, link, control), and the sync comes with lower priority, so afterwards. Previously it threw it
    /// out (docs/offen.md 1s; that was the finding "path stays on the library" from 1q (7)).
    func profileChanged(_ p: Profile?, server: ServerConnection) async {
        approval.profileChanged(limit: p?.fsk, name: p?.name, unrated: p?.showWithoutFsk == true, child: p?.child == true)
        TopShelfWriter.profileName = profile.hasSeveral ? p?.name : nil
        // The lists stay, but the limit of this device lost its sets just now: whoever arrives last at launch (profile or sets)
        // must not leave the library empty
        guard titleList.profile != p?.id else { await approval.loadIfNeeded(server); return }
        // Without a remembered profile (first launch with profiles): the lists come from the server already for the active profile
        // of this device, only the cache gets the key with profile from now on. Reload only if a
        // different profile was remembered (cache and lists then belonged to it) or it was switched.
        let isFirstTime = titleList.profile == nil
        titleList.profile = p?.id
        if isFirstTime, profile.change == 0 { await approval.loadIfNeeded(server); return }
        titleList.empty()
        new.empty()
        continueWatching.empty()
        watchlist.empty()
        let switched = profile.change > 0
        // A child starts with the films, not where the parents left off
        if switched, p?.child == true {
            range = .start
            isSettingsTab = false
            kidsOpen = false
            if server.paired { path = [.library] }
        }
        // Open detail pages (only at launch): their state stays so the page does not go empty, and reloads below
        let open: [String] = switched ? [] : path.compactMap { if case .title(let id) = $0 { id } else { nil } }
        titleStates = titleStates.filter { open.contains($0.key) }
        if switched, path.contains(where: { if case .title = $0 { true } else { false } }) || path.count > 1 {
            path = server.paired ? [.library] : path
        }
        if switched { restoration.rememberPlayback(nil) }
        guard server.paired else { return }
        await titleList.loadIfNeeded(server)
        await continueWatching.load(server, list: titleList)
        await watchlist.load(server, list: titleList)
        for id in open {
            guard let st = titleStates[id] else { continue }
            st.stale()
            await st.loadIfNeeded(server)
        }
    }

    /// Already opened titles (without creating a new state)
    var openTitleStates: [String: TitleState] { titleStates }

    /// Format class of a list title, as far as known: from the loaded title (technical data of the versions), otherwise DVD from
    /// the list's `conversion`; never guessed
    func format(_ t: TitleSummary) -> TechBadges.Format? {
        if let title = titleStates[t.id]?.title { return TechBadges.format(title) }
        return TechBadges.format(t)
    }

    /// Formats for the library chips: DVD if the list names DVD titles; 4K UHD and Blu-ray only if the app
    /// knows the technical data of all movies in the list (the server's list does not name it)
    func knownFormats() -> Set<TechBadges.Format> {
        var r = Set<TechBadges.Format>(), allKnown = true, serverProvided = false
        for e in titleList.isGrouped {
            // Only what the section shows (no 4K chip in Shows because of a movie)
            switch (e, titleList.filter) {
            case (.title, .series), (.series, .movies): continue
            default: break
            }
            guard case .title(let t) = e else {
                // Shows: only what the server names for an episode; without the field they change nothing
                if case .series(let s) = e, let fs = s.sampleEpisodes.lazy.compactMap({ TechBadges.formats($0) }).first {
                    r.formUnion(fs)
                    serverProvided = true
                }
                continue
            }
            // Server with format field (task 68): all formats of the versions count
            if let fs = TechBadges.formats(t) { r.formUnion(fs); serverProvided = true; continue }
            if let f = format(t) { r.insert(f) } else { allKnown = false }
        }
        // If the server names the field, it is missing only for titles without video: those are no reason to drop chips
        return allKnown || serverProvided ? r : r.intersection([.dvd])
    }

    /// Does the title match the format chip? With format field: has a version in this format; otherwise the best known
    func hasFormat(_ t: TitleSummary, _ f: TechBadges.Format) -> Bool {
        if let fs = TechBadges.formats(t) { return fs.contains(f) }
        if let title = titleStates[t.id]?.title { return title.variants.contains { TechBadges.format($0) == f } }
        return format(t) == f
    }

    /// Chips to offer: the known formats, and always the active one (otherwise it could not be switched off)
    func formatChips() -> [TechBadges.Format] {
        var r = knownFormats()
        if let f = titleList.formatFilter { r.insert(f) }
        return r.sorted().reversed()
    }

    /// The focus rests on a tile: fetch what its detail page needs. Passing by costs nothing, a remote press repeats faster.
    func dwell(on focus: String, _ server: ServerConnection) {
        dwelling?.cancel()
        let parts = focus.split(separator: ":").map(String.init)
        guard ["title", "new", "continue_watching", "watchlist"].contains(parts.first), let id = parts.last, parts.count == 2 else { return }
        dwelling = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, server.paired, path == [.library] else { return }
            let s = titleState(id)
            await s.loadHeader(server)
            guard !Task.isCancelled, let t = s.title, t.images?.backdrop != nil else { return }
            // The header of the start page stays in memory, however many tiles are looked at
            if let h = startHeader { backdrop.touch(h) }
            backdrop.request(id, server)
        }
    }
    /// Server whose stored titles `path` shows at once
    @ObservationIgnored private weak var storedFrom: ServerConnection?
    @ObservationIgnored private var dwelling: Task<Void, Never>?

    func titleState(_ id: String) -> TitleState {
        if let s = titleStates[id] { return s }
        let s = TitleState(id: id, short: titleList.items.first { $0.id == id }, profile: titleList.profile)
        titleStates[id] = s
        return s
    }

    /// First launch (after the launch arguments): without a paired server straight to "Find Server" (Bonjour, address, code),
    /// otherwise straight to the library. The picker (address, files) stays reachable via Back or the sidebar.
    func firstLaunch(server: ServerConnection, session: AppSession, startPage: String = "continue_watching") {
        storedFrom = server
        guard !firstLaunchGuided else { return }
        firstLaunchGuided = true
        guard path.isEmpty, !session.playing, !settings else {
            // No core at launch (directly into playback: link, Top Shelf, -title): the lower-priority queries do not wait
            // 6 s for it, only for the playback start (startup sequence, Engine 21)
            StartupSequence.markCoreReady()
            return
        }
        if server.paired {
            // Cache of the last chosen profile (if it no longer matches, profilGewechselt reloads)
            if titleList.profile == nil { titleList.profile = profile.last(server) }
            path = [.library]
            Speed.mark(.library)
            range = restoration.sectionAtLaunch ?? LibrarySection.from(startPage: startPage)
            titleList.filter = range.filter
            // Not only when the view appears (without window, control): load list and Continue Watching right away
            // The core first (catalog and Continue Watching), then the rest staggered (StartupSequence.swift)
            // What is stored shows with the first picture
            showStoredHome(server)
            Task {
                await loadHome(server)
                StartupSequence.markCoreReady()
            }
        } else {
            StartupSequence.markCoreReady()
            path = [.server]
            server.startSearch()
        }
    }

    /// Start page as it last was: header, Continue Watching, recently added (the catalog reads its own state in `load`)
    /// Not for a child: what the parents have blocked since then must not appear on the start page, not even briefly.
    private func showStoredHome(_ server: ServerConnection) {
        guard !profile.isChild else { return }
        continueWatching.showStored(server, list: titleList)
        new.showStored(server, profile: titleList.profile)
        for id in StartPageView.headerCandidates(self) { titleState(id).showStored(server) }
    }

    /// Lists of the start page from the server: the newest titles next to the catalog, Continue Watching after it (it needs the
    /// catalog's titles). Launch and view call this at the same time; the lists share their requests.
    func loadHome(_ server: ServerConnection) async {
        let newest = Task { await new.loadIfStale(server, profile: titleList.profile) }
        await titleList.loadIfNeeded(server)
        await continueWatching.loadIfStale(server, list: titleList)
        await newest.value
    }

    /// Launched while the keychain was locked, now the pairing is there: from "Find Server" to the library, as at launch
    func pairingRead(server: ServerConnection, session: AppSession, startPage: String) {
        guard firstLaunchGuided, path.isEmpty || path == [.server], !session.playing, !settings else { return }
        path = []
        firstLaunchGuided = false
        firstLaunch(server: server, session: session, startPage: startPage)
    }

    /// The server is back (ConnectionWatchdog): fetch fresh what came from the cache. Catalog without search
    /// and filter, Continue Watching, watchlist and the detail page open on top; one query each, staggered as at launch.
    func serverBack(_ server: ServerConnection) async {
        guard server.paired else { return }
        titleList.markCatalogStale()
        if titleList.search.isEmpty, !titleList.criteria.active { await titleList.load(server, new: true) }
        await continueWatching.load(server, list: titleList)
        try? await Task.sleep(for: StartupSequence.distance)
        await watchlist.load(server, list: titleList)
        if case .title(let id)? = path.last, let s = titleStates[id], s.fromCache || s.title == nil {
            try? await Task.sleep(for: StartupSequence.distance)
            await s.reload(server)
        }
        // Other detail pages from the cache fetch fresh the next time they are opened
        for (_, s) in titleStates where s.fromCache { s.stale() }
    }

    /// Switched to another paired server (server picker, stage A): clear the library, go to the home page, load
    /// fresh as after a return. Close the settings; the task list etc. belongs to the old server.
    func serverChanged(_ server: ServerConnection) async {
        clearLibrary()
        path = [.library]
        settings = false
        tasksOpen = false
        unplayable.open = false
        damaged.open = false
        serverPage.open = false
        serverPicker.open = false
        connection.serverChanged()
        await serverBack(server)
        // What is still pending for this server after a switch (outage before): report it afterwards
        await progress?.reportLater(server)
    }

    /// "Switch" on the Server screen or `server_umschalten`: a running playback ends (`ProgressReporter` still reports its
    /// last state to the old server), then switch and load
    @discardableResult
    func switchServer(_ identifier: String, server: ServerConnection, session: AppSession, engine: PlaybackEngine) async -> ServerConnection.Registered? {
        guard !profile.isChild else { return nil }
        if session.playing { session.closeNow(engine: engine) }
        do {
            let e = try server.switchOver(address: identifier)
            serverPicker.message = nil
            await serverChanged(server)
            return e
        } catch {
            serverPicker.message = ErrorText.display(error)
            return nil
        }
    }

    /// Remove after confirmation on screen: the active server gives way to the next one (library reloads) or
    /// the app is left without a server (find server)
    func removeServer(_ identifier: String, server: ServerConnection, session: AppSession, engine: PlaybackEngine) async {
        let active = server.pairedEntry(identifier)?.key == server.key
        if active, session.playing { session.closeNow(engine: engine) }
        do {
            let name = server.pairedEntry(identifier)?.name ?? identifier
            let new = try server.removeItem(identifier)
            serverPicker.message = String(localized: "\(name) removed.")
            guard active else { return }
            if new != nil {
                await serverChanged(server)
            } else {
                clearLibrary()
                connection.serverChanged()
                settings = false
                serverPicker.open = false
                path = [.server]
                server.startSearch()
            }
        } catch {
            serverPicker.message = ErrorText.display(error)
        }
    }

    /// "Pair another server …": to the search; the current one stays paired (it is parked while connecting)
    func addServer(_ server: ServerConnection) {
        settings = false
        serverPicker.open = false
        path = [.server]
        server.startSearch()
    }

    #if os(macOS)
    /// Command-F: back to the library, cursor into its search field
    func find() {
        settings = false
        if path != [.library] { path = [.library] }
        Task { @MainActor in
            // The library's toolbar needs a moment after a detail page
            for _ in 0..<20 {
                if MacEveryday.beginSearch() { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    #endif

    /// Server forgotten or newly paired: clear the library.
    func clearLibrary() {
        path.removeAll { $0 != .server }
        // Genres belong to a server; after switching from the Settings tab the library comes to the front
        sectionFilters = [:]
        isSettingsTab = false
        titleList.empty()
        new.empty()
        continueWatching.empty()
        watchlist.empty()
        poster.empty()
        backdrop.empty()
        logos.empty()
        cards.empty()
        candidateImages.empty()
        performance.empty()
        reviewList.empty()
        episodeTexts.empty()
        unplayable.empty()
        damaged.empty()
        serverPage.empty()
        Availability.forget()
        titleStates = [:]
    }
}

/// App settings (without those of the control, which `ControlHub` holds).
@Observable @MainActor
final class AppSettings {
    private let defaults: UserDefaults

    /// Play immediately after opening.
    var autoplay: Bool { didSet { defaults.set(autoplay, forKey: "app.autoplay") } }
    /// At the end of an episode, start the next one of the same season after 10 s (card with Cancel).
    var nextEpisode: Bool { didSet { defaults.set(nextEpisode, forKey: "app.next_episode") } }
    /// Feedback & Support: diagnostics as a second message to the ticket (DiagnosticsAttachment.swift)
    var feedbackDiagnostics: Bool { didSet { defaults.set(feedbackDiagnostics, forKey: "app.feedback_diagnostics") } }
    /// Seconds for the small skip buttons and the arrow keys.
    var skipStep: Int { didSet { defaults.set(skipStep, forKey: "app.seek_step") } }
    /// Preferred audio language (ISO 639-2/B like the server's tracks, e.g. "ger"); empty = system language (`audioTrackLanguage`).
    var audioLang: String { didSet { defaults.set(audioLang, forKey: "app.audio_language") } }
    /// Preferred subtitle language (ISO 639-2/B); empty = no subtitles (the engine shows forced ones anyway);
    /// "system" = in the system language if the audio has a different language.
    var subtitleLanguage: String { didSet { defaults.set(subtitleLanguage, forKey: "app.subtitle_language") } }
    /// What the library shows at launch: continue_watching (everything, the Continue Watching row on top), movies, series.
    var startPage: String { didSet { defaults.set(startPage, forKey: "app.home") } }
    /// Diagnostics: show the engine's numbers during playback and write them to the log (like the launch argument -diagnose).
    var diagnosis: Bool { didSet { defaults.set(diagnosis, forKey: "app.diagnose"); hud = diagnosis } }
    /// Comparison path spike AC-3: decode AC-3/E-AC-3 in the engine and send LPCM to the renderer (applies from the next
    /// open). Only for listening comparison on the device; visible with Diagnostics, also via launch argument `-audio-pcm`.
    var decodeAudioInApp: Bool {
        didSet { defaults.set(decodeAudioInApp, forKey: "app.audio_pcm"); AC3PCM.active = decodeAudioInApp }
    }
    /// Match frame rate (default on): display at a multiple of the content rate (MatchFrameRate.swift)
    var matchFrameRate: Bool {
        didSet {
            defaults.set(matchFrameRate, forKey: MatchFrameRate.key)
            MatchFrameRate.shared.settingChanged()
        }
    }
    /// Mac: in full screen switch the display mode to a multiple (default on, MatchFrameRate.swift)
    var switchDisplay: Bool {
        didSet {
            defaults.set(switchDisplay, forKey: MatchFrameRate.displaySwitchKey)
            MatchFrameRate.shared.settingChanged()
        }
    }
    /// Diagnostics overlay (HUD) during playback. Follows the Diagnostics switch; control (set_diagnostics_overlay),
    /// tvOS gesture (long press Play/Pause) and `-hud` switch it only for this launch, without the setting.
    var hud = false
    /// Playback log: a summary of every playback goes to the server, with stalls and their cause (Performance.swift). On by default.
    var playbackLog: Bool { didSet { defaults.set(playbackLog, forKey: "app.playback_log") } }
    /// Show playback measurements (task Engine 52; Settings > Diagnostics, launch argument -messwerte)
    var measuredValues: Bool { didSet { defaults.set(measuredValues, forKey: "app.metrics") } }

    static let systemSubtitleSetting = "system"
    static let startPages = ["continue_watching", "start", "movies", "series", "library"]

    /// Audio language for track selection and negotiation: the configured one, otherwise the first system language, as
    /// ISO 639-2/B ("ger", "eng"). Empty only if the system names no usable language.
    var audioTrackLanguage: String { audioLang.isEmpty ? Self.systemLanguage() : audioLang }

    /// First preferred system language as ISO 639-2/B ("de-AT" -> "ger", "en-US" -> "eng").
    static func systemLanguage(_ preferred: [String] = Locale.preferredLanguages) -> String {
        preferred.lazy.compactMap(LanguageCode.normalize).first { !LanguageCode.special.contains($0) } ?? ""
    }
    /// Motion smoothing: automatic (default, the app chooses), off, lowLatency, highQuality (expert choice under
    /// Diagnostics). Until engine session 19 it was a switch with default off; the state from back then no longer applies
    /// (version 2 of the key), so every device starts with the automatic mode.
    var smoothing: String { didSet { defaults.set(smoothing, forKey: "app.smoothing") } }
    /// Appearance of subtitles (app.subtitle_*); fields not set follow Apple's subtitle setting
    var subtitleStyle: SubtitleStyleValues { didSet { subtitleStyle.save(defaults) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // bool(forKey:) also understands "NO" from the launch argument -app.autoplay NO (as? Bool does not)
        autoplay = defaults.object(forKey: "app.autoplay") == nil ? true : defaults.bool(forKey: "app.autoplay")
        skipStep = defaults.object(forKey: "app.seek_step") as? Int ?? 10
        // bool(forKey:): also "NO"/"0" as launch argument (-app.next_episode NO)
        nextEpisode = defaults.object(forKey: "app.next_episode") == nil ? true : defaults.bool(forKey: "app.next_episode")
        feedbackDiagnostics = defaults.object(forKey: "app.feedback_diagnostics") == nil ? true : defaults.bool(forKey: "app.feedback_diagnostics")
        // Earlier states had ISO 639-2/T ("deu"): converted to 639-2/B ("ger") on loading
        audioLang = (defaults.string(forKey: "app.audio_language")).flatMap(LanguageCode.normalize) ?? ""
        let u = defaults.string(forKey: "app.subtitle_language") ?? ""
        subtitleLanguage = u == Self.systemSubtitleSetting ? u : LanguageCode.normalize(u) ?? ""
        startPage = defaults.string(forKey: "app.home").flatMap { (Self.startPages + ["search"]).contains($0) ? $0 : nil } ?? "continue_watching"  // suche only via launch argument (UI tests)
        diagnosis = defaults.bool(forKey: "app.diagnose")
        playbackLog = defaults.object(forKey: "app.playback_log") == nil ? true : defaults.bool(forKey: "app.playback_log")
        measuredValues = defaults.bool(forKey: "app.metrics") || ProcessInfo.processInfo.arguments.contains("-metrics")
        let pcm = defaults.bool(forKey: "app.audio_pcm") || ProcessInfo.processInfo.arguments.contains("-audio-pcm")
        decodeAudioInApp = pcm
        AC3PCM.active = pcm
        if defaults.integer(forKey: "app.smoothing.version") < 2 {
            defaults.removeObject(forKey: "app.smoothing")
            defaults.set(2, forKey: "app.smoothing.version")
        }
        smoothing = defaults.string(forKey: "app.smoothing").flatMap { SmoothingPreference(rawValue: $0)?.rawValue } ?? "automatic"
        matchFrameRate = defaults.object(forKey: MatchFrameRate.key) == nil ? true : defaults.bool(forKey: MatchFrameRate.key)
        switchDisplay = MatchFrameRate.isSwitchingAllowed
        subtitleStyle = SubtitleStyleValues.off(defaults)
        hud = diagnosis || ProcessInfo.processInfo.arguments.contains("-hud")
    }
}
