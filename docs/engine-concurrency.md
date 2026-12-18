# Engine concurrency: wait relationships and freedom from deadlock

Task Engine 27, item 2 (11.11.2026). Reason: the stall loops of findings f657137-2 (main thread waited, under the
converter's lock, for the GPU conversion behind a hanging processor call) and c730204-3 (main thread in
`setRate` -> AudioQueue `dispatch_sync`, audio device without IO cycles). This document lists every place where one part
of the engine waits for another, with its time limit and test; then the reasoning why no deadlock can arise, and the
violations this review found and fixed.

As of: after 73716ea. Tests: `ConcurrencyTests` (new), `StallTests`, `ClockControlTests`, `AudioDeviceCheckTests`.

## Rules

- **R1 Lock order without cycles.** Every lock belongs to exactly one level (below); while holding a lock, only a lock
  of a lower level is taken. A lock is never held across an `await` (`NSLock.withLock` does not take an
  asynchronous block; open `lock()`/`unlock()` pairs exist only in the converter and in `DecoderProbe` (with `defer`), all without an `await`
  in between).
- **R2 No synchronous waiting for the main thread from a callback.** Callbacks (decoder, processor, renderer,
  notifications, time observers, switch) reach the main thread only asynchronously (`DispatchQueue.main.async`,
  `Task { @MainActor }`, observers with `queue: .main`). The source code of engine, app and control contains no
  `DispatchQueue.main.sync` and no semaphore the main thread waits on (`grep` below).
- **R3 No lock across a waiting system call.** Under a lock there are only calls that do not wait for another
  thread, a queue, a device or the GPU: assignments, counters, attachments, `CMSampleBufferCreate…`,
  taking a buffer from a `CVPixelBufferPool`, `IOSurfaceSetPurgeable`. Waiting calls (`VTPixelTransferSessionTransferImage`,
  `VTDecompressionSessionWaitForAsynchronousFrames`, anything on AudioQueue, synchronizer and clock, `Task.cancel` with
  its synchronously running cancellation handlers) are outside.
- **R4 Every wait of the main thread has a limit**, or the counterpart is our own code without wait points whose
  duration is bounded. Where a system component can hang (AudioQueue, audio device, frame processor, GPU, network), a
  dedicated queue with a time limit or an `await` sits in between.

## Who works where

| Executor | What runs there |
|---|---|
| Main thread / MainActor | `PlaybackEngine` (entirely), time observers (4/s, 20/s), buffer watchdog, control facade |
| Operation chain | Tasks on the MainActor, one after another (`enqueue`): open, seek/resume, angle, close |
| Clock queue `cinevia.takt` | everything that reaches the AudioQueue: rate, `setRate`, flush, swap renderers, volume, output device |
| Feeder queue + read task | `drain` (feed renderer and converter, `requestMediaDataWhenReady`), `demuxLoop` (detached task) |
| Demuxers (actors) | Matroska, TS, PS, Blu-ray playlist; read via `BufferedReader` (unstructured read tasks) and `ByteSource` |
| Decoder callbacks | VideoToolbox threads (converter, telecine, interlacing) |
| `cinevia.smoothing.signatur` | cut detection signature and output version per decoded frame, serial |
| `cinevia.smoothing.arbeit` | `processNow` (plan pairs, emit source frames, kick off calls), watchdog, idle |
| `cinevia.smoothing.prozessor` + VT callback | processor calls (`VTFrameProcessor.process`), completion with GPU conversion of the targets |
| Conversion stages | `CompactInput`/`CompactOutput`: `VTPixelTransferSession` under their own `convertLock` |
| Global queues | teardown after `invalidate`, delayed `endSession`, time limits of `ClockControl` |
| `AudioDeviceChecker` queue | CoreAudio queries (Mac only) |
| Probe threads | `SmoothingRealtimeProbe` (own thread per configuration, the app starts them detached) |
| Control | `NWListener`/`HTTPConnection` on `control.service`, requests as tasks, tools on the MainActor |
| System | AudioQueue/AQServer, synchronizer clock, renderer, GPU, frame processor, network (URLSession) |

## Lock order (R1)

Level 1 may take level 2, never the other way round; locks of the same level are never held together.

| Level | Locks |
|---|---|
| 1 | `FrameRateConverter.lock`; `SmoothingSwitch.lock` (calls nothing under it, the converters only afterwards); `Feeder.lock`; `InverseTelecine.lock`, `Deinterlacer.lock`; subtitles (`SubtitleStore`, `ServerTextSubtitleTrack`, `ServerBitmapSubtitleTrack`); `ClockControl.lock`; `NetworkReconnect`/`FileMotion` (`lock`, observers run outside) |
| 2 | state locks of `CompactInput`/`CompactOutput` (`clear`, `state`), `VolatilePools.lock`, `PoolCounter.lock` |
| own | `convertLock` of the two conversion stages: never together with any other lock (only the conversion under it) |
| Leaf | `CallCounter.lock` (callbacks outside), `ClockControl.OnceFlag`, `IOMeter`, statistics locks |

Checked: level-2 objects never call back into the converter (no reference to it); `convertLock` is taken only in
`forProcessor`, `convert` and `clearPool`, in all three without any other lock.

## Wait relationships

"Limit" is the longest time the waiter can be stuck; "Test" makes the counterpart hang artificially.

| No. | Who waits | for what | how | Limit | Test |
|---|---|---|---|---|---|
| W1 | Main thread | clock queue (`setRate`, flush, swap renderers) | `enqueue` without waiting; `invoke` with `await` | 1 s (`ENGINE_CLOCK_LIMIT_MS`), then "hangs", watchdog in stages | `ClockControlTests.hangingCallDoesNotBlockMainThread`, `.callThatWaitsForMainThread` |
| W2 | Main thread (close, open, switch, smoothing switch) | converter teardown: running processor call, decoder | **no longer** (V2); teardown off the main thread, `endSession` after the last call | 0 (previously up to 3 s + decoder) | `ConcurrencyTests.invalidateDoesNotWaitForCall` (0.3 ms with a hanging call), `.releaseDoesNotWaitForCall` |
| W3 | Main thread (`reset`, seek) | the converter's decoder callbacks (`VTDecompressionSessionWaitForAsynchronousFrames`) | synchronous | decoder; callbacks only take the lock briefly or hand off to `signature` (since cbcd892 also without cut detection when the output is converted) | `StallTests.idleAndResetDoNotWaitForCall` (reset 0.1 ms, call still hanging) |
| W4 | Holder of the converter lock | GPU conversion of the output (`convertLock`, GPU) | **no longer** (V1); output version prepared before the lock (`Frame.output`, `forOutput`) | 0 | `.hangingOutputConversionDoesNotStopConverter` (2 s stall, slowest access 5 ms) |
| W5 | Holder of the converter lock | synchronizer clock (`CMTimebaseGetTime/Rate`) | **no longer** (V6); clock read before the lock (`readClock`, `lastClock`); `statsSnapshot` does not read the clock at all | 0 | `.hangingTickDoesNotStopConverter` |
| W6 | Main thread, feeder | converter lock (`statsSnapshot`, `idle`, `dequeue`, `isReadyForMoreMediaData`, `nextPTS`) | synchronous | short sections without wait points (R3) | `StallTests.hangingCallDoesNotStopOutput` (slowest access 0.6 ms), the three tests above |
| W7 | `smoothing.arbeit` | processor call | never synchronous; at most `maxInFlight` (1) running | watchdog 500 ms (`SMOOTHING_CALL_LIMIT_MS`), then fallback mode with source frames | `StallTests.hangingCallDoesNotStopOutput` (3 s stall, 85 pairs in fallback mode) |
| W8 | Processor completion (VT thread) | GPU conversion of the targets, then converter lock | synchronous, conversion outside the lock | GPU | (as W7) |
| W9 | `signature` queue | output conversion (GPU), then converter lock | synchronous | GPU; only stops the supply of this converter (backpressure `decodesInProgress`) | `.hangingOutputConversion…` |
| W10 | Feeder queue (`finish` at the end) | decoder, then `signature` queue (`sync {}`) | synchronous | decoder + one output conversion; the queue never waits for the feeder queue | (W9) |
| W11 | Feeder queue | renderer `enqueue`/`isReadyForMoreMediaData` (AudioQueue can hang, finding 3) | synchronous, system | none of its own; caught by W12 | - (the renderer cannot be made to hang artificially) |
| W12 | Engine (MainActor, `await`) | `Feeder.stop` (read task, feeder queue) | `await` with `ClockControl.withTimeLimit` | 2 s, then "Feeder did not stop within 2 s", the feeder is marked as stopped | `ClockControlTests.timeout` (`withTimeLimit`) |
| W13 | Engine `restart` (MainActor) | the feeder's preroll | `await` in a loop | 5 s + pre-buffer; since 73716ea also cancellation | - |
| W14 | Operation chain | running operation -> demuxer -> network (file in motion up to 5 min, reconnect 60 s, restart with announcement + 5 min) | `await` | **`close` now cancels** (V3), the cancellation propagates along the chain; seeking still waits for the file (intended) | `.closeDoesNotWaitForHangingOpen` (next open after 0.05 s; counter-check without cancellation: still "loading" after 7 s) |
| W15 | Main thread (first open) | VideoToolbox builds its decoder list (`VideoDecoderSupport.available`) | **now off the main thread** (V4): prewarming when the engine is created, `await` in open, only for MPEG-2 and VC-1 | once per process; in the VM about 30 s (`IOServiceOpen`, sample below), on the device ms | observed in the VM (sample), no repeatable test (once per process) |
| W16 | Main thread (time observers, `clockTime`), feeder | synchronizer clock (`CMTimebaseGetTime`) | synchronous, system | assumption: reads a device clock and does not wait (see "Residual risks" below); no lock held | - |
| W17 | Main thread | telecine/interlacing: `reset` (`work.sync`, decoder), `invalidate` (decoder) | synchronous | own CPU work on a few frames (sort depth), decoder; DVD on the Mac only | - (counterpart is our own code without wait points) |
| W18 | `AudioDeviceChecker` | CoreAudio (`AudioDeviceGetCurrentTime` etc.) | own queue, `await` with `withTimeLimit` | 1 s per access, then "not responding" | `AudioDeviceCheckTests.hangingAudioSystem` |
| W19 | Probe thread | processor call of the realtime probe | semaphore with deadline | 2 s per call, 40 s per configuration; runs detached, never on the main thread | - |
| W20 | Control (request task) | MainActor (tool, facade) | `await` with response deadline (`Deadline.with`, pulse `MainThreadCheck`) | **5 s** without a response from the main thread (pulse every 0.5 s), then 503 `app_not_responding` (MCP -32011, `data.reason`); in addition the tool's own deadline (10 s, some longer, 503 `app_stalled`). The call itself keeps running until the main thread is free; control holds no lock and the main thread never waits for it: no cycle | `ResponseDeadlineTests` (control: substitute main thread for REST and MCP, real main thread with `CONTROL_MAIN_THREAD_REAL=1`) |
| W21 | Teardown after `invalidate` | last processor call (`CallCounter.whenFree`) | without a thread (callback at the last completion) | 10 s (`teardownDeadlineS`), then `endSession` as before after 0.5 s | `.callCounterReportsOnce` |
| W22 | Subtitle fetcher `stop` | cancellation of the load task | `cancel` **now outside the lock** (V5) | 0 | (`ServerTextSubtitleTests`, `ServerBitmapSubtitleTests`) |

Callbacks that need the main thread (R2): time observers (`queue: .main`), `AVSampleBufferAudioRendererWasFlushedAutomatically`
(`queue: .main`), `AudioOutput` (`DispatchQueue.main.async`), `SmoothingSwitch.onSwitch` (`Task { @MainActor }`),
converter preparation (`Task.detached`, result via `await`). None of them waits for the answer.

## Why there is no deadlock

1. **Locks:** The order above is a hierarchy (level 1 -> 2, `convertLock` on its own). A cycle would need a
   holder of a lower level taking a higher one; there is none. No lock is held across an `await`.
2. **Synchronous waiting on queues:** There are three places: `signature.sync {}` from `finish` (feeder queue),
   `work.sync` in telecine/interlacing (`reset`, `finish`). The target queues do not call anything synchronously themselves and
   do not wait for any lock the caller holds at that time (`finish` and `reset` release their lock beforehand).
3. **Main thread:** waits synchronously only for decoders (W3, W17) and short lock sections (W6). The decoder callbacks
   do not need the main thread (R2) and only take locks the main thread does not hold while waiting. Everything
   else it reaches with `await` or without waiting (W1, W2, W12 to W15).
4. **System components:** Where a system component can hang, a dedicated queue with a time limit sits in between (AudioQueue:
   clock queue W1; audio device: W18; processor: watchdog W7 and teardown W21; GPU: only on queues nobody waits for
   on the main thread, W4, W8, W9). If one hangs, only that strand stops, and it is visible (`takt.haengt`,
   `overdue_calls`, stall log), instead of a watchdog repeating it in a loop (finding 3).
5. **Cycles through the main thread** (the shape of c730204-3: main thread waits for X, X waits for the main thread)
   cannot arise, because the main thread waits synchronously only for decoders and short locks, and neither ever waits
   for it. `ClockControlTests.callThatWaitsForMainThread` reproduces exactly this shape on the clock queue.

## Violations found in this review, fixed

| No. | Violation | Consequence | Fix | Commit |
|---|---|---|---|---|
| V1 | `sampleBuffer()` under the converter lock called `CompactOutput.convert` (GPU, `convertLock`) for source frames | pattern of f657137-2: main thread (`statsSnapshot`, `idle`) waited behind a GPU conversion. Not triggered in the normal flow (decoder frame already compact), but with `SMOOTHING_INPUT_FORMAT=RGhA` or without an input stage | output version prepared before the lock when sorting in (`Frame.output`), on the `signature` queue, never in the decoder callback | 2ef0425, cbcd892 |
| V2 | `invalidate()` waited up to 3 s for running calls, then for the decoder, on the main thread (close, open, switch, `deinit`) | a hanging call (6.6 s in f657137-2) blocked the main thread for 3 s; from `deinit` it waited pointlessly (callbacks with a weak `self` never count down) | synchronously only state and target pool; decoder, stage pools and `endSession` off the main thread; `CallCounter` independent of the converter | 2ef0425 |
| V3 | `close()` queued up behind an operation that was waiting on the network | the app has one engine: close and the next open waited up to 5 min (file in motion) or 60 s | `close` cancels the chain (`withTaskCancellationHandler` passes the cancellation on), waiting operations do not start, the preroll loop respects the cancellation, cancelled is not an error | 73716ea |
| V4 | first `VideoDecoderSupport.available` synchronously in open on the MainActor | VM: 30 s main thread in `IOServiceOpen` (sample `ConcurrencyTests`); short on the device, but a waiting system call | prewarming when the engine is created, `isAvailableOffMain` in open; H.264 and HEVC without a probe (otherwise every first open in the VM waited 30 s, tests with a 4 s deadline red) | 73716ea, 3c25800 |
| V5 | `Task.cancel()` under the lock of the subtitle fetchers | cancellation handlers run synchronously; harmless today without a handler of our own | outside the lock | cbcd892 |
| V6 | `CMTimebaseGetTime/Rate` under the converter lock (latency limit, startup, lead, memory state) | if the clock hangs on the audio path, the converter lock would stall with it (W6) | read the clock before the lock, under the lock the state of the round | 2ef0425 |

Sample for V4 (VM, `swift test --filter ConcurrencyTests/close`, before prewarming): main thread
`PlaybackEngine.open` (PlaybackEngine.swift:942) -> `VideoDecoderSupport.available` -> `VTDecompressionSessionCreateWithOptions`
-> `vtPopulateVideoDecoderRegistry` -> `VTParavirtualizationGuestSupportSetUpWithHandlers` -> `IOServiceOpen` ->
`mach_msg2_trap`, 2119 of 2119 samples.

## Residual risks, deliberately left as they are

- **Synchronizer clock (W16):** The engine reads `CMTimebaseGetTime` on the main thread (time observers, `clockTime`),
  and so does the feeder. If this read hangs on the audio path, the main thread would stall. Evidence against it: in sample c730204
  (10 s AudioQueue stall) only `setRate` -> `FigAudioQueuePause` -> `AudioQueueGetCurrentTime` waited, no reader of the
  timebase; the timebase follows the device clock, not the AudioQueue. It is read under no engine lock (V6), so
  such a stall would stay confined to the reader. If it did occur, the app's stutter log would show it.
- **Renderer `enqueue` (W11):** system, cannot be reproduced artificially; the feeder is written off after 2 s (W12), the
  watchdog restarts in stages (Engine 23).
- **Control (W20):** fixed in engine session 28 (575e017): if the main thread stalls for 5 s, the request responds with
  503 `app_not_responding` instead of hanging with it; `device-test-control.py` and `cadence-check.py` report this as
  "app hangs" with a timestamp. What remains: the numbers themselves (`diagnose_read`) are still only available via the main thread; a
  stall finding therefore says *that* and *since when* the app was stuck, not *where*. The hanging call runs to
  completion in the background once the main thread is free again (Swift tasks cannot be terminated from outside).
- **Unstructured read tasks** of the `BufferedReader`: cancelling the operation does not reach them; they end with
  their request or are discarded during read-ahead. They hold no lock and nobody waits for them synchronously.

## How to verify

    cd CineviaEngine
    swift test --filter 'ConcurrencyTests|StallTests|ClockControlTests|AudioDeviceCheckTests'
    swift test --filter ConverterSetupTests     # converter not yet set up: feeder keeps reading (ConverterPromise)
    cd ../CineviaControl && CONTROL_MAIN_THREAD_REAL=1 swift test --filter ResponseDeadlineTests && cd ../CineviaEngine   # W20
    # R2: no synchronous waiting for the main thread (only hits in SmoothingRealtimeProbe, own thread)
    grep -rn --include='*.swift' -E 'main\.sync|DispatchSemaphore|\.wait\(' Sources ../App/Shared ../CineviaControl/Sources
    # R3: open lock sections of the converter (all without await and without a waiting system call)
    grep -n 'lock\.lock()' Sources/CineviaEngine/Smoothing/FrameRateConverter.swift
