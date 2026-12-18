import Foundation

/// Reads bits MSB first from a pointer; zeros past the end (then `overrun`).
struct DTSBits {
    let base: UnsafePointer<UInt8>
    let count: Int
    var pos = 0

    init(_ base: UnsafePointer<UInt8>, count: Int, bitOffset: Int = 0) {
        self.base = base
        self.count = count
        pos = bitOffset
    }

    var overrun: Bool { pos > count * 8 }

    /// n <= 32
    @inline(__always) mutating func read(_ n: Int) -> Int {
        if n == 0 { return 0 }
        let byte = pos >> 3
        var v: UInt64 = 0
        if byte + 8 <= count {
            for i in 0..<8 { v = v << 8 | UInt64(base[byte + i]) }
        } else {
            for i in 0..<8 { v = v << 8 | (byte + i < count ? UInt64(base[byte + i]) : 0) }
        }
        let r = Int(truncatingIfNeeded: (v << UInt64(pos & 7)) >> UInt64(64 - n))
        pos += n
        return r
    }

    @inline(__always) mutating func bit() -> Int {
        let byte = pos >> 3
        let b = byte < count ? Int(base[byte] >> (7 - UInt8(pos & 7))) & 1 : 0
        pos += 1
        return b
    }

    /// Two's complement with n bits
    @inline(__always) mutating func signed(_ n: Int) -> Int {
        let v = read(n)
        return v >= 1 << (n - 1) ? v - (1 << n) : v
    }

    mutating func alignToByte() { pos = (pos + 7) & ~7 }
}

/// Header of a DTS core frame (ETSI TS 102 114, 5.4.2), only the 16-bit form with sync 0x7FFE8001.
public struct DTSFrameHeader: Sendable, Equatable {
    public static let coreSync: UInt32 = 0x7FFE_8001
    /// Extension substream (DTS-HD), skipped
    public static let substreamSync: UInt32 = 0x6458_2025

    public var isNormalFrame: Bool
    public var deficitSamples: Int
    public var crcPresent: Bool
    /// Blocks of 32 samples (NBLKS + 1)
    public var blocks: Int
    /// Frame size in bytes (FSIZE + 1), core only
    public var frameSize: Int
    public var amode: Int
    public var sampleRate: Int
    public var rateCode: Int
    public var dynamicRange: Bool
    public var timeStamp: Bool
    public var auxData: Bool
    public var hdcd: Bool
    public var extAudioID: Int
    public var extAudio: Bool
    public var syncEverySubsubframe: Bool
    /// 0 no LFE, 1 interpolation 128x, 2 64x
    public var lff: Int
    public var predictorHistory: Bool
    public var perfectReconstruction: Bool
    public var version: Int
    public var pcmResolution: Int
    public var frontSumDifference: Bool
    public var surroundSumDifference: Bool
    /// Bit position after the header (start of the Primary Audio Coding Header)
    var headerBits: Int

    public var samplesPerFrame: Int { blocks * 32 }
    public var hasLFE: Bool { lff == 1 || lff == 2 }
    /// Main channels per AMODE (5.4.2 table 5-4), nil for layouts the core decoder cannot handle
    public var primaryChannels: Int? { amode < Self.layouts.count ? Self.layouts[amode].count : nil }
    public var channels: Int { (primaryChannels ?? 0) + (hasLFE ? 1 : 0) }

    /// Channel names in stream order per AMODE; "S" is center rear
    static let layouts: [[DTSChannel]] = [
        [.c], [.l, .r], [.l, .r], [.l, .r], [.l, .r], [.c, .l, .r], [.l, .r, .s], [.c, .l, .r, .s],
        [.l, .r, .ls, .rs], [.c, .l, .r, .ls, .rs],
    ]

    static let sampleRates = [0, 8000, 16000, 32000, 0, 0, 11025, 22050, 44100, 0, 0, 12000, 24000, 48000, 0, 0]

    public static func parse(_ data: Data) -> DTSFrameHeader? {
        data.withUnsafeBytes { raw in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return parse(p, count: raw.count)
        }
    }

    static func parse(_ p: UnsafePointer<UInt8>, count: Int) -> DTSFrameHeader? {
        guard count >= 16 else { return nil }
        var r = DTSBits(p, count: count)
        guard UInt32(r.read(32)) == coreSync else { return nil }
        let ftype = r.read(1)
        let short = r.read(5)
        let cpf = r.read(1)
        let nblks = r.read(7)
        let fsize = r.read(14)
        let amode = r.read(6)
        let sfreq = r.read(4)
        let rate = r.read(5)
        _ = r.read(1)
        let dynf = r.read(1), timef = r.read(1), auxf = r.read(1), hdcd = r.read(1)
        let extID = r.read(3), ext = r.read(1), aspf = r.read(1), lff = r.read(2), hflag = r.read(1)
        if cpf == 1 { _ = r.read(16) }
        let filts = r.read(1), vernum = r.read(4)
        _ = r.read(2) // CHIST
        let pcmr = r.read(3), sumf = r.read(1), sums = r.read(1)
        _ = r.read(4) // DIALNORM/UNSPEC
        guard nblks >= 5, fsize >= 95, sampleRates[sfreq] > 0, lff != 3 else { return nil }
        return DTSFrameHeader(
            isNormalFrame: ftype == 1, deficitSamples: short, crcPresent: cpf == 1, blocks: nblks + 1, frameSize: fsize + 1,
            amode: amode, sampleRate: sampleRates[sfreq], rateCode: rate, dynamicRange: dynf == 1, timeStamp: timef == 1,
            auxData: auxf == 1, hdcd: hdcd == 1, extAudioID: extID, extAudio: ext == 1, syncEverySubsubframe: aspf == 1,
            lff: lff, predictorHistory: hflag == 1, perfectReconstruction: filts == 1, version: vernum, pcmResolution: pcmr,
            frontSumDifference: sumf == 1, surroundSumDifference: sums == 1, headerBits: r.pos)
    }

    /// Finds the first core frame in a packet (DTS-HD: core before the extension substream).
    public static func findCore(in data: Data) -> DTSFrameHeader? {
        data.withUnsafeBytes { raw in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            var i = 0
            while i + 16 <= raw.count {
                if let h = parse(p + i, count: raw.count - i) { return h }
                i += 1
            }
            return nil
        }
    }

    /// Size of a DTS-HD extension substream (8.4 Extension Substream Header) at `p`, otherwise nil.
    static func substreamSize(_ p: UnsafePointer<UInt8>, count: Int) -> Int? {
        guard count >= 12 else { return nil }
        var r = DTSBits(p, count: count)
        guard UInt32(r.read(32)) == substreamSync else { return nil }
        _ = r.read(8)  // UserDefinedBits
        _ = r.read(2)  // nExtSSIndex
        let longHeader = r.read(1) == 1
        _ = r.read(longHeader ? 12 : 8) // nuExtSSHeaderSize - 1
        return r.read(longHeader ? 20 : 16) + 1
    }
}

enum DTSChannel: Int, Sendable {
    // Order = CoreAudio channel bitmap (L R C LFE Ls Rs ... Cs), the channels are output in this order
    case l = 0, r = 1, c = 2, lfe = 3, ls = 4, rs = 5, s = 8
}
