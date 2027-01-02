import CryptoKit
import CineviaProtocol
import CineviaControl
import SwiftUI

// Age rating (youth protection): the highest FSK level the app shows, with PIN protection of the setting.
//
// Decision: titles above the limit are HIDDEN in lists (library, search, genres, series, Continue Watching,
// Top Shelf) and, if they are opened directly anyway (deep link, control, command via the server), LOCKED
// (detail page without versions, playback refused; can be unlocked with the PIN for this launch). Hidden because
// children would otherwise see posters and titles that are themselves not meant for them, and because a wall of locked tiles
// makes the library useless for children. Locked behind that, because there are ways around the list.
//
// The server says which titles have which FSK: `GET /title?fsk=18` (all with a known FSK) and `?fsk=<limit>`
// (up to the limit); episodes inherit the FSK of the series. Servers without metadata (no `GET /genres`) would ignore
// `fsk=` and return everything; there every title counts as "without FSK". Until the sets are loaded, nothing is allowed.
// The detail page judges by the title's own `metadata.fsk`.

@Observable @MainActor
final class AgeRating {
    enum Verdict: String {
        case freeSpace
        case overLimit = "over_limit"
        case unrated = "without_fsk"
        /// Sets from the server not loaded yet
        case unknown
    }

    static let levels = [0, 6, 12, 16, 18]
    static let pinLength = 4...8

    /// Highest level; nil = off
    private(set) var level: Int?
    /// Age rating of the active profile on the server (the server filters and locks: 403 age_rating). Here only for
    /// explaining; the device's own level applies in addition, the stricter one wins.
    private(set) var profileLimit: Int?
    private(set) var profileName: String?
    private(set) var profileWithoutFSK = false
    /// A child's profile: the parents release single titles above the limit, so only the server can judge
    private(set) var profileIsChild = false
    /// Show titles without a known FSK (default: hide)
    private(set) var showUnrated: Bool
    private(set) var pinSet: Bool
    /// Titles with a known FSK (`fsk=18`) and up to the limit (`fsk=<level>`)
    private(set) var withAgeRating: Set<String> = []
    private(set) var allowed: Set<String> = []
    /// Server knows metadata and `fsk=` (nil: not asked yet)
    private(set) var metadata: Bool?
    /// Level the sets apply to
    private(set) var loadedFor: Int?
    private(set) var loadedAt: Date?
    private(set) var message: String?
    /// Titles unlocked with the PIN for this launch
    private(set) var unlocked: Set<String> = []
    /// Failed attempts in a row; from 5 the input waits (60 s, then twice as long, at most an hour). Stored, so that ending
    /// the app does not end the wait
    private(set) var failedAttempts = 0
    private(set) var lockedTo: Date?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let store: any SecretStore
    @ObservationIgnored private var load: Task<Void, Never>?

    @ObservationIgnored private let now: () -> Date

    /// `store` and `now`: unit tests
    init(defaults: UserDefaults = .standard, store given: (any SecretStore)? = nil, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        // Launch arguments (-app.age_rating 12) come as text, stored values as a number
        let s = defaults.object(forKey: "app.age_rating") as? Int ?? defaults.string(forKey: "app.age_rating").flatMap { Int($0) }
        let limit = s.flatMap { Self.levels.contains($0) ? $0 : nil }
        level = limit
        showUnrated = defaults.bool(forKey: "app.age_rating_without_fsk")
        let failed = defaults.integer(forKey: Self.failedKey)
        failedAttempts = failed
        // Not longer than the wait itself, in case the clock was set back
        lockedTo = (defaults.object(forKey: Self.lockedKey) as? Date).map { min($0, now().addingTimeInterval(Self.wait(failed))) }
        #if DEBUG || TESTMODE
        // UI tests: known PIN only in memory (the keychain stays untouched)
        if let p = LaunchArguments.value("-age-rating-pin") {
            let a = InMemoryStore()
            a.write(Self.encrypted(p))
            store = a
        } else {
            store = given ?? KeychainStore(service: (Bundle.main.bundleIdentifier ?? "app") + ".age_rating", account: "pin")
        }
        #else
        store = given ?? KeychainStore(service: (Bundle.main.bundleIdentifier ?? "app") + ".age_rating", account: "pin")
        #endif
        switch store.read() {
        case .found: pinSet = true
        case .missing:
            pinSet = false
            // A limit without a PIN (e.g. after deleting the keychain) can no longer be changed: then off
            if limit != nil { level = nil; defaults.removeObject(forKey: "app.age_rating") }
        case .unreadable:
            // Locked: says nothing about the PIN. There is no limit without one, so the limit stays
            pinSet = limit != nil
        }
        Self.shared = self
    }

    var active: Bool { level != nil }

    /// The UI's (for paths without it: playback via control and the server path)
    static weak var shared: AgeRating?

    /// Before every playback of a server title: locked throws `ageRating` (403). Fetches the title (one request,
    /// only with a limit).
    static func checkPlayAllowed(_ title: String, server: ServerConnection) async throws {
        guard let f = shared else { return }
        // Limit of the profile: the server locks GET /titles/{id} (403 age_rating, arrives here as an error); in addition
        // the same rule here, in case a server only filters the lists (sample server: stream not locked)
        if let g = f.profileLimit {
            let t = try await server.title(title)
            // Answered for a child: allowed by rating or released by the parents; the server checks the stream as well
            if f.profileIsChild { return try f.checkDevice(t) }
            let freeSpace = t.metadata?.fsk.map { $0 <= g } ?? f.profileWithoutFSK
            guard freeSpace else {
                let text = ServerMessage.text(Message("age_rating", ["profile": .text(f.profileName ?? "")]))
                throw ControlError("age_rating", "Locked for the profile \(f.profileName ?? "-") (age rating).", status: 403, display: text)
            }
        }
        guard f.active, !f.unlocked.contains(title) else { return }
        try f.checkDevice(try await server.title(title))
    }

    /// The device's own limit
    private func checkDevice(_ t: Title) throws {
        guard active, !unlocked.contains(t.id) else { return }
        let u = verdict(t)
        guard shows(u) else {
            throw ControlError("age_rating", "Locked by the age rating: \(reason(u, fsk: t.metadata?.fsk))", status: 403)
        }
    }

    // MARK: Verdict

    /// By the server's sets (lists)
    func verdict(_ id: String) -> Verdict {
        guard let s = level, !unlocked.contains(id) else { return .freeSpace }
        if metadata == false { return .unrated }
        guard metadata == true, loadedFor == s else { return .unknown }
        if allowed.contains(id) { return .freeSpace }
        return withAgeRating.contains(id) ? .overLimit : .unrated
    }

    /// By the title's own metadata (detail page, playback)
    func verdict(_ t: Title) -> Verdict {
        guard let s = level, !unlocked.contains(t.id) else { return .freeSpace }
        guard let f = t.metadata?.fsk else { return .unrated }
        return f <= s ? .freeSpace : .overLimit
    }

    func shows(_ u: Verdict) -> Bool {
        switch u {
        case .freeSpace: true
        case .unrated: showUnrated
        case .overLimit, .unknown: false
        }
    }

    func visible(_ id: String) -> Bool { shows(verdict(id)) }

    /// Library entry: title by its ID, series by one of its episodes (they inherit the FSK of the series)
    func visible(_ e: LibraryEntry) -> Bool {
        guard active else { return true }
        switch e {
        case .title(let t): return visible(t.id)
        case .series(let s):
            let episodes = s.episodes.map(\.id) + [s.server?.firstEpisode.id].compactMap { $0 }
            return episodes.contains { visible($0) }
        }
    }

    /// Text for locked titles ("FSK 16 – allowed up to FSK 12")
    func reason(_ u: Verdict, fsk: Int?) -> String {
        let limit = level.map(MetadataRows.fskText) ?? ""
        switch u {
        case .overLimit: return String(localized: "\(fsk.map(MetadataRows.fskText) ?? String(localized: "Above the limit")) – allowed up to \(limit)")
        case .unrated: return String(localized: "No age rating – allowed up to \(limit)")
        default: return ""
        }
    }

    // MARK: Sets from the server

    /// Load the sets if a limit applies and they are missing or older than 10 minutes
    func loadIfNeeded(_ server: ServerConnection) async {
        guard let s = level else { return }
        if loadedFor == s, let a = loadedAt, Date().timeIntervalSince(a) < 600 { return }
        await load(server)
    }

    func load(_ server: ServerConnection) async {
        if let l = load { await l.value; return }
        let t = Task { @MainActor in
            defer { self.load = nil }
            guard let s = self.level, server.paired else { return }
            do {
                // Metadata on the server? Without GET /genres it does not know fsk= and would return everything.
                do { _ = try await server.genres(); self.metadata = true } catch let f as ControlError where f.status == 404 {
                    self.metadata = false; self.loadedFor = s; self.loadedAt = Date(); self.message = nil; return
                }
                let all = try await Self.ids(server, fsk: 18)
                let to = s >= 18 ? all : try await Self.ids(server, fsk: s)
                guard self.level == s else { return }
                self.withAgeRating = all
                self.allowed = to
                self.loadedFor = s
                self.loadedAt = Date()
                self.message = nil
                if LaunchArguments.diagnosis || LaunchArguments.isSet("-control-port") {
                    LaunchArguments.log("AGE_RATING up to \(s): \(to.count) allowed, \(all.count) with FSK")
                }
            } catch {
                self.message = ErrorText.display(error)
            }
        }
        load = t
        await t.value
    }

    private static func ids(_ server: ServerConnection, fsk: Int) async throws -> Set<String> {
        var ids: Set<String> = [], after: Cursor?
        for _ in 0..<40 {
            let s = try await server.titlePage(search: "", after: after, limit: 500, fsk: fsk)
            ids.formUnion(s.items.map(\.id))
            guard let w = s.next else { break }
            after = w
        }
        return ids
    }

    // MARK: PIN and setting

    static func encrypted(_ pin: String, salt: Data? = nil) -> Data {
        let s = salt ?? Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let h = SHA256.hash(data: s + Data(pin.utf8))
        return Data((s.base64EncodedString() + ":" + Data(h).base64EncodedString()).utf8)
    }

    private static let failedKey = "app.age_rating_failed", lockedKey = "app.age_rating_locked_until"

    private static func wait(_ failed: Int) -> TimeInterval { min(3600, 60 * pow(2, Double(max(0, failed - 5)))) }

    private static var storageError: ControlError {
        ControlError("storage_error", "The keychain cannot be used right now.", status: 409,
                     display: String(localized: "The PIN cannot be read or saved right now. Please try again in a moment."))
    }

    /// Check the PIN (with a waiting time after failed attempts). Throws `pin_locked` (429), `pin_wrong` (403) or
    /// `storage_error` (409, keychain locked: no PIN is accepted).
    func checkPin(_ pin: String?) throws {
        if let b = lockedTo, b > now() {
            throw ControlError("pin_locked", "Too many wrong PINs; wait \(Int(b.timeIntervalSince(now()).rounded(.up))) s.", status: 429)
        }
        let d: Data
        switch store.read() {
        case .found(let x): d = x
        case .missing: return
        case .unreadable: throw Self.storageError
        }
        let parts = String(decoding: d, as: UTF8.self).split(separator: ":").map(String.init)
        guard let pin, parts.count == 2, let salt = Data(base64Encoded: parts[0]),
              Self.encrypted(pin, salt: salt) == d else {
            failedAttempts += 1
            if failedAttempts >= 5 { lockedTo = now().addingTimeInterval(Self.wait(failedAttempts)) }
            defaults.set(failedAttempts, forKey: Self.failedKey)
            defaults.set(lockedTo, forKey: Self.lockedKey)
            throw ControlError("pin_wrong", pin == nil ? "PIN fehlt." : "PIN falsch.", status: 403)
        }
        failedAttempts = 0
        lockedTo = nil
        defaults.removeObject(forKey: Self.failedKey)
        defaults.removeObject(forKey: Self.lockedKey)
    }

    /// Change the setting. With a PIN set only with it; the first limit needs a new PIN (4 to 8 digits).
    /// `off` also deletes the PIN.
    func set(pin: String?, level new: Int?, off: Bool = false, showUnrated show: Bool?, newPin: String?) throws {
        if pinSet { try checkPin(pin) }
        if let n = new, !Self.levels.contains(n) {
            throw ControlError("invalid_request", "level: 0, 6, 12, 16 or 18.", status: 400)
        }
        if let p = newPin, !(Self.pinLength.contains(p.count) && p.allSatisfy(\.isASCII) && p.allSatisfy(\.isNumber)) {
            throw ControlError("invalid_request", "new_pin: 4 to 8 digits.", status: 400)
        }
        let target = off ? nil : (new ?? level)
        if target != nil, !pinSet, newPin == nil {
            throw ControlError("pin_required", "Set a PIN for the age rating first (new_pin).", status: 400)
        }
        if target == nil {
            store.delete()
            pinSet = false
        } else if let p = newPin {
            guard store.write(Self.encrypted(p)) else { throw Self.storageError }
            pinSet = true
        }
        level = target
        if let z = target { defaults.set(z, forKey: "app.age_rating") } else { defaults.removeObject(forKey: "app.age_rating") }
        if let show {
            showUnrated = show
            defaults.set(show, forKey: "app.age_rating_without_fsk")
        }
        if loadedFor != level { loadedFor = nil; loadedAt = nil }
        unlocked = []
    }

    /// Unlock a locked title for this launch
    func unlock(_ title: String, pin: String) throws {
        try checkPin(pin)
        unlocked.insert(title)
    }

    /// Profile switched: remember the limit, rebuild the hide list (the server now shows other titles)
    func profileChanged(limit: Int?, name: String?, unrated: Bool = false, child: Bool = false) {
        profileLimit = limit
        profileIsChild = child
        profileWithoutFSK = unrated
        profileName = name
        loadedFor = nil
        loadedAt = nil
        unlocked = []
    }

    /// State for `get_age_rating` and `get_settings`
    func json(hiddenCount: Int? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["level": level.map { .whole($0) } ?? .null, "show_without_fsk": .bool(showUnrated),
                                     "pin_set": .bool(pinSet), "unlocked": .list(unlocked.sorted().map { .text($0) }),
                                     "profile_fsk": profileLimit.map { .whole($0) } ?? .null]
        if let n = profileName { o["profile"] = .text(n) }
        if let m = metadata { o["metadata"] = .bool(m) }
        if loadedFor != nil { o["with_fsk"] = .whole(withAgeRating.count); o["free"] = .whole(allowed.count) }
        if let a = hiddenCount { o["hidden"] = .whole(a) }
        if let b = lockedTo, b > now() { o["pin_locked_s"] = .whole(Int(b.timeIntervalSince(now()).rounded(.up))) }
        if let m = message { o["message"] = .text(m) }
        return .object(o)
    }

    var display: String {
        guard let s = level else { return String(localized: "Off") }
        return String(localized: "up to \(MetadataRows.fskText(s))")
    }
}

// MARK: - UI

/// Section of the settings: state and "Change …" (with PIN). Identifiers `app.ageRating`, `age_rating_change`.
struct AgeRatingSection: View {
    @Environment(AppUI.self) private var ui

    var body: some View {
        let f = ui.approval
        Section {
            if let g = f.profileLimit, let n = f.profileName {
                LabeledContent("Profile \(n)", value: String(localized: "up to \(MetadataRows.fskText(g))"))
                    .identifier("age_rating_profile")
            }
            LabeledContent("Highest Rating", value: f.display)
                .identifier("app.age_rating")
            if f.active {
                LabeledContent("Titles without a rating", value: f.showUnrated ? String(localized: "show") : String(localized: "hide"))
                    .identifier("app.age_rating_without_fsk")
            }
            // Own page in the settings stack (a second sheet over the settings sheet closed it on iOS)
            NavigationLink(f.pinSet ? String(localized: "Change…") : String(localized: "Set Up…")) { EditAgeRating() }
                .identifier("age_rating_change")
        } header: {
            Text("Age Rating")
        } footer: {
            Text(f.profileLimit != nil
                 ? "The server enforces the profile's age rating; the device's rating applies as well, and the stricter one wins. Titles above the limit are hidden; opened directly, they are blocked. A PIN protects the setting."
                 : "The app hides titles above the limit; opened directly, they are locked. A PIN protects this setting.")
                .foregroundStyle(.secondaryText)
        }
    }
}

/// Ask for the PIN, then limit, titles without FSK and (for the first limit) a new PIN. Identifiers `rating_pin`,
/// `rating_level`, `rating_without_fsk`, `rating_new_pin`, `rating_save`.
struct EditAgeRating: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @Environment(\.dismiss) private var closeNow
    @State private var pin = ""
    @State private var open = false
    @State private var level: Int?
    @State private var show = false
    @State private var newPin = ""
    @State private var message: String?

    var body: some View {
        let f = ui.approval
        Group {
            Form {
                if f.pinSet && !open {
                    Section {
                        SecureField("PIN", text: $pin)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .identifier("rating_pin")
                            .onSubmit(unlock)
                        Button("Continue", action: unlock).identifier("rating_continue")
                    } footer: {
                        Text("Enter the age rating PIN.").foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Section {
                        Picker("Highest Rating", selection: $level) {
                            Text("Off").tag(Int?.none)
                            ForEach(AgeRating.levels, id: \.self) { Text(MetadataRows.fskText($0)).tag(Int?.some($0)) }
                        }
                        .identifier("rating_level")
                        if level != nil {
                            Toggle("Show titles without a rating", isOn: $show).identifier("rating_without_fsk")
                            SecureField(f.pinSet ? String(localized: "New PIN (empty = unchanged)") : String(localized: "New PIN (4 to 8 digits)"),
                                        text: $newPin)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                                .identifier("rating_new_pin")
                        }
                        Button("Save", action: save).identifier("rating_save")
                    } footer: {
                        Text("“Off” also deletes the PIN.").foregroundStyle(.secondaryText)
                    }
                }
                if let message { Text(message).foregroundStyle(Color.warningText).identifier("rating_message") }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Age Rating")
        }
        .onAppear {
            level = f.level
            show = f.showUnrated
            open = !f.pinSet
        }
    }

    private func unlock() {
        do {
            try ui.approval.checkPin(pin)
            open = true
            message = nil
        } catch {
            message = ErrorText.display(error)
        }
    }

    private func save() {
        let f = ui.approval
        do {
            try f.set(pin: pin, level: level, off: level == nil, showUnrated: show, newPin: newPin.isEmpty ? nil : newPin)
            Task { await f.load(server) }
            closeNow()
        } catch {
            message = ErrorText.display(error)
        }
    }
}

/// Detail page of a locked title: reason and unlock with PIN (for this launch). Identifiers `locked`,
/// `rating_pin`, `rating_unlock`.
struct LockedSection: View {
    @Environment(AppUI.self) private var ui
    let title: Title
    let verdict: AgeRating.Verdict
    @State private var pin = ""
    @State private var message: String?

    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "lock.fill").accessibilityHidden(true)
                Text(ui.approval.reason(verdict, fsk: title.metadata?.fsk))
            }
            .foregroundStyle(Color.warningText)
            .accessibilityElement(children: .combine)
            .identifier("locked")
            SecureField("PIN", text: $pin)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .identifier("rating_pin")
                .onSubmit(unlock)
            Button("Unlock with PIN", action: unlock).identifier("rating_unlock")
            if let message { Text(message).foregroundStyle(Color.warningText) }
        } header: {
            Text("Locked by the Age Rating")
        }
    }

    private func unlock() {
        do {
            try ui.approval.unlock(title.id, pin: pin)
            message = nil
        } catch {
            message = ErrorText.display(error)
        }
    }
}
