import CineviaControl
import CineviaProtocol
import Foundation
import Observation

// Kids area of the server (docs/server.md "Kids area"): off until a parent PIN is set. The server decides what a child
// sees and refuses everything else; the app only shows it. A device in a child profile leaves it with the parent PIN only.
// A server without `/kids` (404) has no kids area: then nothing about it appears.

@Observable @MainActor
final class KidsModel {
    /// nil: the server does not know the kids area, or has not been asked yet
    private(set) var area: KidsArea?
    /// The server has said whether there is a kids area (`GET /kids`)
    private(set) var answered = false
    /// Counts every decision; pages with lists reload afterwards
    private(set) var change = 0
    /// Time rules of the child using this device (KidsTime.swift)
    let time = KidsTime()

    /// A film or a series the parents decide about
    enum Item: Hashable, Identifiable {
        case title(String)
        case series(String)

        var id: String { path }
        var path: String {
            switch self {
            case let .title(id): "/kids/releases/titles/" + Self.segment(id)
            case let .series(id): "/kids/releases/series/" + Self.segment(id)
            }
        }

        private static func segment(_ s: String) -> String {
            s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
        }
    }

    var enabled: Bool { area?.enabled == true }

    /// This device may change the rules right now (15 minutes after the PIN, the server keeps the time)
    var unlocked: Bool {
        guard enabled, let t = area?.unlockedUntil, let until = ISO8601DateFormatter().date(from: t) else { return false }
        return until > Date()
    }

    func load(_ server: ServerConnection) async {
        guard server.paired, let c = server.client else { return forget() }
        do {
            area = try await c.json(KidsArea.self, "GET", "/kids")
            answered = true
        } catch let f as ControlError where f.status == 404 {
            area = nil
            answered = true
        } catch {}
    }

    /// Another server
    func forget() {
        area = nil
        answered = false
    }

    private func client(_ server: ServerConnection) throws -> LibraryClient {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.") }
        return c
    }

    // MARK: Parent PIN

    /// First PIN (switches the kids area on) or a new one; unlocks this device
    func setPin(_ pin: String, server: ServerConnection) async throws {
        area = try await client(server).json(KidsArea.self, "PATCH", "/kids", body: KidsAreaChange(pin: pin))
    }

    func switchOff(server: ServerConnection) async throws {
        area = try await client(server).json(KidsArea.self, "PATCH", "/kids", body: KidsAreaChange(enabled: false))
    }

    func unlock(_ pin: String, server: ServerConnection) async throws {
        area = try await client(server).json(KidsArea.self, "POST", "/kids/unlock", body: KidsUnlock(pin: pin))
    }

    /// Done with the rules, or changed into a child profile
    func lock(server: ServerConnection) async {
        guard unlocked else { return }
        area?.unlockedUntil = nil
        _ = try? await client(server).sendMessage("DELETE", "/kids/unlock")
    }

    /// The server ended the unlock when the device changed into a child profile
    func locked() { area?.unlockedUntil = nil }

    // MARK: Children and decisions

    func create(name: String, age: Int, server: ServerConnection) async throws -> Profile {
        try await client(server).json(Profile.self, "POST", "/kids/profiles", body: ChildCreation(name: name, age: age))
    }

    func update(_ id: String, _ a: ChildChange, server: ServerConnection) async throws {
        _ = try await client(server).json(Profile.self, "PATCH", "/kids/profiles/\(id)", body: a)
        change += 1
    }

    func delete(_ id: String, server: ServerConnection) async throws {
        _ = try await client(server).sendMessage("DELETE", "/kids/profiles/\(id)")
    }

    struct Items<T: Decodable>: Decodable { var items: [T] }

    func releases(_ item: Item, server: ServerConnection) async throws -> [ChildRelease] {
        try await client(server).json(Items<ChildRelease>.self, "GET", item.path).items
    }

    /// `rule` nil takes the decision back; `child` nil: all children
    @discardableResult
    func decide(_ item: Item, _ rule: ReleaseRule?, child: String? = nil, server: ServerConnection) async throws -> [ChildRelease] {
        let l = try await client(server).json(Items<ChildRelease>.self, "PUT", item.path, body: ReleaseChange(rule: rule, profileIds: child.map { [$0] })).items
        change += 1
        return l
    }

    func decisions(_ child: String, server: ServerConnection) async throws -> [ReleaseEntry] {
        try await client(server).json(Items<ReleaseEntry>.self, "GET", "/kids/profiles/\(child)/releases").items
    }

    func unrated(server: ServerConnection) async throws -> [UnratedEntry] {
        try await client(server).json(Items<UnratedEntry>.self, "GET", "/kids/unrated").items
    }

    /// How many films and shows there are up to an age rating (after setting up a child), as the library shows them
    func count(fsk: Int, server: ServerConnection) async -> Int? {
        guard let c = try? client(server) else { return nil }
        func page(_ kind: TitleKind, _ limit: Int, _ after: String? = nil) async -> SearchResult? {
            try? await c.json(SearchResult.self, "GET", "/titles", query: [.init(name: "fsk", value: "\(fsk)"), .init(name: "kind", value: kind.rawValue),
                                                                        .init(name: "limit", value: "\(limit)")] + (after.map { [.init(name: "after", value: $0)] } ?? []))
        }
        guard let films = await page(.movie, 1)?.total else { return nil }
        var shows = Set<String>(), after: String?
        repeat {
            guard let p = await page(.episode, 200, after) else { return nil }
            shows.formUnion(p.items.compactMap(\.series).map(Series.key))
            after = p.next.map { "\($0)" }
        } while after != nil
        return films + shows.count
    }

    // MARK: Unused for a long time

    /// After this pause an adult profile asks for the parent PIN again: the child may be the next one at the TV
    nonisolated static let idle: TimeInterval = 4 * 3600
    private static let lastUsedKey = "app.kids.last_used"

    /// Pure logic (tests)
    nonisolated static func isIdle(lastUsed: Date?, now: Date) -> Bool { lastUsed.map { now.timeIntervalSince($0) >= idle } ?? false }

    static func wasIdle(_ d: UserDefaults, now: Date = Date()) -> Bool {
        #if DEBUG || TESTMODE
        // Test: as if nobody had used the device for hours
        if LaunchArguments.isSet("-kids-idle") { return true }
        #endif
        return isIdle(lastUsed: d.object(forKey: lastUsedKey) as? Date, now: now)
    }
    /// Setting of this device: an adult profile needs the parent PIN after every start of the app
    static let pinAtStartKey = "app.kids.pin_at_start"
    static func used(_ d: UserDefaults, now: Date = Date()) { d.set(now, forKey: lastUsedKey) }
}

extension KidsModel.Item {
    init?(_ e: ReleaseEntry) {
        if let t = e.titleId { self = .title(t) } else if let s = e.seriesId { self = .series(s) } else { return nil }
    }

    init?(_ e: UnratedEntry) {
        if let t = e.titleId { self = .title(t) } else if let s = e.seriesId { self = .series(s) } else { return nil }
    }
}
