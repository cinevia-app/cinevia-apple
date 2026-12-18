import CineviaProtocol
import CineviaControl
import Foundation
import Testing

/// Translating the message codes with the app's real catalog (App/Shared/ServerMessages.xcstrings)
@Suite("Message codes of the server")
struct MessageTextTests {
    static let catalog: [String: [String: String]] = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "App/Shared/ServerMessages.xcstrings")
        guard let d = try? Data(contentsOf: url), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let s = j["strings"] as? [String: [String: Any]] else { return [:] }
        var r: [String: [String: String]] = [:]
        for (code, e) in s {
            for (language, l) in (e["localizations"] as? [String: [String: [String: String]]]) ?? [:] {
                r[language, default: [:]][code] = l["stringUnit"]?["value"]
            }
        }
        return r
    }()

    static func translator(_ language: String) -> MessageText {
        let k = catalog[language] ?? [:]
        return MessageText { k[$0] }
    }

    /// Template of the catalog with the values filled in, to compare the German output without German literals here
    static func filled(_ language: String, _ code: String, _ values: [String: String]) -> String {
        guard var t = catalog[language]?[code] else { return "<\(code) missing in \(language)>" }
        for (k, v) in values { t = t.replacingOccurrences(of: "{\(k)}", with: v) }
        return t
    }

    @Test("Every code of the server is in the catalog, German and English")
    func complete() {
        for code in MessageCatalog.english.keys {
            #expect(Self.catalog["de"]?[code] != nil, "de missing: \(code)")
            #expect(Self.catalog["en"]?[code] != nil, "en missing: \(code)")
        }
    }

    @Test("Error as from the Pi: title_unknown in English, an unknown code keeps the server's text")
    func failure() {
        let en = Self.translator("en")
        #expect(en.text("title_unknown", ["title_id": "tit-9999"], otherwise: "Server text: tit-9999 unknown.") == "Title tit-9999 does not exist.")
        #expect(en.text("does_not_exist_yet", [:], otherwise: "Text of the server") == "Text of the server")
        #expect(en.text(nil, nil, otherwise: "without a code") == "without a code")
        #expect(Self.translator("de").text("device_unknown", ["device_id": "g-1"], otherwise: "") == Self.filled("de", "device_unknown", ["device_id": "g-1"]))
    }

    @Test("Partial message: field_invalid with message_code range_between")
    func partialMessage() {
        let m = Message("field_invalid", ["field": "limit"]).withPart("message", Message("range_between", ["from": 1, "to": 500]))
        #expect(Self.translator("en").text(m) == "Field limit: 1 to 500")
        #expect(Self.translator("de").text(m)
                == Self.filled("de", "field_invalid", ["field": "limit", "message": Self.filled("de", "range_between", ["from": "1", "to": "500"])]))
        // Partial code unknown: the German text of the partial message stays
        let foreign = Message("field_invalid", ["field": "x"]).withPart("message", Message("new_at_server", [:]))
        #expect(Self.translator("en").text(foreign) == "Field x: new_at_server")
    }

    @Test("Checklist as from the Pi: confidence appended, lists and numbers as the server")
    func values() {
        let en = Self.translator("en")
        #expect(en.text("only_filename_without_year", ["trust": 30], otherwise: "", trust: true)
                == "Only the file name is known, without a year, confidence 30 %")
        #expect(Self.translator("de").text("no_identity", ["trust": 30], otherwise: "", trust: true)
                == Self.filled("de", "no_identity", [:]) + Self.filled("de", "extra.trust", ["trust": "30"]))
        #expect(en.text("no_audio_playable", ["codecs": .list(["truehd", "dts_hd_ma"])], otherwise: "")
                == "no audio track playable (truehd, dts_hd_ma)")
        #expect(en.text("bitrate_too_high", ["mbit": .number(48.5), "max_mbit": .number(40)], otherwise: "") == "48.5 Mbit/s above 40 Mbit/s")
        // German template (with ×), filled in like the server's message catalog does
        let m = Message("resolution_too_high", ["width": 3840, "height": 2160, "max_width": 1920, "max_height": 1080])
        #expect(Self.translator("de").text(m)
                == Self.filled("de", "resolution_too_high", ["width": "3840", "height": "2160", "max_width": "1920", "max_height": "1080"]))
    }
}
