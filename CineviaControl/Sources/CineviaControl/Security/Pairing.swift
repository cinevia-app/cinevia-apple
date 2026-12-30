import CineviaProtocol
import Foundation

/// Pairing via PIN, in the same form as at the server (`POST /pairing`; confirmed here with
/// `POST /api/v2/pairing/{id}/confirm`, at the server `/pairing/{id}/confirm`): a client asks, the app shows a
/// six-digit PIN on the screen, the client sends it back and receives a token. The PIN proves that someone sits in
/// front of the device.
///
/// Limits: one open request at a time, valid 5 minutes, discarded after 5 wrong PINs, at most 5 requests per address in
/// 10 minutes.
public final class Pairing: @unchecked Sendable {
    public struct Open: Sendable, Equatable {
        public var id: String
        public var pin: String
        public var deviceName: String
        public var platform: String
        public var validUntil: Date
        public var failedAttempts: Int
        public var role: Role
    }

    public static let validity: TimeInterval = 300
    public static let maxFailedAttempts = 5
    public static let tokenValidity: TimeInterval = 180 * 86_400
    static let window: TimeInterval = 600
    static let maxPerWindow = 5

    private let accessGrants: AccessGrantList
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var open: Open?
    /// Completed or discarded requests (for `GET /pairing/{id}`), status only.
    private var done: [String: PairingStatus] = [:]
    private var requestsPerAddress: [String: [Date]] = [:]
    /// Role for newly paired access grants.
    public var role: Role = .control
    public var fingerprint: (@Sendable () -> String?) = { nil }
    /// Update the user interface (show/hide the PIN).
    public var changed: (@Sendable (Open?) -> Void)?

    public init(accessGrants: AccessGrantList, now: @escaping @Sendable () -> Date = { Date() }) {
        self.accessGrants = accessGrants
        self.now = now
    }

    public var pendingRequest: Open? {
        lock.withLock {
            cleanOn()
            return open
        }
    }

    public func requests(_ a: PairingRequest, address: String?, role: Role? = nil) throws -> PairingProcess {
        let name = a.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64 else {
            throw ControlError("invalid_request", "device_name must have 1 to 64 characters.", status: 400)
        }
        let flow: (Open, PairingProcess) = try lock.withLock {
            cleanOn()
            let key = address ?? "?"
            let t = now()
            var list = (requestsPerAddress[key] ?? []).filter { t.timeIntervalSince($0) < Self.window }
            guard list.count < Self.maxPerWindow else {
                throw ControlError("too_many_requests", "Too many pairing requests, please try again later.", status: 429)
            }
            guard open == nil else {
                throw ControlError("pairing_in_progress", "A pairing is already waiting for its PIN.", status: 429)
            }
            list.append(t)
            requestsPerAddress[key] = list
            let o = Open(id: "pair-" + Random.hex(4), pin: Random.digits(6), deviceName: name, platform: a.platform,
                          validUntil: t.addingTimeInterval(Self.validity), failedAttempts: 0, role: role ?? self.role)
            open = o
            return (o, operationLocked(o, status: .waiting))
        }
        Audit.info("Pairing requested by \(address ?? "?") for \"\(name)\" (\(flow.0.id))")
        changed?(flow.0)
        return flow.1
    }

    public func status(_ id: String) -> PairingProcess? {
        lock.withLock {
            cleanOn()
            if let o = open, o.id == id { return operationLocked(o, status: .waiting) }
            if let s = done[id] { return PairingProcess(id: id, status: s, validUntil: TimeFormat.text(now())) }
            return nil
        }
    }

    public func confirm(_ id: String, code: String) throws -> PairingResult {
        enum Verdict { case ok(Open), wrong(Open?) }
        let origin: Verdict = try lock.withLock {
            cleanOn()
            guard var o = open, o.id == id else {
                if done[id] != nil {
                    throw ControlError("pairing_expired", "The pairing has expired or was discarded.", status: 410)
                }
                throw ControlError("not_found", "Pairing \(id) does not exist.", status: 404)
            }
            if constantTimeEqual(Array(code.utf8), Array(o.pin.utf8)) {
                open = nil
                done[id] = .paired
                return .ok(o)
            }
            o.failedAttempts += 1
            if o.failedAttempts >= Self.maxFailedAttempts {
                open = nil
                done[id] = .discarded
                return .wrong(nil)
            }
            open = o
            return .wrong(o)
        }
        switch origin {
        case .wrong(let o):
            Audit.warningText("Pairing \(id): wrong PIN\(o == nil ? ", discarded" : "")")
            changed?(o)
            if o == nil { throw ControlError("pairing_expired", "Too many wrong PINs, the pairing was discarded.", status: 410) }
            throw ControlError("wrong_code", "The PIN is not correct.", status: 400)
        case .ok(let o):
            changed?(nil)
            let (z, token) = try accessGrants.new(name: o.deviceName, role: o.role, validFor: Self.tokenValidity,
                                              origin: "pairing")
            Audit.info("Pairing \(id) confirmed: access grant \(z.id) \"\(z.name)\" role \(z.role.rawValue)")
            return PairingResult(deviceId: z.id, token: token, tokenId: z.id, permissions: z.role.permissions,
                                   fingerprint: fingerprint())
        }
    }

    /// Cancel from the screen.
    public func cancel() {
        lock.withLock {
            if let o = open { done[o.id] = .discarded }
            open = nil
        }
        changed?(nil)
    }

    /// Withdrawn by the client that asked (only it knows the id): the code disappears from the screen.
    @discardableResult
    public func withdraw(_ id: String) -> Bool {
        let hit = lock.withLock {
            guard open?.id == id else { return false }
            done[id] = .discarded
            open = nil
            return true
        }
        if hit { changed?(nil) }
        return hit
    }

    private func operationLocked(_ o: Open, status: PairingStatus) -> PairingProcess {
        PairingProcess(id: o.id, status: status, codeLength: o.pin.count, validUntil: TimeFormat.text(o.validUntil),
                       fingerprint: fingerprint(), deviceName: o.deviceName)
    }

    private func cleanOn() {
        if let o = open, o.validUntil <= now() {
            done[o.id] = .expired
            open = nil
            let f = changed
            DispatchQueue.main.async { f?(nil) }
        }
    }
}

enum TimeFormat {
    static func text(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }
}
