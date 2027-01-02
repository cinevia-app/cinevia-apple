import CineviaControl
import Foundation

/// The devices this iPhone or iPad controls (RemoteHandset), with their tokens in the keychain. What is stored there and could
/// not be read (device still locked at launch) is never overwritten, a change that could not be stored is repeated.
struct RemotePairings {
    private(set) var list: [RemotePairing] = []
    /// The keychain could not be read: what is stored there is unknown
    private(set) var unread = false
    /// The last change did not reach the keychain
    private(set) var unsaved = false
    /// Removed while `unread`
    private var removed: Set<String> = []
    private let store: any SecretStore

    init(store: any SecretStore) {
        self.store = store
        switch store.read() {
        case .found(let d): list = Self.decode(d)
        case .missing: break
        case .unreadable: unread = true
        }
    }

    mutating func put(_ p: RemotePairing) {
        removed.remove(p.id)
        if let i = list.firstIndex(where: { $0.id == p.id }) { list[i] = p } else { list.append(p) }
    }

    mutating func remove(_ id: String) {
        list.removeAll { $0.id == id }
        if unread { removed.insert(id) }
    }

    /// App in front: what was not possible before
    mutating func readAgain() {
        if unread { merge() }
        if unsaved { save() }
    }

    /// Returns whether the keychain has it now
    @discardableResult
    mutating func save() -> Bool {
        if unread { merge() }
        guard !unread, let d = try? JSONEncoder().encode(list), store.write(d) else {
            unsaved = true
            return false
        }
        unsaved = false
        return true
    }

    /// Stored pairings join those made meanwhile
    private mutating func merge() {
        switch store.read() {
        case .unreadable: return
        case .missing: break
        case .found(let d): list = Self.decode(d).filter { p in !removed.contains(p.id) && !list.contains { $0.id == p.id } } + list
        }
        unread = false
        removed = []
    }

    private static func decode(_ d: Data) -> [RemotePairing] { (try? JSONDecoder().decode([RemotePairing].self, from: d)) ?? [] }
}
