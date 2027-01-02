import CineviaControl
import CineviaEngine
import CineviaProtocol
import Foundation
import Observation

// Time rules of a child (docs/server.md "Kids area"). The server keeps the account over all devices and refuses what no longer
// fits; the app shows what is left, lets what is playing run to a natural end and then says goodbye. An older server names no
// `times` for a child: then nothing about it appears.

@Observable @MainActor
final class KidsTime {
    /// What a playback needs to begin (again)
    struct Start: Equatable {
        var title: String
        var file: String?
        var position: Double?
    }

    enum Screen: Identifiable, Equatable {
        /// Over for today, or a film is more than what is left
        case over(Start?)
        /// Would pause at the end of a chapter today: ask first
        case tooLong(Start)
        /// PIN, then more time, film evening, watching together, another profile
        case parents(Start?)

        var id: String {
            switch self {
            case .over: "over"
            case .tooLong: "tooLong"
            case .parents: "parents"
            }
        }
    }

    /// The playback paths are static (LibraryPlayback)
    @ObservationIgnored static weak var shared: KidsTime?

    /// nil: no rules known for this profile
    private(set) var today: ChildToday?
    var screen: Screen?
    /// Short line over the picture: it ends soon
    private(set) var endsSoon = false

    @ObservationIgnored private var on = false
    @ObservationIgnored private var confirmed: String?
    @ObservationIgnored private var stop: (title: String, position: Double)?
    @ObservationIgnored private var asked = Date.distantPast
    @ObservationIgnored private var endSeen: String?
    @ObservationIgnored var play: ((Start) async -> Void)?

    /// Longest time over the limit, like the server
    nonisolated static let grace: Double = 15 * 60
    /// A film with more minutes than this over what is left is asked about
    static let askedCode = "kids_asked"

    init() { Self.shared = self }

    // MARK: Pure rules (tests in the debug check `-kids-time-check`)

    /// Where what is playing ends: at its own end, otherwise at the next chapter, at the latest after `rest` seconds
    nonisolated static func stopPosition(_ position: Double, duration: Double, chapters: [Double], rest: Double) -> Double {
        let latest = position + max(0, rest)
        if duration > 0, duration <= latest { return duration }
        // Not in the first seconds: the notice should be read first
        return chapters.sorted().first { $0 >= position + min(20, rest) && $0 <= latest } ?? latest
    }

    nonisolated static func fits(cost: Int, runtime: Double?, _ t: ChildToday) -> Bool {
        guard t.limited else { return true }
        guard t.reason == nil else { return false }
        if let left = t.piecesLeft { return cost <= left }
        guard let runtime, let left = t.minutesLeft else { return true }
        return runtime <= Double(left * 60) + 60
    }

    // MARK: State

    var isOver: Bool { today?.reason != nil }

    func clear() {
        on = false
        today = nil
        stop = nil
        endsSoon = false
        confirmed = nil
        if case .parents = screen {} else { screen = nil }
    }

    func refresh(_ server: ServerConnection) async {
        guard on, server.paired, let c = server.client else { return }
        asked = Date()
        if let t = try? await c.json(ChildToday.self, "GET", "/kids/today"), on { today = t }
    }

    func set(_ t: ChildToday) { if on { today = t } }

    /// While a child with time rules uses this device
    func run(server: ServerConnection, session: AppSession, engine: PlaybackEngine) async {
        on = true
        defer { clear() }
        await refresh(server)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            if Date().timeIntervalSince(asked) >= (session.playing ? 15 : 60) { await refresh(server) }
            await check(server: server, session: session, engine: engine)
        }
    }

    private func check(server: ServerConnection, session: AppSession, engine: PlaybackEngine) async {
        guard session.playing, let title = session.titleID else { stop = nil; endsSoon = false; endSeen = nil; return }
        if engine.state == .ended {
            // The last report has to be in the account first
            guard endSeen != title else { return }
            endSeen = title
            try? await Task.sleep(for: .seconds(3))
            await refresh(server)
            if isOver, engine.state == .ended { finish(nil, session: session, engine: engine) }
            return
        }
        guard let t = today, t.limited, let by = t.stopBy.flatMap({ ISO8601DateFormatter().date(from: $0) }), !session.isStarting else {
            stop = nil
            endsSoon = false
            return
        }
        let rest = min(Self.grace, by.timeIntervalSinceNow)
        if stop?.title != title {
            let p = Self.stopPosition(engine.currentTime, duration: engine.duration, chapters: engine.chapters.map(\.start.seconds), rest: rest)
            stop = (title, p)
            LaunchArguments.log("KIDS_TIME ends at \(TimeFormat.text(p))")
            endsSoon = true
            Task { [weak self] in try? await Task.sleep(for: .seconds(8)); self?.endsSoon = false }
        }
        // The end of the title comes by itself
        guard let s = stop, rest <= 0 || (engine.currentTime >= s.position && s.position < engine.duration - 1) else { return }
        finish(Start(title: title, file: session.fileID, position: engine.currentTime), session: session, engine: engine)
    }

    private func finish(_ resume: Start?, session: AppSession, engine: PlaybackEngine) {
        LaunchArguments.log("KIDS_TIME over at \(TimeFormat.text(engine.currentTime))")
        engine.pause()
        session.closeNow(engine: engine)
        stop = nil
        endsSoon = false
        screen = .over(resume)
    }

    // MARK: Starting

    /// Before a playback: a film that does not fit into the minutes left is asked about, everything else decides the server
    static func beforeStart(_ s: Start, server: ServerConnection) async throws {
        guard let k = shared, k.on else { return }
        if k.confirmed == s.title { k.confirmed = nil; return }
        await k.refresh(server)
        guard let t = k.today, t.limited, t.reason == nil, t.piecesLeft == nil, let left = t.minutesLeft,
              let d = try? await server.title(s.title), let length = d.variants.compactMap(\.tech.duration).max() ?? MetadataRows.runtime(d),
              length - (s.position ?? 0) > Double(left * 60) + grace else { return }
        k.screen = .tooLong(s)
        throw ControlError(askedCode, "Does not fit into the time left today; waiting for an answer on the screen.", status: 409)
    }

    /// The server refused a start: say goodbye instead of an error
    static func refused(_ error: Error, _ s: Start, server: ServerConnection) async {
        guard let k = shared, k.on, (error as? ControlError)?.code == "kids_time_over" else { return }
        await k.refresh(server)
        k.screen = .over(s)
    }

    func startAnyway(_ s: Start) {
        confirmed = s.title
        again(s)
    }

    /// Closes the screen and goes on with what was meant to play
    func again(_ s: Start?) {
        screen = nil
        guard let s, let play else { return }
        Task {
            // The cover has to be gone before the player appears
            try? await Task.sleep(for: .milliseconds(600))
            await play(s)
        }
    }

    // MARK: Parents

    func change(_ child: String, _ a: ChildTodayChange, server: ServerConnection) async throws -> ChildToday {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.") }
        let t = try await c.json(ChildToday.self, "PATCH", "/kids/profiles/\(child)/today", body: a)
        set(t)
        return t
    }

    func read(_ child: String, server: ServerConnection) async throws -> ChildToday {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.") }
        return try await c.json(ChildToday.self, "GET", "/kids/profiles/\(child)/today")
    }
}

/// The words for amounts and hours
enum KidsTimeText {
    /// An episode counts 1, a film 2
    static func pieces(_ n: Int) -> String {
        if n == 1 { return String(localized: "1 episode") }
        if n == 2 { return String(localized: "1 film or 2 episodes") }
        if n % 2 == 0 { return String(localized: "\(n / 2) films or \(n) episodes") }
        return String(localized: "\(n) episodes")
    }

    static func minutes(_ n: Int) -> String { String(localized: "\(n) minutes") }

    static func amount(_ r: ChildDayRule, _ u: TimeUnit) -> String { u == .minutes ? minutes(r.minutes) : pieces(r.pieces) }

    /// "16:00" as the device writes times
    static func clock(_ s: String) -> String {
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2, p[0] < 24, let d = Calendar.current.date(bySettingHour: p[0], minute: p[1], second: 0, of: Date()) else { return s }
        return d.formatted(date: .omitted, time: .shortened)
    }

    static func rule(_ r: ChildDayRule, _ u: TimeUnit) -> String { "\(amount(r, u)), \(clock(r.from))–\(clock(r.to))" }

    /// What is left today, in one line
    static func left(_ t: ChildToday) -> String {
        if t.evening { return String(localized: "Movie night, no limit today") }
        if t.togetherUntil != nil { return String(localized: "Watching together, does not count") }
        guard t.limited else { return String(localized: "No limit today") }
        switch t.reason {
        case .hours?: return t.from.map { String(localized: "Watching starts at \(clock($0))") } ?? String(localized: "That's all for today")
        case .some: return String(localized: "That's all for today")
        case nil: return t.piecesLeft.map { String(localized: "\(pieces($0)) left today") } ?? String(localized: "\(minutes(t.minutesLeft ?? 0)) left today")
        }
    }

    /// The hours of today have not begun yet
    static func isBefore(_ t: ChildToday, now: Date = Date()) -> Bool {
        guard t.reason == .hours, let p = t.from?.split(separator: ":").compactMap({ Int($0) }), p.count == 2 else { return false }
        let c = Calendar.current.dateComponents([.hour, .minute], from: now)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0) < p[0] * 60 + p[1]
    }
}
