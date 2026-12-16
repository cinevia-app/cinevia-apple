import os
import AVFoundation
// Kommandozeilen-Werkzeug zur Pruefung der Engine auf dem Mac (Zahlen statt Bilder).
//
//   engine-probe info <datei|url>          Kopf, Spuren, Kapitel, Cues, Format-Beschreibungen
//   engine-probe pakete <datei|url>        alle Bloecke zaehlen (je Spur, Keyframes, BlockGroups, Lacing)
//   engine-probe spulen <datei|url> <sek>  Spulen ueber Cues und erste Pakete danach
//   engine-probe dekodieren <datei|url>    VideoToolbox-Probe je Videospur (Spike 1 / Spike 3)
//   engine-probe vt                        VTIsHardwareDecodeSupported fuer die relevanten Codecs
//   engine-probe abspielen <datei|url> [sek] [spulziel] [nachlauf-sek]
//                                          PlaybackEngine ohne Fenster: spielen, spulen, Tonspur wechseln
//   engine-probe durchsatz <datei|url> [sek] [ab-sek]
//                                          nur Demuxer, so schnell es geht: MB/s, ms je MB ohne Netz-Warten (Engine 52)
//   engine-probe playlists <bdmv-ordner>   alle MPLS mit Dauer, Items, Kapiteln; Hauptplaylist markiert
//   engine-probe pgs <datei|url|bdmv> [spur] [bis-sek]
//                                          PGS-Bildsaetze dekodieren (Zeit, Bilder, Groesse, Deckung)
//   engine-probe zeitstrecken <x.wav> [sek] Time-Pitch-Algorithmen bei Rate 1,0 gegen den Eingang (Spike AC-3)
//   engine-probe glaettungsprobe           Spike 7: Faehigkeiten des VideoToolbox-Frame-Prozessors (PROBE-Zeilen)
//   engine-probe glaettung-offline <datei|url> <niedrigeLatenz|hoheQualitaet> [bilder]
//                                          Spike 7 ohne Renderer: Durchsatz, ms je Aufruf, PTS-Raster, Farbvergleich
//   engine-probe schnitte <datei|url> [ab-sek] [bilder]
//                                          Schnitterkennung der Glaettung auf echtem Material (ohne Frame-Prozessor, auch im VM):
//                                          Werte je Paar, erkannte Schnitte; SCHNITTE_BILDER=<datei.png> Kontaktbogen alt|neu
//   engine-probe glaettung <datei|url> <aus|niedrigeLatenz|hoheQualitaet> [sek]
//                                          Spike 7 live: PlaybackEngine mit Glaettung, je Sekunde Bildrate, CPU, GPU, Speicher
//
// <datei|url> darf auch ein Blu-ray-Ordner (Wurzel mit BDMV, bei HTTP mit "/" am Ende) oder eine .mpls sein.
import CoreGraphics
import Accelerate
import CoreMedia
import CineviaEngine
import Foundation
import ImageIO
import VideoToolbox

func url(_ arg: String) -> URL {
    if let url = URL(string: arg), url.scheme == "http" || url.scheme == "https" { return url }
    return URL(fileURLWithPath: arg)
}

func open(_ arg: String) async throws -> any MediaDemuxer { try await MediaOpener.open(url: url(arg)) }

func fmt(_ ns: Nanoseconds?) -> String { ns.map { String(format: "%.3f s", $0.seconds) } ?? "-" }

func describe(_ t: MediaTrack) -> String {
    var s = "#\(t.number) \(t.kind) \(t.codecID) lang=\(t.languageBCP47 ?? t.language)"
    if let n = t.name { s += " name=\"\(n)\"" }
    s += " default=\(t.isDefault)"
    if let p = t.codecPrivate { s += " CodecPrivate=\(p.count) B" }
    if let d = t.defaultDuration { s += String(format: " DefaultDuration=%lld ns (%.3f fps)", d, 1e9 / Double(d)) }
    if let v = t.video {
        s += " \(v.pixelWidth)x\(v.pixelHeight)"
        let c = v.colour
        if !c.isEmpty {
            s += " Colour[primaries=\(c.primaries.map(String.init) ?? "-") transfer=\(c.transferCharacteristics.map(String.init) ?? "-")"
            s += " matrix=\(c.matrixCoefficients.map(String.init) ?? "-") range=\(c.range.map(String.init) ?? "-")"
            s += " maxCLL=\(c.maxCLL.map(String.init) ?? "-") maxFALL=\(c.maxFALL.map(String.init) ?? "-")"
            if let m = c.mastering {
                s += String(format: " mastering R(%.4f,%.4f) G(%.4f,%.4f) B(%.4f,%.4f) WP(%.4f,%.4f) L(%.4f..%.1f)",
                            m.red.x, m.red.y, m.green.x, m.green.y, m.blue.x, m.blue.y, m.whitePoint.x, m.whitePoint.y,
                            m.minLuminance, m.maxLuminance)
            }
            s += "]"
        }
    }
    if let a = t.audio { s += " \(a.samplingFrequency) Hz \(a.channels) ch" }
    return s
}

func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

func info(_ arg: String) async throws {
    let d = try await open(arg)
    let i = await d.info
    if let m = d as? MatroskaDemuxer { print("DocType: \(await m.docType)") }
    if let b = d as? BlurayPlaylistDemuxer {
        let pl = b.playlist
        print("Blu-ray: Playlist \(pl.name) (MPLS \(pl.version)), \(pl.items.count) PlayItems, \(pl.marks.count) Marken")
        for (k, item) in pl.items.enumerated() {
            print("  Item \(k): Clip \(item.clip).\(item.codec) IN=\(item.inTime) OUT=\(item.outTime) (\(fmt(item.duration))) cc=\(item.connectionCondition) Winkel=\(item.angles)")
            for s in item.streams {
                print("    STN \(s.kind) PID 0x\(String(s.pid, radix: 16)) Typ 0x\(String(s.codingType, radix: 16)) \(s.language ?? "-") fmt=\(s.videoFormat.map(String.init) ?? "-")/\(s.frameRate.map(String.init) ?? "-") ton=\(s.audioPresentation.map(String.init) ?? "-")/\(s.samplingFrequency.map(String.init) ?? "-")")
            }
            if let ci = try await b.disc.clipInfo(item.clip) {
                let eps = ci.entryPoints.sorted { $0.key < $1.key }.map { "PID 0x\(String($0.key, radix: 16)): \($0.value.count) Punkte, erste \($0.value.prefix(3).map { "\($0.pts)@\($0.spn)" })" }
                print("    CLPI: \(ci.sourcePacketCount) Pakete, Praesentation \(ci.presentationStart.map(String.init) ?? "-")..\(ci.presentationEnd.map(String.init) ?? "-"), EP_map \(eps)")
            }
        }
    }
    if let t = d as? TransportStreamDemuxer {
        print("MPEG-TS: \(t.packetSize)-Byte-Pakete, Zeit 0 = PTS \(await t.timeZero), Stream-Typen \(await t.streamTypes.sorted { $0.key < $1.key }.map { "PID \($0.key)=0x\(String($0.value, radix: 16))" })")
    }
    print("Info: TimestampScale=\(i.timestampScale) Dauer=\(fmt(i.duration)) Titel=\(i.title ?? "-") Muxer=\(i.muxingApp ?? "-") / \(i.writingApp ?? "-")")
    for t in await d.tracks { print("Spur " + describe(t)) }
    if let m = d as? MatroskaDemuxer {
        let cues = await m.cues
        print("Cues: \(cues.count) Punkte, Spuren \(Set(cues.map(\.track)).sorted()), erste: \(cues.prefix(4).map { "\(fmt($0.time))@\($0.clusterOffset)" })")
    }
    for c in await d.chapters { print("Kapitel \(c.uid): \(fmt(c.start)) - \(fmt(c.end)) \"\(c.title ?? "")\" (\(c.language ?? "-"))") }
    for t in await d.tracks {
        switch t.kind {
        case .video:
            do {
                let f = try VideoFormatFactory.make(for: t)
                print("Video-Format #\(t.number): codec=\(DecoderProbe.fourCC(f.codecType)) HDR=\(f.isHDR) Farbe aus: \(f.colourSource.rawValue); Mastering aus: \(f.masteringSource.rawValue); CLL aus: \(f.lightLevelSource.rawValue)")
                if let dv = f.dolbyVision {
                    print("  \(dv.description): Quelle \(dv.source.atomName) <\(hex(dv.source.data.prefix(5)))> el=\(dv.source.elPresent), Ausgabe \(dv.output.map { "\($0.atomName) <\(hex($0.data.prefix(5)))>" } ?? "ohne Dolby Vision")")
                }
                if let c = f.configuration {
                    print("  Konfiguration: \(c.codec) NAL-Laenge=\(c.nalLengthSize) Profil=\(c.profileIDC) Level=\(c.levelIDC) Bits=\(c.bitDepthLuma.map(String.init) ?? "-") NAL-Typen=\(c.nalUnits.map(\.type))")
                }
                for (k, v) in f.extensions.sorted(by: { $0.key < $1.key }) where k != "SampleDescriptionExtensionAtoms" {
                    let value = (v as? Data).map { "<\(hex($0))>" } ?? "\(v)".replacingOccurrences(of: "\n", with: " ")
                    print("  \(k) = \(value)")
                }
            } catch { print("Video-Format #\(t.number): FEHLER \(error)") }
        case .audio:
            do {
                guard AudioFormatFactory.isSupported(t) else { print("Audio #\(t.number): \(t.codecID) nicht abspielbar"); break }
                let f = try AudioFormatFactory.make(for: t)
                print("Audio-Format #\(t.number): \(f.codecName) \(f.sampleRate) Hz \(f.channels) ch \(f.framesPerPacket) Abtastwerte/Paket")
            } catch { print("Audio-Format #\(t.number): FEHLER \(error)") }
        default: break
        }
    }
    let io = await d.ioStatistics
    print("E/A: \(io.reads) Lesezugriffe, \(io.bytes) Byte")
}

func packets(_ arg: String) async throws {
    let d = try await open(arg)
    struct Stat { var packets = 0, frames = 0, keyframes = 0, groups = 0, laced = 0, bytes = 0, additions = 0; var first: Nanoseconds?; var last: Nanoseconds = 0; var nonMonotonic = 0 }
    var stats: [UInt64: Stat] = [:]
    let start = Date()
    var previous: [UInt64: Nanoseconds] = [:]
    while let p = try await d.nextPacket() {
        var s = stats[p.track, default: Stat()]
        s.packets += 1
        s.frames += p.frames.count
        if p.isKeyframe { s.keyframes += 1 }
        if p.fromBlockGroup { s.groups += 1 }
        if p.frames.count > 1 { s.laced += 1 }
        s.additions += p.additions.count
        s.bytes += p.byteCount
        if s.first == nil { s.first = p.timestamp }
        s.last = max(s.last, p.timestamp)
        if let prev = previous[p.track], p.timestamp < prev { s.nonMonotonic += 1 }
        previous[p.track] = p.timestamp
        stats[p.track] = s
    }
    for (t, s) in stats.sorted(by: { $0.key < $1.key }) {
        print("Spur \(t): Pakete=\(s.packets) Rahmen=\(s.frames) Keyframes=\(s.keyframes) BlockGroups=\(s.groups) gelaced=\(s.laced) Additions=\(s.additions) Byte=\(s.bytes) von \(fmt(s.first)) bis \(fmt(s.last)) PTS-Ruecksprung=\(s.nonMonotonic)")
    }
    let io = await d.ioStatistics
    let m = IOMeter.shared.snapshot
    print(String(format: "Dauer %.2f s, E/A: %d Lesezugriffe, %lld Byte, gewartet %.0f ms (%d×), vorausgelesen %d, genutzt %d, abgebrochen %d",
                 Date().timeIntervalSince(start), io.reads, io.bytes, m.waitMs, m.waits, m.prefetchStarted, m.prefetchUsed, m.prefetchCancelled))
}

/// Auftrag Engine 52: wie schnell demuxt die Engine diese Quelle, ohne Renderer und ohne Warteschlangen? Liest `sekunden`
/// lang Pakete so schnell es geht (ab `ab` s) und druckt je Sekunde MB/s Nutzdaten, ms reine Demux-Zeit je MB (ohne Warten
/// aufs Netz) und Netz; am Ende die Summe mit CPU des Prozesses. Vergleich: UHD-Blu-ray braucht 10-16 MB/s (bis 128 Mbit/s).
func durchsatz(_ arg: String, sekunden: Double, ab: Double) async throws {
    let d = try await open(arg)
    if ab > 0 { _ = try await d.seek(to: Nanoseconds.from(seconds: ab), track: nil) }
    let z = WiedergabeZaehler.geteilt
    let beginn = Date(), cpu0 = cpuSekunden()
    var bytes = 0, pakete = 0, demuxNs: UInt64 = 0, warteNs: UInt64 = 0
    var sek = (bytes: 0, ns: UInt64(0), warte: UInt64(0), zeit: Date(), netz: z.stand.erhalten)
    while Date().timeIntervalSince(beginn) < sekunden {
        let w0 = z.stand.leseWarteNs, t0 = DispatchTime.now().uptimeNanoseconds
        guard let p = try await d.nextPacket() else { break }
        let dt = DispatchTime.now().uptimeNanoseconds - t0, dw = z.stand.leseWarteNs - w0
        let n = p.frames.reduce(0) { $0 + $1.count }
        bytes += n; pakete += 1; demuxNs += dt; warteNs += dw
        sek.bytes += n; sek.ns += dt; sek.warte += dw
        let el = Date().timeIntervalSince(sek.zeit)
        if el >= 1 {
            let mb = Double(sek.bytes) / 1_048_576
            let netz = z.stand.erhalten
            print(String(format: "DURCHSATZ %.0f s: %.2f MB/s Nutzdaten, %.2f ms/MB rein, Netz-Warten %.0f ms, Netz erhalten %.1f Mbit/s",
                         Date().timeIntervalSince(beginn), mb / el, mb > 0 ? Double(sek.ns - min(sek.ns, sek.warte)) / 1e6 / mb : 0,
                         Double(sek.warte) / 1e6, Double(netz - sek.netz) * 8 / 1e6 / el))
            sek = (0, 0, 0, Date(), netz)
        }
    }
    let wand = Date().timeIntervalSince(beginn), mb = Double(bytes) / 1_048_576
    let cpu = (cpuSekunden() - cpu0) / wand * 100
    print(String(format: "DURCHSATZ SUMME %.1f s: %d Pakete, %.1f MB Nutzdaten = %.2f MB/s (%.0f Mbit/s), rein %.2f ms/MB, Netz-Warten %.0f ms, CPU %.0f %% eines Kerns",
                 wand, pakete, mb, mb / wand, mb * 8.388608 / wand, mb > 0 ? Double(demuxNs - min(demuxNs, warteNs)) / 1e6 / mb : 0,
                 Double(warteNs) / 1e6, cpu))
}

/// Rechenzeit des Prozesses (Nutzer + System) in Sekunden
func cpuSekunden() -> Double {
    var r = rusage()
    getrusage(RUSAGE_SELF, &r)
    return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
}

func seek(_ arg: String, _ seconds: Double) async throws {
    let d = try await open(arg)
    let video = await d.tracks.first { $0.kind == .video }
    let target = Nanoseconds.from(seconds: seconds)
    let landed = try await d.seek(to: target, track: video?.number)
    print("Ziel \(fmt(target)) -> Cue \(fmt(landed))")
    var n = 0
    while n < 8, let p = try await d.nextPacket() {
        print("  Spur \(p.track) \(fmt(p.timestamp)) key=\(p.isKeyframe) \(p.byteCount) B @\(p.offset)")
        n += 1
    }
}

func decode(_ arg: String) async throws {
    let probe = try await open(arg)
    for t in await probe.tracks where t.kind == .video {
        let d = try await open(arg)
        do {
            let (f, r) = try await DecoderProbe.run(demuxer: d, track: t)
            print("Spur #\(t.number) \(r)")
            if let dv = f.dolbyVision {
                print("  \(dv.description) codec=\(DecoderProbe.fourCC(f.codecType))")
                if let s = f.sampleRewriter?.statistik {
                    print("  Umschreiber: \(s.bilder) Bilder, RPU umgesetzt \(s.rpuUmgesetzt), verworfen \(s.rpuVerworfen), Erweiterungsschicht verworfen \(s.erweiterungVerworfen)\(s.letzterFehler.map { ", zuletzt: \($0)" } ?? "")")
                }
            }
            print("  Attachments erstes Bild: \(r.attachmentKeys.joined(separator: ", "))")
        } catch { print("Spur #\(t.number) FEHLER \(error)") }
    }
}

func vt() {
    let codecs: [(String, CMVideoCodecType)] = [("H.264", kCMVideoCodecType_H264), ("HEVC", kCMVideoCodecType_HEVC),
                                                ("MPEG-2", kCMVideoCodecType_MPEG2Video), ("MPEG-1", kCMVideoCodecType_MPEG1Video),
                                                ("MPEG-4 Part 2", kCMVideoCodecType_MPEG4Video), ("VP9", kCMVideoCodecType_VP9),
                                                ("AV1", kCMVideoCodecType_AV1)]
    for (name, c) in codecs { print("\(name): VTIsHardwareDecodeSupported=\(VTIsHardwareDecodeSupported(c))") }
    for (v, st) in DecoderProbe.mpegVariants() { print("Variante \(v): VTDecompressionSessionCreate=\(st) (\(DecoderProbe.name(of: st)))") }
}

func playlists(_ arg: String) async throws {
    // Ordner (BDMV) oder Abbild (.img/.iso)
    var ordner: ObjCBool = false
    let provider: any FileProvider = FileManager.default.fileExists(atPath: arg, isDirectory: &ordner) && !ordner.boolValue
        ? try await AbbildFileProvider.open(ByteSources.make(for: url(arg))) : LocalFileProvider(root: URL(fileURLWithPath: arg))
    let disc = try await BlurayDisc.open(provider)
    let main = disc.mainPlaylist?.name
    for pl in disc.playlists {
        let clips = pl.items.map(\.clip).joined(separator: ",")
        let shown = pl.items.count > 6 ? String(clips.prefix(6 * 6)) + "…" : clips
        print("\(pl.name == main ? "*" : " ") \(pl.name) \(fmt(pl.duration)) eindeutig=\(fmt(pl.uniqueDuration)) Spuren=\(pl.trackCount) Items=\(pl.items.count) Kapitel=\(pl.chapters.count) Clips=\(shown)")
    }
}

func pgs(_ arg: String, track: UInt64?, until: Double) async throws {
    let d = try await open(arg)
    let subs = await d.tracks.filter { SubtitleText.isBitmap($0.codecID) }
    guard let t = subs.first(where: { track == nil || $0.number == track }) else { print("Keine PGS-/VobSub-Spur"); return }
    print("\(t.codecID == "S_VOBSUB" ? "VobSub" : "PGS")-Spur #\(t.number) \(t.language)")
    let vob = t.codecID == "S_VOBSUB" ? VobSub.setup(t.codecPrivate) : nil
    var dec = PGSDecoder()
    var sets = 0, shown = 0, errors = 0, pixels = 0, badLines = 0, lines = 0, heights = 0
    let limit = Nanoseconds.from(seconds: until)
    let start = Date()
    while let p = try await d.nextPacket(), p.timestamp <= limit {
        guard p.track == t.number else { continue }
        if ProcessInfo.processInfo.environment["PGS_SEGMENTE"] != nil {
            for f in p.frames {
                var i = f.startIndex, segs: [String] = []
                while i + 3 <= f.endIndex {
                    let len = Int(f[i + 1]) << 8 | Int(f[i + 2])
                    segs.append("0x\(String(f[i], radix: 16))/\(len)")
                    i += 3 + len
                }
                print("  Paket \(fmt(p.timestamp)) \(f.count) B: \(segs.joined(separator: " "))\(i != f.endIndex ? " (Rest \(f.endIndex - i))" : "")")
            }
        }
        for f in p.frames {
            do {
                for set in try (vob.map { try VobSub.decode(f, time: p.timestamp, setup: $0) } ?? dec.feed(f, time: p.timestamp)) {
                    sets += 1
                    if !set.isClear { shown += 1 }
                    let desc = set.bitmaps.map { b -> String in
                        // Anteil sichtbarer Bildpunkte (Alpha > 0) als Plausibilitaet der RLE-Dekodierung
                        let visible = stride(from: 3, to: b.rgba.count, by: 4).reduce(0) { $0 + (b.rgba[$1] > 0 ? 1 : 0) }
                        pixels += visible
                        badLines += b.rleBadLines; lines += b.rleLines; heights += b.height
                        return "[\(b.x),\(b.y) \(b.width)×\(b.height) sichtbar \(visible * 100 / max(1, b.width * b.height))%\(b.isForced ? " erzwungen" : "")]"
                    }
                    if let dir = ProcessInfo.processInfo.environment["PGS_PNG"], shown <= 3 {
                        for b in set.bitmaps { writePNG(b, to: URL(fileURLWithPath: dir).appendingPathComponent("pgs-\(sets)-\(b.objectID).png")) }
                    }
                    if sets <= 40 {
                        print("  \(fmt(set.time)) Nr. \(set.compositionNumber) Zustand 0x\(String(set.compositionState, radix: 16)) \(set.videoWidth)×\(set.videoHeight) \(set.isClear ? "loeschen" : desc.joined(separator: " "))")
                    }
                }
            } catch { errors += 1; print("  FEHLER \(fmt(p.timestamp)): \(error)") }
        }
    }
    print(String(format: "Bildsaetze %d, davon mit Bild %d, Fehler %d, sichtbare Bildpunkte %d, RLE-Zeilen %d (Soll %d, falsche Laenge %d), %.1f s",
                 sets, shown, errors, pixels, lines, heights, badLines, Date().timeIntervalSince(start)))
}

/// Nur fuer die Pruefung der RLE-Dekodierung (Ablage ausserhalb des Repos)
func writePNG(_ b: PGSBitmap, to url: URL) {
    guard let provider = CGDataProvider(data: b.rgba as CFData),
          let img = CGImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: b.width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}

@MainActor
func play(_ arg: String, seconds: Double, seekTarget: Double, after: Double = 1.5) async throws {
    let engine = PlaybackEngine()
    // Ton unter Last (Lauf AG): ENGINE_PUFFERUNG=lokal|netz|last legt die Pufferung fest, ENGINE_SERVERLAST=1 wie die App
    // bei hoher Last des Servers; ENGINE_KURZ=1 druckt je Bericht nur Tonpuffer, Unterlaeufe und Netz-Wartezeiten
    let env = ProcessInfo.processInfo.environment
    switch env["ENGINE_PUFFERUNG"] {
    case "lokal": engine.pufferungVorgabe = .lokal
    case "netz": engine.pufferungVorgabe = .netz
    case "last": engine.pufferungVorgabe = .netzUnterLast
    default: break
    }
    if env["ENGINE_SERVERLAST"] == "1" { engine.serverLast = true }
    let kurz = env["ENGINE_KURZ"] == "1"
    // Auftrag Engine 52: ENGINE_HLS=<url> spielt ueber AVPlayer/HLS (Vermittler), <datei|url> ist der Rueckfall
    engine.open(url: url(arg), hls: env["ENGINE_HLS"].flatMap(URL.init(string:)))
    if env["ENGINE_HLS"] != nil {
        Task { @MainActor in
            while true {
                try? await Task.sleep(for: .seconds(1))
                print(String(format: "HLS t=%.2f Zustand %@ puffert %@ Spieler %@ Dauer %.2f Kapitel %d Format %@ Ton %@ | %@", engine.currentTime,
                             "\(engine.state)", engine.isBuffering ? "ja" : "nein", engine.hlsSpieler == nil ? "-" : "AVPlayer", engine.duration,
                             engine.chapters.count, engine.videoFormat.map { "\($0.codecType)" } ?? "-",
                             engine.tracks.filter { $0.kind == "audio" }.map { "\($0.number) \($0.language)" }.joined(separator: ","),
                             (await engine.diagnostics()).hls ?? "-"))
            }
        }
    }
    // Auftrag Engine 52: ENGINE_MESSWERTE=1 druckt je Sekunde die Messwerte der Wiedergabe (wie das Log `wiedergabe`)
    if env["ENGINE_MESSWERTE"] == "1" {
        Task { @MainActor in
            var letzte: WiedergabeMesswerte?
            while true {
                try? await Task.sleep(for: .milliseconds(250))
                if let m = engine.messwerte, m != letzte { letzte = m; print("MESSWERTE " + m.zeile) }
            }
        }
    }
    func report(_ label: String) async {
        let d = await engine.diagnostics()
        if kurz {
            let a = d.audioBuffer, io = d.io
            print(String(format: "%@: t=%.1f %@ Vorsprung %.2f Ton %.2f (Renderer %.2f) Unterlaeufe %d spaet %d (max %.0f ms) Puffern %d geleert %d kaputt %d | Netz %d Wartezeiten %.0f ms (laengste %.0f) in 60 s",
                         label, d.time, d.buffering ? "PUFFERT" : d.state, d.ahead ?? -1, a?.seconds ?? -1, a?.rendererSeconds ?? -1,
                         a?.underruns ?? 0, a?.late ?? 0, a?.lateMaxMs ?? 0, a?.bufferingStops ?? 0, a?.autoFlushes ?? 0,
                         d.audioBroken, io?.waitsLastMinute ?? 0, io?.waitMsLastMinute ?? 0, io?.longestWaitMsLastMinute ?? 0)
                  + " | Eingriffe " + (d.tonRegelung?.zeile ?? "-"))
            return
        }
        let json = try! JSONEncoder().encode(d)
        print("\(label): \(String(decoding: json, as: UTF8.self))")
    }
    func wait(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }
    for _ in 0..<1200 where engine.state == .loading || engine.state == .idle { await wait(0.1) }
    await wait(0.5)
    print("Spuren: " + engine.tracks.map { "#\($0.number) \($0.kind) \($0.codec) \($0.language) spielbar=\($0.isPlayable) \($0.detail)" }.joined(separator: " | "))
    await report("bereit")
    if let sub = engine.tracks.first(where: { $0.kind == "subtitle" }) {
        engine.selectSubtitleTrack(sub.number)
        print("Untertitel: #\(sub.number) \(sub.codec) \(sub.language)")
        // Wechsel des sichtbaren Texts mit Takt des Synchronizers protokollieren
        Task { @MainActor in
            var last: String?
            while true {
                if engine.subtitleText != last {
                    last = engine.subtitleText
                    let t = await engine.diagnostics().time
                    print(String(format: "UNTERTITEL %.3f s: ", t) + (last.map { "\"\($0)\"" } ?? "-"))
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }
    // ENGINE_RATE=<0.5…2>, ENGINE_LAUTSTAERKE=<0…1>
    if let r = ProcessInfo.processInfo.environment["ENGINE_RATE"].flatMap(Float.init) { engine.setPlaybackRate(r) }
    if let v = ProcessInfo.processInfo.environment["ENGINE_LAUTSTAERKE"].flatMap(Float.init) { engine.volume = v }
    engine.play()
    let step = seconds > 10 ? 5 : 1
    for i in stride(from: step, through: Int(seconds), by: step) { await wait(Double(step)); await report("t+\(i)s") }
    engine.seek(to: seekTarget)
    if after > 1.5 {
        for i in 1...Int(after) { await wait(1); await report("Spulziel+\(i)s") }
    } else {
        await wait(1.5)
    }
    await report("nach Spulen auf \(seekTarget)")
    if let other = engine.tracks.first(where: { $0.kind == "audio" && $0.number != engine.selectedAudioTrack && $0.isPlayable }) {
        engine.selectAudioTrack(other.number)
        await wait(1.5)
        await report("Tonspur #\(other.number)")
    }
    engine.pause()
    await wait(0.5)
    await report("Pause")
    if engine.duration < 120 {
        engine.seek(to: max(0, engine.duration - 2))
        engine.play()
        await wait(3.5)
        await report("Ende?")
    }
}

// MARK: - Spike 7: Glaettung ohne Renderer (Zahlen je Bild) und Vergleich gegen den normalen Decoderweg

/// Mittelwerte der Kanaele eines Pixelpuffers (RGhA: R,G,B als Half-Float 0…1; 420v/x420: Y,Cb,Cr normiert 0…1),
/// jeder 8. Bildpunkt in jeder 8. Zeile.
func mittelwerte(_ pb: CVPixelBuffer) -> [Double] {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
    let fmt = CVPixelBufferGetPixelFormatType(pb)
    var sum = [0.0, 0.0, 0.0], n = 0.0
    switch fmt {
    case kCVPixelFormatType_64RGBAHalf:
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return [] }
        let stride = CVPixelBufferGetBytesPerRow(pb)
        for y in Swift.stride(from: 0, to: h, by: 8) {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: Float16.self)
            for x in Swift.stride(from: 0, to: w, by: 8) {
                sum[0] += Double(row[x * 4]); sum[1] += Double(row[x * 4 + 1]); sum[2] += Double(row[x * 4 + 2]); n += 1
            }
        }
    case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
        guard let y0 = CVPixelBufferGetBaseAddressOfPlane(pb, 0), let c0 = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return [] }
        let sy = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), sc = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        for y in Swift.stride(from: 0, to: h, by: 8) {
            let ry = y0.advanced(by: y * sy).assumingMemoryBound(to: UInt8.self)
            let rc = c0.advanced(by: (y / 2) * sc).assumingMemoryBound(to: UInt8.self)
            for x in Swift.stride(from: 0, to: w, by: 8) {
                sum[0] += Double(ry[x]) / 255; sum[1] += Double(rc[(x / 2) * 2]) / 255; sum[2] += Double(rc[(x / 2) * 2 + 1]) / 255; n += 1
            }
        }
    case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
        guard let y0 = CVPixelBufferGetBaseAddressOfPlane(pb, 0), let c0 = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return [] }
        let sy = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), sc = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        for y in Swift.stride(from: 0, to: h, by: 8) {
            let ry = y0.advanced(by: y * sy).assumingMemoryBound(to: UInt16.self)
            let rc = c0.advanced(by: (y / 2) * sc).assumingMemoryBound(to: UInt16.self)
            for x in Swift.stride(from: 0, to: w, by: 8) {
                // 10 Bit in den oberen Bits eines 16-Bit-Worts
                sum[0] += Double(ry[x] >> 6) / 1023; sum[1] += Double(rc[(x / 2) * 2] >> 6) / 1023; sum[2] += Double(rc[(x / 2) * 2 + 1] >> 6) / 1023; n += 1
            }
        }
    default:
        return []
    }
    return n > 0 ? sum.map { $0 / n } : []
}

func farbe(_ pb: CVPixelBuffer) -> String {
    func a(_ k: CFString) -> String { (CVBufferCopyAttachment(pb, k, nil) as? String).map { $0.replacingOccurrences(of: "ITU_R_", with: "").replacingOccurrences(of: "SMPTE_ST_", with: "") } ?? "-" }
    let m = CVBufferCopyAttachment(pb, kCVImageBufferMasteringDisplayColorVolumeKey, nil) != nil
    let c = CVBufferCopyAttachment(pb, kCVImageBufferContentLightLevelInfoKey, nil) != nil
    return "\(DecoderProbe.fourCC(CVPixelBufferGetPixelFormatType(pb))) \(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb)) P=\(a(kCVImageBufferColorPrimariesKey)) T=\(a(kCVImageBufferTransferFunctionKey)) M=\(a(kCVImageBufferYCbCrMatrixKey)) Mastering=\(m) CLL=\(c)"
}

func f3(_ v: [Double]) -> String { v.map { String(format: "%.4f", $0) }.joined(separator: "/") }

/// Groesster Betrag der Differenz je Kanal zwischen zwei RGhA-Puffern (jeder 4. Bildpunkt)
func maxDifferenzRGhA(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
    guard CVPixelBufferGetPixelFormatType(a) == kCVPixelFormatType_64RGBAHalf, CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_64RGBAHalf,
          CVPixelBufferGetWidth(a) == CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(a) == CVPixelBufferGetHeight(b) else { return .nan }
    CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    guard let pa = CVPixelBufferGetBaseAddress(a), let pbb = CVPixelBufferGetBaseAddress(b) else { return .nan }
    let sa = CVPixelBufferGetBytesPerRow(a), sb = CVPixelBufferGetBytesPerRow(b)
    var m = 0.0
    for y in Swift.stride(from: 0, to: CVPixelBufferGetHeight(a), by: 4) {
        let ra = pa.advanced(by: y * sa).assumingMemoryBound(to: Float16.self), rb = pbb.advanced(by: y * sb).assumingMemoryBound(to: Float16.self)
        for x in Swift.stride(from: 0, to: CVPixelBufferGetWidth(a) * 4, by: 16) {
            for k in 0..<3 { m = max(m, abs(Double(ra[x + k]) - Double(rb[x + k]))) }
        }
    }
    return m
}

/// Spike 7 ohne Renderer: N komprimierte Bilder durch den Wandler, Ausgabe zaehlen, Zeiten, Farbattachments; dann
/// dieselben Bilder ueber eine normale VTDecompressionSession (x420 wie die Display-Layer) als Vergleich.
func glaettungOffline(_ arg: String, modus: Glaettung, count: Int) async throws {
    let d = try await open(arg)
    guard let t = await d.tracks.first(where: { $0.kind == .video }) else { print("Keine Videospur"); return }
    let format = try VideoFormatFactory.make(for: t)
    var samples: [CMSampleBuffer] = []
    while samples.count < count, let p = try await d.nextPacket() {
        guard p.track == t.number else { continue }
        samples.append(try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: t.defaultDuration))
    }
    print("Quelle: \(format.dimensions.width)x\(format.dimensions.height) \(format.frameRate.map { String(format: "%.3f fps", $0) } ?? "?") HDR=\(format.isHDR) \(samples.count) Bilder; Glaettung verfuegbar: niedrigeLatenz=\(BildratenWandler.verfuegbar(.niedrigeLatenz)) hoheQualitaet=\(BildratenWandler.verfuegbar(.hoheQualitaet))")
    let t0 = Date()
    let w = try BildratenWandler(format: format, modus: modus)
    print(String(format: "Einrichtung %.0f ms: Decoder->%@, Ausgabe %@, Ziel %.3f fps", Date().timeIntervalSince(t0) * 1000,
                 w.statistik.decoderFormat, w.statistik.ausgabeFormat, w.statistik.zielrate))
    var outputs: [CMSampleBuffer] = []
    let t1 = Date()
    for sb in samples {
        while !w.isReadyForMoreMediaData {
            while let o = w.dequeue() { outputs.append(o) }
            try await Task.sleep(for: .milliseconds(1))
        }
        w.submit(sb)
        while let o = w.dequeue() { outputs.append(o) }
    }
    w.finish()
    while !w.isDrained {
        while let o = w.dequeue() { outputs.append(o) }
        try await Task.sleep(for: .milliseconds(2))
    }
    while let o = w.dequeue() { outputs.append(o) }
    let dauer = Date().timeIntervalSince(t1)
    let s = w.statistik
    print(String(format: "Durchsatz: %d Bilder rein, %d raus (%d durchgereicht, %d Zwischenbilder) in %.2f s = %.1f Ausgabebilder/s (Echtzeit braucht %.2f)",
                 s.eingereicht, s.ausgegeben, s.durchgereicht, s.zwischenbilder, dauer, Double(s.ausgegeben) / dauer, s.zielrate))
    print(String(format: "Prozessor: %d Aufrufe, %d Fehler, %.1f ms je Aufruf (max %.1f); Latenz %.0f ms (max %.0f); dekodiert %d, Decoderfehler %d, zu spaet %d%@",
                 s.prozessorAufrufe, s.prozessorFehler, s.prozessorMsMittel, s.prozessorMsMax, s.latenzMsMittel, s.latenzMsMax, s.dekodiert, s.decoderFehler, s.zuSpaet,
                 s.letzterFehler.map { " letzter Fehler: \($0)" } ?? ""))
    // PTS-Folge pruefen
    var mono = true, last = CMTime.invalid, gaps: [Double] = []
    for o in outputs {
        let p = o.presentationTimeStamp
        if last.isValid { if CMTimeCompare(p, last) <= 0 { mono = false }; gaps.append(p.seconds - last.seconds) }
        last = p
    }
    let gmin = gaps.min() ?? 0, gmax = gaps.max() ?? 0
    if ProcessInfo.processInfo.environment["GLAETTUNG_PTS"] != nil {
        print("Quell-PTS: " + samples.map { String(format: "%.4f", $0.presentationTimeStamp.seconds) }.joined(separator: " "))
        print("Ausgabe-PTS: " + outputs.map { String(format: "%.4f", $0.presentationTimeStamp.seconds) }.joined(separator: " "))
    }
    print(String(format: "Ausgabe-PTS: monoton=%@ Abstand %.4f…%.4f s (Soll %.4f), erste %@", mono ? "ja" : "NEIN", gmin, gmax, s.zielBilddauer,
                 outputs.prefix(6).map { String(format: "%.4f", $0.presentationTimeStamp.seconds) }.joined(separator: " ")))
    if let first = outputs.first, let pb = CMSampleBufferGetImageBuffer(first) { print("Erstes Ausgabebild: \(farbe(pb))") }
    let zw = outputs.compactMap { o -> CVPixelBuffer? in
        guard let pb = CMSampleBufferGetImageBuffer(o) else { return nil }
        return CVPixelBufferGetPixelFormatType(pb) != 0 ? pb : nil
    }
    _ = zw
    // Vergleich gegen den normalen Weg: dieselben Bilder mit einer eigenen Session im Format der Display-Layer (x420 bzw. 420v)
    let referenz = try await referenzBilder(format: format, samples: samples)
    print("Referenz (normaler Weg): \(referenz.count) Bilder, erstes: \(referenz.first.map { farbe($0.1) } ?? "-")")
    // Durchgereichte Ausgabebilder haben dieselbe PTS wie ein Quellbild; Zwischenbilder liegen dazwischen.
    let refByPTS = Dictionary(referenz.map { (Int64(($0.0.seconds * 1e6).rounded()), $0.1) }, uniquingKeysWith: { a, _ in a })
    var gezeigt = 0
    var pixelTransfer: VTPixelTransferSession?
    VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &pixelTransfer)
    for o in outputs where gezeigt < 10 {
        guard let pb = CMSampleBufferGetImageBuffer(o) else { continue }
        let key = Int64((o.presentationTimeStamp.seconds * 1e6).rounded())
        let mw = mittelwerte(pb)
        if let ref = refByPTS[key] {
            var vergleich = ""
            if let pt = pixelTransfer, CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_64RGBAHalf {
                var conv: CVPixelBuffer?
                CVPixelBufferCreate(kCFAllocatorDefault, CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), kCVPixelFormatType_64RGBAHalf,
                                    [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &conv)
                if let conv, VTPixelTransferSessionTransferImage(pt, from: ref, to: conv) == noErr {
                    vergleich = String(format: " | Referenz->RGhA %@ maxDiff %.4f", f3(mittelwerte(conv)), maxDifferenzRGhA(pb, conv))
                }
            } else {
                vergleich = " | Referenz \(f3(mittelwerte(ref)))"
            }
            print(String(format: "  %.4f durchgereicht  %@%@", o.presentationTimeStamp.seconds, f3(mw), vergleich))
        } else {
            print(String(format: "  %.4f Zwischenbild  %@", o.presentationTimeStamp.seconds, f3(mw)))
        }
        gezeigt += 1
    }
    // Zwischenbilder muessen zwischen ihren Nachbarn liegen (kein Farbsprung): Mittelwert je Kanal gegen min/max der Nachbarn
    var ausserhalb = 0, geprueft = 0
    for (i, o) in outputs.enumerated() where i > 0 && i + 1 < outputs.count {
        let key = Int64((o.presentationTimeStamp.seconds * 1e6).rounded())
        guard refByPTS[key] == nil, let pb = CMSampleBufferGetImageBuffer(o),
              let va = CMSampleBufferGetImageBuffer(outputs[i - 1]), let vb = CMSampleBufferGetImageBuffer(outputs[i + 1]) else { continue }
        let m = mittelwerte(pb), a = mittelwerte(va), b = mittelwerte(vb)
        guard m.count == 3, a.count == 3, b.count == 3 else { continue }
        geprueft += 1
        for k in 0..<3 where m[k] < min(a[k], b[k]) - 0.01 || m[k] > max(a[k], b[k]) + 0.01 { ausserhalb += 1; break }
    }
    print("Zwischenbilder geprueft: \(geprueft), Mittelwert ausserhalb der Nachbarn (>0,01): \(ausserhalb)")
    w.invalidate()
}

// MARK: - Schnitterkennung auf echtem Material

/// Dekodiert `anzahl` Bilder ab `ab` Sekunden (eigene Session, Luma wie der Wandler), bildet Signaturen und laesst die
/// Schnitterkennung der Glaettung ueber die Paare in Darstellungsreihenfolge laufen. Druckt die Verteilung der Werte,
/// jedes Urteil ausser "interpolieren" und die fuenf hoechsten Werte, die nicht als Schnitt galten (Grenzfaelle).
/// SCHNITTE_BILDER=<datei.png>: Kontaktbogen mit dem alten und dem neuen Bild je Schnitt und je Grenzfall.
func schnitte(_ arg: String, ab: Double, anzahl: Int) async throws {
    let d = try await open(arg)
    guard let t = await d.tracks.first(where: { $0.kind == .video }) else { print("Keine Videospur"); return }
    let format = try VideoFormatFactory.make(for: t)
    if ab > 0 { _ = try await d.seek(to: Nanoseconds.from(seconds: ab), track: t.number) }
    let tenBit = (format.configuration?.bitDepthLuma ?? 8) > 8
    var attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
    attrs[kCVPixelBufferPixelFormatTypeKey] = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    // SCHNITTE_FORMAT=RGhA: wie der Wandler in hoheQualitaet (Half-Float RGBA statt Luma-Ebene)
    let rgha = ProcessInfo.processInfo.environment["SCHNITTE_FORMAT"] == "RGhA"
    let vimageVergleich = ProcessInfo.processInfo.environment["SCHNITTE_VIMAGE"] == "1"
    nonisolated(unsafe) var vimageUs: [Double] = []
    if rgha { attrs[kCVPixelBufferPixelFormatTypeKey] = kCVPixelFormatType_64RGBAHalf }
    print("Format \(rgha ? "RGhA" : (tenBit ? "x420" : "420v"))")
    var session: VTDecompressionSession?
    let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format.formatDescription, decoderSpecification: nil,
                                          imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
    guard st == noErr, let session else { throw GlaettungFehler.decoder(st) }
    defer { VTDecompressionSessionInvalidate(session) }
    struct Eintrag { var pts: Double; var sig: Bildsignatur?; var vorschau: [UInt8]; var us: Double }
    let vw = 160, vh = 90
    let lock = NSLock()
    nonisolated(unsafe) var bilder: [Eintrag] = []
    var gelesen = 0
    let t0 = Date()
    while gelesen < anzahl, let p = try await d.nextPacket() {
        guard p.track == t.number else { continue }
        let sb = try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: t.defaultDuration)
        gelesen += 1
        var info = VTDecodeInfoFlags()
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression], infoFlagsOut: &info) { status, _, image, pts, _ in
            guard status == noErr, let image else { return }
            let a = DispatchTime.now().uptimeNanoseconds
            let sig = Bildsignatur.aus(image)
            let us = Double(DispatchTime.now().uptimeNanoseconds - a) / 1000
            // SCHNITTE_VIMAGE=1 (nur RGhA): dasselbe Bild mit vImageScale_ARGB16F auf 128x72 verkleinern, zum Vergleich
            if vimageVergleich, CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_64RGBAHalf {
                let v0 = DispatchTime.now().uptimeNanoseconds
                CVPixelBufferLockBaseAddress(image, .readOnly)
                var quelle = vImage_Buffer(data: CVPixelBufferGetBaseAddress(image), height: vImagePixelCount(CVPixelBufferGetHeight(image)),
                                           width: vImagePixelCount(CVPixelBufferGetWidth(image)), rowBytes: CVPixelBufferGetBytesPerRow(image))
                var klein = [UInt16](repeating: 0, count: 128 * 72 * 4)
                let e = klein.withUnsafeMutableBytes { k -> vImage_Error in
                    var ziel = vImage_Buffer(data: k.baseAddress, height: 72, width: 128, rowBytes: 128 * 8)
                    return vImageScale_ARGB16F(&quelle, &ziel, nil, vImage_Flags(kvImageNoFlags))
                }
                CVPixelBufferUnlockBaseAddress(image, .readOnly)
                let vus = Double(DispatchTime.now().uptimeNanoseconds - v0) / 1000
                lock.withLock { vimageUs.append(e == kvImageNoError ? vus : -1) }
            }
            // kleine Vorschau aus der Luma-Ebene fuer den Kontaktbogen
            var v = [UInt8](repeating: 0, count: vw * vh)
            if CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess, let basis = CVPixelBufferGetBaseAddressOfPlane(image, 0) {
                let b = CVPixelBufferGetWidthOfPlane(image, 0), h = CVPixelBufferGetHeightOfPlane(image, 0)
                let zeile = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
                let breit = zeile >= b * 2
                for y in 0..<vh { for x in 0..<vw {
                    let sx = x * b / vw, sy = y * h / vh
                    v[y * vw + x] = breit ? UInt8(basis.assumingMemoryBound(to: UInt16.self)[sy * zeile / 2 + sx] >> 8)
                                          : basis.assumingMemoryBound(to: UInt8.self)[sy * zeile + sx]
                } }
                CVPixelBufferUnlockBaseAddress(image, .readOnly)
            }
            lock.withLock { bilder.append(Eintrag(pts: pts.seconds, sig: sig, vorschau: v, us: us)) }
        }
        if gelesen % 48 == 0 { VTDecompressionSessionWaitForAsynchronousFrames(session) }
    }
    VTDecompressionSessionFinishDelayedFrames(session)
    VTDecompressionSessionWaitForAsynchronousFrames(session)
    let folge = lock.withLock { bilder.sorted { $0.pts < $1.pts } }
    print(String(format: "Quelle %dx%d %@ ab %.1f s: %d Bilder dekodiert in %.1f s, Signatur %.0f us je Bild, ohne Signatur %d",
                 format.dimensions.width, format.dimensions.height, format.frameRate.map { String(format: "%.3f fps", $0) } ?? "?", ab,
                 folge.count, Date().timeIntervalSince(t0), folge.map(\.us).reduce(0, +) / Double(max(1, folge.count)),
                 folge.filter { $0.sig == nil }.count))
    if !vimageUs.isEmpty {
        let ok = vimageUs.filter { $0 >= 0 }
        let s = ok.sorted()
        print(String(format: "VIMAGE vImageScale_ARGB16F auf 128x72: %d Bilder, Mittel %.0f us, Median %.0f us, max %.0f us, Fehler %d",
                     ok.count, ok.reduce(0, +) / Double(max(1, ok.count)), s.isEmpty ? 0 : s[s.count / 2], s.last ?? 0, vimageUs.count - ok.count))
    }
    var erkennung = Schnitterkennung()
    var werte: [(i: Int, v: Bildvergleich, u: Schnitterkennung.Urteil, median: Float)] = []
    for i in 1..<max(1, folge.count) {
        let m = erkennung.median
        let u = erkennung.bewerte(folge[i - 1].sig, folge[i].sig)
        if let v = erkennung.letzterVergleich { werte.append((i, v, u, m)) }
    }
    let sortiert = werte.map(\.v.wert).sorted()
    func q(_ p: Double) -> Float { sortiert.isEmpty ? 0 : sortiert[min(sortiert.count - 1, Int(Double(sortiert.count) * p))] }
    print(String(format: "Werte je Paar: Median %.3f, 90 %% %.3f, 99 %% %.3f, max %.3f", q(0.5), q(0.9), q(0.99), sortiert.last ?? 0))
    let urteile = werte.filter { $0.u != .interpolieren }
    for w in urteile {
        print(String(format: "SCHNITT %-17@ %9.3f s  Wert %.3f (Median davor %.3f)  Histogramm %.3f  Bloecke %.3f  Helligkeit %.3f",
                     w.u.rawValue, folge[w.i].pts, w.v.wert, w.median, w.v.histogramm, w.v.bloecke, w.v.helligkeit))
    }
    let grenz = werte.filter { $0.u == .interpolieren }.sorted { $0.v.wert / max($0.median, 0.02) > $1.v.wert / max($1.median, 0.02) }.prefix(5)
    for w in grenz {
        print(String(format: "GRENZFALL interpoliert %9.3f s  Wert %.3f (Median davor %.3f, x%.1f)  Histogramm %.3f  Bloecke %.3f  Helligkeit %.3f",
                     folge[w.i].pts, w.v.wert, w.median, w.v.wert / max(w.median, 0.02), w.v.histogramm, w.v.bloecke, w.v.helligkeit))
    }
    print("ERGEBNIS schnitte=\(urteile.filter { $0.u == .schnitt }.count) helligkeitsspruenge=\(urteile.filter { $0.u == .helligkeitssprung }.count) nachlauf=\(urteile.filter { $0.u == .nachlauf }.count) paare=\(werte.count)")
    // Kontaktbogen: je Zeile altes und neues Bild, Schnitte zuerst, dann Grenzfaelle
    if let pfad = ProcessInfo.processInfo.environment["SCHNITTE_BILDER"] {
        let zeilen = Array(urteile.prefix(24)) + Array(grenz)
        guard !zeilen.isEmpty else { print("Kontaktbogen: nichts zu zeigen"); return }
        let rand = 4, kw = vw * 2 + rand * 3, kh = zeilen.count * (vh + rand) + rand
        var pix = [UInt8](repeating: 0, count: kw * kh * 4)
        func setze(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
            let o = (y * kw + x) * 4; pix[o] = r; pix[o + 1] = g; pix[o + 2] = b; pix[o + 3] = 255
        }
        for (z, w) in zeilen.enumerated() {
            let y0 = rand + z * (vh + rand)
            // Rand rot bei Schnitt, gelb bei Grenzfall
            let (r, g, b): (UInt8, UInt8, UInt8) = w.u == .interpolieren ? (200, 200, 0) : (200, 0, 0)
            for y in (y0 - 2)..<(y0 + vh + 2) where y >= 0 && y < kh { for x in 0..<kw where x < 2 || x >= kw - 2 { setze(x, y, r, g, b) } }
            for (k, e) in [folge[w.i - 1], folge[w.i]].enumerated() {
                let x0 = rand + k * (vw + rand)
                for y in 0..<vh { for x in 0..<vw { let l = e.vorschau[y * vw + x]; setze(x0 + x, y0 + y, l, l, l) } }
            }
        }
        let ctx = CGContext(data: &pix, width: kw, height: kh, bitsPerComponent: 8, bytesPerRow: kw * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let bild = ctx?.makeImage(), let ziel = CGImageDestinationCreateWithURL(URL(fileURLWithPath: pfad) as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(ziel, bild, nil)
            print(CGImageDestinationFinalize(ziel) ? "Kontaktbogen \(pfad): \(zeilen.count) Zeilen (rot Schnitt, gelb Grenzfall)" : "Kontaktbogen nicht geschrieben")
        }
    }
}

/// Dekodiert `samples` wie die Display-Layer (eigene Session, 10 Bit -> x420) und liefert (PTS, Bild) in PTS-Reihenfolge.
func referenzBilder(format: VideoFormat, samples: [CMSampleBuffer]) async throws -> [(CMTime, CVPixelBuffer)] {
    let tenBit = (format.configuration?.bitDepthLuma ?? 8) > 8
    var attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
    attrs[kCVPixelBufferPixelFormatTypeKey] = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    var session: VTDecompressionSession?
    let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format.formatDescription, decoderSpecification: nil,
                                          imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
    guard st == noErr, let session else { throw GlaettungFehler.decoder(st) }
    defer { VTDecompressionSessionInvalidate(session) }
    let lock = NSLock()
    nonisolated(unsafe) var out: [(CMTime, CVPixelBuffer)] = []
    for sb in samples {
        var info = VTDecodeInfoFlags()
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression], infoFlagsOut: &info) { status, _, image, pts, _ in
            guard status == noErr, let image else { return }
            lock.withLock { out.append((pts, image)) }
        }
    }
    VTDecompressionSessionFinishDelayedFrames(session)
    VTDecompressionSessionWaitForAsynchronousFrames(session)
    return lock.withLock { out.sorted { CMTimeCompare($0.0, $1.0) < 0 } }
}

/// Prozesswerte von aussen: CPU-Anteil und RSS aus `ps`, GPU-Auslastung aus `ioreg` (ohne sudo moeglich).
func prozesswerte() -> (cpu: Double, rssMB: Double, gpu: Int?) {
    func run(_ path: String, _ args: [String]) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
    let ps = run("/bin/ps", ["-o", "%cpu=,rss=", "-p", "\(ProcessInfo.processInfo.processIdentifier)"])
    let parts = ps.split(whereSeparator: { $0 == " " || $0 == "\n" }).compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
    let io = run("/usr/sbin/ioreg", ["-r", "-d", "1", "-w", "0", "-c", "IOAccelerator"])
    var gpu: Int?
    if let r = io.range(of: "\"Device Utilization %\"=") {
        gpu = Int(io[r.upperBound...].prefix { $0.isNumber })
    }
    return (parts.first ?? 0, (parts.count > 1 ? parts[1] : 0) / 1024, gpu)
}

/// Spike 7 live: PlaybackEngine ohne Fenster mit Glaettung; je Sekunde Ausgabebildrate (an den Renderer gereichte Bilder),
/// Wandler-Zahlen, CPU/GPU/Speicher. Der Renderer verbraucht die Bilder nach Takt des Synchronizers, auch ohne Fenster.
@MainActor
func glaettungLive(_ arg: String, wunsch: GlaettungsWunsch, seconds: Double) async throws {
    let engine = PlaybackEngine()
    let modus = wunsch.fest ?? .aus
    if wunsch == .automatisch {
        // Automatik wie in der App: Probe aus GLAETTUNG_PROBE (JSON von `glaettungsprobe echtzeit`) oder jetzt messen
        let probe: GlaettungsProbeErgebnis
        if let pfad = ProcessInfo.processInfo.environment["GLAETTUNG_PROBE"], let d = FileManager.default.contents(atPath: pfad),
           let p = try? JSONDecoder().decode(GlaettungsProbeErgebnis.self, from: d) {
            probe = p
        } else {
            print("Glaettungsprobe laeuft …")
            probe = await Task.detached { GlaettungsEchtzeitProbe.laufen() }.value
        }
        engine.automatik = GlaettungsAutomatik(probe: probe)
    } else {
        engine.glaettung = modus
    }
    engine.open(url: url(arg))
    func wait(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }
    for _ in 0..<600 where engine.state == .loading || engine.state == .idle { await wait(0.1) }
    if case let .failed(m) = engine.state { print("FEHLER \(m)"); return }
    print("Quelle: \(engine.tracks.first { $0.kind == "video" }?.detail ?? "?"); Glaettung gewuenscht=\(wunsch.rawValue) aktiv=\(engine.glaettungAktiv.rawValue)\(engine.glaettungProblem.map { " Problem: \($0)" } ?? "")")
    if let e = engine.glaettungEntscheidung { print("WAHL \(e.modus.rawValue) (\(e.automatisch ? "automatisch" : "fest")): \(e.grund)") }
    let basis = prozesswerte()
    print(String(format: "Vor dem Start: CPU %.0f%% RSS %.0f MB GPU %@", basis.cpu, basis.rssMB, basis.gpu.map(String.init) ?? "-"))
    engine.play()
    var last = await engine.diagnostics()
    var lastWall = Date()
    var fpsList: [Double] = [], cpuList: [Double] = [], gpuList: [Int] = [], rssMax = 0.0, fussMax = 0.0, fussListe: [Double] = []
    let ende = Date().addingTimeInterval(seconds)
    // GLAETTUNG_SPULEN=<sek>: nach 4 s dorthin spulen (prueft reset des Wandlers)
    let spulziel = ProcessInfo.processInfo.environment["GLAETTUNG_SPULEN"].flatMap(Double.init)
    var gespult = false
    // GLAETTUNG_WECHSEL=<sek>: nach so vielen Sekunden ueber die Weiche auf denselben Modus wechseln (ohne Neustart)
    let wechselNach = ProcessInfo.processInfo.environment["GLAETTUNG_WECHSEL"].flatMap(Double.init)
    var gewechselt = false
    print("  t[s]  Takt  Bilder/s  verspaetet  Renderer  Wandler: ms/Aufruf max  Latenz ms  zuSpaet  Fehler  wartend(A/P)  | CPU %  GPU %  RSS MB  Anzeige")
    while Date() < ende {
        await wait(1)
        if let z = spulziel, !gespult, Date().timeIntervalSince(lastWall) >= 0, fpsList.count >= 4 {
            gespult = true
            print("  SPULEN auf \(z) s")
            engine.seek(to: z)
        }
        if let w = wechselNach, !gewechselt, Double(fpsList.count) >= w {
            gewechselt = true
            print("  WECHSEL ueber die Weiche auf \(engine.glaettungAktiv.rawValue)")
            engine.glaettungWechselnZumTest(engine.glaettungAktiv)
        }
        let d = await engine.diagnostics()
        let now = Date()
        let dt = now.timeIntervalSince(lastWall)
        let fps = Double(d.videoEnqueued - last.videoEnqueued) / dt
        let pw = prozesswerte()
        if d.state == "playing", d.rate > 0 { fpsList.append(fps); cpuList.append(pw.cpu); if let g = pw.gpu { gpuList.append(g) } }
        rssMax = max(rssMax, pw.rssMB)
        // Fussabdruck (IOSurfaces zaehlen hier, im RSS nicht): Speichergrenze des Apple TV (Auftrag Engine 33)
        let fuss = BildratenWandler.fussabdruckMB
        fussMax = max(fussMax, fuss)
        if d.state == "playing" { fussListe.append(fuss) }
        let w = d.wandler
        print(String(format: "%6.1f  %4.2f  %7.1f  %9d  %-9@ %7.1f %6.1f  %9.0f  %7d  %6d  %5d/%-5d | %5.0f  %5@  %6.0f  %@ %@",
                     d.time, d.rate, fps, d.videoLate, d.videoRendererStatus, w?.prozessorMsMittel ?? 0, w?.prozessorMsMax ?? 0, w?.latenzMsMittel ?? 0,
                     w?.zuSpaet ?? 0, (w?.prozessorFehler ?? 0) + (w?.decoderFehler ?? 0), w?.wartendAusgabe ?? 0, w?.wartendPaare ?? 0,
                     pw.cpu, pw.gpu.map(String.init) ?? "-", pw.rssMB, d.displayedPixelFormat ?? "-", d.displayedTransfer ?? "-")
              + String(format: "  Fuss %.0f MB", fuss) + (d.glaettungRuht == true ? "  RUHT (Originalrate)" : ""))
        if let e = d.videoRendererError { print("  Renderer-Fehler: \(e)") }
        if let f = d.feederFailure { print("  Feeder: \(f)") }
        last = d; lastWall = now
        if d.state == "ended" { break }
    }
    let d = await engine.diagnostics()
    let w = d.wandler
    let fpsMittel = fpsList.isEmpty ? 0 : fpsList.reduce(0, +) / Double(fpsList.count)
    let cpuMittel = cpuList.isEmpty ? 0 : cpuList.reduce(0, +) / Double(cpuList.count)
    let gpuMittel = gpuList.isEmpty ? -1 : Double(gpuList.reduce(0, +)) / Double(gpuList.count)
    print(String(format: "ERGEBNIS %@ aktiv=%@ Bilder/s %.1f (Soll %.2f) verspaetet %d von %d CPU %.0f%% GPU %.0f%% RSS max %.0f MB | Wandler: eingereicht %d dekodiert %d raus %d (%d durch, %d zwischen) ms/Aufruf %.1f max %.1f Latenz %.0f ms max %.0f zuSpaet %d Fehler %d ohneReferenz %d Einrichtung %.0f ms Stalls %d",
                 modus.rawValue, engine.glaettungAktiv.rawValue, fpsMittel, w?.zielrate ?? 0, d.videoLate, d.videoEnqueued, cpuMittel, gpuMittel, rssMax,
                 w?.eingereicht ?? 0, w?.dekodiert ?? 0, w?.ausgegeben ?? 0, w?.durchgereicht ?? 0, w?.zwischenbilder ?? 0,
                 w?.prozessorMsMittel ?? 0, w?.prozessorMsMax ?? 0, w?.latenzMsMittel ?? 0, w?.latenzMsMax ?? 0, w?.zuSpaet ?? 0,
                 (w?.prozessorFehler ?? 0) + (w?.decoderFehler ?? 0), w?.referenzFehlt ?? 0, w?.einrichtungMs ?? 0, d.stalls))
    if let w {
        print("SCHNITTE erkannt \(w.schnitteErkannt) Helligkeitsspruenge \(w.helligkeitsspruenge) Nachlauf \(w.nachlauf) wiederholt \(w.wiederholt) interpoliert \(w.zwischenbilder) Signatur \(String(format: "%.0f", w.signaturUsMittel)) us ohne Signatur \(w.ohneSignatur)\(w.letzterSchnittS.map { String(format: " letzter bei %.3f s", $0) } ?? "")")
    }
    if let p = engine.glaettungProblem { print("PROBLEM \(p)") }
    if let f = w?.letzterFehler { print("LETZTER FEHLER \(f)") }
    let fussMittel = fussListe.isEmpty ? 0 : fussListe.reduce(0, +) / Double(fussListe.count)
    print(String(format: "SPEICHER Fussabdruck im Mittel %.0f MB, hoechstens %.0f MB", fussMittel, fussMax)
          + (w.map { w in
              " | Rahmen \(w.ausgabeGrenze) Bilder, Vorlauf \(Int(w.vorlaufMs)) ms, \(w.bildMB) MB je Bild; Quelle \(w.quelle ?? "-"), "
              + "Arbeitsgroesse \(w.arbeitsgroesse ?? "-"), Hochskalierung \(w.hochskalierung ?? "-"); je Paar mit Skalierung "
              + "\(w.msJePaarMitSkalierung.map { String(format: "%.1f", $0) } ?? "-") ms (Eingang \(w.eingangMsMittel), Hochskalieren \(w.kompaktMsMittel)); Halter "
              + w.speicher.halter.map { "\($0.name) \($0.anzahl) \(String(format: "%.0f", $0.mb))" }.joined(separator: ", ")
              + "; Pools " + w.speicher.pools.map { "\($0.name) \($0.anzahl) \(String(format: "%.0f", $0.mb))" }.joined(separator: ", ")
          } ?? ""))
    // Start und Spulen (Auftrag Engine 20, Punkt 3): je Start eine Zeile, dazu die Aufsetzvorgaenge und der Anlauf
    for st in d.wiedergabestart ?? [] {
        print("START " + st.kurz + String(format: " | bereit %@ Bild beim Renderer %@ Takt %@ Zwischenbild beim Renderer %@ Weg %@",
              st.bereitMs.map { String(format: "%.0f", $0) } ?? "-", st.erstesBildMs.map { String(format: "%.0f", $0) } ?? "-",
              st.spielenMs.map { String(format: "%.0f", $0) } ?? "-", st.paarEingereihtMs.map { String(format: "%.0f", $0) } ?? "-", st.weg))
        for a in st.aufsetzen {
            print(String(format: "  AUFSETZEN %@ %.1f s ab %.0f ms: Wandler %@ ms%@, Spulen %@ ms, Vorrat bei %@ ms", a.grund, a.zielS, a.beginnMs,
                         a.wandlerMs.map { String(format: "%.1f", $0) } ?? "-",
                         a.einrichtenMs.map { String(format: " (Einrichten %.0f ms%@)", $0, a.wandlerParallel == true ? ", neben dem Vorrat" : "") } ?? "",
                         a.spulenMs.map { String(format: "%.1f", $0) } ?? "-", a.vorratMs.map { String(format: "%.0f", $0) } ?? "-"))
        }
        if let l = st.anlauf {
            print(String(format: "  ANLAUF %@: %d versteckt, erstes dekodiert %@ ms, erste Ausgabe %@ ms, %d Quellbilder%@, erster Aufruf ab %@ ms %@ ms%@, erstes Zwischenbild %@ ms",
                         l.modus, l.versteckt, l.erstesDekodiertMs.map { String(format: "%.0f", $0) } ?? "-",
                         l.ersteAusgabeMs.map { String(format: "%.0f", $0) } ?? "-", l.quellbilder,
                         l.wartenAbMs.map { String(format: " (dann gewartet ab %.0f ms)", $0) } ?? "",
                         l.ersterAufrufBeginnMs.map { String(format: "%.0f", $0) } ?? "-", l.ersterAufrufMs.map { String(format: "%.1f", $0) } ?? "-",
                         l.ersterAufrufFehler.map { " (Fehler \($0))" } ?? "", l.erstesZwischenbildMs.map { String(format: "%.0f", $0) } ?? "-"))
        }
    }
    let wz = w ?? d.wandlerZuletzt
    print("RUHE ruht=\(d.glaettungRuht ?? false) Bilder in Ruhe \(wz?.ruheBilder ?? 0) Neustarts \(d.restartReasons) Protokoll \(d.glaettungProtokoll ?? [])"
          + (d.glaettungNetz.map { " Netz \($0.urteil) Rueckfaelle \($0.rueckfaelle) Wiederanlaeufe \($0.wiederanlaeufe)" } ?? ""))
    engine.close()
    await wait(0.3)
}

/// Glaettungsprobe der Automatik (wie die App beim ersten Start): je Modus und Groessenklasse ms je Bildpaar, Echtzeit,
/// 10 Bit; danach die Wahl fuer typische Quellen. JSON in die Datei aus GLAETTUNG_PROBE_JSON (fuer `glaettung … automatisch`).
func echtzeitProbe() {
    // GLAETTUNG_PROBE_MODI=niedrigeLatenz[,hoheQualitaet]: nur diese, in dieser Reihenfolge
    let nur = ProcessInfo.processInfo.environment["GLAETTUNG_PROBE_MODI"].map { $0.split(separator: ",").compactMap { Glaettung(rawValue: String($0)) } }
    let p = GlaettungsEchtzeitProbe.laufen(modi: nur)
    print("ECHTZEIT Geraet \(p.geraet) System \(p.system) Version \(p.version) Dauer \(p.dauerS) s vollstaendig=\(p.vollstaendig)")
    for e in p.eintraege {
        print("ECHTZEIT \(e.modus) \(e.klasse): lauffaehig=\(e.lauffaehig) echtzeit24=\(e.echtzeit24)"
              + " ms \(e.msMittel.map { String(format: "%.1f", $0) } ?? "-")/\(e.msMax.map { String(format: "%.1f", $0) } ?? "-")"
              + " Aufrufe \(e.aufrufe) Fehler \(e.fehler) Einrichtung \(e.einrichtungMs.map { "\(Int($0)) ms" } ?? "-")"
              + " Format \(e.pixelformat ?? "-") 10Bit=\(e.zehnBit)\(e.grund.map { " Grund: \($0)" } ?? "")")
    }
    let a = GlaettungsAutomatik(probe: p)
    for (name, q) in [("1080p24 SDR", GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976)),
                      ("1080p24 HDR10", GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976, hdr: true)),
                      ("2160p24 HDR10", GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: 23.976, hdr: true)),
                      ("576p25 DVD", GlaettungsQuelle(breite: 720, hoehe: 576, fps: 25))] {
        let w = a.wahl(q)
        print("WAHL \(name): \(w.modus.rawValue) (\(w.grund))")
    }
    if let pfad = ProcessInfo.processInfo.environment["GLAETTUNG_PROBE_JSON"] {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        try? enc.encode(p).write(to: URL(fileURLWithPath: pfad))
        print("JSON \(pfad)")
    }
}

/// Disc-Abbild (UDF oder ISO 9660, ueber FilmhortKern): Baum bis Tiefe 3 mit Groessen und Extents.
func abbild(_ arg: String, _ pfad: String?) async throws {
    let src = try ByteSources.make(for: url(arg))
    let t0 = Date()
    let p = try await AbbildFileProvider.open(src)
    print(p.description)
    func zeige(_ dir: String, _ tiefe: Int) async throws {
        guard let d = try await p.entry(dir) else { print("nicht gefunden: \(dir)"); return }
        for e in try await p.children(d).sorted(by: { $0.name < $1.name }) {
            let q = dir.isEmpty ? e.name : "\(dir)/\(e.name)"
            print("\(String(repeating: "  ", count: tiefe))\(e.name)\(e.istVerzeichnis ? "/" : " \(e.groesse) B, \(e.extents) Extents")")
            if e.istVerzeichnis && tiefe < 2 { try await zeige(q, tiefe + 1) }
        }
    }
    try await zeige(pfad ?? "", 0)
    print(String(format: "Verwaltung gelesen in %.2f s", Date().timeIntervalSince(t0)))
}

/// Ton-Zeitstempel wie der Feeder sie an den Renderer gibt: je Paket PTS und Dauer des erzeugten Puffers (komprimiert
/// aus Rahmenzahl und Format, DTS-Kern als PCM aus der Zahl der Abtastwerte). Zaehlt Luecken und Ueberlappungen zwischen
/// dem Ende eines Puffers und dem Anfang des naechsten (Auftrag Engine 9, Punkt 0: Knacken bei allen Filmen).
/// ENGINE_TONANSCHLUSS=0: PTS des Containers wie vor Engine-Sitzung 11 (zum Vergleich); sonst wie der Feeder.
func tonPTS(_ arg: String, spur: UInt64?, sekunden: Double) async throws {
    let mitAnschluss = ProcessInfo.processInfo.environment["ENGINE_TONANSCHLUSS"] != "0"
    var anschluss = TonAnschluss()
    let d = try await open(arg)
    let tracks = await d.tracks.filter { $0.kind == .audio }
    guard let t = tracks.first(where: { spur == nil || $0.number == spur }) else { print("keine Tonspur"); return }
    print("Spur #\(t.number) \(t.codecID) \(t.language)")
    var format: AudioFormat?
    var decoder: (any AudioPacketDecoder)?
    var vorigesEnde: Double?, pakete = 0, luecken = 0, ueberlappungen = 0, sprung = 0
    var abw: [Double: Int] = [:], groesste = 0.0, gezeigt = 0
    var jePuffer: [String: Int] = [:], rueckwaerts = 0, vorigePTS: CMTime?
    // ENGINE_TONWAV=<pfad>: dekodierten Ton (selbst dekodierte Spuren, etwa ENGINE_TONWEG=pcm) als WAV schreiben
    let wavPfad = ProcessInfo.processInfo.environment["ENGINE_TONWAV"]
    var wavWerte: [Float] = []
    let grenze = Nanoseconds.from(seconds: sekunden)
    while let p = try await d.nextPacket(), p.timestamp <= grenze {
        guard p.track == t.number else { continue }
        if format == nil { format = try AudioFormatFactory.make(for: t, firstFrame: p.frames.first) }
        var q = p
        if let make = format!.makeDecoder {
            if decoder == nil { decoder = make() }
            let pcm = decoder!.decode(p.frames)
            if pcm.isEmpty { continue }
            q.frames = [pcm]
            if wavPfad != nil { pcm.withUnsafeBytes { wavWerte.append(contentsOf: $0.bindMemory(to: Float.self)) } }
        }
        let cpts = SampleBufferFactory.time(p.timestamp)
        let sb = try SampleBufferFactory.audio(q, format: format!, pts: mitAnschluss ? anschluss.pts(fuer: cpts) : cpts)
        anschluss.gebaut(sb)
        let pts = sb.presentationTimeStamp.seconds, dauer = sb.duration.seconds
        // Spike AC-3 (d): Rahmen je Puffer und Dauer in Samples (AC-3: 1 Rahmen, 1536 Samples)
        let samples = Int((dauer * (format!.sampleRate)).rounded())
        jePuffer["\(CMSampleBufferGetNumSamples(sb)) Rahmen, \(samples) Samples", default: 0] += 1
        if let v = vorigePTS, CMTimeCompare(sb.presentationTimeStamp, v) <= 0 { rueckwaerts += 1 }
        vorigePTS = sb.presentationTimeStamp
        pakete += 1
        if let e = vorigesEnde {
            let ms = (pts - e) * 1000
            if abs(ms) > 50 { sprung += 1 } else if ms > 0.02 { luecken += 1 } else if ms < -0.02 { ueberlappungen += 1 }
            if abs(ms) <= 50 {
                abw[(ms * 100).rounded() / 100, default: 0] += 1
                groesste = max(groesste, abs(ms))
            }
            if abs(ms) > 0.02, gezeigt < 12 {
                gezeigt += 1
                print(String(format: "  Paket %d: PTS %.6f, Ende voriges %.6f, %@ %.3f ms (Dauer %.3f ms, %d Rahmen)", pakete, pts, e,
                             ms > 0 ? "Luecke" : "Ueberlappung", abs(ms), dauer * 1000, p.frames.count))
            }
        }
        vorigesEnde = pts + dauer
    }
    print(String(format: "Pakete %d, Luecken %d, Ueberlappungen %d (je > 0,02 ms), Spruenge > 50 ms %d, groesste Abweichung %.3f ms",
                 pakete, luecken, ueberlappungen, sprung, groesste))
    if mitAnschluss {
        print(String(format: "Anschluss: %d angeglichen (groesste Korrektur %.3f ms), %d echte Spruenge", anschluss.angeglichen,
                     anschluss.groessteKorrekturMs, anschluss.spruenge))
    }
    let haeufig = abw.sorted { $0.value > $1.value }.prefix(6).map { String(format: "%+.2f ms: %d", $0.key, $0.value) }
    print("Haeufigste Abstaende (Anfang - Ende voriges): " + haeufig.joined(separator: ", "))
    print("Puffer: " + jePuffer.sorted { $0.value > $1.value }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
          + ", PTS nicht steigend: \(rueckwaerts)")
    if let wavPfad, let f = format, !wavWerte.isEmpty {
        writeWAV(wavWerte, channels: f.channels, rate: Int(f.sampleRate), to: wavPfad)
        print("WAV: \(wavPfad) (\(wavWerte.count / f.channels) Samples), Knackmass \(knackMass(wavWerte, channels: f.channels).beschreibung)")
    }
}

/// Zwei WAV vergleichen (Verschiebung, SNR je Kanal, Knackmass beider)
func wavVergleich(_ a: String, _ b: String) {
    guard let x = WAVFile(url: URL(fileURLWithPath: a)), let y = WAVFile(url: URL(fileURLWithPath: b)), x.channels == y.channels else {
        print("WAV nicht lesbar oder Kanalzahl verschieden"); return
    }
    let (lag, snr, gain) = channelSNR(x.samples, y.samples, channels: x.channels, maxLag: 4096)
    print("Verschiebung \(lag) Samples, SNR " + snr.map { String(format: "%.1f", $0) }.joined(separator: "/") + " dB, Verstaerkung "
          + gain.map { String(format: "%.3f", $0) }.joined(separator: "/"))
    print("Knackmass \(a): \(knackMass(x.samples, channels: x.channels).beschreibung)")
    print("Knackmass \(b): \(knackMass(y.samples, channels: y.channels).beschreibung)")
}

let args = CommandLine.arguments
setvbuf(stdout, nil, _IOLBF, 0) // zeilenweise auch in Pipes, damit bei einem Absturz nichts verloren geht
// Messung des Vorauslesens: ENGINE_VORAUSLESEN=<bloecke> (0 = aus)
if let v = ProcessInfo.processInfo.environment["ENGINE_VORAUSLESEN"].flatMap(Int.init) { IOSettings.httpReadAheadBlocks = v }
do {
    switch (args.count > 1 ? args[1] : "", args.count) {
    case ("info", 3): try await info(args[2])
    case ("pakete", 3): try await packets(args[2])
    case ("spulen", 4): try await seek(args[2], Double(args[3]) ?? 0)
    case ("dekodieren", 3): try await decode(args[2])
    case ("vt", _): vt()
    case ("schnitte", 3...5):
        try await schnitte(args[2], ab: args.count > 3 ? Double(args[3]) ?? 0 : 0, anzahl: args.count > 4 ? Int(args[4]) ?? 1200 : 1200)
    case ("tongeraet", _):
        // Auftrag Engine 22, Punkt 4: Ton-Geraet pruefen (Sample-Zeit schreitet fort?), wie die Engine vor "ohne Ton"
        if let p = TonGeraetPruefer.standard() {
            // Stille ueber AVAudioEngine, damit das Geraet fuer diesen Prozess laeuft (wie waehrend der Wiedergabe); der
            // Start kann bei haengendem Tonsystem selbst blockieren, darum auf einem eigenen Thread mit Zeitgrenze
            let ton = AVAudioEngine()
            let quelle = AVAudioSourceNode { @Sendable _, _, _, liste in
                for b in UnsafeMutableAudioBufferListPointer(liste) { memset(b.mData, 0, Int(b.mDataByteSize)) }
                return noErr
            }
            ton.attach(quelle)
            ton.connect(quelle, to: ton.mainMixerNode, format: nil)
            let gestartet = OSAllocatedUnfairLock(initialState: false)
            Thread.detachNewThread { try? ton.start(); gestartet.withLock { $0 = true } }
            var gewartet = 0
            while !gestartet.withLock({ $0 }) && gewartet < 30 { try? await Task.sleep(for: .milliseconds(100)); gewartet += 1 }
            if !gestartet.withLock({ $0 }) { print("TONGERAET AVAudioEngine.start kam in 3 s nicht zurueck") }
            try? await Task.sleep(for: .milliseconds(300))
            let r = await p.pruefe(anlass: "engine-probe")
            ton.stop()
            print("TONGERAET \(r.befund.rawValue) Geraet \(r.geraet ?? "-") Samples \(r.samples.map { String(format: "%.0f", $0) } ?? "-") in \(r.dauerMs) ms")
        } else { print("TONGERAET unbekannt (nur am Mac)") }
    case ("glaettungsprobe", 3) where args[2] == "echtzeit": echtzeitProbe()
    case ("glaettungsprobe", _): for l in DecoderProbe.glaettungsProbe() { print("PROBE " + l) }
    case ("glaettung", 4), ("glaettung", 5):
        guard let w = GlaettungsWunsch(rawValue: args[3]) else { print("Modus: automatisch | aus | niedrigeLatenz | hoheQualitaet"); exit(2) }
        try await glaettungLive(args[2], wunsch: w, seconds: args.count > 4 ? Double(args[4]) ?? 10 : 10)
    case ("glaettung-offline", 4), ("glaettung-offline", 5):
        guard let m = Glaettung(rawValue: args[3]) else { print("Modus: niedrigeLatenz | hoheQualitaet"); exit(2) }
        try await glaettungOffline(args[2], modus: m, count: args.count > 4 ? Int(args[4]) ?? 48 : 48)
    case ("durchsatz", 3...5):
        try await durchsatz(args[2], sekunden: args.count > 3 ? Double(args[3]) ?? 20 : 20, ab: args.count > 4 ? Double(args[4]) ?? 0 : 0)
    case ("abspielen", 3): try await play(args[2], seconds: 4, seekTarget: 17.5)
    case ("abspielen", 4), ("abspielen", 5), ("abspielen", 6):
        try await play(args[2], seconds: Double(args[3]) ?? 4, seekTarget: args.count > 4 ? Double(args[4]) ?? 17.5 : 17.5,
                       after: args.count > 5 ? Double(args[5]) ?? 1.5 : 1.5)
    case ("tonpts", 3...5):
        try await tonPTS(args[2], spur: args.count > 3 ? UInt64(args[3]) : nil, sekunden: args.count > 4 ? Double(args[4]) ?? 60 : 60)
    case ("playlists", 3): try await playlists(args[2])
    case ("abbild", 3), ("abbild", 4): try await abbild(args[2], args.count > 3 ? args[3] : nil)
    case ("dts", 3), ("dts", 4): try dtsProbe(args[2], reference: args.count > 3 ? args[3] : nil)
    case ("wavvergleich", 4): wavVergleich(args[2], args[3])
    case ("zeitstrecken", 3), ("zeitstrecken", 4): try zeitstreckenProbe(args[2], sekunden: args.count > 3 ? Double(args[3]) ?? 30 : 30)
    case ("pgs", 3...5):
        try await pgs(args[2], track: args.count > 3 ? UInt64(args[3]) : nil, until: args.count > 4 ? Double(args[4]) ?? 1e9 : 1e9)
    default:
        print("Aufruf: engine-probe info|pakete|dekodieren|abspielen <datei|url|bdmv> | spulen <datei|url|bdmv> <sek> | abspielen <…> <sek> <ziel> | playlists <bdmv|abbild> | dts <datei.dts> [referenz.wav] | vt")
        exit(2)
    }
} catch {
    print("FEHLER: \(error)")
    exit(1)
}
