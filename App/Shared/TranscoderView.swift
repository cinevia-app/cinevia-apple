import CineviaProtocol
import CineviaControl
import SwiftUI

/// "Queue" section in Settings > Jobs: `GET /jobs/overview` as lines.
/// Identifiers: transcoder_overview (heading), transcoder_overview:<n>, converter_without_tool (hint).
struct TranscoderOverviewSection: View {
    @Environment(AppUI.self) private var ui

    var body: some View {
        let l = ui.converter
        if l.overviewState == .present, let u = l.overview {
            Section {
                // Server session 33: a converter lacks ffmpeg, which is why the queue is stuck
                if let h = TranscoderText.missingToolHint(u.converter) {
                    Label(h, systemImage: "exclamationmark.triangle").foregroundStyle(Color.warningText)
                        .identifier("converter_without_tool")
                }
                ForEach(Array(TranscoderText.overviewLines(u).enumerated()), id: \.offset) { i, z in
                    Text(z).identifier("transcoder_overview:\(i + 1)")
                }
            } header: {
                Text("Queue").accessibilityAddTraits(.isHeader).identifier("transcoder_overview")
            }
        }
    }
}

/// "Converter" section: night window, order, concurrent, per day. Editable with `manage` (every change
/// immediately `PATCH /settings`), otherwise read-only from the overview. Identifiers: transcoder_settings,
/// transcoder_night_window, transcoder_window_from, transcoder_window_until, transcoder_order, transcoder_concurrent,
/// transcoder_per_tag, transcoder_message.
struct TranscoderSettingsSection: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    let focus: FocusState<String?>.Binding

    static let defaultWindow = "23:00-06:30"
    static let concurrencyChoices = [1, 2, 3, 4, 6, 8]
    static let perDayChoices = [1, 2, 3, 4, 5, 6, 8, 10, 15, 20, 30, 50]

    var body: some View {
        let l = ui.converter
        if l.settingsState == .present, let e = l.settings {
            Section {
                changeable(e)
                if let f = l.settingsError {
                    Text(f).foregroundStyle(Color.warningText).identifier("transcoder_message")
                }
            } header: {
                Text("Converter").accessibilityAddTraits(.isHeader).identifier("transcoder_settings")
            } footer: {
                Text("Applies on the server for all devices, starting with the next job. Running conversions finish.")
            }
        } else if l.overviewState == .present, let u = l.overview {
            Section {
                LabeledContent("Night Window", value: TranscoderText.window(u.nightWindow).map { "\($0.from) – \($0.to)" }
                               ?? String(localized: "any time"))
                    .identifier("transcoder_night_window")
                LabeledContent("At Once", value: u.concurrent.map(String.init) ?? String(localized: "no limit"))
                    .identifier("transcoder_concurrent")
                LabeledContent("Per Day at Most", value: u.perDay.map(String.init) ?? String(localized: "no limit"))
                    .identifier("transcoder_per_day")
            } header: {
                Text("Converter").accessibilityAddTraits(.isHeader).identifier("transcoder_settings")
            } footer: {
                Text("Changing requires an access with the manage permission.")
            }
        }
    }

    @ViewBuilder private func changeable(_ e: ServerSettings) -> some View {
        let f = TranscoderText.window(e.conversionNightWindow)
        Toggle("Convert Only at Night", isOn: Binding(get: { f != nil }, set: { on in
            set(SettingsChange(conversionNightWindow: on ? .set(Self.defaultWindow) : .delete))
        }))
        .controllable("transcoder_night_window", focus: focus)
        .disabled(ui.converter.isSaving)
        if let f {
            let from = TranscoderText.minutes(f.from) ?? 0, to = TranscoderText.minutes(f.to) ?? 0
            Picker("Beginning", selection: Binding(get: { from }, set: { new in
                set(SettingsChange(conversionNightWindow: .set("\(TranscoderText.time(new))-\(f.to)")))
            })) {
                ForEach(Self.halfHours(with: from), id: \.self) { Text(TranscoderText.time($0)).tag($0) }
            }
            .controllable("transcoder_window_from", focus: focus)
            Picker("End", selection: Binding(get: { to }, set: { new in
                set(SettingsChange(conversionNightWindow: .set("\(f.from)-\(TranscoderText.time(new))")))
            })) {
                ForEach(Self.halfHours(with: to), id: \.self) { Text(TranscoderText.time($0)).tag($0) }
            }
            .controllable("transcoder_window_until", focus: focus)
        }
        Picker("Order", selection: Binding(get: { e.conversionOrder }, set: { new in
            set(SettingsChange(conversionOrder: new))
        })) {
            ForEach(["continue_watching", "created"], id: \.self) { Text(TranscoderText.order($0)).tag($0) }
        }
        .controllable("transcoder_order", focus: focus)
        Picker("At Once", selection: Binding(get: { e.conversionConcurrent ?? 0 }, set: { new in
            set(SettingsChange(conversionConcurrent: new == 0 ? .delete : .set(new)))
        })) {
            Text("no limit").tag(0)
            ForEach(Self.choice(Self.concurrencyChoices, with: e.conversionConcurrent), id: \.self) { Text(String($0)).tag($0) }
        }
        .controllable("transcoder_concurrent", focus: focus)
        Picker("Per Day at Most", selection: Binding(get: { e.conversionsPerDay ?? 0 }, set: { new in
            set(SettingsChange(conversionsPerDay: new == 0 ? .delete : .set(new)))
        })) {
            Text("no limit").tag(0)
            ForEach(Self.choice(Self.perDayChoices, with: e.conversionsPerDay), id: \.self) { Text(String($0)).tag($0) }
        }
        .controllable("transcoder_per_day", focus: focus)
    }

    /// 00:00 to 23:30 in half hours, plus the current value if it lies in between
    static func halfHours(with current: Int) -> [Int] {
        var l = Array(stride(from: 0, to: 24 * 60, by: 30))
        if !l.contains(current) { l.append(current); l.sort() }
        return l
    }

    static func choice(_ l: [Int], with current: Int?) -> [Int] {
        guard let a = current, !l.contains(a) else { return l }
        return (l + [a]).sorted()
    }

    private func set(_ a: SettingsChange) {
        Task { try? await ui.converter.set(a, server: server) }
    }
}

/// "Convert all DVDs for this device" sheet: the server's preview (probe) with numbers, estimate, night window and
/// the skipped DVDs; "Have it converted" enqueues. Identifiers: enqueue_preview, enqueue_line:<n>,
/// enqueue_skipped:<code>, enqueue_confirm, enqueue_cancel, enqueue_message.
struct EnqueueSheet: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @FocusState private var focus: String?
    @State private var details = false

    var body: some View {
        let l = ui.converter
        NavigationStack {
            List {
                if l.isPreviewLoading && l.preview == nil {
                    ProgressView()
                }
                if let f = l.enqueueError {
                    Text(f).foregroundStyle(Color.warningText).identifier("enqueue_message")
                }
                if let e = l.preview {
                    Section {
                        ForEach(Array(TranscoderText.previewLines(e, l.overview).enumerated()), id: \.offset) { i, z in
                            Text(z).identifier("enqueue_line:\(i + 1)")
                        }
                    }
                    if e.new > 0 {
                        Section {
                            Button { confirm() } label: {
                                if l.isEnqueueing { ProgressView() } else { Text("Convert \(e.new) DVD titles") }
                            }
                            .disabled(l.isEnqueueing)
                            .controllable("enqueue_confirm", focus: $focus)
                        } footer: {
                            Text("The server converts each DVD to H.264 once; this device then plays the converted version. Individual jobs can be cancelled in the list.")
                        }
                    }
                    let groups = TranscoderText.skippedGroups(e)
                    if !groups.isEmpty {
                        Section {
                            ForEach(groups, id: \.code) { g in
                                LabeledContent(g.text, value: g.episodes > 0 ? String(localized: "\(g.count) (\(g.episodes) episodes)") : String(g.count))
                                    .identifier("enqueue_skipped:\(g.code)")
                            }
                            Button(details ? "Hide Details" : "Show Details") { details.toggle() }
                                .controllable("enqueue_single", focus: $focus)
                            if details {
                                ForEach(Array((e.skipped ?? []).prefix(200).enumerated()), id: \.offset) { _, u in
                                    let z = TranscoderText.skippedLine(u)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(z.name)
                                        Text(z.reason).font(.caption).foregroundStyle(.secondaryText)
                                    }
                                    .accessibilityElement(children: .combine)
                                    #if os(tvOS)
                                    .focusable()
                                    #endif
                                }
                            }
                        } header: {
                            Text("Not Included").accessibilityAddTraits(.isHeader)
                        } footer: {
                            Text("This explains why fewer DVDs are converted than there are in the folder.")
                        }
                    }
                    if !e.rejected.isEmpty {
                        Section {
                            ForEach(e.rejected, id: \.titleId) { a in
                                LabeledContent(a.titleId, value: ServerMessage.text(a.reasonCode, a.reasonValues, otherwise: a.reason))
                            }
                        } header: {
                            Text("Not Possible").accessibilityAddTraits(.isHeader)
                        }
                    }
                }
            }
            .navigationTitle("Convert All DVDs")
            .identifier("enqueue_preview")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { l.closePreview() }
                        .identifier("enqueue_cancel")
                }
            }
            .focusSync($focus)
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
        #endif
    }

    private func confirm() {
        Task {
            let l = ui.converter
            guard let e = try? await l.enqueue(server, jobs: ui.jobs) else { return }
            ui.titleList.setTranscoding(Set(e.title.map(\.titleId)), .waiting)
            await ui.jobs.load(server)
            await ui.jobs.loadTranscodeCandidates(server)
            await l.loadOverview(server)
        }
    }
}
