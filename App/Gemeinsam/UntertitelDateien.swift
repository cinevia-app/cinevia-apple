import CineviaEngine
import FilmhortProtokoll
import Foundation

/// Untertiteldateien neben dem Film (`Film (2001).de.srt`, `.en.forced.ass`, `.Deutsch.sdh.vtt`) als eigene Spuren ab 10001
/// (Server ab Sitzung 40, Pruefpunkt S72). Die App spielt keine HLS-Fassung; fuer sie nennt der Server die Dateien in
/// `GET /dateien/{id}/untertitel` (mit `datei`, Sprache, `erzwungen`, `sdh` aus dem Namen) und im Aushandeln
/// (`Angebot.untertitel`, Weg `webvtt` oder `datei`).
///
/// Wie die App sie holt: als WebVTT (`format=webvtt`), wenn die Spur es anbietet (der Server wandelt SRT und ASS/SSA und
/// kodiert nach UTF-8 um), sonst das Original (`format=roh`, Weg `datei`), wenn es SRT oder WebVTT ist. ASS im Original
/// liest die Engine nicht.
///
/// Pi-schonend: keine eigene Anfrage beim Oeffnen (die Liste kommt mit der der Bildspuren, das Angebot aus dem
/// Aushandeln); die Datei erst, wenn die Spur gewaehlt ist (Engine).
enum UntertitelDateienVomServer {
    struct Eintrag: Equatable {
        var spur: Int
        var format: String
        var sprache: String
        var erzwungen: Bool
        var sdh: Bool
        var standard: Bool
        var datei: String?
        /// "webvtt" oder "roh"
        var abruf: String
        /// Vom Server aus einer Bildspur erkannt: Feld `erkannt` der Liste (Server-Sitzung 64), sonst am Namen
        /// (`….ocr.vtt`, Texterkennung.swift; aeltere Server und das Angebot nennen das Feld nicht)
        var vomServerErkannt: Bool?
        var erkannt: Bool { vomServerErkannt == true || Texterkennung.istErkannt(datei: datei) }
    }

    /// Erste Spurnummer der Untertiteldateien (`UntertitelSpur.datei`)
    static let ersteSpur = 10_001

    static func istDatei(_ s: UntertitelSpur) -> Bool { s.datei != nil || s.spur >= ersteSpur }

    /// Formate, die die Engine im Original liest
    static let originalLesbar: Set<String> = ["srt", "webvtt"]

    /// Format aus dem Dateinamen (das Angebot nennt keines): `.srt`, `.vtt`, `.ass`, `.ssa`
    static func format(datei: String?) -> String? {
        guard let d = datei?.lowercased() else { return nil }
        if d.hasSuffix(".srt") { return "srt" }
        if d.hasSuffix(".vtt") { return "webvtt" }
        if d.hasSuffix(".ass") || d.hasSuffix(".ssa") { return "ass" }
        return nil
    }

    /// Spuren aus der Liste (`GET /dateien/{id}/untertitel`), ergaenzt um die des Angebots, die dort fehlen (Liste
    /// gescheitert oder aelter als das Angebot). Reihenfolge: nach Spurnummer, wie die Dateinamen.
    static func auswahl(liste: [UntertitelSpur]?, angebot: [Angebot.Untertitel]?) -> [Eintrag] {
        var r: [Eintrag] = []
        for s in liste ?? [] where istDatei(s) {
            let a = s.angeboten ?? []
            let abruf: String
            if a.contains(.webvtt) {
                abruf = "webvtt"
            } else if a.contains(.roh), originalLesbar.contains(s.format.rawValue) {
                abruf = "roh"
            } else {
                continue
            }
            r.append(Eintrag(spur: s.spur, format: s.format.rawValue, sprache: s.sprache ?? "und", erzwungen: s.erzwungen == true,
                             sdh: s.sdh == true, standard: s.standard == true, datei: s.datei, abruf: abruf,
                             vomServerErkannt: s.erkannt))
        }
        for u in angebot ?? [] where (u.datei != nil || u.spur >= ersteSpur) && !r.contains(where: { $0.spur == u.spur }) {
            let f = format(datei: u.datei)
            let abruf: String
            switch u.weg {
            case .webvtt: abruf = "webvtt"
            // Weg datei: das Original in einem Format, das die App gemeldet hat (SRT)
            case .datei where originalLesbar.contains(f ?? "srt"): abruf = "roh"
            default: continue
            }
            r.append(Eintrag(spur: u.spur, format: f ?? "srt", sprache: u.sprache ?? "und", erzwungen: u.erzwungen == true,
                             sdh: u.sdh == true, standard: false, datei: u.datei, abruf: abruf))
        }
        return r.sorted { $0.spur < $1.spur }
    }

    /// `…/api/v1/dateien/<datei>/untertitel/<spur>?format=<abruf>` auf dem Server der Stream-Adresse
    static func adresse(stream: URL, datei: String, spur: Int, abruf: String) -> URL? {
        guard let z = BildUntertitelVomServer.zeitplan(stream: stream, datei: datei, spur: spur),
              var k = URLComponents(url: z, resolvingAgainstBaseURL: false) else { return nil }
        k.queryItems = [URLQueryItem(name: "format", value: abruf)]
        return k.url
    }
}

extension Sitzung {
    /// Nach dem Oeffnen einer Fassung vom Server: Untertiteldateien als Spuren aufnehmen (vor den Bildspuren, damit sie
    /// ihre Nummern ab 10001 behalten, und vor der Wahl nach Sprache).
    func untertitelDateienVomServer(datei: String, liste: [UntertitelSpur]?, angebot: [Angebot.Untertitel]?, url: URL,
                                    kopf: [String: String], netz: URLSession?, engine: PlaybackEngine) {
        let wahl = UntertitelDateienVomServer.auswahl(liste: liste, angebot: angebot)
        guard !wahl.isEmpty, !Task.isCancelled else { return }
        let spuren: [PlaybackEngine.ServerTextTrack] = wahl.compactMap { e in
            guard let u = UntertitelDateienVomServer.adresse(stream: url, datei: datei, spur: e.spur, abruf: e.abruf) else { return nil }
            return .init(spur: e.spur, format: e.format, language: e.sprache, forced: e.erzwungen, sdh: e.sdh,
                         isDefault: e.standard, datei: e.datei, url: u, recognized: e.erkannt)
        }
        let n = engine.addServerTextSubtitles(spuren, headers: kopf, session: netz)
        Startargumente.log("UNTERTITELDATEIEN \(datei): " + zip(wahl, n).map { e, n in
            "#\(n) \(e.format) \(e.sprache)\(e.erzwungen ? " erzwungen" : "")\(e.sdh ? " SDH" : "")\(e.erkannt ? " erkannt" : "") \(e.abruf) \(e.datei ?? "")"
        }.joined(separator: ", "))
    }
}
