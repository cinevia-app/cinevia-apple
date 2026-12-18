import CineviaCore
import Foundation

/// Angles and interleaved cells of a DVD (server session 28/29 in the core, here for the engine): from an
/// angle block the k-th cell plays (`CineviaCore.TitleStream.cells`); its bytes lie in ILVUs between those of the
/// other angles. The chain of ILVUs is in the DSI of the NAV packs (SML_PBI: category, ILVU_EA, NXT_ILVU_SA),
/// the time of each ILVU in the PCI (`vobu_s_ptm`). Like `TitleStream.ilvus` in the core (internal there), plus the time per ILVU,
/// so that the PS demuxer can keep each ILVU as its own segment on the timeline.
enum DVDAngle {
    struct ILVU: Sendable, Equatable {
        /// Bytes in the title set (VOBs one after another)
        var range: Range<Int64>
        /// `vobu_s_ptm` of the first NAV pack (90 kHz)
        var ptm: Int64
    }

    enum Problem: Error { case noChain }

    /// Number of angles of a title: largest angle block in its program chains (1 without)
    static func count(_ cells: [DVDCell]) -> Int { count(cells.map(Situation.init)) }

    /// What counts of a cell for the angles (testable without the core)
    struct Situation: Equatable {
        var angleBlock: Bool
        var block: DVDCell.Block
        init(_ z: DVDCell) { angleBlock = z.angleBlock; block = z.block }
        init(angleBlock: Bool, block: DVDCell.Block) { self.angleBlock = angleBlock; self.block = block }
    }

    static func count(_ cells: [Situation]) -> Int {
        var n = 1, inBlock = 0
        for z in cells where z.angleBlock {
            inBlock = z.block == .first ? 1 : inBlock + 1
            n = max(n, inBlock)
        }
        return n
    }

    /// Indices (0-based) of the cells that play for `angle`: outside angle blocks all of them, from a block
    /// the k-th; if a block has fewer cells, its last one (like the server uses its own clip per PlayItem)
    static func played(_ cells: [DVDCell], angle: Int) -> Set<Int> { played(cells.map(Situation.init), angle: angle) }

    static func played(_ cells: [Situation], angle: Int) -> Set<Int> {
        var r = Set<Int>()
        var block: [Int] = []
        func blockDone() {
            guard !block.isEmpty else { return }
            r.insert(block[min(max(angle, 1), block.count) - 1])
            block = []
        }
        for (i, z) in cells.enumerated() {
            if z.angleBlock {
                if z.block == .first { blockDone() }
                block.append(i)
                if z.block == .last { blockDone() }
            } else {
                blockDone()
                r.insert(i)
            }
        }
        blockDone()
        return r
    }

    /// The ILVUs of an angle in `from..<to` (bytes of the title set), in playback order
    static func ilvus(_ source: any ByteSource, from: Int64, to: Int64) async throws -> [ILVU] {
        struct NAV { var vobuEnd: Int64; var category: Int; var ilvuEnd: Int64; var next: UInt32; var ptm: Int64 }
        func nav(_ sector: Int64) async throws -> NAV {
            let a = sector * 2048
            guard a + 2048 <= to else { throw Problem.noChain }
            let d = [UInt8](try await source.read(at: a, count: 2048))
            guard d.count == 2048, d[0] == 0, d[1] == 0, d[2] == 1, d[3] == 0xBA else { throw Problem.noChain }
            var i = 14 + Int(d[13] & 7)
            var ptm: Int64?
            while i + 7 <= d.count, d[i] == 0, d[i + 1] == 0, d[i + 2] == 1 {
                let n = Int(d[i + 4]) << 8 | Int(d[i + 5])
                let o = i + 7
                func be32(_ k: Int) -> UInt32 { UInt32(d[o + k]) << 24 | UInt32(d[o + k + 1]) << 16 | UInt32(d[o + k + 2]) << 8 | UInt32(d[o + k + 3]) }
                if d[i + 3] == 0xBF, d[i + 6] == 0, o + 16 <= d.count { ptm = Int64(be32(12)) }
                if d[i + 3] == 0xBF, d[i + 6] == 1, o + 46 <= d.count {
                    return NAV(vobuEnd: Int64(be32(8)), category: Int(d[o + 32]) << 8 | Int(d[o + 33]),
                               ilvuEnd: Int64(be32(34)), next: be32(38), ptm: ptm ?? 0)
                }
                i += 6 + n
            }
            throw Problem.noChain
        }
        /// First video PTS from `a` on (if the PCI names no time)
        func videoPTS(_ a: Int64) async throws -> Int64 {
            let d = [UInt8](try await source.read(at: a, count: 32 << 10))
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
        guard to / 2048 > from / 2048 else { throw Problem.noChain }
        let last = to / 2048 - 1
        var r: [ILVU] = []
        var s = from / 2048
        var readings = 0
        while s <= last {
            let d = try await nav(s)
            readings += 1
            guard d.category & 0x4000 != 0, d.ilvuEnd > 0, s + d.ilvuEnd <= last else { throw Problem.noChain }
            let end = s + d.ilvuEnd
            r.append(ILVU(range: s * 2048..<(end + 1) * 2048, ptm: d.ptm != 0 ? d.ptm : try await videoPTS(s * 2048)))
            // NXT_ILVU_SA from this VOBU or, if empty, from the last one of the ILVU
            var next = d.next, v = s, k = d
            while next == 0, k.category & 0x1000 == 0, v + k.vobuEnd < end, readings < 100_000 {
                v += k.vobuEnd + 1
                k = try await nav(v)
                readings += 1
                next = k.next
            }
            guard next != 0, next != 0x7FFF_FFFF else { break }
            let n = v + Int64(next & 0x3FFF_FFFF)
            guard n > end, n <= last else { break }
            s = n
        }
        guard !r.isEmpty else { throw Problem.noChain }
        return r
    }
}
