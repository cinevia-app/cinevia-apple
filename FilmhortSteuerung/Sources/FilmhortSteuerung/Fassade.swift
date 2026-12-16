import FilmhortProtokoll
import Foundation

/// Was die App der Steuerung anbietet. Die App implementiert das einmal (auf dem Hauptthread) und
/// ruft darin dieselben Funktionen wie ihre Oberflaeche; der Katalog kennt nur dieses Protokoll.
///
/// Fachliche Fehler wirft die App als `SteuerFehler` (oder `WerkzeugFehler` aus FilmhortMCP); sie
/// kommen beim Client als Werkzeug-Ergebnis mit `isError` bzw. als REST-Problem an.
@MainActor
public protocol AppSteuerung: AnyObject, Sendable {
    /// Selbstauskunft im Protokollformat (`Geraet`, mit Faehigkeiten und Wiedergabezustand).
    func geraet() -> Geraet
    func zustand() -> Wiedergabezustand
    func spuren() -> [Spur]
    func kapitel() -> [Kapitel]
    /// Zahlen der Engine (PlaybackDiagnostics) als JSON.
    func diagnose() async -> JSONWert
    /// Eigener Tonweg (Dolby Digital in der Engine dekodiert, `app.ton_pcm`/`-ton-pcm`), als Satz fuer zustand_lesen;
    /// nil = Tonweg des Systems
    func eigenerTonweg() -> String?

    /// Startet eine Wiedergabe. Kehrt zurueck, sobald die Quelle geoeffnet ist (oder scheitert).
    func starte(_ auftrag: Wiedergabeauftrag) async throws -> Wiedergabezustand
    /// Ein Befehl wie `POST /geraete/{id}/befehle` am Server (ein Befehl, zwei Wege).
    func steuere(_ befehl: Steuerbefehl) async throws -> Wiedergabezustand
    /// Wiedergaberate 0,75 bis 2 (Tonhoehe bleibt). Kein Steuerbefehl im Protokoll, darum eigenes Werkzeug.
    /// Bewegungsglaettung der Engine (Zwischenbilder): gewaehlter und aktiver Modus, verfuegbare Modi.
    func glaettung() -> GlaettungsStand
    /// Modus aus `GlaettungsStand.modi`; nicht verfuegbare Modi: SteuerFehler `nicht_unterstuetzt`.
    func setzeGlaettung(_ modus: String) async throws -> GlaettungsStand
    /// A/B-Vergleich fuer die Sichtpruefung (nur Testbetrieb): Zwischenbilder aus bzw. wieder an, ohne Neustart, mit
    /// Einblendung. Ohne Wiedergabe `nichts_offen`, ohne laufende Glaettung `nicht_moeglich`, im Release `nur_testbetrieb`.
    func glaettungUmschalten() async throws -> GlaettungsVergleichStand
    func setzeGeschwindigkeit(_ rate: Double) async throws -> Wiedergabezustand
    /// Gewaehlte Wiedergaberate (1 = normal).
    func geschwindigkeit() -> Double
    /// Ton- und Untertitelversatz der laufenden Wiedergabe (gespeichert je Fassung). Ohne Wiedergabe: nichts_offen.
    func versatz() throws -> VersatzStand
    /// Versatz setzen (nil = unveraendert), Millisekunden, 10-ms-Raster, ±5000; wird je Fassung gemerkt.
    func setzeVersatz(tonMs: Int?, untertitelMs: Int?) async throws -> VersatzStand
    /// tvOS Top Shelf: der Schnappschuss "Weiterschauen" (Eintraege mit Deep Links und Postern); sonst nicht_unterstuetzt.
    func topShelf() throws -> JSONWert
    /// Schlummer-Timer: Stand (aus, nach Minuten, am Kapitel- oder Titelende).
    func schlummer() -> SchlummerStand
    /// Genau eins: `minuten` (1 bis 600), `bis` (kapitelende, titelende) oder `aus`.
    func setzeSchlummer(minuten: Int?, bis: String?, aus: Bool) throws -> SchlummerStand
    /// Diagnose-Einblendung (HUD) ein/aus, nur fuer diesen Start; Antwort `an` und die Zahlen des HUD (`werte`).
    func setzeDiagnoseAnzeige(an: Bool) async -> JSONWert
    /// Bildraender pruefen (Befund Apple TV 15): Einstellung (aktiv, muster, versatz_x/_y, groesse), Lage von Ebene und
    /// Bild, Raender, abgeschnitten, gezeigtes Bild, Bildschirm
    func bildraender() async -> JSONWert
    /// Reihenfolge: einschalten, `zuruecksetzen` (Standard, auch die gespeicherte Korrektur), die angegebenen Werte,
    /// `speichern` (Overscan-Ausgleich je Geraet, Auftrag Engine 36), ausschalten (verwirft Ungespeichertes)
    func setzeBildraender(aktiv: Bool?, muster: Bool?, versatzX: Double?, versatzY: Double?, groesse: Double?,
                          zuruecksetzen: Bool, speichern: Bool) async -> JSONWert
    /// Diagnose als eine Datei (Ruckel-Protokoll, Kadenz, Hoertest, Feedback-Anhang, Rest der Diagnose): mit `pfad`
    /// (nur macOS) geschrieben, sonst in der Antwort (`inhalt`). Antwort: `datei_name`, `bytes`, `pfad` oder `inhalt`.
    func diagnoseExportieren(pfad: String?) async throws -> JSONWert
    /// Bild-in-Bild (iOS, macOS): Stand; tvOS meldet unterstuetzt = false.
    func bildImBild() -> BildImBildStand
    /// Bild-in-Bild an oder aus; automatisch (iOS): beim Wechsel zum Home-Bildschirm selbst starten. tvOS: nicht_unterstuetzt.
    func setzeBildImBild(an: Bool?, automatisch: Bool?) async throws -> BildImBildStand
    /// Darstellung der Untertitel: wirksam, aus System (MACaptionAppearance), Einstellung und laufender Wiedergabe.
    func untertitelDarstellung() -> UntertitelDarstellung
    /// Felder setzen; Text "system" bzw. "standard" nimmt den Wert der naechsten Ebene. `dauerhaft`: Einstellung,
    /// sonst nur die laufende Wiedergabe.
    func setzeUntertitelDarstellung(_ werte: [String: JSONWert], dauerhaft: Bool) throws -> UntertitelDarstellung
    func warteschlange() -> [String]

    /// Was die Oberflaeche gerade zeigt, als Zahlen und Kennungen (kein Bild).
    func ansicht() -> Ansicht
    func navigiere(_ ziel: Navigation) async throws -> Ansicht
    /// Fokus um ein Element in eine Richtung bewegen (`fokus_bewegen`: links, rechts, hoch, runter), der Ersatz fuer die
    /// Pfeile der Fernbedienung. Antwort: richtung, vorher, fokus, bewegt, weg, fokus_rahmen, hinweis.
    func bewegeFokus(_ richtung: String) async throws -> JSONWert
    /// Winkel der laufenden Wiedergabe (Blu-ray, DVD): winkel, winkel_anzahl, fehler. Mit `winkel` (ab 1) wechseln, an
    /// derselben Stelle weiter; 409 nichts_offen ohne Wiedergabe, 409 keine_winkel bei einem Winkel, 400 ausserhalb.
    func waehleWinkel(_ winkel: Int?) async throws -> JSONWert
    /// Eine Taste der Wiedergabe wie an der Tastatur (Mac, iPad): leertaste, links, rechts, hoch, runter, f, escape, s, a,
    /// i. Liefert, was die Taste bewirkt hat (taste, wirkung, lautstaerke, ton, untertitel, vollbild, hud).
    func drueckeTaste(_ taste: String) async throws -> JSONWert
    /// Altersfreigabe: stufe (null = aus), ohne_fsk_zeigen, pin_gesetzt, Zahlen vom Server, entsperrte Titel.
    func altersfreigabe() async -> JSONWert
    /// Mit PIN: stufe, aus, ohne_fsk_zeigen, neue_pin (Felder wie `altersfreigabe_setzen`). Fehler pin_falsch (403),
    /// pin_gesperrt (429), pin_noetig (400).
    func setzeAltersfreigabe(_ werte: JSONWert) async throws -> JSONWert
    /// Einen gesperrten Titel mit der PIN fuer diesen Start freigeben.
    func entsperreTitel(_ titel: String, pin: String) throws -> JSONWert
    /// Profile am Server: stand (da, nicht_unterstuetzt, unbekannt, fehler), profile (profil_id, name, farbe, symbol, fsk,
    /// pin, standard, aktiv), aktiv, karte (Profilwahl offen), gewaehlt, wechsel. Laedt neu.
    func profile() async -> JSONWert
    /// Profil dieses Geraets waehlen (PATCH /ich); Profil mit PIN braucht pin (der Server prueft: 403 pin_falsch,
    /// 429 pin_gesperrt). Ohne profil_id mit karte: true die Karte "Wer schaut?" zeigen.
    func waehleProfil(_ id: String?, pin: String?, karte: Bool) async throws -> JSONWert
    /// Auftraege des Servers: stand, eintraege (auftrag_id, art, titel_id, status, fortschritt, platz, restzeit, meldung,
    /// eigen); mit titel nur dessen und der Stand der Karte "DVD umwandeln" (umwandeln). Laedt neu.
    func auftraege(titel: String?) async throws -> JSONWert
    /// Auftrag video_umwandeln fuer die DVD des Titels anlegen (POST /auftraege, Recht pflegen); liefert den Auftrag
    func legeAuftragAn(titel: String, datei: String?) async throws -> JSONWert
    /// Auftrag untertitel_erkennen fuer eine Bildspur (PGS, VobSub) einer Datei (POST /auftraege, Recht pflegen, Server ab
    /// ad55d70); liefert den Auftrag wie auftraege_lesen (mit spur, sprache)
    func legeErkennenAn(datei: String, spur: Int, sprache: String?) async throws -> JSONWert
    /// Stapel video_umwandeln (POST /auftraege/stapel, Recht pflegen): titel_ids oder serie_id (mit staffel nur diese);
    /// liefert neu, text, eintraege (wie auftraege_lesen) und abgelehnt (titel_id, grund, grund_code)
    func legeAuftraegeAn(titel: [String]?, serie: String?, staffel: Int?) async throws -> JSONWert
    /// DVDs, die fuer dieses Geraet umgewandelt werden muessen (GET /titel?umwandlung=moeglich): anzahl, titel
    func umzuwandeln() async throws -> JSONWert
    /// Alle DVDs einreihen (POST /auftraege/einreihen, Recht pflegen): probe nur zaehlen (Vorschau wie das Blatt der App),
    /// sonst anlegen; liefert moeglich, neu, uebrig, filme, folgen, stunden, zeilen, uebersprungen, abgelehnt
    func dvdsEinreihen(probe: Bool) async throws -> JSONWert
    /// Stand der Warteschlange (GET /auftraege/uebersicht): anzahl, video, naechster_start, wartet_auf, restzeit, zeilen
    func auftraegeUebersicht() async throws -> JSONWert
    /// Einstellungen des Umwandlers (GET /einstellungen, Recht verwalten des Zugangs der App)
    func umwandlerEinstellungen() async throws -> JSONWert
    /// Einstellungen des Umwandlers aendern (PATCH /einstellungen); nur die genannten Felder, JSON-null schaltet aus
    func setzeUmwandlerEinstellungen(_ aenderung: [String: JSONWert]) async throws -> JSONWert
    /// Eigenen wartenden oder laufenden Auftrag abbrechen (DELETE /auftraege/{id}); liefert die Liste danach
    func brecheAuftragAb(_ id: String) async throws -> JSONWert
    /// Auftrag nach Fehler oder Abbruch wiederholen (POST /auftraege/{id}/wiederholen, Recht pflegen); liefert neu (der
    /// neue oder schon offene Auftrag) und die Liste danach
    func wiederholeAuftrag(_ id: String) async throws -> JSONWert
    /// Nicht abspielbare Titel (GET /titel?verfuegbar=false), wie Einstellungen > Nicht abspielbar: stand, anzahl,
    /// filter (Server kennt ?verfuegbar=), je_grund, eintraege (titel_id, titel, jahr, grund, text). Laedt neu.
    func nichtVerfuegbar() async throws -> JSONWert
    /// Verbindung zum gekoppelten Server (Server weg und wieder da): zustand (verbunden, getrennt, pruefe),
    /// letzter_fehler, seit, naechster_versuch(_in), versuche, unterbrechungen, rueckkehr, letzte_dauer, abgewiesen,
    /// fortschritt_ausstehend, wiedergabe (Neuverbinden der Engine). `pruefen`: sofort proben statt nach Plan.
    func verbindung(pruefen: Bool) async throws -> JSONWert
    /// Stand des Servers (GET /server): name, version, software, protokoll, ampel (ruhig, belastet, ueberlastet,
    /// unbekannt) mit ampel_grund, last und last_werte, app_version, sicherung (stand, taeglich, letzte, darf_aendern)
    func serverStand() async throws -> JSONWert
    /// Taegliche Sicherung des Servers setzen ("HH:MM") oder ausschalten (nil); Recht verwalten. Liefert die Sicherung
    func setzeSicherung(_ uhrzeit: String?) async throws -> JSONWert
    /// Selbstaktualisierung des Servers lesen (jetzt: vorher nachsehen lassen) bzw. die angebotene Fassung einspielen
    func serverAktualisierung(jetzt: Bool) async throws -> JSONWert
    /// `trotzStream`: nicht auf das Ende laufender Streams warten (`trotz_stream`; der Neustart wird angekuendigt)
    func serverAktualisierungEinspielen(version: String, trotzStream: Bool) async throws -> JSONWert
    /// Vorgabe-Kanal (Auftrag Engine 36): Vorgabe und Fingerabdruck der App, mit Server auch dessen Kanal, Vertrauen und
    /// Zertifikat (`passt`: Zertifikat zeigt den Fingerabdruck der App)
    func aktualisierungKanal() async -> JSONWert
    /// Fingerabdruck der App setzen/entfernen; `serverBestaetigen`: beim Server als Kanalvertrauen ablegen
    func setzeAktualisierungKanal(fingerabdruck: String?, zuruecksetzen: Bool, serverBestaetigen: Bool) async throws -> JSONWert
    /// Quellen des Servers (GET /quellen, je Quelle GET /quellen/{id}): stand, darf_aufraeumen, eintraege (id, name, art,
    /// erreichbar, dateien, zuletzt_gescannt, verwaiste_sidecars, verwaist); `vorschau`: Aufraeumen je Quelle mit
    /// verwaisten Sidecars als Vorschau (?probe=1, aendert nichts)
    func quellen(vorschau: Bool) async throws -> JSONWert
    /// Befunde einer Quelle (GET /quellen/{id}/befunde, Recht verwalten), nur lesen: Zaehler und je Befund pfad, grund,
    /// titel, kandidat, vorschlag mit Text in der Sprache der App
    func quelleBefunde(_ quelle: String) async throws -> JSONWert
    /// Merkliste des Geraete-Kontos: verfuegbar, eintraege (titel_id, titel, jahr), juengste zuerst
    func merkliste() async throws -> JSONWert
    /// Merken (an) bzw. vergessen; Server ohne Merkliste 409 keine_merkliste, unbekannter Titel 404
    func setzeMerkliste(_ titel: String, _ an: Bool) async throws -> JSONWert
    /// Zuordnung eines Titels aendern wie das Formular der Detailseite (oeffnet den Titel): `felder` mit titel, jahr,
    /// art (film/folge), serie, staffel, folge; nicht genannte bleiben wie vorbelegt. Ohne Recht pflegen 403, Eingabe
    /// ungueltig 400. Liefert titel_id, status, identitaet, meldung, rueckgaengig (moeglich)
    func zuordnungAendern(_ titel: String, _ felder: [String: JSONWert]) async throws -> JSONWert
    /// Naechste Folge: Einstellung, Kandidat zur laufenden Folge (oder grund), sichtbare Karte mit Restzeit
    func naechsteFolge() async -> JSONWert
    /// Karte am Ende einer Folge: jetzt (sofort abspielen) oder abbrechen; ohne Karte 409 keine_karte
    func steuereNaechsteFolge(_ aktion: String) async throws -> JSONWert
    /// Einrichtungshinweise (tvOS: Inhalt anpassen, HDR-Ausgabe) und Zustand der Anzeige-Anpassung
    func einrichtung() async -> JSONWert
    /// aktion: zeigen, spaeter, pruefen, nicht_mehr_fragen, wieder_fragen. Fehler hinweis_unbekannt (404).
    func bestaetigeHinweis(_ id: String, aktion: String) async throws -> JSONWert
    /// Mediathek filtern (Server-Filter, wie die Filterleiste): nil = unveraendert. Liefert die Mediathek danach.
    func setzeMediathekFilter(_ filter: MediathekFilter) async throws -> Ansicht
    /// PNG des eigenen Fensters, wo die Plattform es erlaubt.
    func bildschirmfoto(maxBreite: Int?) async throws -> Bildschirmfoto
    /// Bild der Ansicht in waehlbarer Groesse, mit Deep Link zur gezeigten Ansicht (`ansicht_bild`).
    func ansichtBild(_ wahl: BildWahl) async throws -> Bildschirmfoto
    /// Deep Link zur gerade gezeigten Ansicht (URL-Schema der App).
    func ansichtLink() -> String
    /// Deep Link oeffnen wie das System (Top Shelf, openurl); liefert die Ansicht danach.
    func oeffneLink(_ link: String) async throws -> Ansicht

    /// Lokale Dateien, zuletzt gespielte Adressen und (wenn verbunden) der Katalog des Servers.
    func suche(_ text: String, grenze: Int) async throws -> [Treffer]

    func serverListe() async -> [ServerEintrag]
    func serverVerbinden(adresse: String, fingerabdruck: String?) async throws -> ServerEintrag
    /// Ohne Code: Kopplung am Server anfragen (der Server zeigt den Code). Mit Code: bestaetigen.
    func serverKoppeln(code: String?) async throws -> JSONWert
    func serverTrennen() async throws
    /// Auf einen weiteren gekoppelten Server umschalten (Serverwahl, Stufe A; Adresse oder `server_id`); der bisherige bleibt
    /// gekoppelt, eine laufende Wiedergabe endet
    func serverUmschalten(adresse: String) async throws -> ServerEintrag
    /// Vorschau: was das Entfernen eines gekoppelten Servers taete. Ausfuehren geht nur auf dem Bildschirm nach Bestaetigung.
    func serverEntfernenVorschau(_ kennung: String) async throws -> JSONWert

    /// Einstellungen der App (ohne die der Steuerung; die verwaltet das Paket selbst).
    func einstellungen() -> [Einstellung]
    func setzeEinstellung(_ name: String, wert: JSONWert) throws -> Einstellung
    func zuletztLeeren()
}

/// Fachlicher Fehler der App mit stabilem Code (fuer REST `code`, fuer MCP im Text).
public struct SteuerFehler: Error, Sendable, Equatable {
    public var code: String
    public var meldung: String
    /// HTTP-Status fuer REST; 422 = verstanden, aber nicht ausfuehrbar.
    public var status: Int
    /// Meldung des Servers als Code mit Werten (`detail_code`, `detail_werte`; protokoll/meldungen.md), damit die
    /// Oberflaeche sie uebersetzen kann. `meldung` bleibt der deutsche Text fuer Steuerung und Logs.
    public var serverMeldung: Meldung?
    /// Schon uebersetzter Text fuer die Oberflaeche (von der App gesetzt), sonst nil.
    public var anzeige: String?
    /// Bei 429: Sekunden bis zum naechsten Versuch (REST `Retry-After`).
    public var wartenS: Int?

    public init(_ code: String, _ meldung: String, status: Int = 422, serverMeldung: Meldung? = nil, anzeige: String? = nil,
                wartenS: Int? = nil) {
        self.wartenS = wartenS
        self.code = code
        self.meldung = meldung
        self.status = status
        self.serverMeldung = serverMeldung
        self.anzeige = anzeige
    }

    public static func nichtVerfuegbar(_ was: String) -> SteuerFehler {
        .init("nicht_unterstuetzt", "\(was) gibt es auf dieser Plattform nicht.", status: 501)
    }
}

// MARK: - Datentypen

public struct Spur: Codable, Sendable, Equatable {
    public var nummer: Int
    /// video, audio, untertitel, andere
    public var art: String
    public var codec: String
    public var sprache: String
    public var name: String?
    public var standard: Bool
    public var abspielbar: Bool
    public var gewaehlt: Bool
    public var details: String
    /// Nur Untertitel: `container` (in der Datei), `server_bilder` (PNG vom Server), `datei` (Untertiteldatei neben dem
    /// Film, Spur ab 10001, `GET /dateien/{id}/untertitel`)
    public var quelle: String?
    /// Nur Untertitel: nur Einblendungen fuer fremdsprachige Stellen (forced)
    public var erzwungen: Bool?
    /// Nur Untertitel: fuer Hoergeschaedigte (SDH, bisher nur aus dem Namen einer Untertiteldatei)
    public var sdh: Bool?
    /// Nur Untertiteldateien: Name neben dem Film ("Film (2001).de.srt")
    public var datei: String?
    /// Nur Untertiteldateien: vom Server per Texterkennung aus einer Bildspur gewonnen (`untertitel_erkennen`, Name
    /// `….ocr.vtt`); kann Lesefehler enthalten
    public var erkannt: Bool?

    public init(nummer: Int, art: String, codec: String, sprache: String, name: String? = nil, standard: Bool,
                abspielbar: Bool, gewaehlt: Bool, details: String, quelle: String? = nil, erzwungen: Bool? = nil,
                sdh: Bool? = nil, datei: String? = nil, erkannt: Bool? = nil) {
        self.erkannt = erkannt
        self.quelle = quelle
        self.erzwungen = erzwungen
        self.sdh = sdh
        self.datei = datei
        self.nummer = nummer
        self.art = art
        self.codec = codec
        self.sprache = sprache
        self.name = name
        self.standard = standard
        self.abspielbar = abspielbar
        self.gewaehlt = gewaehlt
        self.details = details
    }
}

public struct Kapitel: Codable, Sendable, Equatable {
    /// 1-basiert, wie `Steuerbefehl.kapitel`.
    public var nummer: Int
    public var titel: String?
    public var start: Double
    public var ende: Double?

    public init(nummer: Int, titel: String?, start: Double, ende: Double?) {
        self.nummer = nummer
        self.titel = titel
        self.start = start
        self.ende = ende
    }
}

/// Was abgespielt werden soll. Genau eine Quelle.
public struct Wiedergabeauftrag: Sendable, Equatable {
    public enum Quelle: Sendable, Equatable {
        /// Datei, URL, .mpls oder Blu-ray-Ordner (per HTTP mit "/" am Ende).
        case adresse(String)
        /// Titel vom verbundenen Server (`titel_id`, optional `datei_id`).
        case titel(id: String, datei: String?)
        /// Mehrere Adressen nacheinander.
        case playlist([String])
    }

    public var quelle: Quelle
    /// Sekunden; nil = von vorn.
    public var position: Double?
    public var audioSpur: Int?
    /// Bevorzugte Tonsprache (ISO 639-1/-2 oder BCP 47), wenn keine Spur genannt ist.
    public var audioSprache: String?
    public var autoplay: Bool

    public init(quelle: Quelle, position: Double? = nil, audioSpur: Int? = nil, audioSprache: String? = nil, autoplay: Bool = true) {
        self.quelle = quelle
        self.position = position
        self.audioSpur = audioSpur
        self.audioSprache = audioSprache
        self.autoplay = autoplay
    }
}

/// Bewegungsglaettung: `modus` ist der Wunsch (Standard `automatisch`: die App waehlt je Wiedergabe nach Geraet, Probe
/// und Quelle), `gewaehlt` der Modus der laufenden Wiedergabe mit `grund`, `aktiv` laeuft wirklich (aus, wenn das Geraet
/// oder die Quelle nicht passt; Grund in `problem`), `ruht` nach einem Rueckfall (Originalrate, Wiederanlauf spaeter).
/// `probe`: Ergebnis der Glaettungsprobe dieses Geraets (beim ersten Start und nach OS-Update).
public struct GlaettungsStand: Codable, Sendable, Equatable {
    /// Modi des Prozessors (aktiv, gewaehlt) und Wuensche (modus)
    public static let modi = ["aus", "niedrigeLatenz", "hoheQualitaet"]
    public static let wuensche = ["automatisch", "aus", "niedrigeLatenz", "hoheQualitaet"]

    public struct ProbeZeile: Codable, Sendable, Equatable {
        public var modus: String
        public var klasse: String
        public var lauffaehig: Bool
        public var ms: Double?
        public var msLaufend: Double?
        /// Wann `ms_laufend` gemessen wurde (ISO 8601); sie gilt bis zum Neustart des Geraets, hoechstens 7 Tage
        public var msLaufendVom: String?
        /// Zuletzt verworfene laufende Messung mit Grund (kranker Lauf, gealtert)
        public var msLaufendVerworfen: String?
        /// Blockmittel der Probe (ab Probe 3: drei Bloecke, `ms` ist ihr Median)
        public var msBloecke: [Double]?
        /// Ungewertete Aufrufe zum Aufwaermen (ab Probe 3)
        public var aufwaermAufrufe: Int?
        /// Zeilen "2160p@1080p" und "2160p@720p" (ab Probe 4): Anteil von Verkleinern und Hochskalieren an `ms`
        public var msSkalierung: Double?
        public var echtzeit: Bool
        public var zehnBit: Bool
        public var grund: String?
        enum CodingKeys: String, CodingKey {
            case modus, klasse, lauffaehig, ms, echtzeit, grund
            case msLaufend = "ms_laufend", msLaufendVom = "ms_laufend_vom", msLaufendVerworfen = "ms_laufend_verworfen"
            case msBloecke = "ms_bloecke", aufwaermAufrufe = "aufwaerm_aufrufe", msSkalierung = "ms_skalierung"
            case zehnBit = "zehn_bit"
        }
        public init(modus: String, klasse: String, lauffaehig: Bool, ms: Double?, msLaufend: Double?, msLaufendVom: String? = nil,
                    msLaufendVerworfen: String? = nil, msBloecke: [Double]? = nil, aufwaermAufrufe: Int? = nil,
                    msSkalierung: Double? = nil, echtzeit: Bool, zehnBit: Bool, grund: String?) {
            self.msBloecke = msBloecke; self.aufwaermAufrufe = aufwaermAufrufe; self.msSkalierung = msSkalierung
            self.modus = modus; self.klasse = klasse; self.lauffaehig = lauffaehig; self.ms = ms; self.msLaufend = msLaufend
            self.msLaufendVom = msLaufendVom; self.msLaufendVerworfen = msLaufendVerworfen
            self.echtzeit = echtzeit; self.zehnBit = zehnBit; self.grund = grund
        }
    }

    public var modus: String
    public var aktiv: String
    public var problem: String?
    /// Auf diesem Geraet moegliche Modi (immer mit "aus").
    public var verfuegbar: [String]
    public var gewaehlt: String?
    public var automatisch: Bool?
    public var grund: String?
    public var ruht: Bool?
    public var probeLaeuft: Bool?
    public var probeGeraet: String?
    public var probeSystem: String?
    public var probe: [ProbeZeile]?
    /// Strom fuer die Automatik (iPhone/iPad, Auftrag Engine 21 Punkt 4): Stromsparmodus, Akku, Netz, Grund ohne
    /// Glaettung bzw. Ruhe; am Mac und Apple TV ohne Grund
    public var strom: Strom?
    /// Ruhe ohne Rueckfall (Auftrag Engine 24, Punkt 2): Anzeige verborgen, Thermik, Strom; der Wandler laeuft ohne Neustart
    /// wieder an, sobald kein Grund mehr besteht
    public var schonung: Schonung?

    public struct Schonung: Codable, Sendable, Equatable {
        /// Warum niemand das Bild sieht (Fenster verdeckt, Bildschirm aus, App im Hintergrund ...), nil: sichtbar
        public var anzeige: String?
        /// nominal, fair, serious, critical (serious und critical: Ruhe)
        public var thermik: String
        /// Alle Gruende jetzt, leer: nichts haelt die Glaettung an
        public var gruende: [String]
        /// Wandler ruht aus einem dieser Gruende
        public var ruht: Bool
        public init(anzeige: String?, thermik: String, gruende: [String], ruht: Bool) {
            self.anzeige = anzeige; self.thermik = thermik; self.gruende = gruende; self.ruht = ruht
        }
    }

    public struct Strom: Codable, Sendable, Equatable {
        public var stromsparen: Bool
        public var akkuProzent: Int?
        public var amNetz: Bool?
        public var grund: String?
        /// Wandler ruht deswegen (Wiedergabe lief schon mit Glaettung)
        public var ruht: Bool
        enum CodingKeys: String, CodingKey {
            case stromsparen, grund, ruht
            case akkuProzent = "akku_prozent", amNetz = "am_netz"
        }
        public init(stromsparen: Bool, akkuProzent: Int?, amNetz: Bool?, grund: String?, ruht: Bool) {
            self.stromsparen = stromsparen; self.akkuProzent = akkuProzent; self.amNetz = amNetz; self.grund = grund; self.ruht = ruht
        }
    }

    enum CodingKeys: String, CodingKey {
        case modus, aktiv, problem, verfuegbar, gewaehlt, automatisch, grund, ruht, probe, strom, schonung
        case probeLaeuft = "probe_laeuft", probeGeraet = "probe_geraet", probeSystem = "probe_system"
    }

    public init(modus: String, aktiv: String, problem: String? = nil, verfuegbar: [String], gewaehlt: String? = nil,
                automatisch: Bool? = nil, grund: String? = nil, ruht: Bool? = nil, probeLaeuft: Bool? = nil,
                probeGeraet: String? = nil, probeSystem: String? = nil, probe: [ProbeZeile]? = nil, strom: Strom? = nil,
                schonung: Schonung? = nil) {
        self.strom = strom
        self.schonung = schonung
        self.modus = modus
        self.aktiv = aktiv
        self.problem = problem
        self.verfuegbar = verfuegbar
        self.gewaehlt = gewaehlt; self.automatisch = automatisch; self.grund = grund; self.ruht = ruht
        self.probeLaeuft = probeLaeuft; self.probeGeraet = probeGeraet; self.probeSystem = probeSystem; self.probe = probe
    }
}

/// Sprachcodes vergleichen: ISO 639-1 ("de"), 639-2/T ("deu"), 639-2/B ("ger", Matroska) und BCP 47
/// ("de-AT") gelten als gleich, wenn sie dieselbe Sprache meinen.
public enum Sprache {
    /// 639-2/B-Codes, die Locale nicht kennt.
    static let bibliografisch: [String: String] = [
        "ger": "de", "fre": "fr", "dut": "nl", "chi": "zh", "cze": "cs", "gre": "el", "per": "fa", "rum": "ro", "slo": "sk",
        "alb": "sq", "arm": "hy", "baq": "eu", "bur": "my", "geo": "ka", "ice": "is", "mac": "mk", "mao": "mi", "may": "ms",
        "tib": "bo", "wel": "cy",
    ]

    /// Zweibuchstabiger Code oder der Eingabewert in Kleinbuchstaben.
    public static func kurz(_ code: String) -> String {
        let c = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        if let b = bibliografisch[c] { return b }
        if c.count == 3, let a = Locale.LanguageCode(c).identifier(.alpha2) { return a }
        return c
    }

    public static func gleich(_ a: String, _ b: String) -> Bool {
        let x = kurz(a), y = kurz(b)
        return !x.isEmpty && x != "und" && x == y
    }
}

/// Zustand der Oberflaeche.
public struct Ansicht: Codable, Sendable, Equatable {
    /// auswahl, server, mediathek, titel, wiedergabe, einstellungen
    public var bildschirm: String
    /// Ein- und ausblendbare Teile: bedienung, spuren, kopplung …
    public var eingeblendet: [String]
    /// Element mit Fokus: auf tvOS der Fokus der Fokus-Engine, sonst das zuletzt aktivierte oder gesetzte.
    public var fokus: String?
    public var elemente: [Element]
    /// Fenster- bzw. Bildschirmgroesse in Punkten.
    public var breite: Double
    public var hoehe: Double
    /// Ueberschrift des Bildschirms (Name des Servers, des Titels …).
    public var titel: String?
    /// Weg dorthin, etwa ["auswahl", "mediathek", "titel:tit-7"]; `zurueck` geht einen Schritt.
    public var pfad: [String]?
    /// Ausgewaehltes Element (hervorgehoben, nicht aktiviert).
    public var auswahl: String?
    /// Suchtext der Liste (mediathek).
    public var suche: String?
    /// Die Liste hat weitere Eintraege (`nachladen`).
    public var mehr: Bool?
    /// Laedt gerade, Fehler des Servers o. Ae.
    public var hinweis: String?
    /// Rechteck des Elements mit Fokus im Fenster (Build 12): tvOS der Rahmen des fokussierten Elements der
    /// Fokus-Engine, sonst der Rahmen des Elements `fokus`, wenn die Ansicht ihn meldet.
    public var fokusRahmen: Rahmen?
    /// Groesse des Fensters in Punkten, auf die sich `fokus_rahmen` und `rahmen` beziehen (das Bild aus ansicht_bild
    /// zeigt genau dieses Fenster). `breite`/`hoehe` nennen dagegen die Flaeche der Ansicht (tvOS ohne Sicherheitsrand).
    public var fensterBreite: Double?
    public var fensterHoehe: Double?

    enum CodingKeys: String, CodingKey {
        case bildschirm, eingeblendet, fokus, elemente, breite, hoehe, titel, pfad, auswahl, suche, mehr, hinweis
        case fokusRahmen = "fokus_rahmen", fensterBreite = "fenster_breite", fensterHoehe = "fenster_hoehe"
    }

    /// Rechteck in Punkten des Fensters, Ursprung oben links.
    public struct Rahmen: Codable, Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var breite: Double
        public var hoehe: Double

        public init(x: Double, y: Double, breite: Double, hoehe: Double) {
            self.x = (x * 10).rounded() / 10
            self.y = (y * 10).rounded() / 10
            self.breite = (breite * 10).rounded() / 10
            self.hoehe = (hoehe * 10).rounded() / 10
        }

        public var mitteX: Double { x + breite / 2 }
        public var mitteY: Double { y + hoehe / 2 }

        /// Bester Nachbar in einer Richtung (links, rechts, hoch, runter), wie eine Fokus-Engine waehlt: nur Kandidaten,
        /// deren Mitte in der Richtung liegt; der Abstand entlang der Richtung zaehlt einfach, der Versatz quer dazu
        /// doppelt, und Kandidaten, die sich quer mit dem Ausgang ueberlappen, gehen vor.
        public func nachbar<T>(_ richtung: String, unter kandidaten: [(T, Rahmen)]) -> T? {
            var bester: (T, Double)?
            for (k, r) in kandidaten {
                let dx = r.mitteX - mitteX, dy = r.mitteY - mitteY
                let laengs: Double, quer: Double, ueberlappt: Bool
                switch richtung {
                case "links": laengs = -dx; quer = abs(dy); ueberlappt = r.y < y + hoehe && y < r.y + r.hoehe
                case "rechts": laengs = dx; quer = abs(dy); ueberlappt = r.y < y + hoehe && y < r.y + r.hoehe
                case "hoch": laengs = -dy; quer = abs(dx); ueberlappt = r.x < x + breite && x < r.x + r.breite
                case "runter": laengs = dy; quer = abs(dx); ueberlappt = r.x < x + breite && x < r.x + r.breite
                default: return nil
                }
                guard laengs > 1 else { continue }
                let wert = laengs + 2 * quer + (ueberlappt ? 0 : 10_000)
                if bester == nil || wert < bester!.1 { bester = (k, wert) }
            }
            return bester?.0
        }
    }

    public struct Element: Codable, Sendable, Equatable {
        /// Kennung fuer `ansicht_navigieren` (`aktivieren`, `auswahl`, `fokus`).
        public var id: String
        /// knopf, eintrag, textfeld, schalter, text
        public var art: String
        public var text: String
        public var aktiv: Bool
        /// Zusatz zur Zeile (Jahr, Laufzeit, Spielbarkeit …).
        public var details: String?
        /// Rechteck des Elements im Fenster, soweit die Ansicht es meldet und es gerade im Fenster liegt (Build 12).
        public var rahmen: Rahmen?

        public init(id: String, art: String, text: String, aktiv: Bool = true, details: String? = nil) {
            self.id = id
            self.art = art
            self.text = text
            self.aktiv = aktiv
            self.details = details
        }
    }

    public init(bildschirm: String, eingeblendet: [String], fokus: String?, elemente: [Element], breite: Double, hoehe: Double,
                titel: String? = nil, pfad: [String]? = nil, auswahl: String? = nil, suche: String? = nil, mehr: Bool? = nil,
                hinweis: String? = nil) {
        self.bildschirm = bildschirm
        self.eingeblendet = eingeblendet
        self.fokus = fokus
        self.elemente = elemente
        self.breite = breite
        self.hoehe = hoehe
        self.titel = titel
        self.pfad = pfad
        self.auswahl = auswahl
        self.suche = suche
        self.mehr = mehr
        self.hinweis = hinweis
    }
}

/// Wohin die Oberflaeche soll. Alles optional, in dieser Reihenfolge ausgefuehrt:
/// Bildschirm wechseln, Titel oeffnen, Text eintragen, suchen, Teile ein-/ausblenden, nachladen,
/// Auswahl setzen, Fokus setzen, Element aktivieren.
public struct Navigation: Codable, Sendable, Equatable {
    /// auswahl, server, mediathek, wiedergabe, einstellungen, steuerung, zurueck
    public var bildschirm: String?
    /// Titel des Servers oeffnen (Bildschirm titel), wie ein Klick auf den Eintrag in der Mediathek.
    public var titelId: String?
    /// Text fuer das Adressfeld der Auswahl.
    public var adresse: String?
    /// Suchtext der Mediathek ("" = alle).
    public var suche: String?
    public var einblenden: [String]?
    public var ausblenden: [String]?
    /// Naechste Seite der Liste laden (mediathek).
    public var nachladen: Bool?
    /// Element hervorheben, ohne es zu aktivieren (auf tvOS bekommt es auch den Fokus).
    public var auswahl: String?
    /// Fokus auf ein Element (tvOS: Fokus-Engine; sonst wie auswahl).
    public var fokus: String?
    /// Element-ID aus `ansicht_lesen`.
    public var aktivieren: String?
    /// Mediathek-Raster gleichmaessig rollen (Messung, Mac und iPhone/iPad): Punkte je Sekunde, negativ nach oben, 0 haelt an
    public var rollen: Double?
    /// Wie lange gerollt wird (Standard 10 s); am Ende des Rasters ist frueher Schluss
    public var rollenSekunden: Double?

    enum CodingKeys: String, CodingKey {
        case bildschirm, adresse, suche, einblenden, ausblenden, nachladen, auswahl, fokus, aktivieren, rollen
        case titelId = "titel_id"
        case rollenSekunden = "rollen_sekunden"
    }

    public init(bildschirm: String? = nil, titelId: String? = nil, adresse: String? = nil, suche: String? = nil,
                einblenden: [String]? = nil, ausblenden: [String]? = nil, nachladen: Bool? = nil, auswahl: String? = nil,
                fokus: String? = nil, aktivieren: String? = nil, rollen: Double? = nil, rollenSekunden: Double? = nil) {
        self.rollen = rollen
        self.rollenSekunden = rollenSekunden
        self.bildschirm = bildschirm
        self.titelId = titelId
        self.adresse = adresse
        self.suche = suche
        self.einblenden = einblenden
        self.ausblenden = ausblenden
        self.nachladen = nachladen
        self.auswahl = auswahl
        self.fokus = fokus
        self.aktivieren = aktivieren
    }
}

/// Filter der Mediathek fuer `mediathek_filter_setzen`. Fehlt ein Feld, bleibt es, wie es ist.
public struct MediathekFilter: Codable, Sendable, Equatable {
    /// alle, filme, serien
    public var art: String?
    /// Wikidata-Q-ID aus `GET /genres` (Element `genre:<id>`) oder Name; "" = alle Genres
    public var genre: String?
    /// Vierstellig; 0 = keine Grenze
    public var jahrVon: Int?
    public var jahrBis: Int?
    /// name, jahr, hinzugefuegt, laufzeit, mit - absteigend; "" = Katalog (wie name)
    public var sortierung: String?
    /// Suchtext ("" = alle)
    public var suche: String?

    enum CodingKeys: String, CodingKey {
        case art, genre, sortierung, suche
        case jahrVon = "jahr_von", jahrBis = "jahr_bis"
    }

    public init(art: String? = nil, genre: String? = nil, jahrVon: Int? = nil, jahrBis: Int? = nil, sortierung: String? = nil, suche: String? = nil) {
        self.art = art; self.genre = genre; self.jahrVon = jahrVon; self.jahrBis = jahrBis; self.sortierung = sortierung; self.suche = suche
    }
}

public struct Bildschirmfoto: Sendable, Equatable {
    public var png: Data
    public var breite: Int
    public var hoehe: Int
    /// Was fehlt, z. B. "Videobild nicht enthalten (Display-Layer)".
    public var hinweis: String?
    /// Deep Link zur Ansicht, die das Bild zeigt.
    public var link: String?
    /// Bildschirm wie in `ansicht_lesen`.
    public var bildschirm: String?
    /// Groesse des Fensters in Punkten und Pixeln je Punkt (Skala des Bildschirms).
    public var skala: Double?
    /// Bildschirm in echten Pixeln mit Skalierung ("3840x2160 px (Skalierung 2)"; Befund Apple TV 16: das Foto hat
    /// Punkte, 1920x1080 bei einem 4K-Bildschirm)
    public var bildschirmPixel: String?
    /// Typ der Daten in `png`: image/png (Vorgabe) oder image/jpeg (`format: jpeg`, Build 12). Der Name `png` bleibt.
    public var mime = "image/png"
    /// Dauer in der App in ms: gesamt und der Anteil auf dem Hauptthread (Zeichnen der Oberflaeche, Greifen des Videobilds).
    public var dauerMs: Double?
    public var hauptthreadMs: Double?
    /// Dauer nach Teilen in ms, etwa "zeichnen 150, videopuffer 55, rest 2; wandeln 20, verkleinern16 40, skalieren 5, kodieren 2; quelle 3840x2160 16 bit …" (vor dem
    /// Semikolon der Hauptthread, danach die Rechnung daneben; Auftrag Engine 50: welcher Teil kostet am Apple TV rund
    /// 210 ms je Bild in der Wiedergabe?)
    public var teile: String?

    public init(png: Data, breite: Int, hoehe: Int, hinweis: String? = nil, link: String? = nil, bildschirm: String? = nil,
                skala: Double? = nil) {
        self.png = png
        self.breite = breite
        self.hoehe = hoehe
        self.hinweis = hinweis
        self.link = link
        self.bildschirm = bildschirm
        self.skala = skala
    }
}

/// Stand von Bild-in-Bild (`bild_im_bild_lesen/_setzen`).
public struct BildImBildStand: Codable, Sendable, Equatable {
    /// Geraet und Plattform koennen Bild-in-Bild (AVPictureInPictureController.isPictureInPictureSupported)
    public var unterstuetzt: Bool
    /// Gerade jetzt startbar (Video laeuft und ist bereit)
    public var moeglich: Bool
    public var aktiv: Bool
    /// iOS: startet beim Wechsel zum Home-Bildschirm selbst
    public var automatisch: Bool
    /// Letzter Fehler beim Start
    public var fehler: String?

    public init(unterstuetzt: Bool, moeglich: Bool, aktiv: Bool, automatisch: Bool, fehler: String? = nil) {
        self.unterstuetzt = unterstuetzt
        self.moeglich = moeglich
        self.aktiv = aktiv
        self.automatisch = automatisch
        self.fehler = fehler
    }
}

/// Stand des A/B-Vergleichs der Glaettung (`glaettung_umschalten`, nur Testbetrieb).
public struct GlaettungsVergleichStand: Codable, Sendable, Equatable {
    /// Zwischenbilder gerade aus (Vergleich)
    public var aus: Bool
    public var modus: String
    /// "1280x720 statt 1920x1080"; nil = Quellgroesse
    public var arbeitsgroesse: String?
    /// Prozessorzeit je Bildpaar, gleitend und Mittel (ms)
    public var prozessorMs: Double
    public var prozessorMsMittel: Double
    public var ausgabeBilderS: Double?
    public var quelleBilderS: Double?
    public var ruht: Bool
    public var problem: String?
    public var umschaltungen: Int
    /// Text der Einblendung ueber dem Bild
    public var einblendung: String

    enum CodingKeys: String, CodingKey {
        case aus, modus, arbeitsgroesse, ruht, problem, umschaltungen, einblendung
        case prozessorMs = "prozessor_ms", prozessorMsMittel = "prozessor_ms_mittel"
        case ausgabeBilderS = "ausgabe_bilder_s", quelleBilderS = "quelle_bilder_s"
    }

    public init(aus: Bool, modus: String, arbeitsgroesse: String?, prozessorMs: Double, prozessorMsMittel: Double,
                ausgabeBilderS: Double?, quelleBilderS: Double?, ruht: Bool, problem: String?, umschaltungen: Int,
                einblendung: String) {
        self.aus = aus; self.modus = modus; self.arbeitsgroesse = arbeitsgroesse; self.prozessorMs = prozessorMs
        self.prozessorMsMittel = prozessorMsMittel; self.ausgabeBilderS = ausgabeBilderS; self.quelleBilderS = quelleBilderS
        self.ruht = ruht; self.problem = problem; self.umschaltungen = umschaltungen; self.einblendung = einblendung
    }
}

/// Stand des Schlummer-Timers (`schlummer_lesen/_setzen`).
public struct SchlummerStand: Codable, Sendable, Equatable {
    public var aktiv: Bool
    /// minuten, kapitelende, titelende
    public var art: String?
    /// Sekunden bis zum Anhalten (bei Kapitel- und Titelende nach der Position der Wiedergabe), sonst nil
    public var restS: Double?
    /// Zeitpunkt des Anhaltens (ISO 8601), bei Minuten
    public var endet: String?

    enum CodingKeys: String, CodingKey { case aktiv, art, restS = "rest_s", endet }

    public init(aktiv: Bool, art: String? = nil, restS: Double? = nil, endet: String? = nil) {
        self.aktiv = aktiv
        self.art = art
        self.restS = restS
        self.endet = endet
    }
}

/// Aussehen der Untertitel. nil = von der naechsten Ebene (Wiedergabe -> Einstellung -> System).
public struct UntertitelStilWerte: Codable, Sendable, Equatable {
    /// Faktor auf die Grundgroesse (4,5 % der Bildhoehe), 0,5 bis 2
    public var groesse: Double?
    /// Schriftfarbe #RRGGBB
    public var farbe: String?
    /// keiner (nur Schatten), halb (Kasten 50 %), voll (Kasten deckend)
    public var hintergrund: String?
    /// unten, oben (Textuntertitel; Bilduntertitel bleiben, wo der Strom sie hinlegt)
    public var position: String?
    /// Faktor fuer Bilduntertitel (PGS, VobSub), 0,5 bis 1,5
    public var bildgroesse: Double?

    public init(groesse: Double? = nil, farbe: String? = nil, hintergrund: String? = nil, position: String? = nil, bildgroesse: Double? = nil) {
        self.groesse = groesse
        self.farbe = farbe
        self.hintergrund = hintergrund
        self.position = position
        self.bildgroesse = bildgroesse
    }

    public static let felder = ["groesse", "farbe", "hintergrund", "position", "bildgroesse"]
    public static let hintergruende = ["keiner", "halb", "voll"]
    public static let positionen = ["unten", "oben"]
    /// Farbnamen, die `untertitel_darstellung_setzen` neben #RRGGBB annimmt
    public static let farbnamen: [String: String] = ["weiss": "#FFFFFF", "gelb": "#FFE600", "gruen": "#4CFF4C", "cyan": "#00FFFF",
                                                     "magenta": "#FF4CFF", "rot": "#FF4C4C", "blau": "#4C9CFF", "schwarz": "#000000"]

    /// Wert dieser Ebene, sonst der von `darunter`
    public func ueber(_ darunter: UntertitelStilWerte) -> UntertitelStilWerte {
        UntertitelStilWerte(groesse: groesse ?? darunter.groesse, farbe: farbe ?? darunter.farbe, hintergrund: hintergrund ?? darunter.hintergrund,
                            position: position ?? darunter.position, bildgroesse: bildgroesse ?? darunter.bildgroesse)
    }

    func hat(_ feld: String) -> Bool {
        switch feld {
        case "groesse": groesse != nil
        case "farbe": farbe != nil
        case "hintergrund": hintergrund != nil
        case "position": position != nil
        case "bildgroesse": bildgroesse != nil
        default: false
        }
    }

    /// Ein Feld aus JSON setzen und pruefen; "system"/"standard"/null leert es. Fehler als SteuerFehler 400.
    public mutating func setze(_ feld: String, _ wert: JSONWert) throws {
        let leer = wert == .null || ["system", "standard", ""].contains(wert.text ?? "-")
        func zahl(_ bereich: ClosedRange<Double>) throws -> Double? {
            if leer { return nil }
            guard let z = wert.zahl ?? wert.ganz.map(Double.init), bereich.contains(z) else {
                throw SteuerFehler("ungueltige_anfrage", "\(feld): Zahl \(bereich.lowerBound) bis \(bereich.upperBound) oder system.", status: 400)
            }
            return (z * 100).rounded() / 100
        }
        func wahl(_ werte: [String]) throws -> String? {
            if leer { return nil }
            guard let t = wert.text, werte.contains(t) else {
                throw SteuerFehler("ungueltige_anfrage", "\(feld): \(werte.joined(separator: ", ")) oder system.", status: 400)
            }
            return t
        }
        switch feld {
        case "groesse": groesse = try zahl(0.5...2)
        case "bildgroesse": bildgroesse = try zahl(0.5...1.5)
        case "hintergrund": hintergrund = try wahl(Self.hintergruende)
        case "position": position = try wahl(Self.positionen)
        case "farbe":
            if leer { farbe = nil; return }
            guard let t = wert.text?.lowercased(), let hex = Self.farbnamen[t] ?? Self.hex(t) else {
                throw SteuerFehler("ungueltige_anfrage", "farbe: #RRGGBB, \(Self.farbnamen.keys.sorted().joined(separator: ", ")) oder system.", status: 400)
            }
            farbe = hex
        default:
            throw SteuerFehler("ungueltige_anfrage", "Feld \(feld) gibt es nicht (\(Self.felder.joined(separator: ", "))).", status: 400)
        }
    }

    /// "#rrggbb" -> "#RRGGBB", sonst nil
    public static func hex(_ s: String) -> String? {
        let t = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard t.count == 6, t.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + t.uppercased()
    }
}

/// Antwort von `untertitel_darstellung_lesen/_setzen`.
public struct UntertitelDarstellung: Codable, Sendable, Equatable {
    /// Was gerade gilt (alle Felder gesetzt)
    public var wirksam: UntertitelStilWerte
    /// Je Feld, woher der Wert kommt: system, einstellung, wiedergabe
    public var quelle: [String: String]
    public var system: UntertitelStilWerte
    public var einstellung: UntertitelStilWerte
    public var wiedergabe: UntertitelStilWerte

    public init(system: UntertitelStilWerte, einstellung: UntertitelStilWerte, wiedergabe: UntertitelStilWerte) {
        self.system = system
        self.einstellung = einstellung
        self.wiedergabe = wiedergabe
        wirksam = wiedergabe.ueber(einstellung.ueber(system))
        var q: [String: String] = [:]
        for f in UntertitelStilWerte.felder { q[f] = wiedergabe.hat(f) ? "wiedergabe" : einstellung.hat(f) ? "einstellung" : "system" }
        quelle = q
    }
}

/// Ton- und Untertitelversatz (`wiedergabe_versatz_lesen/_setzen`).
public struct VersatzStand: Codable, Sendable, Equatable {
    /// Millisekunden, positiv = spaeter
    public var tonMs: Int
    public var untertitelMs: Int
    /// Schluessel der Fassung (`datei:<id>` oder `url:<adresse>`), unter dem der Versatz gemerkt wird
    public var fassung: String?
    /// Fuer diese Fassung liegt ein gemerkter Versatz vor
    public var gespeichert: Bool
    /// Fassung vom Server: Versatz liegt dort (true, gilt fuer alle Geraete), der Server kennt ihn nicht (false,
    /// nur lokal), nicht bekannt oder keine Fassung vom Server (nil)
    public var amServer: Bool?
    public var minMs = -5000
    public var maxMs = 5000
    public var schrittMs = 10

    enum CodingKeys: String, CodingKey {
        case tonMs = "ton_ms", untertitelMs = "untertitel_ms", fassung, gespeichert, amServer = "am_server"
        case minMs = "min_ms", maxMs = "max_ms", schrittMs = "schritt_ms"
    }

    public init(tonMs: Int, untertitelMs: Int, fassung: String?, gespeichert: Bool, amServer: Bool? = nil) {
        self.amServer = amServer
        self.tonMs = tonMs
        self.untertitelMs = untertitelMs
        self.fassung = fassung
        self.gespeichert = gespeichert
    }
}

/// Groesse fuer `ansicht_bild`: verkleinert mit gleichem Seitenverhaeltnis, bis Breite und Hoehe passen.
public struct BildWahl: Sendable, Equatable {
    public var maxBreite: Int?
    public var maxHoehe: Int?
    /// true: volle Aufloesung des Bildschirms (Pixel), sonst Punkte (Retina halb so gross).
    public var pixel: Bool
    /// true: JPEG statt PNG (Build 12; kleiner und schneller kodiert, fuer haeufige Bilder wie im Cockpit).
    public var jpeg: Bool
    /// JPEG-Qualitaet 0,1 bis 1 (Vorgabe 0,6); bei PNG ohne Wirkung.
    public var qualitaet: Double?

    public init(maxBreite: Int? = nil, maxHoehe: Int? = nil, pixel: Bool = false, jpeg: Bool = false, qualitaet: Double? = nil) {
        self.maxBreite = maxBreite
        self.maxHoehe = maxHoehe
        self.pixel = pixel
        self.jpeg = jpeg
        self.qualitaet = qualitaet
    }

    /// Aus den Argumenten von `bildschirmfoto`/`ansicht_bild` (`format`: png oder jpeg).
    public static func aus(_ a: JSONWert) -> BildWahl {
        BildWahl(maxBreite: a["max_breite"]?.ganz, maxHoehe: a["max_hoehe"]?.ganz, pixel: a["pixel"]?.bool ?? false,
                 jpeg: a["format"]?.text == "jpeg", qualitaet: a["qualitaet"]?.zahl)
    }

    public var jpegQualitaet: Double { min(1, max(0.1, qualitaet ?? 0.6)) }

    /// Zielgroesse fuer ein Bild von `breite` x `hoehe`: nie groesser als das Bild.
    public func zielgroesse(breite: Int, hoehe: Int) -> (Int, Int) {
        guard breite > 0, hoehe > 0 else { return (breite, hoehe) }
        var f = 1.0
        if let m = maxBreite, m < breite { f = min(f, Double(m) / Double(breite)) }
        if let m = maxHoehe, m < hoehe { f = min(f, Double(m) / Double(hoehe)) }
        return (max(1, Int((Double(breite) * f).rounded())), max(1, Int((Double(hoehe) * f).rounded())))
    }
}

public struct Treffer: Codable, Sendable, Equatable {
    /// datei, zuletzt, titel
    public var art: String
    public var name: String
    /// Fuer `wiedergabe_starten` mit `adresse`.
    public var adresse: String?
    /// Fuer `wiedergabe_starten` mit `titel_id`.
    public var titelId: String?
    public var jahr: Int?
    /// Titel vom Server: worueber die Suche traf (`treffer_grund` des Servers: titel, titel_anfang, originaltitel,
    /// serie, besetzung, regie, tippfehler, inhalt, ...), Originaltitel, Serie mit Folge und der Hinweis der Kachel
    public var trefferGrund: String?
    public var originaltitel: String?
    public var serie: String?
    public var hinweis: String?

    public init(art: String, name: String, adresse: String? = nil, titelId: String? = nil, jahr: Int? = nil) {
        self.art = art
        self.name = name
        self.adresse = adresse
        self.titelId = titelId
        self.jahr = jahr
    }

    enum CodingKeys: String, CodingKey {
        case art, name, adresse, titelId = "titel_id", jahr, trefferGrund = "treffer_grund", originaltitel, serie, hinweis
    }
}

public struct ServerEintrag: Codable, Sendable, Equatable {
    public var name: String
    public var adresse: String
    /// bonjour, eingetragen, weiterer (gekoppelt, geparkt; `server_umschalten`)
    public var herkunft: String
    public var fingerabdruck: String?
    public var verbunden: Bool
    public var gekoppelt: Bool
    /// ID dieses Geraets beim Server (aus der Kopplung).
    public var geraetId: String?
    /// Server-Weg: verbunden, getrennt (…), angehalten (…), abgelehnt (…), aus.
    public var serverWeg: String?
    /// Kennung des Servers (`GET /server`), wenn bekannt
    public var serverId: String?
    /// Schluessel fuer `server_umschalten`, `server_entfernen` und die Elemente des Bildschirms `server_wahl`
    /// (`server_id`, sonst die Adresse)
    public var schluessel: String?
    /// Erreichbarkeit fuer gekoppelte Server: gruen, gelb (Probe laeuft), rot, grau (noch nicht geprobt)
    public var ampel: String?

    public init(name: String, adresse: String, herkunft: String, fingerabdruck: String? = nil, verbunden: Bool, gekoppelt: Bool,
                geraetId: String? = nil, serverWeg: String? = nil, serverId: String? = nil, schluessel: String? = nil,
                ampel: String? = nil) {
        self.name = name
        self.adresse = adresse
        self.herkunft = herkunft
        self.fingerabdruck = fingerabdruck
        self.verbunden = verbunden
        self.gekoppelt = gekoppelt
        self.geraetId = geraetId
        self.serverWeg = serverWeg
        self.serverId = serverId
        self.schluessel = schluessel
        self.ampel = ampel
    }

    enum CodingKeys: String, CodingKey {
        case name, adresse, herkunft, fingerabdruck, verbunden, gekoppelt, geraetId = "geraet_id", serverWeg = "server_weg",
             serverId = "server_id", schluessel, ampel
    }
}

public struct Einstellung: Codable, Sendable, Equatable {
    public var name: String
    public var wert: JSONWert
    /// boolean, integer, number, string
    public var typ: String
    public var beschreibung: String
    /// false: nur in der App aenderbar (etwa LAN-Freigabe der Steuerung).
    public var aenderbar: Bool

    public init(name: String, wert: JSONWert, typ: String, beschreibung: String, aenderbar: Bool = true) {
        self.name = name
        self.wert = wert
        self.typ = typ
        self.beschreibung = beschreibung
        self.aenderbar = aenderbar
    }
}
