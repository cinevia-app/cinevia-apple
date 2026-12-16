import AVFoundation
import AVKit
import CineviaEngine
import FilmhortSteuerung
#if os(macOS)
import AppKit
#endif

/// Bild-in-Bild auf iOS und macOS: AVPictureInPictureController mit der AVSampleBufferDisplayLayer der Engine
/// (ContentSource fuer Sample-Buffer). Gezeigt wird nur das Video, ohne Untertitel-Ebene und ohne die eigene Glaettung
/// (die ruht waehrend Bild-in-Bild, `PlaybackEngine.bildImBild`). Rueckkehr: Knopf im Fenster oder Ende in der App.
/// Steuerung: bild_im_bild_lesen/_setzen, Element bild_im_bild. tvOS: nicht vorgesehen (Auftrag Engine 5).
@Observable @MainActor
final class BildImBild {
    private(set) var aktiv = false
    private(set) var moeglich = false
    private(set) var fehler: String?
    /// iOS: Bild-in-Bild startet beim Wechsel zum Home-Bildschirm von selbst (canStartPictureInPictureAutomaticallyFromInline)
    private(set) var automatisch = true

    #if os(iOS) || os(macOS)
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var helfer: Helfer?
    @ObservationIgnored private var beobachter: NSKeyValueObservation?
    #endif
    @ObservationIgnored private let engine: PlaybackEngine

    static var unterstuetzt: Bool {
        #if os(iOS) || os(macOS)
        AVPictureInPictureController.isPictureInPictureSupported()
        #else
        false
        #endif
    }

    init(engine: PlaybackEngine) {
        self.engine = engine
    }

    /// Einrichten, sobald die Display-Layer in einem Fenster haengt (VideoEbene)
    func einrichten() {
        #if os(iOS) || os(macOS)
        guard controller == nil, Self.unterstuetzt else { return }
        let h = Helfer(self, engine)
        let quelle = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: engine.displayLayer, playbackDelegate: h)
        let c = AVPictureInPictureController(contentSource: quelle)
        c.delegate = h
        #if os(iOS)
        c.canStartPictureInPictureAutomaticallyFromInline = automatisch
        #endif
        helfer = h
        controller = c
        beobachter = c.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            let m = c.isPictureInPicturePossible
            Task { @MainActor in self?.moeglich = m }
        }
        #endif
    }

    /// Wiedergabestand hat sich geaendert (Pause, Dauer): Bild-in-Bild-Fenster nachziehen
    func zustandGeaendert() {
        #if os(iOS) || os(macOS)
        controller?.invalidatePlaybackState()
        #endif
    }

    func starte() throws {
        #if os(iOS) || os(macOS)
        einrichten()
        guard let c = controller else { throw SteuerFehler.nichtVerfuegbar("Bild-in-Bild") }
        guard engine.state != .idle else { throw SteuerFehler("nichts_offen", "Es laeuft nichts; erst wiedergabe_starten.", status: 409) }
        guard c.isPictureInPicturePossible else {
            throw SteuerFehler("nicht_moeglich", "Bild-in-Bild ist gerade nicht moeglich (Video noch nicht bereit oder Fenster verdeckt).", status: 409)
        }
        fehler = nil
        c.startPictureInPicture()
        #else
        throw SteuerFehler.nichtVerfuegbar("Bild-in-Bild")
        #endif
    }

    func beende() {
        #if os(iOS) || os(macOS)
        controller?.stopPictureInPicture()
        #endif
    }

    func setzeAutomatisch(_ an: Bool) {
        automatisch = an
        #if os(iOS)
        controller?.canStartPictureInPictureAutomaticallyFromInline = an
        #endif
    }

    fileprivate func gestartet(_ an: Bool) {
        aktiv = an
        engine.bildImBild = an
        Startargumente.log("BILDIMBILD \(an ? "an" : "aus")")
    }

    fileprivate func gescheitert(_ e: Error) {
        fehler = "\(e.localizedDescription)"
        gestartet(false)
    }

    #if os(iOS) || os(macOS)
    /// Delegierte fuer Controller und Wiedergabe; AVKit ruft auf dem Hauptthread (@preconcurrency prueft das zur Laufzeit)
    @MainActor
    private final class Helfer: NSObject, @preconcurrency AVPictureInPictureControllerDelegate,
                                @preconcurrency AVPictureInPictureSampleBufferPlaybackDelegate {
        weak var bib: BildImBild?
        let engine: PlaybackEngine

        init(_ bib: BildImBild, _ engine: PlaybackEngine) {
            self.bib = bib
            self.engine = engine
        }

        func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
            bib?.gestartet(true)
        }

        func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
            bib?.gestartet(false)
        }

        func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
            bib?.gescheitert(error)
        }

        func pictureInPictureController(_ c: AVPictureInPictureController,
                                        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler fertig: @escaping (Bool) -> Void) {
            // Die Wiedergabe-Ansicht steht noch (Sitzung spielt); am Mac das Fenster nach vorn holen
            #if os(macOS)
            NSApp.activate()
            NSApp.windows.first { $0.isVisible }?.makeKeyAndOrderFront(nil)
            #endif
            fertig(true)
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
                                        completion fertig: @escaping () -> Void) {
            engine.skip(by: skipInterval.seconds)
            fertig()
        }
    }
    #endif
}
