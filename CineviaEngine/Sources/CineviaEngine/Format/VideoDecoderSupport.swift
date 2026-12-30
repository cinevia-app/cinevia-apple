import CoreMedia
import Foundation
import VideoToolbox

/// Which video codecs this device decodes, asked of VideoToolbox once (creating a session like
/// `DecoderProbe.sessionStatus`).
///
/// As of 08.11.2026: H.264 and HEVC everywhere. MPEG-2 only on macOS (software decoder, spike 3). VC-1 not at all:
/// VideoToolbox knows neither 'vc-1' nor 'WVC1'/'WMV3' (kVTCouldNotFindVideoDecoderErr, -12906, with and without hardware,
/// macOS 27); the SDK headers name no VC-1 codec type. The engine therefore decodes VC-1 itself (`VC1VideoPath`).
public enum VideoDecoderSupport {
    public enum Codec: String, CaseIterable, Sendable {
        case hevc, h264, mpeg2, vc1
    }

    /// Result of the query, once per process
    public static let available: Set<Codec> = {
        var s = always
        if probe(kCMVideoCodecType_MPEG2Video) { s.insert(.mpeg2) }
        return s
    }()

    /// 'vc-1' (ISO/IEC 14496-15 or SMPTE RP 2025); CoreMedia has no constant for it
    static let vc1: CMVideoCodecType = 0x7663_2D31

    /// H.264 and HEVC (baseline of every device) and VC-1 (own decoder) are always there: without a probe, so that opening never waits for them
    public static func isAvailable(_ c: Codec) -> Bool { always.contains(c) || available.contains(c) }
    private static let always: Set<Codec> = [.hevc, .h264, .vc1]

    /// `available` creates decoder sessions once per process the first time; VideoToolbox builds its decoder list then
    /// (in the VM via paravirtualization: about 30 s in `IOServiceOpen`, sample in docs/engine-concurrency.md).
    /// That must never happen on the main thread: the engine warms up at creation and queries off-thread when opening.
    public static func prewarm() {
        Task.detached(priority: .utility) { _ = available }
    }

    /// Like `isAvailable`, but off the caller (the main thread does not wait for the first probe)
    /// (H.264 and HEVC immediately: otherwise every open in the VM waited 30 s for the probe, UmgewandeltTests and
    /// TonAusTestbetriebTests ran into their 4 s deadline)
    public static func isAvailableOffMain(_ c: Codec) async -> Bool {
        if always.contains(c) { return true }
        return await Task.detached(priority: .userInitiated) { available.contains(c) }.value
    }

    /// Codec of a track: Matroska CodecID, TS stream type (as CodecID) or, for VfW, the FourCC from the BITMAPINFOHEADER.
    public static func codec(of t: MediaTrack) -> Codec? {
        switch t.codecID {
        case "V_MPEGH/ISO/HEVC": return .hevc
        case "V_MPEG4/ISO/AVC": return .h264
        case "V_MPEG2", "V_MPEG1": return .mpeg2
        case "V_VC1": return .vc1
        case "V_MS/VFW/FOURCC":
            return ["WVC1", "WMV3", "WMVA"].contains(fourCC(t) ?? "") ? .vc1 : nil
        default: return nil
        }
    }

    /// FourCC from the BITMAPINFOHEADER (biCompression, bytes 16-19) of a VfW track
    public static func fourCC(_ t: MediaTrack) -> String? {
        guard t.codecID == "V_MS/VFW/FOURCC", let cp = t.codecPrivate, cp.count >= 20 else { return nil }
        let b = [UInt8](cp[cp.startIndex + 16..<cp.startIndex + 20])
        guard b.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        return String(bytes: b, encoding: .ascii)
    }

    /// Display name: "VC-1", "VfW XVID", "H.264", …
    public static func name(_ t: MediaTrack) -> String? {
        switch codec(of: t) {
        case .hevc: "HEVC"
        case .h264: "H.264"
        case .mpeg2: t.codecID == "V_MPEG1" ? "MPEG-1" : "MPEG-2"
        case .vc1: "VC-1"
        case nil: fourCC(t).map { "VfW \($0)" }
        }
    }

    private static func probe(_ codec: CMVideoCodecType) -> Bool {
        var fd: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codec, width: 1920, height: 1080,
                                             extensions: nil, formatDescriptionOut: &fd) == noErr, let fd else { return false }
        return DecoderProbe.sessionStatus(for: fd) == noErr
    }
}
