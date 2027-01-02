import CineviaEngine
import CineviaProtocol
import CineviaControl
import SwiftUI

// Library in the UI. The state (path, list, title, selection, focus) lives in `AppUI`,
// so that the UI and the control (get_view, navigate) share the same source. Every
// operable element has an ID as in `AppFacade.viewNode()`.

// MARK: - State

/// Titles from the server, with search and loading more via the cursor.
@Observable @MainActor
final class TitleList {
    enum Filter: String, CaseIterable, Identifiable {
        case all, movies, series
        var id: String { rawValue }
        var name: String {
            switch self {
            case .all: String(localized: "All")
            case .movies: String(localized: "Movies")
            case .series: String(localized: "Shows")
            }
        }
    }

    /// Server filters: genre, years, sorting (`GET /title?genre=&year_from=&year_to=&sort=`)
    struct Criteria: Hashable {
        /// Wikidata Q-ID from `GET /genres` (or a name)
        var genre: String?
        var yearFrom: Int?
        var yearTo: Int?
        /// `name`, `year`, `added`, `runtime`, descending with a leading `-`; nil = catalog order
        var sort: String?

        static let sortOrders = ["name", "year", "-year", "added", "-added", "runtime", "-runtime"]

        /// Without genre or years and with name order, the library shows the catalog (movies and shows grouped)
        var active: Bool { genre != nil || yearFrom != nil || yearTo != nil || (sort != nil && sort != "name") }

        static func sortOrderName(_ s: String?) -> String {
            switch s {
            case "year": String(localized: "Year, oldest first")
            case "-year": String(localized: "Year, newest first")
            case "added": String(localized: "Added, oldest first")
            case "-added": String(localized: "Recently added")
            case "runtime": String(localized: "Runtime, shortest first")
            case "-runtime": String(localized: "Runtime, longest first")
            default: String(localized: "Name")
            }
        }

        /// Decades for the picker; `nil` = all years
        static let decades: [Int] = [2020, 2010, 2000, 1990, 1980, 1970]

        var yearRangeName: String {
            switch (yearFrom, yearTo) {
            case (nil, nil): return String(localized: "All Years")
            case (let v?, let b?) where b == v + 9 && v % 10 == 0: return String(localized: "\(String(v))s")
            case (nil, let b?): return String(localized: "up to \(String(b))")
            case (let v?, nil): return String(localized: "from \(String(v))")
            case (let v?, let b?): return "\(v)–\(b)"
            }
        }
    }

    var search = ""
    /// Movies, shows or everything (sidebar or picker at the top)
    var filter: Filter = .all
    /// Genre, years, sorting (server filter)
    var criteria = Criteria()
    /// Genres of the catalog with the number of titles (`GET /genres`, most frequent first); empty without metadata
    private(set) var genres: [Genre] = []
    /// `GET /genres` exists (nil: not asked yet; false: server without metadata, 404)
    private(set) var genresAvailable: Bool?
    /// "Other" expanded in the bar (its individual genres follow it)
    var otherExpanded = false

    /// Button of the filter bar: family (server from session 7 on: `GET /genres` with `genres` per family), expandable
    /// "Other" or an individual genre in it; older servers deliver only individual genres.
    struct GenreButtonData: Identifiable, Equatable {
        enum Kind { case genre, disclosure, under }
        let id: String
        let name: String
        let count: Int
        let kind: Kind
    }

    static let miscellaneous = "other"

    var genreButtons: [GenreButtonData] {
        var k: [GenreButtonData] = []
        for g in genres {
            if g.id == Self.miscellaneous, let under = g.genres, !under.isEmpty {
                k.append(.init(id: g.id, name: g.name, count: g.count, kind: .disclosure))
                if otherExpanded || under.contains(where: { $0.id == criteria.genre }) {
                    k += under.map { .init(id: $0.id, name: $0.name, count: $0.count, kind: .under) }
                }
            } else {
                k.append(.init(id: g.id, name: g.name, count: g.count, kind: .genre))
            }
        }
        return k
    }

    /// Name of a family or an individual genre (for heading and control)
    func genreName(_ id: String) -> String? {
        for g in genres {
            if g.id == id { return g.name }
            if let u = g.genres?.first(where: { $0.id == id }) { return u.name }
        }
        return nil
    }

    /// ID for a name (family first, then individual genres), ignoring case and accents
    func genreID(name t: String) -> String? {
        func matches(_ g: Genre) -> Bool { g.name.compare(t, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame || g.id == t }
        if let g = genres.first(where: matches) { return g.id }
        return genres.flatMap { $0.genres ?? [] }.first(where: matches)?.id
    }
    private(set) var items: [TitleSummary] = []
    private(set) var next: Cursor?
    private(set) var total: Int?
    private(set) var loading = false
    private(set) var message: String?
    /// Search text that `items` applies to (nil: never loaded).
    private(set) var loadedFor: String?
    /// Criteria that `items` applies to
    private(set) var loadedWith: Criteria?
    /// List matches search and criteria
    var current: Bool { loadedFor == search && loadedWith == criteria }
    /// For the views' `.task(id:)`: changes with search and criteria
    var queryKey: String { "\(search)|\(criteria.hashValue)" }
    /// Active profile on the server (Profiles.swift): a cache of its own per profile, so that after a switch the catalog
    /// of another profile does not briefly show
    var profile: String?
    @ObservationIgnored private var query = 0

    /// `items` with episodes combined by show
    private(set) var isGrouped: [LibraryEntry] = [] { didSet { groupedRevision &+= 1 } }
    /// Counts the changes to `isGrouped`: the control's view remembers its elements until the next
    @ObservationIgnored private(set) var groupedRevision = 0
    /// Where the catalog without search comes from (today load everything and group it ourselves, later GET /series)
    @ObservationIgnored var source: any CatalogSource = LaunchArguments.isSet("-catalog-whole") ? FullCatalog() : SeriesCatalog()
    /// Last adopted catalog (movies or all titles, and the shows), to recognize identical responses
    @ObservationIgnored private var snapshot: (title: [TitleSummary], series: [CineviaProtocol.Series]?)?
    /// The whole catalog as it stood before the first search or the first criteria (with episodes loaded later):
    /// going back to the catalog it comes from here immediately instead of fetching it again (Engine 33, item 3: with 10,000 titles
    /// 20 pages, 7.7 s at the request limit, after that the next request waited too)
    @ObservationIgnored private var catalogBeforeSearch: (items: [TitleSummary], isGrouped: [LibraryEntry], total: Int?)?
    /// When the whole catalog last came from the server; older than `catalogFreshS`: reload when coming back from search
    @ObservationIgnored private var catalogFromServerAt: Date?
    static let catalogFreshS: TimeInterval = 600
    /// Episodes currently being loaded (show keys)
    @ObservationIgnored private var episodeLoads: [String: Task<Void, Never>] = [:]
    /// Requests to `GET /series/{id}/episodes` (diagnostics)
    private(set) var episodeRequests = 0
    /// Looked-up titles (`GET /title/{id}`), shared by Continue Watching and the watchlist, and the running queries
    @ObservationIgnored private var shortCache: [String: TitleSummary] = [:]
    @ObservationIgnored private var shortInFlight: [String: Task<TitleSummary?, Never>] = [:]
    /// At most this many `GET /title/{id}` at once (the server's request limit, abgleich.md 16: before, up to 60 at
    /// once from Continue Watching and the watchlist, followed by 429 for watchlist and episodes)
    static let lookUpConcurrency = 4
    /// Last measurement from the server or from disk (cache at startup)
    private(set) var measurement: CatalogMeasurement?
    private(set) var measurementOnDisk: CatalogMeasurement?

    /// "179 movies, 8 shows, 627 titles" (server shows) or "50 of 263" (whole catalog, search)
    var countText: String? {
        guard let g = total else { return nil }
        if loadedFor == "", loadedWith?.active == false, snapshot?.series != nil {
            let freeSpace = approval?.active == true ? isGrouped.filter { approval!.visible($0) } : isGrouped
            let series = freeSpace.filter { if case .series = $0 { true } else { false } }.count
            var parts = [String(localized: "\(freeSpace.count - series) movies"), String(localized: "\(series) series")]
            // With age rating not the server's title count (it counts the hidden ones too)
            if approval?.active == true { parts.append(String(localized: "\(hiddenCount) hidden")) } else { parts.append(String(localized: "\(g) titles")) }
            return parts.joined(separator: ", ")
        }
        return String(localized: "\(items.count) of \(g)")
    }

    private func adopt(_ k: Catalog, text: String) {
        items = k.title
        isGrouped = k.isGrouped
        wholeSeries = [:]
        snapshot = (k.title, k.series)
        episodeLoads = [:]
        shortCache = [:]
        next = nil
        total = k.total
        loadedFor = text
        loadedWith = Criteria()
        message = nil
    }

    private static func proto(_ m: CatalogMeasurement) {
        if LaunchArguments.diagnosis || LaunchArguments.isSet("-control-port") { LaunchArguments.log("CATALOG \(m.text)") }
    }

    /// The start page is the library's section (Engine 51; set by `AppUI.range`)
    var isStartVisible = true
    /// Format chip of the library (nil = all); filters `visible` by the known format class
    var formatFilter: TechBadges.Format?
    /// Format class per title, as far as the app knows it (loaded titles; DVD from `conversion`), set by `AppUI`
    @ObservationIgnored var formatOf: ((TitleSummary) -> TechBadges.Format?)?
    /// Does the title have a version in the chip's format (set by `AppUI`)
    @ObservationIgnored var matchesFormat: ((TitleSummary, TechBadges.Format) -> Bool)?
    /// Rows "Continue Watching" and "Watchlist" (start page): only without search, filter and criteria
    var showsContinueWatching: Bool { isStartVisible && search.isEmpty && filter == .all && !criteria.active }

    /// Age rating (set by `AppUI`)
    @ObservationIgnored var approval: AgeRating?

    /// Grouped, by `filter` and without titles above the age rating
    var visible: [LibraryEntry] {
        let freeSpace = approval.map { f in f.active ? isGrouped.filter { f.visible($0) } : isGrouped } ?? isGrouped
        let filtered: [LibraryEntry]
        switch filter {
        case .all: filtered = freeSpace
        case .movies: filtered = freeSpace.filter { if case .title = $0 { true } else { false } }
        case .series: filtered = freeSpace.filter { if case .series = $0 { true } else { false } }
        }
        guard let ff = formatFilter, !isStartVisible else { return filtered }
        let matches = { (t: TitleSummary) in self.matchesFormat?(t, ff) ?? (self.formatOf?(t) == ff) }
        return filtered.filter {
            switch $0 {
            case .title(let t): matches(t)
            case .series(let s): s.sampleEpisodes.contains(where: matches)
            }
        }
    }

    /// Number next to the heading: what the list shows (a show counts once). The server's total knows neither section nor format nor
    /// age rating and counts episodes; it only stands in while further pages are missing and nothing is filtered here.
    var shownCountText: String {
        let n = visible.count
        guard isSearching, next != nil else { return String(localized: "\(n) titles") }
        let filtered = filter != .all || (formatFilter != nil && !isStartVisible) || approval?.active == true
        if !filtered, let total { return String(localized: "\(total) titles") }
        return n == 0 ? "…" : String(localized: "\(n)+ titles")
    }

    /// List entries hidden because of the age rating
    var hiddenCount: Int {
        guard let f = approval, f.active else { return 0 }
        return isGrouped.filter { !f.visible($0) }.count
    }

    func series(_ id: String) -> Series? {
        if isSearching, let s = wholeSeries[id] { return s }
        for e in isGrouped { if case .series(let s) = e, s.id == id { return s } }
        return nil
    }

    /// Shows opened from a hit list or a genre, with all their episodes: the list itself holds only the matching ones
    private var wholeSeries: [String: Series] = [:]

    /// Load the episodes of a server show (`GET /series/{id}/episodes`) if they are still missing; the episodes go into the show
    /// and into `items` (for Continue Watching and the detail page). Concurrent calls wait for the same request.
    /// Look up titles that are not (yet) in the list one by one: from the cache, otherwise
    /// `GET /title/{id}` in groups of `lookUpConcurrency`; a running query for the same title is shared.
    func lookUp(_ ids: [String], _ server: ServerConnection) async -> [String: TitleSummary] {
        var r: [String: TitleSummary] = [:]
        var open: [String] = []
        for id in ids {
            if let k = shortCache[id] { r[id] = k } else if !open.contains(id) { open.append(id) }
        }
        var i = 0
        while i < open.count {
            let part = open[i..<min(i + Self.lookUpConcurrency, open.count)]
            let tasks = part.map { id -> (String, Task<TitleSummary?, Never>) in
                if let t = shortInFlight[id] { return (id, t) }
                let t = Task { @MainActor () -> TitleSummary? in
                    guard let t = try? await server.title(id) else { return nil }
                    return TitleSummary(id: id, kind: t.kind, title: t.identity.title, year: t.identity.year, status: t.identity.status,
                                     series: t.identity.series, runtimeExpected: t.identity.runtimeExpected, available: true)
                }
                shortInFlight[id] = t
                return (id, t)
            }
            for (id, t) in tasks {
                let k = await t.value
                if shortInFlight[id] == t { shortInFlight[id] = nil }
                if let k { r[id] = k; shortCache[id] = k }
            }
            i += part.count
        }
        return r
    }

    func episodes(_ key: String, _ server: ServerConnection) async {
        guard let s = series(key) else { return }
        if s.server == nil, isSearching, wholeSeries[key] == nil {
            // Older servers without the route: the hits stay
            guard let f = try? await server.episodes(series: key), !f.isEmpty, wholeSeries[key] == nil else { return }
            episodeRequests += 1
            wholeSeries[key] = Series(id: key, title: s.title, episodes: Self.inOrder(f))
            return
        }
        guard s.episodesMissing, let id = s.server?.id else { return }
        if let t = episodeLoads[key] { await t.value; return }
        let nr = query
        let t = Task { @MainActor in
            self.episodeRequests += 1
            guard let f = try? await server.episodes(series: id), nr == self.query else { return }
            guard let i = self.isGrouped.firstIndex(where: { $0.id == "series:\(key)" }), case .series(var new) = self.isGrouped[i] else { return }
            new.episodes = Self.inOrder(f)
            self.isGrouped[i] = .series(new)
            let present = Set(self.items.map(\.id))
            self.items += f.filter { !present.contains($0.id) }
        }
        episodeLoads[key] = t
        await t.value
        if episodeLoads[key] == t { episodeLoads[key] = nil }
    }

    private static func inOrder(_ f: [TitleSummary]) -> [TitleSummary] {
        f.sorted { ($0.series?.season ?? 0, $0.series?.episode ?? 0) < ($1.series?.season ?? 0, $1.series?.episode ?? 0) }
    }

    /// After a batch (show view): mark episodes with a task as waiting, without reloading the show
    func setTranscoding(_ ids: Set<String>, _ snapshot: ConversionStatus) {
        guard !ids.isEmpty else { return }
        Self.conversion(ids, snapshot, &items, &isGrouped)
        for k in wholeSeries.keys {
            for i in wholeSeries[k]!.episodes.indices where ids.contains(wholeSeries[k]!.episodes[i].id) {
                wholeSeries[k]!.episodes[i].conversion = snapshot
            }
        }
        // Also in the remembered catalog (way back from search)
        if var v = catalogBeforeSearch {
            Self.conversion(ids, snapshot, &v.items, &v.isGrouped)
            catalogBeforeSearch = v
        }
    }

    private static func conversion(_ ids: Set<String>, _ snapshot: ConversionStatus, _ items: inout [TitleSummary],
                                   _ isGrouped: inout [LibraryEntry]) {
        for i in items.indices where ids.contains(items[i].id) { items[i].conversion = snapshot }
        for i in isGrouped.indices {
            guard case .series(var s) = isGrouped[i], s.episodes.contains(where: { ids.contains($0.id) }) else { continue }
            for j in s.episodes.indices where ids.contains(s.episodes[j].id) { s.episodes[j].conversion = snapshot }
            isGrouped[i] = .series(s)
        }
    }

    /// The catalog changed on the server (matching, server back): the search's remembered catalog shows
    /// immediately on the way back, but is then fetched again
    func markCatalogStale() {
        catalogFromServerAt = nil
        wholeSeries = [:]
    }

    func empty() {
        query += 1
        snapshot = nil
        catalogBeforeSearch = nil
        catalogFromServerAt = nil
        episodeLoads = [:]
        wholeSeries = [:]
        shortCache = [:]
        items = []
        isGrouped = []
        next = nil
        total = nil
        loadedFor = nil
        loadedWith = nil
        genres = []
        genresAvailable = nil
        otherExpanded = false
        message = nil
        loading = false
    }

    /// `GET /genres` in the app's language; without metadata (404, older server) the bar stays hidden.
    func loadGenres(_ server: ServerConnection) async {
        do {
            genres = try await server.genres()
            genresAvailable = true
        } catch let f as ControlError where f.status == 404 {
            genres = []
            genresAvailable = false
        } catch {
            StartupSequence.again("genres", after: error) { [weak self] in
                guard let self, self.genresAvailable == nil else { return }
                await self.loadGenres(server)
            }
        }
    }

    /// With search text or criteria: page by page from the server (`GET /title?search=`), in its order
    var isSearching: Bool { !search.isEmpty || criteria.active }

    /// Search numbers while typing (diagnose `search`): requests, cancelled ones, at most in flight at once
    struct SearchCounts: Equatable {
        var requests = 0
        /// of which further pages of the same search (end of the list visible, e.g. when episodes collapse into few show
        /// tiles), no new input
        var loadedLater = 0
        var canceled = 0
        var inFlightCount = 0
        var maxInFlight = 0
        var lastMs: Double?
        var lastText: String?
        var lastHits: Int?
    }
    private(set) var searchCounts = SearchCounts()
    /// Running search and for what (`queryKey`): at most one request in flight
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchKey: String?

    /// First page for `search` and `criteria` if it is not loaded yet. If one is already running (first launch and
    /// view at the same time), it is awaited instead of fetching the catalog a second time.
    func loadIfNeeded(_ server: ServerConnection) async {
        if isSearching { await loadSearch(server); return }
        // Back to the catalog: nobody needs a running search any more
        if let s = searchTask { s.cancel(); searchTask = nil; searchKey = nil }
        if let t = loadingIfNeeded { await t.value; return }
        let t = Task { @MainActor in
            if !self.current { await self.load(server, new: true) }
            // Genres and age rating are secondary: at startup after the core (startup sequence), otherwise right away
            if StartupSequence.coreReady {
                if self.genresAvailable == nil { await self.loadGenres(server) }
                await self.approval?.loadIfNeeded(server)
            } else {
                // Both independent: the age rating used to wait for the genres to finish (finding 74f4bb5: +3639 ms)
                Task { @MainActor in
                    await StartupSequence.deferred("genres")
                    if self.genresAvailable == nil { await self.loadGenres(server) }
                }
                Task { @MainActor in
                    await StartupSequence.deferred("age_rating")
                    await self.approval?.loadIfNeeded(server)
                }
            }
        }
        loadingIfNeeded = t
        await t.value
        if loadingIfNeeded == t { loadingIfNeeded = nil }
    }
    @ObservationIgnored private var loadingIfNeeded: Task<Void, Never>?

    /// Search (while typing): at most one request in flight. The same query is already running (view and control
    /// at the same time): wait along. A different one: cancel the old one (`URLSession` cancels the request) and await its end,
    /// then start anew. If the caller is cancelled (the view's `.task(id:)` on every keystroke), the request is cancelled
    /// immediately once the search text has changed, not only after the 250 ms delay.
    func loadSearch(_ server: ServerConnection, new: Bool = true) async {
        if new, current { return }
        // Loading more belongs to the loaded query and only if there are more pages. Otherwise it cancelled a new search:
        // on tvOS, after the search is set, the whole library still shows briefly, its last tile appears and
        // requested the next page, which cancelled the running search (SearchTests tvOS: the control reported the old list)
        if !new, !current || next == nil { return }
        let key = queryKey + (new ? "" : "|next")
        let task: Task<Void, Never>
        if let t = searchTask, searchKey == key {
            task = t
        } else {
            let old = searchTask
            old?.cancel()
            task = Task { @MainActor in
                await old?.value
                guard !Task.isCancelled else { return }
                await self.load(server, new: new)
            }
            searchTask = task
            searchKey = key
        }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.searchKey == key, self.queryKey + (new ? "" : "|next") != key else { return }
                task.cancel()
            }
        }
        if searchTask == task { searchTask = nil; searchKey = nil }
    }

    /// Tiles a call of `loadMore` adds at least, if there are that many: more than the rows that trigger it
    static let loadMoreTiles = 30

    /// More pages for a search or a genre, until `loadMoreTiles` new entries are visible or nothing is left. One page is not
    /// enough: its 100 episodes often join a show that already has a tile, so no new tile appears that could ask for more.
    /// Calls at the same time share the requests.
    func loadMore(_ server: ServerConnection) async {
        let key = queryKey, target = visible.count + Self.loadMoreTiles
        while !Task.isCancelled, isSearching, current, queryKey == key, next != nil, visible.count < target {
            let before = items.count
            await loadSearch(server, new: false)
            if items.count == before { return }
        }
    }

    func load(_ server: ServerConnection, new: Bool) async {
        if !new, next == nil { return }
        query += 1
        let nr = query, text = search, crit = criteria
        loading = true
        defer { if nr == query { loading = false } }
        do {
            // Without search the whole catalog via the `CatalogSource` (a show's episodes are scattered, grouping
            // only works over everything), before that immediately the state from disk. With search page by page.
            if text.isEmpty, !crit.active, new, let address = server.key {
                // Back from search or criteria: the previous catalog immediately; if fresh enough, without the server
                if let v = catalogBeforeSearch {
                    catalogBeforeSearch = nil
                    items = v.items
                    isGrouped = v.isGrouped
                    total = v.total
                    next = nil
                    loadedFor = text
                    loadedWith = crit
                    message = nil
                    if let at = catalogFromServerAt, Date().timeIntervalSince(at) < Self.catalogFreshS { return }
                }
                let disk = CatalogDisk(server: address + (profile.map { "#" + $0 } ?? ""))
                if items.isEmpty, let k = await disk.readFile(), nr == query, items.isEmpty {
                    adopt(k, text: text)
                    measurementOnDisk = k.measurement
                    Self.proto(k.measurement)
                }
                await server.addressSettled()
                var k = try await source.load(server)
                guard nr == query else { return }
                catalogFromServerAt = Date()
                k.measurement.diskMs = await disk.writeFile(k) ?? -1
                guard nr == query else { return }
                // Adopt if the catalog changed or search results were shown last
                // (otherwise the result list would remain after clearing the search)
                let wasSearch = loadedFor.map { !$0.isEmpty } ?? false || loadedWith?.active == true
                if wasSearch || snapshot.map({ $0.title != k.title || $0.series != k.series }) ?? true {
                    adopt(k, text: text)
                } else {
                    loadedFor = text; loadedWith = crit; message = nil
                }
                measurement = k.measurement
                Self.proto(k.measurement)
                return
            }
            searchCounts.requests += 1
            if !new { searchCounts.loadedLater += 1 }
            searchCounts.inFlightCount += 1
            searchCounts.maxInFlight = max(searchCounts.maxInFlight, searchCounts.inFlightCount)
            let beginning = Date()
            let s: ServerConnection.Page
            do {
                defer { searchCounts.inFlightCount -= 1 }
                s = try await server.titlePage(search: text, after: new ? nil : next, limit: 100, criteria: crit)
            }
            // Server order (quality, `match_reason`) stays: no re-sorting of our own; a show's episodes are
            // collected where the best episode was (library entry grouping)
            let all = new ? s.items : items + s.items
            searchCounts.lastMs = (Date().timeIntervalSince(beginning) * 10000).rounded() / 10
            searchCounts.lastText = text
            searchCounts.lastHits = s.total ?? all.count
            guard nr == query else { return }
            // The whole catalog is still there (first search or first criteria): remember it for the way back
            if loadedFor == "", loadedWith?.active == false, !isGrouped.isEmpty {
                catalogBeforeSearch = (items, isGrouped, total)
            }
            items = all
            isGrouped = LibraryEntry.group(all)
            next = s.next
            total = s.total
            loadedFor = text
            loadedWith = crit
            message = nil
        } catch {
            // Cancelled (new input): silently, the new request follows
            if error is CancellationError || Task.isCancelled { searchCounts.canceled += 1; return }
            guard nr == query else { return }
            // Server gone, state from disk is shown: no error message, the bar says so (ConnectionWatchdog)
            let method = (error as? ControlError)?.isConnectionError == true && !items.isEmpty
            message = method ? nil : ErrorText.display(error)
            // Failed at the request limit at startup: load again once (the state from disk stays meanwhile)
            if new, text.isEmpty, !crit.active {
                StartupSequence.again("catalog", after: error) { [weak self] in
                    guard let self, !self.current else { return }
                    await self.load(server, new: true)
                }
            }
        }
    }
}

/// An opened title with versions and the server's playback position.
@Observable @MainActor
final class TitleState {
    let id: String
    let short: TitleSummary?
    private(set) var title: Title?
    private(set) var snapshot: PlaybackProgress?
    private(set) var message: String?
    var noticeWhilePlaying: String?
    /// Chapters per version (GET /files/{id}/chapters), empty if the server delivers none
    private(set) var chapters: [String: [CineviaProtocol.ChapterInfo]] = [:]
    var matchingNotice: String?
    var isMatchingBusy = false
    /// Last own change of the matching, as long as it can be undone (Matching.swift)
    var matchingUndo: MatchingStep?
    /// Time of the last own change (title and checklist are fresh then; the refresh skips them)
    @ObservationIgnored var ownChangeAt: Date?
    /// Form "Change Identification" (search term, year, movie or episode) is open; input and errors in it (the view
    /// and the control share them)
    var isChangeMatchingOpen = false
    var matchingInput = MatchingInput()
    var matchingInputError: String?
    /// Search term changed: new candidates only come with the server's next matching pass
    var matchingAwaitsSync = false

    /// Profile the state belongs to: what is stored on this device is kept apart per profile
    private let profile: String?

    init(id: String, short: TitleSummary?, profile: String? = nil) {
        self.id = id
        self.short = short
        self.profile = profile
    }

    private func disk(_ server: ServerConnection) -> ResponseDisk? { ResponseDisk.forValue(server, profile: profile) }

    /// The title as it last was, without waiting for the server. Fetched fresh afterwards (`fromCache`).
    func showStored(_ server: ServerConnection) {
        guard title == nil, let old = disk(server)?.readFile(Title.self, "title-" + id) else { return }
        title = old
        fromCache = true
    }

    /// Position known from Continue Watching, until the server names the current one: "Resume" is there at once
    func assume(_ s: PlaybackProgress?) {
        if snapshot == nil, statusAt == nil { snapshot = s }
    }

    var heading: String { title.map(TitleView.heading) ?? short?.title ?? id }
    /// Page header: episode title and "Show · S01E02" (title view header), before loading from the list entry
    var header: TitleView.Header {
        if let title { return TitleView.header(title) }
        return TitleView.header(series: short?.series, episodeTitle: nil, otherwise: heading)
    }

    /// Running load (view and control open the same page at once: one query) and when the state came
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var statusAt: Date?

    /// Title came from the cache (server was not reachable)
    private(set) var fromCache = false

    /// Fetch fresh on the next open (server back)
    func stale() { fromCache = true }

    func loadIfNeeded(_ server: ServerConnection) async {
        if let t = loading { await t.value; return }
        // Was unavailable: check fresh on the next open (file back?); likewise after the cache
        guard title == nil || notAvailable != nil || fromCache else { return }
        let t = Task { @MainActor in
            let disk = self.disk(server)
            // Not for a child: what the parents have blocked since then must not appear, not even briefly
            if server.isChild?() != true { self.showStored(server) }
            await server.addressSettled()
            // Somebody is looking at this page: ahead of what the app fetches in the background
            let id = self.id
            async let position = RequestLimit.$urgent.withValue(true) { try await server.progress(id) }
            do {
                let t = try await RequestLimit.$urgent.withValue(true) { try await server.title(id) }
                if self.title != t { self.title = t }
                self.fromCache = false
                // Prewarm the processor for the versions' sizes while the detail page is being read
                SmoothingService.shared.prewarm(t.variants)
                disk?.writeFile(t, "title-" + self.id)
                // Not reachable, reason unknown (opened directly, the list did not name it yet): check once
                if self.notAvailable == "" {
                    await Availability.reloadReasons(server)
                    self.baseLoadCount += 1
                }
                switch try await position {
                case .snapshot(let s): self.snapshot = s
                case .none: self.snapshot = nil
                case .notSupported: break
                }
                self.statusAt = Date()
                self.message = nil
            } catch let f as ControlError where f.isConnectionError {
                // Server gone: the detail page from the last state (the bar says it is not reachable)
                if self.title == nil, let old = disk?.readFile(Title.self, "title-" + self.id) {
                    self.title = old
                    self.fromCache = true
                }
                self.message = self.title == nil ? ErrorText.display(f) : nil
            } catch {
                // Gone or not allowed (any more): the stored state must not stay on screen
                if let f = error as? ControlError, [401, 403, 404, 410].contains(f.status), self.fromCache {
                    self.title = nil
                    self.fromCache = false
                    disk?.forget("title-" + self.id)
                }
                self.message = ErrorText.display(error)
            }
        }
        loading = t
        await t.value
        loading = nil
    }

    /// Only the title, without position (start page: header, Continue Watching cards, badges): first from disk (immediately, even
    /// without server), then once from the server; at most two at once (`headerGate`), so that the start page does not use up
    /// the request limit for catalog and Continue Watching. An open `loadIfNeeded` is awaited.
    func loadHeader(_ server: ServerConnection) async {
        if let t = loading { await t.value; return }
        guard title == nil || fromCache, !headerLoaded else { return }
        headerLoaded = true
        showStored(server)
        await server.addressSettled()
        await Self.headerGate.enter()
        defer { Task { await Self.headerGate.leave() } }
        guard let t = try? await server.title(id) else { return }
        if title != t { title = t }
        fromCache = false
        disk(server)?.writeFile(t, "title-" + id)
    }
    @ObservationIgnored private var headerLoaded = false
    nonisolated static let headerGate = Season(limit: 2)

    /// Fetch the title again (after a change of the matching)
    /// `true` if the title came fresh from the server. An identical title is not reassigned: the assignment alone
    /// redrew the page (refresh after the event of the own change), especially when you keep pressing.
    @discardableResult
    func reload(_ server: ServerConnection) async -> Bool {
        if fromCache || title == nil { await loadIfNeeded(server); return title != nil && !fromCache }
        guard let t = try? await server.title(id) else { return false }
        if title != t { title = t }
        disk(server)?.writeFile(t, "title-" + id)
        return true
    }

    @ObservationIgnored private var chaptersLoading = Set<String>()

    func loadChapters(_ server: ServerConnection) async {
        for f in title?.variants ?? [] where chapters[f.id] == nil && !chaptersLoading.contains(f.id) {
            chaptersLoading.insert(f.id)
            chapters[f.id] = await server.chapters(f.id) ?? []
            chaptersLoading.remove(f.id)
        }
    }

    /// Fetch the position again (after playback it is otherwise stale); errors change nothing.
    func refreshStatus(_ server: ServerConnection) async {
        // Just closed here: the server gets the position up to 2 s later and would still name the previous one
        if let c = closedAt, Date().timeIntervalSince(c) < 5 { return }
        // Just fetched with the title: not again right away (abgleich.md 16)
        if let u = statusAt, Date().timeIntervalSince(u) < 2 { return }
        guard title != nil, let a = try? await server.progress(id) else { return }
        statusAt = Date()
        switch a {
        case .snapshot(let s): snapshot = s
        case .none: snapshot = nil
        case .notSupported: break
        }
    }

    @ObservationIgnored private var closedAt: Date?

    /// Marked by hand as watched, or reset (nil)
    func marked(_ s: PlaybackProgress?) {
        snapshot = s
        closedAt = nil
        statusAt = Date()
    }

    /// Playback was closed at this position: show it right away instead of the last one reported (every 30 s)
    func closed(file: String?, position: Double, duration: Double) {
        guard position > 0, duration > 0 else { return }
        snapshot = PlaybackProgress(titleId: id, fileId: file, position: position, duration: duration,
                                    watched: ProgressReporter.isWatched(position, of: duration), changedAt: AppFacade.now())
        closedAt = Date()
    }

    /// Versions for the detail page: those with a position (Continue Watching) first, otherwise in the server's order. That way
    /// Continue Watching is at the top even if the server does not name the version with the position first (title with MKV and
    /// image); tvOS cannot put the focus on rows further down that are not created yet. Without MPEG-2 the
    /// transcoded version of a DVD stands before the original (`DVDFassung.order`).
    var variants: [File] {
        let all = EncryptedDisc.usable(DVDVersion.order(title?.variants ?? []))
        return all.filter { resumePosition($0.id) != nil } + all.filter { resumePosition($0.id) == nil }
    }

    /// Chosen version of the detail page (version picker, Engine 51); nil = the first of `variants`
    var selected: String? { didSet { if selected != oldValue { chaptersOpen = false } } }
    /// Other HD discs of the movie if this title has only an encrypted image (EncryptedDisc.swift)
    var otherDiscs: [TitleSummary] = []
    /// Chapter list of the chosen version expanded ("Chapters" button in the header)
    var chaptersOpen = false
    var selectedVersion: File? {
        let all = variants
        return all.first { $0.id == selected } ?? all.first
    }

    /// Not playable: reason (`available_reason`, "" = unknown), otherwise nil (Availability.swift)
    var notAvailable: String? {
        _ = baseLoadCount
        return Availability.reason(title: title, short: short)
    }
    /// Counts reasons loaded later (the cache in `Availability` is not observed)
    private var baseLoadCount = 0

    /// DVD that has to be transcoded on this device first (card on the detail page); nil on the Mac or when the
    /// "transcoded" version is already there
    var convert: File? { DVDVersion.needsTranscode(title?.variants ?? []) }

    /// Playback position for a version (without file_id it applies to all). Transcode and original share it: the
    /// transcode has the same times (DVD started on the Mac, continued on the Apple TV in the transcoded version).
    func snapshot(forValue file: String) -> PlaybackProgress? {
        guard let s = snapshot else { return nil }
        if s.fileId == nil || s.fileId == file { return s }
        let all = title?.variants ?? []
        let a = all.first { $0.id == file }, b = all.first { $0.id == s.fileId }
        if let a, let b, (a.derivedFrom == b.id && DVDVersion.isTranscoded(a, in: all))
            || (b.derivedFrom == a.id && DVDVersion.isTranscoded(b, in: all)) { return s }
        return nil
    }

    /// Continue Watching is worth it: not watched to the end and more than 5 s.
    func resumePosition(_ file: String) -> Double? {
        guard let s = snapshot(forValue: file), !s.watched, s.position > 5 else { return nil }
        return s.position
    }
}

/// Playing a version from the server: for the button and for `navigate activate play:<file>`.
@MainActor
enum LibraryPlayback {
    /// Via `/playback/negotiate` (URL with `access`, restrictions), fallback to the version's stream.
    static func startPlaying(title t: String, file f: String?, fromPoint: Double?, server: ServerConnection, session: AppSession,
                       engine: PlaybackEngine, settings: AppSettings) async throws {
        try await AgeRating.checkPlayAllowed(t, server: server)
        let start = KidsTime.Start(title: t, file: f, position: fromPoint)
        try await KidsTime.beforeStart(start, server: server)
        let series = await session.seriesOf(t)
        let languages = [session.seriesTracks.choice(series)?.audio ?? "", settings.audioTrackLanguage].filter { !$0.isEmpty }
        let z: ServerConnection.PlaybackTarget
        do {
            z = try await server.playbackAddress(title: t, file: f, device: AppFacade.deviceForNegotiation, languages: languages,
                                                smoothing: engine.requestedSmoothing)
        } catch {
            await KidsTime.refused(error, start, server: server)
            throw Availability.message(error, title: t)
        }
        print("LIBRARY \(t) \(z.choice)")
        session.versionChoice = z.choice
        session.openFile(z.url, engine: engine, autoplay: true, header: z.header, network: z.session, position: fromPoint,
                        audioLang: settings.audioTrackLanguage, subtitleLanguage: settings.subtitleLanguage, playlist: z.playlist,
                        file: z.fileID ?? f, display: z.display, subtitleOffer: z.subtitles, hls: z.hls,
                        companionAudio: z.companionAudio, series: series)
        // The progress reporter (MediaLibrary.swift) hangs on these two.
        session.titleID = t
        session.fileID = z.fileID ?? f
        session.storageLocationID = z.location
        session.failedLocations = []
        session.locationChange = nil
    }

    /// After an engine error: if the same file is at another reachable storage location (hard link, copy,
    /// move between sources), continue there at the same spot. Title and file stay the same, and so does the
    /// playback position on the server (the reporter reports only positions > 0, the error deletes nothing). Each location is
    /// tried at most once per playback; without an alternative location the error stays.
    @discardableResult
    static func changeLocation(position: Double, server: ServerConnection, session: AppSession, engine: PlaybackEngine,
                            settings: AppSettings) async -> Bool {
        guard let t = session.titleID, let f = session.fileID, case .failed(let reason) = engine.state,
              Self.isLocationDependent(reason) else { return false }
        let old = session.storageLocationID
        var failedSet = session.failedLocations
        guard let file = try? await server.file(f) else { return false }
        // Unknown where it was read from: the server takes the fastest reachable one, i.e. the first reachable one
        let soFar = old ?? file.locations.first { $0.reachable }?.id
        if let soFar { failedSet.insert(soFar) }
        guard let new = file.locations.first(where: { $0.reachable && !failedSet.contains($0.id) }),
              var z = try? server.streamTarget(file: f, location: new.id) else {
            session.failedLocations = failedSet
            session.locationChange = "no other reachable storage location for \(f) (\(reason))"
            LaunchArguments.log("LOCATION_CHANGE \(session.locationChange!)")
            return false
        }
        // Playlist (Blu-ray/DVD title) from the file's technical data, as when negotiating
        z.playlist = file.tech.playlist.flatMap { p in
            p.name.lowercased().hasSuffix(".mpls") ? p.name : LegacyV1.dvdTitleName(p.name).lowercased().hasPrefix("title-") ? String(p.number) : nil
        }
        z.display = ServerConnection.display(file)
        let fromPoint = position > 5 ? position : nil
        let text = "\(f) from \(soFar ?? "?") to \(new.id) (\(StorageLocations.name(new))) at \(TimeFormat.text(fromPoint ?? 0)), because: \(reason)"
        LaunchArguments.log("LOCATION_CHANGE \(text)")
        session.openFile(z.url, engine: engine, autoplay: true, header: z.header, network: z.session, position: fromPoint,
                        audioTrack: engine.selectedAudioTrack, audioLang: settings.audioTrackLanguage,
                        subtitleLanguage: settings.subtitleLanguage, playlist: z.playlist, file: f,
                        display: z.display, series: session.series)
        session.titleID = t
        session.fileID = f
        session.storageLocationID = new.id
        session.failedLocations = failedSet
        session.locationChange = text
        return true
    }
}

extension LibraryPlayback {
    /// Errors that another storage location can fix (reading, network, HTTP); not: decoder, format, missing track
    static func isLocationDependent(_ reason: String) -> Bool {
        let g = reason.lowercased()
        return !["not playable", "converter", "decoder", "no playable track", "video:", "seeking:"].contains { g.contains($0) }
    }
}

/// Display of a version's storage locations
@MainActor
enum StorageLocations {
    /// "library: Miami Vice (2006).iso" (source without "src-", the server has no names for sources)
    static func name(_ o: Location) -> String {
        let q = o.sourceId.hasPrefix("src-") ? String(o.sourceId.dropFirst(4)) : o.sourceId
        return "\(q): \(o.path)"
    }

    /// State of a location for the current or next playback
    static func state(_ o: Location, file: File, session: AppSession) -> String {
        let fallback = String(localized: "fallback location")
        if !o.reachable { return String(localized: "unavailable") }
        if session.fileID == file.id, session.playing {
            if let a = session.storageLocationID { return a == o.id ? String(localized: "playing") : fallback }
            return file.locations.first(where: \.reachable)?.id == o.id ? String(localized: "playing (chosen by the server)") : fallback
        }
        return file.locations.first(where: \.reachable)?.id == o.id ? String(localized: "server picks this one") : fallback
    }
}

// MARK: - Focus and Selection

/// ID, focus and highlight of an element. The ID is the same as in `get_view`.
private struct Controllable: ViewModifier {
    @Environment(AppUI.self) private var ui
    let id: String
    let focus: FocusState<String?>.Binding

    func body(content: Content) -> some View {
        content
            .focused(focus, equals: id)
            .listRowBackground(ui.selection == id ? Self.highlight : nil)
            .identifier(id)
    }

    /// Background of the selected row. iOS: light enough that button text in the accent color keeps above 5:1.
    #if os(iOS)
    static let highlight = Color.accent.opacity(0.08)
    #else
    static let highlight = Color.accentColor.opacity(0.25)
    #endif
}

/// Syncs a view's @FocusState with the UI: the real focus goes to
/// `ui.focus` (get_view), a focus request from the control (`focusTarget`) into the FocusState.
private struct FocusSync: ViewModifier {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    let focus: FocusState<String?>.Binding
    /// A kept, hidden section takes no focus and reports none
    var active = true

    func body(content: Content) -> some View {
        content
            .onChange(of: focus.wrappedValue) { _, new in
                guard active else { return }
                if let new { Speed.mark(.focus); ui.focus = new; Lifecycle.focus(); Fluidity.shared.focusChanged(new) }
                #if os(tvOS)
                ui.dwell(on: new ?? "", server)
                #endif
            }
            .onChange(of: ui.focusTarget) { _, new in
                // Wait briefly: lists scroll to the row first (ScrollViewReader), before that it is not focusable.
                guard active, let new else { return }
                Task {
                    // Several times: while the list scrolls, tvOS discards a focus on rows not yet created.
                    for ms in [80, 250, 500] {
                        try? await Task.sleep(for: .milliseconds(ms))
                        guard ui.focusTarget == new else { return }
                        if focus.wrappedValue == new { return }
                        focus.wrappedValue = new
                    }
                }
            }
            .onAppear {
                if active, let z = ui.focusTarget { focus.wrappedValue = z }
            }
    }
}

extension View {
    func controllable(_ id: String, focus: FocusState<String?>.Binding) -> some View {
        modifier(Controllable(id: id, focus: focus))
    }

    func focusSync(_ focus: FocusState<String?>.Binding, active: Bool = true) -> some View {
        modifier(FocusSync(focus: focus, active: active))
    }

    /// Mac: Esc goes back one step (detail and show page); otherwise nothing.
    func escBack() -> some View {
        modifier(EscBack())
    }
}

private struct EscBack: ViewModifier {
    @Environment(AppUI.self) private var ui

    func body(content: Content) -> some View {
        #if os(macOS)
        content.background {
            // Invisible button: the keyboard shortcut applies in the whole window as long as the page is on top
            Button("Back") { if !ui.path.isEmpty { ui.path.removeLast() } }
                .keyboardShortcut(.escape, modifiers: [])
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        #else
        content
        #endif
    }
}

// MARK: - Entry and Destinations

/// "View Demo" (ID `demo`): built-in demo catalog without a server (DemoMode.swift, App Review Guideline 2.1)
struct DemoButton: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let focus: FocusState<String?>.Binding
    @State private var isWorking = false
    @State private var failure: String?

    var body: some View {
        Button {
            isWorking = true
            Task {
                defer { isWorking = false }
                do {
                    try await DemoMode.start(server)
                    failure = nil
                    ui.clearLibrary()
                    ui.path = [.library]
                } catch {
                    failure = (error as? ControlError)?.message ?? error.localizedDescription
                }
            }
        } label: {
            Label("View Demo", systemImage: "play.rectangle.on.rectangle")
        }
        .disabled(isWorking)
        .controllable("demo", focus: focus)
        if let failure { Text(failure).foregroundStyle(Color.warningText) }
    }
}

/// Entry in the picker: library of the paired server or connect a server (ID `library`).
struct LibraryEntryPoint: View {
    @Environment(ServerConnection.self) private var server
    let focus: FocusState<String?>.Binding

    var body: some View {
        Section("Library") {
            NavigationLink(value: server.paired ? AppUI.Target.library : .server) {
                Label(Self.text(server), systemImage: server.paired ? "film.stack" : "server.rack")
            }
            .controllable("library", focus: focus)
            if !server.paired && server.entered == nil {
                DemoButton(focus: focus)
            }
        }
    }

    static func text(_ server: ServerConnection) -> String {
        if server.paired, let e = server.entered { return e.name }
        if let e = server.entered { return String(localized: "Pair with \(e.name) …") }
        return String(localized: "Connect Server …")
    }
}

extension AppUI.Target {
    @MainActor @ViewBuilder
    var viewNode: some View {
        switch self {
        case .server: ServerDiscoveryView()
        case .library: LibraryList()
        case .series(let id): SeriesView(id: id)
        case .title(let id): TitleView(id: id)
        }
    }

    /// For `get_view.path`.
    var name: String {
        switch self {
        case .server: "server"
        case .library: "library"
        case .series(let id): "series:\(id)"
        case .title(let id): "title:\(id)"
        }
    }
}

// MARK: - Find and Pair

/// Enter a server via Bonjour (`_cinevia._tcp` or the old service name) or by address, then pair with the code the server shows.
/// IDs: `found:<i>`, `server_address`, `connect`, `pairing_requests`, `code`, `confirm`.
struct ServerDiscoveryView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @State private var address = ""
    @State private var code = ""
    @State private var message: String?
    /// Pairing message (error or status), shown at the code field
    @State private var pairingNotice: PairingNotice?
    @State private var pairingFailed = false
    /// The last request is no longer valid: the button says "Request New Code"
    @State private var isNewPairing = false
    @State private var isWorking = false
    /// Raised to bring the code field into view
    @State private var codeRequests = 0
    @FocusState private var focus: String?
    @Environment(\.scenePhase) private var scenePhaseChanged

    struct PairingNotice: Equatable {
        var text: String
        var failure: Bool
    }

    var body: some View {
        // However the page was reached (link, menu, restored path): a child does not get to other servers
        if ui.profile.isChild { ChildServerPage() } else { page }
    }

    private var page: some View {
        ScrollViewReader { reader in
            form
                // iPhone: keep the code field, Confirm and the message above the keyboard
                .onChange(of: focus) { _, new in
                    if new == "code" { Task { try? await Task.sleep(for: .milliseconds(350)); withAnimation { reader.scrollTo("pair_bottom", anchor: .bottom) } } }
                }
                .onChange(of: pairingNotice) { _, new in
                    if new != nil { withAnimation { reader.scrollTo("pair_bottom", anchor: .bottom) } }
                }
                .onChange(of: codeRequests) { _, _ in reader.scrollTo("pair_bottom", anchor: .bottom) }
        }
    }

    private func pairingNoticeView(_ m: PairingNotice) -> some View {
        Label(m.text, systemImage: m.failure ? "exclamationmark.triangle.fill" : "checkmark.circle")
            .foregroundStyle(m.failure ? Color.warningText : Color.secondaryText)
            .identifier("pairing_message")
    }

    private var form: some View {
        Form {
            if let e = server.entered, !server.paired {
                Section {
                    LabeledContent("Server", value: e.name)
                    LabeledContent("Address") { Text(e.address).monospaced() }
                    if let f = e.fingerprint {
                        LabeledContent("Key") { Text(f).font(.caption).monospaced() }
                    }
                    if server.pendingPairing == nil {
                        if let pairingNotice { pairingNoticeView(pairingNotice) }
                        Button(isNewPairing ? "Request New Code" : "Request Pairing") {
                            work { try await Self.requestPairing(server) }
                        }
                        .controllable("pairing_requests", focus: $focus)
                    } else {
                        // What the code is and under which name the server shows it: every device has its own
                        // (finding Owner 16.12.: with two waiting devices, entered the Mac's code on the iPhone)
                        Text("“\(e.name)” has just created a 6-digit code. It confirms that this device belongs to you. The code is valid for 5 minutes.")
                            .identifier("pairing_explanation")
                        Text("Each device gets its own code: use the one shown next to the device “\(Self.device.name)”.")
                            .font(.callout.weight(.semibold))
                            .identifier("pairing_device_name")
                        PINDisplay(code: code, validUntil: server.pairingValidUntil)
                        TextField("Code", text: $code, prompt: Text("Code (6 digits)"))
                            .labelsHidden()
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                                #if os(tvOS)
                            .keyboardType(.numberPad)
                            #endif
                            .onSubmit { confirm() }
                            .onChange(of: code) { _, new in
                                let digits = String(new.filter(\.isNumber).prefix(6))
                                if digits != new { code = digits }
                                if !digits.isEmpty, pairingFailed { pairingFailed = false }
                            }
                            .overlay {
                                // Red outline after an error until typing again
                                if pairingFailed { RoundedRectangle(cornerRadius: 6).stroke(Color.warningText, lineWidth: 2).padding(-4) }
                            }
                            .controllable("code", focus: $focus)
                        // Message right at the field (not at the bottom of the form, where the keyboard covered it)
                        if let pairingNotice { pairingNoticeView(pairingNotice) }
                        Button("Confirm", action: confirm)
                            .disabled(code.filter(\.isNumber).count != 6)
                            .controllable("confirm", focus: $focus)
                            .id("pair_bottom")
                        Button("Request New Code") {
                            code = ""
                            work { try await Self.requestPairing(server) }
                        }
                        .controllable("new_code", focus: $focus)
                    }
                } header: {
                    Text("Pair")
                } footer: {
                    if server.pendingPairing == nil {
                        Text("Compare the key with the one the server shows at startup.")
                    }
                }
                if server.pendingPairing != nil {
                    CodeRoutes(servername: e.name, address: e.address, deviceName: Self.device.name, focus: $focus)
                }
            }
            Section {
                if server.found.isEmpty { Text("Searching …").foregroundStyle(.secondaryText) }
                ForEach(Array(server.found.enumerated()), id: \.element.address) { i, s in
                    Button {
                        work { try await Self.connectAndRequest(server, s.address, s.fingerprint, ui: ui) }
                    } label: {
                        VStack(alignment: .leading) {
                            HStack {
                                Text(s.name)
                                if let k = Self.known(s, server) { Text(k).font(.caption).foregroundStyle(.secondaryText) }
                            }
                            Text(s.address).font(.caption).foregroundStyle(.secondaryText)
                        }
                    }
                    .controllable("found:\(i)", focus: $focus)
                }
            } header: {
                Text("Found on the Network")
            } footer: {
                if server.found.isEmpty, server.searchBlocked != nil {
                    Text("Searching the home network is paused. Allow Cinevia under Privacy & Security › Local Network in Settings, or enter the address below.")
                }
            }
            InvitationSection(focus: $focus)
            Section("Address") {
                // Label only for VoiceOver: on the Mac it would otherwise sit left of the field (finding 15.12.)
                TextField("Address", text: $address, prompt: Text(verbatim: "https://server:\(Self.defaultPort)"))
                    .labelsHidden()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onSubmit { connectAddress() }
                    .controllable("server_address", focus: $focus)
                Button("Connect", action: connectAddress)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || URL(string: Self.addressCompleted(address))?.host == nil)
                    .controllable("connect", focus: $focus)
            }
            if !server.paired {
                Section {
                    DemoButton(focus: $focus)
                } header: {
                    Text("Without a Server")
                } footer: {
                    Text("Made-up titles and short test clips, no network needed. To end it, choose “End Demo” in Settings.")
                }
            }
            Section("Help") { HelpLinks(focus: $focus) }
            if let message {
                Section { Text(message).foregroundStyle(Color.warningText) }
            }
        }
        .formStyle(.grouped)
        .disabled(isWorking)
        .navigationTitle("Server")
        .onAppear { server.startSearch() }
        // In front again (e.g. after allowing it in System Settings): search again if nothing was found yet
        .onChange(of: scenePhaseChanged) { _, new in
            if new == .active, server.found.isEmpty { server.restartSearch() }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if server.found.isEmpty { server.restartSearch() }
        }
        #endif
        .onChange(of: server.entered?.address) { _, _ in
            code = ""; pairingNotice = nil; pairingFailed = false; isNewPairing = false
        }
        .onChange(of: server.pendingPairing) { old, new in
            guard new != nil else { return }
            if old != nil || isNewPairing {
                let t = String(localized: "New code requested. The old one is no longer valid.")
                pairingNotice = PairingNotice(text: t, failure: false)
                Self.announce(t)
            }
            isNewPairing = false
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                #if os(tvOS)
                // After typing an address the page is scrolled down and the code field at the top is not loaded: it could not take the focus
                codeRequests += 1
                try? await Task.sleep(for: .milliseconds(300))
                #endif
                focus = "code"
            }
        }
        .onChange(of: server.paired) { _, paired in
            // Paired: on to the library, as after confirming
            if paired, ui.path.last == .server {
                ui.clearLibrary()
                ui.path = [.library]
            }
        }
        .focusSync($focus)
    }

    private func connectAddress() {
        let a = Self.addressCompleted(address)
        work { try await Self.connectAndRequest(server, a, nil, ui: ui) }
    }

    /// Port of new installations (.deb, install.sh); other ports come via Bonjour or explicitly in the address
    static let defaultPort = 8443

    /// Input to address: without scheme https, https without port with `defaultPort` ("pi" -> "https://pi:8443")
    static func addressCompleted(_ input: String) -> String {
        var a = input.trimmingCharacters(in: .whitespaces)
        if !a.contains("://") { a = "https://" + a }
        if var k = URLComponents(string: a), k.scheme == "https", k.host != nil, k.port == nil {
            k.port = defaultPort
            if k.path == "/" { k.path = "" }
            if let new = k.string { a = new }
        }
        return a
    }

    /// A found server that is already paired (same `server_id` from the Bonjour TXT, same address or
    /// same key): "active" or "paired"
    static func known(_ s: ServerEntry, _ server: ServerConnection) -> String? {
        let equal: (ServerConnection.Registered) -> Bool = { e in
            if let id = s.serverId, let eid = e.serverID { return id == eid }
            return e.address == s.address || (s.fingerprint != nil && e.fingerprint.map { KeyFingerprint.equal($0, s.fingerprint!) } == true)
        }
        if server.paired, let e = server.entered, equal(e) { return String(localized: "active") }
        if server.further.contains(where: equal) { return String(localized: "paired") }
        return nil
    }

    /// Connect and, if not paired yet, request pairing right away: then the code field appears. If the
    /// chosen one was already paired (server choice), `connectTo` switches to it: then straight into its library.
    static func connectAndRequest(_ server: ServerConnection, _ address: String, _ fingerprint: String?,
                                     ui: AppUI? = nil) async throws {
        let before = server.key, wasPaired = server.paired
        try await connectTo(server, address, fingerprint)
        if server.paired, wasPaired, server.key != before, let ui {
            await ui.serverChanged(server)
            return
        }
        if !server.paired, server.pendingPairing == nil { try await requestPairing(server) }
    }

    static func connectTo(_ server: ServerConnection, _ address: String, _ fingerprint: String?) async throws {
        _ = try await server.connectTo(address: address, fingerprint: fingerprint)
    }

    static func requestPairing(_ server: ServerConnection) async throws {
        _ = try await server.pair(code: nil, device: device)
    }

    private func confirm() {
        let c = code.filter(\.isNumber)
        guard c.count == 6, !isWorking else { return }
        isWorking = true
        pairingNotice = nil
        Task {
            defer { isWorking = false }
            do {
                _ = try await server.pair(code: c, device: Self.device)
            } catch {
                let (text, new) = PairingHelp.failure(error)
                if new { server.forgetPairing(); isNewPairing = true }
                pairingNotice = PairingNotice(text: text, failure: true)
                pairingFailed = !new
                code = ""
                Self.announce(text)
                if !new { try? await Task.sleep(for: .milliseconds(100)); focus = "code" }
            }
        }
    }

    /// VoiceOver announces the message immediately
    static func announce(_ text: String) {
        #if os(iOS) || os(tvOS)
        UIAccessibility.post(notification: .announcement, argument: text)
        #elseif os(macOS)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        #endif
    }

    static var device: Device {
        Device(id: "", name: PlaybackApp.deviceName, kind: AppFacade.kind, platform: AppFacade.platform, connected: true,
               controllable: true, capabilities: AppFacade.capabilities)
    }

    private func work(_ a: @escaping @MainActor () async throws -> Void) {
        isWorking = true
        message = nil
        pairingNotice = nil
        pairingFailed = false
        Task {
            defer { isWorking = false }
            do { try await a() } catch {
                // If the pairing section is shown, the message belongs there (at the code field, not at the bottom under the keyboard)
                if server.entered != nil, !server.paired {
                    let (text, new) = PairingHelp.failure(error)
                    if new { server.forgetPairing(); isNewPairing = true }
                    pairingNotice = PairingNotice(text: text, failure: true)
                    Self.announce(text)
                } else {
                    message = ErrorText.display(error)
                }
            }
        }
    }
}

#if os(tvOS)
// MARK: - Settings tab

/// Content of the "Settings" tab: buttons, because a tab is selected by moving over it. The settings stay a screen of
/// their own above it (they have their own stack); closing them leads back to the button, Menu from there to the tabs.
/// IDs: `settings_open`, `settings_profile`, `settings_server`, `settings_address`.
private struct SettingsTab: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @FocusState private var focus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if ui.profile.isChild {
                entry("For Parents", symbol: "person.2", id: "settings_profile") { ui.profile.forParents() }
            } else { adultEntries }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 60)
        // Down from the tab bar reaches the column from every tab position
        .focusSection()
        .uiBackground(Palette.libraryBase)
        .focusSync($focus)
    }

    @ViewBuilder private var adultEntries: some View {
            entry("Open Settings", symbol: "gearshape", id: "settings_open") { ui.settings = true }
            if ui.profile.hasSeveral {
                entry("Switch Profile…", symbol: "person.2", id: "settings_profile") { ui.profile.cardOpen = true }
            }
            if server.pairedEntries.count > 1 {
                entry("Choose Server", symbol: "server.rack", id: "settings_server") {
                    ui.serverPicker.open = true
                    ui.settings = true
                }
            }
            entry("Address & Files", symbol: "link", id: "settings_address") {
                ui.isSettingsTab = false
                ui.path = []
            }
    }

    private func entry(_ title: LocalizedStringKey, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(width: 640, alignment: .leading)
        }
        .controllable(id, focus: $focus)
    }
}
#endif

// MARK: - List

/// Frame of the library (Engine 51): sections Home, Movies, Shows, Library, Search. tvOS: tabs at the top (`TabView`,
/// plus "Settings", which opens the settings); iPhone: pills at the top (the system tab bar would need a stack
/// of its own per tab, but the path `ui.path` is one, control and restoration depend on it);
/// iPad and Mac: the sidebar picks the section. Typing into search (iOS, Mac) shows the grid with the results.
/// IDs: `search`, `title:<id>`, `range:<name>` (pills).
struct LibraryList: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @FocusState private var focus: String?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    #endif
    #if os(tvOS)
    /// Sections already visited, with the server and profile they belong to: they stay built (`Kept`)
    @State private var visited: Set<AppUI.LibrarySection> = []
    @State private var visitedFor = ""
    private var owner: String { "\(server.entered?.key ?? "")|\(ui.titleList.profile ?? "")" }
    #endif

    var body: some View {
        #if os(tvOS)
        TabView(selection: selectedTab) {
            ForEach(AppUI.LibrarySection.allCases) { b in
                content(b).tabItem { Text(b.name) }.tag(b.rawValue)
            }
            SettingsTab().tabItem { Text(ui.profile.isChild ? "For Parents" : "Settings") }.tag(Self.settings)
        }
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(.dark)
        .onChange(of: "\(owner)|\(ui.range.rawValue)", initial: true) {
            if visitedFor != owner { visited = []; visitedFor = owner }
            visited.insert(ui.range)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in visited = [ui.range] }
        #else
        let l = ui.titleList
        Group {
            if ui.range == .start, l.search.isEmpty { StartPageView() } else { LibraryTiles(section: ui.range) }
        }
        #if os(iOS)
        .safeAreaInset(edge: .top, spacing: 0) { if width != .regular { SectionPills() } }
        .toolbarColorScheme(.dark, for: .navigationBar)
        // No colored accent (design): buttons, menus and bar in text color
        .tint(Palette.text)
        // Small title: the large one would sit over the page header (title, hero)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle(server.entered?.name ?? String(localized: "Library"))
        .searchable(text: Binding { l.search } set: { ui.typeSearch($0) }, prompt: "Search Titles")
        .preferredColorScheme(.dark)
        #endif
    }

    #if os(tvOS)
    static let settings = "settings"

    /// Tab: section, or "Settings". tvOS selects a tab as soon as it has the focus, so selecting must not open anything:
    /// the settings used to open here, and closing them put the focus back on the tab, which opened them again.
    private var selectedTab: Binding<String> {
        Binding { ui.isSettingsTab ? Self.settings : ui.range.rawValue } set: { new in
            if new == Self.settings {
                ui.isSettingsTab = true
            } else if let b = AppUI.LibrarySection(rawValue: new) {
                ui.range = b
            }
        }
    }

    /// The chosen tab, and those visited before: coming back to one does not build it again. Hidden they compute nothing
    /// (`Kept`; four grids side by side once computed every change of the list four times). Not kept: the search, whose list is
    /// another one each time, and everything of a child, where nothing may appear that was blocked meanwhile.
    @ViewBuilder private func content(_ b: AppUI.LibrarySection) -> some View {
        let active = b == ui.range
        if active || (visited.contains(b) && visitedFor == owner && b != .search && !ui.profile.isChild) {
            if b == .start { StartPageView(active: active) } else { LibraryTiles(section: b, active: active) }
        } else {
            Color.clear
        }
    }
    #endif

    private var list: some View {
        let l = ui.titleList
        @Bindable var list = l
        return ScrollViewReader { scroll in
        List {
            if let m = l.message { Text(m).foregroundStyle(Color.warningText) }
            ForEach(l.items, id: \.id) { t in
                NavigationLink(value: AppUI.Target.title(t.id)) {
                    TitleLine(t: t)
                }
                .controllable("title:\(t.id)", focus: $focus)
                .id("title:\(t.id)")
                .onAppear { if t.id == l.items.last?.id { Task { await l.load(server, new: false) } } }
            }
            if l.loading { ProgressView() }
            if let total = l.total, !l.loading {
                Text("\(l.items.count) of \(total)").font(.caption).foregroundStyle(.secondaryText)
            }
        }
        #if !os(tvOS)
        // Make the control's selection visible. Not on tvOS: scrollTo throws the focus engine off
        // track there (afterwards no focus request arrives any more); the focus scrolls the list itself.
        .onChange(of: ui.selection) { _, id in if let id { withAnimation { scroll.scrollTo(id, anchor: .center) } } }
        #endif
        }
        .navigationTitle(server.entered?.name ?? String(localized: "Library"))
        .searchable(text: $list.search, prompt: "Search Titles")
        .task(id: l.queryKey) {
            // While typing: wait briefly, then query again (not if the control has already loaded)
            guard !l.current else { return }
            if l.loadedFor != nil { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await l.loadIfNeeded(server)
        }
        .focusSync($focus)
    }
}

private struct TitleLine: View {
    let t: TitleSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t.title).foregroundStyle(t.available ? Color.primary : Color.secondaryText)
            if let d = Self.details(t) { Text(d).font(.caption).foregroundStyle(.secondaryText) }
        }
    }

    /// Year, runtime, reachability (with reason: image missing, being copied, source gone); also for `get_view`.
    static func details(_ t: TitleSummary) -> String? {
        let parts = [t.year.map(String.init), (t.runtime ?? t.runtimeExpected).map { TimeFormat.duration($0) }, t.available ? nil : Availability.short(t.availableReason), t.damaged == true ? Damaged.short : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension TitleSummary {
    var details: String? { TitleLine.details(self) }
}

// MARK: - Title

/// A title with its versions: technical data per version and playability per track on this device, playback,
/// Continue Watching from the server's position. IDs: `next:<file>`, `play:<file>`.
struct TitleView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSession.self) private var session
    @Environment(AppSettings.self) private var settings
    @Environment(AppUI.self) private var ui
    let id: String
    @FocusState private var focus: String?
    /// Technology and identification below the header are built
    @State private var lowerPart = Self.lowerPartAfterMs == 0

    var body: some View {
        let s = ui.titleState(id)
        ScrollViewReader { scroll in
            list(s, scroll)
                // Control `activate matching_hint`: the same as the button (scroll, then focus), also on iOS and
                // macOS, where a focus request alone does not scroll (Engine 34: the candidate rows never appeared otherwise)
                .onChange(of: ui.matchingJump) { _, z in if z?.title == id { checkMatching(s, scroll) } }
                #if os(tvOS)
                // Focus request from the control (`focus`, `selection`): scroll to the row first, then `focusSync` sets the
                // focus. tvOS discards a focus on a row not yet created (finding Apple TV 15, run J:
                // evidence:0, candidate:0 and matching_confirm remained unreachable, the focus stayed on Play)
                .onChange(of: ui.focusTarget) { _, z in if let z { scroll.scrollTo(z, anchor: .center) } }
                // Asked for before the lower part was there
                .onChange(of: lowerPart) { if let z = ui.focusTarget { scroll.scrollTo(z, anchor: .center) } }
                #endif
        }
        .sheet(isPresented: Bindable(s).isChangeMatchingOpen) { ChangeMatchingView(snapshot: s) }
    }

    /// Doubts about the matching at the top of the page: jumps to the Identification section (it lies below all versions;
    /// with the remote otherwise 15 or more steps). Focus afterwards on the first candidate, otherwise "Change …".
    private func checkMatching(_ s: TitleState, _ scroll: ScrollViewProxy) {
        let target = (ui.reviewList.item(id)?.candidates?.isEmpty == false) ? "candidate:0"
            : server.canMaintain == true ? "matching_change" : "evidence:0"
        withAnimation { scroll.scrollTo(target, anchor: .center) }
        Task {
            // The row only comes into being when scrolled to; tvOS discards the focus on a row not yet created
            for ms in [120, 300, 600] {
                try? await Task.sleep(for: .milliseconds(ms))
                if focus == target { return }
                focus = target
            }
        }
    }

    /// Notes in the header below the buttons: not available (with reason) and check identification. Below the large header
    /// they were outside the picture (Engine 51)
    private func headerHints(_ s: TitleState, _ t: Title, _ scroll: ScrollViewProxy) -> AnyView? {
        let z = ui.profile.isChild ? nil : matchingHint(s, t, scroll)
        let damaged = Damaged.text(s.selectedVersion)
        let encrypted = EncryptedDisc.isAlone(t.variants)
        guard s.notAvailable != nil || damaged != nil || encrypted || z != nil else { return nil }
        return AnyView(VStack(alignment: .leading, spacing: 12) {
            if let g = s.notAvailable {
                Label(Availability.text(g.isEmpty ? nil : g), systemImage: Availability.symbol(g))
                    .font(AppFont.sideLine)
                    .foregroundStyle(Color.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    // Dark backing: otherwise the warning color sits directly on the background image (audit)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.reason.opacity(0.8)))
                    .identifier("not_available")
            }
            if let damaged {
                Label(damaged, systemImage: Damaged.symbol)
                    .font(AppFont.sideLine)
                    .foregroundStyle(Color.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.reason.opacity(0.8)))
                    .identifier("file_damaged")
            }
            if encrypted {
                Label(EncryptedDisc.text, systemImage: "lock")
                    .font(AppFont.sideLine)
                    .foregroundStyle(Color.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.reason.opacity(0.8)))
                    .identifier("disc_encrypted")
                ForEach(s.otherDiscs.filter { ui.approval.visible($0.id) }, id: \.id) { o in
                    Button { ui.showTitle(o.id) } label: { Label(EncryptedDisc.offer(o), systemImage: "play.circle").font(AppFont.sideLine) }
                        .buttonStyle(VersionStyle(selected: false))
                        .controllable("other_disc:\(o.id)", focus: $focus)
                }
            }
            if let z { z }
        })
    }

    /// Note "Check identification" in the header below the buttons (previously its own row below the header; with the large header
    /// of the new UI it was outside the picture)
    private func matchingHint(_ s: TitleState, _ t: Title, _ scroll: ScrollViewProxy) -> AnyView? {
        guard let z = MatchingSection.doubts(t.identity) else { return nil }
        let best = MatchingSection.doubtCandidate(ui.reviewList.item(id))
        return AnyView(
            Button { checkMatching(s, scroll) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "questionmark.circle").accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(z)
                        // The best candidate with its best reason: on the TV you see without scrolling there
                        // whether it is worth it (Engine 34)
                        if let best { Text(best).font(AppFont.sideLine) }
                    }
                }
                .font(AppFont.sideLine)
                .foregroundStyle(Color.warningText)
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(VersionStyle(selected: false))
            .accessibilityHint(String(localized: "Jumps to the identification with evidence and candidates."))
            .controllable("matching_hint", focus: $focus)
            // Fetch the checklist for this title already here (the Identification section lies far down)
            .task(id: id) { await ui.reviewList.loadIfNeeded(server, title: id) }
        )
    }

    /// "Chapters" button in the header: expand the version's chapter list, scroll there, focus on its header
    private func showChapters(_ s: TitleState, _ file: String, _ scroll: ScrollViewProxy) {
        s.chaptersOpen = true
        let target = "chapter_list:\(file)"
        withAnimation { scroll.scrollTo(target, anchor: .top) }
        Task {
            for ms in [120, 300, 600] {
                try? await Task.sleep(for: .milliseconds(ms))
                if focus == target { return }
                focus = target
            }
        }
    }

    private func list(_ s: TitleState, _ scroll: ScrollViewProxy) -> some View {
        List {
            if let m = s.message ?? s.noticeWhilePlaying { Text(m).foregroundStyle(Color.warningText) }
            if let t = s.title, let u = Optional(ui.approval.verdict(t)), !ui.approval.shows(u) {
                // Age rating: no poster, no texts, no versions; only name, reason and unlock with PIN
                LockedSection(title: t, verdict: u)
            } else if let t = s.title {
                // Header per design (poster, meta, badges, buttons, version picker, audio/subtitles/identification) without
                // row background, above the page's background layer
                Section {
                    DetailHeader(snapshot: s, title: t, focus: $focus, onPlay: { f, fromPoint in startPlaying(s, f, fromPoint: fromPoint) },
                               showChapters: { file in showChapters(s, file, scroll) },
                               hint: headerHints(s, t, scroll))
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        #if os(tvOS)
                        .focusSection()
                        #endif
                }
                // A child gets the film and nothing about its technology. It lies below the screen and follows after the first pictures
                if !ui.profile.isChild, lowerPart {
                if let dvd = s.convert {
                    TranscodeCard(snapshot: s, dvd: dvd, focus: $focus) { f in startPlaying(s, f, fromPoint: s.resumePosition(f.id)) }
                }
                if let f = s.selectedVersion, let a = CompanionAudio.limitedChoice(f.tech.audio, language: settings.audioTrackLanguage) {
                    SoundCard(snapshot: s, file: f, track: a, focus: $focus)
                }
                // Technical data, chapters, tracks and storage locations of the chosen version (Play is in the header)
                if let f = s.selectedVersion {
                    VersionSection(file: f, title: id, resumePosition: s.resumePosition(f.id), hasStatus: s.snapshot(forValue: f.id) != nil, chapters: s.chapters[f.id] ?? [],
                                chaptersOpen: Bindable(s).chaptersOpen, focus: $focus) { fromPoint in
                        startPlaying(s, f, fromPoint: fromPoint)
                    }
                    .id("version_part:\(f.id)")
                }
                if t.variants.isEmpty { Text("No version.").foregroundStyle(.secondaryText) }
                MatchingSection(snapshot: s, title: t, focus: $focus, scroll: scroll)
                }
            } else if s.message == nil {
                ProgressView()
            }
        }
        .titleHeader(s.header)
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background {
            BackgroundLayer(titleID: id, hasBackground: s.title?.images?.backdrop != nil,
                             posterID: s.title?.images?.poster.flatMap(PosterCache.series(off:)) ?? id, kind: .detail)
                .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        #if os(iOS)
        .toolbarColorScheme(.dark, for: .navigationBar)
        // No colored accent (design): buttons, menus and bar in text color
        .tint(Palette.text)
        // Small title: the large one would sit over the page header (title, hero)
        .navigationBarTitleDisplayMode(.inline)
        #elseif os(tvOS)
        // The title stands large in the header; the bar above it repeated it (design: no bar)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .escBack()
        // Observe recognition tasks per file with image tracks (maintain rights), at page level: the section
        // `RecognitionSection` is a row of the List and only appears when scrolled to (TextRecognition.swift)
        .task(id: (server.canMaintain == true ? "p:" : "-:") + s.variants.map(\.id).joined(separator: ",")) {
            let files = s.variants.filter { !TextRecognition.imageTracks($0).isEmpty }
            guard server.canMaintain == true, !files.isEmpty else { return }
            let tasks = files.map { f in Task { await RecognitionObserver(file: f, server: server, ui: ui).runLoop() } }
            await withTaskCancellationHandler {
                for a in tasks { await a.value }
            } onCancel: {
                for a in tasks { a.cancel() }
            }
        }
        .task {
            // Not while the page moves in
            guard !lowerPart else { return }
            try? await Task.sleep(for: .milliseconds(Self.lowerPartAfterMs))
            lowerPart = true
        }
        .task {
            s.assume(ui.continueWatching.statuses[id])
            if server.isChild?() != true { s.showStored(server) }
            // The stored title is on screen: its focus does not wait for the server
            let early = Task { await startFocus(s) }
            if ui.watchlist.snapshot == .unknown { Task { await ui.watchlist.loadIfStale(server, list: ui.titleList) } }
            await s.loadIfNeeded(server)
            await s.refreshStatus(server)
            Task { await s.loadChapters(server) }
            await s.loadOtherDiscs(server)
            await early.value
            await startFocus(s)
        }
        .focusSync($focus)
    }

    #if os(tvOS)
    private static let lowerPartAfterMs = 300
    #else
    private static let lowerPartAfterMs = 0
    #endif

    /// Started: the focus goes straight to Continue Watching (otherwise to the first Play button). tvOS sets the
    /// first focus itself to the topmost button (the heart, if the server has a watchlist; it does not depend on
    /// `focus`, which is nil then); if the position belongs to a later version, go there as long as nobody has moved the
    /// focus yet (it is still on the first button of the page).
    private func startFocus(_ s: TitleState) async {
        let earliest = s.variants.first.map { s.resumePosition($0.id) != nil ? "continue:\($0.id)" : "play:\($0.id)" }
        let started = s.variants.first(where: { s.resumePosition($0.id) != nil && Playability($0.tech).variant }).map({ "continue:\($0.id)" })
        #if os(tvOS)
        let next = started ?? earliest
        #else
        let next = started
        #endif
        guard ui.focusTarget == nil, s.title != nil, let target = next else { return }
        // The button takes the focus once it is laid out, usually with the next picture
        for _ in 0..<4 {
            guard focus == nil || focus == earliest, focus != target else { return }
            try? await Task.sleep(for: .milliseconds(50))
            if focus == nil || focus == earliest { focus = target }
        }
    }

    /// Control (`toActivate` matching_hint): like the button
    static func matchingHintTarget(_ ui: AppUI, _ id: String, may: Bool) -> String {
        (ui.reviewList.item(id)?.candidates?.isEmpty == false) ? "candidate:0" : may ? "matching_change" : "evidence:0"
    }

    static func heading(_ t: Title) -> String {
        t.identity.year.map { "\(t.identity.title) (\($0))" } ?? t.identity.title
    }

    /// Header of the detail page and the player. Episodes with an episode title: the episode title as heading, "Show · S01E02"
    /// below it (task Engine 31, item 3: on the iPhone "Hafenamt Lindholm S01E02 (2022)" was truncated in the bar
    /// and the episode title was missing). Movies and episodes without episode title: `heading` without subline.
    struct Header: Equatable {
        var title: String
        var subLine: String?
    }

    static func header(_ t: Title) -> Header {
        header(series: t.identity.series, episodeTitle: t.metadata?.episodeTitle, otherwise: heading(t))
    }

    /// `episodeTitle` from the metadata (app language) takes precedence over the one from the matching
    static func header(series: SeriesReference?, episodeTitle: String?, otherwise: String) -> Header {
        let f = (episodeTitle ?? series?.episodeTitle)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let series, !f.isEmpty else { return Header(title: otherwise, subLine: nil) }
        return Header(title: f, subLine: "\(series.title) · \(Series.short(series))")
    }

    private func startPlaying(_ s: TitleState, _ f: File, fromPoint: Double?) {
        Task { await playNow(s, f, fromPoint: fromPoint) }
    }

    private func playNow(_ s: TitleState, _ f: File, fromPoint: Double?) async {
        await Self.startPlaying(s, f, fromPoint: fromPoint, server: server, session: session, engine: engine, settings: settings,
                          ui: ui)
    }

    /// Playing a version (detail page, "Play" button in the start page header)
    static func startPlaying(_ s: TitleState, _ f: File, fromPoint: Double?, server: ServerConnection, session: AppSession, engine: PlaybackEngine,
                       settings: AppSettings, ui: AppUI) async {
        // Before the first playback of this launch: setup note while it is open (waits for "Later" or "Done")
        // Not available: check fresh first (file back?), otherwise the clear message, without negotiation and stream
        if s.notAvailable != nil {
            await s.reload(server)
            if let g = s.notAvailable {
                s.noticeWhilePlaying = Availability.text(g.isEmpty ? nil : g)
                return
            }
        }
        await ui.setup.beforePlayback()
        do {
            try await LibraryPlayback.startPlaying(title: s.id, file: f.id, fromPoint: fromPoint, server: server, session: session, engine: engine,
                                          settings: settings)
            s.noticeWhilePlaying = nil
        } catch let f as ControlError where f.code == "transcode_required" {
            // The card is already on the page (or comes with the freshly loaded title); afterwards play by itself
            ui.jobs.playAfterTranscoding.insert(s.id)
            await s.reload(server)
            s.noticeWhilePlaying = s.convert == nil ? ErrorText.display(f) : nil
        } catch let f as ControlError where f.code == KidsTime.askedCode || f.code == "kids_time_over" {
            // The question or the goodbye is on the screen (KidsTimeViews.swift)
            s.noticeWhilePlaying = nil
        } catch {
            s.noticeWhilePlaying = ErrorText.display(error)
        }
    }
}

private struct VersionSection: View {
    @Environment(AppSession.self) private var session
    let file: File
    var title: String?
    let resumePosition: Double?
    let hasStatus: Bool
    var chapters: [CineviaProtocol.ChapterInfo] = []
    var chaptersOpen: Binding<Bool>
    let focus: FocusState<String?>.Binding
    let onPlay: (Double?) -> Void

    var body: some View {
        let s = Playability(file.tech)
        Section {
            if !chapters.isEmpty {
                ChapterSection(file: file.id, chapters: chapters, canPlay: s.variant, open: chaptersOpen, focus: focus) { onPlay($0) }
            }
            // Technical data as labeled rows; identifiers as in get_view: technical:<file>:<field>
            #if os(tvOS)
            // One focusable row instead of many mute ones: over a tall block without focus, the "up" key found nothing from
            // the tracks and did not scroll (run AQ, open items 2a (4); FocusTests.testDetailPageDownAndUp)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(TechLines.lines(file.tech)) { z in
                    LabeledContent(z.name, value: z.value)
                        .identifier("technical:\(file.id):\(z.id)")
                }
            }
            .focusable()
            #else
            ForEach(TechLines.lines(file.tech)) { z in
                LabeledContent(z.name, value: z.value)
                    .identifier("technical:\(file.id):\(z.id)")
            }
            #endif
            // Identifiers as in get_view: track:<file>:<track>
            ForEach([s.video].compactMap { $0 } + s.audio + s.subtitles) { sp in
                TrackRow(track: sp).controllable("track:\(file.id):\(sp.id)", focus: focus)
            }
            // Have a file's image tracks recognized as text (maintain rights, TextRecognition.swift)
            RecognitionSection(file: file, title: title, focus: focus)
        } header: {
            Text(Self.header(file)).foregroundStyle(.secondaryText)
        } footer: {
            // All storage locations (hard links, copies in several sources), the active one marked
            VStack(alignment: .leading, spacing: 2) {
                ForEach(file.locations, id: \.id) { o in
                    Text(StorageLocations.name(o) + (file.locations.count > 1 || !o.reachable
                         ? " · " + StorageLocations.state(o, file: file, session: session) : ""))
                        .foregroundStyle(o.reachable ? Color.secondaryText : Color.warningText)
                }
                if session.fileID == file.id, let w = session.locationChange { Text("Location change: \(w)").foregroundStyle(Color.warningText) }
            }
        }
    }

    /// Container, role, duration, size, bitrate, chapters; also for `get_view`.
    static func header(_ file: File) -> String {
        let t = file.tech
        var parts = [file.label ?? t.container.rawValue.uppercased()]
        if file.role != .original { parts.append(file.role.rawValue) }
        if let d = t.duration { parts.append(TimeFormat.duration(d)) }
        if let g = file.size { parts.append(g.formatted(.byteCount(style: .file))) }
        if let b = t.bitrate { parts.append("\((Double(b) / 1e6).formatted(.number.precision(.fractionLength(1)))) Mbit/s") }
        if let k = t.chapterCount { parts.append(String(localized: "\(k) chapters")) }
        return parts.joined(separator: " · ")
    }
}

extension File {
    var headerText: String { VersionSection.header(self) }
}

private struct TrackRow: View {
    let track: Playability.MediaTrack

    var body: some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(.secondaryText).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text([track.language, track.text].compactMap { $0 }.joined(separator: " · "))
                if let h = track.hint {
                    Text(h).font(.caption).foregroundStyle(track.canPlay ? Color.secondaryText : Color.warningText)
                }
            }
            Spacer()
            Image(systemName: track.canPlay ? "checkmark.circle" : "xmark.circle")
                .foregroundStyle(track.canPlay ? Color.green : Color.warningText)
                .accessibilityLabel(track.canPlay ? String(localized: "playable") : String(localized: "unplayable"))
        }
        #if os(tvOS)
        // Focusable so that the remote scrolls down to the last track
        .focusable()
        #endif
        // one element: otherwise the symbol image carries the identifier ("checkmark.circle")
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch track.kind {
        case "video": "film"
        case "audio": "speaker.wave.2"
        default: "captions.bubble"
        }
    }
}

// MARK: - tvOS: Tiles, PIN

/// Six boxes for the pairing code, below them the remaining time of the request.
struct PINDisplay: View {
    let code: String
    let validUntil: Date?
    /// Grows with the text size (Dynamic Type)
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = Self.baseSize

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                ForEach(0..<6, id: \.self) { i in
                    let digit = i < code.count ? String(code[code.index(code.startIndex, offsetBy: i)]) : ""
                    Text(digit)
                        .font(.system(size: size, weight: .semibold, design: .monospaced))
                        .frame(width: size * 1.2, height: size * 1.5)
                        .background(RoundedRectangle(cornerRadius: 10).stroke(i == code.count ? Color.accentColor : Color.secondaryText,
                                                                              lineWidth: i == code.count ? 3 : 1))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Code")
            .accessibilityValue(code.isEmpty ? String(localized: "empty") : code.map { String($0) }.joined(separator: " "))
            .identifier("pin")
            if let validUntil {
                TimelineView(.periodic(from: .now, by: 1)) { k in
                    let rest = Int(validUntil.timeIntervalSince(k.date).rounded())
                    Text(rest > 0 ? String(localized: "Code valid for \(TimeFormat.text(Double(rest)))") : String(localized: "Request expired – please request again"))
                        .font(.caption).foregroundStyle(rest > 0 ? Color.secondaryText : Color.warningText)
                        .identifier("code_rest")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    #if os(tvOS)
    static let baseSize: CGFloat = 56
    #else
    static let baseSize: CGFloat = 28
    #endif
}

/// Content that stands still while its section is hidden: it keeps the view it last had and depends on nothing but the section.
/// The sections share one list (`AppUI.titleList`), whose filter changes with the section. Other platforms show one section only.
/// `state` names everything the content shows that can change while it is hidden: if it is the same on coming back, the view
/// stays as it is (comparing some hundred unchanged tiles took the Apple TV 90 ms).
struct Kept<Content: View>: View {
    @Environment(AppUI.self) private var ui
    let section: AppUI.LibrarySection
    let state: () -> Int
    @ViewBuilder let content: () -> Content
    #if os(tvOS)
    private final class Last { var view: AnyView?; var state = 0; var active = false }
    @State private var last = Last()

    var body: some View {
        // Asked here and not handed in: on a change this view may be computed before its parent, with the list of the other section
        let active = ui.range == section
        if active || last.view == nil {
            // Always computed, so that this view depends on what the content reads
            let new = content(), now = state()
            if last.active || last.view == nil || last.state != now { last.view = AnyView(new) }
            last.state = now
        }
        last.active = active
        return last.view
    }
    #else
    var body: some View { content() }
    #endif
}

/// Library as tiles (all platforms): row "Continue Watching", below it movies and shows as posters.
/// tvOS: focus with the Siri Remote, card style. iPad/iPhone: touch. Mac: pointer, arrow keys and Return
/// (selection = `ui.selection`). IDs as in `get_view`: `continueWatching:<title>`, `title:<id>`, `series:<key>`.
/// Library as tiles: holds the focus and syncs it (start focus, focus requests from the control, after a
/// setup card). The body is small; the grid (`TileGrid`) does not depend on the focus (docs/offen.md 0i).
struct LibraryTiles: View {
    @Environment(AppUI.self) private var ui
    /// Section shown, and whether it is on screen (tvOS keeps visited ones)
    let section: AppUI.LibrarySection
    var active = true
    @FocusState private var focus: String?
    /// tvOS: tile set by the start focus (as long as the focus stays there, it may move up)
    @State private var initialFocus: String?

    private var firstTile: String? { TileGrid.firstTile(ui) }

    var body: some View {
        TileGrid(section: section, active: active, focus: $focus)
            .equatable()
        #if os(tvOS)
        // Start focus on the first tile (otherwise it is on nothing, and "down" hits the tile below the search)
        // The grid loads before Continue Watching; if the focus is still on the set start, it moves to the new first
        // tile (otherwise it stayed in the grid and Continue Watching including the header had scrolled out of view).
        .task(id: firstTile) {
            // Empty only on the first focus after launch; later it is in the tab bar and stays there
            let emptyAllowed = !ui.initialFocusAssigned
            guard active, (focus == nil && emptyAllowed) || (focus != nil && focus == initialFocus), ui.focusTarget == nil,
                  let k = firstTile else { return }
            try? await Task.sleep(for: .milliseconds(150))
            if (focus == nil && emptyAllowed) || (focus != nil && focus == initialFocus) {
                focus = k; initialFocus = k; ui.initialFocusAssigned = true
            }
        }
        // After a setup card (full screen) tvOS puts the focus somewhere (search, grid). Below the card
        // nobody could choose: so to the first tile if the library is on top.
        .onChange(of: ui.setup.map == nil) { _, isOff in
            guard active, isOff, ui.path.last == .library, !ui.settings else { return }
            // tvOS restores a focus itself after closing, at varying times; reapply for up to 1.2 s
            Task { @MainActor in
                for _ in 0..<3 {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard let k = firstTile, focus != k else { continue }
                    focus = k
                    initialFocus = k
                }
            }
        }
        #endif
        .focusSync($focus, active: active)
    }
}

/// Library grid: header, Continue Watching, watchlist, tiles. Does not hold the focus itself (that lives in
/// `LibraryTiles`) and is `Equatable`: a focus change does not recompute this body with all tiles
/// (docs/offen.md 0i, stutter while scrolling). It is recomputed when list, size or environment change.
private struct TileGrid: View, Equatable {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let section: AppUI.LibrarySection
    let active: Bool
    let focus: FocusState<String?>.Binding
    /// Measured width; until then that of the window, so that the first layout already has the right number of columns (a second
    /// one with another number builds all tiles again, on every change of the section)
    @State private var measured: CGFloat?
    private var width: CGFloat { measured ?? max(300, ui.size.width - 2 * Self.rand - Self.safe) }
    #if os(tvOS)
    /// Overscan margin of the system, 80 pt on each side
    private static let safe: CGFloat = 160
    #else
    private static let safe: CGFloat = 0
    #endif
    /// Pages that scrolling after launch loaded for the remembered tile (at most ten)
    @State private var scrollLoadedMore = 0

    /// The focus is a binding to `LibraryTiles`; it does not count (otherwise every press would recompute the body)
    nonisolated static func == (a: Self, b: Self) -> Bool { a.active == b.active && a.section == b.section }
    #if os(tvOS)
    /// tvOS: the grid shows this many tiles; it grows by `step` when the focus approaches the end.
    /// On every press the focus engine evaluates the focus regions of all tiles in the grid, including those not yet
    /// created (`_UIFocusRegionEvaluator`, occlusions recursively): with 9055 tiles 5.5 s per press on the main thread,
    /// with 660 tiles smooth (catalog load, task Engine 25 item 3).
    @State private var limit = Self.step
    static let step = TileGridStep.step
    #endif

    #if os(tvOS)
    /// Design: 9 columns in 1740 pt, 24 pt spacing (rows 30)
    static let baseWidth: CGFloat = 172
    static let distance: CGFloat = 24
    #elseif os(macOS)
    static let baseWidth: CGFloat = 150
    static let distance: CGFloat = 20
    #else
    static let baseWidth: CGFloat = 120
    static let distance: CGFloat = 16
    #endif
    /// Tiles get wider with the text size (Dynamic Type) so that the name and the line below stay readable;
    /// at most half the width (two columns)
    @ScaledMetric(relativeTo: .caption) private var desiredWidth: CGFloat = Self.baseWidth
    private var tileWidth: CGFloat { min(desiredWidth, max(Self.baseWidth, (width - Self.distance) / 2)) }

    private static let top = "library_top"
    private var columns: Int { max(2, Int((width + Self.distance) / (tileWidth + Self.distance))) }

    /// Scrolling ended: remember the topmost visible tile of the grid (tvOS: the one with the focus). If a tile of the
    /// first row is at the top (or none), "at the very top" applies: that way header and Continue Watching stay visible after relaunch.
    private func rememberScrollPosition(_ all: [LibraryEntry]) {
        let wh = ui.restoration
        guard wh.scrollTarget == nil else { return }  // do not overwrite before restoring
        #if os(tvOS)
        let f = ui.focus
        let i = f.flatMap { id in all.prefix(limit).firstIndex { $0.id == id } }
        #else
        let amount = wh.visibleTiles
        let i = amount.isEmpty ? nil : all.firstIndex { amount.contains($0.id) }
        #endif
        let up = i.flatMap { $0 < columns ? nil : all[$0].id }
        wh.visibleTop = up
        wh.rememberLibrary(ui.titleList, up: .some(up))
    }

    /// After launch: scroll to the remembered tile as soon as the list has it (with search, load up to ten more pages);
    /// tvOS scrolls there first (otherwise the LazyVGrid does not create the tile) and then sets the focus there
    private func scrollToTarget(_ all: [LibraryEntry], scroll: ScrollViewProxy) async {
        let wh = ui.restoration, l = ui.titleList
        guard let target = wh.scrollTarget, l.current, !l.loading else { return }
        if let i = all.firstIndex(where: { $0.id == target }) {
            #if os(tvOS)
            if i >= limit { limit = (i / Self.step + 1) * Self.step }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            // Scroll there first: otherwise the LazyVGrid does not create the tile, and tvOS discards the focus on it
            // (it then landed at the top on the server choice). Then set the focus and check whether it arrived.
            for attempt in 1...4 {
                scroll.scrollTo(target, anchor: .center)
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if ui.focusTarget == target {
                    // The same value does not trigger onChange: clear first, wait one pass
                    ui.focusTarget = nil
                    try? await Task.sleep(for: .milliseconds(50))
                }
                ui.focusTarget = target
                for _ in 0..<10 {
                    try? await Task.sleep(for: .milliseconds(100))
                    if ui.focus == target {
                        wh.scrollingDone("fokus \(target) (tile \(i + 1) of \(all.count), attempt \(attempt))")
                        return
                    }
                }
                guard !Task.isCancelled else { return }
            }
            wh.scrollingDone("focus missed \(target) (is on \(ui.focus ?? "nothing"))")
            #else
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            scroll.scrollTo(target, anchor: .top)
            wh.visibleTop = target
            wh.scrollingDone("gerollt \(target) (tile \(i + 1) of \(all.count))")
            #endif
            return
        }
        if l.isSearching, l.next != nil, scrollLoadedMore < 10 {
            scrollLoadedMore += 1
            await l.loadSearch(server, new: false)
            return
        }
        wh.scrollingDone("not found: \(target) (\(all.count) tiles)")
    }

    /// First tile without the whole order (that builds an array with all tiles per call)
    static func firstTile(_ ui: AppUI) -> String? {
        let l = ui.titleList
        if l.showsContinueWatching {
            if let e = ui.continueWatching.visible.first { return "continue_watching:\(e.titleID)" }
            if let m = ui.watchlist.visible.first { return "watchlist:\(m)" }
        }
        return l.visible.first?.id
    }

    /// All tiles in reading order (for start focus and arrow keys)
    private var order: [String] {
        let l = ui.titleList, w = ui.continueWatching
        let up = l.showsContinueWatching ? w.visible.map { "continue_watching:\($0.titleID)" } : []
        let watchlistPart = l.showsContinueWatching ? ui.watchlist.visible.map { "watchlist:\($0)" } : []
        return up + watchlistPart + l.visible.map(\.id)
    }

    var body: some View {
        Kept(section: section, state: { state }) { page }
        // Appeared again (back from title, show, playback, another section): only reload what is older than 30 s or has
        // changed through a playback (abgleich.md 16: otherwise progress, watchlist and episodes on every way back)
        .task(id: active) {
            let l = ui.titleList
            if active, l.loadedFor != nil {
                await ui.continueWatching.loadIfStale(server, list: l)
                await ui.watchlist.loadIfStale(server, list: l)
            }
        }
    }

    /// What `page` shows, for `Kept`
    private var state: Int {
        let l = ui.titleList
        var h = Hasher()
        for e in l.visible { h.combine(e.id) }
        h.combine(l.groupedRevision); h.combine(l.queryKey); h.combine(l.formatFilter); h.combine(l.loading); h.combine(l.loadedFor)
        h.combine(l.total); h.combine(l.next == nil); h.combine(l.message); h.combine(l.genresAvailable)
        for g in l.genreButtons { h.combine(g.id); h.combine(g.name); h.combine(g.count) }
        h.combine(columns); h.combine(server.paired); h.combine(server.entered?.name); h.combine(ui.restoration.scrollTarget)
        h.combine(ui.continueWatching.message); h.combine(ui.continueWatching.actionError)
        return h.finalize()
    }

    @ViewBuilder private var page: some View {
        let l = ui.titleList, w = ui.continueWatching
        @Bindable var list = l
        // Location of the stutters (finding 12): every recomputation of this body counts (diagnose ui grid body counter)
        let _ = Fluidity.shared.refreshGrid()
        // Once per body (10,000 titles: age rating filter over all entries)
        let all = l.visible
        #if os(tvOS)
        let visible = all.count > limit ? Array(all.prefix(limit)) : all
        // Load more as soon as a tile 100 before the end appears (a good 16 rows at 6 columns)
        let loadMoreAt = visible.count < all.count ? visible[visible.count - 100].id : nil
        #else
        let visible = all
        #endif
        // Last two rows of a search or genre with further pages
        let nearEnd = l.isSearching && l.next != nil && visible.count == all.count ? Set(all.suffix(2 * columns).map(\.id)) : []
        let wh = ui.restoration
        // After launch to the remembered tile (restore state); retried when the list grows
        let scrollTaskID = wh.scrollTarget.map { "\($0)|\(all.count)|\(l.loading)|\(l.current)" }
        ScrollViewReader { scroll in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                headerLine(list: list)
                if let m = l.message ?? w.message ?? w.actionError { Text(m).foregroundStyle(Color.warningText) }
                if l.showsContinueWatching, !w.visible.isEmpty {
                    Text("Continue Watching").font(.title3).foregroundStyle(.secondaryText)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: Self.distance) {
                            ForEach(w.visible) { e in
                                Tile(titleID: e.titleID, name: e.name, year: e.year, subLine: e.subLine, fraction: e.fraction,
                                       width: tileWidth * 0.9, identifier: "continue_watching:\(e.titleID)", fallback: e.series, focus: focus) {
                                    openItem("continue_watching:\(e.titleID)")
                                }
                                .equatable()
                                .contextMenu { WatchedMenu(titleID: e.titleID, entry: e) }
                            }
                        }
                        .padding(.vertical, Self.distance / 2)
                    }
                    .scrollClipDisabled()
                    .focusArea()
                }
                if l.showsContinueWatching, ui.watchlist.available, !ui.watchlist.visible.isEmpty {
                    let m = ui.watchlist
                    Text("Watchlist").font(.title3).foregroundStyle(.secondaryText)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: Self.distance) {
                            ForEach(m.visible, id: \.self) { id in
                                Tile(titleID: id, name: m.name(id), year: m.year(id), subLine: "", fraction: nil,
                                       width: tileWidth * 0.9, identifier: "watchlist:\(id)", fallback: m.series(id), focus: focus) {
                                    openItem("watchlist:\(id)")
                                }
                                .equatable()
                            }
                        }
                        .padding(.vertical, Self.distance / 2)
                    }
                    .scrollClipDisabled()
                    .focusArea()
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.distance, alignment: .top), count: columns),
                          alignment: .leading, spacing: Self.distance * 1.2) {
                    ForEach(visible) { e in
                        Group {
                            switch e {
                            case .title(let t):
                                Tile(titleID: PosterCache.identifier(t), name: t.title, year: t.year, subLine: Self.subLine(t), fraction: nil, width: nil,
                                       identifier: e.id, isDimmed: !t.available, hint: t.available ? nil : t.availableReason ?? "",
                                       fallback: t.series.map(Series.key), hit: MatchHint.text(t),
                                       matchReason: MatchHint.identifier(t), format: ui.format(t), focus: focus) { openItem(e.id) }
                                    .equatable()
                            case .series(let s):
                                Tile(titleID: s.posterTitleID, name: s.title, year: nil, subLine: s.subLine, fraction: nil,
                                       width: nil, identifier: e.id, batch: true, hit: MatchHint.text(s),
                                       matchReason: MatchHint.identifier(s.bestMatch), focus: focus) { openItem(e.id) }
                                    .equatable()
                            }
                        }
                        .onAppear {
                            // The row at the end (`load_more`) alone is too late: on tvOS it stays just below the focused tile
                            if nearEnd.contains(e.id) { Task { await l.loadMore(server) } }
                            #if os(tvOS)
                            if e.id == loadMoreAt { limit += Self.step; Fluidity.shared.event("raster_growing", "\(limit)") }
                            #endif
                        }
                    }
                }
                #if !os(tvOS)
                .scrollTargetLayout()
                #endif
                .focusArea()
                if l.isSearching, l.current, l.next != nil, visible.count == all.count {
                    ProgressView().frame(maxWidth: .infinity)
                        .identifier("load_more")
                        .task(id: "\(l.queryKey)|\(all.count)") { await l.loadMore(server) }
                } else if l.loading {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if all.isEmpty, !l.loading, l.next == nil, l.loadedFor != nil {
                    if l.search.isEmpty {
                        Text("No titles.").foregroundStyle(.secondaryText)
                    } else {
                        // Empty result list with a note on what the search searches (server from session 30 on: tolerant)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Nothing found for “\(l.search)”.").foregroundStyle(.secondaryText)
                            Text("Search looks at title, original title, series and episodes, cast, director and plot; a small typo is forgiven. Fewer or shorter words find more.")
                                .font(.callout).foregroundStyle(.secondaryText)
                        }
                        .accessibilityElement(children: .combine)
                        .identifier("search_empty")
                    }
                }
            }
            .padding(.horizontal, Self.rand)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                // The same width again is no news: setting it would compute the page a second time
                if abs($0 - 2 * Self.rand - width) > 0.5 { measured = $0 - 2 * Self.rand }
            }
        }
        .uiBackground(Palette.libraryBase)
        // Scroll position for relaunch: visible tiles of the grid (without observation, recomputes nothing)
        #if !os(tvOS)
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.5) { ids in wh.visibleTiles = Set(ids) }
        #endif
        // Measure stutters while scrolling (diagnose "ui", HUD); on tvOS the focus scrolls too
        .onScrollPhaseChange { old, phase in
            Fluidity.shared.scroll(phase.isScrolling)
            let remember = wh.scrollPhase(phase.isScrolling, before: old.isScrolling)
            if phase == .idle, remember { rememberScrollPosition(all) }
        }
        .task(id: scrollTaskID) { await scrollToTarget(all, scroll: scroll) }
        #if !os(tvOS)
        // A new query starts at the top: scrolled far down, the shorter list left an empty page behind
        .onChange(of: l.queryKey) { if wh.scrollTarget == nil { scroll.scrollTo(Self.top, anchor: .top) } }
        #endif
        #if os(tvOS)
        // Focus request from the control (findings 11 and 12): in a small view of its own, so that this body does not depend on
        // `focusTarget` (otherwise every step of the control would recompute the whole grid, in the middle of scrolling)
        .background { FocusTargetScroller(scroll: scroll, columns: columns, section: ui.range, limit: $limit) }
        #endif
        }
        #if !os(tvOS)
        // Measuring large catalogs (control `scroll`): scrolls the AppKit/UIKit scroll view directly like a hand,
        // without view state (a ScrollPosition recomputed the body with all tiles per tick)
        .task(id: ui.scrollJob) {
            guard let a = ui.scrollJob else { return }
            await CatalogLoad.scroll(a)
            // Scrolled directly, SwiftUI reports no scroll phase: remember the position here (list anew, it may have grown).
            // Before clearing the task: that changes the ID of this task and cancels it.
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { rememberScrollPosition(ui.titleList.visible) }
            if ui.scrollJob?.nr == a.nr { ui.scrollJob = nil }
        }
        #endif
        #if os(macOS)
        // Keyboard: arrows move the selection, Return opens, Escape clears it
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand { direction in move(direction) }
        .onKeyPress(.return) {
            guard let a = ui.selection else { return .ignored }
            openItem(a)
            return .handled
        }
        .onExitCommand { ui.selection = nil }
        #endif
        .task(id: l.queryKey) {
            guard !l.current else { return }
            if l.loadedFor != nil { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await l.loadIfNeeded(server)
            // At launch `firstLaunch` already loads Continue Watching (shared or fresh, no second query)
            await w.loadIfStale(server, list: l)
            // The watchlist is secondary (startup sequence): at launch after catalog and Continue Watching
            await StartupSequence.deferred("watchlist")
            await ui.watchlist.loadIfStale(server, list: l)
        }
        #if os(tvOS)
        // New query (search, filter, sorting): again with the first step
        .onChange(of: l.queryKey) { limit = Self.step }
        #endif
    }

    #if os(tvOS)
    static let rand: CGFloat = 8
    #else
    static let rand: CGFloat = 20
    #endif

    /// Year below the poster (design), not reachable with reason (availability)
    static func subLine(_ t: TitleSummary) -> String? {
        let parts = [t.year.map(String.init), t.available ? nil : Availability.short(t.availableReason), t.damaged == true ? Damaged.short : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Library header (design): section and count on the left, format chips and sorting on the right; below on tvOS
    /// in the Search section the search field, then server choice, years and genres
    @ViewBuilder
    private func headerLine(list: TitleList) -> some View {
        @Bindable var list = list
        let b = ui.range
        #if os(tvOS)
        if b == .search {
            HStack(spacing: 16) {
                // Search field instead of .searchable: its keyboard would sit at the top and take the start focus
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.beside)
                TextField("Search Titles", text: $list.search)
                    .autocorrectionDisabled()
                    .focused(focus, equals: "search")
                    .identifier("search")
                    .frame(maxWidth: 760)
                Spacer()
            }
            // First row and full width: down from the tab bar reaches the field. Below the header the focus went to the
            // format chips under the tab and from there to the genres, past the field.
            .focusArea()
        }
        #endif
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 18) {
                headerTitle(list, b)
                Spacer(minLength: 20)
                formatChips(list)
                sortButton(list)
            }
            VStack(alignment: .leading, spacing: 12) {
                headerTitle(list, b)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) { formatChips(list); sortButton(list) }.padding(.vertical, 4)
                }
                .scrollClipDisabled()
            }
        }
        .padding(.top, Self.headerTop)
        .focusArea()
        .id(Self.top)
        if list.genresAvailable == true || server.paired { filterBar(list) }
    }

    @ViewBuilder private func headerTitle(_ list: TitleList, _ b: AppUI.LibrarySection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(b == .search && !list.search.isEmpty ? String(localized: "Results") : b == .start ? String(localized: "Collection") : b.name)
                .font(AppFont.libraryHeader).foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .identifier("library_header")
            Text(heading(list)).font(AppFont.count).foregroundStyle(Palette.secondary2)
                .fixedSize(horizontal: false, vertical: true)
                .identifier("library_count")
        }
    }

    /// Format chips All / 4K UHD / Blu-ray / DVD: only formats the app knows for every title in the list (DVD from
    /// `conversion`, otherwise from loaded titles); the server's list does not name the technical data (offen.md 2b)
    @ViewBuilder private func formatChips(_ list: TitleList) -> some View {
        let formats = ui.formatChips()
        if !formats.isEmpty {
            HStack(spacing: 12) {
                chip(String(localized: "All"), selected: list.formatFilter == nil, identifier: "format:all") { list.formatFilter = nil }
                ReadyRow(formats) { f in
                    chip(f.name, selected: list.formatFilter == f, identifier: "format:\(f.identifier)") {
                        list.formatFilter = list.formatFilter == f ? nil : f
                    }
                }
            }
        }
    }

    private func chip(_ name: String, selected: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            Task { @MainActor in focus.wrappedValue = identifier }
        } label: { Text(name) }
        .buttonStyle(ChipStyle(selected: selected))
        .focused(focus, equals: identifier)
        .identifier(identifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// "Sorted: Recently added" (menu; only with metadata on the server, older ones ignore the sorting)
    @ViewBuilder private func sortButton(_ list: TitleList) -> some View {
        @Bindable var list = list
        if list.genresAvailable == true {
            Menu {
                Picker("Sort Order", selection: $list.criteria.sort) {
                    ForEach([nil] + TitleList.Criteria.sortOrders.filter { $0 != "name" }, id: \.self) { o in
                        Text(TitleList.Criteria.sortOrderName(o)).tag(o)
                    }
                }
            } label: {
                Label(String(localized: "Sorted: \(TitleList.Criteria.sortOrderName(list.criteria.sort))"),
                      systemImage: "arrow.up.arrow.down")
                    .menuID("sort", label: "Sort Order", value: TitleList.Criteria.sortOrderName(list.criteria.sort))
            }
            .accessibilityLabel("Sort Order")
            .accessibilityValue(TitleList.Criteria.sortOrderName(list.criteria.sort))
            .identifier("sort")
            .menuBarButton()
            .focused(focus, equals: "sort")
        }
    }

    #if os(tvOS)
    static let headerTop: CGFloat = 0
    #else
    static let headerTop: CGFloat = 8
    #endif

    /// Sorting, decade and genres (with number of titles). Only with servers with metadata (`GET /genres`); older ones
    /// ignore the parameters, the selection would do nothing there. Identifiers `sort`, `jahre`, `genre:<id>`.
    @ViewBuilder
    private func filterBar(_ list: TitleList) -> some View {
        @Bindable var list = list
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                #if os(tvOS)
                // Server choice (stage A): on tvOS in the library, with the name of the shown server, at the front of the bar
                if server.paired, !ui.profile.isChild {
                    Button {
                        ui.serverPicker.open = true
                        ui.settings = true
                    } label: {
                        Label(server.entered?.name ?? String(localized: "Server"), systemImage: "server.rack")
                    }
                    .barButton()
                    .focused(focus, equals: "server_choice_open")
                    .identifier("server_choice_open")
                }
                #endif
                if list.genresAvailable == true {
                Menu {
                    Button("All Years") { list.criteria.yearFrom = nil; list.criteria.yearTo = nil }
                    ForEach(TitleList.Criteria.decades, id: \.self) { j in
                        Button(String(localized: "\(String(j))s")) { list.criteria.yearFrom = j; list.criteria.yearTo = j + 9 }
                    }
                    Button(String(localized: "up to \(String(TitleList.Criteria.decades.last! - 1))")) {
                        list.criteria.yearFrom = nil; list.criteria.yearTo = TitleList.Criteria.decades.last! - 1
                    }
                } label: {
                    Label(list.criteria.yearRangeName, systemImage: "calendar")
                        .menuID("years", label: "Years", value: list.criteria.yearRangeName)
                }
                .accessibilityLabel("Years")
                .accessibilityValue(list.criteria.yearRangeName)
                .identifier("years")
                .menuBarButton()
                .focused(focus, equals: "years")
                GenreButton(name: String(localized: "All Genres"), count: nil, selected: list.criteria.genre == nil,
                           identifier: "genre:all", focus: focus) { list.criteria.genre = nil }
                ForEach(list.genreButtons) { g in
                    switch g.kind {
                    case .disclosure:
                        // Other does not filter itself, it expands its individual genres
                        let open = list.otherExpanded || list.genreButtons.contains { $0.kind == .under }
                        GenreButton(name: g.name, count: nil, selected: false, identifier: "genre:\(g.id)", focus: focus,
                                   disclosure: open) {
                            withAnimation { list.otherExpanded = !open }
                        }
                    case .genre, .under:
                        GenreButton(name: g.name, count: g.count, selected: list.criteria.genre == g.id, identifier: "genre:\(g.id)",
                                   focus: focus) { list.criteria.genre = list.criteria.genre == g.id ? nil : g.id }
                    }
                }
                }
            }
            .padding(.vertical, 6)
        }
        .scrollClipDisabled()
    }

    private func heading(_ l: TitleList) -> String {
        let n = l.shownCountText
        if !l.search.isEmpty { return n }
        if l.criteria.active {
            let genre = l.criteria.genre.map { id in l.genreName(id) ?? id }
            let parts = [genre, l.criteria.yearFrom == nil && l.criteria.yearTo == nil ? nil : l.criteria.yearRangeName].compactMap { $0 }
            return "\(parts.isEmpty ? String(localized: "All Titles") : parts.joined(separator: " · ")) – \(n)"
        }
        // Design: "26 titles" next to the heading (entries: shows count once)
        return n
    }

    private func openItem(_ identifier: String) {
        ui.selection = identifier
        let parts = identifier.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        switch parts[0] {
        case "series": ui.path.append(.series(parts[1]))
        default: ui.path.append(.title(parts[1]))
        }
    }

    #if os(macOS)
    private func move(_ r: MoveCommandDirection) {
        let all = order
        guard !all.isEmpty else { return }
        guard let a = ui.selection, let i = all.firstIndex(of: a) else { ui.selection = all.first; return }
        let up = all.prefix { $0.hasPrefix("continue_watching:") }.count
        var j = i
        switch r {
        case .left: j = i - 1
        case .right: j = i + 1
        case .down: j = i < up ? up + min(i, columns - 1) : i + columns
        case .up: j = i < up ? i : (i - up < columns ? (up > 0 ? min(i - up, up - 1) : i) : i - columns)
        @unknown default: break
        }
        ui.selection = all[max(0, min(all.count - 1, j))]
    }
    #endif
}

extension View {
    /// Button of the header and filter bar: on iOS and macOS `.bordered` (selected `.borderedProminent`), on tvOS
    /// `BarButtonStyle` with its own colors (finding 17, see there).
    @ViewBuilder func barButton(selected: Bool = false) -> some View {
        #if os(tvOS)
        buttonStyle(BarButtonStyle(selected: selected))
        #else
        // Chips of the design (Engine 51): selected white with dark text, otherwise white 12 %, without accent color
        buttonStyle(ChipStyle(selected: selected))
        #endif
    }
}

#if os(tvOS)
/// Button style of the header and filter bar on tvOS (server choice, sorting, years, genres) with its own colors instead of the
/// system style `.bordered`. Finding 17 (Apple TV without the TV switched on): in the screenshot the buttons were
/// white pills without text; background and font of the system style (material, vibrant text) are drawn by the render server,
/// and without a display they came out white or not at all. In the simulator (Debug, release test) and on the TV (finding 16)
/// the text was there. With fixed colors the bar no longer depends on that: without focus white text on dark gray
/// (selected lighter and bold), with focus black on white and enlarged like the system buttons.
struct BarButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View { Content(configuration: configuration, selected: selected) }

    private struct Content: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focus

        var body: some View {
            configuration.label
                .fontWeight(selected ? .bold : .medium)
                .foregroundStyle(focus ? Color.black : Color.white)
                // Numbers and secondary text in the label (`.secondaryText`) stay readable on white: with focus the light version
                .environment(\.colorScheme, focus ? .light : .dark)
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .background(Capsule().fill(focus ? Color.white : Color.white.opacity(selected ? 0.34 : 0.16)))
                .scaleEffect(configuration.isPressed ? 0.97 : focus ? 1.08 : 1)
                .shadow(color: .black.opacity(focus ? 0.35 : 0), radius: focus ? 12 : 0, y: focus ? 6 : 0)
                .animation(.easeOut(duration: 0.15), value: focus)
        }
    }
}
#endif

/// A genre of the filter bar: name and number of titles; highlighted when selected (a second tap clears the selection).
private struct GenreButton: View {
    let name: String
    let count: Int?
    let selected: Bool
    let identifier: String
    let focus: FocusState<String?>.Binding
    /// nil: ordinary genre; otherwise expandable (true = open)
    var disclosure: Bool? = nil
    let action: () -> Void

    var body: some View {
        // The style change (selected/not) gives the button a new identity; without the return the focus on tvOS jumped
        // to the start of the bar (FilterTests).
        let buttonNode = Button {
            action()
            Task { @MainActor in focus.wrappedValue = identifier }
        } label: {
            HStack(spacing: 6) {
                Text(name)
                if let count {
                    #if os(tvOS)
                    Text(verbatim: "\(count)").monospacedDigit().foregroundStyle(selected ? Color.primary : Color.secondaryText)
                    #else
                    Text(verbatim: "\(count)").monospacedDigit().opacity(0.62)
                    #endif
                }
                if let disclosure { Image(systemName: disclosure ? "chevron.left" : "chevron.right").accessibilityHidden(true) }
            }
        }
        buttonNode.barButton(selected: selected)
        .focused(focus, equals: identifier)
        .identifier(identifier)
        .accessibilityLabel(count.map { String(localized: "\(name), \($0) titles") } ?? name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(disclosure.map { $0 ? String(localized: "expanded") : String(localized: "collapsed") } ?? "")
    }
}

#if os(tvOS)
/// Focus request from the control onto a tile of the grid (tvOS). The LazyVGrid creates only tiles near the
/// visible area; tvOS silently discards a focus on a tile not created. Therefore:
/// - more than one row away (from header, filters, Continue Watching, or many rows further): scroll there immediately;
/// - one row further: leave it to the focus engine as with the remote (it scrolls itself); if the focus has not
///   arrived after 200 ms, the tile was not created (finding 12: at the end of the list, two steps in a row
///   missed), then scroll there just barely. `FocusSync` sets the focus again at 330 and 830 ms.
/// A view of its own so that only it depends on `focusTarget`, not the grid's body.
private struct FocusTargetScroller: View {
    @Environment(AppUI.self) private var ui
    let scroll: ScrollViewProxy
    let columns: Int
    let section: AppUI.LibrarySection
    @Binding var limit: Int

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: ui.focusTarget) { _, target in
                guard let target, ui.range == section else { return }
                let all = ui.titleList.visible
                guard let i = all.firstIndex(where: { $0.id == target }) else { return }
                let now = ui.focus.flatMap { f in all.firstIndex { $0.id == f } }
                if i >= limit { limit = (i / TileGridStep.step + 1) * TileGridStep.step }
                if let now, abs(now - i) <= columns {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(200))
                        guard ui.focusTarget == target, ui.focus != target else { return }
                        Fluidity.shared.event("focus_scrolled_to", target)
                        scroll.scrollTo(target)
                    }
                    return
                }
                scroll.scrollTo(target, anchor: .center)
            }
    }
}

/// Button style of the tile: lift with shadow without parallax (design, Engine 51; the parallax stuttered on the Apple TV,
/// finding 16); with `-tile-style card` (Debug, release test) the system's card effect for comparison
private struct TileButtonStyle: ViewModifier {
    func body(content: Content) -> some View {
        if LaunchArguments.useSimpleTiles { content.buttonStyle(SimpleTile()) } else { content.buttonStyle(.card) }
    }
}

/// Default since Engine 51: lifted with shadow (`PosterButtonStyle`, design); before, enlargement with a white border
private typealias SimpleTile = PosterButtonStyle

/// Step size of the tvOS grid (also for `FocusTargetScroller`)
enum TileGridStep {
    static let step = 600
}
#endif

/// Poster tile: the poster is the button, name and line below it. Shows display a stack.
struct Tile: View, Equatable {
    @Environment(AppUI.self) private var ui
    /// Its own focus for the highlight: if the tile reads the grid's focus (`fokus.wrappedValue`), every created tile
    /// depends on it and recomputes on every press (docs/offen.md 0i); this way only the old and the new one
    @FocusState private var hasFocus: Bool
    let titleID: String
    let name: String
    let year: Int?
    let subLine: String?
    let fraction: Double?
    let width: CGFloat?
    let identifier: String
    var isDimmed = false
    /// Not available: reason (`available_reason`, "" = none) as a badge on the poster
    var hint: String? = nil
    var batch = false
    /// Poster if the title has none (episode: that of its show)
    var fallback: String? = nil
    /// Search result: what it was found by (match hint, subtle below the name) and the reason as identifier
    var hit: String? = nil
    var matchReason: String? = nil
    /// Format class top right ("4K", "BD", "DVD"), only if the app knows the technical data
    var format: TechBadges.Format? = nil
    /// Only the poster (row "Recently Added" in the design); VoiceOver still reads the name
    var withoutText = false
    let focus: FocusState<String?>.Binding
    let action: () -> Void

    private var isHighlighted: Bool { hasFocus || ui.selection == identifier }

    /// Equal if everything shown is equal; focus binding and action (opens `identifier`) do not count
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.titleID == b.titleID && a.name == b.name && a.year == b.year && a.subLine == b.subLine && a.fraction == b.fraction
            && a.width == b.width && a.identifier == b.identifier && a.isDimmed == b.isDimmed && a.hint == b.hint
            && a.batch == b.batch && a.fallback == b.fallback && a.hit == b.hit && a.matchReason == b.matchReason
            && a.format == b.format && a.withoutText == b.withoutText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.textSpacing) {
            Button(action: action) {
                PosterImage(titleID: titleID, name: name, year: year, fallback: fallback)
                    .background(Palette.surface2)
                    .overlay(alignment: .bottom) {
                        if let fraction {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(.black.opacity(0.55))
                                    Rectangle().fill(Palette.text).frame(width: g.size.width * fraction)
                                }
                            }
                            .frame(height: 6)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if batch {
                            Image(systemName: "square.stack.fill").foregroundStyle(Palette.text).padding(6)
                                .background(.black.opacity(0.6), in: Circle()).padding(6)
                        } else if let format {
                            FormatBadge(format: format)
                        }
                    }
                    .opacity(isDimmed ? 0.5 : 1)
                    .overlay(alignment: .topLeading) {
                        if let hint {
                            // Part of the button: VoiceOver reads name and subline (accessibilityValue), which names the reason
                            Label(Availability.short(hint.isEmpty ? nil : hint), systemImage: Availability.symbol(hint))
                                .font(.caption2.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.black.opacity(0.75), in: Capsule())
                                .padding(6).accessibilityHidden(true)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
                    #if !os(tvOS)
                    .overlay(RoundedRectangle(cornerRadius: Self.corner).stroke(Palette.text, lineWidth: ui.selection == identifier ? 3 : 0))
                    .contentShape(Rectangle())
                    #endif
            }
            #if os(tvOS)
            .modifier(TileButtonStyle())
            #else
            .buttonStyle(.plain)
            #endif
            #if os(iOS)
            // iPad with pointer (mouse, trackpad): the tile lifts under the pointer as on tvOS under the focus
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: Self.corner))
            .hoverEffect(.lift)
            #endif
            .focused(focus, equals: identifier)
            .focused($hasFocus)
            .identifier(identifier)
            .accessibilityLabel(name)
            .accessibilityValue([format?.name, hit, subLine].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
            // Keyboard selection (Mac) visible to VoiceOver and UI tests
            .accessibilityAddTraits(ui.selection == identifier ? .isSelected : [])
            // Two lines: otherwise truncated with large text (Dynamic Type)
            // Do not hide from VoiceOver: visible but hidden text is itself an audit finding
            if !withoutText {
            Text(name).font(AppFont.posterTitle).lineLimit(2).foregroundStyle(isHighlighted ? Palette.text : Palette.beside)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let hit {
                // Subtle: small text with magnifier, one line. Identifier `match_reason:<reason>:<tile>` (language independent
                // for UI tests); do not hide from VoiceOver (visible, hidden text is an audit finding)
                Label(hit, systemImage: "magnifyingglass")
                    .font(AppFont.posterYear).foregroundStyle(Palette.secondary2).lineLimit(1)
                    .identifier("match_reason:\(matchReason ?? "content"):\(identifier)")
            }
            if !withoutText, let subLine, !subLine.isEmpty {
                Text(subLine).font(AppFont.posterYear).foregroundStyle(Palette.secondary2).lineLimit(2)
            }
        }
        .frame(width: width)
        .onAppear { CatalogLoad.tileAppeared(list: ui.titleList) }
    }

    #if os(tvOS)
    static let corner: CGFloat = 10
    static let textSpacing: CGFloat = 10
    #else
    static let corner: CGFloat = 8
    static let textSpacing: CGFloat = 5
    #endif
}

/// Header of the detail page: poster on the left; on the right year, runtime and age rating badge, genres, episode, original title, texts,
/// director and cast from the metadata. Identifiers `meta:header` and `meta:<field>` as in get_view.
struct TitleHeader: View {
    let id: String
    let title: Title

    #if os(tvOS)
    static let posterWidth: CGFloat = 240
    #elseif os(macOS)
    static let posterWidth: CGFloat = 160
    #else
    static let posterWidth: CGFloat = 120
    #endif
    #if os(iOS)
    static let distance: CGFloat = 16
    #else
    static let distance: CGFloat = 40
    #endif

    var body: some View {
        let m = title.metadata
        let fields = Dictionary(MetadataRows.lines(title).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: Self.distance) {
                PosterImage(titleID: title.images?.poster.flatMap(PosterCache.series(off:)) ?? id, name: title.identity.title,
                           year: title.identity.year, fallback: title.identity.series.map(Series.key), place: "detail")
                    .frame(width: Self.posterWidth)
                    // Decoration: the title is in the heading
                    .accessibilityHidden(true)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 12) {
                    let line = [MetadataRows.year(title).map(String.init), MetadataRows.runtime(title).map { TimeFormat.duration($0) }].compactMap { $0 }
                    if !line.isEmpty || m?.fsk != nil {
                        HStack(spacing: 12) {
                            if !line.isEmpty {
                                Text(line.joined(separator: " · ")).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
                                    .identifier("meta:header")
                            }
                            if let fsk = m?.fsk { FSKBadge(level: fsk) }
                        }
                    }
                    if let g = fields["genres"] { Text(g.value).foregroundStyle(.secondaryText).identifier("meta:genres") }
                    if let f = fields["episode"] { Text(f.value).font(.headline).identifier("meta:episode") }
                    if let o = fields["original_title"] {
                        Text("Original title: \(o.value)").font(.callout).foregroundStyle(.secondaryText).identifier("meta:original_title")
                    }
                    #if !os(iOS)
                    texts(fields)
                    #endif
                }
            }
            #if os(iOS)
            // iPhone: ~190 pt remain next to the poster; the long texts in full width below
            texts(fields).frame(maxWidth: .infinity, alignment: .leading)
            #endif
            // Image credit for the poster (author, license, page of the image) if the server names one
            if title.images?.poster != nil, let n = title.images?.posterAttribution { ImageCreditsRow(attribution: n) }
            // ... and for the background image (`backdrop_attribution`, server session 66; only alongside `backdrop`)
            if title.images?.backdrop != nil, let n = title.images?.backdropAttribution {
                ImageCreditsRow(attribution: n, identifier: "image_credits_background", backdrop: true)
            }
        }
        .padding(.vertical, 12)
    }

    /// Plot, description, director, cast
    @ViewBuilder private func texts(_ fields: [String: MetadataRows.Row]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(["episode_description", "content", "description"], id: \.self) { k in
                if let t = fields[k] {
                    // Full height instead of squeezed by the list row (audit: text truncated)
                    Text(t.value).font(.callout).lineLimit(k == "description" ? 3 : 8).fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(k == "description" && fields["content"] != nil ? Color.secondaryText : Color.primary)
                        .identifier("meta:\(k)")
                }
            }
            if let r = fields["director"] {
                Text("Director: \(r.value)").font(.callout).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
                    .identifier("meta:director")
            }
            if let b = fields["cast"] {
                Text("Cast: \(b.value)").font(.callout).foregroundStyle(.secondaryText).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    .identifier("meta:cast")
            }
        }
    }
}

private extension View {
    /// tvOS: grid and rows as a focus section across the full width. Otherwise "down" from a button on the right of the
    /// filter bar leads nowhere if the filtered grid has only tiles on the left (FilterTests).
    @ViewBuilder func focusArea() -> some View {
        #if os(tvOS)
        focusSection()
        #else
        self
        #endif
    }

    /// tvOS puts the identifier of a `Menu` not on the focusable button but only on the image in it (identifier
    /// = symbol name). The UI tests read the focus via identifiers; therefore on the label there too.
    /// Menu of the filter bar (sorting, years): on tvOS as a button in `BarButtonStyle`, otherwise unchanged
    @ViewBuilder func menuBarButton() -> some View {
        #if os(tvOS)
        menuStyle(.button).buttonStyle(BarButtonStyle())
        #else
        self
        #endif
    }

    /// tvOS: the focusable button of a `Menu` takes identifier, label and value from its label view, not from the menu
    @ViewBuilder func menuID(_ k: String, label: LocalizedStringKey, value: String) -> some View {
        #if os(tvOS)
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text(value))
            .accessibilityIdentifier(k)
        #else
        self
        #endif
    }
}

extension TitleView.Header {
    /// One line where only one fits (tvOS bar): "Hafenamt Lindholm · S01E02 · Ebbe"
    var singleLine: String { subLine.map { "\($0) · \(title)" } ?? title }
}

extension View {
    /// Header of the detail page in the navigation bar. iPhone and iPad from iOS 26 and Mac: episode title as title, "Show ·
    /// S01E02" as subtitle of the bar; iOS 18 to 25 both on two lines in the middle of the (then compact) bar.
    /// tvOS: one line, the bar is wide enough.
    @ViewBuilder func titleHeader(_ k: TitleView.Header) -> some View {
        #if os(iOS)
        if let u = k.subLine {
            if #available(iOS 26, *) {
                navigationTitle(k.title).navigationSubtitle(u)
            } else {
                navigationTitle(k.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            VStack(spacing: 0) {
                                Text(k.title).font(.headline).lineLimit(1)
                                Text(u).font(.caption).foregroundStyle(.secondaryText).lineLimit(1)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                        }
                    }
            }
        } else {
            navigationTitle(k.title)
        }
        #elseif os(macOS)
        if let u = k.subLine { navigationTitle(k.title).navigationSubtitle(u) } else { navigationTitle(k.title) }
        #else
        navigationTitle(k.singleLine)
        #endif
    }
}
