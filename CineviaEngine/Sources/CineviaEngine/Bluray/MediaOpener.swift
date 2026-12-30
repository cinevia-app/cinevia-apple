import Foundation

/// Opens whatever is behind a URL: a Matroska, TS or PS file (VOB), an MPLS playlist, a
/// Blu-ray folder (BDMV, its main playlist), a DVD folder (VIDEO_TS, main title) or a disc image.
public enum MediaOpener {
    /// `session`: for HTTPS with a pinned key (library server); otherwise `URLSession.shared`.
    public static func open(url: URL, headers: [String: String] = [:], session: URLSession? = nil,
                            playlist: String? = nil, angle: Int = 1) async throws -> any MediaDemuxer {
        let ext = url.pathExtension.lowercased()
        if ext == "mpls" {
            // .../BDMV/PLAYLIST/00800.mpls -> root three levels up
            let root = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            return try await openDisc(provider(root, headers, session), playlist: url.lastPathComponent, angle: angle)
        }
        // Server with `disc_image_content`: .../files/{id}/content/ (folder of the image, inner paths encoded)
        if !url.isFileURL, url.absoluteString.hasSuffix("/content/") {
            return try await openFolder(ContentFileProvider(root: url, headers: headers, session: session ?? .shared), playlist: playlist, angle: angle)
        }
        if isDirectory(url) {
            // VIDEO_TS itself: the root is the folder above
            if url.lastPathComponent.uppercased() == "VIDEO_TS" {
                return try await openFolder(provider(url.deletingLastPathComponent(), headers, session), playlist: playlist, angle: angle)
            }
            return try await openFolder(provider(url, headers, session), playlist: playlist, angle: angle)
        }
        let source = try ByteSources.make(for: url, headers: headers, session: session)
        // Disc image (.img/.iso, also `/files/{id}/stream` without extension): UDF identifier from sector 16
        let head = try await source.read(at: 0, count: 1024)
        if Demuxers.sniff([UInt8](head)) == nil, try await isDiscImage(source) {
            return try await openImage(source, playlist: playlist, angle: angle)
        }
        return try await Demuxers.open(source)
    }

    /// Detects a disc image by its Volume Recognition Sequence (sector 16: BEA01, CD001, NSR02/03).
    public static func isDiscImage(_ source: any ByteSource) async throws -> Bool {
        let d = try await source.read(at: 16 * 2048, count: 6)
        guard d.count == 6 else { return false }
        let id = String(decoding: d[(d.startIndex + 1)..<(d.startIndex + 6)], as: UTF8.self)
        return ["BEA01", "CD001", "NSR02", "NSR03"].contains(id)
    }

    /// Disc image: read BDMV or VIDEO_TS in UDF or ISO 9660 (CineviaCore).
    public static func openImage(_ source: any ByteSource, playlist: String? = nil, angle: Int = 1) async throws -> any MediaDemuxer {
        try await openFolder(try await DiscImageFileProvider.open(source), playlist: playlist, angle: angle)
    }

    /// Disc folder (image, directory, server content): Blu-ray with the main playlist (or the named one), DVD with
    /// the main title. `playlist` for DVDs: title number ("3" or "title-3" as in `tech.playlist`) or nil.
    /// Without a folder listing (server without listing) Blu-ray is assumed.
    public static func openFolder(_ provider: any FileProvider, playlist: String? = nil, angle: Int = 1) async throws -> any MediaDemuxer {
        let root = (try? await provider.list("")) ?? []
        if root.contains(where: { $0.uppercased() == "VIDEO_TS" }) {
            let disc = try await DVDDisc.open(provider)
            let title = playlist.flatMap { Int($0.hasPrefix("title-") ? String($0.dropFirst(6)) : $0) }
            let n = disc.angle(title: title)
            let w = max(1, min(angle, n))
            let d = try await disc.demuxer(title: title, angle: w)
            await d.setAngle(count: n, played: w)
            return d
        }
        if root.isEmpty || root.contains(where: { $0.uppercased() == "BDMV" }) {
            return try await openDisc(provider, playlist: playlist, angle: angle)
        }
        if root.contains(where: { $0.uppercased() == "HVDVD_TS" }) { throw MediaOpenerError.hdDVD }
        throw MediaOpenerError.unknownImage(root)
    }

    public static func openDisc(_ provider: any FileProvider, playlist name: String? = nil, angle: Int = 1) async throws -> BlurayPlaylistDemuxer {
        let disc = try await BlurayDisc.open(provider)
        let chosen = name.flatMap { n in disc.playlists.first { $0.name == n } } ?? disc.mainPlaylist
        guard let chosen else { throw BlurayError.noPlaylist }
        return try await BlurayPlaylistDemuxer.open(disc: disc, playlist: chosen, angle: angle)
    }

    static func provider(_ root: URL, _ headers: [String: String], _ session: URLSession?) -> any FileProvider {
        root.isFileURL ? LocalFileProvider(root: root) : HTTPFileProvider(root: root, headers: headers, session: session ?? .shared)
    }

    /// Local: a real folder. HTTP: path ends in "/".
    static func isDirectory(_ url: URL) -> Bool {
        if url.isFileURL {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
        }
        return url.absoluteString.hasSuffix("/")
    }
}

public enum MediaOpenerError: Error, CustomStringConvertible, Sendable {
    case unknownImage([String])
    /// Raw HD DVD image: encrypted as a rule, and there is no reader for `HVDVD_TS` yet
    case hdDVD
    public var description: String {
        switch self {
        case let .unknownImage(r): "Image without BDMV or VIDEO_TS (root: \(r.joined(separator: ", ")))"
        case .hdDVD: "HD DVD disc images cannot be played"
        }
    }
}
