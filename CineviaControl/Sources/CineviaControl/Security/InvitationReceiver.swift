import CineviaMCP
import CineviaProtocol
import Foundation
import os

/// Content of the QR code an Apple TV shows so that an iPhone hands an invitation over: where it listens, its certificate and
/// a one-time secret. Only addresses of the home network count, so that a code from elsewhere cannot send an invitation away.
public struct HandOverLink: Sendable, Equatable {
    public static let page = "cinevia://receive"
    /// `host:port`, IPv6 in brackets
    public var addresses: [String]
    /// Fingerprint of the certificate (hex)
    public var fingerprint: String
    public var secret: String

    public init(addresses: [String], fingerprint: String, secret: String) {
        self.addresses = addresses; self.fingerprint = fingerprint; self.secret = secret
    }

    public var url: String { Self.page + "#v=1&a=" + addresses.joined(separator: ",") + "&k=" + fingerprint + "&t=" + secret }

    public init?(url: String) {
        guard url.utf8.count <= 1024, url.hasPrefix(Self.page + "#") else { return nil }
        var f: [String: String] = [:]
        for part in url.dropFirst(Self.page.count + 1).split(separator: "&") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2, f.updateValue(kv[1], forKey: kv[0]) == nil else { return nil }
        }
        guard f["v"] == "1", let a = f["a"]?.split(separator: ",").map(String.init), (1...4).contains(a.count),
              a.allSatisfy(Self.isHome), let k = f["k"], k.count == 64, k.allSatisfy(\.isHexDigit),
              let t = f["t"], t.count == 32, t.allSatisfy(\.isHexDigit) else { return nil }
        self.init(addresses: a, fingerprint: k, secret: t)
    }

    /// A private IP address with a port; no names, they could lead anywhere
    static func isHome(_ hostPort: String) -> Bool {
        guard let (host, _) = AwayAddress.split(hostPort) else { return false }
        var v4 = in_addr(), v6 = in6_addr()
        guard inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1 else { return false }
        return ServerReachability.isLocal(host)
    }
}

/// Takes one invitation from an iPhone while the QR code is on the screen (`POST /api/v2/handover`, without a token).
public final class InvitationReceiver: Sendable {
    public static let validity: TimeInterval = 120
    public typealias Taker = @Sendable (InvitationLink) async -> Void

    struct HandOver: Codable { var secret: String, url: String }
    private struct Open { var secret: String, until: Date, take: Taker }
    private let open = OSAllocatedUnfairLock<Open?>(initialState: nil)

    public init() {}

    /// Starts anew: the previous secret no longer counts.
    func start(now: Date = Date(), _ take: @escaping Taker) -> String {
        let secret = Random.hex(16)
        open.withLock { $0 = Open(secret: secret, until: now + Self.validity, take: take) }
        return secret
    }

    func stop() { open.withLock { $0 = nil } }

    /// Once and only with the secret from the screen; a wrong one changes nothing (128 bits, nobody tries them all).
    func receive(_ body: Data, now: Date = Date()) async -> HTTPResponse {
        guard let h = try? JSONDecoder().decode(HandOver.self, from: body), let link = InvitationLink(url: h.url) else {
            return Response.problem(400, "invalid_request", "secret and url of an invitation required.")
        }
        let take: Taker? = open.withLock { o in
            guard let e = o, now < e.until, constantTimeEqual(Array(e.secret.utf8), Array(h.secret.utf8)) else { return nil }
            o = nil
            return e.take
        }
        guard let take else { return Response.problem(403, "handover_expired", "No matching code is on the screen.") }
        await take(link)
        return HTTPResponse(status: 204, header: [], content: .data(Data()))
    }
}
