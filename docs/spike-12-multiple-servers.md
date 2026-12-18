# Spike 12: multiple servers as one library

Task Engine 12, item 3 (10.11.2026). The owner is moving disc images to a second machine (Lakeside) with its own
server. Question: what does the app need in order to show two paired servers as one library? Result: a plan in
stages, an effort estimate, the minimal version, and a small prototype of server selection (section 5). Nothing is
merged yet.

## 1. Findings

Measured on 10.11.2026 against the Pi (server 0.2.0, read-only), a locally built server 0.2.0 from the submodule
("Lakeside (Test)", 127.0.0.1:8798, without TLS, three films) and the demo server.

| Finding | Value |
|---|---|
| Title IDs | sequential per server: Pi `tit-7`, `tit-30` … `tit-655`, second server `tit-1` … `tit-3`. **They are certain to collide** as soon as the second server has more than a few titles. The same applies to `dat-`, `fas-`, series keys and profile IDs. |
| Server identifier | `GET /server` returns `server_id` (Pi `srv-57df1d4af049`, test server `srv-fb0b1392de6e`), stable across restarts and address changes; today the app keys by **address**. |
| Pairing | per server its own token, its own `device_id`, its own permissions, its own key (TLS pin). One token works with only one server. |
| Server channel | one SSE connection per server (`DevicePath`); commands come only from the server with which it is open. |
| Profiles | live on the server (`GET /profiles`), IDs and PINs per server; the same family has two profile lists. |

What the app already keeps **per server** today (supports a merge): catalog on disk
(`Caches/Catalog/<Server>.json`), responses for detail page, Continue Watching and watchlist (`ResponseDisk`,
`Caches/Catalog/responses/<Server>/`), posters (`Caches/Poster/<Server>/`), active profile (`app.profile.<address>`),
pending progress (`ProgressReporter.pending[address]`), reachability (`ServerReachability`,
`ConnectionWatchdog`), offset on the server, permissions (`Registered.permissions`).

What knows **only the title ID** (needs to get the server added): `AppUI.path` (`.title(id)`, `.series(key)`),
`titleStates`, restoration (`Caches/Catalog/state.json`), deep links (`://title/<id>`, `://play/<id>`),
Top Shelf snapshot (one `server` field for all entries), watchlist and Continue Watching in the interface,
availability, next episode, the element IDs of the control interface (`title:<id>`, `continue_watching:<id>`, `play:<dat>`)
and the inputs/outputs of the control tools (`title_id`).

## 2. Plan: what a unified library needs

1. **Identifiers per server.** Internally `TitleRef(server: server_id, title: id)` instead of `String`; externally (deep links, Top
   Shelf, restoration) `<server_id>/<id>`. The control interface keeps `title:<id>` as long as only one server is paired,
   and with two uses the full form `title:<server_id>/<id>` (the old form stays valid for the first server,
   so scripts don't break). Move the keys of caches and settings from the address to `server_id`
   (one-time migration at launch; a changed IP then no longer loses anything).
2. **Catalog.** `/titles` of both servers in parallel, pages per server with their own `next` cursor, merged in sorted
   order in the app (k-way merge by the selected sort order). Filters and genres apply the same per server. Duplicates
   (during the move the same film is on both): merge via the match (TMDB ID) and runtime, otherwise
   show both with the server name as a subtitle. Play uses the reachable one; if both are, the one with the progress.
3. **Continue Watching and watchlist.** Load per server (as today), merge by `last`; for duplicates, the newer state.
   Progress stays **per server**: it is reported to the server of the file being played (ProgressReporter is already
   structured that way; only the key becomes `server_id`). No sync between servers in the app; for the move the
   server has `exportieren`/`importieren` (progress, matches).
4. **Search.** Both servers in parallel, each with its own deadline; hits from the faster one appear immediately, those of the other
   are added. An unreachable server provides its hits from the catalog on disk (marked).
5. **Failure of a server.** Reachability is already per address (item 1 of this task); the banner then names
   the server ("Lakeside unreachable, retrying"). Its titles stay visible from the cache,
   Play shows the message with "Try Again". If the title is also on the other server (duplicate), the
   message offers "Play from the other server" in the same place. During playback the engine does not switch
   servers on its own (different file, different byte positions).
6. **Top Shelf.** The snapshot gets the server per entry (`server_id`, links in full form); the extension
   still reads only the file, no network. Content: the merged Continue Watching (item 3).
7. **Profiles.** Separate per server. Unified only if a profile with the same name exists on both (then
   selected together, PIN per server); otherwise the second server's library stays off for that profile. The age rating
   applies per server (a kids' profile must not be open on the second server just because it is missing there).
8. **Server channel, permissions, maintenance.** Per server one pairing and one server channel (two SSE connections; both servers
   may control the app). Settings > Server Status, Jobs, Not Playable, Converter: with a server picker at the top,
   not unified.

## 3. Effort

Estimated in sessions like this one (each about 300 to 600 tool calls):

| Stage | Content | Effort |
|---|---|---|
| A Server selection | finish the prototype (section 5): sidebar (iOS/macOS) or tab (tvOS) with the paired servers, key `server_id` instead of address with migration, both server channels open, UI tests, Top Shelf of the selected server | 1 to 2 |
| B Identifiers | `TitleRef` through path, restoration, deep links, Top Shelf, control interface (golden, docs), caches | 2 to 3 |
| C Merging | catalog with pages per server, search, Continue Watching and watchlist merged, duplicates, profiles with the same name | 3 to 5 |
| D Failure | banner per server, titles from the cache marked, play from the other server for duplicates | 1 to 2 |

In total 7 to 12 sessions. On the server side nothing is needed for A and B; for C a stable identifier per film
in `TitleSummary` (TMDB ID of the match or checksum of the main file) helps with duplicates, otherwise the app has to fetch the
detail page for each title.

## 4. Minimal version

**Stage A: server selection.** Both servers stay paired, the library shows one, switching happens in the
sidebar or, on tvOS, at the top. This covers the move (a film is either on the Pi or in Lakeside, the
duplicates are temporary), costs the least and leaves B and C open: the identifiers don't collide because only
one server is ever visible. After that B, because otherwise Top Shelf and deep links point to the wrong server after a switch;
C only once the owner uses both libraries side by side permanently.

## 5. Prototype of server selection (superseded by section 6)

Implemented (commit "Serverwahl (Prototyp, Spike 12)"):

- `ServerConnection.further`: paired servers that are not currently registered, each with its own token in the keychain
  (account `token.<address>`), stored under `server.more`. `connect_server` to a new address **parks** the
  previously paired server instead of deleting its token; that way a second one is added with Connect and Pair.
- `switchOver(address)`: parks the registered one, registers the selected one (token back into the main slot), ends
  the old one's server channel and starts the new one's, re-queries the permissions. `AppUI.serverChanged` clears the
  library, goes to the library and loads as after a return; the `ConnectionWatchdog` takes over the state of the
  new server (disconnected: banner and probes).
- Interface: Settings > Library Server "Switch to <name>" for each further server (`server_toggle:<key>`).
- Control interface: `switch_server` (POST /server/switch), `list_servers` shows the further ones with `origin: another`.
- Test mode: `-server2 <address> -server2-token <token>` adds a further server in memory only.

Tested (iOS Simulator, control interface):

| Case | Result |
|---|---|
| Demo server registered, test server 0.2.0 as further server | `list_servers`: registered the demo server, further "Lakeside (Test)" |
| Switching in Settings | library shows `tit-1` … `tit-3` of the test server, no titles of the demo server; the demo server is now the further one |
| Server status after switching | version 0.2.0, load, backup and sources of the test server |
| Switching to a server whose port is closed (connection-mock) | library from the cache immediately (Continue Watching, watchlist, tiles) with banner, `get_connection` disconnected "Connection refused (-1004)"; port open: connected after 12 s, banner gone |

Limits of the prototype: only the registered server has a server channel (the parked one cannot control the app); Top
Shelf, deep links and restoration still point with bare IDs after a switch (stage B); keys by address
(a new IP of the server means pairing again); no dedicated sidebar, only the button in Settings; not tested against the Pi
(create nothing there; a pairing would be a new device on the server).

## 6. Stage A implemented (Task Engine 13)

Done. What the prototype still left open:

- **Key `server_id`** instead of address for caches, posters, profile choice, progress, offset, own
  jobs, restoration and parked token (`token.<server_id>`). Old entries migrate as soon as the app learns the
  identifier (`GET /server` without token at launch); a new address of the same server no longer means pairing
  again, `connect_server` updates the address.
- **Screen `server_choice`**: tvOS at the top of the library (button with the name of the server shown), iOS/macOS
  Settings ▸ "Choose Server …". Per server name, address, traffic light (registered one from the watchdog, parked ones probed once per
  opening), "Switch", "Remove …" with confirmation, "Pair Another Server …".
- **Switching ends playback** (the position still goes to the old server) and closes Settings.
- **Removing** deletes the token and everything local for that server (including pending progress; the confirmation states the
  number); via the control interface only a preview (`preview_server_removal`), `activate server_remove:<k>` answers 409.
- **Bonjour**: paired servers show "active" or "paired" in the search; tapping switches instead of pairing again
  (the TXT record has no `server_id`; matching via the address, after connecting via the identifier).
- Tools `list_servers` (with `server_id`, `key`, `traffic_light`), `switch_server` (address or `server_id`),
  `preview_server_removal` (preview); screen `server_choice` in `navigate`; texts de/en.

Tested (Simulator, demo server 1.0.0-entwurf.1 and locally built server 0.2.0 "Lakeside (Test)"):

| Case | Result |
|---|---|
| UI test iOS `ServerPickerTests` | two servers with green traffic light, Switch shows only `tit-1`/`tit-3`, cancelling Remove leaves both, confirming removes and shows the demo server again (95 s, green) |
| UI test tvOS `ServerPickerTests` | remote up/right to "Server", down to "Switch", header names the new server |
| Migration address → `server_id` | server off, app starts with catalog under `http___127_0_0_1_8798`; server on: files and `app.profile` under `srv-fb0b1392de6e` |
| Control interface | `list_servers` both with identifier and traffic light, `preview_server_removal` preview, `activate server_remove:…` 409 |

Limits: only the registered server has a server channel; Top Shelf and deep links carry bare IDs (stage B),
restoration does not apply after a switch; not tested on the Pi (don't create a second pairing there), the owner
does that in run AJ (`docs/device-test.md`). Next stage: B.

## 7. Stage B implemented (Task Engine 14)

Done, leaner than planned in section 2 item 1: as long as the library only ever shows one server (stage A),
the interface and control interface need no internal `TitleRef`; the IDs apply to the registered server. Externally,
links carry the server:

- **Deep links** `title`, `series`, `play` with `server=<server_id>` as a query parameter (not as a path
  `<server_id>/<id>`): older links without it stay valid (registered server); other targets never carry it.
  `ViewLink.text(schema:server:)`, `ViewLink.server(_:)`.
- **A link to another paired server** switches over (like "Switch"); if playback is running, the app asks
  ("Switch to <server>?", elements `link_confirmation`, `link_switch`, `link_cancel`). Unknown server: 404.
- **Top Shelf**: snapshot and entries with `serverID`, links with `server=`; the extension still reads only the
  file. Tapping a tile of the previous server (the snapshot is rewritten after a switch; until
  then the Top Shelf still shows the old ones) leads to the right server.
- **Restoration**: if the saved state belongs to another paired server, the app switches there at launch
  (without confirmation, nothing is playing at launch) and restores path and card.

Tested (iOS Simulator, demo server `srv-beispiel` and local server 0.2.0 `srv-fb0b1392de6e`):

| Case | Result |
|---|---|
| `open_link ://title/tit-1?server=srv-fb0b…` with demo registered | switched over, detail page "Langer Abend (2020)" |
| `?server=srv-gibtsnicht` | 404 `not_found`, nothing switched |
| Link to the demo server during playback on the second | confirmation; Cancel: playback continues; Switch: title on the demo server |
| Playback on the second server, app quit, launch with `-server` demo and `-restore an` | switched to `srv-fb0b…`, card "Continue at 0:39?" |
| UI test `ServerPickerTests` (iOS) | `testLinkWithServer` and `testSwitchAndRemove` green |

Finding along the way: the confirmation as a SwiftUI `alert` first reset the binding when "Switch" was tapped and
then ran the button action, which no longer found the confirmation; now with `presenting:`. Control interface: `switch_server`,
`open_link` and the element IDs stay without server (`title:<id>` applies to the registered one); the full form
`title:<server_id>/<id>` is only needed in stage C, when two libraries are side by side. Not tested on the Pi (no
second pairing there); the owner does that in run AK.
