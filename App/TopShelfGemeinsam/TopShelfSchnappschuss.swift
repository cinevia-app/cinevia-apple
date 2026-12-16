import Foundation

/// "Weiterschauen" fuer die Top Shelf (tvOS): die App schreibt ihn nach jedem Laden der Reihe in den Container der
/// App-Gruppe (Info.plist `AppGruppe`, Build-Einstellung APP_GRUPPE), die Erweiterung liest ihn. Die Erweiterung spricht
/// nicht selbst mit dem Server (Token im Schluesselbund der App, festgenagelter Fingerabdruck); Poster liegen als Dateien
/// daneben. Tipp und Abspielen fuehren ueber Deep Links (`<schema>://abspielen/…`, `://titel/…`) in die App.
struct TopShelfSchnappschuss: Codable, Equatable, Sendable {
    struct Eintrag: Codable, Equatable, Sendable {
        var titelID: String
        var titel: String
        /// "S01E04" bei Folgen
        var folge: String?
        var position: Double?
        var dauer: Double?
        /// Dateiname des Posters im Ordner des Schnappschusses
        var bild: String?
        /// Deep Links: Abspielen (Play-Taste, ab dem Stand) und Anzeigen (Tipp: Detailseite)
        var abspielen: String
        var anzeigen: String
        /// `server_id` des Servers, dessen IDs der Eintrag traegt (Serverwahl Stufe B; fehlt in aelteren Schnappschuessen)
        var serverID: String? = nil
    }

    /// Ueberschrift der Reihe in der Sprache der App
    var ueberschrift: String
    var server: String
    /// `server_id` des Servers (fehlt in aelteren Schnappschuessen und bei Servern ohne Kennung)
    var serverID: String? = nil
    var erstellt: Date
    var eintraege: [Eintrag]
    /// Zweite Reihe "Merkliste" (fehlt in aelteren Schnappschuessen und bei Servern ohne Merkliste)
    var merklisteUeberschrift: String?
    var merkliste: [Eintrag]?

    static let ordnerName = "TopShelf"
    static let dateiName = "weiterschauen.json"

    /// App-Gruppe aus der Info.plist des Bundles (App oder Erweiterung)
    static var gruppe: String? {
        (Bundle.main.object(forInfoDictionaryKey: "AppGruppe") as? String).flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 }
    }

    static var ordner: URL? {
        guard let g = gruppe, let c = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: g) else { return nil }
        return c.appending(path: ordnerName, directoryHint: .isDirectory)
    }

    static func lies() -> TopShelfSchnappschuss? {
        guard let o = ordner, let d = try? Data(contentsOf: o.appending(path: dateiName)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(TopShelfSchnappschuss.self, from: d)
    }

    func schreibe() throws {
        guard let o = Self.ordner else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: o, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: o.appending(path: Self.dateiName), options: .atomic)
        // Poster, die keiner mehr braucht, weg
        let behalten = Set(eintraege.compactMap(\.bild) + [Self.dateiName])
        for f in (try? FileManager.default.contentsOfDirectory(atPath: o.path)) ?? [] where !behalten.contains(f) {
            try? FileManager.default.removeItem(at: o.appending(path: f))
        }
    }
}
