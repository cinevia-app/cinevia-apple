import CineviaProtocol
import CineviaControl
import Foundation

// Continue watching: GET /progress (all states, most recently changed first). Movies with an open state appear
// themselves; episodes are combined into their series, the row names the next unwatched episode. Name and series come
// from the loaded title list or from GET /titles/{id}.

extension ServerConnection {
    /// Response of GET /progress (the protocol package has no type of its own for it)
    struct ProgressPage: Decodable {
        var items: [PlaybackProgress]
        var next: Cursor?
    }

    /// All states (watched and open); nil: the server does not know the endpoint
    func allStates() async throws -> [PlaybackProgress]? {
        guard paired, let c = client else { throw ControlError("no_server", "No paired server.") }
        do {
            var all: [PlaybackProgress] = []
            var after: Cursor?
            repeat {
                var query = [URLQueryItem(name: "limit", value: "500")]
                if let after { query.append(URLQueryItem(name: "after", value: after)) }
                let s = try await c.json(ProgressPage.self, "GET", "/progress", query: query)
                all += s.items
                // Never into a query loop: an empty page or the same cursor again ends the paging
                after = s.items.isEmpty || s.next == after ? nil : s.next
            } while after != nil && all.count < 5000
            return all
        } catch let f as ControlError where f.status == 404 && Self.isUnknownPath(f) {
            return nil
        }
    }
}

/// "Continue Watching" row of the library and state per title (for the episodes of a series).
@Observable @MainActor
final class ContinueWatchingList {
    struct Entry: Identifiable, Equatable {
        /// Title that is opened (for series the next episode)
        var titleID: String
        var name: String
        var year: Int?
        /// Key of the series, if it is an episode
        var series: String?
        /// "S01E04", for series
        var episode: String?
        var snapshot: PlaybackProgress?
        var id: String { series.map { "series-\($0)" } ?? titleID }
        /// Fraction 0…1 for the bar, if the duration is known
        var fraction: Double? {
            guard let s = snapshot, !s.watched, let d = s.duration, d > 0 else { return nil }
            return min(1, max(0, s.position / d))
        }
        var subLine: String {
            if let episode {
                if let s = snapshot, !s.watched, s.position > 5 { return String(localized: "\(episode) · at \(TimeFormat.text(s.position))") }
                return String(localized: "next: \(episode)")
            }
            guard let s = snapshot else { return "" }
            return String(localized: "\(TimeFormat.duration(max(0, (s.duration ?? 0) - s.position))) left")
        }
    }

    private(set) var items: [Entry] = []
    /// Age rating (set by `AppUI`)
    @ObservationIgnored var approval: AgeRating?
    /// Entries without those hidden by the age rating (library, control, Top Shelf)
    var visible: [Entry] { approval.map { f in items.filter { f.visible($0.titleID) } } ?? items }
    /// State per title ID (all, including watched)
    private(set) var statuses: [String: PlaybackProgress] = [:]
    private(set) var loaded = false
    /// Server without /progress: the row stays hidden
    private(set) var notSupported = false
    private(set) var message: String?
    /// A change by hand failed (Watched.swift)
    var actionError: String?
    @ObservationIgnored private var query = 0
    @ObservationIgnored private var lookedUp: [String: TitleSummary] = [:]

    /// When last loaded, the running query, and whether a playback has reported a state since
    @ObservationIgnored private var loadedWhen: Date?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var staleAt: Date?

    /// A playback reported a state: reload on the next `loadIfStale`
    func stale() {
        staleAt = Date()
        loadedWhen = nil
    }

    /// Load if never loaded, loaded more than `alter` seconds ago or before a playback; a running query is
    /// awaited instead of sending a second one (return to the library, series page, control; abgleich.md 16)
    func loadIfStale(_ server: ServerConnection, list: TitleList, alter: TimeInterval = 30) async {
        if let t = running { await t.value; return }
        if loaded, let g = loadedWhen, Date().timeIntervalSince(g) < alter { return }
        await load(server, list: list)
    }

    func empty() {
        query += 1
        loadedWhen = nil
        items = []
        statuses = [:]
        lookedUp = [:]
        loaded = false
        notSupported = false
        message = nil
    }

    /// Reload (when the library appears and after playback)
    func load(_ server: ServerConnection, list titleList: TitleList) async {
        let t = Task { @MainActor in await self.loadNow(server, list: titleList) }
        running = t
        await t.value
        if running == t { running = nil }
    }

    /// The row as it last was, right away at launch or without the server; `load` then replaces it
    func showStored(_ server: ServerConnection, list titleList: TitleList) {
        guard items.isEmpty, !loaded else { return }
        readStored(server, titleList)
    }

    private func readStored(_ server: ServerConnection, _ titleList: TitleList) {
        guard let disk = ResponseDisk.forValue(server, profile: titleList.profile),
              let list = disk.readFile([PlaybackProgress].self, "continue_watching") else { return }
        let known = titleList.items
        var catalog = disk.readFile([String: TitleSummary].self, "continue-watching-title") ?? [:]
        for t in known { catalog[t.id] = t }
        var st: [String: PlaybackProgress] = [:]
        for x in list where st[x.titleId] == nil { st[x.titleId] = x }
        statuses = st
        items = withoutHidden(Self.row(list, catalog: catalog, statuses: st, known: known + Array(catalog.values)), list, catalog, server, titleList.profile)
    }

    private func loadNow(_ server: ServerConnection, list titleList: TitleList) async {
        let beginning = Date()
        var known = titleList.items
        query += 1
        let nr = query
        do {
            guard let list = try await server.allStates() else {
                notSupported = true
                loaded = true
                return
            }
            var catalog: [String: TitleSummary] = lookedUp
            // Episodes are not in the catalog; those of the last launch are on disk. Up to thirty single requests at every launch ran
            // into the server's request limit. Only of series that are still there; their episodes come fresh below.
            if server.isChild?() != true, let disk = ResponseDisk.forValue(server, profile: titleList.profile) {
                for (id, t) in disk.readFile([String: TitleSummary].self, "continue-watching-title") ?? [:] where catalog[id] == nil {
                    if let s = t.series, titleList.series(Series.key(s)) != nil { catalog[id] = t }
                }
            }
            for t in known { catalog[t.id] = t }
            // Look up unknown titles (list not loaded yet); at most 30, shared cache
            var watched = Set<String>()
            let missing = Array(list.map(\.titleId).filter { catalog[$0] == nil && watched.insert($0).inserted }.prefix(30))
            for (id, k) in await titleList.lookUp(missing, server) {
                catalog[id] = k
                lookedUp[id] = k
            }
            guard nr == query else { return }
            // Load the episodes of series with a state (server series come without episodes), so the next episode is right
            var series = Set<String>()
            for f in list { if let b = catalog[f.titleId]?.series { series.insert(Series.key(b)) } }
            for k in series { await titleList.episodes(k, server) }
            guard nr == query else { return }
            if !series.isEmpty { known = titleList.items }
            var st: [String: PlaybackProgress] = [:]
            for f in list where st[f.titleId] == nil { st[f.titleId] = f }
            statuses = st
            items = withoutHidden(Self.row(list, catalog: catalog, statuses: st, known: known), list, catalog, server, titleList.profile)
            loaded = true
            // If a report came in while loading, the state already counts as stale
            if (staleAt ?? .distantPast) <= beginning { loadedWhen = beginning }
            message = nil
            // For a launch without a server: the list and its titles (episodes are not in the catalog on disk)
            if let disk = ResponseDisk.forValue(server, profile: titleList.profile) {
                disk.writeFile(list, "continue_watching")
                var title: [String: TitleSummary] = [:]
                for k in Set(list.map(\.titleId)) { if let t = catalog[k] { title[k] = t } }
                for e in items { if let t = known.first(where: { $0.id == e.titleID }) { title[e.titleID] = t } }
                disk.writeFile(title, "continue-watching-title")
            }
        } catch let f as ControlError where f.isConnectionError {
            guard nr == query else { return }
            // Server gone: the row stays as it is; if it is empty (launch without server), it comes from disk
            if items.isEmpty { readStored(server, titleList) }
            message = items.isEmpty ? ErrorText.display(f) : nil
            loaded = true
        } catch {
            guard nr == query else { return }
            message = ErrorText.display(error)
            loaded = true
            // Failed at the request limit (at launch): reload once instead of leaving the row empty
            StartupSequence.again("continue_watching", after: error) { [weak self] in await self?.load(server, list: titleList) }
        }
    }

    // MARK: Changes by hand (Watched.swift)

    private func withoutHidden(_ row: [Entry], _ list: [PlaybackProgress], _ catalog: [String: TitleSummary], _ server: ServerConnection,
                               _ profile: String?) -> [Entry] {
        let hidden = HiddenSeries.load(.standard), scope = HiddenSeries.scope(server, profile: profile)
        return row.filter { e in
            guard let s = e.series, let at = hidden[scope + s] else { return true }
            return !HiddenSeries.isHidden(newest: HiddenSeries.newest(s, list: list, catalog: catalog), hiddenAt: at)
        }
    }

    func setWatched(_ title: String, _ on: Bool, ui: AppUI, server: ServerConnection) async throws {
        if on {
            let known = statuses[title] ?? ui.openTitleStates[title]?.snapshot
            let duration = known?.duration
            let m = ProgressMessage(position: duration ?? 0, duration: duration, fileId: known?.fileId, watched: true, changedAt: AppFacade.now())
            let a = try await server.reportProgress(title, m)
            ProgressReporter.shared?.drop(title, server: server)
            if case .snapshot(let s) = a { statuses[title] = s; ui.openTitleStates[title]?.marked(s) }
        } else {
            // The same episode can exist as several titles (MKV and disc image); one watched copy would keep it watched
            for id in Self.copies(of: title, in: ui.titleList.items) where id == title || statuses[id]?.watched == true {
                try await server.deleteProgress(id)
                ProgressReporter.shared?.drop(id, server: server)
                statuses[id] = nil
                ui.openTitleStates[id]?.marked(nil)
            }
        }
        stale()
        await load(server, list: ui.titleList)
    }

    static func copies(of title: String, in items: [TitleSummary]) -> [String] {
        guard let r = items.first(where: { $0.id == title })?.series, r.episode > 0 else { return [title] }
        let same = items.filter { t in t.series.map { Series.key($0) == Series.key(r) && $0.season == r.season && $0.episode == r.episode } == true }
        return same.map(\.id)
    }

    func remove(_ e: Entry, ui: AppUI, server: ServerConnection) async throws {
        if let s = e.series {
            let newest = statuses.values.map { "\($0.changedAt)" }.max() ?? AppFacade.now()
            var hidden = HiddenSeries.load(.standard)
            hidden[HiddenSeries.scope(server, profile: ui.titleList.profile) + s] = newest
            UserDefaults.standard.set(hidden, forKey: HiddenSeries.key)
        } else {
            try await server.deleteProgress(e.titleID)
            ProgressReporter.shared?.drop(e.titleID, server: server)
            ui.openTitleStates[e.titleID]?.marked(nil)
        }
        items.removeAll { $0.id == e.id }
        stale()
        await load(server, list: ui.titleList)
    }

    /// Order like the server (most recently changed first); one entry per series with the next episode.
    static func row(_ list: [PlaybackProgress], catalog: [String: TitleSummary], statuses: [String: PlaybackProgress],
                      known: [TitleSummary]) -> [Entry] {
        // Episodes per series: from the title list (complete), otherwise from what was looked up
        let all = known.isEmpty ? Array(catalog.values) : known
        var series: [String: Series] = [:]
        for case .series(let s) in LibraryEntry.group(all) { series[s.id] = s }
        var r: [Entry] = []
        var watchedSeries = Set<String>()
        for f in list {
            let t = catalog[f.titleId]
            if let reference = t?.series {
                let k = Series.key(reference)
                guard watchedSeries.insert(k).inserted, let s = series[k], let n = s.next(statuses) else { continue }
                r.append(Entry(titleID: n.episode.id, name: s.title, series: k, episode: Series.short(n.episode.series), snapshot: n.snapshot))
            } else {
                guard !f.watched, f.position > 5 else { continue }
                r.append(Entry(titleID: f.titleId, name: t?.title ?? f.titleId, year: t?.year, snapshot: f))
            }
        }
        return Array(r.prefix(20))
    }
}
