import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// Settings ▸ Server Status (task Engine 12, item 2): version and load of the server (`GET /server` with `last`),
// daily backup (set `backup_daily` with permission `manage`, `last_backup`), sources with file count,
// reachability and orphaned sidecars (`GET /sources`, `GET /sources/{id}`). Cleaning up first shows only the preview
// (`POST /sources/{id}/cleanup?probe=1`); executing only after confirmation and only with permission `maintain` (moves
// sidecars to `.orphaned/`, deletes nothing).

/// Server load as a traffic light: calm, busy, overloaded
enum LoadTrafficLight: String {
    case quiet, loaded, overloaded, unknown

    /// Overloaded like `ServerLoadWatchdog.assess` (iowait from 40 %, load per core from 2, catalog from 3 s), busy from
    /// half of that
    static func assess(_ l: Last?) -> (LoadTrafficLight, String?) {
        guard let l else { return (.unknown, nil) }
        if let g = ServerLoadWatchdog.assess(l) { return (.overloaded, g) }
        if let io = l.iowaitPercent, io >= 20 { return (.loaded, String(format: "iowait %.0f %%", io)) }
        if let la = l.loadavg?.first, let k = l.cores, k > 0, la / Double(k) >= 1 {
            return (.loaded, String(format: "Load %.1f on %d cores", la, k))
        }
        if let ms = l.catalogMs, ms >= 1500 { return (.loaded, "Catalog \(ms) ms") }
        return (.quiet, nil)
    }

    var text: String {
        switch self {
        case .quiet: String(localized: "Calm")
        case .loaded: String(localized: "Busy")
        case .overloaded: String(localized: "Overloaded")
        case .unknown: String(localized: "Unknown")
        }
    }

    var color: Color {
        switch self {
        case .quiet: .success
        case .loaded: .warningText
        case .overloaded: .failure
        case .unknown: .secondaryText
        }
    }
}

@Observable @MainActor
final class ServerPageStore {
    enum Status: String { case unknown, present, failure, not_supported, no_access }

    /// Page open (Settings ▸ Server Status)
    var open = false
    private(set) var info: ServerDetails?
    /// Newer operations this server supports (ServerCapabilities.swift): the page offers only those
    private(set) var capabilities: ServerCapabilities = .unknown
    /// `GET /health` (server from 0.2.0): `reasons` if the server is limited (space, crash, converter without
    /// ffmpeg); nil for older servers or while not read
    private(set) var health: Health?
    private(set) var snapshot: Status = .unknown
    private(set) var message: String?
    private(set) var queried: Date?
    private(set) var sources: [Source] = []
    private(set) var sourcesState: Status = .unknown
    private(set) var sourcesMessage: String?
    /// `GET /sources/{id}` with `orphaned_sidecars`, per source
    private(set) var single: [String: Source] = [:]
    /// Cleanup preview per source (`?probe=1`) or result after executing
    private(set) var cleanup: [String: Cleanup] = [:]
    private(set) var cleanupNotice: [String: String] = [:]
    private(set) var isWorking: String?
    /// Backup message (server message `time_format`, missing permission)
    private(set) var backupMessage: String?
    /// Files per source (`GET /sources/{id}/content`, permission `manage`), only for expanded sources
    private(set) var content: [String: Content] = [:]
    /// Sources whose links are expanded (`Source.links`, server from 1d90169; from `GET /sources`, no request)
    private(set) var openLinks: Set<String> = []
    /// Scan per source (`POST /sources/{id}/scan`, permission `maintain`): the job until it is finished, and afterwards
    private(set) var scan: [String: Job] = [:]
    /// "with checksums" per source (as in the web admin): the next scan then computes SHA-256 for the files without a
    /// checksum (`ScanRequest.checksums`); applies only in this view, not stored
    var withChecksums: [String: Bool] = [:]
    /// Cancel running or failed (DELETE /jobs/{id})
    private(set) var cancel: [String: Bool] = [:]
    private(set) var scanMessages: [String: String] = [:]
    private var scanTrackers: [String: Task<Void, Never>] = [:]
    /// Server self-update (`GET /update`, permission `manage`; ServerUpdate.swift)
    var update: Update?
    var updateStatus: Status = .unknown
    var updateNotice: String?
    var updateInProgress = false
    /// Unreachable during the restart (since when), so that the page shows "restarting" instead of an error
    var updateRestartSince: Date?
    /// The server refused or ended the installation because playback is still running (`409 stream_running`,
    /// `reason: stream_running`): the page asks whether to install anyway (`despite_stream`)
    var updateStreamConfirmation = false
    @ObservationIgnored var updateTracking: Task<Void, Never>?

    func empty() {
        info = nil; health = nil; snapshot = .unknown; message = nil; queried = nil; capabilities = .unknown
        findings = [:]; createNotice = nil
        sources = []; sourcesState = .unknown; sourcesMessage = nil; single = [:]; cleanup = [:]; cleanupNotice = [:]
        backupMessage = nil
        content = [:]; scan = [:]; scanMessages = [:]; openLinks = []
        for t in scanTrackers.values { t.cancel() }
        scanTrackers = [:]
        update = nil; updateStatus = .unknown; updateNotice = nil; updateInProgress = false
        updateRestartSince = nil
        updateStreamConfirmation = false
        updateTracking?.cancel(); updateTracking = nil
    }

    /// Everything for the page: server, sources (one request each, plus the orphaned sidecars per source), settings
    func load(_ server: ServerConnection, converter: TranscoderStore) async {
        await loadServer(server)
        await loadHealth(server)
        // Converter without ffmpeg: the overview names it (jobs overview, converters)
        if reasons.contains(.converterWithoutTool) { await converter.loadOverview(server) }
        await loadUpdate(server)
        await loadSources(server)
        if server.canManage != false { await converter.loadSettings(server) }
    }

    func loadServer(_ server: ServerConnection) async {
        guard let c = server.client else { return }
        do {
            let raw = try await c.sendMessage("GET", "/server").data
            let a = try JSONDecoder().decode(ServerDetails.self, from: raw)
            info = a
            rememberCapabilities(ServerCapabilities(a, capabilities: ServerCapabilities.field(raw)))
            snapshot = .present
            // ID for the per-server keys (entries from before server choice then move over)
            if let e = server.entered {
                server.rememberServerInfo(a, address: e.address)
                if let k = server.key { ConnectionWatchdog.rememberCapability(a, key: k) }
            }
            message = nil
            queried = Date()
        } catch {
            if info == nil { snapshot = .failure }
            message = ErrorText.display(error)
        }
    }

    /// New self-description: what was learned from a 404 stays as long as the server keeps no list (if it names the
    /// operation in its list, the list applies)
    private func rememberCapabilities(_ new: ServerCapabilities) {
        var f = new
        if f.origin != .list { for o in capabilities.learned { f.notAvailable(o) } }
        if f != capabilities { capabilities = f }
    }

    /// An offered operation answered with 404: hide it for this server (no error message)
    func notAvailable(_ o: ServerCapabilities.Operation) { capabilities.notAvailable(o) }

    /// `GET /health` for the reasons (server sessions 31, 33). Errors and 404 (older servers) keep the last state;
    /// the page then shows no notice.
    func loadHealth(_ server: ServerConnection) async {
        guard let c = server.client else { return }
        if let g = try? await c.json(Health.self, "GET", "/health") { health = g }
    }

    /// Reasons from `GET /health`, empty for `ok`
    var reasons: [HealthReason] { health?.reasons ?? [] }

    func loadSources(_ server: ServerConnection) async {
        guard server.paired, let c = server.client else { return }
        struct Listing: Decodable { var items: [Source] }
        do {
            sources = try await c.json(Listing.self, "GET", "/sources").items
            sourcesState = .present
            sourcesMessage = nil
        } catch let f as ControlError where f.status == 404 {
            sourcesState = .not_supported
            return
        } catch {
            if sources.isEmpty { sourcesState = .failure }
            sourcesMessage = ErrorText.display(error)
            return
        }
        // Orphaned sidecars per source (at most 20 sources, one after another: rate limit)
        for q in sources.prefix(20) {
            if let e = try? await c.json(Source.self, "GET", "/sources/\(ServerConnection.pathComponent(q.id))") { single[q.id] = e }
        }
    }

    func orphaned(_ id: String) -> [OrphanedSidecar]? { single[id]?.orphanedSidecars }

    /// Files the server may not read (`Source.not_readable`, server session 65, from `GET /sources`); nil for 0 or
    /// without the field (earlier servers)
    static func unreadable(_ l: ServerPageStore, _ q: Source) -> Int? {
        let n = q.unreadable ?? l.single[q.id]?.unreadable ?? 0
        return n > 0 ? n : nil
    }

    /// Count and a short note on permissions (server operating guide, "Permissions of sources")
    static func unreadableText(_ n: Int) -> String {
        String(localized: "\(n) files cannot be read by the server: the service needs read access to every file (operating guide, “Permissions of sources”).")
    }

    /// Preview: what cleaning up would do (`?probe=1`, permission `maintain`), changes nothing
    func preview(_ id: String, _ server: ServerConnection) async throws -> Cleanup {
        try await cleanup(id, probe: true, server)
    }

    /// Execute: only after confirmation in the UI and with permission `maintain`
    func run(_ id: String, _ server: ServerConnection) async throws -> Cleanup {
        let a = try await cleanup(id, probe: false, server)
        await loadSources(server)
        return a
    }

    private func cleanup(_ id: String, probe: Bool, _ server: ServerConnection) async throws -> Cleanup {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.", status: 409) }
        isWorking = id
        defer { isWorking = nil }
        do {
            let path = "/sources/\(ServerConnection.pathComponent(id))/cleanup"
            let a = try await c.json(Cleanup.self, "POST", path, query: probe ? [URLQueryItem(name: "probe", value: "1")] : [])
            cleanup[id] = a
            cleanupNotice[id] = nil
            return a
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "maintain")
            let g = ControlError("no_access", "Cleaning up requires the permission pflegen (\(f.message)).", status: 403, serverMessage: f.serverMessage,
                                 display: String(localized: "Cleaning up requires the maintain permission."))
            cleanupNotice[id] = ErrorText.display(g)
            throw g
        } catch {
            cleanupNotice[id] = ErrorText.display(error)
            throw error
        }
    }

    // MARK: Files of the source (like "Contents" in the web admin)

    enum ContentFilter: String, CaseIterable, Sendable {
        case all, no_sidecar, orphaned, video, discImage

        var query: [URLQueryItem] {
            switch self {
            case .all: []
            case .no_sidecar: [URLQueryItem(name: "sidecar", value: "missing")]
            case .orphaned: [URLQueryItem(name: "sidecar", value: "orphaned")]
            case .video: [URLQueryItem(name: "media_kind", value: "video")]
            case .discImage: [URLQueryItem(name: "media_kind", value: "disc_image")]
            }
        }

        var text: String {
            switch self {
            case .all: String(localized: "All files")
            case .no_sidecar: String(localized: "Without sidecar")
            case .orphaned: String(localized: "Orphaned sidecars")
            case .video: String(localized: "Videos")
            case .discImage: String(localized: "Disc images")
            }
        }

        var next: ContentFilter {
            let a = Self.allCases
            return a[(a.firstIndex(of: self)! + 1) % a.count]
        }
    }

    struct Content: Sendable {
        var filter: ContentFilter = .all
        var items: [SourceItem] = []
        var next: String?
        var loading = false
        var loaded = false
        var message: String?
    }

    static let contentPageSize = 50

    /// Load the file list: fresh (with filter) or the next page ("More")
    func loadContent(_ id: String, filter: ContentFilter? = nil, more: Bool = false, _ server: ServerConnection) async {
        guard server.paired, let c = server.client else { return }
        var i = content[id] ?? Content()
        if let filter, filter != i.filter { i = Content(filter: filter) }
        if more, i.next == nil { return }
        if !more { i.next = nil }
        i.loading = true
        content[id] = i
        var query = i.filter.query + [URLQueryItem(name: "limit", value: String(Self.contentPageSize))]
        if more, let w = i.next { query.append(URLQueryItem(name: "after", value: w)) }
        do {
            let l = try await c.json(SourceContent.self, "GET", "/sources/\(ServerConnection.pathComponent(id))/content", query: query)
            // Filter changed in the meantime: drop this answer
            guard content[id]?.filter == i.filter else { return }
            i.items = more ? i.items + l.items : l.items
            i.next = l.next
            i.loaded = true
            i.message = nil
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "manage")
            i.message = String(localized: "The file list requires the manage permission.")
        } catch {
            i.message = ErrorText.display(error)
        }
        i.loading = false
        if content[id]?.filter == i.filter { content[id] = i }
    }

    func closeContent(_ id: String) { content[id] = nil }

    // MARK: Findings of the source (server 51709bd, `GET /sources/{id}/findings`, permission verwalten)

    /// Read only: what matches the orphaned sidecars and what the server suggests. Nothing is triggered here; the only
    /// way to a change remains cleaning up with preview and confirmation (permission pflegen).
    struct Findings: Sendable {
        var data: SourceFindings?
        var loading = false
        var message: String?
    }

    private(set) var findings: [String: Findings] = [:]

    func loadFindings(_ id: String, _ server: ServerConnection) async {
        guard server.paired, let c = server.client, capabilities.supports(.findings) else { return }
        var b = findings[id] ?? Findings()
        b.loading = true
        findings[id] = b
        do {
            b.data = try await c.json(SourceFindings.self, "GET", "/sources/\(ServerConnection.pathComponent(id))/findings")
            b.message = nil
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "manage")
            b.message = String(localized: "Findings need the manage permission.")
        } catch let f as ControlError where ServerCapabilities.isRouteUnknown(f) {
            // Route unknown (older server, although offered): hide instead of error; a source that does not exist
            // (anymore) comes as 404 with a server message and stays an error
            notAvailable(.findings)
            findings[id] = nil
            return
        } catch {
            b.message = ErrorText.display(error)
        }
        b.loading = false
        if findings[id] != nil { findings[id] = b }
    }

    func closeFindings(_ id: String) { findings[id] = nil }

    /// For `get_source_findings` and `list_sources` (findings, if open on the screen)
    func findingsJSON(_ id: String) -> JSONValue {
        guard let b = findings[id] else { return .null }
        var o: [String: JSONValue] = ["source_id": .text(id), "snapshot": .text(b.loading ? "loading" : b.data == nil ? "error" : "present")]
        if let m = b.message { o["message"] = .text(m) }
        guard let d = b.data else { o["findings"] = .list([]); return .object(o) }
        o["read_at"] = .text(d.readAt)
        o["disc_image_missing"] = .whole(d.discImageMissing)
        o["sidecar_orphaned"] = .whole(d.sidecarOrphaned)
        o["titles_in_catalog"] = .whole(d.titlesInCatalog)
        o["with_candidate"] = .whole(d.withCandidate)
        o["suggestions"] = .object(d.suggestions.mapValues(JSONValue.whole))
        o["text"] = .text(Self.findingsText(d))
        o["findings"] = .list(d.findings.map { e in
            var x: [String: JSONValue] = ["path": .text(e.path), "reason": .text(e.reason), "candidates": .whole(e.candidates),
                                         "suggestion": .text(e.suggestion), "suggestion_text": .text(e.suggestionText),
                                         "suggestion_display": .text(Self.suggestionText(e)), "text": .text(Self.findingText(e))]
            x["kind"] = e.kind.map { .text($0.rawValue) } ?? .null
            x["size"] = e.size.map { .whole(Int($0)) } ?? .null
            x["missing_since"] = e.missingSince.map(JSONValue.text) ?? .null
            x["title"] = .list(e.title.map { t in
                ["id": .text(t.id), "title": .text(t.title), "year": t.year.map(JSONValue.whole) ?? .null, "in_catalog": .bool(t.inCatalog)]
            })
            if let k = e.candidate {
                x["candidate"] = ["source_id": .text(k.sourceId), "path": .text(k.path), "size": .whole(Int(k.size)),
                                 "matches": .text(k.matches), "file_ids": .list((k.fileIds ?? []).map(JSONValue.text))]
            }
            x["suggestion_code"] = e.suggestionCode.map(JSONValue.text) ?? .null
            if let w = e.suggestionValues { x["suggestion_values"] = .object(w) }
            return .object(x)
        })
        return .object(o)
    }

    /// Counters like the header of the web admin: missing files, orphaned sidecars, titles in the catalog, with candidate
    static func findingsText(_ q: SourceFindings) -> String {
        if q.findings.isEmpty { return String(localized: "No findings") }
        var t: [String] = []
        if q.discImageMissing > 0 { t.append(String(localized: "\(q.discImageMissing) files missing")) }
        if q.sidecarOrphaned > 0 { t.append(String(localized: "\(q.sidecarOrphaned) sidecars without a title")) }
        t.append(String(localized: "\(q.titlesInCatalog) titles in the catalogue affected"))
        t.append(String(localized: "\(q.withCandidate) with a candidate"))
        return t.joined(separator: " · ")
    }

    /// Suggestions with count, in fixed order
    static func suggestionsText(_ q: SourceFindings) -> String {
        SourceFinding.suggestionValues.compactMap { v in q.suggestions[v].map { "\($0) × \(suggestionName(v))" } }
            .joined(separator: " · ")
    }

    static func suggestionName(_ v: String) -> String {
        switch v {
        case "move": String(localized: "move back")
        case "recompute": String(localized: "compare checksum")
        case "keep": String(localized: "keep")
        case "sidecar_orphan": String(localized: "clean up sidecar")
        default: v
        }
    }

    static func findingReasonText(_ g: String) -> String {
        switch g {
        case "sidecar_orphaned": String(localized: "Orphaned sidecar, no title in the catalogue")
        default: reasonText(g)
        }
    }

    static func matchCriterionText(_ p: String) -> String {
        switch p {
        case "name_and_size": String(localized: "name and size")
        case "name": String(localized: "Name")
        case "size": String(localized: "Size")
        default: p
        }
    }

    /// Candidate: where the file could be (source:path), what it matches by, how many more
    static func candidateText(_ b: SourceFinding) -> String? {
        guard let k = b.candidate else { return nil }
        var t = String(localized: "Candidate \(k.sourceId):\(k.path) (matches by \(matchCriterionText(k.matches)))")
        if b.candidates > 1 { t += " · " + String(localized: "\(b.candidates - 1) more") }
        return t
    }

    /// Server suggestion in the app's language (`befund_*`); `matches` as a word instead of a code
    static func suggestionText(_ b: SourceFinding) -> String {
        var w = b.suggestionValues
        if let p = w?["matches"]?.text { w?["matches"] = .text(matchCriterionText(p)) }
        return ServerMessage.text(b.suggestionCode, w, otherwise: b.suggestionText, trust: true)
    }

    /// One line per finding: reason · title · candidate
    static func findingText(_ b: SourceFinding) -> String {
        var t = [findingReasonText(b.reason)]
        if !b.title.isEmpty { t.append(b.title.map { "\($0.title)\($0.year.map { " (\($0))" } ?? "")" }.joined(separator: ", ")) }
        if let g = b.size { t.append(TranscoderText.bytes(g)) }
        if let k = candidateText(b) { t.append(k) } else { t.append(String(localized: "no candidate")) }
        return t.joined(separator: " · ")
    }

    // MARK: Add source (`POST /sources`, permission verwalten)

    /// Add a folder on the server as a source; only on the screen (not via control: the operator chooses the folder).
    /// The server refuses `/`, system folders and its data directory (`400 source_locked`), a folder in or above a
    /// source with `409 source_overlap`.
    var newFolder = ""
    private(set) var isCreating = false
    private(set) var createNotice: String?
    private(set) var createFailed = false

    func sourceCreate(_ server: ServerConnection) async {
        let path = newFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard server.paired, let c = server.client, !path.isEmpty, capabilities.supports(.sourcesRuntime) else { return }
        guard path.hasPrefix("/") else {
            createFailed = true
            createNotice = String(localized: "Please enter a full folder path on the server, starting with /.")
            return
        }
        struct CreateBody: Encodable { var path: String }
        isCreating = true
        defer { isCreating = false }
        do {
            let q = try await c.json(Source.self, "POST", "/sources", body: CreateBody(path: path))
            createFailed = false
            createNotice = String(localized: "\(q.name) added, reading it now.")
            newFolder = ""
            await loadSources(server)
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "manage")
            createFailed = true
            createNotice = String(localized: "Adding a source needs the manage permission.")
        } catch let f as ControlError where ServerCapabilities.isRouteUnknown(f) {
            // Server without sources at runtime: hide the form
            notAvailable(.sourcesRuntime)
            createNotice = nil
        } catch {
            createFailed = true
            createNotice = ErrorText.display(error)
        }
    }

    /// One line as in the web admin: kind · size · versions or "not assigned to any title" · sidecar · reason
    static func contentText(_ e: SourceItem) -> (text: String, warningText: Bool) {
        let media = e.mediaKind.rawValue == "video" || e.mediaKind.rawValue == "disc_image"
        let matched = (e.fileIds ?? []).isEmpty ? nil : e.fileIds!.joined(separator: ", ")
        var t = [mediaKindText(e.mediaKind.rawValue), TranscoderText.bytes(e.size)]
        if let z = matched { t.append(z) } else if media { t.append(String(localized: "not assigned to any title")) }
        if let s = e.sidecar { t.append(sidecarText(s)) }
        if let g = e.availableReason { t.append(reasonText(g)) }
        if let h = checksumText(e.sha256) { t.append(h) }
        return (t.joined(separator: " · "), e.sidecar == "orphaned" || e.availableReason != nil || (media && matched == nil))
    }

    static func mediaKindText(_ m: String) -> String {
        switch m {
        case "video": String(localized: "Video")
        case "disc_image": String(localized: "Disc image")
        case "audio": String(localized: "Audio")
        case "subtitles": String(localized: "Subtitles")
        case "other": String(localized: "Other")
        default: m
        }
    }

    static func sidecarText(_ s: String) -> String {
        switch s {
        case "present": String(localized: "Sidecar present")
        case "missing": String(localized: "without sidecar")
        case "orphaned": String(localized: "orphaned (file missing)")
        default: s
        }
    }

    static func reasonText(_ g: String) -> String {
        switch g {
        case "disc_image_missing": String(localized: "Title not playable: file missing")
        case "being_copied": String(localized: "still being copied")
        case "source_unreachable": String(localized: "Source not reachable")
        default: g
        }
    }

    // MARK: Scanning

    static func isScanPending(_ a: Job) -> Bool { a.status == .waiting || a.status == .running }

    /// Interval between queries while the scan runs (the web admin asks every second; the Pi is scanning meanwhile)
    static let scanInterval: Duration = .seconds(2)

    /// "Scan now": create a scan job and track it; if one is already running (409 `scan_running`), track that one.
    /// Only from the UI (permission `maintain`).
    func scan(_ id: String, _ server: ServerConnection) async {
        guard server.paired, let c = server.client else { return }
        if let a = scan[id], Self.isScanPending(a) { return }
        scanMessages[id] = nil
        do {
            // With checksums: after scanning the server computes SHA-256 (progress by bytes; outside the night window
            // it waits, `scan_checksums_waiting`)
            let a = try await c.json(Job.self, "POST", "/sources/\(ServerConnection.pathComponent(id))/scan",
                                     body: ScanRequest(checksums: withChecksums[id] == true ? true : nil))
            scan[id] = a
        } catch let f as ControlError where f.status == 409 {
            guard let running = f.serverMessage?.values["job_id"]?.text else {
                scanMessages[id] = ErrorText.display(f)
                return
            }
            LaunchArguments.log("SCAN \(id): already running (\(running)), tracking it")
            do {
                scan[id] = try await c.json(Job.self, "GET", "/jobs/\(ServerConnection.pathComponent(running))")
            } catch {
                scanMessages[id] = ErrorText.display(error)
                return
            }
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "maintain")
            scanMessages[id] = String(localized: "Scanning requires the maintain permission.")
            return
        } catch {
            scanMessages[id] = ErrorText.display(error)
            return
        }
        followJob(id, server)
    }

    private func followJob(_ id: String, _ server: ServerConnection) {
        scanTrackers[id]?.cancel()
        scanTrackers[id] = Task { [weak self] in
            // at most one hour
            for _ in 0..<1800 {
                guard let self, let a = self.scan[id], Self.isScanPending(a) else { break }
                try? await Task.sleep(for: Self.scanInterval)
                guard !Task.isCancelled, let c = server.client else { return }
                do {
                    self.scan[id] = try await c.json(Job.self, "GET", "/jobs/\(ServerConnection.pathComponent(a.id))")
                } catch {
                    self.scanMessages[id] = ErrorText.display(error)
                    return
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.scanTrackers[id] = nil
            if let a = self.scan[id] { LaunchArguments.log("SCAN \(id): \(a.id) \(a.status.rawValue) \(a.messageCode ?? "")") }
            // Then reload sources (file count, scanned) and an open file list
            await self.loadSources(server)
            if let i = self.content[id], i.loaded { await self.loadContent(id, filter: i.filter, server) }
        }
    }

    /// Cancel the running scan (`DELETE /jobs/{id}`, permission pflegen): checksums already computed are kept
    func cancelScan(_ id: String, _ server: ServerConnection) async {
        guard let a = scan[id], Self.isScanPending(a), let c = server.client else { return }
        cancel[id] = true
        defer { cancel[id] = nil }
        do {
            // 200 with the job (status abgebrochen)
            scan[id] = try await c.json(Job.self, "DELETE", "/jobs/\(ServerConnection.pathComponent(a.id))")
            LaunchArguments.log("SCAN \(id): \(a.id) canceled, now \(scan[id]?.status.rawValue ?? "?")")
        } catch {
            scanMessages[id] = ErrorText.display(error)
        }
    }

    /// Checksum part of the scan: computing right now (`scan_checksums`) or waiting for the night window
    static func isComputingChecksums(_ a: Job) -> Bool { isScanPending(a) && a.messageCode == "scan_checksums" }
    static func isWaitingForNight(_ a: Job) -> Bool { isScanPending(a) && a.messageCode == "scan_checksums_waiting" }

    /// "SHA-256 1a2b3c4d…" for the file list (the first eight characters; in full in list_sources)
    static func checksumText(_ sha: String?) -> String? {
        guard let sha, sha.count >= 8 else { return nil }
        return "SHA-256 \(sha.prefix(8))…"
    }

    static func scanText(_ a: Job) -> String {
        let m = TaskText.message(a)
        if a.status == .done { return m ?? String(localized: "Scanned") }
        return [TaskText.status(a.status), m].compactMap { $0 }.joined(separator: ": ")
    }

    /// Set the daily backup ("HH:MM") or turn it off (nil); permission `manage`
    @discardableResult
    func setBackup(_ time: String?, server: ServerConnection, converter: TranscoderStore) async throws -> ServerSettings {
        do {
            let e = try await converter.set(SettingsChange(backupDaily: time.map { .set($0) } ?? .delete), server: server)
            backupMessage = nil
            return e
        } catch {
            backupMessage = ErrorText.display(error)
            throw error
        }
    }

    // MARK: Texts

    /// "03:30 · folder 2026-11-10_0330" from "2026-11-10T03:30:02+01:00 2026-11-10_0330"
    static func lastBackup(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        let parts = s.split(separator: " ", maxSplits: 1).map(String.init)
        let time = ServerConnection.timestamp(parts[0]).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? parts[0]
        return parts.count > 1 ? String(localized: "\(time) · folder \(parts[1])") : time
    }

    /// "11.11.2026, 03:30" from `next_backup` (ISO 8601)
    static func nextBackup(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return ServerConnection.timestamp(s).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? s
    }

    /// "Restored from the backup of 10.11.2026, 03:30" from `backup_restored` (server from 7b67be9,
    /// read only): after `install.sh --restore` the user sees which state their library comes from.
    /// Display only, trigger nothing.
    static func restoredText(_ w: BackupRestored?) -> String? {
        guard let w, !w.snapshot.isEmpty else { return nil }
        let snapshot = ServerConnection.timestamp(w.snapshot).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? w.snapshot
        return String(localized: "Restored from the backup of \(snapshot)")
    }

    /// Second line: when restored and which version the state comes from
    static func restoredDetail(_ w: BackupRestored) -> String {
        let at = ServerConnection.timestamp(w.at).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? w.at
        return w.version.isEmpty ? String(localized: "restored \(at)") : String(localized: "restored \(at) · server \(w.version)")
    }

    /// Half hours for choosing the time (all platforms, including tvOS without a time picker)
    static let timesOfDay: [String] = (0..<48).map { String(format: "%02d:%02d", $0 / 2, $0 % 2 * 30) }

    static func loadText(_ l: Last?) -> String? {
        guard let l else { return nil }
        var t: [String] = []
        if let la = l.loadavg, la.count == 3 {
            t.append(String(localized: "Load \(la.map { $0.formatted(.number.precision(.fractionLength(2))) }.joined(separator: " / "))"))
        }
        if let k = l.cores { t.append(String(localized: "\(k) cores")) }
        if let io = l.iowaitPercent { t.append(String(localized: "iowait \(io.formatted(.number.precision(.fractionLength(0)))) %")) }
        if let ms = l.catalogMs { t.append(String(localized: "Catalog \(ms) ms")) }
        if l.streamRunning == true { t.append(String(localized: "Stream running")) }
        return t.joined(separator: " · ")
    }

    static func sourceText(_ q: Source) -> String {
        var t = [q.reachable ? String(localized: "reachable") : String(localized: "unavailable")]
        if let d = q.files { t.append(String(localized: "\(d) files")) }
        if let z = q.lastScanned.flatMap(ServerConnection.timestamp) {
            t.append(String(localized: "scanned \(z.formatted(date: .abbreviated, time: .shortened))"))
        }
        return t.joined(separator: " · ")
    }

    // MARK: Links of the source (`Source.links`, like the web admin: target, kind, followed or reason)

    /// Links of a source from `GET /sources` (otherwise from `GET /sources/{id}`); empty for servers without `links`
    func links(_ id: String) -> [SourceLink] {
        sources.first { $0.id == id }?.links ?? single[id]?.links ?? []
    }

    func toggleLinks(_ id: String) {
        if openLinks.contains(id) { openLinks.remove(id) } else { openLinks.insert(id) }
    }

    /// "25 links, all followed" or "25 links, 2 not followed" (then as a warning)
    static func linksText(_ l: [SourceLink]) -> (text: String, warningText: Bool) {
        let open = l.filter { !$0.tracked }.count
        let n = String(localized: "\(l.count) links")
        if open == 0 { return (n + ", " + String(localized: "all followed"), false) }
        return (n + ", " + String(localized: "\(open) not followed"), true)
    }

    static func linkKindText(_ a: SourceLinkKind) -> String {
        switch a {
        case .folder: String(localized: "Folder")
        case .file: String(localized: "File")
        default: a.rawValue
        }
    }

    /// Why the server does not follow the link (open enumeration: unknown ones with their code)
    static func linkReasonText(_ g: SourceLinkReason) -> String {
        switch g {
        case .outside: String(localized: "Target outside the sources")
        case .locked: String(localized: "Target blocked (server data folder or system folder)")
        case .foreignOwner: String(localized: "Link belongs to another user")
        case .loop: String(localized: "Target is the folder itself or one above it")
        case .targetMissing: String(localized: "Target missing")
        default: g.rawValue
        }
    }

    /// One line per link: path (with target, which the server names only with permission pflegen), kind · followed or why not
    static func linkText(_ l: SourceLink) -> (path: String, text: String, warningText: Bool) {
        let snapshot = l.tracked ? String(localized: "followed")
            : [String(localized: "not followed"), l.reason.map(linkReasonText)].compactMap { $0 }.joined(separator: ": ")
        return (l.target.map { "\(l.path) → \($0)" } ?? l.path, linkKindText(l.kind) + " · " + snapshot, !l.tracked)
    }

    static func cleanupText(_ a: Cleanup) -> String {
        let n = a.moved.count, b = a.remains.count, t = a.titleRemoved.count
        if a.probe {
            return String(localized: "Preview: \(n) sidecars to \(a.target), \(t) titles removed from the catalog, \(b) kept")
        }
        return String(localized: "Cleaned up: \(n) sidecars to \(a.target), \(t) titles removed from the catalog, \(b) kept")
    }

    /// For Settings > About: "cinevia-server 0.2.0 · Protocol 1.0.0-rc.1"
    static func aboutText(_ a: ServerDetails?) -> String? {
        guard let a else { return nil }
        let sw = [a.software?.name, a.software?.version].compactMap { $0 }.joined(separator: " ")
        return [sw.isEmpty ? nil : sw, String(localized: "Protocol \(a.protocolVersion)")].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Control

    func json(_ server: ServerConnection, converter: TranscoderStore) -> JSONValue {
        let a = info
        let (trafficLight, reason) = LoadTrafficLight.assess(a?.last)
        var o: [String: JSONValue] = [
            "snapshot": .text(snapshot.rawValue),
            "name": a.map { .text($0.name) } ?? .null,
            "version": a?.software?.version.map(JSONValue.text) ?? .null,
            "software": a?.software?.name.map(JSONValue.text) ?? .null,
            "protocol": a.map { .text($0.protocolVersion) } ?? .null,
            "traffic_light": .text(trafficLight.rawValue),
            "traffic_light_reason": reason.map(JSONValue.text) ?? .null,
            "last": .text(Self.loadText(a?.last) ?? ""),
            "app_version": .text(Product.version),
        ]
        if let l = a?.last {
            var x: [String: JSONValue] = [:]
            if let la = l.loadavg { x["loadavg"] = .list(la.map { .number($0) }) }
            if let k = l.cores { x["cores"] = .whole(k) }
            if let io = l.iowaitPercent { x["iowait_percent"] = .number(io) }
            if let ms = l.catalogMs { x["catalog_ms"] = .whole(ms) }
            if let s = l.streamRunning { x["stream_running"] = .bool(s) }
            o["last_values"] = .object(x)
        }
        o["backup"] = backupJSON(server, converter: converter)
        o["update"] = updateJSON(server)
        // What the page offers (checklist 1.0.0 section 4): per operation, origin, learned from 404
        o["capabilities"] = capabilities.json()
        if let e = a?.setup { o["setup"] = .text(e.rawValue) }
        if let g = health {
            o["status"] = .text(g.status)
            o["reasons"] = .list(reasons.map { ["code": .text($0.rawValue), "text": .text(ServerNotice.text($0, converter: converter.overview?.converter))] })
        }
        if let m = message { o["message"] = .text(m) }
        return .object(o)
    }

    func backupJSON(_ server: ServerConnection, converter: TranscoderStore) -> JSONValue {
        let e = converter.settings
        let snapshot: String = server.canManage == false ? "no_access" : converter.settingsState.rawValue
        var s: [String: JSONValue] = ["snapshot": .text(snapshot), "may_change": .bool(server.canManage == true)]
        s["daily"] = e?.backupDaily.map(JSONValue.text) ?? .null
        s["last"] = e?.lastBackup.map(JSONValue.text) ?? .null
        s["next"] = e?.nextBackup.map(JSONValue.text) ?? .null
        s["origin"] = e?.origin["backup_daily"].map(JSONValue.text) ?? .null
        // Server from 7b67be9: which state was last restored from (missing if never)
        if let w = e?.backupRestored {
            s["restored"] = .object(["snapshot": .text(w.snapshot), "at": .text(w.at), "version": .text(w.version),
                                              "text": Self.restoredText(w).map(JSONValue.text) ?? .null])
        }
        if let m = backupMessage ?? converter.settingsError { s["message"] = .text(m) }
        return .object(s)
    }

    func sourcesJSON(_ server: ServerConnection) -> JSONValue {
        var o: [String: JSONValue] = ["snapshot": .text(sourcesState.rawValue), "may_cleanup": .bool(server.canMaintain != false),
                                     "may_import": .bool(server.canMaintain != false), "may_files": .bool(server.canManage != false)]
        o["items"] = .list(sources.map { q in
            var x: [String: JSONValue] = ["id": .text(q.id), "name": .text(q.name), "kind": .text(q.kind.rawValue),
                                         "reachable": .bool(q.reachable), "text": .text(Self.sourceText(q))]
            x["files"] = q.files.map(JSONValue.whole) ?? .null
            x["last_scanned"] = q.lastScanned.map(JSONValue.text) ?? .null
            x["root"] = q.root.map(JSONValue.text) ?? .null
            // Files the server may not read (server session 65): only if there are any
            if let n = Self.unreadable(self, q) {
                x["unreadable"] = .whole(n)
                x["not_readable_text"] = .text(Self.unreadableText(n))
            }
            // Links of the source (server from 1d90169): always all, even if the list is collapsed on the screen
            let ls = links(q.id)
            if !ls.isEmpty {
                x["links_text"] = .text(Self.linksText(ls).text)
                x["links_not_followed"] = .whole(ls.filter { !$0.tracked }.count)
                x["links_open"] = .bool(openLinks.contains(q.id))
                x["links"] = .list(ls.map { k in
                    let z = Self.linkText(k)
                    var y: [String: JSONValue] = ["path": .text(k.path), "kind": .text(k.kind.rawValue), "tracked": .bool(k.tracked),
                                                 "text": .text(z.text)]
                    y["target"] = k.target.map(JSONValue.text) ?? .null
                    y["reason"] = (k.reason?.rawValue).map(JSONValue.text) ?? .null
                    return .object(y)
                })
            }
            if let v = orphaned(q.id) {
                x["orphaned_sidecars"] = .whole(v.count)
                x["orphaned"] = .list(v.prefix(50).map { s in
                    ["path": .text(s.path), "title": .list(s.title.map { t in
                        ["id": .text(t.id), "title": .text(t.title), "in_catalog": .bool(t.inCatalog),
                         "attached": .list((t.attached ?? []).map(JSONValue.text))]
                    })]
                })
            }
            if let a = cleanup[q.id] {
                x["cleanup"] = ["probe": .bool(a.probe), "target": .text(a.target), "moved": .list(a.moved.map(JSONValue.text)),
                                   "title_removed": .list(a.titleRemoved.map(JSONValue.text)),
                                   "remains": .list(a.remains.map { ["path": .text($0.path), "reason": .text($0.reason)] }),
                                   "text": .text(Self.cleanupText(a))]
            }
            if let m = cleanupNotice[q.id] { x["message"] = .text(m) }
            if let a = scan[q.id] {
                var y: [String: JSONValue] = ["job_id": .text(a.id), "status": .text(a.status.rawValue), "text": .text(Self.scanText(a))]
                y["message_code"] = a.messageCode.map(JSONValue.text) ?? .null
                y["progress"] = a.progress.map(JSONValue.number) ?? .null
                y["checksums"] = .bool(a.parameter?["checksums"]?.bool ?? false)
                y["computing_checksums"] = .bool(Self.isComputingChecksums(a))
                y["waiting_on_night_window"] = .bool(Self.isWaitingForNight(a))
                if let w = a.messageValues { y["values"] = .object(w) }
                x["scan"] = .object(y)
            }
            x["with_checksums"] = .bool(withChecksums[q.id] == true)
            if let m = scanMessages[q.id] { x["scan_message"] = .text(m) }
            if let i = content[q.id] {
                var y: [String: JSONValue] = ["filter": .text(i.filter.rawValue), "filter_text": .text(i.filter.text), "loading": .bool(i.loading),
                                             "more": .bool(i.next != nil)]
                y["items"] = .list(i.items.map { e in
                    var z: [String: JSONValue] = ["path": .text(e.path), "size": .whole(Int(e.size)), "media_kind": .text(e.mediaKind.rawValue),
                                                 "text": .text(Self.contentText(e).text), "warning": .bool(Self.contentText(e).warningText)]
                    z["file_ids"] = .list((e.fileIds ?? []).map(JSONValue.text))
                    z["sidecar"] = e.sidecar.map(JSONValue.text) ?? .null
                    z["available_reason"] = e.availableReason.map(JSONValue.text) ?? .null
                    z["sha256"] = e.sha256.map(JSONValue.text) ?? .null
                    return .object(z)
                })
                if let m = i.message { y["message"] = .text(m) }
                x["files_list"] = .object(y)
            }
            if findings[q.id] != nil { x["findings"] = findingsJSON(q.id) }
            return .object(x)
        })
        if let m = sourcesMessage { o["message"] = .text(m) }
        return .object(o)
    }
}

/// Notices for the reasons from `GET /health` (open enumeration: unknown ones with their code)
enum ServerNotice {
    static func text(_ g: HealthReason, converter: [ConverterStatus]? = nil) -> String {
        switch g {
        case .spaceLow:
            String(localized: "The server's data folder is almost full. It won't scan or accept results until space is freed.")
        case .backupSpaceLow:
            String(localized: "The backup folder is almost full. The daily backup is skipped until space is freed.")
        case .restartAfterCrash:
            String(localized: "The server restarted within the last hour after a crash or power failure.")
        case .converterWithoutTool:
            TranscoderText.missingToolHint(converter)
                ?? String(localized: "The converter is missing ffmpeg. Playback works; audio, DVDs and preview images will only be converted once ffmpeg is installed on the server.")
        default:
            String(localized: "The server reports a limitation: \(g.rawValue)")
        }
    }
}

/// Settings ▸ Server Status
struct ServerPageView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @FocusState private var focus: String?
    @State private var confirm: String?

    var body: some View {
        let l = ui.serverPage
        let u = ui.converter
        // Focus request from control (`focus`): scroll to the row first, then `focusSync` sets the focus. tvOS discards
        // focus on a row not yet created (finding 21: source_links:qu-archive stayed unreachable, the focus was on
        // "Back Up Daily"). scrollTo needs `.id`, the identifier alone is not enough.
        ScrollViewReader { scroll in
        Form {
            Section {
                if let a = l.info {
                    LabeledContent("Server", value: a.name)
                    LabeledContent("Version", value: [a.software?.name, a.software?.version].compactMap { $0 }.joined(separator: " ").nilIfEmpty ?? "–")
                        .identifier("server_version")
                    LabeledContent("Protocol", value: a.protocolVersion)
                        .identifier("server_log")
                    let (trafficLight, reason) = LoadTrafficLight.assess(a.last)
                    LabeledContent {
                        HStack(spacing: 6) {
                            Image(systemName: "circle.fill").foregroundStyle(trafficLight.color).accessibilityHidden(true)
                            Text(trafficLight.text)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Load")
                            if let t = ServerPageStore.loadText(a.last), !t.isEmpty {
                                Text(reason.map { "\(t) — \($0)" } ?? t).font(.caption).foregroundStyle(.secondaryText)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .identifier("server_last")
                } else if l.snapshot == .unknown {
                    ProgressView()
                }
                LabeledContent("App", value: Product.version).identifier("app_version")
                ForEach(l.reasons, id: \.self) { g in
                    Label(ServerNotice.text(g, converter: u.overview?.converter), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.warningText)
                        .identifier("server_hint:\(g.rawValue)")
                }
                if let m = l.message { Text(m).foregroundStyle(Color.warningText).identifier("server_message") }
            } header: {
                Text("State")
            }

            ServerUpdateSection(focus: $focus)

            Section {
                backup(l, u)
            } header: {
                Text("Backup")
            } footer: {
                Text("The server backs up its data directory daily at the chosen time (server local time) and keeps seven copies.")
            }

            // Only if the server names the setting (server session 59); otherwise no section
            if let t = u.tmdb {
                TMDBSettingSection(snapshot: t, may: server.canManage == true, isSaving: u.isSaving, message: u.tmdbError,
                                    focus: $focus, set: { await u.setTMDB($0, server: server) })
            }

            Section {
                if l.sourcesState == .unknown { ProgressView() }
                if l.sourcesState == .not_supported {
                    Text("The server lists no sources.").foregroundStyle(.secondaryText)
                }
                if let m = l.sourcesMessage { Text(m).foregroundStyle(Color.warningText) }
                ForEach(l.sources, id: \.id) { q in source(l, q) }
            } header: {
                Text("Sources")
            } footer: {
                Text("Cleaning up moves the sidecars of missing files into the source's .verwaist folder; nothing is deleted. Titles with progress or on the watchlist are kept.")
            }

            if l.sourcesState == .present, server.canManage != false, l.capabilities.supports(.sourcesRuntime) {
                Section {
                    addSource(l)
                } header: {
                    Text("Add Source")
                } footer: {
                    Text("A folder on the server, such as a drive under /media. The server reads it right away. It refuses the root, system folders and its own data folder.")
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Server Status")
        #if os(tvOS)
        .onChange(of: ui.focusTarget) { _, z in if let z { scroll.scrollTo(z, anchor: .center) } }
        #endif
        }
        .focusSync($focus)
        .task { await l.load(server, converter: u) }
        .confirmationDialog("Move Sidecars?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible) {
            Button("Clean Up", role: .destructive) {
                guard let id = confirm else { return }
                confirm = nil
                Task { _ = try? await l.run(id, server) }
            }
            .identifier("cleanup_confirm")
            Button("Cancel", role: .cancel) { confirm = nil }
        } message: {
            if let id = confirm, let a = l.cleanup[id] { Text(ServerPageStore.cleanupText(a)) }
        }
    }

    @ViewBuilder private func backup(_ l: ServerPageStore, _ u: TranscoderStore) -> some View {
        let may = server.canManage == true
        if server.canManage == false || u.settingsState == .no_access {
            Text("Only an access with the manage permission can see and change the backup.").foregroundStyle(.secondaryText)
                .identifier("backup_no_access")
        } else if let e = u.settings {
            let on = e.backupDaily != nil
            Toggle("Back Up Daily", isOn: Binding(get: { on }, set: { new in
                Task { try? await l.setBackup(new ? (e.backupDaily ?? "03:30") : nil, server: server, converter: u) }
            }))
            .disabled(!may || u.isSaving)
            .controllable("backup_daily", focus: $focus).id("backup_daily")
            if let z = e.backupDaily {
                Picker("Time", selection: Binding(get: { z }, set: { new in
                    Task { try? await l.setBackup(new, server: server, converter: u) }
                })) {
                    ForEach(ServerPageStore.timesOfDay.contains(z) ? ServerPageStore.timesOfDay : [z] + ServerPageStore.timesOfDay, id: \.self) {
                        Text($0).tag($0)
                    }
                }
                .disabled(!may || u.isSaving)
                .controllable("backup_time_of_day", focus: $focus).id("backup_time_of_day")
            }
            LabeledContent("Last Backup", value: ServerPageStore.lastBackup(e.lastBackup) ?? String(localized: "none since start"))
                .identifier("last_backup")
            // Server from 0.2.0 (e84cdbf): start of the next backup, read only; missing if off
            if let n = ServerPageStore.nextBackup(e.nextBackup) {
                LabeledContent("Next backup", value: n)
                    .identifier("backup_next")
            }
            // After restoring (install.sh --restore): from which state, display only
            if let w = e.backupRestored, let t = ServerPageStore.restoredText(w) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t)
                    Text(ServerPageStore.restoredDetail(w)).font(.footnote).foregroundStyle(.secondaryText)
                }
                .accessibilityElement(children: .combine)
                .identifier("backup_restored")
            }
            if let m = l.backupMessage { Text(m).foregroundStyle(Color.failure).identifier("backup_message") }
        } else if u.settingsState == .not_supported {
            Text("The server has no settings.").foregroundStyle(.secondaryText)
        } else if let m = u.settingsError {
            Text(m).foregroundStyle(Color.warningText)
        } else {
            ProgressView()
        }
    }

    @ViewBuilder private func source(_ l: ServerPageStore, _ q: Source) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: q.reachable ? "externaldrive.fill.badge.checkmark" : "externaldrive.badge.xmark")
                    .foregroundStyle(q.reachable ? Color.success : Color.failure).accessibilityHidden(true)
                Text(q.name).font(.headline)
            }
            // Wrap instead of truncating (audit: "Text clipped" for a long line with date)
            Text(ServerPageStore.sourceText(q)).font(.caption).foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let v = l.orphaned(q.id), !v.isEmpty {
                Text("\(v.count) orphaned sidecars").font(.caption).foregroundStyle(Color.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .identifier("orphaned:\(q.id)")
            }
            if let n = ServerPageStore.unreadable(l, q) {
                Text(ServerPageStore.unreadableText(n)).font(.caption).foregroundStyle(Color.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .identifier("unreadable:\(q.id)")
            }
            let ls = l.links(q.id)
            if !ls.isEmpty {
                let z = ServerPageStore.linksText(ls)
                Text(z.text).font(.caption).foregroundStyle(z.warningText ? Color.warningText : Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .identifier("links:\(q.id)")
            }
            if let a = l.cleanup[q.id] {
                Text(ServerPageStore.cleanupText(a)).font(.caption).fixedSize(horizontal: false, vertical: true)
                    .identifier("cleanup_text:\(q.id)")
            }
            if let m = l.cleanupNotice[q.id] { Text(m).font(.caption).foregroundStyle(Color.failure) }
        }
        .accessibilityElement(children: .combine)
        .identifier("source:\(q.id)")
        if let v = l.orphaned(q.id), !v.isEmpty, server.canMaintain != false {
            Button("Clean Up: Preview") { Task { _ = try? await l.preview(q.id, server) } }
                .disabled(l.isWorking != nil)
                .controllable("cleanup_preview:\(q.id)", focus: $focus).id("cleanup_preview:\(q.id)")
            if let a = l.cleanup[q.id], a.probe, !a.moved.isEmpty {
                Button("Clean Up …", role: .destructive) { confirm = q.id }
                    .disabled(l.isWorking != nil)
                    .controllable("cleanup:\(q.id)", focus: $focus).id("cleanup:\(q.id)")
            }
        }
        links(l, q)
        // Scanning (permission pflegen): like "Scan now" in the web admin, the job is tracked to the end
        if server.canMaintain != false {
            let a = l.scan[q.id]
            let open = a.map(ServerPageStore.isScanPending) ?? false
            // Like the web admin: then SHA-256 per file (reads each in full; outside the night window it waits)
            Toggle("With Checksums", isOn: Binding(get: { l.withChecksums[q.id] == true },
                                                    set: { l.withChecksums[q.id] = $0 }))
                .disabled(open)
                .controllable("source_checksums:\(q.id)", focus: $focus).id("source_checksums:\(q.id)")
            if l.withChecksums[q.id] == true, !open {
                Text("Reads every video and disc image file in full (about 20 minutes per 100 GB on a Raspberry Pi). Outside the night window for conversions the server waits; you can cancel at any time, and checksums already computed are kept.")
                    .font(.caption).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
                    .identifier("checksums_hint:\(q.id)")
            }
            Button(open ? "Scanning …" : "Scan now") { Task { await l.scan(q.id, server) } }
                .disabled(open || !q.reachable)
                .controllable("source_scan:\(q.id)", focus: $focus).id("source_scan:\(q.id)")
            if let a {
                // Progress by bytes while the checksums are computed (the text names GB)
                if ServerPageStore.isComputingChecksums(a), let f = a.progress {
                    ProgressView(value: min(max(f, 0), 1)).identifier("scan_progress:\(q.id)")
                }
                Text(ServerPageStore.scanText(a)).font(.caption)
                    .foregroundStyle(a.status == .failure ? Color.failure : open ? Color.secondaryText : Color.success)
                    .fixedSize(horizontal: false, vertical: true)
                    .identifier("scan_state:\(q.id)")
                if ServerPageStore.isWaitingForNight(a) {
                    Text("The server continues computing checksums during the night window; the app does not need to stay open.")
                        .font(.caption).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
                        .identifier("scan_night_window:\(q.id)")
                }
                if open {
                    Button("Cancel Scan", role: .destructive) { Task { await l.cancelScan(q.id, server) } }
                        .disabled(l.cancel[q.id] == true)
                        .controllable("source_scan_cancel:\(q.id)", focus: $focus).id("source_scan_cancel:\(q.id)")
                }
            }
            if let m = l.scanMessages[q.id] {
                Text(m).font(.caption).foregroundStyle(Color.failure).identifier("scan_message:\(q.id)")
            }
        }
        // Files of the source (permission verwalten)
        if server.canManage != false {
            let i = l.content[q.id]
            Button(i == nil ? "Show files" : "Hide files") {
                if i == nil { Task { await l.loadContent(q.id, server) } } else { l.closeContent(q.id) }
            }
            .controllable("source_content:\(q.id)", focus: $focus).id("source_content:\(q.id)")
            if let i {
                Button("Filter: \(i.filter.text)") { Task { await l.loadContent(q.id, filter: i.filter.next, server) } }
                    .disabled(i.loading)
                    .controllable("source_filter:\(q.id)", focus: $focus).id("source_filter:\(q.id)")
                if let m = i.message { Text(m).font(.caption).foregroundStyle(Color.failure).identifier("content_message:\(q.id)") }
                if i.loaded, i.items.isEmpty {
                    Text("No files").font(.caption).foregroundStyle(.secondaryText).identifier("content_empty:\(q.id)")
                }
                ForEach(Array(i.items.enumerated()), id: \.offset) { n, e in
                    let z = ServerPageStore.contentText(e)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.path).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Text(z.text).font(.caption).foregroundStyle(z.warningText ? Color.warningText : Color.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .identifier("file:\(q.id):\(n + 1)")
                    #if os(tvOS)
                    // Not reachable on the TV without focus: the rows are focusable (read only)
                    .focusable()
                    #endif
                }
                if i.loading { ProgressView() }
                if i.next != nil {
                    Button("More") { Task { await l.loadContent(q.id, more: true, server) } }
                        .disabled(i.loading)
                        .controllable("source_more:\(q.id)", focus: $focus).id("source_more:\(q.id)")
                }
            }
            if l.capabilities.supports(.findings) { findings(l, q) }
        }
    }

    /// Links of the source (`Source.links`): read only, expandable (25 in one source on the Pi). The count and whether
    /// one is not followed are already in the source header.
    @ViewBuilder private func links(_ l: ServerPageStore, _ q: Source) -> some View {
        let ls = l.links(q.id)
        if !ls.isEmpty {
            let open = l.openLinks.contains(q.id)
            Button(open ? "Hide links" : "Show links") { l.toggleLinks(q.id) }
                .controllable("source_links:\(q.id)", focus: $focus).id("source_links:\(q.id)")
            if open {
                ForEach(Array(ls.enumerated()), id: \.offset) { n, k in
                    let z = ServerPageStore.linkText(k)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(z.path).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Text(z.text).font(.caption).foregroundStyle(z.warningText ? Color.warningText : Color.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .identifier("link:\(q.id):\(n + 1)")
                    #if os(tvOS)
                    // Like the file rows: on the TV only reachable with focus (read only)
                    .focusable()
                    #endif
                }
            }
        }
    }

    /// Findings of the source (permission verwalten): read only. If there are sidecars to clean up, "Clean Up: Preview"
    /// is already above; a finding itself triggers nothing. The button is always there (the app knows the number of
    /// orphaned sidecars only for the first 20 sources); without findings it says "No findings".
    @ViewBuilder private func findings(_ l: ServerPageStore, _ q: Source) -> some View {
        let b = l.findings[q.id]
        Button(b == nil ? "Show findings" : "Hide findings") {
            if b == nil { Task { await l.loadFindings(q.id, server) } } else { l.closeFindings(q.id) }
        }
        .disabled(b?.loading == true)
        .controllable("source_findings:\(q.id)", focus: $focus).id("source_findings:\(q.id)")
        if let b {
            if b.loading { ProgressView() }
            if let m = b.message {
                Text(m).font(.caption).foregroundStyle(Color.failure).identifier("findings_message:\(q.id)")
            }
            if let d = b.data {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ServerPageStore.findingsText(d)).font(.caption).fixedSize(horizontal: false, vertical: true)
                    let vs = ServerPageStore.suggestionsText(d)
                    if !vs.isEmpty {
                        Text("Suggestions: \(vs)").font(.caption).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .identifier("findings_counter:\(q.id)")
                ForEach(Array(d.findings.enumerated()), id: \.offset) { n, e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.path).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Text(ServerPageStore.findingText(e)).font(.caption).foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(ServerPageStore.suggestionText(e)).font(.caption)
                            .foregroundStyle(e.suggestion == "keep" ? Color.warningText : Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .identifier("finding:\(q.id):\(n + 1)")
                    #if os(tvOS)
                    .focusable()
                    #endif
                }
                if d.findings.contains(where: { $0.suggestion == "sidecar_orphan" }), server.canMaintain != false {
                    Text("“Clean Up” above tidies sidecars without a title (preview first, then confirmation).")
                        .font(.caption).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
                        .identifier("findings_hint:\(q.id)")
                }
            }
        }
    }

    /// Add a folder on the server as a source (permission verwalten, only on the screen)
    @ViewBuilder private func addSource(_ l: ServerPageStore) -> some View {
        @Bindable var l = l
        TextField("/media/movies", text: $l.newFolder)
            #if os(iOS)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
            .identifier("source_new_folder")
        Button(l.isCreating ? "Adding …" : "Add as source") { Task { await l.sourceCreate(server) } }
            .disabled(l.isCreating || l.newFolder.trimmingCharacters(in: .whitespaces).isEmpty)
            .controllable("source_create", focus: $focus).id("source_create")
        if let m = l.createNotice {
            Text(m).font(.caption).foregroundStyle(l.createFailed ? Color.failure : Color.success)
                .fixedSize(horizontal: false, vertical: true)
                .identifier("source_create_message")
        }
    }
}
