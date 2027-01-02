import CineviaControl
import CineviaProtocol
import Foundation
import Testing

extension AppTests {
    /// Kids area: whatever is not known yet, the device stays what it last was (fail closed)
    @Suite @MainActor
    struct ProfilesTests {
        let d = TestDefaults()
        let server: TestServer

        init() throws {
            StartupSequence.markCoreReady()
            server = try TestServer()
            server.profiles()
            server.active("pro-child")
            server.kids()
        }

        private func model(card: Bool = true) -> ProfilesModel {
            let m = ProfilesModel(defaults: d.value, cardAtStartup: card)
            // As the app does at launch, before the first picture
            m.recall(connection())
            return m
        }
        private func connection() -> ServerConnection { pairedConnection(server, defaults: d.value) }
        private var remembered: String? { d.value.string(forKey: "app.profile.srv-a") }

        // KID-001
        @Test(arguments: [0, 429, 500]) func childStaysWhenServerIsUnreachable(status: Int) async {
            await model().load(connection())
            if status == 0 { server.stop() } else { server.fail("GET /profiles", status) }
            let m = model()
            #expect(m.isChild)
            await m.load(connection())
            #expect(m.snapshot == .failure)
            #expect(m.isChild)
            ServerReachability.shared.forget(server.address)
        }

        @Test func adultIsNotLockedOut() async {
            server.active("pro-adult")
            await model().load(connection())
            server.stop()
            let m = model()
            #expect(!m.isChild)
            await m.load(connection())
            #expect(!m.isChild)
        }

        /// Another server is not the child's
        @Test func childIsPerServer() async {
            await model().load(connection())
            let m = ProfilesModel(defaults: d.value, cardAtStartup: true)
            m.recall(pairedConnection(server, id: "srv-b", defaults: d.value))
            #expect(!m.isChild)
        }

        /// What the server says counts: no child any more, no profiles, or the access is gone
        @Test(arguments: [200, 401, 404]) func serverEndsTheChildsView(status: Int) async {
            await model().load(connection())
            switch status {
            case 200: server.profiles([TestServer.adult]); server.active("pro-adult")
            case 401: server.fail("GET /profiles", 401)
            default: server.on("GET /profiles", ["type": "about:blank", "title": "x", "status": 404, "code": "not_found", "detail_code": "path_unknown"], status: 404)
            }
            let m = model()
            await m.load(connection())
            #expect(!m.isChild)
            #expect(!model().isChild)
        }

        /// Locked keychain: requests go out without a token, the 401 says nothing about the device
        @Test func unauthorizedWithoutTokenKeepsTheChild() async {
            let k = TestKeychain()
            let c = pairedConnection(server, defaults: d.value, keychain: k)
            await model().load(c)
            k["token"].isLocked = true
            server.fail("GET /profiles", 401)
            let m = model()
            await m.load(c)
            #expect(m.isChild)
        }

        /// The token is really gone: pair again, for that the parents need the server page. Locked is not gone
        @Test func lostTokenEndsTheChildsView() async {
            let k = TestKeychain()
            await model().load(pairedConnection(server, defaults: d.value, keychain: k))
            k["token"].isLocked = true
            let m = model(), locked = pairedConnection(server, defaults: d.value, keychain: k)
            #expect(!locked.paired)
            await m.load(locked)
            #expect(m.isChild && model().isChild)
            k["token"].isLocked = false
            k["token"].delete()
            let gone = ServerConnection(keychain: "test", defaults: d.value) { k[$0] }
            await m.load(gone)
            #expect(!m.isChild && !model().isChild)
        }

        /// Switched to a server that does not answer: nothing of the previous one stays
        @Test func switchedServerDoesNotKeepTheList() async throws {
            let m = model()
            await m.load(connection())
            #expect(m.isChild)
            let other = try TestServer()
            other.fail("GET /profiles", 500)
            await m.load(pairedConnection(other, id: "srv-b", defaults: d.value))
            #expect(m.list.isEmpty && !m.isChild)
            await m.load(connection())
            #expect(m.isChild)
        }

        // KID-002
        @Test func failedMeKeepsTheChild() async {
            let m = model()
            var seen: [String?] = []
            m.afterSwitch = { seen.append($0?.id) }
            await m.load(connection())
            for status in [500, 429] {
                server.fail("GET /me", status)
                await m.load(connection())
                #expect(m.isChild)
                #expect(remembered == "pro-child")
            }
            let new = model()
            new.afterSwitch = { seen.append($0?.id) }
            await new.load(connection())
            #expect(new.isChild)
            #expect(remembered == "pro-child")
            #expect(!seen.contains("pro-adult"))
        }

        /// Update from 1.1.0: only the profile's id is stored. Unknown is not a child, the first answer decides
        @Test func updateFrom110() async {
            d.value.set("pro-child", forKey: "app.profile.srv-a")
            let m = model()
            #expect(!m.isChild)
            server.fail("GET /me", 500)
            await m.load(connection())
            #expect(m.isChild)
            #expect(model().isChild)
        }

        /// Without anything remembered the device is nobody's, and nothing is stored as chosen
        @Test func failedMeAtFirstRemembersNothing() async {
            server.fail("GET /me", 500)
            let m = model()
            await m.load(connection())
            #expect(!m.isChild)
            #expect(remembered == nil)
            #expect(!model().isChild)
        }

        /// The answer about the profile before the switch must not bring it back (`GET /me` counts for 5 s)
        @Test func choiceIsNotUndoneByAnOldAnswer() async throws {
            server.active("pro-adult")
            let c = connection(), m = model()
            await m.load(c)
            server.active("pro-child")
            server.on("PATCH /me", ["token_id": "tok-1", "name": "Test", "permissions": ["read"], "profile_id": "pro-child"])
            try await m.choose("pro-child", pin: nil, server: c)
            #expect(m.isChild)
            await m.changed(c)
            #expect(m.isChild)
            #expect(model().isChild)
        }

        // KID-003
        /// Not known whether there is a parent PIN: a child's device has one
        @Test func pinIsNeededWhileKidsAreaIsUnknown() async {
            server.fail("GET /kids", 500)
            let m = model()
            await m.load(connection())
            #expect(m.isChild && m.needsParentPin(TestServer.adult))
        }

        private func idle() { d.value.set(Date().addingTimeInterval(-5 * 3600), forKey: "app.kids.last_used") }

        @Test func idleLockSurvivesFailedProfiles() async {
            idle()
            server.active("pro-adult")
            server.fail("GET /profiles", 500)
            let c = connection(), m = model()
            m.used(active: true)
            await m.atStart(c)
            #expect(!m.idleLocked)
            server.profiles()
            await m.load(c)
            #expect(m.idleLocked && m.cardOpen)
            m.keep()
            #expect(m.cardOpen)
        }

        @Test func idleLockSurvivesFailedKids() async {
            idle()
            server.active("pro-adult")
            server.fail("GET /kids", 500)
            let c = connection(), m = model()
            await m.atStart(c)
            #expect(!m.idleLocked)
            server.kids()
            await m.load(c)
            #expect(m.idleLocked && m.cardOpen)
            m.keep()
            #expect(m.cardOpen)
        }

        /// Ending the app does not get past the PIN
        @Test func idleLockSurvivesRestart() async {
            idle()
            server.active("pro-adult")
            let first = model()
            first.used(active: true)
            await first.atStart(connection())
            #expect(first.idleLocked)
            first.used(active: false)
            let m = model()
            await m.atStart(connection())
            #expect(m.idleLocked)
        }

        /// Without a kids area nobody is asked for anything
        @Test func noIdleLockWithoutKidsArea() async {
            idle()
            server.profiles([TestServer.adult])
            server.active("pro-adult")
            server.kids(false)
            let m = model()
            await m.atStart(connection())
            #expect(!m.idleLocked && !m.cardOpen)
            m.used(active: true)
            #expect(!KidsModel.wasIdle(d.value))
        }

        // KID-017
        @Test func serverBackLoadsProfiles() async throws {
            await model().load(connection())
            let c = connection()
            let ui = AppUI(profile: model(), approval: AgeRating(defaults: d.value, store: TestStore()))
            server.stop()
            await ui.profile.atStart(c)
            #expect(ui.profile.list.isEmpty)
            try server.again()
            _ = try await LibraryClient(address: server.address, check: true).sendMessage("GET", "/health")
            let before = server.requests("GET /profiles").count
            // As `ConnectionWatchdog.onReturn`
            await ui.profile.back(c)
            await ui.serverBack(c)
            #expect(server.requests("GET /profiles").count == before + 1)
            #expect(ui.profile.snapshot == .present)
            #expect(ui.profile.list.count == 2)
            #expect(ui.profile.isChild)
        }

        /// The limit of this device: its sets were there before the profile. Clearing them without loading them again hid every title
        @Test(arguments: [nil, "pro-adult"] as [String?]) func setsOfTheLimitSurviveALateProfile(known: String?) async {
            server.active("pro-adult")
            server.on("GET /genres", ["language": "en", "items": []])
            server.on("GET /titles", ["items": [["id": "tit-1", "kind": "movie", "title": "A", "status": "confirmed", "available": true]]])
            d.value.set(12, forKey: "app.age_rating")
            let c = connection(), approval = AgeRating(defaults: d.value, store: TestStore(AgeRating.encrypted("1234")))
            let ui = AppUI(profile: ProfilesModel(defaults: d.value, cardAtStartup: false), approval: approval)
            ui.titleList.profile = known
            await approval.loadIfNeeded(c)
            #expect(approval.visible("tit-1"))
            await ui.profileChanged(TestServer.adult, server: c)
            #expect(approval.visible("tit-1"))
            #expect(!approval.visible("tit-2"))
        }

        /// `afterSwitch` empties the hide list of the age rating: not after every outage, but when the parents changed something
        @Test func onlyChangesAreAnnounced() async {
            let c = connection(), m = model()
            var seen: [Int?] = []
            m.afterSwitch = { seen.append($0?.fsk) }
            await m.load(c)
            await m.load(c)
            #expect(seen == [6])
            var older = TestServer.child
            older.fsk = 12
            server.profiles([TestServer.adult, older])
            await m.changed(c)
            #expect(seen == [6, 12])
        }

        /// The card "Who's watching?" that could not come at launch
        @Test func serverBackOffersTheCard() async throws {
            server.active("pro-adult")
            let c = connection(), m = model()
            server.fail("GET /profiles", 500)
            await m.atStart(c)
            #expect(!m.cardOpen)
            server.profiles()
            await m.load(c)
            #expect(m.cardOpen)
        }
    }
}
