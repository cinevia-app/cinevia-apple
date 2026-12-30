import os
import AVFoundation
// Command-line tool for checking the engine on the Mac (numbers instead of images).
//
//   engine-probe info <file|url>           header, tracks, chapters, cues, format descriptions
//   engine-probe packets <file|url>        count all blocks (per track, keyframes, BlockGroups, lacing)
//   engine-probe seek <file|url> <s>       seeking via cues and the first packets after it
//   engine-probe decode <file|url>         VideoToolbox probe per video track (spike 1 / spike 3)
//   engine-probe vt                        VTIsHardwareDecodeSupported for the relevant codecs
//   engine-probe play <file|url> [s] [seek-target] [after-s]
//                                          PlaybackEngine without a window: play, seek, switch audio track
//   engine-probe throughput <file|url> [s] [from-s]
//                                          demuxer only, as fast as possible: MB/s, ms per MB without network waits (Engine 52)
//   engine-probe vc1 <file|url> [from-s] [frames]
//                                          the engine's VC-1 path without renderer: order and spacing of the frames, speed;
//                                          VC1_MD5=<file> writes the MD5 of every frame (yuv420p, like ffmpeg -f framemd5)
//   engine-probe playlists <bdmv-folder>   all MPLS with duration, items, chapters; main playlist marked
//   engine-probe pgs <file|url|bdmv> [track] [until-s]
//                                          decode PGS display sets (time, images, size, coverage)
//   engine-probe time_spans <x.wav> [s]    time-pitch algorithms at rate 1.0 against the input (spike AC-3)
//   engine-probe smoothing_probe [realtime] spike 7: capabilities of the VideoToolbox frame processor (PROBE lines);
//                                          realtime: the automatic mode's probe (REALTIME and CHOICE lines)
//   engine-probe smoothing-offline <file|url> <lowLatency|highQuality> [frames]
//                                          spike 7 without renderer: throughput, ms per call, PTS grid, color comparison
//   engine-probe cuts <file|url> [from-s] [frames]
//                                          smoothing cut detection on real material (without frame processor, also in the VM):
//                                          values per pair, detected cuts; CUTS_FRAMES=<file.png> contact sheet old|new
//   engine-probe smoothing <file|url> <automatic|off|lowLatency|highQuality> [s]
//                                          spike 7 live: PlaybackEngine with smoothing, per second frame rate, CPU, GPU, memory
//
// <file|url> may also be a Blu-ray folder (root with BDMV, for HTTP with "/" at the end) or an .mpls.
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
            s += " maxCLL=\(c.maxCLL.map(String.init) ?? "-") maxFALL=\(c.maxCase.map(String.init) ?? "-")"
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
        print("Blu-ray: playlist \(pl.name) (MPLS \(pl.version)), \(pl.items.count) PlayItems, \(pl.marks.count) marks")
        for (k, item) in pl.items.enumerated() {
            print("  Item \(k): Clip \(item.clip).\(item.codec) IN=\(item.inTime) OUT=\(item.outTime) (\(fmt(item.duration))) cc=\(item.connectionCondition) angles=\(item.angles)")
            for s in item.streams {
                print("    STN \(s.kind) PID 0x\(String(s.pid, radix: 16)) type 0x\(String(s.codingType, radix: 16)) \(s.language ?? "-") fmt=\(s.videoFormat.map(String.init) ?? "-")/\(s.frameRate.map(String.init) ?? "-") audio=\(s.audioPresentation.map(String.init) ?? "-")/\(s.samplingFrequency.map(String.init) ?? "-")")
            }
            if let ci = try await b.disc.clipInfo(item.clip) {
                let eps = ci.entryPoints.sorted { $0.key < $1.key }.map { "PID 0x\(String($0.key, radix: 16)): \($0.value.count) points, first \($0.value.prefix(3).map { "\($0.pts)@\($0.spn)" })" }
                print("    CLPI: \(ci.sourcePacketCount) packets, presentation \(ci.presentationStart.map(String.init) ?? "-")..\(ci.presentationEnd.map(String.init) ?? "-"), EP_map \(eps)")
            }
        }
    }
    if let t = d as? TransportStreamDemuxer {
        print("MPEG-TS: \(t.packetSize)-byte packets, time 0 = PTS \(await t.timeZero), stream types \(await t.streamTypes.sorted { $0.key < $1.key }.map { "PID \($0.key)=0x\(String($0.value, radix: 16))" })")
    }
    print("Info: TimestampScale=\(i.timestampScale) duration=\(fmt(i.duration)) title=\(i.title ?? "-") muxer=\(i.muxingApp ?? "-") / \(i.writingApp ?? "-")")
    for t in await d.tracks { print("Track " + describe(t)) }
    if let m = d as? MatroskaDemuxer {
        let cues = await m.cues
        print("Cues: \(cues.count) points, tracks \(Set(cues.map(\.track)).sorted()), first: \(cues.prefix(4).map { "\(fmt($0.time))@\($0.clusterOffset)" })")
    }
    for c in await d.chapters { print("Chapter \(c.uid): \(fmt(c.start)) - \(fmt(c.end)) \"\(c.title ?? "")\" (\(c.language ?? "-"))") }
    for t in await d.tracks {
        switch t.kind {
        case .video:
            do {
                let f = try VideoFormatFactory.make(for: t)
                print("Video format #\(t.number): codec=\(DecoderProbe.fourCC(f.codecType)) HDR=\(f.isHDR) color from: \(f.colourSource.rawValue); mastering from: \(f.masteringSource.rawValue); CLL from: \(f.lightLevelSource.rawValue)")
                if let dv = f.dolbyVision {
                    print("  \(dv.description): source \(dv.source.atomName) <\(hex(dv.source.data.prefix(5)))> el=\(dv.source.elPresent), output \(dv.output.map { "\($0.atomName) <\(hex($0.data.prefix(5)))>" } ?? "without Dolby Vision")")
                }
                if let c = f.configuration {
                    print("  Configuration: \(c.codec) NAL length=\(c.nalLengthSize) profile=\(c.profileIDC) level=\(c.levelIDC) bits=\(c.bitDepthLuma.map(String.init) ?? "-") NAL types=\(c.nalUnits.map(\.type))")
                }
                for (k, v) in f.extensions.sorted(by: { $0.key < $1.key }) where k != "SampleDescriptionExtensionAtoms" {
                    let value = (v as? Data).map { "<\(hex($0))>" } ?? "\(v)".replacingOccurrences(of: "\n", with: " ")
                    print("  \(k) = \(value)")
                }
            } catch { print("Video format #\(t.number): ERROR \(error)") }
        case .audio:
            do {
                guard AudioFormatFactory.isSupported(t) else { print("Audio #\(t.number): \(t.codecID) not playable"); break }
                let f = try AudioFormatFactory.make(for: t)
                print("Audio format #\(t.number): \(f.codecName) \(f.sampleRate) Hz \(f.channels) ch \(f.framesPerPacket) samples/packet")
            } catch { print("Audio format #\(t.number): ERROR \(error)") }
        default: break
        }
    }
    let io = await d.ioStatistics
    print("I/O: \(io.reads) reads, \(io.bytes) bytes")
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
        print("Track \(t): packets=\(s.packets) frames=\(s.frames) keyframes=\(s.keyframes) BlockGroups=\(s.groups) laced=\(s.laced) additions=\(s.additions) bytes=\(s.bytes) from \(fmt(s.first)) to \(fmt(s.last)) PTS backward jumps=\(s.nonMonotonic)")
    }
    let io = await d.ioStatistics
    let m = IOMeter.shared.snapshot
    print(String(format: "Duration %.2f s, I/O: %d reads, %lld bytes, waited %.0f ms (%d×), read ahead %d, used %d, cancelled %d",
                 Date().timeIntervalSince(start), io.reads, io.bytes, m.waitMs, m.waits, m.prefetchStarted, m.prefetchUsed, m.prefetchCancelled))
}

/// Task Engine 52: how fast does the engine demux this source, without renderer and without queues? Reads packets
/// for `seconds` as fast as possible (from `fromPoint` s) and prints per second MB/s of payload, ms of pure demux time per MB (without
/// waiting for the network) and network; at the end the total with the process CPU. Comparison: UHD Blu-ray needs 10-16 MB/s (up to 128 Mbit/s).
func throughput(_ arg: String, seconds: Double, fromPoint: Double) async throws {
    let d = try await open(arg)
    if fromPoint > 0 { _ = try await d.seek(to: Nanoseconds.from(seconds: fromPoint), track: nil) }
    let z = PlaybackCounter.shared
    let beginning = Date(), cpu0 = cpuSeconds()
    var bytes = 0, packets = 0, demuxNs: UInt64 = 0, waitNs: UInt64 = 0
    var sec = (bytes: 0, ns: UInt64(0), waitFor: UInt64(0), time: Date(), network: z.snapshot.preserved)
    while Date().timeIntervalSince(beginning) < seconds {
        let w0 = z.snapshot.readWaitNs, t0 = DispatchTime.now().uptimeNanoseconds
        guard let p = try await d.nextPacket() else { break }
        let dt = DispatchTime.now().uptimeNanoseconds - t0, dw = z.snapshot.readWaitNs - w0
        let n = p.frames.reduce(0) { $0 + $1.count }
        bytes += n; packets += 1; demuxNs += dt; waitNs += dw
        sec.bytes += n; sec.ns += dt; sec.waitFor += dw
        let el = Date().timeIntervalSince(sec.time)
        if el >= 1 {
            let mb = Double(sec.bytes) / 1_048_576
            let network = z.snapshot.preserved
            print(String(format: "THROUGHPUT %.0f s: %.2f MB/s payload, %.2f ms/MB pure, network wait %.0f ms, network received %.1f Mbit/s",
                         Date().timeIntervalSince(beginning), mb / el, mb > 0 ? Double(sec.ns - min(sec.ns, sec.waitFor)) / 1e6 / mb : 0,
                         Double(sec.waitFor) / 1e6, Double(network - sec.network) * 8 / 1e6 / el))
            sec = (0, 0, 0, Date(), network)
        }
    }
    let wall = Date().timeIntervalSince(beginning), mb = Double(bytes) / 1_048_576
    let cpu = (cpuSeconds() - cpu0) / wall * 100
    print(String(format: "THROUGHPUT TOTAL %.1f s: %d packets, %.1f MB payload = %.2f MB/s (%.0f Mbit/s), pure %.2f ms/MB, network wait %.0f ms, CPU %.0f %% of a core",
                 wall, packets, mb, mb / wall, mb * 8.388608 / wall, mb > 0 ? Double(demuxNs - min(demuxNs, waitNs)) / 1e6 / mb : 0,
                 Double(waitNs) / 1e6, cpu))
}

/// CPU time of the process (user + system) in seconds
func cpuSeconds() -> Double {
    var r = rusage()
    getrusage(RUSAGE_SELF, &r)
    return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
}

func seek(_ arg: String, _ seconds: Double) async throws {
    let d = try await open(arg)
    let video = await d.tracks.first { $0.kind == .video }
    let target = Nanoseconds.from(seconds: seconds)
    let landed = try await d.seek(to: target, track: video?.number)
    print("Target \(fmt(target)) -> cue \(fmt(landed))")
    var n = 0
    while n < 8, let p = try await d.nextPacket() {
        print("  Track \(p.track) \(fmt(p.timestamp)) key=\(p.isKeyframe) \(p.byteCount) B @\(p.offset)")
        n += 1
    }
}

func decode(_ arg: String) async throws {
    let probe = try await open(arg)
    for t in await probe.tracks where t.kind == .video {
        let d = try await open(arg)
        do {
            let (f, r) = try await DecoderProbe.run(demuxer: d, track: t)
            print("Track #\(t.number) \(r)")
            if let dv = f.dolbyVision {
                print("  \(dv.description) codec=\(DecoderProbe.fourCC(f.codecType))")
                if let s = f.sampleRewriter?.statsSnapshot {
                    print("  Rewriter: \(s.images) frames, RPU converted \(s.rpuConverted), dropped \(s.rpuDropped), enhancement layer discarded \(s.extensionDiscarded)\(s.lastError.map { ", last: \($0)" } ?? "")")
                }
            }
            print("  Attachments of the first frame: \(r.attachmentKeys.joined(separator: ", "))")
        } catch { print("Track #\(t.number) ERROR \(error)") }
    }
}

func vt() {
    let codecs: [(String, CMVideoCodecType)] = [("H.264", kCMVideoCodecType_H264), ("HEVC", kCMVideoCodecType_HEVC),
                                                ("MPEG-2", kCMVideoCodecType_MPEG2Video), ("MPEG-1", kCMVideoCodecType_MPEG1Video),
                                                ("MPEG-4 Part 2", kCMVideoCodecType_MPEG4Video), ("VP9", kCMVideoCodecType_VP9),
                                                ("AV1", kCMVideoCodecType_AV1)]
    for (name, c) in codecs { print("\(name): VTIsHardwareDecodeSupported=\(VTIsHardwareDecodeSupported(c))") }
    for (v, st) in DecoderProbe.mpegVariants() { print("Variant \(v): VTDecompressionSessionCreate=\(st) (\(DecoderProbe.name(of: st)))") }
}

func playlists(_ arg: String) async throws {
    // Folder (BDMV) or image (.img/.iso)
    var folder: ObjCBool = false
    let provider: any FileProvider = FileManager.default.fileExists(atPath: arg, isDirectory: &folder) && !folder.boolValue
        ? try await DiscImageFileProvider.open(ByteSources.make(for: url(arg))) : LocalFileProvider(root: URL(fileURLWithPath: arg))
    let disc = try await BlurayDisc.open(provider)
    let main = disc.mainPlaylist?.name
    for pl in disc.playlists {
        let clips = pl.items.map(\.clip).joined(separator: ",")
        let shown = pl.items.count > 6 ? String(clips.prefix(6 * 6)) + "…" : clips
        print("\(pl.name == main ? "*" : " ") \(pl.name) \(fmt(pl.duration)) unique=\(fmt(pl.uniqueDuration)) tracks=\(pl.trackCount) items=\(pl.items.count) chapters=\(pl.chapters.count) clips=\(shown)")
    }
}

func pgs(_ arg: String, track: UInt64?, until: Double) async throws {
    let d = try await open(arg)
    let subs = await d.tracks.filter { SubtitleText.isBitmap($0.codecID) }
    guard let t = subs.first(where: { track == nil || $0.number == track }) else { print("No PGS/VobSub track"); return }
    print("\(t.codecID == "S_VOBSUB" ? "VobSub" : "PGS") track #\(t.number) \(t.language)")
    let vob = t.codecID == "S_VOBSUB" ? VobSub.setup(t.codecPrivate) : nil
    var dec = PGSDecoder()
    var sets = 0, shown = 0, errors = 0, pixels = 0, badLines = 0, lines = 0, heights = 0
    let limit = Nanoseconds.from(seconds: until)
    let start = Date()
    while let p = try await d.nextPacket(), p.timestamp <= limit {
        guard p.track == t.number else { continue }
        if ProcessInfo.processInfo.environment["PGS_SEGMENTS"] != nil {
            for f in p.frames {
                var i = f.startIndex, segs: [String] = []
                while i + 3 <= f.endIndex {
                    let len = Int(f[i + 1]) << 8 | Int(f[i + 2])
                    segs.append("0x\(String(f[i], radix: 16))/\(len)")
                    i += 3 + len
                }
                print("  Packet \(fmt(p.timestamp)) \(f.count) B: \(segs.joined(separator: " "))\(i != f.endIndex ? " (remainder \(f.endIndex - i))" : "")")
            }
        }
        for f in p.frames {
            do {
                for set in try (vob.map { try VobSub.decode(f, time: p.timestamp, setup: $0) } ?? dec.feed(f, time: p.timestamp)) {
                    sets += 1
                    if !set.isClear { shown += 1 }
                    let desc = set.bitmaps.map { b -> String in
                        // Share of visible pixels (alpha > 0) as a plausibility check of the RLE decoding
                        let visible = stride(from: 3, to: b.rgba.count, by: 4).reduce(0) { $0 + (b.rgba[$1] > 0 ? 1 : 0) }
                        pixels += visible
                        badLines += b.rleBadLines; lines += b.rleLines; heights += b.height
                        return "[\(b.x),\(b.y) \(b.width)×\(b.height) visible \(visible * 100 / max(1, b.width * b.height))%\(b.isForced ? " forced" : "")]"
                    }
                    if let dir = ProcessInfo.processInfo.environment["PGS_PNG"], shown <= 3 {
                        for b in set.bitmaps { writePNG(b, to: URL(fileURLWithPath: dir).appendingPathComponent("pgs-\(sets)-\(b.objectID).png")) }
                    }
                    if sets <= 40 {
                        print("  \(fmt(set.time)) no. \(set.compositionNumber) state 0x\(String(set.compositionState, radix: 16)) \(set.videoWidth)×\(set.videoHeight) \(set.isClear ? "clear" : desc.joined(separator: " "))")
                    }
                }
            } catch { errors += 1; print("  ERROR \(fmt(p.timestamp)): \(error)") }
        }
    }
    print(String(format: "Display sets %d, with image %d, errors %d, visible pixels %d, RLE lines %d (expected %d, wrong length %d), %.1f s",
                 sets, shown, errors, pixels, lines, heights, badLines, Date().timeIntervalSince(start)))
}

/// Only for checking the RLE decoding (stored outside the repo)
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
    // Audio under load (run AG): ENGINE_BUFFERING=lokal|netz|last sets the buffering, ENGINE_SERVER_LOAD=1 like the app
    // under high server load; ENGINE_SHORT=1 prints per report only the audio buffer, underruns and network wait times
    let env = ProcessInfo.processInfo.environment
    switch env["ENGINE_BUFFERING"] {
    case "local": engine.bufferingProfileOverride = .local
    case "network": engine.bufferingProfileOverride = .network
    case "last": engine.bufferingProfileOverride = .networkUnderLoad
    default: break
    }
    if env["ENGINE_SERVER_LOAD"] == "1" { engine.serverUnderLoad = true }
    let short = env["ENGINE_SHORT"] == "1"
    // Task Engine 52: ENGINE_HLS=<url> plays via AVPlayer/HLS (proxy), <file|url> is the fallback
    engine.open(url: url(arg), hls: env["ENGINE_HLS"].flatMap(URL.init(string:)))
    if env["ENGINE_HLS"] != nil {
        Task { @MainActor in
            while true {
                try? await Task.sleep(for: .seconds(1))
                print(String(format: "HLS t=%.2f state %@ buffering %@ player %@ duration %.2f chapters %d format %@ audio %@ | %@", engine.currentTime,
                             "\(engine.state)", engine.isBuffering ? "yes" : "no", engine.hlsPlayer == nil ? "-" : "AVPlayer", engine.duration,
                             engine.chapters.count, engine.videoFormat.map { "\($0.codecType)" } ?? "-",
                             engine.tracks.filter { $0.kind == "audio" }.map { "\($0.number) \($0.language)" }.joined(separator: ","),
                             (await engine.diagnostics()).hls ?? "-"))
            }
        }
    }
    // Task Engine 52: ENGINE_METRICS=1 prints the playback metrics every second (like the log `playback`)
    if env["ENGINE_METRICS"] == "1" {
        Task { @MainActor in
            var last: PlaybackMetrics?
            while true {
                try? await Task.sleep(for: .milliseconds(250))
                if let m = engine.measuredValues, m != last { last = m; print("METRICS " + m.line) }
            }
        }
    }
    func report(_ label: String) async {
        let d = await engine.diagnostics()
        if short {
            let a = d.audioBuffer, io = d.io
            print(String(format: "%@: t=%.1f %@ lead %.2f audio %.2f (renderer %.2f) underruns %d late %d (max %.0f ms) buffering %d flushed %d broken %d | network %d waits %.0f ms (longest %.0f) in 60 s",
                         label, d.time, d.buffering ? "BUFFERING" : d.state, d.ahead ?? -1, a?.seconds ?? -1, a?.rendererSeconds ?? -1,
                         a?.underruns ?? 0, a?.late ?? 0, a?.lateMaxMs ?? 0, a?.bufferingStops ?? 0, a?.autoFlushes ?? 0,
                         d.audioBroken, io?.waitsLastMinute ?? 0, io?.waitMsLastMinute ?? 0, io?.longestWaitMsLastMinute ?? 0)
                  + " | interventions " + (d.audioRegulation?.line ?? "-"))
            return
        }
        let json = try! JSONEncoder().encode(d)
        print("\(label): \(String(decoding: json, as: UTF8.self))")
    }
    func wait(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }
    for _ in 0..<1200 where engine.state == .loading || engine.state == .idle { await wait(0.1) }
    await wait(0.5)
    print("Tracks: " + engine.tracks.map { "#\($0.number) \($0.kind) \($0.codec) \($0.language) playable=\($0.isPlayable) \($0.detail)" }.joined(separator: " | "))
    await report("ready")
    if let sub = engine.tracks.first(where: { $0.kind == "subtitle" }) {
        engine.selectSubtitleTrack(sub.number)
        print("Subtitles: #\(sub.number) \(sub.codec) \(sub.language)")
        // Log changes of the visible text with the synchronizer's clock
        Task { @MainActor in
            var last: String?
            while true {
                if engine.subtitleText != last {
                    last = engine.subtitleText
                    let t = await engine.diagnostics().time
                    print(String(format: "SUBTITLE %.3f s: ", t) + (last.map { "\"\($0)\"" } ?? "-"))
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }
    // ENGINE_RATE=<0.5…2>, ENGINE_VOLUME=<0…1>
    if let r = ProcessInfo.processInfo.environment["ENGINE_RATE"].flatMap(Float.init) { engine.setPlaybackRate(r) }
    if let v = ProcessInfo.processInfo.environment["ENGINE_VOLUME"].flatMap(Float.init) { engine.volume = v }
    engine.play()
    let step = seconds > 10 ? 5 : 1
    for i in stride(from: step, through: Int(seconds), by: step) { await wait(Double(step)); await report("t+\(i)s") }
    engine.seek(to: seekTarget)
    if after > 1.5 {
        for i in 1...Int(after) { await wait(1); await report("Spulziel+\(i)s") }
    } else {
        await wait(1.5)
    }
    await report("after seeking to \(seekTarget)")
    if let other = engine.tracks.first(where: { $0.kind == "audio" && $0.number != engine.selectedAudioTrack && $0.isPlayable }) {
        engine.selectAudioTrack(other.number)
        await wait(1.5)
        await report("audio track #\(other.number)")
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

// MARK: - Spike 7: smoothing without renderer (numbers per frame) and comparison with the normal decoder path

/// Mean values of the channels of a pixel buffer (RGhA: R,G,B as half float 0…1; 420v/x420: Y,Cb,Cr normalized 0…1),
/// every 8th pixel in every 8th row.
func means(_ pb: CVPixelBuffer) -> [Double] {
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
                // 10 bits in the upper bits of a 16-bit word
                sum[0] += Double(ry[x] >> 6) / 1023; sum[1] += Double(rc[(x / 2) * 2] >> 6) / 1023; sum[2] += Double(rc[(x / 2) * 2 + 1] >> 6) / 1023; n += 1
            }
        }
    default:
        return []
    }
    return n > 0 ? sum.map { $0 / n } : []
}

func color(_ pb: CVPixelBuffer) -> String {
    func a(_ k: CFString) -> String { (CVBufferCopyAttachment(pb, k, nil) as? String).map { $0.replacingOccurrences(of: "ITU_R_", with: "").replacingOccurrences(of: "SMPTE_ST_", with: "") } ?? "-" }
    let m = CVBufferCopyAttachment(pb, kCVImageBufferMasteringDisplayColorVolumeKey, nil) != nil
    let c = CVBufferCopyAttachment(pb, kCVImageBufferContentLightLevelInfoKey, nil) != nil
    return "\(DecoderProbe.fourCC(CVPixelBufferGetPixelFormatType(pb))) \(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb)) P=\(a(kCVImageBufferColorPrimariesKey)) T=\(a(kCVImageBufferTransferFunctionKey)) M=\(a(kCVImageBufferYCbCrMatrixKey)) Mastering=\(m) CLL=\(c)"
}

func f3(_ v: [Double]) -> String { v.map { String(format: "%.4f", $0) }.joined(separator: "/") }

/// Largest absolute difference per channel between two RGhA buffers (every 4th pixel)
func maxDifferenceRGhA(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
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

/// Spike 7 without renderer: N compressed frames through the converter, count the output, times, color attachments; then
/// the same frames through a normal VTDecompressionSession (x420 like the display layer) as a comparison.
func smoothingOffline(_ arg: String, mode: Smoothing, count: Int) async throws {
    let d = try await open(arg)
    guard let t = await d.tracks.first(where: { $0.kind == .video }) else { print("No video track"); return }
    let format = try VideoFormatFactory.make(for: t)
    var samples: [CMSampleBuffer] = []
    while samples.count < count, let p = try await d.nextPacket() {
        guard p.track == t.number else { continue }
        samples.append(try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: t.defaultDuration))
    }
    print("Source: \(format.dimensions.width)x\(format.dimensions.height) \(format.frameRate.map { String(format: "%.3f fps", $0) } ?? "?") HDR=\(format.isHDR) \(samples.count) frames; smoothing available: lowLatency=\(FrameRateConverter.available(.lowLatency)) highQuality=\(FrameRateConverter.available(.highQuality))")
    let t0 = Date()
    let w = try FrameRateConverter(format: format, mode: mode)
    print(String(format: "Setup %.0f ms: decoder->%@, output %@, target %.3f fps", Date().timeIntervalSince(t0) * 1000,
                 w.statsSnapshot.decoderFormat, w.statsSnapshot.outputFormat, w.statsSnapshot.targetRate))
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
    let duration = Date().timeIntervalSince(t1)
    let s = w.statsSnapshot
    print(String(format: "Throughput: %d frames in, %d out (%d passed through, %d interpolated frames) in %.2f s = %.1f output frames/s (real time needs %.2f)",
                 s.submitted, s.emitted, s.passedThrough, s.interpolatedFrames, duration, Double(s.emitted) / duration, s.targetRate))
    print(String(format: "Processor: %d calls, %d errors, %.1f ms per call (max %.1f); latency %.0f ms (max %.0f); decoded %d, decoder errors %d, too late %d%@",
                 s.processorCalls, s.processorErrors, s.processorMsMean, s.processorMsMax, s.latencyMsMean, s.latencyMsMax, s.decoded, s.decoderErrors, s.tooLate,
                 s.lastError.map { " last error: \($0)" } ?? ""))
    // Check the PTS sequence
    var mono = true, last = CMTime.invalid, gaps: [Double] = []
    for o in outputs {
        let p = o.presentationTimeStamp
        if last.isValid { if CMTimeCompare(p, last) <= 0 { mono = false }; gaps.append(p.seconds - last.seconds) }
        last = p
    }
    let gmin = gaps.min() ?? 0, gmax = gaps.max() ?? 0
    if ProcessInfo.processInfo.environment["SMOOTHING_PTS"] != nil {
        print("Source PTS: " + samples.map { String(format: "%.4f", $0.presentationTimeStamp.seconds) }.joined(separator: " "))
        print("Output PTS: " + outputs.map { String(format: "%.4f", $0.presentationTimeStamp.seconds) }.joined(separator: " "))
    }
    print(String(format: "Output PTS: monotonic=%@ interval %.4f…%.4f s (expected %.4f), first %@", mono ? "yes" : "NO", gmin, gmax, s.targetFrameDuration,
                 outputs.prefix(6).map { String(format: "%.4f", $0.presentationTimeStamp.seconds) }.joined(separator: " ")))
    if let first = outputs.first, let pb = CMSampleBufferGetImageBuffer(first) { print("First output frame: \(color(pb))") }
    let zw = outputs.compactMap { o -> CVPixelBuffer? in
        guard let pb = CMSampleBufferGetImageBuffer(o) else { return nil }
        return CVPixelBufferGetPixelFormatType(pb) != 0 ? pb : nil
    }
    _ = zw
    // Comparison with the normal path: the same frames with a separate session in the display layer's format (x420 or 420v)
    let reference = try await referenceFrames(format: format, samples: samples)
    print("Reference (normal path): \(reference.count) frames, first: \(reference.first.map { color($0.1) } ?? "-")")
    // Passed-through output frames have the same PTS as a source frame; interpolated frames lie in between.
    let refByPTS = Dictionary(reference.map { (Int64(($0.0.seconds * 1e6).rounded()), $0.1) }, uniquingKeysWith: { a, _ in a })
    var wasShown = 0
    var pixelTransfer: VTPixelTransferSession?
    VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &pixelTransfer)
    for o in outputs where wasShown < 10 {
        guard let pb = CMSampleBufferGetImageBuffer(o) else { continue }
        let key = Int64((o.presentationTimeStamp.seconds * 1e6).rounded())
        let mw = means(pb)
        if let ref = refByPTS[key] {
            var comparison = ""
            if let pt = pixelTransfer, CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_64RGBAHalf {
                var conv: CVPixelBuffer?
                CVPixelBufferCreate(kCFAllocatorDefault, CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), kCVPixelFormatType_64RGBAHalf,
                                    [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &conv)
                if let conv, VTPixelTransferSessionTransferImage(pt, from: ref, to: conv) == noErr {
                    comparison = String(format: " | reference->RGhA %@ maxDiff %.4f", f3(means(conv)), maxDifferenceRGhA(pb, conv))
                }
            } else {
                comparison = " | reference \(f3(means(ref)))"
            }
            print(String(format: "  %.4f passed through  %@%@", o.presentationTimeStamp.seconds, f3(mw), comparison))
        } else {
            print(String(format: "  %.4f interpolated frame  %@", o.presentationTimeStamp.seconds, f3(mw)))
        }
        wasShown += 1
    }
    // Interpolated frames must lie between their neighbors (no color jump): mean per channel against min/max of the neighbors
    var outside = 0, checked = 0
    for (i, o) in outputs.enumerated() where i > 0 && i + 1 < outputs.count {
        let key = Int64((o.presentationTimeStamp.seconds * 1e6).rounded())
        guard refByPTS[key] == nil, let pb = CMSampleBufferGetImageBuffer(o),
              let va = CMSampleBufferGetImageBuffer(outputs[i - 1]), let vb = CMSampleBufferGetImageBuffer(outputs[i + 1]) else { continue }
        let m = means(pb), a = means(va), b = means(vb)
        guard m.count == 3, a.count == 3, b.count == 3 else { continue }
        checked += 1
        for k in 0..<3 where m[k] < min(a[k], b[k]) - 0.01 || m[k] > max(a[k], b[k]) + 0.01 { outside += 1; break }
    }
    print("Interpolated frames checked: \(checked), mean outside the neighbors (>0.01): \(outside)")
    w.invalidate()
}

// MARK: - Cut detection on real material

/// Decodes `count` frames from `fromPoint` seconds (own session, luma like the converter), builds signatures and runs the
/// smoothing cut detection over the pairs in presentation order. Prints the distribution of the values,
/// every verdict except "interpolate" and the five highest values that did not count as a cut (borderline cases).
/// CUTS_FRAMES=<file.png>: contact sheet with the old and the new frame per cut and per borderline case.
func cutDetector(_ arg: String, fromPoint: Double, count: Int) async throws {
    let d = try await open(arg)
    guard let t = await d.tracks.first(where: { $0.kind == .video }) else { print("No video track"); return }
    let format = try VideoFormatFactory.make(for: t)
    if fromPoint > 0 { _ = try await d.seek(to: Nanoseconds.from(seconds: fromPoint), track: t.number) }
    let tenBit = (format.configuration?.bitDepthLuma ?? 8) > 8
    var attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
    attrs[kCVPixelBufferPixelFormatTypeKey] = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    // CUTS_FORMAT=RGhA: like the converter in highQuality (half-float RGBA instead of the luma plane)
    let rgha = ProcessInfo.processInfo.environment["CUTS_FORMAT"] == "RGhA"
    let vimageComparison = ProcessInfo.processInfo.environment["CUTS_VIMAGE"] == "1"
    nonisolated(unsafe) var vimageUs: [Double] = []
    if rgha { attrs[kCVPixelBufferPixelFormatTypeKey] = kCVPixelFormatType_64RGBAHalf }
    print("Format \(rgha ? "RGhA" : (tenBit ? "x420" : "420v"))")
    var session: VTDecompressionSession?
    let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format.formatDescription, decoderSpecification: nil,
                                          imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
    guard st == noErr, let session else { throw SmoothingError.decoder(st) }
    defer { VTDecompressionSessionInvalidate(session) }
    struct Entry { var pts: Double; var sig: FrameSignature?; var preview: [UInt8]; var us: Double }
    let vw = 160, vh = 90
    let lock = NSLock()
    nonisolated(unsafe) var images: [Entry] = []
    var read = 0
    let t0 = Date()
    while read < count, let p = try await d.nextPacket() {
        guard p.track == t.number else { continue }
        let sb = try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: t.defaultDuration)
        read += 1
        var info = VTDecodeInfoFlags()
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression], infoFlagsOut: &info) { status, _, image, pts, _ in
            guard status == noErr, let image else { return }
            let a = DispatchTime.now().uptimeNanoseconds
            let sig = FrameSignature.off(image)
            let us = Double(DispatchTime.now().uptimeNanoseconds - a) / 1000
            // CUTS_VIMAGE=1 (RGhA only): scale the same frame down to 128x72 with vImageScale_ARGB16F, for comparison
            if vimageComparison, CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_64RGBAHalf {
                let v0 = DispatchTime.now().uptimeNanoseconds
                CVPixelBufferLockBaseAddress(image, .readOnly)
                var source = vImage_Buffer(data: CVPixelBufferGetBaseAddress(image), height: vImagePixelCount(CVPixelBufferGetHeight(image)),
                                           width: vImagePixelCount(CVPixelBufferGetWidth(image)), rowBytes: CVPixelBufferGetBytesPerRow(image))
                var small = [UInt16](repeating: 0, count: 128 * 72 * 4)
                let e = small.withUnsafeMutableBytes { k -> vImage_Error in
                    var target = vImage_Buffer(data: k.baseAddress, height: 72, width: 128, rowBytes: 128 * 8)
                    return vImageScale_ARGB16F(&source, &target, nil, vImage_Flags(kvImageNoFlags))
                }
                CVPixelBufferUnlockBaseAddress(image, .readOnly)
                let vus = Double(DispatchTime.now().uptimeNanoseconds - v0) / 1000
                lock.withLock { vimageUs.append(e == kvImageNoError ? vus : -1) }
            }
            // small preview from the luma plane for the contact sheet
            var v = [UInt8](repeating: 0, count: vw * vh)
            if CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess, let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) {
                let b = CVPixelBufferGetWidthOfPlane(image, 0), h = CVPixelBufferGetHeightOfPlane(image, 0)
                let line = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
                let wide = line >= b * 2
                for y in 0..<vh { for x in 0..<vw {
                    let sx = x * b / vw, sy = y * h / vh
                    v[y * vw + x] = wide ? UInt8(base.assumingMemoryBound(to: UInt16.self)[sy * line / 2 + sx] >> 8)
                                          : base.assumingMemoryBound(to: UInt8.self)[sy * line + sx]
                } }
                CVPixelBufferUnlockBaseAddress(image, .readOnly)
            }
            lock.withLock { images.append(Entry(pts: pts.seconds, sig: sig, preview: v, us: us)) }
        }
        if read % 48 == 0 { VTDecompressionSessionWaitForAsynchronousFrames(session) }
    }
    VTDecompressionSessionFinishDelayedFrames(session)
    VTDecompressionSessionWaitForAsynchronousFrames(session)
    let episode = lock.withLock { images.sorted { $0.pts < $1.pts } }
    print(String(format: "Source %dx%d %@ from %.1f s: %d frames decoded in %.1f s, signature %.0f us per frame, without signature %d",
                 format.dimensions.width, format.dimensions.height, format.frameRate.map { String(format: "%.3f fps", $0) } ?? "?", fromPoint,
                 episode.count, Date().timeIntervalSince(t0), episode.map(\.us).reduce(0, +) / Double(max(1, episode.count)),
                 episode.filter { $0.sig == nil }.count))
    if !vimageUs.isEmpty {
        let ok = vimageUs.filter { $0 >= 0 }
        let s = ok.sorted()
        print(String(format: "VIMAGE vImageScale_ARGB16F to 128x72: %d frames, mean %.0f us, median %.0f us, max %.0f us, errors %d",
                     ok.count, ok.reduce(0, +) / Double(max(1, ok.count)), s.isEmpty ? 0 : s[s.count / 2], s.last ?? 0, vimageUs.count - ok.count))
    }
    var detection = CutDetector()
    var values: [(i: Int, v: FrameComparison, u: CutDetector.Verdict, median: Float)] = []
    for i in 1..<max(1, episode.count) {
        let m = detection.median
        let u = detection.assess(episode[i - 1].sig, episode[i].sig)
        if let v = detection.lastComparison { values.append((i, v, u, m)) }
    }
    let sorted = values.map(\.v.value).sorted()
    func q(_ p: Double) -> Float { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
    print(String(format: "Values per pair: median %.3f, 90 %% %.3f, 99 %% %.3f, max %.3f", q(0.5), q(0.9), q(0.99), sorted.last ?? 0))
    let verdicts = values.filter { $0.u != .interpolate }
    for w in verdicts {
        print(String(format: "CUT %-17@ %9.3f s  value %.3f (median before %.3f)  histogram %.3f  blocks %.3f  brightness %.3f",
                     w.u.rawValue, episode[w.i].pts, w.v.value, w.median, w.v.histogram, w.v.blocks, w.v.brightness))
    }
    let borderline = values.filter { $0.u == .interpolate }.sorted { $0.v.value / max($0.median, 0.02) > $1.v.value / max($1.median, 0.02) }.prefix(5)
    for w in borderline {
        print(String(format: "BORDERLINE interpolated %9.3f s  value %.3f (median before %.3f, x%.1f)  histogram %.3f  blocks %.3f  brightness %.3f",
                     episode[w.i].pts, w.v.value, w.median, w.v.value / max(w.median, 0.02), w.v.histogram, w.v.blocks, w.v.brightness))
    }
    print("RESULT cuts=\(verdicts.filter { $0.u == .cut }.count) helligkeitsspruenge=\(verdicts.filter { $0.u == .brightnessJump }.count) nachlauf=\(verdicts.filter { $0.u == .tail }.count) paare=\(values.count)")
    // Contact sheet: per row the old and the new frame, cuts first, then borderline cases
    if let path = ProcessInfo.processInfo.environment["CUTS_FRAMES"] {
        let lines = Array(verdicts.prefix(24)) + Array(borderline)
        guard !lines.isEmpty else { print("Contact sheet: nothing to show"); return }
        let rand = 4, kw = vw * 2 + rand * 3, kh = lines.count * (vh + rand) + rand
        var pix = [UInt8](repeating: 0, count: kw * kh * 4)
        func set(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
            let o = (y * kw + x) * 4; pix[o] = r; pix[o + 1] = g; pix[o + 2] = b; pix[o + 3] = 255
        }
        for (z, w) in lines.enumerated() {
            let y0 = rand + z * (vh + rand)
            // Border red for a cut, yellow for a borderline case
            let (r, g, b): (UInt8, UInt8, UInt8) = w.u == .interpolate ? (200, 200, 0) : (200, 0, 0)
            for y in (y0 - 2)..<(y0 + vh + 2) where y >= 0 && y < kh { for x in 0..<kw where x < 2 || x >= kw - 2 { set(x, y, r, g, b) } }
            for (k, e) in [episode[w.i - 1], episode[w.i]].enumerated() {
                let x0 = rand + k * (vw + rand)
                for y in 0..<vh { for x in 0..<vw { let l = e.preview[y * vw + x]; set(x0 + x, y0 + y, l, l, l) } }
            }
        }
        let ctx = CGContext(data: &pix, width: kw, height: kh, bitsPerComponent: 8, bytesPerRow: kw * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let image = ctx?.makeImage(), let target = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(target, image, nil)
            print(CGImageDestinationFinalize(target) ? "Contact sheet \(path): \(lines.count) rows (red cut, yellow borderline)" : "Contact sheet not written")
        }
    }
}

/// Decodes `samples` like the display layer (own session, 10 bits -> x420) and returns (PTS, frame) in PTS order.
func referenceFrames(format: VideoFormat, samples: [CMSampleBuffer]) async throws -> [(CMTime, CVPixelBuffer)] {
    let tenBit = (format.configuration?.bitDepthLuma ?? 8) > 8
    var attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
    attrs[kCVPixelBufferPixelFormatTypeKey] = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    var session: VTDecompressionSession?
    let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format.formatDescription, decoderSpecification: nil,
                                          imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
    guard st == noErr, let session else { throw SmoothingError.decoder(st) }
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

/// Process values from outside: CPU share and RSS from `ps`, GPU utilization from `ioreg` (possible without sudo).
func processMetrics() -> (cpu: Double, rssMB: Double, gpu: Int?) {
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

/// Spike 7 live: PlaybackEngine without a window with smoothing; per second the output frame rate (frames handed to the renderer),
/// converter numbers, CPU/GPU/memory. The renderer consumes the frames by the synchronizer's clock, even without a window.
@MainActor
func smoothingLive(_ arg: String, wish: SmoothingPreference, seconds: Double) async throws {
    let engine = PlaybackEngine()
    let mode = wish.fixed ?? .off
    if wish == .automatic {
        // Automatic like in the app: probe from SMOOTHING_PROBE (JSON from `smoothing_probe realtime`, SMOOTHING_PROBE_JSON) or measure now
        let probe: SmoothingProbeResult
        if let path = ProcessInfo.processInfo.environment["SMOOTHING_PROBE"], let d = FileManager.default.contents(atPath: path),
           let p = try? JSONDecoder().decode(SmoothingProbeResult.self, from: d) {
            probe = p
        } else {
            print("Smoothing probe running …")
            probe = await Task.detached { SmoothingRealtimeProbe.runLoop() }.value
        }
        engine.autoSmoothing = AutoSmoothing(probe: probe)
    } else {
        engine.smoothing = mode
    }
    engine.open(url: url(arg))
    func wait(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }
    for _ in 0..<600 where engine.state == .loading || engine.state == .idle { await wait(0.1) }
    if case let .failed(m) = engine.state { print("ERROR \(m)"); return }
    print("Source: \(engine.tracks.first { $0.kind == "video" }?.detail ?? "?"); smoothing requested=\(wish.rawValue) active=\(engine.activeSmoothing.rawValue)\(engine.smoothingProblem.map { " problem: \($0)" } ?? "")")
    if let e = engine.smoothingDecision { print("CHOICE \(e.mode.rawValue) (\(e.automatic ? "automatic" : "fixed")): \(e.reason)") }
    let base = processMetrics()
    print(String(format: "Before start: CPU %.0f%% RSS %.0f MB GPU %@", base.cpu, base.rssMB, base.gpu.map(String.init) ?? "-"))
    engine.play()
    var last = await engine.diagnostics()
    var lastWall = Date()
    var fpsList: [Double] = [], cpuList: [Double] = [], gpuList: [Int] = [], rssMax = 0.0, footprintMax = 0.0, footprintList: [Double] = []
    let end = Date().addingTimeInterval(seconds)
    // SMOOTHING_SEEK=<sek>: seek there after 4 s (checks the converter reset)
    let envSeekTarget = ProcessInfo.processInfo.environment["SMOOTHING_SEEK"].flatMap(Double.init)
    var seeked = false
    // SMOOTHING_SWITCH=<sek>: after this many seconds switch via the switch-over to the same mode (without restart)
    let switchAfter = ProcessInfo.processInfo.environment["SMOOTHING_SWITCH"].flatMap(Double.init)
    var switched = false
    print("  t[s]  clock  frames/s  late  renderer  converter: ms/call max  latency ms  tooLate  errors  pending(O/P)  | CPU %  GPU %  RSS MB  display")
    while Date() < end {
        await wait(1)
        if let z = envSeekTarget, !seeked, Date().timeIntervalSince(lastWall) >= 0, fpsList.count >= 4 {
            seeked = true
            print("  SEEK to \(z) s")
            engine.seek(to: z)
        }
        if let w = switchAfter, !switched, Double(fpsList.count) >= w {
            switched = true
            print("  SWITCH via the switch-over to \(engine.activeSmoothing.rawValue)")
            engine.switchSmoothingForTesting(engine.activeSmoothing)
        }
        let d = await engine.diagnostics()
        let now = Date()
        let dt = now.timeIntervalSince(lastWall)
        let fps = Double(d.videoEnqueued - last.videoEnqueued) / dt
        let pw = processMetrics()
        if d.state == "playing", d.rate > 0 { fpsList.append(fps); cpuList.append(pw.cpu); if let g = pw.gpu { gpuList.append(g) } }
        rssMax = max(rssMax, pw.rssMB)
        // Footprint (IOSurfaces count here, not in the RSS): memory limit of the Apple TV (task Engine 33)
        let fuss = FrameRateConverter.currentFootprintMB
        footprintMax = max(footprintMax, fuss)
        if d.state == "playing" { footprintList.append(fuss) }
        let w = d.converter
        print(String(format: "%6.1f  %4.2f  %7.1f  %9d  %-9@ %7.1f %6.1f  %9.0f  %7d  %6d  %5d/%-5d | %5.0f  %5@  %6.0f  %@ %@",
                     d.time, d.rate, fps, d.videoLate, d.videoRendererStatus, w?.processorMsMean ?? 0, w?.processorMsMax ?? 0, w?.latencyMsMean ?? 0,
                     w?.tooLate ?? 0, (w?.processorErrors ?? 0) + (w?.decoderErrors ?? 0), w?.pendingOutput ?? 0, w?.pendingPairs ?? 0,
                     pw.cpu, pw.gpu.map(String.init) ?? "-", pw.rssMB, d.displayedPixelFormat ?? "-", d.displayedTransfer ?? "-")
              + String(format: "  footprint %.0f MB", fuss) + (d.smoothingIdle == true ? "  IDLE (original rate)" : ""))
        if let e = d.videoRendererError { print("  Renderer error: \(e)") }
        if let f = d.feederFailure { print("  Feeder: \(f)") }
        last = d; lastWall = now
        if d.state == "ended" { break }
    }
    let d = await engine.diagnostics()
    let w = d.converter
    let fpsMean = fpsList.isEmpty ? 0 : fpsList.reduce(0, +) / Double(fpsList.count)
    let cpuMean = cpuList.isEmpty ? 0 : cpuList.reduce(0, +) / Double(cpuList.count)
    let gpuMean = gpuList.isEmpty ? -1 : Double(gpuList.reduce(0, +)) / Double(gpuList.count)
    print(String(format: "RESULT %@ active=%@ frames/s %.1f (expected %.2f) late %d of %d CPU %.0f%% GPU %.0f%% RSS max %.0f MB | converter: submitted %d decoded %d out %d (%d through, %d between) ms/call %.1f max %.1f latency %.0f ms max %.0f tooLate %d errors %d withoutReference %d setup %.0f ms stalls %d",
                 mode.rawValue, engine.activeSmoothing.rawValue, fpsMean, w?.targetRate ?? 0, d.videoLate, d.videoEnqueued, cpuMean, gpuMean, rssMax,
                 w?.submitted ?? 0, w?.decoded ?? 0, w?.emitted ?? 0, w?.passedThrough ?? 0, w?.interpolatedFrames ?? 0,
                 w?.processorMsMean ?? 0, w?.processorMsMax ?? 0, w?.latencyMsMean ?? 0, w?.latencyMsMax ?? 0, w?.tooLate ?? 0,
                 (w?.processorErrors ?? 0) + (w?.decoderErrors ?? 0), w?.referenceMissing ?? 0, w?.setupDurationMs ?? 0, d.stalls))
    if let w {
        print("CUTS detected \(w.cutsDetected) brightness jumps \(w.brightnessJumps) after-run \(w.tail) repeated \(w.retried) interpolated \(w.interpolatedFrames) signature \(String(format: "%.0f", w.signatureUsMean)) us without signature \(w.withoutSignature)\(w.lastCutS.map { String(format: " last at %.3f s", $0) } ?? "")")
    }
    if let p = engine.smoothingProblem { print("PROBLEM \(p)") }
    if let f = w?.lastError { print("LAST ERROR \(f)") }
    let footprintMean = footprintList.isEmpty ? 0 : footprintList.reduce(0, +) / Double(footprintList.count)
    print(String(format: "MEMORY footprint mean %.0f MB, at most %.0f MB", footprintMean, footprintMax)
          + (w.map { w in
              " | frame limit \(w.outputLimit) frames, preroll \(Int(w.prerollMs)) ms, \(w.frameMB) MB per frame; source \(w.source ?? "-"), "
              + "working size \(w.workingSize ?? "-"), upscaling \(w.upscaling ?? "-"); per pair with scaling "
              + "\(w.msPerPairWithScaling.map { String(format: "%.1f", $0) } ?? "-") ms (input \(w.inputMsMean), upscale \(w.compactMsMean)); holders "
              + w.memory.holders.map { "\($0.name) \($0.count) \(String(format: "%.0f", $0.mb))" }.joined(separator: ", ")
              + "; Pools " + w.memory.pools.map { "\($0.name) \($0.count) \(String(format: "%.0f", $0.mb))" }.joined(separator: ", ")
          } ?? ""))
    // Start and seeking (task Engine 20, item 3): one line per start, plus the re-setup operations and the startup
    for st in d.playbackStarts ?? [] {
        print("START " + st.short + String(format: " | ready %@ frame at renderer %@ clock %@ interpolated frame at renderer %@ path %@",
              st.readyMs.map { String(format: "%.0f", $0) } ?? "-", st.firstFrameMs.map { String(format: "%.0f", $0) } ?? "-",
              st.playMs.map { String(format: "%.0f", $0) } ?? "-", st.pairQueuedMs.map { String(format: "%.0f", $0) } ?? "-", st.method))
        for a in st.resumes {
            print(String(format: "  RESETUP %@ %.1f s from %.0f ms: converter %@ ms%@, seek %@ ms, buffer at %@ ms", a.reason, a.targetS, a.beginMs,
                         a.converterMs.map { String(format: "%.1f", $0) } ?? "-",
                         a.setupMs.map { String(format: " (setup %.0f ms%@)", $0, a.converterParallel == true ? ", alongside the buffer" : "") } ?? "",
                         a.seekMs.map { String(format: "%.1f", $0) } ?? "-", a.reserveMs.map { String(format: "%.0f", $0) } ?? "-"))
        }
        if let l = st.warmup {
            print(String(format: "  STARTUP %@: %d hidden, first decoded %@ ms, first output %@ ms, %d source frames%@, first call from %@ ms %@ ms%@, first interpolated frame %@ ms",
                         l.mode, l.hidden, l.firstDecodedMs.map { String(format: "%.0f", $0) } ?? "-",
                         l.firstOutputMs.map { String(format: "%.0f", $0) } ?? "-", l.sourceFrames,
                         l.waitStartMs.map { String(format: " (then waited from %.0f ms)", $0) } ?? "",
                         l.firstCallStartMs.map { String(format: "%.0f", $0) } ?? "-", l.firstCallMs.map { String(format: "%.1f", $0) } ?? "-",
                         l.firstCallError.map { " (error \($0))" } ?? "", l.firstInterpolatedFrameMs.map { String(format: "%.0f", $0) } ?? "-"))
        }
    }
    let wz = w ?? d.lastConverter
    print("IDLE idle=\(d.smoothingIdle ?? false) frames while idle \(wz?.idleFrames ?? 0) restarts \(d.restartReasons) log \(d.smoothingLog ?? [])"
          + (d.smoothingSafetyNet.map { " safety net \($0.verdict) fallbacks \($0.fallbacks) restarts \($0.restarts)" } ?? ""))
    engine.close()
    await wait(0.3)
}

/// Smoothing probe of the automatic mode (like the app at first launch): per mode and size class ms per frame pair, real time,
/// 10 bits; then the choice for typical sources. JSON into the file from SMOOTHING_PROBE_JSON (for `smoothing … automatic`).
func realtimeProbe() {
    // SMOOTHING_PROBE_MODES=lowLatency[,highQuality]: only these, in this order
    let only = ProcessInfo.processInfo.environment["SMOOTHING_PROBE_MODES"].map { $0.split(separator: ",").compactMap { Smoothing(rawValue: String($0)) } }
    let p = SmoothingRealtimeProbe.runLoop(modes: only)
    print("REALTIME device \(p.device) system \(p.system) version \(p.version) duration \(p.durationS) s complete=\(p.complete)")
    for e in p.items {
        print("REALTIME \(e.mode) \(e.resolutionClass): runnable=\(e.isRunnable) realtime24=\(e.realtime24)"
              + " ms \(e.msMean.map { String(format: "%.1f", $0) } ?? "-")/\(e.msMax.map { String(format: "%.1f", $0) } ?? "-")"
              + " calls \(e.calls) errors \(e.failure) setup \(e.setupDurationMs.map { "\(Int($0)) ms" } ?? "-")"
              + " format \(e.pixelFormat ?? "-") 10bit=\(e.tenBit)\(e.reason.map { " reason: \($0)" } ?? "")")
    }
    let a = AutoSmoothing(probe: p)
    for (name, q) in [("1080p24 SDR", SmoothingSource(width: 1920, height: 1080, fps: 23.976)),
                      ("1080p24 HDR10", SmoothingSource(width: 1920, height: 1080, fps: 23.976, hdr: true)),
                      ("2160p24 HDR10", SmoothingSource(width: 3840, height: 2160, fps: 23.976, hdr: true)),
                      ("576p25 DVD", SmoothingSource(width: 720, height: 576, fps: 25))] {
        let w = a.choice(q)
        print("CHOICE \(name): \(w.mode.rawValue) (\(w.reason))")
    }
    if let path = ProcessInfo.processInfo.environment["SMOOTHING_PROBE_JSON"] {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        try? enc.encode(p).write(to: URL(fileURLWithPath: path))
        print("JSON \(path)")
    }
}

/// Disc image (UDF or ISO 9660, via CineviaCore): tree down to depth 3 with sizes and extents.
func discImage(_ arg: String, _ path: String?) async throws {
    let src = try ByteSources.make(for: url(arg))
    let t0 = Date()
    let p = try await DiscImageFileProvider.open(src)
    print(p.description)
    func show(_ dir: String, _ depth: Int) async throws {
        guard let d = try await p.entry(dir) else { print("not found: \(dir)"); return }
        for e in try await p.children(d).sorted(by: { $0.name < $1.name }) {
            let q = dir.isEmpty ? e.name : "\(dir)/\(e.name)"
            print("\(String(repeating: "  ", count: depth))\(e.name)\(e.isDirectory ? "/" : " \(e.size) B, \(e.extents) extents")")
            if e.isDirectory && depth < 2 { try await show(q, depth + 1) }
        }
    }
    try await show(path ?? "", 0)
    print(String(format: "Management data read in %.2f s", Date().timeIntervalSince(t0)))
}

/// Audio timestamps as the feeder gives them to the renderer: per packet PTS and duration of the generated buffer (compressed
/// from frame count and format, DTS core as PCM from the number of samples). Counts gaps and overlaps between
/// the end of one buffer and the start of the next (task Engine 9, item 0: crackling in all movies).
/// ENGINE_AUDIO_CONNECTION=0: container PTS as before engine session 11 (for comparison); otherwise like the feeder.
func audioPTS(_ arg: String, track: UInt64?, seconds: Double) async throws {
    let withAudioHookup = ProcessInfo.processInfo.environment["ENGINE_AUDIO_CONNECTION"] != "0"
    var connector = AudioContinuity()
    let d = try await open(arg)
    let tracks = await d.tracks.filter { $0.kind == .audio }
    guard let t = tracks.first(where: { track == nil || $0.number == track }) else { print("no audio track"); return }
    print("Track #\(t.number) \(t.codecID) \(t.language)")
    var format: AudioFormat?
    var decoder: (any AudioPacketDecoder)?
    var previousEnd: Double?, packets = 0, gapList = 0, overlapCount = 0, sprung = 0
    var deviations: [Double: Int] = [:], largest = 0.0, wasShown = 0
    var perBuffer: [String: Int] = [:], backwardsCount = 0, previousPTS: CMTime?
    // ENGINE_AUDIO_WAV=<pfad>: write decoded audio (self-decoded tracks, e.g. ENGINE_AUDIO_PATH=pcm) as WAV
    let wavPath = ProcessInfo.processInfo.environment["ENGINE_AUDIO_WAV"]
    var wavValues: [Float] = []
    let limit = Nanoseconds.from(seconds: seconds)
    while let p = try await d.nextPacket(), p.timestamp <= limit {
        guard p.track == t.number else { continue }
        if format == nil { format = try AudioFormatFactory.make(for: t, firstFrame: p.frames.first) }
        var q = p
        if let make = format!.makeDecoder {
            if decoder == nil { decoder = make() }
            let pcm = decoder!.decode(p.frames)
            if pcm.isEmpty { continue }
            q.frames = [pcm]
            if wavPath != nil { pcm.withUnsafeBytes { wavValues.append(contentsOf: $0.bindMemory(to: Float.self)) } }
        }
        let cpts = SampleBufferFactory.time(p.timestamp)
        let sb = try SampleBufferFactory.audio(q, format: format!, pts: withAudioHookup ? connector.pts(forValue: cpts) : cpts)
        connector.built(sb)
        let pts = sb.presentationTimeStamp.seconds, duration = sb.duration.seconds
        // Spike AC-3 (d): frames per buffer and duration in samples (AC-3: 1 frame, 1536 samples)
        let samples = Int((duration * (format!.sampleRate)).rounded())
        perBuffer["\(CMSampleBufferGetNumSamples(sb)) frames, \(samples) samples", default: 0] += 1
        if let v = previousPTS, CMTimeCompare(sb.presentationTimeStamp, v) <= 0 { backwardsCount += 1 }
        previousPTS = sb.presentationTimeStamp
        packets += 1
        if let e = previousEnd {
            let ms = (pts - e) * 1000
            if abs(ms) > 50 { sprung += 1 } else if ms > 0.02 { gapList += 1 } else if ms < -0.02 { overlapCount += 1 }
            if abs(ms) <= 50 {
                deviations[(ms * 100).rounded() / 100, default: 0] += 1
                largest = max(largest, abs(ms))
            }
            if abs(ms) > 0.02, wasShown < 12 {
                wasShown += 1
                print(String(format: "  Packet %d: PTS %.6f, end of previous %.6f, %@ %.3f ms (duration %.3f ms, %d frames)", packets, pts, e,
                             ms > 0 ? "gap" : "overlap", abs(ms), duration * 1000, p.frames.count))
            }
        }
        previousEnd = pts + duration
    }
    print(String(format: "Packets %d, gaps %d, overlaps %d (each > 0.02 ms), jumps > 50 ms %d, largest deviation %.3f ms",
                 packets, gapList, overlapCount, sprung, largest))
    if withAudioHookup {
        print(String(format: "Connector: %d retimed (largest correction %.3f ms), %d real jumps", connector.retimed,
                     connector.largestCorrectionMs, connector.jumps))
    }
    let isFrequent = deviations.sorted { $0.value > $1.value }.prefix(6).map { String(format: "%+.2f ms: %d", $0.key, $0.value) }
    print("Most frequent intervals (start - end of previous): " + isFrequent.joined(separator: ", "))
    print("Buffers: " + perBuffer.sorted { $0.value > $1.value }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
          + ", PTS not increasing: \(backwardsCount)")
    if let wavPath, let f = format, !wavValues.isEmpty {
        writeWAV(wavValues, channels: f.channels, rate: Int(f.sampleRate), to: wavPath)
        print("WAV: \(wavPath) (\(wavValues.count / f.channels) samples), crackle measure \(crackleMeasure(wavValues, channels: f.channels).description)")
    }
}

/// Compare two WAVs (shift, SNR per channel, crackle measure of both)
func compareWav(_ a: String, _ b: String) {
    guard let x = WAVFile(url: URL(fileURLWithPath: a)), let y = WAVFile(url: URL(fileURLWithPath: b)), x.channels == y.channels else {
        print("WAV not readable or channel count differs"); return
    }
    let (lag, snr, gain) = channelSNR(x.samples, y.samples, channels: x.channels, maxLag: 4096)
    print("Shift \(lag) samples, SNR " + snr.map { String(format: "%.1f", $0) }.joined(separator: "/") + " dB, gain "
          + gain.map { String(format: "%.3f", $0) }.joined(separator: "/"))
    print("Crackle measure \(a): \(crackleMeasure(x.samples, channels: x.channels).description)")
    print("Crackle measure \(b): \(crackleMeasure(y.samples, channels: y.channels).description)")
}

let args = CommandLine.arguments
setvbuf(stdout, nil, _IOLBF, 0) // line-buffered also in pipes, so that nothing is lost on a crash
// Measuring the read-ahead: ENGINE_READ_AHEAD=<blocks> (0 = off)
if let v = ProcessInfo.processInfo.environment["ENGINE_READ_AHEAD"].flatMap(Int.init) { IOSettings.httpReadAheadBlocks = v }
do {
    switch (args.count > 1 ? args[1] : "", args.count) {
    case ("info", 3): try await info(args[2])
    case ("packets", 3): try await packets(args[2])
    case ("seek", 4): try await seek(args[2], Double(args[3]) ?? 0)
    case ("decode", 3): try await decode(args[2])
    case ("vt", _): vt()
    case ("cuts", 3...5):
        try await cutDetector(args[2], fromPoint: args.count > 3 ? Double(args[3]) ?? 0 : 0, count: args.count > 4 ? Int(args[4]) ?? 1200 : 1200)
    case ("audio_device", _):
        // Task Engine 22, item 4: check the audio device (does the sample time advance?), like the engine before "without audio"
        if let p = AudioDeviceChecker.standard() {
            // Silence via AVAudioEngine so that the device runs for this process (as during playback); the
            // start can itself block with a hanging audio system, so on its own thread with a time limit
            let audio = AVAudioEngine()
            let source = AVAudioSourceNode { @Sendable _, _, _, list in
                for b in UnsafeMutableAudioBufferListPointer(list) { memset(b.mData, 0, Int(b.mDataByteSize)) }
                return noErr
            }
            audio.attach(source)
            audio.connect(source, to: audio.mainMixerNode, format: nil)
            let started = OSAllocatedUnfairLock(initialState: false)
            Thread.detachNewThread { try? audio.start(); started.withLock { $0 = true } }
            var waited = 0
            while !started.withLock({ $0 }) && waited < 30 { try? await Task.sleep(for: .milliseconds(100)); waited += 1 }
            if !started.withLock({ $0 }) { print("AUDIODEVICE AVAudioEngine.start did not return within 3 s") }
            try? await Task.sleep(for: .milliseconds(300))
            let r = await p.check(occasion: "engine-probe")
            audio.stop()
            print("AUDIODEVICE \(r.finding.rawValue) device \(r.device ?? "-") samples \(r.samples.map { String(format: "%.0f", $0) } ?? "-") in \(r.durationMs) ms")
        } else { print("AUDIODEVICE unknown (Mac only)") }
    case ("smoothing_probe", 3) where args[2] == "realtime": realtimeProbe()
    case ("smoothing_probe", _): for l in DecoderProbe.smoothingProbe() { print("PROBE " + l) }
    case ("smoothing", 4), ("smoothing", 5):
        guard let w = SmoothingPreference(rawValue: args[3]) else { print("Mode: automatic | off | lowLatency | highQuality"); exit(2) }
        try await smoothingLive(args[2], wish: w, seconds: args.count > 4 ? Double(args[4]) ?? 10 : 10)
    case ("smoothing-offline", 4), ("smoothing-offline", 5):
        guard let m = Smoothing(rawValue: args[3]) else { print("Mode: lowLatency | highQuality"); exit(2) }
        try await smoothingOffline(args[2], mode: m, count: args.count > 4 ? Int(args[4]) ?? 48 : 48)
    case ("throughput", 3...5):
        try await throughput(args[2], seconds: args.count > 3 ? Double(args[3]) ?? 20 : 20, fromPoint: args.count > 4 ? Double(args[4]) ?? 0 : 0)
    case ("play", 3): try await play(args[2], seconds: 4, seekTarget: 17.5)
    case ("play", 4), ("play", 5), ("play", 6):
        try await play(args[2], seconds: Double(args[3]) ?? 4, seekTarget: args.count > 4 ? Double(args[4]) ?? 17.5 : 17.5,
                       after: args.count > 5 ? Double(args[5]) ?? 1.5 : 1.5)
    case ("audio_pts", 3...5):
        try await audioPTS(args[2], track: args.count > 3 ? UInt64(args[3]) : nil, seconds: args.count > 4 ? Double(args[4]) ?? 60 : 60)
    case ("vc1", 3...5):
        try await vc1Path(args[2], fromPoint: args.count > 3 ? Double(args[3]) ?? 0 : 0, count: args.count > 4 ? Int(args[4]) ?? 1000 : 1000)
    case ("playlists", 3): try await playlists(args[2])
    case ("disc_image", 3), ("disc_image", 4): try await discImage(args[2], args.count > 3 ? args[3] : nil)
    case ("dts", 3), ("dts", 4): try dtsProbe(args[2], reference: args.count > 3 ? args[3] : nil)
    case ("wav_comparison", 4): compareWav(args[2], args[3])
    case ("time_spans", 3), ("time_spans", 4): try timeSpanProbe(args[2], seconds: args.count > 3 ? Double(args[3]) ?? 30 : 30)
    case ("pgs", 3...5):
        try await pgs(args[2], track: args.count > 3 ? UInt64(args[3]) : nil, until: args.count > 4 ? Double(args[4]) ?? 1e9 : 1e9)
    default:
        print("Usage: engine-probe info|packets|decode|play <file|url|bdmv> | seek <file|url|bdmv> <s> | play <…> <s> <target> | playlists <bdmv|disc_image> | dts <file.dts> [reference.wav] | vt (more in the header of main.swift)")
        exit(2)
    }
} catch {
    print("ERROR: \(error)")
    exit(1)
}
