import CoreVideo
import Foundation
import IOSurface

/// Freie Puffer der eigenen Pools fluechtig (Auftrag Engine 24, Punkt 3; Hebel aus offen.md 1a (1)).
///
/// IOSurface-Puffer zaehlen voll im Fussabdruck, auch wenn sie frei im Pool liegen (Engine 22); auf testmac waren es in
/// Befund 556e014-4 61 MB in den vier Pools. Fluechtig gesetzt (`IOSurfaceSetPurgeable` volatile) zaehlen sie nicht mehr
/// (`SpeicherBereicheTests.purgeableImFussabdruck`: footprint +0,1 statt +128 MB) und der Kernel darf ihre Seiten unter
/// Speicherdruck wegnehmen.
///
/// - Nur die eigenen Pools (kompakter Eingang, Ziel, kompakte Ausgabe): ihre Puffer holt allein dieser Code heraus, darum
///   kann er sie dabei wieder fest setzen. Den Decoder-Pool fuellt VideoToolbox selbst (kein Haken beim Herausholen).
/// - **Herausholen und Fegen unter einem Lock:** frei heisst `IOSurfaceIsInUse` false; ein Puffer wird nur hier wieder
///   belegt, also kann zwischen Pruefung und Setzen niemand ihn herausholen. Ein fluechtiger Puffer ist nie in Gebrauch.
/// - **Vom Kernel geleert** (`kIOSurfacePurgeableEmpty` beim Festsetzen): der Kernel legt die Seiten beim naechsten
///   Schreiben neu an (Inhalt undefiniert). Alle drei Pools sind reine Ziele (Wandlung bzw. Prozessor beschreiben das ganze
///   Bild), also ist der Puffer damit neu angelegt; ein anderer Puffer aus dem Pool braechte nichts dazu. Gezaehlt in
///   `geleert`, die Kosten (Seitenfehler beim Schreiben) zeigen sich in der Wandlungs- bzw. Prozessorzeit.
/// - Gefegt wird beim Herausholen, hoechstens alle `fegenAbstandS` je Pool (Kosten: je freier Flaeche ein
///   `IOSurfaceIsInUse`, Zustandswechsel einmal je Weg in den Pool und zurueck), und von `fegenAlle` (Pause, Ruhe).
///
/// `GLAETTUNG_POOL_FLUECHTIG=0` schaltet aus (Vergleich, Vorgabe an; Begruendung in docs/offen.md 1b).
final class FluechtigePools: @unchecked Sendable {
    static var vorgabe: Bool { ProcessInfo.processInfo.environment["GLAETTUNG_POOL_FLUECHTIG"] != "0" }
    static let fegenAbstandS = 0.1
    /// Zustaende aus IOSurfaceTypes.h (die Makros kommen in Swift nicht an)
    static let fest: UInt32 = 0          // kIOSurfacePurgeableNonVolatile
    static let fluechtig: UInt32 = 1     // kIOSurfacePurgeableVolatile
    static let leer: UInt32 = 2          // kIOSurfacePurgeableEmpty
    static let unveraendert: UInt32 = 3  // kIOSurfacePurgeableKeepCurrent

    let an: Bool
    private let lock = NSLock()
    private final class Eintrag {
        weak var flaeche: IOSurface?
        let bytes: Int
        var fluechtig = false
        init(_ s: IOSurface) { flaeche = s; bytes = IOSurfaceGetAllocSize(s) }
    }
    private var pools: [String: [UInt32: Eintrag]] = [:]
    private var gefegt: [String: UInt64] = [:]

    struct Stand: Sendable, Codable, Equatable {
        /// Zustandswechsel: fluechtig gesetzt, beim Herausholen wieder fest, davon vom Kernel geleert
        var gesetzt = 0
        var fest = 0
        var geleert = 0
        /// Jetzt fluechtig je Pool (Anzahl, MB)
        var anzahl: [String: Int] = [:]
        var mb: [String: Double] = [:]
        var mbGesamt: Double { mb.values.reduce(0, +) }
    }
    private var zaehler = Stand()

    init(an: Bool = FluechtigePools.vorgabe) { self.an = an }

    /// Puffer aus einem eigenen Pool: fest setzen (war er fluechtig), dabei die freien des Pools fegen
    func holen(_ name: String, _ pool: CVPixelBufferPool) -> CVPixelBuffer? {
        lock.withLock {
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
            guard an, let pb, let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return pb }
            let id = IOSurfaceGetID(s)
            if let e = pools[name]?[id], e.flaeche === s {
                if e.fluechtig { fest(e, s) }
            } else {
                pools[name, default: [:]][id] = Eintrag(s)
            }
            let jetzt = DispatchTime.now().uptimeNanoseconds
            if jetzt &- (gefegt[name] ?? 0) >= UInt64(Self.fegenAbstandS * 1e9) {
                gefegt[name] = jetzt
                fegen(name)
            }
            return pb
        }
    }

    /// Alle Pools fegen (Pause, Ruhe, beim Lesen der Statistik)
    func fegenAlle() {
        guard an else { return }
        lock.withLock { for n in pools.keys { fegen(n) } }
    }

    /// Unter lock
    private func fest(_ e: Eintrag, _ s: IOSurface) {
        var alt: UInt32 = 0
        IOSurfaceSetPurgeable(s, Self.fest, &alt)
        e.fluechtig = false
        zaehler.fest += 1
        if alt == Self.leer { zaehler.geleert += 1 }
    }

    /// Unter lock: freie Flaechen fluechtig, tote vergessen
    private func fegen(_ name: String) {
        guard var p = pools[name] else { return }
        for (id, e) in p {
            guard let s = e.flaeche else { p[id] = nil; continue }
            if !e.fluechtig, !IOSurfaceIsInUse(s) {
                var alt: UInt32 = 0
                IOSurfaceSetPurgeable(s, Self.fluechtig, &alt)
                e.fluechtig = true
                zaehler.gesetzt += 1
            }
        }
        pools[name] = p
    }

    func stand() -> Stand {
        lock.withLock {
            var st = zaehler
            for (name, p) in pools {
                var n = 0, bytes = 0
                for e in p.values where e.fluechtig && e.flaeche != nil { n += 1; bytes += e.bytes }
                st.anzahl[name] = n
                st.mb[name] = (Double(bytes) / 1_048_576 * 10).rounded() / 10
            }
            return st
        }
    }

    /// Fuer Tests: den Zustand, den der Kernel nach Speicherdruck hinterlaesst, nachstellen geht nicht (kein Aufruf leert
    /// eine Flaeche gezielt); `zustand` liest ihn ohne Aenderung
    static func zustand(_ pb: CVPixelBuffer) -> UInt32? {
        guard let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return nil }
        var alt: UInt32 = 0
        IOSurfaceSetPurgeable(s, Self.unveraendert, &alt)
        return alt
    }
}
