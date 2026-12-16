import CoreMedia
import Foundation
import VideoToolbox

/// Welche Videocodecs dieses Geraet dekodiert, einmal bei VideoToolbox nachgefragt (Sitzung anlegen wie
/// `DecoderProbe.sessionStatus`).
///
/// Stand 08.11.2026: H.264 und HEVC ueberall. MPEG-2 nur auf macOS (Software-Decoder, Spike 3). VC-1 nirgends:
/// VideoToolbox kennt weder 'vc-1' noch 'WVC1'/'WMV3' (kVTCouldNotFindVideoDecoderErr, -12906, mit und ohne Hardware,
/// macOS 27); die SDK-Header nennen keinen VC-1-Codectyp.
public enum VideoDecoderSupport {
    public enum Codec: String, CaseIterable, Sendable {
        case hevc, h264, mpeg2, vc1
    }

    /// Ergebnis der Nachfrage, je Prozess einmal
    public static let available: Set<Codec> = {
        var s: Set<Codec> = [.hevc, .h264]
        if probe(kCMVideoCodecType_MPEG2Video) { s.insert(.mpeg2) }
        if probe(vc1) { s.insert(.vc1) }
        return s
    }()

    /// 'vc-1' (ISO/IEC 14496-15 bzw. SMPTE RP 2025); CoreMedia hat dafuer keine Konstante
    static let vc1: CMVideoCodecType = 0x7663_2D31

    /// H.264 und HEVC gibt es immer (Grundausstattung jedes Geraets): ohne Probe, damit Oeffnen nie auf sie wartet
    public static func isAvailable(_ c: Codec) -> Bool { immer.contains(c) || available.contains(c) }
    private static let immer: Set<Codec> = [.hevc, .h264]

    /// `available` legt beim ersten Mal je Prozess Decoder-Sitzungen an; VideoToolbox baut dabei seine Decoder-Liste
    /// (im VM ueber die Paravirtualisierung: rund 30 s in `IOServiceOpen`, sample in docs/engine-nebenlaeufigkeit.md).
    /// Das soll nie auf dem Hauptthread geschehen: die Engine waermt beim Anlegen vor und fragt beim Oeffnen abseits.
    public static func vorwaermen() {
        Task.detached(priority: .utility) { _ = available }
    }

    /// Wie `isAvailable`, aber abseits des Aufrufers (Hauptthread wartet nicht auf die erste Probe)
    /// (H.264 und HEVC sofort: sonst wartete jedes Oeffnen im VM 30 s auf die Probe, UmgewandeltTests und
    /// TonAusTestbetriebTests liefen mit 4 s Frist ins Leere)
    public static func isAvailableAbseits(_ c: Codec) async -> Bool {
        if immer.contains(c) { return true }
        return await Task.detached(priority: .userInitiated) { available.contains(c) }.value
    }

    /// Codec einer Spur: Matroska-CodecID, TS-Stream-Typ (als CodecID) oder bei VfW die FourCC aus dem BITMAPINFOHEADER.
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

    /// FourCC aus dem BITMAPINFOHEADER (biCompression, Byte 16-19) einer VfW-Spur
    public static func fourCC(_ t: MediaTrack) -> String? {
        guard t.codecID == "V_MS/VFW/FOURCC", let cp = t.codecPrivate, cp.count >= 20 else { return nil }
        let b = [UInt8](cp[cp.startIndex + 16..<cp.startIndex + 20])
        guard b.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        return String(bytes: b, encoding: .ascii)
    }

    /// Anzeigename: "VC-1", "VfW XVID", "H.264", …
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
