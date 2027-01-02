import CineviaControl
import CineviaProtocol
import Foundation
import Testing

extension AppTests {
    @Suite @MainActor
    struct ServerConnectionTests {
        let d = TestDefaults(), k = TestKeychain()
        let a: TestServer, c: TestServer

        init() throws {
            a = try TestServer()
            c = try TestServer()
            c.on("GET /server", value: ServerDetails(name: "C", serverId: "srv-c", extensions: []))
        }

        /// A in use, B parked
        private func connection() throws -> ServerConnection {
            var b = ServerConnection.Registered(address: "http://127.0.0.1:9", name: "B", fingerprint: nil, deviceID: "ger-2")
            b.serverID = "srv-b"
            d.value.set(try JSONEncoder().encode([b]), forKey: "server.more")
            k["token.srv-b"].write(Data("token-srv-b".utf8))
            return pairedConnection(a, defaults: d.value, keychain: k)
        }

        private func expectUnchanged(_ s: ServerConnection) {
            #expect(s.key == "srv-a" && s.paired)
            #expect(k["token"].text == "token-srv-a")
            #expect(s.further.map(\.key) == ["srv-b"])
            #expect(k["token.srv-b"].text == "token-srv-b")
        }

        private func code(_ f: () async throws -> Void) async -> String? {
            do { try await f(); return nil } catch { return (error as? ControlError)?.code ?? "\(error)" }
        }

        // KOP-020
        @Test func failedParkingKeepsThePairing() async throws {
            let s = try connection()
            k["token.srv-a"].refusesWrites = true
            #expect(await code { _ = try s.switchOver(address: "srv-b") } == "storage_error")
            expectUnchanged(s)
            #expect(await code { _ = try await s.connectTo(address: c.address, fingerprint: nil) } == "storage_error")
            expectUnchanged(s)
            let link = InvitationLink(addresses: ["127.0.0.1:9"], keyFingerprint: "x", id: "inv-1", secret: "secret", name: "C")
            #expect(await code { _ = try await s.redeem(.link(link)) } == "storage_error")
            expectUnchanged(s)
        }

        /// The new token cannot be stored: the previous server stays, once
        @Test func failedSwitchKeepsThePairing() async throws {
            let s = try connection()
            k["token"].refusesWrites = true
            #expect(await code { _ = try s.switchOver(address: "srv-b") } == "storage_error")
            expectUnchanged(s)
        }

        @Test func unreadableTokenIsNotLost() async throws {
            let s = try connection()
            k["token"].isLocked = true
            #expect(await code { _ = try s.switchOver(address: "srv-b") } == "storage_error")
            k["token"].isLocked = false
            expectUnchanged(s)
        }

        @Test func switchingStillWorks() async throws {
            let s = try connection()
            _ = try s.switchOver(address: "srv-b")
            #expect(s.key == "srv-b" && s.further.map(\.key) == ["srv-a"])
            #expect(k["token"].text == "token-srv-b" && k["token.srv-a"].text == "token-srv-a")
            _ = try await s.connectTo(address: c.address, fingerprint: nil)
            #expect(s.key == "srv-c" && !s.paired && s.further.map(\.key).sorted() == ["srv-a", "srv-b"])
        }

        /// The invitation did not work out: no second copy of the token stays behind
        @Test func failedInvitationLeavesNoCopy() async throws {
            let s = try connection()
            let link = InvitationLink(addresses: ["127.0.0.1:9"], keyFingerprint: "x", id: "inv-1", secret: "secret", name: "C")
            #expect(await code { _ = try await s.redeem(.link(link)) } != nil)
            expectUnchanged(s)
            #expect(k["token.srv-a"].text == nil)
        }

        // KOP-021
        @Test func unreadableKeychainAtLaunchIsRetried() throws {
            k["token"].write(Data("token-srv-a".utf8))
            k["token"].isLocked = true
            let before = k["token"].changes
            let s = pairedConnection(a, defaults: d.value, keychain: k)
            #expect(!s.paired)
            #expect(!s.readTokenAgain())
            k["token"].isLocked = false
            #expect(s.readTokenAgain())
            #expect(s.paired && s.key == "srv-a" && s.token == "token-srv-a")
            #expect(!s.readTokenAgain())
            #expect(k["token"].changes == before)
        }

        /// Another server meanwhile must not overwrite the token nobody could read
        @Test func unreadTokenIsNotOverwritten() async throws {
            k["token"].write(Data("token-srv-a".utf8))
            k["token"].isLocked = true
            let s = try connection()
            #expect(await code { _ = try await s.connectTo(address: c.address, fingerprint: nil) } == "storage_error")
            k["token"].isLocked = false
            #expect(s.readTokenAgain())
            expectUnchanged(s)
        }

        /// The library comes in place of "Find Server"
        @Test func libraryAfterTheKeychainOpens() throws {
            k["token"].write(Data("token-srv-a".utf8))
            k["token"].isLocked = true
            let s = pairedConnection(a, defaults: d.value, keychain: k), session = AppSession()
            let ui = AppUI(profile: ProfilesModel(defaults: d.value, cardAtStartup: false), approval: AgeRating(defaults: d.value, store: TestStore()))
            ui.path = [.server]
            ui.pairingRead(server: s, session: session, startPage: "movies")
            #expect(ui.path == [.server])
            ui.path = []
            ui.firstLaunch(server: s, session: session)
            #expect(ui.path == [.server])
            k["token"].isLocked = false
            #expect(s.readTokenAgain())
            ui.pairingRead(server: s, session: session, startPage: "movies")
            #expect(ui.path == [.library])
        }

        @Test func missingTokenIsNotPaired() throws {
            let s = pairedConnection(a, defaults: d.value, keychain: k)
            s.disconnect()
            #expect(!s.readTokenAgain() && !s.paired)
        }
    }
}
