import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import Testing
import VideoToolbox
@testable import CineviaEngine

/// Speicher je Bereich (Auftrag Engine 22, Punkt 2): wo landen Bildpuffer, Pools und Decoder im Fussabdruck?
@Suite("Speicher je Bereich", .serialized)
struct SpeicherBereicheTests {
    @Test func messenLiefertBereiche() {
        Zeitmessung.beobachten()
        let s = SpeicherBereiche.messen()
        print("BEREICHE: " + s.zeile)
        #expect(s.footprintMB > 0)
        #expect(s.mb("malloc") > 0)
        #expect(s.messungMs < Zeitmessung.grenze(100, unterLast: 500), "\(s.messungMs) ms, \(Zeitmessung.lastText)")
    }

    /// Wo zaehlen IOSurface-Bildpuffer aus einem Pool, beschrieben wie vom Decoder?
    @Test func iosurfacePufferImFussabdruck() throws {
        let vorher = SpeicherBereiche.messen()
        var pool: CVPixelBufferPool?
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
                                    kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        let p = try #require(pool)
        var puffer: [CVPixelBuffer] = []
        for _ in 0..<10 {
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, p, &pb)
            let b = try #require(pb)
            CVPixelBufferLockBaseAddress(b, [])
            memset(CVPixelBufferGetBaseAddress(b), 0x3c, CVPixelBufferGetDataSize(b))
            CVPixelBufferUnlockBaseAddress(b, [])
            puffer.append(b)
        }
        let belegt = SpeicherBereiche.messen()
        puffer.removeAll()
        let frei = SpeicherBereiche.messen()
        CVPixelBufferPoolFlush(p, [.excessBuffers])
        let geleert = SpeicherBereiche.messen()
        func d(_ a: SpeicherBereiche, _ b: SpeicherBereiche) -> String {
            String(format: "footprint %+.1f, intern %+.1f, grafik %+.1f, medien %+.1f, iosurface %+.1f, ohne_tag %+.1f",
                   b.footprintMB - a.footprintMB, b.internMB - a.internMB, b.grafikMB - a.grafikMB, b.medienMB - a.medienMB,
                   b.mb("iosurface") - a.mb("iosurface"), b.mb("ohne_tag") - a.mb("ohne_tag"))
        }
        print("IOSURFACE 10x RGhA 1080p (158 MB) belegt: " + d(vorher, belegt))
        print("IOSURFACE zurueck im Pool: " + d(vorher, frei))
        print("IOSURFACE nach Flush: " + d(vorher, geleert))
        print("BEREICHE belegt: " + belegt.zeile)
        Messung.pruefen(belegt.footprintMB - vorher.footprintMB > 140,
                        String(format: "10 beschriebene RGhA-Puffer zaehlen im Fussabdruck: %+.1f MB (> 140)",
                               belegt.footprintMB - vorher.footprintMB))
    }

    /// Befund 556e014-4: zaehlt `purgeable` (Ledger purgeable nicht fluechtig) im Fussabdruck, und doppelt mit `intern`
    /// oder `grafik`? Je 128 MB belegen und beschreiben, dann fluechtig setzen; die Deltas zeigen, welches Konto waechst.
    @Test func purgeableImFussabdruck() throws {
        let mb128 = 128 * 1_048_576
        func d(_ a: SpeicherBereiche, _ b: SpeicherBereiche) -> String {
            String(format: "footprint %+.1f, intern %+.1f, purgeable %+.1f, grafik %+.1f, iosurface %+.1f, ioaccelerator %+.1f",
                   b.footprintMB - a.footprintMB, b.internMB - a.internMB, b.purgeableMB - a.purgeableMB, b.grafikMB - a.grafikMB,
                   b.mb("iosurface") - a.mb("iosurface"), b.mb("ioaccelerator") - a.mb("ioaccelerator"))
        }
        // 1. Purgeable vm_allocate (wie Metal-Heaps und CoreImage-Caches darunter)
        var a0 = SpeicherBereiche.messen()
        var adr: vm_address_t = 0
        #expect(vm_allocate(mach_task_self_, &adr, vm_size_t(mb128), VM_FLAGS_ANYWHERE | VM_FLAGS_PURGABLE) == KERN_SUCCESS)
        memset(UnsafeMutableRawPointer(bitPattern: adr), 0x5a, mb128)
        let a1 = SpeicherBereiche.messen()
        var zustand = VM_PURGABLE_VOLATILE
        vm_purgable_control(mach_task_self_, adr, VM_PURGABLE_SET_STATE, &zustand)
        let a2 = SpeicherBereiche.messen()
        print("PURGEABLE vm 128 MB beschrieben: " + d(a0, a1))
        print("PURGEABLE vm fluechtig gesetzt: " + d(a0, a2))
        vm_deallocate(mach_task_self_, adr, vm_size_t(mb128))
        let nichtFluechtig = a1.footprintMB - a0.footprintMB, fluechtig = a2.footprintMB - a0.footprintMB
        // 2. IOSurface ohne Pool (wie Decoder- und Zielpuffer)
        a0 = SpeicherBereiche.messen()
        let w = 4096, h = mb128 / (4096 * 4)
        let f = try #require(IOSurfaceCreate([kIOSurfaceWidth: w, kIOSurfaceHeight: h, kIOSurfaceBytesPerElement: 4,
                                              kIOSurfacePixelFormat: kCVPixelFormatType_32BGRA] as CFDictionary))
        IOSurfaceLock(f, [], nil)
        memset(IOSurfaceGetBaseAddress(f), 0x5a, IOSurfaceGetAllocSize(f))
        IOSurfaceUnlock(f, [], nil)
        let s1 = SpeicherBereiche.messen()
        var alt: UInt32 = 0
        IOSurfaceSetPurgeable(f, 1, &alt)   // kIOSurfacePurgeableVolatile
        let s2 = SpeicherBereiche.messen()
        print("PURGEABLE IOSurface 128 MB beschrieben: " + d(a0, s1))
        print("PURGEABLE IOSurface fluechtig gesetzt: " + d(a0, s2))
        withExtendedLifetime(f) {}
        print("PURGEABLE Bilanz: footprint - intern - purgeable - grafik - medien - neural - komprimiert = "
              + String(format: "%.1f MB", s1.footprintMB - s1.internMB - s1.purgeableMB - s1.grafikMB - s1.medienMB - s1.neuralMB - s1.komprimiertMB))
        Messung.pruefen(nichtFluechtig > 100, String(format: "nicht fluechtiger purgeable Speicher zaehlt im Fussabdruck: %+.1f MB (> 100)", nichtFluechtig))
        Messung.pruefen(fluechtig < 20, String(format: "fluechtig gesetzt zaehlt er nicht mehr: %+.1f MB (< 20)", fluechtig))
    }

    /// Der Weg der Glaettung bei 1080p ohne Prozessor (VM): Decoder 420v, kompakter Eingang, Zielpool, kompakte Ausgabe.
    /// Je Stufe Fussabdruck, Bereiche und Pools; zeigt, was nach dem Fluss in den Pools liegen bleibt.
    @Test func wegDerGlaettung1080p() async throws {
        let bilder = try HaengerTests.h264(anzahl: 144, w: 1920, h: 1080)
        let attrappe = HaengerTests.Attrappe(haengeBeim: nil)
        // Quellbilder des Kodierers erst freigeben lassen, sonst sinkt der Fussabdruck waehrend der Messung
        try await Task.sleep(for: .milliseconds(1500))
        var stufen: [(String, SpeicherBereiche, BildratenWandler.Speicher?)] = []
        stufen.append(("vorher", SpeicherBereiche.messen(), nil))
        var w: BildratenWandler? = try HaengerTests.wandler(bilder, attrappe)
        stufen.append(("eingerichtet", SpeicherBereiche.messen(), w!.statistik.speicher))
        // Wie der Renderer: die letzten 24 Ausgabebilder bleiben gehalten, aeltere gehen zurueck
        var ausgabe: [CMSampleBuffer] = []
        for teil in stride(from: 0, to: bilder.count, by: 24) {
            try await HaengerTests.fahre(w!, bilder[teil..<min(teil + 24, bilder.count)], ausgabe: &ausgabe)
            if ausgabe.count > 24 { ausgabe.removeFirst(ausgabe.count - 24) }
        }
        stufen.append(("im_fluss", SpeicherBereiche.messen(), w!.statistik.speicher))
        try await HaengerTests.abschliessen(w!, ausgabe: &ausgabe)
        ausgabe.removeAll()
        stufen.append(("abgeholt", SpeicherBereiche.messen(), w!.statistik.speicher))
        try await Task.sleep(for: .milliseconds(2000))
        stufen.append(("leerlauf_2_s", SpeicherBereiche.messen(), w!.statistik.speicher))
        let decoderPool = w!.statistik.decoderPoolLeeren
        print("WEG geleert: \(w!.statistik.poolsGeleert) (\(w!.statistik.poolsGeleertGrund ?? "-")), Decoder-Pool: \(decoderPool ?? "-")")
        w!.ruhe = true
        try await Task.sleep(for: .milliseconds(100))
        stufen.append(("ruhe", SpeicherBereiche.messen(), w!.statistik.speicher))
        let ids = w!.poolZaehler.stand().flaechen
        w!.invalidate()
        weak var schwach = w
        w = nil
        try await Task.sleep(for: .milliseconds(700))
        stufen.append(("freigegeben", SpeicherBereiche.messen(), nil))
        print("WEG Wandler nach dem Freigeben noch da: \(schwach != nil)")
        func lebendig() -> [String: Int] {
            var je: [String: Int] = [:]
            for id in ids.keys { if let f = IOSurfaceLookup(id) { je[DecoderProbe.fourCC(IOSurfaceGetPixelFormat(f)), default: 0] += 1 } }
            return je
        }
        print("WEG Flaechen der Pools nach dem Freigeben noch lebendig: \(lebendig()) von \(ids.count)")
        try await Task.sleep(for: .milliseconds(3000))
        stufen.append(("nach_3_s", SpeicherBereiche.messen(), nil))
        print("WEG nach 3 s noch lebendig: \(lebendig())")
        let basis = stufen[0].1
        for (name, b, sp) in stufen {
            var t = String(format: "WEG %-12@ footprint %+7.1f  iosurface %+7.1f  purgeable %+7.1f  malloc %+6.1f  grafik %+6.1f  medien %+6.1f",
                           name, b.footprintMB - basis.footprintMB, b.mb("iosurface") - basis.mb("iosurface"),
                           b.purgeableMB - basis.purgeableMB, b.mb("malloc") - basis.mb("malloc"), b.grafikMB - basis.grafikMB,
                           b.medienMB - basis.medienMB)
            if let sp {
                t += String(format: "  halter %.1f, mit_pools %.1f, rest_ohne_pools %.1f; ", sp.eindeutigMB, sp.mitPoolsMB, sp.restOhnePoolsMB)
                t += sp.pools.map { "\($0.name) \($0.anzahl)/\($0.mb) (frei \($0.frei)/\($0.freiMB), neu \($0.neu))" }.joined(separator: ", ")
            }
            print(t)
        }
        let fluss = stufen[2].1, frei = stufen[7].1
        Messung.pruefen(fluss.footprintMB - basis.footprintMB > 20,
                        String(format: "der Weg haelt Bildpuffer: %+.1f MB (> 20)", fluss.footprintMB - basis.footprintMB))
        // Der Kernel gibt freigegebene Flaechen verzoegert frei (im VM nach dem Freigeben noch 350 MB, nach 3 s 3,5 MB)
        Messung.pruefen(frei.footprintMB - basis.footprintMB < 40,
                        String(format: "3 s nach invalidate bleibt wenig: %+.1f MB (< 40)", frei.footprintMB - basis.footprintMB))
        // Leerlauf (1,5 s ohne Zugriff): freie Puffer abgegeben, nur die gehaltenen bleiben
        let leer = try #require(stufen[3].2), still = try #require(stufen[4].2)
        let freiVorher = leer.pools.reduce(0.0) { $0 + $1.freiMB }, freiNachher = still.pools.reduce(0.0) { $0 + $1.freiMB }
        print(String(format: "WEG frei in den Pools: abgeholt %.1f MB, nach dem Leerlauf %.1f MB", freiVorher, freiNachher))
        // Eigene Pools (Eingang, kompakt, Ziel) immer leer. Den Decoder-Pool erreicht `poolsLeeren` nur, wenn die Sitzung
        // den Pool nennt, aus dem sie ausgibt (Hardware-Decoder). Im VM (Software-Decoder, kein AppleM2ScalerParavirtDriver)
        // nennt sie einen Nebenpool ohne IOSurface; die 34 freien Ausgabeflaechen (rund 100 MB) haelt der Decoder intern,
        // bis die Sitzung endet (nach invalidate 0 lebendig, Fussabdruck +1 MB). Auftrag Engine 28, Punkt 5; docs/offen.md 1f.
        // Gruen war der Test zuletzt nur in ganzen Laeufen (pruefung-25: Decoder nach dem Leerlauf 2 Flaechen); einzeln
        // ist er seit Sitzung 27 rot, auch auf dem Stand, mit dem er kam (7bec7c8).
        let eigene = still.pools.filter { $0.name != "decoder" }.reduce(0.0) { $0 + $1.freiMB }
        let decoderFrei = still.pools.first { $0.name == "decoder" }?.freiMB ?? 0
        #expect(eigene < 40, "nach dem Leerlauf liegen noch \(eigene) MB frei in Eingang, kompakt und Ziel")
        if decoderPool?.hasSuffix("der Decoder haelt sie") == true {
            // Hardware-Decoder (Befund 11, Apple TV): der Flush erreicht den Pool, der Decoder haelt seine Flaechen trotzdem
            print("WEG Decoder-Pool \(decoderPool ?? "-"): \(decoderFrei) MB frei bis zum Ende der Sitzung")
        } else if decoderPool?.hasPrefix("geleert") == true {
            #expect(decoderFrei < 40, "Decoder-Pool geleert, aber noch \(decoderFrei) MB frei")
        } else {
            #expect(decoderPool?.hasPrefix("nicht erreichbar") == true, "Decoder-Pool: \(decoderPool ?? "-")")
            print("WEG Decoder-Pool \(decoderPool ?? "-"): \(decoderFrei) MB frei bis zum Ende der Sitzung")
        }
        #expect(still.mitPoolsMB < leer.mitPoolsMB - 100)
    }

    /// Haelt eine VTPixelTransferSession die Flaechen ihrer Ziele fest, nachdem der Pool sie abgegeben hat?
    @Test func transferSessionHaeltZiele() throws {
        func pool(_ f: OSType) throws -> CVPixelBufferPool {
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey as String: f, kCVPixelBufferWidthKey as String: 1920,
                                               kCVPixelBufferHeightKey as String: 1080,
                                               kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
                                               kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary, &p)
            return try #require(p)
        }
        let quelle = try pool(kCVPixelFormatType_64RGBAHalf)
        var ziel: CVPixelBufferPool! = try pool(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        var ts: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &ts)
        var t: VTPixelTransferSession! = try #require(ts)
        ts = nil
        var ids: [UInt32] = []
        var gehalten: [CVPixelBuffer] = []
        for _ in 0..<20 { try autoreleasepool {
            var q: CVPixelBuffer?, z: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, quelle, &q)
            CVPixelBufferPoolCreatePixelBuffer(nil, ziel, &z)
            let qq = try #require(q), zz = try #require(z)
            #expect(VTPixelTransferSessionTransferImage(t, from: qq, to: zz) == noErr)
            ids.append(IOSurfaceGetID(CVPixelBufferGetIOSurface(zz)!.takeUnretainedValue()))
            gehalten.append(zz)
        } }
        gehalten.removeAll()
        CVPixelBufferPoolFlush(ziel, [.excessBuffers])
        let sofort = ids.filter { IOSurfaceLookup($0) != nil }.count
        Thread.sleep(forTimeInterval: 0.5)
        let nachFlush = ids.filter { IOSurfaceLookup($0) != nil }.count
        VTPixelTransferSessionInvalidate(t)
        Thread.sleep(forTimeInterval: 0.5)
        let nachInvalidate = ids.filter { IOSurfaceLookup($0) != nil }.count
        var x: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, ziel, &x); x = nil
        CVPixelBufferPoolFlush(ziel, [.excessBuffers])
        let nachAnlage = ids.filter { IOSurfaceLookup($0) != nil }.count
        ziel = nil
        Thread.sleep(forTimeInterval: 0.5)
        let ohnePool = ids.filter { IOSurfaceLookup($0) != nil }.count
        t = nil
        Thread.sleep(forTimeInterval: 0.5)
        let ohneSession = ids.filter { IOSurfaceLookup($0) != nil }.count
        print("TRANSFER: nach Anlage und Flush \(nachAnlage), ohne Pool \(ohnePool), Session freigegeben \(ohneSession)")
        // Befund im VM: 20, 20, 0 (erst das Freigeben der Sitzung gibt die Flaechen ab; deshalb `poolLeeren` mit neuer Sitzung)
        Messung.pruefen(ohneSession == 0, "Flaechen nach dem Freigeben der Sitzung noch lebendig: \(ohneSession) (erwartet 0)")
        // Gegenprobe ohne Transfer: dieselben Pool-Puffer nur angelegt und beschrieben
        let ohne = try pool(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        var ids2: [UInt32] = []
        for _ in 0..<20 {
            var z: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, ohne, &z)
            let zz = try #require(z)
            CVPixelBufferLockBaseAddress(zz, []); memset(CVPixelBufferGetBaseAddressOfPlane(zz, 0), 7, 1000); CVPixelBufferUnlockBaseAddress(zz, [])
            ids2.append(IOSurfaceGetID(CVPixelBufferGetIOSurface(zz)!.takeUnretainedValue()))
        }
        CVPixelBufferPoolFlush(ohne, [.excessBuffers])
        Thread.sleep(forTimeInterval: 0.5)
        print("TRANSFER Gegenprobe ohne Transfer: \(Set(ids2).count) Flaechen, nach Flush \(ids2.filter { IOSurfaceLookup($0) != nil }.count) lebendig")
        print("TRANSFER: 20 Ziele, nach Flush sofort \(sofort), nach 0,5 s \(nachFlush) lebendig, nach invalidate der Session \(nachInvalidate)")
    }

    /// Waechst der Cache der Sitzung im Fluss, wenn der Pool alte Puffer altern laesst und neue anlegt?
    @Test func transferSessionImFlussMitAltern() throws {
        func pool(_ f: OSType, alter: Double? = nil) throws -> CVPixelBufferPool {
            var p: CVPixelBufferPool?
            let pa: [String: Any] = alter.map { [kCVPixelBufferPoolMaximumBufferAgeKey as String: $0] } ?? [:]
            CVPixelBufferPoolCreate(nil, pa as CFDictionary, [kCVPixelBufferPixelFormatTypeKey as String: f, kCVPixelBufferWidthKey as String: 1920,
                                               kCVPixelBufferHeightKey as String: 1080,
                                               kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
                                               kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary, &p)
            return try #require(p)
        }
        let quelle = try pool(kCVPixelFormatType_64RGBAHalf), ziel = try pool(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, alter: 0.1)
        var ts: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &ts)
        let t = try #require(ts)
        var q: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, quelle, &q)
        let qq = try #require(q)
        var ids = Set<UInt32>()
        for _ in 0..<20 {
            var gehalten: [CVPixelBuffer] = []
            for _ in 0..<3 {
                var z: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, ziel, &z)
                let zz = try #require(z)
                #expect(VTPixelTransferSessionTransferImage(t, from: qq, to: zz) == noErr)
                ids.insert(IOSurfaceGetID(CVPixelBufferGetIOSurface(zz)!.takeUnretainedValue()))
                gehalten.append(zz)
            }
            gehalten.removeAll()
            Thread.sleep(forTimeInterval: 0.3)   // laenger als das Hoechstalter: der Pool gibt sie beim naechsten Anlegen ab
        }
        let lebendig = ids.filter { IOSurfaceLookup($0) != nil }.count
        print("TRANSFER-FLUSS: \(ids.count) Flaechen angelegt (Pool braucht 3), davon lebendig \(lebendig)")
        // Im VM: 6 von 6, auch ueber 20 Runden; der Cache waechst im Fluss nicht ohne Grenze. Eine Messung wie die
        // Fussabdruecke (`Messung.pruefen`, in der CI protokolliert): unter fremder Last (Release-Bau daneben) waren mehr
        // Flaechen am Leben, das Altern des Pools haengt an der Uhr
        Messung.pruefen(lebendig <= 8, "\(lebendig) von \(ids.count) Flaechen lebendig (<= 8), \(Zeitmessung.lastText)")
        withExtendedLifetime(t) {}
    }
}
