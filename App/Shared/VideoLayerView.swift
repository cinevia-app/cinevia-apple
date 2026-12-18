import AVFoundation
#if os(tvOS)
import AVKit // UIWindow.avDisplayManager
#endif
import CineviaEngine
import SwiftUI

/// Hosts the engine's AVSampleBufferDisplayLayer in a view.
/// On tvOS it reports frame rate and dynamic range to the Apple TV (Match Content), so the TV
/// switches to HDR mode for HDR10 content.
/// Content rate for "Match Frame Rate": the smoothing target rate (also while smoothing is temporarily idle, so the
/// TV does not switch on fallback and restart), otherwise the stream's rate (PAL interlaced 25:
/// the multiple also fits the 50p of deinterlacing). The playback view reads it in `body` and passes
/// it in as `outputRate`: that way SwiftUI rebuilds the layer when smoothing turns on or off during playback
/// or angle and version change the rate, and "Match Frame Rate" re-tunes the display mode.
@MainActor func contentRate(_ engine: PlaybackEngine) -> Double? {
    engine.displayTargetRate ?? engine.videoFormat?.frameRate
}

#if os(macOS)
struct VideoLayerView: NSViewRepresentable {
    let engine: PlaybackEngine
    let outputRate: Double?
    func makeNSView(context: Context) -> LayerHostView { LayerHostView(layerView: engine.displayLayer) }
    func updateNSView(_ view: LayerHostView, context: Context) {
        view.attachPlayer(engine.hlsPlayer)
        view.content = outputRate
        MatchFrameRate.shared.playback(content: view.content, viewNode: view)
    }
    static func dismantleNSView(_ view: LayerHostView, coordinator: ()) {
        VideoPlacement.shared.unregister(view)
        MatchFrameRate.shared.playback(content: nil, viewNode: nil)
    }

    final class LayerHostView: NSView {
        let layerView: AVSampleBufferDisplayLayer
        init(layerView: AVSampleBufferDisplayLayer) {
            self.layerView = layerView
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.addSublayer(layerView)
            VideoPlacement.shared.register(self) { [weak self] in self?.measurePosition() }
        }
        required init?(coder: NSCoder) { fatalError() }

        /// HLS path (task Engine 52): the AVPlayer's picture above the display layer, same position
        private var playerLayer: AVPlayerLayer?
        func attachPlayer(_ p: AVPlayer?) {
            guard playerLayer?.player !== p else { return }
            playerLayer?.removeFromSuperlayer()
            playerLayer = nil
            guard let p else { return }
            let e = AVPlayerLayer(player: p)
            e.videoGravity = layerView.videoGravity
            e.frame = layerView.frame
            layer?.addSublayer(e)
            playerLayer = e
        }

        /// Position of the layer in the window in points, origin top left (finding Apple TV 13)
        func measurePosition() -> VideoPlacement.MeasurementRun? {
            guard let window, let content = window.contentView else { return nil }
            let isAttached = layerView.superlayer === layer
            // Window coordinates (bottom left) to top left
            let r = convert(isAttached ? layerView.frame : bounds, to: nil)
            let h = content.bounds.height
            return VideoPlacement.MeasurementRun(window: content.bounds.size, layerView: CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height),
                                     isAttached: isAttached, gravity: layerView.videoGravity.rawValue)
        }
        var content: Double?
        /// Different screen or only now in the window: new display link for "Match Frame Rate"
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, content != nil { MatchFrameRate.shared.playback(content: content, viewNode: self) }
        }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Check picture edges: moved or scaled, otherwise exactly the window
            layerView.frame = FrameEdgesCheck.shared.frame(in: bounds, yDown: isFlipped)
            playerLayer?.frame = layerView.frame
            CATransaction.commit()
            VideoPlacement.shared.frameSet(layerView.frame)
        }
    }
}
#else
struct VideoLayerView: UIViewRepresentable {
    let engine: PlaybackEngine
    let outputRate: Double?
    func makeUIView(context: Context) -> LayerHostView { LayerHostView(engine: engine) }
    func updateUIView(_ view: LayerHostView, context: Context) {
        view.attachPlayer(engine.hlsPlayer)
        // On every UI change; the display mode only sets anything when the format is new. Without a format (the
        // next file is still loading) the previous criteria stay in place.
        if let f = engine.videoFormat { view.formatKnown(f, rate: outputRate) }
        MatchFrameRate.shared.playback(content: outputRate, viewNode: view)
    }
    static func dismantleUIView(_ view: LayerHostView, coordinator: ()) {
        VideoPlacement.shared.unregister(view)
        MatchFrameRate.shared.playback(content: nil, viewNode: nil)
        #if os(tvOS)
        DisplayMode.shared.releaseCriteria(reason: "playback view closed")
        #endif
    }

    final class LayerHostView: UIView {
        let layerView: AVSampleBufferDisplayLayer
        init(engine: PlaybackEngine) {
            self.layerView = engine.displayLayer
            super.init(frame: .zero)
            backgroundColor = .black
            layer.addSublayer(layerView)
            VideoPlacement.shared.register(self) { [weak self] in self?.measurePosition() }
        }
        required init?(coder: NSCoder) { fatalError() }

        /// HLS path (task Engine 52): the AVPlayer's picture above the display layer, same position
        private var playerLayer: AVPlayerLayer?
        func attachPlayer(_ p: AVPlayer?) {
            guard playerLayer?.player !== p else { return }
            playerLayer?.removeFromSuperlayer()
            playerLayer = nil
            guard let p else { return }
            let e = AVPlayerLayer(player: p)
            e.videoGravity = layerView.videoGravity
            e.frame = layerView.frame
            layer.addSublayer(e)
            playerLayer = e
        }

        /// Position of the layer in the window in points (finding Apple TV 13): frame converted via the layer itself, so
        /// that a moved layer or one set from elsewhere also appears correctly
        func measurePosition() -> VideoPlacement.MeasurementRun? {
            guard let window else { return nil }
            let isAttached = layerView.superlayer === layer
            let r = isAttached ? layerView.convert(layerView.bounds, to: window.layer) : convert(bounds, to: window)
            return VideoPlacement.MeasurementRun(window: window.bounds.size, layerView: r, isAttached: isAttached,
                                     gravity: layerView.videoGravity.rawValue)
        }
        #if os(tvOS)
        /// The video layer never takes focus (offen.md 0j): arrows belong to the buttons above it (bar, "Next Episode"
        /// card) or, without the bar, to the touch surface. UIView is not focusable anyway; stated explicitly here,
        /// so that a later subclass or gesture does not silently change it.
        override var canBecomeFocused: Bool { false }
        #endif
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Check picture edges: moved or scaled, otherwise exactly the view
            layerView.frame = FrameEdgesCheck.shared.frame(in: bounds)
            playerLayer?.frame = layerView.frame
            CATransaction.commit()
            VideoPlacement.shared.frameSet(layerView.frame)
        }

        /// Last known video format (in case the layer only gets into the window afterwards)
        private var format: VideoFormat?
        /// Matching output rate (smoothing), if it differs from the format's frame rate
        private var rate: Double?

        func formatKnown(_ f: VideoFormat, rate r: Double?) {
            format = f
            if let r, let fr = f.frameRate, abs(r - fr) <= 0.01 { rate = nil } else { rate = r }
            #if os(tvOS)
            if let window { DisplayMode.shared.requestCriteria(f, rate: rate, window: window, occasion: "video format known") }
            #endif
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            #if os(tvOS)
            if let window, let format {
                DisplayMode.shared.requestCriteria(format, rate: rate, window: window, occasion: "video layer in window")
            } else if window == nil, format != nil {
                // A full-screen card (settings, setup) takes the view below out of the window: playback
                // continues, the criteria stay. They are only cleared at the end (dismantleUIView).
                DisplayMode.shared.layerFromWindow()
            }
            // Long-pressing Play/Pause toggles the diagnostics overlay; on the window so it arrives regardless
            // of focus. A recognized long press cancels the press, so Play/Pause then does not toggle.
            if let g = hudGesture { g.view?.removeGestureRecognizer(g); hudGesture = nil }
            if let window {
                let g = UILongPressGestureRecognizer(target: self, action: #selector(hudPressed(_:)))
                g.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
                g.minimumPressDuration = 0.8
                window.addGestureRecognizer(g)
                hudGesture = g
                // Seeking with the touch surface (click, hold, swipe left/right; TouchSeeking.swift)
                scrubRecognizer.append(window)
            } else {
                scrubRecognizer.detach()
            }
            #endif
        }

        #if os(tvOS)
        private let scrubRecognizer = TouchSeekRecognizer()
        private var hudGesture: UILongPressGestureRecognizer?
        #if DEBUG || TESTMODE
        /// Test mode: holding Play/Pause for the smoothing comparison input's hold time (2 s) toggles the A/B comparison of
        /// smoothing while still holding; shorter (from 0.8 s) toggles the diagnostics overlay on release as before
        private var comparisonWakeTask: Task<Void, Never>?
        private var comparisonTriggered = false
        @objc private func hudPressed(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began:
                comparisonWakeTask?.cancel()
                comparisonTriggered = false
                let waitFor = max(0, SmoothingComparisonInput.holdS - g.minimumPressDuration)
                comparisonWakeTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(waitFor))
                    guard let self, !Task.isCancelled else { return }
                    self.comparisonTriggered = true
                    SmoothingComparisonInput.trigger?("play_pause_hold")
                }
            case .ended, .cancelled, .failed:
                comparisonWakeTask?.cancel()
                comparisonWakeTask = nil
                if g.state == .ended, !comparisonTriggered { DiagnosticsHUD.switchOver() }
            default:
                break
            }
        }
        #else
        @objc private func hudPressed(_ g: UILongPressGestureRecognizer) {
            if g.state == .began { DiagnosticsHUD.switchOver() }
        }
        #endif
        #endif
    }
}
#endif
