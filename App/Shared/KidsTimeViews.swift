import CineviaControl
import CineviaEngine
import CineviaProtocol
import SwiftUI

// Pages of the time rules: "Times" for the parents, the goodbye for the child, and what parents can do for today.
// Identifiers start with `kids_`.

/// Settings > Kids > child > Times
struct KidsTimesPage: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    let id: String
    @State private var message: String?

    var body: some View {
        if let c = ui.profile.list.first(where: { $0.id == id }), let t = c.times {
            Form {
                Section {
                    Toggle("Time Rules", isOn: Binding(get: { t.enabled }, set: { v in change { $0.enabled = v } })).identifier("kids_times_on")
                    if t.enabled {
                        Picker("Counted In", selection: Binding(get: { t.unit }, set: { v in change { $0.unit = v } })) {
                            Text("Films and Episodes").tag(TimeUnit.pieces)
                            Text("Minutes").tag(TimeUnit.minutes)
                        }
                        .identifier("kids_unit")
                        NavigationLink { KidsDayPage(id: id, weekend: false) } label: {
                            LabeledContent("School Days", value: KidsTimeText.rule(t.schoolDay, t.unit))
                        }
                        .identifier("kids_school_days")
                        NavigationLink { KidsDayPage(id: id, weekend: true) } label: {
                            LabeledContent("Weekend", value: KidsTimeText.rule(t.weekend, t.unit))
                        }
                        .identifier("kids_weekend")
                    }
                } footer: {
                    Text("Never in the middle of a scene: an episode runs to its end, a film to the end of the chapter, at most 15 minutes longer. Counted over all devices, but only in Cinevia.")
                        .foregroundStyle(.secondaryText)
                }
                if t.enabled { KidsTodaySection(child: c) }
                if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
            }
            .kidsForm()
            .navigationTitle("Times")
        }
    }

    private func change(_ a: @escaping (inout ChildTimes) -> Void) {
        Task { message = await KidsDayPage.save(id, ui, server, a) }
    }
}

private struct KidsDayPage: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    let id: String
    let weekend: Bool
    @State private var message: String?

    var body: some View {
        if let t = ui.profile.list.first(where: { $0.id == id })?.times {
            let r = weekend ? t.weekend : t.schoolDay
            Form {
                Section {
                    if t.unit == .minutes {
                        Picker("Per Day", selection: bind(\.minutes, r)) {
                            ForEach(Self.with([30, 45, 60, 90, 120], r.minutes), id: \.self) { Text(KidsTimeText.minutes($0)).tag($0) }
                        }
                        .identifier("kids_amount")
                    } else {
                        Picker("Per Day", selection: bind(\.pieces, r)) {
                            ForEach(Self.with([1, 2, 3, 4], r.pieces), id: \.self) { Text(KidsTimeText.pieces($0)).tag($0) }
                        }
                        .identifier("kids_amount")
                    }
                    Picker("From", selection: bind(\.from, r)) {
                        ForEach(Self.with(["06:00", "08:00", "10:00", "12:00", "14:00", "16:00"], r.from).filter { $0 < r.to }, id: \.self) { Text(KidsTimeText.clock($0)).tag($0) }
                    }
                    .identifier("kids_from")
                    Picker("Until", selection: bind(\.to, r)) {
                        ForEach(Self.with(["17:00", "18:00", "18:30", "19:00", "19:30", "20:00", "21:00", "22:00"], r.to).filter { $0 > r.from }, id: \.self) { Text(KidsTimeText.clock($0)).tag($0) }
                    }
                    .identifier("kids_until")
                } footer: {
                    Text(weekend ? "Saturday and Sunday" : "Monday to Friday").foregroundStyle(.secondaryText)
                }
                if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
            }
            .kidsForm()
            .navigationTitle(weekend ? "Weekend" : "School Days")
        }
    }

    /// A value set elsewhere stays in the list
    private static func with<T: Comparable>(_ l: [T], _ v: T) -> [T] { l.contains(v) ? l : (l + [v]).sorted() }

    private func bind<T>(_ k: WritableKeyPath<ChildDayRule, T>, _ r: ChildDayRule) -> Binding<T> {
        Binding(get: { r[keyPath: k] }, set: { v in
            Task { message = await Self.save(id, ui, server) { if weekend { $0.weekend[keyPath: k] = v } else { $0.schoolDay[keyPath: k] = v } } }
        })
    }

    /// The rules follow the clock of the parent's device: a server in a container often runs in UTC
    static func save(_ id: String, _ ui: AppUI, _ server: ServerConnection, _ a: (inout ChildTimes) -> Void) async -> String? {
        guard var t = ui.profile.list.first(where: { $0.id == id })?.times else { return nil }
        a(&t)
        t.timeZone = TimeZone.current.identifier
        var text: String?
        do { try await ui.profile.kids.update(id, ChildChange(times: t), server: server) } catch { text = ErrorText.display(error) }
        await ui.profile.load(server)
        return text
    }
}

/// What applies today only. In the settings and, after the PIN, on the child's device.
struct KidsTodaySection: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    let child: Profile
    @State private var today: ChildToday?
    @State private var message: String?
    @State private var isWorking = false

    var body: some View {
        Section {
            // On the child's device the day is known already: the first row takes the focus right away
            if let t = today ?? (child.id == ui.profile.active ? ui.profile.kids.time.today : nil) {
                Text(KidsTimeText.left(t)).identifier("kids_today_left")
                if t.limited {
                    Button(child.times?.unit == .minutes ? "30 More Minutes" : "1 More Episode") { change(ChildTodayChange(more: true)) }.identifier("kids_more")
                }
                Toggle("Movie Night, No Limit Today", isOn: Binding(get: { t.evening }, set: { change(ChildTodayChange(evening: $0)) })).identifier("kids_evening")
                if !t.evening {
                    Toggle("Watching Together, Does Not Count", isOn: Binding(get: { t.togetherUntil != nil }, set: { change(ChildTodayChange(together: $0)) }))
                        .identifier("kids_together")
                }
            } else if message == nil { ProgressView() }
            if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
        } header: {
            Text("Only Today")
        }
        .disabled(isWorking)
        .task(id: child.times) {
            do { today = try await ui.profile.kids.time.read(child.id, server: server); message = nil } catch { message = ErrorText.display(error) }
        }
    }

    private func change(_ a: ChildTodayChange) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do { today = try await ui.profile.kids.time.change(child.id, a, server: server); message = nil } catch { message = ErrorText.display(error) }
        }
    }
}

/// The child's screens: over for today, does not fit, and behind the PIN the parents' part
struct KidsTimeScreen: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    let screen: KidsTime.Screen
    @FocusState private var focus: String?

    var body: some View {
        let k = ui.profile.kids.time
        Group {
            switch screen {
            case let .over(s):
                let (title, text) = goodbye(k.today)
                card("moon.stars.fill", title, text, id: "kids_over") {
                    Button("OK") { k.screen = nil }.buttonStyle(AppButtonStyle(kind: .white)).focused($focus, equals: "kids_ok").identifier("kids_ok")
                    Button("For Parents") { k.screen = .parents(s) }.buttonStyle(AppButtonStyle(kind: .glass)).focused($focus, equals: "kids_parents").identifier("kids_parents")
                }
            case let .tooLong(s):
                card("hourglass", String(localized: "This does not fit into today"),
                     String(localized: "It pauses at the end of a chapter and goes on tomorrow."), id: "kids_too_long") {
                    Button("Something Shorter") { k.screen = nil }.buttonStyle(AppButtonStyle(kind: .white)).focused($focus, equals: "kids_ok").identifier("kids_ok")
                    Button("Start Anyway") { k.startAnyway(s) }.buttonStyle(AppButtonStyle(kind: .glass)).focused($focus, equals: "kids_anyway").identifier("kids_anyway")
                }
            case let .parents(s): KidsParentsPage(resume: s)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func goodbye(_ t: ChildToday?) -> (String, String) {
        let name = ui.profile.activeProfile?.name ?? ""
        if let t, t.limited, t.reason == nil, let left = t.piecesLeft {
            return (String(localized: "A film is too long for today"), String(localized: "\(KidsTimeText.pieces(left)) still fits."))
        }
        if let t, KidsTimeText.isBefore(t), let from = t.from {
            return (String(localized: "It is not time yet"), String(localized: "See you at \(KidsTimeText.clock(from)), \(name)."))
        }
        return (String(localized: "That's all for today"), String(localized: "See you next time, \(name). It goes on tomorrow."))
    }

    private func card(_ symbol: String, _ title: String, _ text: String, id: String, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(spacing: Self.space) {
            Image(systemName: symbol).font(.system(size: Self.symbol)).foregroundStyle(.white.opacity(0.85)).accessibilityHidden(true)
            Text(title).font(.largeTitle.weight(.bold)).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader).identifier(id)
            Text(text).font(.title3).foregroundStyle(.secondaryText).multilineTextAlignment(.center)
            #if os(iOS)
            VStack(spacing: 14) { buttons() }.padding(.top, 12)
            #else
            HStack(spacing: 24) { buttons() }.padding(.top, 12)
            #endif
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .task(id: id) { try? await Task.sleep(for: .milliseconds(150)); focus = "kids_ok" }
    }

    #if os(tvOS)
    private static let symbol: CGFloat = 110
    private static let space: CGFloat = 32
    #else
    private static let symbol: CGFloat = 64
    private static let space: CGFloat = 18
    #endif
}

private struct KidsParentsPage: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    let resume: KidsTime.Start?
    @State private var message: String?

    var body: some View {
        let k = ui.profile.kids
        NavigationStack {
            Form {
                if !k.unlocked {
                    ParentPinSection()
                } else if let c = ui.profile.activeProfile, c.child == true {
                    if c.times?.enabled == true { KidsTodaySection(child: c) }
                    Section {
                        ForEach(ui.profile.list.filter { $0.id != c.id }) { p in
                            Button("Switch to \(p.name)") { change(p) }.identifier("kids_switch:\(p.id)")
                        }
                        Button("Back to \(c.name)") { back() }.identifier("kids_back")
                    }
                    if let message { Text(message).foregroundStyle(Color.warningText).identifier("kids_message") }
                }
            }
            .kidsForm()
            .navigationTitle("For Parents")
            #if !os(tvOS)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { close() }.identifier("kids_close") } }
            #endif
        }
        // Whoever leaves in any way leaves it locked
        .onDisappear { Task { await k.lock(server: server) } }
    }

    private func close() { ui.profile.kids.time.screen = nil }

    private func back() {
        let k = ui.profile.kids
        Task {
            await k.lock(server: server)
            await k.time.refresh(server)
            k.time.again(k.time.isOver ? nil : resume)
        }
    }

    private func change(_ p: Profile) {
        let k = ui.profile.kids
        Task {
            if p.pinSet {
                // Its own PIN: the profile card asks for it
                close()
                try? await Task.sleep(for: .milliseconds(600))
                ui.profile.cardOpen = true
                return
            }
            do {
                try await ui.profile.choose(p.id, pin: nil, server: server)
                close()
                await k.lock(server: server)
            } catch { message = ErrorText.display(error) }
        }
    }
}

private struct KidsTimePresenter: ViewModifier {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    @Environment(AppSession.self) private var session
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSettings.self) private var settings

    func body(content: Content) -> some View {
        @Bindable var k = ui.profile.kids.time
        let on = ui.profile.activeProfile?.child == true && ui.profile.activeProfile?.times?.enabled == true
        content
            .task(id: "\(on) \(ui.profile.active ?? "")") {
                k.play = { [server, session, engine, settings] s in
                    do {
                        try await LibraryPlayback.startPlaying(title: s.title, file: s.file, fromPoint: s.position, server: server, session: session,
                                                               engine: engine, settings: settings)
                    } catch { LaunchArguments.log("KIDS_TIME \(s.title): \(error)") }
                }
                if on { await k.run(server: server, session: session, engine: engine) } else { k.clear() }
            }
            .overlay(alignment: .top) {
                if k.endsSoon, session.playing {
                    // Dark ground: readable over a bright picture as well
                    Label("It ends soon, but not in the middle of the scene", systemImage: "moon.stars.fill")
                        .font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 24).padding(.vertical, 12)
                        .background(.black.opacity(0.75), in: Capsule())
                        .padding(.top, 40)
                        .accessibilityElement(children: .combine)
                        .identifier("kids_ends_soon")
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.default, value: k.endsSoon)
            #if os(tvOS)
            .fullScreenCover(isPresented: Binding(get: { k.screen != nil }, set: { if !$0 { k.screen = nil } })) { cover(k) }
            #elseif os(iOS)
            .fullScreenCover(isPresented: Binding(get: { k.screen != nil }, set: { if !$0 { k.screen = nil } })) { cover(k) }
            #else
            .sheet(isPresented: Binding(get: { k.screen != nil }, set: { if !$0 { k.screen = nil } })) { cover(k).frame(minWidth: 560, minHeight: 420) }
            #endif
    }

    @ViewBuilder private func cover(_ k: KidsTime) -> some View {
        if let s = k.screen {
            KidsTimeScreen(screen: s).background(Color.black.ignoresSafeArea()).preferredColorScheme(.dark)
        }
    }
}

extension View {
    func kidsTime() -> some View { modifier(KidsTimePresenter()) }
}
