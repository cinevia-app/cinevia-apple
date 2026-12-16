import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

// Katalog der Mediathek ohne Suche: alle Titel, Folgen nach Serie gruppiert.
//
// `SerienKatalog` (Server ab 326d1b9): `GET /serien` (Serien mit Staffeln, Folgenzahl, erster und naechster Folge) und
// `GET /titel?art=film`; die Folgen einer Serie kommen erst beim Oeffnen (`GET /serien/{id}/folgen`, `TitelListe.folgen`).
// `GanzerKatalog` ist der Rueckfall fuer Server ohne `/serien`: alle Titel in Seiten zu 500, die App gruppiert selbst.
// Messung und Entscheidung: docs/offen.md, "Serien-Aufbau".

/// Ein geladener Katalog mit Messung
struct Katalog {
    /// Titel der Liste: beim ganzen Katalog alle, bei `SerienKatalog` die Filme (Folgen kommen beim Oeffnen dazu)
    var titel: [TitelKurz]
    /// Serien vom Server (nil: eigene Gruppierung)
    var serien: [FilmhortProtokoll.Serie]? = nil
    var gruppiert: [MediathekEintrag]
    var gesamt: Int?
    var messung: KatalogMessung
}

/// Wie lange Laden und Gruppieren dauerten (fuer `ansicht_lesen` und das Log "KATALOG …")
struct KatalogMessung: Equatable {
    var quelle: String
    var titel = 0
    var seiten = 0
    /// Netz und JSON zusammen, alle Seiten
    var ladenMs = 0.0
    var gruppierenMs = 0.0
    /// Zwischenspeicher auf der Platte: lesen bzw. schreiben
    var platteMs = 0.0

    var text: String {
        String(format: "%@: %d Titel, %d Seiten, laden %.0f ms, gruppieren %.1f ms, Platte %.1f ms",
               quelle, titel, seiten, ladenMs, gruppierenMs, platteMs)
    }
}

/// Woher der Katalog kommt
@MainActor
protocol KatalogQuelle {
    var name: String { get }
    func laden(_ server: ServerVerbindung) async throws -> Katalog
}

/// Alle Titel seitenweise, Serien in der App gruppiert (bis der Server `GET /serien` hat)
struct GanzerKatalog: KatalogQuelle {
    var seitengroesse = 500
    var hoechstensSeiten = 20
    var name: String { "ganz" }

    func laden(_ server: ServerVerbindung) async throws -> Katalog {
        let uhr = ContinuousClock()
        let t0 = uhr.now
        var s = try await server.titelSeite(suche: "", nach: nil, grenze: seitengroesse)
        var alle = s.eintraege, seiten = 1, vorher: Cursor?
        // Nie in eine Abfrageschleife: hoechstens 20 Seiten, und eine leere Seite oder derselbe Cursor noch einmal beendet
        while let w = s.weiter, w != vorher, !s.eintraege.isEmpty, seiten < hoechstensSeiten {
            try Task.checkCancellation()
            vorher = w
            s = try await server.titelSeite(suche: "", nach: w, grenze: seitengroesse)
            alle += s.eintraege
            seiten += 1
        }
        let t1 = uhr.now
        let g = MediathekEintrag.gruppiere(alle)
        let t2 = uhr.now
        let m = KatalogMessung(quelle: name, titel: alle.count, seiten: seiten, ladenMs: Self.ms(t1 - t0), gruppierenMs: Self.ms(t2 - t1))
        return Katalog(titel: alle, gruppiert: g, gesamt: s.gesamt ?? alle.count, messung: m)
    }


    nonisolated static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
}

/// Serien ueber `GET /serien`, dazu die Filme (`GET /titel?art=film`); ohne `/serien` (404) der ganze Katalog
struct SerienKatalog: KatalogQuelle {
    var seitengroesse = 500
    var hoechstensSeiten = 20
    var name: String { "serien" }

    func laden(_ server: ServerVerbindung) async throws -> Katalog {
        let uhr = ContinuousClock()
        let t0 = uhr.now
        var serien: [FilmhortProtokoll.Serie] = [], seiten = 0
        do {
            var nach: Cursor?
            repeat {
                let l = try await server.serienSeite(nach: nach)
                serien += l.eintraege
                seiten += 1
                nach = l.eintraege.isEmpty || l.weiter == nach ? nil : l.weiter
            } while nach != nil && seiten < hoechstensSeiten
        } catch let f as SteuerFehler where f.status == 404 {
            var k = try await GanzerKatalog(seitengroesse: seitengroesse, hoechstensSeiten: hoechstensSeiten).laden(server)
            k.messung.quelle = "ganz (Server ohne /serien)"
            return k
        }
        var s = try await server.titelSeite(suche: "", nach: nil, grenze: seitengroesse, art: .film)
        var filme = s.eintraege
        seiten += 1
        var vorher: Cursor?
        while let w = s.weiter, w != vorher, !s.eintraege.isEmpty, seiten < hoechstensSeiten * 2 {
            try Task.checkCancellation()
            vorher = w
            s = try await server.titelSeite(suche: "", nach: w, grenze: seitengroesse, art: .film)
            filme += s.eintraege
            seiten += 1
        }
        let t1 = uhr.now
        let g = Self.gruppiere(filme: filme, serien: serien)
        let t2 = uhr.now
        let folgen = serien.reduce(0) { $0 + $1.folgen }
        let m = KatalogMessung(quelle: name, titel: filme.count + folgen, seiten: seiten, ladenMs: GanzerKatalog.ms(t1 - t0),
                               gruppierenMs: GanzerKatalog.ms(t2 - t1))
        return Katalog(titel: filme, serien: serien, gruppiert: g, gesamt: filme.count + folgen, messung: m)
    }

    /// Filme und Serien nach Name (wie die Liste des Servers), Serien ohne Folgen bis zum Oeffnen
    nonisolated static func gruppiere(filme: [TitelKurz], serien: [FilmhortProtokoll.Serie]) -> [MediathekEintrag] {
        var r = filme.map { MediathekEintrag.titel($0) }
        r += serien.map { .serie(Serie(id: Serie.schluessel($0), titel: $0.titel, folgen: [], server: $0)) }
        return r.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Der zuletzt geladene Katalog eines Servers auf der Platte (Caches/Katalog/<Server>.json): die Mediathek steht beim
/// Start sofort da und wird im Hintergrund aufgefrischt. Gespeichert wird die Titelliste; die Gruppierung wird daraus
/// neu gebildet (wenige Millisekunden, siehe Messung), so bleibt das Format das des Protokolls.
struct KatalogPlatte {
    let datei: URL

    init(server: String) {
        let basis = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let s = server.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        datei = basis.appending(path: "Katalog").appending(path: String(s) + ".json")
    }

    private struct Inhalt: Codable {
        var titel: [TitelKurz]
        var serien: [FilmhortProtokoll.Serie]?
        var gesamt: Int?
        var stand: Date
    }

    func lesen() async -> Katalog? {
        let datei = datei
        return await Task.detached(priority: .userInitiated) { () -> Katalog? in
            let uhr = ContinuousClock()
            let t0 = uhr.now
            guard let d = try? Data(contentsOf: datei), let i = try? JSONDecoder().decode(Inhalt.self, from: d) else { return nil }
            let t1 = uhr.now
            let g = i.serien.map { SerienKatalog.gruppiere(filme: i.titel, serien: $0) } ?? MediathekEintrag.gruppiere(i.titel)
            let t2 = uhr.now
            let m = KatalogMessung(quelle: "Platte", titel: i.titel.count, seiten: 0, gruppierenMs: GanzerKatalog.ms(t2 - t1),
                                   platteMs: GanzerKatalog.ms(t1 - t0))
            return Katalog(titel: i.titel, serien: i.serien, gruppiert: g, gesamt: i.gesamt, messung: m)
        }.value
    }

    /// Schreibt im Hintergrund; Ergebnis: Dauer in ms (oder nil bei Fehler)
    func schreiben(_ k: Katalog) async -> Double? {
        let datei = datei, inhalt = Inhalt(titel: k.titel, serien: k.serien, gesamt: k.gesamt, stand: Date())
        return await Task.detached(priority: .utility) { () -> Double? in
            let uhr = ContinuousClock()
            let t0 = uhr.now
            do {
                try FileManager.default.createDirectory(at: datei.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(inhalt).write(to: datei, options: .atomic)
            } catch { return nil }
            return GanzerKatalog.ms(uhr.now - t0)
        }.value
    }

    func loeschen() {
        try? FileManager.default.removeItem(at: datei)
    }
}
