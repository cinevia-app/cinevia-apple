# Spike 8: DTS-Core-Decoder, Tonspurwahl, echte Filme, PGS-Anzeige

Stand 08.11.2026. Auftrag: Ton fuer die Blu-ray-Fassungen, die heute stumm bleiben (zwei von drei Testfilmen),
ohne Fremdcode. Eigener DTS-Core-Decoder nach ETSI TS 102 114 (oeffentlich), dazu Tonspurwahl nach
Systemsprache, Dauerlauf mit echten Filmen und die PGS-Anzeige.

## Antwort

- **DTS-Core laeuft** auf dem Mac (Engine und App) und im tvOS-Simulator, bei DTS-HD MA nur der Core.
  1 % eines Kerns fuer 5.1 bei 48 kHz (Ziel war deutlich unter 10 %).
- **Bit-genau, wo die Norm vollstaendig ist:** gegen die ffmpeg-Referenzen 113-116 dB SNR je Hauptkanal,
  99 dB in der LFE.
- **Echte Discs klingen noch nicht richtig:** Zwei Tabellen, die echte Encoder benutzen, stehen in keiner
  oeffentlichen Fassung der Norm (D.10.1 ADPCM-Koeffizienten, D.10.2 Hochfrequenz-VQ). Blade Runner 2049
  erreicht damit nur 5-10 dB SNR gegen den Core. **Owner-Entscheidung noetig** (unten, Abschnitt
  "Fehlende Tabellen").
- Tonspurwahl, Markierung "nicht spielbar, Umwandler noetig" und PGS-Anzeige sind gebaut und an den echten
  Filmen geprueft.

## Decoder

    CineviaEngine/Sources/DTSCore/   eigenes Modul, auch im Debug-Build mit -O (sonst 78 % CPU im Simulator)
      DTSTables.swift      erzeugt von werkzeuge/dts-tabellen.py aus dem PDF-Text, Anhang D
      DTSHeader.swift      Bitleser, Rahmenkopf (5.4.2), Erweiterungs-Teilstrom (Groesse, ueberspringen)
      DTSCoreDecoder.swift Seiteninformation, Datenfelder, ADPCM, Joint Intensity, Summe/Differenz,
                           32-Band-QMF (C.3.6), LFE-Interpolation (C.3.7), Float32 verschraenkt
    CineviaEngine/Format/AudioFormat.swift   A_DTS -> Float32-LPCM, Kanalbitmap L R C LFE Ls Rs (Cs)
    CineviaEngine/Playback/Feeder.swift      AudioPacketDecoder: Paket -> LPCM vor dem Sample-Buffer

Umfang: Sync 0x7FFE8001 (16 Bit big-endian), alle Teilrahmen und Subsubframes, Huffman- (62 Tabellen),
Blockcodes (Rechenweg aus C.3.2), direkte Codes, Skalenfaktoren 6/7 Bit, Transienten, Joint Intensity,
SUMF/SUMS, beide Filterbaenke (FILTS), LFE 64/128-fach, DSYNC-Pruefung. AMODE 0-9 (bis 5 Hauptkanaele + LFE).
Uebersprungen: Teilstroeme 0x64582025 (XLL/DTS-HD), XCH/X96/XXCH im Core (6.1 und 96 kHz kommen als 5.1/48 kHz),
14-Bit-Form (CD/WAV), Dynamikkompression (RANGE wird gelesen, nicht angewandt), Downmix auf Stereo (das
macht CoreAudio aus der Kanalbitmap).

**Druckfehler in V1.6.1**, vom Generator korrigiert und geprueft (jede Tabelle vollstaendig und praefixfrei):
Tabelle D65 ohne die Stufen ±31/±32 (aus V1.2.1 ergaenzt), in D129 steht "37" zweimal (das zweite ist -37).

**Unklarheiten der Norm**, gegen die Referenz entschieden:

| Stelle | Norm | Entschieden |
|---|---|---|
| ABITS per Huffman (A12-E12) | Tabelle listet "ABITS 1...12" | Wert ist ABITS selbst (mit Versatz -1: DSYNC-Fehler im ersten Rahmen) |
| Ausgabefaktor QMF ("rScale", C.3.6) | offen | 128·√2, dann auf 24 Bit; ohne ihn genau 1/(128·√2) gegen die Referenz |
| ADJ-Index | `arADJ[ch][SEL]` im Pseudocode | je ABITS-Stufe, wie uebertragen |
| Blockcode ausserhalb Stufen^4 | Fehler | gezaehlt, weitergelesen |

### Messung

`engine-probe dts <datei.dts> [referenz.wav]` (Release, M-Mac, ein Kern):

| Datei | Rahmen | DSYNC-Fehler | SNR je Kanal (dB) L R C LFE Ls Rs | CPU |
|---|---|---|---|---|
| dts_51_1536k (ffmpeg) | 750 | 0 | 113,7 113,8 113,9 98,8 113,9 113,6 | 1,2 % |
| dts_51_768k (ffmpeg, Huffman-ABITS) | 750 | 0 | 115,6 115,2 115,6 98,8 114,9 114,8 | 1,2 % |
| dts_20_768k (ffmpeg) | 750 | 0 | 113,5 113,2 | 0,5 % |
| dtshd_ma_51_real_30s (Blade Runner, Core) gegen `-core_only` | 2835 | 0 | 7,3 4,7 5,9 (LFE stumm) 8,4 10,0 | 1,0 % |
| dasselbe gegen die verlustfreie HD-Dekodierung | 2835 | 0 | 5,7 4,2 4,8 - 6,9 8,5 | |

Toleranz der Tests: Hauptkanaele > 100 dB, LFE > 90 dB (Float-Rechnung gegen Festkomma-Referenz).
Dauer: 384 000 Abtastwerte = 8,000 s je Testdatei, 2835 × 512 = 30,24 s beim echten Ausschnitt, wie die Referenz.
In der Engine (Diagnosefeld `audioDecoder`): 0,8-1,1 % CPU am Mac und im tvOS-Simulator, auch im Debug-Build.

### Fehlende Tabellen (D.10.1, D.10.2)

Die Norm schreibt in allen Fassungen von 1.1.1 bis 1.6.1: "Due to its extensive size, this table is not
included here." Die ffmpeg-Testdateien nutzen beide Werkzeuge nicht, echte Encoder schon:

- **Hochfrequenz-VQ** (1024 × 32): Blade Runner kodiert damit die Subbaender 28-31, also 21-24 kHz.
  Ohne Tabelle bleiben sie stumm; hoerbar ist das nicht (die Norm erlaubt das ausdruecklich).
- **ADPCM-Koeffizienten** (4096 × 4): Subband 0 (0-750 Hz) nutzt Praediktion in 42 % aller Faelle, dazu
  einzelne hoehere Baender. Ohne die Koeffizienten fehlt dort das vorhergesagte Signal, der Bass ist
  falsch. Ersatz im Decoder: Praediktor 4. Ordnung, rueckwaerts geschaetzt aus den letzten 32
  rekonstruierten Werten (Levinson-Durbin, immer stabil). Bringt nur 0,5-1,5 dB; Fensterlaengen 16-256
  gemessen, 32 am besten. **Fuer den Verkauf nicht gut genug.**

Wege (Owner-Entscheidung):

1. Die Tabellen aus einer lizenzierten Quelle (DTS-Lizenz bzw. das vollstaendige Normpaket von DTS/Xperi).
   Der Decoder nimmt sie als `DTSCodebooks(adpcm:highFrequency:)` und ist dann vollstaendig.
2. Tabellen aus einer quelloffenen Implementierung uebernehmen (ffmpeg LGPL, libdca GPL): Lizenzfrage, und
   der Auftrag sagt "nicht aus ffmpeg abschreiben". Nicht gemacht.
3. DTS-Spuren vom Umwandler (Server) in AC-3/E-AC-3 wandeln lassen wie TrueHD, der eigene Decoder bleibt
   fuer Spuren ohne ADPCM und als Rueckfall.

Bis dahin spielt die Engine DTS mit der Schaetzung ab, und die Diagnose zeigt "ADPCM geschaetzt n/m".

**Knacken in lauten Szenen (Befund Apple TV 09.11.2026, Engine-Sitzung 11).** Die Schaetzung schaukelte sich in
lauten Szenen auf: der Praediktor ist stabil, aber seine Synthese verstaerkt das Restsignal, das fuer den echten
Praediktor gedacht war, und die eigene Ausgabe geht in die naechste Schaetzung ein. `engine-probe dts` zaehlt jetzt
Werte an der Vollaussteuerung und Spruenge (zweite Differenz ueber dem Zwoelffachen ihres Mittels, "Knackmass") fuer
Decoder und Referenz, dazu Rahmen mit Fehler > Signal. Drei Ausschnitte zu 60 s aus Blade Runner (deutsch, Spur 0:3,
`ffmpeg -ss <t> -map 0:3 -c copy -t 60 -f dts`, Referenz `-core_only 1`):

| Ausschnitt | Variante | Spitze (Ref.) | ueber Vollaussteuerung | SNR L R C (dB) |
|---|---|---|---|---|
| 0:10:00 | bisher | 0,873 (0,659) | 0 | 2,9 2,8 1,8 |
| 0:10:00 | gamma 0,9, Grenze 0,5 | 0,548 | 0 | 3,3 3,2 5,5 |
| 1:40:00 | bisher | **3,816** (0,948) | **28 344** | 0,6 1,0 1,5 |
| 1:40:00 | ohne Vorhersage | 0,947 | 0 | 1,6 1,5 1,1 |
| 1:40:00 | gamma 0,9 | 1,639 | 3 741 | 4,8 4,8 5,0 |
| 1:40:00 | gamma 0,9, Grenze 0,5 | 0,948 | 0 | 4,0 3,8 3,2 |
| 2:30:00 | bisher | 0,049 (0,017) | 0 | 1,5 0,6 7,3 |
| 2:30:00 | gamma 0,9, Grenze 0,5 | 0,017 | 0 | 5,1 4,5 6,8 |

Entschieden: Koeffizienten mit gamma^k daempfen (0,9) und die Vorhersage auf die Haelfte des groessten Betrags der
Vorgeschichte (32 Werte) begrenzen; die Ausgabe zusaetzlich auf +-1 (vorher konnte die Tonausgabe hart abschneiden).
0,75 als Grenze liess noch 232 Werte ueber, 0,85/0,75 noch 97. Die ffmpeg-Testdateien nutzen kein ADPCM und bleiben bei
113 bis 115 dB. Test `lauteSzeneOhneUebersteuerung` (`~/Testdaten/dts/dtshd_ma_51_laut_60s.dts`, ab 1:40:00). Das
Knacken lag damit am Decoder, nicht am Netz (dazu `docs/geraetetest.md` Lauf AG); fuer den Verkauf bleibt der Weg
ueber die Tabellen oder den Umwandler (oben, Owner).

## Tonspurwahl

`AudioTrackChoice` (Playback): beim Oeffnen die erste spielbare Tonspur in den bevorzugten Sprachen des
Systems (`Locale.preferredLanguages` der Reihe nach), sonst die Standardspur, sonst die erste spielbare.
Spielbar: AC-3, E-AC-3, AAC, LPCM bis Stereo, DTS mit Core, TrueHD mit AC-3-Kern (Blu-ray-TS).
Sprachcodes: BCP 47 vor Matroska, ISO 639-2 bibliographisch (`ger`, `fre`) wie terminologisch (`deu`, `fra`).
Nicht spielbar (TrueHD ohne Kern, Unbekanntes): `TrackSummary.note` = "nicht spielbar, Umwandler noetig",
in der Spurliste in Orange. Diagnose: `audioChoice` (z. B. "Systemsprache de"), `audioNotPlayable`.

## Echte Filme

Lokal aus `~/Testdaten/filme` (Dune, Blade Runner nach "fertig" im Log), Mad Max per HTTP vom Pi (ID 194, die
Kopie lief noch). Systemsprache de.

| Film | Ton gewaehlt | nicht spielbar markiert |
|---|---|---|
| Dune (2021) | #5 AC-3 5.1 deu | #2 TrueHD eng, #4 TrueHD deu |
| Blade Runner 2049 (2017) | #4 DTS-Kern 5.1 deu (eng, fra auch spielbar) | - |
| Mad Max Fury Road (2015) | keine (Bild ohne Ton) | #2 TrueHD eng, #3 TrueHD deu |

**5 Minuten Dauerlauf, dann Kapitelsprung und Tonspurwechsel** (`engine-probe abspielen <film> 300 <kapitel> 10`,
Release, Mac):

| Film | Aussetzer | Vorsprung | Kapitelsprung | Tonwechsel | CPU Prozess |
|---|---|---|---|---|---|
| Blade Runner (DTS, lokal) | 0 | 2,8-3,2 s | Kap. 3 (23:29) sofort, 0 Aussetzer | #4 -> #2 DTS | 16 s in 313 s |
| Dune (AC-3, lokal) | 0 | 2,9-4,2 s | Kap. 3 (12:55) | #5 -> #3 AC-3 | 11 s in 313 s |
| Mad Max (nur Bild, HTTP vom Pi) | 0 im Lauf, 1 direkt nach dem Sprung | 2,8-4,3 s | 25:00, nach 2 s wieder voll | - | 13 s in 313 s |

Mad Max hat ueber HTTP insgesamt 5,2 s auf Daten gewartet (324 Lesezugriffe), Dune und Blade Runner
lokal 0,5 bzw. 0,3 s. Ein erster Blade-Runner-Lauf blieb bei 187 s haengen (Videowarteschlange voll, Ton leer). Zu der Zeit wurde
die laufende Binaerdatei neu gebaut; mit einer Kopie lief derselbe Lauf sauber. Kein Engine-Fehler.

**App:** tvOS-Simulator (Debug, HTTP ueber `range-server.py`) und macOS-App (Debug, HTTP; aus der Sandbox
direkt geht nicht, errno 1): Blade Runner mit `-ablauf -spulziel 1409.3` bzw. `2220.9 -untertitel 9`:
spielt, springt, wechselt die Tonspur, 0 Aussetzer, DTS 0,7-1,1 % CPU.

## PGS-Anzeige

`SubtitleImage` setzt die Objekte eines Bildsatzes (Palette schon als RGBA) zu einem Bild zusammen, mit Lage im
Koordinatenraum des Stroms; die Engine veroeffentlicht es als `subtitleImage`, wenn der Bildsatz wechselt
(Untertiteltakt 50 ms), die Oberflaeche skaliert `canvas` (1920×1080) ins Bildrechteck des Videos.
PGS-Spuren sind waehlbar, erneutes Tippen schaltet aus; erzwungene PGS-Spuren werden wie Text vorgewaehlt.
Gemessen (Diagnose `subtitleImage`): Blade Runner, deutsch, Kapitel 3/4: Bilder an 593,857 729×49,
429,766 1061×153, 497,767 922×139 usw., 0 Dekodierfehler, Wechsel und Loeschen im Takt. Am Fernseher noch
nicht angesehen (Geraetetest).

## Nebenbei gefunden

- **Tonformat der vorigen Datei** (Befund der Steuerungssitzung, iOS-Simulator): der Format-Zwischenspeicher
  ueberlebte das Oeffnen; gleiche Spurnummern bekamen das alte Format (LPCM lief als AC-3 6 ch). Behoben,
  von der Steuerungssitzung nachgetestet.
- **Spulen nach dem Ende** spielte ab 0: `play()` direkt nach `seek()` sah noch "ended". Behoben.
