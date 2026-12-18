import AVFoundation
import AVKit
import CineviaEngine
import CineviaControl
#if os(macOS)
import AppKit
#endif

/// Picture in Picture on iOS and macOS: AVPictureInPictureController with the engine's AVSampleBufferDisplayLayer
/// (ContentSource for sample buffers). Only the video is shown, without the subtitle layer and without our own smoothing
/// (which pauses during Picture in Picture, `PlaybackEngine` picture in picture). Return: button in the window or end in the app.
/// Control: get_picture_in_picture/set_picture_in_picture, element frame_in_frame. tvOS: not planned (task Engine 5).
@Observable @MainActor
final class PictureInPicture {
    private(set) var active = false
    private(set) var possible = false
    private(set) var failure: String?
    /// iOS: Picture in Picture starts by itself when switching to the Home Screen (canStartPictureInPictureAutomaticallyFromInline)
    private(set) var automatic = true

    #if os(iOS) || os(macOS)
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var pipHelper: PiPHelper?
    @ObservationIgnored private var observer: NSKeyValueObservation?
    #endif
    @ObservationIgnored private let engine: PlaybackEngine

    static var supported: Bool {
        #if os(iOS) || os(macOS)
        AVPictureInPictureController.isPictureInPictureSupported()
        #else
        false
        #endif
    }

    init(engine: PlaybackEngine) {
        self.engine = engine
    }

    /// Set up as soon as the display layer is attached to a window (VideoEbene)
    func setUp() {
        #if os(iOS) || os(macOS)
        guard controller == nil, Self.supported else { return }
        let h = PiPHelper(self, engine)
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: engine.displayLayer, playbackDelegate: h)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = h
        #if os(iOS)
        c.canStartPictureInPictureAutomaticallyFromInline = automatic
        #endif
        pipHelper = h
        controller = c
        observer = c.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            let m = c.isPictureInPicturePossible
            Task { @MainActor in self?.possible = m }
        }
        #endif
    }

    /// Playback state has changed (pause, duration): update the Picture in Picture window
    func stateChanged() {
        #if os(iOS) || os(macOS)
        controller?.invalidatePlaybackState()
        #endif
    }

    func start() throws {
        #if os(iOS) || os(macOS)
        setUp()
        guard let c = controller else { throw ControlError.notAvailable("Picture in Picture") }
        guard engine.state != .idle else { throw ControlError("nothing_playing", "Nothing is playing; call playback_start first.", status: 409) }
        guard c.isPictureInPicturePossible else {
            throw ControlError("not_possible", "Picture in Picture is not possible right now (video not ready yet or window covered).", status: 409)
        }
        failure = nil
        c.startPictureInPicture()
        #else
        throw ControlError.notAvailable("Picture in Picture")
        #endif
    }

    func stop() {
        #if os(iOS) || os(macOS)
        controller?.stopPictureInPicture()
        #endif
    }

    func setAutomatic(_ on: Bool) {
        automatic = on
        #if os(iOS)
        controller?.canStartPictureInPictureAutomaticallyFromInline = on
        #endif
    }

    fileprivate func started(_ on: Bool) {
        active = on
        engine.pictureInPicture = on
        LaunchArguments.log("PICTURE_IN_PICTURE \(on ? "on" : "off")")
    }

    fileprivate func failed(_ e: Error) {
        failure = "\(e.localizedDescription)"
        started(false)
    }

    #if os(iOS) || os(macOS)
    /// Delegates for controller and playback; AVKit calls on the main thread (@preconcurrency checks this at runtime)
    @MainActor
    private final class PiPHelper: NSObject, @preconcurrency AVPictureInPictureControllerDelegate,
                                @preconcurrency AVPictureInPictureSampleBufferPlaybackDelegate {
        weak var pip: PictureInPicture?
        let engine: PlaybackEngine

        init(_ pip: PictureInPicture, _ engine: PlaybackEngine) {
            self.pip = pip
            self.engine = engine
        }

        func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
            pip?.started(true)
        }

        func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
            pip?.started(false)
        }

        func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
            pip?.failed(error)
        }

        func pictureInPictureController(_ c: AVPictureInPictureController,
                                        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
            // The playback view is still there (session is playing); on the Mac bring the window to the front
            #if os(macOS)
            NSApp.activate()
            NSApp.windows.first { $0.isVisible }?.makeKeyAndOrderFront(nil)
            #endif
            done(true)
        }

        func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {
            playing ? engine.play() : engine.pause()
        }

        func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
            let d = engine.duration
            return d > 0 ? CMTimeRange(start: .zero, duration: CMTime(seconds: d, preferredTimescale: 1000))
                         : CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
        }

        func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool {
            engine.state != .playing
        }

        func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

        func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                        completion done: @escaping () -> Void) {
            engine.skip(by: skipInterval.seconds)
            done()
        }
    }
    #endif
}
