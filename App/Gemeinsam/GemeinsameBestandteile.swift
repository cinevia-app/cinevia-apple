import Foundation

/// Kanal und Kennungen der App. Cinevia 1.0 ist ein Kauf vorab im App Store (Owner 14.12.2026): kein In-App-Kauf,
/// keine Lizenzpruefung, kein eigener Updater. Alle Ziele bauen ohne private Pakete (docs/auftrag-engine-55.md).
enum GemeinsameBestandteile {
    /// Produkt-ID (Feedback, falls das optionale Feedback-Paket eingebaut ist)
    static let produktID = "cinevia"

    /// Kanal im Klartext fuer Diagnose und Steuerung. Alle Ziele sind App-Store-Ziele (Build-Schalter APP_STORE).
    static var kanalName: String {
        #if APP_STORE
        return "appstore"
        #else
        return "entwicklung"
        #endif
    }

    /// App-Store-Seite (Version 1.0, App-ID 6846833034)
    static let storeSeite = URL(string: "https://apps.apple.com/app/id6846833034")!

}
