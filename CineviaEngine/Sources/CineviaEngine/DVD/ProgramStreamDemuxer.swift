import DTSCore
import Foundation

/// MPEG-2 Program Stream (ISO/IEC 13818-1, Abschnitt 2.5), wie in DVD-VOBs: Packs mit Pack-Header (0xBA),
/// darin PES-Pakete. DVD-Besonderheiten: Private Stream 1 (0xBD) traegt im ersten Nutzbyte die Teilstrom-Nummer
/// (0x80-0x87 AC-3, 0x88-0x8F DTS, 0xA0-0xA7 LPCM, 0x20-0x3F Untertitel/VobSub), Private Stream 2 (0xBF) die
/// NAV-Packs (PCI mit `vobu_s_ptm`).
///
/// Anders als im TS (ein PES je Bild) zerschneiden die 2048-Byte-Packs Bilder und Audio-Rahmen. Der Demuxer setzt
/// die Elementarstroeme deshalb wieder zusammen: Video an den Bild-Startcodes, AC-3/DTS an den Syncwoertern,
/// Untertitel nach der SPU-Laenge. Ein PTS gilt nach der Norm fuer die erste Einheit, die im PES beginnt.
///
/// Auf DVDs traegt meist nur das erste Bild einer GOP einen PTS. Die anderen Bilder bekommen ihren Zeitpunkt aus
/// `temporal_reference` (Anzeigereihenfolge in der GOP) und dem Bildabstand bis zur naechsten GOP.
/// NTSC-Film mit Soft-Telecine (29,97 im Kopf, 23,976 progressive Bilder mit `repeat_first_field` im 3:2-Takt) erkennt
/// die Probe und spielt ihn als 24p (`softTelecine`). Andere wiederholte Halbbilder zaehlen einzeln.
///
/// Zeitleiste: `segments` (bei DVDs die Zellen der PGC) liegen hintereinander; ein Zeitstempel im Segment wird
/// als `time + (PTS - firstPTS)` gerechnet. `firstPTS` ist der `vobu_s_ptm` des ersten NAV-Packs im Segment.
public actor ProgramStreamDemuxer: MediaDemuxer {
    public struct Segment: Sendable, Equatable {
        /// Byte-Bereich in der Quelle, Ende ausschliesslich
        public var start: Int64
        public var end: Int64
        /// Anfang auf der Zeitleiste
        public var time: Nanoseconds
        public var duration: Nanoseconds?
        /// Setzt das vorige Segment nahtlos fort, auch wenn die Bytes nicht anschliessen (ILVU einer verschachtelten
        /// DVD-Zelle): die Stroeme werden an der Grenze nicht zurueckgesetzt
        public var nahtlos: Bool
        public init(start: Int64, end: Int64, time: Nanoseconds, duration: Nanoseconds? = nil, nahtlos: Bool = false) {
            self.start = start; self.end = end; self.time = time; self.duration = duration; self.nahtlos = nahtlos
        }
    }

    /// Angaben zu einer Spur aus der Navigation (IFO), die im Strom nicht stehen
    public struct DeclaredTrack: Sendable {
        public var number: UInt64
        public var language: String
        public var name: String?
        public var codecPrivate: Data?
        public init(number: UInt64, language: String, name: String? = nil, codecPrivate: Data? = nil) {
            self.number = number; self.language = language; self.name = name; self.codecPrivate = codecPrivate
        }
    }

    public struct Options: Sendable {
        /// `nil`: die ganze Quelle als ein Segment ab Zeit 0
        public var segments: [Segment]?
        /// Spuren in dieser Reihenfolge (nach dem Video); auch wenn sie in der Probe nicht vorkommen
        public var declared: [DeclaredTrack] = []
        /// Nur die erklaerten Spuren liefern (DVD: Stroeme, die die PGC nicht nennt, gehoeren zu anderen Titeln)
        public var onlyDeclared = false
        public var chapters: [Chapter] = []
        public var duration: Nanoseconds?
        public var title: String?
        /// Einstiegspunkte (Zeit, Byte-Offset) aufsteigend, z. B. aus der DVD-Zeitkarte
        public var entryPoints: [(time: Nanoseconds, offset: Int64)] = []
        /// Anfaenge aller VOBUs (Byte-Offset) aufsteigend, zum Feinspulen ab einem Einstiegspunkt
        public var vobuOffsets: [Int64] = []
        public var probeBytes = 6 << 20
        public init() {}
    }

    public private(set) var info = MediaInfo()
    public private(set) var tracks: [MediaTrack] = []
    public var chapters: [Chapter] { options.chapters }
    public var ioStatistics: (reads: Int, bytes: Int64) { (reader.sourceReads, reader.sourceBytes) }
    /// Gesehene Stroeme (Schluessel wie Spurnummern), Diagnose
    public private(set) var streamKeys: [UInt64] = []
    /// NTSC-Film mit Soft-Telecine: Kopf 29,97, im Strom 23,976 progressive Bilder mit 3:2-Pulldown-Flags.
    /// Die Engine spielt dann 24p (gleichmaessige Bildabstaende 1001/24000 s) statt der 3:2-Kadenz.
    public private(set) var softTelecine = false

    private let reader: BufferedReader
    private var options: Options
    private let segments: [Segment]
    private var segmentIndex = 0
    private var position: Int64 = 0
    private var firstPTS: [Int: Int64] = [:]
    private var streams: [UInt64: Stream] = [:]
    private var ready: [MediaPacket] = []
    private var finished = false
    private var probing = false
    private var probe = Probe()

    private struct Probe {
        var sequenceHeader: [UInt8]?
        var firstFrames: [UInt64: Data] = [:]
        var lpcm: [UInt64: (channels: Int, rate: Int, bits: Int)] = [:]
        var pictures = 0
        /// Bilder mit Bildkodierungs-Erweiterung (MPEG-2), davon mit repeat_first_field bzw. progressive_frame
        var extended = 0
        var repeatFirstField = 0
        var progressiveFrames = 0
    }

    private init(reader: BufferedReader, options: Options, length: Int64) {
        self.reader = reader
        self.options = options
        self.segments = options.segments ?? [Segment(start: 0, end: length, time: 0)]
        self.position = segments.first?.start ?? 0
    }

    public static func open(_ source: any ByteSource, options: Options = Options()) async throws -> ProgramStreamDemuxer {
        let reader = try await BufferedReader(source: source)
        let head = try await reader.read(at: options.segments?.first?.start ?? 0, count: 4)
        guard head.count == 4, head[0] == 0, head[1] == 0, head[2] == 1, head[3] == 0xBA else { throw PSError.noPackHeader }
        let d = ProgramStreamDemuxer(reader: reader, options: options, length: reader.length ?? .max)
        try await d.runProbe()
        return d
    }

    /// Winkel des DVD-Titels (setzt `DVDDisc`/`MediaOpener` nach dem Oeffnen)
    func setzeWinkel(anzahl: Int, gespielt: Int) {
        info.winkel = anzahl
        info.gespielterWinkel = gespielt
    }

    /// Erkennt einen Program Stream am Pack-Header (MPEG-1 oder -2)
    public static func sniff(_ b: [UInt8]) -> Bool {
        b.count >= 5 && b[0] == 0 && b[1] == 0 && b[2] == 1 && b[3] == 0xBA && (b[4] >> 6 == 1 || b[4] >> 4 == 2)
    }

    // MARK: - Probe

    private func runProbe() async throws {
        probing = true
        let limit = segments[0].start + Int64(options.probeBytes)
        while position < limit, !finished {
            try await readChunk()
            if probeComplete { break }
        }
        probing = false
        var list: [MediaTrack] = []
        let order = options.declared.map(\.number)
        var keys = Set(streams.keys)
        if !options.declared.isEmpty {
            // erklaerte Spuren auch ohne Probe-Daten (Untertitel kommen oft erst spaeter)
            for d in options.declared where streams[d.number] == nil {
                if let s = Stream(key: d.number) { streams[d.number] = s; keys.insert(d.number) }
            }
            if options.onlyDeclared {
                for k in keys where streams[k]!.kind != .video && !order.contains(k) { streams[k] = nil; keys.remove(k) }
            }
        }
        streamKeys = keys.sorted()
        let sorted = keys.sorted { a, b in
            let ka = streams[a]!.kind == .video ? 0 : 1, kb = streams[b]!.kind == .video ? 0 : 1
            if ka != kb { return ka < kb }
            let ia = order.firstIndex(of: a) ?? Int.max, ib = order.firstIndex(of: b) ?? Int.max
            return ia != ib ? ia < ib : a < b
        }
        for key in sorted {
            let s = streams[key]!
            var t = MediaTrack()
            t.number = key
            t.uid = key
            t.kind = s.kind
            t.codecID = s.codecID
            t.language = "und"
            t.isDefault = false
            if let d = options.declared.first(where: { $0.number == key }) {
                t.language = d.language; t.name = d.name; t.codecPrivate = d.codecPrivate
            }
            switch s.kind {
            case .video:
                var v = VideoSettings()
                if let h = probe.sequenceHeader, h.count >= 8 {
                    v.pixelWidth = Int(h[4]) << 4 | Int(h[5]) >> 4
                    v.pixelHeight = (Int(h[5]) & 0x0F) << 8 | Int(h[6])
                    // aspect_ratio_information: 2 = 4:3, 3 = 16:9, 4 = 2,21:1 (Darstellung)
                    switch h[7] >> 4 {
                    case 2: v.displayWidth = v.pixelHeight * 4 / 3; v.displayHeight = v.pixelHeight
                    case 3: v.displayWidth = v.pixelHeight * 16 / 9; v.displayHeight = v.pixelHeight
                    case 4: v.displayWidth = v.pixelHeight * 221 / 100; v.displayHeight = v.pixelHeight
                    default: break
                    }
                    let rates = [0, 24000.0 / 1001, 24, 25, 30000.0 / 1001, 30, 50, 60000.0 / 1001, 60]
                    let code = Int(h[7] & 0x0F)
                    if code > 0, code < rates.count { t.defaultDuration = Nanoseconds((1e9 / rates[code]).rounded()) }
                    // 3:2-Erkennung: 29,97 im Kopf, alle Bilder progressiv, etwa jedes zweite mit repeat_first_field
                    let e = probe.extended
                    if code == 4, e >= 20, probe.progressiveFrames == e,
                       Double(probe.repeatFirstField) / Double(e) > 0.35, Double(probe.repeatFirstField) / Double(e) < 0.65 {
                        softTelecine = true
                        t.defaultDuration = Nanoseconds((1e9 * 1001 / 24000).rounded())
                    }
                }
                t.video = v
            case .audio:
                var a = AudioSettings()
                a.samplingFrequency = 48000; a.channels = 2
                if let f = probe.firstFrames[key], let h = AC3Header.parse(f) {
                    a.samplingFrequency = Double(h.sampleRate); a.channels = h.channels
                } else if let f = probe.firstFrames[key], let h = DTSFrameHeader.findCore(in: f) {
                    a.samplingFrequency = Double(h.sampleRate); a.channels = h.channels
                } else if let l = probe.lpcm[key] {
                    a.samplingFrequency = Double(l.rate); a.channels = l.channels; a.bitDepth = l.bits
                    if l.bits != 16 { t.codecID = "A_PCM/DVD" }   // 20/24 Bit: DVD-eigene Packung, nicht A_PCM/INT/BIG
                }
                t.audio = a
            default: break
            }
            list.append(t)
        }
        tracks = list
        for k in streams.keys { streams[k]!.lpcmBits = probe.lpcm[k]?.bits ?? 16 }
        info.title = options.title
        if let d = options.duration {
            info.duration = d
        } else if options.segments == nil {
            info.duration = try await lastTime()
        } else {
            info.duration = segments.last.map { $0.time + ($0.duration ?? 0) }
        }
        try await reposition(segment: 0, offset: segments[0].start)
    }

    private var probeComplete: Bool {
        guard probe.sequenceHeader != nil || !streams.values.contains(where: { $0.kind == .video }) else { return false }
        if probe.pictures < 30 { return false }
        return streams.values.allSatisfy { s in
            s.kind != .audio || probe.firstFrames[s.key] != nil || probe.lpcm[s.key] != nil || s.codecID == "A_MPEG/L2"
        }
    }

    /// Dauer einer Datei ohne Navigation: letzter PTS in den letzten 2 MB
    private func lastTime() async throws -> Nanoseconds? {
        guard let length = reader.length, length > 0 else { return nil }
        let start = max(0, length - (2 << 20))
        let b = try await reader.read(at: start, count: Int(length - start))
        var best: Int64?
        var i = 0
        while i + 14 < b.count {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1, (0xE0...0xEF).contains(b[i + 3]), b[i + 6] >> 6 == 2, b[i + 7] & 0x80 != 0 {
                let pts = TransportStreamDemuxer.timestamp(b, i + 9)
                if best == nil || TransportStreamDemuxer.unwrap(pts, from: best!) > 0 { best = pts }
            }
            i += 1
        }
        guard let best, let first = firstPTS[0] else { return nil }
        return TransportStreamDemuxer.unwrap(best, from: first) * 100_000 / 9
    }

    // MARK: - Lesen

    public func nextPacket() async throws -> MediaPacket? {
        while ready.isEmpty, !finished { try await readChunk() }
        return ready.isEmpty ? nil : ready.removeFirst()
    }

    private func readChunk() async throws {
        let seg = segments[segmentIndex]
        if position >= seg.end {
            try await nextSegment()
            return
        }
        let count = Int(min(Int64(64 * 2048), seg.end - position))
        let b = try await reader.read(at: position, count: count)
        if b.isEmpty { try await nextSegment(); return }
        let used = parse(b, base: position, atEnd: position + Int64(b.count) >= seg.end)
        position += Int64(max(used, 1))
    }

    private func nextSegment() async throws {
        guard segmentIndex + 1 < segments.count else {
            flushAll()
            finished = true
            return
        }
        let contiguous = segments[segmentIndex + 1].start == segments[segmentIndex].end
        segmentIndex += 1
        position = segments[segmentIndex].start
        if !contiguous, !segments[segmentIndex].nahtlos { resetStreams(awaitKeyframe: true) }
    }

    /// Zerlegt Packs und PES; gibt die verbrauchten Bytes zurueck (unvollstaendiges Ende bleibt liegen).
    private func parse(_ b: [UInt8], base: Int64, atEnd: Bool) -> Int {
        var i = 0
        let n = b.count
        while i + 4 <= n {
            guard b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 else {
                // Gleichlauf verloren: naechsten Pack-Header suchen
                var k = i + 1
                while k + 4 <= n, !(b[k] == 0 && b[k + 1] == 0 && b[k + 2] == 1 && b[k + 3] == 0xBA) { k += 1 }
                if k + 4 > n { return atEnd ? n : max(i, n - 3) }
                i = k
                continue
            }
            let code = b[i + 3]
            switch code {
            case 0xBA:
                guard i + 14 <= n else { return atEnd ? n : i }
                if b[i + 4] >> 6 == 1 { i += 14 + Int(b[i + 13] & 7) } else { i += 12 }   // MPEG-2 bzw. MPEG-1
            case 0xB9:
                i += 4
            case 0xBB...0xFF:
                guard i + 6 <= n else { return atEnd ? n : i }
                let len = Int(b[i + 4]) << 8 | Int(b[i + 5])
                guard i + 6 + len <= n else { return atEnd ? n : i }
                handlePES(code, b[(i + 6)..<(i + 6 + len)], offset: base + Int64(i))
                i += 6 + len
            default:
                i += 1
            }
        }
        return atEnd ? n : i
    }

    private func handlePES(_ id: UInt8, _ body: ArraySlice<UInt8>, offset: Int64) {
        if id == 0xBF {
            // NAV-Pack: PCI (Teilstrom 0), vobu_s_ptm bei Byte 0x0C der PCI
            let s = body.startIndex
            if body.count > 0x11, body[s] == 0 {
                let ptm = Int64(body[s + 0x0D]) << 24 | Int64(body[s + 0x0E]) << 16 | Int64(body[s + 0x0F]) << 8 | Int64(body[s + 0x10])
                if firstPTS[segmentIndex] == nil, ptm != 0 { firstPTS[segmentIndex] = ptm }  // 0: nicht gesetzt, dann der erste PTS
            }
            return
        }
        guard id == 0xBD || (0xC0...0xEF).contains(id) else { return }
        guard let pes = Self.pesHeader(body) else { return }
        var payload = body[(body.startIndex + pes.headerLength)...]
        var key = UInt64(id)
        if id == 0xBD {
            guard let sub = payload.first else { return }
            key = 0xBD00 | UInt64(sub)
            let skip: Int
            switch sub {
            case 0x20...0x3F: skip = 1
            case 0x80...0x8F: skip = 4
            case 0xA0...0xA7:
                skip = 7
                if probing, probe.lpcm[key] == nil, payload.count > 6 {
                    let p = payload.startIndex, f = payload[p + 5]
                    probe.lpcm[key] = (Int(f & 7) + 1, (f >> 4) & 3 == 1 ? 96000 : 48000, [16, 20, 24, 0][Int(f >> 6)])
                }
            default: return
            }
            guard payload.count > skip else { return }
            payload = payload.dropFirst(skip)
        }
        if streams[key] == nil {
            // Nach der Probe kommen keine Spuren mehr dazu; mit `onlyDeclared` nur Video und erklaerte Spuren
            guard probing else { return }
            if options.onlyDeclared, key & 0xF0 != 0xE0 || key > 0xFF, !options.declared.contains(where: { $0.number == key }) { return }
            guard let s = Stream(key: key) else { return }
            streams[key] = s
        }
        var time: Nanoseconds?
        if let pts = pes.pts { time = nanoseconds(pts) }
        // Herausnehmen statt kopieren: sonst kopierte `append` den ganzen Puffer (zweite Referenz im Woerterbuch)
        var s = streams.removeValue(forKey: key)!
        s.append(payload, time: time, offset: offset)
        switch s.kind {
        case .video: drainVideo(&s)
        case .audio: drainAudio(&s)
        case .subtitle: drainSubtitle(&s)
        default: s.clear()
        }
        streams[key] = s
    }

    /// PES-Kopf (MPEG-2 oder MPEG-1): Laenge des Kopfs ab Byte 6 und PTS
    static func pesHeader(_ b: ArraySlice<UInt8>) -> (headerLength: Int, pts: Int64?)? {
        let s = b.startIndex
        guard b.count >= 3 else { return nil }
        if b[s] >> 6 == 2 {
            let hl = Int(b[s + 2])
            guard 3 + hl <= b.count else { return nil }
            let pts = b[s + 1] & 0x80 != 0 && hl >= 5 ? TransportStreamDemuxer.timestamp(b, s + 3) : nil
            return (3 + hl, pts)
        }
        // MPEG-1: Fuellbytes 0xFF, optional STD-Puffer (01xx), dann 0010 PTS, 0011 PTS+DTS oder 0x0F
        var i = s
        while i < b.endIndex, b[i] == 0xFF { i += 1 }
        if i < b.endIndex, b[i] >> 6 == 1 { i += 2 }
        guard i < b.endIndex else { return nil }
        if b[i] >> 4 == 2, i + 5 <= b.endIndex { return (i + 5 - s, TransportStreamDemuxer.timestamp(b, i)) }
        if b[i] >> 4 == 3, i + 10 <= b.endIndex { return (i + 10 - s, TransportStreamDemuxer.timestamp(b, i)) }
        return (i + 1 - s, nil)
    }

    private func nanoseconds(_ pts: Int64) -> Nanoseconds {
        let seg = segments[segmentIndex]
        let base = firstPTS[segmentIndex] ?? {
            firstPTS[segmentIndex] = pts
            return pts
        }()
        return seg.time + TransportStreamDemuxer.unwrap(pts, from: base) * 100_000 / 9
    }

    private func flushAll() {
        for k in streams.keys.sorted() {
            var s = streams[k]!
            if s.kind == .video {
                drainVideo(&s, final: true)
            } else if s.kind == .audio {
                drainAudio(&s)
            }
            s.clear()
            streams[k] = s
        }
    }

    private func resetStreams(awaitKeyframe: Bool) {
        for k in streams.keys {
            streams[k]!.clear()
            streams[k]!.awaitKeyframe = awaitKeyframe
        }
    }

    // MARK: - Elementarstroeme

    private struct Stream {
        let key: UInt64
        let kind: TrackKind
        let codecID: String
        var buffer: [UInt8] = []
        /// Strom-Position von buffer[0]
        var bufferStart: Int64 = 0
        var total: Int64 = 0
        /// Zeitmarken der PES: gelten fuer die erste Einheit, die in [start, end) beginnt
        var marks: [(start: Int64, end: Int64, time: Nanoseconds)] = []
        var offsets: [(start: Int64, offset: Int64)] = []
        var nextTime: Nanoseconds?
        var lpcmBits = 16
        var awaitKeyframe = false
        // Video
        var scan = 0
        var auStart: Int?
        var auPicture: (tr: Int, type: Int, time: Nanoseconds?, offset: Int64, fields: Int)?
        /// Sequenz-Erweiterung: progressive_sequence (dann zaehlt repeat_first_field ganze Bilder)
        var progressiveSequence = false
        var gop: [VideoUnit] = []
        var gopEnd: Nanoseconds?
        var frameDuration: Nanoseconds = 40_000_000
        var dropLeadingB = false

        init?(key: UInt64) {
            self.key = key
            switch key {
            case 0xE0...0xEF: kind = .video; codecID = "V_MPEG2"
            case 0xC0...0xDF: kind = .audio; codecID = "A_MPEG/L2"
            case 0xBD80...0xBD87: kind = .audio; codecID = "A_AC3"
            case 0xBD88...0xBD8F: kind = .audio; codecID = "A_DTS"
            case 0xBDA0...0xBDA7: kind = .audio; codecID = "A_PCM/INT/BIG"
            case 0xBD20...0xBD3F: kind = .subtitle; codecID = "S_VOBSUB"
            default: return nil
            }
        }

        mutating func append(_ p: ArraySlice<UInt8>, time: Nanoseconds?, offset: Int64) {
            if let time { marks.append((total, total + Int64(p.count), time)) }
            offsets.append((total, offset))
            if offsets.count > 64 { offsets.removeFirst(offsets.count - 64) }
            buffer.append(contentsOf: p)
            total += Int64(p.count)
        }

        /// Zeitmarke fuer eine Einheit, die an Strom-Position `pos` beginnt
        mutating func takeMark(at pos: Int64) -> Nanoseconds? {
            while let m = marks.first, m.end <= pos { marks.removeFirst() }
            guard let m = marks.first, m.start <= pos else { return nil }
            marks.removeFirst()
            return m.time
        }

        func sourceOffset(at pos: Int64) -> Int64 {
            offsets.last { $0.start <= pos }?.offset ?? offsets.first?.offset ?? 0
        }

        mutating func consume(_ n: Int) {
            guard n > 0 else { return }
            buffer.removeFirst(min(n, buffer.count))
            bufferStart += Int64(n)
            scan = max(0, scan - n)
            if let a = auStart { auStart = a - n }
        }

        mutating func clear() {
            bufferStart = total
            buffer = []
            marks = []
            scan = 0
            auStart = nil
            auPicture = nil
            gop = []
            gopEnd = nil
            nextTime = nil
        }
    }

    private struct VideoUnit {
        var data: Data
        var tr: Int
        var type: Int
        var time: Nanoseconds?
        var offset: Int64
        /// Angezeigte Halbbilder (2 normal, 3 mit repeat_first_field; bei progressive_sequence 4 bzw. 6)
        var fields = 2
    }

    // MARK: Video

    private func drainVideo(_ s: inout Stream, final: Bool = false) {
        let b = s.buffer
        var i = s.scan
        while i + 3 < b.count {
            guard b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 else {
                i += b[i + 2] > 1 ? 3 : 1
                continue
            }
            let code = b[i + 3]
            if code == 0x00 || code == 0xB3 || code == 0xB8 {
                if code == 0x00, i + 6 > b.count { break }   // Bildkopf noch nicht ganz da
                if code == 0xB3, i + 12 > b.count { break }
                if s.auPicture != nil, let start = s.auStart {
                    finishPicture(&s, data: Data(b[start..<i]))
                    s.auStart = i
                }
                if s.auStart == nil { s.auStart = i }
                if code == 0xB3, probing, probe.sequenceHeader == nil { probe.sequenceHeader = Array(b[i..<(i + 12)]) }
                if code == 0x00 {
                    let tr = Int(b[i + 4]) << 2 | Int(b[i + 5]) >> 6
                    let type = Int(b[i + 5] >> 3) & 7
                    let pos = s.bufferStart + Int64(i)
                    s.auPicture = (tr, type, s.takeMark(at: pos), s.sourceOffset(at: pos), 2)
                    if probing { probe.pictures += 1 }
                }
            } else if code == 0xB5 {
                guard i + 9 <= b.count else { break }
                switch b[i + 4] >> 4 {
                case 1:   // Sequenz-Erweiterung
                    s.progressiveSequence = (b[i + 5] >> 3) & 1 == 1
                case 8 where s.auPicture != nil:   // Bildkodierungs-Erweiterung
                    let tff = b[i + 7] >> 7 == 1, rff = (b[i + 7] >> 1) & 1 == 1, progressive = b[i + 8] >> 7 == 1
                    s.auPicture!.fields = s.progressiveSequence ? (rff ? (tff ? 6 : 4) : 2) : (rff ? 3 : 2)
                    if probing {
                        probe.extended += 1
                        if rff { probe.repeatFirstField += 1 }
                        if progressive { probe.progressiveFrames += 1 }
                    }
                default: break
                }
            }
            i += 4
        }
        s.scan = max(i, 0)
        if final, s.auPicture != nil, let start = s.auStart, start < b.count {
            finishPicture(&s, data: Data(b[start...]))
            s.auStart = nil
            finishGOP(&s, next: nil)
        }
        // Verbrauchtes abwerfen
        let keep = s.auStart ?? max(0, s.scan - 3)
        if keep > 1 << 16 || (keep > 0 && keep == b.count) { s.consume(keep) }
    }

    private func finishPicture(_ s: inout Stream, data: Data) {
        guard let p = s.auPicture else { return }
        s.auPicture = nil
        let unit = VideoUnit(data: data, tr: p.tr, type: p.type, time: p.time, offset: p.offset, fields: p.fields)
        if unit.type == 1 {
            if !s.gop.isEmpty { finishGOP(&s, next: unit) }
            if s.awaitKeyframe { s.awaitKeyframe = false; s.dropLeadingB = true }
            s.gop = [unit]
            return
        }
        guard !s.awaitKeyframe, !s.gop.isEmpty else { return }
        // Nach dem Spulen: B-Bilder vor dem I-Bild verweisen auf die vorige GOP
        if s.dropLeadingB, unit.type == 3, unit.tr < s.gop[0].tr { return }
        if unit.type != 3 { s.dropLeadingB = false }
        s.gop.append(unit)
    }

    /// Zeiten fuer eine GOP vergeben: Anker ist das I-Bild, Abstand aus dem Anker der naechsten GOP
    private func finishGOP(_ s: inout Stream, next: VideoUnit?) {
        let units = s.gop
        s.gop = []
        guard let first = units.first else { return }
        let nominal = tracks.first { $0.number == s.key }?.defaultDuration ?? s.frameDuration
        let k = first.tr
        // Anker: PTS des I-Bilds; fehlt er (umverpackte Stroeme), das Ende der vorigen GOP oder das erste Bild mit PTS
        let timed = units.first { $0.time != nil }
        guard var anchor = first.time ?? s.gopEnd.map({ $0 + Nanoseconds(k) * nominal })
                ?? timed.map({ $0.time! - Nanoseconds($0.tr - k) * nominal }) else { return }
        // Bilder der GOP in Anzeigereihenfolge; verworfene fuehrende B-Bilder zaehlen mit
        let n = (units.map(\.tr).max() ?? 0) + 1
        var dur = nominal
        if let next, let nt = next.time {
            let span = n - k + next.tr
            if span > 0 {
                let d = (nt - anchor) / Nanoseconds(span)
                if d > nominal * 6 / 10, d < nominal * 16 / 10 { dur = d }
            }
        }
        // 24p-Film: festes Raster weiterfuehren. Die PTS der I-Bilder liegen im 3:2-Raster der Halbbilder und weichen davon
        // um bis zu ein Halbbild ab; neu angesetzt wird nur bei einem echten Sprung (Spulen, Zellwechsel).
        if softTelecine {
            dur = nominal
            if let g = s.gopEnd, first.time != nil, abs(g + Nanoseconds(k) * nominal - anchor) < nominal {
                anchor = g + Nanoseconds(k) * nominal
            }
        }
        s.frameDuration = dur
        // Wiederholte Halbbilder ohne 3:2-Film (gemischtes Material): Zeiten aus den Halbbildern, nicht gleichmaessig
        if !softTelecine, units.contains(where: { $0.fields != 2 }) {
            let half = nominal / 2
            var fields = [Int: Int]()
            for u in units { fields[u.tr] = u.fields }
            func offset(_ tr: Int) -> Nanoseconds {
                let range = tr >= k ? Array(k..<tr) : Array(tr..<k)
                let sum = range.reduce(0) { $0 + (fields[$1] ?? 2) }
                return Nanoseconds(tr >= k ? sum : -sum) * half
            }
            for u in units {
                ready.append(MediaPacket(track: s.key, timestamp: anchor + offset(u.tr), decodeTimestamp: nil,
                                         duration: Nanoseconds(u.fields) * half, isKeyframe: u.type == 1, isInvisible: false,
                                         isDiscardable: false, frames: [u.data], offset: u.offset, fromBlockGroup: false))
            }
            s.gopEnd = anchor + offset(n)
            return
        }
        for u in units {
            let t = anchor + Nanoseconds(u.tr - k) * dur
            ready.append(MediaPacket(track: s.key, timestamp: t, decodeTimestamp: nil, duration: dur, isKeyframe: u.type == 1,
                                     isInvisible: false, isDiscardable: false, frames: [u.data], offset: u.offset,
                                     fromBlockGroup: false))
        }
        s.gopEnd = anchor + Nanoseconds(n - k) * dur
    }

    // MARK: Audio

    private func drainAudio(_ s: inout Stream) {
        var i = 0
        let b = s.buffer
        switch s.codecID {
        case "A_AC3", "A_DTS":
            let ac3 = s.codecID == "A_AC3"
            while i + 16 <= b.count {
                let sync = ac3 ? (b[i] == 0x0B && b[i + 1] == 0x77) : (b[i] == 0x7F && b[i + 1] == 0xFE && b[i + 2] == 0x80 && b[i + 3] == 0x01)
                guard sync else { i += 1; continue }
                let head = Data(b[i..<(i + 16)])
                var size = 0, samples = 0, rate = 48000
                if ac3, let h = AC3Header.parse(head) {
                    size = h.frameSize; samples = h.samplesPerFrame; rate = h.sampleRate
                } else if !ac3, let h = DTSFrameHeader.parse(head) {
                    size = h.frameSize; samples = h.blocks * 32; rate = h.sampleRate
                }
                guard size > 0 else { i += 1; continue }
                guard i + size <= b.count else { break }
                let frame = Data(b[i..<(i + size)])
                emitAudio(&s, frame, at: s.bufferStart + Int64(i), duration: Nanoseconds(samples) * 1_000_000_000 / Nanoseconds(max(rate, 1)))
                i += size
            }
        case "A_PCM/INT/BIG", "A_PCM/DVD":
            let t = tracks.first { $0.number == s.key }
            let ch = t?.audio?.channels ?? probe.lpcm[s.key]?.channels ?? 2
            let rate = Int(t?.audio?.samplingFrequency ?? Double(probe.lpcm[s.key]?.rate ?? 48000))
            // 20/24 Bit: Gruppen zu zwei Abtastwerten (2 × 20 Bit = 5 Byte, 2 × 24 = 6 Byte je Kanal)
            let groupBytes = s.lpcmBits == 16 ? 2 * ch : s.lpcmBits * 2 * ch / 8
            let groupSamples = s.lpcmBits == 16 ? 1 : 2
            let usable = b.count / groupBytes * groupBytes
            if usable > 0 {
                let samples = usable / groupBytes * groupSamples
                emitAudio(&s, Data(b[0..<usable]), at: s.bufferStart, duration: Nanoseconds(samples) * 1_000_000_000 / Nanoseconds(rate))
                i = usable
            }
        default:
            // MPEG-Audio und anderes: PES-Inhalt unzerlegt, die Engine spielt es nicht
            if !b.isEmpty { emitAudio(&s, Data(b), at: s.bufferStart, duration: 0) }
            i = b.count
        }
        s.consume(i)
    }

    private func emitAudio(_ s: inout Stream, _ frame: Data, at pos: Int64, duration: Nanoseconds) {
        let mark = s.takeMark(at: pos)
        guard let t = mark ?? s.nextTime else { return }   // vor der ersten Zeitmarke: verwerfen
        s.nextTime = t + duration
        if probing, s.kind == .audio, probe.firstFrames[s.key] == nil { probe.firstFrames[s.key] = frame }
        ready.append(MediaPacket(track: s.key, timestamp: t, decodeTimestamp: nil, duration: duration > 0 ? duration : nil,
                                 isKeyframe: true, isInvisible: false, isDiscardable: false, frames: [frame],
                                 offset: s.sourceOffset(at: pos), fromBlockGroup: false))
    }

    // MARK: Untertitel

    private func drainSubtitle(_ s: inout Stream) {
        var i = 0
        let b = s.buffer
        while i + 2 <= b.count {
            let size = Int(b[i]) << 8 | Int(b[i + 1])
            guard size >= 4 else { i = b.count; break }
            guard i + size <= b.count else { break }
            let pos = s.bufferStart + Int64(i)
            if let t = s.takeMark(at: pos) {
                ready.append(MediaPacket(track: s.key, timestamp: t, decodeTimestamp: nil, duration: nil, isKeyframe: true,
                                         isInvisible: false, isDiscardable: false, frames: [Data(b[i..<(i + size)])],
                                         offset: s.sourceOffset(at: pos), fromBlockGroup: false))
            }
            i += size
        }
        s.consume(i)
    }

    // MARK: - Spulen

    public func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds {
        let target = max(0, time)
        var offset: Int64
        if let ep = options.entryPoints.last(where: { $0.time <= target }) ?? options.entryPoints.first {
            offset = ep.offset
            // Feinspulen: VOBUs ab dem Einstiegspunkt, solange ihr Anfang vor dem Ziel liegt
            if let start = options.vobuOffsets.firstIndex(where: { $0 >= offset }) {
                var k = start
                while k + 1 < options.vobuOffsets.count, k - start < 40 {
                    let cand = options.vobuOffsets[k + 1]
                    guard let t = try await navTime(at: cand), t <= target else { break }
                    offset = cand
                    k += 1
                }
            }
        } else {
            offset = try await bisect(target: target - 1_000_000_000)
        }
        let seg = segments.lastIndex { $0.start <= offset } ?? 0
        try await reposition(segment: seg, offset: max(offset, segments[seg].start))
        resetStreams(awaitKeyframe: true)
        return try await navTime(at: position) ?? target
    }

    private func reposition(segment: Int, offset: Int64) async throws {
        segmentIndex = segment
        position = offset
        ready = []
        finished = false
        if firstPTS[segment] == nil, let ptm = try await navPTM(at: segments[segment].start) { firstPTS[segment] = ptm }
        resetStreams(awaitKeyframe: true)
    }

    /// `vobu_s_ptm` eines NAV-Packs an `offset` (DVD), sonst der erste Video-PTS dort
    private func navPTM(at offset: Int64) async throws -> Int64? {
        let b = try await reader.read(at: offset, count: 32 << 10)
        var i = 0
        while i + 14 < b.count {
            guard b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 else { i += 1; continue }
            let code = b[i + 3]
            if code == 0xBA { i += b[i + 4] >> 6 == 1 ? 14 + Int(b[i + 13] & 7) : 12; continue }
            if code < 0xBB { i += 4; continue }
            let len = Int(b[i + 4]) << 8 | Int(b[i + 5])
            if code == 0xBF, i + 6 + 0x11 <= b.count, b[i + 6] == 0 {
                let p = i + 6
                let ptm = Int64(b[p + 0x0D]) << 24 | Int64(b[p + 0x0E]) << 16 | Int64(b[p + 0x0F]) << 8 | Int64(b[p + 0x10])
                // 0 gilt als nicht gesetzt (Autorenwerkzeuge, Pruefmedien des Servers): dann der erste Video-PTS dahinter
                if ptm != 0 { return ptm }
            }
            if (0xE0...0xEF).contains(code), let h = Self.pesHeader(b[(i + 6)..<min(b.count, i + 6 + len)]), let pts = h.pts { return pts }
            i += 6 + len
        }
        return nil
    }

    private func navTime(at offset: Int64) async throws -> Nanoseconds? {
        let seg = segments.lastIndex { $0.start <= offset } ?? 0
        guard let ptm = try await navPTM(at: offset) else { return nil }
        if firstPTS[seg] == nil, let p = try await navPTM(at: segments[seg].start) { firstPTS[seg] = p }
        guard let base = firstPTS[seg] else { return nil }
        return segments[seg].time + TransportStreamDemuxer.unwrap(ptm, from: base) * 100_000 / 9
    }

    /// Ohne Index: Bisektion nach dem Video-PTS
    private func bisect(target: Nanoseconds) async throws -> Int64 {
        guard let seg = segments.lastIndex(where: { $0.time <= target }) else { return segments[0].start }
        var lo = segments[seg].start, hi = segments[seg].end
        for _ in 0..<40 where hi - lo > 1 << 20 {
            let mid = (lo + hi) / 2 / 2048 * 2048
            guard let at = try await packStart(near: mid), let t = try await navTime(at: at) else { hi = mid; continue }
            if t <= target { lo = at } else { hi = mid }
        }
        return try await packStart(near: lo) ?? lo
    }

    private func packStart(near offset: Int64) async throws -> Int64? {
        let b = try await reader.read(at: offset, count: 64 << 10)
        var i = 0
        while i + 4 < b.count {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1, b[i + 3] == 0xBA { return offset + Int64(i) }
            i += 1
        }
        return nil
    }
}

public enum PSError: Error, CustomStringConvertible, Sendable {
    case noPackHeader
    public var description: String {
        switch self {
        case .noPackHeader: "Kein MPEG-Program-Stream (Pack-Header 0x000001BA fehlt)"
        }
    }
}
