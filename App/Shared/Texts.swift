import CineviaControl
import Foundation

// UI texts that are not directly in a view: error messages by code, roles, states,
// durations and language names. All via the String Catalog (Localizable.xcstrings, base German, plus English).
// Control (REST/MCP, get_view identifiers, audit, logs) stays language-independent:
// identifiers are names, the tools' messages are part of the documented interface.

/// Readable message for an error, for the UI.
enum ErrorText {
    /// Known codes (app and server, protocol/openapi.yaml `Problem.code`) in the app's language, otherwise the
    /// server's message (it writes German) or the system's (`localizedDescription`, already translated).
    static func display(_ error: Error) -> String {
        guard let f = error as? ControlError else { return error.localizedDescription }
        if let a = f.display { return a }
        // Server message with code (protocol/messages.md): translated, with all values
        if let m = f.serverMessage, ServerMessage.template(m.code) != nil {
            return ServerMessage.text(m)
        }
        // In German the message is more precise (reasons, names); otherwise the translated sentence for the code
        if german { return f.message }
        return text(code: f.code) ?? f.message
    }

    /// The app runs in German
    static var german: Bool { (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("de") }

    static func text(code: String) -> String? {
        switch code {
        case "no_server": String(localized: "No paired server.")
        case "fingerprint": String(localized: "The server reports a different key than the one it uses.")
        case "not_authenticated": String(localized: "This access is no longer valid on the server. Please pair again.")
        case "permission_missing", "no_access": String(localized: "This access lacks the required permission.")
        case "not_found": String(localized: "Not found.")
        case "title_locked": String(localized: "The title is locked.")
        case "source_unreachable": String(localized: "The source is currently unavailable.")
        case "file_unreadable": String(localized: "The file cannot be read.")
        case "format_not_available": String(localized: "Not playable on this device.")
        case "pairing_expired": String(localized: "The pairing request has expired. Please request again.")
        case "code_wrong": String(localized: "The code is wrong.")
        case "pin_wrong": String(localized: "The PIN is not correct.")
        case "pin_locked": String(localized: "Too many wrong PINs. Please wait a moment.")
        case "pin_required": String(localized: "Please set a PIN with 4 to 8 digits first.")
        case "age_rating": String(localized: "Locked by the age rating.")
        case "too_many_requests": String(localized: "Too many requests. Please wait a moment.")
        case "scan_running": String(localized: "The server is scanning its sources.")
        case "not_supported": String(localized: "This server does not support that.")
        case "internal": String(localized: "Server error.")
        default: nil
        }
    }
}

extension DevicePath.Status {
    /// For the settings; `text` remains for logs and control.
    var display: String {
        switch self {
        case .off: String(localized: "off")
        case .isConnecting: String(localized: "connecting")
        case .connected: String(localized: "connected")
        case .waiting(let s, let g): String(localized: "disconnected (\(g)), retrying in \(s) s")
        case .paused(let g): String(localized: "paused (\(g))")
        case .rejected(let g): String(localized: "rejected (\(g))")
        }
    }
}

extension Role {
    var display: String {
        switch self {
        case .read: String(localized: "read", comment: "Role of a control access grant")
        case .control: String(localized: "control", comment: "Role of a control access grant")
        case .manage: String(localized: "manage", comment: "Role of a control access grant")
        case .remote: String(localized: "remote control", comment: "Role of a control access grant")
        }
    }
}

extension TimeFormat {
    /// Running time or remaining time in words of the system language: "1 Std., 58 Min." or "1 hr, 58 min"
    static func duration(_ s: Double) -> String {
        let t = max(0, Int(s.rounded()))
        let units: Set<Duration.UnitsFormatStyle.Unit> = t >= 3600 ? [.hours, .minutes] : t >= 60 ? [.minutes] : [.seconds]
        return Duration.seconds(t).formatted(.units(allowed: units, width: .abbreviated))
    }
}

enum LanguageName {
    /// "deu" -> "Deutsch (deu)" or "German (deu)"; names come from the system (Locale), not from a table.
    static func text(_ code: String) -> String {
        let short = Language.short(code)
        guard let n = Locale.current.localizedString(forLanguageCode: short), !short.isEmpty else { return code }
        return "\(n.prefix(1).uppercased() + n.dropFirst()) (\(code))"
    }
}
