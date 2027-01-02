import CineviaEngine
import CineviaProtocol
import CineviaControl
import SwiftUI

// Start page of the library (design docs/ui-design/Main.dc.html, task Engine 51 item 3): at the top the newest
// title with background, eyebrow, logo or title, meta line, badges, short text, Play and Details; below that
// the rows Continue Watching (landscape with progress), Recently added (posters), Watchlist, Movies, Shows.
// Identifiers: `start_abspielen`, `start_details`, `continueWatching:<title>`, `new:<title>` or `new:series:<key>`,
// `watchlist:<title>`, `title:<id>`, `series:<key>`, `start_all_movies`, `start_all_series`.

// MARK: - State

/// "Recently added": `GET /title?sort=-added&limit=40`, episodes grouped into their series. A separate
/// small query next to the catalog (which knows no date added).
@Observable @MainActor
final class NewItemsList {
    enum Entry: Identifiable, Equatable {
        case title(TitleSummary)
        /// Episodes of a series: key, name, newest episode (for the poster)
        case series(key: String, name: String, episode: TitleSummary)

        var id: String {
            switch self {
            case .title(let t): "new:\(t.id)"
            case .series(let k, _, _): "new:series:\(k)"
            }
        }
        var name: String {
            switch self {
            case .title(let t): t.title
            case .series(_, let n, _): n
            }
        }
        /// Title whose header (background, logo, technical details) the start page shows
        var titleID: String {
            switch self {
            case .title(let t): t.id
            case .series(_, _, let f): f.id
            }
        }
        var short: TitleSummary {
            switch self {
            case .title(let t): t
            case .series(_, _, let f): f
            }
        }
    }

    private(set) var items: [Entry] = []
    private(set) var loaded = false
    private(set) var message: String?
    /// Servers without sorting by date (older ones): the row stays hidden
    private(set) var notSupported = false
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored var approval: AgeRating?

    /// Entries without those hidden by the age rating
    var visible: [Entry] { approval.map { f in items.filter { f.visible($0.titleID) } } ?? items }

    static let limit = 40

    func empty() {
        running?.cancel()
        running = nil
        items = []
        loaded = false
        message = nil
        notSupported = false
        loadedAt = nil
    }

    /// Load if never loaded or loaded more than `freshS` ago
    func loadIfStale(_ server: ServerConnection, profile: String? = nil, freshS: TimeInterval = 120) async {
        if let a = loadedAt, Date().timeIntervalSince(a) < freshS { return }
        await load(server, profile: profile)
    }

    /// The row as the server last named it, right away at launch; `load` then replaces it
    func showStored(_ server: ServerConnection, profile: String?) {
        guard items.isEmpty, !loaded, let d = ResponseDisk.forValue(server, profile: profile)?.readFile([TitleSummary].self, Self.stored) else { return }
        items = Self.summarize(d)
    }
    private static let stored = "recently-added"

    func load(_ server: ServerConnection, profile: String? = nil) async {
        if let l = running { await l.value; return }
        let t = Task { @MainActor in
            do {
                let s = try await server.titlePage(search: "", after: nil, limit: Self.limit,
                                                    criteria: TitleList.Criteria(sort: "-added"))
                // Emptied meanwhile (other profile, other server): this answer is no longer wanted
                guard !Task.isCancelled else { return }
                let new = Self.summarize(s.items)
                if self.items != new { self.items = new }
                ResponseDisk.forValue(server, profile: profile)?.writeFile(s.items, Self.stored)
                self.message = nil
                self.loadedAt = Date()
            } catch let f as ControlError where f.status == 400 {
                // Older servers without sorting: show nothing instead of a row in the wrong order
                self.notSupported = true
                self.loadedAt = Date()
            } catch {
                guard !Task.isCancelled else { return }
                // Server gone, the stored row is shown: the bar says so (ConnectionWatchdog)
                self.message = (error as? ControlError)?.isConnectionError == true && !self.items.isEmpty ? nil : ErrorText.display(error)
            }
            self.loaded = true
        }
        running = t
        await t.value
        if running == t { running = nil }
    }

    /// Episodes of a series into one entry (at the position of the newest); extras dropped
    nonisolated static func summarize(_ list: [TitleSummary]) -> [Entry] {
        var r: [Entry] = [], series = Set<String>()
        for t in list where t.kind != .extra {
            if let s = t.series {
                let k = Series.key(s)
                guard series.insert(k).inserted else { continue }
                r.append(.series(key: k, name: s.title, episode: t))
            } else {
                r.append(.title(t))
            }
        }
        return r
    }
}

// MARK: - View

struct StartPageView: View {
    /// Section on screen (tvOS keeps visited ones)
    var active = true
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSession.self) private var session
    @Environment(AppSettings.self) private var settings
    @FocusState private var focus: String?

    /// Title in the header: the newest with a background image among the first four, otherwise the newest. Without the
    /// "Recently added" list (older server): the first entry of Continue Watching, otherwise the catalog's first movie.
    private var headerID: String? {
        let candidates = Self.headerCandidates(ui)
        let withImage = candidates.first { ui.titleState($0).title?.images?.backdrop != nil }
        return withImage ?? candidates.first
    }

    static func headerCandidates(_ o: AppUI) -> [String] {
        // Not reachable titles cannot be played: only if there is nothing else
        var playable = o.new.visible.filter(\.short.available)
        // A child with something left today: the newest that still fits
        if let t = today(o) {
            let fit = playable.filter { KidsTime.fits(cost: $0.short.series == nil ? 2 : 1, runtime: $0.short.runtime ?? $0.short.runtimeExpected, t) }
            if !fit.isEmpty { playable = fit }
        }
        let new = (playable.isEmpty ? o.new.visible : playable).prefix(4).map(\.titleID)
        if !new.isEmpty { return Array(new) }
        if let w = o.continueWatching.visible.first { return [w.titleID] }
        for e in o.titleList.visible { if case .title(let t) = e { return [t.id] } }
        return []
    }

    /// What the page shows, for `Kept`
    private var state: Int {
        let l = ui.titleList, w = ui.continueWatching, m = ui.watchlist
        var h = Hasher()
        h.combine(headerID)
        for e in w.visible { h.combine(e.titleID); h.combine(e.name); h.combine(e.subLine); h.combine(e.fraction) }
        for e in ui.new.visible { h.combine(e.id); h.combine(e.titleID); h.combine(e.name) }
        if m.available { for id in m.visible { h.combine(id); h.combine(m.name(id)) } }
        for e in l.visible { h.combine(e.id) }
        h.combine(l.groupedRevision); h.combine(l.loading); h.combine(l.loadedFor); h.combine(l.queryKey); h.combine(ui.new.loaded)
        h.combine(l.message); h.combine(w.message); h.combine(w.actionError)
        return h.finalize()
    }

    var body: some View {
        let l = ui.titleList, w = ui.continueWatching, m = ui.watchlist
        ScrollViewReader { scroll in
            Kept(section: .start, state: { state }) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: Self.rowSpacing) {
                    if let id = headerID {
                        StartHeader(titleID: id, focus: $focus, play: { play(id) }, details: { openItem("title:\(id)") })
                            .id("header")
                    } else {
                        emptyHeader(l)
                    }
                    VStack(alignment: .leading, spacing: Self.rowSpacing) {
                        if let mld = l.message ?? w.message ?? w.actionError {
                            Text(mld).foregroundStyle(Color.warningText).padding(.horizontal, Mass.rand)
                        }
                        if !w.visible.isEmpty {
                            Row(title: String(localized: "Continue Watching")) {
                                ForEach(w.visible) { e in
                                    LandscapeCard(titleID: e.titleID, name: e.name, rest: e.subLine, fraction: e.fraction,
                                              posterID: e.titleID, identifier: "continue_watching:\(e.titleID)", focus: $focus) {
                                        openItem("continue_watching:\(e.titleID)")
                                    }
                                    .equatable()
                                    .contextMenu { WatchedMenu(titleID: e.titleID, entry: e) }
                                }
                            }
                        }
                        let fitting = Self.today(ui)
                        // A child with something left today: what fits comes first, the rest under "Another Time"
                        if let t = fitting, !l.criteria.active, l.search.isEmpty {
                            let all = l.approval.map { f in f.active ? l.isGrouped.filter { f.visible($0) } : l.isGrouped } ?? l.isGrouped
                            let fit = all.filter { Self.fits($0, t) }, later = all.filter { !Self.fits($0, t) }
                            if !fit.isEmpty { catalogRow(String(localized: "Fits Today"), Array(fit.prefix(Self.rowLimit)), all: "start_all_fit", range: .library) }
                            if !later.isEmpty { catalogRow(String(localized: "Another Time"), Array(later.prefix(Self.rowLimit)), all: "start_all_later", range: .library) }
                        }
                        let new = ui.new.visible
                        if !new.isEmpty, fitting == nil {
                            Row(title: String(localized: "Recently added"), distance: Self.posterSpacing) {
                                ForEach(new) { e in
                                    Tile(titleID: PosterCache.identifier(e.short), name: e.name, year: e.short.year, subLine: nil, fraction: nil,
                                           width: Mass.posterWidth, identifier: e.id, fallback: e.short.series.map(Series.key),
                                           format: TechBadges.format(e.short), withoutText: true, focus: $focus) { openItem(e.id) }
                                        .equatable()
                                }
                            }
                        }
                        if m.available, !m.visible.isEmpty {
                            Row(title: String(localized: "Watchlist"), distance: Self.posterSpacing) {
                                ForEach(m.visible, id: \.self) { id in
                                    Tile(titleID: id, name: m.name(id), year: m.year(id), subLine: m.year(id).map(String.init), fraction: nil,
                                           width: Mass.posterWidth, identifier: "watchlist:\(id)", fallback: m.series(id), focus: $focus) {
                                        openItem("watchlist:\(id)")
                                    }
                                    .equatable()
                                }
                            }
                        }
                        // Movies and shows of the catalog (unfiltered): the first 30 each, followed by "All" into the section
                        if fitting == nil, !l.criteria.active, l.search.isEmpty {
                            let all = l.approval.map { f in f.active ? l.isGrouped.filter { f.visible($0) } : l.isGrouped } ?? l.isGrouped
                            let movies = all.lazy.filter { if case .title = $0 { true } else { false } }.prefix(Self.rowLimit)
                            let series = all.lazy.filter { if case .series = $0 { true } else { false } }.prefix(Self.rowLimit)
                            if !movies.isEmpty { catalogRow(String(localized: "Movies"), Array(movies), all: "start_all_movies", range: .movies) }
                            if !series.isEmpty { catalogRow(String(localized: "Shows"), Array(series), all: "start_all_series", range: .series) }
                        }
                        if l.loading, l.isGrouped.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                    }
                    // The rows sit in the lower gradient of the header image (design: image 800 high, Continue Watching
                    // from 680); the header is as tall as its content, the image fades out below the rows
                }
                .padding(.bottom, Self.down)
            }
            .scrollClipDisabled()
            }
            #if os(tvOS)
            // Focus back at the top (Play): scroll all the way up so the header is fully visible
            .onChange(of: focus) { _, f in if f == "start_play" || f == "start_details" { withAnimation { scroll.scrollTo("header", anchor: .top) } } }
            #endif
        }
        .uiBackground()
        .ignoresSafeArea(edges: Self.edgeToEdge)
        .task(id: active) {
            guard active else { return }
            await ui.loadHome(server)
            await StartupSequence.deferred("watchlist")
            await m.loadIfStale(server, list: l)
        }
        .task(id: Self.headerCandidates(ui)) {
            // Load the candidates' headers (background, logo, technical details), at most two at a time
            let states = Self.headerCandidates(ui).map { ui.titleState($0) }
            for s in states { s.showStored(server) }
            await withTaskGroup(of: Void.self) { g in for s in states { g.addTask { await s.loadHeader(server) } } }
        }
        // For control: which title is in the header and how "Play" starts it
        .onChange(of: headerID, initial: true) { _, k in
            ui.startHeader = k
            ui.startPlayback = { play($0) }
        }
        #if os(tvOS)
        // First focus on Play, otherwise the first card (tvOS otherwise puts it into the tab bar)
        .task(id: headerID) {
            guard active, ui.focusTarget == nil, !ui.initialFocusAssigned else { return }
            try? await Task.sleep(for: .milliseconds(200))
            if focus == nil, let z = headerID != nil ? "start_play" : w.visible.first.map({ "continue_watching:\($0.titleID)" }) {
                focus = z
                // Only with the header does the initial focus count as assigned (before that, Play still moves in)
                if headerID != nil { ui.initialFocusAssigned = true }
            }
        }
        // Default when tvOS looks for a focus itself (after a setup card, when returning to the tab):
        // otherwise it would land in the tab bar (SetupTests)
        .defaultFocus($focus, headerID != nil ? "start_play" : w.visible.first.map { "continue_watching:\($0.titleID)" },
                      priority: .userInitiated)
        #endif
        .focusSync($focus, active: active)
    }

    @ViewBuilder private func catalogRow(_ title: String, _ items: [LibraryEntry], all: String, range: AppUI.LibrarySection) -> some View {
        Row(title: title, distance: Self.posterSpacing) {
            ForEach(items) { e in
                switch e {
                case .title(let t):
                    Tile(titleID: PosterCache.identifier(t), name: t.title, year: t.year, subLine: t.year.map(String.init), fraction: nil,
                           width: Mass.posterWidth, identifier: e.id, isDimmed: !t.available, fallback: t.series.map(Series.key),
                           format: TechBadges.format(t), focus: $focus) { openItem(e.id) }
                        .equatable()
                case .series(let s):
                    Tile(titleID: s.posterTitleID, name: s.title, year: nil, subLine: s.subLine, fraction: nil,
                           width: Mass.posterWidth, identifier: e.id, batch: true, focus: $focus) { openItem(e.id) }
                        .equatable()
                }
            }
            Button { ui.range = range } label: {
                VStack(spacing: 10) {
                    Image(systemName: "square.grid.3x3").font(AppFont.row)
                    Text("All").font(AppFont.posterTitle)
                }
                .foregroundStyle(Palette.text)
                .frame(width: Mass.posterWidth, height: Mass.posterWidth * 1.5)
                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(PosterButtonStyle())
            .focused($focus, equals: all)
            .identifier(all)
            .accessibilityLabel(String(localized: "All \(title)"))
        }
    }

    @ViewBuilder private func emptyHeader(_ l: TitleList) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if l.loading || !ui.new.loaded {
                ProgressView()
            } else if l.isGrouped.isEmpty, l.loadedFor != nil {
                Text("No titles.").font(AppFont.row).foregroundStyle(Palette.beside)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Mass.headerHeight * 0.4, alignment: .leading)
        .padding(.horizontal, Mass.rand)
        .padding(.top, Self.up)
    }

    private func openItem(_ identifier: String) {
        ui.selection = identifier
        var k = identifier
        if k.hasPrefix("new:") { k.removeFirst(4) }
        let parts = k.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else {
            ui.path.append(.title(k))
            return
        }
        switch parts[0] {
        case "series": ui.path.append(.series(parts[1]))
        default: ui.path.append(.title(parts[1]))
        }
    }

    /// Play in the header: the first playable version (like the detail page: the one with progress first), from the
    /// saved position
    private func play(_ id: String) {
        let s = ui.titleState(id)
        Task {
            await s.loadIfNeeded(server)
            await s.refreshStatus(server)
            guard let f = s.variants.first(where: { Playability($0.tech).variant }) ?? s.variants.first else {
                openItem("title:\(id)")
                return
            }
            await TitleView.startPlaying(s, f, fromPoint: s.resumePosition(f.id), server: server, session: session, engine: engine,
                                      settings: settings, ui: ui)
            // If it did not work (not available, must be converted first, error): the detail page says why
            if !session.playing, !session.isStarting, ui.profile.kids.time.screen == nil { openItem("title:\(id)") }
        }
    }

    /// The day of a child while something is left of it
    private static func today(_ o: AppUI) -> ChildToday? {
        o.profile.kids.time.today.flatMap { $0.limited && $0.reason == nil ? $0 : nil }
    }

    private static func fits(_ e: LibraryEntry, _ t: ChildToday) -> Bool {
        switch e {
        case let .title(x): KidsTime.fits(cost: x.series == nil ? 2 : 1, runtime: x.runtime ?? x.runtimeExpected, t)
        case let .series(s): KidsTime.fits(cost: 1, runtime: s.sampleEpisodes.lazy.compactMap { $0.runtime ?? $0.runtimeExpected }.first, t)
        }
    }

    static let rowLimit = 30
    #if os(tvOS)
    static let rowSpacing: CGFloat = 40
    static let posterSpacing: CGFloat = 30
    static let overlap: CGFloat = 150
    static let up: CGFloat = 140
    static let down: CGFloat = 80
    static let edgeToEdge: Edge.Set = .all
    #elseif os(macOS)
    static let rowSpacing: CGFloat = 26
    static let posterSpacing: CGFloat = 18
    static let overlap: CGFloat = 90
    static let up: CGFloat = 40
    static let down: CGFloat = 40
    static let edgeToEdge: Edge.Set = []
    #else
    static let rowSpacing: CGFloat = 22
    static let posterSpacing: CGFloat = 12
    static let overlap: CGFloat = 70
    static let up: CGFloat = 20
    static let down: CGFloat = 30
    static let edgeToEdge: Edge.Set = []
    #endif
}

/// Header of the start page: background, eyebrow, wordmark, meta, badges, short text, Play and Details
private struct StartHeader: View {
    @Environment(AppUI.self) private var ui
    let titleID: String
    let focus: FocusState<String?>.Binding
    let play: () -> Void
    let details: () -> Void

    var body: some View {
        let st = ui.titleState(titleID)
        let t = st.title
        let name = t.map { $0.identity.series?.title ?? $0.identity.title } ?? st.short?.title ?? ui.new.visible.first { $0.titleID == titleID }?.name ?? ""
        VStack(alignment: .leading, spacing: Self.distance) {
                if let t = ui.profile.kids.time.today, t.limited || t.evening || t.togetherUntil != nil {
                    Label(KidsTimeText.left(t), systemImage: t.reason == nil ? "sun.max.fill" : "moon.stars.fill")
                        .font(AppFont.row).foregroundStyle(Palette.text)
                        .identifier("kids_today")
                }
                Text("New in the Library")
                    .font(AppFont.eyebrow).tracking(Self.letterSpacing).textCase(.uppercase)
                    .foregroundStyle(Palette.text.opacity(0.7))
                    .identifier("start_eyebrow")
                TitleWordmark(titleID: titleID, name: name, hasLogo: t?.images?.logo != nil, typeface: AppFont.headerTitle)
                if let t {
                    MetaRow(title: t, withDirector: true)
                    BadgeRow(texts: TechBadges.forTitle(t))
                    if let short = Self.shortText(t) {
                        Text(short).font(AppFont.shortText).foregroundStyle(Palette.beside).lineSpacing(Self.lineGap)
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                            .identifier("start_short_text")
                    }
                }
                HStack(spacing: 18) {
                    Button(action: play) { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(AppButtonStyle(kind: .white))
                        .focused(focus, equals: "start_play")
                        .identifier("start_play")
                    Button("Details", action: details)
                        .buttonStyle(AppButtonStyle(kind: .glass))
                        .focused(focus, equals: "start_details")
                        .identifier("start_details")
                }
                .padding(.top, 10)
                #if os(tvOS)
                .focusSection()
                #endif
            }
        .onChange(of: "\(titleID)|\(t != nil)", initial: true) { Speed.header(titleID, loaded: t != nil) }
        .frame(maxWidth: Mass.headerWidth, alignment: .leading)
        .padding(.horizontal, Mass.rand)
        .padding(.top, StartPageView.up)
        .padding(.bottom, Self.down)
        .frame(maxWidth: .infinity, minHeight: Mass.headerHeight - StartPageView.overlap, alignment: .topLeading)
        .background(alignment: .top) {
            BackgroundLayer(titleID: titleID, hasBackground: t?.images?.backdrop != nil,
                             posterID: t?.images?.poster.flatMap(PosterCache.series(off:)) ?? titleID, kind: .start)
                .frame(height: max(Mass.headerHeight, 0))
                // The image runs under the navigation bar (iPad/iPhone/Mac), the text stays below it
                .ignoresSafeArea(edges: .top)
        }
    }

    /// Short text: plot (TMDB), otherwise the short description (Wikidata)
    static func shortText(_ t: Title) -> String? {
        let m = t.metadata
        return [m?.episodeDescription, m?.content, m?.description].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    #if os(tvOS)
    static let down: CGFloat = 10
    static let distance: CGFloat = 18
    static let letterSpacing: CGFloat = 3
    static let lineGap: CGFloat = 10
    #else
    static let down: CGFloat = 6
    static let distance: CGFloat = 10
    static let letterSpacing: CGFloat = 1.5
    static let lineGap: CGFloat = 4
    #endif
}

/// Meta line: year · running time · genres · FSK (age rating from the metadata) · director (only on the start page).
/// Identifier `meta:header` as before.
struct MetaRow: View {
    let title: Title
    var withDirector = false

    var body: some View {
        let parts = Self.parts(title, withDirector: withDirector)
        let fsk = title.metadata?.fsk
        if !parts.isEmpty || fsk != nil {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                if !parts.isEmpty {
                    Text(parts.joined(separator: "  ·  "))
                        .font(AppFont.meta).foregroundStyle(Palette.beside)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .identifier("meta:header")
                }
                // Age rating as a colored badge (existing logic, identifier `meta:fsk`)
                if let fsk { FSKBadge(level: fsk) }
            }
        }
    }

    static func parts(_ t: Title, withDirector: Bool) -> [String] {
        let m = t.metadata
        var r = [MetadataRows.year(t).map(String.init), MetadataRows.runtime(t).map { TimeFormat.duration($0) }].compactMap { $0 }
        if let s = t.identity.series { r.append(Series.short(s)) }
        if let g = m?.genres, !g.isEmpty { r.append(g.prefix(3).joined(separator: ", ")) }
        if withDirector, let director = m?.director, !director.isEmpty { r.append(director.prefix(2).joined(separator: ", ")) }
        return r
    }
}

#if os(iOS)
/// iPhone: sections as pills at the top (design: navigation as pills; active pill white 92 % with dark text).
/// Identifiers `range:<name>`.
struct SectionPills: View {
    @Environment(AppUI.self) private var ui

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AppUI.LibrarySection.allCases.filter { $0 != .search }) { b in
                    let on = ui.range == b
                    // Padding and minimum height 44 pt inside the button: hit area (audit)
                    Button { ui.range = b } label: {
                        Text(b.name)
                            .font(on ? AppFont.chip : AppFont.f(21, mac: 13, ios: .subheadline, .medium))
                            .foregroundStyle(on ? Palette.surface : Palette.beside)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(on ? Palette.pill : Color.clear).padding(.vertical, 5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .identifier("range:\(b.rawValue)")
                }
            }
            .padding(.horizontal, Mass.rand)
            .padding(.vertical, 8)
        }
        .background(Palette.reason.opacity(0.85))
        .environment(\.colorScheme, .dark)
    }
}
#endif
