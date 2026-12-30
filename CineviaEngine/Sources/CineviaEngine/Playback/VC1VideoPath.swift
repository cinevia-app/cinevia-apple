import CoreMedia
import CoreVideo
import Foundation
import VC1Core

/// VC-1 for the renderer: decoded in software by `VC1Core`, because no Apple system has a decoder for it. Frames come
/// out as 4:2:0 (420v) in display order with their final times.
///
/// Times: Matroska stores VC-1 as V_MS/VFW/FOURCC and then with decoding times (the video starts one frame before audio
/// and subtitles, seen in all files from MakeMKV). By the buffer model of the standard a picture is displayed when the
/// packet that releases it is decoded: a B picture right away, an anchor with the next anchor. Transport streams carry
/// display times.
///
/// Films at 24000/1001 come out on an even grid: the container only has milliseconds, and HD DVD stores 24 frames/s with
/// 2:3 repeat flags, so that the times alternate between 33 and 50 ms in decoding order (see `VC1FilmGrid`).
public final class VC1VideoPath: SecondaryVideoPath, @unchecked Sendable {
    public struct Stats: Sendable, Codable, Equatable {
        public var submitted = 0
        public var decoded = 0
        public var emitted = 0
        /// Pictures with missing parts (taken from the previous picture)
        public var damaged = 0
        /// Pictures without their references: normal directly after a jump
        public var dropped = 0
        /// Packets without a readable picture
        public var errors = 0
        public var lastError: String?
        /// Bitstream parsing on the path's queue; the picture is built on further threads meanwhile
        public var parseMsPerFrame = 0.0
        public var threads = 0
        /// Times on the 24p grid, and how often the grid had to start anew
        public var isOnGrid = false
        public var gridRestarts = 0
    }

    public let format: VideoFormat
    static let maxOutput = 12
    static let maxSubmitted = 4

    private let lock = NSLock()
    private let work = DispatchQueue(label: "engine.vc1", qos: .userInitiated)
    private var stat = Stats()
    private var generation = 0
    private var inProgress = 0
    private var inputEnded = false
    private var output: [CMSampleBuffer] = []
    private var _onOutput: (@Sendable () -> Void)?

    // Only on `work`
    private struct Packet { let pts: CMTime; let hidden: Bool }
    private let decoder: VC1Decoder
    private var packets: [Int64: Packet] = [:]
    private var number: Int64 = 0
    private var newest: Packet?
    private var previous = CMTime.invalid
    private var grid: VC1FilmGrid?
    private let frameDuration: CMTime
    private var pool: CVPixelBufferPool?
    private var poolSize = (0, 0)
    private var formatDescription: CMVideoFormatDescription?

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set { lock.withLock { _onOutput = newValue } }
    }

    public init(format: VideoFormat) throws {
        self.format = format
        guard let headers = format.vc1Headers else { throw FormatError.invalidCodecPrivate("VC-1 without headers") }
        // Two threads next to the parsing were fastest on the three cores of the A10X.
        let threads = max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 1))
        decoder = VC1Decoder(threads: threads)
        try decoder.configure(headers)
        stat.threads = threads
        let film = format.frameRate.map(VC1FilmGrid.isFilm) ?? false
        if film { grid = VC1FilmGrid() }
        frameDuration = film ? VC1FilmGrid.duration
            : CMTime(seconds: 1 / (format.frameRate ?? 24), preferredTimescale: 240_000)
    }

    public var statsSnapshot: Stats { lock.withLock { stat } }

    public var isReadyForMoreMediaData: Bool {
        lock.withLock { !inputEnded && inProgress < Self.maxSubmitted && output.count < Self.maxOutput }
    }

    public var isDrained: Bool { lock.withLock { inputEnded && output.isEmpty && inProgress == 0 } }

    /// Seeking: discard everything. Decoding continues with the next I picture.
    public func reset() {
        lock.withLock {
            generation += 1
            output.removeAll()
            inputEnded = false
        }
        work.sync {
            decoder.reset()
            packets.removeAll()
            newest = nil
            previous = .invalid
            grid?.reset()
        }
        lock.withLock { inProgress = 0 }
    }

    public func invalidate() { reset() }

    public func submit(_ sb: CMSampleBuffer) {
        let hidden = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?
            .first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
        let packet = Packet(pts: sb.presentationTimeStamp, hidden: hidden)
        let gen = lock.withLock { () -> Int in
            inProgress += 1
            stat.submitted += 1
            return generation
        }
        nonisolated(unsafe) let sample = sb
        work.async { [weak self] in
            guard let self, self.lock.withLock({ gen == self.generation }) else { return }
            self.decode(sample, packet)
            // Also without a frame: there is room for the next packet.
            let callback = self.lock.withLock { () -> (@Sendable () -> Void)? in
                guard gen == self.generation else { return nil }
                self.inProgress -= 1
                return self._onOutput
            }
            callback?()
        }
    }

    public func finish() {
        work.sync { deliver(decoder.finish()) }
        let callback = lock.withLock { () -> (@Sendable () -> Void)? in inputEnded = true; return _onOutput }
        callback?()
    }

    public func dequeue() -> CMSampleBuffer? {
        lock.withLock {
            guard !output.isEmpty else { return nil }
            stat.emitted += 1
            return output.removeFirst()
        }
    }

    // MARK: - On `work`

    private func decode(_ sb: CMSampleBuffer, _ packet: Packet) {
        guard let block = sb.dataBuffer else { return }
        number += 1
        packets[number] = packet
        packets[number - 64] = nil
        newest = packet
        var bytes = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
        guard !bytes.isEmpty,
              CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes) == noErr else { return }
        do {
            deliver(try decoder.decode(bytes, tag: number))
        } catch {
            lock.withLock { stat.errors += 1; stat.lastError = "\(error)" }
        }
        let s = decoder.statistics, ms = Double(s.parsing.components.attoseconds) / 1e15 + Double(s.parsing.components.seconds) * 1000
        lock.withLock {
            stat.decoded = s.pictures
            stat.damaged = s.damaged
            stat.dropped = s.dropped
            stat.parseMsPerFrame = s.pictures > 0 ? ms / Double(s.pictures) : 0
        }
    }

    private func deliver(_ frames: [VC1Frame]) {
        for frame in frames {
            let source: Packet?
            if format.hasDecodeTimes {
                source = frame.releaseTag.flatMap { packets[$0] }
                    // The last picture of the film: one frame after the last packet
                    ?? newest.map { Packet(pts: CMTimeAdd($0.pts, frameDuration), hidden: $0.hidden) }
            } else {
                source = packets[frame.tag]
            }
            guard let source, source.pts.isValid else { continue }
            var pts = source.pts
            if let t = grid?.time(for: pts) {
                pts = t
                let (on, restarts) = (grid!.isOnGrid, grid!.restarts)
                lock.withLock { stat.isOnGrid = on; stat.gridRestarts = restarts }
            }
            if source.hidden || previous.isValid && CMTimeCompare(pts, previous) <= 0 { continue }
            guard let buffer = pixelBuffer(frame) else { continue }
            previous = pts
            give(buffer, pts)
        }
    }

    private func pixelBuffer(_ frame: VC1Frame) -> CVPixelBuffer? {
        if pool == nil || poolSize != (frame.width, frame.height) {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: frame.width,
                kCVPixelBufferHeightKey as String: frame.height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
            ]
            pool = nil
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
            poolSize = (frame.width, frame.height)
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        frame.copy(luma: luma.assumingMemoryBound(to: UInt8.self), lumaStride: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                   chroma: chroma.assumingMemoryBound(to: UInt8.self), chromaStride: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
        let e = format.extensions
        for (key, source) in [(kCVImageBufferColorPrimariesKey, kCMFormatDescriptionExtension_ColorPrimaries),
                              (kCVImageBufferTransferFunctionKey, kCMFormatDescriptionExtension_TransferFunction),
                              (kCVImageBufferYCbCrMatrixKey, kCMFormatDescriptionExtension_YCbCrMatrix),
                              (kCVImageBufferPixelAspectRatioKey, kCMFormatDescriptionExtension_PixelAspectRatio)] {
            if let v = e[source as String] { CVBufferSetAttachment(buffer, key, v as CFTypeRef, .shouldPropagate) }
        }
        CVBufferSetAttachment(buffer, kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocation_Left, .shouldPropagate)
        return buffer
    }

    private func give(_ buffer: CVPixelBuffer, _ pts: CMTime) {
        if formatDescription == nil || !CMVideoFormatDescriptionMatchesImageBuffer(formatDescription!, imageBuffer: buffer) {
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &formatDescription)
        }
        guard let formatDescription else { return }
        var timing = CMSampleTimingInfo(duration: frameDuration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: formatDescription,
                                                 sampleTiming: &timing, sampleBufferOut: &sb)
        guard let sb else { return }
        lock.withLock { output.append(sb) }
    }
}

/// Even times for film at 24000/1001 frames/s out of rounded or 2:3 alternating ones.
///
/// Every frame comes exactly one film frame after the previous one as long as that stays within 45 ms of the time in the
/// stream; a constant difference is reduced by at most 0.5 ms per frame, so that picture and sound match. Larger
/// differences (cut in the file, lost pictures) start the grid anew. While the stream really runs at another rate (video
/// sequences at 29.97 frames/s on an HD DVD), its own times apply.
struct VC1FilmGrid {
    static let duration = CMTime(value: 1001, timescale: 24000)
    static let seconds = 1001.0 / 24000
    static func isFilm(_ rate: Double) -> Bool { abs(rate - 24000.0 / 1001) < 0.01 }

    private(set) var isOnGrid = false
    private(set) var restarts = 0
    private var last: Double?
    private var error = 0.0
    private var recent: [Double] = []

    mutating func reset() {
        last = nil
        error = 0
        recent = []
        isOnGrid = false
    }

    mutating func time(for pts: CMTime) -> CMTime {
        let stamp = pts.seconds
        recent.append(stamp)
        if recent.count > 11 { recent.removeFirst() }
        // Average of ten intervals: film 41.7 ms (with 2:3 at most 2 ms off), video 33.4 ms
        let isFilm = recent.count < 11 || (recent[10] - recent[0]) / 10 > 0.038
        guard isFilm else {
            isOnGrid = false
            last = nil
            return pts
        }
        guard let before = last, abs(before + Self.seconds - stamp) < 0.045 else {
            if last != nil { restarts += 1 }
            last = stamp
            error = 0
            isOnGrid = true
            return pts
        }
        var next = before + Self.seconds
        error += (stamp - next - error) / 24
        if abs(error) > 0.002 {
            let step = min(max(error, -0.0005), 0.0005)
            next += step
            error -= step
        }
        last = next
        isOnGrid = true
        return CMTime(value: Int64((next * 1_000_000).rounded()), timescale: 1_000_000)
    }
}

/// What the engine finds out about a VC-1 track before it plays: sequences with the interlace flag may hold film with
/// repeat flags (HD DVD: container says 29.97 frames/s) or really interlaced pictures, which `VC1Core` cannot decode.
public enum VC1Probe {
    public enum Finding: Sendable, Equatable { case film, video, interlaced }

    /// Frame duration of film as track information
    public static let filmDuration = Nanoseconds(VC1FilmGrid.seconds * 1e9)

    /// Reads up to 48 pictures from the current position; the engine seeks afterwards anyway.
    public static func examine(_ demuxer: any MediaDemuxer, track: MediaTrack) async -> Finding? {
        guard let cp = track.codecPrivate, let info = VC1StreamInfo([UInt8](cp)), info.sequence.interlace else { return nil }
        var times: [Double] = []
        while times.count < 48, let p = try? await demuxer.nextPacket() {
            guard p.track == track.number, let frame = p.frames.first else { continue }
            if VC1StreamInfo.picture(in: frame, sequence: info.sequence) == .interlaced { return .interlaced }
            times.append(p.timestamp.seconds)
        }
        times.sort()
        guard times.count > 12, let a = times.first, let b = times.last else { return nil }
        return abs((b - a) / Double(times.count - 1) - VC1FilmGrid.seconds) < 0.0012 ? .film : .video
    }
}
