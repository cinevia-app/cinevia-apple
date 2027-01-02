import CineviaProtocol
import SwiftUI

// State restoration: tvOS evicts apps from memory, and so does iOS. The app writes its state (path of the views,
// current playback with position) to the catalog cache (Caches/Catalog/state.json): on every path change, every 5 s
// during playback and when moving to the background. On the next launch (server paired, after a setup card) it reopens
// the last view; if playback was interrupted (app terminated, not closed by the user, from 5 s and before 95 %), it
// shows the card "Resume at 1:23:45?" with Resume (focus) and Library. Older than 14 days: nothing. Launch argument
// -restore on|off; without the argument off when the app starts with test arguments (-server,
// -control-port, -title).
// Since Engine 29 also the library itself (docs/offen.md 1g): search, filter (All/Movies/Series), genre, years,
// sorting and the scroll position as the ID of the topmost visible tile of the grid (tvOS: the tile with the focus).
// Written on every change (search after 1 s of quiet), the scroll position when scrolling ends; set at launch before
// the list loads, the grid then scrolls to the tile (tvOS: focus there).

@Observable @MainActor
final class Restoration {
    struct Status: Codable, Equatable {
        var path: [String] = []
        var playback: PlaybackRecord?
        var saved = Date()
        /// Key of the server that path and playback belong to (server choice: IDs are only valid there); older states
        /// without a server apply to the registered one
        var server: String?
        /// Search, filter and scroll position of the library (from Engine 29; older states without)
        var library: MediaLibrary?

        struct MediaLibrary: Codable, Equatable {
            var search = ""
            /// `TitleList.Filter`: all, movies, series
            var filter = "all"
            var genre: String?
            var yearFrom: Int?
            var yearTo: Int?
            var sort: String?
            /// Topmost visible tile of the grid (iOS, Mac) or the one with the focus (tvOS), e.g. `title:tit-2005`; nil = top
            var up: String?
            /// `AppUI.LibrarySection` (Engine 51): start, filme, serien, bibliothek, suche; missing in states up to build 12
            var range: String?

            var empty: Bool { self == MediaLibrary() || self == MediaLibrary(range: "start") }
        }

        struct PlaybackRecord: Codable, Equatable {
            var titleID: String
            var fileID: String?
            var name: String
            var position: Double
            var duration: Double?
        }
    }

    static let maxAge: TimeInterval = 14 * 86_400

    /// Card "Resume at …?" (after a restart with interrupted playback)
    private(set) var map: Status.PlaybackRecord?
    /// Path restored at launch (for get_view and tests)
    private(set) var restoredText: [String]?
    /// Switched to this server at launch because the state belonged to it (stage B)
    private(set) var switchedMode: String?
    /// What was written last
    private(set) var snapshot = Status()
    /// Library restored at launch (for diagnose and tests)
    private(set) var restoredLibrary: Status.MediaLibrary?
    /// Tile the grid should scroll to after launch (until it is there or gives up)
    var scrollTarget: String?
    /// Result of scrolling after launch: "gerollt <id> …", "fokus <id> …" (compared by tests and scripts), "not found" (diagnose)
    private(set) var scrollResult: String?
    /// Topmost visible tile now (reported by the grid; not observed, scrolling recomputes nothing)
    @ObservationIgnored var visibleTop: String?
    /// Counter of list changes (search, filter, criteria; immediately, not only after the quiet period for remembering)
    /// and its value at the start of the current scroll: a scroll end that began before the last change belongs to the
    /// old list and is not remembered (tvOS flaky test `testSearchAndFilter`, docs/offen.md 1o (6))
    @ObservationIgnored private(set) var listChanges = 0
    @ObservationIgnored var scrollStartListChange: Int?
    /// Visible tiles of the grid (onScrollTargetVisibilityChange), evaluated only when scrolling ends
    @ObservationIgnored var visibleTiles: Set<String> = []
    let automatic: Bool
    @ObservationIgnored private var done = false
    @ObservationIgnored var play: ((Status.PlaybackRecord) async -> Void)?
    @ObservationIgnored private let file: URL
    nonisolated private static let writer = DispatchQueue(label: "app.restore", qos: .utility)

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        file = base.appending(path: "Catalog").appending(path: "state.json")
        switch LaunchArguments.value("-restore") {
        case "on"?: automatic = true
        case "off"?: automatic = false
        default:
            automatic = !LaunchArguments.isControlInTest && LaunchArguments.value("-server") == nil && LaunchArguments.value("-title") == nil
        }
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Status.self, from: d) { snapshot = s }
    }

    // MARK: Writing

    func rememberPath(_ path: [AppUI.Target]) {
        guard done || !automatic else { return } // do not overwrite before restoring
        snapshot.path = path.map(\.name)
        writeFile()
    }

    func rememberPlayback(_ w: Status.PlaybackRecord?) {
        guard done || !automatic else { return }
        snapshot.playback = w
        writeFile()
    }

    /// Last reported library area (`AppUI.range`)
    @ObservationIgnored private var lastArea: AppUI.LibrarySection?

    /// Search, filter and criteria of the list (change) or the scroll position (scrolling ended, `up`)
    func rememberLibrary(_ l: TitleList, up: String?? = nil, range: AppUI.LibrarySection? = nil) {
        if let range { lastArea = range }
        guard done || !automatic else { return }
        var m = snapshot.library ?? Status.MediaLibrary()
        let before = m
        m.search = l.search
        m.filter = l.filter.rawValue
        m.range = lastArea?.rawValue
        m.genre = l.criteria.genre
        m.yearFrom = l.criteria.yearFrom
        m.yearTo = l.criteria.yearTo
        m.sort = l.criteria.sort
        let otherList = (m.search, m.filter, m.genre, m.yearFrom, m.yearTo, m.sort)
            != (before.search, before.filter, before.genre, before.yearFrom, before.yearTo, before.sort)
        if otherList {
            // Different list: it starts at the top, the old tile no longer applies. Even if the grid is just reporting
            // a scroll end (oben set): that may still belong to the old list (scrolling only ends after the change,
            // tvOS keeps the focus on a tile that is also in the new list); the next scroll end remembers the
            // position in the new list.
            m.up = nil
        } else if let up {
            m.up = up
        }
        guard m != snapshot.library else { return }
        snapshot.library = m
        writeFile()
    }

    func listChanged() { listChanges += 1 }

    /// Scroll phase of the grid: true if the scroll end may be remembered (no list change since scrolling began)
    func scrollPhase(_ isScrolling: Bool, before: Bool) -> Bool {
        if isScrolling {
            if !before { scrollStartListChange = listChanges }
            return false
        }
        defer { scrollStartListChange = nil }
        if let b = scrollStartListChange, b != listChanges {
            LaunchArguments.log("RESTORE scroll end discarded (began before the list change)")
            return false
        }
        return true
    }

    func scrollingDone(_ result: String) {
        scrollTarget = nil
        scrollResult = result
            LaunchArguments.log("RESTORE scroll position \(result)")
    }

    private func writeFile() {
        snapshot.saved = Date()
        snapshot.server = ServerKey.active
        // Encode and write off the main thread (every 5 s during playback; run AL), in order
        let s = snapshot, target = file
        Self.writer.async {
            StutterLog.shared.work("restore") {
                guard let d = try? JSONEncoder().encode(s) else { return }
                try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? d.write(to: target, options: .atomic)
            }
        }
    }

    // MARK: Launch

    /// Section `atStart` will restore, known before the first picture: otherwise the start page was built first and the section after it
    var sectionAtLaunch: AppUI.LibrarySection? {
        guard !done, automatic, Date().timeIntervalSince(snapshot.saved) < Self.maxAge, snapshot.server == nil || snapshot.server == ServerKey.active,
              let m = snapshot.library, !m.empty else { return nil }
        return m.range.flatMap(AppUI.LibrarySection.init(rawValue:))
    }

    /// At launch: restore the path and, with interrupted playback, show the card. Once per launch.
    /// If the state belongs to another paired server (server choice), `switchOver` switches there first (stage B; no
    /// playback runs at launch, so without asking); if it is no longer paired, the registered one stays without
    /// restoration.
    func atStart(_ ui: AppUI, switchOver: ((String) async -> Bool)? = nil) async {
        guard !done else { return }
        done = true
        guard automatic, Date().timeIntervalSince(snapshot.saved) < Self.maxAge else { return }
        let watchlisted = snapshot
        if let s = watchlisted.server, let a = ServerKey.active, s != a {
            let hasSomething = watchlisted.playback.map(Self.wasInterrupted) == true
                || watchlisted.path.contains { $0.hasPrefix("title:") || $0.hasPrefix("series:") }
            guard hasSomething else { return }
            guard let switchOver, await switchOver(s) else {
                LaunchArguments.log("RESTORE not done: state belongs to \(s), registered is \(a)")
                return
            }
            switchedMode = s
            LaunchArguments.log("RESTORE switches to \(s) (registered was \(a))")
        }
        snapshot.path = watchlisted.path
        snapshot.playback = watchlisted.playback
        snapshot.library = watchlisted.library
        // Library before the path: the list then loads right away with search and criteria (one request, not two)
        if let m = watchlisted.library, !m.empty {
            let l = ui.titleList
            l.search = m.search
            l.filter = TitleList.Filter(rawValue: m.filter) ?? .all
            // Area (from Engine 51); older states: movies/series from the filter, otherwise the grid if it had been scrolled
            ui.range = m.range.flatMap(AppUI.LibrarySection.init(rawValue:))
                ?? (l.filter != .all ? .from(l.filter) : (m.up != nil || !m.search.isEmpty || l.criteria.active) ? .library : .start)
            l.criteria = TitleList.Criteria(genre: m.genre, yearFrom: m.yearFrom, yearTo: m.yearTo, sort: m.sort)
            scrollTarget = m.up
            restoredLibrary = m
            LaunchArguments.log("RESTORE library search \"\(m.search)\" filter \(m.filter) genre \(m.genre ?? "-") years "
                               + "\(m.yearFrom.map(String.init) ?? "-")-\(m.yearTo.map(String.init) ?? "-") sortierung \(m.sort ?? "-") oben \(m.up ?? "-")")
        }
        let targets = watchlisted.path.compactMap(Self.target)
        if !targets.isEmpty, ui.path.isEmpty || ui.path == [.library] {
            ui.path = targets.first == .library ? targets : [.library] + targets.filter { $0 != .server }
            restoredText = ui.path.map(\.name)
            LaunchArguments.log("RESTORE path \(restoredText ?? [])")
        }
        if let w = watchlisted.playback, Self.wasInterrupted(w) {
            map = w
            LaunchArguments.log("RESTORE card \(w.titleID) at \(Int(w.position)) s")
        }
    }

    /// In the middle: from 5 s and before 95 % of the duration (there a title counts as watched)
    nonisolated static func wasInterrupted(_ w: Status.PlaybackRecord) -> Bool {
        w.position >= 5 && (w.duration.map { w.position < $0 * 0.95 } ?? true)
    }

    nonisolated static func target(_ name: String) -> AppUI.Target? {
        switch name {
        case "library": return .library
        case "server": return .server
        default:
            if name.hasPrefix("title:") { return .title(String(name.dropFirst(6))) }
            if name.hasPrefix("series:") { return .series(String(name.dropFirst(7))) }
            return nil
        }
    }

    func resume() async {
        guard let w = map else { return }
        map = nil
        await play?(w)
    }

    func goToLibrary(_ ui: AppUI) {
        map = nil
        snapshot.playback = nil
        writeFile()
        if ui.path.first != .library { ui.path = [.library] }
    }

    func json() -> JSONValue {
        var o: [String: JSONValue] = ["automatic": .bool(automatic), "saved_path": .list(snapshot.path.map { .text($0) }),
                                     "restored": restoredText.map { .list($0.map { .text($0) }) } ?? .null]
        o["saved_playback"] = snapshot.playback.map(Self.json) ?? .null
        o["server"] = snapshot.server.map { .text($0) } ?? .null
        o["switched"] = switchedMode.map { .text($0) } ?? .null
        o["card"] = map.map(Self.json) ?? .null
        o["saved_library"] = snapshot.library.map(Self.json) ?? .null
        o["library_restored"] = restoredLibrary.map(Self.json) ?? .null
        o["roll_target"] = scrollTarget.map { .text($0) } ?? .null
        o["roll_result"] = scrollResult.map { .text($0) } ?? .null
        o["visible_top"] = visibleTop.map { .text($0) } ?? .null
        o["visible_tiles"] = .whole(visibleTiles.count)
        return .object(o)
    }

    nonisolated static func json(_ m: Status.MediaLibrary) -> JSONValue {
        ["search": .text(m.search), "filter": .text(m.filter), "genre": m.genre.map { .text($0) } ?? .null,
         "year_from": m.yearFrom.map { .whole($0) } ?? .null, "year_to": m.yearTo.map { .whole($0) } ?? .null,
         "sort": m.sort.map { .text($0) } ?? .null, "top": m.up.map { .text($0) } ?? .null]
    }

    nonisolated static func json(_ w: Status.PlaybackRecord) -> JSONValue {
        var o: [String: JSONValue] = ["title_id": .text(w.titleID), "name": .text(w.name), "position": .number((w.position * 10).rounded() / 10),
                                     "time": .text(TimeFormat.text(w.position))]
        if let d = w.fileID { o["file_id"] = .text(d) }
        if let d = w.duration { o["duration"] = .number((d * 10).rounded() / 10) }
        return .object(o)
    }
}

/// Card after the restart: "Resume at 1:23:45?" with poster, Resume (focus) and Library.
struct RestoreCard: View {
    @Environment(AppUI.self) private var ui
    let playback: Restoration.Status.PlaybackRecord
    @FocusState private var focus: String?

    var body: some View {
        let w = ui.restoration
        VStack(spacing: 28) {
            PosterImage(titleID: playback.titleID, name: playback.name)
                .frame(width: 220)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            Text("Resume at \(TimeFormat.text(playback.position))?")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .identifier("restore_question")
            Text(playback.name).foregroundStyle(.secondaryText).multilineTextAlignment(.center)
            VStack(spacing: 16) {
                Button { Task { await w.resume() } } label: { Label("Resume", systemImage: "play.fill").frame(minWidth: 320) }
                    .focused($focus, equals: "resume")
                    .identifier("restore_resume")
                Button { w.goToLibrary(ui) } label: { Text("Library").frame(minWidth: 320) }
                    .focused($focus, equals: "library")
                    .identifier("restore_library")
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .identifier("restore")
        .defaultFocus($focus, "resume")
        .onAppear { focus = "resume" }
        #if os(tvOS)
        .onExitCommand { w.goToLibrary(ui) }
        #endif
    }
}

private struct ShowRestore: ViewModifier {
    @Environment(AppUI.self) private var ui
    let active: Bool

    func body(content: Content) -> some View {
        let w = ui.restoration
        let open = Binding(get: { active && w.map != nil }, set: { if !$0, w.map != nil { w.goToLibrary(ui) } })
        #if os(macOS)
        content.sheet(isPresented: open) { map.frame(minWidth: 560, minHeight: 520) }
        #else
        content.fullScreenCover(isPresented: open) { map }
        #endif
    }

    @ViewBuilder private var map: some View {
        if let k = ui.restoration.map { RestoreCard(playback: k) }
    }
}

extension View {
    func restoreCard(active: Bool) -> some View { modifier(ShowRestore(active: active)) }
}
