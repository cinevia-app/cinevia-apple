# Spike 4: Dolby Vision from Matroska (Profile 5, 8.1, 7 -> 8.1)

As of 08.11.2026, measured in the macOS VM (macOS 27.2, VideoToolbox with hardware HEVC). Question: Does the system take the
Dolby Vision path when the engine plays MKV files with Dolby Vision through the display layer, and what happens
with Profile 7 from Blu-rays?

## Answer

- **Profiles 5 and 8.1 run as Dolby Vision** when the format description looks the way AVFoundation builds it
  itself from MP4. VideoToolbox then attaches `DolbyVisionRPUData` to every decoded frame, with 8.1 additionally
  `DolbyCompatibilityID`. Without the configuration (cross-check: the same track without dvvC) both are missing, and the picture
  is plain HDR10. So the system recognizes Dolby Vision by the format description, not by the data stream.
- **Profile 7 (Blu-ray, MEL and FEL)** is converted by the engine to 8.1: enhancement layer (NAL 63) removed, RPU (NAL 62)
  without the NLQ part, `disable_residual_flag = 1`, new CRC. The result is **byte for byte identical** to the reference files
  of dovi_tool (`mel_to_81.bin`, `fel_to_81.bin`). A Profile 7 stream rebuilt from the 8.1 sample then
  decodes with `DolbyVisionRPUData` like real 8.1.
- **Not yet seen on the TV.** Whether the Apple TV switches the TV to Dolby Vision with this format description
  (`AVDisplayCriteria` from the format description) is only shown by the device test (run H).

## How Apple describes Dolby Vision

Read with AVFoundation from the Jellyfin test videos (MP4), and this is how the engine now builds it from MKV:

| | Profile 5 | Profile 8.1 |
|---|---|---|
| Codec | `dvh1` (`kCMVideoCodecType_DolbyVisionHEVC`) | `hvc1` |
| Atoms (`SampleDescriptionExtensionAtoms`) | `hvcC`, `dvcC` `01 00 0a 2d 00 …` | `hvcC`, `dvvC` `01 00 10 2d 10 …` |
| Color information | none; `FullRangeVideo = 1` (IPTPQc2) | PQ, BT.2020, matrix 2020; `FullRangeVideo = 0` |
| Frame from VideoToolbox | `x420`, transfer PQ, `DolbyVisionRPUData` | `x420`, PQ/2020, `DolbyVisionRPUData`, `DolbyCompatibilityID`, `CGColorSpace` |

About `dvh1` the header says the constant selects the encoder and does not appear in the encoded content, because
for backward compatibility that is called `hvc1`. That applies to 8.x. Profile 5 is not backward compatible and also appears in
Apple's own MP4s as `dvh1`.

In Matroska the configuration is stored as `BlockAdditionMapping` with `BlockAddIDType` `dvcC` (profile up to 7) or
`dvvC` (from 8) and the 24-byte record in `BlockAddIDExtraData`. The RPU is in the frame (NAL 62), not in
`BlockAdditions`; those are still read, but carry nothing for Dolby Vision.

## What was built

| Part | File |
|---|---|
| Read/write the configuration record, profile choice (`DolbyVisionInfo`, `DolbyVisionMode`) | `CineviaEngine/Sources/CineviaEngine/Format/DolbyVision.swift` |
| RPU conversion 7 -> 8.1 (`DolbyVisionRPU.convertToProfile81`), emulation prevention | same file |
| Rewrite the frame (`DolbyVisionSampleRewriter`): remove NAL 63, convert NAL 62 | same file; called in the feeder and in `DecoderProbe` |
| Format description | `VideoFormatFactory.makeHEVCOrAVC`: `dvcC`/`dvvC` added to the atoms, P5 as `dvh1` |
| Smoothing | `FrameRateConverter` rejects Dolby Vision (`SmoothingError.dolbyVision`), playback runs normally |
| Diagnostics | `videoFormat` names the profile and rewriter counts, `displayedDolbyVision` = the displayed frame carries an RPU |
| Test data | `scripts/test-files-dv.sh` (downloads to `TestData/dv`, not checked in) |
| Tests | `CineviaEngine/Tests/CineviaEngineTests/DolbyVisionTests.swift` |

Profile choice:

| Source | Path | Format |
|---|---|---|
| 5 | Dolby Vision | `dvh1` + `dvcC` unchanged |
| 8.1, 8.2, 8.4 | Dolby Vision | `hvc1` + `dvvC` unchanged |
| 7 with RPU (MEL, FEL) | converted to 8.1 | `hvc1` + `dvvC` profile 8, compatibility 1, level as in the source |
| 4, other | base layer only | `hvc1` without DV atom, NAL 62/63 removed |

### RPU conversion

The RPU is not re-encoded but copied bit by bit (syntax per ETSI GS CCM 001). The engine reads the header,
the mapping (polynomial, MMR), the NLQ data and the DM header up to the alignment before the extension blocks and
remembers the positions. Then:

1. `el_spatial_resampling_filter_flag` to 0, `disable_residual_flag` to 1,
2. remove `nlq_method_idc` with the two NLQ pivots from the header, and the NLQ data (per component offset, `vdr_in_max`,
   slope and dead-zone threshold),
3. copy the mapping and DM header unchanged, pad again to a byte boundary before the extension blocks, take over the rest
   (extension blocks CM v2.9 and v4.0) as bytes,
4. CRC-32 (MPEG-2: polynomial 0x04C11DB7, start 0xFFFFFFFF, not reflected) over everything after the prefix 0x19
   up to the CRC, then 0x80, emulation prevention.

This is the same conversion dovi_tool performs in mode 2 (the comparison against its reference files shows it). With
FEL, picture content is lost in the process: the enhancement layer there carries real picture detail (residual signal), the
base layer alone is the disc's HDR10 picture with Dolby Vision mapping. With MEL the enhancement layer is
practically empty, nothing is lost.

If an RPU cannot be converted (partitions > 1, `coefficient_data_type` not 0, `linear_interp_flag`,
RPU without `vdr_seq_info`, wrong CRC), it is dropped; the picture remains the HDR10 base layer. The diagnostics count
this (`RPU … discarded`).

## Measurement

| File | Format | VideoToolbox | Playback (engine-probe abspielen) |
|---|---|---|---|
| `dv_P5.mkv` (Jellyfin 1080p60, 10 s) | `dvh1` + `dvcC` 5 | 48/48 decoded, hardware, `DolbyVisionRPUData` | rendering, 0 late, seeking ok |
| `dv_P8.1.mkv` | `hvc1` + `dvvC` 8.1 | 48/48, `DolbyVisionRPUData`, `DolbyCompatibilityID` | rendering, 0 late |
| `dv_P8.1.mkv` without dvvC (cross-check) | `hvc1` | 10/10, **no** DV attachments | – |
| Profile 7 replica (P8.1 frames + MEL RPU + NAL 63, `dvcC` 7.6) | `hvc1` + `dvvC` 8.1 | 30/30, 30 RPUs converted = `mel_to_81.bin`, 30 EL discarded, DV attachments | – |

Profile 7 is not available as a free sample; the replica is in the test `profile7ReplicaPlaysAs81`.

## Limits

- **No picture checked on the TV.** The attachment shows that the decoder processes the RPU. Whether the
  display layer on the Apple TV turns that into Dolby Vision output and whether `AVDisplayCriteria(refreshRate:formatDescription:)`
  switches the TV into DV mode is open (run H). On the Mac nothing can be seen in the VM.
- **Profile 5 on devices without Dolby Vision:** The base layer is IPTPQc2 and has wrong colors without DV processing.
  All supported Apple devices decode Dolby Vision (VideoToolbox reports `dvh1` with hardware); whether the
  Apple TV itself maps to HDR10/SDR for a TV without DV has to be checked on the device.
- **Blu-ray folders and M2TS:** On UHD discs the enhancement layer is a separate PID with its own RPU. Since
  Spike 10 the TS demuxer reads the RPU from the second PID and attaches it to the base frame, then proceeds as for Profile 7
  (`spike-10-disc-images.md`). Only checked on a rebuilt M2TS; a real UHD disc image is missing.
- **AVC (Profile 9) and AV1 (Profile 10)** are not built in; HEVC only.
- **FEL loses picture detail** (see above). Full reconstruction (BL + EL + NLQ) could only be done by a
  separate path via uncompressed frames; no Apple decoder can do it.
- **Smoothing** is blocked for Dolby Vision: the second video path decodes itself to RGhA or 420v and
  loses the RPU; with Profile 5 the colors would be wrong.
- **Multiple partitions, floating-point coefficients, `linear_interp_flag`** do not occur in the streams seen
  and are not converted (RPU is dropped, picture stays HDR10).
- **Track list and library:** The engine shows "Dolby Vision 8.1" or "7.6 -> 8.1" in the track details. The capabilities
  for the server (`Capabilities.hdr`) do not yet report Dolby Vision separately (negotiation, step 2).
- **No real Dolby Vision from the Pi** (09.11.2026, catalog 870f295): all 917 versions report `hdr: ["sdr"]`, none is
  HEVC or has more than 1080 lines. The rule (output Profile 5/8.1 as Dolby Vision, 7 as 8.1 without EL, smoothing
  blocked, otherwise HDR10) is thus only checked with the generated files from `scripts/test-files-dv.sh` and the rebuilt
  Profile 7 TS from Spike 10. Re-check on the Pi as soon as a UHD disc image or a DV MKV is in the archive
  (`tech.video.hdr` then contains `dolby_vision`).

## How to verify

    scripts/test-files-dv.sh                         # TestData/dv (network, ffmpeg)
    cd CineviaEngine && swift test --filter Dolby
    swift run engine-probe info ../TestData/dv/dv_P5.mkv
    swift run engine-probe decode ../TestData/dv/dv_P8.1.mkv    # "Attachments of the first frame: … DolbyVisionRPUData"
