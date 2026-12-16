import CryptoKit
import Foundation

/// Fingerabdruck des Schluessels nach protokoll/openapi.yaml: SHA-256 ueber das SubjectPublicKeyInfo (DER) des
/// Zertifikats, Base64 – wie `curl --pinnedpubkey sha256//…` und der Bonjour-Eintrag `fingerprint`. Er uebersteht die
/// Erneuerung des Zertifikats mit demselben Schluessel; deshalb pinnt der Client ihn und nicht das Zertifikat.
public enum SchluesselFingerabdruck {
    /// Aus dem DER des Zertifikats; nil, wenn das Zertifikat nicht lesbar ist.
    public static func von(zertifikat der: Data) -> String? {
        spki(der).map { Data(SHA256.hash(data: $0)).base64EncodedString() }
    }

    /// Gleich, ohne auf den Inhalt zu schliessen (konstante Zeit ueber die Laenge).
    public static func gleich(_ a: String, _ b: String) -> Bool {
        let x = Array(a.trimmingCharacters(in: .whitespaces).utf8), y = Array(b.trimmingCharacters(in: .whitespaces).utf8)
        guard !x.isEmpty, x.count == y.count else { return false }
        var d: UInt8 = 0
        for i in x.indices { d |= x[i] ^ y[i] }
        return d == 0
    }

    /// Sieht der Wert wie ein Schluessel-Fingerabdruck aus (Base64 von 32 Byte) statt wie der hex-Fingerabdruck
    /// des Zertifikats?
    public static func istSchluessel(_ s: String) -> Bool {
        Data(base64Encoded: s.trimmingCharacters(in: .whitespaces))?.count == 32
    }

    /// Certificate ::= SEQUENCE { tbsCertificate, ... }; tbsCertificate ::= SEQUENCE { [0] version OPTIONAL,
    /// serialNumber, signature, issuer, validity, subject, subjectPublicKeyInfo, ... } (RFC 5280 4.1).
    /// Liefert das ganze TLV des subjectPublicKeyInfo.
    static func spki(_ der: Data) -> Data? {
        let b = [UInt8](der)
        guard let zert = element(b, 0), b[zert.start] == 0x30,
              let tbs = element(b, zert.inhalt), b[tbs.start] == 0x30 else { return nil }
        var pos = tbs.inhalt
        if pos < b.count, b[pos] == 0xA0 {           // [0] EXPLICIT Version
            guard let v = element(b, pos) else { return nil }
            pos = v.ende
        }
        // serialNumber, signature, issuer, validity, subject ueberspringen
        for _ in 0..<5 {
            guard let e = element(b, pos), e.ende <= tbs.ende else { return nil }
            pos = e.ende
        }
        guard let k = element(b, pos), b[k.start] == 0x30, k.ende <= tbs.ende else { return nil }
        return Data(b[k.start..<k.ende])
    }

    /// Ein DER-Element ab `start`: Beginn des Inhalts und Ende (exklusiv). Nur kurze Tags (eine Byte), Laenge bis 4 Byte.
    static func element(_ b: [UInt8], _ start: Int) -> (start: Int, inhalt: Int, ende: Int)? {
        guard start + 2 <= b.count else { return nil }
        var i = start + 1
        var laenge = Int(b[i])
        i += 1
        if laenge & 0x80 != 0 {
            let n = laenge & 0x7F
            guard (1...4).contains(n), i + n <= b.count else { return nil }
            laenge = 0
            for _ in 0..<n { laenge = laenge << 8 | Int(b[i]); i += 1 }
        }
        guard i + laenge <= b.count else { return nil }
        return (start, i, i + laenge)
    }
}
