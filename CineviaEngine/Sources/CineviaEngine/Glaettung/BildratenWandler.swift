import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import VideoToolbox

/// Bewegungsglaettung (Spike 7): aus, oder welche Konfiguration des VideoToolbox-Frame-Prozessors.
/// - `niedrigeLatenz`: `VTLowLatencyFrameInterpolationConfiguration` (macOS/iOS/tvOS 26; Ausgabe 8 Bit 4:2:0)
/// - `hoheQualitaet`: `VTFrameRateConversionConfiguration` (macOS 15.4 / iOS 26, nicht tvOS; Ausgabe RGBA Half-Float)
public enum Glaettung: String, Sendable, CaseIterable, Codable {
    case aus, niedrigeLatenz, hoheQualitaet
}

public enum GlaettungFehler: Error, CustomStringConvertible {
    case nichtVerfuegbar(String)
    case konfiguration(String)
    case decoder(OSStatus)
    case prozessor(String)
    case quelleSchnellGenug(Double)
    /// Der zweite Weg dekodiert selbst; die RPU ginge verloren (Profil 5 haette falsche Farben).
    case dolbyVision(String)

    public var description: String {
        switch self {
        case let .nichtVerfuegbar(s): "Glaettung nicht verfuegbar: \(s)"
        case let .konfiguration(s): "Glaettung: Konfiguration abgelehnt: \(s)"
        case let .decoder(st): "Glaettung: VTDecompressionSession \(st) (\(DecoderProbe.name(of: st)))"
        case let .prozessor(s): "Glaettung: Frame-Prozessor: \(s)"
        case let .quelleSchnellGenug(fps): String(format: "Glaettung: Quelle hat schon %.2f fps", fps)
        case let .dolbyVision(s): "Glaettung: nicht mit \(s)"
        }
    }
}

/// Zweiter Videoweg: eigene VTDecompressionSession -> CVPixelBuffer (Farbattachments bleiben) -> Frame-Prozessor erzeugt
/// Zwischenbilder auf einem festen Ausgaberaster (z. B. 59,94 fps) -> unkomprimierte CMSampleBuffer in PTS-Reihenfolge
/// fuer den Video-Renderer. Der Takt kommt weiter vom Synchronizer; der Wandler setzt nur die PTS.
///
/// Ablauf je Bild: `submit` (komprimiert, Decodierreihenfolge) -> Decoder-Callback -> Sortierpuffer nach PTS ->
/// Paar (vorheriges, aktuelles) -> Rasterzeiten im Intervall: Phase nahe 0 = Quellbild durchreichen, sonst
/// Zwischenbild -> Ergebnisse je Paar in Reihenfolge -> `dequeue` durch den Feeder, wenn der Renderer bereit ist.
public final class BildratenWandler: @unchecked Sendable {
    public struct Statistik: Sendable, Codable {
        public var modus = ""
        public var ausgabeFormat = ""
        public var decoderFormat = ""
        /// Arbeitsgroesse des Prozessors, wenn kleiner als die Quelle (niedrigeLatenz auf dem iPad M1: "1280x720 statt
        /// 1920x1080"); nil: Quellgroesse
        public var arbeitsgroesse: String?
        /// Quellgroesse ("3840x2160") und, in Arbeitsgroesse, wie die Zwischenbilder zurueck auf die Quellgroesse kommen
        /// ("1280x720 -> 3840x2160, VTPixelTransferSession wie die Ausgabestufe")
        public var quelle: String?
        public var hochskalierung: String?
        /// Speicherrahmen nach Bildgroesse (Auftrag Engine 33): Ausgabebilder im Wandler und Vorlauf beim Renderer
        public var ausgabeGrenze = 0
        public var vorlaufMs = 0.0
        public var bildMB = 0.0
        /// Zeit je Paar wie die Probe sie fuer die Zeilen "2160p@…" misst: Prozessor plus Verkleinern (ein Bild) plus
        /// Hochskalieren (Zwischenbilder je Aufruf); nil ohne Arbeitsgroesse
        public var msJePaarMitSkalierung: Double?
        /// Bilddauer der Ausgabe in Sekunden und daraus die Zielrate
        public var zielBilddauer = 0.0
        public var zielrate: Double { zielBilddauer > 0 ? 1 / zielBilddauer : 0 }
        public var eingereicht = 0
        public var dekodiert = 0
        public var decoderFehler = 0
        /// Bilder ohne Referenz nach dem Spulen (RASL hinter einem CRA, -17694); die Display-Layer verwirft sie stillschweigend
        public var referenzFehlt = 0
        /// Bilder, die den Sortierpuffer zu spaet verliessen (PTS kleiner als schon ausgegeben): verworfen
        public var zuSpaet = 0
        public var durchgereicht = 0
        public var zwischenbilder = 0
        public var ausgegeben = 0
        public var prozessorAufrufe = 0
        public var prozessorFehler = 0
        public var letzterFehler: String?
        /// Formatbeschreibungen neu gebaut, weil die gemerkte nicht mehr zum Bild passte (andere PAR, Apertur, Farbe)
        public var formatNeu = 0
        /// Rechenzeit je Prozessor-Aufruf (ein Paar, 1-3 Zwischenbilder), Millisekunden
        public var prozessorMsMittel = 0.0
        public var prozessorMsMax = 0.0
        /// Vom Einreichen des komprimierten Bildes bis zum fertigen Intervall danach (Sortierpuffer + Decoder + Prozessor), ms
        public var latenzMsMittel = 0.0
        public var latenzMsMax = 0.0
        public var wartendAusgabe = 0
        public var wartendPaare = 0
        public var inArbeit = 0
        /// Einrichtung (Decoder + Prozessor-Sitzung) in Millisekunden
        public var einrichtungMs = 0.0
        public var beendet = false
        /// Freie Puffer der Pools abgegeben (`poolsLeeren`): wie oft und zuletzt warum (ruhe, leerlauf)
        public var poolsGeleert = 0
        public var poolsGeleertGrund: String?
        /// Decoder-Pool beim letzten Leeren: "geleert", "nicht erreichbar (Pool ohne IOSurface)" (Software-Decoder im VM:
        /// die Sitzung nennt nicht den Pool, aus dem sie ausgibt), "kein Pool (Status n)" oder "anderer Typ"
        /// (Auftrag Engine 28, Punkt 5); dahinter die Flaechen des Decoders vor und nach dem Leeren und, wenn keine ging,
        /// "der Decoder haelt sie" (Befund 11, Apple TV: 16 -> 16 Flaechen, 47,9 MB; frei heisst nur "nicht in Gebrauch")
        public var decoderPoolLeeren: String?
        /// Schnitterkennung (Schnitterkennung.swift): Paare, an denen ein Schnitt bzw. ein harter Helligkeitssprung erkannt
        /// wurde, Paare im Nachlauf der Hysterese, und Ausgabebilder, die dort das alte Bild wiederholen statt zu mischen
        public var schnitteErkannt = 0
        public var helligkeitsspruenge = 0
        public var nachlauf = 0
        public var wiederholt = 0
        /// Bilder ohne lesbare Signatur (Format) und Zeit je Signatur in Mikrosekunden
        public var ohneSignatur = 0
        public var signaturUsMittel = 0.0
        /// Laengste Signatur in Mikrosekunden (eigene Warteschlange, nicht im Dekoder-Callback)
        public var signaturUsMax = 0.0
        /// Darstellungszeit des letzten Schnitts und sein Wert (Bildvergleich.wert) mit dem Median davor
        public var letzterSchnittS: Double?
        public var letzterSchnittWert: Double?
        public var letzterSchnittMedian: Double?
        public var schnitterkennung = true
        /// Latenzgrenze (Befund 36bca63: der Wandler fiel in 7,5 Minuten von 140 auf 800 ms zurueck, der Renderer verwarf
        /// 28/s): Paare ohne Zwischenbilder, weil der Vorsprung zum Takt fuer einen Prozessor-Aufruf nicht reichte, die
        /// Ausgabebilder dort (altes Bild auf dem Raster wiederholt), wie oft das Aufholen begann, und der Vorsprung des
        /// letzten Paares und der kleinste (ms, erste Zwischenzeit gegen den Takt der Wiedergabe)
        public var uebersprungenePaare = 0
        public var uebersprungeneBilder = 0
        public var aufholPhasen = 0
        public var vorsprungMsLetzter: Double?
        public var vorsprungMsMin: Double?
        /// Schaetzung der Prozessorzeit je Paar (gleitend), Grundlage der Grenze
        public var prozessorMsSchaetzung = 0.0
        /// Ruhe (Rueckfall durch das Sicherheitsnetz): Quellbilder zu ihrer eigenen Zeit, kein Prozessor; so viele Bilder
        public var ruhe = false
        public var ruheBilder = 0
        /// A/B-Vergleich im Testbetrieb: Zwischenbilder gerade aus (`vergleichAus`), Umschaltungen seit dem Anlegen
        public var vergleichAus = false
        public var vergleichUmschaltungen = 0
        /// Quellbilder ohne Zwischenbild wegen des Vergleichs (nicht in `ruheBilder`: die Automatik wertet deren Anteil)
        public var vergleichBilder = 0
        /// Verlauf alle `profilAbstandS` Sekunden (hoechstens `profilPunkte`): wo die Latenz waechst
        public var verlauf: [Profilpunkt] = []
        /// Prozessor-Spitzen (Befund 671e162: eine einzelne von 485 ms): die letzten `spitzenAnzahl` Aufrufe ueber
        /// `spitzeMs`, mit Art (erster nach Ruhe/Reset, nicht fortlaufend, fortlaufend) und Stand dabei; Anzahl gesamt
        public var spitzen: [Spitze] = []
        public var spitzenGesamt = 0
        /// Aufrufe mit `submissionMode` random (erster nach Reset oder Ruhe, Luecke durch Schnitt oder Aufholen)
        public var nichtFortlaufend = 0
        /// Anlaeufe nach einer Luecke ohne Aufruf (`kaltNachS`: Pause, Ruhe, Puffern)
        public var kaltAnlaeufe = 0
        /// Aufrufe ueber `aufrufGrenzeS` (Befund f657137-2: 6,6 s): aufgegeben, ihr Paar und die folgenden gingen als
        /// Quellbilder hinaus (Notlauf), bis der Aufruf zurueckkam; die Engine schickt den Wandler dann in die Ruhe
        public var ueberfaelligeAufrufe = 0
        public var notlaufPaare = 0
        public var letzterUeberfaelligerAufrufMs: Double?
        /// Speicher je Halter (Auftrag Engine 19 (c)), beim Lesen der Statistik ermittelt
        public var speicher = Speicher()
        /// Kompakte Ausgabe (420v statt RGhA), siehe `KompaktAusgabe`
        public var kompaktAktiv = false
        public var kompaktFormat: String?
        public var kompaktBilder = 0
        public var kompaktMsMittel = 0.0
        public var kompaktMsMax = 0.0
        public var kompaktFehler = 0
        public var kompaktGrund: String?
        /// Kompakter Eingang (Decoder 420v, RGhA erst vor dem Prozessor), siehe `KompaktEingang`
        public var eingangAktiv = false
        public var eingangBilder = 0
        public var eingangWiederverwendet = 0
        public var eingangMsMittel = 0.0
        public var eingangMsMax = 0.0
        public var eingangFehler = 0
        public var eingangGrund: String?
        /// Anlauf nach dem letzten Reset (Start, Spulen; Auftrag Engine 20, Punkt 3)
        public var anlauf = Anlauf()
    }

    /// Anlauf nach `reset()` (oder der Einrichtung): Zeiten in ms seit dem Reset. Mit `anlaufQuelle` gibt der Wandler die
    /// ersten Paare als Quellbilder zu ihrer Zeit aus (wie in der Ruhe) und waermt den Prozessor nebenher mit einem
    /// Aufruf an, dessen Ergebnis verworfen wird; erst danach rechnet er Zwischenbilder. So wartet das erste Bild nicht
    /// auf den ersten (kalten) Prozessor-Aufruf.
    public struct Anlauf: Sendable, Codable, Equatable {
        /// "quelle" (Quellbilder bis zum Ende des Vorwaermens) oder "sofort" (gleich Zwischenbilder)
        public var modus = ""
        /// `systemUptime` beim Reset (Bezug fuer die Zeiten unten)
        public var resetUptime = 0.0
        /// Versteckte Bilder (vom Schluesselbild bis zum Ziel), dekodiert vor dem ersten sichtbaren
        public var versteckt = 0
        public var erstesDekodiertMs: Double?
        /// Erstes Bild an den Feeder (dequeue) und seine PTS
        public var ersteAusgabeMs: Double?
        public var ersteAusgabePTS: Double?
        /// Quellbilder, die im Anlauf ohne Zwischenbilder durchgingen
        public var quellbilder = 0
        /// Ab hier warteten die Paare auf das Ende des Vorwaermens (`anlaufWarten`), statt als Quellbilder hinauszugehen
        public var wartenAbMs: Double?
        /// Anlauf ohne Reset, weil der Prozessor kalt ist (`kaltNachS` ohne Aufruf: Pause, Ruhe, Puffern): Luecke in s
        public var nachLueckeS: Double?
        /// Erster Prozessor-Aufruf nach dem Reset (Vorwaermen oder erstes Paar): Beginn, Dauer
        public var ersterAufrufBeginnMs: Double?
        public var ersterAufrufMs: Double?
        public var ersterAufrufFehler: String?
        /// Erstes Zwischenbild an den Feeder und seine PTS
        public var erstesZwischenbildMs: Double?
        public var erstesZwischenbildPTS: Double?
    }

    /// Ein Prozessor-Aufruf ueber `spitzeMs`
    public struct Spitze: Sendable, Codable {
        /// Sekunden seit dem Einrichten, PTS des Paars
        public var t = 0.0
        public var pts = 0.0
        public var ms = 0.0
        /// "nach_ruhe", "nach_reset", "nicht_fortlaufend", "fortlaufend"
        public var art = ""
        public var vorsprungMs: Double?
        public var wartendAusgabe = 0
        public var speicherMB = 0.0
    }

    /// Wer haelt die Bildpuffer? Je Halter Anzahl und MB (IOSurface-Groesse); ein Puffer, der an mehreren Stellen haengt,
    /// zaehlt in `eindeutigMB` einmal. `restMB` = Prozess - Grund - eindeutig: Prozessor intern, freie Puffer in den Pools
    /// (Decoder, Ziel, kompakt), Decoder intern, alles andere der App seit dem Einrichten.
    public struct Speicher: Sendable, Codable {
        public struct Halter: Sendable, Codable {
            public var name = ""
            public var anzahl = 0
            public var mb = 0.0
            public var formate = ""
            /// Nur Pools: davon frei im Pool (lebt, niemand haelt den Puffer) und Neuanlagen seit dem Einrichten
            public var frei = 0
            public var freiMB = 0.0
            public var neu = 0
            /// Nur eigene Pools (Engine 24, Punkt 3): davon fluechtig gesetzt (zaehlen nicht im Fussabdruck)
            public var fluechtig = 0
            public var fluechtigMB = 0.0
        }
        public var prozessMB = 0.0
        /// Prozess vor dem Einrichten des Wandlers und Zuwachs durch das Einrichten (Decoder, Prozessor-Sitzung)
        public var grundMB = 0.0
        public var einrichtungMB = 0.0
        public var halter: [Halter] = []
        public var eindeutigAnzahl = 0
        public var eindeutigMB = 0.0
        public var restMB = 0.0
        /// Pools im Fluss (`PoolZaehler`): verschiedene IOSurfaces der letzten 10 s je Pool (decoder, eingang, ziel,
        /// kompakt), belegt oder frei; mit den Haltern vereinigt (jede Flaeche einmal) und der Rest ohne sie
        public var pools: [Halter] = []
        public var mitPoolsMB = 0.0
        public var restOhnePoolsMB = 0.0
        /// Freie Puffer fluechtig (Engine 24, Punkt 3, `GLAETTUNG_POOL_FLUECHTIG`): an, jetzt fluechtig in MB, Wechsel
        /// fluechtig gesetzt, beim Herausholen wieder fest, davon vom Kernel geleert
        public var poolsFluechtigAn = false
        public var poolsFluechtigMB = 0.0
        public var fluechtigGesetzt = 0
        public var fluechtigFest = 0
        public var fluechtigGeleert = 0
        /// Speicher des Prozesses je Bereich (Ledger und Regionen nach Tag, `SpeicherBereiche`); nur in `statistik`
        public var bereiche: SpeicherBereiche?
    }

    /// Ein Punkt im Verlauf: Zahlen des Abschnitts seit dem vorigen Punkt und Stand der Warteschlangen
    public struct Profilpunkt: Sendable, Codable {
        /// Sekunden seit dem Einrichten des Wandlers
        public var t: Double
        public var paare = 0
        public var interpoliert = 0
        public var uebersprungen = 0
        /// Quellbilder in Ruhe (Originalrate, Rueckfall des Sicherheitsnetzes)
        public var ruhe = 0
        public var prozessorMsMittel = 0.0
        public var prozessorMsMax = 0.0
        public var latenzMsMittel = 0.0
        public var signaturUsMittel = 0.0
        /// Kleinster Vorsprung zum Takt im Abschnitt (ms), negativ = hinter dem Takt
        public var vorsprungMsMin: Double?
        public var wartendPaare = 0
        public var wartendAusgabe = 0
        public var decodesInArbeit = 0
        public var sortierpuffer = 0
        /// Speicher des Prozesses (phys_footprint) in MB, davon in Bildpuffern der Glaettung (eindeutig) und Bilder beim Renderer
        public var speicherMB = 0.0
        public var bilderMB = 0.0
        public var rendererBilder = 0
    }

    private struct Bild {
        var buffer: CVPixelBuffer
        /// Fassung fuer die Ausgabe (kompakte Ausgabe), ausserhalb des Locks gewandelt (`fuerAusgabe`); sonst `buffer`
        var ausgabe: CVPixelBuffer
        var pts: CMTime
        var versteckt: Bool
        var eingereicht: Date
        var signatur: Bildsignatur?
    }

    private struct Paar {
        var index: Int
        var a: Bild
        var b: Bild?   // nil: Schluss, nur a durchreichen
        var erstesNachReset: Bool
    }

    /// Ein laufender Prozessor-Aufruf; CoreVideo/CoreMedia-Objekte wandern nur zwischen Prozessor-Callback und lock.
    private struct Auftrag: @unchecked Sendable {
        var paar: Paar
        var ziele: [CVPixelBuffer]
        var zeiten: [CMTime]
        var fertig: [CMSampleBuffer]
    }

    public let modus: Glaettung
    public let format: VideoFormat
    /// Bilddauer der Ausgabe (Raster), z. B. 1001/60000
    public let ausgabeDauer: CMTime
    /// Tiefe des Sortierpuffers (B-Bilder); der Decoder liefert in Decodierreihenfolge
    public let sortiertiefe: Int

    /// Wird nach jedem neuen Ausgabebild gerufen (nicht auf einem bestimmten Thread).
    /// Takt der Wiedergabe: die Engine setzt den Timebase des Synchronizers. Reicht der Vorsprung eines Paares zum Takt
    /// nicht fuer einen Prozessor-Aufruf, wiederholt der Wandler das alte Bild auf dem Raster, bis er aufgeholt hat.
    public var takt: CMTimebase? {
        get { lock.withLock { _takt } }
        set { lock.withLock { _takt = newValue } }
    }

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set { lock.withLock { _onOutput = newValue } }
    }
    private var _onOutput: (@Sendable () -> Void)?

    /// Stand des Takts, gelesen **ausserhalb** von `lock` (docs/engine-nebenlaeufigkeit.md, W5): die Uhr des
    /// Synchronizers haengt am Ton-Weg; wer sie liest, soll dabei keinen Lock halten, auf den der Feeder oder der
    /// Hauptthread warten. Unter `lock` gilt der zuletzt gelesene Stand (`taktZuletzt`).
    struct TaktStand: Sendable {
        var laeuft: Bool
        var zeit: CMTime
    }
    private var taktZuletzt: TaktStand?

    /// Nur fuer Tests (Nebenlaeufigkeit): ersetzt das Lesen des Takts bzw. die Wandlung der Ausgabe, um ein haengendes
    /// Gegenueber nachzustellen (`NebenlaeufigkeitTests`)
    var taktLesenZumTest: (@Sendable () -> TaktStand?)? {
        get { lock.withLock { _taktLesenZumTest } }
        set { lock.withLock { _taktLesenZumTest = newValue } }
    }
    private var _taktLesenZumTest: (@Sendable () -> TaktStand?)?
    var ausgabeWandlungZumTest: (@Sendable (CVPixelBuffer) -> CVPixelBuffer?)? {
        get { lock.withLock { _ausgabeWandlungZumTest } }
        set { lock.withLock { _ausgabeWandlungZumTest = newValue } }
    }
    private var _ausgabeWandlungZumTest: (@Sendable (CVPixelBuffer) -> CVPixelBuffer?)?

    /// Nie unter `lock` rufen
    private func taktLesen() -> TaktStand? {
        let (tb, test) = lock.withLock { (_takt, _taktLesenZumTest) }
        if let test { return test() }
        guard let tb else { return nil }
        return TaktStand(laeuft: CMTimebaseGetRate(tb) > 0, zeit: CMTimebaseGetTime(tb))
    }

    /// Nie unter `lock` rufen: Fassung eines Bildes fuer die Ausgabe (kompakte Ausgabe wandelt auf der GPU und wartet
    /// dabei auf deren Sperre; Befund f657137-2 war genau so ein Warten unter dem Lock des Wandlers)
    private func fuerAusgabe(_ q: CVPixelBuffer) -> CVPixelBuffer {
        let test = lock.withLock { _ausgabeWandlungZumTest }
        let z = (test.map { $0(q) } ?? kompakt?.wandle(q)) ?? q
        if z !== q { poolZaehler.sieh("kompakt", z) }
        return z
    }

    /// Laufende und eingereihte Prozessor-Aufrufe, auch nach `invalidate` (dort wartet das verzoegerte `endSession`
    /// darauf, ohne einen Thread zu blockieren)
    private let aufrufe = AufrufZaehler()
    /// Fuer Tests: laufende Prozessor-Aufrufe
    var aufrufeLaufend: Int { aufrufe.anzahl }
    /// So lange wartet der Abbau nach `invalidate` hoechstens auf laufende Aufrufe, bevor er die Sitzung beendet
    /// (Befund f657137-2: ein Aufruf brauchte 6,6 s)
    static let abbauFristS = 10.0

    /// Fertige Ausgabebilder im Wandler. 16 wie bis 68af257 (14 Minuten ohne verworfenes Bild): 8 (mit 200 ms Vorlauf und
    /// 4 Dekodierungen) sparte am Mac keinen Speicher (Befund 206b016: 1,1 statt 1,2 GB) und fiel mit den ersten
    /// verworfenen Bildern zusammen; der Puffer faengt Spitzen des Prozessors auf. `GLAETTUNG_AUSGABE` zum Vergleich.
    static let maxAusgabe = ProcessInfo.processInfo.environment["GLAETTUNG_AUSGABE"].flatMap(Int.init) ?? 16
    static let maxPaareWartend = 3

    /// Speicher fuer wartende Ausgabebilder im Wandler und beim Renderer zusammen (Auftrag Engine 33: Apple TV 4 GB,
    /// Fussabdruck unter 800 MB auch mit 4K). Bei 1080p 420v (3,1 MB) bleiben 16 Bilder und 400 ms (rund 40 Bilder,
    /// 124 MB); erst grosse Bilder werden knapper: 4K 420v (12,4 MB) 8 Bilder und 267 ms, 4K x420 (24,9 MB) 6 Bilder und
    /// 200 ms. `GLAETTUNG_RAHMEN_MB` zum Vergleich.
    static let rahmenMB = ProcessInfo.processInfo.environment["GLAETTUNG_RAHMEN_MB"].flatMap(Double.init) ?? 320
    static let mindestAusgabe = 6
    static let mindestVorlaufS = 0.2

    /// Grenze der Ausgabe und Vorlauf fuer Bilder dieser Groesse (MB je Bild) bei der Ausgaberate `rate` (Bilder/s).
    /// Der Rahmen teilt sich etwa 1 : 2 auf Ausgabe und Vorlauf (wie 16 Bilder zu 400 ms bei 59,94).
    static func speicherRahmen(bildMB: Double, rate: Double, vorlaufS: Double = Feeder.wandlerVorlaufS,
                               rahmenMB: Double = rahmenMB) -> (ausgabe: Int, vorlaufS: Double) {
        let voll = Double(maxAusgabe) + vorlaufS * rate
        guard bildMB > 0, rate > 0, voll * bildMB > rahmenMB else { return (maxAusgabe, vorlaufS) }
        let bilder = rahmenMB / bildMB
        let ausgabe = min(maxAusgabe, max(mindestAusgabe, Int((bilder / 3).rounded())))
        let vorlauf = min(vorlaufS, max(mindestVorlaufS, (bilder - Double(ausgabe)) / rate))
        return (ausgabe, (vorlauf * 1000).rounded() / 1000)
    }

    /// Ausgabebilder im Wandler hoechstens (Speicherrahmen nach Bildgroesse)
    public let ausgabeGrenze: Int
    /// Vorlauf der Ausgabe beim Renderer (Sekunden; der Feeder liest ihn); 0 = ohne Grenze
    public let vorlaufS: Double
    /// Prozessor-Aufrufe laufen nacheinander: der Frame-Prozessor nimmt den Eingangsbildern waehrend der Arbeit ihre
    /// Attachments (Farbangaben) und setzt sie danach zurueck; ein paralleler Aufruf saehe das Folgebild ohne Farbangaben.
    /// Ein zweiter Aufruf brachte am M5 Max auch keinen Durchsatz (109 statt 113 Bilder/s).
    static let maxInArbeit = ProcessInfo.processInfo.environment["GLAETTUNG_INARBEIT"].flatMap(Int.init) ?? 1
    static let maxDecodesInArbeit = 6
    /// Mehr Rasterzeiten je Intervall gibt es nicht (Luecken im Material, Kapitelgrenzen)
    static let maxBilderJeIntervall = 8
    /// Unter dieser Phase wird das Quellbild durchgereicht statt interpoliert
    static let durchreichPhase: Double = 0.05
    static let debug = ProcessInfo.processInfo.environment["GLAETTUNG_DEBUG"] != nil
    /// Latenzgrenze an (`GLAETTUNG_AUFHOLEN=0` schaltet sie zum Vergleich ab)
    static let aufholenAn = ProcessInfo.processInfo.environment["GLAETTUNG_AUFHOLEN"] != "0"
    /// Ab diesem Vorsprung ueber der Grenze wird wieder interpoliert (Hysterese, ms): zwei Ausgabebilder
    static let aufholReserveBilder = 2.0
    static let profilAbstandS = 10.0
    static let profilPunkte = 90
    /// Schnitterkennung an (Standard); `GLAETTUNG_SCHNITTE=0` rechnet wie frueher jedes Paar
    static let schnitterkennungAn = ProcessInfo.processInfo.environment["GLAETTUNG_SCHNITTE"] != "0"
    /// Ab hier gilt ein Aufruf als Spitze (zwei Quellbilder bei 24p), so viele werden gemerkt
    static let spitzeMs = 80.0
    /// Anlauf mit Quellbildern (Standard) oder sofort mit Zwischenbildern (`GLAETTUNG_ANLAUF=sofort`, zum Vergleich)
    public static let anlaufQuelleStandard = ProcessInfo.processInfo.environment["GLAETTUNG_ANLAUF"] != "sofort"
    /// Im Anlauf gehen ohne Not hoechstens so viele Quellbilder hinaus: der Feeder startet den Takt erst mit 4 sichtbaren
    /// Bildern beim Renderer (`Feeder.isPrerolled`). Weitere Paare warten auf das Ende des Vorwaermens (Befund 74f4bb5:
    /// beim Weiterschauen ab 3000 s liefen in den 34 ms des Vorwaermens 21 Quellbilder durch, erstes Zwischenbild 1648 ms)
    public static let anlaufMindestQuellbilder = 4
    /// ... ausser der Takt laeuft und das Ausgegebene reicht weniger als so weit vor den Takt: dann geht das naechste
    /// Quellbild zu seiner Zeit hinaus (kaltes Vorwaermen, nach Ruhe 485 ms). `GLAETTUNG_ANLAUF_VORLAUF_MS`, 0 = nie warten
    /// So lange ohne Prozessor-Aufruf gilt der Prozessor als kalt (Befund f657137: nach 15 s Pause 376 ms beim ersten
    /// Aufruf, der als fortlaufend ging, danach 5 uebersprungene Bilder). Im Fluss kommt alle 42 ms ein Aufruf; nach
    /// einer solchen Luecke beginnt ein Anlauf mit Vorwaermen wie nach dem Reset. `GLAETTUNG_KALT_S`, 0 = nie
    /// Laenger darf ein Prozessor-Aufruf nicht dauern (Befund f657137-2: 6,6 s, Takt stand, Haenger-Schleife): danach
    /// gilt er als aufgegeben, die Ausgabe laeuft mit Quellbildern weiter (Notlauf). Im Fluss 30 ms, kalt nach Ruhe 485 ms
    /// (das ist das Vorwaermen, fuer das die Grenze nicht gilt). `GLAETTUNG_AUFRUF_GRENZE_MS`, 0 = ohne Watchdog
    public static let aufrufGrenzeS = (ProcessInfo.processInfo.environment["GLAETTUNG_AUFRUF_GRENZE_MS"].flatMap(Double.init) ?? 500) / 1000
    public static let kaltNachS = ProcessInfo.processInfo.environment["GLAETTUNG_KALT_S"].flatMap(Double.init) ?? 1
    public static let anlaufVorlaufMs = ProcessInfo.processInfo.environment["GLAETTUNG_ANLAUF_VORLAUF_MS"].flatMap(Double.init) ?? 200
    static let spitzenAnzahl = 12

    private let lock = NSLock()
    private let session: VTDecompressionSession
    private var prozessor: AnyObject?
    private var pool: CVPixelBufferPool?
    private var generation = 0
    private var sortierpuffer: [Bild] = []
    private var vorheriges: Bild?
    private var paare: [Paar] = []
    private var naechsterPaarIndex = 0
    private var naechsteAusgabeIndex = 0
    private var ergebnisse: [Int: [CMSampleBuffer]] = [:]
    private var ausgabe: [CMSampleBuffer] = []
    private var decodesInArbeit = 0
    private var inArbeit = 0
    private var eingangEnde = false
    private var letzteAusgabePTS: CMTime = .invalid
    private var formatCache: [String: CMVideoFormatDescription] = [:]
    /// Farbattachments des ersten dekodierten Bildes (PQ, BT.2020, Mastering, CLL) fuer Zielpuffer ohne eigene
    private var farbAttachments: CFDictionary?
    private var stat = Statistik()
    private var schnitte = Schnitterkennung()
    private var signaturUsSumme = 0.0
    private var signaturUsMax = 0.0
    private var signaturN = 0
    /// Takt der Wiedergabe (Synchronizer) fuer die Latenzgrenze; nil = keine Grenze
    private var _takt: CMTimebase?
    private var aufholen = Aufholen()
    private var _ruhe = false
    /// Abstand der letzten beiden Quellbilder (Dauer des letzten Bilds in der Ruhe, wenn kein Folgebild da ist)
    private var letzteQuellDauer = CMTime(value: 1001, timescale: 24000)
    private var prozessorMsSchaetzung = 40.0
    private let geschaffen = Date()
    private var profilAb = Date()
    private var profilBasis = Profilpunkt(t: 0)
    private var profilProzessorMsSumme = 0.0, profilProzessorN = 0, profilProzessorMax = 0.0
    private var profilLatenzSumme = 0.0, profilLatenzN = 0, profilSignaturSumme = 0.0, profilSignaturN = 0
    private var profilVorsprungMin: Double?
    private var verlauf: [Profilpunkt] = []
    /// Signaturen der Schnitterkennung, seriell in Callback-Reihenfolge, ausserhalb des Dekoder-Callbacks
    private let signaturQueue = DispatchQueue(label: "filmhort.glaettung.signatur", qos: .userInitiated)
    private var prozessorMsSumme = 0.0
    private var latenzMsSumme = 0.0
    private var latenzN = 0
    /// Folgebild des letzten Prozessor-Aufrufs: nur wenn das naechste Paar dort anschliesst, ist der Aufruf fortlaufend
    /// (`submissionMode` sequential). Nach Ruhe, Schnitt (kein Aufruf) oder Aufholen nicht (Befund 671e162: 485 ms beim
    /// ersten Aufruf nach 2 Minuten Ruhe, der als sequential ging)
    private var letzterProzessorB: CMTime = .invalid
    private var nachRuhe = false
    /// Anlauf (siehe `Anlauf`): Quellbilder, bis das Vorwaermen fertig ist; Zeitpunkt des Resets
    private var _anlaufQuelle = BildratenWandler.anlaufQuelleStandard
    private var anlaufAktiv = BildratenWandler.anlaufQuelleStandard
    private var vorwaermenGestartet = false
    /// Im Anlauf warten Paare: ein Nachsehen ist geplant (siehe `anlaufWarten`)
    private var anlaufWeckerGestellt = false
    /// Anlauf nach dem Reset (Preroll braucht Quellbilder) oder nach einer Luecke (die Ausgabe reicht schon voraus)
    private var anlaufNachReset = true
    /// Ende des letzten Prozessor-Aufrufs (auch Vorwaermen): fuer `kaltNachS`
    private var letzterAufrufEnde: Date?
    /// Pools im Fluss (Befund f657137, Rest 608 MB)
    let poolZaehler = PoolZaehler()
    /// Freie Puffer der eigenen Pools fluechtig (Auftrag Engine 24, Punkt 3); Eingang und Ausgabe holen ueber denselben
    let fluechtig = FluechtigePools()
    /// Befund f657137-2: Arbeit lief auf dem Thread des Aufrufers (Feeder beim Abholen, Hauptthread beim Ruhe-Setter,
    /// Decoder), der Prozessor-Aufruf mit der Wandlung des Eingangs (GPU) ebenso; ein langsamer Aufruf hielt so den
    /// Nachschub des Renderers oder den Hauptthread an. Jetzt: `verarbeiten` immer auf `arbeit`, Aufrufe auf `prozessorQueue`.
    private let arbeit = DispatchQueue(label: "filmhort.glaettung.arbeit", qos: .userInteractive)
    /// Leerlauf und Ruhe: freie Puffer der Pools abgeben (Auftrag Engine 22). Letzter Zugriff (submit, dequeue), ob eine
    /// Pruefung vorgemerkt ist, ob seit dem letzten Zugriff schon geleert wurde, Beginn der Ruhe
    private var letzteAktivitaet = Date()
    private var leerlaufGeplant = false
    private var geleertSeitAktivitaet = false
    private var ruheSeit: Date?
    private var ruheGeleert = false
    /// Nach so viel ohne Zugriff (Pause, Ende, Puffern) bzw. so lange in Ruhe gibt der Wandler freie Pool-Puffer ab
    static let leerlaufS = ProcessInfo.processInfo.environment["GLAETTUNG_LEERLAUF_S"].flatMap(Double.init) ?? 1.5
    private let prozessorQueue = DispatchQueue(label: "filmhort.glaettung.prozessor", qos: .userInteractive)
    private var arbeitGeplant = false
    /// Der laufende Prozessor-Aufruf (Watchdog): Paar, Beginn, Quellbilder und Zwischenzeiten fuer den Notlauf
    private struct Laufend {
        var index: Int
        var beginn: Date
        var fertig: [CMSampleBuffer]
        var zwischen: [(CMTime, Double)]
        var a: CVPixelBuffer
        var b: CVPixelBuffer
        var aufgegeben = false
    }
    private var laufend: Laufend?
    /// Nur fuer Tests (VM ohne Frame-Prozessor): statt VTFrameProcessor; bekommt die RGhA-Eingaenge und die Ziele
    typealias ProzessorAttrappe = @Sendable (_ a: CVPixelBuffer, _ b: CVPixelBuffer, _ ziele: [CVPixelBuffer],
                                             _ fertig: @escaping @Sendable (Error?) -> Void) -> Void
    private let attrappe: ProzessorAttrappe?
    private var resetZeit = Date()
    /// PTS des ersten Zwischenbilds nach dem Reset (fuer `Anlauf.erstesZwischenbildMs` beim Abholen)
    private var ersteZwischenPTS: CMTime = .invalid
    /// Arbeitsgroesse des Prozessors (nil: Quellgroesse); fuer die laufende Messung (Zeile der Probe)
    public let arbeitsgroesse: Bildklasse?
    /// Breite der Quelle (Ausgabebilder in Arbeitsgroesse muessen sie nach der Ausgabestufe haben)
    private let quellBreite: Int
    /// Kompakte Ausgabe (nil: RGhA bleibt) und Grund, wenn nicht
    private let kompakt: KompaktAusgabe?
    private var kompaktGrund: String?
    /// Kompakter Eingang (nil: der Decoder liefert das Quellformat des Prozessors) und Grund, wenn nicht
    private let eingang: KompaktEingang?
    private var eingangGrund: String?
    private let grundMB: Double
    private var einrichtungMB = 0.0
    /// An den Renderer gegeben und noch nicht vorbei (Ende nach dem Takt): Puffer, Ende, Bytes
    /// Ausgehaendigte Bilder fuer den Halter "renderer", **ohne** sie festzuhalten (Auftrag Engine 22: bis dahin hielt
    /// die Liste bis zu 240 Puffer stark und wurde nur beim Lesen der Statistik abgeraeumt; bei 1080p 420v bis rund
    /// 700 MB im Rest, die niemand brauchte)
    private struct Ausgehaendigt {
        let posten: Posten
        weak var flaeche: IOSurface?
        let ende: CMTime
    }
    private var ausgehaendigt: [Ausgehaendigt] = []
    /// Ein Bildpuffer fuer die Zaehlung: Schluessel (IOSurface-ID, sonst Adresse), Bytes, Format
    struct Posten: Hashable {
        let schluessel: UInt64
        let flaecheID: UInt32?
        let bytes: Int
        let format: OSType
        init(_ pb: CVPixelBuffer) {
            if let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() {
                flaecheID = IOSurfaceGetID(s); schluessel = UInt64(IOSurfaceGetID(s)) | (1 << 40)
            } else {
                flaecheID = nil; schluessel = UInt64(UInt(bitPattern: Unmanaged.passUnretained(pb).toOpaque()))
            }
            bytes = KompaktAusgabe.bytes(pb)
            format = CVPixelBufferGetPixelFormatType(pb)
        }
    }

    // MARK: - Verfuegbarkeit

    /// Gibt es den Prozessor fuer diesen Modus auf diesem Geraet (API vorhanden und `isSupported`)?
    public static func verfuegbar(_ modus: Glaettung) -> Bool {
        if modus != .aus, umgebungsAttrappe != nil { return true }
        switch modus {
        case .aus: return true
        case .hoheQualitaet:
            #if (os(macOS) || os(iOS)) && !targetEnvironment(simulator)
            if #available(macOS 15.4, iOS 26, *) { return VTFrameRateConversionConfiguration.isSupported }
            #endif
            return false
        case .niedrigeLatenz:
            #if !targetEnvironment(simulator)
            if #available(macOS 26, iOS 26, tvOS 26, *) { return VTLowLatencyFrameInterpolationConfiguration.isSupported }
            #endif
            return false
        }
    }

    /// Was die Anzeige des Geraets gleichmaessig zeigen kann (Befund iPad 9)
    public enum Ausgaberaster: String, Sendable {
        /// Die Anzeige faehrt auch 50 Hz bzw. ein Vielfaches (Fernseher am Apple TV, Mac im Vollbild mit 50-Hz-Modus)
        case frei
        /// Die Anzeige kennt nur Teiler von 120 Hz (iPhone und iPad, mit und ohne ProMotion): 50 Bilder/s stuenden dort
        /// abwechselnd 2 und 3 Takte (an 60 Hz jedes fuenfte doppelt), also 25 -> 60
        case sechzig

        /// Raster dieses Geraets; zum Pruefen `GLAETTUNG_RASTER` (`60` oder `frei`)
        public static var geraet: Ausgaberaster {
            switch ProcessInfo.processInfo.environment["GLAETTUNG_RASTER"] {
            case "60", "sechzig": return .sechzig
            case "50", "frei": return .frei
            default: break
            }
            #if os(iOS)
            return .sechzig
            #else
            return .frei
            #endif
        }
    }

    /// Ausgaberaster fuer eine Quellrate: 25 -> 50 (auf iPhone und iPad 60, `Ausgaberaster`), alles andere unter 48 ->
    /// 59,94. Quellen ab 48 fps bleiben, wie sie sind.
    public static func ausgabeDauer(fuerQuellrate fps: Double?, raster: Ausgaberaster = .geraet) throws -> CMTime {
        let f = fps ?? 24
        if f >= 48 { throw GlaettungFehler.quelleSchnellGenug(f) }
        if abs(f - 25) < 0.1 { return CMTime(value: 1, timescale: raster == .sechzig ? 60 : 50) }
        return CMTime(value: 1001, timescale: 60000)
    }

    /// Zwischenbilder je Intervall fuer die Einrichtung des Prozessors: die meisten, die in einem Intervall vorkommen
    /// (23,976 -> 59,94: 2; 25 -> 50: 1; 25 -> 60: 2 bis 3 Rasterzeiten je Intervall, also 2). Der Prozessor nimmt je
    /// Aufruf auch mehr oder weniger Phasen als eingerichtet (geprueft mit 1 und 3 bei 2).
    static func zwischenbilderJeIntervall(quellrate: Double, ausgabeDauer: Double) -> Int {
        guard quellrate > 0, ausgabeDauer > 0 else { return 1 }
        return max(1, Int(((1 / quellrate) / ausgabeDauer - 1e-6).rounded(.up)) - 1)
    }

    // MARK: - Einrichtung

    /// Richtet Decoder und Prozessor ein. Dauert beim ersten Mal je Groesse mehrere Sekunden (Modell wird vorbereitet),
    /// deshalb nicht auf dem Hauptthread rufen.
    ///
    /// `arbeitsgroesse` (nur `niedrigeLatenz`, Befund iPad 7): der Prozessor rechnet in dieser Groessenklasse statt in
    /// der Quellgroesse. Der Decoder bleibt bei der Quellgroesse, die Eingangsstufe verkleinert das Paar fuer den
    /// Prozessor, die Ausgabestufe vergroessert die Zwischenbilder; die Originalbilder gehen unveraendert hinaus.
    public convenience init(format: VideoFormat, modus: Glaettung, sortiertiefe: Int = 4, arbeitsgroesse: Bildklasse? = nil) throws {
        try self.init(format: format, modus: modus, sortiertiefe: sortiertiefe, arbeitsgroesse: arbeitsgroesse, attrappe: Self.umgebungsAttrappe)
    }

    /// Nur fuer Messungen ohne Frame-Prozessor (VM, Simulator; Auftrag Engine 33: 4K-Speicher mit echtem Decoder und
    /// Renderer): `GLAETTUNG_ATTRAPPE_MS=<ms>` ersetzt den Prozessor durch eine Attrappe, die so lange braucht und das
    /// zweite Bild des Paares in jedes Ziel kopiert. Der Rest (Decoder, Eingang, Ausgabe, Pools, Renderer) ist echt.
    static let umgebungsAttrappe: ProzessorAttrappe? = {
        guard let ms = ProcessInfo.processInfo.environment["GLAETTUNG_ATTRAPPE_MS"].flatMap(Double.init), ms >= 0 else { return nil }
        let q = DispatchQueue(label: "filmhort.glaettung.attrappe", qos: .userInteractive)
        return { _, b, ziele, fertig in
            q.asyncAfter(deadline: .now() + ms / 1000) {
                for z in ziele { kopieren(b, z) }
                fertig(nil)
            }
        }
    }()

    /// Ebenen gleicher Groesse und gleichen Formats zeilenweise kopieren (Attrappe)
    static func kopieren(_ von: CVPixelBuffer, _ nach: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(von) == CVPixelBufferGetPixelFormatType(nach),
              CVPixelBufferGetWidth(von) == CVPixelBufferGetWidth(nach), CVPixelBufferGetHeight(von) == CVPixelBufferGetHeight(nach) else { return }
        CVPixelBufferLockBaseAddress(von, .readOnly); CVPixelBufferLockBaseAddress(nach, [])
        defer { CVPixelBufferUnlockBaseAddress(nach, []); CVPixelBufferUnlockBaseAddress(von, .readOnly) }
        let ebenen = CVPixelBufferIsPlanar(von) ? CVPixelBufferGetPlaneCount(von) : 1
        for e in 0..<ebenen {
            let planar = CVPixelBufferIsPlanar(von)
            guard let q = planar ? CVPixelBufferGetBaseAddressOfPlane(von, e) : CVPixelBufferGetBaseAddress(von),
                  let z = planar ? CVPixelBufferGetBaseAddressOfPlane(nach, e) : CVPixelBufferGetBaseAddress(nach) else { continue }
            let qz = planar ? CVPixelBufferGetBytesPerRowOfPlane(von, e) : CVPixelBufferGetBytesPerRow(von)
            let zz = planar ? CVPixelBufferGetBytesPerRowOfPlane(nach, e) : CVPixelBufferGetBytesPerRow(nach)
            let h = planar ? CVPixelBufferGetHeightOfPlane(von, e) : CVPixelBufferGetHeight(von)
            for y in 0..<h { memcpy(z + y * zz, q + y * qz, min(qz, zz)) }
        }
    }

    /// Groesse des Prozessors fuer eine Quelle `w` x `h` in der Klasse `klasse`: Seitenverhaeltnis bleibt, gerade Zahlen,
    /// nie groesser als die Quelle. nil: die Quelle passt schon hinein.
    public static func arbeitsmass(breite w: Int, hoehe h: Int, klasse: Bildklasse) -> (Int, Int)? {
        let (kw, kh) = klasse.probeGroesse
        let f = min(Double(kw) / Double(w), Double(kh) / Double(h))
        guard f < 1 else { return nil }
        func gerade(_ x: Double) -> Int { max(2, Int((x / 2).rounded()) * 2) }
        return (gerade(Double(w) * f), gerade(Double(h) * f))
    }

    /// Mit `attrappe` (Tests) ohne Frame-Prozessor: Decoder, kompakter Eingang, Pools und Ausgabe wie sonst
    init(format: VideoFormat, modus: Glaettung, sortiertiefe: Int = 4, arbeitsgroesse: Bildklasse? = nil,
         attrappe: ProzessorAttrappe?, raster: Ausgaberaster = .geraet) throws {
        let t0 = Date()
        self.attrappe = attrappe
        grundMB = Self.speicherMB()
        self.modus = modus
        self.format = format
        self.sortiertiefe = sortiertiefe
        if let dv = format.dolbyVision, dv.output != nil { throw GlaettungFehler.dolbyVision(dv.description) }
        ausgabeDauer = try Self.ausgabeDauer(fuerQuellrate: format.frameRate, raster: raster)
        let w = Int(format.dimensions.width), h = Int(format.dimensions.height)
        // Arbeitsgroesse (pw x ph) des Prozessors; gleich der Quelle ohne `arbeitsgroesse`
        // Beide Modi (Auftrag Engine 33: 2160p in 1080p bzw. 720p); welche Arbeitsgroesse fuer welche Quelle in Frage kommt,
        // entscheidet die Automatik (`Bildklasse.arbeitsgroessen`)
        let mass = arbeitsgroesse.flatMap { Self.arbeitsmass(breite: w, hoehe: h, klasse: $0) }
        let (pw, ph) = mass ?? (w, h)
        self.arbeitsgroesse = mass == nil ? nil : arbeitsgroesse
        quellBreite = w
        var quellAttribute: [String: Any] = [:]
        var zielAttribute: [String: Any] = [:]
        switch modus {
        case .aus:
            throw GlaettungFehler.konfiguration("Modus aus")
        case .hoheQualitaet where attrappe != nil:
            let rgha: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
                                       kCVPixelBufferWidthKey as String: pw, kCVPixelBufferHeightKey as String: ph]
            quellAttribute = rgha
            zielAttribute = rgha
        case .niedrigeLatenz where attrappe != nil:
            let nv12: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                       kCVPixelBufferWidthKey as String: pw, kCVPixelBufferHeightKey as String: ph]
            quellAttribute = nv12
            zielAttribute = nv12
        case .hoheQualitaet:
            #if (os(macOS) || os(iOS)) && !targetEnvironment(simulator)
            guard #available(macOS 15.4, iOS 26, *) else { throw GlaettungFehler.nichtVerfuegbar("braucht macOS 15.4 / iOS 26") }
            guard VTFrameRateConversionConfiguration.isSupported else { throw GlaettungFehler.nichtVerfuegbar("VTFrameRateConversionConfiguration.isSupported=false") }
            let q: VTFrameRateConversionConfiguration.QualityPrioritization =
                ProcessInfo.processInfo.environment["ENGINE_GLAETTUNG_QUALITAET"] == "1" ? .quality : .normal
            guard let c = VTFrameRateConversionConfiguration(frameWidth: pw, frameHeight: ph, usePrecomputedFlow: false,
                                                             qualityPrioritization: q, revision: .revision1) else {
                throw GlaettungFehler.konfiguration("VTFrameRateConversionConfiguration \(pw)x\(ph)")
            }
            quellAttribute = c.sourcePixelBufferAttributes
            zielAttribute = c.destinationPixelBufferAttributes
            let p = VTFrameProcessor()
            do { try p.startSession(configuration: c) } catch { throw GlaettungFehler.prozessor("startSession: \(error)") }
            prozessor = p
            #else
            throw GlaettungFehler.nichtVerfuegbar("VTFrameRateConversionConfiguration gibt es nicht auf tvOS/im Simulator")
            #endif
        case .niedrigeLatenz:
            #if !targetEnvironment(simulator)
            guard #available(macOS 26, iOS 26, tvOS 26, *) else { throw GlaettungFehler.nichtVerfuegbar("braucht macOS/iOS/tvOS 26") }
            guard VTLowLatencyFrameInterpolationConfiguration.isSupported else { throw GlaettungFehler.nichtVerfuegbar("VTLowLatencyFrameInterpolationConfiguration.isSupported=false") }
            // Groessengrenze (macOS/iOS/tvOS 27 fragen; am M5 Max 1920 Punkte Kante, 2 073 600 Punkte = 1080p). Darueber startet
            // die Sitzung scheinbar, jeder Aufruf scheitert dann mit -19730 "Processor is not initialized".
            if #available(macOS 27, iOS 27, tvOS 27, *) {
                if let maxPx = VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 1), pw * ph > maxPx {
                    throw GlaettungFehler.nichtVerfuegbar("niedrigeLatenz hoechstens \(maxPx) Bildpunkte (\(pw)x\(ph) sind \(pw * ph))")
                }
            } else if pw * ph > 2_073_600 {
                throw GlaettungFehler.nichtVerfuegbar("niedrigeLatenz hoechstens 1080p (\(pw)x\(ph))")
            }
            // Zahl der Zwischenbilder je Intervall (23,976 -> 59,94: 2; 25 -> 50: 1; 25 -> 60: 2)
            let n = Self.zwischenbilderJeIntervall(quellrate: format.frameRate ?? 24, ausgabeDauer: ausgabeDauer.seconds)
            guard let c = VTLowLatencyFrameInterpolationConfiguration(frameWidth: pw, frameHeight: ph, numberOfInterpolatedFrames: n) else {
                throw GlaettungFehler.konfiguration("VTLowLatencyFrameInterpolationConfiguration \(pw)x\(ph) n=\(n)")
            }
            quellAttribute = c.sourcePixelBufferAttributes
            zielAttribute = c.destinationPixelBufferAttributes
            let p = VTFrameProcessor()
            do { try p.startSession(configuration: c) } catch { throw GlaettungFehler.prozessor("startSession: \(error)") }
            prozessor = p
            #else
            throw GlaettungFehler.nichtVerfuegbar("Frame-Prozessor gibt es nicht im Simulator")
            #endif
        }

        // Decoder gibt direkt im Quellformat des Prozessors aus (IOSurface, damit kein Kopieren noetig ist)
        var decoderAttribute = quellAttribute
        // Kompakter Eingang: bei SDR mit 8 Bit dekodiert der Decoder nach 420v, RGhA erst vor dem Prozessor-Aufruf
        let quellFormat = (quellAttribute[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value
            ?? (quellAttribute[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber])?.first?.uint32Value
        if mass != nil {
            // Arbeitsgroesse: der Decoder liefert die Quellgroesse kompakt (420v, bei HDR und 10 Bit x420, damit die
            // Originale ihre 10 Bit behalten), die Eingangsstufe verkleinert (mittelnd) ins Format des Prozessors
            let df = KompaktEingang.decoderFormat(fuer: format)
            var ziel = quellAttribute
            ziel[kCVPixelBufferWidthKey as String] = pw
            ziel[kCVPixelBufferHeightKey as String] = ph
            guard quellFormat != nil, let e = KompaktEingang(zielAttribute: ziel, quellFormat: df, skalieren: true) else {
                throw GlaettungFehler.konfiguration("Eingangsstufe fuer die Arbeitsgroesse \(pw)x\(ph)")
            }
            eingang = e
            e.fluechtig = fluechtig
            decoderAttribute[kCVPixelBufferPixelFormatTypeKey as String] = df
            decoderAttribute[kCVPixelBufferWidthKey as String] = w
            decoderAttribute[kCVPixelBufferHeightKey as String] = h
        } else if let qf = quellFormat, let g = KompaktEingang.grund(fuer: format, quellFormat: qf) {
            eingang = nil; eingangGrund = g
        } else if quellFormat == nil {
            eingang = nil; eingangGrund = "Quellformat des Prozessors unbekannt"
        } else if let e = KompaktEingang(zielAttribute: quellAttribute, quellFormat: KompaktEingang.decoderFormat(fuer: format)) {
            eingang = e
            e.fluechtig = fluechtig
            decoderAttribute[kCVPixelBufferPixelFormatTypeKey as String] = e.quellFormat
        } else {
            eingang = nil; eingangGrund = "VTPixelTransferSession nicht verfuegbar"
        }
        decoderAttribute[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
        decoderAttribute[kCVPixelBufferMetalCompatibilityKey as String] = true
        var s: VTDecompressionSession?
        let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format.formatDescription,
                                              decoderSpecification: nil, imageBufferAttributes: decoderAttribute as CFDictionary,
                                              outputCallback: nil, decompressionSessionOut: &s)
        guard st == noErr, let s else { throw GlaettungFehler.decoder(st) }
        session = s

        var zielPool = zielAttribute
        zielPool[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
        zielPool[kCVPixelBufferMetalCompatibilityKey as String] = true
        var pool: CVPixelBufferPool?
        // Mit kompakter Ausgabe gehen die RGhA-Ziele gleich nach dem Aufruf zurueck: kein festes Minimum von 6 Puffern
        // (100 MB bei 1080p, Rest ausserhalb der Halter in 405b2b6), der Pool waechst bei Bedarf und gibt Ungenutztes frei
        let zielRGhA = ((zielAttribute[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value
            ?? (zielAttribute[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber])?.first?.uint32Value) == kCVPixelFormatType_64RGBAHalf
        let kompaktMoeglich = zielRGhA && KompaktAusgabe.grund(fuer: format, quellFormat: kCVPixelFormatType_64RGBAHalf) == nil
        let poolAttrs: [String: Any] = kompaktMoeglich ? [:] : [kCVPixelBufferPoolMinimumBufferCountKey as String: 6]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, zielPool as CFDictionary, &pool)
        guard let pool else { throw GlaettungFehler.konfiguration("CVPixelBufferPool fuer das Ziel") }
        self.pool = pool

        stat.modus = modus.rawValue
        stat.zielBilddauer = ausgabeDauer.seconds
        stat.ausgabeFormat = (zielAttribute[kCVPixelBufferPixelFormatTypeKey as String]).flatMap(Self.formatName) ?? "?"
        stat.arbeitsgroesse = mass.map { "\($0.0)x\($0.1) statt \(w)x\(h)" }
        stat.decoderFormat = eingang.map { DecoderProbe.fourCC($0.quellFormat) }
            ?? (quellAttribute[kCVPixelBufferPixelFormatTypeKey as String]).flatMap(Self.formatName) ?? "?"
        stat.einrichtungMs = Date().timeIntervalSince(t0) * 1000
        stat.anlauf.modus = Self.anlaufQuelleStandard ? "quelle" : "sofort"
        stat.anlauf.resetUptime = ProcessInfo.processInfo.systemUptime - Date().timeIntervalSince(t0)
        einrichtungMB = Self.speicherMB() - grundMB
        // Kompakte Ausgabe, wenn der Prozessor RGhA liefert und das Material SDR ist
        let zielFormat = (zielAttribute[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value
            ?? (zielAttribute[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber])?.first?.uint32Value
        if let m = mass, zielFormat != nil {
            // Arbeitsgroesse: die Ausgabestufe vergroessert die Zwischenbilder auf die Quellgroesse, im Format der Originale
            // (420v bzw. x420); Pflicht, schaltet sich nicht ab
            let af = KompaktAusgabe.zielFormat(fuer: format)
            guard let k = KompaktAusgabe(breite: w, hoehe: h, formatDescription: format.formatDescription, zielFormat: af, pflicht: true) else {
                throw GlaettungFehler.konfiguration("Ausgabestufe fuer die Arbeitsgroesse \(pw)x\(ph)")
            }
            kompakt = k
            k.fluechtig = fluechtig
            stat.hochskalierung = "\(m.0)x\(m.1) -> \(w)x\(h) (\(DecoderProbe.fourCC(af)), VTPixelTransferSession wie die Ausgabestufe)"
        } else if zielFormat == kCVPixelFormatType_64RGBAHalf {
            if let g = KompaktAusgabe.grund(fuer: format, quellFormat: kCVPixelFormatType_64RGBAHalf) {
                kompakt = nil; kompaktGrund = g
            } else if let k = KompaktAusgabe(breite: w, hoehe: h, formatDescription: format.formatDescription,
                                             zielFormat: KompaktAusgabe.zielFormat(fuer: format)) {
                kompakt = k
                k.fluechtig = fluechtig
            } else {
                kompakt = nil; kompaktGrund = "VTPixelTransferSession nicht verfuegbar"
            }
        } else {
            kompakt = nil
            kompaktGrund = zielFormat.map { "Ausgabe schon \(DecoderProbe.fourCC($0))" }
        }
        // Speicherrahmen nach dem Format, in dem die Ausgabebilder warten (Auftrag Engine 33)
        let ausgabeFormat = kompakt.map { _ in KompaktAusgabe.zielFormat(fuer: format) } ?? zielFormat ?? KompaktEingang.format
        let bildMB = Double(w * h) * Self.bytesJePunkt(ausgabeFormat) / 1_048_576
        let rahmen = Self.speicherRahmen(bildMB: bildMB, rate: 1 / ausgabeDauer.seconds)
        ausgabeGrenze = rahmen.ausgabe
        vorlaufS = Feeder.wandlerVorlaufS > 0 ? rahmen.vorlaufS : 0
        stat.ausgabeGrenze = ausgabeGrenze
        stat.vorlaufMs = (vorlaufS * 1000).rounded()
        stat.bildMB = (bildMB * 10).rounded() / 10
        stat.quelle = "\(w)x\(h)"
    }

    /// Bytes je Bildpunkt im Speicher (420v 1,5; x420 3, 16 Bit je Wert; RGhA 8)
    static func bytesJePunkt(_ f: OSType) -> Double {
        switch f {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: 1.5
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: 3
        case kCVPixelFormatType_64RGBAHalf: 8
        default: 4
        }
    }

    private static func formatName(_ v: Any) -> String? {
        if let arr = v as? [NSNumber] { return arr.map { DecoderProbe.fourCC($0.uint32Value) }.joined(separator: ",") }
        if let n = v as? NSNumber { return DecoderProbe.fourCC(n.uint32Value) }
        return nil
    }

    deinit {
        if let a = abbauBeginnen() { DispatchQueue.global(qos: .utility).async { Self.abbauAbschliessen(a) } }
    }

    /// Gibt Decoder und Prozessor frei. Danach nimmt der Wandler nichts mehr an. Kehrt sofort zurueck.
    ///
    /// Die Engine ruft das auf dem Hauptthread (Schliessen, Oeffnen, Wechsel). Bis Engine 26 wartete es dort bis zu 3 s
    /// auf laufende Prozessor-Aufrufe und dann auf den Decoder (docs/engine-nebenlaeufigkeit.md, Verstoss V2): ein
    /// haengender Aufruf (Befund f657137-2: 6,6 s) hielt so den Hauptthread an. Jetzt: hier nur, was nie wartet
    /// (Zustand verwerfen, Zielpool leeren); Decoder, Pools der Wandlungsstufen und die Prozessor-Sitzung baut
    /// `abbauAbschliessen` auf einer globalen Queue ab, ohne den Wandler selbst festzuhalten.
    ///
    /// Die Prozessor-Sitzung endet erst, wenn kein Aufruf mehr laeuft (`aufrufe`, hoechstens `abbauFristS`), und dann
    /// verzoegert: VideoToolbox arbeitet nach unserem Completion-Handler noch im eigenen Block weiter (Mutex des
    /// Prozessors); `endSession` oder Freigabe in diesem Moment stuerzt in
    /// `-[VTFrameProcessor processWithParameters:completionHandler:]` ab (FigSimpleMutexLock auf NULL, zweimal bei 2160p).
    public func invalidate() {
        guard let a = abbauBeginnen() else { return }
        DispatchQueue.global(qos: .utility).async { Self.abbauAbschliessen(a) }
    }

    /// Was der Abbau nach `invalidate` braucht, ohne den Wandler
    private struct Abbau: @unchecked Sendable {
        let session: VTDecompressionSession
        let prozessor: AnyObject?
        let eingang: KompaktEingang?
        let kompakt: KompaktAusgabe?
        let aufrufe: AufrufZaehler
    }

    /// Synchroner Teil, wartet auf nichts: nil, wenn schon beendet
    private func abbauBeginnen() -> Abbau? {
        lock.lock()
        if stat.beendet { lock.unlock(); return nil }
        generation += 1
        stat.beendet = true
        let p = prozessor
        prozessor = nil
        // Gleich freigeben, was der Wandler haelt (Befund afd5091-5: beim Oeffnen der naechsten Datei lag der Prozess
        // noch bei 684 MB, Spitze 1072 MB): Warteschlangen, Ergebnisse, Eingang, Zielpool. Sonst erst, wenn das Objekt
        // geht, und das haelt mancher Nachzuegler (Feeder, Weiche, Renderer-Aufgaben) noch.
        sortierpuffer.removeAll(); vorheriges = nil; paare.removeAll(); ergebnisse.removeAll(); ausgabe.removeAll()
        ausgehaendigt.removeAll(); laufend = nil
        let ziel = pool
        lock.unlock()
        eingang?.leeren()
        if let ziel { CVPixelBufferPoolFlush(ziel, []) }
        return Abbau(session: session, prozessor: p, eingang: eingang, kompakt: kompakt, aufrufe: aufrufe)
    }

    /// Abseits des Aufrufers: Decoder abwarten und schliessen (wartet auf seine Callbacks), Pools der Wandlungsstufen
    /// leeren (warten auf eine laufende GPU-Wandlung), Prozessor-Sitzung nach dem letzten Aufruf beenden
    private static func abbauAbschliessen(_ a: Abbau) {
        VTDecompressionSessionWaitForAsynchronousFrames(a.session)
        VTDecompressionSessionInvalidate(a.session)
        a.eingang?.poolLeeren()
        a.kompakt?.poolLeeren()
        #if !targetEnvironment(simulator)
        if #available(macOS 15.4, iOS 26, tvOS 26, *), let p = a.prozessor {
            let box = Nachzuegler(p)
            a.aufrufe.wennFrei(fristS: abbauFristS) {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                    (box.objekt as? VTFrameProcessor)?.endSession()
                }
            }
        }
        #endif
    }

    /// Haelt den Prozessor bis zum verzoegerten `endSession` am Leben.
    private final class Nachzuegler: @unchecked Sendable {
        let objekt: AnyObject
        init(_ o: AnyObject) { objekt = o }
    }

    // MARK: - Zustand

    /// Ruhe (Auftrag Engine 18, Rueckfall ohne Aussetzer): keine Zwischenbilder, jedes Quellbild zu seiner eigenen PTS
    /// (Originalrate), kein Prozessor-Aufruf. Der Weg bleibt derselbe, nichts wird neu aufgesetzt: die Bilder vor dem
    /// Umschalten liegen auf dem Raster vor der PTS des naechsten Quellbilds, die Folge bleibt aufsteigend; zurueck gilt
    /// dasselbe (das letzte Quellbild steht bis zur ersten Rasterzeit des naechsten Paars). Gilt auch ueber `reset()`.
    public var ruhe: Bool {
        get { lock.withLock { _ruhe } }
        set {
            lock.withLock {
                guard newValue != _ruhe else { return }
                _ruhe = newValue
                stat.ruhe = newValue
                ruheSeit = newValue ? Date() : nil
                ruheGeleert = false
                if newValue { leerlaufPlanen() }
                // Nach der Ruhe neu beginnen: Grundlinie der Schnitterkennung und Latenzgrenze sind veraltet
                if !newValue { schnitte.zuruecksetzen(); aufholen = Aufholen(); nachRuhe = true; letzterProzessorB = .invalid }
            }
            if !newValue { verarbeiten() }
        }
    }

    /// A/B-Vergleich fuer die Sichtpruefung (Auftrag Engine 27, Punkt 3, nur Testbetrieb): wie die Ruhe (Quellbilder zu
    /// ihrer Zeit, kein Prozessor-Aufruf, Wechsel ohne Neustart in beide Richtungen), aber unabhaengig von ihr: Schonung,
    /// Sicherheitsnetz und Rueckfall setzen `ruhe`, nie diesen Schalter. `zielrate` bleibt, die Anzeige schaltet also
    /// nicht um: der Owner sieht dieselbe Anzeige einmal mit und einmal ohne Zwischenbilder.
    public var vergleichAus: Bool {
        get { lock.withLock { _vergleichAus } }
        set {
            let geaendert = lock.withLock { () -> Bool in
                guard newValue != _vergleichAus else { return false }
                _vergleichAus = newValue
                stat.vergleichAus = newValue
                stat.vergleichUmschaltungen += 1
                if !newValue, !_ruhe { schnitte.zuruecksetzen(); aufholen = Aufholen(); nachRuhe = true; letzterProzessorB = .invalid }
                return true
            }
            if geaendert, !newValue { verarbeiten() }
        }
    }
    private var _vergleichAus = false
    /// Unter lock: rechnet der Wandler gerade keine Zwischenbilder (Ruhe oder A/B-Vergleich)?
    private var ruhtJetzt: Bool { _ruhe || _vergleichAus }

    /// Ausgaberate, solange der Wandler Zwischenbilder rechnet; nil in Ruhe (dann gilt die Rate der Quelle)
    public var zielrate: Double? {
        lock.withLock { _ruhe || ausgabeDauer.seconds <= 0 ? nil : 1 / ausgabeDauer.seconds }
    }

    /// Fehler des Prozessors kurz: Code und darunterliegender Code (VM: -19740 mit -6), sonst die Beschreibung
    public static func fehlerText(_ error: Error) -> String {
        let f = error as NSError
        var t = "\(f.code)"
        if let u = f.userInfo[NSUnderlyingErrorKey] as? NSError { t += " (darunter \(u.domain) \(u.code))" }
        return t + " " + f.domain
    }

    /// Dauer eines Quellbilds in der Ruhe: Abstand zum Folgebild, ohne Folgebild (Ende, Luecke) die zuletzt gesehene
    public static func ruheDauer(a: CMTime, b: CMTime?, letzte: CMTime) -> CMTime {
        guard let b else { return letzte }
        let d = CMTimeSubtract(b, a)
        return d.seconds > 0 && d.seconds < 1 ? d : letzte
    }

    /// Rate des Ausgaberasters, auch in Ruhe (fuer die Anzeige, die in der Ruhe nicht umschaltet)
    public var rasterRate: Double? {
        lock.withLock { ausgabeDauer.seconds <= 0 ? nil : 1 / ausgabeDauer.seconds }
    }

    public var statistik: Statistik {
        // Bereiche ausserhalb des Locks messen (Regionen durchlaufen: einige ms), hoechstens einmal je Sekunde
        let bereiche = SpeicherBereiche.messenGepuffert()
        // Den Takt liest hier niemand (W5): der Halter "renderer" rechnet mit dem Stand der letzten Arbeitsrunde
        var st: Statistik = lock.withLock {
            var s = stat
            s.wartendAusgabe = ausgabe.count; s.wartendPaare = paare.count; s.inArbeit = inArbeit
            s.prozessorMsMittel = stat.prozessorAufrufe > 0 ? prozessorMsSumme / Double(stat.prozessorAufrufe) : 0
            s.latenzMsMittel = latenzN > 0 ? latenzMsSumme / Double(latenzN) : 0
            s.signaturUsMittel = signaturN > 0 ? signaturUsSumme / Double(signaturN) : 0
            s.signaturUsMax = signaturUsMax
            s.prozessorMsSchaetzung = (prozessorMsSchaetzung * 10).rounded() / 10
            s.verlauf = verlauf
            s.schnitterkennung = Self.schnitterkennungAn
            s.speicher = speicherStand()
            if let k = kompakt?.zustand {
                s.kompaktAktiv = k.aktiv; s.kompaktFormat = k.format; s.kompaktBilder = k.bilder
                s.kompaktMsMittel = k.msMittel; s.kompaktMsMax = k.msMax; s.kompaktFehler = k.fehler
                s.kompaktGrund = k.grund
            } else {
                s.kompaktGrund = kompaktGrund
            }
            if let e = eingang?.zustand {
                s.eingangAktiv = e.aktiv; s.eingangBilder = e.bilder; s.eingangWiederverwendet = e.wiederverwendet
                s.eingangMsMittel = e.msMittel; s.eingangMsMax = e.msMax; s.eingangFehler = e.fehler; s.eingangGrund = e.grund
            } else {
                s.eingangGrund = eingangGrund
            }
            // Wie die Probe der Zeilen "2160p@…": Prozessor plus Skalierung je Aufruf (Verkleinern und Hochskalieren
            // auf die Aufrufe umgelegt)
            if arbeitsgroesse != nil, s.prozessorAufrufe > 0 {
                let n = Double(s.prozessorAufrufe)
                let sk = s.eingangMsMittel * Double(s.eingangBilder) / n + s.kompaktMsMittel * Double(s.kompaktBilder) / n
                s.msJePaarMitSkalierung = ((s.prozessorMsMittel + sk) * 10).rounded() / 10
            }
            return s
        }
        st.speicher.bereiche = bereiche
        return st
    }

    /// Nimmt der Wandler noch komprimierte Bilder an (Decoder, Paare und Ausgabe nicht voll)?
    public var isReadyForMoreMediaData: Bool {
        lock.withLock {
            !eingangEnde && ausgabe.count < ausgabeGrenze && paare.count < Self.maxPaareWartend && decodesInArbeit < Self.maxDecodesInArbeit
        }
    }

    /// Alles eingereichte Material ist durch, nichts wartet mehr
    public var isDrained: Bool {
        lock.withLock { eingangEnde && ausgabe.isEmpty && paare.isEmpty && inArbeit == 0 && decodesInArbeit == 0 && sortierpuffer.isEmpty && vorheriges == nil }
    }

    /// Fuer Spulen: alles verwerfen, spaete Callbacks ignorieren. Der naechste Paar-Aufruf gilt als neue Folge.
    public func reset() {
        lock.withLock {
            generation += 1
            sortierpuffer.removeAll(); vorheriges = nil; paare.removeAll(); ergebnisse.removeAll(); ausgabe.removeAll()
            eingang?.leeren()
            naechsterPaarIndex = 0; naechsteAusgabeIndex = 0
            decodesInArbeit = 0; inArbeit = 0
            eingangEnde = false
            letzteAusgabePTS = .invalid
            schnitte.zuruecksetzen()
            aufholen = Aufholen()
            letzterProzessorB = .invalid
            ausgehaendigt.removeAll()
            laufend = nil
            anlaufNeu()
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
    }

    /// Unter lock: Anlauf beginnt neu (Reset, Einrichtung)
    private func anlaufNeu() {
        resetZeit = Date()
        anlaufAktiv = _anlaufQuelle
        anlaufNachReset = true
        vorwaermenGestartet = false
        ersteZwischenPTS = .invalid
        stat.anlauf = Anlauf()
        stat.anlauf.modus = _anlaufQuelle ? "quelle" : "sofort"
        stat.anlauf.resetUptime = ProcessInfo.processInfo.systemUptime
    }

    /// Unter lock: Anlauf nach einer Luecke ohne Aufruf (kalter Prozessor), ohne Reset: die Ausgabe vor der Luecke bleibt,
    /// die naechsten Paare gehen als Quellbilder zu ihrer Zeit hinaus, nebenher waermt ein Aufruf mit `.random` vor
    private func anlaufNachLuecke(_ s: Double) {
        resetZeit = Date()
        anlaufAktiv = true
        anlaufNachReset = false
        vorwaermenGestartet = false
        letzterProzessorB = .invalid
        stat.kaltAnlaeufe += 1
        stat.anlauf = Anlauf()
        stat.anlauf.modus = "nach_luecke"
        stat.anlauf.nachLueckeS = (s * 10).rounded() / 10
        stat.anlauf.resetUptime = ProcessInfo.processInfo.systemUptime
        // Erstes Zwischenbild nach der Luecke messen (`erstesZwischenbildMs` ab hier)
        ersteZwischenPTS = .invalid
    }

    /// Ohne Prozessor testbar: ist der Prozessor nach `lueckeS` Sekunden ohne Aufruf kalt?
    public static func kalt(lueckeS: Double?, grenzeS: Double = kaltNachS) -> Bool {
        guard grenzeS > 0, let l = lueckeS else { return false }
        return l >= grenzeS
    }

    /// Anlauf mit Quellbildern (siehe `Anlauf`); gilt ab dem naechsten Reset
    public var anlaufQuelle: Bool {
        get { lock.withLock { _anlaufQuelle } }
        set { lock.withLock { _anlaufQuelle = newValue } }
    }

    private func msSeitReset(_ d: Date = Date()) -> Double { (d.timeIntervalSince(resetZeit) * 10000).rounded() / 10 }

    // MARK: - Eingang

    /// Komprimiertes Bild in Decodierreihenfolge. `DoNotDisplay`-Bilder werden dekodiert (Referenzen), aber nicht ausgegeben.
    public func submit(_ sb: CMSampleBuffer) {
        let versteckt = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?
            .first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
        let gen = lock.withLock { decodesInArbeit += 1; stat.eingereicht += 1; aktivitaet(); return generation }
        let eingereicht = Date()
        var info = VTDecodeInfoFlags()
        let st = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression],
                                                   infoFlagsOut: &info) { [weak self] status, _, image, pts, _ in
            self?.dekodiert(gen: gen, status: status, image: image, pts: pts, versteckt: versteckt, eingereicht: eingereicht)
        }
        if st != noErr {
            lock.withLock { decodesInArbeit = max(0, decodesInArbeit - 1); stat.decoderFehler += 1; stat.letzterFehler = "DecodeFrame \(st)" }
        }
    }

    /// Ende des Materials: Decoder leeren, Sortierpuffer ausgeben, letztes Bild durchreichen.
    public func finish() {
        VTDecompressionSessionFinishDelayedFrames(session)
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        // Bilder, deren Signatur noch in Arbeit ist, zuerst einsortieren
        signaturQueue.sync {}
        lock.lock()
        eingangEnde = true
        while let b = sortierpuffer.first {
            sortierpuffer.removeFirst()
            weiter(b)
        }
        if let v = vorheriges {
            paare.append(Paar(index: naechsterPaarIndex, a: v, b: nil, erstesNachReset: false))
            naechsterPaarIndex += 1
            vorheriges = nil
        }
        lock.unlock()
        verarbeiten()
    }

    /// Dekoder-Callback. Mit Schnitterkennung wandert jedes Bild ueber die eigene Warteschlange `signaturQueue`: dort
    /// entsteht die Signatur (Modul `Bildmerkmale`, rund 50 us je 4K-Bild), der Dekoder wartet nicht darauf, und die
    /// Reihenfolge der Callbacks bleibt erhalten (seriell). Bis das Bild einsortiert ist, zaehlt es in `decodesInArbeit`
    /// (Gegendruck auf `isReadyForMoreMediaData`). Mit kompakter Ausgabe ebenso, auch ohne Schnitterkennung: dort entsteht
    /// die Fassung fuer die Ausgabe (`fuerAusgabe`, kann auf die GPU warten); im Callback selbst wuerde `reset()` auf dem
    /// Hauptthread ueber `VTDecompressionSessionWaitForAsynchronousFrames` darauf warten (docs/engine-nebenlaeufigkeit.md).
    private func dekodiert(gen: Int, status: OSStatus, image: CVImageBuffer?, pts: CMTime, versteckt: Bool, eingereicht: Date) {
        guard Self.schnitterkennungAn || kompakt != nil, status == noErr, let image else {
            // Ohne kompakte Ausgabe wandelt `fuerAusgabe` nichts (ausser im Test)
            let aus = status == noErr ? image.map(fuerAusgabe) : nil
            einsortieren(gen: gen, status: status, image: image, ausgabe: aus, pts: pts, versteckt: versteckt,
                         eingereicht: eingereicht, signatur: nil, signaturUs: nil)
            return
        }
        let bild = Nachzuegler(image)
        signaturQueue.async { [weak self] in
            guard let self else { return }
            // Nach dem Spulen ist das Bild ohnehin verworfen: nicht rechnen
            guard self.lock.withLock({ gen == self.generation }) else { return }
            let pb = bild.objekt as! CVPixelBuffer
            let aus = self.fuerAusgabe(pb)
            var signatur: Bildsignatur?
            var us: Double?
            // versteckte Bilder werden nie gezeigt und brauchen keine
            if Self.schnitterkennungAn, !versteckt {
                let t0 = DispatchTime.now().uptimeNanoseconds
                signatur = Bildsignatur.aus(pb)
                us = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1000
            }
            self.einsortieren(gen: gen, status: status, image: pb, ausgabe: aus, pts: pts, versteckt: versteckt,
                              eingereicht: eingereicht, signatur: signatur, signaturUs: us)
        }
    }

    private func einsortieren(gen: Int, status: OSStatus, image: CVImageBuffer?, ausgabe aus: CVPixelBuffer?, pts: CMTime,
                              versteckt: Bool, eingereicht: Date, signatur: Bildsignatur?, signaturUs: Double?) {
        lock.lock()
        guard gen == generation else { lock.unlock(); return }
        decodesInArbeit = max(0, decodesInArbeit - 1)
        guard status == noErr, let image else {
            if status == kVTVideoDecoderReferenceMissingErr {
                stat.referenzFehlt += 1
            } else {
                stat.decoderFehler += 1; stat.letzterFehler = "Decoder-Callback \(status) (\(DecoderProbe.name(of: status)))"
            }
            lock.unlock(); return
        }
        stat.dekodiert += 1
        poolZaehler.sieh("decoder", image)
        if versteckt, stat.anlauf.erstesDekodiertMs == nil { stat.anlauf.versteckt += 1 }
        if !versteckt, stat.anlauf.erstesDekodiertMs == nil { stat.anlauf.erstesDekodiertMs = msSeitReset() }
        if farbAttachments == nil { farbAttachments = CVBufferCopyAttachments(image, .shouldPropagate) }
        if let us = signaturUs {
            signaturUsSumme += us
            signaturN += 1
            profilSignaturSumme += us; profilSignaturN += 1
            signaturUsMax = max(signaturUsMax, us)
            if signatur == nil { stat.ohneSignatur += 1 }
        }
        let bild = Bild(buffer: image, ausgabe: aus ?? image, pts: pts, versteckt: versteckt, eingereicht: eingereicht, signatur: signatur)
        let i = sortierpuffer.firstIndex { $0.pts > pts } ?? sortierpuffer.endIndex
        sortierpuffer.insert(bild, at: i)
        while sortierpuffer.count > sortiertiefe {
            let b = sortierpuffer.removeFirst()
            weiter(b)
        }
        lock.unlock()
        verarbeiten()
    }

    /// Unter lock: naechstes Bild in PTS-Reihenfolge; bildet mit dem vorherigen ein Paar.
    private func weiter(_ b: Bild) {
        if let v = vorheriges {
            guard b.pts > v.pts else { stat.zuSpaet += 1; return }
            if !v.versteckt {
                paare.append(Paar(index: naechsterPaarIndex, a: v, b: b, erstesNachReset: naechsterPaarIndex == 0))
                naechsterPaarIndex += 1
            }
        } else if letzteAusgabePTS.isValid, b.pts <= letzteAusgabePTS {
            stat.zuSpaet += 1; return
        }
        vorheriges = b
    }

    // MARK: - Prozessor

    /// Rasterzeiten im Intervall [a, b): (Zeit, Phase). Phase nahe 0 heisst Quellbild durchreichen.
    func rasterzeiten(a: CMTime, b: CMTime?) -> [(CMTime, Double)] { Self.rasterzeiten(a: a, b: b, ausgabeDauer: ausgabeDauer) }

    /// Was an einer Rasterzeit gezeigt wird
    public enum Schritt: Equatable, Sendable {
        /// Quellbild a bzw. b durchreichen (Phase nahe 0 bzw. 1, oder a an einem Schnitt)
        case quelleA, quelleB
        /// Zwischenbild mit dieser Phase rechnen
        case zwischen(Double)
    }

    /// Plan fuer ein Intervall: ohne Schnitt Quellbilder an den Raendern und Zwischenbilder dazwischen; an einem Schnitt
    /// (`wiederholen`) an jeder Rasterzeit vor b das alte Bild a, das neue zeigt das naechste Intervall ab b. Die Zeiten
    /// bleiben dieselben (gleichmaessiges Raster).
    public static func plan(_ zeiten: [(CMTime, Double)], wiederholen: Bool) -> [(CMTime, Schritt)] {
        zeiten.map { t, p in
            if wiederholen { return (t, .quelleA) }
            if p < durchreichPhase { return (t, .quelleA) }
            if p > 1 - durchreichPhase { return (t, .quelleB) }
            return (t, .zwischen(p))
        }
    }

    /// Rasterzeiten im Intervall [a, b) fuer eine Ausgabe-Bilddauer
    /// Ohne Zwischenbilder: je Rasterzeit das naechstliegende Quellbild (Latenzgrenze)
    public static func planNaechstes(_ zeiten: [(CMTime, Double)]) -> [(CMTime, Schritt)] {
        zeiten.map { t, p in (t, p < 0.5 ? .quelleA : .quelleB) }
    }

    public static func rasterzeiten(a: CMTime, b: CMTime?, ausgabeDauer: CMTime) -> [(CMTime, Double)] {
        let d = ausgabeDauer.seconds
        let n0 = Int64((a.seconds / d - 1e-6).rounded(.up))
        guard let b else {
            return [(CMTime(value: n0 * ausgabeDauer.value, timescale: ausgabeDauer.timescale), 0)]
        }
        let len = b.seconds - a.seconds
        var out: [(CMTime, Double)] = []
        var n = n0
        while out.count < Self.maxBilderJeIntervall {
            let t = CMTime(value: n * ausgabeDauer.value, timescale: ausgabeDauer.timescale)
            guard t.seconds < b.seconds - 1e-6 else { break }
            out.append((t, len > 0 ? (t.seconds - a.seconds) / len : 0))
            n += 1
        }
        return out
    }

    // MARK: - Pools leeren (Auftrag Engine 22)

    /// Unter lock: ein Zugriff (submit, dequeue); merkt die Leerlauf-Pruefung vor
    private func aktivitaet() {
        letzteAktivitaet = Date()
        geleertSeitAktivitaet = false
        leerlaufPlanen()
    }

    /// Unter lock: Pruefung nach `leerlaufS` vormerken (hoechstens eine; kein Dauer-Timer, der naechste Zugriff merkt neu vor)
    private func leerlaufPlanen(nachS: Double = leerlaufS) {
        guard Self.leerlaufS > 0, !leerlaufGeplant, !stat.beendet else { return }
        leerlaufGeplant = true
        arbeit.asyncAfter(deadline: .now() + max(0.05, nachS) + 0.05) { [weak self] in self?.leerlaufPruefen() }
    }

    /// Ohne Zugriff seit `leerlaufS` (Pause, Ende der Datei, Puffern) oder so lange in Ruhe: freie Puffer abgeben. Im
    /// Fluss nie: dort braucht der Pool seine Puffer gleich wieder (Neuanlage einer 1080p-Flaeche kostet mehr als das
    /// Halten). Befund im VM (`SpeicherBereicheTests`): ohne Leeren blieben nach dem Fluss 34 freie Decoder- und 49 freie
    /// Ausgabe-Puffer (250 MB) dauerhaft liegen, die Pools geben von sich aus nichts ab, solange niemand neue Puffer holt.
    private func leerlaufPruefen() {
        let grund: String? = lock.withLock {
            leerlaufGeplant = false
            guard !stat.beendet else { return nil }
            let jetzt = Date()
            let still = jetzt.timeIntervalSince(letzteAktivitaet)
            if still >= Self.leerlaufS {
                guard !geleertSeitAktivitaet else { return nil }
                geleertSeitAktivitaet = true
                return "leerlauf"
            }
            if _ruhe, !ruheGeleert, let r = ruheSeit, jetzt.timeIntervalSince(r) >= Self.leerlaufS {
                ruheGeleert = true
                return "ruhe"
            }
            // Zugriff seit dem Vormerken: erneut vormerken auf das Ende der Frist (sonst bliebe der letzte Zugriff
            // ohne Pruefung, wenn er in eine schon vorgemerkte fiel)
            var rest = Self.leerlaufS - still
            if _ruhe, !ruheGeleert, let r = ruheSeit { rest = min(rest, Self.leerlaufS - jetzt.timeIntervalSince(r)) }
            leerlaufPlanen(nachS: rest)
            return nil
        }
        if let grund { poolsLeeren(grund: grund) }
    }

    /// Freie Puffer aller Pools abgeben (`CVPixelBufferPoolFlush` excessBuffers): Decoder (Pool der VTDecompressionSession),
    /// kompakter Eingang, Zielpool, kompakte Ausgabe. Belegte Puffer bleiben; sie kommen spaeter in den Pool zurueck und
    /// werden beim naechsten Leeren abgegeben oder wiederverwendet.
    func poolsLeeren(grund: String) {
        eingang?.poolLeeren()
        kompakt?.poolLeeren()
        let ziel: CVPixelBufferPool? = lock.withLock { pool }
        if let ziel { CVPixelBufferPoolFlush(ziel, [.excessBuffers]) }
        // Flaechen des Decoders vor und nach dem Leeren (Befund 11: "geleert", aber 16 Flaechen 47,9 MB blieben, frei 7)
        let vorher = poolZaehler.stand().pools.first { $0.name == "decoder" }
        var dp: CFTypeRef?
        let st = VTSessionCopyProperty(session, key: kVTDecompressionPropertyKey_PixelBufferPool, allocator: kCFAllocatorDefault,
                                       valueOut: &dp)
        let decoder: String
        if st == noErr, let dp, CFGetTypeID(dp) == CVPixelBufferPoolGetTypeID() {
            let p = dp as! CVPixelBufferPool
            CVPixelBufferPoolFlush(p, [.excessBuffers])
            // Der Decoder gibt IOSurfaces aus (decoderAttribute). Ein Pool ohne IOSurface-Eigenschaften ist nicht der, aus
            // dem er ausgibt: im VM (Software-Decoder, Auftrag Engine 28 Punkt 5) liefert die Sitzung einen Nebenpool,
            // dessen Puffer keine IOSurface haben; die Ausgabeflaechen haelt der Decoder intern bis zum Ende der Sitzung.
            let attr = CVPixelBufferPoolGetPixelBufferAttributes(p) as? [String: Any]
            decoder = attr?[kCVPixelBufferIOSurfacePropertiesKey as String] != nil ? "geleert" : "nicht erreichbar (Pool ohne IOSurface)"
        } else if st == noErr, dp != nil {
            decoder = "anderer Typ"
        } else {
            decoder = "kein Pool (Status \(st))"
        }
        // Zahlen statt Vermutung: gibt der Flush nichts ab, haelt der Decoder die Flaechen selbst (Referenzbilder und
        // Ausgabe; erst invalidate gibt sie frei). "frei" heisst dabei nur: gerade nicht in Gebrauch (IOSurfaceIsInUse).
        var text = decoder
        if let vorher {
            let nachher = poolZaehler.stand().pools.first { $0.name == "decoder" }
            let n = nachher?.anzahl ?? 0, mb = nachher?.mb ?? 0
            text += String(format: ", Flaechen %d -> %d (%.1f -> %.1f MB)", vorher.anzahl, n, vorher.mb, mb)
            if decoder == "geleert", n >= vorher.anzahl, vorher.anzahl > 0 { text += ", der Decoder haelt sie" }
        }
        lock.withLock { stat.poolsGeleert += 1; stat.poolsGeleertGrund = grund; stat.decoderPoolLeeren = text }
    }

    /// Arbeit anstossen: nie auf dem Thread des Aufrufers (siehe `arbeit`), hoechstens einmal vorgemerkt
    private func verarbeiten() {
        let planen = lock.withLock { () -> Bool in
            guard !arbeitGeplant else { return false }
            arbeitGeplant = true
            return true
        }
        guard planen else { return }
        arbeit.async { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.arbeitGeplant = false }
            self.verarbeitenJetzt()
        }
    }

    /// Unter lock: laeuft der Aufruf laenger als `aufrufGrenzeS`? Beim ersten Mal wird er aufgegeben: sein Paar geht mit
    /// dem naechsten Quellbild je Rasterzeit hinaus (wie beim Aufholen), damit die Ausgabe in Reihenfolge weiterlaeuft;
    /// kommt er spaeter zurueck, wird sein Ergebnis verworfen.
    private func aufrufUeberfaellig() -> Bool {
        guard Self.aufrufGrenzeS > 0, let l = laufend else { return false }
        let dauer = Date().timeIntervalSince(l.beginn)
        guard dauer >= Self.aufrufGrenzeS else { return false }
        if !l.aufgegeben {
            laufend?.aufgegeben = true
            stat.ueberfaelligeAufrufe += 1
            stat.letzterUeberfaelligerAufrufMs = (dauer * 10000).rounded() / 10
            stat.letzterFehler = String(format: "Prozessor-Aufruf ueber %.0f ms: Notlauf mit Quellbildern", Self.aufrufGrenzeS * 1000)
            var alle = l.fertig
            for (t, p) in l.zwischen {
                if let sb = sampleBuffer(p < 0.5 ? l.a : l.b, pts: t, cacheKey: "quelle") { alle.append(sb); stat.uebersprungeneBilder += 1 }
            }
            alle.sort { CMTimeCompare($0.presentationTimeStamp, $1.presentationTimeStamp) < 0 }
            ergebnisse[l.index] = alle
            ausgeben()
        }
        return true
    }

    private func verarbeitenJetzt() {
        while true {
            // Takt vor dem Lock lesen (W5); unter dem Lock gilt dieser Stand fuer Anlauf, Latenzgrenze und Vorsprung
            let t = taktLesen()
            lock.lock()
            taktZuletzt = t
            if anlaufAktiv, !ruhtJetzt, !paare.isEmpty {
                if anlaufPaarWartet() {
                    lock.unlock()
                    anlaufWeckerStellen()
                    return
                }
                anlaufPaar()
                continue
            }
            // Die Ruhe braucht keinen Prozessor: sie wartet nicht auf einen laufenden Aufruf (Befund f657137-2)
            guard !paare.isEmpty else { lock.unlock(); return }
            var notlauf = false
            if !ruhtJetzt, inArbeit >= Self.maxInArbeit {
                guard aufrufUeberfaellig() else { lock.unlock(); return }
                notlauf = true
            }
            // Kalter Prozessor nach einer Luecke (Pause, Ruhe, Puffern): Anlauf mit Vorwaermen statt eines kalten Aufrufs
            if !ruhtJetzt, !notlauf, _anlaufQuelle, paare[0].b != nil, let e = letzterAufrufEnde,
               Self.kalt(lueckeS: Date().timeIntervalSince(e)) {
                anlaufNachLuecke(Date().timeIntervalSince(e))
                lock.unlock()
                continue
            }
            let paar = paare.removeFirst()
            let gen = generation
            if ruhtJetzt {
                // Originalrate: das Quellbild a zu seiner Zeit, b kommt als a des naechsten Paars
                var fertig: [CMSampleBuffer] = []
                // Dauer = Abstand zum naechsten Quellbild, nicht die Rasterdauer: mit 16,7 ms je Bild bei 41,7 ms Abstand
                // zeigte der Renderer die Bilder vorzeitig nacheinander und verwarf dann (Befund 206b016: 8,9 verworfen/s,
                // gemessen ein Wechsel alle 2 Takte bei 120 Hz statt alle 5)
                let dauer = Self.ruheDauer(a: paar.a.pts, b: paar.b?.pts, letzte: letzteQuellDauer)
                letzteQuellDauer = dauer
                if let sb = sampleBuffer(paar.a.ausgabe, pts: paar.a.pts, cacheKey: "quelle", dauer: dauer) {
                    fertig.append(sb)
                    if _ruhe { stat.ruheBilder += 1 } else { stat.vergleichBilder += 1 }
                }
                profilPunktFaellig()
                ergebnisse[paar.index] = fertig
                ausgeben()
                let cb = _onOutput
                lock.unlock()
                cb?()
                continue
            }
            let zeiten = rasterzeiten(a: paar.a.pts, b: paar.b?.pts)
            // Schnitt zwischen a und b: keine Zwischenbilder, das alte Bild steht bis zum Schnitt (b.pts), das neue ab dort;
            // die Rasterzeiten bleiben dieselben (Befund des Owners: Mischbilder an Schnitten)
            let urteil: Schnitterkennung.Urteil = paar.b == nil ? .interpolieren : schnitte.bewerte(paar.a.signatur, paar.b?.signatur)
            if urteil.wiederholen { schnittZaehlen(urteil, paar) }
            let ueberspringen = notlauf || (!urteil.wiederholen && paar.b != nil && latenzGrenze(zeiten))
            if notlauf { stat.notlaufPaare += 1 } else if ueberspringen { stat.uebersprungenePaare += 1 }
            profilPunktFaellig()
            // Beim Aufholen das naechstliegende Quellbild (wie 3:2 ohne Glaettung), am Schnitt das alte
            let schritte = ueberspringen ? Self.planNaechstes(zeiten) : Self.plan(zeiten, wiederholen: urteil.wiederholen)
            let zwischen: [(CMTime, Double)] = schritte.compactMap { t, s in if case .zwischen(let p) = s { return (t, p) } else { return nil } }
            var fertig: [CMSampleBuffer] = []
            for ((t, s), (_, p)) in zip(schritte, zeiten) {
                let quelle: Bild
                switch s {
                case .quelleA: quelle = paar.a
                case .quelleB: quelle = paar.b ?? paar.a
                case .zwischen: continue
                }
                guard let sb = sampleBuffer(quelle.ausgabe, pts: t, cacheKey: "quelle") else { continue }
                fertig.append(sb)
                if ueberspringen && p >= Self.durchreichPhase {
                    stat.uebersprungeneBilder += 1
                } else if urteil.wiederholen && p >= Self.durchreichPhase {
                    stat.wiederholt += 1
                } else {
                    stat.durchgereicht += 1
                }
            }
            guard let b = paar.b, !zwischen.isEmpty, let pool else {
                ergebnisse[paar.index] = fertig
                ausgeben()
                let cb = _onOutput
                lock.unlock()
                cb?()
                continue
            }
            // Zielpuffer aus dem Pool, Farbattachments vom Quellbild uebernehmen (PQ, BT.2020, Mastering, CLL)
            var ziele: [CVPixelBuffer] = []
            for _ in zwischen {
                guard let pb = fluechtig.holen("ziel", pool) else { break }
                poolZaehler.sieh("ziel", pb)
                CVBufferPropagateAttachments(paar.a.buffer, pb)
                if let fa = farbAttachments, CFDictionaryGetCount(CVBufferCopyAttachments(pb, .shouldPropagate)) == 0 {
                    CVBufferSetAttachments(pb, fa, .shouldPropagate)
                }
                ziele.append(pb)
            }
            guard ziele.count == zwischen.count else {
                stat.prozessorFehler += 1; stat.letzterFehler = "kein Zielpuffer"
                ergebnisse[paar.index] = fertig; ausgeben()
                let cb = _onOutput
                lock.unlock()
                cb?()
                continue
            }
            inArbeit += 1
            aufrufe.beginn()
            stat.prozessorAufrufe += 1
            if stat.anlauf.ersterAufrufBeginnMs == nil { stat.anlauf.ersterAufrufBeginnMs = msSeitReset() }
            let fortlaufend = !paar.erstesNachReset && letzterProzessorB.isValid && CMTimeCompare(paar.a.pts, letzterProzessorB) == 0
            let art = paar.erstesNachReset ? "nach_reset" : (nachRuhe ? "nach_ruhe" : (fortlaufend ? "fortlaufend" : "nicht_fortlaufend"))
            if !fortlaufend { stat.nichtFortlaufend += 1 }
            nachRuhe = false
            letzterProzessorB = b.pts
            let vorsprungJetzt = taktZuletzt.map { CMTimeSubtract(zwischen[0].0, $0.zeit).seconds * 1000 }
            laufend = Laufend(index: paar.index, beginn: Date(), fertig: fertig, zwischen: zwischen, a: paar.a.ausgabe, b: b.ausgabe)
            lock.unlock()
            // Watchdog: nach der Grenze nachsehen, ob der Aufruf noch laeuft (dann Notlauf)
            if Self.aufrufGrenzeS > 0 {
                arbeit.asyncAfter(deadline: .now() + Self.aufrufGrenzeS + 0.01) { [weak self] in self?.verarbeiten() }
            }

            let t0 = Date()
            let phasen = zwischen.map { Float($0.1) }
            let auftrag = Auftrag(paar: paar, ziele: ziele, zeiten: zwischen.map(\.0), fertig: fertig)
            let abschluss: @Sendable (Error?) -> Void = { [weak self] error in
                guard let self else { return }
                let ms = Date().timeIntervalSince(t0) * 1000
                // Kompakt wandeln, bevor der Lock genommen wird (die RGhA-Ziele gehen danach an den Pool zurueck)
                let ziele = error == nil ? auftrag.ziele.map(self.fuerAusgabe) : auftrag.ziele
                // PAR und Apertur wie das Original (Befund Apple TV 12.11.2026, Balken links): nicht darauf verlassen,
                // dass Prozessor und Ausgabestufe die Anhaengungen passend weiterreichen
                if error == nil { for z in ziele { BildGeometrie.uebertragen(von: auftrag.paar.a.ausgabe, auf: z) } }
                // Arbeitsgroesse: ohne Hochskalierung passten die Zwischenbilder nicht zu den Originalen (Ausgabestufe
                // gescheitert): wie ein Fehler des Prozessors, das Paar geht ohne Zwischenbilder hinaus
                var error = error
                if error == nil, self.arbeitsgroesse != nil, ziele.contains(where: { CVPixelBufferGetWidth($0) != self.quellBreite }) {
                    error = GlaettungFehler.konfiguration("Hochskalieren gescheitert")
                }
                lock.lock()
                guard gen == generation else { lock.unlock(); return }
                inArbeit -= 1
                letzterAufrufEnde = Date()
                let aufgegeben = laufend?.index == auftrag.paar.index && laufend?.aufgegeben == true
                if laufend?.index == auftrag.paar.index { laufend = nil }
                if aufgegeben {
                    // Sein Platz ging im Notlauf mit Quellbildern hinaus: Ergebnis verwerfen, Zeit festhalten
                    prozessorMsSumme += ms
                    stat.prozessorMsMax = max(stat.prozessorMsMax, ms)
                    stat.letzterUeberfaelligerAufrufMs = (ms * 10).rounded() / 10
                    let cb = _onOutput
                    lock.unlock()
                    cb?()
                    verarbeiten()
                    return
                }
                prozessorMsSumme += ms
                stat.prozessorMsMax = max(stat.prozessorMsMax, ms)
                if ms >= Self.spitzeMs {
                    stat.spitzenGesamt += 1
                    var sp = Spitze()
                    sp.t = (Date().timeIntervalSince(geschaffen) * 10).rounded() / 10
                    sp.pts = (auftrag.paar.a.pts.seconds * 1000).rounded() / 1000
                    sp.ms = (ms * 10).rounded() / 10
                    sp.art = art
                    sp.vorsprungMs = vorsprungJetzt.flatMap { $0.isFinite ? ($0 * 10).rounded() / 10 : nil }
                    sp.wartendAusgabe = ausgabe.count
                    sp.speicherMB = Self.speicherMB()
                    stat.spitzen.append(sp)
                    if stat.spitzen.count > Self.spitzenAnzahl { stat.spitzen.removeFirst(stat.spitzen.count - Self.spitzenAnzahl) }
                }
                prozessorMsSchaetzung += (ms - prozessorMsSchaetzung) * 0.1
                profilProzessorMsSumme += ms; profilProzessorN += 1; profilProzessorMax = max(profilProzessorMax, ms)
                if stat.anlauf.ersterAufrufMs == nil {
                    stat.anlauf.ersterAufrufMs = (ms * 10).rounded() / 10
                    if let error { stat.anlauf.ersterAufrufFehler = Self.fehlerText(error) }
                }
                var alle = auftrag.fertig
                if let error {
                    stat.prozessorFehler += 1
                    stat.letzterFehler = Self.fehlerText(error)
                } else {
                    for (pb, t) in zip(ziele, auftrag.zeiten) {
                        if let sb = sampleBuffer(pb, pts: t, cacheKey: "ziel") { alle.append(sb); stat.zwischenbilder += 1 }
                    }
                    if !ersteZwischenPTS.isValid, let t = auftrag.zeiten.first { ersteZwischenPTS = t }
                }
                let lat = Date().timeIntervalSince(auftrag.paar.a.eingereicht) * 1000
                latenzMsSumme += lat; latenzN += 1; stat.latenzMsMax = max(stat.latenzMsMax, lat)
                profilLatenzSumme += lat; profilLatenzN += 1
                alle.sort { CMTimeCompare($0.presentationTimeStamp, $1.presentationTimeStamp) < 0 }
                if Self.debug {
                    print(String(format: "[Wandler] Paar %d a=%.4f b=%.4f Phasen %@ -> %d Bilder %@ Fehler=%@", auftrag.paar.index, auftrag.paar.a.pts.seconds,
                                 auftrag.paar.b?.pts.seconds ?? -1, "\(phasen)", alle.count,
                                 alle.map { String(format: "%.4f", $0.presentationTimeStamp.seconds) }.joined(separator: " "), error.map { "\($0)" } ?? "-"))
                }
                ergebnisse[auftrag.paar.index] = alle
                ausgeben()
                let cb = _onOutput
                lock.unlock()
                cb?()
                verarbeiten()
            }
            let erstes = !fortlaufend
            let zaehler = aufrufe
            let ende: @Sendable (Error?) -> Void = { error in abschluss(error); zaehler.ende() }
            prozessorQueue.async { [weak self] in
                guard let self else { zaehler.ende(); return }
                if !self.starteProzessor(a: paar.a, b: b, phasen: phasen, ziele: ziele, erstes: erstes, abschluss: ende) {
                    ende(GlaettungFehler.prozessor("Parameter abgelehnt (Phasen \(phasen))"))
                }
            }
        }
    }

    /// Entscheidung im Anlauf, ohne Prozessor testbar: wartet das naechste Paar auf das Ende des Vorwaermens, statt als
    /// Quellbild hinauszugehen? Nur solange das Vorwaermen laeuft (sonst gaebe es nichts, worauf es wartet) und schon
    /// `anlaufMindestQuellbilder` draussen sind (Preroll). Steht der Takt (Vorrat, Pause) oder fehlt er (offline), braucht
    /// niemand mehr Bilder: warten. Laeuft er, geht das naechste Quellbild hinaus, sobald das Ausgegebene weniger als
    /// `anlaufVorlaufMs` vor dem Takt liegt (`vorsprungMs`: Ende des letzten ausgegebenen Bilds minus Takt).
    /// Nach einer Luecke (`preroll` false) gilt die Mindestzahl nicht: die Ausgabe vor der Luecke reicht schon voraus.
    public static func anlaufWarten(vorwaermenLaeuft: Bool, quellbilder: Int, taktLaeuft: Bool, vorsprungMs: Double?,
                                    vorlaufMs: Double = anlaufVorlaufMs, preroll: Bool = true) -> Bool {
        guard vorlaufMs > 0, vorwaermenLaeuft, !preroll || quellbilder >= anlaufMindestQuellbilder else { return false }
        guard taktLaeuft else { return true }
        guard let v = vorsprungMs, v.isFinite else { return false }
        return v >= vorlaufMs
    }

    /// Unter lock: `anlaufWarten` fuer das naechste Paar mit dem aktuellen Stand
    private func anlaufPaarWartet() -> Bool {
        let laeuft = taktZuletzt?.laeuft ?? false
        var vorsprung: Double?
        if laeuft, let t = taktZuletzt, letzteAusgabePTS.isValid {
            vorsprung = CMTimeSubtract(CMTimeAdd(letzteAusgabePTS, letzteQuellDauer), t.zeit).seconds * 1000
        }
        let warten = Self.anlaufWarten(vorwaermenLaeuft: vorwaermenGestartet, quellbilder: stat.anlauf.quellbilder,
                                       taktLaeuft: laeuft, vorsprungMs: vorsprung, preroll: anlaufNachReset)
        if warten, stat.anlauf.wartenAbMs == nil { stat.anlauf.wartenAbMs = msSeitReset() }
        return warten
    }

    /// Warten im Anlauf: alle 10 ms nachsehen (der Takt kann anlaufen, das Ausgegebene schrumpft), bis das Vorwaermen
    /// fertig ist; dessen Ende ruft `verarbeiten` ohnehin. Hoechstens ein Nachsehen geplant.
    private func anlaufWeckerStellen() {
        let stellen = lock.withLock { () -> Bool in
            guard !anlaufWeckerGestellt else { return false }
            anlaufWeckerGestellt = true
            return true
        }
        guard stellen else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.01) { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.anlaufWeckerGestellt = false }
            self.verarbeiten()
        }
    }

    /// Unter lock (gibt ihn frei): ein Paar im Anlauf. Das Quellbild a geht zu seiner Zeit hinaus (wie in der Ruhe, Dauer
    /// bis b), unabhaengig von laufenden Aufrufen. Beim ersten Paar mit Folgebild startet das Vorwaermen: ein echter
    /// Aufruf mit diesem Paar (`submissionMode` random), dessen Zwischenbilder verworfen werden. Ist er fertig (auch mit
    /// Fehler), endet der Anlauf; das naechste Paar rechnet Zwischenbilder und schliesst fortlaufend an, wenn es das
    /// Folgepaar ist. Die Latenzgrenze greift danach wie sonst (der Takt laeuft dann meist schon).
    private func anlaufPaar() {
        let paar = paare.removeFirst()
        let gen = generation
        let dauer = Self.ruheDauer(a: paar.a.pts, b: paar.b?.pts, letzte: letzteQuellDauer)
        letzteQuellDauer = dauer
        var fertig: [CMSampleBuffer] = []
        if let sb = sampleBuffer(paar.a.ausgabe, pts: paar.a.pts, cacheKey: "quelle", dauer: dauer) {
            fertig.append(sb); stat.anlauf.quellbilder += 1; stat.durchgereicht += 1
        }
        ergebnisse[paar.index] = fertig
        ausgeben()
        var vorwaermen: (a: Bild, b: Bild, phasen: [Float], ziele: [CVPixelBuffer])?
        if !vorwaermenGestartet, let b = paar.b, let pool, inArbeit < Self.maxInArbeit {
            let phasen = rasterzeiten(a: paar.a.pts, b: b.pts).map(\.1)
                .filter { $0 >= Self.durchreichPhase && $0 <= 1 - Self.durchreichPhase }.map { Float($0) }
            var ziele: [CVPixelBuffer] = []
            for _ in phasen {
                guard let pb = fluechtig.holen("ziel", pool) else { break }
                poolZaehler.sieh("ziel", pb)
                ziele.append(pb)
            }
            if !phasen.isEmpty, ziele.count == phasen.count {
                vorwaermenGestartet = true
                inArbeit += 1
                aufrufe.beginn()
                stat.anlauf.ersterAufrufBeginnMs = msSeitReset()
                letzterProzessorB = b.pts
                vorwaermen = (paar.a, b, phasen, ziele)
            }
        }
        let cb = _onOutput
        lock.unlock()
        cb?()
        guard let v = vorwaermen else { return }
        let t0 = Date()
        let pts = v.a.pts
        let ende: @Sendable (Error?) -> Void = { [weak self] error in
            guard let self else { return }
            let ms = Date().timeIntervalSince(t0) * 1000
            self.lock.lock()
            guard gen == self.generation else { self.lock.unlock(); return }
            self.inArbeit -= 1
            self.letzterAufrufEnde = Date()
            self.stat.anlauf.ersterAufrufMs = (ms * 10).rounded() / 10
            if let error { self.stat.anlauf.ersterAufrufFehler = Self.fehlerText(error) }
            if ms >= Self.spitzeMs {
                self.stat.spitzenGesamt += 1
                var sp = Spitze()
                sp.t = (Date().timeIntervalSince(self.geschaffen) * 10).rounded() / 10
                sp.pts = (pts.seconds * 1000).rounded() / 1000
                sp.ms = (ms * 10).rounded() / 10
                sp.art = "anlauf"
                sp.wartendAusgabe = self.ausgabe.count
                sp.speicherMB = Self.speicherMB()
                self.stat.spitzen.append(sp)
                if self.stat.spitzen.count > Self.spitzenAnzahl { self.stat.spitzen.removeFirst(self.stat.spitzen.count - Self.spitzenAnzahl) }
            }
            self.anlaufAktiv = false
            self.lock.unlock()
            self.verarbeiten()
        }
        let zaehler = aufrufe
        let endeGezaehlt: @Sendable (Error?) -> Void = { error in ende(error); zaehler.ende() }
        prozessorQueue.async { [weak self] in
            guard let self else { zaehler.ende(); return }
            if !self.starteProzessor(a: v.a, b: v.b, phasen: v.phasen, ziele: v.ziele, erstes: true, abschluss: endeGezaehlt) {
                endeGezaehlt(GlaettungFehler.prozessor("Vorwaermen abgelehnt (Phasen \(v.phasen))"))
            }
        }
    }

    /// Unter lock: Latenzgrenze fuer ein Paar mit Zwischenbildern. Vorsprung = erste Zwischenzeit minus Takt; reicht er
    /// nicht fuer die geschaetzte Prozessorzeit plus ein Ausgabebild, beginnt das Aufholen (keine Zwischenbilder, das alte
    /// Bild steht auf dem Raster, kein Prozessor-Aufruf); es endet, wenn der Vorsprung wieder zwei Ausgabebilder ueber der
    /// Grenze liegt. Ohne Takt oder bei stehendem Takt (Preroll, Pause) keine Grenze.
    private func latenzGrenze(_ zeiten: [(CMTime, Double)]) -> Bool {
        guard Self.aufholenAn, let tk = taktZuletzt, tk.laeuft,
              let erste = zeiten.first(where: { $0.1 >= Self.durchreichPhase && $0.1 <= 1 - Self.durchreichPhase }) else { return false }
        let vorsprung = CMTimeSubtract(erste.0, tk.zeit).seconds * 1000
        guard vorsprung.isFinite else { return false }
        stat.vorsprungMsLetzter = (vorsprung * 10).rounded() / 10
        stat.vorsprungMsMin = min(stat.vorsprungMsMin ?? vorsprung, vorsprung)
        profilVorsprungMin = min(profilVorsprungMin ?? vorsprung, vorsprung)
        let vorher = aufholen.aktiv
        let u = aufholen.ueberspringen(vorsprungMs: vorsprung, prozessorMs: prozessorMsSchaetzung, bildMs: ausgabeDauer.seconds * 1000)
        if u && !vorher { stat.aufholPhasen += 1 }
        return u
    }

    /// Entscheidung der Latenzgrenze, ohne Prozessor testbar
    public struct Aufholen: Sendable {
        public private(set) var aktiv = false
        public init() {}
        /// true: dieses Paar ohne Zwischenbilder. Beginnt, wenn der Vorsprung unter Prozessorzeit plus ein Bild faellt,
        /// endet, wenn er wieder `aufholReserveBilder` Bilder darueber liegt.
        public mutating func ueberspringen(vorsprungMs: Double, prozessorMs: Double, bildMs: Double) -> Bool {
            let grenze = prozessorMs + bildMs
            if aktiv {
                if vorsprungMs > grenze + BildratenWandler.aufholReserveBilder * bildMs { aktiv = false }
            } else if vorsprungMs < grenze {
                aktiv = true
            }
            return aktiv
        }
    }

    /// Unter lock: alle `profilAbstandS` Sekunden einen Punkt in den Verlauf (Zahlen seit dem vorigen Punkt)
    private func profilPunktFaellig() {
        let jetzt = Date()
        guard jetzt.timeIntervalSince(profilAb) >= Self.profilAbstandS else { return }
        var p = Profilpunkt(t: (jetzt.timeIntervalSince(geschaffen) * 10).rounded() / 10)
        p.paare = stat.prozessorAufrufe + stat.uebersprungenePaare - profilBasis.paare
        p.interpoliert = stat.zwischenbilder - profilBasis.interpoliert
        p.uebersprungen = stat.uebersprungenePaare - profilBasis.uebersprungen
        p.ruhe = stat.ruheBilder - profilBasis.ruhe
        p.prozessorMsMittel = profilProzessorN > 0 ? (profilProzessorMsSumme / Double(profilProzessorN) * 10).rounded() / 10 : 0
        p.prozessorMsMax = (profilProzessorMax * 10).rounded() / 10
        p.latenzMsMittel = profilLatenzN > 0 ? (profilLatenzSumme / Double(profilLatenzN) * 10).rounded() / 10 : 0
        p.signaturUsMittel = profilSignaturN > 0 ? (profilSignaturSumme / Double(profilSignaturN)).rounded() : 0
        p.vorsprungMsMin = profilVorsprungMin.map { ($0 * 10).rounded() / 10 }
        p.wartendPaare = paare.count; p.wartendAusgabe = ausgabe.count; p.decodesInArbeit = decodesInArbeit
        p.sortierpuffer = sortierpuffer.count
        p.speicherMB = Self.speicherMB()
        let sp = speicherStand(prozessMB: p.speicherMB)
        p.bilderMB = sp.eindeutigMB
        p.rendererBilder = sp.halter.first { $0.name == "renderer" }?.anzahl ?? 0
        verlauf.append(p)
        if verlauf.count > Self.profilPunkte { verlauf.removeFirst(verlauf.count - Self.profilPunkte) }
        // Basis fuer den naechsten Abschnitt (Zaehlerstaende, nicht Abschnittswerte)
        profilBasis.paare = stat.prozessorAufrufe + stat.uebersprungenePaare
        profilBasis.interpoliert = stat.zwischenbilder
        profilBasis.uebersprungen = stat.uebersprungenePaare
        profilBasis.ruhe = stat.ruheBilder
        profilAb = jetzt
        profilProzessorMsSumme = 0; profilProzessorN = 0; profilProzessorMax = 0
        profilLatenzSumme = 0; profilLatenzN = 0; profilSignaturSumme = 0; profilSignaturN = 0
        profilVorsprungMin = nil
    }

    /// Unter lock: Speicher je Halter. Renderer = ausgehaendigt und noch nicht vorbei (Ende nach dem Takt; ohne Takt
    /// die letzten 24); Ausgabe = wartend im Wandler; Ergebnisse = fertige Paare, die auf ein frueheres warten; Paare und
    /// Sortierpuffer = Quellbilder (mit dem vorherigen). Laufende Aufrufe halten zusaetzlich ihre Ziele (nicht gezaehlt,
    /// hoechstens 3 aus dem Zielpool, im Rest).
    private func speicherStand(prozessMB: Double? = nil) -> Speicher {
        if _takt != nil || _taktLesenZumTest != nil, let jetzt = taktZuletzt?.zeit {
            ausgehaendigt.removeAll { CMTimeCompare($0.ende, jetzt) < 0 }
        }
        var gesehen = Set<UInt64>()
        var eindeutigBytes = 0
        var alleHalterPosten: [Posten] = []
        func halter(_ name: String, _ puffer: [Posten]) -> Speicher.Halter {
            alleHalterPosten += puffer
            var h = Speicher.Halter(name: name)
            var bytes = 0
            var formate: [String: Int] = [:]
            // Jedes Bild einmal je Halter (b eines Paares ist a des naechsten; bis 405b2b6 doppelt gezaehlt)
            var imHalter = Set<UInt64>()
            for p in puffer where imHalter.insert(p.schluessel).inserted {
                h.anzahl += 1; bytes += p.bytes
                formate[DecoderProbe.fourCC(p.format), default: 0] += 1
                if gesehen.insert(p.schluessel).inserted { eindeutigBytes += p.bytes }
            }
            h.mb = (Double(bytes) / 1_048_576 * 10).rounded() / 10
            h.formate = formate.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            return h
        }
        // Beim Renderer: noch nicht vorbei (ohne Takt die letzten 24) und noch lebendig (Puffer ohne IOSurface: zaehlen)
        let lebend = ausgehaendigt.filter { $0.flaeche != nil || $0.posten.flaecheID == nil }
        let renderer = _takt == nil ? Array(lebend.suffix(24)) : lebend
        var quellen = paare.flatMap { [$0.a.buffer] + ($0.b.map { [$0.buffer] } ?? []) }
        if let v = vorheriges { quellen.append(v.buffer) }
        var sp = Speicher()
        sp.halter = [
            halter("renderer", renderer.map(\.posten)),
            halter("ausgabe", ausgabe.compactMap { CMSampleBufferGetImageBuffer($0) }.map(Posten.init)),
            halter("ergebnisse", ergebnisse.values.flatMap { $0.compactMap { CMSampleBufferGetImageBuffer($0) } }.map(Posten.init)),
            halter("paare", quellen.map(Posten.init)),
            halter("sortierpuffer", sortierpuffer.map(\.buffer).map(Posten.init)),
        ]
        var lauf = Speicher.Halter(name: "decodes_in_arbeit")
        lauf.anzahl = decodesInArbeit
        sp.halter.append(lauf)
        sp.prozessMB = prozessMB ?? Self.speicherMB()
        sp.grundMB = (grundMB * 10).rounded() / 10
        sp.einrichtungMB = (einrichtungMB * 10).rounded() / 10
        sp.eindeutigAnzahl = gesehen.count
        sp.eindeutigMB = (Double(eindeutigBytes) / 1_048_576 * 10).rounded() / 10
        sp.restMB = ((sp.prozessMB - sp.grundMB - sp.eindeutigMB) * 10).rounded() / 10
        // Pools dazu: jede Flaeche einmal (Halter-Puffer stammen aus den Pools)
        // Erst fegen: was seit dem letzten Herausholen frei wurde (Pause, Ende des Flusses), wird jetzt fluechtig
        fluechtig.fegenAlle()
        let fl = fluechtig.stand()
        let ps = poolZaehler.stand()
        sp.pools = ps.pools.map { h in
            var h = h
            h.fluechtig = fl.anzahl[h.name] ?? 0
            h.fluechtigMB = fl.mb[h.name] ?? 0
            return h
        }
        sp.poolsFluechtigAn = fluechtig.an
        sp.poolsFluechtigMB = (fl.mbGesamt * 10).rounded() / 10
        sp.fluechtigGesetzt = fl.gesetzt; sp.fluechtigFest = fl.fest; sp.fluechtigGeleert = fl.geleert
        var flaechen = ps.flaechen
        var ohneFlaeche = 0
        for p in alleHalterPosten {
            if let id = p.flaecheID { flaechen[id] = p.bytes } else { ohneFlaeche += p.bytes }
        }
        let mit = Double(flaechen.values.reduce(0, +) + ohneFlaeche) / 1_048_576
        sp.mitPoolsMB = (mit * 10).rounded() / 10
        sp.restOhnePoolsMB = ((sp.prozessMB - sp.grundMB - mit) * 10).rounded() / 10
        return sp
    }

    /// Speicher des Prozesses (phys_footprint, wie Xcode und der Aktivitaetsanzeige) in MB
    /// Fussabdruck des Prozesses in MB (`phys_footprint`, wie die Speichergrenze von tvOS/iOS ihn zaehlt)
    public static var fussabdruckMB: Double { speicherMB() }

    static func speicherMB() -> Double {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
        }
        return r == KERN_SUCCESS ? (Double(info.phys_footprint) / 1_048_576 * 10).rounded() / 10 : 0
    }

    /// Unter lock: Zaehler und letzter Schnitt fuer Diagnose und HUD
    private func schnittZaehlen(_ u: Schnitterkennung.Urteil, _ paar: Paar) {
        switch u {
        case .schnitt: stat.schnitteErkannt += 1
        case .helligkeitssprung: stat.helligkeitsspruenge += 1
        case .nachlauf: stat.nachlauf += 1
        case .interpolieren: return
        }
        if u != .nachlauf {
            stat.letzterSchnittS = paar.b?.pts.seconds
            stat.letzterSchnittWert = schnitte.letzterVergleich.map { Double($0.wert) }
            stat.letzterSchnittMedian = Double(schnitte.median)
        }
        if Self.debug, let v = schnitte.letzterVergleich {
            print(String(format: "[Wandler] %@ bei %.3f s: Wert %.3f (Histogramm %.3f, Bloecke %.3f, Helligkeit %.3f)", u.rawValue,
                         paar.b?.pts.seconds ?? -1, v.wert, v.histogramm, v.bloecke, v.helligkeit))
        }
    }

    /// Startet einen Prozessor-Aufruf; false, wenn die Parameter nicht gebaut werden konnten.
    private func starteProzessor(a: Bild, b: Bild, phasen: [Float], ziele: [CVPixelBuffer], erstes: Bool,
                                 abschluss: @escaping @Sendable (Error?) -> Void) -> Bool {
        if let attrappe {
            guard let aPB = eingang.map({ $0.fuerProzessor(a.buffer) }) ?? a.buffer,
                  let bPB = eingang.map({ $0.fuerProzessor(b.buffer) }) ?? b.buffer else { return false }
            if eingang != nil {
                if aPB !== a.buffer { poolZaehler.sieh("eingang", aPB) }
                if bPB !== b.buffer { poolZaehler.sieh("eingang", bPB) }
            }
            attrappe(aPB, bPB, ziele, abschluss)
            return true
        }
        #if targetEnvironment(simulator)
        return false
        #else
        // Kompakter Eingang: das Paar erst hier nach RGhA (b ist beim naechsten Paar a und wird nicht zweimal gewandelt)
        guard let aPB = eingang.map({ $0.fuerProzessor(a.buffer) }) ?? a.buffer,
              let bPB = eingang.map({ $0.fuerProzessor(b.buffer) }) ?? b.buffer else { return false }
        if eingang != nil {
            if aPB !== a.buffer { poolZaehler.sieh("eingang", aPB) }
            if bPB !== b.buffer { poolZaehler.sieh("eingang", bPB) }
        }
        // Unter dem Lock lesen: `invalidate` nimmt ihn dort weg (danach kein neuer Aufruf mehr)
        guard #available(macOS 15.4, iOS 26, tvOS 26, *), let p = lock.withLock({ prozessor }) as? VTFrameProcessor,
              let quelle = VTFrameProcessorFrame(buffer: aPB, presentationTimeStamp: a.pts),
              let naechstes = VTFrameProcessorFrame(buffer: bPB, presentationTimeStamp: b.pts) else { return false }
        let zielFrames = zip(ziele, phasen).compactMap { pb, ph -> VTFrameProcessorFrame? in
            let t = CMTimeAdd(a.pts, CMTimeMultiplyByFloat64(CMTimeSubtract(b.pts, a.pts), multiplier: Double(ph)))
            return VTFrameProcessorFrame(buffer: pb, presentationTimeStamp: t)
        }
        guard zielFrames.count == ziele.count else { return false }
        switch modus {
        case .hoheQualitaet:
            #if os(macOS) || os(iOS)
            guard let params = VTFrameRateConversionParameters(sourceFrame: quelle, nextFrame: naechstes, opticalFlow: nil,
                                                               interpolationPhase: phasen,
                                                               submissionMode: erstes ? .random : .sequential,
                                                               destinationFrames: zielFrames) else { return false }
            p.process(parameters: params) { _, error in abschluss(error) }
            return true
            #else
            return false
            #endif
        case .niedrigeLatenz:
            guard #available(macOS 26, iOS 26, tvOS 26, *),
                  let params = VTLowLatencyFrameInterpolationParameters(sourceFrame: naechstes, previousFrame: quelle,
                                                                        interpolationPhase: phasen, destinationFrames: zielFrames) else { return false }
            p.process(parameters: params) { _, error in abschluss(error) }
            return true
        case .aus:
            return false
        }
        #endif
    }

    /// Unter lock: fertige Paare in Reihenfolge in die Ausgabe schieben.
    private func ausgeben() {
        while let r = ergebnisse[naechsteAusgabeIndex] {
            ergebnisse[naechsteAusgabeIndex] = nil
            naechsteAusgabeIndex += 1
            for sb in r {
                let t = sb.presentationTimeStamp
                if letzteAusgabePTS.isValid, CMTimeCompare(t, letzteAusgabePTS) <= 0 { stat.zuSpaet += 1; continue }
                letzteAusgabePTS = t
                ausgabe.append(sb)
            }
        }
    }

    /// Unter lock: CMSampleBuffer um einen Pixelpuffer, Formatbeschreibung je Puffersorte einmal gebaut. `pb` ist schon
    /// die Fassung fuer die Ausgabe (`fuerAusgabe`, ausserhalb des Locks): hier wird nie gewandelt.
    private func sampleBuffer(_ pb: CVPixelBuffer, pts: CMTime, cacheKey: String, dauer: CMTime? = nil) -> CMSampleBuffer? {
        let key = "\(cacheKey)-\(CVPixelBufferGetPixelFormatType(pb))-\(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))"
        var fd = formatCache[key]
        // Die Formatbeschreibung entsteht aus den Anhaengungen (PAR, Apertur, Farbe): passt die gemerkte nicht mehr zum
        // Bild (andere Anhaengungen), neu bauen, sonst skaliert der Renderer nach dem ersten Bild dieser Sorte
        if let f = fd, !CMVideoFormatDescriptionMatchesImageBuffer(f, imageBuffer: pb) {
            fd = nil
            stat.formatNeu += 1
        }
        if fd == nil {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &f)
            fd = f
            formatCache[key] = f
        }
        guard let fd else { return nil }
        var timing = CMSampleTimingInfo(duration: dauer ?? ausgabeDauer, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        let st = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescription: fd,
                                                 sampleTiming: &timing, sampleBufferOut: &sb)
        if let sb {
            CMSetAttachment(sb, key: BildGeometrie.artSchluessel, value: (cacheKey == "ziel" ? "zwischen" : "quelle") as CFString,
                            attachmentMode: kCMAttachmentMode_ShouldNotPropagate)
        } else {
            stat.letzterFehler = String(format: "CMSampleBufferCreateReadyWithImageBuffer %d (%@)", st, key)
            if Self.debug { print("[Wandler] " + stat.letzterFehler!) }
        }
        return sb
    }

    // MARK: - Ausgang

    /// Naechstes Ausgabebild in PTS-Reihenfolge (unkomprimiert), nil wenn gerade nichts bereit ist.
    public func dequeue() -> CMSampleBuffer? {
        let sb = lock.withLock { () -> CMSampleBuffer? in
            guard !ausgabe.isEmpty else { return nil }
            aktivitaet()
            stat.ausgegeben += 1
            let sb = ausgabe.removeFirst()
            if stat.anlauf.ersteAusgabeMs == nil {
                stat.anlauf.ersteAusgabeMs = msSeitReset()
                stat.anlauf.ersteAusgabePTS = (sb.presentationTimeStamp.seconds * 1000).rounded() / 1000
            }
            if stat.anlauf.erstesZwischenbildMs == nil, ersteZwischenPTS.isValid, CMTimeCompare(sb.presentationTimeStamp, ersteZwischenPTS) >= 0 {
                stat.anlauf.erstesZwischenbildMs = msSeitReset()
                stat.anlauf.erstesZwischenbildPTS = (ersteZwischenPTS.seconds * 1000).rounded() / 1000
            }
            if let pb = CMSampleBufferGetImageBuffer(sb) {
                let d = sb.duration.isValid && sb.duration.seconds > 0 ? sb.duration : ausgabeDauer
                ausgehaendigt.append(Ausgehaendigt(posten: Posten(pb), flaeche: CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue(),
                                                   ende: CMTimeAdd(sb.presentationTimeStamp, d)))
                if ausgehaendigt.count > 240 { ausgehaendigt.removeFirst(ausgehaendigt.count - 240) }
            }
            return sb
        }
        if sb != nil { verarbeiten() }
        return sb
    }

    public var ausgabeWartend: Int { lock.withLock { ausgabe.count } }

    /// PTS des naechsten Ausgabebilds, ohne es abzuholen (Vorlaufgrenze des Feeders, Weiche)
    public var naechstePTS: CMTime? { lock.withLock { ausgabe.first?.presentationTimeStamp } }
}
