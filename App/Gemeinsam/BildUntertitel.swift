import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

/// Bilduntertitel vom Server (`format=bilder`, Erweiterung `untertitel_bilder`): Spuren, die die Engine nicht selbst
/// dekodiert, kommen als Zeitplan mit PNG-Bildern und erscheinen in der Untertitel-Liste wie die eigenen.
///
/// Wann der Server einspringt:
/// - **gleiche Datei**: die Engine kennt die Spur nicht (DVD-/Blu-ray-Abbild und M2TS, wenn der Server sie anbietet)
///   oder kann sie nicht dekodieren (MKV mit zlib-gepackter VobSub-/PGS-Spur: die Engine-Spur gleicher Nummer wird ersetzt).
///   Zeigt die Engine schon eine eigene Bildspur gleicher Sprache und Art, bleibt es bei ihr (Nummern von DVD und TS
///   zaehlen Server und Engine verschieden).
/// - **umgewandelte DVD** ohne eigene Untertitel: die Spuren des Originals (`abgeleitet_von`), sofern er sie anbietet.
///
/// Pi-schonend: beim Oeffnen eine Anfrage (`GET /dateien/{id}/untertitel`, aus dem Katalog), bei einer umgewandelten
/// Fassung ohne Untertitel hoechstens zwei mehr; Zeitplan und Bilder erst, wenn die Spur gewaehlt ist (Engine).
enum BildUntertitelVomServer {
    struct Wahl: Equatable {
        var spur: UntertitelSpur
        /// Datei, deren Spur es ist (bei der umgewandelten DVD das Original)
        var datei: String
        /// Eigene, nicht dekodierbare Engine-Spur gleicher Nummer
        var ersetzt: UInt64?
    }

    static func istBild(_ f: UntertitelFormat) -> Bool { f == .pgs || f == .vobsub }

    static func formatDerEngine(_ codec: String) -> UntertitelFormat? {
        switch codec {
        case "PGS": .pgs
        case "VobSub": .vobsub
        default: nil
        }
    }

    /// Welche angebotenen Server-Spuren die Engine nicht selbst zeigt. `gleicheDatei`: die Spurnummern des Servers
    /// gelten auch fuer die Engine (MKV), sonst nur der Abgleich ueber Sprache und Art.
    static func auswahl(_ spuren: [UntertitelSpur], datei: String, gleicheDatei: Bool, engine: [TrackSummary]) -> [Wahl] {
        let eigene = engine.filter { $0.kind == "subtitle" && !$0.isServerImages }
        // eigene Bildspuren, die die Engine zeigt; jede deckt hoechstens eine Server-Spur
        var frei = eigene.filter { $0.isPlayable && formatDerEngine($0.codec) != nil }
        var r: [Wahl] = []
        for s in spuren where istBild(s.format) && (s.angeboten ?? []).contains(.bilder) {
            if gleicheDatei, let t = eigene.first(where: { $0.number == UInt64(max(s.spur, 0)) }) {
                if t.isPlayable {
                    frei.removeAll { $0.number == t.number }
                    continue
                }
                r.append(Wahl(spur: s, datei: datei, ersetzt: t.number))
                continue
            }
            if let i = frei.firstIndex(where: { formatDerEngine($0.codec) == s.format && Sprache.gleich($0.language, s.sprache ?? "und") }) {
                frei.remove(at: i)
                continue
            }
            r.append(Wahl(spur: s, datei: datei, ersetzt: nil))
        }
        return r
    }

    /// `…/api/v1/dateien/<datei>/untertitel/<spur>?format=bilder` auf dem Server der Stream-Adresse
    static func zeitplan(stream: URL, datei: String, spur: Int) -> URL? {
        guard var k = URLComponents(url: stream, resolvingAgainstBaseURL: false) else { return nil }
        let teil = datei.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? datei
        guard let r = k.path.range(of: "/api/v1/") else { return nil }
        k.path = String(k.path[..<r.upperBound]) + "dateien/\(teil)/untertitel/\(spur)"
        k.percentEncodedPath = k.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? k.path
        k.queryItems = [URLQueryItem(name: "format", value: "bilder")]
        return k.url
    }

    /// Erzwungene Server-Spur (Bilder oder Untertiteldatei) fuer die automatische Wahl ohne Untertitelsprache (wie
    /// `forcedSubtitle` der Engine): eine als erzwungen gekennzeichnete Spur in der Sprache des Tons, sonst die erste.
    static func erzwungen(_ engine: [TrackSummary], tonSprache: String?) -> UInt64? {
        let f = engine.filter { ($0.isServerImages || $0.isServerFile) && $0.isPlayable && $0.detail.contains("erzwungen") }
        guard f.count > 1 else { return f.first?.number }
        return (f.first { Sprache.gleich($0.language, tonSprache ?? "") } ?? f.first)?.number
    }
}

struct UntertitelListe: Decodable {
    var eintraege: [UntertitelSpur]
}

extension ServerVerbindung {
    /// `GET /dateien/{id}/untertitel`; nil bei Fehler (alter Server, keine Rechte): dann eben ohne Server-Bilder
    func untertitelSpuren(datei: String) async -> [UntertitelSpur]? {
        guard gekoppelt, let c = client else { return nil }
        do {
            // 503 datei_in_bewegung: nach der Zeit des Servers erneut (Bewegung.swift)
            let pfad = "/dateien/\(Self.pfadteil(datei))/untertitel"
            return try await Self.mitBewegung(weg: "untertitel", datei: datei) {
                try await c.json(UntertitelListe.self, "GET", pfad).eintraege
            }
        } catch {
            Startargumente.log("BILDUNTERTITEL \(datei) Liste: \(error)")
            return nil
        }
    }
}

extension Sitzung {
    /// Nach dem Oeffnen einer Fassung vom Server: Bildspuren, die die Engine nicht selbst zeigt, als Server-Bilder
    /// aufnehmen (vor der Wahl nach Sprache, damit sie dort mitzaehlen).
    func bildUntertitelVomServer(datei: String, server: ServerVerbindung, url: URL, kopf: [String: String], netz: URLSession?,
                                 engine: PlaybackEngine, vorab: Task<[UntertitelSpur]?, Never>? = nil,
                                 angebot: [Angebot.Untertitel]? = nil) async {
        var wahl: [BildUntertitelVomServer.Wahl] = []
        let gelesen = if let vorab { await vorab.value } else { await server.untertitelSpuren(datei: datei) }
        // Untertiteldateien neben dem Film (Spuren ab 10001) zuerst: sie behalten die Nummern des Servers
        untertitelDateienVomServer(datei: datei, liste: gelesen, angebot: angebot, url: url, kopf: kopf, netz: netz, engine: engine)
        if let spuren = gelesen?.filter({ !UntertitelDateienVomServer.istDatei($0) }) {
            wahl = BildUntertitelVomServer.auswahl(spuren, datei: datei, gleicheDatei: true, engine: engine.tracks)
            // Umgewandelte DVD ohne eigene Untertitel: die des Originals
            if spuren.isEmpty, !engine.tracks.contains(where: { $0.kind == "subtitle" }),
               let d = try? await server.datei(datei), let original = d.abgeleitetVon,
               let o = await server.untertitelSpuren(datei: original) {
                wahl = BildUntertitelVomServer.auswahl(o, datei: original, gleicheDatei: false, engine: engine.tracks)
            }
        }
        guard !wahl.isEmpty, !Task.isCancelled else { return }
        let spuren: [PlaybackEngine.ServerSubtitleTrack] = wahl.compactMap { w in
            guard let z = BildUntertitelVomServer.zeitplan(stream: url, datei: w.datei, spur: w.spur.spur) else { return nil }
            return .init(spur: w.spur.spur, format: w.spur.format.rawValue, language: w.spur.sprache ?? "und",
                         forced: w.spur.erzwungen == true, isDefault: w.spur.standard == true, zeitplan: z, replaces: w.ersetzt)
        }
        let n = engine.addServerSubtitles(spuren, headers: kopf, session: netz)
        Startargumente.log("BILDUNTERTITEL \(datei): " + zip(wahl, n).map { w, n in
            "#\(n) \(w.spur.format.rawValue) \(w.spur.sprache ?? "und") von \(w.datei) Spur \(w.spur.spur)\(w.ersetzt != nil ? " (ersetzt eigene)" : "")"
        }.joined(separator: ", "))
    }
}
