# Spike 1: MKV -> HEVC HDR10 via VideoToolbox -> AVSampleBufferDisplayLayer, AC-3 audio

As of 08.11.2026. Question from `analyse.md` section 12: Does path B (own demuxer, Apple decoders,
sample buffer rendering) hold up?

## Answer

**Yes, in the simulator and on the Mac.** The only open point is what reaches the TV (HDR mode, hearing
the audio); that needs the real Apple TV and has to be arranged with the owner (see `offen.md`).

| Check | tvOS Simulator 27.2 (Apple TV 4K 3rd gen.) | macOS 27.0.1 (arm64) |
|---|---|---|
| Demuxer reads tracks, Colour, Cues, chapters | yes | yes |
| `VTDecompressionSessionCreate` with hvcC + HDR10 extensions | noErr | noErr |
| 48 frames decoded, 1080p and 2160p | 48/48 | 48/48, hardware |
| Color information on the decoded frame | BT.2020, PQ, BT.2020 matrix, Mastering Display, CLL | same |
| Playback via the display layer, status | `rendering`, frame shown (`isReadyForDisplay`) | same |
| Displayed frame (`displayedPixelBuffer`) | BGRA, transfer PQ | `x420` (10 bit), transfer PQ |
| AC-3 5.1 / AAC 2.0 / E-AC-3 2.0 via AVSampleBufferAudioRenderer | `rendering`, clock runs | same |
| Seeking via Cues, audio track switch, pause, end | yes | yes |
| Reading via HTTP Range (local server) | yes, 1080p and 2160p | yes |

Numbers from the runs: seeking from 3.7 s to 17.5 s lands on the cue at 16.016 s, 38 frames are decoded
invisibly up to the target (`DoNotDisplay`), 50 audio packets discarded; after about 1 s the buffer is
full again. The demuxer reads the entire 30-s file (27 MB) over HTTP in 7 Range requests (4 MiB blocks).

## Structure that held up

    ByteSource (file | HTTP Range)
      -> BufferedReader (blocks, LRU)
      -> MatroskaDemuxer (actor)        EBML, SeekHead, Info, Tracks, Cues, chapters, Cluster, Lacing
      -> VideoFormatFactory              hvcC as atom + color information -> CMVideoFormatDescription
         AudioFormatFactory              AC-3/E-AC-3 (header of the first frame), AAC (esds cookie)
      -> SampleBufferFactory             CMSampleBuffer (PTS only; Matroska has no DTS)
      -> Feeder (per start point)        bounded queues, requestMediaDataWhenReady
      -> AVSampleBufferDisplayLayer.sampleBufferRenderer  (decodes with VideoToolbox)
         AVSampleBufferAudioRenderer
         AVSampleBufferRenderSynchronizer (clock comes from the audio)

**Decoding:** The engine hands the compressed frames to the display layer; it decodes internally with
VideoToolbox and keeps the HDR information of the format description. A separate `VTDecompressionSession`
is used only for checking (`DecoderProbe`, when opening and in the spike). Reason: with its own session
the app would have to order frames by PTS itself, pass on color attachments and ensure HDR output
itself; the layer already does that. Whether this is enough for Dolby Vision (Spike 4) is open.

**HDR metadata:** Order of the sources; whatever is missing is filled in by the next one:

1. Matroska `Colour` (Primaries, TransferCharacteristics, MatrixCoefficients, Range, MaxCLL/MaxFALL,
   MasteringMetadata). Mastering is converted into the 24 bytes of SEI 137 (order G, B, R;
   chromaticity in 0.00002, luminance in 0.0001 cd/m²).
2. SEI NAL units in the hvcC (Mastering Display 137, Content Light Level 144).
3. VUI of the parameter sets, read via `CMVideoFormatDescriptionCreateFromHEVCParameterSets`.

Cross-check: for the test file the mastering bytes from the container and from the SEI are identical
(`33c286c41d4c0bb884d03e803d1340420098968000000001`). The file `hevc10_hdr10_only_bitstream.mkv`
has no MasteringMetadata in the container and arrives at the same result via path 2.

**tvOS: display criteria.** The app sets `AVDisplayCriteria(refreshRate:formatDescription:)` on the
window's `avDisplayManager` so that the Apple TV switches to HDR10 and the frame rate with "Match Content".
For this AVKit has to be linked explicitly; otherwise `UIWindow.avDisplayManager` is missing at
runtime (crash "unrecognized selector", seen in the simulator). The effect can only be checked on the real device.

## Test files

`scripts/test-files.sh` (ffmpeg from Homebrew, tool only) creates in `TestData/`:

| File | Content |
|---|---|
| `hevc10_hdr10_ac3_aac_eac3.mkv` | HEVC Main10 1080p23.976 HDR10 (Colour + Mastering in the container), AC-3 5.1 440 Hz, AAC 2.0 660 Hz, E-AC-3 2.0 880 Hz, SRT, 3 chapters, 30 s |
| `hevc10_hdr10_only_bitstream.mkv` | as above, Mastering/CLL only in SEI |
| `hevc10_hdr10_2160p_ac3.mkv` | HEVC Main10 2160p HDR10, AC-3 5.1, 10 s |
| `h264_aac.mkv` | H.264 720p25, AAC 2.0 |
| `mpeg2_ac3.mkv`, `mpeg2.m2v` | MPEG-2 720×576 (DVD-like), AC-3, for Spike 3 |

The test tones differ in frequency so that you can hear at the TV which audio track is playing.
ffmpeg does not write lacing or live files (unknown sizes); for those
`DemuxerSyntheticTests` builds its own files in memory.

## How to verify

    cd CineviaEngine && swift test                       # 28 tests, also against TestData/
    swift run engine-probe info ../TestData/hevc10_hdr10_ac3_aac_eac3.mkv
    swift run engine-probe decode ../TestData/hevc10_hdr10_ac3_aac_eac3.mkv
    swift run engine-probe abspielen ../TestData/hevc10_hdr10_ac3_aac_eac3.mkv

    scripts/range-server.py &                           # http://127.0.0.1:8642/<file>
    xcrun simctl launch --console-pty <tvOS-device> software.juergenkoller.cinevia \
        -open http://127.0.0.1:8642/hevc10_hdr10_ac3_aac_eac3.mkv -diagnose -sequence \
        | scripts/diagnostics-read.py

## What the spike does not answer

- Does the TV switch to HDR10 mode on the Apple TV, and does the picture look right (comparison with
  Infuse on the same TV, risk "HDR signaling" from section 13)?
- Does AC-3 5.1 arrive at the receiver as multichannel (the renderer decodes to LPCM)?
- Performance with real UHD remuxes (50-80 Mbit/s, clusters of several MB) over the home network.
- Subtitles are read but not yet displayed.
