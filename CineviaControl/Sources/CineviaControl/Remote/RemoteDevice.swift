import Foundation
import Network

/// A Cinevia app on the network that can be controlled.
public struct RemoteDevice: Sendable, Equatable, Identifiable {
    public var id: String
    /// Name announced on the network
    public var name: String
    public var address: String
    public var fingerprint: String
    /// tvos, ios, macos
    public var platform = ""

    /// From the TXT record of `ControlService`; nil for apps that do not offer remote control (before this version).
    public static func from(name: String, address: String, txt: [String: String]) -> RemoteDevice? {
        guard txt["remote"] == "1", let id = txt["id"], !id.isEmpty, let f = txt["fingerprint"], !f.isEmpty else { return nil }
        return RemoteDevice(id: id, name: name, address: address, fingerprint: f, platform: txt["platform"] ?? "")
    }
}

/// Pairing kept by the controlling app (keychain).
public struct RemotePairing: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var fingerprint: String
    public var token: String
    /// When the token was issued
    public var issued: Date?

    /// Tokens are valid for 180 days (`Pairing.tokenValidity`); renewed after a third of that, so that whoever uses the
    /// remote now and then never has to pair again.
    public func needsRenewal(at now: Date) -> Bool { now.timeIntervalSince(issued ?? .distantPast) > Pairing.tokenValidity / 3 }

    public init(id: String, name: String, fingerprint: String, token: String, issued: Date? = nil) {
        self.issued = issued
        self.id = id
        self.name = name
        self.fingerprint = fingerprint
        self.token = token
    }
}

/// Looks for Cinevia apps via Bonjour. `ownID` is left out (this app announces itself as well).
@MainActor
public final class RemoteBrowser {
    private var browser: NWBrowser?
    private var generation = 0
    private let service: String
    private let ownID: String
    public var changed: (([RemoteDevice]) -> Void)?

    public init(service: String, ownID: String) {
        self.service = service
        self.ownID = ownID
    }

    public func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: service, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in await self?.adopt(results) }
        }
        b.stateUpdateHandler = { [weak self, weak b] state in
            switch state {
            case .waiting, .failed:
                // Without the "Local Network" permission the browser does not always recover by itself
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3))
                    guard let self, let b, self.browser === b else { return }
                    self.stop()
                    self.start()
                }
            default: break
            }
        }
        browser = b
        b.start(queue: .main)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        generation += 1
    }

    private func adopt(_ results: Set<NWBrowser.Result>) async {
        generation += 1
        let g = generation
        var list: [RemoteDevice] = []
        for r in results {
            guard case .service(let name, _, _, _) = r.endpoint, case .bonjour(let txt) = r.metadata,
                  let probe = RemoteDevice.from(name: name, address: "", txt: txt.dictionary), probe.id != ownID,
                  !list.contains(where: { $0.id == probe.id }), let host = await Self.resolve(r.endpoint) else { continue }
            var d = probe
            d.address = "https://" + host
            list.append(d)
        }
        // A newer result arrived while resolving
        guard g == generation else { return }
        changed?(list.sorted { ($0.name, $0.id) < ($1.name, $1.id) })
    }

    /// Bonjour service to host:port (connects briefly and reads the remote endpoint)
    nonisolated static func resolve(_ e: NWEndpoint) async -> String? {
        let c = NWConnection(to: e, using: .tcp)
        let once = Deadline.OnceFlag<String?>()
        defer { c.cancel() }
        return try? await withCheckedThrowingContinuation { (k: CheckedContinuation<String?, Error>) in
            once.set(k)
            c.stateUpdateHandler = { z in
                switch z {
                case .ready:
                    var s: String?
                    if case .hostPort(let h, let p) = c.currentPath?.remoteEndpoint { s = BonjourAddress.hostPort(h, p) }
                    once.done(.success(s))
                case .failed, .cancelled: once.done(.success(nil))
                default: break
                }
            }
            c.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { once.done(.success(nil)) }
        }
    }
}
