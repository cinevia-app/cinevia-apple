import AudioToolbox
import CoreMedia
import Foundation

/// Decode AC-3/E-AC-3 in the engine (AudioToolbox, AudioConverter) and give the renderer LPCM instead of leaving the
/// compressed frames to it (spike AC-3, crackling on the Apple TV). Comparison path for the device: if it no longer
/// crackles with LPCM, the cause lies in the renderer's compressed path (decoding per buffer, passing on to the
/// receiver), not in the engine's timestamps or control loop.
///
/// Switch on and off: `AC3PCM.active` (app launch argument `-audio-pcm`) or `ENGINE_AUDIO_PATH=pcm`; applies the next time
/// a file is opened.
public enum AC3PCM {
    nonisolated(unsafe) public static var active = ProcessInfo.processInfo.environment["ENGINE_AUDIO_PATH"] == "pcm"

    /// Input and output format of the converter and the channel layout that AudioToolbox delivers
    static func formats(rate: Double, channels: Int, eac3: Bool, frame: Int)
        -> (one: AudioStreamBasicDescription, off: AudioStreamBasicDescription, layout: AudioChannelLayout?)? {
        let one = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: eac3 ? kAudioFormatEnhancedAC3 : kAudioFormatAC3, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: UInt32(frame), mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        let off = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var e = one, a = off
        var conv: AudioConverterRef?
        guard AudioConverterNew(&e, &a, &conv) == noErr, let conv else { return nil }
        defer { AudioConverterDispose(conv) }
        var size: UInt32 = 0
        var layout: AudioChannelLayout?
        if AudioConverterGetPropertyInfo(conv, kAudioConverterOutputChannelLayout, &size, nil) == noErr,
           size >= UInt32(MemoryLayout<AudioChannelLayout>.size) {
            let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
            defer { raw.deallocate() }
            if AudioConverterGetProperty(conv, kAudioConverterOutputChannelLayout, &size, raw) == noErr {
                let l = raw.assumingMemoryBound(to: AudioChannelLayout.self).pointee
                // Only tags without channel descriptions can be copied this way
                if l.mNumberChannelDescriptions == 0 { layout = l }
            }
        }
        return (one, off, layout)
    }
}

/// Packet by packet through an AudioConverter; the converter persists across all packets (overlap of the
/// MDCT windows at the frame boundaries), a new feeder (seeking) builds a new one.
final class AC3PacketDecoder: AudioPacketDecoder {
    private var conv: AudioConverterRef?
    private let channels: Int
    private let frame: Int
    private var totalFrames = 0, failure = 0, lastError: OSStatus = 0
    /// Input for the callback: own memory, so that the pointer stays valid until the end of the conversion
    private var input = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16)
    private var inputCapacity = 4096
    private var inputLength = 0
    private var description = AudioStreamPacketDescription()
    private var inputDelivered = false

    init?(one: AudioStreamBasicDescription, off: AudioStreamBasicDescription) {
        var e = one, a = off
        guard AudioConverterNew(&e, &a, &conv) == noErr else { return nil }
        channels = Int(off.mChannelsPerFrame)
        frame = Int(one.mFramesPerPacket)
    }

    deinit {
        if let conv { AudioConverterDispose(conv) }
        input.deallocate()
    }

    var status: String { "AC-3 (AudioToolbox) \(totalFrames) frames" + (failure > 0 ? ", \(failure) errors (\(lastError))" : "") }

    func decode(_ frames: [Data]) -> Data {
        guard let conv else { return Data() }
        var off = Data()
        for f in frames {
            if f.count > inputCapacity {
                input.deallocate()
                inputCapacity = f.count
                input = UnsafeMutableRawPointer.allocate(byteCount: f.count, alignment: 16)
            }
            f.copyBytes(to: input.assumingMemoryBound(to: UInt8.self), count: f.count)
            inputLength = f.count
            inputDelivered = false
            description = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(f.count))
            // E-AC-3 can have shorter frames: room for 1536, actual count from the converter
            var count = UInt32(max(frame, 1536))
            var buffer = Data(count: Int(count) * channels * 4)
            let st: OSStatus = buffer.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return AudioConverterFillComplexBuffer(conv, { _, ioCount, ioData, ioDescription, context in
                    let d = Unmanaged<AC3PacketDecoder>.fromOpaque(context!).takeUnretainedValue()
                    guard !d.inputDelivered else { ioCount.pointee = 0; return 1 } // "no more data" for this call
                    d.inputDelivered = true
                    ioCount.pointee = 1
                    ioData.pointee.mBuffers.mData = d.input
                    ioData.pointee.mBuffers.mDataByteSize = UInt32(d.inputLength)
                    ioData.pointee.mBuffers.mNumberChannels = 0
                    if let ioDescription {
                        withUnsafeMutablePointer(to: &d.description) { ioDescription.pointee = $0 }
                    }
                    return noErr
                }, Unmanaged.passUnretained(self).toOpaque(), &count, &list, nil)
            }
            if st != noErr && st != 1 || count == 0 {
                failure += 1; lastError = st
                continue
            }
            totalFrames += 1
            off.append(buffer.prefix(Int(count) * channels * 4))
        }
        return off
    }
}
