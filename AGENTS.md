# AGENTS.md

Guide for AI assistants and coding agents (Claude Code, Codex, Copilot, Cursor and others) working with the
Cinevia apps for tvOS, iOS/iPadOS and macOS. The server has its own guide:
[cinevia/AGENTS.md](https://github.com/cinevia-app/cinevia/blob/main/AGENTS.md).

- **A. Helping a user** with the app (setup, connecting, troubleshooting, remote control) → sections 1–3.
- **B. Changing the code** → sections 4–7.

## 1. What the app is

A player for the [Cinevia server](https://github.com/cinevia-app/cinevia). It finds servers via Bonjour
(`_cinevia._tcp`), pairs with a six-digit code shown by the server, pins the
server's key, and plays files and disc images with its own engine. The app collects no data.

## 2. Helping a user

- **No server found:** same network? Local network permission granted (iOS/tvOS: Settings → Privacy →
  Local Network → Cinevia)? Server running (`systemctl status cinevia-server` on the server, or the server's MCP
  tool `diagnose`)? Otherwise enter the address by hand (`<host>:8443`).
- **No server yet:** the local setup MCP server [cinevia-setup](https://github.com/cinevia-app/cinevia-setup) installs one with the user;
  help for people: <https://juergenkoller.software/en/cinevia/support/#server>.
- **Pairing fails:** the code is valid for 5 minutes and the server shows it, not the app: at
  `https://<host>:8443/web/#/pairing` or with `sudo cinevia-server pairing show` (fallback:
  `journalctl -u cinevia-server -n 50 | grep -i pairing`). Each device gets its own code. After 5 wrong attempts,
  request a new code. The app's help links lead to the section "Pairing a device with the server" of
  <https://juergenkoller.software/en/cinevia/support/>.
- **Playback problems:** collect device, TV/receiver, file type and codecs (server tool `check_title`),
  and the app's diagnostics from its settings.
- **Bug report:** call the server's `create_report`, add the app version and device, **show the text to
  the user and ask before** filing it at https://github.com/cinevia-app/cinevia-apple/issues.

## 3. Controlling the app (REST and MCP)

The app has its own MCP endpoint for remote control (play, pause, tracks, navigation, screenshots of its
own screen). Setup, pairing and examples: [docs/mcp-app.md](docs/mcp-app.md). Only with the user's
consent; never enable LAN access on a Mac without asking.

## 4. Building and testing

Xcode (current), macOS. No simulators are needed for the checks below.

```bash
git submodule update --init                     # server packages (Dependencies/cinevia) from cinevia-app/cinevia
cp Local.xcconfig.example Local.xcconfig        # Team ID + bundle ID; never commit it
(cd CineviaEngine && swift test)                # engine
(cd CineviaControl && swift test)               # remote control, MCP, REST
for s in Cinevia-tvOS:tvOS Cinevia-iOS:iOS Cinevia-macOS:macOS; do
  xcodebuild -quiet -project Cinevia.xcodeproj -scheme "${s%%:*}" -destination "generic/platform=${s##*:}" \
    CODE_SIGNING_ALLOWED=NO build
done
```

UI tests (`Cinevia-*-UITests`) need a simulator or device; run them only when the user agrees and you change
the interface. If `project.yml` changes, run `xcodegen generate` and commit both.

## 5. Conventions

- All code, identifiers, comments, docs and commit messages are English.
  `python3 scripts/language-check.py` must report 0 findings (CI runs it).
- **Every user-visible string** in `App/Shared/Localizable.xcstrings`, complete in all 24 languages
  (`python3 scripts/localization.py check`).
- **The engine is touched only through its public interface** from the app (`PlaybackEngine`).
- **Protocol types come from the server repository** (submodule). Protocol changes start there.
- **Accessibility:** VoiceOver labels, Dynamic Type, focus on tvOS. See `docs/accessibility.md`.
- **No third-party packages** without an issue first. No analytics, ads or tracking.

## 6. Pull requests from agents

1. One pull request at a time, one topic, no sweeps or reformatting.
2. Tests run and pasted (`swift test` of the packages you touched, `xcodebuild build` for all three platforms).
3. Template filled in honestly: "tested on a real device?", "AI assistance".
4. The DCO sign-off (`git commit -s`) belongs to the human. Ask the user; do not invent a name.
5. Screenshots only with invented titles and own artwork.

## 7. Never

- Commit `Local.xcconfig`, team IDs, certificates, provisioning profiles or App Store Connect keys.
- Add decryption, keys, or instructions for circumventing copy protection to the app.
- Add real posters, stills, trailers or film files.
- Print or commit pairing tokens or the user's addresses.
