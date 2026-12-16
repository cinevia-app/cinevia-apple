import CoreMedia
import Foundation

/// Einrichten eines Wandlers im Hintergrund (beim Oeffnen, sobald das Format feststeht). Das Ergebnis ist ohne Warten
/// abfragbar (`ergebnis`), damit das Aufsetzen nicht auf das Einrichten warten muss (Auftrag Engine 28, Punkt 2: am
/// Apple TV 1,44 s fuer die erste 720x576-Quelle, weil der Prozessor sein Modell je Groesse neu uebersetzt).
final class WandlerVorbereitung: @unchecked Sendable {
    let modus: Glaettung
    let format: VideoFormat
    let beginn = ProcessInfo.processInfo.systemUptime
    private let lock = NSLock()
    private var _ergebnis: Result<BildratenWandler, Error>?
    private var _dauer: Double?
    private var aufgabe: Task<Void, Never>?

    init(modus: Glaettung, format: VideoFormat, einrichten: @escaping @Sendable () throws -> BildratenWandler) {
        self.modus = modus
        self.format = format
        aufgabe = Task.detached(priority: .userInitiated) { [self] in
            let r = Result { try einrichten() }
            let jetzt = ProcessInfo.processInfo.systemUptime
            lock.withLock { _ergebnis = r; _dauer = jetzt - beginn }
        }
    }

    /// nil, solange das Einrichten laeuft
    var ergebnis: Result<BildratenWandler, Error>? { lock.withLock { _ergebnis } }
    /// Dauer des Einrichtens selbst (ohne Warten davor), sobald fertig
    var dauer: Double? { lock.withLock { _dauer } }

    func passt(_ modus: Glaettung, _ vf: VideoFormat) -> Bool {
        self.modus == modus && CMFormatDescriptionEqual(format.formatDescription, otherFormatDescription: vf.formatDescription)
    }

    /// Auf das Ende warten (abbrechbar nur durch das Ende des Einrichtens selbst; kehrt dann sofort zurueck)
    func warten() async -> Result<BildratenWandler, Error> {
        await aufgabe?.value
        return ergebnis ?? .failure(GlaettungFehler.konfiguration("Einrichten ohne Ergebnis"))
    }

    /// Verwerfen: den Wandler nach dem Einrichten freigeben (wartet nicht)
    func verwerfen() {
        Task.detached(priority: .utility) { [self] in
            if case .success(let w) = await warten() { w.invalidate() }
        }
    }
}

/// Zweiter Videoweg, dessen Wandler noch eingerichtet wird: der Feeder liest und puffert schon (Netz, Demuxer, Ton),
/// Bilder nimmt der Weg erst, wenn `setze` den fertigen Weg (Weiche um den Wandler) einhaengt. Scheitert das Einrichten,
/// bleibt er leer (`gescheitert`); die Engine setzt dann ohne Glaettung neu auf.
public final class WandlerZusage: ZweiterVideoweg, @unchecked Sendable {
    private let lock = NSLock()
    private var ziel: (any ZweiterVideoweg)?
    private var _gescheitert = false
    private var eingangEnde = false
    private var _onOutput: (@Sendable () -> Void)?

    public init() {}

    /// Einrichten laeuft noch (weder eingehaengt noch gescheitert)
    public var ausstehend: Bool { lock.withLock { ziel == nil && !_gescheitert } }
    public var gescheitert: Bool { lock.withLock { _gescheitert } }
    public var wartetAufEinrichtung: Bool { ausstehend }

    /// Fertigen Weg einhaengen; der Feeder wird geweckt und schiebt die gepufferten Bilder nach
    public func setze(_ weg: any ZweiterVideoweg) {
        let (o, ende) = lock.withLock { () -> ((@Sendable () -> Void)?, Bool) in
            ziel = weg
            return (_onOutput, eingangEnde)
        }
        weg.onOutput = o
        if ende { weg.finish() }
        o?()
    }

    public func scheitern() {
        let o = lock.withLock { () -> (@Sendable () -> Void)? in _gescheitert = true; return _onOutput }
        o?()
    }

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set {
            let z = lock.withLock { () -> (any ZweiterVideoweg)? in _onOutput = newValue; return ziel }
            z?.onOutput = newValue
        }
    }

    private var aktuell: (any ZweiterVideoweg)? { lock.withLock { ziel } }

    public var isReadyForMoreMediaData: Bool { aktuell?.isReadyForMoreMediaData ?? false }

    public var isDrained: Bool {
        let (z, g) = lock.withLock { (ziel, _gescheitert) }
        return z?.isDrained ?? g
    }

    public func submit(_ sb: CMSampleBuffer) { aktuell?.submit(sb) }

    public func finish() {
        let z = lock.withLock { () -> (any ZweiterVideoweg)? in eingangEnde = true; return ziel }
        z?.finish()
    }

    public func dequeue() -> CMSampleBuffer? { aktuell?.dequeue() }

    public var naechstePTS: CMTime? { aktuell?.naechstePTS }

    public var vorlaufS: Double { aktuell?.vorlaufS ?? Feeder.wandlerVorlaufS }
}
