import CineviaProtocol
import CommonCrypto
import CryptoKit
import Foundation

/// What a person got from the owner of a library: a link or a short code (protocol tag `invitations`).
public enum InvitationInput: Sendable, Equatable {
    case code(InvitationCode)
    case link(InvitationLink)

    /// Typed or pasted text; nil if it is neither.
    public init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let l = InvitationLink(url: t) { self = .link(l) } else if let c = InvitationCode(t) { self = .code(c) } else { return nil }
    }

    /// `host:port`, in the order to try them
    public var addresses: [String] {
        switch self {
        case .code(let c): ["\(c.host):\(c.port)"]
        case .link(let l): l.addresses
        }
    }

    /// Name of the server for the question before connecting; a code carries none
    public var name: String? {
        guard case .link(let l) = self else { return nil }
        // Whoever made the link chose the name: it must not be able to continue the app's own sentence
        let s = String(String.UnicodeScalarView(l.name.unicodeScalars.filter {
            if $0 == "\u{2019}" { return true }  // apostrophe
            return switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned, .initialPunctuation, .finalPunctuation: false
            default: $0 != "\"" && $0 != "\u{201E}"
            }
        })).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : String(s.prefix(40))
    }

    /// First address for the same question, nil if it is not a plain one
    public var shownAddress: String? {
        guard let a = addresses.first, a.utf8.count <= 100, AwayAddress.split(a) != nil,
              a.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || ".-:[]".utf8.contains($0) })
        else { return nil }
        return a
    }

    var keyFingerprint: String? {
        if case .link(let l) = self { l.keyFingerprint } else { nil }
    }
}

/// Addresses of a server on the internet. The app resolves names itself and connects to the IP address: the exception for
/// self-signed certificates applies to IP addresses only (Info.plist), and the pinned key decides who answers.
public enum AwayAddress {
    /// `host:port` (IPv6 in brackets) to host and port; nil if it is not one
    public static func split(_ s: String) -> (host: String, port: Int)? {
        guard let k = URLComponents(string: "https://" + s), let h = k.host, !h.isEmpty, let p = k.port, (1...65535).contains(p),
              k.path.isEmpty, k.query == nil, k.fragment == nil, k.user == nil else { return nil }
        return (h.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), p)
    }

    /// `https://<ip>:<port>` for every address of the host
    public static func resolve(_ hostPort: String) async -> [String] {
        guard let (host, port) = split(hostPort) else { return [] }
        return await withCheckedContinuation { k in
            DispatchQueue.global(qos: .userInitiated).async { k.resume(returning: lookUp(host, port)) }
        }
    }

    /// Every address of the hosts, each once. A name can carry any number of them; more than 16 are not asked.
    public static func resolve(all hosts: [String]) async -> [String] {
        var out: [String] = []
        for h in hosts.prefix(8) { for r in await resolve(h) where !out.contains(r) { out.append(r) } }
        return Array(out.prefix(16))
    }

    private static func lookUp(_ host: String, _ port: Int) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var out: [String] = []
        var next = list
        while let a = next {
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(a.pointee.ai_addr, a.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                let url = a.pointee.ai_family == AF_INET6 ? "https://[\(ip.replacingOccurrences(of: "%", with: "%25"))]:\(port)" : "https://\(ip):\(port)"
                if !out.contains(url) { out.append(url) }
            }
            next = a.pointee.ai_next
        }
        return out
    }

    /// Does the server with this key answer here? Any HTTP answer counts. Sends no token. Without `fingerprint` any key does.
    public static func answers(_ address: String, fingerprint: String?, deadline: TimeInterval) async -> Bool {
        guard let u = URL(string: address + "/api/v2/health"), u.scheme == "https" else { return false }
        let k = URLSessionConfiguration.ephemeral
        k.timeoutIntervalForRequest = deadline
        k.timeoutIntervalForResource = deadline
        let pinner = CertificatePinner(fingerprint)
        let s = URLSession(configuration: k, delegate: pinner, delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        return (try? await s.data(from: u)) != nil && !pinner.rejected
    }

    /// The first of `addresses` where the server answers; all are asked at the same time, the order decides.
    public static func first(_ addresses: [String], fingerprint: String?, deadline: TimeInterval) async -> String? {
        let runs = addresses.map { a in (a, Task { await answers(a, fingerprint: fingerprint, deadline: deadline) }) }
        defer { for (_, t) in runs { t.cancel() } }
        for (a, t) in runs where await t.value { return a }
        return nil
    }
}

/// The server chooses its ID, and the app names keychain entries after it: only plain characters, so that an ID can never be
/// the name of another server's entry (`token.outside.<id>`, `token.<address>`).
public enum ServerID {
    public static func valid(_ s: String) -> Bool {
        (1...64).contains(s.utf8.count) && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x5F }
    }

    public static func require(_ s: String) throws {
        guard valid(s) else { throw ControlError("invalid_answer", "The server has an invalid ID.", status: 502) }
    }
}

/// The app's side of the mutual proof (`InvitationProof`)
enum InvitationKey {
    static func key(_ i: InvitationInput, keyFingerprint: String, rounds: Int = InvitationProof.rounds) -> [UInt8] {
        switch i {
        case .link(let l): hmac(Array(l.secret.utf8), InvitationProof.linkContext(keyFingerprint))
        case .code(let c): pbkdf2(c.secret, salt: Array(InvitationProof.codeSalt(keyFingerprint, c).utf8), rounds: rounds)
        }
    }

    static func hmac(_ key: [UInt8], _ message: String) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: key)))
    }

    static func proof(_ key: [UInt8], _ message: String) -> String { Data(hmac(key, message)).base64EncodedString() }

    /// Constant time
    static func fits(_ proof: String, _ key: [UInt8], _ message: String) -> Bool {
        guard let d = Data(base64Encoded: proof) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(d, authenticating: Data(message.utf8), using: SymmetricKey(data: key))
    }

    static func pbkdf2(_ password: [UInt8], salt: [UInt8], rounds: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        let status = password.withUnsafeBytes { p in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.bindMemory(to: CChar.self).baseAddress, password.count, salt, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &out, out.count)
        }
        precondition(status == kCCSuccess)
        return out
    }
}

/// Redeems an invitation: finds the server, proves the secret and checks that the server knows it too.
public enum InvitationClient {
    public struct Redeemed: Sendable {
        /// `https://<ip>:<port>` that answered
        public var address: String
        /// Key of the server, from now on the only one accepted
        public var fingerprint: String
        public var result: InvitationResult
    }

    public static func redeem(_ input: InvitationInput, device: Device) async throws -> Redeemed {
        let candidates = await AwayAddress.resolve(all: input.addresses)
        guard let address = await AwayAddress.first(candidates, fingerprint: input.keyFingerprint, deadline: 8) else {
            throw ControlError("server_unreachable", "No address of the invitation answers with the server's key.", status: 502)
        }
        return try await redeem(input, at: address, device: device, rounds: InvitationProof.rounds)
    }

    static func redeem(_ input: InvitationInput, at address: String, device: Device, rounds: Int) async throws -> Redeemed {
        // The away port only exists with protocol v2; asking for v1 would be two requests more
        ServerProtocol.shared.set(address, .v2)
        let first = LibraryClient(address: address, fingerprint: input.keyFingerprint, check: true)
        let r = try await first.sendMessage("POST", "/invitations/challenge")
        guard let seen = r.seenKey else { throw ControlError("fingerprint", "The server has no readable key.", status: 409) }
        let c = try JSONDecoder().decode(InvitationChallenge.self, from: r.data)
        let key = await Task.detached(priority: .userInitiated) { InvitationKey.key(input, keyFingerprint: seen, rounds: rounds) }.value
        let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
        var id: String?
        if case .link(let l) = input { id = l.id }
        let body = InvitationRedemption(
            challengeId: c.id, clientNonce: nonce,
            proof: InvitationKey.proof(key, InvitationProof.clientMessage(challenge: c.id, nonce: c.nonce, clientNonce: nonce)),
            invitationId: id, deviceName: String(device.name.prefix(64)), deviceKind: device.kind, platform: device.platform,
            capabilities: device.capabilities)
        // Only the key the proof was made for
        let second = LibraryClient(address: address, fingerprint: seen, check: true)
        let result = try await second.json(InvitationResult.self, "POST", "/invitations/redeem", body: body)
        let message = InvitationProof.serverMessage(challenge: c.id, nonce: c.nonce, clientNonce: nonce, token: result.token)
        guard InvitationKey.fits(result.serverProof, key, message) else {
            throw ControlError("fingerprint", "The server could not prove that the invitation is its own.", status: 409)
        }
        try ServerID.require(result.serverId)
        return Redeemed(address: address, fingerprint: seen, result: result)
    }
}
