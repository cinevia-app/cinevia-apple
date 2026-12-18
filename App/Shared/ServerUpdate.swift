import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// Settings ▸ Server Status ▸ Update (task Engine 19, item 3; server session 32, submodule e460019):
// - Every access grant sees `update_available` from `GET /server` (row "Update: Version … available").
// - With permission `manage`: `GET /update` (channel, last checked, available version with date and note,
//   method), "Check Now" (`POST /update/check`) and "Install …" after confirmation
//   (`POST /update/install` with the offered version). The page reads the progress every 2 s from
//   `GET /update` (the app has no event stream; `update.changed` reports the same); during the restart
//   the server is briefly gone, the page waits up to 15 minutes and then reads `GET /server` again (new version).
// - Consideration for viewers (server session 42, task Engine 26 item 3): if playback is running, the server waits up
//   to 10 minutes (step `waitFor` with `waiting_until`) and then gives up (`reason: stream_running`, further attempts
//   `409 stream_running`). The page then offers "Install despite running playback …", only after confirmation
//   (`despite_stream`); the server announces the restart to all viewers (Restart.swift).
// - `setup: open`: notice with the address of the web setup (`<address>/#/setup`).

extension ServerPageStore {
    static let updateInterval: Duration = .seconds(2)
    static let updateDeadline: TimeInterval = 15 * 60

    func loadUpdate(_ server: ServerConnection) async {
        guard let c = server.client else { return }
        // Server without self-update (capabilities): do not even ask
        guard capabilities.supports(.update) else { update = nil; updateStatus = .not_supported; return }
        guard server.canManage != false else { updateStatus = .no_access; return }
        do {
            let a = try await c.json(Update.self, "GET", "/update")
            update = a
            updateStatus = .present
            updateNotice = nil
            if a.state == .running, updateTracking == nil { trackUpdate(server) }
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "manage")
            updateStatus = .no_access
        } catch let f as ControlError where ServerCapabilities.isRouteUnknown(f) {
            notAvailable(.update)
            update = nil
            updateStatus = .not_supported
        } catch {
            if update == nil { updateStatus = .failure }
            updateNotice = ErrorText.display(error)
        }
    }

    /// Read the release list now (`POST /update/check`)
    func checkForUpdate(_ server: ServerConnection) async {
        guard let c = server.client, !updateInProgress, capabilities.supports(.update) else { return }
        updateInProgress = true
        defer { updateInProgress = false }
        do {
            update = try await c.json(Update.self, "POST", "/update/review")
            updateStatus = .present
            updateNotice = nil
            await loadServer(server)
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "manage")
            updateStatus = .no_access
        } catch {
            updateNotice = ErrorText.display(error)
        }
    }

    /// Install the offered version (after the UI's confirmation); then track it. Throws for control.
    @discardableResult
    func installUpdate(_ server: ServerConnection, version: String? = nil, despiteStream: Bool = false) async throws -> Update {
        guard let c = server.client else { throw ControlError("not_paired", "No server paired.", status: 409) }
        guard let v = version ?? update?.available?.version else {
            throw ControlError("no_update", "The server offers no newer version.", status: 409,
                               display: String(localized: "The server offers no newer version."))
        }
        updateInProgress = true
        defer { updateInProgress = false }
        do {
            let a = try await c.json(Update.self, "POST", "/update/install",
                                     body: UpdateInstall(version: v, despiteStream: despiteStream ? true : nil))
            update = a
            updateNotice = nil
            updateStreamConfirmation = false
            LaunchArguments.log("SERVER_UPDATE install \(v)\(despiteStream ? " despite stream" : ""): \(a.state.rawValue) \(a.step ?? "")")
            trackUpdate(server)
            return a
        } catch let f as ControlError where f.status == 409 && (f.code == "stream_running" || f.serverMessage?.code == "stream_running") {
            // Playback is still running and the server has already waited in vain: only proceed anyway after confirmation
            updateStreamConfirmation = true
            updateNotice = String(localized: "Not installed: something is still playing.")
            LaunchArguments.log("SERVER_UPDATE install \(v): 409 stream_running")
            throw f
        } catch let f as ControlError where f.status == 409 && f.serverMessage?.code == "update_running" {
            // A run already exists (other device, web client): track that one
            await loadUpdate(server)
            trackUpdate(server)
            if let a = update { return a }
            throw f
        } catch let f as ControlError where f.status == 403 {
            server.rememberPermissions(without: "manage")
            updateStatus = .no_access
            updateNotice = String(localized: "Installing requires the manage permission.")
            throw f
        } catch {
            updateNotice = ErrorText.display(error)
            throw error
        }
    }

    /// Read the progress until the run ends; it survives the restart (server briefly gone)
    func trackUpdate(_ server: ServerConnection) {
        updateTracking?.cancel()
        updateTracking = Task { [weak self] in
            let end = Date().addingTimeInterval(Self.updateDeadline)
            while Date() < end {
                try? await Task.sleep(for: Self.updateInterval)
                guard let self, !Task.isCancelled, let c = server.client else { return }
                do {
                    let a = try await c.json(Update.self, "GET", "/update")
                    let wasGone = self.updateRestartSince != nil
                    self.updateRestartSince = nil
                    self.update = a
                    self.updateNotice = nil
                    if a.state != .running {
                        LaunchArguments.log("SERVER_UPDATE \(a.state.rawValue) \(a.version) \(a.reason?.rawValue ?? "")\(wasGone ? " after restart" : "")")
                        // Waited in vain for playback to end: the page offers "anyway"
                        if a.state == .failed, a.reason == .streamRunning { self.updateStreamConfirmation = true }
                        break
                    }
                } catch let f as ControlError where f.status == 403 || f.status == 404 {
                    self.updateNotice = ErrorText.display(f)
                    break
                } catch {
                    // Restart: not reachable, keep waiting
                    if self.updateRestartSince == nil { self.updateRestartSince = Date() }
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.updateTracking = nil
            self.updateRestartSince = nil
            await self.loadServer(server)
        }
    }

    // MARK: Texts

    static func updateStateText(_ a: Update) -> String {
        switch a.state {
        case .none: String(localized: "Up to date")
        case .available: String(localized: "Version \(a.available?.version ?? "?") available")
        case .running: stepText(a)
        case .done: String(localized: "Installed, server is running \(a.version)")
        case .failed: String(localized: "Failed")
        default: a.state.rawValue
        }
    }

    static func stepText(_ a: Update) -> String {
        switch a.step {
        case "laden": a.percent.map { String(localized: "Downloading … \($0) %") } ?? String(localized: "Downloading …")
        case "check": String(localized: "Checking signature …")
        case "wait":
            a.waitingUntil.flatMap(ServerConnection.timestamp)
                .map { String(localized: "Waiting for playback to end (until \($0.formatted(date: .omitted, time: .shortened))) …") }
                ?? String(localized: "Waiting for playback to end …")
        case "announcement": String(localized: "Restart announced …")
        case "einspielen": String(localized: "Installing …")
        case "restart": String(localized: "Restarting …")
        default: String(localized: "Running …")
        }
    }

    static func reasonText(_ g: UpdateReason) -> String {
        switch g {
        case .channelUnreachable: String(localized: "The release list could not be reached.")
        case .approvalInvalid: String(localized: "The release list is invalid.")
        case .loadCanceled: String(localized: "The download was interrupted.")
        case .checksumWrong: String(localized: "The checksum did not match; nothing was installed.")
        case .signatureWrong: String(localized: "The signature did not match; nothing was installed.")
        case .installNotPossible: String(localized: "The server cannot replace itself here.")
        case .installFailed: String(localized: "Installing failed; the previous version is running.")
        case .newVersionFailsToStart: String(localized: "The new version did not start; the previous one is running again.")
        case .spaceLow: String(localized: "There is not enough space on the server.")
        case .streamRunning: String(localized: "Not installed: something was still playing.")
        default: g.rawValue
        }
    }

    static func pathText(_ w: UpdateMethod) -> String {
        switch w {
        case .automatic: String(localized: "automatic (with restart)")
        case .itself: String(localized: "self (manual restart if needed)")
        case .manual: String(localized: "manual (the server only downloads and checks)")
        default: w.rawValue
        }
    }

    /// Address of the web setup (`#/setup` of the web client)
    static func setupAddress(_ server: ServerConnection) -> String? {
        guard var a = server.entered?.address, !a.isEmpty else { return nil }
        while a.hasSuffix("/") { a.removeLast() }
        return a + "/#/setup"
    }

    // MARK: Control

    func updateJSON(_ server: ServerConnection) -> JSONValue {
        var o: [String: JSONValue] = ["snapshot": .text(updateStatus.rawValue), "may_install": .bool(server.canManage == true),
                                     "available_according_to_server": info?.updateAvailable.map(JSONValue.text) ?? .null,
                                     "tracked": .bool(updateTracking != nil),
                                     "restart_waiting": .bool(updateRestartSince != nil),
                                     "stream_confirmation": .bool(updateStreamConfirmation)]
        if let a = update {
            o["version"] = .text(a.version)
            o["channel"] = a.channel.map(JSONValue.text) ?? .null
            o["last_checked"] = a.lastChecked.map(JSONValue.text) ?? .null
            o["state"] = .text(a.state.rawValue)
            o["mode"] = .text(a.method.rawValue)
            o["text"] = .text(Self.updateStateText(a))
            if let v = a.available {
                var f: [String: JSONValue] = ["version": .text(v.version)]
                if let d = v.date { f["date"] = .text(d) }
                if let h = v.hint { f["hint"] = .text(h) }
                o["available"] = .object(f)
            }
            if let s = a.step { o["step"] = .text(s) }
            if let p = a.percent { o["percent"] = .whole(p) }
            if let g = a.reason { o["reason"] = .text(g.rawValue); o["reason_text"] = .text(Self.reasonText(g)) }
            if let d = a.detail { o["detail"] = .text(d) }
            if let n = a.restartNeeded { o["restart_needed"] = .bool(n) }
            if let w = a.waitingUntil { o["waiting_until"] = .text(w) }
            if let n = a.restartAt { o["restart_at"] = .text(n) }
            if let h = a.hint { o["hint"] = .text(h) }
        }
        if info?.setup == .open, let e = Self.setupAddress(server) { o["setup_address"] = .text(e) }
        if let m = updateNotice { o["message"] = .text(m) }
        return .object(o)
    }
}

/// "Update" section (and notice about the pending setup) of the server page
struct ServerUpdateSection: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    var focus: FocusState<String?>.Binding
    @State private var confirm = false
    @State private var confirmAnyway = false

    var body: some View {
        let l = ui.serverPage
        if l.info?.setup == .open {
            Section {
                Text("The server is not set up yet. Setup runs in the browser on a computer or phone on the same network.")
                    .identifier("setup_open")
                if let e = ServerPageStore.setupAddress(server) {
                    #if os(tvOS)
                    LabeledContent("Address", value: e).identifier("setup_address")
                    #else
                    if let url = URL(string: e) {
                        Link(destination: url) { Label("Open Setup", systemImage: "safari") }
                            .identifier("setup_address")
                    }
                    Text(e).font(.caption).foregroundStyle(.secondaryText).textSelection(.enabled)
                    #endif
                }
            } header: {
                Text("Setup")
            }
        }
        if l.updateStatus != .not_supported || l.info?.updateAvailable != nil {
            Section {
                content(l)
            } header: {
                Text("Update")
            } footer: {
                if l.updateStatus == .no_access || server.canManage == false {
                    Text("Installing requires access with the manage permission.")
                }
            }
            .confirmationDialog("Update Server?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Install") {
                    Task { _ = try? await l.installUpdate(server) }
                }
                .identifier("update_confirm")
                Button("Cancel", role: .cancel) {}
            } message: {
                if let a = l.update, let v = a.available {
                    Text("The server downloads version \(v.version), checks its signature and installs it (\(ServerPageStore.pathText(a.method))). It is briefly unreachable while it restarts.")
                }
            }
            // Playback is still running: only with despite_stream after this confirmation
            .confirmationDialog("Install despite running playback?", isPresented: $confirmAnyway, titleVisibility: .visible) {
                Button("Install anyway", role: .destructive) {
                    Task { _ = try? await l.installUpdate(server, despiteStream: true) }
                }
                .identifier("update_despite_confirm")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Something is still playing. The server tells all viewers about the restart 30 seconds ahead; playback keeps its position and continues afterwards.")
            }
        }
    }

    @ViewBuilder private func content(_ l: ServerPageStore) -> some View {
        if let a = l.update {
            LabeledContent("State", value: ServerPageStore.updateStateText(a))
                .identifier("update_state")
            if a.state == .running, let p = a.percent, a.step == "laden" {
                ProgressView(value: Double(p), total: 100).identifier("update_progress")
            } else if a.state == .running {
                ProgressView()
            }
            if l.updateRestartSince != nil {
                Text("The server is restarting and briefly unreachable.").foregroundStyle(.secondaryText)
                    .identifier("update_restart")
            }
            if let v = a.available {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Version \(v.version)") + Text(verbatim: v.date.map { " · \($0)" } ?? "")
                    if let h = v.hint, !h.isEmpty { Text(h).font(.caption).foregroundStyle(.secondaryText) }
                }
                .accessibilityElement(children: .combine)
                .identifier("update_available")
            }
            if let g = a.reason, a.state == .failed {
                Text(ServerPageStore.reasonText(g)).foregroundStyle(Color.failure).identifier("update_reason")
            }
            if let h = a.hint, !h.isEmpty {
                Text(h).font(.caption).foregroundStyle(.secondaryText).identifier("update_hint")
            }
            LabeledContent("Method", value: ServerPageStore.pathText(a.method))
            LabeledContent("Last Checked", value: a.lastChecked.flatMap(ServerConnection.timestamp)
                .map { $0.formatted(date: .abbreviated, time: .shortened) } ?? (a.channel == nil ? String(localized: "Channel off") : "–"))
                .identifier("update_checked")
            if server.canManage == true {
                Button("Check Now") { Task { await l.checkForUpdate(server) } }
                    .disabled(l.updateInProgress || a.state == .running || a.channel == nil)
                    .controllable("update_check", focus: focus)
                if a.available != nil, a.state != .running {
                    Button("Install …") { confirm = true }
                        .disabled(l.updateInProgress)
                        .controllable("update_install", focus: focus)
                    // The server did not install because of running playback: anyway, after confirmation
                    if l.updateStreamConfirmation {
                        Button("Install despite running playback …") { confirmAnyway = true }
                            .disabled(l.updateInProgress)
                            .controllable("update_despite_stream", focus: focus)
                    }
                }
            }
        } else if let v = l.info?.updateAvailable {
            // Without verwalten: only what GET /server says
            LabeledContent("State", value: String(localized: "Version \(v) available"))
                .identifier("update_state")
        } else if l.updateStatus == .unknown {
            ProgressView()
        } else if l.updateStatus == .no_access {
            LabeledContent("State", value: String(localized: "No newer version reported")).identifier("update_state")
        }
        if let m = l.updateNotice { Text(m).foregroundStyle(Color.warningText).identifier("update_message") }
    }
}
