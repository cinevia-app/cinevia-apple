import AVFoundation
import CineviaProtocol
import CineviaControl
import SwiftUI
#if os(tvOS)
import AVKit
#endif
#if canImport(UIKit)
import UIKit
#endif

// Setup hints: device settings that an app may not set itself and whose absence nobody would otherwise notice
// (Apple TV: "Match Content" off, the TV stays at 60 Hz SDR). Pattern for every hint:
// - The app shows on its own what to do as long as it is not done: as a step of the first launch (after
//   pairing, before the library), afterwards at launch and before the first playback. Once it is done, it shows nothing
//   (in the settings only the green state).
// - Card: heading, one sentence why, numbered steps with the system's menu names, a generated picture of the
//   settings page, "Open Settings" (focus) and "Later". "Don't ask again" only in the app's settings.
// - Check again right after returning to the app; if it fits now, briefly "Completed" with a check mark, then continue.
// - Not detectable (`unknown`): show nothing.
// Further hints (audio format, network sharing) only need an entry in the setup hints' `all` list and a
// check in `Setup.ermittle`.

struct SetupHint: Identifiable, Equatable {
    /// Identifier for control and settings (`app.hints_off`)
    let id: String
    let title: String
    /// One sentence: what happens without the setting
    let rationale: String
    /// Steps with the system's labels
    let steps: [String]
    /// Generated picture of the target page (not a screenshot)
    let image: SettingImage.Content
    /// Short form for settings and HUD
    let short: String
    let shortDone: String
    let shortOpen: String

    /// Order = priority: a later hint only appears once the earlier ones are done or turned off.
    static var all: [SetupHint] { [matchContent, hdrOutput] }

    static func with(_ id: String) -> SetupHint? { all.first { $0.id == id } }

    static var matchContent: SetupHint {
        SetupHint(
            id: "content_adjust",
            title: String(localized: "Match frame rate and HDR"),
            rationale: String(localized: "Otherwise films play at 60 Hz and without HDR: cinema films judder slightly, HDR films look dull."),
            // openSettingsURLString opens the top level of Settings on tvOS 27 (SetupTests, open items list)
            steps: [String(localized: "Open “Settings”"),
                       String(localized: "Choose “Video and Audio”"),
                       String(localized: "Choose “Match Content”"),
                       String(localized: "Turn on “Match Dynamic Range” and “Match Frame Rate”")],
            image: .init(path: [String(localized: "Settings"), String(localized: "Video and Audio")],
                        header: String(localized: "Match Content"),
                        lines: [(String(localized: "Match Dynamic Range"), String(localized: "On")),
                                 (String(localized: "Match Frame Rate"), String(localized: "On"))]),
            short: String(localized: "Frame rate and HDR"),
            shortDone: String(localized: "Apple TV matches"),
            shortOpen: String(localized: "Apple TV does not match"))
    }

    static var hdrOutput: SetupHint {
        SetupHint(
            id: "hdr_output",
            title: String(localized: "Turn on HDR output"),
            rationale: String(localized: "The TV supports HDR, but the Apple TV only outputs SDR: HDR films play without HDR."),
            steps: [String(localized: "Open “Settings”"),
                       String(localized: "Choose “Video and Audio”"),
                       String(localized: "Choose “Format”"),
                       String(localized: "Choose a format with “HDR”, such as “4K HDR”")],
            image: .init(path: [String(localized: "Settings"), String(localized: "Video and Audio")],
                        header: String(localized: "Format"),
                        lines: [(String(localized: "4K HDR"), "✓"), (String(localized: "4K SDR"), "")]),
            short: String(localized: "HDR output"),
            shortDone: String(localized: "HDR possible"),
            shortOpen: String(localized: "SDR only"))
    }
}

/// State and flow of all setup hints. One instance per app (`shared` for playback and control).
@Observable @MainActor final class Setup {
    enum State: String { case done, open, unknown }

    static weak var shared: Setup?

    /// Open card (id) and whether it is currently showing "Completed"
    private(set) var map: String?
    private(set) var done = false
    /// Per hint: state and gaps measured during a playback (`frameRate`, `dynamicRange`)
    private(set) var snapshot: [String: State] = [:]
    private(set) var missing: [String: [String]] = [:]
    private(set) var later: Set<String> = []
    private(set) var off: Set<String>
    /// Raw values of the last check (control)
    private(set) var adjustmentAllowed: Bool?
    private(set) var isHDRPossible = false
    private(set) var isHDRActive = false

    /// Show on its own (launch, first playback). Off in control test mode, otherwise the card hides
    /// every automated interaction; `-setup-hints on|off` forces it.
    let automatic: Bool

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var shownAtStart = false
    @ObservationIgnored private var shownBeforePlayback = false
    @ObservationIgnored private var waitFor: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var isAwaitingReturn = false

    static let offKey = "app.hints_off"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        off = Set((defaults.string(forKey: Self.offKey) ?? "").split(separator: ",").map(String.init))
        switch LaunchArguments.value("-setup-hints") {
        case "on"?: automatic = true
        case "off"?: automatic = false
        default: automatic = !LaunchArguments.isControlInTest && !LaunchArguments.measurementRun
        }
        Self.shared = self
        check()
    }

    func state(_ id: String) -> State { snapshot[id] ?? .unknown }

    /// Rereads the state of all hints
    func check() {
        var s: [String: State] = [:]
        for h in SetupHint.all { s[h.id] = determine(h.id) }
        snapshot = s
    }

    private func determine(_ id: String) -> State {
        #if os(tvOS)
        let m = Self.window()?.avDisplayManager
        adjustmentAllowed = m?.isDisplayCriteriaMatchingEnabled
        isHDRPossible = HDRCapability.value ?? false  // read in the background; when the value arrives, HDRFaehigkeit checks again
        isHDRActive = (Self.window()?.windowScene?.screen ?? UIScreen.main).currentEDRHeadroom > 1.001
        switch id {
        case "content_adjust":
            // One property for both switches: false means both off. If only one is off, only the measurement
            // during a playback shows it (`measured`).
            guard let a = adjustmentAllowed else { return .unknown }
            return a && (missing[id] ?? []).isEmpty ? .done : .open
        case "hdr_output":
            // Detectable only: the TV supports HDR (eligibleForHDRPlayback), the output runs SDR and nothing switches.
            // If the TV cannot do HDR according to tvOS (even if the panel could), it is not detectable.
            guard isHDRPossible else { return .unknown }
            if isHDRActive || adjustmentAllowed == true { return .done }
            return .open
        default: return .unknown
        }
        #else
        // iOS and macOS switch on their own or have no such setting that could be read reliably
        return .unknown
        #endif
    }

    /// Next hint that should appear on its own
    /// `ignoringLater`: before the first playback the card comes back, even if "Later" was chosen at launch
    private func next(ignoringLater: Bool = false) -> SetupHint? {
        for h in SetupHint.all {
            guard state(h.id) == .open, !off.contains(h.id) else { continue }
            if later.contains(h.id), !ignoringLater { return nil }
            return h
        }
        return nil
    }

    /// Hints that are currently open (settings, playback menu)
    var open: [SetupHint] { SetupHint.all.filter { state($0.id) == .open } }

    // MARK: Flow

    /// At launch (after pairing, before the library): once per launch
    func showAtLaunch() {
        guard automatic, !shownAtStart, map == nil else { return }
        check()
        guard let h = next() else { return }
        shownAtStart = true
        map = h.id
        LaunchArguments.log("SETUP card \(h.id) at launch")
    }

    /// Before the first playback of this launch: shows the card and waits until it is closed
    func beforePlayback() async {
        guard automatic, !shownBeforePlayback else { return }
        shownBeforePlayback = true
        check()
        guard map == nil, let h = next(ignoringLater: true) else { return }
        map = h.id
        LaunchArguments.log("SETUP card \(h.id) before playback")
        await withCheckedContinuation { waitFor.append($0) }
    }

    /// Manually (settings, "Why 60 Hz?", control): only while open
    @discardableResult func show(_ id: String) -> Bool {
        check()
        guard state(id) == .open else { return false }
        done = false
        map = id
        return true
    }

    func laterPressed() {
        if let k = map { later.insert(k) }
        closeHandle()
    }

    func openSettings() {
        #if canImport(UIKit)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        isAwaitingReturn = true
        LaunchArguments.log("SETUP opening \(url.absoluteString)")
        UIApplication.shared.open(url)
        #endif
    }

    /// The app is in front again (scenePhase active): check again right away, on success briefly "Completed", then continue
    func backInApp() {
        let k = map
        check()
        isAwaitingReturn = false
        guard let k, state(k) != .open else { return }
        done = true
        LaunchArguments.log("SETUP \(k) done")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if self.map == k, self.done { self.closeHandle() }
        }
    }

    /// Like the return into the app, for control without waiting
    func checkCard() {
        guard let k = map else { check(); return }
        check()
        if state(k) != .open { closeHandle() }
    }

    func setDisabled(_ id: String, _ on: Bool) {
        if on { off.insert(id) } else { off.remove(id) }
        defaults.set(off.sorted().joined(separator: ","), forKey: Self.offKey)
        if on, map == id { closeHandle() }
    }

    private func closeHandle() {
        map = nil
        done = false
        let w = waitFor
        waitFor = []
        w.forEach { $0.resume() }
    }

    // MARK: Measurement during playback

    /// A few seconds after a playback starts: did the device switch as requested? Detects whether only one
    /// of the switches is missing (frame rate: requested 23.976/24/25/30, measured around 60; dynamic range: requested
    /// HDR, output SDR).
    func checkPlayback() async {
        #if os(tvOS)
        try? await Task.sleep(for: .seconds(3))
        _ = DisplayMode.shared.snapshot() // starts the measurement
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled, case .object(let o) = DisplayMode.shared.snapshot(), o["switch_running"]?.bool != true,
              o["adjust_allowed"]?.bool == true, case .object(let k)? = o["criteria"] else { return }
        var gap: [String] = []
        if let r = k["frame_rate"]?.number, r > 20, r < 31, let hz = o["measured_hz"]?.number, hz > 45, abs(hz - 2 * r) > 1 {
            gap.append("frame_rate")
        }
        if let d = k["dynamic_range"]?.text, d != "sdr", o["hdr_possible"]?.bool == true, o["hdr_active"]?.bool == false {
            gap.append("dynamic_range")
        }
        LaunchArguments.log("SETUP measurement: requested \(k["frame_rate"]?.number ?? 0) \(k["dynamic_range"]?.text ?? "-"), "
                           + "measured \(o["measured_hz"]?.number ?? 0) Hz, hdr_aktiv \(o["hdr_active"]?.bool ?? false), missing \(gap)")
        missing["content_adjust"] = gap
        check()
        #endif
    }

    /// Text for the card when the measurement found only one switch missing
    func missingText(_ id: String) -> String? {
        switch missing[id] ?? [] {
        case ["frame_rate"]: String(localized: "Measured: “Match Frame Rate” is off.")
        case ["dynamic_range"]: String(localized: "Measured: “Match Dynamic Range” is off.")
        case let f where f.count == 2: String(localized: "Measured: both switches are off.")
        default: nil
        }
    }

    // MARK: Control

    func json() -> JSONValue {
        check()
        let h: [JSONValue] = SetupHint.all.map { h in
            ["id": .text(h.id), "title": .text(h.title), "state": .text(state(h.id).rawValue),
             "missing": .list((missing[h.id] ?? []).map { .text($0) }), "never_ask": .bool(off.contains(h.id)),
             "later": .bool(later.contains(h.id))]
        }
        return ["hints": .list(h), "adjust_allowed": adjustmentAllowed.map { .bool($0) } ?? .null,
                "hdr_possible": .bool(isHDRPossible), "hdr_active": .bool(isHDRActive),
                "card": map.map { .text($0) } ?? .null, "done": .bool(done)]
    }

    func confirm(_ id: String, action: String) throws -> JSONValue {
        guard SetupHint.with(id) != nil else { throw ControlError("unknown_notice", "Unknown hint \(id).", status: 404) }
        switch action {
        case "show":
            guard show(id) else { throw ControlError("notice_done", "\(id) is not open.", status: 409) }
        case "later":
            later.insert(id)
            if map == id { closeHandle() }
        case "check": checkCard()
        case "never_ask": setDisabled(id, true)
        case "ask_again": setDisabled(id, false); later.remove(id)
        default:
            throw ControlError("invalid_request", "action: show, later, check, never_ask or ask_again.", status: 400)
        }
        return json()
    }

    #if canImport(UIKit)
    static func window() -> UIWindow? {
        if let f = DisplayMode.shared.window { return f }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
    }
    #endif
}

// MARK: - Card

/// The card of a hint, full screen. Identifiers `hint:<id>`, `hint_step:<n>`, `hint_frame`,
/// `hint_settings`, `hint_later`, `hint_done`.
struct SetupCard: View {
    @Environment(Setup.self) private var setup
    let hint: SetupHint
    @FocusState private var focus: String?

    #if os(tvOS)
    static let reason = Color.black
    #elseif os(iOS)
    static let reason = Color(uiColor: .systemBackground)
    #else
    static let reason = Color(nsColor: .windowBackgroundColor)
    #endif

    #if os(tvOS)
    static let width: CGFloat = 1500
    static let typeface = Font.body
    #else
    static let width: CGFloat = 640
    static let typeface = Font.body
    #endif

    var body: some View {
        Group {
            if setup.done {
                VStack(spacing: 24) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 96)).foregroundStyle(Color.success)
                        .accessibilityHidden(true)
                    Text("Completed").font(.title)
                }
                .accessibilityElement(children: .combine)
                .identifier("hint_done")
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.reason.ignoresSafeArea())
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text(hint.title).font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .identifier("hint:\(hint.id)")
                Text(hint.rationale).font(Self.typeface).fixedSize(horizontal: false, vertical: true)
                if let f = setup.missingText(hint.id) {
                    Text(f).font(Self.typeface).foregroundStyle(Color.warningText).fixedSize(horizontal: false, vertical: true)
                }
                stepsAndImage
                Text("Apple does not allow any app to change this setting itself. The button opens the Apple TV settings; then open this app again and it checks right away.")
                    .font(.callout).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 16) {
                    Button("Open Settings") { setup.openSettings() }
                        .buttonStyle(.borderedProminent)
                        .focused($focus, equals: "settings")
                        .identifier("hint_settings")
                    Button("Later") { setup.laterPressed() }
                        .focused($focus, equals: "later")
                        .identifier("hint_later")
                }
            }
            .frame(maxWidth: Self.width, alignment: .leading)
            .padding(48)
            .frame(maxWidth: .infinity)
        }
        .defaultFocus($focus, "settings")
        .task {
            try? await Task.sleep(for: .milliseconds(200))
            if focus == nil { focus = "settings" }
        }
        #if os(tvOS)
        // Menu button: like "Later"
        .onExitCommand { setup.laterPressed() }
        #endif
    }

    @ViewBuilder private var stepsAndImage: some View {
        let steps = VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(hint.steps.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(verbatim: "\(i + 1).").font(Self.typeface.weight(.semibold)).monospacedDigit()
                    Text(s).font(Self.typeface).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .identifier("hint_step:\(i + 1)")
            }
        }
        #if os(tvOS)
        HStack(alignment: .top, spacing: 60) {
            steps.frame(maxWidth: 720, alignment: .leading)
            SettingImage(content: hint.image).frame(width: 640)
        }
        #else
        steps
        SettingImage(content: hint.image).frame(maxWidth: 420)
        #endif
    }
}

/// Generated picture of a system settings page (not a screenshot): path, heading, rows with value,
/// the first one highlighted. For VoiceOver an image with a description.
struct SettingImage: View {
    struct Content: Equatable {
        let path: [String]
        let header: String
        let lines: [(String, String)]
        static func == (a: Content, b: Content) -> Bool {
            a.path == b.path && a.header == b.header && a.lines.map(\.0) == b.lines.map(\.0) && a.lines.map(\.1) == b.lines.map(\.1)
        }
    }
    let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: content.path.joined(separator: " › ")).font(.caption).foregroundStyle(Color.imageSecondaryText)
            Text(verbatim: content.header).font(.headline).foregroundStyle(Color.imageText)
            ForEach(Array(content.lines.enumerated()), id: \.offset) { i, z in
                HStack {
                    Text(verbatim: z.0)
                    Spacer()
                    Text(verbatim: z.1).fontWeight(.semibold)
                }
                .font(.callout)
                .foregroundStyle(i == 0 ? Color.black : Color.imageText)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(i == 0 ? Color.white : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(24)
        .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Picture of the settings page “\(content.header)”: \(content.lines.map { "\($0.0) \($0.1)" }.joined(separator: ", "))"))
        .accessibilityAddTraits(.isImage)
        .identifier("hint_frame")
    }
}

private extension Color {
    /// On the dark picture (0.16 white): 13.9:1 and 7.4:1 respectively
    static let imageText = Color(white: 0.96)
    static let imageSecondaryText = Color(white: 0.72)
}

/// Shows the card above the view as long as `setup.map` is set and `active` holds (the main view and the
/// settings each present it themselves, because tvOS allows only one full-screen cover at a time).
struct ShowSetupCard: ViewModifier {
    @Environment(Setup.self) private var setup
    let active: Bool

    func body(content: Content) -> some View {
        let open = Binding(get: { active && setup.map != nil }, set: { if !$0 { setup.laterPressed() } })
        #if os(macOS)
        content.sheet(isPresented: open) { map.frame(minWidth: 640, minHeight: 560) }
        #else
        content.fullScreenCover(isPresented: open) { map }
        #endif
    }

    @ViewBuilder private var map: some View {
        if let h = setup.map.flatMap(SetupHint.with) {
            SetupCard(hint: h)
                #if os(tvOS)
                .preferredColorScheme(.dark)
                #endif
        }
    }
}

extension View {
    func setupCard(active: Bool) -> some View { modifier(ShowSetupCard(active: active)) }
}

// MARK: - Settings

/// Section in the settings: the state of every detectable hint. Done only green; open with instructions
/// and "Don't ask again". Identifiers `setup:<id>`, `setup_show:<id>`, `setup_off:<id>`.
struct SetupSection: View {
    @Environment(Setup.self) private var setup

    var body: some View {
        let visible = SetupHint.all.filter { h in
            let z = setup.state(h.id)
            // Frame rate/HDR always with state (green too); further hints only while open
            return z == .open || (z == .done && h.id == "content_adjust")
        }
        if !visible.isEmpty {
            Section("Picture") {
                ForEach(visible) { h in line(h) }
            }
        }
    }

    @ViewBuilder private func line(_ h: SetupHint) -> some View {
        let open = setup.state(h.id) == .open
        HStack(spacing: 12) {
            Image(systemName: open ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(open ? Color.warningText : Color.success)
                .accessibilityHidden(true)
            Text(h.short)
            Spacer()
            Text(open ? h.shortOpen : h.shortDone).foregroundStyle(open ? Color.warningText : Color.success)
        }
        .accessibilityElement(children: .combine)
        .identifier("setup:\(h.id)")
        if open {
            Button("Show instructions") { setup.show(h.id) }
                .identifier("setup_show:\(h.id)")
            Toggle("Don’t ask again", isOn: Binding(get: { setup.off.contains(h.id) }, set: { setup.setDisabled(h.id, $0) }))
                .identifier("setup_off:\(h.id)")
        }
    }
}
