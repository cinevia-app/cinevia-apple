import CineviaControl
import CineviaEngine
import CineviaProtocol
import Foundation
import SwiftUI

// Performance check (Settings > Performance): measures disks, server, network and this device, names the one bottleneck and says
// what to do. And the playback log: every film leaves a short summary on the server, with every stall and its cause. The rules
// are in CineviaProtocol (PerformanceRules, PlaybackRules), the measuring in CineviaControl (PerformanceCheck, PlaybackRecorder).

@Observable @MainActor
final class PerformanceStore {
    enum Phase: Equatable {
        case idle
        case running(PerformanceCheck.Progress)
        case done(PerformanceCheck.Outcome)
        case failure(String)
        /// The server is older than the feature
        case unsupported
        /// Connected from outside: the port for that does not offer the check
        case away
    }
    private(set) var phase = Phase.idle
    private(set) var history: [PerformanceReport] = []
    private(set) var historyLoaded = false
    var open = false { didSet { if !open { exportOpen = false; selected = nil } } }
    /// Page "Export" on top of this one
    var exportOpen = false
    var export = PerformanceExport.Choice()
    /// Address behind the QR code while the page is open (tvOS)
    var exportLink: String?
    /// Report chosen from the history; otherwise the newest check of this device is shown
    var selected: String?
    /// Speeds while the check runs, two per second
    private(set) var live: [Double] = []
    /// Names of the films in the playback log, as far as the age limit of this device shows them
    private(set) var titles: [String: String] = [:]
    @ObservationIgnored private var run: Task<Void, Never>?
    /// Counts the runs: a cancelled one that still reports must not write over its successor
    @ObservationIgnored private var number = 0

    @ObservationIgnored let logs = PlaybackLogStore(folder:
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory).appendingPathComponent("PlaybackLog"))

    var isRunning: Bool { if case .running = phase { true } else { false } }

    func start(_ server: ServerConnection, matchFrameRate: Bool) {
        guard !isRunning, server.paired, let c = server.client else { return }
        guard server.entered?.away != true else { phase = .away; return }
        number += 1
        let n = number, player = DeviceStatus.shared.current(away: server.entered?.away == true, matchFrameRate: matchFrameRate)
        phase = .running(.init(step: .server))
        selected = nil
        live = []
        run = Task { [weak self] in
            do {
                let o = try await PerformanceCheck(client: c).run(player: player) { p in
                    Task { @MainActor in self?.report(p, n) }
                }
                guard let self, self.number == n else { return }
                self.finishedAt = Self.now()
                self.phase = .done(o)
                await self.load(server)
            } catch {
                guard let self, self.number == n else { return }
                self.phase = Self.phase(for: error)
            }
        }
    }

    private func report(_ p: PerformanceCheck.Progress, _ n: Int) {
        // Reports may arrive after the result or out of order
        guard n == number, case let .running(old) = phase, p.step >= old.step else { return }
        if p.step != old.step { live = [] }
        if let m = p.mbit { live.append(m) }
        phase = .running(p)
    }

    /// The check on the screen: chosen from the history, just made, or the last one of this kind of device
    var shown: PerformanceReport? {
        if let r = history.first(where: { $0.id == selected && $0.check != nil && $0.result != nil }) { return r }
        if case .done(let o) = phase {
            return PerformanceReport(createdAt: finishedAt, kind: .check, check: o.measurement, result: o.result)
        }
        return history.first { $0.result != nil && $0.check?.player.model == DeviceModel.model }
    }
    @ObservationIgnored private var finishedAt: String?

    /// Names for the log. One request per film, once per visit; without an answer the entry simply has no name.
    func loadTitles(_ server: ServerConnection, visible: (Title) -> Bool) async {
        var seen = Set(titles.keys)
        let ids = history.compactMap(\.playback?.titleId).filter { seen.insert($0).inserted }.prefix(100)
        for id in ids {
            guard !Task.isCancelled, open else { return }
            if let t = try? await server.title(id), visible(t) { titles[id] = t.identity.series.map { "\($0.title) \(Series.short($0))" } ?? t.identity.title }
        }
    }

    static func phase(for error: any Error) -> Phase {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return .idle }
        return PerformanceCheck.isUnsupported(error) ? .unsupported : .failure(ErrorText.display(error))
    }

    func cancel() {
        run?.cancel()
        run = nil
        number += 1
        if isRunning { phase = .idle }
    }

    func load(_ server: ServerConnection) async {
        guard server.paired, let c = server.client else { history = []; return }
        guard server.entered?.away != true else { history = []; if !isRunning { phase = .away }; return }
        if phase == .away { phase = .idle }
        do {
            history = try await PerformanceCheck(client: c).reports(limit: 200)
            historyLoaded = true
        } catch {
            guard !(error is CancellationError) else { return }
            history = []
            if PerformanceCheck.isUnsupported(error), !isRunning { phase = .unsupported }
        }
    }

    func deleteHistory(_ server: ServerConnection) async {
        guard let c = server.client, let k = server.key else { return }
        for l in logs.waiting(k) { logs.remove(l, server: k) }
        do {
            try await PerformanceCheck(client: c).deleteReports()
            history = []
        } catch { phase = .failure(ErrorText.display(error)) }
    }

    /// Another server: nothing of the previous one may stay on the screen
    func empty() {
        cancel()
        phase = .idle
        history = []
        historyLoaded = false
        titles = [:]
        selected = nil
    }

    /// What the page shows, for `get_view`
    var elements: [ViewState.Element] {
        var e: [ViewState.Element] = []
        switch phase {
        case .unsupported: e.append(.init(id: "performance_unsupported", kind: "text", text: String(localized: "This server cannot do the performance check yet. Please update it."), active: false))
        case .away: e.append(.init(id: "performance_away", kind: "text", text: String(localized: "The performance check works only at home, in the same network as the server."), active: false))
        case .failure(let t): e.append(.init(id: "performance_failure", kind: "text", text: t, active: false))
        case .running(let p):
            e.append(.init(id: "performance_state", kind: "text", text: PerformanceText.step(p.step), active: false, details: p.mbit.map { "\(PerformanceText.number($0)) Mbit/s" }))
            e.append(.init(id: "performance_cancel", kind: "button", text: String(localized: "Cancel")))
        case .idle, .done: break
        }
        if !isRunning, phase != .unsupported, phase != .away, let r = shown?.result {
            func finding(_ f: PerformanceFinding, _ id: String) {
                e.append(.init(id: id, kind: "text", text: PerformanceText.title(f), active: false,
                               details: [f.code.rawValue, PerformanceText.measured(f), PerformanceText.advice(f)].compactMap { $0 }.joined(separator: " · ")))
            }
            if let b = r.bottleneck { finding(b, "performance_result") } else {
                e.append(.init(id: "performance_result", kind: "text", text: r.incomplete ? String(localized: "No bottleneck found so far") : String(localized: "Everything is fast enough"), active: false))
            }
            for f in r.findings { finding(f, "performance_finding:\(f.code.rawValue)") }
            for p in r.playable {
                e.append(.init(id: "performance_playable:\(p.kind.rawValue)", kind: "text", text: PerformanceText.kind(p.kind), active: false, details: PerformanceText.grade(p.grade).text))
            }
        }
        if !isRunning, phase != .unsupported, phase != .away { e.append(.init(id: "performance_start", kind: "button", text: String(localized: "Start Check"))) }
        if !isRunning, !history.isEmpty || shown != nil { e.append(.init(id: "performance_export", kind: "button", text: String(localized: "Export …"))) }
        for r in history {
            e.append(.init(id: "performance_report:\(r.id ?? "")", kind: "text", text: PerformanceText.report(r), active: false, details: PerformanceText.date(r.createdAt)))
        }
        return e
    }

    // MARK: Playback log

    /// Runs as long as this film plays; the task is cancelled when it is closed or another one starts.
    func record(title: String, file: String?, server: ServerConnection, engine: PlaybackEngine, settings: AppSettings) async {
        guard settings.playbackLog, let client = server.client, let key = server.key, !server.isDemo else { return }
        let started = Self.now()
        let away = server.entered?.away == true
        func player() -> PlayerStatus { DeviceStatus.shared.current(away: away, matchFrameRate: settings.matchFrameRate) }
        let box = RecorderBox(PlaybackRecorder(titleId: title, fileId: file, startedAt: started, player: player()))
        Task {
            guard let t = try? await server.title(title), let v = t.variants.first(where: { $0.id == file }) else { return }
            box.r.demand(Demand(tech: v.tech))
        }
        var seconds = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { break }
            guard settings.playbackLog else { return }
            guard let m = engine.measuredValues else { continue }
            seconds += 1
            let at = Self.now()
            if box.r.tick(Self.tick(m), now: at) {
                // The path may have changed since the start (Wi-Fi instead of cable)
                box.r.player(player())
                Self.askServer(client, box, at)
            }
            if seconds % 5 == 0, !box.r.hasStart { box.r.start(ms: await engine.diagnostics().playbackStarts?.first(where: { $0.kind == "open" })?.shownMs) }
            // In case the system ends the app during the film
            if seconds % 60 == 0, let l = box.r.result() { logs.add(l, server: key) }
        }
        // The answer to a stall right before closing may still be on its way
        let logs = logs
        Task {
            if box.asking > 0 { try? await Task.sleep(for: .seconds(4)) }
            guard let l = box.r.result() else { return }
            logs.add(l, server: key)
            if !away { await logs.handIn(server: key, client: client) }
        }
    }

    /// Summaries from a time when the server was out of reach
    func handIn(_ server: ServerConnection) async {
        guard server.paired, server.entered?.away != true, let c = server.client, let k = server.key else { return }
        await logs.handIn(server: k, client: c)
    }

    @MainActor private final class RecorderBox {
        var r: PlaybackRecorder
        var asking = 0
        var lastAsked = -100.0
        init(_ r: PlaybackRecorder) { self.r = r }
    }

    /// State of the server while the film stands still. Twice, because the load of a disk is only known from two readings.
    private static func askServer(_ c: LibraryClient, _ box: RecorderBox, _ stall: String) {
        let t = ProcessInfo.processInfo.systemUptime
        guard t - box.lastAsked > 5 else { return }
        box.lastAsked = t
        box.asking += 1
        Task {
            defer { box.asking -= 1 }
            for pause in [0.0, 1.2] {
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
                do {
                    let r = try await c.sendMessage("GET", "/performance/machine", deadline: 3)
                    box.r.server(try WireProtocol.decoder.decode(MachineStatus.self, from: r.data), answered: true, stallAt: stall)
                } catch let e as ControlError where e.status != 502 {
                    // It answers, but does not say how it is (older server, away port)
                    return box.r.server(nil, answered: true, stallAt: stall)
                } catch { return box.r.server(nil, answered: false, stallAt: stall) }
            }
        }
    }

    private static func now() -> String { Date().formatted(.iso8601) }

    static func tick(_ m: PlaybackMetrics) -> PlaybackRecorder.Tick {
        // HLS: the system's player buffers itself; when it waits, it has nothing left
        let hls = m.state.hasPrefix("hls-")
        return .init(sample: PlaybackSample(position: m.position, receivedMbit: m.receivedMbit,
                                            networkBufferMB: hls ? (m.wasBuffering ? 0 : nil) : m.networkBufferMB,
                                            pictureLead: m.frameLead, cpuPercent: m.cpu),
                     stalls: m.hitches, stalledMs: m.hitchMs, stalling: m.wasBuffering, playing: m.state.hasSuffix("playing"), dropped: m.discarded)
    }
}

// MARK: - Texts

/// Heading and advice per finding; the English counterpart for the assistant is on the server (`PerformanceTexts`).
enum PerformanceText {
    static func number(_ x: Double?) -> String {
        guard let x else { return "–" }
        return x.formatted(.number.precision(.fractionLength(x < 10 && x != x.rounded() ? 1 : 0)))
    }

    static func title(_ f: PerformanceFinding) -> String {
        switch f.code {
        case .diskSlow, .diskSeeksSlow: String(localized: "The disk is too slow")
        case .diskSleeps: String(localized: "The disk has to wake up first")
        case .diskUnreachable: String(localized: "A folder cannot be reached")
        case .usbSlow: String(localized: "The disk is connected to a slow USB port")
        case .networkDriveSlow: String(localized: "The network drive is too slow")
        case .raidDegraded: String(localized: "A disk of the RAID has failed")
        case .raidSyncing: String(localized: "The RAID is being checked")
        case .serverLinkSlow: String(localized: "The server's network port is too slow")
        case .serverLinkErrors: String(localized: "The server's network cable causes errors")
        case .serverOnWifi: String(localized: "The server is connected by Wi-Fi")
        case .serverBusyForeign: String(localized: "Other programs keep the server busy")
        case .serverBusyOwn: String(localized: "The server is busy with its own work")
        case .serverSlow: String(localized: "The server's computer is too slow")
        case .serverDisksBusyForeign: String(localized: "Other programs keep the disks busy")
        case .serverHot: String(localized: "The server gets too hot")
        case .serverVoltage: String(localized: "The server gets too little power")
        case .serverSwapping: String(localized: "The server has too little memory")
        case .wifiSlow: String(localized: "The Wi-Fi is too slow")
        case .wifiUnsteady: String(localized: "The Wi-Fi is unsteady")
        case .networkSlow: String(localized: "The network is too slow")
        case .networkUnsteady: String(localized: "The network is unsteady")
        case .networkDelay: String(localized: "The server answers slowly")
        case .awaySlow: String(localized: "The connection from outside is too slow")
        case .playerHot: String(localized: "This device gets too hot")
        case .playerNo4K: String(localized: "This device cannot play 4K")
        case .frameRateNotMatched: String(localized: "The TV does not follow the film's frame rate")
        default: String(localized: "Another finding: \(f.code.rawValue)", comment: "A finding of a newer server that this app does not know")
        }
    }

    static func advice(_ f: PerformanceFinding) -> String {
        switch f.code {
        case .diskSlow: String(localized: "Check the connection and health of the disk. A disk that slows down is often about to fail.")
        case .diskSeeksSlow: String(localized: "Starting and skipping take longer than necessary. Check whether another program is using the disk.")
        case .diskSleeps: String(localized: "The first film of the evening starts later. A longer time until the disk goes to sleep avoids that.")
        case .diskUnreachable: String(localized: "Check cable and power of the disk.")
        case .usbSlow: String(localized: "Use a blue USB 3 port and a USB 3 cable.")
        case .networkDriveSlow: String(localized: "Every film crosses the network twice. A disk connected directly to the server is faster.")
        case .raidDegraded: String(localized: "Replace the disk soon. If another one fails, the films are lost.")
        case .raidSyncing: String(localized: "It is slower until that is finished. Check again afterwards.")
        case .serverLinkSlow: String(localized: "Use a network cable of category 5e or better and a gigabit port on the router.")
        case .serverLinkErrors: String(localized: "Try another cable and another port on the router.")
        case .serverOnWifi: String(localized: "Connect the server to the router with a cable.")
        case .serverBusyForeign: String(localized: "Let other programs on this computer work at a time when nobody is watching.")
        case .serverBusyOwn: String(localized: "Move converting into the night, under Settings > Jobs.")
        case .serverSlow: String(localized: "Disk and network are fast enough on their own, but the computer cannot keep up with both. A newer one solves that.")
        case .serverDisksBusyForeign: String(localized: "Move backups and downloads to a time when nobody is watching.")
        case .serverHot: String(localized: "Give it more air or a fan.")
        case .serverVoltage: String(localized: "Use the original power supply. Disks may need one of their own.")
        case .serverSwapping: String(localized: "Stop other programs on this computer or give it more memory.")
        case .wifiSlow, .wifiUnsteady: String(localized: "A network cable to this device solves it. Otherwise use 5 GHz and shorten the distance to the router.")
        case .networkSlow, .networkUnsteady: String(localized: "Check the cables, switches and powerline adapters between the server and this device.")
        case .networkDelay: String(localized: "Menus and skipping feel slow. Check what else is using the network.")
        case .awaySlow: String(localized: "Usually the upload speed of the internet connection at home is the limit.")
        case .playerHot: String(localized: "Give it more air. A closed cabinet is often the cause.")
        case .playerNo4K: String(localized: "4K films need a newer device.")
        case .frameRateNotMatched:
            String(localized: "Slow camera movements judder. Turn on “Match Frame Rate” in the Apple TV settings under Video and Audio > Match Content, and in the settings of this app.")
        default: ""
        }
    }

    /// "61 of 160 Mbit/s", with the name of the folder
    static func measured(_ f: PerformanceFinding) -> String? {
        let v = number(f.value), t = number(f.target)
        let value: String? = switch f.code {
        case .diskSlow, .usbSlow, .networkDriveSlow, .serverOnWifi, .serverSlow, .wifiSlow, .networkSlow, .awaySlow, .wifiUnsteady, .networkUnsteady:
            f.target == nil ? nil : String(localized: "\(v) Mbit/s measured, \(t) needed")
        case .serverLinkSlow: String(localized: "\(v) Mbit/s")
        case .diskSeeksSlow, .networkDelay: String(localized: "\(v) ms", comment: "Milliseconds")
        case .diskSleeps: String(localized: "\(v) seconds")
        case .serverLinkErrors: String(localized: "\(v) % of the packets")
        case .serverBusyForeign, .serverDisksBusyForeign: f.value == nil ? nil : String(localized: "\(v) % busy")
        case .serverHot: String(localized: "\(v) °C")
        default: nil
        }
        let parts = [f.source, value].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func step(_ s: PerformanceCheck.Step) -> String {
        switch s {
        case .server: String(localized: "Looking at the server")
        case .response: String(localized: "Measuring response time")
        case .disks: String(localized: "Measuring the disks")
        case .network: String(localized: "Measuring the network")
        case .film: String(localized: "Reading a film")
        case .evaluation: String(localized: "Evaluating")
        }
    }

    static func kind(_ k: Demand.Class) -> String {
        switch k {
        case .dvd: "DVD"
        case .bluray: "Blu-ray"
        case .uhd: "4K"
        default: k.rawValue
        }
    }

    static func grade(_ g: PerformanceResult.Grade) -> (text: String, symbol: String, color: Color) {
        switch g {
        case .good: (String(localized: "plays smoothly"), "checkmark.circle.fill", .success)
        case .tight: (String(localized: "just enough"), "exclamationmark.circle.fill", .warningText)
        case .poor: (String(localized: "will stall"), "xmark.circle.fill", .warningText)
        default: (String(localized: "not measured"), "questionmark.circle", .secondaryText)
        }
    }

    static func cause(_ c: PlaybackStall.Cause) -> String {
        switch c {
        case .wifi: String(localized: "Wi-Fi too slow")
        case .network: String(localized: "Network too slow")
        case .away: String(localized: "Connection from outside too slow")
        case .disk: String(localized: "Disk of the server busy")
        case .diskForeign: String(localized: "Other programs used the disks")
        case .serverForeign: String(localized: "Other programs used the server")
        case .serverOwn: String(localized: "Server busy with its own work")
        case .serverUnreachable: String(localized: "Server did not answer")
        case .player: String(localized: "This device did not keep up")
        case .playerHot: String(localized: "This device was too hot")
        default: String(localized: "Cause unknown")
        }
    }

    /// Causes of a playback, most frequent first: "3× Wi-Fi too slow, 1× Server did not answer"
    static func causes(_ p: PlaybackLog) -> String {
        Dictionary(grouping: p.stalls, by: \.cause).map { ($0.key, $0.value.count) }
            .sorted { ($1.1, $0.0.rawValue) < ($0.1, $1.0.rawValue) }.map { "\($0.1)× \(cause($0.0))" }.joined(separator: ", ")
    }

    /// One line of the history
    static func report(_ r: PerformanceReport) -> String {
        if let p = r.playback {
            let n = p.stalls.count + p.moreStalls
            if n == 0, let s = p.startMs, s >= PlaybackRecorder.slowStartMs { return String(localized: "Film took \(number(s / 1000)) seconds to start") }
            return n == 0 ? String(localized: "Film played without a stall") : String(localized: "Film with \(n) stalls: \(causes(p))")
        }
        guard let b = r.result?.bottleneck else { return String(localized: "Check: no bottleneck") }
        return String(localized: "Check: \(title(b))")
    }

    static func date(_ s: String?) -> String {
        s.flatMap { try? Date($0, strategy: .iso8601) }?.formatted(date: .abbreviated, time: .shortened) ?? ""
    }
}
