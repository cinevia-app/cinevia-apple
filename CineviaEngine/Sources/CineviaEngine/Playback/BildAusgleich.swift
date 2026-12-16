import CoreGraphics
import Foundation

/// Overscan-Ausgleich je Geraet (Owner-Entscheidung 13.11.2026, Auftrag Engine 36): die im Bildschirm "Bildränder
/// prüfen" gefundene Korrektur der Videoebene, Versatz in Punkten und Groesse in Prozent des Fensters um die Mitte.
/// Standard ist 100 % ohne Versatz. Gespeichert in den UserDefaults dieses Geraets (nicht ueber iCloud geteilt: jeder
/// Fernseher schneidet anders ab) und gilt fuer alle Wiedergaben dieses Geraets.
public struct BildAusgleich: Sendable, Codable, Equatable {
    /// Punkte nach rechts (negativ: links)
    public private(set) var versatzX: Double
    /// Punkte nach unten (negativ: oben)
    public private(set) var versatzY: Double
    /// Prozent des Fensters
    public private(set) var groesse: Double

    public static let standard = BildAusgleich()
    public static let groesseBereich = 50.0...150.0
    public static let versatzGrenze = 500.0
    /// Schluessel in den UserDefaults
    public static let schluessel = "app.bild_ausgleich"

    /// Werte ausserhalb der Grenzen werden auf die Grenze gelegt, ungueltige (NaN, unendlich) auf den Standard
    public init(versatzX: Double = 0, versatzY: Double = 0, groesse: Double = 100) {
        func begrenzt(_ x: Double, _ r: ClosedRange<Double>, _ s: Double) -> Double { x.isFinite ? min(max(x, r.lowerBound), r.upperBound) : s }
        let v = -Self.versatzGrenze...Self.versatzGrenze
        self.versatzX = begrenzt(versatzX, v, 0)
        self.versatzY = begrenzt(versatzY, v, 0)
        self.groesse = begrenzt(groesse, Self.groesseBereich, 100)
    }

    public var istStandard: Bool { self == .standard }

    /// Dieselbe Korrektur mit einzelnen neuen Werten (begrenzt wie `init`)
    public func mit(versatzX x: Double? = nil, versatzY y: Double? = nil, groesse g: Double? = nil) -> BildAusgleich {
        BildAusgleich(versatzX: x ?? versatzX, versatzY: y ?? versatzY, groesse: g ?? groesse)
    }

    /// Frame der Videoebene in `b` (bounds ihrer Ansicht). `yNachUnten`: false fuer AppKit (Ursprung unten links).
    /// Standard: genau `b`.
    public func rahmen(in b: CGRect, yNachUnten: Bool = true) -> CGRect {
        guard !istStandard else { return b }
        let s = groesse / 100
        let w = b.width * s, h = b.height * s
        let y = yNachUnten ? b.midY - h / 2 + versatzY : b.midY - h / 2 - versatzY
        return CGRect(x: b.midX - w / 2 + versatzX, y: y, width: w, height: h)
    }

    /// Gespeicherte Korrektur dieses Geraets; fehlt sie oder ist sie unlesbar: Standard
    public static func laden(_ d: UserDefaults) -> BildAusgleich {
        guard let daten = d.data(forKey: schluessel),
              let a = try? JSONDecoder().decode(BildAusgleich.self, from: daten) else { return .standard }
        // Ueber `init` begrenzen (eine Datei von Hand oder aus einer anderen Version)
        return BildAusgleich(versatzX: a.versatzX, versatzY: a.versatzY, groesse: a.groesse)
    }

    /// Speichert die Korrektur; der Standard loescht den Eintrag
    public func speichern(_ d: UserDefaults) {
        if istStandard {
            d.removeObject(forKey: Self.schluessel)
        } else if let daten = try? JSONEncoder().encode(self) {
            d.set(daten, forKey: Self.schluessel)
        }
    }

    enum CodingKeys: String, CodingKey { case versatzX = "versatz_x", versatzY = "versatz_y", groesse }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(versatzX: try c.decodeIfPresent(Double.self, forKey: .versatzX) ?? 0,
                  versatzY: try c.decodeIfPresent(Double.self, forKey: .versatzY) ?? 0,
                  groesse: try c.decodeIfPresent(Double.self, forKey: .groesse) ?? 100)
    }
}
