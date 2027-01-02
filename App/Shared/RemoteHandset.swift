#if os(iOS)
import CineviaControl
import CineviaProtocol
import Foundation
import Observation
import UIKit

/// This iPhone or iPad as the remote control of another Cinevia app (docs/control.md, role `remote`).
///
/// The remote is a card lying on top of the app: opening it changes nothing underneath, putting it away returns to
/// exactly the same place. It never starts playback on this device.
@MainActor
@Observable
final class RemoteHandset {
    enum Step: Equatable {
        case none
        /// "Use this iPhone as the remote?"
        case question(RemoteDevice)
        /// The code is on the other device's screen
        case code(RemoteDevice, pairing: String)
        case control
    }

    private(set) var step: Step = .none
    private(set) var devices: [RemoteDevice] = []
    private var saved: RemotePairings
    var pairings: [RemotePairing] { saved.list }
    /// The controlled device
    private(set) var currentID: String?
    private(set) var state: PlaybackState?
    /// When `state` arrived; the position runs on from here
    private(set) var stateAt = Date.distantPast
    private(set) var lost = false
    /// The other device no longer accepts this pairing (revoked there, expired, new certificate)
    private(set) var revoked = false
    private(set) var isWorking = false
    /// "Play on …" is under way: title id
    private(set) var starting: String?
    var message: String?
    /// `message` only says that there was no answer; gone with the next one
    @ObservationIgnored private var messageIsConnection = false
    /// The last "Play on …" counts
    @ObservationIgnored private var starts = 0

    @ObservationIgnored private let browser: RemoteBrowser
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var client: RemoteClient?
    /// Address, fingerprint and token `client` was made for
    @ObservationIgnored private var clientFor: [String] = []
    /// Track that "What was that?" switched on and that goes off again by itself
    @ObservationIgnored private var helpTrack: Int?
    /// Whether the question may appear by itself right now (not in the middle of a film on this device)
    @ObservationIgnored var mayAsk: () -> Bool = { true }
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var subtitlesOff: Task<Void, Never>?
    @ObservationIgnored private var running = false
    /// Counts commands: a state requested before the last press must not overwrite its answer
    @ObservationIgnored private var presses = 0
    @ObservationIgnored private var failures = 0
    /// Ids of declined devices
    private static let declinedKey = "remote.declined", currentKey = "remote.current"

    init(ownID: String, keychain: String) {
        saved = RemotePairings(store: KeychainStore(service: keychain + ".remote", account: "pairings"))
        browser = RemoteBrowser(service: Product.bonjourService, ownID: ownID)
        #if DEBUG || TESTMODE
        // UI test: start without pairings and refusals
        if LaunchArguments.value("-remote-forget-all") != nil {
            for p in pairings { saved.remove(p.id) }
            save()
            defaults.removeObject(forKey: Self.declinedKey)
        }
        #endif
        chooseCurrent()
        browser.changed = { [weak self] in self?.found($0) }
    }

    private func chooseCurrent() {
        let last = defaults.string(forKey: Self.currentKey)
        currentID = pairings.first { $0.id == last }?.id ?? pairings.first?.id
    }

    /// App in front: pairings the keychain did not give out at launch, changes it did not take
    func readAgain() {
        saved.readAgain()
        if currentID == nil { chooseCurrent() }
    }

    var current: RemotePairing? { pairings.first { $0.id == currentID } }
    var isOpen: Bool { step != .none }
    /// The current device is announced on the network
    var isReachable: Bool { devices.contains { $0.id == currentID } && !lost }
    /// Bar at the bottom of the app and "Play on …" in the detail page
    var available: RemotePairing? { isReachable ? current : nil }
    /// Bar at the bottom of the app; also after a revocation, because the way to pairing again leads through the card
    var shownInBar: RemotePairing? { revoked && devices.contains { $0.id == currentID } ? current : available }
    var unpaired: [RemoteDevice] { devices.filter { d in !pairings.contains { $0.id == d.id } } }

    // MARK: Lifecycle

    func start() {
        guard !running else { return }
        running = true
        browser.start()
        connect()
    }

    /// Background: no connection stays open; the card stays where it is.
    func pause() {
        running = false
        browser.stop()
        poll?.cancel()
        poll = nil
    }

    private func found(_ list: [RemoteDevice]) {
        let before = devices.first { $0.id == currentID }
        devices = list
        if let now = devices.first(where: { $0.id == currentID }) {
            if now != before || client == nil {
                revoked = false
                connect()
            }
        } else if step == .none, let other = pairings.first(where: { p in devices.contains { $0.id == p.id } }) {
            // The last device is off, another paired one is there: the bar names it
            change(to: other.id)
        }
        ask()
    }

    /// Asks by itself only for an Apple TV and only once; everything else is in the settings and in the device list of the card.
    func ask() {
        guard running, mayAsk() else { return }
        #if DEBUG || TESTMODE
        // UI tests against a given server: any Apple TV on the network would put the question over the page under test
        if LaunchArguments.value("-server") != nil { return }
        #endif
        let declined = defaults.stringArray(forKey: Self.declinedKey) ?? []
        if step == .none, pairings.isEmpty, !saved.unread, let d = unpaired.first(where: { $0.platform == "tvos" && !declined.contains($0.id) }) {
            step = .question(d)
        }
    }

    // MARK: Card

    func open() {
        message = nil
        if current != nil { step = .control } else if let d = unpaired.first { step = .question(d) }
        connect()
    }

    func putAway() {
        switch step {
        case .question(let d): decline(d)
        case .code(let d, let id):
            decline(d)
            // The code should not stay on the other screen
            Task {
                let c = RemoteClient(address: d.address, fingerprint: d.fingerprint, token: nil)
                try? await c.withdrawPairing(id)
                c.close()
            }
        default: break
        }
        message = nil
        step = .none
        connect()
    }

    private func decline(_ d: RemoteDevice) {
        var l = defaults.stringArray(forKey: Self.declinedKey) ?? []
        guard !l.contains(d.id) else { return }
        l.append(d.id)
        defaults.set(l, forKey: Self.declinedKey)
    }

    func select(_ id: String) {
        guard pairings.contains(where: { $0.id == id }) else { return }
        defaults.set(id, forKey: Self.currentKey)
        step = .control
        change(to: id)
    }

    private func change(to id: String?) {
        subtitlesOffNow()
        currentID = id
        state = nil
        lost = false
        revoked = false
        failures = 0
        message = nil
        starting = nil
        connect()
    }

    /// Question for a certain device (settings)
    func offer(_ d: RemoteDevice) {
        message = nil
        step = .question(d)
    }

    /// After a revocation: have a new code shown
    func pairAgain() async {
        guard let d = devices.first(where: { $0.id == currentID }) else { return retry() }
        await pair(d)
    }

    // MARK: Pairing

    func pair(_ d: RemoteDevice) async {
        let before = step
        await work {
            let c = RemoteClient(address: d.address, fingerprint: d.fingerprint, token: nil)
            defer { c.close() }
            let p = try await c.requestPairing(name: UIDevice.current.name,
                                               kind: UIDevice.current.userInterfaceIdiom == .pad ? .tablet : .phone, platform: AppFacade.platform)
            guard self.step == before else {
                // Put away meanwhile: the card does not come back, the code does not stay over there
                try? await c.withdrawPairing(p.id)
                return
            }
            self.step = .code(d, pairing: p.id)
        }
    }

    /// `name`: what the person calls the device; the Apple TV itself only reports "Apple TV" on the network.
    func confirm(_ code: String, name: String) async {
        guard case .code(let d, let id) = step else { return }
        await work {
            let c = RemoteClient(address: d.address, fingerprint: d.fingerprint, token: nil)
            defer { c.close() }
            let r: PairingResult
            do { r = try await c.confirmPairing(id, code: code) } catch let e as ControlError where e.code == "pairing_expired" || e.code == "not_found" {
                self.step = .question(d)
                throw ControlError(e.code, String(localized: "The code is no longer valid. Please have a new one shown."))
            }
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.saved.put(RemotePairing(id: d.id, name: n.isEmpty ? d.name : n, fingerprint: d.fingerprint, token: r.token, issued: Date()))
            self.save()
            // Put away meanwhile: paired, but the card stays away
            if self.step == .code(d, pairing: id) { self.select(d.id) } else { self.change(to: d.id) }
            self.reportUnsaved()
        }
    }

    /// Forget the device here; the other side keeps its entry until it is revoked there or expires.
    func forget(_ id: String) {
        saved.remove(id)
        save()
        if currentID == id {
            step = .none
            change(to: pairings.first?.id)
            reportUnsaved()
        }
    }

    private func save() {
        saved.save()
        reportUnsaved()
    }

    private func reportUnsaved() {
        if saved.unsaved { message = String(localized: "The pairing could not be saved on this device. Cinevia keeps trying.") }
    }

    private func work(_ a: @escaping @MainActor () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        message = nil
        defer { isWorking = false }
        do { try await a() } catch { message = Self.text(error) }
    }

    static func text(_ error: Error) -> String {
        switch (error as? ControlError)?.code {
        case "wrong_code": String(localized: "That code is not right. Please look again.")
        case "device_unreachable": String(localized: "The device does not answer. Is Cinevia open there?")
        case "fingerprint": String(localized: "The device identifies itself differently than before. Please pair it again.")
        case "nothing_playing": String(localized: "Nothing is playing there right now.")
        case "too_many_requests", "pairing_in_progress": String(localized: "A code was requested only just now. Please wait a few minutes and try again.")
        case "no_server", "server_not_connected": String(localized: "That device is not connected to your media server.")
        default: String(localized: "That did not work. Please try again.")
        }
    }

    // MARK: State

    /// (Re)starts asking for the state; keeps the open connection if it is still the right one.
    private func connect(anew: Bool = false) {
        poll?.cancel()
        poll = nil
        guard running, let p = current, let d = devices.first(where: { $0.id == p.id }) else {
            disconnect()
            // Not there (yet); `found` connects as soon as it is
            if running, current != nil { lost = true }
            return
        }
        // The fingerprint of the pairing counts, not the one announced now
        let key = [d.address, p.fingerprint, p.token]
        if anew || client == nil || key != clientFor {
            disconnect()
            client = RemoteClient(address: d.address, fingerprint: p.fingerprint, token: p.token)
            clientFor = key
        }
        guard !revoked, let c = client else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh(c)
                if self.saved.unsaved { self.readAgain() }
                if !self.lost, let p = self.current, p.needsRenewal(at: Date()) { await self.renew(p, c) }
                // Asking on would only count as wrong tokens over there
                if self.revoked { return }
                // Open card: once per second; only the bar: rarely
                try? await Task.sleep(for: self.step == .control ? .seconds(1) : .seconds(4))
            }
        }
    }

    private func disconnect() {
        client?.close()
        client = nil
        clientFor = []
    }

    /// Not tied to `poll`: cancelled between question and answer, the new token would be lost and the old one already invalid.
    private func renew(_ p: RemotePairing, _ c: RemoteClient) async {
        await Task {
            guard let token = try? await c.renewToken(), var new = pairings.first(where: { $0.id == p.id && $0.token == p.token }) else { return }
            new.token = token
            new.issued = Date()
            saved.put(new)
            save()
            guard currentID == p.id else { return }
            // A press between question and answer still carried the old token
            revoked = false
            lost = false
            failures = 0
            connect()
        }.value
    }

    private func refresh(_ c: RemoteClient) async {
        let n = presses
        do {
            let s = try await c.state()
            guard !Task.isCancelled, c === client else { return }
            failures = 0
            lost = false
            if messageIsConnection { message = nil; messageIsConnection = false }
            if n == presses { adopt(s) }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), c === client else { return }
            failed(error)
        }
    }

    private func adopt(_ s: PlaybackState) {
        state = s
        stateAt = Date()
    }

    private func failed(_ error: Error) {
        let e = error as? ControlError
        if e?.status == 401 || e?.code == "fingerprint" {
            // Revoked on the other device, expired, or another device under this id
            revoked = true
            lost = true
        } else if e?.status == 403 {
            // Remote control was switched off over there
            lost = true
        } else if e?.code == "device_unreachable" {
            failures += 1
            if failures >= 2 { lost = true }
        }
    }

    func retry() {
        failures = 0
        message = nil
        revoked = false
        browser.stop()
        browser.start()
        connect(anew: true)
    }

    /// Position now, running on between two answers
    func position(at now: Date) -> Double {
        guard let s = state, let p = s.position else { return 0 }
        let x = s.status == .playing ? p + max(0, now.timeIntervalSince(stateAt)) : p
        return min(x, s.duration ?? x)
    }

    // MARK: Control

    @discardableResult
    func send(_ command: ControlCommand) async -> Bool {
        guard let c = client else { return false }
        presses += 1
        let n = presses
        // Show the press at once; the answer follows
        if command.command == .pause || command.command == .next, let before = state {
            let p = position(at: Date())
            state = before
            state?.status = command.command == .pause ? .paused : .playing
            state?.position = p
            stateAt = Date()
        }
        do {
            let s = try await c.control(command)
            guard c === client else { return true }
            lost = false
            failures = 0
            message = nil
            if n == presses { adopt(s) }
            return true
        } catch {
            guard c === client, !(error is CancellationError) else { return false }
            failed(error)
            if !lost {
                message = Self.text(error)
                messageIsConnection = (error as? ControlError)?.code == "device_unreachable"
            }
            await refresh(c)
            return false
        }
    }

    func toggle() async { await send(ControlCommand(command: state?.status == .playing ? .pause : .next)) }
    func skip(_ s: Double) async { await send(ControlCommand(command: .relative, seconds: s)) }
    func jump(_ s: Double) async { await send(ControlCommand(command: .jump, position: s)) }

    /// "What was that?": a few seconds back with subtitles, which go away again by themselves if they were off before.
    func whatWasThat() async {
        guard let c = client else { return }
        if let t = helpTrack, state?.subtitleTrack == t {
            // Pressed again: the subtitles stay a little longer
            subtitlesLater(t)
        } else if state?.subtitleTrack == nil {
            do {
                let tracks = try await c.tracks().filter(\.playable)
                let language = tracks.first { $0.kind == "audio" && $0.selected }?.language
                let subtitles = tracks.filter { $0.kind == "subtitle" && $0.forced != true }
                if let t = subtitles.first(where: { $0.language == language }) ?? subtitles.first {
                    if await send(ControlCommand(command: .subtitles, track: t.number)), c === client { subtitlesLater(t.number) }
                } else {
                    message = String(localized: "This film has no subtitles, it only goes back.")
                }
            } catch { failed(error) }
        }
        let m = message
        await skip(-12)
        if message == nil { message = m }
    }

    /// Also when the remote was put away meanwhile; not if other subtitles were chosen.
    private func subtitlesLater(_ track: Int) {
        helpTrack = track
        subtitlesOff?.cancel()
        // Also when the iPhone is locked meanwhile
        let time = BackgroundTime()
        subtitlesOff = Task { [weak self] in
            defer { time.end() }
            try? await Task.sleep(for: .seconds(22))
            guard !Task.isCancelled, let self else { return }
            self.helpTrack = nil
            if self.state?.subtitleTrack == track { await self.send(ControlCommand(command: .subtitles)) }
        }
    }

    /// Another device is chosen: the subtitles do not stay on at the previous one.
    private func subtitlesOffNow() {
        subtitlesOff?.cancel()
        guard let t = helpTrack else { return }
        helpTrack = nil
        guard state?.subtitleTrack == t, clientFor.count == 3 else { return }
        let c = RemoteClient(address: clientFor[0], fingerprint: clientFor[1], token: clientFor[2])
        Task {
            _ = try? await c.control(ControlCommand(command: .subtitles))
            c.close()
        }
    }

    /// Hands an invitation over to the controlled device, which then asks on its own screen; nil or what went wrong
    func invite(_ link: InvitationLink) async -> String? {
        guard let c = client else { return Self.text(ControlError("device_unreachable", "")) }
        do {
            try await c.invite(link)
            return nil
        } catch {
            return (error as? ControlError)?.status == 403
                ? String(localized: "Cinevia on that device is too old for this. Please update it there first.") : Self.text(error)
        }
    }

    /// Starts a title on the controlled device and opens the card. Nothing starts here. The last choice counts.
    func playThere(_ titleID: String, position: Double?) async {
        guard let c = client else { return }
        let id = currentID
        step = .control
        presses += 1
        starts += 1
        let n = starts
        message = nil
        starting = titleID
        do {
            let s = try await c.play(titleID: titleID, position: position)
            // Meanwhile another title or another device was chosen
            guard n == starts, id == currentID else { return }
            starting = nil
            presses += 1
            adopt(s)
        } catch {
            guard n == starts, id == currentID else { return }
            starting = nil
            if !(error is CancellationError) { message = Self.text(error) }
        }
    }
}

/// Lets a short task finish after the app went to the background (up to about 30 s).
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() { id = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.end() } } }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
