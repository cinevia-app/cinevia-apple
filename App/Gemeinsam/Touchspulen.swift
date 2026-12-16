import CineviaEngine
import SwiftUI

// Spulen mit der Touchflaeche der Siri Remote (tvOS), wie in Apples TV-App, solange die Bedienleiste nicht zu sehen ist:
// - Klick auf den rechten/linken Rand der Flaeche (bzw. Ring): +/- Spulschritt (Standard 10 s)
// - Wischen nach rechts/links: ebenso
// - Rand gedrueckt halten: spult beschleunigt (30, 60, 120, 240, 480 s je Sekunde, alle 1,5 s doppelt so schnell) mit
//   Vorschau der Zielzeit; Loslassen springt dorthin
// - Wischen nach unten: Kapitelleiste; darin bewegen die Pfeile den Fokus, Klick springt zum Kapitel
// Aktiv nur, wenn nichts anderes die Pfeile braucht (Leiste, Spuren, Kapitel, Karte "Naechste Folge"); dann haelt die
// unsichtbare Touchflaeche in der Wiedergabe den Fokus.

@Observable @MainActor
final class Touchspulen {
    static let geteilt = Touchspulen()

    /// Zielzeit waehrend des Haltens (Vorschau); nil sonst
    private(set) var vorschau: Double?
    /// Richtung des Haltens: +1 vor, -1 zurueck
    private(set) var richtung = 0
    /// Aktuelle Geschwindigkeit beim Halten (Sekunden Film je Sekunde)
    private(set) var tempo: Double = 0
    /// Letzte Geste (fuer ansicht_lesen und Tests): "klick+", "wisch-", "halten+ 2:10" …
    private(set) var letzte: String?
    @ObservationIgnored var aktiv = false
    @ObservationIgnored weak var engine: PlaybackEngine?
    @ObservationIgnored var schritt: () -> Int = { 10 }
    @ObservationIgnored private var takt: Task<Void, Never>?

    func schritt(_ r: Int, geste: String) {
        springe(r, sekunden: schritt(), geste: geste)
    }

    /// Letzter Sprung (Anzeige, ansicht_lesen `sprung`, HUD): Richtung, Summe der Sekunden, Geste; mehrere hintereinander
    /// in dieselbe Richtung zaehlen zusammen ("+30 s"). Name aus der Zeit, als es ihn nur fuer den Doppeltipp gab.
    private(set) var doppeltipp: DoppeltippStand?
    /// Fuer das HUD: der letzte Sprung mit Uhrzeit (bleibt nach dem Ausblenden der Anzeige stehen)
    private(set) var letzterSprung: (stand: DoppeltippStand, um: Date)?
    @ObservationIgnored private var doppeltippAus: Task<Void, Never>?

    /// Doppeltipp (iOS) links/rechts: Spulschritt
    func doppeltippen(_ r: Int, schritt: Int) {
        springe(r, sekunden: schritt, geste: "doppeltipp")
    }

    /// Ein Sprung um `sekunden` in Richtung `r`, gleich auf allen Plattformen: Klick und Wischen auf der Touchflaeche
    /// (tvOS), Doppeltipp (iOS), Pfeiltaste und Umschalt-Pfeil (Mac, iPad mit Tastatur). Zeigt "+10 s" an der Seite
    /// (Anzeige 1,2 s), mehrere hintereinander zaehlen zusammen.
    func springe(_ r: Int, sekunden: Int, geste: String) {
        guard let engine, r != 0, sekunden > 0 else { return }
        engine.skip(by: Double(r * sekunden))
        letzte = "\(geste)\(r > 0 ? "+" : "-")"
        let summe = (doppeltipp?.richtung == r ? doppeltipp!.sekunden : 0) + sekunden
        let neu = DoppeltippStand(richtung: r, sekunden: summe, geste: geste)
        withAnimation(.easeOut(duration: 0.15)) { doppeltipp = neu }
        letzterSprung = (neu, Date())
        doppeltippAus?.cancel()
        doppeltippAus = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            withAnimation { self?.doppeltipp = nil }
        }
    }

    /// Fuer HUD und ansicht_lesen: "+10 s (taste)"
    static func text(_ d: DoppeltippStand) -> String {
        "\(d.richtung > 0 ? "+" : "−")\(d.sekunden) s (\(d.geste))"
    }

    /// Wischen auf dem Bild (iOS): Zielzeit folgt dem Finger, Loslassen springt
    func ziehen(_ ziel: Double, von start: Double) {
        guard let engine else { return }
        vorschau = min(max(0, ziel), max(0, engine.duration - 1))
        richtung = ziel >= start ? 1 : -1
        tempo = 0
    }

    func ziehenEndet() {
        guard let v = vorschau, let engine else { return }
        let d = v - engine.currentTime
        engine.seek(to: v)
        letzte = "wisch\(d >= 0 ? "+" : "-") \(Zeit.text(abs(d)))"
        vorschau = nil
        richtung = 0
    }

    func haltenBeginnt(_ r: Int) {
        guard let engine else { return }
        richtung = r
        vorschau = engine.currentTime
        tempo = 30
        takt?.cancel()
        let beginn = Date()
        takt = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, let v = self.vorschau, let engine = self.engine else { return }
                let t = Date().timeIntervalSince(beginn)
                self.tempo = min(480, 30 * pow(2, (t / 1.5).rounded(.down)))
                self.vorschau = min(max(0, v + Double(self.richtung) * self.tempo * 0.1), max(0, engine.duration - 1))
            }
        }
    }

    func haltenEndet(abbrechen: Bool = false) {
        takt?.cancel()
        takt = nil
        guard let v = vorschau, let engine else { vorschau = nil; return }
        let d = v - engine.currentTime
        if !abbrechen { engine.seek(to: v) }
        letzte = "halten\(richtung > 0 ? "+" : "-") \(Zeit.text(abs(d)))"
        vorschau = nil
        richtung = 0
        tempo = 0
    }
}

struct DoppeltippStand: Equatable {
    var richtung: Int
    var sekunden: Int
    /// klick, wisch, doppeltipp, taste, taste_umschalt
    var geste = "doppeltipp"
}

/// Vorschau beim Halten: Zielzeit gross, darunter der Abstand und das Tempo. Kennung `spul_vorschau`.
struct SpulVorschau: View {
    @Environment(PlaybackEngine.self) private var engine
    let ziel: Double
    let richtung: Int
    let tempo: Double

    var body: some View {
        let d = ziel - engine.currentTime
        VStack(spacing: 8) {
            Label(Zeit.text(ziel), systemImage: richtung > 0 ? "forward.fill" : "backward.fill")
                .font(.system(size: 64, weight: .semibold).monospacedDigit())
            Group {
                if tempo > 0 {
                    Text("\(d >= 0 ? "+" : "−")\(Zeit.text(abs(d))) · \(Int(tempo))×")
                } else {
                    Text(verbatim: "\(d >= 0 ? "+" : "−")\(Zeit.text(abs(d)))")
                }
            }
                .font(.title3.monospacedDigit())
                .foregroundStyle(.nebentext)
        }
        .padding(.horizontal, 40).padding(.vertical, 24)
        .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 20))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .kennung("spul_vorschau")
    }
}

#if os(tvOS)
/// Erkenner am Fenster fuer das Halten links/rechts. Klick und Wischen kommen als Move-Command bei der Wiedergabe an
/// (`onMoveCommand`; ein Tap-Erkenner am Fenster bekam die Pfeile im Simulator nicht)
@MainActor
final class TouchspulenErkenner: NSObject, UIGestureRecognizerDelegate {
    private var erkenner: [UIGestureRecognizer] = []

    func anhaengen(_ window: UIWindow) {
        abhaengen()
        for (taste, r) in [(UIPress.PressType.rightArrow, 1), (.leftArrow, -1)] {
            let halten = UILongPressGestureRecognizer(target: self, action: r > 0 ? #selector(haltenRechts(_:)) : #selector(haltenLinks(_:)))
            halten.allowedPressTypes = [NSNumber(value: taste.rawValue)]
            halten.minimumPressDuration = 0.5
            for g in [halten] as [UIGestureRecognizer] {
                g.delegate = self
                window.addGestureRecognizer(g)
                erkenner.append(g)
            }
        }
    }

    func abhaengen() {
        for g in erkenner { g.view?.removeGestureRecognizer(g) }
        erkenner = []
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { Touchspulen.geteilt.aktiv }

    @objc private func haltenRechts(_ g: UILongPressGestureRecognizer) { halten(g, 1) }
    @objc private func haltenLinks(_ g: UILongPressGestureRecognizer) { halten(g, -1) }

    private func halten(_ g: UILongPressGestureRecognizer, _ r: Int) {
        let t = Touchspulen.geteilt
        switch g.state {
        case .began:
            t.haltenBeginnt(r)
        case .ended: t.haltenEndet()
        case .cancelled, .failed: t.haltenEndet(abbrechen: true)
        default: break
        }
    }
}
#endif
