import CineviaControl
import CineviaEngine
import CineviaProtocol
import SwiftUI
#if os(iOS)
import AVFoundation
import UIKit
#endif

// Inviting others from this device, passing an invitation on, setting up an Apple TV with an iPhone, and waiting for the
// owner's approval. Links and codes are keys: they are never logged and never part of a picture for the control interface.

/// Settings ▸ "Invite Someone", only if the owner allowed it for this device. IDs: `invite_name`, `invite_create`.
struct InviteSection: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @State private var name = String(localized: "Guest")
    @State private var isWorking = false
    @State private var failure: String?

    var body: some View {
        if server.canInvite {
            Section {
                TextField("For whom?", text: $name).identifier("invite_name")
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.warningText).identifier("invite_message")
                }
                Button(action: create) {
                    if isWorking { Label("Creating …", systemImage: "hourglass") } else { Text("Create Invitation") }
                }
                .disabled(isWorking || trimmed.isEmpty)
                .identifier("invite_create")
                // On one row: on the section every row would present it, and the page closed again together with the settings
                #if os(macOS)
                .sheet(isPresented: shown) { InvitedView() }
                #else
                .fullScreenCover(isPresented: shown) { InvitedView() }
                #endif
            } header: {
                Text("Invite Someone")
            } footer: {
                Text("One device may then browse and play from anywhere. The invitation is valid for one day.")
            }
        }
    }

    private var trimmed: String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64)) }
    private var shown: Binding<Bool> { Binding(get: { ui.invited != nil }, set: { if !$0 { ui.invited = nil } }) }

    private func create() {
        isWorking = true
        failure = nil
        Task {
            defer { isWorking = false }
            do {
                let n = try await server.invite(trimmed)
                // Settings closed meanwhile: it would come up at some later time, perhaps in front of somebody else
                guard ui.settings else { return try await server.withdraw(n.invitation) }
                ui.invited = n
                Task {
                    try? await Task.sleep(for: .seconds(120))
                    if ui.invited?.invitation.id == n.invitation.id { ui.invited = nil }
                }
            } catch {
                let t = ErrorText.display(error)
                failure = t
                ServerDiscoveryView.announce(t)
            }
        }
    }
}

/// Link and code of the new invitation: on the Apple TV a QR code for a phone, which shares the link from there. It leaves
/// the screen by itself after two minutes. IDs: `invited_code`, `invited_share`, `invited_done`, `invited_withdraw`.
struct InvitedView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @State private var failure: String?

    var body: some View {
        if let n = ui.invited { content(n) }
    }

    @ViewBuilder private func content(_ n: NewInvitation) -> some View {
        #if os(tvOS)
        HStack(alignment: .center, spacing: 80) {
            // The white border is part of the code: without it cameras do not find it on a dark screen
            QRCode(text: n.link, correction: "L").frame(width: 600, height: 600).padding(40).background(.white)
                .accessibilityLabel(Text("QR code with the invitation"))
            VStack(alignment: .leading, spacing: 28) { text(n); buttons(n) }.frame(maxWidth: 760, alignment: .leading)
        }
        .padding(60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        #else
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { text(n); buttons(n) }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
        }
        #if os(macOS)
        .frame(width: 520, height: 460)
        #endif
        #endif
    }

    @ViewBuilder private func text(_ n: NewInvitation) -> some View {
        Text("Invitation for \(n.invitation.name)").font(.title2).bold()
        #if os(tvOS)
        Text("Scan the code with your phone’s camera, then share the link from there with Messages, Mail or AirDrop.")
        #else
        Text("Share the link with the person it is for.")
        #endif
        if let c = n.longCode {
            Text("Or type this code in Cinevia on the other Apple TV:")
            Text(c).font(.title3).monospaced().bold().isSelectable().identifier("invited_code")
        }
        Text("Whoever has the link or code first gets in. It contains your internet address; send it only to the person it is for. Valid for one day, for one device.")
            .font(.callout).foregroundStyle(.secondaryText)
        if let failure { Text(failure).foregroundStyle(Color.warningText) }
    }

    @ViewBuilder private func buttons(_ n: NewInvitation) -> some View {
        #if !os(tvOS)
        if let u = URL(string: n.link) {
            ShareLink(item: u) { Label("Share Link", systemImage: "square.and.arrow.up") }
                .buttonStyle(.borderedProminent)
                .identifier("invited_share")
        }
        #endif
        Button("Done") { ui.invited = nil }.identifier("invited_done")
        Button("Withdraw Invitation", role: .destructive) {
            Task {
                do { try await server.withdraw(n.invitation); ui.invited = nil } catch { failure = ErrorText.display(error) }
            }
        }
        .identifier("invited_withdraw")
    }
}

#if os(tvOS)
/// "Set Up with iPhone": shows where to hand an invitation over. IDs: `receive`, `receive_cancel`.
struct ReceiveButton: View {
    @Environment(ControlHub.self) private var hub
    @Environment(AppUI.self) private var ui
    let focus: FocusState<String?>.Binding
    @State private var received: InvitationLink?

    var body: some View {
        // Only while this Apple TV can be reached on the home network ("Allow remote control …")
        if hub.state.lanPort != nil {
            Button("Set Up with iPhone") {
                received = nil
                ui.receiving = hub.receiveInvitation { l in await MainActor.run { received = l; ui.receiving = nil } }
            }
            .controllable("receive", focus: focus)
            // The question is an alert and appears only once the cover is gone
            .fullScreenCover(isPresented: Binding(get: { ui.receiving != nil }, set: { if !$0 { ui.receiving = nil } }), onDismiss: {
                hub.stopReceiving()
                guard let l = received, ui.invitation == nil, !ui.isRedeeming else { return }
                received = nil
                ui.invitation = .link(l)
            }) { cover }
        }
    }

    private var cover: some View {
        HStack(alignment: .center, spacing: 80) {
            if let t = ui.receiving {
                QRCode(text: t).frame(width: 520, height: 520).padding(40).background(.white)
                    .accessibilityLabel(Text("QR code for setting up with an iPhone"))
            }
            VStack(alignment: .leading, spacing: 28) {
                Text("Set Up with iPhone").font(.title2).bold()
                Text("1. Open the invitation on the iPhone in Cinevia.")
                Text("2. Choose “Set Up an Apple TV” and point the camera at this code.")
                Text("The iPhone has to be in the same Wi-Fi. This Apple TV asks before it connects.").foregroundStyle(.secondaryText)
                Button("Cancel") { ui.receiving = nil }.identifier("receive_cancel")
            }
            .frame(maxWidth: 760, alignment: .leading)
        }
        .padding(60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .task {
            try? await Task.sleep(for: .seconds(InvitationReceiver.validity))
            if !Task.isCancelled { ui.receiving = nil }
        }
    }
}
#endif

/// The owner approves new devices: this one asks every few seconds whether it may start. IDs: `approval_cancel`.
struct ApprovalView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @Environment(AppSession.self) private var session
    @Environment(PlaybackEngine.self) private var engine
    @State private var refused = false

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: refused ? "xmark.circle" : "hourglass").font(.largeTitle).accessibilityHidden(true)
            Text(refused ? "This device was not approved" : "Waiting for approval").font(.title2).bold()
            Text(refused ? "Please ask the owner of the server for a new invitation."
                 : "The owner of “\(server.entered?.name ?? "")” still has to approve this device. This page continues by itself.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondaryText)
            // The own library must not be locked behind somebody else's answer; this page is back when this server is chosen again
            if let other = server.further.first {
                Button("Back to “\(other.name)”") {
                    Task { await ui.switchServer(other.key, server: server, session: session, engine: engine) }
                }
                .identifier("approval_other")
            }
            Button(refused ? "Close" : "Cancel and Remove Server") {
                Task { if let k = server.entered?.key { await ui.removeServer(k, server: server, session: session, engine: engine) } }
            }
            .identifier("approval_cancel")
        }
        .frame(maxWidth: 700)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .task(id: server.entered?.key) {
            refused = false
            while !Task.isCancelled, !refused {
                switch await server.checkApproval() {
                // The library loads from `InvitationQuestion`: this task ends together with the page
                case .given: return
                case .refused: refused = true
                case .waiting, nil: break
                }
                try? await Task.sleep(for: .seconds(8))
            }
        }
    }
}

#if os(iOS)
/// An invitation opened here but meant for an Apple TV: scan the code it shows, or type the one given here.
/// IDs: `tv_scan`, `tv_code`, `tv_done`.
struct SetUpTVView: View {
    let link: InvitationLink
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var isSending = false
    @State private var done = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if done {
                        Label("The Apple TV now asks whether to connect. Please confirm there.", systemImage: "checkmark.circle.fill")
                            .font(.title3)
                    } else {
                        Text("On the Apple TV, open Cinevia and choose “Set Up with iPhone”. Then point the camera at the code.")
                        camera
                        if let failure { Text(failure).foregroundStyle(Color.warningText).identifier("tv_message") }
                        if let c = link.code {
                            Text("Or type this code there under “Invitation”:")
                            Text(c).font(.title3).monospaced().bold().isSelectable().identifier("tv_code")
                        }
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Set Up an Apple TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(done ? "Done" : "Close") { dismiss() }.identifier("tv_done") }
            }
        }
    }

    @ViewBuilder private var camera: some View {
        if AVCaptureDevice.default(for: .video) == nil {
            Text("No camera on this device.").foregroundStyle(.secondaryText)
        } else if access == .authorized {
            QRScanner(found: hand)
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay { if isSending { ProgressView().controlSize(.large) } }
                .accessibilityLabel(Text("Camera for the code on the Apple TV"))
        } else if access == .notDetermined {
            Button { Task { _ = await AVCaptureDevice.requestAccess(for: .video); access = AVCaptureDevice.authorizationStatus(for: .video) } } label: {
                Label("Scan Code", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(.borderedProminent)
            .identifier("tv_scan")
        } else {
            Text("Cinevia may not use the camera.").foregroundStyle(.secondaryText)
            Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }
        }
    }

    private func hand(_ text: String) {
        guard !isSending, !done else { return }
        guard let target = HandOverLink(url: text) else {
            failure = String(localized: "That is not the code from “Set Up with iPhone” on the Apple TV.")
            return
        }
        isSending = true
        failure = nil
        Task {
            defer { isSending = false }
            do {
                try await RemoteClient.handOver(link, to: target)
                done = true
                UIAccessibility.post(notification: .announcement, argument: String(localized: "The Apple TV now asks whether to connect. Please confirm there."))
            } catch {
                failure = (error as? ControlError)?.code == "handover_expired"
                    ? String(localized: "The code is no longer valid. Please have a new one shown.")
                    : String(localized: "The Apple TV does not answer. Are both devices in the same Wi-Fi?")
            }
        }
    }
}

/// Camera picture that reports QR codes. Nothing is recorded.
private struct QRScanner: UIViewRepresentable {
    let found: @MainActor (String) -> Void

    func makeUIView(context: Context) -> Preview { Preview(found) }
    func updateUIView(_ v: Preview, context: Context) { v.found = found }
    static func dismantleUIView(_ v: Preview, coordinator: ()) { v.stop() }

    final class Preview: UIView, AVCaptureMetadataOutputObjectsDelegate {
        var found: @MainActor (String) -> Void
        private let session = AVCaptureSession()
        /// Starting and stopping block, so not on the main thread
        private let queue = DispatchQueue(label: "qr.scanner")
        private var last: (text: String, at: Date)?

        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        init(_ found: @escaping @MainActor (String) -> Void) {
            self.found = found
            super.init(frame: .zero)
            guard let d = AVCaptureDevice.default(for: .video), let i = try? AVCaptureDeviceInput(device: d), session.canAddInput(i) else { return }
            session.addInput(i)
            let o = AVCaptureMetadataOutput()
            guard session.canAddOutput(o) else { return }
            session.addOutput(o)
            o.setMetadataObjectsDelegate(self, queue: .main)
            if o.availableMetadataObjectTypes.contains(.qr) { o.metadataObjectTypes = [.qr] }
            if let l = layer as? AVCaptureVideoPreviewLayer { l.session = session; l.videoGravity = .resizeAspectFill }
            let s = SendableSession(session)
            queue.async { s.session.startRunning() }
        }

        required init?(coder: NSCoder) { fatalError("not from a storyboard") }

        func stop() {
            let s = SendableSession(session)
            queue.async { s.session.stopRunning() }
        }

        nonisolated func metadataOutput(_ o: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from c: AVCaptureConnection) {
            guard let t = objects.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
            MainActor.assumeIsolated {
                // The same code stays in view: not again within 3 s
                if let l = last, l.text == t, Date().timeIntervalSince(l.at) < 3 { return }
                last = (t, Date())
                found(t)
            }
        }
    }

    private struct SendableSession: @unchecked Sendable {
        let session: AVCaptureSession
        init(_ s: AVCaptureSession) { session = s }
    }
}

/// The system's share sheet, for a link that is not on a button
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ v: UIActivityViewController, context: Context) {}
}
#endif
