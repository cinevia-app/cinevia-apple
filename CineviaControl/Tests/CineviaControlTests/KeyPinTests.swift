import CryptoKit
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

@Suite("Key fingerprint (SPKI)", .serialized)
struct KeyPinTests {
    /// SPKI from the certificate = DER of the public key as CryptoKit writes it.
    @Test func spkiFromCertificate() throws {
        let m = try MockLibrary()
        let asn1 = m.tls.info.asn1
        let spki = try #require(KeyFingerprint.spki(asn1))
        let cert = try #require(SecCertificateCreateWithData(nil, asn1 as CFData))
        let key = try #require(SecCertificateCopyKey(cert))
        let x963 = try #require(SecKeyCopyExternalRepresentation(key, nil) as Data?)
        #expect(spki == (try P256.Signing.PublicKey(x963Representation: x963)).derRepresentation)
        let fp = try #require(KeyFingerprint.from(certificate: asn1))
        #expect(fp == Data(SHA256.hash(data: spki)).base64EncodedString())
        #expect(KeyFingerprint.isKey(fp))
        #expect(!KeyFingerprint.isKey(m.fingerprint))
        #expect(KeyFingerprint.spki(Data([0x30, 0x03, 0x02, 0x01])) == nil)
    }

    /// As with the Pi server: Bonjour/`key_fingerprint` as the pin, the certificate itself does not matter.
    @Test func pinViaKey() async throws {
        let m = try MockLibrary()
        try await m.start()
        defer { m.stop() }
        let fp = try #require(KeyFingerprint.from(certificate: m.tls.info.asn1))
        let g = await AppMock().device()
        let request = try JSONEncoder().encode(PairingRequest(deviceName: g.name, deviceKind: g.kind, platform: g.platform,
                                                              capabilities: g.capabilities))
        let a = try await LibraryClient(address: m.address, fingerprint: fp).sendMessage("POST", "/pairing", body: request)
            .seenKey
        #expect(a == fp)
        let wrong = Data(SHA256.hash(data: Data("other".utf8))).base64EncodedString()
        do {
            _ = try await LibraryClient(address: m.address, fingerprint: wrong).sendMessage("POST", "/pairing", body: request)
            Issue.record("wrong key was accepted")
        } catch let f as ControlError {
            #expect(f.code == "fingerprint")
        }
        // Without a pin: both fingerprints seen (trust on first use)
        let without = try await LibraryClient(address: m.address).sendMessage("POST", "/pairing", body: request)
        #expect(without.seenKey == fp && without.watched == m.fingerprint)
    }
}
