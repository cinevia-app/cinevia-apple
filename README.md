# Cinevia for Apple TV, iPhone, iPad and Mac

**Your films, in full quality, on every Apple screen.** The Cinevia app plays the films, Blu-ray and DVD
backups on your [Cinevia server](https://github.com/cinevia-app/cinevia), with its own playback engine:
4K HDR and Dolby Vision, lossless audio passed through where your system allows it, disc menus' playlists,
chapters, every audio and subtitle track. No account, no subscription, no tracking.

<!-- BILD: Hero 1280×640, Apple TV + iPad + iPhone + Mac mit erfundenen Titeln -->
![Cinevia on Apple devices (placeholder)](docs/bilder/hero.svg)

[Website](https://cinevia-app.github.io) ·
[App Store](#app-store) ·
[Build it yourself](#build-it-yourself) ·
[Server](https://github.com/cinevia-app/cinevia) ·
[Contributing](CONTRIBUTING.md) ·
[Deutsch](#deutsch)

| Apple TV | iPhone | Mac |
|---|---|---|
| ![Apple TV (placeholder)](docs/bilder/tvos.svg) | ![iPhone (placeholder)](docs/bilder/ios.svg) | ![Mac (placeholder)](docs/bilder/macos.svg) |

## Features

- **Plays what you own, as it is:** MKV, MP4, MPEG-TS/M2TS, DVD and Blu-ray folders and `.iso`/`.img`
  disc images, straight from the server, without conversion.
- **Own engine** (`CineviaEngine`): HEVC/H.264/MPEG-2, HDR10 and Dolby Vision, frame-rate matching,
  optional motion smoothing, image subtitles (PGS, VobSub), audio offsets, AC-3, E-AC-3 and DTS.
- **A library that stays correct:** matching with evidence from the server, versions (cuts) side by side,
  series with episodes in the right order, continue watching, watch list, profiles.
- **Apple TV first:** focus engine, Top Shelf, Siri Remote gestures; also on iPhone, iPad and Mac.
- **Finds your server by itself** (Bonjour) and pairs with a six-digit code that the server shows. Several
  servers are fine. No server yet? [Set one up](https://juergenkoller.software/en/cinevia/support/#server).
- **Remote control via REST and MCP:** the app can be controlled by scripts or an AI assistant in your
  network ([docs/mcp-app.md](docs/mcp-app.md)). Off by default on the Mac, LAN-only, with pairing.
- **Private:** the app collects no data. No analytics, no ads, no third-party SDKs.

Requirements: tvOS 18, iOS/iPadOS 18, macOS 15 or later. Recommended: Apple TV 4K (2nd generation or
newer). A [Cinevia server](https://github.com/cinevia-app/cinevia) in your network (a Raspberry Pi is
enough). Without a server, the app shows a demo with invented titles.

## App Store

<!-- APP-STORE-LINK: https://apps.apple.com/app/id6846833034 (erst nach Freigabe eintragen) -->
**Cinevia in the App Store: 4.99 €, one purchase for Apple TV, iPhone, iPad and Mac.** No subscription,
no in-app purchases.

You pay for convenience, not for freedom: the App Store version installs and updates itself on all your
devices, and buying it funds the development. The code here is the same.

## Build it yourself

You need a Mac with Xcode (current version), a free or paid Apple account and the device.

```bash
git clone --recurse-submodules https://github.com/cinevia-app/cinevia-apple.git
cd cinevia-apple
cp Local.xcconfig.example Local.xcconfig     # your Team ID and your own bundle ID
open Cinevia.xcodeproj                        # scheme Cinevia-tvOS, Cinevia-iOS or Cinevia-macOS
```

- **Team ID:** Xcode → Settings → Accounts. With a free account, apps run for 7 days on your own devices,
  then build again. Apple TV needs Xcode's wireless pairing (Settings → Remotes and Devices on the TV).
- **Bundle ID:** must be your own (e.g. `com.yourname.cinevia`); the Top Shelf extension and the app group
  follow it automatically.
- `project.yml` is the source of the Xcode project: after changing it run `xcodegen generate`
  ([XcodeGen](https://github.com/yonaskolb/XcodeGen), `brew install xcodegen`).
- The server packages (`Abhaengigkeiten/…`) come as a Git submodule from the
  [server repository](https://github.com/cinevia-app/cinevia); `git submodule update --init` if you cloned
  without `--recurse-submodules`.

Command line, without signing (as in CI):

```bash
xcodebuild -project Cinevia.xcodeproj -scheme Cinevia-macOS -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO build
(cd CineviaEngine && swift test)
```

## Help from your assistant

Read [AGENTS.md](AGENTS.md) (for Claude Code, Codex, Copilot and others): building, testing, connecting the
app's MCP endpoint, writing good bug reports. Bug reports are best with the output of the server's
`bericht_erstellen` tool and the app's diagnosis from its settings.

## Contributing

Welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests need green CI, tests, and an honest
answer to "tested on a real device?" — the engine is sensitive to hardware.

## Licence

[Apache License 2.0](LICENSE), notices in [NOTICE](NOTICE). The licence does not grant rights to the name
"Cinevia" or the app icon (Apache-2.0, section 6): you are welcome to fork and publish your own build under
a different name and icon.

Made by Jürgen Koller Software GmbH. Imprint: <https://juergenkoller.software>.
Privacy: <https://cinevia-app.github.io/datenschutz/> · Support: <https://juergenkoller.software/en/cinevia/support/>

---

## Deutsch

**Deine Filme in voller Qualität auf jedem Apple-Bildschirm.** Die Cinevia-App spielt Filme, Blu-ray- und
DVD-Sicherungen von deinem [Cinevia-Server](https://github.com/cinevia-app/cinevia) ab, mit eigener
Wiedergabe-Engine: 4K HDR, Dolby Vision, alle Ton- und Untertitelspuren, Abbilder direkt. Kein Konto, kein
Abo, keine Datenerhebung.

- **App Store:** 4,99 € einmal für Apple TV, iPhone, iPad und Mac, ohne Abo und ohne In-App-Käufe.
- **Selbst bauen:** Xcode, kostenloses Apple-Konto, `Local.xcconfig` mit eigener Team-ID und Bundle-ID
  (siehe oben). Mit kostenlosem Konto läuft der Bau 7 Tage, dann neu bauen.
- **Mitmachen:** [CONTRIBUTING.md](CONTRIBUTING.md); Assistenten lesen [AGENTS.md](AGENTS.md).
- **Lizenz:** Apache-2.0. Name und Icon „Cinevia“ sind davon ausgenommen. Herausgeber: Jürgen Koller
  Software GmbH, Impressum unter <https://juergenkoller.software>.
