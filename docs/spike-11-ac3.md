# Spike 11: AC-3 crackles on the Apple TV (engine session 12, 10.11.2026)

Task `docs/auftrag-engine-10.md` step 1. The owner heard crackling with all movies. DTS core (clipping) and <!-- language-check: german-data (internal file name) -->
Matroska timestamps (DTS, AAC) are fixed (spike 8, `AudioContinuity`). For AC-3 and E-AC-3 a cause was missing.

Measured on the Mac with `engine-probe` and an excerpt from Blade Runner (1982) from the Pi (tit-29, dat-29, read only:
`ffmpeg -ss 600 -t 180 -c copy`, AC-3 5.1, 448 kbit/s, 48 kHz; video VC-1, so for playback only the audio track
`br-ac3-ton.mkv`). Files in `~/Testdaten/ac3/` (not checked in).

## Result

On the Mac there is no cause in the engine for crackling with AC-3. All four suspects from the task were measured
and ruled out. For the device there are two new aids: the line "interventions per min" in the HUD (also in
`diagnose_read`) and the comparison path "Decode Dolby Digital in the app".

| Suspect | Measurement | Finding |
|---|---|---|
| (a) `audioTimePitchAlgorithm` at rate 1.0 | `engine-probe time_spans ac3-60s.wav 30` | `.spectral` is bit-exact (see below); stays |
| (b) rate/clock of the engine | `ENGINE_AUDIO_LOG=1 engine-probe abspielen` local and throttled | 0 interventions per minute in a calm run |
| (c) volume, `audioOffset` | the same runs | 0; changes only by the user (offset) and the sleep timer (fade-out) |
| (d) 1536 samples per buffer, PTS increasing | `engine-probe audio_pts br-ac3-ton.mkv 2 180` | 5625 buffers, all 1 frame/1536 samples, 0 gaps, PTS never backward |

### (a) Time-pitch at rate 1.0

The renderer does not hand out its output. So the measurement used the Audio Units behind the three algorithms,
offline (AVAudioEngine in manual rendering mode), 30 s AC-3 5.1 (decoded with ffmpeg), rate 1.0:

| Algorithm (unit) | Delay | SNR against the input | largest error | Crackle measure (input: 45 jumps) |
|---|---|---|---|---|
| spectral (AUNewTimePitch) | 0 | 145 to 153 dB | 0.0000 | 44 jumps |
| timeDomain (AUTimePitch) | 2519 samples | 24 to 37 dB, level 0.985 | 0.0208 | 42 jumps |
| varispeed (AUVarispeed) | 48 samples | 118 to 125 dB | 0.0000 | 44 jumps |

`.spectral` passes through bit-exactly at rate 1.0; `.timeDomain` computes even at 1.0 and audibly changes the sound.
*Decision:* `.spectral` stays (keeps the pitch at 0.75 to 2 and costs nothing at 1.0). For measurements on the
device: `ENGINE_AUDIO_ALGORITHM=timeDomain|varispeed`. Assumption: the renderer uses the same units; that is not proven.

### (b), (c) Engine interventions

Every change of the synchronizer rate (`applyRate`: play, pause, buffering, resume, playback rate, end, error), every
setting of the clock (`setClock`: open, resync after seeking/track switch/restart), every change of the
renderer volume and of the audio offset is counted (`AudioRegulation`, `PlaybackDiagnostics.audioRegulation`: `total`,
`minute`, `bufferingPerMinute`, `algorithm`, `last`). Runs:

- local, 70 s and seeking: clock 1 (open), rate 1 (play), then 0 per minute; seeking 2 (resync, resynced).
- HTTP throttled (range-server 3000 kbit/s, a 3 s pause every 10 s), 120 s, buffering mode network: lead 8.6 s,
  0 underruns, 0 buffering, 0 interventions per minute after startup.

So in a calm run the engine does not intervene in rate, clock, volume or offset. If it crackles on the device and the
line shows interventions, the trigger is in `last` (location, kind, reason).

### (d) Frames to the renderer

AC-3 comes out of Matroska as one frame per block. Every sample buffer carries one frame (1536 samples, 32 ms), the
presentation time follows on exactly (time base ns, 32 ms fits the grid), `AudioContinuity` does not intervene
(0 adjusted, 0 jumps). The engine does not use `CMSampleBufferSetOutputPresentationTimeStamp`.

## Comparison path: decoding Dolby Digital in the app

`AC3PCM` (`Format/AC3PCM.swift`): AC-3/E-AC-3 run through an AudioConverter (AudioToolbox) in the engine; the
renderer gets float LPCM with the converter's channel layout (5.1: `MPEG_5_1_C`, L C R Ls Rs LFE). The converter
persists per feeder (the MDCT windows overlap at frame boundaries); the first frame carries 256 samples of
preroll (1248 instead of 1536), then 1536 per frame. Against ffmpeg (channels reordered): same shift,
level 1.13 to 1.16 (AudioToolbox applies dialnorm/dynamics differently), crackle measure 45 vs. 47.

To turn it on: Settings > General > "Decode Dolby Digital in the app" (visible with diagnostics), launch argument
`-ton-pcm`, in the tool `ENGINE_AUDIO_PATH=pcm`. Takes effect from the next playback. The HUD then shows "AC-3 (self-decoded)".
Purpose: if AC-3 no longer crackles with our own path, the cause lies in the renderer's compressed path
(decoding per buffer or passing it on to the receiver/TV), not in the engine. Then our own path would be the
remedy (switch the default); not before, because it gives up multichannel passthrough (Dolby to the receiver).

*Decision:* the default stays the compressed path until it has been heard on the device that our own path helps.

## Tools

    swift run -c release engine-probe time_spans <x.wav> [sec]      # (a)
    ENGINE_SHORT=1 ENGINE_AUDIO_LOG=1 engine-probe abspielen <url|file> 120 150   # (b), (c)
    engine-probe audio_pts <file> <track> [sec]                          # (d): line "Puffer: 1 Rahmen, 1536 Samples: n"
    ENGINE_AUDIO_PATH=pcm ENGINE_AUDIO_WAV=x.wav engine-probe audio_pts <file> <track> 60   # own path as WAV
    engine-probe wav_comparison a.wav b.wav                             # shift, SNR, crackle measure

## For the device

Checklist in `device-test.md` (section "Knacken bei allen Filmen", crackling with all movies): the HUD line "interventions per min" must show 0 everywhere
in a calm run; then listen to AC-3 once with and once without "Decode Dolby Digital in the app".

Side finding: `engine-probe abspielen` waited only 20 s when opening; against a heavily throttled server (900 kbit/s)
opening the audio-track MKV took 30 to 48 s (the probe now waits up to 120 s). Not observed in the app.
