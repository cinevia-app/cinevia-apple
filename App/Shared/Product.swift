import Foundation

/// Product name and identifiers of the app. The name is not in the code: it comes from CINEVIA_PRODUCT_NAME in
/// project.yml (display name CFBundleDisplayName); set it with `scripts/set-name.py`, places in the 0.3.0 release notes.
/// Further identifiers here (service, Bonjour) and the bundle ID stay untouched by a rename.
enum Product {
    /// Display name from the Info.plist (CFBundleDisplayName = CINEVIA_PRODUCT_NAME), otherwise CFBundleName.
    static let name: String = {
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let n = Bundle.main.object(forInfoDictionaryKey: key) as? String, !n.isEmpty, !n.contains("$(") {
                return n
            }
        }
        return ProcessInfo.processInfo.processName
    }()
    /// Name of the MCP service (`serverInfo.name`, entry in Claude Code).
    static let serviceName = "cinevia-app"
    /// Bonjour service of the app control (REST + MCP, TLS). Also in project.yml under NSBonjourServices.
    static let bonjourService = "_cinevia-app._tcp"
    /// Bonjour services of the library server (protocol/openapi.yaml). Servers from task 77 announce both, older ones
    /// only the old service name (product's former name); both are browsed, hits are merged via server_id/address.
    static let serverBonjourServices = ["_cinevia._tcp", "_filmhort._tcp"]  // language-check: german-data (former name)
    /// App version (MARKETING_VERSION in project.yml) and build ("0.2.0 (12)")
    static var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return b.map { "\(v) (\($0))" } ?? v
    }
    /// URL scheme of the deep links (Top Shelf, get_view_image, open_link). Comes from the build setting
    /// CINEVIA_URL_SCHEME in project.yml (product name in lowercase) via CFBundleURLTypes of the Info.plist; no literal here.
    static let urlScheme: String = {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schema = (types?.first?["CFBundleURLSchemes"] as? [String])?.first
        return schema.flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 } ?? name.lowercased()
    }()
}
