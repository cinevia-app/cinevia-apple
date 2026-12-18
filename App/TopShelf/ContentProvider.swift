import TVServices

/// The app's Top Shelf: "Continue Watching" row from the app's snapshot (TopShelfSchnappschuss). Without a snapshot
/// (never connected, app group missing) tvOS shows the static Top Shelf image from the asset catalog.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        completionHandler(Self.content())
    }

    static func content() -> (any TVTopShelfContent)? {
        guard let s = TopShelfSnapshot.readInto(), !s.items.isEmpty || !(s.watchlist ?? []).isEmpty else { return nil }
        let folder = TopShelfSnapshot.folder
        func element(_ e: TopShelfSnapshot.Entry, prefix: String = "") -> TVTopShelfSectionedItem {
            // Identifier unique per row (a title can be in both)
            let i = TVTopShelfSectionedItem(identifier: prefix + e.titleID)
            i.title = e.episode.map { "\(e.title) · \($0)" } ?? e.title
            i.imageShape = .poster
            if let b = e.image, let o = folder {
                i.setImageURL(o.appending(path: b), for: [.screenScale1x, .screenScale2x])
            }
            if let p = e.position, let d = e.duration, d > 0 { i.playbackProgress = min(1, max(0, p / d)) }
            if let u = URL(string: e.play) { i.playAction = TVTopShelfAction(url: u) }
            if let u = URL(string: e.show) { i.displayAction = TVTopShelfAction(url: u) }
            return i
        }
        var rows: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        if !s.items.isEmpty {
            let r = TVTopShelfItemCollection(items: s.items.map { element($0) })
            r.title = s.heading
            rows.append(r)
        }
        // Second row: watchlist
        if let m = s.watchlist, !m.isEmpty {
            let r = TVTopShelfItemCollection(items: m.map { element($0, prefix: "watchlist:") })
            r.title = s.watchlistHeading
            rows.append(r)
        }
        return TVTopShelfSectionedContent(sections: rows)
    }
}
