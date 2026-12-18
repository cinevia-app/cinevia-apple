import CoreMedia
import CineviaEngine
import CineviaControl
import Foundation
import VideoToolbox

/// Launch arguments for tests without user interaction (Simulator: `xcrun simctl launch --console-pty <device> <bundle> …`):
///
///   -open <path|url>       open and play a file or URL
///   -diagnose              print the engine's state as a JSON line every second ("DIAGNOSE {…}")
///   -hud                   diagnostics overlay during playback on (this launch only; DiagnosticsHUD.swift)
///   -profile-picker an|off "Who's watching?" card at launch (default: on, off with test arguments; Profiles.swift)
///   -hud-pixel             tvOS: also the pixel count per display tick in the HUD (aliased at 24 Hz output)
///   -display-switch-replay tvOS Simulator: after setting the display criteria, report a switch as on the
///                          device (start, end after 2.9 s; DisplayMode.swift)
///   -sequence              after opening: play, seek, switch audio track, pause (like engine-probe play)
///   -seek-target <s>       target for seeking in -sequence (default 17.5)
///   -subtitle <nr>         select a subtitle track after opening (track number as in DIAGNOSE/track list)
///   -decode-probe <path>   VTDecompressionSession probe per video track (Spike 1 / Spike 3), output "PROBE …"
///   -smoothing-probe       capabilities of the VideoToolbox frame processor (Spike 7), output "PROBE …"
///   -smoothing <mode>      motion smoothing for this launch: automatic | off | lowLatency | highQuality
///   -smoothing-probe-new   re-measure the automatic mode's probe at launch (otherwise only on first launch and after an OS update)
///   -smoothing-hdr-8bit    test mode only: HDR from 2160p also with the 8-bit processor at working size (visual check,
///                          originals stay 10 bit; Apple TV only knows lowLatency in 420v)
///   -remote-control-badge off  test mode only: do not show the "Remote control active" badge (recordings)
///   -control-port <n>      Debug only: control on, HTTP on 127.0.0.1:<n> (with -control-lan HTTPS on <n>+1)
///   -control-token <t>     Debug only: token with role manage, only in memory (nothing in the keychain)
///   -control-lan           Debug only: additionally HTTPS in the LAN with Bonjour
///   -server <address>      Debug only: library server (https://host:port) with -server-token, only in memory
///   -server-token <t>      Debug only: token from the server (`token create … --permissions read,play`)
///   -server-pin <spki>     Debug only: key fingerprint (Base64); without it the first one seen applies
///   -library-search <t>    search titles, output "LIBRARY …"
///   -title <id>            load a title (versions, playability per track, "TITLE …") and play it; -file <id> picks
///                          the version, otherwise the negotiation ("TITLE choice …"), -from <s> the start position (otherwise the
///                          state from the server); -storage-location <id> reads from exactly this location (location switch check)
///   -version-picker-check  Debug only: self-check of the version selection, output "CHECK version selection …"
///   -series-check          Debug only: self-check of the series and the Continue Watching row, "CHECK series …"
///   -catalog-whole         library via the full catalog instead of GET /series (fallback, for comparison), "CATALOG …"
///   -audio off               Debug and Release test only: test mode without audio (no audio renderer, no AudioQueue, no
///                          access to the audio system; clock from the synchronizer), for smoothing runs on a
///                          device with a broken audio system; at runtime `app.audio_off` (device test notes)
///   -setup-hints an|off    show setup hints (card "Match frame rate and HDR") by themselves; default
///                          on, off in the control's test mode (-control-port/-token) (Setup.swift)
///
///   -diag.play <title> / -diag.page <page> / -diag.log 1 / -diag.frames <s> …  Debug and Release test only:
///                          measurement run without people (DiagnosticsRun.swift, device test notes section 2a)
///
/// <path|url> may be a file, an .mpls or a Blu-ray folder (via HTTP with "/" at the end).
@MainActor
enum LaunchArguments {
    static func value(_ name: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    static func isSet(_ name: String) -> Bool { ProcessInfo.processInfo.arguments.contains(name) }

    static func url(_ s: String) -> URL {
        if let u = URL(string: s), u.scheme != nil { return u }
        return URL(fileURLWithPath: s)
    }

    /// `-audio off` (Debug and Release test only): test mode without audio from the start. Always false in the Release build.
    /// Tile style of the library on tvOS: since finding 16 the default is the simple style (only enlarged, white border;
    /// run W on the Apple TV 3.7 ms/s stutter time versus 14.2 with the system's card effect `.card`). `-tile-style
    /// card` (Debug and Release test only) turns the card effect back on for comparison; always simple in Release.
    static var useSimpleTiles: Bool {
        #if DEBUG || TESTMODE
        value("-tile-style") != "card"
        #else
        true
        #endif
    }

    static var audioOff: Bool {
        #if DEBUG || TESTMODE
        value("-audio") == "off"
        #else
        false
        #endif
    }

    /// `-smoothing-hdr-8bit` (Debug and Release test only): HDR from 2160p with 8-bit interpolated frames for the visual check
    /// (auto smoothing: HDR 8 bit at working size). Always false in the Release build.
    static var smoothingHDREightBit: Bool {
        #if DEBUG || TESTMODE
        isSet("-smoothing-hdr-8bit")
        #else
        false
        #endif
    }

    /// Measurement run without people (`-diag.…`, DiagnosticsRun.swift; Debug and Release test only): no cards at launch
    /// (profile selection, setup hints) that would cover the run or wait for input
    static var measurementRun: Bool {
        #if DEBUG || TESTMODE
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-diag.") }
        #else
        false
        #endif
    }

    /// -control-port or -control-token set (Debug builds only): automated operation
    static var isControlInTest: Bool {
        #if DEBUG || TESTMODE
        value("-control-port") != nil || value("-control-token") != nil
        #else
        false
        #endif
    }

    /// Control in test mode if -control-port or -control-token are set (Debug builds only).
    /// true: the service runs in test mode, the stored settings stay untouched.
    static func control(_ hub: ControlHub) async -> Bool {
        #if DEBUG || TESTMODE
        let port = value("-control-port").flatMap(UInt16.init)
        let token = value("-control-token")
        guard port != nil || token != nil else { return false }
        await hub.testMode(port: port ?? 47811, token: token, lan: isSet("-control-lan"))
        let z = hub.state
        log("CONTROL running=\(z.running) http=\(z.loopbackPort.map(String.init) ?? "-") https=\(z.lanPort.map(String.init) ?? "-") "
            + "lan=\(z.lanAddresses.joined(separator: ",")) fingerprint=\(z.fingerprint ?? "-") error=\(z.failure ?? "-")")
        if let name = value("-pairing-pin-file") { pinFile(hub, name: name) }
        return true
        #else
        return false
        #endif
    }

    #if DEBUG || TESTMODE
    /// Debug and test mode only, for the device test control script in the Simulator: writes the PIN of an open
    /// pairing of the control to tmp/<name> in the app's container (the script reads it there with
    /// `simctl get_app_container`); without an open pairing the file is gone. On the device the PIN is only on screen.
    private static func pinFile(_ hub: ControlHub, name: String) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent((name as NSString).lastPathComponent)
        try? FileManager.default.removeItem(at: file)
        Task { @MainActor in
            var last: String?
            while true {
                let pin = hub.pendingPairing?.pin
                if pin != last {
                    if let pin { try? Data(pin.utf8).write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }
                    last = pin
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
    #endif

    static func run(engine: PlaybackEngine, session: AppSession, server: ServerConnection) async {
        if let path = value("-decode-probe") {
            await decodeProbe(url(path))
        }
        #if DEBUG || TESTMODE
        if isSet("-version-picker-check") {
            let f = VersionSelection.selfCheck()
            log("CHECK version selection " + (f.isEmpty ? "good" : "ERROR " + f.joined(separator: " | ")))
        }
        if isSet("-series-check") {
            let f = Series.selfCheck()
            log("CHECK series " + (f.isEmpty ? "good" : "ERROR " + f.joined(separator: " | ")))
        }
        #endif
        if isSet("-smoothing-probe") {
            log("PROBE device: \(device())")
            // Setup takes seconds per size the first time, so not on the main thread
            let lines = await Task.detached { DecoderProbe.smoothingProbe() }.value
            for z in lines { log("PROBE " + z) }
            // Probe of the automatic mode (ms per frame pair, real time, 10 bit) as on first launch, here immediately
            SmoothingService.shared.startProbe()
        }
        if let mode = value("-smoothing") {
            if let w = SmoothingPreference(rawValue: mode) {
                // Only for this launch (not remembered): fixed mode or automatic; the service keeps it even beyond the
                // end of the probe (which reapplies the preference)
                SmoothingService.shared.onlyThisStart(w)
                log("SMOOTHING \(w.rawValue) available=\(w.fixed.map(FrameRateConverter.available) ?? true)")
            } else {
                log("SMOOTHING unknown mode \(mode) (automatic | off | lowLatency | highQuality)")
            }
        }
        if diagnosis {
            Task {
                while true {
                    let d = await engine.diagnostics()
                    if let json = try? JSONEncoder().encode(d) { log("DIAGNOSE " + String(decoding: json, as: UTF8.self)) }
                    if let a = try? JSONEncoder().encode(DisplayMode.shared.snapshot()) { log("DIAGNOSE_DISPLAY " + String(decoding: a, as: UTF8.self)) }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        // After -smoothing, so that it applies to -title
        await library(engine: engine, session: session, server: server)
        if let target = value("-open") {
            session.openFile(url(target), engine: engine)
            if let nr = value("-subtitle").flatMap(UInt64.init) {
                for _ in 0..<600 where engine.tracks.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
                engine.selectSubtitleTrack(nr)
                log("SUBTITLE track #\(nr)")
            }
            if isSet("-sequence") { await flow(engine) }
        }
    }

    /// -server, -library-search, -title (server connection without user interaction)
    private static func library(engine: PlaybackEngine, session: AppSession, server: ServerConnection) async {
        #if DEBUG || TESTMODE
        if let address = value("-server"), let token = value("-server-token") {
            // Second paired server for the server picker (Spike 12), token only in memory
            if let a2 = value("-server2"), let t2 = value("-server2-token") {
                await server.addTestModeServer(address: a2, token: t2)
                log("SERVER2 \(a2)")
            }
            do {
                let a = try await server.testMode(address: address, token: token, pin: value("-server-pin"),
                                                     permissions: value("-server-rights")?.split(separator: ",").map(String.init))
                log("SERVER \(a.name) \(address) key=\(server.entered?.fingerprint ?? "-") log=\(a.protocolVersion)")
            } catch {
                log("SERVER ERROR \((error as? ControlError)?.message ?? "\(error)")")
                return
            }
        }
        #endif
        if let text = value("-library-search") {
            do {
                var s = try await server.titlePage(search: text, after: nil, limit: 10)
                log("LIBRARY search=\(text) total=\(s.total.map(String.init) ?? "-") next=\(s.next ?? "-") "
                    + s.items.map { "\($0.id) \($0.title)\($0.year.map { " (\($0))" } ?? "")" }.joined(separator: " | "))
                if text.isEmpty, let w = s.next {
                    s = try await server.titlePage(search: "", after: w, limit: 10)
                    log("LIBRARY after=\(w) " + s.items.map(\.id).joined(separator: ","))
                }
            } catch {
                log("LIBRARY ERROR \((error as? ControlError)?.message ?? "\(error)")")
            }
        }
        guard let id = value("-title") else { return }
        do {
            let t = try await server.title(id)
            for f in t.variants {
                let s = Playability(f.tech)
                log("TITLE \(t.id) \(TitleView.heading(t)) version \(f.id) \(f.tech.container.rawValue) playable=\(s.variant) "
                    + (s.reasons.isEmpty ? "" : "(\(s.reasons.joined(separator: "; "))) ")
                    + ([s.video].compactMap { $0 } + s.audio + s.subtitles)
                        .map { "\($0.kind)#\($0.number) \($0.language ?? "-") \($0.text) \($0.canPlay ? "yes" : "no")\($0.hint.map { " [\($0)]" } ?? "")" }
                        .joined(separator: " | "))
            }
            let snapshot = try await server.progress(id)
            log("TITLE progress \(snapshot)")
            // Without -file the negotiation chooses (version selection, 60p with smoothing); without negotiation the first playable one
            let wish = value("-file")
            guard wish != nil || t.variants.contains(where: { Playability($0.tech).variant }) else {
                return log("TITLE no playable version")
            }
            var fromPoint = value("-from").flatMap(Double.init)
            if fromPoint == nil, case .snapshot(let f) = snapshot, !f.watched { fromPoint = f.position }
            var z = try await server.playbackAddress(title: t.id, file: wish, device: AppFacade.deviceForNegotiation,
                                                    languages: [], smoothing: engine.requestedSmoothing)
            if z.choice.hasPrefix("without"), wish == nil, let first = t.variants.first(where: { Playability($0.tech).variant }) {
                z = try server.streamTarget(file: first.id)
                z.choice = "without negotiation, first playable version"
            }
            if let place = value("-storage-location"), let d = z.fileID ?? wish {
                // Debug check only: read exactly this location (a wrong location tests the location switch)
                var o = try server.streamTarget(file: d, location: place)
                o.playlist = z.playlist
                o.display = z.display
                o.choice = z.choice + ", location forced \(place)"
                z = o
            }
            log("TITLE choice \(z.choice)")
            let file = z.fileID ?? wish ?? ""

            session.openFile(z.url, engine: engine, header: z.header, network: z.session, position: fromPoint, playlist: z.playlist, file: file,
                           display: z.display, hls: z.hls, companionAudio: z.companionAudio)
            session.titleID = t.id
            session.fileID = file
            session.versionChoice = z.choice
            session.storageLocationID = z.location
            session.failedLocations = []
            log("TITLE playing \(file) from \(fromPoint.map { TimeFormat.text($0) } ?? "0:00")")
            if isSet("-sequence") { await flow(engine) }
        } catch {
            log("TITLE ERROR \((error as? ControlError)?.message ?? "\(error)")")
        }
    }

    /// Diagnostics on: launch argument -diagnose or switch in the settings (app.diagnose)
    static var diagnosis: Bool { isSet("-diagnose") || UserDefaults.standard.bool(forKey: "app.diagnose") }

    static func log(_ s: String) {
        print(s)
        fflush(stdout)
    }

    private static func flow(_ engine: PlaybackEngine) async {
        func waitFor(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }
        let target = value("-seek-target").flatMap(Double.init) ?? 17.5
        await waitFor(5)
        log("SEQUENCE seek to \(target)")
        engine.seek(to: target)
        await waitFor(3)
        if let other = engine.tracks.first(where: { $0.kind == "audio" && $0.isPlayable && $0.number != engine.selectedAudioTrack }) {
            log("SEQUENCE audio track #\(other.number) \(other.codec)")
            engine.selectAudioTrack(other.number)
            await waitFor(3)
        }
        log("SEQUENCE pause")
        engine.pause()
        await waitFor(2)
        log("SEQUENCE resume")
        engine.play()
    }

    private static func decodeProbe(_ url: URL) async {
        log("PROBE device: \(device())")
        for (name, c) in [("H.264", kCMVideoCodecType_H264), ("HEVC", kCMVideoCodecType_HEVC),
                          ("MPEG-2", kCMVideoCodecType_MPEG2Video), ("MPEG-1", kCMVideoCodecType_MPEG1Video)] {
            log("PROBE VTIsHardwareDecodeSupported \(name)=\(VTIsHardwareDecodeSupported(c))")
        }
        for (variant, st) in DecoderProbe.mpegVariants() {
            log("PROBE variant \(variant): VTDecompressionSessionCreate=\(st) (\(DecoderProbe.name(of: st)))")
        }
        do {
            let header = try await MediaOpener.open(url: url)
            for t in await header.tracks where t.kind == .video {
                let d = try await MediaOpener.open(url: url)
                do {
                    let (f, r) = try await DecoderProbe.run(demuxer: d, track: t)
                    log("PROBE \(url.lastPathComponent) track #\(t.number) HDR=\(f.isHDR) \(r)")
                } catch {
                    log("PROBE \(url.lastPathComponent) track #\(t.number) ERROR \(error)")
                }
            }
        } catch {
            log("PROBE \(url.lastPathComponent) ERROR \(error)")
        }
    }

    private static func device() -> String {
        let info = ProcessInfo.processInfo
        var s = info.operatingSystemVersionString
        #if targetEnvironment(simulator)
        s += " Simulator \(info.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "")"
        #endif
        #if os(tvOS)
        s = "tvOS " + s
        #elseif os(iOS)
        s = "iOS " + s
        #else
        s = "macOS " + s
        #endif
        return s
    }
}
