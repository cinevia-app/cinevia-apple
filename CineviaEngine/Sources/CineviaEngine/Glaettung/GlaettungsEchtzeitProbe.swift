import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Glaettungsprobe mit Zeitgrenze: Schafft der Frame-Prozessor dieses Geraets je Modus und Groessenklasse ein Bildpaar
/// schneller als der Quellabstand? Misst mit zwei erzeugten Bildern (Muster, je Bild um 8 Punkte verschoben), wie sie der
/// Wandler einreicht (2 Zwischenbilder je Paar, wie 23,976 -> 59,94), nacheinander wie im Wandler (`maxInArbeit` 1).
///
/// Laeuft in der App beim ersten Start je Geraet und nach jedem OS-Update im Hintergrund (`GlaettungsAutomatik` waehlt
/// danach). Jede Konfiguration hat eine eigene Frist (die erste Einrichtung je Groesse dauert am Mac 10-13 s, das System
/// uebersetzt das Modell); reisst sie, endet die Probe unvollstaendig und laeuft beim naechsten Start noch einmal.
public enum GlaettungsEchtzeitProbe {
    /// Hochzaehlen, wenn sich Messung oder Bewertung aendert: gemerkte Ergebnisse gelten dann nicht mehr
    /// 2: Zeile 720p, niedrigeLatenz mit Gegenprobe auf Gitterphasen (Befund iPad 377e001)
    /// 3: Aufwaermen nach Zeit, Median aus drei Bloecken (Befund iPad 7: 720p 83,1 ms und 540p 58,7 ms langsamer als
    ///    1080p 51,6 ms, im Befund davor 1080p 67,3 ms; eine einzelne Messreihe war nicht belastbar)
    /// 4: Zeilen "2160p@1080p" und "2160p@720p" (Auftrag Engine 33: 4K-Quellen in Arbeitsgroesse, mit Verkleinern und
    ///    Hochskalieren gemessen)
    public static let version = 4
    /// Quellgroesse der Zeilen "2160p@…"
    public static let quelle2160 = (3840, 2160)
    /// Aufwaermen: so viele Aufrufe und so lange, ungewertet (nach `startSession` laufen GPU/ANE erst hoch)
    public static let anlauf = 4
    public static let anlaufS = 0.5
    /// Hoechstens so viele Aufwaerm-Aufrufe (ein langsamer Prozessor wartet sonst zu lange)
    public static let anlaufHoechstens = 16
    /// Gewertet: `bloecke` Bloecke zu `jeBlock` Aufrufen; die Zeit je Paar ist der Median der Blockmittel
    public static let bloecke = 3
    public static let jeBlock = 8
    /// Aufrufe je Konfiguration ohne Aufwaermen (Grenze fuer "scheitert": mehr als die Haelfte Fehler)
    public static var aufrufe: Int { bloecke * jeBlock }
    /// Frist je Konfiguration (Einrichtung und Aufrufe) und fuer die ganze Probe
    public static let fristJeKonfigurationS = 40.0
    public static let fristGesamtS = 150.0

    /// Geraetemodell (iOS/tvOS `hw.machine`, etwa AppleTV14,1; macOS `hw.model`, etwa Mac16,1), im Simulator mit Zusatz
    public static var geraet: String {
        #if os(macOS)
        let schluessel = "hw.model"
        #else
        let schluessel = "hw.machine"
        #endif
        var n = 0
        sysctlbyname(schluessel, nil, &n, nil, 0)
        var b = [CChar](repeating: 0, count: max(n, 1))
        sysctlbyname(schluessel, &b, &n, nil, 0)
        let m = String(decoding: b.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #if targetEnvironment(simulator)
        return m + " (Simulator)"
        #else
        return m
        #endif
    }

    /// Systemversion mit Build ("Version 27.1 (Build 25B5042a)")
    public static var system: String { ProcessInfo.processInfo.operatingSystemVersionString }

    /// Fuehrt die Probe aus (blockierend, nicht auf dem Hauptthread). `abbrechen` wird zwischen den Konfigurationen gefragt.
    public static func laufen(plattform: GlaettungsAutomatik.Plattform = .aktuell, klassen: [Bildklasse] = Bildklasse.allCases,
                              modi nur: [Glaettung]? = nil, abbrechen: @Sendable () -> Bool = { false }) -> GlaettungsProbeErgebnis {
        let t0 = Date()
        var e = GlaettungsProbeErgebnis(geraet: geraet, system: system)
        // `nur`: Vergleich, ob ein Modus allein anders misst als nach den anderen (Befund 206b016: niedrigeLatenz am Mac)
        let modi = nur ?? GlaettungsAutomatik(plattform: plattform, probe: nil).reihenfolge
        for m in modi {
            for k in klassen {
                if abbrechen() || Date().timeIntervalSince(t0) > fristGesamtS {
                    e.vollstaendig = false
                    e.eintraege.append(.init(modus: m.rawValue, klasse: k.rawValue, grund: abbrechen() ? "abgebrochen" : "Gesamtfrist erreicht"))
                    continue
                }
                let r = konfiguration(m, k)
                e.eintraege.append(r.eintrag)
                if r.fristGerissen { e.vollstaendig = false }
            }
            // 2160p in Arbeitsgroesse (Auftrag Engine 33, Punkt 2): nur wenn 2160p selbst nicht in Echtzeit geht. Gemessen
            // wie im Wandler: ein 4K-Quellbild je Paar verkleinern, Prozessor, zwei Zwischenbilder auf 4K hochskalieren.
            // Geht die Arbeitsgroesse schon ohne Skalierung nicht in Echtzeit, steht die Zeile mit Grund da, ohne Messung.
            if klassen.contains(.p2160), e.eintrag(m, .p2160)?.echtzeit24 != true {
                for a in Bildklasse.p2160.arbeitsgroessen(m) where klassen.contains(a) {
                    let zeile = Bildklasse.p2160.zeile(arbeit: a)
                    if abbrechen() || Date().timeIntervalSince(t0) > fristGesamtS {
                        e.vollstaendig = false
                        e.eintraege.append(.init(modus: m.rawValue, klasse: zeile, grund: abbrechen() ? "abgebrochen" : "Gesamtfrist erreicht"))
                        continue
                    }
                    let ohne = e.eintraege.first { $0.modus == m.rawValue && $0.klasse == a.rawValue }
                    guard let ohne, ohne.lauffaehig, ohne.echtzeit24 else {
                        var z = GlaettungsProbeErgebnis.Eintrag(modus: m.rawValue, klasse: zeile, pixelformat: ohne?.pixelformat,
                                                                zehnBit: ohne?.zehnBit ?? false)
                        z.grund = "nicht gemessen: \(a.rawValue) " + (ohne.map { $0.lauffaehig
                            ? String(format: "schon ohne Skalierung %.1f ms je Paar", $0.msMittel ?? 0)
                            : ($0.grund ?? "laeuft nicht") } ?? "nicht geprobt")
                        e.eintraege.append(z)
                        continue
                    }
                    var r = konfiguration(m, a, quelle: quelle2160)
                    r.eintrag.klasse = zeile
                    e.eintraege.append(r.eintrag)
                    if r.fristGerissen { e.vollstaendig = false }
                }
            }
            // Nur Messung (Befund iPad 6, M1: hoheQualitaet 1080p 67 ms): geht der Modus bei kleinerer Arbeitsgroesse
            // (960x540, Hochskalieren danach) in Echtzeit? Nur wenn 1080p es nicht schafft; die Automatik liest die Zeile
            // nicht (Klasse "540p" gibt es nicht), sie steht fuer die Entscheidung in glaettung_lesen.
            if m == .hoheQualitaet, klassen.contains(.p1080), let z = e.eintrag(m, .p1080), z.lauffaehig, !z.echtzeit24,
               !abbrechen(), Date().timeIntervalSince(t0) <= fristGesamtS {
                var r = konfiguration(m, .p1080, groesse: (960, 540))
                r.eintrag.klasse = "540p"
                r.eintrag.grund = "nur Messung (Arbeitsgroesse 960x540)" + (r.eintrag.grund.map { "; " + $0 } ?? "")
                e.eintraege.append(r.eintrag)
            }
        }
        e.dauerS = (Date().timeIntervalSince(t0) * 10).rounded() / 10
        return e
    }

    /// Eine Konfiguration auf eigenem Thread mit Frist. Reisst die Frist, bleibt der Thread zurueck (VideoToolbox laesst
    /// sich nicht abbrechen); das Ergebnis zaehlt als nicht lauffaehig.
    static func konfiguration(_ m: Glaettung, _ k: Bildklasse, groesse: (Int, Int)? = nil, quelle: (Int, Int)? = nil)
        -> (eintrag: GlaettungsProbeErgebnis.Eintrag, fristGerissen: Bool) {
        final class Kasten: @unchecked Sendable { var e: GlaettungsProbeErgebnis.Eintrag? }
        let kasten = Kasten()
        let fertig = DispatchSemaphore(value: 0)
        let t = Thread {
            kasten.e = messen(m, k, groesse: groesse, quelle: quelle)
            fertig.signal()
        }
        t.qualityOfService = .userInitiated
        t.start()
        if fertig.wait(timeout: .now() + fristJeKonfigurationS) == .timedOut {
            return (.init(modus: m.rawValue, klasse: k.rawValue, grund: "Zeitgrenze \(Int(fristJeKonfigurationS)) s erreicht"), true)
        }
        return (kasten.e ?? .init(modus: m.rawValue, klasse: k.rawValue, grund: "kein Ergebnis"), false)
    }

    /// Misst eine Konfiguration (blockierend). Mit `quelle` (Arbeitsgroesse): die Testbilder haben die Quellgroesse im
    /// Decoderformat (420v), jeder Aufruf verkleinert das neue Bild des Paares, rechnet in `groesse`/`k` und skaliert die
    /// Zwischenbilder auf die Quellgroesse zurueck; die Zeit je Paar enthaelt beides (`msSkalierung` den Anteil).
    static func messen(_ m: Glaettung, _ k: Bildklasse, groesse: (Int, Int)? = nil, quelle: (Int, Int)? = nil) -> GlaettungsProbeErgebnis.Eintrag {
        var e = GlaettungsProbeErgebnis.Eintrag(modus: m.rawValue, klasse: k.rawValue)
        #if targetEnvironment(simulator)
        e.grund = "Simulator (keine API)"
        return e
        #else
        guard BildratenWandler.verfuegbar(m) else { e.grund = "auf diesem Geraet nicht vorhanden (API oder isSupported)"; return e }
        let (w, h) = groesse ?? k.probeGroesse
        guard #available(macOS 15.4, iOS 26, tvOS 26, *) else { e.grund = "Systemversion zu alt"; return e }
        let p = VTFrameProcessor()
        var quellAttribute: [String: Any] = [:], zielAttribute: [String: Any] = [:]
        let t0 = Date()
        switch m {
        case .aus:
            e.grund = "Modus aus"; return e
        case .hoheQualitaet:
            #if os(macOS) || os(iOS)
            guard let c = VTFrameRateConversionConfiguration(frameWidth: w, frameHeight: h, usePrecomputedFlow: false,
                                                             qualityPrioritization: .normal, revision: .revision1) else {
                e.grund = "Konfiguration abgelehnt"; return e
            }
            quellAttribute = c.sourcePixelBufferAttributes; zielAttribute = c.destinationPixelBufferAttributes
            do { try p.startSession(configuration: c) } catch { e.grund = "startSession \((error as NSError).code)"; return e }
            #else
            e.grund = "auf tvOS nicht vorhanden"; return e
            #endif
        case .niedrigeLatenz:
            guard #available(macOS 26, iOS 26, tvOS 26, *) else { e.grund = "braucht 26"; return e }
            if #available(macOS 27, iOS 27, tvOS 27, *) {
                if let maxPx = VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 1), w * h > maxPx {
                    e.grund = "hoechstens \(maxPx) Bildpunkte"; return e
                }
            } else if w * h > 2_073_600 {
                e.grund = "hoechstens 1080p"; return e
            }
            guard let c = VTLowLatencyFrameInterpolationConfiguration(frameWidth: w, frameHeight: h, numberOfInterpolatedFrames: 2) else {
                e.grund = "Konfiguration abgelehnt"; return e
            }
            quellAttribute = c.sourcePixelBufferAttributes; zielAttribute = c.destinationPixelBufferAttributes
            do { try p.startSession(configuration: c) } catch { e.grund = "startSession \((error as NSError).code)"; return e }
        }
        e.einrichtungMs = (Date().timeIntervalSince(t0) * 1000).rounded()
        defer {
            // Wie im Wandler: endSession erst nach dem letzten Aufruf mit Abstand (sonst Absturz in VideoToolbox)
            Thread.sleep(forTimeInterval: 0.5)
            p.endSession()
        }
        let format = (quellAttribute[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value
            ?? (quellAttribute[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber])?.first?.uint32Value
        guard let format else { e.grund = "kein Pixelformat"; return e }
        e.pixelformat = DecoderProbe.fourCC(format)
        e.zehnBit = Self.zehnBit(format)
        let skalierer: ProbeSkalierer?
        if let (qw, qh) = quelle {
            guard let s = ProbeSkalierer(quelle: (qw, qh), arbeit: (w, h), prozessorFormat: format, prozessorAttribute: quellAttribute)
            else { e.grund = "Skalierer fuer \(qw)x\(qh) -> \(w)x\(h) nicht eingerichtet"; return e }
            skalierer = s
        } else { skalierer = nil }
        guard let a = skalierer?.a ?? bild(format, w, h, verschiebung: 0, attribute: quellAttribute),
              let b = skalierer?.b ?? bild(format, w, h, verschiebung: 8, attribute: quellAttribute) else { e.grund = "Testbild nicht erzeugt"; return e }
        var ziele: [CVPixelBuffer] = []
        for _ in 0..<2 {
            var pb: CVPixelBuffer?
            var attr = zielAttribute
            attr[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
            CVPixelBufferCreate(kCFAllocatorDefault, w, h,
                                (zielAttribute[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value ?? format,
                                attr as CFDictionary, &pb)
            guard let pb else { e.grund = "Zielpuffer nicht erzeugt"; return e }
            ziele.append(pb)
        }
        let dauer = CMTime(value: 1001, timescale: 24000)
        var zeiten: [Double] = []
        var blockMittel: [Double] = []
        var fehlerArten: [String: Int] = [:]
        var i = 0
        // Aufwaermen (ungewertet): mindestens `anlauf` Aufrufe und `anlaufS`
        let aufwaermBeginn = Date()
        var gelungen = 0
        while i < anlaufHoechstens, i < anlauf || Date().timeIntervalSince(aufwaermBeginn) < anlaufS {
            let (x, y) = i % 2 == 0 ? (a, b) : (b, a)
            switch skaliert(skalierer, x, y, ziele, { x, y in aufruf(p, m, x, y, pts: CMTimeMultiply(dauer, multiplier: Int32(i)), dauer: dauer, ziele: ziele, erstes: i == 0) }) {
            case .success: gelungen += 1
            case .failure(let f): fehlerArten[f.text, default: 0] += 1
            }
            i += 1
            // Scheitert jeder Aufruf (-19730 bei 1080p am iPad M1), nicht weiter aufwaermen
            if i >= anlauf, gelungen == 0 { break }
        }
        e.aufwaermAufrufe = i
        for _ in 0..<bloecke {
            var block: [Double] = []
            for _ in 0..<jeBlock {
                let (x, y) = i % 2 == 0 ? (a, b) : (b, a)
                switch skaliert(skalierer, x, y, ziele, { x, y in aufruf(p, m, x, y, pts: CMTimeMultiply(dauer, multiplier: Int32(i)), dauer: dauer, ziele: ziele, erstes: i == 0) }) {
                case .success(let ms):
                    e.aufrufe += 1
                    block.append(ms)
                case .failure(let f):
                    e.fehler += 1
                    fehlerArten[f.text, default: 0] += 1
                }
                i += 1
            }
            zeiten += block
            if !block.isEmpty { blockMittel.append(block.reduce(0, +) / Double(block.count)) }
        }
        // Grund mit Fehlercode des Prozessors (Befund 206b016: niedrigeLatenz am Mac "scheitert", ohne Code)
        let codes = fehlerArten.sorted { $0.value > $1.value }.map { "\($0.key) x\($0.value)" }.joined(separator: ", ")
        guard !zeiten.isEmpty, e.fehler * 2 <= aufrufe else {
            e.grund = "Prozessor scheitert (\(e.fehler) von \(aufrufe) Aufrufen\(codes.isEmpty ? "" : ": " + codes))"
            if m == .niedrigeLatenz {
                // Befund iPad 377e001 und testmac: -19730 bei jedem Aufruf. Bei 2 Zwischenbildern bietet der Prozessor nur die
                // Punkte 0,25/0,5/0,75 (2^n - 1, Header); 0,4/0,8 lief am M5 Max. Gegenprobe auf dem Gitter, damit das
                // Geraet sagt, ob es an den Phasen liegt (Zeile bleibt nicht lauffaehig, die Wiedergabe nutzt 0,4/0,8).
                var ok = 0, ms: [Double] = [], gf: [String: Int] = [:]
                for i in 0..<8 {
                    let (x, y) = i % 2 == 0 ? (a, b) : (b, a)
                    switch aufruf(p, m, x, y, pts: CMTimeMultiply(dauer, multiplier: Int32(aufrufe + i)), dauer: dauer, ziele: ziele,
                                  erstes: i == 0, phasen: [0.25, 0.75]) {
                    case .success(let t): ok += 1; if i >= 2 { ms.append(t) }
                    case .failure(let f): gf[f.text, default: 0] += 1
                    }
                }
                e.grund! += ok > 0
                    ? String(format: "; Gitterphasen 0,25/0,75: %d von 8 ok, %.1f ms", ok, ms.isEmpty ? 0 : ms.reduce(0, +) / Double(ms.count))
                    : "; Gitterphasen 0,25/0,75: ebenso (" + gf.map { "\($0.key) x\($0.value)" }.joined(separator: ", ") + ")"
            }
            return e
        }
        if !codes.isEmpty { e.grund = "einzelne Fehler: " + codes }
        if let sk = skalierer, sk.n > 0 { e.msSkalierung = (sk.msSumme / Double(sk.n) * 10).rounded() / 10 }
        // Median der Blockmittel: ein Block mit Schub, Takt oder Thermik verschiebt die Zahl nicht
        let mittel = Self.median(blockMittel.isEmpty ? [zeiten.reduce(0, +) / Double(zeiten.count)] : blockMittel)
        e.msBloecke = blockMittel.map { ($0 * 10).rounded() / 10 }
        e.msMittel = (mittel * 10).rounded() / 10
        e.msMax = ((zeiten.max() ?? 0) * 10).rounded() / 10
        e.lauffaehig = true
        let grenze24 = 1000 / 23.976 * GlaettungsAutomatik.echtzeitAnteil
        e.echtzeit24 = mittel <= grenze24
        if !e.echtzeit24 { e.grund = String(format: "%.1f ms je Paar, fuer 23,976 Bilder/s hoechstens %.1f ms", mittel, grenze24) }
        return e
        #endif
    }

    /// Ein Aufruf mit Skalierung (Zeilen "2160p@…"): `x`/`y` sind Quellbilder in 4K, `y` wird verkleinert (`x` hat der
    /// Aufruf davor verkleinert, wie im Wandler b des Paares als a des naechsten), danach die Zwischenbilder hochskaliert.
    /// Ohne Skalierer der Aufruf selbst.
    #if !targetEnvironment(simulator)
    private static func skaliert(_ s: ProbeSkalierer?, _ x: CVPixelBuffer, _ y: CVPixelBuffer, _ ziele: [CVPixelBuffer],
                                 _ f: (CVPixelBuffer, CVPixelBuffer) -> Result<Double, AufrufFehler>) -> Result<Double, AufrufFehler> {
        guard let s else { return f(x, y) }
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let (xa, ya) = s.verkleinern(x, y) else { return .failure(.init(text: "Verkleinern gescheitert")) }
        let ms0 = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        switch f(xa, ya) {
        case .failure(let fe): return .failure(fe)
        case .success(let ms):
            let t1 = DispatchTime.now().uptimeNanoseconds
            guard s.hochskalieren(ziele) else { return .failure(.init(text: "Hochskalieren gescheitert")) }
            let ms1 = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1_000_000
            s.msSumme += ms0 + ms1; s.n += 1
            return .success(ms + ms0 + ms1)
        }
    }
    #endif

    /// Verkleinern und Hochskalieren fuer die Zeilen "2160p@…", mit denselben Stufen wie der Wandler (`KompaktEingang`
    /// mit Mittelwert beim Verkleinern, `KompaktAusgabe` auf die Quellgroesse)
    final class ProbeSkalierer {
        let a: CVPixelBuffer, b: CVPixelBuffer
        let eingang: KompaktEingang
        let ausgabe: KompaktAusgabe
        var msSumme = 0.0
        var n = 0

        let breite: Int
        /// Verkleinerte Fassung des neuen Bildes vom Aufruf davor (im naechsten Paar das erste Bild)
        private var vorher: CVPixelBuffer?

        init?(quelle: (Int, Int), arbeit: (Int, Int), prozessorFormat: OSType, prozessorAttribute: [String: Any]) {
            let qf = KompaktEingang.format
            guard let a = GlaettungsEchtzeitProbe.bild(qf, quelle.0, quelle.1, verschiebung: 0, attribute: [:]),
                  let b = GlaettungsEchtzeitProbe.bild(qf, quelle.0, quelle.1, verschiebung: 8, attribute: [:]) else { return nil }
            var ziel = prozessorAttribute
            ziel[kCVPixelBufferPixelFormatTypeKey as String] = prozessorFormat
            ziel[kCVPixelBufferWidthKey as String] = arbeit.0
            ziel[kCVPixelBufferHeightKey as String] = arbeit.1
            guard let e = KompaktEingang(zielAttribute: ziel, quellFormat: qf, skalieren: true) else { return nil }
            var fd: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: a, formatDescriptionOut: &fd)
            guard let fd, let k = KompaktAusgabe(breite: quelle.0, hoehe: quelle.1, formatDescription: fd, zielFormat: qf, pflicht: true)
            else { return nil }
            self.a = a; self.b = b; eingang = e; ausgabe = k; breite = quelle.0
        }

        /// Paar fuer den Prozessor. Die Testbilder wechseln sich ab, im Film ist jedes Bild neu: darum wird das neue Bild
        /// jedes Mal gewandelt (gemerkte Wandlungen der Stufe vorher verworfen), das erste kommt vom Aufruf davor.
        func verkleinern(_ x: CVPixelBuffer, _ y: CVPixelBuffer) -> (CVPixelBuffer, CVPixelBuffer)? {
            eingang.leeren()
            guard let ya = eingang.fuerProzessor(y), let xa = vorher ?? eingang.fuerProzessor(x) else { return nil }
            vorher = ya
            return (xa, ya)
        }

        func hochskalieren(_ ziele: [CVPixelBuffer]) -> Bool {
            ziele.allSatisfy { ausgabe.wandle($0).map { CVPixelBufferGetWidth($0) == breite } == true }
        }
    }

    /// Median (bei gerader Zahl das Mittel der beiden mittleren)
    static func median(_ x: [Double]) -> Double {
        let s = x.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    #if !targetEnvironment(simulator)
    /// Ein Aufruf mit zwei Zwischenbildern (Phasen 0,4 und 0,8 wie 23,976 -> 59,94); Dauer in ms oder nil bei Fehler
    @available(macOS 15.4, iOS 26, tvOS 26, *)
    private static func aufruf(_ p: VTFrameProcessor, _ m: Glaettung, _ a: CVPixelBuffer, _ b: CVPixelBuffer, pts: CMTime,
                               dauer: CMTime, ziele: [CVPixelBuffer], erstes: Bool,
                               phasen: [Float] = [0.4, 0.8]) -> Result<Double, AufrufFehler> {
        guard let quelle = VTFrameProcessorFrame(buffer: a, presentationTimeStamp: pts),
              let naechstes = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: CMTimeAdd(pts, dauer)) else { return .failure(.init(text: "Rahmen nicht gebaut")) }
        let zielFrames = zip(ziele, phasen).compactMap { pb, ph in
            VTFrameProcessorFrame(buffer: pb, presentationTimeStamp: CMTimeAdd(pts, CMTimeMultiplyByFloat64(dauer, multiplier: Double(ph))))
        }
        guard zielFrames.count == ziele.count else { return .failure(.init(text: "Zielrahmen nicht gebaut")) }
        final class Kasten: @unchecked Sendable { var fehler: Error? }
        let kasten = Kasten()
        let fertig = DispatchSemaphore(value: 0)
        let t0 = DispatchTime.now().uptimeNanoseconds
        switch m {
        case .hoheQualitaet:
            #if os(macOS) || os(iOS)
            guard let params = VTFrameRateConversionParameters(sourceFrame: quelle, nextFrame: naechstes, opticalFlow: nil,
                                                               interpolationPhase: phasen, submissionMode: erstes ? .random : .sequential,
                                                               destinationFrames: zielFrames) else { return .failure(.init(text: "Parameter abgelehnt")) }
            p.process(parameters: params) { _, error in kasten.fehler = error; fertig.signal() }
            #else
            return .failure(.init(text: "nicht vorhanden"))
            #endif
        case .niedrigeLatenz:
            guard #available(macOS 26, iOS 26, tvOS 26, *),
                  let params = VTLowLatencyFrameInterpolationParameters(sourceFrame: naechstes, previousFrame: quelle,
                                                                        interpolationPhase: phasen, destinationFrames: zielFrames) else {
                return .failure(.init(text: "Parameter abgelehnt"))
            }
            p.process(parameters: params) { _, error in kasten.fehler = error; fertig.signal() }
        case .aus:
            return .failure(.init(text: "aus"))
        }
        guard fertig.wait(timeout: .now() + 2) == .success else { return .failure(.init(text: "Zeitgrenze 2 s")) }
        if let f = kasten.fehler as NSError? {
            // Code und darunterliegender Code (VM: -19740 mit -6), damit ein Scheitern am Geraet einen Grund hat
            var t = "\(f.code)"
            if let u = f.userInfo[NSUnderlyingErrorKey] as? NSError { t += "/\(u.code)" }
            return .failure(.init(text: t))
        }
        return .success(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
    }
    #endif

    /// Fehler eines Aufrufs als kurzer Text (Code des Prozessors, Zeitgrenze, Bau der Parameter)
    struct AufrufFehler: Error { let text: String }

    /// Haelt das Pixelformat 10 Bit oder mehr je Kanal (fuer HDR10)?
    static func zehnBit(_ f: OSType) -> Bool {
        [kCVPixelFormatType_64RGBAHalf, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
         kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
         kCVPixelFormatType_128RGBAFloat, kCVPixelFormatType_30RGBLEPackedWideGamut].contains(f)
    }

    /// Testbild: Diagonalmuster, je Bild um `verschiebung` Punkte versetzt (der Prozessor sieht Bewegung)
    static func bild(_ format: OSType, _ w: Int, _ h: Int, verschiebung: Int, attribute: [String: Any]) -> CVPixelBuffer? {
        var attr = attribute
        attr[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
        attr.removeValue(forKey: kCVPixelBufferPixelFormatTypeKey as String)
        attr.removeValue(forKey: kCVPixelBufferWidthKey as String)
        attr.removeValue(forKey: kCVPixelBufferHeightKey as String)
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, format, attr as CFDictionary, &pb) == kCVReturnSuccess, let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let ebenen = max(1, CVPixelBufferGetPlaneCount(pb))
        for e in 0..<ebenen {
            let planar = CVPixelBufferIsPlanar(pb)
            guard let basis = planar ? CVPixelBufferGetBaseAddressOfPlane(pb, e) : CVPixelBufferGetBaseAddress(pb) else { continue }
            let zeile = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, e) : CVPixelBufferGetBytesPerRow(pb)
            let hoehe = planar ? CVPixelBufferGetHeightOfPlane(pb, e) : CVPixelBufferGetHeight(pb)
            // Vorlage einer Zeile, laenger als die Zeile; jede Zeile kopiert ab einem anderen Versatz (Diagonale)
            let periode = 256
            var vorlage = [UInt8](repeating: 0, count: zeile + periode * 8)
            if format == kCVPixelFormatType_64RGBAHalf {
                // Halbe Gleitkommazahlen 0 ... 1 je Kanal (8 Byte je Punkt)
                vorlage.withUnsafeMutableBytes { roh in
                    let h16 = roh.bindMemory(to: UInt16.self)
                    for i in 0..<(h16.count / 4) {
                        let v = halb(Float((i + verschiebung) % periode) / Float(periode))
                        h16[i * 4] = v; h16[i * 4 + 1] = v; h16[i * 4 + 2] = v; h16[i * 4 + 3] = halb(1)
                    }
                }
            } else if e == 0 {
                for i in 0..<vorlage.count { vorlage[i] = UInt8(16 + ((i + verschiebung) % periode) * 219 / periode) }
            } else {
                for i in 0..<vorlage.count { vorlage[i] = 128 }
            }
            let schritt = format == kCVPixelFormatType_64RGBAHalf ? 8 : 1
            vorlage.withUnsafeBytes { v in
                for y in 0..<hoehe {
                    let ab = ((y / 4) % periode) * schritt
                    memcpy(basis + y * zeile, v.baseAddress! + ab, zeile)
                }
            }
        }
        return pb
    }

    /// Float -> IEEE 754 half (nur 0 ... 1, ohne Sonderfaelle; Float16 fehlt auf Intel-Macs)
    static func halb(_ f: Float) -> UInt16 {
        if f <= 0 { return 0 }
        let bits = f.bitPattern
        let exp = Int((bits >> 23) & 0xFF) - 127 + 15
        if exp <= 0 { return 0 }
        return UInt16(exp << 10) | UInt16((bits >> 13) & 0x3FF)
    }
}
