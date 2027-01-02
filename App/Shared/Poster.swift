import CineviaProtocol
import CineviaControl
import Foundation
import ImageIO
import SwiftUI

// Title posters: GET /titles/{id}/images/poster?width=… (the server keeps them from Wikidata/TMDB).
// 404 means "no image": then a placeholder with the title. The request goes through the session with the pinned key
// (like playback); this session is ephemeral (no URLCache), so the app itself keeps two tiers:
// - Disk: the JPEG bytes with ETag under Caches/Poster/<Server>/, fresh for 24 h (the server's Cache-Control max-age),
//   then revalidated with If-None-Match (304 = file stays).
// - Memory: decoded images at tile size, with an upper limit in bytes; the one not shown for the longest drops out
//   first and comes back from disk the next time it appears.

/// Which images a store holds: poster (2:3, tiles and detail page), background (16:9, blurred behind the header of the
/// detail page and at the end of playback; GET /titles/{id}/images/backdrop, server session 7) or the image of an
/// identification candidate (small in the list; `candidates[].image` of the check list, i.e.
/// GET /titles/{id}/candidates/{kandidat}/image, server session 54). For a candidate the ID in the store is this path.
/// Logo (image kind `logo`, server session 73: TMDB wordmark as PNG with transparency) replaces the title text on Home
/// and the detail page; only requested when `Title.images.logo` names it.
enum ImageKind: String, Sendable {
    case poster, backdrop, candidate, logo
    /// Small background for the landscape cards (Continue Watching): the same server image, but decoded at card size.
    /// At full screen width every card cost 8 MB; ten cards evicted each other from the store and were decoded again
    /// while scrolling (Apple TV 4K 1st generation, A10X, 3 GB)
    case map

    /// Image kind in the server path (`/images/<path>`)
    var path: String { self == .map ? "backdrop" : rawValue }

    /// Folder under Caches
    var folder: String {
        switch self {
        case .poster: "Poster"
        case .backdrop: "Backdrop"
        case .candidate: "Candidates"
        case .logo: "Logo"
        case .map: "Card"
        }
    }
    /// Requested width in pixels. The background is heavily blurred; more than a quarter of the screen width in pixels
    /// is not visible but costs memory and bandwidth.
    var width: Int {
        switch self {
        case .poster: PosterCache.width
        case .candidate:
            // Image in the candidate row: tvOS 80 pt, macOS 44 pt (2x), iOS 48 pt (3x)
            #if os(tvOS)
            160
            #elseif os(macOS)
            96
            #else
            150
            #endif
        case .backdrop:
            // New UI (Engine 51): sharp and full-bleed behind Home and the detail page, so at screen size, not larger.
            // tvOS 1920 (1080p; upscaled on a 4K screen, not visible under the gradients, saves three quarters of the
            // memory), Mac 1920 (window up to full screen), iPad/iPhone 1600 (landscape iPad 2x).
            #if os(tvOS)
            1920
            #elseif os(macOS)
            1920
            #else
            1600
            #endif
        case .map:
            // Card 330 x 186 pt (tvOS; 2x on a 4K screen), Mac 240 pt (2x), iPhone/iPad 200 pt (3x)
            #if os(tvOS)
            660
            #elseif os(macOS)
            520
            #else
            600
            #endif
        case .logo:
            // Wordmark at most 820 x 220 pt (tvOS), on the Mac 460, iPhone 300 (3x)
            #if os(tvOS)
            1280
            #elseif os(macOS)
            960
            #else
            900
            #endif
        }
    }
    /// Longer side when decoding: poster 2:3 (width × 1.5), background landscape (the width). A landscape poster
    /// (preview image, candidate image) is shown fitted and is then at most as wide as the tile; the server delivers
    /// it with 500 to 600 pixels anyway.
    var maxLength: Int { self == .backdrop || self == .logo || self == .map ? width : width * 3 / 2 }
    var memoryLimit: Int {
        switch self {
        case .poster: PosterCache.memoryLimit
        // 1920 x 1080 x 4 = 8 MB per image: Home, detail page and a few Continue Watching cards (previously 960 px, 24 MB)
        case .backdrop: 64 << 20
        case .candidate: 8 << 20
        case .logo: 16 << 20
        // 660 x 371 x 4 = 1 MB per card
        case .map: 16 << 20
        }
    }
}

/// Cache of a server's posters (or backgrounds). Each image is fetched at most once at a time.
@Observable @MainActor
final class PosterCache {
    /// At most four images at a time from the server, across all stores (poster, background, stills)
    nonisolated static let season = Season(limit: 4)
    enum Status: Equatable {
        case loading
        case image(CGImage)
        /// Server has none (404) or it could not be read
        case isNone

        static func == (a: Status, b: Status) -> Bool {
            switch (a, b) {
            case (.loading, .loading), (.isNone, .isNone): true
            case (.image(let x), .image(let y)): x === y
            default: false
            }
        }
    }

    /// Width in pixels to decode to (and to request): tile plus grid allowance times screen scale.
    /// tvOS tile 250 pt (+48 spacing) at 2x, macOS 150 (+20) at 2x, iOS 120 (+16) at 3x; the detail page
    /// (240/160/120 pt) fits below each of them.
    #if os(tvOS)
    nonisolated static let width = 600
    nonisolated static let memoryLimit = 120 << 20
    #elseif os(macOS)
    nonisolated static let width = 360
    nonisolated static let memoryLimit = 160 << 20
    #else
    nonisolated static let width = 420
    nonisolated static let memoryLimit = 80 << 20
    #endif
    /// Freshness of the file on disk when the server gives no max-age
    nonisolated static let defaultFreshness: TimeInterval = 86_400
    /// For this long "no image" (404) is valid on disk; afterwards it asks again (the server fetches posters later)
    nonisolated static let withoutDeadline: TimeInterval = 6 * 3600

    /// One observed slot per image: a tile depends only on its own slot. A shared dictionary would make every change
    /// (poster requested, loaded, 404) recompute all visible tiles (stutter while scrolling).
    @Observable @MainActor final class PosterSlot {
        var snapshot: Status? {
            // Where the stutters are (finding 12): an image or "keins" arrived, the tile recomputes
            didSet {
                switch snapshot {
                case .image?: Fluidity.shared.event("poster", "image")
                case .isNone?: Fluidity.shared.event("poster", "none")
                default: break
                }
            }
        }
        /// Counts `renew`: the tile then requests again (onAppear does not come again)
        var renewed = 0
        /// The server's `poster_origin`, insofar as it changes the presentation (`candidate`, `thumbnail`), otherwise nil
        var origin: String?
    }
    @ObservationIgnored private var slots: [String: PosterSlot] = [:]
    /// Counters for diagnostics and `get_view`: fetched (network), from disk, confirmed (304), no image, error,
    /// evicted (dropped from memory)
    private(set) var fetched = 0
    private(set) var fromDisk = 0
    private(set) var confirmed = 0
    private(set) var withoutImage = 0
    private(set) var failure = 0
    private(set) var evicted = 0
    /// Large catalogs (KatalogLast): requests, those skipped while waiting for a slot (scrolled away), waiting
    /// requests now and at most, longest wait for a slot
    @ObservationIgnored private(set) var requested = 0
    @ObservationIgnored private(set) var skipped = 0
    @ObservationIgnored private(set) var waiting = 0
    @ObservationIgnored private(set) var pendingMax = 0
    @ObservationIgnored private(set) var waitTimeMsMax = 0.0
    /// Memory used by the decoded images (bytes)
    private(set) var used = 0
    @ObservationIgnored private var last: [String: UInt64] = [:]
    /// How often a poster is currently visible in a tile (`PosterImage` appears/disappears). 0: scrolled away, a waiting
    /// request for it gives up its slot (10,000 titles: fast scrolling queued 496, the visible tiles waited up to
    /// 32 s). If the entry is missing (Top Shelf, fallback image), it is never skipped.
    @ObservationIgnored private var visibleCounts: [String: Int] = [:]
    @ObservationIgnored private var tick: UInt64 = 0
    @ObservationIgnored private var server: String?
    /// After `renew`: fetch bypassing URLSession's HTTP cache (which keeps responses per max-age)
    @ObservationIgnored private var bypassingMemory = Set<String>()
    let kind: ImageKind

    /// Titles whose image was fetched again after a hint (preview image ready, new poster path), for get_view
    private(set) var renewedCount = 0
    /// The UI's poster store, for hints from the title list and jobs
    @ObservationIgnored static weak var current: PosterCache?
    /// Poster path per title from the last list (true = named); if it changes from "none" to a path, an image was added
    /// (preview image from the conversion, server session 22) and the tile fetches it again
    @ObservationIgnored private static var hadPoster: [String: Bool] = [:]

    init(kind: ImageKind = .poster) {
        self.kind = kind
        if kind == .poster { Self.current = self }
    }

    /// `poster_origin` per title from list and detail page (server session 60), only the values for which the image
    /// is not a real poster (`fitted`); all others and older servers: no entry, the image fills the tile as before
    @ObservationIgnored private static var knownOrigins: [String: String] = [:]
    /// `poster_origin` per title as the server last named it (all values). Stored next to the image on disk; if it
    /// differs, the image there is a different one (yesterday preview image, today real poster) and is revalidated,
    /// also after an app restart and before the disk's 24 hours are up.
    @ObservationIgnored private static var reportedOrigins: [String: String] = [:]
    /// Where a fitted image was last shown and at what size (points), per place (`tile`, `detail`) and title: for
    /// `get_view` and the UI tests (numbers instead of image comparison). Not observed.
    @ObservationIgnored private var surfaces: [String: (image: CGSize, frame: CGSize, owner: UUID)] = [:]

    /// Not a real poster: `thumbnail` (frame from the movie, landscape) and `candidate` (image of the identification
    /// candidate, usually a logo or still, often landscape or cut out). The tile shows it whole instead of cropped to
    /// portrait. Open value list: unknown values count as a real poster.
    nonisolated static func fitted(_ origin: String?) -> Bool { origin == "candidate" || origin == "thumbnail" }

    /// Title list seen: refetch titles that previously came without a poster path and now have one
    static func remember(_ title: [TitleSummary]) {
        for t in title { remember(id: t.id, poster: t.poster, origin: t.posterOrigin) }
    }

    /// Likewise for the detail page (`images.poster`, `images.poster_origin`)
    static func remember(id: String, poster: String?, origin: String? = nil) {
        let now = poster != nil
        if hadPoster[id] == false, now { current?.renew(id) }
        // Conversely: the server no longer names a poster (server session 64 no longer shows photos as posters; a real
        // poster can go away), but an image is still in memory: discard it and revalidate (404 gives the placeholder)
        // (if a fitted origin goes away in the process, the origin change further below handles it)
        if !now, hadPoster[id] != false, knownOrigins[id] == nil, let cache = current, case .image? = cache.slots[id]?.snapshot {
            cache.originChanged(id)
        }
        hadPoster[id] = now
        // If a response names a poster without an origin (older server, or a list that does not fill the field), what is
        // known stays: otherwise the tile would flip back and forth between two lists and refetch the image every time
        if now, origin == nil { return }
        reportedOrigins[id] = now ? origin : nil
        let h = now && fitted(origin) ? origin : nil
        guard knownOrigins[id] != h else { return }
        let before = knownOrigins[id]
        knownOrigins[id] = h
        guard let cache = current, let f = cache.slots[id] else { return }
        f.origin = h
        // A different origin means a different image (real poster found, candidate changed): the disk counts as expired,
        // the next request revalidates with If-None-Match. Only on a change, not when first seen.
        if before != nil || h != nil, f.snapshot != nil { cache.originChanged(id) }
    }

    func origin(_ title: String) -> String? { slot(title).origin }

    /// The origin changed while an image (or "keins") was in memory: disk expired, the slot empty, the visible tile
    /// requests again (like `renew`, but also replacing an image already shown)
    private func originChanged(_ title: String) {
        let f = slot(title)
        guard f.snapshot != .loading else { return }
        let key = server
        Task {
            if let key { await PosterDiskCache(server: key, title: title, folder: kind.folder).invalidate() }
            guard server == key, f.snapshot != .loading else { return }
            if case .image(let b)? = f.snapshot { used -= b.bytesPerRow * b.height }
            f.snapshot = nil
            bypassingMemory.insert(title)
            f.renewed += 1
            renewedCount += 1
            LaunchArguments.log("POSTER \(title) origin changed, requested again")
        }
    }

    /// A poster sits in this frame, a fitted image inside it with this size (points). `owner` is the reporting view:
    /// when SwiftUI rebuilds the row, the new view appears before the old one disappears, and the old one must not
    /// delete the new one's entry.
    func rememberSurface(_ place: String, _ title: String, owner: UUID, image: CGSize? = nil, frame: CGSize? = nil) {
        var f = surfaces["\(place):\(title)"] ?? (.zero, .zero, owner)
        if f.owner != owner { f = (image == nil ? f.image : .zero, frame == nil ? f.frame : .zero, owner) }
        if let image { f.image = image }
        if let frame { f.frame = frame }
        surfaces["\(place):\(title)"] = f
    }

    func forgetArea(_ place: String, _ title: String, owner: UUID) {
        if surfaces["\(place):\(title)"]?.owner == owner { surfaces["\(place):\(title)"] = nil }
    }

    /// For get_view: "candidate fitted 250×97 in 250×375 pt" (image in frame); nil if the image fills the tile
    func fittingText(_ place: String, _ title: String) -> String? {
        guard let h = slots[title]?.origin, let f = surfaces["\(place):\(title)"], case .image? = slots[title]?.snapshot else { return nil }
        func t(_ g: CGSize) -> String { "\(Int(g.width.rounded()))×\(Int(g.height.rounded()))" }
        return "\(h) fitted \(t(f.image)) in \(t(f.frame)) pt"
    }

    /// All fitted images currently shown at a place, sorted by title: "tit-2006 candidate fitted …"
    func fittings(_ place: String) -> [String] {
        surfaces.keys.filter { $0.hasPrefix(place + ":") }.sorted().compactMap { k in
            let title = String(k.dropFirst(place.count + 1))
            return fittingText(place, title).map { "\(title) \($0)" }
        }
    }

    /// An image is new on the server (preview image ready): forget "no image" on disk and in memory, the visible tile
    /// requests again. An image already loaded stays (a real poster takes precedence over the preview image).
    func renew(_ title: String) {
        let f = slot(title)
        if case .image? = f.snapshot { return }
        if f.snapshot == .loading { return }
        guard let server else { return afterDelete(title) }
        Task {
            await PosterDiskCache(server: server, title: title, folder: kind.folder).delete()
            afterDelete(title)
        }
    }

    /// The title's identification changed (Matching.swift): the image may be a different one. The disk counts as
    /// expired, the next request revalidates with If-None-Match (304 keeps the image). A displayed image stays until the
    /// response arrives (no flicker); not visible: forget it, the tile requests again when it appears.
    func matchingChanged(_ title: String, _ connection: ServerConnection) {
        guard let key = server ?? connection.entered?.key else { return }
        let disk = PosterDiskCache(server: key, title: title, folder: kind.folder)
        let f = slots[title]
        Task {
            await disk.invalidate()
            guard let f, server == key else { return }
            switch f.snapshot {
            case nil, .loading?: return
            default:
                if visibleCounts[title, default: 0] > 0 { await load(title, connection) } else { f.snapshot = nil }
            }
        }
    }

    private func afterDelete(_ title: String) {
        let f = slot(title)
        guard f.snapshot != .loading else { return }
        if case .image? = f.snapshot { return }
        f.snapshot = nil
        bypassingMemory.insert(title)
        f.renewed += 1
        renewedCount += 1
        LaunchArguments.log("POSTER \(title) requested again")
    }

    func renewed(_ title: String) -> Int { slot(title).renewed }

    private func slot(_ title: String) -> PosterSlot {
        if let f = slots[title] { return f }
        let f = PosterSlot()
        if kind == .poster { f.origin = Self.knownOrigins[title] }
        slots[title] = f
        return f
    }

    func snapshot(_ title: String) -> Status? { slot(title).snapshot }

    /// For get_view: "present (960×540 px)" (image there; tests compare the prefix), "none", "loading", "not requested"
    func statusText(_ title: String) -> String {
        switch slots[title]?.snapshot {
        case .image(let b)?: "present (\(b.width)×\(b.height) px)"
        case .isNone?: "none"
        case .loading?: "loading"
        case nil: "not requested"
        }
    }

    /// Series ID from a server poster path (`/api/v2/series/ser-4087/images/poster`), otherwise nil
    nonisolated static func series(off path: String) -> String? {
        let t = path.split(separator: "?")[0].split(separator: "/")
        guard let i = t.firstIndex(of: "series"), i + 1 < t.count, t[i + 1].hasPrefix("ser-") else { return nil }
        return String(t[i + 1]).removingPercentEncoding
    }

    /// Image ID of a title: episodes whose poster points to the series (inherited) share the series image
    /// (one request, one cache entry instead of a copy per episode)
    nonisolated static func identifier(_ t: TitleSummary) -> String { t.poster.flatMap(series(off:)) ?? t.id }

    func empty() {
        for f in slots.values where f.snapshot != nil { f.snapshot = nil }
        last = [:]; used = 0
        server = nil
    }

    /// Request the poster if it is not there yet or loading. Loading does not depend on the view: if SwiftUI rebuilds a
    /// tile (or scrolls it away), the request continues instead of being canceled and never repeated.
    /// A tile with this poster appears or disappears
    func appeared(_ title: String) { visibleCounts[title, default: 0] += 1 }
    func vanished(_ title: String) { visibleCounts[title] = max(0, (visibleCounts[title] ?? 1) - 1) }

    /// Still on screen: drops out of memory last
    func touch(_ title: String) {
        tick += 1
        if last[title] != nil { last[title] = tick }
    }

    func request(_ title: String, _ connection: ServerConnection) {
        tick += 1
        last[title] = tick
        guard slot(title).snapshot == nil, let e = connection.entered, connection.paired, connection.token != nil else { return }
        if server != e.key { empty(); server = e.key }
        requested += 1
        slot(title).snapshot = .loading
        // If the list names the origin only while the image is loading (the tile came from the remembered catalog, the
        // image from disk), `remember` sees the slot in state "laedt" and cannot renew it: so check here
        let named = kind == .poster ? Self.reportedOrigins[title] : nil
        // Likewise "no poster": if the list names it only during loading, the image still came from disk
        let previouslyHad = kind == .poster ? Self.hadPoster[title] : nil
        Speed.imageAsked()
        Task {
            await load(title, connection)
            Speed.imageDone()
            if kind == .poster, let now = Self.reportedOrigins[title], now != named {
                originChanged(title)
            } else if kind == .poster, previouslyHad != false, Self.hadPoster[title] == false, Self.knownOrigins[title] == nil,
                      case .image? = slot(title).snapshot {
                originChanged(title)
            }
        }
    }

    private func load(_ title: String, _ connection: ServerConnection) async {
        guard let e = connection.entered, e.key == server, let token = connection.token else { slot(title).snapshot = nil; return }
        let disk = PosterDiskCache(server: e.key, title: title, folder: kind.folder)
        var old = await disk.readFile()
        // Origin with which this image is fetched (stored next to the file afterwards)
        let origin = kind == .poster ? Self.reportedOrigins[title] : nil
        // Only its time is up: show it now, ask the server in the background. Not if it is known to be a different image.
        var showable = old.map { !$0.fresh && !$0.invalid && !$0.data.isEmpty } ?? false
        if let a = old, let origin, a.origin != origin { showable = false }
        if kind == .poster, Self.hadPoster[title] == false { showable = false }
        if let a = old, a.fresh, !a.data.isEmpty, let origin, a.origin != origin {
            // The disk holds an image of a different origin: do not show it, revalidate with If-None-Match
            old = PosterDiskCache.Content(data: a.data, etag: a.etag, fresh: false, origin: a.origin)
        }
        if kind == .poster, Self.hadPoster[title] == false, let a = old, a.fresh, !a.data.isEmpty {
            // The server names no poster, the disk still holds one (up to 24 h old): do not show it, revalidate.
            // Only one extra request for this contradiction; 304 keeps the image, 404 stores "no image".
            old = PosterDiskCache.Content(data: a.data, etag: a.etag, fresh: false, origin: a.origin)
        }
        // "No image" on disk does not apply if the list now names a poster (candidate image since server session 60):
        // otherwise the tile would stay empty for up to six hours after an app restart
        let named = kind == .poster && Self.hadPoster[title] == true
        if let old, old.fresh, old.data.isEmpty, !named {
            guard server == e.key else { return }
            withoutImage += 1
            slot(title).snapshot = .isNone
            return
        }
        if let old, old.fresh, let image = await Self.decoded(old.data, kind) {
            guard server == e.key else { return }
            fromDisk += 1
            store(title, image)
            return
        }
        if showable, let old, let image = await Self.decoded(old.data, kind) {
            guard server == e.key else { return }
            fromDisk += 1
            store(title, image)
            await connection.addressSettled()
        }
        // Series (`ser-…`) via `/series/{id}/images/poster`, otherwise the title; candidates under the server's path
        let location = title.hasPrefix("ser-") ? "series" : "titles"
        let path = kind == .candidate ? Self.candidatePath(title)
            : "/api/v2/\(location)/\(ServerConnection.pathComponent(title))/images/\(kind.path)?width=\(kind.width)"
        guard let path, let url = ServerProtocol.shared.url(path, address: e.address) else { slot(title).snapshot = .isNone; return }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("image/jpeg, image/png, image/webp", forHTTPHeaderField: "Accept")
        if let etag = old?.etag { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if bypassingMemory.remove(title) != nil { r.cachePolicy = .reloadIgnoringLocalCacheData }
        let session = connection.playbackSession ?? .shared
        do {
            // Staggered: at most four images at a time (a grid requests dozens at once); wait out 429 with Retry-After
            // as for all server calls (rate limit, at most two retries)
            waiting += 1
            pendingMax = max(pendingMax, waiting)
            let waitStart = Date()
            await Self.season.enter()
            waiting -= 1
            waitTimeMsMax = max(waitTimeMsMax, Date().timeIntervalSince(waitStart) * 1000)
            if visibleCounts[title] == 0 {
                // Scrolled away while the request was waiting: free the slot for visible tiles; if the tile appears
                // again, it requests again
                await Self.season.leave()
                skipped += 1
                if slot(title).snapshot == .loading { slot(title).snapshot = nil }
                return
            }
            let result: Result<(Data, HTTPURLResponse?), Error>
            let request = r
            do {
                result = .success(try await RequestLimit.run(server: e.address) {
                    let (d, a) = try await session.data(for: request)
                    return (d, a as? HTTPURLResponse)
                })
            } catch { result = .failure(error) }
            await Self.season.leave()
            let (d, h) = try result.get()
            let status = h?.statusCode ?? 0
            guard server == e.key else { return }
            if status == 304, let old, !old.data.isEmpty {
                confirmed += 1
                await disk.refresh(fresh: Self.freshness(h), origin: origin)
                if case .image? = slot(title).snapshot {} else if let image = await Self.decoded(old.data, kind) { store(title, image) }
            } else if status == 200, let image = await Self.decoded(d, kind) {
                fetched += 1
                await disk.writeFile(d, etag: h?.value(forHTTPHeaderField: "ETag"), fresh: Self.freshness(h), origin: origin)
                store(title, image)
            } else if status != 404, case .image? = slot(title).snapshot {
                // Server has trouble: the image shown stays
                failure += 1
            } else {
                if case .image(let b)? = slot(title).snapshot { used -= b.bytesPerRow * b.height }
                slot(title).snapshot = .isNone
                if status == 404 { withoutImage += 1; await disk.writeFile(Data(), etag: nil, fresh: Self.withoutDeadline) } else { failure += 1 }
            }
        } catch {
            guard server == e.key else { return }
            // Network error: an old file is better than nothing; otherwise retry on the next appearance
            if case .image? = slot(title).snapshot {} else if let old, !old.data.isEmpty, let image = await Self.decoded(old.data, kind) {
                fromDisk += 1
                store(title, image)
            } else {
                slot(title).snapshot = nil
            }
            failure += 1
        }
    }

    /// Put an image into memory; above the limit the ones not requested for the longest drop out (not the new one)
    private func store(_ title: String, _ image: CGImage) {
        if case .image(let b)? = slot(title).snapshot { used -= b.bytesPerRow * b.height }
        slot(title).snapshot = .image(image)
        used += image.bytesPerRow * image.height
        guard used > kind.memoryLimit else { return }
        let candidates = slots.compactMap { k, v -> (String, UInt64, Int)? in
            guard k != title, case .image(let b)? = v.snapshot else { return nil }
            return (k, last[k] ?? 0, b.bytesPerRow * b.height)
        }.sorted { $0.1 < $1.1 }
        for (k, _, size) in candidates {
            guard used > kind.memoryLimit * 3 / 4 else { break }
            slots[k]?.snapshot = nil
            used -= size
            evicted += 1
        }
    }

    /// Path of a candidate image on the server: `image` from the check list, with or without `/api/v2` (the protocol says
    /// `/title/{id}/candidates/{candidate}/image`, server and sample server deliver it with the prefix). Only this path,
    /// never a foreign address: the app only asks its own server.
    nonisolated static func candidatePath(_ image: String) -> String? {
        guard image.hasPrefix("/"), !image.contains("//"), !image.contains(".."),
              image.split(separator: "?")[0].hasSuffix("/image"), image.contains("/candidates/") else { return nil }
        return image.hasPrefix("/api/v2/") ? image : "/api/v2" + image
    }

    nonisolated static func freshness(_ h: HTTPURLResponse?) -> TimeInterval {
        guard let cc = h?.value(forHTTPHeaderField: "Cache-Control"),
              let part = cc.split(separator: ",").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("max-age=") }),
              let s = TimeInterval(part.trimmingCharacters(in: .whitespaces).dropFirst(8)) else { return defaultFreshness }
        return s
    }

    nonisolated static func decoded(_ d: Data, _ kind: ImageKind = .poster) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { image(d, kind) }.value
    }

    /// JPEG, PNG, WebP via ImageIO, downscaled right away to tile size (poster: the longer side 2:3, i.e. width × 1.5)
    nonisolated static func image(_ d: Data, _ kind: ImageKind = .poster) -> CGImage? {
        guard let q = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: kind.maxLength,
                                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(q, 0, o as CFDictionary)
    }
}

/// A poster on disk: <Caches>/Poster/<Server>/<Title>.jpg, next to it .etag; expiry in the file's modification date
/// (modification date = expiry). An empty file means "no image" (404). If the disk fails, it simply goes via the network.
struct PosterDiskCache: Sendable {
    let file: URL
    let etagFile: URL
    /// The server's `poster_origin` when the image was fetched (missing for images from before Engine 39 and without one)
    let originFile: URL

    struct Content: Sendable {
        let data: Data
        let etag: String?
        let fresh: Bool
        var origin: String? = nil
        /// Discarded on purpose (`invalidate`): it may be the wrong image
        var invalid = false
    }

    init(server: String, title: String, folder: String = "Poster") {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let s = server.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        let t = title.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        let folder = base.appending(path: folder).appending(path: String(s))
        file = folder.appending(path: String(t) + ".jpg")
        etagFile = folder.appending(path: String(t) + ".etag")
        originFile = folder.appending(path: String(t) + ".origin")
    }

    func readFile() async -> Content? {
        await Task.detached(priority: .userInitiated) {
            guard let d = try? Data(contentsOf: file) else { return nil }
            let flow = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
            let etag = (try? String(contentsOf: etagFile, encoding: .utf8)).flatMap { $0.isEmpty ? nil : $0 }
            let origin = (try? String(contentsOf: originFile, encoding: .utf8)).flatMap { $0.isEmpty ? nil : $0 }
            return Content(data: d, etag: etag, fresh: flow > Date(), origin: origin, invalid: flow <= Self.discarded)
        }.value
    }

    func writeFile(_ d: Data, etag: String?, fresh: TimeInterval, origin: String? = nil) async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: file, options: .atomic)
            if let etag { try? etag.write(to: etagFile, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: etagFile) }
            remember(origin)
            flow(fresh)
        }.value
    }

    func delete() async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: etagFile)
            try? FileManager.default.removeItem(at: originFile)
        }.value
    }

    private static let discarded = Date(timeIntervalSince1970: 1)

    /// The image may be a different one by now: ask before showing it again
    func invalidate() async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.setAttributes([.modificationDate: Self.discarded], ofItemAtPath: file.path)
        }.value
    }

    /// Reset the expiry (304); with `origin` also the origin under which the image is now confirmed
    func refresh(fresh: TimeInterval, origin: String? = nil) async {
        await Task.detached(priority: .utility) {
            if let origin { remember(origin) }
            flow(fresh)
        }.value
    }

    private func remember(_ origin: String?) {
        if let origin { try? origin.write(to: originFile, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: originFile) }
    }

    private func flow(_ fresh: TimeInterval) {
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(fresh)], ofItemAtPath: file.path)
    }
}

/// Poster of a title in a 2:3 aspect ratio, with a placeholder (title and year) when the image is missing. If the image
/// is not a real poster (`poster_origin` `candidate` or `thumbnail`, server session 60), it sits fully visible in
/// the tile (fitted, with a margin at top and bottom) instead of cropped to portrait.
struct PosterImage: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let titleID: String
    let name: String
    var year: Int?
    /// Image if the title has none (episode: the poster of its series, also for servers that do not inherit it)
    var fallback: String?
    /// Where the image is placed, for the reported area (`PosterLager.merkeFlaeche`): `tile` or `detail`
    var place = "tile"
    /// Last measured areas of this view. A list row disappears and reappears without its size changing (then
    /// onGeometryChange reports nothing): on appearing the view reports the state again.
    /// Not observed state, so that measuring redraws nothing.
    private final class Mass {
        let owner = UUID()
        var image: CGSize?
        var frame: CGSize?
    }
    @State private var mass = Mass()

    /// Light background behind cut-out images: logos from Commons are often black on transparent (on the Pi Blade
    /// Runner 2049, Dune) and would not be visible on the tile's dark background
    static let plateColor = Color(white: 0.92)

    var body: some View {
        let own = ui.poster.snapshot(titleID)
        let useFallback = fallback != nil && fallback != titleID && own == .isNone
        let snapshot = useFallback ? ui.poster.snapshot(fallback!) : own
        // The series image is a real poster; only the title's own image is fitted
        let shouldFit = !useFallback && PosterCache.fitted(ui.poster.origin(titleID))
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay { content(snapshot, shouldFit: shouldFit) }
            .clipped()
            // Always report the frame (the origin can arrive after layout); it is only shown with an origin
            .onGeometryChange(for: CGSize.self) { $0.size } action: { g in
                mass.frame = g
                ui.poster.rememberSurface(place, titleID, owner: mass.owner, frame: g)
            }
            .onAppear {
                ui.poster.appeared(titleID)
                ui.poster.request(titleID, server)
                if mass.frame != nil { ui.poster.rememberSurface(place, titleID, owner: mass.owner, image: mass.image, frame: mass.frame) }
            }
            .onDisappear {
                ui.poster.vanished(titleID)
                ui.poster.forgetArea(place, titleID, owner: mass.owner)
            }
            // Image new on the server (preview image after conversion): request again
            .onChange(of: ui.poster.renewed(titleID)) { ui.poster.request(titleID, server) }
            .onChange(of: useFallback, initial: true) { _, yes in if yes, let e = fallback { ui.poster.request(e, server) } }
    }

    /// Does the image have transparent areas (PNG with alpha channel)?
    nonisolated static func isCutOut(_ b: CGImage) -> Bool {
        switch b.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    @ViewBuilder
    private func content(_ snapshot: PosterCache.Status?, shouldFit: Bool) -> some View {
        ZStack {
            if case .image(let b)? = snapshot, shouldFit {
                // Fully visible on the placeholder's background; the name is below the tile or in the page header
                let freeSpace = Self.isCutOut(b)
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                Image(decorative: b, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { g in
                        mass.image = g
                        ui.poster.rememberSurface(place, titleID, owner: mass.owner, image: g)
                    }
                    .padding(freeSpace ? 8 : 0)
                    .background(freeSpace ? Self.plateColor : Color.clear)
            } else if case .image(let b)? = snapshot {
                Image(decorative: b, scale: 1).resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                VStack(spacing: 8) {
                    Image(systemName: "film").font(.system(size: 34)).foregroundStyle(.white.opacity(0.8))
                    // Fixed dark background, hence light text in both modes (white 9.1:1, year 6.5:1 at the lighter end)
                    Text(name).font(.callout.weight(.semibold)).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(4)
                    if let year { Text(String(year)).font(.caption).foregroundStyle(.white.opacity(0.8)) }
                }
                .padding(12)
                // "laedt" looks like "keins" (finding 12): on the Pi almost all tiles have no image (115 of 121), the
                // switch from half to fully opaque flickered per tile and came bundled in one tick for a new row
            }
        }
    }
}

/// Background image of a title, blurred and dimmed, fills the available space; without an image (404, loading)
/// nothing. Decorative: invisible to accessibility. Identifier `backdrop` only when an image is there.
struct BackgroundImage: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let titleID: String
    var blurRadius: CGFloat = 40
    /// Dimming so that text on top stays readable (0 = none)
    var dimming: Double = 0.55

    var body: some View {
        let snapshot = ui.backdrop.snapshot(titleID)
        Color.clear
            .overlay {
                if case .image(let b)? = snapshot {
                    Image(decorative: b, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        .blur(radius: blurRadius, opaque: true)
                        .overlay(Color.black.opacity(dimming))
                        .transition(.opacity)
                        .identifier("background")
                }
            }
            .clipped()
            .animation(.easeInOut(duration: 0.4), value: snapshot)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .onAppear { ui.backdrop.request(titleID, server) }
            .onChange(of: titleID) { _, t in ui.backdrop.request(t, server) }
    }
}

extension View {
    /// Blurred background image behind a list row (header of the detail page). With an image: dark color scheme for
    /// the row so the text stays light; dimmed by 80 % so that secondary text (A1A1A6) reaches 4.5:1 even over a white
    /// image. Without an image the row stays as it is.
    func backgroundHeader(titleID: String) -> some View { modifier(BackgroundHeader(titleID: titleID)) }
}

private struct BackgroundHeader: ViewModifier {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let titleID: String
    static let dimming = 0.8

    func body(content: Content) -> some View {
        let present: Bool = if case .image? = ui.backdrop.snapshot(titleID) { true } else { false }
        Group {
            if present {
                content
                    .environment(\.colorScheme, .dark)
                    // Environment explicitly: on the Mac the row background does not always inherit it when switching
                    // from one detail page to the next ("No Observable object of type ServerConnection", crash tit-2002 ->
                    // tit-2001 via control, Engine 44)
                    .listRowBackground(BackgroundImage(titleID: titleID, blurRadius: 40, dimming: Self.dimming)
                        .environment(server).environment(ui))
            } else {
                content
            }
        }
        .onAppear { ui.backdrop.request(titleID, server) }
    }
}


/// At most `limit` tasks at a time; the rest wait in order (load posters staggered).
actor Season {
    let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func enter() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { running = max(0, running - 1) } else { waiting.removeFirst().resume() }
    }
}
