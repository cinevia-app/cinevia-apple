#if os(iOS)
import CineviaControl
import CineviaProtocol
import SwiftUI

/// Look of everything that controls another device: mint, nowhere else used in the app, so that it is always clear
/// whether a press acts here or there.
enum RemoteLook {
    static let mint = Color(red: 0x7F / 255, green: 0xE3 / 255, blue: 0xD4 / 255)
    static let base = Color(red: 0x0C / 255, green: 0x12 / 255, blue: 0x13 / 255)
    static let field = Color.white.opacity(0.10)
}

/// Bar at the bottom of the normal app: a device can be controlled. A tap picks up the remote.
struct RemoteBar: View {
    @Environment(RemoteHandset.self) private var remote
    @Environment(ServerConnection.self) private var server
    @State private var title: String?

    var body: some View {
        if let p = remote.shownInBar, !remote.isOpen {
            Button { remote.open() } label: {
                HStack(spacing: 12) {
                    Image(systemName: "tv").foregroundStyle(RemoteLook.mint).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(line(p.name)).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if let title { Text(title).font(.caption).foregroundStyle(Palette.beside).lineLimit(1) }
                    }
                    Spacer(minLength: 8)
                    Text("Control").font(.subheadline.weight(.semibold)).foregroundStyle(RemoteLook.mint)
                }
                .foregroundStyle(Palette.text)
                .padding(.horizontal, 16)
                .frame(minHeight: 56)
                .background(RemoteLook.base, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(RemoteLook.mint.opacity(0.45)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 560)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .identifier("remote:bar")
            // The page must not show through below the bar
            .frame(maxWidth: .infinity)
            .background(.bar, ignoresSafeAreaEdges: .bottom)
            .task(id: remote.state?.titleId) { title = await RemoteTitle.name(remote.state?.titleId, server) }
        }
    }

    private func line(_ name: String) -> String {
        if remote.revoked { return String(localized: "Pair \(name) again") }
        return switch remote.state?.status {
        case .playing?: String(localized: "Playing on \(name)")
        case .paused?: String(localized: "Paused on \(name)")
        default: name
        }
    }
}

enum RemoteTitle {
    /// Name from this device's media server; nil if the other device plays something it does not know
    @MainActor static func name(_ id: String?, _ server: ServerConnection) async -> String? {
        guard let id, let t = try? await server.title(id) else { return nil }
        return TitleView.heading(t)
    }
}

/// The remote, lying on top of the app as a card.
struct RemoteCard: View {
    @Environment(RemoteHandset.self) private var remote
    @State private var height: CGFloat = 0

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
                // Not closed by a tap beside it: a slip of the finger would otherwise change what the buttons act on
                .contentShape(Rectangle())
                .accessibilityHidden(true)
            // As tall as its content; scrolls where the screen is lower (iPhone on its side, large text)
            ScrollView {
                Group {
                    switch remote.step {
                    case .none: EmptyView()
                    case .question(let d): RemoteQuestion(device: d)
                    case .code(let d, _): RemoteCode(device: d)
                    case .control: RemoteControls().id(remote.currentID)
                    }
                }
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .identifier("remote:card")
            .frame(maxWidth: 520, maxHeight: height)
            .background(RemoteLook.base, in: RoundedRectangle(cornerRadius: 28))
            .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(RemoteLook.mint, lineWidth: 2))
            .padding(10)
        }
        .foregroundStyle(Palette.text)
        .tint(RemoteLook.mint)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

private var thisDevice: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

private struct RemoteQuestion: View {
    @Environment(RemoteHandset.self) private var remote
    let device: RemoteDevice

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "tv").font(.system(size: 52)).foregroundStyle(RemoteLook.mint)
            Text("Use this \(thisDevice) as the remote for “\(device.name)”?").font(.title2.bold()).multilineTextAlignment(.center)
            Text("\(device.name) then shows a code that you enter here once. You can put the remote away at any time and keep using the app as usual.")
                .foregroundStyle(Palette.beside).multilineTextAlignment(.center)
            if let m = remote.message { Text(m).identifier("remote:message").foregroundStyle(Color.warningText).multilineTextAlignment(.center) }
            Button { Task { await remote.pair(device) } } label: { Text("Show code").frame(maxWidth: .infinity) }
                .buttonStyle(RemoteButton(strong: true))
                .disabled(remote.isWorking)
                .identifier("remote:pair")
            Button { remote.putAway() } label: { Text("Not now").frame(maxWidth: .infinity) }
                .buttonStyle(RemoteButton())
                .identifier("remote:decline")
        }
        .padding(24)
    }
}

private struct RemoteCode: View {
    @Environment(RemoteHandset.self) private var remote
    let device: RemoteDevice
    @State private var code = ""
    @State private var name = ""
    @FocusState private var focus: Bool

    var body: some View {
        VStack(spacing: 18) {
            Text("Which code does the screen show?").font(.title2.bold()).multilineTextAlignment(.center)
            TextField("", text: $code, prompt: Text(verbatim: "000000"))
                .font(.system(size: 40, weight: .bold, design: .monospaced))
                .multilineTextAlignment(.center)
                // On the iPad the number pad floats over the card and hides the question
                .keyboardType(UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad)
                .focused($focus)
                .padding(.vertical, 10)
                .background(RemoteLook.field, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityLabel("Code")
                .identifier("remote:code")
                .onChange(of: code) { _, new in
                    let digits = String(new.filter(\.isNumber).prefix(6))
                    if digits != new { code = digits }
                }
            VStack(alignment: .leading, spacing: 6) {
                Text("What do you call this device?").font(.subheadline).foregroundStyle(Palette.beside)
                TextField(device.name, text: $name)
                    .padding(12)
                    .background(RemoteLook.field, in: RoundedRectangle(cornerRadius: 12))
                    .identifier("remote:name")
                Text("For example Living Room").font(.caption).foregroundStyle(Palette.beside)
            }
            if let m = remote.message { Text(m).identifier("remote:message").foregroundStyle(Color.warningText).multilineTextAlignment(.center) }
            Button { Task { await remote.confirm(code, name: name) } } label: { Text("Pair").frame(maxWidth: .infinity) }
                .buttonStyle(RemoteButton(strong: true))
                .disabled(code.count != 6 || remote.isWorking)
                .identifier("remote:confirm")
            Button { remote.putAway() } label: { Text("Cancel").frame(maxWidth: .infinity) }.buttonStyle(RemoteButton())
                .disabled(remote.isWorking)
                .identifier("remote:cancel")
        }
        .padding(24)
        .onAppear { focus = true }
    }
}

private struct RemoteControls: View {
    @Environment(RemoteHandset.self) private var remote
    @Environment(ServerConnection.self) private var server
    @Environment(\.verticalSizeClass) private var height
    @State private var title: String?
    /// iPhone on its side: everything has to fit without the poster
    private var low: Bool { height == .compact }
    /// Place chosen on the time line but not yet jumped to; the film over there keeps playing
    @State private var chosen: Double?

    var body: some View {
        VStack(spacing: low ? 8 : 20) {
            header
            if remote.revoked { revoked } else if remote.starting != nil { waiting("Starting on \(remote.current?.name ?? "") …") } else if remote.lost { lost }
            else if remote.state == nil { waiting("Connecting to \(remote.current?.name ?? "") …") } else if playing { player } else { idle }
            if let m = remote.message { Text(m).identifier("remote:message").font(.subheadline).foregroundStyle(Color.warningText).multilineTextAlignment(.center) }
        }
        .padding(low ? 12 : 20)
        .task(id: remote.state?.titleId) {
            chosen = nil
            title = await RemoteTitle.name(remote.state?.titleId, server)
        }
    }

    private var playing: Bool {
        switch remote.state?.status {
        case .playing?, .paused?, .loading?, .finished?: true
        default: false
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(remote.pairings, id: \.id) { p in
                    Button { remote.select(p.id) } label: {
                        if p.id == remote.currentID { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                    }
                }
                if !remote.unpaired.isEmpty {
                    Section("Pair a new device") {
                        ForEach(remote.unpaired) { d in Button(d.name) { Task { await remote.pair(d) } } }
                    }
                }
                if let p = remote.current {
                    Section { Button("Forget \(p.name)", role: .destructive) { remote.forget(p.id) } }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "tv").font(.title2).foregroundStyle(RemoteLook.mint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Remote for").font(.caption).foregroundStyle(Palette.beside)
                        Text(remote.current?.name ?? "").font(.title3.bold()).foregroundStyle(Palette.text).lineLimit(1)
                    }
                    Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(Palette.beside)
                }
                .frame(minHeight: 44)
            }
            .identifier("remote:device")
            Spacer(minLength: 8)
            Button("Put away") { remote.putAway() }
                .buttonStyle(RemoteButton())
                .identifier("remote:put_away")
        }
    }

    private var player: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let now = remote.position(at: context.date), length = remote.state?.duration ?? 0
            VStack(spacing: low ? 8 : 20) {
                if !low, let id = remote.state?.titleId, let title {
                    PosterImage(titleID: id, name: title).frame(width: 130, height: 195).clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                }
                Text(title ?? String(localized: "Something is playing")).font(.title3.bold()).multilineTextAlignment(.center)
                if length > 0 {
                    VStack(spacing: 4) {
                        Slider(value: Binding(get: { min(chosen ?? now, length) }, set: { chosen = $0 }), in: 0...length)
                            .accessibilityLabel("Position in the film")
                            .accessibilityValue(TimeFormat.text(chosen ?? now))
                            .identifier("remote:position")
                        HStack {
                            Text(TimeFormat.text(chosen ?? now))
                            Spacer()
                            Text("−" + TimeFormat.text(max(0, length - (chosen ?? now))))
                        }
                        .font(.caption).monospacedDigit().foregroundStyle(Palette.beside)
                    }
                }
                if let c = chosen { jump(c) } else { buttons }
            }
        }
    }

    private func jump(_ c: Double) -> some View {
        VStack(spacing: 12) {
            Text("Nothing has changed on \(remote.current?.name ?? "") yet.").font(.subheadline).foregroundStyle(Palette.beside)
            HStack(spacing: 12) {
                Button { chosen = nil } label: { Text("Discard").frame(maxWidth: .infinity) }.buttonStyle(RemoteButton())
                Button { Task { await remote.jump(c); chosen = nil } } label: { Text("Jump here").frame(maxWidth: .infinity) }
                    .buttonStyle(RemoteButton(strong: true)).identifier("remote:jump")
            }
        }
    }

    private var buttons: some View {
        VStack(spacing: low ? 10 : 20) {
            HStack(spacing: 28) {
                round("gobackward.10", "10 seconds back", 64) { await remote.skip(-10) }
                let on = remote.state?.status == .playing
                round(on ? "pause.fill" : "play.fill", on ? "Pause" : "Play", 88, strong: true) { await remote.toggle() }
                    .identifier("remote:toggle")
                round("goforward.30", "30 seconds forward", 64) { await remote.skip(30) }
            }
            .sensoryFeedback(.impact, trigger: remote.state?.status)
            Button { Task { await remote.whatWasThat() } } label: {
                VStack(spacing: 2) {
                    Text("What was that?")
                    Text("12 seconds back, briefly with subtitles").font(.caption.weight(.regular)).foregroundStyle(Palette.beside)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(RemoteButton())
            .identifier("remote:what")
        }
    }

    private func round(_ symbol: String, _ label: LocalizedStringKey, _ size: CGFloat, strong: Bool = false,
                       _ action: @escaping @MainActor () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Image(systemName: symbol).font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(strong ? RemoteLook.base : Palette.text)
                .frame(width: size, height: size)
                .background(strong ? RemoteLook.mint : RemoteLook.field, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func waiting(_ text: LocalizedStringKey) -> some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(text).font(.headline).multilineTextAlignment(.center)
        }
        .padding(.vertical, 30)
    }

    private var idle: some View {
        VStack(spacing: 10) {
            Text("Nothing is playing there right now.").font(.headline)
            Text("Put the remote away, choose a film and tap “Play on \(remote.current?.name ?? "")”.")
                .foregroundStyle(Palette.beside).multilineTextAlignment(.center)
        }
        .padding(.vertical, 30)
    }

    private var revoked: some View {
        VStack(spacing: 14) {
            Text("\(remote.current?.name ?? "") no longer accepts this remote. Please pair it again.").font(.headline).multilineTextAlignment(.center)
            Button { Task { await remote.pairAgain() } } label: { Text("Show code").frame(maxWidth: .infinity) }
                .buttonStyle(RemoteButton(strong: true))
                .disabled(remote.isWorking)
                .identifier("remote:pair_again")
        }
        .padding(.vertical, 20)
    }

    private var lost: some View {
        VStack(spacing: 14) {
            Text("\(remote.current?.name ?? "") does not answer").font(.headline)
            Text("Is Cinevia open there, and is remote control allowed in its settings? As soon as it is back, this continues by itself. Nothing starts on this \(thisDevice).")
                .foregroundStyle(Palette.beside).multilineTextAlignment(.center)
            Button { remote.retry() } label: { Text("Try again").frame(maxWidth: .infinity) }.buttonStyle(RemoteButton(strong: true))
                .identifier("remote:retry")
        }
        .padding(.vertical, 20)
    }
}

/// Settings: the way to every device, also after "Not now", and to forgetting one.
struct RemoteSettings: View {
    @Environment(RemoteHandset.self) private var remote
    @Environment(AppUI.self) private var ui

    var body: some View {
        Section {
            ForEach(remote.pairings, id: \.id) { p in
                HStack {
                    Text(p.name)
                    Spacer()
                    Button("Control") {
                        // The card lies on the app, not on the settings
                        ui.settings = false
                        remote.select(p.id)
                    }
                    .identifier("remote:control:\(p.id)")
                    Button("Forget", role: .destructive) { remote.forget(p.id) }
                }
                .buttonStyle(.borderless)
            }
            ForEach(remote.unpaired) { d in
                HStack {
                    Text(d.name)
                    Spacer()
                    Button("Pair") {
                        ui.settings = false
                        remote.offer(d)
                    }
                    .identifier("remote:offer:\(d.id)")
                }
                .buttonStyle(.borderless)
            }
            if remote.pairings.isEmpty, remote.unpaired.isEmpty {
                Text("No other device with Cinevia open found on the network.").foregroundStyle(.secondaryText)
            }
        } header: {
            Text("Use as a remote")
        } footer: {
            Text("Controls Cinevia on an Apple TV or another iPhone or iPad. Cinevia has to be open there.")
        }
        // Looking for devices starts here at the latest, without a media server too
        .onAppear { remote.start() }
    }
}

struct RemoteButton: ButtonStyle {
    var strong = false
    /// Text in mint: acts on the other device, but lies on a page of this app
    var there = false
    @Environment(\.isEnabled) private var active

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(strong ? RemoteLook.base : there ? RemoteLook.mint : Palette.text)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 46)
            .background(strong ? RemoteLook.mint : RemoteLook.field, in: RoundedRectangle(cornerRadius: 14))
            .opacity(!active ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}
#endif
