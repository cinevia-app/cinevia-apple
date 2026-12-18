import CineviaEngine
import CineviaControl
import CineviaProtocol
import Foundation

/// Subtitle files next to the movie (`Film (2001).de.srt`, `.en.forced.ass`, `.Deutsch.sdh.vtt`) as separate tracks from
/// 10001 (server from session 40, checkpoint S72). The app does not play an HLS version; for it the server lists the files
/// in `GET /files/{id}/subtitles` (with `file`, language, `forced`, `sdh` from the name) and in the negotiation
/// (`Offer.subtitles`, path `webvtt` or `file`).
///
/// How the app fetches them: as WebVTT (`format=webvtt`) if the track offers it (the server converts SRT and ASS/SSA and
/// re-encodes to UTF-8), otherwise the original (`format=raw`, path `file`) if it is SRT or WebVTT. The engine does not
/// read ASS in the original.
///
/// Easy on the Pi: no separate request on opening (the list comes with that of the image tracks, the offer from the
/// negotiation); the file only once the track is chosen (engine).
enum ServerSubtitleFiles {
    struct Entry: Equatable {
        var track: Int
        var format: String
        var language: String
        var forced: Bool
        var sdh: Bool
        var standard: Bool
        var file: String?
        /// "webvtt" or "roh"
        var fetch: String
        /// Recognized by the server from an image track: field `detected` of the list (server session 64), otherwise by
        /// the name (`….ocr.vtt`, TextRecognition.swift; older servers and the offer do not provide the field)
        var recognizedByServer: Bool?
        var detected: Bool { recognizedByServer == true || TextRecognition.isDetected(file: file) }
    }

    /// First track number of the subtitle files (`SubtitleTrack.file`)
    static let firstTrack = 10_001

    static func isFile(_ s: SubtitleTrack) -> Bool { s.file != nil || s.track >= firstTrack }

    /// Formats the engine reads in the original
    static let originalReadable: Set<String> = ["srt", "webvtt"]

    /// Format from the file name (the offer provides none): `.srt`, `.vtt`, `.ass`, `.ssa`
    static func format(file: String?) -> String? {
        guard let d = file?.lowercased() else { return nil }
        if d.hasSuffix(".srt") { return "srt" }
        if d.hasSuffix(".vtt") { return "webvtt" }
        if d.hasSuffix(".ass") || d.hasSuffix(".ssa") { return "ass" }
        return nil
    }

    /// Tracks from the list (`GET /files/{id}/subtitles`), plus those of the offer that are missing there (list
    /// failed or older than the offer). Order: by track number, like the file names.
    static func selection(list: [SubtitleTrack]?, offer: [Offer.Subtitle]?) -> [Entry] {
        var r: [Entry] = []
        for s in list ?? [] where isFile(s) {
            let a = s.offered ?? []
            let fetch: String
            if a.contains(.webvtt) {
                fetch = "webvtt"
            } else if a.contains(.raw), originalReadable.contains(s.format.rawValue) {
                fetch = "raw"
            } else {
                continue
            }
            r.append(Entry(track: s.track, format: s.format.rawValue, language: s.language ?? "und", forced: s.forced == true,
                             sdh: s.sdh == true, standard: s.standard == true, file: s.file, fetch: fetch,
                             recognizedByServer: s.detected))
        }
        for u in offer ?? [] where (u.file != nil || u.track >= firstTrack) && !r.contains(where: { $0.track == u.track }) {
            let f = format(file: u.file)
            let fetch: String
            switch u.method {
            case .webvtt: fetch = "webvtt"
            // Path file: the original in a format the app has reported (SRT)
            case .file where originalReadable.contains(f ?? "srt"): fetch = "raw"
            default: continue
            }
            r.append(Entry(track: u.track, format: f ?? "srt", language: u.language ?? "und", forced: u.forced == true,
                             sdh: u.sdh == true, standard: false, file: u.file, fetch: fetch))
        }
        return r.sorted { $0.track < $1.track }
    }

    /// `…/api/v2/files/<file>/subtitles/<track>?format=<fetch>` on the server of the stream address
    static func address(stream: URL, file: String, track: Int, fetch: String) -> URL? {
        guard let z = ImageSubtitlesFromServer.schedule(stream: stream, file: file, track: track),
              var k = URLComponents(url: z, resolvingAgainstBaseURL: false) else { return nil }
        let v1 = k.path.contains("/api/v1/")
        k.queryItems = [URLQueryItem(name: v1 ? LegacyV1.wireName("format") : "format", value: v1 ? LegacyV1.wireValue(fetch) : fetch)]
        return k.url
    }
}

extension AppSession {
    /// After opening a version from the server: add subtitle files as tracks (before the image tracks, so they
    /// keep their numbers from 10001, and before the choice by language).
    func serverSubtitleFiles(file: String, list: [SubtitleTrack]?, offer: [Offer.Subtitle]?, url: URL,
                                    header: [String: String], network: URLSession?, engine: PlaybackEngine) {
        let choice = ServerSubtitleFiles.selection(list: list, offer: offer)
        guard !choice.isEmpty, !Task.isCancelled else { return }
        let tracks: [PlaybackEngine.ServerTextTrack] = choice.compactMap { e in
            guard let u = ServerSubtitleFiles.address(stream: url, file: file, track: e.track, fetch: e.fetch) else { return nil }
            return .init(track: e.track, format: e.format, language: e.language, forced: e.forced, sdh: e.sdh,
                         isDefault: e.standard, file: e.file, url: u, recognized: e.detected)
        }
        let n = engine.addServerTextSubtitles(tracks, headers: header, session: network)
        LaunchArguments.log("SUBTITLE_FILES \(file): " + zip(choice, n).map { e, n in
            "#\(n) \(e.format) \(e.language)\(e.forced ? " forced" : "")\(e.sdh ? " SDH" : "")\(e.detected ? " recognized" : "") \(e.fetch) \(e.file ?? "")"
        }.joined(separator: ", "))
    }
}
