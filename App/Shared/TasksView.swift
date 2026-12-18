import CineviaProtocol
import CineviaControl
import SwiftUI

/// Settings > Jobs: all jobs of the server (GET /jobs, newest first) with kind, title, status,
/// progress, place in the queue, remaining time and message; your own waiting or running ones can be canceled
/// (DELETE /jobs/{id}, permission `maintain`). Polls while the list is open (5 s while jobs are open).
/// Identifiers as in get_view (screen jobs): job:<id>, job_cancel:<id>, job_retry:<id>.
/// Failed ones show the server's message in the app's language (result_inconsistent with the details of the
/// self-check, space_low, dvd_unreadable …) and can be retried after an error or cancellation (permission `maintain`).
/// On devices without MPEG-2, at the top the DVDs that still need converting for this device
/// (`GET /title?conversion=possible`, with count); an entry opens the detail page with the "Have it converted" card.
/// Identifiers: to_transcode (heading), to_transcode:<title>; above them "Convert all DVDs for this device"
/// (dvds_einreihen, sheet `EnqueueSheet`) and the result of the last enqueue (enqueue_result).
/// At the top the queue (`GET /jobs/overview`) and the converter settings (`TranscoderView.swift`).
struct TasksView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @State private var cancel: Job?
    @State private var failure: String?
    @FocusState private var focus: String?

    var body: some View {
        let cache = ui.jobs
        let _ = TasksMeasurement.body()
        List {
            if let m = cache.message ?? failure {
                Text(m).foregroundStyle(Color.warningText).identifier("jobs_message")
            }
            TranscoderOverviewSection()
            if let t = ui.converter.enqueueText {
                Text(t).identifier("enqueue_result")
            }
            if let n = cache.pendingTranscodeCount, n > 0 {
                Section {
                    if server.canMaintain != false {
                        Button("Convert all DVDs for this device …") { preview() }
                            .controllable("dvds_enqueue", focus: $focus)
                    }
                    ForEach(cache.pendingTranscodes, id: \.id) { t in
                        Button { openItem(t.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.name(t))
                                if let j = t.year { Text(String(j)).font(.caption).foregroundStyle(.secondaryText) }
                            }
                        }
                        .controllable("to_transcode:\(t.id)", focus: $focus)
                    }
                    if n > cache.pendingTranscodes.count {
                        Text("and \(n - cache.pendingTranscodes.count) more").font(.callout).foregroundStyle(.secondaryText)
                    }
                } header: {
                    Text("DVDs that need converting for this device (\(n))")
                        .font(.headline).foregroundStyle(.secondaryText)
                        .accessibilityAddTraits(.isHeader)
                        .identifier("to_transcode")
                } footer: {
                    Text("Convert each one on its detail page, or a whole season in the series view.")
                        .font(.caption).foregroundStyle(.secondaryText)
                }
            }
            // Below the DVDs: tvOS only focuses visible rows, the "All DVDs" button should be reachable without scrolling
            TranscoderSettingsSection(focus: $focus)
            switch cache.snapshot {
            case .unknown where cache.list.isEmpty:
                ProgressView()
            case .not_supported:
                Text("The server does not support jobs.").foregroundStyle(.secondaryText)
            default:
                if cache.list.isEmpty, cache.snapshot == .present {
                    Text("No jobs.").foregroundStyle(.secondaryText).identifier("jobs_empty")
                }
                ForEach(cache.list, id: \.id) { a in
                    TaskRow(job: a, name: a.titleId.map { cache.names[$0] ?? $0 }, own: cache.isOwn(a),
                                 canCancel: cache.isOwn(a) && server.canMaintain != false,
                                 canRetry: server.canMaintain != false && TaskText.isRetryable(a), focus: $focus,
                                 cancel: { cancel = a }, retry: { retry(a) })
                }
            }
        }
        .navigationTitle("Jobs")
        .task { await cache.loadTranscodeCandidates(server) }
        .task {
            await ui.converter.loadOverview(server)
            await ui.converter.loadSettings(server)
        }
        .task { await cache.observe(server) { await ui.converter.loadOverviewIfStale(server) } }
        .sheet(isPresented: Binding(get: { ui.converter.isPreviewOpen }, set: { if !$0 { ui.converter.closePreview() } })) {
            EnqueueSheet()
        }
        .onAppear { TasksMeasurement.appeared() }
        .onDisappear { ui.tasksOpen = false; TasksMeasurement.vanished() }
        .confirmationDialog(Text("Cancel job?"), isPresented: Binding(get: { cancel != nil }, set: { if !$0 { cancel = nil } }),
                            titleVisibility: .visible, presenting: cancel) { a in
            Button("Cancel Job", role: .destructive) { abort(a) }.identifier("job_cancel_yes")
            Button("Keep Running", role: .cancel) {}
        } message: { a in
            Text("\(TaskText.kind(a.kind)): \(a.titleId.map { cache.names[$0] ?? $0 } ?? a.id)")
        }
        .focusSync($focus)
    }

    /// Load the preview and show the sheet (the server only counts, creates nothing)
    private func preview() {
        ui.converter.isPreviewOpen = true
        Task { try? await ui.converter.loadPreview(server) }
    }

    /// Episode with series and SxxEyy, otherwise the title
    static func name(_ t: TitleSummary) -> String {
        guard let s = t.series else { return t.title }
        return "\(s.title) \(Series.short(s))"
    }

    /// Detail page of the title (with the "Have it converted" card there); the settings close
    private func openItem(_ id: String) {
        ui.tasksOpen = false
        ui.settings = false
        ui.showTitle(id)
    }

    private func retry(_ a: Job) {
        Task {
            do {
                try await ui.jobs.retry(a.id, server: server)
                failure = nil
            } catch {
                failure = ErrorText.display(error)
            }
        }
    }

    private func abort(_ a: Job) {
        Task {
            do {
                try await ui.jobs.cancel(a.id, server: server)
                failure = nil
            } catch {
                failure = ErrorText.display(error)
            }
        }
    }
}

/// Measure the first opening of the jobs (app session 34: the first build held the main thread for 21 to 57 s, in the
/// sample a render pass that evaluated the jobs view's body again and again; not reproducible afterwards, open items 1m).
/// Per opening: time from the first evaluation of `body` to `onAppear`, how often `body` ran until then and in the 3 s
/// after. Stored in `diagnose.jobs_open`; above 1 s also in the log ("JOBS slow"), so that a
/// recurrence brings along the number of evaluations (loop or one expensive pass) right away.
@MainActor
enum TasksMeasurement {
    private static var beginning: ContinuousClock.Instant?
    private static var appearedAt: ContinuousClock.Instant?
    private static var evaluationCount = 0
    /// Per opening: ms until appearing, evaluations of body until then and in the 3 s after (the first 20)
    private(set) static var openings: [(ms: Int, evaluationCount: Int, following: Int)] = []

    static func body() {
        let now = ContinuousClock.now
        if let e = appearedAt {
            // After appearing: keep counting for 3 s (a render loop shows up here)
            if now - e < .seconds(3), let i = openings.indices.last { openings[i].following += 1 }
            return
        }
        if beginning == nil { beginning = now; evaluationCount = 0 }
        evaluationCount += 1
    }

    static func appeared() {
        guard let b = beginning else { return }
        let ms = Int((ContinuousClock.now - b) / .milliseconds(1))
        if openings.count < 20 { openings.append((ms, evaluationCount, 0)) }
        if ms > 1000 { LaunchArguments.log("JOBS slow: \(ms) ms until appearing, body \(evaluationCount) times") }
        beginning = nil
        appearedAt = .now
    }

    static func vanished() {
        appearedAt = nil
        beginning = nil
    }

    static func json() -> JSONValue {
        .list(openings.map { .object(["ms": .whole($0.ms), "body": .whole($0.evaluationCount), "body_next": .whole($0.following)]) })
    }
}

private struct TaskRow: View {
    let job: Job
    let name: String?
    let own: Bool
    let canCancel: Bool
    let canRetry: Bool
    let focus: FocusState<String?>.Binding
    let cancel: () -> Void
    let retry: () -> Void

    var body: some View {
        let a = job
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(name ?? TaskText.kind(a.kind)).font(.headline)
                Text([TaskText.kind(a.kind), TaskText.status(a.status)].joined(separator: " · ")
                     + (own ? " · " + String(localized: "from this device") : ""))
                    .font(.callout).foregroundStyle(.secondaryText)
                if a.status == .waiting || a.status == .running || a.status == .failure {
                    Text(TaskText.snapshot(a))
                        .foregroundStyle(a.status == .failure ? Color.failure : Color.primary)
                }
                // Self-check of the converter: one line per finding (seam, track, time, value)
                ForEach(Array(TaskText.detailItems(a).enumerated()), id: \.offset) { _, z in
                    Text("• " + z).font(.caption).foregroundStyle(.secondaryText)
                }
                if a.status == .running, let f = a.progress {
                    ProgressView(value: min(max(f, 0), 1))
                        .accessibilityLabel(Text("Progress"))
                        .accessibilityValue(Text(TaskText.percent(f)))
                }
                // Message of the converter (section, time) or of the server; the night-window message is already in the status
                if let m = TaskText.addition(a) {
                    Text(m).font(.caption).foregroundStyle(.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
            #if os(tvOS)
            // Without focusable rows a long list could not be scrolled with the remote
            .focusable()
            #endif
            .identifier("job:\(a.id)")
            if canCancel, a.status == .waiting || a.status == .running {
                // The system red does not quite reach 4.5:1 on iOS (audit "nearly passed"); the app's error color does
                Button("Cancel Job", role: .destructive, action: cancel)
                    .foregroundStyle(Color.failure)
                    .controllable("job_cancel:\(a.id)", focus: focus)
            }
            if canRetry {
                Button("Retry", action: retry)
                    .controllable("job_retry:\(a.id)", focus: focus)
            }
        }
    }
}
