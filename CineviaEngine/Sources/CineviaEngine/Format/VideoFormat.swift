import CoreMedia
import Foundation
import VideoToolbox

/// Woher eine Farbangabe stammt, fuer Diagnose und Spike-Bericht.
public enum MetadataSource: String, Sendable {
    case container = "Container (Matroska Colour)"
    case sei = "SEI im CodecPrivate"
    case parameterSets = "VUI der Parametersaetze (CoreMedia)"
    case none = "keine"
}

/// Ergebnis der Formatbildung fuer eine Videospur.
public struct VideoFormat: @unchecked Sendable {
    public let formatDescription: CMVideoFormatDescription
    public let codecType: CMVideoCodecType
    public let configuration: DecoderConfiguration?
    public let colourSource: MetadataSource
    public let masteringSource: MetadataSource
    public let lightLevelSource: MetadataSource
    public let dimensions: CMVideoDimensions
    public let frameRate: Double?
    /// Dolby Vision aus dem Container (BlockAdditionMapping dvcC/dvvC) und was die Engine daraus macht
    public internal(set) var dolbyVision: DolbyVisionInfo? = nil
    /// Profil 7 -> 8.1 oder nur Basisschicht: schreibt jedes Bild vor dem Sample-Buffer um
    public internal(set) var sampleRewriter: DolbyVisionSampleRewriter? = nil

    public var extensions: [String: Any] {
        (CMFormatDescriptionGetExtensions(formatDescription) as? [String: Any]) ?? [:]
    }

    /// Pixel-Seitenverhaeltnis der Formatbeschreibung (h:v), nil = quadratisch
    public var pixelAspect: (h: Int, v: Int)? {
        guard let d = extensions[kCMFormatDescriptionExtension_PixelAspectRatio as String] as? [String: Any],
              let h = (d[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String] as? NSNumber)?.intValue,
              let v = (d[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String] as? NSNumber)?.intValue,
              h > 0, v > 0, h != v else { return nil }
        return (h, v)
    }

    /// Anzeige-Seitenverhaeltnis (Breite x PAR / Hoehe) als Text: "16:9", "4:3", "2.35:1"
    public var displayAspectText: String {
        let p = pixelAspect ?? (1, 1)
        return Self.aspectText(width: Double(dimensions.width) * Double(p.h) / Double(p.v), height: Double(dimensions.height))
    }

    /// Nennt gaengige Verhaeltnisse beim Namen (1 % Spielraum), sonst "x.xx:1"
    public static func aspectText(width: Double, height: Double) -> String {
        guard width > 0, height > 0 else { return "-" }
        let r = width / height
        for (name, wert) in [("4:3", 4.0 / 3), ("16:9", 16.0 / 9), ("1.85:1", 1.85), ("2.21:1", 2.21), ("2.35:1", 2.35),
                             ("2.39:1", 2.39), ("1:1", 1), ("5:4", 1.25), ("3:2", 1.5)] where abs(r / wert - 1) < 0.01 {
            return name
        }
        return String(format: "%.2f:1", r)
    }

    /// HDR-Transfer PQ oder HLG, oder Dolby Vision (Profil 5 traegt keine Transferangabe)
    public var isHDR: Bool {
        if dolbyVision?.output != nil { return true }
        let tf = extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        return tf == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
            || tf == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
    }
}

public enum VideoFormatFactory {
    /// Baut die CMVideoFormatDescription fuer eine Matroska-Videospur.
    /// HEVC/AVC: hvcC/avcC als Atom, Farbangaben aus Container, sonst SEI, sonst VUI (ueber CoreMedia).
    public static func make(for track: MediaTrack) throws -> VideoFormat {
        guard let v = track.video else { throw FormatError.unsupportedCodec("\(track.codecID) ohne Video-Element") }
        switch track.codecID {
        case "V_MPEGH/ISO/HEVC":
            guard let cp = track.codecPrivate else { throw FormatError.invalidCodecPrivate("HEVC ohne hvcC") }
            return try makeHEVCOrAVC(track: track, video: v, config: try .parseHVCC(cp), atomKey: "hvcC", atom: cp,
                                     codecType: kCMVideoCodecType_HEVC)
        case "V_MPEG4/ISO/AVC":
            guard let cp = track.codecPrivate else { throw FormatError.invalidCodecPrivate("AVC ohne avcC") }
            return try makeHEVCOrAVC(track: track, video: v, config: try .parseAVCC(cp), atomKey: "avcC", atom: cp,
                                     codecType: kCMVideoCodecType_H264)
        case "V_MPEG2", "V_MPEG1":
            return try makeMPEG2(track: track, video: v)
        default:
            throw FormatError.unsupportedCodec(track.codecID)
        }
    }

    static func makeHEVCOrAVC(track: MediaTrack, video v: VideoSettings, config: DecoderConfiguration,
                              atomKey: String, atom: Data, codecType: CMVideoCodecType) throws -> VideoFormat {
        var ext: [CFString: Any] = [:]
        var atoms: [String: Data] = [atomKey: atom]
        // Dolby Vision (nur HEVC): Profil 5 als 'dvh1' + dvcC, 8.x und 7 -> 8.1 als 'hvc1' + dvvC (wie AVFoundation aus MP4)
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
            // Container ohne Display-Angabe (oder DisplayUnit 4): Seitenverhaeltnis aus der VUI (SAR, etwa 64:45 bei DVDs)
            ext[kCMFormatDescriptionExtension_PixelAspectRatio] = par
        }
        if let bits = config.bitDepthLuma, bits > 8 { ext[kCMFormatDescriptionExtension_BitsPerComponent] = bits }

        // 1) Farbangaben aus dem Container
        var colourSource = MetadataSource.none
        let colour = v.colour
        let containerColour = colourExtensions(colour)
        if !containerColour.isEmpty {
            ext.merge(containerColour) { $1 }
            colourSource = .container
        }
        // 2) Fehlende Grundangaben aus der VUI: CoreMedia liest sie beim Bau aus Parametersaetzen.
        if ext[kCMFormatDescriptionExtension_TransferFunction] == nil || ext[kCMFormatDescriptionExtension_ColorPrimaries] == nil {
            if let vui = try? vuiExtensions(config) {
                for (k, val) in vui where ext[k] == nil && k != kCMFormatDescriptionExtension_PixelAspectRatio {
                    ext[k] = val
                    if colourSource == .none { colourSource = .parameterSets }
                }
            }
        }

        // Mastering Display / Content Light Level: Container, sonst SEI im hvcC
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
        if let cll = colour.maxCLL, let fall = colour.maxFALL {
            ext[kCMFormatDescriptionExtension_ContentLightLevelInfo] = contentLightLevelData(maxCLL: cll, maxFALL: fall)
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

    /// Farbangaben, die CoreMedia aus den Parametersaetzen (VUI) ableitet.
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

    // MARK: - Abbildungen

    /// DisplayUnit 0 (Pixel), 1 (cm), 2 (Zoll) und 3 (Seitenverhaeltnis, etwa 16 x 9 bei DVDs vom Umwandler mit
    /// `-aspect 16:9`) geben alle das Verhaeltnis an; nur 4 (unbekannt) nicht.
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

    /// PAR-Eintrag aus CoreMedia quadratisch (oder unlesbar)?
    static func isSquare(_ par: Any) -> Bool {
        guard let d = par as? NSDictionary,
              let h = (d[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] as? NSNumber)?.intValue,
              let v = (d[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] as? NSNumber)?.intValue else { return true }
        return h == v || h <= 0 || v <= 0
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? max(a, 1) : gcd(b, a % b) }

    /// Matroska-Colour (Codepunkte ISO/IEC 23091-2) -> CoreMedia-Erweiterungen.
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
        case 5, 6: kCMFormatDescriptionColorPrimaries_SMPTE_C // 470BG/170M: CoreMedia kennt EBU_3213 und SMPTE_C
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

    /// 24 Byte big-endian wie SEI mastering_display_colour_volume: Primaerfarben in der Reihenfolge
    /// G, B, R (je x, y in 0,00002), Weisspunkt x, y, max. und min. Leuchtdichte in 0,0001 cd/m².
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

    /// 4 Byte big-endian: MaxCLL, MaxFALL in cd/m².
    public static func contentLightLevelData(maxCLL: UInt64, maxFALL: UInt64) -> Data {
        let a = UInt16(clamping: maxCLL), b = UInt16(clamping: maxFALL)
        return Data([UInt8(a >> 8), UInt8(a & 0xFF), UInt8(b >> 8), UInt8(b & 0xFF)])
    }
}

extension VideoFormat {
    /// Rueckfall auf das Seitenverhaeltnis des Servers (`technik.video.anzeige_breite`/`anzeige_hoehe`): nur wenn
    /// weder Container noch VUI eines nennen (`pixelAspect` nil) und die Anzeige von den gespeicherten Bildpunkten
    /// abweicht. Gibt nil zurueck, wenn nichts zu tun ist.
    public func mitAnzeige(breite: Int, hoehe: Int) -> VideoFormat? {
        guard pixelAspect == nil, breite > 0, hoehe > 0, dimensions.width > 0, dimensions.height > 0 else { return nil }
        // PAR = (Anzeige B / H) / (gespeichert B / H) = AB * GH : AH * GB
        var h = breite * Int(dimensions.height), v = hoehe * Int(dimensions.width)
        guard h != v else { return nil }
        func ggt(_ a: Int, _ b: Int) -> Int { b == 0 ? max(a, 1) : ggt(b, a % b) }
        let g = ggt(h, v); h /= g; v /= g
        var ext = (CMFormatDescriptionGetExtensions(formatDescription) as? [CFString: Any]) ?? [:]
        ext[kCMFormatDescriptionExtension_PixelAspectRatio] = [kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: h,
                                                               kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: v]
        var fd: CMVideoFormatDescription?
        let st = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                                codecType: CMFormatDescriptionGetMediaSubType(formatDescription),
                                                width: dimensions.width, height: dimensions.height,
                                                extensions: ext as CFDictionary, formatDescriptionOut: &fd)
        guard st == noErr, let fd else { return nil }
        var neu = VideoFormat(formatDescription: fd, codecType: codecType, configuration: configuration, colourSource: colourSource,
                              masteringSource: masteringSource, lightLevelSource: lightLevelSource, dimensions: dimensions,
                              frameRate: frameRate)
        neu.dolbyVision = dolbyVision
        neu.sampleRewriter = sampleRewriter
        return neu
    }
}
