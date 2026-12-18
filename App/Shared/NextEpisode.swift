import CineviaProtocol
import CineviaControl
import SwiftUI

// Automatically continue with the next episode: when an episode starts, the app looks up the one after it
// (GET /titles/{id}, GET /series/{id}/episodes). When playback ends, the card "Next episode in 10 s" appears with poster,
// "Play Now" (focus) and "Cancel"; after 10 s the episode starts by itself. Not after the last episode of a season or
// of the series (a pause is intended there), not for movies, not when the age rating hides the episode, and not when
// the setting "Autoplay Next Episode" is off.

@Observable @MainActor
final class NextEpisode {
    static let waitTime: TimeInterval = 10

    /// Episode after the current one (nil: none, see `reason`)
    private(set) var candidate: TitleSummary?
    /// Why there is no candidate: film, last_of_season, last_of_series, hidden, unknown
    private(set) var reason: String?
    /// Title for which `candidate` was determined
    private(set) var forValue: String?
    /// Visible card (at the end of playback)
    private(set) var map: TitleSummary?
    /// Time at which the card starts by itself
    private(set) var startsAt: Date?
    /// Last canceled (for get_view and tests)
    private(set) var canceled = false

    @ObservationIgnored var play: ((TitleSummary) async -> Void)?
    @ObservationIgnored private var countdown: Task<Void, Never>?
    @ObservationIgnored private var query = 0

    /// Look up the candidate for the current title (at the start of every playback)
    func determine(_ titleID: String?, server: ServerConnection, approval: AgeRating) async {
        query += 1
        let nr = query
        guard let titleID else { candidate = nil; reason = nil; forValue = nil; return }
        guard titleID != forValue else { return }
        forValue = titleID
        candidate = nil
        reason = nil
        guard let t = try? await server.title(titleID) else { if nr == query { reason = "unknown" }; return }
        guard t.kind == .episode, let reference = t.identity.series else { if nr == query { reason = "film" }; return }
        guard let episodes = try? await server.episodes(series: Series.key(reference)), nr == query else {
            if nr == query { reason = "unknown" }
            return
        }
        let r = Self.next(after: titleID, season: reference.season, episode: reference.episode, in: episodes)
        if let f = r.episode, !approval.visible(f.id) {
            reason = "hidden"
        } else {
            candidate = r.episode
            reason = r.reason
        }
    }

    /// Pure logic (self-test): the episode directly after it in the same season
    nonisolated static func next(after id: String, season: Int, episode: Int, in episodes: [TitleSummary]) -> (episode: TitleSummary?, reason: String?) {
        let sorted = episodes.filter { $0.series != nil }
            .sorted { ($0.series!.season, $0.series!.episode) < ($1.series!.season, $1.series!.episode) }
        let following = sorted.first { s in
            guard let b = s.series, s.id != id else { return false }
            return (b.season, b.episode) > (season, episode)
        }
        guard let following else { return (nil, "last_of_series") }
        guard following.series?.season == season else { return (nil, "last_of_season") }
        return (following, nil)
    }

    /// Playback ended: show the card and count down
    func onEnd(on: Bool) {
        guard on, let k = candidate, map == nil else { return }
        map = k
        canceled = false
        startsAt = Date().addingTimeInterval(Self.waitTime)
        countdown?.cancel()
        countdown = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.waitTime))
            guard !Task.isCancelled else { return }
            // Do not cancel itself: jetzt() cancels `countdown`, which would be this task including its network requests
            self?.countdown = nil
            await self?.now()
        }
    }

    func now() async {
        countdown?.cancel()
        countdown = nil
        guard let f = map else { return }
        map = nil
        startsAt = nil
        await play?(f)
    }

    func cancel() {
        countdown?.cancel()
        countdown = nil
        if map != nil { canceled = true }
        map = nil
        startsAt = nil
    }

    /// Card gone without counting as a cancel (new playback, player closed)
    func dismiss() {
        countdown?.cancel()
        countdown = nil
        map = nil
        startsAt = nil
    }

    func rest(_ now: Date = Date()) -> Int? {
        startsAt.map { max(0, Int(($0.timeIntervalSince(now)).rounded(.up))) }
    }

    static func name(_ f: TitleSummary) -> String {
        f.series.map { "\(Series.short($0)) · \($0.episodeTitle ?? f.title)" } ?? f.title
    }

    func json(on: Bool) -> JSONValue {
        var o: [String: JSONValue] = ["on": .bool(on), "title_id": forValue.map { .text($0) } ?? .null,
                                     "reason": reason.map { .text($0) } ?? .null, "canceled": .bool(canceled),
                                     "wait_time_s": .whole(Int(Self.waitTime))]
        o["candidate"] = candidate.map { k in .object(["title_id": .text(k.id), "name": .text(Self.name(k))]) } ?? .null
        o["card"] = map.map { k in .object(["title_id": .text(k.id), "name": .text(Self.name(k)), "remaining_s": .whole(rest() ?? 0)]) } ?? .null
        return .object(o)
    }
}

/// Card at the end of an episode: poster, "Next episode in 7 s", name, "Play Now" (focus), "Cancel".
struct NextEpisodeCard: View {
    @Environment(AppUI.self) private var ui
    let episode: TitleSummary
    @FocusState private var focus: String?

    #if os(tvOS)
    static let posterWidth: CGFloat = 200
    #else
    static let posterWidth: CGFloat = 90
    #endif

    var body: some View {
        let n = ui.nextEpisode
        HStack(alignment: .top, spacing: 24) {
            PosterImage(titleID: PosterCache.identifier(episode), name: episode.title, year: episode.year, fallback: episode.series.map(Series.key))
                .frame(width: Self.posterWidth)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Next episode in \(n.rest(context.date) ?? 0) s")
                        .font(.headline)
                        .monospacedDigit()
                }
                .identifier("next_episode_rest")
                Text(NextEpisode.name(episode)).font(.title3).lineLimit(2)
                if let s = episode.series { Text(s.title).foregroundStyle(.secondaryText) }
                HStack(spacing: 16) {
                    Button { Task { await n.now() } } label: { Label("Play Now", systemImage: "play.fill") }
                        .focused($focus, equals: "now")
                        .identifier("next_episode_now")
                    Button("Cancel") { n.cancel() }
                        .focused($focus, equals: "cancel")
                        .identifier("next_episode_cancel")
                }
            }
        }
        .padding(28)
        // Almost opaque: over a colorful last frame a material would stay too transparent for 4.5:1
        .background(Color.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 20))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .identifier("next_episode")
        #if os(tvOS)
        .focusSection()
        #endif
        .onAppear {
            Task {
                // Several times: the control bar appears at the end and would otherwise take the focus
                for ms in [100, 400, 800] {
                    try? await Task.sleep(for: .milliseconds(ms))
                    if focus == nil { focus = "now" }
                }
            }
        }
    }
}
