# Spike 10: Play Blu-ray and DVD disc images directly (without MKV)

As of 09.11.2026, measured in the macOS VM (macOS 27.2) and in the tvOS Simulator 27.2, against the Pi server
(library + archive `/mnt/raid/film-sicherung/archiv`) and locally against `~/Testdaten`. Question from `analyse.md` <!-- language-check: german-data (path on the Pi) -->
section 6.3: Can the app read decrypted disc images (.img/.iso) itself, so that keeping an MKV copy alongside
becomes unnecessary?

## Answer

- **Yes for Blu-ray.** The engine reads UDF 2.50 (with metadata partition) via CineviaCore (addendum), and inside it BDMV, the main playlist
  (MPLS), chapters, tracks (CLPI), and seeks via the EP_map. Arbitrage (43 GB disc image from the archive) plays directly from the
  Pi via `/files/{id}/stream`, without dropouts; in the tvOS Simulator a disc image over HTTP plays as well.
- **Yes for DVD on the Mac.** IFO navigation (titles, PGC, cells, chapters, time map) and our own
  MPEG-PS demuxer (VOB). Gattaca (ISO from the library) plays directly from the Pi. The Mac decodes MPEG-2 in software.
- **DVD on tvOS/iOS: not playable, converter needed.** The disc image is read (title, duration, tracks), then
  the engine reports `MPEG-2: not playable, converter needed (no decoder on this device)` (Spike 3: no MPEG-2 in
  VideoToolbox). The app also reports this up front in the playability of the version.
- **The server no longer needs the MKV.** The disc image via `/files/{id}/stream` (Range) is enough. The route via
  individual inner files (`/files/{id}/content/{path}`) is built in the engine; the Pi does not offer it yet
  (see "For the server session").
- **UHD (Dolby Vision profile 7 with a second PID):** Parser and merging are built and tested on a reconstructed
  M2TS. No real UHD disc image was available.

## Two routes to the content

| Route | URL | What the engine does |
|---|---|---|
| Whole disc image | `/files/{id}/stream` (also without extension) | recognizes the disc image by its Volume Recognition Sequence (sector 16: `BEA01`, `CD001`, `NSR02/03`), reads UDF or ISO 9660 via CineviaCore; every inner file is a byte range of the disc image |
| Inner files | `/files/{id}/content/` | `ContentFileProvider`: inner path as **one** encoded path segment (`BDMV%2FPLAYLIST%2F00002.mpls`), Range as with `/stream` |

Both end up in the same disc detection (`MediaOpener.openFolder`): `VIDEO_TS` -> DVD main title, `BDMV` -> Blu-ray
with main playlist. For HTTP the source sets `isRemote`, so that the `BufferedReader` reads ahead in 4 MB blocks
through the disc image as well (before: "read ahead 0").

The app takes the playlist or title from `tech.playlist` of the version: Blu-ray `00071.mpls`, DVD `titel-1` <!-- language-check: german-data (DVD title name of the server) -->
(the engine gets the number).

## Blu-ray

| Part | File |
|---|---|
| File system of the disc image (UDF 1.02-2.50 with metadata partition, ISO 9660) | CineviaCore (`Dependencies/cinevia`), connected in `CineviaEngine/Sources/CineviaEngine/IO/DiscImage.swift` |
| Inner files via the server | `IO/FileProvider.swift` (`ContentFileProvider`) |
| Recognize disc image, open disc folder | `Bluray/MediaOpener.swift` |
| Inspect the tree | `swift run engine-probe disc_image <img> [path]` |

Measured:

| Case | Result |
|---|---|
| `the-loved-ones.img` locally | main playlist `00002.mpls` 5045.874 s, 17 chapters, AVC + 2 × DTS, seeking to 2700 s lands < 3 s before it, audio switch |
| the same via the Range server, whole disc image and `/content/` | identical, 0 dropouts |
| Arbitrage `tit-295` from the Pi (43 GB, macOS app, `-title`) | negotiation `full`, playlist `00071.mpls`, DTS core, 0 dropouts; seek 2700, audio track #4353, pause, resume; read ahead 34, used 28 |
| tvOS Simulator, `the-loved-ones.img` over HTTP | seek 2700, audio track DTS, pause/resume, after ~10 min at 3326 s: 0 dropouts, 0 late, read ahead 637, used 632 |

## DVD

### Navigation (IFO)

`DVD/DVDStructures.swift` reads VIDEO_TS.IFO (title table TT_SRPT) and VTS_xx_0.IFO:

- video attributes (MPEG-2, PAL/NTSC, 4:3/16:9, resolution), audio (AC-3, DTS, LPCM, MPEG; channels, language,
  commentary), subtitles (language),
- PGC: duration (BCD), programs (= chapters), cells with sector range and angle block, mapping of logical -> physical
  stream numbers for audio and subtitles, subtitle color table,
- PTT (chapters per title), time map (TMAP), VOBU addresses.

The main title is the longest title from VIDEO_TS.IFO. The cells of the PGC are played in order, and from an
angle block only the first one (angle 1). The cell sectors count from VTS_xx_1.VOB; the title VOBs (each ≤ 1 GB) are one
concatenated source (`ConcatenatedByteSource`). Chapter = start time of the first program on the timeline of the
played cells. Languages come as ISO 639-1 from the IFO and are mapped to 639-2/B (`de` -> `ger`,
`iw` -> `heb`).

### Program Stream (VOB)

`DVD/ProgramStreamDemuxer.swift`, also for single .vob/.mpg files (`Demuxers.sniff` recognizes the pack header):

- pack header MPEG-2 (14 bytes + stuffing) and MPEG-1, system header, PES with MPEG-2 and MPEG-1 header,
- Private Stream 1: 0x80-0x87 AC-3 and 0x88-0x8F DTS (4-byte header), 0xA0-0xA7 LPCM (7 bytes, format from the header),
  0x20-0x3F subtitles (VobSub),
- NAV packs (Private Stream 2): `vobu_s_ptm` from the PCI.

The 2048-byte packs cut through pictures and audio frames; the demuxer reassembles the streams (video at the
picture start codes, AC-3/DTS at the sync words, subtitles by the SPU length). A PES PTS applies to the first
unit that starts in that PES.

**Timestamps of the MPEG-2 pictures:** On a DVD only the I-frame of each GOP carries a PTS (Gattaca: 20 of 236 pictures).
The others get `anchor + (temporal_reference - tr_I) × interval`; the interval is the time up to the I-frame of the
next GOP divided by the number of pictures in between (checked against 0.6-1.6 × nominal rate). On average this also
fits NTSC film with 3:2 pulldown (29.97 in the header, 23.976 in the stream). Leading B-frames of an open GOP after start or seek
are dropped (they reference the previous GOP).

**Timeline:** Each cell is a segment starting at its start time; a timestamp counts as
`cell start + (PTS - vobu_s_ptm of the first VOBU)`. This keeps cells with their own PTS origin correct as well.

**Seeking:** time map entry <= target (spacing mostly 1-4 s, Gattaca 3 s), then forward via the VOBU addresses up
to the last VOBU before the target (a few 2 KB reads in the same block). Without navigation: bisection by PTS.

### Measured

| Case | Result |
|---|---|
| `gattaca.img` (UDF bridge, 1 title) `engine-probe info` | 6130 s, 28 chapters (= IFO), MPEG-2 720×576 25 fps, PAR 64:45 (16:9), AC-3 en 2.0 / en 5.1 / de 5.1, 14 VobSub with languages and color table |
| whole film `engine-probe packets` (3.4 GB) | 24.4 s; 153,250 pictures = 6130 s × 25, 12,782 I-frames; 191,562 AC-3 frames up to 6129.95 s |
| macOS `engine-probe play` | `readyForDisplay`, 0 late, 0 dropouts; seek to 2700 -> plays at 2701.3 s; audio switch; audio choice "system language de" |
| via `/content/` (Range server, inner paths) | plays, seek to 4000 s, read-ahead used, 0 dropouts |
| Gattaca ISO `tit-157` from the Pi (macOS app) | negotiation `limited` (14 VobSub subtitle tracks not renderable), title `titel-1`; seek 2700, audio switch AC-3 2.0, pause/resume; at 2778 s: 0 dropouts, 0 late, 720×576 displayed | <!-- language-check: german-data (DVD title name of the server) -->
| tvOS Simulator, `gattaca.img` over HTTP | `failed("MPEG-2: not playable, converter needed (no decoder on this device)")`, duration 6130 read |

Tests: `CineviaEngine/Tests/CineviaEngineTests/DVDTests.swift` (synthetic PS: GOP timestamps from
`temporal_reference`, AC-3 across PES boundaries, MPEG-1 PES; Gattaca: IFO, tracks, chapters, picture interval, seeking).

## UHD: Dolby Vision profile 7 with a second PID

On UHD Blu-rays the enhancement layer (EL) is a separate HEVC stream (PID 0x1015) next to the base layer
(0x1011); the RPU (NAL 62) is in the EL. The TS demuxer:

1. reads the DOVI descriptor (0xB0) of the PMT: profile, level, rpu/el/bl_present, without BL the PID of the base layer,
   compatibility ID. Without a descriptor, 0x1015 next to 0x1011 counts as EL (profile 7, level 6, compatibility 6).
   A descriptor with BL (one PID, RPU in the picture) sets the configuration directly on the track.
2. does not expose the EL as a track, reads only the RPU from it and attaches it to the BL picture with the same PTS (the EL can
   come before or after the BL; BL pictures wait until the RPU is there or the EL is already further along),
3. gives the BL track the configuration as `dvcC`. From there everything runs as with MKV profile 7 (Spike 4): convert the RPU to 8.1,
   `hvc1` + `dvvC`.

Tested without a real sample (`DolbyVisionTSTests`): M2TS from 30 P8.1 pictures (Jellyfin) without NAL 62 as BL, the
MEL RPU from dovi_tool plus one EL slice as EL, alternating before and after the BL. Result: one video track profile 7,
30 of 30 RPUs attached, after conversion byte for byte `mel_to_81.bin`, VideoToolbox decodes 30/30 with
`DolbyVisionRPUData` and `DolbyCompatibilityID`.

## Limits

- **No disc menus**, no BD-J/HDMV navigation, no DVD VM (commands in PGCs, jump tables). One title or one playlist
  is played from start to finish.
- **DVD angles:** angle 1 only. **Multiple titles** (series DVDs): selectable via the title number; the library
  does not offer the choice yet (the server reports `further`).
- ~~VobSub not rendered~~: is displayed (addendum). ~~Color change (command 07, karaoke) is skipped~~: implemented (09.11.2026, see `offen.md`).
- **LPCM 20/24 bit** (DVD-specific packing) recognized as `A_PCM/DVD`, not playable; 16 bit works. MPEG audio (MP2) on
  DVDs is not built in.
- **NTSC with pulldown:** soft telecine plays as 24p, since 09.11. also tested with a real NTSC DVD from the Pi
  (Miami Vice, addendum block 2). Hard telecine plays via the inverse conversion (`InverseTelecine`), so far only with
  generated test files; the Pi has no DVD with it.
- **iOS** not run separately; the path is the same as tvOS (no MPEG-2 decoder, Spike 3).
- **UHD:** no real disc image tested; the Pi catalog has none (09.11.: no version above 1080 lines, no HEVC). As with MKV, FEL loses
  the picture detail of the EL. After a seek the RPU is missing for at most the pictures up to the first EL unit.
- **ISO 9660 without UDF** (very old DVDs) is read by the core; not tested with a real disc image. VCD (MPEG-1 in
  Mode 2 sectors) not supported. Of the DVD ISOs on the Pi only Gattaca has been tested.

## For the server session

- `/files/{id}/content/{inner_path}` (extension `disc_image_content`) is missing on the Pi (404 "Unknown path", also
  for `dat-157`); `GET /server` reports only `hls_remux`. `/stream` is enough for playback, but `content` saves
  remote clients the UDF reading pass and would let the server deliver individual M2TS files.
- The protocol has **no folder listing inside the disc image**. The engine assumes: `GET …/content/{folder}/` (encoded, with
  trailing slash) returns a JSON array of the names. Without a listing it assumes Blu-ray (BDMV) and the DVD remains
  unrecognized. Proposal for the protocol: this form, or a `content` field in the tech data.
- Inner path: one path segment with `%2F` or several segments? The engine sends `%2F`; the Range server accepts both.

## Addendum 09.11.2026: core, VobSub, NTSC, tvOS interface

### Disc images via CineviaCore

The engine's own UDF reader (`IO/UDF.swift`) is gone. The engine depends on the package in the submodule
(`.package(path: "../Dependencies/cinevia")`, product `CineviaCore`, submodule at 2bc694a) and reads disc images with
`DiscImage.open` (UDF first, otherwise ISO 9660). `IO/DiscImage.swift` connects the two:

| Part | Job |
|---|---|
| `CoreReader` | the engine's `ByteSource` (file, HTTP with bearer, read-ahead) as the core's `RangeReader` |
| `DiscImageFileProvider` | case-insensitive paths, directories cached, `source(path)` for disc detection |
| `DiscImageFile` | inner file read directly via `DiscImageEntry.segments` from the source (gaps as zeros), not through the core's 64 KB cache |

The core does not need HTTP with bearer; that stays in the engine. What is missing or duplicated in the core is listed in
`offen.md` (addendum core) for the server session.

| Case | Result |
|---|---|
| `swift test` (engine) | all tests green, including Blu-ray and DVD disc image |
| `engine-probe disc_image` on both disc images | tree, sizes and segments as before |
| both disc images via the Range server | seek to 2700, 0 dropouts, read-ahead used |
| Arbitrage `tit-295` from the Pi (macOS app) | negotiation `full`, `00071.mpls`, seek, DTS audio switch, pause, 0 dropouts, read ahead 29, used 24 |
| build macOS and tvOS app | yes; NIO and the other server packages are resolved but not linked (no NIO symbols in the app) |

### Displaying VobSub

`Subtitles/VobSub.swift` decodes an SPU packet (from the VOB, Private Stream 1 0x20-0x3F, or Matroska `S_VOBSUB`)
into the same image sets as PGS: one on display with a premultiplied RGBA image at area x1/y1, an empty one on
hiding. Display, scaling (canvas = DVD picture size) and cache are thereby shared.

- **RLE:** 1-4 nibbles per run (thresholds 0x4, 0x10, 0x40), run 0 = rest of the line, lines byte-aligned, top and
  bottom field separate (command 06).
- **Colors and opacity:** commands 03/04, 4 bits each in the order emphasis 2, emphasis 1, pattern, background.
  The 16 colors come from the PGC (YCrCb, BT.601 to RGB) as CodecPrivate in .idx format (`size:`, `palette:`).
- **Timing:** start and stop from the delays of the control sequences (1024/90000 s), forced subtitles (command 00)
  like PGS `forced`.

| Case | Result |
|---|---|
| Gattaca German (`0xBD21`), all packets | 606 subtitles, 0 errors, 36,617 of 36,617 RLE lines came out exactly |
| first subtitle | from 24.6 s, empty from 27.48 s, at the bottom of the picture (y > 400); PNG from `engine-probe pgs` shows the right text |
| playback macOS, seek to 249 s | `subtitleImage 186,498 334×28 / 720×576` |
| app: playability | VobSub counts as renderable (`subtitles: [srt, pgs, vobsub]`) |

Tests: `DVDTests.swift`, suite "VobSub" (synthetic SPU 4×2 with start/stop, colors and fields; .idx header;
Gattaca German).

### NTSC: 29.97 with pulldown as 24p

NTSC films on DVD are usually stored as 23.976 progressive pictures with 29.97 in the sequence header. The flags
`repeat_first_field` and `top_field_first` in the picture coding extension tell the player which fields to
repeat (3:2 cadence: 3, 2, 3, 2 fields). The PS demuxer now reads the sequence extension (`progressive_sequence`)
and the picture coding extension (TFF, RFF, `progressive_frame`) and counts them in the probe.

- **3:2 film detected** (header 29.97, all pictures progressive, 35-65 % with RFF): picture duration 1001/24000 s; the engine
  shows each picture exactly once on the 24p grid (`softTelecine`). The grid continues across GOP boundaries; the PTS of the
  I-frames lie on the field grid and deviate from it by up to one field. It is only re-anchored on a
  real jump (seek, cell change).
- **Other repeated fields** (mixed material): timestamps from the fields per picture, not averaged.
- **Without a PTS on the I-frame** (repackaged streams) the GOP is anchored at the first picture with a PTS.

Test files: `scripts/test-files-ntsc.sh` creates `TestData/ntsc_pulldown.vob` (720×480, encoded at 24000/1001,
`scripts/pulldown.py` sets header 29.97 and RFF/TFF in a 3:2 cadence, ffprobe: `avg_frame_rate 30000/1001`, `repeat_pict`
alternating) and `TestData/ntsc_2997.vob` (true 29.97 as a cross-check).

| Case | Result |
|---|---|
| `ntsc_pulldown.vob` | detected as 23.976 fps, 480 pictures, all intervals 41.708 ms (± 1 ms), 479 intervals = 19.98 s |
| `ntsc_2997.vob` | stays 29.97 fps, all intervals 33.367 ms |
| playback macOS (`engine-probe abspielen … 4 10`) | 0 dropouts, 0 late, seek to 10 s, end at 20.0 s |

Tests: `DVDTests.swift`, suite "NTSC pulldown" (runs when the test files are present).

### tvOS interface for first launch

| Step | How |
|---|---|
| Launch | without pairing straight to "Find server", otherwise straight to the library; the picker (address, files) stays reachable with Menu |
| Find server | Bonjour `_cinevia._tcp` or address; after choosing, the app requests pairing right away |
| Pair | the server shows the code (protocol: web interface or log), the app six boxes, a number keypad and the remaining time from `valid_until`; focus jumps to the code field |
| Library | search field, Continue Watching row (`GET /progress?watched=false`, bar from position/duration), grid with 6 poster tiles per row (`GET /titles/{id}/images/poster?width=500`, placeholder with title and year on 404), loading more via the cursor |
| Detail page | poster, year, runtime, genres, director, synopsis; per version Play/Continue Watching, tracks with playability; focus first on Continue Watching |

Focus with the Siri Remote: UI test `App/UITests-tvOS/FocusTests.swift` (`XCUIRemote`, focus as identifier as in
`get_view`), Simulator Apple TV 4K tvOS 27.2 against the Pi:

| Test | Result |
|---|---|
| Library | initial focus on the first Continue Watching tile; right along the row, down into the grid, 2× right, down, up back to the same column; OK opens the detail page with focus on `play:`; Menu back to the same tile |
| Continue Watching | OK on the tile: detail page, focus on `weiter:<file>` |
| First launch (`-without-server`) | no Bonjour hit (Pi in a different network), focus on the address field; address via the keyboard, "Connect", pairing requested, focus on the code field, "Code valid for 4:55" |

Found and fixed along the way:
- On tvOS, `.searchable` shows a keyboard over the library that takes the initial focus; "down" then hit
  the tile below the search bar. Now a plain search field at the top, initial focus on the first tile.
- Unplayable versions (DVD on tvOS) had only disabled buttons: nothing focusable, the page could
  neither be scrolled nor read. The button stays focusable ("Not playable on this device"), and so do the track rows.
- Poster requests were cancelled when SwiftUI rebuilt the tile, and were never retried. Loading is now no longer
  tied to the tile.

Posters: The Pi does not deliver any yet (`404 "No poster for …"` for all titles, `poster` in the list empty); the
placeholders kick in. The image path was tested with a pass-through proxy in the test (everything to the Pi, posters for even
title numbers as JPEG): 3 loaded, 6 placeholders, 0 errors, only the visible tiles requested (`get_view`
shows the counters in `hint`).

## Addendum 09.11.2026 (block 2): real disc images from the Pi

### What the Pi catalog contains

All 916 titles read one by one (`GET /titles/{id}`, `tech` of the 917 versions, server 870f295):

| Video | Versions |
|---|---|
| MPEG-2 576 25 (PAL DVD) | 576 |
| H.264 1080 23.976 | 279 |
| VC-1 1080 23.976 | 24 |
| H.264 1080 25 | 20 |
| H.264 1080 24 | 14 |
| MPEG-2 1080 23.976 (early Blu-ray) | 2 |
| **MPEG-2 480 29.97 (NTSC DVD)** | **2** |
| HEVC, 2160, HDR10, Dolby Vision | 0 (`hdr` is `["sdr"]` for all) |

The two NTSC versions are the same film: Miami Vice (2006), `dat-195` (`Miami Vice (2006).iso`, title tit-195) and
`dat-431` (`miami-vice/miami-vice.img`, tit-430). The tech data carries no region information; 480 lines at 29.97 is
the tell.

### Miami Vice from the Pi on macOS

Launch arguments `-title tit-195 -file dat-195 -from 600 -diagnose` (and tit-430/dat-431 from 1:00:00), macOS Debug,
negotiation picks the version and playlist `titel-1`: <!-- language-check: german-data (DVD title name of the server) -->

| Version | Section | Pictures/s enqueued | Telecine path | Dropouts | Late pictures | Lead |
|---|---|---|---|---|---|---|
| dat-195 (ISO) | 10:00-11:30 | 23.83 (including startup) | off | 0 | 0 | 2.9-4.2 s |
| dat-431 (IMG) | 1:00:14-1:01:10 | 23.97 | off | 0 | 0 | |

The DVD is **soft telecine**: the header says 29.97, the stream contains progressive pictures with `repeat_first_field` in a
3:2 cadence. The demuxer's probe detects this (`softTelecine`, nominal rate 23.976), the picture runs on the 24p grid, and
the hard-telecine inversion correctly stays off (it only applies to MPEG-2 with nominal rate 29.97; `telecine` is absent from the
DIAGNOSE output). An hour later the rate still stays at 23.97: no switch to true 29.97 in the main feature. Audio AC-3 5.1
English, picture 720×480, BT.709.

### Blu-ray disc image from the Pi: 21 minutes of Arbitrage

Arbitrage (`dat-296`, arbitrage.img) with the main playlist that engine and server now pick identically (`00021.mpls`,
6404.875 s, 11 chapters; previously the catalog picked `00071.mpls` with 13067 s). macOS Debug, `-title tit-295 -file
dat-296 -from 600 -diagnose`, 10:00 to 31:00: 0 dropouts, 0 late pictures, lead 2.4-3.2 s, 27.5 Mbit/s,
RSS 241-259 MB flat, CPU median 17 %. Details in `offen.md` (block 2).

Not tested because the Pi lacks it: **hard telecine on real material** (only `ntsc_hard_telecine.vob`), a
DVD that switches between soft telecine and 29.97 (the probe decides once on opening; a later section
with true 29.97 would get the 24p grid and be re-anchored at every GOP, so it would stutter; the decision
would then belong per GOP, taken from the flags, see `offen.md`), UHD disc images with Dolby Vision (Spike 4).

## Addendum 09.11.2026 (block 3): DVD structure from the core

The engine's own IFO reader (`DVD/DVDStructures.swift`) is gone; since server state 326d1b9 the core
(`CineviaCore.DVDDisc`, its own package `Dependencies/cinevia/CineviaCore`) provides everything the demuxer needs:

| Part | from the core |
|---|---|
| Titles, main feature | `title`, `mainTitle` (longest, then more chapters, then lower number) |
| Timeline | `chains` of the title -> `DVDTitleSet.chains[n].cells` (sectors, duration, angle block; from each angle block the first cell) |
| Chapters | `chapterStarts` (PTT_SRPT); without a program map, the programs of the chains |
| Tracks | `audio`/`subtitles` with `identifier` in the program stream (AC-3 0x80+n etc., subtitles 16:9 or 4:3 depending on aspect ratio), language, extra (commentary, visually impaired) |
| Subtitle colors | `colorTable` of the first chain (0x00YYCrCb) -> `.idx` header for VobSub |
| Seeking | `timeMaps[n]` (only with a single chain) and `vobuAddresses` |

The engine now only opens the VOBs (`VTS_nn_1..9.VOB` in sequence) and hands the core the `VIDEO_TS` folder
case-insensitively (`DVDFolder`). New compared with the old reader: titles spanning several program chains.
Result unchanged: Gattaca 6130 s, 28 chapters (chapter 2 at 236.64 s), 3 AC-3, 14 VobSub with colors, seek to
2700 s; Miami Vice from the Pi as in block 2. Gattaca is no longer in the Pi catalog; tested with `~/Testdaten/gattaca.img`.

## How to verify

    scripts/test-files-ntsc.sh
    cd CineviaEngine && swift test --filter "DVD|MPEG-PS|image|DolbyVisionTS|VobSub|NTSC"
    swift run engine-probe disc_image ~/Testdaten/gattaca.img VIDEO_TS
    swift run engine-probe info ~/Testdaten/gattaca.img
    swift run engine-probe play ~/Testdaten/gattaca.img 12 2700

    # in the repo folder: inner paths as with the server (first hdiutil attach -readonly ~/Testdaten/gattaca.img)
    scripts/range-server.py TestData 8642 --share dvd/content=/Volumes/GATTACA --share images=$HOME/Testdaten &
    (cd CineviaEngine && swift run engine-probe play http://127.0.0.1:8642/dvd/content/ 8 4000)
    xcrun simctl launch --console-pty <tvOS-device> software.juergenkoller.cinevia \
        -open http://127.0.0.1:8642/images/gattaca.img -diagnose

    # VobSub as PNG (first subtitle of the German track)
    (cd CineviaEngine && swift run engine-probe pgs ~/Testdaten/gattaca.img 48417 30)

    # tvOS: focus with the Siri Remote (Simulator), server and token from the environment
    TEST_RUNNER_CINEVIA_SERVER=https://<pi>:48443 TEST_RUNNER_CINEVIA_TOKEN=<token> TEST_RUNNER_CINEVIA_PIN=<spki> \
      xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
      -destination 'platform=tvOS Simulator,name=<Apple-TV-Simulator>'
