# Spike 3: Nimmt VTDecompressionSession auf tvOS MPEG-2 an?

Stand 09.11.2026, **endgueltig** (am Apple TV bestaetigt). Frage aus `analyse.md` Abschnitt 12: Braucht die App fuer DVDs und fruehe Blu-rays
einen eigenen MPEG-2-Decoder?

## Antwort

**Nein, tvOS hat keinen MPEG-2-Decoder in VideoToolbox. Im tvOS-Simulator belegt und am 09.11.2026 am
echten Apple TV 4K (tvOS 27.2, `geraetetest.md` Lauf C) bestaetigt: `VTDecompressionSessionCreate` liefert dort
-12906 fuer alle Varianten der Tabelle unten.** Die App braucht also einen eigenen MPEG-2-Decoder (SD,
Abschnitt 6.2) oder den Umwandler. Die Frage ist abgeschlossen.

## Ergebnis im Simulator und am Geraet

`VTDecompressionSessionCreate` mit `kCMVideoCodecType_MPEG2Video` ('mp2v'), 720×576:

Die Spalte Apple TV ist Lauf C vom 09.11.2026 (`-dekodierprobe`, PROBE-Zeilen).

| Variante | tvOS-Sim 27.2 | Apple TV 4K, tvOS 27.2 | iOS-Sim 27.2 | macOS 27.0.1 |
|---|---|---|---|---|
| mp2v, Format-Beschreibung aus der MKV (PAR, Farbe) | **-12906** | **-12906** | -12906 | noErr, 48/48 Bilder (`2vuy`) |
| mp2v ohne Erweiterungen | **-12906** | **-12906** | -12906 | noErr |
| mp2v, `RequireHardwareAcceleratedVideoDecoder` | -12906 | -12906 | -12906 | -12906 |
| mp2v, `EnableHardwareAcceleratedVideoDecoder = false` | -12906 | -12906 | -12906 | noErr |
| mp2v mit `ConformsToMPEG2VideoProfile` (XDCAM) | -12906 | -12906 | -12906 | noErr |
| mp1v ('mp1v') | -12906 | -12906 | -12906 | noErr |
| xdv7 (XDCAM-Codectyp) | -12906 | -12906 | -12906 | -12906 |
| avc1 zum Vergleich | noErr | nicht gemeldet (H.264/HEVC spielen dort) | noErr | noErr |
| `VTIsHardwareDecodeSupported(mp2v)` | false | nicht gemeldet | false | false |

-12906 = `kVTCouldNotFindVideoDecoderErr`: Es gibt keinen Decoder fuer den Codectyp. Der Fehler kommt
schon beim Anlegen der Sitzung, also bevor ein Bild uebergeben wird. Eine falsche Format-Beschreibung
ist damit als Ursache ausgeschlossen (Varianten ohne jede Erweiterung scheitern genauso).
Auf dem Mac gibt es einen reinen Software-Decoder (mit verlangter Hardware: -12906).

Hinweis: Im Simulator meldet `VTIsHardwareDecodeSupported` auch fuer H.264 und HEVC false, die
Simulator-Werte zur Hardware sagen also nichts ueber das Geraet. Entscheidend ist der Unterschied:
H.264/HEVC lassen sich anlegen und dekodieren, MPEG-1/2 nicht.

**Wichtig fuer die Engine:** Ueber die Display-Layer scheitert MPEG-2 auf tvOS *still*. Die Layer
nimmt alle 250 Bilder an, der Status bleibt `rendering`, `error` bleibt leer, es erscheint nur nie ein
Bild (`isReadyForDisplay = false`). Die Engine prueft deshalb beim Oeffnen jeder Videospur mit
`DecoderProbe.sessionStatus(for:)`, ob ein Decoder da ist. Wenn nicht, spielt sie nur den Ton und meldet
"MPEG-2: Kein Decoder auf diesem Geraet (kVTCouldNotFindVideoDecoderErr -12906)".

## Laut Dokumentation

- Apples technische Daten zum Apple TV 4K (3. Generation, Support-Artikel 111839) nennen als
  Videoformate nur AVC/HEVC (SDR, HDR10, HDR10+, HLG, Dolby Vision Profil 5), H.264 Baseline und
  MPEG-4 Simple Profile. MPEG-2 steht nicht darin.
- `kCMVideoCodecType_MPEG2Video` steht im tvOS-SDK (CoreMedia, `CMFormatDescription.h`). Die Konstante
  zeigt nur einen Formattyp an; ob es dazu einen Decoder gibt, sagt sie nicht. Eine oeffentliche
  Liste der Decoder je Plattform gibt es nicht (`VTCopyVideoEncoderList` gibt es nur fuer Encoder).
- VLC hat 2015 in seinem VideoToolbox-Modul MPEG-2 fuer iOS ausgeschlossen, mit dem Kommentar, es gebe
  dort keine mp2v-Decoder (vlc-devel, Patch "Add VideoToolbox based decoder"). Der Hinweis stammt aus
  der Analyse (Abschnitt 6.1) und ist alt, passt aber zum heutigen Befund.
- Die Plugin-Ordner des tvOS-Simulators enthalten keine eigenen Decoder-Bundles. Auf dem Mac liegen
  sie unter `/System/Library/Video/Plug-Ins`. Das ist nur ein Indiz: Auf dem Geraet sind die Decoder
  anders verpackt.

## Code

`CineviaEngine/Sources/CineviaEngine/Diagnose/DecoderProbe.swift`:

```swift
public static func sessionStatus(for format: CMVideoFormatDescription) -> OSStatus {
    var session: VTDecompressionSession?
    let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format,
                                          decoderSpecification: nil, imageBufferAttributes: nil,
                                          outputCallback: nil, decompressionSessionOut: &session)
    if let session { VTDecompressionSessionInvalidate(session) }
    return st
}
```

Die Varianten stehen in `DecoderProbe.mpegVariants()`. Die volle Probe mit Bildern aus der MKV ist
`DecoderProbe.run(demuxer:track:)`.

Aufruf:

    swift run --package-path CineviaEngine engine-probe vt          # Mac
    xcrun simctl launch --console-pty <geraet> software.juergenkoller.cinevia \
        -dekodierprobe http://127.0.0.1:8642/mpeg2_ac3.mkv | grep PROBE

Dieselbe Probe lief unveraendert am echten Apple TV (Lauf C in `geraetetest.md`, 09.11.2026): App mit
`-dekodierprobe <url>` gestartet, PROBE-Zeilen aus der Konsole.

## Folgen

- MPEG-2 (DVDs, fruehe Blu-rays) braucht auf tvOS und iOS einen eigenen Decoder oder den Umwandler.
  Die Aufwandsschaetzung in Abschnitt 6.2 (3.000-4.000 Zeilen, SD) gilt weiter. Ausgabe als
  CVPixelBuffer in die Display-Layer; dafuer braucht die Engine einen zweiten Weg "dekodierte Bilder",
  neben dem Weg "komprimiert in die Layer".
- Auf macOS reicht VideoToolbox (Software). Die App kann dort ohne eigenen Decoder abspielen.
- Risiko 2 in Abschnitt 13 ("MPEG-2 auf tvOS ohne Decoder") ist damit eingetreten, am Geraet bestaetigt (09.11.2026).

Quellen: Apple Support 111839 (Apple TV 4K, technische Daten), abgerufen 08.11.2026;
vlc-devel 2015 "[PATCH] Add VideoToolbox based decoder" (mailman.videolan.org/pipermail/vlc-devel/2015-June/103525.html).
