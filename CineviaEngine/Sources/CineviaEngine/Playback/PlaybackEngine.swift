import AVFoundation
import CoreMedia
import Foundation
import Observation
import VideoToolbox

/// Spur fuer die Anzeige.
public struct TrackSummary: Identifiable, Sendable, Hashable {
    public var number: UInt64
    public var kind: String
    public var codec: String
    public var language: String
    public var name: String?
    public var isDefault: Bool
    /// Kann die Engine diese Spur wiedergeben?
    public var isPlayable: Bool
    public var detail: String
    /// Warum nicht spielbar, fuer die Oberflaeche (Ton: "nicht spielbar, Umwandler noetig")
    public var note: String?
    /// Bilduntertitel, die der Server als PNG liefert (`addServerSubtitles`), statt des eigenen Dekoders
    public var isServerImages = false
    /// Untertiteldatei neben dem Film, die der Server als Text liefert (`addServerTextSubtitles`, Spur ab 10001)
    public var isServerFile = false
    /// Untertitel fuer Hoergeschaedigte (SDH; bisher nur aus dem Namen einer Untertiteldatei)
    public var isSDH = false
    /// Vom Server per Texterkennung aus einer Bildspur gewonnen (`untertitel_erkennen`, Datei `….ocr.vtt`): kann Lesefehler
    /// enthalten, die Bildspur bleibt die Referenz
    public var isRecognized = false
    /// Spielt, aber hoerbar eingeschraenkt (DTS ueber den eigenen Kern-Decoder): Spurliste zeigt "Ton eingeschraenkt"
    public var isLimited = false
    /// Tonspur aus der Tondatei des Servers (Begleitton, E-AC-3)
    public var isBegleitton = false
    public var id: UInt64 { number }
}

/// Zahlen fuer Diagnose und Protokoll (Simulator, Mac, spaeter Apple TV).
public struct PlaybackDiagnostics: Sendable, Codable {
    public var state: String
    public var time: Double
    public var rate: Float
    public var duration: Double
    public var videoEnqueued = 0
    public var videoHidden = 0
    public var audioEnqueued = 0
    public var audioDropped = 0
    public var videoQueued = 0
    public var audioQueued = 0
    public var endOfStream = false
    public var videoRendererStatus = ""
    public var videoRendererError: String?
    public var audioRendererStatus = ""
    public var audioRendererError: String?
    public var readyForDisplay = false
    public var displayedPixelFormat: String?
    public var displayedSize: String?
    /// Anzeige-Seitenverhaeltnis nach Pixel-Seitenverhaeltnis ("16:9") und das PAR selbst ("64:45", nil = quadratisch);
    /// displayedAspect aus der Anhaengung des gezeigten Bildes (danach skaliert die Layer), sonst aus dem Format
    public var displayedAspect: String?
    public var pixelAspect: String?
    public var displayedTransfer: String?
    /// Das angezeigte Bild traegt eine Dolby-Vision-RPU (VideoToolbox haengt sie an, wenn es den DV-Weg nimmt)
    public var displayedDolbyVision: Bool?
    public var displayedPrimaries: String?
    /// Geometrie des gezeigten Bildes und der eingereihten Bilder je Art (quelle, zwischen, bild, strom; Befund Apple TV
    /// 13): Groesse, PAR, Apertur und Anzeigegroesse, nach der die Ebene skaliert; `wechsel` > 0 heisst, die Form
    /// aenderte sich innerhalb einer Art
    public var displayedGeometrie: BildGeometrie?
    public var bildGeometrie: [BildGeometrie]?
    public var videoFormat: String?
    /// Leser des Containers ("Matroska", "MP4/MOV (ISO-BMFF, isom)", "MPEG-TS/M2TS", ...; Auftrag Engine 36)
    public var leser: String?
    public var audioFormat: String?
    public var feederFailure: String?
    /// Software-Tondecoder (DTS-Kern): Rahmen, CPU, Ersatzverfahren
    public var audioDecoder: String?
    /// Wahl beim Oeffnen ("Systemsprache de", "Standardspur", ...) und Tonspuren ohne Wiedergabe
    public var audioChoice: String?
    /// Angezeigtes Bild-Untertitel-Rechteck im Koordinatenraum des Stroms ("x,y w×h / 1920×1080")
    public var subtitleImage: String?
    public var audioNotPlayable: [String]?
    public var videoProblem: String?
    public var ioReads = 0
    public var ioBytes: Int64 = 0
    /// Warten auf die Quelle und Vorauslesen (prozessweit, seit Start)
    public var io: IOMeter.Snapshot?
    /// Vorsprung der gelesenen Daten vor dem Takt (s), Puffern, Zahl der Aussetzer seit dem Oeffnen
    public var ahead: Double?
    public var buffering = false
    public var stalls = 0
    /// Neustarts seit dem Oeffnen und die letzten Anlaesse ("Ton-Ausgabe geleert 1800.1 s", "Sprung", ...)
    public var restarts = 0
    public var restartReasons: [String] = []
    /// Verworfene Tonrahmen dieses Durchlaufs: kaputt (AC-3 abgeschnitten, ohne Sync) bzw. doppelter Zeitstempel
    public var audioBroken = 0
    public var audioDuplicate = 0
    /// Takt stand bei "playing" 5 s still und wurde neu aufgesetzt (seit dem Oeffnen)
    public var haenger = 0
    /// Befund 3: die ersten Haenger mit Zustand (warum stand der Takt zuerst?) und die Stufe des Waechters
    public var ersteHaenger: [String]?
    /// Takt-Queue (setRate, Leeren, Ton-Weg): laeuft/haengt ein Aufruf, Ueberfaellige, laengster Aufruf
    public var takt: [String: String]?
    /// Ton-Ausgabe hing dreimal: Wiedergabe ohne Ton (Bild auf der Uhr des Synchronizers); im Testbetrieb ohne Ton
    /// "Ton aus (Testbetrieb)"
    public var tonAus: String?
    /// Testbetrieb ohne Ton (`-ton aus`, `app.ton_aus`, `ENGINE_TON_AUS=1`): kein Audio-Renderer, keine AudioQueue
    public var tonAusTestbetrieb: Bool?
    public var tonWegNeu = 0
    /// Auftrag Engine 22, Punkt 4: Meldung an den Nutzer (antwortet_nicht, steht_wiederholt) und die letzten Pruefungen
    /// des Ton-Geraets (Anlass: Befund, Geraet, Samples im Fenster, Dauer)
    public var tonProblem: String?
    public var tonGeraetPruefungen: [String]?
    /// Strom fuer die Automatik (iPhone/iPad): Stand, Grund ohne Glaettung, Wandler ruht deswegen
    public var glaettungStrom: GlaettungsStrom?
    public var glaettungStromGrund: String?
    public var glaettungStromRuht = false
    /// Ruhe ohne Rueckfall (Auftrag Engine 24, Punkt 2): Anzeige, Thermik, Strom; Grund und ob der Wandler deswegen ruht
    public var glaettungSchonung: GlaettungsSchonung?
    public var glaettungSchonungGrund: String?
    public var glaettungSchonungRuht = false
    /// Gespielter Winkel und Zahl der Winkel der Datei (1 ohne), letzter Fehler beim Wechsel
    public var winkel = 1
    public var winkelAnzahl = 1
    public var winkelFehler: String?
    /// Mac: Ausgabegeraet des Tons und Wechsel seit dem Start (Ton folgt dem Standardgeraet)
    public var tonGeraet: String?
    public var tonGeraetWechsel = 0
    /// Gewaehlte Wiedergaberate (rate oben ist die tatsaechliche, 0 bei Pause/Puffern) und Lautstaerke
    public var playbackRate: Float = 1
    public var volume: Float = 1
    /// Bis wohin Bild und Ton an die Renderer gegangen sind (Darstellungszeit, Ton mit Versatz), Sekunden
    public var videoReadUntil: Double?
    public var audioReadUntil: Double?
    /// Erstes Tonpaket seit dem letzten Start oder Sprung (mit Versatz), Sekunden
    public var audioStart: Double?
    /// Ton- und Untertitelversatz in Sekunden (positiv = spaeter)
    public var audioOffset: Double = 0
    public var subtitleOffset: Double = 0
    public var subtitleTrack: UInt64?
    public var subtitleText: String?
    public var subtitles: SubtitleStore.Statistics?
    /// Quelle des gewaehlten Bilduntertitels: "eigener Dekoder" oder "Server-Bilder"
    public var subtitleSource: String?
    /// Server-Bilduntertitel der gewaehlten Spur (Zeitplan, geladen, im Flug, Zwischenspeicher)
    public var serverSubtitles: ServerBildSpur.Statistik?
    /// Untertiteldatei vom Server der gewaehlten Spur (Zustand, Cues, Bytes)
    public var serverSubtitleFile: ServerTextSpur.Statistik?
    /// Gueltiger PGS-Bildsatz der gewaehlten Spur: "Zeit Breite×Hoehe n Bilder [x,y wxh …]"
    public var pgs: String?
    /// Bewegungsglaettung (Spike 7): gewuenscht, tatsaechlich aktiv, Grund fuer Abweichung, Zahlen des Wandlers
    public var glaettung: String?
    public var glaettungAktiv: String?
    public var glaettungProblem: String?
    /// Wahl fuer die laufende Datei (Automatik oder fest) mit Grund; Glaettung ruht (Originalrate nach Rueckfall)
    public var glaettungWahl: GlaettungsEntscheidung?
    public var glaettungRuht: Bool?
    /// A/B-Vergleich der Sichtpruefung: Zwischenbilder gerade aus (nil ohne Wandler)
    public var glaettungVergleichAus: Bool?
    public var glaettungProtokoll: [String]?
    public var wandler: BildratenWandler.Statistik?
    /// Start und Spulen (Auftrag Engine 20, Punkt 3): die letzten Starts, der laufende zuletzt
    public var wiedergabestart: [Wiedergabestart]?
    /// Vorgewaermte Prozessor-Konfigurationen (Detailseite) mit Dauer: "niedrigeLatenz 720x576 n=1: 1440 ms"
    public var vorgewaermt: [String]?
    /// Zahlen des Wandlers, als ihn das Sicherheitsnetz abschaltete (dann ist `wandler` nil)
    public var wandlerZuletzt: BildratenWandler.Statistik?
    /// Sicherheitsnetz der Glaettung: Anlauf, Fenster, Urteil, Grund
    public var glaettungNetz: GlaettungsNetz.Stand?
    /// Hard-Telecine als 24p (NTSC-MPEG-2 mit 29,97): Zahlen des Weges, eingerastet oder nicht
    public var telecine: UmkehrTelecine.Statistik?
    /// Zeilensprung-MPEG-2 mit 25 Bildern/s (PAL): eigener Weg mit Deinterlacing (Film 25p, Video 50p), Zahlen und Modus
    public var zeilensprung: Zeilensprung.Statistik?
    /// Ausgabebilder des Wandlers, die nach ihrer PTS beim Renderer ankamen (zu spaet, werden kaum gezeigt)
    public var videoLate = 0
    /// Tonpuffer und Unterlaeufe (Ton unter Last, Lauf AG)
    public var audioBuffer: AudioBufferStatus?
    /// Eingriffe in Rate, Takt, Lautstaerke und Versatz je Minute (Spike AC-3)
    public var tonRegelung: TonRegelung?
    /// HLS-Weg (Auftrag Engine 52): Beschreibung, solange er spielt, sonst der Grund des letzten Rueckfalls
    public var hls: String?
}

/// Tonpuffer: wie viel Ton vor dem Takt liegt und ob der Renderer leer lief.
public struct AudioBufferStatus: Sendable, Codable, Equatable {
    /// Gelesener Ton vor dem Takt (Warteschlange und Renderer), Sekunden
    public var seconds: Double?
    /// Davon schon beim Renderer, Sekunden
    public var rendererSeconds: Double?
    /// Tonpakete, die nach ihrer Zeit beim Renderer ankamen, wie oft das anfing (seit dem Oeffnen), laengste Verspaetung
    /// (dieser Durchlauf)
    public var late = 0
    public var underruns = 0
    public var lateMaxMs = 0.0
    /// Tonpakete, deren Zeitstempel an das genaue Ende des vorigen angeschlossen wurde (Container gerundet), groesste
    /// Korrektur, und echte Spruenge (> 2 ms, dieser Durchlauf). Ohne Anschluss waeren das Luecken oder Ueberlappungen.
    public var retimed = 0
    public var retimeMaxMs = 0.0
    public var discontinuities = 0
    /// "Ton-Ausgabe automatisch geleert" seit dem Oeffnen (Ausgabe gewechselt oder Rahmen nicht spielbar)
    public var autoFlushes = 0
    /// Angehalten zum Puffern seit dem Oeffnen (Vorrat unter `pufferung.anhalten`)
    public var bufferingStops = 0
    /// Geltende Pufferung ("lokal", "netz", "netz unter Last") mit ihren Zahlen
    public var pufferung: String = ""
}

/// Wie viel die Engine vor dem Start liest und wann sie zum Puffern anhaelt. Am Netz mehr als lokal; steht der Server
/// unter Last (`PlaybackEngine.serverLast`), noch mehr: lieber ein paar Sekunden "Puffere" als Ton mit Luecken.
public struct Pufferung: Sendable, Equatable, Codable {
    public var name: String
    /// So viele Sekunden Bild und Ton hinter dem Start gelesen, bevor der Takt laeuft (0 = nur erste Bilder, etwas Ton)
    public var vorpuffer: Double
    /// Unter diesem Vorsprung haelt der Takt an, ab `weiter` laeuft er wieder (Sekunden)
    public var anhalten: Double
    public var weiter: Double
    /// Hoechstens so viele Sekunden in den Warteschlangen vor den Renderern
    public var vorrat: Double
    /// Vorauslesen am Netz in Bloecken zu 4 MiB (`IOSettings.httpReadAheadBlocks`)
    public var netzBloecke: Int

    public static let lokal = Pufferung(name: "lokal", vorpuffer: 0, anhalten: 0.1, weiter: 1, vorrat: 2, netzBloecke: 2)
    public static let netz = Pufferung(name: "netz", vorpuffer: 3, anhalten: 0.5, weiter: 3, vorrat: 6, netzBloecke: 3)
    public static let netzUnterLast = Pufferung(name: "netz unter Last", vorpuffer: 5, anhalten: 0.5, weiter: 5, vorrat: 10,
                                                netzBloecke: 6)

    public var beschreibung: String {
        String(format: "%@ (vor %.0f s, an %.1f s, weiter %.0f s, Vorrat %.0f s, %d Bloecke)", name, vorpuffer, anhalten, weiter,
               vorrat, netzBloecke)
    }
}

/// Wiedergabe-Engine: Matroska demuxen, Video ueber AVSampleBufferDisplayLayer (dekodiert mit VideoToolbox),
/// Ton ueber AVSampleBufferAudioRenderer, gemeinsamer Takt ueber AVSampleBufferRenderSynchronizer.
@Observable @MainActor
public final class PlaybackEngine {
    public enum State: Equatable, Sendable {
        case idle, loading, ready, playing, paused, ended
        case failed(String)
    }

    public private(set) var state: State = .idle
    public private(set) var currentTime: Double = 0
    public private(set) var duration: Double = 0
    public private(set) var tracks: [TrackSummary] = []
    public private(set) var chapters: [Chapter] = []
    public private(set) var selectedAudioTrack: UInt64?
    /// Wie die Tonspur beim Oeffnen gewaehlt wurde (Diagnose)
    @ObservationIgnored private var audioChoice = ""
    /// Begleitton (Auftrag Engine 54): Tonspuren aus Tondateien des Servers fuer die naechste `open(url:)`, mit Kopf und
    /// Sitzung der Fassung
    @ObservationIgnored var begleittonAngebot: (spuren: [BegleittonSpur], kopf: [String: String], sitzung: URLSession?)?
    /// Begleitton-Spuren, deren Tondatei in dieser Datei ausgefallen ist (nicht wieder von selbst waehlen)
    @ObservationIgnored private var begleittonAusgefallen: Set<UInt64> = []
    /// Sichtbarer Hinweis, wenn die Tondatei fehlt oder ausfaellt ("Begleitton ausgefallen: …"); nil, solange alles geht
    public private(set) var begleittonProblem: String?
    /// Dasselbe als Art fuer die Oberflaeche
    public private(set) var begleittonStoerung: BegleittonStoerung?
    /// Wie der Ton gerade laeuft (Messlauf, Diagnose)
    public var tonweg: Tonweg {
        if let h = hls { return h.tonIstBegleitton ? .begleittonHLS : selectedAudioTrack == nil ? .ohne : .hls }
        guard let n = selectedAudioTrack, tonAus == nil, let t = demuxTracks.first(where: { $0.number == n }) else { return .ohne }
        if t.begleitton { return .begleittonEigene }
        return AudioTrackChoice.isLimited(t) ? .dtsKernGeschaetzt : .selbeDatei
    }
    /// Der gewaehlte Ton ist eingeschraenkt (DTS ueber den eigenen Kern-Decoder): die Oberflaeche zeigt es an
    public var tonEingeschraenkt: Bool { tonweg == .dtsKernGeschaetzt }
    public private(set) var selectedSubtitleTrack: UInt64?
    /// Gerade sichtbarer Text-Untertitel (nach Takt des Synchronizers, 50-ms-Raster)
    public private(set) var subtitleText: String?
    /// Bild-Untertitel (PGS) der gewaehlten Spur zur aktuellen Zeit
    public private(set) var subtitleImage: SubtitleImage?
    /// Gewaehlte Server-Bildspur wartet, weil der Server sie noch liest (503 untertitel_wird_gelesen): Fortschritt in
    /// Prozent (-1: ohne Angabe), sonst nil
    public private(set) var subtitleWartetProzent: Int?
    public private(set) var videoTrack: UInt64?
    public private(set) var videoFormat: VideoFormat?
    public private(set) var title: String?
    public private(set) var isSeeking = false
    /// Takt angehalten, weil die Daten nicht nachkommen (Netz); geht bei 1 s Vorsprung weiter
    public private(set) var isBuffering = false {
        didSet {
            // Dauer der Stocker fuer die Messwerte der Wiedergabe
            guard isBuffering != oldValue else { return }
            let jetzt = ProcessInfo.processInfo.systemUptime
            if isBuffering { stockerBeginn = jetzt } else if let b = stockerBeginn {
                stockerBeginn = nil
                stockerLetzterMs = (jetzt - b) * 1000
                stockerMsSumme += (jetzt - b) * 1000
            }
        }
    }
    @ObservationIgnored private var stockerBeginn: Double?
    @ObservationIgnored private var stockerLetzterMs: Double?
    @ObservationIgnored private var stockerMsSumme = 0.0
    /// Messwerte der Wiedergabe der letzten Sekunde (Auftrag Engine 52): Netz, Demuxer, Puffer, Stocker, verworfene
    /// Bilder, CPU. Jede Sekunde neu, solange eine Datei offen ist; dazu eine Zeile im Log (Kategorie `wiedergabe`).
    public private(set) var messwerte: WiedergabeMesswerte?
    /// Zweiter Weg (Auftrag Engine 52, Teil 2): AVPlayer fuer HLS vom Server, solange er spielt; die Oberflaeche zeigt dann
    /// dessen Bild (AVPlayerLayer) statt der Display-Layer. nil = eigene Engine.
    public private(set) var hlsSpieler: AVPlayer?
    /// Warum der HLS-Weg zuletzt aufgab (Rueckfall auf die eigene Engine), fuer Diagnose
    public private(set) var hlsRueckfall: String?
    @ObservationIgnored var hls: HLSWeg?
    @ObservationIgnored private var messer = WiedergabeMesser()
    @ObservationIgnored private var messSchleife: Task<Void, Never>?
    /// Messwerte auch ins Log schreiben (Standard an; `ENGINE_MESSWERTE_LOG=0` aus)
    nonisolated static let messwerteLog = ProcessInfo.processInfo.environment["ENGINE_MESSWERTE_LOG"] != "0"
    /// Gewaehlte Wiedergaberate (0,75…2); gilt beim Spielen, auch nach Spulen und Puffern.
    /// Der Ton behaelt die Tonhoehe (spektrales Time-Stretching des Renderers).
    public private(set) var playbackRate: Float = 1
    /// Unter 0,75 klingt das Time-Stretching hoerbar kuenstlich; daher nicht langsamer
    nonisolated public static let playbackRateRange: ClosedRange<Float> = 0.75...2
    /// Lautstaerke 0…1 (nur dieser Renderer, nicht die Systemlautstaerke)
    public var volume: Float = 1 {
        didSet {
            let v = min(max(volume.isFinite ? volume : 1, 0), 1)
            if v != volume { volume = v }
            if oldValue != v {
                tonRegelung.zaehle(.lautstaerke, bei: currentTime, String(format: "%.3f→%.3f", oldValue, v))
            }
            // Ueber die Takt-Queue: auch die Lautstaerke erreicht die AudioQueue (Befund 3)
            let a = Unverschickbar(audioRenderer)
            if let h = hls { h.spieler.volume = v; return }
            guard tonAus == nil else { return }   // neuerTonRenderer uebernimmt die Lautstaerke
            takt.einreihen("lautstaerke") { a.wert.volume = v }
        }
    }
    public private(set) var stalls = 0
    /// Server meldet Last (`GET /server` `last`): mehr vorauslesen und vorpuffern. Setzt die App aus der Mediathek.
    public var serverLast = false {
        didSet { if serverLast != oldValue { pufferungAnwenden() } }
    }
    /// Feste Pufferung (Messung, engine-probe ENGINE_PUFFERUNG); nil = nach Quelle und `serverLast`
    public var pufferungVorgabe: Pufferung? {
        didSet { pufferungAnwenden() }
    }
    public private(set) var pufferung: Pufferung = .lokal
    /// Anzeigegroesse vom Server (`technik.video.anzeige_breite`/`anzeige_hoehe`) der laufenden Datei (`open(… anzeige:)`):
    /// Rueckfall, wenn Container und VUI kein Seitenverhaeltnis nennen
    @ObservationIgnored private var anzeigeHinweis: (breite: Int, hoehe: Int)?
    /// Das Seitenverhaeltnis der laufenden Datei stammt vom Server (Diagnose)
    public private(set) var seitenverhaeltnisVomServer = false
    @ObservationIgnored private var quelleImNetz = false
    @ObservationIgnored private var tonLeerungen = 0
    /// Eingriffe in Rate, Takt, Lautstaerke und Versatz (Spike AC-3)
    @ObservationIgnored private var tonRegelung = TonRegelungZaehler()
    /// Unterlaeufe und verspaetete Tonpakete frueherer Durchlaeufe seit dem Oeffnen (jeder Sprung baut einen neuen Feeder)
    @ObservationIgnored private var tonFrueher = (unterlaeufe: 0, spaet: 0)
    /// Tonversatz in Sekunden (positiv = Ton spaeter), -5…5 in 10-ms-Schritten. Wirkt ueber die Zeitstempel der
    /// Tonpakete (kein Resampling); ein Wechsel setzt an der aktuellen Stelle neu auf. Ist der Ton spaeter, fehlt
    /// er nach jedem Spulen fuer die Dauer des Versatzes (der Feeder liest ab dem Keyframe der Zielzeit).
    public private(set) var audioOffset: Double = 0
    /// Untertitelversatz in Sekunden (positiv = Untertitel spaeter), -5…5 in 10-ms-Schritten; wirkt sofort.
    public private(set) var subtitleOffset: Double = 0
    nonisolated public static let offsetRange: ClosedRange<Double> = -5...5
    /// Auf 10 ms gerundet und auf ±5 s begrenzt
    nonisolated public static func normalizedOffset(_ s: Double) -> Double {
        guard s.isFinite else { return 0 }
        return (min(max(s, offsetRange.lowerBound), offsetRange.upperBound) * 100).rounded() / 100
    }
    /// Videospur vorhanden, aber nicht abspielbar (z. B. kein Decoder); Ton laeuft dann allein.
    public private(set) var videoProblem: String?
    /// Bewegungsglaettung (Spike 7), Opt-in: Zwischenbilder auf 59,94 bzw. 50 fps ueber den zweiten Videoweg
    /// (`BildratenWandler`). Ein Wechsel waehrend der Wiedergabe startet an der aktuellen Stelle neu.
    public var glaettung: Glaettung = .aus {
        didSet {
            guard glaettung != oldValue, automatik == nil else { return }
            glaettungGesperrt = false; einrichtungGescheitert = nil
            netz.neu(); wandlerZuletzt = nil
            if demuxer != nil {
                // Grund im Protokoll der Neustarts (dort mit der Stelle): Befund des Owners, Position nach dem Umschalten
                // 751 statt um 6020 s
                restartReason = "Glaettung \(glaettung.rawValue)"
                seek(to: currentTime)
            }
        }
    }
    /// Automatik der Glaettung (Auftrag Engine 18): gesetzt, waehlt die Engine den Modus je Datei selbst
    /// (`GlaettungsAutomatik.wahl`: Plattform, Probe, Groesse, Bildrate, HDR, Dolby Vision); `glaettung` gilt dann nicht.
    /// nil: fester Modus aus `glaettung` (Expertenwahl unter Diagnose, Startargument, engine-probe). Eine neue Probe oder
    /// ein Wechsel setzt nur dann an der Stelle neu auf, wenn sich der Modus fuer die laufende Datei aendert.
    public var automatik: GlaettungsAutomatik? {
        didSet {
            guard automatik != oldValue, demuxer != nil, !automatikStill else { return }
            let neu = entscheidung(videoFormat)
            guard neu.modus != (glaettungEntscheidung?.modus ?? .aus) else {
                glaettungEntscheidung = neu
                return
            }
            glaettungGesperrt = false; einrichtungGescheitert = nil
            netz.neu(); wandlerZuletzt = nil
            restartReason = "Glaettung \(neu.automatisch ? "automatisch " : "")\(neu.modus.rawValue)"
            seek(to: currentTime)
        }
    }
    @ObservationIgnored private var automatikStill = false
    /// Neue Zahlen fuer die Automatik (laufende Messung), gelten ab der naechsten Wahl; die laufende Wiedergabe setzt
    /// nicht neu auf (sie wechselt bei Bedarf selbst ueber die Weiche)
    public func automatikOhneNeustart(_ a: GlaettungsAutomatik) {
        automatikStill = true
        automatik = a
        automatikStill = false
    }
    /// Was fuer die laufende Datei gewaehlt ist (Modus, automatisch oder fest, Grund); nil ohne Wiedergabe
    public private(set) var glaettungEntscheidung: GlaettungsEntscheidung?
    /// Glaettung ruht (Rueckfall des Sicherheitsnetzes): Originalrate ohne Neustart, Wiederanlauf nach 2 Minuten ruhig
    public private(set) var glaettungRuht = false

    /// A/B-Vergleich fuer die Sichtpruefung (Auftrag Engine 27, Punkt 3; die App bietet ihn nur im Testbetrieb an):
    /// Zwischenbilder aus, ohne Neustart und ohne die Anzeige umzuschalten (`BildratenWandler.vergleichAus`). Gilt fuer
    /// die laufende Datei, auch ueber Spulen und einen Moduswechsel der Weiche; das naechste Oeffnen beginnt mit "an".
    public private(set) var glaettungVergleichAus = false

    /// Was die Einblendung des Vergleichs zeigt: Zustand und die Zahlen des laufenden Wandlers
    public struct GlaettungVergleich: Sendable, Equatable {
        /// Zwischenbilder gerade aus (Vergleich)
        public var aus: Bool
        /// Modus des Wandlers (niedrigeLatenz, hoheQualitaet)
        public var modus: String
        /// Arbeitsgroesse des Prozessors ("1280x720 statt 1920x1080"), nil = Quellgroesse
        public var arbeitsgroesse: String?
        /// Prozessorzeit je Bildpaar: gleitend und Mittel seit dem Anlegen (ms)
        public var prozessorMs: Double
        public var prozessorMsMittel: Double
        /// Ausgaberate mit Zwischenbildern (Bilder/s) und Rate der Quelle
        public var ausgabeBilderS: Double?
        public var quelleBilderS: Double?
        /// Ruht die Glaettung ohnehin (Schonung, Rueckfall), mit Grund
        public var ruht: Bool
        public var problem: String?
        public var umschaltungen: Int
    }

    /// Stand fuer die Einblendung; nil ohne laufenden Wandler
    public var glaettungVergleich: GlaettungVergleich? {
        guard let w = wandler else { return nil }
        let st = w.statistik
        return GlaettungVergleich(aus: glaettungVergleichAus, modus: w.modus.rawValue, arbeitsgroesse: st.arbeitsgroesse,
                                  prozessorMs: st.prozessorAufrufe > 0 ? (st.prozessorMsSchaetzung * 10).rounded() / 10 : 0,
                                  prozessorMsMittel: (st.prozessorMsMittel * 10).rounded() / 10,
                                  ausgabeBilderS: w.rasterRate.map { ($0 * 100).rounded() / 100 },
                                  quelleBilderS: videoFormat?.frameRate.map { ($0 * 1000).rounded() / 1000 },
                                  ruht: glaettungRuht, problem: glaettungProblem, umschaltungen: st.vergleichUmschaltungen)
    }

    /// Zwischenbilder aus bzw. wieder an (A/B). nil, wenn keine Glaettung laeuft (dann gibt es nichts zu vergleichen).
    @discardableResult
    public func glaettungVergleichUmschalten() -> GlaettungVergleich? {
        guard let w = wandler else { return nil }
        glaettungVergleichAus.toggle()
        w.vergleichAus = glaettungVergleichAus
        ruheProtokoll(glaettungVergleichAus ? "Vergleich: Zwischenbilder aus" : "Vergleich: Zwischenbilder an")
        return glaettungVergleich
    }

    /// Weiche des laufenden Feeders (Moduswechsel ohne Neustart) und der Modus, auf den fuer diese Datei gewechselt wurde
    @ObservationIgnored private var weiche: GlaettungsWeiche?
    @ObservationIgnored private var modusUeberschrieben: Glaettung?
    /// Seit wann die gleitende Prozessorzeit ueber der Reserve liegt (laufende Messung)
    @ObservationIgnored private var ueberBudgetSeit: Double?
    /// Ueberfaellige Prozessor-Aufrufe, die schon zu einer Ruhe gefuehrt haben (Befund f657137-2)
    /// je Wandler (der Wechsel der Weiche bringt einen neuen mit eigenen Zaehlern)
    @ObservationIgnored private var ueberfaelligGesehen: (wandler: ObjectIdentifier, anzahl: Int)?
    @ObservationIgnored private var lastMesser = GlaettungsLast.Messer()
    @ObservationIgnored private var lastZuletzt = 0.0
    /// So lange ueber der Reserve, dann Wechsel auf einen schnelleren Modus (Sekunden)
    static let ueberBudgetS = 30.0
    /// Mittlere Prozessorzeit je Paar einer Wiedergabe (ab 100 Aufrufen), fuer die App: sie merkt sie sich zur Probe
    /// (`GlaettungsProbeErgebnis.Eintrag.msLaufend`), die naechste Wahl nimmt die hoehere Zahl. Mit Urteil, ob der Lauf
    /// taugt (`GlaettungsMessung.krank`: Anzeige verborgen, Ton-Problem, Last, Notlauf, Ruhe-Anteil).
    @ObservationIgnored public var prozessorMessung: (@MainActor (GlaettungsMessung) -> Void)?
    /// Gruende je Wandler, warum seine Messung nicht taugt (neu mit jedem Wandler)
    @ObservationIgnored private var messlauf = GlaettungsMesslauf()

    private func messungMelden(_ w: BildratenWandler?) {
        guard let w, let vf = videoFormat else { return }
        let st = w.statistik
        guard st.prozessorAufrufe >= 100 else { return }
        let krank = messlauf.krank(ueberfaellig: st.ueberfaelligeAufrufe, notlaufPaare: st.notlaufPaare,
                                   ruheBilder: st.ruheBilder, ausgegeben: st.ausgegeben)
        // In Arbeitsgroesse gilt die Messung fuer deren Zeile der Probe: 1080p in 720p die 720p-Zeile (nur Prozessor),
        // 2160p die Zeile "2160p@…" mit Verkleinern und Hochskalieren (wie die Probe sie misst, Engine 33)
        let quelle = Bildklasse.von(breite: Int(vf.dimensions.width), hoehe: Int(vf.dimensions.height))
        let klasse = w.arbeitsgroesse ?? quelle
        let zeile = quelle.zeile(arbeit: w.arbeitsgroesse)
        let ms = zeile.contains("@") ? (st.msJePaarMitSkalierung ?? st.prozessorMsMittel) : st.prozessorMsMittel
        prozessorMessung?(GlaettungsMessung(modus: w.modus, klasse: klasse, zeile: zeile,
                                            ms: (ms * 10).rounded() / 10, aufrufe: st.prozessorAufrufe, krank: krank))
    }

    /// Neuer Wandler: Gruende von vorn, Zustand, der schon gilt, gleich merken
    private func messlaufNeu() {
        messlauf = GlaettungsMesslauf()
        messlaufZustand()
    }

    private func messlaufZustand() {
        if let a = anzeigeVerborgen { messlauf.merken("Anzeige: \(a)") }
        if let t = tonProblem { messlauf.merken("Ton-Problem: \(t.rawValue)") }
    }

    /// Wechsel auf einen schnelleren Modus ohne Neustart (Weiche), wenn die Automatik einen hat. true: vorbereitet.
    private func herabstufen(_ grund: String, laufendMs: Double) -> Bool {
        guard let a = automatik, let w = wandler, let vf = videoFormat, let weiche, !weiche.wechselLaeuft, modusUeberschrieben == nil,
              let neu = a.ersatz(fuer: w.modus, GlaettungsQuelle(vf), laufendMs: laufendMs) else { return false }
        modusUeberschrieben = neu
        messungMelden(w)
        ruheProtokoll("Wechsel auf \(neu.rawValue) (\(grund))")
        let tb = synchronizer.timebase
        let arbeit = arbeitsgroesse(neu, vf)
        Task { [weak self] in
            do {
                let x = try await Task.detached(priority: .userInitiated) { try BildratenWandler(format: vf, modus: neu, arbeitsgroesse: arbeit) }.value
                guard let self, self.weiche === weiche else { x.invalidate(); return }
                x.takt = tb
                x.vergleichAus = self.glaettungVergleichAus
                weiche.vorbereiten(x)
            } catch {
                self?.ruheProtokoll("Wechsel gescheitert: \(error)")
                self?.modusUeberschrieben = nil
            }
        }
        return true
    }

    /// Fuer Messungen (engine-probe `GLAETTUNG_WECHSEL`): jetzt ueber die Weiche auf `modus` wechseln, auch auf denselben
    /// Modus; Ruhe wird uebernommen (im VM scheitert der Prozessor, die Weiche laesst sich so trotzdem pruefen).
    public func glaettungWechselnZumTest(_ modus: Glaettung) {
        guard let weiche, let vf = videoFormat, let alt = wandler else { return }
        let ruhe = alt.ruhe, tb = synchronizer.timebase
        ruheProtokoll("Testwechsel auf \(modus.rawValue)")
        let arbeit = arbeitsgroesse(modus, vf)
        Task { [weak self] in
            guard let x = try? await Task.detached(priority: .userInitiated, operation: {
                try BildratenWandler(format: vf, modus: modus, arbeitsgroesse: arbeit)
            }).value else {
                self?.ruheProtokoll("Testwechsel: Wandler nicht eingerichtet"); return
            }
            guard let self, self.weiche === weiche else { x.invalidate(); return }
            x.takt = tb
            x.ruhe = ruhe
            x.vergleichAus = self.glaettungVergleichAus
            weiche.vorbereiten(x)
        }
    }

    /// Die Weiche hat umgeschaltet: der neue Wandler ist aktiv
    private func wechselFertig(_ neu: BildratenWandler) {
        guard let weiche, weiche.aktiv === neu, wandler !== neu else { return }
        wandler = neu
        messlaufNeu()
        glaettungAktiv = neu.modus
        if var e = glaettungEntscheidung {
            e.modus = neu.modus
            e.grund += "; gewechselt auf \(neu.modus.rawValue) ohne Neustart"
            glaettungEntscheidung = e
        }
        glaettungProblem = nil
        netz.nachWechsel("wechsel", jetzt: ProcessInfo.processInfo.systemUptime)
        ueberBudgetSeit = nil
        zielrateAktualisieren()
        ruheProtokoll("umgeschaltet auf \(neu.modus.rawValue), \(weiche.verworfenBeimWechsel) Bilder doppelt verworfen")
    }

    /// Rueckfaelle und Wiederanlaeufe der Glaettung mit Stelle (hoechstens 20, fuer die Diagnose)
    @ObservationIgnored private var glaettungProtokoll: [String] = []
    private func ruheProtokoll(_ was: String) {
        glaettungProtokoll.append("\(was) \(String(format: "%.1f", currentTime)) s")
        if glaettungProtokoll.count > 20 { glaettungProtokoll.removeFirst() }
    }

    /// Arbeitsgroesse des Prozessors fuer einen Wandler (Befund iPad 7): wie die Automatik sie waehlt; zum Vergleich und
    /// fuer Messungen fest mit `GLAETTUNG_ARBEITSGROESSE=720p` bzw. `1080p` (niedrigeLatenz; bei 2160p-Quellen beide
    /// Modi, Engine 33; nur wenn die Quelle groesser ist)
    private func arbeitsgroesse(_ modus: Glaettung, _ vf: VideoFormat) -> Bildklasse? {
        arbeitsgroesse(modus, GlaettungsQuelle(vf))
    }

    private func arbeitsgroesse(_ modus: Glaettung, _ q: GlaettungsQuelle) -> Bildklasse? {
        if let fest = ProcessInfo.processInfo.environment["GLAETTUNG_ARBEITSGROESSE"].flatMap(Bildklasse.init(rawValue:)) {
            return modus == .niedrigeLatenz || Bildklasse.von(breite: q.breite, hoehe: q.hoehe) == .p2160 ? fest : nil
        }
        return automatik?.arbeitsgroesse(fuer: modus, q)
    }

    // MARK: Vorwaermen je Groesse (Auftrag Engine 28, Punkt 2)

    /// Schon vorgewaermte (oder dabei gescheiterte) Konfigurationen dieses Prozesses; das System merkt sich das Modell
    /// ueber Prozessstarts hinweg, ein zweites Vorwaermen kostet dann nur Millisekunden
    @ObservationIgnored private var vorgewaermt: Set<WandlerKonfiguration> = []
    @ObservationIgnored private var vorwaermSchlange: [WandlerKonfiguration] = []
    @ObservationIgnored private var vorwaermLaeuft = false
    /// Nur fuer Tests: statt des Frame-Prozessors
    @ObservationIgnored var vorwaermer: (@Sendable (WandlerKonfiguration) throws -> Double)?
    /// Die letzten Vorwaermungen fuer die Diagnose: "niedrigeLatenz 720x576 n=1: 1440 ms"
    @ObservationIgnored public private(set) var vorwaermProtokoll: [String] = []

    /// Prozessor-Modelle fuer diese Quellen vorwaermen (Detailseite: die Fassungen des Titels), nacheinander im
    /// Hintergrund mit niedriger Prioritaet, jede Konfiguration einmal je Prozess. Waehrend einer Wiedergabe nicht (die GPU
    /// gehoert ihr); was dann ansteht, faellt weg und kommt beim naechsten Aufruf wieder. Gibt die neu eingereihten zurueck.
    @discardableResult
    public func vorwaermen(_ quellen: [GlaettungsQuelle]) -> [WandlerKonfiguration] {
        var neu: [WandlerKonfiguration] = []
        for q in quellen {
            let modus: Glaettung
            if let a = automatik { modus = a.wahl(q).modus } else { modus = glaettung }
            guard modus != .aus, BildratenWandler.verfuegbar(modus) || vorwaermer != nil,
                  let k = BildratenWandler.konfiguration(q, modus: modus, arbeitsgroesse: arbeitsgroesse(modus, q)),
                  !vorgewaermt.contains(k), !vorwaermSchlange.contains(k) else { continue }
            vorwaermSchlange.append(k)
            neu.append(k)
        }
        vorwaermWeiter()
        return neu
    }

    private func vorwaermWeiter() {
        guard !vorwaermLaeuft, !vorwaermSchlange.isEmpty else { return }
        if state == .playing || isSeeking {
            vorwaermNotieren("\(vorwaermSchlange.map(\.description).joined(separator: ", ")): nicht neben der Wiedergabe")
            vorwaermSchlange = []
            return
        }
        let k = vorwaermSchlange.removeFirst()
        vorwaermLaeuft = true
        let f = vorwaermer ?? { try BildratenWandler.vorwaermen($0) }
        Task.detached(priority: .utility) { [weak self] in
            let r = Result { try f(k) }
            await self?.vorwaermFertig(k, r)
        }
    }

    private func vorwaermFertig(_ k: WandlerKonfiguration, _ r: Result<Double, Error>) {
        vorwaermLaeuft = false
        // Auch ein Fehler zaehlt als erledigt: das Einrichten beim Start meldet ihn dann selbst
        vorgewaermt.insert(k)
        switch r {
        case .success(let s): vorwaermNotieren(String(format: "%@: %.0f ms", k.description, s * 1000))
        case .failure(let e): vorwaermNotieren("\(k): \(e)")
        }
        vorwaermWeiter()
    }

    private func vorwaermNotieren(_ t: String) {
        vorwaermProtokoll.append(t)
        if vorwaermProtokoll.count > 12 { vorwaermProtokoll.removeFirst(vorwaermProtokoll.count - 12) }
    }

    /// Modus fuer ein Videoformat: Automatik oder fester Wunsch
    private func entscheidung(_ vf: VideoFormat?) -> GlaettungsEntscheidung {
        if var a = automatik {
            guard let vf else { return .init(modus: .aus, automatisch: true, grund: "kein Video") }
            let strom = GlaettungsStrom.jetzt()
            a.strom = strom
            glaettungStrom = strom
            glaettungStromGrund = strom.grund(a.plattform)
            return a.wahl(GlaettungsQuelle(vf))
        }
        return .init(modus: glaettung, automatisch: false, grund: glaettung == .aus ? "fest aus" : "fest gewaehlt (Expertenwahl)")
    }

    /// Will die App ueberhaupt Glaettung (Automatik oder fester Modus)? Fuer die Fassungswahl (60p-Fassung zuerst)
    public var glaettungGewuenscht: Bool { automatik != nil || glaettung != .aus }

    /// Bild-in-Bild (iOS, macOS): der Bild-in-Bild-Controller zeigt die Display-Layer; der zweite Videoweg (Glaettung)
    /// ruht so lange, die Engine spielt auf dem normalen Weg. Ein Wechsel setzt an der Stelle neu auf, wenn er etwas aendert.
    public var bildImBild = false {
        didSet {
            guard bildImBild != oldValue else { return }
            if demuxer != nil, (glaettungEntscheidung?.modus ?? glaettung) != .aus, !glaettungGesperrt {
                restartReason = "Bild-im-Bild \(bildImBild ? "an" : "aus")"
                seek(to: currentTime)
            }
        }
    }
    /// Tatsaechlich aktiver Modus; `aus` mit `glaettungProblem`, wenn das Geraet den Prozessor nicht hat,
    /// die Quelle schon schnell genug ist oder die Einrichtung fehlschlug.
    public private(set) var glaettungAktiv: Glaettung = .aus
    public private(set) var glaettungProblem: String?

    /// Ebene fuer die Oberflaeche. Die Engine dekodiert nicht selbst: die Ebene reicht die komprimierten
    /// Bilder an VideoToolbox weiter und behaelt dabei die HDR-Angaben der Format-Beschreibung.
    @ObservationIgnored public let displayLayer = AVSampleBufferDisplayLayer()
    /// var: der Ton-Weg kann neu aufgesetzt werden (Befund 3, Waechter-Stufe 2)
    @ObservationIgnored private var audioRenderer = AVSampleBufferAudioRenderer()
    /// Alles, was die AudioQueue erreichen kann, laeuft hier statt auf dem Hauptthread (Befund 3)
    @ObservationIgnored private let takt = TaktSteuerung()
    /// Rate, wie die Engine sie zuletzt gesetzt hat (der Getter des Synchronizers kann waehrend eines haengenden
    /// `setRate` warten); Zeit direkt aus der Timebase
    @ObservationIgnored private var taktRate: Float = 0
    @ObservationIgnored private var tonLeerungToken: NSObjectProtocol?
    /// Ausgabegeraet, das die Engine dem Renderer gegeben hat (nil: Standard)
    @ObservationIgnored private var tonGeraetUID: String?
    /// Haenger des Waechters (Uptime) fuer die Stufen, die ersten mit Zustand, Ton-Weg in Arbeit, ohne Ton
    @ObservationIgnored private var haengerZeiten: [Double] = []
    @ObservationIgnored private var ersteHaenger: [String] = []
    @ObservationIgnored private var tonWegInArbeit = false
    @ObservationIgnored private var tonAus: String?
    @ObservationIgnored private var tonWegNeu = 0
    /// Ton-Geraet pruefen (Auftrag Engine 22, Punkt 4): am Mac CoreAudio, sonst nil; letzte Pruefungen fuer die Diagnose,
    /// Geraet in dieser Datei schon neu gewaehlt, Pruefung laeuft, Frist fuer den ersten IO-Zyklus nach dem Aufsetzen
    @ObservationIgnored private let tonGeraetPruefer = TonGeraetPruefer.standard()
    @ObservationIgnored private var tonGeraetPruefungen: [TonGeraetPruefung] = []
    @ObservationIgnored private var tonGeraetNeuGewaehlt = false
    @ObservationIgnored private var tonGeraetPruefungLaeuft = false
    @ObservationIgnored private var ersterIOZyklus: (stelle: Double, frist: Date)?
    /// Fuer den Nutzer: der Ton fehlt, weil die Tonausgabe nicht antwortet (App zeigt die Meldung)
    public private(set) var tonProblem: TonProblem?
    /// Strom (Auftrag Engine 21, Punkt 4): Stand bei der letzten Pruefung, Grund, Wandler ruht deswegen
    public private(set) var glaettungStrom: GlaettungsStrom?
    public private(set) var glaettungStromGrund: String?
    /// Wandler ruht wegen Strom (Teil der Schonung)
    public var glaettungStromRuht: Bool { glaettungSchonungRuht && glaettungStromGrund != nil }
    /// Energie (Auftrag Engine 26, Punkt 4): Akku, Netz, Thermik und Glaettung ueber die Zeit, solange gespielt wird
    /// (alle 30 s und bei jedem Wechsel; nicht beobachtet, die App liest ihn fuer Diagnose und Lernen)
    @ObservationIgnored public private(set) var stromVerlauf = StromVerlauf()
    /// Auf diesem Geraet gemessener Verbrauch mit und ohne Glaettung (die App merkt und setzt ihn): damit ruht die
    /// Glaettung ohne Netz, wenn der Akku mit ihr nicht bis zum Ende des Films reicht (`StromReichweite`)
    @ObservationIgnored public var stromVerbrauch: StromVerbrauch?
    /// Die Glaettung ruht gerade wegen der Reichweite (fuer die Luft beim Wiederanlauf)
    public private(set) var glaettungReichweiteRuht = false
    @ObservationIgnored private var verlaufZuletzt = 0.0
    /// Ruhe ohne Rueckfall (Auftrag Engine 24, Punkt 2): Stand bei der letzten Pruefung und ob der Wandler deswegen ruht
    public private(set) var glaettungSchonung: GlaettungsSchonung?
    public private(set) var glaettungSchonungRuht = false
    /// Von der App: warum niemand das Bild sieht ("Fenster verdeckt", "Bildschirm aus", "App im Hintergrund" ...),
    /// nil: sichtbar. Der Wandler ruht dann (kein Prozessor-Aufruf) und laeuft beim Sichtbarwerden ohne Neustart an.
    public var anzeigeVerborgen: String? {
        didSet {
            guard anzeigeVerborgen != oldValue else { return }
            ruheProtokoll("Anzeige: \(anzeigeVerborgen ?? "sichtbar")")
            messlaufZustand()
            if wandler != nil, !glaettungGesperrt { schonungPruefen() }
        }
    }
    @ObservationIgnored private var stromZuletzt = 0.0
    @ObservationIgnored private let synchronizer = AVSampleBufferRenderSynchronizer()
    @ObservationIgnored var demuxer: (any MediaDemuxer)?
    /// Name des Lesers fuer die Diagnose
    @ObservationIgnored private var leserName: String?
    @ObservationIgnored var feeder: Feeder?
    @ObservationIgnored var demuxTracks: [MediaTrack] = []
    @ObservationIgnored private let audioFormats = AudioFormatCache()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var subtitleObserver: Any?
    @ObservationIgnored public let subtitles = SubtitleStore()
    /// Bilduntertitel vom Server je Spurnummer (`addServerSubtitles`), gilt bis zum naechsten Oeffnen
    @ObservationIgnored private var serverSubtitles: [UInt64: ServerBildSpur] = [:]
    /// Untertiteldateien vom Server je Spurnummer (`addServerTextSubtitles`), gilt bis zum naechsten Oeffnen
    @ObservationIgnored private var serverTexts: [UInt64: ServerTextSpur] = [:]
    /// Gewaehlte Server-Spur zeigt nur Eintraege mit `erzwungen` (automatische Wahl ohne Untertitelsprache)
    public private(set) var subtitleForcedOnly = false
    @ObservationIgnored private var operations: Task<Void, Never>?
    @ObservationIgnored private var notificationTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var wantsPlay = false
    @ObservationIgnored private var restartReason: String?
    @ObservationIgnored private var letzteLeerung: (zeit: Date, ziel: Double)?
    @ObservationIgnored private var leerungenInFolge = 0
    /// Waechter: letzte Stelle, an der der Takt bei "playing" weiterlief, und wann
    @ObservationIgnored private var taktMarke: (stelle: Double, zeit: Date)?
    @ObservationIgnored private var haenger = 0
    /// So lange darf der Takt bei "playing" (ohne Puffern) stillstehen, dann setzt die Engine 1 s weiter neu auf
    static let haengerSekunden = 5.0
    @ObservationIgnored private var restarts = 0
    @ObservationIgnored private var restartReasons: [String] = []
    @ObservationIgnored private var bufferMonitor: Task<Void, Never>?
    @ObservationIgnored private var lastAhead: Double?
    @ObservationIgnored private var wandler: BildratenWandler? {
        didSet { zielrateAktualisieren() }
    }
    @ObservationIgnored private var zielratePlan: Double?
    /// Ausgaberate, die der Wandler fuer dieses Format haben wird (nil: keine Glaettung moeglich)
    static func geplanteZielrate(_ f: VideoFormat) -> Double? {
        (try? BildratenWandler.ausgabeDauer(fuerQuellrate: f.frameRate)).map { 1 / $0.seconds }
    }

    /// Zielrate nach Wandler und Ruhe (in Ruhe gilt die Rate der Quelle, die Anzeige folgt)
    private func zielrateAktualisieren() {
        // Ohne Wandler gilt der Plan (Einrichtung laeuft noch), mit Wandler dessen Rate (nil in Ruhe)
        let z = wandler.map { $0.zielrate } ?? zielratePlan
        if z != wandlerZielrate { wandlerZielrate = z }
        let r = wandler?.ruhe ?? false
        if r != glaettungRuht { glaettungRuht = r }
        // Anzeige: in der voruebergehenden Ruhe bleibt sie auf der Rate der Glaettung (am Apple TV waere jeder Wechsel
        // eine HDMI-Umschaltung mit schwarzem Bild, beim Rueckfall und noch einmal beim Wiederanlauf); erst wenn die
        // Glaettung fuer diese Wiedergabe endgueltig aus ist, einmal auf die Originalrate
        let a = r && !glaettungGesperrt ? (wandler?.rasterRate ?? zielratePlan) : z
        if a != anzeigeZielrate { anzeigeZielrate = a }
    }
    /// Rate, auf die die Anzeige abgestimmt werden soll ("Bildrate anpassen"): die Zielrate der Glaettung, auch waehrend
    /// sie voruebergehend ruht; nil ohne Glaettung (dann die Rate des Stroms)
    public private(set) var anzeigeZielrate: Double?
    /// Zielrate der Bewegungsglaettung (Bilder je Sekunde der Ausgabe), solange der Wandler laeuft; sonst nil.
    /// Beobachtet (gespeichert, nicht aus dem Wandler gerechnet): die Wiedergabe-Ansicht stimmt damit den Anzeigemodus
    /// neu ab, sobald die Glaettung an- oder ausgeht (Befund des Owners: 59,94 Bilder/s auf einer 47,95-Hz-Anzeige).
    public private(set) var wandlerZielrate: Double?
    /// Hard-Telecine-Umkehr fuer MPEG-2 mit 29,97 (nur ohne Glaettung)
    @ObservationIgnored private var telecineWeg: UmkehrTelecine?
    /// Deinterlacing fuer MPEG-2 mit 25 Bildern/s (nur ohne Glaettung)
    @ObservationIgnored private var zeilensprungWeg: Zeilensprung?
    /// Verfahren fuer Zeilensprung-Video (Standard bewegungsadaptiv; `ENGINE_ZEILENSPRUNG=feldverdopplung`, `=0` aus)
    public var zeilensprungVerfahren: Zeilensprung.Verfahren? = {
        switch ProcessInfo.processInfo.environment["ENGINE_ZEILENSPRUNG"] {
        case "0", "aus": return nil
        case "feldverdopplung": return .feldverdopplung
        default: return .bewegungsadaptiv
        }
    }()
    /// Glaettung fuer diese Datei abgeschaltet, weil das Geraet nicht nachkam (siehe `GlaettungsNetz`)
    @ObservationIgnored private var glaettungGesperrt = false
    /// Sicherheitsnetz der Glaettung (Anlauf, gleitendes Fenster, Grund) und die letzten Zahlen des Wandlers nach dem
    /// Abschalten (sonst waere `glaettung_zahlen` dann leer)
    @ObservationIgnored private var netz = GlaettungsNetz()
    @ObservationIgnored private var wandlerZuletzt: BildratenWandler.Statistik?
    /// Start und Spulen messen (Wiedergabestart.swift)
    @ObservationIgnored let startMesser = StartMesser()
    /// Stelle, an der `open` aufsetzt (Weiterschauen); gilt fuer das naechste Oeffnen
    @ObservationIgnored private var startposition: Double?
    /// Verworfene Bilder laut Renderer (AVVideoPerformanceMetrics), alle 0,5 s abgefragt, fuer das Sicherheitsnetz
    @ObservationIgnored private var rendererVerworfen: Int?
    @ObservationIgnored private var rendererAbfrageLaeuft = false
    @ObservationIgnored private var rendererAbfrageZuletzt = 0.0
    /// Prozessorfehler, ab denen die Glaettung abschaltet (wenn mehr als die Haelfte der Aufrufe scheitert)
    static let maxProzessorFehler = 24

    /// Unter diesem Vorsprung haelt der Takt an, ab dem zweiten laeuft er weiter (Sekunden)
    static let stallThreshold = 0.1
    static let resumeThreshold = 1.0

    private var videoRenderer: AVSampleBufferVideoRenderer { displayLayer.sampleBufferRenderer }

    /// `tonAus`: Testbetrieb ohne Ton (App-Startargument `-ton aus`, `ENGINE_TON_AUS=1`): kein Audio-Renderer im
    /// Synchronizer, keine AudioQueue, kein Zugriff aufs Tonsystem; der Takt laeuft an der Uhr des Synchronizers wie in
    /// der dritten Stufe des Waechters. Fuer Glaettungslaeufe auf einem Geraet mit kaputtem Tonsystem (Auftrag Engine 23,
    /// Punkt 2); umschalten mit `tonAusTestbetriebSetzen`.
    public init(tonAus: Bool = ProcessInfo.processInfo.environment["ENGINE_TON_AUS"] == "1") {
        tonAusTestbetrieb = tonAus
        if tonAus { self.tonAus = Self.tonAusTestbetriebText }
        VideoDecoderSupport.vorwaermen()
        displayLayer.videoGravity = .resizeAspect
        #if os(iOS) || os(tvOS)
        displayLayer.preventsDisplaySleepDuringVideoPlayback = true
        #endif
        // Bei Rate 1,0 bitgenau (Spike AC-3, `engine-probe zeitstrecken`), bei 0,75…2 haelt er die Tonhoehe
        audioRenderer.audioTimePitchAlgorithm = TonRegelungZaehler.algorithmusAusUmgebung()
        tonRegelung.algorithmus = audioRenderer.audioTimePitchAlgorithm.rawValue
        synchronizer.addRenderer(videoRenderer)
        if !tonAus { synchronizer.addRenderer(audioRenderer) }
        timeObserver = synchronizer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t) }
        }
        subtitleObserver = synchronizer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.updateSubtitle(t) }
        }
        bufferMonitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                self?.checkBuffer()
            }
        }
        if !tonAus { tonAusgabeBeobachten() }
        tonBeobachten()
    }

    /// Text in `tonAus` (Diagnose, HUD), solange der Testbetrieb ohne Ton gilt
    public static let tonAusTestbetriebText = "Ton aus (Testbetrieb)"
    /// Testbetrieb ohne Ton (nur Debug und Release-Test setzen ihn; die Engine selbst kennt keine Build-Art)
    public private(set) var tonAusTestbetrieb: Bool

    /// Am Mac: Standard-Ausgabegeraet lesen und Wechsel beobachten (CoreAudio; im Testbetrieb ohne Ton nicht)
    private func tonAusgabeBeobachten() {
        #if os(macOS)
        guard tonAusgabe == nil else { return }
        tonGeraet = TonAusgabe.standardGeraet()?.name
        tonAusgabe = TonAusgabe { [weak self] uid, name in self?.ausgabeGewechselt(uid: uid, name: name) }
        #endif
    }

    /// Testbetrieb ohne Ton ein- oder ausschalten (Steuerung `app.ton_aus`). Laeuft eine Datei, setzt die Engine an der
    /// aktuellen Stelle neu auf: ein den Audio-Renderer aus dem Synchronizer (auf der Takt-Queue), aus mit einem neuen
    /// Renderer. War der Ton schon wegen eines Problems aus (`tonProblem`), bleibt die Meldung bis zur naechsten Datei.
    public func tonAusTestbetriebSetzen(_ an: Bool) {
        guard an != tonAusTestbetrieb else { return }
        tonAusTestbetrieb = an
        let offen = demuxer != nil && (state == .playing || state == .paused)
        if an {
            if tonAus == nil {
                let a = Unverschickbar(audioRenderer), s = Unverschickbar(synchronizer)
                takt.einreihen("ton entfernen (testbetrieb)") {
                    s.wert.removeRenderer(a.wert, at: CMTimebaseGetTime(s.wert.timebase), completionHandler: nil)
                }
            }
            tonAus = Self.tonAusTestbetriebText
            ruheProtokoll("Ton aus (Testbetrieb)")
        } else {
            tonAusgabeBeobachten()
            if tonAus == Self.tonAusTestbetriebText { tonWiederEinsetzen() }
            ruheProtokoll("Ton wieder an (Testbetrieb beendet)")
        }
        guard offen else { return }
        restartReason = an ? "Ton aus (Testbetrieb)" : "Ton wieder an (Testbetrieb)"
        seek(to: currentTime)
    }

    /// Leert sich die Ton-Ausgabe selbst (Geraetewechsel), Ton ab der aktuellen Zeit neu; je Audio-Renderer
    private func tonBeobachten() {
        if let t = tonLeerungToken { NotificationCenter.default.removeObserver(t) }
        tonLeerungToken = NotificationCenter.default.addObserver(forName: .AVSampleBufferAudioRendererWasFlushedAutomatically,
                                                                 object: audioRenderer, queue: .main) { [weak self] _ in
            // Ausgabe hat gewechselt (z. B. HDMI, AirPods): Ton ab der aktuellen Zeit neu einspeisen.
            MainActor.assumeIsolated {
                guard let self, self.demuxer != nil else { return }
                // Leert sie sich gleich nach einem solchen Neustart an derselben Stelle wieder (kaputter Rahmen, den
                // die Pruefung nicht erkennt), haengt die Wiedergabe in einer Schleife: nach dem dritten Mal 1 s weiter.
                let jetzt = Date()
                if let l = self.letzteLeerung, jetzt.timeIntervalSince(l.zeit) < 1.5, abs(self.currentTime - l.ziel) < 0.5 {
                    self.leerungenInFolge += 1
                } else {
                    self.leerungenInFolge = 1
                }
                var ziel = self.currentTime
                if self.leerungenInFolge >= 3 {
                    ziel += 1
                    self.leerungenInFolge = 0
                    self.restartReason = "Ton-Ausgabe leert sich wiederholt, 1 s weiter"
                } else {
                    self.restartReason = "Ton-Ausgabe automatisch geleert"
                }
                self.tonLeerungen += 1
                self.letzteLeerung = (jetzt, ziel)
                self.seek(to: ziel)
            }
        }
    }

    #if os(macOS)
    @ObservationIgnored private var tonAusgabe: TonAusgabe?
    /// Name des Ausgabegeraets, auf dem der Ton gerade laeuft (Diagnose), und Zahl der Wechsel seit dem Start
    public private(set) var tonGeraet: String?
    public private(set) var tonGeraetWechsel = 0

    /// Standard-Ausgabegeraet gewechselt: Renderer auf das neue Geraet, Ton ab der aktuellen Zeit neu
    private func ausgabeGewechselt(uid: String?, name: String?) {
        guard uid != tonGeraetUID || tonGeraetUID == nil else { return }
        tonGeraet = name
        tonGeraetWechsel += 1
        let leerungen = tonLeerungen
        tonGeraetUID = uid
        let a = Unverschickbar(audioRenderer)
        takt.einreihen("ton-geraet") { a.wert.audioOutputDeviceUniqueID = uid }
        guard demuxer != nil, state == .playing || state == .paused else { return }
        // Leert sich der Renderer nicht selbst (dann speist der Beobachter oben neu ein), hier neu einspeisen
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.tonLeerungen == leerungen, self.demuxer != nil else { return }
            self.restartReason = "Ausgabegeraet gewechselt (\(name ?? "?"))"
            self.seek(to: self.currentTime)
        }
    }
    #endif

    private func pufferungAnwenden() {
        pufferung = pufferungVorgabe ?? (!quelleImNetz ? .lokal : serverLast ? .netzUnterLast : .netz)
        if quelleImNetz || pufferungVorgabe != nil { IOSettings.httpReadAheadBlocks = pufferung.netzBloecke }
    }

    // MARK: - Oeffnen

    /// Datei, Playlist (.mpls) oder Blu-ray-Ordner (lokal oder HTTP mit "/" am Ende).
    /// `session`: eigene URLSession fuer HTTPS mit festgenageltem Schluessel (Mediathek-Server).
    /// `playlist`: bei Blu-ray (Ordner, Abbild) die Playlist, etwa aus dem Katalog des Servers; sonst die Hauptplaylist.
    /// `audioOffset`/`subtitleOffset`: Versatz fuer diese Datei (etwa gespeichert je Fassung), gilt ab dem ersten Bild.
    /// `anzeige`: Anzeigegroesse laut Server (`technik.video.anzeige_breite`/`anzeige_hoehe`), Rueckfall fuers Seitenverhaeltnis.
    /// `ab`: gleich an dieser Stelle aufsetzen (Weiterschauen), statt bei 0 zu beginnen und danach zu spulen: das erste
    /// Bild kommt nach einem Aufsetzen statt nach zweien (Auftrag Engine 20, Punkt 3).
    public func open(url: URL, headers: [String: String] = [:], session: URLSession? = nil, playlist: String? = nil,
                     audioOffset: Double = 0, subtitleOffset: Double = 0, anzeige: (breite: Int, hoehe: Int)? = nil,
                     ab: Double? = nil, hls hlsURL: URL? = nil, begleitton: [BegleittonSpur] = []) {
        begleittonAngebot = begleitton.isEmpty ? nil : (begleitton, headers, session)
        // UHD-Abbild als HLS vom Server (Auftrag Engine 52): AVPlayer, Rueckfall auf `url` mit der eigenen Engine
        if let hlsURL {
            openHLS(HLSWeg.Ziel(hls: hlsURL, rueckfall: url, kopf: headers, sitzung: session, playlist: playlist,
                                audioOffset: audioOffset, subtitleOffset: subtitleOffset, anzeige: anzeige,
                                begleitton: begleitton), ab: ab)
            return
        }
        // Wiedergabe startet mit Winkel 1; `waehleWinkel` oeffnet dieselbe Quelle mit einem anderen neu
        let neu: @Sendable (Int) async throws -> any MediaDemuxer = { w in
            try await MediaOpener.open(url: url, headers: headers, session: session, playlist: playlist, winkel: w)
        }
        // Mit Begleitton haengt `mitBegleitton` die Tondateien an (auch nach einem Wechsel des Winkels)
        winkelOeffnen = neu
        startposition = ab.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        open(description: url.isFileURL ? url.lastPathComponent : url.absoluteString, remote: !url.isFileURL, anzeige: anzeige,
             audioOffset: audioOffset, subtitleOffset: subtitleOffset) {
            try await neu(1)
        }
    }

    /// Haengt die Tondateien des Begleittons an den Demuxer des Abbilds. Laesst sich keine oeffnen, spielt die Datei
    /// ohne Begleitton weiter (sichtbar in `begleittonProblem`, die Quellspuren bleiben waehlbar).
    private func mitBegleitton(_ d: any MediaDemuxer) async -> any MediaDemuxer {
        guard let a = begleittonAngebot, !a.spuren.isEmpty else { return d }
        do {
            let b = try await BegleittonDemuxer.open(haupt: d, spuren: a.spuren, headers: a.kopf, session: a.sitzung)
            await b.beiAusfallMelden { [weak self] ausfall, nummer in
                Task { @MainActor in self?.begleittonFaelltAus(ausfall, nummer: nummer) }
            }
            return b
        } catch {
            begleittonProblem = "Tondatei nicht erreichbar: \(error)"
            begleittonStoerung = .tondateiFehlt
            WiedergabeMesswerte.log.notice("begleitton_fehlt grund=\(String(describing: error), privacy: .public)")
            return d
        }
    }

    /// Die Tondatei liefert nicht mehr: sichtbar melden und auf die Quellspur (DTS-Kern, eingeschraenkt) zurueckfallen,
    /// sonst ohne Ton weiterspielen; nie stumm stehen bleiben (Auftrag Engine 54, Punkt 2)
    private func begleittonFaelltAus(_ a: BegleittonAusfall, nummer: UInt64) {
        guard selectedAudioTrack == nummer, hls == nil else { return }
        begleittonAusgefallen.insert(nummer)
        let quelle = demuxTracks.first { $0.number == nummer }?.abgeleitetVon
        let rueckfall = quelle.flatMap { q in demuxTracks.first { $0.number == q && AudioTrackChoice.isPlayable($0) } }
        begleittonProblem = "Begleitton ausgefallen: \(a.grund)" + (rueckfall != nil ? " – spielt die Originalspur" : " – ohne Ton")
        begleittonStoerung = rueckfall != nil ? .ausgefallenOriginal : .ausgefallenOhneTon
        WiedergabeMesswerte.log.notice("begleitton_ausfall grund=\(a.grund, privacy: .public) rueckfall=\(rueckfall.map { String($0.number) } ?? "-", privacy: .public)")
        restartReason = "Begleitton ausgefallen"
        selectedAudioTrack = rueckfall?.number
        seek(to: currentTime)
    }

    /// Zahl der Winkel der laufenden Datei (Blu-ray, DVD; 1 ohne) und der gespielte (ab 1)
    public private(set) var winkelAnzahl = 1
    public private(set) var winkel = 1
    /// Letzter Fehler beim Wechsel des Winkels (Diagnose)
    public private(set) var winkelFehler: String?
    @ObservationIgnored var winkelOeffnen: (@Sendable (Int) async throws -> any MediaDemuxer)?

    /// Server-Bildspuren neu anlegen (Zeitplan mit `?winkel=`), etwa nach einem Wechsel des Winkels
    @ObservationIgnored private var serverSpurNeu: (@MainActor (URL) -> ServerBildSpur)?

    private func serverSpur(_ spur: ServerBildSpur, nummer: UInt64) -> ServerBildSpur {
        spur.geladen = { [weak self] in
            Task { @MainActor in
                guard let self, self.selectedSubtitleTrack == nummer else { return }
                self.updateSubtitle(self.taktZeit())
            }
        }
        return spur
    }

    /// Zeitplan-Adresse fuer einen Winkel: `winkel=n` ab 2, bei 1 ohne (wie aeltere Server es kennen)
    nonisolated static func mitWinkel(_ url: URL, _ w: Int) -> URL {
        guard var k = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        var q = (k.queryItems ?? []).filter { $0.name != "winkel" }
        if w > 1 { q.append(URLQueryItem(name: "winkel", value: String(w))) }
        k.queryItems = q.isEmpty ? nil : q
        return k.url ?? url
    }

    /// Winkel wechseln (ab 1): dieselbe Quelle mit dem Winkel neu oeffnen und an der aktuellen Stelle weiter. Spuren und
    /// Kapitel sind fuer alle Winkel gleich (Blu-ray: STN je PlayItem, DVD: Titel); gewaehlte Spuren bleiben.
    public func waehleWinkel(_ n: Int) {
        guard hls == nil, n != winkel, (1...max(1, winkelAnzahl)).contains(n), let neu = winkelOeffnen else { return }
        let ab = currentTime
        enqueue { [self] in
            do {
                let d = await mitBegleitton(try await neu(n))
                await stopFeeder()
                demuxer = d
                winkel = await d.info.gespielterWinkel
                winkelFehler = nil
                // Bilduntertitel des Servers fuer den neuen Winkel (Zeitplan und Bilder mit ?winkel=)
                if let neuSpur = serverSpurNeu {
                    for (nr, alt) in serverSubtitles {
                        alt.beenden()
                        serverSubtitles[nr] = serverSpur(neuSpur(Self.mitWinkel(alt.zeitplanURL, winkel)), nummer: nr)
                    }
                    subtitleImage = nil
                }
                restartReason = "Winkel \(winkel)"
            } catch {
                if Task.isCancelled { return }
                winkelFehler = "\(error)"
            }
        }
        seek(to: ab)
    }

    public func open(source: any ByteSource, audioOffset: Double = 0, subtitleOffset: Double = 0) {
        winkelOeffnen = nil
        begleittonAngebot = nil
        startposition = nil
        open(description: source.description, remote: source.isRemote, anzeige: nil, audioOffset: audioOffset, subtitleOffset: subtitleOffset) {
            try await Demuxers.open(source)
        }
    }

    /// Beschreibung der zuletzt geoeffneten Quelle (Dateiname bzw. Adresse), fuer `open`: andere Quelle leert das Bild
    private var zuletztGeoeffnet: String?

    /// Beim Oeffnen auch das gezeigte Bild leeren: nur bei einer anderen Quelle als zuletzt
    nonisolated static func bildEntfernenBeimOeffnen(zuletzt: String?, neu: String) -> Bool { zuletzt != nil && zuletzt != neu }

    private func open(description: String, remote: Bool, anzeige: (breite: Int, hoehe: Int)?, audioOffset ton: Double,
                      subtitleOffset ut: Double, _ make: @escaping @Sendable () async throws -> any MediaDemuxer) {
        startMesser.beginne("oeffnen", ziel: startposition ?? 0)
        messungStarten()
        enqueue { [self] in
            hlsBeenden()
            anzeigeHinweis = anzeige
            quelleImNetz = remote
            pufferungAnwenden()
            seitenverhaeltnisVomServer = false
            tonLeerungen = 0
            audioOffset = Self.normalizedOffset(ton)
            subtitleOffset = Self.normalizedOffset(ut)
            await stopFeeder()
            tonFrueher = (0, 0)
            messungMelden(wandler)
            weiche = nil
            wandler?.invalidate()
            wandler = nil
            vorbereitetVerwerfen()
            telecineWeg?.invalidate()
            telecineWeg = nil
            zeilensprungWeg?.invalidate()
            zeilensprungWeg = nil
            setzeTakt(0, time: .zero, "oeffnen")
            tonWiederEinsetzen()
            haengerZeiten = []; ersteHaenger = []
            tonGeraetNeuGewaehlt = false; ersterIOZyklus = nil
            glaettungSchonungRuht = false
            glaettungVergleichAus = false
            // Andere Quelle: auch das gezeigte Bild weg (Befund Apple TV 17: sonst nannten Diagnose und Bildschirmfoto
            // bis zum ersten neuen Bild Groesse und Bild des vorigen Titels, "gezeigt 720x576" bei tit-1170). Dieselbe
            // Quelle noch einmal (neu oeffnen) behaelt es, damit kein schwarzes Bild dazwischen steht.
            leeren(bildEntfernen: Self.bildEntfernenBeimOeffnen(zuletzt: zuletztGeoeffnet, neu: description))
            zuletztGeoeffnet = description
            // Erst wenn Takt und Leeren durch sind, liest der neue Feeder (sonst leerte ein spaetes Leeren seinen Ton)
            if !(await takt.ausfuehren("oeffnen", {})) { ruheProtokoll("Takt-Queue haengt beim Oeffnen (\(takt.stand.laeuft ?? "?"))") }
            state = .loading
            do {
                #if os(iOS) || os(tvOS)
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                try? AVAudioSession.sharedInstance().setSupportsMultichannelContent(true)
                try? AVAudioSession.sharedInstance().setActive(true)
                #endif
                // Formate gelten je Datei: Spurnummern (TS-PID 4352, MKV 2) wiederholen sich zwischen Dateien
                audioFormats.reset()
                begleittonProblem = nil
                begleittonStoerung = nil
                begleittonAusgefallen = []
                let d = await mitBegleitton(try await make())
                let mtracks = await d.tracks
                let info = await d.info
                demuxer = d
                leserName = await Demuxers.leser(d)
                demuxTracks = mtracks
                winkelAnzahl = max(1, info.winkel)
                winkel = max(1, info.gespielterWinkel)
                winkelFehler = nil
                title = info.title ?? description
                duration = info.duration?.seconds ?? 0
                chapters = await d.chapters
                currentTime = 0
                stalls = 0
                stockerBeginn = nil; stockerLetzterMs = nil; stockerMsSumme = 0
                restarts = 0
                restartReasons = []
                haenger = 0
                glaettungGesperrt = false; einrichtungGescheitert = nil
                netz.neu(); wandlerZuletzt = nil
                glaettungEntscheidung = nil
                zielratePlan = nil
                glaettungProtokoll = []
                modusUeberschrieben = nil
                ueberBudgetSeit = nil
                subtitles.reset()
                for s in serverSubtitles.values { s.beenden() }
                serverSubtitles = [:]
                for s in serverTexts.values { s.beenden() }
                serverTexts = [:]
                subtitleForcedOnly = false
                subtitleText = nil
                subtitleImage = nil
                // Ohne Wahl nur erzwungene Untertitel zeigen (Text oder PGS), bevorzugt in der Sprache der Tonspur
                selectedSubtitleTrack = Self.forcedSubtitle(mtracks)

                let video = mtracks.first { $0.kind == .video && $0.isEnabled }
                videoTrack = video?.number
                videoFormat = nil
                var videoError: String?
                if let video, let c = VideoDecoderSupport.codec(of: video), !(await VideoDecoderSupport.isAvailableAbseits(c)) {
                    // VC-1 ueberall, MPEG-2 auf tvOS/iOS: VideoToolbox hat keinen Decoder (VideoDecoderSupport)
                    videoError = "kein Decoder auf diesem Geraet"
                } else if let video {
                    do {
                        var f = try VideoFormatFactory.make(for: video)
                        // Weder Container noch VUI nennen ein Seitenverhaeltnis: das des Servers (anzeige_breite/hoehe)
                        if let a = anzeigeHinweis, let g = f.mitAnzeige(breite: a.breite, hoehe: a.hoehe) {
                            f = g
                            seitenverhaeltnisVomServer = true
                        }
                        let st = DecoderProbe.sessionStatus(for: f.formatDescription)
                        if st == noErr {
                            videoFormat = f
                            // Wahl gleich mit dem Format, damit die Anzeige (Bildrate anpassen, tvOS-Kriterien) einmal auf die
                            // geplante Ausgaberate schaltet und nicht erst auf die Quellrate und dann auf 59,94
                            let e = entscheidung(f)
                            glaettungEntscheidung = e
                            zielratePlan = e.modus != .aus && !bildImBild ? Self.geplanteZielrate(f) : nil
                            zielrateAktualisieren()
                            // Wandler schon jetzt im Hintergrund einrichten, neben Ton, Untertiteln und Spulen
                            // (Befund afd5091-5: erster Start mit Glaettung 327 ms nur fuer die Einrichtung)
                            if e.modus != .aus, !glaettungGesperrt, !bildImBild { wandlerVorbereiten(f, e.modus) }
                        } else {
                            videoError = "Kein Decoder auf diesem Geraet (\(DecoderProbe.name(of: st)) \(st))"
                        }
                    } catch { videoError = "\(error)" }
                }
                videoProblem = videoError.map { "\(video.map(videoCodecName) ?? "Video"): \($0)" }
                tracks = mtracks.map { summary($0, videoError: $0.number == video?.number ? videoError : nil) }
                let choice = AudioTrackChoice.choose(mtracks)
                selectedAudioTrack = choice.track
                audioChoice = choice.reason
                // Ein Film ohne Bild ist nicht abspielbar, auch wenn der Ton ginge (VC-1, MPEG-2 auf tvOS/iOS)
                if let video, videoFormat == nil {
                    state = .failed("\(videoCodecName(video)): \(AudioTrackChoice.needsConverter) (\(videoError ?? "kein Decoder"))")
                    return
                }
                if videoFormat == nil && selectedAudioTrack == nil {
                    state = .failed(videoError ?? "Keine abspielbare Spur")
                    return
                }
                state = .ready
                wantsPlay = false
                startMesser.bereit()
                // Startposition (Weiterschauen): gleich dort aufsetzen statt erst bei 0 und danach spulen
                let ab = Self.startStelle(ab: startposition, dauer: duration)
                startposition = nil
                if ab > 0 { currentTime = ab; restartReason = "Start" }
                await restart(at: Nanoseconds.from(seconds: ab))
            } catch {
                // Abgebrochen (close): kein Fehler, die naechste Operation setzt den Zustand
                if !Task.isCancelled { state = .failed("\(error)") }
            }
        }
    }

    /// Wo `open(ab:)` aufsetzt. Liegt die Stelle hinter dem Ende (Stand einer laengeren Fassung, Demo-Stand auf kurzem
    /// Testmedium) oder in der letzten Sekunde, beginnt die Wiedergabe bei 0, wie frueher beim Spulen nach dem Oeffnen
    /// (`p < duration - 1`): sonst stuende sie am Ende, und der Fortschritt meldete den Titel als gesehen.
    nonisolated static func startStelle(ab: Double?, dauer: Double) -> Double {
        guard let ab, ab > 0, ab.isFinite else { return 0 }
        if dauer > 0, ab >= dauer - 1 { return 0 }
        return ab
    }

    // MARK: - Messwerte der Wiedergabe

    /// Sekundentakt der Messwerte; laeuft, solange die Engine lebt, misst nur mit offener Datei
    private func messungStarten() {
        messer.zuruecksetzen()
        guard messSchleife == nil else { return }
        messSchleife = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                await self.messungSekunde()
            }
        }
    }

    private func messungSekunde() async {
        switch state {
        case .loading, .ready, .playing, .paused: break
        default:
            messwerte = nil
            messer.zuruecksetzen()
            return
        }
        let jetzt = taktZeit().seconds
        var e = WiedergabeMesser.Engine(position: jetzt.isFinite ? jetzt : currentTime, zustand: Self.zustandKurz(state))
        if let s = feeder?.snapshot {
            e.bildWarteschlange = s.videoQueued
            e.tonWarteschlange = s.audioQueued
            // Erst ab dem ersten Paket seit Oeffnen/Spulen: vorher steht lastVideoPTS auf 0, und nach einem Sprung an
            // 900 s ergab das "-900 s Vorsprung" (Messlauf Engine 53, Blu-ray am A10X)
            if feeder?.hasVideo == true, s.videoEnqueued + s.videoQueued > 0 { e.vorsprungBild = s.lastVideoPTS.seconds - e.position }
            if feeder?.hasAudio == true, s.audioEnqueued + s.audioQueued > 0 { e.vorsprungTon = s.lastAudioEnd.seconds - e.position }
        }
        e.stocker = stalls
        e.stockerMs = stockerMsSumme + (stockerBeginn.map { (ProcessInfo.processInfo.systemUptime - $0) * 1000 } ?? 0)
        e.stockerLetzterMs = stockerLetzterMs
        e.puffert = isBuffering
        e.vorausBloecke = quelleImNetz ? IOSettings.httpReadAheadBlocks : 0
        e.blockMB = quelleImNetz ? 4 : 1
        e.verworfen = await rendererFrameMetrics()?.dropped
        if let h = hls {
            // HLS: Zahlen aus dem Zugriffsprotokoll des Systems (Netz und Demux macht AVPlayer; Netz zaehlt der Vermittler)
            let p = h.protokoll()
            e.verworfen = p.verworfen
            e.vorsprungBild = p.vorratS
            e.vorsprungTon = p.vorratS
            e.zustand = "hls-" + e.zustand
            e.vorausBloecke = 0
        }
        guard let w = messer.messen(e) else { return }
        messwerte = w
        if Self.messwerteLog { WiedergabeMesswerte.log.notice("\(w.zeile, privacy: .public)") }
    }

    nonisolated static func zustandKurz(_ s: State) -> String {
        switch s {
        case .idle: "leer"
        case .loading: "laedt"
        case .ready: "bereit"
        case .playing: "spielt"
        case .paused: "pause"
        case .ended: "ende"
        case .failed: "fehler"
        }
    }

    public func close() {
        // Laufende und wartende Operationen abbrechen (docs/engine-nebenlaeufigkeit.md, V3): ein Oeffnen oder Spulen, das
        // am Netz wartet (Datei in Bewegung bis 5 min, Wiederverbindung bis 60 s, Neustart mit Ansage), hielt sonst das
        // Schliessen und jedes folgende Oeffnen derselben Engine so lange auf
        operations?.cancel()
        enqueue { [self] in
            hlsBeenden()
            await stopFeeder()
            messungMelden(wandler)
            weiche?.abbrechen(); weiche = nil
            wandler?.invalidate()
            wandler = nil
            vorbereitetVerwerfen()
            telecineWeg?.invalidate()
            telecineWeg = nil
            zeilensprungWeg?.invalidate()
            zeilensprungWeg = nil
            glaettungAktiv = .aus
            glaettungEntscheidung = nil
            zielratePlan = nil
            zielrateAktualisieren()
            setzeTakt(0, time: .zero, "schliessen")
            leeren(bildEntfernen: true)
            demuxer = nil
            subtitleText = nil
            subtitleImage = nil
            subtitles.reset()
            for s in serverSubtitles.values { s.beenden() }
            serverSubtitles = [:]
            for s in serverTexts.values { s.beenden() }
            serverTexts = [:]
            subtitleForcedOnly = false
            tracks = []
            chapters = []
            videoFormat = nil
            state = .idle
        }
    }

    // MARK: - Steuerung

    public func play() {
        if hls != nil { hlsSpielen(); return }
        guard demuxer != nil else { return }
        wantsPlay = true
        if state == .ended {
            seek(to: 0)
            return
        }
        guard !isSeeking else { return }
        isBuffering = false
        setzeRate(playbackRate, "spielen")
        state = .playing
    }

    public func pause() {
        if hls != nil { hlsPause(); return }
        wantsPlay = false
        isBuffering = false
        setzeRate(0, "pause")
        if state == .playing { state = .paused }
    }

    /// Rate des Synchronizers setzen und jede tatsaechliche Aenderung zaehlen (Spike AC-3)
    private func setzeRate(_ r: Float, _ grund: String, puffern: Bool = false) {
        let alt = taktRate
        taktRate = r
        let s = Unverschickbar(synchronizer)
        takt.einreihen("rate \(r) \(grund)") { s.wert.rate = r }
        if alt == 0, r > 0 {
            netz.anlauf(grund, jetzt: ProcessInfo.processInfo.systemUptime)
            startMesser.taktLaeuft(zeit: taktZeit().seconds)
        }
        if r == 0 { startMesser.taktSteht() }
        if alt != r {
            tonRegelung.zaehle(.rate, bei: taktZeit().seconds, "\(alt)→\(r) \(grund)", puffern: puffern)
        }
    }

    /// Zeit des Takts direkt aus der Timebase (ohne den Synchronizer, siehe `taktRate`)
    private func taktZeit() -> CMTime {
        if let h = hls { return h.spieler.currentTime() }
        return CMTimebaseGetTime(synchronizer.timebase)
    }

    /// Renderer leeren, auf der Takt-Queue nach dem zuvor gesetzten Takt
    private func leeren(bildEntfernen: Bool = false) {
        let v = Unverschickbar(videoRenderer), a = Unverschickbar(audioRenderer), mitTon = tonAus == nil
        takt.einreihen("leeren") {
            if bildEntfernen { v.wert.flush(removingDisplayedImage: true, completionHandler: nil) } else { v.wert.flush() }
            // Ohne Ton haengt der Renderer nicht am Synchronizer; nicht anfassen (keine AudioQueue)
            if mitTon { a.wert.flush() }
        }
    }

    /// Schonung pruefen (Auftrag Engine 24, Punkt 2; Strom seit Engine 21): ruhen ohne Neustart und ohne Rueckfall,
    /// Wiederanlauf, sobald kein Grund mehr besteht; war die Wahl dieser Datei "aus" wegen Strom, an der Stelle neu waehlen.
    /// Die Anzeige gilt immer (auch bei fester Wahl: niemand sieht das Bild), Thermik und Strom nur mit Automatik.
    private func schonungPruefen() {
        var s = GlaettungsSchonung(anzeige: anzeigeVerborgen, thermik: GlaettungsSchonung.thermikJetzt())
        if let p = automatik?.plattform {
            let strom = GlaettungsStrom.jetzt()
            if strom != glaettungStrom { glaettungStrom = strom }
            s.strom = strom.grund(p)
            // Reichweite statt Schwelle: reicht der Akku mit Glaettung nicht bis zum Ende, ruht sie (mit dem auf diesem
            // Geraet gemessenen Verbrauch; ohne Messung gilt nur die Regel oben)
            var reichweite = false
            if s.strom == nil, p == .iOS, duration > 0 {
                let rest = max(0, duration - currentTime) / 60
                s.strom = StromReichweite.grund(akku: strom.akku, amNetz: strom.amNetz, verbrauch: stromVerbrauch, restMinuten: rest,
                                                ruht: glaettungSchonungRuht && glaettungReichweiteRuht)
                reichweite = s.strom != nil
            }
            if reichweite != glaettungReichweiteRuht { glaettungReichweiteRuht = reichweite }
        } else {
            s.thermik = "nominal"
        }
        if s.strom != glaettungStromGrund { glaettungStromGrund = s.strom }
        if s != glaettungSchonung { glaettungSchonung = s }
        switch s.schritt(ruht: glaettungSchonungRuht, wandler: wandler != nil,
                         ausWegenStrom: glaettungEntscheidung?.wegenStrom == true) {
        case .keiner:
            // Grund gewechselt (etwa Strom -> Fenster verdeckt), Ruhe bleibt: nur den Text nachziehen
            if glaettungSchonungRuht, let g = s.grund { glaettungProblem = Self.schonungText(s, g) }
        case .ruhen:
            glaettungSchonungRuht = true
            wandler?.ruhe = true
            glaettungProblem = Self.schonungText(s, s.grund ?? "")
            zielrateAktualisieren()
            ruheProtokoll("Ruhe: \(s.grund ?? "")")
        case .wiederanlauf:
            glaettungSchonungRuht = false
            if netz.stand.urteil != "ruht" { wandler?.ruhe = false }
            glaettungProblem = netz.stand.urteil == "ruht" ? netz.stand.grund : nil
            netz.anlauf("schonung", jetzt: ProcessInfo.processInfo.systemUptime)
            zielrateAktualisieren()
            ruheProtokoll("Schonung vorbei, Wiederanlauf")
        case .neuWaehlen:
            guard demuxer != nil, !isSeeking else { return }
            restartReason = "Strom wieder normal, Glaettung"
            seek(to: currentTime)
        }
    }

    /// Text fuer `glaettungProblem` in der Schonung (Strom wie bisher "Akku schonen")
    nonisolated static func schonungText(_ s: GlaettungsSchonung, _ g: String) -> String {
        let wozu = s.strom != nil ? "Akku schonen" : GlaettungsSchonung.thermikZuHeiss(s.thermik) ? "Geraet kuehlen" : "nicht sichtbar"
        return "\(g): Glaettung ruht (\(wozu))"
    }

    /// Neuer Audio-Renderer mit den Einstellungen der Engine (nicht vom alten gelesen: der kann haengen)
    private func neuerTonRenderer() -> AVSampleBufferAudioRenderer {
        let r = AVSampleBufferAudioRenderer()
        r.audioTimePitchAlgorithm = TonRegelungZaehler.algorithmusAusUmgebung()
        r.volume = volume
        #if os(macOS)
        if let uid = tonGeraetUID { r.audioOutputDeviceUniqueID = uid }
        #endif
        return r
    }

    /// Befund 3: die Ton-Ausgabe haengt (ein Aufruf auf der Takt-Queue kommt nicht zurueck) oder der Takt stand zweimal
    /// in einer Minute. Glaettung fuer diese Wiedergabe aus, warten, bis der haengende Aufruf zurueck ist (das System gibt
    /// nach rund 10 s auf; der Hauptthread bleibt frei), dann einen neuen Audio-Renderer einsetzen und an `ziel` neu
    /// aufsetzen. Kommt die Queue in 30 s nicht frei, endet die Wiedergabe mit Meldung statt in einer Schleife.
    private func tonWegErneuern(grund: String, ziel: Double, glaettungAus: Bool = true) {
        guard !tonWegInArbeit else { return }
        tonWegInArbeit = true
        tonWegNeu += 1
        ruheProtokoll("Ton-Weg neu (\(grund))")
        // Bei einem gestoerten Ton-Geraet (Neuwahl) bleibt die Glaettung: sie ist dort nicht die Ursache
        if glaettungAus, !glaettungGesperrt, wandler != nil || (glaettungEntscheidung?.modus ?? .aus) != .aus {
            glaettungGesperrt = true
            wandlerZuletzt = wandler?.statistik
            glaettungProblem = "\(grund): Glaettung aus bis zum Ende, Ton-Weg neu"
            zielrateAktualisieren()
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var frei = false
            for _ in 0..<6 where !frei { frei = await self.takt.ausfuehren("warten auf ton", grenze: 5, {}) }
            guard frei else {
                self.tonWegInArbeit = false
                self.ruheProtokoll("Takt-Queue 30 s blockiert")
                self.wantsPlay = false
                self.state = .failed("Ton-Ausgabe des Systems haengt (\(self.takt.stand.laeuft ?? "?")). Bitte die Wiedergabe neu starten.")
                return
            }
            if self.tonAus == nil {
                let alt = Unverschickbar(self.audioRenderer), neu = Unverschickbar(self.neuerTonRenderer()), s = Unverschickbar(self.synchronizer)
                _ = await self.takt.ausfuehren("ton neu") {
                    s.wert.removeRenderer(alt.wert, at: CMTimebaseGetTime(s.wert.timebase), completionHandler: nil)
                    s.wert.addRenderer(neu.wert)
                }
                self.audioRenderer = neu.wert
                self.tonBeobachten()
            }
            self.tonWegInArbeit = false
            self.restartReason = grund
            self.seek(to: ziel)
        }
    }

    /// Dritter Haenger in einer Minute: ohne Ton weiter (Audio-Renderer entfernt, das Bild laeuft auf der Uhr des
    /// Synchronizers), mit Meldung in der Diagnose. Die naechste Datei bekommt wieder einen Ton-Weg.
    private func ohneTonWeiter(grund: String, ziel: Double, problem: TonProblem = .antwortetNicht) {
        guard tonAus == nil else { restartReason = grund; seek(to: ziel); return }
        tonAus = "\(grund): ohne Ton weiter"
        tonProblem = problem
        messlaufZustand()
        ruheProtokoll("ohne Ton (\(grund))")
        let a = Unverschickbar(audioRenderer), s = Unverschickbar(synchronizer)
        takt.einreihen("ton entfernen") { s.wert.removeRenderer(a.wert, at: CMTimebaseGetTime(s.wert.timebase), completionHandler: nil) }
        restartReason = tonAus
        seek(to: ziel)
    }

    /// Nach so vielen Sekunden ohne fortschreitenden Takt (Rate > 0, nicht am Puffern, mit Ton) gilt der erste IO-Zyklus
    /// als ausgeblieben. Im Fluss laeuft der Takt nach dem Aufsetzen sofort (der Preroll ist vorher fertig); 1,5 s sind
    /// weit davon und ein Drittel des Waechters (5 s). `ENGINE_TON_IO_FRIST_S`, 0 = aus.
    static let ersterIOZyklusS = ProcessInfo.processInfo.environment["ENGINE_TON_IO_FRIST_S"].flatMap(Double.init) ?? 1.5

    /// Ton-Geraet pruefen und danach handeln (`TonGeraetSchritt`): in Ordnung oder nicht pruefbar -> `sonst` (die Stufe
    /// des Waechters wie bisher); gestoert -> Ausgabegeraet neu waehlen (Standardgeraet erneut, neuer Renderer) und nach
    /// dem Aufsetzen noch einmal pruefen; gestoert auch danach -> ohne Ton weiter mit Meldung.
    private func tonGeraetPruefen(anlass: String, ziel: Double, sonst: @escaping @MainActor () -> Void) {
        guard let pruefer = tonGeraetPruefer, !tonGeraetPruefungLaeuft else { sonst(); return }
        tonGeraetPruefungLaeuft = true
        Task { @MainActor [weak self] in
            let p = await pruefer.pruefe(anlass: anlass)
            guard let self else { return }
            self.tonGeraetPruefungLaeuft = false
            self.tonGeraetPruefungMerken(p)
            switch TonGeraetSchritt.fuer(p.befund, schonNeuGewaehlt: self.tonGeraetNeuGewaehlt) {
            case .wieBisher:
                sonst()
            case .geraetNeuWaehlen:
                self.tonGeraetNeuGewaehlt = true
                self.ausgabegeraetNeuWaehlen(p)
                self.tonWegErneuern(grund: "Tonausgabe \(p.befund.rawValue) (\(p.geraet ?? "?")): Ausgabegeraet neu gewaehlt", ziel: ziel,
                                    glaettungAus: false)
                self.nachNeuwahlPruefen()
            case .ohneTonMitMeldung:
                self.ohneTonWeiter(grund: "Tonausgabe antwortet nicht (\(p.befund.rawValue), \(p.geraet ?? "?"))", ziel: ziel)
            }
        }
    }

    /// Nach der Neuwahl: laeuft der Takt wieder? Sonst noch einmal pruefen, gestoert -> ohne Ton mit Meldung
    private func nachNeuwahlPruefen() {
        Task { @MainActor [weak self] in
            // Warten, bis der neue Ton-Weg aufgesetzt ist (hoechstens 30 s, wie tonWegErneuern), dann die Frist
            for _ in 0..<300 {
                guard let self, self.tonWegInArbeit || self.isSeeking else { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .seconds(Self.ersterIOZyklusS))
            guard let self, self.tonAus == nil, self.state == .playing, !self.isBuffering, self.taktRate > 0 else { return }
            let vorher = self.taktZeit().seconds
            try? await Task.sleep(for: .milliseconds(300))
            guard self.taktZeit().seconds - vorher < 0.05 else { return }   // Takt laeuft: Neuwahl hat geholfen
            self.tonGeraetPruefen(anlass: "nach_neuwahl", ziel: self.taktZeit().seconds) {}
        }
    }

    /// Ausgabegeraet neu waehlen: das Standardgeraet erneut (UID aus der Pruefung, sonst Standard des Systems). Die
    /// Systemeinstellung selbst bleibt unberuehrt; der neue Renderer verbindet sich frisch mit dem Geraet.
    private func ausgabegeraetNeuWaehlen(_ p: TonGeraetPruefung) {
        #if os(macOS)
        tonGeraetUID = p.uid
        tonGeraet = p.geraet ?? tonGeraet
        #endif
        ruheProtokoll("Ausgabegeraet neu gewaehlt (\(p.geraet ?? "Standard"), \(p.befund.rawValue))")
    }

    private func tonGeraetPruefungMerken(_ p: TonGeraetPruefung) {
        tonGeraetPruefungen.append(p)
        if tonGeraetPruefungen.count > 6 { tonGeraetPruefungen.removeFirst() }
        ruheProtokoll("Ton-Geraet \(p.anlass): \(p.befund.rawValue)\(p.samples.map { String(format: ", %.0f Samples", $0) } ?? "")")
    }

    /// Neue Datei nach "ohne Ton": wieder ein Ton-Weg
    private func tonWiederEinsetzen() {
        guard tonAus != nil else { return }
        if tonAusTestbetrieb {
            // Testbetrieb: kein Ton-Weg; ein Problem der vorigen Datei gilt nicht mehr
            tonAus = Self.tonAusTestbetriebText
            tonProblem = nil
            return
        }
        tonAus = nil
        tonProblem = nil
        let neu = Unverschickbar(neuerTonRenderer()), s = Unverschickbar(synchronizer)
        takt.einreihen("ton einsetzen") { s.wert.addRenderer(neu.wert) }
        audioRenderer = neu.wert
        tonBeobachten()
    }

    /// Die ersten vier Haenger mit Zustand fuer die Diagnose (warum stand der Takt zuerst?)
    private func haengerMerken(_ stufe: HaengerStufe, _ s: Feeder.Snapshot, _ now: Double) {
        guard ersteHaenger.count < 4 else { return }
        let ws = wandler?.statistik
        var t = String(format: "%.1f s %@: Video %d in der Schlange, gelesen bis +%.2f s; Ton %d in der Schlange, %d eingereiht, gelesen bis +%.2f s",
                       now, stufe.rawValue, s.videoQueued, s.lastVideoPTS.seconds - now, s.audioQueued, s.audioEnqueued,
                       s.lastAudioEnd.seconds - now)
        let ts = takt.stand
        // Zwei getrennte Waechter (Befund 556e014-4 las "0 ueberfaellig" als Prozessor-Waechter): die Takt-Queue zaehlt
        // Synchronizer-Aufrufe ueber ihrer Grenze, die Glaettung Prozessor-Aufrufe ueber 500 ms (`ueberfaellige_aufrufe`)
        t += "; Takt-Queue \(ts.laeuft.map { "haengt in \($0) seit \(ts.laeuftSeitS ?? 0) s" } ?? "frei"), Takt-Aufrufe ueberfaellig \(ts.ueberfaellig), max \(ts.dauerMsMax) ms"
        if let ws {
            t += String(format: "; Glaettung %@ Ausgabe %d, Prozessor-Aufrufe ueberfaellig %d, Notlauf %d, ruht %@", ws.ausgabeFormat,
                        ws.ausgegeben, ws.ueberfaelligeAufrufe, ws.notlaufPaare, ws.ruhe ? "ja" : "nein")
        }
        if let v = rendererVerworfen { t += "; Renderer verworfen \(v)" }
        ersteHaenger.append(t)
    }

    /// Takt setzen (Zeit und Rate zugleich: Oeffnen, Spulen, Neuaufsetzen) und zaehlen
    private func setzeTakt(_ r: Float, time: CMTime, _ grund: String) {
        taktRate = r
        let s = Unverschickbar(synchronizer)
        takt.einreihen("takt \(r) \(grund)") { s.wert.setRate(r, time: time) }
        if r > 0 { startMesser.taktLaeuft(zeit: time.seconds) } else { startMesser.taktSteht() }
        // Erster IO-Zyklus: laeuft der Takt mit Ton nach `ersterIOZyklusS` noch nicht, das Ton-Geraet pruefen (statt erst
        // nach drei Haengern des Waechters)
        ersterIOZyklus = r > 0 && tonAus == nil && tonGeraetPruefer != nil
            ? (time.seconds, Date().addingTimeInterval(Self.ersterIOZyklusS)) : nil
        // Neuer Feeder (Start, Spulen, Neuaufsetzen): Zaehler beginnen bei 0, das Netz mit einem Anlauf
        netz.anlauf(grund, jetzt: ProcessInfo.processInfo.systemUptime)
        tonRegelung.zaehle(.takt, bei: time.seconds, "\(r) \(grund)")
    }

    /// Messung (Lauf AL, Restjitter): Timebase um `sekunden` vorstellen, ohne die Rate zu aendern. Verschiebt die Phase
    /// der Bilder gegen den Takt der Anzeige; der Ton springt dabei um dieselbe Zeit (nur fuer Messlaeufe).
    public func taktVersetzen(_ sekunden: Double) {
        guard state == .playing, taktRate != 0 else { return }
        setzeTakt(taktRate, time: taktZeit() + CMTime(seconds: sekunden, preferredTimescale: 1_000_000), "phase")
    }

    public func togglePlayPause() {
        state == .playing ? pause() : play()
    }

    /// Spulen ueber die Cues: Sprung zum Keyframe davor, dann bis zur Zielzeit unsichtbar dekodieren.
    public func seek(to seconds: Double) {
        if hls != nil { hlsSpulen(seconds); return }
        let target = max(0, duration > 0 ? min(seconds, duration) : seconds)
        startMesser.spulenAngefordert(ziel: target)
        currentTime = target
        // Sonst haelt ein play() direkt danach den Zustand noch fuer "ended" und spult auf 0 zurueck
        if state == .ended { state = .paused }
        enqueue { [self] in
            await restart(at: Nanoseconds.from(seconds: target))
        }
    }

    public func skip(by seconds: Double) { seek(to: currentTime + seconds) }

    /// Wiedergaberate setzen (auf 0,75…2 begrenzt). Spielt die Engine gerade, wirkt sie sofort.
    public func setPlaybackRate(_ r: Float) {
        guard r.isFinite else { return }
        playbackRate = min(max(r, Self.playbackRateRange.lowerBound), Self.playbackRateRange.upperBound)
        if let h = hls { if state == .playing { h.spieler.rate = playbackRate }; return }
        if state == .playing, !isBuffering, !isSeeking { setzeRate(playbackRate, "wiedergaberate") }
    }

    /// Tonversatz setzen (auf 10 ms gerundet, ±5 s). Laeuft eine Datei, setzt die Engine an der aktuellen Stelle neu auf.
    public func setAudioOffset(_ s: Double) {
        // HLS: kein Tonversatz (das System spielt Bild und Ton gemeinsam)
        if hls != nil { return }
        let v = Self.normalizedOffset(s)
        guard v != audioOffset else { return }
        tonRegelung.zaehle(.versatz, bei: currentTime, String(format: "%.2f→%.2f s", audioOffset, v))
        audioOffset = v
        if demuxer != nil { seek(to: currentTime) }
    }

    /// Untertitelversatz setzen (auf 10 ms gerundet, ±5 s); der sichtbare Untertitel wechselt sofort.
    public func setSubtitleOffset(_ s: Double) {
        let v = Self.normalizedOffset(s)
        guard v != subtitleOffset else { return }
        subtitleOffset = v
        updateSubtitle(taktZeit())
    }

    /// Bilduntertitelspur, die der Server als Zeitplan und PNG liefert (`format=bilder`), fuer Spuren, die die Engine nicht
    /// selbst dekodiert (DVD-/Blu-ray-Abbild und M2TS am Server, MKV mit zlib-gepackter Spur, Original einer umgewandelten DVD).
    public struct ServerSubtitleTrack: Sendable, Equatable {
        public var spur: Int
        /// "pgs" oder "vobsub" (Protokoll `UntertitelFormat`)
        public var format: String
        public var language: String
        public var forced: Bool
        public var isDefault: Bool
        /// Adresse des Zeitplans (`/dateien/{id}/untertitel/{spur}?format=bilder`)
        public var zeitplan: URL
        /// Eigene, nicht dekodierbare Spur dieser Nummer ersetzen (MKV: gleiche Nummer); sonst eine neue Nummer ab 10000
        public var replaces: UInt64?

        public init(spur: Int, format: String, language: String, forced: Bool = false, isDefault: Bool = false,
                    zeitplan: URL, replaces: UInt64? = nil) {
            self.spur = spur
            self.format = format
            self.language = language
            self.forced = forced
            self.isDefault = isDefault
            self.zeitplan = zeitplan
            self.replaces = replaces
        }
    }

    /// Erste Nummer fuer Server-Spuren ohne eigene Entsprechung (ueber allen TS-PIDs und MKV-Spurnummern)
    nonisolated public static let serverSubtitleBase: UInt64 = 10_000

    /// Server-Bilduntertitel in die Spurliste aufnehmen (nach dem Oeffnen; gilt bis zum naechsten). Laedt nichts: den
    /// Zeitplan holt erst die Wahl der Spur. Liefert die vergebenen Spurnummern.
    @discardableResult
    public func addServerSubtitles(_ list: [ServerSubtitleTrack], headers: [String: String] = [:], session: URLSession? = nil,
                                   fetch: ServerBildSpur.Holer? = nil) -> [UInt64] {
        var vergeben: [UInt64] = []
        for t in list {
            var n: UInt64
            if let r = t.replaces, let i = tracks.firstIndex(where: { $0.number == r && $0.kind == "subtitle" && !$0.isPlayable }) {
                n = r
                tracks.remove(at: i)
            } else {
                n = Self.serverSubtitleBase + UInt64(max(t.spur, 0))
                while tracks.contains(where: { $0.number == n }) || serverSubtitles[n] != nil || serverTexts[n] != nil { n += 1 }
            }
            let neu: @MainActor (URL) -> ServerBildSpur = { url in
                fetch.map { ServerBildSpur(zeitplan: url, holen: $0) } ?? ServerBildSpur(zeitplan: url, kopf: headers, sitzung: session)
            }
            serverSpurNeu = neu
            serverSubtitles[n] = serverSpur(neu(Self.mitWinkel(t.zeitplan, winkel)), nummer: n)
            let codec = t.format == "vobsub" ? "VobSub" : "PGS"
            tracks.append(TrackSummary(number: n, kind: "subtitle", codec: codec, language: t.language, name: nil,
                                       isDefault: t.isDefault, isPlayable: true,
                                       detail: "Bild (\(codec), Server)" + (t.forced ? " · erzwungen" : ""), note: nil,
                                       isServerImages: true))
            vergeben.append(n)
        }
        return vergeben
    }

    /// Server-Spur dieser Nummer (Tests, Diagnose)
    public func serverSubtitle(_ number: UInt64) -> ServerBildSpur? { serverSubtitles[number] }

    /// Untertiteldatei neben dem Film als Spur (Server ab Sitzung 40, `GET /dateien/{id}/untertitel`, Spur ab 10001).
    public struct ServerTextTrack: Sendable, Equatable {
        /// Spurnummer des Servers (ab 10001); die Engine uebernimmt sie, wenn frei
        public var spur: Int
        /// Format der Datei ("srt", "ass", "webvtt"), nur zur Anzeige; geholt wird `url`
        public var format: String
        public var language: String
        public var forced: Bool
        public var sdh: Bool
        public var isDefault: Bool
        /// Dateiname neben dem Film ("Film (2001).de.srt")
        public var datei: String?
        /// `/dateien/{id}/untertitel/{spur}?format=webvtt` (oder `format=roh` bei SRT, Weg `datei`)
        public var url: URL
        /// Per Texterkennung erkannt (Server: `untertitel_erkennen`, Name `….ocr.vtt`)
        public var recognized: Bool

        public init(spur: Int, format: String, language: String, forced: Bool = false, sdh: Bool = false,
                    isDefault: Bool = false, datei: String? = nil, url: URL, recognized: Bool = false) {
            self.recognized = recognized
            self.spur = spur
            self.format = format
            self.language = language
            self.forced = forced
            self.sdh = sdh
            self.isDefault = isDefault
            self.datei = datei
            self.url = url
        }
    }

    /// Untertiteldateien in die Spurliste aufnehmen (nach dem Oeffnen, vor den Server-Bildspuren; gilt bis zum naechsten).
    /// Laedt nichts: die Datei holt erst die Wahl der Spur. Liefert die vergebenen Spurnummern (die des Servers, wenn frei).
    @discardableResult
    public func addServerTextSubtitles(_ list: [ServerTextTrack], headers: [String: String] = [:], session: URLSession? = nil,
                                       fetch: ServerBildSpur.Holer? = nil) -> [UInt64] {
        var vergeben: [UInt64] = []
        for t in list {
            var n = UInt64(max(t.spur, 0))
            if n == 0 { n = Self.serverSubtitleBase }
            while tracks.contains(where: { $0.number == n }) || serverSubtitles[n] != nil || serverTexts[n] != nil { n += 1 }
            let spur = fetch.map { ServerTextSpur(url: t.url, holen: $0) } ?? ServerTextSpur(url: t.url, kopf: headers, sitzung: session)
            let nummer = n
            spur.geladen = { [weak self] in
                Task { @MainActor in
                    guard let self, self.selectedSubtitleTrack == nummer else { return }
                    self.updateSubtitle(self.taktZeit())
                }
            }
            serverTexts[n] = spur
            let codec = t.format.uppercased()
            var detail = "Datei (\(codec), Server)"
            if t.forced { detail += " · erzwungen" }
            if t.sdh { detail += " · SDH" }
            if t.recognized { detail += " · erkannt" }
            var summary = TrackSummary(number: n, kind: "subtitle", codec: codec, language: t.language, name: t.datei,
                                       isDefault: t.isDefault, isPlayable: true, detail: detail, note: nil,
                                       isServerFile: true, isSDH: t.sdh)
            summary.isRecognized = t.recognized
            tracks.append(summary)
            vergeben.append(n)
        }
        return vergeben
    }

    /// Untertiteldatei dieser Nummer (Tests, Diagnose)
    public func serverTextSubtitle(_ number: UInt64) -> ServerTextSpur? { serverTexts[number] }

    public func selectAudioTrack(_ number: UInt64?) {
        guard number != selectedAudioTrack else { return }
        if let h = hls {
            guard let n = number else { return }
            selectedAudioTrack = n
            Task { await h.tonWaehlen(n) }
            return
        }
        selectedAudioTrack = number
        seek(to: currentTime)
    }

    /// Untertitelspur waehlen (nil = aus). Text wird ohnehin mitgelesen und erscheint sofort;
    /// PGS wird nur fuer die gewaehlte Spur dekodiert, deshalb ab der aktuellen Stelle neu einlesen.
    public func selectSubtitleTrack(_ number: UInt64?, forcedOnly: Bool = false) {
        guard number != selectedSubtitleTrack || forcedOnly != subtitleForcedOnly else { return }
        // Abgewaehlte Server-Spur: ein Warten auf den Server (503 untertitel_wird_gelesen) endet
        if let alt = selectedSubtitleTrack, alt != number { serverSubtitles[alt]?.beenden(); serverTexts[alt]?.beenden() }
        selectedSubtitleTrack = number
        subtitleForcedOnly = number != nil && forcedOnly && serverSubtitles[number!] != nil
        if let n = number, let s = serverSubtitles[n] {
            // Server-Bilder: kein neues Einlesen, Zeitplan holen und ab der aktuellen Stelle vorladen
            s.starten()
            updateSubtitle(taktZeit())
        } else if let n = number, let s = serverTexts[n] {
            // Untertiteldatei: einmal holen, dann wie eingebetteter Text
            s.starten()
            updateSubtitle(taktZeit())
        } else if let t = demuxTracks.first(where: { $0.number == number }), SubtitleText.isBitmap(t.codecID) {
            seek(to: currentTime)
        } else {
            updateSubtitle(taktZeit())
        }
    }

    // MARK: - Intern

    static func forcedSubtitle(_ tracks: [MediaTrack]) -> UInt64? {
        let forced = tracks.filter { $0.kind == .subtitle && $0.isForced && (SubtitleText.isText($0.codecID) || SubtitleText.isBitmap($0.codecID)) }
        guard forced.count > 1 else { return forced.first?.number }
        let audio = AudioTrackChoice.choose(tracks)
        let lang = tracks.first { $0.number == audio.track }.flatMap(AudioTrackChoice.languageCode(of:))
        return (forced.first { AudioTrackChoice.languageCode(of: $0) == lang } ?? forced.first)?.number
    }

    private func updateSubtitle(_ t: CMTime) {
        guard t.isValid else { return }
        if let n = selectedSubtitleTrack, let s = serverSubtitles[n] {
            // Server-Bilder auf der Zeitachse der Engine (Sekunden ab Beginn der Datei), Versatz wie bei Text
            let sek = t.seconds - subtitleOffset
            s.vorladen(ab: sek, nurErzwungen: subtitleForcedOnly)
            let img = s.bild(at: sek, nurErzwungen: subtitleForcedOnly)
            if img != subtitleImage { subtitleImage = img }
            let w = s.wirdGelesen
            if w != subtitleWartetProzent { subtitleWartetProzent = w }
            if subtitleText != nil { subtitleText = nil }
            return
        }
        if subtitleWartetProzent != nil { subtitleWartetProzent = nil }
        if let n = selectedSubtitleTrack, let s = serverTexts[n] {
            // Untertiteldatei: Sekunden ab Beginn der Datei, Versatz wie bei eingebettetem Text
            let text = s.text(at: t.seconds - subtitleOffset)
            if text != subtitleText { subtitleText = text }
            if subtitleImage != nil { subtitleImage = nil }
            return
        }
        var text: String?
        var set: PGSDisplaySet?
        if let n = selectedSubtitleTrack {
            // Versatz: ein Untertitel mit Startzeit s erscheint bei s + subtitleOffset
            let now = Nanoseconds.from(seconds: t.seconds - subtitleOffset)
            text = subtitles.text(at: now, track: n)
            set = subtitles.pgsDisplaySet(at: now, track: n)
        }
        if text != subtitleText { subtitleText = text }
        if let set {
            // Bild nur beim Wechsel des Bildsatzes neu zusammensetzen
            if set.time != subtitleImage?.time || (set.isClear && subtitleImage != nil) { subtitleImage = SubtitleImage(set) }
        } else if subtitleImage != nil {
            subtitleImage = nil
        }
    }

    /// Operationen (Oeffnen, Spulen, Spurwechsel) laufen nacheinander. Ein Abbruch (`close`) gilt fuer die ganze Kette:
    /// er reicht an die vorige Operation weiter, wartende beginnen nicht mehr, die laufende endet am naechsten `await`.
    private func enqueue(_ op: @escaping @MainActor () async -> Void) {
        let previous = operations
        operations = Task { @MainActor in
            await withTaskCancellationHandler {
                await previous?.value
            } onCancel: {
                previous?.cancel()
            }
            if Task.isCancelled { return }
            await op()
        }
    }

    private func stopFeeder() async {
        if let f = feeder {
            let s = f.snapshot
            tonFrueher.unterlaeufe += s.audioUnderruns
            tonFrueher.spaet += s.audioLate
            feeder = nil
            // Befund 3: haengt die Ton-Ausgabe, kann der Feeder in `enqueue` stecken; nicht ewig warten (er ist als
            // angehalten markiert und greift die Renderer danach nicht mehr an)
            if await !TaktSteuerung.mitGrenze(2, { await f.stop() }) {
                ruheProtokoll("Feeder hielt nicht in 2 s an")
            }
        }
    }

    private func restart(at target: Nanoseconds) async {
        guard let demuxer else { return }
        restarts += 1
        restartReasons.append("\(restartReason ?? "Sprung") \(String(format: "%.1f", target.seconds)) s")
        if restartReasons.count > 8 { restartReasons.removeFirst(restartReasons.count - 8) }
        startMesser.aktualisieren(erstesSichtbar: feeder?.snapshot.erstesSichtbar, anlauf: wandler?.statistik.anlauf)
        startMesser.aufsetzen(restartReason ?? "Sprung", ziel: target.seconds)
        restartReason = nil
        taktMarke = nil
        isSeeking = true
        isBuffering = false
        defer { isSeeking = false }
        await stopFeeder()
        let time = SampleBufferFactory.time(target)
        setzeTakt(0, time: time, "aufsetzen")
        leeren()
        // Warten, bis Takt und Leeren durch sind (der Hauptthread bleibt frei); haengt die Ton-Ausgabe, nicht weiter
        // aufsetzen, sondern den Ton-Weg erneuern (Befund 3)
        guard await takt.ausfuehren("aufsetzen", {}) else {
            ruheProtokoll("Takt-Queue haengt beim Aufsetzen (\(takt.stand.laeuft ?? "?"))")
            tonWegErneuern(grund: "Ton-Ausgabe haengt beim Aufsetzen", ziel: target.seconds)
            return
        }
        // Ton spaeter (positiver Versatz): der Ton fuer das Ziel liegt in der Datei um den Versatz frueher. Ab dort lesen;
        // die Bilder bis zum Ziel werden dekodiert, aber nicht gezeigt, der Ton davor verworfen. Sonst fehlte der Ton
        // nach jedem Sprung fuer die Dauer des Versatzes.
        let lesen = max(0, target - max(0, Nanoseconds.from(seconds: audioOffset)))
        let spulenAb = ProcessInfo.processInfo.systemUptime
        // Begleitton: die Tondatei nur lesen, wenn eine ihrer Spuren gewaehlt ist (Netz und Speicher)
        if let b = demuxer as? BegleittonDemuxer { await b.waehleTon(tonAus == nil ? selectedAudioTrack : nil) }
        do {
            _ = try await demuxer.seek(to: lesen, track: videoTrack)
            startMesser.spulen(ProcessInfo.processInfo.systemUptime - spulenAb)
        } catch {
            if !Task.isCancelled { state = .failed("Spulen: \(error)") }
            return
        }
        let video = demuxTracks.first { $0.number == videoTrack }
        let audio = demuxTracks.first { $0.number == selectedAudioTrack }
        subtitles.resetDecoders()
        let subs = demuxTracks.filter {
            $0.kind == .subtitle && (SubtitleText.isText($0.codecID) || (SubtitleText.isBitmap($0.codecID) && $0.number == selectedSubtitleTrack))
        }
        let wandlerAb = ProcessInfo.processInfo.systemUptime
        // Wird der Wandler noch eingerichtet (erste Quelle einer Groesse: der Prozessor uebersetzt sein Modell, am Apple TV
        // 1,44 s), liest der Feeder schon und puffert; der Wandler haengt sich ein, sobald er fertig ist (WandlerZusage)
        var glaetter: BildratenWandler?
        var zusage: (weg: WandlerZusage, vorbereitung: WandlerVorbereitung)?
        switch wandlerFuerWiedergabe() {
        case .normal: break
        case .fertig(let g): glaetter = g
        case .ausstehend(let v): zusage = (WandlerZusage(), v)
        }
        if zusage == nil {
            startMesser.wandler(ProcessInfo.processInfo.systemUptime - wandlerAb,
                                weg: glaetter.map { "glaettung \($0.modus.rawValue)" } ?? "normal")
        }
        if glaetter != nil || zusage != nil { zeilensprungWeg?.invalidate(); zeilensprungWeg = nil }
        // Weiche um den Wandler (Moduswechsel ohne Neustart); ein angefangener Wechsel endet mit dem Spulen, der neue
        // Modus gilt schon (`modusUeberschrieben`)
        weiche?.abbrechen()
        weiche = glaetter.map(neueWeiche)
        let w: (any ZweiterVideoweg)? = zusage?.weg ?? weiche ?? telecineFuerWiedergabe() ?? zeilensprungFuerWiedergabe()
        let f = Feeder(.init(demuxer: demuxer, videoTrack: videoFormat == nil ? nil : video, videoFormat: videoFormat,
                             audioTrack: tonAus == nil ? audio : nil, formats: audioFormats, videoRenderer: videoRenderer,
                             audioRenderer: audioRenderer, start: target, subtitleTracks: subs, subtitles: subtitles, wandler: w,
                             audioOffset: Nanoseconds.from(seconds: audioOffset), timebase: synchronizer.timebase,
                             vorrat: pufferung.vorrat))
        feeder = f
        f.start()
        // Preroll: auf erste Bilder und Ton warten, am Netz auf `vorpuffer` Sekunden (bis 5 s plus Vorpuffer), dann Takt
        let vorpuffer = pufferung.vorpuffer
        var deadline = Date().addingTimeInterval(5 + vorpuffer)
        // Abgebrochen (close): nicht bis zur Frist kreisen, `Task.sleep` kehrt dann sofort zurueck. Waehrend der Wandler
        // eingerichtet wird, gilt die Frist nicht (vorher wartete das Aufsetzen ohne Frist auf ihn); sie beginnt danach
        while !f.isPrerolled(vorpuffer: vorpuffer), Date() < deadline || zusage?.weg.ausstehend == true,
              feeder === f, !Task.isCancelled {
            if let z = zusage, z.weg.ausstehend, let r = z.vorbereitung.ergebnis {
                if let g = wandlerAnnehmen(z.vorbereitung, r) {
                    let x = neueWeiche(g)
                    weiche = x
                    z.weg.setze(x)
                    startMesser.wandler(ProcessInfo.processInfo.systemUptime - wandlerAb, weg: "glaettung \(g.modus.rawValue)",
                                        einrichten: z.vorbereitung.dauer, parallel: true)
                    deadline = Date().addingTimeInterval(5 + vorpuffer)
                    continue
                }
                z.weg.scheitern()
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard feeder === f, !Task.isCancelled else { return }
        if let z = zusage, z.weg.gescheitert {
            // Einrichten gescheitert: ohne Glaettung neu aufsetzen (der Fehler steht in glaettungProblem und gilt fuer
            // diese Datei und diesen Modus, siehe `einrichtungGescheitert`)
            restartReason = "Glaettung nicht eingerichtet"
            await restart(at: target)
            return
        }
        startMesser.vorrat()
        if let failure = f.snapshot.failure, f.snapshot.videoEnqueued == 0 {
            state = .failed(failure)
            return
        }
        setzeTakt(wantsPlay ? playbackRate : 0, time: time, "aufgesetzt")
        state = wantsPlay ? .playing : .paused
        currentTime = target.seconds
    }

    /// Die App hat den Anzeigemodus umgeschaltet (Bildwiederholrate): das Display ist kurz dunkel, Bilder kommen zu spaet.
    /// Das Sicherheitsnetz der Glaettung beginnt einen neuen Anlauf.
    public func anzeigeUmgeschaltet() {
        netz.anlauf("anzeigemodus", jetzt: ProcessInfo.processInfo.systemUptime)
    }

    /// Im Hintergrund eingerichteter Wandler fuer die naechste Wiedergabe (beim Oeffnen, sobald das Format feststeht)
    @ObservationIgnored private var vorbereitet: WandlerVorbereitung?
    /// Nur fuer Tests: richtet den Wandler ein statt des Frame-Prozessors (Attrappe, kuenstliche Dauer je Groesse)
    @ObservationIgnored var wandlerFabrik: (@Sendable (VideoFormat, Glaettung, Bildklasse?) throws -> BildratenWandler)?
    /// Einrichten fuer diese Datei und diesen Modus gescheitert: nicht bei jedem Spulen neu versuchen (das naechste Oeffnen
    /// und ein neuer Wert in `glaettung` heben es auf, wie die Sperre)
    @ObservationIgnored private var einrichtungGescheitert: (modus: Glaettung, format: VideoFormat, fehler: String)?

    private func wandlerVorbereiten(_ vf: VideoFormat, _ modus: Glaettung) {
        vorbereitetVerwerfen()
        if let w = wandler, w.modus == modus,
           CMFormatDescriptionEqual(w.format.formatDescription, otherFormatDescription: vf.formatDescription) { return }
        let arbeit = arbeitsgroesse(modus, vf)
        let fabrik = wandlerFabrik
        vorbereitet = WandlerVorbereitung(modus: modus, format: vf) {
            if let fabrik { return try fabrik(vf, modus, arbeit) }
            return try BildratenWandler(format: vf, modus: modus, arbeitsgroesse: arbeit)
        }
    }

    private func vorbereitetVerwerfen() {
        guard let v = vorbereitet else { return }
        vorbereitet = nil
        v.verwerfen()
    }

    /// Weg der Glaettung fuer ein Aufsetzen: keiner, ein fertiger Wandler oder einer, der noch eingerichtet wird
    private enum WandlerWahl {
        case normal
        case fertig(BildratenWandler)
        case ausstehend(WandlerVorbereitung)
    }

    private func neueWeiche(_ g: BildratenWandler) -> GlaettungsWeiche {
        let x = GlaettungsWeiche(g)
        x.onWechsel = { [weak self] neu in Task { @MainActor in self?.wechselFertig(neu) } }
        return x
    }

    /// Fertig eingerichteten (oder gescheiterten) Wandler uebernehmen; nil, wenn das Einrichten scheiterte
    private func wandlerAnnehmen(_ v: WandlerVorbereitung, _ r: Result<BildratenWandler, Error>) -> BildratenWandler? {
        if vorbereitet === v { vorbereitet = nil }
        switch r {
        case .success(let w):
            w.takt = synchronizer.timebase
            // In Ruhe bleibt sie es auch nach dem Spulen (Wiederanlauf erst nach 2 Minuten ruhig)
            w.ruhe = netz.stand.urteil == "ruht" || glaettungSchonungRuht
            w.vergleichAus = glaettungVergleichAus
            wandler = w
            messlaufNeu()
            glaettungAktiv = v.modus
            glaettungProblem = nil
            // Schon beim Anlegen verborgen oder heiss (etwa Start im Hintergrund): gleich ruhen, nicht erst nach 1 s
            schonungPruefen()
            return w
        case .failure(let error):
            einrichtungGescheitert = (v.modus, v.format, "\(error)")
            glaettungAktiv = .aus
            glaettungProblem = "\(error)"
            zielratePlan = nil
            zielrateAktualisieren()
            return nil
        }
    }

    /// Wandler fuer den gewuenschten Glaettungsmodus: vorhandenen zuruecksetzen, vorbereiteten nehmen oder einrichten
    /// lassen (abseits des Hauptthreads; beim ersten Mal je Groesse dauert das, der Prozessor uebersetzt sein Modell).
    /// Wartet nicht: ein Wandler, der noch eingerichtet wird, kommt als `ausstehend`.
    private func wandlerFuerWiedergabe() -> WandlerWahl {
        var e = entscheidung(videoFormat)
        if let u = modusUeberschrieben, e.modus != .aus, u != e.modus {
            e.grund += "; gewechselt auf \(u.rawValue) ohne Neustart"
            e.modus = u
        }
        if e != glaettungEntscheidung { glaettungEntscheidung = e }
        guard e.modus != .aus, !glaettungGesperrt, !bildImBild, let vf = videoFormat else {
            zielratePlan = nil
            wandler?.invalidate(); wandler = nil
            vorbereitetVerwerfen()
            glaettungAktiv = .aus
            if !glaettungGesperrt { glaettungProblem = bildImBild && e.modus != .aus ? "ruht waehrend Bild-in-Bild" : nil }
            return .normal
        }
        zielratePlan = Self.geplanteZielrate(vf)
        if let w = wandler, w.modus == e.modus, CMFormatDescriptionEqual(w.format.formatDescription, otherFormatDescription: vf.formatDescription) {
            w.reset()
            w.takt = synchronizer.timebase
            // In Ruhe bleibt sie es auch nach dem Spulen (Wiederanlauf erst nach 2 Minuten ruhig)
            w.ruhe = netz.stand.urteil == "ruht" || glaettungSchonungRuht
            w.vergleichAus = glaettungVergleichAus
            zielrateAktualisieren()
            return .fertig(w)
        }
        messungMelden(wandler)
        wandler?.invalidate(); wandler = nil
        let modus = e.modus
        if let g = einrichtungGescheitert, g.modus == modus,
           CMFormatDescriptionEqual(g.format.formatDescription, otherFormatDescription: vf.formatDescription) {
            vorbereitetVerwerfen()
            glaettungAktiv = .aus
            glaettungProblem = g.fehler
            zielratePlan = nil
            zielrateAktualisieren()
            return .normal
        }
        if vorbereitet?.passt(modus, vf) != true { wandlerVorbereiten(vf, modus) }
        guard let v = vorbereitet else { return .normal }
        if let r = v.ergebnis {
            return wandlerAnnehmen(v, r).map { .fertig($0) } ?? .normal
        }
        return .ausstehend(v)
    }

    /// NTSC-MPEG-2 mit 29,97 Bildern/s (DVD ohne Soft-Telecine) laeuft ueber `UmkehrTelecine`: Hard-Telecine wird dort
    /// erkannt und als 24p ausgegeben, Zeilensprung-Video laeuft unveraendert durch. `ENGINE_TELECINE=0` schaltet es ab.
    private func telecineFuerWiedergabe() -> UmkehrTelecine? {
        guard let vf = videoFormat, vf.codecType == kCMVideoCodecType_MPEG2Video, let fps = vf.frameRate,
              abs(fps - 30000.0 / 1001) < 0.01, ProcessInfo.processInfo.environment["ENGINE_TELECINE"] != "0" else {
            telecineWeg?.invalidate(); telecineWeg = nil
            return nil
        }
        if let t = telecineWeg, CMFormatDescriptionEqual(t.format.formatDescription, otherFormatDescription: vf.formatDescription) {
            t.reset()
            return t
        }
        telecineWeg?.invalidate()
        telecineWeg = try? UmkehrTelecine(format: vf)
        return telecineWeg
    }

    /// MPEG-2 mit 25 Bildern/s (PAL-DVD, meist im Zeilensprung kodiert) laeuft ueber `Zeilensprung`: eigene
    /// Dekodierung zu 4:2:0, Film bleibt 25p, echtes 50i wird 50p (docs/offen.md 0s (1)). Ohne diesen Weg zeigte der
    /// Renderer 2vuy-Bilder gewebt und verwarf am Mac mit 120 Hz 5 von 25 Bildern je Sekunde.
    private func zeilensprungFuerWiedergabe() -> Zeilensprung? {
        guard let vf = videoFormat, vf.codecType == kCMVideoCodecType_MPEG2Video, let fps = vf.frameRate, abs(fps - 25) < 0.01,
              let verfahren = zeilensprungVerfahren else {
            zeilensprungWeg?.invalidate(); zeilensprungWeg = nil
            return nil
        }
        if let z = zeilensprungWeg, z.verfahren == verfahren,
           CMFormatDescriptionEqual(z.format.formatDescription, otherFormatDescription: vf.formatDescription) {
            z.reset()
            return z
        }
        zeilensprungWeg?.invalidate()
        zeilensprungWeg = try? Zeilensprung(format: vf, verfahren: verfahren)
        return zeilensprungWeg
    }

    /// Ausgaberate des Deinterlacings (50 im Videomodus, 25 bei Film), solange der Weg laeuft
    public var zeilensprungAusgaberate: Double? { zeilensprungWeg?.statistik.ausgaberate }

    /// Puffern: reicht der gelesene Vorrat nicht mehr, Takt anhalten statt Bilder zu spaet zu zeigen.
    /// Der periodische Zeitbeobachter feuert bei angehaltenem Takt nicht, deshalb eine eigene Schleife.
    private func checkBuffer() {
        guard state == .playing, !isSeeking, let f = feeder else { lastAhead = nil; taktMarke = nil; return }
        let s = f.snapshot
        let now = taktZeit().seconds
        // Haengt ein Aufruf auf der Takt-Queue (Ton-Ausgabe, Befund 3), den Ton-Weg erneuern statt den Waechter
        // dieselbe Blockade wiederholen zu lassen
        if takt.haengt, !tonWegInArbeit {
            taktMarke = nil
            tonWegErneuern(grund: "Ton-Ausgabe haengt (\(takt.stand.laeuft ?? "?"))", ziel: now)
            return
        }
        // Waechter: "playing", nicht am Puffern, Rate > 0, aber der Takt steht (etwa Ton-Ausgabe nach kaputtem Rahmen
        // stehen geblieben): nach 5 s 1 s weiter neu aufsetzen und in der Diagnose zaehlen. Wiederholt er sich innerhalb
        // einer Minute: Glaettung aus und Ton-Weg neu, beim dritten Mal ohne Ton (`HaengerStufe`)
        if let e = ersterIOZyklus {
            if now - e.stelle > 0.05 || isBuffering || taktRate == 0 || !f.hasAudio || tonAus != nil {
                // Takt laeuft (oder es gibt nichts zu pruefen): erster IO-Zyklus da
                if now - e.stelle > 0.05 || !f.hasAudio || tonAus != nil { ersterIOZyklus = nil }
            } else if Date() >= e.frist, !tonWegInArbeit, !tonGeraetPruefungLaeuft {
                ersterIOZyklus = nil
                // Geraet in Ordnung: der Takt steht aus anderem Grund, der Waechter bleibt zustaendig
                tonGeraetPruefen(anlass: "erster_io_zyklus", ziel: now) {}
            }
        }
        if isBuffering || taktRate == 0 || s.endOfStream || tonWegInArbeit || tonGeraetPruefungLaeuft {
            taktMarke = nil
        } else if let m = taktMarke, now - m.stelle < 0.05 {
            if Date().timeIntervalSince(m.zeit) >= Self.haengerSekunden {
                haenger += 1
                taktMarke = nil
                let uptime = ProcessInfo.processInfo.systemUptime
                let stufe = HaengerStufe.fuer(jetzt: uptime, frueher: haengerZeiten)
                haengerZeiten.append(uptime)
                if haengerZeiten.count > 10 { haengerZeiten.removeFirst() }
                haengerMerken(stufe, s, now)
                let ziel = min(now + 1, max(duration - 0.5, 0))
                switch stufe {
                case .neuAufsetzen:
                    restartReason = "Takt stand \(Int(Self.haengerSekunden)) s, 1 s weiter"
                    seek(to: ziel)
                case .glaettungAusTonNeu:
                    // Vorher das Ton-Geraet pruefen: ohne IO-Zyklus gleich neu waehlen (Auftrag Engine 22, Punkt 4)
                    tonGeraetPruefen(anlass: "vor_ton_neu", ziel: ziel) { [weak self] in
                        self?.tonWegErneuern(grund: "Takt stand zweimal in einer Minute", ziel: ziel)
                    }
                case .ohneTon:
                    tonGeraetPruefen(anlass: "vor_ohne_ton", ziel: ziel) { [weak self] in
                        self?.ohneTonWeiter(grund: "Takt stand dreimal in einer Minute", ziel: ziel, problem: .stehtWiederholt)
                    }
                }
                return
            }
        } else {
            taktMarke = (now, Date())
        }
        var ahead = Double.infinity
        if f.hasVideo { ahead = min(ahead, s.lastVideoPTS.seconds - now) }
        if f.hasAudio { ahead = min(ahead, s.lastAudioEnd.seconds - now) }
        lastAhead = ahead.isFinite ? ahead : nil
        // Lesefehler mitten im Film (Netz weg, Datei umgezogen): bis der Vorrat fast leer ist weiterspielen, dann als
        // Fehler melden, nicht als Ende (der Feeder setzt nach dem Fehler auch endOfStream); die App kann dann neu
        // ansetzen (anderer Speicherort, gleiche Stelle), statt zur naechsten Datei zu springen
        if let fehler = s.failure, ahead < Self.stallThreshold {
            setzeRate(0, "lesefehler")
            isBuffering = false
            wantsPlay = false
            state = .failed(fehler)
            return
        }
        if s.endOfStream || s.failure != nil {
            if isBuffering { isBuffering = false; setzeRate(playbackRate, "ende des stroms") }
            return
        }
        // Am Netz schon bei 0,5 s anhalten: der Renderer braucht Vorlauf, sonst spielt er Luecken (Knacken) statt zu warten
        if !isBuffering, ahead < max(Self.stallThreshold, pufferung.anhalten) {
            isBuffering = true
            stalls += 1
            setzeRate(0, "puffern", puffern: true)
        } else if isBuffering, ahead >= max(Self.resumeThreshold, pufferung.weiter)
                    || f.isQueueFull {
            isBuffering = false
            setzeRate(playbackRate, "weiter", puffern: true)
        }
    }

    private func tick(_ t: CMTime) {
        guard !isSeeking, t.isValid else { return }
        currentTime = t.seconds
        if videoRenderer.status == .failed {
            state = .failed("Video: \(videoRenderer.error.map { "\($0)" } ?? "unbekannt")")
            setzeRate(0, "videofehler")
            return
        }
        if audioRenderer.status == .failed {
            // Ton defekt: Video weiterlaufen lassen, Fehler nur melden
            print("[Engine] Audio-Renderer: \(audioRenderer.error.map { "\($0)" } ?? "unbekannt")")
        }
        guard state == .playing, let f = feeder else { return }
        let s = f.snapshot
        let jetzt = ProcessInfo.processInfo.systemUptime
        if jetzt - verlaufZuletzt >= 5 {
            // Energie: Probe fuer den Verlauf (der merkt sie alle 30 s und bei jedem Wechsel), auch ohne Glaettung
            verlaufZuletzt = jetzt
            let strom = GlaettungsStrom.jetzt()
            stromVerlauf.merke(StromProbe(zeit: Date(), akku: strom.akku, amNetz: strom.amNetz, thermik: GlaettungsSchonung.thermikJetzt(),
                                          glatt: wandler != nil && !glaettungRuht && !glaettungGesperrt))
        }
        if f.hasWandler, wandler != nil, !glaettungGesperrt, !rendererAbfrageLaeuft, jetzt - rendererAbfrageZuletzt >= 0.5 {
            // Zaehler des Renderers (verworfene Bilder) fuer das Sicherheitsnetz, asynchron alle 0,5 s
            rendererAbfrageLaeuft = true
            rendererAbfrageZuletzt = jetzt
            Task { [weak self] in
                let m = await self?.rendererFrameMetrics()
                self?.rendererVerworfen = m?.dropped
                self?.rendererAbfrageLaeuft = false
            }
        }
        if f.hasWandler, wandler != nil, jetzt - lastZuletzt >= 1 {
            // Last des Geraets (System, App, Fremdlast, Thermik) fuer Grund und Wiederanlauf, etwa jede Sekunde
            lastZuletzt = jetzt
            let l = lastMesser.messen()
            netz.last(l)
            messlauf.sekunde(lastUrsache: l?.ursache)
            messlaufZustand()
        }
        if !glaettungGesperrt, automatik != nil || wandler != nil, jetzt - stromZuletzt >= 1 {
            // Schonung, etwa jede Sekunde: Anzeige verborgen, Thermik serious/critical, Strom (Stromsparmodus oder Akku
            // unter 20 % ohne Netz auf iPhone/iPad); die Anzeige meldet die App auch sofort (`anzeigeVerborgen`)
            stromZuletzt = jetzt
            schonungPruefen()
        }
        if glaettungSchonungRuht {
            // Ruht zur Schonung: das Sicherheitsnetz bewertet nichts (die Ruhe ist gewollt, kein Rueckfall)
        } else if f.hasWandler, let w = wandler, !glaettungGesperrt, netz.stand.urteil != "ruht",
           w.statistik.ueberfaelligeAufrufe > (ueberfaelligGesehen?.wandler == ObjectIdentifier(w) ? ueberfaelligGesehen!.anzahl : 0) {
            // Befund f657137-2: ein Aufruf brauchte 6,6 s, der Takt stand, Haenger-Schleife. Der Wandler laeuft
            // seit der Grenze im Notlauf mit Quellbildern; hier ruht er (zaehlt als Rueckfall), statt den Takt anzuhalten
            let st = w.statistik
            ueberfaelligGesehen = (ObjectIdentifier(w), st.ueberfaelligeAufrufe)
            netz.ruhen(String(format: "Prozessor-Aufruf ueber %.0f ms", BildratenWandler.aufrufGrenzeS * 1000), jetzt: jetzt,
                       verworfen: rendererVerworfen)
            w.ruhe = true
            glaettungProblem = netz.stand.grund
            if netz.stand.urteil == "abgeschaltet" {
                glaettungGesperrt = true
                wandlerZuletzt = st
            }
            zielrateAktualisieren()
            ruheProtokoll("Aufruf ueberfaellig")
        } else if f.hasWandler, let w = wandler, !glaettungGesperrt, netz.stand.urteil == "ruht" {
            // Ruhe: nach 2 Minuten ohne verworfene Bilder laeuft die Glaettung wieder an, ohne Neustart
            if netz.pruefeRuhe(verworfen: rendererVerworfen, jetzt: jetzt) {
                w.ruhe = false
                zielrateAktualisieren()
                glaettungProblem = nil
                ruheProtokoll("Wiederanlauf")
            }
        } else if f.hasWandler, let w = wandler, !glaettungGesperrt,
           netz.pruefe(.init(ausgegeben: s.videoEnqueued, spaetAlle: s.videoLate, spaetDeutlich: s.videoLateDeutlich,
                             spaetMsSumme: s.videoLateMsSumme, spaetMsMax: s.videoLateMsMax,
                             vorsprungMsSumme: s.videoVorsprungMsSumme, vorsprungMsMin: s.videoVorsprungMsMin,
                             verworfen: rendererVerworfen, uebersprungen: w.statistik.uebersprungeneBilder),
                       jetzt: jetzt) {
            // Geraet kommt nicht nach (nach dem Anlauf, im gleitenden Fenster): Rueckfall auf die Originalrate ohne
            // Neustart (Wandler ruht, Anzeige folgt); nach dem dritten Rueckfall bis zum Ende dieser Wiedergabe
            w.ruhe = true
            glaettungProblem = netz.stand.grund
            if netz.stand.urteil == "abgeschaltet" {
                glaettungGesperrt = true
                wandlerZuletzt = w.statistik
            }
            zielrateAktualisieren()
            ruheProtokoll("Rueckfall")
            // Owner: beim Schub zuerst auf den schnelleren Modus statt auf aus. Bis die Weiche umschaltet, ruht der alte.
            if netz.stand.urteil == "ruht" { _ = herabstufen("Schub", laufendMs: w.statistik.prozessorMsSchaetzung) }
        } else if f.hasWandler, let w = wandler, !glaettungGesperrt, automatik != nil, netz.stand.urteil == "beobachtet",
                  modusUeberschrieben == nil, let fps = videoFormat?.frameRate, fps > 0 {
            // Laufende Messung: liegt die gleitende Prozessorzeit `ueberBudgetS` lang ueber der Reserve, auf einen
            // schnelleren Modus wechseln, bevor ein Schub die Glaettung kippt (Befund 68af257: 35 von 41,7 ms)
            let st = w.statistik
            let budget = 1000 / fps
            if st.prozessorAufrufe > 50, st.prozessorMsSchaetzung > budget * GlaettungsAutomatik.reserveAnteil {
                let seit = ueberBudgetSeit ?? jetzt
                ueberBudgetSeit = seit
                if jetzt - seit >= Self.ueberBudgetS {
                    ueberBudgetSeit = nil
                    _ = herabstufen(String(format: "laufend %.1f ms je Paar, ueber %.0f %% von %.1f ms", st.prozessorMsSchaetzung,
                                           GlaettungsAutomatik.reserveAnteil * 100, budget), laufendMs: st.prozessorMsSchaetzung)
                }
            } else {
                ueberBudgetSeit = nil
            }
        }
        if f.hasWandler, !glaettungGesperrt, let w = wandler, w.statistik.prozessorFehler >= Self.maxProzessorFehler,
           w.statistik.prozessorFehler * 2 > w.statistik.prozessorAufrufe {
            // Prozessor scheitert bei jedem Aufruf (z. B. VM ohne passenden Treiber, -19740): sonst kommen nur noch die
            // durchgereichten Bilder an. Ruhe bis zum Ende (kein Prozessor-Aufruf mehr), ohne Neustart.
            let st = w.statistik
            glaettungGesperrt = true
            glaettungProblem = "Frame-Prozessor scheitert: \(st.prozessorFehler) von \(st.prozessorAufrufe) Aufrufen"
                + (st.letzterFehler.map { " (\($0))" } ?? "") + ", Originalrate"
            netz.abgeschaltet(glaettungProblem ?? "")
            w.ruhe = true
            zielrateAktualisieren()
            wandlerZuletzt = st
            ruheProtokoll("Prozessor scheitert")
        }
        if s.endOfStream, s.failure == nil, s.videoQueued == 0, s.audioQueued == 0 {
            let end = max(s.lastVideoPTS, s.lastAudioEnd).seconds
            if currentTime >= end - 0.05 {
                setzeRate(0, "ende")
                state = .ended
                wantsPlay = false
            }
        }
    }

    private func summary(_ t: MediaTrack, videoError: String?) -> TrackSummary {
        var playable = false
        var detail = ""
        switch t.kind {
        case .video:
            playable = videoError == nil && VideoDecoderSupport.codec(of: t).map(VideoDecoderSupport.isAvailable) == true
            if let v = t.video { detail = "\(v.pixelWidth)×\(v.pixelHeight)" }
            if let fps = t.frameRate { detail += String(format: " %.3f fps", fps) }
            if t.number == videoTrack, let f = videoFormat {
                if let dv = f.dolbyVision { detail += " \(dv.description)" } else if f.isHDR { detail += " HDR" }
            }
            if let videoError { detail += " – \(videoError)" }
        case .audio:
            playable = AudioTrackChoice.isPlayable(t)
            if let a = t.audio { detail = "\(a.channels) Kan. \(Int(a.samplingFrequency)) Hz" }
            if t.playbackCodecID == "A_DTS" { detail += " · DTS-Kern" }
            if let core = t.coreCodecID { detail += " · spielt Kern \(codecName(core))" }
            if t.begleitton { detail += " · Begleitton" }
        case .subtitle:
            playable = SubtitleText.isText(t.codecID) || SubtitleText.isBitmap(t.codecID)
            detail = SubtitleText.isText(t.codecID) ? "Text" : t.codecID == "S_VOBSUB" ? "Bild (VobSub)" : playable ? "Bild (PGS)" : "nicht unterstuetzt"
            if t.isForced { detail += " · erzwungen" }
        case .other:
            break
        }
        if let enc = t.unsupportedEncoding { playable = false; detail += " – \(enc) nicht unterstuetzt" }
        let note = t.kind == .video ? (playable ? nil : AudioTrackChoice.needsConverter) : AudioTrackChoice.note(t)
        var s = TrackSummary(number: t.number, kind: "\(t.kind)", codec: t.kind == .video ? videoCodecName(t) : codecName(t.codecID),
                             language: t.languageBCP47 ?? t.language, name: t.name, isDefault: t.isDefault,
                             isPlayable: playable, detail: detail, note: note)
        s.isLimited = AudioTrackChoice.isLimited(t)
        s.isBegleitton = t.begleitton
        return s
    }

    private func videoCodecName(_ t: MediaTrack) -> String { VideoDecoderSupport.name(t) ?? codecName(t.codecID) }

    private func codecName(_ id: String) -> String {
        switch id {
        case "V_MPEGH/ISO/HEVC": "HEVC"
        case "V_MPEG4/ISO/AVC": "H.264"
        case "V_MPEG2": "MPEG-2"
        case "V_MS/VFW/FOURCC": "VfW"
        case "A_AC3": "AC-3"
        case "A_EAC3": "E-AC-3"
        case "A_DTS": "DTS"
        case "A_TRUEHD": "TrueHD"
        case "A_PCM/INT/LIT", "A_PCM/INT/BIG", "A_PCM/BLURAY": "LPCM"
        case "A_ADTS": "AAC (ADTS)"
        case "A_MPEG/L3": "MP3"
        case "A_MPEG/L2": "MPEG-1 Layer II"
        case "V_VC1": "VC-1"
        case "S_HDMV/PGS": "PGS"
        case "S_HDMV/IG": "Menue (IG)"
        case "S_VOBSUB": "VobSub"
        case "S_TEXT/UTF8": "SRT"
        case let a where a.hasPrefix("A_AAC"): "AAC"
        default: id
        }
    }

    // MARK: - Diagnose

    // MARK: - Zaehlung gezeigter Bilder (HUD)

    /// Zeit der Timebase des Video-Renderers (Synchronizer), in Sekunden
    public var videoTimebaseSeconds: Double {
        let t = CMTimebaseGetTime(videoRenderer.timebase)
        return t.isValid ? t.seconds : 0
    }

    /// Zeit der Timebase des Video-Renderers zur Host-Zeit `host` (Sekunden wie `CACurrentMediaTime`, etwa der
    /// Zeitstempel eines Display-Takts). Unabhaengig davon, wann der Aufruf laeuft: der Display-Link ruft auf dem
    /// Hauptthread verspaetet, die Timebase an seinem Zeitstempel ist trotzdem genau.
    public func videoTimebaseSeconds(host: Double) -> Double? {
        let h = CMTime(seconds: host, preferredTimescale: 1_000_000_000)
        let t = CMSyncConvertTime(h, from: CMClockGetHostTimeClock(), to: videoRenderer.timebase)
        return t.isValid ? t.seconds : nil
    }

    /// PTS sichtbar eingereihter Bilder in (von, bis] der Timebase, aufsteigend (leer ohne Wiedergabe)
    public func videoFramePTS(after von: Double, upTo bis: Double) -> [Double] {
        feeder?.shownFramePTS(after: von, upTo: bis) ?? []
    }

    /// Verschiedene PTS sichtbar eingereihter Bilder in (von, bis] der Timebase (nil ohne Wiedergabe)
    public func dueVideoFrames(after von: Double, upTo bis: Double) -> Int? {
        feeder?.shownFrames(after: von, upTo: bis)
    }

    /// Sichtbar eingereiht seit dem Start dieses Durchlaufs und davon an der Timebase noch nicht faellig
    public func shownVideoFrames(at zeit: Double) -> (enqueued: Int, pending: Int)? {
        feeder.map { let p = $0.pendingShownFrames(after: zeit); return (p.eingereiht, p.ausstehend) }
    }

    /// Zaehler des Video-Renderers (AVVideoPerformanceMetrics, tvOS/iOS 17.4, macOS 14.4): Bilder gesamt (auch
    /// verworfene), verworfen, beschaedigt, mit optimierter Komposition gezeigt, aufgelaufene Verspaetung
    public struct RendererFrameMetrics: Sendable {
        public let total: Int
        public let dropped: Int
        public let corrupted: Int
        public let optimized: Int
        public let accumulatedDelay: Double
    }

    public func rendererFrameMetrics() async -> RendererFrameMetrics? {
        guard #available(macOS 14.4, iOS 17.4, tvOS 17.4, *) else { return nil }
        guard let m = await videoRenderer.videoPerformanceMetrics else { return nil }
        return RendererFrameMetrics(total: m.totalNumberOfFrames, dropped: m.numberOfDroppedFrames,
                                    corrupted: m.numberOfCorruptedFrames,
                                    optimized: m.numberOfFramesDisplayedUsingOptimizedCompositing,
                                    accumulatedDelay: m.totalAccumulatedFrameDelay)
    }

    /// Zuletzt gezeigtes Videobild als CGImage mit seiner Geometrie (Befund Apple TV 13: das Bildschirmfoto zeichnet die
    /// Display-Layer nicht mit; die App setzt das Bild an die berechnete Stelle). nil ohne gezeigtes Bild.
    public func gezeigtesVideobild() -> (bild: CGImage, geometrie: BildGeometrie)? {
        guard let p = gezeigterBildpuffer(), let bild = Self.videobild(aus: p) else { return nil }
        return (bild, p.geometrie)
    }

    /// Zuletzt gezeigtes Videobild als Pixelpuffer (nur greifen, nichts rechnen: fuer den Hauptthread). Das Wandeln in
    /// ein CGImage macht `videobild(aus:)` auf einer beliebigen Warteschlange (Auftrag Engine 47: Bild der Steuerung
    /// ohne Haenger des Hauptthreads).
    public func gezeigterBildpuffer() -> GezeigterBildpuffer? {
        guard let pb = videoRenderer.displayedPixelBuffer() else { return nil }
        return GezeigterBildpuffer(puffer: pb, geometrie: BildGeometrie.aus(gezeigt: pb))
    }

    /// Pixelpuffer in ein CGImage wandeln (VideoToolbox), auf die saubere Apertur beschnitten. Von jedem Thread.
    public nonisolated static func videobild(aus p: GezeigterBildpuffer) -> CGImage? {
        let pb = p.puffer
        var cg: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &cg) == noErr, var bild = cg else { return nil }
        // Nur die saubere Apertur zeigt der Renderer (Ursprung oben links wie beim CGImage)
        let sauber = CVImageBufferGetCleanRect(pb).integral
        if sauber.width > 0, sauber.height > 0, sauber != CGRect(x: 0, y: 0, width: bild.width, height: bild.height),
           let k = bild.cropping(to: sauber) { bild = k }
        return bild
    }

    public func diagnostics() async -> PlaybackDiagnostics {
        var d = PlaybackDiagnostics(state: "\(state)", time: taktZeit().seconds, rate: taktRate, duration: duration)
        d.hls = hls?.beschreibung ?? hlsRueckfall.map { "Rueckfall auf die eigene Engine: \($0)" }
        let ts = takt.stand
        var tk = ["aufrufe": "\(ts.aufrufe)", "ueberfaellig": "\(ts.ueberfaellig)", "dauer_ms_max": "\(ts.dauerMsMax)"]
        if let l = ts.laeuft { tk["laeuft"] = l; tk["laeuft_seit_s"] = ts.laeuftSeitS.map { "\($0)" } }
        if let l = ts.letzterUeberfaellig { tk["letzter_ueberfaellig"] = l }
        d.takt = tk
        if !ersteHaenger.isEmpty { d.ersteHaenger = ersteHaenger }
        d.tonAus = tonAus
        if tonAusTestbetrieb { d.tonAusTestbetrieb = true }
        d.tonWegNeu = tonWegNeu
        d.tonProblem = tonProblem?.rawValue
        if !tonGeraetPruefungen.isEmpty {
            d.tonGeraetPruefungen = tonGeraetPruefungen.map {
                var t = "\($0.anlass): \($0.befund.rawValue)"
                if let g = $0.geraet { t += " (\(g))" }
                if let n = $0.samples { t += String(format: ", %.0f Samples", n) }
                return t + String(format: ", %.0f ms", $0.dauerMs)
            }
        }
        d.glaettungStrom = glaettungStrom
        d.glaettungStromGrund = glaettungStromGrund
        d.glaettungStromRuht = glaettungStromRuht
        d.glaettungSchonung = glaettungSchonung
        d.glaettungSchonungGrund = glaettungSchonung?.grund
        d.glaettungSchonungRuht = glaettungSchonungRuht
        if let s = feeder?.snapshot {
            d.videoEnqueued = s.videoEnqueued; d.videoHidden = s.videoHidden; d.videoLate = s.videoLate
            d.audioBroken = s.audioBroken; d.audioDuplicate = s.audioDuplicate
            d.audioEnqueued = s.audioEnqueued; d.audioDropped = s.audioDropped
            d.videoQueued = s.videoQueued; d.audioQueued = s.audioQueued
            d.endOfStream = s.endOfStream; d.feederFailure = s.failure; d.audioDecoder = s.audioDecoder
            if feeder?.hasVideo == true, s.videoEnqueued + s.videoQueued > 0 { d.videoReadUntil = s.lastVideoPTS.seconds }
            if feeder?.hasAudio == true, s.audioEnqueued + s.audioQueued > 0 { d.audioReadUntil = s.lastAudioEnd.seconds }
            d.audioStart = s.firstAudioPTS?.seconds
            if !s.geometrie.isEmpty { d.bildGeometrie = s.geometrie }
        }
        d.videoRendererStatus = Self.name(videoRenderer.status)
        d.videoRendererError = videoRenderer.error.map { "\($0)" }
        d.audioRendererStatus = Self.name(audioRenderer.status)
        d.audioRendererError = audioRenderer.error.map { "\($0)" }
        d.readyForDisplay = displayLayer.isReadyForDisplay
        if let pb = videoRenderer.displayedPixelBuffer() {
            d.displayedPixelFormat = DecoderProbe.fourCC(CVPixelBufferGetPixelFormatType(pb))
            d.displayedSize = "\(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))"
            // Nur die Anhaengung des gezeigten Bildes belegt, wie die Layer skaliert; ohne sie quadratisch, mit
            // Hinweis, wenn das Format etwas anderes sagt
            var ph = 1.0, pv = 1.0
            if let par = CVBufferCopyAttachment(pb, kCVImageBufferPixelAspectRatioKey, nil) as? NSDictionary,
               let h = (par[kCVImageBufferPixelAspectRatioHorizontalSpacingKey] as? NSNumber)?.doubleValue,
               let v = (par[kCVImageBufferPixelAspectRatioVerticalSpacingKey] as? NSNumber)?.doubleValue, h > 0, v > 0 {
                ph = h; pv = v
            }
            d.displayedAspect = VideoFormat.aspectText(width: Double(CVPixelBufferGetWidth(pb)) * ph / pv,
                                                       height: Double(CVPixelBufferGetHeight(pb)))
            if ph == pv, let f = videoFormat, f.pixelAspect != nil {
                d.displayedAspect! += " (Bild ohne PAR, Format \(f.displayAspectText))"
            }
            d.displayedTransfer = CVBufferCopyAttachment(pb, kCVImageBufferTransferFunctionKey, nil) as? String
            d.displayedDolbyVision = CVBufferCopyAttachment(pb, "DolbyVisionRPUData" as CFString, nil) != nil
            d.displayedPrimaries = CVBufferCopyAttachment(pb, kCVImageBufferColorPrimariesKey, nil) as? String
            d.displayedGeometrie = BildGeometrie.aus(gezeigt: pb)
        }
        d.leser = demuxer == nil ? nil : leserName
        if let f = videoFormat {
            d.pixelAspect = f.pixelAspect.map { "\($0.h):\($0.v)" + (seitenverhaeltnisVomServer ? " (Server)" : "") }
            if d.displayedAspect == nil { d.displayedAspect = f.displayAspectText }
            d.videoFormat = "\(DecoderProbe.fourCC(f.codecType)) \(f.dimensions.width)x\(f.dimensions.height) HDR=\(f.isHDR)"
            if let dv = f.dolbyVision {
                d.videoFormat! += " \(dv.description)"
                if let s = f.sampleRewriter?.statistik {
                    d.videoFormat! += " (RPU \(s.rpuUmgesetzt) umgesetzt, \(s.rpuVerworfen) verworfen, EL \(s.erweiterungVerworfen) verworfen)"
                }
            }
        }
        d.videoProblem = videoProblem
        if let n = selectedAudioTrack, let a = audioFormats.cached(n) {
            d.audioFormat = "\(a.codecName) \(Int(a.sampleRate)) Hz \(a.channels) ch"
        }
        if demuxer != nil {
            d.audioChoice = audioChoice
            d.audioNotPlayable = tracks.filter { $0.kind == "audio" && !$0.isPlayable }
                .map { "#\($0.number) \($0.codec) \($0.language): \($0.note ?? "nicht spielbar")" }
        }
        if let io = await demuxer?.ioStatistics { d.ioReads = io.reads; d.ioBytes = io.bytes }
        d.io = IOMeter.shared.snapshot
        d.ahead = lastAhead
        var ab = AudioBufferStatus(autoFlushes: tonLeerungen, bufferingStops: stalls, pufferung: pufferung.beschreibung)
        if let f = feeder, f.hasAudio {
            let s = f.snapshot, jetzt = taktZeit().seconds
            if s.audioEnqueued + s.audioQueued > 0 {
                ab.seconds = max(0, s.lastAudioEnd.seconds - jetzt)
                ab.rendererSeconds = max(0, s.audioRendererEnd.seconds - jetzt)
            }
            ab.late = tonFrueher.spaet + s.audioLate; ab.underruns = tonFrueher.unterlaeufe + s.audioUnderruns
            ab.lateMaxMs = s.audioLateMaxMs
            ab.retimed = s.audioRetimed; ab.retimeMaxMs = s.audioRetimeMaxMs; ab.discontinuities = s.audioDiscontinuities
        }
        d.audioBuffer = ab
        d.tonRegelung = tonRegelung.stand
        d.buffering = isBuffering
        d.stalls = stalls
        d.restarts = restarts
        d.haenger = haenger
        d.winkel = winkel
        d.winkelAnzahl = winkelAnzahl
        d.winkelFehler = winkelFehler
        #if os(macOS)
        d.tonGeraet = tonGeraet
        d.tonGeraetWechsel = tonGeraetWechsel
        #endif
        d.restartReasons = restartReasons
        d.playbackRate = playbackRate
        d.volume = volume
        d.audioOffset = audioOffset
        d.subtitleOffset = subtitleOffset
        d.subtitleTrack = selectedSubtitleTrack
        d.subtitleText = subtitleText
        d.glaettung = automatik != nil ? "automatisch" : glaettung.rawValue
        d.glaettungWahl = glaettungEntscheidung
        d.glaettungRuht = glaettungRuht
        d.glaettungVergleichAus = wandler == nil ? nil : glaettungVergleichAus
        d.glaettungProtokoll = glaettungProtokoll.isEmpty ? nil : glaettungProtokoll
        d.glaettungAktiv = glaettungAktiv.rawValue
        d.glaettungProblem = glaettungProblem
        d.wandler = wandler?.statistik
        startMesser.aktualisieren(erstesSichtbar: feeder?.snapshot.erstesSichtbar, anlauf: d.wandler?.anlauf)
        d.wiedergabestart = startMesser.alle
        d.vorgewaermt = vorwaermProtokoll.isEmpty ? nil : vorwaermProtokoll
        d.wandlerZuletzt = wandler == nil ? wandlerZuletzt : nil
        d.glaettungNetz = (glaettungEntscheidung?.modus ?? glaettung) != .aus && (wandler != nil || glaettungGesperrt) ? netz.stand : nil
        d.telecine = telecineWeg?.statistik
        d.zeilensprung = zeilensprungWeg?.statistik
        d.subtitles = subtitles.statistics
        if let n = selectedSubtitleTrack, let t = tracks.first(where: { $0.number == n }), t.detail.hasPrefix("Bild") {
            d.subtitleSource = t.isServerImages ? "Server-Bilder" + (subtitleForcedOnly ? " (nur erzwungene)" : "") : "eigener Dekoder"
        }
        if let n = selectedSubtitleTrack, let s = serverSubtitles[n] { d.serverSubtitles = s.statistik }
        if let n = selectedSubtitleTrack, let s = serverTexts[n] {
            d.subtitleSource = "Datei vom Server"
            d.serverSubtitleFile = s.statistik
        }
        if let u = subtitleImage {
            d.subtitleImage = "\(Int(u.frame.minX)),\(Int(u.frame.minY)) \(Int(u.frame.width))×\(Int(u.frame.height)) / \(Int(u.canvas.width))×\(Int(u.canvas.height))"
        }
        if let n = selectedSubtitleTrack, let set = subtitles.pgsDisplaySet(at: Nanoseconds.from(seconds: d.time - subtitleOffset), track: n) {
            d.pgs = String(format: "%.3f ", set.time.seconds) + "\(set.videoWidth)×\(set.videoHeight) \(set.bitmaps.count) Bilder "
                + set.bitmaps.map { "[\($0.x),\($0.y) \($0.width)×\($0.height)\($0.isForced ? " erzwungen" : "")]" }.joined(separator: " ")
        }
        return d
    }

    private static func name(_ s: AVQueuedSampleBufferRenderingStatus) -> String {
        switch s {
        case .unknown: "unknown"
        case .rendering: "rendering"
        case .failed: "failed"
        @unknown default: "?"
        }
    }
}

/// Fuer die Takt-Queue: AVFoundation-Objekte, deren Methoden dort laufen (der Synchronizer und die Renderer sind fuer
/// Aufrufe von beliebigen Threads gedacht, aber nicht als `Sendable` markiert)
struct Unverschickbar<T>: @unchecked Sendable {
    let wert: T
    init(_ w: T) { wert = w }
}

/// Ein gezeigtes Videobild zum Weiterreichen an eine andere Warteschlange. Der Renderer gibt den Puffer nur zum Lesen
/// heraus; niemand schreibt mehr hinein.
public struct GezeigterBildpuffer: @unchecked Sendable {
    public let puffer: CVPixelBuffer
    public let geometrie: BildGeometrie
}

// MARK: - HLS (Auftrag Engine 52, Teil 2)

extension PlaybackEngine {
    /// UHD-Abbild ueber AVPlayer/HLS vom Server. Die eigene Engine ruht; Kapitel, Dauer und Videoformat (fuer den
    /// Anzeigemodus und HDR) liest sie nebenher aus dem Abbild. Scheitert HLS beim Start oder mittendrin, spielt die
    /// eigene Engine das Abbild an derselben Stelle weiter (`hlsRueckfallen`).
    func openHLS(_ z: HLSWeg.Ziel, ab: Double?) {
        winkelOeffnen = nil
        startposition = nil
        messungStarten()
        enqueue { [self] in
            hlsBeenden()
            await stopFeeder()
            messungMelden(wandler)
            weiche?.abbrechen(); weiche = nil
            wandler?.invalidate(); wandler = nil
            vorbereitetVerwerfen()
            telecineWeg?.invalidate(); telecineWeg = nil
            zeilensprungWeg?.invalidate(); zeilensprungWeg = nil
            glaettungAktiv = .aus
            glaettungEntscheidung = nil
            zielratePlan = nil
            zielrateAktualisieren()
            setzeTakt(0, time: .zero, "hls")
            leeren(bildEntfernen: true)
            zuletztGeoeffnet = nil
            demuxer = nil
            subtitles.reset()
            for s in serverSubtitles.values { s.beenden() }
            serverSubtitles = [:]
            for s in serverTexts.values { s.beenden() }
            serverTexts = [:]
            subtitleForcedOnly = false
            subtitleText = nil
            subtitleImage = nil
            selectedSubtitleTrack = nil
            tracks = []
            chapters = []
            videoFormat = nil
            videoTrack = nil
            winkelAnzahl = 1; winkel = 1
            duration = 0
            currentTime = ab ?? 0
            stalls = 0
            stockerBeginn = nil; stockerLetzterMs = nil; stockerMsSumme = 0
            audioOffset = 0
            subtitleOffset = Self.normalizedOffset(z.subtitleOffset)
            hlsRueckfall = nil
            title = z.hls.absoluteString
            state = .loading
            #if os(iOS) || os(tvOS)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setSupportsMultichannelContent(true)
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            do {
                let v = try HLSVermittler(ziel: z.hls, kopf: z.kopf, sitzung: z.sitzung)
                try await v.starten()
                let h = HLSWeg(z, vermittler: v)
                hls = h
                hlsSpieler = h.spieler
                h.spieler.volume = volume
                Task { [weak self] in await self?.hlsInfo(h) }
                try await h.bereit()
                guard hls === h, !Task.isCancelled else { return }
                if let ab, ab > 0 {
                    _ = await h.spieler.seek(to: CMTime(seconds: ab, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
                await h.untertitelAus()
                tracks = await h.tonSpuren() + tracks
                selectedAudioTrack = h.gewaehlterTon() ?? tracks.first { $0.kind == "audio" }?.number
                audioChoice = "HLS (Auswahl des Servers)"
                let d = h.item.duration.seconds
                if duration == 0, d.isFinite, d > 0 { duration = d }
                hlsBeobachten(h)
                wantsPlay = false
                state = .ready
                startMesser.bereit()
                print("[Engine] HLS bereit: \(h.beschreibung)")
            } catch {
                if Task.isCancelled { return }
                hlsRueckfallen("\(error)", ab: ab)
            }
        }
    }

    /// Kapitel, Dauer und Videoformat aus dem Abbild (eigener Demuxer, nur Kopf, Playlist und Probe)
    private func hlsInfo(_ h: HLSWeg) async {
        let z = h.ziel
        guard let d = try? await MediaOpener.open(url: z.rueckfall, headers: z.kopf, session: z.sitzung, playlist: z.playlist),
              hls === h else { return }
        h.info = d
        chapters = await d.chapters
        if let s = await d.info.duration?.seconds, s > 0 { duration = s }
        if let video = await d.tracks.first(where: { $0.kind == .video && $0.isEnabled }), var f = try? VideoFormatFactory.make(for: video) {
            if let a = z.anzeige, let g = f.mitAnzeige(breite: a.breite, hoehe: a.hoehe) { f = g }
            videoFormat = f
            videoTrack = video.number
        }
    }

    private func hlsBeobachten(_ h: HLSWeg) {
        h.zeitBeobachter = h.spieler.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.hlsTakt(t) }
        }
        let nc = NotificationCenter.default
        h.endeBeobachter = [
            nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: h.item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.hls === h else { return }
                    self.wantsPlay = false
                    self.isBuffering = false
                    self.state = .ended
                }
            },
            nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: h.item, queue: .main) { [weak self] n in
                let f = (n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error).map { "\($0)" } ?? "unbekannt"
                MainActor.assumeIsolated {
                    guard let self, self.hls === h else { return }
                    self.hlsRueckfallen("HLS brach ab: \(f)", ab: self.currentTime)
                }
            },
        ]
    }

    private func hlsTakt(_ t: CMTime) {
        guard let h = hls else { return }
        if h.item.status == .failed {
            hlsRueckfallen("HLS: \(h.item.error.map { "\($0)" } ?? "Item gescheitert")", ab: currentTime)
            return
        }
        if !isSeeking, t.isValid, t.seconds.isFinite { currentTime = t.seconds }
        updateSubtitle(t)
        // Stocker: das System wartet auf Daten, obwohl gespielt werden soll
        let wartet = state == .playing && h.spieler.timeControlStatus == .waitingToPlayAtSpecifiedRate
            && h.spieler.reasonForWaitingToPlay == .toMinimizeStalls
        if wartet != isBuffering {
            isBuffering = wartet
            if wartet { stalls += 1 }
        }
    }

    func hlsSpielen() {
        guard let h = hls else { return }
        wantsPlay = true
        if state == .ended { hlsSpulen(0) }
        h.spieler.rate = playbackRate
        state = .playing
    }

    func hlsPause() {
        guard let h = hls else { return }
        wantsPlay = false
        isBuffering = false
        h.spieler.pause()
        if state == .playing { state = .paused }
    }

    func hlsSpulen(_ sekunden: Double) {
        guard let h = hls else { return }
        let ziel = max(0, duration > 0 ? min(sekunden, duration) : sekunden)
        currentTime = ziel
        if state == .ended { state = .paused }
        isSeeking = true
        h.spieler.seek(to: CMTime(seconds: ziel, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.hls === h else { return }
                self.isSeeking = false
                self.updateSubtitle(h.spieler.currentTime())
            }
        }
    }

    func hlsBeenden() {
        guard let h = hls else { return }
        h.beenden()
        hls = nil
        hlsSpieler = nil
        isBuffering = false
        isSeeking = false
    }

    /// HLS gescheitert: dasselbe Abbild mit der eigenen Engine, an derselben Stelle
    private func hlsRueckfallen(_ grund: String, ab: Double?) {
        guard let z = hls?.ziel else { return }
        print("[Engine] HLS-Rueckfall auf die eigene Engine: \(grund)")
        WiedergabeMesswerte.log.notice("hls_rueckfall grund=\(grund, privacy: .public)")
        let spielen = wantsPlay
        hlsBeenden()
        hlsRueckfall = grund
        open(url: z.rueckfall, headers: z.kopf, session: z.sitzung, playlist: z.playlist, audioOffset: z.audioOffset,
             subtitleOffset: z.subtitleOffset, anzeige: z.anzeige, ab: ab, begleitton: z.begleitton)
        if spielen {
            enqueue { [self] in if state == .ready || state == .paused { play() } }
        }
    }
}
