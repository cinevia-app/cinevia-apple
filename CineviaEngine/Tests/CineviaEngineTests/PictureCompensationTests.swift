import CoreGraphics
import Foundation
import Testing
@testable import CineviaEngine

/// Overscan compensation per device (task Engine 36, item 1)
@Suite struct PictureCompensationTests {
    private func freshDefaults() -> UserDefaults {
        let name = "frame-ausgleich-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func defaultIsExactlyTheWindow() {
        let b = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(PictureCompensation.standard.isStandard)
        #expect(PictureCompensation.standard.frame(in: b) == b)
        #expect(PictureCompensation.standard.frame(in: b, yDown: false) == b)
    }

    @Test func downscaledAndShifted() {
        let b = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let a = PictureCompensation(offsetX: 20, offsetY: -8, size: 95)
        let r = a.frame(in: b)
        #expect(abs(r.width - 1824) < 0.001 && abs(r.height - 1026) < 0.001)
        #expect(abs(r.minX - (48 + 20)) < 0.001)
        #expect(abs(r.minY - (27 - 8)) < 0.001)
        // AppKit: y points up, the downward offset moves the origin up
        let m = a.frame(in: b, yDown: false)
        #expect(abs(m.minY - (27 + 8)) < 0.001)
    }

    @Test func limitsAndInvalidValues() {
        let a = PictureCompensation(offsetX: 900, offsetY: -900, size: 300)
        #expect(a.offsetX == 500 && a.offsetY == -500 && a.size == 150)
        let b = PictureCompensation(offsetX: .nan, offsetY: .infinity, size: 10)
        #expect(b.offsetX == 0 && b.offsetY == 0 && b.size == 50)
        #expect(PictureCompensation(size: .nan).isStandard)
        #expect(a.with(size: 99).size == 99 && a.with(size: 99).offsetX == 500)
    }

    @Test func saveLoadReset() throws {
        let d = freshDefaults()
        #expect(PictureCompensation.load(d) == .standard)
        let a = PictureCompensation(offsetX: -12, offsetY: 4, size: 96)
        a.save(d)
        #expect(PictureCompensation.load(d) == a)
        // Stored under fixed, readable keys
        let json = try #require(d.data(forKey: PictureCompensation.key)).map { Character(UnicodeScalar($0)) }
        #expect(String(json).contains("\"offset_x\""))
        // Default deletes the entry
        PictureCompensation.standard.save(d)
        #expect(d.object(forKey: PictureCompensation.key) == nil)
        #expect(PictureCompensation.load(d) == .standard)
    }

    @Test func unreadableOrOutOfBounds() {
        let d = freshDefaults()
        d.set(Data("not json".utf8), forKey: PictureCompensation.key)
        #expect(PictureCompensation.load(d) == .standard)
        d.set(Data(#"{"offset_x": 4000, "size": 20}"#.utf8), forKey: PictureCompensation.key)
        let a = PictureCompensation.load(d)
        #expect(a.offsetX == 500 && a.offsetY == 0 && a.size == 50)
    }
}
