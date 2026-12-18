import CineviaEngine
import CineviaControl
import SwiftUI

struct PlaybackView: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(PictureInPicture.self) private var pictureInPicture
    @Environment(AppSession.self) private var session
    @Environment(AppUI.self) private var ui
    @Environment(AppSettings.self) private var settings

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
            if ui.nextEpisode.map == nil {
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
            if ui.nextEpisode.map == nil, ui.controlsVisible || engine.state != .playing {
                PlaybackControls(areTracksVisible: $o.areTracksVisible)
                    .transition(.opacity)
            }
            #if os(tvOS)
            // Without the bar there is no button with focus; then this surface takes it so that swipe, click and
            // Play/Pause arrive (seeking, bringing the bar back). With bar or card it is gone, the focus belongs to the buttons.
            if ui.nextEpisode.map == nil, !ui.controlsVisible, !ui.chaptersVisible, engine.state == .playing,
               !FrameEdgesCheck.shared.active {
                TouchSurface()
            }
            #endif
            // Preview of the target time: hold (touch surface, arrow key), swipe on the picture (iOS)
            if let v = TouchSeeking.shared.preview {
                ScrubPreview(target: v, direction: TouchSeeking.shared.direction, tempo: TouchSeeking.shared.tempo)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            // Jump (double tap, click or swipe on the touch surface, arrow key): "+10 s" at the side, all platforms
            if let d = TouchSeeking.shared.doubleTap {
                DoubleTapIndicator(snapshot: d)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: d.direction > 0 ? .trailing : .leading)
                    .padding(.horizontal, 40)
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
                ChapterBar()
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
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
                               open: o.areTracksVisible || o.chaptersVisible)) {
            guard o.controlsVisible, engine.state == .playing, !o.areTracksVisible, !o.chaptersVisible else {
                o.controlsHideAt = nil
                return
            }
            o.controlsHideAt = Date().addingTimeInterval(AppUI.hideAfter)
            try? await Task.sleep(for: .seconds(AppUI.hideAfter))
            guard !Task.isCancelled else { return }
            o.controlsHideAt = nil
            withAnimation { o.controlsVisible = false }
        }
        #if os(tvOS)
        // Do not make the whole view focusable: `.focusable(false)` on this stack (bar visible, pause, end) took focus
        // navigation away from all buttons in it, arrows moved nothing (offen.md Technisch 0j). Without the bar the
        // touch surface (its own layer) holds the focus instead.
        .onPlayPauseCommand {
            ui.input()
            engine.togglePlayPause()
        }
        .onExitCommand {
            // Menu button with the card open: cancel (like Apple does), do not close playback right away
            if ui.nextEpisode.map != nil { ui.nextEpisode.cancel() }
            else if ui.areTracksVisible { ui.areTracksVisible = false }
            else if ui.chaptersVisible { ui.chaptersVisible = false }
            else { session.closeNow(engine: engine) }
        }
        // Touch surface: active as long as the arrows move nothing else (bar, tracks, chapters, card)
        .onChange(of: TouchSeekState(bar: o.controlsVisible, tracks: o.areTracksVisible, chapters: o.chaptersVisible,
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
            o.chaptersVisible = false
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
                    if engine.chapters.isEmpty { ui.input() } else { withAnimation { ui.chaptersVisible = true } }
                default: withAnimation { ui.input() }
                }
                return
            }
            if ui.nextEpisode.map == nil, !ui.chaptersVisible { ui.input(isFrequent: true) }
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
/// playback shows this at the top for 6 s, even without the controls; likewise when the audio file is missing or fails.
/// Never silently worse.
struct AudioLimitedNotice: View {
    @Environment(PlaybackEngine.self) private var engine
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
                Label(t, systemImage: "speaker.badge.exclamationmark")
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(.white)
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
            try? await Task.sleep(for: .seconds(6))
            withAnimation { visible = false }
        }
    }
}

#if os(tvOS)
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

    var body: some View {
        VStack {
            HStack {
                Button("Back", systemImage: "chevron.left") { session.closeNow(engine: engine) }
                    .identifier("back")
                Spacer()
                // Title from the server (episodes: episode title, below it "Series · S01E02"), otherwise the file's title
                VStack(spacing: 2) {
                    Text(session.header?.title ?? engine.title ?? "").font(.headline).lineLimit(1)
                    if let u = session.header?.subLine {
                        Text(u).font(.subheadline).foregroundStyle(.secondaryText).lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .identifier("playback_title")
                Spacer()
                ComfortMenus()
                Button("Audio, Subtitles and Chapters", systemImage: "list.bullet") { areTracksVisible.toggle() }
                    .labelStyle(.iconOnly)
                    .accessibilityValue(areTracksVisible ? String(localized: "shown") : String(localized: "hidden"))
                    .identifier("tracks")
            }
            .padding()
            #if os(tvOS)
            .focusSection()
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
                AdjustmentBadge()
            }
            if areTracksVisible {
                TrackList()
                    .frame(maxWidth: 900)
            }
            Spacer()
            statusLine
            VStack(spacing: 12) {
                timeline
                HStack(spacing: 24) {
                    // Label for VoiceOver in words, only the symbol is visible
                    Button(Self.skipBackText(60), systemImage: "gobackward.60") { ui.input(); engine.skip(by: -60) }
                        .identifier("seek-60")
                    Button(Self.skipBackText(step), systemImage: "gobackward.\(Self.symbolStep(step))") { ui.input(); engine.skip(by: -Double(step)) }
                        .identifier("spulen-\(step)")
                    Button(engine.state == .playing ? String(localized: "Pause") : String(localized: "Play"),
                           systemImage: engine.state == .playing ? "pause.fill" : "play.fill") { ui.input(); engine.togglePlayPause() }
                        .identifier("play_pause")
                    Button(Self.vorText(step), systemImage: "goforward.\(Self.symbolStep(step))") { ui.input(); engine.skip(by: Double(step)) }
                        .identifier("spulen+\(step)")
                    Button(Self.vorText(60), systemImage: "goforward.60") { ui.input(); engine.skip(by: 60) }
                        .identifier("seek+60")
                }
                .labelStyle(.iconOnly)
                .font(.title2)
            }
            .padding()
            #if os(tvOS)
            // Across the full width (timeline): down reaches the row even from Back at the top left
            .focusSection()
            #endif
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding()
        }
        .foregroundStyle(.white)
        // The controls always sit on the picture: dark colors (also the error color) regardless of the appearance
        .environment(\.colorScheme, .dark)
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

    @ViewBuilder private var timeline: some View {
        HStack {
            Text(time(sliderValue ?? engine.currentTime)).monospacedDigit()
                .accessibilityHidden(true)
            #if os(tvOS)
            ProgressView(value: min(engine.currentTime, max(engine.duration, 0.001)), total: max(engine.duration, 0.001))
                .accessibilityLabel("Position")
                .accessibilityValue(positionText)
            #else
            Slider(value: Binding(get: { sliderValue ?? engine.currentTime }, set: { sliderValue = $0 }),
                   in: 0...max(engine.duration, 0.001)) { isEditing in
                if !isEditing, let target = sliderValue {
                    engine.seek(to: target)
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
            #endif
            Text(time(engine.duration)).monospacedDigit()
                .accessibilityHidden(true)
        }
    }

    private func time(_ s: Double) -> String { TimeFormat.text(s.isFinite ? s : 0) }

    /// "12 min of 1 hr, 58 min" for VoiceOver (the clock notation is read out poorly)
    private var positionText: String {
        let p = sliderValue ?? engine.currentTime, d = engine.duration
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
    @FocusState private var focus: UInt64?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(engine.tracks) { t in
                    Button {
                        if t.kind == "audio", t.isPlayable { engine.selectAudioTrack(t.number) }
                        if t.kind == "subtitle", t.isPlayable {
                            engine.selectSubtitleTrack(engine.selectedSubtitleTrack == t.number ? nil : t.number)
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
                            engine.seek(to: c.start.seconds)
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

/// Header row: chapters (jump), speed, sleep timer as menus
private struct ComfortMenus: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(PictureInPicture.self) private var pictureInPicture
    @Environment(AppSession.self) private var session
    @Environment(AppUI.self) private var ui

    var body: some View {
        HStack(spacing: 16) {
            if !engine.chapters.isEmpty {
                #if os(tvOS)
                Button("Chapters", systemImage: "list.number") { withAnimation { ui.chaptersVisible.toggle() } }
                    .identifier("chapter_menu")
                #else
                Menu {
                    ForEach(Array(engine.chapters.enumerated()), id: \.element.id) { i, c in
                        Button(ChapterBar.text(c, i)) { engine.seek(to: c.start.seconds) }
                    }
                } label: { Label("Chapters", systemImage: "list.number") }
                .identifier("chapter_menu")
                #endif
            }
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
        .labelStyle(.iconOnly)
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

/// Chapters as a bar at the bottom (tvOS: swipe down; everywhere: control einblenden kapitel); selecting jumps
private struct ChapterBar: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppUI.self) private var ui
    @FocusState private var focus: Int?

    static func text(_ c: Chapter, _ i: Int) -> String {
        "\(c.title ?? String(localized: "Chapter \(i + 1)")) · \(TimeFormat.text(c.start.seconds))"
    }

    var body: some View {
        let now = engine.chapters.lastIndex { $0.start.seconds <= engine.currentTime + 0.01 }
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 24) {
                    ForEach(Array(engine.chapters.enumerated()), id: \.element.id) { i, c in
                        Button {
                            engine.seek(to: c.start.seconds)
                            withAnimation { ui.chaptersVisible = false }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(c.title ?? String(localized: "Chapter \(i + 1)")).lineLimit(1)
                                Text(TimeFormat.text(c.start.seconds)).font(.caption).monospacedDigit().foregroundStyle(.secondaryText)
                            }
                            .frame(minWidth: 180, alignment: .leading)
                        }
                        .accessibilityAddTraits(i == now ? .isSelected : [])
                        .identifier("chapter:\(i + 1)")
                        .focused($focus, equals: i)
                        .id(i)
                    }
                }
                .padding(.horizontal, 48).padding(.vertical, 24)
            }
            // Focus on the current chapter (tvOS: continue from there with the arrows). As with the track list, the
            // assignment in onAppear was not enough (1y (4), focus on "kapitel:1"): when appearing, the touch surface
            // disappears together with the focus, tvOS looks for a new one and takes the default (`defaultFocus`)
            .defaultFocus($focus, now ?? 0, priority: .userInitiated)
            .onAppear {
                if let now { reader.scrollTo(now, anchor: .center) }
                focus = now ?? 0
            }
        }
        .background(.ultraThinMaterial)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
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
