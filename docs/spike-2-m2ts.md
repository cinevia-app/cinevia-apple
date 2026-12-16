# Spike 2 (App-Seite): MPEG-TS/M2TS, MPLS und CLPI, Untertitel, Vorauslesen

Stand 08.11.2026. Frage aus `analyse.md` Abschnitt 6.3 und 12: Kann die App einen Blu-ray-Ordner
(BDMV) direkt spielen, lokal und per HTTP-Range, ohne den Umweg ueber MKV?

Nicht Teil dieses Spikes: der UDF-2.50-Leser. Das Abbild wurde mit `hdiutil attach -readonly` vom
System eingehaengt; die Engine liest BDMV ueber eine Datei-Schnittstelle (`FileProvider`), hinter die
spaeter der UDF-Leser (App oder Server) passt.

## Antwort

**Ja fuer Blu-ray mit H.264 und AC-3/LPCM**, im tvOS-Simulator und auf dem Mac, lokal und per HTTP.
DTS und TrueHD ohne AC-3-Kern bleiben stumm (kein Apple-Decoder), PGS wird gelesen und dekodiert,
aber noch nicht angezeigt.

| Pruefung | Ergebnis |
|---|---|
| Hauptplaylist erkennen | 11 Playlists; `00002.mpls`, 84:06, 17 Kapitel, 1 PlayItem (Clip 00006, 20,2 GB) |
| Spuren aus STN + CLPI | H.264 1080p 23,976; DTS-HD MA deu/eng (nicht abspielbar); AC-3 2.0 eng (Standard); PGS deu ×2; IG |
| Erste Minute abspielen | macOS ohne Fenster (Datei), macOS-App (HTTP, `.mpls`), tvOS-Simulator (HTTP, Ordner): je 60 s ohne Aussetzer, `420v` 1920×1080 BT.709 |
| Spulen ueber EP_map | 5489 Einstiegspunkte; Ziele 600/2700/5040 s landen 0,9/0,64/0,88 s davor, 16 Bilder unsichtbar dekodiert, ein Block gelesen |
| Playlist mit mehreren Items | `00005.mpls` (20 Items, LPCM): Uebergang bei 58,06 s ohne Luecke, Ton und Bild weiter |
| LPCM | 16 und 24 Bit Stereo spielen (vorher nie: Spur hiess `A_PCM/BLURAY`) |
| PGS dekodieren | Spur 4609, erste 5 min: 63 Bildsaetze (32 mit Bild), 0 Fehler, 3658 RLE-Zeilen alle genau objektbreit; ein Bild angesehen: weisse Schrift, schwarzer Rand |
| Text-Untertitel (SRT) | im Simulator sichtbar 1,001–4,0 s und 12,005–15,0 s (Takt des Synchronizers, 50-ms-Raster) |
| Generierte M2TS/TS | HEVC 10 Bit HDR10 + AC-3 + E-AC-3 (192), H.264 + AC-3 (192 und DVB 188), H.264 + LPCM 16/24 Bit: Tests gruen |

## Aufbau

    FileProvider (lokal | HTTP mit JSON-Ordnerliste)
      -> BlurayDisc           index.bdmv, PLAYLIST/*.mpls (parallel geladen), Hauptplaylist
      -> BlurayPlaylistDemuxer  PlayItems nacheinander, Zeitachse ueber alle Items, Sprachen aus STN
           -> TransportStreamDemuxer je Clip (M2TS 192 B; IN/OUT_time, EP_map aus der CLPI)
                PAT/PMT, PES (PTS/DTS, 33-Bit-Ueberlauf), Annex B -> Laengenpraefix,
                Parametersaetze -> avcC/hvcC, AC-3-Syncframes, LPCM-Kopf, PGS roh
      -> (wie Spike 1) VideoFormatFactory, Feeder, Display-Layer, Audio-Renderer
    MediaOpener: Datei -> Demuxers.open (Kennung), .mpls -> Disc drei Ebenen hoeher, Ordner -> Disc

Matroska- und TS-Demuxer teilen das Protokoll `MediaDemuxer`; der Wiedergabeteil kennt den Container
nicht. Fuer die Probe liest der TS-Demuxer, bis jede Videospur 48 DTS und Parametersaetze hat und jede
Tonspur einen ersten Rahmen (hoechstens 24 MB); die Bildrate ergibt sich aus der DTS-Spanne und wird auf
Normraten eingerastet.

**Hauptplaylist:** laengste Spielzeit (auf Sekunden), bei Gleichstand mehr Kapitel, dann weniger Items
(zerstueckelte Playlists zur Verschleierung), dann Name. Auf dieser Disc eindeutig.

**HTTP:** Ordnerliste per GET auf `…/PLAYLIST/` als JSON-Array (Vereinbarung mit `range-server.py`,
im spaeteren Server-Protokoll festzuschreiben). Kleine Dateien mit einem GET ohne Range. Oeffnen der
Disc: 16 Anfragen (index.bdmv, Liste, 11 MPLS gleichzeitig, CLPI, Laenge und erster Block des M2TS).

## Fehler, die erst die echte Disc zeigte

- **END-Segment kam Minuten zu spaet:** Der TS-Demuxer gab ein PES erst beim naechsten PES derselben PID
  aus. Fuer PGS hiess das: das Loeschen eines Untertitels kam erst mit dem naechsten Untertitel. Jetzt
  wird ein PES mit bekannter Laenge sofort ausgegeben.
- **LPCM nie abspielbar:** Der Kopf wurde gelesen, die Spur aber nicht auf `A_PCM/INT/BIG` umbenannt.
- **Tonvorrat zu klein bei LPCM:** 192 Pakete sind bei 5-ms-PES nur 1 s; der Feeder begrenzt den Ton
  jetzt nach Zeit (2 s). Vorsprung mit LPCM vorher 1,6–2 s, jetzt 2,8 s.
- **DTS-Platzhalter:** Spuren ohne Decoder zeigten 8000 Hz/1 Kanal; jetzt Eckdaten aus dem STN.

## Untertitel

- **Text (S_TEXT/UTF8):** Der Feeder sammelt die Cues aller Textspuren (er liest ~2–4 s vor), die
  Engine setzt `subtitleText` im 50-ms-Takt des Synchronizers, die Oberflaeche legt den Text unten
  mittig ins Bildrechteck. Einfache Auszeichnung (`<i>`, ASS-Overrides) wird entfernt.
- **PGS:** `PGSDecoder` liest PCS/WDS/PDS/ODS/END (auch ueber Paketgrenzen und mit `.sup`-Kopf),
  dekodiert die RLE-Bitmaps, rechnet die Palette (BT.709, begrenzter Bereich) nach RGBA mit
  vormultipliziertem Alpha und beachtet Ausschnitt und Erzwungen-Flag. Gehalten werden die Bildsaetze
  der gewaehlten Spur in einem 30-s-Fenster. **Darstellung ist Folgeaufgabe** (siehe `offen.md`).
- engine-probe `pgs <quelle> [spur] [bis-sek]` gibt je Bildsatz Zeit, Position, Groesse, Deckung und
  die RLE-Zeilenpruefung aus.

## HTTP-Vorauslesen

Der Blockleser fordert bei fortlaufendem Lesen die naechsten zwei 4-MiB-Bloecke an, **nacheinander**:
parallel teilten sie sich die Leitung, und der als naechstes gebrauchte Block kam spaeter als ohne
Vorauslesen (erster Versuch: ein Aussetzer von 3 s, siehe unten). Spruenge brechen das Vorauslesen ab.
Dazu puffert die Engine jetzt: Faellt der Vorsprung unter 0,1 s, haelt der Takt an und laeuft ab 1 s
weiter, statt Bilder zu spaet zu zeigen.

Messung mit `range-server.py --mbit N --latenz MS` (gemeinsame Bandbreite fuer alle Anfragen, Latenz je
Anfrage), Release-Build, `engine-probe abspielen`, `ENGINE_VORAUSLESEN=0|2`:

| Datei, Leitung | ohne Vorauslesen | mit Vorauslesen (2) |
|---|---|---|
| Disc 1080p (~30 Mbit/s), 45 Mbit/s, 100 ms, 40 s | 1 Aussetzer; Demuxer wartet 13,5 s in 9 Anfragen; Vorsprung 0,07–4,1 s | 0 Aussetzer; nach dem Oeffnen 0 ms gewartet; Vorsprung 3,2–4,0 s |
| 2160p-Datei (18 Mbit/s, 10 s), 45 Mbit/s, 100 ms | 0 Aussetzer, 6,2 s gewartet | 0 Aussetzer, 5,3 s gewartet |
| 2160p-Datei, 22 Mbit/s, 60 ms | 2 kurze Aussetzer | 2 kurze Aussetzer (parallel statt nacheinander: 1 Aussetzer von 3 s) |
| 2160p-Datei, ungedrosselt | Vorsprung min. 0,01 s | Vorsprung min. 1,07 s |

Lesart: Ist die Leitung kaum schneller als der Film (22 gegen 18 Mbit/s), hilft Vorauslesen nicht, es
schafft keine Bandbreite. Hat sie Reserve, haelt es die Leitung beschaeftigt, waehrend die Warteschlangen
vor den Renderern voll sind, und die Umlaufzeit faellt nur noch beim Spulen an (1,1 s auf 45 Mbit/s).
Die 2160p-Datei ist mit 6 Bloecken zu kurz fuer einen eingeschwungenen Zustand; der Grossteil ihrer
Wartezeit faellt beim Oeffnen an (Kopf, Cues am Ende, zurueck).

Rechenzeit: Der TS-Demuxer (Release) zerlegt 10 min der Disc (2,2 GB) auf dem Mac in 24 s, also etwa
25-mal schneller als Echtzeit. Auf dem Apple TV ungemessen.

## Werkzeuge

- `engine-probe playlists <ordner>`, `info|spulen|abspielen|pgs` nehmen Ordner und `.mpls` an;
  `abspielen <quelle> [sek] [ziel] [nachlauf]`.
- `range-server.py`: Unterpfade, Ordnerliste als JSON, `--freigabe name=pfad` fuer eingehaengte Abbilder
  (nichts wird kopiert), `--mbit`, `--latenz`, `--adresse`.
- App: Startargument `-untertitel <nr>`, `-spulziel <sek>`; Blu-ray-Ordner im Dateidialog (iOS/macOS),
  auf tvOS als URL mit `/`.
- Tests: 47 (TS-Dateien, Annex B, MPLS/CLPI synthetisch nach BD-ROM-Aufbau, Hauptplaylist, PGS-RLE,
  Bildsatz ueber Paketgrenzen, Text-Cues).
