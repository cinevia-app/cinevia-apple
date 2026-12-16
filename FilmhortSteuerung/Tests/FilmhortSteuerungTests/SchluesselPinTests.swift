import CryptoKit
import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

@Suite("Schluessel-Fingerabdruck (SPKI)", .serialized)
struct SchluesselPinTests {
    /// SPKI aus dem Zertifikat = DER des oeffentlichen Schluessels, wie CryptoKit ihn schreibt.
    @Test func spkiAusZertifikat() throws {
        let m = try MockMediathek()
        let der = m.tls.info.der
        let spki = try #require(SchluesselFingerabdruck.spki(der))
        let zert = try #require(SecCertificateCreateWithData(nil, der as CFData))
        let schluessel = try #require(SecCertificateCopyKey(zert))
        let x963 = try #require(SecKeyCopyExternalRepresentation(schluessel, nil) as Data?)
        #expect(spki == (try P256.Signing.PublicKey(x963Representation: x963)).derRepresentation)
        let fp = try #require(SchluesselFingerabdruck.von(zertifikat: der))
        #expect(fp == Data(SHA256.hash(data: spki)).base64EncodedString())
        #expect(SchluesselFingerabdruck.istSchluessel(fp))
        #expect(!SchluesselFingerabdruck.istSchluessel(m.fingerabdruck))
        #expect(SchluesselFingerabdruck.spki(Data([0x30, 0x03, 0x02, 0x01])) == nil)
    }

    /// Wie beim Pi-Server: Bonjour/`schluessel_fingerabdruck` als Pin, das Zertifikat selbst ist egal.
    @Test func pinPerSchluessel() async throws {
        let m = try MockMediathek()
        try await m.starte()
        defer { m.stoppe() }
        let fp = try #require(SchluesselFingerabdruck.von(zertifikat: m.tls.info.der))
        let g = await AppAttrappe().geraet()
        let anfrage = try JSONEncoder().encode(PairingAnfrage(geraetName: g.name, geraetArt: g.art, plattform: g.plattform,
                                                              faehigkeiten: g.faehigkeiten))
        let a = try await MediathekClient(adresse: m.adresse, fingerabdruck: fp).sende("POST", "/pairing", koerper: anfrage)
            .gesehenSchluessel
        #expect(a == fp)
        let falsch = Data(SHA256.hash(data: Data("anderer".utf8))).base64EncodedString()
        do {
            _ = try await MediathekClient(adresse: m.adresse, fingerabdruck: falsch).sende("POST", "/pairing", koerper: anfrage)
            Issue.record("falscher Schluessel wurde angenommen")
        } catch let f as SteuerFehler {
            #expect(f.code == "fingerabdruck")
        }
        // Ohne Pin: beide Fingerabdruecke gesehen (Trust on first use)
        let ohne = try await MediathekClient(adresse: m.adresse).sende("POST", "/pairing", koerper: anfrage)
        #expect(ohne.gesehenSchluessel == fp && ohne.gesehen == m.fingerabdruck)
    }
}
