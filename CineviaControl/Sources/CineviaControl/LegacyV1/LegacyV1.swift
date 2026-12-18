import CineviaMCP
import CineviaProtocol
import Foundation

/// Client side of protocol v1, for media library servers before 2.0.0 (server 1.0 only knows `/api/v1`).
///
/// The app speaks v2. When a server has no `/api/v2` (see `ServerProtocol`), `LibraryClient` sends every
/// request through this layer: path segments, query keys and values and the JSON body are rewritten to the v1
/// names, the JSON response back to the v2 names. The names come from the server's own table
/// (`Dependencies/cinevia/protocol/legacy-v1-map.tsv`, generated into `LegacyV1+Map.swift`), the same one
/// the server's LegacyV1 layer uses in the other direction. Everything German the client still has to
/// understand lives in this folder. Remove it after server 2.0.0, once no server 1.0 is in use.
public enum LegacyV1 {
    /// The server release after which this layer goes away.
    public static let removeAfter = "2.0.0"

    static let v1Prefix = "/api/v1"   // wire-compat for servers before 2.0.0, remove after 2.0.0
    static let v2Prefix = "/api/v2"

    /// v2 -> v1, built once from the v1 -> v2 maps (with several v1 names for one v2 name the first in sort order).
    static let keysBack = reversed(keys)
    static let valuesBack = reversed(values)
    static let segmentsBack = reversed(segments)

    static func reversed(_ m: [String: String]) -> [String: String] {
        var r: [String: String] = [:]
        for (old, new) in m.sorted(by: { $0.key < $1.key }) where r[new] == nil { r[new] = old }
        return r
    }

    /// Keys whose strings are free text or names (titles, messages, paths on the server): their values are never
    /// translated, only their key.
    static let freeText: Set<String> = ["name", "title", "original_title", "description", "detail", "message", "text",
                                        "overview", "tagline", "path", "address", "device_name", "label", "series_name",
                                        "episode_title", "folder", "file_name", "query", "search", "subject"]

    // MARK: Paths

    /// `/titles/tit-1/images/poster?width=300` (v2, without prefix) -> `/titel/tit-1/bilder/poster?breite=300`.
    public static func v1Path(_ path: String) -> String {
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var r = parts[0].split(separator: "/", omittingEmptySubsequences: false)
            .map { segmentsBack[String($0)] ?? valuesBack[String($0)] ?? String($0) }.joined(separator: "/")
        if parts.count > 1 { r += "?" + query(String(parts[1]), keys: keysBack, values: valuesBack) }
        return r
    }

    /// `/titel/tit-1/bilder/poster?breite=300` (v1, without prefix) -> `/titles/tit-1/images/poster?width=300`.
    public static func v2Path(_ path: String) -> String {
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var r = parts[0].split(separator: "/", omittingEmptySubsequences: false)
            .map { segments[String($0)] ?? values[String($0)] ?? String($0) }.joined(separator: "/")
        if parts.count > 1 { r += "?" + query(String(parts[1]), keys: keys, values: values) }
        return r
    }

    /// A full path with prefix, `/api/v2/files/dat-1/stream?location=x` -> `/api/v1/dateien/dat-1/stream?...`;
    /// anything else (other prefix, foreign address) stays unchanged.
    public static func wirePath(_ s: String) -> String {
        guard s.hasPrefix(v2Prefix + "/") || s == v2Prefix else { return s }
        return v1Prefix + v1Path(String(s.dropFirst(v2Prefix.count)))
    }

    /// The other direction, for paths in responses: `/api/v1/...` -> `/api/v2/...`.
    static func responsePath(_ s: String) -> String {
        guard s.hasPrefix(v1Prefix + "/") || s == v1Prefix else { return s }
        return v2Prefix + v2Path(String(s.dropFirst(v1Prefix.count)))
    }

    static func query(_ q: String, keys: [String: String], values: [String: String]) -> String {
        q.split(separator: "&", omittingEmptySubsequences: false).map { item -> String in
            let kv = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = keys[String(kv[0])] ?? String(kv[0])
            guard kv.count > 1 else { return key }
            return key + "=" + queryValue(String(kv[1]), values)
        }.joined(separator: "&")
    }

    static func queryItems(_ items: [URLQueryItem]) -> [URLQueryItem] {
        items.map { URLQueryItem(name: keysBack[$0.name] ?? $0.name, value: $0.value.map { queryValue($0, valuesBack) }) }
    }

    /// A query value: a list (`a,b`), each item with an optional `-` (descending sort).
    static func queryValue(_ v: String, _ map: [String: String]) -> String {
        v.split(separator: ",", omittingEmptySubsequences: false).map { item -> String in
            let s = String(item)
            if s.hasPrefix("-"), let m = map[String(s.dropFirst())] { return "-" + m }
            return map[s] ?? s
        }.joined(separator: ",")
    }

    // MARK: JSON

    /// Request body, v2 -> v1 names. Not JSON: unchanged.
    public static func requestBody(_ d: Data) -> Data {
        guard !d.isEmpty, let v = try? JSONValue.readInto(d) else { return d }
        return (try? JSONEncoder().encode(toV1(v))) ?? d
    }

    /// Response body (JSON or problem+JSON), v1 -> v2 names, `/api/v1` paths -> `/api/v2`. Not JSON: unchanged.
    public static func responseBody(_ d: Data) -> Data {
        guard !d.isEmpty, let v = try? JSONValue.readInto(d) else { return d }
        return (try? JSONEncoder().encode(toV2(v))) ?? d
    }

    public static func toV1(_ v: JSONValue) -> JSONValue { translate(v, keys: keysBack, values: valuesBack, path: wirePath) }
    /// DVD title as playlist name: a server 1.0 calls it `titel-<n>`, v2 `title-<n>` (not in the map table: the server
    /// translates it in code). Job IDs (`auf-<n>` / `job-<n>`) the app never parses. wire-compat for servers before
    /// 2.0.0, remove after 2.0.0.
    public static func dvdTitleName(_ name: String) -> String {
        name.lowercased().hasPrefix("titel-") ? "title-" + name.dropFirst(6) : name
    }
    public static func toV2(_ v: JSONValue) -> JSONValue { translate(v, keys: keys, values: values, path: responsePath) }

    /// Event type of the SSE stream (`titel.geaendert` style names are values of the table)
    static func eventType(_ t: String) -> String { values[t] ?? t }

    static func translate(_ v: JSONValue, keys: [String: String], values: [String: String],
                          path: (String) -> String, free: Bool = false) -> JSONValue {
        switch v {
        case .object(let o):
            var r: [String: JSONValue] = [:]
            // RFC 9457 problem: `type`, `title` and `status` are the same in v1 and v2
            let problem = o["type"] == .text("about:blank")
            for (k, x) in o {
                if problem, k == "title" || k == "type" { r[k] = x; continue }
                let n = key(k, keys)
                r[n] = translate(x, keys: keys, values: values, path: path, free: freeText.contains(n) || freeText.contains(k))
            }
            return .object(r)
        case .list(let l):
            return .list(l.map { translate($0, keys: keys, values: values, path: path, free: free) })
        case .text(let s):
            if s.hasPrefix("/api/") { return .text(path(s)) }
            return free ? v : .text(values[s] ?? s)
        default:
            return v
        }
    }

    /// Key names, also `<field>_code` and `<field>_values` (v1: `_werte`).
    static func key(_ k: String, _ keys: [String: String]) -> String {
        if let m = keys[k] { return m }
        for suffix in ["_code", "_values", "_werte"] where k.hasSuffix(suffix) {   // wire-compat for servers before 2.0.0, remove after 2.0.0
            let base = String(k.dropLast(suffix.count))
            guard let b = keys[base] else { continue }
            return b + (keys[String(suffix.dropFirst())].map { "_" + $0 } ?? suffix)
        }
        return k
    }
}

/// Which protocol a server speaks, by address: learned once per address on the first request (`GET /api/v2/health`;
/// 404 there means a server before 2.0.0 with `/api/v1` only). Forgotten when the server is unreachable (it may come
/// back updated).
public final class ServerProtocol: @unchecked Sendable {
    public static let shared = ServerProtocol()
    public enum Version: String, Sendable { case v1, v2 }

    private let lock = NSLock()
    private var known: [String: Version] = [:]

    public func version(_ address: String) -> Version? { lock.withLock { known[address] } }
    public func isV1(_ address: String) -> Bool { version(address) == .v1 }
    public func set(_ address: String, _ v: Version) { lock.withLock { known[address] = v } }
    public func forget(_ address: String) { _ = lock.withLock { known.removeValue(forKey: address) } }

    /// URL of a server path for `address`: relative paths (`/api/v2/...`, as in offers and image paths) are resolved
    /// against the address and, for a v1 server, rewritten to `/api/v1` names. Absolute URLs of the same server too.
    public func url(_ s: String, address: String) -> URL? {
        guard let base = URL(string: address), let u = URL(string: s, relativeTo: base)?.absoluteURL else { return nil }
        guard isV1(address), var k = URLComponents(url: u, resolvingAgainstBaseURL: false),
              k.host == base.host, k.port == base.port else { return u }
        let q = k.percentEncodedQuery.map { "?" + $0 } ?? ""
        let w = LegacyV1.wirePath(k.percentEncodedPath + q)
        let parts = w.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        k.percentEncodedPath = String(parts[0])
        k.percentEncodedQuery = parts.count > 1 ? String(parts[1]) : nil
        return k.url
    }
}

extension LegacyV1 {
    /// v1 name of a v2 key (query parameter), for addresses built outside `LibraryClient`
    public static func wireName(_ key: String) -> String { keysBack[key] ?? key }
    /// v1 name of a v2 value
    public static func wireValue(_ value: String) -> String { valuesBack[value] ?? value }
}
