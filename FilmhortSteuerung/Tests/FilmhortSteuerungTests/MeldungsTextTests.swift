import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import Testing

/// Uebersetzen der Meldungscodes mit dem echten Katalog der App (App/Gemeinsam/Meldungen.xcstrings)
@Suite("Meldungscodes des Servers")
struct MeldungsTextTests {
    static let katalog: [String: [String: String]] = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "App/Gemeinsam/Meldungen.xcstrings")
        guard let d = try? Data(contentsOf: url), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let s = j["strings"] as? [String: [String: Any]] else { return [:] }
        var r: [String: [String: String]] = [:]
        for (code, e) in s {
            for (sprache, l) in (e["localizations"] as? [String: [String: [String: String]]]) ?? [:] {
                r[sprache, default: [:]][code] = l["stringUnit"]?["value"]
            }
        }
        return r
    }()

    static func uebersetzer(_ sprache: String) -> MeldungsText {
        let k = katalog[sprache] ?? [:]
        return MeldungsText { k[$0] }
    }

    @Test("Jeder Code des Servers steht im Katalog, Deutsch und Englisch")
    func vollstaendig() {
        for code in Meldungskatalog.deutsch.keys {
            #expect(Self.katalog["de"]?[code] != nil, "de fehlt: \(code)")
            #expect(Self.katalog["en"]?[code] != nil, "en fehlt: \(code)")
        }
    }

    @Test("Fehler wie vom Pi: titel_unbekannt englisch, unbekannter Code bleibt beim Text des Servers")
    func fehler() {
        let en = Self.uebersetzer("en")
        #expect(en.text("titel_unbekannt", ["titel_id": "tit-9999"], sonst: "Titel tit-9999 gibt es nicht.") == "Title tit-9999 does not exist.")
        #expect(en.text("gibt_es_noch_nicht", [:], sonst: "Text des Servers") == "Text des Servers")
        #expect(en.text(nil, nil, sonst: "ohne Code") == "ohne Code")
        #expect(Self.uebersetzer("de").text("geraet_unbekannt", ["geraet_id": "g-1"], sonst: "") == "Gerät g-1 gibt es nicht.")
    }

    @Test("Teilmeldung: feld_ungueltig mit meldung_code bereich")
    func teilmeldung() {
        let m = Meldung("feld_ungueltig", ["feld": "limit"]).mitTeil("meldung", Meldung("bereich", ["von": 1, "bis": 500]))
        #expect(Self.uebersetzer("en").text(m) == "Field limit: 1 to 500")
        #expect(Self.uebersetzer("de").text(m) == "Feld limit: 1 bis 500")
        // Teilcode unbekannt: deutscher Text der Teilmeldung bleibt
        let fremd = Meldung("feld_ungueltig", ["feld": "x"]).mitTeil("meldung", Meldung("neu_beim_server", [:]))
        #expect(Self.uebersetzer("en").text(fremd) == "Field x: neu_beim_server")
    }

    @Test("Pruefliste wie vom Pi: Vertrauen angehaengt, Listen und Zahlen wie der Server")
    func werte() {
        let en = Self.uebersetzer("en")
        #expect(en.text("nur_dateiname_ohne_jahr", ["vertrauen": 30], sonst: "", vertrauen: true)
                == "Only the file name is known, without a year, confidence 30 %")
        #expect(Self.uebersetzer("de").text("keine_identitaet", ["vertrauen": 30], sonst: "", vertrauen: true)
                == "Keine belastbare Identität, Vertrauen 30 %")
        #expect(en.text("kein_ton_abspielbar", ["codecs": .liste(["truehd", "dts_hd_ma"])], sonst: "")
                == "No playable audio track (truehd, dts_hd_ma)")
        #expect(en.text("bitrate_zu_hoch", ["mbit": .zahl(48.5), "max_mbit": .zahl(40)], sonst: "") == "48.5 Mbit/s above 40 Mbit/s")
        // Deutsch wie Meldungskatalog.text des Servers, bis auf Umlaute
        let m = Meldung("aufloesung_zu_hoch", ["breite": 3840, "hoehe": 2160, "max_breite": 1920, "max_hoehe": 1080])
        #expect(Self.uebersetzer("de").text(m) == "3840×2160 über 1920×1080")
    }
}
