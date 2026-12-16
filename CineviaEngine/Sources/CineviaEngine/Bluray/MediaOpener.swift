import Foundation

/// Oeffnet, was hinter einer URL steckt: Matroska-, TS- oder PS-Datei (VOB), eine MPLS-Playlist, einen
/// Blu-ray-Ordner (BDMV, dort die Hauptplaylist), einen DVD-Ordner (VIDEO_TS, Haupttitel) oder ein Disc-Abbild.
public enum MediaOpener {
    /// `session`: fuer HTTPS mit festgenageltem Schluessel (Mediathek-Server); sonst `URLSession.shared`.
    public static func open(url: URL, headers: [String: String] = [:], session: URLSession? = nil,
                            playlist: String? = nil, winkel: Int = 1) async throws -> any MediaDemuxer {
        let ext = url.pathExtension.lowercased()
        if ext == "mpls" {
            // .../BDMV/PLAYLIST/00800.mpls -> Wurzel drei Ebenen hoeher
            let root = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            return try await openDisc(provider(root, headers, session), playlist: url.lastPathComponent, winkel: winkel)
        }
        // Server mit `abbild_inhalt`: .../dateien/{id}/inhalt/ (Ordner des Abbilds, innere Pfade kodiert)
        if !url.isFileURL, url.absoluteString.hasSuffix("/inhalt/") {
            return try await openFolder(InhaltFileProvider(root: url, headers: headers, session: session ?? .shared), playlist: playlist, winkel: winkel)
        }
        if isDirectory(url) {
            // VIDEO_TS selbst: Wurzel ist der Ordner darueber
            if url.lastPathComponent.uppercased() == "VIDEO_TS" {
                return try await openFolder(provider(url.deletingLastPathComponent(), headers, session), playlist: playlist, winkel: winkel)
            }
            return try await openFolder(provider(url, headers, session), playlist: playlist, winkel: winkel)
        }
        let source = try ByteSources.make(for: url, headers: headers, session: session)
        // Disc-Abbild (.img/.iso, auch `/dateien/{id}/stream` ohne Endung): UDF-Kennung ab Sektor 16
        let head = try await source.read(at: 0, count: 1024)
        if Demuxers.sniff([UInt8](head)) == nil, try await isDiscImage(source) {
            return try await openImage(source, playlist: playlist, winkel: winkel)
        }
        return try await Demuxers.open(source)
    }

    /// Erkennt ein Disc-Abbild an der Volume Recognition Sequence (Sektor 16: BEA01, CD001, NSR02/03).
    public static func isDiscImage(_ source: any ByteSource) async throws -> Bool {
        let d = try await source.read(at: 16 * 2048, count: 6)
        guard d.count == 6 else { return false }
        let id = String(decoding: d[(d.startIndex + 1)..<(d.startIndex + 6)], as: UTF8.self)
        return ["BEA01", "CD001", "NSR02", "NSR03"].contains(id)
    }

    /// Disc-Abbild: BDMV oder VIDEO_TS im UDF bzw. ISO 9660 lesen (FilmhortKern).
    public static func openImage(_ source: any ByteSource, playlist: String? = nil, winkel: Int = 1) async throws -> any MediaDemuxer {
        try await openFolder(try await AbbildFileProvider.open(source), playlist: playlist, winkel: winkel)
    }

    /// Disc-Ordner (Abbild, Verzeichnis, Server-Inhalt): Blu-ray mit Hauptplaylist (oder der genannten), DVD mit
    /// dem Haupttitel. `playlist` bei DVDs: Titelnummer ("3" bzw. "titel-3" wie in `technik.playlist`) oder nil.
    /// Ohne Ordnerliste (Server ohne Listing) gilt Blu-ray.
    public static func openFolder(_ provider: any FileProvider, playlist: String? = nil, winkel: Int = 1) async throws -> any MediaDemuxer {
        let root = (try? await provider.list("")) ?? []
        if root.contains(where: { $0.uppercased() == "VIDEO_TS" }) {
            let disc = try await DVDDisc.open(provider)
            let titel = playlist.flatMap { Int($0.hasPrefix("titel-") ? String($0.dropFirst(6)) : $0) }
            let n = disc.winkel(title: titel)
            let w = max(1, min(winkel, n))
            let d = try await disc.demuxer(title: titel, winkel: w)
            await d.setzeWinkel(anzahl: n, gespielt: w)
            return d
        }
        if root.isEmpty || root.contains(where: { $0.uppercased() == "BDMV" }) {
            return try await openDisc(provider, playlist: playlist, winkel: winkel)
        }
        throw MediaOpenerError.unknownImage(root)
    }

    public static func openDisc(_ provider: any FileProvider, playlist name: String? = nil, winkel: Int = 1) async throws -> BlurayPlaylistDemuxer {
        let disc = try await BlurayDisc.open(provider)
        let chosen = name.flatMap { n in disc.playlists.first { $0.name == n } } ?? disc.mainPlaylist
        guard let chosen else { throw BlurayError.noPlaylist }
        return try await BlurayPlaylistDemuxer.open(disc: disc, playlist: chosen, winkel: winkel)
    }

    static func provider(_ root: URL, _ headers: [String: String], _ session: URLSession?) -> any FileProvider {
        root.isFileURL ? LocalFileProvider(root: root) : HTTPFileProvider(root: root, headers: headers, session: session ?? .shared)
    }

    /// Lokal: echter Ordner. HTTP: Pfad endet auf "/".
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
    public var description: String {
        switch self {
        case let .unknownImage(r): "Abbild ohne BDMV oder VIDEO_TS (Wurzel: \(r.joined(separator: ", ")))"
        }
    }
}
