import Foundation

// Dolby Vision in Matroska: the configuration is stored as a BlockAdditionMapping (BlockAddIDType 'dvcC' up to profile 7,
// 'dvvC' from profile 8) with the 24-byte configuration record in BlockAddIDExtraData. The RPU (metadata per frame) is in
// the frame itself as HEVC NAL unit type 62; for profile 7 (Blu-ray, two layers in one track, as MakeMKV
// writes it) the enhancement layer is NAL type 63. BlockAdditions (BlockAdditional) carry nothing for Dolby Vision.
//
// Apple describes Dolby Vision as in MP4: profile 5 as codec 'dvh1' with hvcC + dvcC, profile 8.x as 'hvc1' with
// hvcC + dvvC (backward compatible). No Apple device can do profile 7; the engine converts it to 8.1: the
// enhancement layer is dropped, the RPU loses the NLQ data and reports "no residual layer".

/// Dolby Vision Decoder Configuration Record (dvcC/dvvC/dvwC), 24 bytes.
public struct DolbyVisionConfiguration: Sendable, Equatable {
    public var versionMajor: UInt8 = 1
    public var versionMinor: UInt8 = 0
    public var profile: Int
    public var level: Int
    public var rpuPresent: Bool
    public var elPresent: Bool
    public var blPresent: Bool
    /// 0 = none (profile 5, IPTPQc2), 1 = HDR10, 2 = SDR, 4 = HLG, 6 = Blu-ray HDR10 (profile 7)
    public var blSignalCompatibilityID: Int
    public var mdCompression: Int = 0

    public static let typeDVCC: UInt64 = 0x6476_6343 // 'dvcC'
    public static let typeDVVC: UInt64 = 0x6476_7643 // 'dvvC'
    public static let typeDVWC: UInt64 = 0x6476_7743 // 'dvwC'

    public init(profile: Int, level: Int, rpuPresent: Bool = true, elPresent: Bool = false, blPresent: Bool = true,
                blSignalCompatibilityID: Int) {
        self.profile = profile
        self.level = level
        self.rpuPresent = rpuPresent
        self.elPresent = elPresent
        self.blPresent = blPresent
        self.blSignalCompatibilityID = blSignalCompatibilityID
    }

    public init?(_ d: Data) {
        let b = [UInt8](d)
        guard b.count >= 5 else { return nil }
        versionMajor = b[0]
        versionMinor = b[1]
        profile = Int(b[2] >> 1)
        level = Int((b[2] & 1) << 5 | b[3] >> 3)
        rpuPresent = b[3] & 0x04 != 0
        elPresent = b[3] & 0x02 != 0
        blPresent = b[3] & 0x01 != 0
        blSignalCompatibilityID = Int(b[4] >> 4)
        mdCompression = Int((b[4] >> 2) & 0x03)
    }

    public var data: Data {
        var b = [UInt8](repeating: 0, count: 24)
        b[0] = versionMajor
        b[1] = versionMinor
        b[2] = UInt8(profile & 0x7F) << 1 | UInt8((level >> 5) & 1)
        b[3] = UInt8(level & 0x1F) << 3 | (rpuPresent ? 4 : 0) | (elPresent ? 2 : 0) | (blPresent ? 1 : 0)
        b[4] = UInt8(blSignalCompatibilityID & 0x0F) << 4 | UInt8(mdCompression & 0x03) << 2
        return Data(b)
    }

    /// Atom name in the sample description: dvcC up to profile 7, dvvC for 8 to 10.
    public var atomName: String { profile <= 7 ? "dvcC" : "dvvC" }

    /// "8.1", "5", "7.6" (profile.compatibility; for 5 without compatibility).
    public var name: String { blSignalCompatibilityID == 0 ? "\(profile)" : "\(profile).\(blSignalCompatibilityID)" }

    /// Configuration for the stream after converting profile 7 to 8.1.
    public var asProfile81: DolbyVisionConfiguration {
        var c = DolbyVisionConfiguration(profile: 8, level: level, blSignalCompatibilityID: 1)
        c.versionMajor = versionMajor
        c.versionMinor = versionMinor
        return c
    }
}

/// What the engine does with a Dolby Vision track.
public enum DolbyVisionMode: Sendable, Equatable {
    /// Profile 5: 'dvh1'; without Dolby Vision the picture is wrong (IPTPQc2).
    case profile5
    /// Profile 8.x: 'hvc1' + dvvC, the base layer is HDR10/SDR/HLG.
    case profile8
    /// Profile 7 (Blu-ray): discard the enhancement layer, convert the RPU to 8.1.
    case profile7To81
    /// A profile that the engine does not turn into Dolby Vision (4, 7 without RPU …): base layer only, RPU and
    /// enhancement layer are removed.
    case baseLayerOnly
}

public struct DolbyVisionInfo: Sendable, Equatable {
    /// Configuration from the container
    public var source: DolbyVisionConfiguration
    /// Configuration with which the engine describes the format (nil for `baseLayerOnly`)
    public var output: DolbyVisionConfiguration?
    public var mode: DolbyVisionMode

    public init(source: DolbyVisionConfiguration) {
        self.source = source
        switch (source.profile, source.blSignalCompatibilityID) {
        case (5, _):
            mode = .profile5
            output = source
        case (8, _):
            mode = .profile8
            output = source
        case (7, _) where source.rpuPresent:
            mode = .profile7To81
            output = source.asProfile81
        default:
            mode = .baseLayerOnly
            output = nil
        }
    }

    /// For diagnostics and the track list: "Dolby Vision 8.1", "Dolby Vision 7.6 -> 8.1".
    public var description: String {
        switch mode {
        case .profile5, .profile8: "Dolby Vision \(source.name)"
        case .profile7To81: "Dolby Vision \(source.name) -> 8.1"
        case .baseLayerOnly: "Dolby Vision \(source.name) (base layer only)"
        }
    }
}

public extension MediaTrack {
    /// Dolby Vision configuration from the BlockAdditionMappings (Matroska).
    var dolbyVisionConfiguration: DolbyVisionConfiguration? {
        let types = [DolbyVisionConfiguration.typeDVVC, DolbyVisionConfiguration.typeDVCC, DolbyVisionConfiguration.typeDVWC]
        for t in types {
            if let m = blockAdditionMappings.first(where: { $0.idType == t }), let d = m.extraData,
               let c = DolbyVisionConfiguration(d) {
                return c
            }
        }
        return nil
    }
}

public enum DolbyVisionError: Error, Equatable, CustomStringConvertible {
    case notAnRPU
    case unsupported(String)
    case malformed(String)

    public var description: String {
        switch self {
        case .notAnRPU: "no Dolby Vision RPU (prefix 0x19 missing)"
        case let .unsupported(s): "RPU cannot be converted: \(s)"
        case let .malformed(s): "RPU malformed: \(s)"
        }
    }
}

/// RPU conversion from profile 7 (MEL/FEL) to 8.1. Syntax per ETSI GS CCM 001 (rpu_data_header, rpu_data_mapping,
/// rpu_data_nlq, vdr_dm_data_payload). The data is not re-encoded but copied bit by bit; removed are
/// `nlq_method_idc` with the NLQ pivots in the header and the NLQ data; set are `el_spatial_resampling_filter_flag = 0`
/// and `disable_residual_flag = 1`. Then new alignment, CRC-32 (MPEG-2) and end byte 0x80.
public enum DolbyVisionRPU {
    /// Header and position of the sections of an RPU (bit positions from the byte after the prefix 0x19).
    public struct Layout: Sendable, Equatable {
        public var rpuType = 0
        public var rpuFormat = 0
        public var vdrRPUProfile = 0
        public var seqInfoPresent = false
        public var coefficientDataType = 0
        public var coefficientLog2Denom = 0
        public var blBitDepth = 8
        public var elBitDepth = 8
        public var elSpatialResamplingFlagBit: Int?
        public var disableResidualFlagBit: Int?
        public var disableResidual = true
        public var dmPresent = false
        public var usePrevious = false
        public var nlqMethodIDC: Int?
        /// Header part with nlq_method_idc and the NLQ pivots
        public var nlqHeader: Range<Int>?
        public var nlqData: Range<Int>?
        public var mappingEnd = 0
        /// Start of the padding bits before the extension blocks of the DM part and end of the alignment
        public var dmAlignment: Range<Int>?
        /// End of the payload (start of the CRC)
        public var payloadEnd = 0
        public var crcStored: UInt32 = 0
        public var crcComputed: UInt32 = 0
    }

    /// Reads the position of the sections. `rbsp` starts with 0x19 (without NAL header, without emulation prevention).
    public static func layout(rbsp: [UInt8], disableResidualDefault: Bool = true) throws -> Layout {
        guard rbsp.first == 0x19 else { throw DolbyVisionError.notAnRPU }
        guard rbsp.count >= 7, rbsp.last == 0x80 else { throw DolbyVisionError.malformed("end 0x80 missing") }
        let body = Array(rbsp.dropFirst())
        var L = Layout()
        L.payloadEnd = (body.count - 5) * 8
        L.crcStored = body[(body.count - 5)..<(body.count - 1)].reduce(0) { $0 << 8 | UInt32($1) }
        L.crcComputed = crc32MPEG2(body[0..<(body.count - 5)])
        var r = BitReader(body)
        L.rpuType = r.bits(6)
        L.rpuFormat = r.bits(11)
        guard L.rpuType == 2 else { throw DolbyVisionError.unsupported("rpu_type \(L.rpuType)") }
        L.vdrRPUProfile = r.bits(4)
        _ = r.bits(4) // vdr_rpu_level
        L.seqInfoPresent = r.bits(1) == 1
        L.disableResidual = disableResidualDefault
        if L.seqInfoPresent {
            _ = r.bits(1) // chroma_resampling_explicit_filter_flag
            L.coefficientDataType = r.bits(2)
            if L.coefficientDataType == 0 { L.coefficientLog2Denom = r.ue() }
            _ = r.bits(2) // vdr_rpu_normalized_idc
            _ = r.bits(1) // bl_video_full_range_flag
            if L.rpuFormat & 0x700 == 0 {
                L.blBitDepth = r.ue() + 8
                L.elBitDepth = r.ue() + 8
                _ = r.ue() // vdr_bit_depth_minus8
                _ = r.bits(1) // spatial_resampling_filter_flag
                _ = r.bits(3) // reserved_zero_3bits
                L.elSpatialResamplingFlagBit = r.pos
                _ = r.bits(1)
                L.disableResidualFlagBit = r.pos
                L.disableResidual = r.bits(1) == 1
            }
        } else {
            throw DolbyVisionError.unsupported("RPU without vdr_seq_info (values from the previous RPU)")
        }
        guard L.coefficientDataType == 0 else { throw DolbyVisionError.unsupported("coefficient_data_type \(L.coefficientDataType)") }
        L.dmPresent = r.bits(1) == 1
        L.usePrevious = r.bits(1) == 1
        let denom = L.coefficientLog2Denom
        if L.usePrevious {
            _ = r.ue() // prev_vdr_rpu_id
        } else {
            _ = r.ue() // vdr_rpu_id
            _ = r.ue() // mapping_color_space
            _ = r.ue() // mapping_chroma_format_idc
            var pieces = [Int]()
            for _ in 0..<3 {
                let n = r.ue() + 2
                guard n <= 9 else { throw DolbyVisionError.malformed("\(n) pivots") }
                r.skip(n * L.blBitDepth)
                pieces.append(n - 1)
            }
            if L.rpuFormat & 0x700 == 0 && !L.disableResidual {
                let s = r.pos
                L.nlqMethodIDC = r.bits(3)
                r.skip(2 * L.blBitDepth) // nlq_pred_pivot_value, nlq_num_pivots_minus2 = 0
                L.nlqHeader = s..<r.pos
            }
            let nx = r.ue() + 1, ny = r.ue() + 1
            guard nx == 1, ny == 1 else { throw DolbyVisionError.unsupported("\(nx)×\(ny) partitions") }
            // rpu_data_mapping: with one partition without predictors there is no mapping_param_pred_flag
            for cmp in 0..<3 {
                for _ in 0..<pieces[cmp] {
                    let idc = r.ue()
                    switch idc {
                    case 0: // polynomial
                        let order = r.ue() + 1
                        if order == 1, r.bits(1) == 1 { throw DolbyVisionError.unsupported("linear_interp_flag") }
                        for _ in 0...order { _ = r.se(); r.skip(denom) }
                    case 1: // MMR
                        let order = r.bits(2) + 1
                        _ = r.se(); r.skip(denom)
                        for _ in 0..<(7 * order) { _ = r.se(); r.skip(denom) }
                    default:
                        throw DolbyVisionError.unsupported("mapping_idc \(idc)")
                    }
                }
            }
            L.mappingEnd = r.pos
            if let idc = L.nlqMethodIDC {
                let s = r.pos
                for _ in 0..<3 {
                    r.skip(L.elBitDepth) // nlq_offset
                    _ = r.ue(); r.skip(denom) // vdr_in_max
                    if idc == 0 { // linear_dz: slope, threshold
                        _ = r.ue(); r.skip(denom)
                        _ = r.ue(); r.skip(denom)
                    }
                }
                L.nlqData = s..<r.pos
            }
        }
        if L.dmPresent {
            _ = r.ue(); _ = r.ue(); _ = r.ue() // affected/current_dm_metadata_id, scene_refresh_flag
            r.skip(9 * 16 + 3 * 32 + 9 * 16) // ycc_to_rgb, offsets, rgb_to_lms
            r.skip(16 + 16 + 16 + 32) // signal_eotf, parameters
            r.skip(5 + 2 + 2 + 2 + 12 + 12 + 10) // signal_*, source_min/max_pq, source_diagonal
            let blocks = r.ue()
            if blocks > 0 {
                let s = r.pos
                while r.pos % 8 != 0 { r.skip(1) }
                L.dmAlignment = s..<r.pos
            }
        }
        if L.mappingEnd == 0 { L.mappingEnd = r.pos }
        guard !r.overrun, r.pos <= L.payloadEnd else { throw DolbyVisionError.malformed("too short") }
        return L
    }

    /// Converts an RPU (rbsp from 0x19) to profile 8.1. Without a residual layer only the CRC stays the same.
    public static func convertToProfile81(rbsp: [UInt8]) throws -> [UInt8] {
        let L = try layout(rbsp: rbsp)
        guard L.crcStored == L.crcComputed else { throw DolbyVisionError.malformed("CRC") }
        let body = Array(rbsp.dropFirst())
        var w = BitWriter()
        var r = BitReader(body)
        func copy(to end: Int) {
            while r.pos < end {
                let n = min(32, end - r.pos)
                w.write(r.bits(n), n)
            }
        }
        if let b = L.elSpatialResamplingFlagBit { copy(to: b); r.skip(1); w.write(0, 1) }
        if let b = L.disableResidualFlagBit { copy(to: b); r.skip(1); w.write(1, 1) }
        if let h = L.nlqHeader { copy(to: h.lowerBound); r.skip(h.count) }
        if let n = L.nlqData { copy(to: n.lowerBound); r.skip(n.count) }
        if let a = L.dmAlignment {
            copy(to: a.lowerBound)
            r.skip(a.count)
            w.alignZero()
            // From here on everything in the source is on a byte boundary and stays so in the target
            w.append(bytes: body[(a.upperBound / 8)..<(L.payloadEnd / 8)])
        } else {
            // Rest up to the CRC: without extension blocks only padding bits (or a DM part without alignment)
            let rest = L.payloadEnd - r.pos
            var t = r
            let trailing = rest < 8 ? t.bits(rest) : 1
            if trailing != 0 || rest >= 8 { copy(to: L.payloadEnd) }
            w.alignZero()
        }
        var out = w.bytes
        let crc = crc32MPEG2(out[...])
        out += [UInt8(crc >> 24), UInt8((crc >> 16) & 0xFF), UInt8((crc >> 8) & 0xFF), UInt8(crc & 0xFF), 0x80]
        return [0x19] + out
    }

    static func crc32MPEG2(_ b: ArraySlice<UInt8>) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for x in b {
            c ^= UInt32(x) << 24
            for _ in 0..<8 { c = c & 0x8000_0000 != 0 ? (c << 1) ^ 0x04C1_1DB7 : c << 1 }
        }
        return c
    }

    // MARK: - Emulation prevention (H.265 7.4.2)

    public static func removeEmulationPrevention(_ b: some Collection<UInt8>) -> [UInt8] {
        var out = [UInt8](); out.reserveCapacity(b.count)
        var zeros = 0
        for x in b {
            if zeros >= 2 && x == 3 { zeros = 0; continue }
            out.append(x)
            zeros = x == 0 ? zeros + 1 : 0
        }
        return out
    }

    public static func addEmulationPrevention(_ b: [UInt8]) -> [UInt8] {
        var out = [UInt8](); out.reserveCapacity(b.count + 8)
        var zeros = 0
        for x in b {
            if zeros >= 2 && x <= 3 { out.append(3); zeros = 0 }
            out.append(x)
            zeros = x == 0 ? zeros + 1 : 0
        }
        return out
    }
}

/// Rewrites the frames of a Dolby Vision track for output (length-prefixed NAL units as in MKV/MP4).
/// Profile 7 -> 8.1: NAL 63 (enhancement layer) is dropped, NAL 62 (RPU) is converted. Base layer only: 62 and 63
/// are dropped. If an RPU fails, it is dropped (the picture stays HDR10); counted in `statsSnapshot`.
public final class DolbyVisionSampleRewriter: @unchecked Sendable {
    public struct Stats: Sendable, Equatable {
        public var images = 0
        public var rpuConverted = 0
        public var rpuDropped = 0
        public var extensionDiscarded = 0
        public var lastError: String?
    }

    public let mode: DolbyVisionMode
    let nalLengthSize: Int
    private let lock = NSLock()
    private var stat = Stats()

    public init?(mode: DolbyVisionMode, nalLengthSize: Int) {
        guard mode == .profile7To81 || mode == .baseLayerOnly, (1...4).contains(nalLengthSize) else { return nil }
        self.mode = mode
        self.nalLengthSize = nalLengthSize
    }

    public var statsSnapshot: Stats { lock.withLock { stat } }

    public func rewrite(_ frame: Data) -> Data {
        let b = [UInt8](frame)
        var out = [UInt8](); out.reserveCapacity(b.count)
        var o = 0
        var s = Stats()
        s.images = 1
        while o + nalLengthSize <= b.count {
            var n = 0
            for i in 0..<nalLengthSize { n = n << 8 | Int(b[o + i]) }
            let start = o + nalLengthSize, end = min(start + n, b.count)
            o = start + n
            guard end > start else { continue }
            let type = (b[start] >> 1) & 0x3F
            switch type {
            case 63:
                s.extensionDiscarded += 1
                continue
            case 62 where mode == .baseLayerOnly:
                s.rpuDropped += 1
                continue
            case 62 where end - start > 2:
                do {
                    let rbsp = DolbyVisionRPU.removeEmulationPrevention(b[(start + 2)..<end])
                    let new = DolbyVisionRPU.addEmulationPrevention(try DolbyVisionRPU.convertToProfile81(rbsp: rbsp))
                    append(nal: Array(b[start..<(start + 2)]) + new, to: &out)
                    s.rpuConverted += 1
                } catch {
                    s.rpuDropped += 1
                    s.lastError = "\(error)"
                }
                continue
            default:
                break
            }
            out += b[(start - nalLengthSize)..<end]
        }
        lock.withLock {
            stat.images += s.images
            stat.rpuConverted += s.rpuConverted
            stat.rpuDropped += s.rpuDropped
            stat.extensionDiscarded += s.extensionDiscarded
            if let f = s.lastError { stat.lastError = f }
        }
        return Data(out)
    }

    private func append(nal: [UInt8], to out: inout [UInt8]) {
        let n = nal.count
        for i in stride(from: nalLengthSize - 1, through: 0, by: -1) { out.append(UInt8((n >> (8 * i)) & 0xFF)) }
        out += nal
    }
}

/// Write bits, MSB first.
struct BitWriter {
    private(set) var bytes: [UInt8] = []
    private var acc: UInt8 = 0
    private var used = 0

    mutating func write(_ value: Int, _ n: Int) {
        for i in stride(from: n - 1, through: 0, by: -1) {
            acc = acc << 1 | UInt8((value >> i) & 1)
            used += 1
            if used == 8 { bytes.append(acc); acc = 0; used = 0 }
        }
    }

    mutating func alignZero() {
        while used != 0 { write(0, 1) }
    }

    /// Only on a byte boundary.
    mutating func append(bytes b: ArraySlice<UInt8>) {
        precondition(used == 0)
        bytes += b
    }
}
