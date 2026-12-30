import Foundation
import Testing
@testable import CineviaEngine

@Suite("Video decoder")
struct VideoDecoderSupportTests {
    static func vfw(_ fourCC: String) -> MediaTrack {
        var t = MediaTrack()
        t.kind = .video
        t.codecID = "V_MS/VFW/FOURCC"
        // BITMAPINFOHEADER: biSize 40, width, height, planes, bits, biCompression (FourCC) …
        var h = [UInt8](repeating: 0, count: 40)
        h[0] = 40
        h.replaceSubrange(16..<20, with: Array(fourCC.utf8))
        t.codecPrivate = Data(h)
        return t
    }

    @Test func codecFromTrack() {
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

    /// As of 08.11.2026 on the Mac: MPEG-2 in software (docs/spike-9-library.md). VC-1 everywhere through the engine's own decoder.
    @Test func availableOnMac() {
        #expect(VideoDecoderSupport.isAvailable(.h264) && VideoDecoderSupport.isAvailable(.hevc))
        #if os(macOS)
        #expect(VideoDecoderSupport.isAvailable(.mpeg2))
        #endif
        #expect(VideoDecoderSupport.isAvailable(.vc1))
    }
}
