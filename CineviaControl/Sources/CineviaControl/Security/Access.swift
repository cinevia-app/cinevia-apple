import CryptoKit
import CineviaProtocol
import Foundation

/// Role of an access grant. Each higher role includes the lower ones. Wire values `read`, `control`, `manage`, as in the
/// media library protocol (`Permission`). Grants stored in the keychain by app build 18 carry German values; decoding
/// accepts them (LegacyBuild18.roles).
public enum Role: String, Codable, Sendable, Comparable, CaseIterable {
    case read = "read", control = "control", manage = "manage"
    /// Remote control from another Cinevia app: only the tools of `RemoteScope`, whatever their own role is
    case remote = "remote"

    /// Roles a person or the control API can assign; `remote` only comes from pairing a remote control
    public static let allCases: [Role] = [.read, .control, .manage]

    /// Name in the media library protocol (`Permission`)
    public var protocolName: String {
        switch self {
        case .read: "read"
        case .control: "control"
        case .manage: "manage"
        case .remote: "remote"
        }
    }

    /// Wire value, or the German name of grants stored by app build 18
    public init?(wire: String) {
        guard let r = Role(rawValue: wire) ?? LegacyBuild18.roles[wire].flatMap(Role.init(rawValue:)) else { return nil }
        self = r
    }

    public init(from decoder: any Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let r = Role(wire: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown role \(s)"))
        }
        self = r
    }

    var rank: Int {
        switch self {
        case .remote: -1
        case .read: 0
        case .control: 1
        case .manage: 2
        }
    }

    public static func < (a: Role, b: Role) -> Bool { a.rank < b.rank }

    /// As rights in protocol format (`PairingResult.permissions`).
    public var permissions: [Permission] {
        if self == .remote { return [Permission(rawValue: "remote")] }
        return Role.allCases.filter { $0 <= self }.map { Permission(rawValue: $0.protocolName) }
    }
}

/// A client with its own token. Only salt and SHA-256(salt ‖ token) are stored.
public struct AccessGrant: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var role: Role
    public var created: Date
    public var expiry: Date?
    /// pairing, app, start (launch argument, Debug only, memory only); internal values, on the wire via
    /// `WireValues.grantOrigin` (pairing, app, start)
    public var origin: String
    var salt: Data
    var checksum: Data

    public func expired(_ now: Date) -> Bool { expiry.map { $0 <= now } ?? false }

    static func sum(_ token: String, salt: Data) -> Data {
        var h = SHA256()
        h.update(data: salt)
        h.update(data: Data(token.utf8))
        return Data(h.finalize())
    }
}

/// Last used (display only, not in the keychain).
public struct Usage: Sendable, Equatable {
    public var last: Date
    public var address: String?
}

/// Access grant list. List and checksums live in a `SecretStore` (keychain): whoever can write the app's settings must
/// not be able to add an access grant.
public final class AccessGrantList: @unchecked Sendable {
    public enum Outcome: Equatable, Sendable {
        case valid(AccessGrant)
        case expired(AccessGrant)
        case unknown
    }

    /// Prefix for tokens of this app (to recognize them in logs and secret scanners).
    public static let tokenPrefix = "st1_"

    private let store: any SecretStore
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var accessGrants: [AccessGrant] = []
    /// Access grants from launch arguments: never stored.
    private var volatile: [AccessGrant] = []
    private var usage: [String: Usage] = [:]
    public private(set) var loadProblem: String?
    /// Called after every change (update the user interface).
    public var changed: (@Sendable () -> Void)?

    public init(store: any SecretStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.now = now
        switch store.read() {
        case .found(let d):
            if let l = try? JSONDecoder().decode([AccessGrant].self, from: d) { accessGrants = l } else {
                loadProblem = "Access grant list in the keychain is damaged"
            }
        case .missing: break
        case .unreadable(let s): loadProblem = "Access grant list in the keychain is unreadable (OSStatus \(s))"
        }
    }

    public var all: [AccessGrant] { lock.withLock { accessGrants + volatile } }

    public func usage(_ id: String) -> Usage? { lock.withLock { usage[id] } }

    /// Creates an access grant and returns the token in plain text (the only time).
    @discardableResult
    public func new(name: String, role: Role, validFor: TimeInterval?, origin: String,
                    token preset: String? = nil) throws -> (AccessGrant, String) {
        let token = preset ?? Self.tokenPrefix + Random.base64url(32)
        let salt = Data(Random.bytes(16))
        let z = AccessGrant(id: "grant-" + Random.hex(4), name: name, role: role, created: now(),
                       expiry: validFor.map { now().addingTimeInterval($0) }, origin: origin,
                       salt: salt, checksum: AccessGrant.sum(token, salt: salt))
        try lock.withLock {
            if origin == "start" {
                volatile.append(z)
            } else {
                guard loadProblem == nil else { throw ControlError("storage_error", loadProblem!, status: 500) }
                var new = accessGrants
                new.append(z)
                try save(new)
                accessGrants = new
            }
        }
        changed?()
        return (z, token)
    }

    public func revoke(_ id: String) throws -> AccessGrant {
        let z: AccessGrant = try lock.withLock {
            if let i = volatile.firstIndex(where: { $0.id == id }) { return volatile.remove(at: i) }
            guard let i = accessGrants.firstIndex(where: { $0.id == id }) else {
                throw ControlError("not_found", "Access grant \(id) does not exist.", status: 404)
            }
            var new = accessGrants
            let z = new.remove(at: i)
            try save(new)
            accessGrants = new
            usage[id] = nil
            return z
        }
        changed?()
        return z
    }

    /// New token for the same access grant (name, role, origin, same validity from now on); the old one stops working.
    /// For `POST /tokens/renew` before expiry.
    public func renew(_ id: String) throws -> (AccessGrant, String) {
        guard let old = all.first(where: { $0.id == id }) else {
            throw ControlError("not_found", "Access grant \(id) does not exist.", status: 404)
        }
        let runtime = old.expiry.map { $0.timeIntervalSince(old.created) }
        let new = try new(name: old.name, role: old.role, validFor: runtime, origin: old.origin)
        _ = try revoke(id)
        return new
    }

    public func setRole(_ id: String, _ role: Role) throws {
        try lock.withLock {
            // Launch access grants (memory only) as when revoking: change without storing
            if let i = volatile.firstIndex(where: { $0.id == id }) { volatile[i].role = role; return }
            guard let i = accessGrants.firstIndex(where: { $0.id == id }) else {
                throw ControlError("not_found", "Access grant \(id) does not exist.", status: 404)
            }
            var new = accessGrants
            new[i].role = role
            try save(new)
            accessGrants = new
        }
        changed?()
    }

    /// Checks against all access grants without stopping at the first match: the run time reveals neither whether nor
    /// where a token matches.
    public func check(_ token: String, address: String? = nil) -> Outcome {
        guard !token.isEmpty else { return .unknown }
        let list = all
        var hit: AccessGrant?
        for z in list {
            if constantTimeEqual(AccessGrant.sum(token, salt: z.salt), z.checksum), hit == nil { hit = z }
        }
        guard let z = hit else { return .unknown }
        if z.expired(now()) { return .expired(z) }
        lock.withLock { usage[z.id] = Usage(last: now(), address: address) }
        return .valid(z)
    }

    private func save(_ l: [AccessGrant]) throws {
        guard let d = try? JSONEncoder().encode(l), store.write(d) else {
            throw ControlError("storage_error", "The access grant list could not be stored in the keychain.", status: 500)
        }
    }
}
