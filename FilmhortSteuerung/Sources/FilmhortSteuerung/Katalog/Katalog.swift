import FilmhortMCP
import FilmhortProtokoll
import Foundation

/// Was der Dienst ueber sich selbst sagt (fuer `geraet_info`).
public struct DienstAuskunft: Sendable, Equatable, Codable {
    public var version: String
    public var mcp: [String]
    public var api: [String]
    public var fingerabdruck: String?
    public var lan: Bool
    public var bonjour: String?

    public init(version: String, mcp: [String], api: [String], fingerabdruck: String?, lan: Bool, bonjour: String?) {
        self.version = version
        self.mcp = mcp
        self.api = api
        self.fingerabdruck = fingerabdruck
        self.lan = lan
        self.bonjour = bonjour
    }
}

/// Der Werkzeug-Katalog: einzige Quelle fuer `tools/list`, die REST-Routen und die OpenAPI-Beschreibung.
public struct SteuerKatalog: Sendable {
    public static let maxWerkzeuge = 100
    public static let maxNamenslaenge = 63

    public let werkzeuge: [Steuerwerkzeug]

    public init(werkzeuge: [Steuerwerkzeug]) { self.werkzeuge = werkzeuge }

    public func werkzeug(_ name: String) -> Steuerwerkzeug? { werkzeuge.first { $0.name == name } }

    /// Werkzeug und Pfadparameter zu einer REST-Anfrage (Pfad ohne `/api/v1`). `nil` = Pfad unbekannt;
    /// leere Liste in `methoden` = Pfad bekannt, Methode nicht.
    func route(_ methode: String, _ pfad: String) -> (Steuerwerkzeug, [String: String])? {
        for w in werkzeuge where w.route.methode == methode {
            if let p = w.route.passt(pfad) { return (w, p) }
        }
        return nil
    }

    func methoden(fuer pfad: String) -> [String] {
        werkzeuge.filter { $0.route.passt(pfad) != nil }.map(\.route.methode)
    }

    /// Die Werkzeuge fuer den MCP-Kern.
    public var mcpWerkzeuge: [Werkzeug] { werkzeuge.map(\.mcp) }
}

extension SteuerKatalog {
    /// Der Katalog der App.
    public static func app(_ app: any AppSteuerung, zugaenge: Zugangsliste, kopplung: Kopplung,
                           auskunft: @escaping @Sendable () async -> DienstAuskunft,
                           steuerEinstellungen: @escaping @Sendable () async -> [Einstellung]) -> SteuerKatalog {
        typealias S = Schemas
        let zustandsText: @Sendable (Wiedergabezustand) -> String = { z in
            var t = z.status.rawValue
            if let p = z.position { t += " bei \(uhr(p))" }
            if let d = z.dauer, d > 0 { t += " von \(uhr(d))" }
            if let a = z.audioSpur { t += ", Tonspur \(a)" }
            if let m = z.meldung { t += ": \(m)" }
            return t
        }
        var w: [Steuerwerkzeug] = []

        // MARK: Wiedergabe

        w.append(Steuerwerkzeug(
            name: "zustand_lesen", titel: "Wiedergabezustand lesen",
            beschreibung: "Was gerade laeuft: Status (leer, laedt, spielt, pausiert, beendet, fehler), Position und Dauer in Sekunden, gewaehlte Tonspur. Form wie Wiedergabezustand im Mediathek-Protokoll; der Text nennt zusaetzlich den eigenen Tonweg, wenn Dolby Digital selbst dekodiert wird (app.ton_pcm, -ton-pcm; Einzelheiten unter ton_pcm in diagnose_lesen).",
            stufe: .lesen, ausgabe: S.wiedergabezustand, route: Route("GET", "/zustand")
        ) { _ in
            let z = await app.zustand()
            let ton = await app.eigenerTonweg().map { " · " + $0 } ?? ""
            return try ergebnis(z, zustandsText(z) + ton)
        })

        w.append(Steuerwerkzeug(
            name: "wiedergabe_starten", titel: "Wiedergabe starten",
            beschreibung: "Startet genau eine Quelle: adresse (Datei, http(s)-URL, .mpls oder Blu-ray-Ordner, per HTTP mit / am Ende), titel_id (Titel vom verbundenen Server, siehe suche) oder playlist (mehrere Adressen nacheinander). Kehrt zurueck, wenn die Quelle offen ist. Ist der Server mit titel_id (noch) nicht erreichbar, etwa kurz nach dem Start der App, wartet es bis 20 s und antwortet sonst 503 server_nicht_verbunden mit Retry-After.",
            stufe: .interaktion,
            eingabe: S.objekt([
                "adresse": S.text("Datei-Pfad, file://, http(s)://, .mpls oder Blu-ray-Ordner"),
                "titel_id": S.text("Titel-ID vom Server (aus suche)"),
                "datei_id": S.text("Bestimmte Fassung des Titels, sonst handelt die App aus"),
                "playlist": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": 500,
                             "description": "Adressen, nacheinander abgespielt"],
                "position": S.zahl("Startposition in Sekunden, Standard 0", min: 0),
                "audio_spur": S.ganz("Tonspur (Nummer aus spuren_auflisten)", min: 0),
                "audio_sprache": S.text("Bevorzugte Tonsprache (de, deu, ger, en-US …), wenn audio_spur fehlt"),
                "autoplay": S.bool("Sofort abspielen (Standard true), sonst pausiert offen"),
            ]),
            ausgabe: S.wiedergabezustand, route: Route("POST", "/wiedergabe"), frist: .seconds(60)
        ) { a in
            let quellen = [a["adresse"] != nil, a["titel_id"] != nil, a["playlist"] != nil].filter { $0 }.count
            guard quellen == 1 else { throw WerkzeugFehler("Genau eine Quelle angeben: adresse, titel_id oder playlist.") }
            let quelle: Wiedergabeauftrag.Quelle
            if let s = a["adresse"]?.text {
                quelle = .adresse(s)
            } else if let t = a["titel_id"]?.text {
                quelle = .titel(id: t, datei: a["datei_id"]?.text)
            } else {
                quelle = .playlist(a["playlist"]?.liste?.compactMap(\.text) ?? [])
            }
            let auftrag = Wiedergabeauftrag(quelle: quelle, position: a["position"]?.zahl, audioSpur: a["audio_spur"]?.ganz,
                                            audioSprache: a["audio_sprache"]?.text, autoplay: a["autoplay"]?.bool ?? true)
            let z = try await app.starte(auftrag)
            return try ergebnis(z, "Gestartet: " + zustandsText(z))
        })

        w.append(Steuerwerkzeug(
            name: "wiedergabe_steuern", titel: "Wiedergabe steuern",
            beschreibung: "Ein Steuerbefehl wie am Server (POST /geraete/{id}/befehle): pause, weiter (abspielen), stopp (schliessen), springen (position), relativ (sekunden, spulen), kapitel (Nummer), audio_spur (spur), untertitel (spur, ohne = aus), lautstaerke (wert 0..1). Liefert Quittung und neuen Zustand.",
            stufe: .interaktion, eingabe: S.steuerbefehl,
            ausgabe: S.ausgabe(["quittung": S.befehlQuittung, "zustand": S.wiedergabezustand], pflicht: ["quittung", "zustand"]),
            route: Route("POST", "/befehle"), frist: .seconds(30)
        ) { a in
            let befehl = try lies(a, Steuerbefehl.self)
            guard befehl.befehl.istBekannt else {
                throw WerkzeugFehler("Unbekannter Befehl \(befehl.befehl.rawValue); erlaubt: \(Befehl.bekannt.map(\.rawValue).joined(separator: ", "))")
            }
            let z = try await app.steuere(befehl)
            let geraet = await app.geraet()
            let q = BefehlQuittung(befehlId: "bef-" + Zufall.hex(4), geraetId: geraet.id, zugestelltAm: Zeit.text(Date()))
            return try ergebnis(Ausgefuehrt(quittung: q, zustand: z), "\(befehl.befehl.rawValue): " + zustandsText(z))
        })

        w.append(Steuerwerkzeug(
            name: "wiedergabe_geschwindigkeit", titel: "Geschwindigkeit setzen",
            beschreibung: "Wiedergaberate von 0,75 bis 2 (1 = normal), die Tonhoehe bleibt (Time-Stretching des Ton-Renderers). Gilt bis zur naechsten Aenderung, auch nach Pause und Spulen; die Oberflaeche bietet 0,75, 1, 1,25, 1,5, 1,75 und 2.",
            stufe: .interaktion,
            eingabe: S.objekt(["rate": S.zahl("0,75 bis 2", min: 0.75, max: 2)], pflicht: ["rate"]),
            ausgabe: S.ausgabe(["rate": S.zahl(), "zustand": S.wiedergabezustand], pflicht: ["rate", "zustand"]),
            route: Route("POST", "/geschwindigkeit"), idempotent: true
        ) { a in
            guard let r = a["rate"]?.zahl else { throw WerkzeugFehler("rate fehlt") }
            let z = try await app.setzeGeschwindigkeit(r)
            let ist = await app.geschwindigkeit()
            return WerkzeugErgebnis(struktur: ["rate": .zahl(ist), "zustand": try JSONWert.aus(z)], text: "Rate \(ist)x: " + zustandsText(z))
        })

        w.append(Steuerwerkzeug(
            name: "tonspur_waehlen", titel: "Tonspur waehlen",
            beschreibung: "Waehlt eine Tonspur nach Nummer (spuren_auflisten) oder Sprache (de, deu, ger, en-US …; die erste abspielbare, Standardspur zuerst). Abspielbar sind AC-3, E-AC-3, AAC, LPCM, DTS (Kern) und TrueHD mit AC-3-Kern; andere Spuren: Fehler nicht_unterstuetzt.",
            stufe: .interaktion,
            eingabe: S.objekt(["spur": S.ganz("Nummer aus spuren_auflisten", min: 0), "sprache": S.text("Sprachcode")]),
            ausgabe: S.ausgabe(["spur": S.spur, "zustand": S.wiedergabezustand], pflicht: ["spur", "zustand"]),
            route: Route("POST", "/tonspur"), idempotent: true
        ) { a in
            let s = try await waehle(app, art: "audio", spur: a["spur"]?.ganz, sprache: a["sprache"]?.text)
            guard let s else { throw WerkzeugFehler("spur oder sprache angeben.") }
            let z = try await app.steuere(Steuerbefehl(befehl: .audioSpur, spur: s.nummer))
            let jetzt = await app.spuren().first { $0.nummer == s.nummer } ?? s
            return WerkzeugErgebnis(struktur: ["spur": try JSONWert.aus(jetzt), "zustand": try JSONWert.aus(z)],
                                    text: "Tonspur \(s.nummer): \(s.codec) \(s.sprache)")
        })

        w.append(Steuerwerkzeug(
            name: "winkel_waehlen", titel: "Winkel waehlen",
            beschreibung: "Winkel der laufenden Wiedergabe (Blu-ray mit Winkeln im PlayItem, DVD mit Winkelblock): ohne winkel nur lesen, mit winkel (ab 1) wechseln, die Wiedergabe laeuft an derselben Stelle weiter (Spuren und Kapitel bleiben). Die Wiedergabe beginnt immer mit Winkel 1. Ohne Wiedergabe 409 nichts_offen, bei einem Winkel 409 keine_winkel, ausserhalb 400 ungueltige_anfrage. Liefert winkel, winkel_anzahl und fehler (letzter Wechsel).",
            stufe: .interaktion,
            eingabe: S.objekt(["winkel": S.ganz("Winkel ab 1; weglassen: nur lesen", min: 1)]),
            ausgabe: S.ausgabe(["winkel": S.ganz(), "winkel_anzahl": S.ganz(), "fehler": ["type": ["string", "null"]]],
                               pflicht: ["winkel", "winkel_anzahl"]),
            route: Route("PUT", "/winkel"), idempotent: true
        ) { a in
            let s = try await app.waehleWinkel(a["winkel"]?.ganz)
            return WerkzeugErgebnis(struktur: s, text: "Winkel \(s["winkel"]?.ganz ?? 1) von \(s["winkel_anzahl"]?.ganz ?? 1)")
        })

        w.append(Steuerwerkzeug(
            name: "taste_druecken", titel: "Taste druecken",
            beschreibung: "Eine Taste der Wiedergabe wie an der Tastatur des Mac oder iPad (Menue Wiedergabe): leertaste (Pause/Abspielen), links/rechts (Spulschritt app.spulschritt), hoch/runter (Lautstaerke in Zehnteln), f (Vollbild, nur Mac), escape (Liste zu, Vollbild verlassen, dann Wiedergabe beenden), s (naechste Untertitelspur oder aus), a (naechste Tonspur), i (Diagnose-HUD fuer diesen Start). Nur in der Wiedergabe (409 nichts_offen); am Mac f und escape auch ohne (Vollbild des Fensters; escape ohne Vollbild 409). tvOS (seit Build 12): leertaste, links, rechts, i wie oben; escape wie die Menue-Taste (Karte, Liste, Wiedergabe beenden, sonst ein Schritt zurueck, auch ohne Wiedergabe); hoch, runter, f, s, a 409 nicht_unterstuetzt. Liefert taste, wirkung und den Stand danach (lautstaerke, ton, untertitel, vollbild, hud).",
            stufe: .interaktion,
            eingabe: S.objekt(["taste": S.text("Taste", aufzaehlung: ["leertaste", "links", "rechts", "hoch", "runter", "f", "escape", "s", "a", "i"])],
                              pflicht: ["taste"]),
            ausgabe: S.ausgabe(["taste": S.text(), "wirkung": S.text()], pflicht: ["taste", "wirkung"]),
            route: Route("POST", "/taste")
        ) { a in
            guard let t = a["taste"]?.text else { throw SteuerFehler("ungueltige_anfrage", "taste fehlt.", status: 400) }
            let s = try await app.drueckeTaste(t)
            return WerkzeugErgebnis(struktur: s, text: "\(t): \(s["wirkung"]?.text ?? "-")")
        })

        w.append(Steuerwerkzeug(
            name: "untertitel_waehlen", titel: "Untertitel waehlen",
            beschreibung: "Waehlt Untertitel nach Nummer oder Sprache, oder schaltet sie aus (ohne spur und sprache, oder aus: true). Text-Untertitel (SRT, ASS als Text) werden angezeigt; Bild-Untertitel (PGS) nur, wenn spuren_auflisten sie als abspielbar fuehrt, sonst Fehler nicht_unterstuetzt. Untertiteldateien neben dem Film (quelle datei, Spur ab 10001) holt die App bei der Wahl vom Server. Nach Sprache: Standardspur zuerst, dann nicht erzwungene, Spuren der Datei vor Untertiteldateien.",
            stufe: .interaktion,
            eingabe: S.objekt(["spur": S.ganz("Nummer aus spuren_auflisten", min: 0), "sprache": S.text("Sprachcode"),
                               "aus": S.bool("Untertitel aus")]),
            ausgabe: S.ausgabe(["spur": ["anyOf": [S.spur, ["type": "null"]]], "zustand": S.wiedergabezustand], pflicht: ["zustand"]),
            route: Route("POST", "/untertitel"), idempotent: true
        ) { a in
            let s = a["aus"]?.bool == true ? nil : try await waehle(app, art: "untertitel", spur: a["spur"]?.ganz, sprache: a["sprache"]?.text)
            let z = try await app.steuere(Steuerbefehl(befehl: .untertitel, spur: s?.nummer))
            var spur: JSONWert = .null
            if let s { spur = try JSONWert.aus(await app.spuren().first { $0.nummer == s.nummer } ?? s) }
            return WerkzeugErgebnis(struktur: ["spur": spur, "zustand": try JSONWert.aus(z)],
                                    text: s.map { "Untertitel \($0.nummer): \($0.codec) \($0.sprache)" } ?? "Untertitel aus")
        })

        w.append(Steuerwerkzeug(
            name: "glaettung_lesen", titel: "Bewegungsglaettung lesen",
            beschreibung: "Bewegungsglaettung (Zwischenbilder auf 50/59,94 fps): Wunsch (Standard automatisch), fuer die laufende Wiedergabe gewaehlter Modus mit Grund, tatsaechlich aktiver Modus, Ruhe nach einem Rueckfall, die auf diesem Geraet verfuegbaren Modi und die Glaettungsprobe (ms je Bildpaar je Modus und 1080p/2160p).",
            stufe: .lesen, ausgabe: S.glaettung, route: Route("GET", "/glaettung")
        ) { _ in
            let g = await app.glaettung()
            return try ergebnis(g, "Glaettung \(g.modus), aktiv \(g.aktiv)\(g.problem.map { " (\($0))" } ?? "")")
        })

        w.append(Steuerwerkzeug(
            name: "glaettung_setzen", titel: "Bewegungsglaettung setzen",
            beschreibung: "Expertenwahl (in der App unter Diagnose): automatisch (Standard; die App waehlt je Wiedergabe nach Geraet, Glaettungsprobe und Quelle), aus, niedrigeLatenz (VideoToolbox-Zwischenbilder mit wenig Verzoegerung) oder hoheQualitaet (Bildratenwandlung, nicht auf tvOS). Ein Wechsel waehrend der Wiedergabe setzt an der aktuellen Stelle neu auf, wenn sich der Modus aendert. Nicht verfuegbare Modi: Fehler nicht_unterstuetzt (siehe glaettung_lesen.verfuegbar).",
            stufe: .interaktion,
            eingabe: S.objekt(["modus": S.text(aufzaehlung: GlaettungsStand.wuensche)], pflicht: ["modus"]),
            ausgabe: S.glaettung, route: Route("POST", "/glaettung"), idempotent: true
        ) { a in
            guard let m = a["modus"]?.text, GlaettungsStand.wuensche.contains(m) else {
                throw WerkzeugFehler("modus: \(GlaettungsStand.wuensche.joined(separator: ", ")).")
            }
            let g = try await app.setzeGlaettung(m)
            return try ergebnis(g, "Glaettung \(g.modus), aktiv \(g.aktiv)\(g.problem.map { " (\($0))" } ?? "")")
        })

        w.append(Steuerwerkzeug(
            name: "glaettung_umschalten", titel: "Glaettung A/B vergleichen",
            beschreibung: "Nur Testbetrieb (Debug, Release-Test), fuer die Sichtpruefung: schaltet waehrend der Wiedergabe die Zwischenbilder aus bzw. wieder an, ohne Neustart und ohne die Anzeige umzuschalten (Quellbilder zu ihrer Zeit, wie die Ruhe), und blendet Zustand und Zahlen 3 s ueber dem Bild ein. Dasselbe wie Taste G (Mac, iPad mit Tastatur), Dreifachtipp (iPad, iPhone) und Play/Pause 2 s halten (Apple TV). Gilt fuer die laufende Datei, auch ueber Spulen; das naechste Oeffnen beginnt mit Zwischenbildern. Antwort: aus, modus, arbeitsgroesse, prozessor_ms (gleitend) und prozessor_ms_mittel, ausgabe_bilder_s, quelle_bilder_s, ruht, problem, umschaltungen, einblendung. Ohne Wiedergabe nichts_offen, ohne laufende Glaettung nicht_moeglich, im Release nur_testbetrieb.",
            stufe: .interaktion, ausgabe: S.glaettungVergleich, route: Route("POST", "/glaettung/umschalten")
        ) { _ in
            let v = try await app.glaettungUmschalten()
            return try ergebnis(v, v.einblendung)
        })

        w.append(Steuerwerkzeug(
            name: "spuren_auflisten", titel: "Spuren auflisten",
            beschreibung: "Video-, Ton- und Untertitelspuren der offenen Quelle mit Nummer, Codec, Sprache, ob abspielbar und ob gewaehlt.",
            stufe: .lesen, ausgabe: S.ausgabe(["spuren": S.liste(S.spur)], pflicht: ["spuren"]), route: Route("GET", "/spuren")
        ) { _ in
            let s = await app.spuren()
            return try ergebnis(["spuren": s], "\(s.count) Spuren")
        })

        w.append(Steuerwerkzeug(
            name: "kapitel_auflisten", titel: "Kapitel auflisten",
            beschreibung: "Kapitel der offenen Quelle (Nummer 1-basiert, Start und Ende in Sekunden). Springen mit wiedergabe_steuern befehl kapitel.",
            stufe: .lesen, ausgabe: S.ausgabe(["kapitel": S.liste(S.kapitel)], pflicht: ["kapitel"]), route: Route("GET", "/kapitel")
        ) { _ in
            let k = await app.kapitel()
            return try ergebnis(["kapitel": k], "\(k.count) Kapitel")
        })

        w.append(Steuerwerkzeug(
            name: "warteschlange_lesen", titel: "Warteschlange lesen",
            beschreibung: "Adressen, die nach der laufenden Quelle noch kommen (aus wiedergabe_starten mit playlist).",
            stufe: .lesen, ausgabe: S.ausgabe(["eintraege": S.liste(S.text())], pflicht: ["eintraege"]), route: Route("GET", "/warteschlange")
        ) { _ in
            let l = await app.warteschlange()
            return try ergebnis(["eintraege": l], "\(l.count) Eintraege")
        })

        w.append(Steuerwerkzeug(
            name: "diagnose_lesen", titel: "Diagnose der Engine lesen",
            beschreibung: "Zahlen der Wiedergabe-Engine: Zustand, Zeit, Rate, eingereihte und verworfene Bilder/Rahmen, Renderer-Status, angezeigtes Pixelformat, Farbangaben, Lesezugriffe. Unter anzeige der aktive Anzeigemodus: Aufloesung, gemessene Bildrate des Ausgangs (gemessen_hz), HDR aktiv (EDR-Spielraum), die gesetzten Anzeigekriterien (Bildrate, Dynamik), auf tvOS Umschaltung laeuft, Anpassen erlaubt und Zahl der Umschaltungen. Unter oberflaeche die Fluessigkeit beim Rollen der Mediathek (CADisplayLink): verpasste Takte je Sekunde, laengster Ruckler in ms, Ruckelzeit in ms/s, gesamt seit dem Start und fuer den letzten Rollvorgang. Unter ton_pcm der eigene Tonweg fuer Dolby Digital: aktiv (gilt fuer das naechste Oeffnen), quelle (einstellung, startargument, umgebung, aus), einstellung, startargument, umgebung; audioFormat nennt, was gerade laeuft. Unter kadenz die Zahlen zum Ruckeln: anzeige_hz, inhalt_bilder_s, ausgabe_bilder_s (50 nach dem Deinterlacing, Zielrate der Glaettung), ziel_hz, anzeige_folgt_ausgabe (Bildrate anpassen stimmt mit der aktuellen Ausgaberate ab, auch nachdem die Glaettung waehrend der Wiedergabe umgeschaltet wurde), verworfen_bilder_s, streuung_ms, muster (Takte je Bild), zeilensprung und Verfahren; die Kadenz misst das HUD (diagnose_anzeige_setzen an), sonst messung aus. Unter bildrate_anpassen Einstellung, Ziel, Grund und ob die Anzeige ein Vielfaches ist (passt); unter glaettung_zahlen (solange die Glaettung gewuenscht ist; nach dem Abschalten die letzten Zahlen mit wandler_aktiv false), wiedergabestart (je Oeffnen und Spulen: bereit_ms, aufsetzen[] mit wandler_ms, einrichten_ms und wandler_parallel (der Wandler wurde neben dem Vorrat eingerichtet), spulen_ms, vorrat_ms, erstes_bild_ms, spielen_ms, gezeigt_ms und mit Glaettung zwischenbild_gezeigt_ms und anlauf; der letzte auch als glaettung_zahlen.start; vorgewaermt: Prozessor-Konfigurationen, die die Detailseite fuer die Fassungen vorgewaermt hat, mit Dauer) die Schnitterkennung: schnitte_erkannt, helligkeitsspruenge, nachlauf, interpoliert, wiederholt (Ausgabebilder, die an einem Schnitt das alte Bild zeigen statt eines Mischbildes), letzter_schnitt_s, signatur_us und signatur_us_max (Rechenzeit je Bild), Latenzgrenze (uebersprungene_paare und _bilder, aufhol_phasen, prozessor_ms_mittel/_max/_schaetzung, latenz_ms_mittel, vorsprung_ms_letzter/_min), verlauf (je 10 s: paare, interpoliert, uebersprungen, prozessor_ms, latenz_ms, signatur_us, vorsprung_ms_min, Warteschlangen, speicher_mb), dazu sicherheitsnetz: modus (abschalten oder melden), urteil (anlauf, beobachtet, wuerde_abschalten, abgeschaltet), meldungen, renderer_verworfen und renderer_zaehler (das Mass: vom Renderer verworfene Bilder), anlauf_grund, zu_spaet_im_anlauf (nicht gewertet), fenster_zu_spaet und fenster_ausgegeben, Pipeline-Latenz beim Einreihen (pipeline_spaet_eingereiht, pipeline_spaet_ueber_ein_bild, pipeline_verspaetung_ms_mittel/_max, pipeline_vorsprung_ms_mittel/_min), hoechster_anteil, Grenzen und grund; unter zeilensprung die Zahlen des Deinterlacings. Unter speicher.bereiche der Speicher des Prozesses je Bereich, auch ohne Glaettung: footprint_mb, intern_mb, komprimiert_mb, grafik_mb, medien_mb, neural_mb, purgeable_mb (nicht fluechtig: zaehlt im footprint, liegt aber teils schon in intern_mb oder grafik_mb, nicht addieren), purgeable_fluechtig_mb (zaehlt nicht) und regionen nach Tag (malloc, iosurface, ioaccelerator, coremedia, ...) mit mb (schmutzig) und resident_mb; mit Glaettung dasselbe unter glaettung_zahlen.speicher, dort mit halter, pools (lebende Flaechen, frei, neu) und pools_geleert. tonProblem nennt, warum die Wiedergabe ohne Ton laeuft (antwortet_nicht: Ausgabegeraet ohne IO-Zyklus auch nach der Neuwahl; steht_wiederholt: Takt stand dreimal), tonGeraetPruefungen die letzten Pruefungen des Ausgabegeraets (Anlass: Befund, Geraet, Samples im Fenster, Dauer). tonAus nennt, dass die Wiedergabe ohne Ton laeuft (Text des Grundes, im Testbetrieb \"Ton aus (Testbetrieb)\"); ton_aus den Testbetrieb ohne Ton (nur Debug und Release-Test, -ton aus oder app.ton_aus): testbetrieb, quelle (startargument, einstellung, umgebung fuer ENGINE_TON_AUS=1, aus), text. Unter hoertest (Lauf AM) der Tonweg (dts_kern, dolby_system, dolby_selbst, system), Unterlaeufe, spaet, geleert, verworfen, Spruenge, Eingriffe der letzten 60 s je Art, ruhig_s seit Start oder Sprung, pruefung je Punkt (null: noch keine Minute ruhig) und zahlen_gut. Fuer Fehlersuche ohne Bildschirm.",
            stufe: .lesen, ausgabe: S.ausgabe(["state": S.text(), "time": S.zahl(), "duration": S.zahl(), "anzeige": S.objekt(["gemessen_hz": S.zahl("Bildrate des Ausgangs, gemessen"), "hdr_aktiv": S.bool(), "umschaltungen": S.ganz()], offen: true)], pflicht: ["state", "time"]),
            route: Route("GET", "/diagnose")
        ) { _ in
            let d = await app.diagnose()
            return WerkzeugErgebnis(struktur: d, text: "Engine: \(d["state"]?.text ?? "?") bei \(d["time"]?.zahl.map(uhr) ?? "?")")
        })

        // MARK: Oberflaeche

        w.append(Steuerwerkzeug(
            name: "ansicht_lesen", titel: "Ansicht lesen",
            beschreibung: "Welcher Bildschirm zu sehen ist, was eingeblendet ist und welche Elemente es gibt (mit IDs fuer ansicht_navigieren). Zahlen statt Bild.",
            stufe: .lesen, ausgabe: S.ansicht, route: Route("GET", "/ansicht")
        ) { _ in
            let v = await app.ansicht()
            return try ergebnis(v, "\(v.bildschirm), \(v.elemente.count) Elemente")
        })

        w.append(Steuerwerkzeug(
            name: "fokus_bewegen", titel: "Fokus bewegen",
            beschreibung: "Bewegt den Fokus um ein Element nach links, rechts, hoch oder runter: der Ersatz fuer die Pfeile der Fernbedienung (seit Build 12). tvOS: der Nachbar des fokussierten Elements unter den fokussierbaren Elementen der Fokus-Engine, dann ein Fokuswunsch; Mac und iPad: der Nachbar ueber die Rahmen der Elemente (ansicht_lesen rahmen), sonst nach der Reihenfolge der Elemente. Die Antwort sagt ehrlich, ob der Fokus ankam: richtung, vorher, fokus, bewegt, weg (fokus_engine, fokuswunsch, rahmen, reihenfolge), fokus_rahmen und hinweis. Echte Tasten der Fernbedienung sind das nicht (die gibt es nur von aussen).",
            stufe: .interaktion,
            eingabe: S.objekt(["richtung": S.text("Richtung", aufzaehlung: ["links", "rechts", "hoch", "runter"])], pflicht: ["richtung"]),
            ausgabe: S.ausgabe(["richtung": S.text(), "vorher": S.text("Element mit Fokus vorher"), "fokus": S.text("Element mit Fokus danach"),
                                "bewegt": S.bool("Der Fokus steht woanders als vorher"), "weg": S.text(), "hinweis": S.text(),
                                "fokus_rahmen": S.rahmen("Rechteck des Elements mit Fokus danach")],
                               pflicht: ["richtung", "bewegt"]),
            route: Route("POST", "/ansicht/fokus")
        ) { a in
            guard let r = a["richtung"]?.text else { throw SteuerFehler("ungueltige_anfrage", "richtung fehlt.", status: 400) }
            let s = try await app.bewegeFokus(r)
            return WerkzeugErgebnis(struktur: s, text: "Fokus \(r): \(s["fokus"]?.text ?? "-")\(s["bewegt"]?.bool == true ? "" : " (nicht bewegt)")\(s["hinweis"]?.text.map { "; \($0)" } ?? "")")
        })

        w.append(Steuerwerkzeug(
            name: "ansicht_navigieren", titel: "Ansicht fuehren",
            beschreibung: "Fuehrt die Oberflaeche wie ein Mensch. In dieser Reihenfolge: bildschirm (auswahl, server = Serverwahl und Verbinden, mediathek, wiedergabe, einstellungen, steuerung, auftraege, nicht_abspielbar, server_stand = Einstellungen > Server-Stand mit Quellen und Links (quelle_links:<id> klappt sie auf), server_wahl = gekoppelte Server mit Ampel, Wechseln und Entfernen, zurueck = einen Schritt zurueck), titel_id (Titel des Servers oeffnen), adresse (Adressfeld), suche (Mediathek), einblenden/ausblenden (bedienung, spuren), nachladen (naechste Seite), auswahl (Element hervorheben), fokus (tvOS: Fokus setzen), aktivieren (wie ein Klick). IDs aus ansicht_lesen. Liefert die neue Ansicht.",
            stufe: .interaktion,
            eingabe: S.objekt([
                "bildschirm": S.text(aufzaehlung: ["auswahl", "server", "mediathek", "wiedergabe", "einstellungen", "steuerung", "auftraege", "nicht_abspielbar", "server_stand", "server_wahl", "zurueck"]),
                "titel_id": S.text("Titel des Servers oeffnen (aus ansicht_lesen, suche oder Mediathek)"),
                "adresse": S.text("Text fuer das Adressfeld der Auswahl"),
                "suche": S.text("Suchtext der Mediathek, leer = alle"),
                "einblenden": S.liste(S.text(aufzaehlung: ["bedienung", "spuren", "kapitel"])),
                "ausblenden": S.liste(S.text(aufzaehlung: ["bedienung", "spuren", "kapitel"])),
                "nachladen": S.bool("Naechste Seite der Mediathek laden"),
                "auswahl": S.text("Element-ID hervorheben, ohne sie zu aktivieren"),
                "fokus": S.text("Element-ID fokussieren (tvOS: Fokus-Engine)"),
                "aktivieren": S.text("Element-ID aus ansicht_lesen"),
                "rollen": S.zahl("Mediathek-Raster gleichmaessig rollen (Messung; Mac, iPhone, iPad): Punkte je Sekunde, negativ nach oben, 0 haelt an. Kehrt sofort zurueck; Ende in diagnose_lesen mediathek_last.rollen"),
                "rollen_sekunden": S.zahl("Wie lange gerollt wird (Standard 10, hoechstens 120)"),
            ]),
            ausgabe: S.ansicht, route: Route("POST", "/ansicht"), frist: .seconds(30)
        ) { a in
            let n = try lies(a, Navigation.self)
            let v = try await app.navigiere(n)
            return try ergebnis(v, "Jetzt: \(v.bildschirm)\(v.fokus.map { ", Fokus \($0)" } ?? "")")
        })

        w.append(Steuerwerkzeug(
            name: "altersfreigabe_lesen", titel: "Altersfreigabe lesen",
            beschreibung: "Jugendschutz der App: stufe (hoechste FSK 0, 6, 12, 16, 18; null = aus), ohne_fsk_zeigen (Titel ohne bekannte FSK zeigen), pin_gesetzt, metadaten (Server kennt FSK), mit_fsk und frei (Titel des Servers mit FSK bzw. bis zur Grenze), ausgeblendet (Eintraege der Mediathek), entsperrt (mit PIN freigegebene Titel dieses Starts), pin_gesperrt_s nach Fehlversuchen. Titel ueber der Grenze sind in allen Listen und der Top Shelf ausgeblendet und direkt geoeffnet gesperrt.",
            stufe: .lesen,
            ausgabe: S.ausgabe(["stufe": ["type": ["integer", "null"]], "ohne_fsk_zeigen": S.bool(), "pin_gesetzt": S.bool(),
                                "metadaten": S.bool(), "mit_fsk": S.ganz(), "frei": S.ganz(), "ausgeblendet": S.ganz(),
                                "entsperrt": S.liste(S.text()), "pin_gesperrt_s": S.ganz(), "meldung": S.text()],
                               pflicht: ["stufe", "ohne_fsk_zeigen", "pin_gesetzt"]),
            route: Route("GET", "/altersfreigabe")
        ) { _ in
            let f = await app.altersfreigabe()
            return WerkzeugErgebnis(struktur: f, text: "Altersfreigabe: \(f["stufe"]?.ganz.map { "bis FSK \($0)" } ?? "aus")")
        })

        w.append(Steuerwerkzeug(
            name: "altersfreigabe_setzen", titel: "Altersfreigabe setzen",
            beschreibung: "Aendert den Jugendschutz, immer mit pin (sobald eine gesetzt ist): stufe (0, 6, 12, 16, 18), aus (true schaltet ab und loescht die PIN), ohne_fsk_zeigen, neue_pin (4 bis 8 Ziffern; fuer die erste Grenze noetig). Mit titel_id statt dessen: diesen gesperrten Titel fuer diesen Start freigeben. Falsche PIN 403 pin_falsch, nach 5 Fehlversuchen 429 pin_gesperrt (60 s, dann doppelt), ohne PIN 400 pin_noetig. Die Werte lassen sich nicht mit einstellungen_setzen aendern.",
            stufe: .interaktion, rolle: .verwalten,
            eingabe: S.objekt(["pin": S.text("PIN der Altersfreigabe"),
                               "stufe": S.ganz("Hoechste FSK-Stufe: 0, 6, 12, 16 oder 18", min: 0, max: 18),
                               "aus": S.bool("Altersfreigabe abschalten (loescht die PIN)"),
                               "ohne_fsk_zeigen": S.bool("Titel ohne bekannte FSK zeigen"),
                               "neue_pin": S.text("Neue PIN, 4 bis 8 Ziffern"),
                               "titel_id": S.text("Gesperrten Titel fuer diesen Start freigeben")]),
            ausgabe: S.ausgabe(["stufe": ["type": ["integer", "null"]], "ohne_fsk_zeigen": S.bool(), "pin_gesetzt": S.bool(),
                                "entsperrt": S.liste(S.text())], pflicht: ["stufe", "ohne_fsk_zeigen", "pin_gesetzt"]),
            route: Route("PUT", "/altersfreigabe"), idempotent: true, frist: .seconds(30)
        ) { a in
            if let t = a["titel_id"]?.text {
                guard let pin = a["pin"]?.text else { throw SteuerFehler("pin_falsch", "PIN fehlt.", status: 403) }
                let f = try await app.entsperreTitel(t, pin: pin)
                return WerkzeugErgebnis(struktur: f, text: "\(t) fuer diesen Start freigegeben")
            }
            let f = try await app.setzeAltersfreigabe(a)
            return WerkzeugErgebnis(struktur: f, text: "Altersfreigabe: \(f["stufe"]?.ganz.map { "bis FSK \($0)" } ?? "aus")")
        })

        w.append(Steuerwerkzeug(
            name: "profil_lesen", titel: "Profile lesen",
            beschreibung: "Profile am Server (GET /profile, aktives aus GET /ich): stand (da, nicht_unterstuetzt = Server ohne Profile, unbekannt, fehler), profile[] mit profil_id, name, farbe, symbol, fsk (Altersfreigabe des Profils, hat Vorrang vor der des Geraets), pin (Wechsel braucht die PIN), standard, aktiv; dazu aktiv (Profil dieses Geraets), karte (Profilwahl \"Wer schaut?\" offen), gewaehlt (in diesem Start gewaehlt), wechsel (Zahl der Wechsel). Laedt neu.",
            stufe: .lesen,
            ausgabe: S.ausgabe(["stand": S.text(aufzaehlung: ["da", "nicht_unterstuetzt", "unbekannt", "fehler"]),
                                "profile": S.liste(S.objekt(["profil_id": S.text(), "name": S.text(), "farbe": ["type": ["string", "null"]],
                                                             "symbol": ["type": ["string", "null"]], "fsk": ["type": ["integer", "null"]],
                                                             "pin": S.bool(), "standard": S.bool(), "aktiv": S.bool()])),
                                "aktiv": ["type": ["string", "null"]], "karte": S.bool(), "gewaehlt": S.bool()],
                               pflicht: ["stand", "profile", "aktiv"]),
            route: Route("GET", "/profil")
        ) { _ in
            let p = await app.profile()
            let aktiv = p["profile"]?.liste?.first { $0["aktiv"]?.bool == true }?["name"]?.text
            return WerkzeugErgebnis(struktur: p, text: aktiv.map { "Profil: \($0) (\(p["profile"]?.liste?.count ?? 0) Profile)" }
                ?? "Keine Profile (\(p["stand"]?.text ?? "-"))")
        })

        w.append(Steuerwerkzeug(
            name: "profil_waehlen", titel: "Profil waehlen",
            beschreibung: "Waehlt das Profil dieses Geraets (PATCH /ich mit profil_id): danach kommen Weiterschauen, Merkliste und Versatz vom Server fuer dieses Profil, die Altersfreigabe des Profils gilt. Profil mit PIN braucht pin (der Server prueft: 403 pin_falsch, nach 5 Fehlversuchen 429 pin_gesperrt). Ohne profil_id mit karte true: die Karte \"Wer schaut?\" zeigen. Server ohne Profile 409 keine_profile, unbekanntes Profil 404. Liefert den Stand wie profil_lesen.",
            stufe: .interaktion, rolle: .steuern,
            eingabe: S.objekt(["profil_id": S.text("Profil, etwa pro-2"), "pin": S.text("PIN des Profils, wenn es eine hat"),
                               "karte": S.bool("Karte \"Wer schaut?\" zeigen statt zu waehlen")]),
            ausgabe: S.ausgabe(["stand": S.text(), "profile": S.liste(S.objekt([:])), "aktiv": ["type": ["string", "null"]]],
                               pflicht: ["stand", "profile", "aktiv"]),
            route: Route("PUT", "/profil"), idempotent: true, frist: .seconds(30)
        ) { a in
            let p = try await app.waehleProfil(a["profil_id"]?.text, pin: a["pin"]?.text, karte: a["karte"]?.bool == true)
            let aktiv = p["profile"]?.liste?.first { $0["aktiv"]?.bool == true }?["name"]?.text
            return WerkzeugErgebnis(struktur: p, text: a["profil_id"] == nil ? "Profilwahl gezeigt" : "Profil: \(aktiv ?? "-")")
        })

        w.append(Steuerwerkzeug(
            name: "nicht_verfuegbar_lesen", titel: "Nicht abspielbare Titel lesen",
            beschreibung: "Titel, die der Server gerade nicht abspielen kann (GET /titel?verfuegbar=false), wie Einstellungen > Nicht abspielbar: stand (unbekannt, da, fehler), anzahl (gesamt laut Server), filter (false: Server kennt ?verfuegbar= nicht, dann nur die nicht verfuegbaren der ersten Seite), je_grund (Anzahl je verfuegbar_grund der geladenen), eintraege (titel_id, titel, jahr, grund: abbild_fehlt = Abbild verschoben, Fortschritt und Merkliste bleiben; wird_kopiert = Kopie laeuft, spaeter erneut; quelle_nicht_erreichbar = Mount weg; text wie auf dem Bildschirm), weitere (naechste Seite mit ansicht_navigieren aktivieren nicht_abspielbar_mehr), ausgeblendet (Altersfreigabe). Abspielen eines solchen Titels: 409 titel_nicht_verfuegbar mit dem Grund. Laedt neu.",
            stufe: .lesen,
            ausgabe: S.ausgabe(["stand": S.text(aufzaehlung: ["unbekannt", "da", "fehler"]), "anzahl": ["type": ["integer", "null"]],
                                "filter": S.bool(), "weitere": S.bool(), "je_grund": S.objekt([:], offen: true),
                                "eintraege": S.liste(S.objekt(["titel_id": S.text(), "titel": S.text(), "jahr": S.ganz(),
                                                               "grund": ["type": ["string", "null"]], "text": S.text()])),
                                "ausgeblendet": S.ganz(), "meldung": S.text()],
                               pflicht: ["stand", "anzahl", "eintraege"]),
            route: Route("GET", "/nicht-verfuegbar")
        ) { _ in
            let n = try await app.nichtVerfuegbar()
            let a = n["anzahl"]?.ganz.map(String.init) ?? "?"
            return WerkzeugErgebnis(struktur: n, text: "Nicht abspielbar: \(a) Titel")
        })

        w.append(Steuerwerkzeug(
            name: "verbindung_lesen", titel: "Verbindung zum Server lesen",
            beschreibung: "Server weg und wieder da: zustand (verbunden; getrennt = letzte Anfrage scheiterte, die Mediathek zeigt den letzten Stand mit der Leiste \"Server nicht erreichbar, versuche es wieder\"; pruefe = Probe laeuft), probe (Probenweg: /gesundheit ohne Token, Server ohne den Endpunkt /server; probenweg unbekannt, gesundheit, server; proben_je_weg), letzter_fehler, seit, naechster_versuch und naechster_versuch_in (Sekunden; Abstaende 2, 4, 8, 16, 32, 60 s, dann alle 60 s), versuche (Proben seit der Trennung), abgewiesen (Anfragen, die ohne Netz abgewiesen wurden: keine Schleifen), unterbrechungen, rueckkehr und letzte_dauer der letzten, fortschritt_ausstehend (Staende, die nach der Rueckkehr nachgemeldet werden), wiedergabe (Engine: verbindet, versuche, wiederverbunden, aufgegeben nach 60 s), bewegung (Datei am Server in Bewegung, 503 datei_in_bewegung: wartet, datei, antworten, naechster_versuch_in, frist 300 s, je Ausgang weiter = dieselbe Kennung liefert wieder, weg = 404 danach und zurueck zur Mediathek, aufgegeben; wege je Abruf stream, inhalt, untertitel, kapitel), neustart (Ankuendigung des Servers, Ereignis server.neustart_angekuendigt: zustand keiner, angekuendigt = Hinweis \"Server startet in n s neu\" ueber Wiedergabe und Mediathek, laeuft = Server startet neu, die Wiedergabe haelt die Stelle und verbindet neu; in_sekunden, um, version, grund, angekuendigt/abgesagt/wieder_da als Zaehler, letzte_dauer, strom = woher die Ereignisse kommen: geraet, eigen, aus), deprecation (Deprecation-Kopf des Servers je Methode und Pfad: alte Namen, anzahl). pruefen true: sofort proben (getrennt: statt nach Plan; verbunden: eine scheiternde Probe meldet die Trennung).",
            stufe: .lesen,
            eingabe: S.objekt(["pruefen": S.bool("Sofort proben (GET /gesundheit bzw. GET /server)")]),
            ausgabe: S.ausgabe(["zustand": S.text(aufzaehlung: ["verbunden", "getrennt", "pruefe"]), "letzter_fehler": ["type": ["string", "null"]],
                                "seit": ["type": ["string", "null"]], "naechster_versuch": ["type": ["string", "null"]],
                                "naechster_versuch_in": ["type": ["number", "null"]], "versuche": S.ganz(), "unterbrechungen": S.ganz(),
                                "abgewiesen": S.ganz(), "fortschritt_ausstehend": S.ganz(), "wiedergabe": S.objekt([:], offen: true)],
                               pflicht: ["zustand", "versuche"]),
            route: Route("GET", "/verbindung")
        ) { a in
            let v = try await app.verbindung(pruefen: a["pruefen"]?.bool == true)
            let z = v["zustand"]?.text ?? "?"
            let text = z == "verbunden" ? "Server verbunden" : "Server \(z), naechster Versuch in \(v["naechster_versuch_in"]?.zahl.map { String(format: "%.0f", $0) } ?? "-") s"
            return WerkzeugErgebnis(struktur: v, text: text)
        })

        w.append(Steuerwerkzeug(
            name: "server_lesen", titel: "Stand des Servers lesen",
            beschreibung: "Wie Einstellungen > Server-Stand (GET /server): name, version und software des Servers, protokoll, ampel der Last (ruhig, belastet ab iowait 20 % oder Load je Kern 1, ueberlastet ab iowait 40 %, Load je Kern 2 oder Katalog 3 s; unbekannt ohne last) mit ampel_grund, last (Text) und last_werte (loadavg, kerne, iowait_prozent, katalog_ms, stream_laeuft), app_version, sicherung (stand: da, kein_zugriff ohne Recht verwalten, nicht_unterstuetzt; taeglich HH:MM oder null, letzte = Zeit und Ordner seit dem Start, herkunft, darf_aendern), aktualisierung (wie server_aktualisierung_lesen, ohne neu zu laden), einrichtung (offen/fertig, wenn der Server es meldet), status und gruende aus GET /gesundheit (je Grund code und text wie der Hinweis auf der Seite: platz_knapp, sicherung_platz_knapp, neustart_nach_absturz, umwandler_ohne_werkzeug; fehlt bei aelteren Servern), faehigkeiten: was die Seite von den neueren Operationen anbietet (je: befunde, aktualisierung, quellen_laufzeit, einrichtung, winkel, treffer_grund je true/false; herkunft: liste wenn der Server sie in erweiterungen oder faehigkeiten nennt, referenz_version fuer filmhort-server und Beispielserver ab 0.3.0 ohne Liste, aelter, unbekannt; aus_404: angeboten, aber vom Server mit 404 pfad_unbekannt beantwortet und seitdem ausgeblendet). Laedt neu.",
            stufe: .lesen,
            ausgabe: S.ausgabe(["stand": S.text(), "version": ["type": ["string", "null"]], "protokoll": ["type": ["string", "null"]],
                                "ampel": S.text(aufzaehlung: ["ruhig", "belastet", "ueberlastet", "unbekannt"]),
                                "ampel_grund": ["type": ["string", "null"]], "last": S.text(), "app_version": S.text(),
                                "sicherung": S.objekt([:], offen: true), "faehigkeiten": S.objekt([:], offen: true)],
                               pflicht: ["stand", "ampel", "sicherung"]),
            route: Route("GET", "/server/stand")
        ) { _ in
            let v = try await app.serverStand()
            return WerkzeugErgebnis(struktur: v, text: "Server \(v["version"]?.text ?? "?"), Last \(v["ampel"]?.text ?? "?")")
        })

        w.append(Steuerwerkzeug(
            name: "server_aktualisierung_lesen", titel: "Aktualisierung des Servers lesen",
            beschreibung: "Wie Einstellungen > Server-Stand > Aktualisierung: stand (da, kein_zugriff ohne Recht verwalten, nicht_unterstuetzt bei Servern ohne Selbstaktualisierung laut server_lesen faehigkeiten, dann ohne Anfrage an den Server), verfuegbar_laut_server (aktualisierung_verfuegbar aus GET /server, fuer jeden Zugang), mit verwalten aus GET /aktualisierung: version (laufend), kanal (null = aus), zuletzt_geprueft, zustand (keine, verfuegbar, laeuft, fertig, fehlgeschlagen), verfuegbar (version, datum, hinweis), schritt (laden, pruefen, einspielen, neustart) mit prozent, grund mit grund_text, detail, weg (automatisch, selbst, von_hand), neustart_noetig, hinweis (Befehl fuer den Betreiber), text; darf_einspielen, verfolgt (die Seite liest den Fortgang alle 2 s), neustart_wartet (Server waehrend des Neustarts weg); einrichtung_adresse, wenn der Server einrichtung offen meldet (Web-Einrichtung). jetzt true: vorher POST /aktualisierung/pruefen (Freigabeliste jetzt lesen statt im Nachtfenster). Laedt neu.",
            stufe: .lesen,
            eingabe: S.objekt(["jetzt": S.bool("Freigabeliste jetzt lesen lassen (Recht verwalten)")]),
            ausgabe: S.ausgabe(["stand": S.text(), "zustand": S.text(), "version": S.text(), "darf_einspielen": S.bool(),
                                "verfuegbar_laut_server": ["type": ["string", "null"]], "verfuegbar": S.objekt([:], offen: true)],
                               pflicht: ["stand", "darf_einspielen"]),
            route: Route("GET", "/server/aktualisierung"), frist: .seconds(60)
        ) { a in
            let v = try await app.serverAktualisierung(jetzt: a["jetzt"]?.bool == true)
            return WerkzeugErgebnis(struktur: v, text: "Aktualisierung: \(v["text"]?.text ?? v["stand"]?.text ?? "?")")
        })

        w.append(Steuerwerkzeug(
            name: "server_aktualisierung_einspielen", titel: "Aktualisierung des Servers einspielen",
            beschreibung: "Spielt die angebotene Fassung ein (POST /aktualisierung/einspielen, Recht verwalten des Zugangs der App), wie \"Einspielen …\" auf der Server-Seite nach der Rueckfrage. version muss die angebotene sein (server_aktualisierung_lesen, verfuegbar.version) und gilt als Bestaetigung; sonst 409 version_passt_nicht, ohne Angebot 409 keine_aktualisierung (auch beim Beispielserver ohne Kanal), ohne verwalten 403 kein_recht. Der Server antwortet sofort (zustand laeuft); den Fortgang zeigt server_aktualisierung_lesen (schritt, prozent, nach dem Neustart fertig mit der neuen version oder fehlgeschlagen mit grund). Beim Weg automatisch startet der Server neu und ist kurz nicht erreichbar.",
            stufe: .destruktiv,
            eingabe: S.objekt(["version": S.text("Angebotene Fassung (Bestaetigung)"),
                               "trotz_stream": S.bool("Nicht auf das Ende laufender Wiedergaben warten (wie \"Trotz laufender Wiedergabe einspielen\" nach der Rueckfrage): der Server kuendigt den Neustart allen Zuschauern 30 s vorher an. Ohne: der Server wartet bis zu 10 Minuten (schritt warten, wartet_bis), danach fehlgeschlagen mit grund stream_laeuft bzw. sofort 409 stream_laeuft")],
                              pflicht: ["version"]),
            ausgabe: S.ausgabe(["stand": S.text(), "zustand": S.text(), "darf_einspielen": S.bool()], pflicht: ["stand", "darf_einspielen"]),
            route: Route("POST", "/server/aktualisierung/einspielen"), frist: .seconds(60)
        ) { a in
            guard let v = a["version"]?.text, !v.isEmpty else { throw WerkzeugFehler("version fehlt.") }
            let r = try await app.serverAktualisierungEinspielen(version: v, trotzStream: a["trotz_stream"]?.bool == true)
            return WerkzeugErgebnis(struktur: r, text: "Einspielen von \(v): \(r["text"]?.text ?? r["zustand"]?.text ?? "?")")
        })

        w.append(Steuerwerkzeug(
            name: "aktualisierung_kanal_lesen", titel: "Aktualisierungskanal des Servers lesen",
            beschreibung: "Aktualisierungskanal des gekoppelten Servers aus Sicht der App. In der App ist nichts fest eingebaut: vorgabe und fingerabdruck_fest sind null; fingerabdruck (SPKI SHA-256, Base64) und fingerabdruck_quelle (gesetzt = ueber aktualisierung_kanal_setzen auf diesem Geraet; fehlt). Mit gekoppeltem Server und Recht verwalten: stand (da, kein_zugriff, nicht_unterstuetzt, kein_server), server_kanal (Kanal des Servers, null = aus), kanal_ist_vorgabe (der Kanal ist eine https-Adresse), server_kanal_projekt (GitLab-Projekt im Kanal, nur ein Hinweis), kanal_vertrauen (art, quelle, fingerabdruck des Servers), zertifikat (was der Kanal vorzeigt: fingerabdruck, selbst_signiert, system_vertraut, vertraut, gueltig_bis; GET /aktualisierung/kanal/zertifikat) und passt (zeigt er den Fingerabdruck der App; null ohne Fingerabdruck), sonst zertifikat_fehler.",
            stufe: .lesen,
            ausgabe: S.ausgabe(["vorgabe": ["type": ["object", "null"]], "fingerabdruck": ["type": ["string", "null"]],
                                "fingerabdruck_quelle": S.text(), "stand": S.text()],
                               pflicht: ["vorgabe", "fingerabdruck_quelle", "stand"]),
            route: Route("GET", "/aktualisierung/kanal"), frist: .seconds(30)
        ) { _ in
            let v = await app.aktualisierungKanal()
            return WerkzeugErgebnis(struktur: v, text: "Vorgabe-Kanal: Fingerabdruck \(v["fingerabdruck_quelle"]?.text ?? "?")"
                                        + (v["passt"]?.bool.map { $0 ? ", Zertifikat passt" : ", Zertifikat passt NICHT" } ?? ""))
        })

        w.append(Steuerwerkzeug(
            name: "aktualisierung_kanal_setzen", titel: "Fingerabdruck fuer den Aktualisierungskanal setzen",
            beschreibung: "Fingerabdruck fuer den Kanal des Servers (SPKI SHA-256, Base64, 44 Zeichen) auf diesem Geraet setzen (fingerabdruck) oder entfernen (zuruecksetzen); ungueltig: 400. server_bestaetigen true legt ihn beim gekoppelten Server als Vertrauen fuer dessen Kanal ab (PUT /aktualisierung/kanal/vertrauen, Recht verwalten): nur fuer einen https-Kanal (sonst 409 kanal_nicht_vorgabe) und wenn dessen Zertifikat genau diesen Schluessel vorzeigt (sonst 409 kanal_fingerabdruck_passt_nicht vom Server); ohne Fingerabdruck 409 fingerabdruck_fehlt, ohne Kanal 409 keine_aktualisierung. Antwort wie aktualisierung_kanal_lesen.",
            stufe: .interaktion,
            eingabe: S.objekt(["fingerabdruck": S.text("SPKI SHA-256, Base64"), "zuruecksetzen": S.bool("Gesetzten Fingerabdruck entfernen"),
                               "server_bestaetigen": S.bool("Beim Server als Kanalvertrauen ablegen (Recht verwalten)")]),
            ausgabe: S.ausgabe(["vorgabe": ["type": ["object", "null"]], "fingerabdruck_quelle": S.text(), "stand": S.text()],
                               pflicht: ["fingerabdruck_quelle"]),
            route: Route("PATCH", "/aktualisierung/kanal"), frist: .seconds(30)
        ) { a in
            let v = try await app.setzeAktualisierungKanal(fingerabdruck: a["fingerabdruck"]?.text, zuruecksetzen: a["zuruecksetzen"]?.bool == true,
                                                           serverBestaetigen: a["server_bestaetigen"]?.bool == true)
            return WerkzeugErgebnis(struktur: v, text: "Vorgabe-Kanal: Fingerabdruck \(v["fingerabdruck_quelle"]?.text ?? "?")")
        })

        w.append(Steuerwerkzeug(
            name: "sicherung_einstellen", titel: "Taegliche Sicherung einstellen",
            beschreibung: "Taegliche Sicherung des Servers (PATCH /einstellungen sicherung_taeglich, Recht verwalten des Zugangs der App): uhrzeit \"HH:MM\" (Ortszeit des Servers, etwa 03:30) schaltet sie ein, aus true schaltet sie aus. Ungueltige Uhrzeit: 400 mit der Meldung uhrzeit_format des Servers; ohne verwalten 403. Liefert die Sicherung wie server_lesen.",
            stufe: .interaktion,
            eingabe: S.objekt(["uhrzeit": S.text("HH:MM, Ortszeit des Servers"), "aus": S.bool("Taegliche Sicherung ausschalten")]),
            ausgabe: S.ausgabe(["stand": S.text(), "taeglich": ["type": ["string", "null"]], "letzte": ["type": ["string", "null"]],
                                "darf_aendern": S.bool(),
                                "wiederhergestellt": S.objekt(["stand": S.text("Zeit des Standes (ISO 8601)"), "am": S.text("Wann eingespielt"),
                                                               "version": S.text("Fassung des Servers, der den Stand anlegte"),
                                                               "text": S.text("Wie die App es zeigt")],
                                                              pflicht: ["stand", "am", "version"])],
                               pflicht: ["stand", "taeglich"]),
            route: Route("PATCH", "/server/sicherung"), idempotent: true, frist: .seconds(30)
        ) { a in
            let aus = a["aus"]?.bool == true
            guard aus || a["uhrzeit"]?.text != nil else { throw WerkzeugFehler("uhrzeit oder aus angeben.") }
            let v = try await app.setzeSicherung(aus ? nil : a["uhrzeit"]?.text)
            return WerkzeugErgebnis(struktur: v, text: "Sicherung: \(v["taeglich"]?.text ?? "aus")")
        })

        w.append(Steuerwerkzeug(
            name: "quellen_lesen", titel: "Quellen des Servers lesen",
            beschreibung: "Wie Einstellungen > Server-Stand > Quellen (GET /quellen, je Quelle GET /quellen/{id}): stand, darf_aufraeumen (Recht pflegen), eintraege (id, name, art, erreichbar, dateien, zuletzt_gescannt, wurzel nur mit pflegen/verwalten, links = symbolische Links der Quelle mit pfad, ziel nur mit pflegen/verwalten, art ordner/datei, verfolgt, grund ausserhalb/gesperrt/fremder_eigentuemer/schleife/ziel_fehlt, text; dazu links_text, links_nicht_verfolgt, links_offen, nur wenn der Server Links nennt; nicht_lesbar und nicht_lesbar_text = Dateien, die der Server nicht lesen darf (Rechte), nur wenn es welche gibt; ansicht_navigieren aktivieren quelle_links:<id> klappt sie auf dem Bildschirm auf und zu; verwaiste_sidecars = Anzahl, verwaist = Pfad und Titel mit im_katalog und haengt). vorschau true: fuer jede Quelle mit verwaisten Sidecars das Aufraeumen als Vorschau (POST /quellen/{id}/aufraeumen?probe=1, aendert nichts): aufraeumen (verschoben, titel_entfernt, bleibt, text). Ausfuehren geht nur auf dem Bildschirm nach Bestaetigung. Je Quelle ausserdem scan (auftrag_id, status wartet/laeuft/fertig/fehler, meldung_code, text), wenn auf dem Bildschirm \"Jetzt einlesen\" lief (Recht pflegen, darf_einlesen; 409 scan_laeuft uebernimmt den laufenden; ueber die Steuerung nur Vorschau: aktivieren quelle_scannen:<id> gibt 409 bestaetigung_noetig), und dateien_liste (filter, eintraege mit pfad, groesse, medienart, datei_ids, sidecar, verfuegbar_grund, text, warnung; mehr), wenn die Dateien der Quelle offen sind (Recht verwalten, darf_dateien; ansicht_navigieren aktivieren quelle_inhalt:<id>, quelle_filter:<id> wechselt alle/ohne_sidecar/verwaist/video/abbild, quelle_mehr:<id>). Laedt neu.",
            stufe: .lesen,
            eingabe: S.objekt(["vorschau": S.bool("Aufraeumen als Vorschau je Quelle mit verwaisten Sidecars")]),
            ausgabe: S.ausgabe(["stand": S.text(), "darf_aufraeumen": S.bool(), "eintraege": S.liste(S.objekt([:], offen: true))],
                               pflicht: ["stand", "eintraege"]),
            route: Route("GET", "/server/quellen"), frist: .seconds(60)
        ) { a in
            let v = try await app.quellen(vorschau: a["vorschau"]?.bool == true)
            return WerkzeugErgebnis(struktur: v, text: "\(v["eintraege"]?.liste?.count ?? 0) Quellen")
        })

        w.append(Steuerwerkzeug(
            name: "quelle_befunde_lesen", titel: "Befunde einer Quelle lesen",
            beschreibung: "Wie Einstellungen > Server-Stand > Quellen > Befunde anzeigen (GET /quellen/{id}/befunde, Recht verwalten; Server ab 51709bd): was zu den verwaisten Sidecars der Quelle passt. Zaehler abbild_fehlt (Datei fehlt, Titel im Katalog), sidecar_verwaist (kein Titel), titel_im_katalog, mit_kandidat, vorschlaege (Anzahl je verschieben, neu_rechnen, behalten, sidecar_verwaisen), text; je Befund pfad, grund, art, groesse, fehlt_seit, titel (id, titel, jahr, im_katalog), kandidat (quelle_id, pfad, groesse, passt name_und_groesse/name/groesse, datei_ids), kandidaten, vorschlag, vorschlag_code, vorschlag_werte und text/vorschlag_anzeige in der Sprache der App. Nur lesen: ausfuehren laesst sich nichts; Sidecars ohne Titel raeumt Aufraeumen auf dem Bildschirm auf (Vorschau: quellen_lesen vorschau). Ohne Recht verwalten 403; kann der Server keine Befunde (server_lesen faehigkeiten.je.befunde false) 409 nicht_unterstuetzt, ohne den Server zu fragen. Laedt neu.",
            stufe: .lesen,
            eingabe: S.objekt(["quelle": S.text("Kennung der Quelle (quellen_lesen eintraege[].id)")], pflicht: ["quelle"]),
            ausgabe: S.ausgabe(["quelle_id": S.text(), "abbild_fehlt": S.ganz(), "sidecar_verwaist": S.ganz(), "titel_im_katalog": S.ganz(),
                                "mit_kandidat": S.ganz(), "vorschlaege": S.objekt([:], offen: true),
                                "befunde": S.liste(S.objekt([:], offen: true))],
                               pflicht: ["quelle_id", "befunde"]),
            route: Route("GET", "/server/quellen/befunde"), frist: .seconds(60)
        ) { a in
            guard let q = a["quelle"]?.text, !q.isEmpty else { throw SteuerFehler("ungueltige_anfrage", "quelle fehlt.", status: 400) }
            let v = try await app.quelleBefunde(q)
            return WerkzeugErgebnis(struktur: v, text: "\(v["befunde"]?.liste?.count ?? 0) Befunde in \(q)")
        })

        w.append(Steuerwerkzeug(
            name: "merkliste_lesen", titel: "Merkliste lesen",
            beschreibung: "Merkliste des Geraete-Kontos am Server (GET /listen/merkliste), juengste zuerst: verfuegbar (false: Server ohne Merkliste, dann gibt es kein Herz und keine Reihe), eintraege (titel_id, titel, jahr; ohne die von der Altersfreigabe ausgeblendeten), ausgeblendet. Laedt neu.",
            stufe: .lesen,
            ausgabe: S.ausgabe(["verfuegbar": S.bool(), "stand": S.text(aufzaehlung: ["unbekannt", "da", "nicht_da"]),
                                "eintraege": S.liste(S.objekt(["titel_id": S.text(), "titel": S.text(), "jahr": S.ganz()])),
                                "ausgeblendet": S.ganz(), "meldung": ["type": ["string", "null"]]],
                               pflicht: ["verfuegbar", "eintraege"]),
            route: Route("GET", "/merkliste")
        ) { _ in
            let m = try await app.merkliste()
            return WerkzeugErgebnis(struktur: m, text: m["verfuegbar"]?.bool == true ? "Merkliste: \(m["eintraege"]?.liste?.count ?? 0) Titel" : "Server ohne Merkliste")
        })

        w.append(Steuerwerkzeug(
            name: "merkliste_setzen", titel: "Merkliste setzen",
            beschreibung: "Merkt einen Titel (gemerkt true, PUT /listen/merkliste/{titel_id}) oder nimmt ihn von der Merkliste (false, DELETE), wie das Herz auf der Detailseite. Server ohne Merkliste 409 keine_merkliste, unbekannter Titel 404. Liefert die Merkliste danach.",
            stufe: .interaktion,
            eingabe: S.objekt(["titel_id": S.text("Titel des Servers"), "gemerkt": S.bool("true merken, false vergessen")],
                              pflicht: ["titel_id", "gemerkt"]),
            ausgabe: S.ausgabe(["verfuegbar": S.bool(), "eintraege": S.liste(S.objekt([:]))], pflicht: ["verfuegbar", "eintraege"]),
            route: Route("PUT", "/merkliste"), idempotent: true
        ) { a in
            guard let t = a["titel_id"]?.text, let g = a["gemerkt"]?.bool else {
                throw SteuerFehler("ungueltige_anfrage", "titel_id und gemerkt fehlen.", status: 400)
            }
            let m = try await app.setzeMerkliste(t, g)
            return WerkzeugErgebnis(struktur: m, text: "\(t) \(g ? "gemerkt" : "vergessen")")
        })

        w.append(Steuerwerkzeug(
            name: "zuordnung_aendern", titel: "Zuordnung aendern",
            beschreibung: "Aendert die Zuordnung eines Titels wie das Formular \"Zuordnung ändern\" der Detailseite (oeffnet den Titel, PUT /titel/{id}/identitaet; das Token der App braucht das Recht pflegen): titel ist der Suchbegriff, jahr (leer: unbekannt), art film oder folge, bei folge serie, staffel und folge. Nicht genannte Felder bleiben wie vorbelegt (Stand des Titels). Die bisherige TMDB- und Wikidata-Kennung faellt weg, Status Vorschlag; neue Kandidaten sucht der Server beim naechsten Abgleich. Danach steht auf der Detailseite \"Rückgängig\" (ansicht_navigieren aktivieren zuordnung_rueckgaengig). Kandidat waehlen, Bestaetigen und Rueckgaengig gehen ueber ansicht_navigieren (kandidat:<n>, zuordnung_bestaetigen, zuordnung_rueckgaengig). Fehler: 403 kein_zugriff, 400 mit dem Text des Formulars (Titel leer, Jahr ausserhalb 1870 bis 2100, Staffel/Folge keine Zahl) oder des Servers.",
            stufe: .interaktion, rolle: .steuern,
            eingabe: S.objekt(["titel_id": S.text("Titel des Servers"), "titel": S.text("Suchbegriff (Titel; bei einer Folge ihr Folgentitel oder der Name der Serie)"),
                               "jahr": S.text("Jahr, leer: unbekannt"), "art": S.text("film oder folge", aufzaehlung: ["film", "folge"]),
                               "serie": S.text("Name der Serie (art folge)"), "staffel": S.ganz("Staffel (art folge)"), "folge": S.ganz("Folge ab 1 (art folge)")],
                              pflicht: ["titel_id"]),
            ausgabe: S.ausgabe(["titel_id": S.text(), "status": S.text(), "meldung": ["type": ["string", "null"]], "rueckgaengig": S.bool(),
                                "identitaet": S.objekt([:])], pflicht: ["titel_id", "status"]),
            route: Route("PUT", "/zuordnung")
        ) { a in
            guard let t = a["titel_id"]?.text, !t.isEmpty else { throw SteuerFehler("ungueltige_anfrage", "titel_id fehlt.", status: 400) }
            var felder: [String: JSONWert] = [:]
            for k in ["titel", "jahr", "art", "serie", "staffel", "folge"] { if let v = a[k] { felder[k] = v } }
            let z = try await app.zuordnungAendern(t, felder)
            return WerkzeugErgebnis(struktur: z, text: z["meldung"]?.text ?? "\(t): \(z["status"]?.text ?? "-")")
        })

        w.append(Steuerwerkzeug(
            name: "auftraege_lesen", titel: "Auftraege lesen",
            beschreibung: "Auftraege des Servers (GET /auftraege, neueste zuerst), wie die Auftragsliste der App (Einstellungen > Auftraege): stand (da, nicht_unterstuetzt, kein_zugriff, fehler), eintraege[] mit auftrag_id, art (video_umwandeln, ton_umwandeln, glaetten, scan …), art_text, titel_id, titel, datei_id, status (wartet, laeuft, fertig, fehler, abgebrochen), stand (Text wie auf dem Bildschirm), fortschritt (0 bis 1), platz (bei wartet, 1 = als naechstes), restzeit (Sekunden, bei laeuft), meldung (in der Sprache der App), meldung_code (etwa wartet_auf_nachtfenster, ergebnis_unstimmig, platz_knapp, dvd_unlesbar), einzelheiten (bei ergebnis_unstimmig je Befund der Selbstpruefung eine Zeile: Fuge, Spur, Zeit, Art, Wert), wiederholbar (fehler oder abgebrochen: auftrag_wiederholen), eigen (von diesem Geraet angelegt, nur die lassen sich abbrechen), probe (nur_sekunden). Mit titel_id dazu umwandeln: Karte der Detailseite (noetig: DVD ohne MPEG-2 und ohne Fassung umgewandelt, datei_id, auftrag, spielt_danach). Laedt neu.",
            stufe: .lesen,
            eingabe: S.objekt(["titel_id": S.text("Nur Auftraege dieses Titels, dazu der Stand der Karte \"DVD umwandeln\"")]),
            ausgabe: S.ausgabe(["stand": S.text(aufzaehlung: ["unbekannt", "da", "nicht_unterstuetzt", "kein_zugriff", "fehler"]),
                                "eintraege": S.liste(S.objekt(["auftrag_id": S.text(), "art": S.text(), "status": S.text(), "stand": S.text(),
                                                               "titel_id": S.text(), "fortschritt": ["type": "number"], "platz": S.ganz(),
                                                               "restzeit": S.ganz(), "meldung": S.text(), "meldung_code": S.text(), "eigen": S.bool(),
                                                               "einzelheiten": S.liste(S.text()), "wiederholbar": S.bool()])),
                                "umwandeln": ["type": ["object", "null"]]],
                               pflicht: ["stand", "eintraege"]),
            route: Route("GET", "/auftraege")
        ) { a in
            let l = try await app.auftraege(titel: a["titel_id"]?.text)
            let n = l["eintraege"]?.liste?.count ?? 0
            return WerkzeugErgebnis(struktur: l, text: "\(n) Auftraege (\(l["stand"]?.text ?? "-"))")
        })

        w.append(Steuerwerkzeug(
            name: "auftrag_anlegen", titel: "Auftrag anlegen",
            beschreibung: "Legt am Server einen Auftrag an (POST /auftraege, das Token der App braucht das Recht pflegen). art video_umwandeln (Standard) wie der Knopf \"Umwandeln lassen\" der Karte: die DVD des Titels (Abbild mit MPEG-2) wird einmal nach H.264 gerechnet und kommt als Fassung umgewandelt dazu; die App spielt sie danach auf tvOS und iOS statt des Originals; ohne datei_id das DVD-Original des Titels. art untertitel_erkennen wie der Knopf \"Untertitel erkennen\" der Detailseite (Server ab ad55d70): datei_id und spur (Bildspur PGS oder VobSub aus technik.untertitel), sprache optional (sonst die der Spur); der Umwandler liest die Bilder mit tesseract, das Ergebnis erscheint als Untertitel ab Spur 10001 mit \"erkannt\". Ist schon ein gleicher Auftrag offen, liefert der Server ihn (kein zweiter). Nie als Probe (nur_sekunden). Fehler: 403 kein_zugriff (ohne pflegen), 400 vom Server (video_umwandeln_nur_dvd, video_schon, spur_unbekannt, spur_kein_bild, untertitel_erkennen_nur_datei, sprachcode). Liefert den Auftrag wie auftraege_lesen.",
            stufe: .interaktion, rolle: .steuern,
            eingabe: S.objekt(["titel_id": S.text("Titel des Servers (video_umwandeln)"), "datei_id": S.text("DVD-Fassung (sonst die des Titels) bzw. Datei mit der Bildspur"),
                               "art": S.text("video_umwandeln (Standard) oder untertitel_erkennen", aufzaehlung: ["video_umwandeln", "untertitel_erkennen"]),
                               "spur": S.ganz("Bildspur fuer untertitel_erkennen"), "sprache": S.text("ISO 639-2/B fuer untertitel_erkennen (sonst die der Spur)")]),
            ausgabe: S.ausgabe(["auftrag_id": S.text(), "status": S.text(), "art": S.text(), "spur": S.ganz()], pflicht: ["auftrag_id", "status"]),
            route: Route("POST", "/auftraege"), frist: .seconds(30)
        ) { a in
            let art = a["art"]?.text ?? "video_umwandeln"
            switch art {
            case "video_umwandeln":
                guard let t = a["titel_id"]?.text else { throw SteuerFehler("ungueltige_anfrage", "titel_id fehlt.", status: 400) }
                let r = try await app.legeAuftragAn(titel: t, datei: a["datei_id"]?.text)
                return WerkzeugErgebnis(struktur: r, text: "Auftrag \(r["auftrag_id"]?.text ?? "-"): \(r["stand"]?.text ?? "-")")
            case "untertitel_erkennen":
                guard let d = a["datei_id"]?.text else { throw SteuerFehler("ungueltige_anfrage", "datei_id fehlt (untertitel_erkennen).", status: 400) }
                guard let n = a["spur"]?.ganz, n >= 1 else { throw SteuerFehler("ungueltige_anfrage", "spur fehlt oder ist keine Zahl ab 1.", status: 400) }
                let r = try await app.legeErkennenAn(datei: d, spur: n, sprache: a["sprache"]?.text)
                return WerkzeugErgebnis(struktur: r, text: "Auftrag \(r["auftrag_id"]?.text ?? "-"): \(r["stand"]?.text ?? "-")")
            default:
                throw SteuerFehler("ungueltige_anfrage", "Die App legt nur video_umwandeln und untertitel_erkennen an (art \(art)).", status: 400)
            }
        })

        w.append(Steuerwerkzeug(
            name: "auftraege_anlegen", titel: "Auftraege anlegen (Stapel)",
            beschreibung: "Legt am Server je Titel einen Auftrag video_umwandeln an (POST /auftraege/stapel, Recht pflegen), wie der Knopf \"Staffel fuer dieses Geraet umwandeln\" der Serienansicht: genau eines von titel_ids (hoechstens 500) und serie_id (alle Folgen, mit staffel nur diese Staffel). Schon offene Auftraege liefert der Server mit (kein zweiter). Liefert neu (wie viele angelegt), text (wie auf dem Bildschirm), eintraege (wie auftraege_lesen) und abgelehnt (titel_id, grund, grund_code, etwa schon_umgewandelt, video_umwandeln_nur_dvd). Fehler: 403 kein_zugriff (ohne pflegen), 400 staffel_ohne_serie, stapel_titel_oder_serie, 404 serie_unbekannt.",
            stufe: .interaktion, rolle: .steuern,
            eingabe: S.objekt(["titel_ids": S.liste(S.text(), "Titel des Servers"), "serie_id": S.text("Serie aus GET /serien, etwa ser-1408"),
                               "staffel": S.ganz("Nur diese Staffel (mit serie_id)"),
                               "art": S.text("Nur video_umwandeln", aufzaehlung: ["video_umwandeln"])]),
            ausgabe: S.ausgabe(["neu": S.ganz(), "text": S.text(), "eintraege": S.liste(S.objekt([:])), "abgelehnt": S.liste(S.objekt([:]))],
                               pflicht: ["neu", "eintraege", "abgelehnt"]),
            route: Route("POST", "/auftraege/stapel"), frist: .seconds(60)
        ) { a in
            if let art = a["art"]?.text, art != "video_umwandeln" {
                throw SteuerFehler("ungueltige_anfrage", "Die App legt nur video_umwandeln an (art \(art)).", status: 400)
            }
            let titel = a["titel_ids"]?.liste?.compactMap(\.text)
            let serie = a["serie_id"]?.text
            let staffel = a["staffel"]?.ganz
            if staffel != nil, serie == nil {
                throw SteuerFehler("staffel_ohne_serie", "staffel nur zusammen mit serie_id.", status: 400)
            }
            guard (titel?.isEmpty == false) != (serie != nil) else {
                throw SteuerFehler("stapel_titel_oder_serie", "Genau eines von titel_ids und serie_id.", status: 400)
            }
            if let titel, titel.count > 500 {
                throw SteuerFehler("ungueltige_anfrage", "Hoechstens 500 titel_ids (\(titel.count)).", status: 400)
            }
            let r = try await app.legeAuftraegeAn(titel: titel, serie: serie, staffel: staffel)
            return WerkzeugErgebnis(struktur: r, text: r["text"]?.text ?? "")
        })

        w.append(Steuerwerkzeug(
            name: "umzuwandeln_lesen", titel: "DVDs zum Umwandeln lesen",
            beschreibung: "DVDs, die fuer dieses Geraet noch umgewandelt werden muessen (GET /titel?umwandlung=moeglich: DVD-Fassung mit MPEG-2, keine Umwandlung, kein offener Auftrag), wie der Abschnitt oben in Einstellungen > Auftraege: anzahl (alle, aus gesamt) und titel (erste Seite: titel_id, titel, jahr, serie_id, staffel, folge). Auf dem Mac (spielt MPEG-2) anzahl 0. Laedt neu.",
            stufe: .lesen,
            eingabe: S.objekt([:]),
            ausgabe: S.ausgabe(["anzahl": S.ganz(), "titel": S.liste(S.objekt(["titel_id": S.text(), "titel": S.text()]))],
                               pflicht: ["anzahl", "titel"]),
            route: Route("GET", "/umzuwandeln")
        ) { _ in
            let r = try await app.umzuwandeln()
            return WerkzeugErgebnis(struktur: r, text: "\(r["anzahl"]?.ganz ?? 0) DVDs umzuwandeln")
        })

        w.append(Steuerwerkzeug(
            name: "dvds_einreihen", titel: "Alle DVDs einreihen",
            beschreibung: "Alle DVDs fuer dieses Geraet umwandeln (POST /auftraege/einreihen, Recht pflegen), wie der Knopf \"Alle DVDs fuer dieses Geraet umwandeln\" in Einstellungen > Auftraege. Ohne probe oder mit probe true nur die Vorschau (der Server zaehlt, legt nichts an): moeglich, neu (so viele wuerden angelegt, hoechstens 500 je Aufruf), uebrig, filme, folgen, stunden (Film), rechenstunden und naechte (Schaetzung aus der Geschwindigkeit des Servers und dem Nachtfenster), zeilen (wie auf dem Blatt), uebersprungen (je grund_code: text, anzahl, folgen; etwa uebersprungen_abbild_fehlt), abgelehnt, nachtfenster. Mit probe false legt der Server die Auftraege an (titel mit auftrag_id und platz; sie zaehlen als eigene). Fehler: 403 kein_zugriff (ohne pflegen), 404 nicht_unterstuetzt (Server ohne einreihen).",
            stufe: .interaktion, rolle: .steuern,
            eingabe: S.objekt(["probe": S.bool("true (Standard): nur Vorschau; false: Auftraege anlegen")]),
            ausgabe: S.ausgabe(["probe": S.bool(), "moeglich": S.ganz(), "neu": S.ganz(), "uebrig": S.ganz(), "zeilen": S.liste(S.text()),
                                "uebersprungen": S.liste(S.objekt([:], offen: true)), "abgelehnt": S.liste(S.objekt([:], offen: true))],
                               pflicht: ["probe", "moeglich", "neu", "uebrig"]),
            route: Route("POST", "/auftraege/einreihen"), frist: .seconds(120)
        ) { a in
            let probe = a["probe"]?.bool ?? true
            let r = try await app.dvdsEinreihen(probe: probe)
            return WerkzeugErgebnis(struktur: r, text: r["text"]?.text ?? "")
        })

        w.append(Steuerwerkzeug(
            name: "auftraege_uebersicht", titel: "Warteschlange lesen",
            beschreibung: "Stand der Warteschlange des Umwandlers (GET /auftraege/uebersicht, Recht lesen), wie der Abschnitt \"Warteschlange\" in Einstellungen > Auftraege: anzahl (je Status, alle Arten), video (nur video_umwandeln), naechster_start, wartet_auf (nachtfenster, gleichzeitig, tagesgrenze), heute_begonnen, je_tag, gleichzeitig, film_sekunden, geschwindigkeit, restzeit (Sekunden Rechenzeit), fertig_etwa, laeuft_seit (Beginn der am laengsten laufenden Umwandlung), naechster_fertig (voraussichtliches Ende der naechsten), belegt, platz_geschaetzt, nachtfenster, zeilen (wie auf dem Bildschirm), text (Meldung des Servers), umwandler (die sich in den letzten 15 Minuten gemeldet haben: name, programm, zuletzt, arten, fehlt mit fehlenden Werkzeugen wie ffmpeg) und hinweis (warum nichts umgewandelt wird, wenn einem Umwandler ein Werkzeug fehlt). Laedt neu.",
            stufe: .lesen,
            eingabe: S.objekt([:]),
            ausgabe: S.ausgabe(["anzahl": S.objekt([:], offen: true), "video": S.objekt([:], offen: true), "zeilen": S.liste(S.text()), "text": S.text()],
                               pflicht: ["anzahl", "video", "zeilen"]),
            route: Route("GET", "/umwandler/uebersicht")
        ) { _ in
            let r = try await app.auftraegeUebersicht()
            return WerkzeugErgebnis(struktur: r, text: r["text"]?.text ?? "")
        })

        w.append(Steuerwerkzeug(
            name: "umwandler_einstellungen_lesen", titel: "Einstellungen des Umwandlers lesen",
            beschreibung: "Einstellungen des Umwandlers am Server (GET /einstellungen, der Zugang der App braucht das Recht verwalten), wie der Abschnitt \"Umwandler\" in Einstellungen > Auftraege: umwandlung_nachtfenster (HH:MM-HH:MM oder null = jederzeit), umwandlung_reihenfolge (weiterschauen, angelegt), umwandlung_gleichzeitig, umwandlung_je_tag (null = ohne Grenze), herkunft je Feld (standard, konfiguration, api), nachtfenster_offen. Ohne verwalten 403 kein_zugriff (die App zeigt dann Fenster und Grenzen aus der Uebersicht, nur lesend).",
            stufe: .lesen,
            eingabe: S.objekt([:]),
            ausgabe: S.ausgabe(["umwandlung_reihenfolge": S.text(), "herkunft": S.objekt([:], offen: true)], pflicht: ["umwandlung_reihenfolge"]),
            route: Route("GET", "/umwandler/einstellungen")
        ) { _ in
            let r = try await app.umwandlerEinstellungen()
            return WerkzeugErgebnis(struktur: r, text: "Nachtfenster \(r["umwandlung_nachtfenster"]?.text ?? "jederzeit"), Reihenfolge \(r["umwandlung_reihenfolge"]?.text ?? "-")")
        })

        w.append(Steuerwerkzeug(
            name: "umwandler_einstellungen_setzen", titel: "Einstellungen des Umwandlers setzen",
            beschreibung: "Aendert Einstellungen des Umwandlers am Server (PATCH /einstellungen, Recht verwalten), wie die Schalter in Einstellungen > Auftraege; gilt fuer alle Geraete ab dem naechsten Auftrag. Nur genannte Felder aendern sich; null schaltet aus (kein Nachtfenster, keine Grenze). umwandlung_nachtfenster \"HH:MM-HH:MM\" (auch ueber Mitternacht), umwandlung_reihenfolge weiterschauen oder angelegt (nicht null), umwandlung_gleichzeitig 1 bis 16, umwandlung_je_tag 1 bis 1000. Liefert die Einstellungen danach wie umwandler_einstellungen_lesen. Fehler: 403 kein_zugriff, 400 vom Server (ungueltiger Wert, etwa nachtfenster_format).",
            stufe: .interaktion, rolle: .steuern,
            eingabe: S.objekt(["umwandlung_nachtfenster": ["type": ["string", "null"], "description": "HH:MM-HH:MM oder null"],
                               "umwandlung_reihenfolge": S.text("weiterschauen oder angelegt", aufzaehlung: ["weiterschauen", "angelegt"]),
                               "umwandlung_gleichzeitig": ["type": ["integer", "null"], "minimum": 1, "maximum": 16],
                               "umwandlung_je_tag": ["type": ["integer", "null"], "minimum": 1, "maximum": 1000]]),
            ausgabe: S.ausgabe(["umwandlung_reihenfolge": S.text(), "herkunft": S.objekt([:], offen: true)], pflicht: ["umwandlung_reihenfolge"]),
            route: Route("PATCH", "/umwandler/einstellungen"), idempotent: true, frist: .seconds(30)
        ) { a in
            let felder = ["umwandlung_nachtfenster", "umwandlung_reihenfolge", "umwandlung_gleichzeitig", "umwandlung_je_tag"]
            var aenderung: [String: JSONWert] = [:]
            for f in felder { if let v = a[f] { aenderung[f] = v } }
            guard !aenderung.isEmpty else {
                throw SteuerFehler("ungueltige_anfrage", "Mindestens ein Feld: \(felder.joined(separator: ", ")).", status: 400)
            }
            let r = try await app.setzeUmwandlerEinstellungen(aenderung)
            return WerkzeugErgebnis(struktur: r, text: "Einstellungen gesetzt")
        })

        w.append(Steuerwerkzeug(
            name: "auftrag_abbrechen", titel: "Auftrag abbrechen",
            beschreibung: "Bricht einen wartenden oder laufenden Auftrag ab, den diese App angelegt hat (DELETE /auftraege/{id}, Recht pflegen), wie \"Auftrag abbrechen\" in der Auftragsliste. Fremde Auftraege 403 nicht_eigen, beendete 409 schon_beendet, unbekannte 404. Liefert die Liste danach.",
            stufe: .interaktion, rolle: .steuern,
            eingabe: S.objekt(["auftrag_id": S.text("Auftrag aus auftraege_lesen, etwa auf-2")], pflicht: ["auftrag_id"]),
            ausgabe: S.ausgabe(["stand": S.text(), "eintraege": S.liste(S.objekt([:]))], pflicht: ["stand", "eintraege"]),
            route: Route("DELETE", "/auftraege/{auftrag_id}"), idempotent: true, frist: .seconds(30)
        ) { a in
            guard let id = a["auftrag_id"]?.text else { throw SteuerFehler("ungueltige_anfrage", "auftrag_id fehlt.", status: 400) }
            let l = try await app.brecheAuftragAb(id)
            return WerkzeugErgebnis(struktur: l, text: "\(id) abgebrochen")
        })

        w.append(Steuerwerkzeug(
            name: "auftrag_wiederholen", titel: "Auftrag wiederholen",
            beschreibung: "Legt einen Auftrag nach fehler oder abgebrochen neu an (POST /auftraege/{id}/wiederholen, Recht pflegen), wie der Knopf \"Wiederholen\" in der Auftragsliste; auch fremde Auftraege. Den Grund des Fehlers nennen meldung, meldung_code (etwa ergebnis_unstimmig, platz_knapp, dvd_unlesbar) und einzelheiten in auftraege_lesen. Der alte bleibt stehen; ist schon ein gleicher offen, kommt der zurueck. Der neue zaehlt als eigener (abbrechen). Fehler: 409 auftrag_nicht_wiederholbar (wartet, laeuft, fertig), 403 kein_zugriff (ohne pflegen), 404 unbekannt bzw. nicht_unterstuetzt (Server ohne die Route). Liefert neu und die Liste danach.",
            stufe: .interaktion, rolle: .steuern,
            eingabe: S.objekt(["auftrag_id": S.text("Auftrag aus auftraege_lesen mit wiederholbar true, etwa auf-7")], pflicht: ["auftrag_id"]),
            ausgabe: S.ausgabe(["neu": S.objekt([:], offen: true), "stand": S.text(), "eintraege": S.liste(S.objekt([:]))],
                               pflicht: ["neu", "stand", "eintraege"]),
            route: Route("POST", "/auftraege/{auftrag_id}/wiederholen"), frist: .seconds(30)
        ) { a in
            guard let id = a["auftrag_id"]?.text else { throw SteuerFehler("ungueltige_anfrage", "auftrag_id fehlt.", status: 400) }
            let l = try await app.wiederholeAuftrag(id)
            return WerkzeugErgebnis(struktur: l, text: "\(id) wiederholt: \(l["neu"]?["auftrag_id"]?.text ?? "-")")
        })

        w.append(Steuerwerkzeug(
            name: "naechste_folge_lesen", titel: "Naechste Folge lesen",
            beschreibung: "Automatisch weiter zur naechsten Folge: an (Einstellung app.naechste_folge), titel_id (laufender Titel), kandidat (titel_id, name wie S01E02 · Folgentitel) oder grund (film, letzte_der_staffel, letzte_der_serie, ausgeblendet, unbekannt), karte (am Ende der Folge sichtbar: titel_id, name, rest_s bis zum Start), abgebrochen, wartezeit_s.",
            stufe: .lesen,
            ausgabe: S.ausgabe(["an": S.bool(), "titel_id": ["type": ["string", "null"]], "grund": ["type": ["string", "null"]],
                                "kandidat": ["type": ["object", "null"]], "karte": ["type": ["object", "null"]],
                                "abgebrochen": S.bool(), "wartezeit_s": S.ganz()], pflicht: ["an", "kandidat", "karte"]),
            route: Route("GET", "/wiedergabe/naechste-folge")
        ) { _ in
            let n = await app.naechsteFolge()
            let k = n["karte"]?.objekt
            return WerkzeugErgebnis(struktur: n, text: k.map { "Karte: \($0["name"]?.text ?? "") in \($0["rest_s"]?.ganz ?? 0) s" }
                ?? (n["kandidat"]?.objekt?["name"]?.text).map { "Naechste Folge: \($0)" } ?? "Keine naechste Folge (\(n["grund"]?.text ?? "-"))")
        })

        w.append(Steuerwerkzeug(
            name: "naechste_folge_steuern", titel: "Naechste Folge steuern",
            beschreibung: "Bedient die Karte \"Naechste Folge in 10 s\" am Ende einer Folge: aktion jetzt (sofort abspielen) oder abbrechen (bleibt am Ende stehen). Ohne Karte 409 keine_karte. Liefert den Stand wie naechste_folge_lesen.",
            stufe: .interaktion,
            eingabe: S.objekt(["aktion": S.text("jetzt oder abbrechen", aufzaehlung: ["jetzt", "abbrechen"])], pflicht: ["aktion"]),
            ausgabe: S.ausgabe(["an": S.bool(), "karte": ["type": ["object", "null"]]], pflicht: ["an", "karte"]),
            route: Route("POST", "/wiedergabe/naechste-folge")
        ) { a in
            guard let aktion = a["aktion"]?.text else { throw SteuerFehler("ungueltige_anfrage", "aktion fehlt.", status: 400) }
            let n = try await app.steuereNaechsteFolge(aktion)
            return WerkzeugErgebnis(struktur: n, text: aktion == "jetzt" ? "Naechste Folge gestartet" : "Abgebrochen")
        })

        w.append(Steuerwerkzeug(
            name: "anzeige_anpassung_lesen", titel: "Anzeige-Anpassung lesen",
            beschreibung: "Ob das Geraet Bildrate und Dynamikbereich an den Film anpasst (tvOS: Einstellungen > Video und Audio > Inhalt anpassen; keine App darf das selbst einschalten) und der Stand der Einrichtungshinweise: hinweise[] mit id (inhalt_anpassen, hdr_ausgabe), zustand (erledigt, offen, unbekannt = nicht erkennbar), fehlt (bildrate, dynamik; nur wenn bei einer Wiedergabe gemessen), nicht_mehr_fragen, spaeter (fuer diesen Start zurueckgestellt), gezeigt (Karte offen). Dazu anpassen_erlaubt (AVDisplayManager.isDisplayCriteriaMatchingEnabled, null ausserhalb tvOS), hdr_moeglich, hdr_aktiv, karte (id der offenen Karte) und erledigt (Haken nach der Rueckkehr aus den Einstellungen).",
            stufe: .lesen,
            ausgabe: S.ausgabe(["hinweise": S.liste(S.objekt(["id": S.text(), "zustand": S.text(aufzaehlung: ["erledigt", "offen", "unbekannt"]),
                                                               "fehlt": S.liste(S.text()), "nicht_mehr_fragen": S.bool(),
                                                               "spaeter": S.bool(), "titel": S.text()])),
                                "anpassen_erlaubt": ["type": ["boolean", "null"]], "hdr_moeglich": S.bool(), "hdr_aktiv": S.bool(),
                                "karte": ["type": ["string", "null"]], "erledigt": S.bool()],
                               pflicht: ["hinweise", "anpassen_erlaubt"]),
            route: Route("GET", "/anzeige/anpassung")
        ) { _ in
            let e = await app.einrichtung()
            let offen = e["hinweise"]?.liste?.filter { $0["zustand"]?.text == "offen" }.compactMap { $0["id"]?.text } ?? []
            return WerkzeugErgebnis(struktur: e, text: offen.isEmpty ? "Einrichtung: nichts offen" : "Einrichtung offen: \(offen.joined(separator: ", "))")
        })

        w.append(Steuerwerkzeug(
            name: "einrichtungshinweis_bestaetigen", titel: "Einrichtungshinweis bestaetigen",
            beschreibung: "Bedient einen Einrichtungshinweis (Karte wie \"Bildrate und HDR anpassen\"): aktion zeigen (Karte oeffnen, nur solange offen), spaeter (Karte schliessen, fuer diesen Start nicht mehr), pruefen (Zustand neu lesen, schliesst die Karte mit Haken, wenn es nun passt), nicht_mehr_fragen bzw. wieder_fragen (dauerhaft, wie in den Einstellungen der App). Die Einstellung des Geraets selbst kann keine App aendern. Unbekannte id 404 hinweis_unbekannt. Liefert den Stand wie anzeige_anpassung_lesen.",
            stufe: .interaktion,
            eingabe: S.objekt(["id": S.text("Hinweis: inhalt_anpassen oder hdr_ausgabe"),
                               "aktion": S.text(aufzaehlung: ["zeigen", "spaeter", "pruefen", "nicht_mehr_fragen", "wieder_fragen"])],
                              pflicht: ["id", "aktion"]),
            ausgabe: S.ausgabe(["hinweise": S.liste(S.objekt([:])), "anpassen_erlaubt": ["type": ["boolean", "null"]],
                                "karte": ["type": ["string", "null"]]], pflicht: ["hinweise"]),
            route: Route("POST", "/einrichtung/hinweis")
        ) { a in
            guard let id = a["id"]?.text, let aktion = a["aktion"]?.text else {
                throw SteuerFehler("ungueltige_anfrage", "id und aktion fehlen.", status: 400)
            }
            let e = try await app.bestaetigeHinweis(id, aktion: aktion)
            return WerkzeugErgebnis(struktur: e, text: "\(id): \(aktion)")
        })

        w.append(Steuerwerkzeug(
            name: "mediathek_filter_setzen", titel: "Mediathek filtern",
            beschreibung: "Filtert die Mediathek wie die Filterleiste und wechselt zu ihr: art (alle, filme, serien), genre (id aus den Elementen genre:<id> von ansicht_lesen, also die Wikidata-Q-ID aus GET /genres des Servers, oder der Name; \"\" = alle Genres), jahr_von/jahr_bis (vierstellig, 0 = ohne Grenze), sortierung (name, jahr, hinzugefuegt, laufzeit, mit - davor absteigend; \"\" = Katalog), suche. Fehlende Felder bleiben. Genre, Jahre und eine andere Sortierung als name fragen den Server (Titel einzeln, Folgen nach Serie zusammengefasst); ohne sie zeigt die Mediathek den Katalog. Liefert die Mediathek danach (Elemente genre:<id> mit Zahl, sortierung, jahre).",
            stufe: .interaktion,
            eingabe: S.objekt([
                "art": S.text(aufzaehlung: ["alle", "filme", "serien"]),
                "genre": S.text("Q-ID oder Name; leer = alle Genres"),
                "jahr_von": S.ganz("Ab diesem Jahr (0 = ohne)", min: 0, max: 9999),
                "jahr_bis": S.ganz("Bis einschliesslich diesem Jahr (0 = ohne)", min: 0, max: 9999),
                "sortierung": S.text(aufzaehlung: ["", "name", "-name", "jahr", "-jahr", "hinzugefuegt", "-hinzugefuegt", "laufzeit", "-laufzeit"]),
                "suche": S.text("Suchtext, leer = alle"),
            ]),
            ausgabe: S.ansicht, route: Route("PATCH", "/mediathek/filter"), idempotent: true, frist: .seconds(30)
        ) { a in
            let f = try lies(a, MediathekFilter.self)
            let v = try await app.setzeMediathekFilter(f)
            return try ergebnis(v, "Mediathek: \(v.hinweis ?? "\(v.elemente.count) Elemente")")
        })

        w.append(Steuerwerkzeug(
            name: "bildschirmfoto", titel: "Bildschirmfoto",
            beschreibung: "PNG des App-Fensters (macOS, iOS, tvOS) in Punkten (breite, hoehe; volle Pixel ueber ansicht_bild mit pixel); bildschirm_pixel nennt den Bildschirm in echten Pixeln mit Skalierung. Per MCP als Bild-Inhalt (dazu png_base64 in structuredContent). Waehrend der Wiedergabe mit dem zuletzt gezeigten Videobild im berechneten Videorechteck (wie ansicht_bild); fuer Zustaende besser ansicht_lesen und diagnose_lesen. REST liefert image/png. Seit Build 12: format jpeg mit qualitaet (kleiner, schneller; mime und REST dann image/jpeg, die Daten stehen weiter in png_base64), dauer_ms und hauptthread_ms; ueber REST mit Rolle lesen hoechstens 10 Bilder in 10 s (sonst 429 bild_zu_haeufig, haeufiger nur mit Rolle steuern).",
            stufe: .lesen,
            eingabe: S.objekt(["max_breite": S.ganz("Verkleinern auf hoechstens so viele Pixel Breite", min: 64, max: 3840),
                               "format": S.text("png (Vorgabe) oder jpeg", aufzaehlung: ["png", "jpeg"]),
                               "qualitaet": S.zahl("JPEG-Qualitaet 0.1 bis 1 (Vorgabe 0.6)", min: 0.1, max: 1)]),
            ausgabe: S.ausgabe(["mime": S.text(), "breite": S.ganz(), "hoehe": S.ganz(), "png_base64": S.text(), "hinweis": S.text(), "bildschirm_pixel": S.text(),
                                "dauer_ms": S.zahl("Dauer in der App"), "hauptthread_ms": S.zahl("davon auf dem Hauptthread")],
                               pflicht: ["mime", "breite", "hoehe", "png_base64"]),
            route: Route("GET", "/bildschirmfoto", antwort: .binaer(feld: "png_base64", typ: "image/png", kopf: Self.bildKopf)), frist: .seconds(15)
        ) { a in
            try BildTakt.geteilt.pruefe()
            var wahl = BildWahl.aus(a)
            wahl.maxHoehe = nil
            wahl.pixel = false
            let f = try await wahl.jpeg ? app.ansichtBild(wahl) : app.bildschirmfoto(maxBreite: wahl.maxBreite)
            var o = Self.bildStruktur(f)
            o["link"] = nil
            o["bildschirm"] = nil
            o["skala"] = nil
            return WerkzeugErgebnis(struktur: .objekt(o), text: "Bildschirmfoto \(f.breite)x\(f.hoehe)\(f.bildschirmPixel.map { " (Bildschirm \($0))" } ?? ""), \(f.png.count) Byte\(f.hinweis.map { "; \($0)" } ?? "")",
                                    bilder: [WerkzeugBild(daten: f.png, mimeType: f.mime)])
        })

        w.append(Steuerwerkzeug(
            name: "top_shelf_lesen", titel: "Top Shelf lesen",
            beschreibung: "tvOS: was die Top Shelf zeigt (Reihe Weiterschauen aus dem Schnappschuss der App): je Eintrag titel_id, titel, folge, position, dauer, bild (Poster-Datei, bild_bytes) und die Deep Links abspielen und anzeigen (fuer link_oeffnen). Auf iOS und macOS nicht_unterstuetzt (422).",
            stufe: .lesen,
            ausgabe: S.ausgabe(["ueberschrift": S.text(), "server": S.text(), "erstellt": S.text(), "hinweis": S.text(),
                                "eintraege": S.liste(S.objekt([:], offen: true))], pflicht: ["eintraege"]),
            route: Route("GET", "/topshelf")
        ) { _ in
            let t = try await app.topShelf()
            return WerkzeugErgebnis(struktur: t, text: "Top Shelf: \(t["eintraege"]?.liste?.count ?? 0) Eintraege")
        })

        w.append(Steuerwerkzeug(
            name: "schlummer_lesen", titel: "Schlummer-Timer lesen",
            beschreibung: "Stand des Schlummer-Timers: aktiv, art (minuten, kapitelende, titelende), rest_s bis zum Anhalten, endet (Zeitpunkt bei minuten).",
            stufe: .lesen, ausgabe: S.schlummer, route: Route("GET", "/schlummer")
        ) { _ in
            let s = await app.schlummer()
            return try ergebnis(s, s.aktiv ? "Schlummer \(s.art ?? "") \(s.restS.map { "noch \(Int($0)) s" } ?? "")" : "Schlummer aus")
        })

        w.append(Steuerwerkzeug(
            name: "diagnose_anzeige_setzen", titel: "Diagnose-Einblendung schalten",
            beschreibung: "Schaltet die Diagnose-Einblendung (HUD) oben links in der Wiedergabe ein oder aus, nur fuer diesen Start (die Einstellung Diagnose bleibt). Das HUD zeigt Display-Takt (gemessen, CADisplayLink), Display-Modus (Systemangabe), auf tvOS Anzeigekriterien, Inhaltsrate und gezeigte Bilder je Sekunde (gezaehlt an der Display-Layer), Dynamikumfang, Ton, Versatz und Vorsprung. Antwort: an und werte (dieselben Zahlen; sie fuellen sich, solange das HUD in der Wiedergabe sichtbar ist).",
            stufe: .interaktion,
            eingabe: S.objekt(["an": S.bool("HUD einblenden")], pflicht: ["an"]),
            ausgabe: S.ausgabe(["an": S.bool(), "werte": S.objekt([:], offen: true)], pflicht: ["an"]),
            route: Route("PATCH", "/diagnose/anzeige"), idempotent: true
        ) { a in
            guard let an = a["an"]?.bool else { throw SteuerFehler("ungueltige_anfrage", "an fehlt.", status: 400) }
            let s = await app.setzeDiagnoseAnzeige(an: an)
            return WerkzeugErgebnis(struktur: s, text: an ? "Diagnose-Einblendung an" : "Diagnose-Einblendung aus")
        })

        w.append(Steuerwerkzeug(
            name: "bildraender_lesen", titel: "Bildraender lesen",
            beschreibung: "Bildraender pruefen (Einstellungen > Diagnose): aktiv, muster (Raster und Pfeile an allen vier Kanten des Bildes), versatz_x und versatz_y (Punkte, nach rechts bzw. unten), groesse (Prozent des Fensters), veraendert (Werte ungleich Standard); Overscan-Ausgleich je Geraet: gespeichert (versatz_x, versatz_y, groesse, standard), ausgleich_gespeichert (eine Korrektur ist gespeichert und gilt fuer alle Wiedergaben dieses Geraets), ungespeichert (Werte weichen davon ab), wirksam (was die Ebene gerade nutzt: in der Pruefung die Werte, sonst die gespeicherte Korrektur); dazu wie diagnose_lesen geometrie: quelle, par, apertur, gezeigt (Anzeigegroesse), fenster, ebene und video (x, y, breite, hoehe in Punkten des Fensters), raender (links, rechts, oben, unten), abgeschnitten (was vom Bild ausserhalb des Fensters liegt, je Seite), nichts_abgeschnitten, mittig und bildschirm (Pixel und Skalierung). Der Rahmen in der Wiedergabe liegt genau an video; bildschirmfoto zeigt ihn.",
            stufe: .lesen, ausgabe: S.ausgabe(["aktiv": S.bool(), "muster": S.bool(), "versatz_x": S.zahl(), "versatz_y": S.zahl(), "groesse": S.zahl(),
                                               "raender": S.objekt([:], offen: true), "abgeschnitten": S.objekt([:], offen: true)],
                                              pflicht: ["aktiv", "versatz_x", "versatz_y", "groesse"]),
            route: Route("GET", "/bildraender")
        ) { _ in
            let s = await app.bildraender()
            let o = s.objekt ?? [:]
            return WerkzeugErgebnis(struktur: s, text: (o["aktiv"]?.bool == true ? "Bildraender pruefen an" : "Bildraender pruefen aus")
                                        + ((o["nichts_abgeschnitten"]?.bool == false) ? ", Bild abgeschnitten" : "")
                                        + (o["ausgleich_gespeichert"]?.bool == true ? ", Overscan-Ausgleich gespeichert" : ""))
        })

        w.append(Steuerwerkzeug(
            name: "bildraender_setzen", titel: "Bildraender pruefen setzen",
            beschreibung: "Schaltet Bildraender pruefen und verschiebt oder skaliert die Videoebene zur Kontrolle: aktiv, muster, versatz_x und versatz_y (Punkte, -500 bis 500), groesse (Prozent, 50 bis 150), zuruecksetzen (Versatz 0, Groesse 100 und die gespeicherte Korrektur geloescht; vor den Werten), speichern (die Werte als Overscan-Ausgleich dieses Geraets speichern; gilt dann fuer alle Wiedergaben, auch ohne Pruefung). Reihenfolge: einschalten, zuruecksetzen, Werte, speichern, ausschalten. Ausschalten verwirft nicht gespeicherte Werte; die Ebene liegt dann wie die gespeicherte Korrektur (Standard: genau im Fenster). Antwort wie bildraender_lesen.",
            stufe: .interaktion,
            eingabe: S.objekt(["aktiv": S.bool("Pruefung einblenden"), "muster": S.bool("Raster und Pfeile"),
                               "versatz_x": S.zahl("Punkte nach rechts (negativ: links)", min: -500, max: 500),
                               "versatz_y": S.zahl("Punkte nach unten (negativ: oben)", min: -500, max: 500),
                               "groesse": S.zahl("Prozent des Fensters", min: 50, max: 150),
                               "zuruecksetzen": S.bool("Standard: Versatz 0, Groesse 100, gespeicherte Korrektur geloescht"),
                               "speichern": S.bool("Werte als Overscan-Ausgleich dieses Geraets speichern")]),
            ausgabe: S.ausgabe(["aktiv": S.bool(), "versatz_x": S.zahl(), "versatz_y": S.zahl(), "groesse": S.zahl()], pflicht: ["aktiv"]),
            route: Route("PATCH", "/bildraender"), idempotent: true
        ) { a in
            let s = await app.setzeBildraender(aktiv: a["aktiv"]?.bool, muster: a["muster"]?.bool, versatzX: a["versatz_x"]?.zahl,
                                               versatzY: a["versatz_y"]?.zahl, groesse: a["groesse"]?.zahl,
                                               zuruecksetzen: a["zuruecksetzen"]?.bool ?? false, speichern: a["speichern"]?.bool ?? false)
            let o = s.objekt ?? [:]
            return WerkzeugErgebnis(struktur: s, text: "Bildraender: \(o["aktiv"]?.bool == true ? "an" : "aus"), Versatz \(o["versatz_x"]?.zahl ?? 0), \(o["versatz_y"]?.zahl ?? 0), Groesse \(o["groesse"]?.zahl ?? 100) %"
                                        + (o["ausgleich_gespeichert"]?.bool == true ? ", Ausgleich gespeichert" : "")
                                        + (o["ungespeichert"]?.bool == true ? ", nicht gespeichert" : ""))
        })

        w.append(Steuerwerkzeug(
            name: "diagnose_exportieren", titel: "Diagnose exportieren",
            beschreibung: "Eine Datei fuer Geraetelaeufe: ruckeln (Ruckel-Protokoll), kadenz, hoertest und feedback_anhang oben, dazu app (Version, Build, Plattform, System), geraet, wiedergabe und der Rest von diagnose_lesen unter diagnose. Mit pfad (nur macOS; Ordner oder Datei; die App laeuft in der Sandbox, downloads schreibt in den Download-Ordner) schreibt die App die Datei dorthin und antwortet mit pfad; ohne pfad steht sie in der Antwort unter inhalt (iOS, tvOS). Immer datei_name (cinevia-diagnose-<geraet>-<zeit>.json) und bytes. Am Mac auch ueber Hilfe > Diagnose exportieren … (Sicherungsdialog).",
            stufe: .interaktion,
            eingabe: S.objekt(["pfad": S.text("Ziel am Mac: downloads, Ordner oder Datei; ohne: Inhalt in der Antwort")]),
            ausgabe: S.ausgabe(["datei_name": S.text(), "bytes": S.ganz(), "pfad": S.text(), "inhalt": S.objekt([:], offen: true)],
                               pflicht: ["datei_name", "bytes"]),
            route: Route("POST", "/diagnose/export")
        ) { a in
            let e = try await app.diagnoseExportieren(pfad: a["pfad"]?.text)
            let o = e.objekt ?? [:]
            return WerkzeugErgebnis(struktur: e, text: "Diagnose \(o["datei_name"]?.text ?? "?") (\(o["bytes"]?.ganz ?? 0) Bytes)"
                                        + (o["pfad"]?.text.map { " nach \($0)" } ?? " in der Antwort"))
        })

        w.append(Steuerwerkzeug(
            name: "schlummer_setzen", titel: "Schlummer-Timer setzen",
            beschreibung: "Haelt die Wiedergabe an: nach minuten (1 bis 600; die letzten 10 s wird der Ton leiser), bis kapitelende (Ende des laufenden Kapitels) oder titelende (Ende der Datei, ohne die naechste aus der Warteschlange zu starten). aus: true schaltet ab. Genau eins davon.",
            stufe: .interaktion,
            eingabe: S.objekt(["minuten": S.ganz("Minuten bis zum Anhalten", min: 1, max: 600),
                               "bis": S.text(aufzaehlung: ["kapitelende", "titelende"]),
                               "aus": S.bool("Timer abschalten")]),
            ausgabe: S.schlummer, route: Route("POST", "/schlummer"), idempotent: true
        ) { a in
            let m = a["minuten"]?.ganz, b = a["bis"]?.text, aus = a["aus"]?.bool ?? false
            guard [m != nil, b != nil, aus].filter({ $0 }).count == 1 else {
                throw SteuerFehler("ungueltige_anfrage", "Genau eins: minuten, bis oder aus.", status: 400)
            }
            let s = try await app.setzeSchlummer(minuten: m, bis: b, aus: aus)
            return try ergebnis(s, s.aktiv ? "Schlummer \(s.art ?? "")" : "Schlummer aus")
        })

        w.append(Steuerwerkzeug(
            name: "bild_im_bild_lesen", titel: "Bild-in-Bild lesen",
            beschreibung: "Bild-in-Bild (iOS, macOS): unterstuetzt, moeglich (Video bereit), aktiv, automatisch (iOS: Start beim Wechsel zum Home-Bildschirm), letzter Fehler. Im Bild-in-Bild-Fenster nur das Video, ohne Untertitel; die Glaettung ruht.",
            stufe: .lesen, ausgabe: S.bildImBild, route: Route("GET", "/bildimbild")
        ) { _ in
            let s = await app.bildImBild()
            return try ergebnis(s, s.aktiv ? "Bild-in-Bild an" : (s.unterstuetzt ? "Bild-in-Bild aus" : "Bild-in-Bild nicht unterstuetzt"))
        })

        w.append(Steuerwerkzeug(
            name: "bild_im_bild_setzen", titel: "Bild-in-Bild setzen",
            beschreibung: "an: true startet Bild-in-Bild (409 nicht_moeglich, solange kein Video bereit ist), false beendet es und kehrt in die App zurueck. automatisch (iOS) schaltet den Start beim Wechsel zum Home-Bildschirm. tvOS: nicht_unterstuetzt.",
            stufe: .interaktion,
            eingabe: S.objekt(["an": S.bool("Bild-in-Bild an oder aus"), "automatisch": S.bool("iOS: beim Wechsel zum Home-Bildschirm starten")]),
            ausgabe: S.bildImBild, route: Route("PATCH", "/bildimbild"), idempotent: true
        ) { a in
            let an = a["an"]?.bool, auto = a["automatisch"]?.bool
            guard an != nil || auto != nil else { throw SteuerFehler("ungueltige_anfrage", "an oder automatisch angeben.", status: 400) }
            let s = try await app.setzeBildImBild(an: an, automatisch: auto)
            return try ergebnis(s, s.aktiv ? "Bild-in-Bild an" : "Bild-in-Bild aus")
        })

        w.append(Steuerwerkzeug(
            name: "untertitel_darstellung_lesen", titel: "Untertitel-Darstellung lesen",
            beschreibung: "Aussehen der Untertitel: wirksam (groesse als Faktor, farbe #RRGGBB, hintergrund keiner/halb/voll, position unten/oben, bildgroesse fuer PGS/VobSub), je Feld die Quelle (system = Apple-Einstellung fuer Untertitel, einstellung, wiedergabe) und die Werte jeder Ebene.",
            stufe: .lesen, ausgabe: S.untertitelDarstellung, route: Route("GET", "/untertitel/darstellung")
        ) { _ in
            let d = await app.untertitelDarstellung()
            return try ergebnis(d, "Groesse \(d.wirksam.groesse ?? 1), \(d.wirksam.farbe ?? "-"), \(d.wirksam.hintergrund ?? "-"), \(d.wirksam.position ?? "-")")
        })

        w.append(Steuerwerkzeug(
            name: "untertitel_darstellung_setzen", titel: "Untertitel-Darstellung setzen",
            beschreibung: "Aussehen der Untertitel setzen: groesse (0,5 bis 2), farbe (#RRGGBB oder weiss, gelb, gruen, cyan, magenta, rot, blau, schwarz), hintergrund (keiner, halb, voll), position (unten, oben), bildgroesse (0,5 bis 1,5, Bilduntertitel). \"system\" nimmt den Wert der Ebene darunter. dauerhaft = true aendert die Einstellung (wie einstellungen_setzen app.untertitel_*), sonst nur die laufende Wiedergabe.",
            stufe: .interaktion,
            eingabe: S.objekt([
                "groesse": ["description": "Faktor 0,5 bis 2 oder \"system\"", "type": ["number", "string"]],
                "farbe": S.text("#RRGGBB, Farbname oder system"),
                "hintergrund": S.text(aufzaehlung: ["keiner", "halb", "voll", "system"]),
                "position": S.text(aufzaehlung: ["unten", "oben", "system"]),
                "bildgroesse": ["description": "Faktor 0,5 bis 1,5 oder \"system\"", "type": ["number", "string"]],
                "dauerhaft": S.bool("Als Einstellung merken statt nur fuer diese Wiedergabe"),
            ]),
            ausgabe: S.untertitelDarstellung, route: Route("PATCH", "/untertitel/darstellung"), idempotent: true
        ) { a in
            guard case .objekt(var o) = a else { throw SteuerFehler("ungueltige_anfrage", "Objekt erwartet.", status: 400) }
            let dauerhaft = o.removeValue(forKey: "dauerhaft")?.bool ?? false
            guard !o.isEmpty else { throw SteuerFehler("ungueltige_anfrage", "Mindestens ein Feld (\(UntertitelStilWerte.felder.joined(separator: ", "))).", status: 400) }
            let d = try await app.setzeUntertitelDarstellung(o, dauerhaft: dauerhaft)
            return try ergebnis(d, "Groesse \(d.wirksam.groesse ?? 1), \(d.wirksam.farbe ?? "-"), \(d.wirksam.hintergrund ?? "-"), \(d.wirksam.position ?? "-")")
        })

        w.append(Steuerwerkzeug(
            name: "wiedergabe_versatz_lesen", titel: "Versatz lesen",
            beschreibung: "Ton- und Untertitelversatz der laufenden Wiedergabe in Millisekunden (positiv = spaeter), gemerkt je Fassung: auf diesem Geraet und bei Fassungen vom Server dort fuer alle Geraete (am_server; der Wert des Servers gilt vor dem lokalen). Ohne Wiedergabe nichts_offen (409).",
            stufe: .lesen,
            ausgabe: S.versatz, route: Route("GET", "/wiedergabe/versatz")
        ) { _ in
            let v = try await app.versatz()
            return try ergebnis(v, "Ton \(v.tonMs) ms, Untertitel \(v.untertitelMs) ms")
        })

        w.append(Steuerwerkzeug(
            name: "wiedergabe_versatz_setzen", titel: "Versatz setzen",
            beschreibung: "Ton- und/oder Untertitelversatz in Millisekunden setzen (-5000 bis 5000, auf 10 ms gerundet; positiv = spaeter). Die Engine verschiebt die Zeitstempel (kein Resampling); ein neuer Tonversatz setzt an der aktuellen Stelle neu auf. Wird je Fassung gemerkt (lokal und, bei Fassungen vom Server, eine halbe Sekunde spaeter per PUT /dateien/{id}/versatz am Server) und beim naechsten Abspielen wieder angewandt; 0 und 0 loescht den Eintrag.",
            stufe: .interaktion,
            eingabe: S.objekt(["ton_ms": S.ganz("Tonversatz in ms, positiv = Ton spaeter", min: -5000, max: 5000),
                               "untertitel_ms": S.ganz("Untertitelversatz in ms, positiv = Untertitel spaeter", min: -5000, max: 5000)]),
            ausgabe: S.versatz, route: Route("PATCH", "/wiedergabe/versatz"), idempotent: true
        ) { a in
            let t = a["ton_ms"]?.ganz, u = a["untertitel_ms"]?.ganz
            guard t != nil || u != nil else { throw SteuerFehler("ungueltige_anfrage", "ton_ms oder untertitel_ms angeben.", status: 400) }
            for x in [t, u].compactMap({ $0 }) where !(-5000...5000).contains(x) {
                throw SteuerFehler("ungueltige_anfrage", "Versatz \(x) ms ausserhalb von -5000 bis 5000.", status: 400)
            }
            let v = try await app.setzeVersatz(tonMs: t, untertitelMs: u)
            return try ergebnis(v, "Ton \(v.tonMs) ms, Untertitel \(v.untertitelMs) ms")
        })

        w.append(Steuerwerkzeug(
            name: "ansicht_bild", titel: "Bild der Ansicht",
            beschreibung: "PNG der Oberflaeche in waehlbarer Groesse (max_breite, max_hoehe, Seitenverhaeltnis bleibt; pixel = volle Aufloesung statt Punkte), mit dem Deep Link zur gezeigten Ansicht (link, fuer link_oeffnen oder openurl). macOS, iOS und tvOS. Waehrend der Wiedergabe setzt die App das zuletzt gezeigte Videobild in das berechnete Videorechteck (aufhellend gemischt, die Oberflaeche bleibt lesbar; hinweis nennt Rechteck und Raender, Zahlen in diagnose_lesen.geometrie). REST liefert image/png, Link und Bildschirm in den Kopfzeilen X-Ansicht-Link und X-Bildschirm; MCP das PNG als Bild-Inhalt, png_base64 und link in structuredContent. Seit Build 12: format jpeg mit qualitaet (fuer haeufige Bilder: kleiner und schneller; mime und REST dann image/jpeg, die Daten stehen weiter in png_base64); dauer_ms und hauptthread_ms (REST X-Bild-Ms, X-Bild-Hauptthread-Ms), teile (Hauptthread: zeichnen, videopuffer, rest; daneben: wandeln, verkleinern16, skalieren, kodieren, quelle; in ms, REST X-Bild-Teile), hinweis auch als X-Bild-Hinweis; nur das Zeichnen der Oberflaeche laeuft auf dem Hauptthread. Ueber REST mit Rolle lesen hoechstens 10 Bilder in 10 s (sonst 429 bild_zu_haeufig, haeufiger nur mit Rolle steuern).",
            stufe: .lesen,
            eingabe: S.objekt([
                "max_breite": S.ganz("Hoechstens so viele Pixel breit", min: 64, max: 7680),
                "max_hoehe": S.ganz("Hoechstens so viele Pixel hoch", min: 64, max: 4320),
                "pixel": S.bool("Volle Aufloesung des Bildschirms (Retina) statt Punkte"),
                "format": S.text("png (Vorgabe) oder jpeg", aufzaehlung: ["png", "jpeg"]),
                "qualitaet": S.zahl("JPEG-Qualitaet 0.1 bis 1 (Vorgabe 0.6)", min: 0.1, max: 1),
            ]),
            ausgabe: S.ausgabe(["mime": S.text(), "breite": S.ganz(), "hoehe": S.ganz(), "png_base64": S.text(), "hinweis": S.text(), "bildschirm_pixel": S.text(),
                                "link": S.text("Deep Link zur Ansicht"), "bildschirm": S.text(), "skala": S.zahl("Pixel je Punkt im Bild"),
                                "dauer_ms": S.zahl("Dauer in der App"), "hauptthread_ms": S.zahl("davon auf dem Hauptthread")],
                               pflicht: ["mime", "breite", "hoehe", "png_base64", "link"]),
            route: Route("GET", "/ansicht/bild", antwort: .binaer(feld: "png_base64", typ: "image/png",
                                                                  kopf: Self.bildKopf.merging(["link": "X-Ansicht-Link", "bildschirm": "X-Bildschirm"]) { a, _ in a })),
            frist: .seconds(15)
        ) { a in
            try BildTakt.geteilt.pruefe()
            let f = try await app.ansichtBild(BildWahl.aus(a))
            var o = Self.bildStruktur(f)
            o["link"] = .text(f.link ?? "")
            return WerkzeugErgebnis(struktur: .objekt(o), text: "Bild \(f.breite)x\(f.hoehe), \(f.png.count) Byte, \(o["link"]?.text ?? "")",
                                    bilder: [WerkzeugBild(daten: f.png, mimeType: f.mime)])
        })

        w.append(Steuerwerkzeug(
            name: "link_oeffnen", titel: "Deep Link oeffnen",
            beschreibung: "Oeffnet einen Deep Link der App wie das System (Top Shelf, openurl): <schema>://mediathek, ://titel/<titel_id>, ://serie/<schluessel>, ://abspielen/<titel_id>?datei=<datei_id>&position=<s> (ohne position ab dem Stand des Servers), ://auswahl, ://server, ://einstellungen, ://wiedergabe. Das Schema nennt einstellungen_lesen (app.url_schema) bzw. der link von ansicht_bild. Antwort wie ansicht_lesen.",
            stufe: .interaktion,
            eingabe: S.objekt(["url": S.text("Deep Link")], pflicht: ["url"]),
            ausgabe: S.ansicht, route: Route("POST", "/link"), frist: .seconds(45)
        ) { a in
            guard let u = a["url"]?.text else { throw SteuerFehler("ungueltige_anfrage", "url fehlt.", status: 400) }
            let v = try await app.oeffneLink(u)
            return try ergebnis(v, "Jetzt: \(v.bildschirm)\(v.titel.map { " (\($0))" } ?? "")")
        })

        // MARK: Suche und Server

        w.append(Steuerwerkzeug(
            name: "suche", titel: "Suchen",
            beschreibung: "Sucht in den Dateien auf dem Geraet, in den zuletzt gespielten Adressen und (wenn verbunden) im Katalog des Servers. Treffer tragen adresse oder titel_id fuer wiedergabe_starten. Titel des Servers in seiner Reihenfolge (Guete) mit treffer_grund, originaltitel, serie und hinweis wie an der Kachel der Mediathek.",
            stufe: .lesen,
            eingabe: S.objekt(["text": S.text("Suchtext, leer = alles"), "grenze": S.ganz("Hoechstens so viele Treffer (Standard 20)", min: 1, max: 200)]),
            ausgabe: S.ausgabe(["treffer": S.liste(S.treffer)], pflicht: ["treffer"]), route: Route("GET", "/suche"), frist: .seconds(20)
        ) { a in
            let t = try await app.suche(a["text"]?.text ?? "", grenze: a["grenze"]?.ganz ?? 20)
            return try ergebnis(["treffer": t], "\(t.count) Treffer")
        })

        w.append(Steuerwerkzeug(
            name: "server_liste", titel: "Server auflisten",
            beschreibung: "Mediathek-Server im Netz (Bonjour), der eingetragene und die weiteren gekoppelten (herkunft weiterer), mit Fingerabdruck, ob verbunden/gekoppelt, server_id, schluessel (fuer server_umschalten und server_entfernen) und ampel (Erreichbarkeit: gruen, gelb, rot, grau; die geparkten werden dafuer einmal ohne Token geprobt).",
            stufe: .lesen, ausgabe: S.ausgabe(["server": S.liste(S.serverEintrag)], pflicht: ["server"]), route: Route("GET", "/server"),
            frist: .seconds(15)
        ) { _ in
            let l = await app.serverListe()
            return try ergebnis(["server": l], "\(l.count) Server")
        })

        w.append(Steuerwerkzeug(
            name: "server_verbinden", titel: "Mit Server verbinden",
            beschreibung: "Traegt einen Mediathek-Server ein (https://host:port) und prueft ihn ueber seine Selbstauskunft. fingerabdruck (SHA-256 aus Bonjour) nagelt das Zertifikat fest.",
            stufe: .interaktion, rolle: .verwalten,
            eingabe: S.objekt(["adresse": S.text("https://host:port"), "fingerabdruck": S.text("SHA-256 des Server-Zertifikats, hex")], pflicht: ["adresse"]),
            ausgabe: S.serverEintrag, route: Route("POST", "/server"), idempotent: true, frist: .seconds(20)
        ) { a in
            guard let adresse = a["adresse"]?.text else { throw WerkzeugFehler("adresse fehlt") }
            let s = try await app.serverVerbinden(adresse: adresse, fingerabdruck: a["fingerabdruck"]?.text)
            return try ergebnis(s, "Verbunden mit \(s.name) (\(s.adresse))")
        })

        w.append(Steuerwerkzeug(
            name: "server_koppeln", titel: "Mit Server koppeln",
            beschreibung: "Kopplung mit dem eingetragenen Server: ohne code anfragen (der Server zeigt einen Code), dann mit code bestaetigen. Das Token des Servers bleibt im Schluesselbund der App.",
            stufe: .interaktion, rolle: .verwalten,
            eingabe: S.objekt(["code": S.text("Code, den der Server anzeigt")]),
            ausgabe: S.ausgabe(["status": S.text()], pflicht: ["status"]), route: Route("POST", "/server/kopplung"), frist: .seconds(20)
        ) { a in
            let e = try await app.serverKoppeln(code: a["code"]?.text)
            return WerkzeugErgebnis(struktur: e, text: "Kopplung: \(e["status"]?.text ?? "?")")
        })

        w.append(Steuerwerkzeug(
            name: "server_umschalten", titel: "Auf anderen gekoppelten Server umschalten",
            beschreibung: "Serverwahl (Stufe A, docs/spike-12-mehrere-server.md): macht einen weiteren gekoppelten Server (server_liste, herkunft weiterer) zum eingetragenen, wie Wechseln auf dem Bildschirm server_wahl. Eine laufende Wiedergabe endet; der bisherige Server bleibt mit seinem Token gekoppelt; die Mediathek leert sich und laedt vom neuen (Fortschritt, Merkliste, Zwischenspeicher je Server getrennt). Ein weiterer Server kommt mit server_verbinden und server_koppeln dazu (der bisherige wird dabei geparkt, nicht vergessen). Zusammengefuehrt wird nichts.",
            stufe: .interaktion, rolle: .verwalten,
            eingabe: S.objekt(["adresse": S.text("Adresse oder server_id (schluessel aus server_liste) des weiteren Servers")], pflicht: ["adresse"]),
            ausgabe: S.serverEintrag, route: Route("POST", "/server/umschalten"), idempotent: true, frist: .seconds(20)
        ) { a in
            guard let adresse = a["adresse"]?.text else { throw WerkzeugFehler("adresse fehlt") }
            let s = try await app.serverUmschalten(adresse: adresse)
            return try ergebnis(s, "Umgeschaltet auf \(s.name) (\(s.adresse))")
        })

        w.append(Steuerwerkzeug(
            name: "server_entfernen", titel: "Entfernen eines Servers ansehen (Vorschau)",
            beschreibung: "Vorschau, was Entfernen eines gekoppelten Servers taete (Bildschirm server_wahl, server_entfernen:<schluessel>): Token, Zwischenspeicher, Profilwahl und noch nicht gemeldete Fortschritte dieses Servers werden auf dem Geraet geloescht (ausstehend nennt ihre Zahl); war er der eingetragene, zeigt die Mediathek danach den naechsten (danach) oder es ist keiner mehr eingetragen. Aendert nichts: Entfernen geht nur auf dem Bildschirm nach Bestaetigung (ueber die Steuerung 409 bestaetigung_noetig).",
            stufe: .lesen, rolle: .verwalten,
            eingabe: S.objekt(["kennung": S.text("schluessel, server_id oder adresse aus server_liste; ohne: der eingetragene")]),
            ausgabe: S.ausgabe(["probe": S.bool(), "name": S.text(), "adresse": S.text(), "schluessel": S.text(), "server_id": S.text(),
                                "aktiv": S.bool("der eingetragene (Mediathek zeigt ihn)"),
                                "ausstehend": S.ganz("noch nicht gemeldete Fortschritte, die verloren gingen"),
                                "zwischenspeicher_bytes": S.ganz(), "danach": S.objekt([:], offen: true), "text": S.text()],
                               pflicht: ["probe", "name", "adresse", "aktiv", "text"]),
            route: Route("GET", "/server/entfernen"), frist: .seconds(10)
        ) { a in
            let v = try await app.serverEntfernenVorschau(a["kennung"]?.text ?? "")
            return WerkzeugErgebnis(struktur: v, text: v["text"]?.text ?? "Vorschau")
        })

        w.append(Steuerwerkzeug(
            name: "server_trennen", titel: "Server vergessen",
            beschreibung: "Vergisst den eingetragenen Server samt Token. Zurueck nur mit neuer Kopplung.",
            stufe: .destruktiv, ausgabe: S.ausgabe(["getrennt": S.bool()], pflicht: ["getrennt"]), route: Route("DELETE", "/server"),
            idempotent: true
        ) { _ in
            try await app.serverTrennen()
            return WerkzeugErgebnis(struktur: ["getrennt": true], text: "Server vergessen")
        })

        // MARK: Geraet, Einstellungen, Protokoll

        w.append(Steuerwerkzeug(
            name: "geraet_info", titel: "Geraet und App",
            beschreibung: "Selbstauskunft: Geraet im Protokollformat (ID, Name, Art, Plattform, Faehigkeiten, Zustand), Version der App, Adressen von MCP und REST, TLS-Fingerabdruck und die Rolle des Aufrufers.",
            stufe: .lesen,
            ausgabe: S.ausgabe([
                "geraet": S.geraet,
                "steuerung": S.ausgabe(["version": S.text(), "mcp": S.liste(S.text()), "api": S.liste(S.text()),
                                        "fingerabdruck": S.text(), "lan": S.bool(), "bonjour": S.text()], pflicht: ["version", "mcp", "api", "lan"]),
                "rolle": S.text(aufzaehlung: Rolle.allCases.map(\.rawValue)),
            ], pflicht: ["geraet", "steuerung", "rolle"]),
            route: Route("GET", "/geraet")
        ) { _ in
            let g = await app.geraet()
            let d = await auskunft()
            let o: JSONWert = ["geraet": try JSONWert.aus(g), "steuerung": try JSONWert.aus(d),
                               "rolle": .text(Aufrufer.aktuell?.zugang.rolle.rawValue ?? "lesen")]
            return WerkzeugErgebnis(struktur: o, text: "\(g.name) (\(g.plattform)), Steuerung \(d.version)")
        })

        w.append(Steuerwerkzeug(
            name: "einstellungen_lesen", titel: "Einstellungen lesen",
            beschreibung: "Einstellungen der App (app.*) und der Steuerung (steuerung.*, nur in der App aenderbar).",
            stufe: .lesen, ausgabe: S.ausgabe(["einstellungen": S.liste(S.einstellung)], pflicht: ["einstellungen"]),
            route: Route("GET", "/einstellungen")
        ) { _ in
            let l = await app.einstellungen() + (await steuerEinstellungen())
            return try ergebnis(["einstellungen": l], l.map { "\($0.name)=\($0.wert.jsonText())" }.joined(separator: ", "))
        })

        w.append(Steuerwerkzeug(
            name: "einstellungen_setzen", titel: "Einstellung setzen",
            beschreibung: "Setzt eine Einstellung der App (Name aus einstellungen_lesen). steuerung.* (an/aus, LAN) laesst sich nur in der App aendern, damit ein Client sich nicht selbst weiter oeffnet.",
            stufe: .interaktion, rolle: .verwalten,
            eingabe: S.objekt(["name": S.text("z. B. app.autoplay"), "wert": ["description": "Neuer Wert, Typ wie in einstellungen_lesen"]],
                              pflicht: ["name", "wert"]),
            ausgabe: S.einstellung, route: Route("PATCH", "/einstellungen"), idempotent: true
        ) { a in
            guard let name = a["name"]?.text, let wert = a["wert"] else { throw WerkzeugFehler("name und wert noetig") }
            if name.hasPrefix("steuerung.") {
                throw SteuerFehler("nur_in_der_app", "\(name) laesst sich nur in der App aendern (Einstellungen, API & MCP).", status: 403)
            }
            let e = try await app.setzeEinstellung(name, wert: wert)
            return try ergebnis(e, "\(e.name)=\(e.wert.jsonText())")
        })

        w.append(Steuerwerkzeug(
            name: "zuletzt_leeren", titel: "Verlauf leeren",
            beschreibung: "Leert die Liste der zuletzt gespielten Adressen.",
            stufe: .destruktiv, ausgabe: S.ausgabe(["geleert": S.bool()], pflicht: ["geleert"]), route: Route("DELETE", "/zuletzt"),
            idempotent: true
        ) { _ in
            await app.zuletztLeeren()
            return WerkzeugErgebnis(struktur: ["geleert": true], text: "Verlauf geleert")
        })

        w.append(Steuerwerkzeug(
            name: "protokoll_lesen", titel: "Protokoll lesen",
            beschreibung: "Letzte Zeilen des Protokolls von App und Steuerung (Werkzeug-Aufrufe, Anmeldefehler, Kopplungen, Wiedergabe), neueste zuletzt.",
            stufe: .lesen,
            eingabe: S.objekt(["anzahl": S.ganz("Standard 50", min: 1, max: 500), "filter": S.text("Nur Zeilen mit diesem Text")]),
            ausgabe: S.ausgabe(["zeilen": S.liste(S.protokollZeile)], pflicht: ["zeilen"]), route: Route("GET", "/protokoll")
        ) { a in
            let z = Audit.letzte(a["anzahl"]?.ganz ?? 50, filter: a["filter"]?.text)
            return try ergebnis(["zeilen": z], z.suffix(5).map { "\($0.zeit) \($0.stufe) \($0.text)" }.joined(separator: "\n"))
        })

        // MARK: Zugaenge

        let zugangJSON: @Sendable (Zugang) -> JSONWert = { z in
            var o: [String: JSONWert] = ["id": .text(z.id), "name": .text(z.name), "rolle": .text(z.rolle.rawValue),
                                         "erstellt": .text(Zeit.text(z.erstellt)), "herkunft": .text(z.herkunft)]
            if let a = z.ablauf { o["ablauf"] = .text(Zeit.text(a)) }
            if let n = zugaenge.nutzung(z.id) {
                o["zuletzt"] = .text(Zeit.text(n.zuletzt))
                if let ad = n.adresse { o["adresse"] = .text(ad) }
            }
            return .objekt(o)
        }

        w.append(Steuerwerkzeug(
            name: "zugaenge_auflisten", titel: "Zugaenge auflisten",
            beschreibung: "Gekoppelte Clients mit Rolle, Ablauf und letzter Nutzung (ohne Tokens).",
            stufe: .lesen, rolle: .verwalten, ausgabe: S.ausgabe(["zugaenge": S.liste(S.zugang)], pflicht: ["zugaenge"]),
            route: Route("GET", "/zugaenge")
        ) { _ in
            let l = zugaenge.alle
            return WerkzeugErgebnis(struktur: ["zugaenge": .liste(l.map(zugangJSON))], text: l.map { "\($0.id) \($0.name) (\($0.rolle.rawValue))" }.joined(separator: ", "))
        })

        w.append(Steuerwerkzeug(
            name: "zugang_rolle_setzen", titel: "Rolle eines Zugangs setzen",
            beschreibung: "Aendert die Rolle eines Zugangs (lesen, steuern, verwalten).",
            stufe: .interaktion, rolle: .verwalten,
            eingabe: S.objekt(["id": S.text("Zugang-ID aus zugaenge_auflisten"), "rolle": S.text(aufzaehlung: Rolle.allCases.map(\.rawValue))],
                              pflicht: ["id", "rolle"]),
            ausgabe: S.zugang, route: Route("PATCH", "/zugaenge/{id}"), idempotent: true
        ) { a in
            guard let id = a["id"]?.text, let r = a["rolle"]?.text.flatMap(Rolle.init(rawValue:)) else { throw WerkzeugFehler("id und rolle noetig") }
            try zugaenge.setzeRolle(id, r)
            guard let z = zugaenge.alle.first(where: { $0.id == id }) else { throw WerkzeugFehler("Zugang \(id) fehlt") }
            return WerkzeugErgebnis(struktur: zugangJSON(z), text: "\(z.name): \(z.rolle.rawValue)")
        })

        w.append(Steuerwerkzeug(
            name: "zugang_widerrufen", titel: "Zugang widerrufen",
            beschreibung: "Widerruft einen Zugang; sein Token gilt sofort nicht mehr. Auch der eigene Zugang laesst sich widerrufen.",
            stufe: .destruktiv,
            eingabe: S.objekt(["id": S.text("Zugang-ID aus zugaenge_auflisten")], pflicht: ["id"]),
            ausgabe: S.zugang, route: Route("DELETE", "/zugaenge/{id}")
        ) { a in
            guard let id = a["id"]?.text else { throw WerkzeugFehler("id fehlt") }
            let z = try zugaenge.widerrufe(id)
            return WerkzeugErgebnis(struktur: zugangJSON(z), text: "Widerrufen: \(z.name)")
        })

        w.append(Steuerwerkzeug(
            name: "token_erneuern", titel: "Eigenes Token erneuern",
            beschreibung: "Gibt dem eigenen Zugang ein neues Token mit derselben Rolle und derselben Laufzeit ab jetzt; das bisherige gilt sofort nicht mehr. Vor dem Ablauf aufrufen (ablauf steht in zugang); ein abgelaufenes Token heisst neu koppeln.",
            stufe: .interaktion, rolle: .lesen,
            ausgabe: S.ausgabe(["zugang": S.zugang, "token": S.text("Neues Bearer-Token, wird nur dieses eine Mal gezeigt")], pflicht: ["zugang", "token"]),
            route: Route("POST", "/tokens/erneuern")
        ) { _ in
            guard let wer = Aufrufer.aktuell else { throw WerkzeugFehler("Kein angemeldeter Aufrufer") }
            let (z, token) = try zugaenge.erneuere(wer.zugang.id)
            Audit.info("\(wer.weg) Token erneuert: \(z.name) (\(wer.zugang.id) -> \(z.id))")
            return WerkzeugErgebnis(struktur: ["zugang": zugangJSON(z), "token": .text(token)],
                                    text: "Neues Token fuer \(z.name)\(z.ablauf.map { ", gueltig bis " + Zeit.text($0) } ?? ""); das alte gilt nicht mehr.")
        })

        w.append(Steuerwerkzeug(
            name: "kopplung_lesen", titel: "Offene Kopplung lesen",
            beschreibung: "Ob gerade eine Kopplung auf ihre PIN wartet (die PIN selbst steht nur auf dem Bildschirm).",
            stufe: .lesen, rolle: .verwalten,
            ausgabe: S.ausgabe(["offen": S.bool(), "id": S.text(), "geraet_name": S.text(), "gueltig_bis": S.text(), "fehlversuche": S.ganz()],
                               pflicht: ["offen"]),
            route: Route("GET", "/kopplung")
        ) { _ in
            guard let o = kopplung.offeneAnfrage else { return WerkzeugErgebnis(struktur: ["offen": false], text: "Keine Kopplung offen") }
            return WerkzeugErgebnis(struktur: ["offen": true, "id": .text(o.id), "geraet_name": .text(o.geraetName),
                                               "gueltig_bis": .text(Zeit.text(o.gueltigBis)), "fehlversuche": .ganz(o.fehlversuche)],
                                    text: "Wartet: \(o.geraetName)")
        })

        w.append(Steuerwerkzeug(
            name: "kopplung_abbrechen", titel: "Offene Kopplung abbrechen",
            beschreibung: "Verwirft eine wartende Kopplung (die PIN verschwindet vom Bildschirm).",
            stufe: .interaktion, rolle: .verwalten,
            ausgabe: S.ausgabe(["abgebrochen": S.bool()], pflicht: ["abgebrochen"]), route: Route("DELETE", "/kopplung"), idempotent: true
        ) { _ in
            let war = kopplung.offeneAnfrage != nil
            kopplung.abbrechen()
            return WerkzeugErgebnis(struktur: ["abgebrochen": .bool(war)], text: war ? "Kopplung verworfen" : "Keine Kopplung offen")
        })

        return SteuerKatalog(werkzeuge: w)
    }
}

struct Ausgefuehrt: Encodable {
    var quittung: BefehlQuittung
    var zustand: Wiedergabezustand
}

/// Spur einer Art nach Nummer oder Sprache; nil, wenn beides fehlt. Nicht abspielbare Spuren: nicht_unterstuetzt.
@MainActor
func waehle(_ app: any AppSteuerung, art: String, spur: Int?, sprache: String?) throws -> Spur? {
    let alle = app.spuren().filter { $0.art == art }
    let wort = art == "audio" ? "Tonspur" : "Untertitelspur"
    if let n = spur {
        guard let s = alle.first(where: { $0.nummer == n }) else {
            throw SteuerFehler("ungueltige_anfrage", "\(wort) \(n) gibt es nicht (\(alle.map { String($0.nummer) }.joined(separator: ", ")); siehe spuren_auflisten).", status: 400)
        }
        guard s.abspielbar else { throw SteuerFehler("nicht_unterstuetzt", "\(wort) \(n) (\(s.codec)) ist auf diesem Geraet nicht abspielbar: \(s.details)") }
        return s
    }
    guard let sprache, !sprache.isEmpty else { return nil }
    let passend = alle.filter { Sprache.gleich($0.sprache, sprache) }
    guard !passend.isEmpty else {
        throw SteuerFehler("nicht_gefunden", "Keine \(wort) in \(sprache) (vorhanden: \(Set(alle.map(\.sprache)).sorted().joined(separator: ", "))).", status: 404)
    }
    // Standardspur zuerst, dann nicht erzwungene (wer eine Sprache waehlt, will den ganzen Text); sonst Reihenfolge der Spuren
    let rang = { (s: Spur) in (s.standard ? 0 : 2) + (s.erzwungen == true ? 1 : 0) }
    guard let s = passend.filter(\.abspielbar).enumerated().sorted(by: { (rang($0.element), $0.offset) < (rang($1.element), $1.offset) })
        .first?.element else {
        throw SteuerFehler("nicht_unterstuetzt", "\(wort) in \(sprache) gibt es nur als \(passend.map(\.codec).joined(separator: ", ")), das ist hier nicht abspielbar.")
    }
    return s
}

func ergebnis<T: Encodable>(_ wert: T, _ text: String) throws -> WerkzeugErgebnis {
    WerkzeugErgebnis(struktur: try JSONWert.aus(wert), text: text)
}

/// Argumente in einen Typ; Fehler als Werkzeugfehler mit Feldpfad.
func lies<T: Decodable>(_ a: JSONWert, _ typ: T.Type) throws -> T {
    do { return try a.als(T.self) } catch let f as DecodingError {
        func pfad(_ p: [CodingKey]) -> String { p.isEmpty ? "(Wurzel)" : p.map(\.stringValue).joined(separator: ".") }
        switch f {
        case .keyNotFound(let k, let c): throw WerkzeugFehler("Argument \(pfad(c.codingPath + [k])) fehlt.")
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c):
            throw WerkzeugFehler("Argument \(pfad(c.codingPath)) passt nicht: \(c.debugDescription)")
        @unknown default: throw WerkzeugFehler("Argumente passen nicht: \(f)")
        }
    }
}

func uhr(_ s: Double) -> String {
    let t = Int(s.isFinite ? max(0, s) : 0)
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

extension SteuerKatalog {
    /// Felder von `bildschirmfoto`/`ansicht_bild`, die REST als Kopfzeilen neben dem Bild nennt.
    static let bildKopf = ["hinweis": "X-Bild-Hinweis", "dauer_ms": "X-Bild-Ms", "hauptthread_ms": "X-Bild-Hauptthread-Ms",
                                   "teile": "X-Bild-Teile"]

    static func bildStruktur(_ f: Bildschirmfoto) -> [String: JSONWert] {
        var o: [String: JSONWert] = ["mime": .text(f.mime), "breite": .ganz(f.breite), "hoehe": .ganz(f.hoehe),
                                     "png_base64": .text(f.png.base64EncodedString())]
        if let h = f.hinweis { o["hinweis"] = .text(h) }
        if let b = f.bildschirm { o["bildschirm"] = .text(b) }
        if let k = f.skala { o["skala"] = .zahl(k) }
        if let b = f.bildschirmPixel { o["bildschirm_pixel"] = .text(b) }
        if let d = f.dauerMs { o["dauer_ms"] = .zahl((d * 10).rounded() / 10) }
        if let d = f.hauptthreadMs { o["hauptthread_ms"] = .zahl((d * 10).rounded() / 10) }
        if let t = f.teile { o["teile"] = .text(t) }
        return o
    }
}
