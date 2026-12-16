import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import ImageIO
import SwiftUI

// Poster der Titel: GET /titel/{id}/bilder/poster?breite=… (der Server haelt sie aus Wikidata/TMDB vor).
// 404 heisst "kein Bild": dann ein Platzhalter mit dem Titel. Die Abfrage geht ueber die Sitzung mit dem festgenagelten
// Schluessel (wie die Wiedergabe); diese Sitzung ist fluechtig (kein URLCache), darum haelt die App selbst zwei Stufen:
// - Platte: die JPEG-Bytes mit ETag unter Caches/Poster/<Server>/, 24 h frisch (Cache-Control max-age des Servers),
//   danach Nachfrage mit If-None-Match (304 = Datei bleibt).
// - Speicher: dekodierte Bilder in Kachelgroesse, mit Obergrenze in Byte; das am laengsten nicht gezeigte faellt
//   zuerst heraus und kommt beim naechsten Erscheinen von der Platte.

/// Welche Bilder ein Lager haelt: Poster (2:3, Kacheln und Detailseite), Hintergrund (16:9, unscharf hinter dem
/// Kopf der Detailseite und am Ende der Wiedergabe; GET /titel/{id}/bilder/hintergrund, Server-Sitzung 7) oder Bild
/// eines Kandidaten der Zuordnung (klein in der Liste; `kandidaten[].bild` der Pruefliste, also
/// GET /titel/{id}/kandidaten/{kandidat}/bild, Server-Sitzung 54). Beim Kandidaten ist die Kennung im Lager dieser Pfad.
/// Logo (Bildart `logo`, Server-Sitzung 73: TMDB-Schriftzug als PNG mit Transparenz) ersetzt auf Start und Detailseite den
/// Titel als Schrift; nur angefragt, wenn `Titel.bilder.logo` es nennt.
enum Bildart: String, Sendable {
    case poster, hintergrund, kandidat, logo
    /// Hintergrund klein fuer die Querformat-Karten (Weiterschauen): dasselbe Bild des Servers, aber in Kartengroesse
    /// dekodiert. In voller Bildschirmbreite kostete jede Karte 8 MB; zehn Karten verdraengten sich im Lager gegenseitig
    /// und wurden beim Rollen neu dekodiert (Apple TV 4K 1. Generation, A10X, 3 GB)
    case karte

    /// Bildart im Pfad des Servers (`/bilder/<pfad>`)
    var pfad: String { self == .karte ? "hintergrund" : rawValue }

    /// Ordner unter Caches
    var ordner: String {
        switch self {
        case .poster: "Poster"
        case .hintergrund: "Hintergrund"
        case .kandidat: "Kandidaten"
        case .logo: "Logo"
        case .karte: "Karte"
        }
    }
    /// Angefragte Breite in Pixel. Der Hintergrund wird stark weichgezeichnet; mehr als ein Viertel der Bildschirmbreite
    /// in Pixeln sieht man nicht, kostet aber Speicher und Leitung.
    var breite: Int {
        switch self {
        case .poster: PosterLager.breite
        case .kandidat:
            // Bild in der Kandidatenzeile: tvOS 80 pt, macOS 44 pt (2x), iOS 48 pt (3x)
            #if os(tvOS)
            160
            #elseif os(macOS)
            96
            #else
            150
            #endif
        case .hintergrund:
            // Neue Oberflaeche (Engine 51): scharf und vollflaechig hinter Start und Detailseite, also in Bildschirmgroesse,
            // nicht groesser. tvOS 1920 (1080p; am 4K-Bildschirm vergroessert, unter den Verlaeufen nicht zu sehen,
            // spart drei Viertel Speicher), Mac 1920 (Fenster bis Vollbild), iPad/iPhone 1600 (Querformat iPad 2x).
            #if os(tvOS)
            1920
            #elseif os(macOS)
            1920
            #else
            1600
            #endif
        case .karte:
            // Karte 330 x 186 pt (tvOS; 2x am 4K-Bildschirm), Mac 240 pt (2x), iPhone/iPad 200 pt (3x)
            #if os(tvOS)
            660
            #elseif os(macOS)
            520
            #else
            600
            #endif
        case .logo:
            // Schriftzug hoechstens 820 x 220 pt (tvOS), auf dem Mac 460, iPhone 300 (3x)
            #if os(tvOS)
            1280
            #elseif os(macOS)
            960
            #else
            900
            #endif
        }
    }
    /// Laengere Seite beim Dekodieren: Poster 2:3 (Breite × 1,5), Hintergrund quer (die Breite). Ein queres Poster
    /// (Vorschaubild, Kandidatenbild) wird eingepasst gezeigt und ist dann hoechstens so breit wie die Kachel; der
    /// Server liefert es ohnehin mit 500 bis 600 Pixeln.
    var laengeHoechstens: Int { self == .hintergrund || self == .logo || self == .karte ? breite : breite * 3 / 2 }
    var speicherGrenze: Int {
        switch self {
        case .poster: PosterLager.speicherGrenze
        // 1920 x 1080 x 4 = 8 MB je Bild: Start, Detailseite und ein paar Karten Weiterschauen (vorher 960 px, 24 MB)
        case .hintergrund: 64 << 20
        case .kandidat: 8 << 20
        case .logo: 16 << 20
        // 660 x 371 x 4 = 1 MB je Karte
        case .karte: 16 << 20
        }
    }
}

/// Zwischenspeicher der Poster (bzw. Hintergruende) eines Servers. Jedes Bild wird hoechstens einmal gleichzeitig geholt.
@Observable @MainActor
final class PosterLager {
    /// Hoechstens vier Bilder zugleich vom Server, fuer alle Lager (Poster, Hintergrund, Standbilder)
    nonisolated static let staffel = Staffel(grenze: 4)
    enum Stand: Equatable {
        case laedt
        case bild(CGImage)
        /// Server hat keines (404) oder es liess sich nicht lesen
        case keins

        static func == (a: Stand, b: Stand) -> Bool {
            switch (a, b) {
            case (.laedt, .laedt), (.keins, .keins): true
            case (.bild(let x), .bild(let y)): x === y
            default: false
            }
        }
    }

    /// Breite in Pixel, auf die dekodiert (und die angefragt) wird: Kachel samt Rasterzugabe mal Bildschirmfaktor.
    /// tvOS Kachel 250 pt (+48 Abstand) bei 2x, macOS 150 (+20) bei 2x, iOS 120 (+16) bei 3x; die Detailseite
    /// (240/160/120 pt) passt jeweils darunter.
    #if os(tvOS)
    nonisolated static let breite = 600
    nonisolated static let speicherGrenze = 120 << 20
    #elseif os(macOS)
    nonisolated static let breite = 360
    nonisolated static let speicherGrenze = 160 << 20
    #else
    nonisolated static let breite = 420
    nonisolated static let speicherGrenze = 80 << 20
    #endif
    /// Frische der Datei auf der Platte, wenn der Server kein max-age nennt
    nonisolated static let frischStandard: TimeInterval = 86_400
    /// So lange gilt "kein Bild" (404) auf der Platte; danach wird wieder gefragt (der Server holt Poster nach)
    nonisolated static let ohneFrist: TimeInterval = 6 * 3600

    /// Ein beobachtetes Fach je Bild: eine Kachel haengt nur an ihrem eigenen Fach. Ein gemeinsames Woerterbuch liesse
    /// jede Aenderung (Poster angefordert, geladen, 404) alle sichtbaren Kacheln neu rechnen (Ruckler beim Rollen).
    @Observable @MainActor final class Fach {
        var stand: Stand? {
            // Lage der Ruckler (Befund 12): ein Bild oder "keins" kam an, die Kachel rechnet neu
            didSet {
                switch stand {
                case .bild?: Fluessigkeit.geteilt.ereignis("poster", "bild")
                case .keins?: Fluessigkeit.geteilt.ereignis("poster", "keins")
                default: break
                }
            }
        }
        /// Zaehlt `erneuern`: die Kachel fordert dann neu an (onAppear kommt nicht noch einmal)
        var erneuert = 0
        /// `poster_herkunft` des Servers, soweit sie die Darstellung aendert (`kandidat`, `vorschaubild`), sonst nil
        var herkunft: String?
    }
    @ObservationIgnored private var faecher: [String: Fach] = [:]
    /// Zaehler fuer Diagnose und `ansicht_lesen`: geholt (Netz), von der Platte, bestaetigt (304), ohne Bild, Fehler,
    /// verdraengt (aus dem Speicher gefallen)
    private(set) var geholt = 0
    private(set) var vonPlatte = 0
    private(set) var bestaetigt = 0
    private(set) var ohneBild = 0
    private(set) var fehler = 0
    private(set) var verdraengt = 0
    /// Grosse Kataloge (KatalogLast): Anforderungen, beim Warten auf einen Platz uebersprungene (weggerollt), wartende
    /// Anfragen jetzt und hoechstens, laengste Wartezeit auf einen Platz
    @ObservationIgnored private(set) var angefordert = 0
    @ObservationIgnored private(set) var uebersprungen = 0
    @ObservationIgnored private(set) var wartend = 0
    @ObservationIgnored private(set) var wartendMax = 0
    @ObservationIgnored private(set) var wartezeitMsMax = 0.0
    /// Belegter Speicher der dekodierten Bilder (Byte)
    private(set) var belegt = 0
    @ObservationIgnored private var zuletzt: [String: UInt64] = [:]
    /// Wie oft ein Poster gerade in einer Kachel zu sehen ist (`PosterBild` erscheint/verschwindet). 0: weggerollt,
    /// eine wartende Anfrage dafuer gibt ihren Platz ab (10.000 Titel: beim schnellen Rollen standen 496 an, die
    /// sichtbaren Kacheln warteten bis zu 32 s). Fehlt der Eintrag (Top Shelf, Ersatzbild), wird nie uebersprungen.
    @ObservationIgnored private var zuSehen: [String: Int] = [:]
    @ObservationIgnored private var takt: UInt64 = 0
    @ObservationIgnored private var server: String?
    /// Nach `erneuern`: am HTTP-Zwischenspeicher von URLSession vorbei holen (der haelt Antworten nach max-age)
    @ObservationIgnored private var amSpeicherVorbei = Set<String>()
    let art: Bildart

    /// Titel, deren Bild nach einem Hinweis neu geholt wurde (Vorschaubild fertig, Poster-Pfad neu), fuer ansicht_lesen
    private(set) var erneuertAnzahl = 0
    /// Das Poster-Lager der Oberflaeche, fuer Hinweise aus Titelliste und Auftraegen
    @ObservationIgnored static weak var aktuell: PosterLager?
    /// Poster-Pfad je Titel aus der letzten Liste (true = genannt); wechselt er von "keiner" auf einen Pfad, kam ein Bild
    /// dazu (Vorschaubild aus der Umwandlung, Server-Sitzung 22) und die Kachel holt es neu
    @ObservationIgnored private static var hattePoster: [String: Bool] = [:]

    init(art: Bildart = .poster) {
        self.art = art
        if art == .poster { Self.aktuell = self }
    }

    /// `poster_herkunft` je Titel aus Liste und Detailseite (Server-Sitzung 60), nur die Werte, bei denen das Bild kein
    /// Plakat ist (`eingepasst`); alle anderen und aeltere Server: kein Eintrag, das Bild fuellt die Kachel wie bisher
    @ObservationIgnored private static var herkunftBekannt: [String: String] = [:]
    /// `poster_herkunft` je Titel, wie der Server sie zuletzt nannte (alle Werte). Steht neben dem Bild auf der Platte;
    /// weicht sie ab, ist das Bild dort ein anderes (gestern Vorschaubild, heute Plakat) und wird nachgefragt, auch
    /// nach einem Neustart der App und bevor die 24 Stunden der Platte um sind.
    @ObservationIgnored private static var herkunftGenannt: [String: String] = [:]
    /// Wo ein eingepasstes Bild zuletzt wie gross gezeigt wurde (Punkte), je Ort (`kachel`, `detail`) und Titel: fuer
    /// `ansicht_lesen` und die UI-Tests (Zahlen statt Bildvergleich). Nicht beobachtet.
    @ObservationIgnored private var flaechen: [String: (bild: CGSize, rahmen: CGSize, eigner: UUID)] = [:]

    /// Kein Plakat: `vorschaubild` (Bild aus dem Film, quer) und `kandidat` (Bild des Kandidaten der Zuordnung, meist ein
    /// Logo oder Standbild, oft quer oder freigestellt). Die Kachel zeigt es ganz statt hochkant beschnitten.
    /// Offene Werteliste: unbekannte Werte gelten als Plakat.
    nonisolated static func eingepasst(_ herkunft: String?) -> Bool { herkunft == "kandidat" || herkunft == "vorschaubild" }

    /// Titelliste gesehen: Titel, die bisher ohne Poster-Pfad kamen und jetzt einen haben, neu holen
    static func merke(_ titel: [TitelKurz]) {
        for t in titel { merke(id: t.id, poster: t.poster, herkunft: t.posterHerkunft) }
    }

    /// Ebenso fuer die Detailseite (`bilder.poster`, `bilder.poster_herkunft`)
    static func merke(id: String, poster: String?, herkunft: String? = nil) {
        let jetzt = poster != nil
        if hattePoster[id] == false, jetzt { aktuell?.erneuern(id) }
        // Umgekehrt: der Server nennt kein Poster mehr (Server-Sitzung 64 zeigt Fotos nicht mehr als Poster; ein Plakat
        // kann wegfallen), im Speicher liegt aber noch ein Bild: verwerfen und nachfragen (404 gibt den Platzhalter)
        // (faellt dabei eine eingepasste Herkunft weg, erledigt das der Wechsel der Herkunft weiter unten)
        if !jetzt, hattePoster[id] != false, herkunftBekannt[id] == nil, let lager = aktuell, case .bild? = lager.faecher[id]?.stand {
            lager.herkunftGeaendert(id)
        }
        hattePoster[id] = jetzt
        // Nennt eine Antwort ein Poster ohne Herkunft (aelterer Server, oder eine Liste, die das Feld nicht fuellt), bleibt,
        // was bekannt ist: sonst wechselte die Kachel zwischen zwei Listen hin und her und holte das Bild jedes Mal neu
        if jetzt, herkunft == nil { return }
        herkunftGenannt[id] = jetzt ? herkunft : nil
        let h = jetzt && eingepasst(herkunft) ? herkunft : nil
        guard herkunftBekannt[id] != h else { return }
        let vorher = herkunftBekannt[id]
        herkunftBekannt[id] = h
        guard let lager = aktuell, let f = lager.faecher[id] else { return }
        f.herkunft = h
        // Andere Herkunft heisst anderes Bild (Plakat gefunden, Kandidat gewechselt): die Platte gilt als abgelaufen, die
        // naechste Anfrage fragt mit If-None-Match nach. Nur bei einem Wechsel, nicht beim ersten Sehen.
        if vorher != nil || h != nil, f.stand != nil { lager.herkunftGeaendert(id) }
    }

    func herkunft(_ titel: String) -> String? { fach(titel).herkunft }

    /// Die Herkunft hat gewechselt, waehrend ein Bild (oder "keins") im Speicher lag: Platte abgelaufen, das Fach leer,
    /// die sichtbare Kachel fordert neu an (wie `erneuern`, aber auch ueber ein schon gezeigtes Bild hinweg)
    private func herkunftGeaendert(_ titel: String) {
        let f = fach(titel)
        guard f.stand != .laedt else { return }
        let schluessel = server
        Task {
            if let schluessel { await PosterPlatte(server: schluessel, titel: titel, ordner: art.ordner).auffrischen(frisch: -1) }
            guard server == schluessel, f.stand != .laedt else { return }
            if case .bild(let b)? = f.stand { belegt -= b.bytesPerRow * b.height }
            f.stand = nil
            amSpeicherVorbei.insert(titel)
            f.erneuert += 1
            erneuertAnzahl += 1
            Startargumente.log("POSTER \(titel) Herkunft geaendert, neu angefordert")
        }
    }

    /// Ein Poster liegt in diesem Rahmen, ein eingepasstes Bild darin mit dieser Groesse (Punkte). `eigner` ist die
    /// Ansicht, die meldet: baut SwiftUI die Zeile neu auf, erscheint die neue Ansicht, bevor die alte verschwindet,
    /// und die alte darf den Eintrag der neuen nicht loeschen.
    func merkeFlaeche(_ ort: String, _ titel: String, eigner: UUID, bild: CGSize? = nil, rahmen: CGSize? = nil) {
        var f = flaechen["\(ort):\(titel)"] ?? (.zero, .zero, eigner)
        if f.eigner != eigner { f = (bild == nil ? f.bild : .zero, rahmen == nil ? f.rahmen : .zero, eigner) }
        if let bild { f.bild = bild }
        if let rahmen { f.rahmen = rahmen }
        flaechen["\(ort):\(titel)"] = f
    }

    func vergissFlaeche(_ ort: String, _ titel: String, eigner: UUID) {
        if flaechen["\(ort):\(titel)"]?.eigner == eigner { flaechen["\(ort):\(titel)"] = nil }
    }

    /// Fuer ansicht_lesen: "kandidat eingepasst 250×97 in 250×375 pt" (Bild in Rahmen); nil, wenn das Bild die Kachel fuellt
    func einpassungText(_ ort: String, _ titel: String) -> String? {
        guard let h = faecher[titel]?.herkunft, let f = flaechen["\(ort):\(titel)"], case .bild? = faecher[titel]?.stand else { return nil }
        func t(_ g: CGSize) -> String { "\(Int(g.width.rounded()))×\(Int(g.height.rounded()))" }
        return "\(h) eingepasst \(t(f.bild)) in \(t(f.rahmen)) pt"
    }

    /// Alle gerade gezeigten eingepassten Bilder eines Orts, nach Titel sortiert: "tit-2006 kandidat eingepasst …"
    func einpassungen(_ ort: String) -> [String] {
        flaechen.keys.filter { $0.hasPrefix(ort + ":") }.sorted().compactMap { k in
            let titel = String(k.dropFirst(ort.count + 1))
            return einpassungText(ort, titel).map { "\(titel) \($0)" }
        }
    }

    /// Ein Bild ist neu am Server (Vorschaubild fertig): "kein Bild" auf der Platte und im Speicher vergessen, die
    /// sichtbare Kachel fordert neu an. Ein schon geladenes Bild bleibt (ein echtes Poster geht dem Vorschaubild vor).
    func erneuern(_ titel: String) {
        let f = fach(titel)
        if case .bild? = f.stand { return }
        if f.stand == .laedt { return }
        guard let server else { return nachLoeschen(titel) }
        Task {
            await PosterPlatte(server: server, titel: titel, ordner: art.ordner).loeschen()
            nachLoeschen(titel)
        }
    }

    /// Zuordnung des Titels geaendert (Zuordnung.swift): das Bild kann ein anderes sein. Die Platte gilt als abgelaufen,
    /// die naechste Anfrage fragt mit If-None-Match (304 behaelt das Bild). Ein angezeigtes Bild bleibt stehen, bis die
    /// Antwort da ist (kein Flackern); nicht sichtbar: vergessen, die Kachel fordert beim Erscheinen neu an.
    func zuordnungGeaendert(_ titel: String, _ verbindung: ServerVerbindung) {
        guard let schluessel = server ?? verbindung.eingetragen?.schluessel else { return }
        let platte = PosterPlatte(server: schluessel, titel: titel, ordner: art.ordner)
        let f = faecher[titel]
        Task {
            await platte.auffrischen(frisch: -1)
            guard let f, server == schluessel else { return }
            switch f.stand {
            case nil, .laedt?: return
            default:
                if zuSehen[titel, default: 0] > 0 { await lade(titel, verbindung) } else { f.stand = nil }
            }
        }
    }

    private func nachLoeschen(_ titel: String) {
        let f = fach(titel)
        guard f.stand != .laedt else { return }
        if case .bild? = f.stand { return }
        f.stand = nil
        amSpeicherVorbei.insert(titel)
        f.erneuert += 1
        erneuertAnzahl += 1
        Startargumente.log("POSTER \(titel) neu angefordert")
    }

    func erneuert(_ titel: String) -> Int { fach(titel).erneuert }

    private func fach(_ titel: String) -> Fach {
        if let f = faecher[titel] { return f }
        let f = Fach()
        if art == .poster { f.herkunft = Self.herkunftBekannt[titel] }
        faecher[titel] = f
        return f
    }

    func stand(_ titel: String) -> Stand? { fach(titel).stand }

    /// Fuer ansicht_lesen: "da (960×540 px)", "keins", "laedt", "nicht angefordert"
    func standText(_ titel: String) -> String {
        switch faecher[titel]?.stand {
        case .bild(let b)?: "da (\(b.width)×\(b.height) px)"
        case .keins?: "keins"
        case .laedt?: "laedt"
        case nil: "nicht angefordert"
        }
    }

    /// Serien-ID aus einem Poster-Pfad des Servers (`/api/v1/serien/ser-4087/bilder/poster`), sonst nil
    nonisolated static func serie(aus pfad: String) -> String? {
        let t = pfad.split(separator: "?")[0].split(separator: "/")
        guard let i = t.firstIndex(of: "serien"), i + 1 < t.count, t[i + 1].hasPrefix("ser-") else { return nil }
        return String(t[i + 1]).removingPercentEncoding
    }

    /// Bild-Kennung eines Titels: Folgen, deren Poster auf die Serie zeigt (geerbt), teilen das Bild der Serie
    /// (eine Anfrage, ein Eintrag im Zwischenspeicher statt einer Kopie je Folge)
    nonisolated static func kennung(_ t: TitelKurz) -> String { t.poster.flatMap(serie(aus:)) ?? t.id }

    func leeren() {
        for f in faecher.values where f.stand != nil { f.stand = nil }
        zuletzt = [:]; belegt = 0
        server = nil
    }

    /// Poster anfordern, wenn es noch nicht da ist oder laedt. Das Laden haengt nicht an der Ansicht: baut SwiftUI eine
    /// Kachel neu auf (oder rollt sie weg), laeuft die Anfrage weiter, statt abgebrochen und nie wiederholt zu werden.
    /// Kachel mit diesem Poster erscheint bzw. verschwindet
    func erschienen(_ titel: String) { zuSehen[titel, default: 0] += 1 }
    func verschwunden(_ titel: String) { zuSehen[titel] = max(0, (zuSehen[titel] ?? 1) - 1) }

    func anfordern(_ titel: String, _ verbindung: ServerVerbindung) {
        takt += 1
        zuletzt[titel] = takt
        guard fach(titel).stand == nil, let e = verbindung.eingetragen, verbindung.gekoppelt, verbindung.token != nil else { return }
        if server != e.schluessel { leeren(); server = e.schluessel }
        angefordert += 1
        fach(titel).stand = .laedt
        // Nennt die Liste die Herkunft erst, waehrend das Bild laedt (die Kachel kam aus dem gemerkten Katalog, das Bild
        // von der Platte), sieht `merke` das Fach im Stand "laedt" und kann es nicht erneuern: darum hier nachsehen
        let genannt = art == .poster ? Self.herkunftGenannt[titel] : nil
        // Ebenso "kein Poster": nennt die Liste es erst waehrend des Ladens, kam das Bild noch von der Platte
        let hatte = art == .poster ? Self.hattePoster[titel] : nil
        Task {
            await lade(titel, verbindung)
            if art == .poster, let jetzt = Self.herkunftGenannt[titel], jetzt != genannt {
                herkunftGeaendert(titel)
            } else if art == .poster, hatte != false, Self.hattePoster[titel] == false, Self.herkunftBekannt[titel] == nil,
                      case .bild? = fach(titel).stand {
                herkunftGeaendert(titel)
            }
        }
    }

    private func lade(_ titel: String, _ verbindung: ServerVerbindung) async {
        guard let e = verbindung.eingetragen, e.schluessel == server, let token = verbindung.token else { fach(titel).stand = nil; return }
        let platte = PosterPlatte(server: e.schluessel, titel: titel, ordner: art.ordner)
        var alt = await platte.lesen()
        // Herkunft, mit der dieses Bild geholt wird (steht danach neben der Datei)
        let herkunft = art == .poster ? Self.herkunftGenannt[titel] : nil
        if let a = alt, a.frisch, !a.daten.isEmpty, let herkunft, a.herkunft != herkunft {
            // Die Platte haelt das Bild einer anderen Herkunft: nicht zeigen, mit If-None-Match nachfragen
            alt = PosterPlatte.Inhalt(daten: a.daten, etag: a.etag, frisch: false, herkunft: a.herkunft)
        }
        if art == .poster, Self.hattePoster[titel] == false, let a = alt, a.frisch, !a.daten.isEmpty {
            // Der Server nennt kein Poster, die Platte haelt noch eins (bis zu 24 h alt): nicht zeigen, nachfragen.
            // Nur bei diesem Widerspruch eine Anfrage mehr; 304 behaelt das Bild, 404 legt "kein Bild" ab.
            alt = PosterPlatte.Inhalt(daten: a.daten, etag: a.etag, frisch: false, herkunft: a.herkunft)
        }
        // "Kein Bild" auf der Platte gilt nicht, wenn die Liste inzwischen ein Poster nennt (Kandidatenbild seit
        // Server-Sitzung 60): sonst bliebe die Kachel nach einem Neustart der App bis zu sechs Stunden leer
        let genannt = art == .poster && Self.hattePoster[titel] == true
        if let alt, alt.frisch, alt.daten.isEmpty, !genannt {
            guard server == e.schluessel else { return }
            ohneBild += 1
            fach(titel).stand = .keins
            return
        }
        if let alt, alt.frisch, let bild = await Self.dekodiert(alt.daten, art) {
            guard server == e.schluessel else { return }
            vonPlatte += 1
            ablegen(titel, bild)
            return
        }
        // Serien (`ser-…`) ueber `/serien/{id}/bilder/poster`, sonst der Titel; Kandidaten unter dem Pfad des Servers
        let wo = titel.hasPrefix("ser-") ? "serien" : "titel"
        let pfad = art == .kandidat ? Self.kandidatPfad(titel)
            : "/api/v1/\(wo)/\(ServerVerbindung.pfadteil(titel))/bilder/\(art.pfad)?breite=\(art.breite)"
        guard let pfad, let url = URL(string: e.adresse + pfad) else { fach(titel).stand = .keins; return }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("image/jpeg, image/png, image/webp", forHTTPHeaderField: "Accept")
        if let etag = alt?.etag { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if amSpeicherVorbei.remove(titel) != nil { r.cachePolicy = .reloadIgnoringLocalCacheData }
        let sitzung = verbindung.abspielSitzung ?? .shared
        do {
            // Gestaffelt: hoechstens vier Bilder zugleich (ein Raster fordert Dutzende auf einmal an); 429 mit Retry-After
            // abwarten wie bei allen Serveraufrufen (Anfragegrenze, hoechstens zwei Wiederholungen)
            wartend += 1
            wartendMax = max(wartendMax, wartend)
            let wartenAb = Date()
            await Self.staffel.betreten()
            wartend -= 1
            wartezeitMsMax = max(wartezeitMsMax, Date().timeIntervalSince(wartenAb) * 1000)
            if zuSehen[titel] == 0 {
                // Weggerollt, waehrend die Anfrage wartete: Platz frei fuer sichtbare Kacheln; erscheint die Kachel
                // wieder, fordert sie neu an
                await Self.staffel.verlassen()
                uebersprungen += 1
                fach(titel).stand = nil
                return
            }
            let ergebnis: Result<(Data, HTTPURLResponse?), Error>
            let anfrage = r
            do {
                ergebnis = .success(try await Anfragegrenze.ausfuehren(server: e.adresse) {
                    let (d, a) = try await sitzung.data(for: anfrage)
                    return (d, a as? HTTPURLResponse)
                })
            } catch { ergebnis = .failure(error) }
            await Self.staffel.verlassen()
            let (d, h) = try ergebnis.get()
            let status = h?.statusCode ?? 0
            guard server == e.schluessel else { return }
            if status == 304, let alt, !alt.daten.isEmpty, let bild = await Self.dekodiert(alt.daten, art) {
                bestaetigt += 1
                await platte.auffrischen(frisch: Self.frische(h), herkunft: herkunft)
                ablegen(titel, bild)
            } else if status == 200, let bild = await Self.dekodiert(d, art) {
                geholt += 1
                await platte.schreiben(d, etag: h?.value(forHTTPHeaderField: "ETag"), frisch: Self.frische(h), herkunft: herkunft)
                ablegen(titel, bild)
            } else {
                fach(titel).stand = .keins
                if status == 404 { ohneBild += 1; await platte.schreiben(Data(), etag: nil, frisch: Self.ohneFrist) } else { fehler += 1 }
            }
        } catch {
            guard server == e.schluessel else { return }
            // Netzfehler: eine alte Datei ist besser als nichts; sonst beim naechsten Erscheinen neu versuchen
            if let alt, !alt.daten.isEmpty, let bild = await Self.dekodiert(alt.daten, art) {
                vonPlatte += 1
                ablegen(titel, bild)
            } else {
                fach(titel).stand = nil
            }
            fehler += 1
        }
    }

    /// Bild in den Speicher legen; ueber der Grenze fallen die am laengsten nicht angeforderten heraus (nicht das neue)
    private func ablegen(_ titel: String, _ bild: CGImage) {
        fach(titel).stand = .bild(bild)
        belegt += bild.bytesPerRow * bild.height
        guard belegt > art.speicherGrenze else { return }
        let kandidaten = faecher.compactMap { k, v -> (String, UInt64, Int)? in
            guard k != titel, case .bild(let b)? = v.stand else { return nil }
            return (k, zuletzt[k] ?? 0, b.bytesPerRow * b.height)
        }.sorted { $0.1 < $1.1 }
        for (k, _, groesse) in kandidaten {
            guard belegt > art.speicherGrenze * 3 / 4 else { break }
            faecher[k]?.stand = nil
            belegt -= groesse
            verdraengt += 1
        }
    }

    /// Pfad eines Kandidatenbilds am Server: `bild` aus der Pruefliste, mit oder ohne `/api/v1` (das Protokoll nennt
    /// `/titel/{id}/kandidaten/{kandidat}/bild`, Server und Beispielserver liefern ihn mit Praefix). Nur dieser Pfad,
    /// nie eine fremde Adresse: die App fragt nur ihren Server.
    nonisolated static func kandidatPfad(_ bild: String) -> String? {
        guard bild.hasPrefix("/"), !bild.contains("//"), !bild.contains(".."),
              bild.split(separator: "?")[0].hasSuffix("/bild"), bild.contains("/kandidaten/") else { return nil }
        return bild.hasPrefix("/api/v1/") ? bild : "/api/v1" + bild
    }

    nonisolated static func frische(_ h: HTTPURLResponse?) -> TimeInterval {
        guard let cc = h?.value(forHTTPHeaderField: "Cache-Control"),
              let teil = cc.split(separator: ",").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("max-age=") }),
              let s = TimeInterval(teil.trimmingCharacters(in: .whitespaces).dropFirst(8)) else { return frischStandard }
        return s
    }

    nonisolated static func dekodiert(_ d: Data, _ art: Bildart = .poster) async -> CGImage? {
        await Task.detached(priority: .utility) { bild(d, art) }.value
    }

    /// JPEG, PNG, WebP ueber ImageIO, gleich auf Kachelgroesse verkleinert (Poster: die laengere Seite 2:3, also Breite × 1,5)
    nonisolated static func bild(_ d: Data, _ art: Bildart = .poster) -> CGImage? {
        guard let q = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: art.laengeHoechstens,
                                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(q, 0, o as CFDictionary)
    }
}

/// Ein Poster auf der Platte: <Caches>/Poster/<Server>/<Titel>.jpg, daneben .etag; Frist im Aenderungsdatum der Datei
/// (Aenderungsdatum = Ablauf). Eine leere Datei heisst "kein Bild" (404). Faellt die Platte aus, geht es eben ueber das Netz.
struct PosterPlatte: Sendable {
    let datei: URL
    let etagDatei: URL
    /// `poster_herkunft` des Servers, als das Bild geholt wurde (fehlt bei Bildern von vor Engine 39 und ohne Angabe)
    let herkunftDatei: URL

    struct Inhalt: Sendable {
        let daten: Data
        let etag: String?
        let frisch: Bool
        var herkunft: String? = nil
    }

    init(server: String, titel: String, ordner: String = "Poster") {
        let basis = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let s = server.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        let t = titel.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        let ordner = basis.appending(path: ordner).appending(path: String(s))
        datei = ordner.appending(path: String(t) + ".jpg")
        etagDatei = ordner.appending(path: String(t) + ".etag")
        herkunftDatei = ordner.appending(path: String(t) + ".herkunft")
    }

    func lesen() async -> Inhalt? {
        await Task.detached(priority: .utility) {
            guard let d = try? Data(contentsOf: datei) else { return nil }
            let ablauf = (try? FileManager.default.attributesOfItem(atPath: datei.path)[.modificationDate] as? Date) ?? .distantPast
            let etag = (try? String(contentsOf: etagDatei, encoding: .utf8)).flatMap { $0.isEmpty ? nil : $0 }
            let herkunft = (try? String(contentsOf: herkunftDatei, encoding: .utf8)).flatMap { $0.isEmpty ? nil : $0 }
            return Inhalt(daten: d, etag: etag, frisch: ablauf > Date(), herkunft: herkunft)
        }.value
    }

    func schreiben(_ d: Data, etag: String?, frisch: TimeInterval, herkunft: String? = nil) async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: datei.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: datei, options: .atomic)
            if let etag { try? etag.write(to: etagDatei, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: etagDatei) }
            merke(herkunft)
            ablauf(frisch)
        }.value
    }

    func loeschen() async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: datei)
            try? FileManager.default.removeItem(at: etagDatei)
            try? FileManager.default.removeItem(at: herkunftDatei)
        }.value
    }

    /// Frist neu setzen (304); mit `herkunft` auch die Herkunft, unter der das Bild jetzt bestaetigt ist
    func auffrischen(frisch: TimeInterval, herkunft: String? = nil) async {
        await Task.detached(priority: .utility) {
            if let herkunft { merke(herkunft) }
            ablauf(frisch)
        }.value
    }

    private func merke(_ herkunft: String?) {
        if let herkunft { try? herkunft.write(to: herkunftDatei, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: herkunftDatei) }
    }

    private func ablauf(_ frisch: TimeInterval) {
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(frisch)], ofItemAtPath: datei.path)
    }
}

/// Poster eines Titels im Seitenverhaeltnis 2:3, mit Platzhalter (Titel und Jahr) bei fehlendem Bild. Ist das Bild kein
/// Plakat (`poster_herkunft` `kandidat` oder `vorschaubild`, Server-Sitzung 60), liegt es ganz sichtbar in der Kachel
/// (eingepasst, mit Rand oben und unten) statt hochkant beschnitten.
struct PosterBild: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let titelID: String
    let name: String
    var jahr: Int?
    /// Bild, wenn der Titel keins hat (Folge: das Poster ihrer Serie, auch bei Servern, die es nicht vererben)
    var ersatz: String?
    /// Wo das Bild steht, fuer die gemeldete Flaeche (`PosterLager.merkeFlaeche`): `kachel` oder `detail`
    var ort = "kachel"
    /// Zuletzt gemessene Flaechen dieser Ansicht. Eine Listenzeile verschwindet und erscheint wieder, ohne dass sich
    /// ihre Groesse aendert (dann meldet onGeometryChange nichts): beim Erscheinen meldet die Ansicht den Stand neu.
    /// Kein beobachteter Zustand, damit das Messen nichts neu zeichnet.
    private final class Mass {
        let eigner = UUID()
        var bild: CGSize?
        var rahmen: CGSize?
    }
    @State private var mass = Mass()

    /// Heller Grund hinter freigestellten Bildern: Logos aus Commons sind oft schwarz auf durchsichtig (am Pi Blade
    /// Runner 2049, Dune) und waeren auf dem dunklen Grund der Kachel nicht zu sehen
    static let plattenfarbe = Color(white: 0.92)

    var body: some View {
        let eigen = oberflaeche.poster.stand(titelID)
        let nimmErsatz = ersatz != nil && ersatz != titelID && eigen == .keins
        let stand = nimmErsatz ? oberflaeche.poster.stand(ersatz!) : eigen
        // Das Bild der Serie ist ein Plakat; eingepasst wird nur das eigene Bild des Titels
        let einpassen = !nimmErsatz && PosterLager.eingepasst(oberflaeche.poster.herkunft(titelID))
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay { inhalt(stand, einpassen: einpassen) }
            .clipped()
            // Rahmen immer melden (die Herkunft kann nach dem Layout kommen); gezeigt wird er nur mit Herkunft
            .onGeometryChange(for: CGSize.self) { $0.size } action: { g in
                mass.rahmen = g
                oberflaeche.poster.merkeFlaeche(ort, titelID, eigner: mass.eigner, rahmen: g)
            }
            .onAppear {
                oberflaeche.poster.erschienen(titelID)
                oberflaeche.poster.anfordern(titelID, server)
                if mass.rahmen != nil { oberflaeche.poster.merkeFlaeche(ort, titelID, eigner: mass.eigner, bild: mass.bild, rahmen: mass.rahmen) }
            }
            .onDisappear {
                oberflaeche.poster.verschwunden(titelID)
                oberflaeche.poster.vergissFlaeche(ort, titelID, eigner: mass.eigner)
            }
            // Bild neu am Server (Vorschaubild nach der Umwandlung): noch einmal anfordern
            .onChange(of: oberflaeche.poster.erneuert(titelID)) { oberflaeche.poster.anfordern(titelID, server) }
            .onChange(of: nimmErsatz, initial: true) { _, ja in if ja, let e = ersatz { oberflaeche.poster.anfordern(e, server) } }
    }

    /// Hat das Bild durchsichtige Stellen (PNG mit Alphakanal)?
    nonisolated static func freigestellt(_ b: CGImage) -> Bool {
        switch b.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    @ViewBuilder
    private func inhalt(_ stand: PosterLager.Stand?, einpassen: Bool) -> some View {
        ZStack {
            if case .bild(let b)? = stand, einpassen {
                // Ganz sichtbar auf dem Grund des Platzhalters; der Name steht unter der Kachel bzw. im Kopf der Seite
                let frei = Self.freigestellt(b)
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                Image(decorative: b, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { g in
                        mass.bild = g
                        oberflaeche.poster.merkeFlaeche(ort, titelID, eigner: mass.eigner, bild: g)
                    }
                    .padding(frei ? 8 : 0)
                    .background(frei ? Self.plattenfarbe : Color.clear)
            } else if case .bild(let b)? = stand {
                Image(decorative: b, scale: 1).resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                VStack(spacing: 8) {
                    Image(systemName: "film").font(.system(size: 34)).foregroundStyle(.white.opacity(0.8))
                    // Fester dunkler Grund, deshalb helle Schrift in beiden Modi (Weiss 9,1:1, Jahr 6,5:1 auf dem helleren Ende)
                    Text(name).font(.callout.weight(.semibold)).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(4)
                    if let jahr { Text(String(jahr)).font(.caption).foregroundStyle(.white.opacity(0.8)) }
                }
                .padding(12)
                // "laedt" sieht aus wie "keins" (Befund 12): am Pi haben fast alle Kacheln kein Bild (115 von 121), der
                // Wechsel halb -> voll deckend flackerte je Kachel und kam fuer eine neue Zeile gebuendelt in einem Takt
            }
        }
    }
}

/// Hintergrundbild eines Titels, weichgezeichnet und abgedunkelt, fuellt den verfuegbaren Platz; ohne Bild (404, laedt)
/// nichts. Schmuck: fuer die Bedienungshilfen unsichtbar. Kennung `hintergrund` nur, wenn ein Bild da ist.
struct HintergrundBild: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let titelID: String
    var unschaerfe: CGFloat = 40
    /// Abdunkeln, damit Text darueber lesbar bleibt (0 = gar nicht)
    var abdunkeln: Double = 0.55

    var body: some View {
        let stand = oberflaeche.hintergrund.stand(titelID)
        Color.clear
            .overlay {
                if case .bild(let b)? = stand {
                    Image(decorative: b, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        .blur(radius: unschaerfe, opaque: true)
                        .overlay(Color.black.opacity(abdunkeln))
                        .transition(.opacity)
                        .kennung("hintergrund")
                }
            }
            .clipped()
            .animation(.easeInOut(duration: 0.4), value: stand)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .onAppear { oberflaeche.hintergrund.anfordern(titelID, server) }
            .onChange(of: titelID) { _, t in oberflaeche.hintergrund.anfordern(t, server) }
    }
}

extension View {
    /// Hintergrundbild unscharf hinter einer Listenzeile (Kopf der Detailseite). Mit Bild: dunkles Farbschema fuer die
    /// Zeile, damit die Schrift hell bleibt; um 80 % abgedunkelt, damit auch Nebentext (A1A1A6) ueber einem weissen Bild
    /// 4,5:1 erreicht. Ohne Bild bleibt die Zeile, wie sie ist.
    func hintergrundKopf(titelID: String) -> some View { modifier(HintergrundKopf(titelID: titelID)) }
}

private struct HintergrundKopf: ViewModifier {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let titelID: String
    static let abdunkeln = 0.8

    func body(content: Content) -> some View {
        let da: Bool = if case .bild? = oberflaeche.hintergrund.stand(titelID) { true } else { false }
        Group {
            if da {
                content
                    .environment(\.colorScheme, .dark)
                    // Environment ausdruecklich: am Mac erbt der Zeilenhintergrund es beim Wechsel von einer Detailseite
                    // zur naechsten nicht immer ("No Observable object of type ServerVerbindung", Absturz tit-2002 ->
                    // tit-2001 ueber die Steuerung, Engine 44)
                    .listRowBackground(HintergrundBild(titelID: titelID, unschaerfe: 40, abdunkeln: Self.abdunkeln)
                        .environment(server).environment(oberflaeche))
            } else {
                content
            }
        }
        .onAppear { oberflaeche.hintergrund.anfordern(titelID, server) }
    }
}


/// Hoechstens `grenze` Aufgaben zugleich; die uebrigen warten der Reihe nach (Poster gestaffelt laden).
actor Staffel {
    let grenze: Int
    private var laufend = 0
    private var wartend: [CheckedContinuation<Void, Never>] = []

    init(grenze: Int) { self.grenze = grenze }

    func betreten() async {
        if laufend < grenze { laufend += 1; return }
        await withCheckedContinuation { wartend.append($0) }
    }

    func verlassen() {
        if wartend.isEmpty { laufend = max(0, laufend - 1) } else { wartend.removeFirst().resume() }
    }
}
