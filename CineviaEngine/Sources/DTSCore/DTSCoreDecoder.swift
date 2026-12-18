import Foundation

/// Huffman tree from a table of annex D.5. Nodes in pairs; an entry > 0 is the next node,
/// < 0 a leaf with value `~e - 256`, 0 an invalid code.
final class DTSHuffman: Sendable {
    let nodes: [Int32]

    init(_ triples: [Int32]) {
        var n: [Int32] = [0, 0]
        for k in stride(from: 0, to: triples.count, by: 3) {
            let value = triples[k], length = Int(triples[k + 1]), code = Int(triples[k + 2])
            var node = 0
            for b in stride(from: length - 1, through: 0, by: -1) {
                let idx = node * 2 + (code >> b) & 1
                if b == 0 {
                    n[idx] = ~(value + 256)
                } else {
                    if n[idx] == 0 {
                        n[idx] = Int32(n.count / 2)
                        n.append(contentsOf: [0, 0])
                    }
                    node = Int(n[idx])
                }
            }
        }
        nodes = n
    }

    /// nil for an invalid code
    @inline(__always) func decode(_ r: inout DTSBits) -> Int? {
        var node = 0
        while true {
            let e = nodes[node * 2 + r.bit()]
            if e < 0 { return Int(~e) - 256 }
            if e == 0 { return nil }
            node = Int(e)
        }
    }

    static let all: [String: DTSHuffman] = Dictionary(uniqueKeysWithValues:
        zip(DTSTables.huffmanNames, DTSTables.huffman.map(DTSHuffman.init)))
    static func named(_ names: [String]) -> [DTSHuffman] { names.map { all[$0]! } }

    static let tmode = named(["A4", "B4", "C4", "D4"])
    static let scales = named(["SA129", "SB129", "SC129", "SD129", "SE129"])
    static let abits = named(["A12", "B12", "C12", "D12", "E12"])
    /// Index ABITS - 1 (1...10), then SEL
    static let audio: [[DTSHuffman]] = [
        named(["A3"]), named(["A5", "B5", "C5"]), named(["A7", "B7", "C7"]), named(["A9", "B9", "C9"]),
        named(["A13", "B13", "C13"]),
        named(["A17", "B17", "C17", "D17", "E17", "F17", "G17"]),
        named(["A25", "B25", "C25", "D25", "E25", "F25", "G25"]),
        named(["A33", "B33", "C33", "D33", "E33", "F33", "G33"]),
        named(["A65", "B65", "C65", "D65", "E65", "F65", "G65"]),
        named(["A129", "B129", "C129", "D129", "E129", "F129", "G129"]),
    ]
}

/// The two VQ tables from D.10 that the public standard does not print. Without them the
/// decoder decodes ADPCM subbands without prediction and leaves the high-frequency VQ subbands silent.
public struct DTSCodebooks: Sendable {
    /// D.10.1: 4096 vectors of 4 prediction coefficients (already as floating point)
    public var adpcm: [Float]?
    /// D.10.2: 1024 vectors of 32 samples (already as floating point, before the scale factor)
    public var highFrequency: [Float]?

    public init(adpcm: [Float]? = nil, highFrequency: [Float]? = nil) {
        self.adpcm = adpcm.flatMap { $0.count == 4096 * 4 ? $0 : nil }
        self.highFrequency = highFrequency.flatMap { $0.count == 1024 * 32 ? $0 : nil }
    }
}

public enum DTSDecodeError: Error, Equatable {
    case unsupportedLayout(amode: Int)
    case invalidCode(String)
    case truncated
}

/// DTS Coherent Acoustics core (ETSI TS 102 114, section 5 and annex C), up to 5.1 at 48 kHz.
/// Extensions (XCH, X96, XLL/DTS-HD) are skipped. Output: Float32 interleaved in the order
/// of the CoreAudio channel bitmap (L R C LFE Ls Rs Cs), value range about -1...1.
public final class DTSCoreDecoder {
    public struct Statistics: Sendable, Equatable {
        public var frames = 0
        public var samples = 0
        public var dsyncErrors = 0
        /// Block codes outside the value range (levels^4); reading continues anyway
        public var blockCodeErrors = 0
        public var invalidFrames = 0
        /// Subbands with ADPCM whose coefficients were missing (decoded without prediction)
        public var adpcmWithoutTable = 0
        public var adpcmSubbands = 0
        /// High-frequency VQ subbands that stayed silent without a table
        public var hfvqWithoutTable = 0
        public var hfvqSubbands = 0
        public var decodeNanoseconds: UInt64 = 0
        public var jointChannels = 0
        public var adpcmBySubband = [Int](repeating: 0, count: 32)
        public var huffmanBands = 0, blockBands = 0, plainBands = 0
    }

    public private(set) var statistics = Statistics()
    public private(set) var header: DTSFrameHeader?
    /// Last error (diagnostics)
    public private(set) var lastError: String?
    let codebooks: DTSCodebooks
    /// Without the ADPCM table, estimate the predictor from the history (otherwise only the residual signal)
    let estimatePredictor: Bool
    /// Fully standard-compliant only with both VQ tables
    public var hasAllTables: Bool { codebooks.adpcm != nil && codebooks.highFrequency != nil }

    // State per main channel (up to 5)
    static let maxPrimary = 5
    static let subbandStride = 4 + 32      // 4 values of history, up to 32 subband samples per subframe
    private var subbands: [Float]          // [ch][sb][stride]
    private var qmfX: [Float]              // [ch][512]
    private var longHistory = [Float](repeating: 0, count: maxPrimary * 32 * historyLength)
    private var qmfZ: [Float]              // [ch][64]
    private var lfeHistory = [Float](repeating: 0, count: 8)
    private var pcm: [Float] = []          // [ch][samples] planar for one frame

    // Side information per subframe
    private var nSUBS = [Int](repeating: 0, count: maxPrimary)
    private var nVQSUB = [Int](repeating: 0, count: maxPrimary)
    private var joinx = [Int](repeating: 0, count: maxPrimary)
    private var thuff = [Int](repeating: 0, count: maxPrimary)
    private var shuff = [Int](repeating: 0, count: maxPrimary)
    private var bhuff = [Int](repeating: 0, count: maxPrimary)
    private var sel = [Int](repeating: 0, count: maxPrimary * 26)
    private var adj = [Float](repeating: 1, count: maxPrimary * 10)
    private var pmode = [Bool](repeating: false, count: maxPrimary * 32)
    private var pvq = [Int](repeating: -1, count: maxPrimary * 32)
    private var abits = [Int](repeating: 0, count: maxPrimary * 32)
    private var tmode = [Int](repeating: 0, count: maxPrimary * 32)
    private var scale0 = [Float](repeating: 0, count: maxPrimary * 32)
    private var scale1 = [Float](repeating: 0, count: maxPrimary * 32)
    private var joinScale = [Float](repeating: 0, count: maxPrimary * 32)

    /// Estimated predictor damped (a_k * gamma^k) and the prediction limited to factor * the largest magnitude of the
    /// history. Undamped it built up in loud scenes (Blade Runner 1:40:00: peak 3.8 instead of 0.95,
    /// 28 344 values above full scale, audible as crackling); gamma 0.9 and factor 0.5: no clipping, SNR
    /// 3 to 5 dB better (docs/spike-8-dts.md). Measurement: DTS_ATTENUATION=<gamma>, DTS_LIMITING=<faktor> (0 = off).
    let attenuation: Double
    let clipLimit: Float

    public init(codebooks: DTSCodebooks = DTSCodebooks(), estimatePredictor: Bool = true) {
        self.codebooks = codebooks
        self.estimatePredictor = estimatePredictor
        let env = ProcessInfo.processInfo.environment
        attenuation = env["DTS_ATTENUATION"].flatMap(Double.init) ?? 0.9
        clipLimit = env["DTS_LIMITING"].flatMap(Float.init) ?? 0.5
        subbands = [Float](repeating: 0, count: Self.maxPrimary * 32 * Self.subbandStride)
        qmfX = [Float](repeating: 0, count: Self.maxPrimary * 512)
        qmfZ = [Float](repeating: 0, count: Self.maxPrimary * 64)
    }

    /// Output channels in bitmap order for a header
    public static func outputChannels(_ h: DTSFrameHeader) -> [Int]? {
        guard h.amode < DTSFrameHeader.layouts.count else { return nil }
        var ch = DTSFrameHeader.layouts[h.amode].map(\.rawValue)
        if h.hasLFE { ch.append(DTSChannel.lfe.rawValue) }
        return ch.sorted()
    }

    /// CoreAudio channel bitmap (kAudioChannelBit_*) of the output
    public static func channelBitmap(_ h: DTSFrameHeader) -> UInt32 {
        (outputChannels(h) ?? []).reduce(0) { $0 | 1 << UInt32($1) }
    }

    public func reset() {
        for i in subbands.indices { subbands[i] = 0 }
        for i in qmfX.indices { qmfX[i] = 0 }
        for i in qmfZ.indices { qmfZ[i] = 0 }
        for i in lfeHistory.indices { lfeHistory[i] = 0 }
        for i in longHistory.indices { longHistory[i] = 0 }
    }

    /// Decodes all core frames of a packet and appends the samples interleaved to `out`.
    /// Substreams of the DTS-HD extension (sync 0x64582025) are skipped. Result: sample instants.
    @discardableResult
    public func decode(_ data: Data, into out: inout [Float]) -> Int {
        let t0 = DispatchTime.now().uptimeNanoseconds
        defer { statistics.decodeNanoseconds += DispatchTime.now().uptimeNanoseconds - t0 }
        return data.withUnsafeBytes { raw -> Int in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            var i = 0, total = 0
            while i + 16 <= raw.count {
                if let n = DTSFrameHeader.substreamSize(p + i, count: raw.count - i), n > 0 {
                    i += n
                    continue
                }
                guard let h = DTSFrameHeader.parse(p + i, count: raw.count - i) else {
                    i += 1
                    continue
                }
                let size = min(h.frameSize, raw.count - i)
                do {
                    total += try decodeFrame(h, p + i, count: size, into: &out)
                } catch {
                    statistics.invalidFrames += 1
                    lastError = "Frame \(statistics.frames + statistics.invalidFrames) at byte \(i): \(error)"
                }
                i += max(size, 1)
            }
            return total
        }
    }

    // MARK: - Frame

    private func decodeFrame(_ h: DTSFrameHeader, _ p: UnsafePointer<UInt8>, count: Int, into out: inout [Float]) throws -> Int {
        guard let layout = h.primaryChannels, h.amode < DTSFrameHeader.layouts.count else {
            throw DTSDecodeError.unsupportedLayout(amode: h.amode)
        }
        if let old = header, old.amode != h.amode || old.lff != h.lff || old.sampleRate != h.sampleRate { reset() }
        header = h
        var r = DTSBits(p, count: count, bitOffset: h.headerBits)

        // 5.4.3 Primary Audio Coding Header
        let nSUBFS = r.read(4) + 1
        let nPCHS = r.read(3) + 1
        guard nPCHS <= Self.maxPrimary, nPCHS >= layout else { throw DTSDecodeError.unsupportedLayout(amode: h.amode) }
        for ch in 0..<nPCHS { nSUBS[ch] = r.read(5) + 2 }
        for ch in 0..<nPCHS { nVQSUB[ch] = r.read(5) + 1 }
        for ch in 0..<nPCHS { joinx[ch] = r.read(3); if joinx[ch] > 0 { statistics.jointChannels += 1 } }
        for ch in 0..<nPCHS { thuff[ch] = r.read(2) }
        for ch in 0..<nPCHS { shuff[ch] = r.read(3) }
        for ch in 0..<nPCHS { bhuff[ch] = r.read(3) }
        for ch in 0..<nPCHS { sel[ch * 26] = r.read(1) }
        for n in 1..<5 { for ch in 0..<nPCHS { sel[ch * 26 + n] = r.read(2) } }
        for n in 5..<10 { for ch in 0..<nPCHS { sel[ch * 26 + n] = r.read(3) } }
        for ch in 0..<nPCHS { for n in 10..<26 { sel[ch * 26 + n] = 0 } }
        for ch in 0..<nPCHS { for n in 0..<10 { adj[ch * 10 + n] = 1 } }
        let adjTable: [Float] = [1.0, 1.125, 1.25, 1.4375]
        let huffmanSel = [1, 3, 3, 3, 3, 7, 7, 7, 7, 7]  // SEL smaller than this value: Huffman
        for n in 0..<10 {
            for ch in 0..<nPCHS where sel[ch * 26 + n] < huffmanSel[n] {
                adj[ch * 10 + n] = adjTable[r.read(2)]
            }
        }
        if h.crcPresent { _ = r.read(16) }
        for ch in 0..<nPCHS {
            guard shuff[ch] != 7, bhuff[ch] != 7, nSUBS[ch] <= 32 else { throw DTSDecodeError.invalidCode("header") }
            if joinx[ch] > 0, joinx[ch] - 1 >= ch { throw DTSDecodeError.invalidCode("JOINX") }
        }

        if !h.predictorHistory {
            for i in subbands.indices where i % Self.subbandStride < 4 { subbands[i] = 0 }
        }

        let frameSamples = h.samplesPerFrame
        let channels = Self.outputChannels(h)!
        let outCount = channels.count
        let planes = layout + (h.hasLFE ? 1 : 0)
        if pcm.count < planes * frameSamples { pcm = [Float](repeating: 0, count: planes * frameSamples) }
        var written = 0

        for _ in 0..<nSUBFS {
            let n = try decodeSubframe(h, &r, nPCHS: nPCHS, primary: layout, offset: written, frameSamples: frameSamples)
            written += n
            if written > frameSamples { throw DTSDecodeError.truncated }
        }
        if r.overrun { throw DTSDecodeError.truncated }

        // Interleave in bitmap order
        let streamOrder = DTSFrameHeader.layouts[h.amode].map(\.rawValue) + (h.hasLFE ? [DTSChannel.lfe.rawValue] : [])
        let plane = channels.map { c in streamOrder.firstIndex(of: c)! }
        let base = out.count
        out.append(contentsOf: repeatElement(0, count: written * outCount))
        out.withUnsafeMutableBufferPointer { o in
            pcm.withUnsafeBufferPointer { src in
                for (k, pl) in plane.enumerated() {
                    let s = src.baseAddress! + pl * frameSamples
                    var d = o.baseAddress! + base + k
                    for i in 0..<written {
                        d.pointee = s[i]
                        d += outCount
                    }
                }
            }
        }
        statistics.frames += 1
        statistics.samples += written
        return written
    }

    // MARK: - Subframe (5.5, 5.6)

    private func decodeSubframe(_ h: DTSFrameHeader, _ r: inout DTSBits, nPCHS: Int, primary: Int, offset: Int,
                                frameSamples: Int) throws -> Int {
        let nSSC = r.read(2) + 1
        _ = r.read(3) // PSC
        let stride = Self.subbandStride
        for ch in 0..<nPCHS { for n in 0..<32 { pmode[ch * 32 + n] = n < nSUBS[ch] && r.bit() == 1 } }
        for ch in 0..<nPCHS {
            for n in 0..<nSUBS[ch] where pmode[ch * 32 + n] {
                pvq[ch * 32 + n] = r.read(12)
            }
        }
        // ABITS
        for ch in 0..<nPCHS {
            let top = min(nVQSUB[ch], nSUBS[ch])
            for n in 0..<32 {
                guard n < top else { abits[ch * 32 + n] = 0; continue }
                switch bhuff[ch] {
                case 5: abits[ch * 32 + n] = r.read(4)
                case 6: abits[ch * 32 + n] = r.read(5)
                default:
                    guard let v = DTSHuffman.abits[bhuff[ch]].decode(&r) else { throw DTSDecodeError.invalidCode("ABITS") }
                    abits[ch * 32 + n] = v
                }
                if abits[ch * 32 + n] > 26 { throw DTSDecodeError.invalidCode("ABITS") }
            }
        }
        // TMODE
        for ch in 0..<nPCHS {
            for n in 0..<32 { tmode[ch * 32 + n] = 0 }
            guard nSSC > 1 else { continue }
            for n in 0..<min(nVQSUB[ch], nSUBS[ch]) where abits[ch * 32 + n] > 0 {
                guard let v = DTSHuffman.tmode[thuff[ch]].decode(&r) else { throw DTSDecodeError.invalidCode("TMODE") }
                tmode[ch * 32 + n] = v
            }
        }
        // SCALES
        for ch in 0..<nPCHS {
            let table = shuff[ch] == 6 ? DTSTables.rms7 : DTSTables.rms6
            var sum = 0
            func next() throws -> Float {
                switch shuff[ch] {
                case 5: sum = r.read(6)
                case 6: sum = r.read(7)
                default:
                    guard let d = DTSHuffman.scales[shuff[ch]].decode(&r) else { throw DTSDecodeError.invalidCode("SCALES") }
                    sum += d
                }
                return Float(table[max(0, min(sum, table.count - 1))])
            }
            for n in 0..<32 { scale0[ch * 32 + n] = 0; scale1[ch * 32 + n] = 0 }
            let top = min(nVQSUB[ch], nSUBS[ch])
            for n in 0..<top where abits[ch * 32 + n] > 0 {
                scale0[ch * 32 + n] = try next()
                if tmode[ch * 32 + n] > 0 { scale1[ch * 32 + n] = try next() }
            }
            if nVQSUB[ch] < nSUBS[ch] {
                for n in nVQSUB[ch]..<nSUBS[ch] { scale0[ch * 32 + n] = try next() }
            }
        }
        // Joint Intensity
        var joinShuff = [Int](repeating: 0, count: nPCHS)
        for ch in 0..<nPCHS where joinx[ch] > 0 { joinShuff[ch] = r.read(3) }
        for ch in 0..<nPCHS where joinx[ch] > 0 {
            let src = joinx[ch] - 1
            guard nSUBS[ch] < nSUBS[src] else { continue }
            for n in nSUBS[ch]..<nSUBS[src] {
                var idx: Int
                switch joinShuff[ch] {
                case 5: idx = r.read(6)
                case 6: idx = r.read(7)
                case 7: throw DTSDecodeError.invalidCode("JOIN_SHUFF")
                default:
                    guard let v = DTSHuffman.scales[joinShuff[ch]].decode(&r) else { throw DTSDecodeError.invalidCode("JOIN_SCALES") }
                    idx = v + 64
                }
                joinScale[ch * 32 + n] = DTSTables.joint[max(0, min(idx, 128))]
            }
        }
        if h.dynamicRange { _ = r.read(8) }  // RANGE: dynamic range compression is not applied
        if h.crcPresent { _ = r.read(16) }

        let samples = nSSC * 8
        guard offset + samples * 32 <= frameSamples else { throw DTSDecodeError.truncated }

        // High-frequency VQ (5.6)
        try subbands.withUnsafeMutableBufferPointer { sb in
            for ch in 0..<nPCHS where nVQSUB[ch] < nSUBS[ch] {
                for n in nVQSUB[ch]..<nSUBS[ch] {
                    let index = r.read(10)
                    statistics.hfvqSubbands += 1
                    let s = sb.baseAddress! + (ch * 32 + n) * stride + 4
                    if let vq = codebooks.highFrequency {
                        let scale = scale0[ch * 32 + n]
                        for m in 0..<samples { s[m] = scale * vq[index * 32 + m] }
                    } else {
                        statistics.hfvqWithoutTable += 1
                        for m in 0..<samples { s[m] = 0 }
                    }
                }
            }
            if r.overrun { throw DTSDecodeError.truncated }
        }

        // LFE (5.6)
        var lfe = [Float](repeating: 0, count: 2 * h.lff * nSSC)
        if h.hasLFE {
            for i in lfe.indices { lfe[i] = Float(r.signed(8)) }
            let idx = r.read(8)
            let scale = Float(DTSTables.rms7[min(idx, DTSTables.rms7.count - 1)]) * 0.035
            for i in lfe.indices { lfe[i] *= scale }
        }

        // Subsubframes (5.6 Audio Data)
        let steps = h.rateCode == 0x1F ? DTSTables.stepLossless : DTSTables.stepLossy
        let blockBits = [7, 10, 12, 13, 15, 17, 19]
        let blockLevels = [3, 5, 7, 9, 13, 17, 25]
        let nfeSel = [1, 3, 3, 3, 3, 7, 7, 7, 7, 7]
        var q = [Int](repeating: 0, count: 8)
        for ssf in 0..<nSSC {
            for ch in 0..<nPCHS {
                for n in 0..<min(nVQSUB[ch], nSUBS[ch]) {
                    let fromPoint = abits[ch * 32 + n]
                    if fromPoint == 0 {
                        for m in 0..<8 { q[m] = 0 }
                    } else {
                        let s = sel[ch * 26 + fromPoint - 1]
                        if fromPoint <= 10 && s < nfeSel[fromPoint - 1] {
                            let book = DTSHuffman.audio[fromPoint - 1]
                            guard s < book.count else { throw DTSDecodeError.invalidCode("SEL") }
                            for m in 0..<8 {
                                guard let v = book[s].decode(&r) else { throw DTSDecodeError.invalidCode("AUDIO") }
                                q[m] = v
                            }
                            statistics.huffmanBands += 1
                        } else if fromPoint <= 7 {
                            // Block code: 4 values per code (C.3.2, computation instead of a table)
                            let levels = blockLevels[fromPoint - 1], off = (levels - 1) / 2
                            for blk in 0..<2 {
                                var code = r.read(blockBits[fromPoint - 1])
                                for e in 0..<4 {
                                    q[blk * 4 + e] = code % levels - off
                                    code /= levels
                                }
                                if code != 0 { statistics.blockCodeErrors += 1 }
                            }
                            statistics.blockBands += 1
                        } else {
                            for m in 0..<8 { q[m] = r.signed(fromPoint - 3) }
                            statistics.plainBands += 1
                        }
                    }
                    let step = Float(steps[fromPoint]) / 4_194_304
                    let t = tmode[ch * 32 + n]
                    var scale = step * ((t == 0 || ssf < t) ? scale0[ch * 32 + n] : scale1[ch * 32 + n])
                    if fromPoint >= 1 && fromPoint <= 10 { scale *= adj[ch * 10 + fromPoint - 1] }
                    let base = (ch * 32 + n) * stride + 4 + ssf * 8
                    for m in 0..<8 { subbands[base + m] = scale * Float(q[m]) }
                    if pmode[ch * 32 + n] { inverseADPCM(ch: ch, n: n, at: base, subsubframe: ssf) }
                }
            }
            if ssf == nSSC - 1 || h.syncEverySubsubframe {
                if r.read(16) != 0xFFFF { statistics.dsyncErrors += 1 }
            }
        }
        if r.overrun { throw DTSDecodeError.truncated }

        // Joint intensity (C.3.4) and sum/difference (C.3.5)
        var activeBands = Array(nSUBS.prefix(nPCHS))
        for ch in 0..<nPCHS where joinx[ch] > 0 {
            let src = joinx[ch] - 1
            guard nSUBS[ch] < nSUBS[src] else { continue }
            for n in nSUBS[ch]..<nSUBS[src] {
                let js = joinScale[ch * 32 + n]
                let d = (ch * 32 + n) * stride + 4, s = (src * 32 + n) * stride + 4
                for m in 0..<samples { subbands[d + m] = js * subbands[s + m] }
            }
            activeBands[ch] = nSUBS[src]
        }
        let order = DTSFrameHeader.layouts[h.amode]
        func sumDiff(_ a: DTSChannel, _ b: DTSChannel) {
            guard let x = order.firstIndex(of: a), let y = order.firstIndex(of: b), x < nPCHS, y < nPCHS else { return }
            for n in 0..<max(activeBands[x], activeBands[y]) {
                let i = (x * 32 + n) * stride + 4, k = (y * 32 + n) * stride + 4
                for m in 0..<samples {
                    let l = subbands[i + m], rr = subbands[k + m]
                    subbands[i + m] = l + rr
                    subbands[k + m] = l - rr
                }
            }
            activeBands[x] = max(activeBands[x], activeBands[y]); activeBands[y] = activeBands[x]
        }
        if h.frontSumDifference || h.amode == 3 { sumDiff(.l, .r) }
        if h.surroundSumDifference { sumDiff(.ls, .rs) }

        // QMF synthesis (C.3.6) per main channel
        let coeff = h.perfectReconstruction ? DTSTables.qmfPerfect : DTSTables.qmfLossy
        for ch in 0..<primary {
            synthesize(ch: ch, bands: activeBands[ch], samples: samples, coeff: coeff,
                       out: ch * frameSamples + offset)
        }
        // LFE interpolation (C.3.7)
        if h.hasLFE {
            interpolateLFE(lfe, factor: h.lff == 1 ? 128 : 64, out: primary * frameSamples + offset)
        }
        // History for ADPCM: last 4 values of each subband, for the estimation the last 64
        let hl = Self.historyLength
        for ch in 0..<nPCHS {
            for n in 0..<32 {
                let b = (ch * 32 + n) * stride, h0 = (ch * 32 + n) * hl
                if n >= activeBands[ch] {
                    for k in 0..<stride { subbands[b + k] = 0 }
                    for k in 0..<hl { longHistory[h0 + k] = 0 }
                } else {
                    for k in 0..<(hl - samples) { longHistory[h0 + k] = longHistory[h0 + k + samples] }
                    for k in 0..<samples { longHistory[h0 + hl - samples + k] = subbands[b + 4 + k] }
                    for k in 0..<4 { subbands[b + k] = subbands[b + samples + k] }
                }
            }
        }
        return samples * 32
    }

    // MARK: - ADPCM (C.3.3)

    private func inverseADPCM(ch: Int, n: Int, at base: Int, subsubframe ssf: Int) {
        statistics.adpcmSubbands += 1
        statistics.adpcmBySubband[n] += 1
        var c0: Float = 0, c1: Float = 0, c2: Float = 0, c3: Float = 0
        if let table = codebooks.adpcm {
            let idx = pvq[ch * 32 + n]
            guard idx >= 0 && idx < 4096 else { return }
            c0 = table[idx * 4]; c1 = table[idx * 4 + 1]; c2 = table[idx * 4 + 2]; c3 = table[idx * 4 + 3]
        } else {
            statistics.adpcmWithoutTable += 1
            guard estimatePredictor else { return }
            (c0, c1, c2, c3) = estimatedPredictor(ch: ch, n: n, base: base, subsubframe: ssf)
            if clipLimit > 0 {
                let hl = Self.historyLength, h0 = (ch * 32 + n) * hl
                var limit: Float = 0
                for k in 0..<hl { limit = max(limit, abs(longHistory[h0 + k])) }
                for k in (base - ssf * 8)..<base { limit = max(limit, abs(subbands[k])) }
                limit *= clipLimit
                for m in 0..<8 {
                    let i = base + m
                    let p = c0 * subbands[i - 1] + c1 * subbands[i - 2] + c2 * subbands[i - 3] + c3 * subbands[i - 4]
                    subbands[i] += min(max(p, -limit), limit)
                }
                return
            }
        }
        for m in 0..<8 {
            let i = base + m
            subbands[i] += c0 * subbands[i - 1] + c1 * subbands[i - 2] + c2 * subbands[i - 3] + c3 * subbands[i - 4]
        }
    }

    /// Substitute for the missing table D.10.1: 4th-order predictor estimated backwards from the last
    /// reconstructed values of the subband (autocorrelation, Levinson-Durbin; therefore always stable).
    /// 32 values (21 ms at 48 kHz) worked best; 16/64/128/256 were 0.4 to 5 dB worse
    static let historyLength = 32

    private func estimatedPredictor(ch: Int, n: Int, base: Int, subsubframe ssf: Int) -> (Float, Float, Float, Float) {
        let hl = Self.historyLength
        let current = ssf * 8
        var w = [Double](repeating: 0, count: hl)
        let h0 = (ch * 32 + n) * hl
        // the most recent hl values: end of the long-term history, then the current subframe so far
        for i in 0..<hl {
            let k = i - (hl - current)  // index in the current subframe, negative = history
            w[i] = k >= 0 ? Double(subbands[base - current + k]) : Double(longHistory[h0 + hl + k])
        }
        var r = [Double](repeating: 0, count: 5)
        for lag in 0...4 {
            var acc = 0.0
            for i in lag..<hl { acc += w[i] * w[i - lag] }
            r[lag] = acc
        }
        guard r[0] > 1e-12 else { return (0, 0, 0, 0) }
        r[0] *= 1.0001
        for lag in 1...4 { r[lag] *= exp(-0.5 * pow(0.02 * Double(lag), 2)) }
        // Levinson-Durbin, prediction x[n] = sum a[k] x[n-k]
        var a = [Double](repeating: 0, count: 5)
        var err = r[0]
        for i in 1...4 {
            var acc = r[i]
            for j in 1..<i { acc -= a[j] * r[i - j] }
            let k = acc / err
            guard abs(k) < 1 else { break }
            var na = a
            na[i] = k
            for j in 1..<i { na[j] = a[j] - k * a[i - j] }
            a = na
            err *= 1 - k * k
        }
        if attenuation != 1 { for k in 1...4 { a[k] *= pow(attenuation, Double(k)) } }
        return (Float(a[1]), Float(a[2]), Float(a[3]), Float(a[4]))
    }

    // MARK: - QMF (C.3.6)

    static let cosMod: [Float] = {
        var c = [Float]()
        c.reserveCapacity(544)
        for k in 0..<16 { for i in 0..<16 { c.append(Float(cos(Double((2 * i + 1) * (2 * k + 1)) * .pi / 64))) } }
        for k in 0..<16 { for i in 0..<16 { c.append(Float(cos(Double(i * (2 * k + 1)) * .pi / 32))) } }
        for k in 0..<16 { c.append(Float(0.25 / (2 * cos(Double(2 * k + 1) * .pi / 128)))) }
        for k in 0..<16 { c.append(Float(-0.25 / (2 * sin(Double(2 * k + 1) * .pi / 128)))) }
        return c
    }()

    private func synthesize(ch: Int, bands: Int, samples: Int, coeff: [Float], out: Int) {
        let sbStride = Self.subbandStride
        var xin = [Float](repeating: 0, count: 32)
        var a = [Float](repeating: 0, count: 16), b = [Float](repeating: 0, count: 16)
        Self.cosMod.withUnsafeBufferPointer { cm in
            coeff.withUnsafeBufferPointer { c in
                subbands.withUnsafeBufferPointer { sb in
                    qmfX.withUnsafeMutableBufferPointer { xs in
                        qmfZ.withUnsafeMutableBufferPointer { zs in
                            pcm.withUnsafeMutableBufferPointer { pcmBuf in
                                let x = xs.baseAddress! + ch * 512, z = zs.baseAddress! + ch * 64
                                for t in 0..<samples {
                                    for i in 0..<32 { xin[i] = i < bands ? sb[(ch * 32 + i) * sbStride + 4 + t] : 0 }
                                    var j = 0
                                    for k in 0..<16 {
                                        var s: Float = 0
                                        for i in 0..<16 { s += (xin[2 * i] + xin[2 * i + 1]) * cm[j]; j += 1 }
                                        a[k] = s
                                    }
                                    for k in 0..<16 {
                                        var s: Float = xin[0] * cm[j]; j += 1
                                        for i in 1..<16 { s += (xin[2 * i] + xin[2 * i - 1]) * cm[j]; j += 1 }
                                        b[k] = s
                                    }
                                    for k in 0..<16 { x[k] = cm[512 + k] * (a[k] + b[k]) }
                                    for k in 0..<16 { x[31 - k] = cm[528 + k] * (a[k] - b[k]) }
                                    for i in 0..<32 {
                                        let k = 31 - i
                                        var s0 = z[i], s1 = z[32 + i]
                                        for j in stride(from: 0, to: 512, by: 64) {
                                            s0 += c[i + j] * (x[i + j] - x[j + k])
                                            s1 += c[32 + i + j] * (-x[i + j] - x[j + k])
                                        }
                                        z[i] = s0; z[32 + i] = s1
                                    }
                                    let o = pcmBuf.baseAddress! + out + t * 32
                                    // Do not exceed full scale (the output would otherwise clip hard)
                                    for i in 0..<32 { o[i] = min(max(z[i] * Self.qmfScale, -1), 1) }
                                    (x + 32).update(from: x, count: 480)
                                    for i in 0..<32 { z[i] = z[32 + i]; z[32 + i] = 0 }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// PCM range of the core: 24 bits
    static let outputScale: Float = 1.0 / 8_388_608
    /// Output factor of the filter bank ("rScale" in C.3.6, left open there): 128 * square root of 2, measured against
    /// the reference decoding (gain exactly 1/(128 * square root of 2) without it), then normalized to 24 bits
    static let qmfScale: Float = Float(128 * 2.0.squareRoot()) / 8_388_608

    // MARK: - LFE (C.3.7)

    private func interpolateLFE(_ lfe: [Float], factor: Int, out: Int) {
        let taps = 512 / factor
        let coeff = factor == 128 ? DTSTables.lfe128 : DTSTables.lfe64
        // History (the last taps-1 values) plus current values
        let hist = Array(lfeHistory.suffix(taps - 1)) + lfe
        var o = out
        for d in 0..<lfe.count {
            let cur = taps - 1 + d
            for k in 0..<factor {
                var s: Float = 0
                for j in 0..<taps { s += hist[cur - j] * coeff[k + j * factor] }
                pcm[o] = min(max(s * Self.outputScale, -1), 1)
                o += 1
            }
        }
        lfeHistory = Array(hist.suffix(8))
    }
}
