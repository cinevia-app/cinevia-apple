import CryptoKit
import Foundation

/// Key fingerprint per protocol/openapi.yaml: SHA-256 over the SubjectPublicKeyInfo (DER) of the certificate, Base64 –
/// like `curl --pinnedpubkey sha256//…` and the Bonjour entry `fingerprint`. It survives renewing the certificate with
/// the same key; that is why the client pins it and not the certificate.
public enum KeyFingerprint {
    /// From the certificate's DER; nil when the certificate cannot be read.
    public static func from(certificate asn1: Data) -> String? {
        spki(asn1).map { Data(SHA256.hash(data: $0)).base64EncodedString() }
    }

    /// Equal, without revealing the content (constant time over the length).
    public static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.trimmingCharacters(in: .whitespaces).utf8), y = Array(b.trimmingCharacters(in: .whitespaces).utf8)
        guard !x.isEmpty, x.count == y.count else { return false }
        var d: UInt8 = 0
        for i in x.indices { d |= x[i] ^ y[i] }
        return d == 0
    }

    /// Does the value look like a key fingerprint (Base64 of 32 bytes) rather than the certificate's hex fingerprint?
    public static func isKey(_ s: String) -> Bool {
        Data(base64Encoded: s.trimmingCharacters(in: .whitespaces))?.count == 32
    }

    /// Certificate ::= SEQUENCE { tbsCertificate, ... }; tbsCertificate ::= SEQUENCE { [0] version OPTIONAL,
    /// serialNumber, signature, issuer, validity, subject, subjectPublicKeyInfo, ... } (RFC 5280 4.1).
    /// Returns the whole TLV of the subjectPublicKeyInfo.
    static func spki(_ asn1: Data) -> Data? {
        let b = [UInt8](asn1)
        guard let cert = element(b, 0), b[cert.start] == 0x30,
              let tbs = element(b, cert.content), b[tbs.start] == 0x30 else { return nil }
        var pos = tbs.content
        if pos < b.count, b[pos] == 0xA0 {           // [0] EXPLICIT Version
            guard let v = element(b, pos) else { return nil }
            pos = v.end
        }
        // skip serialNumber, signature, issuer, validity, subject
        for _ in 0..<5 {
            guard let e = element(b, pos), e.end <= tbs.end else { return nil }
            pos = e.end
        }
        guard let k = element(b, pos), b[k.start] == 0x30, k.end <= tbs.end else { return nil }
        return Data(b[k.start..<k.end])
    }

    /// A DER element from `start`: start of the content and end (exclusive). Only short tags (one byte), length up to 4 bytes.
    static func element(_ b: [UInt8], _ start: Int) -> (start: Int, content: Int, end: Int)? {
        guard start + 2 <= b.count else { return nil }
        var i = start + 1
        var length = Int(b[i])
        i += 1
        if length & 0x80 != 0 {
            let n = length & 0x7F
            guard (1...4).contains(n), i + n <= b.count else { return nil }
            length = 0
            for _ in 0..<n { length = length << 8 | Int(b[i]); i += 1 }
        }
        guard i + length <= b.count else { return nil }
        return (start, i, i + length)
    }
}
