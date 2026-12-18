# Spike 3: Does VTDecompressionSession on tvOS accept MPEG-2?

As of 09.11.2026, **final** (confirmed on the Apple TV). Question from `analyse.md` section 12: Does the app need its own MPEG-2 decoder for DVDs and early Blu-rays?

## Answer

**No, tvOS has no MPEG-2 decoder in VideoToolbox. Shown in the tvOS Simulator and confirmed on 09.11.2026 on the
real Apple TV 4K (tvOS 27.2, `device-test.md` run C): `VTDecompressionSessionCreate` returns
-12906 there for all variants in the table below.** So the app needs its own MPEG-2 decoder (SD,
section 6.2) or the converter. The question is closed.

## Result in the simulator and on the device

`VTDecompressionSessionCreate` with `kCMVideoCodecType_MPEG2Video` ('mp2v'), 720×576:

The Apple TV column is run C of 09.11.2026 (`-decode-probe`, PROBE lines).

| Variant | tvOS Sim 27.2 | Apple TV 4K, tvOS 27.2 | iOS Sim 27.2 | macOS 27.0.1 |
|---|---|---|---|---|
| mp2v, format description from the MKV (PAR, color) | **-12906** | **-12906** | -12906 | noErr, 48/48 frames (`2vuy`) |
| mp2v without extensions | **-12906** | **-12906** | -12906 | noErr |
| mp2v, `RequireHardwareAcceleratedVideoDecoder` | -12906 | -12906 | -12906 | -12906 |
| mp2v, `EnableHardwareAcceleratedVideoDecoder = false` | -12906 | -12906 | -12906 | noErr |
| mp2v with `ConformsToMPEG2VideoProfile` (XDCAM) | -12906 | -12906 | -12906 | noErr |
| mp1v ('mp1v') | -12906 | -12906 | -12906 | noErr |
| xdv7 (XDCAM codec type) | -12906 | -12906 | -12906 | -12906 |
| avc1 for comparison | noErr | not reported (H.264/HEVC play there) | noErr | noErr |
| `VTIsHardwareDecodeSupported(mp2v)` | false | not reported | false | false |

-12906 = `kVTCouldNotFindVideoDecoderErr`: there is no decoder for the codec type. The error occurs
already when the session is created, i.e. before a frame is handed over. A wrong format description
is thus ruled out as the cause (variants without any extension fail in the same way).
On the Mac there is a pure software decoder (with hardware required: -12906).

Note: in the simulator `VTIsHardwareDecodeSupported` also reports false for H.264 and HEVC, so the
simulator's hardware values say nothing about the device. What matters is the difference:
H.264/HEVC sessions can be created and decode, MPEG-1/2 not.

**Important for the engine:** Through the display layer MPEG-2 fails *silently* on tvOS. The layer
accepts all 250 frames, the status stays `rendering`, `error` stays empty, only no frame ever
appears (`isReadyForDisplay = false`). The engine therefore checks with
`DecoderProbe.sessionStatus(for:)` when opening each video track whether a decoder exists. If not, it plays only the audio and reports
"MPEG-2: No decoder on this device (kVTCouldNotFindVideoDecoderErr -12906)".

## According to the documentation

- Apple's technical specifications for the Apple TV 4K (3rd generation, support article 111839) list as
  video formats only AVC/HEVC (SDR, HDR10, HDR10+, HLG, Dolby Vision Profile 5), H.264 Baseline and
  MPEG-4 Simple Profile. MPEG-2 is not listed.
- `kCMVideoCodecType_MPEG2Video` is in the tvOS SDK (CoreMedia, `CMFormatDescription.h`). The constant
  only denotes a format type; it says nothing about whether there is a decoder for it. There is no public
  list of decoders per platform (`VTCopyVideoEncoderList` exists only for encoders).
- In 2015 VLC excluded MPEG-2 for iOS in its VideoToolbox module, with the comment that there are
  no mp2v decoders there (vlc-devel, patch "Add VideoToolbox based decoder"). The hint comes from
  the analysis (section 6.1) and is old, but matches today's finding.
- The plugin folders of the tvOS Simulator contain no decoder bundles of their own. On the Mac they are
  in `/System/Library/Video/Plug-Ins`. That is only an indication: on the device the decoders are
  packaged differently.

## Code

`CineviaEngine/Sources/CineviaEngine/Diagnostics/DecoderProbe.swift`:

```swift
public static func sessionStatus(for format: CMVideoFormatDescription) -> OSStatus {
    var session: VTDecompressionSession?
    let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format,
                                          decoderSpecification: nil, imageBufferAttributes: nil,
                                          outputCallback: nil, decompressionSessionOut: &session)
    if let session { VTDecompressionSessionInvalidate(session) }
    return st
}
```

The variants are in `DecoderProbe.mpegVariants()`. The full probe with frames from the MKV is
`DecoderProbe.run(demuxer:track:)`.

Invocation:

    swift run --package-path CineviaEngine engine-probe vt          # Mac
    xcrun simctl launch --console-pty <device> software.juergenkoller.cinevia \
        -decode-probe http://127.0.0.1:8642/mpeg2_ac3.mkv | grep PROBE

The same probe ran unchanged on the real Apple TV (run C in `device-test.md`, 09.11.2026): app started with
`-decode-probe <url>`, PROBE lines from the console.

## Consequences

- MPEG-2 (DVDs, early Blu-rays) needs its own decoder or the converter on tvOS and iOS.
  The effort estimate in section 6.2 (3,000-4,000 lines, SD) still holds. Output as
  CVPixelBuffer into the display layer; for this the engine needs a second path "decoded frames",
  next to the path "compressed into the layer".
- On macOS VideoToolbox (software) is enough. The app can play there without its own decoder.
- Risk 2 in section 13 ("MPEG-2 on tvOS without a decoder") has thus materialized, confirmed on the device (09.11.2026).

Sources: Apple Support 111839 (Apple TV 4K, technical specifications), retrieved 08.11.2026;
vlc-devel 2015 "[PATCH] Add VideoToolbox based decoder" (mailman.videolan.org/pipermail/vlc-devel/2015-June/103525.html).
