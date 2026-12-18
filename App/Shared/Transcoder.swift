import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// The server's converter in Settings > Jobs (task Engine 10, steps 2 and 3):
// - Queue overview (`GET /jobs/overview`, permission `read`): count per status, next start and
//   what it is waiting for, processing time, expected end, disk space.
// - Settings (`GET/PATCH /settings`, permission `manage`): night window, order, concurrent, per day.
//   Without `manage` read-only, taken from the overview (which reports window, daily limit and slots).
// - Queue all DVDs (`POST /jobs/enqueue`, permission `maintain`): first a preview (`probe`), then confirm.

extension ServerConnection {
    /// Like `canMaintain` for `manage`: nil while `GET /me` is pending. In the fallback without permission info, no
    /// (the app then shows the server settings read-only; few devices have this permission).
    var canManage: Bool? {
        if permissionsSource == .unknown { return nil }
        return entered?.permissions.map { $0.contains("manage") } ?? false
    }
}

@Observable @MainActor
final class TranscoderStore {
    enum Status: String { case unknown, present, not_supported, no_access, failure }

    private(set) var overview: JobOverview?
    private(set) var overviewState: Status = .unknown
    private(set) var settings: ServerSettings?
    private(set) var settingsState: Status = .unknown
    /// TMDB from the same `/settings` response; nil as long as the server does not report the setting
    private(set) var tmdb: TMDBState?
    /// Error while setting the TMDB key (in the app's language)
    private(set) var tmdbError: String?
    /// Error while reading or setting the settings (in the app's language)
    private(set) var settingsError: String?
    private(set) var isSaving = false

    /// Preview of "Convert all DVDs for this device" (probe), open as a sheet
    private(set) var preview: EnqueueResult?
    private(set) var isPreviewLoading = false
    var isPreviewOpen = false
    private(set) var enqueueError: String?
    private(set) var isEnqueueing = false
    /// Result of the last enqueue (server message in the app's language)
    private(set) var enqueueText: String?

    /// At most this many per call (server: 500); more remain `remaining` and come with the next press
    static let limit = Enqueue.limitAtMost

    // MARK: Overview

    func loadOverview(_ server: ServerConnection) async {
        guard server.paired, let c = server.client else { return }
        do {
            overview = try await c.json(JobOverview.self, "GET", "/jobs/overview")
            overviewState = .present
            overviewLoaded = Date()
        } catch let f as ControlError where f.status == 404 {
            overviewState = .not_supported
        } catch let f as ControlError where f.status == 403 {
            overviewState = .no_access
        } catch {
            // 429 and network: keep the old numbers
            if overview == nil { overviewState = .failure }
        }
    }

    @ObservationIgnored private var overviewLoaded: Date?

    /// When polling the job list (every 5 s while jobs are open): the overview only every 30 s
    func loadOverviewIfStale(_ server: ServerConnection, alter: TimeInterval = 30) async {
        if let g = overviewLoaded, Date().timeIntervalSince(g) < alter { return }
        await loadOverview(server)
    }

    // MARK: Settings

    func loadSettings(_ server: ServerConnection) async {
        guard server.paired, let c = server.client else { return }
        guard server.canManage != false else {
            settingsState = .no_access
            return
        }
        do {
            let e = try await c.json(ServerSettings.self, "GET", "/settings")
            settings = e
            tmdb = TMDBState.off(e)
            settingsState = .present
            settingsError = nil
        } catch let f as ControlError where f.status == 404 {
            settingsState = .not_supported
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "manage")
            settingsState = .no_access
        } catch {
            if settings == nil { settingsState = .failure }
            settingsError = ErrorText.display(error)
        }
    }

    /// PATCH /settings (permission `manage`); afterwards reload the overview (next start, end)
    @discardableResult
    func set(_ a: SettingsChange, server: ServerConnection) async throws -> ServerSettings {
        try await patch(a, server: server)
    }

    /// Set the TMDB key (nil: remove). The key goes only to the server and appears in no log.
    @discardableResult
    func setTMDB(_ key: String?, server: ServerConnection) async -> Bool {
        do {
            _ = try await patch(SettingsChange(tmdbKey: key.map { .set($0) } ?? .delete), server: server)
            tmdbError = nil
            print("TRANSCODER tmdb \(key == nil ? "removed" : "set") -> \(tmdb.map { $0.isSet ? "set" : "empty" } ?? "unknown")")
            return true
        } catch {
            tmdbError = ErrorText.display(error)
            return false
        }
    }

    private func patch(_ a: SettingsChange, server: ServerConnection) async throws -> ServerSettings {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.", status: 409) }
        isSaving = true
        defer { isSaving = false }
        do {
            let e = try await c.json(ServerSettings.self, "PATCH", "/settings", body: a)
            settings = e
            tmdb = TMDBState.off(e)
            settingsState = .present
            settingsError = nil
            print("TRANSCODER settings \(TranscoderText.settingsSummary(e))")
            await loadOverview(server)
            return e
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "manage")
            settingsState = .no_access
            let g = ControlError("no_access", "This access lacks the permission verwalten (\(f.message)).", status: 403,
                                 serverMessage: f.serverMessage, display: String(localized: "Server settings require the manage permission."))
            settingsError = ErrorText.display(g)
            throw g
        } catch {
            settingsError = ErrorText.display(error)
            throw error
        }
    }

    // MARK: Queue all DVDs

    /// Load the preview (POST /jobs/enqueue with probe); creates nothing. With the overview for the estimate.
    @discardableResult
    func loadPreview(_ server: ServerConnection) async throws -> EnqueueResult {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.", status: 409) }
        isPreviewLoading = true
        defer { isPreviewLoading = false }
        enqueueError = nil
        do {
            let e = try await c.json(EnqueueResult.self, "POST", "/jobs/enqueue", body: Enqueue(limit: Self.limit, probe: true))
            preview = e
            if overview == nil { await loadOverview(server) }
            print("TRANSCODER preview possible \(e.possible), new \(e.new), remaining \(e.remaining), skipped \(e.skipped?.count ?? 0)")
            return e
        } catch {
            let f = Self.failure(error, server: server)
            enqueueError = ErrorText.display(f)
            throw f
        }
    }

    /// Enqueue (without probe). The new jobs count as your own (cancel in the list).
    @discardableResult
    func enqueue(_ server: ServerConnection, jobs: TaskStore) async throws -> EnqueueResult {
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.", status: 409) }
        isEnqueueing = true
        defer { isEnqueueing = false }
        enqueueError = nil
        do {
            let e = try await c.json(EnqueueResult.self, "POST", "/jobs/enqueue", body: Enqueue(limit: Self.limit))
            jobs.rememberOwn(e.title.compactMap(\.jobId))
            enqueueText = TranscoderText.result(e)
            preview = nil
            isPreviewOpen = false
            print("TRANSCODER enqueued new \(e.new), remaining \(e.remaining), rejected \(e.rejected.count)")
            return e
        } catch {
            let f = Self.failure(error, server: server)
            enqueueError = ErrorText.display(f)
            throw f
        }
    }

    func closePreview() {
        isPreviewOpen = false
        preview = nil
        enqueueError = nil
    }

    private static func failure(_ error: Error, server: ServerConnection) -> Error {
        guard let f = error as? ControlError else { return error }
        if f.status == 403 {
            server.rememberPermissions(without: "maintain")
            return ControlError("no_access", "This access lacks the permission pflegen (\(f.message)).", status: 403, serverMessage: f.serverMessage,
                                display: String(localized: "Converting requires the permission pflegen (maintain)."))
        }
        if f.status == 404 {
            return ControlError("not_supported", "The server does not support POST /jobs/enqueue.", status: 404,
                                display: String(localized: "The server cannot queue all DVDs at once; each DVD can be converted from its detail page."))
        }
        return f
    }

    // MARK: Control

    func structure(_ e: EnqueueResult) -> JSONValue {
        let s = TranscoderText.estimate(e, overview)
        var o: [String: JSONValue] = [
            "probe": .bool(e.probe), "possible": .whole(e.possible), "new": .whole(e.new), "remaining": .whole(e.remaining),
            "movies": .whole(e.movies), "episodes": .whole(e.episodes), "hours": .number((e.duration / 360).rounded() / 10),
            "text": .text(TranscoderText.result(e)), "lines": .list(TranscoderText.previewLines(e, overview).map { .text($0) }),
            "title": .list(e.title.map { t in
                var o: [String: JSONValue] = ["title_id": .text(t.titleId), "title": .text(t.title)]
                if let a = t.jobId { o["job_id"] = .text(a) }
                if let p = t.space { o["space"] = .whole(p) }
                if let s = t.seriesId { o["series_id"] = .text(s) }
                return .object(o)
            }),
            "rejected": .list(e.rejected.map { a in
                var o: [String: JSONValue] = ["title_id": .text(a.titleId), "reason": .text(ServerMessage.text(a.reasonCode, a.reasonValues, otherwise: a.reason))]
                if let c = a.reasonCode { o["reason_code"] = .text(c) }
                return .object(o)
            }),
            "skipped": .list(TranscoderText.skippedGroups(e).map { g in
                ["reason_code": .text(g.code), "text": .text(g.text), "count": .whole(g.count), "episodes": .whole(g.episodes)]
            }),
        ]
        if let r = s.computeSeconds { o["compute_hours"] = .number((r / 360).rounded() / 10) }
        if let n = s.nights { o["nights"] = .whole(n) }
        if let f = e.nightWindow { o["night_window"] = .text(f) }
        if let f = e.nightWindowOpen { o["night_window_open"] = .bool(f) }
        return .object(o)
    }

    func structure(overview u: JobOverview) -> JSONValue {
        var o: [String: JSONValue] = ["count": .object(u.count.mapValues { .whole($0) }), "video": .object(u.video.mapValues { .whole($0) }),
                                     "started_today": .whole(u.startedToday), "movie_seconds": .number(u.movieSeconds),
                                     "used": .number(Double(u.used)), "lines": .list(TranscoderText.overviewLines(u).map { .text($0) }),
                                     "text": .text(ServerMessage.text(u.messageCode, u.messageValues, otherwise: u.message))]
        if let v = u.nightWindow { o["night_window"] = .text(v) }
        if let v = u.nextStart { o["next_start"] = .text(v) }
        if let v = u.waitingOn { o["waiting_on"] = .text(v) }
        if let v = u.speed { o["speed"] = .number(v) }
        if let v = u.remainingTime { o["remaining_time"] = .number(v) }
        if let v = u.eta { o["eta"] = .text(v) }
        if let v = u.runningSince { o["running_since"] = .text(v) }
        if let v = u.nextDone { o["next_done"] = .text(v) }
        if let v = u.perDay { o["per_day"] = .whole(v) }
        if let v = u.concurrent { o["concurrent"] = .whole(v) }
        if let v = u.spaceEstimated { o["space_estimated"] = .number(Double(v)) }
        // Server session 33: converters of the last 15 minutes, fehlt[] = missing tools (ffmpeg)
        if let l = u.converter {
            o["converter"] = .list(l.map { s in
                var x: [String: JSONValue] = ["name": .text(s.name), "last": .text(s.last), "kinds": .list(s.kinds.map { .text($0.rawValue) }),
                                             "missing": .list((s.missing ?? []).map(JSONValue.text))]
                if let p = s.converter {
                    x["program"] = .text([p.name, p.version].compactMap { $0 }.joined(separator: " "))
                }
                return .object(x)
            })
        }
        if let h = TranscoderText.missingToolHint(u.converter) { o["hint"] = .text(h) }
        return .object(o)
    }

    func structure(settings e: ServerSettings) -> JSONValue {
        var o: [String: JSONValue] = ["conversion_order": .text(e.conversionOrder),
                                     "conversion_night_window": e.conversionNightWindow.map { .text($0) } ?? .null,
                                     "conversion_concurrent": e.conversionConcurrent.map { .whole($0) } ?? .null,
                                     "conversion_per_day": e.conversionsPerDay.map { .whole($0) } ?? .null,
                                     "origin": .object(e.origin.mapValues { .text($0) })]
        if let n = e.nightWindowOpen { o["night_window_open"] = .bool(n) }
        return .object(o)
    }
}

/// Texts about the converter (preview, overview, settings); pure, so control returns the same ones
enum TranscoderText {
    /// "23:00-06:30" -> (from, to, hours)
    static func window(_ s: String?) -> (from: String, to: String, hours: Double)? {
        guard let s else { return nil }
        let parts = s.split(separator: "-").map(String.init)
        guard parts.count == 2, let a = minutes(parts[0]), let b = minutes(parts[1]) else { return nil }
        let duration = b > a ? b - a : b + 24 * 60 - a
        return (parts[0], parts[1], Double(duration) / 60)
    }

    static func minutes(_ s: String) -> Int? {
        let t = s.split(separator: ":")
        guard t.count == 2, let h = Int(t[0]), let m = Int(t[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    static func time(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    /// Processing time of the preview and, with a night window or daily limit, how many nights or days
    static func estimate(duration: Double, new: Int, speed: Double?, nightWindow: String?, concurrent: Int?, perDay: Int?)
        -> (computeSeconds: Double?, nights: Int?) {
        guard let g = speed, g > 0, duration > 0 else {
            // Without a measurement only the daily limit
            if let j = perDay, j > 0, new > 0 { return (nil, Int((Double(new) / Double(j)).rounded(.up))) }
            return (nil, nil)
        }
        let computeTime = duration / g
        let spaces = Double(max(concurrent ?? 1, 1))
        var days: Int?
        if let f = window(nightWindow), f.hours > 0 {
            days = Int((computeTime / spaces / (f.hours * 3600)).rounded(.up))
        }
        if let j = perDay, j > 0, new > 0 {
            days = max(days ?? 0, Int((Double(new) / Double(j)).rounded(.up)))
        }
        return (computeTime, days)
    }

    static func estimate(_ e: EnqueueResult, _ u: JobOverview?) -> (computeSeconds: Double?, nights: Int?) {
        estimate(duration: e.duration, new: e.new, speed: u?.speed, nightWindow: e.nightWindow ?? u?.nightWindow,
                   concurrent: u?.concurrent, perDay: u?.perDay)
    }

    static func hours(_ s: Double) -> String {
        (s / 3600).formatted(.number.precision(.fractionLength(s >= 36000 ? 0 : 1)))
    }

    /// Lines of the preview, as on screen
    static func previewLines(_ e: EnqueueResult, _ u: JobOverview?) -> [String] {
        var z: [String] = []
        if e.new == 0 {
            z.append(String(localized: "No DVD is waiting to be converted."))
        } else {
            z.append(String(localized: "\(e.new) DVD titles: \(e.movies) movies, \(e.episodes) episodes, \(hours(e.duration)) hours of video"))
        }
        let s = estimate(e, u)
        if e.new > 0, let r = s.computeSeconds, let g = u?.speed {
            let slot = g.formatted(.number.precision(.fractionLength(1)))
            z.append(String(localized: "Estimated \(hours(r)) hours of processing (\(slot)× real time, measured on the server)"))
        } else if e.new > 0 {
            z.append(String(localized: "Processing time not yet known: the server has not finished a conversion yet."))
        }
        if let f = window(e.nightWindow ?? u?.nightWindow) {
            if let n = s.nights, e.new > 0 {
                z.append(String(localized: "Conversion runs only in the night window \(f.from) to \(f.to), so about \(n) nights."))
            } else {
                z.append(String(localized: "Conversion runs only in the night window \(f.from) to \(f.to)."))
            }
        } else if let n = s.nights, e.new > 0 {
            z.append(String(localized: "With the daily limit about \(n) days."))
        }
        if e.remaining > 0 {
            z.append(String(localized: "\(e.remaining) remain after that; they will be queued next time."))
        }
        return z
    }

    /// Skipped ones per reason: text (translated, without individual values), number of entries, episodes per sidecar
    static func skippedGroups(_ e: EnqueueResult) -> [(code: String, text: String, count: Int, episodes: Int)] {
        var g: [String: (text: String, count: Int, episodes: Int)] = [:]
        var row: [String] = []
        for u in e.skipped ?? [] {
            let code = u.reasonCode ?? "other"
            if g[code] == nil {
                row.append(code)
                g[code] = (reasonText(code, otherwise: u.reason), 0, 0)
            }
            g[code]!.count += 1
            g[code]!.episodes += u.episodes ?? 0
        }
        return row.map { ($0, g[$0]!.text, g[$0]!.count, g[$0]!.episodes) }
    }

    /// Short reason for the group (without values such as job or path)
    static func reasonText(_ code: String, otherwise: String) -> String {
        switch code {
        case "already_converted": String(localized: "Already converted")
        case "skipped_job_open": String(localized: "Job already queued")
        case "convert_video_only_dvd": String(localized: "MPEG-2 outside a DVD image")
        case "skipped_tech_missing": String(localized: "Disc image not read, video format unknown")
        case "skipped_same_file": String(localized: "Same file as another disc image")
        case "skipped_not_read": String(localized: "Disc image without a version in the catalog")
        case "skipped_disc_image_missing": String(localized: "Disc image missing, only the sidecar file is there")
        default: ServerMessage.text(code, nil, otherwise: otherwise)
        }
    }

    /// One line per skipped item: title or path and reason
    static func skippedLine(_ u: EnqueueResult.Skipped) -> (name: String, reason: String) {
        let name = u.path ?? u.titleId ?? "–"
        return (u.episodes.map { String(localized: "\(name) (\($0) episodes)") } ?? name,
                ServerMessage.text(u.reasonCode, u.reasonValues, otherwise: u.reason))
    }

    static func result(_ e: EnqueueResult) -> String {
        ServerMessage.text(e.messageCode, e.messageValues, otherwise: e.message)
    }

    static func timestamp(_ iso: String) -> String? {
        guard let d = ServerConnection.timestamp(iso) else { return nil }
        let today = Calendar.current.isDateInToday(d), tomorrow = Calendar.current.isDateInTomorrow(d)
        let clock = d.formatted(date: .omitted, time: .shortened)
        if today { return String(localized: "today \(clock)") }
        if tomorrow { return String(localized: "tomorrow \(clock)") }
        return d.formatted(date: .abbreviated, time: .shortened)
    }

    static func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    /// Lines of the overview
    static func overviewLines(_ u: JobOverview) -> [String] {
        var z: [String] = []
        let waiting = u.video["waiting"] ?? 0, running = u.video["running"] ?? 0, done = u.video["done"] ?? 0
        z.append(String(localized: "\(waiting) waiting, \(running) running, \(done) done (\(hours(u.movieSeconds)) hours of video left)"))
        if waiting > 0 || running > 0 {
            if let s = u.nextStart.flatMap(timestamp), waiting > 0 {
                let reason: String? = switch u.waitingOn {
                case "night_window": String(localized: "waiting for the night window")
                case "concurrent": String(localized: "waiting for a free converter")
                case "daily_limit": String(localized: "daily limit reached")
                default: nil
                }
                z.append(reason.map { String(localized: "Next start \(s) (\($0))") } ?? String(localized: "Next start \(s)"))
            }
            // Server session 22: start of the longest-running conversion, end of the next one
            if running > 0, let s = u.runningSince.flatMap(timestamp) { z.append(String(localized: "Conversion running since \(s)")) }
            if running > 0, let f = u.nextDone.flatMap(timestamp) { z.append(String(localized: "Next one done around \(f)")) }
            if let r = u.remainingTime, let g = u.speed {
                z.append(String(localized: "\(hours(r)) hours of processing left at \(g.formatted(.number.precision(.fractionLength(1))))× real time"))
            }
            if let f = u.eta.flatMap(timestamp) { z.append(String(localized: "Expected to finish \(f)")) }
        }
        if let f = window(u.nightWindow) {
            z.append(u.nightWindowOpen == true ? String(localized: "Night window \(f.from) to \(f.to), open now")
                                                 : String(localized: "Night window \(f.from) to \(f.to)"))
        }
        if let j = u.perDay { z.append(String(localized: "Started today: \(u.startedToday) of at most \(j)")) }
        var space = String(localized: "Results use \(bytes(u.used))")
        if let p = u.spaceEstimated, p > 0 { space += ", " + String(localized: "pending jobs need about \(bytes(p))") }
        if let freeSpace = u.freeSpace.map(\.freeSpace).min() { space += ", " + String(localized: "\(bytes(freeSpace)) free") }
        z.append(space)
        z += transcoderLines(u.converter)
        return z
    }

    /// One line per converter of the last 15 minutes (server session 33): "Converter “pi” (cinevia-converter 0.3.0),
    /// last seen today 14:02" and, if it lacks a tool, "missing ffmpeg". Empty if the server reports none.
    static func transcoderLines(_ l: [ConverterStatus]?) -> [String] {
        (l ?? []).map { s in
            let program = [s.converter?.name, s.converter?.version].compactMap { $0 }.joined(separator: " ")
            let who = program.isEmpty ? String(localized: "Converter “\(s.name)”") : String(localized: "Converter “\(s.name)” (\(program))")
            var z = timestamp(s.last).map { String(localized: "\(who), last seen \($0)") } ?? who
            if let f = s.missing, !f.isEmpty { z += " – " + String(localized: "missing \(f.joined(separator: ", "))") }
            return z
        }
    }

    /// Hint why nothing is being converted (server session 33, `converter_without_tool`): nil if no converter
    /// lacks anything or the server does not know the field.
    static func missingToolHint(_ l: [ConverterStatus]?) -> String? {
        let without = (l ?? []).filter { !($0.missing ?? []).isEmpty }
        guard !without.isEmpty else { return nil }
        // Only tesseract (server session 46): the other kinds run, only subtitle recognition does not
        if without.allSatisfy({ $0.missing == ["tesseract"] && !$0.kinds.isEmpty }) {
            let names = without.map { "„\($0.name)“" }.joined(separator: ", ")
            return String(localized: "The converter \(names) is missing tesseract. Converting works; subtitles are only recognised once tesseract is installed on the converter's computer.")
        }
        let tools = Set(without.flatMap { $0.missing ?? [] }).sorted().joined(separator: ", ")
        let names = without.map { "„\($0.name)“" }.joined(separator: ", ")
        return String(localized: "Converter \(names) is missing \(tools). Playback works; audio, DVDs and preview images will only be converted once \(tools) is installed on the server.")
    }

    static func order(_ r: String) -> String {
        switch r {
        case "continue_watching": String(localized: "Started first")
        case "created": String(localized: "By creation")
        default: r
        }
    }

    static func settingsSummary(_ e: ServerSettings) -> String {
        "window \(e.conversionNightWindow ?? "-") order \(e.conversionOrder) concurrent \(e.conversionConcurrent.map(String.init) ?? "-") "
            + "per_day \(e.conversionsPerDay.map(String.init) ?? "-")"
    }
}
