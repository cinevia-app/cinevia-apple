import CineviaProtocol
import Foundation
import SwiftUI

// TMDB as an optional server setting (Owner 16.11.2026, task Engine 43; server session 65 in the submodule): the
// customer enters their own TMDB key, and the server uses it to fetch posters and a second running time. The app
// never queries TMDB itself; it only sets the setting (`PATCH /settings` with `tmdb_key`, permission
// `manage`) and shows the attribution TMDB requires. `GET /settings` only reports `tmdb_key_set`;
// older servers do not report it, and then the section does not appear.

enum TMDB {
    /// Attribution per the TMDB terms, verbatim and untranslated (the server provides it as `credit`)
    static let hint = "This product uses the TMDB API but is not endorsed or certified by TMDB."
    /// Terms of use of the API (as a link on iOS and macOS, as text on tvOS)
    static let conditions = URL(string: "https://www.themoviedb.org/api-terms-of-use")!
}

/// What `GET /settings` says about TMDB. nil (in `off`): the server does not know the setting.
struct TMDBState: Equatable, Sendable {
    var isSet: Bool
    /// `origin.tmdb_key` (standard, configuration, api), if the server provides it
    var origin: String?

    static func off(_ e: ServerSettings) -> TMDBState? {
        guard let g = e.tmdbKeySet else { return nil }
        return TMDBState(isSet: g, origin: e.origin[SettingsChange.CodingKeys.tmdbKey.rawValue])
    }
}

enum TMDBText {
    /// Check the input like the server does (`isTmdbKeyClean`: 16 to 1024 visible ASCII characters). Leading and
    /// trailing whitespace is dropped.
    static func sanitized(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return ServerSettings.isTmdbKeyClean(t) ? t : nil
    }

    static func statusText(_ t: TMDBState) -> String {
        t.isSet ? String(localized: "Key entered") : String(localized: "No key entered")
    }
}

/// "Posters from TMDB" section on the server page. Identifiers: tmdb (heading), tmdb_state, tmdb_input,
/// tmdb_save, tmdb_remove, tmdb_message, tmdb_hint, tmdb_terms.
struct TMDBSettingSection: View {
    let snapshot: TMDBState
    let may: Bool
    let isSaving: Bool
    let message: String?
    let focus: FocusState<String?>.Binding
    let set: (String?) async -> Bool
    @State private var input = ""
    #if os(tvOS)
    private static let removeRole: ButtonRole? = nil
    #else
    private static let removeRole: ButtonRole? = .destructive
    #endif

    var body: some View {
        Section {
            LabeledContent("TMDB", value: TMDBText.statusText(snapshot)).identifier("tmdb_state")
            if may {
                // Input via the device's keyboard (tvOS: on-screen keyboard or iPhone as keyboard)
                SecureField(snapshot.isSet ? "New key" : "TMDB key", text: $input)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .identifier("tmdb_input")
                Button(isSaving ? "Saving …" : "Save key") {
                    guard let s = TMDBText.sanitized(input) else { return }
                    Task { if await set(s) { input = "" } }
                }
                .disabled(isSaving || TMDBText.sanitized(input) == nil)
                .controllable("tmdb_save", focus: focus).id("tmdb_save")
                if snapshot.isSet {
                    // tvOS: without a role (pale red on the white focus is barely readable, image tmdb-tvos.png of check run 47)
                    Button("Remove key", role: Self.removeRole) { Task { _ = await set(nil) } }
                        .disabled(isSaving)
                        .controllable("tmdb_remove", focus: focus).id("tmdb_remove")
                }
            } else {
                Text("Entering a key requires an access with the manage permission.").foregroundStyle(.secondaryText)
            }
            if let message { Text(message).foregroundStyle(Color.failure).identifier("tmdb_message") }
        } header: {
            Text("Posters from TMDB").accessibilityAddTraits(.isHeader).identifier("tmdb")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Optional: with your own TMDB key, the server also gets posters and running times from TMDB. You get the key with a TMDB account; the TMDB terms of use apply. Without a key, everything stays as it is.")
                    .identifier("tmdb_hint")
                #if os(tvOS)
                Text(verbatim: "themoviedb.org/api-terms-of-use").identifier("tmdb_terms")
                #else
                Link("TMDB terms of use", destination: TMDB.conditions).identifier("tmdb_terms")
                #endif
                Text(verbatim: TMDB.hint)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
