import Foundation

/// Befund 3 (c730204, testmac): der Hauptthread stand je Neustart rund 10 s in `AVSampleBufferRenderSynchronizer setRate`
/// -> `FigAudioQueuePause` -> `AudioQueueGetCurrentTime` -> `dispatch_sync` auf die Queue der AudioQueue, die selbst in
/// `AudioQueueStart` auf einen IO-Zyklus des Ton-Geraets wartete (der nicht kam). Der Takt-steht-Waechter setzte nach 5 s
/// neu auf, das naechste `setRate` hing wieder: Haenger-Schleife mit blockiertem Hauptthread.
///
/// Alles, was die AudioQueue erreichen kann (Rate setzen, Renderer leeren, Renderer tauschen), laeuft deshalb hier auf
/// einer eigenen seriellen Queue. Die Engine wartet mit `await` und einer Zeitgrenze: der Hauptthread blockiert nie,
/// und ein haengender Aufruf ist als solcher sichtbar (`haengt`), statt dass der Waechter ihn wiederholt.
final class TaktSteuerung: @unchecked Sendable {
    /// Nach dieser Zeit gilt ein Aufruf als haengend; `ausfuehren` kehrt dann zurueck (der Aufruf laeuft weiter).
    /// Im Fluss dauert `setRate` unter 1 ms, ein Leeren wenige ms; 1 s ist weit davon und kuerzer als der Waechter (5 s).
    static let grenzeS = (ProcessInfo.processInfo.environment["ENGINE_TAKT_GRENZE_MS"].flatMap(Double.init) ?? 1000) / 1000

    struct Stand: Sendable, Equatable {
        /// Laeuft gerade ein Aufruf und seit wann (Sekunden)
        var laeuft: String?
        var laeuftSeitS: Double?
        /// Aufrufe, auf die `ausfuehren` nicht bis zur Grenze warten konnte, mit dem letzten haengenden
        var ueberfaellig = 0
        var letzterUeberfaellig: String?
        var dauerMsMax = 0.0
        var aufrufe = 0
    }

    private let queue = DispatchQueue(label: "filmhort.takt", qos: .userInteractive)
    private let lock = NSLock()
    private var laeuft: (name: String, seit: Date)?
    private var _stand = Stand()

    var stand: Stand {
        lock.withLock {
            var s = _stand
            s.laeuft = laeuft?.name
            s.laeuftSeitS = laeuft.map { (Date().timeIntervalSince($0.seit) * 10).rounded() / 10 }
            return s
        }
    }

    /// Haengt gerade ein Aufruf (laenger als die Grenze)?
    var haengt: Bool {
        lock.withLock { laeuft.map { Date().timeIntervalSince($0.seit) >= Self.grenzeS } ?? false }
    }

    /// Ohne Warten: fuer Aufrufer, die nicht `async` sind (Spielen, Pause). Reihenfolge wie `ausfuehren`.
    func einreihen(_ name: String, _ op: @escaping @Sendable () -> Void, danach: (@Sendable () -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.laeuft = (name, Date()); self._stand.aufrufe += 1 }
            let t = Date()
            op()
            let ms = Date().timeIntervalSince(t) * 1000
            self.lock.withLock { self.laeuft = nil; self._stand.dauerMsMax = max(self._stand.dauerMsMax, (ms * 10).rounded() / 10) }
            danach?()
        }
    }

    /// `op` auf der Takt-Queue; true, wenn er innerhalb von `grenze` fertig war. Sonst false: er (oder ein Aufruf vor
    /// ihm) haengt und laeuft weiter, folgende Aufrufe warten hinter ihm in derselben Reihenfolge.
    func ausfuehren(_ name: String, grenze: Double = TaktSteuerung.grenzeS, _ op: @escaping @Sendable () -> Void) async -> Bool {
        let e = Einmal()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            e.setze(c)
            einreihen(name, op, danach: { e.fertig(true) })
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + grenze) { [weak self] in
                guard e.fertig(false) else { return }
                guard let self else { return }
                self.lock.withLock {
                    self._stand.ueberfaellig += 1
                    self._stand.letzterUeberfaellig = self.laeuft?.name ?? name
                }
            }
        }
    }

    /// `op` mit Zeitgrenze: true, wenn er rechtzeitig fertig war; sonst laeuft er unbeobachtet weiter
    static func mitGrenze(_ grenze: Double, _ op: @escaping @Sendable () async -> Void) async -> Bool {
        let e = Einmal()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            e.setze(c)
            Task.detached { await op(); e.fertig(true) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + grenze) { e.fertig(false) }
        }
    }

    /// `op` auf `queue` mit Zeitgrenze, ohne Umweg ueber den kooperativen Thread-Pool: true, wenn er rechtzeitig fertig
    /// war. `mitGrenze` startet `op` in einem Task und braucht dafuer einen freien Thread des Pools; ist der belegt
    /// (Engine-Suite parallel unter Last: Ton-Geraet nach 5,4 s "antwortet nicht"), beginnt die Arbeit zu spaet
    static func aufQueue(_ queue: DispatchQueue, grenze: Double, _ op: @escaping @Sendable () -> Void) async -> Bool {
        let e = Einmal()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            e.setze(c)
            queue.async { op(); e.fertig(true) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + grenze) { e.fertig(false) }
        }
    }

    /// Eine Fortsetzung genau einmal
    private final class Einmal: @unchecked Sendable {
        private let lock = NSLock()
        private var c: CheckedContinuation<Bool, Never>?
        func setze(_ c: CheckedContinuation<Bool, Never>) { lock.withLock { self.c = c } }
        /// true, wenn diese Meldung die Fortsetzung ausgeloest hat
        @discardableResult func fertig(_ ok: Bool) -> Bool {
            guard let f = lock.withLock({ () -> CheckedContinuation<Bool, Never>? in defer { c = nil }; return c }) else { return false }
            f.resume(returning: ok)
            return true
        }
    }
}

/// Stufen des Takt-steht-Waechters (Befund 3): nicht alle 5 s dieselbe Blockade wiederholen. Erster Haenger: an der
/// Stelle 1 s weiter neu aufsetzen (wie bisher). Zweiter innerhalb von `fensterS`: Glaettung aus und Ton-Weg neu
/// (neuer Audio-Renderer). Dritter: ohne Ton weiter (Bild auf der Uhr des Synchronizers), mit Meldung.
enum HaengerStufe: String, Sendable, Equatable {
    case neuAufsetzen = "neu_aufsetzen"
    case glaettungAusTonNeu = "glaettung_aus_ton_neu"
    case ohneTon = "ohne_ton"

    static let fensterS = 60.0

    /// Stufe fuer einen Haenger zur Zeit `jetzt`, nach den frueheren Haengern `frueher` (Zeitpunkte in Sekunden)
    static func fuer(jetzt: Double, frueher: [Double]) -> HaengerStufe {
        let inFenster = frueher.filter { jetzt - $0 < fensterS }.count
        switch inFenster {
        case 0: return .neuAufsetzen
        case 1: return .glaettungAusTonNeu
        default: return .ohneTon
        }
    }
}
