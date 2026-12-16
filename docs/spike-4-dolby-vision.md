# Spike 4: Dolby Vision aus Matroska (Profil 5, 8.1, 7 -> 8.1)

Stand 08.11.2026, gemessen in der macOS-VM (macOS 27.2, VideoToolbox mit Hardware-HEVC). Frage: Nimmt das System den
Dolby-Vision-Weg, wenn die Engine MKV-Dateien mit Dolby Vision ueber die Display-Layer spielt, und was geschieht
mit Profil 7 von Blu-rays?

## Antwort

- **Profil 5 und 8.1 laufen als Dolby Vision**, wenn die Format-Beschreibung so aussieht, wie AVFoundation sie
  selbst aus MP4 baut. VideoToolbox haengt dann an jedes dekodierte Bild `DolbyVisionRPUData`, bei 8.1 zusaetzlich
  `DolbyCompatibilityID`. Ohne die Konfiguration (Gegenprobe: dieselbe Spur ohne dvvC) fehlen beide, und das Bild
  ist schlichtes HDR10. Das System erkennt Dolby Vision also an der Format-Beschreibung, nicht am Datenstrom.
- **Profil 7 (Blu-ray, MEL und FEL)** setzt die Engine auf 8.1 um: Erweiterungsschicht (NAL 63) weg, RPU (NAL 62)
  ohne NLQ-Teil, `disable_residual_flag = 1`, neue CRC. Das Ergebnis ist **Byte fuer Byte gleich** den Soll-Dateien
  von dovi_tool (`mel_to_81.bin`, `fel_to_81.bin`). Ein aus dem 8.1-Muster nachgebauter Profil-7-Strom dekodiert
  danach mit `DolbyVisionRPUData` wie echtes 8.1.
- **Am Fernseher noch nicht gesehen.** Ob das Apple TV mit dieser Format-Beschreibung den Fernseher auf Dolby
  Vision schaltet (`AVDisplayCriteria` aus der Format-Beschreibung), zeigt erst der Geraetetest (Lauf H).

## Wie Apple Dolby Vision beschreibt

Ausgelesen mit AVFoundation aus den Jellyfin-Testvideos (MP4), und so baut die Engine es jetzt aus MKV:

| | Profil 5 | Profil 8.1 |
|---|---|---|
| Codec | `dvh1` (`kCMVideoCodecType_DolbyVisionHEVC`) | `hvc1` |
| Atome (`SampleDescriptionExtensionAtoms`) | `hvcC`, `dvcC` `01 00 0a 2d 00 …` | `hvcC`, `dvvC` `01 00 10 2d 10 …` |
| Farbangaben | keine; `FullRangeVideo = 1` (IPTPQc2) | PQ, BT.2020, Matrix 2020; `FullRangeVideo = 0` |
| Bild aus VideoToolbox | `x420`, Transfer PQ, `DolbyVisionRPUData` | `x420`, PQ/2020, `DolbyVisionRPUData`, `DolbyCompatibilityID`, `CGColorSpace` |

Der Header sagt zu `dvh1`, die Konstante waehle den Encoder und stehe nicht im kodierten Inhalt, weil der
abwaertsvertraeglich `hvc1` heisse. Das gilt fuer 8.x. Profil 5 ist nicht abwaertsvertraeglich und steht auch in
Apples eigenen MP4 als `dvh1`.

In Matroska steht die Konfiguration als `BlockAdditionMapping` mit `BlockAddIDType` `dvcC` (Profil bis 7) bzw.
`dvvC` (ab 8) und dem 24-Byte-Satz in `BlockAddIDExtraData`. Die RPU steht im Bild (NAL 62), nicht in
`BlockAdditions`; die werden weiter gelesen, tragen bei Dolby Vision aber nichts.

## Was gebaut wurde

| Teil | Datei |
|---|---|
| Konfigurationssatz lesen/schreiben, Profilwahl (`DolbyVisionInfo`, `DolbyVisionMode`) | `CineviaEngine/Sources/CineviaEngine/Format/DolbyVision.swift` |
| RPU-Umsetzung 7 -> 8.1 (`DolbyVisionRPU.convertToProfile81`), Emulationsschutz | ebenda |
| Bild umschreiben (`DolbyVisionSampleRewriter`): NAL 63 weg, NAL 62 umsetzen | ebenda; aufgerufen im Feeder und in `DecoderProbe` |
| Format-Beschreibung | `VideoFormatFactory.makeHEVCOrAVC`: `dvcC`/`dvvC` zu den Atomen, P5 als `dvh1` |
| Glaettung | `BildratenWandler` lehnt Dolby Vision ab (`GlaettungFehler.dolbyVision`), Wiedergabe laeuft normal |
| Diagnose | `videoFormat` nennt Profil und Umschreiber-Zahlen, `displayedDolbyVision` = angezeigtes Bild traegt RPU |
| Testdaten | `werkzeuge/testdateien-dv.sh` (laedt nach `Testdaten/dv`, nicht eingecheckt) |
| Tests | `CineviaEngine/Tests/CineviaEngineTests/DolbyVisionTests.swift` |

Profilwahl:

| Quelle | Weg | Format |
|---|---|---|
| 5 | Dolby Vision | `dvh1` + `dvcC` unveraendert |
| 8.1, 8.2, 8.4 | Dolby Vision | `hvc1` + `dvvC` unveraendert |
| 7 mit RPU (MEL, FEL) | umgesetzt auf 8.1 | `hvc1` + `dvvC` Profil 8, Kompatibilitaet 1, Level wie Quelle |
| 4, sonst | nur Basisschicht | `hvc1` ohne DV-Atom, NAL 62/63 entfernt |

### RPU-Umsetzung

Die RPU wird nicht neu kodiert, sondern bitweise kopiert (Syntax nach ETSI GS CCM 001). Die Engine liest den Kopf,
das Mapping (Polynom, MMR), die NLQ-Daten und den DM-Kopf bis zur Ausrichtung vor den Erweiterungsbloecken und
merkt sich die Lage. Dann:

1. `el_spatial_resampling_filter_flag` auf 0, `disable_residual_flag` auf 1,
2. `nlq_method_idc` mit den zwei NLQ-Pivots aus dem Kopf und die NLQ-Daten (je Komponente Offset, `vdr_in_max`,
   Steigung und Schwelle der Totzone) entfernen,
3. Mapping und DM-Kopf unveraendert kopieren, vor den Erweiterungsbloecken neu auf Bytegrenze auffuellen, den Rest
   (Erweiterungsbloecke CM v2.9 und v4.0) als Bytes uebernehmen,
4. CRC-32 (MPEG-2: Polynom 0x04C11DB7, Start 0xFFFFFFFF, nicht gespiegelt) ueber alles nach dem Praefix 0x19
   bis vor die CRC, dann 0x80, Emulationsschutz.

Das ist dieselbe Umsetzung, die dovi_tool im Modus 2 macht (der Vergleich gegen dessen Soll-Dateien zeigt es). Bei
FEL geht dabei Bildinhalt verloren: Die Erweiterungsschicht traegt dort echte Bilddetails (Restsignal), die
Basisschicht allein ist das HDR10-Bild der Disc mit Dolby-Vision-Abbildung. Bei MEL ist die Erweiterungsschicht
praktisch leer, es geht nichts verloren.

Kann eine RPU nicht umgesetzt werden (Partitionen > 1, `coefficient_data_type` ungleich 0, `linear_interp_flag`,
RPU ohne `vdr_seq_info`, falsche CRC), faellt sie weg; das Bild bleibt die HDR10-Basisschicht. Die Diagnose zaehlt
das (`RPU … verworfen`).

## Messung

| Datei | Format | VideoToolbox | Wiedergabe (engine-probe abspielen) |
|---|---|---|---|
| `dv_P5.mkv` (Jellyfin 1080p60, 10 s) | `dvh1` + `dvcC` 5 | 48/48 dekodiert, Hardware, `DolbyVisionRPUData` | rendering, 0 verspaetet, Spulen ok |
| `dv_P8.1.mkv` | `hvc1` + `dvvC` 8.1 | 48/48, `DolbyVisionRPUData`, `DolbyCompatibilityID` | rendering, 0 verspaetet |
| `dv_P8.1.mkv` ohne dvvC (Gegenprobe) | `hvc1` | 10/10, **keine** DV-Attachments | – |
| Profil-7-Nachbau (P8.1-Bilder + MEL-RPU + NAL 63, `dvcC` 7.6) | `hvc1` + `dvvC` 8.1 | 30/30, 30 RPU umgesetzt = `mel_to_81.bin`, 30 EL verworfen, DV-Attachments | – |

Profil 7 gibt es nicht als freies Muster; der Nachbau steht im Test `profil7NachbauSpieltAls81`.

## Grenzen

- **Kein Bild am Fernseher geprueft.** Das Attachment zeigt, dass der Decoder die RPU verarbeitet. Ob die
  Display-Layer am Apple TV daraus Dolby-Vision-Ausgabe macht und ob `AVDisplayCriteria(refreshRate:formatDescription:)`
  den Fernseher in den DV-Modus schaltet, ist offen (Lauf H). Auf dem Mac ist an der VM nichts zu sehen.
- **Profil 5 auf Geraeten ohne Dolby Vision:** Die Basisschicht ist IPTPQc2 und ohne DV-Verarbeitung farbfalsch.
  Alle unterstuetzten Apple-Geraete dekodieren Dolby Vision (VideoToolbox meldet `dvh1` mit Hardware); ob das
  Apple TV bei einem Fernseher ohne DV selbst nach HDR10/SDR abbildet, ist am Geraet zu pruefen.
- **Blu-ray-Ordner und M2TS:** Auf UHD-Discs steht die Erweiterungsschicht als eigene PID mit eigener RPU. Seit
  Spike 10 liest der TS-Demuxer die RPU aus der zweiten PID und haengt sie ans Basisbild, dann wie Profil 7
  (`spike-10-abbilder.md`). Nur an einem nachgebauten M2TS geprueft, ein echtes UHD-Abbild fehlt.
- **AVC (Profil 9) und AV1 (Profil 10)** sind nicht eingebaut; nur HEVC.
- **FEL verliert Bilddetails** (siehe oben). Die vollstaendige Rekonstruktion (BL + EL + NLQ) koennte nur ein
  eigener Weg ueber unkomprimierte Bilder leisten; kein Apple-Decoder kann es.
- **Glaettung** ist bei Dolby Vision gesperrt: Der zweite Videoweg dekodiert selbst nach RGhA bzw. 420v und
  verliert die RPU; bei Profil 5 waeren die Farben falsch.
- **Mehrere Partitionen, Gleitkomma-Koeffizienten, `linear_interp_flag`** kommen in den gesehenen Stroemen nicht vor
  und werden nicht umgesetzt (RPU faellt weg, Bild bleibt HDR10).
- **Spurliste und Mediathek:** Die Engine nennt "Dolby Vision 8.1" bzw. "7.6 -> 8.1" im Spurdetail. Die Faehigkeiten
  fuer den Server (`Faehigkeiten.hdr`) melden Dolby Vision noch nicht gesondert (Aushandeln, Schritt 2).
- **Kein echtes Dolby Vision vom Pi** (09.11.2026, Katalog 870f295): alle 917 Fassungen melden `hdr: ["sdr"]`, keine ist
  HEVC oder hat mehr als 1080 Zeilen. Die Regel (Profil 5/8.1 als Dolby Vision ausgeben, 7 als 8.1 ohne EL, Glaettung
  gesperrt, sonst HDR10) ist damit nur mit den erzeugten Dateien aus `werkzeuge/testdateien-dv.sh` und dem nachgebauten
  Profil-7-TS aus Spike 10 geprueft. Am Pi nachpruefen, sobald ein UHD-Abbild oder eine DV-MKV im Archiv liegt
  (`technik.video.hdr` enthaelt dann `dolby_vision`).

## So nachpruefen

    werkzeuge/testdateien-dv.sh                         # Testdaten/dv (Netz, ffmpeg)
    cd CineviaEngine && swift test --filter Dolby
    swift run engine-probe info ../Testdaten/dv/dv_P5.mkv
    swift run engine-probe dekodieren ../Testdaten/dv/dv_P8.1.mkv    # "Attachments erstes Bild: … DolbyVisionRPUData"
