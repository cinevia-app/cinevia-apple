import CineviaEngine
import FilmhortProtokoll
import Foundation

/// Begleitton (Auftrag Engine 54, Server 70): DTS-Spuren gibt es vom Server einmal als E-AC-3-Tondatei neben dem
/// Original (`<Abbild>.p800.eac3.mka`). Die App
///
/// 1. meldet im Aushandeln DTS als nur eingeschraenkt abspielbar (`faehigkeiten.audio_eingeschraenkt: ["dts", "dtshd"]`,
///    additiv; aeltere Server ueberlesen das Feld und liefern wie bisher), damit der Server die Begleitton-Spur vorzieht;
/// 2. nimmt aus dem gewaehlten Angebot die Tonspuren mit einer anderen `datei_id` als der Fassung (`audio[].datei_id`,
///    `audio[].url`, `audio[].spur` = Spur in der Tondatei, optional `audio[].abgeleitet_von`) und gibt sie der Engine
///    (`PlaybackEngine.open(url:begleitton:)`), die Bild aus dem Abbild und Ton aus der Tondatei zusammen spielt.
///
/// Protokoll: docs/begleitton.md (abgestimmt mit der Server-Sitzung ueber die Doku).
enum Begleitton {
    /// Codecs, die die Engine nur eingeschraenkt spielt (eigener DTS-Kern-Decoder, Praediktor geschaetzt)
    static let eingeschraenkt: [AudioCodec] = [.dts, .dtshd]

    /// Anfrage mit `faehigkeiten.audio_eingeschraenkt` (das Feld fehlt in `Faehigkeiten` des Submoduls, deshalb als JSON)
    static func anfrage(_ a: AushandelnAnfrage) -> JSONWert {
        guard let d = try? JSONEncoder().encode(a), var j = try? JSONDecoder().decode(JSONWert.self, from: d),
              case .objekt(var o) = j, case .objekt(var f)? = o["faehigkeiten"] else {
            return (try? JSONDecoder().decode(JSONWert.self, from: JSONEncoder().encode(a))) ?? .null
        }
        f["audio_eingeschraenkt"] = .liste(eingeschraenkt.map { .text($0.rawValue) })
        o["faehigkeiten"] = .objekt(f)
        j = .objekt(o)
        return j
    }

    /// Ist diese Tonspur des Angebots Begleitton (aus einer anderen Datei als die Fassung)?
    static func istBegleitton(_ a: Angebot.Audio, in angebot: Angebot) -> Bool {
        guard let d = a.dateiId, !d.isEmpty else { return false }
        return d != angebot.dateiId
    }

    /// Begleitton-Spuren des Angebots fuer die Engine (Range-Adresse relativ zur Serveradresse aufgeloest). HLS-Angebote
    /// tragen den Begleitton als Renditions; dort gibt es oft keine eigene `url` je Spur, dann faellt sie hier weg.
    static func spuren(_ angebot: Angebot, basis: URL?) -> [BegleittonSpur] {
        (angebot.audio ?? []).compactMap { a in
            guard istBegleitton(a, in: angebot), let u = a.url,
                  let url = URL(string: u, relativeTo: basis)?.absoluteURL, a.spur >= 0 else { return nil }
            return BegleittonSpur(url: url, spur: UInt64(a.spur), dateiID: a.dateiId, sprache: a.sprache, abgeleitetVon: nil)
        }
    }
}
