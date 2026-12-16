import Foundation

/// Gemeinsame Schnittstelle der Demuxer (Matroska, MPEG-TS/M2TS, Blu-ray-Playlist, MPEG-PS/DVD).
/// Zeiten beginnen bei 0 (Anfang der Datei bzw. der Playlist), in Nanosekunden.
/// Spuren benutzen die Matroska-Codec-IDs als engine-interne Namen ("V_MPEGH/ISO/HEVC", "A_AC3" …).
public protocol MediaDemuxer: Actor {
    var info: MediaInfo { get }
    var tracks: [MediaTrack] { get }
    var chapters: [Chapter] { get }
    var ioStatistics: (reads: Int, bytes: Int64) { get }
    /// Naechstes Paket in Dateireihenfolge, `nil` am Ende.
    func nextPacket() async throws -> MediaPacket?
    /// Springt zum letzten Einstiegspunkt (Keyframe) <= `time` fuer `track`; liefert dessen Zeit.
    func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds
}

public enum ContainerKind: String, Sendable {
    case matroska, transportStream188, transportStream192, programStream
    /// MP4, M4V, MOV (ISO-BMFF und QuickTime; Auftrag Engine 36)
    case isoBMFF
}

public enum Demuxers {
    /// Name des Lesers fuer die Diagnose ("Matroska", "MP4/MOV (ISO-BMFF, fragmentiert)", ...)
    public static func leser(_ d: any MediaDemuxer) async -> String {
        switch d {
        case let m as MatroskaDemuxer: return await m.docType == "webm" ? "WebM" : "Matroska"
        case let m as MP4Demuxer:
            let marke = await m.marke?.trimmingCharacters(in: .whitespaces)
            let fragmentiert = await m.fragmentiert
            return "MP4/MOV (ISO-BMFF" + (marke.map { ", " + $0 } ?? "") + (fragmentiert ? ", fragmentiert" : "") + ")"
        case is TransportStreamDemuxer: return "MPEG-TS/M2TS"
        case is BlurayPlaylistDemuxer: return "Blu-ray (Playlist, M2TS)"
        case is ProgramStreamDemuxer: return "Programmstrom (MPEG-PS)"
        default: return String(describing: type(of: d))
        }
    }

    /// Erkennt den Container an den ersten Bytes und oeffnet den passenden Demuxer.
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
        if MP4Boxen.erkennen(b) { return .isoBMFF }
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
