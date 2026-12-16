import Foundation

// Dolby Vision in Matroska: Die Konfiguration steht als BlockAdditionMapping (BlockAddIDType 'dvcC' bis Profil 7,
// 'dvvC' ab Profil 8) mit dem 24-Byte-Konfigurationssatz in BlockAddIDExtraData. Die RPU (Metadaten je Bild) steht im
// Bild selbst als HEVC-NAL-Einheit Typ 62, bei Profil 7 (Blu-ray, zwei Schichten in einer Spur, wie MakeMKV sie
// schreibt) die Erweiterungsschicht als NAL-Typ 63. BlockAdditions (BlockAdditional) traegt bei Dolby Vision nichts.
//
// Apple beschreibt Dolby Vision wie in MP4: Profil 5 als Codec 'dvh1' mit hvcC + dvcC, Profil 8.x als 'hvc1' mit
// hvcC + dvvC (abwaertsvertraeglich). Profil 7 kann kein Apple-Geraet; die Engine setzt es auf 8.1 um: die
// Erweiterungsschicht faellt weg, die RPU verliert die NLQ-Daten und meldet "keine Restschicht".

/// Dolby Vision Decoder Configuration Record (dvcC/dvvC/dvwC), 24 Byte.
public struct DolbyVisionConfiguration: Sendable, Equatable {
    public var versionMajor: UInt8 = 1
    public var versionMinor: UInt8 = 0
    public var profile: Int
    public var level: Int
    public var rpuPresent: Bool
    public var elPresent: Bool
    public var blPresent: Bool
    /// 0 = keine (Profil 5, IPTPQc2), 1 = HDR10, 2 = SDR, 4 = HLG, 6 = Blu-ray HDR10 (Profil 7)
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

    /// Atomname in der Sample-Beschreibung: dvcC bis Profil 7, dvvC fuer 8 bis 10.
    public var atomName: String { profile <= 7 ? "dvcC" : "dvvC" }

    /// "8.1", "5", "7.6" (Profil.Kompatibilitaet; bei 5 ohne Kompatibilitaet).
    public var name: String { blSignalCompatibilityID == 0 ? "\(profile)" : "\(profile).\(blSignalCompatibilityID)" }

    /// Konfiguration fuer den Strom nach der Umsetzung von Profil 7 auf 8.1.
    public var asProfile81: DolbyVisionConfiguration {
        var c = DolbyVisionConfiguration(profile: 8, level: level, blSignalCompatibilityID: 1)
        c.versionMajor = versionMajor
        c.versionMinor = versionMinor
        return c
    }
}

/// Was die Engine mit einer Dolby-Vision-Spur macht.
public enum DolbyVisionMode: Sendable, Equatable {
    /// Profil 5: 'dvh1', ohne Dolby Vision ist das Bild falsch (IPTPQc2).
    case profile5
    /// Profil 8.x: 'hvc1' + dvvC, die Basisschicht ist HDR10/SDR/HLG.
    case profile8
    /// Profil 7 (Blu-ray): Erweiterungsschicht verwerfen, RPU nach 8.1 umsetzen.
    case profile7To81
    /// Profil, das die Engine nicht nach Dolby Vision bringt (4, 7 ohne RPU …): nur die Basisschicht, RPU und
    /// Erweiterungsschicht werden entfernt.
    case baseLayerOnly
}

public struct DolbyVisionInfo: Sendable, Equatable {
    /// Konfiguration aus dem Container
    public var source: DolbyVisionConfiguration
    /// Konfiguration, mit der die Engine das Format beschreibt (nil bei `baseLayerOnly`)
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

    /// Fuer Diagnose und Spurliste: "Dolby Vision 8.1", "Dolby Vision 7.6 -> 8.1".
    public var description: String {
        switch mode {
        case .profile5, .profile8: "Dolby Vision \(source.name)"
        case .profile7To81: "Dolby Vision \(source.name) -> 8.1"
        case .baseLayerOnly: "Dolby Vision \(source.name) (nur Basisschicht)"
        }
    }
}

public extension MediaTrack {
    /// Dolby-Vision-Konfiguration aus den BlockAdditionMappings (Matroska).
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
        case .notAnRPU: "keine Dolby-Vision-RPU (Praefix 0x19 fehlt)"
        case let .unsupported(s): "RPU nicht umsetzbar: \(s)"
        case let .malformed(s): "RPU fehlerhaft: \(s)"
        }
    }
}

/// RPU-Umsetzung von Profil 7 (MEL/FEL) nach 8.1. Syntax nach ETSI GS CCM 001 (rpu_data_header, rpu_data_mapping,
/// rpu_data_nlq, vdr_dm_data_payload). Die Daten werden nicht neu kodiert, sondern bitweise kopiert; entfernt werden
/// `nlq_method_idc` mit den NLQ-Pivots im Kopf und die NLQ-Daten, gesetzt werden `el_spatial_resampling_filter_flag = 0`
/// und `disable_residual_flag = 1`. Danach neue Ausrichtung, CRC-32 (MPEG-2) und Endbyte 0x80.
public enum DolbyVisionRPU {
    /// Kopf und Lage der Abschnitte einer RPU (Bitpositionen ab dem Byte nach dem Praefix 0x19).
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
        /// Kopfteil mit nlq_method_idc und den NLQ-Pivots
        public var nlqHeader: Range<Int>?
        public var nlqData: Range<Int>?
        public var mappingEnd = 0
        /// Beginn der Fuellbits vor den Erweiterungsbloecken des DM-Teils und Ende der Ausrichtung
        public var dmAlignment: Range<Int>?
        /// Ende der Nutzdaten (Beginn der CRC)
        public var payloadEnd = 0
        public var crcStored: UInt32 = 0
        public var crcComputed: UInt32 = 0
    }

    /// Liest die Lage der Abschnitte. `rbsp` beginnt mit 0x19 (ohne NAL-Kopf, ohne Emulationsschutz).
    public static func layout(rbsp: [UInt8], disableResidualDefault: Bool = true) throws -> Layout {
        guard rbsp.first == 0x19 else { throw DolbyVisionError.notAnRPU }
        guard rbsp.count >= 7, rbsp.last == 0x80 else { throw DolbyVisionError.malformed("Ende 0x80 fehlt") }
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
            throw DolbyVisionError.unsupported("RPU ohne vdr_seq_info (Werte aus der vorigen RPU)")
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
                guard n <= 9 else { throw DolbyVisionError.malformed("\(n) Pivots") }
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
            guard nx == 1, ny == 1 else { throw DolbyVisionError.unsupported("\(nx)×\(ny) Partitionen") }
            // rpu_data_mapping: bei einer Partition ohne Praediktoren kein mapping_param_pred_flag
            for cmp in 0..<3 {
                for _ in 0..<pieces[cmp] {
                    let idc = r.ue()
                    switch idc {
                    case 0: // Polynom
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
            r.skip(9 * 16 + 3 * 32 + 9 * 16) // ycc_to_rgb, Offsets, rgb_to_lms
            r.skip(16 + 16 + 16 + 32) // signal_eotf, Parameter
            r.skip(5 + 2 + 2 + 2 + 12 + 12 + 10) // signal_*, source_min/max_pq, source_diagonal
            let blocks = r.ue()
            if blocks > 0 {
                let s = r.pos
                while r.pos % 8 != 0 { r.skip(1) }
                L.dmAlignment = s..<r.pos
            }
        }
        if L.mappingEnd == 0 { L.mappingEnd = r.pos }
        guard !r.overrun, r.pos <= L.payloadEnd else { throw DolbyVisionError.malformed("zu kurz") }
        return L
    }

    /// Setzt eine RPU (rbsp ab 0x19) nach Profil 8.1 um. Ohne Restschicht bleibt nur die CRC gleich.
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
            // Ab hier steht alles in der Quelle auf Bytegrenze und bleibt es im Ziel
            w.append(bytes: body[(a.upperBound / 8)..<(L.payloadEnd / 8)])
        } else {
            // Rest bis zur CRC: ohne Erweiterungsbloecke nur Fuellbits (oder ein DM-Teil ohne Ausrichtung)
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

    // MARK: - Emulationsschutz (H.265 7.4.2)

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

/// Schreibt die Bilder einer Dolby-Vision-Spur fuer die Ausgabe um (laengenpraefixierte NAL-Einheiten wie in MKV/MP4).
/// Profil 7 -> 8.1: NAL 63 (Erweiterungsschicht) faellt weg, NAL 62 (RPU) wird umgesetzt. Nur Basisschicht: 62 und 63
/// fallen weg. Scheitert eine RPU, faellt sie weg (das Bild bleibt HDR10); gezaehlt in `statistik`.
public final class DolbyVisionSampleRewriter: @unchecked Sendable {
    public struct Statistik: Sendable, Equatable {
        public var bilder = 0
        public var rpuUmgesetzt = 0
        public var rpuVerworfen = 0
        public var erweiterungVerworfen = 0
        public var letzterFehler: String?
    }

    public let mode: DolbyVisionMode
    let nalLengthSize: Int
    private let lock = NSLock()
    private var stat = Statistik()

    public init?(mode: DolbyVisionMode, nalLengthSize: Int) {
        guard mode == .profile7To81 || mode == .baseLayerOnly, (1...4).contains(nalLengthSize) else { return nil }
        self.mode = mode
        self.nalLengthSize = nalLengthSize
    }

    public var statistik: Statistik { lock.withLock { stat } }

    public func rewrite(_ frame: Data) -> Data {
        let b = [UInt8](frame)
        var out = [UInt8](); out.reserveCapacity(b.count)
        var o = 0
        var s = Statistik()
        s.bilder = 1
        while o + nalLengthSize <= b.count {
            var n = 0
            for i in 0..<nalLengthSize { n = n << 8 | Int(b[o + i]) }
            let start = o + nalLengthSize, end = min(start + n, b.count)
            o = start + n
            guard end > start else { continue }
            let type = (b[start] >> 1) & 0x3F
            switch type {
            case 63:
                s.erweiterungVerworfen += 1
                continue
            case 62 where mode == .baseLayerOnly:
                s.rpuVerworfen += 1
                continue
            case 62 where end - start > 2:
                do {
                    let rbsp = DolbyVisionRPU.removeEmulationPrevention(b[(start + 2)..<end])
                    let neu = DolbyVisionRPU.addEmulationPrevention(try DolbyVisionRPU.convertToProfile81(rbsp: rbsp))
                    append(nal: Array(b[start..<(start + 2)]) + neu, to: &out)
                    s.rpuUmgesetzt += 1
                } catch {
                    s.rpuVerworfen += 1
                    s.letzterFehler = "\(error)"
                }
                continue
            default:
                break
            }
            out += b[(start - nalLengthSize)..<end]
        }
        lock.withLock {
            stat.bilder += s.bilder
            stat.rpuUmgesetzt += s.rpuUmgesetzt
            stat.rpuVerworfen += s.rpuVerworfen
            stat.erweiterungVerworfen += s.erweiterungVerworfen
            if let f = s.letzterFehler { stat.letzterFehler = f }
        }
        return Data(out)
    }

    private func append(nal: [UInt8], to out: inout [UInt8]) {
        let n = nal.count
        for i in stride(from: nalLengthSize - 1, through: 0, by: -1) { out.append(UInt8((n >> (8 * i)) & 0xFF)) }
        out += nal
    }
}

/// Bits schreiben, MSB zuerst.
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

    /// Nur auf Bytegrenze.
    mutating func append(bytes b: ArraySlice<UInt8>) {
        precondition(used == 0)
        bytes += b
    }
}
