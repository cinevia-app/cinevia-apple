import CoreMedia
import Foundation
import VC1Core
import VideoToolbox

/// Where a color specification comes from, for diagnostics and the spike report.
public enum MetadataSource: String, Sendable {
    case container = "Container (Matroska Colour)"
    case sei = "SEI in CodecPrivate"
    case parameterSets = "VUI of the parameter sets (CoreMedia)"
    case none = "none"
}

/// Result of building the format for a video track.
public struct VideoFormat: @unchecked Sendable {
    public let formatDescription: CMVideoFormatDescription
    public let codecType: CMVideoCodecType
    public let configuration: DecoderConfiguration?
    public let colourSource: MetadataSource
    public let masteringSource: MetadataSource
    public let lightLevelSource: MetadataSource
    public let dimensions: CMVideoDimensions
    public let frameRate: Double?
    /// Dolby Vision from the container (BlockAdditionMapping dvcC/dvvC) and what the engine makes of it
    public internal(set) var dolbyVision: DolbyVisionInfo? = nil
    /// Profile 7 -> 8.1 or base layer only: rewrites every frame before the sample buffer
    public internal(set) var sampleRewriter: DolbyVisionSampleRewriter? = nil
    /// VC-1: sequence and entry-point headers for `VC1VideoPath`
    public internal(set) var vc1Headers: [UInt8]? = nil
    /// The packets carry decoding instead of display times: VC-1 in Matroska as V_MS/VFW/FOURCC
    public internal(set) var hasDecodeTimes = false

    public var extensions: [String: Any] {
        (CMFormatDescriptionGetExtensions(formatDescription) as? [String: Any]) ?? [:]
    }

    /// Pixel aspect ratio of the format description (h:v), nil = square
    public var pixelAspect: (h: Int, v: Int)? {
        guard let d = extensions[kCMFormatDescriptionExtension_PixelAspectRatio as String] as? [String: Any],
              let h = (d[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String] as? NSNumber)?.intValue,
              let v = (d[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String] as? NSNumber)?.intValue,
              h > 0, v > 0, h != v else { return nil }
        return (h, v)
    }

    /// Display aspect ratio (width x PAR / height) as text: "16:9", "4:3", "2.35:1"
    public var displayAspectText: String {
        let p = pixelAspect ?? (1, 1)
        return Self.aspectText(width: Double(dimensions.width) * Double(p.h) / Double(p.v), height: Double(dimensions.height))
    }

    /// Names common ratios (1 % tolerance), otherwise "x.xx:1"
    public static func aspectText(width: Double, height: Double) -> String {
        guard width > 0, height > 0 else { return "-" }
        let r = width / height
        for (name, value) in [("4:3", 4.0 / 3), ("16:9", 16.0 / 9), ("1.85:1", 1.85), ("2.21:1", 2.21), ("2.35:1", 2.35),
                             ("2.39:1", 2.39), ("1:1", 1), ("5:4", 1.25), ("3:2", 1.5)] where abs(r / value - 1) < 0.01 {
            return name
        }
        return String(format: "%.2f:1", r)
    }

    /// HDR transfer PQ or HLG, or Dolby Vision (profile 5 carries no transfer value)
    public var isHDR: Bool {
        if dolbyVision?.output != nil { return true }
        let tf = extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        return tf == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
            || tf == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
    }
}

public enum VideoFormatFactory {
    /// Builds the CMVideoFormatDescription for a Matroska video track.
    /// HEVC/AVC: hvcC/avcC as an atom, color information from the container, otherwise SEI, otherwise VUI (via CoreMedia).
    public static func make(for track: MediaTrack) throws -> VideoFormat {
        guard let v = track.video else { throw FormatError.unsupportedCodec("\(track.codecID) without video element") }
        switch track.codecID {
        case "V_MPEGH/ISO/HEVC":
            guard let cp = track.codecPrivate else { throw FormatError.invalidCodecPrivate("HEVC without hvcC") }
            return try makeHEVCOrAVC(track: track, video: v, config: try .parseHVCC(cp), atomKey: "hvcC", atom: cp,
                                     codecType: kCMVideoCodecType_HEVC)
        case "V_MPEG4/ISO/AVC":
            guard let cp = track.codecPrivate else { throw FormatError.invalidCodecPrivate("AVC without avcC") }
            return try makeHEVCOrAVC(track: track, video: v, config: try .parseAVCC(cp), atomKey: "avcC", atom: cp,
                                     codecType: kCMVideoCodecType_H264)
        case "V_MPEG2", "V_MPEG1":
            return try makeMPEG2(track: track, video: v)
        case _ where VideoDecoderSupport.codec(of: track) == .vc1:
            return try makeVC1(track: track, video: v)
        default:
            throw FormatError.unsupportedCodec(track.codecID)
        }
    }

    static func makeHEVCOrAVC(track: MediaTrack, video v: VideoSettings, config: DecoderConfiguration,
                              atomKey: String, atom: Data, codecType: CMVideoCodecType) throws -> VideoFormat {
        var ext: [CFString: Any] = [:]
        var atoms: [String: Data] = [atomKey: atom]
        // Dolby Vision (HEVC only): profile 5 as 'dvh1' + dvcC, 8.x and 7 -> 8.1 as 'hvc1' + dvvC (like AVFoundation from MP4)
        var codecType = codecType
        var dolbyVision: DolbyVisionInfo?
        if codecType == kCMVideoCodecType_HEVC, let dv = track.dolbyVisionConfiguration {
            let info = DolbyVisionInfo(source: dv)
            dolbyVision = info
            if let out = info.output { atoms[out.atomName] = out.data }
            if info.mode == .profile5 { codecType = kCMVideoCodecType_DolbyVisionHEVC }
        }
        ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = atoms
        if let par = pixelAspectRatio(v) { ext[kCMFormatDescriptionExtension_PixelAspectRatio] = par }
        else if let par = (try? vuiExtensions(config))?[kCMFormatDescriptionExtension_PixelAspectRatio], !isSquare(par) {
            // Container without display information (or DisplayUnit 4): aspect ratio from the VUI (SAR, e.g. 64:45 for DVDs)
            ext[kCMFormatDescriptionExtension_PixelAspectRatio] = par
        }
        if let bits = config.bitDepthLuma, bits > 8 { ext[kCMFormatDescriptionExtension_BitsPerComponent] = bits }

        // 1) Color information from the container
        var colourSource = MetadataSource.none
        let colour = v.colour
        let containerColour = colourExtensions(colour)
        if !containerColour.isEmpty {
            ext.merge(containerColour) { $1 }
            colourSource = .container
        }
        // 2) Missing basic information from the VUI: CoreMedia reads it from the parameter sets when building.
        if ext[kCMFormatDescriptionExtension_TransferFunction] == nil || ext[kCMFormatDescriptionExtension_ColorPrimaries] == nil {
            if let vui = try? vuiExtensions(config) {
                for (k, val) in vui where ext[k] == nil && k != kCMFormatDescriptionExtension_PixelAspectRatio {
                    ext[k] = val
                    if colourSource == .none { colourSource = .parameterSets }
                }
            }
        }

        // Mastering display / content light level: container, otherwise SEI in the hvcC
        let sei = SEIHDRInfo.parse(seiNALs: config.seiUnits, codec: config.codec)
        var masteringSource = MetadataSource.none
        var lightSource = MetadataSource.none
        if let m = colour.mastering {
            ext[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] = masteringDisplayData(m)
            masteringSource = .container
        } else if let m = sei.masteringDisplay {
            ext[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] = m
            masteringSource = .sei
        }
        if let cll = colour.maxCLL, let caseItem = colour.maxCase {
            ext[kCMFormatDescriptionExtension_ContentLightLevelInfo] = contentLightLevelData(maxCLL: cll, maxCase: caseItem)
            lightSource = .container
        } else if let c = sei.contentLightLevel {
            ext[kCMFormatDescriptionExtension_ContentLightLevelInfo] = c
            lightSource = .sei
        }

        var fd: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codecType,
                                                    width: Int32(v.pixelWidth), height: Int32(v.pixelHeight),
                                                    extensions: ext as CFDictionary, formatDescriptionOut: &fd)
        guard status == noErr, let fd else { throw FormatError.coreMedia("CMVideoFormatDescriptionCreate", status) }
        var format = VideoFormat(formatDescription: fd, codecType: codecType, configuration: config, colourSource: colourSource,
                                 masteringSource: masteringSource, lightLevelSource: lightSource,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: track.frameRate)
        if let dolbyVision {
            format.dolbyVision = dolbyVision
            format.sampleRewriter = DolbyVisionSampleRewriter(mode: dolbyVision.mode, nalLengthSize: config.nalLengthSize)
        }
        return format
    }

    /// Color information that CoreMedia derives from the parameter sets (VUI).
    static func vuiExtensions(_ config: DecoderConfiguration) throws -> [CFString: Any] {
        let sets = config.parameterSets
        guard !sets.isEmpty else { return [:] }
        var fd: CMFormatDescription?
        let status: OSStatus = withPointers(sets) { ptrs, sizes in
            switch config.codec {
            case .hevc:
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: Int32(config.nalLengthSize), extensions: nil,
                    formatDescriptionOut: &fd)
            case .avc:
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: Int32(config.nalLengthSize), formatDescriptionOut: &fd)
            }
        }
        guard status == noErr, let fd, let ext = CMFormatDescriptionGetExtensions(fd) as? [CFString: Any] else {
            throw FormatError.coreMedia("FormatDescriptionCreateFromParameterSets", status)
        }
        let keys: [CFString] = [kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionExtension_YCbCrMatrix, kCMFormatDescriptionExtension_FullRangeVideo,
                                kCMFormatDescriptionExtension_PixelAspectRatio]
        return ext.filter { keys.contains($0.key) }
    }

    private static func withPointers<R>(_ sets: [Data], _ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>) -> R) -> R {
        let buffers = sets.map { d -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: d.count)
            d.copyBytes(to: p, count: d.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        let ptrs = buffers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        return ptrs.withUnsafeBufferPointer { p in sizes.withUnsafeBufferPointer { s in body(p.baseAddress!, s.baseAddress!) } }
    }

    /// VC-1 of the advanced profile for the engine's own decoder. Unknown colors count as BT.709 (HD) or BT.601, so that
    /// the picture does not depend on a guess of the system.
    static func makeVC1(track: MediaTrack, video v: VideoSettings) throws -> VideoFormat {
        guard let cp = track.codecPrivate, let info = VC1StreamInfo([UInt8](cp)) else {
            throw FormatError.invalidCodecPrivate("VC-1 without sequence header of the advanced profile")
        }
        var ext: [CFString: Any] = [:]
        let container = colourExtensions(v.colour)
        let color = info.sequence.color
        let hd = info.height > 576
        ext[kCMFormatDescriptionExtension_ColorPrimaries] = color.flatMap { primaries(UInt64($0.primaries)) }
            ?? (hd ? kCMFormatDescriptionColorPrimaries_ITU_R_709_2 : kCMFormatDescriptionColorPrimaries_SMPTE_C)
        ext[kCMFormatDescriptionExtension_TransferFunction] = color.flatMap { transfer(UInt64($0.transfer)) }
            ?? kCMFormatDescriptionTransferFunction_ITU_R_709_2
        ext[kCMFormatDescriptionExtension_YCbCrMatrix] = color.flatMap { matrix(UInt64($0.matrix)) }
            ?? (hd ? kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 : kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4)
        ext.merge(container) { $1 }
        if let par = pixelAspectRatio(v) {
            ext[kCMFormatDescriptionExtension_PixelAspectRatio] = par
        } else if v.displayWidth == nil, info.sequence.sampleAspect.0 != info.sequence.sampleAspect.1 {
            ext[kCMFormatDescriptionExtension_PixelAspectRatio] = [
                kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: info.sequence.sampleAspect.0,
                kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: info.sequence.sampleAspect.1]
        }
        var fd: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: VideoDecoderSupport.vc1,
                                                    width: Int32(info.width), height: Int32(info.height),
                                                    extensions: ext as CFDictionary, formatDescriptionOut: &fd)
        guard status == noErr, let fd else { throw FormatError.coreMedia("CMVideoFormatDescriptionCreate VC-1", status) }
        var f = VideoFormat(formatDescription: fd, codecType: VideoDecoderSupport.vc1, configuration: nil,
                            colourSource: !container.isEmpty ? .container : color != nil ? .parameterSets : .none,
                            masteringSource: .none, lightLevelSource: .none,
                            dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: track.frameRate)
        f.vc1Headers = info.headers
        f.hasDecodeTimes = track.codecID == "V_MS/VFW/FOURCC"
        return f
    }

    static func makeMPEG2(track: MediaTrack, video v: VideoSettings) throws -> VideoFormat {
        var ext: [CFString: Any] = [:]
        if let par = pixelAspectRatio(v) { ext[kCMFormatDescriptionExtension_PixelAspectRatio] = par }
        ext.merge(colourExtensions(v.colour)) { $1 }
        let codec: CMVideoCodecType = track.codecID == "V_MPEG1" ? kCMVideoCodecType_MPEG1Video : kCMVideoCodecType_MPEG2Video
        var fd: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codec,
                                                    width: Int32(v.pixelWidth), height: Int32(v.pixelHeight),
                                                    extensions: ext.isEmpty ? nil : ext as CFDictionary, formatDescriptionOut: &fd)
        guard status == noErr, let fd else { throw FormatError.coreMedia("CMVideoFormatDescriptionCreate MPEG-2", status) }
        return VideoFormat(formatDescription: fd, codecType: codec, configuration: nil, colourSource: ext.isEmpty ? .none : .container,
                           masteringSource: .none, lightLevelSource: .none,
                           dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: track.frameRate)
    }

    // MARK: - Mappings

    /// DisplayUnit 0 (pixels), 1 (cm), 2 (inches) and 3 (aspect ratio, e.g. 16 x 9 for DVDs from the converter with
    /// `-aspect 16:9`) all give the ratio; only 4 (unknown) does not.
    static func pixelAspectRatio(_ v: VideoSettings) -> [CFString: Int]? {
        guard v.displayUnit <= 3, let dw = v.displayWidth, let dh = v.displayHeight, dw > 0, dh > 0,
              v.pixelWidth > 0, v.pixelHeight > 0 else { return nil }
        // PAR = (DW/DH) / (PW/PH) = DW*PH : DH*PW
        var h = dw * v.pixelHeight, s = dh * v.pixelWidth
        guard h != s else { return nil }
        let g = gcd(h, s); h /= g; s /= g
        return [kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: h,
                kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: s]
    }

    /// PAR entry from CoreMedia square (or unreadable)?
    static func isSquare(_ par: Any) -> Bool {
        guard let d = par as? NSDictionary,
              let h = (d[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] as? NSNumber)?.intValue,
              let v = (d[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] as? NSNumber)?.intValue else { return true }
        return h == v || h <= 0 || v <= 0
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? max(a, 1) : gcd(b, a % b) }

    /// Matroska Colour (code points ISO/IEC 23091-2) -> CoreMedia extensions.
    static func colourExtensions(_ c: ColourInfo) -> [CFString: Any] {
        var ext: [CFString: Any] = [:]
        if let p = c.primaries, let v = primaries(p) { ext[kCMFormatDescriptionExtension_ColorPrimaries] = v }
        if let t = c.transferCharacteristics, let v = transfer(t) { ext[kCMFormatDescriptionExtension_TransferFunction] = v }
        if let m = c.matrixCoefficients, let v = matrix(m) { ext[kCMFormatDescriptionExtension_YCbCrMatrix] = v }
        if let r = c.range, r == 1 || r == 2 { ext[kCMFormatDescriptionExtension_FullRangeVideo] = r == 2 }
        return ext
    }

    static func primaries(_ code: UInt64) -> CFString? {
        switch code {
        case 1: kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        case 5, 6: kCMFormatDescriptionColorPrimaries_SMPTE_C // 470BG/170M: CoreMedia knows EBU_3213 and SMPTE_C
        case 9: kCMFormatDescriptionColorPrimaries_ITU_R_2020
        case 11: kCMFormatDescriptionColorPrimaries_DCI_P3
        case 12: kCMFormatDescriptionColorPrimaries_P3_D65
        case 22: kCMFormatDescriptionColorPrimaries_EBU_3213
        default: nil
        }
    }

    static func transfer(_ code: UInt64) -> CFString? {
        switch code {
        case 1, 6: kCMFormatDescriptionTransferFunction_ITU_R_709_2
        case 7: kCMFormatDescriptionTransferFunction_SMPTE_240M_1995
        case 8: kCMFormatDescriptionTransferFunction_Linear
        case 13: kCMFormatDescriptionTransferFunction_sRGB
        case 14, 15: kCMFormatDescriptionTransferFunction_ITU_R_2020
        case 16: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
        case 17: kCMFormatDescriptionTransferFunction_SMPTE_ST_428_1
        case 18: kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
        default: nil
        }
    }

    static func matrix(_ code: UInt64) -> CFString? {
        switch code {
        case 1: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        case 5, 6: kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4
        case 7: kCMFormatDescriptionYCbCrMatrix_SMPTE_240M_1995
        case 9, 10: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
        default: nil
        }
    }

    /// 24 bytes big-endian like SEI mastering_display_colour_volume: primaries in the order
    /// G, B, R (each x, y in 0.00002), white point x, y, max. and min. luminance in 0.0001 cd/m².
    public static func masteringDisplayData(_ m: MasteringDisplay) -> Data {
        var d = Data()
        func u16(_ v: Double) { let x = UInt16(clamping: Int((v * 50_000).rounded())); d.append(UInt8(x >> 8)); d.append(UInt8(x & 0xFF)) }
        func u32(_ v: Double) {
            let x = UInt32(clamping: Int((v * 10_000).rounded()))
            d.append(contentsOf: [UInt8(x >> 24), UInt8((x >> 16) & 0xFF), UInt8((x >> 8) & 0xFF), UInt8(x & 0xFF)])
        }
        u16(m.green.x); u16(m.green.y)
        u16(m.blue.x); u16(m.blue.y)
        u16(m.red.x); u16(m.red.y)
        u16(m.whitePoint.x); u16(m.whitePoint.y)
        u32(m.maxLuminance); u32(m.minLuminance)
        return d
    }

    /// 4 bytes big-endian: MaxCLL, MaxFALL in cd/m².
    public static func contentLightLevelData(maxCLL: UInt64, maxCase: UInt64) -> Data {
        let a = UInt16(clamping: maxCLL), b = UInt16(clamping: maxCase)
        return Data([UInt8(a >> 8), UInt8(a & 0xFF), UInt8(b >> 8), UInt8(b & 0xFF)])
    }
}

extension VideoFormat {
    /// Fallback to the server's aspect ratio (`tech.video.display_width`/`display_height`): only if
    /// neither container nor VUI names one (`pixelAspect` nil) and the display differs from the stored
    /// pixels. Returns nil if there is nothing to do.
    public func withDisplaySize(width: Int, height: Int) -> VideoFormat? {
        guard pixelAspect == nil, width > 0, height > 0, dimensions.width > 0, dimensions.height > 0 else { return nil }
        // PAR = (display W / H) / (stored W / H) = AB * GH : AH * GB
        var h = width * Int(dimensions.height), v = height * Int(dimensions.width)
        guard h != v else { return nil }
        func greatestCommonDivisor(_ a: Int, _ b: Int) -> Int { b == 0 ? max(a, 1) : greatestCommonDivisor(b, a % b) }
        let g = greatestCommonDivisor(h, v); h /= g; v /= g
        var ext = (CMFormatDescriptionGetExtensions(formatDescription) as? [CFString: Any]) ?? [:]
        ext[kCMFormatDescriptionExtension_PixelAspectRatio] = [kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: h,
                                                               kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: v]
        var fd: CMVideoFormatDescription?
        let st = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                                codecType: CMFormatDescriptionGetMediaSubType(formatDescription),
                                                width: dimensions.width, height: dimensions.height,
                                                extensions: ext as CFDictionary, formatDescriptionOut: &fd)
        guard st == noErr, let fd else { return nil }
        var new = VideoFormat(formatDescription: fd, codecType: codecType, configuration: configuration, colourSource: colourSource,
                              masteringSource: masteringSource, lightLevelSource: lightLevelSource, dimensions: dimensions,
                              frameRate: frameRate)
        new.dolbyVision = dolbyVision
        new.sampleRewriter = sampleRewriter
        new.vc1Headers = vc1Headers
        new.hasDecodeTimes = hasDecodeTimes
        return new
    }
}
