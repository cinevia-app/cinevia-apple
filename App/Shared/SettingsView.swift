import CoreImage.CIFilterBuiltins
import CineviaEngine
import CineviaControl
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// App settings and "API & MCP" (control). Same on macOS, iOS and tvOS; tvOS shows the
/// pairing large with a QR code (URL with fingerprint), because nobody copies text by hand there.
struct SettingsView: View {
    @Environment(AppUI.self) private var ui
    @Environment(AppSettings.self) private var settings
    @Environment(ControlHub.self) private var hub
    @Environment(ServerConnection.self) private var server

    var body: some View {
        NavigationStack(path: Binding(get: { SettingsDestination.path(ui) }, set: { SettingsDestination.set($0, ui) })) {
            if ui.profile.isChild { ChildSettings().toolbar { done } } else { form }
        }
        // "Show instructions": the card above the settings (the main view is currently presenting them)
        .setupCard(active: ui.settings)
        .task { ui.setup.check() }
        // Rules stay unlocked only while the settings are open
        .onDisappear {
            ui.kidsOpen = false
            Task { await ui.profile.kids.lock(server: server) }
        }
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { ui.settings = false }
        }
    }

    private var form: some View {
            Form {
                ProfileLine()
                InviteSection()
                KidsSection()
                PlaybackSection()
                SetupSection()
                PerformanceSection()
                // With the kids area the limit belongs to the child; an existing one of this device stays reachable
                if ui.profile.kids.area == nil || ui.approval.pinSet { AgeRatingSection() }
                SubtitleSettings()
                #if os(iOS)
                RemoteSettings()
                #endif
                ControlSection()
                ServerSection()
                AccessGrantsSection()
                NewAccessSection()
                CertificateSection()
                if Services.isFeedbackAvailable {
                    Section { FeedbackRow() }
                }
                Section("Help") { HelpLinks() }
                AboutSection()
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Settings")
            // Value-based: one path built from the UI switches instead of four `navigationDestination(isPresented:)`.
            // With those, the app hung for 5 to 57 s under load the first time a destination opened in the sheet: the
            // layout pass reissued the navigation request again and again and reinserted the destination each time
            // (offen.md 1m)
            .navigationDestination(for: SettingsDestination.self) { z in
                switch z {
                case .jobs: TasksView()
                case .unplayable: UnplayableView()
                case .damaged: DamagedView()
                case .serverPage: ServerPageView()
                case .serverPicker: ServerPickerView()
                case .kids: KidsPage()
                case .performance: PerformanceView()
                case .performanceExport: PerformanceExportView()
                }
            }
            .toolbar {
                done
            }
    }
}

/// Pages below the settings. What is open is whatever the UI switches say (`tasksOpen`, `unplayable.open`,
/// `serverPage.open`, `serverPicker.open`; control and buttons still set only these); the path is built from them,
/// and Back (swipe, arrow) resets the switch.
enum SettingsDestination: Hashable {
    case jobs, unplayable, damaged, serverPage, serverPicker, kids, performance, performanceExport

    @MainActor static func path(_ o: AppUI) -> [SettingsDestination] {
        // A child's settings have no pages below them
        guard !o.profile.isChild else { return [] }
        var p: [SettingsDestination] = []
        if o.serverPicker.open { p.append(.serverPicker) }
        if o.serverPage.open { p.append(.serverPage) }
        if o.tasksOpen { p.append(.jobs) }
        if o.unplayable.open { p.append(.unplayable) }
        if o.damaged.open { p.append(.damaged) }
        if o.kidsOpen { p.append(.kids) }
        if o.performance.open { p.append(.performance) }
        if o.performance.open, o.performance.exportOpen { p.append(.performanceExport) }
        return p
    }

    @MainActor static func set(_ p: [SettingsDestination], _ o: AppUI) {
        if o.tasksOpen != p.contains(.jobs) { o.tasksOpen = p.contains(.jobs) }
        if o.unplayable.open != p.contains(.unplayable) { o.unplayable.open = p.contains(.unplayable) }
        if o.damaged.open != p.contains(.damaged) { o.damaged.open = p.contains(.damaged) }
        if o.serverPage.open != p.contains(.serverPage) { o.serverPage.open = p.contains(.serverPage) }
        if o.serverPicker.open != p.contains(.serverPicker) { o.serverPicker.open = p.contains(.serverPicker) }
        if o.kidsOpen != p.contains(.kids) { o.kidsOpen = p.contains(.kids) }
        if o.performance.open != p.contains(.performance) { o.performance.open = p.contains(.performance) }
        if o.performance.exportOpen != p.contains(.performanceExport) { o.performance.exportOpen = p.contains(.performanceExport) }
    }
}

/// About: version of the app and the server (GET /server, once per opening, available without a token)
struct AboutSection: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui

    var body: some View {
        Section("About") {
            LabeledContent(Product.name, value: Product.version)
                .identifier("over_app_version")
            if let e = server.entered {
                LabeledContent(e.name, value: ServerPageStore.aboutText(ui.serverPage.info) ?? "–")
                    .identifier("over_server_version")
            }
        }
        .task(id: server.entered?.address) {
            if server.paired, ui.serverPage.info == nil { await ui.serverPage.loadServer(server) }
        }
    }
}

private struct PlaybackSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(PlaybackEngine.self) private var engine

    var body: some View {
        @Bindable var e = settings
        Section("Playback") {
            Toggle("Play Immediately", isOn: $e.autoplay)
                .identifier("app.autoplay")
            Toggle("Autoplay Next Episode", isOn: $e.nextEpisode)
                .identifier("app.next_episode")
            Picker("Skip Interval", selection: $e.skipStep) {
                ForEach(Array(Set([5, 10, 15, 30, 60, settings.skipStep])).sorted(), id: \.self) { Text("\($0) s").tag($0) }
            }
            .identifier("app.seek_step")
            Toggle("Match Frame Rate", isOn: $e.matchFrameRate)
                .identifier("app.frame_rate_adjust")
            Text("During playback the display runs at a multiple of the film's frame rate (for example 100 Hz for 25 frames/s), so every frame stays on screen equally long. On Apple TV, “Match Frame Rate” must also be on in the system settings.")
                .font(.caption).foregroundStyle(.secondaryText)
            #if os(macOS)
            if e.matchFrameRate {
                Toggle("Switch Display in Full Screen", isOn: $e.switchDisplay)
                    .identifier("app.display_toggle")
                Text("In a window, the Mac's display keeps its own rate. In full screen, the app switches to a matching fixed rate (such as 50 Hz for 25 frames/s) and back when you leave.")
                    .font(.caption).foregroundStyle(.secondaryText)
            }
            #endif
            if e.matchFrameRate, engine.videoFormat != nil {
                // Diagnostic display: what the current playback is asking for
                Text(MatchFrameRate.shared.line(measuredHz: HUDMeasurement.shared.displayHz))
                    .font(.caption).foregroundStyle(.secondaryText)
                    .identifier("app.frame_rate_adjust.state")
            }
            Picker("Audio Language", selection: $e.audioLang) {
                ForEach(Self.languages(settings.audioLang), id: \.self) {
                    Text($0.isEmpty ? Self.systemDefault : LanguageName.text($0)).tag($0)
                }
            }
            .identifier("app.audio_language")
            Picker("Subtitles", selection: $e.subtitleLanguage) {
                Text("Off (forced only)").tag("")
                Text("In the system language when the audio differs").tag(AppSettings.systemSubtitleSetting)
                ForEach(Self.languages(settings.subtitleLanguage).filter { !$0.isEmpty && $0 != AppSettings.systemSubtitleSetting },
                        id: \.self) { Text(LanguageName.text($0)).tag($0) }
            }
            .identifier("app.subtitle_language")
        }
        Section {
            Picker("Start Page", selection: $e.startPage) {
                // "continue_watching" (up to build 12 under its old German name) counts as Start
                Text("Start").tag(e.startPage == "continue_watching" ? "continue_watching" : "start")
                Text("Movies").tag("movies")
                Text("Shows").tag("series")
                Text("Collection").tag("library")
            }
            .identifier("app.home")
            Toggle("Diagnostics", isOn: $e.diagnosis)
                .identifier("app.diagnose")
            if e.diagnosis || e.decodeAudioInApp {
                Toggle("Decode Dolby Digital in the app", isOn: $e.decodeAudioInApp)
                    .identifier("app.audio_pcm")
            }
        } header: {
            Text("General")
        } footer: {
            Text("Diagnostics shows technical details during playback (format, decoder, buffer) and writes them to the app log.")
            if e.diagnosis || e.decodeAudioInApp {
                Text("Decode Dolby Digital in the app hands the system decoded audio instead of Dolby frames. For comparison when the sound crackles; applies from the next playback.")
            }
        }
        if e.diagnosis {
            SmoothingSection()
            Section {
                Toggle("Check picture edges", isOn: Bindable(FrameEdgesCheck.shared).active)
                    .identifier("app.frame_edges")
                Toggle("Playback metrics", isOn: $e.measuredValues)
                    .identifier("app.metrics")
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("During playback, shows a frame exactly at the edges of the picture, arrows on all four sides and the measurements. The picture can be moved, shrunk and enlarged; “Save” keeps the correction for all playback on this device if the screen crops the edges.")
                Text("Playback metrics shows network, buffers, demuxer, stalls and dropped frames in the top right corner, updated every second.")
            }
        }
        // Overscan compensation per device (task Engine 36): visible and resettable as long as one is saved,
        // even without diagnostics
        if !FrameEdgesCheck.shared.saved.isStandard {
            PictureCompensationSection()
        }
    }

    /// Choices: system language (empty), the most common languages and the selected one, as ISO 639-2/B
    static func languages(_ selected: String) -> [String] {
        var l = ["", "ger", "eng", "fre", "spa", "ita"]
        if !selected.isEmpty, !l.contains(selected) { l.append(selected) }
        return l
    }

    /// "Same as System (German)"
    static var systemDefault: String {
        let s = AppSettings.systemLanguage()
        let n = Locale.current.localizedString(forLanguageCode: Language.short(s)) ?? s
        return s.isEmpty ? String(localized: "Same as System") : String(localized: "Same as System (\(n))")
    }

    static func name(_ w: SmoothingPreference) -> String {
        switch w {
        case .automatic: String(localized: "Automatic")
        default: name(w.fixed ?? .off)
        }
    }

    static func name(_ g: Smoothing) -> String {
        switch g {
        case .off: String(localized: "Off")
        case .lowLatency: String(localized: "Interpolated frames (fast)")
        case .highQuality: String(localized: "Interpolated frames (high quality)")
        }
    }
}

/// Saved overscan compensation of this device (task Engine 36): what applies, and "Reset" at any time
private struct PictureCompensationSection: View {
    private var p: FrameEdgesCheck { .shared }

    var body: some View {
        Section {
            LabeledContent("Picture adjustment", value: FrameEdgesCheck.text(p.saved))
                .identifier("app.frame_compensation")
            Button("Reset picture adjustment") { p.reset() }
                .identifier("app.frame_compensation_reset")
        } header: {
            Text("Picture")
        } footer: {
            Text("Saved under “Check picture edges”. Applies to all playback on this device; after a reset the picture fills the screen exactly again.")
        }
    }
}

/// Motion smoothing under diagnostics (task Engine 18): no switch in the settings, the app chooses on its own.
/// Here only the expert choice and what the automatic mode chose, with the reason and the test of this device.
private struct SmoothingSection: View {
    @Environment(PlaybackEngine.self) private var engine
    private var service: SmoothingService { .shared }

    var body: some View {
        Section {
            Picker("Motion Smoothing", selection: Binding(get: { service.wish }, set: { service.setPreference($0) })) {
                ForEach(SmoothingPreference.allCases.filter { $0.fixed.map(FrameRateConverter.available) ?? true }, id: \.self) { w in
                    Text(PlaybackSection.name(w)).tag(w)
                }
            }
            .identifier("app.smoothing")
            if let e = engine.smoothingDecision {
                // Reason and test are technical details from the engine (German, like the log)
                LabeledContent("Chosen", value: PlaybackSection.name(e.mode))
                    .identifier("app.smoothing.selected")
                Text(verbatim: e.reason).font(.caption).foregroundStyle(.secondaryText)
                if engine.smoothingIdle {
                    Text("Paused: the device could not keep up; playback continues at the original frame rate.")
                        .font(.caption).foregroundStyle(Color.warningText)
                }
                if let p = engine.smoothingProblem {
                    Text(verbatim: p).font(.caption).foregroundStyle(Color.warningText)
                }
            }
            if service.running {
                Text("Smoothing test running …").font(.caption).foregroundStyle(.secondaryText)
            } else if let p = service.probe {
                ForEach(Array(p.items.enumerated()), id: \.offset) { _, z in
                    Text(verbatim: "\(z.mode) \(z.resolutionClass): " + (z.msMean.map { String(format: "%.1f ms", $0) } ?? (z.reason ?? "-"))
                         + (z.msRunning.map { String(format: " (playback %.1f ms)", $0) } ?? ""))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondaryText)
                }
            }
            Button("Run Smoothing Test Again") { service.startProbe() }
                .disabled(service.running)
                .identifier("app.smoothing.probe")
        } header: {
            Text("Motion Smoothing")
        } footer: {
            Text("The app chooses smoothing on its own, based on a test of this device and the resolution and format of the film. Here you can fix it for comparison.")
        }
    }
}

private struct ControlSection: View {
    @Environment(ControlHub.self) private var hub
    @State private var portText = ""

    var body: some View {
        @Bindable var z = hub
        Section {
            Toggle("Allow remote control from iPhone and iPad", isOn: $z.remote)
                .identifier("control.remote")
            if hub.remote, hub.active, !hub.lan {
                Text("For this, “On the local network” has to be on.").font(.caption).foregroundStyle(Color.warningText)
            }
            Toggle("Control via API and MCP", isOn: $z.active)
            Toggle("On the local network (HTTPS, Bonjour)", isOn: $z.lan)
            #if os(tvOS)
            LabeledContent("Port", value: "\(hub.port) (HTTPS \(hub.port + 1))")
            #else
            LabeledContent("Port") {
                TextField("47811", text: $portText)
                    .onSubmit { if let p = UInt16(portText), p >= 1024 { hub.port = p } else { portText = "\(hub.port)" } }
                    .frame(maxWidth: 100)
                    .multilineTextAlignment(.trailing)
            }
            #endif
            LabeledContent("Status", value: status)
            if let f = hub.state.failure { Text(f).foregroundStyle(Color.failure) }
            ForEach(hub.mcpAddresses, id: \.self) { a in
                LabeledContent("MCP") { Text(a).isSelectable().monospaced() }
            }
            if hub.testMode { Text("Test mode (launch arguments): nothing is saved.").foregroundStyle(Color.warningText) }
        } header: {
            Text("API & MCP")
        } footer: {
            Text("REST at /api/v2 (description: /api/v2/docs), MCP at /mcp. New devices pair with a PIN; the PIN appears here on screen.")
        }
        .onAppear { portText = "\(hub.port)" }
        if let k = hub.pendingPairing {
            Section("Pairing") { PairingCard(open: k) }
        } else if hub.active, hub.state.lanPort != nil, let url = hub.pairingURL {
            Section("Pair") {
                HStack(alignment: .top, spacing: 24) {
                    QRCode(text: url).frame(width: QRCode.size, height: QRCode.size)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Address and fingerprint for a new device. The PIN appears as soon as it asks.")
                        Text(url).font(.caption).monospaced().isSelectable()
                    }
                }
            }
        }
    }

    private var status: String {
        guard hub.active else { return String(localized: "off") }
        let z = hub.state
        guard z.running else { return String(localized: "does not start") }
        var parts: [String] = []
        if let p = z.loopbackPort { parts.append("HTTP 127.0.0.1:\(p)") }
        if let p = z.lanPort { parts.append("HTTPS :\(p)") }
        return parts.joined(separator: ", ")
    }
}

/// Library server: set up, paired, server path. Setting up and pairing (still) go through
/// the tools connect_server and pair_server.
private struct ServerSection: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppSession.self) private var session
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppUI.self) private var ui
    @Environment(DevicePath.self) private var method

    var body: some View {
        Section {
            if let e = server.entered {
                LabeledContent("Server", value: e.name)
                LabeledContent("Address") { Text(e.address).monospaced().isSelectable() }
                LabeledContent("Paired", value: server.paired
                               ? e.deviceID.map { String(localized: "yes (\($0))") } ?? String(localized: "yes") : String(localized: "no"))
                LabeledContent("Commands via the server", value: method.status.display)
                if let f = method.lastError { Text(f).font(.caption).foregroundStyle(Color.warningText) }
                if let b = method.lastCommand { LabeledContent("Last command", value: b) }
                if let n = e.tokenName { LabeledContent("Access", value: n) }
                if let r = e.permissions {
                    LabeledContent("Permissions", value: server.permissionsSource == .fallback
                                   ? String(localized: "\(r.joined(separator: ", ")) (from pairing, the server does not support GET /me)")
                                   : r.joined(separator: ", "))
                }
                if let f = e.fingerprint { LabeledContent("Key") { Text(f).font(.caption).monospaced().isSelectable() } }
                if server.paired {
                    Button("Server Status …") { ui.serverPage.open = true }
                        .identifier("server_state_open")
                    Button("Jobs …") { ui.tasksOpen = true }
                        .identifier("jobs")
                    Button(ui.unplayable.count.map { String(localized: "Not playable (\($0)) …") } ?? String(localized: "Not playable …")) {
                        ui.unplayable.open = true
                    }
                    .identifier("not_playable_open")
                    // Count once per launch (one request), afterwards when the page opens
                    .task { if ui.unplayable.snapshot == .unknown { await ui.unplayable.load(server) } }
                    Button(ui.damaged.count.map { String(localized: "Read again (\($0)) …") } ?? String(localized: "Read again …")) {
                        ui.damaged.open = true
                    }
                    .identifier("damaged_open")
                    .task { if ui.damaged.snapshot == .unknown { await ui.damaged.load(server) } }
                }
                if server.isDemo {
                    // Demo mode (DemoMode.swift): back to first launch, connect your own server
                    Button("End Demo") {
                        if session.playing { session.closeNow(engine: engine) }
                        server.disconnect()
                        ui.clearLibrary()
                        ui.settings = false
                        ui.path = [.server]
                        server.startSearch()
                    }
                    .identifier("demo_quit")
                }
                // Server picker (stage A): all paired servers with status light, switch, remove, pair another
                Button(server.further.isEmpty ? String(localized: "Choose Server …")
                       : String(localized: "Choose Server (\(server.pairedEntries.count)) …")) {
                    ui.serverPicker.open = true
                }
                .identifier("server_choice_open")
                if !server.paired {
                    Button("Choose Another Server …") {
                        ui.addServer(server)
                    }
                    .identifier("server_switch")
                }
            } else {
                Text("No server set up.").foregroundStyle(.secondaryText)
                Button("Find Server …") {
                    ui.settings = false
                    ui.path = [.server]
                    server.startSearch()
                }
                .identifier("server_switch")
            }
        } header: {
            Text("Library Server")
        } footer: {
            Text("When paired, the app accepts commands via the server while it is in the foreground.")
        }
    }
}

private struct AccessGrantsSection: View {
    @Environment(ControlHub.self) private var hub

    var body: some View {
        Section("Paired Clients and Access") {
            if hub.accessGrants.isEmpty { Text("None yet.").foregroundStyle(.secondaryText) }
            ForEach(hub.accessGrants) { z in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(z.name).font(.headline)
                        Spacer()
                        if z.role == .remote {
                            Text(z.role.display).foregroundStyle(.secondaryText)
                        } else {
                            Picker("Role", selection: Binding(get: { z.role }, set: { hub.setRole(z.id, $0) })) {
                                ForEach(Role.allCases, id: \.self) { Text($0.display).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .disabled(z.origin == "start")
                        }
                        Button("Revoke", role: .destructive) { revoke = z }
                            .disabled(z.origin == "start")
                    }
                    Text(line(z)).font(.caption).foregroundStyle(expiresSoon(z) ? Color.warningText : Color.secondaryText)
                }
            }
        }
        .confirmationDialog("Revoke access?", isPresented: Binding(get: { revoke != nil }, set: { if !$0 { revoke = nil } }),
                            presenting: revoke) { z in
            Button("Revoke \(z.name)", role: .destructive) { hub.revoke(z.id) }
        } message: { z in
            Text("The token of \(z.name) stops working immediately; the client has to pair again.")
        }
    }

    @State private var revoke: AccessGrant?

    private static func origin(_ h: String) -> String {
        switch h {
        case "pairing": String(localized: "paired")
        case "app": String(localized: "created in the app")
        case "start": String(localized: "launch argument")
        default: h
        }
    }

    /// Expires within the next 14 days or has expired (the client should call token_erneuern).
    private func expiresSoon(_ z: AccessGrant) -> Bool {
        z.expiry.map { $0.timeIntervalSinceNow < 14 * 86_400 } ?? false
    }

    private func line(_ z: AccessGrant) -> String {
        var parts = [Self.origin(z.origin), String(localized: "since \(z.created.formatted(date: .abbreviated, time: .omitted))")]
        if let a = z.expiry {
            parts.append(a < Date() ? String(localized: "expired") : String(localized: "up to \(a.formatted(date: .abbreviated, time: .omitted))"))
        }
        if let n = hub.usage(z.id) {
            let scheduled_at = n.last.formatted(date: .omitted, time: .shortened)
            parts.append(n.address.map { String(localized: "last \(scheduled_at) from \($0)") } ?? String(localized: "last \(scheduled_at)"))
        }
        return parts.joined(separator: " · ")
    }
}

private struct NewAccessSection: View {
    @Environment(ControlHub.self) private var hub
    @State private var name = "Claude Code"
    @State private var role = Role.control
    @State private var token: String?
    @State private var failure: String?

    var body: some View {
        Section {
            TextField("Name", text: $name)
            Picker("Role", selection: $role) {
                ForEach(Role.allCases, id: \.self) { Text($0.display).tag($0) }
            }
            Button("Create Token") {
                do {
                    token = try hub.generateToken(name: name.isEmpty ? String(localized: "Access") : name, role: role, days: 365)
                    failure = nil
                } catch {
                    failure = ErrorText.display(error)
                }
            }
            if let failure { Text(failure).foregroundStyle(Color.failure) }
            if let token {
                Text("Visible only now:").font(.caption)
                Text(token).monospaced().isSelectable()
                Text("Command for Claude Code").font(.caption)
                ForEach(hub.claudeCommands(token: token), id: \.self) { command in
                    Text(command).font(.caption).monospaced().isSelectable()
                    #if !os(tvOS)
                    Button("Copy") { copy(command) }
                    #endif
                }
                if hub.claudeHint != nil, let f = hub.fingerprintDisplay {
                    Text("HTTPS: The certificate is self-signed. Save it under “Certificate” as \(Product.serviceName).pem and compare the fingerprint (SHA-256 \(f), also at /api/v2/health). Without the file, Claude Code reports DEPTH_ZERO_SELF_SIGNED_CERT.").font(.caption).foregroundStyle(.secondaryText) }
            }
        } header: {
            Text("New Access")
        } footer: {
            Text("read: query only · control: playback and interface · manage: also server, settings, access.")
        }
    }

    #if !os(tvOS)
    private func copy(_ s: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #else
        UIPasteboard.general.string = s
        #endif
    }
    #endif
}

private struct CertificateSection: View {
    @Environment(ControlHub.self) private var hub
    @State private var confirm = false

    var body: some View {
        if let f = hub.fingerprintDisplay {
            Section {
                Text(f).font(.caption).monospaced().isSelectable()
                #if !os(tvOS)
                if let pem = hub.certificatePEM {
                    ShareLink("Share Certificate (PEM)", item: pem)
                }
                #endif
                Button("Renew Certificate") { confirm = true }
                    .identifier("certificate_renew")
                    .alert("Renew the certificate?", isPresented: $confirm) {
                        Button("Renew", role: .destructive) { Task { await hub.renewCertificate() } }.identifier("certificate_renew_confirm")
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Remotes and control devices paired with this device have to be paired again. This cannot be undone.")
                    }
            } header: {
                Text("Certificate (SHA-256)")
            } footer: {
                Text("After renewing, paired devices have to accept the new fingerprint.")
            }
        }
    }
}

/// PIN shown large on screen while a pairing is pending; everywhere in the app.
struct PairingHint: View {
    #if os(tvOS)
    @Environment(ControlHub.self) private var hub
    #endif
    let open: Pairing.Open

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
            PairingCard(open: open, takesFocus: true)
                .padding(40)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                .padding()
        }
        #if os(tvOS)
        // The page behind is off meanwhile (MainView): the remote reaches Cancel, Menu does the same
        .focusSection()
        .onExitCommand { hub.cancelPairing() }
        #endif
    }
}

struct PairingCard: View {
    @Environment(ControlHub.self) private var hub
    let open: Pairing.Open
    /// Over the whole app; in the settings the card is one row among others
    var takesFocus = false
    #if os(tvOS)
    @FocusState private var isCancelFocused: Bool
    #endif

    var body: some View {
        VStack(spacing: 16) {
            // Says which kind of access the code gives
            Text(open.role == .remote ? "\(open.deviceName) wants to be the remote control for this device."
                 : "\(open.deviceName) (\(open.platform)) wants to control this device.")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(open.pin.map { String($0) }.joined(separator: " "))
                .font(.system(size: pinSize, weight: .bold, design: .monospaced))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .accessibilityLabel("PIN \(open.pin.map { String($0) }.joined(separator: " "))")
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let rest = max(0, Int(open.validUntil.timeIntervalSince(context.date)))
                Text("Valid for \(TimeFormat.text(Double(rest))) · failed attempts \(open.failedAttempts) of \(Pairing.maxFailedAttempts)")
                    .font(.caption)
                    .monospacedDigit()
            }
            // Playback only: the long fingerprint would be more confusing than useful here
            if open.role != .remote, let f = hub.fingerprintDisplay {
                Text("Fingerprint \(f)").font(.caption2).monospaced().multilineTextAlignment(.center)
            }
            Button("Cancel", role: .cancel) { hub.cancelPairing() }
                .identifier("pairing_cancel")
                #if os(tvOS)
                .focused($isCancelFocused)
                .task { if takesFocus { isCancelFocused = true } }
                #endif
        }
    }

    @ScaledMetric(relativeTo: .largeTitle) private var pinSize: CGFloat = Self.pinBaseSize

    static var pinBaseSize: CGFloat {
        #if os(tvOS)
        120
        #else
        56
        #endif
    }
}

/// QR code via CoreImage (no package).
struct QRCode: View {
    let text: String
    /// "L" for long texts on a screen: fewer, larger squares
    var correction = "M"

    static var size: CGFloat {
        #if os(tvOS)
        320
        #else
        160
        #endif
    }

    var body: some View {
        if let image = Self.image(text, correction: correction) {
            Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
        }
    }

    static func image(_ text: String, correction: String = "M") -> CGImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = correction
        guard let ci = f.outputImage else { return nil }
        return CIContext().createCGImage(ci, from: ci.extent)
    }
}

extension View {
    /// Text selectable where that exists (not tvOS).
    @ViewBuilder func isSelectable() -> some View {
        #if os(tvOS)
        self
        #else
        textSelection(.enabled)
        #endif
    }
}
