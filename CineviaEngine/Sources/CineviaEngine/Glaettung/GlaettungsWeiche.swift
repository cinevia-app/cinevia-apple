import CoreMedia
import Foundation

/// Weiche zwischen zwei Wandlern: wechselt den Modus der Glaettung waehrend der Wiedergabe ohne Neustart (Befund des
/// Owners mit 68af257: hoheQualitaet am Mac mit 84 % des Zeitbudgets, ein Schub reichte zum Abschalten; "beim Schub
/// zuerst auf niedrigeLatenz statt auf aus").
///
/// Ablauf: `vorbereiten(neu)` haengt einen fertig eingerichteten Wandler an. Ab dem naechsten Schluesselbild bekommt er
/// jedes komprimierte Bild zusaetzlich (sein Decoder braucht einen sauberen Anfang). Sobald er das erste Ausgabebild hat
/// (PTS = Schwelle), bekommt der alte nichts mehr (`finish`), gibt noch alles vor der Schwelle aus, und die Weiche
/// schaltet um. Was der alte schon an den Renderer gegeben hat, ueberspringt der neue (PTS bleibt aufsteigend).
/// Ein Spulen verwirft die Weiche mit dem Feeder; die Engine richtet dann gleich den neuen Modus ein.
public final class GlaettungsWeiche: ZweiterVideoweg, @unchecked Sendable {
    private let lock = NSLock()
    private var _aktiv: BildratenWandler
    private var kommend: BildratenWandler?
    private var kommendGestartet = false
    private var schwelle: CMTime?
    private var letzteAusgabe: CMTime = .invalid
    private var eingangEnde = false
    private var _onOutput: (@Sendable () -> Void)?
    /// Nach dem Umschalten (auf der Warteschlange des Feeders): der neue Wandler ist jetzt aktiv
    public var onWechsel: (@Sendable (BildratenWandler) -> Void)?
    /// Bilder des neuen Wandlers, die der alte schon gezeigt hatte (uebersprungen), und des alten nach der Schwelle
    public private(set) var verworfenBeimWechsel = 0

    public init(_ w: BildratenWandler) { _aktiv = w }

    public var aktiv: BildratenWandler { lock.withLock { _aktiv } }
    /// Laeuft ein Wechsel (vorbereitet, noch nicht umgeschaltet)?
    public var wechselLaeuft: Bool { lock.withLock { kommend != nil } }

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set {
            let (a, k) = lock.withLock { () -> (BildratenWandler, BildratenWandler?) in _onOutput = newValue; return (_aktiv, kommend) }
            a.onOutput = newValue
            k?.onOutput = newValue
        }
    }

    /// Haengt den neuen Wandler an (Takt gesetzt, Ruhe aus). Ein schon vorbereiteter wird ersetzt.
    public func vorbereiten(_ neu: BildratenWandler) {
        let alt = lock.withLock { () -> BildratenWandler? in
            guard !eingangEnde else { return neu }
            let a = kommend
            kommend = neu; kommendGestartet = false; schwelle = nil
            return a
        }
        neu.onOutput = onOutput
        alt?.invalidate()
    }

    /// Wechsel aufgeben (der vorbereitete Wandler wird freigegeben)
    public func abbrechen() {
        let k = lock.withLock { () -> BildratenWandler? in
            guard schwelle == nil else { return nil }
            let k = kommend; kommend = nil; return k
        }
        k?.invalidate()
    }

    public var isReadyForMoreMediaData: Bool {
        pruefeSchwelle()
        let (a, k, gestartet, s) = lock.withLock { (_aktiv, kommend, kommendGestartet, schwelle) }
        guard let k, gestartet else { return a.isReadyForMoreMediaData }
        if s != nil { return k.isReadyForMoreMediaData }
        return a.isReadyForMoreMediaData && k.isReadyForMoreMediaData
    }

    public var isDrained: Bool {
        let (a, k) = lock.withLock { (_aktiv, kommend) }
        return a.isDrained && (k?.isDrained ?? true)
    }

    public var naechstePTS: CMTime? {
        let (a, s) = lock.withLock { (_aktiv, schwelle) }
        return s == nil ? a.naechstePTS : nil
    }

    public var vorlaufS: Double { lock.withLock { _aktiv }.vorlaufS }

    public func submit(_ sb: CMSampleBuffer) {
        let (a, k, s) = lock.withLock { () -> (BildratenWandler, BildratenWandler?, CMTime?) in
            if let _ = kommend, !kommendGestartet, Self.istSchluesselbild(sb) { kommendGestartet = true }
            return (_aktiv, kommendGestartet ? kommend : nil, schwelle)
        }
        if s == nil { a.submit(sb) }
        k?.submit(sb)
        pruefeSchwelle()
    }

    public func finish() {
        let (a, k, s, gestartet) = lock.withLock { () -> (BildratenWandler, BildratenWandler?, CMTime?, Bool) in
            eingangEnde = true
            return (_aktiv, kommend, schwelle, kommendGestartet)
        }
        if s == nil { a.finish() }
        if let k {
            if gestartet { k.finish() } else { abbrechen() }
        }
    }

    public func dequeue() -> CMSampleBuffer? {
        pruefeSchwelle()
        while true {
            let (a, k, s) = lock.withLock { (_aktiv, kommend, schwelle) }
            guard let s, let k else {
                guard let sb = a.dequeue() else { return nil }
                return ausgabe(sb)
            }
            // Umschalten: der alte gibt noch aus, was vor der Schwelle liegt
            if let sb = a.dequeue() {
                if CMTimeCompare(sb.presentationTimeStamp, s) < 0 { return ausgabe(sb) }
                lock.withLock { verworfenBeimWechsel += 1 }
                continue
            }
            guard a.isDrained else { return nil }
            let wechsel = lock.withLock { () -> Bool in
                guard _aktiv === a else { return false }
                _aktiv = k; kommend = nil; schwelle = nil
                return true
            }
            if wechsel {
                a.onOutput = nil
                DispatchQueue.global(qos: .utility).async { a.invalidate() }
                onWechsel?(k)
            }
        }
    }

    /// Was der Renderer schon hat, nicht noch einmal (der neue Wandler beginnt am Schluesselbild, das kann vor dem
    /// letzten Bild des alten liegen)
    private func ausgabe(_ sb: CMSampleBuffer) -> CMSampleBuffer? {
        let ok = lock.withLock { () -> Bool in
            let t = sb.presentationTimeStamp
            if letzteAusgabe.isValid, CMTimeCompare(t, letzteAusgabe) <= 0 { verworfenBeimWechsel += 1; return false }
            letzteAusgabe = t
            return true
        }
        return ok ? sb : dequeue()
    }

    /// Hat der neue Wandler sein erstes Bild: Schwelle setzen, der alte bekommt nichts mehr
    private func pruefeSchwelle() {
        let alt = lock.withLock { () -> BildratenWandler? in
            guard schwelle == nil, let k = kommend, kommendGestartet, let p = k.naechstePTS else { return nil }
            schwelle = p
            return eingangEnde ? nil : _aktiv
        }
        alt?.finish()
    }

    static func istSchluesselbild(_ sb: CMSampleBuffer) -> Bool {
        guard let a = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?.first else { return true }
        if a[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true { return false }
        return a[kCMSampleAttachmentKey_NotSync] as? Bool != true
    }
}
