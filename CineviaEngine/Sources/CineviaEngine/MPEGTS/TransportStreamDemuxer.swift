import DTSCore
import Foundation
import VC1Core

/// MPEG-2 transport stream (ISO/IEC 13818-1), 188 bytes per packet, or M2TS (Blu-ray) with 192 bytes:
/// a 4-byte TP_extra_header (2 bits copy protection, 30 bits arrival time ATS) before each TS packet.
///
/// `open` reads PAT and PMT, then the first MB as a probe: parameter sets (-> hvcC/avcC), picture size,
/// frame rate from the DTS intervals, audio header data. After that `nextPacket` delivers one access unit
/// per PES (video as NAL with a 4-byte length, audio split into syncframes).
/// Times: PTS 90 kHz, 33 bits, computed relative to `timeZero` (first PTS or IN_time of the playlist).
public actor TransportStreamDemuxer: MediaDemuxer {
    public struct Options: Sendable {
        /// 90 kHz PTS corresponding to time 0. `nil`: smallest PTS of the probe.
        public var timeZero: Int64?
        /// End in 90 kHz (OUT_time of the playlist); the demuxer no longer delivers packets after it.
        public var timeEnd: Int64?
        /// Languages per PID (from MPLS/CLPI; Blu-ray PMTs usually do not carry them)
        public var languages: [UInt16: String] = [:]
        /// Entry points (90 kHz PTS, byte offset) for seeking, from the CLPI EP_map
        public var entryPoints: [UInt16: [(pts: Int64, offset: Int64)]] = [:]
        public var probeBytes = 24 << 20
        public init() {}
    }

    public private(set) var info = MediaInfo()
    public private(set) var tracks: [MediaTrack] = []
    public var chapters: [Chapter] { [] }
    public var ioStatistics: (reads: Int, bytes: Int64) { (reader.sourceReads, reader.sourceBytes) }
    public nonisolated let packetSize: Int
    /// Stream types per PID, as in the PMT (diagnostics)
    public private(set) var streamTypes: [UInt16: UInt8] = [:]
    public private(set) var timeZero: Int64 = 0

    private let reader: BufferedReader
    private var options: Options
    private var length: Int64
    private var position: Int64 = 0
    private var streams: [UInt16: ElementaryStream] = [:]
    private var pmtPID: UInt16?
    private var ready: [MediaPacket] = []
    private var psi: [UInt16: [UInt8]] = [:]
    private var lastVideoPTS: Int64?
    private var finished = false
    /// Streams of which something inside IN_time to OUT_time was delivered, and those that have passed OUT_time
    private var delivered: Set<UInt16> = [], passedEnd: Set<UInt16> = []
    /// The packets follow each other; false: the sync has to be found first (start, jump, damaged spot)
    private var isSynced = false
    /// Where the search for the sync began
    private var damageStart: Int64 = 0
    /// A damaged spot of at least `maxLostPackets` lies before the next packet
    private var afterDamage = false
    /// Bytes without sync that are read one after the other; beyond that the reader skips ahead (`DeadSpots`)
    static let maxDamageRead: Int64 = 4 << 20
    /// A lost packet or two leave a hole in a picture, the rest of it still helps; beyond this the unfinished data unit ends
    static let maxLostPackets = 16
    /// Longest data unit of a stream (PES): a picture in UHD has some MB
    static let maxUnit = 64 << 20

    // Dolby Vision with a second PID (UHD Blu-ray, profile 7): base layer (BL) and enhancement layer (EL) as separate
    // HEVC streams; the RPU (NAL 62) is in the EL. The engine attaches it to the BL frame with the same PTS, and the
    // rewriter (DolbyVisionSampleRewriter) then converts it to 8.1 as with MKV profile 7. The EL itself is dropped.
    /// Configuration per video PID from the DOVI descriptor (0xB0) of the PMT
    public private(set) var dolbyVision: [UInt16: DolbyVisionConfiguration] = [:]
    public private(set) var enhancementLayerPID: UInt16?
    private var baseLayerPID: UInt16?
    private var pendingBL: [(pts: Int64, dts: Int64, packet: MediaPacket)] = []
    private var rpus: [Int64: Data] = [:]
    private var lastELDTS: Int64?
    /// RPUs from the EL attached to BL frames, and BL frames without a matching RPU
    public private(set) var rpuStatistics = (isAttached: 0, missing: 0)

    private struct ElementaryStream {
        var pid: UInt16
        var streamType: UInt8
        var codecID: String
        var kind: TrackKind
        var buffer: [UInt8] = []
        var bufferOffset: Int64 = 0
        var randomAccess = false
        /// after seeking: discard video up to the next keyframe
        var awaitKeyframe = false
        /// PTS of the first picture after a jump, until the next key frame
        var entryPTS: Int64?
        var started = false
        /// Dolby Vision enhancement layer: only the RPU is read
        var isEnhancementLayer = false
    }

    private init(reader: BufferedReader, packetSize: Int, options: Options) {
        self.reader = reader
        self.packetSize = packetSize
        self.options = options
        self.length = reader.length ?? .max
    }

    public static func open(_ source: any ByteSource, packetSize: Int? = nil, options: Options = Options()) async throws -> TransportStreamDemuxer {
        let reader = try await BufferedReader(source: source)
        var size = packetSize
        if size == nil {
            let head = try await reader.read(at: 0, count: 192 * 8)
            switch Demuxers.sniff(head) {
            case .transportStream192: size = 192
            case .transportStream188: size = 188
            default: throw TSError.noSync
            }
        }
        let d = TransportStreamDemuxer(reader: reader, packetSize: size!, options: options)
        try await d.probe()
        return d
    }

    // MARK: - Probe

    private struct ProbeState {
        var parameterSets: [UInt16: [(type: UInt8, data: Data)]] = [:]
        var dts: [UInt16: [Int64]] = [:]
        var firstFrames: [UInt16: Data] = [:]
        var minPTS: Int64?
        var mpeg2Header: [UInt16: [UInt8]] = [:]
        var vc1Info: [UInt16: VC1StreamInfo] = [:]
        var trueHDCore: Set<UInt16> = []
        var lpcm: [UInt16: (channels: Int, rate: Double, bits: Int)] = [:]
    }

    private func probe() async throws {
        var st = ProbeState()
        // Read PAT/PMT and the first PES; collect packets without interpretation
        while position < min(length, Int64(options.probeBytes)) {
            guard let packets = try await readChunk() else { break }
            for p in packets { try handle(packet: p, probe: &st) }
            if pmtPID != nil, !streams.isEmpty, probeComplete(st) { break }
        }
        guard !streams.isEmpty else { throw TSError.noProgram }
        flushAll(probe: &st)

        timeZero = options.timeZero ?? st.minPTS ?? 0
        var list: [MediaTrack] = []
        for (pid, s) in streams.sorted(by: { $0.key < $1.key }) where !s.isEnhancementLayer {
            var t = MediaTrack()
            t.number = UInt64(pid)
            t.uid = UInt64(pid)
            t.kind = s.kind
            t.codecID = s.codecID
            t.language = options.languages[pid] ?? "und"
            t.isDefault = false
            switch s.kind {
            case .video:
                var v = VideoSettings()
                let ps = st.parameterSets[pid] ?? []
                if s.codecID == "V_MPEGH/ISO/HEVC", let sps = ps.first(where: { $0.type == 33 }), let i = SPSParser.hevc(sps.data) {
                    v.pixelWidth = i.width; v.pixelHeight = i.height
                    t.codecPrivate = DecoderConfigurationRecord.hvcC(parameterSets: ps)
                } else if s.codecID == "V_MPEG4/ISO/AVC", let sps = ps.first(where: { $0.type == 7 }), let i = SPSParser.avc(sps.data) {
                    v.pixelWidth = i.width; v.pixelHeight = i.height
                    t.codecPrivate = DecoderConfigurationRecord.avcC(parameterSets: ps)
                } else if s.codecID == "V_MPEG2", let h = st.mpeg2Header[pid], h.count >= 8 {
                    v.pixelWidth = Int(h[4]) << 4 | Int(h[5]) >> 4
                    v.pixelHeight = (Int(h[5]) & 0x0F) << 8 | Int(h[6])
                } else if let i = st.vc1Info[pid] {
                    v.pixelWidth = i.width; v.pixelHeight = i.height
                    t.codecPrivate = Data(i.headers)
                }
                t.video = v
                if let dv = dolbyVision[pid] {
                    let type = dv.profile <= 7 ? DolbyVisionConfiguration.typeDVCC : DolbyVisionConfiguration.typeDVVC
                    t.blockAdditionMappings = [BlockAdditionMapping(idValue: 1, idType: type, extraData: dv.data)]
                }
                // Frame duration: span of the DTS divided by count (the median of the intervals would be off by up to a tick
                // for rounded timestamps, e.g. from MKV with 1 ms)
                if let d = st.dts[pid], d.count >= 3 {
                    let rel = d.map { Self.unwrap($0, from: d[0]) }.sorted()
                    if let last = rel.last, last > 0 {
                        t.defaultDuration = Self.snapFrameDuration(Double(last) / Double(rel.count - 1) / 90_000)
                    }
                }
                if s.codecID == "V_MPEG2", let h = st.mpeg2Header[pid], h.count >= 8 {
                    let rates = [0, 24000.0 / 1001, 24, 25, 30000.0 / 1001, 30, 50, 60000.0 / 1001, 60]
                    let code = Int(h[7] & 0x0F)
                    if code > 0, code < rates.count { t.defaultDuration = Nanoseconds(1e9 / rates[code]) }
                }
            case .audio:
                var a = AudioSettings()
                if let f = st.firstFrames[pid], let h = AC3Header.parse(f) {
                    a.samplingFrequency = Double(h.sampleRate); a.channels = h.channels
                } else if let f = st.firstFrames[pid], let h = DTSFrameHeader.findCore(in: f) {
                    a.samplingFrequency = Double(h.sampleRate); a.channels = h.channels
                }
                if let l = st.lpcm[pid] {
                    a.samplingFrequency = l.rate; a.channels = l.channels; a.bitDepth = l.bits
                    // After stripping the 4-byte header: big-endian, packed (24 bits in 3 bytes) like A_PCM/INT/BIG
                    t.codecID = "A_PCM/INT/BIG"
                }
                t.audio = a
                if s.codecID == "A_TRUEHD", st.trueHDCore.contains(pid) { t.coreCodecID = "A_AC3" }
            default: break
            }
            list.append(t)
        }
        tracks = list
        // Duration: last video PTS at the end of the file
        if let end = options.timeEnd {
            info.duration = (end - timeZero) * 100_000 / 9
        } else if let last = try await lastPTS() {
            info.duration = ptsToNs(last)
        }
        // Reset
        restart(at: 0)
        for k in streams.keys { streams[k]!.buffer = []; streams[k]!.started = false }
        ready = []
        psi = [:]
        finished = false
        resetDolbyVision()
        rpuStatistics = (0, 0)
    }

    private func hasVideoHeaders(_ s: ElementaryStream, _ st: ProbeState) -> Bool {
        switch s.codecID {
        case "V_MPEG2": st.mpeg2Header[s.pid] != nil
        case "V_VC1": st.vc1Info[s.pid] != nil
        default: st.parameterSets[s.pid] != nil
        }
    }

    private func probeComplete(_ st: ProbeState) -> Bool {
        streams.values.allSatisfy { s in
            switch s.kind {
            case .video: return (st.dts[s.pid]?.count ?? 0) >= 48 && hasVideoHeaders(s, st)
            case .audio: return st.firstFrames[s.pid] != nil || st.lpcm[s.pid] != nil || !AudioFormatFactory.isSupported(s.codecID == "A_TRUEHD" ? "A_AC3" : s.codecID)
            default: return true
            }
        }
    }

    /// Last PTS of the first video track (or any track) in the last 4 MB.
    private func lastPTS() async throws -> Int64? {
        guard length != .max else { return nil }
        let videoPID = streams.values.first { $0.kind == .video }?.pid
        // The end can be damaged or never have arrived: then the last readable place counts
        let window: Int64 = 4 << 20
        return try await DeadSpots.last(of: Int64.self, before: length, from: 0, window: window) { start in
            var best: Int64?
            try await self.timestamps(at: start, count: Int(window), pid: videoPID) { pts, _ in
                let rel = Self.unwrap(pts, from: self.timeZero)
                if best == nil || rel > best! { best = rel }
                return true
            }
            return best
        }.map { $0.found + timeZero }
    }

    /// PTS of the data units that begin in the range (`pid` nil: any stream), at whatever distance the packets lie; `body`
    /// returns false to stop
    private func timestamps(at offset: Int64, count: Int, pid: UInt16?, _ body: (_ pts: Int64, _ offset: Int64) -> Bool) async throws {
        let bytes = try await reader.read(at: offset, count: count)
        let isLast = offset + Int64(bytes.count) >= length
        bytes.withUnsafeBytes { raw in
            let off = packetSize - 188
            guard var i = sync(raw, from: 0, isLast: isLast) else { return }
            while i + packetSize <= raw.count {
                let p = i + off
                guard raw[p] == 0x47 else {
                    guard let next = sync(raw, from: i + 1, isLast: isLast) else { return }
                    i = next
                    continue
                }
                if raw[p + 1] & 0x40 != 0 {
                    let id = UInt16(raw[p + 1] & 0x1F) << 8 | UInt16(raw[p + 2])
                    if id == pid || (pid == nil && streams[id] != nil),
                       let payload = Self.payloadStart(raw, p), payload + 14 <= p + 188,
                       raw[payload] == 0, raw[payload + 1] == 0, raw[payload + 2] == 1, raw[payload + 7] & 0x80 != 0,
                       !body(Self.timestamp(raw, payload + 9), offset + Int64(i)) { return }
                }
                i += packetSize
            }
        }
    }

    // MARK: - Reading

    private struct RawPacket {
        var offset: Int64
        var pid: UInt16
        var pusi: Bool
        var randomAccess: Bool
        var payload: ArraySlice<UInt8>
        /// First packet after a damaged spot: what was being assembled before it does not go on here
        var afterDamage = false
    }

    private func restart(at offset: Int64) {
        delivered = []
        passedEnd = []
        position = offset
        isSynced = false
        damageStart = offset
        afterDamage = false
    }

    private func readChunk() async throws -> [RawPacket]? {
        guard position < length else { return nil }
        if !isSynced, position - damageStart > Self.maxDamageRead {
            // Large damaged spot: skip ahead instead of reading all of it
            let window = Int64(256 << 10)
            guard let next = try await DeadSpots.next(of: Int.self, from: position, before: length, window: window, start: damageStart, alive: { offset in
                let b = try await self.reader.read(at: offset, count: Int(window))
                return b.withUnsafeBytes { self.sync($0, from: 0, isLast: offset + Int64(b.count) >= self.length) }
            }) else {
                position = length
                return nil
            }
            position = next.position + Int64(next.found)
        }
        let count = packetSize * 512
        let bytes = try await reader.read(at: position, count: count)
        guard bytes.count >= packetSize else { return nil }
        let isLast = bytes.count < count || position + Int64(bytes.count) >= length
        var out: [RawPacket] = []
        out.reserveCapacity(bytes.count / packetSize)
        var i = 0
        let off = packetSize - 188
        while i + packetSize <= bytes.count {
            let p = i + off
            if !isSynced || bytes[p] != 0x47 {
                // Sync lost: search for the place from which the packets follow each other again
                if isSynced { isSynced = false; damageStart = position + Int64(i) }
                guard let r = bytes.withUnsafeBytes({ sync($0, from: i, isLast: isLast) }) else {
                    // Nothing here: go on behind it. What the search could not check for lack of following packets comes again
                    i = isLast ? bytes.count : max(i + 1, bytes.count - Self.syncPackets * packetSize)
                    break
                }
                i = r
                isSynced = true
                if position + Int64(i) - damageStart > Int64(Self.maxLostPackets * packetSize) { afterDamage = true }
                continue
            }
            let b1 = bytes[p + 1], b3 = bytes[p + 3]
            let pid = UInt16(b1 & 0x1F) << 8 | UInt16(bytes[p + 2])
            let afc = (b3 >> 4) & 3
            var start = p + 4
            var rai = false
            if afc & 2 != 0 {
                let alen = Int(bytes[p + 4])
                if alen > 0 { rai = bytes[p + 5] & 0x40 != 0 }
                start += 1 + alen
            }
            if afc & 1 != 0, start < p + 188, b1 & 0x80 == 0 {
                out.append(RawPacket(offset: position + Int64(i), pid: pid, pusi: b1 & 0x40 != 0, randomAccess: rai,
                                     payload: bytes[start..<(p + 188)], afterDamage: afterDamage))
                afterDamage = false
            }
            i += packetSize
        }
        position += Int64(i)
        return out
    }

    /// This many sync bytes at the packet distance count as sync (0x47 also occurs in the data)
    static let syncPackets = 4

    /// First place from `from` on where packets begin; nil if there is none, or it cannot be told for lack of following bytes.
    /// `isLast`: the buffer ends with the source, then fewer packets are enough if they reach exactly to the end.
    private func sync(_ b: UnsafeRawBufferPointer, from: Int, isLast: Bool) -> Int? {
        guard let base = b.baseAddress else { return nil }
        let off = packetSize - 188
        var i = from
        while i + packetSize <= b.count, let q = memchr(base + i + off, 0x47, b.count - i - off) {
            i = base.distance(to: UnsafeRawPointer(q)) - off
            let packets = (b.count - i) / packetSize
            guard packets >= Self.syncPackets || isLast && packets >= 1 else { return nil }
            if packets >= Self.syncPackets || (b.count - i) % packetSize == 0,
               (1..<max(2, min(packets, Self.syncPackets))).allSatisfy({ $0 >= packets || b[i + off + $0 * packetSize] == 0x47 }) { return i }
            i += 1
        }
        return nil
    }

    public func nextPacket() async throws -> MediaPacket? {
        var none = ProbeState()
        while ready.isEmpty {
            if finished { return nil }
            guard let packets = try await readChunk() else {
                flushAll(probe: &none)
                finished = true
                break
            }
            for p in packets where !finished { try handle(packet: p, probe: &none) }
            if finished { releasePendingBL(force: true) }
        }
        return ready.isEmpty ? nil : ready.removeFirst()
    }

    private func handle(packet p: RawPacket, probe st: inout ProbeState) throws {
        if p.afterDamage {
            // Hand on what is there; the rest of these units is lost, the next ones begin on their own
            for pid in streams.keys.sorted() {
                guard var s = streams.removeValue(forKey: pid) else { continue }
                if s.started, !s.buffer.isEmpty { emit(&s, probe: &st) }
                s.buffer = []
                s.started = false
                streams[pid] = s
            }
            psi = [:]
        }
        if p.pid == 0 || p.pid == pmtPID {
            assembleSection(p)
            return
        }
        // Take it out of the dictionary, do not copy: otherwise it holds a second reference to the PES buffer, and every
        // `append` below would copy the whole buffer (every 184 bytes for a frame's length, quadratic in the frame size; task
        // Engine 52: 80 % of the demux time, UHD is hit hardest with three to four times larger frames)
        guard var s = streams.removeValue(forKey: p.pid) else { return }
        defer { streams[p.pid] = s }
        if p.pusi {
            if s.started, !s.buffer.isEmpty { emit(&s, probe: &st) }
            s.buffer = Array(p.payload)
            s.bufferOffset = p.offset
            s.randomAccess = p.randomAccess
            s.started = true
        } else if s.started {
            if s.buffer.count + p.payload.count > Self.maxUnit {
                // No stream has units this long: the start of the next ones is damaged
                s.buffer = []
                s.started = false
            } else {
                s.buffer.append(contentsOf: p.payload)
            }
        }
        // Emit a PES with known length immediately, not only at the next PES of the same PID:
        // for subtitles that can be minutes later (the END segment of a clear would be left lying).
        if s.started, s.buffer.count >= 6 {
            let pesLen = Int(s.buffer[4]) << 8 | Int(s.buffer[5])
            if pesLen > 0, s.buffer.count >= 6 + pesLen {
                emit(&s, probe: &st)
                s.buffer = []
                s.started = false
            }
        }
    }

    private func flushAll(probe st: inout ProbeState) {
        for pid in streams.keys.sorted() {
            var s = streams[pid]!
            if s.started, !s.buffer.isEmpty { emit(&s, probe: &st) }
            s.buffer = []
            streams[pid] = s
        }
        releasePendingBL(force: true)
    }

    // MARK: - PSI

    private func assembleSection(_ p: RawPacket) {
        var data = Array(p.payload)
        if p.pusi {
            guard let pointer = data.first, Int(pointer) + 1 <= data.count else { return }
            data = Array(data[(Int(pointer) + 1)...])
            psi[p.pid] = data
        } else if psi[p.pid] != nil {
            psi[p.pid]!.append(contentsOf: data)
        } else { return }
        guard let sec = psi[p.pid], sec.count >= 3 else { return }
        let len = (Int(sec[1]) & 0x0F) << 8 | Int(sec[2])
        guard sec.count >= 3 + len else { return }
        psi[p.pid] = nil
        let section = Array(sec[0..<(3 + len)])
        if p.pid == 0 { parsePAT(section) } else { parsePMT(section) }
    }

    private func parsePAT(_ s: [UInt8]) {
        guard s.first == 0x00, s.count >= 12 else { return }
        let end = s.count - 4
        var i = 8
        while i + 4 <= end {
            let program = UInt16(s[i]) << 8 | UInt16(s[i + 1])
            let pid = UInt16(s[i + 2] & 0x1F) << 8 | UInt16(s[i + 3])
            if program != 0, pmtPID == nil { pmtPID = pid }
            i += 4
        }
    }

    private func parsePMT(_ s: [UInt8]) {
        guard s.first == 0x02, s.count >= 16, streams.isEmpty else { return }
        let end = s.count - 4
        let programInfo = (Int(s[10]) & 0x0F) << 8 | Int(s[11])
        var i = 12 + programInfo
        while i + 5 <= end {
            let type = s[i]
            let pid = UInt16(s[i + 1] & 0x1F) << 8 | UInt16(s[i + 2])
            let esLen = (Int(s[i + 3]) & 0x0F) << 8 | Int(s[i + 4])
            let descriptors = Array(s[(i + 5)..<min(i + 5 + esLen, end)])
            i += 5 + esLen
            streamTypes[pid] = type
            var language: String?
            var tags: Set<UInt8> = []
            var dovi: (config: DolbyVisionConfiguration, dependency: UInt16?)?
            var d = 0
            while d + 2 <= descriptors.count {
                let tag = descriptors[d], len = Int(descriptors[d + 1])
                tags.insert(tag)
                if tag == 0x0A, len >= 3, d + 5 <= descriptors.count {
                    language = String(decoding: descriptors[(d + 2)..<(d + 5)], as: UTF8.self)
                }
                if tag == 0xB0, d + 2 + len <= descriptors.count { dovi = Self.doviDescriptor(descriptors[(d + 2)..<(d + 2 + len)]) }
                d += 2 + len
            }
            if let language, options.languages[pid] == nil { options.languages[pid] = language }
            guard let (codec, kind) = Self.codec(streamType: type, descriptorTags: tags) else { continue }
            var it = ElementaryStream(pid: pid, streamType: type, codecID: codec, kind: kind)
            if let dovi, codec == "V_MPEGH/ISO/HEVC" {
                if dovi.config.blPresent {
                    dolbyVision[pid] = dovi.config   // one PID: the RPU is in the frame (profile 8 among others)
                } else {
                    it.isEnhancementLayer = true
                    it.kind = .other(0x454C)
                    enhancementLayerPID = pid
                    baseLayerPID = dovi.dependency
                    var c = dovi.config
                    c.blPresent = true
                    elConfig = c
                }
            }
            streams[pid] = it
        }
        // Without a descriptor: UHD Blu-ray puts the EL on PID 0x1015 next to the BL on 0x1011
        if enhancementLayerPID == nil, streams[0x1011]?.codecID == "V_MPEGH/ISO/HEVC", streams[0x1015]?.codecID == "V_MPEGH/ISO/HEVC" {
            streams[0x1015]!.isEnhancementLayer = true
            streams[0x1015]!.kind = .other(0x454C)
            enhancementLayerPID = 0x1015
            baseLayerPID = 0x1011
            elConfig = DolbyVisionConfiguration(profile: 7, level: 6, elPresent: true, blSignalCompatibilityID: 6)
        }
        if enhancementLayerPID != nil {
            if baseLayerPID == nil || streams[baseLayerPID!]?.kind != .video {
                baseLayerPID = streams.values.filter { $0.kind == .video }.map(\.pid).min()
            }
            if let bl = baseLayerPID, let c = elConfig { dolbyVision[bl] = c }
        }
    }

    private var elConfig: DolbyVisionConfiguration?

    /// DOVI video descriptor (Dolby, "Dolby Vision Streams Within the MPEG-2 Transport Stream Format"):
    /// version, profile (7), level (6), rpu/el/bl_present, without BL the PID of the base layer (13 bits),
    /// then (from version 1.0 of the descriptor) dv_bl_signal_compatibility_id (4).
    static func doviDescriptor(_ b: ArraySlice<UInt8>) -> (config: DolbyVisionConfiguration, dependency: UInt16?)? {
        let a = Array(b)
        guard a.count >= 4 else { return nil }
        let profile = Int(a[2] >> 1), level = Int((a[2] & 1) << 5 | a[3] >> 3)
        let rpu = a[3] & 4 != 0, el = a[3] & 2 != 0, bl = a[3] & 1 != 0
        var i = 4
        var dependency: UInt16?
        if !bl, a.count >= 6 { dependency = UInt16(a[4]) << 5 | UInt16(a[5]) >> 3; i = 6 }
        let compat = i < a.count ? Int(a[i] >> 4) : (profile == 7 ? 6 : 0)
        var c = DolbyVisionConfiguration(profile: profile, level: level, rpuPresent: rpu, elPresent: el, blPresent: bl,
                                         blSignalCompatibilityID: compat)
        c.versionMajor = a[0]; c.versionMinor = a[1]
        return (c, dependency)
    }

    /// Stream type (+ DVB descriptors for 0x06) -> engine-internal codec ID.
    static func codec(streamType t: UInt8, descriptorTags: Set<UInt8> = []) -> (String, TrackKind)? {
        switch t {
        case 0x01, 0x02: ("V_MPEG2", .video)
        case 0x1B: ("V_MPEG4/ISO/AVC", .video)
        case 0x24: ("V_MPEGH/ISO/HEVC", .video)
        case 0xEA: ("V_VC1", .video)
        case 0x80: ("A_PCM/BLURAY", .audio)
        case 0x81: ("A_AC3", .audio)
        case 0x82, 0x85, 0x86, 0xA2: ("A_DTS", .audio)
        case 0x83: ("A_TRUEHD", .audio)
        case 0x84, 0x87, 0xA1: ("A_EAC3", .audio)
        case 0x0F: ("A_ADTS", .audio)        // AAC with ADTS header, not supported yet
        case 0x90: ("S_HDMV/PGS", .subtitle)
        case 0x92: ("S_HDMV/TEXTST", .subtitle)
        case 0x06 where descriptorTags.contains(0x6A): ("A_AC3", .audio)   // DVB AC-3
        case 0x06 where descriptorTags.contains(0x7A): ("A_EAC3", .audio)  // DVB E-AC-3
        default: nil
        }
    }

    // MARK: - PES

    /// Kind of data in a packet of a Blu-ray's TrueHD PID: 0x72 TrueHD, 0x76 its AC-3 core. nil without this field
    static func streamIDExtension(_ b: some RandomAccessCollection<UInt8>) -> UInt8? {
        let h = Array(b.prefix(64))
        guard h.count > 9, h[7] & 0x01 != 0 else { return nil }
        // Optional fields in this order: PTS/DTS, ESCR, ES rate, trick mode, copy info, CRC
        var i = 9 + (h[7] >> 6 == 2 ? 5 : h[7] >> 6 == 3 ? 10 : 0)
        for (bit, size) in [(0x20, 6), (0x10, 3), (0x08, 1), (0x04, 1), (0x02, 2)] where Int(h[7]) & bit != 0 { i += size }
        guard i < h.count else { return nil }
        let flags = Int(h[i])
        i += 1
        guard flags & 0x01 != 0, flags & 0x40 == 0 else { return nil }
        for (bit, size) in [(0x80, 16), (0x20, 2), (0x10, 2)] where flags & bit != 0 { i += size }
        guard i + 1 < h.count, h[i] & 0x7F > 0, h[i + 1] & 0x80 == 0 else { return nil }
        return h[i + 1]
    }

    private func emit(_ s: inout ElementaryStream, probe st: inout ProbeState) {
        let b = s.buffer
        guard b.count >= 9, b[0] == 0, b[1] == 0, b[2] == 1 else { return }
        let flags = b[7]
        let headerLen = Int(b[8])
        let payloadStart = 9 + headerLen
        guard payloadStart <= b.count else { return }
        var pts: Int64?, dts: Int64?
        if flags & 0x80 != 0, b.count >= 14 { pts = Self.timestamp(b, 9) }
        if flags & 0x40 != 0, b.count >= 19 { dts = Self.timestamp(b, 14) }
        var payloadEnd = b.count
        let pesLen = Int(b[4]) << 8 | Int(b[5])
        if pesLen > 0 { payloadEnd = min(b.count, 6 + pesLen) }
        guard let pts, payloadStart < payloadEnd else { return }
        let payload = Array(b[payloadStart..<payloadEnd])
        if st.minPTS == nil || Self.unwrap(pts, from: st.minPTS!) < 0 { st.minPTS = pts }

        let ptsNs = ptsToNs(pts)
        if let end = options.timeEnd, Self.unwrap(pts, from: end) >= 0, s.kind != .subtitle {
            // after OUT_time: deliver nothing more
            noteEnd(s, dts: dts ?? pts, end: end)
            return
        }
        // Before IN_time: sound is left out (a frame that reaches into the clip stays). Pictures are decoded without being shown,
        // the first ones of the clip refer to them.
        let isBeforeStart = options.timeZero != nil && ptsNs < 0
        if isBeforeStart, s.kind == .audio, ptsNs <= -32_000_000 { return }
        if !isBeforeStart { delivered.insert(s.pid) }
        if s.isEnhancementLayer {
            collectRPU(payload, pts: pts, dts: dts ?? pts)
            return
        }
        switch s.kind {
        case .video:
            st.dts[s.pid, default: []].append(dts ?? pts)
            var frame: Data
            var key = s.randomAccess
            switch s.codecID {
            case "V_MPEGH/ISO/HEVC", "V_MPEG4/ISO/AVC":
                let codec: DecoderConfiguration.Codec = s.codecID == "V_MPEGH/ISO/HEVC" ? .hevc : .avc
                if st.parameterSets[s.pid] == nil {
                    let ps = AnnexB.parameterSets(payload, codec: codec)
                    if ps.contains(where: { $0.type == (codec == .hevc ? 33 : 7) }) { st.parameterSets[s.pid] = ps }
                }
                let r = AnnexB.toLengthPrefixed(payload, codec: codec)
                frame = r.data
                key = key || r.isKeyframe
            case "V_MPEG2":
                if st.mpeg2Header[s.pid] == nil, let i = Self.find([0, 0, 1, 0xB3], in: payload) {
                    st.mpeg2Header[s.pid] = Array(payload[i..<min(i + 12, payload.count)])
                }
                frame = Data(payload)
                key = key || Self.mpeg2IsIntra(payload)
            case "V_VC1":
                if st.vc1Info[s.pid] == nil { st.vc1Info[s.pid] = VC1StreamInfo(Array(payload.prefix(512))) }
                frame = Data(payload)
                // Entry points begin with a sequence header (Blu-ray).
                key = key || payload.starts(with: [0, 0, 1, 0x0F])
            default:
                frame = Data(payload)
            }
            if s.awaitKeyframe {
                guard key else { return }
                s.awaitKeyframe = false
                s.entryPTS = pts
            } else if let entry = s.entryPTS {
                // Open GOP: these pictures come before the entry point on screen and need pictures from before the jump
                if Self.unwrap(pts, from: entry) < 0 { return }
                // From the next key frame on nothing refers back anymore
                if key { s.entryPTS = nil }
            }
            lastVideoPTS = pts
            let packet = MediaPacket(track: UInt64(s.pid), timestamp: ptsNs, decodeTimestamp: dts.map(ptsToNs) ?? ptsNs,
                                     duration: nil, isKeyframe: key, isInvisible: isBeforeStart, isDiscardable: false,
                                     frames: [frame], offset: s.bufferOffset, fromBlockGroup: false)
            if enhancementLayerPID != nil, s.pid == baseLayerPID {
                pendingBL.append((pts, dts ?? pts, packet))
                releasePendingBL()
            } else {
                ready.append(packet)
            }
        case .audio:
            var frames: [Data] = []
            switch s.codecID {
            case "A_TRUEHD" where Self.streamIDExtension(b) == 0x72:
                // TrueHD itself; by chance its data also contains the sync word of AC-3 (Blade Runner: 5 times a minute).
                return
            case "A_AC3", "A_EAC3", "A_TRUEHD":
                frames = AC3Header.splitFrames(payload).map { Data(payload[$0]) }
                if let f = frames.first {
                    if st.firstFrames[s.pid] == nil { st.firstFrames[s.pid] = f }
                    if s.codecID == "A_TRUEHD" { st.trueHDCore.insert(s.pid) }
                }
            case "A_PCM/BLURAY":
                // 4-byte header: size (16), channel assignment (4), sample rate (4), bits (2), ...
                guard payload.count > 4 else { return }
                let assign = Int(payload[2] >> 4), rateCode = Int(payload[2] & 0x0F), bitsCode = Int(payload[3] >> 6)
                let channelsByAssign = [1: 1, 3: 2, 4: 3, 5: 3, 6: 4, 7: 4, 8: 5, 9: 6, 10: 7, 11: 8]
                let coded = channelsByAssign[assign].map { $0 + ($0 & 1) } ?? 2   // an odd channel count is padded
                let rate: Double = rateCode == 4 ? 96000 : rateCode == 5 ? 192000 : 48000
                let bits = bitsCode == 1 ? 16 : 24
                if st.lpcm[s.pid] == nil { st.lpcm[s.pid] = (coded, rate, bits) }
                frames = [Data(payload[4...])]
            case "A_DTS":
                frames = [Data(payload)]
                if st.firstFrames[s.pid] == nil, DTSFrameHeader.findCore(in: frames[0]) != nil { st.firstFrames[s.pid] = frames[0] }
            default:
                frames = [Data(payload)]
            }
            guard !frames.isEmpty else { return }
            ready.append(MediaPacket(track: UInt64(s.pid), timestamp: ptsNs, decodeTimestamp: nil, duration: nil,
                                     isKeyframe: true, isInvisible: false, isDiscardable: false, frames: frames,
                                     offset: s.bufferOffset, fromBlockGroup: false))
        case .subtitle:
            ready.append(MediaPacket(track: UInt64(s.pid), timestamp: ptsNs, decodeTimestamp: nil, duration: nil,
                                     isKeyframe: true, isInvisible: false, isDiscardable: false, frames: [Data(payload)],
                                     offset: s.bufferOffset, fromBlockGroup: false))
        default:
            break
        }
    }

    /// The clip is over once the pictures (in decoding order) and all sound have passed OUT_time: the rest of the file, often
    /// gigabytes, belongs to other titles. A sound stream without data does not hold that up for more than 2 s.
    private func noteEnd(_ s: ElementaryStream, dts: Int64, end: Int64) {
        let past = Self.unwrap(dts, from: end)
        guard past >= 0 else { return }
        passedEnd.insert(s.pid)
        guard !delivered.isEmpty else { return }
        // The stream being handled is not in `streams` at this point. The smallest PID is the film, others are picture in picture
        let video = (streams.values.filter { $0.kind == .video }.map(\.pid) + (s.kind == .video ? [s.pid] : [])).min()
        let isSoundOver = streams.values.allSatisfy { $0.kind != .audio || passedEnd.contains($0.pid) }
        if let video {
            finished = finished || passedEnd.contains(video) && (isSoundOver || s.pid == video && past >= 2 * 90_000)
        } else {
            finished = finished || isSoundOver
        }
    }

    // MARK: - Dolby Vision from the EL

    private func collectRPU(_ payload: [UInt8], pts: Int64, dts: Int64) {
        for r in AnnexB.split(payload) where (payload[r.lowerBound] >> 1) & 0x3F == 62 {
            rpus[pts] = Data(payload[r])
        }
        lastELDTS = dts
        releasePendingBL()
    }

    /// Pass on BL frames as soon as their RPU is there or the EL is already further ahead (then without RPU: HDR10).
    private func releasePendingBL(force: Bool = false) {
        while let first = pendingBL.first {
            var p = first.packet
            if let rpu = rpus.removeValue(forKey: first.pts) {
                var f = p.frames[0]
                let n = UInt32(rpu.count)
                f.append(contentsOf: [UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)])
                f.append(rpu)
                p.frames[0] = f
                rpuStatistics.isAttached += 1
            } else if force || pendingBL.count > 32 || lastELDTS.map({ Self.unwrap($0, from: first.dts) > 0 }) == true {
                rpuStatistics.missing += 1
            } else {
                break
            }
            ready.append(p)
            pendingBL.removeFirst()
        }
        // Do not accumulate RPUs without a BL frame (after seeking)
        if rpus.count > 64, let d = pendingBL.first?.dts ?? lastELDTS {
            rpus = rpus.filter { Self.unwrap($0.key, from: d) > -90_000 }
        }
    }

    private func resetDolbyVision() {
        pendingBL = []
        rpus = [:]
        lastELDTS = nil
    }

    // MARK: - Seeking

    public func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds {
        // Rounded up: `ptsToNs` rounds down, and the time of an entry point must lead back to it
        let target = timeZero + (min(max(time, -FileNumbers.maxTime / 2), FileNumbers.maxTime / 2) * 9 + 99_999) / 100_000
        let videoPID = track.map { UInt16(truncatingIfNeeded: $0) } ?? streams.values.first { $0.kind == .video }?.pid
        var landed: Int64 = target
        if let pid = videoPID, let eps = options.entryPoints[pid], !eps.isEmpty {
            let ep = eps.last { Self.unwrap($0.pts, from: target) <= 0 } ?? eps[0]
            restart(at: ep.offset - ep.offset % Int64(packetSize))
            landed = ep.pts
        } else {
            // Without an index: bisection over the file by video PTS, 3 s lead for the next keyframe
            let start = try await bisect(target: target - 3 * 90_000, pid: videoPID)
            restart(at: start)
            landed = try await firstPTS(from: start, before: length, pid: videoPID)?.pts ?? timeZero
        }
        ready = []
        finished = false
        psi = [:]
        resetDolbyVision()
        for k in streams.keys {
            streams[k]!.buffer = []
            streams[k]!.started = false
            streams[k]!.awaitKeyframe = streams[k]!.kind == .video
            streams[k]!.entryPTS = nil
        }
        return ptsToNs(landed)
    }

    private func entryPoints(_ track: UInt64?) -> [(pts: Int64, offset: Int64)] {
        let pid = track.map { UInt16(truncatingIfNeeded: $0) } ?? streams.values.first { $0.kind == .video }?.pid
        return pid.flatMap { options.entryPoints[$0] } ?? []
    }

    public func entryPoint(near time: Nanoseconds, within: Nanoseconds, track: UInt64?) async -> Nanoseconds? {
        entryPoints(track).map { ptsToNs($0.pts) }.filter { $0 >= 0 && abs($0 - time) <= within }.min { abs($0 - time) < abs($1 - time) }
    }

    @discardableResult
    public func preload(_ targets: [PreloadTarget], track: UInt64?) async -> Task<Void, Never>? {
        let eps = entryPoints(track)
        guard !eps.isEmpty else { return nil }
        return reader.hold(targets.map { t in
            let target = timeZero + (t.time * 9 + 99_999) / 100_000
            let i = eps.lastIndex { Self.unwrap($0.pts, from: target) <= 0 } ?? 0
            let next = eps[i...].first { Self.unwrap($0.pts, from: eps[i].pts) >= t.length * 9 / 100_000 }
            return t.bytes(from: eps[i].offset, to: next?.offset ?? length,
                           lasting: next.map { Self.unwrap($0.pts, from: eps[i].pts) * 100_000 / 9 } ?? 0)
        })
    }

    private func bisect(target: Int64, pid: UInt16?) async throws -> Int64 {
        guard length != .max, length > 0 else { return 0 }
        var lo: Int64 = 0, hi = length
        let ps = Int64(packetSize)
        for _ in 0..<40 where hi - lo > 2 << 20 {
            let mid = (lo + hi) / 2 / ps * ps
            // In a damaged spot the first picture behind it decides, and the jump lands there if it is early enough
            guard let p = try await firstPTS(from: mid, before: hi, pid: pid) else { hi = mid; continue }
            if Self.unwrap(p.pts, from: target) <= 0 { lo = p.offset } else { hi = mid }
        }
        return lo
    }

    /// First PTS of the stream from `from` on and the position of its packet
    private func firstPTS(from: Int64, before end: Int64, pid: UInt16?) async throws -> (pts: Int64, offset: Int64)? {
        let window: Int64 = 1 << 20
        return try await DeadSpots.next(of: (pts: Int64, offset: Int64).self, from: from, before: end, window: window) { offset in
            var first: (pts: Int64, offset: Int64)?
            try await self.timestamps(at: offset, count: Int(window), pid: pid) { pts, at in
                first = (pts, at)
                return false
            }
            return first
        }?.found
    }

    // MARK: - Helpers

    /// Frame duration in seconds -> ns, snapped to the usual rates if accurate to 0.07 %.
    static func snapFrameDuration(_ seconds: Double) -> Nanoseconds {
        let rates = [24000.0 / 1001, 24, 25, 30000.0 / 1001, 30, 48, 50, 60000.0 / 1001, 60]
        let fps = 1 / seconds
        if let r = rates.min(by: { abs($0 - fps) < abs($1 - fps) }), abs(r - fps) / r < 0.0007 {
            return Nanoseconds((1e9 / r).rounded())
        }
        return Nanoseconds((seconds * 1e9).rounded())
    }

    func ptsToNs(_ pts: Int64) -> Nanoseconds { Self.unwrap(pts, from: timeZero) * 100_000 / 9 }

    /// Difference of two 33-bit timestamps with wraparound (±2^32).
    static func unwrap(_ pts: Int64, from base: Int64) -> Int64 {
        var d = (pts - base) & 0x1_FFFF_FFFF
        if d >= 0x1_0000_0000 { d -= 0x2_0000_0000 }
        return d
    }

    static func timestamp<C: RandomAccessCollection>(_ b: C, _ i: Int) -> Int64 where C.Element == UInt8, C.Index == Int {
        let v0 = Int64(b[i]), v1 = Int64(b[i + 1]), v2 = Int64(b[i + 2]), v3 = Int64(b[i + 3]), v4 = Int64(b[i + 4])
        return ((v0 >> 1) & 7) << 30 | v1 << 22 | (v2 >> 1) << 15 | v3 << 7 | v4 >> 1
    }

    static func payloadStart(_ raw: UnsafeRawBufferPointer, _ p: Int) -> Int? {
        let afc = (raw[p + 3] >> 4) & 3
        guard afc & 1 != 0 else { return nil }
        var s = p + 4
        if afc & 2 != 0 { s += 1 + Int(raw[p + 4]) }
        return s < p + 188 ? s : nil
    }

    static func find(_ pattern: [UInt8], in b: [UInt8]) -> Int? {
        guard b.count >= pattern.count else { return nil }
        outer: for i in 0...(b.count - pattern.count) {
            for k in 0..<pattern.count where b[i + k] != pattern[k] { continue outer }
            return i
        }
        return nil
    }

    /// MPEG-2: picture_coding_type == 1 (I) in the first picture header
    static func mpeg2IsIntra(_ b: [UInt8]) -> Bool {
        guard let i = find([0, 0, 1, 0x00], in: b), i + 5 < b.count else { return false }
        return (b[i + 5] >> 3) & 0x07 == 1
    }
}

public enum TSError: Error, CustomStringConvertible, Sendable {
    case noSync, noProgram
    public var description: String {
        switch self {
        case .noSync: "Not an MPEG-TS (sync byte 0x47 missing)"
        case .noProgram: "No PAT/PMT with elementary streams found"
        }
    }
}
