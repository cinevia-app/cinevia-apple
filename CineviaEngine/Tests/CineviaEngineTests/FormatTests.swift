import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

@Suite("Format-Beschreibungen")
struct FormatTests {
    /// Werte wie im Testdatei-Skript (x265 master-display G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1))
    @Test func masteringDisplayWieSEI() {
        let m = MasteringDisplay(red: (0.68, 0.32), green: (0.265, 0.69), blue: (0.15, 0.06), whitePoint: (0.3127, 0.329),
                                 maxLuminance: 1000, minLuminance: 0.0001)
        let d = VideoFormatFactory.masteringDisplayData(m)
        #expect(d.count == 24)
        #expect(d.map { String(format: "%02x", $0) }.joined() == "33c286c41d4c0bb884d03e803d1340420098968000000001")
    }

    @Test func contentLightLevel() {
        #expect(VideoFormatFactory.contentLightLevelData(maxCLL: 1000, maxFALL: 400) == Data([0x03, 0xE8, 0x01, 0x90]))
    }

    @Test func farbcodes() {
        let ext = VideoFormatFactory.colourExtensions(ColourInfo(matrixCoefficients: 9, range: 1, transferCharacteristics: 16, primaries: 9))
        #expect(ext[kCMFormatDescriptionExtension_TransferFunction] as? String == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        #expect(ext[kCMFormatDescriptionExtension_ColorPrimaries] as? String == kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
        #expect(ext[kCMFormatDescriptionExtension_YCbCrMatrix] as? String == kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 as String)
        #expect(ext[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool == false)
        #expect(VideoFormatFactory.transfer(18) as String? == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
        #expect(VideoFormatFactory.colourExtensions(ColourInfo()).isEmpty)
    }

    @Test func seiParser() {
        // Prefix-SEI (NAL 39): Typ 144 (CLL), Groesse 4, mit Emulation Prevention in den Daten (00 00 03 01)
        let nal = Data([0x4E, 0x01, 0x90, 0x04, 0x00, 0x00, 0x03, 0x01, 0x80])
        let info = SEIHDRInfo.parse(seiNALs: [nal], codec: .hevc)
        // 00 00 03 01 -> 00 00 01; die Nutzlast ist danach 00 00 01 80
        #expect(info.contentLightLevel == Data([0x00, 0x00, 0x01, 0x80]))
        let sauber = Data([0x4E, 0x01, 0x90, 0x04, 0x03, 0xE8, 0x01, 0x90, 0x80])
        #expect(SEIHDRInfo.parse(seiNALs: [sauber], codec: .hevc).contentLightLevel == Data([0x03, 0xE8, 0x01, 0x90]))
        #expect(SEIHDRInfo.removeEmulationPrevention([0, 0, 3, 1, 0, 0, 3, 0]) == [0, 0, 1, 0, 0, 0])
    }

    @Test func pixelSeitenverhaeltnis() {
        var v = VideoSettings(pixelWidth: 720, pixelHeight: 576)
        v.displayWidth = 1024; v.displayHeight = 576
        let par = VideoFormatFactory.pixelAspectRatio(v)
        #expect(par?[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] == 64)
        #expect(par?[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] == 45)
        v.displayWidth = 720
        #expect(VideoFormatFactory.pixelAspectRatio(v) == nil)
        // DVD vom Umwandler (ffmpeg -aspect 16:9): DisplayWidth 16, DisplayHeight 9, DisplayUnit 3
        v.displayWidth = 16; v.displayHeight = 9; v.displayUnit = 3
        let dvd = VideoFormatFactory.pixelAspectRatio(v)
        #expect(dvd?[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] == 64)
        #expect(dvd?[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] == 45)
        v.displayUnit = 4
        #expect(VideoFormatFactory.pixelAspectRatio(v) == nil)
    }

    @Test func aacKonfiguration() throws {
        // AAC-LC 48 kHz Stereo: 0x11 0x90
        let asc = AudioSpecificConfig.parse(Data([0x11, 0x90]))
        #expect(asc?.objectType == 2 && asc?.sampleRate == 48000 && asc?.channels == 2)
        #expect(AudioFormatFactory.synthesizeASC(codecID: "A_AAC/MPEG4/LC", audio: AudioSettings(samplingFrequency: 48000, channels: 2)) == Data([0x11, 0x90]))
        let cookie = AudioFormatFactory.esdsCookie(asc: Data([0x11, 0x90]))
        // ES_Descriptor (03) ... DecoderConfig (04, AAC 0x40) ... DecSpecificInfo (05) mit ASC ... SLConfig (06, 02)
        #expect(cookie.prefix(4) == Data([0x03, 0x80, 0x80, 0x80]))
        #expect(cookie.suffix(6) == Data([0x06, 0x80, 0x80, 0x80, 0x01, 0x02]))
        #expect(cookie.range(of: Data([0x05, 0x80, 0x80, 0x80, 0x02, 0x11, 0x90])) != nil)
        #expect(cookie.range(of: Data([0x04, 0x80, 0x80, 0x80])) != nil && cookie.contains(0x40))
        var track = MediaTrack()
        track.codecID = "A_AAC"
        track.codecPrivate = Data([0x11, 0x90])
        track.audio = AudioSettings(samplingFrequency: 48000, channels: 2)
        let f = try AudioFormatFactory.make(for: track)
        let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f.formatDescription)!.pointee
        #expect(asbd.mFormatID == kAudioFormatMPEG4AAC && asbd.mSampleRate == 48000 && asbd.mChannelsPerFrame == 2)
    }

    @Test func ac3Kopf() {
        // AC-3 Syncframe: 0B77, CRC, fscod=0 (48k) frmsizecod=0x1E, bsid=8 bsmod=0, acmod=7 (3/2), cmix, surmix, lfeon=1
        // Byte 6: acmod(111) cmixlev(00) surmixlev(00) lfeon(1) -> 1110 0001 = 0xE1
        let frame = Data([0x0B, 0x77, 0, 0, 0x1E, 0x40, 0xE1, 0x00])
        let h = AC3Header.parse(frame)
        #expect(h?.isEAC3 == false && h?.sampleRate == 48000 && h?.channels == 6 && h?.samplesPerFrame == 1536)
        // E-AC-3: strmtyp 0, substreamid 0, frmsiz; fscod 0, numblkscod 3, acmod 2, lfe 0; bsid 16
        // Bytes 2-3: strmtyp(00) substreamid(000) frmsiz(00000111111) ; Byte 4: fscod(00) numblkscod(11) acmod(010) lfeon(0) = 0x34 ; Byte 5: bsid 16 << 3 = 0x80
        let e = Data([0x0B, 0x77, 0x00, 0x3F, 0x34, 0x80, 0, 0])
        let he = AC3Header.parse(e)
        #expect(he?.isEAC3 == true && he?.sampleRate == 48000 && he?.channels == 2 && he?.samplesPerFrame == 1536)
        #expect(AC3Header.parse(Data([0, 0, 0, 0, 0, 0, 0, 0])) == nil)
    }
}
