import CoreMedia

/// Ton-Zeitstempel fortschreiben: Matroska rundet auf 1 ms, ein DTS-Rahmen dauert 10,667 ms, AAC 21,333 ms. Mit der PTS
/// des Containers lag zwischen jedem Paket 0,33 ms Luecke oder 0,67 ms Ueberlappung; der Renderer fuellt Stille ein bzw.
/// schneidet ab, alle 10 ms: Knistern (Owner-Befund 09.11.2026, Apple TV; `engine-probe tonpts`). Jedes Paket beginnt
/// deshalb am genauen Ende des vorigen, solange der Container hoechstens `rundung` davon abweicht; mehr ist ein echter
/// Sprung (Schnitt, Fuge, Luecke im Strom), dort gilt wieder die PTS des Containers.
public struct TonAnschluss: Sendable {
    public static let rundung = CMTime(value: 2, timescale: 1000)
    public private(set) var naechste: CMTime?
    public private(set) var angeglichen = 0
    public private(set) var spruenge = 0
    public private(set) var groessteKorrekturMs = 0.0

    public init() {}

    /// Darstellungszeit fuer ein Paket mit dieser PTS des Containers
    public mutating func pts(fuer container: CMTime) -> CMTime {
        guard let n = naechste else { return container }
        let abw = CMTimeSubtract(container, n)
        guard CMTimeCompare(CMTimeAbsoluteValue(abw), Self.rundung) <= 0 else {
            spruenge += 1
            return container
        }
        if CMTimeCompare(abw, .zero) != 0 {
            angeglichen += 1
            groessteKorrekturMs = max(groessteKorrekturMs, abs(abw.seconds) * 1000)
        }
        return n
    }

    /// Fuer Tests: Zustand mit diesem Ende des vorigen Puffers
    static func nach(_ a: TonAnschluss, ende: CMTime) -> TonAnschluss {
        var b = a
        b.naechste = ende
        return b
    }

    /// Nach dem Bauen des Puffers: sein Ende ist der Anfang des naechsten
    public mutating func gebaut(_ sb: CMSampleBuffer) {
        let d = sb.duration
        naechste = d.isValid && d > .zero ? CMTimeAdd(sb.presentationTimeStamp, d) : nil
    }
}
