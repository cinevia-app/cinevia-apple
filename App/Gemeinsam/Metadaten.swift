import FilmhortProtokoll
import SwiftUI

// Metadaten des Servers (`Titel.metadaten`, Abgleich mit Wikidata/TMDB) fuer Detailseite und Steuerung. Texte kommen in
// der Sprache der App (`sprache=` an GET /titel/{id}); fehlt einer dort, schickt der Server den der anderen Sprache.
// Kennungen wie in ansicht_lesen: `meta:<feld>` (Name in `text`, Wert in `details`).

enum MetadatenZeilen {
    struct Zeile: Identifiable, Equatable {
        /// Feld: `originaltitel`, `erschienen`, `laufzeit`, `genres`, `fsk`, `regie`, `besetzung`, `sprache`, `bewertung`,
        /// `folge`, `folgenbeschreibung`, `beschreibung`, `inhalt`
        let id: String
        let name: String
        let wert: String
    }

    /// Erscheinungsjahr: Identitaet, sonst aus dem Erscheinungsdatum
    static func jahr(_ t: Titel) -> Int? {
        t.identitaet.jahr ?? t.metadaten?.erscheinungsdatum.flatMap { Int($0.prefix(4)) }
    }

    /// Sekunden: Metadaten (Wikidata P2047), sonst die Soll-Laufzeit der Identitaet
    static func laufzeit(_ t: Titel) -> Double? {
        t.metadaten?.laufzeit ?? t.identitaet.laufzeitSoll
    }

    /// "7. September 1997" bzw. "1997"
    static func datum(_ s: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard s.count == 10, let d = f.date(from: s) else { return s }
        var stil = Date.FormatStyle(date: .long, time: .omitted)
        stil.timeZone = TimeZone(identifier: "UTC")!
        return d.formatted(stil)
    }

    static func fskText(_ n: Int) -> String { String(localized: "FSK \(n)") }

    /// Alle Felder, die der Server geliefert hat, in der Reihenfolge der Detailseite. Leere fehlen.
    static func zeilen(_ t: Titel) -> [Zeile] {
        let m = t.metadaten
        var z: [Zeile] = []
        func dazu(_ id: String, _ name: String, _ wert: String?) {
            guard let w = wert?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty else { return }
            z.append(Zeile(id: id, name: name, wert: w))
        }
        if let s = t.identitaet.serie {
            dazu("folge", String(localized: "Folge"),
                 [Serie.kurz(s), m?.folgentitel ?? s.folgentitel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        }
        let original = m?.originaltitel ?? t.identitaet.originaltitel
        if let o = original, o.compare(t.identitaet.titel, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame {
            dazu("originaltitel", String(localized: "Originaltitel"), o)
        }
        dazu("erschienen", String(localized: "Erschienen"), m?.erscheinungsdatum.map(datum) ?? t.identitaet.jahr.map(String.init))
        dazu("laufzeit", String(localized: "Laufzeit"), laufzeit(t).map { Zeit.dauer($0) })
        dazu("genres", String(localized: "Genres"), m?.genres?.joined(separator: ", "))
        dazu("fsk", String(localized: "Altersfreigabe"), m?.fsk.map(fskText))
        dazu("regie", String(localized: "Regie"), m?.regie?.joined(separator: ", "))
        dazu("besetzung", String(localized: "Besetzung"), m?.besetzung?.joined(separator: ", "))
        dazu("sprache", String(localized: "Originalsprache"), m?.sprache.map(Sprachname.text))
        dazu("bewertung", String(localized: "Bewertung"), m?.bewertung.map { "\($0.formatted(.number.precision(.fractionLength(1)))) / 10" })
        dazu("folgenbeschreibung", String(localized: "Über die Folge"), m?.folgenbeschreibung)
        // Handlung (TMDB) und Kurzbeschreibung (Wikidata); bei Folgen ohne eigene Texte die der Serie
        dazu("inhalt", String(localized: "Handlung"), m?.inhalt)
        if m?.beschreibung != m?.inhalt { dazu("beschreibung", String(localized: "Beschreibung"), m?.beschreibung) }
        return z
    }
}

/// FSK-Plakette in den Farben der Kennzeichen (0 weiss, 6 gelb, 12 gruen, 16 blau, 18 rot). Schrift schwarz, auf Rot
/// weiss: mindestens 4,5:1 (gruen 6,6, blau 7,1, rot 4,9; docs/barrierefreiheit.md).
struct FSKPlakette: View {
    let stufe: Int

    var body: some View {
        Text(verbatim: "\(stufe)")
            .font(.callout.weight(.bold)).monospacedDigit()
            .foregroundStyle(stufe >= 18 ? Color.white : Color.black)
            .frame(minWidth: 28)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Self.farbe(stufe), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.nebentext, lineWidth: stufe == 0 ? 1 : 0))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(MetadatenZeilen.fskText(stufe))
            .kennung("meta:fsk")
    }

    static func farbe(_ n: Int) -> Color {
        switch n {
        case ..<6: Color.white
        case ..<12: Color(red: 1, green: 0xED / 255, blue: 0)
        case ..<16: Color(red: 0, green: 0xA6 / 255, blue: 0x51 / 255)
        case ..<18: Color(red: 0, green: 0xA0 / 255, blue: 0xE3 / 255)
        default: Color(red: 0xE3 / 255, green: 0, blue: 0x0F / 255)
        }
    }
}
