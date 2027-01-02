import Foundation

/// Matroska/WebM demuxer. Reads via a `ByteSource` (file or HTTP range).
///
/// Flow: `open` reads the EBML header, segment, SeekHead, Info, Tracks, chapters and Cues (the Cues are
/// usually at the end of the file; the SeekHead points to them). After that `nextPacket()` delivers the blocks of the
/// clusters in file order; `seek(to:)` jumps to the matching cluster via the Cues.
public actor MatroskaDemuxer: MediaDemuxer {
    public private(set) var docType = "matroska"
    public private(set) var info = MediaInfo()
    public private(set) var tracks: [MediaTrack] = []
    public private(set) var editions: [ChapterEdition] = []
    public private(set) var cues: [CuePoint] = []

    public nonisolated let sourceDescription: String
    private let reader: BufferedReader
    private var segmentDataStart: Int64 = 0
    private var segmentEnd: Int64?
    private var firstClusterOffset: Int64?
    private var tracksByNumber: [UInt64: MediaTrack] = [:]

    // Read state
    private var position: Int64 = 0
    private var cluster: ClusterState?

    private struct ClusterState {
        var start: Int64
        /// nil for unknown size
        var end: Int64?
        var timestamp: UInt64 = 0
    }

    /// Upper limit for fully loaded elements (Cues of large movies are a few MB, a picture in UHD too).
    private static let maxLoadedElement: UInt64 = 64 << 20

    private init(reader: BufferedReader, description: String) {
        self.reader = reader
        self.sourceDescription = description
    }

    public static func open(_ source: any ByteSource) async throws -> MatroskaDemuxer {
        let reader = try await BufferedReader(source: source)
        let demuxer = MatroskaDemuxer(reader: reader, description: source.description)
        try await demuxer.readHeaders()
        return demuxer
    }

    /// Chapters of the default edition (otherwise the first), flat and without hidden ones.
    public var chapters: [Chapter] {
        let edition = editions.first(where: \.isDefault) ?? editions.first
        func flatten(_ list: [Chapter]) -> [Chapter] {
            list.flatMap { c -> [Chapter] in
                guard !c.isHidden, c.isEnabled else { return [] }
                var top = c
                top.children = []
                return [top] + flatten(c.children)
            }
        }
        return flatten(edition?.chapters ?? [])
    }

    public func track(_ number: UInt64) -> MediaTrack? { tracksByNumber[number] }

    /// Statistics for diagnostics: requests to the source and bytes read.
    public var ioStatistics: (reads: Int, bytes: Int64) { (reader.sourceReads, reader.sourceBytes) }

    // MARK: - Header

    private func readHeader(at offset: Int64) async throws -> ElementHeader? {
        let head = try await reader.read(at: offset, count: 12)
        if head.isEmpty { return nil }
        return try head.withUnsafeBytes { b -> ElementHeader in
            guard let (id, idLen) = EBML.readID(b, at: 0), let (size, sizeLen) = EBML.readVint(b, at: idLen) else {
                throw EBMLError.invalidVint(offset: offset)
            }
            return ElementHeader(id: id, headerLength: idLen + sizeLen, size: size)
        }
    }

    private func loadPayload(_ h: ElementHeader, at offset: Int64) async throws -> EBMLBuffer {
        guard !h.isUnknownSize, h.size <= Self.maxLoadedElement else {
            throw EBMLError.elementTooLarge(id: h.id, size: h.size)
        }
        let start = offset + Int64(h.headerLength)
        let bytes = try await reader.read(at: start, count: Int(h.size))
        return EBMLBuffer(bytes, baseOffset: start)
    }

    /// Payload of a child element of a cluster. Its size is as unreliable as any other number in the file.
    private func clusterChild(_ h: ElementHeader, at start: Int64, limit: UInt64 = MatroskaDemuxer.maxLoadedElement) async throws -> [UInt8] {
        guard h.size <= limit else { throw EBMLError.elementTooLarge(id: h.id, size: h.size) }
        return try await reader.read(at: start, count: Int(h.size))
    }

    private func readHeaders() async throws {
        // EBML header
        guard let ebmlHeader = try await readHeader(at: 0), ebmlHeader.id == MKV.ebml else { throw EBMLError.notEBML }
        let ebml = try await loadPayload(ebmlHeader, at: 0)
        for e in try ebml.children() where e.id == MKV.docType { docType = ebml.string(e) }
        guard docType == "matroska" || docType == "webm" else { throw EBMLError.unsupportedDocType(docType) }

        // Find the segment (skip Void or the like before it)
        var offset = Int64(ebmlHeader.headerLength) + Int64(ebmlHeader.size)
        var segmentHeader: ElementHeader?
        while let h = try await readHeader(at: offset) {
            if h.id == MKV.segment { segmentHeader = h; break }
            guard !h.isUnknownSize else { break }
            offset += Int64(h.headerLength) + Int64(h.size)
        }
        guard let seg = segmentHeader else { throw EBMLError.missing("Segment") }
        segmentDataStart = offset + Int64(seg.headerLength)
        if !seg.isUnknownSize { segmentEnd = segmentDataStart + Int64(seg.size) }
        else if let len = reader.length { segmentEnd = len }

        // Read level 1 linearly up to the first cluster
        var seekTargets: [UInt32: Int64] = [:]
        var parsed = Set<UInt32>()
        var seekHeadsRead = Set<Int64>()
        offset = segmentDataStart
        while segmentEnd.map({ offset < $0 }) ?? true, let h = try await readHeader(at: offset) {
            if h.id == MKV.cluster {
                firstClusterOffset = offset
                break
            }
            try await parseTopLevel(h, at: offset, seekTargets: &seekTargets, parsed: &parsed, seekHeadsRead: &seekHeadsRead)
            guard !h.isUnknownSize else { break }
            offset += Int64(h.headerLength) + Int64(h.size)
        }

        // Load via the SeekHead what lies behind the clusters (typically: Cues, sometimes chapters).
        let wanted: Set<UInt32> = [MKV.info, MKV.tracks, MKV.cues, MKV.chapters, MKV.seekHead]
        var queue = seekTargets.filter { wanted.contains($0.key) }.map { ($0.key, $0.value) }
        var visited = Set<Int64>()
        while !queue.isEmpty {
            let (id, pos) = queue.removeFirst()
            guard visited.insert(pos).inserted else { continue }
            if id == MKV.seekHead ? seekHeadsRead.contains(pos) : parsed.contains(id) { continue }
            guard let h = try await readHeader(at: pos), h.id == id else { continue }
            var more: [UInt32: Int64] = [:]
            try await parseTopLevel(h, at: pos, seekTargets: &more, parsed: &parsed, seekHeadsRead: &seekHeadsRead)
            queue += more.filter { wanted.contains($0.key) }.map { ($0.key, $0.value) }
        }

        guard !tracks.isEmpty else { throw EBMLError.missing("Tracks") }
        position = firstClusterOffset ?? segmentEnd ?? 0
    }

    private func parseTopLevel(_ h: ElementHeader, at offset: Int64, seekTargets: inout [UInt32: Int64],
                               parsed: inout Set<UInt32>, seekHeadsRead: inout Set<Int64>) async throws {
        switch h.id {
        case MKV.seekHead:
            seekHeadsRead.insert(offset)
            let buf = try await loadPayload(h, at: offset)
            for seek in try buf.children() where seek.id == MKV.seek {
                var id: UInt32?
                var pos: UInt64?
                for e in try buf.children(in: seek.payload) {
                    if e.id == MKV.seekID { id = UInt32(truncatingIfNeeded: buf.uint(e)) }
                    if e.id == MKV.seekPosition { pos = buf.uint(e) }
                }
                if let id, let pos, let absolute = FileNumbers.position(segmentDataStart, plus: pos) {
                    if id == MKV.seekHead { if !seekHeadsRead.contains(absolute) { seekTargets[id] = absolute } }
                    else if seekTargets[id] == nil { seekTargets[id] = absolute }
                }
            }
        case MKV.info:
            info = try Self.parseInfo(try await loadPayload(h, at: offset))
            parsed.insert(h.id)
        case MKV.tracks:
            tracks = try Self.parseTracks(try await loadPayload(h, at: offset))
            tracksByNumber = Dictionary(tracks.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
            parsed.insert(h.id)
        case MKV.cues:
            cues = try Self.parseCues(try await loadPayload(h, at: offset), info: info, segmentDataStart: segmentDataStart, length: reader.length)
            parsed.insert(h.id)
        case MKV.chapters:
            editions = try Self.parseChapters(try await loadPayload(h, at: offset))
            parsed.insert(h.id)
        default:
            break
        }
    }

    // MARK: - Level 1 elements (pure, testable)

    static func parseInfo(_ buf: EBMLBuffer) throws -> MediaInfo {
        var info = MediaInfo()
        var duration: Double?
        for e in try buf.children() {
            switch e.id {
            case MKV.timestampScale:
                // 1 ns to 1 s per tick; anything else is damage, then the usual 1 ms
                let v = buf.uint(e)
                info.timestampScale = v > 0 && v <= 1_000_000_000 ? v : 1_000_000
            case MKV.duration: duration = buf.float(e)
            case MKV.title: info.title = buf.string(e)
            case MKV.muxingApp: info.muxingApp = buf.string(e)
            case MKV.writingApp: info.writingApp = buf.string(e)
            default: break
            }
        }
        if let duration, duration >= 0 { info.duration = FileNumbers.time(duration * Double(info.timestampScale)) }
        return info
    }

    static func parseTracks(_ buf: EBMLBuffer) throws -> [MediaTrack] {
        try buf.children().filter { $0.id == MKV.trackEntry }.map { try parseTrackEntry(buf, $0) }
    }

    static func parseTrackEntry(_ buf: EBMLBuffer, _ entry: EBMLElement) throws -> MediaTrack {
        var t = MediaTrack()
        for e in try buf.children(in: entry.payload) {
            switch e.id {
            case MKV.trackNumber: t.number = buf.uint(e)
            case MKV.trackUID: t.uid = buf.uint(e)
            case MKV.trackType: t.kind = TrackKind(code: buf.uint(e))
            case MKV.flagEnabled: t.isEnabled = buf.uint(e) != 0
            case MKV.flagDefault: t.isDefault = buf.uint(e) != 0
            case MKV.flagForced: t.isForced = buf.uint(e) != 0
            case MKV.defaultDuration: t.defaultDuration = frameDuration(buf.uint(e))
            case MKV.name: t.name = buf.string(e)
            case MKV.language: t.language = buf.string(e)
            case MKV.languageBCP47: t.languageBCP47 = buf.string(e)
            case MKV.codecID: t.codecID = buf.string(e)
            case MKV.codecPrivate: t.codecPrivate = buf.data(e)
            case MKV.codecDelay: t.codecDelay = FileNumbers.time(buf.uint(e)) ?? 0
            case MKV.seekPreRoll: t.seekPreRoll = FileNumbers.time(buf.uint(e)) ?? 0
            case MKV.video: t.video = try parseVideo(buf, e)
            case MKV.audio: t.audio = try parseAudio(buf, e)
            case MKV.blockAdditionMapping:
                var m = BlockAdditionMapping()
                for c in try buf.children(in: e.payload) {
                    switch c.id {
                    case MKV.blockAddIDValue: m.idValue = buf.uint(c)
                    case MKV.blockAddIDType: m.idType = buf.uint(c)
                    case MKV.blockAddIDExtraData: m.extraData = buf.data(c)
                    default: break
                    }
                }
                t.blockAdditionMappings.append(m)
            case MKV.contentEncodings:
                try parseContentEncodings(buf, e, into: &t)
            default: break
            }
        }
        return t
    }

    /// DefaultDuration: 1 µs to 1 day, otherwise as if it were missing
    static func frameDuration(_ v: UInt64) -> Nanoseconds? {
        FileNumbers.time(v).flatMap { (1_000...86_400_000_000_000).contains($0) ? $0 : nil }
    }

    static func parseVideo(_ buf: EBMLBuffer, _ v: EBMLElement) throws -> VideoSettings {
        var s = VideoSettings()
        for e in try buf.children(in: v.payload) {
            switch e.id {
            case MKV.pixelWidth: s.pixelWidth = FileNumbers.dimension(buf.uint(e))
            case MKV.pixelHeight: s.pixelHeight = FileNumbers.dimension(buf.uint(e))
            case MKV.displayWidth: s.displayWidth = FileNumbers.dimension(buf.uint(e))
            case MKV.displayHeight: s.displayHeight = FileNumbers.dimension(buf.uint(e))
            case MKV.displayUnit: s.displayUnit = buf.uint(e)
            case MKV.flagInterlaced: s.interlaced = buf.uint(e)
            case MKV.colour: s.colour = try parseColour(buf, e)
            default: break
            }
        }
        return s
    }

    static func parseColour(_ buf: EBMLBuffer, _ c: EBMLElement) throws -> ColourInfo {
        var col = ColourInfo()
        for e in try buf.children(in: c.payload) {
            switch e.id {
            case MKV.matrixCoefficients: col.matrixCoefficients = buf.uint(e)
            case MKV.bitsPerChannel: col.bitsPerChannel = buf.uint(e)
            case MKV.range: col.range = buf.uint(e)
            case MKV.transferCharacteristics: col.transferCharacteristics = buf.uint(e)
            case MKV.primaries: col.primaries = buf.uint(e)
            case MKV.maxCLL: col.maxCLL = buf.uint(e)
            case MKV.maxCase: col.maxCase = buf.uint(e)
            case MKV.masteringMetadata:
                var v: [UInt32: Double] = [:]
                for m in try buf.children(in: e.payload) { v[m.id] = buf.float(m) }
                if let rx = v[MKV.primaryRX], let ry = v[MKV.primaryRY], let gx = v[MKV.primaryGX], let gy = v[MKV.primaryGY],
                   let bx = v[MKV.primaryBX], let by = v[MKV.primaryBY], let wx = v[MKV.whitePointX], let wy = v[MKV.whitePointY],
                   let lmax = v[MKV.luminanceMax] {
                    col.mastering = MasteringDisplay(red: (rx, ry), green: (gx, gy), blue: (bx, by), whitePoint: (wx, wy),
                                                     maxLuminance: lmax, minLuminance: v[MKV.luminanceMin] ?? 0)
                }
            default: break
            }
        }
        return col
    }

    static func parseAudio(_ buf: EBMLBuffer, _ a: EBMLElement) throws -> AudioSettings {
        var s = AudioSettings()
        for e in try buf.children(in: a.payload) {
            switch e.id {
            case MKV.samplingFrequency: s.samplingFrequency = FileNumbers.sampleRate(buf.float(e)) ?? s.samplingFrequency
            case MKV.outputSamplingFrequency: s.outputSamplingFrequency = FileNumbers.sampleRate(buf.float(e))
            case MKV.channels: s.channels = FileNumbers.channels(buf.uint(e))
            case MKV.bitDepth: s.bitDepth = FileNumbers.bitDepth(buf.uint(e))
            default: break
            }
        }
        return s
    }

    static func parseContentEncodings(_ buf: EBMLBuffer, _ encs: EBMLElement, into t: inout MediaTrack) throws {
        for enc in try buf.children(in: encs.payload) where enc.id == MKV.contentEncoding {
            var type: UInt64 = 0
            var algo: UInt64?
            var settings: Data?
            for e in try buf.children(in: enc.payload) {
                switch e.id {
                case MKV.contentEncodingType: type = buf.uint(e)
                case MKV.contentCompression:
                    algo = 0 // default per specification: zlib
                    for c in try buf.children(in: e.payload) {
                        if c.id == MKV.contentCompAlgo { algo = buf.uint(c) }
                        if c.id == MKV.contentCompSettings { settings = buf.data(c) }
                    }
                default: break
                }
            }
            if type == 1 { t.unsupportedEncoding = "encryption"; continue }
            switch algo {
            case 3: t.strippedHeader = settings
            case 0: t.unsupportedEncoding = "zlib"
            case 1: t.unsupportedEncoding = "bzlib"
            case 2: t.unsupportedEncoding = "lzo1x"
            default: break
            }
        }
    }

    static func parseCues(_ buf: EBMLBuffer, info: MediaInfo, segmentDataStart: Int64, length: Int64? = nil) throws -> [CuePoint] {
        var out: [CuePoint] = []
        for cp in try buf.children() where cp.id == MKV.cuePoint {
            var time: UInt64 = 0
            var positions: [(track: UInt64, cluster: UInt64, rel: UInt64?)] = []
            for e in try buf.children(in: cp.payload) {
                if e.id == MKV.cueTime { time = buf.uint(e) }
                if e.id == MKV.cueTrackPositions {
                    var track: UInt64 = 0, cluster: UInt64 = 0, rel: UInt64?
                    for p in try buf.children(in: e.payload) {
                        switch p.id {
                        case MKV.cueTrack: track = buf.uint(p)
                        case MKV.cueClusterPosition: cluster = buf.uint(p)
                        case MKV.cueRelativePosition: rel = buf.uint(p)
                        default: break
                        }
                    }
                    positions.append((track, cluster, rel))
                }
            }
            // An entry with an impossible time or position is left out: a jump there would end the film
            guard let ns = FileNumbers.time(time, scale: info.timestampScale) else { continue }
            for p in positions {
                guard let cluster = FileNumbers.position(segmentDataStart, plus: p.cluster), cluster < length ?? .max else { continue }
                out.append(CuePoint(time: ns, track: p.track, clusterOffset: cluster, relativePosition: p.rel))
            }
        }
        return out.sorted { $0.time < $1.time }
    }

    static func parseChapters(_ buf: EBMLBuffer) throws -> [ChapterEdition] {
        func atom(_ a: EBMLElement, depth: Int) throws -> Chapter {
            var c = Chapter(uid: 0, start: 0)
            for e in try buf.children(in: a.payload) {
                switch e.id {
                case MKV.chapterUID: c.uid = buf.uint(e)
                case MKV.chapterTimeStart: c.start = FileNumbers.time(buf.uint(e)) ?? 0
                case MKV.chapterTimeEnd: c.end = FileNumbers.time(buf.uint(e))
                case MKV.chapterFlagHidden: c.isHidden = buf.uint(e) != 0
                case MKV.chapterFlagEnabled: c.isEnabled = buf.uint(e) != 0
                case MKV.chapterDisplay where c.title == nil:
                    for d in try buf.children(in: e.payload) {
                        if d.id == MKV.chapString { c.title = buf.string(d) }
                        if d.id == MKV.chapLanguage { c.language = buf.string(d) }
                    }
                // Nested without end only in a damaged file
                case MKV.chapterAtom where depth < 16: c.children.append(try atom(e, depth: depth + 1))
                default: break
                }
            }
            return c
        }
        var editions: [ChapterEdition] = []
        for ed in try buf.children() where ed.id == MKV.editionEntry {
            var edition = ChapterEdition()
            for e in try buf.children(in: ed.payload) {
                switch e.id {
                case MKV.editionUID: edition.uid = buf.uint(e)
                case MKV.editionFlagDefault: edition.isDefault = buf.uint(e) != 0
                case MKV.editionFlagOrdered: edition.isOrdered = buf.uint(e) != 0
                case MKV.chapterAtom: edition.chapters.append(try atom(e, depth: 0))
                default: break
                }
            }
            editions.append(edition)
        }
        return editions
    }

    // MARK: - Reading packets

    /// Next block in file order, `nil` at the end.
    public func nextPacket() async throws -> MediaPacket? {
        while true {
            if let end = segmentEnd, position >= end { return nil }
            if var c = cluster {
                if let cend = c.end, position >= cend {
                    cluster = nil
                    continue
                }
                guard let h = try await readHeader(at: position) else { return nil }
                // With unknown cluster size the cluster ends at the next level 1 element.
                if c.end == nil, MKV.topLevel.contains(h.id) {
                    cluster = nil
                    continue
                }
                guard !h.isUnknownSize else { throw EBMLError.invalidBlock("child element with unknown size") }
                let elementStart = position
                let payloadStart = position + Int64(h.headerLength)
                position = payloadStart + Int64(h.size)
                switch h.id {
                case MKV.timestamp:
                    let b = try await clusterChild(h, at: payloadStart, limit: 8)
                    c.timestamp = b.withUnsafeBytes { EBML.uint($0) }
                    cluster = c
                case MKV.simpleBlock:
                    let bytes = try await clusterChild(h, at: payloadStart)
                    if let p = try makePacket(blockBytes: bytes, cluster: c, offset: elementStart, simple: true, duration: nil, isReference: false, additions: []) {
                        return p
                    }
                case MKV.blockGroup:
                    let bytes = try await clusterChild(h, at: payloadStart)
                    if let p = try parseBlockGroup(bytes, cluster: c, offset: elementStart, payloadStart: payloadStart) {
                        return p
                    }
                default:
                    continue // Position, PrevSize, Void, CRC-32 ...
                }
            } else {
                guard let h = try await readHeader(at: position) else { return nil }
                if h.id == MKV.cluster {
                    let start = position
                    position += Int64(h.headerLength)
                    cluster = ClusterState(start: start, end: h.isUnknownSize ? nil : position + Int64(h.size))
                    continue
                }
                guard !h.isUnknownSize else { return nil }
                // Skip Cues, Tags, Void etc. between/after the clusters
                position += Int64(h.headerLength) + Int64(h.size)
            }
        }
    }

    private func parseBlockGroup(_ bytes: [UInt8], cluster: ClusterState, offset: Int64, payloadStart: Int64) throws -> MediaPacket? {
        let buf = EBMLBuffer(bytes, baseOffset: payloadStart)
        var block: [UInt8]?
        var duration: UInt64?
        var hasReference = false
        var additions: [(UInt64, Data)] = []
        for e in try buf.children() {
            switch e.id {
            case MKV.block: block = buf.sub(e)
            case MKV.blockDuration: duration = buf.uint(e)
            case MKV.referenceBlock: hasReference = true
            case MKV.blockAdditions:
                for more in try buf.children(in: e.payload) where more.id == MKV.blockMore {
                    var id: UInt64 = 1
                    var data = Data()
                    for m in try buf.children(in: more.payload) {
                        if m.id == MKV.blockAddID { id = buf.uint(m) }
                        if m.id == MKV.blockAdditional { data = buf.data(m) }
                    }
                    additions.append((id, data))
                }
            default: break
            }
        }
        guard let block else { return nil }
        return try makePacket(blockBytes: block, cluster: cluster, offset: offset, simple: false, duration: duration,
                              isReference: hasReference, additions: additions)
    }

    private func makePacket(blockBytes: [UInt8], cluster: ClusterState, offset: Int64, simple: Bool, duration: UInt64?,
                            isReference: Bool, additions: [(UInt64, Data)]) throws -> MediaPacket? {
        let parsed = try MatroskaBlock.parse(blockBytes)
        guard let track = tracksByNumber[parsed.track] else { return nil }
        // Without a usable time the block is left out. Limited to some large value it would play, and all audio after it
        // would count as earlier and be dropped
        guard let start = Int64(exactly: cluster.timestamp), start < .max - Int64(Int16.max),
              let ts = FileNumbers.time(start + Int64(parsed.relativeTimestamp), scale: info.timestampScale) else { return nil }
        var frames: [Data] = parsed.frameRanges.map { r in
            blockBytes.withUnsafeBytes { Data(UnsafeRawBufferPointer(rebasing: $0[r])) }
        }
        if let prefix = track.strippedHeader, !prefix.isEmpty {
            frames = frames.map { prefix + $0 }
        }
        let dur: Nanoseconds? = if let duration { FileNumbers.time(duration, scale: info.timestampScale) }
            else if let d = track.defaultDuration { d * Int64(frames.count) }
            else { nil }
        return MediaPacket(track: parsed.track, timestamp: ts, duration: dur,
                           isKeyframe: simple ? parsed.isKeyframe : !isReference,
                           isInvisible: parsed.isInvisible, isDiscardable: simple && parsed.isDiscardable,
                           frames: frames, additions: additions, offset: offset, fromBlockGroup: !simple)
    }

    // MARK: - Seeking

    /// Jumps to the last cluster with a cue point <= `time` for `track` (otherwise any track).
    /// Returns the time of the cue point. Without Cues: linear search over the cluster headers.
    @discardableResult
    public func seek(to time: Nanoseconds, track: UInt64? = nil) async throws -> Nanoseconds {
        cluster = nil
        let candidates = cues.filter { track == nil || $0.track == track }
        let list = candidates.isEmpty ? cues : candidates
        if !list.isEmpty {
            let cue = list.last(where: { $0.time <= time }) ?? list[0]
            position = cue.clusterOffset
            return cue.time
        }
        return try await seekWithoutCues(to: time)
    }

    private func entries(_ track: UInt64?) -> [(time: Nanoseconds, offset: Int64)] {
        let own = cues.filter { track == nil || $0.track == track }
        return (own.isEmpty ? cues : own).map { ($0.time, $0.clusterOffset) }
    }

    public func entryPoint(near time: Nanoseconds, within: Nanoseconds, track: UInt64?) async -> Nanoseconds? {
        entries(track).map(\.time).filter { abs($0 - time) <= within }.min { abs($0 - time) < abs($1 - time) }
    }

    @discardableResult
    public func preload(_ targets: [PreloadTarget], track: UInt64?) async -> Task<Void, Never>? {
        let list = entries(track)
        guard !list.isEmpty else { return nil }
        return reader.hold(targets.map { t in
            let i = list.lastIndex { $0.time <= t.time } ?? 0
            let start = list[i].offset
            let next = list[i...].first { $0.time >= list[i].time + t.length }
            return t.bytes(from: start, to: next?.offset ?? reader.length ?? start + 1, lasting: next.map { $0.time - list[i].time } ?? 0)
        })
    }

    private func seekWithoutCues(to time: Nanoseconds) async throws -> Nanoseconds {
        var pos = firstClusterOffset ?? segmentDataStart
        var best: (Int64, Nanoseconds) = (pos, 0)
        while let h = try await readHeader(at: pos) {
            if let end = segmentEnd, pos >= end { break }
            if h.id == MKV.cluster {
                let payload = pos + Int64(h.headerLength)
                // Timestamp is by specification the first child
                if let t = try await readHeader(at: payload), t.id == MKV.timestamp {
                    let b = try await clusterChild(t, at: payload + Int64(t.headerLength), limit: 8)
                    if let ts = FileNumbers.time(b.withUnsafeBytes { EBML.uint($0) }, scale: info.timestampScale) {
                        if ts > time { break }
                        best = (pos, ts)
                    }
                }
                guard !h.isUnknownSize else { break }
            } else if h.isUnknownSize { break }
            pos += Int64(h.headerLength) + Int64(h.size)
        }
        position = best.0
        return best.1
    }
}
