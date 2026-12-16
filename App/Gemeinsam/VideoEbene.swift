import AVFoundation
#if os(tvOS)
import AVKit // UIWindow.avDisplayManager
#endif
import CineviaEngine
import SwiftUI

/// Haengt die AVSampleBufferDisplayLayer der Engine in eine View.
/// Auf tvOS meldet sie dem Apple TV Bildrate und Dynamikumfang (Match Content), damit der Fernseher
/// fuer HDR10-Inhalte in den HDR-Modus schaltet.
/// Inhaltsrate fuer "Bildrate anpassen": Zielrate der Glaettung (auch waehrend sie voruebergehend ruht, damit der
/// Fernseher beim Rueckfall und Wiederanlauf nicht umschaltet), sonst die Rate des Stroms (PAL-Zeilensprung 25:
/// das Vielfache passt auch fuer die 50p des Deinterlacings). Die Wiedergabe-Ansicht liest sie in `body` und reicht
/// sie als `ausgaberate` herein: so baut SwiftUI die Ebene neu ab, wenn die Glaettung waehrend der Wiedergabe an- oder
/// ausgeht oder Winkel und Fassung die Rate aendern, und "Bildrate anpassen" stimmt den Anzeigemodus neu ab.
@MainActor func inhaltsrate(_ engine: PlaybackEngine) -> Double? {
    engine.anzeigeZielrate ?? engine.videoFormat?.frameRate
}

#if os(macOS)
struct VideoEbene: NSViewRepresentable {
    let engine: PlaybackEngine
    let ausgaberate: Double?
    func makeNSView(context: Context) -> EbenenView { EbenenView(ebene: engine.displayLayer) }
    func updateNSView(_ view: EbenenView, context: Context) {
        view.spieler(engine.hlsSpieler)
        view.inhalt = ausgaberate
        BildrateAnpassen.geteilt.wiedergabe(inhalt: view.inhalt, ansicht: view)
    }
    static func dismantleNSView(_ view: EbenenView, coordinator: ()) {
        VideoLage.geteilt.abmelden(view)
        BildrateAnpassen.geteilt.wiedergabe(inhalt: nil, ansicht: nil)
    }

    final class EbenenView: NSView {
        let ebene: AVSampleBufferDisplayLayer
        init(ebene: AVSampleBufferDisplayLayer) {
            self.ebene = ebene
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.addSublayer(ebene)
            VideoLage.geteilt.anmelden(self) { [weak self] in self?.lageMessen() }
        }
        required init?(coder: NSCoder) { fatalError() }

        /// HLS-Weg (Auftrag Engine 52): Bild des AVPlayer ueber der Display-Layer, gleiche Lage
        private var spielerEbene: AVPlayerLayer?
        func spieler(_ p: AVPlayer?) {
            guard spielerEbene?.player !== p else { return }
            spielerEbene?.removeFromSuperlayer()
            spielerEbene = nil
            guard let p else { return }
            let e = AVPlayerLayer(player: p)
            e.videoGravity = ebene.videoGravity
            e.frame = ebene.frame
            layer?.addSublayer(e)
            spielerEbene = e
        }

        /// Lage der Ebene im Fenster in Punkten, Ursprung oben links (Befund Apple TV 13)
        func lageMessen() -> VideoLage.Messung? {
            guard let window, let inhalt = window.contentView else { return nil }
            let angehaengt = ebene.superlayer === layer
            // Fensterkoordinaten (unten links) nach oben links
            let r = convert(angehaengt ? ebene.frame : bounds, to: nil)
            let h = inhalt.bounds.height
            return VideoLage.Messung(fenster: inhalt.bounds.size, ebene: CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height),
                                     angehaengt: angehaengt, schwerkraft: ebene.videoGravity.rawValue)
        }
        var inhalt: Double?
        /// Anderer Bildschirm oder erst jetzt im Fenster: Display-Link fuer "Bildrate anpassen" neu
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, inhalt != nil { BildrateAnpassen.geteilt.wiedergabe(inhalt: inhalt, ansicht: self) }
        }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Bildraender pruefen: verschoben oder skaliert, sonst genau das Fenster
            ebene.frame = BildraenderPruefung.geteilt.rahmen(in: bounds, yNachUnten: isFlipped)
            spielerEbene?.frame = ebene.frame
            CATransaction.commit()
            VideoLage.geteilt.frameGesetzt(ebene.frame)
        }
    }
}
#else
struct VideoEbene: UIViewRepresentable {
    let engine: PlaybackEngine
    let ausgaberate: Double?
    func makeUIView(context: Context) -> EbenenView { EbenenView(engine: engine) }
    func updateUIView(_ view: EbenenView, context: Context) {
        view.spieler(engine.hlsSpieler)
        // Bei jeder Aenderung der Oberflaeche; Anzeigemodus setzt nur, wenn das Format neu ist. Ohne Format (die
        // naechste Datei laedt noch) bleiben die bisherigen Kriterien stehen.
        if let f = engine.videoFormat { view.formatBekannt(f, rate: ausgaberate) }
        BildrateAnpassen.geteilt.wiedergabe(inhalt: ausgaberate, ansicht: view)
    }
    static func dismantleUIView(_ view: EbenenView, coordinator: ()) {
        VideoLage.geteilt.abmelden(view)
        BildrateAnpassen.geteilt.wiedergabe(inhalt: nil, ansicht: nil)
        #if os(tvOS)
        Anzeigemodus.geteilt.kriterienFreigeben(grund: "Wiedergabe-Ansicht geschlossen")
        #endif
    }

    final class EbenenView: UIView {
        let ebene: AVSampleBufferDisplayLayer
        init(engine: PlaybackEngine) {
            self.ebene = engine.displayLayer
            super.init(frame: .zero)
            backgroundColor = .black
            layer.addSublayer(ebene)
            VideoLage.geteilt.anmelden(self) { [weak self] in self?.lageMessen() }
        }
        required init?(coder: NSCoder) { fatalError() }

        /// HLS-Weg (Auftrag Engine 52): Bild des AVPlayer ueber der Display-Layer, gleiche Lage
        private var spielerEbene: AVPlayerLayer?
        func spieler(_ p: AVPlayer?) {
            guard spielerEbene?.player !== p else { return }
            spielerEbene?.removeFromSuperlayer()
            spielerEbene = nil
            guard let p else { return }
            let e = AVPlayerLayer(player: p)
            e.videoGravity = ebene.videoGravity
            e.frame = ebene.frame
            layer.addSublayer(e)
            spielerEbene = e
        }

        /// Lage der Ebene im Fenster in Punkten (Befund Apple TV 13): Frame ueber die Ebene selbst umgerechnet, damit
        /// auch eine verschobene oder fremd gesetzte Ebene richtig erscheint
        func lageMessen() -> VideoLage.Messung? {
            guard let window else { return nil }
            let angehaengt = ebene.superlayer === layer
            let r = angehaengt ? ebene.convert(ebene.bounds, to: window.layer) : convert(bounds, to: window)
            return VideoLage.Messung(fenster: window.bounds.size, ebene: r, angehaengt: angehaengt,
                                     schwerkraft: ebene.videoGravity.rawValue)
        }
        #if os(tvOS)
        /// Die Videoebene nimmt nie den Fokus (offen.md 0j): Pfeile gehoeren den Knoepfen darueber (Leiste, Karte
        /// "Naechste Folge") bzw. ohne Leiste der Touchflaeche. UIView ist ohnehin nicht fokussierbar; hier ausdruecklich,
        /// damit eine spaetere Unterklasse oder Geste es nicht still aendert.
        override var canBecomeFocused: Bool { false }
        #endif
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Bildraender pruefen: verschoben oder skaliert, sonst genau die Ansicht
            ebene.frame = BildraenderPruefung.geteilt.rahmen(in: bounds)
            spielerEbene?.frame = ebene.frame
            CATransaction.commit()
            VideoLage.geteilt.frameGesetzt(ebene.frame)
        }

        /// Zuletzt bekanntes Videoformat (fuer den Fall, dass die Ebene erst danach ins Fenster kommt)
        private var format: VideoFormat?
        /// Ausgaberate dazu (Glaettung), wenn sie von der Bildrate des Formats abweicht
        private var rate: Double?

        func formatBekannt(_ f: VideoFormat, rate r: Double?) {
            format = f
            if let r, let fr = f.frameRate, abs(r - fr) <= 0.01 { rate = nil } else { rate = r }
            #if os(tvOS)
            if let window { Anzeigemodus.geteilt.kriterienWuenschen(f, rate: rate, fenster: window, anlass: "Videoformat bekannt") }
            #endif
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            #if os(tvOS)
            if let window, let format {
                Anzeigemodus.geteilt.kriterienWuenschen(format, rate: rate, fenster: window, anlass: "Video-Ebene im Fenster")
            } else if window == nil, format != nil {
                // Eine Karte im Vollbild (Einstellungen, Einrichtung) nimmt die Ansicht darunter aus dem Fenster: die
                // Wiedergabe laeuft weiter, die Kriterien bleiben. Geloescht wird nur am Ende (dismantleUIView).
                Anzeigemodus.geteilt.ebeneAusDemFenster()
            }
            // Langes Druecken von Play/Pause schaltet die Diagnose-Einblendung; am Fenster, damit es unabhaengig
            // vom Fokus ankommt. Ein erkanntes langes Druecken bricht den Druck ab, Play/Pause schaltet dann nicht.
            if let g = hudGeste { g.view?.removeGestureRecognizer(g); hudGeste = nil }
            if let window {
                let g = UILongPressGestureRecognizer(target: self, action: #selector(hudGedrueckt(_:)))
                g.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
                g.minimumPressDuration = 0.8
                window.addGestureRecognizer(g)
                hudGeste = g
                // Spulen mit der Touchflaeche (Klick, Halten, Wischen links/rechts; Touchspulen.swift)
                spulErkenner.anhaengen(window)
            } else {
                spulErkenner.abhaengen()
            }
            #endif
        }

        #if os(tvOS)
        private let spulErkenner = TouchspulenErkenner()
        private var hudGeste: UILongPressGestureRecognizer?
        #if DEBUG || TESTBETRIEB
        /// Testbetrieb: Play/Pause `GlaettungVergleichEingabe.haltenS` (2 s) halten schaltet den A/B-Vergleich der
        /// Glaettung, noch waehrend des Haltens; kuerzer (ab 0,8 s) beim Loslassen wie bisher die Diagnose-Einblendung
        private var vergleichWecker: Task<Void, Never>?
        private var vergleichAusgeloest = false
        @objc private func hudGedrueckt(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began:
                vergleichWecker?.cancel()
                vergleichAusgeloest = false
                let warten = max(0, GlaettungVergleichEingabe.haltenS - g.minimumPressDuration)
                vergleichWecker = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(warten))
                    guard let self, !Task.isCancelled else { return }
                    self.vergleichAusgeloest = true
                    GlaettungVergleichEingabe.ausloesen?("play_pause_halten")
                }
            case .ended, .cancelled, .failed:
                vergleichWecker?.cancel()
                vergleichWecker = nil
                if g.state == .ended, !vergleichAusgeloest { DiagnoseHUD.umschalten() }
            default:
                break
            }
        }
        #else
        @objc private func hudGedrueckt(_ g: UILongPressGestureRecognizer) {
            if g.state == .began { DiagnoseHUD.umschalten() }
        }
        #endif
        #endif
    }
}
#endif
