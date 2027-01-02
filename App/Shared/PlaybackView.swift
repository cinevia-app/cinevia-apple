import CineviaEngine
import CineviaControl
import SwiftUI

struct PlaybackView: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(PictureInPicture.self) private var pictureInPicture
    @Environment(AppSession.self) private var session
    @Environment(AppUI.self) private var ui
    @Environment(AppSettings.self) private var settings
    @Environment(ServerConnection.self) private var server
    @State private var pausedForScenes = false
    /// Version already switched over to its new Dolby track (once per playback)
    @State private var switchedFile: String?

    private struct SoundTick: Equatable { var file: String?; var limited: Bool }


    /// Whether the control bar is on screen
    private var isBarVisible: Bool { ui.isBarVisible(engine, session) }

    #if os(iOS)
    @State private var swipeStart: Double?
    #if DEBUG || TESTMODE
    /// Double tap in the center of the picture (does nothing else): if a tap follows within 0.6 s, that is the triple
    /// tap of the A/B comparison (SmoothingComparison.swift). Detected by hand: a SwiftUI gesture with three taps made
    /// every double tap wait, even as a simultaneous gesture (SpulGestenTests, the seek indicator came too late)
    @State private var centerDoubleTap: Date?
    #endif
    #endif

    private func toggleBar() {
        #if os(iOS) && (DEBUG || TESTMODE)
        if let t = centerDoubleTap, Date().timeIntervalSince(t) < 0.6 {
            centerDoubleTap = nil
            SmoothingComparisonInput.switchOver(engine, ui, touchGesture: "triple_tap")
            return
        }
        #endif
        if ui.controlsVisible && engine.state == .playing {
            withAnimation { ui.controlsVisible = false }
        } else {
            withAnimation { ui.input() }
        }
    }

    #if os(iOS)
    /// Double tap: left third back, right third forward; several in a row add up (display "−30 s")
    private func handleDoubleTap(near p: CGPoint) {
        let width = max(ui.size.width, 1)
        let r = p.x < width / 3 ? -1 : (p.x > width * 2 / 3 ? 1 : 0)
        guard r != 0 else {
            #if DEBUG || TESTMODE
            centerDoubleTap = Date()
            #endif
            return
        }
        TouchSeeking.shared.engine = engine
        TouchSeeking.shared.handleDoubleTap(r, step: settings.skipStep)
    }

    /// Swipe: the full width is 5 minutes (for shorter media the whole duration)
    private func swipe(_ g: DragGesture.Value) {
        let dx = g.translation.width, dy = g.translation.height
        if swipeStart == nil {
            guard abs(dx) > abs(dy) * 1.5, engine.duration > 0 else { return }
            swipeStart = engine.currentTime
        }
        guard let start = swipeStart else { return }
        let span = min(engine.duration, 300)
        TouchSeeking.shared.engine = engine
        TouchSeeking.shared.move(start + Double(dx / max(ui.size.width, 1)) * span, from: start)
    }

    private func swipeEnded(_ g: DragGesture.Value) {
        guard swipeStart != nil else { return }
        swipeStart = nil
        TouchSeeking.shared.dragEnded()
    }
    #endif

    var body: some View {
        @Bindable var o = ui
        ZStack {
            Color.black.ignoresSafeArea()
            VideoLayerView(engine: engine, outputRate: contentRate(engine))
                .ignoresSafeArea()
            SubtitleLayer()
                .ignoresSafeArea()
                .allowsHitTesting(false)
            if let h = ui.keyHint {
                VStack {
                    Text(verbatim: h)
                        .font(.headline)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(.white)
                        .identifier("keys_hint")
                    Spacer()
                }
                .padding(.top, 40)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            if ui.nextEpisode.map == nil, !ui.controlsVisible {
                AudioNotice()
            }
            if ui.nextEpisode.map == nil, !ui.isPanelOpen {
                AudioLimitedNotice()
            }
            // File on the server in motion (503 file_moving): the engine waits and holds the position; the notice
            // is shown over the picture even without the control bar (FileMotion.swift)
            if ui.fileMotion.waiting(file: session.fileID) {
                VStack {
                    FileMotionHint(display: ui.fileMotion)
                        .foregroundStyle(.white)
                        .environment(\.colorScheme, .dark)
                    Spacer()
                }
                .padding(.top, 90)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            #if os(tvOS)
            // At the end (without a next episode) the title's background image, blurred, instead of the last frame
            if engine.state == .ended, let t = session.titleID {
                BackgroundImage(titleID: t, blurRadius: 30, dimming: 0.6)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
            #endif
            // With the "Next episode" card only the card (like Apple does): otherwise the bar holds on to the focus
            if ui.nextEpisode.map == nil, !ui.isPanelOpen, isBarVisible {
                PlaybackControls(areTracksVisible: $o.areTracksVisible)
                    #if os(tvOS)
                    .id(ui.barNumber)
                    #endif
                    .transition(.opacity)
            }
            #if os(tvOS)
            // Without the bar there is no button with focus; then this surface takes it so that swipe, click and
            // Play/Pause arrive (seeking, bringing the bar back). With bar or card it is gone, the focus belongs to the buttons.
            if ui.nextEpisode.map == nil, !isBarVisible, !ui.isPanelOpen,
               !FrameEdgesCheck.shared.active {
                TouchSurface()
            }
            // Starting without the bar: if it takes long, say so
            if ui.nextEpisode.map == nil, !isBarVisible, ui.isQuietStart(engine, session), !ui.fileMotion.waiting(file: session.fileID) {
                SlowStartNotice().allowsHitTesting(false)
            }
            #endif
            // Preview of the target time: hold (touch surface, arrow key), swipe on the picture (iOS)
            if let v = TouchSeeking.shared.preview {
                #if os(tvOS)
                JumpCard(origin: engine.currentTime, target: v, isRunning: true)
                    .padding(.top, 36)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                #else
                ScrubPreview(target: v, direction: TouchSeeking.shared.direction, tempo: TouchSeeking.shared.tempo)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                #endif
            }
            // Jump (double tap, click or swipe on the touch surface, arrow key): "+10 s" at the side, all platforms
            #if !os(tvOS)
            if let d = TouchSeeking.shared.doubleTap, ui.jumpNote?.isShown(barVisible: isBarVisible) != true {
                DoubleTapIndicator(snapshot: d)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: d.direction > 0 ? .trailing : .leading)
                    .padding(.horizontal, 40)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            #endif
            // Searching on the timeline: where it leads, with picture, until OK or Back
            if let j = engine.pendingJump, j.waits {
                JumpCard(origin: j.origin, target: j.target)
                    .padding(.top, 36)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            // Jumps that run by themselves: a small line until the film goes on. With the bar the timeline shows the target
            if let n = ui.jumpNote, n.isShown(barVisible: isBarVisible) {
                JumpIndicator(note: n)
                    .padding(.top, PlayerMass.u(60))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if let f = ui.nextEpisode.map {
                NextEpisodeCard(episode: f)
                    .frame(maxWidth: 1000)
                    .padding(.trailing, 60)
                    .padding(.bottom, 200)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if ui.chaptersVisible, !engine.chapters.isEmpty {
                ChapterBrowser()
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if ui.scenesVisible, engine.duration > 0 {
                SceneGrid()
                    .transition(.opacity)
            }
            if ui.soundVisible {
                SoundPanel()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        // Diagnostics as an overlay, not in the stack: in the stack a long line (fixedSize) made the whole stack wider
        // than the screen, and the video layer with it (finding Apple TV 13: layer 2291 instead of 1920 points, picture
        // 185 points to the right, black bar only on the left, cut off on the right, bar and title shifted). An overlay
        // gets the size of the stack and never changes it.
        .overlay(alignment: .topLeading) {
            if settings.hud {
                DiagnosticsHUD()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(DiagnosticsHUD.rand)
                    // Below the header row of the control bar (Back, title) while it is shown
                    .padding(.top, ui.controlsVisible ? DiagnosticsHUD.barClearance : 0)
                    .animation(.easeInOut(duration: 0.2), value: ui.controlsVisible)
                    .allowsHitTesting(false)
            }
        }
        // Playback metrics (task Engine 52): top right, with the HUD or via its own switch
        .overlay(alignment: .topTrailing) {
            if settings.measuredValues || settings.hud {
                PlaybackMetricsDisplay()
                    .padding(DiagnosticsHUD.rand)
                    .padding(.top, ui.controlsVisible ? DiagnosticsHUD.barClearance : 0)
                    .allowsHitTesting(false)
            }
        }
        // Check picture edges (Settings > Diagnostics, control set_frame_edges): frame, pattern, panel. As an overlay
        // above the HUD (finding Apple TV 16: the HUD covered the panel, "ABGESCHNITTEN" was barely visible)
        .overlay {
            if FrameEdgesCheck.shared.active {
                FrameEdgesView()
            }
        }
        // Hide the control bar after a few seconds without input while playback runs and no list is open
        .task(id: HideTick(inputs: o.inputs, visible: o.controlsVisible, playing: engine.state == .playing,
                               open: o.areTracksVisible || o.isPanelOpen || engine.pendingJump != nil)) {
            guard o.controlsVisible, engine.state == .playing, !o.areTracksVisible, !o.isPanelOpen, engine.pendingJump == nil else {
                o.controlsHideAt = nil
                return
            }
            o.controlsHideAt = Date().addingTimeInterval(AppUI.hideAfter)
            try? await Task.sleep(for: .seconds(AppUI.hideAfter))
            guard !Task.isCancelled else { return }
            o.controlsHideAt = nil
            withAnimation { o.controlsVisible = false }
        }
        // The line stays as long as the jumps in a row last: until the film goes on, at least long enough to be read
        .onChange(of: engine.jumpSeries) { _, new in
            withAnimation(.easeOut(duration: 0.15)) { ui.jumpNote = new.map(JumpNote.init) }
        }
        .onChange(of: settings.skipStep, initial: true) { _, s in engine.jumpHints.steps = PlaybackEngine.JumpHints.around(s) }
        // Scenes fill the screen: the film waits, and goes on when they close (choosing one starts it anyway)
        .onChange(of: o.scenesVisible) { _, open in
            if open {
                pausedForScenes = engine.state == .playing
                if pausedForScenes { engine.pause() }
            } else if pausedForScenes {
                pausedForScenes = false
                engine.play()
            }
        }
        .onDisappear { ui.dismissPanels(); ui.jumpNote = nil }
        // Limited sound: is the server already creating the Dolby track? When it is done, switch over by itself
        .task(id: SoundTick(file: session.fileID, limited: engine.isAudioLimited)) {
            guard engine.isAudioLimited, let f = session.fileID else { return }
            await ui.soundRepair.look(for: f, server: server)
        }
        .task(id: SoundTick(file: session.fileID, limited: engine.isAudioLimited && ui.soundRepair.phase(session.fileID) == .done
                            && engine.state == .playing && !ui.isPanelOpen)) {
            guard engine.isAudioLimited, ui.soundRepair.phase(session.fileID) == .done, engine.state == .playing, !ui.isPanelOpen,
                  let f = session.fileID, switchedFile != f else { return }
            switchedFile = f
            // Its own task: reopening changes the state this one hangs on
            Task { await SoundRepair.switchOver(server: server, session: session, engine: engine, settings: settings, ui: ui) }
        }
        #if os(tvOS)
        // A film starts without the bar, also when the bar was still on screen for the one before
        .onChange(of: session.isStarting, initial: true) { _, starting in if starting { ui.controlsVisible = false } }
        .onDisappear { ui.controlsVisible = false }
        // Do not make the whole view focusable: `.focusable(false)` on this stack (bar visible, pause, end) took focus
        // navigation away from all buttons in it, arrows moved nothing (offen.md Technisch 0j). Without the bar the
        // touch surface (its own layer) holds the focus instead.
        .onPlayPauseCommand {
            ui.input()
            engine.togglePlayPause()
        }
        .onExitCommand {
            // Menu button with the card open: cancel (like Apple does), do not close playback right away
            // One level at a time: jump, list, panel, bar, and only from the running film itself out of it
            if ui.nextEpisode.map != nil { ui.nextEpisode.cancel() }
            else if engine.pendingJump != nil { engine.cancelJump() }
            else if ui.areTracksVisible { ui.areTracksVisible = false }
            else if ui.isPanelOpen { withAnimation { _ = ui.panelBack() } }
            else if ui.controlsVisible, engine.state == .playing { withAnimation { ui.controlsVisible = false } }
            else { session.closeNow(engine: engine) }
        }
        // Touch surface: active as long as the arrows move nothing else (bar, tracks, chapters, card)
        .onChange(of: TouchSeekState(bar: o.controlsVisible, tracks: o.areTracksVisible, chapters: o.isPanelOpen,
                                       map: o.nextEpisode.map != nil, playing: engine.state == .playing), initial: true) { _, z in
            let t = TouchSeeking.shared
            t.engine = engine
            t.step = { [settings] in settings.skipStep }
            t.active = !z.tracks && !z.map && !z.chapters && !z.bar && z.playing
        }
        .onDisappear { TouchSeeking.shared.active = false }
        // "Next episode" card as the only focus layer: close the track list and chapter bar, otherwise the focus could
        // stay there (bar and touch surface are gone with the card anyway)
        .onChange(of: o.nextEpisode.map != nil) { _, map in
            guard map else { return }
            o.areTracksVisible = false
            o.dismissPanels()
        }
        // The handler also receives the arrows of the focused element but does not stop focus navigation.
        // Bar hidden (touch surface has the focus): left/right seeks, down brings up the chapter bar, up the bar.
        // Otherwise the arrows move the focus and keep the bar open.
        .onMoveCommand { direction in
            let t = TouchSeeking.shared
            if t.active {
                switch direction {
                case .left, .right: t.step(direction == .right ? 1 : -1, touchGesture: "click")
                case .down:
                    if engine.chapters.isEmpty { ui.input() } else { withAnimation { ui.openPanel(.chapters) } }
                default: withAnimation { ui.input() }
                }
                return
            }
            // While the film starts only "up" brings the bar, not a finger resting on the touch surface
            if !isBarVisible, direction != .up { return }
            if ui.nextEpisode.map == nil, !ui.isPanelOpen { ui.input(isFrequent: true) }
        }
        #elseif os(iOS)
        // A horizontal swipe on the picture seeks with preview; double tap left/right (one third each) +/- skip step;
        // a tap shows and hides the bar. Gestures of the buttons and the slider take precedence (child before parent).
        // Double tap before the single tap (which then waits briefly); all three separate, a combined `exclusively`
        // never let the double tap through (every finger restarts the swipe). Triple tap of the A/B comparison:
        // double tap in the center and one tap afterwards (`centerDoubleTap`)
        .onTapGesture(count: 2, coordinateSpace: .global) { handleDoubleTap(near: $0) }
        .onTapGesture { toggleBar() }
        .gesture(DragGesture(minimumDistance: 24).onChanged { swipe($0) }.onEnded { swipeEnded($0) })
        #else
        .onTapGesture(count: 2) { NSApp.keyWindow?.toggleFullScreen(nil) }
        .onTapGesture { toggleBar() }
        #endif
        #if os(macOS)
        // Mouse over the picture brings the bar back
        .onContinuousHover { if case .active = $0 { ui.input(isFrequent: true) } }
        #endif
        #if os(iOS) || os(macOS)
        // Picture in Picture window: controller on the display layer, keep the state (pause, duration) in sync
        .onAppear { pictureInPicture.setUp() }
        // Playback closed (stop, Back): close the Picture in Picture window too
        .onDisappear { pictureInPicture.stop(); ui.nextEpisode.dismiss() }
        .onChange(of: engine.state) { pictureInPicture.stateChanged() }
        .onChange(of: engine.duration) { pictureInPicture.stateChanged() }
        #endif
        // macOS and iPad: keys via the menu commands (Keyboard.swift, playback commands)
    }
}

/// Audio gone (task Engine 22, item 4): the notice at the top for 8 s, even without the controls; after that only in the bar
private struct AudioNotice: View {
    @Environment(PlaybackEngine.self) private var engine
    @State private var visible = false

    static func text(_ p: AudioProblem) -> String {
        switch p {
        case .notResponding: String(localized: "Audio output is not responding, playing without sound")
        case .stallsRepeatedly: String(localized: "Audio keeps stalling, playing without sound")
        }
    }

    var body: some View {
        VStack {
            if visible, let p = engine.audioProblem {
                Text(Self.text(p))
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(.white)
                    .identifier("audio_hint")
                    .transition(.opacity)
            }
            Spacer()
        }
        .padding(.top, 40)
        .allowsHitTesting(false)
        .task(id: engine.audioProblem) {
            guard engine.audioProblem != nil else { visible = false; return }
            withAnimation { visible = true }
            try? await Task.sleep(for: .seconds(8))
            withAnimation { visible = false }
        }
    }
}

/// Limited audio (task Engine 54, item 4): if DTS plays via our own core decoder (no companion audio from the server),
/// playback shows this at the top for 8 s, even without the controls; likewise when the audio file is missing or fails.
/// Never silently worse.
struct AudioLimitedNotice: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSession.self) private var session
    @State private var visible = false

    static func text(limited: Bool, disruption: CompanionAudioDisruption?) -> String? {
        switch disruption {
        case .audioFileMissing?:
            return limited
                ? String(localized: "Companion audio unavailable – limited audio",
                         comment: "Notice: the server's audio file is missing, the app plays DTS via its own core decoder")
                : String(localized: "Companion audio unavailable", comment: "Notice: the server's audio file is missing, another audio track plays")
        case .failedOriginal?:
            return limited
                ? String(localized: "Companion audio failed – limited audio",
                         comment: "Notice: the audio file failed, the app plays the original DTS track via its own core decoder")
                : String(localized: "Companion audio failed – playing the original track",
                         comment: "Notice: the audio file failed, the app plays the original track in the same language")
        case .failedWithoutAudio?:
            return String(localized: "Companion audio failed – playing without sound", comment: "Notice: the audio file failed, no other audio track")
        case nil:
            return limited ? String(localized: "Limited audio", comment: "Notice at start: DTS via our own core decoder") : nil
        }
    }

    private var text: String? {
        guard engine.state == .playing || engine.state == .paused || engine.state == .ready else { return nil }
        return Self.text(limited: engine.isAudioLimited, disruption: engine.companionAudioDisruption)
    }

    var body: some View {
        VStack {
            if visible, let t = text {
                VStack(alignment: .leading, spacing: 4) {
                    Label(t, systemImage: "speaker.badge.exclamationmark").font(.headline).foregroundStyle(Color.warningText)
                    if engine.isAudioLimited, session.fileID != nil {
                        #if os(tvOS)
                        Text("Press OK, then “Repair Sound”").font(.subheadline)
                        #else
                        Text("In the controls: “Repair Sound”").font(.subheadline)
                        #endif
                    }
                }
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(Palette.reason.opacity(0.86), in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(.white)
                    .environment(\.colorScheme, .dark)
                    .accessibilityElement(children: .combine)
                    .identifier("audio_limited")
                    .transition(.opacity)
            }
            Spacer()
        }
        .padding(.top, 96)
        .allowsHitTesting(false)
        .task(id: text) {
            guard text != nil else { visible = false; return }
            withAnimation { visible = true }
            try? await Task.sleep(for: .seconds(8))
            withAnimation { visible = false }
        }
    }
}

#if os(tvOS)
/// "Loading …" without the control bar, only when the start takes longer than usual
private struct SlowStartNotice: View {
    @State private var isShown = false

    var body: some View {
        ZStack {
            if isShown {
                ProgressView("Loading …").foregroundStyle(.white).environment(\.colorScheme, .dark)
                    .identifier("slow_start")
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { isShown = true }
        }
    }
}

/// Invisible surface over the picture that holds the focus while the bar is hidden. Arrows (click, swipe) arrive at
/// playback as move commands (touch seeking), a click in the center brings up the bar.
private struct TouchSurface: View {
    @Environment(AppUI.self) private var ui
    @FocusState private var focus: Bool

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .focusable()
            .focused($focus)
            .focusEffectDisabled()
            .onTapGesture { withAnimation { ui.input() } }
            .onAppear { focus = true }
            .accessibilityHidden(true)
    }
}
#endif

/// Feedback for a jump (double tap, touch surface, arrow key): symbol and total on the side of the direction.
/// Identifier `doubleTap` (from the time when it only existed for the double tap).
private struct DoubleTapIndicator: View {
    let snapshot: DoubleTapState

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: snapshot.direction > 0 ? "goforward" : "gobackward").font(.largeTitle)
            Text(verbatim: "\(snapshot.direction > 0 ? "+" : "−")\(snapshot.seconds) s").font(.headline.monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(20)
        .background(Color.black.opacity(0.6), in: Circle())
        .accessibilityElement(children: .combine)
        .identifier("double_tap")
    }
}

/// Key for hiding the control bar: if any of them changes, the view reschedules
private struct HideTick: Equatable {
    var inputs: Int
    var visible: Bool
    var playing: Bool
    var open: Bool
}

/// What decides whether the touch surface seeks
private struct TouchSeekState: Equatable {
    var bar: Bool
    var tracks: Bool
    var chapters: Bool
    var map: Bool
    var playing: Bool
}

private struct PlaybackControls: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppUI.self) private var ui
    @Environment(AppSession.self) private var session
    @Environment(AppSettings.self) private var settings
    @Environment(ServerConnection.self) private var server
    @Binding var areTracksVisible: Bool
    @State private var sliderValue: Double?
    #if os(tvOS)
    @State private var hasMoved = false
    #endif
    @FocusState private var focus: String?
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var height
    #endif

    /// iPhone in landscape: the track list needs the height, the lower bar comes back when it closes
    private var areTracksCovering: Bool {
        #if os(iOS)
        areTracksVisible && height == .compact
        #else
        false
        #endif
    }

    var body: some View {
        VStack {
            #if !os(tvOS)
            HStack {
                Button("Back", systemImage: "chevron.left") { session.closeNow(engine: engine) }
                    .identifier("back")
                Spacer()
                titleBlock
                Spacer()
                ComfortMenus()
                trackButton
            }
            .padding()
            #endif
            // Offset, speed and sleep timer visible while set
            HStack(spacing: 8) {
                if let v = OffsetSlider.display(audio: OffsetStore.ms(engine.audioOffset), subtitles: OffsetStore.ms(engine.subtitleOffset)) {
                    Text(v).capsule().identifier("offset")
                }
                if engine.playbackRate != 1 {
                    Text(verbatim: AppFacade.rateText(engine.playbackRate)).capsule()
                }
                if session.sleepTimer.active { SleepTimerIndicator().capsule() }
                if engine.pendingJump == nil { AdjustmentBadge() }
            }
            if areTracksVisible {
                TrackList()
                    .frame(maxWidth: 900)
                    #if os(tvOS)
                    // Full width: down from Back (far left) reaches the list instead of passing it
                    .frame(maxWidth: .infinity)
                    .focusSection()
                    #endif
            }
            Spacer(minLength: 0)
            statusLine
            if !areTracksCovering { bottom }
        }
        #if os(tvOS)
        // The focus belongs on Play/Pause, or on the button whose panel was just closed. tvOS looks for a focus itself when
        // the bar appears: insist briefly, but never against a press of the user
        .task {
            let target = ui.barFocus ?? "play_pause"
            ui.barFocus = nil
            for ms in [0, 60, 120, 200] {
                try? await Task.sleep(for: .milliseconds(ms))
                if Task.isCancelled || areTracksVisible || hasMoved { return }
                if focus != target { focus = target }
            }
        }
        .onMoveCommand { _ in hasMoved = true; ui.input(isFrequent: true) }
        // Track list closed: back to its button
        .onChange(of: areTracksVisible) { _, open in if !open { focus = "tracks" } }
        #endif
        .foregroundStyle(.white)
        // The controls always sit on the picture: dark colors (also the error color) regardless of the appearance
        .environment(\.colorScheme, .dark)
    }

    private var titleBlock: some View {
        // Title from the server (episodes: episode title, below it "Series · S01E02"), otherwise the file's title
        VStack(alignment: titleAlignment, spacing: 2) {
            Text(session.header?.title ?? engine.title ?? "").font(titleFont).lineLimit(1)
            if let u = session.header?.subLine {
                Text(u).font(.subheadline).foregroundStyle(.secondaryText).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .identifier("playback_title")
    }

    #if os(tvOS)
    private var titleAlignment: HorizontalAlignment { .leading }
    private var titleFont: Font { PlayerMass.font(46, .bold) }
    #else
    private var titleAlignment: HorizontalAlignment { .center }
    private var titleFont: Font { .headline }
    #endif

    private var trackButton: some View {
        Button("Audio, Subtitles and Chapters", systemImage: "list.bullet") { areTracksVisible.toggle() }
            .labelStyle(PlayerIconStyle())
            .accessibilityValue(areTracksVisible ? String(localized: "shown") : String(localized: "hidden"))
            .remoteFocus($focus, "tracks")
            .identifier("tracks")
    }

    /// Position shown: the target while a jump is being collected
    private var shownTime: Double { sliderValue ?? engine.pendingJump?.target ?? engine.currentTime }

    /// "Chapter 3 of 20 · 4:12 left in this chapter"
    @ViewBuilder private var chapterLine: some View {
        let starts = engine.chapters.map(\.start.seconds)
        if !starts.isEmpty {
            let i = FilmMap.chapter(at: shownTime, starts)
            let rest = max(0, FilmMap.end(of: i, starts, duration: engine.duration) - shownTime)
            Text("Chapter \(i + 1) of \(starts.count) · \(TimeFormat.text(rest)) left in this chapter")
                .font(PlayerMass.font(32)).monospacedDigit().foregroundStyle(Palette.beside).lineLimit(1).minimumScaleFactor(0.7)
                .identifier("chapter_line")
        }
    }

    @ViewBuilder private var bottom: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 26) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) { titleBlock; chapterLine }
                Spacer()
                if engine.state == .paused { Text("Paused").font(PlayerMass.font(30)).foregroundStyle(Palette.beside) }
            }
            timeline.focusSection()
            transport.frame(maxWidth: .infinity).focusSection()
            actions.frame(maxWidth: .infinity).focusSection()
        }
        .padding(.top, 160)
        .background(alignment: .bottom) {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: Palette.reason.opacity(0.82), location: 0.32),
                                   .init(color: Palette.reason, location: 1)], startPoint: .top, endPoint: .bottom)
                .padding(.horizontal, -200).padding(.bottom, -100)
        }
        #else
        VStack(spacing: 12) {
            chapterLine
            timeline
            ViewThatFits(in: .horizontal) { transport; transportCompact }
            ViewThatFits(in: .horizontal) { actions; ScrollView(.horizontal, showsIndicators: false) { actions } }
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding()
        #endif
    }

    /// Distances of the jump buttons, near ones next to Play/Pause
    private var jumps: [Int] { [step, 60, 300, 1800].reduce(into: []) { if !$0.contains($1) { $0.append($1) } }.sorted() }

    static func jumpName(_ s: Int) -> String {
        let n = abs(s)
        if n >= 300 { return s < 0 ? String(localized: "Back \(n / 60) minutes") : String(localized: "Forward \(n / 60) minutes") }
        return s < 0 ? skipBackText(n) : vorText(n)
    }

    private func jumpButton(_ s: Int) -> some View {
        let id = "seek\(s > 0 ? "+" : "")\(s)"
        return Button { ui.input(); engine.skip(by: Double(s)) } label: {
            // The round arrow with a number means seconds: minutes stay as text, a "5" would be read wrong there
            if abs(s) < 60, Self.symbolStep(abs(s)) == abs(s) {
                PlayerSymbol(name: "\(s < 0 ? "gobackward" : "goforward").\(abs(s))")
            } else {
                Text(verbatim: FilmMap.jumpLabel(s)).fixedSize()
            }
        }
            .buttonStyle(PlayerButtonStyle())
            .accessibilityLabel(Text(verbatim: Self.jumpName(s)))
            .remoteFocus($focus, id)
            .identifier(id)
    }

    private var playButton: some View {
        Button { ui.input(); engine.togglePlayPause() } label: {
            PlayerSymbol(name: engine.state == .playing ? "pause.fill" : "play.fill")
        }
        .buttonStyle(PlayerButtonStyle())
        .accessibilityLabel(engine.state == .playing ? Text("Pause") : Text("Play"))
        .remoteFocus($focus, "play_pause")
        .identifier("play_pause")
    }

    private var transport: some View { row(jumps) }
    /// Narrow window or phone: without the far jumps (the slider reaches everything there)
    private var transportCompact: some View {
        ViewThatFits(in: .horizontal) { row(jumps.filter { $0 <= 300 }); row(jumps.filter { $0 <= 60 }); row([step]) }
    }

    private func row(_ steps: [Int]) -> some View {
        HStack(spacing: PlayerMass.u(16)) {
            ReadyRow(steps.reversed()) { jumpButton(-$0) }
            playButton
            ReadyRow(steps) { jumpButton($0) }
        }
    }

    private func panelButton(_ title: LocalizedStringKey, _ id: String, _ panel: AppUI.PlayerPanel, warning: Bool = false) -> some View {
        Button { withAnimation { ui.openPanel(panel, from: id) } } label: { Text(title).fixedSize() }
            .buttonStyle(PlayerButtonStyle(isRound: true, warning: warning))
            .remoteFocus($focus, id)
            .identifier(id)
    }

    private var actions: some View {
        HStack(spacing: PlayerMass.u(16)) {
            if !engine.chapters.isEmpty { panelButton("Chapters", "chapter_menu", .chapters) }
            if engine.duration > 60 { panelButton("Scenes", "scenes", .scenes) }
            if engine.isAudioLimited { panelButton("Repair Sound", "sound", .sound, warning: true) } else { panelButton("Sound", "sound", .sound) }
            #if os(tvOS)
            Group {
                trackButton
                ComfortMenus()
            }
            .buttonStyle(PlayerButtonStyle(isRound: true))
            #endif
            if let p = engine.returnPoint {
                Button { ui.input(); engine.jumpBack(); focus = "play_pause" } label: { Text("Back to \(TimeFormat.text(p))").monospacedDigit().fixedSize() }
                    .buttonStyle(PlayerButtonStyle(isRound: true))
                    .remoteFocus($focus, "jump_back")
                    .identifier("jump_back")
            }
        }
        // The focused jump button is the likely next jump, also twice in a row: its targets are fetched first
        .onChange(of: focus) { _, id in
            let near = [Double(step), -Double(step)]
            let own = id.flatMap { $0.hasPrefix("seek") ? Double($0.dropFirst(4)) : nil }
            engine.jumpHints.steps = own.map { s in [s, 2 * s] + near.filter { $0 != s } } ?? near
        }
        .onDisappear { engine.jumpHints.steps = PlaybackEngine.JumpHints.around(step) }
        // "Back to …" disappears after a while: its focus must not get lost with it
        .onChange(of: engine.returnPoint == nil) { _, gone in if gone, focus == "jump_back" { focus = "play_pause" } }
    }

    private var step: Int { settings.skipStep }

    static func skipBackText(_ s: Int) -> String { String(localized: "Back \(s) seconds") }
    static func vorText(_ s: Int) -> String { String(localized: "Forward \(s) seconds") }

    /// SF Symbols exist for 5, 10, 15, 30, 45, 60, 75, 90; otherwise the nearest one.
    static func symbolStep(_ s: Int) -> Int {
        [5, 10, 15, 30, 45, 60, 75, 90].min { abs($0 - s) < abs($1 - s) } ?? 10
    }

    /// Task Engine 22, item 4: the audio output does not respond, playback continues without sound
    static func audioProblemText(_ p: AudioProblem) -> String { AudioNotice.text(p) }

    @ViewBuilder private var statusLine: some View {
        if let problem = engine.videoProblem {
            Text(problem).padding().background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        }
        // Audio gone: while the controls are visible (without controls `AudioNotice` shows it for 8 s)
        if let p = engine.audioProblem {
            Text(Self.audioProblemText(p)).padding().background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                .identifier("audio_problem")
        }
        // If the engine is waiting for a file in motion, the notice over the picture says so (instead of "Buffering …")
        let isMoving = ui.fileMotion.waiting(file: session.fileID)
        if engine.isBuffering, !isMoving { ProgressView("Buffering …") }
        switch engine.state {
        case .loading: if !isMoving { ProgressView("Loading …") }
        case let .failed(m):
            // The engine's message is technical (German); above it a sentence in the app's language
            VStack(spacing: 10) {
                VStack(spacing: 6) {
                    Text(Availability.playbackError(m) ?? PlaybackRetry.text(m) ?? String(localized: "Playback failed."))
                        .font(.headline)
                    Text(m).font(.caption)
                }
                .foregroundStyle(Color.failure)
                .accessibilityElement(children: .combine)
                .identifier("error")
                // From the server (the engine has been reconnecting for 60 s): reopen at the same position
                if session.titleID != nil, Availability.playbackError(m) == nil {
                    Button("Try Again", systemImage: "arrow.clockwise") {
                        ui.input()
                        PlaybackRetry.retry(server: server, session: session, engine: engine, settings: settings,
                                                   connection: ui.connection)
                    }
                    .identifier("retry")
                }
            }
            .padding().background(.black.opacity(0.6))
        case .ended: Text("End")
        default: EmptyView()
        }
    }

    #if os(tvOS)
    /// Timeline with chapter marks. With focus: left/right searches in steps of 30 s, OK jumps, Back or another button cancels.
    private var timeline: some View {
        let total = max(engine.duration, 0.001)
        let isFocused = focus == "timeline"
        return VStack(spacing: 12) {
            Button { if engine.pendingJump != nil { engine.commitJump() } else { engine.togglePlayPause() } } label: {
                GeometryReader { g in
                    let w = g.size.width, h: CGFloat = isFocused ? 24 : 12
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.26)).frame(height: h)
                        Capsule().fill(Palette.text).frame(width: max(h, w * min(engine.currentTime / total, 1)), height: h)
                        ForEach(Array(engine.chapters.dropFirst().enumerated()), id: \.offset) { _, c in
                            Rectangle().fill(Palette.reason).frame(width: 4, height: h).offset(x: w * min(c.start.seconds / total, 1) - 2)
                        }
                        if isFocused || engine.pendingJump != nil {
                            Capsule().fill(Color.warningText).frame(width: 8, height: 44).offset(x: w * min(shownTime / total, 1) - 4)
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 44)
            }
            .buttonStyle(PlainFocusStyle())
            .focusEffectDisabled()
            .remoteFocus($focus, "timeline")
            .onMoveCommand { d in
                hasMoved = true
                ui.input(isFrequent: true)
                if d == .left || d == .right { engine.collectJump(by: d == .right ? 30 : -30, waits: true) }
            }
            .accessibilityLabel("Position")
            .accessibilityValue(positionText)
            .identifier("timeline")
            HStack {
                Text(time(shownTime))
                Spacer()
                if isFocused { Text("Left/Right searches, OK jumps") }
                Spacer()
                Text(verbatim: "−" + time(max(0, engine.duration - shownTime)))
            }
            .font(PlayerMass.font(28)).monospacedDigit().foregroundStyle(Palette.beside)
            .accessibilityHidden(true)
        }
        .onChange(of: isFocused) { _, on in if !on, engine.pendingJump?.waits == true { engine.cancelJump() } }
    }
    #else
    private var timeline: some View {
        HStack {
            Text(time(shownTime)).monospacedDigit()
                .accessibilityHidden(true)
            Slider(value: Binding(get: { sliderValue ?? engine.currentTime }, set: { sliderValue = $0 }),
                   in: 0...max(engine.duration, 0.001)) { isEditing in
                if !isEditing, let target = sliderValue {
                    engine.jump(to: target)
                    sliderValue = nil
                }
            }
            .accessibilityLabel("Position")
            .accessibilityValue(positionText)
            // VoiceOver: swipe up/down jumps by the skip step
            .accessibilityAdjustableAction { r in
                switch r {
                case .increment: engine.skip(by: Double(step))
                case .decrement: engine.skip(by: -Double(step))
                @unknown default: break
                }
            }
            Text(time(engine.duration)).monospacedDigit()
                .accessibilityHidden(true)
        }
    }
    #endif

    private func time(_ s: Double) -> String { TimeFormat.text(s.isFinite ? s : 0) }

    /// "12 min of 1 hr, 58 min" for VoiceOver (the clock notation is read out poorly)
    private var positionText: String {
        let p = shownTime, d = engine.duration
        return String(localized: "\(TimeFormat.duration(p.isFinite ? p : 0)) of \(TimeFormat.duration(d.isFinite ? d : 0))")
    }
}

/// Subtitles over the picture: text in the picture rectangle at the bottom or top (size, color, background per the style:
/// playback > setting > Apple's subtitle setting), image subtitles (PGS, VobSub) at their position, scaled.
private struct SubtitleLayer: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSettings.self) private var settings
    @Environment(AppSession.self) private var session

    var body: some View {
        let style = SubtitleAppearance(system: SystemSubtitles.shared.values, settings: settings.subtitleStyle,
                                         playback: session.subtitleStyle).effective
        GeometryReader { geo in
            let image = videoRect(in: geo.size)
            if let u = engine.subtitleImage {
                // PGS/VobSub: map the stream's coordinates (usually 1920×1080) onto the picture rectangle, then scale by
                // the factor; the edge nearer to the picture border stays put (bottom stays bottom), never outside the picture
                let sx = image.width / u.canvas.width, sy = image.height / u.canvas.height
                let k = style.imageSize ?? 1
                let w = u.frame.width * sx * k, h = u.frame.height * sy * k
                let down = u.frame.midY > u.canvas.height / 2
                let y0 = down ? image.minY + u.frame.maxY * sy - h : image.minY + u.frame.minY * sy
                let x = min(max(image.minX + u.frame.midX * sx, image.minX + w / 2), image.maxX - w / 2)
                let y = min(max(y0 + h / 2, image.minY + h / 2), image.maxY - h / 2)
                Image(decorative: u.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: w, height: h)
                    .position(x: x, y: y)
            }
            if let p = engine.subtitleWaitingPercent {
                // The server is still reading the image track of the disc image (503 subtitle_being_read); the track stays selected
                Text(p >= 0 ? String(localized: "The server is preparing the subtitles … \(p) %")
                            : String(localized: "The server is preparing the subtitles …"))
                    .font(.caption)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(.white)
                    .position(x: image.midX, y: image.maxY - 30)
                    .identifier("subtitle_being_read")
            }
            if let text = engine.subtitleText {
                let up = style.position == "top"
                VStack {
                    if !up { Spacer(minLength: 0) }
                    textSubtitle(text, style: style, height: image.height)
                    if up { Spacer(minLength: 0) }
                }
                .padding(.vertical, image.height * 0.06)
                .padding(.horizontal, image.width * 0.08)
                .frame(width: image.width, height: image.height)
                .position(x: image.midX, y: image.midY)
            }
        }
    }

    @ViewBuilder private func textSubtitle(_ text: String, style: SubtitleStyleValues, height: CGFloat) -> some View {
        let size = max(14, height * 0.045 * (style.size ?? 1))
        let t = Text(text)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(Color(hex: style.color ?? "#FFFFFF") ?? .white)
            .multilineTextAlignment(.center)
        switch style.backdrop {
        case "half", "full":
            t.padding(.horizontal, size * 0.35).padding(.vertical, size * 0.12)
                .background(.black.opacity(style.backdrop == "full" ? 1 : 0.5), in: RoundedRectangle(cornerRadius: size * 0.15))
        default:
            t.shadow(color: .black, radius: 2).shadow(color: .black, radius: 4)
        }
    }

    private func videoRect(in size: CGSize) -> CGRect {
        let d = engine.videoFormat?.dimensions
        let aspectRatio = d.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) } ?? 16 / 9
        var w = size.width, h = w / aspectRatio
        if h > size.height { h = size.height; w = h * aspectRatio }
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
}

/// Tracks and chapters; audio, subtitles (text, PGS; tapping again turns them off) and chapters can be selected.
private struct TrackList: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSession.self) private var session
    @FocusState private var focus: UInt64?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(engine.tracks) { t in
                    Button {
                        if t.kind == "audio", t.isPlayable { session.selectAudio(t.number, engine: engine) }
                        if t.kind == "subtitle", t.isPlayable {
                            session.selectSubtitle(engine.selectedSubtitleTrack == t.number ? nil : t.number, engine: engine)
                        }
                    } label: {
                        HStack {
                            Image(systemName: symbol(t)).accessibilityLabel(Self.kind(t.kind))
                            VStack(alignment: .leading) {
                                Text(verbatim: "\(t.codec) · \(t.language)\(t.name.map { " · \($0)" } ?? "")")
                                Text(TrackDetail.display(t.detail)).font(.caption).foregroundStyle(.secondaryText)
                            }
                            Spacer()
                            if t.number == engine.selectedAudioTrack || t.number == engine.selectedSubtitleTrack {
                                Image(systemName: "checkmark")
                            }
                            if !t.isPlayable {
                                Text(t.note ?? (t.kind == "subtitle" ? String(localized: "not shown") : String(localized: "not playable")))
                                    .font(.caption).foregroundStyle(Color.warningText)
                            } else if t.isLimited {
                                // DTS via our own core decoder (task Engine 54, item 4): plays, but audibly worse
                                Text("Limited audio", comment: "Track list: DTS only plays via our own core decoder, audibly worse")
                                    .font(.caption).foregroundStyle(Color.warningText)
                                    .identifier("audio_limited:\(t.number)")
                            }
                        }
                    }
                    .disabled(!["audio", "subtitle"].contains(t.kind) || !t.isPlayable)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(t.number == engine.selectedAudioTrack || t.number == engine.selectedSubtitleTrack ? .isSelected : [])
                    .identifier("track:\(t.number)")
                    .focused($focus, equals: t.number)
                }
                // Angles (Blu-ray, DVD with an angle block): only with more than one; playback starts with angle 1
                if engine.angleCount > 1 {
                    Text("Angle").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
                    ForEach(1...engine.angleCount, id: \.self) { w in
                        Button {
                            engine.selectAngle(w)
                        } label: {
                            HStack {
                                Image(systemName: "video").accessibilityHidden(true)
                                Text("Angle \(w)")
                                Spacer()
                                if w == engine.angle { Image(systemName: "checkmark") }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(w == engine.angle ? .isSelected : [])
                        .identifier("angle:\(w)")
                    }
                }
                if engine.state != .idle {
                    ComfortList()
                    OffsetSlider()
                    SubtitleControls()
                }
                if !engine.chapters.isEmpty {
                    Text("Chapters").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
                    ForEach(Array(engine.chapters.enumerated()), id: \.element.id) { i, c in
                        Button("\(c.title ?? String(localized: "Chapter \(i + 1)")) · \(TimeFormat.text(c.start.seconds))" as String) {
                            engine.jump(to: c.start.seconds)
                        }
                        .identifier("chapter:\(i + 1)")
                    }
                }
            }
            .padding()
        }
        .frame(maxHeight: 500)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        #if os(tvOS)
        // Reachable from every button of the header row (the "tracks" button is at the far right, the list in the middle)
        .focusSection()
        // Focus straight into the list: on the current audio, otherwise the first selectable track. The assignment in
        // onAppear alone got lost (1y (4), focus stayed on "zurueck"): when appearing, tvOS looks for a focus itself
        // and takes the view's default, not the FocusState. `defaultFocus` is that default.
        .defaultFocus($focus, initialFocus, priority: .userInitiated)
        .onAppear { focus = initialFocus }
        #endif
    }

    /// Initial focus of the list: the current audio, otherwise the first selectable track
    private var initialFocus: UInt64? {
        let isSelectable = engine.tracks.filter { ["audio", "subtitle"].contains($0.kind) && $0.isPlayable }
        return isSelectable.first { $0.number == engine.selectedAudioTrack }?.number ?? isSelectable.first?.number
    }

    static func kind(_ kind: String) -> String {
        switch kind {
        case "video": String(localized: "Picture")
        case "audio": String(localized: "Audio")
        case "subtitle": String(localized: "Subtitles")
        default: kind
        }
    }

    private func symbol(_ t: TrackSummary) -> String {
        switch t.kind {
        case "video": "film"
        case "audio": "speaker.wave.2"
        case "subtitle": "captions.bubble"
        default: "questionmark"
        }
    }
}

private extension View {
    func capsule() -> some View {
        font(.caption).monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(.black.opacity(0.6), in: Capsule())
    }
}

/// Badge in the control bar while the device does not match frame rate/dynamic range (tvOS). Identifier `display_adjustment`.
private struct AdjustmentBadge: View {
    @Environment(Setup.self) private var setup

    var body: some View {
        if setup.state("content_adjust") == .open {
            Label(String(localized: "Frame rate and HDR: Apple TV does not match"), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.warningText)
                .capsule()
                .identifier("display_adjustment")
        }
    }
}

/// "Sleep 29:12" or "Sleep at end of chapter", updated every second
private struct SleepTimerIndicator: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSession.self) private var session

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let s = session.sleepTimer
            Label(s.kind == .titleEnd ? String(localized: "Sleep at end of title")
                  : String(localized: "Sleep \(TimeFormat.text(s.rest(engine: engine) ?? 0))"), systemImage: "moon.zzz")
        }
        .identifier("sleep_timer_display")
    }
}

/// Speed, sleep timer, watchlist (phone and Mac: header row, TV: row below the transport)
private struct ComfortMenus: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(PictureInPicture.self) private var pictureInPicture
    @Environment(AppSession.self) private var session
    @Environment(AppUI.self) private var ui

    #if os(iOS)
    /// The symbols keep their distance: 44 points wide each instead of gaps in between
    private static let distance: CGFloat = 0
    #else
    private static let distance: CGFloat = 16
    #endif

    var body: some View {
        HStack(spacing: Self.distance) {
            Menu {
                Picker("Speed", selection: Binding(get: { Double(engine.playbackRate) }, set: { engine.setPlaybackRate(Float($0)) })) {
                    ForEach(AppFacade.rates, id: \.self) { Text(verbatim: AppFacade.rateText(Float($0))).tag($0) }
                }
            } label: { Label("Speed", systemImage: "gauge.with.dots.needle.67percent") }
            .identifier("speed")
            Menu {
                ForEach(SleepTimer.minuteChoices, id: \.self) { m in
                    Button("\(m) minutes") { session.sleepTimer.start(minutes: m, engine: engine) }
                }
                if !engine.chapters.isEmpty {
                    Button("End of chapter") { try? session.sleepTimer.startUntilChapterEnd(engine: engine) }
                }
                Button("End of title") { session.sleepTimer.startUntilTitleEnd(engine: engine) }
                if session.sleepTimer.active {
                    Button("Off", role: .destructive) { session.sleepTimer.off(engine: engine) }
                }
            } label: { Label("Sleep timer", systemImage: session.sleepTimer.active ? "moon.zzz.fill" : "moon.zzz") }
            .identifier("sleep_timer")
            if let t = session.titleID { WatchlistButton(titleID: t) }
            #if os(tvOS)
            // While the Apple TV does not match frame rate and dynamic range: the same card as at launch
            if ui.setup.state("content_adjust") == .open {
                Button("Why 60 Hz?", systemImage: "questionmark.circle") { ui.setup.show("content_adjust") }
                    .identifier("why_60hz")
            }
            #endif
            #if os(iOS) || os(macOS)
            if PictureInPicture.supported {
                Button(pictureInPicture.active ? "Exit Picture in Picture" : "Picture in Picture",
                       systemImage: pictureInPicture.active ? "pip.exit" : "pip.enter") {
                    if pictureInPicture.active { pictureInPicture.stop() } else { try? pictureInPicture.start() }
                }
                .disabled(!pictureInPicture.possible && !pictureInPicture.active)
                .identifier("frame_in_frame")
            }
            #endif
        }
        .labelStyle(PlayerIconStyle())
    }
}

/// Icon of the player's top bar: on touch screens the whole 44 points react, not only the drawn symbol
private struct PlayerIconStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        Label(configuration).labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        #else
        Label(configuration).labelStyle(.iconOnly)
        #endif
    }
}

/// Track list: speed and sleep timer as rows (so tvOS reaches everything without a menu)
private struct ComfortList: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSession.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Speed").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                ForEach(AppFacade.rates, id: \.self) { r in
                    Button(AppFacade.rateText(Float(r))) { engine.setPlaybackRate(Float(r)) }
                        .accessibilityAddTraits(Float(r) == engine.playbackRate ? .isSelected : [])
                        .fontWeight(Float(r) == engine.playbackRate ? .bold : .regular)
                        .identifier("speed:\(r)")
                }
            }
            Text("Sleep timer").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                ForEach(SleepTimer.minuteChoices, id: \.self) { m in
                    Button("\(m) min") { session.sleepTimer.start(minutes: m, engine: engine) }
                        .accessibilityLabel(String(localized: "\(m) minutes"))
                        .identifier("sleep_timer:\(m)")
                }
                if !engine.chapters.isEmpty {
                    Button("Chapter end") { try? session.sleepTimer.startUntilChapterEnd(engine: engine) }
                        .identifier("sleep_timer:chapter_end")
                }
                Button("Title end") { session.sleepTimer.startUntilTitleEnd(engine: engine) }
                    .identifier("sleep_timer:title_end")
                if session.sleepTimer.active {
                    Button("Off") { session.sleepTimer.off(engine: engine) }
                        .identifier("sleep_timer:off")
                }
            }
        }
    }
}

/// The engine describes tracks in fixed English building blocks ("2 ch. 48000 Hz · DTS core"); localize them for the
/// UI. Control (track list) keeps the engine's text.
enum TrackDetail {
    static func display(_ d: String) -> String {
        var s = d
        let parts: [(String, String)] = [
            (" · plays core ", String(localized: " · plays core ", comment: "Track detail: audio plays the core, followed by the codec")),
            (" · DTS core", String(localized: " · DTS core", comment: "Track detail")),
            (" · Companion audio", String(localized: " · Companion audio", comment: "Track detail: audio track from the server's audio file (E-AC-3 converted from DTS)")),
            (" · forced", String(localized: " · forced", comment: "Track detail: forced subtitles")),
            ("Image (VobSub, from server)", String(localized: "Image (VobSub, from server)", comment: "Track detail: image subtitles the server delivers as images")),
            ("Image (PGS, from server)", String(localized: "Image (PGS, from server)", comment: "Track detail: image subtitles the server delivers as images")),
            ("Image (VobSub)", String(localized: "Image (VobSub)", comment: "Track detail: image subtitles")),
            ("Image (PGS)", String(localized: "Image (PGS)", comment: "Track detail: image subtitles")),
            ("not supported", String(localized: "not supported", comment: "Track detail")),
        ]
        for (de, x) in parts { s = s.replacingOccurrences(of: de, with: x) }
        // Subtitle file next to the movie, delivered by the server: "File (SRT, server)"
        if let r = s.range(of: #"^File \([A-Z]+, server\)"#, options: .regularExpression) {
            let format = s[r].dropFirst(6).prefix { $0 != "," }
            s.replaceSubrange(r, with: String(localized: "Subtitle file (\(String(format))) from server",
                                              comment: "Track detail: subtitle file next to the movie, format in parentheses"))
        }
        s = s.replacingOccurrences(of: " · SDH", with: String(localized: " · SDH", comment: "Track detail: SDH subtitles"))
        s = s.replacingOccurrences(of: " · recognized", with: String(localized: " · recognised (text recognition, may contain reading errors)",
                                                                  comment: "Track detail: subtitles the server obtained from an image track via text recognition"))
        if let r = s.range(of: #"^\d+ ch\."#, options: .regularExpression), let n = Int(s[r].split(separator: " ")[0]) {
            s.replaceSubrange(r, with: String(localized: "\(n) ch.", comment: "Audio channels"))
        }
        return s
    }
}

extension View {
    /// Focus by the remote (Apple TV). On iPad and Mac a focusable button would take the arrow keys away from the player.
    @ViewBuilder func remoteFocus(_ focus: FocusState<String?>.Binding, _ id: String) -> some View {
        #if os(tvOS)
        focused(focus, equals: id)
        #else
        self
        #endif
    }
}
