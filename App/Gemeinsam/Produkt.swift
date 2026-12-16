import Foundation

/// Produktname und Kennungen der App. Der Name steht nicht im Code: er kommt aus PRODUKT_NAME in project.yml
/// (Anzeigename CFBundleDisplayName); setzen mit `werkzeuge/name-setzen.py`, Stellen in docs/freigabe-0.3.0.md.
/// Weitere Kennungen hier (Dienst, Bonjour) und die Bundle-ID bleiben bei einer Umbenennung unberuehrt.
enum Produkt {
    /// Anzeigename aus der Info.plist (CFBundleDisplayName = PRODUKT_NAME), sonst CFBundleName.
    static let name: String = {
        for schluessel in ["CFBundleDisplayName", "CFBundleName"] {
            if let n = Bundle.main.object(forInfoDictionaryKey: schluessel) as? String, !n.isEmpty, !n.contains("$(") {
                return n
            }
        }
        return ProcessInfo.processInfo.processName
    }()
    /// Name des MCP-Dienstes (`serverInfo.name`, Eintrag in Claude Code).
    static let dienstName = "cinevia-app"
    /// Bonjour-Dienst der App-Steuerung (REST + MCP, TLS). Auch in project.yml unter NSBonjourServices.
    static let bonjourDienst = "_cinevia-app._tcp"
    /// Bonjour-Dienste des Mediathek-Servers (protokoll/openapi.yaml). Server ab Auftrag 77 kuendigen beide an,
    /// aeltere nur `_filmhort._tcp`; gesucht wird nach beiden, Treffer fallen ueber server_id/Adresse zusammen.
    static let serverBonjourDienste = ["_cinevia._tcp", "_filmhort._tcp"]
    /// Version der App (MARKETING_VERSION in project.yml) und Build ("0.2.0 (12)")
    static var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return b.map { "\(v) (\($0))" } ?? v
    }
    /// URL-Schema der Deep Links (Top Shelf, ansicht_bild, link_oeffnen). Kommt aus der Build-Einstellung
    /// PRODUKT_URL_SCHEMA in project.yml (Produktname klein) ueber CFBundleURLTypes der Info.plist; kein Literal hier.
    static let urlSchema: String = {
        let typen = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schema = (typen?.first?["CFBundleURLSchemes"] as? [String])?.first
        return schema.flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 } ?? name.lowercased()
    }()
}
