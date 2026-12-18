import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// Recognized subtitles (server from ad55d70, server session 46, converter docs section 11 in the server repo): the converter
// reads an image track (PGS, VobSub) of a file with tesseract and returns WebVTT; the server puts it as
// `<file>.<language>.ocr.vtt` next to the file, where it appears like any subtitle file as a track from 10001
// (SubtitleFiles.swift). The app
// - offers "Recognise subtitles" on the detail page per image track of a file (not of a disc image) (permission
//   `maintain`, `POST /jobs` with `kind recognize_subtitles`, `parameter.track`), shows place, progress, remaining
//   time, errors with code and, if the converter lacks tesseract, what to do;
// - marks recognized tracks by the file name (`ocr`, `ocr-2` …; the server has no field of its own for this) as
//   "recognised" on the detail page, track picker, HUD and control.
// Easy on the Pi: the detail page fetches the list of subtitle files (`GET /files/{id}/subtitles`) only for files
// with an image track and only with `maintain`, once per page and after a finished job.

enum TextRecognition {
    static let imageFormats: Set<SubtitleFormat> = [.pgs, .vobsub]

    /// Disc image or disc folder: the server accepts no job for these (`recognize_subtitles_only_file`)
    static func isDiscImageFile(_ d: File) -> Bool {
        [FileKind.iso, .img, .bdmvFolder, .videoTsFolder].contains(d.kind) || [Container.iso, .img].contains(d.tech.container)
            || d.tech.playlist != nil
    }

    /// Image tracks of the version for which the app offers recognition (no subtitle files, no disc images)
    static func imageTracks(_ d: File) -> [SubtitleTrack] {
        guard !isDiscImageFile(d) else { return [] }
        return (d.tech.subtitles ?? []).filter { imageFormats.contains($0.format) && $0.track < ServerSubtitleFiles.firstTrack }
    }

    /// Subtitle file recognized by the server: `Film (2001).de.ocr.vtt`, `Film.ocr-2.vtt`
    static func isDetected(file: String?) -> Bool {
        guard let d = file?.lowercased() else { return false }
        return d.range(of: #"(^|\.)ocr(-[0-9])?\.vtt$"#, options: .regularExpression) != nil
    }

    /// Recognized tracks of a list (`GET /files/{id}/subtitles`)
    static func recognized(_ list: [SubtitleTrack]) -> [SubtitleTrack] {
        list.filter { ServerSubtitleFiles.isFile($0) && isDetected(file: $0.file) }
    }

    /// Recognized track for this image track: same language (the server does not name the image track, deviation from
    /// the draft)
    static func result(forValue image: SubtitleTrack, in recognized: [SubtitleTrack]) -> SubtitleTrack? {
        let a = image.language ?? "und"
        return recognized.first { e in (e.language ?? "und") == a || LanguageCode.equal(e.language, a) }
    }

    static func track(_ a: Job) -> Int? {
        a.parameter?["track"]?.whole ?? a.parameter?["track"]?.number.map { Int($0) }
    }

    /// Most recent job for this image track: open ones before finished ones
    static func job(_ list: [Job], file: String, track s: Int) -> Job? {
        let matching = list.filter { $0.kind == .recognizeSubtitles && $0.fileId == file && track($0) == s }
        return matching.first { $0.status == .waiting || $0.status == .running } ?? matching.first
    }

    /// No converter supports the kind, and one lacks tesseract (`missing: ["tesseract"]` in the overview)
    static func isTesseractMissing(_ converter: [ConverterStatus]?) -> Bool {
        guard let l = converter, !l.isEmpty else { return false }
        return !l.contains { $0.kinds.contains(.recognizeSubtitles) } && l.contains { ($0.missing ?? []).contains("tesseract") }
    }

    static var tesseractHint: String {
        String(localized: "The server's converter cannot recognise subtitles: tesseract is missing. Next step: install tesseract on the converter's computer (for example “apt install tesseract-ocr tesseract-ocr-eng”). The job waits and then starts by itself.")
    }

    /// "German · VobSub · Track 3"
    static func name(_ s: SubtitleTrack) -> String {
        [LanguageName.text(s.language ?? "und"), s.format == .pgs ? "PGS" : "VobSub", String(localized: "Track \(s.track)")].joined(separator: " · ")
    }

    /// Text below the track: job status or the result
    static func snapshot(_ a: Job?, result: SubtitleTrack?) -> String? {
        if let e = result, a == nil || a?.status == .done {
            return String(localized: "Recognised: available as subtitles “\(LanguageName.text(e.language ?? "und")) (recognised)” (track \(e.track))")
        }
        guard let a, a.status != .canceled else { return nil }
        if a.status == .done { return String(localized: "Recognised; the track appears after the next scan.") }
        return TaskText.snapshot(a)
    }
}

/// Recognized subtitles per file (from `GET /files/{id}/subtitles`), for the detail page
@Observable @MainActor
final class RecognizedStore {
    private(set) var per: [String: [SubtitleTrack]] = [:]
    @ObservationIgnored private var fetched: [String: Date] = [:]

    func recognized(_ file: String) -> [SubtitleTrack] { per[file] ?? [] }

    /// Once per file and minute (page reopened), with `new` immediately (job finished)
    func load(_ file: String, server: ServerConnection, new: Bool = false) async {
        if !new, let g = fetched[file], Date().timeIntervalSince(g) < 60 { return }
        fetched[file] = Date()
        guard let l = await server.subtitleTracks(file: file) else { return }
        per[file] = TextRecognition.recognized(l)
    }
}

extension TaskStore {
    /// POST /jobs with `kind recognize_subtitles` (permission `maintain`). If one is already open for the track, the
    /// server returns it (200, no second one); the card then shows the same one.
    @discardableResult
    func detect(file: String, title: String?, track: Int, language: String?, server: ServerConnection) async throws -> Job {
        var p: [String: JSONValue] = ["track": .whole(track)]
        if let language, !language.isEmpty, language != "und" { p["language"] = .text(language) }
        do {
            return try await create(JobCreation(kind: .recognizeSubtitles, titleId: nil, fileId: file, parameter: p), server: server)
        } catch let f as ControlError where f.status == 403 {
            throw ControlError(f.code, f.message, status: 403, serverMessage: f.serverMessage,
                               display: String(localized: "Recognising subtitles requires the permission pflegen (maintain)."))
        }
    }
}

/// Section in the version: "Recognise subtitles" with status per image track. Identifiers as in get_view:
/// `recognize:<file>:<track>` (button), `recognize_state:<file>:<track>`, `recognize_progress:<file>:<track>`,
/// `recognize_code:<file>:<track>`, `recognize_hint:<file>:<track>` (tesseract missing), `recognize_error:<file>:<track>`.
struct RecognitionSection: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let file: File
    let title: String?
    let focus: FocusState<String?>.Binding
    @State private var isWorking: Int?
    @State private var failure: [Int: String] = [:]

    var body: some View {
        let tracks = TextRecognition.imageTracks(file)
        if !tracks.isEmpty, server.canMaintain == true {
            let cache = ui.jobs
            let recognized = ui.recognized.recognized(file.id)
            ForEach(tracks, id: \.track) { s in
                let a = TextRecognition.job(cache.list, file: file.id, track: s.track)
                let e = TextRecognition.result(forValue: s, in: recognized)
                let open = a.map { $0.status == .waiting || $0.status == .running } ?? false
                VStack(alignment: .leading, spacing: 4) {
                    if !open && e == nil && a?.status != .done {
                        Button {
                            create(s)
                        } label: {
                            Label(a?.status == .failure ? String(localized: "Recognise subtitles again: \(TextRecognition.name(s))")
                                  : String(localized: "Recognise subtitles: \(TextRecognition.name(s))"), systemImage: "text.viewfinder")
                        }
                        .disabled(isWorking != nil)
                        .controllable("recognize:\(file.id):\(s.track)", focus: focus)
                    } else {
                        Label(TextRecognition.name(s), systemImage: "text.viewfinder").foregroundStyle(.secondaryText)
                    }
                    if let t = TextRecognition.snapshot(a, result: e) {
                        Text(t).font(.caption).foregroundStyle(a?.status == .failure ? Color.failure : Color.secondaryText)
                            .identifier("recognize_state:\(file.id):\(s.track)")
                    }
                    if let a, a.status == .running, let f = a.progress {
                        ProgressView(value: min(max(f, 0), 1))
                            .accessibilityLabel(Text("Text recognition progress"))
                            .accessibilityValue(Text(TaskText.percent(f)))
                            .identifier("recognize_progress:\(file.id):\(s.track)")
                    }
                    if let a, a.status == .failure, let c = a.messageCode {
                        Text("Code: \(c)").font(.caption2).foregroundStyle(.secondaryText)
                            .identifier("recognize_code:\(file.id):\(s.track)")
                    }
                    if let a, a.status == .waiting, TextRecognition.isTesseractMissing(ui.converter.overview?.converter) {
                        Text(TextRecognition.tesseractHint).font(.caption).foregroundStyle(Color.warningText)
                            .identifier("recognize_hint:\(file.id):\(s.track)")
                    }
                    if let f = failure[s.track] {
                        Text(f).font(.caption).foregroundStyle(Color.failure).identifier("recognize_error:\(file.id):\(s.track)")
                    }
                }
            }
        }
    }

    private func create(_ s: SubtitleTrack) {
        isWorking = s.track
        Task {
            defer { isWorking = nil }
            do {
                try await ui.jobs.detect(file: file.id, title: title, track: s.track, language: s.language, server: server)
                failure[s.track] = nil
            } catch {
                failure[s.track] = ErrorText.display(error)
            }
        }
    }
}

/// Observes the recognition jobs of a file for the title page (see `runLoop`)
@MainActor
struct RecognitionObserver {
    let file: File
    let server: ServerConnection
    let ui: AppUI

    /// Fetch recognized tracks once; while a job for this file is open, poll every 5 s (overview for
    /// "tesseract missing" at most every 30 s); when one finishes, refetch the subtitle list. The task depends
    /// only on the file: if it depended on the job status, it would cancel its own reloading. It runs at the level of the
    /// title page (`TitleView`), not in the section: on the iPhone that is a row of the List and only appears when
    /// scrolled to, but control (`get_view`) reads the status even without it (completeness run, Engine 30).
    func runLoop() async {
        let cache = ui.jobs
        await ui.recognized.load(file.id, server: server)
        if cache.snapshot == .unknown { await cache.load(server) }
        // If a job finished without this page having seen it open (page closed, or created via control or
        // another device), its track is missing from the cached list (once per minute): then refetch right away instead
        // of showing "appears after the next scan"; once per job (completeness run, Engine 30)
        var caughtUp = Set<String>()
        func catchUp() async {
            let missing = finishedWithoutTrack().filter { !caughtUp.contains($0) }
            guard !missing.isEmpty else { return }
            caughtUp.formUnion(missing)
            await ui.recognized.load(file.id, server: server, new: true)
        }
        await catchUp()
        var open = Set(pendingIDs())
        while !Task.isCancelled {
            // Nothing open: only check locally (button or control creates one), no request
            if open.isEmpty {
                try? await Task.sleep(for: .seconds(1))
                await catchUp()
                open = Set(pendingIDs())
                continue
            }
            if cache.list.contains(where: { open.contains($0.id) && $0.status == .waiting }) {
                await ui.converter.loadOverviewIfStale(server)
            }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await cache.load(server)
            let now = Set(pendingIDs())
            if !open.subtracting(now).isEmpty {
                await ui.recognized.load(file.id, server: server, new: true)
                LaunchArguments.log("RECOGNIZE \(file.id): done \(open.subtracting(now).sorted()), recognized "
                                   + ui.recognized.recognized(file.id).map { "\($0.track) \($0.file ?? "")" }.joined(separator: ", "))
            }
            open = now
        }
    }

    /// Finished recognition jobs of this file whose track the cached list does not know yet
    private func finishedWithoutTrack() -> [String] {
        let detected = ui.recognized.recognized(file.id)
        return TextRecognition.imageTracks(file).compactMap { s in
            guard let a = TextRecognition.job(ui.jobs.list, file: file.id, track: s.track), a.status == .done,
                  TextRecognition.result(forValue: s, in: detected) == nil else { return nil }
            return a.id
        }
    }

    private func pendingIDs() -> [String] {
        ui.jobs.list.filter { $0.kind == .recognizeSubtitles && $0.fileId == file.id && ($0.status == .waiting || $0.status == .running) }
            .map(\.id)
    }
}
