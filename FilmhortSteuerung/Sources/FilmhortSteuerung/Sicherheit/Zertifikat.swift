import CryptoKit
import Foundation
import Network
import Security

/// Selbst signiertes X.509-Zertifikat fuer den TLS-Listener im LAN: ECDSA P-256, SHA-256, SAN,
/// EKU serverAuth. Apple-Plattformen koennen Zertifikate pruefen, aber nicht ausstellen; das hier ist
/// genau die eine Form, die der Dienst braucht. Uebernommen aus Nemeton (NemetonPairing,
/// SelfSignedCertificate), dort gegen SecTrust, curl, Node und Python geprueft.
struct SelbstSigniertesZertifikat {
    var organisation: String
    var name: String
    var dnsNamen: [String]
    var ipAdressen: [String]
    var gueltigAb: Date
    var gueltigBis: Date
    /// Unkomprimiert, `04 || X || Y` (65 Byte).
    var oeffentlicherSchluessel: Data
    var seriennummer: [UInt8] = SelbstSigniertesZertifikat.zufallsSeriennummer()

    enum Fehler: Error, Equatable {
        case schluesselUngueltig
        case keinAlternativname
        case adresseUngueltig(String)
    }

    /// `signiere` bekommt die TBS-Bytes und liefert die DER-Signatur
    /// (`SecKeyCreateSignature` mit `.ecdsaSignatureMessageX962SHA256`).
    func der(signiere: (Data) throws -> Data) throws -> Data {
        guard oeffentlicherSchluessel.count == 65, oeffentlicherSchluessel.first == 0x04 else { throw Fehler.schluesselUngueltig }
        let tbs = try tbsZertifikat()
        let signatur = try signiere(Data(tbs))
        return Data(DER.sequenz(tbs, Self.ecdsaMitSHA256, DER.bitString(Array(signatur))))
    }

    func tbsZertifikat() throws -> [UInt8] {
        let n = DER.sequenz(
            DER.menge(DER.sequenz(DER.oid("2.5.4.10"), DER.utf8(organisation))),
            DER.menge(DER.sequenz(DER.oid("2.5.4.3"), DER.utf8(name)))
        )
        let spki = DER.sequenz(
            DER.sequenz(DER.oid("1.2.840.10045.2.1"), DER.oid("1.2.840.10045.3.1.7")),
            DER.bitString(Array(oeffentlicherSchluessel))
        )
        let schluesselID = Array(Insecure.SHA1.hash(data: oeffentlicherSchluessel))
        var namen: [UInt8] = []
        for dns in dnsNamen where !dns.isEmpty { namen += DER.tlv(0x82, Array(dns.utf8)) }
        for ip in ipAdressen {
            if let v4 = IPv4Address(ip), !ip.contains(":") {
                namen += DER.tlv(0x87, Array(v4.rawValue))
            } else if let v6 = IPv6Address(ip) {
                namen += DER.tlv(0x87, Array(v6.rawValue))
            } else {
                throw Fehler.adresseUngueltig(ip)
            }
        }
        guard !namen.isEmpty else { throw Fehler.keinAlternativname }
        // Ohne keyUsage (OpenSSL 1.1 erkennt sonst das selbst signierte Zertifikat nicht als solches),
        // CA:FALSE haelt den Schluessel davon ab, fuer fremde Namen zu buergen.
        let erweiterungen = DER.sequenz(
            Self.erweiterung("2.5.29.19", kritisch: true, DER.sequenz()),
            Self.erweiterung("2.5.29.37", kritisch: false, DER.sequenz(DER.oid("1.3.6.1.5.5.7.3.1"))),
            Self.erweiterung("2.5.29.17", kritisch: false, DER.tlv(0x30, namen)),
            Self.erweiterung("2.5.29.14", kritisch: false, DER.oktette(schluesselID)),
            Self.erweiterung("2.5.29.35", kritisch: false, DER.sequenz(DER.tlv(0x80, schluesselID)))
        )
        return DER.sequenz(
            DER.tlv(0xA0, DER.ganz(2)),
            DER.ganz(bytes: seriennummer),
            Self.ecdsaMitSHA256,
            n,
            DER.sequenz(DER.zeit(gueltigAb), DER.zeit(gueltigBis)),
            n,
            spki,
            DER.tlv(0xA3, erweiterungen)
        )
    }

    private static let ecdsaMitSHA256 = DER.sequenz(DER.oid("1.2.840.10045.4.3.2"))

    private static func erweiterung(_ oid: String, kritisch: Bool, _ wert: [UInt8]) -> [UInt8] {
        kritisch ? DER.sequenz(DER.oid(oid), DER.boolean(true), DER.oktette(wert)) : DER.sequenz(DER.oid(oid), DER.oktette(wert))
    }

    static func zufallsSeriennummer() -> [UInt8] {
        var b = Zufall.bytes(16)
        b[0] = (b[0] & 0x7F) | 0x01
        return b
    }

    static func pem(_ der: Data) -> String {
        let b = der.base64EncodedString()
        var zeilen: [String] = []
        var i = b.startIndex
        while i < b.endIndex {
            let e = b.index(i, offsetBy: 64, limitedBy: b.endIndex) ?? b.endIndex
            zeilen.append(String(b[i..<e]))
            i = e
        }
        return "-----BEGIN CERTIFICATE-----\n" + zeilen.joined(separator: "\n") + "\n-----END CERTIFICATE-----\n"
    }

    /// SHA-256 ueber das DER, klein, ohne Trenner (so steht er im Bonjour-TXT).
    static func fingerabdruck(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// Schreibweise im Protokoll (`fingerabdruck` in PairingVorgang, ServerAuskunft): klein, mit Doppelpunkten.
    static func mitDoppelpunkten(_ hex: String) -> String { fingerabdruckAnzeige(hex).lowercased() }

    /// Vergleichbare Form: klein, ohne Trenner.
    static func normal(_ f: String) -> String { f.lowercased().filter(\.isHexDigit) }

    /// Schreibweise von `openssl x509 -fingerprint -sha256` (AB:CD:…).
    static func fingerabdruckAnzeige(_ hex: String) -> String {
        var teile: [String] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let e = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            teile.append(hex[i..<e].uppercased())
            i = e
        }
        return teile.joined(separator: ":")
    }
}

/// Minimaler DER-Schreiber.
enum DER {
    static func tlv(_ tag: UInt8, _ inhalt: [UInt8]) -> [UInt8] { [tag] + laenge(inhalt.count) + inhalt }

    static func laenge(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var b: [UInt8] = []
        var rest = n
        while rest > 0 {
            b.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return [0x80 | UInt8(b.count)] + b
    }

    static func sequenz(_ teile: [UInt8]...) -> [UInt8] { tlv(0x30, teile.flatMap { $0 }) }
    static func menge(_ teile: [UInt8]...) -> [UInt8] { tlv(0x31, teile.flatMap { $0 }) }
    static func boolean(_ w: Bool) -> [UInt8] { tlv(0x01, [w ? 0xFF : 0x00]) }
    static func oktette(_ b: [UInt8]) -> [UInt8] { tlv(0x04, b) }
    static func utf8(_ s: String) -> [UInt8] { tlv(0x0C, Array(s.utf8)) }
    static func bitString(_ b: [UInt8]) -> [UInt8] { tlv(0x03, [0x00] + b) }

    static func ganz(_ w: Int) -> [UInt8] {
        var b: [UInt8] = []
        var rest = w
        repeat {
            b.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        } while rest > 0
        return ganz(bytes: b)
    }

    static func ganz(bytes: [UInt8]) -> [UInt8] {
        var t = Array(bytes.drop(while: { $0 == 0 }))
        if t.isEmpty { t = [0] }
        if t[0] & 0x80 != 0 { t.insert(0, at: 0) }
        return tlv(0x02, t)
    }

    static func oid(_ text: String) -> [UInt8] {
        let boegen = text.split(separator: ".").compactMap { UInt64($0) }
        var inhalt: [UInt8] = [UInt8(boegen[0] * 40 + boegen[1])]
        for bogen in boegen.dropFirst(2) {
            var stueck: [UInt8] = [UInt8(bogen & 0x7F)]
            var rest = bogen >> 7
            while rest > 0 {
                stueck.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
                rest >>= 7
            }
            inhalt += stueck
        }
        return tlv(0x06, inhalt)
    }

    /// UTCTime bis 2049, danach GeneralizedTime (RFC 5280, 4.1.2.5).
    static func zeit(_ d: Date) -> [UInt8] {
        var k = Calendar(identifier: .gregorian)
        k.timeZone = TimeZone(identifier: "UTC")!
        let c = k.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        let jahr = c.year ?? 1970
        let rest = String(format: "%02d%02d%02d%02d%02dZ", c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        if (1950...2049).contains(jahr) { return tlv(0x17, Array((String(format: "%02d", jahr % 100) + rest).utf8)) }
        return tlv(0x18, Array((String(format: "%04d", jahr) + rest).utf8))
    }
}

/// TLS-Identitaet des Dienstes: Schluessel und Zertifikat als ein Eintrag in der `GeheimAblage`, die
/// `SecIdentity` entsteht daraus im Speicher (`SecIdentityCreate`, iOS/tvOS ab 11.2).
public final class TLSIdentitaet: @unchecked Sendable {
    /// 825 Tage: laenger lehnt SecTrust ein Serverzertifikat auch bei ausdruecklichem Vertrauen ab.
    static let gueltigkeit: TimeInterval = 825 * 86_400

    struct Material: Codable {
        var privat: Data
        var zertifikat: Data
        var gueltigBis: Date
        var dnsNamen: [String]
        var ipAdressen: [String]
    }

    public struct Info: Sendable, Equatable {
        public var der: Data
        public var fingerabdruck: String
        public var gueltigBis: Date
        public var dnsNamen: [String]
        public var ipAdressen: [String]
        public var pem: String { SelbstSigniertesZertifikat.pem(der) }
        public var fingerabdruckAnzeige: String { SelbstSigniertesZertifikat.fingerabdruckAnzeige(fingerabdruck) }
    }

    public struct Geladen: @unchecked Sendable {
        public let identitaet: SecIdentity
        public let info: Info
    }

    private let ablage: any GeheimAblage
    private let organisation: String
    private let sperre = NSLock()
    private var geladen: Geladen?

    public init(ablage: any GeheimAblage, organisation: String) {
        self.ablage = ablage
        self.organisation = organisation
    }

    public var info: Info? { sperre.withLock { geladen?.info } }

    /// Laedt oder legt an. Ist ein Eintrag da, aber nicht lesbar, entsteht kein neuer: das hiesse neuer
    /// Fingerabdruck, und jeder Client, der den alten festgenagelt hat, waere draussen.
    public func ladeOderErzeuge(dnsNamen: [String], ipAdressen: [String]) throws -> Geladen {
        try sperre.withLock {
            if let geladen { return geladen }
            switch ablage.lies() {
            case .gefunden(let d):
                guard let m = try? JSONDecoder().decode(Material.self, from: d), let g = Self.identitaet(m) else {
                    throw SteuerFehler("tls", "TLS-Identitaet im Schluesselbund beschaedigt; in den Einstellungen neu erzeugen.", status: 500)
                }
                geladen = g
                return g
            case .unlesbar(let s):
                throw SteuerFehler("tls", "TLS-Identitaet im Schluesselbund nicht lesbar (OSStatus \(s)); LAN bleibt zu.", status: 500)
            case .fehlt:
                return try erzeugeLocked(dnsNamen: dnsNamen, ipAdressen: ipAdressen)
            }
        }
    }

    public func erneuere(dnsNamen: [String], ipAdressen: [String]) throws -> Geladen {
        try sperre.withLock {
            geladen = nil
            return try erzeugeLocked(dnsNamen: dnsNamen, ipAdressen: ipAdressen)
        }
    }

    private func erzeugeLocked(dnsNamen: [String], ipAdressen: [String]) throws -> Geladen {
        let m = try Self.material(organisation: organisation, dnsNamen: dnsNamen, ipAdressen: ipAdressen, jetzt: Date())
        guard let g = Self.identitaet(m) else { throw SteuerFehler("tls", "Zertifikat und Schluessel passen nicht.", status: 500) }
        guard let d = try? JSONEncoder().encode(m), ablage.schreibe(d) else {
            throw SteuerFehler("tls", "TLS-Identitaet liess sich nicht im Schluesselbund ablegen.", status: 500)
        }
        geladen = g
        Audit.info("TLS-Zertifikat erzeugt, SHA-256 \(g.info.fingerabdruck)")
        return g
    }

    static func material(organisation: String, dnsNamen: [String], ipAdressen: [String], jetzt: Date) throws -> Material {
        let attribute: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits as String: 256]
        var fehler: Unmanaged<CFError>?
        guard let schluessel = SecKeyCreateRandomKey(attribute as CFDictionary, &fehler),
              let oeffentlich = SecKeyCopyPublicKey(schluessel),
              let oeffentlichDaten = SecKeyCopyExternalRepresentation(oeffentlich, &fehler) as Data?,
              let privatDaten = SecKeyCopyExternalRepresentation(schluessel, &fehler) as Data? else {
            throw SteuerFehler("tls", "Schluessel nicht erzeugbar: \(fehler.map { "\($0.takeRetainedValue())" } ?? "?")", status: 500)
        }
        let bis = jetzt.addingTimeInterval(gueltigkeit)
        let vorlage = SelbstSigniertesZertifikat(
            organisation: organisation, name: "\(organisation) \(dnsNamen.first ?? "Steuerung")",
            dnsNamen: dnsNamen, ipAdressen: ipAdressen,
            gueltigAb: jetzt.addingTimeInterval(-3600), gueltigBis: bis, oeffentlicherSchluessel: oeffentlichDaten)
        let der = try vorlage.der { tbs in
            var e: Unmanaged<CFError>?
            guard let s = SecKeyCreateSignature(schluessel, .ecdsaSignatureMessageX962SHA256, tbs as CFData, &e) else {
                throw SteuerFehler("tls", "Signatur scheitert", status: 500)
            }
            return s as Data
        }
        return Material(privat: privatDaten, zertifikat: der, gueltigBis: bis, dnsNamen: dnsNamen, ipAdressen: ipAdressen)
    }

    static func identitaet(_ m: Material) -> Geladen? {
        let attribute: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                        kSecAttrKeyClass as String: kSecAttrKeyClassPrivate]
        guard let schluessel = SecKeyCreateWithData(m.privat as CFData, attribute as CFDictionary, nil),
              let zert = SecCertificateCreateWithData(nil, m.zertifikat as CFData),
              let id = SecIdentityCreate(nil, zert, schluessel) else { return nil }
        // SecIdentityCreate prueft nicht, ob beides zusammengehoert.
        guard let pub = SecKeyCopyPublicKey(schluessel), let zpub = SecCertificateCopyKey(zert),
              let a = SecKeyCopyExternalRepresentation(pub, nil) as Data?, let b = SecKeyCopyExternalRepresentation(zpub, nil) as Data?,
              a == b else { return nil }
        return Geladen(identitaet: id, info: Info(der: m.zertifikat, fingerabdruck: SelbstSigniertesZertifikat.fingerabdruck(m.zertifikat),
                                                  gueltigBis: m.gueltigBis, dnsNamen: m.dnsNamen, ipAdressen: m.ipAdressen))
    }
}

/// Fingerabdruecke fremder Zertifikate (etwa des Mediathek-Servers) pruefen.
public enum Fingerabdruck {
    /// SHA-256 ueber das DER, klein, ohne Trenner.
    public static func von(_ der: Data) -> String { SelbstSigniertesZertifikat.fingerabdruck(der) }
    /// Gleich trotz anderer Schreibweise (Doppelpunkte, Grossbuchstaben)?
    public static func gleich(_ a: String, _ b: String) -> Bool {
        let x = SelbstSigniertesZertifikat.normal(a), y = SelbstSigniertesZertifikat.normal(b)
        return !x.isEmpty && konstantGleich(Array(x.utf8), Array(y.utf8))
    }
}
