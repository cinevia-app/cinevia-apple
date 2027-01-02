# Contributing to the Cinevia apps

Thank you for helping. This guide is for people and for AI agents working on their behalf; agents also
read [AGENTS.md](AGENTS.md). Questions in English or German are welcome in
[Discussions](https://github.com/cinevia-app/cinevia/discussions).

## Before you start

- **Bugs:** use the bug report form. Attach the output of the server's `create_report` tool and the app's
  diagnostics (settings), and say which device and system version you used.
- **Playback problems** (stutter, wrong colours, audio out of sync): name the device, the TV/receiver,
  the file type (`.mkv`, Blu-ray image …) and the codecs. Never upload films or parts of them.
- **Bigger changes, new screens, engine changes:** open an issue first.
- **Protocol changes** belong to the [server repository](https://github.com/cinevia-app/cinevia).
- **Security issues:** never in public, see [SECURITY.md](SECURITY.md).

## Build and test

```bash
git submodule update --init
cp Local.xcconfig.example Local.xcconfig          # your Team ID and bundle ID (not committed)
(cd CineviaEngine && swift test)                  # engine, on macOS
(cd CineviaControl && swift test)                 # remote control / MCP of the app
xcodebuild -project Cinevia.xcodeproj -scheme Cinevia-tvOS -destination 'generic/platform=tvOS' \
  CODE_SIGNING_ALLOWED=NO build                   # likewise Cinevia-iOS, Cinevia-macOS
```

`project.yml` is the source of `Cinevia.xcodeproj`. If you change it, run `xcodegen generate` and commit
both. UI tests need simulators or devices; run them when you change the interface (`Cinevia-*-UITests`).

## Pull requests

A pull request is ready when:

1. **CI is green** (language check; build for tvOS, iOS and macOS; engine and control tests).
2. **The change has tests** where it can (engine, parsing, control); UI changes come with a short
   description or screenshot **using invented titles and own artwork only**.
3. **Tested on a real device** for anything that touches playback, and you say which one.
4. **One topic, small commits**, a description of *why*.
5. **Signed off** (`git commit -s`, Developer Certificate of Origin).
6. **No signing data:** never commit `Local.xcconfig`, team IDs, provisioning profiles or certificates.

### Rules for AI-assisted contributions

- **No pull request without a test run**; paste the summary.
- **No sweeps** (renames, reformatting, generated refactorings) unless an issue asked for them.
- **One open pull request per person or agent** until the first one is merged.
- **A human is responsible** and answers review questions.
- Maintainers may close pull requests without giving reasons.

## Not accepted

- Code under GPL/LGPL or other licences incompatible with Apache-2.0 or with the App Store.
- Decryption, keys, copy-protection circumvention, instructions for it inside the app.
- Third-party analytics, ads, tracking, accounts. The app collects no data and stays that way.
- Real film posters, stills or trailers in the repository, tests or screenshots.

## Language

All code, identifiers, comments, docs and commit messages are English. `python3 scripts/language-check.py`
checks this (CI runs it); German is allowed only in translations (`*.de.md`, the German values in the string
catalogs). The user interface speaks the 24 official languages of the EU (`Localizable.xcstrings`). A new string needs all of
them (`python3 scripts/localization.py check`); if you can only write some, say so in the pull request and we add the rest.
Issues and discussions are welcome in English or German.

## Code of conduct

[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
