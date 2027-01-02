#if os(macOS) || os(iOS)
import CineviaEngine
import SwiftUI
#if os(macOS)
import AppKit
#endif

// Keyboard and menu bar (macOS, iPad with keyboard; iPadOS shows the same commands in its menu bar and when
// holding the Command key):
// - Playback: Space, left/right arrows (holding skips faster like the touch surface on tvOS), with Shift
//   60 s, with Command one chapter, F full screen (Mac), Esc closes lists, exits full screen, then playback
// - File: Open File, Switch Server; Window: Picture in Picture; Help: Keyboard Shortcuts (Option-Cmd-K; Cmd-? opens the
//   Help menu, where the item is at the top)
// The commands are only active during playback: a disabled menu item does not take a key away from the library
// (search, arrows).

/// Detect holding an arrow key. Menu commands get the key repeat while held, but no release.
/// First press: one skip step. Repeats (Mac: `NSEvent.isARepeat`; iPad: interval below 0.2 s) start the accelerated
/// skipping 0.5 s after the first press (touch skipping, preview of the target time). Released: Mac on keyUp
/// (local event monitor), iPad after 0.3 s without a repeat; then playback jumps.
@MainActor
final class KeySeeking {
    static let shared = KeySeeking()
    static let holdThreshold: TimeInterval = 0.5
    static let repeatBelow: TimeInterval = 0.2
    static let pauseForRelease: TimeInterval = 0.3

    private var direction = 0
    private var earliest: Date?
    private var last: Date?
    private var end: Task<Void, Never>?

    func key(_ r: Int, engine: PlaybackEngine, step: Int, now: Date = Date()) {
        let t = TouchSeeking.shared
        t.engine = engine
        t.step = { step }
        #if os(macOS)
        let event = NSApp.currentEvent
        let retry = r == direction && event?.type == .keyDown && event?.isARepeat == true
        #else
        let retry = r == direction && last.map { now.timeIntervalSince($0) < Self.repeatBelow } == true
        #endif
        last = now
        if !retry {
            if t.preview != nil { t.holdEnds() }
            direction = r
            earliest = now
            t.step(r, touchGesture: "key")
            return
        }
        guard t.preview == nil, let e = earliest, now.timeIntervalSince(e) >= Self.holdThreshold else { return }
        t.holdBegins(r)
        #if os(macOS)
        // The release arrives as keyUp at the app's window (the menu command does not see it)
        if observer == nil {
            observer = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] ev in
                if ev.keyCode == 123 || ev.keyCode == 124 { self?.keyReleased() }
                return ev
            }
        }
        #endif
        end?.cancel()
        end = Task { [weak self] in
            // Safety net (Mac: keyUp missed, e.g. on a window switch; iPad: the only way)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, let l = self.last, Date().timeIntervalSince(l) < Self.pauseForRelease * Self.networkFactor else { break }
            }
            guard !Task.isCancelled else { return }
            self?.keyReleased()
        }
    }

    #if os(macOS)
    private var observer: Any?
    /// Mac: repeats come at least every 2 s (slowest setting); only after that does the key count as released
    private static let networkFactor: Double = 7
    #else
    private static let networkFactor: Double = 1
    #endif

    private func keyReleased() {
        end?.cancel()
        end = nil
        #if os(macOS)
        if let b = observer { NSEvent.removeMonitor(b); observer = nil }
        #endif
        if TouchSeeking.shared.preview != nil { TouchSeeking.shared.holdEnds() }
        direction = 0
        earliest = nil
    }
}

/// Playback keys that have no engine command of their own (Mac and iPad, see the control docs): S and A cycle
/// through the playable tracks (subtitles with "off" in between), Up/Down the volume in tenths.
/// Every change briefly shows as a hint over the picture (`AppUI.showHint`).
@MainActor
enum PlaybackKeys {
    static func subtitles(_ engine: PlaybackEngine, _ o: AppUI, _ session: AppSession) {
        let tracks = engine.tracks.filter { $0.kind == "subtitle" && $0.isPlayable }
        guard !tracks.isEmpty else { return }
        let i = tracks.firstIndex { $0.number == engine.selectedSubtitleTrack }
        let new: TrackSummary? = i.map { $0 + 1 < tracks.count ? tracks[$0 + 1] : nil } ?? tracks.first
        o.input()
        session.selectSubtitle(new?.number, engine: engine)
        o.showHint(new.map { String(localized: "Subtitles: \(Self.name($0))") } ?? String(localized: "Subtitles Off"))
    }

    static func audioTrack(_ engine: PlaybackEngine, _ o: AppUI, _ session: AppSession) {
        let tracks = engine.tracks.filter { $0.kind == "audio" && $0.isPlayable }
        guard tracks.count > 1 else { return }
        let i = tracks.firstIndex { $0.number == engine.selectedAudioTrack } ?? -1
        let new = tracks[(i + 1) % tracks.count]
        o.input()
        session.selectAudio(new.number, engine: engine)
        o.showHint(String(localized: "Audio: \(Self.name(new))"))
    }

    static func volume(_ engine: PlaybackEngine, _ o: AppUI, _ d: Float) {
        engine.volume = ((engine.volume + d) * 10).rounded() / 10
        o.showHint(String(localized: "Volume \(Int((engine.volume * 100).rounded())) %"))
    }

    /// Esc: first close lists, then (Mac) exit full screen, then stop playback; returns what happened
    @discardableResult
    static func esc(_ engine: PlaybackEngine, _ session: AppSession, _ o: AppUI) -> String {
        if o.nextEpisode.map != nil { o.nextEpisode.cancel(); return "next episode canceled" }
        if o.areTracksVisible { o.areTracksVisible = false; return "list closed" }
        if engine.pendingJump != nil { engine.cancelJump(); return "jump canceled" }
        if o.isPanelOpen { withAnimation { _ = o.panelBack() }; return "panel back" }
        #if os(macOS)
        if let w = primaryWindow, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); return "left full screen" }
        #endif
        session.closeNow(engine: engine)
        return "playback ended"
    }

    #if os(macOS)
    /// Playback window: the active one, otherwise the remembered main window (control, app not in front)
    static var primaryWindow: NSWindow? {
        NSApp.keyWindow ?? MacEveryday.window ?? NSApp.mainWindow
    }
    #endif

    static func name(_ t: TrackSummary) -> String {
        ([LanguageName.text(t.language), t.codec] + (t.name.map { [$0] } ?? []) + (t.isRecognized ? [String(localized: "recognised")] : []))
            .joined(separator: " · ")
    }
}

/// All keyboard shortcuts (overview with Option-Cmd-K, see the control docs)
@MainActor
enum KeyboardShortcuts {
    struct Entry: Identifiable {
        let keys: String
        let was: LocalizedStringKey
        var id: String { keys }
    }

    struct ItemGroup: Identifiable {
        let name: LocalizedStringKey
        let id: String
        let items: [Entry]
    }

    static func groups(step: Int) -> [ItemGroup] {
        var playback: [Entry] = [
            .init(keys: String(localized: "Space"), was: "Play or pause"),
            .init(keys: "←  →", was: "\(step) seconds back or forward; hold to skip faster"),
            .init(keys: "⇧←  ⇧→", was: "60 seconds back or forward"),
            .init(keys: "⌘←  ⌘→", was: "Previous or next chapter"),
            .init(keys: "⌘T", was: "Audio, Subtitles and Chapters"),
            .init(keys: "⌘K", was: "Chapter bar"),
        ]
        playback.append(.init(keys: "↑  ↓", was: "Louder or quieter"))
        playback.append(.init(keys: "S", was: "Next subtitle track or off"))
        playback.append(.init(keys: "A", was: "Next audio track"))
        playback.append(.init(keys: "I", was: "Show or hide diagnostics"))
        #if os(macOS)
        playback.append(.init(keys: "F", was: "Full screen on or off (also double-click)"))
        #endif
        #if os(macOS)
        playback.append(.init(keys: "Esc", was: "Close list, exit full screen, then stop playback"))
        #else
        playback.append(.init(keys: "Esc  ⌘.", was: "Close list, then stop playback"))
        #endif
        var app: [Entry] = [
            .init(keys: "⌘O", was: "Open File"),
            .init(keys: "⌘,", was: "Settings"),
        ]
        if PictureInPicture.supported { app.append(.init(keys: "⌥⌘P", was: "Picture in Picture")) }
        app.append(.init(keys: "⌥⌘K", was: "This overview (also in the Help menu, ⌘?)"))
        let library: [Entry] = [
            .init(keys: "↑ ↓ ← →", was: "Move between tiles"),
            .init(keys: "↩", was: "Open or play"),
            .init(keys: "Esc", was: "Back"),
            .init(keys: "⌘F", was: "Find"),
        ]
        return [.init(name: "Playback", id: "playback", items: playback),
                .init(name: "Library", id: "library", items: library),
                .init(name: "App", id: "app", items: app)]
    }
}

/// Overview of the keyboard shortcuts (Help > Keyboard Shortcuts, Option-Cmd-K)
struct KeyboardShortcutsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var closeNow

    var body: some View {
        NavigationStack {
            List {
                ForEach(KeyboardShortcuts.groups(step: settings.skipStep)) { g in
                    Section(g.name) {
                        ForEach(g.items) { e in
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: e.keys)
                                    .font(.body.monospaced())
                                    .frame(minWidth: 110, alignment: .leading)
                                Text(e.was).foregroundStyle(.secondaryText)
                            }
                            .accessibilityElement(children: .combine)
                            .identifier("shortcut:\(g.id):\(e.keys)")
                        }
                    }
                }
            }
            .navigationTitle("Keyboard Shortcuts")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { closeNow() }
                        .keyboardShortcut(.defaultAction)
                        .identifier("shortcut_done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 520)
        #endif
        .identifier("keyboard_shortcuts")
    }
}

/// Menu bar: Playback, File, Window, Help
struct PlaybackCommands: Commands {
    let engine: PlaybackEngine
    let session: AppSession
    let ui: AppUI
    let settings: AppSettings
    let pictureInPicture: PictureInPicture
    let server: ServerConnection
    let facade: AppFacade

    private var playing: Bool { session.playing }
    private var isListOpen: Bool { ui.areTracksVisible || ui.isPanelOpen }
    private var step: Int { settings.skipStep }

    var body: some Commands {
        CommandMenu("Playback") {
            Button(engine.state == .playing ? "Pause" : "Play") { ui.input(); engine.togglePlayPause() }
                .keyboardShortcut(onlyDuringPlayback(.space, []))
                .disabled(!playing)
            Divider()
            Button("Back \(step) seconds") { scrub(-1) }
                .keyboardShortcut(onlyDuringPlayback(.leftArrow, []))
                .disabled(!playing)
            Button("Forward \(step) seconds") { scrub(1) }
                .keyboardShortcut(onlyDuringPlayback(.rightArrow, []))
                .disabled(!playing)
            Button("Back 60 seconds") { scrub60(-1) }
                .keyboardShortcut(onlyDuringPlayback(.leftArrow, .shift))
                .disabled(!playing)
            Button("Forward 60 seconds") { scrub60(1) }
                .keyboardShortcut(onlyDuringPlayback(.rightArrow, .shift))
                .disabled(!playing)
            Button("Previous Chapter") { chapters(-1) }
                .keyboardShortcut(onlyDuringPlayback(.leftArrow, .command))
                .disabled(!playing || engine.chapters.isEmpty)
            Button("Next Chapter") { chapters(1) }
                .keyboardShortcut(onlyDuringPlayback(.rightArrow, .command))
                .disabled(!playing || engine.chapters.isEmpty)
            Divider()
            Button("Audio, Subtitles and Chapters") {
                ui.input()
                ui.areTracksVisible.toggle()
            }
            .keyboardShortcut(onlyDuringPlayback("t", .command))
            .disabled(!playing)
            Button("Chapter bar") { withAnimation { if ui.isPanelOpen { ui.closePanel() } else { ui.openPanel(.chapters) } } }
                .keyboardShortcut(onlyDuringPlayback("k", .command))
                .disabled(!playing || engine.chapters.isEmpty)
            if engine.angleCount > 1 {
                Menu("Angle") {
                    ForEach(1...engine.angleCount, id: \.self) { w in
                        Button {
                            engine.selectAngle(w)
                        } label: {
                            if engine.angle == w { Label("Angle \(w)", systemImage: "checkmark") } else { Text("Angle \(w)") }
                        }
                    }
                }
                .disabled(!playing)
            }
            Button("Switch Subtitles") { PlaybackKeys.subtitles(engine, ui, session) }
                .keyboardShortcut(onlyDuringPlayback("s", []))
                .disabled(!playing || !engine.tracks.contains { $0.kind == "subtitle" && $0.isPlayable })
            Button("Switch Audio Track") { PlaybackKeys.audioTrack(engine, ui, session) }
                .keyboardShortcut(onlyDuringPlayback("a", []))
                .disabled(!playing || engine.tracks.filter { $0.kind == "audio" && $0.isPlayable }.count < 2)
            Divider()
            // Not Up/Down while a list is open (the arrows select there)
            Button("Louder") { PlaybackKeys.volume(engine, ui, +0.1) }
                .keyboardShortcut(isListOpen ? nil : onlyDuringPlayback(.upArrow, []))
                .disabled(!playing)
            Button("Quieter") { PlaybackKeys.volume(engine, ui, -0.1) }
                .keyboardShortcut(isListOpen ? nil : onlyDuringPlayback(.downArrow, []))
                .disabled(!playing)
            Button(settings.hud ? "Hide Diagnostics" : "Show Diagnostics") { settings.hud.toggle() }
                .keyboardShortcut(onlyDuringPlayback("i", []))
                .disabled(!playing)
            #if DEBUG || TESTMODE
            // A/B comparison of smoothing for the visual check (SmoothingComparison.swift), only in test mode; text not
            // localized (tool for tests)
            Button("Compare smoothing (A/B)" as String) { SmoothingComparisonInput.switchOver(engine, ui, touchGesture: "key_g") }
                .keyboardShortcut(onlyDuringPlayback("g", []))
                .disabled(!playing)
            #endif
            Menu("Speed") {
                ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { r in
                    Button {
                        engine.setPlaybackRate(r)
                    } label: {
                        if engine.playbackRate == r { Label(AppFacade.rateText(r), systemImage: "checkmark") } else { Text(verbatim: AppFacade.rateText(r)) }
                    }
                }
            }
            .disabled(!playing)
            #if os(macOS)
            Divider()
            Button("Full Screen") { PlaybackKeys.primaryWindow?.toggleFullScreen(nil) }
                .keyboardShortcut(onlyDuringPlayback("f", []))
                .disabled(!playing)
            #endif
            Divider()
            Button("Stop Playback") { esc() }
                #if os(macOS)
                .keyboardShortcut(onlyDuringPlayback(.escape, []))
                #else
                // iPadOS does not pass a bare Esc key to the menu commands; it arrives as the cancel action
                .keyboardShortcut(playing ? .cancelAction : nil)
                #endif
                .disabled(!playing)
        }
        CommandGroup(replacing: .newItem) {
            Button("Open File…") {
                if playing { session.closeNow(engine: engine) }
                ui.path = []
                ui.openFile = true
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(ui.profile.isChild)
            Button("Switch Server…") {
                if playing { session.closeNow(engine: engine) }
                ui.settings = false
                ui.path = [.server]
                server.startSearch()
            }
            .disabled(ui.profile.isChild)
        }
        #if os(macOS)
        // iPadOS gives the search field this shortcut by itself
        CommandGroup(after: .textEditing) {
            Button("Find") { ui.find() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(playing || !server.paired)
        }
        #endif
        CommandGroup(after: .windowArrangement) {
            if PictureInPicture.supported {
                Button(pictureInPicture.active ? "Exit Picture in Picture" : "Picture in Picture") {
                    if pictureInPicture.active { pictureInPicture.stop() } else { try? pictureInPicture.start() }
                }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(!playing)
            }
        }
        CommandGroup(before: .help) {
            // Cmd-? belongs to macOS ("Show Help menu") and opens this menu with this item at the top; directly it is
            // Option-Cmd-K (like the keyboard commands in Final Cut and Logic). On German keyboards Cmd-/ is on Shift-7.
            Button("Keyboard Shortcuts") { ui.keyboardShortcutsShown = true }
                .keyboardShortcut("k", modifiers: [.command, .option])
            #if os(macOS)
            // Device runs: stutter log, cadence, listening test and feedback attachment as one file
            Button("Export Diagnostics …") { Task { await facade.saveDiagnostics() } }
            #endif
        }
    }

    /// Shortcuts only during playback: a disabled menu item with arrow or Space still took the key away from the
    /// library (selecting tiles with the arrows, search)
    private func onlyDuringPlayback(_ key: KeyEquivalent, _ mod: EventModifiers) -> KeyboardShortcut? {
        playing ? KeyboardShortcut(key, modifiers: mod) : nil
    }

    private func scrub(_ r: Int) {
        KeySeeking.shared.key(r, engine: engine, step: step)
    }

    /// Shift-arrow: 60 s with the same display as the skip step ("−60 s"), without holding
    private func scrub60(_ r: Int) {
        TouchSeeking.shared.engine = engine
        TouchSeeking.shared.jump(r, seconds: 60, touchGesture: "key_shift")
    }

    private func chapters(_ r: Int) {
        let now = engine.currentTime
        let starts = engine.chapters.map(\.start.seconds)
        // Back: start of the current chapter if more than 3 s into it, otherwise the one before (like Apple)
        let target: Double? = r > 0 ? starts.first { $0 > now + 0.5 } : (starts.last { $0 < now - 3 } ?? starts.first)
        if let target { ui.input(); engine.jump(to: target) }
    }

    /// Esc: first close lists, then (Mac) exit full screen, then stop playback
    private func esc() { PlaybackKeys.esc(engine, session, ui) }
}
#endif
