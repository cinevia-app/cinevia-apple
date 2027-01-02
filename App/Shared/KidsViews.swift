import CineviaControl
import CineviaProtocol
import SwiftUI

// Pages of the kids area. One row in the settings; everything else only for those who open it. Each page has few rows and
// each row says its state in words. Identifiers start with `kids_`.

/// Row in the settings. Only with a server that knows the kids area.
struct KidsSection: View {
    @Environment(AppUI.self) private var ui

    var body: some View {
        if ui.profile.kids.area != nil {
            Section {
                NavigationLink(value: SettingsDestination.kids) {
                    LabeledContent("Kids", value: state)
                }
                .identifier("kids_open")
            }
        }
    }

    private var state: String {
        guard ui.profile.kids.enabled else { return String(localized: "Off") }
        let names = ui.profile.children.map(\.name)
        return names.isEmpty ? String(localized: "On") : names.formatted(.list(type: .and))
    }
}

/// What a child finds instead of the settings: only the way back for the parents
struct ChildSettings: View {
    @Environment(AppUI.self) private var ui

    var body: some View {
        Form {
            Section {
                Button("For Parents") {
                    ui.settings = false
                    ui.profile.forParents()
                }
                .identifier("kids_parents")
            } footer: {
                Text("Settings are available in an adult profile.").foregroundStyle(.secondaryText)
            }
        }
    }
}

/// In place of the server page: only the way out for the parents. Identifiers `child_server`, `kids_parents`.
struct ChildServerPage: View {
    @Environment(AppUI.self) private var ui

    var body: some View {
        VStack(spacing: 24) {
            Text("Only parents can change the server.").multilineTextAlignment(.center).identifier("child_server")
            Button("For Parents") { ui.profile.cardOpen = true }.identifier("kids_parents")
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Server")
    }
}

/// Settings > Kids: set up, unlock or manage, depending on the state
struct KidsPage: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server

    var body: some View {
        let k = ui.profile.kids
        Group {
            if !k.enabled || ui.profile.settingUp {
                ChildSetup(withPin: true)
            } else if !k.unlocked {
                Form { ParentPinSection() }.kidsForm()
            } else {
                KidsList()
            }
        }
        .navigationTitle("Kids")
        .task { await k.load(server) }
    }
}

extension View {
    @ViewBuilder func kidsForm() -> some View {
        #if os(macOS)
        formStyle(.grouped)
        #else
        self
        #endif
    }

    @ViewBuilder func pinField() -> some View {
        #if os(iOS)
        keyboardType(.numberPad)
        #else
        self
        #endif
    }
}

/// Asks for the parent PIN and unlocks the rules on this device. Identifiers `kids_pin`, `kids_pin_ok`, `kids_message`.
struct ParentPinSection: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @State private var pin = ""
    @State private var message: String?
    @State private var isWorking = false

    var body: some View {
        Section {
            SecureField("Parent PIN", text: $pin).pinField().onSubmit(unlock).identifier("kids_pin")
            Button("Continue", action: unlock).disabled(pin.isEmpty || isWorking).identifier("kids_pin_ok")
            if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
        } footer: {
            Text("Forgotten? Whoever manages the server can set a new PIN there.").foregroundStyle(.secondaryText)
        }
    }

    private func unlock() {
        guard !isWorking, !pin.isEmpty else { return }
        isWorking = true
        Task {
            defer { isWorking = false; pin = "" }
            do { try await ui.profile.kids.unlock(pin, server: server); message = nil } catch { message = ErrorText.display(error) }
        }
    }
}

/// Name, age and, the first time, the parent PIN: one question per step
struct ChildSetup: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @Environment(\.dismiss) private var closeNow
    let withPin: Bool

    private enum Step { case name, age, pin, done }
    @State private var step = Step.name
    @State private var name = ""
    @State private var age: Int?
    @State private var pin = ""
    @State private var again = ""
    @State private var message: String?
    @State private var isWorking = false
    @State private var child: Profile?
    @State private var count: Int?
    @FocusState private var focus: String?

    var body: some View {
        Form {
            switch step {
            case .name:
                Section {
                    TextField("Name", text: $name).onSubmit(nameDone).focused($focus, equals: "name").identifier("kids_name")
                    Button("Continue", action: nameDone).disabled(cleanName.isEmpty).identifier("kids_continue")
                } header: {
                    Text("What is your child's name?")
                } footer: {
                    if withPin {
                        Text("The child gets its own simple view with films and shows for its age. Leaving it takes your PIN.").foregroundStyle(.secondaryText)
                    }
                }
            case .age:
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tile), spacing: 14)], spacing: 14) {
                        ForEach(1...17, id: \.self) { n in
                            Button { age = n; ageDone() } label: { Text("\(n)").font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44) }
                                .buttonStyle(.bordered)
                                .focused($focus, equals: "age:\(n)")
                                .accessibilityLabel("\(n) years")
                                .identifier("kids_age:\(n)")
                        }
                    }
                    .padding(.vertical, 8)
                } header: {
                    Text("How old is \(cleanName)?")
                } footer: {
                    Text("Only the age is stored, on your own server.").foregroundStyle(.secondaryText)
                }
                .disabled(isWorking)
            case .pin:
                Section {
                    SecureField("PIN, 4 to 8 digits", text: $pin).pinField().onSubmit { focus = "again" }.focused($focus, equals: "pin").identifier("kids_new_pin")
                    SecureField("Repeat PIN", text: $again).pinField().onSubmit(create).focused($focus, equals: "again").identifier("kids_new_pin_again")
                    Button("Done", action: create).disabled(isWorking || pin.isEmpty || again.isEmpty).identifier("kids_create")
                } header: {
                    Text("Your parent PIN")
                } footer: {
                    Text("For leaving the kids area and for all rules. One PIN for all children.").foregroundStyle(.secondaryText)
                }
            case .done:
                if let child {
                    Section {
                        if let count { Text("\(child.name) can watch \(count) films and shows rated up to \(child.fsk ?? 0).").identifier("kids_result") } else { Text("\(child.name) is set up.") }
                        Button("Start as \(child.name) on This Device") { use(child) }.focused($focus, equals: "start").identifier("kids_start")
                        Button("Not Now") { finish() }.identifier("kids_later")
                    } footer: {
                        Text("An age rating says a film is not harmful at that age, not that it is recommended. The rules apply in Cinevia only, not in other apps.")
                            .foregroundStyle(.secondaryText)
                    }
                }
            }
            if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
        }
        .kidsForm()
        .navigationTitle("Kids")
        .onDisappear { ui.profile.setupFinished() }
        .task(id: step) {
            // Each step starts where the answer goes; the row has to exist first
            try? await Task.sleep(for: .milliseconds(150))
            focus = switch step {
            case .name: "name"
            case .age: "age:6"
            case .pin: "pin"
            case .done: "start"
            }
        }
    }

    #if os(tvOS)
    private static let tile: CGFloat = 130
    #else
    private static let tile: CGFloat = 60
    #endif

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func nameDone() {
        guard !cleanName.isEmpty else { return }
        guard cleanName.count <= 40 else { message = String(localized: "Up to 40 characters, please."); return }
        message = nil
        step = .age
    }

    private func ageDone() { if withPin, !ui.profile.kids.unlocked { step = .pin } else { create() } }

    private func create() {
        guard let age, !isWorking else { return }
        let needsPin = !ui.profile.kids.unlocked
        if needsPin {
            guard pin.count >= 4, pin.count <= 8, pin.allSatisfy({ $0.isASCII && $0.isNumber }) else { message = String(localized: "The PIN needs 4 to 8 digits."); return }
            guard pin == again else { message = String(localized: "The two PINs differ."); again = ""; return }
        }
        isWorking = true
        message = nil
        Task {
            defer { isWorking = false }
            do {
                // The page switches to the list as soon as the area is on; the child must exist by then
                let new = try await ui.profile.addChild(name: cleanName, age: age, pin: needsPin ? pin : nil, server: server)
                count = await ui.profile.kids.count(fsk: new.fsk ?? 0, server: server)
                child = new
                step = .done
            } catch { message = ErrorText.display(error) }
        }
    }

    private func use(_ p: Profile) {
        Task {
            do {
                try await ui.profile.choose(p.id, pin: nil, server: server)
                ui.settings = false
            } catch { message = ErrorText.display(error) }
        }
    }

    private func finish() {
        ui.profile.setupFinished()
        if !withPin { closeNow() }
    }
}

/// The children and what applies to all of them
private struct KidsList: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @State private var confirmOff = false
    @State private var message: String?
    @AppStorage(KidsModel.pinAtStartKey) private var pinAtStart = false

    var body: some View {
        let children = ui.profile.children
        Form {
            Section {
                ForEach(children) { c in
                    NavigationLink { ChildPage(id: c.id) } label: {
                        HStack(spacing: 14) {
                            ProfileImage(profile: c, size: 44)
                            VStack(alignment: .leading) {
                                Text(c.name)
                                Text(ChildPage.summary(c)).font(.caption).foregroundStyle(.secondaryText)
                            }
                        }
                    }
                    .identifier("kids_child:\(c.id)")
                }
                NavigationLink("Add Child…") { ChildSetup(withPin: false) }.identifier("kids_add")
            }
            Section {
                NavigationLink("Titles Without a Rating") { UnratedPage() }.identifier("kids_unrated")
            } footer: {
                Text("Hidden from children until you release them.").foregroundStyle(.secondaryText)
            }
            Section {
                Toggle("PIN at Every Start", isOn: $pinAtStart).identifier("kids_pin_at_start")
                NavigationLink("Change Parent PIN…") { NewPinPage() }.identifier("kids_change_pin")
                Button("Turn Off Kids", role: .destructive) { confirmOff = true }.identifier("kids_off")
            } footer: {
                Text("With “PIN at Every Start” this device opens adult profiles only with the parent PIN. Children and releases are kept when you turn kids off.").foregroundStyle(.secondaryText)
            }
            if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
        }
        .kidsForm()
        .confirmationDialog("Turn off kids? All devices then show everything again.", isPresented: $confirmOff, titleVisibility: .visible) {
            Button("Turn Off", role: .destructive) {
                Task {
                    do { try await ui.profile.kids.switchOff(server: server); await ui.profile.load(server) } catch { message = ErrorText.display(error) }
                }
            }
        }
    }
}

private struct NewPinPage: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @Environment(\.dismiss) private var closeNow
    @State private var pin = ""
    @State private var again = ""
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                SecureField("PIN, 4 to 8 digits", text: $pin).pinField().identifier("kids_new_pin")
                SecureField("Repeat PIN", text: $again).pinField().onSubmit(save).identifier("kids_new_pin_again")
                Button("Save", action: save).disabled(pin.isEmpty || again.isEmpty).identifier("kids_save_pin")
            }
            if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
        }
        .kidsForm()
        .navigationTitle("Parent PIN")
    }

    private func save() {
        guard pin == again else { message = String(localized: "The two PINs differ."); again = ""; return }
        Task {
            do { try await ui.profile.kids.setPin(pin, server: server); closeNow() } catch { message = ErrorText.display(error) }
        }
    }
}

/// One child
struct ChildPage: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @Environment(\.dismiss) private var closeNow
    let id: String
    @State private var confirmDelete = false
    @State private var message: String?

    static func summary(_ c: Profile) -> String {
        let what = c.onlyReleased == true ? String(localized: "only what you release") : String(localized: "up to \(MetadataRows.fskText(c.fsk ?? 0))")
        return c.age.map { String(localized: "\($0) years, \(what)") } ?? what
    }

    var body: some View {
        if let c = ui.profile.list.first(where: { $0.id == id }) {
            Form {
                Section {
                    Picker("Visible", selection: Binding(get: { c.onlyReleased == true }, set: { v in change(ChildChange(onlyReleased: v)) })) {
                        Text("By Age").tag(false)
                        Text("Only What I Release").tag(true)
                    }
                    .identifier("kids_mode")
                    Picker("Age", selection: Binding(get: { c.age ?? 0 }, set: { v in change(ChildChange(age: v)) })) {
                        ForEach(0...17, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .identifier("kids_age")
                    if c.onlyReleased != true {
                        Picker("Highest Rating", selection: Binding(get: { c.fsk ?? 0 }, set: { v in change(ChildChange(fsk: v)) })) {
                            ForEach(Profile.fskLevels, id: \.self) { Text(MetadataRows.fskText($0)).tag($0) }
                        }
                        .identifier("kids_fsk")
                    }
                    NavigationLink("Released and Hidden") { DecisionsPage(id: id) }.identifier("kids_decisions")
                    // An older server names no times
                    if let t = c.times {
                        NavigationLink { KidsTimesPage(id: id) } label: { LabeledContent("Times", value: t.enabled ? String(localized: "On") : String(localized: "Off")) }
                            .identifier("kids_times")
                    }
                } footer: {
                    Text("Release or hide a film or a show directly on its page.").foregroundStyle(.secondaryText)
                }
                Section {
                    Button("Use This Device as \(c.name)") { use(c) }.identifier("kids_start")
                } footer: {
                    Text("The device then stays with \(c.name) until somebody enters the parent PIN.").foregroundStyle(.secondaryText)
                }
                Section {
                    Button("Delete \(c.name)", role: .destructive) { confirmDelete = true }.identifier("kids_delete")
                }
                if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
            }
            .kidsForm()
            .navigationTitle(c.name)
            .confirmationDialog("Delete \(c.name) with progress, watchlist and releases?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { delete() }
            }
        }
    }

    private func change(_ a: ChildChange) {
        Task {
            do { try await ui.profile.kids.update(id, a, server: server); message = nil } catch { message = ErrorText.display(error) }
            await ui.profile.load(server)
        }
    }

    private func use(_ c: Profile) {
        Task {
            do { try await ui.profile.choose(c.id, pin: nil, server: server); ui.settings = false } catch { message = ErrorText.display(error) }
        }
    }

    private func delete() {
        Task {
            do {
                try await ui.profile.kids.delete(id, server: server)
                closeNow()
                await ui.profile.load(server)
            } catch { message = ErrorText.display(error) }
        }
    }
}

/// What the parents decided for a child; a tap takes it back
private struct DecisionsPage: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    let id: String
    @State private var list: [ReleaseEntry]?
    @State private var message: String?

    var body: some View {
        Form {
            if let list {
                if list.isEmpty { Text("Nothing yet. The age rating applies.").foregroundStyle(.secondaryText) }
                ForEach([ReleaseRule.released, .hidden], id: \.rawValue) { rule in
                    let part = list.filter { $0.rule == rule }
                    if !part.isEmpty {
                        Section(rule == .released ? "Released by You" : "Hidden by You") {
                            ForEach(part, id: \.self.key) { e in
                                Button { takeBack(e) } label: {
                                    HStack {
                                        Text(e.name)
                                        Spacer()
                                        Image(systemName: "arrow.uturn.backward").foregroundStyle(.secondaryText).accessibilityHidden(true)
                                    }
                                }
                                .accessibilityHint(Text("Takes the decision back; the age rating applies again."))
                                .identifier("kids_decision:\(e.key)")
                            }
                        }
                    }
                }
            } else if message == nil { ProgressView() }
            if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
        }
        .kidsForm()
        .navigationTitle("Released and Hidden")
        .task { await load() }
    }

    private func load() async {
        do { list = try await ui.profile.kids.decisions(id, server: server); message = nil } catch { message = ErrorText.display(error) }
    }

    private func takeBack(_ e: ReleaseEntry) {
        guard let item = KidsModel.Item(e) else { return }
        Task {
            do { try await ui.profile.kids.decide(item, nil, child: id, server: server) } catch { message = ErrorText.display(error); return }
            await load()
        }
    }
}

private extension ReleaseEntry {
    var key: String { titleId ?? seriesId ?? name }
}

/// Going through what has no age rating: release or hide for all children, the row then disappears
private struct UnratedPage: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @State private var list: [UnratedEntry]?
    @State private var isWorking = false
    /// "<rule>:<key>" of the focused button
    @FocusState private var focus: String?
    @State private var message: String?

    var body: some View {
        Form {
            if let list {
                if list.isEmpty { Text("All done. Every title has a rating or your decision.").foregroundStyle(.secondaryText) }
                ForEach(list, id: \.key) { e in
                    HStack(spacing: 16) {
                        VStack(alignment: .leading) {
                            Text(e.name)
                            if let n = e.episodes { Text("\(n) episodes").font(.caption).foregroundStyle(.secondaryText) } else if let y = e.year {
                                Text(verbatim: "\(y)").font(.caption).foregroundStyle(.secondaryText)
                            }
                        }
                        Spacer()
                        Button("Release") { decide(e, .released) }.focused($focus, equals: Self.button(.released, e)).identifier("kids_release:\(e.key)").accessibilityLabel("Release \(e.name)").fixedSize()
                        Button("Hide") { decide(e, .hidden) }.focused($focus, equals: Self.button(.hidden, e)).identifier("kids_hide:\(e.key)").accessibilityLabel("Hide \(e.name)").fixedSize()
                    }
                    .buttonStyle(.bordered)
                    .lineLimit(2)
                }
            } else if message == nil { ProgressView() }
            if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
        }
        .kidsForm()
        .navigationTitle("Titles Without a Rating")
        .task {
            do { list = try await ui.profile.kids.unrated(server: server) } catch { message = ErrorText.display(error) }
        }
    }

    private static func button(_ rule: ReleaseRule, _ e: UnratedEntry) -> String { "\(rule.rawValue):\(e.key)" }

    private func decide(_ e: UnratedEntry, _ rule: ReleaseRule) {
        // A second press while the first one is on its way must not decide about the next title
        guard !isWorking, let item = KidsModel.Item(e) else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await ui.profile.kids.decide(item, rule, server: server)
                #if os(tvOS)
                // Stay on the same button, one row on, before the row goes: left alone, the focus jumps from "Hide" to "Release"
                if let l = list, let i = l.firstIndex(where: { $0.key == e.key }) {
                    if let next = i + 1 < l.count ? l[i + 1] : i > 0 ? l[i - 1] : nil {
                        focus = Self.button(rule, next)
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
                #endif
                list?.removeAll { $0.key == e.key }
                message = nil
            } catch { message = ErrorText.display(error) }
        }
    }
}

private extension UnratedEntry {
    var key: String { titleId ?? seriesId ?? name }
}

/// Button on the page of a film or a show; only with children, never in a child profile. Identifier `kids_release`.
struct ReleaseButton: View {
    @Environment(AppUI.self) private var ui
    let item: KidsModel.Item
    let name: String

    var body: some View {
        if ui.profile.kids.enabled, !ui.profile.children.isEmpty, !ui.profile.isChild {
            Button { ui.release = ReleaseTarget(item: item, name: name) } label: { Label("For Kids", systemImage: "figure.and.child.holdinghands") }
                .identifier("kids_release")
        }
    }
}

struct ReleaseTarget: Identifiable {
    let item: KidsModel.Item
    let name: String
    var id: String { item.id }
}

/// One switch per child: may see this or not. Presented by the main view like the settings, so that it does not inherit the
/// style of the page behind it.
struct ReleaseSheet: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @Environment(\.dismiss) private var closeNow
    let target: ReleaseTarget
    @State private var list: [ChildRelease]?
    @State private var message: String?

    var body: some View {
        let k = ui.profile.kids
        NavigationStack {
            Form {
                if !k.unlocked {
                    ParentPinSection()
                } else if let list {
                    Section {
                        ForEach(list, id: \.profileId) { c in
                            Toggle(c.name, isOn: Binding(get: { c.visible }, set: { v in decide(v ? .released : .hidden, c.profileId) }))
                                .accessibilityHint(c.rule == nil ? Text("by age") : Text("your decision"))
                                .identifier("kids_visible:\(c.profileId)")
                        }
                        if list.contains(where: { $0.rule != nil }) {
                            Button("Back to the Age Rating") { decide(nil, nil) }.identifier("kids_by_age")
                        }
                    } header: {
                        Text("Who may watch “\(target.name)”?")
                    } footer: {
                        if list.allSatisfy({ $0.rule == nil }) { Text("The age rating applies until you decide.").foregroundStyle(.secondaryText) }
                    }
                } else if message == nil { ProgressView() }
                if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
            }
            .kidsForm()
            .navigationTitle("For Kids")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { closeNow() }.identifier("kids_done") } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
        .task(id: k.unlocked) {
            guard k.unlocked else { return }
            do { list = try await k.releases(target.item, server: server); message = nil } catch { message = ErrorText.display(error) }
        }
    }

    private func decide(_ rule: ReleaseRule?, _ child: String?) {
        Task {
            do { list = try await ui.profile.kids.decide(target.item, rule, child: child, server: server); message = nil } catch { message = ErrorText.display(error) }
        }
    }
}
