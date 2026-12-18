# Spike 7: Motion smoothing (23.976 -> 59.94 fps) live with the VideoToolbox frame processor

As of 08.11.2026, measured on the Mac buildmac (Apple M5 Max, 128 GB, macOS 27.2, Xcode 27.1). The owner's question:
"60 frames per second, butter-smooth" as an opt-in, live in the engine, with Apple's `VTFrameProcessor`
(`VTFrameRateConversionConfiguration`, `VTLowLatencyFrameInterpolationConfiguration`).

## Answer

**Yes for 1080p on the Mac, no for 4K live, and on tvOS only the small variant (untested).**

- 1080p HDR10 runs in both modes at 59.94 output frames per second, without late frames; PQ and BT.2020 are preserved
  all the way to the displayed frame (`displayedPixelBuffer`: `RGhA 1920x1080 SMPTE_ST_2084_PQ ITU_R_2020`).
- At 2160p the M5 Max manages only 46-50 frames/s with `highQuality` (50 ms per frame pair), almost all frames arrive
  late; after 90 late frames the engine switches back to the normal path on its own. Apple limits `lowLatency` to
  2,073,600 pixels (1080p). **4K needs precomputation** (below).
- tvOS: `VTFrameRateConversionConfiguration` does not exist there (`API_UNAVAILABLE(tvos)`), only
  `VTLowLatencyFrameInterpolationConfiguration` from tvOS 26 on, output 8-bit 4:2:0. Whether `isSupported` is true on the
  Apple TV 4K and whether the chip handles 1080p in real time can only be shown by the device test (`-smoothing-probe`,
  see below). In the Simulator the whole API is missing (`#if !TARGET_OS_SIMULATOR` in the header).

## What was built

| Part | File |
|---|---|
| Capability probe (`isSupported`, pixel formats, limits, duration of `startSession`) | `CineviaEngine/Sources/CineviaEngine/Smoothing/SmoothingProbe.swift` (extension of `DecoderProbe`) |
| Secondary video path | `CineviaEngine/Sources/CineviaEngine/Smoothing/FrameRateConverter.swift` |
| Switching on | `PlaybackEngine.smoothing: Smoothing` (`off`, `lowLatency`, `highQuality`), `activeSmoothing`, `smoothingProblem`; `Feeder.Config.converter` |
| App launch arguments | `-smoothing <mode>`, `-smoothing-probe` (output `PROBE Smoothing …`) |
| Measurement | `engine-probe smoothing_probe`, `engine-probe smoothing-offline <file> <mode> [frames]`, `engine-probe smoothing <file> <mode> [sec]` |

### The secondary video path

    Feeder (compressed CMSampleBuffers in decode order, DoNotDisplay before the seek target)
      -> FrameRateConverter.submit
         -> VTDecompressionSession, output in the processor's source format (RGhA or 420v, IOSurface)
         -> sort buffer by PTS (depth 4; the decoder delivers in decode order)
         -> pair (previous, current frame) -> output grid times within the interval
            phase < 0.05 or > 0.95: pass the source frame through (new PTS on the grid)
            otherwise: VTFrameProcessor generates the interpolated frames (1-3 per pair, phases as Float)
         -> destination buffer from a CVPixelBufferPool, color attachments from the source frame (PQ, BT.2020, mastering, CLL)
         -> CMSampleBuffer (format description from the pixel buffer) in PTS order
      -> Feeder.drain: dequeue while the renderer is ready -> AVSampleBufferVideoRenderer.enqueue
      Clock unchanged via the AVSampleBufferRenderSynchronizer (audio)

Output grid: 25 fps -> 50 fps (1/50 s), everything else below 48 fps -> 59.94 fps (1001/60000 s). Sources at 48 fps or
more are not converted (`SmoothingError.sourceFastEnough`). Matroska timestamps are rounded to 1 ms, so an interval
sometimes yields 2 and sometimes 3 grid times; the grid itself stays exact. Both processors accept any number of phases
per call (with `lowLatency` also more or fewer than `numberOfInterpolatedFrames`, tested with 1 and 3 at 2 phases);
the time per call hardly depends on the number of interpolated frames.

Seeking: `reset()` discards everything; late callbacks carry an old generation. After seeking to a CRA, the first frames
report `kVTVideoDecoderReferenceMissingErr` (RASL without reference); the display layer silently drops such frames, the
converter counts them (`referenceMissing`, 2 per seek in the test file) and skips them.

Fallback: if, since the last start, 90 output frames reach the renderer after their PTS (`videoLate`), the engine
switches to the normal path for this file (`activeSmoothing = .off`, `smoothingProblem` gives the numbers) and keeps
playing from that point. A new value in `smoothing` or the next `open` lifts the lock.

## Capability probe on the Mac (`engine-probe smoothing_probe`)

| Configuration | isSupported | Pixel formats | Limits | startSession |
|---|---|---|---|---|
| `VTFrameRateConversionConfiguration` (highQuality), revision 1 | yes | only `RGhA` (64-bit RGBA half float) | not specified (`maximumDimensions` nil); 1080p and 2160p accepted | 1080p 11.7 s the first time, then 0.3-0.7 s; 2160p 10.5 s, then 0.5 s |
| `VTLowLatencyFrameInterpolationConfiguration` (lowLatency), 1-4 interpolated frames | yes | only `420v` (8-bit 4:2:0 video range) | `maximumDimension`=1920, `maximumPixelCount`=2,073,600 (API from macOS/iOS/tvOS 27 on); a 2160p session seems to start (0 ms), every call fails with -19730 "Processor is not initialized" | 1080p 0.85 s the first time, then 35-60 ms |

The long first setup per size (the model is compiled) survives process restarts (system cache).
The engine therefore sets up the converter off the main thread; playback starts only afterwards.

Both configurations require a specific pixel format; the decoder is configured for it directly
(`imageBufferAttributes` = `sourcePixelBufferAttributes`), there is no intermediate copy. Consequences:

- highQuality: the decoder converts 10-bit YCbCr to RGBA half float; this costs CPU (see table) and
  memory (one 4K frame = 66 MB, not visible in RSS as an IOSurface). PQ remains on the buffer as the transfer function.
- lowLatency: 8-bit output. HDR10 keeps PQ/BT.2020 as attachments but loses 2 bits of resolution per
  channel (risk of banding in dark gradients, to be checked on the TV).

While the processor works, it strips the input frames of their attachments and restores them afterwards. A
second, parallel call therefore saw the shared frame without color information (`CMSampleBufferCreateReadyWithImageBuffer`
-12743). The calls therefore run one after another (`maxInFlight = 1`; a second one brought no throughput anyway:
109 instead of 113 frames/s). `endSession` immediately after the completion handler crashes in VideoToolbox
(`FigSimpleMutexLock` on NULL, twice at 2160p); the session is therefore ended only 0.5 s after the last call.

## Measurements

### Without renderer (`engine-probe smoothing-offline`, 96 source frames, as fast as possible)

| File | Mode | Setup | ms per call (mean / max) | Output frames/s | Latency submit -> interval done |
|---|---|---|---|---|---|
| HEVC 1080p23.976 HDR10 | highQuality (normal) | 475 ms | 17.0 / 67.6 | 141.6 | 183 ms |
| HEVC 1080p HDR10 | highQuality (`quality`, `ENGINE_SMOOTHING_QUALITY=1`) | 469 ms | 21.1 / 100.5 | 115.7 | 226 ms |
| HEVC 1080p HDR10 | lowLatency | 177 ms | 36.1 / 45.2 | 69.0 | 394 ms |
| HEVC 2160p HDR10 | highQuality (normal) | 651 ms | 50.4 / 118 | 49.4 | 551 ms |
| HEVC 2160p HDR10 | highQuality (`quality`) | 654 ms | 58.3 / 145 | 42.8 | 640 ms |
| HEVC 2160p HDR10 | lowLatency | 110 ms | -19730 on every call (size limit) | - | - |
| H.264 720p25 | highQuality | 12.7 s (first time at 720p) | 17.3 / 132 | 106.9 (target 50) | 197 ms |
| H.264 720p25 | lowLatency | 720 ms | 3.4 / 4.0 | 541.9 (target 50) | 34 ms |

One call = one frame pair with 2 (at 25 fps: 1) interpolated frames. The time per call barely changes with the number
of interpolated frames; the flow is computed once per pair. `quality` costs 20 % more and looks no different in the
mean-value test; the engine uses `normal`.

### Live (`engine-probe smoothing`, PlaybackEngine without a window, audio running, 9-12 s)

| File | Mode | Output frames/s | late | Process CPU | RSS | Latency | Note |
|---|---|---|---|---|---|---|---|
| 1080p HDR10 | off | 24 (compressed) | 0 | 1-2 % | 60 MB | - | baseline |
| 1080p HDR10 | lowLatency | 59.2-60 | 0 of 741 | 10-11 % | 81-87 MB | 375 ms | 35.5 ms per call; seeking ok |
| 1080p HDR10 | highQuality | 59-61 | 0 of 722 | 35-42 % | 83-87 MB | 270 ms | 15-17.5 ms per call; seeking ok |
| 2160p HDR10 | off | 24 (compressed) | 0 | 1 % | 75 MB | - | |
| 2160p HDR10 | highQuality | 46-50 | 406 of 434 | 155-175 % | 132 MB | 560 ms | 50 ms per call, output queue empty; fallback after 90 late (3-5 s) |
| 2160p HDR10 | lowLatency | - | - | - | - | - | `smoothingProblem`: at most 2,073,600 pixels |
| 720p25 H.264 | lowLatency | 49.4 (target 50) | 0 | 3 % | 55 MB | 203 ms | |
| 720p25 H.264 | highQuality | 47.1 (target 50) | 0 | 39 % | 66 MB | 275 ms | |

CPU from `ps -o %cpu` (one core = 100 %). GPU: `powermetrics` needs sudo; `ioreg -c IOAccelerator` reports
"Device Utilization %" without sudo, but on this host it already shows 40-80 % without playback (other users of the
GPU), no usable difference between the runs. The time per call is the better metric.

### App (macOS, window, file over HTTP, `-diagnose`)

| Mode | Output frames in 30 s | late | Displayed frame (`displayedPixelBuffer`) |
|---|---|---|---|
| highQuality 1080p | 1799 | 19 (startup) | `RGhA 1920x1080`, transfer `SMPTE_ST_2084_PQ`, primaries `ITU_R_2020` |
| lowLatency 1080p | 1797 | 8 (startup) | `420v 1920x1080`, transfer `SMPTE_ST_2084_PQ`, primaries `ITU_R_2020` (8-bit) |
| off (comparison) | 720 compressed | 0 | `&xv0 1920x1080` (10-bit, lossy packed), transfer `SMPTE_ST_2084_PQ`, primaries `ITU_R_2020` |

All three runs played the 30-s file to `ended`; the PQ transfer function is on the displayed frame in every case.

Without a window (engine-probe, app started from the shell), `displayedPixelBuffer()` returns nil; the renderer still
consumes the frames on schedule, so engine-probe is suitable for frame rate and load.

### Frame by frame against the normal path

`smoothing-offline` additionally decodes the same 96 frames via a normal `VTDecompressionSession` in the format of the
display layer (`x420` for 10-bit) and compares:

- Passed-through frames (same PTS as a source frame) against the reference, after `VTPixelTransferSession` to `RGhA`:
  per-channel means identical, largest per-pixel deviation 0.0000. The decoder's RGBA conversion is the same
  as VideoToolbox's own, no color shift.
- Interpolated frames: per-channel mean lies between the neighbors (tolerance 0.01): 0 of 236 (1080p, both modes) and
  0 of 236 (2160p highQuality) outside.
- Attachments of all output frames: `P=2020 T=2084_PQ M=2020 Mastering=true CLL=true`, same as the reference.
- 8-bit with lowLatency: means deviate by 0.002 from the 10-bit reference (rounding), attachments identical.

### With real films (Spike 9, 08.11.2026)

Dune (2021, H.264 1080p24, AC-3 5.1) and Blade Runner 2049 (H.264 1080p24, DTS-HD MA via the DTS core), both over
HTTPS from the Pi via the library (`-title`), macOS app with window, Debug, `-diagnose`:

| Run | Duration | activeSmoothing | smoothingProblem | Dropouts | late | Lead | Process CPU |
|---|---|---|---|---|---|---|---|
| Dune, highQuality | 180 s | off | `startSession` -19730 (VTFrameProcessorUnknownError) | 0 | 0 | 2.9-4.2 s | 3.5-14.7 %, mean 6.1 % |
| Blade Runner 2049 (DTS), highQuality | 180 s | off | `startSession` -19730 | 0 | 0 | 2.5-3.2 s | 4.3-9.4 %, mean 6.4 %; DTS core 0.9 % |
| Dune, lowLatency | 120 s | off after 2 s | "Frame processor failing: 40 of 40 calls (-19740 …), smoothing switched off" | 0 | 0 | 1.3-4.2 s | 3.7-15.7 %, mean 8.1 % |

**Smoothing did not run in any of the runs.** The cause is the environment, not the code: the same VM (VirtualMac2,1,
virtual M5 Max) in which Spike 7 was measured now also returns `startSession` -19730 for
`VTFrameRateConversionConfiguration` (1080p and 2160p, both quality levels) with the state a9086a2 (Spike 7) and the
test file from back then. With `VTLowLatencyFrameInterpolationConfiguration` the session starts, but every call fails
with -19740 (VTFrameProcessorProcessingError, underlying -6). In the log: `IOServiceMatchingfailed for: AppleM2ScalerParavirtDriver`.
`isSupported` still reports yes for both.

Found along the way: there was no fallback for calls that fail permanently; only the passed-through frames arrived
(engine-probe: 12 instead of 24 frames/s). Now the engine switches off after 24 errors (more than half of the calls)
and continues playing normally, as with the fallback due to overload.

Open: repeat the measurement with real films as soon as the processor works in the VM again (or on a real Mac),
and on the Apple TV (`device-test.md`).

## Cuts (engine session 19)

Owner's finding (Blade Runner 2049, highQuality, MacBook Pro 120 Hz): at cuts, blended frames appeared, mixing the
last frame of the old shot with the first frame of the new one. The frame processor computes interpolated frames for
every pair.

**Detection** (`Smoothing/CutDetector.swift`): for each decoded frame a signature from the luma plane, 32 x 18 blocks
of 16 points each, plus a histogram with 32 bins (8 or 16 bits per value, BGRA). Sampling and comparison are
computed by the `FrameFeatures` module, with -O even in the Debug build, on its own serial queue (not in the
decoder callback; order is preserved); see "Compute time and safety net". Three measures per pair: histogram distance (half the L1 sum), mean block difference, jump in mean
brightness; value = the larger of histogram distance and three times the block difference.

| Verdict | Condition | Effect |
|---|---|---|
| `cut` | histogram distance 0.55 or more, or value 0.12 or more and at least 4 x the baseline median (at least two values) | old frame until the cut |
| `brightness_jump` | brightness jumps by 0.12 and value at least 2.5 x median | same as cut |
| `overrun` | after a cut: value 0.10 or more and 2.5 x median, at most 3 pairs | same as cut |
| `interpolieren` (interpolate) | otherwise | interpolated frames as before |

The baseline is the median of the last eight pairs (floor 0.02): fast motion raises it, a cut is an outlier. A cut
starts a new baseline; the pairs after it count against the new shot.
**At the cut**, every grid time before the first frame of the new shot shows the old frame, and from there on the new
one; the timestamps stay on the 59.94 grid (`FrameRateConverter.plan`). No processor call for this pair.
Cross-dissolves stay interpolated (each pair changes little, the processor blends smoothly), and so do fades to black.
`SMOOTHING_CUTS=0` switches detection off (for comparison).

**Calibration** with `engine-probe cuts` (decodes without the frame processor, works in the VM too) and the contact
sheet (`CUTS_FRAMES=bogen.png`: old and new frame per cut and per borderline case), 1500 frames each:

| Excerpt | Median per pair | Cuts | Remark |
|---|---|---|---|
| Blade Runner 2049 from 6020 s (fog) | 0.006 | 8 | two cuts in fog with values 0.19 and 0.25; a threshold of 0.30 missed them |
| Mad Max Fury Road from 3000 s | 0.021 | 25 | one cut at 0.15 (dark interior to face) |
| Mad Max Fury Road from 4500 s (chase, zoom on hands and eyes) | 0.016 | 15 + 1 brightness jump | without a new baseline the zoom after the cut lasted 20 pairs, now one |
| Dune from 2000 s | 0.007 | 10 | |

On the contact sheet, all detected cuts were real cuts; the borderline cases below them (up to 7.5 x median) belonged
to the same shot or were fades.

**Quality measure of the processor:** VideoToolbox provides none. `VTFrameRateConversionParameters` accepts a
precomputed flow but returns only the target frames; `VTOpticalFlow` provides forward and backward flow without a
confidence value. A check of our own (forward against backward flow) would need a second processor call per pair, where
throughput is already tight (M5 Max 113 frames/s); hence no fallback on large flow errors (docs/offen.md 0u).

**Counters:** `diagnose_read` `smoothing_numbers` (`cuts_detected`, `brightness_jumps`, `overrun`, `interpolated`,
`repeated`, `last_cut_s`, `signature_us`), HUD line "… · cuts n (repeated n, interpolated n)", `engine-probe smoothing` line `CUTS`, engine test `CutTests`
(synthetic sequence with two cuts, fast motion, flash, cross-dissolve, plan at the cut).

## Compute time and safety net (finding 8051163)

Owner's finding (Debug build 8051163, Blade Runner 2049 from 6000 s, MacBook Pro 120 Hz): highQuality was accepted
but switched off again immediately, "Device cannot keep up: 92 of 232 frames late"; with 503f73c (without cut
detection) it ran continuously.

**Compute time** (`SignatureTimingTests`, 3840 x 2160, Debug build as during development):

| | before (Swift loop in the engine module, without -O) | now (`FrameFeatures`, -O) |
|---|---|---|
| Signature 10-bit | 1334 µs per frame, in the decoder callback | 45 µs, own queue |
| Signature 8-bit | 1197 µs | 34 µs |
| Verdict per pair (comparison under the converter's lock) | 107 µs | 1.5 µs |

The whole frame is not downscaled: only 128 x 72 luma points on a fixed grid are sampled (9216 reads), and block means
and histogram are computed from them. vImage or Metal would have to read all 8 million values of a 4K frame and would
be more expensive than point sampling. Result on Blade Runner from 6020 s unchanged (8 cuts, Release 44 µs per frame).

**Safety net** (`Smoothing/SmoothingSafetyNet.swift`): previously, every late output frame since the start counted;
at 90 the engine switched off, even during startup (converter filling up, display mode switching, display briefly
dark) and on isolated outliers in a long playback. Now:

- **Startup 3 s** (and at least 60 output frames) after start, seeking, resuming after pause or buffering, and after every display mode switch
  (Mac `CGDisplaySetDisplayMode`, tvOS `AVDisplayManagerModeSwitchStart`): not evaluated, only counted.
- After that a **sliding window of 6 s**: the net only passes a verdict at 90 or more clearly late frames (more than
  one frame duration) and at least 25 % of those output; the default is to report (see second finding).
- `smoothing_numbers.safety_net` gives `verdict` (`startup`, `observed`, `disabled`), `startup_reason`,
  `too_late_in_startup`, `window_too_late`/`window_output`, `highest_share` and the `grund`; after switching off,
  the converter's last numbers remain (`converter_active: false`). Engine test `SmoothingSafetyNetTests` (startup as in
  the finding, device too slow, outliers over 20 minutes, display mode, brief dip).

**Second finding (Debug build 20c9adf):** switched off again, "90 of 90 frames late within 2 s", the renderer dropped
nothing, `without_signature` 131. Three things follow from this:

- **Compute time was not the cause.** highQuality decodes to `RGhA` (half-float RGBA); the signature read nothing for
  that (only YUV and BGRA), every frame stayed without a signature, and the 1.3 ms never occurred in this mode. As a
  result, cut detection did not work in highQuality either (`cuts_detected` 0). Now `FrameFeatures` also reads
  `RGhA` (luma as a weighted sum of the encoded values, 61 µs per 4K frame). `engine-probe cuts` with
  `CUTS_FORMAT=RGhA`: Blade Runner from 6020 s the same 8 cuts (values slightly higher), Mad Max from 4500 s 16
  instead of 15 cuts and 1 brightness jump.
- **The yardstick:** the comparison already ran against the renderer's clock (which is tied to the synchronizer), but
  every frame that arrived even one microsecond after its PTS counted; how late, nobody knew. The feeder now measures
  lateness and lead in ms; only frames that arrived more than one of their own frame durations after their PTS count
  as late. Startup ends only after 60 output frames.
- **Report only:** until the cause is clear on the device, the net reports (`verdict` "would_disable" (would switch
  off), `messages`, `grund`) and leaves smoothing on; `SMOOTHING_NETWORK=abschalten` switches off as before.

The counting is the same as in 503f73c, and apart from cut detection nothing about timestamps or flow changed in the
converter between 503f73c and 20c9adf. What is new since then (8e6878f) is that switching on smoothing in full screen
switches the display mode; `CGDisplaySetDisplayMode` pauses presentation while the clock keeps running. If the
converter, at barely more than real time, can no longer catch up on the backlog afterwards, every frame would arrive
late. This is a hypothesis; the next run shows it in `verspaetung_ms_mittel` (a few ms: just keeping pace; hundreds:
backlog) and in `startup_reason` (check "smoothing: distance to the clock" in
`cadence-check.py`).

## Latency limit, renderer view, history (finding 36bca63)

Owner's finding (Debug build 36bca63, MacBook Pro, Blade Runner 2049 highQuality, full screen 120 Hz): at the start
60/s shown, nothing dropped, but the net reported "90 of 92 frames 148 ms late"; after 7.5 minutes the renderer dropped
28.5 frames/s, 21/s shown, lateness at enqueue 796 ms. So the converter fell behind steadily: the processor runs
sequentially (`maxInFlight` 1) and managed slightly less than one pair per source frame (41.7 ms). The queues are
bounded (16 output frames, 3 pairs, 6 decodes); what grows is the distance to the clock.

- **Latency limit** (`FrameRateConverter.CatchUp`): before every pair with interpolated frames, the lead of the first
  interpolation time over the playback clock. If it is below the estimated processor time (sliding) plus one output
  frame, the converter computes no interpolated frames but places the nearest source frame on the grid (like 3:2
  without smoothing), without a processor call, until the lead is again two output frames above the limit. Better
  individual pairs without interpolated frames than everything late and dropped. `SMOOTHING_CATCH_UP=0` switches it
  off for comparison. Simulated (`LatencyLimitTests`): at 43 ms per pair, without the limit it falls more than one
  second behind within 10 minutes; with the limit every interpolated frame stays ahead of its clock time, under 5 % of
  pairs without interpolated frames; at 80 ms per pair: about every second one.
- **Safety net from the renderer's view:** late = dropped by the renderer (`AVVideoPerformanceMetrics`, every 0.5 s,
  the same source as `renderer_discarded` in the HUD), against the submitted frames; at 90 in the window and 25 % it
  switches off again (`SMOOTHING_NETWORK=melden` only reports). Without these counters it does not pass a verdict. The
  measurement at enqueue is kept separately as pipeline latency (`pipeline_*`).
- **History** every 10 s in `smoothing_numbers.history` (at most 15 minutes): pairs, interpolated, skipped,
  processor ms (mean, max), latency, signature µs, smallest lead, queues (pairs, output, decodes, sort buffer) and
  memory (phys_footprint). `cadence-check.py` prints it as a table. This way a 10-minute run shows whether the
  processor time rises over time (heat, memory) or is tight from the beginning.
- **RGhA signature and vImage:** on real material (Blade Runner, 600 frames 1080p RGhA, Release, VM) point sampling
  costs 96 µs per frame, `vImageScale_ARGB16F` to 128 x 72 1532 µs (reads all 16 MB). 2 x 2 instead of 4 x 4 points per
  block saves a third (62 µs) but shifts detection (Mad Max 15 instead of 16 cuts); stays at 4 x 4. On the
  Mac, 245 µs per source frame on its own queue is about 0.6 % of a core, irrelevant for throughput. The
  14 µs from finding 20c9adf were not a 420v measurement but the early return without a signature.
- **Debug versus Release:** the engine packages run without -O in the Debug build (only `FrameFeatures`, `FieldMath`
  and `DTSCore` with -O). Configuration **Release-Test** (scheme `Cinevia-macOS-Release-Test`): optimized like Release,
  with the test mode of the launch arguments (condition `TESTMODE`), not for App Store or direct-distribution archives.

## Automatic mode, switch, idle, cadence verdict (task Engine 18, findings 68af257 and 206b016)

The customer sets nothing. Rationale for the thresholds in `offen.md` 0v.

- **Probe** (`SmoothingRealtimeProbe`): on first launch per device and after every OS update in the background, per
  mode and class (1080p, 2160p), setup and 30 calls with synthetic frames (two interpolated frames, phases 0.4/0.8
  as for 23.976 -> 59.94), deadline 40 s per configuration, 150 s total. If the calls fail, the processor's code is
  given in the reason (`-19740 x30`). Stored in `app.smoothing.probe`; `ms_laufend` per mode and class from playback.
  `engine-probe smoothing_probe realtime` (with `SMOOTHING_PROBE_MODES=lowLatency` only one mode).
- **Choice** (`AutoSmoothing`): preferred mode (Mac/iOS highQuality, tvOS lowLatency) if it needs at most 70 % of the
  budget, otherwise the fastest one in real time (90 %); the measured value is the higher of probe and running
  measurement. Never: Dolby Vision, 48 frames/s or more, without a probe, HDR10 without a 10-bit path (lowLatency is 8-bit).
- **Switch** (`SmoothingSwitch`): change mode without a restart. From the next keyframe on, the new converter receives
  the same compressed frames; as soon as it has an output frame (threshold), the old one receives nothing more and only
  outputs what lies before the threshold; whatever the renderer already has, the new one skips. Triggers:
  fallback of the net, or running measurement above 70 % for 30 s. Target only a mode that the probe measures as faster.
- **Idle** (`FrameRateConverter.idle`): the converter outputs the source frames at their time, without the processor;
  the display stays at the smoothing rate (no HDMI change), each frame carries the distance to the following frame as
  its duration (finding 2 on 206b016: with the grid duration the renderer displayed early and dropped). Restart after
  120 s with the device calm (load, no dropped frames); after the third fallback permanently (then the display once to
  the source rate).
- **Cadence verdict** (`SmoothingSafetyNet`): dropped frames plus frames without an interpolated frame in a window of
  10 s (initially 3 s, extended after finding 2 on 206b016: short bursts tripped it); fallback at 10 % and 30 frames.
  In addition, the renderer's old verdict (6 s, 25 %). Since finding 671e162, dropped frames count only with a cause
  (at least 10 without an interpolated frame, at least 10 enqueued late, external load or thermals); without a cause
  only `cadence_without_cause` counts along, and no fallback follows from it (`offen.md` 0w (3)).
- **Load** (`SmoothingLoad`): system CPU, app, external load, thermals, low power mode per second; cause in the verdict.
- **Memory and latency:** with output 8, preroll 200 ms and 4 decodes (206b016), lead min 202 ms, latency
  321 ms, but memory still 1.1 GB and first dropped frames; hence back to 16, 6 and preroll at most
  400 ms (as in 68af257). Memory: see below (finding 671e162).

**Measurement on the Mac (finding 206b016, Mac15,7, Release-Test, Blade Runner from 1500 s, 120 Hz full screen):** probe
highQuality 1080p 30.9 ms, 2160p 80.5 ms; playback 28.1 ms mean, 49.7 max (67 %), cadence 2:292 3:3 1:3, 5746
interpolated, 760 passed through, 28 cuts, 0 pairs skipped, net 2.9 % and cadence 5.7 % respectively. lowLatency fails
there in the probe on every call (code follows with the next run).

## Spikes, memory per holder, compact output (task Engine 19, finding 671e162)

Rationale in `offen.md` 0w.

- **Spike after idle:** the first processor call after 2 min of idle took 485 ms (cold, and sent as `.sequential`
  although the pair did not follow on). Now every non-contiguous pair (after reset, idle, catch-up) goes
  with `.random`. `smoothing_numbers.peaks` (from 80 ms, the last 12) gives type, waiting output frames, memory and
  lead. The spike was absorbed by the output queue (16 frames, about 667 ms).
- **Memory:** with RGhA 1080p (16.6 MB per frame), smoothing held about 630 MB above idle (1.2-1.35 GB instead of
  653-670 MB): about 24 frames at the renderer, 16 in the output, about 10 source frames, the rest processor and pools.
  `smoothing_numbers.memory` counts per holder (`renderer`, `output`, `results`, `pairs`, `sort_buffer`,
  `decodes_in_work`) with count, MB and format, plus `process_mb`, `reason_mb` (before the converter), `setup_mb`
  and `rest_mb`.
- **Compact output** (`CompactOutput`): for SDR, a `VTPixelTransferSession` converts every output frame from RGhA
  to 420v (video range, matrix from the source, otherwise BT.709 or 601) before the queue; a quarter of the size,
  the buffers from 68af257 remain. Expected about 740 MB instead of 1.2-1.35 GB. HDR and more than 8 bits stay RGhA.
  It switches itself off if, after 120 frames, it needs more than 4 ms on average or fails (`kompakt.grund`);
  `SMOOTHING_OUTPUT_FORMAT=RGhA` switches it off for comparison. In the VM 0.93 ms on average (unit test); measurement
  on the Mac open.
- **Regular path without converter:** the duration of the compressed frames matches the PTS spacing (at most 0.71 ms,
  MKV with and without DefaultDuration, M2TS; `FrameDurationRegularPathTests`).

**Compact input (finding 405b2b6, f3583ae).** With compact output the Mac was at 864-936 MB (before 1.2-1.35
GB). The largest holder "paare 15 RGhA 237 MB" counted b of one pair and a of the following pair twice (about 8 frames);
the actual item was the format: the decoder delivered RGhA, so sort buffer, pairs and decoder pool at 16.6 MB
per 1080p frame. Now for SDR it decodes to 420v, RGhA is created only for the call (two frames, b is reused for the
following pair), and the destination pool no longer holds a minimum of 6 RGhA buffers. Expected 650-750 MB; check points
in device-test.md, decision in offen.md 0x (1).

## Start and seeking (Engine 20)

Measured per start (`PlaybackStart`, `PlaybackEngine.diagnostics().playbackStarts`): ready (demuxer), per converter
restart (setup or reset), seeking in the demuxer and buffer fill, then first frame at the renderer, clock, shown
(computed from the clock) and, with smoothing, the first interpolated frame; plus the converter's startup
(`FrameRateConverter.Startup`). `engine-probe smoothing …` prints `START`, `RESETUP`, `STARTUP`.

Where the latency at start lies and what of it is avoidable:

| Part | At start | Decision |
|---|---|---|
| First processor call after the reset (cold; 485 ms measured after idle) | the first frame waited for it | **Startup with source frames:** the first pairs go out at their time (as in idle), alongside a prewarm call with the first pair (`.random`, result discarded); interpolated frames after that. `SMOOTHING_STARTUP=sofort` for comparison |
| Continue Watching: open at 0, buffer fill, then jump to the position, buffer fill | two restarts, with smoothing two resets and startups | **`open(ab:)`**: restart directly at the position (beyond the end or in the last second: from 0) |
| Offset and image tracks from the server, one after the other after the buffer fill | clock about 210 ms after the buffer fill (demo server) | requested **in parallel with opening**; clock now about 1 ms after the buffer fill |
| Sort buffer 4 frames, 6 decodes | compute time only, the clock waits for the buffer fill | stays: on the Mac a few ms per frame (in the VM with software decoding 147 ms from the first decoded frame to the first output); smaller risks wrong order with B-pyramids |
| Preroll 400 ms at the renderer | only applies with the clock running | stays, costs nothing at start |
| Network prebuffer (3 s read beyond the target) | same as without smoothing | stays (network, not smoothing); shown as `reserve_ms` in the measurement |

"Smooth from the second keyframe on" would mean 1-10 s without interpolated frames, depending on the keyframe
spacing; the actual condition is that the processor is warm, and that is what the prewarm call measures.

In the VM (no processor, software decoding, 10.11.2026): `engine-probe smoothing long_h264_aac.mkv` (1080p 23.976)
first frame 335 ms without converter, 559 ms with (setup 59 ms, sort buffer); seeking 134 ms. App against the demo
server with a Continue Watching position: one restart, first frame 160-330 ms. Open on the Mac: first call after the
reset and the first interpolated frame (device-test.md, Mac run Engine 20).

## Stalls, clock queue, power (Engine 23)

Two stall loops on testmac (findings f657137-2 and c730204-3), both with a main thread that stood still for about 10 s:

| Finding | Cause | Decision |
|---|---|---|
| f657137-2: one processor call 6.6 s, then restarted every 5 s | `handle()` ran on the caller's thread (including the main thread), `reset()` waited under the converter lock for the lock of the compact input's GPU conversion | Handling and processor calls on their own queues, conversions under their own lock; **watchdog 500 ms** per call (`SMOOTHING_CALL_LIMIT_MS`): pair as source frame (emergency mode), idle |
| c730204-3: main thread in `setRate` -> AudioQueue `dispatch_sync`, AQServer waits for an IO cycle of the audio device | the audio device stopped delivering IO cycles; the watchdog restarted every 5 s, each `setRate` hung again | everything that reaches the AudioQueue goes on the **clock queue** (`ClockControl`, 1 s limit, `ENGINE_CLOCK_LIMIT_MS`); watchdog in levels (`StallLevel`, 60 s): restart, then smoothing off and a new audio renderer, then without audio |

The processor was innocent in c730204-3 (max 41 ms). The first trigger of the stalled audio device is open; the
diagnostics record the first four stalls (`firstStalls`). Tested in the VM with `StallTests` (processor mock, 3 s
stall) and `ClockControlTests`, `engine-probe abspielen` with audio: clock queue at most 39 ms.

**Power (iPhone/iPad):** in Low Power Mode or below 20 % battery without mains power, the automatic mode chooses no
smoothing or lets the running converter idle (no fallback); when the condition ends, it starts up again. No effect on
the Mac and Apple TV. `get_smoothing.power`, `SMOOTHING_POWER` for testing (offen.md 0y (4)).

## Remaining memory, compact HDR, audio device (task Engine 22)

Rationale in `offen.md` 0z.

- **Memory per region** (`MemoryRegions`, also without smoothing as `memory.ranges`): ledger from
  `task_vm_info` (footprint, graphics, media, neural, purgeable) and dirty pages per region by tag
  (`vm_region_recurse_64`; malloc, iosurface, ioaccelerator, coremedia, ...), 3-6 ms, at most once per second.
  IOSurface buffers count fully in the footprint, even when free in the pool.
- **Large item in the remainder:** the `ausgehaendigt` list (holder "renderer") held up to 240 output frames strongly
  (1080p 420v up to about 700 MB, since Engine 19). Now weakly; in the VM, process in steady flow 740 -> 356 MB above
  the base.
- **Pools** count live surfaces with `frei`/`neu`; in steady flow decoder about 36, compact about 50, input and
  destination 3 each. After 1.5 s without access (pause, end, buffering) and during idle, the converter flushes all four
  pools (`CVPixelBufferPoolFlush`, decoder pool via the session). A `VTPixelTransferSession` holds every destination
  surface until its own release, so flushing first puts new sessions in place. No flushing in steady flow.
- **HDR on the compact path:** for HDR10/HLG with 10 bits the decoder decodes to x420 (10-bit 4:2:0) and the
  output goes into the queue as x420 with the source's color information; RGhA only for the processor call.
  Factor 2.7 less per frame; PQ is preserved (real HDR10 bit-identical to the RGhA path). `SMOOTHING_HDR_COMPACT=0`
  for comparison.
- **Audio device without IO cycle** (finding c730204-3): on the Mac the engine checks the output device (sample time
  at 250 ms intervals, each access with a 1 s limit) 1.5 s after the start without a running clock and before the
  watchdog's levels; if faulty: choose the output device again (smoothing stays on); if still faulty after that:
  without audio, with a message to the user. `engine-probe audio_device` as an audio check before the Mac run.

## Test mode without audio, Running Man, finding 556e014-4 (task Engine 23)

Rationale in `offen.md` 1a.

- **Test mode without audio** (`-audio off`, control `app.audio_off`, `ENGINE_AUDIO_OFF=1`; Debug and Release-Test only): the
  engine does not add the audio renderer to the synchronizer at all and does not touch the audio system (no output
  device, no audio check). This way smoothing runs work on a Mac with a broken audio system. HUD and `diagnose_read`
  show "Ton aus (Testbetrieb)" (audio off, test mode) with its source. **VM A/B** (24p at 60 Hz, same file): without
  audio renderer pattern `3:60 2:59`, jitter 8.33 ms equal to the target, dropped as with audio. The clock on the
  synchronizer's timebase therefore shows the frames at the right time.
- **Window not drawn = renderer drops** (finding 556e014-4): on testmac the renderer dropped 8/s, the display clock
  delivered no samples. Reproduced in the VM with the app hidden (5.4/s dropped, visible 0.07/s).
  `diagnose.mac` gives `window_visible`, `app_active`, `screen`; `cadence-check.py` checks "display
  visible and delivering ticks" and otherwise declares cadence and dropped counts not meaningful.
- **Two watchdogs, two counters:** `smoothing_numbers.overdue_calls` counts processor calls over 500 ms
  (emergency mode, then idle; `processor_ms_max` is the real duration of the longest call, here 8178 ms); the clock
  queue counts synchronizer calls over its limit. The stall log reports both separately.
- **purgeable in the footprint:** non-volatile purgeable memory counts in the footprint, but when shown it is at the
  same time included in `intern` (or `grafik`); do not add the three (`MemoryRegionsTests.purgeableInFootprint`: 128 MB
  purgeable -> footprint, intern and purgeable each +128; set volatile -> footprint +0). New:
  `purgeable_volatile_mb`. Lever for later: set free pool buffers volatile (testmac: 61 MB free in the pools).
- **Running Man 25p:** run profiles in `cadence-check.py` (`--profile running-man`, `running-man-dvd`, also
  `blade-runner`) with target fields (content, output 50, display an integer multiple, cadence 2:2, deinterlacer, cuts)
  and `--pause`; procedure in `device-test.md` (Mac run, Engine 23).

## Power saving, volatile pool buffers (task Engine 24)

Rationale in `offen.md` 1b.

- **Idle without fallback** (`SmoothingPowerSaving`): the converter idles (source frames at their time, no processor
  call, display rate stays) when nobody sees the picture (Mac: window covered, in the Dock, app hidden, display off,
  session locked; iPhone/iPad: scene not active; Apple TV: background), when the device is hot
  (`thermalState` serious/critical; nominal/fair starts up again) or when power is short (as in Engine 21). No
  fallback, the safety net evaluates nothing during idle; startup again without a restart as soon as no reason remains.
  The app reports the display (`DisplayWatchdog`, hiding after 1 s, becoming visible immediately); thermals and
  power only with the automatic mode, the display always. `get_smoothing.power_saving` (display, thermals, reasons, idle),
  HUD "resting (window covered)", `SMOOTHING_THERMAL` for testing. Mock: 0 calls during idle
  (36 source frames), afterwards the same converter 29 again (`PowerSavingTests`).
- **Free pool buffers volatile** (`VolatilePools`, `SMOOTHING_POOL_VOLATILE`, default on): input, compact and
  destination fetch through one place; free surfaces are made volatile with `IOSurfaceSetPurgeable` (they do not count
  in the footprint), and non-volatile again when taken out; surfaces emptied by the kernel are counted in
  `by_kernel_purged` (contents undefined, the pools are pure destinations). Decoder pool untouched. VM: 10 free
  420v 1080p buffers -> footprint -29.7 MB; cost per take on 62.7 us, off 61.7 us.
  `smoothing_numbers.memory.pools.<name>.volatile_mb`, `pools_volatile`.

## Limits

- **tvOS:** only lowLatency (8-bit), from tvOS 26 on, `isSupported` and performance on the device open. The app's
  minimum version is tvOS 18; the engine checks at runtime (`#available`, `FrameRateConverter.available`).
- **4K at full size:** not in real time on the M5 Max (50-80 ms per pair at 42 ms source spacing), and even less so on
  the Apple TV. Since Engine 33, smoothing computes 4K at a working size of 1080p or 720p (section below).
- **HDR with more than 10 bits** stays at RGhA on the compact path (x420 only carries 10 bits).
- **Checking the audio device** only works on the Mac (CoreAudio); on iPhone, iPad and Apple TV there is no access to
  the output device, so the watchdog levels stay as in Engine 23.
- **Dolby Vision:** not possible. The secondary path needs decoded pixel buffers; RPU metadata and the profile 7/8
  layer model are lost in `RGhA`/`420v`. Dolby Vision stays on the normal path (Spike 4).
- **Latency:** 270-400 ms from the compressed frame to the output (sort buffer 4 frames = 167 ms, decoder, processor).
  The clock starts only after the preroll, audio and video stay in sync; seeking takes correspondingly longer.
- **First setup per size 10-13 s** (the system compiles the model), afterwards under one second. In the app this runs
  in the background; since Engine 28 alongside the buffer fill and prewarmed (section "Setup at start"), a
  progress indicator is still missing.
- **Buffer lead:** `ahead` in the diagnostics measures the compressed side; the converter adds its latency.
- **Sources at 48 fps or more** are not converted. 25 fps goes to 50, everything else to 59.94; 24.000 fps produces a
  slight beat on the 59.94 grid (2.4975 frames per source frame), as is usual on TVs.
- **Simulator:** no API, `activeSmoothing` stays `off`.

## Recommendation

1. **Done (task Engine 18):** no opt-in setting anymore, the automatic mode chooses per device and source (above).
2. **Precompute 4K and everything the device cannot handle:** the converter (offline path, currently being built by
   another strand) can use the same `FrameRateConverter` to write a second version at 59.94 fps. For that, use `quality`
   without real-time pressure, encode 10-bit via `RGhA` -> HEVC Main10 (take over the HDR10 metadata from the format
   description), store it as a second video track or a second file; the app then chooses it instead of converting live.
   The converter is already suited for this: `submit`/`finish`/`dequeue` without a renderer (this is how
   `smoothing-offline` works).
3. **Device test Apple TV:** run AO in `device-test.md` (probe, automatic mode with Blade Runner and Running Man,
   60/50 Hz, network, export; `device-test-control.py --laeufe AO`). The display criteria report the target rate.
4. **Device test iPad:** run AP (probe of both modes, ProMotion 120 or 100 Hz, memory, compact output, spikes;
   `device-test-control.py --laeufe AP`).

## How to verify

    # Cut detection on real material (without the frame processor), contact sheet for viewing
    CUTS_FRAMES=/tmp/bogen.png .build/release/engine-probe cuts "Blade Runner 2049 (2017).mkv" 6020 1500

    cd CineviaEngine
    swift run -c release engine-probe smoothing_probe
    swift run -c release engine-probe smoothing-offline ../TestData/hevc10_hdr10_ac3_aac_eac3.mkv highQuality 96
    swift run -c release engine-probe smoothing ../TestData/hevc10_hdr10_ac3_aac_eac3.mkv lowLatency 12
    SMOOTHING_SEEK=20 swift run -c release engine-probe smoothing ../TestData/hevc10_hdr10_ac3_aac_eac3.mkv highQuality 12
    SMOOTHING_DEBUG=1 …      # per pair: phases, output PTS, errors
    SMOOTHING_PTS=1 …        # smoothing-offline: complete source and output PTS sequence

    # App with window (only then does displayedPixelBuffer return anything), output to a file:
    open -n --stdout /tmp/diag.out -a <DerivedData>/Build/Products/Debug/Cinevia.app --args \
        -open http://127.0.0.1:8642/hevc10_hdr10_ac3_aac_eac3.mkv -diagnose -smoothing highQuality

## Setup at start (task Engine 28, item 2)

Finding Apple TV 10 (run AO): Running Man (720x576, 25p) after Blade Runner (1080p, working size 720p) needed
1.44 s to set up the converter (Blade Runner 0.05 s), first frame after 3.7 s. Cause: the configuration
`lowLatency 720x576 n=1` was cold. The system compiles the processor's model for every new configuration
(size, probably also the number of interpolated frames) on the first `startSession` and remembers it across process
restarts (table above: Mac 1080p 0.85 s, then 35-60 ms). The probe only warms its own classes (1280x720 and 1920x1080
with 2 interpolated frames); Blade Runner at working size 720p hits exactly one of them, an SD source or a different
aspect ratio does not. The upscaling 576p -> 720p is not the cause (576p fits into 720p, no working size), nor is the
decoder (VTDecompressionSession in milliseconds).

Previously, `restart` waited for the setup (the converter was already prepared when opening, but the format is only
fixed at the end of opening, 1.4 s under load), after which the feeder read the buffer fill (1.8 s under load): the sum.

Now (b26a906, 5b8e536, d7aa552):

| Part | What | Where |
|---|---|---|
| Alongside the buffer fill | If the converter is not ready yet, the feeder gets a `ConverterPromise`: it reads and buffers audio and compressed frames; the converter hooks in (with the switch) as soon as it is ready. The preroll waits for the setup without a deadline (as before), the deadline (5 s + prebuffer) starts afterwards; a queue that filled up while waiting only counts as buffer fill once the converter has output 4 frames. If the setup fails, the engine restarts without smoothing and does not try again for this file and this mode on every seek. | `ConverterPromise.swift`, `PlaybackEngine.restart`, `Feeder.isPrerolled` |
| Prewarming | The detail page passes the title's versions to `SmoothingService.prewarm`; for each version the engine computes the configuration as the converter would (automatic mode, working size, interpolated frames) and sets up the session once and tears it down again right away, one after another at low priority, not alongside playback, each configuration once per process. | `ConverterPrewarm.swift`, `PlaybackEngine.prewarm`, `LibraryView` |
| Measurement | `playback_start[].resume[]`: `converter_ms` (until the converter was ready), `setup_ms` (duration of the setup itself, only if the restart waited for it), `converter_parallel` (buffer fill ran in the meantime); `diagnose.prewarmed` with duration per configuration | `PlaybackStart.swift`, `AppFacade` |

Reproduced with a mock (`ConverterSetupTests`, the processor does not exist in the VM): first setup per
size 1.2 s, afterwards 20 ms. 1280x720, then 720x576, then 1280x720 again: the feeder had read 48 frames during the
setup, first frame 50 ms after the setup (previously the buffer fill would have come after it), warm 36 ms.

Expectation on the Apple TV: with the detail page before the start, `setup_ms` at start is empty or small (warm);
without it (start via the control interface, Continue Watching directly) `converter_ms` runs alongside the buffer fill and
the first frame comes after max(setup, buffer fill) instead of after the sum. A start under 1 s additionally needs fast
opening (Blade Runner 0.28 s, Running Man under load on the Pi 1.41 s). Open for the next run AO: swap the order and
compare `aufsetzen[].wandler_ms`, `setup_ms` and `prewarmed`; if it turns out that the number of interpolated
frames does not matter, only the size, one configuration per size is enough.

## 4K sources at working size (task Engine 33, item 2)

Decisions and rationale in `offen.md` 1k (2). In short: 2160p sources (SDR, 23.976 and 24p) use the same logic
as 1080p. The processor computes at 1080p or 720p, the original frames go out at full size, the
interpolated frames are upscaled to the source size.

| Part | What | Where |
|---|---|---|
| Probe (version 4) | Rows `2160p@1080p` and `2160p@720p` per mode, only if 2160p itself does not work in real time and the working size without scaling is real-time capable (otherwise a row with the reason, without measurement). Measured as in the converter: downscale one 4K frame (420v) per pair by averaging, processor, two interpolated frames back to 4K; `ms` includes everything, `ms_skalierung` the scaling share | `SmoothingRealtimeProbe.ProbeScaler` |
| Choice | per mode 1080p before 720p, the first with headroom (70 %), otherwise the first in real time (90 %); both modes (highQuality on Mac and iPad from 2160p, still not for 1080p sources); HDR only with a 10-bit processor; Dolby Vision and 48 frames/s or more never | `AutoSmoothing.candidates`, `ResolutionClass.workingSizes` |
| Converter | Decoder at source size, compact (420v, x420 for HDR: the originals keep 10 bits); the input stage downscales by averaging (`kVTDownsamplingMode_Average`) into the processor format; the output stage scales the interpolated frames with `VTPixelTransferSession` into the format of the originals (required: does not switch itself off for slowness; if it fails, the pair goes out without interpolated frames) | `FrameRateConverter`, `CompactInput(scaling:)`, `CompactOutput(required:)` |
| Memory budget | Output in the converter and preroll at the renderer together about 320 MB (`SMOOTHING_FRAME_MB`): 1080p unchanged 16 frames and 400 ms; 4K 420v 9 frames and 300 ms; 4K x420 6 frames and 200 ms (minimum values) | `FrameRateConverter.memoryBudget`, `SecondaryVideoPath.prerollS` |
| Running measurement | at working size from 2160p with scaling (`ms_per_pair_with_scaling`), stored in the row `2160p@…` | `PlaybackEngine.reportMeasurement`, `SmoothingService.recordMeasurement` |
| Visible | HUD "working size 1280x720 instead of 3840x2160, interpolated frames upscaled (… ms)"; `diagnose` `smoothing_numbers.source`, `working_size`, `upscaling`, `ms_per_pair_with_scaling`, `memory_budget`; `get_smoothing.probe[]` with the new classes and `ms_scaling` | `DiagnosticsHUD`, `AppFacade` |
| Measuring without processor | `SMOOTHING_MOCK_MS=<ms>`: mock instead of the frame processor (VM, Simulator), everything else real; `engine-probe smoothing` reports the footprint per second and, at the end, budget, holders and pools | `FrameRateConverter.environmentMock` |
| Test mode HDR 8-bit | `-smoothing-hdr-8bit` (app) or `SMOOTHING_HDR_8BIT=1`: HDR from 2160p also with the 8-bit processor at working size, originals x420 | `AutoSmoothing.hdrEightBitInWorkingSize` |

**Measured in the VM** (12.11.2026, Mac VM without frame processor, software decoding, mock 22-24 ms, without audio,
`SMOOTHING_NETWORK=melden`, `engine-probe smoothing` without UI, logs in the session):

| Source | Profile | Choice | Frames/s | Per pair with scaling | Downscale / upscale per frame | Footprint mean / peak |
|---|---|---|---|---|---|---|
| `hevc_sdr_2160p_23976.mkv` | Apple TV (finding 11 + `2160p@720p` 26.8 ms) | lowLatency 720p | 59.2 | 35.6 ms (mock 22) | 3.2 / 2.9 ms | 270 / 294 MB |
| `hevc10_hdr10_2160p_ac3.mkv` | Apple TV | off: "HDR, but only 8 bit (420v)" | - | - | - | - |
| the same with `SMOOTHING_HDR_8BIT=1` | Apple TV | lowLatency 720p, interpolated frames 8-bit | 58.6 | 32.2 ms | 2.8 / 1.8 ms | 463 / 518 MB |
| `hevc10_hdr10_2160p_ac3.mkv` | Mac (highQuality, `2160p@1080p` 26 ms) | highQuality 1080p, HDR with 10 bits | 57.9 | 36.4 ms (mock 24) | 3.7 / 2.1 ms | 508 / 535 MB |

Holders for 4K SDR: renderer 5 frames 61 MB, output 9 frames 109 MB, pairs 4 and sort buffer 4 at 56 MB each; pools:
decoder 18 surfaces 251 MB, compact 20 surfaces 238 MB (the pools include the holders). On the Apple TV the app needs
about 150-170 MB without playback (finding 11: Blade Runner 1080p 280 MB total, of which 110 MB frame buffers); 4K SDR
with smoothing would therefore be around 450 MB, HDR with the test switch around 650-700 MB, both under 800 MB. Without
smoothing, the footprint in the VM does not count the decoder surfaces (software decoder in the service process), so
there is no comparison without smoothing from the VM.
The scaling numbers are those of the paravirtual GPU; on the A15 the probe measures them (`ms_skalierung`).
