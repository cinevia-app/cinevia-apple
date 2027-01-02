import AudioToolbox
import CoreMedia
import Foundation

public enum SampleBufferFactory {
    static let nanoTimescale: CMTimeScale = 1_000_000_000

    public static func time(_ ns: Nanoseconds) -> CMTime { CMTime(value: ns, timescale: nanoTimescale) }

    /// One video frame per packet (lacing practically never occurs for video; if it does, one sample per frame).
    /// Matroska only knows PTS (DTS stays invalid, the display layer orders by itself); MPEG-TS also delivers DTS.
    public static func video(_ p: MediaPacket, format: CMVideoFormatDescription, frameDuration: Nanoseconds?,
                             doNotDisplay: Bool = false) throws -> CMSampleBuffer {
        let block = try blockBuffer(p.frames)
        let n = p.frames.count
        let dur = frameDuration.map(time) ?? (p.duration.map { time($0 / Int64(max(n, 1))) } ?? .invalid)
        var timing = (0..<n).map { i in
            CMSampleTimingInfo(duration: dur,
                               presentationTimeStamp: time(p.timestamp + (frameDuration ?? 0) * Int64(i)),
                               decodeTimeStamp: p.decodeTimestamp.map { time($0 + (frameDuration ?? 0) * Int64(i)) } ?? .invalid)
        }
        var sizes = p.frames.map(\.count)
        var sb: CMSampleBuffer?
        let st = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                           sampleCount: n, sampleTimingEntryCount: timing.count, sampleTimingArray: &timing,
                                           sampleSizeEntryCount: sizes.count, sampleSizeArray: &sizes, sampleBufferOut: &sb)
        guard st == noErr, let sb else { throw FormatError.coreMedia("CMSampleBufferCreateReady (Video)", st) }
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary] {
            for d in arr {
                if !p.isKeyframe {
                    d[kCMSampleAttachmentKey_NotSync] = true
                    d[kCMSampleAttachmentKey_DependsOnOthers] = true
                } else {
                    d[kCMSampleAttachmentKey_DependsOnOthers] = false
                }
                if doNotDisplay { d[kCMSampleAttachmentKey_DoNotDisplay] = true }
            }
        }
        return sb
    }

    /// All frames of a block (lacing) as one audio sample buffer with packet descriptions.
    /// `pts`: exact presentation time (feeder: carried forward from the frame count), otherwise the packet's
    public static func audio(_ p: MediaPacket, format: AudioFormat, pts: CMTime? = nil) throws -> CMSampleBuffer {
        var p = p
        // MP3: exactly one frame per packet description (container packets can hold several)
        if format.formatID == kAudioFormatMPEGLayer3 { p.frames = MPEGAudioHeader.singleFrames(p.frames) }
        let block = try blockBuffer(p.frames)
        let start = pts ?? time(p.timestamp)
        if format.formatID == kAudioFormatLinearPCM, format.bytesPerFrame > 0 {
            let total = p.frames.reduce(0) { $0 + $1.count }
            var sb: CMSampleBuffer?
            let st = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format.formatDescription,
                sampleCount: total / format.bytesPerFrame, presentationTimeStamp: start, packetDescriptions: nil,
                sampleBufferOut: &sb)
            guard st == noErr, let sb else { throw FormatError.coreMedia("CMAudioSampleBufferCreate (LPCM)", st) }
            return sb
        }
        var offset: Int64 = 0
        var descs = p.frames.map { f -> AudioStreamPacketDescription in
            defer { offset += Int64(f.count) }
            return AudioStreamPacketDescription(mStartOffset: offset, mVariableFramesInPacket: 0, mDataByteSize: UInt32(f.count))
        }
        var sb: CMSampleBuffer?
        let st = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format.formatDescription,
            sampleCount: p.frames.count, presentationTimeStamp: start, packetDescriptions: &descs,
            sampleBufferOut: &sb)
        guard st == noErr, let sb else { throw FormatError.coreMedia("CMAudioSampleBufferCreateReadyWithPacketDescriptions", st) }
        return sb
    }

    /// Copies the frames into a contiguous CMBlockBuffer (CoreMedia manages the memory).
    static func blockBuffer(_ frames: [Data]) throws -> CMBlockBuffer {
        let total = frames.reduce(0) { $0 + $1.count }
        var bb: CMBlockBuffer?
        var st = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: total,
                                                    blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                    offsetToData: 0, dataLength: total, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                    blockBufferOut: &bb)
        guard st == noErr, let bb else { throw FormatError.coreMedia("CMBlockBufferCreateWithMemoryBlock", st) }
        var off = 0
        for f in frames {
            st = f.withUnsafeBytes { p in p.baseAddress.map { CMBlockBufferReplaceDataBytes(with: $0, blockBuffer: bb, offsetIntoDestination: off, dataLength: f.count) } ?? noErr }
            guard st == noErr else { throw FormatError.coreMedia("CMBlockBufferReplaceDataBytes", st) }
            off += f.count
        }
        return bb
    }
}
