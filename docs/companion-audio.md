# Companion audio in the app (Engine 54)

Counterpart to `docs/server.md`, section companion audio, in the server repo (as of 647308d, server task 70). What the
app expects from the protocol and how it uses it. Deviations or requests to the server are listed below under
**Coordination**.

## What the app reports

`POST /playback/negotiate` carries `capabilities.audio_limited: ["dts", "dtshd"]` (App/Shared/CompanionAudio.swift).
Meaning: the app plays DTS only as the core through its own decoder (DTSCore, without extensions); where the server has
companion audio, it should offer it. `audio` still lists `dts`/`dtshd`; versions with only DTS remain playable.

The field is not yet in the submodule type (`Dependencies/cinevia` at 76289dc); the app adds it as JSON.
At the next submodule revision: use `Capabilities.audioLimited` and drop the workaround.

## What the app reads from the offer

Range offer, `audio[]`: a track whose `file_id` ≠ `offer.file_id` is companion audio. From it:

| Field | Used for |
|---|---|
| `track` (from 20001) | Track in the audio file: 20000 + k = k-th audio track of the audio file (1-based). Values up to 20000 are taken by the engine as a Matroska track number. |
| `url` | Range stream of the audio file, relative to the server address (`/api/v2/files/<id>/stream?access=…`); headers as for the video |
| `file_id` | Display, measurement run (`negotiate`: `companion audio ger dat-…#20001`) |
| `language`, `codec` | Track selection, display |
| `derived_from` (not read yet, see Coordination) | Source track in the disc image (fallback on failure, offset measurement). If it is missing, the engine takes the DTS track of the same language, then TrueHD, then any audio track of that language. |

HLS (`hls_disc_image`, `hls_remux`): renditions in a language for which the range offer names companion audio are shown
by the app as "E-AC-3 · Companion audio", audio path `companion_audio_hls`. The fallback from HLS to the app's own engine
takes the companion audio tracks along.

## Audio file

Matroska with one or more E-AC-3 tracks; timeline the same as the playback time of the version (for disc images: sum of
the PlayItem durations of the playlist, like `BlurayPlaylistDemuxer`). The engine subtracts an existing `CodecDelay`
(ffmpeg writes 5.333 ms); according to server.md the server writes none (first block at 0 = first audible sample); both
yield the same clock. Note: the engine still reads main files (Matroska) without subtracting the CodecDelay; for
ffmpeg files with companion audio from a track of the same file, the companion audio would therefore be 5.333 ms ahead
of the original track (measured with the mock before the fix; disc images as M2TS are not affected). Opening the audio
file has an 8 s deadline. The file is read over its own connection with its own buffer (up to 20 s of audio), only the
selected track.

## Behavior

- Track selection: companion audio before all other tracks of the same language, DTS core last; language preferences
  stay in front.
- Seeking, chapters, clip changes, language and angle changes: both streams jump to the same time.
- Audio file not reachable (opening fails): original track, notice "Companion audio not reachable" (with
  "– audio limited" if that is DTS core), measurement run error.
- Failure during playback (read error or 15 s without data): fallback to `derived_from` at the current position,
  otherwise continue without audio; notice at the top, log `companion_audio_failure`. No silent freezing.
- Without companion audio and only DTS: DTS core, track list "Audio limited", briefly at the top on start.

## Measurement

`last-run.json`/JSONL: `audio_path` and `offset[]` (docs/device-test.md 2a). The offset is measured by the app itself
decoding a piece of companion audio and the same piece of the original track from the disc image (same clock as the
video) and cross-correlating them; target ≤ 20 ms.

## Test without server 70

`scripts/companion-audio-mock.py` in front of the demo server attaches a companion audio track 20001 to tit-2001 and
serves an audio file from the AC-3 track of the demo film; mode `broken` for the failure. UI test
`CompanionAudioRunTests` (tvOS).

## Coordination with the server session

- 20001 numbering, `file_id`, `url`, `derived_from`, `audio_limited`: adopted as in server.md 647308d.
- Request (additive, not required): `derived_from` also in the negotiate offer on the companion audio track, not only in
  `tech.audio[]`. The engine has the field (`CompanionAudioTrack.derivedFrom`); the app fills it as soon as the
  submodule type `AudioTrack` carries it. Until then, the derivation via the language (above) applies.
