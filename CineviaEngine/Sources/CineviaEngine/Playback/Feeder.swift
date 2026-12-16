import AVFoundation
import CoreMedia
import Foundation

/// Fuettert Video- und Audio-Renderer ab einem Startpunkt. Fuer jedes Spulen entsteht ein neuer Feeder;
/// so koennen verspaetete Pakete eines alten Durchlaufs nie in die Renderer gelangen.
///
/// Ablauf: eine Task liest Pakete aus dem Demuxer, baut CMSampleBuffer und legt sie in zwei Warteschlangen.
/// Die Renderer holen auf `queue` ab, sobald sie bereit sind (`requestMediaDataWhenReady`); nach jedem
/// neuen Paket wird zusaetzlich angestossen, damit eine leer gelaufene Warteschlange nicht haengen bleibt.
final class Feeder: @unchecked Sendable {
    struct Config: @unchecked Sendable {
        var demuxer: any MediaDemuxer
        var videoTrack: MediaTrack?
        var videoFormat: VideoFormat?
        var audioTrack: MediaTrack?
        var formats: AudioFormatCache
        var videoRenderer: AVSampleBufferVideoRenderer
        var audioRenderer: AVSampleBufferAudioRenderer
        /// Zielzeit: Videobilder davor werden dekodiert, aber nicht gezeigt; Audio davor verworfen.
        var start: Nanoseconds
        /// Untertitelspuren, deren Pakete gesammelt werden (Text immer alle, PGS nur die gewaehlte)
        var subtitleTracks: [MediaTrack] = []
        var subtitles: SubtitleStore?
        /// Zweiter Videoweg (Spike 7): komprimierte Bilder gehen in den Wandler, dessen unkomprimierte Ausgabe in den Renderer
        var wandler: (any ZweiterVideoweg)?
        /// Tonversatz: wird auf die Zeitstempel jedes Tonpakets addiert (positiv = Ton spaeter). Kein Resampling.
        var audioOffset: Nanoseconds = 0
        /// Takt des Synchronizers: verspaetete Tonpakete erkennen (Renderer lief leer)
        var timebase: CMTimebase?
        /// Vorrat vor den Renderern in Sekunden (Ton nach Zeit, Bild nach Zeit bei angenommenen 60 Bildern/s); Netz
        /// und Last brauchen mehr als eine lokale Datei (`PlaybackEngine.Pufferung`)
        var vorrat: Double = 2
    }

    /// Obergrenzen der Warteschlangen vor den Renderern
    static let maxVideoQueued = 48
    /// Ton nach Zeit begrenzt: Blu-ray-LPCM kommt in 5-ms-Paketen, 192 Pakete waeren nur 1 s Vorrat
    static let maxAudioQueuedTime: Nanoseconds = 2_000_000_000
    static let maxAudioQueued = 4096

    private let config: Config
    /// Grenzen dieses Durchlaufs: mit Versatz liegen Ton und Bild in der Datei bis zu 5 s auseinander. Ton spaeter heisst
    /// mehr Ton im Vorrat (er kommt frueher aus der Datei), Ton frueher mehr Bilder (Annahme hoechstens 60 Bilder/s).
    private let maxVideoQueued: Int
    private let maxAudioQueuedTime: Nanoseconds
    private let queue = DispatchQueue(label: "engine.feeder", qos: .userInteractive)
    private let lock = NSLock()
    private var videoQueue: [CMSampleBuffer] = []
    private var audioQueue: [CMSampleBuffer] = []
    /// nur im Lese-Task benutzt
    private var audioDecoder: (any AudioPacketDecoder)?
    private(set) var audioDecoderStatus: String?
    private var endOfStream = false
    private var stopped = false
    private var wandlerFinished = false
    /// Der zweite Weg wartete beim Anlauf auf sein Einrichten (siehe `isPrerolled`)
    private var wegHatGewartet = false
    private var task: Task<Void, Never>?

    // Zaehler fuer Diagnose und Preroll (unter lock)
    private(set) var videoEnqueued = 0
    /// Geometrie je Bildart (unter lock; `noteShown`)
    private var geometrie: [String: BildGeometrie] = [:]
    private(set) var audioEnqueued = 0
    private(set) var videoHidden = 0
    /// Ausgabebilder des Wandlers, die erst nach ihrer PTS beim Renderer ankamen (werden spaet oder gar nicht gezeigt)
    private(set) var videoLate = 0
    /// Wie weit (Befund 20c9adf: "90 von 90 zu spaet", aber nichts verworfen): Ausgabebilder des Wandlers, die mehr als
    /// eine eigene Bilddauer nach ihrer PTS ankamen (deutlich zu spaet, `videoLate` zaehlt jedes), Summe und Hoechstwert
    /// der Verspaetung, Summe und kleinster Vorsprung der puenktlichen (ms, gegen den Takt des Renderers)
    private(set) var videoLateDeutlich = 0
    private(set) var videoLateMsSumme = 0.0
    private(set) var videoLateMsMax = 0.0
    private(set) var videoVorsprungMsSumme = 0.0
    private(set) var videoVorsprungMsMin = Double.infinity
    private(set) var audioDropped = 0
    /// Tonpakete, die erst nach ihrer Zeit beim Renderer ankamen (er spielte bis dahin Stille), und wie oft das
    /// nach puenktlichen Paketen anfing (Unterlaeufe); laengste Verspaetung in ms
    private(set) var audioLate = 0
    private(set) var audioUnderruns = 0
    private(set) var audioLateMaxMs = 0.0
    private var audioWasLate = false
    /// Ende des zuletzt an den Renderer gegebenen Tonpakets (Vorrat im Renderer)
    private(set) var audioRendererEnd: Nanoseconds = 0
    /// nur im Lese-Task: Ton-Zeitstempel aus der Rahmenzaehlung fortschreiben (`TonAnschluss`); Zaehler unter lock
    private var anschluss = TonAnschluss()
    private(set) var audioRetimed = 0
    private(set) var audioDiscontinuities = 0
    private(set) var audioRetimeMaxMs = 0.0
    /// ENGINE_TONPRUEFUNG=0 schaltet die Pruefung der AC-3-Rahmen ab (zum Nachstellen der Schleifenbremse)
    static let tonPruefung = ProcessInfo.processInfo.environment["ENGINE_TONPRUEFUNG"] != "0"
    /// Verworfene Tonrahmen: kaputt (AC-3 abgeschnitten, ohne Sync) bzw. Zeitstempel nicht nach dem vorigen (doppelt)
    private(set) var audioBroken = 0
    private(set) var audioDuplicate = 0
    /// nur im Lese-Task: Start des zuletzt angenommenen Tonpakets
    private var lastAudioStart: Nanoseconds?
    private(set) var lastVideoPTS: Nanoseconds = 0
    private(set) var lastAudioEnd: Nanoseconds = 0
    /// Erstes Tonpaket dieses Durchlaufs (mit Versatz): nach einem Sprung soll es am Ziel liegen, nicht dahinter
    private(set) var firstAudioPTS: Nanoseconds?
    private(set) var failure: String?
    /// PTS (Sekunden) der zuletzt sichtbar eingereihten Bilder, fuer die Zaehlung faelliger Bilder an der Timebase
    private var shownPTS: [Double] = []
    private var erstesSichtbar: (uptime: Double, pts: Double)?
    /// Sichtbar eingereihte Bilder seit dem Start dieses Durchlaufs
    private(set) var shownCount = 0

    init(_ config: Config) {
        self.config = config
        let vor = max(0, -config.audioOffset), nach = max(0, config.audioOffset)
        // Bilder: 48 reichten fuer 2 s bei 24 Bildern/s; mehr Vorrat heisst mehr Bilder (Annahme hoechstens 60/s,
        // bei 24/s sind 6 s Vorrat 288 Bilder = 12 s, begrenzt durch den Ton)
        let extra = max(0, config.vorrat - 2)
        maxVideoQueued = Self.maxVideoQueued + Int(((vor.seconds + extra) * 60).rounded(.up))
        maxAudioQueuedTime = Nanoseconds.from(seconds: max(2, config.vorrat)) + nach
    }

    var hasVideo: Bool { config.videoTrack != nil && config.videoFormat != nil }
    var hasWandler: Bool { config.wandler != nil }
    var hasAudio: Bool { config.audioTrack != nil }

    func start() {
        let video = config.videoRenderer
        let audio = config.audioRenderer
        if hasVideo {
            let q = queue
            config.wandler?.onOutput = { [weak self] in
                guard let self else { return }
                q.async { self.drain() }
            }
            video.requestMediaDataWhenReady(on: queue) { [weak self] in self?.drain() }
        }
        if hasAudio {
            audio.requestMediaDataWhenReady(on: queue) { [weak self] in self?.drain() }
        }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.demuxLoop()
        }
    }

    /// Beendet Lesen und Abholen. Danach greift dieser Feeder die Renderer nicht mehr an.
    func stop() async {
        lock.withLock { stopped = true }
        task?.cancel()
        _ = await task?.value
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async {
                self.config.wandler?.onOutput = nil
                if self.hasVideo { self.config.videoRenderer.stopRequestingMediaData() }
                if self.hasAudio { self.config.audioRenderer.stopRequestingMediaData() }
                self.lock.withLock {
                    self.videoQueue.removeAll()
                    self.audioQueue.removeAll()
                }
                c.resume()
            }
        }
    }

    struct Snapshot: Sendable {
        var videoEnqueued, audioEnqueued, videoQueued, audioQueued, videoHidden, audioDropped: Int
        var audioBroken = 0, audioDuplicate = 0
        var audioLate = 0, audioUnderruns = 0, audioLateMaxMs = 0.0
        var audioRendererEnd: Nanoseconds = 0
        var audioRetimed = 0, audioDiscontinuities = 0, audioRetimeMaxMs = 0.0
        var videoLate = 0
        var videoLateDeutlich = 0, videoLateMsSumme = 0.0, videoLateMsMax = 0.0
        var videoVorsprungMsSumme = 0.0, videoVorsprungMsMin: Double?
        var endOfStream: Bool
        var lastVideoPTS: Nanoseconds
        var lastAudioEnd: Nanoseconds
        var firstAudioPTS: Nanoseconds?
        var failure: String?
        var audioDecoder: String?
        /// Erstes sichtbar eingereihtes Bild (Startmessung): Systemzeit (`systemUptime`) und PTS in Sekunden
        var erstesSichtbar: (uptime: Double, pts: Double)?
        /// Geometrie je Bildart der eingereihten Bilder (Befund Apple TV 13, Balken links)
        var geometrie: [BildGeometrie] = []
    }

    /// Unter lock aufrufen
    private var audioFull: Bool {
        guard let first = audioQueue.first else { return false }
        if audioQueue.count >= Self.maxAudioQueued { return true }
        let start = CMSampleBufferGetPresentationTimeStamp(first)
        guard start.isValid else { return audioQueue.count >= 192 }
        return lastAudioEnd - Nanoseconds.from(seconds: start.seconds) >= maxAudioQueuedTime
    }

    /// Unter lock: PTS eines eingereihten Bildes merken, wenn es gezeigt werden soll (nicht DoNotDisplay)
    private func noteShown(_ sb: CMSampleBuffer) {
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           a.first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true { return }
        let t = sb.presentationTimeStamp
        guard t.isValid else { return }
        if erstesSichtbar == nil { erstesSichtbar = (ProcessInfo.processInfo.systemUptime, t.seconds) }
        if let g = BildGeometrie.aus(sb) { BildGeometrie.zaehle(g, in: &geometrie) }
        shownPTS.append(t.seconds)
        shownCount += 1
        if shownPTS.count > 720 { shownPTS.removeFirst(shownPTS.count - 600) }
    }

    /// Verschiedene PTS sichtbar eingereihter Bilder in (von, bis]: so viele Bilder waren an der Timebase faellig
    func shownFrames(after von: Double, upTo bis: Double) -> Int {
        lock.withLock { Set(shownPTS.filter { $0 > von && $0 <= bis }).count }
    }

    /// PTS sichtbar eingereihter Bilder in (von, bis], aufsteigend und ohne Doppelte (Soll-Kadenz des HUD)
    func shownFramePTS(after von: Double, upTo bis: Double) -> [Double] {
        lock.withLock { Array(Set(shownPTS.filter { $0 > von && $0 <= bis })).sorted() }
    }

    /// Sichtbar eingereihte Bilder, die an der Timebase `zeit` noch nicht faellig sind (liegen noch im Renderer)
    func pendingShownFrames(after zeit: Double) -> (eingereiht: Int, ausstehend: Int) {
        lock.withLock { (shownCount, shownPTS.filter { $0 > zeit }.count) }
    }

    /// Warteschlange vor einem Renderer voll (Puffern kann dann nicht mehr Vorsprung erwarten)
    var isQueueFull: Bool { lock.withLock { videoQueue.count >= maxVideoQueued || audioFull } }

    var snapshot: Snapshot {
        lock.withLock {
            Snapshot(videoEnqueued: videoEnqueued, audioEnqueued: audioEnqueued, videoQueued: videoQueue.count,
                     audioQueued: audioQueue.count, videoHidden: videoHidden, audioDropped: audioDropped,
                     audioBroken: audioBroken, audioDuplicate: audioDuplicate, audioLate: audioLate,
                     audioUnderruns: audioUnderruns, audioLateMaxMs: audioLateMaxMs, audioRendererEnd: audioRendererEnd,
                     audioRetimed: audioRetimed, audioDiscontinuities: audioDiscontinuities, audioRetimeMaxMs: audioRetimeMaxMs,
                     videoLate: videoLate,
                     videoLateDeutlich: videoLateDeutlich, videoLateMsSumme: videoLateMsSumme, videoLateMsMax: videoLateMsMax,
                     videoVorsprungMsSumme: videoVorsprungMsSumme,
                     videoVorsprungMsMin: videoVorsprungMsMin.isFinite ? videoVorsprungMsMin : nil,
                     endOfStream: endOfStream, lastVideoPTS: lastVideoPTS, lastAudioEnd: lastAudioEnd,
                     firstAudioPTS: firstAudioPTS, failure: failure,
                     audioDecoder: audioDecoderStatus, erstesSichtbar: erstesSichtbar,
                     geometrie: geometrie.values.sorted { $0.art < $1.art })
        }
    }

    /// Genug Daten fuer einen sauberen Start: erstes sichtbares Bild und etwas Ton, oder Ende/Fehler.
    /// `vorpuffer` > 0: dazu so viele Sekunden Bild und Ton hinter dem Start gelesen (oder die Warteschlangen voll).
    func isPrerolled(vorpuffer: Double = 0) -> Bool {
        lock.withLock {
            if endOfStream || failure != nil { return true }
            // Wandler wird noch eingerichtet (WandlerZusage): weiter lesen, aber nicht anlaufen. Danach zaehlt eine volle
            // Warteschlange nicht mehr als Vorrat, bis der Wandler 4 Bilder ausgegeben hat (sie fuellte sich beim Warten)
            if config.wandler?.wartetAufEinrichtung == true { wegHatGewartet = true; return false }
            // Mit Wandler zaehlt videoEnqueued nur sichtbare Ausgabebilder (versteckte werden dort verschluckt)
            let visibleVideo = config.wandler != nil ? videoEnqueued : videoEnqueued - videoHidden
            let videoFull = videoQueue.count >= maxVideoQueued && !wegHatGewartet
            let videoOK = !hasVideo || visibleVideo >= 4 || videoFull
            let audioOK = !hasAudio || audioEnqueued >= 16 || audioFull
            guard videoOK && audioOK else { return false }
            guard vorpuffer > 0 else { return true }
            if videoFull || audioFull { return true }
            let ziel = config.start.seconds + vorpuffer
            return (!hasVideo || lastVideoPTS.seconds >= ziel) && (!hasAudio || lastAudioEnd.seconds >= ziel)
        }
    }

    // MARK: - Lesen

    private func demuxLoop() async {
        let c = config
        let videoNumber = hasVideo ? c.videoTrack?.number : nil
        let audioNumber = c.audioTrack?.number
        let subtitleTracks = Dictionary(c.subtitleTracks.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
        let zaehler = WiedergabeZaehler.geteilt
        do {
            while !Task.isCancelled {
                let full = lock.withLock { videoQueue.count >= maxVideoQueued || audioFull }
                if full {
                    let s0 = DispatchTime.now().uptimeNanoseconds
                    try await Task.sleep(for: .milliseconds(10))
                    zaehler.voll(DispatchTime.now().uptimeNanoseconds - s0)
                    continue
                }
                // Messwerte: Zeit im Demuxer, davon Warten aufs Netz, Nutzdaten, danach das Aufbereiten (WiedergabeZaehler)
                let t0 = DispatchTime.now().uptimeNanoseconds, w0 = zaehler.leseWarteNsJetzt
                guard let p = try await c.demuxer.nextPacket() else { break }
                let t1 = DispatchTime.now().uptimeNanoseconds, w1 = zaehler.leseWarteNsJetzt
                defer {
                    zaehler.demux(ns: t1 - t0, warteNs: w1 >= w0 ? w1 - w0 : 0, bytes: p.frames.reduce(0) { $0 + $1.count },
                                  aufbereitenNs: DispatchTime.now().uptimeNanoseconds - t1)
                }
                if p.track == videoNumber, let vf = c.videoFormat {
                    let hide = p.timestamp < c.start
                    var p = p
                    if let rw = vf.sampleRewriter { p.frames = p.frames.map(rw.rewrite) }
                    let sb = try SampleBufferFactory.video(p, format: vf.formatDescription,
                                                           frameDuration: c.videoTrack?.defaultDuration, doNotDisplay: hide)
                    lock.withLock {
                        videoQueue.append(sb)
                        if hide { videoHidden += 1 }
                        lastVideoPTS = max(lastVideoPTS, p.timestamp)
                    }
                } else if p.track == audioNumber, let track = c.audioTrack {
                    // Versatz ueber die Zeitstempel: das Paket erklingt um audioOffset verschoben
                    var p = p
                    p.timestamp += c.audioOffset
                    let end = p.timestamp + (p.duration ?? 0)
                    if end <= c.start {
                        lock.withLock { audioDropped += 1 }
                        continue
                    }
                    // Kaputte Fuge (Umwandler-Abschnitte): abgeschnittener AC-3-Rahmen, Rest ohne Sync, danach derselbe
                    // Zeitstempel noch einmal. Solche Rahmen verwerfen; die Luecke ueberbrueckt die Ton-Ausgabe mit Stille.
                    if Self.tonPruefung, track.playbackCodecID == "A_AC3" || track.playbackCodecID == "A_EAC3",
                       !p.frames.allSatisfy(AC3Header.isComplete) {
                        lock.withLock { audioBroken += 1 }
                        continue
                    }
                    if let last = lastAudioStart, p.timestamp <= last {
                        lock.withLock { audioDuplicate += 1 }
                        continue
                    }
                    lastAudioStart = p.timestamp
                    let format = try c.formats.format(for: track, firstFrame: p.frames.first)
                    var packet = p
                    if let make = format.makeDecoder {
                        // Software-Decoder (DTS-Kern): Paket -> LPCM; leere Ergebnisse (nur Erweiterung) ueberspringen
                        if audioDecoder == nil { audioDecoder = make() }
                        let pcm = audioDecoder!.decode(p.frames)
                        let status = audioDecoder!.status
                        lock.withLock { audioDecoderStatus = status }
                        if pcm.isEmpty { continue }
                        packet.frames = [pcm]
                    }
                    // Anschluss an das genaue Ende des vorigen Puffers, wenn der Container nur gerundet hat
                    let pts = anschluss.pts(fuer: SampleBufferFactory.time(p.timestamp))
                    let sb = try SampleBufferFactory.audio(packet, format: format, pts: pts)
                    anschluss.gebaut(sb)
                    let a = anschluss
                    lock.withLock {
                        audioRetimed = a.angeglichen; audioDiscontinuities = a.spruenge; audioRetimeMaxMs = a.groessteKorrekturMs
                    }
                    lock.withLock {
                        audioQueue.append(sb)
                        if firstAudioPTS == nil { firstAudioPTS = p.timestamp }
                        lastAudioEnd = max(lastAudioEnd, end)
                    }
                } else {
                    if let t = subtitleTracks[p.track] { c.subtitles?.add(p, track: t) }
                    continue
                }
                queue.async { [weak self] in self?.drain() }
            }
        } catch is CancellationError {
        } catch {
            lock.withLock { failure = "\(error)" }
        }
        lock.withLock { endOfStream = true }
        queue.async { [weak self] in self?.drain() }
    }

    // MARK: - Abholen (auf `queue`)

    /// Vorlauf der Ausgabe des zweiten Videowegs beim Renderer (Sekunden); `GLAETTUNG_VORLAUF_MS`, 0 = ohne Grenze.
    /// 400 ms: ueber den 320-377 ms, mit denen 68af257 14 Minuten ohne verworfenes Bild lief; die Grenze verhindert nur
    /// ein Wachsen ohne Ende. 200 ms (206b016) sparte keinen Speicher und liess Spitzen des Prozessors durchschlagen.
    static let wandlerVorlaufS: Double = (ProcessInfo.processInfo.environment["GLAETTUNG_VORLAUF_MS"].flatMap(Double.init) ?? 400) / 1000
    private var abholenGeplant = false
    /// Auf `queue`: Bild-Warteschlange war beim letzten Abholen leer, obwohl der Renderer mehr wollte (Messwerte)
    private var bildLeer = false

    /// Auf `queue`: drain nach `s` Sekunden (Vorlaufgrenze), hoechstens einmal geplant
    private func spaeterAbholen(_ s: Double) {
        guard !abholenGeplant else { return }
        abholenGeplant = true
        queue.asyncAfter(deadline: .now() + max(0.005, min(s, 0.1))) { [weak self] in
            self?.abholenGeplant = false
            self?.drain()
        }
    }

    private func drain() {
        let c = config
        if lock.withLock({ stopped }) { return }
        if hasVideo {
            if let w = c.wandler {
                // Fertige Ausgabebilder in den Renderer, dann komprimierte nachschieben, solange der Wandler Platz hat
                // Vorlaufgrenze (Befund des Owners: 370 ms Vorsprung, 20 RGhA-Bilder im Renderer, 1,2 GB): laeuft der Takt,
                // bekommt der Renderer nur Bilder bis `wandlerVorlaufS` vor dem Takt; der Rest wartet im Wandler.
                while c.videoRenderer.isReadyForMoreMediaData {
                    // Vorlauf je Wandler (Speicherrahmen nach Bildgroesse, Auftrag Engine 33: 4K knapper)
                    let vorlaufS = w.vorlaufS
                    if vorlaufS > 0, CMTimebaseGetRate(c.videoRenderer.timebase) > 0, let pts = w.naechstePTS {
                        let vor = CMTimeSubtract(pts, CMTimebaseGetTime(c.videoRenderer.timebase)).seconds
                        if vor > vorlaufS {
                            spaeterAbholen(vor - vorlaufS)
                            break
                        }
                    }
                    guard let sb = w.dequeue() else { break }
                    // Abstand der PTS zum Takt des Renderers (der Renderer haengt am Synchronizer): positiv = Vorsprung
                    let laeuft = CMTimebaseGetRate(c.videoRenderer.timebase) > 0
                    let abstandMs = CMTimeSubtract(sb.presentationTimeStamp, CMTimebaseGetTime(c.videoRenderer.timebase)).seconds * 1000
                    let dauerMs = sb.duration.isValid && sb.duration.seconds > 0 ? sb.duration.seconds * 1000 : 1000 / 60
                    c.videoRenderer.enqueue(sb)
                    lock.withLock {
                        videoEnqueued += 1
                        if laeuft, abstandMs.isFinite {
                            if abstandMs < 0 {
                                videoLate += 1
                                videoLateMsSumme -= abstandMs
                                videoLateMsMax = max(videoLateMsMax, -abstandMs)
                                if -abstandMs > dauerMs { videoLateDeutlich += 1 }
                            } else {
                                videoVorsprungMsSumme += abstandMs
                                videoVorsprungMsMin = min(videoVorsprungMsMin, abstandMs)
                            }
                        }
                        noteShown(sb)
                    }
                }
                while w.isReadyForMoreMediaData, let sb = pop(video: true) { w.submit(sb) }
                let finish = lock.withLock { () -> Bool in
                    guard endOfStream, videoQueue.isEmpty, !wandlerFinished else { return false }
                    wandlerFinished = true
                    return true
                }
                if finish { w.finish() }
            } else {
                while c.videoRenderer.isReadyForMoreMediaData, let sb = pop(video: true) {
                    c.videoRenderer.enqueue(sb)
                    lock.withLock { videoEnqueued += 1; noteShown(sb) }
                }
                // Renderer will mehr, die Warteschlange ist leer, der Takt laeuft: der Feeder kommt nicht nach (Messwerte;
                // gezaehlt wird jedes Leerlaufen, nicht jeder Aufruf)
                let leer = c.videoRenderer.isReadyForMoreMediaData && !lock.withLock({ endOfStream })
                    && CMTimebaseGetRate(c.videoRenderer.timebase) > 0
                if leer, !bildLeer { WiedergabeZaehler.geteilt.hunger() }
                bildLeer = leer
            }
        }
        if hasAudio {
            while c.audioRenderer.isReadyForMoreMediaData, let sb = pop(video: false) {
                // Kommt ein Paket erst nach seiner Zeit an, hat der Renderer bis dahin nichts gespielt (Unterlauf)
                var spaetMs: Double?
                if let tb = c.timebase, CMTimebaseGetRate(tb) > 0 {
                    let jetzt = CMTimebaseGetTime(tb).seconds, pts = sb.presentationTimeStamp.seconds
                    if pts.isFinite, jetzt.isFinite, pts < jetzt - 0.005 { spaetMs = (jetzt - pts) * 1000 }
                }
                let ende = sb.presentationTimeStamp + sb.duration
                c.audioRenderer.enqueue(sb)
                lock.withLock {
                    audioEnqueued += 1
                    if ende.isValid { audioRendererEnd = max(audioRendererEnd, Nanoseconds.from(seconds: ende.seconds)) }
                    if let ms = spaetMs {
                        audioLate += 1
                        audioLateMaxMs = max(audioLateMaxMs, ms)
                        if !audioWasLate { audioUnderruns += 1 }
                        audioWasLate = true
                    } else {
                        audioWasLate = false
                    }
                }
            }
        }
        let (eos, vEmpty, aEmpty) = lock.withLock { (endOfStream, videoQueue.isEmpty, audioQueue.isEmpty) }
        if eos {
            if hasVideo && vEmpty && (c.wandler?.isDrained ?? true) { c.videoRenderer.stopRequestingMediaData() }
            if hasAudio && aEmpty { c.audioRenderer.stopRequestingMediaData() }
        }
    }

    private func pop(video: Bool) -> CMSampleBuffer? {
        lock.withLock {
            if video { return videoQueue.isEmpty ? nil : videoQueue.removeFirst() }
            return audioQueue.isEmpty ? nil : audioQueue.removeFirst()
        }
    }
}

/// Audio-Formate je Spur; AC-3/E-AC-3 brauchen dafuer den ersten Rahmen, deshalb erst beim ersten Paket.
final class AudioFormatCache: @unchecked Sendable {
    private let lock = NSLock()
    private var formats: [UInt64: AudioFormat] = [:]

    func format(for track: MediaTrack, firstFrame: Data?) throws -> AudioFormat {
        if let f = lock.withLock({ formats[track.number] }) { return f }
        let f = try AudioFormatFactory.make(for: track, firstFrame: firstFrame)
        lock.withLock { formats[track.number] = f }
        return f
    }

    func cached(_ number: UInt64) -> AudioFormat? { lock.withLock { formats[number] } }

    func reset() { lock.withLock { formats.removeAll() } }
}
