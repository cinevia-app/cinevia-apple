import CineviaEngine
import FilmhortSteuerung
import Foundation

/// Schlummer-Timer: haelt die Wiedergabe nach einer Zeit, am Ende des laufenden Kapitels oder am Ende des Titels an
/// (dann ohne die naechste Datei der Warteschlange). Bei Minuten wird der Ton in den letzten 10 s leiser und danach
/// wieder auf den alten Wert gesetzt. Steuerung: schlummer_lesen/_setzen, Elemente schlummer:*.
@Observable @MainActor
final class Schlummer {
    enum Art: String { case minuten, kapitelende, titelende }

    private(set) var art: Art?
    /// Zeitpunkt bei `minuten`
    private(set) var ende: Date?
    /// Position, an der angehalten wird (Kapitelende)
    private(set) var endePosition: Double?
    /// Zuletzt ausgeloest (fuer Anzeige und Log)
    private(set) var ausgeloest: Date?
    @ObservationIgnored private var takt: Task<Void, Never>?
    @ObservationIgnored private var lautstaerkeVorher: Float?
    static let ausblenden = 10.0
    static let minutenAuswahl = [15, 30, 45, 60, 90]

    var aktiv: Bool { art != nil }

    func starte(minuten: Int, engine: PlaybackEngine) {
        aus(engine: engine)
        art = .minuten
        ende = Date().addingTimeInterval(Double(minuten) * 60)
        laufe(engine)
    }

    func starteBisKapitelende(engine: PlaybackEngine) throws {
        let t = engine.currentTime
        guard let i = engine.chapters.lastIndex(where: { $0.start.seconds <= t + 0.01 }) else {
            throw SteuerFehler("keine_kapitel", "Diese Datei hat keine Kapitel; minuten oder titelende nehmen.", status: 409)
        }
        let c = engine.chapters[i]
        let naechstes = i + 1 < engine.chapters.count ? engine.chapters[i + 1].start.seconds : nil
        aus(engine: engine)
        art = .kapitelende
        endePosition = c.end?.seconds ?? naechstes ?? engine.duration
        laufe(engine)
    }

    func starteBisTitelende(engine: PlaybackEngine) {
        aus(engine: engine)
        art = .titelende
        endePosition = engine.duration > 0 ? engine.duration : nil
        laufe(engine)
    }

    func aus(engine: PlaybackEngine) {
        takt?.cancel()
        takt = nil
        if let v = lautstaerkeVorher { engine.volume = v }
        lautstaerkeVorher = nil
        art = nil
        ende = nil
        endePosition = nil
    }

    /// Sekunden bis zum Anhalten
    func rest(engine: PlaybackEngine) -> Double? {
        switch art {
        case .minuten?: ende.map { max(0, $0.timeIntervalSinceNow) }
        case .kapitelende?, .titelende?:
            endePosition.map { max(0, ($0 - engine.currentTime) / Double(max(engine.playbackRate, 0.01))) }
        case nil: nil
        }
    }

    func stand(engine: PlaybackEngine) -> SchlummerStand {
        guard let art else { return SchlummerStand(aktiv: false) }
        return SchlummerStand(aktiv: true, art: art.rawValue, restS: rest(engine: engine).map { ($0 * 10).rounded() / 10 },
                              endet: ende.map { $0.formatted(.iso8601) })
    }

    private func laufe(_ engine: PlaybackEngine) {
        takt = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                self.pruefe(engine)
            }
        }
    }

    private func pruefe(_ engine: PlaybackEngine) {
        guard let art, let r = rest(engine: engine) else { return }
        if art == .minuten, r <= Self.ausblenden, engine.state == .playing {
            if lautstaerkeVorher == nil { lautstaerkeVorher = engine.volume }
            engine.volume = (lautstaerkeVorher ?? 1) * Float(max(0, r / Self.ausblenden))
        }
        // Titelende: das Ende selbst haelt die Engine an; ausgeloest heisst hier nur "keine naechste Datei"
        let fertig = art == .titelende ? engine.state == .ended : r <= 0.15
        guard fertig else { return }
        Startargumente.log("SCHLUMMER \(art.rawValue) bei \(Zeit.text(engine.currentTime))")
        engine.pause()
        ausgeloest = Date()
        aus(engine: engine)
    }
}
