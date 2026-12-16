import CoreVideo
import Foundation
import IOSurface

/// Pools der Glaettung zaehlen (Befund f657137: Halter 95-110 MB, aber Rest 608 MB). Die Pools (Decoder, kompakter
/// Eingang, Zielpuffer, kompakte Ausgabe) geben keine Groesse heraus; ihre Puffer sind IOSurfaces. Jede Stelle, die einen
/// Puffer aus einem Pool bekommt, meldet ihn hier.
///
/// Gezaehlt werden die Flaechen, die **noch leben** (schwache Referenz auf die IOSurface), getrennt nach belegt (jemand
/// haelt den Puffer, `IOSurfaceIsInUse`) und frei (liegt im Pool). Bis Engine 22 zaehlte er die verschiedenen Flaechen der
/// letzten 10 s; legt ein Pool laufend neu an und gibt alte frei, kam so ein Vielfaches heraus (im VM Zielpool 1,3 GB bei
/// 697 MB Prozess), und `rest_ohne_pools_mb` wurde negativ.
final class PoolZaehler: @unchecked Sendable {
    private let lock = NSLock()
    private final class Eintrag {
        weak var flaeche: IOSurface?
        let bytes: Int
        let format: OSType
        init(_ s: IOSurface, bytes: Int, format: OSType) { flaeche = s; self.bytes = bytes; self.format = format }
    }
    private var pools: [String: [UInt32: Eintrag]] = [:]
    /// Je Pool: wie viele Flaechen insgesamt neu dazukamen (Neuanlagen; waechst er im Fluss, legt der Pool laufend an)
    private var neu: [String: Int] = [:]
    private var seitAufraeumen = 0

    func sieh(_ name: String, _ pb: CVPixelBuffer) {
        guard let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
        let id = IOSurfaceGetID(s)
        lock.withLock {
            if let e = pools[name]?[id], e.flaeche === s { return }
            pools[name, default: [:]][id] = Eintrag(s, bytes: IOSurfaceGetAllocSize(s), format: CVPixelBufferGetPixelFormatType(pb))
            neu[name, default: 0] += 1
            seitAufraeumen += 1
            if seitAufraeumen > 200 { aufraeumen(); seitAufraeumen = 0 }
        }
    }

    /// Unter lock: tote Flaechen vergessen
    private func aufraeumen() {
        for k in pools.keys { pools[k] = pools[k]?.filter { $0.value.flaeche != nil } }
    }

    struct Stand {
        var pools: [BildratenWandler.Speicher.Halter] = []
        /// IOSurface-ID -> Bytes aller lebenden Flaechen (fuer die Vereinigung mit den Haltern)
        var flaechen: [UInt32: Int] = [:]
    }

    func stand() -> Stand {
        lock.withLock {
            aufraeumen()
            var st = Stand()
            for (name, e) in pools.sorted(by: { $0.key < $1.key }) {
                var h = BildratenWandler.Speicher.Halter(name: name)
                var formate: [String: Int] = [:]
                var bytes = 0, freiBytes = 0
                for (id, x) in e {
                    guard let s = x.flaeche else { continue }
                    h.anzahl += 1; bytes += x.bytes
                    if !IOSurfaceIsInUse(s) { h.frei += 1; freiBytes += x.bytes }
                    formate[DecoderProbe.fourCC(x.format), default: 0] += 1
                    st.flaechen[id] = x.bytes
                }
                h.mb = (Double(bytes) / 1_048_576 * 10).rounded() / 10
                h.freiMB = (Double(freiBytes) / 1_048_576 * 10).rounded() / 10
                h.neu = neu[name] ?? 0
                h.formate = formate.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
                st.pools.append(h)
            }
            return st
        }
    }
}
