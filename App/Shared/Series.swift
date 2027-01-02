import CineviaProtocol
import CineviaControl
import SwiftUI

// Series in the library: the server keeps every episode as its own title (`kind: episode`, `series {title, season,
// folge}`). The app groups them by series (TMDB ID of the series, otherwise the name) and shows seasons and episodes
// below with the state per episode. Continue Watching names the next unwatched episode per series.

/// A series made of its episodes.
struct Series: Identifiable, Equatable {
    /// ID as on the server: `ser-4087`, `ser-Q23558`, `ser-n-misfits`
    let id: String
    let title: String
    /// Sorted by season and episode; empty while the episodes of a server series are not loaded yet
    var episodes: [TitleSummary]
    /// Entry from `GET /series` (seasons, episode count, first and next episode, poster); nil with own grouping
    var server: CineviaProtocol.Series? = nil
    /// For search hits: the episode the server named first (best hit, with `match_reason`)
    var bestMatch: TitleSummary? = nil

    /// Series ID as on the server (`GET /series`, `?series=`; server from 05146b6): `ser-<tmdb>`, otherwise
    /// `ser-<Wikidata>`, otherwise `ser-n-<name>`. The same rule also for the own grouping (server without `/series`),
    /// so that IDs (`series:ser-4087`) and Continue Watching are the same on both paths.
    static func key(_ s: SeriesReference) -> String {
        if let t = s.tmdbId { return "ser-\(t)" }
        if let w = s.wikidataId, w.first == "Q", w.count > 1, w.dropFirst().allSatisfy(\.isNumber) { return "ser-\(w)" }
        return "ser-n-" + namePart(s.title)
    }

    /// Like `Catalog.namePart` in the server: lowercase letters and digits, umlauts spelled out, otherwise a hyphen
    static func namePart(_ s: String) -> String {
        var r = ""
        for c in s.lowercased() {
            switch c {
            case "\u{E4}": r += "ae"
            case "\u{F6}": r += "oe"
            case "\u{FC}": r += "ue"
            case "\u{DF}": r += "ss"
            case "a"..."z", "0"..."9": r.append(c)
            default: if !r.isEmpty, r.last != "-" { r += "-" }
            }
        }
        while r.last == "-" { r.removeLast() }
        return r.isEmpty ? "untitled" : r
    }

    /// Key of a server series: its `id` from `GET /series` (the own grouping builds the same one)
    static func key(_ s: CineviaProtocol.Series) -> String { s.id }

    /// Episodes still missing (server series, not opened)
    var episodesMissing: Bool { server != nil && episodes.isEmpty }

    /// Episodes that represent the show before its episodes are loaded (format chips)
    var sampleEpisodes: [TitleSummary] {
        episodes.isEmpty ? [server?.firstEpisode, server?.nextEpisode].compactMap { $0 } : episodes
    }

    var seasons: [(number: Int, episodes: [TitleSummary])] {
        Dictionary(grouping: episodes) { $0.series?.season ?? 0 }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// Poster: the series' own (`Series.poster` at `/series/{id}/images/poster`, server from 05146b6), otherwise that of
    /// the first episode (older servers: there `Series.poster` points to an episode)
    var posterTitleID: String {
        if let p = server?.poster, let s = PosterCache.series(off: p) { return s }
        return episodes.first?.id ?? server?.firstEpisode.id ?? id
    }

    var seasonCount: Int { episodesMissing ? server!.seasons.count : seasons.count }
    var episodeCount: Int { episodesMissing ? server!.episodes : episodes.count }

    var subLine: String {
        String(localized: "\(seasonCount) seasons") + " · " + String(localized: "\(episodeCount) episodes")
    }

    /// Next episode for Continue Watching: the one played last if it is not finished, otherwise the first unwatched one
    /// after it (or the first unwatched one at all). nil: everything watched or nothing started.
    ///
    /// The same episode can exist several times, one title per version (on the Pi all 62 episodes of Breaking Bad as
    /// MKV and as disc image, finding 21): an episode counts as watched if one of its titles is watched, and for the
    /// next episode the row takes a title already started, otherwise the one at the same position as the one watched
    /// last (MKV stays MKV). Previously the watched S01E01 (MKV) was followed by S01E01 from the disc image.
    func next(_ statuses: [String: PlaybackProgress]) -> (episode: TitleSummary, snapshot: PlaybackProgress?)? {
        let started = episodes.compactMap { f in statuses[f.id].map { (f, $0) } }
        guard let last = started.max(by: { $0.1.changedAt < $1.1.changedAt }) else { return nil }
        // Not finished: the same episode (below 5 s the row shows "next:", not "at")
        if !last.1.watched { return (last.0, last.1) }
        // Episodes in catalog order, same season and episode together (without an episode number each title on its own)
        func key(_ t: TitleSummary) -> String {
            guard let b = t.series, b.episode > 0 else { return "title:" + t.id }
            return "\(b.season):\(b.episode)"
        }
        var groups: [(key: String, title: [TitleSummary])] = []
        var space: [String: Int] = [:]
        for f in episodes {
            let k = key(f)
            if let i = space[k] { groups[i].title.append(f) } else { space[k] = groups.count; groups.append((k, [f])) }
        }
        let watched = Set(groups.filter { $0.title.contains { statuses[$0.id]?.watched == true } }.map(\.key))
        let fromPoint = space[key(last.0)] ?? 0
        let spot = groups[fromPoint].title.firstIndex { $0.id == last.0.id } ?? 0
        let row = groups[fromPoint...].dropFirst() + groups[..<fromPoint]
        guard let g = row.first(where: { !watched.contains($0.key) }) else { return nil }
        let n = g.title.first { statuses[$0.id] != nil } ?? g.title[min(spot, g.title.count - 1)]
        return (n, statuses[n.id])
    }

    static func short(_ s: SeriesReference?) -> String {
        guard let s else { return "" }
        return String(format: "S%02dE%02d", s.season, s.episode)
    }
}

/// Library entry: a movie (or a title without a series) or a whole series.
enum LibraryEntry: Identifiable, Equatable {
    case title(TitleSummary)
    case series(Series)

    /// ID as in `get_view`: `title:<id>` or `series:<key>`
    var id: String {
        switch self {
        case .title(let t): "title:\(t.id)"
        case .series(let s): "series:\(s.id)"
        }
    }

    var name: String {
        switch self {
        case .title(let t): t.title
        case .series(let s): s.title
        }
    }

    /// Group episodes by series; the series is placed where its first episode was.
    static func group(_ list: [TitleSummary]) -> [LibraryEntry] {
        var episodes: [String: [TitleSummary]] = [:]
        var names: [String: String] = [:]
        var row: [LibraryEntry?] = []
        var space: [String: Int] = [:]
        var best: [String: TitleSummary] = [:]
        for t in list {
            guard let s = t.series else { row.append(.title(t)); continue }
            let k = Series.key(s)
            if space[k] == nil { space[k] = row.count; row.append(nil); names[k] = s.title; best[k] = t }
            episodes[k, default: []].append(t)
        }
        for (k, i) in space {
            let f = episodes[k, default: []].sorted { ($0.series?.season ?? 0, $0.series?.episode ?? 0) < ($1.series?.season ?? 0, $1.series?.episode ?? 0) }
            row[i] = .series(Series(id: k, title: names[k] ?? k, episodes: f,
                                    bestMatch: best[k]?.matchReason == nil ? nil : best[k]))
        }
        return row.compactMap { $0 }
    }
}

/// Seasons and episodes of a series, with the state per episode (watched, started with a bar). IDs: `episode:<title>`.
struct SeriesView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    #endif
    let id: String
    @FocusState private var focus: String?
    /// Season for which the "convert?" prompt is open, and result or error per season
    @State private var transcodePrompt: Int?

    private var isCompact: Bool {
        #if os(iOS)
        width == .compact
        #else
        false
        #endif
    }

    /// "Resume S01E02" / "Continue with S01E03"
    @ViewBuilder private func nextButton(_ series: Series, _ statuses: [String: PlaybackProgress]) -> some View {
        if let n = series.next(statuses), ui.approval.visible(n.episode.id) {
            Button {
                ui.path.append(.title(n.episode.id))
            } label: {
                let short = Series.short(n.episode.series)
                Label(n.snapshot == nil || n.snapshot?.watched == true ? String(localized: "Continue with \(short)")
                      : String(localized: "Resume \(short)"), systemImage: "play.fill")
            }
            .buttonStyle(AppButtonStyle(kind: .white))
            .controllable("next:\(n.episode.id)", focus: $focus)
            .padding(.top, 8)
        }
    }

    private func releaseButton(_ series: Series) -> some View {
        ReleaseButton(item: .series(series.id), name: series.title)
            .buttonStyle(AppButtonStyle(kind: .glass))
            .controllable("kids_release", focus: $focus)
    }

    var body: some View {
        let series = ui.titleList.series(id)
        let statuses = ui.continueWatching.statuses
        List {
            if let series {
                // Header like the detail page (Engine 51): poster on the left, large title, white continue button
                Section {
                    VStack(alignment: .leading, spacing: DetailHeader.distance) {
                        HStack(alignment: .top, spacing: Self.posterSpacing) {
                            PosterImage(titleID: series.posterTitleID, name: series.title)
                                .frame(width: Mass.detailPoster)
                                .background(Palette.surface2)
                                .clipShape(RoundedRectangle(cornerRadius: DetailHeader.posterCornerRadius, style: .continuous))
                                .shadow(color: .black.opacity(0.6), radius: 30, y: 24)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: DetailHeader.distance) {
                                Text(series.title).font(AppFont.detailTitle).foregroundStyle(Palette.text)
                                    .lineLimit(3).minimumScaleFactor(0.6)
                                    .accessibilityAddTraits(.isHeader)
                                    .identifier("header_title")
                                Text(series.subLine).font(AppFont.meta).foregroundStyle(Palette.beside)
                                let watched = series.episodes.filter { statuses[$0.id]?.watched == true }.count
                                Text("\(watched) of \(series.episodes.count) watched").font(AppFont.sideLine).foregroundStyle(Palette.secondary2)
                                if !isCompact { nextButton(series, statuses); releaseButton(series) }
                            }
                            .frame(maxWidth: DetailHeader.textWidth, alignment: .leading)
                        }
                        // iPhone: next to the poster the German text was cut off at the edge
                        if isCompact { nextButton(series, statuses); releaseButton(series) }
                    }
                    .padding(.top, DetailHeader.up)
                    .padding(.bottom, DetailHeader.down)
                    .padding(.horizontal, DetailHeader.rand)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    #if os(tvOS)
                    .focusSection()
                    #endif
                }
                if series.episodesMissing {
                    Section { ProgressView("Loading episodes …") }
                }
                ForEach(series.seasons, id: \.number) { st in
                    Section {
                        ForEach(st.episodes.filter { ui.approval.visible($0.id) }, id: \.id) { f in
                            NavigationLink(value: AppUI.Target.title(f.id)) {
                                EpisodeRow(episode: f, snapshot: statuses[f.id], text: ui.episodeTexts.texts[f.id])
                            }
                            .controllable("episode:\(f.id)", focus: $focus)
                            .contextMenu { WatchedMenu(titleID: f.id) }
                        }
                        let open = Self.pendingTranscodes(st.episodes)
                        if !open.isEmpty, server.canMaintain != false {
                            Button { transcodePrompt = st.number } label: {
                                // wrap instead of truncating (audit "Text clipped" with large text)
                                Label {
                                    Text("Convert season for this device (\(open.count) DVDs)").fixedSize(horizontal: false, vertical: true)
                                } icon: {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                            }
                            .disabled(ui.jobs.runningBatch != nil)
                            .controllable("season_transcode:\(st.number)", focus: $focus)
                        }
                        if let t = ui.jobs.batchText["\(series.id)/\(st.number)"] {
                            Text(t).font(.callout).foregroundStyle(.secondaryText)
                                .identifier("season_transcode_state:\(st.number)")
                        }
                    } header: {
                        Text(st.number == 0 ? String(localized: "No Season") : String(localized: "Season \(st.number)"))
                            .font(AppFont.row).foregroundStyle(Palette.text).textCase(nil)
                            .accessibilityAddTraits(.isHeader)
                            .identifier("season:\(st.number)")
                    }
                }
            } else {
                Text("Series no longer in the list.").foregroundStyle(.secondaryText)
            }
        }
        .navigationTitle(series?.title ?? String(localized: "Series"))
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background {
            BackgroundLayer(titleID: series?.posterTitleID ?? id, hasBackground: false, posterID: series?.posterTitleID ?? id, kind: .detail)
                .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        #if os(iOS)
        .toolbarColorScheme(.dark, for: .navigationBar)
        // No colored accent (design): buttons, menus and bar in text color
        .tint(Palette.text)
        // Small title: the large one would overlap the page header (title, hero)
        .navigationBarTitleDisplayMode(.inline)
        #elseif os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .confirmationDialog(Text("Convert season?"), isPresented: Binding(get: { transcodePrompt != nil }, set: { if !$0 { transcodePrompt = nil } }),
                            titleVisibility: .visible, presenting: transcodePrompt) { nr in
            Button("Convert") { if let series { convert(series, season: nr) } }
                .identifier("season_transcode_yes")
            Button("Cancel", role: .cancel) {}
        } message: { nr in
            let n = series.map { Self.pendingTranscodes($0.seasons.first { $0.number == nr }?.episodes ?? []).count } ?? 0
            Text("The server converts \(n) DVDs of this season once for this device. The jobs then appear in Settings > Jobs.")
        }
        .escBack()
        .task {
            await ui.titleList.loadIfNeeded(server)
            await ui.titleList.episodes(id, server)
            await ui.continueWatching.loadIfStale(server, list: ui.titleList)
            await ui.episodeTexts.load(ui.titleList.series(id)?.episodes ?? [], server)
        }
        .focusSync($focus)
    }

    /// Episodes of the season whose DVD must first be converted for this device (`conversion: possible`); with
    /// MPEG-2 (Mac) none
    static func pendingTranscodes(_ episodes: [TitleSummary], supportsMPEG2: Bool = DVDVersion.supportsMPEG2) -> [TitleSummary] {
        supportsMPEG2 ? [] : episodes.filter { $0.conversion == .possible }
    }

    private func convert(_ series: Series, season nr: Int) {
        Task { _ = try? await Self.convert(series, season: nr, ui: ui, server: server) }
    }

    /// POST /jobs/batch: with a season via series_id (the server takes all episodes of the season, including those
    /// not loaded), "No Season" via the episodes.
    /// Result or error then appear below the season (`batchText`); control: aktivieren staffel_umwandeln:<n>.
    @discardableResult
    static func convert(_ series: Series, season nr: Int, ui: AppUI, server: ServerConnection) async throws -> BatchResult? {
        let episodes = pendingTranscodes(series.seasons.first { $0.number == nr }?.episodes ?? [])
        guard !episodes.isEmpty else { return nil }
        // The ID of the own grouping follows the same rule as the server's; if the server does not know it after all
        // (404 series_unknown), the loaded episodes go as title_ids
        let episodeBatch = JobBatch(kind: .convertVideo, titleIds: episodes.map(\.id))
        let cache = ui.jobs, key = "\(series.id)/\(nr)"
        cache.runningBatch = key
        defer { cache.runningBatch = nil }
        do {
            let e: BatchResult
            if nr > 0 {
                do {
                    e = try await cache.batch(JobBatch(kind: .convertVideo, seriesId: series.id, season: nr), server: server)
                } catch let f as ControlError where f.status == 404 {
                    e = try await cache.batch(episodeBatch, server: server)
                }
            } else {
                e = try await cache.batch(episodeBatch, server: server)
            }
            ui.titleList.setTranscoding(Set(e.items.compactMap(\.titleId)), .waiting)
            cache.batchText[key] = TaskStore.batchText(e)
            return e
        } catch {
            cache.batchText[key] = ErrorText.display(error)
            throw error
        }
    }

    #if os(tvOS)
    static let posterSpacing: CGFloat = 56
    #else
    static let posterSpacing: CGFloat = 20
    #endif
}

struct EpisodeRow: View {
    let episode: TitleSummary
    let snapshot: PlaybackProgress?
    /// Episode title and description from the metadata (`EpisodeTexts`), if already loaded
    var text: EpisodeTexts.Text? = nil

    var body: some View {
        HStack(spacing: 14) {
            Text(String(format: "%02d", episode.series?.episode ?? 0)).monospacedDigit().foregroundStyle(.secondaryText)
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.name(episode, text)).foregroundStyle(episode.available ? Color.primary : Color.secondaryText)
                if let b = text?.description {
                    Text(b).font(.caption).foregroundStyle(.secondaryText).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .identifier("episode_text:\(episode.id)")
                }
                if let s = snapshot, !s.watched, let d = s.duration, d > 0 {
                    ProgressView(value: min(1, s.position / d)).frame(maxWidth: 240)
                    Text("\(TimeFormat.duration(max(0, d - s.position))) left").font(.caption).foregroundStyle(.secondaryText)
                } else if let l = episode.runtimeExpected {
                    Text(TimeFormat.duration(l)).font(.caption).foregroundStyle(.secondaryText)
                }
                if episode.damaged == true {
                    Label(Damaged.short, systemImage: Damaged.symbol).font(.caption).foregroundStyle(Color.warningText)
                        .identifier("episode_damaged:\(episode.id)")
                }
            }
            Spacer()
            if snapshot?.watched == true {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("watched")
            }
        }
    }

    /// Episode title (from the metadata in the app's language, otherwise from the identity), otherwise "Episode n"
    static func name(_ f: TitleSummary, _ text: EpisodeTexts.Text? = nil) -> String {
        if let t = text?.title, !t.isEmpty { return t }
        if let t = f.series?.episodeTitle, !t.isEmpty { return t }
        if let s = f.series { return String(localized: "Episode \(s.episode)") }
        return f.title
    }

    /// For `get_view`
    static func details(_ f: TitleSummary, _ s: PlaybackProgress?) -> String {
        var parts = [Series.short(f.series)]
        if let s { parts.append(s.watched ? String(localized: "watched") : String(localized: "at \(TimeFormat.text(s.position))")) }
        if !f.available { parts.append(Availability.short(f.availableReason)) }
        if f.damaged == true { parts.append(Damaged.short) }
        return parts.joined(separator: " · ")
    }
}

/// Episode title and description per episode from `GET /title/{id}` (metadata). `GET /series/{id}/episodes` only returns
/// the short form without description; so the series view fetches the texts of its episodes afterwards, four at a
/// time, each once (also without metadata: then empty). Server request: `episodeDescription` in the short form
/// (docs/offen.md).
@Observable @MainActor
final class EpisodeTexts {
    struct Text: Equatable {
        var title: String?
        var description: String?
    }

    private(set) var texts: [String: Text] = [:]
    /// Requests to `GET /title/{id}` for episode texts (diagnostics in get_view)
    private(set) var requests = 0
    @ObservationIgnored private var requested: Set<String> = []

    static func text(_ t: Title) -> Text {
        let m = t.metadata
        let b = [m?.episodeDescription, m?.content].compactMap { $0 }.first { !$0.isEmpty }
        return Text(title: m?.episodeTitle?.nilIfEmpty, description: b)
    }

    func load(_ episodes: [TitleSummary], _ server: ServerConnection) async {
        let open = episodes.map(\.id).filter { !requested.contains($0) }
        guard !open.isEmpty else { return }
        requested.formUnion(open)
        // In blocks of four: few requests at a time, the top episodes first
        var i = 0
        while i < open.count {
            let block = Array(open[i..<min(i + 4, open.count)])
            i += block.count
            let jobs = block.map { id in Task { @MainActor in try? await server.title(id) } }
            for n in block.indices {
                let t = await jobs[n].value
                requests += 1
                if let t { texts[block[n]] = Self.text(t) } else { requested.remove(block[n]) }
            }
        }
    }

    func empty() {
        texts = [:]
        requested = []
    }
}

#if DEBUG || TESTMODE
extension Series {
    /// Self-test with made-up data (`-series-check` and App/UnitTests): grouping, next episode, Continue Watching row.
    /// Returns the errors (empty = good).
    @MainActor static func selfCheck() -> [String] {
        var f: [String] = []
        func episode(_ id: String, _ st: Int, _ nr: Int, series: String = "Akte X", tmdb: Int? = 4087) -> TitleSummary {
            TitleSummary(id: id, kind: .episode, title: "\(series) S\(st)E\(nr)", status: .suggestion,
                      series: SeriesReference(tmdbId: tmdb, title: series, season: st, episode: nr), available: true)
        }
        func movie(_ id: String) -> TitleSummary { TitleSummary(id: id, kind: .movie, title: "Film \(id)", status: .suggestion, available: true) }
        func snapshot(_ id: String, _ pos: Double, watched: Bool, _ time: String) -> PlaybackProgress {
            PlaybackProgress(titleId: id, position: pos, duration: 2700, watched: watched, changedAt: time)
        }
        // Catalog order shuffled: movie, episode 2, movie, episode 1 (season 2 before 1), another series without TMDB
        let list = [movie("f1"), episode("a2", 1, 2), movie("f2"), episode("a1", 1, 1), episode("b1", 2, 1),
                     episode("h1", 1, 1, series: "Dr. House", tmdb: nil), episode("a3", 1, 3)]
        let g = LibraryEntry.group(list)
        if g.map(\.id) != ["title:f1", "series:ser-4087", "title:f2", "series:ser-n-dr-house"] { f.append("grouping \(g.map(\.id))") }
        guard case .series(let ax)? = g.first(where: { $0.id == "series:ser-4087" }) else { return f + ["Akte X missing"] }
        if ax.episodes.map(\.id) != ["a1", "a2", "a3", "b1"] { f.append("order \(ax.episodes.map(\.id))") }
        if ax.seasons.map(\.number) != [1, 2] { f.append("seasons \(ax.seasons.map(\.number))") }
        // nothing started -> no next one
        if ax.next([:]) != nil { f.append("without state, still a next one") }
        // a1 watched -> a2
        var st = ["a1": snapshot("a1", 2690, watched: true, "2026-11-09T10:00:00Z")]
        if ax.next(st)?.episode.id != "a2" { f.append("after a1 watched: \(ax.next(st)?.episode.id ?? "-")") }
        // a2 started (more recent) -> a2 with state
        st["a2"] = snapshot("a2", 600, watched: false, "2026-11-09T11:00:00Z")
        if ax.next(st)?.episode.id != "a2" || ax.next(st)?.snapshot?.position != 600 { f.append("a2 started") }
        // a3 watched last -> b1 (season change), a2 open stays behind it
        st["a3"] = snapshot("a3", 2700, watched: true, "2026-11-09T12:00:00Z")
        if ax.next(st)?.episode.id != "b1" { f.append("after a3: \(ax.next(st)?.episode.id ?? "-")") }
        // last one watched, nothing after it -> the first unwatched one from the start (a2)
        st["b1"] = snapshot("b1", 2700, watched: true, "2026-11-09T13:00:00Z")
        if ax.next(st)?.episode.id != "a2" { f.append("wraparound: \(ax.next(st)?.episode.id ?? "-")") }
        // everything watched -> none
        st["a2"] = snapshot("a2", 2700, watched: true, "2026-11-09T14:00:00Z")
        if ax.next(st) != nil { f.append("everything watched, still \(ax.next(st)!.episode.id)") }
        // The same episode twice (MKV and disc image, like Breaking Bad on the Pi, finding 21): after the watched m1 (MKV)
        // comes m2 (MKV), not i1 (disc image of the same episode); if i2 is already started, i2; if i1 is open last, i1
        let bb = LibraryEntry.group([episode("m1", 1, 1, series: "Breaking Bad", tmdb: 1396), episode("i1", 1, 1, series: "Breaking Bad", tmdb: 1396),
                                             episode("m2", 1, 2, series: "Breaking Bad", tmdb: 1396), episode("i2", 1, 2, series: "Breaking Bad", tmdb: 1396),
                                             episode("m3", 1, 3, series: "Breaking Bad", tmdb: 1396), episode("i3", 1, 3, series: "Breaking Bad", tmdb: 1396)])
        if case .series(let b)? = bb.first {
            var sb = ["m1": snapshot("m1", 2700, watched: true, "2026-11-15T14:16:51Z")]
            if b.next(sb)?.episode.id != "m2" { f.append("duplicate: after m1 \(b.next(sb)?.episode.id ?? "-")") }
            sb["i1"] = snapshot("i1", 126, watched: false, "2026-11-15T14:17:09Z")
            if b.next(sb)?.episode.id != "i1" { f.append("duplicate: i1 open last \(b.next(sb)?.episode.id ?? "-")") }
            sb["m1"] = snapshot("m1", 2700, watched: true, "2026-11-16T10:00:00Z")
            if b.next(sb)?.episode.id != "m2" { f.append("duplicate: m1 last again \(b.next(sb)?.episode.id ?? "-")") }
            sb["i2"] = snapshot("i2", 300, watched: false, "2026-11-01T10:00:00Z")
            if b.next(sb)?.episode.id != "i2" { f.append("duplicate: i2 started \(b.next(sb)?.episode.id ?? "-")") }
            sb = ["i2": snapshot("i2", 2700, watched: true, "2026-11-16T10:00:00Z")]
            if b.next(sb)?.episode.id != "i3" { f.append("duplicate: after i2 \(b.next(sb)?.episode.id ?? "-")") }
        } else {
            f.append("duplicate: grouping \(bb.map(\.id))")
        }
        // Row: server order (newest first), once per series, watched movies not
        let server = [snapshot("a3", 2700, watched: true, "3"), snapshot("f1", 1200, watched: false, "2"), snapshot("a1", 2700, watched: true, "1"),
                      snapshot("f2", 2700, watched: true, "0")]
        var all: [String: PlaybackProgress] = [:]
        for s in server { all[s.titleId] = s }
        let r = ContinueWatchingList.row(server, catalog: Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) }), statuses: all, known: list)
        let expected = ["Akte X|b1|S02E01", "Film f1|f1|-"]
        let actual = r.map { "\($0.name)|\($0.titleID)|\($0.episode ?? "-")" }
        if actual != expected { f.append("row \(actual)") }
        // As on the Pi (09.11.2026, two devices): episode 1 in the middle, last reported by device B ->
        // "S01E01 · at 25:00"; then episode 1 finished -> "next: S01E02"
        let catalog = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        func line(_ s: [PlaybackProgress]) -> String {
            var m: [String: PlaybackProgress] = [:]
            for x in s where m[x.titleId] == nil { m[x.titleId] = x }
            return ContinueWatchingList.row(s, catalog: catalog, statuses: m, known: list).first
                .map { "\($0.name)|\($0.titleID)|\($0.subLine)" } ?? "-"
        }
        var inProgress = snapshot("a1", 1500, watched: false, "2026-11-09T02:00:00Z")
        inProgress.deviceId = "ger-18"
        // Expectation in the app's language (the self-test also runs in German)
        let near = String(localized: "\("S01E01") · at \("25:00")"), next = String(localized: "next: \("S01E02")")
        if line([inProgress]) != "Akte X|a1|\(near)" { f.append("in the middle: \(line([inProgress]))") }
        let end = snapshot("a1", 2670, watched: true, "2026-11-09T02:05:00Z")
        if line([end]) != "Akte X|a2|\(next)" { f.append("finished: \(line([end]))") }
        // State below 5 s does not count as started: continue with the same episode, without "at"
        if line([snapshot("a2", 3, watched: false, "2026-11-09T02:06:00Z"), end]) != "Akte X|a2|\(next)" {
            f.append("briefly played: \(line([snapshot("a2", 3, watched: false, "x"), end]))")
        }
        // Languages per series (SeriesTracks.swift) and series hidden from Continue Watching (Watched.swift)
        let ex = SeriesTracks.exception
        if ex("eng", "ger") != "eng" || ex("ger", "ger") != nil || ex("deu", "ger") != nil || ex("", "") != nil || ex("", "ger") != ""
            || ex("ger", "") != "ger" || ex("und", "ger") != nil { f.append("series languages") }
        let hides = HiddenSeries.isHidden
        if hides("2026-12-29T10:00:00Z", nil) || !hides("2026-12-29T10:00:00Z", "2026-12-29T10:00:00Z")
            || hides("2026-12-29T10:00:01Z", "2026-12-29T10:00:00Z") || !hides(nil, "2026-12-29T10:00:00Z") { f.append("hidden series") }
        return f
    }
}
#endif

/// What the server's search matched a title on (`match_reason`, server session 30), as a subtle hint on the tile.
/// Hits in the title itself need none (it is visible); unknown reasons like `content` (open enumeration).
enum MatchHint {
    static func text(_ t: TitleSummary) -> String? {
        guard let g = t.matchReason else { return nil }
        switch g {
        case .title, .titleStart, .titleWords, .titlePartial, .year: return nil
        case .originalTitle:
            if let o = t.originalTitle, !o.isEmpty { return String(localized: "Original title: \(o)") }
            return String(localized: "Original Title")
        case .series: return String(localized: "Episode of a series")
        case .cast: return String(localized: "Cast")
        case .director: return String(localized: "Director")
        case .typo: return String(localized: "Similar spelling")
        default: return String(localized: "Synopsis")
        }
    }

    /// Series tile: reason of the best episode; if the series name or an episode title matches, the episode itself
    /// ("Episode: S01E02 Pilot"), so that one sees which
    static func text(_ s: Series) -> String? {
        guard let b = s.bestMatch, let g = b.matchReason else { return nil }
        switch g {
        case .series, .title, .titleStart, .titleWords, .titlePartial:
            guard let reference = b.series else { return nil }
            let short = Series.short(reference)
            // Episode title without series name and SxxEyy (some catalogs name the episode "Series S01E02")
            var rest = b.title
            if let r = rest.range(of: s.title, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) { rest.removeSubrange(r) }
            rest = rest.replacingOccurrences(of: short, with: "", options: .caseInsensitive)
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–·:,"))
            return rest.isEmpty ? String(localized: "Episode \(short)") : String(localized: "Episode: \(short) \(rest)")
        default: return text(b)
        }
    }

    /// Identifier for UI tests and `get_view` (language independent)
    static func identifier(_ t: TitleSummary?) -> String? { t?.matchReason?.rawValue }
}
