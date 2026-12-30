import CineviaEngine
import SwiftUI

// Finding a place in the film (design "Player: new controls", 23 Dec 2026): chapters with pictures and six sections each,
// the whole film as 24 scenes with zoom, the card with the target of a jump, and the sound panel. Back always leads one
// level up and in the end to where the panel was opened from (bar or film).

/// Sizes of the design (1920 x 1080 on the TV), smaller on the other platforms
enum PlayerMass {
    #if os(tvOS)
    static let scale: CGFloat = 1
    #elseif os(macOS)
    static let scale: CGFloat = 0.55
    #else
    static let scale: CGFloat = 0.5
    #endif
    static func u(_ x: CGFloat) -> CGFloat { x * scale }
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: max(u(size), 13), weight: weight)
    }
}

/// Positions of sections and scenes (pure functions)
enum FilmMap {
    static let sections = 6
    static let scenes = 24

    static func chapter(at t: Double, _ starts: [Double]) -> Int { max(0, starts.lastIndex { $0 <= t + 0.01 } ?? 0) }

    static func end(of i: Int, _ starts: [Double], duration: Double) -> Double { i + 1 < starts.count ? starts[i + 1] : max(duration, starts[i]) }

    static func sectionStarts(_ i: Int, _ starts: [Double], duration: Double) -> [Double] {
        guard starts.indices.contains(i) else { return [] }
        let a = starts[i], l = (end(of: i, starts, duration: duration) - a) / Double(sections)
        return (0..<sections).map { a + Double($0) * l }
    }

    /// Whole film, or the part behind cell `zoom` of it
    static func sceneStarts(zoom: Int?, duration: Double) -> [Double] {
        let cell = duration / Double(scenes)
        let a = zoom.map { Double($0) * cell } ?? 0, l = zoom == nil ? cell : cell / Double(scenes)
        return (0..<scenes).map { a + Double($0) * l }
    }

    static func scene(at t: Double, duration: Double) -> Int {
        guard duration > 0 else { return 0 }
        return min(scenes - 1, max(0, Int(t / duration * Double(scenes))))
    }

    static func jumpText(_ d: Double) -> String { (d < 0 ? "−" : "+") + TimeFormat.text(abs(d)) }

    /// "+10 s", "−5 min"
    static func jumpLabel(_ s: Int) -> String {
        let n = abs(s), sign = s < 0 ? "−" : "+"
        return sign + (n % 60 == 0 ? String(localized: "\(n / 60) min", comment: "Jump button in the player: minutes")
                                   : String(localized: "\(n) s", comment: "Jump button in the player: seconds"))
    }
}

/// A jump that runs by itself (button, click, arrow key): how far and where to. Several in a row add up (`jumpSeries`).
struct JumpNote: Equatable {
    var total: Double
    var target: Double

    init(_ series: PlaybackEngine.PendingJump) {
        total = series.target - series.origin
        target = series.target
    }

    /// With the bar the timeline shows the target. Phone and Mac: only far jumps, the small steps have their display at the side
    func isShown(barVisible: Bool) -> Bool {
        #if os(tvOS)
        !barVisible
        #else
        !barVisible && abs(total) >= 59.5
        #endif
    }

    /// "+1 min", "+40 s", "+1:10"
    var text: String {
        let s = Int(total.rounded())
        return abs(s) < 60 || s % 60 == 0 ? (s == 0 ? "0 s" : FilmMap.jumpLabel(s)) : FilmMap.jumpText(Double(s))
    }
}

/// "+1 min → 0:43:10" at the top of the picture
struct JumpIndicator: View {
    let note: JumpNote

    var body: some View {
        HStack(spacing: PlayerMass.u(18)) {
            Text(verbatim: note.text).font(PlayerMass.font(40, .bold))
            Image(systemName: "arrow.right").font(PlayerMass.font(28)).foregroundStyle(Palette.beside).accessibilityHidden(true)
            Text(verbatim: TimeFormat.text(note.target)).font(PlayerMass.font(40))
        }
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, PlayerMass.u(36)).padding(.vertical, PlayerMass.u(18))
        .background(Palette.surface.opacity(0.9), in: Capsule())
        .foregroundStyle(Palette.text)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .identifier("jump_indicator")
    }
}

/// Buttons in the player: glass, white with focus; `warning` stands out while something needs attention
struct PlayerButtonStyle: ButtonStyle {
    var isRound = false
    var warning = false
    var wide = false

    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration, isRound: isRound, warning: warning, wide: wide)
    }

    private struct Content: View {
        let configuration: ButtonStyleConfiguration
        let isRound: Bool
        let warning: Bool
        let wide: Bool
        @Environment(\.isFocused) private var focus

        var body: some View {
            configuration.label
                .font(PlayerMass.font(isRound ? 28 : 30, .semibold))
                .lineLimit(1)
                .padding(.horizontal, PlayerMass.u(isRound ? 30 : 22))
                .frame(minWidth: PlayerMass.u(isRound ? 72 : 150), maxWidth: wide ? .infinity : nil,
                       minHeight: max(PlayerMass.u(isRound ? 72 : 84), 44), alignment: wide ? .leading : .center)
                .foregroundStyle(focus ? Palette.surface : warning ? Color.warningText : Palette.text)
                .background(focus ? Palette.text : warning ? Color(red: 0.23, green: 0.17, blue: 0.07) : Color.white.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: PlayerMass.u(isRound ? 36 : 18), style: .continuous))
                .scaleEffect(configuration.isPressed ? 0.96 : focus ? (wide ? 1.02 : 1.05) : 1)
                .animation(.easeOut(duration: 0.12), value: focus)
                .contentShape(Rectangle())
        }
    }
}

/// Symbol on a player button. Fixed size: play and pause differ in width, the row must not move when they change
struct PlayerSymbol: View {
    let name: String
    var body: some View {
        Image(systemName: name)
            .font(PlayerMass.font(38, .semibold))
            .frame(width: PlayerMass.u(56), height: PlayerMass.u(56))
    }
}

/// Button that only shows its label (pictures and timeline draw their own focus)
struct PlainFocusStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle()).opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// Picture of the film at a position; with `moving` it plays from there without sound after a short moment
struct SceneImage: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let time: Double
    var moving = false
    /// Wait this long for the position to settle before reading
    var delay = 0.0
    @State private var image: CGImage?

    private struct Key: Equatable { var time: Double; var moving: Bool }

    var body: some View {
        Rectangle().fill(Palette.surface2)
            .overlay {
                if let i = image ?? engine.scenes?.cached(at: time) {
                    Image(decorative: i, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                }
            }
            .clipped()
            .task(id: Key(time: time, moving: moving && !reduceMotion)) {
                guard let scenes = engine.scenes else { return }
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                // The film comes first: read nothing while it is buffering
                while engine.isBuffering, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                guard !Task.isCancelled else { return }
                if let i = await scenes.still(at: time), !Task.isCancelled { image = i }
                guard moving, !reduceMotion else { return }
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                for await i in scenes.motion(at: time) { image = i }
            }
            .accessibilityHidden(true)
    }
}

/// Tile with picture and caption; the selected one has a white frame and plays
private struct SceneTile: View {
    let time: Double
    let width: CGFloat?
    let title: String
    var detail: String?
    let selected: Bool
    var dimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: PlayerMass.u(10)) {
            SceneImage(time: time, moving: selected)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(width: width)
                .clipShape(RoundedRectangle(cornerRadius: PlayerMass.u(14), style: .continuous))
                .opacity(dimmed ? 0.6 : 1)
                .overlay {
                    RoundedRectangle(cornerRadius: PlayerMass.u(17), style: .continuous)
                        .strokeBorder(Palette.text, lineWidth: selected ? max(PlayerMass.u(5), 3) : 0)
                        .padding(-PlayerMass.u(8))
                }
            Text(verbatim: title).font(PlayerMass.font(26, .semibold)).monospacedDigit().lineLimit(1)
                .foregroundStyle(selected ? Color.white : Palette.beside)
            if let detail { Text(verbatim: detail).font(PlayerMass.font(24)).monospacedDigit().foregroundStyle(Palette.beside).lineLimit(1) }
        }
        .frame(width: width, alignment: .leading)
    }
}

/// Closes the panel once the film runs at its new position. Taking the panel apart keeps the main thread busy for about 30 ms,
/// which the jump would have to wait for.
@MainActor private func closePanel(_ ui: AppUI, after engine: PlaybackEngine) {
    let wasChapters = ui.chaptersVisible
    Task {
        await engine.jumpLanded(limit: .milliseconds(150))
        // Closed by hand in the meantime, perhaps another one opened
        if ui.chaptersVisible == wasChapters { withAnimation { ui.closePanel() } }
    }
}

/// Chapters with pictures, below them the six sections of the selected one
struct ChapterBrowser: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppUI.self) private var ui
    @FocusState private var focus: String?
    @State private var selected = 0
    /// Section with the focus (tvOS) or touched once (other platforms)
    @State private var section: Int?
    @State private var isReady = false

    static func name(_ c: Chapter, _ i: Int) -> String { c.title ?? String(localized: "Chapter \(i + 1)") }

    private var starts: [Double] { engine.chapters.map(\.start.seconds) }

    var body: some View {
        let starts = starts
        let here = FilmMap.chapter(at: engine.currentTime, starts)
        VStack(alignment: .leading, spacing: PlayerMass.u(22)) {
            HStack(alignment: .firstTextBaseline) {
                Text("Chapter \(selected + 1) of \(starts.count)").font(PlayerMass.font(40, .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                #if os(tvOS)
                Text(section == nil ? "OK jumps · Down: sections · Back closes" : "OK jumps · Back: chapters")
                    .font(PlayerMass.font(26)).foregroundStyle(Palette.beside)
                #else
                Button("Close panel", systemImage: "xmark") { withAnimation { ui.closePanel() } }.labelStyle(.iconOnly).identifier("panel_close")
                #endif
            }
            .padding(.horizontal, PlayerMass.u(60))
            chapters(starts, here: here)
            Text("Sections of chapter \(selected + 1)").font(PlayerMass.font(28)).foregroundStyle(Palette.beside)
                .padding(.horizontal, PlayerMass.u(60))
            sections(starts)
        }
        .padding(.top, PlayerMass.u(130)).padding(.bottom, PlayerMass.u(40))
        .background { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: Palette.reason.opacity(0.9), location: 0.18),
                                             .init(color: Palette.reason, location: 0.6)], startPoint: .top, endPoint: .bottom).ignoresSafeArea() }
        #if os(tvOS)
        // The rows use the full width (design: 60 points on both sides), not the narrower safe area
        .ignoresSafeArea(edges: .horizontal)
        #endif
        .foregroundStyle(Palette.text)
        .environment(\.colorScheme, .dark)
        .onChange(of: focus) { old, new in focusMoved(from: old, to: new) }
        // Back in the sections (remote, control API): to the chapter they belong to
        .onChange(of: ui.inSections) { _, inside in
            guard !inside, section != nil else { return }
            section = nil
            focus = "chapter:\(selected + 1)"
        }
        .onChange(of: aim(starts), initial: true) { _, t in engine.jumpHints.positions = [t] }
        .onDisappear { ui.inSections = false; engine.jumpHints.positions = [] }
    }

    /// Where OK would jump to: fetched in advance
    private func aim(_ starts: [Double]) -> Double {
        guard starts.indices.contains(selected) else { return 0 }
        let times = FilmMap.sectionStarts(selected, starts, duration: engine.duration)
        return section.flatMap { times.indices.contains($0) ? times[$0] : nil } ?? starts[selected]
    }

    private func chapters(_ starts: [Double], here: Int) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: PlayerMass.u(25)) {
                    ForEach(Array(engine.chapters.enumerated()), id: \.offset) { i, c in
                        Button { choose(chapter: i) } label: {
                            SceneTile(time: starts[i] + 5, width: PlayerMass.u(340), title: Self.name(c, i),
                                      detail: i == here ? String(localized: "You are here") : TimeFormat.text(starts[i]),
                                      selected: i == selected && section == nil)
                        }
                        .buttonStyle(PlainFocusStyle())
                        .focused($focus, equals: "chapter:\(i + 1)")
                        .accessibilityLabel(Text(verbatim: "\(Self.name(c, i)), \(TimeFormat.text(starts[i]))"))
                        .accessibilityAddTraits(i == here ? .isSelected : [])
                        .identifier("chapter:\(i + 1)")
                        .id(i)
                    }
                }
                .padding(.horizontal, PlayerMass.u(60)).padding(.vertical, PlayerMass.u(12))
            }
            .frame(height: PlayerMass.u(300))
            #if os(tvOS)
            .focusSection()
            .focusEffectDisabled()
            .onMoveCommand { if $0 == .up { withAnimation { ui.closePanel() } } }
            #endif
            .defaultFocus($focus, "chapter:\(here + 1)", priority: .userInitiated)
            .onAppear {
                selected = here
                reader.scrollTo(here, anchor: .center)
                focus = "chapter:\(here + 1)"
                Task {
                    // The touch surface disappears at the same time and tvOS looks for a focus itself: insist briefly
                    for ms in [50, 150] {
                        try? await Task.sleep(for: .milliseconds(ms))
                        if !isReady, focus != "chapter:\(here + 1)" { focus = "chapter:\(here + 1)" }
                    }
                    isReady = true
                }
            }
        }
    }

    private func sections(_ starts: [Double]) -> some View {
        let times = FilmMap.sectionStarts(selected, starts, duration: engine.duration)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: PlayerMass.u(20)) {
                ForEach(Array(times.enumerated()), id: \.offset) { i, t in
                    Button { choose(section: i, at: t) } label: {
                        SceneTile(time: t + (i == 0 ? 5 : 0), width: PlayerMass.u(283),
                                  title: "\(selected + 1).\(i + 1) · \(TimeFormat.text(t))",
                                  selected: section == i, dimmed: section == nil)
                    }
                    .buttonStyle(PlainFocusStyle())
                    .focused($focus, equals: "section:\(i + 1)")
                    .identifier("section:\(i + 1)")
                }
            }
            .padding(.horizontal, PlayerMass.u(60)).padding(.vertical, PlayerMass.u(12))
        }
        .frame(height: PlayerMass.u(235))
        #if os(tvOS)
        .focusSection()
        .focusEffectDisabled()
        #endif
    }

    private func focusMoved(from old: String?, to new: String?) {
        guard let new, let n = Int(new.split(separator: ":").last ?? "") else { return }
        if new.hasPrefix("section:") {
            // Entering from above: always at the first section, not at the one that happens to lie below
            if old?.hasPrefix("chapter:") == true, n != 1, section == nil { focus = "section:1"; section = 0 } else { section = n - 1 }
            ui.inSections = true
        } else if old?.hasPrefix("section:") == true, n - 1 != selected {
            // Up out of the sections leads to their chapter, not to the one that happens to lie above
            focus = "chapter:\(selected + 1)"
        } else {
            section = nil
            ui.inSections = false
            selected = n - 1
        }
    }

    private func choose(chapter i: Int) {
        #if !os(tvOS)
        // Touch and mouse have no focus: the first tap shows the sections, the second one jumps
        guard i == selected, section == nil, isReady else { selected = i; section = nil; return }
        #endif
        jump(starts[i])
    }

    private func choose(section i: Int, at t: Double) {
        #if !os(tvOS)
        guard section == i else { section = i; return }
        #endif
        jump(t)
    }

    private func jump(_ t: Double) {
        engine.jump(to: t)
        closePanel(ui, after: engine)
    }
}

/// The whole film as 24 pictures; OK zooms into one of them, there OK jumps
struct SceneGrid: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppUI.self) private var ui
    @FocusState private var focus: Int?
    @State private var selected = 0

    var body: some View {
        let times = FilmMap.sceneStarts(zoom: ui.sceneZoom, duration: engine.duration)
        VStack(alignment: .leading, spacing: PlayerMass.u(26)) {
            HStack(alignment: .firstTextBaseline) {
                Text(ui.sceneZoom == nil ? String(localized: "The whole film at a glance") : String(localized: "Part from \(TimeFormat.text(times[0]))"))
                    .font(PlayerMass.font(42, .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                #if os(tvOS)
                Text(ui.sceneZoom == nil ? "OK zooms in · Play starts here · Back closes" : "OK jumps · Back zooms out")
                    .font(PlayerMass.font(26)).foregroundStyle(Palette.beside)
                #else
                Button(ui.sceneZoom == nil ? "Close panel" : "Back", systemImage: ui.sceneZoom == nil ? "xmark" : "chevron.left") { withAnimation { _ = ui.panelBack() } }
                    .labelStyle(.iconOnly).identifier("panel_close")
                #endif
            }
            grid(times)
        }
        .padding(.horizontal, PlayerMass.u(60)).padding(.vertical, PlayerMass.u(50))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.reason.opacity(0.96).ignoresSafeArea())
        .foregroundStyle(Palette.text)
        .environment(\.colorScheme, .dark)
        .defaultFocus($focus, ui.sceneFocus, priority: .userInitiated)
        .onAppear { select(FilmMap.scene(at: engine.currentTime, duration: engine.duration)) }
        .onChange(of: focus) { _, n in if let n { selected = n; ui.sceneFocus = n } }
        .onChange(of: times.indices.contains(selected) ? times[selected] : 0, initial: true) { _, t in engine.jumpHints.positions = [t] }
        .onDisappear { engine.jumpHints.positions = [] }
        .onChange(of: ui.sceneZoom) { old, new in select(new == nil ? old ?? 0 : 0) }
        #if os(tvOS)
        .onPlayPauseCommand { jump(times[selected]) }
        #endif
    }

    private func select(_ i: Int) {
        selected = i
        ui.sceneFocus = i
        focus = i
    }

    @ViewBuilder private func grid(_ times: [Double]) -> some View {
        #if os(tvOS)
        cells(times, columns: Array(repeating: GridItem(.flexible(), spacing: PlayerMass.u(20)), count: 6)).focusEffectDisabled().focusSection()
        #else
        ScrollView { cells(times, columns: [GridItem(.adaptive(minimum: 140), spacing: 12)]).padding(8) }
        #endif
    }

    private func cells(_ times: [Double], columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: PlayerMass.u(22)) {
            ForEach(Array(times.enumerated()), id: \.offset) { i, t in
                Button { choose(i, t) } label: {
                    SceneTile(time: t + (i == 0 && ui.sceneZoom == nil ? 5 : 0), width: nil, title: TimeFormat.text(t), selected: selected == i)
                }
                .buttonStyle(PlainFocusStyle())
                .focused($focus, equals: i)
                .identifier("scene:\(i + 1)")
            }
        }
    }

    private func choose(_ i: Int, _ t: Double) {
        #if !os(tvOS)
        guard selected == i else { selected = i; return }
        #endif
        if ui.sceneZoom == nil { withAnimation { ui.sceneZoom = i } } else { jump(t) }
    }

    private func jump(_ t: Double) {
        engine.jump(to: t)
        closePanel(ui, after: engine)
        engine.play()
    }
}

/// Target while searching on the timeline or holding: picture, distance, time and chapter
struct JumpCard: View {
    @Environment(PlaybackEngine.self) private var engine
    let origin: Double
    let target: Double
    /// While holding the target runs: pictures only every 30 s of film
    var isRunning = false

    var body: some View {
        let starts = engine.chapters.map(\.start.seconds)
        VStack(alignment: .leading, spacing: PlayerMass.u(14)) {
            SceneImage(time: isRunning ? (target / 30).rounded() * 30 : target, delay: isRunning ? 0 : 0.1)
                .frame(width: PlayerMass.u(640), height: PlayerMass.u(360))
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: FilmMap.jumpText(target - origin)).font(PlayerMass.font(52, .bold))
                Spacer()
                Text(verbatim: TimeFormat.text(target)).font(PlayerMass.font(36))
            }
            .monospacedDigit()
            .padding(.horizontal, PlayerMass.u(28))
            HStack(spacing: PlayerMass.u(10)) {
                if !starts.isEmpty { Text("Chapter \(FilmMap.chapter(at: target, starts) + 1) of \(starts.count)") }
                #if os(tvOS)
                if !starts.isEmpty, !isRunning { Text(verbatim: "·") }
                if !isRunning { Text("OK jumps, Back cancels") }
                #endif
            }
            .font(PlayerMass.font(26)).foregroundStyle(Palette.beside)
            .padding(.horizontal, PlayerMass.u(28)).padding(.bottom, PlayerMass.u(24))
        }
        .frame(width: PlayerMass.u(640))
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: PlayerMass.u(24), style: .continuous))
        .shadow(color: .black.opacity(0.7), radius: PlayerMass.u(40), y: PlayerMass.u(20))
        .foregroundStyle(Palette.text)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .identifier(isRunning ? "seek_preview" : "jump_card")
    }
}

/// Sound: is it in order, what helps, and the audio tracks to choose from
struct SoundPanel: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppUI.self) private var ui
    @Environment(AppSession.self) private var session
    @Environment(ServerConnection.self) private var server
    @FocusState private var focus: String?

    private var tracks: [TrackSummary] { engine.tracks.filter { $0.kind == "audio" && $0.isPlayable } }
    private var canCreate: Bool {
        engine.isAudioLimited && session.fileID != nil && server.canMaintain != false && !ui.soundRepair.isOpen(session.fileID)
    }

    var body: some View {
        let phase = ui.soundRepair.phase(session.fileID)
        VStack(alignment: .leading, spacing: PlayerMass.u(24)) {
            Text("Sound").font(PlayerMass.font(44, .bold)).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: PlayerMass.u(16)) {
                Text(title).font(PlayerMass.font(34, .bold)).foregroundStyle(engine.isAudioLimited ? Color.warningText : Color.success)
                Text(explanation).font(PlayerMass.font(28)).foregroundStyle(Palette.beside).fixedSize(horizontal: false, vertical: true)
                if engine.isAudioLimited { SoundRepairStatus(phase: phase, isPlaying: true).font(PlayerMass.font(26)) }
            }
            .padding(PlayerMass.u(32))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface2, in: RoundedRectangle(cornerRadius: PlayerMass.u(20), style: .continuous))
            .identifier("sound_status")
            ScrollView(showsIndicators: false) {
                VStack(spacing: PlayerMass.u(16)) {
                    if canCreate {
                        Button("Create Dolby Audio Now") {
                            guard let f = session.fileID else { return }
                            Task { await ui.soundRepair.start(file: f, server: server, cache: ui.jobs) }
                        }
                        .buttonStyle(PlayerButtonStyle(warning: true, wide: true))
                        .focused($focus, equals: "sound_create")
                        .identifier("sound_create")
                    }
                    ForEach(tracks) { t in
                        Button { session.selectAudio(t.number, engine: engine) } label: {
                            HStack {
                                Text(verbatim: Self.name(t))
                                Spacer()
                                if t.number == engine.selectedAudioTrack { Image(systemName: "checkmark") }
                            }
                        }
                        .buttonStyle(PlayerButtonStyle(wide: true))
                        .focused($focus, equals: "sound_track:\(t.number)")
                        .accessibilityAddTraits(t.number == engine.selectedAudioTrack ? .isSelected : [])
                        .identifier("sound_track:\(t.number)")
                    }
                    Button("Close panel") { withAnimation { ui.closePanel() } }
                        .buttonStyle(PlayerButtonStyle(wide: true))
                        .focused($focus, equals: "panel_close")
                        .identifier("panel_close")
                }
                .padding(.vertical, PlayerMass.u(12))
            }
            .scrollClipDisabled()
        }
        .padding(.horizontal, PlayerMass.u(52)).padding(.vertical, PlayerMass.u(70))
        .frame(maxWidth: PlayerMass.u(820), maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.surface.opacity(0.97).ignoresSafeArea())
        .foregroundStyle(Palette.text)
        .environment(\.colorScheme, .dark)
        #if os(tvOS)
        .focusSection()
        #endif
        .defaultFocus($focus, initial, priority: .userInitiated)
        .onAppear { focus = initial }
        // The button is gone after starting: the focus must not get lost with it
        .onChange(of: canCreate) { _, on in if !on { focus = "panel_close" } }
    }

    private var initial: String {
        canCreate ? "sound_create" : engine.selectedAudioTrack.map { "sound_track:\($0)" } ?? "panel_close"
    }

    static func name(_ t: TrackSummary) -> String {
        var s = t.language.isEmpty || t.language == "und" ? t.codec : "\(SoundRepair.language(t.language)) · \(t.codec)"
        if t.isLimited { s += " · " + String(localized: "limited", comment: "Sound panel: DTS track that plays only with limitations") }
        return s
    }

    private var title: String {
        if ui.soundRepair.isOpen(session.fileID), engine.isAudioLimited { return String(localized: "Dolby audio is being created") }
        return engine.isAudioLimited ? String(localized: "Limited audio") : String(localized: "Sound is fine")
    }

    private var explanation: String {
        let now = tracks.first { $0.number == engine.selectedAudioTrack }
        guard engine.isAudioLimited else {
            return now.map(Self.name) ?? String(localized: "No audio track is playing.")
        }
        let language = SoundRepair.language(now?.language)
        if session.fileID == nil { return String(localized: "\(language) plays as DTS. This device cannot play that properly.") }
        if server.canMaintain == false {
            return String(localized: "\(language) is only available as DTS here. This device cannot play that properly.") + " "
                + String(localized: "Creating it requires the permission maintain. Ask the server administrator.")
        }
        return String(localized: "\(language) is only available as DTS here. This device cannot play that properly. Your server can create a Dolby track from it.")
    }
}
