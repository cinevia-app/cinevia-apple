import AudioToolbox
import CoreMedia
import DTSCore
import Foundation

public struct AudioFormat: @unchecked Sendable {
    public let formatDescription: CMAudioFormatDescription
    public let formatID: AudioFormatID
    public let sampleRate: Double
    public let channels: Int
    /// Samples per packet (AC-3 1536, AAC 1024, MP3 1152 or 576), for duration and timestamps
    public let framesPerPacket: Int
    public let codecName: String
    /// LPCM only: bytes per sample instant across all channels
    public var bytesPerFrame = 0
    /// Tracks that the engine decodes itself (DTS core): returns one decoder per feeder that converts packets into
    /// LPCM in the `formatDescription` format.
    public var makeDecoder: (@Sendable () -> any AudioPacketDecoder)?
}

/// Software decoder for an audio track: packet frames in, interleaved LPCM (like `AudioFormat`) out.
public protocol AudioPacketDecoder: AnyObject {
    /// Empty result: nothing playable in the packet (e.g. only an extension substream)
    func decode(_ frames: [Data]) -> Data
    /// Short state for diagnostics
    var status: String { get }
}

/// Substitute when a decoder cannot be created: delivers nothing (the track stays silent, the diagnostics say so)
final class EmptyDecoder: AudioPacketDecoder {
    func decode(_ frames: [Data]) -> Data { Data() }
    var status: String { "Decoder not available" }
}

/// DTS core as Float32 LPCM. Packets with a channel count different from the one at opening are discarded.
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
        var t = String(format: "DTS core: %d frames, %.1f %% CPU", s.frames, cpu * 100)
        if s.dsyncErrors + s.invalidFrames > 0 { t += ", errors \(s.dsyncErrors + s.invalidFrames)" }
        if s.adpcmWithoutTable > 0 { t += ", ADPCM estimated \(s.adpcmWithoutTable)/\(s.adpcmSubbands)" }
        if s.hfvqWithoutTable > 0 { t += ", HF VQ muted" }
        if dropped > 0 { t += ", dropped \(dropped)" }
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
        // LPCM: the Blu-ray channel order is not mapped yet for multichannel
        if track.playbackCodecID == "A_PCM/INT/BIG" { return (track.audio?.channels ?? 0) <= 2 }
        return true
    }

    /// `firstFrame`: first frame of the track; for AC-3/E-AC-3 channels and rate are read from it,
    /// because Matroska values for E-AC-3 (dependent substreams, 7.1) often only describe the core.
    public static func make(for track: MediaTrack, firstFrame: Data? = nil, ac3DecodeOurselves: Bool = AC3PCM.active) throws -> AudioFormat {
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
                               channels: a.channels, framesPerPacket: 1, codecName: "LPCM \(bits)-bit", bytesPerFrame: bytes * a.channels)
        case "A_AC3", "A_EAC3":
            let eac3 = track.playbackCodecID == "A_EAC3"
            let info = firstFrame.flatMap { AC3Header.parse($0) }
            let rate = Double(info?.sampleRate ?? Int(a.samplingFrequency))
            let channels = info?.channels ?? a.channels
            let frames = info?.samplesPerFrame ?? 1536
            // Comparison path (spike AC-3): decode ourselves and give LPCM to the renderer
            if ac3DecodeOurselves, let f = AC3PCM.formats(rate: rate, channels: channels, eac3: eac3, frame: frames) {
                var off = f.off
                let fd: CMAudioFormatDescription
                if var l = f.layout { fd = try create(&off, cookie: nil, layout: &l) } else { fd = try create(&off, cookie: nil) }
                var pcm = AudioFormat(formatDescription: fd, formatID: kAudioFormatLinearPCM, sampleRate: rate, channels: channels,
                                      framesPerPacket: 1, codecName: (eac3 ? "E-AC-3" : "AC-3") + " (self-decoded)",
                                      bytesPerFrame: 4 * channels)
                let one = f.one, outF = f.off
                pcm.makeDecoder = { AC3PacketDecoder(one: one, off: outF).map { $0 as any AudioPacketDecoder } ?? EmptyDecoder() }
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
            // Own decoder: core only; without a core (pure DTS-HD substream) not playable
            guard let h = firstFrame.flatMap({ DTSFrameHeader.findCore(in: $0) }), h.primaryChannels != nil else {
                throw FormatError.unsupportedCodec("A_DTS without core")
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
                                channels: ch, framesPerPacket: 1, codecName: "DTS core (software)", bytesPerFrame: 4 * ch)
            f.makeDecoder = { DTSPacketDecoder(channels: ch) }
            return f
        case "A_MPEG/L3":
            // MP3 via AudioToolbox (task Engine 37, item 3); rate and channels from the first frame, if present
            let h = firstFrame.flatMap { MPEGAudioHeader.parse($0) }
            let rate = Double(h?.sampleRate ?? Int(a.samplingFrequency))
            let channels = h?.channels ?? a.channels
            let frames = h?.samplesPerFrame ?? (rate >= 32000 ? 1152 : 576)
            guard rate > 0, channels > 0 else { throw FormatError.unsupportedCodec("A_MPEG/L3 without rate or channels") }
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

    /// Old Matroska IDs like A_AAC/MPEG4/LC carry no CodecPrivate; then build the AudioSpecificConfig ourselves.
    static func synthesizeASC(codecID: String, audio: AudioSettings) -> Data {
        let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let idx = UInt8(rates.firstIndex(of: audio.samplingFrequency) ?? 3)
        let type: UInt8 = codecID.contains("MAIN") ? 1 : codecID.contains("SSR") ? 3 : codecID.contains("LTP") ? 4 : 2
        let ch = UInt8(min(audio.channels, 7))
        return Data([type << 3 | idx >> 1, (idx & 1) << 7 | ch << 3])
    }

    /// ES_Descriptor as in the esds atom, the form that CoreMedia expects as the magic cookie for AAC.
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
        var it = Data([0, 0, 0]) // ES_ID, Flags
        it.append(descriptor(0x04, dcd))
        it.append(descriptor(0x06, Data([0x02])))
        return descriptor(0x03, it)
    }
}

/// AudioSpecificConfig (ISO/IEC 14496-3), only the first fields.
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

/// AC-3 (A/52 5.4) and E-AC-3 (annex E) syncframe header: rate, channels, samples per frame.
public struct AC3Header: Sendable, Equatable {
    /// A/52 table 5.18: 16-bit words per frame for 48, 44.1 and 32 kHz
    static let ac3Words: [[Int]] = [
        [64, 64, 80, 80, 96, 96, 112, 112, 128, 128, 160, 160, 192, 192, 224, 224, 256, 256, 320, 320, 384, 384,
         448, 448, 512, 512, 640, 640, 768, 768, 896, 896, 1024, 1024, 1152, 1152, 1280, 1280],
        [69, 70, 87, 88, 104, 105, 121, 122, 139, 140, 174, 175, 208, 209, 243, 244, 278, 279, 348, 349, 417, 418,
         487, 488, 557, 558, 696, 697, 835, 836, 975, 976, 1114, 1115, 1253, 1254, 1393, 1394],
        [96, 96, 120, 120, 144, 144, 168, 168, 192, 192, 240, 240, 288, 288, 336, 336, 384, 384, 480, 480, 576, 576,
         672, 672, 768, 768, 960, 960, 1152, 1152, 1344, 1344, 1536, 1536, 1728, 1728, 1920, 1920],
    ]

    /// Splits a buffer into syncframes. E-AC-3: dependent substreams are attached to the preceding independent
    /// frame (one packet per access unit). Bytes without sync (e.g. TrueHD units) are skipped.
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

    /// A Matroska/TS frame is intact: it starts with sync and consists exactly of whole syncframes. A frame
    /// truncated at a section seam (or its remainder without sync) otherwise makes the audio output flush automatically.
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
    /// Frame size in bytes
    public var frameSize: Int
    /// E-AC-3: 0 independent, 1 dependent (belongs to the previous one), 2 converted from AC-3. AC-3: 0.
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
