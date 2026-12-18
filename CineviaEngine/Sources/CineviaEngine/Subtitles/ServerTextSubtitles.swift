import Foundation

/// A text subtitle of a subtitle file, times in seconds from the start of the file (as the server delivers them).
public struct TextFileCue: Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var text: String
}

/// Subtitle files as text: WebVTT (fetch `format=webvtt`, the server converts SRT and ASS/SSA) and SRT (original
/// `format=raw`, route `file`). Minimal styling: markup (`<i>`, `<c.x>`, `<v Name>`, timestamps in the cue) and
/// cue settings (`line:`, `align:`) are dropped, line breaks stay, entities are resolved.
public enum TextSubtitleFile {
    /// All cues of the file, sorted by start time. Blocks without `-->` (header `WEBVTT`, `NOTE`, `STYLE`, `REGION`, broken
    /// entries) are dropped, as are cues without text or with an end before the start.
    public static func cues(_ raw: String) -> [TextFileCue] {
        var s = raw
        if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
        s = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var r: [TextFileCue] = []
        var block: [Substring] = []
        func complete() {
            defer { block.removeAll(keepingCapacity: true) }
            guard let z = block.firstIndex(where: { $0.contains("-->") }) else { return }
            let parts = block[z].components(separatedBy: "-->")
            guard parts.count == 2, let a = time(parts[0]),
                  let b = time(parts[1].split(separator: " ", omittingEmptySubsequences: true).first.map(String.init) ?? "")
            else { return }
            let text = sanitized(block[(z + 1)...].joined(separator: "\n"))
            guard !text.isEmpty, b > a else { return }
            r.append(TextFileCue(start: a, end: b, text: text))
        }
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { complete() } else { block.append(line) }
        }
        complete()
        // stable by start (same start time: order of the file)
        return r.enumerated().sorted { $0.element.start != $1.element.start ? $0.element.start < $1.element.start : $0.offset < $1.offset }
            .map(\.element)
    }

    /// `hh:mm:ss.mmm`, `mm:ss.mmm` or SRT `hh:mm:ss,mmm` in seconds
    static func time(_ raw: String) -> Double? {
        let t = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = t.split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var sec = 0.0
        for (i, p) in parts.enumerated() {
            guard let v = Double(p), v >= 0 else { return nil }
            // only the last part may have decimals
            if i < parts.count - 1, p.contains(".") { return nil }
            sec = sec * 60 + v
        }
        return sec
    }

    static func sanitized(_ s: String) -> String {
        var out = s.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)
        for (e, z) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", "\u{00A0}"), ("&lrm;", "\u{200E}"), ("&rlm;", "\u{200F}"),
                       ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            out = out.replacingOccurrences(of: e, with: z)
        }
        return out.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A subtitle file next to the movie (track from 10001, `GET /files/{id}/subtitles`) that the server delivers as text.
/// Easy on the Pi: fetched only when the track is selected, once per open (a file is at most 8 MB, usually under
/// 100 kB); after an error, again on the next selection.
public final class ServerTextSubtitleTrack: @unchecked Sendable {
    public struct Stats: Sendable, Codable, Equatable {
        /// "waiting", "loading", "ready", "error: …"
        public var state = "waiting"
        public var cues = 0
        public var bytes = 0
        public var requests = 0
        /// "webvtt" or "roh"
        public var format = ""
    }

    public let url: URL
    private let fetch: ServerBitmapSubtitleTrack.Fetcher
    private let lock = NSLock()
    private var list: [TextFileCue]?
    private var load: Task<Void, Never>?
    private var longest = 0.0
    private var stat = Stats()
    /// After loading (the engine then redraws, also when paused)
    public var loaded: (@Sendable () -> Void)?

    public init(url: URL, fetch: @escaping ServerBitmapSubtitleTrack.Fetcher) {
        self.url = url
        self.fetch = fetch
        stat.format = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "format" }?.value ?? "webvtt"
    }

    /// With header fields (token) and its own URLSession, like the bitmap track
    public convenience init(url: URL, header: [String: String], session: URLSession?) {
        let s = session ?? .shared
        self.init(url: url) { u in
            // like the bitmap track: 503 file_moving waits out the server's time
            try await ServerBitmapSubtitleTrack.fetch(u, header: header, session: s)
        }
    }

    public var statsSnapshot: Stats { lock.withLock { stat } }
    public var cues: [TextFileCue]? { lock.withLock { list } }

    /// Fetch the file (once; after an error, again on the next call)
    public func start() {
        let go: Bool = lock.withLock {
            guard list == nil, load == nil else { return false }
            stat.state = "loading"
            stat.requests += 1
            return true
        }
        guard go else { return }
        let t = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await fetch(url)
                guard !Task.isCancelled else { return }
                let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                let c = TextSubtitleFile.cues(text)
                lock.withLock {
                    list = c
                    longest = c.map { $0.end - $0.start }.max() ?? 0
                    stat.state = "ready"
                    stat.cues = c.count
                    stat.bytes = data.count
                    load = nil
                }
            } catch {
                lock.withLock {
                    stat.state = Task.isCancelled ? "waiting" : "error: \(ServerBitmapSubtitleTrack.short(error))"
                    load = nil
                }
            }
            loaded?()
        }
        lock.withLock { if list == nil, stat.state == "loading" { load = t } }
    }

    /// Cancel loading (track deselected, new open)
    public func stop() {
        // Cancel outside the lock: cancellation handlers run synchronously (docs/engine-concurrency.md)
        let t = lock.withLock { () -> Task<Void, Never>? in defer { load = nil }; return load }
        t?.cancel()
    }

    /// All cues visible at time `t` (seconds from the start of the file), joined line by line
    public func text(at t: Double) -> String? {
        lock.withLock {
            guard let l = list, !l.isEmpty else { return nil }
            // last cue with start <= t (binary search), then backwards as long as one can still be running
            var lo = 0, hi = l.count
            while lo < hi {
                let m = (lo + hi) / 2
                if l[m].start <= t { lo = m + 1 } else { hi = m }
            }
            var active: [String] = []
            var i = lo - 1
            while i >= 0, l[i].start >= t - longest {
                if l[i].end > t { active.append(l[i].text) }
                i -= 1
            }
            return active.isEmpty ? nil : active.reversed().joined(separator: "\n")
        }
    }
}
