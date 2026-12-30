import Foundation

/// Common interface of the demuxers (Matroska, MPEG-TS/M2TS, Blu-ray playlist, MPEG-PS/DVD).
/// Times start at 0 (start of the file or the playlist), in nanoseconds.
/// Tracks use the Matroska codec IDs as engine-internal names ("V_MPEGH/ISO/HEVC", "A_AC3" …).
public protocol MediaDemuxer: Actor {
    var info: MediaInfo { get }
    var tracks: [MediaTrack] { get }
    var chapters: [Chapter] { get }
    var ioStatistics: (reads: Int, bytes: Int64) { get }
    /// Next packet in file order, `nil` at the end.
    func nextPacket() async throws -> MediaPacket?
    /// Seeks to the last entry point (keyframe) <= `time` for `track`; returns its time.
    func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds
    /// Entry point nearest to `time`, at most `within` away; nil if there is none or the container has no index.
    /// Starting exactly there needs no pictures decoded in advance.
    func entryPoint(near time: Nanoseconds, within: Nanoseconds, track: UInt64?) async -> Nanoseconds?
    /// Fetch what a `seek` to each of these targets would read first, in the background, and keep it until the next call.
    /// Does not touch the reading position. Local sources ignore it. The task ends once the first target is there.
    @discardableResult
    func preload(_ targets: [PreloadTarget], track: UInt64?) async -> Task<Void, Never>?
}

/// Likely target of a jump and how much of the film from there on is fetched in advance
public struct PreloadTarget: Sendable, Equatable {
    public var time: Nanoseconds
    public var length: Nanoseconds
    public init(_ time: Nanoseconds, length: Nanoseconds = 2_000_000_000) { self.time = time; self.length = length }

    /// Bytes for `length` out of a section between two entry points: the first picture is several times as large as the
    /// average, so a fifth of the section comes on top. `limit`: 12 MiB
    func bytes(from start: Int64, to end: Int64, lasting time: Nanoseconds) -> Range<Int64> {
        let span = Double(max(1, end - start))
        let part = time > length ? min(1, Double(length) / Double(time) + 0.2) : 1
        return start..<(start + max(1, min(Int64(span * part), 12 << 20)))
    }
}

/// Defaults for containers without an index. Implementations have to be `async` too: a synchronous one loses against these
/// when it is called on the concrete type from another actor.
public extension MediaDemuxer {
    func entryPoint(near time: Nanoseconds, within: Nanoseconds, track: UInt64?) async -> Nanoseconds? { nil }
    @discardableResult
    func preload(_ targets: [PreloadTarget], track: UInt64?) async -> Task<Void, Never>? { nil }
}

public enum ContainerKind: String, Sendable {
    case matroska, transportStream188, transportStream192, programStream
    /// MP4, M4V, MOV (ISO-BMFF and QuickTime; task Engine 36)
    case isoBMFF
}

public enum Demuxers {
    /// Name of the reader for diagnostics ("Matroska", "MP4/MOV (ISO-BMFF, fragmented)", ...)
    public static func reader(_ d: any MediaDemuxer) async -> String {
        switch d {
        case let m as MatroskaDemuxer: return await m.docType == "webm" ? "WebM" : "Matroska"
        case let m as MP4Demuxer:
            let marker = await m.marker?.trimmingCharacters(in: .whitespaces)
            let isFragmented = await m.isFragmented
            return "MP4/MOV (ISO-BMFF" + (marker.map { ", " + $0 } ?? "") + (isFragmented ? ", fragmented" : "") + ")"
        case is TransportStreamDemuxer: return "MPEG-TS/M2TS"
        case is BlurayPlaylistDemuxer: return "Blu-ray (Playlist, M2TS)"
        case is ProgramStreamDemuxer: return "Program stream (MPEG-PS)"
        default: return String(describing: type(of: d))
        }
    }

    /// Detects the container from the first bytes and opens the matching demuxer.
    public static func open(_ source: any ByteSource) async throws -> any MediaDemuxer {
        let head = try await source.read(at: 0, count: 1024)
        switch sniff([UInt8](head)) {
        case .matroska: return try await MatroskaDemuxer.open(source)
        case .transportStream188: return try await TransportStreamDemuxer.open(source, packetSize: 188)
        case .transportStream192: return try await TransportStreamDemuxer.open(source, packetSize: 192)
        case .programStream: return try await ProgramStreamDemuxer.open(source)
        case .isoBMFF: return try await MP4Demuxer.open(source)
        case nil: throw EBMLError.notEBML
        }
    }

    public static func sniff(_ b: [UInt8]) -> ContainerKind? {
        if b.count >= 4, b[0] == 0x1A, b[1] == 0x45, b[2] == 0xDF, b[3] == 0xA3 { return .matroska }
        if MP4Boxes.detect(b) { return .isoBMFF }
        func sync(_ size: Int, _ offset: Int) -> Bool {
            let n = (b.count - offset) / size
            guard n >= 2 else { return false }
            return (0..<n).allSatisfy { b[offset + $0 * size] == 0x47 }
        }
        if sync(192, 4) { return .transportStream192 }
        if sync(188, 0) { return .transportStream188 }
        if ProgramStreamDemuxer.sniff(b) { return .programStream }
        return nil
    }
}
