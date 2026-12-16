import AudioToolbox
import CoreMedia
import DTSCore
import Foundation

public struct AudioFormat: @unchecked Sendable {
    public let formatDescription: CMAudioFormatDescription
    public let formatID: AudioFormatID
    public let sampleRate: Double
    public let channels: Int
    /// Abtastwerte je Paket (AC-3 1536, AAC 1024, MP3 1152 oder 576), fuer Dauer und Zeitstempel
    public let framesPerPacket: Int
    public let codecName: String
    /// Nur LPCM: Byte je Abtastzeitpunkt ueber alle Kanaele
    public var bytesPerFrame = 0
    /// Spuren, die die Engine selbst dekodiert (DTS-Core): liefert je Feeder einen Decoder, der Pakete in
    /// LPCM im Format `formatDescription` umwandelt.
    public var makeDecoder: (@Sendable () -> any AudioPacketDecoder)?
}

/// Software-Decoder fuer eine Tonspur: Paketrahmen hinein, verschraenktes LPCM (wie `AudioFormat`) heraus.
public protocol AudioPacketDecoder: AnyObject {
    /// Leeres Ergebnis: nichts Abspielbares im Paket (z. B. nur ein Erweiterungs-Teilstrom)
    func decode(_ frames: [Data]) -> Data
    /// Kurzer Zustand fuer die Diagnose
    var status: String { get }
}

/// Ersatz, wenn ein Decoder nicht entsteht: liefert nichts (die Spur bleibt stumm, die Diagnose sagt es)
final class LeererDecoder: AudioPacketDecoder {
    func decode(_ frames: [Data]) -> Data { Data() }
    var status: String { "Decoder nicht verfuegbar" }
}

/// DTS-Core als Float32-LPCM. Pakete mit anderer Kanalzahl als beim Oeffnen werden verworfen.
final class DTSPacketDecoder: AudioPacketDecoder {
    let decoder = DTSCoreDecoder()
    let channels: Int
    private var buffer: [Float] = []
    private var dropped = 0

    init(channels: Int) { self.channels = channels }

    func decode(_ frames: [Data]) -> Data {
        buffer.removeAll(keepingCapacity: true)
        for f in frames { decoder.decode(f, into: &buffer) }
        guard let h = decoder.header, h.channels == channels, !buffer.isEmpty else {
            if !buffer.isEmpty { dropped += 1 }
            return Data()
        }
        return buffer.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    var status: String {
        let s = decoder.statistics
        let cpu = s.samples > 0 ? Double(s.decodeNanoseconds) / 1e9 / (Double(s.samples) / Double(decoder.header?.sampleRate ?? 48000)) : 0
        var t = String(format: "DTS-Kern: %d Rahmen, %.1f %% CPU", s.frames, cpu * 100)
        if s.dsyncErrors + s.invalidFrames > 0 { t += ", Fehler \(s.dsyncErrors + s.invalidFrames)" }
        if s.adpcmWithoutTable > 0 { t += ", ADPCM geschaetzt \(s.adpcmWithoutTable)/\(s.adpcmSubbands)" }
        if s.hfvqWithoutTable > 0 { t += ", HF-VQ stumm" }
        if dropped > 0 { t += ", verworfen \(dropped)" }
        return t
    }
}

public enum AudioFormatFactory {
    public static func isSupported(_ codecID: String) -> Bool {
        codecID == "A_AC3" || codecID == "A_EAC3" || codecID.hasPrefix("A_AAC") || codecID == "A_PCM/INT/BIG"
            || codecID == "A_DTS" || codecID == "A_MPEG/L3"
    }

    public static func isSupported(_ track: MediaTrack) -> Bool {
        guard isSupported(track.playbackCodecID) else { return false }
        // LPCM: Kanalreihenfolge der Blu-ray ist fuer Mehrkanal noch nicht abgebildet
        if track.playbackCodecID == "A_PCM/INT/BIG" { return (track.audio?.channels ?? 0) <= 2 }
        return true
    }

    /// `firstFrame`: erster Rahmen der Spur; bei AC-3/E-AC-3 werden Kanaele und Rate daraus gelesen,
    /// weil Matroska-Angaben bei E-AC-3 (abhaengige Teilstroeme, 7.1) oft nur den Kern beschreiben.
    public static func make(for track: MediaTrack, firstFrame: Data? = nil, ac3SelbstDekodieren: Bool = AC3PCM.aktiv) throws -> AudioFormat {
        let a = track.audio ?? AudioSettings()
        switch track.playbackCodecID {
        case "A_PCM/INT/BIG":
            let bits = a.bitDepth ?? 16
            let bytes = (bits + 7) / 8
            var asbd = AudioStreamBasicDescription(
                mSampleRate: a.samplingFrequency, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: UInt32(bytes * a.channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(bytes * a.channels),
                mChannelsPerFrame: UInt32(a.channels), mBitsPerChannel: UInt32(bytes * 8), mReserved: 0)
            let fd = try create(&asbd, cookie: nil)
            return AudioFormat(formatDescription: fd, formatID: kAudioFormatLinearPCM, sampleRate: a.samplingFrequency,
                               channels: a.channels, framesPerPacket: 1, codecName: "LPCM \(bits) Bit", bytesPerFrame: bytes * a.channels)
        case "A_AC3", "A_EAC3":
            let eac3 = track.playbackCodecID == "A_EAC3"
            let info = firstFrame.flatMap { AC3Header.parse($0) }
            let rate = Double(info?.sampleRate ?? Int(a.samplingFrequency))
            let channels = info?.channels ?? a.channels
            let frames = info?.samplesPerFrame ?? 1536
            // Vergleichsweg (Spike AC-3): selbst dekodieren und LPCM an den Renderer
            if ac3SelbstDekodieren, let f = AC3PCM.formate(rate: rate, kanaele: channels, eac3: eac3, rahmen: frames) {
                var aus = f.aus
                let fd: CMAudioFormatDescription
                if var l = f.layout { fd = try create(&aus, cookie: nil, layout: &l) } else { fd = try create(&aus, cookie: nil) }
                var pcm = AudioFormat(formatDescription: fd, formatID: kAudioFormatLinearPCM, sampleRate: rate, channels: channels,
                                      framesPerPacket: 1, codecName: (eac3 ? "E-AC-3" : "AC-3") + " (selbst dekodiert)",
                                      bytesPerFrame: 4 * channels)
                let ein = f.ein, ausF = f.aus
                pcm.makeDecoder = { AC3PacketDecoder(ein: ein, aus: ausF).map { $0 as any AudioPacketDecoder } ?? LeererDecoder() }
                return pcm
            }
            var asbd = AudioStreamBasicDescription(
                mSampleRate: rate, mFormatID: eac3 ? kAudioFormatEnhancedAC3 : kAudioFormatAC3, mFormatFlags: 0,
                mBytesPerPacket: 0, mFramesPerPacket: UInt32(frames), mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
            let fd = try create(&asbd, cookie: nil)
            return AudioFormat(formatDescription: fd, formatID: asbd.mFormatID, sampleRate: rate, channels: channels,
                               framesPerPacket: frames, codecName: eac3 ? "E-AC-3" : "AC-3")
        case "A_DTS":
            // Eigener Decoder: nur der Core; ohne Core (reiner DTS-HD-Teilstrom) nicht abspielbar
            guard let h = firstFrame.flatMap({ DTSFrameHeader.findCore(in: $0) }), h.primaryChannels != nil else {
                throw FormatError.unsupportedCodec("A_DTS ohne Core")
            }
            let ch = h.channels
            var asbd = AudioStreamBasicDescription(
                mSampleRate: Double(h.sampleRate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: UInt32(4 * ch), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * ch),
                mChannelsPerFrame: UInt32(ch), mBitsPerChannel: 32, mReserved: 0)
            var layout = AudioChannelLayout(mChannelLayoutTag: kAudioChannelLayoutTag_UseChannelBitmap,
                                            mChannelBitmap: AudioChannelBitmap(rawValue: DTSCoreDecoder.channelBitmap(h)),
                                            mNumberChannelDescriptions: 0, mChannelDescriptions: AudioChannelDescription())
            let fd = try create(&asbd, cookie: nil, layout: &layout)
            var f = AudioFormat(formatDescription: fd, formatID: kAudioFormatLinearPCM, sampleRate: Double(h.sampleRate),
                                channels: ch, framesPerPacket: 1, codecName: "DTS-Kern (Software)", bytesPerFrame: 4 * ch)
            f.makeDecoder = { DTSPacketDecoder(channels: ch) }
            return f
        case "A_MPEG/L3":
            // MP3 ueber AudioToolbox (Auftrag Engine 37, Punkt 3); Rate und Kanaele aus dem ersten Rahmen, wenn vorhanden
            let h = firstFrame.flatMap { MPEGAudioHeader.parse($0) }
            let rate = Double(h?.sampleRate ?? Int(a.samplingFrequency))
            let channels = h?.channels ?? a.channels
            let frames = h?.samplesPerFrame ?? (rate >= 32000 ? 1152 : 576)
            guard rate > 0, channels > 0 else { throw FormatError.unsupportedCodec("A_MPEG/L3 ohne Rate oder Kanaele") }
            var asbd = AudioStreamBasicDescription(
                mSampleRate: rate, mFormatID: kAudioFormatMPEGLayer3, mFormatFlags: 0,
                mBytesPerPacket: 0, mFramesPerPacket: UInt32(frames), mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
            let fd = try create(&asbd, cookie: nil)
            return AudioFormat(formatDescription: fd, formatID: kAudioFormatMPEGLayer3, sampleRate: rate, channels: channels,
                               framesPerPacket: frames, codecName: "MP3")
        case let id where id.hasPrefix("A_AAC"):
            let asc = track.codecPrivate ?? synthesizeASC(codecID: id, audio: a)
            let parsed = AudioSpecificConfig.parse(asc)
            let rate = a.outputSamplingFrequency ?? parsed?.sampleRate ?? a.samplingFrequency
            let channels = parsed?.channels ?? a.channels
            let frames = (a.outputSamplingFrequency.map { $0 > a.samplingFrequency } ?? false) ? 2048 : 1024
            var asbd = AudioStreamBasicDescription(
                mSampleRate: rate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: UInt32(parsed?.objectType ?? 2),
                mBytesPerPacket: 0, mFramesPerPacket: UInt32(frames), mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
            let fd = try create(&asbd, cookie: esdsCookie(asc: asc))
            return AudioFormat(formatDescription: fd, formatID: kAudioFormatMPEG4AAC, sampleRate: rate, channels: channels,
                               framesPerPacket: frames, codecName: "AAC")
        default:
            throw FormatError.unsupportedCodec(track.playbackCodecID)
        }
    }

    private static func create(_ asbd: inout AudioStreamBasicDescription, cookie: Data?,
                               layout: UnsafeMutablePointer<AudioChannelLayout>? = nil) throws -> CMAudioFormatDescription {
        var fd: CMAudioFormatDescription?
        let status: OSStatus = if let layout {
            CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd,
                                           layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: layout,
                                           magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
        } else if let cookie {
            cookie.withUnsafeBytes { c in
                CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                               magicCookieSize: c.count, magicCookie: c.baseAddress, extensions: nil,
                                               formatDescriptionOut: &fd)
            }
        } else {
            CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                           magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
        }
        guard status == noErr, let fd else { throw FormatError.coreMedia("CMAudioFormatDescriptionCreate", status) }
        return fd
    }

    /// Alte Matroska-IDs wie A_AAC/MPEG4/LC tragen kein CodecPrivate; dann AudioSpecificConfig selbst bauen.
    static func synthesizeASC(codecID: String, audio: AudioSettings) -> Data {
        let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let idx = UInt8(rates.firstIndex(of: audio.samplingFrequency) ?? 3)
        let type: UInt8 = codecID.contains("MAIN") ? 1 : codecID.contains("SSR") ? 3 : codecID.contains("LTP") ? 4 : 2
        let ch = UInt8(min(audio.channels, 7))
        return Data([type << 3 | idx >> 1, (idx & 1) << 7 | ch << 3])
    }

    /// ES_Descriptor wie im esds-Atom, die Form, die CoreMedia fuer AAC als Magic Cookie erwartet.
    static func esdsCookie(asc: Data) -> Data {
        func descriptor(_ tag: UInt8, _ body: Data) -> Data {
            var d = Data([tag])
            let n = body.count
            d.append(contentsOf: [UInt8(0x80 | (n >> 21) & 0x7F), UInt8(0x80 | (n >> 14) & 0x7F), UInt8(0x80 | (n >> 7) & 0x7F), UInt8(n & 0x7F)])
            d.append(body)
            return d
        }
        var dcd = Data([0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]) // objectTypeIndication AAC, streamType Audio
        dcd.append(descriptor(0x05, asc))
        var es = Data([0, 0, 0]) // ES_ID, Flags
        es.append(descriptor(0x04, dcd))
        es.append(descriptor(0x06, Data([0x02])))
        return descriptor(0x03, es)
    }
}

/// AudioSpecificConfig (ISO/IEC 14496-3), nur die ersten Felder.
struct AudioSpecificConfig {
    var objectType: Int
    var sampleRate: Double
    var channels: Int

    static func parse(_ d: Data) -> AudioSpecificConfig? {
        let b = [UInt8](d)
        guard b.count >= 2 else { return nil }
        var r = BitReader(b)
        var type = r.bits(5)
        if type == 31 { type = 32 + r.bits(6) }
        let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let idx = r.bits(4)
        let rate = idx == 15 ? Double(r.bits(24)) : (idx < rates.count ? rates[idx] : 0)
        let ch = r.bits(4)
        let channels = ch == 7 ? 8 : ch
        return AudioSpecificConfig(objectType: type, sampleRate: rate, channels: channels)
    }
}

/// AC-3 (A/52 5.4) und E-AC-3 (Anhang E) Syncframe-Kopf: Rate, Kanaele, Abtastwerte je Rahmen.
public struct AC3Header: Sendable, Equatable {
    /// A/52 Tabelle 5.18: 16-Bit-Woerter je Rahmen fuer 48, 44,1 und 32 kHz
    static let ac3Words: [[Int]] = [
        [64, 64, 80, 80, 96, 96, 112, 112, 128, 128, 160, 160, 192, 192, 224, 224, 256, 256, 320, 320, 384, 384,
         448, 448, 512, 512, 640, 640, 768, 768, 896, 896, 1024, 1024, 1152, 1152, 1280, 1280],
        [69, 70, 87, 88, 104, 105, 121, 122, 139, 140, 174, 175, 208, 209, 243, 244, 278, 279, 348, 349, 417, 418,
         487, 488, 557, 558, 696, 697, 835, 836, 975, 976, 1114, 1115, 1253, 1254, 1393, 1394],
        [96, 96, 120, 120, 144, 144, 168, 168, 192, 192, 240, 240, 288, 288, 336, 336, 384, 384, 480, 480, 576, 576,
         672, 672, 768, 768, 960, 960, 1152, 1152, 1344, 1344, 1536, 1536, 1728, 1728, 1920, 1920],
    ]

    /// Zerlegt einen Puffer in Syncframes. E-AC-3: abhaengige Teilstroeme haengen am vorigen unabhaengigen
    /// Rahmen (ein Paket je Zugriffseinheit). Bytes ohne Sync (z. B. TrueHD-Einheiten) werden uebersprungen.
    public static func splitFrames(_ b: [UInt8]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 0
        while i + 8 <= b.count {
            guard b[i] == 0x0B, b[i + 1] == 0x77, let h = parse(Data(b[i..<min(i + 16, b.count)])), h.frameSize > 0,
                  i + h.frameSize <= b.count else {
                i += 1
                continue
            }
            if h.isEAC3, h.streamType == 1, let last = out.last, last.upperBound == i {
                out[out.count - 1] = last.lowerBound..<(i + h.frameSize)
            } else {
                out.append(i..<(i + h.frameSize))
            }
            i += h.frameSize
        }
        return out
    }

    /// Ein Matroska-/TS-Rahmen ist heil: beginnt mit Sync und besteht genau aus ganzen Syncframes. Ein an einer
    /// Abschnittsfuge abgeschnittener Rahmen (oder dessen Rest ohne Sync) laesst die Ton-Ausgabe sonst automatisch leeren.
    public static func isComplete(_ d: Data) -> Bool {
        let b = [UInt8](d)
        var i = 0
        while i < b.count {
            guard i + 8 <= b.count, b[i] == 0x0B, b[i + 1] == 0x77, let h = parse(Data(b[i..<min(i + 16, b.count)])),
                  h.frameSize > 0, i + h.frameSize <= b.count else { return false }
            i += h.frameSize
        }
        return i > 0
    }

    public var isEAC3: Bool
    public var sampleRate: Int
    public var channels: Int
    public var samplesPerFrame: Int
    /// Rahmengroesse in Byte
    public var frameSize: Int
    /// E-AC-3: 0 unabhaengig, 1 abhaengig (gehoert zum vorigen), 2 aus AC-3 gewandelt. AC-3: 0.
    public var streamType: Int = 0

    public static func parse(_ d: Data) -> AC3Header? {
        let b = [UInt8](d.prefix(16))
        guard b.count >= 8, b[0] == 0x0B, b[1] == 0x77 else { return nil }
        let bsid = Int(b[5] >> 3)
        let acmodChannels = [2, 1, 2, 3, 3, 4, 4, 5]
        if bsid <= 10 {
            // AC-3: fscod(2) frmsizecod(6) | bsid(5) bsmod(3) | acmod(3) ...
            let fscod = Int(b[4] >> 6)
            let frmsizecod = Int(b[4] & 0x3F)
            guard fscod < 3, frmsizecod < 38 else { return nil }
            var r = BitReader(Array(b[6...]))
            let acmod = r.bits(3)
            if acmod & 1 != 0 && acmod != 1 { _ = r.bits(2) } // cmixlev
            if acmod & 4 != 0 { _ = r.bits(2) }               // surmixlev
            if acmod == 2 { _ = r.bits(2) }                   // dsurmod
            let lfe = r.bits(1)
            return AC3Header(isEAC3: false, sampleRate: [48000, 44100, 32000][fscod], channels: acmodChannels[acmod] + lfe,
                             samplesPerFrame: 1536, frameSize: ac3Words[fscod][frmsizecod] * 2)
        } else if bsid <= 16 {
            // E-AC-3: strmtyp(2) substreamid(3) frmsiz(11) | fscod(2) numblkscod/fscod2(2) acmod(3) lfeon(1)
            var r = BitReader(Array(b[2...]))
            let strmtyp = r.bits(2)
            _ = r.bits(3) // substreamid
            let frmsiz = r.bits(11)
            let fscod = r.bits(2)
            var blocks = 6
            var rate: Int
            if fscod == 3 {
                let fscod2 = r.bits(2)
                guard fscod2 < 3 else { return nil }
                rate = [24000, 22050, 16000][fscod2]
            } else {
                blocks = [1, 2, 3, 6][r.bits(2)]
                rate = [48000, 44100, 32000][fscod]
            }
            let acmod = r.bits(3)
            let lfe = r.bits(1)
            return AC3Header(isEAC3: true, sampleRate: rate, channels: acmodChannels[acmod] + lfe,
                             samplesPerFrame: blocks * 256, frameSize: (frmsiz + 1) * 2, streamType: strmtyp)
        }
        return nil
    }
}
