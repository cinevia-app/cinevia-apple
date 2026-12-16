import FilmhortProtokoll
import Foundation

/// Spielt die App nach, ohne Engine und Oberflaeche: fuer Tests, die Golden-Datei und den Probedienst
/// (`steuerung-werkzeug dienst`). Verhaelt sich wie die App, nur mit erfundener Zeit.
@MainActor
public final class AppAttrappe: AppSteuerung {
    public var status: WiedergabeStatus = .leer
    public var position: Double = 0
    public var dauer: Double = 0
    public var adresse: String?
    public var audio: Int? = nil
    public var untertitel: Int?
    public var lautstaerke: Double = 1
    public var bildschirm = "auswahl"
    public var eingeblendet: [String] = []
    public var fokus: String?
    public var feld = ""
    public var schlange: [String] = []
    public var zuletzt: [String] = []
    public var autoplay = true
    public var server: ServerEintrag?

    public init() {}

    public func geraet() -> Geraet {
        Geraet(id: "app-test", name: "Testgeraet", art: .rechner, plattform: "macos", verbunden: true, steuerbar: true,
               faehigkeiten: Faehigkeiten(container: ["mkv", "m2ts"], video: ["hevc", "h264"], audio: ["ac3", "eac3", "aac"]),
               zustand: zustand())
    }

    public func zustand() -> Wiedergabezustand {
        Wiedergabezustand(status: status, position: adresse == nil ? nil : position, dauer: adresse == nil ? nil : dauer,
                          audioSpur: audio, untertitelSpur: untertitel, lautstaerke: lautstaerke, zeit: Zeit.text(Date()))
    }

    public func spuren() -> [Spur] {
        guard adresse != nil else { return [] }
        return [Spur(nummer: 1, art: "video", codec: "HEVC", sprache: "und", standard: true, abspielbar: true, gewaehlt: true, details: "3840x2160"),
                Spur(nummer: 2, art: "audio", codec: "E-AC-3", sprache: "deu", standard: true, abspielbar: true, gewaehlt: audio == 2, details: "5.1"),
                Spur(nummer: 3, art: "audio", codec: "AC-3", sprache: "eng", standard: false, abspielbar: true, gewaehlt: audio == 3, details: "5.1"),
                Spur(nummer: 4, art: "audio", codec: "DTS", sprache: "fre", standard: false, abspielbar: true, gewaehlt: audio == 4, details: "5.1 Kern"),
                Spur(nummer: 5, art: "audio", codec: "TrueHD", sprache: "jpn", standard: false, abspielbar: false, gewaehlt: false,
                     details: "nicht spielbar, kein AC-3-Kern"),
                Spur(nummer: 6, art: "untertitel", codec: "SRT", sprache: "ger", standard: false, abspielbar: true, gewaehlt: untertitel == 6, details: "Text"),
                Spur(nummer: 7, art: "untertitel", codec: "PGS", sprache: "eng", standard: false, abspielbar: false, gewaehlt: false,
                     details: "Bild-Untertitel: Anzeige folgt"),
                Spur(nummer: 10001, art: "untertitel", codec: "SRT", sprache: "eng", name: "Beispiel (2024).en.sdh.srt", standard: false,
                     abspielbar: true, gewaehlt: untertitel == 10001, details: "Datei (SRT, Server) · SDH", quelle: "datei",
                     erzwungen: false, sdh: true, datei: "Beispiel (2024).en.sdh.srt"),
                Spur(nummer: 10002, art: "untertitel", codec: "SRT", sprache: "ger", name: "Beispiel (2024).de.forced.srt", standard: false,
                     abspielbar: true, gewaehlt: untertitel == 10002, details: "Datei (SRT, Server) · erzwungen", quelle: "datei",
                     erzwungen: true, sdh: false, datei: "Beispiel (2024).de.forced.srt"),
                Spur(nummer: 10003, art: "untertitel", codec: "WEBVTT", sprache: "eng", name: "Beispiel (2024).en.ocr.vtt", standard: false,
                     abspielbar: true, gewaehlt: untertitel == 10003, details: "Datei (WEBVTT, Server) · erkannt", quelle: "datei",
                     erzwungen: false, sdh: false, datei: "Beispiel (2024).en.ocr.vtt", erkannt: true)]
    }

    public func kapitel() -> [Kapitel] {
        guard adresse != nil else { return [] }
        return [Kapitel(nummer: 1, titel: "Anfang", start: 0, ende: 600), Kapitel(nummer: 2, titel: "Mitte", start: 600, ende: 1200),
                Kapitel(nummer: 3, titel: "Ende", start: 1200, ende: dauer)]
    }

    public func eigenerTonweg() -> String? { nil }

    public func diagnose() async -> JSONWert {
        ["state": .text(status.rawValue), "time": .zahl(position), "rate": .zahl(status == .spielt ? 1 : 0), "duration": .zahl(dauer)]
    }

    public func starte(_ a: Wiedergabeauftrag) async throws -> Wiedergabezustand {
        switch a.quelle {
        case .adresse(let s): adresse = s
        case .titel(let id, _):
            guard server?.gekoppelt == true else { throw SteuerFehler("kein_server", "Kein gekoppelter Server, erst server_verbinden und server_koppeln.") }
            adresse = "titel:" + id
        case .playlist(let l):
            adresse = l.first
            schlange = Array(l.dropFirst())
        }
        if let s = adresse { zuletzt.removeAll { $0 == s }; zuletzt.insert(s, at: 0) }
        dauer = 1800
        position = a.position ?? 0
        audio = a.audioSpur ?? a.audioSprache.flatMap { sp in
            spuren().first { $0.art == "audio" && $0.abspielbar && Sprache.gleich($0.sprache, sp) }?.nummer
        } ?? 2
        untertitel = nil
        status = a.autoplay ? .spielt : .pausiert
        bildschirm = "wiedergabe"
        return zustand()
    }

    public func steuere(_ b: Steuerbefehl) async throws -> Wiedergabezustand {
        guard adresse != nil || b.befehl == .stopp else { throw SteuerFehler("nichts_offen", "Es laeuft nichts.", status: 409) }
        switch b.befehl {
        case .pause: status = .pausiert
        case .weiter: status = .spielt
        case .stopp:
            adresse = nil
            status = .leer
            bildschirm = "auswahl"
        case .springen:
            guard let p = b.position else { throw SteuerFehler("ungueltige_anfrage", "springen braucht position.", status: 400) }
            position = min(max(0, p), dauer)
        case .relativ:
            guard let s = b.sekunden else { throw SteuerFehler("ungueltige_anfrage", "relativ braucht sekunden.", status: 400) }
            position = min(max(0, position + s), dauer)
        case .kapitel:
            guard let k = b.kapitel, let c = kapitel().first(where: { $0.nummer == k }) else {
                throw SteuerFehler("ungueltige_anfrage", "Kapitel gibt es nicht.", status: 400)
            }
            position = c.start
        case .audioSpur:
            guard let s = b.spur, spuren().contains(where: { $0.nummer == s && $0.art == "audio" }) else {
                throw SteuerFehler("ungueltige_anfrage", "Tonspur gibt es nicht.", status: 400)
            }
            audio = s
        case .untertitel: untertitel = b.spur
        case .lautstaerke:
            guard let w = b.wert else { throw SteuerFehler("ungueltige_anfrage", "lautstaerke braucht wert.", status: 400) }
            lautstaerke = w
        default: throw SteuerFehler("unbekannt", "Befehl \(b.befehl.rawValue) unbekannt.", status: 400)
        }
        return zustand()
    }

    public var rate: Double = 1

    public func setzeGeschwindigkeit(_ r: Double) async throws -> Wiedergabezustand {
        rate = min(max(r, 0.5), 2)
        return zustand()
    }

    public func geschwindigkeit() -> Double { rate }

    public var glaettungsModus = "automatisch"
    /// Wie ein Geraet ohne hoheQualitaet (tvOS).
    public var glaettungVerfuegbar = ["aus", "niedrigeLatenz"]

    public func glaettung() -> GlaettungsStand {
        // Automatik der Attrappe: wie ein Apple TV, dessen Probe niedrigeLatenz erlaubt
        let gewaehlt = glaettungsModus == "automatisch" ? "niedrigeLatenz" : glaettungsModus
        return GlaettungsStand(modus: glaettungsModus, aktiv: adresse == nil ? "aus" : gewaehlt,
                               problem: adresse == nil && gewaehlt != "aus" ? "nichts offen" : nil, verfuegbar: glaettungVerfuegbar,
                               gewaehlt: adresse == nil ? nil : gewaehlt, automatisch: glaettungsModus == "automatisch",
                               grund: glaettungsModus == "automatisch" ? "Attrappe: niedrigeLatenz 1080p" : "fest gewaehlt",
                               ruht: false, probeLaeuft: false, probeGeraet: "Attrappe", probeSystem: "-",
                               probe: [.init(modus: "niedrigeLatenz", klasse: "1080p", lauffaehig: true, ms: 20, msLaufend: nil,
                                             echtzeit: true, zehnBit: false, grund: nil)],
                               strom: .init(stromsparen: false, akkuProzent: nil, amNetz: nil, grund: nil, ruht: false),
                               schonung: .init(anzeige: nil, thermik: "nominal", gruende: [], ruht: false))
    }

    public func setzeGlaettung(_ modus: String) async throws -> GlaettungsStand {
        guard modus == "automatisch" || glaettungVerfuegbar.contains(modus) else {
            throw SteuerFehler("nicht_unterstuetzt", "Glaettung \(modus) gibt es auf diesem Geraet nicht (\(glaettungVerfuegbar.joined(separator: ", "))).")
        }
        glaettungsModus = modus
        return glaettung()
    }

    /// A/B-Vergleich der Attrappe: umschalten, solange etwas offen ist
    public var glaettungVergleichAus = false
    public var glaettungUmschaltungen = 0

    public func glaettungUmschalten() async throws -> GlaettungsVergleichStand {
        guard adresse != nil else { throw SteuerFehler("nichts_offen", "Es laeuft nichts.", status: 409) }
        glaettungVergleichAus.toggle()
        glaettungUmschaltungen += 1
        let aus = glaettungVergleichAus
        return GlaettungsVergleichStand(aus: aus, modus: "niedrigeLatenz", arbeitsgroesse: nil, prozessorMs: 20, prozessorMsMittel: 20,
                                        ausgabeBilderS: 59.94, quelleBilderS: 23.976, ruht: false, problem: nil,
                                        umschaltungen: glaettungUmschaltungen,
                                        einblendung: aus ? "Zwischenbilder AUS (Vergleich) · Quelle 23,976/s"
                                            : "Zwischenbilder AN · niedrigeLatenz · volle Größe · 20 ms je Paar · 59,94/s")
    }

    public func warteschlange() -> [String] { schlange }

    /// Mediathek der Attrappe (wie ein gekoppelter Server).
    public var titelListe: [(id: String, titel: String, jahr: Int)] = [("tit-1", "Alien Covenant", 2017), ("tit-2", "Amélie", 2001),
                                                                      ("tit-3", "Arrival", 2016)]
    /// Weg der Navigation unterhalb der Auswahl: "mediathek", "titel:<id>", "server".
    public var pfad: [String] = []
    public var suchtext = ""
    public var auswahl: String?

    var sichtbareTitel: [(id: String, titel: String, jahr: Int)] {
        titelListe.filter { suchtext.isEmpty || $0.titel.localizedCaseInsensitiveContains(suchtext) }
    }

    public func ansicht() -> Ansicht {
        var e: [Ansicht.Element] = []
        var b = bildschirm
        var titel: String?
        if bildschirm == "auswahl", let oben = pfad.last {
            if oben == "mediathek" {
                b = "mediathek"
                titel = "Mediathek"
                e.append(.init(id: "suche", art: "textfeld", text: suchtext))
                for t in sichtbareTitel { e.append(.init(id: "titel:\(t.id)", art: "eintrag", text: t.titel, details: String(t.jahr))) }
            } else if oben.hasPrefix("titel:") {
                b = "titel"
                let id = String(oben.dropFirst(6))
                titel = titelListe.first { $0.id == id }?.titel ?? id
                e.append(.init(id: "abspielen:dat-\(id)", art: "knopf", text: "Abspielen"))
            } else {
                b = "server"
                titel = "Server"
            }
            e.insert(.init(id: "zurueck", art: "knopf", text: "Zurueck"), at: 0)
        } else if bildschirm == "auswahl" {
            e.append(.init(id: "mediathek", art: "eintrag", text: server?.gekoppelt == true ? "Mediathek" : "Server verbinden …"))
            e.append(.init(id: "adresse", art: "textfeld", text: feld))
            e.append(.init(id: "abspielen", art: "knopf", text: "Abspielen", aktiv: !feld.isEmpty))
            for (i, z) in zuletzt.enumerated() { e.append(.init(id: "zuletzt:\(i)", art: "eintrag", text: z)) }
        } else if bildschirm == "wiedergabe" {
            e.append(.init(id: "zurueck", art: "knopf", text: "Zurueck"))
            e.append(.init(id: "abspielen_pause", art: "knopf", text: status == .spielt ? "Pause" : "Abspielen"))
        }
        return Ansicht(bildschirm: b, eingeblendet: eingeblendet, fokus: fokus, elemente: e, breite: 1280, hoehe: 800, titel: titel,
                       pfad: [bildschirm] + (bildschirm == "auswahl" ? pfad : []), auswahl: auswahl,
                       suche: b == "mediathek" ? suchtext : nil, mehr: b == "mediathek" ? false : nil)
    }

    public var freigabeStufe: Int?
    public var freigabePin: String?
    public func altersfreigabe() async -> JSONWert {
        ["stufe": freigabeStufe.map { .ganz($0) } ?? .null, "ohne_fsk_zeigen": false, "pin_gesetzt": .bool(freigabePin != nil)]
    }

    public func setzeAltersfreigabe(_ w: JSONWert) async throws -> JSONWert {
        if let p = freigabePin, w["pin"]?.text != p { throw SteuerFehler("pin_falsch", "PIN falsch.", status: 403) }
        if w["aus"]?.bool == true { freigabeStufe = nil; freigabePin = nil; return await altersfreigabe() }
        if let n = w["neue_pin"]?.text { freigabePin = n }
        if let s = w["stufe"]?.ganz {
            guard freigabePin != nil else { throw SteuerFehler("pin_noetig", "Zuerst eine PIN festlegen.", status: 400) }
            freigabeStufe = s
        }
        return await altersfreigabe()
    }

    public func entsperreTitel(_ titel: String, pin: String) throws -> JSONWert {
        guard pin == freigabePin else { throw SteuerFehler("pin_falsch", "PIN falsch.", status: 403) }
        return ["stufe": freigabeStufe.map { .ganz($0) } ?? .null, "ohne_fsk_zeigen": false, "pin_gesetzt": true, "entsperrt": [.text(titel)]]
    }

    /// Profile der Attrappe: keine (Server ohne /profile)
    public func profile() async -> JSONWert {
        ["stand": "nicht_unterstuetzt", "profile": [], "aktiv": .null, "karte": .bool(false), "gewaehlt": .bool(false)]
    }

    /// Attrappe: zwei Winkel, solange etwas offen ist
    public var winkel = 1
    public func waehleWinkel(_ w: Int?) async throws -> JSONWert {
        guard adresse != nil else { throw SteuerFehler("nichts_offen", "Es laeuft nichts.", status: 409) }
        if let w {
            guard (1...2).contains(w) else { throw SteuerFehler("ungueltige_anfrage", "Winkel \(w) gibt es nicht (1 bis 2).", status: 400) }
            winkel = w
        }
        return ["winkel": .ganz(winkel), "winkel_anzahl": .ganz(2), "fehler": .null]
    }

    public func drueckeTaste(_ taste: String) async throws -> JSONWert {
        guard adresse != nil else { throw SteuerFehler("nichts_offen", "Es laeuft nichts.", status: 409) }
        guard ["leertaste", "links", "rechts", "hoch", "runter", "f", "escape", "s", "a", "i"].contains(taste) else {
            throw SteuerFehler("ungueltige_anfrage", "Taste \(taste) gibt es nicht.", status: 400)
        }
        return ["taste": .text(taste), "wirkung": .text("Attrappe")]
    }

    public func waehleProfil(_ id: String?, pin: String?, karte: Bool) async throws -> JSONWert {
        throw SteuerFehler("keine_profile", "Der Server kennt keine Profile.", status: 409)
    }

    /// Auftraege der Attrappe: keine; anlegen geht nur mit einem Server
    public func auftraege(titel: String?) async throws -> JSONWert {
        ["stand": .text(server?.gekoppelt == true ? "da" : "unbekannt"), "eintraege": [], "umwandeln": .null]
    }

    public func legeAuftragAn(titel: String, datei: String?) async throws -> JSONWert {
        throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409)
    }

    public func legeErkennenAn(datei: String, spur: Int, sprache: String?) async throws -> JSONWert {
        throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409)
    }

    public func legeAuftraegeAn(titel: [String]?, serie: String?, staffel: Int?) async throws -> JSONWert {
        throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409)
    }

    /// Die Attrappe spielt alles (wie der Mac): nichts umzuwandeln
    public func umzuwandeln() async throws -> JSONWert {
        ["anzahl": 0, "titel": []]
    }

    public func dvdsEinreihen(probe: Bool) async throws -> JSONWert {
        throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409)
    }

    public func wiederholeAuftrag(_ id: String) async throws -> JSONWert {
        throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409)
    }

    /// Server der Attrappe: ruhig, Sicherung um 03:30
    public func serverStand() async throws -> JSONWert {
        ["stand": "da", "name": "Mediathek", "version": "0.2.0", "software": "filmhort-server", "protokoll": "1.0.0-entwurf.1",
         "ampel": "ruhig", "ampel_grund": .null, "last": "Load 0,42 / 0,61 / 0,58 · 4 Kerne", "app_version": "0.2.0",
         "sicherung": ["stand": "da", "taeglich": "03:30", "letzte": .null, "darf_aendern": true]]
    }

    /// Attrappe: Kanal aus, nichts angeboten (wie der Beispielserver)
    public func serverAktualisierung(jetzt: Bool) async throws -> JSONWert {
        .objekt(["stand": .text("da"), "version": .text("0.3.0"), "kanal": .null, "zustand": .text("keine"), "weg": .text("von_hand"),
                 "darf_einspielen": .bool(true), "verfuegbar_laut_server": .null, "verfolgt": .bool(false), "neustart_wartet": .bool(false)])
    }

    public func serverAktualisierungEinspielen(version: String, trotzStream: Bool) async throws -> JSONWert {
        throw SteuerFehler("keine_aktualisierung", "Der Server bietet keine neuere Fassung an (zustand keine).", status: 409)
    }

    /// Kanal wie die App: nichts fest eingebaut, Fingerabdruck je Geraet setzbar; der Beispielserver hat keinen Kanal
    private var kanalFingerabdruck: String?

    public func aktualisierungKanal() async -> JSONWert {
        ["vorgabe": .null,
         "fingerabdruck": kanalFingerabdruck.map(JSONWert.text) ?? .null,
         "fingerabdruck_quelle": .text(kanalFingerabdruck == nil ? "fehlt" : "gesetzt"),
         "fingerabdruck_fest": .null,
         "stand": "da", "server_kanal": .null, "server_kanal_projekt": .null, "kanal_ist_vorgabe": false, "kanal_vertrauen": .null]
    }

    public func setzeAktualisierungKanal(fingerabdruck: String?, zuruecksetzen: Bool, serverBestaetigen: Bool) async throws -> JSONWert {
        if zuruecksetzen { kanalFingerabdruck = nil }
        if let f = fingerabdruck {
            guard Data(base64Encoded: f)?.count == 32 else {
                throw SteuerFehler("ungueltige_anfrage", "fingerabdruck: SPKI SHA-256 als Base64 (44 Zeichen).", status: 400)
            }
            kanalFingerabdruck = f
        }
        if serverBestaetigen {
            throw SteuerFehler("keine_aktualisierung", "Der Server hat keinen Aktualisierungskanal.", status: 409)
        }
        return await aktualisierungKanal()
    }

    public func setzeSicherung(_ uhrzeit: String?) async throws -> JSONWert {
        if let u = uhrzeit, u.count != 5 || u.dropFirst(2).first != ":" {
            throw SteuerFehler("ungueltige_anfrage", "Uhrzeit HH:MM, etwa 03:30", status: 400)
        }
        return ["stand": "da", "taeglich": uhrzeit.map(JSONWert.text) ?? .null, "letzte": .null, "darf_aendern": true]
    }

    /// Eine Quelle mit einer verwaisten Sidecar
    public func quellen(vorschau: Bool) async throws -> JSONWert {
        var q: [String: JSONWert] = ["id": "qu-1", "name": "RAID", "art": "lokal", "erreichbar": true, "dateien": 512,
                                     "verwaiste_sidecars": 1, "text": "erreichbar · 512 Dateien"]
        if vorschau { q["aufraeumen"] = ["probe": true, "ziel": ".verwaist", "verschoben": ["Alt.iso"], "titel_entfernt": [], "bleibt": []] }
        return ["stand": "da", "darf_aufraeumen": true, "eintraege": [.objekt(q)]]
    }

    /// Zwei Befunde: einer mit Kandidat (verschieben), eine Sidecar ohne Titel
    public func quelleBefunde(_ quelle: String) async throws -> JSONWert {
        guard quelle == "qu-1" else { throw SteuerFehler("nicht_gefunden", "Quelle \(quelle) unbekannt.", status: 404) }
        return ["quelle_id": "qu-1", "stand": "da", "gelesen_am": "2026-11-11T08:00:00Z", "abbild_fehlt": 1, "sidecar_verwaist": 1,
                "titel_im_katalog": 1, "mit_kandidat": 1, "vorschlaege": ["verschieben": 1, "sidecar_verwaisen": 1],
                "text": "1 Dateien fehlen · 1 Sidecars ohne Titel · 1 Titel im Katalog betroffen · 1 mit Kandidat",
                "befunde": [["pfad": "Alt.iso", "grund": "sidecar_verwaist", "titel": [], "kandidaten": 0, "vorschlag": "sidecar_verwaisen",
                             "vorschlag_code": "befund_sidecar_verwaisen", "vorschlag_text": "Sidecar nach .verwaist (aufraeumen)"],
                            ["pfad": "Filme/Beispiel.mkv", "grund": "abbild_fehlt",
                             "titel": [["id": "tit-48", "titel": "Beispiel", "im_katalog": true]], "kandidaten": 1,
                             "kandidat": ["quelle_id": "qu-1", "pfad": "Neu/Beispiel.mkv", "passt": "name_und_groesse"],
                             "vorschlag": "verschieben", "vorschlag_code": "befund_verschieben",
                             "vorschlag_text": "qu-1:Neu/Beispiel.mkv hat Namen und Groesse der fehlenden Datei: an Filme/Beispiel.mkv zurueckverschieben"]]]
    }

    /// Verbunden, eine fruehere Unterbrechung von 12 s
    public func verbindung(pruefen: Bool) async throws -> JSONWert {
        ["zustand": "verbunden", "letzter_fehler": .null, "seit": .null, "naechster_versuch": .null, "naechster_versuch_in": .null,
         "versuche": 3, "unterbrechungen": 1, "abstaende": [2, 4, 8, 16, 32, 60], "rueckkehr": "2026-11-10T08:00:12Z",
         "letzte_dauer": 12.0, "abgewiesen": 0, "fortschritt_ausstehend": 0, "server": "http://127.0.0.1:8799"]
    }

    /// Ein verschobenes Abbild (wie am Pi: abbild_fehlt)
    public func nichtVerfuegbar() async throws -> JSONWert {
        ["stand": "da", "anzahl": 1, "filter": true, "weitere": false, "je_grund": ["abbild_fehlt": 1],
         "eintraege": [["titel_id": "tit-48", "titel": "Beispiel S01E13", "grund": "abbild_fehlt",
                        "text": "Abbild nicht mehr da, Fortschritt bleibt"]]]
    }

    /// Leere Warteschlange (die Attrappe hat keinen Umwandler)
    public func auftraegeUebersicht() async throws -> JSONWert {
        ["anzahl": [:], "video": [:], "heute_begonnen": 0, "film_sekunden": 0, "belegt": 0, "zeilen": [], "text": "0 warten"]
    }

    /// Standard des Servers (kein Fenster, keine Grenzen)
    public func umwandlerEinstellungen() async throws -> JSONWert {
        ["umwandlung_reihenfolge": "weiterschauen", "umwandlung_nachtfenster": .null, "umwandlung_gleichzeitig": .null,
         "umwandlung_je_tag": .null, "herkunft": ["umwandlung_reihenfolge": "standard"]]
    }

    public func setzeUmwandlerEinstellungen(_ aenderung: [String: JSONWert]) async throws -> JSONWert {
        throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409)
    }

    public func brecheAuftragAb(_ id: String) async throws -> JSONWert {
        throw SteuerFehler("nicht_gefunden", "Auftrag \(id) gibt es nicht.", status: 404)
    }

    /// Merkliste der Attrappe (nil: Server ohne Merkliste)
    public var gemerkt: [String]? = []
    public func merkliste() async throws -> JSONWert {
        let g = server?.gekoppelt == true ? gemerkt : nil
        return ["verfuegbar": .bool(g != nil), "stand": .text(g == nil ? "nicht_da" : "da"),
                "eintraege": .liste((g ?? []).map { ["titel_id": .text($0), "titel": .text($0)] }), "ausgeblendet": 0, "meldung": .null]
    }

    public func naechsteFolge() async -> JSONWert {
        ["an": .bool(true), "titel_id": .null, "grund": .null, "kandidat": .null, "karte": .null, "abgebrochen": .bool(false), "wartezeit_s": .ganz(10)]
    }

    public func steuereNaechsteFolge(_ aktion: String) async throws -> JSONWert {
        guard ["jetzt", "abbrechen"].contains(aktion) else { throw SteuerFehler("ungueltige_anfrage", "aktion: jetzt oder abbrechen.", status: 400) }
        throw SteuerFehler("keine_karte", "Keine Karte \"Naechste Folge\" offen.", status: 409)
    }

    public func setzeMerkliste(_ titel: String, _ an: Bool) async throws -> JSONWert {
        guard server?.gekoppelt == true else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        guard var g = gemerkt else { throw SteuerFehler("keine_merkliste", "Der Server hat keine Merkliste.", status: 409) }
        g.removeAll { $0 == titel }
        if an { g.insert(titel, at: 0) }
        gemerkt = g
        return try await merkliste()
    }

    /// Zuordnungen der Attrappe (zuordnung_aendern): je Titel die zuletzt gesetzten Felder
    public var zuordnungen: [String: [String: JSONWert]] = [:]

    public func zuordnungAendern(_ titel: String, _ felder: [String: JSONWert]) async throws -> JSONWert {
        guard server?.gekoppelt == true else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        guard let t = felder["titel"]?.text, !t.isEmpty else { throw SteuerFehler("ungueltige_anfrage", "Bitte einen Titel eingeben.", status: 400) }
        zuordnungen[titel] = felder
        return .objekt(["titel_id": .text(titel), "status": .text("vorschlag"), "meldung": .text("Suchbegriff \(t) gesetzt (Vorschlag)"),
                        "rueckgaengig": .bool(true), "identitaet": .objekt(["titel": .text(t)])])
    }

    /// Einrichtungshinweise der Attrappe: Anpassung aus (wie im tvOS-Simulator)
    public var anpassenErlaubt: Bool? = false
    public var hinweiseAus: Set<String> = []
    public var hinweiseSpaeter: Set<String> = []
    public var hinweisKarte: String?
    public func einrichtung() async -> JSONWert {
        func h(_ id: String, _ titel: String, _ zustand: String) -> JSONWert {
            ["id": .text(id), "titel": .text(titel), "zustand": .text(zustand), "fehlt": [],
             "nicht_mehr_fragen": .bool(hinweiseAus.contains(id)), "spaeter": .bool(hinweiseSpaeter.contains(id))]
        }
        return ["hinweise": [h("inhalt_anpassen", "Bildrate und HDR anpassen", anpassenErlaubt == true ? "erledigt" : anpassenErlaubt == nil ? "unbekannt" : "offen"),
                             h("hdr_ausgabe", "HDR-Ausgabe", "unbekannt")],
                "anpassen_erlaubt": anpassenErlaubt.map { .bool($0) } ?? .null, "hdr_moeglich": false, "hdr_aktiv": false,
                "karte": hinweisKarte.map { .text($0) } ?? .null, "erledigt": false]
    }

    public func bestaetigeHinweis(_ id: String, aktion: String) async throws -> JSONWert {
        guard ["inhalt_anpassen", "hdr_ausgabe"].contains(id) else { throw SteuerFehler("hinweis_unbekannt", "Unbekannter Hinweis.", status: 404) }
        switch aktion {
        case "zeigen": if anpassenErlaubt == false, id == "inhalt_anpassen" { hinweisKarte = id }
        case "spaeter": hinweiseSpaeter.insert(id); if hinweisKarte == id { hinweisKarte = nil }
        case "pruefen": if anpassenErlaubt == true, hinweisKarte == id { hinweisKarte = nil }
        case "nicht_mehr_fragen": hinweiseAus.insert(id); if hinweisKarte == id { hinweisKarte = nil }
        case "wieder_fragen": hinweiseAus.remove(id)
        default: throw SteuerFehler("ungueltige_anfrage", "aktion: zeigen, spaeter, pruefen, nicht_mehr_fragen oder wieder_fragen.", status: 400)
        }
        return await einrichtung()
    }

    public var mediathekFilter = MediathekFilter()
    public func setzeMediathekFilter(_ f: MediathekFilter) async throws -> Ansicht {
        guard server?.gekoppelt == true else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        if let a = f.art, !["alle", "filme", "serien"].contains(a) { throw SteuerFehler("ungueltige_anfrage", "art: alle, filme oder serien.", status: 400) }
        mediathekFilter = f
        if let s = f.suche { suchtext = s }
        bildschirm = "auswahl"
        pfad = ["mediathek"]
        return ansicht()
    }

    /// Attrappe: nach der Reihenfolge der aktiven Elemente (rechts/runter das naechste, links/hoch das vorige).
    public func bewegeFokus(_ richtung: String) async throws -> JSONWert {
        guard ["links", "rechts", "hoch", "runter"].contains(richtung) else {
            throw SteuerFehler("ungueltige_anfrage", "richtung: links, rechts, hoch oder runter.", status: 400)
        }
        let e = ansicht().elemente.filter { $0.aktiv && $0.art != "text" }
        let vorher = fokus
        var o: [String: JSONWert] = ["richtung": .text(richtung), "weg": "reihenfolge", "vorher": vorher.map(JSONWert.text) ?? .null]
        guard !e.isEmpty else {
            o["bewegt"] = false
            o["hinweis"] = "Keine Elemente."
            return .objekt(o)
        }
        let vor = richtung == "rechts" || richtung == "runter"
        let i = e.firstIndex { $0.id == vorher }
        let ziel = i.map { min(e.count - 1, max(0, $0 + (vor ? 1 : -1))) } ?? (vor ? 0 : e.count - 1)
        fokus = e[ziel].id
        o["fokus"] = .text(e[ziel].id)
        o["bewegt"] = .bool(e[ziel].id != vorher)
        if e[ziel].id == vorher { o["hinweis"] = .text("Kein Element in Richtung \(richtung).") }
        return .objekt(o)
    }

    public func navigiere(_ n: Navigation) async throws -> Ansicht {
        if let b = n.bildschirm {
            switch b {
            case "zurueck":
                if !pfad.isEmpty { pfad.removeLast() } else { bildschirm = "auswahl" }
            case "auswahl", "wiedergabe", "einstellungen", "steuerung":
                bildschirm = b
                pfad = []
            case "mediathek":
                guard server?.gekoppelt == true else { throw SteuerFehler("kein_server", "Kein gekoppelter Server; erst server_verbinden und server_koppeln.", status: 409) }
                bildschirm = "auswahl"
                pfad = ["mediathek"]
            case "server":
                bildschirm = "auswahl"
                pfad = ["server"]
            default: throw SteuerFehler("ungueltige_anfrage", "Bildschirm \(b) gibt es nicht.", status: 400)
            }
            auswahl = nil
        }
        if let id = n.titelId {
            guard server?.gekoppelt == true else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
            bildschirm = "auswahl"
            if pfad.first != "mediathek" { pfad = ["mediathek"] }
            pfad = ["mediathek", "titel:" + id]
        }
        if let a = n.adresse { feld = a }
        if let s = n.suche {
            guard ansicht().bildschirm == "mediathek" else { throw SteuerFehler("ungueltige_anfrage", "suche gibt es nur in der Mediathek.", status: 409) }
            suchtext = s
        }
        for t in n.einblenden ?? [] where !eingeblendet.contains(t) { eingeblendet.append(t) }
        eingeblendet.removeAll { (n.ausblenden ?? []).contains($0) }
        for (feldname, id) in [("auswahl", n.auswahl), ("fokus", n.fokus)] {
            guard let id else { continue }
            guard ansicht().elemente.contains(where: { $0.id == id }) else {
                throw SteuerFehler("ungueltige_anfrage", "\(feldname): Element \(id) gibt es hier nicht.", status: 400)
            }
            auswahl = id
            fokus = id
        }
        if let id = n.aktivieren {
            guard ansicht().elemente.contains(where: { $0.id == id }) else { throw SteuerFehler("ungueltige_anfrage", "Element \(id) gibt es hier nicht.", status: 400) }
            fokus = id
            switch id {
            case "abspielen": _ = try await starte(Wiedergabeauftrag(quelle: .adresse(feld)))
            case "zurueck": if !pfad.isEmpty { pfad.removeLast() } else { _ = try await steuere(Steuerbefehl(befehl: .stopp)) }
            case "mediathek": pfad = [server?.gekoppelt == true ? "mediathek" : "server"]
            default:
                if id.hasPrefix("titel:") { pfad.append(id) }
                if id.hasPrefix("abspielen:"), let t = pfad.last?.dropFirst(6) {
                    _ = try await starte(Wiedergabeauftrag(quelle: .titel(id: String(t), datei: String(id.dropFirst(10)))))
                    pfad = []
                }
            }
        }
        return ansicht()
    }

    public func bildschirmfoto(maxBreite: Int?) async throws -> Bildschirmfoto {
        // 1x1 PNG, schwarz.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==")!
        return Bildschirmfoto(png: png, breite: 1, hoehe: 1, hinweis: "Attrappe")
    }

    public func ansichtBild(_ wahl: BildWahl) async throws -> Bildschirmfoto {
        var f = try await bildschirmfoto(maxBreite: wahl.maxBreite)
        if wahl.jpeg {
            // 1x1 JPEG, grau (kleinste gueltige Datei mit Huffman-Tabellen)
            f.png = Data(base64Encoded: "/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/yQALCAABAAEBAREA/8wABgAQEAX/2gAIAQEAAD8A0s8g/9k=")!
            f.mime = "image/jpeg"
            f.hinweis = "Attrappe (JPEG, Qualitaet \(wahl.jpegQualitaet))"
        }
        f.dauerMs = 0.1
        f.hauptthreadMs = 0.1
        f.teile = "zeichnen 0.1, videopuffer 0, rest 0; wandeln 0, skalieren 0, kodieren 0"
        f.link = ansichtLink()
        f.bildschirm = ansicht().bildschirm
        f.skala = 1
        return f
    }

    private var versatzStand = VersatzStand(tonMs: 0, untertitelMs: 0, fassung: "url:attrappe", gespeichert: false)

    public func versatz() throws -> VersatzStand { versatzStand }

    public func setzeVersatz(tonMs: Int?, untertitelMs: Int?) async throws -> VersatzStand {
        if let t = tonMs { versatzStand.tonMs = t }
        if let u = untertitelMs { versatzStand.untertitelMs = u }
        versatzStand.gespeichert = versatzStand.tonMs != 0 || versatzStand.untertitelMs != 0
        return versatzStand
    }

    private var stilEinstellung = UntertitelStilWerte()
    private var stilWiedergabe = UntertitelStilWerte()
    static let stilSystem = UntertitelStilWerte(groesse: 1, farbe: "#FFFFFF", hintergrund: "keiner", position: "unten", bildgroesse: 1)

    public func untertitelDarstellung() -> UntertitelDarstellung {
        UntertitelDarstellung(system: Self.stilSystem, einstellung: stilEinstellung, wiedergabe: stilWiedergabe)
    }

    public func setzeUntertitelDarstellung(_ werte: [String: JSONWert], dauerhaft: Bool) throws -> UntertitelDarstellung {
        var z = dauerhaft ? stilEinstellung : stilWiedergabe
        for (f, w) in werte { try z.setze(f, w) }
        if dauerhaft { stilEinstellung = z } else { stilWiedergabe = z }
        return untertitelDarstellung()
    }

    public func topShelf() throws -> JSONWert {
        ["ueberschrift": "Weiterschauen", "eintraege": [["titel_id": "t1", "titel": "Attrappe", "abspielen": "attrappe://abspielen/t1",
                                                        "anzeigen": "attrappe://titel/t1"]]]
    }

    private var schlummerStand = SchlummerStand(aktiv: false)
    private var bibStand = BildImBildStand(unterstuetzt: true, moeglich: false, aktiv: false, automatisch: true)

    public func bildImBild() -> BildImBildStand {
        var s = bibStand
        s.moeglich = adresse != nil
        return s
    }

    public func setzeBildImBild(an: Bool?, automatisch: Bool?) async throws -> BildImBildStand {
        if let automatisch { bibStand.automatisch = automatisch }
        if let an {
            if an, adresse == nil { throw SteuerFehler("nicht_moeglich", "Bild-in-Bild ist gerade nicht moeglich.", status: 409) }
            bibStand.aktiv = an
        }
        return bildImBild()
    }

    public func schlummer() -> SchlummerStand { schlummerStand }

    public var hudAn = false
    public func diagnoseExportieren(pfad: String?) async throws -> JSONWert {
        let d = await diagnose()
        let daten = try JSONEncoder().encode(d)
        var o: [String: JSONWert] = ["datei_name": .text("cinevia-diagnose-attrappe.json"), "bytes": .ganz(daten.count)]
        if let pfad, !pfad.isEmpty {
            let url = URL(fileURLWithPath: (pfad as NSString).expandingTildeInPath)
            try daten.write(to: url, options: .atomic)
            o["pfad"] = .text(url.path)
        } else {
            o["inhalt"] = d
        }
        return .objekt(o)
    }

    private var bildraenderStand: [String: JSONWert] = ["aktiv": false, "muster": true, "versatz_x": 0, "versatz_y": 0, "groesse": 100]
    /// Overscan-Ausgleich der Attrappe (wie die App: gespeichert, bis zuruecksetzen)
    private var bildraenderGespeichert: [String: JSONWert] = ["versatz_x": 0, "versatz_y": 0, "groesse": 100]

    private static func ausgleichJSON(_ a: [String: JSONWert]) -> JSONWert {
        var o = a
        o["standard"] = .bool(a["versatz_x"]?.zahl == 0 && a["versatz_y"]?.zahl == 0 && a["groesse"]?.zahl == 100)
        return .objekt(o)
    }

    public func bildraender() async -> JSONWert {
        var o = bildraenderStand
        let aktuell = ["versatz_x": o["versatz_x"] ?? 0, "versatz_y": o["versatz_y"] ?? 0, "groesse": o["groesse"] ?? 100]
        let gespeichert = Self.ausgleichJSON(bildraenderGespeichert)
        o["veraendert"] = .bool(Self.ausgleichJSON(aktuell).objekt?["standard"]?.bool == false)
        o["gespeichert"] = gespeichert
        o["ungespeichert"] = .bool(aktuell != bildraenderGespeichert)
        o["ausgleich_gespeichert"] = .bool(gespeichert.objekt?["standard"]?.bool == false)
        o["wirksam"] = o["aktiv"]?.bool == true ? Self.ausgleichJSON(aktuell) : gespeichert
        o["raender"] = ["links": 0, "rechts": 0, "oben": 0, "unten": 0]
        o["abgeschnitten"] = ["links": 0, "rechts": 0, "oben": 0, "unten": 0]
        o["nichts_abgeschnitten"] = true
        return .objekt(o)
    }

    public func setzeBildraender(aktiv: Bool?, muster: Bool?, versatzX: Double?, versatzY: Double?, groesse: Double?,
                                 zuruecksetzen: Bool, speichern: Bool) async -> JSONWert {
        if aktiv == true { bildraenderStand["aktiv"] = true }
        if zuruecksetzen {
            bildraenderStand.merge(["versatz_x": 0, "versatz_y": 0, "groesse": 100]) { $1 }
            bildraenderGespeichert = ["versatz_x": 0, "versatz_y": 0, "groesse": 100]
        }
        if let muster { bildraenderStand["muster"] = .bool(muster) }
        if let versatzX { bildraenderStand["versatz_x"] = .zahl(min(max(versatzX, -500), 500)) }
        if let versatzY { bildraenderStand["versatz_y"] = .zahl(min(max(versatzY, -500), 500)) }
        if let groesse { bildraenderStand["groesse"] = .zahl(min(max(groesse, 50), 150)) }
        if speichern {
            for k in ["versatz_x", "versatz_y", "groesse"] { bildraenderGespeichert[k] = bildraenderStand[k] }
        }
        if aktiv == false {
            bildraenderStand["aktiv"] = false
            bildraenderStand.merge(bildraenderGespeichert) { $1 }
        }
        return await bildraender()
    }

    public func setzeDiagnoseAnzeige(an: Bool) async -> JSONWert {
        hudAn = an
        return ["an": .bool(an), "werte": an ? ["ausgabe_hz_gemessen": 60, "hdmi_lesbar": false] : [:]]
    }

    public func setzeSchlummer(minuten: Int?, bis: String?, aus: Bool) throws -> SchlummerStand {
        if aus { schlummerStand = SchlummerStand(aktiv: false) }
        else if let m = minuten { schlummerStand = SchlummerStand(aktiv: true, art: "minuten", restS: Double(m * 60)) }
        else if let b = bis { schlummerStand = SchlummerStand(aktiv: true, art: b) }
        return schlummerStand
    }

    public func ansichtLink() -> String {
        let l: AnsichtLink
        switch ansicht().bildschirm {
        case "wiedergabe": l = .wiedergabe
        case "einstellungen": l = .einstellungen
        case "mediathek": l = .mediathek(suche: nil)
        default: l = .auswahl
        }
        return l.text(schema: "attrappe")
    }

    public func oeffneLink(_ link: String) async throws -> Ansicht {
        guard let l = AnsichtLink(link, schema: "attrappe") else {
            throw SteuerFehler("ungueltige_anfrage", "Link \(link) passt nicht (attrappe://…).", status: 400)
        }
        switch l {
        case .wiedergabe: return try await navigiere(Navigation(bildschirm: "wiedergabe"))
        case .einstellungen: return try await navigiere(Navigation(bildschirm: "einstellungen"))
        default: return try await navigiere(Navigation(bildschirm: "auswahl"))
        }
    }

    public func suche(_ text: String, grenze: Int) async throws -> [Treffer] {
        let alle = zuletzt.map { Treffer(art: "zuletzt", name: $0, adresse: $0) }
        return Array((text.isEmpty ? alle : alle.filter { $0.name.localizedCaseInsensitiveContains(text) }).prefix(grenze))
    }

    public func serverListe() async -> [ServerEintrag] { server.map { [$0] } ?? [] }

    public func serverVerbinden(adresse: String, fingerabdruck: String?) async throws -> ServerEintrag {
        guard adresse.hasPrefix("https://") || adresse.hasPrefix("http://") else {
            throw SteuerFehler("ungueltige_anfrage", "adresse muss mit https:// beginnen.", status: 400)
        }
        let s = ServerEintrag(name: "Mediathek", adresse: adresse, herkunft: "eingetragen", fingerabdruck: fingerabdruck, verbunden: true, gekoppelt: false)
        server = s
        return s
    }

    public func serverKoppeln(code: String?) async throws -> JSONWert {
        guard server != nil else { throw SteuerFehler("kein_server", "Erst server_verbinden.") }
        if code == nil { return ["status": "wartet", "id": "pair-test"] }
        server?.gekoppelt = true
        return ["status": "gekoppelt"]
    }

    public func serverTrennen() async throws { server = nil }

    public func serverUmschalten(adresse: String) async throws -> ServerEintrag {
        throw SteuerFehler("nicht_gefunden", "Kein weiterer gekoppelter Server mit dieser Adresse.", status: 404)
    }

    public func serverEntfernenVorschau(_ kennung: String) async throws -> JSONWert {
        let s = server ?? ServerEintrag(name: "Mediathek", adresse: "https://127.0.0.1:48443", herkunft: "eingetragen", verbunden: true,
                                        gekoppelt: true)
        guard kennung.isEmpty || s.adresse == kennung else {
            throw SteuerFehler("nicht_gefunden", "Kein gekoppelter Server mit dieser Adresse oder Kennung.", status: 404)
        }
        return ["probe": true, "name": .text(s.name), "adresse": .text(s.adresse), "aktiv": true, "ausstehend": 0,
                "text": "Vorschau (Attrappe)"]
    }

    public func einstellungen() -> [Einstellung] {
        [Einstellung(name: "app.autoplay", wert: .bool(autoplay), typ: "boolean", beschreibung: "Nach dem Oeffnen sofort abspielen")]
    }

    public func setzeEinstellung(_ name: String, wert: JSONWert) throws -> Einstellung {
        guard name == "app.autoplay" else { throw SteuerFehler("unbekannt", "Einstellung \(name) gibt es nicht.", status: 404) }
        guard let b = wert.bool else { throw SteuerFehler("ungueltige_anfrage", "app.autoplay ist boolean.", status: 400) }
        autoplay = b
        return einstellungen()[0]
    }

    public func zuletztLeeren() { zuletzt = [] }
}
