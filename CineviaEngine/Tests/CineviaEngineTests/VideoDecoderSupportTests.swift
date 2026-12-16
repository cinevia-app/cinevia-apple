import Foundation
import Testing
@testable import CineviaEngine

@Suite("Videodecoder")
struct VideoDecoderSupportTests {
    static func vfw(_ fourCC: String) -> MediaTrack {
        var t = MediaTrack()
        t.kind = .video
        t.codecID = "V_MS/VFW/FOURCC"
        // BITMAPINFOHEADER: biSize 40, Breite, Hoehe, Ebenen, Bits, biCompression (FourCC) …
        var h = [UInt8](repeating: 0, count: 40)
        h[0] = 40
        h.replaceSubrange(16..<20, with: Array(fourCC.utf8))
        t.codecPrivate = Data(h)
        return t
    }

    @Test func codecAusSpur() {
        #expect(VideoDecoderSupport.codec(of: Self.vfw("WVC1")) == .vc1)
        #expect(VideoDecoderSupport.codec(of: Self.vfw("WMV3")) == .vc1)
        #expect(VideoDecoderSupport.codec(of: Self.vfw("XVID")) == nil)
        #expect(VideoDecoderSupport.name(Self.vfw("XVID")) == "VfW XVID")
        var ts = MediaTrack()
        ts.codecID = "V_VC1"
        #expect(VideoDecoderSupport.codec(of: ts) == .vc1 && VideoDecoderSupport.name(ts) == "VC-1")
        ts.codecID = "V_MPEG2"
        #expect(VideoDecoderSupport.codec(of: ts) == .mpeg2)
    }

    /// Stand 08.11.2026 auf dem Mac: MPEG-2 per Software, VC-1 gar nicht (docs/spike-9-mediathek.md).
    @Test func verfuegbarAmMac() {
        #expect(VideoDecoderSupport.isAvailable(.h264) && VideoDecoderSupport.isAvailable(.hevc))
        #if os(macOS)
        #expect(VideoDecoderSupport.isAvailable(.mpeg2))
        #endif
        #expect(!VideoDecoderSupport.isAvailable(.vc1))
    }
}
