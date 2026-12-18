import CineviaProtocol
import CineviaControl
import Foundation

// Library catalog without search: all titles, episodes grouped by series.
//
// `SeriesCatalog` (server from 326d1b9): `GET /series` (series with seasons, episode count, first and next episode) and
// `GET /title?kind=movie`; the episodes of a series only come on opening (`GET /series/{id}/episodes`, `TitleList.episodes`).
// `FullCatalog` is the fallback for servers without `/series`: all titles in pages of 500, the app groups them itself.
// Measurement and decision: docs/offen.md, "Serien-Aufbau".

/// A loaded catalog with measurement
struct Catalog {
    /// Titles of the list: all for the full catalog, the movies for `SeriesCatalog` (episodes are added on opening)
    var title: [TitleSummary]
    /// Series from the server (nil: own grouping)
    var series: [CineviaProtocol.Series]? = nil
    var isGrouped: [LibraryEntry]
    var total: Int?
    var measurement: CatalogMeasurement
}

/// How long loading and grouping took (for `get_view` and the log "CATALOG …")
struct CatalogMeasurement: Equatable {
    var source: String
    var title = 0
    var pages = 0
    /// Network and JSON together, all pages
    var loadMs = 0.0
    var groupingMs = 0.0
    /// Cache on disk: read or write respectively
    var diskMs = 0.0

    var text: String {
        String(format: "%@: %d titles, %d pages, load %.0f ms, group %.1f ms, disk %.1f ms",
               source, title, pages, loadMs, groupingMs, diskMs)
    }
}

/// Where the catalog comes from
@MainActor
protocol CatalogSource {
    var name: String { get }
    func load(_ server: ServerConnection) async throws -> Catalog
}

/// All titles page by page, series grouped in the app (until the server has `GET /series`)
struct FullCatalog: CatalogSource {
    var pageSize = 500
    var maxPages = 20
    var name: String { "whole" }

    func load(_ server: ServerConnection) async throws -> Catalog {
        let clock = ContinuousClock()
        let t0 = clock.now
        var s = try await server.titlePage(search: "", after: nil, limit: pageSize)
        var all = s.items, pages = 1, before: Cursor?
        // Never into a query loop: at most 20 pages, and an empty page or the same cursor again ends it
        while let w = s.next, w != before, !s.items.isEmpty, pages < maxPages {
            try Task.checkCancellation()
            before = w
            s = try await server.titlePage(search: "", after: w, limit: pageSize)
            all += s.items
            pages += 1
        }
        let t1 = clock.now
        let g = LibraryEntry.group(all)
        let t2 = clock.now
        let m = CatalogMeasurement(source: name, title: all.count, pages: pages, loadMs: Self.ms(t1 - t0), groupingMs: Self.ms(t2 - t1))
        return Catalog(title: all, isGrouped: g, total: s.total ?? all.count, measurement: m)
    }


    nonisolated static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
}

/// Series via `GET /series`, plus the movies (`GET /title?kind=movie`); without `/series` (404) the full catalog
struct SeriesCatalog: CatalogSource {
    var pageSize = 500
    var maxPages = 20
    var name: String { "series" }

    func load(_ server: ServerConnection) async throws -> Catalog {
        let clock = ContinuousClock()
        let t0 = clock.now
        var series: [CineviaProtocol.Series] = [], pages = 0
        do {
            var after: Cursor?
            repeat {
                let l = try await server.seriesPage(after: after)
                series += l.items
                pages += 1
                after = l.items.isEmpty || l.next == after ? nil : l.next
            } while after != nil && pages < maxPages
        } catch let f as ControlError where f.status == 404 {
            var k = try await FullCatalog(pageSize: pageSize, maxPages: maxPages).load(server)
            k.measurement.source = "ganz (server without /series)"
            return k
        }
        var s = try await server.titlePage(search: "", after: nil, limit: pageSize, kind: .movie)
        var movies = s.items
        pages += 1
        var before: Cursor?
        while let w = s.next, w != before, !s.items.isEmpty, pages < maxPages * 2 {
            try Task.checkCancellation()
            before = w
            s = try await server.titlePage(search: "", after: w, limit: pageSize, kind: .movie)
            movies += s.items
            pages += 1
        }
        let t1 = clock.now
        let g = Self.group(movies: movies, series: series)
        let t2 = clock.now
        let episodes = series.reduce(0) { $0 + $1.episodes }
        let m = CatalogMeasurement(source: name, title: movies.count + episodes, pages: pages, loadMs: FullCatalog.ms(t1 - t0),
                               groupingMs: FullCatalog.ms(t2 - t1))
        return Catalog(title: movies, series: series, isGrouped: g, total: movies.count + episodes, measurement: m)
    }

    /// Movies and series by name (like the server's list), series without episodes until opened
    nonisolated static func group(movies: [TitleSummary], series: [CineviaProtocol.Series]) -> [LibraryEntry] {
        var r = movies.map { LibraryEntry.title($0) }
        r += series.map { .series(Series(id: Series.key($0), title: $0.title, episodes: [], server: $0)) }
        return r.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// The most recently loaded catalog of a server on disk (Caches/Catalog/<Server>.json): the library is there right away
/// at launch and is refreshed in the background. The title list is stored; the grouping is rebuilt from it
/// (a few milliseconds, see measurement), so the format stays that of the protocol.
struct CatalogDisk {
    let file: URL

    init(server: String) {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let s = server.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        file = base.appending(path: "Catalog").appending(path: String(s) + ".json")
    }

    private struct Content: Codable {
        var title: [TitleSummary]
        var series: [CineviaProtocol.Series]?
        var total: Int?
        var snapshot: Date
    }

    func readFile() async -> Catalog? {
        let file = file
        return await Task.detached(priority: .userInitiated) { () -> Catalog? in
            let clock = ContinuousClock()
            let t0 = clock.now
            guard let d = try? Data(contentsOf: file), let i = try? JSONDecoder().decode(Content.self, from: d) else { return nil }
            let t1 = clock.now
            let g = i.series.map { SeriesCatalog.group(movies: i.title, series: $0) } ?? LibraryEntry.group(i.title)
            let t2 = clock.now
            let m = CatalogMeasurement(source: "disk", title: i.title.count, pages: 0, groupingMs: FullCatalog.ms(t2 - t1),
                                   diskMs: FullCatalog.ms(t1 - t0))
            return Catalog(title: i.title, series: i.series, isGrouped: g, total: i.total, measurement: m)
        }.value
    }

    /// Writes in the background; result: duration in ms (or nil on error)
    func writeFile(_ k: Catalog) async -> Double? {
        let file = file, content = Content(title: k.title, series: k.series, total: k.total, snapshot: Date())
        return await Task.detached(priority: .utility) { () -> Double? in
            let clock = ContinuousClock()
            let t0 = clock.now
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(content).write(to: file, options: .atomic)
            } catch { return nil }
            return FullCatalog.ms(clock.now - t0)
        }.value
    }

    func delete() {
        try? FileManager.default.removeItem(at: file)
    }
}
