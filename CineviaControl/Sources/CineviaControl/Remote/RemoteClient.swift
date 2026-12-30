import CineviaMCP
import CineviaProtocol
import Foundation
import os

/// The other side of `ControlService`: one paired Cinevia app that this app controls. One session for all requests, so
/// that a button press does not pay for a new TLS handshake.
public final class RemoteClient: Sendable {
    /// https://host:port
    public let address: String
    private let token: String?
    private let session: URLSession
    private let pinner: CertificatePinner
    /// Requests under way and whether `close` was called: a task on an invalidated URLSession would end the app
    private let use = OSAllocatedUnfairLock(initialState: (running: 0, closed: false))

    /// `fingerprint`: of the certificate (hex), from Bonjour or the pairing. Always required, a remote never trusts blindly.
    public init(address: String, fingerprint: String, token: String?) {
        self.address = address
        self.token = token
        pinner = CertificatePinner(fingerprint)
        let k = URLSessionConfiguration.ephemeral
        k.timeoutIntervalForRequest = 5
        k.waitsForConnectivity = false
        session = URLSession(configuration: k, delegate: pinner, delegateQueue: nil)
    }

    /// Requests under way still finish, new ones end with `CancellationError`.
    public func close() {
        let idle = use.withLock { u in
            guard !u.closed else { return false }
            u.closed = true
            return u.running == 0
        }
        if idle { session.finishTasksAndInvalidate() }
    }

    private func enter() throws {
        try use.withLock { u in
            if u.closed { throw CancellationError() }
            u.running += 1
        }
    }

    private func leave() {
        let last = use.withLock { u in
            u.running -= 1
            return u.closed && u.running == 0
        }
        if last { session.finishTasksAndInvalidate() }
    }

    func sendData(_ method: String, _ path: String, _ body: Data?, timeout: TimeInterval = 5) async throws -> Data {
        guard let url = URL(string: address + "/api/v2" + path) else { throw ControlError("invalid_request", "Address unreadable.", status: 400) }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = timeout
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        try enter()
        defer { leave() }
        let d: Data, a: URLResponse
        do {
            (d, a) = try await session.data(for: r)
        } catch {
            if pinner.rejected { throw ControlError("fingerprint", "The device's certificate changed, pair again.", status: 409) }
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw ControlError("device_unreachable", error.localizedDescription, status: 502)
        }
        let status = (a as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let p = try? JSONValue.readInto(d)
            throw ControlError(p?["code"]?.text ?? "device_error", p?["detail"]?.text ?? "HTTP \(status)", status: status)
        }
        return d
    }

    // MARK: Pairing (the device shows the code)

    public func requestPairing(name: String, kind: DeviceKind, platform: String) async throws -> PairingProcess {
        let a = PairingRequest(deviceName: name, deviceKind: kind, platform: platform)
        return try JSONDecoder().decode(PairingProcess.self, from: try await sendData("POST", "/pairing?scope=remote", try JSONEncoder().encode(a)))
    }

    public func confirmPairing(_ id: String, code: String) async throws -> PairingResult {
        let d = try await sendData("POST", "/pairing/\(id)/confirm", try JSONEncoder().encode(PairingConfirmation(code: code)))
        return try JSONDecoder().decode(PairingResult.self, from: d)
    }

    /// The person cancelled: the code disappears from the device's screen.
    public func withdrawPairing(_ id: String) async throws { _ = try await sendData("DELETE", "/pairing/\(id)", nil) }

    /// New token with the full validity from now on; the previous one stops working at once.
    public func renewToken() async throws -> String {
        struct Answer: Decodable { var token: String }
        return try JSONDecoder().decode(Answer.self, from: try await sendData("POST", "/tokens/renew", nil)).token
    }

    // MARK: Control

    public func state() async throws -> PlaybackState {
        try JSONDecoder().decode(PlaybackState.self, from: try await sendData("GET", "/state", nil))
    }

    public struct Track: Decodable, Sendable {
        public var number: Int
        public var kind: String
        public var language: String
        public var playable: Bool
        public var selected: Bool
        public var forced: Bool?
    }

    public func tracks() async throws -> [Track] {
        struct List: Decodable { var tracks: [Track] }
        return try JSONDecoder().decode(List.self, from: try await sendData("GET", "/tracks", nil)).tracks
    }

    /// Hands an invitation over: the device asks on its screen whether to connect.
    public func invite(_ link: InvitationLink) async throws {
        _ = try await sendData("POST", "/link", try JSONEncoder().encode(["url": link.url()]), timeout: 15)
    }

    /// Hands an invitation over to the device whose QR code was scanned, without a pairing.
    public static func handOver(_ link: InvitationLink, to target: HandOverLink) async throws {
        let body = try JSONEncoder().encode(InvitationReceiver.HandOver(secret: target.secret, url: link.url()))
        var last: Error = ControlError("device_unreachable", "No address.", status: 502)
        for a in target.addresses {
            let c = RemoteClient(address: "https://" + a, fingerprint: target.fingerprint, token: nil)
            defer { c.close() }
            do {
                _ = try await c.sendData("POST", "/handover", body, timeout: 8)
                return
            } catch let e as ControlError where e.code == "device_unreachable" { last = e }
        }
        throw last
    }

    /// Starts a title of the media server on the device. Answers once it is open, which can take a while.
    public func play(titleID: String, position: Double?) async throws -> PlaybackState {
        let d = try await sendData("POST", "/playback", try JSONEncoder().encode(PlaybackStart(titleId: titleID, position: position)), timeout: 60)
        return try JSONDecoder().decode(PlaybackState.self, from: d)
    }

    /// Runs a command; the answer carries the state afterwards. A jump in a large disc image can take several seconds.
    public func control(_ command: ControlCommand) async throws -> PlaybackState {
        let d = try await sendData("POST", "/commands", try JSONEncoder().encode(command), timeout: 15)
        guard let s = try JSONValue.readInto(d)["state"] else { throw ControlError("device_error", "State missing in the answer.", status: 502) }
        return try JSONDecoder().decode(PlaybackState.self, from: s.data())
    }
}
