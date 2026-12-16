import AVFoundation
import IOSurface
import CineviaEngine
import FilmhortProtokoll
import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Diagnose-Einblendung (HUD) in der Wiedergabe: was tatsaechlich am Bildschirm ankommt. Ein/aus ueber die Einstellung
/// "Diagnose", `diagnose_anzeige_setzen`, das Startargument `-hud` und auf tvOS langes Druecken von Play/Pause.
///
/// Beschriftung: "gemessen" = von der App gezaehlt (CADisplayLink, Display-Layer), "Strom" = aus der Datei,
/// "System" bzw. "Display meldet" = Angabe des Betriebssystems, "abgeleitet" = aus anderen Zahlen gerechnet.
/// Den Modus des HDMI-Ausgangs selbst gibt tvOS nicht heraus (kein oeffentliches API); das steht im HUD.
@Observable @MainActor final class HUDMessung {
    static let geteilt = HUDMessung()

    /// Display-Takt: Median der Abstaende der letzten Sekunde
    private(set) var displayHz: Double?
    /// Bilder, die die Display-Layer in der letzten Sekunde tatsaechlich gezeigt hat (Wechsel des angezeigten Puffers)
    private(set) var gezeigtJeSekunde: Double?
    /// Aufrufe des Display-Links in der letzten Sekunde (verpasste Takte: Hauptthread beschaeftigt; dann ist
    /// `gezeigtJeSekunde` nur eine untere Grenze)
    private(set) var takteJeSekunde = 0
    /// Summe der Bilder, die nach Inhaltsrate haetten kommen muessen und nicht gezeigt wurden (seit Start der Messung)
    private(set) var fehlend = 0
    /// Abtastungen der letzten Sekunde ohne Bild (`displayedPixelBuffer` nil) und mit Bild: zeigt, ob die Pixelzaehlung
    /// ueberhaupt etwas sieht (Befund 68af257: nach dem Rueckfall gezeigt 0 bei 24 Bildern je Sekunde)
    private(set) var abtastungenOhneBild = 0
    private(set) var abtastungenMitBild = 0
    private(set) var laeuft = false
    /// Bilder je Sekunde, die laut Timebase des Renderers faellig wurden (verschiedene PTS der sichtbar eingereihten
    /// Bilder zwischen zwei Zeitpunkten der Timebase); unabhaengig vom Display-Takt
    private(set) var faelligJeSekunde: Double?
    /// Vom Renderer verbrauchte Bilder je Sekunde (sichtbar eingereiht minus an der Timebase noch nicht faellig)
    private(set) var konsumiertJeSekunde: Double?
    /// Zaehler des Renderers (AVVideoPerformanceMetrics): gezeigt (gesamt minus verworfen) und verworfen je Sekunde,
    /// verworfen und beschaedigt seit Beginn der Messung
    private(set) var rendererGezeigtJeSekunde: Double?
    private(set) var rendererVerworfenJeSekunde: Double?
    private(set) var rendererVerworfen: Int?
    /// Gezeigte Bilder seit Beginn der Messung (Zaehler statt Rate)
    private(set) var rendererGezeigt: Int?
    /// Pixelzaehlung je Display-Takt: auf tvOS nur mit -hud-pixel (bei 24-Hz-Ausgabe aliasiert sie, am Geraet
    /// 12-13/s statt 23,98/s; die Zaehler des Renderers sind massgeblich)
    nonisolated static let pixelZaehlen: Bool = {
        #if os(tvOS)
        return ProcessInfo.processInfo.arguments.contains("-hud-pixel")
        #else
        return true
        #endif
    }()
    private(set) var rendererBeschaedigt: Int?
    /// Kadenz aus den Bildwechseln der letzten 5 s (Pixel je Takt): Abstaende, Streuung, Muster in Takten
    private(set) var kadenz: Kadenz.Statistik?
    /// Soll aus der Timebase (Lauf AL im Vollbild, Restjitter bei passender Anzeige): welches Bild an jedem Takt nach
    /// der Timebase faellig war, gerechnet am Zeitstempel des Takts (nicht, wann der Hauptthread dran kam). Trennt
    /// echte Verspaetung des Renderers von Messfehlern der Abtastung.
    private(set) var soll: SollKadenz?
    private(set) var rendererVerzoegerung: Double?
    private(set) var rendererVerfuegbar: Bool?

    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var takte: [CFTimeInterval] = []
    @ObservationIgnored private var bilder: [CFTimeInterval] = []
    @ObservationIgnored private var wechsel: [CFTimeInterval] = []
    @ObservationIgnored private var letzteKennung: UInt64?
    @ObservationIgnored private weak var engine: PlaybackEngine?
    @ObservationIgnored private var nutzer = 0
    @ObservationIgnored private var letzteAuswertung: CFTimeInterval = 0
    @ObservationIgnored private var erwartetRest = 0.0
    @ObservationIgnored private var ziel: NSObject?
    @ObservationIgnored private var zeitbasis: [(t: CFTimeInterval, tb: Double)] = []
    /// Takte, an denen nach der Timebase ein neues Bild faellig wurde: Zeit, PTS, Phase (Timebase am Takt minus PTS)
    @ObservationIgnored private var sollWechsel: [(t: CFTimeInterval, pts: Double, phase: Double)] = []
    @ObservationIgnored private var sollPTS: Double?
    @ObservationIgnored private var phaseWandern: Task<Void, Never>?
    @ObservationIgnored private let abtaster = PixelAbtaster()
    /// Je gemessenem Bildwechsel: Takte nach dem Soll (0 = am faelligen Takt) und Phase des Bildes
    @ObservationIgnored private var versatz: [(t: CFTimeInterval, takte: Int, phase: Double, abtastMs: Double)] = []
    /// Je Takt: wie lange nach dem Zeitstempel der Hauptthread abtastete (ms)
    @ObservationIgnored private var abtastung: [(t: CFTimeInterval, ms: Double)] = []
    @ObservationIgnored private var konsum: [(t: CFTimeInterval, n: Int)] = []
    @ObservationIgnored private var renderer: [(t: CFTimeInterval, m: PlaybackEngine.RendererFrameMetrics)] = []
    @ObservationIgnored private var rendererStart: PlaybackEngine.RendererFrameMetrics?

    /// Startet die Messung (Zaehler je Nutzer: HUD, Steuerung); `ende` stoppt, wenn niemand mehr misst.
    func start(_ engine: PlaybackEngine) {
        self.engine = engine
        nutzer += 1
        guard link == nil else { return }
        let z = Takt { [weak self] l in self?.takt(l) }
        #if canImport(UIKit)
        let l = CADisplayLink(target: z, selector: #selector(Takt.feuer(_:)))
        #else
        guard let l = NSScreen.main?.displayLink(target: z, selector: #selector(Takt.feuer(_:))) else { return }
        #endif
        // Bildrate anpassen: der Messlink darf die Anzeige nicht auf ihre Hoechstrate ziehen
        BildrateAnpassen.geteilt.anwenden(auf: l)
        l.add(to: .main, forMode: .common)
        link = l
        ziel = z
        laeuft = true
        Ruckelprotokoll.geteilt.start()
        // Messlauf: Phase der Bilder gegen den Takt alle 5 s um 2 ms schieben (haengt der Restjitter an der Phase?)
        if Startargumente.gesetzt("-takt-phase-wandern") {
            phaseWandern?.cancel()
            phaseWandern = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, self.laeuft else { return }
                    self.engine?.taktVersetzen(0.002)
                }
            }
        }
        kadenz = nil
        takte.removeAll(); bilder.removeAll(); wechsel.removeAll(); fehlend = 0; erwartetRest = 0; letzteAuswertung = 0
        sollWechsel.removeAll(); versatz.removeAll(); sollPTS = nil; soll = nil
        zeitbasis.removeAll(); konsum.removeAll(); renderer.removeAll(); rendererStart = nil
    }

    func ende() {
        nutzer = max(0, nutzer - 1)
        guard nutzer == 0 else { return }
        link?.invalidate()
        link = nil
        phaseWandern?.cancel()
        phaseWandern = nil
        ziel = nil
        Ruckelprotokoll.geteilt.ende()
        letzteKennung = nil
        laeuft = false
        displayHz = nil
        gezeigtJeSekunde = nil
        faelligJeSekunde = nil
        konsumiertJeSekunde = nil
        rendererGezeigtJeSekunde = nil
        rendererVerworfenJeSekunde = nil
    }

    /// Zaehler des Renderers abfragen (aus der Schleife des HUD, alle 0,5 s)
    func rendererAbfragen() async {
        guard let engine, laeuft else { return }
        guard let m = await engine.rendererFrameMetrics() else { rendererVerfuegbar = false; return }
        rendererVerfuegbar = true
        let t = CACurrentMediaTime()
        // Neuer Renderer-Durchlauf (Zaehler kleiner): von vorn
        if let l = renderer.last, m.total < l.m.total { renderer.removeAll(); rendererStart = nil }
        if rendererStart == nil { rendererStart = m }
        renderer.append((t, m))
        // Die Zaehler des Renderers springen in Schueben: Rate ueber 5 s mitteln
        renderer.removeAll { $0.t < t - 5.1 }
        if let a = renderer.first, t - a.t > 4.5 {
            let dt = t - a.t
            rendererGezeigtJeSekunde = Double((m.total - m.dropped) - (a.m.total - a.m.dropped)) / dt
            rendererVerworfenJeSekunde = Double(m.dropped - a.m.dropped) / dt
        }
        if let s = rendererStart {
            rendererGezeigt = (m.total - m.dropped) - (s.total - s.dropped)
            rendererVerworfen = m.dropped - s.dropped
            rendererBeschaedigt = m.corrupted - s.corrupted
            rendererVerzoegerung = m.accumulatedDelay - s.accumulatedDelay
        }
    }

    /// Je Takt: Zeit der Timebase merken; bei der Auswertung faellige und verbrauchte Bilder der letzten Sekunde
    private func zeitbasisAuswerten(_ engine: PlaybackEngine, _ t: CFTimeInterval, auswerten: Bool) {
        let tb = engine.videoTimebaseSeconds
        // Sprung der Timebase (Spulen, neuer Durchlauf): Fenster leeren
        if let l = zeitbasis.last, tb < l.tb || tb - l.tb > 1.5 { zeitbasis.removeAll(); konsum.removeAll() }
        zeitbasis.append((t, tb))
        zeitbasis.removeAll { $0.t < t - 1.05 }
        guard auswerten else { return }
        if let a = zeitbasis.first, t - a.t > 0.5, let n = engine.dueVideoFrames(after: a.tb, upTo: tb) {
            faelligJeSekunde = Double(n) / (t - a.t)
        }
        if let z = engine.shownVideoFrames(at: tb) {
            let c = z.enqueued - z.pending
            if let l = konsum.last, c < l.n { konsum.removeAll() }
            konsum.append((t, c))
            konsum.removeAll { $0.t < t - 1.05 }
            if let a = konsum.first, t - a.t > 0.5 { konsumiertJeSekunde = Double(c - a.n) / (t - a.t) }
        }
    }

    private func takt(_ l: CADisplayLink) {
        let t = l.timestamp
        takte.append(t)
        takte.removeAll { $0 < t - 1 }
        sollAbtasten(t)
        // Gezeigten Puffer einen halben Takt nach dem Takt lesen, auf eigener Warteschlange (Lauf AL im Vollbild): der
        // Renderer tauscht ihn rund 1 ms nach dem Takt, genau dann rief der Display-Link; die Abtastung sah das neue
        // Bild mal an diesem, mal am naechsten Takt (Takte "3 1" statt "2 2", Streuung 5,75 ms bei 50 Hz)
        let periode = l.targetTimestamp - l.timestamp
        if Self.pixelZaehlen, !Ruckelprotokoll.aus("hudpixel"), let engine, !Anzeigemodus.geteilt.umschaltungLaeuft {
            let verzug = Self.abtastenVerzug ?? (periode > 0.002 && periode < 0.1 ? periode / 2 : 0.004)
            abtaster.plane(t, bis: t + verzug, renderer: engine.displayLayer.sampleBufferRenderer)
        }
        let (ohne, mit) = abtaster.zaehler()
        abtastungenOhneBild = ohne; abtastungenMitBild = mit
        for (ta, kennung) in abtaster.ergebnisse() {
            if kennung != letzteKennung { bilder.append(ta); wechsel.append(ta); versatzMerken(ta) }
            letzteKennung = kennung
        }
        bilder.removeAll { $0 < t - 1 }
        wechsel.removeAll { $0 < t - 5 }
        nachAbtastung(t)
    }

    /// `-hud-abtasten-ms <n>`: den gezeigten Puffer n ms nach dem Takt lesen statt nach einem halben Takt (0: sofort,
    /// wie bis Engine-Sitzung 18)
    nonisolated static let abtastenVerzug: Double? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-hud-abtasten-ms"), i + 1 < a.count, let ms = Double(a[i + 1]) else { return nil }
        return ms / 1000
    }()

    private func nachAbtastung(_ t: CFTimeInterval) {
        let auswerten = t - letzteAuswertung >= 0.25
        if let engine { zeitbasisAuswerten(engine, t, auswerten: auswerten) }
        guard auswerten else { return }
        let dt = letzteAuswertung > 0 ? t - letzteAuswertung : 0
        letzteAuswertung = t
        let abstaende = zip(takte.dropFirst(), takte).map { $0 - $1 }.filter { $0 > 0.003 && $0 < 0.1 }.sorted()
        displayHz = abstaende.count >= 5 ? 1 / abstaende[abstaende.count / 2] : nil
        takteJeSekunde = takte.count
        // Kadenz nur, wenn gespielt wird (im Stand gibt es keine Wechsel)
        if let engine, engine.state == .playing, wechsel.count >= 10 { kadenz = Kadenz.Statistik(wechsel, hz: displayHz) }
        if let engine, engine.state == .playing, sollWechsel.count >= 10, let hz = displayHz {
            soll = SollKadenz(wechsel: sollWechsel, versatz: versatz, hz: hz)
        }
        let spanne = (bilder.last ?? t) - (bilder.first ?? t)
        gezeigtJeSekunde = bilder.count >= 2 && spanne > 0.5 ? Double(bilder.count - 1) / spanne : (bilder.isEmpty ? 0 : nil)
        // Gibt der Renderer kein gezeigtes Bild heraus (in der VM immer, Befund 68af257 nach dem Rueckfall am Mac), ist 0
        // keine Messung: dann nil ("nicht lesbar") statt 0 gezeigter Bilder
        if bilder.isEmpty, abtastungenMitBild == 0, abtastungenOhneBild > 0 { gezeigtJeSekunde = nil }
        // Fehlend (abgeleitet): erwartet = Inhaltsrate (bzw. Zielrate der Glaettung) mal Rate, waehrend gespielt wird
        if let engine, engine.state == .playing, dt > 0, dt < 1, let soll = Self.sollRate(engine) {
            erwartetRest += soll * Double(engine.playbackRate) * dt - Double(bilder.filter { $0 > t - dt }.count)
            if erwartetRest > 1.5 { fehlend += Int(erwartetRest - 0.5); erwartetRest = 0.5 }
            if erwartetRest < -2 { erwartetRest = -2 }
        }
    }

    /// Je Takt: welches Bild nach der Timebase am Zeitstempel des Takts faellig ist (neuestes eingereihtes mit
    /// PTS ≤ Timebase). Wechselt es, ist das der Soll-Takt des Bildes; die Phase sagt, wie knapp vor dem Takt es faellig
    /// wurde (nahe 0 oder nahe einem Takt: dann entscheidet ein Hauch Zittern ueber den Takt).
    private func sollAbtasten(_ t: CFTimeInterval) {
        sollWechsel.removeAll { $0.t < t - 5 }
        versatz.removeAll { $0.t < t - 5 }
        abtastung.append((t, (CACurrentMediaTime() - t) * 1000))
        abtastung.removeAll { $0.t < t - 5 }
        guard let engine, engine.state == .playing, let tb = engine.videoTimebaseSeconds(host: t),
              let pts = engine.videoFramePTS(after: tb - 0.5, upTo: tb).last else { return }
        if let a = sollPTS, pts < a || pts - a > 1 { sollWechsel.removeAll(); versatz.removeAll() }
        if pts != sollPTS { sollWechsel.append((t, pts, tb - pts)); sollPTS = pts }
    }

    /// Gemessener Wechsel bei `t`: dem letzten Soll-Wechsel bis dahin zuordnen (in Takten; der Renderer zeigt nie vor
    /// der Timebase, ein konstanter Versatz ist seine Latenz). Nicht dem naechstgelegenen: bei zwei Takten je Bild und
    /// einem Takt Latenz liegen zwei Soll-Wechsel gleich weit weg.
    private func versatzMerken(_ t: CFTimeInterval) {
        guard let hz = displayHz, hz > 0, let s = sollWechsel.last(where: { $0.t <= t + 0.25 / hz }),
              t - s.t < 0.5 else { return }
        // Abtastung am Soll-Takt: kam der Hauptthread dort frueh dran, sah er das neue Bild vielleicht noch nicht
        let ab = abtastung.min(by: { abs($0.t - s.t) < abs($1.t - s.t) })?.ms ?? -1
        versatz.append((t, Int(((t - s.t) * hz).rounded()), s.phase, ab))
    }

    nonisolated static let alterWeg = ProcessInfo.processInfo.arguments.contains("-hud-pruefsumme")

    nonisolated static func kennung(_ pb: CVPixelBuffer) -> UInt64 {
        // IOSurface und Inhalt: wechselt eins von beiden, ist es ein neues Bild (Pools koennen Flaechen wiederverwenden)
        // Mit IOSurface genuegen Kennung und Seed (der Decoder schreibt jedes Bild hinein, der Seed zaehlt dabei hoch):
        // die Pruefsumme sperrte je Takt die gezeigte Flaeche fuer die CPU, auf dem Hauptthread (Lauf AL, Ruckeln am
        // Mac mit HUD). Ohne IOSurface bleibt die Pruefsumme weniger Pixel.
        if let f = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() {
            let k = UInt64(IOSurfaceGetID(f)) | (UInt64(IOSurfaceGetSeed(f)) << 32)
            // `-hud-pruefsumme`: alter Weg mit Pruefsumme (Vergleich, Lauf AL)
            return alterWeg ? k &* 31 &+ pruefsumme(pb) : k
        }
        return pruefsumme(pb)
    }

    /// Unkomprimierte Formate, deren Speicher man zeilenweise lesen darf (komprimierte Puffer des Hardware-Decoders,
    /// etwa "&8v0", haben keine lesbaren Zeilen)
    nonisolated private static let lesbar: Set<OSType> = [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_32BGRA, kCVPixelFormatType_32ARGB,
    ]

    nonisolated private static func pruefsumme(_ pb: CVPixelBuffer) -> UInt64 {
        guard lesbar.contains(CVPixelBufferGetPixelFormatType(pb)) else { return 0 }
        let planar = CVPixelBufferIsPlanar(pb)
        if planar, CVPixelBufferGetPlaneCount(pb) < 1 { return 0 }
        guard CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return 0 }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let basis = planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb) else { return 0 }
        let zeile = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        let hoehe = planar ? CVPixelBufferGetHeightOfPlane(pb, 0) : CVPixelBufferGetHeight(pb)
        let breite = (planar ? CVPixelBufferGetWidthOfPlane(pb, 0) : CVPixelBufferGetWidth(pb)) * (planar ? 1 : 4)
        // Nur innerhalb der sichtbaren Breite lesen (nicht im Zeilenrest), und nur, wenn die Zahlen zusammenpassen
        guard zeile > 0, hoehe > 16, breite > 16, breite <= zeile else { return 0 }
        if let f = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue(), IOSurfaceGetAllocSize(f) < zeile * hoehe { return 0 }
        var h: UInt64 = 1469598103934665603
        let p = basis.assumingMemoryBound(to: UInt8.self)
        for i in 0..<256 {
            let y = (hoehe * (i % 16 + 1)) / 17, x = (breite * (i / 16 + 1)) / 17
            h = (h ^ UInt64(p[y * zeile + x])) &* 1099511628211
        }
        return h
    }

    static func sollRate(_ engine: PlaybackEngine) -> Double? {
        if let z = engine.wandlerZielrate, z > 0 { return z }
        if let z = engine.zeilensprungAusgaberate, z > 0 { return z }
        return engine.videoFormat?.frameRate
    }

    /// Ziel fuer den Display-Link (NSObject, haelt die Messung nur schwach)
    @MainActor private final class Takt: NSObject {
        let f: @MainActor (CADisplayLink) -> Void
        init(_ f: @escaping @MainActor (CADisplayLink) -> Void) { self.f = f }
        @objc func feuer(_ l: CADisplayLink) { f(l) }
    }
}

/// Liest den gezeigten Puffer des Renderers zu einer festen Zeit nach dem Takt, abseits des Hauptthreads (dessen
/// Verspaetung verschob sonst die Abtastung). Ergebnis: je Takt die Kennung des gezeigten Bildes, in Reihenfolge.
final class PixelAbtaster: @unchecked Sendable {
    private let schlange = DispatchQueue(label: "hud.abtastung", qos: .userInteractive)
    private let lock = NSLock()
    private var fertig: [(t: CFTimeInterval, kennung: UInt64)] = []
    private var ohneBild: [CFTimeInterval] = []
    private var mitBild: [CFTimeInterval] = []

    /// Fuer den Takt `t` zur Medienzeit `bis` lesen
    func plane(_ t: CFTimeInterval, bis: CFTimeInterval, renderer: AVSampleBufferVideoRenderer) {
        nonisolated(unsafe) let r = renderer
        let verzug = max(0, bis - CACurrentMediaTime())
        schlange.asyncAfter(deadline: .now() + verzug) { [weak self] in
            guard let self else { return }
            guard let pb = r.displayedPixelBuffer() else {
                self.lock.withLock { self.ohneBild.append(t); self.ohneBild.removeAll { $0 < t - 1 } }
                return
            }
            self.lock.withLock { self.mitBild.append(t); self.mitBild.removeAll { $0 < t - 1 } }
            // Der Renderer gibt je Aufruf ein neues Puffer-Objekt heraus; ein neues Bild erkennt man an der IOSurface
            // dahinter (der Decoder-Pool wechselt sie je Bild), ohne IOSurface an einer Pruefsumme weniger Pixel.
            let k = HUDMessung.kennung(pb)
            self.lock.withLock { self.fertig.append((t, k)); if self.fertig.count > 240 { self.fertig.removeFirst(120) } }
        }
    }

    /// Abtastungen der letzten Sekunde ohne und mit Bild
    func zaehler() -> (ohne: Int, mit: Int) { lock.withLock { (ohneBild.count, mitBild.count) } }

    /// Fertige Abtastungen (nach Takt sortiert) abholen
    func ergebnisse() -> [(t: CFTimeInterval, kennung: UInt64)] {
        lock.withLock { let f = fertig.sorted { $0.t < $1.t }; fertig.removeAll(); return f }
    }
}

/// Soll-Kadenz aus der Timebase und wie die gemessenen Wechsel davon abweichen (letzte 5 s)
struct SollKadenz {
    /// Kadenz, wie sie nach der Timebase sein muesste (Takte, an denen ein neues Bild faellig wurde)
    let statistik: Kadenz.Statistik
    /// Gemessener Wechsel minus Soll in Takten, haeufigste zuerst ("0:118 1:2"; konstant ist Latenz, Streuung nicht)
    let versatz: String
    /// Kleinster Abstand eines Faelligwerdens zur Taktgrenze in ms (nahe 0: Zittern der Timebase entscheidet)
    let grenzeMinMs: Double
    /// Mittlerer Abstand zur Taktgrenze in ms
    let grenzeMittelMs: Double
    /// Gemessene Wechsel, die vom haeufigsten Versatz abweichen: Versatz in Takten und Phase in ms (die letzten acht)
    let abweichend: [(takte: Int, phaseMs: Double, abtastMs: Double)]
    /// Anteil der abweichenden Wechsel
    let abweichendAnteil: Double

    /// Abtastung am Soll-Takt (ms nach dem Zeitstempel), Mittel fuer passende und fuer abweichende Wechsel
    let abtastPassendMs: Double
    let abtastAbweichendMs: Double

    init(wechsel: [(t: CFTimeInterval, pts: Double, phase: Double)], versatz v: [(t: CFTimeInterval, takte: Int, phase: Double, abtastMs: Double)], hz: Double) {
        statistik = Kadenz.Statistik(wechsel.map(\.t), hz: hz)
        let periode = 1 / hz
        // Abstand zur Grenze: Phase ist die Zeit, die das Bild am Takt schon faellig war (0 … eine Periode)
        let abstand = wechsel.map { w -> Double in let p = w.phase.truncatingRemainder(dividingBy: periode); return min(abs(p), abs(periode - p)) * 1000 }
        grenzeMinMs = abstand.min() ?? 0
        grenzeMittelMs = abstand.isEmpty ? 0 : abstand.reduce(0, +) / Double(abstand.count)
        var h: [Int: Int] = [:]
        for x in v { h[x.takte, default: 0] += 1 }
        let sortiert = h.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        versatz = sortiert.map { "\($0.key):\($0.value)" }.joined(separator: " ")
        let modus = sortiert.first?.key ?? 0
        let ab = v.filter { $0.takte != modus }
        abweichend = ab.suffix(8).map { ($0.takte - modus, $0.phase * 1000, $0.abtastMs) }
        abweichendAnteil = v.isEmpty ? 0 : Double(ab.count) / Double(v.count)
        func mittel(_ x: [Double]) -> Double { x.isEmpty ? -1 : x.reduce(0, +) / Double(x.count) }
        abtastPassendMs = mittel(v.filter { $0.takte == modus }.map(\.abtastMs))
        abtastAbweichendMs = mittel(ab.map(\.abtastMs))
    }
}

/// Stand des HUD als Zahlen (fuer die Steuerung) und als Zeilen (fuer die Einblendung)
struct HUDStand {
    var werte: [String: JSONWert] = [:]
    var zeilen: [(String, String)] = []

    @MainActor static func lies(_ engine: PlaybackEngine, _ d: PlaybackDiagnostics?) -> HUDStand {
        let m = HUDMessung.geteilt
        let a = Anzeigemodus.geteilt.stand().objekt ?? [:]
        var s = HUDStand()
        var w: [String: JSONWert] = [:]
        func k(_ x: Double, _ n: Int = 2) -> String { String(format: "%.\(n)f", x).replacingOccurrences(of: ".", with: ",") }

        // Ausgabe
        var aus: [String] = []
        if let hz = m.displayHz {
            w["ausgabe_hz_gemessen"] = .zahl((hz * 100).rounded() / 100)
            aus.append("\(k(hz)) Hz gemessen (Display-Takt, Median 1 s)")
        } else {
            aus.append(m.laeuft ? "Hz: misst …" : "Hz: Messung aus")
        }
        var meldet: [String] = []
        if case .objekt(let mo)? = a["modus"], let b = mo["breite"]?.ganz, let h = mo["hoehe"]?.ganz {
            meldet.append("\(b)×\(h)")
            w["display_modus"] = .text("\(b)x\(h)")
        }
        if let mx = a["max_bilder_s"]?.ganz {
            meldet.append("max \(mx) Bilder/s")
            w["display_max_bilder_s"] = .ganz(mx)
        }
        aus.append("Display meldet " + (meldet.isEmpty ? "nichts" : meldet.joined(separator: ", ")))
        #if os(tvOS)
        var kr: [String] = []
        if case .objekt(let ko)? = a["kriterien"], let r = ko["bildrate"]?.zahl, let dy = ko["dynamik"]?.text {
            kr.append("Kriterien \(k(r, 3)) \(dy.uppercased()) gesetzt")
        } else {
            kr.append("Kriterien keine")
        }
        kr.append("Umschaltung \(a["umschaltung_laeuft"]?.bool == true ? "laeuft" : "nein")")
        kr.append("Anpassen \(a["anpassen_erlaubt"]?.bool == true ? "an" : "aus")")
        aus.append(kr.joined(separator: " · "))
        w["kriterien_gesetzt"] = a["kriterien_gesetzt"] ?? .bool(false)
        w["umschaltung_laeuft"] = a["umschaltung_laeuft"] ?? .bool(false)
        w["anpassen_erlaubt"] = a["anpassen_erlaubt"] ?? .bool(false)
        aus.append("HDMI-Modus selbst: nicht lesbar (kein API)")
        #endif
        w["hdmi_lesbar"] = .bool(false)
        let ba = BildrateAnpassen.geteilt
        var bz = "Bildrate anpassen \(BildrateAnpassen.eingeschaltet ? "an" : "aus")"
        if let z = ba.ziel { bz += " · Ziel \(k(z, 3)) Hz" }
        if let hz = m.displayHz, let i = HUDMessung.sollRate(engine) {
            let q = hz / i
            bz += " · \(k(q, 2)) Takte je Bild" + (abs(q - q.rounded()) < q * 0.005 ? " (passt)" : " (passt nicht)")
            w["takte_je_bild"] = .zahl((q * 100).rounded() / 100)
        }
        aus.append(bz + " · \(ba.grund)")
        w["bildrate_anpassen"] = .bool(BildrateAnpassen.eingeschaltet)
        if let z = ba.ziel { w["bildrate_ziel_hz"] = .zahl((z * 1000).rounded() / 1000) }
        s.zeilen.append(("AUSGABE", aus.joined(separator: "\n")))

        // Video
        var vid: [String] = []
        let inhalt = engine.videoFormat?.frameRate
        var v1: [String] = []
        if let inhalt {
            v1.append("Inhalt \(k(inhalt, 3))/s (Strom)")
            w["inhalt_bilder_s"] = .zahl((inhalt * 1000).rounded() / 1000)
        }
        if let f = m.faelligJeSekunde {
            v1.append("faellig \(k(f, 2))/s (Timebase)")
            w["faellig_bilder_s"] = .zahl((f * 100).rounded() / 100)
        }
        if let c = m.konsumiertJeSekunde {
            v1.append("verbraucht \(k(c, 2))/s (eingereiht − ausstehend)")
            w["verbraucht_bilder_s"] = .zahl((c * 100).rounded() / 100)
        }
        if !v1.isEmpty { vid.append(v1.joined(separator: " · ")) }
        // Renderer selbst (AVVideoPerformanceMetrics): die massgebliche Zahl gezeigter und verworfener Bilder
        if let g = m.rendererGezeigtJeSekunde, let v = m.rendererVerworfenJeSekunde {
            // totalNumberOfFrames laeuft der Anzeige voraus (zaehlt Bilder beim Eintritt, am Geraet 26,9/s bei 23,98 Hz):
            // als Zaehler "angenommen", massgeblich ist "verworfen"
            _ = g
            var r = "Renderer angenommen \(m.rendererGezeigt ?? 0) · verworfen \(m.rendererVerworfen ?? 0)"
            if v > 0 { r += " (\(k(v, 1))/s)" }
            if let b = m.rendererBeschaedigt, b > 0 { r += " · beschaedigt \(b)" }
            vid.append(r + " (Renderer)")
            w["renderer_angenommen_bilder_s"] = .zahl((g * 100).rounded() / 100)
            w["renderer_verworfen_bilder_s"] = .zahl((v * 10).rounded() / 10)
        } else {
            vid.append(m.rendererVerfuegbar == false ? "Renderer: keine Zaehler" : "Renderer: misst …")
        }
        if let n = m.rendererVerworfen { w["renderer_verworfen"] = .ganz(n) }
        if let n = m.rendererGezeigt { w["renderer_angenommen"] = .ganz(n) }
        if let b = m.rendererBeschaedigt { w["renderer_beschaedigt"] = .ganz(b) }
        if let d = m.rendererVerzoegerung { w["renderer_verzoegerung_s"] = .zahl((d * 1000).rounded() / 1000) }
        if let a = m.rendererVerfuegbar { w["renderer_zaehler"] = .bool(a) }
        var v3: [String] = []
        if HUDMessung.pixelZaehlen {
            w["abtastungen_ohne_bild_s"] = .ganz(m.abtastungenOhneBild)
            w["abtastungen_mit_bild_s"] = .ganz(m.abtastungenMitBild)
        }
        if HUDMessung.pixelZaehlen, m.gezeigtJeSekunde == nil, m.abtastungenOhneBild > 0, m.abtastungenMitBild == 0 {
            v3.append("Pixel: nicht lesbar (Renderer gibt kein gezeigtes Bild heraus)")
            w["gezeigt_lesbar"] = .bool(false)
        }
        if HUDMessung.pixelZaehlen, let g = m.gezeigtJeSekunde {
            w["gezeigt_lesbar"] = .bool(true)
            // Abgetastet je Display-Takt: verpasste Takte (Hauptthread) lassen Bilder aus, dann nur untere Grenze.
            // Bei Takt ≈ Inhaltsrate (24-Hz-Ausgabe) faellt auf jeden Takt genau ein Bild; liegt der Takt am Wechsel,
            // sieht er zweimal dasselbe und verpasst das naechste (Aliasing): dann zaehlt der Pixelwert zu wenig.
            let luecke = (m.displayHz ?? 0) > 0 && Double(m.takteJeSekunde) < (m.displayHz ?? 0) * 0.9
            let alias = inhalt.map { abs((m.displayHz ?? 0) - $0) < 1.5 } ?? false
            v3.append("Pixel \(luecke ? "≥" : "")\(k(g, 1))/s\(alias ? " (Takt ≈ Inhalt, unzuverlaessig)" : " (je Takt)")")
            w["gezeigt_bilder_s"] = .zahl((g * 10).rounded() / 10)
            w["gezeigt_untergrenze"] = .bool(luecke)
            w["gezeigt_aliasing"] = .bool(alias)
        }
        w["takte_s"] = .ganz(m.takteJeSekunde)
        let spaet = d?.videoLate ?? 0
        w["spaet_eingereiht"] = .ganz(spaet)
        if HUDMessung.pixelZaehlen { w["fehlend_abgeleitet"] = .ganz(m.fehlend) }
        var gl = "Glaettung aus"
        if let ga = d?.glaettungAktiv, ga != "aus" {
            gl = "Glaettung \(ga)" + (engine.wandlerZielrate.map { " → \(k($0))/s" } ?? "")
            // Schnitterkennung: an Schnitten wiederholt der Wandler das alte Bild statt zu mischen
            if let ws = d?.wandler, ws.schnitterkennung {
                gl += " · Schnitte \(ws.schnitteErkannt + ws.helligkeitsspruenge) (wiederholt \(ws.wiederholt), interpoliert \(ws.zwischenbilder))"
            }
            // Quelle, Arbeitsgroesse und Hochskalierung (Auftrag Engine 33: 4K rechnet in 1080p bzw. 720p)
            if let ws = d?.wandler, let a = ws.arbeitsgroesse {
                gl += " · Arbeitsgroesse \(a), Zwischenbilder hochskaliert"
                    + (ws.kompaktMsMittel > 0 ? " (\(k(ws.kompaktMsMittel)) ms)" : "")
            } else if let ws = d?.wandler, let q = ws.quelle {
                gl += " · volle Groesse \(q)"
            }
            // Latenzgrenze: Paare ohne Zwischenbilder, weil der Vorsprung zum Takt nicht reichte; Vorsprung des letzten Paares
            if let ws = d?.wandler {
                gl += " · uebersprungen \(ws.uebersprungenePaare)" + (ws.vorsprungMsLetzter.map { " · Vorsprung \(k($0, 0)) ms" } ?? "")
            }
            // Ruhe nach Rueckfall (Originalrate) und Ursache (Fremdlast, Thermik)
            if d?.glaettungRuht == true {
                gl += " · ruht" + (d?.glaettungNetz?.wiederanlaufInS.map { ", Wiederanlauf in \(k($0, 0)) s" } ?? "")
            }
            if let u = d?.glaettungNetz?.lastUrsache { gl += " · \(u)" }
            // iPhone/iPad: ruht wegen Stromsparmodus oder Akku (Wiederanlauf, wenn der Zustand endet)
            // Schonung (Engine 24): ruht, weil verdeckt, zu heiss oder Strom fehlt; Wiederanlauf, wenn der Grund endet
            if d?.glaettungSchonungRuht == true { gl += " · ruht (\(d?.glaettungSchonungGrund ?? "Schonung"))" }
        } else if let e = d?.glaettungWahl {
            gl = "Glaettung aus" + (e.automatisch ? " (automatisch: \(e.grund))" : "")
        }
        if let e = d?.glaettungWahl, e.automatisch, d?.glaettungAktiv != "aus" { gl += " · automatisch" }
        w["glaettung"] = .text(d?.glaettungAktiv ?? "aus")
        w["glaettung_ruht"] = .bool(d?.glaettungRuht ?? false)
        if let g = d?.glaettungStromGrund { w["glaettung_strom"] = .text(g) }
        w["glaettung_strom_ruht"] = .bool(d?.glaettungStromRuht ?? false)
        if let g = d?.glaettungSchonungGrund { w["glaettung_schonung"] = .text(g) }
        w["glaettung_schonung_ruht"] = .bool(d?.glaettungSchonungRuht ?? false)
        if let t = d?.glaettungSchonung?.thermik { w["thermik"] = .text(t) }
        if let e = d?.glaettungWahl { w["glaettung_wahl"] = .text(e.grund) }
        if let ws = d?.wandler {
            if let q = ws.quelle { w["glaettung_quelle"] = .text(q) }
            if let a = ws.arbeitsgroesse { w["glaettung_arbeitsgroesse"] = .text(a) }
            if let h = ws.hochskalierung { w["glaettung_hochskalierung"] = .text(h) }
        }
        if let z = engine.wandlerZielrate { w["glaettung_zielrate"] = .zahl((z * 1000).rounded() / 1000) }
        if let ws = d?.wandler {
            w["glaettung_schnitte_erkannt"] = .ganz(ws.schnitteErkannt)
            w["glaettung_helligkeitsspruenge"] = .ganz(ws.helligkeitsspruenge)
            w["glaettung_interpoliert"] = .ganz(ws.zwischenbilder)
            w["glaettung_wiederholt"] = .ganz(ws.wiederholt)
            w["glaettung_uebersprungen"] = .ganz(ws.uebersprungenePaare)
            if let v = ws.vorsprungMsLetzter { w["glaettung_vorsprung_ms"] = .zahl(v) }
        }
        v3.append("spaet eingereiht \(spaet)" + (HUDMessung.pixelZaehlen ? " · fehlend \(m.fehlend) (aus Pixel)" : "") + " · \(gl)")
        vid.append(v3.joined(separator: " · "))
        // Start und Spulen (Auftrag Engine 20, Punkt 3): erstes Bild und erstes Zwischenbild nach dem letzten Start
        if let st = d?.wiedergabestart?.last {
            vid.append("Start " + st.kurz)
            if let g = st.gezeigtMs { w["start_bild_ms"] = .zahl(g.rounded()) }
            if let p = st.paarMs { w["start_glatt_ms"] = .zahl(p.rounded()) }
            w["start_aufgesetzt"] = .ganz(st.aufsetzen.count)
        }
        // Kadenz (Pixel je Takt, 5 s): Abstaende der Bildwechsel, Streuung und Muster in Takten der Anzeige
        if let kd = m.kadenz {
            var z = "Kadenz \(k(kd.mittelMs, 1)) ms ± \(k(kd.streuungMs, 1)) (\(k(kd.kleinsterMs, 1))–\(k(kd.groessterMs, 1)))"
            if !kd.muster.isEmpty { z += " · Takte \(kd.muster)" }
            vid.append(z + (kd.gleichmaessig(hz: m.displayHz ?? 0) ? " · gleichmäßig" : " · ungleichmäßig"))
            w["kadenz_mittel_ms"] = .zahl((kd.mittelMs * 100).rounded() / 100)
            w["kadenz_streuung_ms"] = .zahl((kd.streuungMs * 100).rounded() / 100)
            w["kadenz_kleinster_ms"] = .zahl((kd.kleinsterMs * 100).rounded() / 100)
            w["kadenz_groesster_ms"] = .zahl((kd.groessterMs * 100).rounded() / 100)
            w["kadenz_muster"] = .text(kd.muster)
            w["kadenz_folge"] = .text(kd.folge)
            w["kadenz_bilder_s"] = .zahl((kd.bilderJeSekunde * 100).rounded() / 100)
            w["kadenz_gleichmaessig"] = .bool(kd.gleichmaessig(hz: m.displayHz ?? 0))
        }
        // Soll aus der Timebase: Muster, Versatz der Messung, Abstand zur Taktgrenze (Lauf AL, Restjitter)
        if let s = m.soll {
            vid.append("Soll (Timebase) ± \(k(s.statistik.streuungMs, 1)) ms · Takte \(s.statistik.muster) · Versatz \(s.versatz) · Grenze ≥ \(k(s.grenzeMinMs, 1)) ms")
            w["soll_streuung_ms"] = .zahl((s.statistik.streuungMs * 100).rounded() / 100)
            w["soll_muster"] = .text(s.statistik.muster)
            w["soll_versatz"] = .text(s.versatz)
            w["soll_grenze_min_ms"] = .zahl((s.grenzeMinMs * 100).rounded() / 100)
            w["soll_grenze_mittel_ms"] = .zahl((s.grenzeMittelMs * 100).rounded() / 100)
            w["soll_abweichend_anteil"] = .zahl((s.abweichendAnteil * 1000).rounded() / 1000)
            w["soll_abweichend"] = .liste(s.abweichend.map { .text("\($0.takte > 0 ? "+" : "")\($0.takte) bei Phase \(k($0.phaseMs, 1)) ms, abgetastet \(k($0.abtastMs, 1)) ms") })
            w["soll_abtastung_passend_ms"] = .zahl((s.abtastPassendMs * 100).rounded() / 100)
            w["soll_abtastung_abweichend_ms"] = .zahl((s.abtastAbweichendMs * 100).rounded() / 100)
        }
        // Zeilensprung: erkannt und wie behandelt (eigener Weg der Engine) oder ohne Deinterlacing
        if let z = d?.zeilensprung {
            let modus = z.modus == "video" ? "Video 50i → \(k(z.ausgaberate, 0))p \(z.verfahren.rawValue) (bewegt \(k(z.bewegtAnteil * 100, 1)) %)"
                                           : "Film (Halbbilder aus einem Bild) → \(k(z.ausgaberate, 0))p gewebt"
            vid.append("Zeilensprung: \(modus) · gekämmt \(z.gekaemmt) · Wechsel \(z.wechsel) · \(k(z.msJeBild, 1)) ms/Bild")
            w["zeilensprung"] = .text(z.modus)
            w["zeilensprung_verfahren"] = .text(z.modus == "video" ? z.verfahren.rawValue : "weben")
            w["zeilensprung_ausgabe_bilder_s"] = .zahl(z.ausgaberate)
        } else if engine.videoFormat?.codecType == kCMVideoCodecType_MPEG2Video {
            vid.append("Zeilensprung: kein eigener Weg (Renderer webt)")
            w["zeilensprung"] = .text("ohne_deinterlacing")
        }
        // Winkel (Blu-ray, DVD): gespielter von allen, letzter Fehler beim Wechsel
        if engine.winkelAnzahl > 1 || engine.winkelFehler != nil {
            vid.append("Winkel \(engine.winkel) von \(engine.winkelAnzahl)" + (engine.winkelFehler.map { " · Fehler: \($0)" } ?? ""))
        }
        w["winkel"] = .ganz(engine.winkel)
        w["winkel_anzahl"] = .ganz(engine.winkelAnzahl)
        s.zeilen.append(("VIDEO", vid.joined(separator: "\n")))

        // Bild
        var bild: [String] = []
        let dyn: String
        if d?.displayedDolbyVision == true { dyn = "Dolby Vision" }
        else if d?.displayedTransfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) { dyn = "HDR10" }
        else if d?.displayedTransfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) { dyn = "HLG" }
        else if d?.displayedPixelFormat != nil { dyn = "SDR" }
        else { dyn = "–" }
        w["dynamik_bild"] = .text(dyn)
        var b1 = "\(dyn) (Bild an der Layer)"
        if let e = a["edr_aktuell"]?.zahl {
            b1 += " · EDR \(k(e)) (System, \(a["hdr_aktiv"]?.bool == true ? "HDR aktiv" : "SDR"))"
            w["edr_aktuell"] = .zahl(e)
        }
        bild.append(b1)
        if let pf = d?.displayedPixelFormat {
            bild.append("\(pf) \(d?.displayedSize ?? "")" + (engine.videoFormat.map { " · Strom \($0.dimensions.width)×\($0.dimensions.height)" } ?? "")
                        + " · Anzeige \(d?.displayedAspect ?? "-")" + (d?.pixelAspect.map { " (Pixel \($0))" } ?? ""))
            w["bildformat"] = .text(pf)
            w["groesse"] = .text(d?.displayedSize ?? "")
            w["seitenverhaeltnis"] = .text(d?.displayedAspect ?? "")
            if let p = d?.pixelAspect { w["pixel_seitenverhaeltnis"] = .text(p) }
        }
        // Geometrie (Befund Apple TV 13, Balken links): Lage der Ebene und Raender in Punkten, Original und Zwischenbild
        if let z = VideoLage.geteilt.hudZeile(gezeigt: d?.displayedGeometrie) {
            bild.append(z)
            w["lage"] = .text(z)
        }
        if let arten = d?.bildGeometrie, !arten.isEmpty {
            let z = arten.map(\.kurz).joined(separator: " · ")
            bild.append(z)
            w["bilder_geometrie"] = .text(z)
        }
        s.zeilen.append(("BILD", bild.joined(separator: "\n")))

        // Ton
        var ton: [String] = []
        // Ohne Ton: Testbetrieb (-ton aus, app.ton_aus) oder Waechter-Stufe 3; das Bild laeuft an der Uhr des Synchronizers
        if let aus = d?.tonAus {
            ton.append(aus)
            w["ton_aus"] = .text(aus)
        }
        if let af = d?.audioFormat {
            ton.append(af + (d?.audioDecoder.map { " · \($0)" } ?? ""))
            w["ton_format"] = .text(af)
            if let dec = d?.audioDecoder { w["ton_decoder"] = .text(dec) }
        }
        let vms = Int(((d?.audioOffset ?? 0) * 1000).rounded())
        w["versatz_ms"] = .ganz(vms)
        var t2 = "Versatz \(vms >= 0 ? "+" : "")\(vms) ms"
        if let v = d?.ahead {
            t2 += " · Vorsprung \(k(v, 1)) s"
            w["vorsprung_s"] = .zahl((v * 10).rounded() / 10)
        }
        ton.append(t2)
        // Tonpuffer und Unterlaeufe (Lauf AG): Puffer gelesen/beim Renderer, Unterlaeufe, Puffern, automatisch geleert
        if let ab = d?.audioBuffer {
            var t3 = "Puffer \(ab.seconds.map { k($0, 1) } ?? "–") s (Renderer \(ab.rendererSeconds.map { k($0, 1) } ?? "–"))"
            t3 += " · Unterläufe \(ab.underruns) · Puffern \(ab.bufferingStops) · geleert \(ab.autoFlushes)"
            let verworfen = (d?.audioBroken ?? 0) + (d?.audioDuplicate ?? 0)
            if ab.late > 0 || verworfen > 0 { t3 += " · spät \(ab.late) · verworfen \(verworfen)" }
            ton.append(t3)
            // Zeitstempel: angeglichen = Container gerundet, an das Ende des vorigen angeschlossen; Sprünge = echte Lücken
            ton.append("Zeitstempel angeglichen \(ab.retimed) (bis \(k(ab.retimeMaxMs, 2)) ms) · Sprünge \(ab.discontinuities)")
            // Eingriffe in den Ton in den letzten 60 s (Spike AC-3): im ruhigen Lauf alle 0
            if let r = d?.tonRegelung {
                let m = { (a: TonRegelung.Art) in r.minute[a.rawValue] ?? 0 }
                ton.append("Eingriffe je min: Rate \(m(.rate)) (Puffern \(r.pufferMinute)) · Takt \(m(.takt)) · Lautstärke \(m(.lautstaerke)) · Versatz \(m(.versatz)) · \(r.algorithmus)")
                w["ton_rate_min"] = .ganz(m(.rate))
                w["ton_takt_min"] = .ganz(m(.takt))
                w["ton_lautstaerke_min"] = .ganz(m(.lautstaerke))
                w["ton_versatz_min"] = .ganz(m(.versatz))
                w["ton_puffern_min"] = .ganz(r.pufferMinute)
                w["ton_algorithmus"] = .text(r.algorithmus)
            }
            w["ton_angeglichen"] = .ganz(ab.retimed)
            w["ton_spruenge"] = .ganz(ab.discontinuities)
            if let s = ab.seconds { w["tonpuffer_s"] = .zahl((s * 10).rounded() / 10) }
            w["ton_unterlaeufe"] = .ganz(ab.underruns)
            w["ton_spaet"] = .ganz(ab.late)
            w["ton_geleert"] = .ganz(ab.autoFlushes)
            w["puffern"] = .ganz(ab.bufferingStops)
        }
        if let io = d?.io, io.waitsLastMinute > 0 {
            ton.append("Netz \(io.waitsLastMinute)× gewartet, \(Int(io.waitMsLastMinute)) ms in 60 s (längste \(Int(io.longestWaitMsLastMinute)) ms)")
        }
        w["netz_wartezeiten_min"] = .ganz(d?.io?.waitsLastMinute ?? 0)
        w["netz_wartezeit_ms_min"] = .ganz(Int(d?.io?.waitMsLastMinute ?? 0))
        if let z = ServerLastWaechter.geteilt.hudZeile { ton.append("Server " + z) }
        // Verbindungs-Waechter: Zustand und Probenweg (GET /gesundheit, aeltere Server GET /server)
        if let v = VerbindungsWaechter.geteilt {
            let weg = v.probenweg == .server ? "/server" : "/gesundheit"
            ton.append("Verbindung \(v.zustand.rawValue) · Probe \(weg)" + (v.getrennt ? " · Versuch \(v.versuche)" : ""))
            w["verbindung"] = .text(v.zustand.rawValue)
            w["verbindung_probe"] = .text(weg)
        }
        w["server_last_hoch"] = .bool(ServerLastWaechter.geteilt.hoch)
        s.zeilen.append(("TON", ton.joined(separator: "\n")))
        // Untertitel: Bildspuren aus dem eigenen Dekoder oder als Bilder vom Server (Zeitplan, geladen, im Flug)
        if let n = engine.selectedSubtitleTrack, let t = engine.tracks.first(where: { $0.number == n }) {
            var ut = "#\(n) \(t.codec) \(t.language)"
            if let q = d?.subtitleSource { ut += " · \(q)" }
            // Erkannt (untertitel_erkennen): der Text kommt aus der Texterkennung des Servers, nicht von der Disc
            if t.isRecognized { ut += " · erkannt" }
            w["untertitel_erkannt"] = .bool(t.isRecognized)
            if let b = d?.serverSubtitles {
                ut += "\nZeitplan \(b.zeitplan) · \(b.eintraege) Bilder · geladen \(b.bilderGeladen) (\(b.bytes / 1024) KB) · im Flug \(b.imFlug)/\(b.hoechstensImFlug)"
                    + " · Speicher \(b.zwischenspeicher) · verpasst \(b.verpasst)" + (b.fehler > 0 ? " · Fehler \(b.fehler)" : "")
                w["untertitel_bilder_geladen"] = .ganz(b.bilderGeladen)
                w["untertitel_bilder_im_flug_max"] = .ganz(b.hoechstensImFlug)
                w["untertitel_bilder_verpasst"] = .ganz(b.verpasst)
                if let p = b.wirdGelesenProzent { w["untertitel_wird_gelesen_prozent"] = .ganz(p) }
                w["untertitel_wird_gelesen_anfragen"] = .ganz(b.wirdGelesenAnfragen)
            }
            if let r = d?.subtitleImage { ut += "\nBild \(r)" }
            w["untertitel_quelle"] = d?.subtitleSource.map { .text($0) } ?? .null
            s.zeilen.append(("UNTERTITEL", ut))
        }
        if let f = d?.feederFailure ?? d?.videoRendererError ?? d?.audioRendererError { s.zeilen.append(("FEHLER", f)) }
        // Fluessigkeit der Oberflaeche (Rollen der Mediathek, gemessen); erst nach dem ersten Rollen
        if let z = Fluessigkeit.geteilt.hudZeile() { s.zeilen.append(("OBERFLÄCHE", z)) }
        // Letzter Sprung (Doppeltipp, Touchflaeche, Pfeiltaste), solange er frisch ist
        if let l = Touchspulen.geteilt.letzterSprung, Date().timeIntervalSince(l.um) < 30 {
            let vor = Int(Date().timeIntervalSince(l.um).rounded())
            s.zeilen.append(("SPRUNG", Touchspulen.text(l.stand) + " vor \(vor) s"))
            w["sprung"] = .objekt(["sekunden": .ganz(l.stand.richtung * l.stand.sekunden), "geste": .text(l.stand.geste), "vor_s": .ganz(vor)])
        }
        s.werte = w
        return s
    }
}

/// Die Einblendung: oben links, monospaced, halbtransparent, ohne Fokus und ohne Treffer
struct DiagnoseHUD: View {
    /// Fuer die tvOS-Geste (VideoEbene): schaltet AppEinstellungen.hud; gesetzt beim Start der App
    static var umschalten: @MainActor () -> Void = {}

    @Environment(PlaybackEngine.self) private var engine
    @State private var d: PlaybackDiagnostics?
    @State private var stand = HUDStand()

    var body: some View {
        einblendung.task { await messen() }
    }

    private func messen() async {
        HUDMessung.geteilt.start(engine)
        defer { HUDMessung.geteilt.ende() }
        while !Task.isCancelled {
            d = await engine.diagnostics()
            await HUDMessung.geteilt.rendererAbfragen()
            Ruckelprotokoll.geteilt.renderer(verworfen: HUDMessung.geteilt.rendererVerworfen, warteschlange: d?.videoQueued,
                                             position: engine.currentTime)
            stand = HUDStand.lies(engine, d)
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private var einblendung: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let d {
                Text(verbatim: "\(d.state) · \(Zeit.text(d.time)) / \(Zeit.text(d.duration)) · Rate \(d.rate)")
                    .foregroundStyle(.white.opacity(0.7))
            }
            ForEach(stand.zeilen, id: \.0) { z in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: z.0).foregroundStyle(z.0 == "FEHLER" ? Color.fehler : .yellow).frame(width: Self.spalte, alignment: .leading)
                    Text(verbatim: z.1)
                }
            }
        }
        .font(Self.schrift)
        .foregroundStyle(.white)
        .padding(10)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        .environment(\.colorScheme, .dark)
        // Lange Zeilen umbrechen statt die Einblendung breiter als den Bildschirm zu machen (Befund Apple TV 13)
        .fixedSize(horizontal: false, vertical: true)
        .focusable(false)
        .allowsHitTesting(false)
        .kennung("diagnose")
    }

    #if os(tvOS)
    static let rand: CGFloat = 40
    static let unterLeiste: CGFloat = 110
    static let schrift = Font.system(size: 20, design: .monospaced)
    static let spalte: CGFloat = 100
    #else
    static let rand: CGFloat = 12
    static let unterLeiste: CGFloat = 56
    static let schrift = Font.system(size: 11, design: .monospaced)
    static let spalte: CGFloat = 58
    #endif
}
