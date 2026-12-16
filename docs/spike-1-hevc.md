# Spike 1: MKV -> HEVC HDR10 ueber VideoToolbox -> AVSampleBufferDisplayLayer, Ton AC-3

Stand 08.11.2026. Frage aus `analyse.md` Abschnitt 12: Traegt Weg B (eigener Demuxer, Apple-Decoder,
Sample-Buffer-Rendering)?

## Antwort

**Ja, im Simulator und auf dem Mac.** Offen ist nur, was am Fernseher ankommt (HDR-Modus, Ton hoeren);
das braucht das echte Apple TV und ist mit dem Owner abzustimmen (siehe `offen.md`).

| Pruefung | tvOS-Simulator 27.2 (Apple TV 4K 3. Gen.) | macOS 27.0.1 (arm64) |
|---|---|---|
| Demuxer liest Spuren, Colour, Cues, Kapitel | ja | ja |
| `VTDecompressionSessionCreate` mit hvcC + HDR10-Erweiterungen | noErr | noErr |
| 48 Bilder dekodiert, 1080p und 2160p | 48/48 | 48/48, Hardware |
| Farbangaben am dekodierten Bild | BT.2020, PQ, BT.2020-Matrix, Mastering Display, CLL | dasselbe |
| Wiedergabe ueber Display-Layer, Status | `rendering`, Bild angezeigt (`isReadyForDisplay`) | dasselbe |
| Angezeigtes Bild (`displayedPixelBuffer`) | BGRA, Transfer PQ | `x420` (10 Bit), Transfer PQ |
| AC-3 5.1 / AAC 2.0 / E-AC-3 2.0 ueber AVSampleBufferAudioRenderer | `rendering`, Takt laeuft | dasselbe |
| Spulen ueber Cues, Tonspurwechsel, Pause, Ende | ja | ja |
| Lesen per HTTP-Range (lokaler Server) | ja, 1080p und 2160p | ja |

Zahlen aus den Laeufen: Spulen von 3,7 s auf 17,5 s landet am Cue 16,016 s, 38 Bilder werden bis zum
Ziel unsichtbar dekodiert (`DoNotDisplay`), 50 Tonpakete verworfen; nach etwa 1 s ist der Puffer wieder
voll. Die ganze 30-s-Datei (27 MB) liest der Demuxer ueber HTTP in 7 Range-Anfragen (4-MiB-Bloecke).

## Aufbau, der getragen hat

    ByteSource (Datei | HTTP Range)
      -> BufferedReader (Bloecke, LRU)
      -> MatroskaDemuxer (actor)        EBML, SeekHead, Info, Tracks, Cues, Kapitel, Cluster, Lacing
      -> VideoFormatFactory              hvcC als Atom + Farbangaben -> CMVideoFormatDescription
         AudioFormatFactory              AC-3/E-AC-3 (Kopf des ersten Rahmens), AAC (esds-Cookie)
      -> SampleBufferFactory             CMSampleBuffer (nur PTS; Matroska kennt keine DTS)
      -> Feeder (je Startpunkt)          begrenzte Warteschlangen, requestMediaDataWhenReady
      -> AVSampleBufferDisplayLayer.sampleBufferRenderer  (dekodiert mit VideoToolbox)
         AVSampleBufferAudioRenderer
         AVSampleBufferRenderSynchronizer (Takt kommt vom Ton)

**Dekodierung:** Die Engine gibt die komprimierten Bilder an die Display-Layer; die dekodiert intern mit
VideoToolbox und behaelt die HDR-Angaben der Format-Beschreibung. Eine eigene `VTDecompressionSession`
kommt nur zur Pruefung zum Einsatz (`DecoderProbe`, beim Oeffnen und im Spike). Grund: Mit eigener
Sitzung muesste die App Bilder selbst nach PTS ordnen, Farbattachments weiterreichen und HDR-Ausgabe
selbst sicherstellen; die Layer macht das bereits. Ob das fuer Dolby Vision (Spike 4) reicht, ist offen.

**HDR-Metadaten:** Reihenfolge der Quellen, jeweils was fehlt, wird von der naechsten ergaenzt:

1. Matroska `Colour` (Primaries, TransferCharacteristics, MatrixCoefficients, Range, MaxCLL/MaxFALL,
   MasteringMetadata). Mastering wird in die 24 Byte von SEI 137 umgerechnet (Reihenfolge G, B, R;
   Chromatizitaet in 0,00002, Leuchtdichte in 0,0001 cd/m²).
2. SEI-NAL-Einheiten im hvcC (Mastering Display 137, Content Light Level 144).
3. VUI der Parametersaetze, ausgelesen ueber `CMVideoFormatDescriptionCreateFromHEVCParameterSets`.

Gegenprobe: Fuer die Testdatei sind die Mastering-Bytes aus dem Container und aus der SEI identisch
(`33c286c41d4c0bb884d03e803d1340420098968000000001`). Die Datei `hevc10_hdr10_nur_bitstrom.mkv`
hat kein MasteringMetadata im Container und landet ueber Weg 2 beim gleichen Ergebnis.

**tvOS: Anzeigekriterien.** Die App setzt `AVDisplayCriteria(refreshRate:formatDescription:)` am
`avDisplayManager` des Fensters, damit das Apple TV bei "Inhalt anpassen" auf HDR10 und die Bildrate
umschaltet. Dafuer muss AVKit explizit gelinkt sein; sonst fehlt `UIWindow.avDisplayManager` zur
Laufzeit (Absturz "unrecognized selector", im Simulator gesehen). Wirkung erst am echten Geraet pruefbar.

## Testdateien

`werkzeuge/testdateien.sh` (ffmpeg aus Homebrew, nur Werkzeug) erzeugt in `Testdaten/`:

| Datei | Inhalt |
|---|---|
| `hevc10_hdr10_ac3_aac_eac3.mkv` | HEVC Main10 1080p23.976 HDR10 (Colour + Mastering im Container), AC-3 5.1 440 Hz, AAC 2.0 660 Hz, E-AC-3 2.0 880 Hz, SRT, 3 Kapitel, 30 s |
| `hevc10_hdr10_nur_bitstrom.mkv` | wie oben, Mastering/CLL nur in SEI |
| `hevc10_hdr10_2160p_ac3.mkv` | HEVC Main10 2160p HDR10, AC-3 5.1, 10 s |
| `h264_aac.mkv` | H.264 720p25, AAC 2.0 |
| `mpeg2_ac3.mkv`, `mpeg2.m2v` | MPEG-2 720×576 (DVD-aehnlich), AC-3, fuer Spike 3 |

Die Testtoene unterscheiden sich in der Frequenz, damit man am Fernseher hoert, welche Tonspur laeuft.
Lacing und Live-Dateien (unbekannte Groessen) schreibt ffmpeg nicht; dafuer baut
`DemuxerSynthetischTests` eigene Dateien im Speicher.

## So nachpruefen

    cd CineviaEngine && swift test                       # 28 Tests, auch gegen Testdaten/
    swift run engine-probe info ../Testdaten/hevc10_hdr10_ac3_aac_eac3.mkv
    swift run engine-probe dekodieren ../Testdaten/hevc10_hdr10_ac3_aac_eac3.mkv
    swift run engine-probe abspielen ../Testdaten/hevc10_hdr10_ac3_aac_eac3.mkv

    werkzeuge/range-server.py &                           # http://127.0.0.1:8642/<datei>
    xcrun simctl launch --console-pty <tvOS-Geraet> software.juergenkoller.cinevia \
        -oeffnen http://127.0.0.1:8642/hevc10_hdr10_ac3_aac_eac3.mkv -diagnose -ablauf \
        | werkzeuge/diagnose-lesen.py

## Was der Spike nicht beantwortet

- Schaltet der Fernseher am Apple TV in den HDR10-Modus, und sieht das Bild richtig aus (Vergleich mit
  Infuse am selben TV, Risiko "HDR-Signalisierung" aus Abschnitt 13)?
- Kommt AC-3 5.1 als Mehrkanal am Receiver an (der Renderer dekodiert zu LPCM)?
- Leistung mit echten UHD-Remuxen (50-80 Mbit/s, Cluster von mehreren MB) ueber das Heimnetz.
- Untertitel werden gelesen, aber noch nicht dargestellt.
