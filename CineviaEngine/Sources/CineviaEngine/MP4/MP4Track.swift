import Foundation

/// A sample (frame, audio frame, subtitle) of an MP4 track: position in the file and times in the track's timescale
struct MP4Sample: Equatable {
    var offset: Int64
    var size: UInt32
    /// Decode time (timescale of the track)
    var dts: Int64
    /// Presentation = dts + cto
    var cto: Int32
    var duration: UInt32
    var sync: Bool
}

/// A track from `moov/trak`: description for the engine (`MediaTrack` with Matroska codec ID) and time reference
struct MP4TrackInfo {
    var id: UInt32
    var track: MediaTrack
    var timeScale: UInt32
    /// Edit list: media time that lies at 0 (timescale of the track), and empty lead-in (ns)
    var mediaStart: Int64 = 0
    var leadIn: Nanoseconds = 0
    /// tx3g/text: samples are a 16-bit length + text
    var textSamples = false
    /// References of this track to chapter tracks (`tref/chap`)
    var chapterReferences: [UInt32] = []
    /// Not playable (reason), e.g. unknown sample format; the track stays visible
    var hint: String?
    /// Sample table from `stbl` (empty for fragmented files)
    var samples: [MP4Sample] = []
    /// Defaults from `mvex/trex` for fragments
    var trexDuration: UInt32 = 0
    var trexSize: UInt32 = 0
    var trexFlags: UInt32 = 0

    /// Time in ns after the edit list
    func ns(_ t: Int64) -> Nanoseconds { MP4Tracks.ns(MP4Tracks.sum(t, -mediaStart), timeScale) + leadIn }
    func pts(_ p: MP4Sample) -> Nanoseconds { ns(MP4Tracks.sum(p.dts, Int64(p.cto))) }
    func dts(_ p: MP4Sample) -> Nanoseconds { ns(p.dts) }
}

enum MP4Tracks {
    /// Times and positions from the file can lie at the limits of 64 bits: sum limited to ±2^62, so that the next one fits too
    static func sum(_ a: Int64, _ b: Int64) -> Int64 {
        let (s, overflow) = a.addingReportingOverflow(b)
        let limit = Int64(1) << 62
        return overflow ? (a < 0 ? -limit : limit) : min(max(s, -limit), limit)
    }

    /// t / scale seconds in ns, limited to `FileNumbers.maxTime`
    static func ns(_ t: Int64, _ scale: UInt32) -> Nanoseconds {
        guard scale > 0 else { return 0 }
        let s = Int64(scale)
        let (q, r) = t.quotientAndRemainder(dividingBy: s)
        let (a, ov) = q.multipliedReportingOverflow(by: 1_000_000_000)
        let limit = FileNumbers.maxTime
        if ov { return t < 0 ? -limit : limit }
        return min(max(a, -limit), limit) + r * 1_000_000_000 / s
    }

    // MARK: - trak

    /// `length` of the file: limits what counters in the tables can claim
    static func readInto(trak: ArraySlice<UInt8>, movieTimescale: UInt32, length: Int64 = .max) throws -> MP4TrackInfo? {
        var id: UInt32 = 0
        var active = true
        var references: [UInt32] = []
        var edits: (start: Int64, leadIn: UInt64)?
        for k in try MP4Boxes.children(trak) {
            switch k.type {
            case "tkhd":
                var l = MP4Reader(k.content)
                let (v, f) = l.fullBoxHeader()
                active = f & 1 != 0
                l.skip(v == 1 ? 16 : 8)
                id = l.u32()
            case "tref":
                for r in try MP4Boxes.children(k.content) where r.type == "chap" {
                    var l = MP4Reader(r.content)
                    while l.rest >= 4 { references.append(l.u32()) }
                }
            case "edts":
                if let e = MP4Boxes.kind(k.content, "elst") { edits = elst(e) }
            default: break
            }
        }
        guard let mdia = MP4Boxes.kind(trak, "mdia"), let mdhd = MP4Boxes.kind(mdia, "mdhd") else { return nil }
        var l = MP4Reader(mdhd)
        let (v, _) = l.fullBoxHeader()
        l.skip(v == 1 ? 16 : 8)
        let scale = l.u32()
        l.skip(v == 1 ? 8 : 4)
        let languageCode = l.u16()
        guard scale > 0 else { return nil }
        let handler: String = MP4Boxes.kind(mdia, "hdlr").map { MP4Boxes.typeName($0, $0.startIndex + 8) } ?? ""

        var t = MediaTrack()
        t.number = UInt64(id)
        t.uid = UInt64(id)
        t.isEnabled = active
        t.isDefault = active
        t.language = language(languageCode)
        if let elng = MP4Boxes.kind(mdia, "elng"), elng.count > 4 {
            let s = String(decoding: elng.dropFirst(4).prefix { $0 != 0 }, as: UTF8.self)
            if !s.isEmpty { t.languageBCP47 = s }
        }
        var info = MP4TrackInfo(id: id, track: t, timeScale: scale)
        info.chapterReferences = references
        if let e = edits {
            info.mediaStart = e.start
            info.leadIn = ns(Int64(clamping: e.leadIn), movieTimescale)
        }
        guard let stbl = MP4Boxes.path(mdia, ["minf", "stbl"]) else { return info }
        if let stsd = MP4Boxes.kind(stbl, "stsd") { description(stsd, handler: handler, &info) }
        info.samples = try sampleTable(stbl, length: length)
        if let d = uniformDuration(stbl) { info.track.defaultDuration = ns(Int64(d), scale) }
        return info
    }

    /// Edit list: empty entries at the front (media_time -1) are lead-in in the movie's timescale; the first real
    /// entry sets the media time that lies at 0
    static func elst(_ b: ArraySlice<UInt8>) -> (start: Int64, leadIn: UInt64) {
        var l = MP4Reader(b)
        let (v, _) = l.fullBoxHeader()
        let n = l.u32()
        var leadIn: UInt64 = 0
        for _ in 0..<min(n, 1000) {
            let duration = v == 1 ? l.u64() : UInt64(l.u32())
            let mediaTime = v == 1 ? Int64(bitPattern: l.u64()) : Int64(l.s32())
            l.skip(4)
            if l.overflow { break }
            if mediaTime == -1 { leadIn = leadIn.addingReportingOverflow(duration).overflow ? .max : leadIn + duration; continue }
            return (min(max(mediaTime, -(1 << 62)), 1 << 62), leadIn)
        }
        return (0, leadIn)
    }

    /// ISO 639-2/T from mdhd (packed, 3 x 5 bits) like the server (CineviaCore `MP4.language`); the engine compares
    /// languages via `Language` anyway (deu = ger). QuickTime language codes below 0x400: 0 English, otherwise "und".
    static func language(_ c: UInt16) -> String {
        if c == 0x7FFF { return "und" }
        if c < 0x400 { return c == 0 ? "eng" : "und" }
        let z = [(c >> 10) & 0x1F, (c >> 5) & 0x1F, c & 0x1F].map { UInt8($0 + 0x60) }
        guard z.allSatisfy({ (0x61...0x7A).contains($0) }) else { return "und" }
        return String(decoding: z, as: UTF8.self)
    }

    // MARK: - stsd

    static func description(_ stsd: ArraySlice<UInt8>, handler: String, _ info: inout MP4TrackInfo) {
        var l = MP4Reader(stsd)
        _ = l.fullBoxHeader()
        guard l.u32() > 0, let item = try? MP4Boxes.children(stsd[l.i...]).first else {
            info.hint = "without sample description"
            return
        }
        let format = item.type
        let e = item.content
        switch handler {
        case "vide":
            info.track.kind = .video
            video(format, e, &info)
        case "soun":
            info.track.kind = .audio
            audio(format, e, &info)
        case "sbtl", "subt", "text":
            if format == "tx3g" || format == "text" {
                info.track.kind = .subtitle
                info.track.codecID = "S_TEXT/UTF8"
                info.textSamples = true
            } else {
                info.track.kind = .subtitle
                info.track.codecID = "S_MP4/" + format
                info.hint = "Subtitle format \(format) not supported"
            }
        default:
            info.track.kind = .other(MP4Boxes.fourCC(handler))
            info.track.codecID = "MP4/" + format
        }
    }

    static func video(_ format: String, _ e: ArraySlice<UInt8>, _ info: inout MP4TrackInfo) {
        // VisualSampleEntry: 6 reserved, 2 data reference, 16 predefined, width, height, ... = 78 bytes before the children
        var v = VideoSettings()
        v.pixelWidth = Int(MP4Boxes.be16(e, e.startIndex + 24))
        v.pixelHeight = Int(MP4Boxes.be16(e, e.startIndex + 26))
        let children = e.count > 78 ? ((try? MP4Boxes.children(e.dropFirst(78))) ?? []) : []
        var atom: Data?
        for k in children {
            switch k.type {
            case "avcC" where format.hasPrefix("avc") || format.hasPrefix("dva"):
                info.track.codecID = "V_MPEG4/ISO/AVC"; atom = Data(k.content)
            case "hvcC" where format.hasPrefix("hv") || format.hasPrefix("dvh") || format == "hev1":
                info.track.codecID = "V_MPEGH/ISO/HEVC"; atom = Data(k.content)
            case "dvcC", "dvvC", "dvwC":
                info.track.blockAdditionMappings.append(BlockAdditionMapping(idValue: nil, idType: MP4Boxes.fourCC(k.type),
                                                                             extraData: Data(k.content)))
            case "pasp" where k.content.count >= 8:
                let h = MP4Boxes.be32(k.content, k.content.startIndex), vs = MP4Boxes.be32(k.content, k.content.startIndex + 4)
                if h > 0, vs > 0, h != vs, v.pixelWidth > 0 {
                    v.displayWidth = Int(min((Double(v.pixelWidth) * Double(h) / Double(vs)).rounded(), Double(FileNumbers.maxDimension)))
                    v.displayHeight = v.pixelHeight
                }
            case "colr" where k.content.count >= 10:
                let type = MP4Boxes.typeName(k.content, k.content.startIndex)
                guard type == "nclx" || type == "nclc" else { continue }
                let s = k.content.startIndex
                v.colour.primaries = UInt64(MP4Boxes.be16(k.content, s + 4))
                v.colour.transferCharacteristics = UInt64(MP4Boxes.be16(k.content, s + 6))
                v.colour.matrixCoefficients = UInt64(MP4Boxes.be16(k.content, s + 8))
                if type == "nclx", k.content.count >= 11 { v.colour.range = k.content[s + 10] & 0x80 != 0 ? 2 : 1 }
            case "clli" where k.content.count >= 4:
                v.colour.maxCLL = UInt64(MP4Boxes.be16(k.content, k.content.startIndex))
                v.colour.maxCase = UInt64(MP4Boxes.be16(k.content, k.content.startIndex + 2))
            case "mdcv" where k.content.count >= 24:
                // Primaries in the SEI order (G, B, R), unit 0.00002; luminance 0.0001 cd/m²
                let s = k.content.startIndex
                func xy(_ i: Int) -> (x: Double, y: Double) {
                    (Double(MP4Boxes.be16(k.content, s + i)) * 0.00002, Double(MP4Boxes.be16(k.content, s + i + 2)) * 0.00002)
                }
                v.colour.mastering = MasteringDisplay(red: xy(8), green: xy(0), blue: xy(4), whitePoint: xy(12),
                                                      maxLuminance: Double(MP4Boxes.be32(k.content, s + 16)) * 0.0001,
                                                      minLuminance: Double(MP4Boxes.be32(k.content, s + 20)) * 0.0001)
            default: break
            }
        }
        info.track.video = v
        if let atom { info.track.codecPrivate = atom }
        if info.track.codecID.isEmpty {
            // Not supported (mp4v, av01, vp09, ProRes, ...): visible but not playable
            info.track.codecID = "V_MP4/" + format
            info.hint = "Video format \(format) not supported"
        }
    }

    static func audio(_ format: String, _ e: ArraySlice<UInt8>, _ info: inout MP4TrackInfo) {
        // AudioSampleEntry: 8 (SampleEntry), version, revision, vendor, channels, bits, 4, rate 16.16 = 28 bytes.
        // QuickTime version 1: 16 bytes more, version 2: 36 bytes more (rate as Float64, channels 32 bits).
        // ISO AudioSampleEntryV1 has version 1 without extra fields: then the children already start at 28.
        let s = e.startIndex
        let version = MP4Boxes.be16(e, s + 8)
        var a = AudioSettings()
        a.channels = FileNumbers.channels(UInt64(MP4Boxes.be16(e, s + 16)))
        a.bitDepth = FileNumbers.bitDepth(UInt64(MP4Boxes.be16(e, s + 18)))
        a.samplingFrequency = Double(MP4Boxes.be32(e, s + 24) >> 16)
        var start = 28
        if version == 1, !childrenFrom(e, 28) { start = 44 }
        if version == 2 {
            start = 64
            let bits = MP4Boxes.be64(e, s + 32)
            a.samplingFrequency = FileNumbers.sampleRate(Double(bitPattern: bits)) ?? 0
            a.channels = FileNumbers.channels(UInt64(MP4Boxes.be32(e, s + 40)))
            a.bitDepth = FileNumbers.bitDepth(UInt64(MP4Boxes.be32(e, s + 48)))
        }
        let children = e.count > start ? ((try? MP4Boxes.children(e.dropFirst(start))) ?? []) : []
        func search(_ type: String, in list: [MP4Boxes.Box], depth: Int = 0) -> ArraySlice<UInt8>? {
            for k in list {
                if k.type == type { return k.content }
                // QuickTime: esds sits in 'wave'
                if k.type == "wave", depth < 4, let w = try? MP4Boxes.children(k.content), let x = search(type, in: w, depth: depth + 1) { return x }
            }
            return nil
        }
        switch format {
        case "mp4a":
            if let esds = search("esds", in: children), let (object, asc) = readEsds(esds) {
                switch object {
                case 0x40, 0x66, 0x67, 0x68:
                    info.track.codecID = "A_AAC"
                    if let asc, !asc.isEmpty { info.track.codecPrivate = asc }
                case 0x69, 0x6B:
                    info.track.codecID = "A_MPEG/L3"
                case 0xA5:
                    info.track.codecID = "A_AC3"
                case 0xA6:
                    info.track.codecID = "A_EAC3"
                default:
                    info.track.codecID = "A_MP4/\(object)"; info.hint = "Audio format (object \(object)) not supported"
                }
            } else {
                info.track.codecID = "A_AAC"
            }
        case ".mp3": info.track.codecID = "A_MPEG/L3"   // QuickTime
        case "ac-3": info.track.codecID = "A_AC3"
        case "ec-3": info.track.codecID = "A_EAC3"
        case "twos":
            info.track.codecID = "A_PCM/INT/BIG"
            if a.bitDepth == nil || a.bitDepth == 0 { a.bitDepth = 16 }
        case "lpcm", "sowt", "in24", "in32", "fl32", "fl64":
            info.track.codecID = "A_PCM/MP4/" + format
            info.hint = "PCM (\(format)) not supported"
        default:
            info.track.codecID = "A_MP4/" + format
            info.hint = "Audio format \(format) not supported"
        }
        info.track.audio = a
    }

    /// Are there valid boxes from `fromPoint` (relative) up to the end?
    static func childrenFrom(_ e: ArraySlice<UInt8>, _ fromPoint: Int) -> Bool {
        guard e.count >= fromPoint + 8 else { return e.count == fromPoint }
        let x = e.dropFirst(fromPoint)
        guard let k = try? MP4Boxes.children(x), !k.isEmpty else { return false }
        return k.allSatisfy { $0.type.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x7A) || $0 == 0x20 || $0 == 0x2D } }
    }

    /// esds: ES_Descriptor (3) > DecoderConfigDescriptor (4: objectTypeIndication) > DecoderSpecificInfo (5: ASC)
    static func readEsds(_ b: ArraySlice<UInt8>) -> (UInt8, Data?)? {
        var l = MP4Reader(b)
        _ = l.fullBoxHeader()
        func length() -> Int {
            var n = 0
            for _ in 0..<4 {
                let x = l.u8()
                n = n << 7 | Int(x & 0x7F)
                if x & 0x80 == 0 { break }
            }
            return n
        }
        guard l.u8() == 0x03 else { return nil }
        _ = length()
        l.skip(2)
        let f = l.u8()
        if f & 0x80 != 0 { l.skip(2) }
        if f & 0x40 != 0 { l.skip(Int(l.u8())) }
        if f & 0x20 != 0 { l.skip(2) }
        guard l.u8() == 0x04 else { return nil }
        let dcdLength = length()
        let dcdEnd = l.i + dcdLength
        let object = l.u8()
        l.skip(12)
        var asc: Data?
        if l.i < dcdEnd, l.u8() == 0x05 {
            let n = length()
            if n > 0, l.i + n <= b.endIndex { asc = Data(b[l.i..<(l.i + n)]) }
        }
        return l.overflow && asc == nil ? (object, nil) : (object, asc)
    }

    // MARK: - stbl

    /// Same duration for all samples (stts with one entry, or the vastly predominant one): frame rate
    static func uniformDuration(_ stbl: ArraySlice<UInt8>) -> UInt32? {
        guard let stts = MP4Boxes.kind(stbl, "stts") else { return nil }
        var l = MP4Reader(stts)
        _ = l.fullBoxHeader()
        let n = l.u32()
        var best: (UInt32, UInt32) = (0, 0)
        var sum: UInt64 = 0
        for _ in 0..<min(n, 1_000_000) {
            let count = l.u32(), delta = l.u32()
            if l.overflow { break }
            sum += UInt64(count)
            if count > best.0 { best = (count, delta) }
        }
        guard best.1 > 0, sum > 0, Double(best.0) / Double(sum) > 0.9 else { return nil }
        return best.1
    }

    /// Sample table from stsz/stz2, stco/co64, stsc, stts, ctts, stss
    static func sampleTable(_ stbl: ArraySlice<UInt8>, length: Int64 = .max) throws -> [MP4Sample] {
        // Sizes
        var sizes: [UInt32] = []
        if let stsz = MP4Boxes.kind(stbl, "stsz") {
            var l = MP4Reader(stsz)
            _ = l.fullBoxHeader()
            let fixed = l.u32(), n = Int(l.u32())
            guard n <= 50_000_000 else { throw MP4Boxes.Problem.broken("stsz with \(n) samples") }
            // The table itself says nothing about a fixed size: no more samples than fit into the file (one more for a truncated one)
            if fixed != 0 { sizes = Array(repeating: fixed, count: Int(min(Int64(n), length / Int64(fixed) + 1))) }
            else {
                guard l.rest >= n * 4 else { throw MP4Boxes.Problem.broken("stsz truncated") }
                sizes.reserveCapacity(n)
                for _ in 0..<n { sizes.append(l.u32()) }
            }
        } else if let stz2 = MP4Boxes.kind(stbl, "stz2") {
            var l = MP4Reader(stz2)
            _ = l.fullBoxHeader()
            l.skip(3)
            let bits = l.u8(), n = Int(l.u32())
            guard n <= 50_000_000 else { throw MP4Boxes.Problem.broken("stz2 with \(n) samples") }
            guard l.rest >= (bits == 4 ? (n + 1) / 2 : bits == 8 ? n : n * 2) else { throw MP4Boxes.Problem.broken("stz2 truncated") }
            sizes.reserveCapacity(n)
            var half: UInt8?
            for _ in 0..<n {
                switch bits {
                case 4:
                    if let h = half { sizes.append(UInt32(h & 0x0F)); half = nil }
                    else { let x = l.u8(); sizes.append(UInt32(x >> 4)); half = x }
                case 8: sizes.append(UInt32(l.u8()))
                default: sizes.append(UInt32(l.u16()))
                }
            }
        }
        guard !sizes.isEmpty else { return [] }

        // Chunk offsets
        var chunks: [Int64] = []
        if let stco = MP4Boxes.kind(stbl, "stco") {
            var l = MP4Reader(stco)
            _ = l.fullBoxHeader()
            let n = Int(l.u32())
            guard l.rest >= n * 4 else { throw MP4Boxes.Problem.broken("stco truncated") }
            chunks.reserveCapacity(n)
            for _ in 0..<n { chunks.append(Int64(l.u32())) }
        } else if let co64 = MP4Boxes.kind(stbl, "co64") {
            var l = MP4Reader(co64)
            _ = l.fullBoxHeader()
            let n = Int(l.u32())
            guard l.rest >= n * 8 else { throw MP4Boxes.Problem.broken("co64 truncated") }
            chunks.reserveCapacity(n)
            for _ in 0..<n { chunks.append(sum(Int64(clamping: l.u64()), 0)) }
        }
        guard !chunks.isEmpty else { throw MP4Boxes.Problem.broken("track without stco/co64") }

        // Samples per chunk (stsc: first chunk 1-based, samples per chunk)
        var stsc: [(earliest: Int, samples: Int)] = []
        if let b = MP4Boxes.kind(stbl, "stsc") {
            var l = MP4Reader(b)
            _ = l.fullBoxHeader()
            let n = Int(l.u32())
            for _ in 0..<min(n, chunks.count + 1) {
                let earliest = Int(l.u32()), samples = Int(l.u32())
                l.skip(4)
                if l.overflow { break }
                stsc.append((earliest, samples))
            }
        }
        if stsc.isEmpty { stsc = [(1, 1)] }

        var r: [MP4Sample] = []
        r.reserveCapacity(sizes.count)
        var probe = 0, group = 0
        // Last entry whose first chunk is not behind the current one; the entries ascend, in a damaged file maybe not
        stsc.sort { $0.earliest < $1.earliest }
        for (ci, start) in chunks.enumerated() {
            let c = ci + 1
            while group + 1 < stsc.count, stsc[group + 1].earliest <= c { group += 1 }
            var off = start
            for _ in 0..<min(stsc[group].samples, sizes.count - probe) {
                r.append(MP4Sample(offset: off, size: sizes[probe], dts: 0, cto: 0, duration: 0, sync: true))
                off = sum(off, Int64(sizes[probe]))
                probe += 1
            }
            if probe >= sizes.count { break }
        }

        // Times (stts)
        if let stts = MP4Boxes.kind(stbl, "stts") {
            var l = MP4Reader(stts)
            _ = l.fullBoxHeader()
            let n = l.u32()
            var i = 0
            var t: Int64 = 0
            for _ in 0..<n {
                let count = Int(l.u32()), delta = l.u32()
                if l.overflow { break }
                for _ in 0..<min(count, r.count - i) {
                    r[i].dts = t
                    r[i].duration = delta
                    t += Int64(delta)
                    i += 1
                }
                if i >= r.count { break }
            }
            // Missing entries: carry the last duration forward
            let last = i > 0 ? r[i - 1].duration : 0
            while i < r.count { r[i].dts = t; r[i].duration = last; t += Int64(last); i += 1 }
        }
        // Composition offset (ctts; version 0 unsigned, in practice also written signed)
        if let ctts = MP4Boxes.kind(stbl, "ctts") {
            var l = MP4Reader(ctts)
            _ = l.fullBoxHeader()
            let n = l.u32()
            var i = 0
            for _ in 0..<n {
                let count = Int(l.u32()), offset = l.s32()
                if l.overflow { break }
                for _ in 0..<min(count, r.count - i) {
                    r[i].cto = offset
                    i += 1
                }
                if i >= r.count { break }
            }
        }
        // Entry points (stss missing: all)
        if let stss = MP4Boxes.kind(stbl, "stss") {
            for i in r.indices { r[i].sync = false }
            var l = MP4Reader(stss)
            _ = l.fullBoxHeader()
            let n = l.u32()
            for _ in 0..<n {
                let k = Int(l.u32())
                if l.overflow { break }
                if k >= 1, k <= r.count { r[k - 1].sync = true }
            }
        }
        return r
    }

    // MARK: - Fragments (moof)

    /// Reads a `moof` (content from `moofStart` + header) and returns the samples of the fragment per track.
    /// `lastDTSByTrack`: end of the previous fragments per track, if `tfdt` is missing.
    static func fragment(_ moof: ArraySlice<UInt8>, moofStart: Int64, tracks: [UInt32: MP4TrackInfo],
                         lastDTSByTrack: [UInt32: Int64], length: Int64 = .max) throws -> [UInt32: [MP4Sample]] {
        var r: [UInt32: [MP4Sample]] = [:]
        var nextBase = moofStart
        for traf in try MP4Boxes.children(moof) where traf.type == "traf" {
            guard let tfhd = MP4Boxes.kind(traf.content, "tfhd") else { continue }
            var l = MP4Reader(tfhd)
            let (_, f) = l.fullBoxHeader()
            let id = l.u32()
            guard let track = tracks[id] else { continue }
            var base = nextBase
            if f & 0x01 != 0 { base = sum(Int64(clamping: l.u64()), 0) }
            else if f & 0x020000 != 0 { base = moofStart }
            if f & 0x02 != 0 { l.skip(4) }
            let presetDuration = f & 0x08 != 0 ? l.u32() : track.trexDuration
            let defaultSize = f & 0x10 != 0 ? l.u32() : track.trexSize
            let defaultFlags = f & 0x20 != 0 ? l.u32() : track.trexFlags

            var dts = lastDTSByTrack[id] ?? 0
            if let tfdt = MP4Boxes.kind(traf.content, "tfdt") {
                var t = MP4Reader(tfdt)
                let (v, _) = t.fullBoxHeader()
                dts = v == 1 ? sum(Int64(clamping: t.u64()), 0) : Int64(t.u32())
            }
            var samples = r[id] ?? []
            var dataEnd = base
            var earliest = true
            for trun in try MP4Boxes.children(traf.content) where trun.type == "trun" {
                var t = MP4Reader(trun.content)
                let (v, tf) = t.fullBoxHeader()
                var n = Int(t.u32())
                guard n <= 10_000_000 else { throw MP4Boxes.Problem.broken("trun with \(n) samples") }
                var pos = earliest ? base : dataEnd
                if tf & 0x01 != 0 { pos = sum(base, Int64(t.s32())) }
                let firstFlags: UInt32? = tf & 0x04 != 0 ? t.u32() : nil
                let fields = [0x100, 0x200, 0x400, 0x800].count { tf & $0 != 0 }
                guard t.rest >= n * fields * 4 else { throw MP4Boxes.Problem.broken("trun truncated") }
                // Without a size per sample the table says nothing about the count: no more than fit into the file
                if tf & 0x200 == 0 { n = defaultSize == 0 ? 0 : Int(min(Int64(n), length / Int64(defaultSize) + 1)) }
                guard samples.count + n <= 10_000_000 else { throw MP4Boxes.Problem.broken("fragment with \(samples.count + n) samples") }
                samples.reserveCapacity(samples.count + n)
                for k in 0..<n {
                    let duration = tf & 0x100 != 0 ? t.u32() : presetDuration
                    let size = tf & 0x200 != 0 ? t.u32() : defaultSize
                    var flags = tf & 0x400 != 0 ? t.u32() : defaultFlags
                    if k == 0, let firstFlags { flags = firstFlags }
                    let cto: Int32 = tf & 0x800 != 0 ? (v == 0 ? Int32(truncatingIfNeeded: t.u32()) : t.s32()) : 0
                    if t.overflow { throw MP4Boxes.Problem.broken("trun truncated") }
                    // sample_is_non_sync_sample (bit 16); audio and text without flags are always entry points
                    let sync = track.track.kind == .video ? flags & 0x0001_0000 == 0 : true
                    samples.append(MP4Sample(offset: pos, size: size, dts: dts, cto: cto, duration: duration, sync: sync))
                    pos = sum(pos, Int64(size))
                    dts = sum(dts, Int64(duration))
                }
                dataEnd = pos
                earliest = false
            }
            nextBase = dataEnd
            r[id] = samples
        }
        return r
    }
}
