import Foundation
import Security

/// Ablage fuer Geheimnisse (Zugangsliste, TLS-Identitaet). Produktiv der Schluesselbund; Tests und der
/// Startparameter `-steuerung-token` nehmen den Speicher, damit kein echter Eintrag entsteht.
public protocol GeheimAblage: Sendable {
    func lies() -> AblageErgebnis
    @discardableResult func schreibe(_ daten: Data) -> Bool
    func loesche()
}

public enum AblageErgebnis: Equatable, Sendable {
    case gefunden(Data)
    case fehlt
    /// Gesperrt oder keine Berechtigung: ob etwas da ist, bleibt offen. Nie mit "fehlt" verwechseln,
    /// sonst entsteht still ein neues Zertifikat (neuer Fingerabdruck) oder eine leere Zugangsliste.
    case unlesbar(OSStatus)
}

public final class SpeicherAblage: GeheimAblage, @unchecked Sendable {
    private let sperre = NSLock()
    private var wert: Data?

    public init(_ start: Data? = nil) { wert = start }

    public func lies() -> AblageErgebnis { sperre.withLock { wert.map(AblageErgebnis.gefunden) ?? .fehlt } }

    @discardableResult public func schreibe(_ daten: Data) -> Bool {
        sperre.withLock { wert = daten }
        return true
    }

    public func loesche() { sperre.withLock { wert = nil } }
}

/// Generisches Passwort im Schluesselbund, `kSecAttrAccessibleAfterFirstUnlock` (der Dienst laeuft
/// auch, waehrend der Bildschirm gesperrt ist, etwa auf dem Apple TV ohne Bedienung).
public struct SchluesselbundAblage: GeheimAblage {
    public var dienst: String
    public var konto: String

    public init(dienst: String, konto: String) {
        self.dienst = dienst
        self.konto = konto
    }

    private var basis: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: dienst,
         kSecAttrAccount as String: konto]
    }

    public func lies() -> AblageErgebnis {
        var q = basis
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return .fehlt }
        guard status == errSecSuccess, let d = item as? Data, !d.isEmpty else { return .unlesbar(status) }
        return .gefunden(d)
    }

    @discardableResult public func schreibe(_ daten: Data) -> Bool {
        let neu = SecItemUpdate(basis as CFDictionary, [kSecValueData as String: daten] as CFDictionary)
        if neu == errSecSuccess { return true }
        guard neu == errSecItemNotFound else {
            Audit.fehler("Schluesselbund \(dienst): Aktualisieren scheitert (OSStatus \(neu))")
            return false
        }
        var q = basis
        q[kSecValueData as String] = daten
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(q as CFDictionary, nil)
        if status != errSecSuccess { Audit.fehler("Schluesselbund \(dienst): Anlegen scheitert (OSStatus \(status))") }
        return status == errSecSuccess
    }

    public func loesche() { SecItemDelete(basis as CFDictionary) }
}

enum Zufall {
    static func bytes(_ n: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: n)
        if SecRandomCopyBytes(kSecRandomDefault, n, &b) != errSecSuccess {
            var g = SystemRandomNumberGenerator()
            for i in b.indices { b[i] = UInt8.random(in: 0...255, using: &g) }
        }
        return b
    }

    static func hex(_ n: Int) -> String { bytes(n).map { String(format: "%02x", $0) }.joined() }

    /// base64url ohne Auffuellung.
    static func base64url(_ n: Int) -> String {
        Data(bytes(n)).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Gleichverteilte Ziffern (Verwerfen statt Modulo-Verzerrung).
    static func ziffern(_ n: Int) -> String {
        var s = ""
        while s.count < n {
            for b in bytes(n * 2) where b < 250 && s.count < n { s.append(Character(String(b % 10))) }
        }
        return s
    }
}

/// Vergleich mit Laufzeit unabhaengig davon, ab welcher Stelle die Werte abweichen.
func konstantGleich(_ a: some Collection<UInt8>, _ b: some Collection<UInt8>) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for (x, y) in zip(a, b) { diff |= x ^ y }
    return diff == 0
}
