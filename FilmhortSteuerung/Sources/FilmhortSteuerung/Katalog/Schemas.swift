import FilmhortProtokoll

/// JSON-Schemas der Werkzeuge. Was es im Protokoll gibt (Wiedergabezustand, Steuerbefehl, Geraet,
/// Faehigkeiten, BefehlQuittung), steht hier in derselben Form wie in protokoll/openapi.yaml; ein Test
/// prueft die Felder gegen die Typen aus FilmhortProtokoll.
public enum Schemas {
    static func objekt(_ e: [String: JSONWert], pflicht: [String] = [], offen: Bool = false) -> JSONWert {
        var o: [String: JSONWert] = ["type": "object", "properties": .objekt(e)]
        if !pflicht.isEmpty { o["required"] = .liste(pflicht.sorted().map { .text($0) }) }
        if !offen { o["additionalProperties"] = false }
        return .objekt(o)
    }

    /// Ausgabe: unbekannte Felder sind erlaubt (Erweiterbarkeit innerhalb von v1).
    static func ausgabe(_ e: [String: JSONWert], pflicht: [String]) -> JSONWert { objekt(e, pflicht: pflicht, offen: true) }

    static func liste(_ items: JSONWert, _ beschreibung: String? = nil) -> JSONWert {
        var o: [String: JSONWert] = ["type": "array", "items": items]
        if let beschreibung { o["description"] = .text(beschreibung) }
        return .objekt(o)
    }

    static func text(_ beschreibung: String? = nil, aufzaehlung: [String]? = nil) -> JSONWert {
        var o: [String: JSONWert] = ["type": "string"]
        if let beschreibung { o["description"] = .text(beschreibung) }
        if let aufzaehlung { o["enum"] = .liste(aufzaehlung.map { .text($0) }) }
        return .objekt(o)
    }

    static func zahl(_ beschreibung: String? = nil, min: Double? = nil, max: Double? = nil) -> JSONWert {
        var o: [String: JSONWert] = ["type": "number"]
        if let beschreibung { o["description"] = .text(beschreibung) }
        if let min { o["minimum"] = .zahl(min) }
        if let max { o["maximum"] = .zahl(max) }
        return .objekt(o)
    }

    static func ganz(_ beschreibung: String? = nil, min: Int? = nil, max: Int? = nil) -> JSONWert {
        var o: [String: JSONWert] = ["type": "integer"]
        if let beschreibung { o["description"] = .text(beschreibung) }
        if let min { o["minimum"] = .ganz(min) }
        if let max { o["maximum"] = .ganz(max) }
        return .objekt(o)
    }

    static func bool(_ beschreibung: String? = nil) -> JSONWert {
        beschreibung.map { ["type": "boolean", "description": .text($0)] } ?? ["type": "boolean"]
    }

    public static let leer: JSONWert = objekt([:])

    // MARK: Aus protokoll/openapi.yaml

    /// `Wiedergabezustand` (ohne `null` auf oberster Ebene: die App hat immer einen Zustand).
    public static let wiedergabezustand: JSONWert = ausgabe([
        "status": text(aufzaehlung: WiedergabeStatus.bekannt.map(\.rawValue)),
        "titel_id": ["type": ["string", "null"]],
        "datei_id": ["type": ["string", "null"]],
        "position": ["type": ["number", "null"], "description": "Sekunden"],
        "dauer": ["type": ["number", "null"], "description": "Sekunden"],
        "audio_spur": ["type": ["integer", "null"]],
        "untertitel_spur": ["type": ["integer", "null"]],
        "meldung": ["type": ["string", "null"], "description": "Bei status fehler"],
        "lautstaerke": ["type": ["number", "null"], "minimum": 0, "maximum": 1],
        "zeit": text("RFC 3339, UTC"),
    ], pflicht: ["status", "zeit"])

    /// `Steuerbefehl`.
    public static let steuerbefehl: JSONWert = objekt([
        "befehl": text("pause, weiter, stopp, springen (position), relativ (sekunden), kapitel (kapitel), audio_spur (spur), untertitel (spur, ohne = aus), lautstaerke (wert)",
                       aufzaehlung: Befehl.bekannt.map(\.rawValue)),
        "position": zahl("Bei springen: Ziel in Sekunden", min: 0),
        "sekunden": zahl("Bei relativ: vor (+) oder zurueck (-)"),
        "kapitel": ganz("Bei kapitel: Nummer (1-basiert, siehe kapitel_auflisten)", min: 1),
        "spur": ["type": ["integer", "null"], "description": "Bei audio_spur/untertitel: Spurnummer aus spuren_auflisten; bei untertitel ohne spur (oder null) aus"],
        "wert": zahl("Bei lautstaerke: 0 bis 1", min: 0, max: 1),
    ], pflicht: ["befehl"])

    public static let befehlQuittung: JSONWert = ausgabe([
        "befehl_id": text(), "geraet_id": text(), "zugestellt_am": text("RFC 3339, UTC"),
    ], pflicht: ["befehl_id", "geraet_id", "zugestellt_am"])

    public static let faehigkeiten: JSONWert = ausgabe([
        "container": liste(text()), "video": liste(text()), "hdr": liste(text()), "audio": liste(text()),
        "audio_durchreichen": liste(text()), "untertitel": liste(text()),
        "max_bitrate": ["type": ["integer", "null"]],
        "max_aufloesung": ["type": ["object", "null"], "properties": ["breite": ["type": "integer"], "hoehe": ["type": "integer"]]],
        "bildraten": liste(["type": "number"]),
    ], pflicht: ["container", "video", "audio"])

    public static let geraet: JSONWert = ausgabe([
        "id": text(), "name": text(), "art": text(aufzaehlung: GeraetArt.bekannt.map(\.rawValue)), "plattform": text(),
        "verbunden": bool(), "zuletzt_verbunden": ["type": ["string", "null"]], "steuerbar": bool(),
        "faehigkeiten": faehigkeiten, "zustand": wiedergabezustand,
    ], pflicht: ["id", "name", "art", "plattform", "verbunden"])

    // MARK: Eigene Typen (Fassade)

    static let spur: JSONWert = ausgabe([
        "nummer": ganz(), "art": text(aufzaehlung: ["video", "audio", "untertitel", "andere"]), "codec": text(),
        "sprache": text(), "name": text(), "standard": bool(), "abspielbar": bool(), "gewaehlt": bool(), "details": text(),
        "quelle": text("Nur Untertitel: container (in der Datei), server_bilder (PNG vom Server), datei (Untertiteldatei neben dem Film, Spur ab 10001)",
                       aufzaehlung: ["container", "server_bilder", "datei"]),
        "erzwungen": bool("Nur Untertitel: nur fremdsprachige Stellen (forced)"),
        "sdh": bool("Nur Untertitel: fuer Hoergeschaedigte"),
        "datei": text("Nur Untertiteldateien: Name neben dem Film"),
        "erkannt": bool("Nur Untertiteldateien: vom Server per Texterkennung aus einer Bildspur (untertitel_erkennen, ….ocr.vtt)"),
    ], pflicht: ["nummer", "art", "codec", "sprache", "standard", "abspielbar", "gewaehlt", "details"])

    static let glaettung: JSONWert = ausgabe([
        "modus": text("Wunsch; automatisch ist der Standard", aufzaehlung: GlaettungsStand.wuensche),
        "aktiv": text(aufzaehlung: GlaettungsStand.modi),
        "problem": text("Warum die Glaettung nicht greift"), "verfuegbar": liste(text(aufzaehlung: GlaettungsStand.modi)),
        "gewaehlt": text("Modus der laufenden Wiedergabe", aufzaehlung: GlaettungsStand.modi),
        "automatisch": bool("Von der Automatik gewaehlt"), "grund": text("Warum dieser Modus (Probe, Budget, HDR, Dolby Vision)"),
        "ruht": bool("Rueckfall auf die Originalrate, Wiederanlauf nach 2 Minuten ruhig"),
        "probe_laeuft": bool(), "probe_geraet": text(), "probe_system": text(),
        "probe": liste(objekt([
            "modus": text(aufzaehlung: GlaettungsStand.modi), "klasse": text("720p, 1080p, 2160p; 2160p@1080p und 2160p@720p: 4K-Quelle in Arbeitsgroesse, mit Verkleinern und Hochskalieren gemessen (ab Probe 4); 540p nur Messung (Arbeitsgroesse, hoheQualitaet auf langsamen Geraeten)", aufzaehlung: ["540p", "720p", "1080p", "2160p", "2160p@1080p", "2160p@720p"]),
            "lauffaehig": bool(), "ms": zahl("Je Bildpaar in der Probe (ab Probe 3 Median der drei Blockmittel)"),
            "ms_bloecke": liste(zahl(), "Blockmittel der Probe (ab Probe 3, je 8 Aufrufe nach dem Aufwaermen)"),
            "aufwaerm_aufrufe": ganz("Ungewertete Aufrufe zum Aufwaermen (mindestens 4 und 0,5 s)"),
            "ms_skalierung": zahl("Zeilen 2160p@…: Anteil von Verkleinern (ein Quellbild) und Hochskalieren (zwei Zwischenbilder) an ms"), "ms_laufend": zahl("Mittel je Paar der letzten gesunden Wiedergabe"),
            "ms_laufend_vom": text("Zeitpunkt von ms_laufend (ISO 8601); gilt bis zum Neustart des Geraets, hoechstens 7 Tage"),
            "ms_laufend_verworfen": text("Zuletzt verworfene laufende Messung mit Grund (Anzeige verborgen, Ton-Problem, Last, Notlauf, Ruhe-Anteil, gealtert)"),
            "echtzeit": bool("Fuer 23,976 Bilder/s in Echtzeit"), "zehn_bit": bool("Haelt 10 Bit (HDR10)"), "grund": text(),
        ], pflicht: ["modus", "klasse", "lauffaehig", "echtzeit", "zehn_bit"]), "Glaettungsprobe dieses Geraets"),
        "strom": objekt([
            "stromsparen": bool(), "akku_prozent": ganz("Ladung, fehlt wenn unbekannt"), "am_netz": bool("Laedt oder voll"),
            "grund": text("iPhone/iPad: Stromsparmodus oder Akku unter 20 % ohne Netz, dann keine Glaettung bzw. Ruhe"),
            "ruht": bool("Wandler ruht wegen Strom, Wiederanlauf, wenn der Zustand endet"),
        ], pflicht: ["stromsparen", "ruht"]),
        "schonung": objekt([
            "anzeige": text("Warum niemand das Bild sieht (Fenster verdeckt, Bildschirm aus, App im Hintergrund); fehlt: sichtbar"),
            "thermik": text("Thermik des Geraets; serious und critical: Ruhe", aufzaehlung: ["nominal", "fair", "serious", "critical", "?"]),
            "gruende": liste(text(), "Alle Gruende fuer Ruhe ohne Rueckfall (Anzeige, Thermik, Strom); leer: keiner"),
            "ruht": bool("Wandler ruht deswegen (Quellbilder, kein Prozessor); Wiederanlauf ohne Neustart, wenn kein Grund mehr besteht"),
        ], pflicht: ["thermik", "gruende", "ruht"]),
    ], pflicht: ["modus", "aktiv", "verfuegbar"])

    static let kapitel: JSONWert = ausgabe([
        "nummer": ganz("1-basiert"), "titel": text(), "start": zahl("Sekunden"), "ende": zahl("Sekunden"),
    ], pflicht: ["nummer", "start"])

    static func rahmen(_ beschreibung: String) -> JSONWert {
        var o = ausgabe(["x": zahl("Punkte, Ursprung oben links"), "y": zahl(), "breite": zahl(), "hoehe": zahl()],
                        pflicht: ["x", "y", "breite", "hoehe"])
        if case .objekt(var e) = o { e["description"] = .text(beschreibung); o = .objekt(e) }
        return o
    }

    static let ansicht: JSONWert = ausgabe([
        "bildschirm": text("server = Serverwahl (im Netz gefunden, Adresse, Verbinden); server_stand = Einstellungen > Server-Stand "
                           + "mit Quellen und deren Links; server_wahl = gekoppelte Server mit Ampel",
                           aufzaehlung: ["auswahl", "server", "mediathek", "serie", "titel", "wiedergabe", "einstellungen", "steuerung",
                                         "auftraege", "nicht_abspielbar", "server_stand", "server_wahl", "profilwahl", "wiederherstellen",
                                         "einrichtung"]),
        "eingeblendet": liste(text(), "Eingeblendete Teile, z. B. bedienung, spuren, kopplung"),
        "fokus": text("Element mit Fokus (tvOS: Fokus-Engine) bzw. zuletzt aktiviert"),
        "elemente": liste(ausgabe([
            "id": text("Fuer ansicht_navigieren (aktivieren, auswahl, fokus)"),
            "art": text(aufzaehlung: ["knopf", "eintrag", "textfeld", "schalter", "text"]),
            "text": text(), "aktiv": bool(), "details": text("Zusatz: Jahr, Laufzeit, Spielbarkeit …"),
            "rahmen": rahmen("Rechteck im Fenster, wenn die Ansicht es meldet und das Element im Fenster liegt (Build 12)"),
        ], pflicht: ["id", "art", "text", "aktiv"])),
        "fokus_rahmen": rahmen("Rechteck des Elements mit Fokus im Fenster (tvOS: Fokus-Engine; Build 12)"),
        "fenster_breite": zahl("Fenster in Punkten: Bezug fuer rahmen und fokus_rahmen, Flaeche des Bildes aus ansicht_bild"),
        "fenster_hoehe": zahl("Punkte"),
        "breite": zahl("Punkte"), "hoehe": zahl("Punkte"),
        "titel": text("Ueberschrift des Bildschirms"),
        "pfad": liste(text(), "Weg dorthin, z. B. auswahl, mediathek, titel:tit-7"),
        "auswahl": text("Hervorgehobenes Element"),
        "suche": text("Suchtext der Mediathek"),
        "mehr": bool("Weitere Eintraege mit nachladen"),
        "hinweis": text("Laedt, Fehler des Servers …"),
    ], pflicht: ["bildschirm", "eingeblendet", "elemente", "breite", "hoehe"])

    static let treffer: JSONWert = ausgabe([
        "art": text(aufzaehlung: ["datei", "zuletzt", "titel"]), "name": text(),
        "adresse": text("Fuer wiedergabe_starten.adresse"), "titel_id": text("Fuer wiedergabe_starten.titel_id"), "jahr": ganz(),
        "treffer_grund": text("Nur Titel vom Server mit Suchtext: worueber die Suche traf (treffer_grund des Servers; offene Werteliste)"),
        "originaltitel": text(), "serie": text("Folge: Serie und SxxEyy"),
        "hinweis": text("Hinweis wie an der Kachel (Originaltitel, Besetzung, Regie, Folge einer Serie, ...); fehlt bei Treffern im Titel"),
    ], pflicht: ["art", "name"])

    static let serverEintrag: JSONWert = ausgabe([
        "name": text(), "adresse": text(), "herkunft": text(aufzaehlung: ["bonjour", "eingetragen", "weiterer"]),
        "fingerabdruck": text("SHA-256 des TLS-Zertifikats"), "verbunden": bool(), "gekoppelt": bool(),
        "geraet_id": text("ID dieses Geraets beim Server"),
        "server_weg": text("Befehle ueber den Server: verbunden, getrennt (…), angehalten (…), abgelehnt (…), aus"),
        "server_id": text("Kennung des Servers (GET /server), wenn bekannt"),
        "schluessel": text("Fuer server_umschalten und server_entfernen: server_id, sonst adresse"),
        "ampel": text("Erreichbarkeit gekoppelter Server", aufzaehlung: ["gruen", "gelb", "rot", "grau"]),
    ], pflicht: ["name", "adresse", "herkunft", "verbunden", "gekoppelt"])

    static let einstellung: JSONWert = ausgabe([
        "name": text(), "wert": [:], "typ": text(aufzaehlung: ["boolean", "integer", "number", "string"]),
        "beschreibung": text(), "aenderbar": bool("false: nur in der App aenderbar"),
    ], pflicht: ["name", "wert", "typ", "beschreibung", "aenderbar"])

    static let zugang: JSONWert = ausgabe([
        "id": text(), "name": text(), "rolle": text(aufzaehlung: Rolle.allCases.map(\.rawValue)),
        "erstellt": text(), "ablauf": text(), "herkunft": text(aufzaehlung: ["kopplung", "app", "start"]),
        "zuletzt": text(), "adresse": text(),
    ], pflicht: ["id", "name", "rolle", "erstellt", "herkunft"])

    static let protokollZeile: JSONWert = ausgabe([
        "zeit": text(), "stufe": text(aufzaehlung: ["info", "warnung", "fehler"]), "text": text(),
    ], pflicht: ["zeit", "stufe", "text"])

    static let versatz = ausgabe(["ton_ms": ganz("Tonversatz, positiv = spaeter"), "untertitel_ms": ganz("Untertitelversatz, positiv = spaeter"),
                                  "fassung": text("Schluessel, unter dem der Versatz gemerkt wird"), "gespeichert": bool(),
                                  "am_server": bool("Fassung vom Server: Versatz liegt dort (fuer alle Geraete); false = Server kennt ihn nicht, nur lokal"),
                                  "min_ms": ganz(), "max_ms": ganz(), "schritt_ms": ganz()],
                                 pflicht: ["ton_ms", "untertitel_ms", "gespeichert"])

    static let untertitelStil = objekt(["groesse": zahl(), "farbe": text(), "hintergrund": text(), "position": text(), "bildgroesse": zahl()], offen: true)
    static let untertitelDarstellung = ausgabe(["wirksam": untertitelStil, "quelle": objekt([:], offen: true), "system": untertitelStil,
                                                "einstellung": untertitelStil, "wiedergabe": untertitelStil],
                                               pflicht: ["wirksam", "quelle"])

    static let glaettungVergleich = ausgabe([
        "aus": bool("Zwischenbilder gerade aus (Vergleich)"),
        "modus": text("Modus des Wandlers", aufzaehlung: GlaettungsStand.modi),
        "arbeitsgroesse": text("Arbeitsgroesse des Prozessors, fehlt bei Quellgroesse"),
        "prozessor_ms": zahl("Prozessorzeit je Bildpaar, gleitend (0 vor dem ersten Aufruf)"),
        "prozessor_ms_mittel": zahl("Prozessorzeit je Bildpaar, Mittel seit dem Anlegen"),
        "ausgabe_bilder_s": zahl("Ausgaberate mit Zwischenbildern"), "quelle_bilder_s": zahl("Bildrate der Quelle"),
        "ruht": bool("Glaettung ruht ohnehin (Schonung, Rueckfall)"), "problem": text(),
        "umschaltungen": ganz("Umschaltungen mit diesem Wandler"), "einblendung": text("Text ueber dem Bild")],
        pflicht: ["aus", "modus", "prozessor_ms", "prozessor_ms_mittel", "ruht", "umschaltungen", "einblendung"])
    static let schlummer = ausgabe(["aktiv": bool(), "art": text(aufzaehlung: ["minuten", "kapitelende", "titelende"]),
                                    "rest_s": zahl("Sekunden bis zum Anhalten"), "endet": text("ISO 8601")], pflicht: ["aktiv"])
    static let bildImBild = ausgabe(["unterstuetzt": bool("Plattform und Geraet koennen Bild-in-Bild"),
                                     "moeglich": bool("Jetzt startbar"), "aktiv": bool(),
                                     "automatisch": bool("iOS: Start beim Wechsel zum Home-Bildschirm"),
                                     "fehler": text("Letzter Fehler beim Start")],
                                    pflicht: ["unterstuetzt", "moeglich", "aktiv", "automatisch"])
}
