import TVServices

/// Top Shelf der App: Reihe "Weiterschauen" aus dem Schnappschuss der App (TopShelfSchnappschuss). Ohne Schnappschuss
/// (nie verbunden, App-Gruppe fehlt) zeigt tvOS das statische Top-Shelf-Bild aus dem Asset-Katalog.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        completionHandler(Self.inhalt())
    }

    static func inhalt() -> (any TVTopShelfContent)? {
        guard let s = TopShelfSchnappschuss.lies(), !s.eintraege.isEmpty || !(s.merkliste ?? []).isEmpty else { return nil }
        let ordner = TopShelfSchnappschuss.ordner
        func element(_ e: TopShelfSchnappschuss.Eintrag, praefix: String = "") -> TVTopShelfSectionedItem {
            // Kennung je Reihe eindeutig (ein Titel kann in beiden stehen)
            let i = TVTopShelfSectionedItem(identifier: praefix + e.titelID)
            i.title = e.folge.map { "\(e.titel) · \($0)" } ?? e.titel
            i.imageShape = .poster
            if let b = e.bild, let o = ordner {
                i.setImageURL(o.appending(path: b), for: [.screenScale1x, .screenScale2x])
            }
            if let p = e.position, let d = e.dauer, d > 0 { i.playbackProgress = min(1, max(0, p / d)) }
            if let u = URL(string: e.abspielen) { i.playAction = TVTopShelfAction(url: u) }
            if let u = URL(string: e.anzeigen) { i.displayAction = TVTopShelfAction(url: u) }
            return i
        }
        var reihen: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        if !s.eintraege.isEmpty {
            let r = TVTopShelfItemCollection(items: s.eintraege.map { element($0) })
            r.title = s.ueberschrift
            reihen.append(r)
        }
        // Zweite Reihe: Merkliste
        if let m = s.merkliste, !m.isEmpty {
            let r = TVTopShelfItemCollection(items: m.map { element($0, praefix: "merkliste:") })
            r.title = s.merklisteUeberschrift
            reihen.append(r)
        }
        return TVTopShelfSectionedContent(sections: reihen)
    }
}
