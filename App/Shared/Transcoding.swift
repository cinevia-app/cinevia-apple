import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// DVDs on devices without MPEG-2 (Apple TV, iPhone, iPad): the server converts the DVD title to H.264 once
// (job `convert_video`, converter docs section 9 in the server repo) and puts the result as a "converted" version
// next to the disc image. The app puts this version before the original there; on the Mac (VideoToolbox can do MPEG-2)
// too if the original is interlaced (the conversion is progressive), otherwise the original stays first there. If it is
// missing, the detail page shows a card with the "Have it converted" button (permission `maintain`),
// then place in the queue, night window, progress and remaining time, and plays as soon as the version is there.
// The app's job list (Settings > Jobs) and the tools list_jobs, create_job,
// cancel_job read the same store.

/// Versions of a DVD: original (disc image with MPEG-2) and conversion (H.264 from the converter).
enum DVDVersion {
    /// Whether this device plays MPEG-2 (only the Mac, spike 3)
    static var supportsMPEG2: Bool { AppFacade.capabilities.video.contains(.mpeg2) }

    /// DVD disc image with MPEG-2 that the server can convert (only `iso`/`img`, no Blu-ray playlist)
    static func isDVDOriginal(_ d: File) -> Bool {
        guard d.role == .original, d.origin != .converter else { return false }
        return isDVDImage(d.tech, kind: d.kind)
    }

    /// Only by the technical data: MPEG-2 in a disc image without a Blu-ray playlist
    static func isDVDImage(_ t: Tech, kind: FileKind? = nil) -> Bool {
        guard t.video?.codec == .mpeg2 else { return false }
        guard [Container.iso, .img].contains(t.container) || kind == .iso || kind == .img else { return false }
        return t.playlist?.name.lowercased().hasSuffix(".mpls") != true
    }

    /// "umgewandelt" version: from the converter, H.264 (or HEVC), derived from a DVD original of the title. A sample
    /// (`parameter.only_seconds`) does not count: it is much shorter than the original.
    static func isTranscoded(_ d: File, in all: [File]) -> Bool {
        guard d.origin == .converter || d.role == .conversion, let v = d.tech.video?.codec, v == .h264 || v == .hevc,
              let o = d.derivedFrom, let original = all.first(where: { $0.id == o }), isDVDOriginal(original) else { return false }
        if let a = d.tech.duration, let b = original.tech.duration, b > 60, a < b * 0.9 { return false }
        return true
    }

    /// DVD original that has to be converted first on this device (no MPEG-2, no full conversion there)
    static func needsTranscode(_ all: [File], supportsMPEG2: Bool = DVDVersion.supportsMPEG2) -> File? {
        guard !supportsMPEG2 else { return nil }
        return all.first { d in isDVDOriginal(d) && !all.contains { $0.derivedFrom == d.id && isTranscoded($0, in: all) } }
    }

    /// The original of this conversion is interlaced MPEG-2 (or the catalog does not say; DVDs are almost always
    /// encoded that way). Then the progressive conversion comes first on the Mac too (`VersionSelection`, docs/offen.md 0s (1)).
    static func originalInterlaced(_ d: File, in all: [File]) -> Bool {
        guard let o = d.derivedFrom, let v = all.first(where: { $0.id == o })?.tech.video else { return false }
        return v.codec == .mpeg2 && v.interlaced != false
    }

    /// Order for the detail page: the conversion before its original without MPEG-2 and on the Mac with an interlaced
    /// original, otherwise unchanged
    static func order(_ all: [File], supportsMPEG2: Bool = DVDVersion.supportsMPEG2) -> [File] {
        let front = all.filter { isTranscoded($0, in: all) && (!supportsMPEG2 || originalInterlaced($0, in: all)) }
        guard !front.isEmpty else { return all }
        return front + all.filter { a in !front.contains { $0.id == a.id } }
    }
}

/// Texts for jobs (card, job list, get_view, list_jobs)
enum TaskText {
    static func kind(_ a: JobKind) -> String {
        switch a {
        case .convertVideo: String(localized: "Convert DVD", comment: "Job kind convert_video")
        case .convertAudio: String(localized: "Convert audio", comment: "Job kind convert_audio")
        case .smooth: String(localized: "Smooth motion", comment: "Job kind smooth")
        case .conversion: String(localized: "Conversion", comment: "Job kind transcode")
        case .scan: String(localized: "Scan source", comment: "Job kind scan")
        case .import: String(localized: "Import", comment: "Job kind import")
        case .enrichment: String(localized: "Fetch metadata", comment: "Job kind anreicherung")
        case .checksum: String(localized: "Checksum", comment: "Job kind checksum")
        case .recognizeSubtitles: String(localized: "Recognise subtitles", comment: "Job kind recognize_subtitles")
        default: a.rawValue
        }
    }

    static func status(_ s: JobStatus) -> String {
        switch s {
        case .waiting: String(localized: "Waiting", comment: "Job status")
        case .running: String(localized: "Running", comment: "Job status")
        case .done: String(localized: "Done", comment: "Job status")
        case .failure: String(localized: "Error", comment: "Job status")
        case .canceled: String(localized: "Canceled", comment: "Job status")
        default: s.rawValue
        }
    }

    /// Server message in the app's language; the converter's (without code) as delivered
    static func message(_ a: Job) -> String? {
        guard let m = a.message, !m.isEmpty else { return nil }
        return ServerMessage.text(a.messageCode, a.messageValues, otherwise: m)
    }

    /// Message that says more than status and progress (not "Fertig" under Done, not the night window twice)
    static func addition(_ a: Job) -> String? {
        guard let m = message(a), a.status != .failure, a.messageCode != nightWindow else { return nil }
        let empty: Set<String> = [status(a.status), a.status.rawValue, "Fertig", "Abgebrochen", "Abgebrochen."]
        return empty.contains(m) ? nil : m
    }

    /// After an error or cancellation a job can be retried (`POST /jobs/{id}/retry`, permission `maintain`)
    static func isRetryable(_ a: Job) -> Bool { a.status == .failure || a.status == .canceled }

    /// Details for `result_inconsistent` (the converter's self-check, `message_values.einzelheiten`): one line per finding
    /// "Seam 3 · Audio 1 · at 12:34 · Gap 0.12 s (expected 0)". Without details, the findings as text.
    static func detailItems(_ a: Job, atMost: Int = 8) -> [String] {
        guard a.messageCode == "result_inconsistent", let w = a.messageValues else { return [] }
        let list = w["details"]?.list ?? []
        var lines = list.prefix(atMost).map(detail)
        if lines.isEmpty { lines = (w["findings"]?.list ?? []).compactMap(\.text).prefix(atMost).map { $0 } }
        let total = max(list.count, w["count"]?.whole ?? 0)
        if total > lines.count, !lines.isEmpty { lines.append(String(localized: "and \(total - lines.count) more")) }
        return lines
    }

    static func detail(_ e: JSONValue) -> String {
        var parts: [String] = []
        if let f = e["seam"]?.whole { parts.append(String(localized: "Seam \(f)")) }
        if let s = e["track"]?.text { parts.append(track(s)) }
        let number: (JSONValue?) -> Double? = { v in v?.number ?? v?.whole.map(Double.init) }
        if let z = number(e["time"]) { parts.append(String(localized: "at \(TimeFormat.text(z))")) }
        let kind = e["kind"]?.text
        var was = findingKind(kind) ?? e["text"]?.text ?? "?"
        let w = number(e["value"]), expected = number(e["expected"])
        let short: (Double) -> String = { $0.formatted(.number.precision(.fractionLength(0...2))) }
        switch kind {
        case "duration":
            if let w, let expected { was = String(localized: "Duration \(TimeFormat.text(w)) instead of \(TimeFormat.text(expected))") }
        case "images":
            if let w, let expected { was = String(localized: "\(Int(w)) frames instead of \(Int(expected))") }
        case "gap", "too_close":
            if let w { was += " " + String(localized: "\(short(w)) s") }
        default:
            if let w { was += " " + short(w) }
            if let expected { was += " " + String(localized: "(expected \(short(expected)))") }
        }
        parts.append(was)
        return parts.joined(separator: " · ")
    }

    /// Kind of a self-check finding (openapi `message_values`)
    static func findingKind(_ kind: String?) -> String? {
        switch kind {
        case "duration": String(localized: "Duration differs", comment: "Self-check finding")
        case "images": String(localized: "Frame count differs", comment: "Self-check finding")
        case "gap": String(localized: "Gap", comment: "Self-check finding")
        case "too_close": String(localized: "Timestamps too close", comment: "Self-check finding")
        case "duplicate": String(localized: "Duplicate timestamp", comment: "Self-check finding")
        case "decode": String(localized: "Cannot be decoded", comment: "Self-check finding")
        case "no_image": String(localized: "No picture", comment: "Self-check finding")
        default: nil
        }
    }

    /// The converter's track names ("video", "audio N"; converters before protocol v2 wrote German ones) in the
    /// app's language
    static func track(_ s: String) -> String {
        if s == "video" || s == "Bild" { return String(localized: "Picture", comment: "Track of a finding") } // language-check: german-data
        for prefix in ["audio ", "Ton "] where s.hasPrefix(prefix) {
            if let n = Int(s.dropFirst(prefix.count)) { return String(localized: "Audio \(n)", comment: "Track of a finding") }
        }
        return s
    }

    static func space(_ n: Int) -> String { String(localized: "Position \(n) in the queue") }

    static func remainingTime(_ s: Int) -> String { String(localized: "about \(TimeFormat.duration(Double(s))) left") }

    static func percent(_ f: Double) -> String { (min(max(f, 0), 1)).formatted(.percent.precision(.fractionLength(0))) }

    static var nightWindow: String { "waiting_on_night_window" }

    /// Status in one line: "Position 2 in the queue", "Waiting for the night window (23:00 to 06:30)",
    /// "12 %, about 32 min left", "Done", "Error: …"
    static func snapshot(_ a: Job) -> String {
        switch a.status {
        case .waiting:
            var t = a.space.map(space) ?? status(.waiting)
            if a.messageCode == nightWindow, let m = message(a) { t += " · " + m }
            return t
        case .running:
            var parts = [a.progress.map(percent) ?? status(.running)]
            if let r = a.remainingTime { parts.append(remainingTime(r)) }
            return parts.joined(separator: ", ")
        case .failure:
            // Self-check with details: the findings are listed below, one per line (the converter's texts are German)
            if a.messageCode == "result_inconsistent", let n = a.messageValues?["count"]?.whole, !detailItems(a).isEmpty {
                return String(localized: "Error: the self-check of the result found \(n) problems")
            }
            return message(a).map { String(localized: "Error: \($0)") } ?? status(.failure)
        default:
            return status(a.status)
        }
    }
}

/// The server's jobs (GET /jobs), for the card and the job list. Polls while someone is watching:
/// every 5 s when a job is waiting or running, otherwise every 30 s.
@Observable @MainActor
final class TaskStore {
    enum Status: String { case unknown, present, not_supported, no_access, failure }
    private(set) var list: [Job] = []
    private(set) var snapshot: Status = .unknown
    private(set) var message: String?
    private(set) var loaded = 0
    /// Title names for the list (GET /titles/{id}, once per title)
    private(set) var names: [String: String] = [:]
    /// Jobs this device created (only those it may cancel)
    private(set) var own: [String]
    /// Titles that should play right after converting (card pressed or play attempt)
    var playAfterTranscoding: Set<String> = []
    /// Finished conversions whose version the server does not deliver after reloading (for example deleted to convert
    /// again). They no longer count for the card, so that "Have it converted" works again.
    private(set) var withoutResult: Set<String> = []
    @ObservationIgnored private var observer = 0
    /// DVDs without a conversion and without an open job (`GET /title?conversion=possible`, server session 17); loaded
    /// only on devices without MPEG-2. `pendingTranscodeCount` from `total` (otherwise the loaded ones), nil = unknown.
    private(set) var pendingTranscodes: [TitleSummary] = []
    private(set) var pendingTranscodeCount: Int?
    /// Result or error of the last batch per season ("<series>/<season>"), for the series view and get_view
    var batchText: [String: String] = [:]
    /// Season whose batch is currently being created
    var runningBatch: String?
    static let pendingTranscodePageSize = 100
    static let ownEntriesKey = "app.own_jobs"

    init() {
        own = []
    }

    /// Own jobs per server (`app.eigene_auftraege.<server_id>`; job IDs collide between servers)
    @ObservationIgnored private var ownFor: String?
    private var ownKey: String { Self.ownEntriesKey + "." + (ownFor ?? ServerKey.active ?? "") }

    /// On load: fetch own jobs of the configured server (different ones after a switch)
    private func loadOwn(_ server: ServerConnection) {
        let k = server.key
        guard k != ownFor else { return }
        ownFor = k
        own = k.flatMap { UserDefaults.standard.stringArray(forKey: Self.ownEntriesKey + "." + $0) } ?? []
    }

    var open: Bool { list.contains { $0.status == .waiting || $0.status == .running } }

    func isOwn(_ a: Job) -> Bool { own.contains(a.id) }

    /// Most recent `convert_video` for the title (without samples and without finished ones lacking a result): open
    /// ones before finished ones
    func conversion(title: String) -> Job? {
        let matching = list.filter { $0.kind == .convertVideo && $0.titleId == title && $0.parameter?["only_seconds"] == nil
            && !($0.status == .done && withoutResult.contains($0.id)) }
        return matching.first { $0.status == .waiting || $0.status == .running } ?? matching.first
    }

    /// Finished conversion of the title whose version is missing (for the hint on the card)
    func withoutResult(title: String) -> Job? {
        list.first { $0.kind == .convertVideo && $0.titleId == title && withoutResult.contains($0.id) }
    }

    func resultMissing(_ a: Job) { withoutResult.insert(a.id) }

    /// Jobs this device created via a batch or "all DVDs" (cancel in the list)
    func rememberOwn(_ ids: [String]) {
        let new = ids.filter { !own.contains($0) }
        guard !new.isEmpty else { return }
        own = Array((new + own).prefix(1000))
        UserDefaults.standard.set(own, forKey: ownKey)
    }

    func load(_ server: ServerConnection) async {
        loadOwn(server)
        guard server.paired, let c = server.client else { return }
        do {
            let l = try await c.json(Listing<Job>.self, "GET", "/jobs", query: [URLQueryItem(name: "limit", value: "100")])
            // Preview image finished: the title's tile refetches its image (poster fallback, server session 22)
            let before = Dictionary(list.map { ($0.id, $0.status) }) { a, _ in a }
            for a in l.items where a.kind == .thumbnail && a.status == .done && before[a.id].map({ $0 != .done }) ?? (loaded > 0) {
                if let t = a.titleId { PosterCache.current?.renew(t) }
            }
            list = l.items
            snapshot = .present
            message = nil
        } catch let f as ControlError where f.status == 404 {
            snapshot = .not_supported
            message = nil
        } catch let f as ControlError where f.status == 403 {
            snapshot = .no_access
            message = ErrorText.display(f)
        } catch {
            snapshot = .failure
            message = ErrorText.display(error)
        }
        loaded += 1
        await loadNames(server)
    }

    private func loadNames(_ server: ServerConnection) async {
        for id in Set(list.compactMap(\.titleId)) where names[id] == nil {
            names[id] = (try? await server.title(id)).map(TitleView.heading) ?? id
        }
    }

    /// Polls until the task ends (card or list disappears); several observers share one loop
    func observe(_ server: ServerConnection, afterEach: (() async -> Void)? = nil) async {
        observer += 1
        defer { observer -= 1 }
        while !Task.isCancelled {
            await load(server)
            await afterEach?()
            try? await Task.sleep(for: .seconds(open ? 5 : 30))
        }
    }

    /// POST /jobs (permission `maintain`). Never with `only_seconds`: that would only be a sample.
    @discardableResult
    func create(_ creation: JobCreation, server: ServerConnection) async throws -> Job {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.", status: 409) }
        var creation = creation
        creation.parameter?["only_seconds"] = nil
        if creation.parameter?.isEmpty == true { creation.parameter = nil }
        do {
            let a = try await c.json(Job.self, "POST", "/jobs", body: creation)
            if !own.contains(a.id) {
                own = Array(([a.id] + own).prefix(200))
                UserDefaults.standard.set(own, forKey: ownKey)
            }
            list.removeAll { $0.id == a.id }
            list.insert(a, at: 0)
            print("JOB created \(a.id) \(a.kind.rawValue) \(a.titleId ?? "-") \(a.fileId ?? "-") \(a.status.rawValue)")
            return a
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "maintain")
            throw ControlError("no_access", "This access lacks the permission pflegen (\(f.message)).", status: 403, serverMessage: f.serverMessage,
                               display: String(localized: "Converting requires the permission maintain."))
        }
    }

    /// GET /titles?conversion=possible: one page for the list, the count from `total`. Servers without the filter
    /// return entries without `conversion`; those drop out here (then the list stays empty instead of wrong).
    func loadTranscodeCandidates(_ server: ServerConnection, supportsMPEG2: Bool = DVDVersion.supportsMPEG2) async {
        guard !supportsMPEG2, server.paired, let c = server.client else {
            pendingTranscodes = []
            pendingTranscodeCount = nil
            return
        }
        do {
            let e = try await c.json(SearchResult.self, "GET", "/titles", query: [
                URLQueryItem(name: "conversion", value: ConversionStatus.possible.rawValue),
                URLQueryItem(name: "limit", value: String(Self.pendingTranscodePageSize)), ServerConnection.languageParameter])
            let matching = e.items.filter { $0.conversion == .possible }
            pendingTranscodes = matching
            pendingTranscodeCount = matching.count < e.items.count ? matching.count : (e.total ?? matching.count)
        } catch {
            pendingTranscodes = []
            pendingTranscodeCount = nil
        }
    }

    /// POST /jobs/batch (permission `maintain`, server session 16): one `convert_video` job per episode of a season
    /// or per title. Newly created jobs count as own (cancel in the list); already open ones do not.
    @discardableResult
    func batch(_ s: JobBatch, server: ServerConnection) async throws -> BatchResult {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.", status: 409) }
        var s = s
        s.parameter?["only_seconds"] = nil
        if s.parameter?.isEmpty == true { s.parameter = nil }
        let known = Set(list.map(\.id))
        do {
            let e = try await c.json(BatchResult.self, "POST", "/jobs/batch", body: s)
            let newOnes = e.items.filter { !known.contains($0.id) }.suffix(max(e.new, 0))
            if !newOnes.isEmpty {
                own = Array((newOnes.map(\.id).filter { !own.contains($0) } + own).prefix(500))
                UserDefaults.standard.set(own, forKey: ownKey)
            }
            for a in e.items.reversed() {
                list.removeAll { $0.id == a.id }
                list.insert(a, at: 0)
            }
            print("JOB batch \(s.seriesId ?? "-") \(s.season.map(String.init) ?? "-") \(s.titleIds?.count ?? 0): new \(e.new), "
                  + "\(e.items.count) entries, \(e.rejected.count) rejected")
            return e
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "maintain")
            throw ControlError("no_access", "This access lacks the permission pflegen (\(f.message)).", status: 403, serverMessage: f.serverMessage,
                               display: String(localized: "Converting requires the permission maintain."))
        }
    }

    /// "3 jobs created, 2 were already queued, 1 not possible"
    static func batchText(_ e: BatchResult) -> String {
        var t = [String(localized: "\(e.new) jobs created")]
        let already = e.items.count - e.new
        if already > 0 { t.append(String(localized: "\(already) were already queued")) }
        if !e.rejected.isEmpty { t.append(String(localized: "\(e.rejected.count) not possible")) }
        return t.joined(separator: ", ")
    }

    /// For auftraege_anlegen
    func structure(_ e: BatchResult) -> JSONValue {
        ["new": .whole(e.new), "text": .text(Self.batchText(e)), "items": .list(e.items.map(structure)),
         "rejected": .list(e.rejected.map { a in
             var o: [String: JSONValue] = ["title_id": .text(a.titleId), "reason": .text(a.reason)]
             if let c = a.reasonCode { o["reason_code"] = .text(c) }
             return .object(o)
         })]
    }

    /// DELETE /jobs/{id}: only own ones, only waiting or running ones
    func cancel(_ id: String, server: ServerConnection) async throws {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.", status: 409) }
        guard own.contains(id) else {
            throw ControlError("not_own", "\(id) was not created by this device; only own jobs can be canceled.", status: 403)
        }
        if let a = list.first(where: { $0.id == id }), a.status != .waiting, a.status != .running {
            throw ControlError("already_finished", "\(id) is already \(a.status.rawValue).", status: 409)
        }
        do {
            _ = try await c.sendMessage("DELETE", "/jobs/\(ServerConnection.pathComponent(id))")
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "maintain")
            throw ControlError("no_access", "This access lacks the permission pflegen (\(f.message)).", status: 403)
        }
        print("JOB canceled \(id)")
        await load(server)
    }

    /// POST /jobs/{id}/retry (permission `maintain`, server session 14): create again after an error or
    /// cancellation; the new one counts as own (cancel). If an identical one is already open, that one is returned (200).
    @discardableResult
    func retry(_ id: String, server: ServerConnection) async throws -> Job {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.", status: 409) }
        if let a = list.first(where: { $0.id == id }), !TaskText.isRetryable(a) {
            throw ControlError("job_not_retryable", "\(id) is \(a.status.rawValue); retrying only works after error or abgebrochen.",
                               status: 409, display: String(localized: "Only failed or cancelled jobs can be retried."))
        }
        let new: Job
        do {
            new = try await c.json(Job.self, "POST", "/jobs/\(ServerConnection.pathComponent(id))/retry")
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "maintain")
            throw ControlError("no_access", "This access lacks the permission pflegen (\(f.message)).", status: 403, serverMessage: f.serverMessage,
                               display: String(localized: "Retrying requires the permission maintain."))
        } catch let f as ControlError where f.status == 404 && f.serverMessage?.code == "path_unknown" {
            throw ControlError("not_supported", "The server does not support POST /jobs/{id}/retry.", status: 404)
        }
        if !own.contains(new.id) {
            own = Array(([new.id] + own).prefix(1000))
            UserDefaults.standard.set(own, forKey: ownKey)
        }
        print("JOB retried \(id) -> \(new.id) \(new.status.rawValue)")
        await load(server)
        return new
    }

    /// For list_jobs and get_view
    func structure(_ a: Job) -> JSONValue {
        var o: [String: JSONValue] = ["job_id": .text(a.id), "kind": .text(a.kind.rawValue), "kind_text": .text(TaskText.kind(a.kind)),
                                     "status": .text(a.status.rawValue), "snapshot": .text(TaskText.snapshot(a)), "own": .bool(isOwn(a))]
        if let t = a.titleId { o["title_id"] = .text(t); o["title"] = .text(names[t] ?? t) }
        if let d = a.fileId { o["file_id"] = .text(d) }
        if let f = a.progress { o["progress"] = .number(f) }
        if let p = a.space { o["space"] = .whole(p) }
        if let r = a.remainingTime { o["remaining_time"] = .whole(r) }
        if let m = TaskText.message(a) { o["message"] = .text(m) }
        if let c = a.messageCode { o["message_code"] = .text(c) }
        let detailLines = TaskText.detailItems(a, atMost: 50)
        if !detailLines.isEmpty { o["details"] = .list(detailLines.map { .text($0) }) }
        o["retryable"] = .bool(TaskText.isRetryable(a))
        if let e = a.resultFileId { o["result_file_id"] = .text(e) }
        if a.parameter?["only_seconds"] != nil { o["probe"] = .bool(true) }
        // recognize_subtitles: which image track, in which language
        if a.kind == .recognizeSubtitles {
            if let n = TextRecognition.track(a) { o["track"] = .whole(n) }
            if let sp = a.parameter?["language"]?.text { o["language"] = .text(sp) }
        }
        return .object(o)
    }
}

/// Card on the detail page: "This DVD needs to be converted once for this device". Without a job the button
/// (with `maintain`) or the hint for the administrator; with a job place, night window, progress and remaining time. When
/// the job is finished, it reloads the title and plays the new version if that was requested.
struct TranscodeCard: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @Environment(AppSession.self) private var session
    let snapshot: TitleState
    let dvd: File
    let focus: FocusState<String?>.Binding
    let onPlay: (File) -> Void
    @State private var isWorking = false
    @State private var failure: String?

    var body: some View {
        let cache = ui.jobs
        let a = cache.conversion(title: snapshot.id)
        let open = a.map { $0.status == .waiting || $0.status == .running } ?? false
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("This DVD needs to be converted once for this device")
                    .font(.headline)
                Text("This device cannot play MPEG-2. The server converts the movie to H.264 once; after that it plays here.")
                    .font(.callout).foregroundStyle(.secondaryText)
            }
            .accessibilityElement(children: .combine)
            .identifier("convert")
            if let a, a.status != .canceled {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: Self.symbol(a.status)).accessibilityHidden(true)
                    Text(TaskText.snapshot(a))
                }
                .foregroundStyle(a.status == .failure ? Color.failure : Color.primary)
                .accessibilityElement(children: .combine)
                .identifier("transcode_state")
                if a.status == .running, let f = a.progress {
                    ProgressView(value: min(max(f, 0), 1))
                        .accessibilityLabel(Text("Conversion progress"))
                        .accessibilityValue(Text(TaskText.percent(f)))
                        .identifier("transcode_progress")
                }
                if a.status == .waiting, let m = TaskText.addition(a) {
                    Text(m).font(.caption).foregroundStyle(.secondaryText).identifier("transcode_message")
                }
                if open, cache.playAfterTranscoding.contains(snapshot.id) {
                    Text("Plays automatically as soon as the version is ready.").font(.caption).foregroundStyle(.secondaryText)
                        .identifier("transcode_playing_next")
                }
            }
            if a == nil, let old = cache.withoutResult(title: snapshot.id) {
                Text("Conversion \(old.id) is finished, but its version is missing on the server. Please convert again.")
                    .font(.caption).foregroundStyle(.secondaryText).identifier("transcode_result_missing")
            }
            if !open && a?.status != .done {
                switch server.canMaintain {
                case true?:
                    // The label may wrap (audit: cut off with large text)
                    Button { create() } label: {
                        Text(a?.status == .failure ? String(localized: "Try Again") : String(localized: "Convert"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                        .disabled(isWorking)
                        .controllable("transcode_create", focus: focus)
                case false?:
                    Text("Converting requires the permission maintain. Ask the server administrator to start the conversion.")
                        .font(.callout).foregroundStyle(.secondaryText).identifier("transcode_hint")
                case nil:
                    Text("Checking permissions …").font(.caption).foregroundStyle(.secondaryText)
                }
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(Color.failure).identifier("transcode_error") }
        }
        .task(id: snapshot.id) {
            await cache.observe(server) { await afterLoad() }
        }
    }

    static func symbol(_ s: JobStatus) -> String {
        switch s {
        case .waiting: "hourglass"
        case .running: "gearshape.2"
        case .done: "checkmark.circle"
        case .failure: "exclamationmark.triangle"
        default: "xmark.circle"
        }
    }

    private func create() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await Transcoding.create(title: snapshot.id, file: dvd.id, cache: ui.jobs, server: server)
                failure = nil
            } catch {
                failure = ErrorText.display(error)
            }
        }
    }

    /// After every query: if the job is finished, refetch the title; if the version is there and playing was requested
    /// (and nothing else is playing), play it
    private func afterLoad() async {
        guard let a = ui.jobs.conversion(title: snapshot.id), a.status == .done else { return }
        await snapshot.reload(server)
        let all = snapshot.title?.variants ?? []
        guard DVDVersion.needsTranscode(all) == nil, let new = all.first(where: { DVDVersion.isTranscoded($0, in: all) }) else {
            // Finished, but no version (on the Pi: dat-995 deleted, job-2 stayed finished): allow creating it again
            print("JOB done \(snapshot.id): \(a.id) without version (\(a.resultFileId ?? "-"))")
            ui.jobs.resultMissing(a)
            return
        }
            print("JOB done \(snapshot.id): version \(new.id) available")
        if ui.jobs.playAfterTranscoding.remove(snapshot.id) != nil, !session.playing { onPlay(new) }
    }
}

@MainActor
enum Transcoding {
    /// Create the job for the DVD (card, navigate activate transcode_create, create_job); afterwards
    /// the card plays the new version as soon as it is there
    @discardableResult
    static func create(title: String, file: String?, cache: TaskStore, server: ServerConnection) async throws -> Job {
        let a = try await cache.create(JobCreation(kind: .convertVideo, titleId: file == nil ? title : nil, fileId: file),
                                        server: server)
        cache.playAfterTranscoding.insert(title)
        return a
    }
}
