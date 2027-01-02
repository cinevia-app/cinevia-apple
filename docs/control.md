# Control via REST API and MCP

The app can be controlled from outside on macOS, iOS and tvOS: from Claude Code (MCP), with curl, from
scripts or other devices. The basis is a tool catalog. The MCP tools, the REST routes and the OpenAPI
description are all generated from it. A command therefore has one meaning, whichever way it arrives.

Brief: `docs/auftrag-control.md`. Tools: `docs/control-tools.md` (generated). <!-- language-check: german-data (internal file name) -->
OpenAPI: `docs/control-openapi.json` (generated). Test report: `docs/control-test.md`.

## Structure

    CineviaControl/                 Swift package (macOS 15, iOS 18, tvOS 18), no third-party packages
      Facade.swift                    protocol AppControl: what the app offers to the control API
      Catalog/ControlTool.swift       one tool: name, tier, role, schemas, REST route, deadline, action
      Catalog/Catalog.swift           the tools (ControlCatalog.app)
      Catalog/Schemas.swift           JSON schemas; protocol types as in cinevia/protocol/openapi.yaml
      Catalog/OpenAPI.swift           OpenAPI 3.1, Redoc page, Markdown reference
      Service/ControlService.swift    listener (Network.framework), checks, REST, MCP, pairing
      Service/HTTPConnection.swift    HTTP/1.1 over NWConnection (keep-alive, limits, SSE chunked)
      Service/Watchdog.swift          host check, LAN addresses
      Security/                       access grants (tokens), pairing (PIN), certificate (self-signed), keychain
      Server/LibraryClient.swift      HTTP to the library server: pinned fingerprint, pairing, SSE /events
      Server/DevicePath.swift         server path: commands from device.command through the catalog, state via PUT
      ControlHub.swift                for the UI: on/off, LAN, port, access grants, PIN, certificate
      Audit.swift                     Unified Log (category "control") and ring buffer for get_log
      AppMock.swift, Probe.swift      mock of the app for tests and the command-line tool
      Sources/control-tool            tools | openapi | reference | service (probe service without the app)
    App/Shared/AppFacade.swift        AppControl for the real app (engine, session, UI)
    App/Shared/AppUI.swift            UI state (screen, revealed parts, focus)
    App/Shared/ServerConnection.swift find, connect and pair library servers; starts the server path
    App/Shared/SettingsView.swift     page "API & MCP", PIN notice, QR code

The MCP core (JSON-RPC, Streamable HTTP, revisions 2025-11-25 and 2026-07-28) comes from
`CineviaMCP`. The protocol types (`ControlCommand`, `PlaybackState`, `Device`, `Capabilities`,
`CommandAck`, pairing) come from `CineviaProtocol`. Both live in the open server repo, included
as the Git submodule `Dependencies/cinevia` (branch main) via `.package(path: "../Dependencies/cinevia/…")`. The package provides the transport itself:
NWListener instead of SocketHTTP, because only NWListener runs on iOS and tvOS and can do TLS and Bonjour.

The control API calls the same functions as the buttons: `AppFacade` works with `PlaybackEngine`,
`AppSession` and `AppUI`. The engine is only touched through its public interface.
`navigate` with `activate` triggers the same action as a click on the element.

## Addresses

| Path | Address | When |
|---|---|---|
| Loopback | `http://127.0.0.1:47811` | always, when control is on |
| LAN | `https://<ip>:47812` (port + 1) | switch "In the local network" (default: on for iOS/tvOS, off for macOS) |
| Bonjour | `_cinevia-app._tcp` | with LAN; TXT: `path=/mcp api=/api/v2 version id tls=1 fingerprint=<sha256 hex>` |

Paths: MCP `/mcp`, REST `/api/v2/…`, description `/api/v2/openapi.json` and `/api/v2/docs`
(Redoc), public `/api/v2/health`. The port can be chosen in the settings (1024 and up).

## Security model

- **Bearer token** for everything except health, openapi.json, docs and pairing. Tokens (`st1_…`)
  are stored only as a salted SHA-256 hash in the keychain. The comparison runs in constant
  time across all access grants. 10 wrong tokens per address within 60 s result in 429.
- **Expiry and renewal**: tokens from pairing are valid for 180 days, tokens created in the app for 365 days.
  Before expiry the client calls `renew_token` (`POST /api/v2/tokens/renew`, any role): new token,
  same role, same lifetime from now on; the old one stops working immediately. An expired token
  results in 401 `token_expired`; then only pairing again helps. The settings flag access grants that
  expire within 14 days.
- **Rate limit per token** (token bucket, with a reserve for short bursts): `search` every 150 ms,
  `get_state` once per second (reserve 2), all other tools together 20 per second (reserve 20).
  Too fast: REST 429 `too_many_calls` with `Retry-After` (seconds), MCP error -32015 with
  `data.retry_after_ms`. The server path is exempt; the library server throttles it.
- **Roles** `read < control < manage`. Every tool has a tier (`read`, `interaction`,
  `destructive`) and a minimum role. Missing role: MCP error -32013, REST 403 `role_missing`.
  Pairing grants `control` for 180 days. `manage` is only available through a token that was
  created in the app. The control feature itself (on/off, LAN, port) cannot be changed via the API
  (403 `app_only`).
- **Host check** against DNS rebinding. On loopback only loopback names are accepted. On the LAN additionally
  IP literals, `.local` names and the names in the certificate. Other hosts result in 403 `host_rejected`.
- **Origin**: Any Origin sent that is not on the list (currently empty) results in 403.
  So no web page in a browser can talk to the app. Single exception, only in test mode (Build 12): when
  the app serves the cockpit page itself (`/cockpit/`, see "Cockpit"), exactly the origin of the address addressed
  is accepted (scheme, host and port of this request); the token is still required. The customer build has neither the page nor the exception.
- **TLS on the LAN**: self-signed ECDSA P-256 certificate (825 days, SAN: devicename.local,
  localhost, LAN IPs). It is kept in the keychain. Clients pin the SHA-256 fingerprint
  they know from Bonjour, the QR code or pairing. The API gives it with colons
  (like the protocol), Bonjour and the QR code without.
- **Limits**: headers 16 KiB (431), body 1 MiB (413), no chunked upload (501), idle 30 s,
  at most 32 connections. Duplicate Host, Content-Length or Authorization headers result in 400.
- **Pairing by PIN** as with the server (`PairingRequest` → `PairingProcess` → `PairingResult`).
  The app shows the 6-digit PIN in large type. There is only one pending request; it is valid for 5 minutes.
  After 5 failed attempts the answer is 410; per address at most 5 requests in 10 minutes are allowed.
  While a pairing is pending, `screenshot` returns 409, so the PIN cannot leak through an
  image.
- **Audit**: every tool call (REST, MCP, server path, resources) with access grant, address, result
  and duration in the Unified Log (subsystem = bundle ID, category `control`, level notice, so it is
  persisted). Plus every rejection: 401 (no bearer, wrong or expired token), 403 (host,
  origin, missing role), 429 (failed attempts, rate limit), token renewed. The last 500 entries
  are returned by `get_log`. On the Mac: `log show --predicate 'category == "control"' --info --last 1h`.
- **Errors**: REST as RFC 9457 `application/problem+json` with a `code`
  (`invalid_request`, `not_authenticated`, `role_missing`, `not_found`, `wrong_code`,
  `pairing_expired`, …). If the server rejects a forwarded call with a message, its code
  and values are in `detail_code`/`detail_values` as with the server (for example `track_no_image` with `track`, `format`);
  over MCP only the text arrives, because the MCP core passes no data with tool errors. MCP house codes: -32010 license, -32011 app stalled, -32012 legal, -32013 role
  missing (REST 403), -32014 not available (REST 501), -32015 throttled (REST 429). For -32011 REST answers with
  503 and `Retry-After: 5`; `data.reason` (MCP) or `code` (REST) distinguishes:
  - `app_not_responding`: the main thread did not answer for 5 s (response deadline, W20 in
    docs/engine-concurrency.md). Alongside every call a pulse asks the MainActor every 0.5 s; if the answer
    does not come, the call ends instead of hanging with the app. MCP `data`: `reason`, `status` 503, `tool`, `waited_ms`,
    `call_ms`, `since` (ISO time since which the pulse has been waiting). A long-running tool with a free main thread
    (waiting, recordings) is not affected. `scripts/device-test-control.py` and `cadence-check.py` report it as
    "app stalled" with a timestamp.
  - `app_stalled`: the tool did not finish within its deadline (10 s, some longer), while the main thread did answer.

## Taking an invitation from an iPhone

"Set Up with iPhone" on the Apple TV shows `cinevia://receive#v=1&a=<ip:port,…>&k=<certificate, hex>&t=<secret>` as a QR code
(`InvitationReceiver`, `HandOverLink`). While it is on the screen, at most two minutes, `POST /api/v2/handover` takes
`{"secret", "url"}` once, without a token and only over TLS; `url` must be an invitation (400), the secret must be the one shown
(403 `handover_expired`). The answer is 204, and the device asks on its own screen whether to connect. The iPhone accepts only
private IP addresses in the code and pins the certificate. While an invitation or this code is on the screen, `screenshot` and
`get_view_image` return 409 `invitation_shown`.

## Remote control from another Cinevia app

An iPhone or iPad with Cinevia controls another Cinevia app (`RemoteHandset`, `RemoteCard` in the app; `RemoteClient`,
`RemoteBrowser` in CineviaControl) through this interface.

- **Role `remote`**, outside the order `read < control < manage`: allowed are only the tools in `RemoteScope` (playback,
  tracks, chapters, next episode, sleep timer, own token), never `address` or `playlist`. `open_link` only for an invitation
  (`cinevia://connect#…`): the device then asks on its own screen whether to connect. It only comes from pairing with
  `POST /api/v2/pairing?scope=remote` and cannot be assigned. `get_state` is allowed every 250 ms (reserve 4).
- **Remote only** is how the app listens as delivered, while "Control via API and MCP" is off: LAN with TLS on a free port,
  no loopback, no `/mcp`, no description; access grants with another role get 403. Pairing always grants `remote`. The
  setting "Allow remote control from iPhone and iPad" is on for tvOS and iOS (there only once a server is paired, because
  of the question for the local network) and off for macOS. Off also applies while the full API is on: no `remote=1`,
  pairing with `scope=remote` and existing remotes get 403 `remote_off`.
- **Bonjour**: the TXT record carries `remote=1` and `platform` (`tvos`, `ios`, `macos`).
- `DELETE /api/v2/pairing/{id}` withdraws the own request, so that the code does not stay on the screen.
- The client pins the fingerprint of the pairing and renews its token after 60 of 180 days.
- Trying it out: `control-tool remote-target` and `control-tool remote find|pair|measure`;
  `scripts/remote-control-check.sh` runs the whole way by touch with two simulators.

## MCP resources and prompts

Resources (`resources/list`, `resources/templates/list`, `resources/read`) return the same data as
the read tools, as JSON text. Role, audit and rate limit apply as with `tools/call`.

| URI | same as |
|---|---|
| `control://state` | `get_state` |
| `control://view` | `get_view` |
| `control://catalog/search?text=…&limit=…` (template `{?text,limit}`) | `search` |

Subscriptions (`resources/subscribe`) are accepted by the MCP core, but the app does not report changes yet.
The MCP core (CineviaMCP in the server repo) cannot do prompts yet; the two below are planned.
Until then the flows are in the server's instructions (`initialize`) and here:

- **Find and start a title** (`start_title`, argument `text`): `search` with the text, ask back if there are
  several results, then `start_playback` with `title_id` or `address`, then `get_state`
  until `playing`.
- **Audio track by language** (`audio_track_by_language`, argument `language`, e.g. `de`): `list_tracks`, name the
  matching audio track (codec, channels), `select_audio_track` with `language`, check the result with
  `get_state`.

## Examples

Debug build with launch arguments. Control is then on only in memory, the token has the role
`manage`, and nothing is stored in the keychain:

    # Mac
    open -n Cinevia.app --args -control-port 47811 -control-token testtoken [-control-lan]
    # Simulator (shares the Mac's network, 127.0.0.1 works)
    xcrun simctl launch <device> software.juergenkoller.cinevia -control-port 47821 -control-token tvtoken -control-lan

curl:

    T="Authorization: Bearer testtoken"; U=http://127.0.0.1:47811/api/v2; J="Content-Type: application/json"
    curl -H "$T" $U/state
    curl -H "$T" -H "$J" -d '{"address":"http://host:8642/film.mkv","position":600,"audio_track":3}' $U/playback
    curl -H "$T" -H "$J" -d '{"command":"chapter","chapter":3}' $U/commands
    curl -H "$T" -H "$J" -d '{"command":"subtitle","track":5}' $U/commands
    curl -H "$T" -H "$J" -d '{"language":"fre"}' $U/audio-track          # DTS tracks too (core)
    curl -H "$T" -H "$J" -d '{"language":"de"}' $U/subtitles            # or {"track":5}, {"off":true}
    curl -H "$T" -H "$J" -d '{"mode":"low_latency"}' $U/smoothing
    curl -H "$T" -H "$J" -d '{"rate":1.5}' $U/speed
    curl -H "$T" $U/view
    curl -H "$T" -H "$J" -d '{"reveal":["tracks"],"activate":"track:3"}' $U/view
    curl -H "$T" -o image.png "$U/screenshot?max_width=960"

Claude Code, local:

    claude mcp add --transport http cinevia-app http://127.0.0.1:47811/mcp --header "Authorization: Bearer <token>"

Claude Code on the LAN: the certificate is self-signed, Node needs it as an extra CA. The PEM is available
in the settings under "Share certificate (PEM)", or via openssl:

    echo | openssl s_client -connect <ip>:47812 2>/dev/null | openssl x509 > device.pem   # compare the fingerprint afterwards!
    claude mcp add --transport http living-room https://<ip>:47812/mcp --header "Authorization: Bearer <token>"
    NODE_EXTRA_CA_CERTS=device.pem claude

Pair a new device (without a token):

    curl -k -H "$J" -d '{"device_name":"Laptop","device_kind":"computer","platform":"macos"}' https://<ip>:47812/api/v2/pairing
    # → {"id":"pair-…","fingerprint":"…"}; the PIN is now shown on the app's screen
    curl -k -H "$J" -d '{"code":"123456"}' https://<ip>:47812/api/v2/pairing/pair-…/confirm
    # → {"token":"st1_…", …}; only once

Without the app, only the package with the mock: `cd CineviaControl && swift run control-tool service --port 47890 --token t`.

## Tools and UI

Completeness: `scripts/control-completeness.py` calls every tool and every view below once via REST and
once via MCP, against the demo server (`scripts/demo-server.sh`); result in `docs/control-test.md`.

84 tools (limit 100, names at most 63 characters), list in `docs/control-tools.md`.
Read tools have an `outputSchema` and `readOnlyHint`. `control_playback` accepts the protocol's
`ControlCommand` unchanged, the same type as for `/devices/{id}/commands` at the
server. Speed has its own tool because `ControlCommand` has no rate (see
offen.md).

Tracks and picture:

| Tool | Tier / role | What |
|---|---|---|
| `select_audio_track` | interaction / control | `track` (number) or `language` (de, deu, ger, fre, …). By language: only playable tracks, the default track first. DTS plays the core (software decoder); TrueHD without an AC-3 core is not playable |
| `select_subtitles` | interaction / control | `track`, `language` or `off`. SRT, PGS and VobSub (image subtitles over the picture), also image subtitles from the server (track numbers from 10000, or those of the replaced track, see "Image subtitles from the server") and subtitle files next to the movie (track from 10001, `source` `file`, see "Subtitle files from the server") |
| `get_smoothing` | read / read | mode, whether it is currently in effect (`active`), problem, the modes possible on the device |
| `set_smoothing` | interaction / control | `off`, `low_latency`, `high_quality` (the engine's motion smoothing). The answer comes once the mode is in effect. Also stored as a setting |

Errors: unknown number 400 `invalid_request`; track not playable or mode not possible on the device
422 `not_supported`; no track in that language 404 `not_found` (with the available
languages). The simulator has no smoothing (`available: ["off"]`), tvOS has no
`high_quality`. `start_playback` additionally accepts `audio_language`.

`export_diagnostics` (`POST /diagnostics/export`, tier interaction): one file for device runs with `stutter`,
`cadence`, `listening_test`, `feedback_attachment` at the top, plus `app`, `device`, `playback` and `diagnose`. With `path` (macOS only:
`downloads`, a folder or a file; sandbox) the app writes it and answers with `path`; without, it is in `content`;
always `file_name` and `bytes`. iOS/tvOS with `path`: 422 `not_supported`; not writable: 409 `not_possible`.
On the Mac also Help ▸ "Export Diagnostics …".

Switching smoothing during playback restarts at the current position (`restartReasons` in `diagnose`:
"Smoothing highQuality <position> s"); "Match frame rate" adjusts the display to the new output rate (on the Mac in full screen
a different display mode, `cadence.display_follows_output`). At cuts the converter computes no intermediate frames but
shows the old frame up to the cut; the numbers are in `diagnose` under `smoothing_numbers` (`cuts_detected`,
`brightness_jumps`, `overrun`, `interpolated`, `repeated`, `last_cut_s`), details in
docs/spike-7-smoothing.md "Cuts". If the device cannot keep up, the safety net switches smoothing off for the
file (`get_smoothing` `problem`); it judges only after a 3 s warm-up (start, seeking, resuming, display mode) and
then over a 6 s window. Too late means: discarded by the renderer (`renderer_discarded`, the same source as in the
HUD); `SMOOTHING_NETWORK=report` only reports. The measurement at enqueue time is listed next to it as pipeline latency (`pipeline_*`).
If the converter falls behind the clock, it computes no intermediate frames for individual pairs (`skipped_pairs`,
latency limit); `smoothing_numbers.history` shows processor time, latency, lead, queues and memory every 10 s.
Test-mode launch arguments (`-control-port`, `-control-token`, `-server`, `-server-token`) work in the Debug build
and in the Release-Test configuration (optimized, scheme `Cinevia-macOS-Release-Test`). State and reason under `smoothing_numbers.safety_net`; the converter's last numbers
remain with `converter_active: false` (docs/spike-7-smoothing.md "Compute time and safety net").

`toggle_smoothing` (test mode only: Debug and Release-Test; in Release 409 `test_mode_only`) switches the
intermediate frames off and on again for visual comparison, without a restart and without changing the display rate: in the "off"
state the same converter outputs the source frames at their time (`smoothing_numbers.comparison`: `off`, `images`, `switches`; not counted as
idle). Answer: `off`, `mode`, `working_size`, `processor_ms`, `processor_ms_mean`, `output_fps`,
`source_fps`, `idle`, `problem`, `switch_count` and `overlay` (the text the app shows for 3 s). Without
playback 409 `nothing_playing`, without smoothing running 409 `not_possible`. The same toggle on the device: Mac key G
(menu Playback "Compare Smoothing (A/B)"), iPad triple tap in the middle of the picture, Apple TV hold Play/Pause for 2 s. Every
toggle writes a log line `SMOOTHING_COMPARISON`. Changing the file resets the comparison (on).

The UI can be driven. `get_view` returns:
- the screen: `selection`, `server`, `library`, `series`, `title`, `playback`, `settings`, `setup` (card of a setup notice, lies on top of everything);
- the heading (`title`) and the way there (`path`, for example `selection, library, title:tit-7`). On the detail page
  of an episode with an episode title and in its playback, `title` is the episode title ("Ebbe") and the element
  `header_subtitle_line` (kind `text`) says "Series · S01E02", like the bar below; on tvOS `title` holds both in
  one line ("Hafenamt Lindholm · S01E02 · Ebbe"). In playback without a title from the server, the file's title;
- the revealed parts: `controls`, `tracks`, `chapter`, `pairing`;
- `selection` (the highlighted element) and `focus`. On tvOS this is the real focus of the focus engine, otherwise the element last activated or set;
- in the library `search`, `more` (further pages) and `hint` (loading, "50 of 263", server errors; posters: loaded, from disk, confirmed, without image, errors, evicted, renewed, KiB used, decode width);
- the elements with stable IDs and `details` (year, runtime, technical data, playability):

**Search in the library** (server from session 30, tolerant: umlauts, articles, one typo; original title, series and
episode title, cast, director, plot). The app shows the results in the server's order (relevance) and does not
re-sort; episodes of a series are collected in the series tile where the best episode stood. What the server matched on
(`match_reason`) is shown discreetly under the tile's name: "Original title: …", "Cast", "Director", "Episode: S01E02 …"
(series tile), "Similar spelling" (typo), "Plot" (also for unknown reasons); matches in the title itself have no
hint. Identifier `match_reason:<reason>:<tile>`, in `get_view` at the front of `details`, in `search` the fields
`match_reason`, `original_title`, `series`, `hint`. While typing: 250 ms delay, a new input cancels the
running request (no connection error), at most one request in flight; numbers under `diagnose` → `search`
(`requests`, `canceled`, `in_flight`, `at_most_in_flight`, `last_ms`, `last_text`, `last_hits`). Empty result list:
a hint on what is searched (`search_empty`). Older servers without `match_reason`: the same view without hints.

| Screen | Elements |
|---|---|
| selection | `library`, `address`, `play`, `file:<i>`, `recent:<i>`, `settings` |
| server | `back`, `registered`, `pairing_requests` or `code`, `found:<i>` |
| library (Engine 51) | in addition to the elements below: `range` (selection `start`/`movies`/`series`/`library`/`search`, activate cycles) and `range:<name>` (button, ✓ selected; tabs on tvOS, pills on the iPhone, sidebar on iPad/Mac); in the Home area without search `header_title` (details `logo` or `text`), `start_play` and `start_details` (details: title ID of the header), per entry of the "Recently Added" row `new:<title_id>` or `new:series:<key>`; `continue_watching:` and `watchlist:` only in the Home area now; in the other areas the format chips `format:all`, `format:4k`, `format:bd`, `format:dvd` (only formats the app knows for every movie in the list; ✓ selected) |
| library | `back`, `catalog` (measurement: source full/disk, titles, pages, load/group/disk in ms), `search`, `poster_fitted` (only when visible tiles show an image that is not a poster: per tile "<title_id> candidate fitted 235×91 in 251×376 pt", image in frame), `continue_watching:<title_id>` (for series the next episode), `filter` (all/movies/series, activate cycles), for servers with GET /genres the filter bar `sort` (activate cycles), `years` (decades) and `genre:all`, `genre:<Q-ID>` (details "n titles", ✓ selected; activate toggles), `series:<key>` (the server's series ID: `ser-<tmdb>`, `ser-<Wikidata>` or `ser-n-<name>`, the app's own grouping forms the same; episodes only after opening, the series' `hint`: "Loading episodes") and `title:<title_id>` per list entry |
| series | `back`, `next:<title_id>` (Continue with SxxEyy), `episode:<title_id>` per episode (text SxxEyy, progress, followed by the episode description); episodes hidden by the age rating are missing |
| title (Engine 51) | additionally: `version:<file>` (selection per version, ✓ selected, details technical data and file; activate selects), `badge` (badges of the selected version), `column:audio`, `column:subtitle`, `column:matching` (details: text of the column, for example "Confirmed · Disc title … · Runtime 1:38:00 matches"), `chapter_show` (button, details open/closed; expands the chapters of the selected version), `tmdb_hint` (only with images or data from TMDB). Technical data, chapters, tracks and storage locations below refer to the selected version |
| title | `back`, `meta:<field>` (the server's metadata, text: name, details: value; fields `episode`, `original_title`, `appeared`, `runtime`, `genres`, `fsk`, `director`, `cast`, `language`, `rating`, `episode_description`, `content`, `description`), when locked by the age rating only `locked` (reason) and `rating_unlock`; otherwise `poster` (state in the store, plus the server's `origin <value>` or, if the image is not a poster, "candidate fitted 224×87 in 240×360 pt"), `image_credits` (text as on the page, details the fields of `poster_attribution`), `image_credits_matching` (for the candidate's image, details the image's page), per version `next:<file_id>` (with progress), `play:<file_id>`, `technical:<file_id>:<field>` (text: name, details: value; fields `container`, `angle`, `video`, `resolution`, `aspect_ratio`, `frame_rate` with interlacing and film frame rate for pulldown, `hdr`, `bitrate` with peak, `audio`), `track:<file_id>:<kind>-<nr>` (kind `video`, `audio`, `subtitles`; text: language, codec, channels; playable or not, hint), `chapter_start:<file_id>:<n>`, `location:<file_id>:<location_id>` (source: path; playing / server picks this one / fallback location / unreachable), `location_change:<file_id>` (after a switch); `matching_hint` (at the top, only for an open title or non-matching evidence: "Check matching: …", once the check list is there with " · Best candidate: Title (Year) · Reason" (the best candidate's first counter-reason, otherwise its first reason); activate scrolls to the matching and sets `selection` to the first candidate or `matching_change`), `matching` (status with TMDB/Wikidata ID, details: reason), `matching_origin` (text: reconciliation, file name, by hand …; details: the server's value), `evidence:<n>` (field, matches or not), `candidate:<n>` (from GET /review?title=, best first, text: Title (Year); details separated by ` · `: `TMDB <id>`/`Wikidata <id>`, points in %, `jahr <y>` or `jahr -`, `originaltitel …`, `source tmdb|wikidata|-`, `frame <state> <path>` (state in the store: `present (W×H px)`, `loading`, `none`, `not requested`) or `frame none` (the server names none: placeholder), `gruende <codes>` (messages `candidate_*`, comma), `grund_text …` (in the app's language, separated by ` | `), `vorgelesen …` (text for VoiceOver); since Engine 34, server 1172964; disabled without the right `maintain` or if already selected), `candidates_none` (no candidate: points to "Change …"), `same:<a+b>` (same movies from `duplicates`: title with year, reason), `same_merge:<a+b>` and `same_separate:<a+b>` (only with the right `maintain`; the first title remains), `matching_confirm` (only once the rights are known), `matching_change` (opens the form, only with the right `maintain`), `matching_undo` (after an own change; details: what is undone), `matching_working` (during the request), `matching_reconcile` (after "Change": the server looks for candidates at the next scan); with the form open `matching_field_title`, `matching_field_year`, `matching_field_kind` (movie/episode), `matching_field_series`, `matching_field_season`, `matching_field_episode`, `matching_error`, `matching_send`, `matching_cancel`, `permissions` (maintain/no maintain/being checked; details: source server or fallback), `last_check` |
| playback | `back`, `tracks`, `play_pause`, `seek-60`, `seek-<step>`, `seek+<step>`, `seek+60`, `chapter_menu` (with chapters), `speed`, `sleep_timer` (remaining time, `details` the kind), `offset` (when set), `frame_in_frame` (iOS/macOS, when supported; `details` active/possible/not possible), on tvOS, as long as "Match Content" is off, `display_adjustment` (badge) and `why_60hz` (opens the card); with tracks: `track:<nr>`, `offset:audio+10`, `offset:audio-100`, `offset:subtitle±…`, `offset:zero`, `subtitle:size-`/`size+`/`position`/`background`/`standard`, `speed:<rate>`, `sleep_timer:<minutes>`/`sleep_timer:chapter_end`/`sleep_timer:title_end`/`sleep_timer:off`; with the chapter bar (`reveal: chapter`): `chapter:<n>` |
| settings | `close`, `app.autoplay`, `app.age_rating` (limit, read only), `age_rating_change` (disabled: PIN via `set_age_rating`), tvOS `setup:<id>` (state), while open `setup_show:<id>` and `setup_off:<id>` (Don't ask again) (page of the app: identifiers `rating_pin`, `rating_continue`, `rating_level`, `rating_without_fsk`, `rating_new_pin`, `rating_save`, `rating_message`; the page itself: identifiers `app.audio_language`, `app.subtitle_language`, `app.home`, `app.diagnose`, `app.audio_pcm` (with diagnostics), `server_switch`, `feedback` on macOS and iOS) |
| jobs | `job:<id>` (kind, title, status, progress with queue position and remaining time, message), `job_detail:<id>:<n>` (findings of the self-check for `result_inconsistent`), `job_cancel:<id>` for own waiting or running jobs, `job_retry:<id>` for `error` or `canceled` (right `maintain`) |
| not_playable | `not_playable:<title_id>` (title, details: reason), `not_playable_more` (next page), `not_playable_empty`; activate opens the detail page |
| damaged | `damaged:<title_id>` (title, details: year), `damaged_more` (next page), `damaged_empty`, `damaged_progress` (how many files the server has checked); activate opens the detail page |
| performance | `performance_start`, during the check `performance_state` (step, details: Mbit/s) and `performance_cancel`; afterwards `performance_result` (the bottleneck or that everything is fast enough; details: code, measured value, advice), `performance_finding:<code>`, `performance_playable:<dvd\|bluray\|uhd>`; `performance_report:<id>` (history: checks and played films with stalls and causes), `performance_unsupported` (server too old). Deleting the history asks on the screen; `performance_report:<id>` shows an earlier check; `performance_export` opens the export with `performance_scope:<shown, checks, playbacks, all>`, `performance_anonymous` and, on Apple TV, `performance_export_link` (address of the files in the home network, valid while the page is open) |
| setup | `hint:<id>` (heading, details: why), `hint_measured` (when only one switch was missing during a playback), `hint_step:1` to `:4`, `hint_frame` (image of the settings page), `hint_settings` (opens the device settings), `hint_later`; after returning with success briefly `hint_done` |

`navigate` executes in this order:
1. `screen` (`selection`, `server`, `library`, `playback`, `settings`, `jobs`, `not_playable`, `damaged`, `performance`; `back` goes back one step like the Menu button);
2. `title_id` (open the title; waits until the versions are loaded);
3. `address`;
4. `search` (library; waits for the server's answer);
5. `reveal`/`hide`;
6. `load_more` (next page);
7. `select` (highlight; on tvOS also focus);
8. `focus`;
9. `activate` (like a click: `title:<id>`, `episode:<id>`, `next:<id>` and `continue_watching:<id>` open the title, `series:<key>` the series, `play:<file>` plays from the server, `chapter_start:<file>:<n>` from that chapter, `matching_confirm` sends PUT /titles/{id}/identity, `candidate:<n>` takes the candidate as a suggestion, `matching_undo` undoes the last own change (only the changed fields), `matching_change`/`matching_cancel`/`matching_send` operate the form (all in one call: tool `change_matching`, PUT /matching with `title_id`, `title`, `year`, `kind` movie/episode, `series`, `season`, `episode`; 400 with the form's text for an empty title or a year outside 1870 to 2100), `matching_hint` jumps to the matching, `same_merge:<a+b>` or `same_separate:<a+b>` sends POST /review/duplicates (only with the right `maintain`, otherwise 403; after merging the page shows the title that remains), `library` leads to the list or to the server).

If a focus request does not arrive on tvOS, the answer's `hint` says so (see offen.md). The library
keeps its state in `AppUI` (path, `TitleList`, `TitleState`). The UI and the control API see
the same state: what Claude searches for also appears in the search field.

`screenshot`: macOS (window), iOS and tvOS (window of the scene, `drawHierarchy`). On tvOS the system does not
draw the dark background; the app puts black underneath (otherwise white text on a transparent
background would be invisible). Since 09.11.2026, for `scripts/device-test-control.py`.

`get_view_image` (`GET /api/v2/view/image`) is the same image with a selectable size: `max_width`, `max_height`
(aspect ratio is kept, never larger than the window) and `pixel` (full screen resolution instead of points;
`scale` gives the pixels per point in the result). In addition there is the deep link of the view shown: via MCP as `link` and
`screen`, via REST in the headers `X-View-Link` and `X-Screen` next to the PNG. Via MCP the PNG comes as
image content (`{"type": "image", "mimeType": "image/png", "data": …}`, MCP core `ToolImage`, server repo
`protocol/mcp.md` 6.3), so clients like Claude Code see it directly; `png_base64`, `link` and `screen` remain
in `structuredContent`. The same applies to `screenshot`.

**Since Build 12** (brief Engine 47, all additive; without the new fields every answer stays as before):

- `format` (`png` default, `jpeg`) and `quality` (0.1 to 1, default 0.6) for `get_view_image` and `screenshot`.
  REST answers with `Content-Type: image/jpeg`; via MCP `mime` gives the format (the field is still called `png_base64`).
  Unknown format or quality out of range: 400.
- The computation (converting the video frame, compositing, scaling down, encoding) no longer runs on the main thread; only
  drawing the UI stays there. The answer reports both: `duration_ms` and `main_thread_ms`, via REST as
  `X-Image-Ms` and `X-Image-Main-Thread-Ms`; the `hint` (whether the video frame was inserted) as `X-Image-Hint`.
- `parts` (REST `X-Image-Parts`, since brief Engine 50) breaks both down, for example `draw 53.8, video_buffer 0.8,
  rest 0.1; convert 87.0, downscale16 41.3, scale 19.4, encode 1.5; source 3840x2160 16 bit
  kCGColorSpaceExtendedSRGB`: before the first semicolon the main thread (`drawHierarchy`, grabbing the pixel buffer),
  then the computation alongside (converting the video frame, scaling down the 16-bit image in its own format, compositing/to 8 bits,
  encoding), finally the format of the drawn image.
- **Image rate per role**: single images work with `read` as before. More than ten images within ten seconds (sliding,
  per access grant) via REST require the role `control`; otherwise 429 `too_many_images` with `Retry-After` and `retry_after_s`.
  Whoever watches continuously should be allowed to control. MCP is not affected (the general throttle applies there).
- `get_view` says where things are: `window_width`/`window_height` (points of the window that `get_view_image`
  shows; `width`/`height` remain the area of the view, on tvOS without the safe area), `focus_frame` (`x`, `y`,
  `width`, `height`, origin top left) and per element `frame`, if it currently lies within the window. Every element with an
  identifier reports its frame (an invisible marker behind the element, queried only when reading). tvOS: in views
  without their own focus tracking (settings, cards) the `focus` comes from the focus engine; there it can
  also name an identifier that is not in `elements` (further rows of the settings).
- `move_focus` (`POST /api/v2/view/focus`, `{"direction": "left|right|up|down"}`, role `control`): the
  replacement for the remote's arrow keys. The app chooses the neighbor via the frames (like a focus engine: in that
  direction, crosswise overlapping ones first) and requests the focus; if nothing lies in that direction within the window, the next
  element in order (the list scrolls there). Answer: `direction`, `before`, `focus`, `moved`, `method`
  (`focus_request`, `frames`, `order`), `focus_frame`, `hint`. tvOS decides on its own: if it does not accept the request,
  `moved` is false and the `hint` says so. Experiment 24.11.2026: tvOS does not accept `UIFocusSystem.requestFocusUpdate(to:)`
  on a single element; the switch goes through the element's FocusState. Known limit:
  elements outside the window that the list has not created yet, and the buttons in the title bar ("Done").
  These are not real key presses; those only exist from outside (cockpit with `--pyatv`).
- `press_key` on tvOS: `space`, `left`, `right`, `i` (in playback) and `escape` (card, list,
  end playback, otherwise one step back); `up`, `down`, `f`, `s`, `a` 409 `not_supported`.

    curl -H "$T" -D - -o view.png "$U/view/image?max_width=800&max_height=600"     # X-View-Link: {{Schema}}://title/tit-7

## Filter, age rating and setup notices

| Tool | Tier / role | What |
|---|---|---|
| `set_library_filter` | interaction / control | like the filter bar: `kind` (`all`, `movies`, `series`), `genre` (Q-ID or name, "" = all), `year_from`/`year_to` (0 = none), `sort` (`name`, `year`, `added`, `runtime`, with `-` descending; "" = catalog), `search`. Invalid values 400 `invalid_request` (year not four digits or 0, `year_from` after `year_to`, unknown sort) |
| `get_age_rating` | read | `level` (null = off), `show_without_fsk`, `pin_set`, `metadata`, `with_fsk`, `free`, `hidden`, `unlocked`, `pin_locked_s` |
| `set_age_rating` | interaction / manage | with `pin`: `level`, `off`, `show_unrated`, `new_pin`; with `title_id` unlock the locked title for this start. 403 `wrong_pin`, 429 `pin_locked`, 400 `pin_required` |
| `get_display_matching` | read | `hints[]` (`id`, `state` done/open/unknown, `missing` frame_rate/dynamic_range, `never_ask`, `later`), `adjust_allowed` (tvOS `isDisplayCriteriaMatchingEnabled`, otherwise null), `hdr_possible`, `hdr_active`, `card`, `done` |
| `handle_setup_notice` | interaction | `id` (`content_adjust`, `hdr_output`), `action`: `show` (409 `notice_done` if not open), `later`, `check`, `never_ask`, `ask_again`. Unknown id 404 `unknown_notice` |

No app can set the device setting itself ("Match Content"); the tool only operates the card.
In test mode (`-control-port`/`-token`) the card does not appear on its own, otherwise it would cover any
automated operation; `-setup-hints an` forces it (`-setup-hints off` suppresses it; SetupTests). Playbacks started via the control API
never wait for the card. Flow and reasons: offen.md, Entschieden, engine session 6.

Genre families (server main 72589c5): the filter bar shows families (`genre:crime`, `genre:science-fiction`, …) with
names in the app's language; `genre:other` comes last, has `kind: disclosure` and `details` "collapsed, n titles"
or "expanded, …". `activate genre:other` expands the individual genres (`genre:<Q-ID>`) but does not filter.
`set_library_filter` `genre` accepts a family ID, a Q-ID or a name (family or genre).

## Watchlist, backdrop, fluidity

| Tool | Tier / role | What |
|---|---|---|
| `get_watchlist` | read | `available` (the server has the watchlist), `snapshot` (`present`, `not_present`, `unknown`), `items[]` (`title_id`, `title`, `year`; newest first, without those hidden by the age rating), `hidden`, `message` |
| `set_watchlist` | interaction / control | `title_id`, `watchlisted` (true/false), idempotent. Server without a watchlist 409 `no_watchlist`; unknown title 404 from the server |

Elements in `get_view`:

- Library: row `watchlist:<title_id>` (kind `entry`) after Continue Watching; `activate` opens the title.
- Detail page and playback: `remember` (kind `toggle`, `details` "watchlisted"/"not watchlisted"); `activate remember`
  toggles. Only if the server has a watchlist (otherwise heart and row are missing).
- Detail page: `background` (kind `image`, `details` "present (W×H px)", "none" for 404, "loading"); on tvOS also at the end of
  playback.
- `get_top_shelf`: second row `watchlist` (identifiers `watchlist:<title_id>`).

`diagnose` has, under `ui`, the stutters while scrolling the library: `total` (since the start) and
`last` (last scroll) with `seconds`, `ticks`, `missed`, `missed_per_second`, `longest_stutter_ms`,
`stutter`, `stutter_time_ms_per_s`; plus `scrolls`, `scrolling`, `clock_hz`, `stutter_list`. The HUD shows the same numbers as the line
UI after the first scroll. The sample server supports the watchlist since c6e8e76 (demo server).
`scripts/watchlist-mock.py` in front of the demo server provides backdrops for tit-2002 and tit-2005 (the
demo catalog has none) and with `--without-watchlist` plays a server without a watchlist.

## Unavailable titles

If a title's file is missing (image moved or deleted, source offline, currently being copied), the server reports
it with `available: false` and `available_reason` (`disc_image_missing`, `being_copied`, `source_unreachable`). The
app shows the reason briefly on the tile ("Image missing", "Being copied", "Source gone"), in rows and episodes, and on the
detail page in full (element `not_available`, `details` the code). Playing then does not even request the stream:
`start_playback` answers 409 `title_unavailable` with the reason as the display text. The same happens when
negotiation rejects every version with `source_offline` or the stream reports `404 file_missing` (the engine does not retry
a 404). Before that the detail page reloads the title; if it is back, it plays. Identifier, progress and
watchlist are kept in every case.

Settings ▸ "Not playable (n)" (`not_playable_open`, screen `not_playable`) lists them
(`GET /titles?available=false`, 100 per page), counted by reason.

| Tool | Tier / role | What |
|---|---|---|
| `list_unavailable` | read | app REST `GET /unavailable`: `snapshot` (`unknown`, `present`, `error`), `count` (from `total`), `filter` (false: the server does not know `?available=`, then only those of the first page), `per_reason` (code: count), `items[]` (`title_id`, `title`, `year`, `reason`, `text` as on screen), `further`, `hidden` (above the age rating), `message` |

Damaged files (`File.integrity`, `TitleSummary.damaged`, server from 2.1.0): the detail page names the places that could not be read
(element `file_damaged`), tiles and episodes say "Damaged"; Settings ▸ "Read again (n)" (`damaged_open`, screen `damaged`) lists
them (`GET /titles?damaged=true`). Playing stays possible.

Probe: `scripts/availability-check.py` against the transcode mock (`/mock/gone`, `/mock/back`).

## Transcoding DVDs, jobs

Without an MPEG-2 decoder (Apple TV, iPhone, iPad) the app picks the "transcoded" version for DVDs (H.264, `role
conversion`, `origin converter`, `derived_from` the DVD) before the original; the Mac keeps the original if it
can do MPEG-2. A sample (`only_seconds`, under 90 % of the duration) does not count. If there is no transcode yet and
the server suggests `convert_video`, the detail page shows the card "This DVD needs to be transcoded once for this
device"; `start_playback` then answers 409 `transcode_required` (display text like the card) and opens
the detail page.

| Tool | Tier / role | What |
|---|---|---|
| `list_jobs` | read | `snapshot` (`present`, `not_supported`, `no_access`, `error`, `unknown`), `items[]` (`job_id`, `kind`, `kind_text`, `status`, `snapshot` as text, `own`, `title_id`, `title`, `file_id`, `progress`, `space` (queue position), `remaining_time`, `message`, `message_code`, `result_file_id`, `probe`, `retryable`, `details[]` as text, for example "Duration 1:35:38 instead of 1:35:40"); with `title_id` additionally `convert`: `required`, `file_id`, `job`, `playing_next`, `may_create` or `transcoded`, `can_mpeg2` |
| `create_job` | interaction / control | only `convert_video`: `title_id`, optionally `file_id` (otherwise the title's DVD), never `only_seconds`; needs the right `maintain` at the server (otherwise 403 `no_access`); remembers the job as its own, the version plays by itself once finished |
| `cancel_job` | interaction / control | `job_id`; only own jobs (otherwise 403 `not_own`), waiting or running (otherwise 409 `already_finished`) |
| `retry_job` | interaction / control | `job_id` of a job with `error` or `canceled` (others' too): `POST /jobs/{id}/retry` at the server (right `maintain`, otherwise 403). 201 creates a new waiting job with the same parameters, 200 names the one already open; otherwise 409 `job_not_retryable`. The new one counts as own; the old one stays in the list |
| `create_jobs` | interaction / control | batch `convert_video` (server `POST /jobs/batch`, right `maintain`): exactly one of `title_ids` (at most 500) and `series_id` (with `season` only that season); returns `new`, `text` ("3 jobs created, 1 was already running"), `items` like `list_jobs` and `rejected` (`title_id`, `reason`, `reason_code`, for example `already_converted`, `convert_video_only_dvd`). Newly created ones count as own. Errors 400 `season_without_series`, `batch_titles_or_series`, 404 `series_unknown` |
| `list_pending_transcodes` | read | DVDs that still need to be transcoded for this device (`GET /titles?conversion=possible`): `count` (from `total`) and `titles` (first page, 100: `title_id`, `title`, `year`, for episodes `series_id`, `season`, `episode`); on the Mac (MPEG-2) `count` 0 |
| `enqueue_dvds` | interaction / control | all DVDs for this device (server `POST /jobs/enqueue`, app REST `POST /jobs/enqueue`, limit 500): `dry_run` (default `true`) only returns the server's preview, `dry_run: false` creates (right `maintain`, new ones count as own). Answer as from the server: `new`, `movies`, `episodes`, `hours`, `duration`, `possible`, `remaining`, `title[]`, `rejected[]`, `skipped[]` (`title`, `reason_code` such as `already_converted`, `skipped_job_open`, `skipped_disc_image_missing`, `skipped_same_file`, with `episodes`), `message`/`message_code` (`enqueue_dry_run`). 403 without `maintain` |
| `jobs_overview` | read | server `GET /jobs/overview` (app REST: `GET /transcoder/overview`): `count` per status, `video` (counters of the transcodes), `night_window`, `night_window_open`, `next_start`, `waiting_on` (`night_window`, `concurrent`, `daily_limit`), `started_today`, `per_day`, `concurrent`, `movie_seconds`, `speed` and `measured` (measured at the server), `remaining_time`, `eta`, `running_since` (start of the longest-running transcode) and `next_done` (expected end of the next one; both only while one is running, server session 22), `used`, `used_video`, `space_estimated`, `free[]` (`source_id`, `free`), `message`/`message_code`, `lines` as on screen; since server session 33 `converter[]` (`name`, `converter`, `last`, `kinds`, `missing`: transcoders of the last 15 minutes) and `hint` when a transcoder lacks a tool (ffmpeg; identifier `converter_without_tool` in the queue) |
| `get_transcoder_settings` | read | the server's `GET /settings` (app REST: `GET /transcoder/settings`, because `/settings` are the app's own): `conversion_night_window` ("HH:MM-HH:MM" or null), `conversion_order` (`continue_watching`, `created`), `conversion_concurrent`, `conversion_per_day` (null = no limit; the control API no longer accepts the old name `conversions_per_day` since engine session 22, 400). Needs the right `manage` (otherwise 403 `no_access`) |
| `set_transcoder_settings` | interaction / control | the server's `PATCH /settings` (app REST: `PATCH /transcoder/settings`) with the same fields (missing = unchanged, null = delete); right `manage`. Applies at the server to all devices from the next job on |

Elements in `get_view`:

- Detail page: `convert` (the card), `transcode_state` (text; `details` queue position, remaining time, progress, code),
  `transcode_playing_next`, with the right `maintain` the button `transcode_create`, otherwise `transcode_hint` (to the
  administrator) and `transcode_rights`.
- Settings: `jobs` opens the job list (screen `jobs`, also `navigate` `screen: jobs`;
  `back` first closes the list). There per job `job:<id>` and for own waiting or
  running jobs `job_cancel:<id>` (asks for confirmation, button `job_cancel_yes`). Without MPEG-2 the top shows
  `to_transcode` ("DVDs that need to be transcoded for this device (n)") with `to_transcode:<title>` per DVD;
  activate opens its detail page.
- Settings > Jobs, from the top: section "Queue" (`transcoder_overview`, rows
  `transcoder_overview:<n>`: counters, next start, "Transcoding since", "Next done around", remaining time,
  night window, daily limit, space; refreshed every 30 s),
  the DVDs to transcode with the button `dvds_enqueue` ("Transcode all DVDs for this device …", only with
  `maintain`), then "Transcoder" (`transcoder_settings`) with `transcoder_night_window` (switch "Transcode only at
  night", on = 23:00-06:30), `transcoder_window_from`, `transcoder_window_until` (half hours),
  `transcoder_order`, `transcoder_concurrent`, `transcoder_per_day`; every change immediately `PATCH /settings`.
  Without `manage` the same values, read-only, from the overview. Below that the job list. The settings come
  after the DVDs because tvOS only focuses visible rows in lists.
- Sheet "Transcode all DVDs" (after `dvds_enqueue`): preview (`enqueue_line:<n>`: count, film hours,
  estimate of the computing time, night window/daily limit, rest), `enqueue_confirm` ("Transcode n DVD titles"),
  "Not included" per reason `enqueue_skipped:<code>`, `enqueue_single` (show individually), `enqueue_cancel`;
  after creating, `enqueue_result` in the list.
- Series view: per season with episode DVDs (`conversion: possible`) and the right `maintain` the button
  `season_transcode:<n>` ("Transcode season for this device (n DVDs)"; in the UI with a confirmation, button
  `season_transcode_yes`; activating via the control API creates without confirmation), then `season_transcode_state:<n>`
  with the result. Jobs are created with `series_id` and `season` (the server takes all episodes of the season); if it does not know
  the series (404), the loaded episodes are sent as `title_ids`.

**Failed jobs (Engine 11).** The row shows the message in readable form via `message_code` (for example
`result_inconsistent`: "The self-check of the result found 3 issues", below it at most three details from
`message_values.findings`; `space_low`, `dvd_unreadable`). With the right `maintain`, jobs with `error` and `canceled` show
the button "Retry"; it creates the job again through the server (see `retry_job`). Probe:
`POST /mock/failed` at the transcode mock, UI test `testRetryFailed`.

**Thumbnails (server session 22).** If a DVD title has no poster, the server stores, after a `thumbnail` job,
a frame from the movie as the poster fallback; the app fetches it like any poster. Because the tile previously remembered "no image"
(disk 6 h, plus the HTTP cache), it fetches it again as soon as a `thumbnail` job of the
title becomes `done` in the job list or the title list or detail page names a `poster` path for the first time (counter
"renewed" in the library `hint`, element `poster` of the detail page with the state). The app cannot create them;
that stays with the server (`thumbnails: true` when enqueueing). Probe: `scripts/thumbnail-check.py --sim <udid>`
against the mock (`/mock/without-poster`, `/mock/thumbnail`).

**Posters with origin and image credit (server session 60, Engine 39).** The server reports per title `poster_origin`
(`lookup`, `series`, `thumbnail`, `candidate`; open list) and in the detail view `poster_attribution` (source,
page, license, author). For `candidate` and `thumbnail` the image is not a poster: the app shows it whole (fitted,
cut-out images on a light plate) and reports the area shown in `get_view` (`poster`,
`poster_fitted`). Unknown values and answers without the field count as a poster. If a title's origin changes,
the app requests the image again (If-None-Match). The image credit is shown as text on the detail page and, for the
candidate's image, in the matching section; the app does not open the page and never queries Commons itself. Test:
`PosterOriginTests` (tvOS, iOS) against the demo server with `DEMO_POSTER_ORIGIN=1` (port 8788; the sample server
has the fields since 220baa8, the mock before that has been removed). The sample server does not know `thumbnail`.

The app polls instead of waiting for events: every 5 s while a job is waiting or running, otherwise every 30 s.
The Top Shelf stays unchanged. The sample server has no `/jobs` via REST (state `not_supported`);
`scripts/convert-mock.py` in front of the demo server plays DVD, suggestion, queue and transcode
(`--step`, `--night-window`, `--hold`, `--without-maintain`, `--converted`, `--converted-file`), plus episode DVDs
(`--dvd-series`, `--dvd-season`, default Hafenamt Lindholm season 1) with the filter `conversion` and `POST
/jobs/batch`.

`diagnose` additionally reports:

- `version_picker`: the line of the choice ("Negotiated: dat-995 conversion full sdr, original rate, location location-1073").
- `displayedAspect`: display aspect ratio after attaching the PAR to the frame shown, for example "16:9".
- `pixelAspect`: PAR of the format ("64:45"), from Matroska DisplayWidth/DisplayHeight (DisplayUnit 0 to 3), otherwise from
  the VUI, otherwise from the server's `technical.video.display_width`/`display_height` (suffix " (Server)"; only when
  container and VUI say nothing, for example a DVD image). The detail page shows the version's aspect ratio
  ("16:9 · displayed 1024 × 576") in the technical data and after the track.
- `audioBroken` and `audioDuplicate`: discarded audio frames (AC-3 truncated or without sync, duplicate
  timestamp).
- `stallCount`: how often the clock stood still for 5 s while "playing"; the engine then restarts 1 s further on.
- `restarts` and `restartReasons`: restarts with cause, for example "Jump 1800.0 s" or "Audio output flushed automatically
  …".

## Profiles

Profiles belong to the server (`GET /profiles`, the active one from `GET /me`), the choice to the device (`PATCH /me` with
`profile_id`). `list_profiles` (`GET /api/v2/profile`) returns `snapshot` (`present`, `not_supported` for a server without
`/profiles`, `unknown`, `error`), `profile[]` (`profile_id`, `name`, `color`, `symbol`, `fsk`, `pin`, `standard`,
`active`), `active`, `card` (card "Who's watching?" open), `selected` and `switch`. `select_profile`
(`PUT /api/v2/profile`) with `profile_id` (and `pin` if the profile has one; the server checks: 403 `wrong_pin`, after
5 failed attempts 429 `pin_locked`) or with `show_card: true` (show the card). Server without profiles: 409 `no_profiles`.

- **At start** with more than one profile, the card "Who's watching?" (`screen: profile_picker`, elements
  `profile:<id>`, activatable; a profile with a PIN asks for it on the card, via the control API `select_profile` with
  `pin`). Before the setup and restore cards; with test arguments (`-server`, `-title`, `-control-port`) only with `-profile-picker an`, `-profile-picker off` always skips it. Menu or Esc keeps the
  active profile. Settings: `profile_active`, `profile_switch`.
- **After a switch** the app clears the title list, Continue Watching and the watchlist and reloads them. An open
  detail page goes back to the library; a remembered interrupted playback is dropped. The
  on-disk catalog cache is per profile (otherwise another profile's catalog would briefly appear after the
  switch). The Top Shelf is then titled "Continue Watching · <profile>".
- **Age rating:** the server filters and locks according to the profile's rating (`403 age_rating`); the device's rating applies
  in addition, the stricter one wins. Before playing, the app also checks the title itself against the profile's
  limit. `get_age_rating` reports `profile` and `profile_fsk`.
- The device keeps its profile across a restart (the server remembers the choice per device; the app remembers the
  last choice per server for the card's focus).

## Next episode, state restoration, touch surface

| Tool | Tier / role | What |
|---|---|---|
| `get_next_episode` | read | `an` (setting), `title_id` (current episode), `candidate` (`title_id`, `name` "S01E02 · episode title") or `null` with `reason` (`film`, `last_of_season`, `last_of_series`, `hidden`, `unknown`), `card` (`title_id`, `name`, `remaining_s`) or `null`, `canceled`, `wait_time_s` (10) |
| `control_next_episode` | interaction / control | `action` `now` or `cancel`; without a card 409 `no_card`, another action 400 |

Flow: when an episode starts, the app looks up the episode directly after it in the same season. When playback ends, it shows
the card "Next episode in 10 s" (poster, "Play Now" with focus, "Cancel"; on tvOS also the Menu button)
and starts by itself after 10 s. No card after the last episode of a season or of the series, for movies, for
episodes hidden by the age rating, while a sleep timer is running or has just (5 s) fired, and when
`app.next_episode` is off (setting "Play next episode automatically", default on; `set_setting`,
`activate app.next_episode`).

Elements in `get_view` (playback):

- `header_subtitle_line` (kind `text`, "Series · S01E02") for episodes with an episode title; `title` is then the episode title. In the
  UI the header of the control bar carries the identifier `playback_title`.
- `next_episode` (kind `card`, `text` episode name, `details` "starts in n s"), `next_episode_now`,
  `next_episode_cancel` (button; `activate` like the button).
- tvOS: `touch_surface` (kind `text`: "seeking" during playback without the bar, otherwise "off"; iOS/macOS "gestures";
  `details` the last gesture, for example "recent click+", "recent hold+ 1:10", "recent swipe- 0:10"), while holding
  `seek_preview` (`text` target time, `details` "before, 120 s je s").

Touch surface (tvOS): a click or swipe right/left skips +/- the seek step (`app.seek_step`, default 10 s) without
bringing up the control bar; holding (from 0.5 s) seeks with acceleration (30, 60, 120, 240, 480 s per s, doubling every 1.5 s) with a
preview of the target time; releasing jumps. With the chapter bar open, click, swipe and hold jump one chapter
forward or back (back: start of the current chapter if more than 3 s into it); up leaves the bar open.

State restoration: the app writes the path and the current playback to `Caches/Catalog/state.json` (path on
every change, playback every 5 s and when going to the background). After a restart it opens the last
view; if a playback was interrupted (from 5 s, before 95 %, at most 14 days old), it shows the card
"Continue watching at 1:23:45?". `screen` is then `restore` with the elements `restore` (card),
`restore_resume` and `restore_library` (button). `diagnose` has `restore`
(`automatic`, `saved_path`, `saved_playback`, `restored`, `card`). Launch argument
`-restore an|off`; without the argument off when the app starts with test arguments (`-server`, `-title`,
`-control-port`). Check: `scripts/restore-check.py` (quit and restart via simctl).

## Deep links

`{{Schema}}` stands for the app's URL scheme: the product name in lower case (build setting `CINEVIA_URL_SCHEME` =
`$(CINEVIA_PRODUCT_NAME:lower)` in project.yml, via `CFBundleURLTypes` in the Info.plist, in code `Product.urlScheme`).
The product name is a working title; clients read the scheme from `get_settings` (`app.url_scheme`, read only)
or from the `link` of `get_view_image`. A link has the same effect whether
the system brings it (Top Shelf, `xcrun simctl openurl`, other apps) or `open_link` (`POST /api/v2/link`,
answer like `get_view`). Structure in `CineviaControl/Sources/CineviaControl/ViewLink.swift`.

| Link | Where to |
|---|---|
| `{{Schema}}://selection`, `://server`, `://settings`, `://playback` | screen, as with `navigate` `screen` |
| `{{Schema}}://library[?search=<text>]` | library (without `search`: all titles) |
| `{{Schema}}://series/<key>` | series with episodes (`ser-…` as in `get_view`) |
| `{{Schema}}://title/<title_id>` | detail page |
| `{{Schema}}://play/<title_id>[?file=<file_id>][&position=<s>]` | playback from the server; without `position` from the progress of `GET /progress/{title}` (if not watched), Back leads to the detail page |

Foreign schemes and unknown targets result in 400 `invalid_request`. During playback from the server `get_view_image` gives
the `play` link with the current position, so a client gets back to exactly that spot.

**Multiple servers (stage B):** `title`, `series` and `play` carry `&server=<server_id>` (or `?server=`) as soon as
the configured server has an identifier: Top Shelf, `get_view_image` and `get_view` include it. If the
link belongs to another paired server, the app switches first (like `switch_server`). If a playback is
running, it asks first ("Switch to <server>? The link belongs to another server. Playback will end."):
`open_link` then answers with the view `playback` and the elements `link_confirmation` (card, `details`
`<server_id> · <link>`), `link_switch` and `link_cancel` (both with `navigate` `activate`; switching
ends the playback, its progress still goes to the old server, and opens the link). A link to a server that is
not paired here results in 404 `not_found`. Without `server` the configured server applies (older links and
Top Shelf snapshots stay valid); other targets (`library`, `settings` …) never carry a server.
`xcrun simctl openurl` first shows the system prompt "Open in “<App>”?" in the simulator; tests therefore use `open_link`.

`start_playback` accepts `address` (file, URL, Blu-ray folder, .mpls; relative paths are in the
app's Documents folder), `playlist` (queue, continues at the end) or
`title_id`/`file_id` from the paired server. The answer comes only once start position, audio track and
autoplay have taken effect. The Mac app is sandboxed: arbitrary paths fail with
`file_unreadable` (errno 1). HTTP works, as do files that were chosen once via the dialog.

## Playback comfort

Tools for the current playback. Without playback: 409 `nothing_playing`.

| Tool | Route | What |
|---|---|---|
| `get_offset` / `set_offset` | GET/PATCH `/playback/offset` | `audio_ms`, `subtitle_ms`: −5000 to 5000, 10 ms grid (rounded). Positive = later. Remembered per version (`version_key`, `saved`) |
| `get_subtitle_style` / `set_subtitle_style` | GET/PATCH `/subtitles/style` | `size` 0.5–2, `color` (#RRGGBB or name), `background` none/half/full, `position` bottom/top, `image_size` 0.5–1.5 (PGS/VobSub). `"system"` takes the value of the layer below, `persistent` writes the setting |
| `set_speed` | POST | `rate` 0.75 to 2, pitch is kept (the renderer's time stretching) |
| `list_chapters`, `control_playback` `jump` | | chapters with `start`/`end`; `reveal: ["chapter"]` shows the chapter bar |
| `get_sleep_timer` / `set_sleep_timer` | GET/POST `/sleep-timer` | exactly one: `minutes` (1–600; the sound fades during the last 10 s), `until` `chapter_end`/`title_end` (title end starts nothing from the queue), `off` |
| `get_picture_in_picture` / `set_picture_in_picture` | GET/PATCH `/picture-in-picture` | iOS and macOS: `on`, `automatic` (iOS: start when switching to the Home Screen). 409 `not_possible` as long as no video is ready; tvOS and devices without picture in picture 501 `not_supported` |
| `get_top_shelf` | GET `/top-shelf` | tvOS: snapshot of the Top Shelf (entries from Continue Watching, posters as files, links); otherwise 422 |

Offset: the engine shifts the timestamps of the audio packets (no sample-rate conversion) and the
lookup time of the subtitles. A new audio offset jumps to the current position (the buffers are already
filled). After a seek with a positive audio offset, the engine reads from target minus offset so the audio at the target
connects without a gap (frames before it are decoded, not shown; `diagnose` `audioStart`).

It is remembered locally (`app.offset`, per version, at most 500 entries) and, for versions from the server, there as well
(the server's `GET`/`PUT /api/v2/files/{file_id}/offset`, applies to all devices like the progress):
- At start the app reads the server's value before the local one. If the server has none (`changed_at` is missing) but
  the local one does, it uploads the local one.
- Every change goes to the server via `PUT` half a second after the last one (sliders do not flood it).
- A server without the route (404 `path_unknown`, for example before 968fa43) is no longer asked, per address; the offset
  stays local. `get_offset` reports this in `on_server` (true: stored at the server, false: local only).
- Check: completeness run (value at the demo server, another device's value applies at the next start,
  reset at the server too) and `scripts/offset-legacy-check.py` (proxy in front of the demo server that rejects the
  route with 404).

Subtitle style in three layers: system (accessibility, `MACaptionAppearance`) < setting
(`app.subtitle_size`, `_color`, `_background`, `_position`, `_frame_size`) < current playback. The answer
gives, per field, the effective value and its `source`.

Picture in picture: `AVPictureInPictureController` with the engine's `AVSampleBufferDisplayLayer`. The small window shows
only the video (without the subtitle layer); motion smoothing is idle meanwhile (`get_smoothing` reports "idle during
picture in picture"). The button in the window leads back into the app (macOS: window to the front). iOS keeps playing in the background
only with picture in picture (`UIBackgroundModes` audio); otherwise the app pauses after one second. The iOS simulator
cannot do picture in picture (`supported: false`); testing is done against the Mac app with `scripts/pip-check.py`.

Top Shelf (tvOS): after every load of Continue Watching, the app writes a snapshot into the app group container
(`$(CINEVIA_APP_GROUP)`, folder `TopShelf`, `continue_watching.json` and the posters from the cache). The extension
`TopShelf-tvOS` reads only this file, without network and without a token. Tapping leads into the app via `{{Schema}}://play/<title_id>`
(Play) or `{{Schema}}://title/<title_id>` (Show). Check: `scripts/topshelf-check.py`.

## Image subtitles from the server

Tracks with PGS or VobSub that the engine does not decode itself are fetched by the app as images from the server (extension
`subtitle_images`, `GET /files/{id}/subtitles/{track}?format=images` and the PNG per entry). They appear in
`list_tracks` and in the playback's track list like the app's own, with `details` "Image (VobSub, server)" or "Image
(PGS, server)" (UI: "from the server"), and are selected with `select_subtitles` (`track`, `language`).

- **When:** when opening a version from the server, the app asks `GET /files/{id}/subtitles` once and takes the
  tracks whose `offered` contains `frames` and which the engine does not show: an own track with the same number that the
  engine does not decode (MKV with a zlib-compressed track) is replaced and keeps its number; tracks the engine does not
  see at all (DVD/Blu-ray image, M2TS, once the server offers them) get numbers from 10000 (10000 + the server's
  track). If the engine already shows an own image track of the same kind and language, that one is kept. A transcoded
  DVD without its own subtitles gets the original's tracks (`derived_from`).
- **Gentle on the Pi:** the timeline only when the track is selected, at most two image requests at a time, preloaded are the
  visible image and the next four, the cache holds at most twelve; an image that fails twice
  is not fetched again.
- **Rendering:** its own layer above the video, the PNG at `x`, `y` in the `resolution` space scaled onto the picture rectangle
  (like the engine's PGS, `app.subtitle_frame_size` applies), engine time (seconds from the start of the file), subtitle offset
  takes effect immediately. A server track marked `forced` is chosen by the app without a subtitle language, like its own
  forced tracks; the engine can show only forced entries (`selectSubtitleTrack(_:forcedOnly:)`), the app does not use
  that by itself (it would mean loading the timeline for every playback).
- **`diagnose`:** `subtitleSource` ("own decoder", "Server images", "Server images (forced only)"), `serverSubtitles` (`schedule`
  waiting/loading/ready/error, `items`, `forcedCount`, `imagesLoaded`, `bytes`, `inFlightCount`, `maxInFlight`,
  `cacheCount`, `missed`, `failure`), `subtitleImage` (rectangle in the stream's space). The HUD has the line
  SUBTITLES with source and numbers; the HUD values (`hud`) `subtitle_source`, `subtitle_frames_loaded`,
  `subtitle_frames_in_flight_max`, `subtitle_frames_missed`.
- **Check:** `scripts/image-sources-mock.py` in front of the demo server (track 3 VobSub, track 4 PGS forced,
  `--delay MS`, `GET /mock/status` counts timelines, images and how many at once), UI test
  `ImageSubtitleTests` (iOS), engine tests `ServerBitmapSubtitleTests`.

## Subtitle files from the server

Subtitle files next to the movie (`Film (2001).de.srt`, `.en.forced.ass`, `.Deutsch.sdh.vtt`) have been reported by the server since
session 40 (8051ceb, checkpoint S72) as separate tracks from 10001: in `GET /files/{id}/subtitles` with `file`,
language, `forced` and `sdh` from the name, in negotiation in `Offer.subtitles` with the path `webvtt` or `file`. The
app does not play HLS and therefore takes them itself as a text track (`App/Shared/SubtitleFiles.swift`, engine
`ServerTextSubtitleTrack`).

- **Track number:** the server's (10001, 10002 …), so that `select_subtitles` and the server's commands
  (`subtitle_track`) mean the same number. The files come before the image tracks in the list; an image track with the
  server number 1 (10000 + 1) then moves to the next free number.
- **Where from:** the list `GET /files/{id}/subtitles`, which the app fetches anyway on opening for the image tracks (no extra
  request), plus the files from the offer that are missing there (list failed, older server).
- **Fetching:** `format=webvtt` if the track offers it (the server converts SRT and ASS/SSA and re-encodes to UTF-8),
  otherwise `format=raw` for SRT and WebVTT (path `file`: the app reports `srt`, not `webvtt`). The engine does not read ASS in the original;
  such a file is only missing if the server does not offer it as WebVTT. It is fetched only on selection,
  once per opening; after an error, again at the next selection.
- **Rendering:** the existing text layer as for SRT in MKV (minimal styling: markup, cue settings and
  `NOTE`/`STYLE` are dropped, line breaks are kept, entities resolved), engine time (seconds from the start of the file),
  subtitle offset and style (`get_subtitle_style`/`set_subtitle_style`) as there.
- **Default** as with embedded tracks: without a subtitle language a forced track (the medium's first, then
  a forced file in the audio language, otherwise the first forced one); with a subtitle language the full track of that
  language before a forced one (tracks of the medium, then files, then images from the server). The user's language
  now also applies when the engine had already chosen a forced track on opening (before, that track was kept).
- **Control:** `list_tracks` reports per subtitle track `source` (`container`, `server_images`, `file`),
  `forced`, `sdh` and, for files, `file`; `details` "File (SRT, server) · forced · SDH" (UI
  "Subtitle file (SRT) from the server · for the hearing impaired"). `select_subtitles` with `language`: default track, then non-forced,
  then order.
- **`diagnose`:** `subtitleSource` "File from server", `serverSubtitleFile` (`state` waiting/loading/ready/error,
  `cues`, `bytes`, `requests`, `format` webvtt/raw).

## Recognizing subtitles (server from ad55d70)

The server's transcoder can read image tracks (PGS, VobSub) of a file as text with tesseract (job
`recognize_subtitles`, server session 46, docs/converter.md 11 in the server repo). The server stores the result as
`<file>.<language>.ocr.vtt` next to the file; like any subtitle file it appears as a track from 10001 (previous
section). The app (`App/Shared/TextRecognition.swift`):

- **Detail page:** per image track of a file (not of a disc image or a playlist: the server accepts no job for those)
  and only with the right `maintain`, a button "Recognize subtitles: German · VobSub · track 3"
  (`recognize:<file>:<track>`). Then progress as with transcoding (`recognize_state:<file>:<track>`: queue position, "Image n of
  m", progress `recognize_progress:…`, remaining time, errors with a message in the app's language and `recognize_code:…`
  with the code), when finished "Recognized: selectable as subtitles “German (recognized)” (track 10001)". As long as a job for the
  track is open there is no button; if the control API creates one anyway, the server returns the same one (200).
  After an error the button reads "Recognize subtitles again".
- **tesseract missing:** if the job is waiting and `GET /jobs/overview` names no transcoder with that kind but
  one with `fehlt: ["tesseract"]`, the page says below what to do (`recognize_hint:<file>:<track>`: install tesseract on
  the transcoder's machine; the job then starts by itself). The queue in Settings >
  Jobs says the same, without the part "Playback works; audio, DVDs …", which only applies to a missing ffmpeg.
- **Recognized:** by the file name (`ocr`, `ocr-2` … before `.vtt`); the server has no field of its own for this and does not name
  the image track it came from. The detail page assigns a recognized track to the image track of the same language.
  Track selection: detail "Subtitle file (WEBVTT) from the server · recognized (text recognition, may contain reading errors)"; HUD
  line SUBTITLES "· recognized", value `subtitles_recognized`; `list_tracks` `recognized: true`, `details` "File (WEBVTT,
  server) · recognized". The engine's text path (WebVTT) is the same as for any subtitle file.
- **Default by language:** a recognized track only if no other track of that language is playing (the image track remains
  the reference; the server never marks it as default in HLS either).
- **Gentle on the Pi:** the detail page fetches the list `GET /files/{id}/subtitles` only for files with an image track and only
  with `maintain`, at most once per minute and after a finished job; it polls only while a
  job for the file is open (every 5 s, the overview at most every 30 s).
- **Control:** `create_job` with `kind: "recognize_subtitles"`, `file_id`, `track` and optionally `language` (without
  `track` 400 `invalid_request` from the app; the server's codes `track_unknown`, `track_no_image`,
  `recognize_subtitles_only_file`, `language_code` come with text in the app's language). `list_jobs` reports for this
  kind `track` and `language`; `get_view` on the detail page the elements above with `details` (track, format, job,
  status, queue position, progress, code, `detected 10001 <file>`); `navigate` `activate: recognize:<file>:<track>`
  creates like the button.
- **Mock:** `scripts/image-sources-mock.py` (tit-2001 with image tracks 3 and 4, flow in four steps,
  `/mock/without-tesseract`, `/mock/recognize-error`); UI tests `ErkennenTests` (iOS, tvOS).
- **Direct playback:** MKV with a subtitle file; the engine does not play MP4 (no MP4 demuxer, the app does not report `mp4`
  as a container), so there negotiation picks another version.
- **Check:** `scripts/subtitle-files-mock.py` in front of the demo server (four files per file ID: SRT, forced
  SRT, ASS with SDH, WebVTT only in the original; negotiation like the server; `--without-list` or `{"without_list": true}` to
  `/mock/reset`), `scripts/subtitle-files-check.py [--sim <udid>]` (24 checks), engine tests
  `ServerTextSubtitleTests`, control test `subtitleFiles`.

## Settings and language

`get_settings` (`GET /api/v2/settings`) lists all settings with type and description,
`set_setting` (`PATCH`, role manage) changes them; the app's settings page shows the same values.

| Name | Type | Values |
|---|---|---|
| `app.autoplay` | boolean | play immediately after opening |
| `app.seek_step` | integer | 1 to 120 s |
| `app.playback_log` | boolean | on by default: after every playback a summary goes to the own server (played time, stalls and their cause, kept for 30 days) |
| `app.audio_language` | string | ISO 639-2/B (`ger`, `eng`, `fre` …); `de`, `deu`, `de-AT` become `ger`. Empty = system language (the description names it, for example "now ger"); it goes into negotiation as `languages` and selects the audio track |
| `app.subtitle_language` | string | ISO 639-2/B; empty = off (the engine still shows forced ones); `system` = subtitles in the system language, but only if the selected audio has a different language |
| `app.home` | string | `continue_watching` (everything, the Continue Watching row at the top), `movies`, `series`: library filter at start |
| `app.diagnose` | boolean | show the engine's numbers during playback (element `diagnose`) and `DIAGNOSE` lines in the log, like `-diagnose` |
| `app.audio_pcm` | boolean | decode Dolby Digital (AC-3, E-AC-3) in the app and output LPCM, for listening comparisons; applies from the next opening, like `-audio-pcm`. In `get_settings`, as in the app, only with `app.diagnose` or when on; setting it always works. `diagnose` reports under `audio_pcm` `active`, `source` (`setting`, `launch_argument`, `environment` for `ENGINE_AUDIO_PATH=pcm`, `off`) and the three switches individually, `audioFormat` the one currently running; the text of `get_state` appends "Dolby Digital decoded by the app" (the shape of the state is the protocol's) |
| `app.audio_off` | boolean | Debug and Release-Test only: test mode without audio (no audio renderer on the synchronizer, no AudioQueue, no access to the audio system; the picture runs on the synchronizer's clock), for measurement runs on a device with a broken audio system. Applies immediately (restarts at the current position) and until the app quits, not stored; like `-audio off`. `diagnose` reports under `audio_off` `test_mode`, `source` (`launch_argument`, `setting`, `environment` for `ENGINE_AUDIO_OFF=1`, `off`) and `text` "Audio off (test mode)"; the HUD shows the line under AUDIO. The Release build does not have this setting |
| `app.smoothing` | string | read only; set with `set_smoothing` |
| `app.age_rating`, `app.age_rating_without_fsk` | integer/boolean | read only; set only with `set_age_rating` and PIN (`set_setting` returns 409 `tool_only`) |
| `app.subtitle_size`, `_color`, `_background`, `_position`, `_frame_size` | string/number | subtitle style (setting layer, see "Playback comfort"); empty = system |
| `app.url_scheme` | string | read only: scheme of the deep links (`{{Schema}}`, see "Deep links") |
| `services.channel` | string | read only: `appstore` (all targets since Cinevia 1.0) |
| `services.feedback` | boolean | read only: Feedback & Support built in (macOS, iOS; tvOS `false`) |
| `services.update` | boolean | read only: always `false` (updates through the App Store) |
| `services.update_result` | string | read only: always empty |
| `services.license` | string | read only: `purchase_upfront` (purchase in the App Store, no in-app purchase) |

Setting a `services.*` setting returns 409 `read_only`.

Older values with ISO 639-2/T (`deu`) are converted to 639-2/B at start. In UI tests every
setting can be set as a UserDefaults launch argument (`-app.home series`).

**Server messages:** texts the server produces (error `detail`, reasons during negotiation, check list,
same movies, evidence) carry a message code with values (server repo `protocol/messages.md`). The app
translates them by code from `App/Shared/ServerMessages.xcstrings` (German with umlauts, English; generated and
checked with `scripts/messages.py` from the server's `protocol/messages.md`), fills in the values, translates
sub-messages (`name_code`) first and, in the check list, appends the confidence. Unknown code: the server's
text. In `get_view` these texts are in the app's language (like all UI texts);
the tools' error messages remain the server's (German) texts.

**Language of the answers:** identifiers (`id` in `get_view`, `name` of the settings, error `code`) are
language-independent. Texts the UI itself displays (`details` of a tile, state of a storage location,
matching, remaining times) come in the app's language (system language: German or English). The control API's fixed texts
(button names in `get_view`, descriptions of the tools and settings, the tools' error messages,
audit, logs) do not depend on the app's language: they are part of the documented interface (golden test of the catalog). Anyone
evaluating answers should use the identifiers.

## Server path

When the app is paired with a library server, it also accepts commands through it. Flow according to
`cinevia/protocol/openapi.yaml`:

1. **Sign-in = pairing.** `connect_server` (address, fingerprint from Bonjour `_cinevia._tcp` or the old service name
   or remembered at first contact), then `pair_server` without a code: `POST /pairing` with
   `PairingRequest` (name, kind, platform, capabilities from the engine). The server shows a code;
   `pair_server` with `code` confirms. Result: `device_id` and device token (in the
   keychain). There is no `POST /devices` in the protocol (offen.md).
2. **Capabilities** on every connect via `PATCH /devices/{id}` (`DeviceChange`), so that an
   app update with new codecs (DTS, PGS) reaches the server.
3. **SSE** `GET /events?types=device.command` with the device token. While it is open, the
   device counts as connected at the server. If it drops: retry after 1, 2, 4, 8, 16, then every 30 s,
   with `Last-Event-ID`. 401/403/404 (token revoked, device deleted) end the path
   (`rejected`), without further attempts.
4. **Commands** from `device.command` run through the same catalog as direct control, with the
   access grant "Library server" (role `control`, in the audit as path `server`). `command: "start"`
   (`PlaybackStart`) becomes `start_playback` (title_id, file_id, position, audio_track,
   audio_language), then `select_subtitles` (track or language). A `ControlCommand` goes to
   `control_playback`. Whatever the role does not allow fails as with direct control.
5. **State** via `PUT /devices/{id}/state`: immediately on a status change and after every
   command, otherwise at most once per second (checked every 250 ms).

In the background: SSE closed, then the last state. Another client then immediately gets
409 `device_unreachable` from the server. `forget_server` ends the path and deletes the token. The settings page shows the state under
"Library server" (status, last command, last error).

Tested against a mock server in the package (`Tests/…/MockLibrary.swift`, HTTPS with a self-signed
certificate). Against the Pi server (08.11.2026) pairing, catalog, stream and the
SSE connection work; the `/devices` routes are still missing there (list in offen.md). If
`PATCH /devices/{id}` fails with 404, the path continues; it is rejected only via the SSE (401/403/404).

## Server gone and back again

If a request fails at the connection level (refused, timeout, dropped; not: cancellation), the server counts
as disconnected (`CineviaControl/Server/ServerReachability.swift`). Meanwhile the `LibraryClient` rejects ordinary
requests to it immediately (502 `server_unreachable`, without network); only the app's `ConnectionWatchdog`
(`App/Shared/Connection.swift`) probes at intervals of 2, 4, 8, 16, 32, 60 s (then every 60 s). So there are no
request loops. The probe is `GET /health` without a token (light for the Pi: no catalog, no load measurement),
if the server supports it: `cinevia-server` from 0.2.0 according to `GET /server` (`software`), otherwise the first probe; if it answers
404, the app remembers that for the server and probes it with `GET /server` (older servers, demo server before fe2d144).
`get_connection` reports the path (`probe`, `probe_path`, `samples_per_path`), the diagnostics HUD the line
"Connection connected · probe /health". The app shows the quiet bar "Server unreachable, trying again" (element
`connection-bar`, not during playback); library, detail page, Continue Watching and watchlist come from the
cache (`Caches/Catalog/responses/<Server>/`); no connection message appears as long as entries are
there. When a probe gets through: bar gone, catalog, Continue Watching, watchlist and the open detail page refreshed,
progress reported late (`ProgressReporter` pending queue, oldest first, in UserDefaults, survives a restart).
A cold start without a server shows the last state with the bar.

Playback buffers: the engine reconnects the stream for up to 60 s (intervals 1, 2, 4, 8, 16 s, each request at most
10 s, same range; `CineviaEngine/.../IO/NetworkReconnect.swift`) and continues at the same position. After that
the message with "Try Again" (element `retry`): probes and restarts at the last position. It does not retry 404 and
certificate errors.

| Tool | Tier / role | What |
|---|---|---|
| `get_connection` | read | `GET /connection`: `state` (`connected`, `separated`, `check`), `server`, `since`, `last_error` (for example "Connection refused (-1004)"), `attempts`, `next_attempt`/`_in`, `intervals`, `interruptions`, `return`, `last_duration`, `rejected` (requests rejected without network), `progress_pending`, `progress_reported_late`, `playback` (`connecting`, `attempts`, `reconnected`, `gave_up`, `last_error`, `since`), `probe` (`/health` or `/server`), `probe_path` (`unknown`, `health`, `server`), `samples_per_path`, `deprecation` (the server's Deprecation header per method and path with `count`, `header`, `last`, `hint`), `motion` (file in motion), `restart` (announced restart). `check: true` probes immediately (connected: one probe that notices a disconnect; disconnected: brings the next probe forward) |

Launch arguments (Debug only): `-connection-interval F` (intervals times F, tests 0.25), `-reconnect-deadline S` (instead of
60 s). Probe: `scripts/connection-mock.py` (port closed/open, `kind=reset`, long file throttled) and
`scripts/connection-check.py` (31 checks, with `--probe health|server` two more: path and probes without a
token; mock `--health yes|no`), UI test `ConnectionTests` (tvOS, iOS).

**Deprecation header.** If a request uses an old name, the server from protocol 1.0.0-rc.1 answers with
`Deprecation` (for example `conversions_per_day` instead of `conversion_per_day`). The `LibraryClient` counts it per method and
path (`CineviaControl/Server/Deprecated.swift`); `get_connection` (`deprecation`) and the diagnostics attachment report
the number. It stays 0 because the app sends the new names; `set_transcoder_settings` accepts the old name
as an alias until 1.0.0 and sends the new one.

## File in motion, announced restart

**File in motion** (brief Engine 26, item 2; server from 1f8de26, `App/Shared/FileMotion.swift`,
`CineviaEngine/.../IO/FileMotion.swift`). If a file is moved or renamed at the server during playback,
stream, chapters, subtitles and disc contents answer `503 file_moving` with `Retry-After` (and
`detail_values.seconds`) until the scan has determined where it is. The engine waits the given time (1 to 120 s
per attempt, at most 5 minutes in total, `-motion-deadline <s>` for testing) and reads the same range again; the
playback holds the position, shows the hint "File is being moved … continuing in n s" instead of "Buffering …" (identifier
`file_moving`, also without the control bar) and then continues with the same `dat-`. Chapters and the subtitle list
wait the same way (via `detail_values.seconds`; the client does not pass the header through). If `404` comes afterwards,
the file is gone for good: playback closes, above the library "“Title”: The file is no longer on the server."
appears briefly (identifier `file_path`), tile and detail page fetch the reason again. After the deadline the
playback remains with "The file is still being moved on the server." and "Try Again". The app does not play HLS.

    curl -H "$T" $U/connection | jq .motion
    # {"waiting":true,"file":"dat-2001","responses":1,"next_attempt_in":7.4,"deadline":300,
    #  "next":0,"mode":0,"gave_up":0,"paths":{"stream":1},"last_exit":null,…}

Meanwhile `get_view` in playback reports the element `file_moving` (instead of `buffering`). Check:
`scripts/connection-mock.py --long-file … --throttle 16000` (`POST /move?file=…&seconds=8&then=continue|gone`)
with `scripts/motion-check.py` (playback, without header, on opening, chapters, gone for good, giving up), UI test
`BewegungTests`.

**Matching from other devices** (Engine 32, `App/Shared/Matching.swift`, `MatchingFollowUp`). On
`match.changed` (`title_id`, `status`; sent by the server on every change of the identity, also by reconciliation)
the app collects for 0.8 s, then reloads open titles and their check list, has the title's poster and backdrop
reloaded (cache expired, conditional with If-None-Match) and reloads the library and search, on events
at most every 10 s (immediately for own changes). An outside change discards "Undo" for this
title. `diagnose` reports under `matching` the number of events, runs, library loads and the
titles most recently followed up.

**Announced restart** (item 3; server session 42, extension `restart_announcement`,
`App/Shared/Restart.swift`). Before every restart the server sends `server.restart_announced` (`seconds`: 10,
with a running stream 30) to every event stream, also to late-opened ones with the remaining time; if installing fails,
`server.restart_canceled`. The app takes the events from the server path's stream (filter
`device.command,server.,match.changed`; no second stream to the Pi); without a device account (manual token, tests) it keeps
its own stream with `types=server.,match.changed`, but only if `GET /server` names the extension. Above the
library and above the playback, "Server restarting in n s" is shown (identifier `restart_announced`), after that time "Server is restarting …" instead of the bar
"Server unreachable"; meanwhile the engine waits up to 5 minutes instead of 60 s for the server and then reads
the same range further. If it does give up (or the new server does not accept the old address), the app reopens the
title once by itself at the same position after the server is back. Then briefly "The server is running again." (`restart_done`)
or after a cancellation "The server is not restarting after all." (`restart_cancelled`).

    curl -H "$T" $U/connection | jq .restart
    # {"state":"announced","in_seconds":21.4,"scheduled_at":"…","version":"0.3.1","reason":"update",
    #  "text":"Server restarting in 22 s","power":"device","deadline_playback":330,"announced":1,"cancelled":0,"again_present":0}

Installing from the app: if a playback is running, the server waits up to 10 minutes (`step` `wait`, `waiting_until`;
the page shows "Waiting for playback to end (until 20:25) …") and then gives up (`reason` `stream_running`); further
attempts get 409 `stream_running`. Only then does the page offer "Install despite running playback …"
(`update_despite_stream`), and only after the confirmation "Install anyway" (`update_despite_confirm`)
does it send `ignore_streams: true`. Via the control API: `install_server_update` with `version` and
`ignore_streams`; `get_server_update` reports `waiting_until`, `restart_at` and `stream_confirmation`. Check:
`scripts/update-mock.py --port 8787 --target http://127.0.0.1:8790 --step 1 --restart 6 --announce 8
--wait 5` (`POST /mock/stream?running=yes`, `--cancel`) with `scripts/restart-check.py`, UI test `RestartTests`.

**Energy** (item 4, `App/Shared/Energy.swift`, `CineviaEngine/.../Smoothing/PowerHistory.swift`):
`diagnose` reports under `power` (with smoothing also under `smoothing_numbers.strom`) the current state (`now`:
battery, power, Low Power Mode, thermal state), the consumption learned on this device (`consumption.with`/`without` in percent per
minute with measured minutes, `valid` from 15 minutes per situation), the consumption of this app session (`run`), the range
(`reach`: minutes with and without smoothing, rest of the movie, `idle`), the sections with the same situation (`sections`), the thermal state over
time and the last 120 samples (`history`, every 30 s and on every change). Measurement run: `scripts/energy-check.py`
(docs/device-test.md, run AP, part "Energie").

## Server status, backup, sources

Settings ▸ "Server Status …" (`server_state_open`, screen `server_state`, `App/Shared/ServerPage.swift`):
version, protocol, load as a traffic light (calm; loaded from iowait 20 %, load per core 1 or catalog 1.5 s; overloaded from
iowait 40 %, load per core 2 or catalog 3 s; values from `GET /server` `load`), app version; backup (`backup_daily`
switch and time in half hours, `last_backup`, `backup_next` from the server's `next_backup` from
e84cdbf, read only), only visible and changeable with the right `manage`; sources
(`GET /sources`, per source `GET /sources/{id}`) with files, reachability, last scanned and orphaned sidecars.
Cleanup (right `maintain`): "Cleanup: Preview" (`cleanup_preview:<source>`, `?probe=1`, changes nothing), then
"Clean Up …" (`cleanup:<source>`) with confirmation (`cleanup_confirm`). Running it only works on the
screen; `activate cleanup:<source>` answers 409 `confirmation_required`. "Scan Now"
(`source_scan:<source>`, only on the screen) with the switch "With checksums" (`source_checksums:<source>`,
also via the control API; server 0.3.0, like the web admin): afterwards the server computes SHA-256 per video and disc image,
progress by bytes (`scan_progress:<source>`, text with GB); outside the night window for transcodes it waits
(`scan_night_window:<source>`, message `scan_checksums_waiting`). "Cancel Scan" (`source_scan_cancel:<source>`,
`DELETE /jobs/{id}`, also via the control API: only stops work, checksums already computed are kept). The file list
shows the first eight characters of the checksum ("SHA-256 1a2b3c4d…"), `list_sources` the full one (`sha256`), plus per source
`with_checksums` and at the scan (`scan`) `checksums`, `computing_checksums`, `waiting_on_night_window`, `values`. For Blu-rays with
several angles the detail page shows the row "Angles" ("2 angles", `technical.playlist.angle`). Settings ▸ "About" shows the app and
server version (`over_app_version`, `over_server_version`).

**Links of the source (brief Engine 41; server from 1d90169, `Source.links`):** if the server reports symbolic links for a
source, the source header shows the count ("25 links, all followed" or "4 links, 2 not followed", then
as a warning; `links:<source>`), and "Show Links" (`source_links:<source>`, also via the control API, loads nothing
more) expands one row per link (`link:<source>:<n>`): path → target, below it kind · "followed" or "not
followed: reason" (`outside`, `locked`, `foreign_owner`, `loop`, `target_missing`; a reason the app
does not know, with its code). The server names the target only with the right `maintain` or `manage`. `list_sources`
always reports all links per source (`links` with `path`, `target`, `kind`, `tracked`, `reason`, `text`; plus `links_text`,
`links_not_followed`, `links_open`), even if the list on the screen is collapsed. Server without `links`: none of this
appears.

**Who changes the path (brief Engine 41):** `diagnose.control.path_log` reports the last 40
changes of the navigation path with `time`, `from` (`app` = UI, control API, restoration; `stack` = the
NavigationStack wrote its state back, for example Back with the Menu button), `location` (up to three callers from the
call stack, as symbol names), `alt` and `new`. `path_updated` still counts how often `navigate
title_id` had to set the detail page again (expected 0). `diagnose.lifecycle` reports `memory_mb` per event
(the process's footprint), also in the sentence "previous run ended: … memory warning, … memory 812 MB".

**Older and foreign servers (capabilities, brief Engine 23; checklist protocol 1.0.0 section 4):** the page offers findings
(`source_findings:<source>`), updates (section with `update_*`) and "Add Source"
(`source_new_folder`, `source_create`) only if the server supports them
(`App/Shared/ServerCapabilities.swift`): if it names `findings`, `update`, `sources_runtime` (also `setup`,
`angle`, `match_reason`) in `extensions` or in a field `capabilities`, exactly this list applies; without a list,
`cinevia-server` and the sample server from 0.3.0 can do everything, older and foreign servers nothing. If an offered
operation answers 404 `path_unknown` (or 404 without a body), the page hides it for this server, without an
error message (`off_404`); a 404 with another message (unknown source) remains an error. `get_source_findings`
then returns 409 `not_supported`, `get_server_update` `snapshot: not_supported`, both without a request to the
server. Fields (`technical.playlist.angle`, `match_reason`, `setup`) are used by the app when present. Check:
`scripts/capabilities-mock.py` in front of the demo server and `scripts/capabilities-check.py` (modes `reference`, `old`,
`foreign`, `lie`, `list` in `extensions` and in the field; per mode the requests to missing routes: 0, for `lie` exactly one).

| Tool | Tier / role | What |
|---|---|---|
| `get_server_status` | read | `GET /server/status`: `name`, `version`, `software`, `log`, `traffic_light` (`calm`, `loaded`, `overloaded`, `unknown`), `traffic_light_reason`, `last`, `last_values`, `app_version`, `backup` (`snapshot` da/no_access/not_supported, `daily`, `last`, `next`, `origin`, `may_change`), `status` and `reasons[]` (`code`, `text`) from `GET /health` (`space_low`, `backup_space_low`, `restart_after_crash`, `converter_without_tool`; on the page as `server_hint:<code>`), `capabilities` (`per` operation true/false, `origin` list/reference_version/older/unknown, `off_404`) |
| `set_backup` | interaction | `PATCH /server/backup`: `time` "HH:MM" (the server's local time) or `off: true`; invalid time 400 with the server's message `time_format`, without `manage` 403 |
| `list_sources` | read | `GET /server/sources`: `snapshot`, `may_cleanup`, `items[]` (`id`, `name`, `kind`, `reachable`, `files`, `last_scanned`, `root`, `orphaned_sidecars`, `orphaned[]` with titles, `text`); `preview: true` adds `cleanup` per source with orphaned sidecars (preview) |
| `get_source_findings` | read | `GET /server/sources/findings?source=<id>` (right `manage`, server from 51709bd): counters `disc_image_missing`, `sidecar_orphaned`, `titles_in_catalog`, `with_candidate`, `suggestions`, `text`; `findings[]` with `path`, `reason`, `title`, `candidates` (`source_id`, `path`, `matches`), `suggestion`, `suggestion_text`, `suggestion_display` (the app's language). Read only; creating a source (`source_create`) only works on the screen (409 `confirmation_required`) |

## Multiple servers (server choice, stage A)

Several paired servers, the library shows one (`App/Shared/ServerChoice.swift`, plan
`docs/spike-12-multiple-servers.md`). Every paired server has its key `server_id` (from `GET /server`); under
it are stored catalog, answers, posters and backdrops (`Caches/Catalog/<server_id>…`, `Caches/Poster/<server_id>/`),
profile choice (`app.profile.<server_id>`), pending progress, offset per version (`file:<server_id>/<file_id>`),
own jobs (`app.own_jobs.<server_id>`), restoration and the parked token
(`token.<server_id>`). Entries from before the server choice (keyed by address) move over as soon as the app learns the identifier
(start `GET /server` without a token, Settings ▸ About, connecting); offset and own jobs without a server
go once to the server configured at that time. A new address of the same server (same `server_id`, same
key) is taken over by the entry on connecting; the pairing remains.

Screen `server_choice` ("Server"): on tvOS at the top of the library (`server_choice_open`, name of the server shown),
on iOS and macOS in Settings ▸ Library Server "Choose Server …". Per paired server `server_choice:<key>`
with name, address and traffic light (green reachable, yellow probe running, red unreachable, grey not probed yet; the
configured one from the connection watchdog, the parked ones once per opening with the same probe), "Switch to <name>"
(`server_toggle:<key>`), "Remove <name> …" (`server_remove:<key>`, confirmation
`server_remove_confirm` or `server_remove_cancel`) and "Pair Another Server …" (`server_add`:
to the search, the current one stays paired). Switching ends a running playback (its progress still goes to the old
server), clears the library, closes the settings and loads from the new one; if it is unreachable, the
cache is shown with the bar. Removing deletes token, cache, profile choice and unreported progress
of this server on the device (the device stays registered at the server); if it was the configured one, the library shows the
next one, otherwise the search appears. Removing is only executed on the screen: `activate
server_remove:<key>` answers 409 `confirmation_required` with the preview. In the search (screen `server`)
found servers that are already paired are marked "active" or "paired"; tapping switches instead of pairing again.

| Tool | Tier / role | What |
|---|---|---|
| `list_servers` | read | `GET /server`: found (Bonjour), configured and other paired servers (`origin`), with `server_id`, `key` and `traffic_light` (the parked ones are probed once for this) |
| `switch_server` | interaction / manage | `POST /server/switch`, `address` (address or `server_id`): like "Switch" |
| `preview_server_removal` | read / manage | `GET /server/removal?server=`: preview (`name`, `address`, `key`, `active`, `pending`, `cache_bytes`, `next`, `text`); changes nothing |

Test mode: `-server2 <address> -server2-token <token>` adds another server in memory only. UI tests
`ServerPickerTests` (iOS: switching, remove cancelled and confirmed; tvOS: with the remote to "Server" and
switching) against the demo server and a locally built server 0.2.0. Nothing is merged (stage C).

**Stage B:** deep links and Top Shelf carry `server=<server_id>` (see "Deep links"); a link to another
paired server switches, with a confirmation during playback. `get_top_shelf` reports the `server_id` of the
snapshot and of each entry. Restoration remembers the server of its state; if at start it belongs to another
paired server (for example after `-server` in test mode or a switch shortly before quitting), the app switches
there first and then restores path and the card "Continue watching at …?"; if the server is no longer paired, it
restores nothing. `diagnose` `restore` has `server` (of the state) and `switched`. UI test
`ServerPickerTests.testLinkWithServer` (iOS).

## Request limit, server load, audio buffer

**Request limit (429).** The server answers more than 20 catalog queries per second and token (peak 60, weighted
by `limit` per started 50) with `429 too_many_requests`, `detail_code request_limit` and `Retry-After`. All
of the app's calls to the server (catalog, images, control, Top Shelf; `CineviaControl/Server/RateLimit.swift`)
wait for that time and retry at most twice (so three attempts); during the wait all
other requests to the same server wait too. A wait over 30 s (lockouts after failed attempts) is not
waited out; the error then stays 429 (not 502) with the translated message. Posters load at most four at a time;
page loops (catalog, series, episodes, watchlist, Continue Watching) end at an empty page or a repeated cursor.
`diagnose` `request_limit`: `rejections`, `givenUp`, `waitedSeconds`, `lockedSecondsRemaining`, plus
`requests` and `requestsPerMinute` (requests per pattern such as "GET /titles/{id}" since the start or in the last 60 s) and
`history` (the last 40 with time of day). Probe with `DEMO_RATE_LIMIT=2 scripts/demo-server.sh` (limit 2 per second).

**Fewer requests (Engine 10, server repo protocol/reconciliation.md, 16th run).** Watchlist and Continue Watching reload on the way back to the library, on
the series page and via the control API only if the last state is older than 30 s (tool `get_watchlist`: 5 s)
or a playback has reported progress since; a running load is shared. Titles that are not in the list
are looked up by Continue Watching and the watchlist together (cache, at most 4 `GET /titles/{id}`
at a time; before, up to 60 at once). The title page fetches title, progress and chapters once, even if the view and
the control API open it at the same time. `scripts/requests-check.py` drives the running app twice through three titles and
two series and checks the requests of the second round against upper bounds (demo server at 2/s: 6 requests, 0
given up; before, 46).

**Staggered start (Engine 11, item 3).** At start the core goes out first (first catalog page and
Continue Watching); rights (`GET /me`), profiles, genres, age rating and watchlist follow 300 ms apart each
(`App/Shared/StartupSequence.swift`, at most 6 s waiting for the core). Running queries for catalog, `/me` and
profiles are shared instead of sent twice. If a start query still fails at the limit despite the retries,
the app reloads it once 3 s later instead of leaving a row empty. After a 429, requests to
the same server go out at most every 0.4 s for 10 s (pacing). `diagnose` `startup_sequence` reports the order ("genres
+612 ms"). `scripts/requests-check.py --cold-start <sim>` restarts the app against the demo server at 2/s and counts
the first second, duplicates, 429s and given-up requests (state: 3 instead of 6 in the first second, no duplicates, 7 instead of 15
times 429, nothing given up).

**Server load.** While something from the server is playing, the app queries `GET /server` every 30 s (`load`: `loadavg`,
`cores`, `iowait_percent`, `catalog_ms`, `stream_running`). "Under load" means iowait from 40 %, load per core from 2 or
catalog query from 3 s; it goes back only after two calm queries. Under load the engine buffers more ahead
(buffering profile "network under load": 5 s before the start, reserve 10 s, 6 blocks of 4 MiB ahead). `diagnose`
`server_last` (`high`, `reason`, values, `queries`), in the HUD the line "Server".

**Audio buffer.** `diagnose` `audioBuffer`: `seconds` (reserve ahead of the clock), `rendererSeconds`, `underruns`,
`late` and `lateMaxMs` (frames delivered too late), `autoFlushes` ("flushed automatically"), `bufferingStops` (rather
pause and buffer than crackle), `retimed` and `retimeMaxMs` (timestamps aligned to the previous frame;
Matroska rounds to 1 ms: DTS 10.667 ms and AAC 21.333 ms do not fit the grid; deviations up to 2 ms count as
rounding), `discontinuities` (real jumps), `bufferingProfile` ("local", "network", "network under load"). `audioRegulation` (spike 11,
AC-3): the engine's interventions in the audio per kind (`rate`, `tick`, `volume`, `offset`) since opening (`total`) and
in the last 60 s (`minute`, of which `bufferingPerMinute` due to missing reserve), the renderer's `algorithm` (`spectral`)
and `last` ("12.3 s rate 1→0 buffering"); in a calm run 0 everywhere. HUD line "interventions per min". Plus `io` with
network wait times of the last minute. In the HUD the section AUDIO. Run AG in docs/device-test.md reads these counters
for 2 minutes.

## Angles, keys, the Mac in everyday use

**Angles (Engine 16).** Blu-ray (clip of the angle per PlayItem) and DVD (angle block, per angle the k-th cell, ILVUs
as seamless segments) can have several camera angles. Playback always starts with angle 1. Only with more than
one angle does the track list show the section "Angles" (buttons `angle:<n>`, the selected one with a checkmark and
`isSelected`) and the Playback menu on the Mac the submenu "Angle". `select_angle` (REST `PUT /angle`) with
`angle` switches at the same position (the source is reopened with the angle, tracks stay selected) and
waits until the switch is done; without `angle` it only reads. 409 `nothing_playing` without playback, 409 `no_angles`
when selecting if the medium has only one, 400 outside 1 to the count. The server's image subtitles fetch
timeline and images from angle 2 on with `?angle=n`. `diagnose`: `angle`, `angleCount`, `angleError`; HUD
"Angle x of n". Test media (`check/test-media` in the server repo, into `TestData/angle`): CineviaEngine
`WinkelTests`, UI test `WinkelTests` (iOS, `CINEVIA_ANGLE_MEDIA`).

**Keys (`press_key`, REST `POST /key`).** The same paths as the keyboard on the Mac and iPad and the Playback
menu: `space` pause/play, `left`/`right` seek step (`app.seek_step`), `up`/`down`
volume in tenths, `f` full screen (Mac only, waits up to 1.2 s for the switch), `escape` in order: close the
list, leave full screen, end playback; `s` next subtitle track (off after the last), `a` next audio track,
`i` diagnostics HUD for this start. Answer: `key`, `effect` and the state afterwards (`volume`, `audio_track`,
`subtitle_track`, `fullscreen`, `hud`). A hint appears over the picture for 1.5 s ("Subtitles: German", id
`keys_hint`). Only during playback (409), tvOS 409 `not_supported`.

**The Mac in everyday use.** The main window remembers its size and position itself (`app.window_frame` in the user defaults;
SwiftUI overwrote the autosave name), also when started with arguments; a remembered frame outside all
screens or smaller than 320 x 240 is discarded. Full screen via double click on the picture, F or the menu; Esc leaves
it. During playback sleep and the screen saver are blocked (`ProcessInfo.beginActivity`, in `pmset -g
assertions` as "Playback"), released again on pause and end. Audio follows the default output device (CoreAudio
observes `kAudioHardwarePropertyDefaultOutputDevice`; the renderer moves to the new device, audio resumes at the
position). `diagnose` `mac`: `rest_locked`, `window_known`, `window_remembered`, `fullscreen`, `frame`,
`audio_device`, `audio_device_switch`. In full screen "Match frame rate" switches the display mode to a whole
multiple of the frame rate (25p: 50 Hz at the same resolution, only for the app, restored on leaving; in a window
macOS does not allow changing the screen's rate), can be turned off with `app.display_toggle`; state under
`frame_rate_adjust.mode` (`allowed`, `reason`, `switched`, `before_hz`, `now_hz`). Check without Automation
Mode: `scripts/mac-everyday-check.py` (25 checks via the control API).

**Stutter log (run AL).** While the HUD is measuring, the app collects the last minute under `diagnose`
`stutter`: `main_thread` (a marker every 20 ms arrived more than 50 ms late), `discarded` (renderer, with queue),
`network` (reader waited at least 20 ms) and `work` (reporting progress, server load, restoration,
diagnostics log, with duration), each with `t`, `forward_s`, `position`. Plus `main_thread_stall`, `main_thread_max_ms`.
To narrow things down on the device, the launch argument `-stutter-without progress,server_load,restore,protocol,hud_pixel`
switches the named work off. `scripts/cadence-check.py` shows new entries and the neighbors of a dropout and checks
`--max-burst` and `--max-main-thread-ms`.

## Cockpit

Watch and control in the browser (brief Engine 47, analysis in `docs/analyse-web-debug-apple-tv.md`): the app's picture
continuously, the focus as a frame in the picture, the view's elements, keys, state, HUD numbers and the log.

**On the Mac (any app with control switched on, including the customer build):** `scripts/cockpit.py` connects like
`scripts/device-test-control.py` (address, fingerprint, token from the keychain or pairing; shared code in
`scripts/control_connection.py`) and opens a page on `127.0.0.1` (default port 47700).

    scripts/cockpit.py --address https://<ip>:47812 --fingerprint <sha256> --open
    scripts/cockpit.py --address http://127.0.0.1:47890 --token <t>          # Mac app or simulator in test mode
    scripts/cockpit.py … --measure [--measure-title tit-…]                      # measurement series instead of the page (run AQ)

The token stays in the script; the browser only gets a session key (cookie, HttpOnly, SameSite=Strict) that
ends with the script. The page checks host and origin, carries a CSP and passes `/api/v2/…` through, except the
routes for tokens, pairing and access grants (403 `cockpit_blocked`). Operation: a click on an element or into the picture
activates it (Alt-click: focus only), arrow keys move the focus (`move_focus`, before Build 12 by
order), Enter activates, Esc goes back, Space pauses, J/L seek. Rate and width of the picture can be
chosen; the default (JPEG 960, menu 2/s, movie 1/s) keeps the load low. `--device <udid>` additionally fetches the
system image via devicectl (also tvOS dialogs that the app does not draw).

**Real remote keys (option `--pyatv <ip>`):** via the third-party package pyatv (MIT license, https://pyatv.dev),
only on the Mac in its own venv under `build/cockpit-venv` (not in the repo, no dependency of app or server).
Once `scripts/cockpit.py --pyatv-setup`, then `--pyatv-pair <ip>` (the PIN appears on the TV; the
pairing key is stored only in `~/.cinevia-cockpit-pyatv.json`, 0600). The page then shows the remote's arrows, select,
Menu, Home and Play/Pause; `scripts/cockpit_pyatv.py` keeps the connection for that. pyatv reimplements
Apple protocols, a tvOS update can break it; without `--pyatv` everything else remains usable. State 24.11.2026:
set up and checked without a device (pyatv 0.18.0, Python 3.15); pairing with the Apple TV is pending in run AQ.

**From the app (test mode only, Debug and Release-Test):** the same page under `/cockpit/` on the control service,
so `https://<ip>:47812/cockpit/` (self-signed certificate: the browser warns, compare the fingerprint) or
in the simulator `http://127.0.0.1:<port>/cockpit/`. The page is served without a token and contains no secret; it
asks for a token (kept in the tab, sessionStorage) or pairs by PIN. Headers: CSP (own sources only),
`X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store`. The files are generated
source in `App/Shared/CockpitPage.swift` behind `#if DEBUG || TESTMODE` (`scripts/cockpit-page.py` after
every change to `scripts/cockpit/`, `--check` compares); the customer build does not contain them and answers
`/cockpit/` with 404.

**Badge "Remote control active"** (test mode only): top left, while someone is continuously fetching images (from the second
image within 10 s, until 10 s after the last). Whoever sits in front of the device sees that someone is watching. It also appears
in the fetched image. Turn it off for recordings: launch argument `-remote-control-badge off`. The customer build does not
have it.

**Checked against the simulators (Build 12, 24.11.2026, brief Engine 48; `build/check-51/`):**
- *tvOS (Apple TV 4K):* image JPEG 960x540, about 120 ms per image (app 118 ms), 1.8 images/s at the default; arrow
  right or down moves the frame exactly by one tile (`focus_frame` x 361 of 1920 = 18.8 %), a click into the picture
  opens the tile hit, Esc goes back, Enter activates the focus. Badge top left in the fetched image, gone with
  `-remote-control-badge off`. Measurement series (`--measure`, load 75 to 118): JPEG 960 median 122 ms, continuous fetching
  7 to 8 images/s without 429 (access grant `manage`), `X-Image-Main-Thread-Ms` 52 to 69 ms per image; during playback with
  JPEG 1 image/s 0 main-thread stalls in 6 s.
- *iOS (iPhone 18 Pro Max):* image 440x956 (portrait), about 70 ms. No frame without an arrow (iOS has no focus); after
  the first arrow there is one. A click only hits where the app reports an element; a click into a gap does nothing.
- *`/cockpit/` from both apps:* CSP, `X-Frame-Options: DENY`, `no-referrer`, `no-store`; without or with a wrong token
  401; the page contains no token, with a token picture and arrows as above. The console there shows one 404 for
  `/cockpit/local/info` (the page queries the Mac part and recognizes app mode from that; harmless). tvOS sends
  `X-Content-Type-Options` twice.
- *Limit (until bb3da7b):* if the device is gone (simulator quit), the page keeps requesting about every 100 ms, without
  a pause in between (offen.md 1y). Fixed, see below.

**Since bb3da7b (26.11.2026, brief Engine 49):**
- *Backing off:* if a request fails at the network (`fetch` throws) or `cockpit.py` reports 502 (`app_unreachable`),
  the page asks again only after 1 s, 2 s, 5 s, then every 10 s, always just one probe at a time. The top shows "Device
  unreachable for … s · next attempt in … s (nth failure)"; when the device answers again, the
  hint disappears and polling runs as before. Checked in the browser with a mock of the app behind `cockpit.py`:
  loss at 7.25 s, requests afterwards at +1.1 s, +2.0 s, +5.1 s, +10.1 s; back after restarting the mock.
- *No more 404 for `local/info`:* the copy in the app sets `MODE = "app"` (`scripts/cockpit-page.py`) and
  does not query the Mac part.
- *`X-Content-Type-Options` once:* `HTTPConnection.sendMessage` adds it only if the answer does not already carry it
  (pages from `ControlPage.header`); test `nosniffOnce` on the wire.

## Limits per platform

- **iOS and tvOS: foreground only.** When going to the background (`scenePhase` background)
  the app pauses the service (`ControlHub.pauseControl`): listener closed, Bonjour record
  withdrawn, pending pairing discarded. It pauses the server path as well: SSE closed, last
  state via PUT; the server reports the device as unreachable. This runs in a
  background task so that the system does not freeze the app halfway. On returning
  (`scenePhase` active) `wakeUp()` restarts the service and re-announces Bonjour; the
  server path reconnects (with `Last-Event-ID`). Port, certificate and tokens stay the same.
  See "Server path".
- **iOS/tvOS from outside**: on real devices only the LAN path (HTTPS) is reachable. Loopback is only
  usable in the simulator or for clients on the same device. That is why LAN is the default there.
- **Local network**: iOS/tvOS ask for permission at the first start of the LAN listener
  (`NSLocalNetworkUsageDescription`, `NSBonjourServices`).
- **macOS**: the sandbox needs `com.apple.security.network.server`. Control does not depend on the
  window: it starts in the app's `init` and also runs without an open window.
- **Picture in picture** only on iOS and macOS (the device must support it; the iOS simulator does not), **Top Shelf** only on tvOS.
- **Screenshot**: the image shows the UI and, during playback, the last video frame shown
  at the place where the layer puts it (the system does not draw the AVSampleBufferDisplayLayer itself; the app
  inserts the frame from the engine and says so in the `hint`). If it is missing ("Video frame missing …"), the numbers from
  `diagnose` are there: size, transfer, rendered frames. Every image costs a drawing pass on the main thread
  (`main_thread_ms`; measurement series in docs/device-test.md, run AQ); the app rejects more than one image per second from a read access
  grant (see "Image rate per role").
- **Display mode** (`diagnose` under `display`, at start with `-diagnose` as `DIAGNOSE_DISPLAY`): resolution,
  measured frame rate of the output (`measured_hz`), `hdr_active`/`hdr_possible`, the display criteria set and on
  tvOS `switch_running`, `adjust_allowed` and `switches`. What tvOS does not expose publicly
  (`displayedHz`, `displayedRange`) is measured or derived from the EDR headroom (`offen.md`, Entschieden).
  Criteria: set exactly once per video format and kept until the end of playback (UI, cards and
  rebuilding the view do not touch them; cleared only when the playback view closes, delayed by 2 s).
  Plus `criteria_app` (the app wants criteria), `criteria_set` (set on the window, according to tvOS),
  `criteria_set_count`, `criteria_deleted_count`, `criteria_preference_calls` (including those without effect),
  `criteria_delete_scheduled`, `switch_system` and `events` (the last 20 events with time and reason,
  the same lines as `DISPLAY …` in the log: set, cleared, switch start/end, measured Hz 3 s
  after). If the criteria are missing after a switch without the app having cleared them, it sets them once more
  (reason "empty after the mode switch, not cleared by the app"). During a switch the app reads nothing from the screen
  (`screen_stale`: last state read) and the HUD reads no pixels. Simulator: `-display-switch-replay`.
- **Diagnostics overlay (HUD)**: `set_diagnostics_overlay` (`PATCH /api/v2/diagnostics/overlay`, `{"on": true}`) shows
  it at the top left during playback, only for this start (the Diagnostics setting stays). Likewise `-hud` and on
  tvOS a long press of Play/Pause. The answer and `diagnose` under `hud` carry the same numbers:
  `output_hz_measured` (CADisplayLink, median over 1 s), `display_mode`/`display_max_frames_s` (system value),
  `criteria_set`/`switch_running`/`adjust_allowed` (tvOS), `hdmi_readable: false`, `content_frames_s` (stream),
  `renderer_discarded`, `renderer_discarded_frames_s`, `renderer_damaged`, `renderer_delay_s` (counters of the
  video renderer, AVVideoPerformanceMetrics, since the start of the measurement: discarded is the decisive number),
  `renderer_accepted`/`renderer_accepted_frames_s` (total minus discarded; runs ahead of the display, on the device
  26.9/s at 23.98 Hz, so not a measure of frames shown; rate over 5 s), `due_frames_s` (distinct PTS of the visibly enqueued frames between two points in time of the
  timebase, per second), `consumed_frames_s` (visibly enqueued minus not yet due at the timebase, per
  second), on tvOS only with `-hud-pixel`: `shown_frames_s` (changes of the displayed frame at the display layer, IOSurface and checksum, sampled per
  display tick; `shown_lower_bound` when ticks are missing; `shown_aliasing` when the tick is close to the
  content rate: at 24 Hz output exactly one frame falls on each tick, and the pixel value then counts too few; `ticks_s`), `late_queued`, `missing_derived`,
  `smoothing`/`smoothing_target_rate`, `dynamic_range_frame`, `edr_current`, `picture_format`, `size`, `audio_format`, `audio_decoder`,
  `offset_ms`, `lead_s`. The values fill only while the HUD is visible during playback (the measurement
  runs only then). Presentation and sources: docs/device-test.md run S.
- **Control bar**: during playback `get_view` reports the element `control_bar_visible` (yes/no, details
  "hides in … s" or why it stays). `navigate` with `reveal: ["controls"]` counts as input.
