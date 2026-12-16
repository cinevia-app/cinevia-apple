import FilmhortKern
import Foundation

/// Winkel und verschachtelte Zellen einer DVD (Server-Sitzung 28/29 im Kern, hier fuer die Engine): aus einem
/// Winkelblock spielt die k-te Zelle (`FilmhortKern.Titelstrom.zellen`); ihre Bytes liegen in ILVUs zwischen denen der
/// anderen Winkel. Die Kette der ILVUs steht in der DSI der NAV-Pakete (SML_PBI: Kategorie, ILVU_EA, NXT_ILVU_SA),
/// die Zeit jeder ILVU im PCI (`vobu_s_ptm`). Wie `Titelstrom.ilvus` im Kern (dort intern), dazu die Zeit je ILVU,
/// damit der PS-Demuxer jede ILVU als eigenes Segment auf der Zeitleiste fuehren kann.
enum DVDWinkel {
    struct ILVU: Sendable, Equatable {
        /// Bytes im Titelsatz (VOBs hintereinander)
        var bereich: Range<Int64>
        /// `vobu_s_ptm` des ersten NAV-Pakets (90 kHz)
        var ptm: Int64
    }

    enum Fehler: Error { case keineKette }

    /// Zahl der Winkel eines Titels: groesster Winkelblock in seinen Programmketten (1 ohne)
    static func anzahl(_ zellen: [DVDZelle]) -> Int { anzahl(zellen.map(Lage.init)) }

    /// Was von einer Zelle fuer die Winkel zaehlt (testbar ohne den Kern)
    struct Lage: Equatable {
        var winkelblock: Bool
        var block: DVDZelle.Block
        init(_ z: DVDZelle) { winkelblock = z.winkelblock; block = z.block }
        init(winkelblock: Bool, block: DVDZelle.Block) { self.winkelblock = winkelblock; self.block = block }
    }

    static func anzahl(_ zellen: [Lage]) -> Int {
        var n = 1, imBlock = 0
        for z in zellen where z.winkelblock {
            imBlock = z.block == .erste ? 1 : imBlock + 1
            n = max(n, imBlock)
        }
        return n
    }

    /// Indizes (0-basiert) der Zellen, die bei `winkel` spielen: ausserhalb von Winkelbloecken alle, aus einem Block
    /// die k-te; hat ein Block weniger Zellen, seine letzte (wie der Server je PlayItem den eigenen Clip)
    static func gespielt(_ zellen: [DVDZelle], winkel: Int) -> Set<Int> { gespielt(zellen.map(Lage.init), winkel: winkel) }

    static func gespielt(_ zellen: [Lage], winkel: Int) -> Set<Int> {
        var r = Set<Int>()
        var block: [Int] = []
        func blockFertig() {
            guard !block.isEmpty else { return }
            r.insert(block[min(max(winkel, 1), block.count) - 1])
            block = []
        }
        for (i, z) in zellen.enumerated() {
            if z.winkelblock {
                if z.block == .erste { blockFertig() }
                block.append(i)
                if z.block == .letzte { blockFertig() }
            } else {
                blockFertig()
                r.insert(i)
            }
        }
        blockFertig()
        return r
    }

    /// Die ILVUs eines Winkels in `von..<bis` (Bytes des Titelsatzes), in Wiedergabereihenfolge
    static func ilvus(_ quelle: any ByteSource, von: Int64, bis: Int64) async throws -> [ILVU] {
        struct NAV { var vobuEnde: Int64; var kategorie: Int; var ilvuEnde: Int64; var naechste: UInt32; var ptm: Int64 }
        func nav(_ sektor: Int64) async throws -> NAV {
            let a = sektor * 2048
            guard a + 2048 <= bis else { throw Fehler.keineKette }
            let d = [UInt8](try await quelle.read(at: a, count: 2048))
            guard d.count == 2048, d[0] == 0, d[1] == 0, d[2] == 1, d[3] == 0xBA else { throw Fehler.keineKette }
            var i = 14 + Int(d[13] & 7)
            var ptm: Int64?
            while i + 7 <= d.count, d[i] == 0, d[i + 1] == 0, d[i + 2] == 1 {
                let n = Int(d[i + 4]) << 8 | Int(d[i + 5])
                let o = i + 7
                func be32(_ k: Int) -> UInt32 { UInt32(d[o + k]) << 24 | UInt32(d[o + k + 1]) << 16 | UInt32(d[o + k + 2]) << 8 | UInt32(d[o + k + 3]) }
                if d[i + 3] == 0xBF, d[i + 6] == 0, o + 16 <= d.count { ptm = Int64(be32(12)) }
                if d[i + 3] == 0xBF, d[i + 6] == 1, o + 46 <= d.count {
                    return NAV(vobuEnde: Int64(be32(8)), kategorie: Int(d[o + 32]) << 8 | Int(d[o + 33]),
                               ilvuEnde: Int64(be32(34)), naechste: be32(38), ptm: ptm ?? 0)
                }
                i += 6 + n
            }
            throw Fehler.keineKette
        }
        /// Erster Video-PTS ab `a` (wenn das PCI keine Zeit nennt)
        func videoPTS(_ a: Int64) async throws -> Int64 {
            let d = [UInt8](try await quelle.read(at: a, count: 32 << 10))
            var i = 0
            while i + 14 < d.count {
                guard d[i] == 0, d[i + 1] == 0, d[i + 2] == 1 else { i += 1; continue }
                let c = d[i + 3]
                if c == 0xBA { i += d[i + 4] >> 6 == 1 ? 14 + Int(d[i + 13] & 7) : 12; continue }
                if c < 0xBB { i += 4; continue }
                let n = Int(d[i + 4]) << 8 | Int(d[i + 5])
                if (0xE0...0xEF).contains(c), d[i + 7] & 0x80 != 0, i + 14 <= d.count {
                    let p = i + 9
                    return Int64(d[p] >> 1 & 0x07) << 30 | Int64(d[p + 1]) << 22 | Int64(d[p + 2] >> 1) << 15
                        | Int64(d[p + 3]) << 7 | Int64(d[p + 4] >> 1)
                }
                i += 6 + n
            }
            return 0
        }
        guard bis / 2048 > von / 2048 else { throw Fehler.keineKette }
        let letzter = bis / 2048 - 1
        var r: [ILVU] = []
        var s = von / 2048
        var lesungen = 0
        while s <= letzter {
            let d = try await nav(s)
            lesungen += 1
            guard d.kategorie & 0x4000 != 0, d.ilvuEnde > 0, s + d.ilvuEnde <= letzter else { throw Fehler.keineKette }
            let ende = s + d.ilvuEnde
            r.append(ILVU(bereich: s * 2048..<(ende + 1) * 2048, ptm: d.ptm != 0 ? d.ptm : try await videoPTS(s * 2048)))
            // NXT_ILVU_SA aus dieser VOBU oder, wenn leer, aus der letzten der ILVU
            var naechste = d.naechste, v = s, k = d
            while naechste == 0, k.kategorie & 0x1000 == 0, v + k.vobuEnde < ende, lesungen < 100_000 {
                v += k.vobuEnde + 1
                k = try await nav(v)
                lesungen += 1
                naechste = k.naechste
            }
            guard naechste != 0, naechste != 0x7FFF_FFFF else { break }
            let n = v + Int64(naechste & 0x3FFF_FFFF)
            guard n > ende, n <= letzter else { break }
            s = n
        }
        guard !r.isEmpty else { throw Fehler.keineKette }
        return r
    }
}
