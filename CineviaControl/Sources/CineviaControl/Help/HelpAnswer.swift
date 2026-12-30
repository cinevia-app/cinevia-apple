import Foundation

/// Answer of the tool `help`, from the texts shared by all Cinevia programs (`KnowledgeData.swift`).
struct HelpAnswer: Codable, Sendable {
    var language: String
    var topic: String?
    var text: String

    init(question: String?, topic: String?, language: String?) {
        let k = Knowledge.shared
        let l = language ?? (Locale.preferredLanguages.first?.hasPrefix("de") == true ? "de" : "en")
        self.language = l
        func line(_ e: Knowledge.Entry) -> String { "- \(e.id): \(e.text(l).title)" }
        func trimmed(_ s: String?) -> String? { (s?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : String($0.prefix(500)) } }

        if let t = trimmed(topic) {
            if let e = k.entry(t) { self.topic = e.id; text = k.render(e, l); return }
            let inSection = k.entries.filter { $0.section == t }
            if !inSection.isEmpty { text = inSection.map(line).joined(separator: "\n"); return }
        }
        guard let q = trimmed(question) ?? trimmed(topic) else {
            text = "Sections (help, topic):\n" + k.sections.map { "- \($0.id): \(l == "de" ? $0.de : $0.en)" }.joined(separator: "\n")
            return
        }
        var hits = k.search(q, l)
        // The question may be in the other language than the answer
        let other = k.search(q, l == "de" ? "en" : "de")
        if (other.first?.coverage ?? 0) > (hits.first?.coverage ?? 0) + 0.2 { hits = other }
        guard let best = hits.first, best.coverage >= 0.25 else {
            text = "The help has nothing on this. Say so openly instead of guessing; a person answers at support@juergenkoller.software."
            return
        }
        let unsure = best.coverage < 0.5
        let near = hits.prefix(3).filter { $0.score > best.score * (unsure ? 0.7 : 0.55) }
        let rest = hits.dropFirst(near.count).prefix(4)
        var parts = unsure ? ["Perhaps no topic answers this exactly; these come closest. If the answer is not in them, say so openly."] : []
        parts += near.map { k.render($0.entry, l) }
        if !rest.isEmpty { parts.append("Further topics (help, topic):\n" + rest.map { line($0.entry) }.joined(separator: "\n")) }
        parts.append("Tools named here that this app does not have belong to the server.")
        self.topic = best.entry.id
        text = parts.joined(separator: "\n\n")
    }
}
