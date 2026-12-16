# Spike 9: Die App als Mediathek – Server-Anbindung, VC-1/MPEG-2, Glaettung mit echten Filmen

Stand 08.11.2026. Gegen den Server auf dem Pi (`https://192.168.178.148:48443`, filmhort-server 0.1.0, Protokoll
1.0.0-entwurf.1, 263 Titel).

## Antwort

- **Server-Anbindung laeuft** auf macOS und im tvOS-Simulator: Server eintragen (Adresse; Bonjour gebaut, gegen
  den Pi nicht pruefbar), koppeln mit dem Code aus dem Server-Log, Titel mit Suche und Cursor, Titelansicht mit
  Fassungen, Technik und Spielbarkeit je Spur, Abspielen ueber `/dateien/{id}/stream` mit Bearer-Token und
  festgenageltem Schluessel (SPKI). Fortschritt per `PUT /fortschritt/{titel}` ist gebaut, der Pi kennt den
  Endpunkt noch nicht.
- **VC-1 hat auf keiner Plattform einen Decoder**, auch nicht auf dem Mac: VideoToolbox liefert -12906 fuer
  `vc-1`, `WVC1`, `WMV3`, mit und ohne Hardware. MPEG-2 dekodiert nur der Mac (Software). Beides steht jetzt in der
  Spurliste und der Titelansicht als "nicht spielbar, Umwandler noetig"; das Oeffnen scheitert mit Klartext, statt
  Ton ohne Bild zu spielen.
- **Glaettung mit echten Filmen: in dieser VM heute nicht messbar.** Der Frame-Prozessor scheitert (auch mit dem
  Stand von Spike 7, also kein Rueckschritt im Code). Die Engine faellt sauber auf die normale Wiedergabe zurueck;
  fuer `niedrigeLatenz` fehlte dieser Rueckfall, jetzt eingebaut. Dune und Blade Runner 2049 (DTS) laufen dabei 3
  Minuten ohne Aussetzer.

## Server-Anbindung

| Schritt | Weg | Gegen den Pi |
|---|---|---|
| Finden | Bonjour `_filmhort._tcp` (TXT `fingerprint` = SPKI), sonst Adresse eingeben | Pi kuendigt sich nicht an (`dns-sd -B` 5 s leer, kein Bonjour im Startlog); Adresse geht |
| Eintragen | `GET /server`, Pin = `schluessel_fingerabdruck` (SHA-256 des SPKI, Base64), prueft ihn gegen den gesehenen Schluessel | `rWURXs4U…BfQ=` gespeichert |
| Koppeln | `POST /pairing`, Code aus dem Server-Log, `POST /pairing/{id}/bestaetigen`, Token in den Schluesselbund | ger-4 "Apple Virtual Machine 1", Rechte lesen, abspielen, steuern |
| Titel | `GET /titel?limit&suche&nach` (Suche beim Tippen, 250 ms, Nachladen am Listenende) | 263 Titel, Cursor `s10` -> naechste 10; Suche "blade" 2, "dune" 2 Treffer |
| Titelansicht | `GET /titel/{id}`: Fassungen, Technik, Spielbarkeit aus `AppFassade.faehigkeiten` | siehe unten |
| Abspielen | `/dateien/{id}/stream`, Kopf `Authorization: Bearer`, eigene URLSession mit Pin fuer die Engine | Blade Runner 2049, Dunkirk, Dune, Dead Space Downfall |
| Weiterschauen | `GET /fortschritt/{titel}`, `PUT` alle 30 s beim Spielen, bei Pause/Ende/Wechsel | 404 "Unbekannter Pfad", Melder schaltet fuer den Server ab |
| Aushandeln | `POST /wiedergabe/aushandeln` (Mediathek, `-titel`, Steuerung/Server-Weg), `Fassungswahl` | seit dem Server-Stand vom 08.11. abends da (Nachtrag unten); vorher 404 und Rueckfall auf den Stream der ersten erreichbaren Fassung |

Falscher Pin: "Zertifikat des Servers passt nicht zum Fingerabdruck", keine Verbindung. Ohne Pin gilt der erste
gesehene Schluessel (Trust on first use), der Fingerabdruck steht zum Vergleich in der Ansicht.

**Spielbarkeit je Spur** (Titelansicht, Ausgabe `TITEL …` mit `-titel`), Beispiele:

| Titel | Video | Ton | Untertitel |
|---|---|---|---|
| Blade Runner 2049 | H.264 1080p24 ja | 3 × DTS-HD MA 5.1 ja (DTS-Kern) | 6 × PGS ja |
| Batman Begins | VC-1 1080p24 **nein** | 5 × AC-3 ja, TrueHD **nein** | PGS ja |
| Dead Space Downfall | MPEG-2 576i25: Mac ja, tvOS **nein** | 4 × AC-3 ja | 4 × VobSub **nein** (nicht darstellbar) |
| Dune (2021) | H.264 1080p24 ja | AC-3 ja, TrueHD **nein** | |

Der Katalog des Pi: 142 MKV H.264, 12 MKV VC-1, 2 MKV MPEG-2, 107 ISO (DVD). Die ISO-Fassungen sind gesperrt
("Container iso: nicht spielbar, Umwandler noetig"): Die Engine liest kein UDF und kein MPEG-PS.

**Wiedergabe ueber den Server** (Debug, `-diagnose`):

| Geraet | Titel | Dauer | Aussetzer | Vorsprung | Ton |
|---|---|---|---|---|---|
| macOS | Blade Runner 2049 | 55 s | 0 | 2,9-3,1 s | DTS-Kern 0,8 % CPU |
| macOS (gespeicherte Kopplung) | Dunkirk | 38 s | 0 | 2,9 s | DTS-Kern |
| macOS | Dune (2021), Blade Runner 2049 | je 180 s | 0 | 2,5-4,2 s | AC-3 bzw. DTS-Kern 0,9 % |
| tvOS-Simulator | Blade Runner 2049 | 87 s | 0 | 2,7-3,2 s | DTS-Kern 1,1 % |

## Nachtrag: Aushandeln (08.11.2026 abends)

Der Pi laeuft jetzt mit dem neuen Server-Stand (Basis `/api/v1`, `POST /wiedergabe/aushandeln`, `/fortschritt`,
`/geraete`). Die App handelt fuer jede Wiedergabe vom Server aus: Mediathek-Knopf (mit der gewaehlten Fassung),
`-titel` ohne `-datei` und `wiedergabe_starten` mit Titel.

Gemeldete Faehigkeiten (`AppFassade.faehigkeiten`): Container mkv, m2ts; Video hevc, h264 (+ mpeg2/vc1, wenn der
Decoder da ist); HDR sdr, hdr10, hlg, dv5, dv7, dv8 (Spike 4: Profil 7 setzt die Engine auf 8.1 um); Ton ac3, eac3,
aac, pcm, dts; Untertitel srt, pgs; hoechstens 3840×2160; Bildraten 23,976 bis 60.

`Fassungswahl` (`App/Gemeinsam/Fassungswahl.swift`) waehlt unter den Angeboten:

1. nur Range (die Engine spielt kein HLS),
2. eine gewuenschte Fassung gilt allein,
3. `voll` vor `eingeschraenkt`, dann die Reihenfolge des Servers,
4. mit Bewegungsglaettung zuerst eine Fassung ab 48 Bildern/s (die 60p-Fassung des Umwandlers); die Engine glaettet sie
   nicht noch einmal (`quelleSchnellGenug`). Ohne Glaettung zuerst die Originalrate, 60p nur, wenn es nichts anderes gibt.

Gegen den Pi (Dune 2021, `tit-81`, macOS Debug, je 15 s):

| Glaettung | Wahl (`TITEL Wahl …`) | Wiedergabe |
|---|---|---|
| aus | `dat-81 original eingeschraenkt sdr, Originalrate [Spur 2 (truehd, eng) nicht abspielbar; Spur 4 …]` | spielt, 0 Aussetzer, AC-3 deutsch |
| niedrigeLatenz | `dat-81 …, keine 60p-Fassung, Live-Glaettung` | spielt ab 0:05 (Fortschritt vom ersten Lauf), Frame-Prozessor scheitert in der VM, Rueckfall auf den normalen Weg |

Eine 60p-Fassung gibt es auf dem Pi noch nicht (alle 264 Titel haben eine Fassung; Bildraten 23,976: 142, 25: 113,
24: 7, 29,97: 2). Die Wahl ist deshalb nur mit nachgebauten Antworten geprueft (`-fassungswahl-pruefen`, sieben
Faelle). Auffaellig am Server (fuer die Server-Sitzung): Er meldet "Keine abspielbare Tonspur in de, en", obwohl
AC-3 `deu` und `eng` angeboten werden (ISO 639-1 gegen 639-2), und `url` traegt noch keinen `zugang`.

## VC-1 und MPEG-2

`VideoDecoderSupport` (Engine) legt je Prozess einmal eine Probesitzung an:

| Codec | macOS 27 (VM, M5 Max) | tvOS-Simulator |
|---|---|---|
| H.264, HEVC | ja | ja |
| MPEG-2 (`mp2v`) | ja (Software, Hardware nein) | nein |
| VC-1 (`vc-1`, `WVC1`, `wvc1`, `WMV3`, `wmv3`, `WMV9`, `VC-1`) | nein, -12906, auch mit abgeschalteter Hardware | nein |

Die SDK-Header nennen keinen VC-1-Codectyp; einen Software-Decoder gibt es nicht. VC-1 braucht den Umwandler
(oder einen eigenen Decoder, aufwendig). In Matroska steht VC-1 als `V_MS/VFW/FOURCC` mit `WVC1` im
BITMAPINFOHEADER; die Engine erkennt das jetzt und zeigt "VC-1" statt "VfW".

Die App meldet dem Server die Videocodecs aus dieser Probe (`Faehigkeiten.video`), nicht mehr fest je Plattform.

## Glaettung mit echten Filmen

Siehe `spike-7-glaettung.md`, Abschnitt "Mit echten Filmen (Spike 9)".

## Nebenbei

- **Debug-Build und Schluesselbund:** Ein neu gebautes, ad hoc signiertes Programm loest beim Lesen des alten
  Kopplungs-Tokens eine Rueckfrage des Systems aus; im Testlauf haengt die App dann. `-server` liest den
  Schluesselbund deshalb gar nicht.
- **Korrektur zu ea2c7f5:** Die Commit-Nachricht sagt, `/server` des Pi melde einen veralteten
  Zertifikats-Fingerabdruck. Das war ein Messfehler (Steuerungssitzung); der Fingerabdruck stimmt. Gepinnt wird
  trotzdem der Schluessel, wie das Protokoll es verlangt.

## Nachtrag: Serien, iOS und macOS, Zuordnung (09.11.2026)

**Serien.** Der Server liefert Folgen als `art: folge` mit `serie {titel, staffel, folge, tmdb_id, folgentitel?}`;
am Pi sind es 444 Folgen bei 860 Titeln. Die App gruppiert selbst (`App/Gemeinsam/Serien.swift`): Schluessel ist
`tmdb-<id>`, ohne TMDB-ID `name-<titel>`; eine Serie steht in der Mediathek dort, wo ihre erste Folge stand. Weil
`GET /titel` keine Gruppierung kennt, laedt die Mediathek ohne Suche den ganzen Katalog (500 je Seite, am Pi zwei
Seiten); daraus werden 8 Serien und 220 Einzeltitel (bzw. 218 mit Verfuegbarkeit, je nach Stand des Servers). Die
Serienansicht zeigt Staffeln als Abschnitte, je Folge Name (`folgentitel` oder "Folge n"), Balken und Haken fuer
gesehen, oben "gesehen x von y" und "Weiter mit SxxEyy".

**Weiterschauen** liest alle Staende (`GET /fortschritt`, alle Seiten). Filme erscheinen mit offenem Stand, eine Serie
erscheint einmal mit ihrer naechsten Folge: die zuletzt geaenderte Folge, wenn sie offen und ueber 5 s ist, sonst die
naechste ungesehene danach (am Ende wieder von vorn). Geprueft synthetisch (`-serien-pruefen`, "PRUEFUNG Serien gut");
am Pi Staende zu setzen war nicht freigegeben.

**iOS und macOS** haben jetzt den Stand von tvOS: Erststart (ungekoppelt: Server finden und koppeln, gekoppelt:
Mediathek), Poster-Kacheln, Weiterschauen, Detailseite mit Fassungen, Spuren, Spielbarkeit und Kapiteln
(`GET /dateien/{id}/kapitel`, ein Kapitel spielt ab seinem Anfang). Mac und iPad in voller Breite: Seitenleiste
(Mediathek Alle/Filme/Serien, Server, Adresse & Dateien) mit dem Stapel rechts. Mac: Pfeiltasten waehlen eine Kachel,
Return oeffnet, Esc geht zurueck, ⌘, oeffnet die Einstellungen. Der Erststart laeuft beim Start der App, nicht an der
Ansicht, und laedt Liste und Weiterschauen gleich mit (sonst blieb die Liste ohne sichtbares Fenster leer).

**Einstellungen** (alle Plattformen gleich): Tonsprache, Untertitelsprache ("Aus (nur erzwungene)" oder eine Sprache,
gewaehlt wird nach dem Ton), Glaettung, Server (Name, Rechte, Schluessel, anderen Server waehlen, vergessen),
API & MCP.

**Zuordnung** in der Detailseite: Status mit Sperre und IDs, Grund und Kandidaten aus `GET /pruefen` (die Liste hat
keinen Filter je Titel; die App laedt sie einmal ganz, am Pi 860 Eintraege), Belege mit passt/passt nicht, letzte
Pruefung, wenn der Server sie liefert. "Zuordnung bestaetigen" sendet `PUT /titel/{id}/identitaet {status: bestaetigt}`
(sperrt), ein Kandidat `{tmdb_id}` bzw. `{wikidata_id}` (bei gesperrten Titeln mit `gesperrt: false`). Die Rechte des
Tokens kann der Server nicht nennen; die App merkt sie sich aus dem Kopplungsergebnis und nach einem 403. Ohne
`pflegen` sind die Knoepfe inaktiv.

**UI-Tests** gegen den Pi, alle gruen:

| Ziel | Tests |
|---|---|
| iPhone 17 (iOS) | Erststart ohne Kopplung (Codefeld, Restzeit), Serienansicht (Akte X ein Eintrag, Folge 1 nicht einzeln, Staffel, Detail), Zuordnung |
| iPad Pro 11" | dieselben drei, dazu Seitenleiste und Filter Serien |
| Apple TV 4K (tvOS) | Erststart, Mediathek, Serie mit der Fernbedienung (Folge, runter, Detail, Menu zurueck), Weiterschauen, Zuordnung sichtbar |
| macOS | kein UI-Test; ueber die Steuerung: Mediathek 8 Serien + 218 Titel, Akte X 44 Folgen, Detail mit 12 Kapiteln, 4 Kandidaten |

Bestaetigt wurde genau ein Titel: tit-30 (Blade Runner 2049) im iOS-Test mit `FILMHORT_BESTAETIGEN=tit-30`, danach
"bestaetigt, gesperrt von EnginePflege · TMDB 335984, Wikidata Q21500755". Spaetere Laeufe sehen den Titel bestaetigt
und pruefen nur die Anzeige. Ohne `FILMHORT_BESTAETIGEN` bestaetigt der Test nichts.

## So nachpruefen

    # Token am Pi (nur lesen, abspielen):
    ssh nginuser@192.168.178.148 '/tmp/filmhort-server-neu token anlegen --daten /tmp/filmhort-daten-neu --name Engine --rechte lesen,abspielen'
    # App (Debug), Server nur im Speicher:
    Cinevia.app/Contents/MacOS/Cinevia -server https://192.168.178.148:48443 -server-token <token> \
        -server-pin rWURXs4UPBVHOpmDbgeq2XjhJ5cVZSgahO/5OhTSBfQ= -mediathek-suche blade -titel tit-30 -diagnose
    # Kopplung ueber die Steuerung der App, Code aus /tmp/filmhort-server-neu.log am Pi:
    … -steuerung-port 47861 -steuerung-token t
    curl -X POST -H 'Authorization: Bearer t' -d '{"adresse":"https://192.168.178.148:48443"}' http://127.0.0.1:47861/api/v1/server
    curl -X POST -H 'Authorization: Bearer t' -d '{}' http://127.0.0.1:47861/api/v1/server/kopplung
    curl -X POST -H 'Authorization: Bearer t' -d '{"code":"<code>"}' http://127.0.0.1:47861/api/v1/server/kopplung
    # UI-Tests iOS (Pflege-Token: token anlegen ... --name EnginePflege --rechte lesen,abspielen,steuern,pflegen):
    TEST_RUNNER_FILMHORT_SERVER=https://192.168.178.148:48443 TEST_RUNNER_FILMHORT_PIN=<pin> \
    TEST_RUNNER_FILMHORT_TOKEN=<lesen> TEST_RUNNER_FILMHORT_PFLEGE_TOKEN=<pflegen> \
      xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS -destination 'platform=iOS Simulator,name=iPhone 17'
    # tvOS ebenso mit -scheme Cinevia-tvOS; Selbstpruefung der Serienlogik:
    Cinevia.app/Contents/MacOS/Cinevia -serien-pruefen
