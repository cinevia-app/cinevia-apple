import Foundation
import Testing
@testable import CineviaEngine

@Suite("EBML-Zahlen")
struct EBMLTests {
    func vint(_ b: [UInt8]) -> (UInt64, Int)? { b.withUnsafeBytes { EBML.readVint($0, at: 0) }.map { ($0.value, $0.length) } }

    @Test func laengen() {
        #expect(vint([0x81])! == (1, 1))
        #expect(vint([0x40, 0x02])! == (2, 2))
        #expect(vint([0x20, 0x00, 0x03])! == (3, 3))
        #expect(vint([0x01, 0, 0, 0, 0, 0, 0x01, 0x00])! == (256, 8))
        #expect(vint([0x00]) == nil)
    }

    @Test func unbekannteGroesse() {
        #expect(vint([0xFF])!.0 == EBML.unknownSize)
        #expect(vint(W.unknown)!.0 == EBML.unknownSize)
        // 0x7F 0xFF ist dagegen nur dann unbekannt, wenn alle Datenbits 1 sind: hier ja
        #expect(vint([0x7F, 0xFF])!.0 == EBML.unknownSize)
        #expect(vint([0x7F, 0xFE])!.0 == 0x3FFE)
    }

    @Test func ids() {
        let b: [UInt8] = [0x1A, 0x45, 0xDF, 0xA3]
        let r = b.withUnsafeBytes { EBML.readID($0, at: 0) }
        #expect(r?.id == MKV.ebml && r?.length == 4)
    }

    @Test func vorzeichen() {
        // 1-Byte: Bias 63. 0xBF -> 63 - 63 = 0, 0x80 -> -63, 0xFF -> 64
        let f = { (b: [UInt8]) in b.withUnsafeBytes { EBML.readSignedVint($0, at: 0)!.value } }
        #expect(f([0xBF]) == 0)
        #expect(f([0x80]) == -63)
        #expect(f([0xFE]) == 63)
        // 2-Byte: Bias 8191
        #expect(f([0x5F, 0xFF]) == 0)
        #expect(f([0x40, 0x00]) == -8191)
    }

    @Test func zahlenwerte() {
        let b: [UInt8] = [0xFF, 0xFE]
        #expect(b.withUnsafeBytes { EBML.int($0) } == -2)
        let d = Array(withUnsafeBytes(of: (1.5).bitPattern.bigEndian) { Array($0) })
        #expect(d.withUnsafeBytes { EBML.float($0) } == 1.5)
        let s: [UInt8] = Array("eng".utf8) + [0, 0]
        #expect(s.withUnsafeBytes { EBML.string($0) } == "eng")
    }
}

@Suite("Lacing")
struct LacingTests {
    let a: [UInt8] = Array(repeating: 0xAA, count: 300)
    let b: [UInt8] = Array(repeating: 0xBB, count: 10)
    let c: [UInt8] = Array(repeating: 0xCC, count: 7)

    func frames(_ p: ParsedBlock, _ bytes: [UInt8]) -> [[UInt8]] { p.frameRanges.map { Array(bytes[$0]) } }

    @Test func ohne() throws {
        let bytes = W.block(track: 2, time: -5, flags: 0x80, frames: [a])
        let p = try MatroskaBlock.parse(bytes)
        #expect(p.track == 2 && p.relativeTimestamp == -5 && p.isKeyframe && p.lacing == .none)
        #expect(frames(p, bytes) == [a])
    }

    @Test func xiph() throws {
        // 300 = 255 + 45, 10; letzter Rahmen implizit
        let bytes = W.block(track: 1, time: 0, flags: 0x02, lacing: [2, 255, 45, 10], frames: [a, b, c])
        let p = try MatroskaBlock.parse(bytes)
        #expect(p.lacing == .xiph)
        #expect(frames(p, bytes) == [a, b, c])
    }

    @Test func fest() throws {
        let bytes = W.block(track: 1, time: 3, flags: 0x04, lacing: [2], frames: [c, c, c])
        let p = try MatroskaBlock.parse(bytes)
        #expect(p.lacing == .fixed && frames(p, bytes) == [c, c, c])
        let kaputt = W.block(track: 1, time: 3, flags: 0x04, lacing: [2], frames: [c, b]) // 17 Byte, nicht durch 3 teilbar
        #expect(throws: EBMLError.self) { try MatroskaBlock.parse(kaputt) }
    }

    @Test func ebml() throws {
        // Groessen 300, 10 (Differenz -290), Rest 7. 300 als 2-Byte-vint: 0x41 0x2C.
        // -290 als 2-Byte signed vint: 8191 - 290 = 7901 = 0x1EDD -> 0x5E 0xDD
        let bytes = W.block(track: 1, time: 0, flags: 0x06, lacing: [2, 0x41, 0x2C, 0x5E, 0xDD], frames: [a, b, c])
        let p = try MatroskaBlock.parse(bytes)
        #expect(p.lacing == .ebml)
        #expect(frames(p, bytes) == [a, b, c])
    }

    @Test func ebmlZweiRahmen() throws {
        let bytes = W.block(track: 1, time: 0, flags: 0x06, lacing: [1, 0x8A], frames: [b, c])
        #expect(frames(try MatroskaBlock.parse(bytes), bytes) == [b, c])
    }

    @Test func abgeschnitten() {
        let bytes = W.block(track: 1, time: 0, flags: 0x02, lacing: [2, 255, 255, 255], frames: [b])
        #expect(throws: EBMLError.self) { try MatroskaBlock.parse(bytes) }
    }
}
