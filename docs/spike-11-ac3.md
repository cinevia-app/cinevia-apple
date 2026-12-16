# Spike 11: AC-3 knackt am Apple TV (Engine-Sitzung 12, 10.11.2026)

Auftrag `docs/auftrag-engine-10.md` Schritt 1. Der Owner hoerte Knacken bei allen Filmen. DTS-Kern (Uebersteuern) und
Matroska-Zeitstempel (DTS, AAC) sind behoben (Spike 8, `TonAnschluss`). Fuer AC-3 und E-AC-3 fehlte eine Ursache.

Gemessen am Mac mit `engine-probe` und einem Ausschnitt aus Blade Runner (1982) vom Pi (tit-29, dat-29, nur gelesen:
`ffmpeg -ss 600 -t 180 -c copy`, AC-3 5.1, 448 kbit/s, 48 kHz; Video VC-1, deshalb fuer die Wiedergabe nur die Tonspur
`br-ac3-ton.mkv`). Dateien in `~/Testdaten/ac3/` (nicht eingecheckt).

## Ergebnis

Am Mac findet sich in der Engine keine Ursache fuer Knacken bei AC-3. Alle vier Verdachte aus dem Auftrag sind gemessen
und ausgeschlossen. Fuer das Geraet gibt es zwei neue Hilfen: die Zeile "Eingriffe je min" im HUD (auch in
`diagnose_lesen`) und den Vergleichsweg "Dolby Digital selbst dekodieren".

| Verdacht | Messung | Befund |
|---|---|---|
| (a) `audioTimePitchAlgorithm` bei Rate 1,0 | `engine-probe zeitstrecken ac3-60s.wav 30` | `.spectral` ist bitgenau (s. u.); bleibt |
| (b) Rate/Takt der Engine | `ENGINE_TONPROTOKOLL=1 engine-probe abspielen` lokal und gedrosselt | im ruhigen Lauf 0 Eingriffe je Minute |
| (c) Lautstaerke, `audioOffset` | dieselben Laeufe | 0; Aenderungen nur durch Nutzer (Versatz) und Schlummer (Ausblenden) |
| (d) 1536 Samples je Puffer, PTS steigend | `engine-probe tonpts br-ac3-ton.mkv 2 180` | 5625 Puffer, alle 1 Rahmen/1536 Samples, 0 Luecken, PTS nie rueckwaerts |

### (a) Time-Pitch bei Rate 1,0

Der Renderer gibt seine Ausgabe nicht heraus. Gemessen ist deshalb mit den Audio Units, die hinter den drei Algorithmen
stehen, offline (AVAudioEngine im Handbetrieb), 30 s AC-3 5.1 (mit ffmpeg dekodiert), Rate 1,0:

| Algorithmus (Unit) | Verzoegerung | SNR gegen den Eingang | groesster Fehler | Knackmass (Eingang: 45 Spruenge) |
|---|---|---|---|---|
| spectral (AUNewTimePitch) | 0 | 145 bis 153 dB | 0,0000 | 44 Spruenge |
| timeDomain (AUTimePitch) | 2519 Samples | 24 bis 37 dB, Pegel 0,985 | 0,0208 | 42 Spruenge |
| varispeed (AUVarispeed) | 48 Samples | 118 bis 125 dB | 0,0000 | 44 Spruenge |

`.spectral` reicht bei Rate 1,0 bitgenau durch; `.timeDomain` rechnet auch bei 1,0 und veraendert den Ton hoerbar.
*Entscheidung:* `.spectral` bleibt (haelt bei 0,75 bis 2 die Tonhoehe und kostet bei 1,0 nichts). Fuer Messungen am
Geraet `ENGINE_TONALGORITHMUS=timeDomain|varispeed`. Annahme: der Renderer nutzt dieselben Units; belegt ist das nicht.

### (b), (c) Eingriffe der Engine

Jede Aenderung der Synchronizer-Rate (`setzeRate`: spielen, pause, puffern, weiter, Wiedergaberate, Ende, Fehler), jedes
Setzen des Takts (`setzeTakt`: oeffnen, aufsetzen nach Spulen/Spurwechsel/Neustart), jede Aenderung der
Renderer-Lautstaerke und des Tonversatzes wird gezaehlt (`TonRegelung`, `PlaybackDiagnostics.tonRegelung`: `gesamt`,
`minute`, `pufferMinute`, `algorithmus`, `letzte`). Laeufe:

- lokal, 70 s und Spulen: Takt 1 (oeffnen), Rate 1 (spielen), danach 0 je Minute; Spulen 2 (aufsetzen, aufgesetzt).
- HTTP gedrosselt (range-server 3000 kbit/s, alle 10 s 3 s Pause), 120 s, Pufferung netz: Vorsprung 8,6 s,
  0 Unterlaeufe, 0 Puffern, 0 Eingriffe je Minute nach dem Start.

Die Engine greift also im ruhigen Lauf nicht in Rate, Takt, Lautstaerke oder Versatz ein. Knackt es am Geraet und die
Zeile zeigt Eingriffe, ist der Anlass in `letzte` (Stelle, Art, Grund).

### (d) Rahmen an den Renderer

AC-3 kommt aus Matroska als ein Rahmen je Block. Jeder Sample-Buffer traegt einen Rahmen (1536 Samples, 32 ms), die
Darstellungszeit schliesst exakt an (Zeitbasis ns, 32 ms passen ins Raster), `TonAnschluss` greift nicht ein
(0 angeglichen, 0 Spruenge). `CMSampleBufferSetOutputPresentationTimeStamp` nutzt die Engine nicht.

## Vergleichsweg: Dolby Digital selbst dekodieren

`AC3PCM` (`Format/AC3PCM.swift`): AC-3/E-AC-3 laufen durch einen AudioConverter (AudioToolbox) in der Engine, der
Renderer bekommt Float-LPCM mit der Kanalbelegung des Konverters (5.1: `MPEG_5_1_C`, L C R Ls Rs LFE). Der Konverter
bleibt je Feeder bestehen (die MDCT-Fenster ueberlappen an den Rahmengrenzen); der erste Rahmen traegt 256 Samples
Vorlauf (1248 statt 1536), danach 1536 je Rahmen. Gegen ffmpeg (Kanaele umsortiert): gleiche Verschiebung,
Pegel 1,13 bis 1,16 (AudioToolbox wendet Dialnorm/Dynamik anders an), Knackmass 45 gegen 47.

Einschalten: Einstellungen > Allgemein > "Dolby Digital selbst dekodieren" (sichtbar mit Diagnose), Startargument
`-ton-pcm`, im Werkzeug `ENGINE_TONWEG=pcm`. Gilt ab der naechsten Wiedergabe. Das HUD zeigt dann "AC-3 (selbst
dekodiert)". Zweck: knackt AC-3 mit dem eigenen Weg nicht mehr, liegt die Ursache im komprimierten Weg des Renderers
(Dekodieren je Puffer oder Weitergabe an Receiver/Fernseher), nicht in der Engine. Dann waere der eigene Weg die
Abhilfe (Standard umstellen); vorher nicht, weil er Mehrkanal-Weitergabe (Dolby an den Receiver) aufgibt.

*Entscheidung:* Standard bleibt der komprimierte Weg, solange am Geraet nicht gehoert ist, dass der eigene Weg hilft.

## Werkzeuge

    swift run -c release engine-probe zeitstrecken <x.wav> [sek]      # (a)
    ENGINE_KURZ=1 ENGINE_TONPROTOKOLL=1 engine-probe abspielen <url|datei> 120 150   # (b), (c)
    engine-probe tonpts <datei> <spur> [sek]                          # (d): Zeile "Puffer: 1 Rahmen, 1536 Samples: n"
    ENGINE_TONWEG=pcm ENGINE_TONWAV=x.wav engine-probe tonpts <datei> <spur> 60   # eigener Weg als WAV
    engine-probe wavvergleich a.wav b.wav                             # Verschiebung, SNR, Knackmass

## Fuer das Geraet

Checkliste in `geraetetest.md` ("Knacken bei allen Filmen"): HUD-Zeile "Eingriffe je min" muss im ruhigen Lauf ueberall
0 zeigen; dann AC-3 einmal mit und einmal ohne "Dolby Digital selbst dekodieren" hoeren.

Nebenbefund: `engine-probe abspielen` wartete beim Oeffnen nur 20 s; gegen einen stark gedrosselten Server (900 kbit/s)
dauerte das Oeffnen der Tonspur-MKV 30 bis 48 s (die Probe wartet jetzt bis 120 s). In der App nicht beobachtet.
