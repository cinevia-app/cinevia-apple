import Foundation

/// NAL units from hvcC (ISO/IEC 14496-15, 8.3.3) or avcC (5.3.3).
public struct DecoderConfiguration: Sendable, Equatable {
    public enum Codec: Sendable, Equatable { case hevc, avc }
    public var codec: Codec
    /// Length of the size field before each NAL unit in the stream (1, 2 or 4)
    public var nalLengthSize: Int
    public var profileIDC: UInt8
    public var levelIDC: UInt8
    public var bitDepthLuma: Int?
    public var bitDepthChroma: Int?
    public var chromaFormat: Int?
    /// (NAL type, data with NAL header)
    public var nalUnits: [(type: UInt8, data: Data)]

    public static func == (a: Self, b: Self) -> Bool {
        a.codec == b.codec && a.nalLengthSize == b.nalLengthSize && a.profileIDC == b.profileIDC
            && a.nalUnits.map(\.data) == b.nalUnits.map(\.data)
    }

    /// Parameter sets in the order VPS, SPS, PPS (HEVC) or SPS, PPS (AVC).
    public var parameterSets: [Data] {
        switch codec {
        case .hevc: [32, 33, 34].flatMap { t in nalUnits.filter { $0.type == t }.map(\.data) }
        case .avc: [7, 8].flatMap { t in nalUnits.filter { $0.type == t }.map(\.data) }
        }
    }

    /// SEI NAL units (HEVC prefix SEI 39, AVC 6), e.g. mastering display in hvcC.
    public var seiUnits: [Data] {
        nalUnits.filter { codec == .hevc ? $0.type == 39 : $0.type == 6 }.map(\.data)
    }

    public static func parseHVCC(_ d: Data) throws -> DecoderConfiguration {
        let b = [UInt8](d)
        guard b.count >= 23, b[0] == 1 else { throw FormatError.invalidCodecPrivate("hvcC too short or version != 1") }
        var cfg = DecoderConfiguration(codec: .hevc, nalLengthSize: Int(b[21] & 0x03) + 1, profileIDC: b[1] & 0x1F,
                                       levelIDC: b[12], bitDepthLuma: Int(b[17] & 0x07) + 8,
                                       bitDepthChroma: Int(b[18] & 0x07) + 8, chromaFormat: Int(b[16] & 0x03), nalUnits: [])
        var i = 23
        let arrays = Int(b[22])
        for _ in 0..<arrays {
            guard i + 3 <= b.count else { throw FormatError.invalidCodecPrivate("hvcC array truncated") }
            let type = b[i] & 0x3F
            let count = Int(b[i + 1]) << 8 | Int(b[i + 2])
            i += 3
            for _ in 0..<count {
                guard i + 2 <= b.count else { throw FormatError.invalidCodecPrivate("hvcC NAL length") }
                let len = Int(b[i]) << 8 | Int(b[i + 1])
                i += 2
                guard i + len <= b.count else { throw FormatError.invalidCodecPrivate("hvcC NAL truncated") }
                cfg.nalUnits.append((type, Data(b[i..<(i + len)])))
                i += len
            }
        }
        return cfg
    }

    public static func parseAVCC(_ d: Data) throws -> DecoderConfiguration {
        let b = [UInt8](d)
        guard b.count >= 7, b[0] == 1 else { throw FormatError.invalidCodecPrivate("avcC too short or version != 1") }
        var cfg = DecoderConfiguration(codec: .avc, nalLengthSize: Int(b[4] & 0x03) + 1, profileIDC: b[1], levelIDC: b[3],
                                       bitDepthLuma: nil, bitDepthChroma: nil, chromaFormat: nil, nalUnits: [])
        var i = 6 // after numOfSequenceParameterSets (byte 5)
        func readUnits(_ n: Int) throws {
            for _ in 0..<n {
                guard i + 2 <= b.count else { throw FormatError.invalidCodecPrivate("avcC NAL length") }
                let len = Int(b[i]) << 8 | Int(b[i + 1])
                i += 2
                guard i + len <= b.count, len > 0 else { throw FormatError.invalidCodecPrivate("avcC NAL truncated") }
                cfg.nalUnits.append((b[i] & 0x1F, Data(b[i..<(i + len)])))
                i += len
            }
        }
        try readUnits(Int(b[5] & 0x1F))
        guard i < b.count else { return cfg }
        let pps = Int(b[i]); i += 1
        try readUnits(pps)
        return cfg
    }
}

public enum FormatError: Error, CustomStringConvertible, Sendable {
    case invalidCodecPrivate(String)
    case unsupportedCodec(String)
    case coreMedia(String, OSStatus)

    public var description: String {
        switch self {
        case let .invalidCodecPrivate(s): "CodecPrivate invalid: \(s)"
        case let .unsupportedCodec(c): "Codec not supported: \(c)"
        case let .coreMedia(what, status): "\(what) failed (OSStatus \(status))"
        }
    }
}

/// HDR information from SEI messages (HEVC/AVC), fallback if the container has no `Colour` information.
public struct SEIHDRInfo: Sendable, Equatable {
    /// mastering_display_colour_volume (payloadType 137), 24 bytes as in the bitstream
    public var masteringDisplay: Data?
    /// content_light_level_info (payloadType 144), 4 bytes
    public var contentLightLevel: Data?

    public static func parse(seiNALs: [Data], codec: DecoderConfiguration.Codec) -> SEIHDRInfo {
        var out = SEIHDRInfo()
        for nal in seiNALs {
            let header = codec == .hevc ? 2 : 1
            guard nal.count > header else { continue }
            let rbsp = removeEmulationPrevention([UInt8](nal.dropFirst(header)))
            var i = 0
            // Each message needs at least a type and a size byte; the last byte is rbsp_trailing_bits (0x80).
            while i + 1 < rbsp.count {
                var type = 0
                while i < rbsp.count, rbsp[i] == 0xFF { type += 255; i += 1 }
                guard i < rbsp.count else { break }
                type += Int(rbsp[i]); i += 1
                var size = 0
                while i < rbsp.count, rbsp[i] == 0xFF { size += 255; i += 1 }
                guard i < rbsp.count else { break }
                size += Int(rbsp[i]); i += 1
                guard i + size <= rbsp.count else { break }
                let payload = Data(rbsp[i..<(i + size)])
                if type == 137, size == 24 { out.masteringDisplay = payload }
                if type == 144, size == 4 { out.contentLightLevel = payload }
                i += size
            }
        }
        return out
    }

    static func removeEmulationPrevention(_ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        var zeros = 0
        for x in b {
            if zeros >= 2, x == 0x03 { zeros = 0; continue }
            zeros = x == 0 ? zeros + 1 : 0
            out.append(x)
        }
        return out
    }
}
