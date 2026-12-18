# Accessibility

As of: engine session 4 (November 2026). The goal is WCAG 2.2 AA for text and full operation
via VoiceOver, the remote (tvOS) and the keyboard (macOS). Checks run automatically with
`XCUIApplication.performAccessibilityAudit` in the simulator. This is the same audit as in Accessibility Inspector,
just from the command line.

## Procedure and commands

    # iOS (iPhone), English: library, series, detail page, settings
    TEST_RUNNER_CINEVIA_SERVER=https://<server>:48443 TEST_RUNNER_CINEVIA_PIN=<spki> TEST_RUNNER_CINEVIA_TOKEN=<read> \
      xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS -destination 'platform=iOS Simulator,name=iPhone 17' \
      -testLanguage en -testRegion US -only-testing:Cinevia-iOS-UITests/AccessibilityTests

    # against the demo server (scripts/demo-server.sh --background), series and episode from the demo catalog
    TEST_RUNNER_CINEVIA_SERVER=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_TOKEN=demo \
      TEST_RUNNER_CINEVIA_SERIE=ser-n-hafenamt-lindholm TEST_RUNNER_CINEVIA_FOLGE=tit-2102 xcodebuild test … (as above)

    # tvOS: library and detail page (FocusTests/testAudit), plus the focus tests
    … -scheme Cinevia-tvOS -destination 'platform=tvOS Simulator,name=Apple TV 4K (4th generation)' -testLanguage en

Each finding appears in the log as a line `AUDIT <screen> | <kind> | <identifier> | <label> | <description>`
(`grep '^AUDIT'`). The iOS test fails as soon as a finding shows up that is not in
`AccessibilityTests.known`. The key for this is screen, kind and identifier up to the first `:`.
The UI tests work only with identifiers (`accessibilityIdentifier`) and therefore run in any language. The audit
opens the series and episode via the app's control interface (port 47883), not by tapping: on the iPhone, tapping did not
reliably hit tiles below the visible screen.

## Colors and contrast

The system gray (`.secondary`) and the system blue reach only about 4:1 on white. The audit reports them as
"Contrast nearly passed/failed". The app therefore uses its own dynamic colors (`App/Shared/Colors.swift`):

| Color | Purpose | light | Contrast light | dark | Contrast dark |
|---|---|---|---|---|---|
| `.secondaryText` | year, runtime, remaining time, counts | #636366 | 6.0:1 on white, 5.4:1 on F2F2F7 | #A1A1A6 | 8.2:1 on black, 5.4:1 on 2C2C2E |
| `.accent` (iOS only, `.tint`) | buttons, links | #0062CC | 5.8:1 on white, 5.2:1 on F2F2F7 | #409CFF | 7.4:1 on black, 6.0:1 on 1C1C1E |
| `Color.warningText` | unreachable, not playable, expiring soon | #A84300 | 6.1:1 on white | #FFB340 | 11.8:1 on black |
| `Color.error` | errors | #C0161D | 6.2:1 on white | #FF6961 | 7.5:1 on black |
| `Color.success` | done (setup hint) | #1B7A34 | 5.1:1 on white | #4CD964 | 9.6:1 on black |
| FSK badge | 0 white, 6 #FFED00, 12 #00A651, 16 #00A0E3, 18 #E3000F | black text, white on red | 12: 6.6:1, 16: 7.1:1, 18: 4.9:1 | – | – |
| Picture of the settings page (setup card) | fixed dark background 0.16 white | text 0.96 white | 13.9:1, path 0.72 white 7.4:1 | – | – |

New UI (task Engine 51, `Palette` in `App/Shared/Colors.swift`): always dark, without a colored accent.
Computed as above (WCAG 2.x), secondary text as white #F4F5F7 blended over the background with its opacity:

| Color | Purpose | on background #07080A | on library #0C0D10 | on surface #1A1C20 |
|---|---|---|---|---|
| `Palette.text` #F4F5F7 | titles, values, button text (glass) | 18.4:1 | 17.8:1 | 15.6:1 |
| `Palette.secondary` (78 %) | meta, short text | 11.1:1 | 10.9:1 | 9.9:1 |
| `Palette.secondary2` (55 %) | year, director, column headers, count | 5.8:1 | 5.8:1 | 5.6:1 |
| White button | text #0B0C0E on #F4F5F7 | 17.9:1 | – | – |
| Badge border (55 %) | non-text contrast (WCAG 1.4.11, ≥ 3:1) | 5.8:1 | – | – |

Over the background image lie the design's two gradients (left 96 % background, bottom up to 100 %); text sits only
in the darkened areas.

- On macOS the user's accent color stays.
- On tvOS the focus comes from the system.
- Placeholder posters have a fixed dark background and therefore light text (white at least 9.1:1, year at 80 % opacity at least 6.5:1 at the lighter end of the gradient).
- The playback controls are always dark (`colorScheme .dark`).
- The values are computed according to WCAG 2.x (relative luminance).

## VoiceOver

- **Tiles:**
  - The button carries the title as its label and the subtitle line as its value (remaining time, next episode, seasons/episodes).
  - Tiles selected with the keyboard have `.isSelected`.
  - Posters are decorative (`Image(decorative:)`, `accessibilityHidden` in the header of the detail page).
- **Series and detail page:**
  - Season headers are headings (`.isHeader`, identifier `staffel:<n>`).
  - Tracks, chapters and storage locations are separate rows in the list.
- **Playback:**
  - The skip buttons say "Back/Forward 10 seconds" (plural via the catalog).
  - The position is an adjustable element: label "Position", value "x of y", swiping seeks.
  - The tracks button announces "shown/hidden".
- **Pairing:** The PIN is read digit by digit (value "1 2 3 4"), the remaining time has its own identifier.
- **Identifiers:** They stay language-independent and match `get_view` of the control interface. See docs/control.md.

## Focus on tvOS

The `FocusTests` check the focus order against a real server:

- First launch
- Library with the remote
- Series view
- Continue watching keeps focus
- Matching visible and operable

Disabled buttons cannot be focused on tvOS. "Not playable on this device" therefore stays a
focusable button without an action, otherwise the page could not be scrolled.

## Dynamic Type

- **iOS:**
  - All text uses text styles (`.caption`, `.headline` …).
  - Fixed sizes exist only via `@ScaledMetric`: tile width, PIN digits in the library and in the settings.
  - Tile names have two lines.
- **macOS:** Has no Dynamic Type; the font follows the system settings.
- **tvOS:** Fixed sizes from the system.

## Audit results

| Platform | Screen | before | now | open (not known) |
|---|---|---|---|---|
| iOS (iPhone 17, en) | Library | 28 | 8 | 0 |
| | Series | 15 | 2 | 0 |
| | Detail page | 5 | 2 | 0 |
| | Settings | 9 | 9 | 0 |
| tvOS (Apple TV 4K, en) | Library, detail page | 0 | 0 | 0 |
| iOS (iPhone 18 Pro Max, de), demo server, 09.11.2026 | Library / series / detail page / settings | – | 13 / 3 / 4 / 11 | 0 |
| iOS (iPhone 17, de), demo server, engine session 6 | Filter bar / detail with metadata / series with episode texts / locked / age rating (PIN) | – | 3 / 8 / 4 / 1 / 1 | 0 |
| tvOS (Apple TV 4K, de and en), engine session 6 | Setup card "Match frame rate and HDR" | – | 0 | 0 |

- "before" is the first run with system gray and system blue.
- Demo server: newly known are `serie element -` and `detail element -` ("Potentially inaccessible text" without an
  element). The audit reads the lettering in the demo posters; the posters are decoration and hidden from VoiceOver.
  Also newly known is `detail text-abgeschnitten -` for the plot text: in the app's screenshot it is fully
  there (four lines); the finding is triggered by hyphenation. The new technical rows (`technik:…`) produce no
  finding.
- Engine session 6 (`testAuditMetadataAndAgeRating`, demo server with made-up metadata): the audit reports the
  metadata fields (`meta:original_title`, `meta:content`, `meta:cast` …) as "Text clipped".
  The frames say otherwise: their height is lines times line height, e.g. cast two lines at 40 pt (output
  `RAHMEN` in the test). So the finding comes from line wrapping, not from truncation. What is fixed is the cause of the many line breaks:
  on the iPhone the long texts now run full width below the poster, previously in a 194 pt column.
  The contrast of "Locked by the Age Rating" is the list's section header in the system color, as in the
  settings.
- For VoiceOver the FSK badge is one element "FSK 12" (`meta:fsk`). The setup card reads the heading
  (header), the sentence, the steps individually ("1., Open “Settings”") and the picture as a description ("Picture of the
  settings page “Match Content”: Match Dynamic Range On, …"); focus is on "Open Settings".
- The counts vary between runs by one or two findings: depending on the loading state, different posters and tiles are on screen.
- The iOS UI tests also pass in German (MediaLibraryTests 4/4).

## Causes fixed

- **"From the Beginning" reported "Contrast failed":**
  - The button was **disabled** (`active: false` in `get_view`). tit-270 is MPEG-2 and not playable on iOS without the converter. The system draws disabled buttons in gray.
  - Under WCAG 1.4.3, inactive controls are exempt from contrast requirements. The audit reports them anyway, and a gray "From the Beginning" button does not say why it does not work.
  - Now iOS and macOS, like tvOS already, show the hint "Not playable on this device" in the warning color (6.1:1), with the same identifier `play:<file>`. "Resume from …" is omitted in that case.
  - `get_view` reports the same text.
  - On tvOS the focused hint sits on a white background. Measured in the store screenshot, the text there is about #A63E00: tvOS switches the focused button to the light scheme, and the warning color takes its dark variant (6.1:1).
- **"Text clipped" on "Chapters (12)" and on the hint:**
  - Both were `Label`s in a list row; the audit reports them as clipped there even though there is enough room.
  - Now there is an HStack of symbol (hidden from VoiceOver) and text, and the finding is gone.

## Known findings

The following findings remain deliberately. They are listed with their reasoning in `AccessibilityTests.known`.

| Screen | Kind | Element | Reason |
|---|---|---|---|
| Library | Contrast | tile name over poster | The audit measures against the poster image (content from the server) |
| Library | Text clipped | tile name | Truncated after two lines; the full name is in the button's VoiceOver label |
| Library | Dynamic Type | subtitle line of the continue-watching tiles | Fixed tile width in the horizontal row |
| Library | Element | name/year on the placeholder poster | Part of the tile button (label = name); does not occur in every run |
| Series | Dynamic Type | season header | The system caps list section headers |
| Series | Text clipped | "Continue with S01E02" | Button text in the header row, full in the label |
| Detail page | Dynamic Type | "Chapters (12)", reason "not playable" (caption) | Size in the list capped by the system |
| Settings | Contrast | "Done", section headers and footers | System button (glass) and system colors of the list |
| Settings | Dynamic Type | "Done", picker label, section footer | Size capped by the system |
| Settings | Text clipped | "Same as System (…)" | The picker truncates its value in the menu |
| Server status | Contrast | section headers and footers, values of LabeledContent, "Clean Up …" | System colors of the list (nearly passed), as in settings; "Log" only when scrolled under the navigation bar |
| Server status | Dynamic Type | LabeledContent, toggles, time, source rows, "Clean Up …" | Size in the list capped by the system, as in settings and jobs |
| Not playable | Text clipped | two-line section footer (no element) | System, as with age rating |
| Detail page | Text clipped | `meta:beschreibung` | Wrapped description line, like `meta:*` with metadata |
| Detail with metadata | Text clipped | `meta:*` | Wrapped text, frame height matches the lines (see above) |
| Detail with metadata | Contrast | `meta:header`, `meta:original_title`, `meta:content`, `meta:director`, on the Pi also `meta:episode` | The header sits over the background image (darkened by 0.8, blurred); the sample server delivers it since fd36184. The audit measures against the row's image layer and even reports the white plot text. Measured on the app's screenshot (09.11.2026): secondary text 7 to 9:1, white 21:1 |
| Locked | Contrast | section header "Locked by the Age Rating" | System color of the list header |
| Series, detail, convert (Engine 51) | Contrast | no element, or heading "Edition" | Text of the new UI over the background layer (image or blurred poster under the design's gradients, left 96 %/80 % background). The audit measures against the image layer without the gradients, like `metadaten kontrast meta`. Fixed rather than listed: glass buttons ("From the Beginning", "Chapters", "Add to watchlist") now sit on 75 % background under the white sheen, season headers in `Palette.text` |
| Locked, convert (Engine 51) | Text clipped | small navigation title "Title (Year)" | The large title sat over the page header, hence `.inline`; the system truncates it, the full title is in the header |
| Age rating | Text clipped | section footer "Enter the age rating PIN." | System footer of the list |
| Filter bar | as library | tiles | the same tiles, filtered |
| Card "Convert DVD" | as detail page | poster, `meta:*`, card text, "Convert", "Position 2 in the queue" | The same detail page; heading (headline), text (callout) and button in list rows, size capped by the system |
| Card with job | Contrast | no element | The audit names no element. In the app's screenshot (09.11.2026, iPhone 17) only primary text, `secondaryText` and the hourglass (hidden from VoiceOver) are on white; it probably measures the thin strokes of the symbol |
| Detail page | Dynamic Type | "From the Beginning" (`abspielen:*`) | Episode with progress (demo server, since `testAudit` takes the first series of the library): button in the list row, size capped by the system, like "Cancel Job" |
| Jobs | Dynamic Type | "Cancel Job" | Button in the list row; color `Color.error` instead of system red (the audit reported "nearly passed") |
| Jobs | Dynamic Type | section footer under "DVDs that need converting for this device" | System footer of the list, as in settings |
| Jobs | Contrast, Dynamic Type | queue, "Convert all DVDs for this device …", converter settings (toggle "Convert Only at Night", picker, section footer) | Button in the list row, labels and values of toggle and picker, section footer: system parts of the list, as in settings. Two "Contrast failed" without an element: probably picker values in the system color, as in settings |
| Sheet "Convert all DVDs" | Contrast, Dynamic Type, Text clipped | "Cancel" (toolbar), section header "Not Included", footers, "Show Details", "Convert n DVD titles" | Toolbar like "Done", buttons in list rows, system headers and footers of the list |
| Series | Dynamic Type, Text clipped | "Convert season for this device (3 DVDs)" | Button in the list row (size capped by the system). The text wraps (`fixedSize`, 331 × 42 on the iPhone 17 = two lines), the audit still reports "clipped"; covered by the known entry `serie text-abgeschnitten -` |

## Open

- **macOS UI tests:** They need Automation Mode. The owner has to enable it once (see docs/offen.md).
  Until then macOS is checked only via `get_view`, without an audit.
- **Real device:** VoiceOver has not yet been walked through by hand (owner, with the device test docs/device-test.md).
