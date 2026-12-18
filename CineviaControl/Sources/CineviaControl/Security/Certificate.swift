import CryptoKit
import Foundation
import Network
import Security

/// Self-signed X.509 certificate for the TLS listener on the LAN: ECDSA P-256, SHA-256, SAN, EKU serverAuth. Apple
/// platforms can verify certificates but not issue them; this is exactly the one form the service needs. Taken from
/// Nemeton (NemetonPairing, SelfSignedCertificate), tested there against SecTrust, curl, Node and Python.
struct SelfSignedCertificate {
    var organization: String
    var name: String
    var dnsNames: [String]
    var ipAddresses: [String]
    var validFrom: Date
    var validUntil: Date
    /// Uncompressed, `04 || X || Y` (65 bytes).
    var publicKey: Data
    var serialNumber: [UInt8] = SelfSignedCertificate.randomSerialNumber()

    enum Problem: Error, Equatable {
        case invalidKey
        case noAlternativeName
        case invalidAddress(String)
    }

    /// `sign` receives the TBS bytes and returns the DER signature
    /// (`SecKeyCreateSignature` with `.ecdsaSignatureMessageX962SHA256`).
    func asn1(sign: (Data) throws -> Data) throws -> Data {
        guard publicKey.count == 65, publicKey.first == 0x04 else { throw Problem.invalidKey }
        let tbs = try tbsCertificate()
        let signature = try sign(Data(tbs))
        return Data(DER.sequence(tbs, Self.ecdsaWithSHA256, DER.bitString(Array(signature))))
    }

    func tbsCertificate() throws -> [UInt8] {
        let n = DER.sequence(
            DER.amount(DER.sequence(DER.oid("2.5.4.10"), DER.utf8(organization))),
            DER.amount(DER.sequence(DER.oid("2.5.4.3"), DER.utf8(name)))
        )
        let spki = DER.sequence(
            DER.sequence(DER.oid("1.2.840.10045.2.1"), DER.oid("1.2.840.10045.3.1.7")),
            DER.bitString(Array(publicKey))
        )
        let keyID = Array(Insecure.SHA1.hash(data: publicKey))
        var names: [UInt8] = []
        for dns in dnsNames where !dns.isEmpty { names += DER.tlv(0x82, Array(dns.utf8)) }
        for ip in ipAddresses {
            if let v4 = IPv4Address(ip), !ip.contains(":") {
                names += DER.tlv(0x87, Array(v4.rawValue))
            } else if let v6 = IPv6Address(ip) {
                names += DER.tlv(0x87, Array(v6.rawValue))
            } else {
                throw Problem.invalidAddress(ip)
            }
        }
        guard !names.isEmpty else { throw Problem.noAlternativeName }
        // Without keyUsage (otherwise OpenSSL 1.1 does not recognize the self-signed certificate as such),
        // CA:FALSE keeps the key from vouching for foreign names.
        let extensions = DER.sequence(
            Self.extensionValue("2.5.29.19", critical: true, DER.sequence()),
            Self.extensionValue("2.5.29.37", critical: false, DER.sequence(DER.oid("1.3.6.1.5.5.7.3.1"))),
            Self.extensionValue("2.5.29.17", critical: false, DER.tlv(0x30, names)),
            Self.extensionValue("2.5.29.14", critical: false, DER.octets(keyID)),
            Self.extensionValue("2.5.29.35", critical: false, DER.sequence(DER.tlv(0x80, keyID)))
        )
        return DER.sequence(
            DER.tlv(0xA0, DER.whole(2)),
            DER.whole(bytes: serialNumber),
            Self.ecdsaWithSHA256,
            n,
            DER.sequence(DER.time(validFrom), DER.time(validUntil)),
            n,
            spki,
            DER.tlv(0xA3, extensions)
        )
    }

    private static let ecdsaWithSHA256 = DER.sequence(DER.oid("1.2.840.10045.4.3.2"))

    private static func extensionValue(_ oid: String, critical: Bool, _ value: [UInt8]) -> [UInt8] {
        critical ? DER.sequence(DER.oid(oid), DER.boolean(true), DER.octets(value)) : DER.sequence(DER.oid(oid), DER.octets(value))
    }

    static func randomSerialNumber() -> [UInt8] {
        var b = Random.bytes(16)
        b[0] = (b[0] & 0x7F) | 0x01
        return b
    }

    static func pem(_ asn1: Data) -> String {
        let b = asn1.base64EncodedString()
        var lines: [String] = []
        var i = b.startIndex
        while i < b.endIndex {
            let e = b.index(i, offsetBy: 64, limitedBy: b.endIndex) ?? b.endIndex
            lines.append(String(b[i..<e]))
            i = e
        }
        return "-----BEGIN CERTIFICATE-----\n" + lines.joined(separator: "\n") + "\n-----END CERTIFICATE-----\n"
    }

    /// SHA-256 over the DER, lower case, without separators (as in the Bonjour TXT).
    static func fingerprint(_ asn1: Data) -> String {
        SHA256.hash(data: asn1).map { String(format: "%02x", $0) }.joined()
    }

    /// Notation in the protocol (`fingerprint` in PairingProcess, ServerInfo): lower case, with colons.
    static func withColons(_ hex: String) -> String { fingerprintDisplay(hex).lowercased() }

    /// Comparable form: lower case, without separators.
    static func normal(_ f: String) -> String { f.lowercased().filter(\.isHexDigit) }

    /// Notation of `openssl x509 -fingerprint -sha256` (AB:CD:…).
    static func fingerprintDisplay(_ hex: String) -> String {
        var parts: [String] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let e = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            parts.append(hex[i..<e].uppercased())
            i = e
        }
        return parts.joined(separator: ":")
    }
}

/// Minimal DER writer.
enum DER {
    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { [tag] + length(content.count) + content }

    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var b: [UInt8] = []
        var rest = n
        while rest > 0 {
            b.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return [0x80 | UInt8(b.count)] + b
    }

    static func sequence(_ parts: [UInt8]...) -> [UInt8] { tlv(0x30, parts.flatMap { $0 }) }
    static func amount(_ parts: [UInt8]...) -> [UInt8] { tlv(0x31, parts.flatMap { $0 }) }
    static func boolean(_ w: Bool) -> [UInt8] { tlv(0x01, [w ? 0xFF : 0x00]) }
    static func octets(_ b: [UInt8]) -> [UInt8] { tlv(0x04, b) }
    static func utf8(_ s: String) -> [UInt8] { tlv(0x0C, Array(s.utf8)) }
    static func bitString(_ b: [UInt8]) -> [UInt8] { tlv(0x03, [0x00] + b) }

    static func whole(_ w: Int) -> [UInt8] {
        var b: [UInt8] = []
        var rest = w
        repeat {
            b.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        } while rest > 0
        return whole(bytes: b)
    }

    static func whole(bytes: [UInt8]) -> [UInt8] {
        var t = Array(bytes.drop(while: { $0 == 0 }))
        if t.isEmpty { t = [0] }
        if t[0] & 0x80 != 0 { t.insert(0, at: 0) }
        return tlv(0x02, t)
    }

    static func oid(_ text: String) -> [UInt8] {
        let arcs = text.split(separator: ".").compactMap { UInt64($0) }
        var content: [UInt8] = [UInt8(arcs[0] * 40 + arcs[1])]
        for arc in arcs.dropFirst(2) {
            var piece: [UInt8] = [UInt8(arc & 0x7F)]
            var rest = arc >> 7
            while rest > 0 {
                piece.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
                rest >>= 7
            }
            content += piece
        }
        return tlv(0x06, content)
    }

    /// UTCTime until 2049, then GeneralizedTime (RFC 5280, 4.1.2.5).
    static func time(_ d: Date) -> [UInt8] {
        var k = Calendar(identifier: .gregorian)
        k.timeZone = TimeZone(identifier: "UTC")!
        let c = k.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        let year = c.year ?? 1970
        let rest = String(format: "%02d%02d%02d%02d%02dZ", c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        if (1950...2049).contains(year) { return tlv(0x17, Array((String(format: "%02d", year % 100) + rest).utf8)) }
        return tlv(0x18, Array((String(format: "%04d", year) + rest).utf8))
    }
}

/// TLS identity of the service: key and certificate as one entry in the `SecretStore`; the `SecIdentity` is created from
/// it in memory (`SecIdentityCreate`, iOS/tvOS from 11.2).
public final class TLSIdentity: @unchecked Sendable {
    /// 825 days: SecTrust rejects a longer server certificate even with explicit trust.
    static let validity: TimeInterval = 825 * 86_400

    struct Material: Codable {
        var privateValue: Data
        var certificate: Data
        var validUntil: Date
        var dnsNames: [String]
        var ipAddresses: [String]
    }

    public struct Info: Sendable, Equatable {
        public var asn1: Data
        public var fingerprint: String
        public var validUntil: Date
        public var dnsNames: [String]
        public var ipAddresses: [String]
        public var pem: String { SelfSignedCertificate.pem(asn1) }
        public var fingerprintDisplay: String { SelfSignedCertificate.fingerprintDisplay(fingerprint) }
    }

    public struct Loaded: @unchecked Sendable {
        public let identity: SecIdentity
        public let info: Info
    }

    private let store: any SecretStore
    private let organization: String
    private let lock = NSLock()
    private var loaded: Loaded?

    public init(store: any SecretStore, organization: String) {
        self.store = store
        self.organization = organization
    }

    public var info: Info? { lock.withLock { loaded?.info } }

    /// Loads or creates. If an entry exists but cannot be read, no new one is created: that would mean a new fingerprint,
    /// and every client that pinned the old one would be locked out.
    public func loadOrCreate(dnsNames: [String], ipAddresses: [String]) throws -> Loaded {
        try lock.withLock {
            if let loaded { return loaded }
            switch store.read() {
            case .found(let d):
                guard let m = try? JSONDecoder().decode(Material.self, from: d), let g = Self.identity(m) else {
                    throw ControlError("tls", "TLS identity in the keychain is damaged; create a new one in the settings.", status: 500)
                }
                loaded = g
                return g
            case .unreadable(let s):
                throw ControlError("tls", "TLS identity in the keychain is unreadable (OSStatus \(s)); LAN stays closed.", status: 500)
            case .missing:
                return try generateLocked(dnsNames: dnsNames, ipAddresses: ipAddresses)
            }
        }
    }

    public func renew(dnsNames: [String], ipAddresses: [String]) throws -> Loaded {
        try lock.withLock {
            loaded = nil
            return try generateLocked(dnsNames: dnsNames, ipAddresses: ipAddresses)
        }
    }

    private func generateLocked(dnsNames: [String], ipAddresses: [String]) throws -> Loaded {
        let m = try Self.material(organization: organization, dnsNames: dnsNames, ipAddresses: ipAddresses, now: Date())
        guard let g = Self.identity(m) else { throw ControlError("tls", "Certificate and key do not match.", status: 500) }
        guard let d = try? JSONEncoder().encode(m), store.write(d) else {
            throw ControlError("tls", "The TLS identity could not be stored in the keychain.", status: 500)
        }
        loaded = g
        Audit.info("TLS certificate created, SHA-256 \(g.info.fingerprint)")
        return g
    }

    static func material(organization: String, dnsNames: [String], ipAddresses: [String], now: Date) throws -> Material {
        let attribute: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits as String: 256]
        var failure: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attribute as CFDictionary, &failure),
              let isPublic = SecKeyCopyPublicKey(key),
              let publicKeyData = SecKeyCopyExternalRepresentation(isPublic, &failure) as Data?,
              let privateKeyData = SecKeyCopyExternalRepresentation(key, &failure) as Data? else {
            throw ControlError("tls", "Key cannot be created: \(failure.map { "\($0.takeRetainedValue())" } ?? "?")", status: 500)
        }
        let to = now.addingTimeInterval(validity)
        let template = SelfSignedCertificate(
            organization: organization, name: "\(organization) \(dnsNames.first ?? "Control")",
            dnsNames: dnsNames, ipAddresses: ipAddresses,
            validFrom: now.addingTimeInterval(-3600), validUntil: to, publicKey: publicKeyData)
        let asn1 = try template.asn1 { tbs in
            var e: Unmanaged<CFError>?
            guard let s = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, tbs as CFData, &e) else {
                throw ControlError("tls", "Signing fails", status: 500)
            }
            return s as Data
        }
        return Material(privateValue: privateKeyData, certificate: asn1, validUntil: to, dnsNames: dnsNames, ipAddresses: ipAddresses)
    }

    static func identity(_ m: Material) -> Loaded? {
        let attribute: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                        kSecAttrKeyClass as String: kSecAttrKeyClassPrivate]
        guard let key = SecKeyCreateWithData(m.privateValue as CFData, attribute as CFDictionary, nil),
              let cert = SecCertificateCreateWithData(nil, m.certificate as CFData),
              let id = SecIdentityCreate(nil, cert, key) else { return nil }
        // SecIdentityCreate does not check whether both belong together.
        guard let pub = SecKeyCopyPublicKey(key), let zpub = SecCertificateCopyKey(cert),
              let a = SecKeyCopyExternalRepresentation(pub, nil) as Data?, let b = SecKeyCopyExternalRepresentation(zpub, nil) as Data?,
              a == b else { return nil }
        return Loaded(identity: id, info: Info(asn1: m.certificate, fingerprint: SelfSignedCertificate.fingerprint(m.certificate),
                                                  validUntil: m.validUntil, dnsNames: m.dnsNames, ipAddresses: m.ipAddresses))
    }
}

/// Check fingerprints of foreign certificates (e.g. of the media library server).
public enum Fingerprint {
    /// SHA-256 over the DER, lower case, without separators.
    public static func from(_ asn1: Data) -> String { SelfSignedCertificate.fingerprint(asn1) }
    /// Equal despite a different notation (colons, upper case)?
    public static func equal(_ a: String, _ b: String) -> Bool {
        let x = SelfSignedCertificate.normal(a), y = SelfSignedCertificate.normal(b)
        return !x.isEmpty && constantTimeEqual(Array(x.utf8), Array(y.utf8))
    }
}
