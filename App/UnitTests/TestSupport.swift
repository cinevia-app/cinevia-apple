import CineviaControl
import CineviaMCP
import CineviaProtocol
import Foundation
import SocketHTTP
import Testing

/// All tests that touch shared state of the app (`ServerKey.active`, `ProgressReporter.shared` …) run one after another
@Suite(.serialized) @MainActor
enum AppTests {}

/// Library server on 127.0.0.1 (http, so without a pinned key) that answers what the test says
final class TestServer: @unchecked Sendable {
    struct Request: Equatable { var method: String; var path: String; var body: String }

    private let lock = NSLock()
    private var answers: [String: (status: Int, body: Data)] = [:]
    private var log: [Request] = []
    private var http: SocketHTTPServer!
    let port: UInt16
    var address: String { "http://127.0.0.1:\(port)" }

    init() throws {
        let box = Handler()
        let s = SocketHTTPServer(port: 0) { r in box.server?.answer(r) ?? HTTPResponse(status: 500) }
        try s.start()
        port = s.port
        http = s
        box.server = self
        on("GET /health", ["status": "ok"])
    }

    private final class Handler: @unchecked Sendable { weak var server: TestServer? }

    /// Paths without /api/v2 and without the query
    func on(_ route: String, _ body: JSONValue, status: Int = 200) {
        lock.withLock { answers[route] = (status, try! JSONEncoder().encode(body)) }
    }

    func on(_ route: String, value: some Encodable) {
        lock.withLock { answers[route] = (200, try! JSONEncoder().encode(value)) }
    }

    /// Error without a wait worth waiting for (`RequestLimit` gives up at more than 30 s)
    func fail(_ route: String, _ status: Int) {
        on(route, ["type": "about:blank", "title": "x", "status": .whole(status),
                   "code": .text(status == 429 ? "too_many_requests" : status == 401 ? "not_authenticated" : status == 400 ? "invalid_request" : "internal")],
           status: status)
    }

    func requests(_ route: String? = nil) -> [Request] {
        lock.withLock { log.filter { r in route.map { "\(r.method) \(r.path)" == $0 } ?? true } }
    }

    func stop() { http.stop() }

    /// Back on the same port
    func again() throws {
        let box = Handler()
        box.server = self
        http = SocketHTTPServer(port: port) { r in box.server?.answer(r) ?? HTTPResponse(status: 500) }
        try http.start()
    }

    private func answer(_ r: HTTPRequest) -> HTTPResponse {
        let full = r.path.replacingOccurrences(of: "/api/v2", with: "")
        let path = full.split(separator: "?").first.map(String.init) ?? full
        return lock.withLock {
            log.append(Request(method: r.method, path: full, body: String(decoding: r.body, as: UTF8.self)))
            guard let a = answers["\(r.method) \(path)"] else {
                return HTTPResponse(status: 404, header: [("Content-Type", "application/json")],
                                    content: .data(Data(#"{"type":"about:blank","title":"x","status":404,"code":"not_found","detail_code":"path_unknown"}"#.utf8)))
            }
            return HTTPResponse(status: a.status, header: [("Content-Type", "application/json")] + (a.status == 429 ? [("Retry-After", "31")] : []),
                                content: .data(a.body))
        }
    }
}

/// Keychain of the tests: can be locked and refuse to write
final class TestStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    private var _isLocked = false, _refusesWrites = false, _changes = 0
    var isLocked: Bool { get { lock.withLock { _isLocked } } set { lock.withLock { _isLocked = newValue } } }
    var refusesWrites: Bool { get { lock.withLock { _refusesWrites } } set { lock.withLock { _refusesWrites = newValue } } }
    /// Writes and deletions that were asked for
    var changes: Int { lock.withLock { _changes } }
    var text: String? { lock.withLock { value.map { String(decoding: $0, as: UTF8.self) } } }

    init(_ v: Data? = nil, isLocked: Bool = false) { value = v; _isLocked = isLocked }

    func read() -> StorageResult {
        lock.withLock { _isLocked ? .unreadable(-25308) : value.map(StorageResult.found) ?? .missing }
    }

    func write(_ data: Data) -> Bool {
        lock.withLock {
            _changes += 1
            if _refusesWrites || _isLocked { return false }
            value = data
            return true
        }
    }

    func delete() { lock.withLock { _changes += 1; if !_isLocked { value = nil } } }
}

/// One store per account, as in the keychain
@MainActor
final class TestKeychain {
    private var stores: [String: TestStore] = [:]
    subscript(_ account: String) -> TestStore {
        if let s = stores[account] { return s }
        let s = TestStore()
        stores[account] = s
        return s
    }
}

/// Settings of their own per test, only in memory (a suite would leave a file in ~/Library/Preferences)
final class TestDefaults {
    let value: UserDefaults = MemoryDefaults(suiteName: nil)!
}

private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    override func object(forKey k: String) -> Any? { lock.withLock { values[k] } }
    override func set(_ v: Any?, forKey k: String) { lock.withLock { values[k] = v } }
    override func removeObject(forKey k: String) { lock.withLock { values[k] = nil } }
    override func string(forKey k: String) -> String? { object(forKey: k) as? String }
    override func data(forKey k: String) -> Data? { object(forKey: k) as? Data }
    override func stringArray(forKey k: String) -> [String]? { object(forKey: k) as? [String] }
    override func array(forKey k: String) -> [Any]? { object(forKey: k) as? [Any] }
    override func dictionary(forKey k: String) -> [String: Any]? { object(forKey: k) as? [String: Any] }
    override func bool(forKey k: String) -> Bool { object(forKey: k) as? Bool ?? false }
    override func integer(forKey k: String) -> Int { object(forKey: k) as? Int ?? 0 }
    override func double(forKey k: String) -> Double { object(forKey: k) as? Double ?? 0 }
    override func set(_ v: Bool, forKey k: String) { set(v as Any, forKey: k) }
    override func set(_ v: Int, forKey k: String) { set(v as Any, forKey: k) }
    override func set(_ v: Double, forKey k: String) { set(v as Any, forKey: k) }
}

/// Paired with `server` as `id` (the token is in `keychain`)
@MainActor
func pairedConnection(_ server: TestServer, id: String = "srv-a", defaults: UserDefaults, keychain: TestKeychain = TestKeychain()) -> ServerConnection {
    var r = ServerConnection.Registered(address: server.address, name: id, fingerprint: nil, deviceID: "ger-1")
    r.serverID = id
    defaults.set(try! JSONEncoder().encode(r), forKey: "server.registered")
    if keychain["token"].text == nil { keychain["token"].write(Data("token-\(id)".utf8)) }
    return ServerConnection(keychain: "test", defaults: defaults) { keychain[$0] }
}

@MainActor
func eventually(_ seconds: Double = 5, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// Profiles and kids area; `GET /me` counts for 5 s per connection object, a new one asks anew
extension TestServer {
    static let adult = Profile(id: "pro-adult", name: "Parents", standard: true, createdAt: "2026-12-01T10:00:00Z")
    static var child: Profile {
        var p = Profile(id: "pro-child", name: "Mia", fsk: 6, createdAt: "2026-12-01T10:00:00Z")
        p.child = true
        return p
    }

    func profiles(_ l: [Profile] = [adult, child]) { on("GET /profiles", ["items": .list(l.map { try! JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode($0)) })]) }
    func active(_ id: String) {
        on("GET /me", ["token_id": "tok-1", "name": "Test", "permissions": ["read"], "device_id": "ger-1", "profile_id": .text(id)])
    }
    func kids(_ on: Bool = true) { self.on("GET /kids", ["enabled": .bool(on)]) }
}
