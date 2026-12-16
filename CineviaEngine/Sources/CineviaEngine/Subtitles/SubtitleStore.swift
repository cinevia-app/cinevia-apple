import Foundation

/// Ein Text-Untertitel mit absoluter Zeit auf der Zeitachse des Mediums.
public struct SubtitleCue: Sendable, Equatable {
    public var start: Nanoseconds
    public var end: Nanoseconds
    public var text: String
}

public enum SubtitleText {
    /// Codecs, deren Inhalt als Text angezeigt wird
    public static func isText(_ codecID: String) -> Bool { codecID == "S_TEXT/UTF8" }
    /// Bild-Untertitel, die die Engine selbst dekodiert (PGS, VobSub)
    public static func isBitmap(_ codecID: String) -> Bool { codecID == "S_HDMV/PGS" || codecID == "S_VOBSUB" }

    /// Matroska S_TEXT/UTF8 (SRT): reiner Text, einfache Auszeichnung (<i>, <b>, <font …>) wird entfernt.
    /// Ohne BlockDuration gilt der Untertitel 5 s.
    public static func cue(from p: MediaPacket) -> SubtitleCue? {
        guard let raw = p.frames.first, let s = String(data: raw, encoding: .utf8) else { return nil }
        let text = clean(s)
        guard !text.isEmpty else { return nil }
        return SubtitleCue(start: p.timestamp, end: p.timestamp + (p.duration ?? 5_000_000_000), text: text)
    }

    static func clean(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "\r\n", with: "\n")
        out = out.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression) // ASS-Overrides in SRT
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Sammelt Untertitel waehrend des Lesens. Der Feeder liest ~2 s vor dem Takt, die Cues liegen also
/// rechtzeitig bereit. Text-Cues bleiben fuer die ganze Sitzung (klein; nach dem Zurueckspulen sofort da),
/// PGS-Bildsaetze nur in einem Fenster um die Lesestelle (Bitmaps sind gross).
public final class SubtitleStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cues: [UInt64: [SubtitleCue]] = [:]
    private var pgs: [UInt64: [PGSDisplaySet]] = [:]
    private var decoders: [UInt64: PGSDecoder] = [:]
    private var vobSub: [UInt64: VobSub.Setup] = [:]
    private var pgsErrors = 0
    private var pgsDecoded = 0

    /// PGS-Bildsaetze, die weiter als so viel hinter dem neuesten liegen, werden verworfen
    static let pgsWindow: Nanoseconds = 30_000_000_000

    public init() {}

    func add(_ p: MediaPacket, track: MediaTrack) {
        if SubtitleText.isText(track.codecID) {
            guard let cue = SubtitleText.cue(from: p) else { return }
            lock.withLock {
                var list = cues[track.number, default: []]
                if list.contains(where: { $0.start == cue.start && $0.text == cue.text }) { return }
                let i = list.firstIndex { $0.start > cue.start } ?? list.endIndex
                list.insert(cue, at: i)
                cues[track.number] = list
            }
        } else if SubtitleText.isBitmap(track.codecID) {
            lock.withLock {
                var sets: [PGSDisplaySet] = []
                if track.codecID == "S_VOBSUB" {
                    let setup = vobSub[track.number] ?? VobSub.setup(track.codecPrivate)
                    vobSub[track.number] = setup
                    for f in p.frames {
                        do { sets += try VobSub.decode(f, time: p.timestamp, setup: setup) } catch { pgsErrors += 1 }
                    }
                } else {
                    var dec = decoders[track.number, default: PGSDecoder()]
                    for f in p.frames {
                        do { sets += try dec.feed(f, time: p.timestamp) } catch { pgsErrors += 1 }
                    }
                    decoders[track.number] = dec
                }
                guard !sets.isEmpty else { return }
                pgsDecoded += sets.count
                var list = pgs[track.number, default: []]
                for s in sets where !list.contains(where: { $0.time == s.time }) {
                    let i = list.firstIndex { $0.time > s.time } ?? list.endIndex
                    list.insert(s, at: i)
                }
                if let newest = list.last?.time { list.removeAll { $0.time < newest - Self.pgsWindow } }
                pgs[track.number] = list
            }
        }
    }

    /// Nach dem Spulen: PGS-Zustand (Paletten, Objekte der Epoche) gilt nicht mehr.
    func resetDecoders() { lock.withLock { decoders = [:] } }

    public func reset() {
        lock.withLock { cues = [:]; pgs = [:]; decoders = [:]; pgsErrors = 0; pgsDecoded = 0 }
    }

    /// Alle zur Zeit sichtbaren Text-Cues einer Spur, zeilenweise verbunden.
    public func text(at time: Nanoseconds, track: UInt64) -> String? {
        lock.withLock {
            guard let list = cues[track] else { return nil }
            let active = list.prefix(while: { $0.start <= time }).filter { $0.end > time }.map(\.text)
            return active.isEmpty ? nil : active.joined(separator: "\n")
        }
    }

    /// Der zur Zeit gueltige PGS-Bildsatz (der letzte mit time <= t; ein leerer loescht).
    public func pgsDisplaySet(at time: Nanoseconds, track: UInt64) -> PGSDisplaySet? {
        lock.withLock { pgs[track]?.last { $0.time <= time } }
    }

    public struct Statistics: Sendable, Codable {
        public var textCues: Int
        public var pgsDecoded: Int
        public var pgsHeld: Int
        public var pgsErrors: Int
    }

    public var statistics: Statistics {
        lock.withLock {
            Statistics(textCues: cues.values.reduce(0) { $0 + $1.count }, pgsDecoded: pgsDecoded,
                       pgsHeld: pgs.values.reduce(0) { $0 + $1.count }, pgsErrors: pgsErrors)
        }
    }
}
