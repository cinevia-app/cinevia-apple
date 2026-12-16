import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// MP3-Ton (Auftrag Engine 37, Punkt 3): Kopf, Zerlegen in Rahmen, Dekodieren ueber AudioToolbox, Wiedergabe aus
/// MP4, MOV und MKV. Kopf und Zerlegen synthetisch; der Rest mit Dateien aus werkzeuge/testdateien-mp4.sh.
@Suite("MP3-Ton")
struct MP3TonTests {
    /// MPEG-1 Layer III, 128 kbit/s, 48 kHz, Stereo, ohne Fuellbyte: 144 * 128000 / 48000 = 384 Byte
    static func rahmen(_ fuell: Bool = false, mono: Bool = false) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 384 + (fuell ? 1 : 0))
        b[0] = 0xFF; b[1] = 0xFB            // Sync, MPEG-1, Schicht III, ohne CRC
        b[2] = 0x94 | (fuell ? 0x02 : 0)    // Bitrate 9 (128), Rate 1 (48 kHz)
        b[3] = mono ? 0xC4 : 0x44
        return b
    }

    @Test func kopf() throws {
        let h = try #require(MPEGAudioHeader.parse(Self.rahmen(), at: 0))
        #expect(h == MPEGAudioHeader(version: 1, sampleRate: 48000, channels: 2, samplesPerFrame: 1152, frameSize: 384, bitrateKbps: 128))
        #expect(MPEGAudioHeader.parse(Self.rahmen(true), at: 0)?.frameSize == 385)
        #expect(MPEGAudioHeader.parse(Self.rahmen(mono: true), at: 0)?.channels == 1)
        // MPEG-2, 22,05 kHz, 48 kbit/s: 72 * 48000 / 22050 = 156 Byte, 576 je Rahmen
        let m2 = try #require(MPEGAudioHeader.parse([0xFF, 0xF3, 0x60, 0xC4], at: 0))
        #expect(m2.version == 2 && m2.sampleRate == 22050 && m2.samplesPerFrame == 576 && m2.frameSize == 156 && m2.channels == 1)
        // Schicht II, freies Format, reservierte Version, kein Sync: kein MP3-Kopf
        #expect(MPEGAudioHeader.parse([0xFF, 0xFD, 0x94, 0x44], at: 0) == nil)
        #expect(MPEGAudioHeader.parse([0xFF, 0xFB, 0x04, 0x44], at: 0) == nil)
        #expect(MPEGAudioHeader.parse([0xFF, 0xEB, 0x94, 0x44], at: 0) == nil)
        #expect(MPEGAudioHeader.parse([0x0B, 0x77, 0x94, 0x44], at: 0) == nil)
        // Data-Form sucht den ersten bestaetigten Kopf (vorn Muell)
        #expect(MPEGAudioHeader.parse(Data([1, 2, 3] + Self.rahmen() + Self.rahmen()))?.frameSize == 384)
    }

    @Test func zerlegen() throws {
        let zwei = Self.rahmen() + Self.rahmen(true)
        #expect(MPEGAudioHeader.splitFrames(zwei) == [0..<384, 384..<769])
        #expect(MPEGAudioHeader.einzelrahmen([Data(zwei)]).map(\.count) == [384, 385])
        // Ein Rahmen bleibt dasselbe Datenstueck; ohne Kopf der ganze Puffer
        #expect(MPEGAudioHeader.einzelrahmen([Data(Self.rahmen())]).map(\.count) == [384])
        #expect(MPEGAudioHeader.einzelrahmen([Data([1, 2, 3])]).map(\.count) == [3])
        // Sample-Buffer: zwei Rahmen in einem Paket werden zwei Pakete mit der Dauer von 2 * 1152 Abtastwerten
        var t = MediaTrack()
        t.number = 2; t.kind = .audio; t.codecID = "A_MPEG/L3"; t.audio = AudioSettings()
        let f = try AudioFormatFactory.make(for: t, firstFrame: Data(zwei))
        #expect(f.codecName == "MP3" && f.sampleRate == 48000 && f.channels == 2)
        let sb = try SampleBufferFactory.audio(MediaPacket(track: 2, timestamp: 0, isKeyframe: true, isInvisible: false, isDiscardable: false,
                                                             frames: [Data(zwei)], offset: 0, fromBlockGroup: false), format: f)
        #expect(CMSampleBufferGetNumSamples(sb) == 2)
        #expect(abs(CMSampleBufferGetDuration(sb).seconds - 2 * 1152.0 / 48000) < 1e-6)
    }

    static var dateien: Bool { FileManager.default.fileExists(atPath: Testdaten.url("h264_mp3.mkv").path) }

    /// Alle MP3-Rahmen einer Datei ueber AudioToolbox (AVAudioConverter) dekodieren: Dauer, Pegel, Grundfrequenz
    static func dekodieren(_ name: String) async throws -> (sekunden: Double, rms: Float, hz: Double, format: AudioFormat) {
        let d = try await Demuxers.open(try FileByteSource(url: Testdaten.url(name)))
        let t = try #require(await d.tracks.first { $0.codecID == "A_MPEG/L3" })
        var rahmen: [Data] = []
        while let p = try await d.nextPacket() { if p.track == t.number { rahmen += p.frames } }
        let a = try AudioFormatFactory.make(for: t, firstFrame: rahmen.first)
        rahmen = MPEGAudioHeader.einzelrahmen(rahmen)
        let ein = AVAudioFormat(cmAudioFormatDescription: a.formatDescription)
        let aus = try #require(AVAudioFormat(standardFormatWithSampleRate: a.sampleRate, channels: AVAudioChannelCount(a.channels)))
        let k = try #require(AVAudioConverter(from: ein, to: aus))
        var i = 0
        var proben: [Float] = []
        while true {
            let puffer = try #require(AVAudioPCMBuffer(pcmFormat: aus, frameCapacity: 4608))
            var fehler: NSError?
            let st = k.convert(to: puffer, error: &fehler) { _, status in
                guard i < rahmen.count else { status.pointee = .endOfStream; return nil }
                let r = rahmen[i]; i += 1
                let c = AVAudioCompressedBuffer(format: ein, packetCapacity: 1, maximumPacketSize: r.count)
                r.withUnsafeBytes { _ = memcpy(c.data, $0.baseAddress!, r.count) }
                c.packetDescriptions![0] = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(r.count))
                c.packetCount = 1
                c.byteLength = UInt32(r.count)
                status.pointee = .haveData
                return c
            }
            if let fehler { throw fehler }
            if puffer.frameLength > 0, let k0 = puffer.floatChannelData?[0] {
                proben += UnsafeBufferPointer(start: k0, count: Int(puffer.frameLength))
            }
            if st == .endOfStream || st == .error || (puffer.frameLength == 0 && i >= rahmen.count) { break }
        }
        // Mitte der Datei (Einschwingen und Ende aussen vor): Pegel und Nulldurchgaenge
        let mitte = proben.count > 4 ? Array(proben[proben.count / 4..<proben.count * 3 / 4]) : proben
        let rms = mitte.isEmpty ? 0 : sqrt(mitte.reduce(0) { $0 + $1 * $1 } / Float(mitte.count))
        var wechsel = 0
        for j in 1..<max(mitte.count, 1) where (mitte[j - 1] < 0) != (mitte[j] < 0) { wechsel += 1 }
        let hz = Double(wechsel) / 2 / (Double(mitte.count) / a.sampleRate)
        return (Double(proben.count) / a.sampleRate, rms, hz, a)
    }

    @Test("Dekodieren ueber AudioToolbox: 440-Hz-Ton aus MP4, MOV, MKV und MPEG-2 (22,05 kHz mono)", .enabled(if: Self.dateien))
    func dekodierenAusDateien() async throws {
        // Die Tonquelle (lavfi sine) ist mono; libmp3lame schreibt dann einkanalig (ffprobe: channels=1)
        for (name, rate, kanaele) in [("h264_mp3_ac3.mp4", 48000.0, 1), ("h264_mp3.mov", 48000, 1), ("h264_mp3.mkv", 48000, 1),
                                      ("h264_mp3_22k_mono.mp4", 22050, 1)] {
            let e = try await Self.dekodieren(name)
            print(String(format: "MP3 %@: %.2f s, RMS %.3f, %.0f Hz, %@ %.0f Hz %d ch, %d je Rahmen", name, e.sekunden, e.rms, e.hz,
                         e.format.codecName, e.format.sampleRate, e.format.channels, e.format.framesPerPacket))
            #expect(e.format.sampleRate == rate && e.format.channels == kanaele, "\(name)")
            #expect(e.sekunden > 3.8 && e.sekunden < 4.3, "\(name): \(e.sekunden) s")
            #expect(e.rms > 0.05, "\(name): RMS \(e.rms) (stumm?)")
            #expect(abs(e.hz - 440) < 10, "\(name): \(e.hz) Hz")
        }
    }

    @Test("Wiedergabe ueber die Engine: MP3-Ton aus MP4, MOV und MKV laeuft", .enabled(if: Self.dateien))
    @MainActor
    func wiedergabe() async throws {
        Zeitmessung.beobachten()
        for name in ["h264_mp3_ac3.mp4", "h264_mp3.mov", "h264_mp3.mkv", "h264_mp3_22k_mono.mp4"] {
            let e = PlaybackEngine(tonAus: false)
            e.open(url: Testdaten.url(name))
            try await Task.sleep(for: .milliseconds(50))
            for _ in 0..<250 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
            #expect(e.state == .paused || e.state == .ready, "\(name): \(e.state)")
            e.play()
            try await Task.sleep(for: .milliseconds(1500))
            var d = await e.diagnostics()
            // Takt ueber 0,5 s nach 1,5 s; ausgelastet bis 6 s (beim Release-Bau daneben 0,42 nach 1,5 s)
            let bis = Zeitmessung.uhr() + Zeitmessung.grenze(0, unterLast: 4.5)
            while d.time <= 0.5, Zeitmessung.uhr() < bis { try await Task.sleep(for: .milliseconds(100)); d = await e.diagnostics() }
            print("MP3 Wiedergabe \(name): \(d.audioFormat ?? "-"), Ton \(d.audioEnqueued), Takt \(d.time)")
            #expect(d.audioFormat?.hasPrefix("MP3") == true, "\(name): \(d.audioFormat ?? "-")")
            #expect(d.audioEnqueued > 20, "\(name): Ton \(d.audioEnqueued)")
            #expect(d.feederFailure == nil, "\(name): \(d.feederFailure ?? "")")
            #expect(d.time > 0.5, "\(name): Takt \(d.time)")
            e.close()
        }
    }
}
