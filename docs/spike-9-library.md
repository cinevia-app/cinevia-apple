# Spike 9: The app as a library – server connection, VC-1/MPEG-2, smoothing with real movies

As of 08.11.2026. Against the server on the Pi (`https://192.168.178.148:48443`, server 0.1.0 under its former name, protocol
1.0.0-entwurf.1, 263 titles).

## Answer

- **The server connection works** on macOS and in the tvOS Simulator: add a server (address; Bonjour built, not
  testable against the Pi), pair with the code from the server log, titles with search and cursor, title view with
  versions, tech details and playability per track, playback via `/files/{id}/stream` with a bearer token and
  a pinned key (SPKI). Progress via `PUT /progress/{title}` is built; the Pi does not know the
  endpoint yet.
- **VC-1 has no decoder on any platform**, not even on the Mac: VideoToolbox returns -12906 for
  `vc-1`, `WVC1`, `WMV3`, with and without hardware. MPEG-2 is decoded only on the Mac (software). Both now show in the
  track list and the title view as "not playable, converter needed"; opening fails with a plain message instead of
  playing audio without picture.
- **Smoothing with real movies: not measurable in this VM today.** The frame processor fails (also with the
  state of spike 7, so no regression in the code). The engine falls back cleanly to normal playback;
  for `lowLatency` this fallback was missing, now built in. Dune and Blade Runner 2049 (DTS) play for 3
  minutes without dropouts in the process.

## Server connection

| Step | How | Against the Pi |
|---|---|---|
| Discover | Bonjour `_cinevia._tcp` (TXT `fingerprint` = SPKI), otherwise enter an address | the Pi does not announce itself (`dns-sd -B` empty for 5 s, no Bonjour in the startup log); the address works |
| Add | `GET /server`, pin = `key_fingerprint` (SHA-256 of the SPKI, Base64), checked against the key seen | `rWURXs4U…BfQ=` stored |
| Pair | `POST /pairing`, code from the server log, `POST /pairing/{id}/confirm`, token into the keychain | ger-4 "Apple Virtual Machine 1", rights read, play, control |
| Titles | `GET /titles?limit&search&after` (search while typing, 250 ms, load more at the end of the list) | 263 titles, cursor `s10` -> next 10; search "blade" 2, "dune" 2 hits |
| Title view | `GET /titles/{id}`: versions, tech details, playability from `AppFacade.capabilities` | see below |
| Play | `/files/{id}/stream`, header `Authorization: Bearer`, separate URLSession with pin for the engine | Blade Runner 2049, Dunkirk, Dune, Dead Space Downfall |
| Continue watching | `GET /progress/{title}`, `PUT` every 30 s while playing, on pause/end/switch | 404 "unknown path", the reporter switches off for this server |
| Negotiate | `POST /playback/negotiate` (library, `-title`, control/server path), `VersionSelection` | available since the server state of 08.11. evening (addendum below); before that 404 and fallback to the stream of the first reachable version |

Wrong pin: "server certificate does not match the fingerprint", no connection. Without a pin the first
key seen applies (trust on first use); the fingerprint is shown in the view for comparison.

**Playability per track** (title view; the launch argument `-title` logs it), examples:

| Title | Video | Audio | Subtitles |
|---|---|---|---|
| Blade Runner 2049 | H.264 1080p24 yes | 3 × DTS-HD MA 5.1 yes (DTS core) | 6 × PGS yes |
| Batman Begins | VC-1 1080p24 **no** | 5 × AC-3 yes, TrueHD **no** | PGS yes |
| Dead Space Downfall | MPEG-2 576i25: Mac yes, tvOS **no** | 4 × AC-3 yes | 4 × VobSub **no** (cannot be rendered) |
| Dune (2021) | H.264 1080p24 yes | AC-3 yes, TrueHD **no** | |

The Pi's catalog: 142 MKV H.264, 12 MKV VC-1, 2 MKV MPEG-2, 107 ISO (DVD). The ISO versions are blocked
("container iso: not playable, converter needed"): the engine reads neither UDF nor MPEG-PS.

**Playback via the server** (debug, `-diagnose`):

| Device | Title | Duration | Dropouts | Lead | Audio |
|---|---|---|---|---|---|
| macOS | Blade Runner 2049 | 55 s | 0 | 2.9-3.1 s | DTS core 0.8 % CPU |
| macOS (stored pairing) | Dunkirk | 38 s | 0 | 2.9 s | DTS core |
| macOS | Dune (2021), Blade Runner 2049 | 180 s each | 0 | 2.5-4.2 s | AC-3 or DTS core 0.9 % |
| tvOS Simulator | Blade Runner 2049 | 87 s | 0 | 2.7-3.2 s | DTS core 1.1 % |

## Addendum: negotiation (08.11.2026 evening)

The Pi now runs the new server state (base `/api/v1`, today `/api/v2`; `POST /playback/negotiate`, `/progress`,
`/devices`). The app negotiates every playback starting from the server: the library button (with the selected version),
`-title` without `-file`, and `start_playback` with a title.

Reported capabilities (`AppFacade.capabilities`): containers mkv, m2ts; video hevc, h264 (+ mpeg2/vc1 when the
decoder is present); HDR sdr, hdr10, hlg, dv5, dv7, dv8 (spike 4: the engine converts profile 7 to 8.1); audio ac3, eac3,
aac, pcm, dts; subtitles srt, pgs; at most 3840×2160; frame rates 23.976 to 60.

`VersionSelection` (`App/Shared/VersionSelection.swift`) chooses among the offers:

1. range only (the engine does not play HLS),
2. a requested version stands alone,
3. `full` before `limited`, then the server's order,
4. with motion smoothing, first a version with at least 48 frames/s (the converter's 60p version); the engine does not
   smooth it again (`sourceFastEnough`). Without smoothing the original rate first, 60p only if there is nothing else.

Against the Pi (Dune 2021, `tit-81`, macOS debug, 15 s each):

| Smoothing | Choice (log line `… choice …`) | Playback |
|---|---|---|
| off | `dat-81 original limited sdr, original rate [track 2 (truehd, eng) not playable; track 4 …]` | plays, 0 dropouts, AC-3 German |
| lowLatency | `dat-81 …, no 60p version, live smoothing` | plays from 0:05 (progress from the first run), the frame processor fails in the VM, fallback to the normal path |

There is no 60p version on the Pi yet (all 264 titles have one version; frame rates 23.976: 142, 25: 113,
24: 7, 29.97: 2). The choice is therefore checked only with mocked responses (`-version-picker-check`, seven
cases). Noticed on the server (for the server session): it reports "no playable audio track in de, en" although
AC-3 `deu` and `eng` are offered (ISO 639-1 vs. 639-2), and `url` does not carry an `access` yet.

## VC-1 and MPEG-2

`VideoDecoderSupport` (engine) creates a probe session once per process:

| Codec | macOS 27 (VM, M5 Max) | tvOS Simulator |
|---|---|---|
| H.264, HEVC | yes | yes |
| MPEG-2 (`mp2v`) | yes (software, hardware no) | no |
| VC-1 (`vc-1`, `WVC1`, `wvc1`, `WMV3`, `wmv3`, `WMV9`, `VC-1`) | no, -12906, also with hardware disabled | no |

The SDK headers name no VC-1 codec type; there is no software decoder. VC-1 needs the converter
(or a decoder of our own, a lot of work). In Matroska, VC-1 appears as `V_MS/VFW/FOURCC` with `WVC1` in the
BITMAPINFOHEADER; the engine now recognizes this and shows "VC-1" instead of "VfW".

The app reports the video codecs from this probe to the server (`Capabilities.video`), no longer fixed per platform.

## Smoothing with real movies

See `spike-7-smoothing.md`, section "With real movies (spike 9)".

## Along the way

- **Debug build and keychain:** a freshly built, ad hoc signed program triggers a system prompt when reading the old
  pairing token; in a test run the app then hangs. That is why `-server` does not read the
  keychain at all.
- **Correction to ea2c7f5:** the commit message says that the Pi's `/server` reports an outdated
  certificate fingerprint. That was a measurement error (control session); the fingerprint is correct. The key is
  pinned anyway, as the protocol requires.

## Addendum: series, iOS and macOS, matching (09.11.2026)

**Series.** The server delivers episodes as `kind: episode` with `series {title, season, episode, tmdb_id, episode_title?}`;
on the Pi there are 444 episodes among 860 titles. The app groups them itself (`App/Shared/Series.swift`): the key is
`tmdb-<id>`, without a TMDB ID `name-<title>`; a series appears in the library where its first episode was. Because
`GET /titles` knows no grouping, the library loads the whole catalog when not searching (500 per page, two
pages on the Pi); that yields 8 series and 220 individual titles (or 218 with availability, depending on the server state). The
series view shows seasons as sections, per episode the name (`episode_title` or "Episode n"), a progress bar and a checkmark for
watched, at the top "watched x of y" and "Continue with SxxEyy".

**Continue watching** reads all progress entries (`GET /progress`, all pages). Movies appear with an open position, a series
appears once with its next episode: the most recently changed episode if it is open and past 5 s, otherwise the
next unwatched one after it (starting over at the end). Checked synthetically (`-series-check`, result "series good");
setting progress on the Pi was not approved.

**iOS and macOS** are now at the level of tvOS: first launch (unpaired: find the server and pair, paired:
library), poster tiles, continue watching, detail page with versions, tracks, playability and chapters
(`GET /files/{id}/chapters`, a chapter plays from its start). Mac and iPad at full width: sidebar
(library All/Movies/Series, server, address & files) with the stack on the right. Mac: arrow keys select a tile,
Return opens, Esc goes back, ⌘, opens the settings. The first-launch flow runs when the app starts, not on the
view, and loads the list and continue watching right away (otherwise the list stayed empty without a visible window).

**Settings** (the same on all platforms): audio language, subtitle language ("Off (forced only)" or a language,
chosen after the audio), smoothing, server (name, rights, key, choose another server, forget),
API & MCP.

**Matching** on the detail page: status with lock and IDs, reason and candidates from `GET /review` (the list has
no per-title filter; the app loads it once in full, 860 entries on the Pi), evidence with matches/does not match, last
check, if the server provides it. "Confirm match" sends `PUT /titles/{id}/identity {status: confirmed}`
(locks), a candidate `{tmdb_id}` or `{wikidata_id}` (for locked titles with `locked: false`). The server cannot state the
token's rights; the app remembers them from the pairing result and after a 403. Without
`maintain` the buttons are inactive.

**UI tests** against the Pi, all green:

| Target | Tests |
|---|---|
| iPhone 17 (iOS) | first launch without pairing (code field, time left), series view (X-Files one entry, episode 1 not listed individually, season, detail), matching |
| iPad Pro 11" | the same three, plus sidebar and Series filter |
| Apple TV 4K (tvOS) | first launch, library, series with the remote (episode, down, detail, Menu back), continue watching, matching visible |
| macOS | no UI test; via the control API: library 8 series + 218 titles, X-Files 44 episodes, detail with 12 chapters, 4 candidates |

Exactly one title was confirmed: tit-30 (Blade Runner 2049) in the iOS test with `CINEVIA_CONFIRM=tit-30`, afterwards
"confirmed, locked by EnginePflege · TMDB 335984, Wikidata Q21500755". Later runs see the title as confirmed
and only check the display. Without `CINEVIA_CONFIRM` the test confirms nothing.

## How to verify

    # Token on the Pi (read and play only):
    ssh nginuser@192.168.178.148 '/tmp/cinevia-server token create --data /tmp/cinevia-data --name Engine --permissions read,play'
    # App (debug), server in memory only:
    Cinevia.app/Contents/MacOS/Cinevia -server https://192.168.178.148:48443 -server-token <token> \
        -server-pin rWURXs4UPBVHOpmDbgeq2XjhJ5cVZSgahO/5OhTSBfQ= -library-search blade -title tit-30 -diagnose
    # Pairing via the app's control API, code from the server log on the Pi:
    … -control-port 47861 -control-token t
    curl -X POST -H 'Authorization: Bearer t' -d '{"address":"https://192.168.178.148:48443"}' http://127.0.0.1:47861/api/v2/server
    curl -X POST -H 'Authorization: Bearer t' -d '{}' http://127.0.0.1:47861/api/v2/server/pairing
    curl -X POST -H 'Authorization: Bearer t' -d '{"code":"<code>"}' http://127.0.0.1:47861/api/v2/server/pairing
    # UI tests iOS (maintenance token: token create ... --name EnginePflege --permissions read,play,control,maintain):
    TEST_RUNNER_CINEVIA_SERVER=https://192.168.178.148:48443 TEST_RUNNER_CINEVIA_PIN=<pin> \
    TEST_RUNNER_CINEVIA_TOKEN=<read> TEST_RUNNER_CINEVIA_PFLEGE_TOKEN=<maintain> \
      xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS -destination 'platform=iOS Simulator,name=iPhone 17'
    # tvOS likewise with -scheme Cinevia-tvOS; self-check of the series logic:
    Cinevia.app/Contents/MacOS/Cinevia -series-check
