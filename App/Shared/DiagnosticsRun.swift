#if DEBUG || TESTMODE
import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Measurement run without people (task Engine 53; Debug and Release test only, never in the App Store build). The owner's substitute
/// launches the app via `devicectl device process launch … -- -diag.play <title> -diag.duration 120 -diag.proto 1`,
/// the app plays (or opens a page), writes measurements and events to `Documents/Diagnostics` and at the end
/// `last-run.json`; `scripts/device-measure.sh` collects the folder. Launch arguments in the device test notes
/// ("Measurement run without people"), building blocks without UI in CineviaEngine/Diagnostics/MeasurementRunLog.swift.
///
/// Without a `-diag.` argument this file does nothing.
/// One-shot switch for deadlines (first come, first served)
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isSet = false
    func isFirst() -> Bool { lock.withLock { defer { isSet = true }; return !isSet } }
}

/// Writes `last-run.json` with "hangs" if the main thread gives no sign of life for over 15 s (watcher every
/// 250 ms). Runs on its own queue; if the system suspends the whole app, it does not help (for that there is the
/// background task and the host script).
final class MainThreadWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ProcessInfo.processInfo.systemUptime
    private var lastSummary: DiagnosticsSummary?
    private var file: URL?
    private var timer: DispatchSourceTimer?
    private var finished = false
    static let limitS = 15.0

    func start(file: URL) {
        lock.withLock { self.file = file; last = ProcessInfo.processInfo.systemUptime }
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in self?.check() }
        t.resume()
        lock.withLock { timer = t }
    }

    func heartbeat() { lock.withLock { last = ProcessInfo.processInfo.systemUptime } }
    func snapshot(_ z: DiagnosticsSummary) { lock.withLock { lastSummary = z } }

    func done() {
        lock.withLock {
            finished = true
            timer?.cancel()
            timer = nil
        }
    }

    private func check() {
        let (z, d, still) = lock.withLock { (lastSummary, file, ProcessInfo.processInfo.systemUptime - last) }
        guard !lock.withLock({ finished }), still > Self.limitS, var z, let d else { return }
        z.result = "attached"
        z.mainThreadStillS = still.rounded()
        z.updated = ISO8601DateFormatter().string(from: Date())
        try? DiagnosticsEvaluation.writeFile(z, after: d)
        print("DIAG haengt: main thread stuck for \(Int(still)) s (phase \(z.phase ?? "-"))")
    }
}

@MainActor
final class DiagnosticsRun {
    static private(set) var active: DiagnosticsRun?

    let job: DiagnosticsTask
    let facade: AppFacade
    let engine: PlaybackEngine
    let session: AppSession
    let server: ServerConnection
    let ui: AppUI
    let folder: URL
    let beginning = Date()
    private var proto: MeasurementRunLog?
    private var evaluation: DiagnosticsEvaluation
    private var images = 0
    private var framesTask: Task<Void, Never>?
    private var observer: Task<Void, Never>?
    /// Steps after the start (offset, seek, chapter; task Engine 54) and measurements one after another
    private var steps: Task<Void, Never>?
    private var measurementChain: Task<Void, Never>?
    /// Boundaries of the playlist's clips (seconds): the run measures the offset there again
    private var clipBoundaries: [Double] = []
    private var measuredLimits: Set<Double> = []
    private let watchdog = MainThreadWatchdog()
    /// Events before the header (which waits for the server): afterwards in order, so the header stays the first line
    private var preHeaderEvents: [(DiagnosticsEvent, Date)]? = []

    static func start(facade: AppFacade, engine: PlaybackEngine, session: AppSession, server: ServerConnection,
                        ui: AppUI) {
        guard active == nil, let a = DiagnosticsTask.off(ProcessInfo.processInfo.arguments) else { return }
        let l = DiagnosticsRun(a, facade: facade, engine: engine, session: session, server: server, ui: ui)
        active = l
        Task { @MainActor in
            // The launch gets here before the scene is active; only a sleeping device stays inactive
            for _ in 0..<30 where Self.appState() != "active" { try? await Task.sleep(for: .milliseconds(100)) }
            await l.runLoop()
            active = nil
        }
    }

    private init(_ a: DiagnosticsTask, facade: AppFacade, engine: PlaybackEngine, session: AppSession, server: ServerConnection,
                 ui: AppUI) {
        job = a
        self.facade = facade
        self.engine = engine
        self.session = session
        self.server = server
        self.ui = ui
        folder = Self.diagnosticsFolder()
        evaluation = DiagnosticsEvaluation(kind: a.kind, titleId: a.title, fileId: a.variant,
                                        page: a.title == nil ? a.page : nil)
    }

    /// `Documents/Diagnostics`; if Documents is not writable (tvOS on the device may refuse it), `Library/Caches/Diagnostics`.
    /// The host script looks in both places.
    static func diagnosticsFolder() -> URL {
        let fm = FileManager.default
        for base in [fm.urls(for: .documentDirectory, in: .userDomainMask).first, fm.urls(for: .cachesDirectory, in: .userDomainMask).first] {
            guard let b = base else { continue }
            let o = b.appendingPathComponent("Diagnostics", isDirectory: true)
            let probe = o.appendingPathComponent(".write_probe")
            if (try? fm.createDirectory(at: o, withIntermediateDirectories: true)) != nil,
               (try? Data().write(to: probe)) != nil {
                try? fm.removeItem(at: probe)
                return o
            }
        }
        return fm.temporaryDirectory.appendingPathComponent("Diagnostics", isDirectory: true)
    }

    var resultFile: URL { folder.appendingPathComponent("last-run.json") }

    // MARK: Run

    private func runLoop() async {
        log("START \(job.kind) folder=\(folder.path) argumente=\(Self.diagArguments.joined(separator: " "))")
        ProgressReporter.isIdle = !job.progress
        Self.setKeepAwake(true)
        // If the system suspends the app in the background (device asleep, screensaver), ~30 s remain: then write the state
        // with "canceled" instead of "running" forever (measurement run Engine 53, Blu-ray on the A10X got stuck twice)
        let backdrop = Self.backgroundTask { [weak self] in self?.suspendedBySystem() }
        defer {
            ProgressReporter.isIdle = false
            Self.setKeepAwake(false)
            Self.backgroundEnd(backdrop)
            watchdog.done()
        }
        let state = Self.appState()
        evaluation.appStateAtStart = state
        evaluation.appState = state
        evaluation.failure += job.defects
        evaluation.awakeMin = job.keepAwake
        phase("start")

        if job.proto {
            do {
                proto = try MeasurementRunLog(folder: folder, name: MeasurementRunLog.name(time: beginning, title: job.title ?? job.page),
                                                  beginning: beginning)
                evaluation.proto = proto?.file.lastPathComponent
            } catch {
                evaluation.failure.append("Log cannot be created: \(error.localizedDescription)")
            }
        }
        // Create the result file right away (with the log's name): if the run aborts, it says "running", the phase
        // and the last state; the watcher rewrites it every 5 s, the watchdog also when the main thread is stuck
        logInterimState()
        watchdog.start(file: resultFile)
        observer = Task { @MainActor [weak self] in await self?.observe() }
        // Header as the first line (waits at most 20 s for the server, for name, version and edition)
        phase("server")
        let titleData = await writeHeader(title: job.title)
        event("app_state", text: state)
        // Screensaver, sleep: wait for an active state, but not forever. If the app stays in the background,
        // the system suspends it soon; then report as no_start right away while it may still write
        phase("active_wait")
        let activeAtStart = await waitForActive(seconds: job.waitFor)
        if !activeAtStart {
            event("app_not_active", text: "after \(Int(job.waitFor)) s: \(Self.appState())")
            evaluation.systemSlept = true
            failure("App not active after \(Int(job.waitFor)) s (\(Self.appState())): device asleep or screensaver; "
                   + "wake the device and start again")
            observer?.cancel()
            complete("no_start")
            await stayAwake()
            return
        }
        if let s = job.framesEvery { framesTask = Task { @MainActor [weak self] in await self?.frameLoop(all: s) } }

        let result: String
        if let title = job.title {
            result = await play(title, data: titleData)
        } else if let page = job.page {
            phase("page")
            result = await openPage(page) ? "ok" : "error"
            if result == "ok" { await waitFor(job.duration ?? DiagnosticsTask.pageDuration) }
        } else {
            // Only -diag.log/-diag.frames: log of the playbacks running during the duration
            phase("running")
            await waitFor(job.duration ?? DiagnosticsTask.pageDuration)
            result = "ok"
        }
        observer?.cancel()
        framesTask?.cancel()
        if job.framesEvery != nil { await image() }
        complete(result)
        await stayAwake()
    }

    /// Stay in the foreground after the run and prevent screensaver/sleep (`-diag.wach`, default 15 min),
    /// so the next run finds an awake device (office Apple TV 12.12.2026: second run `no_start`)
    private func stayAwake() async {
        guard job.keepAwake > 0 else { return }
        Self.setKeepAwake(true)
        log("AWAKE \(Int(job.keepAwake)) min in the foreground")
        let to = Date().addingTimeInterval(job.keepAwake * 60)
        while Date() < to, !Task.isCancelled, Self.active === self || Self.active == nil {
            Self.setKeepAwake(true)
            try? await Task.sleep(for: .seconds(5))
        }
        Self.setKeepAwake(false)
        log("AWAKE over")
    }

    /// Version from -diag.version: file ID of a version (`dat-…`, `variants[].id` from GET /titles) or a storage location
    /// (`place-…`) of a version. Unknown: error listing the available versions (instead of format_not_available from the server).
    static func resolveVersion(_ wish: String, title t: Title) -> (file: String?, hint: String?, failure: String?) {
        if t.variants.contains(where: { $0.id == wish }) { return (wish, nil, nil) }
        if let f = t.variants.first(where: { $0.locations.contains { $0.id == wish } }) {
            return (f.id, "\(wish) is a storage location of version \(f.id); playing \(f.id)", nil)
        }
        let list = t.variants.map { f in
            "\(f.id) (\(f.tech.container.rawValue)\(f.tech.video.map { " \($0.width)x\($0.height)" } ?? ""), locations "
                + f.locations.map(\.id).joined(separator: ",") + ")"
        }.joined(separator: "; ")
        return (nil, nil, "Version \(wish) does not exist for \(t.id); available: \(list.isEmpty ? "none" : list)")
    }

    /// Play the title, wait for the duration (or until the end), stop playback, home screen
    private func play(_ title: String, data: Title?) async -> String {
        phase("play")
        var file = job.variant
        if let w = job.variant, let t = data {
            let r = Self.resolveVersion(w, title: t)
            if let h = r.hint { event("version", text: h) }
            if let f = r.failure {
                failure(f)
                await returnToStart()
                return "no_start"
            }
            file = r.file
            evaluation.fileId = file
        }
        event("start", text: "title \(title)\(file.map { " version \($0)" } ?? "")\(job.fromPoint.map { " from \($0) s" } ?? "")"
                 + " hls_disc_image=\(HLSDiscImage.isEnabled ? "on" : "off")")
        ui.settings = false
        ui.path = [.library, .title(title)]
        // The start itself waits for the server (up to serverWarteS) and the source (up to 65 s); more than 150 s means: it hangs
        let start: Result<Void, Error>? = await Self.withDeadline(150) { [self] in
            do {
                _ = try await facade.start(PlaybackRequest(source: .title(id: title, file: file), position: job.fromPoint, autoplay: true))
                return .success(())
            } catch { return .failure(error) }
        }
        let startError: String? = switch start {
        case nil: "Start hangs (no response after 150 s)"
        case .failure(let e)?: (e as? ControlError).map { "\($0.code): \($0.message)" } ?? "\(e)"
        case .success?: nil
        }
        if let text = startError {
            failure("Start failed: \(text)")
            if Self.appState() != "active" { evaluation.systemSlept = true }
            rememberNegotiation()
            await returnToStart()
            return "no_start"
        }
        rememberNegotiation()
        rememberPath(occasion: "start")
        rememberAudioPath()
        clipBoundaries = await engine.clipBoundaries
        if !clipBoundaries.isEmpty { event("clips", text: clipBoundaries.map { String(format: "%.1f", $0) }.joined(separator: " ")) }
        steps = Task { @MainActor [weak self] in await self?.runSteps() }
        phase("running")
        let end = job.duration.map { Date().addingTimeInterval($0) }
        // Until the duration or until playback ends by itself (without a duration at most 4 h)
        let limit = end ?? Date().addingTimeInterval(4 * 3600)
        while Date() < limit, session.playing {
            if case .ended = engine.state { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        steps?.cancel()
        // Wait for a running measurement (at most 30 s) so it is in the summary
        if let k = measurementChain { _ = await Self.withDeadline(30) { await k.value } }
        phase("quit")
        var result = "ok"
        if case .failed(let m) = engine.state {
            failure("Playback: \(m)")
            result = "error"
        } else if !session.playing, let e = end, Date() < e.addingTimeInterval(-1) {
            event("early_ended", position: engine.currentTime)
        }
        event("end", text: end != nil && Date() >= end! ? "duration reached" : "by itself (\(Self.shortState(engine.state)))",
                 position: engine.currentTime)
        if session.playing { session.closeNow(engine: engine) }
        await returnToStart()
        return result
    }

    /// After the run: home screen (or the page requested with -diag.page)
    private func returnToStart() async {
        phase("home")
        let target = job.page ?? "start"
        // Loading the lists has no deadline of its own: at most 30 s, then on to the summary
        if await Self.withDeadline(30, { [self] in await openPage(target) }) == nil { failure("Page \(target) not open after 30 s") }
    }

    @discardableResult
    private func openPage(_ page: String) async -> Bool {
        do {
            if page.hasPrefix("title:") {
                _ = try await facade.withServerConnection { try await self.facade.navigate(Navigation(titleId: String(page.dropFirst(6)))) }
            } else if page == "settings" {
                _ = try await facade.navigate(Navigation(display: "settings"))
            } else if let b = AppUI.LibrarySection(rawValue: page) {
                if session.playing { session.closeNow(engine: engine) }
                _ = try await facade.navigate(Navigation(display: "library"))
                ui.range = b
            } else {
                failure("Page \(page) does not exist")
                return false
            }
            event("page", text: "\(page) → \(facade.viewLink())")
            return true
        } catch {
            failure("Page \(page): \((error as? ControlError).map { "\($0.code): \($0.message)" } ?? "\(error)")")
            return false
        }
    }

    // MARK: Observing

    /// Every second the measurements, every 250 ms state, hitches, path, fallback and app state
    private func observe() async {
        var lastMeasurement: PlaybackMetrics?
        var state = "\(engine.state)"
        var wasBuffering = engine.isBuffering
        var hitchStart: Date?
        var hls = engine.hlsPlayer != nil
        var fallback = engine.hlsFallback
        var app = Self.appState()
        var firstPlayingAt: Date?
        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            tick += 1
            watchdog.heartbeat()
            if firstPlayingAt == nil, case .playing = engine.state { firstPlayingAt = Date() }
            if let m = engine.measuredValues, m != lastMeasurement {
                lastMeasurement = m
                evaluation.measuredValues(m)
                proto?.measuredValues(m)
            }
            let z = "\(engine.state)"
            if z != state {
                state = z
                if case .failed(let m) = engine.state { failure("Engine: \(m)") } else { event("state", text: Self.shortState(engine.state), position: engine.currentTime) }
            }
            if engine.isBuffering != wasBuffering {
                wasBuffering = engine.isBuffering
                if wasBuffering {
                    hitchStart = Date()
                    event("hitch_start", position: engine.currentTime)
                } else if let b = hitchStart {
                    let ms = Date().timeIntervalSince(b) * 1000
                    // Startup: the buffer fills after the jump to the start position (up to 5 s after the first play)
                    let warmup = firstPlayingAt.map { b.timeIntervalSince($0) < DiagnosticsEvaluation.startupS } ?? true
                    evaluation.hitchEnded(ms: ms, inWarmup: warmup)
                    event(warmup ? "hitch_startup" : "hitch", position: engine.currentTime, durationMs: ms.rounded())
                    hitchStart = nil
                }
            }
            if (engine.hlsPlayer != nil) != hls {
                hls = engine.hlsPlayer != nil
                rememberPath(occasion: "switch")
            }
            if engine.audioPath.rawValue != evaluation.audioPath { rememberAudioPath() }
            if let p = engine.companionAudioProblem, p != companionAudioProblem {
                companionAudioProblem = p
                failure("Companion audio: \(p)")
            }
            checkClipSwitch()
            if engine.hlsFallback != fallback {
                fallback = engine.hlsFallback
                if let r = fallback {
                    evaluation.fallback = r
                    event("fallback", text: r, position: engine.currentTime)
                    rememberPath(occasion: "fallback")
                }
            }
            let a = Self.appState()
            if a != app {
                app = a
                evaluation.appState = a
                event("app_state", text: a)
            }
            if tick % 20 == 0 { logInterimState() }
        }
    }

    private var companionAudioProblem: String?
    private var lastPosition: Double?

    /// Audio path (task Engine 54, item 5): companion audio own engine/HLS, DTS core, audio from the same file
    private func rememberAudioPath() {
        let w = engine.audioPath.rawValue
        guard w != evaluation.audioPath else { return }
        evaluation.audioPath = w
        let track = engine.tracks.first { $0.number == engine.selectedAudioTrack }
        event("audio_path", text: w + (track.map { " (\($0.codec) \($0.language)\($0.name.map { " " + $0 } ?? ""))" } ?? ""),
                 position: engine.currentTime)
    }

    /// If playback crosses a clip boundary of the playlist (without a seek), event and offset at the boundary
    private func checkClipSwitch() {
        let now = engine.currentTime
        defer { lastPosition = engine.isSeeking ? nil : now }
        guard let before = lastPosition, !engine.isSeeking, now > before, now - before < 2 else { return }
        for g in clipBoundaries where before < g && g <= now && !measuredLimits.contains(g) {
            measuredLimits.insert(g)
            event("clip_switch", position: g)
            rememberOffset("clip_switch", near: max(0, g - 2))
        }
    }

    /// After the start: measure the offset, seek after `step` s (`-diag.seek`), chapter jump after another `step` s
    /// (`-diag.chapters`), measuring again after each
    private func runSteps() async {
        guard await waitUntilPlaying(30) else { return }
        try? await Task.sleep(for: .seconds(2))
        rememberOffset("start")
        if let target = job.scrubTo {
            try? await Task.sleep(for: .seconds(job.step))
            guard !Task.isCancelled, session.playing else { return }
            event("seek", text: String(format: "from %.1f to %.1f s", engine.currentTime, target), position: engine.currentTime)
            engine.seek(to: target)
            if await waitUntilPlaying(30) {
                try? await Task.sleep(for: .seconds(2))
                rememberOffset("seek")
            } else {
                failure(String(format: "not playing again within 30 s after seeking to %.1f s", target))
            }
        }
        if let n = job.chapters {
            try? await Task.sleep(for: .seconds(job.step))
            guard !Task.isCancelled, session.playing else { return }
            let chapters = engine.chapters
            guard n <= chapters.count else {
                failure("Chapter \(n) does not exist (\(chapters.count) chapters)")
                return
            }
            let target = chapters[n - 1].start.seconds
            event("chapters", text: String(format: "%d at %.1f s (from %.1f s)", n, target, engine.currentTime), position: engine.currentTime)
            engine.seek(to: target)
            if await waitUntilPlaying(30) {
                try? await Task.sleep(for: .seconds(2))
                rememberOffset("chapters")
            } else {
                failure(String(format: "not playing again within 30 s after the chapter jump to %.1f s", target))
            }
        }
    }

    /// Waits until the engine plays and is not seeking or buffering; false after the deadline
    private func waitUntilPlaying(_ s: Double) async -> Bool {
        let to = Date().addingTimeInterval(s)
        try? await Task.sleep(for: .milliseconds(300))
        while Date() < to, !Task.isCancelled {
            if case .playing = engine.state, !engine.isSeeking, !engine.isBuffering { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// Measure the offset at the current position (or `near`), one measurement after another
    private func rememberOffset(_ occasion: String, near: Double? = nil) {
        guard job.measureOffset else { return }
        let audioPath = engine.audioPath.rawValue
        let audioStart = near == nil ? engine.audioStartGapMs : nil
        let pos = near ?? engine.currentTime
        let previousChain = measurementChain
        measurementChain = Task { @MainActor [weak self] in
            await previousChain?.value
            guard let self else { return }
            let m = await self.engine.measureAudioVideoOffset(near: pos)
            let v = DiagnosticsOffset(event: occasion, measurement: m, audioPath: audioPath, audioStartMs: audioStart)
            self.evaluation.offset(v)
            var text = "\(occasion) \(audioPath) " + (m.offsetMs.map { String(format: "%.2f ms", $0) } ?? m.method)
            if let g = m.fitQuality { text += String(format: " (quality %.3f)", g) }
            if let t = audioStart { text += String(format: ", audio start %.1f ms", t) }
            if let f = m.failure { text += ", \(f)" }
            if v.inTarget == false { text += " – outside the target" }
            self.event("offset", text: text, position: m.position)
        }
    }

    private func rememberNegotiation() {
        guard let w = session.versionChoice, w != evaluation.negotiate else { return }
        evaluation.negotiate = w
        if evaluation.fileId == nil { evaluation.fileId = session.fileID }
        event("negotiate", text: w)
    }

    /// Chosen path: HLS (AVPlayer) or the own engine, with reason
    private func rememberPath(occasion: String) {
        let method = engine.hlsPlayer != nil ? "hls" : "own"
        let reason: String
        if method == "hls" {
            reason = "server offers HLS remux for the UHD image"
        } else if let r = engine.hlsFallback {
            reason = "fallback: \(r)"
        } else if !HLSDiscImage.isEnabled {
            reason = "app.hls_disc_image off"
        } else if let w = session.versionChoice, w.contains("no HLS offer") {
            reason = "no HLS offer from the server"
        } else {
            reason = "no HLS version (no UHD image or not negotiated)"
        }
        guard method != evaluation.method || reason != evaluation.pathReason else { return }
        evaluation.method = method
        evaluation.pathReason = reason
        event("mode", text: "\(method): \(reason) (\(occasion))", position: engine.currentTime)
    }

    // MARK: Header

    @discardableResult
    private func writeHeader(title: String?) async -> Title? {
        let info = Bundle.main.infoDictionary ?? [:]
        var k = DiagnosticsHeader(device: PlaybackApp.deviceName, model: DeviceModel.model,
                             system: Self.system, appVersion: info["CFBundleShortVersionString"] as? String ?? "?",
                             appBuild: info["CFBundleVersion"] as? String ?? "?",
                             appCommit: (info["CineviaCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                             configuration: Self.configuration, titleId: title, hlsDiscImage: HLSDiscImage.isEnabled,
                             arguments: Self.diagArguments)
        // Server and title: wait briefly until the connection is up (app launch); if it fails, the header stays brief
        let page = ui.serverPage
        var data: Title?
        if server.paired {
            if page.info == nil { _ = await Self.withDeadline(20) { [self] in await page.loadServer(server); return true } }
            k.serverName = page.info?.name ?? server.entered?.name
            k.serverVersion = page.info?.software?.version
            k.serverProtocol = page.info?.protocolVersion
            if let title, let t = await Self.withDeadline(60, { [self] in try? await facade.withServerConnection { try await self.server.title(title) } }) ?? nil {
                data = t
                k.title = TitleView.heading(t)
                let f = job.variant.flatMap { w in Self.resolveVersion(w, title: t).file }.flatMap { id in t.variants.first { $0.id == id } }
                    ?? t.variants.first { Playability($0.tech).variant } ?? t.variants.first
                if let f { k.variant = Self.variant(f, selected: job.variant != nil) }
            }
        }
        proto?.header(k)
        for (e, t) in preHeaderEvents ?? [] { proto?.event(e, now: t) }
        preHeaderEvents = nil
        return data
    }

    static func variant(_ d: File, selected: Bool) -> DiagnosticsHeader.MovieVersion {
        let t = d.tech
        var f = DiagnosticsHeader.MovieVersion(file: d.id + (selected ? "" : " (presumed, negotiation chooses)"), container: t.container.rawValue)
        if let v = t.video {
            f.resolution = "\(v.width)x\(v.height)"
            f.codec = v.codec.rawValue
            f.profile = v.profile
            f.frameRate = v.frameRate
            f.hdr = v.hdr.map(\.rawValue)
        }
        f.audio = t.audio.map { a in
            [a.codec.rawValue, a.channels.map { "\($0)ch" }, a.atmos == true ? "atmos" : nil, a.language].compactMap { $0 }.joined(separator: " ")
        }
        f.duration = t.duration
        f.bitrateMbit = t.bitrate.map { (Double($0) / 100_000).rounded() / 10 }
        return f
    }

    // MARK: Images

    private func frameLoop(all s: Double) async {
        while !Task.isCancelled {
            await image()
            try? await Task.sleep(for: .milliseconds(Int(s * 1000)))
        }
    }

    /// An image of the app UI (like the control's `get_view_image`: window drawn, the last shown video frame
    /// inserted where available) to `images/`, at most 50
    private func image() async {
        let o = folder.appendingPathComponent("frames", isDirectory: true)
        do {
            let f = try await facade.viewImage(ImageChoice(maxWidth: 1920, jpeg: true, quality: 0.8))
            try FileManager.default.createDirectory(at: o, withIntermediateDirectories: true)
            MeasurementRunLog.cleanup(folder: o, suffix: "jpg", keep: 49)
            images += 1
            let name = MeasurementRunLog.name(time: Date(), title: nil) + String(format: "-%03d.jpg", images)
            try f.png.write(to: o.appendingPathComponent(name), options: .atomic)
            evaluation.images = images
            event("image", text: "\(name) \(f.width)x\(f.height)\(f.hint.map { " · \($0)" } ?? "")")
        } catch {
            event("frame_error", text: (error as? ControlError)?.message ?? "\(error)")
        }
    }

    // MARK: End

    private func complete(_ result: String) {
        phase("done")
        watchdog.done()
        var e = result
        if e == "ok", !evaluation.failure.isEmpty { e = "error" }
        let z = evaluation.result(e, beginning: beginning, end: Date())
        isCompleted = true
        if let p = proto {
            p.summary(z)
            p.closeNow()
        }
        writeResult(z)
        for line in z.lines { log(line) }
        log("END \(e) \(resultFile.path)")
    }

    /// Interim state "running" to last-run.json, also handed to the watchdog (which writes it when the main thread is stuck)
    /// Summary written: no more interim states after that (a last round of the canceled observer
    /// would otherwise overwrite `last-run.json` with "running" again)
    private var isCompleted = false

    private func logInterimState() {
        guard !isCompleted else { return }
        evaluation.appState = Self.appState()
        let z = evaluation.result("running", beginning: beginning, end: nil)
        watchdog.snapshot(z)
        writeResult(z)
    }

    private func phase(_ p: String) {
        guard evaluation.phase != p else { return }
        evaluation.phase = p
        event("phase", text: p)
        if proto != nil || p != "start" { logInterimState() }
    }

    /// The system suspends the app (background, background task deadline expires): save the state
    private func suspendedBySystem() {
        guard evaluation.phase != "done" else { return }
        evaluation.appState = Self.appState()
        if evaluation.phase == "active_wait" || evaluation.phase == "server" || evaluation.phase == "start" { evaluation.systemSlept = true }
        evaluation.failure.append("suspended by the system in phase \(evaluation.phase ?? "-") (app \(Self.appState()))")
        event("paused", text: evaluation.phase)
        let z = evaluation.result("canceled", beginning: beginning, end: Date())
        for (e, t) in preHeaderEvents ?? [] { proto?.event(e, now: t) }
        preHeaderEvents = nil
        proto?.summary(z)
        proto?.closeNow()
        watchdog.done()
        writeResult(z)
    }

    private func writeResult(_ z: DiagnosticsSummary) {
        do { try DiagnosticsEvaluation.writeFile(z, after: resultFile) } catch { log("last-run.json not writable: \(error)") }
    }

    // MARK: Helpers

    private func event(_ kind: String, text: String? = nil, position: Double? = nil, durationMs: Double? = nil) {
        let e = DiagnosticsEvent(kind, text: text, position: position.map { ($0 * 10).rounded() / 10 }, durationMs: durationMs)
        if preHeaderEvents != nil, proto != nil { preHeaderEvents?.append((e, Date())) } else { proto?.event(e) }
        log("\(kind)\(text.map { " \($0)" } ?? "")\(position.map { String(format: " @%.1f", $0) } ?? "")\(durationMs.map { " \(Int($0)) ms" } ?? "")")
    }

    private func failure(_ text: String) {
        evaluation.failure.append(text)
        event("error", text: text, position: engine.currentTime)
    }

    /// Waits at most `s` seconds for `op`; nil on expiry (op keeps running, its result is discarded)
    static func withDeadline<T: Sendable>(_ s: Double, _ op: @escaping @MainActor () async -> T) async -> T? {
        let once = OnceFlag()
        return await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            Task { @MainActor in
                let r = await op()
                if once.isFirst() { c.resume(returning: r) }
            }
            Task {
                try? await Task.sleep(for: .milliseconds(Int(s * 1000)))
                if once.isFirst() { c.resume(returning: nil) }
            }
        }
    }

    private func waitFor(_ s: Double) async {
        let end = Date().addingTimeInterval(s)
        while Date() < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)) }
    }

    private func waitForActive(seconds: Double) async -> Bool {
        #if os(macOS)
        // Mac: the app plays even without focus; do not wait
        return true
        #endif
        let end = Date().addingTimeInterval(seconds)
        while Self.appState() != "active" {
            guard Date() < end else { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return true
    }

    private func log(_ s: String) { LaunchArguments.log("DIAG " + s) }

    static var diagArguments: [String] {
        let a = Array(ProcessInfo.processInfo.arguments.dropFirst())
        // Only -diag.* and -app.* with a value (no token or the like in the log)
        var r: [String] = []
        var i = 0
        while i < a.count {
            if a[i].hasPrefix("-diag.") || a[i].hasPrefix("-app.") {
                r.append(a[i])
                if i + 1 < a.count, !a[i + 1].hasPrefix("-") { r.append(a[i + 1]); i += 1 }
            }
            i += 1
        }
        return r
    }

    static var configuration: String {
        #if DEBUG
        "Debug"
        #else
        "Release-Test"
        #endif
    }

    static var system: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if os(tvOS)
        let n = "tvOS"
        #elseif os(iOS)
        let n = "iOS"
        #else
        let n = "macOS"
        #endif
        return "\(n) \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func shortState(_ s: PlaybackEngine.State) -> String {
        switch s {
        case .idle: "empty"
        case .loading: "loading"
        case .ready: "ready"
        case .playing: "playing"
        case .paused: "pause"
        case .ended: "end"
        case .failed: "error"
        }
    }

    /// active, inactive, background
    static func appState() -> String {
        #if canImport(UIKit)
        switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
        #else
        NSApp.isActive ? "active" : (NSApp.isHidden ? "background" : "inactive")
        #endif
    }

    #if canImport(UIKit)
    static func backgroundTask(_ flow: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask(withName: "MeasurementRun") {
            MainActor.assumeIsolated { flow() }
            UIApplication.shared.endBackgroundTask(id)
        }
        return id
    }

    static func backgroundEnd(_ id: UIBackgroundTaskIdentifier) {
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }
    #else
    static func backgroundTask(_ flow: @escaping @MainActor () -> Void) -> Int { 0 }
    static func backgroundEnd(_ id: Int) {}
    #endif

    /// Prevent screensaver and sleep during the run
    static func setKeepAwake(_ on: Bool) {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }
}
#endif
