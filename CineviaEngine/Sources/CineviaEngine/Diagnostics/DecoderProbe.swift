import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Checks whether VideoToolbox accepts a format description and delivers frames.
/// Basis for spike 1 (HEVC HDR10) and spike 3 (MPEG-2 on tvOS). Result as numbers, not as an image.
public struct DecoderProbeResult: Sendable, CustomStringConvertible {
    public var codec: String
    public var hardwareDecodeSupported: Bool
    public var sessionStatus: OSStatus
    public var framesSubmitted = 0
    public var framesDecoded = 0
    public var decodeErrors: [OSStatus] = []
    public var callbackErrors: [OSStatus] = []
    public var pixelFormat: String?
    public var width: Int?
    public var height: Int?
    /// Color information on the first decoded frame (CVImageBuffer attachments)
    public var colorPrimaries: String?
    public var transferFunction: String?
    public var yCbCrMatrix: String?
    public var hasMasteringDisplay = false
    public var hasContentLightLevel = false
    public var usingHardware: Bool?
    /// All attachment keys on the first frame (propagated and not propagated), e.g. for Dolby Vision
    public var attachmentKeys: [String] = []

    public var accepted: Bool { sessionStatus == noErr && framesDecoded > 0 }

    public var description: String {
        var s = "\(codec): VTIsHardwareDecodeSupported=\(hardwareDecodeSupported) VTDecompressionSessionCreate=\(sessionStatus)"
        s += " (\(DecoderProbe.name(of: sessionStatus)))"
        s += " submitted=\(framesSubmitted) decoded=\(framesDecoded)"
        if !decodeErrors.isEmpty { s += " DecodeFrame errors=\(Set(decodeErrors).sorted())" }
        if !callbackErrors.isEmpty { s += " callback errors=\(Set(callbackErrors).sorted())" }
        if let pixelFormat { s += " Pixel=\(pixelFormat) \(width ?? 0)x\(height ?? 0)" }
        if let colorPrimaries { s += " Primaries=\(colorPrimaries)" }
        if let transferFunction { s += " Transfer=\(transferFunction)" }
        if let yCbCrMatrix { s += " Matrix=\(yCbCrMatrix)" }
        if hasMasteringDisplay { s += " MasteringDisplay=yes" }
        if hasContentLightLevel { s += " CLL=yes" }
        if let usingHardware { s += " Hardware=\(usingHardware)" }
        return s
    }
}

public enum DecoderProbe {
    /// Is there a decoder for the format description on this device? Only creates a session and discards it.
    /// Needed because AVSampleBufferDisplayLayer does not report missing decoders (MPEG-2 on tvOS): the status stays
    /// `rendering`, just no frame ever appears.
    public static func sessionStatus(for format: CMVideoFormatDescription) -> OSStatus {
        var session: VTDecompressionSession?
        let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format, decoderSpecification: nil,
                                              imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session)
        if let session { VTDecompressionSessionInvalidate(session) }
        return st
    }

    /// Decodes `samples` (in decode order) with its own VTDecompressionSession.
    public static func run(format: CMVideoFormatDescription, samples: [CMSampleBuffer], codecName: String,
                           tenBitOutput: Bool = false) -> DecoderProbeResult {
        let codec = CMFormatDescriptionGetMediaSubType(format)
        var result = DecoderProbeResult(codec: codecName, hardwareDecodeSupported: VTIsHardwareDecodeSupported(codec),
                                        sessionStatus: noErr)
        var attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        if tenBitOutput { attrs[kCVPixelBufferPixelFormatTypeKey] = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange }
        var session: VTDecompressionSession?
        result.sessionStatus = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format,
                                                            decoderSpecification: nil, imageBufferAttributes: attrs as CFDictionary,
                                                            outputCallback: nil, decompressionSessionOut: &session)
        guard result.sessionStatus == noErr, let session else { return result }
        defer { VTDecompressionSessionInvalidate(session) }

        // The copy (+1) lands in the pointer; deinitialize releases it again.
        let hw = UnsafeMutablePointer<CFTypeRef?>.allocate(capacity: 1)
        hw.initialize(to: nil)
        if VTSessionCopyProperty(session, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                                 allocator: kCFAllocatorDefault, valueOut: UnsafeMutableRawPointer(hw)) == noErr {
            result.usingHardware = hw.pointee as? Bool
        }
        hw.deinitialize(count: 1)
        hw.deallocate()

        let lock = NSLock()
        nonisolated(unsafe) var collected = result
        for sb in samples {
            collected.framesSubmitted += 1
            var info = VTDecodeInfoFlags()
            let st = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [], infoFlagsOut: &info) { status, _, image, _, _ in
                lock.lock(); defer { lock.unlock() }
                if status != noErr { collected.callbackErrors.append(status); return }
                guard let image else { return }
                collected.framesDecoded += 1
                if collected.pixelFormat == nil {
                    collected.pixelFormat = fourCC(CVPixelBufferGetPixelFormatType(image))
                    collected.width = CVPixelBufferGetWidth(image)
                    collected.height = CVPixelBufferGetHeight(image)
                    collected.colorPrimaries = CVBufferCopyAttachment(image, kCVImageBufferColorPrimariesKey, nil) as? String
                    collected.transferFunction = CVBufferCopyAttachment(image, kCVImageBufferTransferFunctionKey, nil) as? String
                    collected.yCbCrMatrix = CVBufferCopyAttachment(image, kCVImageBufferYCbCrMatrixKey, nil) as? String
                    collected.hasMasteringDisplay = CVBufferCopyAttachment(image, kCVImageBufferMasteringDisplayColorVolumeKey, nil) != nil
                    var keys = Set<String>()
                    for mode in [CVAttachmentMode.shouldPropagate, .shouldNotPropagate] {
                        if let a = CVBufferCopyAttachments(image, mode) as? [String: Any] {
                            // Interlacing: field count and field detail with value (CVFieldCount 2 = interlaced)
                            keys.formUnion(a.map { k, v in
                                k == (kCVImageBufferFieldCountKey as String) || k == (kCVImageBufferFieldDetailKey as String) ? "\(k)=\(v)" : k })
                        }
                    }
                    collected.attachmentKeys = keys.sorted()
                    collected.hasContentLightLevel = CVBufferCopyAttachment(image, kCVImageBufferContentLightLevelInfoKey, nil) != nil
                }
            }
            if st != noErr { lock.withLock { collected.decodeErrors.append(st) } }
        }
        VTDecompressionSessionFinishDelayedFrames(session)
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return lock.withLock { collected }
    }

    /// Reads the first `count` video packets of a track and tries decoding them.
    public static func run(demuxer: any MediaDemuxer, track: MediaTrack, count: Int = 48) async throws -> (VideoFormat, DecoderProbeResult) {
        let format = try VideoFormatFactory.make(for: track)
        var samples: [CMSampleBuffer] = []
        while samples.count < count, let p = try await demuxer.nextPacket() {
            guard p.track == track.number else { continue }
            var p = p
            if let rw = format.sampleRewriter { p.frames = p.frames.map(rw.rewrite) }
            samples.append(try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: track.defaultDuration))
        }
        let tenBit = (format.configuration?.bitDepthLuma ?? 8) > 8
        let r = run(format: format.formatDescription, samples: samples, codecName: track.codecID, tenBitOutput: tenBit)
        return (format, r)
    }

    /// Spike 3: VTDecompressionSessionCreate for MPEG-1/2 in several variants, independent of container information.
    public static func mpegVariants(width: Int32 = 720, height: Int32 = 576) -> [(variant: String, status: OSStatus)] {
        func fd(_ codec: CMVideoCodecType, _ ext: [CFString: Any]?) -> CMVideoFormatDescription? {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codec, width: width, height: height,
                                           extensions: ext as CFDictionary?, formatDescriptionOut: &f)
            return f
        }
        func create(_ f: CMVideoFormatDescription?, _ spec: [CFString: Any]?) -> OSStatus {
            guard let f else { return -1 }
            var session: VTDecompressionSession?
            let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: f,
                                                  decoderSpecification: spec as CFDictionary?, imageBufferAttributes: nil,
                                                  outputCallback: nil, decompressionSessionOut: &session)
            if let session { VTDecompressionSessionInvalidate(session) }
            return st
        }
        let profile: [CFString: Any] = [kCMFormatDescriptionConformsToMPEG2VideoProfile: Int(kCMMPEG2VideoProfile_XDCAM_HD_1080i50_VBR35)]
        let hwRequired: [CFString: Any] = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true]
        let hwOff: [CFString: Any] = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: false]
        return [
            ("mp2v without extensions", create(fd(kCMVideoCodecType_MPEG2Video, nil), nil)),
            ("mp2v hardware required", create(fd(kCMVideoCodecType_MPEG2Video, nil), hwRequired)),
            ("mp2v hardware off", create(fd(kCMVideoCodecType_MPEG2Video, nil), hwOff)),
            ("mp2v with MPEG2VideoProfile (XDCAM)", create(fd(kCMVideoCodecType_MPEG2Video, profile), nil)),
            ("mp1v without extensions", create(fd(kCMVideoCodecType_MPEG1Video, nil), nil)),
            ("xdv7 (XDCAM codec type)", create(fd(CMVideoCodecType(kCMMPEG2VideoProfile_XDCAM_HD_1080p25_VBR35), nil), nil)),
            ("avc1 for comparison", create(fd(kCMVideoCodecType_H264, nil), nil)),
        ]
    }

    public static func fourCC(_ v: UInt32) -> String {
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((v >> $0) & 0xFF))) }
        return String(chars).allSatisfy { $0.isASCII && !$0.isWhitespace || $0 == " " } ? String(chars) : String(v)
    }

    /// Known VideoToolbox/CoreMedia error codes in plain text (for spike reports).
    public static func name(of status: OSStatus) -> String {
        switch status {
        case noErr: "noErr"
        case kVTCouldNotFindVideoDecoderErr: "kVTCouldNotFindVideoDecoderErr"
        case kVTVideoDecoderNotAvailableNowErr: "kVTVideoDecoderNotAvailableNowErr"
        case kVTVideoDecoderUnsupportedDataFormatErr: "kVTVideoDecoderUnsupportedDataFormatErr"
        case kVTVideoDecoderMalfunctionErr: "kVTVideoDecoderMalfunctionErr"
        case kVTVideoDecoderBadDataErr: "kVTVideoDecoderBadDataErr"
        case kVTFormatDescriptionChangeNotSupportedErr: "kVTFormatDescriptionChangeNotSupportedErr"
        case kVTInvalidSessionErr: "kVTInvalidSessionErr"
        case kVTParameterErr: "kVTParameterErr"
        case kVTVideoDecoderAuthorizationErr: "kVTVideoDecoderAuthorizationErr"
        case kVTVideoDecoderRemovedErr: "kVTVideoDecoderRemovedErr"
        case kVTVideoDecoderReferenceMissingErr: "kVTVideoDecoderReferenceMissingErr"
        default: "unknown"
        }
    }
}
