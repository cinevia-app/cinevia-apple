import Darwin
import Foundation

/// Speicher des Prozesses je Bereich (Auftrag Engine 22, Punkt 2): was ausserhalb der gezaehlten Halter und Pools liegt
/// (Befund f657137: Rest rund 600 MB, ohne Glaettung 219 MB), aus dem Prozess selbst gelesen statt geraten.
///
/// Zwei Quellen, beide ohne Instruments:
/// - **Ledger** aus `task_vm_info`: `phys_footprint` (die Zahl der Aktivitaetsanzeige), davon anonymer Speicher
///   (`internal`), komprimiert, und die getaggten Konten, die der Kernel eigenen Grafik-, Medien- und Neural-Speichern
///   zuschreibt (`ledger_tag_*_footprint`). Dort landen IOSurfaces und Metal-Puffer, die der Prozess besitzt, auch wenn
///   sie nicht eingeblendet sind (Decoder-Pool, Zielpool, Prozessor intern).
/// - **Regionen** nach Tag (`mach_vm_region_recurse`): je Bereich (malloc, IOSurface, IOAccelerator/Metal, CoreMedia,
///   Bilder, Stack, ...) schmutzige und ausgelagerte Seiten (das, was als Fussabdruck zaehlt) und resident.
///
/// Die Summe der Regionen ist nicht gleich dem Fussabdruck: getaggter Besitz ohne Abbildung fehlt in den Regionen, und
/// eingeblendete IOSurfaces zaehlt der Kernel ueber ihr Konto, nicht als anonymen Speicher. Deshalb stehen beide da.
public struct SpeicherBereiche: Sendable, Codable, Equatable {
    public struct Bereich: Sendable, Codable, Equatable {
        public var name: String
        /// Schmutzige und ausgelagerte/komprimierte Seiten (MB): der Teil, der im Fussabdruck zaehlt
        public var mb: Double
        public var residentMB: Double
        public var regionen: Int
    }

    public var footprintMB = 0.0
    public var footprintSpitzeMB = 0.0
    /// Anonymer Speicher (malloc, Stacks, eingeblendete private Seiten) und komprimiert
    public var internMB = 0.0
    public var komprimiertMB = 0.0
    /// Getaggter Besitz (IOSurface/Metal, Medien, Neural Engine), mit dem komprimierten Anteil
    public var grafikMB = 0.0
    public var medienMB = 0.0
    public var neuralMB = 0.0
    /// Nicht fluechtiger purgeable Speicher (Metal-Heaps, CoreImage-Caches, IOSurfaces): zaehlt im Fussabdruck, ist aber
    /// kein eigener Block obendrauf. Was der Prozess eingeblendet hat, steht zugleich in `intern` (bei Grafik-Tag in
    /// `grafik`); nur besessener, nicht eingeblendeter Speicher kommt allein hier dazu. Deshalb ist intern + grafik +
    /// purgeable groesser als der Fussabdruck (`SpeicherBereicheTests.purgeableImFussabdruck`, Befund 556e014-4).
    public var purgeableMB = 0.0
    /// Fluechtig gesetzter purgeable Speicher: zaehlt nicht im Fussabdruck (der Kernel darf ihn verwerfen)
    public var purgeableFluechtigMB = 0.0
    /// Regionen nach Tag, groesster zuerst
    public var bereiche: [Bereich] = []
    /// Dauer der Messung (Regionen durchlaufen), ms
    public var messungMs = 0.0

    /// Bereich eines Tags (`VM_MEMORY_*` aus mach/vm_statistics.h)
    static func bereich(tag: UInt32) -> String {
        switch Int32(tag) {
        case 0: return "ohne_tag"
        case VM_MEMORY_MALLOC, VM_MEMORY_MALLOC_SMALL, VM_MEMORY_MALLOC_LARGE, VM_MEMORY_MALLOC_HUGE, VM_MEMORY_REALLOC,
             VM_MEMORY_MALLOC_TINY, VM_MEMORY_MALLOC_LARGE_REUSABLE, VM_MEMORY_MALLOC_LARGE_REUSED, VM_MEMORY_MALLOC_NANO,
             VM_MEMORY_MALLOC_MEDIUM, VM_MEMORY_MALLOC_PROB_GUARD:
            return "malloc"
        case VM_MEMORY_IOSURFACE: return "iosurface"
        case VM_MEMORY_IOACCELERATOR: return "ioaccelerator"
        case VM_MEMORY_IOKIT: return "iokit"
        case VM_MEMORY_VIDEOBITSTREAM, VM_MEMORY_CM_XPC, VM_MEMORY_CM_RPC, VM_MEMORY_CM_MEMORYPOOL, VM_MEMORY_CM_READCACHE,
             VM_MEMORY_CM_CRABS, VM_MEMORY_CM_REGWARP, VM_MEMORY_CM_HLS:
            return "coremedia"
        case VM_MEMORY_AUDIO, VM_MEMORY_EAR_DECODER: return "audio"
        case VM_MEMORY_CGIMAGE, VM_MEMORY_COREIMAGE, VM_MEMORY_IMAGEIO, VM_MEMORY_COLORSYNC: return "bilder"
        case VM_MEMORY_COREGRAPHICS, VM_MEMORY_COREGRAPHICS_DATA, VM_MEMORY_COREGRAPHICS_SHARED,
             VM_MEMORY_COREGRAPHICS_FRAMEBUFFERS, VM_MEMORY_COREGRAPHICS_BACKINGSTORES, VM_MEMORY_COREGRAPHICS_XALLOC,
             VM_MEMORY_LAYERKIT, VM_MEMORY_COREUI, VM_MEMORY_COREUIFILE, VM_MEMORY_COREUI_CACHED_IMAGE_DATA, VM_MEMORY_APPKIT,
             VM_MEMORY_ATS:
            return "oberflaeche"
        case VM_MEMORY_NEURAL: return "neural"
        case VM_MEMORY_STACK, VM_MEMORY_GUARD: return "stack"
        case VM_MEMORY_DYLIB, VM_MEMORY_DYLD, VM_MEMORY_DYLD_MALLOC, VM_MEMORY_SWIFT_RUNTIME, VM_MEMORY_SWIFT_METADATA,
             VM_MEMORY_OBJC_DISPATCHERS, VM_MEMORY_OS_ALLOC_ONCE, VM_MEMORY_LIBDISPATCH, VM_MEMORY_FOUNDATION:
            return "laufzeit"
        case VM_MEMORY_ACCELERATE, VM_MEMORY_GLSL, VM_MEMORY_OPENCL: return "rechnen"
        default: return "sonst_\(tag)"
        }
    }

    /// Misst jetzt (Regionen durchlaufen: rund 1-5 ms bei einigen tausend Regionen; nicht unter einem heissen Lock rufen)
    public static func messen() -> SpeicherBereiche {
        let t0 = DispatchTime.now().uptimeNanoseconds
        var s = SpeicherBereiche()
        let mb = { (b: Double) in (b / 1_048_576 * 10).rounded() / 10 }
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
        }
        if r == KERN_SUCCESS {
            s.footprintMB = mb(Double(info.phys_footprint))
            s.footprintSpitzeMB = mb(Double(info.ledger_phys_footprint_peak))
            s.internMB = mb(Double(info.internal))
            s.komprimiertMB = mb(Double(info.compressed))
            s.grafikMB = mb(Double(info.ledger_tag_graphics_footprint + info.ledger_tag_graphics_footprint_compressed))
            s.medienMB = mb(Double(info.ledger_tag_media_footprint + info.ledger_tag_media_footprint_compressed))
            s.neuralMB = mb(Double(info.ledger_tag_neural_footprint + info.ledger_tag_neural_footprint_compressed))
            s.purgeableMB = mb(Double(info.ledger_purgeable_nonvolatile + info.ledger_purgeable_novolatile_compressed))
            s.purgeableFluechtigMB = mb(Double(info.ledger_purgeable_volatile + info.ledger_purgeable_volatile_compressed))
        }
        let seite = Double(getpagesize())
        struct Summe { var schmutzig = 0.0; var resident = 0.0; var regionen = 0 }
        var je: [String: Summe] = [:]
        // `vm_region_recurse_64` statt `mach_vm_region_recurse`: das zweite fehlt im iOS- und tvOS-SDK
        var adresse: vm_address_t = 0
        var tiefe: natural_t = 0   // bleibt 0: keine Untertabellen
        var schritte = 0
        while schritte < 100_000 {
            schritte += 1
            var groesse: vm_size_t = 0
            var ri = vm_region_submap_info_data_64_t()
            var c = mach_msg_type_number_t(MemoryLayout<vm_region_submap_info_data_64_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) {
                    vm_region_recurse_64(mach_task_self_, &adresse, &groesse, &tiefe, $0, &c)
                }
            }
            guard kr == KERN_SUCCESS else { break }
            // Untergeordnete Abbildungen (gemeinsamer Cache der Bibliotheken) nicht durchlaufen: tausende Regionen, kaum
            // eigene Seiten; ihr Anteil am Fussabdruck steht im Ledger `intern`
            if ri.is_submap != 0 { adresse += groesse; continue }
            // Geteilte Abbilder (gemeinsamer Cache der Bibliotheken, Dateien) zaehlen nur mit ihren eigenen Seiten
            let schmutzig: Double
            switch Int32(ri.share_mode) {
            case SM_PRIVATE, SM_COW, SM_PRIVATE_ALIASED, SM_LARGE_PAGE:
                schmutzig = Double(ri.pages_dirtied) + Double(ri.pages_swapped_out)
            default:
                schmutzig = ri.external_pager != 0 ? 0 : Double(ri.pages_dirtied) + Double(ri.pages_swapped_out)
            }
            let name = bereich(tag: ri.user_tag)
            je[name, default: Summe()].schmutzig += schmutzig * seite
            je[name, default: Summe()].resident += Double(ri.pages_resident) * seite
            je[name, default: Summe()].regionen += 1
            adresse += groesse
        }
        s.bereiche = je.map { Bereich(name: $0.key, mb: mb($0.value.schmutzig), residentMB: mb($0.value.resident), regionen: $0.value.regionen) }
            .filter { $0.mb >= 0.1 || $0.residentMB >= 1 }
            .sorted { $0.mb > $1.mb || ($0.mb == $1.mb && $0.name < $1.name) }
        s.messungMs = (Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6 * 100).rounded() / 100
        return s
    }

    private static let puffer = Puffer()
    private final class Puffer: @unchecked Sendable {
        let lock = NSLock()
        var zuletzt: (zeit: Double, wert: SpeicherBereiche)?
    }

    /// Wie `messen()`, aber hoechstens einmal je `abstandS` (Diagnose und HUD fragen oft)
    public static func messenGepuffert(abstandS: Double = 1) -> SpeicherBereiche {
        let jetzt = ProcessInfo.processInfo.systemUptime
        if let z = puffer.lock.withLock({ puffer.zuletzt }), jetzt - z.zeit < abstandS { return z.wert }
        let w = messen()
        puffer.lock.withLock { puffer.zuletzt = (jetzt, w) }
        return w
    }

    /// MB eines Bereichs (0, wenn es ihn nicht gibt)
    public func mb(_ name: String) -> Double { bereiche.first { $0.name == name }?.mb ?? 0 }

    /// Eine Zeile fuer Logs und engine-probe
    public var zeile: String {
        var t = String(format: "footprint %.1f MB (Spitze %.1f): intern %.1f, komprimiert %.1f, grafik %.1f, medien %.1f, neural %.1f, purgeable %.1f (fluechtig %.1f)",
                       footprintMB, footprintSpitzeMB, internMB, komprimiertMB, grafikMB, medienMB, neuralMB, purgeableMB,
                       purgeableFluechtigMB)
        t += "; Regionen: " + bereiche.prefix(10).map { String(format: "%@ %.1f", $0.name, $0.mb) }.joined(separator: ", ")
        return t + String(format: " (%.1f ms)", messungMs)
    }
}
