import CineviaProtocol
import SwiftUI

// Server metadata (`Title.metadata`, lookup against Wikidata/TMDB) for the detail page and control. Texts come in the
// app's language (`language=` on GET /titles/{id}); if one is missing there, the server sends the other language's.
// Identifiers as in get_view: `meta:<field>` (name in `text`, value in `details`).

enum MetadataRows {
    struct Row: Identifiable, Equatable {
        /// Field: `originalTitle`, `appeared`, `runtime`, `genres`, `fsk`, `director`, `cast`, `language`, `rating`,
        /// `episode`, `episodeDescription`, `description`, `content`
        let id: String
        let name: String
        let value: String
    }

    /// Release year: identity, otherwise from the release date
    static func year(_ t: Title) -> Int? {
        t.identity.year ?? t.metadata?.releaseDate.flatMap { Int($0.prefix(4)) }
    }

    /// Seconds: metadata (Wikidata P2047), otherwise the expected runtime of the identity
    static func runtime(_ t: Title) -> Double? {
        t.metadata?.runtime ?? t.identity.runtimeExpected
    }

    /// "September 7, 1997" or "1997"
    static func date(_ s: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard s.count == 10, let d = f.date(from: s) else { return s }
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = TimeZone(identifier: "UTC")!
        return d.formatted(style)
    }

    static func fskText(_ n: Int) -> String { String(localized: "FSK \(n)") }

    /// All fields the server delivered, in the order of the detail page. Empty ones are omitted.
    static func lines(_ t: Title) -> [Row] {
        let m = t.metadata
        var z: [Row] = []
        func extra(_ id: String, _ name: String, _ value: String?) {
            guard let w = value?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty else { return }
            z.append(Row(id: id, name: name, value: w))
        }
        if let s = t.identity.series {
            extra("episode", String(localized: "Episode"),
                 [Series.short(s), m?.episodeTitle ?? s.episodeTitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        }
        let original = m?.originalTitle ?? t.identity.originalTitle
        if let o = original, o.compare(t.identity.title, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame {
            extra("original_title", String(localized: "Original Title"), o)
        }
        extra("appeared", String(localized: "Released"), m?.releaseDate.map(date) ?? t.identity.year.map(String.init))
        extra("runtime", String(localized: "Runtime"), runtime(t).map { TimeFormat.duration($0) })
        extra("genres", String(localized: "Genres"), m?.genres?.joined(separator: ", "))
        extra("fsk", String(localized: "Age Rating"), m?.fsk.map(fskText))
        extra("director", String(localized: "Director"), m?.director?.joined(separator: ", "))
        extra("cast", String(localized: "Cast"), m?.cast?.joined(separator: ", "))
        extra("language", String(localized: "Original Language"), m?.language.map(LanguageName.text))
        extra("rating", String(localized: "Rating"), m?.rating.map { "\($0.formatted(.number.precision(.fractionLength(1)))) / 10" })
        extra("episode_description", String(localized: "About the episode"), m?.episodeDescription)
        // Plot (TMDB) and short description (Wikidata); for episodes without their own texts those of the series
        extra("content", String(localized: "Plot"), m?.content)
        if m?.description != m?.content { extra("description", String(localized: "Description"), m?.description) }
        return z
    }
}

/// FSK badge in the colors of the official labels (0 white, 6 yellow, 12 green, 16 blue, 18 red). Black text, white on
/// red: at least 4.5:1 (green 6.6, blue 7.1, red 4.9; docs/accessibility.md).
struct FSKBadge: View {
    let level: Int

    var body: some View {
        Text(verbatim: "\(level)")
            .font(.callout.weight(.bold)).monospacedDigit()
            .foregroundStyle(level >= 18 ? Color.white : Color.black)
            .frame(minWidth: 28)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Self.color(level), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondaryText, lineWidth: level == 0 ? 1 : 0))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(MetadataRows.fskText(level))
            .identifier("meta:fsk")
    }

    static func color(_ n: Int) -> Color {
        switch n {
        case ..<6: Color.white
        case ..<12: Color(red: 1, green: 0xED / 255, blue: 0)
        case ..<16: Color(red: 0, green: 0xA6 / 255, blue: 0x51 / 255)
        case ..<18: Color(red: 0, green: 0xA0 / 255, blue: 0xE3 / 255)
        default: Color(red: 0xE3 / 255, green: 0, blue: 0x0F / 255)
        }
    }
}
