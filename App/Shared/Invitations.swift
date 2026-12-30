import CineviaControl
import CineviaEngine
import CineviaProtocol
import SwiftUI

// Invitation to a library that is reached over the internet: the person types the code (Apple TV) or opens
// the link they were sent. A link never connects by itself, the app asks first.

@MainActor
enum InvitationFlow {
    /// Redeems and shows the library; nil or the text of what went wrong
    static func redeem(_ i: InvitationInput, ui: AppUI, server: ServerConnection, session: AppSession, engine: PlaybackEngine) async -> String? {
        guard !ui.isRedeeming else { return nil }
        ui.isRedeeming = true
        defer { ui.isRedeeming = false }
        do {
            let mustWait = try await server.redeem(i)
            if session.playing { session.closeNow(engine: engine) }
            await ui.serverChanged(server)
            if mustWait, server.entered?.waiting != true {
                ui.showNotice(String(localized: "The owner still has to approve this device before it works away from home."), identifier: "invitation_waiting")
            }
            return nil
        } catch {
            return text(error)
        }
    }

    static func text(_ error: Error) -> String {
        let e = error as? ControlError
        return switch (e?.code, e?.serverMessage?.code) {
        case (_, "invitation_invalid"), ("code_wrong", _):
            String(localized: "This invitation does not work: it is wrong, expired or already used. Please ask for a new one.")
        case ("server_unreachable", _):
            String(localized: "The server does not answer. Is this device connected to the internet, and is the server switched on?")
        case ("fingerprint", _):
            String(localized: "Another server answers at this address. For your safety, nothing was connected.")
        case ("too_many_requests", _), ("locked", _):
            String(localized: "Too many attempts. Please wait a few minutes, then try again.")
        case ("not_found", _):
            String(localized: "This server does not accept invitations.")
        default: ErrorText.display(error)
        }
    }

    /// Page for passing on an invitation that arrived without one: many messengers do not make `cinevia://` tappable
    static let defaultPage = "https://cinevia.juergenkoller.software/connect/"

    /// Code in groups of four while typing; a pasted link stays as it is
    static func grouped(_ t: String) -> String {
        guard !t.contains(where: { ":/#.".contains($0) }) else { return t }
        let z = Array(t.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(InvitationCode.longLength))
        return stride(from: 0, to: z.count, by: 4).map { String(z[$0..<min($0 + 4, z.count)]) }.joined(separator: "-")
    }
}

/// On the server screen: enter code or link. IDs: `invitation`, `invitation_connect`, `invitation_message`.
struct InvitationSection: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @Environment(AppSession.self) private var session
    @Environment(PlaybackEngine.self) private var engine
    let focus: FocusState<String?>.Binding
    @State private var entry = ""
    @State private var failure: String?

    var body: some View {
        Section {
            TextField("Invitation", text: $entry, prompt: Text("Code or link"))
                .labelsHidden()
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                #endif
                .autocorrectionDisabled()
                .onChange(of: entry) { _, new in
                    let g = InvitationFlow.grouped(new)
                    if g != new { entry = g }
                    if !new.isEmpty { failure = nil }
                    ui.isInvitationTyped = !new.isEmpty
                }
                .onDisappear { ui.isInvitationTyped = false }
                .onSubmit(connect)
                .controllable("invitation", focus: focus)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.warningText).identifier("invitation_message")
            }
            Button(action: connect) {
                if ui.isRedeeming { Label("Connecting …", systemImage: "hourglass") } else { Text("Connect with Invitation") }
            }
            .disabled(entry.isEmpty || ui.isRedeeming)
            .controllable("invitation_connect", focus: focus)
            #if os(tvOS)
            ReceiveButton(focus: focus)
            #endif
        } header: {
            Text("Invitation")
        } footer: {
            Text("Someone shares their library with you, or you want to watch yours away from home? Enter the code or paste the link. Films come directly from that server.")
        }
    }

    private func connect() {
        guard !entry.isEmpty else { return }
        guard let i = InvitationInput(entry) else {
            return failed(String(localized: "That is not a complete invitation. Please compare it character by character."))
        }
        Task {
            if let f = await InvitationFlow.redeem(i, ui: ui, server: server, session: session, engine: engine) { failed(f) } else { entry = "" }
        }
    }

    private func failed(_ text: String) {
        failure = text
        ServerDiscoveryView.announce(text)
    }
}

/// "Connect to …?" after opening a link. Whoever already uses that server probably scanned the code to pass it on: then sharing
/// comes first, because connecting here would use the invitation up.
/// IDs: `invitation_here`, `invitation_there`, `invitation_tv`, `invitation_share`, `invitation_cancel`.
struct InvitationQuestion: ViewModifier {
    let ui: AppUI
    let server: ServerConnection
    let session: AppSession
    let engine: PlaybackEngine
    /// Hands the link over to the paired Apple TV: its name and the way there; nil without one
    var there: (name: String, send: @MainActor (InvitationLink) async -> String?)?
    @State private var result: String?
    #if os(iOS)
    private struct Passing: Identifiable { let id = UUID(); var link: InvitationLink, page: String?, toTV: Bool }
    @State private var passing: Passing?

    @ViewBuilder private func shareButton(_ l: InvitationLink) -> some View {
        Button("Share …") { passing = Passing(link: l, page: ui.invitationPage, toTV: false) }
            .identifier("invitation_share")
    }
    #endif

    private func isKnown(_ i: InvitationInput) -> Bool {
        guard case .link(let l) = i else { return false }
        return server.pairedEntries.contains { e in
            e.fingerprint.map { KeyFingerprint.isKey($0) && KeyFingerprint.equal($0, l.keyFingerprint) } ?? false
        }
    }

    func body(content: Content) -> some View {
        content
            .alert(ui.invitation?.name.map { String(localized: "Connect to “\($0)”?") } ?? String(localized: "Connect to this server?"),
                   isPresented: Binding(get: { ui.invitation != nil }, set: { if !$0 { ui.invitation = nil } }),
                   presenting: ui.invitation) { i in
                #if os(iOS)
                if case .link(let l) = i, isKnown(i) { shareButton(l) }
                #endif
                Button("Connect") {
                    Task { result = await InvitationFlow.redeem(i, ui: ui, server: server, session: session, engine: engine) }
                }
                .identifier("invitation_here")
                if let there, case .link(let l) = i {
                    Button("Set Up “\(there.name)” Instead") {
                        Task { result = await there.send(l) ?? String(localized: "“\(there.name)” now asks whether to connect. Please confirm there.") }
                    }
                    .identifier("invitation_there")
                }
                #if os(iOS)
                if case .link(let l) = i {
                    Button("Set Up an Apple TV") { passing = Passing(link: l, page: nil, toTV: true) }
                        .identifier("invitation_tv")
                    if !isKnown(i) { shareButton(l) }
                }
                #endif
                Button("Cancel", role: .cancel) {}
                    .identifier("invitation_cancel")
            } message: { i in
                if isKnown(i) {
                    Text("This device already uses that server. The invitation works for one device only: to invite someone, share it instead of connecting here.")
                } else if let a = i.shownAddress {
                    Text("Only connect if you know who sent you this invitation. It works for one device only. The name comes from the invitation; the server’s address is \(a).")
                } else {
                    Text("Only connect if you know who sent you this invitation. It works for one device only.")
                }
            }
            .alert("Invitation", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } }), presenting: result) { _ in
                Button("OK") {}
            } message: { Text($0) }
            #if os(iOS)
            .sheet(item: $passing) { p in
                if p.toTV { SetUpTVView(link: p.link) } else if let u = URL(string: p.link.url(page: p.page ?? InvitationFlow.defaultPage)) {
                    ShareSheet(url: u).presentationDetents([.medium, .large])
                }
            }
            #endif
            #if os(iOS)
            .onChange(of: passing != nil) { _, open in ui.isPassingOn = open }
            #endif
            // Approved, however the app learned it
            .onChange(of: Waiting(key: server.entered?.key, on: server.entered?.waiting == true)) { old, new in
                if old.on, !new.on, old.key == new.key, server.paired { Task { await ui.serverChanged(server) } }
            }
            #if os(macOS)
            .sheet(isPresented: waiting) { approval.frame(width: 520, height: 360) }
            #else
            .fullScreenCover(isPresented: waiting) { approval }
            #endif
    }

    /// This modifier sits outside the environments of the main view: without them the page would crash
    private var approval: some View {
        ApprovalView().environment(server).environment(ui).environment(session).environment(engine)
    }

    private struct Waiting: Equatable { var key: String?, on: Bool }

    /// Only the server ends it: approved, refused or removed
    private var waiting: Binding<Bool> { Binding(get: { server.paired && server.entered?.waiting == true }, set: { _ in }) }
}
