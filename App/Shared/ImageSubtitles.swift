import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation

/// Image subtitles from the server (`format=images`, extension `subtitle_images`): tracks the engine does not decode
/// itself arrive as a schedule with PNG images and appear in the subtitle list like its own.
///
/// When the server steps in:
/// - **same file**: the engine does not know the track (DVD/Blu-ray image and M2TS, if the server offers them)
///   or cannot decode it (MKV with zlib-compressed VobSub/PGS track: the engine track with the same number is replaced).
///   If the engine already shows its own image track of the same language and kind, it stays with that (server and engine
///   number DVD and TS tracks differently).
/// - **converted DVD** without its own subtitles: the tracks of the original (`derived_from`), if it offers them.
///
/// Easy on the Pi: one request on open (`GET /files/{id}/subtitles`, from the catalog), for a converted
/// version without subtitles at most two more; schedule and images only once the track is chosen (engine).
enum ImageSubtitlesFromServer {
    struct Choice: Equatable {
        var track: SubtitleTrack
        /// File the track belongs to (the original for a converted DVD)
        var file: String
        /// Own, undecodable engine track with the same number
        var replaced: UInt64?
    }

    static func isImage(_ f: SubtitleFormat) -> Bool { f == .pgs || f == .vobsub }

    static func engineFormat(_ codec: String) -> SubtitleFormat? {
        switch codec {
        case "PGS": .pgs
        case "VobSub": .vobsub
        default: nil
        }
    }

    /// Which offered server tracks the engine does not show itself. `sameFile`: the server's track numbers
    /// also apply to the engine (MKV), otherwise only matching by language and kind.
    static func selection(_ tracks: [SubtitleTrack], file: String, sameFile: Bool, engine: [TrackSummary]) -> [Choice] {
        let own = engine.filter { $0.kind == "subtitle" && !$0.isServerImages }
        // own image tracks the engine shows; each covers at most one server track
        var freeSpace = own.filter { $0.isPlayable && engineFormat($0.codec) != nil }
        var r: [Choice] = []
        for s in tracks where isImage(s.format) && (s.offered ?? []).contains(.images) {
            if sameFile, let t = own.first(where: { $0.number == UInt64(max(s.track, 0)) }) {
                if t.isPlayable {
                    freeSpace.removeAll { $0.number == t.number }
                    continue
                }
                r.append(Choice(track: s, file: file, replaced: t.number))
                continue
            }
            if let i = freeSpace.firstIndex(where: { engineFormat($0.codec) == s.format && Language.equal($0.language, s.language ?? "und") }) {
                freeSpace.remove(at: i)
                continue
            }
            r.append(Choice(track: s, file: file, replaced: nil))
        }
        return r
    }

    /// `…/api/v2/files/<file>/subtitles/<track>?format=images` on the server of the stream address
    static func schedule(stream: URL, file: String, track: Int) -> URL? {
        guard var k = URLComponents(url: stream, resolvingAgainstBaseURL: false) else { return nil }
        let part = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? file
        // Server before 2.0.0: the stream address is a v1 path, the subtitle path follows it (LegacyV1)
        let v1 = k.path.range(of: "/api/v1/")
        guard let r = k.path.range(of: "/api/v2/") ?? v1 else { return nil }
        var path = "/api/v2/files/\(part)/subtitles/\(track)?format=images"
        if v1 != nil { path = LegacyV1.wirePath(path) }
        let parts = path.split(separator: "?", maxSplits: 1)
        k.path = String(k.path[..<r.lowerBound]) + String(parts[0])
        k.percentEncodedPath = k.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? k.path
        k.percentEncodedQuery = String(parts[1])
        return k.url
    }

    /// Forced server track (images or subtitle file) for automatic selection without a subtitle language (like the
    /// engine's `forcedSubtitle`): a track marked as forced in the audio language, otherwise the first.
    static func forced(_ engine: [TrackSummary], audioSpokenLanguage: String?) -> UInt64? {
        let f = engine.filter { ($0.isServerImages || $0.isServerFile) && $0.isPlayable && $0.detail.contains("forced") }
        guard f.count > 1 else { return f.first?.number }
        return (f.first { Language.equal($0.language, audioSpokenLanguage ?? "") } ?? f.first)?.number
    }
}

struct SubtitleList: Decodable {
    var items: [SubtitleTrack]
}

extension ServerConnection {
    /// `GET /files/{id}/subtitles`; nil on error (old server, no rights): then just without server images
    func subtitleTracks(file: String) async -> [SubtitleTrack]? {
        guard paired, let c = client else { return nil }
        do {
            // 503 file_moving: retry after the server's time (FileMotion.swift)
            let path = "/files/\(Self.pathComponent(file))/subtitles"
            return try await Self.withMotion(method: "subtitles", file: file) {
                try await c.json(SubtitleList.self, "GET", path).items
            }
        } catch {
            LaunchArguments.log("IMAGE_SUBTITLES \(file) list: \(error)")
            return nil
        }
    }
}

extension AppSession {
    /// After opening a version from the server: add image tracks the engine does not show itself as server images
    /// (before the selection by language, so they count there).
    func imageSubtitlesFromServer(file: String, server: ServerConnection, url: URL, header: [String: String], network: URLSession?,
                                 engine: PlaybackEngine, upfront: Task<[SubtitleTrack]?, Never>? = nil,
                                 offer: [Offer.Subtitle]? = nil) async {
        var choice: [ImageSubtitlesFromServer.Choice] = []
        let read = if let upfront { await upfront.value } else { await server.subtitleTracks(file: file) }
        // Subtitle files next to the movie (tracks from 10001) first: they keep the server's numbers
        serverSubtitleFiles(file: file, list: read, offer: offer, url: url, header: header, network: network, engine: engine)
        if let tracks = read?.filter({ !ServerSubtitleFiles.isFile($0) }) {
            choice = ImageSubtitlesFromServer.selection(tracks, file: file, sameFile: true, engine: engine.tracks)
            // Converted DVD without its own subtitles: those of the original
            if tracks.isEmpty, !engine.tracks.contains(where: { $0.kind == "subtitle" }),
               let d = try? await server.file(file), let original = d.derivedFrom,
               let o = await server.subtitleTracks(file: original) {
                choice = ImageSubtitlesFromServer.selection(o, file: original, sameFile: false, engine: engine.tracks)
            }
        }
        guard !choice.isEmpty, !Task.isCancelled else { return }
        let tracks: [PlaybackEngine.ServerSubtitleTrack] = choice.compactMap { w in
            guard let z = ImageSubtitlesFromServer.schedule(stream: url, file: w.file, track: w.track.track) else { return nil }
            return .init(track: w.track.track, format: w.track.format.rawValue, language: w.track.language ?? "und",
                         forced: w.track.forced == true, isDefault: w.track.standard == true, schedule: z, replaces: w.replaced)
        }
        let n = engine.addServerSubtitles(tracks, headers: header, session: network)
        LaunchArguments.log("IMAGE_SUBTITLES \(file): " + zip(choice, n).map { w, n in
            "#\(n) \(w.track.format.rawValue) \(w.track.language ?? "und") from \(w.file) track \(w.track.track)\(w.replaced != nil ? " (replaces own)" : "")"
        }.joined(separator: ", "))
    }
}
