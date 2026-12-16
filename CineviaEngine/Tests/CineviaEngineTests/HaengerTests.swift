import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import CineviaEngine

/// Befund f657137-2: ein Prozessor-Aufruf brauchte 6,6 s, der Hauptthread stand 16 s, der Takt stand, die Engine
/// startete im Abstand von 5 s neu (Haenger-Schleife). Ohne Frame-Prozessor (VM) nachgestellt: echte H.264-Bilder durch
/// Decoder, kompakten Eingang (420v -> RGhA), Pools und kompakte Ausgabe; statt VTFrameProcessor eine Attrappe, deren
/// Aufruf auf Wunsch haengt (blockierend, wie ein haengender `process` auf seiner Queue).
@Suite("Haengender Prozessor-Aufruf", .serialized)
struct HaengerTests {
    /// Zustand der Attrappe
    final class Attrappe: @unchecked Sendable {
        private let lock = NSLock()
        private var aufrufe = 0
        private var _haengt = false
        private var _haengtGewesen = false
        private var _losgelassen = false
        private var _haengeBeim: Int?
        var haengeBeim: Int? { get { lock.withLock { _haengeBeim } } set { lock.withLock { _haengeBeim = newValue } } }
        let haengtS: Double
        init(haengeBeim: Int?, haengtS: Double = 3) { _haengeBeim = haengeBeim; self.haengtS = haengtS }
        var haengt: Bool { lock.withLock { _haengt } }
        var haengtGewesen: Bool { lock.withLock { _haengtGewesen } }
        var anzahl: Int { lock.withLock { aufrufe } }
        /// Beendet den Haenger vor `haengtS`. Tests, die waehrend des Haengers mehrere Schritte pruefen, haengen lange und
        /// lassen selbst los: mit fester Dauer war der Haenger unter Last vorbei, bevor der Test ihn pruefte
        /// (pruefung-51, nachweis3/4: `nochHaengend`, `warte { attrappe.haengt }`)
        func loslassen() { lock.withLock { _losgelassen = true } }
        /// Haengt nur, wenn das gilt (ab `haengeBeim`, beim ersten Aufruf, fuer den es gilt)
        var bedingung: (@Sendable () -> Bool)?

        var prozessor: BildratenWandler.ProzessorAttrappe {
            { [self] a, b, ziele, fertig in
                #expect(CVPixelBufferGetPixelFormatType(a) == kCVPixelFormatType_64RGBAHalf, "kompakter Eingang: RGhA fuer den Prozessor")
                #expect(CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_64RGBAHalf)
                let n = lock.withLock { aufrufe += 1; return aufrufe }
                if let h = haengeBeim, n >= h, !haengtGewesen, bedingung?() ?? true {
                    lock.withLock { _haengt = true; _haengtGewesen = true }
                    let bis = Date().addingTimeInterval(haengtS)
                    while Date() < bis, !lock.withLock({ _losgelassen }) { Thread.sleep(forTimeInterval: 0.005) }
                    lock.withLock { _haengt = false }
                } else {
                    Thread.sleep(forTimeInterval: 0.005)
                }
                fertig(nil)
            }
        }
    }

    /// `anzahl` H.264-Bilder (640x360) mit 23,976 Bildern/s, Helligkeit wechselt je Bild (kein Schnitt: kleine Schritte)
    static func h264(anzahl: Int, w: Int = 640, h: Int = 360, bilddauer: CMTime = CMTime(value: 1001, timescale: 24000),
                     par: (h: Int, v: Int)? = nil) throws -> [CMSampleBuffer] {
        var session: VTCompressionSession?
        let st = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_H264,
                                            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                            outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        let s = try #require(session, "VTCompressionSessionCreate \(st)")
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 24 as CFNumber)
        if let par {
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_PixelAspectRatio, value: [
                kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: par.h,
                kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: par.v] as CFDictionary)
        }
        final class Sammler: @unchecked Sendable { var bilder: [CMSampleBuffer] = []; let lock = NSLock() }
        let sammler = Sammler()
        for i in 0..<anzahl {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
            let p = try #require(pb)
            CVPixelBufferLockBaseAddress(p, [])
            memset(CVPixelBufferGetBaseAddressOfPlane(p, 0), Int32(60 + (i % 40) * 2), CVPixelBufferGetBytesPerRowOfPlane(p, 0) * h)
            memset(CVPixelBufferGetBaseAddressOfPlane(p, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(p, 1) * h / 2)
            CVPixelBufferUnlockBaseAddress(p, [])
            let pts = CMTime(value: CMTimeValue(i) * bilddauer.value, timescale: bilddauer.timescale)
            VTCompressionSessionEncodeFrame(s, imageBuffer: p, presentationTimeStamp: pts, duration: bilddauer,
                                            frameProperties: nil, infoFlagsOut: nil) { status, _, sb in
                if status == noErr, let sb { sammler.lock.withLock { sammler.bilder.append(sb) } }
            }
        }
        VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(s)
        let bilder = sammler.lock.withLock { sammler.bilder }
        try #require(bilder.count == anzahl, "kodiert \(bilder.count) von \(anzahl)")
        return bilder
    }

    static func wandler(_ bilder: [CMSampleBuffer], _ attrappe: Attrappe) throws -> BildratenWandler {
        let fd = try #require(CMSampleBufferGetFormatDescription(bilder[0]))
        let format = VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_H264, configuration: nil, colourSource: .none,
                                 masteringSource: .none, lightLevelSource: .none,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 24000.0 / 1001)
        return try BildratenWandler(format: format, modus: .hoheQualitaet, attrappe: attrappe.prozessor)
    }

    /// Wie der Feeder: einreichen, sobald der Wandler mehr nimmt, und abholen; `waehrend` laeuft bei jedem Durchgang
    static func fahre(_ w: BildratenWandler, _ bilder: some Sequence<CMSampleBuffer>, ausgabe: inout [CMSampleBuffer],
                      waehrend: (Int) -> Void = { _ in }) async throws {
        var n = 0
        for sb in bilder {
            let bis = Date().addingTimeInterval(20)
            while !w.isReadyForMoreMediaData {
                while let o = w.dequeue() { ausgabe.append(o); waehrend(ausgabe.count) }
                try #require(Date() < bis, "Wandler nimmt seit 20 s nichts an")
                try await Task.sleep(for: .milliseconds(1))
            }
            w.submit(sb)
            n += 1
            while let o = w.dequeue() { ausgabe.append(o); waehrend(ausgabe.count) }
        }
    }

    static func abschliessen(_ w: BildratenWandler, ausgabe: inout [CMSampleBuffer]) async throws {
        w.finish()
        let bis = Date().addingTimeInterval(20)
        while !w.isDrained {
            while let o = w.dequeue() { ausgabe.append(o) }
            try #require(Date() < bis, "Wandler leert sich nicht")
            try await Task.sleep(for: .milliseconds(2))
        }
        while let o = w.dequeue() { ausgabe.append(o) }
    }

    static func monoton(_ ausgabe: [CMSampleBuffer]) -> Bool {
        zip(ausgabe, ausgabe.dropFirst()).allSatisfy { CMTimeCompare($0.presentationTimeStamp, $1.presentationTimeStamp) < 0 }
    }

    /// Dauer eines Aufrufs auf diesem Thread in ms
    static func ms(_ f: () -> Void) -> Double {
        let t = Date(); f(); return Date().timeIntervalSince(t) * 1000
    }

    @Test func haengenderAufrufHaeltDieAusgabeNichtAn() async throws {
        Zeitmessung.beobachten()
        let bilder = try Self.h264(anzahl: 96)
        // Haengen erst zwei Aufrufe nach dem ersten Zwischenbild, also nach dem Anlauf. Vorher fest beim 6. Aufruf: unter
        // Last (pruefung-52, nachweis1-engine-3, Last 51) lief der Anlauf noch, der reicht Quellbilder durch und kennt keinen
        // Notlauf (ueberfaellig 0, Notlauf 0, 11 Bilder waehrend des Haengers)
        let attrappe = Attrappe(haengeBeim: nil)
        let w = try Self.wandler(bilder, attrappe)
        // Nicht im Vorwaermen eines neuen Anlaufs: kam zwischen zwei Bildern mehr als `kaltNachS` nichts (unter Last,
        // nachweis2-engine-2), beginnt ein Anlauf nach der Luecke; ohne laufenden Takt wartet er auf das Vorwaermen (so
        // gewollt, es ist nichts faellig), und haengt dieser Aufruf, steht die Ausgabe (0 Bilder waehrend des Haengers)
        attrappe.bedingung = { [weak w] in w?.statistik.anlauf.erstesZwischenbildMs != nil }
        var ausgabe: [CMSampleBuffer] = []
        var waehrendDesHaengers = 0
        var langsamsterZugriffMs = 0.0
        var scharf = false
        try await Self.fahre(w, bilder, ausgabe: &ausgabe) { _ in
            if !scharf, w.statistik.anlauf.erstesZwischenbildMs != nil {
                scharf = true
                attrappe.haengeBeim = attrappe.anzahl + 2
            }
            guard attrappe.haengt else { return }
            waehrendDesHaengers += 1
            // Zugriffe wie vom Hauptthread (Anzeige, Netz) duerfen nicht auf den Aufruf warten
            langsamsterZugriffMs = max(langsamsterZugriffMs, Self.ms { _ = w.statistik }, Self.ms { _ = w.isReadyForMoreMediaData })
        }
        // Waehrend der Aufruf haengt, ist alles Eingereichte schon durch (Notlauf); erst danach warten
        let vorDemEnde = ausgabe.count
        try await Self.abschliessen(w, ausgabe: &ausgabe)
        let s = w.statistik
        print(String(format: "HAENGER: %d Aufrufe, haengt beim %d., ueberfaellig %d (%.0f ms), Notlauf %d Paare, %d Bilder waehrend des Haengers, %d vor dem Ende, %d gesamt, langsamster Zugriff %.1f ms, Anlauf %@ mit %d Quellbildern",
                     attrappe.anzahl, attrappe.haengeBeim ?? -1, s.ueberfaelligeAufrufe, s.letzterUeberfaelligerAufrufMs ?? -1, s.notlaufPaare, waehrendDesHaengers,
                     vorDemEnde, ausgabe.count, langsamsterZugriffMs, s.anlauf.modus, s.anlauf.quellbilder))
        #expect(attrappe.haengtGewesen)
        #expect(s.ueberfaelligeAufrufe == 1)
        #expect((s.letzterUeberfaelligerAufrufMs ?? 0) >= 2900, "das spaete Ergebnis kam zurueck und wurde verworfen")
        #expect(s.notlaufPaare >= 20, "die Paare hinter dem haengenden Aufruf gehen mit Quellbildern hinaus")
        #expect(waehrendDesHaengers >= 40, "die Ausgabe laeuft waehrend des Haengers weiter")
        // 100 ms, ausgelastet 1000 ms (unter den 3 s des Haengers, siehe `Zeitmessung.grenze`)
        #expect(langsamsterZugriffMs < Zeitmessung.grenze(100, unterLast: 1000), "\(langsamsterZugriffMs) ms, \(Zeitmessung.lastText)")
        #expect(Self.monoton(ausgabe))
        // 96 Quellbilder zu 59,94: 232 Bilder wie ohne Haenger (`lueckeUndPause`), keine Luecke beim aufgegebenen Paar
        #expect(ausgabe.count >= 230, "ausgegeben \(ausgabe.count)")
        #expect(s.eingangAktiv && s.eingangBilder > 0, "Pool-Weg des kompakten Eingangs gefahren")
    }

    @Test func ruheUndResetWartenNichtAufDenAufruf() async throws {
        Zeitmessung.beobachten()
        let bilder = try Self.h264(anzahl: 72)
        let attrappe = Attrappe(haengeBeim: 4, haengtS: 30)
        let w = try Self.wandler(bilder, attrappe)
        var ausgabe: [CMSampleBuffer] = []
        try await Self.fahre(w, bilder.prefix(24), ausgabe: &ausgabe)
        let bis = Date().addingTimeInterval(20)
        while !attrappe.haengt, Date() < bis {
            while let o = w.dequeue() { ausgabe.append(o) }
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(attrappe.haengt)
        // Wie die Engine bei Rueckfall und Wiederanlauf auf dem Hauptthread
        let ruheMs = Self.ms { w.ruhe = true }
        try await Self.fahre(w, bilder[24..<48], ausgabe: &ausgabe)
        let ruheBilder = w.statistik.ruheBilder
        let resetMs = Self.ms { w.reset() }
        let nochHaengend = attrappe.haengt
        let ruheAusMs = Self.ms { w.ruhe = false }
        attrappe.loslassen()
        print(String(format: "RUHE: setzen %.1f ms, %d Ruhebilder, Reset %.1f ms (Aufruf haengt noch: %@), Ruhe aus %.1f ms",
                     ruheMs, ruheBilder, resetMs, nochHaengend ? "ja" : "nein", ruheAusMs))
        let grenzeMs = Zeitmessung.grenze(100, unterLast: 1000)
        #expect(ruheMs < grenzeMs && resetMs < grenzeMs && ruheAusMs < grenzeMs, "\(ruheMs)/\(resetMs)/\(ruheAusMs) ms, \(Zeitmessung.lastText)")
        #expect(nochHaengend, "Reset kam zurueck, waehrend der Aufruf noch hing")
        #expect(ruheBilder >= 20, "in der Ruhe laufen die Quellbilder weiter")
        // Nach dem Reset (Spulen) geht es weiter; der neue Aufruf wartet hinter dem haengenden und laeuft in den Notlauf
        var nachReset: [CMSampleBuffer] = []
        try await Self.fahre(w, bilder[48...], ausgabe: &nachReset)
        try await Self.abschliessen(w, ausgabe: &nachReset)
        #expect(nachReset.count >= 50, "nach dem Reset \(nachReset.count)")
        #expect(Self.monoton(nachReset))
    }

    /// Luecke und Pause (Befund f657137): nach mehr als `kaltNachS` ohne Aufruf beginnt ein Anlauf mit Vorwaermen
    @Test func lueckeUndPause() async throws {
        Zeitmessung.beobachten()
        let bilder = try Self.h264(anzahl: 96)
        let attrappe = Attrappe(haengeBeim: nil)
        let w = try Self.wandler(bilder, attrappe)
        var tb: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb)
        let takt = try #require(tb)
        CMTimebaseSetTime(takt, time: .zero)
        CMTimebaseSetRate(takt, rate: 0)
        w.takt = takt
        var ausgabe: [CMSampleBuffer] = []
        try await Self.fahre(w, bilder.prefix(48), ausgabe: &ausgabe)
        CMTimebaseSetRate(takt, rate: 1)
        try await Task.sleep(for: .milliseconds(300))
        while let o = w.dequeue() { ausgabe.append(o) }
        // Pause: Takt steht, nichts kommt nach
        CMTimebaseSetRate(takt, rate: 0)
        try await Task.sleep(for: .seconds(BildratenWandler.kaltNachS + 0.3))
        CMTimebaseSetRate(takt, rate: 1)
        try await Self.fahre(w, bilder[48...], ausgabe: &ausgabe)
        try await Self.abschliessen(w, ausgabe: &ausgabe)
        let s = w.statistik
        print("LUECKE: kalt \(s.kaltAnlaeufe), Anlauf \(s.anlauf.modus) nach \(s.anlauf.nachLueckeS ?? -1) s, \(ausgabe.count) Bilder, Pools \(s.speicher.pools.map { "\($0.name) \($0.anzahl)" })")
        #expect(s.kaltAnlaeufe >= 1)
        #expect(s.anlauf.modus == "nach_luecke")
        // Der Waechter misst die Wanduhr (500 ms, so gewollt: am Geraet ist ein so langer Aufruf ein Haenger); unter Last
        // (nachweis4-engine-2, Last 24 bis 30) wartete ein Aufruf der Attrappe (5 ms) laenger auf Rechenzeit. Dort nur
        // ausgeben, sonst pruefen
        if s.ueberfaelligeAufrufe > 0, Zeitmessung.ausgelastet {
            print("LUECKE als Messung: \(s.ueberfaelligeAufrufe) ueberfaellig, zuletzt \(s.letzterUeberfaelligerAufrufMs ?? -1) ms, erster Aufruf \(s.anlauf.ersterAufrufMs ?? -1) ms, \(Zeitmessung.lastText)")
        } else {
            #expect(s.ueberfaelligeAufrufe == 0, "zuletzt \(s.letzterUeberfaelligerAufrufMs ?? -1) ms, \(Zeitmessung.lastText)")
        }
        #expect(Self.monoton(ausgabe))
        #expect(s.eingangAktiv && s.eingangBilder > 0)
    }
}
