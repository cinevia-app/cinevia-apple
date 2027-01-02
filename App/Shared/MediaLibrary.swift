import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation

// Library: read titles from the paired server, playability per track, report playback progress.
// Endpoints per protocol/openapi.yaml: GET /titles (search, limit, after), GET /titles/{id}, GET/PUT /progress/{id}.

extension ServerConnection {
    struct Page {
        var items: [TitleSummary]
        var next: Cursor?
        var total: Int?
    }

    private func pairedClient() throws -> LibraryClient {
        guard paired, let c = client else { throw ControlError("no_server", "No paired server.") }
        return c
    }

    /// One page of the title list; `after` is the cursor of the previous page, `kind` filters (e.g. movies only).
    func titlePage(search: String, after: Cursor?, limit: Int = 50, kind: TitleKind? = nil,
                    criteria: TitleList.Criteria = .init(), fsk: Int? = nil) async throws -> Page {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        let s = search.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { query.append(URLQueryItem(name: "search", value: s)) }
        if let g = criteria.genre { query.append(URLQueryItem(name: "genre", value: g)) }
        if let j = criteria.yearFrom { query.append(URLQueryItem(name: "year_from", value: String(j))) }
        if let j = criteria.yearTo { query.append(URLQueryItem(name: "year_to", value: String(j))) }
        if let o = criteria.sort { query.append(URLQueryItem(name: "sort", value: o)) }
        if let fsk { query.append(URLQueryItem(name: "fsk", value: String(fsk))) }
        if let kind { query.append(URLQueryItem(name: "kind", value: kind.rawValue)) }
        if let after { query.append(URLQueryItem(name: "after", value: after)) }
        query.append(Self.languageParameter)
        let e = try await pairedClient().json(SearchResult.self, "GET", "/titles", query: query)
        Availability.remember(e.items)
        PosterCache.remember(e.items)
        return Page(items: e.items, next: e.next, total: e.total)
    }

    /// Genres of the catalog with the number of titles (`GET /genres`), names in the app's language
    func genres() async throws -> [Genre] {
        try await pairedClient().json(GenreList.self, "GET", "/genres", query: [Self.languageParameter]).items
    }

    /// One page of `GET /series` (server from 326d1b9): series with seasons, episode count, first and next episode
    func seriesPage(after: Cursor?, limit: Int = 200) async throws -> SeriesList {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let after { query.append(URLQueryItem(name: "after", value: after)) }
        return try await pairedClient().json(SeriesList.self, "GET", "/series", query: query)
    }

    /// All episodes of a series in playback order (`GET /series/{id}/episodes`, page by page)
    func episodes(series: String) async throws -> [TitleSummary] {
        var all: [TitleSummary] = [], after: Cursor?
        for _ in 0..<50 {
            var query = [URLQueryItem(name: "limit", value: "500"), Self.languageParameter]
            if let after { query.append(URLQueryItem(name: "after", value: after)) }
            let e = try await pairedClient().json(SearchResult.self, "GET", "/series/\(Self.pathComponent(series))/episodes", query: query)
            all += e.items
            Availability.remember(e.items)
            PosterCache.remember(e.items)
            // empty page or the same cursor again: stop instead of fetching the same page again
            guard let w = e.next, !e.items.isEmpty, w != after else { break }
            after = w
        }
        return all
    }

    /// A version with its storage locations (`GET /files/{id}`)
    func file(_ id: String) async throws -> File {
        try await pairedClient().json(File.self, "GET", "/files/\(Self.pathComponent(id))")
    }

    func title(_ id: String) async throws -> Title {
        let t = try await pairedClient().json(Title.self, "GET", "/titles/\(Self.pathComponent(id))", query: [Self.languageParameter])
        PosterCache.remember(id: t.id, poster: t.images?.poster, origin: t.images?.posterOrigin)
        return t
    }

    /// Language of the metadata texts (description, genres, episode titles): the app's. The server itself falls back to
    /// the other language when a text is missing; servers without metadata ignore the parameter.
    static var textLanguage: String { ErrorText.german ? "de" : "en" }
    static var languageParameter: URLQueryItem { URLQueryItem(name: "language", value: textLanguage) }

    enum ProgressResponse {
        case snapshot(PlaybackProgress)
        /// Never played
        case none
        /// The server does not know the endpoint (404 on the path)
        case notSupported
    }

    func progress(_ title: String) async throws -> ProgressResponse {
        do {
            return .snapshot(try await pairedClient().json(PlaybackProgress.self, "GET", "/progress/\(Self.pathComponent(title))"))
        } catch let f as ControlError where f.status == 404 {
            return Self.isUnknownPath(f) ? .notSupported : .none
        }
    }

    /// PUT /progress/{title}. 409 (server has a newer state) counts as done.
    func reportProgress(_ title: String, _ m: ProgressMessage) async throws -> ProgressResponse {
        try await Self.reportProgress(title, m, pairedClient())
    }

    static func reportProgress(_ title: String, _ m: ProgressMessage, _ c: LibraryClient) async throws -> ProgressResponse {
        do {
            let a = try await c.sendMessage("PUT", "/progress/\(Self.pathComponent(title))", body: try JSONEncoder().encode(m))
            return .snapshot(try JSONDecoder().decode(PlaybackProgress.self, from: a.data))
        } catch let f as ControlError where f.status == 404 && isUnknownPath(f) {
            return .notSupported
        } catch let f as ControlError where f.status == 409 {
            return .none
        }
    }

    /// 404 because of an unknown path (server without the endpoint) instead of an unknown title
    static func isUnknownPath(_ f: ControlError) -> Bool { f.serverMessage?.code == "path_unknown" }

    static func pathComponent(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s
    }
}

// MARK: - Playability

/// What the engine on this device can do with a version, per track, from `AppFassade.capabilities`
/// (the same capabilities the app reports to the server).
struct Playability: Equatable {
    struct MediaTrack: Equatable, Identifiable {
        var id: String { "\(kind)-\(number)" }
        var kind: String
        var number: Int
        var text: String
        var language: String?
        var canPlay: Bool
        var hint: String?
    }

    var variant: Bool
    var reasons: [String]
    var video: MediaTrack?
    var audio: [MediaTrack]
    var subtitles: [MediaTrack]

    /// Like the engine's `AudioTrackChoice.needsConverter`, but in the app's language
    static var converter: String { String(localized: "not playable, needs the converter") }

    /// DVD disc image: the server converts it to H.264 once (`Transcoding`)
    static var convertible: String { String(localized: "plays here only after the server has converted this DVD once") }
    /// Everything else: the server converts video only from DVD disc images (`convert_video_only_dvd`)
    static var noConversion: String { String(localized: "not playable on this device, and the server cannot convert this format") }

    /// Not playable here, but the server can convert it
    let needsConversion: Bool

    init(_ t: Tech, capabilities f: Capabilities = AppFacade.capabilities) {
        needsConversion = t.video.map { !f.video.contains($0.codec) } == true && DVDVersion.isDVDImage(t)
        let videoHint = needsConversion ? Self.convertible : Self.noConversion
        var reasons: [String] = []
        let containerOK = f.container.contains(t.container)
        if !containerOK { reasons.append(String(localized: "Container \(t.container.rawValue): \(Self.converter)")) }

        if let v = t.video {
            let ok = f.video.contains(v.codec)
            var text = "\(Self.name(v.codec)) \(v.width)×\(v.height)"
            // Display aspect ratio from the server (DVD 720×576 is 16:9 or 4:3, not 5:4)
            if let sv = v.aspectRatio { text += " \(TechLines.aspectRatioText(sv))" }
            if let r = v.frameRate { text += " \(r.formatted(.number.precision(.significantDigits(1...4)))) fps" }
            if v.interlaced == true { text += " i" }
            let hdr = v.hdr.filter { $0 != .sdr }.map(\.rawValue)
            if !hdr.isEmpty { text += " " + hdr.joined(separator: "+") }
            // Apply rules with an HDR consequence (e.g. dv7 only from MKV) to the container like the server does
            var allowed = f.hdr ?? [.sdr]
            for r in f.rules ?? [] where r.when.container?.contains(t.container) == true && r.when.video == nil && r.when.fromResolution == nil {
                if let h = r.only.hdr { allowed = allowed.filter(h.contains) }
            }
            let unknownHDR = v.hdr.first { !allowed.contains($0) }
            video = MediaTrack(kind: "video", number: 0, text: text, language: nil, canPlay: ok,
                         hint: ok ? unknownHDR.map { String(localized: "\($0.rawValue): base layer only") } : videoHint)
            if !ok { reasons.append(String(localized: "Video \(Self.name(v.codec)): \(videoHint)")) }
        } else {
            video = nil
        }

        audio = t.audio.map { a in
            let (ok, hint) = Self.audio(a, f)
            var text = a.label ?? Self.name(a.codec)
            if let k = a.channels, !text.contains(Self.channels(k)) { text += " " + Self.channels(k) }
            if a.atmos == true { text += " Atmos" }
            return MediaTrack(kind: "audio", number: a.track, text: text, language: a.language, canPlay: ok, hint: hint)
        }
        if !t.audio.isEmpty, !audio.contains(where: \.canPlay) { reasons.append(String(localized: "no playable audio (video without sound)")) }

        subtitles = t.subtitles.map { u in
            let ok = (f.subtitles ?? []).contains(u.format)
            return MediaTrack(kind: "subtitles", number: u.track, text: u.format.rawValue.uppercased() + (u.forced == true ? " " + String(localized: "forced", comment: "Subtitles") : ""),
                        language: u.language, canPlay: ok, hint: ok ? nil : String(localized: "cannot be displayed"))
        }
        if t.encrypted == true { reasons.append(EncryptedDisc.text) }
        variant = containerOK && t.encrypted != true && (video?.canPlay ?? true)
        self.reasons = reasons
    }

    /// DTS and DTS-HD: the core (own decoder). TrueHD only with an AC-3 core (Blu-ray TS).
    static func audio(_ a: AudioTrack, _ f: Capabilities) -> (Bool, String?) {
        switch a.codec {
        case .dts, .dtshd:
            return f.audio.contains(.dts) ? (true, String(localized: "DTS core")) : (false, converter)
        case .truehd:
            if let k = a.core, f.audio.contains(k) { return (true, String(localized: "\(name(k)) core")) }
            return (false, converter)
        default:
            return f.audio.contains(a.codec) ? (true, nil) : (false, converter)
        }
    }

    static func name(_ c: VideoCodec) -> String {
        switch c {
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .mpeg2: "MPEG-2"
        case .vc1: "VC-1"
        case .av1: "AV1"
        default: c.rawValue
        }
    }

    static func name(_ c: AudioCodec) -> String {
        switch c {
        case .ac3: "AC-3"
        case .eac3: "E-AC-3"
        case .dts: "DTS"
        case .dtshd: "DTS-HD"
        case .truehd: "TrueHD"
        case .pcm: "LPCM"
        case .aac: "AAC"
        default: c.rawValue.uppercased()
        }
    }

    static func channels(_ n: Int) -> String {
        switch n {
        case 1: "1.0"
        case 2: "2.0"
        case 6: "5.1"
        case 8: "7.1"
        default: String(localized: "\(n) ch.", comment: "Audio channels")
        }
    }
}

// MARK: - Progress

/// Reports the playback progress of server titles (`AppSession.titleID`): every 30 s while playing, immediately on pause
/// and end, and on switching or closing with the last known position. If the server does not know the endpoint, the
/// reporter stays silent for this server.
@Observable @MainActor
final class ProgressReporter {
    /// The app's reporter (moving and removing a server change its pending states)
    @ObservationIgnored static weak var shared: ProgressReporter?
    /// Measurement run without humans (DiagnoseLauf, `-diag.play`): report nothing to the server so that the
    /// state for Continue Watching stays untouched (`-diag.progress 1` reports anyway)
    @ObservationIgnored static var isIdle = false
    init(defaults: UserDefaults = .standard, retryAfter: TimeInterval = 60) {
        self.defaults = defaults
        self.retryAfter = retryAfter
        pending = Self.loadPending(defaults)
        Self.shared = self
    }
    private(set) var status = "–"
    private(set) var reported = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var notSupported: String?
    /// After every reported state (Continue Watching is then considered stale)
    @ObservationIgnored var afterReport: (@MainActor () -> Void)?

    nonisolated static func isWatched(_ position: Double, of duration: Double) -> Bool { position >= duration * 0.92 }

    struct Status: Equatable {
        var title: String
        var file: String?
        var position: Double
        var duration: Double
        var playing: Bool
        /// Counts every opening (`AppSession.generation`)
        var run = 0
    }

    func start(server: ServerConnection, session: AppSession, engine: PlaybackEngine) {
        start(server: server) {
            session.titleID.map { t in
                Status(title: t, file: session.fileID, position: engine.currentTime, duration: engine.duration,
                       playing: engine.state == .playing, run: session.generation)
            }
        }
    }

    /// `playback`: what is playing right now, asked every `interval`
    func start(server: ServerConnection, interval: Duration = .seconds(2), playback: @escaping @MainActor () -> Status?) {
        guard work == nil else { return }
        work = Task { [weak self] in
            var last: Status?
            var sent: Status?
            // Server the current playback comes from
            var from: Account?
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self else { return }
                if Self.isIdle { last = nil; continue }
                if let t = self.retryAt, t < Date() {
                    self.retryAt = nil
                    await self.reportLater(server)
                }
                let now = playback()
                // Title or server switched, or closed: report the last state of the previous one, to its own server
                let new = now.flatMap { n in self.account(server, last?.title == n.title && last?.run == n.run ? from : nil) }
                if let l = last, let f = from, l.title != now?.title || f.key != new?.key {
                    if l != sent { await self.report(l, f, server) }
                    sent = nil
                    last = nil
                }
                from = new
                if let j = now, j.position > 0, j.duration > 0 {
                    let g = sent?.title == j.title ? sent : nil
                    // `-ruckel-without progress`: do not report periodically while playing (narrowing down, run AL)
                    let periodicEnabled = !StutterLog.off("progress")
                    let due = g == nil ? j.playing && j.position >= 5 && periodicEnabled
                        : (j.playing != g!.playing) || (j.playing && periodicEnabled && abs(j.position - g!.position) >= 30)
                    if due, let from {
                        await self.report(j, from, server)
                        sent = j
                    }
                    last = j
                } else if now == nil {
                    last = nil
                }
            }
        }
    }

    /// The app goes to the background: report the position right away, the loop above may not run again before that
    func reportNow(server: ServerConnection, session: AppSession, engine: PlaybackEngine) async {
        guard !Self.isIdle, let t = session.titleID, engine.currentTime > 0, engine.duration > 0,
              let from = account(server, nil) else { return }
        await report(Status(title: t, file: session.fileID, position: engine.currentTime, duration: engine.duration,
                            playing: engine.state == .playing), from, server)
    }

    /// Access to the server a title is played from; stays valid when the app switches to another server
    private struct Account {
        var key: String
        var client: LibraryClient
    }

    /// The server in use. `known`: the same playback goes on, it stays with its server even if the app switches meanwhile; made
    /// anew only when that server got another address or key (at home, away, id learned).
    private func account(_ server: ServerConnection, _ known: Account?) -> Account? {
        let e = server.paired ? server.entered : nil
        if let known {
            guard let e, (known.key == e.key) != (known.client.address == e.address) else { return known }
        }
        guard let e, let c = server.client else { return nil }
        return Account(key: e.key, client: c)
    }

    private func report(_ s: Status, _ from: Account, _ server: ServerConnection) async {
        StutterLog.shared.work("progress", detail: s.playing ? "playing" : "stopped")
        let m = ProgressMessage(position: (s.position * 10).rounded() / 10, duration: s.duration, fileId: s.file,
                                   watched: Self.isWatched(s.position, of: s.duration) ? true : nil, changedAt: AppFacade.now())
        // Meanwhile the app may have learned the server's id (the key moves from the address to it)
        let e = server.entered
        let key = e.flatMap { $0.address == from.client.address ? $0.key : nil } ?? from.key
        await sendMessage(s.title, m, Account(key: key, client: from.client))
    }

    private enum Outcome {
        /// Taken, or the server will never take it
        case done
        /// Nobody has stored it: stays pending. `others`: worth trying the next title
        case open(others: Bool)
    }

    /// What an error means for the state. Only a final answer (4xx about this title or request) ends it; server gone,
    /// overloaded (429), broken (5xx) or access not valid right now (401: the pairing can come back) do not.
    private static func outcome(_ error: Error) -> Outcome {
        // Not from the server: cancelled, or an answer (so it was taken) that cannot be read
        guard let f = error as? ControlError else { return error is CancellationError ? .open(others: false) : .done }
        if f.isConnectionError || [401, 429].contains(f.status) { return .open(others: false) }
        // `LibraryClient` passes on some statuses, everything else arrives as 502 with the server's code
        let final = [403, 404, 409, 410].contains(f.status) || ["invalid_request", "etag_stale", "method_not_allowed", "not_supported"].contains(f.code)
        return final ? .done : .open(others: true)
    }

    /// Sends a state; as long as no server has stored it, it stays pending (`pending`, the newest per title,
    /// also across a restart) and goes out with `reportLater`, once the server is back or a minute later. `changed_at` stays
    /// the time of the measurement: the server only takes it if it has no newer one (otherwise 409, then it counts as done).
    @discardableResult
    private func sendMessage(_ title: String, _ m: ProgressMessage, _ to: Account) async -> Outcome {
        let address = to.key
        guard notSupported != address else { return .done }
        var outcome = Outcome.done
        do {
            switch try await ServerConnection.reportProgress(title, m, to.client) {
            case .snapshot(let f):
                reported += 1
                afterReport?()
                status = "\(title) at \(TimeFormat.text(f.position))\(f.watched ? ", watched" : "")"
            case .none:
                status = "\(title): server has a newer state"
            case .notSupported:
                notSupported = address
                status = "off: server does not know /progress"
            }
        } catch let f as ControlError where f.isConnectionError {
            outcome = Self.outcome(f)
            status = "waiting for the server: \(title) at \(TimeFormat.text(m.position))"
        } catch {
            outcome = Self.outcome(error)
            // The server is there, so no return will trigger it
            if case .open = outcome { retryAt = Date().addingTimeInterval(retryAfter) }
            status = "error: \((error as? ControlError)?.message ?? error.localizedDescription)"
        }
        var a = pending
        if case .done = outcome {
            // A newer state went through: the older pending one is obsolete
            if let old = a[address]?[title], old.changedAt <= m.changedAt { a[address]?[title] = nil }
        } else {
            a[address, default: [:]][title] = m
        }
        if a != pending { pending = a }
        if LaunchArguments.diagnosis { LaunchArguments.log("PROGRESS \(status)") }
        return outcome
    }
    @ObservationIgnored private var retryAt: Date?
    @ObservationIgnored private let retryAfter: TimeInterval

    /// Pending states per server and title (UserDefaults `progress.pending`)
    private(set) var pending: [String: [String: ProgressMessage]] = [:] {
        didSet {
            defaults.set(try? JSONEncoder().encode(pending), forKey: "progress.pending")
        }
    }
    @ObservationIgnored private let defaults: UserDefaults
    /// States reported later since launch
    private(set) var reportedLater = 0

    /// Changed by hand: a state still waiting for the server would undo it
    func drop(_ title: String, server: ServerConnection) {
        if let k = server.key, pending[k]?[title] != nil { pending[k]?[title] = nil }
    }

    var pendingCount: Int { pending.values.reduce(0) { $0 + $1.count } }

    /// Pending states of a server (preview when removing)
    func pending(_ key: String) -> Int { pending[key]?.count ?? 0 }

    /// Server key from the address to the `server_id` (server key migration)
    static func migrate(from old: String, after new: String, defaults: UserDefaults = .standard) {
        if let m = shared {
            guard let l = m.pending[old] else { return }
            m.pending[new, default: [:]].merge(l) { a, b in a.changedAt >= b.changedAt ? a : b }
            m.pending[old] = nil
            return
        }
        guard let d = defaults.data(forKey: "progress.pending"),
              var a = try? JSONDecoder().decode([String: [String: ProgressMessage]].self, from: d), let l = a[old] else { return }
        a[new, default: [:]].merge(l) { x, y in x.changedAt >= y.changedAt ? x : y }
        a[old] = nil
        defaults.set(try? JSONEncoder().encode(a), forKey: "progress.pending")
    }

    /// Server removed: discard its pending states
    static func forget(_ key: String, defaults: UserDefaults = .standard) {
        if let m = shared { if m.pending[key] != nil { m.pending[key] = nil }; return }
        guard let d = defaults.data(forKey: "progress.pending"),
              var a = try? JSONDecoder().decode([String: [String: ProgressMessage]].self, from: d), a[key] != nil else { return }
        a[key] = nil
        defaults.set(try? JSONEncoder().encode(a), forKey: "progress.pending")
    }

    private static func loadPending(_ defaults: UserDefaults) -> [String: [String: ProgressMessage]] {
        guard let d = defaults.data(forKey: "progress.pending") else { return [:] }
        return (try? JSONDecoder().decode([String: [String: ProgressMessage]].self, from: d)) ?? [:]
    }

    /// Server back (ConnectionWatchdog), launch, or a minute after a server error: report pending states, oldest first. If the
    /// connection fails again or the server is overloaded, it stops (the next run continues).
    func reportLater(_ server: ServerConnection) async {
        guard let to = account(server, nil), let open = pending[to.key], !open.isEmpty else { return }
        for (title, m) in open.sorted(by: { $0.value.changedAt < $1.value.changedAt }) {
            if case .open(let others) = await sendMessage(title, m, to) {
                if others { continue } else { break }
            }
            reportedLater += 1
            LaunchArguments.log("PROGRESS reported later: \(title) at \(TimeFormat.text(m.position)) (\(m.changedAt))")
        }
    }
}

enum TimeFormat {
    /// 5025 -> "1:23:45", 83 -> "1:23"
    static func text(_ s: Double) -> String {
        let t = max(0, Int(s.rounded(.down)))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Technical details of a version as labeled rows: detail page (identifier `tech:<file>:<field>`) and get_view.
/// Fields: container, video (codec and profile), resolution, frame_rate (with interlacing and film frame rate for
/// pulldown), hdr, bitrate (average and peak), ton (number of tracks). Channels per audio track are in the track rows.
enum TechLines {
    struct Row: Identifiable, Equatable {
        var id: String
        var name: String
        var value: String
    }

    /// "16:9", "2,39:1" (decimal comma in German)
    static func aspectRatioText(_ s: String) -> String {
        ErrorText.german ? s.replacingOccurrences(of: ".", with: ",") : s
    }

    static func lines(_ t: Tech) -> [Row] {
        var z = [Row(id: "container", name: String(localized: "Container"), value: t.container.rawValue.uppercased()
                       + (t.playlist.map { " · \($0.name)" } ?? ""))]
        // Multiple angles (server 0.3.0, `tech.playlist.angle`): "2 angles"; chosen during playback
        if let w = t.playlist?.angle, w > 1 {
            z.append(.init(id: "angle", name: String(localized: "Angle"), value: String(localized: "\(w) angles")))
        }
        if let v = t.video {
            z.append(.init(id: "video", name: String(localized: "Video"), value: Playability.name(v.codec) + (v.profile.map { " (\($0))" } ?? "")))
            z.append(.init(id: "resolution", name: String(localized: "Resolution"), value: "\(v.width) × \(v.height)"))
            if let sv = v.aspectRatio {
                // Anamorphic (DVD): stored 720 × 576, displayed 1024 × 576
                var w = aspectRatioText(sv)
                if let fromPoint = v.displayWidth, let ah = v.displayHeight, fromPoint != v.width || ah != v.height {
                    w += " · " + String(localized: "displayed \(fromPoint) × \(ah)")
                }
                z.append(.init(id: "aspect_ratio", name: String(localized: "Aspect ratio"), value: w))
            }
            z.append(.init(id: "frame_rate", name: String(localized: "Frame rate"), value: frameRate(v)))
            z.append(.init(id: "hdr", name: String(localized: "Dynamic range"), value: hdr(v.hdr)))
        }
        if let b = t.bitrate {
            var w = mbit(b)
            if let s = t.bitratePeak, s > b { w += " · " + String(localized: "peak \(mbit(s))") }
            z.append(.init(id: "bitrate", name: String(localized: "Bit rate"), value: w))
        }
        if !t.audio.isEmpty {
            z.append(.init(id: "audio", name: String(localized: "Audio tracks"), value: "\(t.audio.count)"))
        }
        return z
    }

    static func number(_ r: Double) -> String { r.formatted(.number.precision(.fractionLength(0...3))) }

    static func mbit(_ b: Int) -> String { "\((Double(b) / 1e6).formatted(.number.precision(.fractionLength(1)))) Mbit/s" }

    /// "29.97 fps, interlaced · film 23.976 fps (pulldown)"
    static func frameRate(_ v: Tech.Video) -> String {
        guard let r = v.frameRate else { return "–" }
        var s = String(localized: "\(number(r)) fps")
        if v.interlaced == true { s += ", " + String(localized: "interlaced") }
        if let f = v.movieFrameRate { s += " · " + String(localized: "film \(number(f)) fps (pulldown)") }
        return s
    }

    /// "HDR10", "Dolby Vision 7 + HDR10", "SDR"
    static func hdr(_ h: [HDR]) -> String {
        let n = h.filter { $0 != .sdr }.map { x -> String in
            switch x {
            case .hdr10: "HDR10"
            case .hdr10plus: "HDR10+"
            case .hlg: "HLG"
            case .dv5: "Dolby Vision 5"
            case .dv7: "Dolby Vision 7"
            case .dv8: "Dolby Vision 8"
            default: x.rawValue
            }
        }
        // Dolby Vision first (the base layer follows)
        return n.isEmpty ? "SDR" : n.sorted { $0.hasPrefix("Dolby") && !$1.hasPrefix("Dolby") }.joined(separator: " + ")
    }
}
