# Spike 10: Blu-ray- und DVD-Abbilder direkt spielen (ohne MKV)

Stand 09.11.2026, gemessen in der macOS-VM (macOS 27.2) und im tvOS-Simulator 27.2, gegen den Pi-Server
(Mediathek + Archiv `/mnt/raid/film-sicherung/archiv`) und lokal gegen `~/Testdaten`. Frage aus `analyse.md`
Abschnitt 6.3: Kann die App entschluesselte Disc-Abbilder (.img/.iso) selbst lesen, sodass die MKV-Doppelhaltung
entfaellt?

## Antwort

- **Ja fuer Blu-ray.** Die Engine liest UDF 2.50 (mit Metadaten-Partition) ueber FilmhortKern (Nachtrag), darin BDMV, die Hauptplaylist
  (MPLS), Kapitel, Spuren (CLPI) und spult ueber die EP_map. Arbitrage (43-GB-Abbild aus dem Archiv) spielt direkt vom
  Pi ueber `/dateien/{id}/stream`, ohne Aussetzer, im tvOS-Simulator ebenso ein Abbild ueber HTTP.
- **Ja fuer DVD auf dem Mac.** IFO-Navigation (Titel, PGC, Zellen, Kapitel, Zeitkarte) und ein eigener
  MPEG-PS-Demuxer (VOB). Gattaca (ISO aus der Mediathek) spielt direkt vom Pi. MPEG-2 dekodiert der Mac in Software.
- **DVD auf tvOS/iOS: nicht spielbar, Umwandler noetig.** Das Abbild wird gelesen (Titel, Dauer, Spuren), dann meldet
  die Engine `MPEG-2: nicht spielbar, Umwandler noetig (kein Decoder auf diesem Geraet)` (Spike 3: kein MPEG-2 in
  VideoToolbox). Die App meldet das auch vorab in der Spielbarkeit der Fassung.
- **Der Server braucht die MKV nicht mehr.** Es reicht das Abbild ueber `/dateien/{id}/stream` (Range). Der Weg ueber
  einzelne innere Dateien (`/dateien/{id}/inhalt/{pfad}`) ist in der Engine gebaut, der Pi bietet ihn noch nicht an
  (siehe "Fuer die Server-Sitzung").
- **UHD (Dolby Vision Profil 7 mit zweiter PID):** Parser und Zusammenfuehren sind gebaut und an einem nachgebauten
  M2TS geprueft. Ein echtes UHD-Abbild lag nicht vor.

## Zwei Wege zum Inhalt

| Weg | URL | Was die Engine tut |
|---|---|---|
| Ganzes Abbild | `/dateien/{id}/stream` (auch ohne Endung) | erkennt das Abbild an der Volume Recognition Sequence (Sektor 16: `BEA01`, `CD001`, `NSR02/03`), liest UDF bzw. ISO 9660 ueber FilmhortKern, jede innere Datei ist ein Bytebereich des Abbilds |
| Innere Dateien | `/dateien/{id}/inhalt/` | `InhaltFileProvider`: innerer Pfad als **ein** kodiertes Pfadstueck (`BDMV%2FPLAYLIST%2F00002.mpls`), Range wie bei `/stream` |

Beide enden in derselben Disc-Erkennung (`MediaOpener.openFolder`): `VIDEO_TS` -> DVD-Haupttitel, `BDMV` -> Blu-ray
mit Hauptplaylist. Fuer HTTP setzt die Quelle `isRemote`, damit der `BufferedReader` auch durch das Abbild hindurch
in 4-MB-Bloecken vorausliest (vorher: "vorausgelesen 0").

Die Playlist bzw. den Titel nimmt die App aus `technik.playlist` der Fassung: Blu-ray `00071.mpls`, DVD `titel-1`
(die Engine bekommt die Nummer).

## Blu-ray

| Teil | Datei |
|---|---|
| Dateisystem des Abbilds (UDF 1.02-2.50 mit Metadaten-Partition, ISO 9660) | FilmhortKern (`Abhaengigkeiten/filmhort`), angebunden in `CineviaEngine/Sources/CineviaEngine/IO/Abbild.swift` |
| Innere Dateien ueber den Server | `IO/FileProvider.swift` (`InhaltFileProvider`) |
| Abbild erkennen, Disc-Ordner oeffnen | `Bluray/MediaOpener.swift` |
| Baum ansehen | `swift run engine-probe abbild <img> [pfad]` |

Gemessen:

| Fall | Ergebnis |
|---|---|
| `the-loved-ones.img` lokal | Hauptplaylist `00002.mpls` 5045,874 s, 17 Kapitel, AVC + 2 × DTS, Spulen auf 2700 s landet < 3 s davor, Tonwechsel |
| dasselbe ueber den Range-Server, ganzes Abbild und `/inhalt/` | gleich, 0 Aussetzer |
| Arbitrage `tit-295` vom Pi (43 GB, macOS-App, `-titel`) | Aushandeln `voll`, Playlist `00071.mpls`, DTS-Kern, 0 Aussetzer; Spulen 2700, Tonspur #4353, Pause, weiter; vorausgelesen 34, genutzt 28 |
| tvOS-Simulator, `the-loved-ones.img` ueber HTTP | Spulen 2700, Tonspur DTS, Pause/weiter, nach ~10 min bei 3326 s: 0 Aussetzer, 0 verspaetet, vorausgelesen 637, genutzt 632 |

## DVD

### Navigation (IFO)

`DVD/DVDStructures.swift` liest VIDEO_TS.IFO (Titeltabelle TT_SRPT) und VTS_xx_0.IFO:

- Video-Attribute (MPEG-2, PAL/NTSC, 4:3/16:9, Aufloesung), Ton (AC-3, DTS, LPCM, MPEG; Kanaele, Sprache,
  Kommentar), Untertitel (Sprache),
- PGC: Dauer (BCD), Programme (= Kapitel), Zellen mit Sektorbereich und Winkelblock, Zuordnung logische -> physische
  Strom-Nummern fuer Ton und Untertitel, Farbtabelle der Untertitel,
- PTT (Kapitel je Titel), Zeitkarte (TMAP), VOBU-Adressen.

Haupttitel ist der laengste Titel aus VIDEO_TS.IFO. Gespielt werden die Zellen der PGC in Reihenfolge, aus einem
Winkelblock nur die erste (Winkel 1). Die Zell-Sektoren gelten ab VTS_xx_1.VOB; die Titel-VOBs (je ≤ 1 GB) sind eine
verkettete Quelle (`ConcatenatedByteSource`). Kapitel = Startzeit des ersten Programms auf der Zeitleiste der
gespielten Zellen. Sprachen kommen als ISO 639-1 aus der IFO und werden auf 639-2/B abgebildet (`de` -> `ger`,
`iw` -> `heb`).

### Program Stream (VOB)

`DVD/ProgramStreamDemuxer.swift`, auch fuer einzelne .vob/.mpg (`Demuxers.sniff` erkennt den Pack-Header):

- Pack-Header MPEG-2 (14 Byte + Fuellung) und MPEG-1, System-Header, PES mit MPEG-2- und MPEG-1-Kopf,
- Private Stream 1: 0x80-0x87 AC-3 und 0x88-0x8F DTS (4 Byte Kopf), 0xA0-0xA7 LPCM (7 Byte, Format aus dem Kopf),
  0x20-0x3F Untertitel (VobSub),
- NAV-Packs (Private Stream 2): `vobu_s_ptm` aus der PCI.

Die 2048-Byte-Packs zerschneiden Bilder und Tonrahmen; der Demuxer setzt die Stroeme wieder zusammen (Video an den
Bild-Startcodes, AC-3/DTS an den Syncwoertern, Untertitel nach der SPU-Laenge). Ein PES-PTS gilt fuer die erste
Einheit, die im PES beginnt.

**Zeiten der MPEG-2-Bilder:** Auf der DVD traegt nur das I-Bild jeder GOP einen PTS (Gattaca: 20 von 236 Bildern).
Die anderen bekommen `anker + (temporal_reference - tr_I) × Abstand`; der Abstand ist die Zeit bis zum I-Bild der
naechsten GOP geteilt durch die Bilder dazwischen (geprueft gegen 0,6-1,6 × Nennrate). Das trifft auch NTSC-Film mit
3:2-Pulldown (29,97 im Kopf, 23,976 im Strom) im Mittel. Fuehrende B-Bilder einer offenen GOP nach Start oder Spulen
fallen weg (sie verweisen auf die vorige GOP).

**Zeitleiste:** Jede Zelle ist ein Segment ab ihrer Startzeit; ein Zeitstempel gilt als
`Zellanfang + (PTS - vobu_s_ptm der ersten VOBU)`. So bleiben auch Zellen mit eigenem PTS-Anfang richtig.

**Spulen:** Eintrag der Zeitkarte <= Ziel (Abstand meist 1-4 s, Gattaca 3 s), dann ueber die VOBU-Adressen vor bis
zur letzten VOBU vor dem Ziel (wenige 2-KB-Lesezugriffe im selben Block). Ohne Navigation: Bisektion nach dem PTS.

### Gemessen

| Fall | Ergebnis |
|---|---|
| `gattaca.img` (UDF-Bridge, 1 Titel) `engine-probe info` | 6130 s, 28 Kapitel (= IFO), MPEG-2 720×576 25 fps, PAR 64:45 (16:9), AC-3 en 2.0 / en 5.1 / de 5.1, 14 VobSub mit Sprachen und Farbtabelle |
| ganzer Film `engine-probe pakete` (3,4 GB) | 24,4 s; 153 250 Bilder = 6130 s × 25, 12 782 I-Bilder; 191 562 AC-3-Rahmen bis 6129,95 s |
| macOS `engine-probe abspielen` | `readyForDisplay`, 0 verspaetet, 0 Aussetzer; Spulen auf 2700 -> 2701,3 s spielt; Tonwechsel; Tonwahl "Systemsprache de" |
| ueber `/inhalt/` (Range-Server, innere Pfade) | spielt, Spulen auf 4000 s, Vorauslesen genutzt, 0 Aussetzer |
| Gattaca-ISO `tit-157` vom Pi (macOS-App) | Aushandeln `eingeschraenkt` (14 Untertitelspuren VobSub nicht darstellbar), Titel `titel-1`; Spulen 2700, Tonwechsel AC-3 2.0, Pause/weiter; bei 2778 s: 0 Aussetzer, 0 verspaetet, 720×576 angezeigt |
| tvOS-Simulator, `gattaca.img` ueber HTTP | `failed("MPEG-2: nicht spielbar, Umwandler noetig (kein Decoder auf diesem Geraet)")`, Dauer 6130 gelesen |

Tests: `CineviaEngine/Tests/CineviaEngineTests/DVDTests.swift` (synthetischer PS: GOP-Zeiten aus
`temporal_reference`, AC-3 ueber PES-Grenzen, MPEG-1-PES; Gattaca: IFO, Spuren, Kapitel, Bildabstand, Spulen).

## UHD: Dolby Vision Profil 7 mit zweiter PID

Auf UHD-Blu-rays steht die Erweiterungsschicht (EL) als eigener HEVC-Strom (PID 0x1015) neben der Basisschicht
(0x1011); die RPU (NAL 62) steht in der EL. Der TS-Demuxer:

1. liest den DOVI-Deskriptor (0xB0) der PMT: Profil, Level, rpu/el/bl_present, ohne BL die PID der Basisschicht,
   Kompatibilitaets-ID. Ohne Deskriptor gilt 0x1015 neben 0x1011 als EL (Profil 7, Level 6, Kompatibilitaet 6).
   Ein Deskriptor mit BL (eine PID, RPU im Bild) setzt die Konfiguration direkt an die Spur.
2. fuehrt die EL nicht als Spur, liest daraus nur die RPU und haengt sie an das BL-Bild mit demselben PTS (die EL kann
   vor oder nach der BL stehen; BL-Bilder warten, bis die RPU da ist oder die EL schon weiter ist),
3. gibt der BL-Spur die Konfiguration als `dvcC`. Ab da laeuft alles wie bei MKV-Profil-7 (Spike 4): RPU nach 8.1
   umsetzen, `hvc1` + `dvvC`.

Geprueft ohne echtes Muster (`DolbyVisionTSTests`): M2TS aus 30 P8.1-Bildern (Jellyfin) ohne NAL 62 als BL, die
MEL-RPU von dovi_tool plus eine EL-Slice als EL, abwechselnd vor und nach der BL. Ergebnis: eine Videospur Profil 7,
30 von 30 RPU angehaengt, nach der Umsetzung Byte fuer Byte `mel_to_81.bin`, VideoToolbox dekodiert 30/30 mit
`DolbyVisionRPUData` und `DolbyCompatibilityID`.

## Grenzen

- **Keine Disc-Menues**, keine BD-J/HDMV-Navigation, keine DVD-VM (Befehle in PGCs, Sprungtabellen). Gespielt wird
  ein Titel bzw. eine Playlist von vorn bis hinten.
- **DVD-Winkel:** nur Winkel 1. **Mehrere Titel** (Serien-DVDs): waehlbar ueber die Titelnummer, die Mediathek
  bietet die Wahl noch nicht an (der Server meldet `weitere`).
- ~~VobSub nicht dargestellt~~: wird angezeigt (Nachtrag). ~~Farbwechsel (Befehl 07, Karaoke) wird uebersprungen~~: umgesetzt (09.11.2026, siehe `offen.md`).
- **LPCM 20/24 Bit** (DVD-eigene Packung) als `A_PCM/DVD` erkannt, nicht spielbar; 16 Bit geht. MPEG-Audio (MP2) auf
  DVDs ist nicht eingebaut.
- **NTSC mit Pulldown:** Soft-Telecine laeuft als 24p, seit 09.11. auch mit einer echten NTSC-DVD vom Pi geprueft
  (Miami Vice, Nachtrag Block 2). Hard-Telecine laeuft ueber die Rueckwandlung (`UmkehrTelecine`), bisher nur mit
  erzeugten Testdateien; auf dem Pi gibt es keine DVD damit.
- **iOS** nicht eigens gelaufen; der Weg ist derselbe wie tvOS (kein MPEG-2-Decoder, Spike 3).
- **UHD:** kein echtes Abbild geprueft; der Pi-Katalog hat keine (09.11.: keine Fassung ueber 1080 Zeilen, kein HEVC). FEL verliert wie bei MKV die
  Bilddetails der EL. Nach dem Spulen fehlt die RPU fuer hoechstens die Bilder bis zur ersten EL-Einheit.
- **ISO 9660 ohne UDF** (sehr alte DVDs) liest der Kern; mit einem echten Abbild nicht geprueft. VCD (MPEG-1 in
  Mode-2-Sektoren) nicht. Von den DVD-ISO auf dem Pi ist nur Gattaca geprueft.

## Fuer die Server-Sitzung

- `/dateien/{id}/inhalt/{innerer_pfad}` (Erweiterung `abbild_inhalt`) fehlt auf dem Pi (404 "Unbekannter Pfad", auch
  fuer `dat-157`); `GET /server` meldet nur `hls_remux`. Fuer die Wiedergabe reicht `/stream`, `inhalt` spart aber
  bei entfernten Clients den UDF-Lesevorgang und liesse den Server einzelne M2TS ausliefern.
- Das Protokoll kennt **keine Ordnerliste im Abbild**. Die Engine nimmt an: `GET …/inhalt/{ordner}/` (kodiert, mit
  Schraegstrich am Ende) liefert ein JSON-Feld der Namen. Ohne Liste gilt Blu-ray (BDMV) und die DVD bleibt
  unerkannt. Vorschlag fuers Protokoll: diese Form oder ein Feld `inhalt` in der Technik.
- Innerer Pfad: ein Pfadstueck mit `%2F` oder mehrere Stuecke? Die Engine sendet `%2F`; der Range-Server nimmt beides.

## Nachtrag 09.11.2026: Kern, VobSub, NTSC, tvOS-Oberflaeche

### Abbilder ueber FilmhortKern

Der eigene UDF-Leser der Engine (`IO/UDF.swift`) ist weg. Die Engine haengt am Paket im Submodul
(`.package(path: "../Abhaengigkeiten/filmhort")`, Produkt `FilmhortKern`, Submodul auf 2bc694a) und liest Abbilder mit
`Abbild.oeffnen` (erst UDF, sonst ISO 9660). `IO/Abbild.swift` verbindet beides:

| Teil | Aufgabe |
|---|---|
| `KernLeser` | die `ByteSource` der Engine (Datei, HTTP mit Bearer, Vorauslesen) als `Bereichsleser` des Kerns |
| `AbbildFileProvider` | Pfade ohne Gross-/Kleinschreibung, Verzeichnisse zwischengespeichert, `source(pfad)` fuer die Disc-Erkennung |
| `AbbildDatei` | innere Datei direkt ueber `Abbildeintrag.abschnitte` aus der Quelle (Luecken als Nullen), nicht durch den 64-KB-Zwischenspeicher des Kerns |

HTTP mit Bearer braucht der Kern nicht, das bleibt in der Engine. Was am Kern fehlt oder doppelt ist, steht in
`offen.md` (Nachtrag Kern) fuer die Server-Sitzung.

| Fall | Ergebnis |
|---|---|
| `swift test` (Engine) | alle Tests gruen, darunter Blu-ray- und DVD-Abbild |
| `engine-probe abbild` auf beiden Abbildern | Baum, Groessen und Abschnitte wie vorher |
| beide Abbilder ueber den Range-Server | Spulen auf 2700, 0 Aussetzer, Vorauslesen genutzt |
| Arbitrage `tit-295` vom Pi (macOS-App) | Aushandeln `voll`, `00071.mpls`, Spulen, DTS-Tonwechsel, Pause, 0 Aussetzer, vorausgelesen 29, genutzt 24 |
| macOS- und tvOS-App bauen | ja; NIO und die anderen Server-Pakete werden aufgeloest, aber nicht gelinkt (keine NIO-Symbole in der App) |

### VobSub anzeigen

`Subtitles/VobSub.swift` dekodiert ein SPU-Paket (aus dem VOB, Private Stream 1 0x20-0x3F, oder Matroska `S_VOBSUB`)
in dieselben Bildsaetze wie PGS: einer beim Anzeigen mit vormultipliziertem RGBA-Bild an Bereich x1/y1, ein leerer beim
Ausblenden. Anzeige, Skalierung (Leinwand = Bildgroesse der DVD) und Zwischenspeicher sind damit gemeinsam.

- **RLE:** 1-4 Nibbles je Lauf (Grenzen 0x4, 0x10, 0x40), Lauf 0 = Rest der Zeile, Zeilen auf Bytegrenze, oberes und
  unteres Halbbild getrennt (Befehl 06).
- **Farben und Deckkraft:** Befehle 03/04, je 4 Bit in der Reihenfolge Betonung 2, Betonung 1, Muster, Hintergrund.
  Die 16 Farben kommen aus der PGC (YCrCb, BT.601 nach RGB) als CodecPrivate im .idx-Format (`size:`, `palette:`).
- **Zeiten:** Start und Stopp aus den Verzoegerungen der Steuerfolgen (1024/90000 s), erzwungene Untertitel (Befehl 00)
  wie PGS `forced`.

| Fall | Ergebnis |
|---|---|
| Gattaca deutsch (`0xBD21`), alle Pakete | 606 Untertitel, 0 Fehler, 36 617 von 36 617 RLE-Zeilen gingen auf |
| erster Untertitel | ab 24,6 s, leer ab 27,48 s, unten im Bild (y > 400); PNG aus `engine-probe pgs` zeigt den richtigen Text |
| Wiedergabe macOS, Spulen auf 249 s | `subtitleImage 186,498 334×28 / 720×576` |
| App: Spielbarkeit | VobSub zaehlt als darstellbar (`untertitel: [srt, pgs, vobsub]`) |

Tests: `DVDTests.swift`, Suite "VobSub" (synthetisches SPU 4×2 mit Start/Stopp, Farben und Halbbildern; .idx-Kopf;
Gattaca deutsch).

### NTSC: 29,97 mit Pulldown als 24p

NTSC-Filme liegen auf DVD meist als 23,976 progressive Bilder mit 29,97 im Sequenzkopf. Die Flags
`repeat_first_field` und `top_field_first` in der Bildkodierungs-Erweiterung sagen dem Player, welche Halbbilder er
wiederholt (3:2-Takt: 3, 2, 3, 2 Halbbilder). Der PS-Demuxer liest jetzt Sequenz-Erweiterung (`progressive_sequence`)
und Bildkodierungs-Erweiterung (TFF, RFF, `progressive_frame`) und zaehlt in der Probe mit.

- **3:2-Film erkannt** (Kopf 29,97, alle Bilder progressiv, 35-65 % mit RFF): Bilddauer 1001/24000 s, die Engine
  zeigt jedes Bild genau einmal im 24p-Raster (`softTelecine`). Das Raster laeuft ueber GOP-Grenzen weiter; die PTS der
  I-Bilder liegen im Halbbild-Raster und weichen um bis zu ein Halbbild davon ab. Neu angesetzt wird nur bei einem
  echten Sprung (Spulen, Zellwechsel).
- **Andere wiederholte Halbbilder** (gemischtes Material): Zeiten aus den Halbbildern je Bild, nicht gemittelt.
- **Ohne PTS am I-Bild** (umverpackte Stroeme) ankert die GOP am ersten Bild mit PTS.

Testdateien: `werkzeuge/testdateien-ntsc.sh` erzeugt `Testdaten/ntsc_pulldown.vob` (720×480, 24000/1001 kodiert,
`werkzeuge/pulldown.py` setzt Kopf 29,97 und RFF/TFF im 3:2-Takt, ffprobe: `avg_frame_rate 30000/1001`, `repeat_pict`
abwechselnd) und `Testdaten/ntsc_2997.vob` (echtes 29,97 als Gegenprobe).

| Fall | Ergebnis |
|---|---|
| `ntsc_pulldown.vob` | als 23,976 fps erkannt, 480 Bilder, alle Abstaende 41,708 ms (± 1 ms), 479 Abstaende = 19,98 s |
| `ntsc_2997.vob` | bleibt 29,97 fps, alle Abstaende 33,367 ms |
| Wiedergabe macOS (`engine-probe abspielen … 4 10`) | 0 Aussetzer, 0 verspaetet, Spulen auf 10 s, Ende bei 20,0 s |

Tests: `DVDTests.swift`, Suite "NTSC-Pulldown" (laeuft, wenn die Testdateien da sind).

### tvOS-Oberflaeche fuer den Erststart

| Schritt | Wie |
|---|---|
| Start | ohne Kopplung gleich "Server finden", sonst gleich die Mediathek; die Auswahl (Adresse, Dateien) bleibt mit Menu erreichbar |
| Server finden | Bonjour `_filmhort._tcp` oder Adresse; nach dem Waehlen fragt die App gleich die Kopplung an |
| Koppeln | der Server zeigt den Code (Protokoll: Web-Oberflaeche bzw. Log), die App sechs Kaestchen, Zifferntastatur und die Restzeit aus `gueltig_bis`; Fokus springt aufs Codefeld |
| Mediathek | Suchfeld, Reihe Weiterschauen (`GET /fortschritt?gesehen=false`, Balken aus Position/Dauer), Raster mit 6 Poster-Kacheln je Reihe (`GET /titel/{id}/bilder/poster?breite=500`, Platzhalter mit Titel und Jahr bei 404), Nachladen ueber den Cursor |
| Detailseite | Poster, Jahr, Laufzeit, Genres, Regie, Inhalt; je Fassung Abspielen/Weiterschauen, Spuren mit Spielbarkeit; Fokus zuerst auf Weiterschauen |

Fokus mit der Siri Remote: UI-Test `App/UITests-tvOS/FokusTests.swift` (`XCUIRemote`, Fokus als Kennung wie in
`ansicht_lesen`), Simulator Apple TV 4K tvOS 27.2 gegen den Pi:

| Test | Ergebnis |
|---|---|
| Mediathek | Startfokus erste Weiterschauen-Kachel; rechts in der Reihe, runter ins Raster, 2× rechts, runter, hoch zurueck auf dieselbe Spalte; OK oeffnet die Detailseite mit Fokus auf `abspielen:`; Menu zurueck auf dieselbe Kachel |
| Weiterschauen | OK auf der Kachel: Detailseite, Fokus auf `weiter:<datei>` |
| Erststart (`-ohne-server`) | kein Bonjour-Treffer (Pi in anderem Netz), Fokus auf dem Adressfeld; Adresse ueber die Tastatur, "Verbinden", Kopplung angefragt, Fokus aufs Codefeld, "Code gilt noch 4:55" |

Gefunden und behoben dabei:
- `.searchable` blendet auf tvOS eine Tastatur ueber der Mediathek ein, die den Startfokus nimmt; "runter" traf dann
  die Kachel unter der Suchleiste. Jetzt ein einfaches Suchfeld oben, Startfokus auf der ersten Kachel.
- Nicht spielbare Fassungen (DVD auf tvOS) hatten nur gesperrte Knoepfe: nichts fokussierbar, die Seite liess sich
  weder rollen noch lesen. Der Knopf bleibt fokussierbar ("Auf diesem Geraet nicht abspielbar"), Spurzeilen auch.
- Poster-Anfragen brachen ab, wenn SwiftUI die Kachel neu aufbaute, und wurden nie wiederholt. Das Laden haengt jetzt
  nicht mehr an der Kachel.

Poster: Der Pi liefert noch keine (`404 "Kein Poster fuer …"` fuer alle Titel, `poster` in der Liste leer); die
Platzhalter greifen. Den Bildweg hat ein Durchreicher im Test geprueft (alles an den Pi, Poster fuer gerade
Titelnummern als JPEG): 3 geladen, 6 Platzhalter, 0 Fehler, angefragt nur die sichtbaren Kacheln (`ansicht_lesen`
zeigt die Zaehler im `hinweis`).

## Nachtrag 09.11.2026 (Block 2): echte Abbilder vom Pi

### Was der Pi-Katalog hat

Alle 916 Titel einzeln gelesen (`GET /titel/{id}`, `technik` der 917 Fassungen, Server 870f295):

| Video | Fassungen |
|---|---|
| MPEG-2 576 25 (PAL-DVD) | 576 |
| H.264 1080 23,976 | 279 |
| VC-1 1080 23,976 | 24 |
| H.264 1080 25 | 20 |
| H.264 1080 24 | 14 |
| MPEG-2 1080 23,976 (fruehe Blu-ray) | 2 |
| **MPEG-2 480 29,97 (NTSC-DVD)** | **2** |
| HEVC, 2160, HDR10, Dolby Vision | 0 (`hdr` ist bei allen `["sdr"]`) |

Die zwei NTSC-Fassungen sind derselbe Film: Miami Vice (2006), `dat-195` (`Miami Vice (2006).iso`, Titel tit-195) und
`dat-431` (`miami-vice/miami-vice.img`, tit-430). Eine Regionsangabe fuehrt die Technik nicht; 480 Zeilen bei 29,97 ist
das Merkmal.

### Miami Vice vom Pi auf macOS

Startargumente `-titel tit-195 -datei dat-195 -ab 600 -diagnose` (und tit-430/dat-431 ab 1:00:00), macOS Debug,
Aushandeln waehlt die Fassung und Playlist `titel-1`:

| Fassung | Abschnitt | Bilder/s eingereiht | Telecine-Weg | Aussetzer | spaete Bilder | Vorsprung |
|---|---|---|---|---|---|---|
| dat-195 (ISO) | 10:00-11:30 | 23,83 (Anlauf mit) | aus | 0 | 0 | 2,9-4,2 s |
| dat-431 (IMG) | 1:00:14-1:01:10 | 23,97 | aus | 0 | 0 | |

Die DVD ist **Soft-Telecine**: der Kopf sagt 29,97, im Strom liegen progressive Bilder mit `repeat_first_field` im
3:2-Takt. Die Probe des Demuxers erkennt das (`softTelecine`, Nennrate 23,976), das Bild laeuft im 24p-Raster, und
die Hard-Telecine-Umkehr bleibt richtig aus (sie greift nur bei MPEG-2 mit Nennrate 29,97; `telecine` fehlt in der
DIAGNOSE). Auch eine Stunde spaeter bleibt die Rate bei 23,97: kein Wechsel zu echtem 29,97 im Hauptfilm. Ton AC-3 5.1
englisch, Bild 720×480, BT.709.

### Blu-ray-Abbild vom Pi: 21 Minuten Arbitrage

Arbitrage (`dat-296`, arbitrage.img) mit der Hauptplaylist, die Engine und Server jetzt gleich waehlen (`00021.mpls`,
6404,875 s, 11 Kapitel; vorher waehlte der Katalog `00071.mpls` mit 13067 s). macOS Debug, `-titel tit-295 -datei
dat-296 -ab 600 -diagnose`, 10:00 bis 31:00: 0 Aussetzer, 0 verspaetete Bilder, Vorsprung 2,4-3,2 s, 27,5 Mbit/s,
RSS 241-259 MB flach, CPU Median 17 %. Einzelheiten in `offen.md` (Block 2).

Nicht geprueft, weil es auf dem Pi fehlt: **Hard-Telecine an echtem Material** (nur `ntsc_hardtelecine.vob`), eine
DVD, die zwischen Soft-Telecine und 29,97 wechselt (die Probe entscheidet einmal beim Oeffnen; ein spaeterer Abschnitt
mit echtem 29,97 bekaeme das 24p-Raster und wuerde an jeder GOP neu angesetzt, liefe also ruckelnd; die Entscheidung
gehoerte dann je GOP aus den Flags, siehe `offen.md`), UHD-Abbilder mit Dolby Vision (Spike 4).

## Nachtrag 09.11.2026 (Block 3): DVD-Aufbau aus dem Kern

Der eigene IFO-Leser der Engine (`DVD/DVDStructures.swift`) ist weg; seit Server-Stand 326d1b9 liefert der Kern
(`FilmhortKern.DVDDisc`, eigenes Paket `Abhaengigkeiten/filmhort/FilmhortKern`) alles, was der Demuxer braucht:

| Teil | aus dem Kern |
|---|---|
| Titel, Hauptfilm | `titel`, `hauptTitel` (laengster, dann mehr Kapitel, dann kleinere Nummer) |
| Zeitleiste | `ketten` des Titels -> `DVDTitelsatz.ketten[n].zellen` (Sektoren, Dauer, Winkelblock; aus jedem Winkelblock die erste Zelle) |
| Kapitel | `kapitelStarts` (PTT_SRPT); ohne Programmkarte die Programme der Ketten |
| Spuren | `audio`/`untertitel` mit `kennung` im Programmstrom (AC-3 0x80+n usw., Untertitel 16:9 bzw. 4:3 nach Seitenverhaeltnis), Sprache, Zusatz (Kommentar, Sehbehinderte) |
| Untertitel-Farben | `farbtabelle` der ersten Kette (0x00YYCrCb) -> `.idx`-Kopf fuer VobSub |
| Spulen | `zeitkarten[n]` (nur bei einer Kette) und `vobuAdressen` |

Die Engine oeffnet nur noch die VOBs (`VTS_nn_1..9.VOB` hintereinander) und reicht dem Kern den Ordner `VIDEO_TS`
ohne Gross-/Kleinschreibung (`DVDOrdner`). Neu gegenueber dem alten Leser: Titel ueber mehrere Programmketten.
Ergebnis unveraendert: Gattaca 6130 s, 28 Kapitel (Kapitel 2 bei 236,64 s), 3 AC-3, 14 VobSub mit Farben, Spulen
2700 s; Miami Vice vom Pi wie im Block 2. Gattaca liegt nicht mehr im Pi-Katalog, geprueft mit `~/Testdaten/gattaca.img`.

## So nachpruefen

    werkzeuge/testdateien-ntsc.sh
    cd CineviaEngine && swift test --filter "DVD|MPEG-PS|Abbild|DolbyVisionTS|VobSub|NTSC"
    swift run engine-probe abbild ~/Testdaten/gattaca.img VIDEO_TS
    swift run engine-probe info ~/Testdaten/gattaca.img
    swift run engine-probe abspielen ~/Testdaten/gattaca.img 12 2700

    # im Repo-Ordner: innere Pfade wie beim Server (vorher hdiutil attach -readonly ~/Testdaten/gattaca.img)
    werkzeuge/range-server.py Testdaten 8642 --freigabe dvd/inhalt=/Volumes/GATTACA --freigabe abbilder=$HOME/Testdaten &
    (cd CineviaEngine && swift run engine-probe abspielen http://127.0.0.1:8642/dvd/inhalt/ 8 4000)
    xcrun simctl launch --console-pty <tvOS-Geraet> software.juergenkoller.cinevia \
        -oeffnen http://127.0.0.1:8642/abbilder/gattaca.img -diagnose

    # VobSub als PNG (erster Untertitel der deutschen Spur)
    (cd CineviaEngine && swift run engine-probe pgs ~/Testdaten/gattaca.img 48417 30)

    # tvOS: Fokus mit der Siri Remote (Simulator), Server und Token aus der Umgebung
    TEST_RUNNER_FILMHORT_SERVER=https://<pi>:48443 TEST_RUNNER_FILMHORT_TOKEN=<token> TEST_RUNNER_FILMHORT_PIN=<spki> \
      xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
      -destination 'platform=tvOS Simulator,name=<Apple-TV-Simulator>'
