# Spike 2 (app side): MPEG-TS/M2TS, MPLS and CLPI, subtitles, read-ahead

As of 08.11.2026. Question from `analyse.md` sections 6.3 and 12: Can the app play a Blu-ray folder
(BDMV) directly, locally and via HTTP Range, without the detour through MKV?

Not part of this spike: the UDF 2.50 reader. The disc image was mounted by the system with
`hdiutil attach -readonly`; the engine reads BDMV through a file interface (`FileProvider`), behind which
the UDF reader (app or server) fits later.

## Answer

**Yes for Blu-ray with H.264 and AC-3/LPCM**, in the tvOS Simulator and on the Mac, locally and via HTTP.
DTS and TrueHD without an AC-3 core stay silent (no Apple decoder), PGS is read and decoded
but not yet displayed.

| Check | Result |
|---|---|
| Detect main playlist | 11 playlists; `00002.mpls`, 84:06, 17 chapters, 1 PlayItem (clip 00006, 20.2 GB) |
| Tracks from STN + CLPI | H.264 1080p 23.976; DTS-HD MA deu/eng (not playable); AC-3 2.0 eng (default); PGS deu ×2; IG |
| Play the first minute | macOS without a window (file), macOS app (HTTP, `.mpls`), tvOS Simulator (HTTP, folder): 60 s each without dropouts, `420v` 1920×1080 BT.709 |
| Seeking via EP_map | 5489 entry points; targets 600/2700/5040 s land 0.9/0.64/0.88 s before, 16 frames decoded invisibly, one block read |
| Playlist with several items | `00005.mpls` (20 items, LPCM): transition at 58.06 s without a gap, audio and video continue |
| LPCM | 16 and 24 bit stereo play (never before: the track was called `A_PCM/BLURAY`) |
| Decode PGS | track 4609, first 5 min: 63 display sets (32 with an image), 0 errors, 3658 RLE lines all exactly object-wide; one image inspected: white text, black outline |
| Text subtitles (SRT) | visible in the simulator 1.001–4.0 s and 12.005–15.0 s (synchronizer clock, 50 ms grid) |
| Generated M2TS/TS | HEVC 10 bit HDR10 + AC-3 + E-AC-3 (192), H.264 + AC-3 (192 and DVB 188), H.264 + LPCM 16/24 bit: tests green |

## Structure

    FileProvider (local | HTTP with JSON folder listing)
      -> BlurayDisc           index.bdmv, PLAYLIST/*.mpls (loaded in parallel), main playlist
      -> BlurayPlaylistDemuxer  PlayItems one after another, timeline across all items, languages from STN
           -> TransportStreamDemuxer per clip (M2TS 192 B; IN/OUT_time, EP_map from the CLPI)
                PAT/PMT, PES (PTS/DTS, 33-bit overflow), Annex B -> length prefix,
                parameter sets -> avcC/hvcC, AC-3 sync frames, LPCM header, raw PGS
      -> (as in Spike 1) VideoFormatFactory, Feeder, display layer, audio renderer
    MediaOpener: file -> Demuxers.open (signature), .mpls -> disc three levels up, folder -> disc

The Matroska and TS demuxers share the protocol `MediaDemuxer`; the playback part does not know the container.
For the probe the TS demuxer reads until every video track has 48 DTS and parameter sets and every
audio track a first frame (at most 24 MB); the frame rate follows from the DTS span and is snapped to
standard rates.

**Main playlist:** longest running time (to the second), on a tie more chapters, then fewer items
(fragmented playlists for obfuscation), then name. Unambiguous on this disc.

**HTTP:** folder listing via GET on `…/PLAYLIST/` as a JSON array (convention with `range-server.py`,
to be fixed in the later server protocol). Small files with one GET without Range. Opening the
disc: 16 requests (index.bdmv, listing, 11 MPLS concurrently, CLPI, length and first block of the M2TS).

## Bugs only the real disc revealed

- **END segment came minutes too late:** The TS demuxer emitted a PES only on the next PES of the same PID.
  For PGS this meant: clearing a subtitle only came with the next subtitle. Now a PES with a known
  length is emitted immediately.
- **LPCM never playable:** The header was read, but the track was not renamed to `A_PCM/INT/BIG`.
- **Audio supply too small with LPCM:** 192 packets are only 1 s with 5 ms PES; the feeder now limits
  audio by time (2 s). Lead with LPCM was 1.6–2 s before, now 2.8 s.
- **DTS placeholders:** Tracks without a decoder showed 8000 Hz/1 channel; now key data from the STN.

## Subtitles

- **Text (S_TEXT/UTF8):** The feeder collects the cues of all text tracks (it reads ~2–4 s ahead), the
  engine sets `subtitleText` at the synchronizer's 50 ms tick, the UI places the text at the bottom
  center of the picture rectangle. Simple markup (`<i>`, ASS overrides) is removed.
- **PGS:** `PGSDecoder` reads PCS/WDS/PDS/ODS/END (also across packet boundaries and with a `.sup` header),
  decodes the RLE bitmaps, converts the palette (BT.709, limited range) to RGBA with
  premultiplied alpha and respects cropping and the forced flag. The display sets of the selected
  track are kept in a 30 s window. **Display is a follow-up task** (see `offen.md`).
- engine-probe `pgs <source> [track] [until-sec]` prints per display set the time, position, size, coverage and
  the RLE line check.

## HTTP read-ahead

During sequential reading the block reader requests the next two 4 MiB blocks, **one after another**:
in parallel they shared the line, and the block needed next arrived later than without
read-ahead (first attempt: a 3 s dropout, see below). Jumps cancel the read-ahead.
In addition the engine now buffers: if the lead falls below 0.1 s, the clock stops and resumes at 1 s,
instead of showing frames too late.

Measurement with `range-server.py --mbit N --latency MS` (shared bandwidth for all requests, latency per
request), release build, `engine-probe abspielen`, `ENGINE_READ_AHEAD=0|2`:

| File, line | without read-ahead | with read-ahead (2) |
|---|---|---|
| Disc 1080p (~30 Mbit/s), 45 Mbit/s, 100 ms, 40 s | 1 dropout; demuxer waits 13.5 s in 9 requests; lead 0.07–4.1 s | 0 dropouts; 0 ms waited after opening; lead 3.2–4.0 s |
| 2160p file (18 Mbit/s, 10 s), 45 Mbit/s, 100 ms | 0 dropouts, 6.2 s waited | 0 dropouts, 5.3 s waited |
| 2160p file, 22 Mbit/s, 60 ms | 2 short dropouts | 2 short dropouts (parallel instead of sequential: 1 dropout of 3 s) |
| 2160p file, unthrottled | lead min. 0.01 s | lead min. 1.07 s |

Reading: if the line is barely faster than the movie (22 vs. 18 Mbit/s), read-ahead does not help; it
creates no bandwidth. If it has headroom, read-ahead keeps the line busy while the queues
in front of the renderers are full, and the round-trip time only matters when seeking (1.1 s at 45 Mbit/s).
With 6 blocks the 2160p file is too short for a steady state; most of its
waiting time falls on opening (header, cues at the end, back).

Compute time: the TS demuxer (release) parses 10 min of the disc (2.2 GB) on the Mac in 24 s, i.e. about
25 times faster than real time. Not measured on the Apple TV.

## Tools

- `engine-probe playlists <folder>`, `info|spulen|abspielen|pgs` accept folders and `.mpls`;
  `abspielen <source> [sec] [target] [overrun]`.
- `range-server.py`: subpaths, folder listing as JSON, `--share name=path` for mounted disc images
  (nothing is copied), `--mbit`, `--latency`, `--address`.
- App: launch argument `-subtitle <nr>`, `-seek-target <sec>`; Blu-ray folder in the file dialog (iOS/macOS),
  on tvOS as a URL with `/`.
- Tests: 47 (TS files, Annex B, MPLS/CLPI synthetic per BD-ROM structure, main playlist, PGS RLE,
  display set across packet boundaries, text cues).
