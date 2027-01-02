import CineviaProtocol
import CineviaControl
import SwiftUI

// Profiles on the server (server session 14, docs/server.md "Profile"): GET /profile lists them (default profile first),
// GET /me names the active one (profile_id), PATCH /me with profile_id selects it for this device (with a PIN if the
// profile has one; the server checks it: 403 pin_wrong, after 5 failed attempts 429 pin_locked). Continue Watching,
// watchlist and offset then apply to the profile, the app reloads them. The server filters and blocks by the profile's
// age rating (403 age_rating); the device's own one applies in addition, the stricter one wins.
// With more than one profile the app shows the "Who's watching?" card at launch (focus on the one chosen last).
// A server without /profile (404 "unknown path") has no profiles: then everything stays as before.

extension Profile: @retroactive Identifiable {}

extension Profile {
    /// "#RRGGBB" as a color; without one a fixed color derived from the ID
    var displayColor: Color {
        if let f = color, f.hasPrefix("#"), f.count == 7, let v = Int(f.dropFirst(), radix: 16) {
            return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
        }
        let palette: [Color] = [.blue, .orange, .purple, .green, .pink, .teal]
        return palette[id.unicodeScalars.reduce(0) { $0 + Int($1.value) } % palette.count]
    }

    /// The server's symbol name (a-z, 0-9, _ -) as an SF Symbol; unknown ones as a person
    var displaySymbol: String {
        let known = ["house": "house.fill", "star": "star.fill", "heart": "heart.fill", "sun": "sun.max.fill",
                     "moon": "moon.fill", "bolt": "bolt.fill", "flower": "camera.macro", "ball": "soccerball",
                     "cat": "cat.fill", "dog": "dog.fill", "rocket": "airplane", "music": "music.note",
                     "crown": "crown.fill", "film": "film.fill", "game": "gamecontroller.fill", "person": "person.fill",
                     "child": "figure.child", "family": "figure.2.and.child.holdinghands"]
        // Symbol names that profiles created before protocol v2 may still carry on the server
        let older = ["stern": "star", "blitz": "bolt", "krone": "crown", "spiel": "game", "kind": "child"] // language-check: german-data
        return symbol.flatMap { known[older[$0] ?? $0] } ?? "person.fill"
    }

    func json(active: Bool) -> JSONValue {
        var o: [String: JSONValue] = ["profile_id": .text(id), "name": .text(name), "pin": .bool(pinSet), "standard": .bool(standard),
                                     "active": .bool(active)]
        o["color"] = color.map { .text($0) } ?? .null
        o["symbol"] = symbol.map { .text($0) } ?? .null
        o["fsk"] = fsk.map { .whole($0) } ?? .null
        if let z = showWithoutFsk { o["show_without_fsk"] = .bool(z) }
        return .object(o)
    }
}

/// Response of GET /profile
struct ProfileList: Decodable {
    var items: [Profile]
}

@Observable @MainActor
final class ProfilesModel {
    enum Status: String { case unknown, notSupported = "not_supported", present, failure }

    private(set) var snapshot = Status.unknown
    private(set) var list: [Profile] = []
    private(set) var active: String?
    /// "Who's watching?" card open (at launch with more than one profile, settings, control)
    var cardOpen = false
    /// Already chosen during this launch (the card then does not come up again by itself)
    private(set) var selected = false
    private(set) var message: String?
    /// Counts every switch; lists and sets reload afterwards
    private(set) var change = 0

    @ObservationIgnored private let defaults: UserDefaults
    /// After a switch (or the first load): age rating, title list, Continue Watching, watchlist, Top Shelf
    @ObservationIgnored var afterSwitch: ((Profile?) async -> Void)?

    /// Kids area of the server (Kids.swift)
    let kids = KidsModel()
    /// The device was unused for hours: an adult profile needs the parent PIN again, the card stays until then
    private(set) var idleLocked = false
    @ObservationIgnored private var wasIdle: Bool
    /// The result of setting up the first child is still being shown (KidsViews.swift)
    private(set) var settingUp = false

    /// Parameter: unit tests
    @ObservationIgnored private let cardAtStartup: Bool

    init(defaults: UserDefaults = .standard, cardAtStartup: Bool? = nil) {
        self.defaults = defaults
        self.cardAtStartup = cardAtStartup ?? Self.cardAtStartup
        wasIdle = KidsModel.wasIdle(defaults) || defaults.bool(forKey: KidsModel.pinAtStartKey)
    }

    var children: [Profile] { list.filter { $0.child == true } }
    /// The device is in a child profile: simple view, no settings, no technical details. As long as the server has not named
    /// the profile (not reachable at launch), what it said last applies: an outage must not open the parents' side.
    var isChild: Bool { activeProfile.map { $0.child == true } ?? rememberedChild }
    /// Last answer of this server: the device was in a child profile (stored per server)
    private(set) var rememberedChild = false
    /// Server that `list`, `active` and `rememberedChild` belong to
    @ObservationIgnored private var recalled: String?
    @ObservationIgnored private var retry: Task<Void, Never>?

    /// Before the first answer of a server (launch, server switched): forget the other server's profiles, take the stored state
    func recall(_ server: ServerConnection) {
        guard server.key != recalled else { return }
        // The same server, now known by its ID instead of its address: the stored state has moved along
        recalled = server.key
        list = []
        active = nil
        kids.forget()
        announced = false
        snapshot = .unknown
        loadedWhen = nil
        rememberedChild = server.key.map { defaults.bool(forKey: Self.childKey($0)) } ?? false
    }

    private func rememberChild(_ child: Bool, _ server: ServerConnection) {
        rememberedChild = child
        guard let k = server.key else { return }
        if child { defaults.set(true, forKey: Self.childKey(k)) } else { defaults.removeObject(forKey: Self.childKey(k)) }
    }

    nonisolated static func childKey(_ server: String) -> String { "app.profile_child." + server }

    /// Without an answer the state stays as remembered; ask again until the server answers
    private func retryLater(_ server: ServerConnection) {
        guard retry == nil else { return }
        retry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled else { return }
            self.retry = nil
            await self.back(server)
        }
    }

    /// The server is back (ConnectionWatchdog), or another try after a failure
    func back(_ server: ServerConnection) async {
        guard snapshot != .present || !kids.answered else { return }
        await load(server)
    }

    /// "For Parents" in a child profile: with time rules first what applies today, otherwise the profiles
    func forParents() {
        if isChild, activeProfile?.times?.enabled == true { kids.time.screen = .parents(nil) } else { cardOpen = true }
    }

    /// The card asks for the parent PIN before choosing this profile
    func needsParentPin(_ p: Profile) -> Bool {
        // Not known yet whether there is a parent PIN: a child's device has one
        guard kids.enabled || (isChild && !kids.answered) else { return false }
        // Another profile with its own PIN: the server asks for that one
        if idleLocked { return p.child != true && (p.id == active || !p.pinSet) }
        return isChild && p.id != active && (p.child == true || !p.pinSet)
    }

    /// Switches the kids area on (with `pin`) and creates the child; meanwhile the page stays with the setup
    func addChild(name: String, age: Int, pin: String?, server: ServerConnection) async throws -> Profile {
        settingUp = pin != nil
        do {
            if let pin { try await kids.setPin(pin, server: server) }
            let p = try await kids.create(name: name, age: age, server: server)
            await load(server)
            return p
        } catch {
            settingUp = false
            throw error
        }
    }

    func setupFinished() { settingUp = false }

    /// App in front or in the background: remember the time, after hours lock adult profiles
    func used(active isActive: Bool) {
        if isActive, KidsModel.wasIdle(defaults) { wasIdle = true; checkIdle() }
        // While the PIN is still due the pause stays on record, otherwise ending the app would get past it
        if !wasIdle, !idleLocked { KidsModel.used(defaults) }
    }

    private func checkIdle() {
        // Due until the server has said who uses the device and whether there is a parent PIN
        guard wasIdle, snapshot == .notSupported || (snapshot == .present && kids.answered) else { return }
        wasIdle = false
        guard kids.enabled, !isChild, !children.isEmpty, cardAtStartup else { return KidsModel.used(defaults) }
        idleLocked = true
        cardOpen = true
    }

    var activeProfile: Profile? { list.first { $0.id == active } }
    /// More than one profile: then there is the card, names in the Top Shelf and the row in the settings
    var hasSeveral: Bool { list.count > 1 }
    /// Last chosen on this device (per server)
    func last(_ server: ServerConnection) -> String? { server.entered.flatMap { defaults.string(forKey: Self.key($0.key)) } }

    private static func key(_ server: String) -> String { "app.profile." + server }

    @ObservationIgnored private var loadedWhen: Date?
    /// The card of this launch is still to come
    @ObservationIgnored private var cardDue = false
    /// What `afterSwitch` heard last: it empties the hide list of the age rating, so only for a change
    @ObservationIgnored private var announced = false
    @ObservationIgnored private var announcedProfile: Profile?
    @ObservationIgnored private var announcedSeveral = false
    @ObservationIgnored private var startLoadTask: Task<Void, Never>?

    /// GET /profile and GET /me (active profile of this device)
    func load(_ server: ServerConnection) async {
        recall(server)
        guard server.paired, let c = server.client else {
            snapshot = .unknown
            list = []
            active = nil
            // Without an access there is nothing left to protect, and no way to pair again from a child's view
            if rememberedChild, server.isAccessMissing { rememberChild(false, server) }
            return
        }
        let key = server.key
        do {
            let l = try await c.json(ProfileList.self, "GET", "/profiles")
            // Without the active profile there is no telling whether this is a child's device: then it counts as a failure
            let me: Me?
            do { me = try await server.me() } catch let f as ControlError where f.status == 404 { me = nil } catch {
                // Version 1.1.0 stored the profile, not that it is a child's
                if server.key == key, active == nil, let id = last(server), l.items.first(where: { $0.id == id })?.child == true {
                    rememberChild(true, server)
                }
                throw error
            }
            // Switched meanwhile: this answer is about the other server
            guard server.key == key else { return }
            list = l.items
            loadedWhen = Date()
            active = me?.profileId ?? list.first { $0.standard }?.id ?? list.first?.id
            await kids.load(server)
            guard server.key == key else { return }
            snapshot = .present
            // Otherwise the parent PIN may be due without anybody knowing
            if !kids.answered { retryLater(server) }
            message = nil
            rememberChild(activeProfile?.child == true, server)
            if let a = active, let e = server.entered { defaults.set(a, forKey: Self.key(e.key)) }
        } catch let f as ControlError where f.status == 404 && ServerConnection.isUnknownPath(f) {
            guard server.key == key else { return }
            snapshot = .notSupported
            list = []
            active = nil
            rememberChild(false, server)
        } catch is CancellationError {
            // Profile or server switched meanwhile: that one loads by itself
            return
        } catch {
            guard server.key == key else { return }
            if let f = error as? ControlError, server.isRevoked(f) {
                // Removed on the server: the parents pair the device again, for that it needs the server page
                list = []
                active = nil
                rememberChild(false, server)
            }
            snapshot = .failure
            message = ErrorText.display(error)
            retryLater(server)
            return
        }
        checkIdle()
        offerCard()
        if !announced || activeProfile != announcedProfile || hasSeveral != announcedSeveral { await announce() }
    }

    /// Card at launch: off with test arguments (-server, -title, -control-port) so tests do not get stuck on it;
    /// `-profilwahl on` turns it on for the test, `-profilwahl off` (or `-without-profilwahl`) always off
    static var cardAtStartup: Bool {
        if LaunchArguments.isSet("-without-profile-picker") { return false }
        switch LaunchArguments.value("-profile-picker") {
        case "on"?: return true
        case "off"?: return false
        default: return !LaunchArguments.isControlInTest && !LaunchArguments.measurementRun && LaunchArguments.value("-server") == nil && LaunchArguments.value("-title") == nil
        }
    }

    /// At launch (after pairing): fetch profiles, show the card if there are several
    func atStart(_ server: ServerConnection) async {
        // Deferred (startup sequence): the lists come from the server for this device's active profile anyway
        // The task starts a second time on pairing: wait for a running request, just loaded is enough
        recall(server)
        await StartupSequence.deferred("profile")
        if let t = startLoadTask {
            await t.value
            // Unless it was still about the server before this one
            if snapshot != .unknown { return }
        }
        cardDue = !selected
        if let g = loadedWhen, Date().timeIntervalSince(g) < 5, snapshot == .present { return offerCard() }
        let t = Task { @MainActor in await self.load(server) }
        startLoadTask = t
        await t.value
        startLoadTask = nil
    }

    /// The card of this launch, as soon as the profiles are there. A child stays where it is: the way out is "For Parents"
    private func offerCard() {
        guard cardDue, snapshot == .present else { return }
        cardDue = false
        if hasSeveral, !selected, !isChild, cardAtStartup { cardOpen = true }
    }

    /// PATCH /me with profile_id (and PIN if the profile has one). The server checks the PIN: 403 pin_wrong,
    /// 429 pin_locked; unknown profile 400 profile_unknown.
    func choose(_ id: String, pin: String?, server: ServerConnection) async throws {
        guard let p = list.first(where: { $0.id == id }) else {
            throw ControlError("not_found", "Profile \(id) does not exist.", status: 404)
        }
        guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.") }
        // After hours without use the server still has the adult profile: check the PIN here
        var pin = pin
        if idleLocked, needsParentPin(p) {
            guard let parent = pin else { throw ControlError("pin_required", "Parent PIN needed.", status: 403) }
            try await kids.unlock(parent, server: server)
            await kids.lock(server: server)
            pin = nil
        }
        let me = try await c.json(Me.self, "PATCH", "/me", body: ProfileSelection(profileId: id, pin: pin))
        // An answer from before the switch would bring the previous profile back
        server.forgetMe()
        active = me.profileId ?? id
        rememberChild(activeProfile?.child == true, server)
        if p.child == true { kids.locked() }
        idleLocked = false
        KidsModel.used(defaults)
        settingUp = false
        selected = true
        cardOpen = false
        change += 1
        if let e = server.entered { defaults.set(active, forKey: Self.key(e.key)) }
        LaunchArguments.log("PROFILE \(p.name) (\(id))")
        await announce()
    }

    private func announce() async {
        announced = true
        announcedProfile = activeProfile
        announcedSeveral = hasSeveral
        await afterSwitch?(activeProfile)
    }

    /// Close the card without switching (Menu button, Esc): the active profile stays
    func keep() {
        guard !idleLocked else { return }
        selected = true
        cardOpen = false
    }

    /// Event profile.changed (created, changed, removed): reload the list; a removed active profile means the
    /// default profile (the server switches the device itself)
    func changed(_ server: ServerConnection) async { await load(server) }

    func json() -> JSONValue {
        var o: [String: JSONValue] = ["snapshot": .text(snapshot.rawValue), "profile": .list(list.map { $0.json(active: $0.id == active) }),
                                     "active": active.map { .text($0) } ?? .null, "card": .bool(cardOpen), "selected": .bool(selected),
                                     "switch": .whole(change)]
        if let m = message { o["message"] = .text(m) }
        return .object(o)
    }
}

/// Circle with color and symbol, the name below it
struct ProfileImage: View {
    let profile: Profile
    var size: CGFloat = ProfilePickerCard.imageSize

    var body: some View {
        ZStack {
            Circle().fill(profile.displayColor.gradient)
            Image(systemName: profile.displaySymbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// "Who's watching?" card: one button per profile (focus on the one chosen last), a profile with a PIN asks for it.
/// Identifiers `profile_picker`, `profile:<id>`, `profile_pin`, `profile_pin_ok`, `profile_message`.
struct ProfilePickerCard: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @FocusState private var focus: String?
    @State private var pinFor: Profile?
    @State private var parentPin = false
    @State private var pin = ""
    @State private var message: String?
    @State private var isWorking = false

    #if os(tvOS)
    static let imageSize: CGFloat = 180
    #else
    static let imageSize: CGFloat = 96
    #endif

    var body: some View {
        let p = ui.profile
        VStack(spacing: 40) {
            Text("Who's watching?")
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if p.list.isEmpty {
                Text("The server does not answer. As soon as it is back, the parent PIN works here again.")
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 800)
                    .identifier("profile_offline")
                Button("Try Again", action: tryAgain)
                    .focused($focus, equals: "retry")
                    .disabled(isWorking)
                    .identifier("profile_retry")
                #if !os(tvOS)
                Button("Done") { p.keep() }.identifier("profile_close")
                #endif
            }
            HStack(spacing: 36) {
                ForEach(p.list) { profile in
                    Button { choose(profile) } label: {
                        VStack(spacing: 14) {
                            ProfileImage(profile: profile)
                            HStack(spacing: 6) {
                                Text(profile.name).font(.title3)
                                if profile.pinSet || p.needsParentPin(profile) { Image(systemName: "lock.fill").font(.caption).accessibilityHidden(true) }
                            }
                            if let f = profile.fsk, profile.child != true {
                                Text("up to \(MetadataRows.fskText(f))").font(.caption).foregroundStyle(.secondaryText)
                            }
                        }
                        .padding(12)
                    }
                    #if os(tvOS)
                    .buttonStyle(.card)
                    #else
                    .buttonStyle(.plain)
                    #endif
                    #if os(iOS)
                    .hoverEffect(.lift)
                    #endif
                    .focused($focus, equals: profile.id)
                    .accessibilityLabel(profile.name)
                    .accessibilityValue(profileValue(profile))
                    .accessibilityAddTraits(profile.id == p.active ? .isSelected : [])
                    .identifier("profile:\(profile.id)")
                    .disabled(isWorking)
                }
            }
            #if os(tvOS)
            .focusSection()
            #endif
            if let f = pinFor {
                VStack(spacing: 12) {
                    Text(parentPin ? "Parent PIN" : "PIN for \(f.name)").font(.headline)
                    SecureField("PIN", text: $pin)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .frame(maxWidth: 360)
                        .focused($focus, equals: "pin")
                        .onSubmit { choose(f, pin: pin) }
                        .identifier("profile_pin")
                    Button("Continue") { choose(f, pin: pin) }
                        .focused($focus, equals: "pin_ok")
                        .identifier("profile_pin_ok")
                        .disabled(pin.isEmpty || isWorking)
                }
                #if os(tvOS)
                .focusSection()
                #endif
            }
            if let message {
                Text(message).foregroundStyle(Color.warningText).identifier("profile_message")
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .identifier("profile_picker")
        .onAppear { focus = p.list.isEmpty ? "retry" : p.last(server) ?? p.active ?? p.list.first?.id }
        .onChange(of: p.list.isEmpty) { _, empty in if !empty { focus = p.active ?? p.list.first?.id } }
        #if os(tvOS)
        .onExitCommand {
            if pinFor != nil { pinFor = nil; pin = ""; message = nil } else { p.keep() }
        }
        #else
        .onKeyPress(.escape) {
            if pinFor != nil { pinFor = nil; pin = ""; message = nil } else { p.keep() }
            return .handled
        }
        #endif
    }

    /// Also looks for the same server at a new address: a child has no server page to enter one
    private func tryAgain() {
        isWorking = true
        Task {
            await ui.connection.tryNow()
            if ui.connection.separated { await server.findAgain() }
            await ui.profile.back(server)
            isWorking = false
            if ui.profile.list.isEmpty { focus = "retry" }
        }
    }

    private func profileValue(_ p: Profile) -> String {
        var parts: [String] = []
        if let f = p.fsk { parts.append(String(localized: "up to \(MetadataRows.fskText(f))")) }
        if p.pinSet { parts.append(String(localized: "with PIN")) }
        return parts.joined(separator: ", ")
    }

    private func choose(_ profile: Profile, pin: String? = nil) {
        let p = ui.profile
        // Profile with PIN: ask for it first (unless it already is the active one)
        if pin == nil, p.needsParentPin(profile) || (profile.pinSet && profile.id != p.active) {
            pinFor = profile
            parentPin = p.needsParentPin(profile)
            self.pin = ""
            message = nil
            Task { try? await Task.sleep(for: .milliseconds(150)); focus = "pin" }
            return
        }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await p.choose(profile.id, pin: pin, server: server)
                pinFor = nil
                self.pin = ""
                message = nil
            } catch {
                message = ErrorText.display(error)
                self.pin = ""
                if pinFor != nil { focus = "pin" }
            }
        }
    }
}

private struct ProfilePickerPresenter: ViewModifier {
    @Environment(AppUI.self) private var ui
    let active: Bool

    func body(content: Content) -> some View {
        let p = ui.profile
        let open = Binding(get: { active && p.cardOpen }, set: { if !$0, p.cardOpen { p.keep() } })
        #if os(macOS)
        content.sheet(isPresented: open) { ProfilePickerCard().frame(minWidth: 720, minHeight: 520) }
        #else
        content.fullScreenCover(isPresented: open) { ProfilePickerCard() }
        #endif
    }
}

extension View {
    func profilePickerCard(active: Bool) -> some View { modifier(ProfilePickerPresenter(active: active)) }
}

/// Row in the settings: active profile, "Switch Profile". Identifiers `profile_active`, `profile_switch`.
struct ProfileLine: View {
    @Environment(AppUI.self) private var ui

    var body: some View {
        let p = ui.profile
        if p.hasSeveral, let a = p.activeProfile {
            Section("Profile") {
                HStack(spacing: 14) {
                    ProfileImage(profile: a, size: 44)
                    VStack(alignment: .leading) {
                        Text(a.name)
                        if let f = a.fsk {
                            Text("Profile age rating: up to \(MetadataRows.fskText(f))").font(.caption).foregroundStyle(.secondaryText)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .identifier("profile_active")
                Button("Switch Profile…") {
                    ui.settings = false
                    p.cardOpen = true
                }
                .identifier("profile_switch")
            }
        }
    }
}
