import CineviaControl
import Foundation
import Testing

/// The devices an iPhone controls (FER-024)
@Suite struct RemotePairingsTests {
    private func pairing(_ id: String, token: String = "t") -> RemotePairing { RemotePairing(id: id, name: id, fingerprint: "f", token: token) }
    private func stored(_ s: TestStore) throws -> [RemotePairing] { try JSONDecoder().decode([RemotePairing].self, from: Data((s.text ?? "[]").utf8)) }

    @Test func unreadablePairingsAreNotOverwritten() throws {
        let store = TestStore(try JSONEncoder().encode([pairing("a"), pairing("b")]), isLocked: true)
        var p = RemotePairings(store: store)
        #expect(p.unread)
        p.put(pairing("c"))
        store.isLocked = false
        let done = p.save()
        #expect(done)
        #expect(Set(try stored(store).map(\.id)) == ["a", "b", "c"])
        #expect(Set(p.list.map(\.id)) == ["a", "b", "c"])
    }

    /// Still locked when saving: later, and what was forgotten or renewed meanwhile stays so
    @Test func changesWhileLockedArriveLater() throws {
        let store = TestStore(try JSONEncoder().encode([pairing("a"), pairing("b", token: "old")]), isLocked: true)
        var p = RemotePairings(store: store)
        p.put(pairing("b", token: "new"))
        p.remove("a")
        let done = p.save()
        #expect(!done)
        #expect(p.unsaved)
        store.isLocked = false
        p.readAgain()
        #expect(!p.unsaved && !p.unread)
        #expect(try stored(store) == [pairing("b", token: "new")])
    }

    @Test func failedWriteIsRepeated() throws {
        let store = TestStore(try JSONEncoder().encode([pairing("a", token: "old")]))
        var p = RemotePairings(store: store)
        p.put(pairing("a", token: "new"))
        store.refusesWrites = true
        let done = p.save()
        #expect(!done)
        #expect(p.unsaved && p.list.first?.token == "new")
        store.refusesWrites = false
        p.readAgain()
        #expect(!p.unsaved)
        #expect(try stored(store).first?.token == "new")
    }
}
