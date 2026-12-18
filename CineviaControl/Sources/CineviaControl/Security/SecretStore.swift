import Foundation
import Security

/// Store for secrets (access grant list, TLS identity). In production the keychain; tests and the launch parameter
/// `-control-token` use memory, so no real entry is created.
public protocol SecretStore: Sendable {
    func read() -> StorageResult
    @discardableResult func write(_ data: Data) -> Bool
    func delete()
}

public enum StorageResult: Equatable, Sendable {
    case found(Data)
    case missing
    /// Locked or no permission: whether something is there stays open. Never confuse with "fehlt", otherwise a new
    /// certificate (new fingerprint) or an empty access grant list is created silently.
    case unreadable(OSStatus)
}

public final class InMemoryStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?

    public init(_ start: Data? = nil) { value = start }

    public func read() -> StorageResult { lock.withLock { value.map(StorageResult.found) ?? .missing } }

    @discardableResult public func write(_ data: Data) -> Bool {
        lock.withLock { value = data }
        return true
    }

    public func delete() { lock.withLock { value = nil } }
}

/// Generic password in the keychain, `kSecAttrAccessibleAfterFirstUnlock` (the service also runs while the screen is
/// locked, e.g. on the Apple TV without interaction).
public struct KeychainStore: SecretStore {
    public var service: String
    public var account: String

    /// Entry of the same secret under the names of app build 18 (LegacyBuild18): read once if the current entry is
    /// missing, then moved to the current names.
    public var legacy: (service: String, account: String)?

    public init(service: String, account: String) {
        self.service = service
        self.account = account
        legacy = LegacyBuild18.keychain(service: service, account: account)
    }

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func read() -> StorageResult {
        let r = readDirect()
        guard r == .missing, let l = legacy else { return r }
        let old = KeychainStore(direct: l.service, account: l.account)
        let a = old.readDirect()
        guard case .found(let d) = a else { return a }
        // Build 18 stored the documents with German keys and values: rewritten once, on the move
        let m = LegacyBuild18.keychainContent(account: account, d)
        if write(m) { old.delete() }
        return .found(m)
    }

    private init(direct service: String, account: String) {
        self.service = service
        self.account = account
    }

    private func readDirect() -> StorageResult {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let d = item as? Data, !d.isEmpty else { return .unreadable(status) }
        return .found(d)
    }

    @discardableResult public func write(_ data: Data) -> Bool {
        let new = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if new == errSecSuccess { return true }
        guard new == errSecItemNotFound else {
            Audit.failure("Keychain \(service): update fails (OSStatus \(new))")
            return false
        }
        var q = base
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(q as CFDictionary, nil)
        if status != errSecSuccess { Audit.failure("Keychain \(service): add fails (OSStatus \(status))") }
        return status == errSecSuccess
    }

    public func delete() { SecItemDelete(base as CFDictionary) }
}

enum Random {
    static func bytes(_ n: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: n)
        if SecRandomCopyBytes(kSecRandomDefault, n, &b) != errSecSuccess {
            var g = SystemRandomNumberGenerator()
            for i in b.indices { b[i] = UInt8.random(in: 0...255, using: &g) }
        }
        return b
    }

    static func hex(_ n: Int) -> String { bytes(n).map { String(format: "%02x", $0) }.joined() }

    /// base64url without padding.
    static func base64url(_ n: Int) -> String {
        Data(bytes(n)).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Uniformly distributed digits (rejection instead of modulo bias).
    static func digits(_ n: Int) -> String {
        var s = ""
        while s.count < n {
            for b in bytes(n * 2) where b < 250 && s.count < n { s.append(Character(String(b % 10))) }
        }
        return s
    }
}

/// Comparison with a run time independent of where the values differ.
func constantTimeEqual(_ a: some Collection<UInt8>, _ b: some Collection<UInt8>) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for (x, y) in zip(a, b) { diff |= x ^ y }
    return diff == 0
}
