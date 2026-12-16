# Steuerung per REST-API und MCP

Die App laesst sich auf macOS, iOS und tvOS von aussen steuern: von Claude Code (MCP), mit curl, von
Skripten oder anderen Geraeten. Grundlage ist ein Werkzeug-Katalog. Aus ihm entstehen die
MCP-Werkzeuge, die REST-Routen und die OpenAPI-Beschreibung. Ein Befehl hat damit eine Bedeutung,
egal auf welchem Weg er kommt.

Auftrag: `docs/auftrag-steuerung.md`. Werkzeuge: `docs/steuerung-werkzeuge.md` (erzeugt).
OpenAPI: `docs/steuerung-openapi.json` (erzeugt). Testprotokoll: `docs/steuerung-test.md`.

## Aufbau

    FilmhortSteuerung/                 Swift-Paket (macOS 15, iOS 18, tvOS 18), keine Fremdpakete
      Fassade.swift                    Protokoll AppSteuerung: was die App fuer die Steuerung anbietet
      Katalog/Steuerwerkzeug.swift     ein Werkzeug: Name, Stufe, Rolle, Schemas, REST-Route, Frist, Aktion
      Katalog/Katalog.swift            die Werkzeuge (SteuerKatalog.app)
      Katalog/Schemas.swift            JSON-Schemas; Protokolltypen wie in filmhort/protokoll/openapi.yaml
      Katalog/OpenAPI.swift            OpenAPI 3.1, Redoc-Seite, Markdown-Referenz
      Dienst/SteuerDienst.swift        Listener (Network.framework), Pruefungen, REST, MCP, Kopplung
      Dienst/HTTPVerbindung.swift      HTTP/1.1 ueber NWConnection (Keep-Alive, Grenzen, SSE chunked)
      Dienst/Waechter.swift            Host-Pruefung, LAN-Adressen
      Sicherheit/                      Zugaenge (Tokens), Kopplung (PIN), Zertifikat (selbst signiert), Schluesselbund
      Server/MediathekClient.swift     HTTP zum Mediathek-Server: Fingerabdruck festgenagelt, Kopplung, SSE /ereignisse
      Server/GeraeteWeg.swift          Server-Weg: Befehle aus geraet.befehl ueber den Katalog, Zustand per PUT
      SteuerZentrale.swift             fuer die Oberflaeche: an/aus, LAN, Port, Zugaenge, PIN, Zertifikat
      Audit.swift                      Unified Log (Kategorie "steuerung") und Ringpuffer fuer protokoll_lesen
      AppAttrappe.swift, Probe.swift   Attrappe der App fuer Tests und das Kommandozeilenwerkzeug
      Sources/steuerung-werkzeug       tools | openapi | referenz | dienst (Probe-Dienst ohne App)
    App/Gemeinsam/AppFassade.swift     AppSteuerung fuer die echte App (Engine, Sitzung, Oberflaeche)
    App/Gemeinsam/Oberflaeche.swift    Zustand der Oberflaeche (Bildschirm, eingeblendete Teile, Fokus)
    App/Gemeinsam/ServerVerbindung.swift   Mediathek-Server suchen, verbinden, koppeln; startet den Server-Weg
    App/Gemeinsam/EinstellungenAnsicht.swift   Seite "API & MCP", PIN-Hinweis, QR-Code

Der MCP-Kern (JSON-RPC, Streamable HTTP, Revisionen 2025-11-25 und 2026-07-28) kommt aus
`FilmhortMCP`. Die Protokolltypen (`Steuerbefehl`, `Wiedergabezustand`, `Geraet`, `Faehigkeiten`,
`BefehlQuittung`, Pairing) kommen aus `FilmhortProtokoll`. Beide liegen im offenen Server-Repo, eingebunden
als Git-Submodul `Abhaengigkeiten/filmhort` (Zweig main) per `.package(path: "../Abhaengigkeiten/filmhort/…")`. Den Transport stellt das Paket selbst:
NWListener statt SocketHTTP, denn nur dieser laeuft auf iOS und tvOS und kann TLS und Bonjour.

Die Steuerung ruft dieselben Funktionen wie die Knoepfe: `AppFassade` arbeitet mit `PlaybackEngine`,
`Sitzung` und `Oberflaeche`. Die Engine wird nur ueber ihre oeffentliche Schnittstelle angefasst.
`ansicht_navigieren` mit `aktivieren` loest dieselbe Aktion aus wie ein Klick auf das Element.

## Adressen

| Weg | Adresse | Wann |
|---|---|---|
| Loopback | `http://127.0.0.1:47811` | immer, wenn die Steuerung an ist |
| LAN | `https://<ip>:47812` (Port + 1) | Schalter "Im lokalen Netz" (Vorgabe: iOS/tvOS an, macOS aus) |
| Bonjour | `_cinevia-app._tcp` | mit LAN; TXT: `path=/mcp api=/api/v1 version id tls=1 fingerprint=<sha256 hex>` |

Pfade: MCP `/mcp`, REST `/api/v1/…`, Beschreibung `/api/v1/openapi.json` und `/api/v1/docs`
(Redoc), offen `/api/v1/gesundheit`. Der Port ist in den Einstellungen waehlbar (ab 1024).

## Sicherheitsmodell

- **Bearer-Token** fuer alles ausser gesundheit, openapi.json, docs und Kopplung. Tokens (`st1_…`)
  liegen nur als gesalzene SHA-256-Pruefsumme im Schluesselbund. Der Vergleich laeuft in konstanter
  Zeit ueber alle Zugaenge. 10 falsche Tokens je Adresse in 60 s ergeben 429.
- **Ablauf und Erneuerung**: Tokens aus der Kopplung gelten 180 Tage, aus der App 365 Tage. Vor dem
  Ablauf ruft der Client `token_erneuern` (`POST /api/v1/tokens/erneuern`, jede Rolle): neues Token,
  gleiche Rolle, gleiche Laufzeit ab jetzt, das alte gilt sofort nicht mehr. Ein abgelaufenes Token
  ergibt 401 `token_abgelaufen`, dann hilft nur neu koppeln. Die Einstellungen markieren Zugaenge, die
  in 14 Tagen ablaufen.
- **Rate-Limit je Token** (Eimer mit Marken, Vorrat fuer kurze Stoesse): `suche` alle 150 ms,
  `zustand_lesen` einmal je Sekunde (Vorrat 2), alle anderen Werkzeuge zusammen 20 je Sekunde (Vorrat 20).
  Zu schnell: REST 429 `zu_viele_aufrufe` mit `Retry-After` (Sekunden), MCP-Fehler -32015 mit
  `data.retry_after_ms`. Der Server-Weg ist ausgenommen, ihn drosselt der Mediathek-Server.
- **Rollen** `lesen < steuern < verwalten`. Jedes Werkzeug hat eine Stufe (`lesen`, `interaktion`,
  `destruktiv`) und eine Mindestrolle. Ohne Rolle: MCP-Fehler -32013, REST 403 `recht_fehlt`.
  Kopplung vergibt `steuern` fuer 180 Tage. `verwalten` gibt es nur ueber ein Token, das in der App
  erzeugt wurde. Die Steuerung selbst (an/aus, LAN, Port) laesst sich nicht per API aendern
  (403 `nur_in_der_app`).
- **Host-Pruefung** gegen DNS-Rebinding. Auf Loopback gelten nur Loopback-Namen. Im LAN zusaetzlich
  IP-Literale, `.local`-Namen und die Namen im Zertifikat. Andere Hosts ergeben 403 `host_abgelehnt`.
- **Origin**: Jeder gesendete Origin, der nicht auf der Liste steht (die ist vorerst leer), ergibt 403.
  Damit kann keine Webseite im Browser die App ansprechen. Einzige Ausnahme, nur im Testbetrieb (Build 12): liefert
  die App die Cockpit-Seite selbst aus (`/cockpit/`, siehe "Cockpit"), gilt genau der Origin der angesprochenen Adresse
  (Schema, Host und Port dieser Anfrage); das Token bleibt Pflicht. Der Kundenbuild kennt weder Seite noch Ausnahme.
- **TLS im LAN**: selbst signiertes ECDSA-P-256-Zertifikat (825 Tage, SAN: Geraetename.local,
  localhost, LAN-IPs). Es wird im Schluesselbund gehalten. Clients nageln den SHA-256-Fingerabdruck
  fest, den sie aus Bonjour, QR-Code oder Kopplung kennen. Die API nennt ihn mit Doppelpunkten
  (wie das Protokoll), Bonjour und QR-Code ohne.
- **Grenzen**: Kopfzeilen 16 KiB (431), Koerper 1 MiB (413), kein chunked Upload (501), Leerlauf 30 s,
  hoechstens 32 Verbindungen. Doppelte Host-, Content-Length- oder Authorization-Kopfzeilen ergeben 400.
- **Kopplung per PIN** wie beim Server (`PairingAnfrage` → `PairingVorgang` → `PairingErgebnis`).
  Die App zeigt die 6-stellige PIN gross an. Es gibt nur eine offene Anfrage, sie gilt 5 Minuten.
  Nach 5 Fehlversuchen kommt 410, je Adresse sind hoechstens 5 Anfragen in 10 Minuten erlaubt.
  Solange eine Kopplung offen ist, liefert `bildschirmfoto` 409, damit die PIN nicht ueber ein Bild
  abfliesst.
- **Audit**: jeder Werkzeugaufruf (REST, MCP, Server-Weg, Ressourcen) mit Zugang, Adresse, Ergebnis
  und Dauer im Unified Log (Subsystem = Bundle-ID, Kategorie `steuerung`, Stufe notice, wird also
  gespeichert). Dazu jede Ablehnung: 401 (ohne Bearer, falsches oder abgelaufenes Token), 403 (Host,
  Origin, Rolle fehlt), 429 (Fehlversuche, Rate-Limit), Token erneuert. Die letzten 500 Eintraege
  liefert `protokoll_lesen`. Am Mac: `log show --predicate 'category == "steuerung"' --info --last 1h`.
- **Fehler**: REST als RFC 9457 `application/problem+json` mit `code` wie beim Server
  (`ungueltige_anfrage`, `nicht_angemeldet`, `recht_fehlt`, `nicht_gefunden`, `code_falsch`,
  `pairing_abgelaufen`, …). Lehnt der Server einen weitergereichten Aufruf mit einer Meldung ab, stehen ihr Code
  und ihre Werte wie beim Server in `detail_code`/`detail_werte` (etwa `spur_kein_bild` mit `spur`, `format`);
  per MCP kommt nur der Text, weil der MCP-Kern bei Werkzeugfehlern keine Daten mitgibt. MCP-Hauscodes: -32010 Lizenz, -32011 App haengt, -32012 rechtlich, -32013 Rolle
  fehlt (REST 403), -32014 nicht verfuegbar (REST 501), -32015 gedrosselt (REST 429). Bei -32011 antwortet REST mit
  503 und `Retry-After: 5`; `data.grund` (MCP) bzw. `code` (REST) unterscheidet:
  - `app_antwortet_nicht`: der Hauptthread hat 5 s nicht geantwortet (Antwortfrist, W20 in
    docs/engine-nebenlaeufigkeit.md). Neben jedem Aufruf fragt ein Puls alle 0,5 s den MainActor; bleibt die Antwort
    aus, endet der Aufruf, statt mit der App zu haengen. MCP-`data`: `grund`, `status` 503, `werkzeug`, `wartet_ms`,
    `aufruf_ms`, `seit` (ISO-Zeit, seit der der Puls wartet). Ein lange laufendes Werkzeug mit freiem Hauptthread
    (warten, Aufnahmen) betrifft das nicht. `geraetetest-steuerung.py` und `kadenz-pruefen.py` melden es als
    "App haengt" mit Zeitpunkt.
  - `app_haengt`: das Werkzeug wurde in seiner Frist (10 s, manche laenger) nicht fertig, der Hauptthread antwortete.

## MCP-Ressourcen und Prompts

Ressourcen (`resources/list`, `resources/templates/list`, `resources/read`) liefern dieselben Daten wie
die Lese-Werkzeuge, als JSON-Text. Rolle, Audit und Rate-Limit gelten wie bei `tools/call`.

| URI | wie |
|---|---|
| `steuerung://zustand` | `zustand_lesen` |
| `steuerung://ansicht` | `ansicht_lesen` |
| `steuerung://katalog/suche?text=…&grenze=…` (Vorlage `{?text,grenze}`) | `suche` |

Abos (`resources/subscribe`) nimmt der MCP-Kern an, die App meldet aber noch keine Aenderungen.
Prompts kann der MCP-Kern (FilmhortMCP im Server-Repo) noch nicht; vorgesehen sind die zwei unten.
Bis dahin stehen die Ablaeufe in den Anweisungen des Servers (`initialize`) und hier:

- **Titel suchen und starten** (`titel_starten`, Argument `text`): `suche` mit dem Text, bei mehreren
  Treffern nachfragen, dann `wiedergabe_starten` mit `titel_id` oder `adresse`, danach `zustand_lesen`
  bis `spielt`.
- **Tonspur nach Sprache** (`tonspur_sprache`, Argument `sprache`, z. B. `de`): `spuren_auflisten`, die
  passende Tonspur nennen (Codec, Kanaele), `tonspur_waehlen` mit `sprache`, Ergebnis mit
  `zustand_lesen` pruefen.

## Beispiele

Debug-Build mit Startargumenten. Damit ist die Steuerung nur im Speicher an, das Token hat die Rolle
`verwalten`, und es wird nichts im Schluesselbund gespeichert:

    # Mac
    open -n Cinevia.app --args -steuerung-port 47811 -steuerung-token testtoken [-steuerung-lan]
    # Simulator (teilt das Netz des Macs, 127.0.0.1 geht)
    xcrun simctl launch <geraet> software.juergenkoller.cinevia -steuerung-port 47821 -steuerung-token tvtoken -steuerung-lan

curl:

    T="Authorization: Bearer testtoken"; U=http://127.0.0.1:47811/api/v1; J="Content-Type: application/json"
    curl -H "$T" $U/zustand
    curl -H "$T" -H "$J" -d '{"adresse":"http://host:8642/film.mkv","position":600,"audio_spur":3}' $U/wiedergabe
    curl -H "$T" -H "$J" -d '{"befehl":"kapitel","kapitel":3}' $U/befehle
    curl -H "$T" -H "$J" -d '{"befehl":"untertitel","spur":5}' $U/befehle
    curl -H "$T" -H "$J" -d '{"sprache":"fre"}' $U/tonspur              # auch DTS-Spuren (Kern)
    curl -H "$T" -H "$J" -d '{"sprache":"de"}' $U/untertitel            # oder {"spur":5}, {"aus":true}
    curl -H "$T" -H "$J" -d '{"modus":"niedrigeLatenz"}' $U/glaettung
    curl -H "$T" -H "$J" -d '{"rate":1.5}' $U/geschwindigkeit
    curl -H "$T" $U/ansicht
    curl -H "$T" -H "$J" -d '{"einblenden":["spuren"],"aktivieren":"spur:3"}' $U/ansicht
    curl -H "$T" -o bild.png "$U/bildschirmfoto?max_breite=960"

Claude Code, lokal:

    claude mcp add --transport http cinevia-app http://127.0.0.1:47811/mcp --header "Authorization: Bearer <token>"

Claude Code im LAN: Das Zertifikat ist selbst signiert, Node braucht es als Zusatz-CA. Das PEM gibt es
in den Einstellungen unter "Zertifikat (PEM) teilen", oder per openssl:

    echo | openssl s_client -connect <ip>:47812 2>/dev/null | openssl x509 > geraet.pem   # Fingerabdruck danach vergleichen!
    claude mcp add --transport http wohnzimmer https://<ip>:47812/mcp --header "Authorization: Bearer <token>"
    NODE_EXTRA_CA_CERTS=geraet.pem claude

Neues Geraet koppeln (ohne Token):

    curl -k -H "$J" -d '{"geraet_name":"Laptop","geraet_art":"rechner","plattform":"macos"}' https://<ip>:47812/api/v1/pairing
    # → {"id":"pair-…","fingerabdruck":"…"}; die PIN steht jetzt auf dem Bildschirm der App
    curl -k -H "$J" -d '{"code":"123456"}' https://<ip>:47812/api/v1/pairing/pair-…/bestaetigen
    # → {"token":"st1_…", …}; einmalig

Ohne App, nur das Paket mit der Attrappe: `cd FilmhortSteuerung && swift run steuerung-werkzeug dienst --port 47890 --token t`.

## Werkzeuge und Oberflaeche

Vollstaendigkeit: `werkzeuge/steuerung-vollstaendig.py` ruft jedes Werkzeug und jede Ansicht unten einmal per REST und
einmal per MCP auf, gegen den Demo-Server (`werkzeuge/demo-server.sh`); Ergebnis in `docs/steuerung-test.md`.

84 Werkzeuge (Grenze 100, Namen hoechstens 63 Zeichen), Liste in `docs/steuerung-werkzeuge.md`.
Lese-Werkzeuge haben ein `outputSchema` und `readOnlyHint`. `wiedergabe_steuern` nimmt den
`Steuerbefehl` des Protokolls unveraendert an, derselbe Typ wie fuer `/geraete/{id}/befehle` am
Server. Die Geschwindigkeit hat ein eigenes Werkzeug, weil `Steuerbefehl` keine Rate kennt (siehe
offen.md).

Spuren und Bild:

| Werkzeug | Stufe / Rolle | Was |
|---|---|---|
| `tonspur_waehlen` | interaktion / steuern | `spur` (Nummer) oder `sprache` (de, deu, ger, fre, …). Nach Sprache: nur abspielbare Spuren, die Standardspur zuerst. DTS spielt den Kern (Software-Decoder), TrueHD ohne AC-3-Kern ist nicht abspielbar |
| `untertitel_waehlen` | interaktion / steuern | `spur`, `sprache` oder `aus`. SRT, PGS und VobSub (Bild-Untertitel ueber dem Bild), auch Bilduntertitel vom Server (Spurnummern ab 10000 bzw. die der ersetzten Spur, siehe "Bilduntertitel vom Server") und Untertiteldateien neben dem Film (Spur ab 10001, `quelle` `datei`, siehe "Untertiteldateien vom Server") |
| `glaettung_lesen` | lesen / lesen | Modus, ob sie gerade wirkt (`aktiv`), Problem, die auf dem Geraet moeglichen Modi |
| `glaettung_setzen` | interaktion / steuern | `aus`, `niedrigeLatenz`, `hoheQualitaet` (Bewegungsglaettung der Engine). Die Antwort kommt, wenn der Modus wirkt. Wird auch als Einstellung gemerkt |

Fehler: Nummer unbekannt 400 `ungueltige_anfrage`; Spur nicht abspielbar oder Modus auf dem Geraet
nicht moeglich 422 `nicht_unterstuetzt`; keine Spur in der Sprache 404 `nicht_gefunden` (mit den
vorhandenen Sprachen). Im Simulator gibt es keine Glaettung (`verfuegbar: ["aus"]`), auf tvOS kein
`hoheQualitaet`. `wiedergabe_starten` nimmt zusaetzlich `audio_sprache`.

`diagnose_exportieren` (`POST /diagnose/export`, Stufe interaktion): eine Datei fuer Geraetelaeufe mit `ruckeln`,
`kadenz`, `hoertest`, `feedback_anhang` oben, dazu `app`, `geraet`, `wiedergabe` und `diagnose`. Mit `pfad` (nur macOS:
`downloads`, Ordner oder Datei; Sandbox) schreibt die App sie und antwortet mit `pfad`, ohne steht sie unter `inhalt`;
immer `datei_name` und `bytes`. iOS/tvOS mit `pfad`: 422 `nicht_unterstuetzt`; nicht schreibbar: 409 `nicht_moeglich`.
Am Mac auch Hilfe ▸ "Diagnose exportieren …".

Glaettung waehrend der Wiedergabe umschalten setzt an der Stelle neu auf (`restartReasons` in `diagnose_lesen`:
"Glaettung hoheQualitaet <Stelle> s"); "Bildrate anpassen" stimmt die Anzeige auf die neue Ausgaberate ab (Mac im Vollbild
ein anderer Anzeigemodus, `kadenz.anzeige_folgt_ausgabe`). An Schnitten rechnet der Wandler keine Zwischenbilder, sondern
zeigt das alte Bild bis zum Schnitt; die Zahlen stehen in `diagnose_lesen` unter `glaettung_zahlen` (`schnitte_erkannt`,
`helligkeitsspruenge`, `nachlauf`, `interpoliert`, `wiederholt`, `letzter_schnitt_s`), Einzelheiten in
docs/spike-7-glaettung.md "Schnitte". Kommt das Geraet nicht nach, schaltet das Sicherheitsnetz die Glaettung fuer die
Datei ab (`glaettung_lesen` `problem`); es urteilt erst nach 3 s Anlauf (Start, Spulen, Weiterlaufen, Anzeigemodus) und
dann ueber ein Fenster von 6 s. Zu spaet heisst: vom Renderer verworfen (`renderer_verworfen`, dieselbe Quelle wie im
HUD); `GLAETTUNG_NETZ=melden` meldet nur. Die Messung beim Einreihen steht als Pipeline-Latenz daneben (`pipeline_*`).
Faellt der Wandler hinter den Takt, rechnet er fuer einzelne Paare keine Zwischenbilder (`uebersprungene_paare`,
Latenzgrenze); `glaettung_zahlen.verlauf` zeigt alle 10 s Prozessorzeit, Latenz, Vorsprung, Warteschlangen und Speicher.
Startargumente des Testbetriebs (`-steuerung-port`, `-steuerung-token`, `-server`, `-server-token`) gelten im Debug-Build
und in der Konfiguration Release-Test (optimiert, Schema `Cinevia-macOS-Release-Test`). Stand und Grund unter `glaettung_zahlen.sicherheitsnetz`, die letzten Zahlen des Wandlers
bleiben mit `wandler_aktiv: false` stehen (docs/spike-7-glaettung.md "Rechenzeit und Sicherheitsnetz").

`glaettung_umschalten` (nur Testbetrieb: Debug und Release-Test; im Release 409 `nur_testbetrieb`) schaltet die
Zwischenbilder fuer den Sichtvergleich aus und wieder an, ohne Neustart und ohne die Anzeigerate zu aendern: im Zustand
"aus" gibt derselbe Wandler die Quellbilder zu ihrer Zeit aus (`glaettung_zahlen.vergleich`: `aus`, `bilder`, `umschaltungen`; nicht als Ruhe
gezaehlt). Antwort: `aus`, `modus`, `arbeitsgroesse`, `prozessor_ms`, `prozessor_ms_mittel`, `ausgabe_bilder_s`,
`quelle_bilder_s`, `ruht`, `problem`, `umschaltungen` und `einblendung` (der Text, den die App 3 s einblendet). Ohne
Wiedergabe 409 `nichts_offen`, ohne laufende Glaettung 409 `nicht_moeglich`. Dieselbe Umschaltung am Geraet: Mac Taste G
(Menue Wiedergabe "Glaettung vergleichen (A/B)"), iPad Dreifachtipp in die Bildmitte, Apple TV Play/Pause 2 s halten. Jede
Umschaltung schreibt eine Logzeile `GLAETTUNG_VERGLEICH`. Ein Wechsel der Datei setzt den Vergleich zurueck (an).

Die Oberflaeche ist fuehrbar. `ansicht_lesen` liefert:
- den Bildschirm: `auswahl`, `server`, `mediathek`, `serie`, `titel`, `wiedergabe`, `einstellungen`, `einrichtung` (Karte eines Einrichtungshinweises, liegt ueber allem);
- die Ueberschrift (`titel`) und den Weg dorthin (`pfad`, etwa `auswahl, mediathek, titel:tit-7`). Auf der Detailseite
  einer Folge mit Folgentitel und in ihrer Wiedergabe ist `titel` der Folgentitel ("Ebbe") und das Element
  `kopf_unterzeile` (art `text`) nennt "Serie · S01E02", wie die Leiste darunter; auf tvOS steht in `titel` beides in
  einer Zeile ("Hafenamt Lindholm · S01E02 · Ebbe"). In der Wiedergabe ohne Titel vom Server der Titel der Datei;
- die eingeblendeten Teile: `bedienung`, `spuren`, `kapitel`, `kopplung`;
- `auswahl` (das hervorgehobene Element) und `fokus`. Auf tvOS ist das der echte Fokus der Fokus-Engine, sonst das zuletzt aktivierte oder gesetzte Element;
- in der Mediathek `suche`, `mehr` (weitere Seiten) und `hinweis` (laedt, "50 von 263", Fehler des Servers; Poster: geladen, von der Platte, bestaetigt, ohne Bild, Fehler, verdraengt, erneuert, KiB belegt, Dekodierbreite);
- die Elemente mit stabilen IDs und `details` (Jahr, Laufzeit, Technik, Spielbarkeit):

**Suche in der Mediathek** (Server ab Sitzung 30, tolerant: Umlaute, Artikel, ein Tippfehler; Originaltitel, Serie und
Folgentitel, Besetzung, Regie, Inhalt). Die App zeigt die Treffer in der Reihenfolge des Servers (Guete), sortiert nicht
nach; Folgen einer Serie stehen gesammelt in der Serienkachel dort, wo die beste Folge stand. Worueber der Server traf
(`treffer_grund`), steht dezent unter dem Namen der Kachel: "Originaltitel: …", "Besetzung", "Regie", "Folge: S01E02 …"
(Serienkachel), "Ähnlich geschrieben" (Tippfehler), "Inhalt" (auch fuer unbekannte Gruende); Treffer im Titel selbst ohne
Hinweis. Kennung `treffer_grund:<grund>:<kachel>`, in `ansicht_lesen` vorn in `details`, in `suche` die Felder
`treffer_grund`, `originaltitel`, `serie`, `hinweis`. Beim Tippen: 250 ms Verzoegerung, eine neue Eingabe bricht die
laufende Anfrage ab (kein Verbindungsfehler), hoechstens eine Anfrage im Flug; Zahlen unter `diagnose_lesen` → `suche`
(`anfragen`, `abgebrochen`, `hoechstens_im_flug`, `letzte_ms`, `letzter_text`, `letzte_treffer`). Leere Trefferliste:
Hinweis, was durchsucht wird (`suche_leer`). Aeltere Server ohne `treffer_grund`: dieselbe Ansicht ohne Hinweise.

| Bildschirm | Elemente |
|---|---|
| auswahl | `mediathek`, `adresse`, `abspielen`, `datei:<i>`, `zuletzt:<i>`, `einstellungen` |
| server | `zurueck`, `eingetragen`, `kopplung_anfragen` bzw. `code`, `gefunden:<i>` |
| mediathek (Engine 51) | zusaetzlich zu den Elementen darunter: `bereich` (auswahl `start`/`filme`/`serien`/`bibliothek`/`suche`, aktivieren schaltet weiter) und `bereich:<name>` (knopf, ✓ gewaehlt; Reiter auf tvOS, Pillen auf dem iPhone, Seitenleiste auf iPad/Mac); im Bereich Start ohne Suche `kopf_titel` (details `logo` oder `text`), `start_abspielen` und `start_details` (details: Titel-ID des Kopfs), je Eintrag der Reihe „Zuletzt hinzugefügt“ `neu:<titel_id>` bzw. `neu:serie:<schluessel>`; `weiterschauen:` und `merkliste:` nur noch im Bereich Start; in den anderen Bereichen die Format-Chips `format:alle`, `format:4k`, `format:bd`, `format:dvd` (nur Formate, die die App fuer jeden Film der Liste kennt; ✓ gewaehlt) |
| mediathek | `zurueck`, `katalog` (Messung: Quelle ganz/Platte, Titel, Seiten, laden/gruppieren/Platte in ms), `suche`, `poster_eingepasst` (nur wenn sichtbare Kacheln ein Bild zeigen, das kein Plakat ist: je Kachel "<titel_id> kandidat eingepasst 235×91 in 251×376 pt", Bild in Rahmen), `weiterschauen:<titel_id>` (bei Serien die naechste Folge), `filter` (alle/filme/serien, aktivieren schaltet weiter), bei Servern mit GET /genres die Filterleiste `sortierung` (aktivieren schaltet weiter), `jahre` (Jahrzehnte) und `genre:alle`, `genre:<Q-ID>` (details "n Titel", ✓ gewaehlt; aktivieren schaltet um), `serie:<schluessel>` (die Serien-ID des Servers: `ser-<tmdb>`, `ser-<Wikidata>` bzw. `ser-n-<name>`, die eigene Gruppierung bildet dieselbe; Folgen erst nach dem Oeffnen, `hinweis` der Serie: "Folgen werden geladen") und `titel:<titel_id>` je Eintrag der Liste |
| serie | `zurueck`, `naechste:<titel_id>` (Weiter mit SxxEyy), `folge:<titel_id>` je Folge (Text SxxEyy, Stand, dahinter die Beschreibung der Folge); ueber der Altersfreigabe ausgeblendete Folgen fehlen |
| titel (Engine 51) | zusaetzlich: `fassung:<datei>` (auswahl je Fassung, ✓ gewaehlt, details Technik und Datei; aktivieren waehlt), `abzeichen` (Abzeichen der gewaehlten Fassung), `spalte:ton`, `spalte:untertitel`, `spalte:zuordnung` (details: Text der Spalte, etwa „Bestätigt · Disc-Titel … · Laufzeit 1:38:00 passt“), `kapitel_zeigen` (knopf, details offen/zu; klappt die Kapitel der gewaehlten Fassung auf), `tmdb_hinweis` (nur mit Bildern oder Daten von TMDB). Technik, Kapitel, Spuren und Speicherorte darunter gelten der gewaehlten Fassung |
| titel | `zurueck`, `meta:<feld>` (Metadaten des Servers, Text: Name, Details: Wert; Felder `folge`, `originaltitel`, `erschienen`, `laufzeit`, `genres`, `fsk`, `regie`, `besetzung`, `sprache`, `bewertung`, `folgenbeschreibung`, `inhalt`, `beschreibung`), gesperrt durch die Altersfreigabe nur `gesperrt` (Grund) und `freigabe_entsperren`; sonst `poster` (Stand im Lager, dazu `herkunft <wert>` des Servers oder, wenn das Bild kein Plakat ist, "kandidat eingepasst 224×87 in 240×360 pt"), `bildnachweis` (Text wie auf der Seite, Details die Felder von `poster_nachweis`), `bildnachweis_zuordnung` (beim Bild des Kandidaten, Details die Seite des Bildes), je Fassung `weiter:<datei_id>` (mit Stand), `abspielen:<datei_id>`, `technik:<datei_id>:<feld>` (Text: Name, Details: Wert; Felder `container`, `video`, `aufloesung`, `bildrate` mit Zeilensprung und Film-Bildrate bei Pulldown, `hdr`, `bitrate` mit Spitze, `ton`), `spur:<datei_id>:<art>-<nr>` (Text: Sprache, Codec, Kanaele; spielbar oder nicht, Hinweis), `kapitelstart:<datei_id>:<n>`, `ort:<datei_id>:<ort_id>` (Quelle: Pfad; spielt / Server waehlt diesen / Ausweichort / nicht erreichbar), `ortwechsel:<datei_id>` (nach einem Wechsel); `zuordnung_hinweis` (oben, nur bei offenem Titel oder unpassenden Belegen: "Zuordnung pruefen: …", sobald die Pruefliste da ist mit " · Bester Kandidat: Titel (Jahr) · Grund" (der erste Gegen-Grund des besten Kandidaten, sonst sein erster); aktivieren rollt zur Zuordnung und setzt `auswahl` auf den ersten Kandidaten bzw. `zuordnung_aendern`), `zuordnung` (Status mit TMDB/Wikidata-Kennung, Details: Grund), `zuordnung_herkunft` (Text: Abgleich, Dateiname, von Hand …; Details: Wert des Servers), `beleg:<n>` (Feld, passt oder nicht), `kandidat:<n>` (aus GET /pruefen?titel=, beste zuerst, Text: Titel (Jahr); Details mit ` · ` getrennt: `TMDB <id>`/`Wikidata <id>`, Punkte in %, `jahr <j>` bzw. `jahr -`, `originaltitel …`, `quelle tmdb|wikidata|-`, `bild <Stand> <Pfad>` (Stand im Lager: `da (B×H px)`, `laedt`, `keins`, `nicht angefordert`) bzw. `bild ohne` (der Server nennt keins: Platzhalter), `gruende <codes>` (Meldungen `kandidat_*`, Komma), `grund_text …` (in der Sprache der App, ` | ` getrennt), `vorgelesen …` (Text fuer VoiceOver); seit Engine 34, Server 1172964; inaktiv ohne Recht pflegen oder wenn schon gewaehlt), `kandidaten_keine` (kein Kandidat: Hinweis auf "Aendern …"), `gleiche:<a+b>` (gleiche Filme aus `gleiche_filme`: Titel mit Jahr, Grund), `gleiche_zusammenlegen:<a+b>` und `gleiche_getrennt:<a+b>` (nur mit Recht pflegen; der erste Titel bleibt), `zuordnung_bestaetigen` (erst wenn die Rechte bekannt sind), `zuordnung_aendern` (oeffnet das Formular, nur mit Recht pflegen), `zuordnung_rueckgaengig` (nach einer eigenen Aenderung; Details: was zurueckgenommen wird), `zuordnung_arbeitet` (waehrend der Anfrage), `zuordnung_abgleich` (nach "Aendern": der Server sucht Kandidaten beim naechsten Einlesen); bei offenem Formular `zuordnung_feld_titel`, `zuordnung_feld_jahr`, `zuordnung_feld_art` (Film/Folge), `zuordnung_feld_serie`, `zuordnung_feld_staffel`, `zuordnung_feld_folge`, `zuordnung_fehler`, `zuordnung_senden`, `zuordnung_abbrechen`, `rechte` (pflegen/ohne pflegen/wird geprueft; Quelle server oder Rueckfall), `letzte_pruefung` |
| wiedergabe | `zurueck`, `spuren`, `abspielen_pause`, `spulen-60`, `spulen-<schritt>`, `spulen+<schritt>`, `spulen+60`, `kapitelmenue` (mit Kapiteln), `geschwindigkeit`, `schlummer` (Rest, `details` die Art), `versatz` (wenn gesetzt), `bild_im_bild` (iOS/macOS, wenn unterstuetzt; `details` aktiv/moeglich/nicht moeglich), auf tvOS, solange "Inhalt anpassen" aus ist, `anzeige_anpassung` (Plakette) und `warum_60hz` (oeffnet die Karte); mit Spuren: `spur:<nr>`, `versatz:ton+10`, `versatz:ton-100`, `versatz:untertitel±…`, `versatz:null`, `untertitel:groesse-`/`groesse+`/`position`/`hintergrund`/`standard`, `geschwindigkeit:<rate>`, `schlummer:<minuten>`/`kapitelende`/`titelende`/`aus`; mit der Kapitelleiste (`einblenden: kapitel`): `kapitel:<n>` |
| einstellungen | `schliessen`, `app.autoplay`, `app.altersfreigabe` (Grenze, nur lesen), `altersfreigabe_aendern` (inaktiv: PIN ueber `altersfreigabe_setzen`), tvOS `einrichtung:<id>` (Zustand), solange offen `einrichtung_zeigen:<id>` und `einrichtung_aus:<id>` (Nicht mehr fragen) (Seite der App: Kennungen `freigabe_pin`, `freigabe_weiter`, `freigabe_stufe`, `freigabe_ohne_fsk`, `freigabe_neue_pin`, `freigabe_speichern`, `freigabe_meldung`; die Seite selbst: Kennungen `app.audiosprache`, `app.untertitelsprache`, `app.startseite`, `app.diagnose`, `app.ton_pcm` (mit Diagnose), `server_wechseln`, `server_vergessen`, `feedback` auf macOS und iOS) |
| auftraege | `auftrag:<id>` (Art, Titel, Status, Stand mit Platz und Restzeit, Meldung), `auftrag_einzelheit:<id>:<n>` (Befunde der Selbstpruefung bei `ergebnis_unstimmig`), `auftrag_abbrechen:<id>` bei eigenen wartenden oder laufenden, `auftrag_wiederholen:<id>` bei `fehler` oder `abgebrochen` (Recht `pflegen`) |
| nicht_abspielbar | `nicht_abspielbar:<titel_id>` (Titel, details: Grund), `nicht_abspielbar_mehr` (weitere Seite), `nicht_abspielbar_leer`; aktivieren oeffnet die Detailseite |
| einrichtung | `hinweis:<id>` (Ueberschrift, details: warum), `hinweis_gemessen` (wenn bei einer Wiedergabe nur ein Schalter fehlte), `hinweis_schritt:1` bis `:4`, `hinweis_bild` (Bild der Einstellungsseite), `hinweis_einstellungen` (oeffnet die Einstellungen des Geraets), `hinweis_spaeter`; nach der Rueckkehr mit Erfolg kurz `hinweis_erledigt` |

`ansicht_navigieren` fuehrt in dieser Reihenfolge aus:
1. `bildschirm` (`auswahl`, `server`, `mediathek`, `wiedergabe`, `einstellungen`, `auftraege`, `nicht_abspielbar`; `zurueck` geht einen Schritt zurueck wie die Menu-Taste);
2. `titel_id` (Titel oeffnen; wartet, bis die Fassungen geladen sind);
3. `adresse`;
4. `suche` (Mediathek; wartet auf die Antwort des Servers);
5. `einblenden`/`ausblenden`;
6. `nachladen` (naechste Seite);
7. `auswahl` (hervorheben; auf tvOS auch Fokus);
8. `fokus`;
9. `aktivieren` (wie ein Klick: `titel:<id>`, `folge:<id>`, `naechste:<id>` und `weiterschauen:<id>` oeffnen den Titel, `serie:<schluessel>` die Serie, `abspielen:<datei>` spielt vom Server, `kapitelstart:<datei>:<n>` ab dem Kapitel, `zuordnung_bestaetigen` sendet PUT /titel/{id}/identitaet, `kandidat:<n>` uebernimmt den Kandidaten als Vorschlag, `zuordnung_rueckgaengig` nimmt die letzte eigene Aenderung zurueck (nur die geaenderten Felder), `zuordnung_aendern`/`zuordnung_abbrechen`/`zuordnung_senden` bedienen das Formular (ganz in einem Aufruf: Werkzeug `zuordnung_aendern`, PUT /zuordnung mit `titel_id`, `titel`, `jahr`, `art` film/folge, `serie`, `staffel`, `folge`; 400 mit dem Text des Formulars bei leerem Titel oder Jahr ausserhalb 1870 bis 2100), `zuordnung_hinweis` springt zur Zuordnung, `gleiche_zusammenlegen:<a+b>` bzw. `gleiche_getrennt:<a+b>` sendet POST /pruefen/gleiche-filme (nur mit Recht pflegen, sonst 403; nach dem Zusammenlegen zeigt die Seite den Titel, der bleibt), `mediathek` fuehrt zur Liste oder zum Server).

Kommt ein Fokus auf tvOS nicht an, steht das im `hinweis` der Antwort (siehe offen.md). Die Mediathek
haelt ihren Stand in `Oberflaeche` (Pfad, `TitelListe`, `TitelStand`). Bedienung und Steuerung sehen
denselben Stand: Was Claude sucht, steht auch im Suchfeld.

`bildschirmfoto`: macOS (Fenster), iOS und tvOS (Fenster der Szene, `drawHierarchy`). Auf tvOS zeichnet das System
den dunklen Hintergrund nicht mit; die App legt Schwarz darunter (sonst waere weisse Schrift auf durchsichtigem
Grund unsichtbar). Seit 09.11.2026, fuer `werkzeuge/geraetetest-steuerung.py`.

`ansicht_bild` (`GET /api/v1/ansicht/bild`) ist dasselbe Bild mit waehlbarer Groesse: `max_breite`, `max_hoehe`
(Seitenverhaeltnis bleibt, nie groesser als das Fenster) und `pixel` (volle Aufloesung des Bildschirms statt Punkte;
`skala` nennt die Pixel je Punkt im Ergebnis). Dazu kommt der Deep Link der gezeigten Ansicht: per MCP als `link` und
`bildschirm`, per REST in den Kopfzeilen `X-Ansicht-Link` und `X-Bildschirm` neben dem PNG. Per MCP kommt das PNG als
Bild-Inhalt (`{"type": "image", "mimeType": "image/png", "data": …}`, MCP-Kern `WerkzeugBild`, Server-Repo
`protokoll/mcp.md` 6.3), Clients wie Claude Code sehen es direkt; `png_base64`, `link` und `bildschirm` stehen
weiter in `structuredContent`. Ebenso `bildschirmfoto`.

**Seit Build 12** (Auftrag Engine 47, alles zusaetzlich; ohne die neuen Felder bleibt jede Antwort wie bisher):

- `format` (`png` Vorgabe, `jpeg`) und `qualitaet` (0.1 bis 1, Vorgabe 0.6) fuer `ansicht_bild` und `bildschirmfoto`.
  REST antwortet mit `Content-Type: image/jpeg`; per MCP sagt `mime` das Format (das Feld heisst weiter `png_base64`).
  Unbekanntes Format oder Qualitaet ausserhalb: 400.
- Das Rechnen (Videobild wandeln, mischen, verkleinern, kodieren) laeuft nicht mehr auf dem Hauptthread; dort bleibt
  nur das Zeichnen der Oberflaeche. Die Antwort nennt beides: `dauer_ms` und `hauptthread_ms`, per REST als
  `X-Bild-Ms` und `X-Bild-Hauptthread-Ms`; der `hinweis` (ob das Videobild eingesetzt ist) als `X-Bild-Hinweis`.
- `teile` (REST `X-Bild-Teile`, seit Auftrag Engine 50) schluesselt beides auf, etwa `zeichnen 53.8, videopuffer 0.8,
  rest 0.1; wandeln 87.0, verkleinern16 41.3, skalieren 19.4, kodieren 1.5; quelle 3840x2160 16 bit
  kCGColorSpaceExtendedSRGB`: vor dem ersten Semikolon der Hauptthread (`drawHierarchy`, Greifen des Pixelpuffers),
  dann die Rechnung daneben (Videobild wandeln, 16-Bit-Bild im eigenen Format verkleinern, mischen/auf 8 Bit,
  kodieren), zuletzt das Format des gezeichneten Bildes.
- **Bild-Takt je Rolle**: einzelne Bilder gehen mit `lesen` wie bisher. Mehr als zehn Bilder in zehn Sekunden (gleitend,
  je Zugang) per REST verlangen die Rolle `steuern`; sonst 429 `bild_zu_haeufig` mit `Retry-After` und `retry_after_s`.
  Wer laufend mitschaut, soll steuern duerfen. MCP ist davon nicht beruehrt (dort gilt die allgemeine Drossel).
- `ansicht_lesen` nennt, wo was liegt: `fenster_breite`/`fenster_hoehe` (Punkte des Fensters, das `ansicht_bild`
  zeigt; `breite`/`hoehe` bleiben die Flaeche der Ansicht, tvOS ohne Sicherheitsrand), `fokus_rahmen` (`x`, `y`,
  `breite`, `hoehe`, Ursprung oben links) und je Element `rahmen`, wenn es gerade im Fenster liegt. Jedes Element mit
  Kennung meldet seinen Rahmen (eine unsichtbare Marke hinter dem Element, abgefragt erst beim Lesen). tvOS: der
  `fokus` kommt in Ansichten ohne eigenen Fokusabgleich (Einstellungen, Karten) aus der Fokus-Engine; dort kann er
  auch eine Kennung nennen, die in `elemente` nicht steht (weitere Zeilen der Einstellungen).
- `fokus_bewegen` (`POST /api/v1/ansicht/fokus`, `{"richtung": "links|rechts|hoch|runter"}`, Rolle `steuern`): der
  Ersatz fuer die Pfeile der Fernbedienung. Die App waehlt den Nachbarn ueber die Rahmen (wie eine Fokus-Engine: in der
  Richtung, quer ueberlappende zuerst) und bittet um den Fokus; liegt im Fenster nichts in der Richtung, das naechste
  Element nach der Reihenfolge (die Liste rollt hin). Antwort: `richtung`, `vorher`, `fokus`, `bewegt`, `weg`
  (`fokuswunsch`, `rahmen`, `reihenfolge`), `fokus_rahmen`, `hinweis`. tvOS entscheidet selbst: nimmt es den Wunsch
  nicht an, ist `bewegt` false und der `hinweis` sagt es. Versuch 24.11.2026: `UIFocusSystem.requestFocusUpdate(to:)`
  auf ein einzelnes Element nimmt tvOS nicht an; der Wechsel geht ueber den FocusState des Elements. Bekannte Grenze:
  Elemente ausserhalb des Fensters, die die Liste noch nicht erzeugt hat, und die Knoepfe der Titelleiste ("Fertig").
  Echte Tasten sind das nicht; die gibt es nur von aussen (Cockpit mit `--pyatv`).
- `taste_druecken` auf tvOS: `leertaste`, `links`, `rechts`, `i` (in der Wiedergabe) und `escape` (Karte, Liste,
  Wiedergabe beenden, sonst ein Schritt zurueck); `hoch`, `runter`, `f`, `s`, `a` 409 `nicht_unterstuetzt`.

    curl -H "$T" -D - -o ansicht.png "$U/ansicht/bild?max_breite=800&max_hoehe=600"     # X-Ansicht-Link: {{Schema}}://titel/tit-7

## Filter, Altersfreigabe und Einrichtungshinweise

| Werkzeug | Stufe / Rolle | Was |
|---|---|---|
| `mediathek_filter_setzen` | interaktion / steuern | wie die Filterleiste: `art`, `genre` (Q-ID oder Name, "" = alle), `jahr_von`/`jahr_bis` (0 = ohne), `sortierung` (`name`, `jahr`, `hinzugefuegt`, `laufzeit`, mit `-` absteigend; "" = Katalog), `suche`. Falsche Werte 400 (`jahr_zahl`, `jahr_reihenfolge`, `sortierung_wert`) |
| `altersfreigabe_lesen` | lesen | `stufe` (null = aus), `ohne_fsk_zeigen`, `pin_gesetzt`, `metadaten`, `mit_fsk`, `frei`, `ausgeblendet`, `entsperrt`, `pin_gesperrt_s` |
| `altersfreigabe_setzen` | interaktion / verwalten | mit `pin`: `stufe`, `aus`, `ohne_fsk_zeigen`, `neue_pin`; mit `titel_id` den gesperrten Titel fuer diesen Start freigeben. 403 `pin_falsch`, 429 `pin_gesperrt`, 400 `pin_noetig` |
| `anzeige_anpassung_lesen` | lesen | `hinweise[]` (`id`, `zustand` erledigt/offen/unbekannt, `fehlt` bildrate/dynamik, `nicht_mehr_fragen`, `spaeter`), `anpassen_erlaubt` (tvOS `isDisplayCriteriaMatchingEnabled`, sonst null), `hdr_moeglich`, `hdr_aktiv`, `karte`, `erledigt` |
| `einrichtungshinweis_bestaetigen` | interaktion | `id` (`inhalt_anpassen`, `hdr_ausgabe`), `aktion`: `zeigen` (409 `hinweis_erledigt`, wenn nicht offen), `spaeter`, `pruefen`, `nicht_mehr_fragen`, `wieder_fragen`. Unbekannte id 404 `hinweis_unbekannt` |

Die Einstellung des Geraets selbst ("Inhalt anpassen") kann keine App setzen; das Werkzeug bedient nur die Karte.
Im Testbetrieb (`-steuerung-port`/`-token`) erscheint die Karte nicht von sich aus, sonst verdeckte sie jede
automatische Bedienung; `-einrichtung-hinweise an` erzwingt sie (EinrichtungTests). Wiedergaben ueber die Steuerung
warten nie auf die Karte. Ablauf und Gruende: offen.md, Entschieden, Engine-Sitzung 6.

Genre-Familien (Server-main 72589c5): die Filterleiste zeigt Familien (`genre:krimi`, `genre:science-fiction`, …) mit
Namen in der Sprache der App; `genre:sonstiges` steht zuletzt, hat `art: klappe` und `details` "zugeklappt, n Titel"
bzw. "aufgeklappt, …". `aktivieren genre:sonstiges` klappt die Einzelgenres auf (`genre:<Q-ID>`), filtert aber nicht.
`mediathek_filter_setzen genre` nimmt eine Familien-ID, eine Q-ID oder einen Namen (Familie oder Genre).

## Merkliste, Hintergrundbild, Fluessigkeit

| Werkzeug | Stufe / Rolle | Was |
|---|---|---|
| `merkliste_lesen` | lesen | `verfuegbar` (Server hat die Merkliste), `stand` (`da`, `nicht_da`, `unbekannt`), `eintraege[]` (`titel_id`, `titel`, `jahr`; juengste zuerst, ohne die von der Altersfreigabe ausgeblendeten), `ausgeblendet`, `meldung` |
| `merkliste_setzen` | interaktion / steuern | `titel_id`, `gemerkt` (true/false), idempotent. Server ohne Merkliste 409 `keine_merkliste`; unbekannter Titel 404 vom Server |

Elemente in `ansicht_lesen`:

- Mediathek: Reihe `merkliste:<titel_id>` (art `eintrag`) nach Weiterschauen; `aktivieren` oeffnet den Titel.
- Detailseite und Wiedergabe: `merken` (art `schalter`, `details` "gemerkt"/"nicht gemerkt"); `aktivieren merken`
  schaltet um. Nur, wenn der Server eine Merkliste hat (sonst fehlen Herz und Reihe).
- Detailseite: `hintergrund` (art `bild`, `details` "da (B×H px)", "keins" bei 404, "laedt"); tvOS am Ende der
  Wiedergabe ebenso.
- `top_shelf_lesen`: zweite Reihe `merkliste` (Kennungen `merkliste:<titel_id>`).

`diagnose_lesen` hat unter `oberflaeche` die Ruckler beim Rollen der Mediathek: `gesamt` (seit dem Start) und
`letzter` (letzter Rollvorgang) mit `sekunden`, `takte`, `verpasst`, `verpasst_je_sekunde`, `laengster_ruckler_ms`,
`ruckler`, `ruckelzeit_ms_je_s`; dazu `rollvorgaenge`, `rollt`, `takt_hz`. Das HUD zeigt dieselben Zahlen als Zeile
OBERFLÄCHE, sobald einmal gerollt wurde. Die Merkliste kann der Beispielserver seit c6e8e76 (Demo-Server).
`werkzeuge/merkliste-attrappe.py` vor dem Demo-Server liefert Hintergrundbilder fuer tit-2002 und tit-2005 (der
Demo-Katalog hat keine) und spielt mit `--ohne-merkliste` einen Server ohne Merkliste.

## Nicht verfuegbare Titel

Fehlt die Datei eines Titels (Abbild verschoben oder geloescht, Quelle offline, wird gerade kopiert), nennt der Server
ihn mit `verfuegbar: false` und `verfuegbar_grund` (`abbild_fehlt`, `wird_kopiert`, `quelle_nicht_erreichbar`). Die
App zeigt den Grund kurz auf der Kachel ("Abbild fehlt", "Wird kopiert", "Quelle weg"), in Zeile und Folge, und auf der
Detailseite ausfuehrlich (Element `nicht_verfuegbar`, `details` der Code). Abspielen fragt den Stream dann gar nicht
erst an: `wiedergabe_starten` antwortet 409 `titel_nicht_verfuegbar` mit dem Grund als Anzeige. Ebenso, wenn das
Aushandeln jede Fassung mit `quelle_offline` ablehnt oder der Stream `404 datei_fehlt` meldet (die Engine wiederholt
einen 404 nicht). Vorher laedt die Detailseite den Titel neu; ist er wieder da, spielt er. Kennung, Fortschritt und
Merkliste bleiben in jedem Fall.

Einstellungen ▸ "Nicht abspielbar (n)" (`nicht_abspielbar_oeffnen`, Bildschirm `nicht_abspielbar`) listet sie
(`GET /titel?verfuegbar=false`, 100 je Seite), nach Grund gezaehlt.

| Werkzeug | Stufe / Rolle | Was |
|---|---|---|
| `nicht_verfuegbar_lesen` | lesen | REST der App `GET /nicht-verfuegbar`: `stand` (`unbekannt`, `da`, `fehler`), `anzahl` (aus `gesamt`), `filter` (false: Server kennt `?verfuegbar=` nicht, dann nur die der ersten Seite), `je_grund` (Code: Anzahl), `eintraege[]` (`titel_id`, `titel`, `jahr`, `grund`, `text` wie auf dem Bildschirm), `weitere`, `ausgeblendet` (ueber der Altersfreigabe), `meldung` |

Probe: `werkzeuge/verfuegbarkeit-pruefen.py` gegen die Umwandeln-Attrappe (`/attrappe/weg`, `/attrappe/da`).

## DVDs umwandeln, Auftraege

Ohne MPEG-2-Decoder (Apple TV, iPhone, iPad) waehlt die App bei DVDs die Fassung "umgewandelt" (H.264, `rolle
umwandlung`, `herkunft umwandler`, `abgeleitet_von` die DVD) vor dem Original; der Mac behaelt das Original, wenn er
MPEG-2 kann. Eine Probe (`nur_sekunden`, unter 90 % der Dauer) zaehlt nicht. Gibt es noch keine Umwandlung und
schlaegt der Server `video_umwandeln` vor, zeigt die Detailseite die Karte "Diese DVD muss fuer dieses Geraet einmal
umgewandelt werden"; `wiedergabe_starten` antwortet dann 409 `umwandlung_noetig` (Anzeige wie die Karte) und oeffnet
die Detailseite.

| Werkzeug | Stufe / Rolle | Was |
|---|---|---|
| `auftraege_lesen` | lesen | `stand` (`da`, `nicht_unterstuetzt`, `kein_zugriff`, `fehler`, `unbekannt`), `eintraege[]` (`auftrag_id`, `art`, `art_text`, `status`, `stand` als Text, `eigen`, `titel_id`, `titel`, `datei_id`, `fortschritt`, `platz`, `restzeit`, `meldung`, `meldung_code`, `ergebnis_datei_id`, `probe`, `wiederholbar`, `einzelheiten[]` als Text, etwa "Dauer 1:35:38 statt 1:35:40"); mit `titel_id` dazu `umwandeln`: `noetig`, `datei_id`, `auftrag`, `spielt_danach`, `darf_anlegen` bzw. `umgewandelt`, `kann_mpeg2` |
| `auftrag_anlegen` | interaktion / steuern | nur `video_umwandeln`: `titel_id`, optional `datei_id` (sonst die DVD des Titels), nie `nur_sekunden`; braucht am Server das Recht `pflegen` (sonst 403 `kein_zugriff`); merkt den Auftrag als eigenen, die Fassung spielt nach dem Fertigwerden von selbst |
| `auftrag_abbrechen` | interaktion / steuern | `auftrag_id`; nur eigene (sonst 403 `nicht_eigen`), wartende oder laufende (sonst 409 `schon_beendet`) |
| `auftrag_wiederholen` | interaktion / steuern | `auftrag_id` eines Auftrags mit `fehler` oder `abgebrochen` (auch fremde): `POST /auftraege/{id}/wiederholen` am Server (Recht `pflegen`, sonst 403). 201 legt einen neuen wartenden Auftrag mit denselben Angaben an, 200 nennt den schon offenen; sonst 409 `auftrag_nicht_wiederholbar`. Der neue zaehlt als eigener, der alte bleibt in der Liste |
| `auftraege_anlegen` | interaktion / steuern | Stapel `video_umwandeln` (`POST /auftraege/stapel`, Recht `pflegen`): genau eines von `titel_ids` (hoechstens 500) und `serie_id` (mit `staffel` nur diese Staffel); liefert `neu`, `text` ("3 Auftraege angelegt, 1 lief schon"), `eintraege` wie `auftraege_lesen` und `abgelehnt` (`titel_id`, `grund`, `grund_code`, etwa `schon_umgewandelt`, `video_umwandeln_nur_dvd`). Neu angelegte zaehlen als eigene. Fehler 400 `staffel_ohne_serie`, `stapel_titel_oder_serie`, 404 `serie_unbekannt` |
| `umzuwandeln_lesen` | lesen | DVDs, die fuer dieses Geraet noch umgewandelt werden muessen (`GET /titel?umwandlung=moeglich`): `anzahl` (aus `gesamt`) und `titel` (erste Seite, 100: `titel_id`, `titel`, `jahr`, bei Folgen `serie_id`, `staffel`, `folge`); auf dem Mac (MPEG-2) `anzahl` 0 |
| `dvds_einreihen` | interaktion / steuern | Alle DVDs fuer dieses Geraet (Server und REST der App `POST /auftraege/einreihen`, Grenze 500): `probe` (Standard `true`) liefert nur die Vorschau des Servers, `probe: false` legt an (Recht `pflegen`, neue zaehlen als eigene). Antwort wie der Server: `neu`, `filme`, `folgen`, `stunden`, `dauer`, `moeglich`, `uebrig`, `titel[]`, `abgelehnt[]`, `uebersprungen[]` (`titel`, `grund_code` wie `schon_umgewandelt`, `auftrag_offen`, `abbild_fehlt`, `gleiche_datei`, mit `folgen`), `meldung`/`meldung_code` (`einreihung_probe`). 403 ohne `pflegen` |
| `auftraege_uebersicht` | lesen | Server `GET /auftraege/uebersicht` (REST der App: `GET /umwandler/uebersicht`): `anzahl` je Status, `video` (Zaehler der Umwandlungen), `nachtfenster`, `nachtfenster_offen`, `naechster_start`, `wartet_auf` (`nachtfenster`, `gleichzeitig`, `tagesgrenze`), `heute_begonnen`, `je_tag`, `gleichzeitig`, `film_sekunden`, `geschwindigkeit` und `gemessen` (am Server gemessen), `restzeit`, `fertig_etwa`, `laeuft_seit` (Beginn der am laengsten laufenden Umwandlung) und `naechster_fertig` (voraussichtliches Ende der naechsten; beide nur, solange eine laeuft, Server-Sitzung 22), `belegt`, `belegt_video`, `platz_geschaetzt`, `frei[]` (`quelle_id`, `frei`), `meldung`/`meldung_code`, `zeilen` wie auf dem Bildschirm; seit Server-Sitzung 33 `umwandler[]` (`name`, `programm`, `zuletzt`, `arten`, `fehlt`: Umwandler der letzten 15 Minuten) und `hinweis`, wenn einem Umwandler ein Werkzeug fehlt (ffmpeg; Kennung `umwandler_ohne_werkzeug` in der Warteschlange) |
| `umwandler_einstellungen_lesen` | lesen | `GET /einstellungen` des Servers (REST der App: `GET /umwandler/einstellungen`, weil `/einstellungen` die der App sind): `umwandlung_nachtfenster` ("HH:MM-HH:MM" oder null), `umwandlung_reihenfolge` (`weiterschauen`, `angelegt`), `umwandlung_gleichzeitig`, `umwandlung_je_tag` (null = ohne Grenze; den alten Namen `umwandlungen_je_tag` nimmt die Steuerung seit Engine-Sitzung 22 nicht mehr an, 400). Braucht das Recht `verwalten` (sonst 403 `kein_zugriff`) |
| `umwandler_einstellungen_setzen` | interaktion / steuern | `PATCH /einstellungen` des Servers (REST der App: `PATCH /umwandler/einstellungen`) mit denselben Feldern (fehlend = bleibt, null = loeschen); Recht `verwalten`. Gilt am Server fuer alle Geraete ab dem naechsten Auftrag |

Elemente in `ansicht_lesen`:

- Detailseite: `umwandeln` (die Karte), `umwandeln_stand` (Text; `details` platz, restzeit, fortschritt, code),
  `umwandeln_spielt_danach`, mit Recht `pflegen` der Knopf `umwandeln_anlegen`, sonst `umwandeln_hinweis` (an den
  Verwalter) und `umwandeln_rechte`.
- Einstellungen: `auftraege` oeffnet die Auftragsliste (Bildschirm `auftraege`, auch `ansicht_navigieren bildschirm
  auftraege`; `zurueck` schliesst erst die Liste). Dort je Auftrag `auftrag:<id>` und bei eigenen wartenden oder
  laufenden `auftrag_abbrechen:<id>` (fragt nach, Knopf `auftrag_abbrechen_ja`). Ohne MPEG-2 steht oben
  `umzuwandeln` ("DVDs, die fuer dieses Geraet umgewandelt werden muessen (n)") mit je DVD `umzuwandeln:<titel>`;
  aktivieren oeffnet ihre Detailseite.
- Einstellungen > Auftraege, von oben: Abschnitt "Warteschlange" (`umwandler_uebersicht`, Zeilen
  `umwandler_uebersicht:<n>`: Zaehler, naechster Start, "Umwandlung laeuft seit", "Naechste fertig etwa", Restzeit,
  Nachtfenster, Tagesgrenze, Platz; alle 30 s neu),
  die DVDs zum Umwandeln mit dem Knopf `dvds_einreihen` ("Alle DVDs fuer dieses Geraet umwandeln …", nur mit
  `pflegen`), dann "Umwandler" (`umwandler_einstellungen`) mit `umwandler_nachtfenster` (Schalter "Nur nachts
  umwandeln", an = 23:00-06:30), `umwandler_fenster_von`, `umwandler_fenster_bis` (halbe Stunden),
  `umwandler_reihenfolge`, `umwandler_gleichzeitig`, `umwandler_je_tag`; jede Aenderung sofort `PATCH /einstellungen`.
  Ohne `verwalten` dieselben Werte nur lesend aus der Uebersicht. Darunter die Auftragsliste. Die Einstellungen stehen
  unter den DVDs, weil tvOS in Listen nur sichtbare Zeilen fokussiert.
- Blatt "Alle DVDs umwandeln" (nach `dvds_einreihen`): Vorschau (`einreihen_zeile:<n>`: Anzahl, Filmstunden,
  Schaetzung der Rechenzeit, Nachtfenster/Tagesgrenze, Rest), `einreihen_bestaetigen` ("n DVD-Titel umwandeln lassen"),
  "Nicht dabei" je Grund `einreihen_uebersprungen:<code>`, `einreihen_einzeln` (einzeln zeigen), `einreihen_abbrechen`;
  nach dem Anlegen `einreihen_ergebnis` in der Liste.
- Serienansicht: je Staffel mit Folgen-DVDs (`umwandlung: moeglich`) und Recht `pflegen` der Knopf
  `staffel_umwandeln:<n>` ("Staffel fuer dieses Geraet umwandeln (n DVDs)"; in der Oberflaeche mit Rueckfrage, Knopf
  `staffel_umwandeln_ja`; aktivieren ueber die Steuerung legt ohne Rueckfrage an), danach `staffel_umwandeln_stand:<n>`
  mit dem Ergebnis. Angelegt wird mit `serie_id` und `staffel` (der Server nimmt alle Folgen der Staffel); kennt er
  die Serie nicht (404), gehen die geladenen Folgen als `titel_ids`.

**Fehlgeschlagene Auftraege (Engine 11).** Die Zeile nennt die Meldung lesbar ueber `meldung_code` (etwa
`ergebnis_unstimmig`: "Die Selbstpruefung des Ergebnisses fand 3 Befunde", darunter hoechstens drei Einzelheiten aus
`meldung_werte.einzelheiten`; `platz_knapp`, `dvd_unlesbar`). Mit Recht `pflegen` steht bei `fehler` und `abgebrochen`
der Knopf "Wiederholen"; er legt den Auftrag ueber den Server neu an (siehe `auftrag_wiederholen`). Probe:
`POST /attrappe/fehler` an der Umwandeln-Attrappe, UI-Test `testFehlgeschlageneWiederholen`.

**Vorschaubilder (Server-Sitzung 22).** Hat ein DVD-Titel kein Poster, legt der Server nach einem Auftrag `vorschaubild`
ein Bild aus dem Film als Poster-Rueckfall ab; die App holt es wie jedes Poster. Weil die Kachel vorher "kein Bild"
gemerkt hat (Platte 6 h, dazu der HTTP-Zwischenspeicher), holt sie es neu, sobald ein Auftrag `vorschaubild` des
Titels in der Auftragsliste `fertig` wird oder Titelliste bzw. Detailseite erstmals einen `poster`-Pfad nennen (Zaehler
"erneuert" im Mediathek-`hinweis`, Element `poster` der Detailseite mit dem Stand). Anlegen kann die App sie nicht;
das bleibt beim Server (`vorschaubilder: true` beim Einreihen). Probe: `werkzeuge/vorschaubild-pruefen.py --sim <udid>`
gegen die Attrappe (`/attrappe/ohne-poster`, `/attrappe/vorschaubild`).

**Poster mit Herkunft und Bildnachweis (Server-Sitzung 60, Engine 39).** Der Server nennt je Titel `poster_herkunft`
(`abgleich`, `serie`, `vorschaubild`, `kandidat`; offene Liste) und in der Detailansicht `poster_nachweis` (Quelle,
Seite, Lizenz, Urheber). Bei `kandidat` und `vorschaubild` ist das Bild kein Plakat: die App zeigt es ganz (eingepasst,
freigestellte Bilder auf heller Platte) und meldet die gezeigte Flaeche in `ansicht_lesen` (`poster`,
`poster_eingepasst`). Unbekannte Werte und Antworten ohne das Feld gelten als Plakat. Wechselt die Herkunft eines
Titels, fragt die App das Bild neu an (If-None-Match). Der Bildnachweis steht als Text auf der Detailseite und, beim
Bild des Kandidaten, in der Zuordnung; die App oeffnet die Seite nicht und fragt Commons nie selbst. Test:
`PosterHerkunftTests` (tvOS, iOS) gegen den Demo-Server mit `DEMO_POSTER_HERKUNFT=1` (Port 8788; der Beispielserver
nennt die Felder seit 220baa8, die Attrappe davor ist gestrichen). `vorschaubild` kennt der Beispielserver nicht.

Die App fragt nach, statt auf Ereignisse zu warten: alle 5 s, solange ein Auftrag wartet oder laeuft, sonst alle 30 s.
Die Top Shelf bleibt unveraendert. Der Beispielserver kennt per REST kein `/auftraege` (Stand `nicht_unterstuetzt`);
`werkzeuge/umwandeln-attrappe.py` vor dem Demo-Server spielt DVD, Vorschlag, Warteschlange und Umwandlung
(`--schritt`, `--nachtfenster`, `--halten`, `--ohne-pflegen`, `--umgewandelt`, `--umgewandelt-datei`), dazu Folgen-DVDs
(`--dvd-serie`, `--dvd-staffel`, Standard Hafenamt Lindholm Staffel 1) mit dem Filter `umwandlung` und `POST
/auftraege/stapel`.

`diagnose_lesen` nennt dazu:

- `fassungswahl`: die Zeile der Wahl ("Aushandeln: dat-995 umwandlung voll sdr, Originalrate, Ort ort-1073").
- `displayedAspect`: Anzeige-Seitenverhaeltnis nach der PAR-Anhaengung des gezeigten Bildes, etwa "16:9".
- `pixelAspect`: PAR des Formats ("64:45"), aus Matroska DisplayWidth/DisplayHeight (DisplayUnit 0 bis 3), sonst aus
  der VUI, sonst aus `technik.video.anzeige_breite`/`anzeige_hoehe` des Servers (Zusatz " (Server)"; nur wenn
  Container und VUI nichts sagen, etwa ein DVD-Abbild). Die Detailseite zeigt das Seitenverhaeltnis der Fassung
  ("16:9 · angezeigt 1024 × 576") in der Technik und hinter der Spur.
- `audioBroken` und `audioDuplicate`: verworfene Tonrahmen (AC-3 abgeschnitten oder ohne Sync, doppelter
  Zeitstempel).
- `haenger`: wie oft der Takt bei "playing" 5 s stand; die Engine setzt dann 1 s weiter neu auf.
- `restarts` und `restartReasons`: Neustarts mit Anlass, etwa "Sprung 1800.0 s" oder "Ton-Ausgabe automatisch
  geleert …".

## Profile

Profile gehoeren dem Server (`GET /profile`, aktives aus `GET /ich`), die Wahl dem Geraet (`PATCH /ich` mit
`profil_id`). `profil_lesen` (`GET /api/v1/profil`) liefert `stand` (`da`, `nicht_unterstuetzt` bei einem Server ohne
`/profile`, `unbekannt`, `fehler`), `profile[]` (`profil_id`, `name`, `farbe`, `symbol`, `fsk`, `pin`, `standard`,
`aktiv`), `aktiv`, `karte` (Karte "Wer schaut?" offen), `gewaehlt` und `wechsel`. `profil_waehlen`
(`PUT /api/v1/profil`) mit `profil_id` (und `pin`, wenn das Profil eine hat; der Server prueft: `403 pin_falsch`, nach
5 Fehlversuchen `429 pin_gesperrt`) oder mit `karte: true` (Karte zeigen). Server ohne Profile: `409 keine_profile`.

- **Beim Start** mit mehr als einem Profil die Karte "Wer schaut?" (`bildschirm: profilwahl`, Elemente
  `profil:<id>`, aktivierbar; ein Profil mit PIN fragt sie auf der Karte ab, ueber die Steuerung `profil_waehlen` mit
  `pin`). Vor Einrichtungs- und Wiederherstellen-Karte; mit Testargumenten (`-server`, `-titel`, `-steuerung-port`) nur mit `-profilwahl an`, `-profilwahl aus` laesst sie immer weg. Menue bzw. Esc behaelt das
  aktive Profil. Einstellungen: `profil_aktiv`, `profil_wechseln`.
- **Nach einem Wechsel** leert die App Titelliste, Weiterschauen und Merkliste und laedt sie neu. Eine offene
  Detailseite geht zurueck in die Mediathek, eine gemerkte unterbrochene Wiedergabe faellt weg. Der
  Katalog-Zwischenspeicher auf der Platte gilt je Profil (sonst stuende nach dem Wechsel kurz der Katalog eines
  anderen da). Die Top Shelf heisst dann "Weiterschauen · <Profil>".
- **Altersfreigabe:** die des Profils filtert und sperrt der Server (`403 altersfreigabe`); die des Geraets gilt
  zusaetzlich, die strengere gewinnt. Vor dem Abspielen prueft die App den Titel auch selbst gegen die Grenze des
  Profils. `altersfreigabe_lesen` meldet `profil` und `profil_fsk`.
- Das Geraet behaelt sein Profil ueber einen Neustart (der Server merkt sich die Wahl je Geraet; die App merkt die
  letzte Wahl je Server fuer den Fokus der Karte).

## Naechste Folge, Zustand wiederherstellen, Touchflaeche

| Werkzeug | Stufe / Rolle | Was |
|---|---|---|
| `naechste_folge_lesen` | lesen | `an` (Einstellung), `titel_id` (laufende Folge), `kandidat` (`titel_id`, `name` "S01E02 · Folgentitel") oder `null` mit `grund` (`film`, `letzte_der_staffel`, `letzte_der_serie`, `ausgeblendet`, `unbekannt`), `karte` (`titel_id`, `name`, `rest_s`) oder `null`, `abgebrochen`, `wartezeit_s` (10) |
| `naechste_folge_steuern` | interaktion / steuern | `aktion` `jetzt` oder `abbrechen`; ohne Karte 409 `keine_karte`, andere Aktion 400 |

Ablauf: Beim Start einer Folge sucht die App die Folge direkt danach in derselben Staffel. Endet die Wiedergabe, zeigt
sie die Karte "Naechste Folge in 10 s" (Poster, "Jetzt abspielen" mit Fokus, "Abbrechen"; tvOS auch die Menue-Taste)
und startet nach 10 s von selbst. Keine Karte nach der letzten Folge einer Staffel oder der Serie, bei Filmen, bei von
der Altersfreigabe ausgeblendeten Folgen, bei laufendem oder eben (5 s) ausgeloestem Schlummer und wenn
`app.naechste_folge` aus ist (Einstellung "Naechste Folge automatisch", Standard an; `einstellungen_setzen`,
`aktivieren app.naechste_folge`).

Elemente in `ansicht_lesen` (Wiedergabe):

- `kopf_unterzeile` (art `text`, "Serie · S01E02") bei Folgen mit Folgentitel; `titel` ist dann der Folgentitel. In der
  Oberflaeche traegt der Kopf der Bedienleiste die Kennung `wiedergabe_titel`.
- `naechste_folge` (art `karte`, `text` Folgenname, `details` "startet in n s"), `naechste_folge_jetzt`,
  `naechste_folge_abbrechen` (knopf; `aktivieren` wie der Knopf).
- tvOS: `touchflaeche` (art `text`: "spult" bei laufender Wiedergabe ohne Leiste, "Kapitel" bei offener Kapitelleiste,
  sonst "aus"; `details` "zuletzt klick+", "zuletzt halten+ 1:10", "zuletzt kapitel-"), waehrend des Haltens
  `spul_vorschau` (`text` Zielzeit, `details` "vor, 120 s je s").

Touchflaeche (tvOS): Klick oder Wischen rechts/links +/- Spulschritt (`app.spulschritt`, Standard 10 s), ohne die
Bedienleiste zu holen; Halten (ab 0,5 s) spult beschleunigt (30, 60, 120, 240, 480 s je s, alle 1,5 s doppelt) mit
Vorschau der Zielzeit, Loslassen springt. Mit offener Kapitelleiste springen Klick, Wischen und Halten ein Kapitel
weiter bzw. zurueck (zurueck: Anfang des laufenden Kapitels, wenn mehr als 3 s hinein); hoch laesst die Leiste offen.

Zustand wiederherstellen: Die App schreibt Pfad und laufende Wiedergabe nach `Caches/Katalog/zustand.json` (Pfad bei
jeder Aenderung, Wiedergabe alle 5 s und beim Wechsel in den Hintergrund). Nach einem Neustart oeffnet sie die letzte
Ansicht; war eine Wiedergabe unterbrochen (ab 5 s, vor 95 %, hoechstens 14 Tage alt), zeigt sie die Karte
"Weiterschauen bei 1:23:45?". `bildschirm` ist dann `wiederherstellen` mit den Elementen `wiederherstellen` (karte),
`wiederherstellen_fortsetzen` und `wiederherstellen_mediathek` (knopf). `diagnose_lesen` hat `wiederherstellung`
(`automatisch`, `gespeichert_pfad`, `gespeicherte_wiedergabe`, `wiederhergestellt`, `karte`). Startargument
`-wiederherstellen an|aus`; ohne Argument aus, wenn die App mit Testargumenten (`-server`, `-titel`,
`-steuerung-port`) startet. Pruefung: `werkzeuge/wiederherstellen-pruefen.py` (Beenden und Neustart per simctl).

## Deep Links

`{{Schema}}` steht fuer das URL-Schema der App: der Produktname klein (Build-Einstellung `PRODUKT_URL_SCHEMA` =
`$(PRODUKT_NAME:lower)` in project.yml, ueber `CFBundleURLTypes` in der Info.plist, im Code `Produkt.urlSchema`).
Der Produktname ist Arbeitstitel; Clients lesen das Schema aus `einstellungen_lesen` (`app.url_schema`, nur lesen)
oder aus dem `link` von `ansicht_bild`. Ein Link wirkt gleich, ob
ihn das System bringt (Top Shelf, `xcrun simctl openurl`, andere Apps) oder `link_oeffnen` (`POST /api/v1/link`,
Antwort wie `ansicht_lesen`). Aufbau in `FilmhortSteuerung/Sources/FilmhortSteuerung/AnsichtLink.swift`.

| Link | wohin |
|---|---|
| `{{Schema}}://auswahl`, `://server`, `://einstellungen`, `://wiedergabe` | Bildschirm wie `ansicht_navigieren` `bildschirm` |
| `{{Schema}}://mediathek[?suche=<text>]` | Mediathek (ohne `suche`: alle Titel) |
| `{{Schema}}://serie/<schluessel>` | Serie mit Folgen (`ser-…` wie in `ansicht_lesen`) |
| `{{Schema}}://titel/<titel_id>` | Detailseite |
| `{{Schema}}://abspielen/<titel_id>[?datei=<datei_id>][&position=<s>]` | Wiedergabe vom Server; ohne `position` ab dem Stand von `GET /fortschritt/{titel}` (wenn nicht gesehen), Zurueck fuehrt zur Detailseite |

Fremde Schemata und unbekannte Ziele ergeben 400 `ungueltige_anfrage`. In der Wiedergabe vom Server nennt `ansicht_bild`
den `abspielen`-Link mit der aktuellen Stelle, damit ein Client genau dorthin zurueckkommt.

**Mehrere Server (Stufe B):** `titel`, `serie` und `abspielen` tragen `&server=<server_id>` (bzw. `?server=`), sobald
der eingetragene Server eine Kennung hat: Top Shelf, `ansicht_bild` und `ansicht_lesen` schreiben ihn mit. Gehoert der
Link zu einem anderen gekoppelten Server, schaltet die App vorher um (wie `server_umschalten`). Laeuft gerade eine
Wiedergabe, fragt sie erst ("Zu <Server> wechseln? Der Link gehört zu einem anderen Server. Die Wiedergabe endet."):
`link_oeffnen` antwortet dann mit der Ansicht `wiedergabe` und den Elementen `link_rueckfrage` (Karte, `details`
`<server_id> · <link>`), `link_wechseln` und `link_abbrechen` (beide mit `ansicht_navigieren` `aktivieren`; Wechseln
beendet die Wiedergabe, ihr Stand geht noch an den alten Server, und oeffnet den Link). Ein Link auf einen Server, der
hier nicht gekoppelt ist, ergibt 404 `nicht_gefunden`. Ohne `server` gilt der eingetragene Server (aeltere Links und
Top-Shelf-Schnappschuesse bleiben gueltig); andere Ziele (`mediathek`, `einstellungen` …) tragen nie einen Server.
`xcrun simctl openurl` zeigt im Simulator erst die Systemfrage "In „<App>“ öffnen?"; fuer Tests deshalb `link_oeffnen`.

`wiedergabe_starten` nimmt `adresse` (Datei, URL, Blu-ray-Ordner, .mpls; relative Pfade liegen im
Dokumente-Ordner der App), `playlist` (Warteschlange, laeuft beim Ende weiter) oder
`titel_id`/`datei_id` vom gekoppelten Server. Die Antwort kommt erst, wenn Startposition, Tonspur und
Autoplay gewirkt haben. Die Mac-App ist sandboxed: Beliebige Pfade scheitern mit
`datei_nicht_lesbar` (errno 1). Moeglich sind HTTP und Dateien, die einmal ueber den Dialog gewaehlt
wurden.

## Wiedergabe-Komfort

Werkzeuge fuer die laufende Wiedergabe. Ohne Wiedergabe: 409 `nichts_offen`.

| Werkzeug | Route | Was |
|---|---|---|
| `wiedergabe_versatz_lesen` / `_setzen` | GET/PATCH `/wiedergabe/versatz` | `ton_ms`, `untertitel_ms`: −5000 bis 5000, Raster 10 ms (gerundet). Positiv = spaeter. Gemerkt je Fassung (`fassung`, `gespeichert`) |
| `untertitel_darstellung_lesen` / `_setzen` | GET/PATCH `/untertitel/darstellung` | `groesse` 0,5–2, `farbe` (#RRGGBB oder Name), `hintergrund` keiner/halb/voll, `position` unten/oben, `bildgroesse` 0,5–1,5 (PGS/VobSub). `"system"` nimmt den Wert der Ebene darunter, `dauerhaft` schreibt die Einstellung |
| `wiedergabe_geschwindigkeit` | POST | `rate` 0,75 bis 2, Tonhoehe bleibt (Zeitstreckung des Renderers) |
| `kapitel_auflisten`, `wiedergabe_steuern` `springen` | | Kapitel mit `start`/`ende`; `einblenden: ["kapitel"]` zeigt die Kapitelleiste |
| `schlummer_lesen` / `_setzen` | GET/POST `/schlummer` | genau eins: `minuten` (1–600; die letzten 10 s wird der Ton leiser), `bis` `kapitelende`/`titelende` (Titelende startet nichts aus der Warteschlange), `aus` |
| `bild_im_bild_lesen` / `_setzen` | GET/PATCH `/bildimbild` | iOS und macOS: `an`, `automatisch` (iOS: Start beim Wechsel zum Home-Bildschirm). 409 `nicht_moeglich`, solange kein Video bereit ist; tvOS und Geraete ohne Bild-in-Bild 501 `nicht_unterstuetzt` |
| `top_shelf_lesen` | GET `/topshelf` | tvOS: Schnappschuss der Top Shelf (Eintraege aus Weiterschauen, Poster als Datei, Links); sonst 422 |

Versatz: Die Engine verschiebt die Zeitstempel der Tonpakete (kein Umrechnen der Abtastrate) und den
Nachschlagezeitpunkt der Untertitel. Ein neuer Tonversatz springt an die aktuelle Stelle (die Puffer sind schon
gefuellt). Nach einem Sprung mit positivem Tonversatz liest die Engine ab Ziel minus Versatz, damit der Ton am Ziel
lueckenlos anschliesst (Bilder davor werden dekodiert, nicht gezeigt; `diagnose_lesen` `audioStart`).

Gemerkt wird lokal (`app.versatz`, je Fassung, hoechstens 500 Eintraege) und bei Fassungen vom Server dort
(`GET`/`PUT /api/v1/dateien/{datei_id}/versatz`, gilt fuer alle Geraete wie der Fortschritt):
- Beim Start liest die App den Wert des Servers vor dem lokalen. Hat der Server keinen (`geaendert_am` fehlt), der
  lokale aber einen, schreibt sie den lokalen hinauf.
- Jede Aenderung geht eine halbe Sekunde nach der letzten per `PUT` an den Server (Regler fluten ihn nicht).
- Ein Server ohne die Route (404 `pfad_unbekannt`, etwa vor 968fa43) wird je Adresse nicht mehr gefragt; der Versatz
  bleibt lokal. `wiedergabe_versatz_lesen` nennt das in `am_server` (true: liegt am Server, false: nur lokal).
- Pruefung: Vollstaendigkeitslauf (Wert am Demo-Server, Wert eines anderen Geraets gilt beim naechsten Start,
  Zuruecksetzen auch am Server) und `werkzeuge/versatz-alt-pruefen.py` (Vermittler vor dem Demo-Server, der die
  Route mit 404 ablehnt).

Untertitel-Darstellung in drei Ebenen: System (Bedienungshilfen, `MACaptionAppearance`) < Einstellung
(`app.untertitel_groesse`, `_farbe`, `_hintergrund`, `_position`, `_bildgroesse`) < laufende Wiedergabe. Die Antwort
nennt je Feld den wirksamen Wert und seine `quelle`.

Bild-in-Bild: `AVPictureInPictureController` mit der `AVSampleBufferDisplayLayer` der Engine. Das kleine Fenster zeigt
nur das Video (ohne Untertitel-Ebene); die Bewegungsglaettung ruht solange (`glaettung_lesen` nennt "ruht waehrend
Bild-in-Bild"). Der Knopf im Fenster fuehrt in die App zurueck (macOS: Fenster nach vorn). iOS spielt im Hintergrund
nur mit Bild-in-Bild weiter (`UIBackgroundModes` audio), sonst haelt die App nach einer Sekunde an. Der iOS-Simulator
kann kein Bild-in-Bild (`unterstuetzt: false`); geprueft wird gegen die Mac-App mit `werkzeuge/bildimbild-pruefen.py`.

Top Shelf (tvOS): Die App schreibt nach jedem Laden von Weiterschauen einen Schnappschuss in den App-Group-Container
(`$(APP_GRUPPE)`, Ordner `TopShelf`, `weiterschauen.json` und die Poster aus dem Zwischenspeicher). Die Erweiterung
`TopShelf-tvOS` liest nur diese Datei, ohne Netz und ohne Token. Tippen fuehrt ueber `{{Schema}}://abspielen/<titel_id>`
(Abspielen) bzw. `{{Schema}}://titel/<titel_id>` (Anzeigen) in die App. Pruefung: `werkzeuge/topshelf-pruefen.py`.

## Bilduntertitel vom Server

Spuren mit PGS oder VobSub, die die Engine nicht selbst dekodiert, holt die App als Bilder vom Server (Erweiterung
`untertitel_bilder`, `GET /dateien/{id}/untertitel/{spur}?format=bilder` und je Eintrag das PNG). Sie stehen in
`spuren_auflisten` und in der Spurliste der Wiedergabe wie die eigenen, mit `details` "Bild (VobSub, Server)" bzw. "Bild
(PGS, Server)" (Oberflaeche: "vom Server") und werden mit `untertitel_waehlen` (`spur`, `sprache`) gewaehlt.

- **Wann:** beim Oeffnen einer Fassung vom Server fragt die App einmal `GET /dateien/{id}/untertitel` und nimmt die
  Spuren, deren `angeboten` `bilder` enthaelt und die die Engine nicht zeigt: eine eigene Spur gleicher Nummer, die die
  Engine nicht dekodiert (MKV mit zlib-gepackter Spur), wird ersetzt und behaelt ihre Nummer; Spuren, die die Engine gar
  nicht sieht (DVD-/Blu-ray-Abbild, M2TS, sobald der Server sie anbietet), bekommen Nummern ab 10000 (10000 + Spur des
  Servers). Zeigt die Engine schon eine eigene Bildspur gleicher Art und Sprache, bleibt es bei ihr. Eine umgewandelte
  DVD ohne eigene Untertitel bekommt die Spuren des Originals (`abgeleitet_von`).
- **Pi-schonend:** Zeitplan erst bei der Wahl der Spur, hoechstens zwei Bildanfragen gleichzeitig, vorgeladen werden das
  sichtbare und die naechsten vier Bilder, der Zwischenspeicher haelt hoechstens zwoelf; ein Bild, das zweimal
  scheitert, wird nicht mehr geholt.
- **Darstellung:** eigene Ebene ueber dem Video, das PNG an `x`, `y` im Raum `aufloesung` auf das Bildrechteck skaliert
  (wie PGS der Engine, `app.untertitel_bildgroesse` gilt), Zeit der Engine (Sekunden ab Dateibeginn), Untertitelversatz
  wirkt sofort. Eine als `erzwungen` gekennzeichnete Server-Spur waehlt die App ohne Untertitelsprache wie die eigenen
  erzwungenen; die Engine kann je Eintrag nur Erzwungenes zeigen (`selectSubtitleTrack(_:forcedOnly:)`), die App nutzt
  das nicht von selbst (es hiesse den Zeitplan bei jeder Wiedergabe laden).
- **`diagnose_lesen`:** `subtitleSource` ("eigener Dekoder", "Server-Bilder"), `serverSubtitles` (`zeitplan`
  wartet/laedt/bereit/fehler, `eintraege`, `erzwungene`, `bilderGeladen`, `bytes`, `imFlug`, `hoechstensImFlug`,
  `zwischenspeicher`, `verpasst`, `fehler`), `subtitleImage` (Rechteck im Raum des Stroms). Das HUD hat die Zeile
  UNTERTITEL mit Quelle und Zahlen; die HUD-Werte (`hud`) `untertitel_quelle`, `untertitel_bilder_geladen`,
  `untertitel_bilder_im_flug_max`, `untertitel_bilder_verpasst`.
- **Pruefen:** `werkzeuge/bilder-quellen-attrappe.py` vor dem Demo-Server (Spur 3 VobSub, Spur 4 PGS erzwungen,
  `--verzoegerung MS`, `GET /attrappe/stand` zaehlt Zeitplaene, Bilder und wie viele gleichzeitig), UI-Test
  `BildUntertitelTests` (iOS), Engine-Tests `ServerBildUntertitelTests`.

## Untertiteldateien vom Server

Untertiteldateien neben dem Film (`Film (2001).de.srt`, `.en.forced.ass`, `.Deutsch.sdh.vtt`) nennt der Server seit
Sitzung 40 (8051ceb, Pruefpunkt S72) als eigene Spuren ab 10001: in `GET /dateien/{id}/untertitel` mit `datei`,
Sprache, `erzwungen` und `sdh` aus dem Namen, im Aushandeln in `Angebot.untertitel` mit Weg `webvtt` oder `datei`. Die
App spielt kein HLS und nimmt sie deshalb selbst als Textspur (`App/Gemeinsam/UntertitelDateien.swift`, Engine
`ServerTextSpur`).

- **Spurnummer:** die des Servers (10001, 10002 …), damit `untertitel_waehlen` und die Befehle des Servers
  (`untertitel_spur`) dieselbe Nummer meinen. Die Dateien kommen vor den Bildspuren in die Liste; eine Bildspur mit der
  Server-Nummer 1 (10000 + 1) weicht dann auf die naechste freie Nummer aus.
- **Woher:** die Liste `GET /dateien/{id}/untertitel`, die die App beim Oeffnen ohnehin fuer die Bildspuren holt (keine
  Anfrage mehr), dazu die Dateien aus dem Angebot, die dort fehlen (Liste gescheitert, aelterer Server).
- **Abruf:** `format=webvtt`, wenn die Spur es anbietet (der Server wandelt SRT und ASS/SSA und kodiert nach UTF-8 um),
  sonst `format=roh` fuer SRT und WebVTT (Weg `datei`: die App meldet `srt`, nicht `webvtt`). ASS im Original liest die
  Engine nicht; so eine Datei fehlt nur, wenn der Server sie nicht als WebVTT anbietet. Geholt wird erst bei der Wahl,
  einmal je Oeffnen; nach einem Fehler beim naechsten Waehlen erneut.
- **Darstellung:** die vorhandene Text-Ebene wie bei SRT in MKV (Stil minimal: Auszeichnung, Cue-Einstellungen und
  `NOTE`/`STYLE` fallen weg, Zeilenumbrueche bleiben, Entitaeten aufgeloest), Zeit der Engine (Sekunden ab Dateibeginn),
  Untertitelversatz und Darstellung (`untertitel_darstellung_*`) wie dort.
- **Vorgabe** wie bei eingebetteten Spuren: ohne Untertitelsprache eine erzwungene Spur (die des Mediums zuerst, dann
  eine erzwungene Datei in der Tonsprache, sonst die erste erzwungene); mit Untertitelsprache die ganze Spur dieser
  Sprache vor einer erzwungenen (Spuren des Mediums, dann Dateien, dann Bilder vom Server). Die Sprache des Nutzers
  gilt jetzt auch, wenn die Engine beim Oeffnen schon eine erzwungene Spur gewaehlt hatte (vorher blieb es dann bei ihr).
- **Steuerung:** `spuren_auflisten` nennt je Untertitelspur `quelle` (`container`, `server_bilder`, `datei`),
  `erzwungen`, `sdh` und bei Dateien `datei`; `details` "Datei (SRT, Server) · erzwungen · SDH" (Oberflaeche
  "Untertiteldatei (SRT) vom Server · für Hörgeschädigte"). `untertitel_waehlen` mit `sprache`: Standardspur, dann nicht
  erzwungene, dann Reihenfolge.
- **`diagnose_lesen`:** `subtitleSource` "Datei vom Server", `serverSubtitleFile` (`zustand` wartet/laedt/bereit/fehler,
  `cues`, `bytes`, `anfragen`, `format` webvtt/roh).

## Untertitel erkennen (Server ab ad55d70)

Bildspuren (PGS, VobSub) einer Datei kann der Umwandler des Servers mit tesseract als Text lesen (Auftrag
`untertitel_erkennen`, Server-Sitzung 46, docs/umwandler.md 11 im Server-Repo). Das Ergebnis legt der Server als
`<datei>.<sprache>.ocr.vtt` neben die Datei; es erscheint wie jede Untertiteldatei als Spur ab 10001 (Abschnitt
davor). Die App (`App/Gemeinsam/Texterkennung.swift`):

- **Detailseite:** je Bildspur einer Datei (nicht eines Abbilds oder einer Playlist: dafuer nimmt der Server keinen
  Auftrag an) und nur mit dem Recht `pflegen` ein Knopf "Untertitel erkennen: Deutsch · VobSub · Spur 3"
  (`erkennen:<datei>:<spur>`). Danach Stand wie beim Umwandeln (`erkennen_stand:<datei>:<spur>`: Platz, "Bild n von
  m", Fortschritt `erkennen_fortschritt:…`, Restzeit, Fehler mit Meldung in der Sprache der App und `erkennen_code:…`
  mit dem Code), fertig "Erkannt: als Untertitel „Deutsch (erkannt)“ wählbar (Spur 10001)". Solange ein Auftrag der
  Spur offen ist, gibt es keinen Knopf; legt die Steuerung trotzdem einen an, liefert der Server denselben (200).
  Nach einem Fehler heisst der Knopf "Untertitel erneut erkennen".
- **tesseract fehlt:** wartet der Auftrag und nennt `GET /auftraege/uebersicht` keinen Umwandler mit der Art, aber
  einen mit `fehlt: ["tesseract"]`, steht darunter, was zu tun ist (`erkennen_hinweis:<datei>:<spur>`: tesseract auf dem
  Rechner des Umwandlers installieren, der Auftrag beginnt danach von selbst). Die Warteschlange in Einstellungen >
  Auftraege sagt dasselbe ohne den Teil "Abspielen geht; Ton, DVDs …", der nur fuer ein fehlendes ffmpeg stimmt.
- **Erkannt:** am Dateinamen (`ocr`, `ocr-2` … vor `.vtt`); der Server hat dafuer kein eigenes Feld und nennt die
  Bildspur nicht, aus der sie stammt. Die Detailseite ordnet eine erkannte Spur der Bildspur gleicher Sprache zu.
  Spurwahl: Detail "Untertiteldatei (WEBVTT) vom Server · erkannt (Texterkennung, kann Lesefehler enthalten)"; HUD
  Zeile UNTERTITEL "· erkannt", Wert `untertitel_erkannt`; `spuren_auflisten` `erkannt: true`, `details` "Datei (WEBVTT,
  Server) · erkannt". Der Textweg der Engine (WebVTT) ist derselbe wie fuer jede Untertiteldatei.
- **Vorgabe nach Sprache:** eine erkannte Spur nur, wenn keine andere Spur dieser Sprache spielt (die Bildspur bleibt
  die Referenz; der Server setzt sie im HLS auch nie als Standard).
- **Pi-schonend:** die Liste `GET /dateien/{id}/untertitel` holt die Detailseite nur fuer Dateien mit Bildspur und nur
  mit `pflegen`, hoechstens einmal je Minute und nach einem fertigen Auftrag; nachgefragt wird nur, solange ein
  Auftrag der Datei offen ist (alle 5 s, die Uebersicht hoechstens alle 30 s).
- **Steuerung:** `auftrag_anlegen` mit `art: "untertitel_erkennen"`, `datei_id`, `spur` und optional `sprache` (ohne
  `spur` 400 `ungueltige_anfrage` von der App; Codes des Servers `spur_unbekannt`, `spur_kein_bild`,
  `untertitel_erkennen_nur_datei`, `sprachcode` kommen mit Text in der Sprache der App). `auftraege_lesen` nennt bei der
  Art `spur` und `sprache`; `ansicht_lesen` auf der Detailseite die Elemente oben mit `details` (Spur, Format, Auftrag,
  Status, Platz, Fortschritt, Code, `erkannt 10001 <datei>`); `ansicht_navigieren aktivieren erkennen:<datei>:<spur>`
  legt an wie der Knopf.
- **Attrappe:** `werkzeuge/bilder-quellen-attrappe.py` (tit-2001 mit Bildspuren 3 und 4, Ablauf in vier Schritten,
  `/attrappe/ohne-tesseract`, `/attrappe/erkennen-fehler`); UI-Tests `ErkennenTests` (iOS, tvOS).
- **Direktwiedergabe:** MKV mit Untertiteldatei; MP4 spielt die Engine nicht (kein MP4-Demuxer, die App meldet `mp4` nicht
  als Container), dort bleibt es beim Aushandeln einer anderen Fassung.
- **Pruefen:** `werkzeuge/untertiteldateien-attrappe.py` vor dem Demo-Server (vier Dateien je Datei-ID: SRT, erzwungene
  SRT, ASS mit SDH, WebVTT nur im Original; Aushandeln wie der Server; `--ohne-liste` bzw. `{"ohne_liste": true}` an
  `/attrappe/zuruecksetzen`), `werkzeuge/untertiteldateien-pruefen.py [--sim <udid>]` (24 Pruefungen), Engine-Tests
  `ServerTextUntertitelTests`, Steuerung `untertitelDateien`.

## Einstellungen und Sprache

`einstellungen_lesen` (`GET /api/v1/einstellungen`) nennt alle Einstellungen mit Typ und Beschreibung,
`einstellungen_setzen` (`PATCH`, Rolle verwalten) aendert sie; die Einstellungsseite der App zeigt dieselben Werte.

| Name | Typ | Werte |
|---|---|---|
| `app.autoplay` | boolean | nach dem Oeffnen sofort abspielen |
| `app.spulschritt` | integer | 1 bis 120 s |
| `app.audiosprache` | string | ISO 639-2/B (`ger`, `eng`, `fre` …); `de`, `deu`, `de-AT` werden zu `ger`. Leer = Systemsprache (die Beschreibung nennt sie, etwa "jetzt ger"); sie geht als `sprachen` ins Aushandeln und waehlt die Tonspur |
| `app.untertitelsprache` | string | ISO 639-2/B; leer = aus (erzwungene zeigt die Engine trotzdem); `system` = Untertitel in der Systemsprache, aber nur, wenn der gewaehlte Ton eine andere Sprache hat |
| `app.startseite` | string | `weiterschauen` (alles, oben die Reihe Weiterschauen), `filme`, `serien`: Filter der Mediathek beim Start |
| `app.diagnose` | boolean | Zahlen der Engine in der Wiedergabe einblenden (Element `diagnose`) und `DIAGNOSE`-Zeilen ins Log, wie `-diagnose` |
| `app.ton_pcm` | boolean | Dolby Digital (AC-3, E-AC-3) selbst dekodieren und LPCM ausgeben, zum Hoervergleich; gilt ab dem naechsten Oeffnen, wie `-ton-pcm`. In `einstellungen_lesen` wie in der App nur mit `app.diagnose` oder wenn an; setzen geht immer. `diagnose_lesen` nennt unter `ton_pcm` `aktiv`, `quelle` (`einstellung`, `startargument`, `umgebung` fuer `ENGINE_TONWEG=pcm`, `aus`) und die drei Schalter einzeln, `audioFormat` das gerade Laufende; der Text von `zustand_lesen` haengt "Dolby Digital selbst dekodiert" an (die Form des Zustands ist die des Protokolls) |
| `app.ton_aus` | boolean | nur Debug und Release-Test: Testbetrieb ohne Ton (kein Audio-Renderer am Synchronizer, keine AudioQueue, kein Zugriff aufs Tonsystem; das Bild laeuft an der Uhr des Synchronizers), fuer Messlaeufe auf einem Geraet mit kaputtem Tonsystem. Gilt sofort (setzt an der Stelle neu auf) und bis zum Ende der App, nicht gespeichert; wie `-ton aus`. `diagnose_lesen` nennt unter `ton_aus` `testbetrieb`, `quelle` (`startargument`, `einstellung`, `umgebung` fuer `ENGINE_TON_AUS=1`, `aus`) und `text`, `tonAus` "Ton aus (Testbetrieb)"; das HUD zeigt die Zeile unter TON. Im Release-Build gibt es die Einstellung nicht |
| `app.glaettung` | string | nur lesen; setzen mit `glaettung_setzen` |
| `app.altersfreigabe`, `app.altersfreigabe_ohne_fsk` | integer/boolean | nur lesen; setzen nur mit `altersfreigabe_setzen` und PIN (`einstellungen_setzen` gibt 409 `nur_per_werkzeug`) |
| `app.untertitel_groesse`, `_farbe`, `_hintergrund`, `_position`, `_bildgroesse` | string/number | Untertitel-Darstellung (Ebene Einstellung, siehe "Wiedergabe-Komfort"); leer = System |
| `app.url_schema` | string | nur lesen: Schema der Deep Links (`{{Schema}}`, siehe "Deep Links") |
| `dienste.kanal` | string | nur lesen: `appstore` (alle Ziele seit Cinevia 1.0) |
| `dienste.feedback` | boolean | nur lesen: Feedback & Support eingebaut (macOS, iOS; tvOS `false`) |
| `dienste.update` | boolean | nur lesen: immer `false` (Updates über den App Store) |
| `dienste.update_ergebnis` | string | nur lesen: immer leer |
| `dienste.lizenz` | string | nur lesen: `kauf_vorab` (Kauf im App Store, kein In-App-Kauf) |

Setzen einer `dienste.*`-Einstellung gibt 409 `nur_lesen`.

Fruehere Staende mit ISO 639-2/T (`deu`) werden beim Start auf 639-2/B umgesetzt. Im UI-Test laesst sich jede
Einstellung als Startargument der UserDefaults setzen (`-app.startseite serien`).

**Meldungen des Servers:** Texte, die der Server erzeugt (Fehler-`detail`, Gruende beim Aushandeln, Pruefliste,
gleiche Filme, Belege), tragen einen Meldungscode mit Werten (Server-Repo `protokoll/meldungen.md`). Die App
uebersetzt sie nach dem Code aus `App/Gemeinsam/Meldungen.xcstrings` (Deutsch mit Umlauten, Englisch; erzeugt und
geprueft mit `werkzeuge/meldungen.py` aus `Meldung.swift` des Servers), setzt die Werte ein, uebersetzt
Teilmeldungen (`name_code`) zuerst und haengt in der Pruefliste das Vertrauen an. Unbekannter Code: der Text des
Servers. In `ansicht_lesen` stehen diese Texte in der Sprache der App (wie alle Texte der Oberflaeche);
Fehlermeldungen der Werkzeuge bleiben die deutschen des Servers.

**Sprache der Antworten:** Kennungen (`id` in `ansicht_lesen`, `name` der Einstellungen, Fehler-`code`) sind
sprachunabhaengig. Texte, die die Oberflaeche selbst anzeigt (`details` einer Kachel, Zustand eines Speicherorts,
Zuordnung, Restzeiten), kommen in der Sprache der App (Systemsprache: Deutsch oder Englisch). Feste Texte der
Steuerung (Knopfnamen in `ansicht_lesen`, Beschreibungen der Werkzeuge und Einstellungen, Fehlermeldungen der Werkzeuge,
Audit, Logs) bleiben deutsch: Sie sind Teil der dokumentierten Schnittstelle (Golden-Test des Katalogs). Wer
auswertet, nimmt die Kennungen.

## Server-Weg

Ist die App mit einem Mediathek-Server gekoppelt, nimmt sie auch ueber ihn Befehle an. Ablauf nach
`filmhort/protokoll/openapi.yaml`:

1. **Anmelden = Kopplung.** `server_verbinden` (Adresse, Fingerabdruck aus Bonjour `_filmhort._tcp`
   oder beim ersten Kontakt gemerkt), dann `server_koppeln` ohne Code: `POST /pairing` mit
   `PairingAnfrage` (Name, Art, Plattform, Faehigkeiten aus der Engine). Der Server zeigt einen Code,
   `server_koppeln` mit `code` bestaetigt. Ergebnis: `geraet_id` und Geraete-Token (im
   Schluesselbund). Ein `POST /geraete` gibt es im Protokoll nicht (offen.md).
2. **Faehigkeiten** bei jedem Verbinden per `PATCH /geraete/{id}` (`GeraetAenderung`), damit ein
   App-Update mit neuen Codecs (DTS, PGS) beim Server ankommt.
3. **SSE** `GET /ereignisse?typen=geraet.befehl` mit Geraete-Token. Solange sie offen ist, gilt das
   Geraet beim Server als verbunden. Bricht sie ab: neuer Versuch nach 1, 2, 4, 8, 16, dann alle 30 s,
   mit `Last-Event-ID`. 401/403/404 (Token widerrufen, Geraet geloescht) beenden den Weg
   (`abgelehnt`), ohne weitere Versuche.
4. **Befehle** aus `geraet.befehl` laufen ueber denselben Katalog wie die direkte Steuerung, mit dem
   Zugang "Mediathek-Server" (Rolle `steuern`, im Audit als Weg `server`). `befehl: "starten"`
   (WiedergabeStart) wird zu `wiedergabe_starten` (titel_id, datei_id, position, audio_spur,
   audio_sprache), danach `untertitel_waehlen` (spur oder sprache). Ein `Steuerbefehl` geht an
   `wiedergabe_steuern`. Was die Rolle nicht erlaubt, scheitert wie bei der direkten Steuerung.
5. **Zustand** per `PUT /geraete/{id}/zustand`: sofort bei einem Statuswechsel und nach jedem
   Befehl, sonst hoechstens einmal je Sekunde (geprueft alle 250 ms).

Im Hintergrund: SSE zu, dann der letzte Zustand. Ein anderer Client bekommt danach vom Server sofort
409 `geraet_nicht_erreichbar`. `server_trennen` beendet den Weg und loescht das Token. Den Stand zeigt die Einstellungsseite unter
"Mediathek-Server" (Status, letzter Befehl, letzter Fehler).

Getestet gegen einen Mock-Server im Paket (`Tests/…/MockMediathek.swift`, HTTPS mit selbst
signiertem Zertifikat). Gegen den Pi-Server (08.11.2026) gehen Kopplung, Katalog, Stream und die
SSE-Verbindung; die `/geraete`-Routen fehlen dort noch (Liste in offen.md). Scheitert
`PATCH /geraete/{id}` mit 404, laeuft der Weg weiter; abgelehnt wird nur ueber die SSE (401/403/404).

## Server weg und wieder da

Scheitert eine Anfrage an der Verbindung (abgelehnt, Zeitueberschreitung, abgerissen; nicht: Abbruch), gilt der Server
als getrennt (`FilmhortSteuerung/Server/ServerErreichbarkeit.swift`). Solange weist der `MediathekClient` gewoehnliche
Anfragen an ihn sofort ab (502 `server_nicht_erreichbar`, ohne Netz), nur der `VerbindungsWaechter` der App
(`App/Gemeinsam/Verbindung.swift`) probt im Abstand 2, 4, 8, 16, 32, 60 s (danach alle 60 s). So gibt es keine
Anfrageschleifen. Geprobt wird mit `GET /gesundheit` ohne Token (leicht fuer den Pi: kein Katalog, keine Last-Messung),
wenn der Server es kann: `filmhort-server` ab 0.2.0 laut `GET /server` (`software`), sonst die erste Probe; antwortet
sie 404, merkt sich die App den Server und probt ihn mit `GET /server` (aeltere Server, Demo-Server vor fe2d144).
`verbindung_lesen` nennt den Weg (`probe`, `probenweg`, `proben_je_weg`), das Diagnose-HUD die Zeile
"Verbindung verbunden · Probe /gesundheit". Die App zeigt die stille Leiste "Server nicht erreichbar, versuche es wieder" (Element
`verbindung-leiste`, nicht waehrend der Wiedergabe); Mediathek, Detailseite, Weiterschauen und Merkliste kommen aus dem
Zwischenspeicher (`Caches/Katalog/antworten/<Server>/`), eine Verbindungsmeldung erscheint nicht, solange Eintraege da
sind. Kommt eine Probe durch: Leiste weg, Katalog, Weiterschauen, Merkliste und die offene Detailseite frisch,
Fortschritt nachgemeldet (`FortschrittMelder.ausstehend`, aeltester zuerst, in UserDefaults, uebersteht einen Neustart).
Ein Kaltstart ohne Server zeigt den letzten Stand mit Leiste.

Die Wiedergabe puffert: die Engine verbindet den Stream bis 60 s neu (Abstaende 1, 2, 4, 8, 16 s, jede Anfrage hoechstens
10 s, dieselbe Range; `CineviaEngine/.../IO/NetzWiederverbindung.swift`) und spielt an derselben Stelle weiter. Danach
die Meldung mit "Erneut versuchen" (Element `erneut_versuchen`): probt und startet an der letzten Stelle neu. 404 und
Zertifikatsfehler wiederholt sie nicht.

| Werkzeug | Stufe / Rolle | Was |
|---|---|---|
| `verbindung_lesen` | lesen | `GET /verbindung`: `zustand` (`verbunden`, `getrennt`, `pruefe`), `server`, `seit`, `letzter_fehler` (etwa "Verbindung abgelehnt (-1004)"), `versuche`, `naechster_versuch`/`_in`, `abstaende`, `unterbrechungen`, `rueckkehr`, `letzte_dauer`, `abgewiesen` (ohne Netz abgewiesene Anfragen), `fortschritt_ausstehend`, `fortschritt_nachgemeldet`, `wiedergabe` (`verbindet`, `versuche`, `wiederverbunden`, `aufgegeben`, `letzter_fehler`), `probe` (`/gesundheit` oder `/server`), `probenweg` (`unbekannt`, `gesundheit`, `server`), `proben_je_weg`, `deprecation` (Deprecation-Kopf des Servers je Methode und Pfad mit `anzahl`, `kopf`, `zuletzt`). `pruefen: true` probt sofort (verbunden: eine Probe, die eine Trennung bemerkt; getrennt: die naechste Probe vorziehen) |

Startargumente (nur Debug): `-verbindung-abstand F` (Abstaende mal F, Tests 0.25), `-wiederverbinden-frist S` (statt
60 s). Probe: `werkzeuge/verbindung-attrappe.py` (Port zu/auf, `art=reset`, lange Datei gedrosselt) und
`werkzeuge/verbindung-pruefen.py` (31 Pruefungen, mit `--probe gesundheit|server` zwei mehr: Weg und Proben ohne
Token; Attrappe `--gesundheit ja|nein`), UI-Test `VerbindungTests` (tvOS, iOS).

**Deprecation-Kopf.** Benutzt eine Anfrage einen alten Namen, antwortet der Server ab Protokoll 1.0.0-rc.1 mit
`Deprecation` (etwa `umwandlungen_je_tag` statt `umwandlung_je_tag`). Der `MediathekClient` zaehlt ihn je Methode und
Pfad (`FilmhortSteuerung/Server/Veraltet.swift`); `verbindung_lesen` (`deprecation`) und der Diagnose-Anhang nennen
die Zahl. Sie bleibt 0, weil die App die neuen Namen schickt; `umwandler_einstellungen_setzen` nimmt den alten Namen
bis 1.0.0 als Alias an und schickt den neuen.

## Datei in Bewegung, Neustart mit Ansage

**Datei in Bewegung** (Auftrag Engine 26, Punkt 2; Server ab 1f8de26, `App/Gemeinsam/Bewegung.swift`,
`CineviaEngine/.../IO/DateiBewegung.swift`). Wird eine Datei am Server waehrend der Wiedergabe verschoben oder
umbenannt, antworten Stream, Kapitel, Untertitel und Disc-Inhalt `503 datei_in_bewegung` mit `Retry-After` (und
`detail_werte.sekunden`), bis das Einlesen geklaert hat, wo sie liegt. Die Engine wartet die genannte Zeit (1 bis 120 s
je Versuch, zusammen hoechstens 5 Minuten, `-bewegung-frist <s>` zum Pruefen) und liest denselben Bereich erneut; die
Wiedergabe haelt die Stelle, zeigt statt "Puffere …" den Hinweis "Datei wird verschoben … weiter in n s" (Kennung
`datei_in_bewegung`, auch ohne Bedienleiste) und spielt danach mit derselben `dat-` weiter. Kapitel und die Liste der
Untertitel warten genauso (ueber `detail_werte.sekunden`; den Kopf reicht der Client nicht durch). Kommt danach `404`,
ist die Datei endgueltig weg: die Wiedergabe schliesst, ueber der Mediathek steht kurz "„Titel“: Die Datei ist am Server
nicht mehr da." (Kennung `datei_weg`), Kachel und Detailseite holen sich den Grund neu. Nach der Frist bleibt die
Wiedergabe mit "Die Datei wird am Server noch verschoben." und "Erneut versuchen" stehen. HLS spielt die App nicht.

    curl -H "$T" $U/verbindung | jq .bewegung
    # {"wartet":true,"datei":"dat-2001","antworten":1,"naechster_versuch_in":7.4,"frist":300,
    #  "weiter":0,"weg":0,"aufgegeben":0,"wege":{"stream":1},"letzter_ausgang":null,…}

`ansicht_lesen` in der Wiedergabe nennt waehrenddessen das Element `datei_in_bewegung` (statt `puffert`). Pruefung:
`werkzeuge/verbindung-attrappe.py --lange-datei … --drossel 16000` (`POST /bewegen?datei=…&sekunden=8&danach=weiter|weg`)
mit `werkzeuge/bewegung-pruefen.py` (Wiedergabe, ohne Kopf, beim Oeffnen, Kapitel, endgueltig weg, Aufgeben), UI-Test
`BewegungTests`.

**Zuordnung von anderen Geraeten** (Engine 32, `App/Gemeinsam/Zuordnung.swift`, `ZuordnungsNachzug`). Auf
`zuordnung.geaendert` (`titel_id`, `status`; vom Server bei jeder Aenderung der Identitaet, auch durch den Abgleich)
sammelt die App 0,8 s, laedt dann geoeffnete Titel und ihre Pruefliste neu, laesst Poster und Hintergrund des Titels
neu laden (Cache abgelaufen, bedingt mit If-None-Match) und laedt die Mediathek und Suche neu, auf Ereignisse
hoechstens alle 10 s (bei eigenen Aenderungen sofort). Eine Aenderung von aussen verwirft "Rueckgaengig" fuer diesen
Titel. `diagnose_lesen` nennt unter `zuordnung` die Zahl der Ereignisse, Laeufe, Mediathek-Ladevorgaenge und die
zuletzt nachgezogenen Titel.

**Neustart mit Ansage** (Punkt 3; Server-Sitzung 42, Erweiterung `neustart_ankuendigung`,
`App/Gemeinsam/Neustart.swift`). Vor jedem Neustart schickt der Server `server.neustart_angekuendigt` (`sekunden`: 10,
mit laufendem Stream 30) an jeden Ereignisstrom, auch an spaet geoeffnete mit der Restzeit; scheitert das Einspielen,
`server.neustart_abgesagt`. Die App nimmt die Ereignisse aus dem Strom des Server-Wegs (Filter
`geraet.befehl,server.,zuordnung.geaendert`; kein zweiter Strom zum Pi); ohne Geraete-Konto (Token von Hand, Tests) haelt
sie einen eigenen Strom mit `typen=server.,zuordnung.geaendert`, aber nur, wenn `GET /server` die Erweiterung nennt. Ueber der Mediathek und ueber der Wiedergabe steht
"Server startet in n s neu" (Kennung `neustart_angekuendigt`), nach der Zeit "Server startet neu …" statt der Leiste
"Server nicht erreichbar"; die Engine wartet waehrenddessen bis 5 Minuten statt 60 s auf den Server und liest danach
denselben Bereich weiter. Gibt sie doch auf (oder nimmt der neue Server die alte Adresse nicht), oeffnet die App den
Titel nach der Rueckkehr einmal von selbst an derselben Stelle. Danach kurz "Der Server läuft wieder." (`neustart_fertig`)
bzw. nach einer Absage "Der Server startet doch nicht neu." (`neustart_abgesagt`).

    curl -H "$T" $U/verbindung | jq .neustart
    # {"zustand":"angekuendigt","in_sekunden":21.4,"um":"…","version":"0.3.1","grund":"aktualisierung",
    #  "text":"Server startet in 22 s neu","strom":"geraet","frist_wiedergabe":330,"angekuendigt":1,"abgesagt":0,"wieder_da":0}

Einspielen aus der App: laeuft eine Wiedergabe, wartet der Server bis zu 10 Minuten (`schritt` `warten`, `wartet_bis`;
die Seite zeigt "Wartet auf das Ende der Wiedergabe (bis 20:25) …") und gibt dann auf (`grund` `stream_laeuft`), weitere
Versuche bekommen `409 stream_laeuft`. Erst dann bietet die Seite "Trotz laufender Wiedergabe einspielen …" an
(`aktualisierung_trotz_stream`), und nur nach der Rueckfrage "Trotzdem einspielen" (`aktualisierung_trotz_bestaetigen`)
schickt sie `trotz_stream: true`. Ueber die Steuerung: `server_aktualisierung_einspielen` mit `version` und
`trotz_stream`; `server_aktualisierung_lesen` nennt `wartet_bis`, `neustart_um` und `stream_rueckfrage`. Pruefung:
`werkzeuge/aktualisierung-attrappe.py --port 8787 --ziel http://127.0.0.1:8790 --schritt 1 --neustart 6 --ansage 8
--warten 5` (`POST /attrappe/stream?laeuft=ja`, `--absage`) mit `werkzeuge/neustart-pruefen.py`, UI-Test `NeustartTests`.

**Energie** (Punkt 4, `App/Gemeinsam/Energie.swift`, `CineviaEngine/.../Glaettung/StromVerlauf.swift`):
`diagnose_lesen` nennt unter `strom` (mit Glaettung auch unter `glaettung_zahlen.strom`) den Stand jetzt (`jetzt`:
Akku, Netz, Stromsparmodus, Thermik), den auf diesem Geraet gelernten Verbrauch (`verbrauch.mit`/`ohne` in Prozent je
Minute mit gemessenen Minuten, `gilt` ab 15 Minuten je Lage), den Verbrauch dieser App-Sitzung (`lauf`), die Reichweite
(`reichweite`: Minuten mit und ohne Glaettung, Rest des Films, `ruht`), die Abschnitte gleicher Lage, die Thermik ueber
die Zeit und die letzten 120 Proben (`verlauf`, alle 30 s und bei jedem Wechsel). Messlauf: `werkzeuge/strom-pruefen.py`
(docs/geraetetest.md, Lauf AP, Teil Energie).

## Server-Stand, Sicherung, Quellen

Einstellungen ▸ "Server-Stand …" (`server_stand_oeffnen`, Bildschirm `server_stand`, `App/Gemeinsam/ServerSeite.swift`):
Version, Protokoll, Last als Ampel (ruhig; belastet ab iowait 20 %, Load je Kern 1 oder Katalog 1,5 s; ueberlastet ab
iowait 40 %, Load je Kern 2 oder Katalog 3 s; Werte aus `GET /server` `last`), App-Version; Sicherung (`sicherung_taeglich`
Schalter und Uhrzeit in halben Stunden, `sicherung_letzte`, `sicherung_naechste` aus `naechste_sicherung` des Servers ab
e84cdbf, nur lesend), nur mit dem Recht verwalten sichtbar und aenderbar; Quellen
(`GET /quellen`, je Quelle `GET /quellen/{id}`) mit Dateien, Erreichbarkeit, zuletzt eingelesen und verwaisten Sidecars.
Aufraeumen (Recht pflegen): "Aufraeumen: Vorschau" (`aufraeumen_vorschau:<quelle>`, `?probe=1`, aendert nichts), danach
"Aufraeumen …" (`aufraeumen:<quelle>`) mit Bestaetigung (`aufraeumen_bestaetigen`). Ausfuehren geht nur auf dem
Bildschirm; `aktivieren aufraeumen:<quelle>` antwortet 409 `bestaetigung_noetig`. "Jetzt einlesen"
(`quelle_scannen:<quelle>`, nur auf dem Bildschirm) mit dem Schalter "Mit Pruefsummen" (`quelle_pruefsummen:<quelle>`,
auch ueber die Steuerung; Server 0.3.0, wie die Web-Verwaltung): danach rechnet der Server SHA-256 je Video und Abbild,
Fortschritt nach Bytes (`scan_fortschritt:<quelle>`, Text mit GB), ausserhalb des Nachtfensters fuer Umwandlungen wartet
er (`scan_nachtfenster:<quelle>`, Meldung `scan_pruefsummen_wartet`). "Einlesen abbrechen" (`quelle_scan_abbrechen:<quelle>`,
`DELETE /auftraege/{id}`, auch ueber die Steuerung: haelt nur Arbeit an, schon gerechnete Summen bleiben). Die Dateiliste
zeigt die ersten acht Zeichen der Summe ("SHA-256 1a2b3c4d…"), `quellen_lesen` die ganze (`sha256`), dazu je Quelle
`mit_pruefsummen` und am Scan `pruefsummen`, `rechnet_pruefsummen`, `wartet_auf_nachtfenster`, `werte`. Die Detailseite
zeigt bei Blu-rays mit mehreren Blickwinkeln die Zeile "Winkel" ("2 Winkel", `technik.playlist.winkel`). Einstellungen ▸ "Ueber" zeigt App- und
Serverversion (`ueber_app_version`, `ueber_server_version`).

**Links der Quelle (Auftrag Engine 41; Server ab 1d90169, `Quelle.links`):** nennt der Server fuer eine Quelle
symbolische Links, steht im Kopf der Quelle die Zahl ("25 Links, alle verfolgt" bzw. "4 Links, 2 nicht verfolgt", dann
als Warnung; `links:<quelle>`), und "Links anzeigen" (`quelle_links:<quelle>`, auch ueber die Steuerung, laedt nichts
nach) klappt je Link eine Zeile auf (`link:<quelle>:<n>`): Pfad → Ziel, darunter Art · "verfolgt" oder "nicht
verfolgt: Grund" (`ausserhalb`, `gesperrt`, `fremder_eigentuemer`, `schleife`, `ziel_fehlt`; einen Grund, den die App
nicht kennt, mit seinem Code). Das Ziel nennt der Server nur mit Recht `pflegen` oder `verwalten`. `quellen_lesen`
nennt je Quelle immer alle Links (`links` mit `pfad`, `ziel`, `art`, `verfolgt`, `grund`, `text`; dazu `links_text`,
`links_nicht_verfolgt`, `links_offen`), auch wenn die Liste auf dem Bildschirm zu ist. Server ohne `links`: nichts
davon erscheint.

**Wer den Pfad aendert (Auftrag Engine 41):** `diagnose_lesen.steuerung.pfad_protokoll` nennt die letzten 40
Aenderungen des Navigationspfads mit `zeit`, `von` (`app` = Bedienung, Steuerung, Wiederherstellung; `stapel` = der
NavigationStack schrieb seinen Stand zurueck, etwa Zurueck mit der Menue-Taste), `stelle` (bis zu drei Aufrufer aus dem
Aufrufstapel, als Symbolnamen), `alt` und `neu`. `pfad_nachgesetzt` zaehlt weiter, wie oft `ansicht_navigieren
titel_id` die Detailseite neu setzen musste (erwartet 0). `diagnose_lesen.lebenslauf` nennt je Ereignis `speicher_mb`
(Fussabdruck des Prozesses), auch im Satz "voriger Lauf endete … Speicherwarnung, … Speicher 812 MB".

**Aeltere und fremde Server (Faehigkeiten, Auftrag Engine 23; Checkliste Protokoll 1.0.0 Abschnitt 4):** Befunde
(`quelle_befunde:<quelle>`), Aktualisierung (Abschnitt mit `aktualisierung_*`) und "Quelle hinzufuegen"
(`quelle_neu_ordner`, `quelle_anlegen`) bietet die Seite nur an, wenn der Server sie kann
(`App/Gemeinsam/ServerFaehigkeiten.swift`): nennt er `befunde`, `aktualisierung`, `quellen_laufzeit` (auch `einrichtung`,
`winkel`, `treffer_grund`) in `erweiterungen` oder einem Feld `faehigkeiten`, gilt genau diese Liste; ohne Liste koennen
`filmhort-server` und der Beispielserver ab 0.3.0 alle, aeltere und fremde Server keine. Antwortet eine angebotene
Operation mit 404 `pfad_unbekannt` (oder 404 ohne Koerper), blendet die Seite sie fuer diesen Server aus, ohne
Fehlermeldung (`aus_404`); ein 404 mit anderer Meldung (Quelle unbekannt) bleibt ein Fehler. `quelle_befunde_lesen`
gibt dann 409 `nicht_unterstuetzt`, `server_aktualisierung_lesen` `stand: nicht_unterstuetzt`, beide ohne Anfrage an den
Server. Felder (`technik.playlist.winkel`, `treffer_grund`, `einrichtung`) nutzt die App, wenn sie da sind. Pruefung:
`werkzeuge/faehigkeiten-attrappe.py` vor dem Demo-Server und `werkzeuge/faehigkeiten-pruefen.py` (Arten referenz, alt,
fremd, luege, liste in `erweiterungen` und im Feld; je Art die Anfragen an fehlende Routen: 0, bei luege genau eine).

| Werkzeug | Stufe / Rolle | Was |
|---|---|---|
| `server_lesen` | lesen | `GET /server/stand`: `name`, `version`, `software`, `protokoll`, `ampel`, `ampel_grund`, `last`, `last_werte`, `app_version`, `sicherung` (`stand` da/kein_zugriff/nicht_unterstuetzt, `taeglich`, `letzte`, `naechste`, `herkunft`, `darf_aendern`), `status` und `gruende[]` (`code`, `text`) aus `GET /gesundheit` (`platz_knapp`, `sicherung_platz_knapp`, `neustart_nach_absturz`, `umwandler_ohne_werkzeug`; auf der Seite als `server_hinweis:<code>`), `faehigkeiten` (`je` Operation true/false, `herkunft` liste/referenz_version/aelter/unbekannt, `aus_404`) |
| `sicherung_einstellen` | interaktion | `PATCH /server/sicherung`: `uhrzeit` "HH:MM" (Ortszeit des Servers) oder `aus: true`; ungueltige Uhrzeit 400 mit der Meldung `uhrzeit_format` des Servers, ohne verwalten 403 |
| `quellen_lesen` | lesen | `GET /server/quellen`: `stand`, `darf_aufraeumen`, `eintraege[]` (`id`, `name`, `art`, `erreichbar`, `dateien`, `zuletzt_gescannt`, `wurzel`, `verwaiste_sidecars`, `verwaist[]` mit Titeln, `text`); `vorschau: true` dazu `aufraeumen` je Quelle mit verwaisten Sidecars (Vorschau) |
| `quelle_befunde_lesen` | lesen | `GET /server/quellen/befunde?quelle=<id>` (Recht verwalten, Server ab 51709bd): Zaehler `abbild_fehlt`, `sidecar_verwaist`, `titel_im_katalog`, `mit_kandidat`, `vorschlaege`, `text`; `befunde[]` mit `pfad`, `grund`, `titel`, `kandidat` (`quelle_id`, `pfad`, `passt`), `vorschlag`, `vorschlag_code`, `vorschlag_anzeige` (Sprache der App). Nur lesen; eine Quelle anlegen (`quelle_anlegen`) geht nur auf dem Bildschirm (409 `bestaetigung_noetig`) |

## Mehrere Server (Serverwahl, Stufe A)

Mehrere gekoppelte Server, die Mediathek zeigt einen (`App/Gemeinsam/ServerWahl.swift`, Plan
`docs/spike-12-mehrere-server.md`). Jeder gekoppelte Server hat seinen Schluessel `server_id` (aus `GET /server`); unter
ihm liegen Katalog, Antworten, Poster und Hintergruende (`Caches/Katalog/<server_id>…`, `Caches/Poster/<server_id>/`),
Profilwahl (`app.profil.<server_id>`), liegengebliebener Fortschritt, Versatz je Fassung (`datei:<server_id>/<datei_id>`),
eigene Auftraege (`app.eigene_auftraege.<server_id>`), Wiederherstellung und das geparkte Token
(`token.<server_id>`). Eintraege von vor der Serverwahl (nach Adresse) ziehen um, sobald die App die Kennung erfaehrt
(Start `GET /server` ohne Token, Einstellungen ▸ Ueber, Verbinden); Versatz und eigene Auftraege ohne Server gehen
dabei einmal an den damals eingetragenen. Eine neue Adresse desselben Servers (gleiche `server_id`, gleicher
Schluessel) uebernimmt der Eintrag beim Verbinden, die Kopplung bleibt.

Bildschirm `server_wahl` ("Server"): tvOS oben in der Mediathek (`server_wahl_oeffnen`, Name des gezeigten Servers),
iOS und macOS in den Einstellungen ▸ Mediathek-Server "Server waehlen …". Je gekoppeltem Server `server_wahl:<schluessel>`
mit Name, Adresse und Ampel (gruen erreichbar, gelb Probe laeuft, rot nicht erreichbar, grau noch nicht geprobt; der
eingetragene aus dem Verbindungs-Waechter, die geparkten einmal je Oeffnen mit derselben Probe), "Wechseln zu <Name>"
(`server_umschalten:<schluessel>`), "<Name> entfernen …" (`server_entfernen:<schluessel>`, Rueckfrage
`server_entfernen_bestaetigen` bzw. `server_entfernen_abbrechen`) und "Weiteren Server koppeln …" (`server_hinzufuegen`:
zur Suche, der jetzige bleibt gekoppelt). Wechseln beendet eine laufende Wiedergabe (ihr Stand geht noch an den alten
Server), leert die Mediathek, schliesst die Einstellungen und laedt vom neuen; ist er nicht erreichbar, steht der
Zwischenspeicher mit Leiste. Entfernen loescht Token, Zwischenspeicher, Profilwahl und nicht gemeldete Fortschritte
dieses Servers auf dem Geraet (am Server bleibt das Geraet eingetragen); war er der eingetragene, zeigt die Mediathek den
naechsten, sonst steht die Suche da. Ausgefuehrt wird Entfernen nur auf dem Bildschirm: `aktivieren
server_entfernen:<schluessel>` antwortet 409 `bestaetigung_noetig` mit der Vorschau. In der Suche (Bildschirm `server`)
tragen gefundene Server, die schon gekoppelt sind, "aktiv" bzw. "gekoppelt"; Antippen schaltet um statt neu zu koppeln.

| Werkzeug | Stufe / Rolle | Was |
|---|---|---|
| `server_liste` | lesen | `GET /server`: gefundene (Bonjour), eingetragener und weitere gekoppelte (`herkunft`), mit `server_id`, `schluessel` und `ampel` (die geparkten werden dafuer einmal geprobt) |
| `server_umschalten` | interaktion / verwalten | `POST /server/umschalten`, `adresse` (Adresse oder `server_id`): wie "Wechseln" |
| `server_entfernen` | lesen / verwalten | `GET /server/entfernen?kennung=`: Vorschau (`name`, `adresse`, `schluessel`, `aktiv`, `ausstehend`, `zwischenspeicher_bytes`, `danach`, `text`); aendert nichts |

Testbetrieb: `-server2 <adresse> -server2-token <token>` legt einen weiteren Server nur im Speicher dazu. UI-Tests
`ServerwahlTests` (iOS: Wechseln, Entfernen abbrechen und bestaetigen; tvOS: mit der Fernbedienung zu "Server" und
Wechseln) gegen den Demo-Server und einen lokal gebauten Server 0.2.0. Zusammengefuehrt wird nichts (Stufe C).

**Stufe B:** Deep Links und Top Shelf tragen `server=<server_id>` (siehe "Deep Links"); ein Link auf einen anderen
gekoppelten Server schaltet um, bei laufender Wiedergabe mit Rueckfrage. `topshelf_lesen` nennt `server_id` des
Schnappschusses und je Eintrag. Die Wiederherstellung merkt den Server ihres Stands; gehoert er beim Start zu einem
anderen gekoppelten Server (etwa nach `-server` im Testbetrieb oder einem Wechsel kurz vor dem Beenden), schaltet die App
vorher dorthin und stellt dann Pfad und Karte "Weiterschauen bei …?" her; ist der Server nicht mehr gekoppelt, stellt
sie nichts her. `diagnose_lesen` `wiederherstellung` hat `server` (des Stands) und `umgeschaltet`. UI-Test
`ServerwahlTests.testLinkMitServer` (iOS).

## Anfragegrenze, Serverlast, Tonpuffer

**Anfragegrenze (429).** Der Server beantwortet mehr als 20 Katalogabfragen je Sekunde und Token (Spitze 60, Gewicht
nach `limit` je angefangene 50) mit `429 zu_viele_anfragen`, `detail_code anfragegrenze` und `Retry-After`. Alle
Aufrufe der App an den Server (Katalog, Bilder, Steuerung, Top Shelf; `FilmhortSteuerung/Server/Anfragegrenze.swift`)
warten diese Zeit ab und wiederholen hoechstens zweimal (also drei Versuche); waehrend der Wartezeit warten alle
anderen Anfragen an denselben Server mit. Eine Wartezeit ueber 30 s (Sperren nach Fehlversuchen) wird nicht
abgewartet; der Fehler bleibt dann 429 (nicht 502) mit der uebersetzten Meldung. Poster laden hoechstens vier zugleich;
Seitenschleifen (Katalog, Serien, Folgen, Merkliste, Weiterschauen) enden bei leerer Seite oder wiederholtem Cursor.
`diagnose_lesen` `anfragegrenze`: `abweisungen`, `aufgegeben`, `gewartetSekunden`, `gesperrtNochSekunden`, dazu
`anfragen` und `anfragenMinute` (Anfragen je Muster wie "GET /titel/{id}" seit dem Start bzw. in den letzten 60 s) und
`verlauf` (die letzten 40 mit Uhrzeit). Probe mit `DEMO_GRENZE=2 werkzeuge/demo-server.sh` (Grenze 2 je Sekunde).

**Weniger Anfragen (Engine 10, abgleich.md 16).** Merkliste und Weiterschauen laden beim Rueckweg in die Mediathek, auf
der Serienseite und ueber die Steuerung nur neu, wenn der letzte Stand aelter als 30 s ist (Werkzeug `merkliste`: 5 s)
oder eine Wiedergabe seitdem einen Stand gemeldet hat; ein laufendes Laden wird geteilt. Titel, die nicht in der Liste
stehen, schlagen Weiterschauen und Merkliste gemeinsam nach (Zwischenspeicher, hoechstens 4 `GET /titel/{id}`
zugleich; vorher bis zu 60 auf einmal). Die Titelseite holt Titel, Stand und Kapitel einmal, auch wenn Ansicht und
Steuerung sie zugleich oeffnen. `werkzeuge/anfragen-pruefen.py` faehrt die laufende App zweimal durch drei Titel und
zwei Serien und prueft die Anfragen der zweiten Runde gegen Obergrenzen (Demo-Server mit 2/s: 6 Anfragen, 0
aufgegeben; vorher 46).

**Start gestaffelt (Engine 11, Punkt 3).** Beim Start geht zuerst der Kern hinaus (erste Katalogseite und
Weiterschauen); Rechte (`GET /ich`), Profile, Genres, Altersfreigabe und Merkliste folgen je 300 ms versetzt
(`App/Gemeinsam/Startfolge.swift`, hoechstens 6 s Warten auf den Kern). Laufende Abfragen von Katalog, `/ich` und
Profilen werden geteilt statt doppelt geschickt. Scheitert eine Startabfrage trotz der Wiederholungen an der Grenze,
laedt die App sie einmal 3 s spaeter nach, statt eine Reihe leer zu lassen. Nach einem 429 gehen 10 s lang Anfragen an
denselben Server hoechstens alle 0,4 s hinaus (Takt). `diagnose_lesen` `startfolge` nennt die Reihenfolge ("genres
+612 ms"). `werkzeuge/anfragen-pruefen.py --kaltstart <sim>` startet die App gegen den Demo-Server mit 2/s neu und zaehlt
die erste Sekunde, Doppelte, 429 und Aufgegebene (Stand: 3 statt 6 in der ersten Sekunde, keine Doppelten, 7 statt 15
mal 429, nichts aufgegeben).

**Serverlast.** Solange etwas vom Server spielt, fragt die App alle 30 s `GET /server` ab (`last`: `loadavg`,
`kerne`, `iowait_prozent`, `katalog_ms`, `stream_laeuft`). "Unter Last" heisst iowait ab 40 %, Last je Kern ab 2 oder
Katalogabfrage ab 3 s; zurueck erst nach zwei ruhigen Abfragen. Unter Last puffert die Engine mehr vor
(Pufferung `netzUnterLast`: 5 s vor dem Start, Vorrat 10 s, 6 Bloecke zu 4 MiB voraus). `diagnose_lesen`
`server_last` (`hoch`, `grund`, Werte, `vor_s`), im HUD die Zeile "Server".

**Tonpuffer.** `diagnose_lesen` `audioBuffer`: `seconds` (Vorrat vor dem Takt), `rendererSeconds`, `underruns`,
`late` und `lateMaxMs` (zu spaet gelieferte Rahmen), `autoFlushes` ("automatisch geleert"), `bufferingStops` (lieber
anhalten und puffern als knacken), `retimed` und `retimeMaxMs` (Zeitstempel an den vorigen Rahmen angeglichen,
Matroska rundet auf 1 ms: DTS 10,667 ms und AAC 21,333 ms passen nicht ins Raster; Abweichungen bis 2 ms gelten als
Rundung), `discontinuities` (echte Spruenge), `pufferung` (`lokal`, `netz`, `netzUnterLast`). `tonRegelung` (Spike 11,
AC-3): Eingriffe der Engine in den Ton je Art (`rate`, `takt`, `lautstaerke`, `versatz`) seit dem Oeffnen (`gesamt`) und
in den letzten 60 s (`minute`, davon `pufferMinute` wegen fehlenden Vorrats), `algorithmus` des Renderers (`spectral`)
und `letzte` ("12.3 s rate 1→0 puffern"); im ruhigen Lauf ueberall 0. HUD-Zeile "Eingriffe je min". Dazu `io` mit
Netz-Wartezeiten der letzten Minute. Im HUD der Abschnitt TON. Lauf AG in docs/geraetetest.md liest diese Zaehler
2 Minuten lang.

## Winkel, Tasten, Mac im Alltag

**Winkel (Engine 16).** Blu-ray (Clip des Winkels je PlayItem) und DVD (Winkelblock, je Winkel die k-te Zelle, ILVUs
als nahtlose Segmente) koennen mehrere Kamerawinkel haben. Die Wiedergabe beginnt immer mit Winkel 1. Nur bei mehr als
einem Winkel zeigt die Spurenliste den Abschnitt "Winkel" (Knoepfe `winkel:<n>`, der gewaehlte mit Haken und
`isSelected`) und das Menue Wiedergabe am Mac das Untermenue "Winkel". `winkel_waehlen` (REST `PUT /winkel`) mit
`winkel` wechselt an derselben Stelle (die Quelle wird mit dem Winkel neu geoeffnet, Spuren bleiben gewaehlt) und
wartet, bis der Wechsel durch ist; ohne `winkel` liest es nur. 409 `nichts_offen` ohne Wiedergabe, 409 `keine_winkel`
beim Waehlen, wenn das Medium nur einen hat, 400 ausserhalb von 1 bis Anzahl. Bilduntertitel des Servers holen
Zeitplan und Bilder ab Winkel 2 mit `?winkel=n`. `diagnose_lesen`: `winkel`, `winkelAnzahl`, `winkelFehler`; HUD
"Winkel x von n". Pruefmedien (`pruefen/testmedien` im Server-Repo, nach `Testdaten/winkel`): CineviaEngine
`WinkelTests`, UI-Test `WinkelTests` (iOS, `FILMHORT_WINKELMEDIUM`).

**Tasten (`taste_druecken`, REST `POST /taste`).** Dieselben Wege wie die Tastatur am Mac und iPad und das Menue
Wiedergabe: `leertaste` Pause/Abspielen, `links`/`rechts` Spulschritt (`app.spulschritt`), `hoch`/`runter`
Lautstaerke in Zehnteln, `f` Vollbild (nur Mac, wartet bis zu 1,2 s auf den Wechsel), `escape` der Reihe nach: Liste
zu, Vollbild verlassen, Wiedergabe beenden; `s` naechste Untertitelspur (nach der letzten aus), `a` naechste Tonspur,
`i` Diagnose-HUD fuer diesen Start. Antwort: `taste`, `wirkung` und der Stand danach (`lautstaerke`, `ton`,
`untertitel`, `vollbild`, `hud`). Ueber dem Bild erscheint 1,5 s ein Hinweis ("Untertitel: Deutsch", Id
`tasten_hinweis`). Nur in der Wiedergabe (409), tvOS 409 `nicht_unterstuetzt`.

**Mac im Alltag.** Das Hauptfenster merkt Groesse und Lage selbst (`app.fenster_rahmen` in den Benutzervorgaben;
SwiftUI ueberschrieb den Autosave-Namen), auch beim Start mit Argumenten; ein gemerkter Rahmen ausserhalb aller
Bildschirme oder kleiner als 320 x 240 wird verworfen. Vollbild per Doppelklick aufs Bild, F oder Menue; Esc verlaesst
es. Waehrend der Wiedergabe sind Ruhezustand und Bildschirmschoner gesperrt (`ProcessInfo.beginActivity`, in `pmset -g
assertions` als "Wiedergabe"), bei Pause und Ende wieder frei. Der Ton folgt dem Standard-Ausgabegeraet (CoreAudio
beobachtet `kAudioHardwarePropertyDefaultOutputDevice`; der Renderer geht auf das neue Geraet, der Ton setzt an der
Stelle neu an). `diagnose_lesen` `mac`: `ruhe_gesperrt`, `fenster_bekannt`, `fenster_gemerkt`, `vollbild`, `rahmen`,
`ton_geraet`, `ton_geraet_wechsel`. Im Vollbild schaltet "Bildrate anpassen" den Anzeigemodus auf ein ganzes
Vielfaches der Bildrate (25p: 50 Hz in derselben Aufloesung, nur fuer die App, beim Verlassen zurueck; im Fenster
laesst macOS die Rate des Bildschirms nicht aendern), abschaltbar mit `app.anzeige_umschalten`; Stand unter
`bildrate_anpassen.modus` (`erlaubt`, `grund`, `umgeschaltet`, `vorher_hz`, `jetzt_hz`). Pruefung ohne Automation
Mode: `werkzeuge/mac-alltag-pruefen.py` (25 Pruefungen ueber die Steuerung).

**Ruckel-Protokoll (Lauf AL).** Solange das HUD misst, sammelt die App die letzte Minute unter `diagnose_lesen`
`ruckeln`: `hauptthread` (eine Marke alle 20 ms kam mehr als 50 ms spaet), `verworfen` (Renderer, mit Warteschlange),
`netz` (Leser wartete mindestens 20 ms) und `arbeit` (Fortschritt melden, Server-Last, Wiederherstellung,
Diagnose-Protokoll, mit Dauer), je mit `t`, `vor_s`, `position`. Dazu `hauptthread_haenger`, `hauptthread_max_ms`.
Zum Eingrenzen am Geraet schaltet das Startargument `-ruckel-ohne fortschritt,serverlast,wiederherstellung,protokoll,hudpixel`
die genannten Arbeiten ab. `werkzeuge/kadenz-pruefen.py` zeigt neue Eintraege und Nachbarn eines Aussetzers und prueft
`--max-schub` und `--max-hauptthread-ms`.

## Cockpit

Sehen und steuern im Browser (Auftrag Engine 47, Analyse in `docs/analyse-web-debug-apple-tv.md`): das Bild der App
laufend, der Fokus als Rahmen im Bild, die Elemente der Ansicht, Tasten, Zustand, HUD-Zahlen und das Protokoll.

**Am Mac (jede App mit eingeschalteter Steuerung, auch der Kundenbuild):** `werkzeuge/cockpit.py` verbindet sich wie
`geraetetest-steuerung.py` (Adresse, Fingerabdruck, Token aus dem Schluesselbund oder Kopplung; gemeinsamer Code in
`werkzeuge/steuerung_verbindung.py`) und oeffnet eine Seite auf `127.0.0.1` (Vorgabe Port 47700).

    werkzeuge/cockpit.py --adresse https://<ip>:47812 --fingerabdruck <sha256> --oeffnen
    werkzeuge/cockpit.py --adresse http://127.0.0.1:47890 --token <t>          # Mac-App oder Simulator im Testbetrieb
    werkzeuge/cockpit.py … --messen [--messen-titel tit-…]                      # Messreihe statt Seite (Lauf AQ)

Das Token bleibt im Skript; der Browser bekommt nur einen Sitzungsschluessel (Cookie, HttpOnly, SameSite=Strict), der
mit dem Skript endet. Die Seite prueft Host und Origin, traegt eine CSP und reicht `/api/v1/…` durch, ausser den
Routen fuer Tokens, Kopplung und Zugaenge (403 `cockpit_gesperrt`). Bedienung: Klick auf ein Element oder ins Bild
aktiviert es (Alt-Klick: nur Fokus), Pfeiltasten bewegen den Fokus (`fokus_bewegen`, vor Build 12 nach der
Reihenfolge), Enter aktiviert, Esc geht zurueck, Leertaste Pause, J/L spulen. Takt und Breite des Bildes sind
waehlbar; die Vorgabe (JPEG 960, Menue 2/s, Film 1/s) haelt die Last klein. `--geraet <udid>` holt zusaetzlich das
Systembild ueber devicectl (auch Dialoge von tvOS, die die App nicht zeichnet).

**Echte Fernbedienungstasten (Option `--pyatv <ip>`):** ueber das Fremdpaket pyatv (MIT-Lizenz, https://pyatv.dev),
nur am Mac in einer eigenen venv unter `build/cockpit-venv` (nicht im Repo, keine Abhaengigkeit von App oder Server).
Einmal `werkzeuge/cockpit.py --pyatv-einrichten`, dann `--pyatv-koppeln <ip>` (die PIN erscheint am Fernseher; der
Schluessel der Kopplung liegt nur in `~/.filmhort-cockpit-pyatv.json`, 0600). Die Seite zeigt dann Pfeile, Auswahl,
Menue, Home und Play/Pause der Fernbedienung; `werkzeuge/cockpit_pyatv.py` haelt dafuer die Verbindung. pyatv baut
Apple-Protokolle nach, ein tvOS-Update kann es brechen; ohne `--pyatv` bleibt alles andere nutzbar. Stand 24.11.2026:
eingerichtet und ohne Geraet geprueft (pyatv 0.18.0, Python 3.15); die Kopplung am Apple TV steht im Lauf AQ aus.

**Aus der App (nur Testbetrieb, Debug und Release-Test):** dieselbe Seite unter `/cockpit/` am Dienst der Steuerung,
also `https://<ip>:47812/cockpit/` (selbst signiertes Zertifikat: der Browser warnt, Fingerabdruck vergleichen) oder
im Simulator `http://127.0.0.1:<port>/cockpit/`. Die Seite geht ohne Token raus und enthaelt kein Geheimnis; sie
fragt nach einem Token (bleibt im Tab, sessionStorage) oder koppelt per PIN. Kopfzeilen: CSP (nur eigene Quellen),
`X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store`. Die Dateien stehen als erzeugter
Quelltext in `App/Gemeinsam/CockpitSeite.swift` hinter `#if DEBUG || TESTBETRIEB` (`werkzeuge/cockpit-seite.py` nach
jeder Aenderung an `werkzeuge/cockpit/`, `--pruefen` vergleicht); der Kundenbuild enthaelt sie nicht und antwortet auf
`/cockpit/` mit 404.

**Plakette "Fernsteuerung aktiv"** (nur Testbetrieb): oben links, solange jemand laufend Bilder abholt (ab dem zweiten
Bild binnen 10 s, bis 10 s nach dem letzten). Wer vor dem Geraet sitzt, sieht, dass mitgeschaut wird. Sie steht auch
im abgeholten Bild. Abschalten fuer Aufnahmen: Startargument `-fernsteuerung-plakette aus`. Im Kundenbuild gibt es
sie nicht.

**Geprueft gegen die Simulatoren (Build 12, 24.11.2026, Auftrag Engine 48; `build/pruefung-51/`):**
- *tvOS (Apple TV 4K):* Bild JPEG 960x540, rund 120 ms je Bild (App 118 ms), 1,8 Bilder/s in der Vorgabe; Pfeil
  rechts bzw. runter verschiebt den Rahmen genau um die Kachel (`fokus_rahmen` x 361 von 1920 = 18,8 %), Klick ins Bild
  oeffnet die getroffene Kachel, Esc zurueck, Enter aktiviert den Fokus. Plakette oben links im abgeholten Bild, mit
  `-fernsteuerung-plakette aus` weg. Messreihe (`--messen`, Last 75 bis 118): JPEG 960 im Median 122 ms, Dauerabruf
  7 bis 8 Bilder/s ohne 429 (Zugang `verwalten`), `X-Bild-Hauptthread-Ms` 52 bis 69 ms je Bild; bei Wiedergabe mit
  JPEG 1 Bild/s 0 Haenger des Hauptthreads in 6 s.
- *iOS (iPhone 18 Pro Max):* Bild 440x956 (hochkant), rund 70 ms. Ohne Pfeil kein Rahmen (iOS hat keinen Fokus), nach
  dem ersten Pfeil einer. Ein Klick trifft nur, wo die App ein Element meldet; ein Klick in eine Luecke tut nichts.
- *`/cockpit/` aus beiden Apps:* CSP, `X-Frame-Options: DENY`, `no-referrer`, `no-store`; ohne oder mit falschem Token
  401; die Seite enthaelt kein Token, mit Token Bild und Pfeile wie oben. Die Konsole zeigt dort einmal 404 auf
  `/cockpit/lokal/info` (die Seite fragt den Mac-Teil ab und erkennt daran den App-Betrieb; harmlos). tvOS schickt
  `X-Content-Type-Options` doppelt.
- *Grenze (bis bb3da7b):* Ist das Geraet weg (Simulator beendet), fragt die Seite rund alle 100 ms weiter an, ohne
  Pause dazwischen (offen.md 1y). Behoben, siehe unten.

**Seit bb3da7b (26.11.2026, Auftrag Engine 49):**
- *Zurueckweichen:* scheitert eine Anfrage am Netz (`fetch` wirft) oder meldet `cockpit.py` 502 (`app_nicht_erreichbar`),
  fragt die Seite erst nach 1 s, 2 s, 5 s, dann alle 10 s wieder an, immer nur eine Probe zur Zeit. Oben steht "Geraet
  nicht erreichbar seit … s · naechster Versuch in … s (n. Fehlschlag)"; antwortet das Geraet wieder, verschwindet der
  Hinweis und die Abfragen laufen wie vorher. Geprueft im Browser mit einer Attrappe der App hinter `cockpit.py`:
  Verlust bei 7,25 s, Anfragen danach bei +1,1 s, +2,0 s, +5,1 s, +10,1 s; nach dem Neustart der Attrappe wieder da.
- *Kein 404 mehr auf `lokal/info`:* die Kopie in der App setzt `BETRIEB = "app"` (`werkzeuge/cockpit-seite.py`) und
  fragt den Mac-Teil nicht an.
- *`X-Content-Type-Options` einmal:* `HTTPVerbindung.sende` haengt es nur an, wenn die Antwort es nicht schon mitbringt
  (Seiten aus `SteuerSeite.kopf`); Test `nosniffEinmal` auf der Leitung.

## Grenzen je Plattform

- **iOS und tvOS: nur im Vordergrund.** Beim Wechsel in den Hintergrund (`scenePhase` background)
  haelt die App den Dienst an (`SteuerZentrale.anhalten`): Listener zu, Bonjour-Eintrag
  zurueckgezogen, offene Kopplung verworfen. Den Server-Weg haelt sie ebenfalls an: SSE zu, letzter
  Zustand per PUT; der Server meldet das Geraet als nicht erreichbar. Das laeuft in einer
  Hintergrund-Aufgabe, damit das System die App nicht mittendrin einfriert. Beim Zurueckkommen
  (`scenePhase` active) startet `aufwachen()` den Dienst neu und kuendigt Bonjour neu an; der
  Server-Weg verbindet sich wieder (mit `Last-Event-ID`). Port, Zertifikat und Tokens bleiben gleich.
  Siehe "Server-Weg".
- **iOS/tvOS von aussen**: Auf echten Geraeten erreicht man nur den LAN-Weg (HTTPS). Loopback ist nur
  im Simulator oder fuer Clients auf demselben Geraet nutzbar. Deshalb ist LAN dort Vorgabe.
- **Lokales Netz**: iOS/tvOS fragen beim ersten Start des LAN-Listeners nach der Erlaubnis
  (`NSLocalNetworkUsageDescription`, `NSBonjourServices`).
- **macOS**: Die Sandbox braucht `com.apple.security.network.server`. Die Steuerung haengt nicht am
  Fenster: Sie startet im `init` der App und laeuft auch ohne offenes Fenster.
- **Bild-in-Bild** nur iOS und macOS (Geraet muss es koennen; der iOS-Simulator kann es nicht), **Top Shelf** nur tvOS.
- **Bildschirmfoto**: Das Bild zeigt die Oberflaeche und, waehrend einer Wiedergabe, das zuletzt gezeigte Videobild
  an der Stelle, an die die Ebene es legt (die AVSampleBufferDisplayLayer selbst zeichnet das System nicht mit; die App
  setzt das Bild aus der Engine ein und sagt das im `hinweis`). Fehlt es ("Videobild fehlt …"), sind die Zahlen aus
  `diagnose_lesen` da: Groesse, Transfer, gerenderte Bilder. Jedes Bild kostet einen Zeichenlauf auf dem Hauptthread
  (`hauptthread_ms`; Messreihen in geraetetest.md, Lauf AQ); mehr als ein Bild je Sekunde von einem Lese-Zugang lehnt
  die App ab (siehe "Bild-Takt je Rolle").
- **Anzeigemodus** (`diagnose_lesen` unter `anzeige`, beim Start mit `-diagnose` als `DIAGNOSE_ANZEIGE`): Aufloesung,
  gemessene Bildrate des Ausgangs (`gemessen_hz`), `hdr_aktiv`/`hdr_moeglich`, die gesetzten Anzeigekriterien und auf
  tvOS `umschaltung_laeuft`, `anpassen_erlaubt` und `umschaltungen`. Was tvOS nicht oeffentlich herausgibt
  (`displayedHz`, `displayedRange`), wird gemessen oder aus dem EDR-Spielraum abgeleitet (`offen.md`, Entschieden).
  Kriterien: genau einmal je Videoformat gesetzt und bis zum Ende der Wiedergabe gehalten (Oberflaeche, Karten und
  Neuaufbau der Ansicht fassen sie nicht an; geloescht nur, wenn die Wiedergabe-Ansicht schliesst, 2 s verzoegert).
  Dazu `kriterien_app` (die App will Kriterien), `kriterien_gesetzt` (am Fenster gesetzt, laut tvOS),
  `kriterien_gesetzt_anzahl`, `kriterien_geloescht_anzahl`, `kriterien_wunsch_aufrufe` (auch die ohne Wirkung),
  `kriterien_loeschen_vorgemerkt`, `umschaltung_system` und `ereignisse` (die letzten 20 Ereignisse mit Zeit und Grund,
  dieselben Zeilen wie `ANZEIGE …` im Protokoll: gesetzt, geloescht, Umschaltung Beginn/Ende, gemessene Hz 3 s
  danach). Fehlen die Kriterien nach einer Umschaltung, ohne dass die App sie geloescht hat, setzt sie sie einmal neu
  (Ereignis "nach der Umschaltung leer"). Waehrend einer Umschaltung liest die App nichts vom Bildschirm
  (`bildschirm_veraltet`: zuletzt gelesener Stand) und das HUD keine Pixel. Simulator: `-anzeige-umschaltung-nachstellen`.
- **Diagnose-Einblendung (HUD)**: `diagnose_anzeige_setzen` (`PATCH /api/v1/diagnose/anzeige`, `{"an": true}`) blendet
  sie oben links in der Wiedergabe ein, nur fuer diesen Start (die Einstellung Diagnose bleibt). Ebenso `-hud` und auf
  tvOS langes Druecken von Play/Pause. Die Antwort und `diagnose_lesen` unter `hud` tragen dieselben Zahlen:
  `ausgabe_hz_gemessen` (CADisplayLink, Median 1 s), `display_modus`/`display_max_bilder_s` (Systemangabe),
  `kriterien_gesetzt`/`umschaltung_laeuft`/`anpassen_erlaubt` (tvOS), `hdmi_lesbar: false`, `inhalt_bilder_s` (Strom),
  `renderer_verworfen`, `renderer_verworfen_bilder_s`, `renderer_beschaedigt`, `renderer_verzoegerung_s` (Zaehler des
  Video-Renderers, AVVideoPerformanceMetrics, seit Beginn der Messung: verworfen ist die massgebliche Zahl),
  `renderer_angenommen`/`renderer_angenommen_bilder_s` (gesamt minus verworfen; laeuft der Anzeige voraus, am Geraet
  26,9/s bei 23,98 Hz, daher kein Mass fuer gezeigte Bilder; Rate ueber 5 s), `faellig_bilder_s` (verschiedene PTS der sichtbar eingereihten Bilder zwischen zwei Zeitpunkten der
  Timebase, je Sekunde), `verbraucht_bilder_s` (sichtbar eingereiht minus an der Timebase noch nicht faellig, je
  Sekunde), auf tvOS nur mit `-hud-pixel`: `gezeigt_bilder_s` (Wechsel des angezeigten Bildes an der Display-Layer, IOSurface und Pruefsumme, je
  Display-Takt abgetastet; `gezeigt_untergrenze`, wenn Takte fehlen; `gezeigt_aliasing`, wenn der Takt nahe der
  Inhaltsrate liegt: bei 24-Hz-Ausgabe faellt auf jeden Takt genau ein Bild, der Pixelwert zaehlt dann zu wenig; `takte_s`), `spaet_eingereiht`, `fehlend_abgeleitet`,
  `glaettung`/`glaettung_zielrate`, `dynamik_bild`, `edr_aktuell`, `bildformat`, `groesse`, `ton_format`, `ton_decoder`,
  `versatz_ms`, `vorsprung_s`. Die Werte fuellen sich nur, solange das HUD in der Wiedergabe sichtbar ist (die Messung
  laeuft nur dann). Darstellung und Quellen: `geraetetest.md` Lauf S.
- **Bedienleiste**: `ansicht_lesen` meldet in der Wiedergabe das Element `bedienleiste_sichtbar` (ja/nein, details
  "blendet aus in … s" oder warum sie bleibt). `ansicht_navigieren` mit `einblenden: ["bedienung"]` zaehlt als Eingabe.
