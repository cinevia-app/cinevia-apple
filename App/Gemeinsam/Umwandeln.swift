import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// DVDs auf Geraeten ohne MPEG-2 (Apple TV, iPhone, iPad): Der Server rechnet den DVD-Titel einmal nach H.264
// (Auftrag `video_umwandeln`, docs/umwandler.md 9 im Server-Repo) und legt das Ergebnis als Fassung "umgewandelt"
// neben das Abbild. Die App nimmt diese Fassung dort vor dem Original; auf dem Mac (VideoToolbox kann MPEG-2) auch,
// wenn das Original im Zeilensprung ist (die Umwandlung ist progressiv), sonst bleibt dort das Original vorn. Fehlt sie, zeigt die Detailseite eine Karte mit dem Knopf "Umwandeln lassen" (Recht `pflegen`),
// danach Platz in der Warteschlange, Nachtfenster, Fortschritt und Restzeit, und spielt, sobald die Fassung da ist.
// Auftragsliste der App (Einstellungen > Auftraege) und die Werkzeuge auftraege_lesen, auftrag_anlegen,
// auftrag_abbrechen lesen dasselbe Lager.

/// Fassungen einer DVD: Original (Abbild mit MPEG-2) und Umwandlung (H.264 vom Umwandler).
enum DVDFassung {
    /// Spielt dieses Geraet MPEG-2 (nur der Mac, Spike 3)
    static var kannMPEG2: Bool { AppFassade.faehigkeiten.video.contains(.mpeg2) }

    /// DVD-Abbild mit MPEG-2, das der Server umwandeln kann (nur `iso`/`img`, keine Blu-ray-Playlist)
    static func istDVDOriginal(_ d: Datei) -> Bool {
        guard d.rolle == .original, d.herkunft != .umwandler, d.technik.video?.codec == .mpeg2 else { return false }
        guard [Container.iso, .img].contains(d.technik.container) || [DateiArt.iso, .img].contains(d.art) else { return false }
        return d.technik.playlist?.name.lowercased().hasSuffix(".mpls") != true
    }

    /// Fassung "umgewandelt": vom Umwandler, H.264 (oder HEVC), abgeleitet von einem DVD-Original des Titels. Eine Probe
    /// (`parameter.nur_sekunden`) zaehlt nicht: sie ist deutlich kuerzer als das Original.
    static func istUmgewandelt(_ d: Datei, in alle: [Datei]) -> Bool {
        guard d.herkunft == .umwandler || d.rolle == .umwandlung, let v = d.technik.video?.codec, v == .h264 || v == .hevc,
              let o = d.abgeleitetVon, let original = alle.first(where: { $0.id == o }), istDVDOriginal(original) else { return false }
        if let a = d.technik.dauer, let b = original.technik.dauer, b > 60, a < b * 0.9 { return false }
        return true
    }

    /// DVD-Original, das auf diesem Geraet erst umgewandelt werden muss (kein MPEG-2, keine volle Umwandlung da)
    static func mussUmwandeln(_ alle: [Datei], kannMPEG2: Bool = DVDFassung.kannMPEG2) -> Datei? {
        guard !kannMPEG2 else { return nil }
        return alle.first { d in istDVDOriginal(d) && !alle.contains { $0.abgeleitetVon == d.id && istUmgewandelt($0, in: alle) } }
    }

    /// Das Original dieser Umwandlung ist MPEG-2 im Zeilensprung (oder der Katalog sagt es nicht; DVDs sind fast immer
    /// so kodiert). Dann steht die progressive Umwandlung auch am Mac vorn (`Fassungswahl`, docs/offen.md 0s (1)).
    static func originalImZeilensprung(_ d: Datei, in alle: [Datei]) -> Bool {
        guard let o = d.abgeleitetVon, let v = alle.first(where: { $0.id == o })?.technik.video else { return false }
        return v.codec == .mpeg2 && v.zeilensprung != false
    }

    /// Reihenfolge fuer die Detailseite: die Umwandlung vor ihrem Original ohne MPEG-2 und am Mac bei einem Original im
    /// Zeilensprung, sonst unveraendert
    static func reihenfolge(_ alle: [Datei], kannMPEG2: Bool = DVDFassung.kannMPEG2) -> [Datei] {
        let vorn = alle.filter { istUmgewandelt($0, in: alle) && (!kannMPEG2 || originalImZeilensprung($0, in: alle)) }
        guard !vorn.isEmpty else { return alle }
        return vorn + alle.filter { a in !vorn.contains { $0.id == a.id } }
    }
}

/// Texte fuer Auftraege (Karte, Auftragsliste, ansicht_lesen, auftraege_lesen)
enum AuftragText {
    static func art(_ a: AuftragArt) -> String {
        switch a {
        case .videoUmwandeln: String(localized: "DVD umwandeln", comment: "Auftragsart video_umwandeln")
        case .tonUmwandeln: String(localized: "Ton umwandeln", comment: "Auftragsart ton_umwandeln")
        case .glaetten: String(localized: "Bewegung glätten", comment: "Auftragsart glaetten")
        case .umwandlung: String(localized: "Umwandlung", comment: "Auftragsart umwandlung")
        case .scan: String(localized: "Quelle einlesen", comment: "Auftragsart scan")
        case .import: String(localized: "Import", comment: "Auftragsart import")
        case .anreicherung: String(localized: "Metadaten holen", comment: "Auftragsart anreicherung")
        case .pruefsumme: String(localized: "Prüfsumme", comment: "Auftragsart pruefsumme")
        case .untertitelErkennen: String(localized: "Untertitel erkennen", comment: "Auftragsart untertitel_erkennen")
        default: a.rawValue
        }
    }

    static func status(_ s: AuftragStatus) -> String {
        switch s {
        case .wartet: String(localized: "Wartet", comment: "Auftragsstatus")
        case .laeuft: String(localized: "Läuft", comment: "Auftragsstatus")
        case .fertig: String(localized: "Fertig", comment: "Auftragsstatus")
        case .fehler: String(localized: "Fehler", comment: "Auftragsstatus")
        case .abgebrochen: String(localized: "Abgebrochen", comment: "Auftragsstatus")
        default: s.rawValue
        }
    }

    /// Meldung des Servers in der Sprache der App; die des Umwandlers (ohne Code) wie geliefert
    static func meldung(_ a: Auftrag) -> String? {
        guard let m = a.meldung, !m.isEmpty else { return nil }
        return ServerMeldung.text(a.meldungCode, a.meldungWerte, sonst: m)
    }

    /// Meldung, die mehr sagt als Status und Stand (nicht "Fertig" unter Fertig, nicht das Nachtfenster zweimal)
    static func zusatz(_ a: Auftrag) -> String? {
        guard let m = meldung(a), a.status != .fehler, a.meldungCode != nachtfenster else { return nil }
        let leer: Set<String> = [status(a.status), a.status.rawValue, "Fertig", "Abgebrochen", "Abgebrochen."]
        return leer.contains(m) ? nil : m
    }

    /// Nach Fehler oder Abbruch laesst sich ein Auftrag wiederholen (`POST /auftraege/{id}/wiederholen`, Recht `pflegen`)
    static func wiederholbar(_ a: Auftrag) -> Bool { a.status == .fehler || a.status == .abgebrochen }

    /// Einzelheiten zu `ergebnis_unstimmig` (Selbstpruefung des Umwandlers, `meldung_werte.einzelheiten`): je Befund eine
    /// Zeile "Fuge 3 · Ton 1 · bei 12:34 · Lücke 0,12 s (erwartet 0)". Ohne Einzelheiten die Befunde als Text.
    static func einzelheiten(_ a: Auftrag, hoechstens: Int = 8) -> [String] {
        guard a.meldungCode == "ergebnis_unstimmig", let w = a.meldungWerte else { return [] }
        let liste = w["einzelheiten"]?.liste ?? []
        var zeilen = liste.prefix(hoechstens).map(einzelheit)
        if zeilen.isEmpty { zeilen = (w["befunde"]?.liste ?? []).compactMap(\.text).prefix(hoechstens).map { $0 } }
        let gesamt = max(liste.count, w["anzahl"]?.ganz ?? 0)
        if gesamt > zeilen.count, !zeilen.isEmpty { zeilen.append(String(localized: "und \(gesamt - zeilen.count) weitere")) }
        return zeilen
    }

    static func einzelheit(_ e: JSONWert) -> String {
        var teile: [String] = []
        if let f = e["fuge"]?.ganz { teile.append(String(localized: "Fuge \(f)")) }
        if let s = e["spur"]?.text { teile.append(spur(s)) }
        let zahl: (JSONWert?) -> Double? = { v in v?.zahl ?? v?.ganz.map(Double.init) }
        if let z = zahl(e["zeit"]) { teile.append(String(localized: "bei \(Zeit.text(z))")) }
        let art = e["art"]?.text
        var was = befundArt(art) ?? e["text"]?.text ?? "?"
        let w = zahl(e["wert"]), soll = zahl(e["erwartet"])
        let kurz: (Double) -> String = { $0.formatted(.number.precision(.fractionLength(0...2))) }
        switch art {
        case "dauer":
            if let w, let soll { was = String(localized: "Dauer \(Zeit.text(w)) statt \(Zeit.text(soll))") }
        case "bilder":
            if let w, let soll { was = String(localized: "\(Int(w)) Bilder statt \(Int(soll))") }
        case "luecke", "zu_dicht":
            if let w { was += " " + String(localized: "\(kurz(w)) s") }
        default:
            if let w { was += " " + kurz(w) }
            if let soll { was += " " + String(localized: "(erwartet \(kurz(soll)))") }
        }
        teile.append(was)
        return teile.joined(separator: " · ")
    }

    /// Art eines Befunds der Selbstpruefung (openapi `meldung_werte`)
    static func befundArt(_ art: String?) -> String? {
        switch art {
        case "dauer": String(localized: "Dauer weicht ab", comment: "Befund der Selbstprüfung")
        case "bilder": String(localized: "Bildzahl weicht ab", comment: "Befund der Selbstprüfung")
        case "luecke": String(localized: "Lücke", comment: "Befund der Selbstprüfung")
        case "zu_dicht": String(localized: "Zeitstempel zu dicht", comment: "Befund der Selbstprüfung")
        case "doppelt": String(localized: "Doppelter Zeitstempel", comment: "Befund der Selbstprüfung")
        case "dekodieren": String(localized: "Lässt sich nicht dekodieren", comment: "Befund der Selbstprüfung")
        case "kein_bild": String(localized: "Kein Bild", comment: "Befund der Selbstprüfung")
        default: nil
        }
    }

    /// "Bild", "Ton 1" des Umwandlers in der Sprache der App
    static func spur(_ s: String) -> String {
        if s == "Bild" { return String(localized: "Bild", comment: "Spur eines Befunds") }
        if s.hasPrefix("Ton "), let n = Int(s.dropFirst(4)) { return String(localized: "Ton \(n)", comment: "Spur eines Befunds") }
        return s
    }

    static func platz(_ n: Int) -> String { String(localized: "Platz \(n) in der Warteschlange") }

    static func restzeit(_ s: Int) -> String { String(localized: "noch etwa \(Zeit.dauer(Double(s)))") }

    static func prozent(_ f: Double) -> String { (min(max(f, 0), 1)).formatted(.percent.precision(.fractionLength(0))) }

    static var nachtfenster: String { "wartet_auf_nachtfenster" }

    /// Stand in einer Zeile: "Platz 2 in der Warteschlange", "Wartet auf das Nachtfenster (23:00 bis 06:30)",
    /// "12 %, noch etwa 32 Min.", "Fertig", "Fehler: …"
    static func stand(_ a: Auftrag) -> String {
        switch a.status {
        case .wartet:
            var t = a.platz.map(platz) ?? status(.wartet)
            if a.meldungCode == nachtfenster, let m = meldung(a) { t += " · " + m }
            return t
        case .laeuft:
            var teile = [a.fortschritt.map(prozent) ?? status(.laeuft)]
            if let r = a.restzeit { teile.append(restzeit(r)) }
            return teile.joined(separator: ", ")
        case .fehler:
            // Selbstpruefung mit Einzelheiten: die Befunde stehen darunter je Zeile (die Texte des Umwandlers sind deutsch)
            if a.meldungCode == "ergebnis_unstimmig", let n = a.meldungWerte?["anzahl"]?.ganz, !einzelheiten(a).isEmpty {
                return String(localized: "Fehler: Die Selbstprüfung des Ergebnisses fand \(n) Befunde")
            }
            return meldung(a).map { String(localized: "Fehler: \($0)") } ?? status(.fehler)
        default:
            return status(a.status)
        }
    }
}

/// Auftraege des Servers (GET /auftraege), fuer die Karte und die Auftragsliste. Fragt nach, solange jemand zusieht:
/// alle 5 s, wenn ein Auftrag wartet oder laeuft, sonst alle 30 s.
@Observable @MainActor
final class AuftragsLager {
    enum Stand: String { case unbekannt, da, nicht_unterstuetzt, kein_zugriff, fehler }
    private(set) var liste: [Auftrag] = []
    private(set) var stand: Stand = .unbekannt
    private(set) var meldung: String?
    private(set) var geladen = 0
    /// Titelnamen fuer die Liste (GET /titel/{id}, einmal je Titel)
    private(set) var namen: [String: String] = [:]
    /// Auftraege, die dieses Geraet angelegt hat (nur die darf es abbrechen)
    private(set) var eigene: [String]
    /// Titel, die nach dem Umwandeln gleich spielen sollen (Karte gedrueckt oder Abspielversuch)
    var spielenNachUmwandeln: Set<String> = []
    /// Fertige Umwandlungen, deren Fassung der Server nach dem Neuladen nicht liefert (etwa geloescht, um neu
    /// umzuwandeln). Sie zaehlen fuer die Karte nicht mehr, damit "Umwandeln lassen" wieder geht.
    private(set) var ohneErgebnis: Set<String> = []
    @ObservationIgnored private var beobachter = 0
    /// DVDs ohne Umwandlung und ohne offenen Auftrag (`GET /titel?umwandlung=moeglich`, Server-Sitzung 17); nur auf
    /// Geraeten ohne MPEG-2 geladen. `umzuwandelnAnzahl` aus `gesamt` (sonst die geladenen), nil = unbekannt.
    private(set) var umzuwandeln: [TitelKurz] = []
    private(set) var umzuwandelnAnzahl: Int?
    /// Ergebnis bzw. Fehler des letzten Stapels je Staffel ("<serie>/<staffel>"), fuer Serienansicht und ansicht_lesen
    var stapelText: [String: String] = [:]
    /// Staffel, deren Stapel gerade angelegt wird
    var stapelLaeuft: String?
    static let umzuwandelnSeite = 100
    static let schluesselEigene = "app.eigene_auftraege"

    init() {
        eigene = []
    }

    /// Eigene Auftraege je Server (`app.eigene_auftraege.<server_id>`; Auftrags-IDs kollidieren zwischen Servern)
    @ObservationIgnored private var eigeneFuer: String?
    private var eigeneSchluessel: String { Self.schluesselEigene + "." + (eigeneFuer ?? ServerSchluessel.aktiv ?? "") }

    /// Beim Laden: eigene Auftraege des eingetragenen Servers holen (nach einem Wechsel andere)
    private func ladeEigene(_ server: ServerVerbindung) {
        let k = server.schluessel
        guard k != eigeneFuer else { return }
        eigeneFuer = k
        eigene = k.flatMap { UserDefaults.standard.stringArray(forKey: Self.schluesselEigene + "." + $0) } ?? []
    }

    var offen: Bool { liste.contains { $0.status == .wartet || $0.status == .laeuft } }

    func istEigen(_ a: Auftrag) -> Bool { eigene.contains(a.id) }

    /// Juengster `video_umwandeln` fuer den Titel (ohne Proben und ohne fertige ohne Ergebnis): offene vor beendeten
    func umwandlung(titel: String) -> Auftrag? {
        let passend = liste.filter { $0.art == .videoUmwandeln && $0.titelId == titel && $0.parameter?["nur_sekunden"] == nil
            && !($0.status == .fertig && ohneErgebnis.contains($0.id)) }
        return passend.first { $0.status == .wartet || $0.status == .laeuft } ?? passend.first
    }

    /// Fertige Umwandlung des Titels, deren Fassung fehlt (fuer den Hinweis auf der Karte)
    func ohneErgebnis(titel: String) -> Auftrag? {
        liste.first { $0.art == .videoUmwandeln && $0.titelId == titel && ohneErgebnis.contains($0.id) }
    }

    func ergebnisFehlt(_ a: Auftrag) { ohneErgebnis.insert(a.id) }

    /// Auftraege, die dieses Geraet ueber einen Stapel oder "alle DVDs" angelegt hat (abbrechen in der Liste)
    func merkeEigene(_ ids: [String]) {
        let neu = ids.filter { !eigene.contains($0) }
        guard !neu.isEmpty else { return }
        eigene = Array((neu + eigene).prefix(1000))
        UserDefaults.standard.set(eigene, forKey: eigeneSchluessel)
    }

    func lade(_ server: ServerVerbindung) async {
        ladeEigene(server)
        guard server.gekoppelt, let c = server.client else { return }
        do {
            let l = try await c.json(Liste<Auftrag>.self, "GET", "/auftraege", abfrage: [URLQueryItem(name: "limit", value: "100")])
            // Vorschaubild fertig geworden: die Kachel des Titels holt ihr Bild neu (Poster-Rueckfall, Server-Sitzung 22)
            let vorher = Dictionary(liste.map { ($0.id, $0.status) }) { a, _ in a }
            for a in l.eintraege where a.art == .vorschaubild && a.status == .fertig && vorher[a.id].map({ $0 != .fertig }) ?? (geladen > 0) {
                if let t = a.titelId { PosterLager.aktuell?.erneuern(t) }
            }
            liste = l.eintraege
            stand = .da
            meldung = nil
        } catch let f as SteuerFehler where f.status == 404 {
            stand = .nicht_unterstuetzt
            meldung = nil
        } catch let f as SteuerFehler where f.status == 403 {
            stand = .kein_zugriff
            meldung = Fehlertext.anzeige(f)
        } catch {
            stand = .fehler
            meldung = Fehlertext.anzeige(error)
        }
        geladen += 1
        await ladeNamen(server)
    }

    private func ladeNamen(_ server: ServerVerbindung) async {
        for id in Set(liste.compactMap(\.titelId)) where namen[id] == nil {
            namen[id] = (try? await server.titel(id)).map(TitelAnsicht.ueberschrift) ?? id
        }
    }

    /// Fragt nach, bis die Aufgabe endet (Karte oder Liste verschwindet); mehrere Beobachter teilen sich eine Schleife
    func beobachte(_ server: ServerVerbindung, nachJedem: (() async -> Void)? = nil) async {
        beobachter += 1
        defer { beobachter -= 1 }
        while !Task.isCancelled {
            await lade(server)
            await nachJedem?()
            try? await Task.sleep(for: .seconds(offen ? 5 : 30))
        }
    }

    /// POST /auftraege (Recht `pflegen`). Nie mit `nur_sekunden`: das waere nur eine Probe.
    @discardableResult
    func anlegen(_ anlage: AuftragAnlage, server: ServerVerbindung) async throws -> Auftrag {
        guard server.gekoppelt, let c = server.client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        var anlage = anlage
        anlage.parameter?["nur_sekunden"] = nil
        if anlage.parameter?.isEmpty == true { anlage.parameter = nil }
        do {
            let a = try await c.json(Auftrag.self, "POST", "/auftraege", koerper: anlage)
            if !eigene.contains(a.id) {
                eigene = Array(([a.id] + eigene).prefix(200))
                UserDefaults.standard.set(eigene, forKey: eigeneSchluessel)
            }
            liste.removeAll { $0.id == a.id }
            liste.insert(a, at: 0)
            print("AUFTRAG angelegt \(a.id) \(a.art.rawValue) \(a.titelId ?? "-") \(a.dateiId ?? "-") \(a.status.rawValue)")
            return a
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "pflegen")
            throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht pflegen (\(f.meldung)).", status: 403, serverMeldung: f.serverMeldung,
                               anzeige: String(localized: "Umwandeln braucht das Recht pflegen."))
        }
    }

    /// GET /titel?umwandlung=moeglich: eine Seite fuer die Liste, die Anzahl aus `gesamt`. Server ohne den Filter
    /// liefern Eintraege ohne `umwandlung`; die fallen hier heraus (dann bleibt die Liste leer statt falsch).
    func ladeUmzuwandeln(_ server: ServerVerbindung, kannMPEG2: Bool = DVDFassung.kannMPEG2) async {
        guard !kannMPEG2, server.gekoppelt, let c = server.client else {
            umzuwandeln = []
            umzuwandelnAnzahl = nil
            return
        }
        do {
            let e = try await c.json(Suchergebnis.self, "GET", "/titel", abfrage: [
                URLQueryItem(name: "umwandlung", value: Umwandlungsstand.moeglich.rawValue),
                URLQueryItem(name: "limit", value: String(Self.umzuwandelnSeite)), ServerVerbindung.sprachParameter])
            let passend = e.eintraege.filter { $0.umwandlung == .moeglich }
            umzuwandeln = passend
            umzuwandelnAnzahl = passend.count < e.eintraege.count ? passend.count : (e.gesamt ?? passend.count)
        } catch {
            umzuwandeln = []
            umzuwandelnAnzahl = nil
        }
    }

    /// POST /auftraege/stapel (Recht `pflegen`, Server-Sitzung 16): ein Auftrag `video_umwandeln` je Folge einer Staffel
    /// oder je Titel. Neu angelegte Auftraege zaehlen als eigene (abbrechen in der Liste); schon offene nicht.
    @discardableResult
    func stapel(_ s: AuftragsStapel, server: ServerVerbindung) async throws -> StapelErgebnis {
        guard server.gekoppelt, let c = server.client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        var s = s
        s.parameter?["nur_sekunden"] = nil
        if s.parameter?.isEmpty == true { s.parameter = nil }
        let bekannt = Set(liste.map(\.id))
        do {
            let e = try await c.json(StapelErgebnis.self, "POST", "/auftraege/stapel", koerper: s)
            let neue = e.eintraege.filter { !bekannt.contains($0.id) }.suffix(max(e.neu, 0))
            if !neue.isEmpty {
                eigene = Array((neue.map(\.id).filter { !eigene.contains($0) } + eigene).prefix(500))
                UserDefaults.standard.set(eigene, forKey: eigeneSchluessel)
            }
            for a in e.eintraege.reversed() {
                liste.removeAll { $0.id == a.id }
                liste.insert(a, at: 0)
            }
            print("AUFTRAG stapel \(s.serieId ?? "-") \(s.staffel.map(String.init) ?? "-") \(s.titelIds?.count ?? 0): neu \(e.neu), "
                  + "\(e.eintraege.count) Eintraege, \(e.abgelehnt.count) abgelehnt")
            return e
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "pflegen")
            throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht pflegen (\(f.meldung)).", status: 403, serverMeldung: f.serverMeldung,
                               anzeige: String(localized: "Umwandeln braucht das Recht pflegen."))
        }
    }

    /// "3 Aufträge angelegt, 2 liefen schon, 1 nicht möglich"
    static func stapelText(_ e: StapelErgebnis) -> String {
        var t = [String(localized: "\(e.neu) Aufträge angelegt")]
        let schon = e.eintraege.count - e.neu
        if schon > 0 { t.append(String(localized: "\(schon) liefen schon")) }
        if !e.abgelehnt.isEmpty { t.append(String(localized: "\(e.abgelehnt.count) nicht möglich")) }
        return t.joined(separator: ", ")
    }

    /// Fuer auftraege_anlegen
    func struktur(_ e: StapelErgebnis) -> JSONWert {
        ["neu": .ganz(e.neu), "text": .text(Self.stapelText(e)), "eintraege": .liste(e.eintraege.map(struktur)),
         "abgelehnt": .liste(e.abgelehnt.map { a in
             var o: [String: JSONWert] = ["titel_id": .text(a.titelId), "grund": .text(a.grund)]
             if let c = a.grundCode { o["grund_code"] = .text(c) }
             return .objekt(o)
         })]
    }

    /// DELETE /auftraege/{id}: nur eigene, nur wartende oder laufende
    func abbrechen(_ id: String, server: ServerVerbindung) async throws {
        guard server.gekoppelt, let c = server.client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        guard eigene.contains(id) else {
            throw SteuerFehler("nicht_eigen", "\(id) hat nicht dieses Geraet angelegt; abbrechen nur eigene Auftraege.", status: 403)
        }
        if let a = liste.first(where: { $0.id == id }), a.status != .wartet, a.status != .laeuft {
            throw SteuerFehler("schon_beendet", "\(id) ist schon \(a.status.rawValue).", status: 409)
        }
        do {
            _ = try await c.sende("DELETE", "/auftraege/\(ServerVerbindung.pfadteil(id))")
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "pflegen")
            throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht pflegen (\(f.meldung)).", status: 403)
        }
        print("AUFTRAG abgebrochen \(id)")
        await lade(server)
    }

    /// POST /auftraege/{id}/wiederholen (Recht `pflegen`, Server-Sitzung 14): nach Fehler oder Abbruch neu anlegen; der
    /// neue zaehlt als eigener (abbrechen). Ist schon ein gleicher offen, kommt der zurueck (200).
    @discardableResult
    func wiederholen(_ id: String, server: ServerVerbindung) async throws -> Auftrag {
        guard server.gekoppelt, let c = server.client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        if let a = liste.first(where: { $0.id == id }), !AuftragText.wiederholbar(a) {
            throw SteuerFehler("auftrag_nicht_wiederholbar", "\(id) ist \(a.status.rawValue); wiederholen geht nur nach fehler oder abgebrochen.",
                               status: 409, anzeige: String(localized: "Nur fehlgeschlagene oder abgebrochene Aufträge lassen sich wiederholen."))
        }
        let neu: Auftrag
        do {
            neu = try await c.json(Auftrag.self, "POST", "/auftraege/\(ServerVerbindung.pfadteil(id))/wiederholen")
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "pflegen")
            throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht pflegen (\(f.meldung)).", status: 403, serverMeldung: f.serverMeldung,
                               anzeige: String(localized: "Wiederholen braucht das Recht pflegen."))
        } catch let f as SteuerFehler where f.status == 404 && f.serverMeldung?.code == "pfad_unbekannt" {
            throw SteuerFehler("nicht_unterstuetzt", "Der Server kennt POST /auftraege/{id}/wiederholen nicht.", status: 404)
        }
        if !eigene.contains(neu.id) {
            eigene = Array(([neu.id] + eigene).prefix(1000))
            UserDefaults.standard.set(eigene, forKey: eigeneSchluessel)
        }
        print("AUFTRAG wiederholt \(id) -> \(neu.id) \(neu.status.rawValue)")
        await lade(server)
        return neu
    }

    /// Fuer auftraege_lesen und ansicht_lesen
    func struktur(_ a: Auftrag) -> JSONWert {
        var o: [String: JSONWert] = ["auftrag_id": .text(a.id), "art": .text(a.art.rawValue), "art_text": .text(AuftragText.art(a.art)),
                                     "status": .text(a.status.rawValue), "stand": .text(AuftragText.stand(a)), "eigen": .bool(istEigen(a))]
        if let t = a.titelId { o["titel_id"] = .text(t); o["titel"] = .text(namen[t] ?? t) }
        if let d = a.dateiId { o["datei_id"] = .text(d) }
        if let f = a.fortschritt { o["fortschritt"] = .zahl(f) }
        if let p = a.platz { o["platz"] = .ganz(p) }
        if let r = a.restzeit { o["restzeit"] = .ganz(r) }
        if let m = AuftragText.meldung(a) { o["meldung"] = .text(m) }
        if let c = a.meldungCode { o["meldung_code"] = .text(c) }
        let einz = AuftragText.einzelheiten(a, hoechstens: 50)
        if !einz.isEmpty { o["einzelheiten"] = .liste(einz.map { .text($0) }) }
        o["wiederholbar"] = .bool(AuftragText.wiederholbar(a))
        if let e = a.ergebnisDateiId { o["ergebnis_datei_id"] = .text(e) }
        if a.parameter?["nur_sekunden"] != nil { o["probe"] = .bool(true) }
        // untertitel_erkennen: welche Bildspur, in welcher Sprache
        if a.art == .untertitelErkennen {
            if let n = Texterkennung.spur(a) { o["spur"] = .ganz(n) }
            if let sp = a.parameter?["sprache"]?.text { o["sprache"] = .text(sp) }
        }
        return .objekt(o)
    }
}

/// Karte in der Detailseite: "Diese DVD muss fuer dieses Geraet einmal umgewandelt werden". Ohne Auftrag der Knopf
/// (mit `pflegen`) bzw. der Hinweis an den Verwalter; mit Auftrag Platz, Nachtfenster, Fortschritt und Restzeit. Ist
/// der Auftrag fertig, laedt sie den Titel neu und spielt die neue Fassung, wenn das gewuenscht war.
struct UmwandelnKarte: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(Sitzung.self) private var sitzung
    let stand: TitelStand
    let dvd: Datei
    let fokus: FocusState<String?>.Binding
    let spielen: (Datei) -> Void
    @State private var arbeitet = false
    @State private var fehler: String?

    var body: some View {
        let lager = oberflaeche.auftraege
        let a = lager.umwandlung(titel: stand.id)
        let offen = a.map { $0.status == .wartet || $0.status == .laeuft } ?? false
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Diese DVD muss für dieses Gerät einmal umgewandelt werden")
                    .font(.headline)
                Text("Das Gerät kann MPEG-2 nicht abspielen. Der Server rechnet den Film einmal nach H.264, danach spielt er hier.")
                    .font(.callout).foregroundStyle(.nebentext)
            }
            .accessibilityElement(children: .combine)
            .kennung("umwandeln")
            if let a, a.status != .abgebrochen {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: Self.symbol(a.status)).accessibilityHidden(true)
                    Text(AuftragText.stand(a))
                }
                .foregroundStyle(a.status == .fehler ? Color.fehler : Color.primary)
                .accessibilityElement(children: .combine)
                .kennung("umwandeln_stand")
                if a.status == .laeuft, let f = a.fortschritt {
                    ProgressView(value: min(max(f, 0), 1))
                        .accessibilityLabel(Text("Fortschritt der Umwandlung"))
                        .accessibilityValue(Text(AuftragText.prozent(f)))
                        .kennung("umwandeln_fortschritt")
                }
                if a.status == .wartet, let m = AuftragText.zusatz(a) {
                    Text(m).font(.caption).foregroundStyle(.nebentext).kennung("umwandeln_meldung")
                }
                if offen, lager.spielenNachUmwandeln.contains(stand.id) {
                    Text("Spielt von selbst, sobald die Fassung fertig ist.").font(.caption).foregroundStyle(.nebentext)
                        .kennung("umwandeln_spielt_danach")
                }
            }
            if a == nil, let alt = lager.ohneErgebnis(titel: stand.id) {
                Text("Die Umwandlung \(alt.id) ist fertig, aber ihre Fassung fehlt am Server. Bitte erneut umwandeln.")
                    .font(.caption).foregroundStyle(.nebentext).kennung("umwandeln_ergebnis_fehlt")
            }
            if !offen && a?.status != .fertig {
                switch server.darfPflegen {
                case true?:
                    // Beschriftung darf umbrechen (Audit: bei grosser Schrift abgeschnitten)
                    Button { anlegen() } label: {
                        Text(a?.status == .fehler ? String(localized: "Erneut versuchen") : String(localized: "Umwandeln lassen"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                        .disabled(arbeitet)
                        .steuerbar("umwandeln_anlegen", fokus: fokus)
                case false?:
                    Text("Umwandeln braucht das Recht pflegen. Bitte den Verwalter des Servers, die Umwandlung anzustoßen.")
                        .font(.callout).foregroundStyle(.nebentext).kennung("umwandeln_hinweis")
                case nil:
                    Text("Rechte werden geprüft …").font(.caption).foregroundStyle(.nebentext)
                }
            }
            if let fehler { Text(fehler).font(.caption).foregroundStyle(Color.fehler).kennung("umwandeln_fehler") }
        }
        .task(id: stand.id) {
            await lager.beobachte(server) { await nachLaden() }
        }
    }

    static func symbol(_ s: AuftragStatus) -> String {
        switch s {
        case .wartet: "hourglass"
        case .laeuft: "gearshape.2"
        case .fertig: "checkmark.circle"
        case .fehler: "exclamationmark.triangle"
        default: "xmark.circle"
        }
    }

    private func anlegen() {
        arbeitet = true
        Task {
            defer { arbeitet = false }
            do {
                try await Umwandeln.anlegen(titel: stand.id, datei: dvd.id, lager: oberflaeche.auftraege, server: server)
                fehler = nil
            } catch {
                fehler = Fehlertext.anzeige(error)
            }
        }
    }

    /// Nach jeder Abfrage: ist der Auftrag fertig, den Titel neu holen; ist die Fassung da und war Spielen gewuenscht
    /// (und laeuft nichts anderes), sie abspielen
    private func nachLaden() async {
        guard let a = oberflaeche.auftraege.umwandlung(titel: stand.id), a.status == .fertig else { return }
        await stand.neuLaden(server)
        let alle = stand.titel?.fassungen ?? []
        guard DVDFassung.mussUmwandeln(alle) == nil, let neu = alle.first(where: { DVDFassung.istUmgewandelt($0, in: alle) }) else {
            // Fertig, aber keine Fassung (am Pi: dat-995 geloescht, auf-2 blieb fertig): wieder anlegen lassen
            print("AUFTRAG fertig \(stand.id): \(a.id) ohne Fassung (\(a.ergebnisDateiId ?? "-"))")
            oberflaeche.auftraege.ergebnisFehlt(a)
            return
        }
        print("AUFTRAG fertig \(stand.id): Fassung \(neu.id) da")
        if oberflaeche.auftraege.spielenNachUmwandeln.remove(stand.id) != nil, !sitzung.spielt { spielen(neu) }
    }
}

@MainActor
enum Umwandeln {
    /// Auftrag fuer die DVD anlegen (Karte, ansicht_navigieren aktivieren umwandeln_anlegen, auftrag_anlegen); danach
    /// spielt die Karte die neue Fassung, sobald sie da ist
    @discardableResult
    static func anlegen(titel: String, datei: String?, lager: AuftragsLager, server: ServerVerbindung) async throws -> Auftrag {
        let a = try await lager.anlegen(AuftragAnlage(art: .videoUmwandeln, titelId: datei == nil ? titel : nil, dateiId: datei),
                                        server: server)
        lager.spielenNachUmwandeln.insert(titel)
        return a
    }
}
