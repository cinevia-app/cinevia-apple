import Foundation

/// H.264/HEVC in Annex B format (start codes 00 00 01), as in MPEG-TS.
/// Conversion to the display layer's format: NAL units with a 4-byte length, parameter sets in avcC/hvcC.
public enum AnnexB {
    /// NAL units without start code (ranges in the buffer).
    public static func split(_ b: [UInt8]) -> [Range<Int>] {
        var starts: [(code: Int, payload: Int)] = []
        let n = b.count
        // Search for the 01 of the start code with memchr and check the two (three) zeros before it: the same result as
        // byte by byte, but many times faster (task Engine 52: after the PES fix the most expensive spot in demuxing)
        b.withUnsafeBufferPointer { p in
            guard let base = p.baseAddress, n >= 3 else { return }
            var i = 2
            while i < n, let q = memchr(base + i, 1, n - i) {
                let j = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(q))
                if base[j - 1] == 0, base[j - 2] == 0 {
                    starts.append((j >= 3 && base[j - 3] == 0 ? j - 3 : j - 2, j + 1))
                }
                i = j + 1
            }
        }
        var out: [Range<Int>] = []
        for (k, s) in starts.enumerated() {
            var end = k + 1 < starts.count ? starts[k + 1].code : n
            while end > s.payload, b[end - 1] == 0 { end -= 1 } // trailing_zero_8bits
            if end > s.payload { out.append(s.payload..<end) }
        }
        return out
    }

    public static func nalType(_ first: UInt8, codec: DecoderConfiguration.Codec) -> UInt8 {
        codec == .hevc ? (first >> 1) & 0x3F : first & 0x1F
    }

    /// Access unit (Annex B) -> NAL units with a 4-byte length. AUD and filler data are dropped.
    public static func toLengthPrefixed(_ b: [UInt8], codec: DecoderConfiguration.Codec) -> (data: Data, isKeyframe: Bool) {
        var out = Data()
        out.reserveCapacity(b.count + 16)
        var key = false, hasSPS = false, intra: Bool?
        for r in split(b) {
            let t = nalType(b[r.lowerBound], codec: codec)
            switch codec {
            case .hevc:
                if t == 35 || t == 38 { continue }          // AUD, Filler
                if (16...21).contains(t) { key = true }     // BLA, IDR, CRA
            case .avc:
                if t == 9 || t == 12 { continue }
                if t == 5 { key = true }
                if t == 7 { hasSPS = true }
                // The first slice decides: with two fields in one access unit the second one may be a P field
                if t == 1, intra == nil { intra = isIntraSlice(b[r]) }
            }
            let len = UInt32(r.count)
            out.append(contentsOf: [UInt8(len >> 24), UInt8((len >> 16) & 0xFF), UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)])
            out.append(contentsOf: b[r])
        }
        // H.264 on Blu-ray: entry points are often no IDR pictures but I pictures with their own SPS (open GOP). Only
        // waiting for IDR left the screen still for seconds after a jump (Drive).
        if hasSPS, intra == true { key = true }
        return (out, key)
    }

    /// H.264 slice header: first_mb_in_slice, slice_type (2 and 7: I)
    static func isIntraSlice(_ nal: ArraySlice<UInt8>) -> Bool {
        var r = BitReader(SEIHDRInfo.removeEmulationPrevention(Array(nal.dropFirst().prefix(12))))
        _ = r.ue()
        let type = r.ue()
        return !r.overrun && (type == 2 || type == 7)
    }

    /// Parameter sets (type, NAL with header) from an access unit.
    public static func parameterSets(_ b: [UInt8], codec: DecoderConfiguration.Codec) -> [(type: UInt8, data: Data)] {
        let wanted: Set<UInt8> = codec == .hevc ? [32, 33, 34, 39] : [7, 8]
        return split(b).compactMap { r in
            let t = nalType(b[r.lowerBound], codec: codec)
            return wanted.contains(t) ? (t, Data(b[r])) : nil
        }
    }
}

/// Key data of an SPS (dimensions after cropping, profile, bit depth).
public struct SPSInfo: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var profileIDC: Int
    public var levelIDC: Int
    public var chromaFormat: Int
    public var bitDepthLuma: Int
    public var bitDepthChroma: Int
    /// HEVC: sps_max_sub_layers_minus1 + 1
    public var temporalLayers = 1
    public var temporalIdNested = true
    /// HEVC: profile_tier_level (12 bytes: profile, 4 bytes compatibility, 6 bytes constraints, level)
    public var hevcPTL: [UInt8] = []
    /// AVC: constraint_set flags
    public var avcConstraints: UInt8 = 0
}

public enum SPSParser {
    /// Larger pictures do not exist; the number comes from a damaged stream
    static let maxSize = 1 << 16

    public static func hevc(_ nal: Data) -> SPSInfo? {
        let rbsp = SEIHDRInfo.removeEmulationPrevention([UInt8](nal.dropFirst(2)))
        guard rbsp.count >= 15 else { return nil }
        var r = BitReader(rbsp)
        _ = r.bits(4)
        let maxSubLayersMinus1 = r.bits(3)
        let nested = r.bits(1) == 1
        let ptl = Array(rbsp[1...12])
        r.skip(8 * 12) // general profile_tier_level
        var profilePresent: [Bool] = [], levelPresent: [Bool] = []
        for _ in 0..<maxSubLayersMinus1 {
            profilePresent.append(r.bits(1) == 1)
            levelPresent.append(r.bits(1) == 1)
        }
        if maxSubLayersMinus1 > 0 { for _ in maxSubLayersMinus1..<8 { _ = r.bits(2) } }
        for i in 0..<maxSubLayersMinus1 {
            if profilePresent[i] { r.skip(88) }
            if levelPresent[i] { _ = r.bits(8) }
        }
        _ = r.ue() // sps_seq_parameter_set_id
        let chroma = r.ue()
        if chroma == 3 { _ = r.bits(1) }
        var w = r.ue(), h = r.ue()
        if r.bits(1) == 1 {
            let subW = chroma == 1 || chroma == 2 ? 2 : 1
            let subH = chroma == 1 ? 2 : 1
            let l = r.ue(), rr = r.ue(), t = r.ue(), b = r.ue()
            w -= subW * (l + rr)
            h -= subH * (t + b)
        }
        let bdl = r.ue() + 8, bdc = r.ue() + 8
        guard !r.overrun, w > 0, h > 0, w <= maxSize, h <= maxSize else { return nil }
        return SPSInfo(width: w, height: h, profileIDC: Int(ptl[0] & 0x1F), levelIDC: Int(ptl[11]), chromaFormat: chroma,
                       bitDepthLuma: bdl, bitDepthChroma: bdc, temporalLayers: maxSubLayersMinus1 + 1,
                       temporalIdNested: nested, hevcPTL: ptl)
    }

    public static func avc(_ nal: Data) -> SPSInfo? {
        let rbsp = SEIHDRInfo.removeEmulationPrevention([UInt8](nal.dropFirst(1)))
        guard rbsp.count >= 4 else { return nil }
        var r = BitReader(rbsp)
        let profile = r.bits(8)
        let constraints = UInt8(r.bits(8))
        let level = r.bits(8)
        _ = r.ue()
        var chroma = 1, bdl = 8, bdc = 8
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profile) {
            chroma = r.ue()
            if chroma == 3 { _ = r.bits(1) }
            bdl = r.ue() + 8
            bdc = r.ue() + 8
            _ = r.bits(1)
            if r.bits(1) == 1 {
                for i in 0..<(chroma != 3 ? 8 : 12) where r.bits(1) == 1 {
                    var last = 8, next = 8
                    for _ in 0..<(i < 6 ? 16 : 64) where next != 0 {
                        next = (last + r.se() + 256) % 256
                        if next != 0 { last = next }
                    }
                }
            }
        }
        _ = r.ue() // log2_max_frame_num_minus4
        let pocType = r.ue()
        if pocType == 0 { _ = r.ue() }
        else if pocType == 1 {
            _ = r.bits(1); _ = r.se(); _ = r.se()
            for _ in 0..<min(r.ue(), 255) { _ = r.se() }
        }
        _ = r.ue(); _ = r.bits(1)
        let wmbs = r.ue() + 1, hmap = r.ue() + 1
        let frameMbsOnly = r.bits(1)
        if frameMbsOnly == 0 { _ = r.bits(1) }
        _ = r.bits(1)
        var w = wmbs * 16, h = (2 - frameMbsOnly) * hmap * 16
        if r.bits(1) == 1 {
            let cropX = chroma == 0 ? 1 : (chroma == 3 ? 1 : 2)
            let cropY = (chroma == 0 ? 1 : (chroma == 1 ? 2 : 1)) * (2 - frameMbsOnly)
            let l = r.ue(), rr = r.ue(), t = r.ue(), b = r.ue()
            w -= cropX * (l + rr)
            h -= cropY * (t + b)
        }
        guard !r.overrun, w > 0, h > 0, w <= maxSize, h <= maxSize else { return nil }
        return SPSInfo(width: w, height: h, profileIDC: profile, levelIDC: level, chromaFormat: chroma,
                       bitDepthLuma: bdl, bitDepthChroma: bdc, avcConstraints: constraints)
    }
}

public enum DecoderConfigurationRecord {
    /// hvcC (ISO/IEC 14496-15, 8.3.3.1) from VPS, SPS, PPS (and prefix SEI), NAL length 4.
    public static func hvcC(parameterSets: [(type: UInt8, data: Data)]) -> Data? {
        guard let sps = parameterSets.first(where: { $0.type == 33 }), let info = SPSParser.hevc(sps.data),
              parameterSets.contains(where: { $0.type == 32 }), parameterSets.contains(where: { $0.type == 34 }) else { return nil }
        var d = Data([1])
        d.append(contentsOf: info.hevcPTL)                      // profile, compatibility, constraints, level
        d.append(contentsOf: [0xF0, 0x00])                      // min_spatial_segmentation_idc
        d.append(0xFC)                                          // parallelismType
        d.append(0xFC | UInt8(info.chromaFormat & 3))
        d.append(0xF8 | UInt8((info.bitDepthLuma - 8) & 7))
        d.append(0xF8 | UInt8((info.bitDepthChroma - 8) & 7))
        d.append(contentsOf: [0, 0])                            // avgFrameRate
        d.append(UInt8((info.temporalLayers & 7) << 3) | (info.temporalIdNested ? 0x04 : 0) | 0x03)
        let types: [UInt8] = [32, 33, 34, 39].filter { t in parameterSets.contains { $0.type == t } }
        d.append(UInt8(types.count))
        for t in types {
            let units = uniqued(parameterSets.filter { $0.type == t }.map(\.data), limit: 0xFFFF)
            d.append(0x80 | t)
            d.append(contentsOf: [UInt8(units.count >> 8), UInt8(units.count & 0xFF)])
            for u in units {
                d.append(contentsOf: [UInt8(u.count >> 8), UInt8(u.count & 0xFF)])
                d.append(u)
            }
        }
        return d
    }

    /// avcC (ISO/IEC 14496-15, 5.3.3.1) from SPS and PPS, NAL length 4.
    public static func avcC(parameterSets: [(type: UInt8, data: Data)]) -> Data? {
        let sps = uniqued(parameterSets.filter { $0.type == 7 }.map(\.data), limit: 31)
        let pps = uniqued(parameterSets.filter { $0.type == 8 }.map(\.data), limit: 255)
        guard let first = sps.first, first.count >= 4, !pps.isEmpty, let info = SPSParser.avc(first) else { return nil }
        var d = Data([1, first[first.startIndex + 1], first[first.startIndex + 2], first[first.startIndex + 3], 0xFF, 0xE0 | UInt8(sps.count)])
        for s in sps { d.append(contentsOf: [UInt8(s.count >> 8), UInt8(s.count & 0xFF)]); d.append(s) }
        d.append(UInt8(pps.count))
        for p in pps { d.append(contentsOf: [UInt8(p.count >> 8), UInt8(p.count & 0xFF)]); d.append(p) }
        if [100, 110, 122, 144].contains(info.profileIDC) {
            d.append(contentsOf: [0xFC | UInt8(info.chromaFormat & 3), 0xF8 | UInt8((info.bitDepthLuma - 8) & 7),
                                  0xF8 | UInt8((info.bitDepthChroma - 8) & 7), 0])
        }
        return d
    }

    /// Different units, as many and as long as the fields of the record can hold (a damaged stream delivers more)
    private static func uniqued(_ list: [Data], limit: Int) -> [Data] {
        var seen = Set<Data>()
        return Array(list.filter { $0.count <= 0xFFFF && seen.insert($0).inserted }.prefix(limit))
    }
}
