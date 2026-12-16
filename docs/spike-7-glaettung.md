# Spike 7: Bewegungsglaettung (23,976 -> 59,94 fps) live mit dem VideoToolbox-Frame-Prozessor

Stand 08.11.2026, gemessen auf dem Mac baumac (Apple M5 Max, 128 GB, macOS 27.2, Xcode 27.1). Frage des Owners:
"60 Bilder pro Sekunde butterweich" als Opt-in, live in der Engine, mit Apples `VTFrameProcessor`
(`VTFrameRateConversionConfiguration`, `VTLowLatencyFrameInterpolationConfiguration`).

## Antwort

**Ja fuer 1080p auf dem Mac, nein fuer 4K live, und auf tvOS nur die kleine Variante (ungeprueft).**

- 1080p HDR10 laeuft in beiden Modi mit 59,94 Ausgabebildern je Sekunde, ohne verspaetete Bilder, PQ und BT.2020 bleiben
  bis zum angezeigten Bild erhalten (`displayedPixelBuffer`: `RGhA 1920x1080 SMPTE_ST_2084_PQ ITU_R_2020`).
- 2160p schafft der M5 Max mit `hoheQualitaet` nur 46-50 Bilder/s (50 ms je Bildpaar), fast alle Bilder kommen zu spaet;
  die Engine schaltet nach 90 verspaeteten Bildern selbst auf den normalen Weg zurueck. `niedrigeLatenz` ist von Apple auf
  2 073 600 Bildpunkte (1080p) begrenzt. **4K braucht die Vorausberechnung** (unten).
- tvOS: `VTFrameRateConversionConfiguration` gibt es dort nicht (`API_UNAVAILABLE(tvos)`), nur
  `VTLowLatencyFrameInterpolationConfiguration` ab tvOS 26, Ausgabe 8 Bit 4:2:0. Ob `isSupported` am Apple TV 4K wahr ist
  und ob der Chip 1080p in Echtzeit schafft, kann nur der Geraetetest zeigen (`-glaettungsprobe`, siehe unten).
  Im Simulator fehlt die ganze API (`#if !TARGET_OS_SIMULATOR` im Header).

## Was gebaut wurde

| Teil | Datei |
|---|---|
| Faehigkeitsprobe (`isSupported`, Pixelformate, Grenzen, Dauer von `startSession`) | `CineviaEngine/Sources/CineviaEngine/Glaettung/GlaettungsProbe.swift` (Erweiterung von `DecoderProbe`) |
| Zweiter Videoweg | `CineviaEngine/Sources/CineviaEngine/Glaettung/BildratenWandler.swift` |
| Zuschalten | `PlaybackEngine.glaettung: Glaettung` (`aus`, `niedrigeLatenz`, `hoheQualitaet`), `glaettungAktiv`, `glaettungProblem`; `Feeder.Config.wandler` |
| Startargumente der App | `-glaettung <modus>`, `-glaettungsprobe` (Ausgabe `PROBE Glaettung …`) |
| Messung | `engine-probe glaettungsprobe`, `engine-probe glaettung-offline <datei> <modus> [bilder]`, `engine-probe glaettung <datei> <modus> [sek]` |

### Der zweite Videoweg

    Feeder (komprimierte CMSampleBuffer in Decodierreihenfolge, DoNotDisplay vor dem Spulziel)
      -> BildratenWandler.submit
         -> VTDecompressionSession, Ausgabe im Quellformat des Prozessors (RGhA bzw. 420v, IOSurface)
         -> Sortierpuffer nach PTS (Tiefe 4; der Decoder liefert in Decodierreihenfolge)
         -> Paar (vorheriges, aktuelles Bild) -> Rasterzeiten der Ausgabe im Intervall
            Phase < 0,05 oder > 0,95: Quellbild durchreichen (neue PTS auf dem Raster)
            sonst: VTFrameProcessor erzeugt die Zwischenbilder (1-3 je Paar, Phasen als Float)
         -> Zielpuffer aus einem CVPixelBufferPool, Farbattachments vom Quellbild (PQ, BT.2020, Mastering, CLL)
         -> CMSampleBuffer (Formatbeschreibung aus dem Pixelpuffer) in PTS-Reihenfolge
      -> Feeder.drain: dequeue, solange der Renderer bereit ist -> AVSampleBufferVideoRenderer.enqueue
      Takt unveraendert ueber den AVSampleBufferRenderSynchronizer (Ton)

Ausgaberaster: 25 fps -> 50 fps (1/50 s), alles andere unter 48 fps -> 59,94 fps (1001/60000 s). Quellen ab 48 fps
werden nicht gewandelt (`GlaettungFehler.quelleSchnellGenug`). Matroska-Zeitstempel sind auf 1 ms gerundet, deshalb
fallen je Intervall mal 2, mal 3 Rasterzeiten an; das Raster bleibt exakt. Beide Prozessoren nehmen je Aufruf eine
beliebige Zahl von Phasen (bei `niedrigeLatenz` auch mehr oder weniger als `numberOfInterpolatedFrames`, geprueft mit
1 und 3 bei 2 Phasen); die Zeit je Aufruf haengt kaum von der Zahl der Zwischenbilder ab.

Spulen: `reset()` verwirft alles, spaete Callbacks tragen eine alte Generation. Nach dem Spulen auf einen CRA melden die
ersten Bilder `kVTVideoDecoderReferenceMissingErr` (RASL ohne Referenz); die Display-Layer verwirft solche Bilder
stillschweigend, der Wandler zaehlt sie (`referenzFehlt`, 2 je Spulvorgang in der Testdatei) und laesst sie aus.

Rueckfall: Kommen seit dem letzten Start 90 Ausgabebilder nach ihrer PTS beim Renderer an (`videoLate`), schaltet die
Engine fuer diese Datei auf den normalen Weg (`glaettungAktiv = aus`, `glaettungProblem` nennt die Zahlen) und spielt
an der Stelle weiter. Ein neuer Wert in `glaettung` oder das naechste `open` hebt die Sperre auf.

## Faehigkeitsprobe auf dem Mac (`engine-probe glaettungsprobe`)

| Konfiguration | isSupported | Pixelformate | Grenzen | startSession |
|---|---|---|---|---|
| `VTFrameRateConversionConfiguration` (hoheQualitaet), Revision 1 | ja | nur `RGhA` (64 Bit RGBA Half-Float) | keine Angabe (`maximumDimensions` nil); 1080p und 2160p angenommen | 1080p 11,7 s beim ersten Mal, danach 0,3-0,7 s; 2160p 10,5 s, danach 0,5 s |
| `VTLowLatencyFrameInterpolationConfiguration` (niedrigeLatenz), 1-4 Zwischenbilder | ja | nur `420v` (8 Bit 4:2:0 Video Range) | `maximumDimension`=1920, `maximumPixelCount`=2 073 600 (API ab macOS/iOS/tvOS 27); 2160p-Sitzung startet scheinbar (0 ms), jeder Aufruf scheitert mit -19730 "Processor is not initialized" | 1080p 0,85 s beim ersten Mal, danach 35-60 ms |

Die lange erste Einrichtung je Groesse (Modell wird uebersetzt) ueberdauert Prozessstarts (Cache des Systems).
Die Engine richtet den Wandler deshalb abseits des Hauptthreads ein; die Wiedergabe startet erst danach.

Beide Konfigurationen verlangen ein bestimmtes Pixelformat; der Decoder wird direkt darauf eingestellt
(`imageBufferAttributes` = `sourcePixelBufferAttributes`), es gibt keine Zwischenkopie. Folgen:

- hoheQualitaet: der Decoder wandelt 10-Bit-YCbCr nach RGBA Half-Float; das kostet CPU (siehe Tabelle) und
  Speicher (ein 4K-Bild = 66 MB, als IOSurface nicht im RSS sichtbar). PQ bleibt als Transferfunktion am Puffer.
- niedrigeLatenz: Ausgabe 8 Bit. HDR10 behaelt PQ/BT.2020 als Attachments, verliert aber 2 Bit Aufloesung je
  Kanal (Banding-Risiko in dunklen Verlaeufen, am Fernseher zu pruefen).

Waehrend der Prozessor arbeitet, nimmt er den Eingangsbildern ihre Attachments und setzt sie danach zurueck. Ein
zweiter, paralleler Aufruf sah das gemeinsame Bild deshalb ohne Farbangaben (`CMSampleBufferCreateReadyWithImageBuffer`
-12743). Die Aufrufe laufen deshalb nacheinander (`maxInArbeit = 1`; ein zweiter brachte ohnehin keinen Durchsatz:
109 statt 113 Bilder/s). `endSession` unmittelbar nach dem Completion-Handler stuerzt in VideoToolbox ab
(`FigSimpleMutexLock` auf NULL, zweimal bei 2160p); die Sitzung wird deshalb erst 0,5 s nach dem letzten Aufruf beendet.

## Messwerte

### Ohne Renderer (`engine-probe glaettung-offline`, 96 Quellbilder, so schnell wie moeglich)

| Datei | Modus | Einrichtung | ms je Aufruf (Mittel / max) | Ausgabebilder/s | Latenz Einreichen -> Intervall fertig |
|---|---|---|---|---|---|
| HEVC 1080p23,976 HDR10 | hoheQualitaet (normal) | 475 ms | 17,0 / 67,6 | 141,6 | 183 ms |
| HEVC 1080p HDR10 | hoheQualitaet (`quality`, `ENGINE_GLAETTUNG_QUALITAET=1`) | 469 ms | 21,1 / 100,5 | 115,7 | 226 ms |
| HEVC 1080p HDR10 | niedrigeLatenz | 177 ms | 36,1 / 45,2 | 69,0 | 394 ms |
| HEVC 2160p HDR10 | hoheQualitaet (normal) | 651 ms | 50,4 / 118 | 49,4 | 551 ms |
| HEVC 2160p HDR10 | hoheQualitaet (`quality`) | 654 ms | 58,3 / 145 | 42,8 | 640 ms |
| HEVC 2160p HDR10 | niedrigeLatenz | 110 ms | -19730 bei jedem Aufruf (Groessengrenze) | - | - |
| H.264 720p25 | hoheQualitaet | 12,7 s (erstes Mal 720p) | 17,3 / 132 | 106,9 (Ziel 50) | 197 ms |
| H.264 720p25 | niedrigeLatenz | 720 ms | 3,4 / 4,0 | 541,9 (Ziel 50) | 34 ms |

Ein Aufruf = ein Bildpaar mit 2 (bei 25 fps: 1) Zwischenbildern. Die Zeit je Aufruf aendert sich kaum mit der Zahl
der Zwischenbilder; der Fluss wird einmal je Paar berechnet. `quality` kostet 20 % mehr und sieht im Mittelwert-Test
nicht anders aus; die Engine nimmt `normal`.

### Live (`engine-probe glaettung`, PlaybackEngine ohne Fenster, Ton laeuft, 9-12 s)

| Datei | Modus | Ausgabebilder/s | verspaetet | CPU des Prozesses | RSS | Latenz | Anmerkung |
|---|---|---|---|---|---|---|---|
| 1080p HDR10 | aus | 24 (komprimiert) | 0 | 1-2 % | 60 MB | - | Vergleichswert |
| 1080p HDR10 | niedrigeLatenz | 59,2-60 | 0 von 741 | 10-11 % | 81-87 MB | 375 ms | 35,5 ms je Aufruf; Spulen ok |
| 1080p HDR10 | hoheQualitaet | 59-61 | 0 von 722 | 35-42 % | 83-87 MB | 270 ms | 15-17,5 ms je Aufruf; Spulen ok |
| 2160p HDR10 | aus | 24 (komprimiert) | 0 | 1 % | 75 MB | - | |
| 2160p HDR10 | hoheQualitaet | 46-50 | 406 von 434 | 155-175 % | 132 MB | 560 ms | 50 ms je Aufruf, Ausgabewarteschlange leer; Rueckfall nach 90 verspaeteten (3-5 s) |
| 2160p HDR10 | niedrigeLatenz | - | - | - | - | - | `glaettungProblem`: hoechstens 2 073 600 Bildpunkte |
| 720p25 H.264 | niedrigeLatenz | 49,4 (Ziel 50) | 0 | 3 % | 55 MB | 203 ms | |
| 720p25 H.264 | hoheQualitaet | 47,1 (Ziel 50) | 0 | 39 % | 66 MB | 275 ms | |

CPU aus `ps -o %cpu` (ein Kern = 100 %). GPU: `powermetrics` braucht sudo; `ioreg -c IOAccelerator` liefert
"Device Utilization %" ohne sudo, zeigt auf diesem Host aber schon ohne Wiedergabe 40-80 % (andere Nutzer der GPU),
kein verwertbarer Unterschied zwischen den Laeufen. Die Zeit je Aufruf ist die bessere Groesse.

### App (macOS, Fenster, Datei per HTTP, `-diagnose`)

| Modus | Ausgabebilder in 30 s | verspaetet | angezeigtes Bild (`displayedPixelBuffer`) |
|---|---|---|---|
| hoheQualitaet 1080p | 1799 | 19 (Anlauf) | `RGhA 1920x1080`, Transfer `SMPTE_ST_2084_PQ`, Primaries `ITU_R_2020` |
| niedrigeLatenz 1080p | 1797 | 8 (Anlauf) | `420v 1920x1080`, Transfer `SMPTE_ST_2084_PQ`, Primaries `ITU_R_2020` (8 Bit) |
| aus (Vergleich) | 720 komprimiert | 0 | `&xv0 1920x1080` (10 Bit, verlustbehaftet gepackt), Transfer `SMPTE_ST_2084_PQ`, Primaries `ITU_R_2020` |

Alle drei Laeufe spielten die 30-s-Datei bis `ended`; die PQ-Transferfunktion steht in allen Faellen am angezeigten Bild.

Ohne Fenster (engine-probe, App per Shell gestartet) liefert `displayedPixelBuffer()` nil; der Renderer verbraucht die
Bilder trotzdem nach Takt, deshalb taugt engine-probe fuer Bildrate und Last.

### Bild fuer Bild gegen den normalen Weg

`glaettung-offline` dekodiert dieselben 96 Bilder zusaetzlich ueber eine normale `VTDecompressionSession` im Format der
Display-Layer (`x420` fuer 10 Bit) und vergleicht:

- Durchgereichte Bilder (gleiche PTS wie ein Quellbild) gegen die Referenz, nach `VTPixelTransferSession` nach `RGhA`:
  Mittelwerte je Kanal identisch, groesste Abweichung je Bildpunkt 0,0000. Die RGBA-Umsetzung des Decoders ist dieselbe
  wie die von VideoToolbox selbst, keine Farbverschiebung.
- Zwischenbilder: Mittelwert je Kanal liegt zwischen den Nachbarn (Toleranz 0,01): 0 von 236 (1080p, beide Modi) und
  0 von 236 (2160p hoheQualitaet) ausserhalb.
- Attachments aller Ausgabebilder: `P=2020 T=2084_PQ M=2020 Mastering=true CLL=true`, wie die Referenz.
- 8 Bit bei niedrigeLatenz: Mittelwerte weichen um 0,002 von der 10-Bit-Referenz ab (Rundung), Attachments gleich.

### Mit echten Filmen (Spike 9, 08.11.2026)

Dune (2021, H.264 1080p24, AC-3 5.1) und Blade Runner 2049 (H.264 1080p24, DTS-HD MA ueber den DTS-Kern), beide per
HTTPS vom Pi ueber die Mediathek (`-titel`), macOS-App mit Fenster, Debug, `-diagnose`:

| Lauf | Dauer | glaettungAktiv | glaettungProblem | Aussetzer | verspaetet | Vorsprung | CPU Prozess |
|---|---|---|---|---|---|---|---|
| Dune, hoheQualitaet | 180 s | aus | `startSession` -19730 (VTFrameProcessorUnknownError) | 0 | 0 | 2,9-4,2 s | 3,5-14,7 %, Mittel 6,1 % |
| Blade Runner 2049 (DTS), hoheQualitaet | 180 s | aus | `startSession` -19730 | 0 | 0 | 2,5-3,2 s | 4,3-9,4 %, Mittel 6,4 %; DTS-Kern 0,9 % |
| Dune, niedrigeLatenz | 120 s | aus nach 2 s | "Frame-Prozessor scheitert: 40 von 40 Aufrufen (-19740 …), Glaettung abgeschaltet" | 0 | 0 | 1,3-4,2 s | 3,7-15,7 %, Mittel 8,1 % |

**Die Glaettung lief in keinem Lauf.** Ursache ist die Umgebung, nicht der Code: dieselbe VM (VirtualMac2,1, M5 Max
virtuell), in der Spike 7 gemessen wurde, liefert heute auch mit dem Stand a9086a2 (Spike 7) und der Testdatei von damals
`startSession` -19730 fuer `VTFrameRateConversionConfiguration` (1080p und 2160p, beide Qualitaetsstufen). Bei
`VTLowLatencyFrameInterpolationConfiguration` startet die Sitzung, jeder Aufruf scheitert mit -19740
(VTFrameProcessorProcessingError, darunter -6). Im Log: `IOServiceMatchingfailed for: AppleM2ScalerParavirtDriver`.
`isSupported` meldet weiter fuer beide ja.

Gefunden dabei: Fuer dauerhaft scheiternde Aufrufe gab es keinen Rueckfall; es kamen nur die durchgereichten Bilder an
(engine-probe: 12 statt 24 Bilder/s). Jetzt schaltet die Engine ab 24 Fehlern (mehr als die Haelfte der Aufrufe) ab und
spielt normal weiter, wie beim Rueckfall wegen Ueberlast.

Offen: die Messung mit echten Filmen wiederholen, sobald der Prozessor in der VM wieder geht (oder auf einem echten Mac),
und am Apple TV (`geraetetest.md`).

## Schnitte (Engine-Sitzung 19)

Befund des Owners (Blade Runner 2049, hoheQualitaet, MacBook Pro 120 Hz): an Schnitten erschienen Mischbilder aus dem
letzten Bild der alten und dem ersten der neuen Einstellung. Der Frame-Prozessor rechnet zu jedem Paar Zwischenbilder.

**Erkennung** (`Glaettung/Schnitterkennung.swift`): je dekodiertem Bild eine Signatur aus der Luma-Ebene, 32 x 18 Bloecke
mit je 16 Punkten und ein Histogramm mit 32 Faechern (8 oder 16 Bit je Wert, BGRA). Die Abtastung und der Vergleich
rechnet das Modul `Bildmerkmale`, auch im Debug-Build mit -O, auf einer eigenen seriellen Warteschlange (nicht im
Dekoder-Callback, Reihenfolge bleibt); siehe "Rechenzeit und Sicherheitsnetz". Je Paar drei Masse: Histogramm-Abstand (halbe L1-Summe), mittlere Blockdifferenz, Sprung der mittleren
Helligkeit; Wert = der groessere von Histogramm-Abstand und dreifacher Blockdifferenz.

| Urteil | Bedingung | Wirkung |
|---|---|---|
| `schnitt` | Histogramm-Abstand ab 0,55, oder Wert ab 0,12 und mindestens 4 x Median der Grundlinie (mindestens zwei Werte) | altes Bild bis zum Schnitt |
| `helligkeitssprung` | Helligkeit springt um 0,12 und Wert mindestens 2,5 x Median | wie Schnitt |
| `nachlauf` | nach einem Schnitt: Wert ab 0,10 und 2,5 x Median, hoechstens 3 Paare | wie Schnitt |
| `interpolieren` | sonst | Zwischenbilder wie bisher |

Die Grundlinie ist der Median der letzten acht Paare (Untergrenze 0,02): schnelle Bewegung hebt sie, ein Schnitt ist
ein Ausreisser. Ein Schnitt beginnt eine neue Grundlinie, die Paare danach zaehlen gegen die neue Einstellung.
**Am Schnitt** zeigt jede Rasterzeit vor dem ersten Bild der neuen Einstellung das alte Bild, ab dort das neue; die
Zeitstempel bleiben im 59,94-Raster (`BildratenWandler.plan`). Kein Prozessor-Aufruf fuer dieses Paar.
Ueberblendungen bleiben interpoliert (jedes Paar aendert wenig, der Prozessor blendet weich), Abblenden auf Schwarz auch.
`GLAETTUNG_SCHNITTE=0` schaltet die Erkennung ab (Vergleich).

**Kalibrierung** mit `engine-probe schnitte` (dekodiert ohne Frame-Prozessor, auch im VM) und dem Kontaktbogen
(`SCHNITTE_BILDER=bogen.png`: altes und neues Bild je Schnitt und je Grenzfall), je 1500 Bilder:

| Ausschnitt | Median je Paar | Schnitte | Bemerkung |
|---|---|---|---|
| Blade Runner 2049 ab 6020 s (Nebel) | 0,006 | 8 | zwei Schnitte im Nebel mit Wert 0,19 und 0,25; eine Schwelle von 0,30 verpasste sie |
| Mad Max Fury Road ab 3000 s | 0,021 | 25 | ein Schnitt mit 0,15 (dunkles Inneres auf Gesicht) |
| Mad Max Fury Road ab 4500 s (Verfolgung, Zoom auf Haende und Augen) | 0,016 | 15 + 1 Helligkeitssprung | ohne neue Grundlinie hielt der Zoom nach dem Schnitt 20 Paare lang an, jetzt eins |
| Dune ab 2000 s | 0,007 | 10 | |

Auf dem Kontaktbogen waren alle erkannten Schnitte echte Schnitte; die Grenzfaelle darunter (bis 7,5 x Median) gehoerten
zur selben Einstellung oder waren Abblenden.

**Guetemass des Prozessors:** VideoToolbox liefert keins. `VTFrameRateConversionParameters` nimmt einen vorberechneten
Fluss, gibt aber nur die Zielbilder zurueck; `VTOpticalFlow` liefert Vorwaerts- und Rueckwaertsfluss ohne Vertrauenswert.
Ein eigener Abgleich (Vorwaerts- gegen Rueckwaertsfluss) braeuchte einen zweiten Prozessor-Aufruf je Paar, wo der Durchsatz
schon knapp ist (M5 Max 113 Bilder/s); daher kein Rueckfall bei grossem Fluss-Fehler (docs/offen.md 0u).

**Zaehler:** `diagnose_lesen` `glaettung_zahlen` (`schnitte_erkannt`, `helligkeitsspruenge`, `nachlauf`, `interpoliert`,
`wiederholt`, `letzter_schnitt_s`, `signatur_us`), HUD-Zeile "Glaettung … · Schnitte n (wiederholt, interpoliert)",
`engine-probe glaettung` Zeile `SCHNITTE`, Engine-Test `SchnittTests` (synthetische Folge mit zwei Schnitten, schnelle
Bewegung, Blitz, Ueberblendung, Plan am Schnitt).

## Rechenzeit und Sicherheitsnetz (Befund 8051163)

Befund des Owners (Debug-Build 8051163, Blade Runner 2049 ab 6000 s, MacBook Pro 120 Hz): hoheQualitaet wurde angenommen,
aber sofort wieder abgeschaltet, "Geraet kommt nicht nach: 92 von 232 Bildern zu spaet"; mit 503f73c (ohne
Schnitterkennung) lief es dauerhaft.

**Rechenzeit** (`SignaturZeitTests`, 3840 x 2160, Debug-Build wie beim Entwickeln):

| | vorher (Swift-Schleife im Engine-Modul, ohne -O) | jetzt (`Bildmerkmale`, -O) |
|---|---|---|
| Signatur 10 Bit | 1334 µs je Bild, im Dekoder-Callback | 45 µs, eigene Warteschlange |
| Signatur 8 Bit | 1197 µs | 34 µs |
| Urteil je Paar (Vergleich unter dem Lock des Wandlers) | 107 µs | 1,5 µs |

Verkleinert wird nicht das ganze Bild: abgetastet werden nur 128 x 72 Luma-Punkte an einem festen Gitter (9216 Lesezugriffe),
Blockmittel und Histogramm daraus. vImage oder Metal muessten alle 8 Mio. Werte eines 4K-Bildes lesen und waeren teurer als
die Punktabtastung. Ergebnis auf Blade Runner ab 6020 s unveraendert (8 Schnitte, Release 44 µs je Bild).

**Sicherheitsnetz** (`Glaettung/GlaettungsNetz.swift`): bisher zaehlte jedes zu spaete Ausgabebild seit dem Start, ab 90
schaltete die Engine ab, auch im Anlauf (Wandler fuellt sich, Anzeigemodus schaltet um, Display kurz dunkel) und bei
vereinzelten Ausreissern einer langen Wiedergabe. Jetzt:

- **Anlauf 3 s** (und mindestens 60 ausgegebene Bilder) nach Start, Spulen, Weiterlaufen nach Pause oder Puffern und nach jedem Umschalten des Anzeigemodus
  (Mac `CGDisplaySetDisplayMode`, tvOS `AVDisplayManagerModeSwitchStart`): nicht gewertet, nur gezaehlt.
- Danach **gleitendes Fenster von 6 s**: das Netz urteilt erst bei mindestens 90 deutlich zu spaeten Bildern (mehr als
  eine Bilddauer) und mindestens 25 % der ausgegebenen; Standard ist melden (siehe zweiter Befund).
- `glaettung_zahlen.sicherheitsnetz` nennt `urteil` (anlauf, beobachtet, abgeschaltet), `anlauf_grund`,
  `zu_spaet_im_anlauf`, `fenster_zu_spaet`/`fenster_ausgegeben`, `hoechster_anteil` und den `grund`; nach dem Abschalten
  bleiben die letzten Zahlen des Wandlers stehen (`wandler_aktiv: false`). Engine-Test `GlaettungsNetzTests` (Anlauf wie im
  Befund, zu langsames Geraet, Ausreisser ueber 20 Minuten, Anzeigemodus, kurzer Einbruch).

**Zweiter Befund (Debug-Build 20c9adf):** wieder abgeschaltet, "90 von 90 Bildern in 2 s zu spaet", der Renderer verwarf
nichts, `ohne_signatur` 131. Daraus folgt dreierlei:

- **Die Rechenzeit war nicht die Ursache.** hoheQualitaet dekodiert nach `RGhA` (Half-Float RGBA); dafuer las die Signatur
  nichts (nur YUV und BGRA), jedes Bild blieb ohne Signatur, die 1,3 ms fielen in diesem Modus nie an. Damit wirkte auch
  die Schnitterkennung in hoheQualitaet nicht (`schnitte_erkannt` 0). Jetzt liest `Bildmerkmale` auch `RGhA` (Luma als
  gewichtete Summe der kodierten Werte, 61 µs je 4K-Bild). `engine-probe schnitte` mit `SCHNITTE_FORMAT=RGhA`: Blade Runner
  ab 6020 s dieselben 8 Schnitte (Werte etwas hoeher), Mad Max ab 4500 s 16 statt 15 Schnitte und 1 Helligkeitssprung.
- **Der Massstab:** der Vergleich lief schon gegen den Takt des Renderers (der haengt am Synchronizer), aber jedes Bild,
  das auch nur eine Mikrosekunde nach seiner PTS ankam, zaehlte; wie weit, wusste niemand. Der Feeder misst jetzt
  Verspaetung und Vorsprung in ms; als zu spaet zaehlen nur Bilder, die mehr als eine eigene Bilddauer nach ihrer PTS
  ankamen. Der Anlauf endet erst nach 60 ausgegebenen Bildern.
- **Nur melden:** bis die Ursache am Geraet klar ist, meldet das Netz (`urteil` "wuerde_abschalten", `meldungen`, `grund`)
  und laesst die Glaettung an; `GLAETTUNG_NETZ=abschalten` schaltet wie vorher ab.

Die Zaehlung ist dieselbe wie in 503f73c, und am Wandler hat sich zwischen 503f73c und 20c9adf ausser der Schnitterkennung
nichts an Zeitstempeln oder Ablauf geaendert. Neu ist seither (8e6878f), dass beim Einschalten der Glaettung im Vollbild
der Anzeigemodus umschaltet; `CGDisplaySetDisplayMode` haelt die Darstellung an, der Takt laeuft weiter. Holt der Wandler
mit knapp mehr als Echtzeit den Rueckstand danach nicht mehr auf, kaeme jedes Bild zu spaet. Das ist eine Vermutung; der
naechste Lauf zeigt es an `verspaetung_ms_mittel` (wenige ms: knapp im Takt; Hunderte: Rueckstand) und an `anlauf_grund`
(Pruefung "Glaettung: Abstand zum Takt" in `kadenz-pruefen.py`).

## Latenzgrenze, Renderer-Sicht, Verlauf (Befund 36bca63)

Befund des Owners (Debug-Build 36bca63, MacBook Pro, Blade Runner 2049 hoheQualitaet, Vollbild 120 Hz): zu Beginn 60/s
gezeigt, nichts verworfen, aber das Netz meldete "90 von 92 Bildern 148 ms zu spaet"; nach 7,5 Minuten verwarf der
Renderer 28,5 Bilder/s, gezeigt 21/s, Verspaetung beim Einreihen 796 ms. Der Wandler fiel also stetig zurueck: der
Prozessor laeuft nacheinander (`maxInArbeit` 1) und schaffte knapp weniger als ein Paar je Quellbild (41,7 ms). Die
Warteschlangen sind begrenzt (16 Ausgabebilder, 3 Paare, 6 Dekodierungen); was waechst, ist der Abstand zum Takt.

- **Latenzgrenze** (`BildratenWandler.Aufholen`): vor jedem Paar mit Zwischenbildern der Vorsprung der ersten
  Zwischenzeit zum Takt der Wiedergabe. Liegt er unter der geschaetzten Prozessorzeit (gleitend) plus einem
  Ausgabebild, rechnet der Wandler keine Zwischenbilder, sondern legt das naechstliegende Quellbild auf das Raster
  (wie 3:2 ohne Glaettung), ohne Prozessor-Aufruf, bis der Vorsprung wieder zwei Ausgabebilder ueber der Grenze liegt.
  Lieber einzelne Paare ohne Zwischenbilder als alles verspaetet und verworfen. `GLAETTUNG_AUFHOLEN=0` schaltet sie
  zum Vergleich ab. Simuliert (`LatenzgrenzeTests`): 43 ms je Paar faellt ohne Grenze in 10 Minuten ueber eine Sekunde
  zurueck; mit Grenze bleibt jedes Zwischenbild vor seinem Takt, unter 5 % der Paare ohne Zwischenbilder; 80 ms je
  Paar: etwa jedes zweite.
- **Sicherheitsnetz aus Renderer-Sicht:** zu spaet = vom Renderer verworfen (`AVVideoPerformanceMetrics`, alle 0,5 s,
  dieselbe Quelle wie `renderer_verworfen` im HUD), gegen die eingereichten Bilder; ab 90 im Fenster und 25 % schaltet
  es wieder ab (`GLAETTUNG_NETZ=melden` meldet nur). Ohne diese Zaehler urteilt es nicht. Die Messung beim Einreihen
  steht getrennt als Pipeline-Latenz (`pipeline_*`).
- **Verlauf** alle 10 s in `glaettung_zahlen.verlauf` (hoechstens 15 Minuten): Paare, interpoliert, uebersprungen,
  Prozessor-ms (Mittel, Max), Latenz, Signatur-µs, kleinster Vorsprung, Warteschlangen (Paare, Ausgabe, Dekodierungen,
  Sortierpuffer) und Speicher (phys_footprint). `kadenz-pruefen.py` druckt ihn als Tabelle. Damit zeigt ein Lauf von
  10 Minuten, ob die Prozessorzeit mit der Zeit steigt (Waerme, Speicher) oder von Anfang an knapp ist.
- **RGhA-Signatur und vImage:** auf echtem Material (Blade Runner, 600 Bilder 1080p RGhA, Release, VM) kostet die
  Punktabtastung 96 µs je Bild, `vImageScale_ARGB16F` auf 128 x 72 1532 µs (liest alle 16 MB). 2 x 2 statt 4 x 4 Punkte je
  Block sparen ein Drittel (62 µs), verschieben aber die Erkennung (Mad Max 15 statt 16 Schnitte); bleibt bei 4 x 4. Am
  Mac 245 µs je Quellbild auf eigener Warteschlange sind rund 0,6 % eines Kerns, fuer den Durchsatz ohne Belang. Die
  14 µs aus dem Befund 20c9adf waren keine 420v-Messung, sondern die Rueckkehr ohne Signatur.
- **Debug gegen Release:** die Engine-Pakete laufen im Debug-Build ohne -O (nur `Bildmerkmale`, `Halbbildrechnung` und
  `DTSCore` mit -O). Konfiguration **Release-Test** (Schema `Cinevia-macOS-Release-Test`): optimiert wie Release, mit
  dem Testbetrieb der Startargumente (Bedingung `TESTBETRIEB`), nicht fuer Archive des App Store oder Direktvertriebs.

## Automatik, Weiche, Ruhe, Kadenz-Urteil (Auftrag Engine 18, Befunde 68af257 und 206b016)

Der Kunde stellt nichts ein. Begruendungen der Schwellen in `offen.md` 0v.

- **Probe** (`GlaettungsEchtzeitProbe`): beim ersten Start je Geraet und nach jedem OS-Update im Hintergrund, je Modus
  und Klasse (1080p, 2160p) Einrichtung und 30 Aufrufe mit synthetischen Bildern (zwei Zwischenbilder, Phasen 0,4/0,8
  wie 23,976 -> 59,94), Frist 40 s je Konfiguration, 150 s gesamt. Scheitern die Aufrufe, steht der Code des Prozessors
  im Grund (`-19740 x30`). Gemerkt in `app.glaettung.probe`; `ms_laufend` je Modus und Klasse aus der Wiedergabe.
  `engine-probe glaettungsprobe echtzeit` (mit `GLAETTUNG_PROBE_MODI=niedrigeLatenz` nur ein Modus).
- **Wahl** (`GlaettungsAutomatik`): bevorzugter Modus (Mac/iOS hoheQualitaet, tvOS niedrigeLatenz), wenn er hoechstens
  70 % des Budgets braucht, sonst der schnellste mit Echtzeit (90 %); Messwert ist der hoehere aus Probe und laufender
  Messung. Nie: Dolby Vision, ab 48 Bildern/s, ohne Probe, HDR10 ohne 10-Bit-Weg (niedrigeLatenz ist 8 Bit).
- **Weiche** (`GlaettungsWeiche`): Modus wechseln ohne Neustart. Der neue Wandler bekommt ab dem naechsten
  Schluesselbild dieselben komprimierten Bilder; sobald er ein Ausgabebild hat (Schwelle), bekommt der alte nichts mehr
  und gibt nur noch aus, was vor der Schwelle liegt; was der Renderer schon hat, ueberspringt der neue. Ausloeser:
  Rueckfall des Netzes oder laufende Messung 30 s ueber 70 %. Ziel nur ein Modus, den die Probe schneller misst.
- **Ruhe** (`BildratenWandler.ruhe`): der Wandler gibt die Quellbilder zu ihrer Zeit aus, ohne Prozessor; die Anzeige
  bleibt auf der Rate der Glaettung (kein HDMI-Wechsel), jedes Bild traegt den Abstand zum Folgebild als Dauer
  (Befund 2 zu 206b016: mit der Rasterdauer zeigte der Renderer vorzeitig und verwarf). Wiederanlauf nach 120 s mit
  ruhigem Geraet (Last, nicht verworfene Bilder), nach dem dritten Rueckfall endgueltig (dann die Anzeige einmal auf die
  Quellrate).
- **Kadenz-Urteil** (`GlaettungsNetz`): verworfene Bilder plus Bilder ohne Zwischenbild im Fenster von 10 s (zuerst
  3 s, nach Befund 2 zu 206b016 verlaengert: kurze Stoesse rissen ab); ab 10 % und 30 Bildern Rueckfall. Zusaetzlich das
  alte Urteil des Renderers (6 s, 25 %). Seit Befund 671e162 zaehlen verworfene Bilder nur mit Ursache (mindestens
  10 ohne Zwischenbild, mindestens 10 zu spaet eingereiht, Fremdlast oder Thermik); ohne Ursache zaehlt nur
  `kadenz_ohne_ursache` mit, ein Rueckfall folgt daraus nicht (`offen.md` 0w (3)).
- **Last** (`GlaettungsLast`): System-CPU, App, Fremdlast, Thermik, Stromsparen je Sekunde; Ursache im Urteil.
- **Speicher und Latenz:** mit Ausgabe 8, Vorlauf 200 ms und 4 Dekodierungen (206b016) Vorsprung min 202 ms, Latenz
  321 ms, Speicher aber weiter 1,1 GB und erste verworfene Bilder; deshalb zurueck auf 16, 6 und Vorlauf hoechstens
  400 ms (wie 68af257). Speicher: siehe unten (Befund 671e162).

**Messung am Mac (Befund 206b016, Mac15,7, Release-Test, Blade Runner ab 1500 s, 120 Hz Vollbild):** Probe hoheQualitaet
1080p 30,9 ms, 2160p 80,5 ms; Wiedergabe 28,1 ms mittel, 49,7 max (67 %), Kadenz 2:292 3:3 1:3, 5746 interpoliert,
760 durchgereicht, 28 Schnitte, 0 Paare uebersprungen, Netz 2,9 % bzw. Kadenz 5,7 %. niedrigeLatenz scheitert dort in der
Probe bei jedem Aufruf (Code folgt mit dem naechsten Lauf).

## Spitzen, Speicher je Halter, kompakte Ausgabe (Auftrag Engine 19, Befund 671e162)

Begruendungen in `offen.md` 0w.

- **Spitze nach der Ruhe:** der erste Prozessor-Aufruf nach 2 min Ruhe brauchte 485 ms (kalt, und als `.sequential`
  geschickt, obwohl das Paar nicht anschloss). Jetzt geht jedes nicht anschliessende Paar (nach Reset, Ruhe, Aufholen)
  mit `.random`. `glaettung_zahlen.spitzen` (ab 80 ms, die letzten 12) nennt Art, wartende Ausgabebilder, Speicher und
  Vorsprung. Aufgefangen hat die Spitze die Ausgabe-Warteschlange (16 Bilder, rund 667 ms).
- **Speicher:** mit RGhA 1080p (16,6 MB je Bild) hielt die Glaettung rund 630 MB ueber der Ruhe (1,2-1,35 GB statt
  653-670 MB): rund 24 Bilder beim Renderer, 16 in der Ausgabe, rund 10 Quellbilder, Rest Prozessor und Pools.
  `glaettung_zahlen.speicher` zaehlt je Halter (`renderer`, `ausgabe`, `ergebnisse`, `paare`, `sortierpuffer`,
  `decodes_in_arbeit`) mit Anzahl, MB und Format, dazu `prozess_mb`, `grund_mb` (vor dem Wandler), `einrichtung_mb`
  und `rest_mb`.
- **Kompakte Ausgabe** (`KompaktAusgabe`): fuer SDR wandelt eine `VTPixelTransferSession` jedes Ausgabebild von RGhA
  in 420v (Videobereich, Matrix aus der Quelle, sonst BT.709 bzw. 601) vor der Warteschlange; ein Viertel der Groesse,
  die Puffer aus 68af257 bleiben. Erwartet rund 740 MB statt 1,2-1,35 GB. HDR und mehr als 8 Bit bleiben RGhA. Schaltet
  sich ab, wenn sie nach 120 Bildern im Mittel ueber 4 ms braucht oder fehlschlaegt (`kompakt.grund`);
  `GLAETTUNG_AUSGABEFORMAT=RGhA` schaltet sie zum Vergleich ab. Im VM 0,93 ms im Mittel (Unit-Test); Messung am Mac offen.
- **Gewoehnlicher Weg ohne Wandler:** die Dauer der komprimierten Bilder passt zum PTS-Abstand (hoechstens 0,71 ms,
  MKV mit und ohne DefaultDuration, M2TS; `BilddauerGewoehnlicherWegTests`).

**Kompakter Eingang (Befund 405b2b6, f3583ae).** Mit kompakter Ausgabe lag der Mac bei 864-936 MB (vorher 1,2-1,35
GB). Der groesste Halter "paare 15 RGhA 237 MB" zaehlte b eines Paares und a des Folgepaares doppelt (rund 8 Bilder);
der eigentliche Posten war das Format: der Decoder lieferte RGhA, also Sortierpuffer, Paare und Decoder-Pool mit 16,6 MB
je 1080p-Bild. Jetzt dekodiert er bei SDR nach 420v, RGhA entsteht erst fuer den Aufruf (zwei Bilder, b wird beim
Folgepaar wiederverwendet), der Zielpool haelt kein Minimum von 6 RGhA-Puffern mehr. Erwartet 650-750 MB; Pruefpunkte
in geraetetest.md, Entscheidung in offen.md 0x (1).

## Start und Spulen (Engine 20)

Gemessen je Start (`Wiedergabestart`, `PlaybackEngine.diagnostics().wiedergabestart`): bereit (Demuxer), je Aufsetzen
Wandler (Einrichten oder Reset), Spulen im Demuxer und Vorrat, dann erstes Bild beim Renderer, Takt, gezeigt (aus dem
Takt gerechnet) und mit Glaettung das erste Zwischenbild; dazu der Anlauf des Wandlers (`BildratenWandler.Anlauf`).
`engine-probe glaettung …` druckt `START`, `AUFSETZEN`, `ANLAUF`.

Wo die Latenz beim Start liegt und was davon vermeidbar ist:

| Teil | Beim Start | Entscheidung |
|---|---|---|
| Erster Prozessor-Aufruf nach dem Reset (kalt; nach Ruhe 485 ms gemessen) | das erste Bild wartete darauf | **Anlauf mit Quellbildern:** die ersten Paare gehen zu ihrer Zeit hinaus (wie in der Ruhe), nebenher ein Vorwaerm-Aufruf mit dem ersten Paar (`.random`, Ergebnis verworfen); danach Zwischenbilder. `GLAETTUNG_ANLAUF=sofort` zum Vergleich |
| Weiterschauen: Oeffnen bei 0, Vorrat, dann Sprung zur Stelle, Vorrat | zweimal aufsetzen, mit Glaettung zweimal Reset und Anlauf | **`open(ab:)`**: gleich an der Stelle aufsetzen (hinter dem Ende oder in der letzten Sekunde: ab 0) |
| Versatz und Bildspuren am Server, nacheinander nach dem Vorrat | Takt rund 210 ms nach dem Vorrat (Demo-Server) | **parallel zum Oeffnen** gefragt; Takt jetzt rund 1 ms nach dem Vorrat |
| Sortierpuffer 4 Bilder, 6 Dekodierungen | nur Rechenzeit, der Takt steht im Vorrat | bleibt: am Mac wenige ms je Bild (im VM mit Software-Dekodierung 147 ms vom ersten dekodierten Bild bis zur ersten Ausgabe); kleiner riskiert falsche Reihenfolge bei B-Pyramiden |
| Vorlauf 400 ms beim Renderer | gilt nur bei laufendem Takt | bleibt, kostet beim Start nichts |
| Vorpuffer am Netz (3 s gelesen hinter dem Ziel) | wie ohne Glaettung | bleibt (Netz, nicht Glaettung); steht als `vorrat_ms` in der Messung |

"Ab dem zweiten Schluesselbild glaetten" waere je nach Abstand der Schluesselbilder 1-10 s ohne Zwischenbilder; die
eigentliche Bedingung ist, dass der Prozessor warm ist, und die misst der Vorwaerm-Aufruf.

Im VM (kein Prozessor, Software-Dekodierung, 10.11.2026): `engine-probe glaettung lang_h264_aac.mkv` (1080p 23,976)
erstes Bild 335 ms ohne Wandler, 559 ms mit (Einrichten 59 ms, Sortierpuffer); Spulen 134 ms. App am Demo-Server mit
Weiterschauen-Stelle: ein Aufsetzen, erstes Bild 160-330 ms. Am Mac offen: erster Aufruf nach dem Reset und das erste
Zwischenbild (geraetetest.md, Mac-Lauf Engine 20).

## Haenger, Takt-Queue, Strom (Engine 23)

Zwei Haenger-Schleifen auf testmac (Befunde f657137-2 und c730204-3), beide mit einem Hauptthread, der rund 10 s stand:

| Befund | Ursache | Entscheidung |
|---|---|---|
| f657137-2: ein Prozessor-Aufruf 6,6 s, danach alle 5 s neu aufgesetzt | `verarbeiten()` lief auf dem Thread des Aufrufers (auch Hauptthread), `reset()` wartete unter dem Wandler-Lock auf den Lock der GPU-Wandlung des kompakten Eingangs | Verarbeiten und Prozessor-Aufrufe auf eigenen Queues, Wandlungen unter eigenem Lock; **Watchdog 500 ms** je Aufruf (`GLAETTUNG_AUFRUF_GRENZE_MS`): Paar als Quellbild (Notlauf), Ruhe |
| c730204-3: Hauptthread in `setRate` -> AudioQueue `dispatch_sync`, AQServer wartet auf einen IO-Zyklus des Ton-Geraets | das Ton-Geraet lieferte keine IO-Zyklen mehr; der Waechter setzte alle 5 s neu auf, jedes `setRate` hing erneut | alles, was die AudioQueue erreicht, auf der **Takt-Queue** (`TaktSteuerung`, 1 s Grenze, `ENGINE_TAKT_GRENZE_MS`); Waechter in Stufen (`HaengerStufe`, 60 s): neu aufsetzen, dann Glaettung aus und neuer Ton-Renderer, dann ohne Ton |

Der Prozessor war in c730204-3 unschuldig (max 41 ms). Der erste Ausloeser des stehenden Ton-Geraets ist offen; die
Diagnose haelt die ersten vier Haenger fest (`ersteHaenger`). Im VM mit `HaengerTests` (Prozessor-Attrappe, 3 s
Haenger) und `TaktSteuerungTests` geprueft, `engine-probe abspielen` mit Ton: Takt-Queue hoechstens 39 ms.

**Strom (iPhone/iPad):** im Stromsparmodus oder unter 20 % Akku ohne Netz waehlt die Automatik keine Glaettung bzw.
laesst den laufenden Wandler ruhen (kein Rueckfall); endet der Zustand, laeuft er wieder an. Am Mac und Apple TV ohne
Wirkung. `glaettung_lesen.strom`, `GLAETTUNG_STROM` zum Testen (offen.md 0y (4)).

## Rest-Speicher, HDR kompakt, Ton-Geraet (Auftrag Engine 22)

Begruendungen in `offen.md` 0z.

- **Speicher je Bereich** (`SpeicherBereiche`, auch ohne Glaettung als `speicher.bereiche`): Ledger aus
  `task_vm_info` (Fussabdruck, Grafik, Medien, Neural, purgeable) und schmutzige Seiten je Region nach Tag
  (`vm_region_recurse_64`; malloc, iosurface, ioaccelerator, coremedia, ...), 3-6 ms, hoechstens einmal je Sekunde.
  IOSurface-Puffer zaehlen voll im Fussabdruck, auch frei im Pool.
- **Grosser Posten im Rest:** die Liste `ausgehaendigt` (Halter "renderer") hielt bis zu 240 ausgegebene Bilder stark
  (1080p 420v bis rund 700 MB, seit Engine 19). Jetzt schwach; im VM Prozess im Fluss 740 -> 356 MB ueber dem Grund.
- **Pools** zaehlen lebende Flaechen mit `frei`/`neu`; im Fluss Decoder rund 36, kompakt rund 50, Eingang und Ziel je 3.
  Nach 1,5 s ohne Zugriff (Pause, Ende, Puffern) und in der Ruhe leert der Wandler alle vier Pools
  (`CVPixelBufferPoolFlush`, Decoder-Pool ueber die Session). Eine `VTPixelTransferSession` haelt jede Zielflaeche bis
  zu ihrer eigenen Freigabe, darum setzt das Leeren zuerst neue Sitzungen ein. Im Fluss wird nicht geleert.
- **HDR auf dem kompakten Weg:** bei HDR10/HLG mit 10 Bit dekodiert der Decoder nach x420 (10 Bit 4:2:0) und die
  Ausgabe geht als x420 mit den Farbangaben der Quelle in die Warteschlange; RGhA nur fuer den Prozessor-Aufruf.
  Faktor 2,7 weniger je Bild; PQ bleibt erhalten (echtes HDR10 bitgleich zum RGhA-Weg). `GLAETTUNG_HDR_KOMPAKT=0`
  zum Vergleich.
- **Ton-Geraet ohne IO-Zyklus** (Befund c730204-3): die Engine prueft am Mac das Ausgabegeraet (Sample-Zeit im
  Abstand von 250 ms, jeder Zugriff mit 1 s Grenze) 1,5 s nach dem Start ohne laufenden Takt und vor den Stufen des
  Waechters; gestoert: Ausgabegeraet neu waehlen (die Glaettung bleibt an), danach gestoert: ohne Ton mit Meldung an
  den Nutzer. `engine-probe tongeraet` als Tonprobe vor dem Mac-Lauf.

## Testbetrieb ohne Ton, Running Man, Befund 556e014-4 (Auftrag Engine 23)

Begruendungen in `offen.md` 1a.

- **Testbetrieb ohne Ton** (`-ton aus`, Steuerung `app.ton_aus`, `ENGINE_TON_AUS=1`; nur Debug und Release-Test): die
  Engine nimmt den Audio-Renderer gar nicht in den Synchronizer und fasst das Tonsystem nicht an (kein Ausgabegeraet,
  keine Tonpruefung). So laufen Glaettungslaeufe auf einem Mac mit kaputtem Tonsystem. HUD und `diagnose_lesen`
  nennen "Ton aus (Testbetrieb)" mit Quelle. **VM-A/B** (24p an 60 Hz, gleiche Datei): ohne Audio-Renderer Muster
  `3:60 2:59`, Streuung 8,33 ms gleich dem Soll, verworfen wie mit Ton. Der Takt an der Uhr des Synchronizers zeigt
  die Bilder also zur richtigen Zeit.
- **Fenster nicht gezeichnet = Renderer verwirft** (Befund 556e014-4): auf testmac verwarf der Renderer 8/s, der
  Anzeigetakt lieferte keine Abtastung. Im VM mit ausgeblendeter App nachgestellt (5,4/s verworfen, sichtbar 0,07/s).
  `diagnose_lesen.mac` nennt `fenster_sichtbar`, `app_aktiv`, `bildschirm`; `kadenz-pruefen.py` prueft "Anzeige
  sichtbar und liefert Takte" und erklaert sonst Kadenz und verworfen fuer nicht aussagekraeftig.
- **Zwei Waechter, zwei Zaehler:** `glaettung_zahlen.ueberfaellige_aufrufe` zaehlt Prozessor-Aufrufe ueber 500 ms
  (Notlauf, dann Ruhe; `prozessor_ms_max` ist die echte Dauer des laengsten Aufrufs, hier 8178 ms); die Takt-Queue
  zaehlt Synchronizer-Aufrufe ueber ihrer Grenze. Das Haenger-Protokoll nennt beide getrennt.
- **purgeable im Fussabdruck:** nicht fluechtiger purgeable Speicher zaehlt im Fussabdruck, steht aber eingeblendet
  zugleich in `intern` (oder `grafik`); die drei nicht addieren (`SpeicherBereicheTests.purgeableImFussabdruck`: 128 MB
  purgeable -> footprint, intern und purgeable je +128; fluechtig gesetzt -> footprint +0). Neu
  `purgeable_fluechtig_mb`. Hebel fuer spaeter: freie Pool-Puffer fluechtig setzen (testmac: 61 MB frei in den Pools).
- **Running Man 25p:** Lauf-Profile in `kadenz-pruefen.py` (`--profil running-man`, `running-man-dvd`, auch
  `blade-runner`) mit Soll-Feldern (Inhalt, Ausgabe 50, Anzeige ganzes Vielfaches, Kadenz 2:2, Deinterlacer, Schnitte)
  und `--pause`; Ablauf in `geraetetest.md` (Mac-Lauf, Engine 23).

## Schonung, fluechtige Pool-Puffer (Auftrag Engine 24)

Begruendungen in `offen.md` 1b.

- **Ruhe ohne Rueckfall** (`GlaettungsSchonung`): der Wandler ruht (Quellbilder zu ihrer Zeit, kein Prozessor-Aufruf,
  Anzeigerate bleibt), wenn niemand das Bild sieht (Mac: Fenster verdeckt, im Dock, App ausgeblendet, Bildschirm aus,
  Sitzung gesperrt; iPhone/iPad: Szene nicht aktiv; Apple TV: Hintergrund), wenn das Geraet heiss ist
  (`thermalState` serious/critical; nominal/fair laeuft wieder an) oder wenn Strom fehlt (wie Engine 21). Kein
  Rueckfall, das Sicherheitsnetz bewertet in der Ruhe nichts; Wiederanlauf ohne Neustart, sobald kein Grund mehr
  besteht. Die App meldet die Anzeige (`AnzeigeWaechter`, Verbergen nach 1 s, Sichtbarwerden sofort); Thermik und
  Strom nur mit Automatik, die Anzeige immer. `glaettung_lesen.schonung` (Anzeige, Thermik, Gruende, ruht), HUD
  "ruht (Fenster verdeckt)", `GLAETTUNG_THERMIK` zum Pruefen. Attrappe: in der Ruhe 0 Aufrufe (36 Quellbilder),
  danach derselbe Wandler wieder 29 (`SchonungTests`).
- **Freie Pool-Puffer fluechtig** (`FluechtigePools`, `GLAETTUNG_POOL_FLUECHTIG`, Vorgabe an): Eingang, kompakt und
  Ziel holen ueber eine Stelle; freie Flaechen werden `IOSurfaceSetPurgeable` volatile (zaehlen nicht im
  Fussabdruck), beim Herausholen wieder fest; vom Kernel geleerte zaehlt `vom_kernel_geleert` (Inhalt undefiniert,
  die Pools sind reine Ziele). Decoder-Pool unberuehrt. VM: 10 freie 420v-1080p-Puffer -> footprint -29,7 MB; Kosten
  je Entnahme an 62,7 us, aus 61,7 us. `glaettung_zahlen.speicher.pools.<name>.fluechtig_mb`, `pools_fluechtig`.

## Grenzen

- **tvOS:** nur niedrigeLatenz (8 Bit), ab tvOS 26, `isSupported` und Leistung am Geraet offen. Mindestversion der App
  ist tvOS 18; die Engine prueft zur Laufzeit (`#available`, `BildratenWandler.verfuegbar`).
- **4K in voller Groesse:** nicht in Echtzeit auf dem M5 Max (50-80 ms je Paar bei 42 ms Quellabstand), auf dem Apple TV
  erst recht nicht. Seit Engine 33 rechnet die Glaettung 4K in Arbeitsgroesse 1080p bzw. 720p (Abschnitt unten).
- **HDR mit mehr als 10 Bit** bleibt auf dem kompakten Weg bei RGhA (x420 traegt nur 10 Bit).
- **Ton-Geraet pruefen** geht nur am Mac (CoreAudio); auf iPhone, iPad und Apple TV gibt es keinen Zugriff aufs
  Ausgabegeraet, dort bleiben die Stufen des Waechters wie in Engine 23.
- **Dolby Vision:** nicht moeglich. Der zweite Weg braucht dekodierte Pixelpuffer; RPU-Metadaten und das Profil-7/8-Schichten-
  modell gehen in `RGhA`/`420v` verloren. Dolby Vision bleibt auf dem normalen Weg (Spike 4).
- **Latenz:** 270-400 ms vom komprimierten Bild bis zur Ausgabe (Sortierpuffer 4 Bilder = 167 ms, Decoder, Prozessor). Der
  Takt startet erst nach dem Preroll, Ton und Bild bleiben synchron; Spulen dauert entsprechend laenger.
- **Erste Einrichtung je Groesse 10-13 s** (System uebersetzt das Modell), danach unter einer Sekunde. In der App laeuft das
  im Hintergrund; seit Engine 28 neben dem Vorrat und vorgewaermt (Abschnitt "Einrichten beim Start"), eine
  Fortschrittsanzeige fehlt weiter.
- **Puffervorsprung:** `ahead` in der Diagnose misst die komprimierte Seite; der Wandler fuegt seine Latenz hinzu.
- **Quellen ab 48 fps** werden nicht gewandelt. 25 fps gehen auf 50, alles andere auf 59,94; 24,000 fps liefert auf dem
  59,94-Raster ein leichtes Schlagen (2,4975 Bilder je Quellbild), wie am Fernseher ueblich.
- **Simulator:** keine API, `glaettungAktiv` bleibt `aus`.

## Empfehlung

1. **Erledigt (Auftrag Engine 18):** keine Opt-in-Einstellung mehr, die Automatik waehlt je Geraet und Quelle (oben).
2. **4K und alles, was das Geraet nicht schafft, vorausberechnen:** der Umwandler (Offline-Weg, baut gerade ein anderer
   Strang) kann mit demselben `BildratenWandler` eine zweite Fassung mit 59,94 fps schreiben. Dafuer ohne Echtzeitdruck
   `quality` nehmen, 10 Bit ueber `RGhA` -> HEVC Main10 kodieren (HDR10-Metadaten aus der Formatbeschreibung
   uebernehmen), als zweite Videospur oder zweite Datei ablegen; die App waehlt dann statt live zu wandeln. Der Wandler ist
   dafuer schon geeignet: `submit`/`finish`/`dequeue` ohne Renderer (so arbeitet `glaettung-offline`).
3. **Geraetetest Apple TV:** Lauf AO in `geraetetest.md` (Probe, Automatik mit Blade Runner und Running Man, 60/50 Hz,
   Netz, Export; `geraetetest-steuerung.py --laeufe AO`). Die Anzeigekriterien melden die Zielrate.
4. **Geraetetest iPad:** Lauf AP (Probe beider Modi, ProMotion 120 bzw. 100 Hz, Speicher, kompakte Ausgabe, Spitzen;
   `geraetetest-steuerung.py --laeufe AP`).

## So nachpruefen

    # Schnitterkennung auf echtem Material (ohne Frame-Prozessor), Kontaktbogen zum Ansehen
    SCHNITTE_BILDER=/tmp/bogen.png .build/release/engine-probe schnitte "Blade Runner 2049 (2017).mkv" 6020 1500

    cd CineviaEngine
    swift run -c release engine-probe glaettungsprobe
    swift run -c release engine-probe glaettung-offline ../Testdaten/hevc10_hdr10_ac3_aac_eac3.mkv hoheQualitaet 96
    swift run -c release engine-probe glaettung ../Testdaten/hevc10_hdr10_ac3_aac_eac3.mkv niedrigeLatenz 12
    GLAETTUNG_SPULEN=20 swift run -c release engine-probe glaettung ../Testdaten/hevc10_hdr10_ac3_aac_eac3.mkv hoheQualitaet 12
    GLAETTUNG_DEBUG=1 …      # je Paar: Phasen, Ausgabe-PTS, Fehler
    GLAETTUNG_PTS=1 …        # glaettung-offline: komplette Quell- und Ausgabe-PTS-Folge

    # App mit Fenster (nur so liefert displayedPixelBuffer etwas), Ausgabe in Datei:
    open -n --stdout /tmp/diag.out -a <DerivedData>/Build/Products/Debug/Cinevia.app --args \
        -oeffnen http://127.0.0.1:8642/hevc10_hdr10_ac3_aac_eac3.mkv -diagnose -glaettung hoheQualitaet

## Einrichten beim Start (Auftrag Engine 28, Punkt 2)

Befund Apple TV 10 (Lauf AO): Running Man (720x576, 25p) nach Blade Runner (1080p, Arbeitsgroesse 720p) brauchte
1,44 s fuer das Einrichten des Wandlers (Blade Runner 0,05 s), erstes Bild nach 3,7 s. Ursache: die Konfiguration
`niedrigeLatenz 720x576 n=1` war kalt. Das System uebersetzt das Modell des Prozessors fuer jede neue Konfiguration
(Groesse, wohl auch Zahl der Zwischenbilder) beim ersten `startSession` und merkt es sich ueber Prozessstarts (Tabelle
oben: Mac 1080p 0,85 s, danach 35-60 ms). Die Probe waermt nur ihre Klassen (1280x720 und 1920x1080 mit 2
Zwischenbildern); Blade Runner in Arbeitsgroesse 720p trifft genau eine davon, eine SD-Quelle oder ein anderes
Seitenverhaeltnis nicht. Die Hochskalierung 576p -> 720p ist es nicht (576p passt in 720p, keine Arbeitsgroesse), der
Decoder auch nicht (VTDecompressionSession in Millisekunden).

Vorher wartete `restart` auf das Einrichten (der Wandler wurde schon beim Oeffnen vorbereitet, aber das Format steht
erst am Ende des Oeffnens fest, unter Last 1,4 s), danach las der Feeder den Vorrat (unter Last 1,8 s): Summe.

Jetzt (b26a906, 5b8e536, d7aa552):

| Teil | Was | Wo |
|---|---|---|
| Neben dem Vorrat | Ist der Wandler noch nicht fertig, bekommt der Feeder eine `WandlerZusage`: er liest, puffert Ton und komprimierte Bilder; der Wandler haengt sich (mit Weiche) ein, sobald er fertig ist. Der Preroll wartet ohne Frist auf das Einrichten (wie vorher), die Frist (5 s + Vorpuffer) beginnt danach; eine Warteschlange, die sich beim Warten gefuellt hat, gilt erst als Vorrat, wenn der Wandler 4 Bilder ausgegeben hat. Scheitert das Einrichten, setzt die Engine ohne Glaettung neu auf und versucht es fuer diese Datei und diesen Modus nicht bei jedem Spulen erneut. | `WandlerZusage.swift`, `PlaybackEngine.restart`, `Feeder.isPrerolled` |
| Vorwaermen | Die Detailseite gibt die Fassungen des Titels an `GlaettungsDienst.vorwaermen`; die Engine rechnet je Fassung die Konfiguration wie der Wandler (Automatik, Arbeitsgroesse, Zwischenbilder) und richtet die Sitzung einmal ein und gleich wieder ab, nacheinander mit niedriger Prioritaet, nicht neben einer Wiedergabe, jede Konfiguration einmal je Prozess. | `WandlerVorwaermen.swift`, `PlaybackEngine.vorwaermen`, `MediathekAnsicht` |
| Messung | `wiedergabestart.aufsetzen[]`: `wandler_ms` (bis der Wandler bereit war), `einrichten_ms` (Dauer des Einrichtens selbst, nur wenn das Aufsetzen darauf wartete), `wandler_parallel` (Vorrat lief derweil); `diagnose_lesen.vorgewaermt` mit Dauer je Konfiguration | `Wiedergabestart.swift`, `AppFassade` |

Nachgestellt mit Attrappe (`WandlerEinrichtungTests`, im VM gibt es den Prozessor nicht): erste Einrichtung je
Groesse 1,2 s, danach 20 ms. 1280x720, dann 720x576, dann wieder 1280x720: Feeder hatte waehrend des Einrichtens 48
Bilder gelesen, erstes Bild 50 ms nach dem Einrichten (vorher kaeme der Vorrat danach), warm 36 ms.

Erwartung am Apple TV: mit Detailseite vor dem Start ist `einrichten_ms` beim Start leer oder klein (warm); ohne (Start
ueber die Steuerung, Weiterschauen direkt) liegt `wandler_ms` neben dem Vorrat und das erste Bild kommt nach
max(Einrichten, Vorrat) statt nach der Summe. Ein Start unter 1 s braucht zusaetzlich ein schnelles Oeffnen (Blade
Runner 0,28 s, Running Man unter Last am Pi 1,41 s). Offen fuer den naechsten Lauf AO: Reihenfolge tauschen und
`aufsetzen[].wandler_ms`, `einrichten_ms` und `vorgewaermt` vergleichen; zeigt sich, dass die Zahl der Zwischenbilder
nicht zaehlt, nur die Groesse, reicht eine Konfiguration je Groesse.

## 4K-Quellen in Arbeitsgroesse (Auftrag Engine 33, Punkt 2)

Entscheidungen und Begruendung in `offen.md` 1k (2). Kurz: 2160p-Quellen (SDR, 23,976 und 24p) nutzen dieselbe Logik
wie 1080p. Der Prozessor rechnet in 1080p oder 720p, die Originalbilder gehen in voller Groesse hinaus, die
Zwischenbilder werden auf die Quellgroesse hochskaliert.

| Teil | Was | Wo |
|---|---|---|
| Probe (Version 4) | Zeilen `2160p@1080p` und `2160p@720p` je Modus, nur wenn 2160p selbst nicht in Echtzeit geht und die Arbeitsgroesse ohne Skalierung in Echtzeit ist (sonst Zeile mit Grund, ohne Messung). Gemessen wie im Wandler: ein 4K-Bild (420v) je Paar mittelnd verkleinern, Prozessor, zwei Zwischenbilder zurueck auf 4K; `ms` enthaelt alles, `ms_skalierung` den Anteil | `GlaettungsEchtzeitProbe.ProbeSkalierer` |
| Wahl | je Modus 1080p vor 720p, die erste mit Reserve (70 %), sonst die erste in Echtzeit (90 %); beide Modi (hoheQualitaet am Mac und iPad aus 2160p, bei 1080p-Quellen weiter nicht); HDR nur mit 10-Bit-Prozessor; Dolby Vision und ab 48 Bildern/s nie | `GlaettungsAutomatik.kandidaten`, `Bildklasse.arbeitsgroessen` |
| Wandler | Decoder in Quellgroesse kompakt (420v, bei HDR x420: die Originale behalten 10 Bit); Eingangsstufe verkleinert mittelnd (`kVTDownsamplingMode_Average`) ins Prozessorformat; Ausgabestufe skaliert die Zwischenbilder mit `VTPixelTransferSession` ins Format der Originale (Pflicht: schaltet sich nicht wegen Langsamkeit ab; scheitert sie, geht das Paar ohne Zwischenbilder hinaus) | `BildratenWandler`, `KompaktEingang(skalieren:)`, `KompaktAusgabe(pflicht:)` |
| Speicherrahmen | Ausgabe im Wandler und Vorlauf beim Renderer zusammen rund 320 MB (`GLAETTUNG_RAHMEN_MB`): 1080p unveraendert 16 Bilder und 400 ms; 4K 420v 9 Bilder und 300 ms; 4K x420 6 Bilder und 200 ms (Mindestwerte) | `BildratenWandler.speicherRahmen`, `ZweiterVideoweg.vorlaufS` |
| Laufende Messung | in Arbeitsgroesse aus 2160p mit Skalierung (`ms_je_paar_mit_skalierung`), gemerkt in der Zeile `2160p@…` | `PlaybackEngine.messungMelden`, `GlaettungsDienst.messungMerken` |
| Sichtbar | HUD "Arbeitsgroesse 1280x720 statt 3840x2160, Zwischenbilder hochskaliert (… ms)"; `diagnose_lesen` `glaettung_zahlen.quelle`, `arbeitsgroesse`, `hochskalierung`, `ms_je_paar_mit_skalierung`, `speicherrahmen`; `glaettung_lesen.probe[]` mit den neuen Klassen und `ms_skalierung` | `DiagnoseHUD`, `AppFassade` |
| Messen ohne Prozessor | `GLAETTUNG_ATTRAPPE_MS=<ms>`: Attrappe statt Frame-Prozessor (VM, Simulator), Rest echt; `engine-probe glaettung` nennt den Fussabdruck je Sekunde und am Ende Rahmen, Halter und Pools | `BildratenWandler.umgebungsAttrappe` |
| Testbetrieb HDR 8 Bit | `-glaettung-hdr-8bit` (App) bzw. `GLAETTUNG_HDR_8BIT=1`: HDR aus 2160p auch mit 8-Bit-Prozessor in Arbeitsgroesse, Originale x420 | `GlaettungsAutomatik.hdrAchtBitInArbeitsgroesse` |

**Gemessen im VM** (12.11.2026, Mac-VM ohne Frame-Prozessor, Software-Dekodierung, Attrappe 22-24 ms, ohne Ton,
`GLAETTUNG_NETZ=melden`, `engine-probe glaettung` ohne Oberflaeche, Logs in der Sitzung):

| Quelle | Profil | Wahl | Bilder/s | je Paar mit Skalierung | Verkleinern / Hochskalieren je Bild | Fussabdruck Mittel / Spitze |
|---|---|---|---|---|---|---|
| `hevc_sdr_2160p_23976.mkv` | Apple TV (Befund 11 + `2160p@720p` 26,8 ms) | niedrigeLatenz 720p | 59,2 | 35,6 ms (Attrappe 22) | 3,2 / 2,9 ms | 270 / 294 MB |
| `hevc10_hdr10_2160p_ac3.mkv` | Apple TV | aus: "HDR, aber nur 8 Bit (420v)" | - | - | - | - |
| dasselbe mit `GLAETTUNG_HDR_8BIT=1` | Apple TV | niedrigeLatenz 720p, Zwischenbilder 8 Bit | 58,6 | 32,2 ms | 2,8 / 1,8 ms | 463 / 518 MB |
| `hevc10_hdr10_2160p_ac3.mkv` | Mac (hoheQualitaet, `2160p@1080p` 26 ms) | hoheQualitaet 1080p, HDR mit 10 Bit | 57,9 | 36,4 ms (Attrappe 24) | 3,7 / 2,1 ms | 508 / 535 MB |

Halter bei 4K SDR: Renderer 5 Bilder 61 MB, Ausgabe 9 Bilder 109 MB, Paare 4 und Sortierpuffer 4 je 56 MB; Pools Decoder
18 Flaechen 251 MB, kompakt 20 Flaechen 238 MB (Pools zaehlen die Halter mit). Die App braucht am Apple TV ohne Wiedergabe
rund 150-170 MB (Befund 11: Blade Runner 1080p 280 MB gesamt, davon 110 MB Bildpuffer); 4K SDR mit Glaettung waere also
um 450 MB, HDR mit Testschalter um 650-700 MB, beides unter 800 MB. Ohne Glaettung zaehlt der Fussabdruck im VM die
Decoderflaechen nicht (Software-Decoder im Dienstprozess), darum kein Vergleich ohne Glaettung aus dem VM.
Die Zahlen der Skalierung sind die der paravirtuellen GPU; am A15 misst sie die Probe (`ms_skalierung`).
