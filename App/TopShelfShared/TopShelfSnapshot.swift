import Foundation

/// "Continue Watching" for the Top Shelf (tvOS): the app writes it after every load of the row into the container of
/// the app group (Info.plist `AppGroup`, build setting CINEVIA_APP_GROUP), the extension reads it. The extension does
/// not talk to the server itself (token in the app's keychain, pinned fingerprint); posters lie next to it as files.
/// Tap and play lead into the app via deep links (`<schema>://play/…`, `://title/…`).
struct TopShelfSnapshot: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var titleID: String
        var title: String
        /// "S01E04" for episodes
        var episode: String?
        var position: Double?
        var duration: Double?
        /// File name of the poster in the snapshot's folder
        var image: String?
        /// Deep links: play (Play button, from the saved position) and show (tap: detail page)
        var play: String
        var show: String
        /// `server_id` of the server whose IDs the entry carries (server picker stage B; missing in older snapshots)
        var serverID: String? = nil
    }

    /// Heading of the row in the app's language
    var heading: String
    var server: String
    /// `server_id` of the server (missing in older snapshots and for servers without an identifier)
    var serverID: String? = nil
    var created: Date
    var items: [Entry]
    /// Second row "Watchlist" (missing in older snapshots and for servers without a watchlist)
    var watchlistHeading: String?
    var watchlist: [Entry]?

    static let folderName = "TopShelf"
    static let fileName = "continue_watching.json"

    /// App group from the bundle's Info.plist (app or extension)
    static var group: String? {
        (Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String).flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 }
    }

    static var folder: URL? {
        guard let g = group, let c = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: g) else { return nil }
        return c.appending(path: folderName, directoryHint: .isDirectory)
    }

    static func readInto(_ folder: URL? = Self.folder) -> TopShelfSnapshot? {
        guard let o = folder, let d = try? Data(contentsOf: o.appending(path: fileName)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(TopShelfSnapshot.self, from: d)
    }

    /// Remove snapshot and posters (no server any more)
    static func clear(_ folder: URL? = Self.folder) {
        guard let o = folder else { return }
        for f in (try? FileManager.default.contentsOfDirectory(atPath: o.path)) ?? [] { try? FileManager.default.removeItem(at: o.appending(path: f)) }
    }

    func writeFile(to folder: URL? = Self.folder) throws {
        guard let o = folder else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: o, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: o.appending(path: Self.fileName), options: .atomic)
        // Remove posters nobody needs anymore
        let keep = Set((items + (watchlist ?? [])).compactMap(\.image) + [Self.fileName])
        for f in (try? FileManager.default.contentsOfDirectory(atPath: o.path)) ?? [] where !keep.contains(f) {
            try? FileManager.default.removeItem(at: o.appending(path: f))
        }
    }
}
