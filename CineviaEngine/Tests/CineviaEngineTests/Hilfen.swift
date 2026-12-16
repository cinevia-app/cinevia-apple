import Foundation
@testable import CineviaEngine

/// Quelle im Speicher fuer synthetische Testdateien.
struct MemoryByteSource: ByteSource {
    let data: Data
    var description: String { "Speicher (\(data.count) B)" }
    func length() async throws -> Int64? { Int64(data.count) }
    func read(at offset: Int64, count: Int) async throws -> Data {
        guard offset < data.count else { return Data() }
        let end = min(data.count, Int(offset) + count)
        return data.subdata(in: Int(offset)..<end)
    }
}

/// Minimaler EBML-Schreiber, um Matroska-Faelle zu bauen, die ffmpeg nicht erzeugt (Lacing, unbekannte Groessen).
enum W {
    static func id(_ v: UInt32) -> [UInt8] {
        var b: [UInt8] = []
        var x = v
        while x > 0 { b.insert(UInt8(x & 0xFF), at: 0); x >>= 8 }
        return b
    }

    /// Groesse als 8-Byte-vint (immer gueltig, einfach) oder kurz, wenn moeglich.
    static func size(_ n: Int) -> [UInt8] {
        if n < 0x7F { return [0x80 | UInt8(n)] }
        if n < 0x3FFF { return [0x40 | UInt8(n >> 8), UInt8(n & 0xFF)] }
        return [0x01] + (0..<7).reversed().map { UInt8((n >> ($0 * 8)) & 0xFF) }
    }

    static let unknown: [UInt8] = [0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]

    static func el(_ i: UInt32, _ payload: [UInt8]) -> [UInt8] { id(i) + size(payload.count) + payload }
    static func el(_ i: UInt32, _ children: [[UInt8]]) -> [UInt8] { el(i, children.flatMap { $0 }) }
    static func uint(_ i: UInt32, _ v: UInt64) -> [UInt8] {
        var b: [UInt8] = []
        var x = v
        repeat { b.insert(UInt8(x & 0xFF), at: 0); x >>= 8 } while x > 0
        return el(i, b)
    }
    static func str(_ i: UInt32, _ s: String) -> [UInt8] { el(i, Array(s.utf8)) }
    static func float(_ i: UInt32, _ v: Double) -> [UInt8] {
        let bits = v.bitPattern
        return el(i, (0..<8).reversed().map { UInt8((bits >> (UInt64($0) * 8)) & 0xFF) })
    }

    /// SimpleBlock/Block-Nutzdaten: Spur (1-Byte-vint), Zeit, Flags, optional Lacing.
    static func block(track: UInt8, time: Int16, flags: UInt8, lacing: [UInt8] = [], frames: [[UInt8]]) -> [UInt8] {
        [0x80 | track, UInt8(UInt16(bitPattern: time) >> 8), UInt8(UInt16(bitPattern: time) & 0xFF), flags] + lacing + frames.flatMap { $0 }
    }

    static func ebmlHeader(_ docType: String = "matroska") -> [UInt8] {
        el(MKV.ebml, [uint(0x4286, 1), uint(0x42F7, 1), uint(0x42F2, 4), uint(0x42F3, 8), str(MKV.docType, docType),
                      uint(MKV.docTypeVersion, 4), uint(MKV.docTypeReadVersion, 2)])
    }

    static func tracks() -> [UInt8] {
        el(MKV.tracks, [
            el(MKV.trackEntry, [uint(MKV.trackNumber, 1), uint(MKV.trackUID, 11), uint(MKV.trackType, 1),
                                str(MKV.codecID, "V_TEST"), uint(MKV.defaultDuration, 40_000_000),
                                el(MKV.video, [uint(MKV.pixelWidth, 64), uint(MKV.pixelHeight, 36)])]),
            el(MKV.trackEntry, [uint(MKV.trackNumber, 2), uint(MKV.trackUID, 22), uint(MKV.trackType, 2),
                                str(MKV.codecID, "A_TEST"), str(MKV.language, "deu"),
                                el(MKV.audio, [float(MKV.samplingFrequency, 48000), uint(MKV.channels, 2)])]),
        ])
    }
}
