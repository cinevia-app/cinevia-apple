import DTSCore
import Foundation

/// MPEG-2 Transport Stream (ISO/IEC 13818-1), 188 Byte je Paket, oder M2TS (Blu-ray) mit 192 Byte:
/// 4 Byte TP_extra_header (2 Bit Kopierschutz, 30 Bit Ankunftszeit ATS) vor jedem TS-Paket.
///
/// `open` liest PAT und PMT, dann die ersten MB als Probe: Parametersaetze (-> hvcC/avcC), Bildgroesse,
/// Bildrate aus den DTS-Abstaenden, Audio-Kopfdaten. Danach liefert `nextPacket` eine Zugriffseinheit
/// je PES (Video als NAL mit 4-Byte-Laenge, Audio zerlegt in Syncframes).
/// Zeiten: PTS 90 kHz, 33 Bit, gerechnet relativ zu `timeZero` (erster PTS oder IN_time der Playlist).
public actor TransportStreamDemuxer: MediaDemuxer {
    public struct Options: Sendable {
        /// 90-kHz-PTS, der Zeit 0 entspricht. `nil`: kleinster PTS der Probe.
        public var timeZero: Int64?
        /// Ende in 90 kHz (OUT_time der Playlist); Pakete danach liefert der Demuxer nicht mehr.
        public var timeEnd: Int64?
        /// Sprachen je PID (aus MPLS/CLPI, Blu-ray-PMTs tragen sie meist nicht)
        public var languages: [UInt16: String] = [:]
        /// Einstiegspunkte (90-kHz-PTS, Byte-Offset) fuer das Spulen, aus der CLPI-EP_map
        public var entryPoints: [UInt16: [(pts: Int64, offset: Int64)]] = [:]
        public var probeBytes = 24 << 20
        public init() {}
    }

    public private(set) var info = MediaInfo()
    public private(set) var tracks: [MediaTrack] = []
    public var chapters: [Chapter] { [] }
    public var ioStatistics: (reads: Int, bytes: Int64) { (reader.sourceReads, reader.sourceBytes) }
    public nonisolated let packetSize: Int
    /// Stream-Typen je PID, wie in der PMT (Diagnose)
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

    // Dolby Vision mit zweiter PID (UHD-Blu-ray, Profil 7): Basisschicht (BL) und Erweiterungsschicht (EL) als eigene
    // HEVC-Stroeme; die RPU (NAL 62) steht in der EL. Die Engine haengt sie an das BL-Bild mit demselben PTS, der
    // Umschreiber (DolbyVisionSampleRewriter) setzt sie dann wie bei MKV-Profil-7 auf 8.1 um. Die EL selbst faellt weg.
    /// Konfiguration je Video-PID aus dem DOVI-Deskriptor (0xB0) der PMT
    public private(set) var dolbyVision: [UInt16: DolbyVisionConfiguration] = [:]
    public private(set) var enhancementLayerPID: UInt16?
    private var baseLayerPID: UInt16?
    private var pendingBL: [(pts: Int64, dts: Int64, packet: MediaPacket)] = []
    private var rpus: [Int64: Data] = [:]
    private var lastELDTS: Int64?
    /// RPU aus der EL an BL-Bilder gehaengt bzw. BL-Bilder ohne passende RPU
    public private(set) var rpuStatistik = (angehaengt: 0, fehlend: 0)

    private struct ElementaryStream {
        var pid: UInt16
        var streamType: UInt8
        var codecID: String
        var kind: TrackKind
        var buffer: [UInt8] = []
        var bufferOffset: Int64 = 0
        var randomAccess = false
        /// nach dem Spulen: Video bis zum naechsten Keyframe verwerfen
        var awaitKeyframe = false
        var started = false
        /// Dolby-Vision-Erweiterungsschicht: nur die RPU wird gelesen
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
        var trueHDCore: Set<UInt16> = []
        var lpcm: [UInt16: (channels: Int, rate: Double, bits: Int)] = [:]
    }

    private func probe() async throws {
        var st = ProbeState()
        // PAT/PMT und erste PES lesen; Pakete ohne Interpretation sammeln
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
                }
                t.video = v
                if let dv = dolbyVision[pid] {
                    let type = dv.profile <= 7 ? DolbyVisionConfiguration.typeDVCC : DolbyVisionConfiguration.typeDVVC
                    t.blockAdditionMappings = [BlockAdditionMapping(idValue: 1, idType: type, extraData: dv.data)]
                }
                // Bilddauer: Spanne der DTS durch Anzahl (Median der Abstaende waere bei gerundeten
                // Zeitstempeln, etwa aus MKV mit 1 ms, um bis zu einen Tick falsch)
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
                    // Nach dem Abtrennen des 4-Byte-Kopfs: big-endian, gepackt (24 Bit in 3 Byte) wie A_PCM/INT/BIG
                    t.codecID = "A_PCM/INT/BIG"
                }
                t.audio = a
                if s.codecID == "A_TRUEHD", st.trueHDCore.contains(pid) { t.coreCodecID = "A_AC3" }
            default: break
            }
            list.append(t)
        }
        tracks = list
        // Dauer: letzter Video-PTS am Dateiende
        if let end = options.timeEnd {
            info.duration = (end - timeZero) * 100_000 / 9
        } else if let last = try await lastPTS() {
            info.duration = ptsToNs(last)
        }
        // Zuruecksetzen
        position = 0
        for k in streams.keys { streams[k]!.buffer = []; streams[k]!.started = false }
        ready = []
        psi = [:]
        finished = false
        resetDolbyVision()
        rpuStatistik = (0, 0)
    }

    private func probeComplete(_ st: ProbeState) -> Bool {
        streams.values.allSatisfy { s in
            switch s.kind {
            case .video: return (st.dts[s.pid]?.count ?? 0) >= 48 && (s.codecID == "V_MPEG2" ? st.mpeg2Header[s.pid] != nil : st.parameterSets[s.pid] != nil)
            case .audio: return st.firstFrames[s.pid] != nil || st.lpcm[s.pid] != nil || !AudioFormatFactory.isSupported(s.codecID == "A_TRUEHD" ? "A_AC3" : s.codecID)
            default: return true
            }
        }
    }

    /// Letzter PTS der ersten Videospur (oder irgendeiner Spur) in den letzten 4 MB.
    private func lastPTS() async throws -> Int64? {
        guard length != .max else { return nil }
        let videoPID = streams.values.first { $0.kind == .video }?.pid
        let window = Int64(4 << 20)
        var start = max(0, length - window)
        start -= start % Int64(packetSize)
        let bytes = try await reader.read(at: start, count: Int(length - start))
        var best: Int64?
        bytes.withUnsafeBytes { raw in
            var i = 0
            let off = packetSize - 188
            while i + packetSize <= raw.count {
                let p = i + off
                if raw[p] == 0x47, raw[p + 1] & 0x40 != 0 {
                    let pid = UInt16(raw[p + 1] & 0x1F) << 8 | UInt16(raw[p + 2])
                    if pid == videoPID || (videoPID == nil && streams[pid] != nil),
                       let payload = Self.payloadStart(raw, p), payload + 14 <= p + 188,
                       raw[payload] == 0, raw[payload + 1] == 0, raw[payload + 2] == 1, raw[payload + 7] & 0x80 != 0 {
                        let pts = Self.timestamp(raw, payload + 9)
                        let rel = Self.unwrap(pts, from: timeZero)
                        if best == nil || rel > best! { best = rel }
                    }
                }
                i += packetSize
            }
        }
        return best.map { $0 + timeZero }
    }

    // MARK: - Lesen

    private struct RawPacket {
        var offset: Int64
        var pid: UInt16
        var pusi: Bool
        var randomAccess: Bool
        var payload: ArraySlice<UInt8>
    }

    private func readChunk() async throws -> [RawPacket]? {
        guard position < length else { return nil }
        let count = packetSize * 512
        let bytes = try await reader.read(at: position, count: count)
        guard bytes.count >= packetSize else { return nil }
        var out: [RawPacket] = []
        out.reserveCapacity(bytes.count / packetSize)
        var i = 0
        let off = packetSize - 188
        while i + packetSize <= bytes.count {
            let p = i + off
            if bytes[p] != 0x47 {
                // Sync verloren: zum naechsten 0x47 im Paketabstand suchen
                if let r = resync(bytes, from: i) { i = r; continue }
                break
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
                                     payload: bytes[start..<(p + 188)]))
            }
            i += packetSize
        }
        position += Int64(i)
        return out
    }

    private func resync(_ b: [UInt8], from: Int) -> Int? {
        let off = packetSize - 188
        var i = from + 1
        while i + 2 * packetSize + off < b.count {
            if b[i + off] == 0x47, b[i + off + packetSize] == 0x47 { return i }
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
            for p in packets { try handle(packet: p, probe: &none) }
        }
        return ready.isEmpty ? nil : ready.removeFirst()
    }

    private func handle(packet p: RawPacket, probe st: inout ProbeState) throws {
        if p.pid == 0 || p.pid == pmtPID {
            assembleSection(p)
            return
        }
        // Aus dem Woerterbuch nehmen, nicht kopieren: sonst haelt es eine zweite Referenz auf den PES-Puffer, und jedes
        // `append` unten kopierte den ganzen Puffer (je 184 Byte ein Bild lang, quadratisch in der Bildgroesse; Auftrag
        // Engine 52: 80 % der Demux-Zeit, UHD trifft es mit drei- bis viermal groesseren Bildern am staerksten)
        guard var s = streams.removeValue(forKey: p.pid) else { return }
        defer { streams[p.pid] = s }
        if p.pusi {
            if s.started, !s.buffer.isEmpty { emit(&s, probe: &st) }
            s.buffer = Array(p.payload)
            s.bufferOffset = p.offset
            s.randomAccess = p.randomAccess
            s.started = true
        } else if s.started {
            s.buffer.append(contentsOf: p.payload)
        }
        // PES mit bekannter Laenge sofort ausgeben, nicht erst beim naechsten PES derselben PID:
        // bei Untertiteln kann das Minuten spaeter sein (das END-Segment eines Loeschens bliebe liegen).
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
            var es = ElementaryStream(pid: pid, streamType: type, codecID: codec, kind: kind)
            if let dovi, codec == "V_MPEGH/ISO/HEVC" {
                if dovi.config.blPresent {
                    dolbyVision[pid] = dovi.config   // eine PID: RPU steht im Bild (Profil 8 u. a.)
                } else {
                    es.isEnhancementLayer = true
                    es.kind = .other(0x454C)
                    enhancementLayerPID = pid
                    baseLayerPID = dovi.dependency
                    var c = dovi.config
                    c.blPresent = true
                    elConfig = c
                }
            }
            streams[pid] = es
        }
        // Ohne Deskriptor: UHD-Blu-ray legt die EL auf PID 0x1015 neben die BL auf 0x1011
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

    /// DOVI-Video-Deskriptor (Dolby, "Dolby Vision Streams Within the MPEG-2 Transport Stream Format"):
    /// Version, Profil (7), Level (6), rpu/el/bl_present, ohne BL die PID der Basisschicht (13 Bit),
    /// dann (ab Version 1.0 des Deskriptors) dv_bl_signal_compatibility_id (4).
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

    /// Stream-Typ (+ DVB-Deskriptoren bei 0x06) -> engine-interne Codec-ID.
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
        case 0x0F: ("A_ADTS", .audio)        // AAC mit ADTS-Kopf, noch nicht unterstuetzt
        case 0x90: ("S_HDMV/PGS", .subtitle)
        case 0x92: ("S_HDMV/TEXTST", .subtitle)
        case 0x06 where descriptorTags.contains(0x6A): ("A_AC3", .audio)   // DVB AC-3
        case 0x06 where descriptorTags.contains(0x7A): ("A_EAC3", .audio)  // DVB E-AC-3
        default: nil
        }
    }

    // MARK: - PES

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
            // hinter OUT_time: nichts mehr liefern
            return
        }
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
            default:
                frame = Data(payload)
            }
            if s.awaitKeyframe {
                guard key else { return }
                s.awaitKeyframe = false
            }
            lastVideoPTS = pts
            let packet = MediaPacket(track: UInt64(s.pid), timestamp: ptsNs, decodeTimestamp: dts.map(ptsToNs) ?? ptsNs,
                                     duration: nil, isKeyframe: key, isInvisible: false, isDiscardable: false,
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
            case "A_AC3", "A_EAC3", "A_TRUEHD":
                frames = AC3Header.splitFrames(payload).map { Data(payload[$0]) }
                if let f = frames.first {
                    if st.firstFrames[s.pid] == nil { st.firstFrames[s.pid] = f }
                    if s.codecID == "A_TRUEHD" { st.trueHDCore.insert(s.pid) }
                }
            case "A_PCM/BLURAY":
                // 4 Byte Kopf: Groesse (16), Kanalbelegung (4), Abtastrate (4), Bits (2), ...
                guard payload.count > 4 else { return }
                let assign = Int(payload[2] >> 4), rateCode = Int(payload[2] & 0x0F), bitsCode = Int(payload[3] >> 6)
                let channelsByAssign = [1: 1, 3: 2, 4: 3, 5: 3, 6: 4, 7: 4, 8: 5, 9: 6, 10: 7, 11: 8]
                let coded = channelsByAssign[assign].map { $0 + ($0 & 1) } ?? 2   // ungerade Kanalzahl ist aufgefuellt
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

    // MARK: - Dolby Vision aus der EL

    private func collectRPU(_ payload: [UInt8], pts: Int64, dts: Int64) {
        for r in AnnexB.split(payload) where (payload[r.lowerBound] >> 1) & 0x3F == 62 {
            rpus[pts] = Data(payload[r])
        }
        lastELDTS = dts
        releasePendingBL()
    }

    /// BL-Bilder weitergeben, sobald ihre RPU da ist oder die EL schon weiter ist (dann ohne RPU: HDR10).
    private func releasePendingBL(force: Bool = false) {
        while let first = pendingBL.first {
            var p = first.packet
            if let rpu = rpus.removeValue(forKey: first.pts) {
                var f = p.frames[0]
                let n = UInt32(rpu.count)
                f.append(contentsOf: [UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)])
                f.append(rpu)
                p.frames[0] = f
                rpuStatistik.angehaengt += 1
            } else if force || pendingBL.count > 32 || lastELDTS.map({ Self.unwrap($0, from: first.dts) > 0 }) == true {
                rpuStatistik.fehlend += 1
            } else {
                break
            }
            ready.append(p)
            pendingBL.removeFirst()
        }
        // RPUs ohne BL-Bild (nach dem Spulen) nicht ansammeln
        if rpus.count > 64, let d = pendingBL.first?.dts ?? lastELDTS {
            rpus = rpus.filter { Self.unwrap($0.key, from: d) > -90_000 }
        }
    }

    private func resetDolbyVision() {
        pendingBL = []
        rpus = [:]
        lastELDTS = nil
    }

    // MARK: - Spulen

    public func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds {
        let target = timeZero + time * 9 / 100_000
        let videoPID = track.map { UInt16($0) } ?? streams.values.first { $0.kind == .video }?.pid
        var landed: Int64 = target
        if let pid = videoPID, let eps = options.entryPoints[pid], !eps.isEmpty {
            let ep = eps.last { Self.unwrap($0.pts, from: target) <= 0 } ?? eps[0]
            position = ep.offset - ep.offset % Int64(packetSize)
            landed = ep.pts
        } else {
            // Ohne Index: Bisektion ueber die Datei nach dem Video-PTS, 3 s Vorlauf fuer den naechsten Keyframe
            position = try await bisect(target: target - 3 * 90_000, pid: videoPID)
            landed = try await firstPTS(at: position, pid: videoPID) ?? timeZero
        }
        ready = []
        finished = false
        psi = [:]
        resetDolbyVision()
        for k in streams.keys {
            streams[k]!.buffer = []
            streams[k]!.started = false
            streams[k]!.awaitKeyframe = streams[k]!.kind == .video
        }
        return ptsToNs(landed)
    }

    private func bisect(target: Int64, pid: UInt16?) async throws -> Int64 {
        guard length != .max, length > 0 else { return 0 }
        var lo: Int64 = 0, hi = length
        let ps = Int64(packetSize)
        for _ in 0..<40 where hi - lo > 2 << 20 {
            let mid = (lo + hi) / 2 / ps * ps
            guard let pts = try await firstPTS(at: mid, pid: pid) else { hi = mid; continue }
            if Self.unwrap(pts, from: target) <= 0 { lo = mid } else { hi = mid }
        }
        return lo
    }

    private func firstPTS(at offset: Int64, pid: UInt16?) async throws -> Int64? {
        let bytes = try await reader.read(at: offset, count: 1 << 20)
        return bytes.withUnsafeBytes { raw -> Int64? in
            var i = 0
            let off = packetSize - 188
            while i + packetSize <= raw.count {
                let p = i + off
                if raw[p] == 0x47, raw[p + 1] & 0x40 != 0 {
                    let id = UInt16(raw[p + 1] & 0x1F) << 8 | UInt16(raw[p + 2])
                    if (pid == nil && streams[id] != nil) || id == pid, let pl = Self.payloadStart(raw, p), pl + 14 <= p + 188,
                       raw[pl] == 0, raw[pl + 1] == 0, raw[pl + 2] == 1, raw[pl + 7] & 0x80 != 0 {
                        return Self.timestamp(raw, pl + 9)
                    }
                }
                i += packetSize
            }
            return nil
        }
    }

    // MARK: - Hilfen

    /// Bilddauer in Sekunden -> ns, eingerastet auf die ueblichen Raten, wenn auf 0,07 % genau.
    static func snapFrameDuration(_ seconds: Double) -> Nanoseconds {
        let rates = [24000.0 / 1001, 24, 25, 30000.0 / 1001, 30, 48, 50, 60000.0 / 1001, 60]
        let fps = 1 / seconds
        if let r = rates.min(by: { abs($0 - fps) < abs($1 - fps) }), abs(r - fps) / r < 0.0007 {
            return Nanoseconds((1e9 / r).rounded())
        }
        return Nanoseconds((seconds * 1e9).rounded())
    }

    func ptsToNs(_ pts: Int64) -> Nanoseconds { Self.unwrap(pts, from: timeZero) * 100_000 / 9 }

    /// Differenz zweier 33-Bit-Zeitstempel mit Ueberlauf (±2^32).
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

    /// MPEG-2: picture_coding_type == 1 (I) im ersten Bildkopf
    static func mpeg2IsIntra(_ b: [UInt8]) -> Bool {
        guard let i = find([0, 0, 1, 0x00], in: b), i + 5 < b.count else { return false }
        return (b[i + 5] >> 3) & 0x07 == 1
    }
}

public enum TSError: Error, CustomStringConvertible, Sendable {
    case noSync, noProgram
    public var description: String {
        switch self {
        case .noSync: "Kein MPEG-TS (Sync-Byte 0x47 fehlt)"
        case .noProgram: "Keine PAT/PMT mit Elementarstroemen gefunden"
        }
    }
}
