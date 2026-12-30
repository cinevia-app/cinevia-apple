import CineviaProtocol
import Foundation

// Encrypted disc images (server: `Tech.encrypted`, e.g. the raw image of an HD DVD). Nobody can play such a file, but
// the user wants the movie: if the title has another file, that one is the title's version and the image
// does not appear at all. If the image stands alone, the detail page offers the other HD discs of the movie in the
// library. How to back up a disc is not the app's subject.

enum EncryptedDisc {
    /// Versions without the encrypted image, if there is another one
    static func usable(_ all: [File]) -> [File] {
        let rest = all.filter { $0.tech.encrypted != true }
        return rest.isEmpty ? all : rest
    }

    /// The title has nothing but encrypted images
    static func isAlone(_ all: [File]) -> Bool { !all.isEmpty && all.allSatisfy { $0.tech.encrypted == true } }

    static var text: String {
        String(localized: "This disc image is encrypted and cannot be played.")
    }

    /// Same movie on another HD disc
    static func isOther(_ t: TitleSummary, than title: Title) -> Bool {
        guard t.id != title.id, t.available, let id = title.identity.tmdbId, t.tmdbId == id else { return false }
        return ["2160p", "1080p", "720p"].contains(t.resolution ?? "")
    }

    /// "Open Miami Vice (2006) in 1080p"
    static func offer(_ t: TitleSummary) -> String {
        let year = t.year.map { " (\($0))" } ?? ""
        return String(localized: "Open \(t.title + year) in \(t.resolution ?? "")", comment: "Button: another disc of the same movie, with its resolution")
    }
}

extension TitleState {
    /// Other HD discs of the movie, only for a title that has nothing but an encrypted image
    func loadOtherDiscs(_ server: ServerConnection) async {
        guard let t = title, EncryptedDisc.isAlone(t.variants) else { otherDiscs = []; return }
        guard let page = try? await server.titlePage(search: t.identity.title, after: nil, kind: .movie) else { return }
        otherDiscs = page.items.filter { EncryptedDisc.isOther($0, than: t) }
    }
}
