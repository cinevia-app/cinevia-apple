import CineviaControl
import SwiftUI

/// Self-explanatory pairing for new users (task Engine 56): what the code is, where to find it (the server's web page,
/// terminal, AI assistant via MCP) and help links. Names agreed with server session 86: web `#/pairing`,
/// `sudo cinevia-server pairing`, MCP tool `pending_pairings`.
enum PairingHelp {
    /// Help page, pairing section
    static let pairingHelp = URL(string: "https://juergenkoller.software/cinevia/support/#pair")!
    /// Help page, server setup section
    static let serverHelp = URL(string: "https://juergenkoller.software/cinevia/support/#server")!
    /// Command on the server (from server 86); `journalctl` as fallback for older servers (the log line has existed for a long time)
    static let command = "sudo cinevia-server pairing"
    static let commandLog = "journalctl -u cinevia-server -n 50 | grep Kopplung"  // language-check: german-data (log line of older servers)
    /// Phrase for the AI assistant (MCP tool `pending_pairings`)
    static var mcpPhrase: String { String(localized: "Show me the pending pairing") }

    /// The server's web UI, directly at the pending pairings
    static func serverPage(_ address: String) -> URL? {
        var a = address
        while a.hasSuffix("/") { a.removeLast() }
        return URL(string: a + "/web/#/pairing")
    }

    /// Confirmation errors in plain words; `requestNew` = the request is no longer valid, only a new code helps.
    static func failure(_ error: Error) -> (text: String, requestNew: Bool) {
        guard let f = error as? ControlError else { return (ErrorText.display(error), false) }
        let message = f.serverMessage?.code
        switch (f.code, message) {
        case ("code_wrong", _):
            if case .whole(let n)? = f.serverMessage?.values["attempts"] {
                return (String(localized: "The code is wrong. Please compare it digit by digit with the code on the server (\(n) attempts left)."), false)
            }
            return (String(localized: "The code is wrong. Please compare it digit by digit with the code on the server."), false)
        case (_, "pairing_discarded"):
            return (String(localized: "Too many wrong codes: the server discarded this request. Please request a new code."), true)
        case (_, "pairing_completed"):
            return (String(localized: "This request has already been completed. Please request a new code."), true)
        case ("pairing_expired", _), (_, "pairing_timed_out"), (_, "pairing_unknown"):
            return (String(localized: "The code has expired (it is valid for 5 minutes) or the server was restarted. Please request a new code."), true)
        case ("too_many_requests", _), ("locked", _):
            return (String(localized: "The server is not accepting further attempts right now. Please wait a moment, then request a new code."), true)
        default:
            return (ErrorText.display(error), false)
        }
    }
}

/// External link. tvOS has no browser: there a press on the button shows a QR code and the address (to scan with a
/// phone); with `open` both are shown right away.
struct ExternalLink: View {
    let title: LocalizedStringKey
    let url: URL
    let symbol: String
    let identifier: String
    var open = false
    var focus: FocusState<String?>.Binding?
    @State private var show = false

    var body: some View {
        #if os(tvOS)
        if !open {
            Button { show.toggle() } label: { Label(title, systemImage: symbol) }
                .controllableOptional(identifier, focus: focus)
        }
        if open || show {
            HStack(alignment: .center, spacing: 32) {
                QRCode(text: url.absoluteString).frame(width: 240, height: 240)
                VStack(alignment: .leading, spacing: 8) {
                    if open { Text(title).font(.headline) }
                    Text("Scan with your phone or open in a browser:").foregroundStyle(.secondaryText)
                    Text(verbatim: url.absoluteString).font(.callout).monospaced()
                }
            }
            .identifier(identifier + "_qr")
            .focusable()
        }
        #else
        Link(destination: url) { Label(title, systemImage: symbol) }
            .controllableOptional(identifier, focus: focus)
        #endif
    }
}

extension View {
    /// `controllable` with focus where the view manages one; otherwise only the identifier (settings)
    @ViewBuilder func controllableOptional(_ id: String, focus: FocusState<String?>.Binding?) -> some View {
        if let focus { controllable(id, focus: focus) } else { identifier(id) }
    }
}

/// Explanation and the three ways to the code; below the code field on the pairing screen.
struct CodeRoutes: View {
    let servername: String
    let address: String
    let deviceName: String
    let focus: FocusState<String?>.Binding

    var body: some View {
        Section {
            if let url = PairingHelp.serverPage(address) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("1. On the server page in a browser").font(.headline)
                    Text("Under “Pairing”, the code is shown next to “\(deviceName)”. Not signed in? Open the page on the server computer itself, or get a one-time link there with “sudo cinevia-server web-link”.")
                        .font(.callout).foregroundStyle(.secondaryText)
                }
                ExternalLink(title: "Open Server Page", url: url, symbol: "safari", identifier: "server_page_open",
                             open: Self.tvOS, focus: focus)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("2. In a terminal on the server").font(.headline)
                Text(verbatim: PairingHelp.command).font(.callout).monospaced().isSelectable()
                    .identifier("command_pairing")
                Text("Older servers: the code is in the log.").font(.caption).foregroundStyle(.secondaryText)
                Text(verbatim: PairingHelp.commandLog).font(.caption).monospaced().isSelectable()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("3. With an AI assistant").font(.headline)
                Text("If the server is connected via MCP and “mcpPairing” is turned on there (off by default for security), ask it: “\(PairingHelp.mcpPhrase)”.")
                    .font(.callout).foregroundStyle(.secondaryText).isSelectable()
                    .identifier("path_mcp")
            }
            ExternalLink(title: "Help with Pairing", url: PairingHelp.pairingHelp, symbol: "questionmark.circle",
                         identifier: "help_pair", focus: focus)
        } header: {
            Text("Where Is the Code?")
        }
    }

    static var tvOS: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }
}

/// Help links (server screen and settings): pairing and server setup
struct HelpLinks: View {
    var focus: FocusState<String?>.Binding?

    var body: some View {
        ExternalLink(title: "Pairing: How It Works", url: PairingHelp.pairingHelp, symbol: "questionmark.circle",
                     identifier: "help_pair", focus: focus)
        ExternalLink(title: "No server yet? Here’s how to set one up", url: PairingHelp.serverHelp, symbol: "server.rack",
                     identifier: "help_server", focus: focus)
    }
}
