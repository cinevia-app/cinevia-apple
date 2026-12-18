import CineviaProtocol
import Foundation
import SwiftUI

// Image credit for the poster (`Title.images.poster_nachweis`, server session 60): images from Wikimedia Commons are
// mostly under a free license that requires author and license when shown. The server fetches the details during
// matching; the app only displays them and never queries Commons or Wikidata itself. The image's page is shown as text
// (no link: tvOS has no browser, and the app does not open addresses a server names).

enum ImageCredits {
    /// One line: "Image: Mara Beispiel · CC BY-SA 4.0 · Wikimedia Commons". Without author and license (Commons was not
    /// reachable, matching before version 12) the pointer to the image's page, where all details are.
    /// `backdrop`: credit of the landscape image (`backdrop_attribution`, server session 66), "Background: …".
    static func text(_ n: ImageAttribution, backdrop: Bool = false) -> String {
        switch n.source {
        case "converter":
            return backdrop ? String(localized: "Background from the film") : String(localized: "Image from the film")
        case "commons":
            let parts = [n.author, n.license].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if parts.isEmpty {
                return backdrop ? String(localized: "Background: Wikimedia Commons (author and license on the image page)")
                    : String(localized: "Image: Wikimedia Commons (author and licence on the image page)")
            }
            return backdrop ? String(localized: "Background: \(parts.joined(separator: " · ")) · Wikimedia Commons")
                : String(localized: "Image: \(parts.joined(separator: " · ")) · Wikimedia Commons")
        case "tmdb":
            // Credit that TMDB requires, verbatim (server from session 65 provides it as `credit`)
            return (backdrop ? String(localized: "Background: TMDB") : String(localized: "Image: TMDB")) + " · "
                + (n.credit?.nilIfEmpty ?? TMDB.hint)
        default:
            return backdrop ? String(localized: "Background: \(n.source)") : String(localized: "Image: \(n.source)")
        }
    }

    /// Page of the image as readable text without scheme: "commons.wikimedia.org/wiki/File:Dune (Logo).png". Only https.
    static func page(_ n: ImageAttribution) -> String? {
        guard let s = n.page, let u = URL(string: s), u.scheme == "https", let host = u.host(), !host.isEmpty else { return nil }
        return host + (u.path(percentEncoded: false))
    }

    /// For get_view: the server's fields as they came
    static func details(_ n: ImageAttribution, origin: String?) -> String {
        let fields: [String?] = [
            origin.map { "origin \($0)" }, "source \(n.source)", n.author.map { "urheber \($0)" }, n.license.map { "lizenz \($0)" },
            n.licenseUrl.map { "license_url \($0)" }, n.page.map { "page \($0)" }, n.credit.map { "nennung \($0)" },
        ]
        return fields.compactMap { $0 }.joined(separator: " · ")
    }
}

/// Image credit as small lines below the header of the detail page (`image_credits`, the one of the background
/// `image_credits_background`) and in the matching next to the candidate's image (`image_credits_matching`). One element for
/// VoiceOver.
struct ImageCreditsRow: View {
    let attribution: ImageAttribution
    var identifier = "image_credits"
    /// Credit of the background image (`image_credits_background`)
    var backdrop = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Author details from Commons can be long: at most three lines, the page lists everything
            // Own identifiers: the audit checks the lines individually (over the background image it reports them like `meta` as
            // truncated, even though they are fully on screen; BarrierefreiheitTests.bekannt)
            Text(ImageCredits.text(attribution, backdrop: backdrop)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .identifier(identifier + "_text")
            if let s = ImageCredits.page(attribution) {
                Text(verbatim: s).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .identifier(identifier + "_page")
            }
        }
        .font(.caption).foregroundStyle(.secondaryText)
        .accessibilityElement(children: .combine)
        .identifier(identifier)
    }
}
