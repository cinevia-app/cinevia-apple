# Tool reference

Generated from the catalog with `swift run control-tool reference`. Do not edit by hand.

| Tool | Tier | Role | REST | Title |
|---|---|---|---|---|
| `get_state` | read | read | `GET /api/v2/state` | Get playback state |
| `start_playback` | interaction | control | `POST /api/v2/playback` | Start playback |
| `control_playback` | interaction | control | `POST /api/v2/commands` | Control playback |
| `set_speed` | interaction | control | `POST /api/v2/speed` | Set speed |
| `select_audio_track` | interaction | control | `POST /api/v2/audio-track` | Select audio track |
| `select_angle` | interaction | control | `PUT /api/v2/angle` | Select angle |
| `press_key` | interaction | control | `POST /api/v2/key` | Press key |
| `select_subtitles` | interaction | control | `POST /api/v2/subtitles` | Select subtitles |
| `get_smoothing` | read | read | `GET /api/v2/smoothing` | Get motion smoothing |
| `set_smoothing` | interaction | control | `POST /api/v2/smoothing` | Set motion smoothing |
| `toggle_smoothing` | interaction | control | `POST /api/v2/smoothing/toggle` | Compare smoothing A/B |
| `list_tracks` | read | read | `GET /api/v2/tracks` | List tracks |
| `list_chapters` | read | read | `GET /api/v2/chapters` | List chapters |
| `get_queue` | read | read | `GET /api/v2/queue` | Get queue |
| `diagnose` | read | read | `GET /api/v2/diagnostics` | Get engine diagnostics |
| `help` | read | read | `GET /api/v2/help` | Help: how something is done with Cinevia |
| `get_view` | read | read | `GET /api/v2/view` | Read view |
| `move_focus` | interaction | control | `POST /api/v2/view/focus` | Move focus |
| `navigate` | interaction | control | `POST /api/v2/view` | Guide view |
| `get_age_rating` | read | read | `GET /api/v2/age-rating` | Read age rating |
| `set_age_rating` | interaction | manage | `PUT /api/v2/age-rating` | Set age rating |
| `list_profiles` | read | read | `GET /api/v2/profile` | List profiles |
| `select_profile` | interaction | control | `PUT /api/v2/profile` | Select profile |
| `list_unavailable` | read | read | `GET /api/v2/unavailable` | List unplayable titles |
| `get_connection` | read | read | `GET /api/v2/connection` | Read connection to the server |
| `get_server_status` | read | read | `GET /api/v2/server/status` | Read server status |
| `get_server_update` | read | read | `GET /api/v2/server/update` | Read server update |
| `install_server_update` | destructive | manage | `POST /api/v2/server/update/install` | Install server update |
| `get_update_channel` | read | read | `GET /api/v2/update/channel` | Read the server's update channel |
| `set_update_channel` | interaction | control | `PATCH /api/v2/update/channel` | Set fingerprint for the update channel |
| `set_backup` | interaction | control | `PATCH /api/v2/server/backup` | Set daily backup |
| `list_sources` | read | read | `GET /api/v2/server/sources` | List the server's sources |
| `get_source_findings` | read | read | `GET /api/v2/server/sources/findings` | Read findings of a source |
| `get_watchlist` | read | read | `GET /api/v2/watchlist` | Read watchlist |
| `set_watchlist` | interaction | control | `PUT /api/v2/watchlist` | Set watchlist |
| `change_matching` | interaction | control | `PUT /api/v2/matching` | Change matching |
| `list_jobs` | read | read | `GET /api/v2/jobs` | List jobs |
| `create_job` | interaction | control | `POST /api/v2/jobs` | Create job |
| `create_jobs` | interaction | control | `POST /api/v2/jobs/batch` | Create jobs (batch) |
| `list_pending_transcodes` | read | read | `GET /api/v2/pending-transcodes` | List DVDs to transcode |
| `enqueue_dvds` | interaction | control | `POST /api/v2/jobs/enqueue` | Enqueue all DVDs |
| `jobs_overview` | read | read | `GET /api/v2/transcoder/overview` | Read job queue |
| `get_transcoder_settings` | read | read | `GET /api/v2/transcoder/settings` | Read transcoder settings |
| `set_transcoder_settings` | interaction | control | `PATCH /api/v2/transcoder/settings` | Set transcoder settings |
| `cancel_job` | interaction | control | `DELETE /api/v2/jobs/{job_id}` | Cancel job |
| `retry_job` | interaction | control | `POST /api/v2/jobs/{job_id}/retry` | Retry job |
| `get_next_episode` | read | read | `GET /api/v2/playback/next-episode` | Read next episode |
| `control_next_episode` | interaction | control | `POST /api/v2/playback/next-episode` | Control next episode |
| `get_display_matching` | read | read | `GET /api/v2/display/matching` | Read display matching |
| `handle_setup_notice` | interaction | control | `POST /api/v2/setup/notice` | Handle setup notice |
| `set_library_filter` | interaction | control | `PATCH /api/v2/library/filter` | Filter library |
| `screenshot` | read | read | `GET /api/v2/screenshot` | Screenshot |
| `get_top_shelf` | read | read | `GET /api/v2/top-shelf` | Read Top Shelf |
| `get_sleep_timer` | read | read | `GET /api/v2/sleep-timer` | Read sleep timer |
| `set_diagnostics_overlay` | interaction | control | `PATCH /api/v2/diagnostics/overlay` | Switch diagnostics overlay |
| `get_frame_edges` | read | read | `GET /api/v2/frame-edges` | Read frame edges |
| `set_frame_edges` | interaction | control | `PATCH /api/v2/frame-edges` | Set frame edge check |
| `export_diagnostics` | interaction | control | `POST /api/v2/diagnostics/export` | Export diagnostics |
| `set_sleep_timer` | interaction | control | `POST /api/v2/sleep-timer` | Set sleep timer |
| `get_picture_in_picture` | read | read | `GET /api/v2/picture-in-picture` | Read picture in picture |
| `set_picture_in_picture` | interaction | control | `PATCH /api/v2/picture-in-picture` | Set picture in picture |
| `get_subtitle_style` | read | read | `GET /api/v2/subtitles/style` | Read subtitle style |
| `set_subtitle_style` | interaction | control | `PATCH /api/v2/subtitles/style` | Set subtitle style |
| `get_offset` | read | read | `GET /api/v2/playback/offset` | Read offset |
| `set_offset` | interaction | control | `PATCH /api/v2/playback/offset` | Set offset |
| `get_view_image` | read | read | `GET /api/v2/view/image` | Image of the view |
| `open_link` | interaction | control | `POST /api/v2/link` | Open deep link |
| `search` | read | read | `GET /api/v2/search` | Search |
| `list_servers` | read | read | `GET /api/v2/server` | List servers |
| `connect_server` | interaction | manage | `POST /api/v2/server` | Connect to server |
| `pair_server` | interaction | manage | `POST /api/v2/server/pairing` | Pair with server |
| `switch_server` | interaction | manage | `POST /api/v2/server/switch` | Switch to another paired server |
| `preview_server_removal` | read | manage | `GET /api/v2/server/removal` | Preview removing a server |
| `forget_server` | destructive | manage | `DELETE /api/v2/server` | Forget server |
| `get_device_info` | read | read | `GET /api/v2/device` | Device and app |
| `get_settings` | read | read | `GET /api/v2/settings` | Get settings |
| `set_setting` | interaction | manage | `PATCH /api/v2/settings` | Set setting |
| `clear_recent` | destructive | manage | `DELETE /api/v2/recent` | Clear history |
| `get_log` | read | read | `GET /api/v2/log` | Get log |
| `list_access_grants` | read | manage | `GET /api/v2/access-grants` | List access grants |
| `set_access_role` | interaction | manage | `PATCH /api/v2/access-grants/{id}` | Set role of an access grant |
| `revoke_access` | destructive | manage | `DELETE /api/v2/access-grants/{id}` | Revoke access grant |
| `renew_token` | interaction | read | `POST /api/v2/tokens/renew` | Renew own token |
| `get_pairing` | read | manage | `GET /api/v2/pairing` | Get pending pairing |
| `cancel_pairing` | interaction | manage | `DELETE /api/v2/pairing` | Cancel pending pairing |

## get_state

What is playing: status (empty, loading, playing, paused, finished, error), position and duration in seconds, selected audio track. Same shape as PlaybackState in the media library protocol; the text also names the app's own audio path when Dolby Digital is decoded by the app (app.audio_pcm, -audio-pcm; details under ton_pcm in diagnose).

- Tier `read`, role `read`, REST `GET /api/v2/state`
- Output: `audio_track`, `duration`, `file_id`, `message`, `position`, `status`, `subtitle_track`, `time`, `title_id`, `volume`

## start_playback

Starts exactly one source: address (file, http(s) URL, .mpls or Blu-ray folder, via HTTP with a trailing /), title_id (title from the connected server, see search) or playlist (several addresses one after another). Returns when the source is open. If the server is not (yet) reachable for title_id, e.g. right after the app started, it waits up to 20 s and otherwise answers 503 server_not_connected with Retry-After.

- Tier `interaction`, role `control`, REST `POST /api/v2/playback`
- Input:
  - `address`: string – File path, file://, http(s)://, .mpls or Blu-ray folder
  - `audio_language`: string – Preferred audio language (de, deu, ger, en-US …) when audio_track is missing
  - `audio_track`: integer – Audio track (number from list_tracks)
  - `autoplay`: boolean – Play right away (default true), otherwise open paused
  - `file_id`: string – A specific version of the title, otherwise the app negotiates
  - `playlist`: array – Addresses, played one after another
  - `position`: number – Start position in seconds, default 0
  - `title_id`: string – Title id from the server (from search)
- Output: `audio_track`, `duration`, `file_id`, `message`, `position`, `status`, `subtitle_track`, `time`, `title_id`, `volume`

## control_playback

A control command as on the server (POST /devices/{id}/commands), in the protocol's form: command pause, next (play), stop (close), jump (position), relative (seconds, seek), chapters (chapters), audio_track (track), subtitles (track, without = off), volume (value 0..1). Returns receipt and new state.

- Tier `interaction`, role `control`, REST `POST /api/v2/commands`
- Input:
  - `chapters`: integer – With chapters: number (1-based, see list_chapters)
  - `command` (required): string (pause, next, stop, jump, relative, chapters, audio_track, subtitles, volume) – pause, next, stop, jump (position), relative (seconds), chapters (chapters), audio_track (track), subtitles (track, without = off), volume (value)
  - `position`: number – With jump: target in seconds
  - `seconds`: number – With relative: forward (+) or back (-)
  - `track`: ["integer","null"] – With audio_track/subtitles: track number from list_tracks; with subtitles without track (or null) off
  - `value`: number – With volume: 0 to 1
- Output: `receipt`, `state`

## set_speed

Playback rate from 0.75 to 2 (1 = normal), the pitch stays (time stretching of the audio renderer). Applies until the next change, also after pause and seeking; the user interface offers 0.75, 1, 1.25, 1.5, 1.75 and 2.

- Tier `interaction`, role `control`, REST `POST /api/v2/speed`
- Input:
  - `rate` (required): number – 0.75 to 2
- Output: `rate`, `state`

## select_audio_track

Selects an audio track by number (list_tracks) or language (de, deu, ger, en-US …; the first playable one, default track first). Playable are AC-3, E-AC-3, AAC, LPCM, DTS (core) and TrueHD with AC-3 core; other tracks: error not_supported.

- Tier `interaction`, role `control`, REST `POST /api/v2/audio-track`
- Input:
  - `language`: string – Language code
  - `track`: integer – Number from list_tracks
- Output: `state`, `track`

## select_angle

Angle of the current playback (Blu-ray with angles in the PlayItem, DVD with an angle block): without angle only read, with angle (from 1) switch; playback continues at the same position (tracks and chapters stay). Playback always starts with angle 1. Without playback 409 nothing_playing, with a single angle 409 no_angles, out of range 400 invalid_request. Returns angle, angle_count and error (last switch).

- Tier `interaction`, role `control`, REST `PUT /api/v2/angle`
- Input:
  - `angle`: integer – Angle from 1; omit: only read
- Output: `angle`, `angle_count`, `error`

## press_key

A playback key as on the keyboard of the Mac or iPad (Playback menu): space (pause/play), left/right (seek step app.seek_step), up/down (volume in tenths), f (full screen, Mac only), escape (close list, leave full screen, then end playback), s (next subtitle track or off), a (next audio track), i (diagnostics HUD for this launch). Only during playback (409 nothing_playing); on the Mac f and escape also without (full screen of the window; escape without full screen 409). tvOS (since build 12): space, left, right, i as above; escape like the Menu button (card, list, end playback, otherwise one step back, also without playback); up, down, f, s, a 409 not_supported. Returns key, effect and the state afterwards (volume, audio_track, subtitle_track, fullscreen, hud).

- Tier `interaction`, role `control`, REST `POST /api/v2/key`
- Input:
  - `key` (required): string (space, left, right, up, down, f, escape, s, a, i) – Key
- Output: `effect`, `key`

## select_subtitles

Selects subtitles by number or language, or turns them off (without track and language, or off: true). Text subtitles (SRT, ASS as text) are shown; image subtitles (PGS) only when list_tracks lists them as playable, otherwise error not_supported. Subtitle files next to the movie (source file, track from 10001) are fetched from the server when selected. By language: default track first, then not forced ones, tracks of the file before subtitle files.

- Tier `interaction`, role `control`, REST `POST /api/v2/subtitles`
- Input:
  - `language`: string – Language code
  - `off`: boolean – Subtitles off
  - `track`: integer – Number from list_tracks
- Output: `state`, `track`

## get_smoothing

Motion smoothing (intermediate frames to 50/59.94 fps): request (default automatic), the mode chosen for the current playback with reason, the mode really active, idle after a fallback, the modes available on this device and the smoothing probe (ms per frame pair per mode and 1080p/2160p).

- Tier `read`, role `read`, REST `GET /api/v2/smoothing`
- Output: `active`, `automatic`, `available`, `idle`, `mode`, `power`, `power_saving`, `probe`, `probe_device`, `probe_running`, `probe_system`, `problem`, `reason`, `selected`

## set_smoothing

Expert choice (in the app under Diagnostics): automatic (default; the app chooses per playback by device, smoothing probe and source), off, low_latency (VideoToolbox intermediate frames with little delay) or high_quality (frame rate conversion, not on tvOS). A change during playback restarts at the current position if the mode changes. Unavailable modes: error not_supported (see get_smoothing.available).

- Tier `interaction`, role `control`, REST `POST /api/v2/smoothing`
- Input:
  - `mode` (required): string (automatic, off, low_latency, high_quality)
- Output: `active`, `automatic`, `available`, `idle`, `mode`, `power`, `power_saving`, `probe`, `probe_device`, `probe_running`, `probe_system`, `problem`, `reason`, `selected`

## toggle_smoothing

Test builds only (Debug, Release test), for visual checks: during playback turns the intermediate frames off or on again, without restart and without switching the display (source frames at their time, like idle), and shows state and numbers over the picture for 3 s. The same as key G (Mac, iPad with keyboard), triple tap (iPad, iPhone) and holding Play/Pause 2 s (Apple TV). Applies to the current file, also across seeking; the next open starts with intermediate frames. Answer: off, mode, working_size, processor_ms (moving) and processor_ms_mean, output_fps, source_fps, idle, problem, switch_count, overlay. Without playback nothing_playing, without running smoothing not_possible, in release builds test_mode_only.

- Tier `interaction`, role `control`, REST `POST /api/v2/smoothing/toggle`
- Output: `idle`, `mode`, `off`, `output_fps`, `overlay`, `problem`, `processor_ms`, `processor_ms_mean`, `source_fps`, `switch_count`, `working_size`

## list_tracks

Video, audio and subtitle tracks of the open source with number, codec, language, whether playable and whether selected.

- Tier `read`, role `read`, REST `GET /api/v2/tracks`
- Output: `tracks`

## list_chapters

Chapters of the open source (number 1-based, start and end in seconds). Jump with control_playback command chapters.

- Tier `read`, role `read`, REST `GET /api/v2/chapters`
- Output: `chapters`

## get_queue

Addresses still coming after the current source (from start_playback with playlist).

- Tier `read`, role `read`, REST `GET /api/v2/queue`
- Output: `entries`

## diagnose

Numbers of the playback engine (keys as the engine and app report them, a few still German): state, time, rate, enqueued and dropped frames, renderer status, displayed pixel format, color information, read accesses. Under display the active display mode: resolution, measured output frame rate (measured_hz), HDR active (hdr_active, EDR headroom), the display criteria set (criteria: frame_rate, dynamic_range), on tvOS whether a switch is running (switch_running), whether adjusting is allowed (adjust_allowed) and the number of switches (switches). Under ui the fluidity of scrolling the library (CADisplayLink): missed ticks per second, longest hitch in ms, hitch time in ms/s, total since launch and last for the last scroll. Under ton_pcm the app's own audio path for Dolby Digital: active (applies to the next open), source (setting, launch_argument, environment, off), setting, launch_argument, environment; audioFormat names what is playing. Under cadence the numbers on judder: display_hz, content_frames_s, output_frames_s (50 after deinterlacing, target rate of smoothing), target_hz, display_follows_output (match frame rate follows the current output rate, also after smoothing was toggled during playback), discarded_frames_s, spread_ms, muster (ticks per frame), interlaced and interlacing_method; the HUD measures the cadence (set_diagnostics_overlay on), otherwise measurement off. Under frame_rate_adjust setting, target_hz, reason and whether the display is a multiple (matches). Under playback_start per open and seek: ready_ms, resume[] with converter_ms, setup_ms and converter_parallel (the converter was set up next to the buffer), seek_ms, reserve_ms, first_frame_ms, play_ms, shown_ms and with smoothing interpolated_frame_shown_ms and startup; the last one also as smoothing_numbers.start; prewarmed: processor configurations the detail page prewarmed for the versions, with duration. Under smoothing_numbers (as long as smoothing is requested; after turning it off the last numbers with converter_active false) the cut detection: cuts_detected, brightness_jumps, overrun, interpolated, repeated (output frames showing the old frame at a cut instead of a blend), last_cut_s, signature_us and signature_us_max (compute time per frame), latency limit (skipped_pairs and skipped_frames, catch_up_phases, processor_ms_mean/_max/_estimate, latency_ms_mean, lead_ms_last/_min), history (per 10 s: pairs, interpolated, skipped, processor_ms, latency_ms, signature_us, lead_ms_min, queues waiting_pairs and waiting_output, memory_mb), plus safety_net: mode (disable or report), verdict (startup, observed, would_disable, disabled), messages, renderer_discarded and renderer_counter (the measure: frames dropped by the renderer), startup_reason, too_late_in_startup (not scored), window_too_late and window_output, pipeline latency when enqueuing (pipeline_late_queued, pipeline_late_over_one_frame, pipeline_lateness_ms_mean/_max, pipeline_lead_ms_mean/_min), highest_share, limits (limit_too_late, limit_share) and reason; under interlaced the numbers of deinterlacing. Under memory.ranges the process memory per region, also without smoothing: footprint_mb, intern_mb, compressed_mb, graphics_mb, media_mb, neural_mb, purgeable_mb (non-volatile: counts in the footprint, but partly already lies in intern_mb or graphics_mb, do not add), purgeable_volatile_mb (does not count) and regions by tag (malloc, iosurface, ioaccelerator, coremedia, ...) with mb (dirty) and resident_mb; with smoothing the same under smoothing_numbers.memory.ranges, there with halter, pools (live surfaces, free, new) and pools_purged. audioProblem says why playback runs without sound (responding_not: output device without IO cycle even after reselecting; stopped_repeated: clock stood three times), audioDeviceChecks the last checks of the output device (cause: finding, device, samples in the window, duration). audioOff says that playback runs without sound (text of the reason, in test mode "Audio off (test mode)"); ton_aus the test mode without sound (Debug and Release test only, -ton off or app.audio_off): test_mode, source (launch_argument, setting, environment for ENGINE_TON_AUS=1, off), text. Under listening_test (run AM) the audio path (dts_kern, dolby_system, dolby_self, system), underruns, late, purged, discarded, jumps, interventions of the last 60 s per kind, calm_s since start or jump, check per item (null: not a quiet minute yet) and numbers_good. For troubleshooting without a screen.

- Tier `read`, role `read`, REST `GET /api/v2/diagnostics`
- Output: `display`, `duration`, `state`, `time`

## help

Answers questions about Cinevia from texts inside the app, without internet: app, pairing, playback, picture, sound, subtitles, profiles, watching away from home, server setup and operation, discs, files, privacy, error messages. question searches (best in the user's own words); topic returns one topic; without both it lists the sections. Look here before answering a question about Cinevia instead of answering from memory. Changes nothing.

- Tier `read`, role `read`, REST `GET /api/v2/help`
- Input:
  - `language`: string (en, de) – Language of the answer
  - `question`: string – The question, in English or German
  - `topic`: string – A topic or section, also one named in an earlier answer
- Output: `language`, `text`, `topic`

## get_view

Which screen is shown, what is revealed and which elements exist (with ids for navigate). Numbers instead of an image.

- Tier `read`, role `read`, REST `GET /api/v2/view`
- Output: `elements`, `focus`, `focus_frame`, `height`, `hint`, `more`, `path`, `revealed`, `screen`, `search`, `selection`, `title`, `width`, `window_height`, `window_width`

## move_focus

Moves the focus by one element to the left, right, up or down: the replacement for the arrows of the remote (since build 12). tvOS: the neighbor of the focused element among the focusable elements of the focus engine, then a focus request; Mac and iPad: the neighbor by the frames of the elements (get_view frame), otherwise by the order of the elements. The answer says honestly whether the focus arrived: direction, before, focus, moved, method (focus_engine, focus_request, frames, order), focus_frame and hint. These are not real keys of the remote (those only exist from outside).

- Tier `interaction`, role `control`, REST `POST /api/v2/view/focus`
- Input:
  - `direction` (required): string (left, right, up, down) – Direction
- Output: `before`, `direction`, `focus`, `focus_frame`, `hint`, `method`, `moved`

## navigate

Guides the user interface like a human. In this order: screen (selection, server = server choice and connecting, library, playback, settings, control, jobs, not_playable, damaged = files with unreadable places, performance = performance check with results and playback log (performance_start runs it, about a minute; performance_report:<id> shows an earlier check; performance_export opens the export, there performance_scope:shown/checks/playbacks/all and performance_anonymous; on Apple TV performance_export_link is the address of the files in the home network, open as long as the page), server_state = Settings > Server status with sources and links (source_links:<id> expands them), server_choice = paired servers with traffic light, switching and removing, back = one step back), title_id (open a title of the server), address (address field), search (library), reveal/hide (controls, tracks, chapters, scenes, sound), load_more (next page), select (highlight element), focus (tvOS: set focus), activate (like a click). Ids from get_view. Returns the new view.

- Tier `interaction`, role `control`, REST `POST /api/v2/view`
- Input:
  - `activate`: string – Element id from get_view
  - `address`: string – Text for the address field of the start screen
  - `focus`: string – Focus element id (tvOS: focus engine)
  - `hide`: array
  - `load_more`: boolean – Load the next page of the library
  - `reveal`: array
  - `screen`: string (selection, server, library, playback, settings, control, jobs, not_playable, damaged, performance, server_state, server_choice, back)
  - `scroll`: number – Scroll the library grid evenly (measurement; Mac, iPhone, iPad): points per second, negative upwards, 0 stops. Returns at once; end in diagnose library_last.scroll
  - `scroll_seconds`: number – How long to scroll (default 10, at most 120)
  - `search`: string – Search text of the library, empty = all
  - `select`: string – Highlight element id without activating it
  - `title_id`: string – Open a title of the server (from get_view, search or the library)
- Output: `elements`, `focus`, `focus_frame`, `height`, `hint`, `more`, `path`, `revealed`, `screen`, `search`, `selection`, `title`, `width`, `window_height`, `window_width`

## get_age_rating

Parental control of the app (fields as produced by the app): level (highest FSK 0, 6, 12, 16, 18; null = off), show_without_fsk (show titles without a known FSK), pin_set, metadata (server knows FSK), with_fsk and free (titles of the server with FSK, or up to the limit), hidden (library entries), unlocked (titles unlocked with the PIN in this launch), pin_locked_s after failed attempts, profile_fsk and profile (limit of the active profile). Titles above the limit are hidden in all lists and the Top Shelf and locked when opened directly.

- Tier `read`, role `read`, REST `GET /api/v2/age-rating`
- Output: `free`, `hidden`, `level`, `message`, `metadata`, `pin_locked_s`, `pin_set`, `show_without_fsk`, `unlocked`, `with_fsk`

## set_age_rating

Changes parental control, always with pin (once one is set): level (0, 6, 12, 16, 18), off (true turns it off and deletes the PIN), show_unrated, new_pin (4 to 8 digits; required for the first limit). With title_id instead: unlock this locked title for this launch. Wrong PIN 403 wrong_pin, after 5 failed attempts 429 pin_locked (60 s, then doubled), without PIN 400 pin_required. The values cannot be changed with set_setting. Returns the state as get_age_rating.

- Tier `interaction`, role `manage`, REST `PUT /api/v2/age-rating`
- Input:
  - `level`: integer – Highest FSK level: 0, 6, 12, 16 or 18
  - `new_pin`: string – New PIN, 4 to 8 digits
  - `off`: boolean – Turn the age rating off (deletes the PIN)
  - `pin`: string – PIN of the age rating
  - `show_unrated`: boolean – Show titles without a known FSK
  - `title_id`: string – Unlock a locked title for this launch
- Output: `level`, `pin_set`, `show_without_fsk`, `unlocked`

## list_profiles

Profiles on the server (GET /profile, active one from GET /me), fields as produced by the app: snapshot (present, not_supported = server without profiles, unknown, failure), profile[] with profile_id, name, color, symbol, fsk (age rating of the profile, takes precedence over the device's), show_without_fsk, pin (switching needs the PIN), standard, active; plus active (profile of this device), card (profile choice "Who's watching?" open), selected (chosen in this launch), switch (number of switches). Reloads.

- Tier `read`, role `read`, REST `GET /api/v2/profile`
- Output: `active`, `card`, `profile`, `selected`, `snapshot`

## select_profile

Selects the profile of this device (PATCH /me with profile_id): afterwards continue watching, watchlist and offset come from the server for this profile, and the profile's age rating applies. A profile with a PIN needs pin (the server checks: 403 wrong_pin, after 5 failed attempts 429 pin_locked). Without profile_id and with show_card true: show the "Who's watching?" card. Server without profiles 409 no_profiles, unknown profile 404. Returns the state as list_profiles.

- Tier `interaction`, role `control`, REST `PUT /api/v2/profile`
- Input:
  - `pin`: string – PIN of the profile, if it has one
  - `profile_id`: string – Profile, e.g. pro-2
  - `show_card`: boolean – Show the "Who's watching?" card instead of selecting
- Output: `active`, `profile`, `snapshot`

## list_unavailable

Titles the server cannot play right now (GET /titles?available=false), like Settings > Not playable, fields as produced by the app: snapshot (unknown, present, failure), count (total according to the server), filter (false: the server does not know ?available=, then only the unavailable ones of the first page), per_reason (count per available_reason of the loaded ones), items (title_id, title, year, reason: disc_image_missing = image moved, progress and watchlist stay; being_copied = copy running, try again later; source_unreachable = mount gone; text as on screen), further (next page with navigate activate not_playable_more), hidden (age rating). Playing such a title: 409 title_unavailable with the reason. Reloads.

- Tier `read`, role `read`, REST `GET /api/v2/unavailable`
- Output: `count`, `filter`, `further`, `hidden`, `items`, `message`, `per_reason`, `snapshot`

## get_connection

Server gone and back, fields as produced by the app: state (connected; separated = the last request failed, the library shows the last state with the bar "Server not reachable, trying again"; check = probe running), server, probe (probe path: /health without token, servers without that endpoint /server; probe_path unknown, health, server; samples_per_path), last_error, seit, next_attempt and next_attempt_in (seconds; intervals 2, 4, 8, 16, 32, 60 s, then every 60 s), attempts (probes since the disconnect), rejected (requests rejected without network: no loops), interruptions, return and last_duration of the last one, progress_pending and progress_reported_late (progress reports sent after the return), playback (engine: connecting, attempts, reconnected, gave_up after 60 s), motion (file on the server in motion, 503 file_moving: waiting, file, responses, next_attempt_in, deadline 300 s, per outcome next = the same id delivers again, mode = 404 afterwards and back to the library, gave_up; paths per fetch: stream, content, subtitles, chapters), restart (announcement of the server, event server.restart_announced: state none, announced = notice "Server restarts in n s" above playback and library, running = server restarting, playback keeps the position and reconnects; in_seconds, scheduled_at, version, reason, announced/cancelled/again_present as counters, last_duration, strom = where the events come from: device, own, off), deprecation (Deprecation header of the server per method and path: old names, count). check true: probe at once (disconnected: instead of on schedule; connected: a failing probe reports the disconnect).

- Tier `read`, role `read`, REST `GET /api/v2/connection`
- Input:
  - `check`: boolean – Probe at once (GET /health or GET /server)
- Output: `attempts`, `interruptions`, `last_error`, `next_attempt`, `next_attempt_in`, `playback`, `progress_pending`, `rejected`, `since`, `state`

## get_server_status

Like Settings > Server status (GET /server), fields as produced by the app: snapshot, name, version and software of the server, protocol, traffic_light of the load (ruhig, loaded from iowait 20 % or load per core 1, overloaded from iowait 40 %, load per core 2 or catalog 3 s; unknown without load) with traffic_light_reason, last (load as text) and last_values (loadavg, cores, iowait_percent, catalog_ms, stream_running), app_version, backup (snapshot: present, no_access without the manage right, not_supported; daily HH:MM or null, last = time and folder since the start, next, origin, restored, may_change), update (like get_server_update, without reloading), setup (open/done, if the server reports it), status and reasons from GET /health (per reason code and text like the notice on the page: space_low, backup_space_low, restart_after_crash, converter_without_tool; missing on older servers), capabilities: what the page offers of the newer operations (per: findings, update, sources_runtime, setup, angle, match_reason each true/false; origin: list if the server names them in extensions or capabilities, reference_version for cinevia-server and the sample server from 0.3.0 without a list, older, unknown; aus_404: offered, but answered by the server with 404 path_unknown and hidden since). Reloads.

- Tier `read`, role `read`, REST `GET /api/v2/server/status`
- Output: `app_version`, `backup`, `capabilities`, `last`, `protocol`, `snapshot`, `traffic_light`, `traffic_light_reason`, `version`

## get_server_update

Like Settings > Server status > Update, fields as produced by the app: snapshot (present, no_access without the manage right, not_supported for servers without self-update according to get_server_status capabilities, then without a request to the server), available_according_to_server (update_available from GET /server, for every access grant), with manage from GET /update: version (running), channel (null = off), last_checked, state (none, available, running, done, failed), available (version, date, hint), step (load, check, wait, announcement, install, restart) with percent, reason with reason_text, detail, mode (automatic, self, manual), restart_needed, waiting_until, restart_at, hint (command for the operator), text; may_install, tracked (the page reads the progress every 2 s), restart_waiting (server gone during the restart), stream_confirmation; setup_address, if the server reports setup open (web setup). check_now true: first POST /update/review (read the release list now instead of in the night window). Reloads.

- Tier `read`, role `read`, REST `GET /api/v2/server/update`
- Input:
  - `check_now`: boolean – Have the release list read now (manage right)
- Output: `available`, `available_according_to_server`, `may_install`, `snapshot`, `state`, `version`

## install_server_update

Installs the offered version (POST /update/install, manage right of the app's access grant), like "Install …" on the server page after the confirmation. version must be the offered one (get_server_update, available.version) and counts as the confirmation; otherwise 409 version_mismatch, without an offer 409 no_update (also on the sample server without a channel), without manage 403 no_permission. The server answers at once (state running); get_server_update shows the progress (step, percent, after the restart done with the new version or failed with reason). With mode automatic the server restarts and is briefly unreachable.

- Tier `destructive`, role `manage`, REST `POST /api/v2/server/update/install`
- Input:
  - `ignore_streams`: boolean – Do not wait for running playbacks to end (like "Install despite running playback" after the confirmation): the server announces the restart to all viewers 30 s before. Without: the server waits up to 10 minutes (step wait, waiting_until), then failed with reason stream_running, or at once 409 stream_running
  - `version` (required): string – Offered version (confirmation)
- Output: `may_install`, `snapshot`, `state`

## get_update_channel

Update channel of the paired server as seen by the app, fields as produced by the app. Nothing is built into the app: default and fingerprint_fixed are null; fingerprint (SPKI SHA-256, Base64) and fingerprint_source (isSet = via set_update_channel on this device; missing). With a paired server and the manage right: snapshot (da, no_access, not_supported, no_server), server_channel (channel of the server, null = off), channel_is_default (the channel is an https address), server_channel_project (GitLab project in the channel, only a hint), channel_trust (kind, source, fingerprint of the server), zertifikat (what the channel presents: computer, port, fingerprint, self_signed, system_trusted, trusted, valid_until; GET /update/channel/certificate) and matches (does it present the app's fingerprint; null without fingerprint), otherwise certificate_error.

- Tier `read`, role `read`, REST `GET /api/v2/update/channel`
- Output: `default`, `fingerprint`, `fingerprint_source`, `snapshot`

## set_update_channel

Set (fingerprint) or remove (reset) the fingerprint for the server's channel (SPKI SHA-256, Base64, 44 characters) on this device; invalid: 400. confirm_on_server true stores it on the paired server as trust for its channel (PUT /update/channel/trust, manage right): only for an https channel (otherwise 409 channel_not_default) and if its certificate presents exactly this key (otherwise 409 channel_fingerprint_mismatch from the server); without fingerprint 409 fingerprint_missing, without channel 409 no_update. Answer like get_update_channel.

- Tier `interaction`, role `control`, REST `PATCH /api/v2/update/channel`
- Input:
  - `confirm_on_server`: boolean – Store on the server as channel trust (manage right)
  - `fingerprint`: string – SPKI SHA-256, Base64
  - `reset`: boolean – Remove the fingerprint that was set
- Output: `default`, `fingerprint_source`, `snapshot`

## set_backup

Daily backup of the server (PATCH /settings backup_daily, manage right of the app's access grant): time "HH:MM" (local time of the server, e.g. 03:30) turns it on, off true turns it off. Invalid time: 400 with the server message time_format; without manage 403. Returns the backup as get_server_status (fields as produced by the app).

- Tier `interaction`, role `control`, REST `PATCH /api/v2/server/backup`
- Input:
  - `off`: boolean – Turn the daily backup off
  - `time`: string – HH:MM, local time of the server
- Output: `daily`, `last`, `may_change`, `restored`, `snapshot`

## list_sources

Like Settings > Server status > Sources (GET /sources, per source GET /sources/{id}), fields as produced by the app: snapshot, may_cleanup (maintain right), items (id, name, kind, reachable, files, last_scanned, root only with maintain/manage, links = symbolic links of the source with path, target only with maintain/manage, kind folder/file, tracked, reason outside/locked/foreign_owner/loop/target_missing, text; plus links_text, links_not_followed, links_open, only if the server names links; unreadable and not_readable_text = files the server may not read (permissions), only if there are any; navigate activate source_links:<id> expands and collapses them on screen; orphaned_sidecars = count, orphaned = path and title with in_catalog and attached). preview true: for each source with orphaned sidecars the cleanup as a preview (POST /sources/{id}/cleanup?probe=1, changes nothing): cleanup (probe, target, moved, title_removed, remains, text). Running it is only possible on screen after confirmation. Per source also scan (job_id, status waiting/running/done/error, message_code, progress, text), if "Scan now" ran on screen (maintain right, may_import; 409 scan_running takes over the running one; via the control API only a preview: activate source_scan:<id> gives 409 confirmation_required), and files_list (filter, items with path, size, media_kind, file_ids, sidecar, available_reason, text, warning; more), if the files of the source are open (manage right, may_files; navigate activate source_content:<id>, source_filter:<id> switches all/no_sidecar/orphaned/video/discImage, source_more:<id>). Reloads.

- Tier `read`, role `read`, REST `GET /api/v2/server/sources`
- Input:
  - `preview`: boolean – Cleanup as a preview per source with orphaned sidecars
- Output: `items`, `may_cleanup`, `snapshot`

## get_source_findings

Like Settings > Server status > Sources > Show findings (GET /sources/{id}/findings, manage right; server from 51709bd), fields as produced by the app: what matches the orphaned sidecars of the source. Counters disc_image_missing (file missing, title in the catalog), sidecar_orphaned (no title), titles_in_catalog, with_candidate, suggestions (count per move, recompute, keep, sidecar_orphan), text; per finding path, reason, kind, size, missing_since, title (id, title, year, in_catalog), candidate (source_id, path, size, matches name_and_size/name/size, file_ids), candidates, suggestion, suggestion_code, suggestion_values and text/suggestion_display in the app's language. Read only: nothing can be executed; sidecars without a title are cleaned up by Cleanup on screen (preview: list_sources preview). Without the manage right 403; if the server cannot report findings (get_server_status capabilities.per.findings false) 409 not_supported, without asking the server. Reloads.

- Tier `read`, role `read`, REST `GET /api/v2/server/sources/findings`
- Input:
  - `source` (required): string – Id of the source (list_sources items[].id)
- Output: `disc_image_missing`, `findings`, `sidecar_orphaned`, `source_id`, `suggestions`, `titles_in_catalog`, `with_candidate`

## get_watchlist

Watchlist of the device account on the server (GET /lists/watchlist), newest first, fields as produced by the app: available (false: server without a watchlist, then there is no heart and no row), snapshot, items (title_id, title, year; without those hidden by the age rating), hidden. Reloads.

- Tier `read`, role `read`, REST `GET /api/v2/watchlist`
- Output: `available`, `hidden`, `items`, `message`, `snapshot`

## set_watchlist

Adds a title to the watchlist (watchlisted true, PUT /lists/watchlist/{title_id}) or removes it (false, DELETE), like the heart on the detail page. Server without a watchlist 409 no_watchlist, unknown title 404. Returns the watchlist afterwards (as get_watchlist).

- Tier `interaction`, role `control`, REST `PUT /api/v2/watchlist`
- Input:
  - `title_id` (required): string – Title of the server
  - `watchlisted` (required): boolean – true to add, false to remove
- Output: `available`, `items`

## change_matching

Changes the matching of a title like the form "Change matching" on the detail page (opens the title, PUT /titles/{id}/identity; the app's token needs the maintain right): title is the search term, year (empty: unknown), kind movie or episode, for episode series, season and episode. Fields not given stay as prefilled (state of the title). The previous TMDB and Wikidata ids are dropped, status suggestion; the server looks for new candidates at the next sync. Afterwards the detail page shows "Undo" (navigate activate matching_undo). Choosing a candidate, confirming and undoing go through navigate (candidate:<n>, matching_confirm, matching_undo). Errors: 403 no_access, 400 with the text of the form (title empty, year outside 1870 to 2100, season/episode not a number) or of the server. Returns title_id, status, message, undo_available and identity (the server's identity object).

- Tier `interaction`, role `control`, REST `PUT /api/v2/matching`
- Input:
  - `episode`: integer – Episode from 1 (kind episode)
  - `kind`: string (movie, episode) – movie or episode
  - `season`: integer – Season (kind episode)
  - `series`: string – Name of the series (kind episode)
  - `title`: string – Search term (title; for an episode its episode title or the name of the series)
  - `title_id` (required): string – Title of the server
  - `year`: string – Year, empty: unknown
- Output: `identity`, `message`, `status`, `title_id`, `undo_available`

## list_jobs

Jobs of the server (GET /jobs, newest first), like the app's job list (Settings > Jobs), fields as produced by the app: snapshot (present, not_supported, no_access, failure), items[] with job_id, kind (convert_video, convert_audio, smooth, scan …), art_text, title_id, title, file_id, status (waiting, running, done, error, canceled), snapshot (text as on screen), progress (0 to 1), space (when waiting, 1 = next), remaining_time (seconds, when running), message (in the app's language), message_code (e.g. waiting_on_night_window, result_inconsistent, space_low, dvd_unreadable), details (for result_inconsistent one line per finding of the self-check: joint, track, time, kind, value), retryable (error or canceled: retry_job), own (created by this device, only those can be cancelled), probe (only_seconds). With title_id also convert: card of the detail page (required: DVD without MPEG-2 and without a transcoded version, file_id, job, playing_next, may_create; otherwise transcoded, can_mpeg2). Reloads.

- Tier `read`, role `read`, REST `GET /api/v2/jobs`
- Input:
  - `title_id`: string – Only jobs of this title, plus the state of the "Transcode DVD" card
- Output: `convert`, `items`, `snapshot`

## create_job

Creates a job on the server (POST /jobs, the app's token needs the maintain right). kind convert_video (default) like the button "Have it transcoded" on the card: the DVD of the title (image with MPEG-2) is converted once to H.264 and added as the version converted; afterwards the app plays it on tvOS and iOS instead of the original; without file_id the DVD original of the title. kind recognize_subtitles like the button "Recognize subtitles" on the detail page (server from ad55d70): file_id and track (image track PGS or VobSub from tech.subtitles), language optional (otherwise that of the track); the transcoder reads the images with tesseract, the result appears as subtitles from track 10001 with "recognized". If an identical job is already open, the server returns it (no second one). Never as a probe (only_seconds). Errors: 403 no_access (without maintain), 400 from the server (convert_video_only_dvd, video_already, track_unknown, track_no_image, recognize_subtitles_only_file, language_code). Returns the job as list_jobs (fields as produced by the app).

- Tier `interaction`, role `control`, REST `POST /api/v2/jobs`
- Input:
  - `file_id`: string – DVD version (otherwise that of the title) or file with the image track
  - `kind`: string (convert_video, recognize_subtitles) – convert_video (default) or recognize_subtitles (job kinds of the server)
  - `language`: string – ISO 639-2/B for recognize_subtitles (otherwise that of the track)
  - `title_id`: string – Title of the server (convert_video)
  - `track`: integer – Image track for recognize_subtitles
- Output: `job_id`, `kind`, `status`, `track`

## create_jobs

Creates one convert_video job per title on the server (POST /jobs/batch, maintain right), like the button "Transcode season for this device" in the series view: exactly one of title_ids (at most 500) and series_id (all episodes, with season only that season). The server returns jobs that are already open (no second one). Returns, as produced by the app, new (how many were created), text (as on screen), items (as list_jobs) and rejected (title_id, reason, reason_code, e.g. already_converted, convert_video_only_dvd). Errors: 403 no_access (without maintain), 400 season_without_series, batch_title_or_series, 404 series_unknown.

- Tier `interaction`, role `control`, REST `POST /api/v2/jobs/batch`
- Input:
  - `kind`: string (convert_video) – Only convert_video
  - `season`: integer – Only this season (with series_id)
  - `series_id`: string – Series from GET /series, e.g. ser-1408
  - `title_ids`: array – Titles of the server
- Output: `items`, `new`, `rejected`, `text`

## list_pending_transcodes

DVDs that still have to be transcoded for this device (GET /titles?conversion=possible: DVD version with MPEG-2, no transcoded version, no open job), like the section at the top of Settings > Jobs: count (all, from total) and titles (first page: title_id, title, year, series_id, season, episode). On the Mac (plays MPEG-2) count 0. Reloads.

- Tier `read`, role `read`, REST `GET /api/v2/pending-transcodes`
- Output: `count`, `titles`

## enqueue_dvds

Transcode all DVDs for this device (POST /jobs/enqueue, maintain right), like the button "Transcode all DVDs for this device" in Settings > Jobs. Without dry_run or with dry_run true only the preview (the server counts, creates nothing). Returns, as produced by the app: probe, possible, new (this many would be created, at most 500 per call), remaining, movies, episodes, hours (movie), compute_hours and nights (estimate from the server's speed and the night window), text, lines (as on the sheet), skipped (per reason_code: text, count, episodes; e.g. skipped_disc_image_missing), rejected, night_window, night_window_open. With dry_run false the server creates the jobs (title with job_id and space; they count as own jobs). Errors: 403 no_access (without maintain), 404 not_supported (server without enqueueing).

- Tier `interaction`, role `control`, REST `POST /api/v2/jobs/enqueue`
- Input:
  - `dry_run`: boolean – true (default): preview only; false: create jobs
- Output: `lines`, `new`, `possible`, `probe`, `rejected`, `remaining`, `skipped`

## jobs_overview

State of the transcoder queue (server GET /jobs/overview, server right read), like the section "Queue" in Settings > Jobs. Fields as produced by the app from the server's overview: count (per status, all kinds), video (only convert_video), next_start, waiting_on (night_window, concurrent, daily_limit), started_today, per_day, concurrent, movie_seconds, speed, remaining_time (seconds of computing time), eta, running_since (start of the longest running transcode), next_done (expected end of the next one), used, space_estimated, night_window, lines (as on screen), text (message of the server), converter (transcoders that reported in the last 15 minutes: name, program, last, kinds, missing with missing tools like ffmpeg) and hint (why nothing is transcoded when a transcoder lacks a tool). Reloads.

- Tier `read`, role `read`, REST `GET /api/v2/transcoder/overview`
- Output: `count`, `lines`, `text`, `video`

## get_transcoder_settings

Transcoder settings on the server (server GET /settings; the app's access needs the server right manage), like the section "Transcoder" in Settings > Jobs. Server field names: conversion_night_window (HH:MM-HH:MM or null = any time), conversion_order (continue_watching, created), conversion_concurrent, conversion_per_day (null = no limit), origin per field (standard, configuration, api), night_window_open. Without manage 403 no_access (the app then shows window and limits from the overview, read only).

- Tier `read`, role `read`, REST `GET /api/v2/transcoder/settings`
- Output: `conversion_order`, `origin`

## set_transcoder_settings

Changes transcoder settings on the server (server PATCH /settings, server right manage), like the switches in Settings > Jobs; applies to all devices from the next job on. Only the given fields change; null switches off (no night window, no limit). Server field names: conversion_night_window "HH:MM-HH:MM" (also across midnight), conversion_order continue_watching or created (not null), conversion_concurrent 1 to 16, conversion_per_day 1 to 1000. Returns the settings afterwards like get_transcoder_settings. Errors: 403 no_access, 400 from the server (invalid value, e.g. night_window_format).

- Tier `interaction`, role `control`, REST `PATCH /api/v2/transcoder/settings`
- Input:
  - `conversion_concurrent`: ["integer","null"]
  - `conversion_night_window`: ["string","null"] – HH:MM-HH:MM or null
  - `conversion_order`: string (continue_watching, created) – continue_watching or created
  - `conversion_per_day`: ["integer","null"]
- Output: `conversion_order`, `origin`

## cancel_job

Cancels a waiting or running job that this app created (server DELETE /jobs/{id}, server right maintain), like "Cancel job" in the job list. Jobs of others 403 not_own, finished ones 409 already_finished, unknown ones 404. Returns the list afterwards (fields as in list_jobs).

- Tier `interaction`, role `control`, REST `DELETE /api/v2/jobs/{job_id}`
- Input:
  - `job_id` (required): string – job_id of a job from list_jobs
- Output: `items`, `snapshot`

## retry_job

Creates a job again after error or canceled (server POST /jobs/{id}/retry, server right maintain), like the button "Retry" in the job list; also jobs of others. The reason of the failure is in message, message_code (e.g. result_inconsistent, space_low, dvd_unreadable) and details in list_jobs. The old one stays; if an equal one is already open, that one is returned. The new one counts as own (cancel_job). Errors: 409 job_not_retryable (waiting, running, done), 403 no_access (without maintain), 404 unknown or not_supported (server without the route). Returns new and the list afterwards.

- Tier `interaction`, role `control`, REST `POST /api/v2/jobs/{job_id}/retry`
- Input:
  - `job_id` (required): string – job_id of a job from list_jobs with retryable true
- Output: `items`, `new`, `snapshot`

## get_next_episode

Automatically continue with the next episode: an (setting app.next_episode), title_id (current title), candidate (title_id, name like S01E02 · episode title) or reason (film, last_of_season, last_of_series, hidden, unknown), card (visible at the end of the episode: title_id, name, rest_s until the start), canceled, wait_time_s.

- Tier `read`, role `read`, REST `GET /api/v2/playback/next-episode`
- Output: `canceled`, `candidate`, `card`, `on`, `reason`, `title_id`, `wait_time_s`

## control_next_episode

Operates the card "Next episode in 10 s" at the end of an episode: action now (play right away) or cancel (stays at the end). Without a card 409 no_card. Returns the state like get_next_episode.

- Tier `interaction`, role `control`, REST `POST /api/v2/playback/next-episode`
- Input:
  - `action` (required): string (now, cancel) – now or cancel
- Output: `card`, `on`

## get_display_matching

Whether the device matches frame rate and dynamic range to the film (tvOS: Settings > Video and Audio > Match Content; no app may switch that on itself) and the state of the setup notices: hints[] with id (content_adjust, hdr_output), title, state (erledigt, open, unknown = not detectable), missing (frame_rate, dynamic_range; only when measured during a playback), never_ask, later (deferred for this launch). Also adjust_allowed (AVDisplayManager.isDisplayCriteriaMatchingEnabled, null outside tvOS), hdr_possible, hdr_active, card (id of the open card) and done (check mark after returning from the settings).

- Tier `read`, role `read`, REST `GET /api/v2/display/matching`
- Output: `adjust_allowed`, `card`, `done`, `hdr_active`, `hdr_possible`, `hints`

## handle_setup_notice

Operates a setup notice (card like "Match frame rate and HDR"): action show (open the card, only while open), later (close the card, not again for this launch), check (read the state again, closes the card with a check mark when it fits now), never_ask or ask_again (permanent, as in the app's settings). No app can change the device setting itself. Unknown id 404 unknown_notice. Returns the state like get_display_matching.

- Tier `interaction`, role `control`, REST `POST /api/v2/setup/notice`
- Input:
  - `action` (required): string (show, later, check, never_ask, ask_again)
  - `id` (required): string – Notice: content_adjust or hdr_output
- Output: `adjust_allowed`, `card`, `hints`

## set_library_filter

Filters the library like the filter bar and switches to it: kind (all, movies, series), genre (id from the elements genre:<id> of get_view, i.e. the Wikidata Q-ID from the server's GET /genres, or the name; "" = all genres), year_from/year_to (four digits, 0 = no limit), sort (name, year, added, runtime, with - in front descending; "" = catalog), search. Missing fields stay. Genre, years and a sort other than name ask the server (titles one by one, episodes grouped by series); without them the library shows the catalog. Returns the library afterwards (elements genre:<id> with count, sort, years).

- Tier `interaction`, role `control`, REST `PATCH /api/v2/library/filter`
- Input:
  - `genre`: string – Q-ID or name; empty = all genres
  - `kind`: string (all, movies, series)
  - `search`: string – Search text, empty = all
  - `sort`: string (, name, -name, year, -year, added, -added, runtime, -runtime)
  - `year_from`: integer – From this year (0 = none)
  - `year_to`: integer – Up to and including this year (0 = none)
- Output: `elements`, `focus`, `focus_frame`, `height`, `hint`, `more`, `path`, `revealed`, `screen`, `search`, `selection`, `title`, `width`, `window_height`, `window_width`

## screenshot

PNG of the app window (macOS, iOS, tvOS) in points (width, height; full pixels via get_view_image with pixel); display_pixels names the screen in real pixels with scaling. Via MCP as image content (plus png_base64 in structuredContent). During playback with the last shown video frame in the computed video rectangle (like get_view_image); for states get_view and diagnose are better. REST returns image/png. Since build 12: format jpeg with quality (smaller, faster; mime and REST then image/jpeg, the data stays in png_base64), duration_ms and main_thread_ms; via REST with role read at most 10 images in 10 s (else 429 too_many_images, more often only with role control).

- Tier `read`, role `read`, REST `GET /api/v2/screenshot`
- Input:
  - `format`: string (png, jpeg) – png (default) or jpeg
  - `max_width`: integer – Scale down to at most this many pixels wide
  - `quality`: number – JPEG quality 0.1 to 1 (default 0.6)
- Output: `display_pixels`, `duration_ms`, `height`, `hint`, `main_thread_ms`, `mime`, `png_base64`, `width`

## get_top_shelf

tvOS: what the Top Shelf shows (row Continue Watching from the app's snapshot): per entry title_id, title, episode, position, duration, frame (poster file, frame_bytes) and the deep links play and show (for open_link). On iOS and macOS not_supported (422).

- Tier `read`, role `read`, REST `GET /api/v2/top-shelf`
- Output: `created`, `heading`, `hint`, `items`, `server`

## get_sleep_timer

State of the sleep timer: active, kind (minutes, chapter_end, title_end), remaining_s until pausing, ends_at (point in time for minutes).

- Tier `read`, role `read`, REST `GET /api/v2/sleep-timer`
- Output: `active`, `ends_at`, `kind`, `remaining_s`

## set_diagnostics_overlay

Switches the diagnostics overlay (HUD) at the top left of the playback on or off, only for this launch (the setting Diagnostics stays). The HUD shows display refresh (measured, CADisplayLink), display mode (system value), on tvOS display criteria, content rate and shown frames per second (counted at the display layer), dynamic range, audio, offset and lead. Answer: on and values (the same numbers, field names of the HUD; they fill while the HUD is visible in the playback).

- Tier `interaction`, role `control`, REST `PATCH /api/v2/diagnostics/overlay`
- Input:
  - `on` (required): boolean – Show the HUD
- Output: `on`, `values`

## get_frame_edges

Check frame edges (Settings > Diagnostics). Field names of the app's check: active, muster (grid and arrows at all four edges of the picture), offset_x and offset_y (points, to the right or down), size (percent of the window), modified (values differ from default); overscan compensation per device: saved (offset_x, offset_y, size, standard), compensation_saved (a correction is saved and applies to all playbacks of this device), unsaved (values differ from it), effective (what the layer uses right now: during the check the values, otherwise the saved correction); plus, like diagnose geometry: source, par, aperture, shown (display size) and shown_short, window, layer and video (x, y, width, height in points of the window), edges (links = left, right, top, bottom), cropped (what of the picture lies outside the window, per side), nothing_cropped, centered and screen (pixels and scaling). The frame in the playback lies exactly on video; screenshot shows it.

- Tier `read`, role `read`, REST `GET /api/v2/frame-edges`
- Output: `active`, `cropped`, `edges`, `offset_x`, `offset_y`, `pattern`, `size`

## set_frame_edges

Switches the frame edge check and moves or scales the video layer for inspection: active, pattern, offset_x and offset_y (points, -500 to 500), size (percent, 50 to 150), reset (offset 0, size 100 and the saved correction deleted; before the values), save (save the values as overscan compensation of this device; then applies to all playbacks, also without the check). Order: switch on, reset, values, save, switch off. Switching off discards unsaved values; the layer then lies like the saved correction (default: exactly in the window). Answer like get_frame_edges.

- Tier `interaction`, role `control`, REST `PATCH /api/v2/frame-edges`
- Input:
  - `active`: boolean – Show the check
  - `offset_x`: number – Points to the right (negative: left)
  - `offset_y`: number – Points down (negative: up)
  - `pattern`: boolean – Grid and arrows
  - `reset`: boolean – Default: offset 0, size 100, saved correction deleted
  - `save`: boolean – Save the values as overscan compensation of this device
  - `size`: number – Percent of the window
- Output: `active`, `offset_x`, `offset_y`, `size`

## export_diagnostics

One file for device runs: stutter (stutter log), cadence, listening_test and feedback_anhang at the top, plus app (version, build, platform, system), device, playback and the rest of diagnose under diagnose (field names of the diagnostics). With path (macOS only; folder or file; the app runs in the sandbox, downloads writes to the Downloads folder) the app writes the file there and answers with path; without path it is in the answer under content (iOS, tvOS). Always file_name (cinevia-diagnose-<device>-<time>.json) and bytes. On the Mac also via Help > Export Diagnostics … (save dialog).

- Tier `interaction`, role `control`, REST `POST /api/v2/diagnostics/export`
- Input:
  - `path`: string – Target on the Mac: downloads, folder or file; without: content in the answer
- Output: `bytes`, `content`, `file_name`, `path`

## set_sleep_timer

Pauses the playback: after minutes (1 to 600; the audio fades during the last 10 s), until chapter_end (end of the current chapter) or title_end (end of the file, without starting the next one from the queue). off: true switches it off. Exactly one of them.

- Tier `interaction`, role `control`, REST `POST /api/v2/sleep-timer`
- Input:
  - `minutes`: integer – Minutes until pausing
  - `off`: boolean – Switch the timer off
  - `until`: string (chapter_end, title_end)
- Output: `active`, `ends_at`, `kind`, `remaining_s`

## get_picture_in_picture

Picture in picture (iOS, macOS): supported, possible (video ready), active, automatic (iOS: start when switching to the Home Screen), last error. The picture-in-picture window shows only the video, without subtitles; smoothing rests.

- Tier `read`, role `read`, REST `GET /api/v2/picture-in-picture`
- Output: `active`, `automatic`, `error`, `possible`, `supported`

## set_picture_in_picture

on: true starts picture in picture (409 not_possible while no video is ready), false ends it and returns to the app. automatic (iOS) switches the start when switching to the Home Screen. tvOS: not_supported.

- Tier `interaction`, role `control`, REST `PATCH /api/v2/picture-in-picture`
- Input:
  - `automatic`: boolean – iOS: start when switching to the Home Screen
  - `on`: boolean – Picture in picture on or off
- Output: `active`, `automatic`, `error`, `possible`, `supported`

## get_subtitle_style

Look of the subtitles: effective (size as factor, color #RRGGBB, background none/half/full, position bottom/top, image_size for PGS/VobSub), per field the source (system = Apple setting for subtitles, setting, playback) and the values of each layer.

- Tier `read`, role `read`, REST `GET /api/v2/subtitles/style`
- Output: `effective`, `playback`, `setting`, `source`, `system`

## set_subtitle_style

Set the look of the subtitles: size (0.5 to 2), color (#RRGGBB or white, yellow, green, cyan, magenta, red, blue, black), background (none, half, full), position (bottom, top), image_size (0.5 to 1.5, image subtitles). "system" takes the value of the layer below. persistent = true changes the setting (like set_setting app.subtitle_*), otherwise only the current playback.

- Tier `interaction`, role `control`, REST `PATCH /api/v2/subtitles/style`
- Input:
  - `background`: string (none, half, full, system)
  - `color`: string – #RRGGBB, color name or system
  - `image_size`: ["number","string"] – Factor 0.5 to 1.5 or "system"
  - `persistent`: boolean – Keep as setting instead of only for this playback
  - `position`: string (bottom, top, system)
  - `size`: ["number","string"] – Factor 0.5 to 2 or "system"
- Output: `effective`, `playback`, `setting`, `source`, `system`

## get_offset

Audio and subtitle offset of the current playback in milliseconds (positive = later), kept per version: on this device and, for versions from the server, there for all devices (on_server; the server's value wins over the local one). Without playback nothing_playing (409).

- Tier `read`, role `read`, REST `GET /api/v2/playback/offset`
- Output: `audio_ms`, `max_ms`, `min_ms`, `on_server`, `saved`, `step_ms`, `subtitle_ms`, `version_key`

## set_offset

Set audio and/or subtitle offset in milliseconds (-5000 to 5000, rounded to 10 ms; positive = later). The engine shifts the timestamps (no resampling); a new audio offset restarts at the current position. Kept per version (locally and, for versions from the server, half a second later via server PUT /files/{id}/offset) and applied again at the next playback; 0 and 0 deletes the entry.

- Tier `interaction`, role `control`, REST `PATCH /api/v2/playback/offset`
- Input:
  - `audio_ms`: integer – Audio offset in ms, positive = audio later
  - `subtitle_ms`: integer – Subtitle offset in ms, positive = subtitles later
- Output: `audio_ms`, `max_ms`, `min_ms`, `on_server`, `saved`, `step_ms`, `subtitle_ms`, `version_key`

## get_view_image

PNG of the user interface in a chosen size (max_width, max_height, aspect ratio kept; pixel = full resolution instead of points), with the deep link to the shown view (link, for open_link or openurl). macOS, iOS and tvOS. During playback the app puts the last shown video frame into the computed video rectangle (blended lighten, the user interface stays readable; hint names rectangle and edges, numbers in diagnose geometry). REST returns image/png, link and screen in the headers X-View-Link and X-Screen; MCP the PNG as image content, png_base64 and link in structuredContent. Since build 12: format jpeg with quality (for frequent images: smaller and faster; mime and REST then image/jpeg, the data stays in png_base64); duration_ms and main_thread_ms (REST X-Image-Ms, X-Image-Main-Thread-Ms), parts (main thread: draw, video_buffer, rest; besides: convert, downscale16, scale, encode, source; in ms, REST X-Image-Parts), hint also as X-Image-Hint; only drawing the user interface runs on the main thread. Via REST with role read at most 10 images in 10 s (else 429 too_many_images, more often only with role control).

- Tier `read`, role `read`, REST `GET /api/v2/view/image`
- Input:
  - `format`: string (png, jpeg) – png (default) or jpeg
  - `max_height`: integer – At most this many pixels high
  - `max_width`: integer – At most this many pixels wide
  - `pixel`: boolean – Full resolution of the screen (Retina) instead of points
  - `quality`: number – JPEG quality 0.1 to 1 (default 0.6)
- Output: `display_pixels`, `duration_ms`, `height`, `hint`, `link`, `main_thread_ms`, `mime`, `png_base64`, `scale`, `screen`, `width`

## open_link

Opens a deep link of the app like the system does (Top Shelf, openurl): <scheme>://library, ://title/<title_id>, ://series/<key>, ://play/<title_id>?file=<file_id>&position=<s> (without position from the server's state), ://selection, ://server, ://settings, ://playback. The scheme is named by get_settings (app.url_scheme) or the link of get_view_image. Answer like get_view.

- Tier `interaction`, role `control`, REST `POST /api/v2/link`
- Input:
  - `url` (required): string – Deep link
- Output: `elements`, `focus`, `focus_frame`, `height`, `hint`, `more`, `path`, `revealed`, `screen`, `search`, `selection`, `title`, `width`, `window_height`, `window_width`

## search

Searches the files on the device, the recently played addresses and (when connected) the server's catalog. Results carry address or title_id for start_playback. Server titles in its order (relevance) with match_reason, original_title, series and hint as on the library tile.

- Tier `read`, role `read`, REST `GET /api/v2/search`
- Input:
  - `limit`: integer – At most this many results (default 20)
  - `text`: string – Search text, empty = everything
- Output: `results`

## list_servers

Media library servers on the network (Bonjour), the configured one and the other paired ones (origin other), with fingerprint, whether connected/paired, server_id, key (for switch_server and preview_server_removal) and traffic_light (reachability: green, yellow, red, grey; the parked ones are probed once without a token for this).

- Tier `read`, role `read`, REST `GET /api/v2/server`
- Output: `servers`

## connect_server

Configures a media library server (https://host:port) and checks it via its self-description. fingerprint (SHA-256 from Bonjour) pins the certificate.

- Tier `interaction`, role `manage`, REST `POST /api/v2/server`
- Input:
  - `address` (required): string – https://host:port
  - `fingerprint`: string – SHA-256 of the server certificate, hex
- Output: `address`, `connected`, `device_id`, `fingerprint`, `key`, `name`, `origin`, `paired`, `server_id`, `server_path`, `traffic_light`

## pair_server

Pairing with the configured server: request without code (the server shows a code), then confirm with code. The server's token stays in the app's keychain.

- Tier `interaction`, role `manage`, REST `POST /api/v2/server/pairing`
- Input:
  - `code`: string – Code the server shows
- Output: `status`

## switch_server

Server choice (stage A, docs/spike-12-multiple-servers.md): makes another paired server (list_servers, origin other) the configured one, like switching on the server_choice screen. A running playback ends; the previous server stays paired with its token; the library empties and loads from the new one (progress, watchlist, cache separate per server). Another server is added with connect_server and pair_server (the previous one is parked, not forgotten). Nothing is merged.

- Tier `interaction`, role `manage`, REST `POST /api/v2/server/switch`
- Input:
  - `address` (required): string – Address or server_id (key from list_servers) of the other server
- Output: `address`, `connected`, `device_id`, `fingerprint`, `key`, `name`, `origin`, `paired`, `server_id`, `server_path`, `traffic_light`

## preview_server_removal

Preview of what removing a paired server would do (screen server_choice, server_remove:<key>): token, cache, profile choice and not yet reported progress of this server are deleted on the device (pending gives their number); if it was the configured one, the library then shows the next one (next) or none is configured. Changes nothing: removing only works on the screen after confirmation (via the control API 409 confirmation_required). Output keys as the app reports them (probe, name, address, key, server_id, active, pending, cache_bytes, next, text).

- Tier `read`, role `manage`, REST `GET /api/v2/server/removal`
- Input:
  - `server`: string – key, server_id or address from list_servers; without: the configured one
- Output: `active`, `address`, `cache_bytes`, `key`, `name`, `next`, `pending`, `probe`, `server_id`, `text`

## forget_server

Forgets the configured server including its token. Back only with a new pairing.

- Tier `destructive`, role `manage`, REST `DELETE /api/v2/server`
- Output: `forgotten`

## get_device_info

Self-description: device in protocol format (id, name, kind, platform, capabilities, state), app version, addresses of MCP and REST, TLS fingerprint and the caller's role.

- Tier `read`, role `read`, REST `GET /api/v2/device`
- Output: `control`, `device`, `role`

## get_settings

Settings of the app (app.*) and of the control API (control.*, only changeable in the app).

- Tier `read`, role `read`, REST `GET /api/v2/settings`
- Output: `settings`

## set_setting

Sets a setting of the app (name from get_settings). control.* (on/off, LAN) can only be changed in the app, so a client cannot open itself further.

- Tier `interaction`, role `manage`, REST `PATCH /api/v2/settings`
- Input:
  - `name` (required): string – e.g. app.autoplay
  - `value` (required): any – New value, type as in get_settings
- Output: `description`, `editable`, `name`, `type`, `value`

## clear_recent

Clears the list of recently played addresses.

- Tier `destructive`, role `manage`, REST `DELETE /api/v2/recent`
- Output: `cleared`

## get_log

Last lines of the log of app and control API (tool calls, authentication errors, pairings, playback), newest last.

- Tier `read`, role `read`, REST `GET /api/v2/log`
- Input:
  - `count`: integer – Default 50
  - `filter`: string – Only lines containing this text
- Output: `lines`

## list_access_grants

Paired clients with role, expiry and last use (without tokens).

- Tier `read`, role `manage`, REST `GET /api/v2/access-grants`
- Output: `access_grants`

## set_access_role

Changes the role of an access grant (read, control, manage).

- Tier `interaction`, role `manage`, REST `PATCH /api/v2/access-grants/{id}`
- Input:
  - `id` (required): string – Access grant id from list_access_grants
  - `role` (required): string (read, control, manage)
- Output: `address`, `created`, `expires`, `id`, `last_used`, `name`, `origin`, `role`

## revoke_access

Revokes an access grant; its token stops working immediately. The caller's own access grant can be revoked as well.

- Tier `destructive`, role `manage`, REST `DELETE /api/v2/access-grants/{id}`
- Input:
  - `id` (required): string – Access grant id from list_access_grants
- Output: `address`, `created`, `expires`, `id`, `last_used`, `name`, `origin`, `role`

## renew_token

Gives the caller's own access grant a new token with the same role and the same validity from now on; the previous one stops working immediately. Call before it expires (expires is in access_grant); an expired token means pairing again.

- Tier `interaction`, role `read`, REST `POST /api/v2/tokens/renew`
- Output: `access_grant`, `token`

## get_pairing

Whether a pairing is waiting for its PIN right now (the PIN itself is only on the screen).

- Tier `read`, role `manage`, REST `GET /api/v2/pairing`
- Output: `device_name`, `failed_attempts`, `id`, `pending`, `valid_until`

## cancel_pairing

Discards a waiting pairing (the PIN disappears from the screen).

- Tier `interaction`, role `manage`, REST `DELETE /api/v2/pairing`
- Output: `cancelled`
