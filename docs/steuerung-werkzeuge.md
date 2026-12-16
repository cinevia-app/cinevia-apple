# Werkzeug-Referenz

Erzeugt mit `swift run steuerung-werkzeug referenz` aus dem Katalog. Nicht von Hand aendern.

| Werkzeug | Stufe | Rolle | REST | Titel |
|---|---|---|---|---|
| `zustand_lesen` | lesen | lesen | `GET /api/v1/zustand` | Wiedergabezustand lesen |
| `wiedergabe_starten` | interaktion | steuern | `POST /api/v1/wiedergabe` | Wiedergabe starten |
| `wiedergabe_steuern` | interaktion | steuern | `POST /api/v1/befehle` | Wiedergabe steuern |
| `wiedergabe_geschwindigkeit` | interaktion | steuern | `POST /api/v1/geschwindigkeit` | Geschwindigkeit setzen |
| `tonspur_waehlen` | interaktion | steuern | `POST /api/v1/tonspur` | Tonspur waehlen |
| `winkel_waehlen` | interaktion | steuern | `PUT /api/v1/winkel` | Winkel waehlen |
| `taste_druecken` | interaktion | steuern | `POST /api/v1/taste` | Taste druecken |
| `untertitel_waehlen` | interaktion | steuern | `POST /api/v1/untertitel` | Untertitel waehlen |
| `glaettung_lesen` | lesen | lesen | `GET /api/v1/glaettung` | Bewegungsglaettung lesen |
| `glaettung_setzen` | interaktion | steuern | `POST /api/v1/glaettung` | Bewegungsglaettung setzen |
| `glaettung_umschalten` | interaktion | steuern | `POST /api/v1/glaettung/umschalten` | Glaettung A/B vergleichen |
| `spuren_auflisten` | lesen | lesen | `GET /api/v1/spuren` | Spuren auflisten |
| `kapitel_auflisten` | lesen | lesen | `GET /api/v1/kapitel` | Kapitel auflisten |
| `warteschlange_lesen` | lesen | lesen | `GET /api/v1/warteschlange` | Warteschlange lesen |
| `diagnose_lesen` | lesen | lesen | `GET /api/v1/diagnose` | Diagnose der Engine lesen |
| `ansicht_lesen` | lesen | lesen | `GET /api/v1/ansicht` | Ansicht lesen |
| `fokus_bewegen` | interaktion | steuern | `POST /api/v1/ansicht/fokus` | Fokus bewegen |
| `ansicht_navigieren` | interaktion | steuern | `POST /api/v1/ansicht` | Ansicht fuehren |
| `altersfreigabe_lesen` | lesen | lesen | `GET /api/v1/altersfreigabe` | Altersfreigabe lesen |
| `altersfreigabe_setzen` | interaktion | verwalten | `PUT /api/v1/altersfreigabe` | Altersfreigabe setzen |
| `profil_lesen` | lesen | lesen | `GET /api/v1/profil` | Profile lesen |
| `profil_waehlen` | interaktion | steuern | `PUT /api/v1/profil` | Profil waehlen |
| `nicht_verfuegbar_lesen` | lesen | lesen | `GET /api/v1/nicht-verfuegbar` | Nicht abspielbare Titel lesen |
| `verbindung_lesen` | lesen | lesen | `GET /api/v1/verbindung` | Verbindung zum Server lesen |
| `server_lesen` | lesen | lesen | `GET /api/v1/server/stand` | Stand des Servers lesen |
| `server_aktualisierung_lesen` | lesen | lesen | `GET /api/v1/server/aktualisierung` | Aktualisierung des Servers lesen |
| `server_aktualisierung_einspielen` | destruktiv | verwalten | `POST /api/v1/server/aktualisierung/einspielen` | Aktualisierung des Servers einspielen |
| `aktualisierung_kanal_lesen` | lesen | lesen | `GET /api/v1/aktualisierung/kanal` | Aktualisierungskanal des Servers lesen |
| `aktualisierung_kanal_setzen` | interaktion | steuern | `PATCH /api/v1/aktualisierung/kanal` | Fingerabdruck fuer den Aktualisierungskanal setzen |
| `sicherung_einstellen` | interaktion | steuern | `PATCH /api/v1/server/sicherung` | Taegliche Sicherung einstellen |
| `quellen_lesen` | lesen | lesen | `GET /api/v1/server/quellen` | Quellen des Servers lesen |
| `quelle_befunde_lesen` | lesen | lesen | `GET /api/v1/server/quellen/befunde` | Befunde einer Quelle lesen |
| `merkliste_lesen` | lesen | lesen | `GET /api/v1/merkliste` | Merkliste lesen |
| `merkliste_setzen` | interaktion | steuern | `PUT /api/v1/merkliste` | Merkliste setzen |
| `zuordnung_aendern` | interaktion | steuern | `PUT /api/v1/zuordnung` | Zuordnung aendern |
| `auftraege_lesen` | lesen | lesen | `GET /api/v1/auftraege` | Auftraege lesen |
| `auftrag_anlegen` | interaktion | steuern | `POST /api/v1/auftraege` | Auftrag anlegen |
| `auftraege_anlegen` | interaktion | steuern | `POST /api/v1/auftraege/stapel` | Auftraege anlegen (Stapel) |
| `umzuwandeln_lesen` | lesen | lesen | `GET /api/v1/umzuwandeln` | DVDs zum Umwandeln lesen |
| `dvds_einreihen` | interaktion | steuern | `POST /api/v1/auftraege/einreihen` | Alle DVDs einreihen |
| `auftraege_uebersicht` | lesen | lesen | `GET /api/v1/umwandler/uebersicht` | Warteschlange lesen |
| `umwandler_einstellungen_lesen` | lesen | lesen | `GET /api/v1/umwandler/einstellungen` | Einstellungen des Umwandlers lesen |
| `umwandler_einstellungen_setzen` | interaktion | steuern | `PATCH /api/v1/umwandler/einstellungen` | Einstellungen des Umwandlers setzen |
| `auftrag_abbrechen` | interaktion | steuern | `DELETE /api/v1/auftraege/{auftrag_id}` | Auftrag abbrechen |
| `auftrag_wiederholen` | interaktion | steuern | `POST /api/v1/auftraege/{auftrag_id}/wiederholen` | Auftrag wiederholen |
| `naechste_folge_lesen` | lesen | lesen | `GET /api/v1/wiedergabe/naechste-folge` | Naechste Folge lesen |
| `naechste_folge_steuern` | interaktion | steuern | `POST /api/v1/wiedergabe/naechste-folge` | Naechste Folge steuern |
| `anzeige_anpassung_lesen` | lesen | lesen | `GET /api/v1/anzeige/anpassung` | Anzeige-Anpassung lesen |
| `einrichtungshinweis_bestaetigen` | interaktion | steuern | `POST /api/v1/einrichtung/hinweis` | Einrichtungshinweis bestaetigen |
| `mediathek_filter_setzen` | interaktion | steuern | `PATCH /api/v1/mediathek/filter` | Mediathek filtern |
| `bildschirmfoto` | lesen | lesen | `GET /api/v1/bildschirmfoto` | Bildschirmfoto |
| `top_shelf_lesen` | lesen | lesen | `GET /api/v1/topshelf` | Top Shelf lesen |
| `schlummer_lesen` | lesen | lesen | `GET /api/v1/schlummer` | Schlummer-Timer lesen |
| `diagnose_anzeige_setzen` | interaktion | steuern | `PATCH /api/v1/diagnose/anzeige` | Diagnose-Einblendung schalten |
| `bildraender_lesen` | lesen | lesen | `GET /api/v1/bildraender` | Bildraender lesen |
| `bildraender_setzen` | interaktion | steuern | `PATCH /api/v1/bildraender` | Bildraender pruefen setzen |
| `diagnose_exportieren` | interaktion | steuern | `POST /api/v1/diagnose/export` | Diagnose exportieren |
| `schlummer_setzen` | interaktion | steuern | `POST /api/v1/schlummer` | Schlummer-Timer setzen |
| `bild_im_bild_lesen` | lesen | lesen | `GET /api/v1/bildimbild` | Bild-in-Bild lesen |
| `bild_im_bild_setzen` | interaktion | steuern | `PATCH /api/v1/bildimbild` | Bild-in-Bild setzen |
| `untertitel_darstellung_lesen` | lesen | lesen | `GET /api/v1/untertitel/darstellung` | Untertitel-Darstellung lesen |
| `untertitel_darstellung_setzen` | interaktion | steuern | `PATCH /api/v1/untertitel/darstellung` | Untertitel-Darstellung setzen |
| `wiedergabe_versatz_lesen` | lesen | lesen | `GET /api/v1/wiedergabe/versatz` | Versatz lesen |
| `wiedergabe_versatz_setzen` | interaktion | steuern | `PATCH /api/v1/wiedergabe/versatz` | Versatz setzen |
| `ansicht_bild` | lesen | lesen | `GET /api/v1/ansicht/bild` | Bild der Ansicht |
| `link_oeffnen` | interaktion | steuern | `POST /api/v1/link` | Deep Link oeffnen |
| `suche` | lesen | lesen | `GET /api/v1/suche` | Suchen |
| `server_liste` | lesen | lesen | `GET /api/v1/server` | Server auflisten |
| `server_verbinden` | interaktion | verwalten | `POST /api/v1/server` | Mit Server verbinden |
| `server_koppeln` | interaktion | verwalten | `POST /api/v1/server/kopplung` | Mit Server koppeln |
| `server_umschalten` | interaktion | verwalten | `POST /api/v1/server/umschalten` | Auf anderen gekoppelten Server umschalten |
| `server_entfernen` | lesen | verwalten | `GET /api/v1/server/entfernen` | Entfernen eines Servers ansehen (Vorschau) |
| `server_trennen` | destruktiv | verwalten | `DELETE /api/v1/server` | Server vergessen |
| `geraet_info` | lesen | lesen | `GET /api/v1/geraet` | Geraet und App |
| `einstellungen_lesen` | lesen | lesen | `GET /api/v1/einstellungen` | Einstellungen lesen |
| `einstellungen_setzen` | interaktion | verwalten | `PATCH /api/v1/einstellungen` | Einstellung setzen |
| `zuletzt_leeren` | destruktiv | verwalten | `DELETE /api/v1/zuletzt` | Verlauf leeren |
| `protokoll_lesen` | lesen | lesen | `GET /api/v1/protokoll` | Protokoll lesen |
| `zugaenge_auflisten` | lesen | verwalten | `GET /api/v1/zugaenge` | Zugaenge auflisten |
| `zugang_rolle_setzen` | interaktion | verwalten | `PATCH /api/v1/zugaenge/{id}` | Rolle eines Zugangs setzen |
| `zugang_widerrufen` | destruktiv | verwalten | `DELETE /api/v1/zugaenge/{id}` | Zugang widerrufen |
| `token_erneuern` | interaktion | lesen | `POST /api/v1/tokens/erneuern` | Eigenes Token erneuern |
| `kopplung_lesen` | lesen | verwalten | `GET /api/v1/kopplung` | Offene Kopplung lesen |
| `kopplung_abbrechen` | interaktion | verwalten | `DELETE /api/v1/kopplung` | Offene Kopplung abbrechen |

## zustand_lesen

Was gerade laeuft: Status (leer, laedt, spielt, pausiert, beendet, fehler), Position und Dauer in Sekunden, gewaehlte Tonspur. Form wie Wiedergabezustand im Mediathek-Protokoll; der Text nennt zusaetzlich den eigenen Tonweg, wenn Dolby Digital selbst dekodiert wird (app.ton_pcm, -ton-pcm; Einzelheiten unter ton_pcm in diagnose_lesen).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/zustand`
- Ausgabe: `audio_spur`, `datei_id`, `dauer`, `lautstaerke`, `meldung`, `position`, `status`, `titel_id`, `untertitel_spur`, `zeit`

## wiedergabe_starten

Startet genau eine Quelle: adresse (Datei, http(s)-URL, .mpls oder Blu-ray-Ordner, per HTTP mit / am Ende), titel_id (Titel vom verbundenen Server, siehe suche) oder playlist (mehrere Adressen nacheinander). Kehrt zurueck, wenn die Quelle offen ist. Ist der Server mit titel_id (noch) nicht erreichbar, etwa kurz nach dem Start der App, wartet es bis 20 s und antwortet sonst 503 server_nicht_verbunden mit Retry-After.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/wiedergabe`
- Eingabe:
  - `adresse`: string – Datei-Pfad, file://, http(s)://, .mpls oder Blu-ray-Ordner
  - `audio_sprache`: string – Bevorzugte Tonsprache (de, deu, ger, en-US …), wenn audio_spur fehlt
  - `audio_spur`: integer – Tonspur (Nummer aus spuren_auflisten)
  - `autoplay`: boolean – Sofort abspielen (Standard true), sonst pausiert offen
  - `datei_id`: string – Bestimmte Fassung des Titels, sonst handelt die App aus
  - `playlist`: array – Adressen, nacheinander abgespielt
  - `position`: number – Startposition in Sekunden, Standard 0
  - `titel_id`: string – Titel-ID vom Server (aus suche)
- Ausgabe: `audio_spur`, `datei_id`, `dauer`, `lautstaerke`, `meldung`, `position`, `status`, `titel_id`, `untertitel_spur`, `zeit`

## wiedergabe_steuern

Ein Steuerbefehl wie am Server (POST /geraete/{id}/befehle): pause, weiter (abspielen), stopp (schliessen), springen (position), relativ (sekunden, spulen), kapitel (Nummer), audio_spur (spur), untertitel (spur, ohne = aus), lautstaerke (wert 0..1). Liefert Quittung und neuen Zustand.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/befehle`
- Eingabe:
  - `befehl` (Pflicht): string (pause, weiter, stopp, springen, relativ, kapitel, audio_spur, untertitel, lautstaerke) – pause, weiter, stopp, springen (position), relativ (sekunden), kapitel (kapitel), audio_spur (spur), untertitel (spur, ohne = aus), lautstaerke (wert)
  - `kapitel`: integer – Bei kapitel: Nummer (1-basiert, siehe kapitel_auflisten)
  - `position`: number – Bei springen: Ziel in Sekunden
  - `sekunden`: number – Bei relativ: vor (+) oder zurueck (-)
  - `spur`: ["integer","null"] – Bei audio_spur/untertitel: Spurnummer aus spuren_auflisten; bei untertitel ohne spur (oder null) aus
  - `wert`: number – Bei lautstaerke: 0 bis 1
- Ausgabe: `quittung`, `zustand`

## wiedergabe_geschwindigkeit

Wiedergaberate von 0,75 bis 2 (1 = normal), die Tonhoehe bleibt (Time-Stretching des Ton-Renderers). Gilt bis zur naechsten Aenderung, auch nach Pause und Spulen; die Oberflaeche bietet 0,75, 1, 1,25, 1,5, 1,75 und 2.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/geschwindigkeit`
- Eingabe:
  - `rate` (Pflicht): number – 0,75 bis 2
- Ausgabe: `rate`, `zustand`

## tonspur_waehlen

Waehlt eine Tonspur nach Nummer (spuren_auflisten) oder Sprache (de, deu, ger, en-US …; die erste abspielbare, Standardspur zuerst). Abspielbar sind AC-3, E-AC-3, AAC, LPCM, DTS (Kern) und TrueHD mit AC-3-Kern; andere Spuren: Fehler nicht_unterstuetzt.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/tonspur`
- Eingabe:
  - `sprache`: string – Sprachcode
  - `spur`: integer – Nummer aus spuren_auflisten
- Ausgabe: `spur`, `zustand`

## winkel_waehlen

Winkel der laufenden Wiedergabe (Blu-ray mit Winkeln im PlayItem, DVD mit Winkelblock): ohne winkel nur lesen, mit winkel (ab 1) wechseln, die Wiedergabe laeuft an derselben Stelle weiter (Spuren und Kapitel bleiben). Die Wiedergabe beginnt immer mit Winkel 1. Ohne Wiedergabe 409 nichts_offen, bei einem Winkel 409 keine_winkel, ausserhalb 400 ungueltige_anfrage. Liefert winkel, winkel_anzahl und fehler (letzter Wechsel).

- Stufe `interaktion`, Rolle `steuern`, REST `PUT /api/v1/winkel`
- Eingabe:
  - `winkel`: integer – Winkel ab 1; weglassen: nur lesen
- Ausgabe: `fehler`, `winkel`, `winkel_anzahl`

## taste_druecken

Eine Taste der Wiedergabe wie an der Tastatur des Mac oder iPad (Menue Wiedergabe): leertaste (Pause/Abspielen), links/rechts (Spulschritt app.spulschritt), hoch/runter (Lautstaerke in Zehnteln), f (Vollbild, nur Mac), escape (Liste zu, Vollbild verlassen, dann Wiedergabe beenden), s (naechste Untertitelspur oder aus), a (naechste Tonspur), i (Diagnose-HUD fuer diesen Start). Nur in der Wiedergabe (409 nichts_offen); am Mac f und escape auch ohne (Vollbild des Fensters; escape ohne Vollbild 409). tvOS (seit Build 12): leertaste, links, rechts, i wie oben; escape wie die Menue-Taste (Karte, Liste, Wiedergabe beenden, sonst ein Schritt zurueck, auch ohne Wiedergabe); hoch, runter, f, s, a 409 nicht_unterstuetzt. Liefert taste, wirkung und den Stand danach (lautstaerke, ton, untertitel, vollbild, hud).

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/taste`
- Eingabe:
  - `taste` (Pflicht): string (leertaste, links, rechts, hoch, runter, f, escape, s, a, i) – Taste
- Ausgabe: `taste`, `wirkung`

## untertitel_waehlen

Waehlt Untertitel nach Nummer oder Sprache, oder schaltet sie aus (ohne spur und sprache, oder aus: true). Text-Untertitel (SRT, ASS als Text) werden angezeigt; Bild-Untertitel (PGS) nur, wenn spuren_auflisten sie als abspielbar fuehrt, sonst Fehler nicht_unterstuetzt. Untertiteldateien neben dem Film (quelle datei, Spur ab 10001) holt die App bei der Wahl vom Server. Nach Sprache: Standardspur zuerst, dann nicht erzwungene, Spuren der Datei vor Untertiteldateien.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/untertitel`
- Eingabe:
  - `aus`: boolean – Untertitel aus
  - `sprache`: string – Sprachcode
  - `spur`: integer – Nummer aus spuren_auflisten
- Ausgabe: `spur`, `zustand`

## glaettung_lesen

Bewegungsglaettung (Zwischenbilder auf 50/59,94 fps): Wunsch (Standard automatisch), fuer die laufende Wiedergabe gewaehlter Modus mit Grund, tatsaechlich aktiver Modus, Ruhe nach einem Rueckfall, die auf diesem Geraet verfuegbaren Modi und die Glaettungsprobe (ms je Bildpaar je Modus und 1080p/2160p).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/glaettung`
- Ausgabe: `aktiv`, `automatisch`, `gewaehlt`, `grund`, `modus`, `probe`, `probe_geraet`, `probe_laeuft`, `probe_system`, `problem`, `ruht`, `schonung`, `strom`, `verfuegbar`

## glaettung_setzen

Expertenwahl (in der App unter Diagnose): automatisch (Standard; die App waehlt je Wiedergabe nach Geraet, Glaettungsprobe und Quelle), aus, niedrigeLatenz (VideoToolbox-Zwischenbilder mit wenig Verzoegerung) oder hoheQualitaet (Bildratenwandlung, nicht auf tvOS). Ein Wechsel waehrend der Wiedergabe setzt an der aktuellen Stelle neu auf, wenn sich der Modus aendert. Nicht verfuegbare Modi: Fehler nicht_unterstuetzt (siehe glaettung_lesen.verfuegbar).

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/glaettung`
- Eingabe:
  - `modus` (Pflicht): string (automatisch, aus, niedrigeLatenz, hoheQualitaet)
- Ausgabe: `aktiv`, `automatisch`, `gewaehlt`, `grund`, `modus`, `probe`, `probe_geraet`, `probe_laeuft`, `probe_system`, `problem`, `ruht`, `schonung`, `strom`, `verfuegbar`

## glaettung_umschalten

Nur Testbetrieb (Debug, Release-Test), fuer die Sichtpruefung: schaltet waehrend der Wiedergabe die Zwischenbilder aus bzw. wieder an, ohne Neustart und ohne die Anzeige umzuschalten (Quellbilder zu ihrer Zeit, wie die Ruhe), und blendet Zustand und Zahlen 3 s ueber dem Bild ein. Dasselbe wie Taste G (Mac, iPad mit Tastatur), Dreifachtipp (iPad, iPhone) und Play/Pause 2 s halten (Apple TV). Gilt fuer die laufende Datei, auch ueber Spulen; das naechste Oeffnen beginnt mit Zwischenbildern. Antwort: aus, modus, arbeitsgroesse, prozessor_ms (gleitend) und prozessor_ms_mittel, ausgabe_bilder_s, quelle_bilder_s, ruht, problem, umschaltungen, einblendung. Ohne Wiedergabe nichts_offen, ohne laufende Glaettung nicht_moeglich, im Release nur_testbetrieb.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/glaettung/umschalten`
- Ausgabe: `arbeitsgroesse`, `aus`, `ausgabe_bilder_s`, `einblendung`, `modus`, `problem`, `prozessor_ms`, `prozessor_ms_mittel`, `quelle_bilder_s`, `ruht`, `umschaltungen`

## spuren_auflisten

Video-, Ton- und Untertitelspuren der offenen Quelle mit Nummer, Codec, Sprache, ob abspielbar und ob gewaehlt.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/spuren`
- Ausgabe: `spuren`

## kapitel_auflisten

Kapitel der offenen Quelle (Nummer 1-basiert, Start und Ende in Sekunden). Springen mit wiedergabe_steuern befehl kapitel.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/kapitel`
- Ausgabe: `kapitel`

## warteschlange_lesen

Adressen, die nach der laufenden Quelle noch kommen (aus wiedergabe_starten mit playlist).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/warteschlange`
- Ausgabe: `eintraege`

## diagnose_lesen

Zahlen der Wiedergabe-Engine: Zustand, Zeit, Rate, eingereihte und verworfene Bilder/Rahmen, Renderer-Status, angezeigtes Pixelformat, Farbangaben, Lesezugriffe. Unter anzeige der aktive Anzeigemodus: Aufloesung, gemessene Bildrate des Ausgangs (gemessen_hz), HDR aktiv (EDR-Spielraum), die gesetzten Anzeigekriterien (Bildrate, Dynamik), auf tvOS Umschaltung laeuft, Anpassen erlaubt und Zahl der Umschaltungen. Unter oberflaeche die Fluessigkeit beim Rollen der Mediathek (CADisplayLink): verpasste Takte je Sekunde, laengster Ruckler in ms, Ruckelzeit in ms/s, gesamt seit dem Start und fuer den letzten Rollvorgang. Unter ton_pcm der eigene Tonweg fuer Dolby Digital: aktiv (gilt fuer das naechste Oeffnen), quelle (einstellung, startargument, umgebung, aus), einstellung, startargument, umgebung; audioFormat nennt, was gerade laeuft. Unter kadenz die Zahlen zum Ruckeln: anzeige_hz, inhalt_bilder_s, ausgabe_bilder_s (50 nach dem Deinterlacing, Zielrate der Glaettung), ziel_hz, anzeige_folgt_ausgabe (Bildrate anpassen stimmt mit der aktuellen Ausgaberate ab, auch nachdem die Glaettung waehrend der Wiedergabe umgeschaltet wurde), verworfen_bilder_s, streuung_ms, muster (Takte je Bild), zeilensprung und Verfahren; die Kadenz misst das HUD (diagnose_anzeige_setzen an), sonst messung aus. Unter bildrate_anpassen Einstellung, Ziel, Grund und ob die Anzeige ein Vielfaches ist (passt); unter glaettung_zahlen (solange die Glaettung gewuenscht ist; nach dem Abschalten die letzten Zahlen mit wandler_aktiv false), wiedergabestart (je Oeffnen und Spulen: bereit_ms, aufsetzen[] mit wandler_ms, einrichten_ms und wandler_parallel (der Wandler wurde neben dem Vorrat eingerichtet), spulen_ms, vorrat_ms, erstes_bild_ms, spielen_ms, gezeigt_ms und mit Glaettung zwischenbild_gezeigt_ms und anlauf; der letzte auch als glaettung_zahlen.start; vorgewaermt: Prozessor-Konfigurationen, die die Detailseite fuer die Fassungen vorgewaermt hat, mit Dauer) die Schnitterkennung: schnitte_erkannt, helligkeitsspruenge, nachlauf, interpoliert, wiederholt (Ausgabebilder, die an einem Schnitt das alte Bild zeigen statt eines Mischbildes), letzter_schnitt_s, signatur_us und signatur_us_max (Rechenzeit je Bild), Latenzgrenze (uebersprungene_paare und _bilder, aufhol_phasen, prozessor_ms_mittel/_max/_schaetzung, latenz_ms_mittel, vorsprung_ms_letzter/_min), verlauf (je 10 s: paare, interpoliert, uebersprungen, prozessor_ms, latenz_ms, signatur_us, vorsprung_ms_min, Warteschlangen, speicher_mb), dazu sicherheitsnetz: modus (abschalten oder melden), urteil (anlauf, beobachtet, wuerde_abschalten, abgeschaltet), meldungen, renderer_verworfen und renderer_zaehler (das Mass: vom Renderer verworfene Bilder), anlauf_grund, zu_spaet_im_anlauf (nicht gewertet), fenster_zu_spaet und fenster_ausgegeben, Pipeline-Latenz beim Einreihen (pipeline_spaet_eingereiht, pipeline_spaet_ueber_ein_bild, pipeline_verspaetung_ms_mittel/_max, pipeline_vorsprung_ms_mittel/_min), hoechster_anteil, Grenzen und grund; unter zeilensprung die Zahlen des Deinterlacings. Unter speicher.bereiche der Speicher des Prozesses je Bereich, auch ohne Glaettung: footprint_mb, intern_mb, komprimiert_mb, grafik_mb, medien_mb, neural_mb, purgeable_mb (nicht fluechtig: zaehlt im footprint, liegt aber teils schon in intern_mb oder grafik_mb, nicht addieren), purgeable_fluechtig_mb (zaehlt nicht) und regionen nach Tag (malloc, iosurface, ioaccelerator, coremedia, ...) mit mb (schmutzig) und resident_mb; mit Glaettung dasselbe unter glaettung_zahlen.speicher, dort mit halter, pools (lebende Flaechen, frei, neu) und pools_geleert. tonProblem nennt, warum die Wiedergabe ohne Ton laeuft (antwortet_nicht: Ausgabegeraet ohne IO-Zyklus auch nach der Neuwahl; steht_wiederholt: Takt stand dreimal), tonGeraetPruefungen die letzten Pruefungen des Ausgabegeraets (Anlass: Befund, Geraet, Samples im Fenster, Dauer). tonAus nennt, dass die Wiedergabe ohne Ton laeuft (Text des Grundes, im Testbetrieb "Ton aus (Testbetrieb)"); ton_aus den Testbetrieb ohne Ton (nur Debug und Release-Test, -ton aus oder app.ton_aus): testbetrieb, quelle (startargument, einstellung, umgebung fuer ENGINE_TON_AUS=1, aus), text. Unter hoertest (Lauf AM) der Tonweg (dts_kern, dolby_system, dolby_selbst, system), Unterlaeufe, spaet, geleert, verworfen, Spruenge, Eingriffe der letzten 60 s je Art, ruhig_s seit Start oder Sprung, pruefung je Punkt (null: noch keine Minute ruhig) und zahlen_gut. Fuer Fehlersuche ohne Bildschirm.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/diagnose`
- Ausgabe: `anzeige`, `duration`, `state`, `time`

## ansicht_lesen

Welcher Bildschirm zu sehen ist, was eingeblendet ist und welche Elemente es gibt (mit IDs fuer ansicht_navigieren). Zahlen statt Bild.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/ansicht`
- Ausgabe: `auswahl`, `bildschirm`, `breite`, `eingeblendet`, `elemente`, `fenster_breite`, `fenster_hoehe`, `fokus`, `fokus_rahmen`, `hinweis`, `hoehe`, `mehr`, `pfad`, `suche`, `titel`

## fokus_bewegen

Bewegt den Fokus um ein Element nach links, rechts, hoch oder runter: der Ersatz fuer die Pfeile der Fernbedienung (seit Build 12). tvOS: der Nachbar des fokussierten Elements unter den fokussierbaren Elementen der Fokus-Engine, dann ein Fokuswunsch; Mac und iPad: der Nachbar ueber die Rahmen der Elemente (ansicht_lesen rahmen), sonst nach der Reihenfolge der Elemente. Die Antwort sagt ehrlich, ob der Fokus ankam: richtung, vorher, fokus, bewegt, weg (fokus_engine, fokuswunsch, rahmen, reihenfolge), fokus_rahmen und hinweis. Echte Tasten der Fernbedienung sind das nicht (die gibt es nur von aussen).

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/ansicht/fokus`
- Eingabe:
  - `richtung` (Pflicht): string (links, rechts, hoch, runter) – Richtung
- Ausgabe: `bewegt`, `fokus`, `fokus_rahmen`, `hinweis`, `richtung`, `vorher`, `weg`

## ansicht_navigieren

Fuehrt die Oberflaeche wie ein Mensch. In dieser Reihenfolge: bildschirm (auswahl, server = Serverwahl und Verbinden, mediathek, wiedergabe, einstellungen, steuerung, auftraege, nicht_abspielbar, server_stand = Einstellungen > Server-Stand mit Quellen und Links (quelle_links:<id> klappt sie auf), server_wahl = gekoppelte Server mit Ampel, Wechseln und Entfernen, zurueck = einen Schritt zurueck), titel_id (Titel des Servers oeffnen), adresse (Adressfeld), suche (Mediathek), einblenden/ausblenden (bedienung, spuren), nachladen (naechste Seite), auswahl (Element hervorheben), fokus (tvOS: Fokus setzen), aktivieren (wie ein Klick). IDs aus ansicht_lesen. Liefert die neue Ansicht.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/ansicht`
- Eingabe:
  - `adresse`: string – Text fuer das Adressfeld der Auswahl
  - `aktivieren`: string – Element-ID aus ansicht_lesen
  - `ausblenden`: array
  - `auswahl`: string – Element-ID hervorheben, ohne sie zu aktivieren
  - `bildschirm`: string (auswahl, server, mediathek, wiedergabe, einstellungen, steuerung, auftraege, nicht_abspielbar, server_stand, server_wahl, zurueck)
  - `einblenden`: array
  - `fokus`: string – Element-ID fokussieren (tvOS: Fokus-Engine)
  - `nachladen`: boolean – Naechste Seite der Mediathek laden
  - `rollen`: number – Mediathek-Raster gleichmaessig rollen (Messung; Mac, iPhone, iPad): Punkte je Sekunde, negativ nach oben, 0 haelt an. Kehrt sofort zurueck; Ende in diagnose_lesen mediathek_last.rollen
  - `rollen_sekunden`: number – Wie lange gerollt wird (Standard 10, hoechstens 120)
  - `suche`: string – Suchtext der Mediathek, leer = alle
  - `titel_id`: string – Titel des Servers oeffnen (aus ansicht_lesen, suche oder Mediathek)
- Ausgabe: `auswahl`, `bildschirm`, `breite`, `eingeblendet`, `elemente`, `fenster_breite`, `fenster_hoehe`, `fokus`, `fokus_rahmen`, `hinweis`, `hoehe`, `mehr`, `pfad`, `suche`, `titel`

## altersfreigabe_lesen

Jugendschutz der App: stufe (hoechste FSK 0, 6, 12, 16, 18; null = aus), ohne_fsk_zeigen (Titel ohne bekannte FSK zeigen), pin_gesetzt, metadaten (Server kennt FSK), mit_fsk und frei (Titel des Servers mit FSK bzw. bis zur Grenze), ausgeblendet (Eintraege der Mediathek), entsperrt (mit PIN freigegebene Titel dieses Starts), pin_gesperrt_s nach Fehlversuchen. Titel ueber der Grenze sind in allen Listen und der Top Shelf ausgeblendet und direkt geoeffnet gesperrt.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/altersfreigabe`
- Ausgabe: `ausgeblendet`, `entsperrt`, `frei`, `meldung`, `metadaten`, `mit_fsk`, `ohne_fsk_zeigen`, `pin_gesetzt`, `pin_gesperrt_s`, `stufe`

## altersfreigabe_setzen

Aendert den Jugendschutz, immer mit pin (sobald eine gesetzt ist): stufe (0, 6, 12, 16, 18), aus (true schaltet ab und loescht die PIN), ohne_fsk_zeigen, neue_pin (4 bis 8 Ziffern; fuer die erste Grenze noetig). Mit titel_id statt dessen: diesen gesperrten Titel fuer diesen Start freigeben. Falsche PIN 403 pin_falsch, nach 5 Fehlversuchen 429 pin_gesperrt (60 s, dann doppelt), ohne PIN 400 pin_noetig. Die Werte lassen sich nicht mit einstellungen_setzen aendern.

- Stufe `interaktion`, Rolle `verwalten`, REST `PUT /api/v1/altersfreigabe`
- Eingabe:
  - `aus`: boolean – Altersfreigabe abschalten (loescht die PIN)
  - `neue_pin`: string – Neue PIN, 4 bis 8 Ziffern
  - `ohne_fsk_zeigen`: boolean – Titel ohne bekannte FSK zeigen
  - `pin`: string – PIN der Altersfreigabe
  - `stufe`: integer – Hoechste FSK-Stufe: 0, 6, 12, 16 oder 18
  - `titel_id`: string – Gesperrten Titel fuer diesen Start freigeben
- Ausgabe: `entsperrt`, `ohne_fsk_zeigen`, `pin_gesetzt`, `stufe`

## profil_lesen

Profile am Server (GET /profile, aktives aus GET /ich): stand (da, nicht_unterstuetzt = Server ohne Profile, unbekannt, fehler), profile[] mit profil_id, name, farbe, symbol, fsk (Altersfreigabe des Profils, hat Vorrang vor der des Geraets), pin (Wechsel braucht die PIN), standard, aktiv; dazu aktiv (Profil dieses Geraets), karte (Profilwahl "Wer schaut?" offen), gewaehlt (in diesem Start gewaehlt), wechsel (Zahl der Wechsel). Laedt neu.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/profil`
- Ausgabe: `aktiv`, `gewaehlt`, `karte`, `profile`, `stand`

## profil_waehlen

Waehlt das Profil dieses Geraets (PATCH /ich mit profil_id): danach kommen Weiterschauen, Merkliste und Versatz vom Server fuer dieses Profil, die Altersfreigabe des Profils gilt. Profil mit PIN braucht pin (der Server prueft: 403 pin_falsch, nach 5 Fehlversuchen 429 pin_gesperrt). Ohne profil_id mit karte true: die Karte "Wer schaut?" zeigen. Server ohne Profile 409 keine_profile, unbekanntes Profil 404. Liefert den Stand wie profil_lesen.

- Stufe `interaktion`, Rolle `steuern`, REST `PUT /api/v1/profil`
- Eingabe:
  - `karte`: boolean – Karte "Wer schaut?" zeigen statt zu waehlen
  - `pin`: string – PIN des Profils, wenn es eine hat
  - `profil_id`: string – Profil, etwa pro-2
- Ausgabe: `aktiv`, `profile`, `stand`

## nicht_verfuegbar_lesen

Titel, die der Server gerade nicht abspielen kann (GET /titel?verfuegbar=false), wie Einstellungen > Nicht abspielbar: stand (unbekannt, da, fehler), anzahl (gesamt laut Server), filter (false: Server kennt ?verfuegbar= nicht, dann nur die nicht verfuegbaren der ersten Seite), je_grund (Anzahl je verfuegbar_grund der geladenen), eintraege (titel_id, titel, jahr, grund: abbild_fehlt = Abbild verschoben, Fortschritt und Merkliste bleiben; wird_kopiert = Kopie laeuft, spaeter erneut; quelle_nicht_erreichbar = Mount weg; text wie auf dem Bildschirm), weitere (naechste Seite mit ansicht_navigieren aktivieren nicht_abspielbar_mehr), ausgeblendet (Altersfreigabe). Abspielen eines solchen Titels: 409 titel_nicht_verfuegbar mit dem Grund. Laedt neu.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/nicht-verfuegbar`
- Ausgabe: `anzahl`, `ausgeblendet`, `eintraege`, `filter`, `je_grund`, `meldung`, `stand`, `weitere`

## verbindung_lesen

Server weg und wieder da: zustand (verbunden; getrennt = letzte Anfrage scheiterte, die Mediathek zeigt den letzten Stand mit der Leiste "Server nicht erreichbar, versuche es wieder"; pruefe = Probe laeuft), probe (Probenweg: /gesundheit ohne Token, Server ohne den Endpunkt /server; probenweg unbekannt, gesundheit, server; proben_je_weg), letzter_fehler, seit, naechster_versuch und naechster_versuch_in (Sekunden; Abstaende 2, 4, 8, 16, 32, 60 s, dann alle 60 s), versuche (Proben seit der Trennung), abgewiesen (Anfragen, die ohne Netz abgewiesen wurden: keine Schleifen), unterbrechungen, rueckkehr und letzte_dauer der letzten, fortschritt_ausstehend (Staende, die nach der Rueckkehr nachgemeldet werden), wiedergabe (Engine: verbindet, versuche, wiederverbunden, aufgegeben nach 60 s), bewegung (Datei am Server in Bewegung, 503 datei_in_bewegung: wartet, datei, antworten, naechster_versuch_in, frist 300 s, je Ausgang weiter = dieselbe Kennung liefert wieder, weg = 404 danach und zurueck zur Mediathek, aufgegeben; wege je Abruf stream, inhalt, untertitel, kapitel), neustart (Ankuendigung des Servers, Ereignis server.neustart_angekuendigt: zustand keiner, angekuendigt = Hinweis "Server startet in n s neu" ueber Wiedergabe und Mediathek, laeuft = Server startet neu, die Wiedergabe haelt die Stelle und verbindet neu; in_sekunden, um, version, grund, angekuendigt/abgesagt/wieder_da als Zaehler, letzte_dauer, strom = woher die Ereignisse kommen: geraet, eigen, aus), deprecation (Deprecation-Kopf des Servers je Methode und Pfad: alte Namen, anzahl). pruefen true: sofort proben (getrennt: statt nach Plan; verbunden: eine scheiternde Probe meldet die Trennung).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/verbindung`
- Eingabe:
  - `pruefen`: boolean – Sofort proben (GET /gesundheit bzw. GET /server)
- Ausgabe: `abgewiesen`, `fortschritt_ausstehend`, `letzter_fehler`, `naechster_versuch`, `naechster_versuch_in`, `seit`, `unterbrechungen`, `versuche`, `wiedergabe`, `zustand`

## server_lesen

Wie Einstellungen > Server-Stand (GET /server): name, version und software des Servers, protokoll, ampel der Last (ruhig, belastet ab iowait 20 % oder Load je Kern 1, ueberlastet ab iowait 40 %, Load je Kern 2 oder Katalog 3 s; unbekannt ohne last) mit ampel_grund, last (Text) und last_werte (loadavg, kerne, iowait_prozent, katalog_ms, stream_laeuft), app_version, sicherung (stand: da, kein_zugriff ohne Recht verwalten, nicht_unterstuetzt; taeglich HH:MM oder null, letzte = Zeit und Ordner seit dem Start, herkunft, darf_aendern), aktualisierung (wie server_aktualisierung_lesen, ohne neu zu laden), einrichtung (offen/fertig, wenn der Server es meldet), status und gruende aus GET /gesundheit (je Grund code und text wie der Hinweis auf der Seite: platz_knapp, sicherung_platz_knapp, neustart_nach_absturz, umwandler_ohne_werkzeug; fehlt bei aelteren Servern), faehigkeiten: was die Seite von den neueren Operationen anbietet (je: befunde, aktualisierung, quellen_laufzeit, einrichtung, winkel, treffer_grund je true/false; herkunft: liste wenn der Server sie in erweiterungen oder faehigkeiten nennt, referenz_version fuer filmhort-server und Beispielserver ab 0.3.0 ohne Liste, aelter, unbekannt; aus_404: angeboten, aber vom Server mit 404 pfad_unbekannt beantwortet und seitdem ausgeblendet). Laedt neu.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/server/stand`
- Ausgabe: `ampel`, `ampel_grund`, `app_version`, `faehigkeiten`, `last`, `protokoll`, `sicherung`, `stand`, `version`

## server_aktualisierung_lesen

Wie Einstellungen > Server-Stand > Aktualisierung: stand (da, kein_zugriff ohne Recht verwalten, nicht_unterstuetzt bei Servern ohne Selbstaktualisierung laut server_lesen faehigkeiten, dann ohne Anfrage an den Server), verfuegbar_laut_server (aktualisierung_verfuegbar aus GET /server, fuer jeden Zugang), mit verwalten aus GET /aktualisierung: version (laufend), kanal (null = aus), zuletzt_geprueft, zustand (keine, verfuegbar, laeuft, fertig, fehlgeschlagen), verfuegbar (version, datum, hinweis), schritt (laden, pruefen, einspielen, neustart) mit prozent, grund mit grund_text, detail, weg (automatisch, selbst, von_hand), neustart_noetig, hinweis (Befehl fuer den Betreiber), text; darf_einspielen, verfolgt (die Seite liest den Fortgang alle 2 s), neustart_wartet (Server waehrend des Neustarts weg); einrichtung_adresse, wenn der Server einrichtung offen meldet (Web-Einrichtung). jetzt true: vorher POST /aktualisierung/pruefen (Freigabeliste jetzt lesen statt im Nachtfenster). Laedt neu.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/server/aktualisierung`
- Eingabe:
  - `jetzt`: boolean – Freigabeliste jetzt lesen lassen (Recht verwalten)
- Ausgabe: `darf_einspielen`, `stand`, `verfuegbar`, `verfuegbar_laut_server`, `version`, `zustand`

## server_aktualisierung_einspielen

Spielt die angebotene Fassung ein (POST /aktualisierung/einspielen, Recht verwalten des Zugangs der App), wie "Einspielen …" auf der Server-Seite nach der Rueckfrage. version muss die angebotene sein (server_aktualisierung_lesen, verfuegbar.version) und gilt als Bestaetigung; sonst 409 version_passt_nicht, ohne Angebot 409 keine_aktualisierung (auch beim Beispielserver ohne Kanal), ohne verwalten 403 kein_recht. Der Server antwortet sofort (zustand laeuft); den Fortgang zeigt server_aktualisierung_lesen (schritt, prozent, nach dem Neustart fertig mit der neuen version oder fehlgeschlagen mit grund). Beim Weg automatisch startet der Server neu und ist kurz nicht erreichbar.

- Stufe `destruktiv`, Rolle `verwalten`, REST `POST /api/v1/server/aktualisierung/einspielen`
- Eingabe:
  - `trotz_stream`: boolean – Nicht auf das Ende laufender Wiedergaben warten (wie "Trotz laufender Wiedergabe einspielen" nach der Rueckfrage): der Server kuendigt den Neustart allen Zuschauern 30 s vorher an. Ohne: der Server wartet bis zu 10 Minuten (schritt warten, wartet_bis), danach fehlgeschlagen mit grund stream_laeuft bzw. sofort 409 stream_laeuft
  - `version` (Pflicht): string – Angebotene Fassung (Bestaetigung)
- Ausgabe: `darf_einspielen`, `stand`, `zustand`

## aktualisierung_kanal_lesen

Aktualisierungskanal des gekoppelten Servers aus Sicht der App. In der App ist nichts fest eingebaut: vorgabe und fingerabdruck_fest sind null; fingerabdruck (SPKI SHA-256, Base64) und fingerabdruck_quelle (gesetzt = ueber aktualisierung_kanal_setzen auf diesem Geraet; fehlt). Mit gekoppeltem Server und Recht verwalten: stand (da, kein_zugriff, nicht_unterstuetzt, kein_server), server_kanal (Kanal des Servers, null = aus), kanal_ist_vorgabe (der Kanal ist eine https-Adresse), server_kanal_projekt (GitLab-Projekt im Kanal, nur ein Hinweis), kanal_vertrauen (art, quelle, fingerabdruck des Servers), zertifikat (was der Kanal vorzeigt: fingerabdruck, selbst_signiert, system_vertraut, vertraut, gueltig_bis; GET /aktualisierung/kanal/zertifikat) und passt (zeigt er den Fingerabdruck der App; null ohne Fingerabdruck), sonst zertifikat_fehler.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/aktualisierung/kanal`
- Ausgabe: `fingerabdruck`, `fingerabdruck_quelle`, `stand`, `vorgabe`

## aktualisierung_kanal_setzen

Fingerabdruck fuer den Kanal des Servers (SPKI SHA-256, Base64, 44 Zeichen) auf diesem Geraet setzen (fingerabdruck) oder entfernen (zuruecksetzen); ungueltig: 400. server_bestaetigen true legt ihn beim gekoppelten Server als Vertrauen fuer dessen Kanal ab (PUT /aktualisierung/kanal/vertrauen, Recht verwalten): nur fuer einen https-Kanal (sonst 409 kanal_nicht_vorgabe) und wenn dessen Zertifikat genau diesen Schluessel vorzeigt (sonst 409 kanal_fingerabdruck_passt_nicht vom Server); ohne Fingerabdruck 409 fingerabdruck_fehlt, ohne Kanal 409 keine_aktualisierung. Antwort wie aktualisierung_kanal_lesen.

- Stufe `interaktion`, Rolle `steuern`, REST `PATCH /api/v1/aktualisierung/kanal`
- Eingabe:
  - `fingerabdruck`: string – SPKI SHA-256, Base64
  - `server_bestaetigen`: boolean – Beim Server als Kanalvertrauen ablegen (Recht verwalten)
  - `zuruecksetzen`: boolean – Gesetzten Fingerabdruck entfernen
- Ausgabe: `fingerabdruck_quelle`, `stand`, `vorgabe`

## sicherung_einstellen

Taegliche Sicherung des Servers (PATCH /einstellungen sicherung_taeglich, Recht verwalten des Zugangs der App): uhrzeit "HH:MM" (Ortszeit des Servers, etwa 03:30) schaltet sie ein, aus true schaltet sie aus. Ungueltige Uhrzeit: 400 mit der Meldung uhrzeit_format des Servers; ohne verwalten 403. Liefert die Sicherung wie server_lesen.

- Stufe `interaktion`, Rolle `steuern`, REST `PATCH /api/v1/server/sicherung`
- Eingabe:
  - `aus`: boolean – Taegliche Sicherung ausschalten
  - `uhrzeit`: string – HH:MM, Ortszeit des Servers
- Ausgabe: `darf_aendern`, `letzte`, `stand`, `taeglich`, `wiederhergestellt`

## quellen_lesen

Wie Einstellungen > Server-Stand > Quellen (GET /quellen, je Quelle GET /quellen/{id}): stand, darf_aufraeumen (Recht pflegen), eintraege (id, name, art, erreichbar, dateien, zuletzt_gescannt, wurzel nur mit pflegen/verwalten, links = symbolische Links der Quelle mit pfad, ziel nur mit pflegen/verwalten, art ordner/datei, verfolgt, grund ausserhalb/gesperrt/fremder_eigentuemer/schleife/ziel_fehlt, text; dazu links_text, links_nicht_verfolgt, links_offen, nur wenn der Server Links nennt; nicht_lesbar und nicht_lesbar_text = Dateien, die der Server nicht lesen darf (Rechte), nur wenn es welche gibt; ansicht_navigieren aktivieren quelle_links:<id> klappt sie auf dem Bildschirm auf und zu; verwaiste_sidecars = Anzahl, verwaist = Pfad und Titel mit im_katalog und haengt). vorschau true: fuer jede Quelle mit verwaisten Sidecars das Aufraeumen als Vorschau (POST /quellen/{id}/aufraeumen?probe=1, aendert nichts): aufraeumen (verschoben, titel_entfernt, bleibt, text). Ausfuehren geht nur auf dem Bildschirm nach Bestaetigung. Je Quelle ausserdem scan (auftrag_id, status wartet/laeuft/fertig/fehler, meldung_code, text), wenn auf dem Bildschirm "Jetzt einlesen" lief (Recht pflegen, darf_einlesen; 409 scan_laeuft uebernimmt den laufenden; ueber die Steuerung nur Vorschau: aktivieren quelle_scannen:<id> gibt 409 bestaetigung_noetig), und dateien_liste (filter, eintraege mit pfad, groesse, medienart, datei_ids, sidecar, verfuegbar_grund, text, warnung; mehr), wenn die Dateien der Quelle offen sind (Recht verwalten, darf_dateien; ansicht_navigieren aktivieren quelle_inhalt:<id>, quelle_filter:<id> wechselt alle/ohne_sidecar/verwaist/video/abbild, quelle_mehr:<id>). Laedt neu.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/server/quellen`
- Eingabe:
  - `vorschau`: boolean – Aufraeumen als Vorschau je Quelle mit verwaisten Sidecars
- Ausgabe: `darf_aufraeumen`, `eintraege`, `stand`

## quelle_befunde_lesen

Wie Einstellungen > Server-Stand > Quellen > Befunde anzeigen (GET /quellen/{id}/befunde, Recht verwalten; Server ab 51709bd): was zu den verwaisten Sidecars der Quelle passt. Zaehler abbild_fehlt (Datei fehlt, Titel im Katalog), sidecar_verwaist (kein Titel), titel_im_katalog, mit_kandidat, vorschlaege (Anzahl je verschieben, neu_rechnen, behalten, sidecar_verwaisen), text; je Befund pfad, grund, art, groesse, fehlt_seit, titel (id, titel, jahr, im_katalog), kandidat (quelle_id, pfad, groesse, passt name_und_groesse/name/groesse, datei_ids), kandidaten, vorschlag, vorschlag_code, vorschlag_werte und text/vorschlag_anzeige in der Sprache der App. Nur lesen: ausfuehren laesst sich nichts; Sidecars ohne Titel raeumt Aufraeumen auf dem Bildschirm auf (Vorschau: quellen_lesen vorschau). Ohne Recht verwalten 403; kann der Server keine Befunde (server_lesen faehigkeiten.je.befunde false) 409 nicht_unterstuetzt, ohne den Server zu fragen. Laedt neu.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/server/quellen/befunde`
- Eingabe:
  - `quelle` (Pflicht): string – Kennung der Quelle (quellen_lesen eintraege[].id)
- Ausgabe: `abbild_fehlt`, `befunde`, `mit_kandidat`, `quelle_id`, `sidecar_verwaist`, `titel_im_katalog`, `vorschlaege`

## merkliste_lesen

Merkliste des Geraete-Kontos am Server (GET /listen/merkliste), juengste zuerst: verfuegbar (false: Server ohne Merkliste, dann gibt es kein Herz und keine Reihe), eintraege (titel_id, titel, jahr; ohne die von der Altersfreigabe ausgeblendeten), ausgeblendet. Laedt neu.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/merkliste`
- Ausgabe: `ausgeblendet`, `eintraege`, `meldung`, `stand`, `verfuegbar`

## merkliste_setzen

Merkt einen Titel (gemerkt true, PUT /listen/merkliste/{titel_id}) oder nimmt ihn von der Merkliste (false, DELETE), wie das Herz auf der Detailseite. Server ohne Merkliste 409 keine_merkliste, unbekannter Titel 404. Liefert die Merkliste danach.

- Stufe `interaktion`, Rolle `steuern`, REST `PUT /api/v1/merkliste`
- Eingabe:
  - `gemerkt` (Pflicht): boolean – true merken, false vergessen
  - `titel_id` (Pflicht): string – Titel des Servers
- Ausgabe: `eintraege`, `verfuegbar`

## zuordnung_aendern

Aendert die Zuordnung eines Titels wie das Formular "Zuordnung ändern" der Detailseite (oeffnet den Titel, PUT /titel/{id}/identitaet; das Token der App braucht das Recht pflegen): titel ist der Suchbegriff, jahr (leer: unbekannt), art film oder folge, bei folge serie, staffel und folge. Nicht genannte Felder bleiben wie vorbelegt (Stand des Titels). Die bisherige TMDB- und Wikidata-Kennung faellt weg, Status Vorschlag; neue Kandidaten sucht der Server beim naechsten Abgleich. Danach steht auf der Detailseite "Rückgängig" (ansicht_navigieren aktivieren zuordnung_rueckgaengig). Kandidat waehlen, Bestaetigen und Rueckgaengig gehen ueber ansicht_navigieren (kandidat:<n>, zuordnung_bestaetigen, zuordnung_rueckgaengig). Fehler: 403 kein_zugriff, 400 mit dem Text des Formulars (Titel leer, Jahr ausserhalb 1870 bis 2100, Staffel/Folge keine Zahl) oder des Servers.

- Stufe `interaktion`, Rolle `steuern`, REST `PUT /api/v1/zuordnung`
- Eingabe:
  - `art`: string (film, folge) – film oder folge
  - `folge`: integer – Folge ab 1 (art folge)
  - `jahr`: string – Jahr, leer: unbekannt
  - `serie`: string – Name der Serie (art folge)
  - `staffel`: integer – Staffel (art folge)
  - `titel`: string – Suchbegriff (Titel; bei einer Folge ihr Folgentitel oder der Name der Serie)
  - `titel_id` (Pflicht): string – Titel des Servers
- Ausgabe: `identitaet`, `meldung`, `rueckgaengig`, `status`, `titel_id`

## auftraege_lesen

Auftraege des Servers (GET /auftraege, neueste zuerst), wie die Auftragsliste der App (Einstellungen > Auftraege): stand (da, nicht_unterstuetzt, kein_zugriff, fehler), eintraege[] mit auftrag_id, art (video_umwandeln, ton_umwandeln, glaetten, scan …), art_text, titel_id, titel, datei_id, status (wartet, laeuft, fertig, fehler, abgebrochen), stand (Text wie auf dem Bildschirm), fortschritt (0 bis 1), platz (bei wartet, 1 = als naechstes), restzeit (Sekunden, bei laeuft), meldung (in der Sprache der App), meldung_code (etwa wartet_auf_nachtfenster, ergebnis_unstimmig, platz_knapp, dvd_unlesbar), einzelheiten (bei ergebnis_unstimmig je Befund der Selbstpruefung eine Zeile: Fuge, Spur, Zeit, Art, Wert), wiederholbar (fehler oder abgebrochen: auftrag_wiederholen), eigen (von diesem Geraet angelegt, nur die lassen sich abbrechen), probe (nur_sekunden). Mit titel_id dazu umwandeln: Karte der Detailseite (noetig: DVD ohne MPEG-2 und ohne Fassung umgewandelt, datei_id, auftrag, spielt_danach). Laedt neu.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/auftraege`
- Eingabe:
  - `titel_id`: string – Nur Auftraege dieses Titels, dazu der Stand der Karte "DVD umwandeln"
- Ausgabe: `eintraege`, `stand`, `umwandeln`

## auftrag_anlegen

Legt am Server einen Auftrag an (POST /auftraege, das Token der App braucht das Recht pflegen). art video_umwandeln (Standard) wie der Knopf "Umwandeln lassen" der Karte: die DVD des Titels (Abbild mit MPEG-2) wird einmal nach H.264 gerechnet und kommt als Fassung umgewandelt dazu; die App spielt sie danach auf tvOS und iOS statt des Originals; ohne datei_id das DVD-Original des Titels. art untertitel_erkennen wie der Knopf "Untertitel erkennen" der Detailseite (Server ab ad55d70): datei_id und spur (Bildspur PGS oder VobSub aus technik.untertitel), sprache optional (sonst die der Spur); der Umwandler liest die Bilder mit tesseract, das Ergebnis erscheint als Untertitel ab Spur 10001 mit "erkannt". Ist schon ein gleicher Auftrag offen, liefert der Server ihn (kein zweiter). Nie als Probe (nur_sekunden). Fehler: 403 kein_zugriff (ohne pflegen), 400 vom Server (video_umwandeln_nur_dvd, video_schon, spur_unbekannt, spur_kein_bild, untertitel_erkennen_nur_datei, sprachcode). Liefert den Auftrag wie auftraege_lesen.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/auftraege`
- Eingabe:
  - `art`: string (video_umwandeln, untertitel_erkennen) – video_umwandeln (Standard) oder untertitel_erkennen
  - `datei_id`: string – DVD-Fassung (sonst die des Titels) bzw. Datei mit der Bildspur
  - `sprache`: string – ISO 639-2/B fuer untertitel_erkennen (sonst die der Spur)
  - `spur`: integer – Bildspur fuer untertitel_erkennen
  - `titel_id`: string – Titel des Servers (video_umwandeln)
- Ausgabe: `art`, `auftrag_id`, `spur`, `status`

## auftraege_anlegen

Legt am Server je Titel einen Auftrag video_umwandeln an (POST /auftraege/stapel, Recht pflegen), wie der Knopf "Staffel fuer dieses Geraet umwandeln" der Serienansicht: genau eines von titel_ids (hoechstens 500) und serie_id (alle Folgen, mit staffel nur diese Staffel). Schon offene Auftraege liefert der Server mit (kein zweiter). Liefert neu (wie viele angelegt), text (wie auf dem Bildschirm), eintraege (wie auftraege_lesen) und abgelehnt (titel_id, grund, grund_code, etwa schon_umgewandelt, video_umwandeln_nur_dvd). Fehler: 403 kein_zugriff (ohne pflegen), 400 staffel_ohne_serie, stapel_titel_oder_serie, 404 serie_unbekannt.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/auftraege/stapel`
- Eingabe:
  - `art`: string (video_umwandeln) – Nur video_umwandeln
  - `serie_id`: string – Serie aus GET /serien, etwa ser-1408
  - `staffel`: integer – Nur diese Staffel (mit serie_id)
  - `titel_ids`: array – Titel des Servers
- Ausgabe: `abgelehnt`, `eintraege`, `neu`, `text`

## umzuwandeln_lesen

DVDs, die fuer dieses Geraet noch umgewandelt werden muessen (GET /titel?umwandlung=moeglich: DVD-Fassung mit MPEG-2, keine Umwandlung, kein offener Auftrag), wie der Abschnitt oben in Einstellungen > Auftraege: anzahl (alle, aus gesamt) und titel (erste Seite: titel_id, titel, jahr, serie_id, staffel, folge). Auf dem Mac (spielt MPEG-2) anzahl 0. Laedt neu.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/umzuwandeln`
- Ausgabe: `anzahl`, `titel`

## dvds_einreihen

Alle DVDs fuer dieses Geraet umwandeln (POST /auftraege/einreihen, Recht pflegen), wie der Knopf "Alle DVDs fuer dieses Geraet umwandeln" in Einstellungen > Auftraege. Ohne probe oder mit probe true nur die Vorschau (der Server zaehlt, legt nichts an): moeglich, neu (so viele wuerden angelegt, hoechstens 500 je Aufruf), uebrig, filme, folgen, stunden (Film), rechenstunden und naechte (Schaetzung aus der Geschwindigkeit des Servers und dem Nachtfenster), zeilen (wie auf dem Blatt), uebersprungen (je grund_code: text, anzahl, folgen; etwa uebersprungen_abbild_fehlt), abgelehnt, nachtfenster. Mit probe false legt der Server die Auftraege an (titel mit auftrag_id und platz; sie zaehlen als eigene). Fehler: 403 kein_zugriff (ohne pflegen), 404 nicht_unterstuetzt (Server ohne einreihen).

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/auftraege/einreihen`
- Eingabe:
  - `probe`: boolean – true (Standard): nur Vorschau; false: Auftraege anlegen
- Ausgabe: `abgelehnt`, `moeglich`, `neu`, `probe`, `uebersprungen`, `uebrig`, `zeilen`

## auftraege_uebersicht

Stand der Warteschlange des Umwandlers (GET /auftraege/uebersicht, Recht lesen), wie der Abschnitt "Warteschlange" in Einstellungen > Auftraege: anzahl (je Status, alle Arten), video (nur video_umwandeln), naechster_start, wartet_auf (nachtfenster, gleichzeitig, tagesgrenze), heute_begonnen, je_tag, gleichzeitig, film_sekunden, geschwindigkeit, restzeit (Sekunden Rechenzeit), fertig_etwa, laeuft_seit (Beginn der am laengsten laufenden Umwandlung), naechster_fertig (voraussichtliches Ende der naechsten), belegt, platz_geschaetzt, nachtfenster, zeilen (wie auf dem Bildschirm), text (Meldung des Servers), umwandler (die sich in den letzten 15 Minuten gemeldet haben: name, programm, zuletzt, arten, fehlt mit fehlenden Werkzeugen wie ffmpeg) und hinweis (warum nichts umgewandelt wird, wenn einem Umwandler ein Werkzeug fehlt). Laedt neu.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/umwandler/uebersicht`
- Ausgabe: `anzahl`, `text`, `video`, `zeilen`

## umwandler_einstellungen_lesen

Einstellungen des Umwandlers am Server (GET /einstellungen, der Zugang der App braucht das Recht verwalten), wie der Abschnitt "Umwandler" in Einstellungen > Auftraege: umwandlung_nachtfenster (HH:MM-HH:MM oder null = jederzeit), umwandlung_reihenfolge (weiterschauen, angelegt), umwandlung_gleichzeitig, umwandlung_je_tag (null = ohne Grenze), herkunft je Feld (standard, konfiguration, api), nachtfenster_offen. Ohne verwalten 403 kein_zugriff (die App zeigt dann Fenster und Grenzen aus der Uebersicht, nur lesend).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/umwandler/einstellungen`
- Ausgabe: `herkunft`, `umwandlung_reihenfolge`

## umwandler_einstellungen_setzen

Aendert Einstellungen des Umwandlers am Server (PATCH /einstellungen, Recht verwalten), wie die Schalter in Einstellungen > Auftraege; gilt fuer alle Geraete ab dem naechsten Auftrag. Nur genannte Felder aendern sich; null schaltet aus (kein Nachtfenster, keine Grenze). umwandlung_nachtfenster "HH:MM-HH:MM" (auch ueber Mitternacht), umwandlung_reihenfolge weiterschauen oder angelegt (nicht null), umwandlung_gleichzeitig 1 bis 16, umwandlung_je_tag 1 bis 1000. Liefert die Einstellungen danach wie umwandler_einstellungen_lesen. Fehler: 403 kein_zugriff, 400 vom Server (ungueltiger Wert, etwa nachtfenster_format).

- Stufe `interaktion`, Rolle `steuern`, REST `PATCH /api/v1/umwandler/einstellungen`
- Eingabe:
  - `umwandlung_gleichzeitig`: ["integer","null"]
  - `umwandlung_je_tag`: ["integer","null"]
  - `umwandlung_nachtfenster`: ["string","null"] – HH:MM-HH:MM oder null
  - `umwandlung_reihenfolge`: string (weiterschauen, angelegt) – weiterschauen oder angelegt
- Ausgabe: `herkunft`, `umwandlung_reihenfolge`

## auftrag_abbrechen

Bricht einen wartenden oder laufenden Auftrag ab, den diese App angelegt hat (DELETE /auftraege/{id}, Recht pflegen), wie "Auftrag abbrechen" in der Auftragsliste. Fremde Auftraege 403 nicht_eigen, beendete 409 schon_beendet, unbekannte 404. Liefert die Liste danach.

- Stufe `interaktion`, Rolle `steuern`, REST `DELETE /api/v1/auftraege/{auftrag_id}`
- Eingabe:
  - `auftrag_id` (Pflicht): string – Auftrag aus auftraege_lesen, etwa auf-2
- Ausgabe: `eintraege`, `stand`

## auftrag_wiederholen

Legt einen Auftrag nach fehler oder abgebrochen neu an (POST /auftraege/{id}/wiederholen, Recht pflegen), wie der Knopf "Wiederholen" in der Auftragsliste; auch fremde Auftraege. Den Grund des Fehlers nennen meldung, meldung_code (etwa ergebnis_unstimmig, platz_knapp, dvd_unlesbar) und einzelheiten in auftraege_lesen. Der alte bleibt stehen; ist schon ein gleicher offen, kommt der zurueck. Der neue zaehlt als eigener (abbrechen). Fehler: 409 auftrag_nicht_wiederholbar (wartet, laeuft, fertig), 403 kein_zugriff (ohne pflegen), 404 unbekannt bzw. nicht_unterstuetzt (Server ohne die Route). Liefert neu und die Liste danach.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/auftraege/{auftrag_id}/wiederholen`
- Eingabe:
  - `auftrag_id` (Pflicht): string – Auftrag aus auftraege_lesen mit wiederholbar true, etwa auf-7
- Ausgabe: `eintraege`, `neu`, `stand`

## naechste_folge_lesen

Automatisch weiter zur naechsten Folge: an (Einstellung app.naechste_folge), titel_id (laufender Titel), kandidat (titel_id, name wie S01E02 · Folgentitel) oder grund (film, letzte_der_staffel, letzte_der_serie, ausgeblendet, unbekannt), karte (am Ende der Folge sichtbar: titel_id, name, rest_s bis zum Start), abgebrochen, wartezeit_s.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/wiedergabe/naechste-folge`
- Ausgabe: `abgebrochen`, `an`, `grund`, `kandidat`, `karte`, `titel_id`, `wartezeit_s`

## naechste_folge_steuern

Bedient die Karte "Naechste Folge in 10 s" am Ende einer Folge: aktion jetzt (sofort abspielen) oder abbrechen (bleibt am Ende stehen). Ohne Karte 409 keine_karte. Liefert den Stand wie naechste_folge_lesen.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/wiedergabe/naechste-folge`
- Eingabe:
  - `aktion` (Pflicht): string (jetzt, abbrechen) – jetzt oder abbrechen
- Ausgabe: `an`, `karte`

## anzeige_anpassung_lesen

Ob das Geraet Bildrate und Dynamikbereich an den Film anpasst (tvOS: Einstellungen > Video und Audio > Inhalt anpassen; keine App darf das selbst einschalten) und der Stand der Einrichtungshinweise: hinweise[] mit id (inhalt_anpassen, hdr_ausgabe), zustand (erledigt, offen, unbekannt = nicht erkennbar), fehlt (bildrate, dynamik; nur wenn bei einer Wiedergabe gemessen), nicht_mehr_fragen, spaeter (fuer diesen Start zurueckgestellt), gezeigt (Karte offen). Dazu anpassen_erlaubt (AVDisplayManager.isDisplayCriteriaMatchingEnabled, null ausserhalb tvOS), hdr_moeglich, hdr_aktiv, karte (id der offenen Karte) und erledigt (Haken nach der Rueckkehr aus den Einstellungen).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/anzeige/anpassung`
- Ausgabe: `anpassen_erlaubt`, `erledigt`, `hdr_aktiv`, `hdr_moeglich`, `hinweise`, `karte`

## einrichtungshinweis_bestaetigen

Bedient einen Einrichtungshinweis (Karte wie "Bildrate und HDR anpassen"): aktion zeigen (Karte oeffnen, nur solange offen), spaeter (Karte schliessen, fuer diesen Start nicht mehr), pruefen (Zustand neu lesen, schliesst die Karte mit Haken, wenn es nun passt), nicht_mehr_fragen bzw. wieder_fragen (dauerhaft, wie in den Einstellungen der App). Die Einstellung des Geraets selbst kann keine App aendern. Unbekannte id 404 hinweis_unbekannt. Liefert den Stand wie anzeige_anpassung_lesen.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/einrichtung/hinweis`
- Eingabe:
  - `aktion` (Pflicht): string (zeigen, spaeter, pruefen, nicht_mehr_fragen, wieder_fragen)
  - `id` (Pflicht): string – Hinweis: inhalt_anpassen oder hdr_ausgabe
- Ausgabe: `anpassen_erlaubt`, `hinweise`, `karte`

## mediathek_filter_setzen

Filtert die Mediathek wie die Filterleiste und wechselt zu ihr: art (alle, filme, serien), genre (id aus den Elementen genre:<id> von ansicht_lesen, also die Wikidata-Q-ID aus GET /genres des Servers, oder der Name; "" = alle Genres), jahr_von/jahr_bis (vierstellig, 0 = ohne Grenze), sortierung (name, jahr, hinzugefuegt, laufzeit, mit - davor absteigend; "" = Katalog), suche. Fehlende Felder bleiben. Genre, Jahre und eine andere Sortierung als name fragen den Server (Titel einzeln, Folgen nach Serie zusammengefasst); ohne sie zeigt die Mediathek den Katalog. Liefert die Mediathek danach (Elemente genre:<id> mit Zahl, sortierung, jahre).

- Stufe `interaktion`, Rolle `steuern`, REST `PATCH /api/v1/mediathek/filter`
- Eingabe:
  - `art`: string (alle, filme, serien)
  - `genre`: string – Q-ID oder Name; leer = alle Genres
  - `jahr_bis`: integer – Bis einschliesslich diesem Jahr (0 = ohne)
  - `jahr_von`: integer – Ab diesem Jahr (0 = ohne)
  - `sortierung`: string (, name, -name, jahr, -jahr, hinzugefuegt, -hinzugefuegt, laufzeit, -laufzeit)
  - `suche`: string – Suchtext, leer = alle
- Ausgabe: `auswahl`, `bildschirm`, `breite`, `eingeblendet`, `elemente`, `fenster_breite`, `fenster_hoehe`, `fokus`, `fokus_rahmen`, `hinweis`, `hoehe`, `mehr`, `pfad`, `suche`, `titel`

## bildschirmfoto

PNG des App-Fensters (macOS, iOS, tvOS) in Punkten (breite, hoehe; volle Pixel ueber ansicht_bild mit pixel); bildschirm_pixel nennt den Bildschirm in echten Pixeln mit Skalierung. Per MCP als Bild-Inhalt (dazu png_base64 in structuredContent). Waehrend der Wiedergabe mit dem zuletzt gezeigten Videobild im berechneten Videorechteck (wie ansicht_bild); fuer Zustaende besser ansicht_lesen und diagnose_lesen. REST liefert image/png. Seit Build 12: format jpeg mit qualitaet (kleiner, schneller; mime und REST dann image/jpeg, die Daten stehen weiter in png_base64), dauer_ms und hauptthread_ms; ueber REST mit Rolle lesen hoechstens 10 Bilder in 10 s (sonst 429 bild_zu_haeufig, haeufiger nur mit Rolle steuern).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/bildschirmfoto`
- Eingabe:
  - `format`: string (png, jpeg) – png (Vorgabe) oder jpeg
  - `max_breite`: integer – Verkleinern auf hoechstens so viele Pixel Breite
  - `qualitaet`: number – JPEG-Qualitaet 0.1 bis 1 (Vorgabe 0.6)
- Ausgabe: `bildschirm_pixel`, `breite`, `dauer_ms`, `hauptthread_ms`, `hinweis`, `hoehe`, `mime`, `png_base64`

## top_shelf_lesen

tvOS: was die Top Shelf zeigt (Reihe Weiterschauen aus dem Schnappschuss der App): je Eintrag titel_id, titel, folge, position, dauer, bild (Poster-Datei, bild_bytes) und die Deep Links abspielen und anzeigen (fuer link_oeffnen). Auf iOS und macOS nicht_unterstuetzt (422).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/topshelf`
- Ausgabe: `eintraege`, `erstellt`, `hinweis`, `server`, `ueberschrift`

## schlummer_lesen

Stand des Schlummer-Timers: aktiv, art (minuten, kapitelende, titelende), rest_s bis zum Anhalten, endet (Zeitpunkt bei minuten).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/schlummer`
- Ausgabe: `aktiv`, `art`, `endet`, `rest_s`

## diagnose_anzeige_setzen

Schaltet die Diagnose-Einblendung (HUD) oben links in der Wiedergabe ein oder aus, nur fuer diesen Start (die Einstellung Diagnose bleibt). Das HUD zeigt Display-Takt (gemessen, CADisplayLink), Display-Modus (Systemangabe), auf tvOS Anzeigekriterien, Inhaltsrate und gezeigte Bilder je Sekunde (gezaehlt an der Display-Layer), Dynamikumfang, Ton, Versatz und Vorsprung. Antwort: an und werte (dieselben Zahlen; sie fuellen sich, solange das HUD in der Wiedergabe sichtbar ist).

- Stufe `interaktion`, Rolle `steuern`, REST `PATCH /api/v1/diagnose/anzeige`
- Eingabe:
  - `an` (Pflicht): boolean – HUD einblenden
- Ausgabe: `an`, `werte`

## bildraender_lesen

Bildraender pruefen (Einstellungen > Diagnose): aktiv, muster (Raster und Pfeile an allen vier Kanten des Bildes), versatz_x und versatz_y (Punkte, nach rechts bzw. unten), groesse (Prozent des Fensters), veraendert (Werte ungleich Standard); Overscan-Ausgleich je Geraet: gespeichert (versatz_x, versatz_y, groesse, standard), ausgleich_gespeichert (eine Korrektur ist gespeichert und gilt fuer alle Wiedergaben dieses Geraets), ungespeichert (Werte weichen davon ab), wirksam (was die Ebene gerade nutzt: in der Pruefung die Werte, sonst die gespeicherte Korrektur); dazu wie diagnose_lesen geometrie: quelle, par, apertur, gezeigt (Anzeigegroesse), fenster, ebene und video (x, y, breite, hoehe in Punkten des Fensters), raender (links, rechts, oben, unten), abgeschnitten (was vom Bild ausserhalb des Fensters liegt, je Seite), nichts_abgeschnitten, mittig und bildschirm (Pixel und Skalierung). Der Rahmen in der Wiedergabe liegt genau an video; bildschirmfoto zeigt ihn.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/bildraender`
- Ausgabe: `abgeschnitten`, `aktiv`, `groesse`, `muster`, `raender`, `versatz_x`, `versatz_y`

## bildraender_setzen

Schaltet Bildraender pruefen und verschiebt oder skaliert die Videoebene zur Kontrolle: aktiv, muster, versatz_x und versatz_y (Punkte, -500 bis 500), groesse (Prozent, 50 bis 150), zuruecksetzen (Versatz 0, Groesse 100 und die gespeicherte Korrektur geloescht; vor den Werten), speichern (die Werte als Overscan-Ausgleich dieses Geraets speichern; gilt dann fuer alle Wiedergaben, auch ohne Pruefung). Reihenfolge: einschalten, zuruecksetzen, Werte, speichern, ausschalten. Ausschalten verwirft nicht gespeicherte Werte; die Ebene liegt dann wie die gespeicherte Korrektur (Standard: genau im Fenster). Antwort wie bildraender_lesen.

- Stufe `interaktion`, Rolle `steuern`, REST `PATCH /api/v1/bildraender`
- Eingabe:
  - `aktiv`: boolean – Pruefung einblenden
  - `groesse`: number – Prozent des Fensters
  - `muster`: boolean – Raster und Pfeile
  - `speichern`: boolean – Werte als Overscan-Ausgleich dieses Geraets speichern
  - `versatz_x`: number – Punkte nach rechts (negativ: links)
  - `versatz_y`: number – Punkte nach unten (negativ: oben)
  - `zuruecksetzen`: boolean – Standard: Versatz 0, Groesse 100, gespeicherte Korrektur geloescht
- Ausgabe: `aktiv`, `groesse`, `versatz_x`, `versatz_y`

## diagnose_exportieren

Eine Datei fuer Geraetelaeufe: ruckeln (Ruckel-Protokoll), kadenz, hoertest und feedback_anhang oben, dazu app (Version, Build, Plattform, System), geraet, wiedergabe und der Rest von diagnose_lesen unter diagnose. Mit pfad (nur macOS; Ordner oder Datei; die App laeuft in der Sandbox, downloads schreibt in den Download-Ordner) schreibt die App die Datei dorthin und antwortet mit pfad; ohne pfad steht sie in der Antwort unter inhalt (iOS, tvOS). Immer datei_name (cinevia-diagnose-<geraet>-<zeit>.json) und bytes. Am Mac auch ueber Hilfe > Diagnose exportieren … (Sicherungsdialog).

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/diagnose/export`
- Eingabe:
  - `pfad`: string – Ziel am Mac: downloads, Ordner oder Datei; ohne: Inhalt in der Antwort
- Ausgabe: `bytes`, `datei_name`, `inhalt`, `pfad`

## schlummer_setzen

Haelt die Wiedergabe an: nach minuten (1 bis 600; die letzten 10 s wird der Ton leiser), bis kapitelende (Ende des laufenden Kapitels) oder titelende (Ende der Datei, ohne die naechste aus der Warteschlange zu starten). aus: true schaltet ab. Genau eins davon.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/schlummer`
- Eingabe:
  - `aus`: boolean – Timer abschalten
  - `bis`: string (kapitelende, titelende)
  - `minuten`: integer – Minuten bis zum Anhalten
- Ausgabe: `aktiv`, `art`, `endet`, `rest_s`

## bild_im_bild_lesen

Bild-in-Bild (iOS, macOS): unterstuetzt, moeglich (Video bereit), aktiv, automatisch (iOS: Start beim Wechsel zum Home-Bildschirm), letzter Fehler. Im Bild-in-Bild-Fenster nur das Video, ohne Untertitel; die Glaettung ruht.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/bildimbild`
- Ausgabe: `aktiv`, `automatisch`, `fehler`, `moeglich`, `unterstuetzt`

## bild_im_bild_setzen

an: true startet Bild-in-Bild (409 nicht_moeglich, solange kein Video bereit ist), false beendet es und kehrt in die App zurueck. automatisch (iOS) schaltet den Start beim Wechsel zum Home-Bildschirm. tvOS: nicht_unterstuetzt.

- Stufe `interaktion`, Rolle `steuern`, REST `PATCH /api/v1/bildimbild`
- Eingabe:
  - `an`: boolean – Bild-in-Bild an oder aus
  - `automatisch`: boolean – iOS: beim Wechsel zum Home-Bildschirm starten
- Ausgabe: `aktiv`, `automatisch`, `fehler`, `moeglich`, `unterstuetzt`

## untertitel_darstellung_lesen

Aussehen der Untertitel: wirksam (groesse als Faktor, farbe #RRGGBB, hintergrund keiner/halb/voll, position unten/oben, bildgroesse fuer PGS/VobSub), je Feld die Quelle (system = Apple-Einstellung fuer Untertitel, einstellung, wiedergabe) und die Werte jeder Ebene.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/untertitel/darstellung`
- Ausgabe: `einstellung`, `quelle`, `system`, `wiedergabe`, `wirksam`

## untertitel_darstellung_setzen

Aussehen der Untertitel setzen: groesse (0,5 bis 2), farbe (#RRGGBB oder weiss, gelb, gruen, cyan, magenta, rot, blau, schwarz), hintergrund (keiner, halb, voll), position (unten, oben), bildgroesse (0,5 bis 1,5, Bilduntertitel). "system" nimmt den Wert der Ebene darunter. dauerhaft = true aendert die Einstellung (wie einstellungen_setzen app.untertitel_*), sonst nur die laufende Wiedergabe.

- Stufe `interaktion`, Rolle `steuern`, REST `PATCH /api/v1/untertitel/darstellung`
- Eingabe:
  - `bildgroesse`: ["number","string"] – Faktor 0,5 bis 1,5 oder "system"
  - `dauerhaft`: boolean – Als Einstellung merken statt nur fuer diese Wiedergabe
  - `farbe`: string – #RRGGBB, Farbname oder system
  - `groesse`: ["number","string"] – Faktor 0,5 bis 2 oder "system"
  - `hintergrund`: string (keiner, halb, voll, system)
  - `position`: string (unten, oben, system)
- Ausgabe: `einstellung`, `quelle`, `system`, `wiedergabe`, `wirksam`

## wiedergabe_versatz_lesen

Ton- und Untertitelversatz der laufenden Wiedergabe in Millisekunden (positiv = spaeter), gemerkt je Fassung: auf diesem Geraet und bei Fassungen vom Server dort fuer alle Geraete (am_server; der Wert des Servers gilt vor dem lokalen). Ohne Wiedergabe nichts_offen (409).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/wiedergabe/versatz`
- Ausgabe: `am_server`, `fassung`, `gespeichert`, `max_ms`, `min_ms`, `schritt_ms`, `ton_ms`, `untertitel_ms`

## wiedergabe_versatz_setzen

Ton- und/oder Untertitelversatz in Millisekunden setzen (-5000 bis 5000, auf 10 ms gerundet; positiv = spaeter). Die Engine verschiebt die Zeitstempel (kein Resampling); ein neuer Tonversatz setzt an der aktuellen Stelle neu auf. Wird je Fassung gemerkt (lokal und, bei Fassungen vom Server, eine halbe Sekunde spaeter per PUT /dateien/{id}/versatz am Server) und beim naechsten Abspielen wieder angewandt; 0 und 0 loescht den Eintrag.

- Stufe `interaktion`, Rolle `steuern`, REST `PATCH /api/v1/wiedergabe/versatz`
- Eingabe:
  - `ton_ms`: integer – Tonversatz in ms, positiv = Ton spaeter
  - `untertitel_ms`: integer – Untertitelversatz in ms, positiv = Untertitel spaeter
- Ausgabe: `am_server`, `fassung`, `gespeichert`, `max_ms`, `min_ms`, `schritt_ms`, `ton_ms`, `untertitel_ms`

## ansicht_bild

PNG der Oberflaeche in waehlbarer Groesse (max_breite, max_hoehe, Seitenverhaeltnis bleibt; pixel = volle Aufloesung statt Punkte), mit dem Deep Link zur gezeigten Ansicht (link, fuer link_oeffnen oder openurl). macOS, iOS und tvOS. Waehrend der Wiedergabe setzt die App das zuletzt gezeigte Videobild in das berechnete Videorechteck (aufhellend gemischt, die Oberflaeche bleibt lesbar; hinweis nennt Rechteck und Raender, Zahlen in diagnose_lesen.geometrie). REST liefert image/png, Link und Bildschirm in den Kopfzeilen X-Ansicht-Link und X-Bildschirm; MCP das PNG als Bild-Inhalt, png_base64 und link in structuredContent. Seit Build 12: format jpeg mit qualitaet (fuer haeufige Bilder: kleiner und schneller; mime und REST dann image/jpeg, die Daten stehen weiter in png_base64); dauer_ms und hauptthread_ms (REST X-Bild-Ms, X-Bild-Hauptthread-Ms), teile (Hauptthread: zeichnen, videopuffer, rest; daneben: wandeln, verkleinern16, skalieren, kodieren, quelle; in ms, REST X-Bild-Teile), hinweis auch als X-Bild-Hinweis; nur das Zeichnen der Oberflaeche laeuft auf dem Hauptthread. Ueber REST mit Rolle lesen hoechstens 10 Bilder in 10 s (sonst 429 bild_zu_haeufig, haeufiger nur mit Rolle steuern).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/ansicht/bild`
- Eingabe:
  - `format`: string (png, jpeg) – png (Vorgabe) oder jpeg
  - `max_breite`: integer – Hoechstens so viele Pixel breit
  - `max_hoehe`: integer – Hoechstens so viele Pixel hoch
  - `pixel`: boolean – Volle Aufloesung des Bildschirms (Retina) statt Punkte
  - `qualitaet`: number – JPEG-Qualitaet 0.1 bis 1 (Vorgabe 0.6)
- Ausgabe: `bildschirm`, `bildschirm_pixel`, `breite`, `dauer_ms`, `hauptthread_ms`, `hinweis`, `hoehe`, `link`, `mime`, `png_base64`, `skala`

## link_oeffnen

Oeffnet einen Deep Link der App wie das System (Top Shelf, openurl): <schema>://mediathek, ://titel/<titel_id>, ://serie/<schluessel>, ://abspielen/<titel_id>?datei=<datei_id>&position=<s> (ohne position ab dem Stand des Servers), ://auswahl, ://server, ://einstellungen, ://wiedergabe. Das Schema nennt einstellungen_lesen (app.url_schema) bzw. der link von ansicht_bild. Antwort wie ansicht_lesen.

- Stufe `interaktion`, Rolle `steuern`, REST `POST /api/v1/link`
- Eingabe:
  - `url` (Pflicht): string – Deep Link
- Ausgabe: `auswahl`, `bildschirm`, `breite`, `eingeblendet`, `elemente`, `fenster_breite`, `fenster_hoehe`, `fokus`, `fokus_rahmen`, `hinweis`, `hoehe`, `mehr`, `pfad`, `suche`, `titel`

## suche

Sucht in den Dateien auf dem Geraet, in den zuletzt gespielten Adressen und (wenn verbunden) im Katalog des Servers. Treffer tragen adresse oder titel_id fuer wiedergabe_starten. Titel des Servers in seiner Reihenfolge (Guete) mit treffer_grund, originaltitel, serie und hinweis wie an der Kachel der Mediathek.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/suche`
- Eingabe:
  - `grenze`: integer – Hoechstens so viele Treffer (Standard 20)
  - `text`: string – Suchtext, leer = alles
- Ausgabe: `treffer`

## server_liste

Mediathek-Server im Netz (Bonjour), der eingetragene und die weiteren gekoppelten (herkunft weiterer), mit Fingerabdruck, ob verbunden/gekoppelt, server_id, schluessel (fuer server_umschalten und server_entfernen) und ampel (Erreichbarkeit: gruen, gelb, rot, grau; die geparkten werden dafuer einmal ohne Token geprobt).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/server`
- Ausgabe: `server`

## server_verbinden

Traegt einen Mediathek-Server ein (https://host:port) und prueft ihn ueber seine Selbstauskunft. fingerabdruck (SHA-256 aus Bonjour) nagelt das Zertifikat fest.

- Stufe `interaktion`, Rolle `verwalten`, REST `POST /api/v1/server`
- Eingabe:
  - `adresse` (Pflicht): string – https://host:port
  - `fingerabdruck`: string – SHA-256 des Server-Zertifikats, hex
- Ausgabe: `adresse`, `ampel`, `fingerabdruck`, `gekoppelt`, `geraet_id`, `herkunft`, `name`, `schluessel`, `server_id`, `server_weg`, `verbunden`

## server_koppeln

Kopplung mit dem eingetragenen Server: ohne code anfragen (der Server zeigt einen Code), dann mit code bestaetigen. Das Token des Servers bleibt im Schluesselbund der App.

- Stufe `interaktion`, Rolle `verwalten`, REST `POST /api/v1/server/kopplung`
- Eingabe:
  - `code`: string – Code, den der Server anzeigt
- Ausgabe: `status`

## server_umschalten

Serverwahl (Stufe A, docs/spike-12-mehrere-server.md): macht einen weiteren gekoppelten Server (server_liste, herkunft weiterer) zum eingetragenen, wie Wechseln auf dem Bildschirm server_wahl. Eine laufende Wiedergabe endet; der bisherige Server bleibt mit seinem Token gekoppelt; die Mediathek leert sich und laedt vom neuen (Fortschritt, Merkliste, Zwischenspeicher je Server getrennt). Ein weiterer Server kommt mit server_verbinden und server_koppeln dazu (der bisherige wird dabei geparkt, nicht vergessen). Zusammengefuehrt wird nichts.

- Stufe `interaktion`, Rolle `verwalten`, REST `POST /api/v1/server/umschalten`
- Eingabe:
  - `adresse` (Pflicht): string – Adresse oder server_id (schluessel aus server_liste) des weiteren Servers
- Ausgabe: `adresse`, `ampel`, `fingerabdruck`, `gekoppelt`, `geraet_id`, `herkunft`, `name`, `schluessel`, `server_id`, `server_weg`, `verbunden`

## server_entfernen

Vorschau, was Entfernen eines gekoppelten Servers taete (Bildschirm server_wahl, server_entfernen:<schluessel>): Token, Zwischenspeicher, Profilwahl und noch nicht gemeldete Fortschritte dieses Servers werden auf dem Geraet geloescht (ausstehend nennt ihre Zahl); war er der eingetragene, zeigt die Mediathek danach den naechsten (danach) oder es ist keiner mehr eingetragen. Aendert nichts: Entfernen geht nur auf dem Bildschirm nach Bestaetigung (ueber die Steuerung 409 bestaetigung_noetig).

- Stufe `lesen`, Rolle `verwalten`, REST `GET /api/v1/server/entfernen`
- Eingabe:
  - `kennung`: string – schluessel, server_id oder adresse aus server_liste; ohne: der eingetragene
- Ausgabe: `adresse`, `aktiv`, `ausstehend`, `danach`, `name`, `probe`, `schluessel`, `server_id`, `text`, `zwischenspeicher_bytes`

## server_trennen

Vergisst den eingetragenen Server samt Token. Zurueck nur mit neuer Kopplung.

- Stufe `destruktiv`, Rolle `verwalten`, REST `DELETE /api/v1/server`
- Ausgabe: `getrennt`

## geraet_info

Selbstauskunft: Geraet im Protokollformat (ID, Name, Art, Plattform, Faehigkeiten, Zustand), Version der App, Adressen von MCP und REST, TLS-Fingerabdruck und die Rolle des Aufrufers.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/geraet`
- Ausgabe: `geraet`, `rolle`, `steuerung`

## einstellungen_lesen

Einstellungen der App (app.*) und der Steuerung (steuerung.*, nur in der App aenderbar).

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/einstellungen`
- Ausgabe: `einstellungen`

## einstellungen_setzen

Setzt eine Einstellung der App (Name aus einstellungen_lesen). steuerung.* (an/aus, LAN) laesst sich nur in der App aendern, damit ein Client sich nicht selbst weiter oeffnet.

- Stufe `interaktion`, Rolle `verwalten`, REST `PATCH /api/v1/einstellungen`
- Eingabe:
  - `name` (Pflicht): string – z. B. app.autoplay
  - `wert` (Pflicht): beliebig – Neuer Wert, Typ wie in einstellungen_lesen
- Ausgabe: `aenderbar`, `beschreibung`, `name`, `typ`, `wert`

## zuletzt_leeren

Leert die Liste der zuletzt gespielten Adressen.

- Stufe `destruktiv`, Rolle `verwalten`, REST `DELETE /api/v1/zuletzt`
- Ausgabe: `geleert`

## protokoll_lesen

Letzte Zeilen des Protokolls von App und Steuerung (Werkzeug-Aufrufe, Anmeldefehler, Kopplungen, Wiedergabe), neueste zuletzt.

- Stufe `lesen`, Rolle `lesen`, REST `GET /api/v1/protokoll`
- Eingabe:
  - `anzahl`: integer – Standard 50
  - `filter`: string – Nur Zeilen mit diesem Text
- Ausgabe: `zeilen`

## zugaenge_auflisten

Gekoppelte Clients mit Rolle, Ablauf und letzter Nutzung (ohne Tokens).

- Stufe `lesen`, Rolle `verwalten`, REST `GET /api/v1/zugaenge`
- Ausgabe: `zugaenge`

## zugang_rolle_setzen

Aendert die Rolle eines Zugangs (lesen, steuern, verwalten).

- Stufe `interaktion`, Rolle `verwalten`, REST `PATCH /api/v1/zugaenge/{id}`
- Eingabe:
  - `id` (Pflicht): string – Zugang-ID aus zugaenge_auflisten
  - `rolle` (Pflicht): string (lesen, steuern, verwalten)
- Ausgabe: `ablauf`, `adresse`, `erstellt`, `herkunft`, `id`, `name`, `rolle`, `zuletzt`

## zugang_widerrufen

Widerruft einen Zugang; sein Token gilt sofort nicht mehr. Auch der eigene Zugang laesst sich widerrufen.

- Stufe `destruktiv`, Rolle `verwalten`, REST `DELETE /api/v1/zugaenge/{id}`
- Eingabe:
  - `id` (Pflicht): string – Zugang-ID aus zugaenge_auflisten
- Ausgabe: `ablauf`, `adresse`, `erstellt`, `herkunft`, `id`, `name`, `rolle`, `zuletzt`

## token_erneuern

Gibt dem eigenen Zugang ein neues Token mit derselben Rolle und derselben Laufzeit ab jetzt; das bisherige gilt sofort nicht mehr. Vor dem Ablauf aufrufen (ablauf steht in zugang); ein abgelaufenes Token heisst neu koppeln.

- Stufe `interaktion`, Rolle `lesen`, REST `POST /api/v1/tokens/erneuern`
- Ausgabe: `token`, `zugang`

## kopplung_lesen

Ob gerade eine Kopplung auf ihre PIN wartet (die PIN selbst steht nur auf dem Bildschirm).

- Stufe `lesen`, Rolle `verwalten`, REST `GET /api/v1/kopplung`
- Ausgabe: `fehlversuche`, `geraet_name`, `gueltig_bis`, `id`, `offen`

## kopplung_abbrechen

Verwirft eine wartende Kopplung (die PIN verschwindet vom Bildschirm).

- Stufe `interaktion`, Rolle `verwalten`, REST `DELETE /api/v1/kopplung`
- Ausgabe: `abgebrochen`
