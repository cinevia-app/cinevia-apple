import CineviaCore
import Foundation

/// MP4/M4V/MOV reader (ISO-BMFF and QuickTime; owner decision 13.11.2026, task Engine 36): MP4 plays like MKV
/// through our own video layer, without a detour via the server.
///
/// Flow: `open` reads the top-level boxes up to `moov` (also behind `mdat`, then one header per box), from that
/// per track the description (avcC/hvcC, esds, dac3/dec3, tx3g, pasp, colr, clli, mdcv, Dolby Vision dvcC/dvvC),
/// edit list and sample table (stsz/stz2, stco/co64, stsc, stts, ctts, stss). `nextPacket()` delivers the samples
/// of all tracks by their position in the file (sequential reading also over HTTP), with presentation and
/// decode time. Fragmented files (`mvex`, `moof`/`mdat`) are read fragment by fragment; for seeking it uses
/// `mfra`/`tfra`, otherwise `sidx`, otherwise the fragment headers (without loading the data in between).
/// Chapters: chapter track (`tref/chap`) or Nero `chpl` via the core (`MP4.chapters`).
public actor MP4Demuxer: MediaDemuxer {
    public private(set) var info = MediaInfo()
    public private(set) var tracks: [MediaTrack] = []
    public private(set) var chapters: [Chapter] = []
    /// Major brand from `ftyp` ("isom", "mp42", "M4V ", "qt  ")
    public private(set) var marker: String?
    public private(set) var isFragmented = false
    /// Fragments known for seeking (position of the moof, time in ns), ascending
    public private(set) var fragmentList: [(offset: Int64, time: Nanoseconds)] = []
    /// Unplayable tracks with reason (diagnostics)
    public private(set) var hints: [UInt64: String] = [:]

    public nonisolated let sourceDescription: String
    private let source: any ByteSource
    private let reader: BufferedReader
    private let length: Int64
    private var trackInfos: [UInt32: MP4TrackInfo] = [:]
    /// Samples of the region currently being read per track (unfragmented: all) and the next one per track
    private var samples: [UInt32: [MP4Sample]] = [:]
    private var next: [UInt32: Int] = [:]
    /// Fragmented: position after the last loaded moof, end of the decode time per track
    private var nextFragment: Int64?
    private var lastDTSByTrack: [UInt32: Int64] = [:]
    private var firstMoof: Int64?
    private var smallReads = 0
    private var smallBytes: Int64 = 0

    /// Upper limit for moov and moof (moov of a 3-hour film at 60p: a few MB)
    static let maxBox: Int64 = 256 << 20

    private init(source: any ByteSource, reader: BufferedReader, length: Int64) {
        self.source = source
        self.reader = reader
        self.length = length
        self.sourceDescription = source.description
    }

    public static func open(_ source: any ByteSource) async throws -> MP4Demuxer {
        let reader = try await BufferedReader(source: source)
        guard let n = reader.length else { throw MP4Boxes.Problem.broken("length of the source unknown") }
        let d = MP4Demuxer(source: source, reader: reader, length: n)
        try await d.readHeader()
        return d
    }

    public var ioStatistics: (reads: Int, bytes: Int64) {
        (reader.sourceReads + smallReads, reader.sourceBytes + smallBytes)
    }

    public func track(_ number: UInt64) -> MediaTrack? { trackInfos[UInt32(truncatingIfNeeded: number)]?.track }

    // MARK: - Reading past the source (headers, moov, moof: small targeted ranges, no 4 MB block)

    /// The caller has checked that `n` bytes are there
    private func direct(_ offset: Int64, _ n: Int) async throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(n)
        var pos = offset
        while out.count < n {
            let d = try await source.read(at: pos, count: n - out.count)
            if d.isEmpty { break }
            out.append(contentsOf: d)
            pos += Int64(d.count)
        }
        smallReads += 1
        smallBytes += Int64(out.count)
        return out
    }

    struct Header { var type: String; var header: Int; var size: Int64 }

    /// Header of the box at `offset` (nil at the end or on garbage)
    private func header(at offset: Int64) async throws -> Header? {
        guard offset >= 0, offset <= length - 8 else { return nil }
        let b = try await direct(offset, Int(min(16, length - offset)))
        guard b.count >= 8 else { return nil }
        let s = b[...]
        var g = Int64(MP4Boxes.be32(s, 0))
        let type = MP4Boxes.typeName(s, 4)
        var k = 8
        if g == 1 {
            guard b.count >= 16 else { return nil }
            g = Int64(clamping: MP4Boxes.be64(s, 8))
            k = 16
        } else if g == 0 {
            g = length - offset
        }
        guard g >= Int64(k) else { return nil }
        return Header(type: type, header: k, size: g)
    }

    /// Position after the box, at most the end of the file: its size can be anything up to 2^63
    private func end(of h: Header, at offset: Int64) -> Int64 { h.size > length - offset ? length : offset + h.size }

    private func content(_ h: Header, at offset: Int64) async throws -> ArraySlice<UInt8> {
        let n = h.size - Int64(h.header)
        guard n <= Self.maxBox else { throw MP4Boxes.Problem.tooLarge(h.type, n) }
        guard n <= length - offset - Int64(h.header) else { throw MP4Boxes.Problem.broken("\(h.type) truncated") }
        let b = try await direct(offset + Int64(h.header), Int(n))
        guard Int64(b.count) == n else { throw MP4Boxes.Problem.broken("\(h.type) truncated") }
        return b[...]
    }

    // MARK: - Header

    private func readHeader() async throws {
        var pos: Int64 = 0
        var moov: ArraySlice<UInt8>?
        var sidx: (end: Int64, content: ArraySlice<UInt8>)?
        var first = true
        while let h = try await header(at: pos) {
            if first {
                guard MP4Boxes.initialTypes.contains(h.type) else { throw MP4Boxes.Problem.noMP4 }
                first = false
            }
            switch h.type {
            case "ftyp":
                let b = try await content(h, at: pos)
                marker = MP4Boxes.typeName(b, b.startIndex)
            case "moov":
                moov = try await content(h, at: pos)
            case "sidx" where sidx == nil:
                // The references are relative to the end of the box
                sidx = (end(of: h, at: pos), try await content(h, at: pos))
            case "moof":
                firstMoof = firstMoof ?? pos
            default: break
            }
            // moov present: unfragmented, done; fragmented up to the first moof
            if let m = moov {
                let mvex = MP4Boxes.kind(m, "mvex") != nil
                if !mvex || firstMoof != nil { break }
            }
            pos = end(of: h, at: pos)
        }
        guard let moov else { throw MP4Boxes.Problem.withoutMoov }
        try readMoov(moov)
        if isFragmented {
            nextFragment = firstMoof
            await readFragmentIndex(sidx: sidx)
        }
        // Chapters via the core (chapter track or Nero chpl); errors there do not stop playback
        let core = CoreReader(source: source, size: UInt64(length))
        chapters = (try? await CineviaCore.MP4.chapters(core)) ?? []
        if let d = info.duration {
            for i in chapters.indices { chapters[i].end = i + 1 < chapters.count ? chapters[i + 1].start : d }
        }
    }

    private func readMoov(_ moov: ArraySlice<UInt8>) throws {
        var movieTimescale: UInt32 = 1000
        var filmDuration: UInt64 = 0
        if let mvhd = MP4Boxes.kind(moov, "mvhd") {
            var l = MP4Reader(mvhd)
            let (v, _) = l.fullBoxHeader()
            l.skip(v == 1 ? 16 : 8)
            movieTimescale = l.u32()
            filmDuration = v == 1 ? l.u64() : UInt64(l.u32())
        }
        var list: [MP4TrackInfo] = []
        for k in try MP4Boxes.children(moov) where k.type == "trak" {
            if let s = try MP4Tracks.readInto(trak: k.content, movieTimescale: movieTimescale, length: length) { list.append(s) }
        }
        // mvex: defaults for fragments, total duration (mehd)
        if let mvex = MP4Boxes.kind(moov, "mvex") {
            isFragmented = true
            for k in try MP4Boxes.children(mvex) {
                var l = MP4Reader(k.content)
                let (v, _) = l.fullBoxHeader()
                if k.type == "trex" {
                    let id = l.u32()
                    l.skip(4)
                    let d = l.u32(), g = l.u32(), f = l.u32()
                    if let i = list.firstIndex(where: { $0.id == id }) {
                        list[i].trexDuration = d; list[i].trexSize = g; list[i].trexFlags = f
                    }
                } else if k.type == "mehd", filmDuration == 0 {
                    filmDuration = v == 1 ? l.u64() : UInt64(l.u32())
                }
            }
        }
        // Chapter tracks are not subtitles
        let chapterTracks = Set(list.flatMap(\.chapterReferences))
        list.removeAll { chapterTracks.contains($0.id) }
        guard list.contains(where: { $0.track.kind == .video || $0.track.kind == .audio }) else {
            throw MP4Boxes.Problem.broken("no video or audio track")
        }
        for s in list {
            trackInfos[s.id] = s
            samples[s.id] = s.samples
            next[s.id] = 0
            if let h = s.hint { hints[UInt64(s.id)] = h }
            if let last = s.samples.last { lastDTSByTrack[s.id] = MP4Tracks.sum(last.dts, Int64(last.duration)) }
            trackInfos[s.id]?.samples = []
        }
        tracks = list.map(\.track)
        if filmDuration > 0, movieTimescale > 0 {
            info.duration = MP4Tracks.ns(Int64(clamping: filmDuration), movieTimescale)
        } else {
            // Without a value: longest track
            let d = list.compactMap { s -> Nanoseconds? in
                guard let l = samples[s.id]?.last else { return nil }
                return s.ns(MP4Tracks.sum(l.dts, Int64(l.duration)))
            }.max()
            info.duration = d
        }
        info.timestampScale = 1
        info.muxingApp = marker.map { "ISO-BMFF (\($0.trimmingCharacters(in: .whitespaces)))" }
    }

    // MARK: - Packets

    /// Next sample by position in the file (across all tracks), `nil` at the end
    public func nextPacket() async throws -> MediaPacket? {
        while true {
            if let (id, i) = nextSample() {
                next[id] = i + 1
                guard let s = trackInfos[id], let p = samples[id]?[i] else { continue }
                if let pk = try await packet(s, p) { return pk }
                continue
            }
            guard isFragmented, let pos = nextFragment else { return nil }
            guard try await loadFragment(fromPoint: pos) else { return nil }
        }
    }

    private func nextSample() -> (UInt32, Int)? {
        var best: (UInt32, Int, Int64)?
        for (id, list) in samples {
            guard let i = next[id], i < list.count else { continue }
            let off = list[i].offset
            if best == nil || off < best!.2 || (off == best!.2 && id < best!.0) { best = (id, i, off) }
        }
        return best.map { ($0.0, $0.1) }
    }

    private func packet(_ s: MP4TrackInfo, _ p: MP4Sample) async throws -> MediaPacket? {
        guard p.size > 0, p.offset >= 0, p.offset < length else { return nil }
        let n = Int(min(Int64(p.size), length - p.offset))
        var data = try await reader.readData(at: p.offset, count: n)
        if s.textSamples {
            guard let t = Self.text(data) else { return nil }
            data = Data(t.utf8)
        }
        return MediaPacket(track: UInt64(s.id), timestamp: s.pts(p),
                           decodeTimestamp: s.track.kind == .video ? s.dts(p) : nil,
                           duration: p.duration > 0 ? MP4Tracks.ns(Int64(p.duration), s.timeScale) : nil,
                           isKeyframe: p.sync, isInvisible: false, isDiscardable: false,
                           frames: [data], offset: p.offset, fromBlockGroup: false)
    }

    /// tx3g/QuickTime text: 16-bit length, text (UTF-8, or UTF-16 with BOM), then style boxes. Empty: gap.
    static func text(_ d: Data) -> String? {
        let b = [UInt8](d)
        guard b.count >= 2 else { return nil }
        let n = Int(b[0]) << 8 | Int(b[1])
        guard n > 0, 2 + n <= b.count else { return nil }
        let raw = Array(b[2..<(2 + n)])
        let s: String?
        if raw.count >= 2, raw[0] == 0xFE, raw[1] == 0xFF { s = String(bytes: raw[2...], encoding: .utf16BigEndian) }
        else if raw.count >= 2, raw[0] == 0xFF, raw[1] == 0xFE { s = String(bytes: raw[2...], encoding: .utf16LittleEndian) }
        else { s = String(bytes: raw, encoding: .utf8) ?? String(bytes: raw, encoding: .isoLatin1) }
        guard let t = s?.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"),
              !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return t
    }

    // MARK: - Fragments

    /// Loads the next moof from `pos` (other boxes in between are skipped). false at the end.
    @discardableResult
    private func loadFragment(fromPoint start: Int64) async throws -> Bool {
        var pos = start
        while let h = try await header(at: pos) {
            if h.type == "moof" {
                let b = try await content(h, at: pos)
                let new = try MP4Tracks.fragment(b, moofStart: pos, tracks: trackInfos, lastDTSByTrack: lastDTSByTrack, length: length)
                for id in trackInfos.keys {
                    let l = new[id] ?? []
                    samples[id] = l
                    next[id] = 0
                    if let x = l.last { lastDTSByTrack[id] = MP4Tracks.sum(x.dts, Int64(x.duration)) }
                }
                if let z = fragmentTime(new) { rememberFragment(pos, z) }
                nextFragment = end(of: h, at: pos)
                return true
            }
            if h.type == "mfra" { break }
            pos = end(of: h, at: pos)
        }
        nextFragment = nil
        for id in trackInfos.keys { samples[id] = []; next[id] = 0 }
        return false
    }

    /// Reference track for seeking: video, otherwise the first track
    private var reference: UInt32? {
        trackInfos.values.filter { $0.track.kind == .video }.map(\.id).min() ?? trackInfos.keys.min()
    }

    private func fragmentTime(_ f: [UInt32: [MP4Sample]]) -> Nanoseconds? {
        // Presentation time of the first sample (like sidx and tfra), for the reference track an entry point
        guard let id = reference, let s = trackInfos[id], let p = f[id]?.first else {
            // Fragment without reference track: earliest time of the others
            return f.compactMap { (id, l) in l.first.flatMap { p in trackInfos[id].map { $0.pts(p) } } }.min()
        }
        return s.pts(p)
    }

    private func rememberFragment(_ offset: Int64, _ time: Nanoseconds) {
        // Beyond the file: the index is damaged, a jump there would end the film
        guard offset >= 0, offset < length else { return }
        // Ascending; an index has up to a million entries
        var i = 0, hi = fragmentList.count
        while i < hi {
            let m = (i + hi) / 2
            if fragmentList[m].offset < offset { i = m + 1 } else { hi = m }
        }
        guard i == fragmentList.count || fragmentList[i].offset != offset else { return }
        fragmentList.insert((offset, time), at: i)
    }

    /// Fragment list for seeking: mfra/tfra at the end, otherwise sidx; without either it is built while reading and seeking
    private func readFragmentIndex(sidx: (end: Int64, content: ArraySlice<UInt8>)?) async {
        if length >= 16, let end = try? await direct(length - 16, 16), MP4Boxes.typeName(end[...], 4) == "mfro" {
            let size = Int64(MP4Boxes.be32(end[...], 12))
            if size > 16, size <= length, size <= Self.maxBox,
               let h = try? await header(at: length - size), h.type == "mfra",
               let mfra = try? await content(h, at: length - size) {
                readTfra(mfra)
            }
        }
        if fragmentList.isEmpty, let sidx { readSidx(sidx.content, end: sidx.end) }
        if fragmentList.isEmpty, let m = firstMoof { rememberFragment(m, 0) }
    }

    private func readTfra(_ mfra: ArraySlice<UInt8>) {
        guard let children = try? MP4Boxes.children(mfra) else { return }
        let target = reference
        for k in children where k.type == "tfra" {
            var l = MP4Reader(k.content)
            let (v, _) = l.fullBoxHeader()
            let id = l.u32()
            guard id == target || target == nil, let s = trackInfos[id] else { continue }
            let lengths = l.u32()
            let lt = Int((lengths >> 4) & 3) + 1, lr = Int((lengths >> 2) & 3) + 1, ls = Int(lengths & 3) + 1
            let n = Int(l.u32())
            for _ in 0..<min(n, 1_000_000) {
                let time = v == 1 ? Int64(clamping: l.u64()) : Int64(l.u32())
                let moof = v == 1 ? Int64(clamping: l.u64()) : Int64(l.u32())
                l.skip(lt + lr + ls)
                if l.overflow { break }
                rememberFragment(moof, s.ns(time))
            }
        }
    }

    /// sidx: references to subsegments (position from the end of the sidx box plus first_offset, duration in its timescale)
    private func readSidx(_ b: ArraySlice<UInt8>, end: Int64) {
        var l = MP4Reader(b)
        let (v, _) = l.fullBoxHeader()
        let id = l.u32()
        let scale = l.u32()
        var time = v == 0 ? Int64(l.u32()) : Int64(clamping: l.u64())
        let earliest = v == 0 ? Int64(l.u32()) : Int64(clamping: l.u64())
        l.skip(2)
        let n = Int(l.u16())
        var pos = MP4Tracks.sum(end, earliest)
        let s = trackInfos[id]
        for _ in 0..<n {
            let ref = l.u32(), duration = l.u32()
            l.skip(4)
            if l.overflow { break }
            // Reference to another sidx (bit 31): not followed
            if ref & 0x8000_0000 == 0 {
                let t = s.map { $0.ns(time) } ?? MP4Tracks.ns(time, scale)
                rememberFragment(pos, t)
            }
            pos = MP4Tracks.sum(pos, Int64(ref & 0x7FFF_FFFF))
            time = MP4Tracks.sum(time, Int64(duration))
        }
    }

    // MARK: - Seeking

    /// Jumps to the last entry point (reference track, otherwise `track`) <= `time`; the other tracks read from its
    /// time. Returns the time of the entry point.
    @discardableResult
    public func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds {
        let ref: UInt32? = reference ?? track.map { UInt32(truncatingIfNeeded: $0) }
        guard let ref, let s = trackInfos[ref] else { return 0 }
        if isFragmented {
            try await findFragment(time)
        }
        let list = samples[ref] ?? []
        guard !list.isEmpty else {
            for id in trackInfos.keys { next[id] = 0 }
            return 0
        }
        // Last entry point with presentation time <= time (entry points are in presentation order)
        var k: Int?
        var lo = 0, hi = list.count - 1
        while lo <= hi {
            let m = (lo + hi) / 2
            if s.pts(list[m]) <= time { k = m; lo = m + 1 } else { hi = m - 1 }
        }
        var i = k ?? 0
        while i > 0, !list[i].sync { i -= 1 }
        if !list[i].sync, let j = list.firstIndex(where: \.sync) { i = j }
        let target = s.pts(list[i])
        next[ref] = i
        // Other tracks: first sample with presentation time >= target (audio, subtitles: time increases with the index)
        for (id, l) in samples where id != ref {
            guard let o = trackInfos[id] else { continue }
            var lo = 0, hi = l.count
            while lo < hi {
                let m = (lo + hi) / 2
                if o.pts(l[m]) + MP4Tracks.ns(Int64(l[m].duration), o.timeScale) <= target { lo = m + 1 } else { hi = m }
            }
            next[id] = lo
        }
        return target
    }

    public func entryPoint(near time: Nanoseconds, within: Nanoseconds, track: UInt64?) async -> Nanoseconds? {
        guard !isFragmented, let ref = reference ?? track.map({ UInt32(truncatingIfNeeded: $0) }), let s = trackInfos[ref] else { return nil }
        return (samples[ref] ?? []).lazy.filter(\.sync).map { s.pts($0) }.filter { abs($0 - time) <= within }.min { abs($0 - time) < abs($1 - time) }
    }

    /// Loads the fragment that contains `time`: from the fragment list the last one with time <= time; if it is the last
    /// known one, the following fragment headers are read until one starts later
    private func findFragment(_ time: Nanoseconds) async throws {
        var candidate = fragmentList.last { $0.time <= time } ?? fragmentList.first
        // Only known fragments up to here: search further ahead (read headers, load moof, skip mdat)
        if let k = candidate, k.offset == fragmentList.last?.offset {
            var pos = k.offset
            var steps = 0
            while steps < 100_000, let h = try await header(at: pos) {
                steps += 1
                if h.type == "moof" {
                    let b = try await content(h, at: pos)
                    let f = try MP4Tracks.fragment(b, moofStart: pos, tracks: trackInfos, lastDTSByTrack: lastDTSByTrack, length: length)
                    guard let z = fragmentTime(f) else { pos = end(of: h, at: pos); continue }
                    rememberFragment(pos, z)
                    if z > time { break }
                    candidate = (pos, z)
                } else if h.type == "mfra" { break }
                pos = end(of: h, at: pos)
            }
        }
        guard let k = candidate else { return }
        try await loadFragment(fromPoint: k.offset)
    }
}
