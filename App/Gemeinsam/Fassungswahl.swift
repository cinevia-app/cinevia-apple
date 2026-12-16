import FilmhortProtokoll
import Foundation

/// Wahl unter den Angeboten aus `POST /wiedergabe/aushandeln`. Reine Funktion, damit sie ohne Server pruefbar ist.
///
/// - Nur Angebote per Range: Die Engine liest Dateien, kein HLS.
/// - Ist eine Fassung gewuenscht (`datei`), gilt nur deren Angebot.
/// - Mit Bewegungsglaettung zuerst eine Fassung mit mindestens 48 Bildern/s, falls es sie gibt (60p-Fassung des
///   Umwandlers: nur eine Option fuer Betreiber mit Rechner und Platz, kein Produktweg; docs/offen.md 0x (4)). Die
///   Engine glaettet sie nicht noch einmal.
/// - Ohne Glaettung zuerst eine Fassung in der Originalrate; die 60p-Fassung nur, wenn es keine andere gibt.
/// - Ohne MPEG-2 (Apple TV, iPhone, iPad) zuerst die Fassung "umgewandelt" einer DVD (H.264 vom Umwandler, `DVDFassung`);
///   ist die DVD selbst gewuenscht, ihre Umwandlung.
/// - Auf dem Mac ebenso, wenn das Original MPEG-2 im Zeilensprung ist (`zeilensprung` nicht `false`; DVDs sind fast
///   immer so kodiert): Die Umwandlung ist progressiv (bwdif im Umwandler), dekodiert in Hardware zu 4:2:0, und lief am
///   Mac mit 120 Hz ruhig, das Original verwarf 5 von 25 Bildern je Sekunde (docs/offen.md 0s (1)). Ein progressives
///   Original (`zeilensprung: false`) bleibt am Mac vorn; ist das Original gewuenscht, spielt die Engine es mit eigenem
///   Deinterlacing (`Zeilensprung`).
/// - Sonst gilt die Reihenfolge des Servers (`rang`, bestes zuerst), `voll` vor `eingeschraenkt`.
enum Fassungswahl {
    struct Ergebnis: Equatable {
        var angebot: Angebot
        /// Bildrate der Fassung laut Katalog, falls bekannt
        var bildrate: Double?
        var grund: String

        var istSechzigP: Bool { (bildrate ?? 0) >= Self.schnell }
        static let schnell = 48.0
    }

    static func waehle(_ antwort: AushandelnAntwort, fassungen: [Datei], datei: String?, glaettung: Bool,
                       kannMPEG2: Bool = true) -> Ergebnis? {
        let rate = Dictionary(fassungen.map { ($0.id, $0.technik.video?.bildrate) }, uniquingKeysWith: { a, _ in a })
        let alle = antwort.angebote.filter { $0.protokoll == .range }
        var kandidaten = alle
        func umgewandelt(_ a: Angebot, von original: String? = nil) -> Bool {
            guard let d = fassungen.first(where: { $0.id == a.dateiId }) else { return false }
            return DVDFassung.istUmgewandelt(d, in: fassungen) && (original == nil || d.abgeleitetVon == original)
        }
        func zeilensprungOriginal(_ a: Angebot) -> Bool {
            fassungen.first { $0.id == a.dateiId }.map { DVDFassung.originalImZeilensprung($0, in: fassungen) } ?? false
        }
        if let datei {
            kandidaten = kandidaten.filter { $0.dateiId == datei }
            // Die DVD selbst geht hier nicht: ihre Umwandlung (gleicher Film, gleiche Zeiten)
            if kandidaten.isEmpty, !kannMPEG2, let u = alle.first(where: { umgewandelt($0, von: datei) }) {
                return Ergebnis(angebot: u, bildrate: rate[u.dateiId] ?? nil, grund: "umgewandelte Fassung statt der DVD (kein MPEG-2)")
            }
        }
        kandidaten.sort { a, b in
            let ea = a.eignung == .voll ? 0 : 1, eb = b.eignung == .voll ? 0 : 1
            return ea != eb ? ea < eb : a.rang < b.rang
        }
        guard !kandidaten.isEmpty else { return nil }
        func ergebnis(_ a: Angebot, _ grund: String) -> Ergebnis {
            Ergebnis(angebot: a, bildrate: rate[a.dateiId] ?? nil, grund: grund)
        }
        if datei != nil { return ergebnis(kandidaten[0], "gewuenschte Fassung") }
        if let u = kandidaten.first(where: { umgewandelt($0) && (!kannMPEG2 || zeilensprungOriginal($0)) }) {
            return ergebnis(u, kannMPEG2 ? "umgewandelte Fassung der DVD (Original im Zeilensprung)" : "umgewandelte Fassung der DVD (kein MPEG-2)")
        }
        let schnell = kandidaten.filter { (rate[$0.dateiId] ?? nil).map { $0 >= Ergebnis.schnell } == true }
        let normal = kandidaten.filter { !schnell.contains($0) }
        if glaettung, let a = schnell.first { return ergebnis(a, "60p-Fassung (Glaettung gewuenscht)") }
        if let a = normal.first { return ergebnis(a, glaettung ? "keine 60p-Fassung, Live-Glaettung" : "Originalrate") }
        return ergebnis(schnell[0], "nur 60p-Fassung vorhanden")
    }

    #if DEBUG || TESTBETRIEB
    /// Selbstpruefung fuer `-fassungswahl-pruefen` (die App hat kein Testziel). Gibt die Fehler zurueck, leer = gut.
    static func selbstpruefung() -> [String] {
        func datei(_ id: String, _ fps: Double) -> Datei {
            Datei(id: id, titelId: "tit-1", art: .mkv, speicherorte: [],
                  technik: Technik(container: .mkv, video: .init(codec: .hevc, breite: 1920, hoehe: 1080, bildrate: fps)))
        }
        func angebot(_ id: String, rang: Int, eignung: Eignung = .voll, protokoll: Abspielweg = .range) -> Angebot {
            Angebot(rang: rang, art: .original, dateiId: id, url: "/api/v1/dateien/\(id)/stream", protokoll: protokoll, eignung: eignung)
        }
        let fassungen = [datei("d24", 23.976), datei("d60", 59.94), datei("dhls", 23.976)]
        let antwort = AushandelnAntwort(titelId: "tit-1", angebote: [angebot("dhls", rang: 1, protokoll: .hls),
                                                                     angebot("d24", rang: 2), angebot("d60", rang: 3)])
        var fehler: [String] = []
        func pruefe(_ name: String, _ e: Ergebnis?, _ soll: String?) {
            if e?.angebot.dateiId != soll { fehler.append("\(name): \(e?.angebot.dateiId ?? "nil") statt \(soll ?? "nil")") }
        }
        pruefe("ohne Glaettung", waehle(antwort, fassungen: fassungen, datei: nil, glaettung: false), "d24")
        pruefe("mit Glaettung", waehle(antwort, fassungen: fassungen, datei: nil, glaettung: true), "d60")
        pruefe("Wunsch", waehle(antwort, fassungen: fassungen, datei: "d60", glaettung: false), "d60")
        pruefe("Wunsch HLS", waehle(antwort, fassungen: fassungen, datei: "dhls", glaettung: false), nil)
        let nur60 = AushandelnAntwort(titelId: "tit-1", angebote: [angebot("d60", rang: 1)])
        pruefe("nur 60p", waehle(nur60, fassungen: fassungen, datei: nil, glaettung: false), "d60")
        let eingeschraenkt = AushandelnAntwort(titelId: "tit-1", angebote: [angebot("d24", rang: 1, eignung: .eingeschraenkt),
                                                                            angebot("dx", rang: 2)])
        pruefe("voll vor eingeschraenkt", waehle(eingeschraenkt, fassungen: fassungen, datei: nil, glaettung: false), "dx")
        pruefe("leer", waehle(AushandelnAntwort(titelId: "tit-1", angebote: []), fassungen: [], datei: nil, glaettung: true), nil)
        if waehle(antwort, fassungen: fassungen, datei: nil, glaettung: true)?.istSechzigP != true { fehler.append("istSechzigP") }
        // DVD: Original (Abbild, MPEG-2) und Umwandlung (H.264 vom Umwandler); ohne MPEG-2 die Umwandlung, am Mac das Original
        var dvd = Datei(id: "dvd", titelId: "tit-1", art: .iso, speicherorte: [],
                        technik: Technik(dauer: 5738, container: .iso, video: .init(codec: .mpeg2, breite: 720, hoehe: 576, bildrate: 25)))
        let umg = Datei(id: "umg", titelId: "tit-1", art: .mkv, rolle: .umwandlung, abgeleitetVon: "dvd", herkunft: .umwandler,
                        bezeichnung: "umgewandelt", speicherorte: [],
                        technik: Technik(dauer: 5737, container: .mkv, video: .init(codec: .h264, breite: 720, hoehe: 576, bildrate: 25)))
        var probe = umg
        probe.id = "probe"
        probe.technik.dauer = 120
        let beide = AushandelnAntwort(titelId: "tit-1", angebote: [angebot("dvd", rang: 1), angebot("umg", rang: 2)])
        pruefe("DVD Mac", waehle(beide, fassungen: [dvd, umg], datei: nil, glaettung: false, kannMPEG2: true), "umg")
        if waehle(beide, fassungen: [dvd, umg], datei: nil, glaettung: false, kannMPEG2: true)?.grund.contains("Zeilensprung") != true {
            fehler.append("Grund Zeilensprung")
        }
        var progressiv = dvd
        progressiv.technik.video?.zeilensprung = false
        pruefe("DVD Mac progressiv", waehle(beide, fassungen: [progressiv, umg], datei: nil, glaettung: false, kannMPEG2: true), "dvd")
        pruefe("DVD Mac gewuenscht", waehle(beide, fassungen: [dvd, umg], datei: "dvd", glaettung: false, kannMPEG2: true), "dvd")
        pruefe("DVD ohne MPEG-2", waehle(beide, fassungen: [dvd, umg], datei: nil, glaettung: false, kannMPEG2: false), "umg")
        let nurUmg = AushandelnAntwort(titelId: "tit-1", angebote: [angebot("umg", rang: 1)])
        pruefe("DVD gewuenscht", waehle(nurUmg, fassungen: [dvd, umg], datei: "dvd", glaettung: false, kannMPEG2: false), "umg")
        pruefe("DVD gewuenscht Mac", waehle(nurUmg, fassungen: [dvd, umg], datei: "dvd", glaettung: false, kannMPEG2: true), nil)
        if DVDFassung.mussUmwandeln([dvd], kannMPEG2: false)?.id != "dvd" { fehler.append("mussUmwandeln ohne Umwandlung") }
        if DVDFassung.mussUmwandeln([dvd, umg], kannMPEG2: false) != nil { fehler.append("mussUmwandeln mit Umwandlung") }
        if DVDFassung.mussUmwandeln([dvd, probe], kannMPEG2: false)?.id != "dvd" { fehler.append("Probe zaehlt nicht") }
        if DVDFassung.mussUmwandeln([dvd], kannMPEG2: true) != nil { fehler.append("mussUmwandeln Mac") }
        if DVDFassung.reihenfolge([dvd, umg], kannMPEG2: false).map(\.id) != ["umg", "dvd"] { fehler.append("Reihenfolge") }
        if DVDFassung.reihenfolge([dvd, umg], kannMPEG2: true).map(\.id) != ["umg", "dvd"] { fehler.append("Reihenfolge Mac") }
        if DVDFassung.reihenfolge([progressiv, umg], kannMPEG2: true).map(\.id) != ["dvd", "umg"] { fehler.append("Reihenfolge Mac progressiv") }
        dvd.technik.playlist = .init(nummer: 800, name: "00800.mpls")
        if DVDFassung.istDVDOriginal(dvd) { fehler.append("Blu-ray ist keine DVD") }
        return fehler
    }
    #endif
}
