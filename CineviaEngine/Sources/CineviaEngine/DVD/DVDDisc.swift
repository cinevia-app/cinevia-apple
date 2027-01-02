import CineviaCore
import Foundation

/// Several sources as one (DVD: VTS_xx_1.VOB … VTS_xx_9.VOB, each at most 1 GB).
public struct ConcatenatedByteSource: ByteSource {
    public let parts: [(source: any ByteSource, length: Int64)]
    private let starts: [Int64]
    public let total: Int64

    public init(parts: [(source: any ByteSource, length: Int64)]) {
        self.parts = parts
        var s: [Int64] = [], t: Int64 = 0
        for p in parts { s.append(t); t += p.length }
        starts = s
        total = t
    }

    public func length() async throws -> Int64? { total }
    public var description: String { parts.map(\.source.description).joined(separator: " + ") }
    public var isRemote: Bool { parts.contains { $0.source.isRemote } }

    public func read(at offset: Int64, count: Int) async throws -> Data {
        guard offset < total, count > 0 else { return Data() }
        var out = Data()
        var pos = offset
        var left = Int64(min(Int64(count), total - offset))
        var i = (starts.lastIndex { $0 <= pos }) ?? 0
        while left > 0, i < parts.count {
            let inPart = pos - starts[i]
            let n = min(left, parts[i].length - inPart)
            if n > 0 {
                let d = try await parts[i].source.read(at: inPart, count: Int(n))
                out.append(d)
                if Int64(d.count) < n { break }
                pos += n; left -= n
            }
            i += 1
        }
        return out
    }
}

/// Errors when opening a DVD as a program stream
public enum DVDError: Error, CustomStringConvertible, Sendable {
    case noTitle
    case missingVOB(String)

    public var description: String {
        switch self {
        case .noTitle: "DVD without a playable title"
        case let .missingVOB(n): "\(n) missing"
        }
    }
}

/// DVD-Video in the file system of an image (or folder): choose the main title and open it as a program stream.
/// The structure (titles, program chains with cells and sectors, angle blocks, chapters, tracks with their id in the stream,
/// color table, time map, VOBU addresses) is read by the disc core (`CineviaCore.DVDDisc`); here only the
/// demuxer over the concatenated VOB files of the title set is created from it.
public struct DVDDisc: Sendable {
    public let provider: any CineviaEngine.FileProvider
    /// Path of the VIDEO_TS folder in the provider (spelling as in the image)
    public let folder: String
    public let core: CineviaCore.DVDDisc

    public var titles: [DVDTitle] { core.title }
    /// Main title per the core's rule (longest running time, then more chapters, then lower number)
    public var mainTitle: DVDTitle? { core.mainTitle }

    public static func open(_ provider: any CineviaEngine.FileProvider) async throws -> DVDDisc {
        let root = try await provider.list("")
        guard let folder = root.first(where: { $0.uppercased() == "VIDEO_TS" }) else { throw DVDError.noTitle }
        let names = try await provider.list(folder)
        let core = try await CineviaCore.DVDDisc.open(DVDFolder(provider: provider, folder: folder, names: names))
        return DVDDisc(provider: provider, folder: folder, core: core)
    }

    /// Number of angles of a title (1 without an angle block)
    public func angle(title number: Int? = nil) -> Int {
        guard let t = number.flatMap({ n in titles.first { $0.number == n } }) ?? mainTitle, let record = core.titleRecords[t.titleRecord] else { return 1 }
        return t.chains.compactMap { record.chains[$0] }.map { DVDAngle.count($0.cells) }.max() ?? 1
    }

    /// Title `number` (1-based, as in VIDEO_TS.IFO) or the main title; `angle` from 1 (outside the range:
    /// the last cell per block)
    public func demuxer(title number: Int? = nil, angle: Int = 1) async throws -> ProgramStreamDemuxer {
        guard let t = number.flatMap({ n in titles.first { $0.number == n } }) ?? mainTitle,
              let record = core.titleRecords[t.titleRecord] else { throw DVDError.noTitle }
        let names = try await provider.list(folder)
        var parts: [(source: any ByteSource, length: Int64)] = []
        for k in 1...9 {
            let n = String(format: "VTS_%02d_%d.VOB", t.titleRecord, k)
            guard let name = names.first(where: { $0.uppercased() == n }) else { break }
            let s = try provider.source("\(folder)/\(name)")
            guard let len = try await s.length() else { throw DVDError.missingVOB(n) }
            parts.append((s, len))
        }
        guard !parts.isEmpty else { throw DVDError.missingVOB(String(format: "VTS_%02d_1.VOB", t.titleRecord)) }
        let source = ConcatenatedByteSource(parts: parts)
        // Interleaved cells that play: their ILVUs (otherwise the demuxer would also read the bytes of the other angles).
        // Without a readable chain the cell stays one range (as before).
        var ilvus: [Int: [DVDAngle.ILVU]] = [:]
        for k in t.chains.compactMap({ record.chains[$0] }) {
            let playing = DVDAngle.played(k.cells, angle: angle)
            for (i, c) in k.cells.enumerated() where c.nested && playing.contains(i) && ilvus[Int(c.firstSector)] == nil {
                let from = Int64(c.firstSector) * 2048, to = min(source.total, (Int64(c.lastSector) + 1) * 2048)
                if let l = try? await DVDAngle.ilvus(source, from: from, to: to) { ilvus[Int(c.firstSector)] = l }
            }
        }
        let o = Self.options(title: t, record: record, total: source.total, angle: angle, ilvus: ilvus)
        // Title without a cell that plays (damaged IFO)
        guard o.segments?.isEmpty == false else { throw DVDError.noTitle }
        return try await ProgramStreamDemuxer.open(source, options: o)
    }

    static func ns(_ seconds: Double) -> Nanoseconds { Nanoseconds((seconds * 1e9).rounded()) }

    static func options(title t: DVDTitle, record: DVDTitleRecord, total: Int64, angle: Int = 1,
                        ilvus: [Int: [DVDAngle.ILVU]] = [:]) -> ProgramStreamDemuxer.Options {
        var o = ProgramStreamDemuxer.Options()
        let chains = t.chains.compactMap { record.chains[$0] }
        // Timeline: the played cells of all chains of the title one after another
        var time: Nanoseconds = 0
        var segments: [ProgramStreamDemuxer.Segment] = []
        var programStarts: [Nanoseconds] = []
        for k in chains {
            var start: [Int: Nanoseconds] = [:]
            let playing = DVDAngle.played(k.cells, angle: angle)
            for (i, c) in k.cells.enumerated() where playing.contains(i) {
                let d = ns(c.duration)
                start[i + 1] = time
                if let l = ilvus[Int(c.firstSector)], let p0 = l.first?.ptm {
                    // One segment per ILVU, time from vobu_s_ptm relative to the cell's first ILVU; seamlessly joined
                    for (j, u) in l.enumerated() {
                        let fromPoint = min(d, max(0, (u.ptm - p0) * 100_000 / 9))
                        let to = j + 1 < l.count ? min(d, max(fromPoint, (l[j + 1].ptm - p0) * 100_000 / 9)) : d
                        segments.append(.init(start: u.range.lowerBound, end: min(total, u.range.upperBound), time: time + fromPoint,
                                              duration: to - fromPoint, seamless: j > 0 || c.seamless))
                    }
                } else {
                    // Seamless cell (category bit 3): the streams continue across the boundary, even if the bytes
                    // do not connect (before an angle block, angle other than 1)
                    segments.append(.init(start: Int64(c.firstSector) * 2048, end: min(total, (Int64(c.lastSector) + 1) * 2048),
                                          time: time, duration: d, seamless: c.seamless))
                }
                time += d
            }
            // Program starts in an angle that is not played: next played cell
            programStarts += k.programMap.map { z in start[z] ?? start.filter { $0.key >= z }.min { $0.key < $1.key }?.value ?? time }
        }
        o.segments = segments
        o.duration = time
        o.title = "Title \(t.number)"
        // Chapters: as the core determines them from PTT_SRPT; without the programs of the chains
        let starts = t.chapterStarts.isEmpty ? programStarts : t.chapterStarts.map(ns)
        o.chapters = starts.enumerated().map { k, s in
            Chapter(uid: UInt64(k + 1), start: s, end: k + 1 < starts.count ? starts[k + 1] : time, title: "Chapter \(k + 1)")
        }
        // Tracks in the order of the attributes (logical numbers), stream id from the core
        for a in t.audio {
            let number: UInt64
            switch a.format {
            case .ac3, .dts, .lpcm: number = 0xBD00 + UInt64(a.identifier)
            case .mpeg1, .mpeg2: number = UInt64(a.identifier)
            case .sdds, .unknown: continue
            }
            var name: String?
            switch a.addition {
            case 2: name = "for the visually impaired"
            case 3, 4: name = "Commentary"
            default: break
            }
            o.declared.append(.init(number: number, language: LanguageCodes.iso6392(a.language), name: name))
        }
        // In steps with fixed types: as a single expression the type check failed in the release test build for iphoneos
        let table: [UInt32] = chains.first?.colorTable ?? []
        let colors: [(y: UInt8, cr: UInt8, cb: UInt8)] = table.map { (v: UInt32) -> (y: UInt8, cr: UInt8, cb: UInt8) in
            let y = UInt8(truncatingIfNeeded: v >> 16)
            let cr = UInt8(truncatingIfNeeded: v >> 8)
            let cb = UInt8(truncatingIfNeeded: v)
            return (y: y, cr: cr, cb: cb)
        }
        let palette = vobSubIndex(width: t.video.width, height: t.video.height, palette: colors)
        for u in t.subtitles {
            o.declared.append(.init(number: 0xBD00 + UInt64(u.identifier), language: LanguageCodes.iso6392(u.language), codecPrivate: palette))
        }
        o.onlyDeclared = true
        // Time map as entry points (entry k = time (k+1) × unit); only with one chain, otherwise the
        // time map's timeline does not match the title's
        if chains.count == 1, let nr = t.chains.first, let m = record.timeMaps[nr], m.unit > 0 {
            o.entryPoints = [(0, o.segments?.first?.start ?? 0)]
                + m.items.enumerated().map { (Nanoseconds(($0.offset + 1) * m.unit) * 1_000_000_000, Int64($0.element.sector) * 2048) }
        }
        o.vobuOffsets = record.vobuAddresses.map { Int64($0) * 2048 }
        // With gaps (other angle, ILVUs): entries only in played bytes. An entry in a gap moves to
        // the start of the next segment (the angles' ILVUs alternate in time), VOBUs there are dropped.
        let segs = segments
        func isInside(_ b: Int64) -> Bool { segs.contains { $0.start <= b && b < $0.end } }
        if zip(segs, segs.dropFirst()).contains(where: { $0.end != $1.start }) {
            o.entryPoints = o.entryPoints.compactMap { e in
                isInside(e.offset) ? e : segs.first { $0.start > e.offset }.map { (e.time, $0.start) }
            }
            var watched = Set<Int64>()
            o.entryPoints = o.entryPoints.filter { watched.insert($0.offset).inserted }
            o.vobuOffsets = o.vobuOffsets.filter(isInside)
        }
        return o
    }

    /// CodecPrivate for S_VOBSUB as in the .idx (size, color table as RGB)
    static func vobSubIndex(width: Int, height: Int, palette: [(y: UInt8, cr: UInt8, cb: UInt8)]) -> Data {
        let rgb = palette.map { p -> String in
            let y = Double(p.y), cr = Double(p.cr) - 128, cb = Double(p.cb) - 128
            func c(_ v: Double) -> Int { Int(min(255, max(0, v.rounded()))) }
            // BT.601, studio range as in libdvdread/VobSub
            let yy = 1.164 * (y - 16)
            return String(format: "%02x%02x%02x", c(yy + 1.596 * cr), c(yy - 0.813 * cr - 0.391 * cb), c(yy + 2.018 * cb))
        }
        return Data("size: \(width)x\(height)\npalette: \(rgb.joined(separator: ", "))\n".utf8)
    }
}

/// The VIDEO_TS folder as the core's `FileProvider`: the core asks for `VIDEO_TS.IFO`, `VTS_nn_0.IFO` and the `.BUP`
/// in exactly this spelling; the image or the server may spell them differently.
struct DVDFolder: CineviaCore.FileProvider {
    let provider: any CineviaEngine.FileProvider
    let folder: String
    let names: [String]

    private func resolvedPath(_ p: String) -> String? {
        var part = Substring(p)
        if part.uppercased().hasPrefix("VIDEO_TS/") { part = part.dropFirst(9) }
        guard !part.contains("/") else { return nil }
        return names.first { $0.uppercased() == part.uppercased() }.map { "\(folder)/\($0)" }
    }

    /// The core's DVD part reads only whole IFO files (`contents`); the engine opens the VOBs itself
    func source(_ path: String) throws -> any RangeReader {
        throw CineviaCore.FileProviderError.notFound(path)
    }

    func list(_ directory: String) async throws -> [String] { names }

    func contents(of path: String) async throws -> [UInt8]? {
        guard let p = resolvedPath(path) else { return nil }
        return try await provider.contents(of: p).map { [UInt8]($0) }
    }

    var description: String { "\(provider.description)/\(folder)" }
}

/// ISO 639-1 (IFO) -> ISO 639-2/B (Engine, Matroska)
enum LanguageCodes {
    static func iso6392(_ c: String?) -> String {
        guard let c = c?.lowercased() else { return "und" }
        return table[c] ?? "und"
    }

    static let table: [String: String] = [
        "en": "eng", "de": "ger", "fr": "fre", "es": "spa", "it": "ita", "nl": "dut", "pt": "por", "sv": "swe",
        "da": "dan", "no": "nor", "nb": "nob", "nn": "nno", "fi": "fin", "is": "ice", "pl": "pol", "cs": "cze",
        "sk": "slo", "hu": "hun", "ro": "rum", "bg": "bul", "hr": "hrv", "sr": "srp", "sl": "slv", "el": "gre",
        "tr": "tur", "ru": "rus", "uk": "ukr", "he": "heb", "iw": "heb", "ar": "ara", "hi": "hin", "th": "tha",
        "zh": "chi", "ja": "jpn", "ko": "kor", "id": "ind", "ms": "may", "vi": "vie", "et": "est", "lv": "lav",
        "lt": "lit", "ca": "cat", "eu": "baq", "gl": "glg", "ga": "gle", "cy": "wel", "la": "lat", "fa": "per",
        "ta": "tam", "te": "tel", "bn": "ben", "ur": "urd", "af": "afr", "sq": "alb", "mk": "mac", "be": "bel",
    ]
}
