import CineviaProtocol
import CineviaControl
import Foundation
#if os(tvOS)
import TVServices
#endif

/// Writes the "Continue Watching" row for the Top Shelf (tvOS only): after every load of the row, with the posters from
/// the library cache (poster disk cache). Links: play without position (the app then takes the server's state, i.e. always
/// the latest), show to the detail page or series.
@MainActor
enum TopShelfWriter {
    private static var running: Task<Void, Never>?
    static let atMost = 10
    /// Last run, for top_shelf_lesen
    private(set) static var lastError: String?
    /// Name of the active profile (only with several profiles): appears in the heading "Continue Watching · Kids"
    static var profileName: String?

    /// An entry for the Top Shelf, whether from Continue Watching or the watchlist
    struct Tile {
        var titleID: String
        var name: String
        var series: String?
        var episode: String?
        var snapshot: PlaybackProgress?
    }

    static func update(_ items: [ContinueWatchingList.Entry], watchlist: [Tile] = [], poster: PosterCache,
                             server: ServerConnection) {
        #if os(tvOS)
        running?.cancel()
        running = Task {
            guard let e = server.entered, server.paired else { return }
            let next = Array(items.prefix(atMost)).map {
                Tile(titleID: $0.titleID, name: $0.name, series: $0.series, episode: $0.episode, snapshot: $0.snapshot)
            }
            let watchlistPart = Array(watchlist.prefix(atMost))
            let selection = next + watchlistPart
            // Request posters (even without a visible tile) and wait up to 8 s until none is loading anymore
            for x in selection {
                poster.request(x.titleID, server)
                if let s = x.series { poster.request(s, server) }
            }
            for _ in 0..<32 {
                let open = selection.contains { x in poster.snapshot(x.titleID) == .loading || x.series.map { poster.snapshot($0) == .loading } == true }
                if !open || Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, let folder = TopShelfSnapshot.folder else {
                lastError = TopShelfSnapshot.folder == nil ? "App group not available" : nil
                return
            }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            func row(_ l: [Tile]) async -> [TopShelfSnapshot.Entry] {
                var list: [TopShelfSnapshot.Entry] = []
                for x in l {
                    var image: String?
                    for k in [x.titleID] + (x.series.map { [$0] } ?? []) {
                        guard let content = await PosterDiskCache(server: e.key, title: k).readFile(), !content.data.isEmpty, !Task.isCancelled else { continue }
                        let name = k.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" } + ".jpg"
                        if (try? content.data.write(to: folder.appending(path: String(name)), options: .atomic)) != nil { image = String(name) }
                        break
                    }
                    let schema = Product.urlScheme
                    // Links with server=<server_id>: after a switch they lead to the server the tile came from
                    let s = e.serverID
                    list.append(.init(titleID: x.titleID, title: x.name, episode: x.episode, position: x.snapshot?.position, duration: x.snapshot?.duration,
                                       image: image,
                                       play: ViewLink.play(title: x.titleID, file: nil, position: nil).text(schema: schema, server: s),
                                       show: (x.series.map(ViewLink.series) ?? .title(x.titleID)).text(schema: schema, server: s),
                                       serverID: s))
                }
                return list
            }
            let list = await row(next)
            let watchlistRow = await row(watchlistPart)
            // Meanwhile another run took over, or there is no server any more
            guard !Task.isCancelled else { return }
            let title = profileName.map { String(localized: "Continue Watching · \($0)") } ?? String(localized: "Continue Watching")
            let s = TopShelfSnapshot(heading: title, server: e.name, serverID: e.serverID, created: Date(), items: list,
                                          watchlistHeading: watchlistRow.isEmpty ? nil : String(localized: "Watchlist"),
                                          watchlist: watchlistRow.isEmpty ? nil : watchlistRow)
            do {
                try s.writeFile()
                lastError = nil
                TVTopShelfContentProvider.topShelfContentDidChange()
                LaunchArguments.log("TOPSHELF \(list.count) entries, \(list.filter { $0.image != nil }.count) with poster, watchlist \(watchlistRow.count)")
            } catch {
                lastError = "\(error)"
            }
        }
        #endif
    }

    /// The last server was removed or the demo ended: its titles leave the home screen
    static func clear() {
        #if os(tvOS)
        running?.cancel()
        guard TopShelfSnapshot.readInto() != nil else { return }
        TopShelfSnapshot.clear()
        TVTopShelfContentProvider.topShelfContentDidChange()
        LaunchArguments.log("TOPSHELF cleared")
        #endif
    }

    /// For top_shelf_lesen: the written snapshot
    static func snapshot() throws -> JSONValue {
        #if os(tvOS)
        guard TopShelfSnapshot.folder != nil else {
            throw ControlError("unavailable", "App group \(TopShelfSnapshot.group ?? "?") not available (signature, entitlement).", status: 409)
        }
        guard let s = TopShelfSnapshot.readInto() else {
            return ["items": [], "hint": .text(lastError ?? "No snapshot yet (load the library with Continue Watching once).")]
        }
        let folder = TopShelfSnapshot.folder!
        let l: [JSONValue] = s.items.map { e in
            var o: [String: JSONValue] = ["title_id": .text(e.titleID), "title": .text(e.title), "play": .text(e.play),
                                         "show": .text(e.show)]
            if let s = e.serverID { o["server_id"] = .text(s) }
            if let f = e.episode { o["episode"] = .text(f) }
            if let p = e.position { o["position"] = .number(p) }
            if let d = e.duration { o["duration"] = .number(d) }
            if let b = e.image {
                let size = (try? FileManager.default.attributesOfItem(atPath: folder.appending(path: b).path)[.size] as? Int) ?? 0
                o["image"] = .text(b)
                o["frame_bytes"] = .whole(size)
            }
            return .object(o)
        }
        return ["heading": .text(s.heading), "server": .text(s.server), "server_id": s.serverID.map { .text($0) } ?? .null,
                "created": .text(s.created.formatted(.iso8601)),
                "items": .list(l),
                "watchlist": .list((s.watchlist ?? []).map { ["title_id": .text($0.titleID), "title": .text($0.title),
                                                               "image": $0.image.map { .text($0) } ?? .null] })]
        #else
        throw ControlError("not_supported", "Top Shelf exists only on tvOS.", status: 422)
        #endif
    }
}
