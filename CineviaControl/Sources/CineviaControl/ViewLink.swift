import Foundation

/// Deep link of the app (URL scheme from `Product.urlScheme`, build setting CINEVIA_URL_SCHEME). A link leads to a
/// view or starts a playback, no matter whether it comes from the system (Top Shelf, `simctl openurl`, Safari),
/// from `open_link` or from the answer of `get_view_image`.
///
///     <schema>://selection | server | library | settings | playback
///     <schema>://library?search=<text>
///     <schema>://series/<key>
///     <schema>://title/<title_id>
///     <schema>://play/<title_id>[?file=<file_id>][&position=<s>]   (without position: the server's continue-watching position)
///
/// Title, series and play links carry `server=<server_id>` with several servers (server choice stage B): the ids are
/// only valid on the server that issued them. Without `server` the configured one applies (older links stay valid).
public enum ViewLink: Sendable, Equatable {
    case selection
    case server
    case library(search: String?)
    case settings
    case playback
    case series(String)
    case title(String)
    case play(title: String, file: String?, position: Double?)

    /// Reads a link; nil when scheme or target do not fit.
    public init?(_ url: URL, schema: String) {
        guard url.scheme?.lowercased() == schema.lowercased(), let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ n: String, _ legacy: String? = nil) -> String? {
            let v = query.first { $0.name == n }?.value ?? legacy.flatMap { l in query.first { $0.name == l }?.value }
            return v.flatMap { $0.isEmpty ? nil : $0 }
        }
        // Hosts and query names of app build 18 and older (saved shortcuts) stay readable: LegacyBuild18.
        switch (LegacyBuild18.viewLinkHosts[host] ?? host, parts.count) {
        case ("selection", 0): self = .selection
        case ("server", 0): self = .server
        case ("library", 0): self = .library(search: value("search", LegacyBuild18.viewLinkQuery["search"]))
        case ("settings", 0): self = .settings
        case ("playback", 0): self = .playback
        case ("series", 1): self = .series(parts[0])
        case ("title", 1): self = .title(parts[0])
        case ("play", 1):
            var p: Double?
            if let s = value("position") {
                guard let d = Double(s), d >= 0, d.isFinite else { return nil }
                p = d
            }
            self = .play(title: parts[0], file: value("file", LegacyBuild18.viewLinkQuery["file"]), position: p)
        default: return nil
        }
    }

    public init?(_ text: String, schema: String) {
        guard let u = URL(string: text) else { return nil }
        self.init(u, schema: schema)
    }

    /// `server=<server_id>` of a link (nil when missing or empty)
    public static func server(_ text: String) -> String? {
        guard let u = URL(string: text) else { return nil }
        return URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "server" }?.value
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Appends `server` only for title, series and play links (the other targets apply on every server)
    public var carriesServer: Bool {
        switch self {
        case .title, .series, .play: true
        default: false
        }
    }

    /// The link as text, with `server=<server_id>` for title, series and play links
    public func text(schema: String, server: String?) -> String {
        guard let server, !server.isEmpty, carriesServer, var k = URLComponents(string: text(schema: schema)) else { return text(schema: schema) }
        k.queryItems = (k.queryItems ?? []) + [URLQueryItem(name: "server", value: server)]
        return k.string ?? text(schema: schema)
    }

    /// The link as text.
    public func text(schema: String) -> String {
        var k = URLComponents()
        k.scheme = schema
        var query: [URLQueryItem] = []
        switch self {
        case .selection: k.host = "selection"
        case .server: k.host = "server"
        case .library(let s):
            k.host = "library"
            if let s, !s.isEmpty { query.append(.init(name: "search", value: s)) }
        case .settings: k.host = "settings"
        case .playback: k.host = "playback"
        case .series(let id):
            k.host = "series"
            k.path = "/" + id
        case .title(let id):
            k.host = "title"
            k.path = "/" + id
        case .play(let t, let d, let p):
            k.host = "play"
            k.path = "/" + t
            if let d { query.append(.init(name: "file", value: d)) }
            if let p { query.append(.init(name: "position", value: p == p.rounded() ? String(Int(p)) : String(format: "%.3f", p))) }
        }
        if !query.isEmpty { k.queryItems = query }
        return k.string ?? "\(schema)://selection"
    }
}
