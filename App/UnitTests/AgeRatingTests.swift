import CineviaControl
import Foundation
import Testing

extension AppTests {
    @Suite @MainActor
    struct AgeRatingTests {
        let d = TestDefaults()

        private func code(_ f: () throws -> Void) -> String? {
            do { try f(); return nil } catch { return (error as? ControlError)?.code ?? "\(error)" }
        }

        // KID-004
        @Test func unreadableKeychainKeepsTheLimit() throws {
            let store = TestStore(AgeRating.encrypted("1234"), isLocked: true)
            d.value.set(12, forKey: "app.age_rating")
            let a = AgeRating(defaults: d.value, store: store)
            #expect(a.level == 12)
            #expect(d.value.integer(forKey: "app.age_rating") == 12)
            #expect(code { try a.checkPin("0000") } == "storage_error")
            #expect(code { try a.checkPin("1234") } == "storage_error")
            #expect(code { try a.set(pin: "0000", level: nil, off: true, showUnrated: nil, newPin: nil) } == "storage_error")
            #expect(a.level == 12 && store.changes == 0)
            store.isLocked = false
            #expect(code { try a.checkPin("0000") } == "pin_wrong")
            let b = AgeRating(defaults: d.value, store: store)
            #expect(b.level == 12 && b.pinSet)
            #expect(code { try b.checkPin("1234") } == nil)
        }

        /// The entry is really gone: nobody could change the limit any more, so it goes off (as before)
        @Test func missingPinTurnsTheLimitOff() {
            d.value.set(12, forKey: "app.age_rating")
            let a = AgeRating(defaults: d.value, store: TestStore())
            #expect(a.level == nil && d.value.object(forKey: "app.age_rating") == nil)
        }

        /// A limit without a stored PIN would be gone at the next launch
        @Test func limitNeedsAStoredPin() {
            let store = TestStore()
            store.refusesWrites = true
            let a = AgeRating(defaults: d.value, store: store)
            #expect(code { try a.set(pin: nil, level: 12, showUnrated: nil, newPin: "1234") } == "storage_error")
            #expect(a.level == nil && !a.pinSet)
        }

        // KID-018
        @Test func lockSurvivesRestart() throws {
            let store = TestStore(AgeRating.encrypted("1234"))
            d.value.set(12, forKey: "app.age_rating")
            var time = Date(timeIntervalSince1970: 1_800_000_000)
            let a = AgeRating(defaults: d.value, store: store, now: { time })
            for _ in 0..<5 { #expect(code { try a.checkPin("0000") } == "pin_wrong") }
            let b = AgeRating(defaults: d.value, store: store, now: { time })
            #expect(code { try b.checkPin("1234") } == "pin_locked")
            time += 61
            // The sixth wrong one waits twice as long, also across a restart
            #expect(code { try AgeRating(defaults: d.value, store: store, now: { time }).checkPin("0000") } == "pin_wrong")
            time += 61
            #expect(code { try AgeRating(defaults: d.value, store: store, now: { time }).checkPin("1234") } == "pin_locked")
            time += 60
            let c = AgeRating(defaults: d.value, store: store, now: { time })
            #expect(code { try c.checkPin("1234") } == nil)
            #expect(AgeRating(defaults: d.value, store: store, now: { time }).failedAttempts == 0)
        }

        /// The clock was set back meanwhile: nobody waits longer than the wait itself
        @Test func lockEndsDespiteAClockSetBack() {
            let store = TestStore(AgeRating.encrypted("1234"))
            d.value.set(12, forKey: "app.age_rating")
            var time = Date(timeIntervalSince1970: 1_800_000_000)
            let a = AgeRating(defaults: d.value, store: store, now: { time })
            for _ in 0..<5 { _ = code { try a.checkPin("0000") } }
            time -= 365 * 86400
            let b = AgeRating(defaults: d.value, store: store, now: { time })
            time += 61
            #expect(code { try b.checkPin("1234") } == nil)
        }
    }
}
