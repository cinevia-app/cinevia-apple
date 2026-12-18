# UI design (approved by the owner on 11.12.2026)

Three screens for the Apple TV, each 1920×1080 points, as HTML source from the owner representative's design canvas:

| File | Screen | Content |
|---|---|---|
| `Main.dc.html` | Home | top navigation (pills), backdrop of the newest title with gradients, eyebrow, title, meta, badges, short text, Play/Details; rows "Continue Watching" (landscape, progress) and "Recently Added" (posters, cut off at the edge) |
| `Detail.dc.html` | Movie detail (The Odyssey) | full-bleed backdrop, poster 300×444, title, meta, badges, synopsis, director/cast, buttons; version picker 4K UHD / Blu-ray that switches audio, subtitles and match |
| `Library.dc.html` | Library: Movies | navigation, header with count, filter chips All/4K UHD/Blu-ray/DVD, sorting, grid of 9 columns with format badges and year |

Notes on reading:
- Dimensions are given as `position: absolute` with `left/top/width/height` in points; font sizes in px = points on tvOS.
- `/_blob/…` are placeholder images of the design canvas (posters from Wikipedia, stills from our own MKVs) and
  are not in the repo. The app uses the server's images.
- `<x-dc>`, `<helmet>`, `support.js` and `state`/`data-*` attributes belong to the design canvas (switching the version,
  filters). They only illustrate the behavior.
- Typeface in the design: Inter; in the app the system font (SF Pro).
- Colors: background #07080A, surfaces #0B0C0E/#1A1C20, text #F4F5F7, secondary text at 78 %/55 % opacity, badge border
  white 16 %, active pill white 92 % with dark text. No colored accent.

## Current screenshots

`current/` holds the screenshots of the implemented UI (task Engine 51, item 9). Captured in the simulator of this VM
against the sample server (`scripts/demo-server.sh --background`, placeholder posters) and, where reachable, read-only
against the Pi; list of files below under "Captures".

### Captures (11.12.2026, read-only against the Pi, build 13 in preparation)

| File | Device | Screen |
|---|---|---|
| `tvos-start.jpg`, `tvos-detail.jpg`, `tvos-library.jpg` | Simulator Apple TV 4K, 1920×1080 (scaled down from 3840×2160) | Home, movie detail (The Odyssey), library |
| `ipad-start.jpg`, `ipad-detail.jpg`, `ipad-library.jpg` | Simulator iPad Pro 13" (portrait, system in light mode) | as above, sidebar |
| `iphone-start.jpg`, `iphone-detail.jpg`, `iphone-library.jpg` | Simulator iPhone 17 | as above, pills at the top |
| `mac-start.jpg`, `mac-detail.jpg`, `mac-library.jpg` | Mac app, window 1280×800 | as above, sidebar |

Some of the posters on the Pi are logos (origin candidate/thumbnail of the server) and are shown in full; the
placeholders with a film icon are titles without an image. Backdrop and image credit of The Odyssey come from the server.

### Design and current state

| Place | Design | Current | Reason |
|---|---|---|---|
| Navigation tvOS | custom pill bar | system tab bar (`TabView`, Home, Movies, Series, Library, Search, Settings) | Focus, Menu button and VoiceOver from the system; looks almost the same |
| Navigation iPhone | – (only tvOS designed) | pills at the top below the navigation bar | A tab bar would need its own navigation stack per tab; the app has one (`path`, control, restoration, deep links) |
| Navigation iPad/Mac | – | sidebar with the sections | as before, platform convention |
| Badge border | README: white 16 % | white 55 % | The design's HTML source uses 55 %; 16 % only reaches 1.4:1 on #07080A and misses the non-text contrast of 3:1 (WCAG 1.4.11). 55 %: 5.8:1 (docs/accessibility.md) |
| Library format chips | All / 4K UHD / Blu-ray / DVD | only formats the app knows for every movie in the list (usually only DVD) | The server's list (`TitleSummary`) carries no tech info; 4K/Blu-ray per tile needs a list field on the server (docs/offen.md 2b). Never guessed |
| Format badge on the poster | on every tile | only when known (DVD from `conversion`, otherwise after the title has loaded) | as above |
| Hero image | still/backdrop | the server's `backdrop`, otherwise the poster heavily blurred and darkened, otherwise a calm gradient | Never a black block without a server image (item 6) |
| Title in the header | logo | logo only if `Title.images.logo` names one, otherwise title text (SF Pro, heavy) | The server only delivers logos with its new image stage |
| Series | – | series detail page in the same style, episodes as a list per season | Control, focus and "Convert season" depend on the list |
| Continue Watching card | still | `backdrop`, otherwise blurred poster with the poster on the left | The server does not deliver stills per file yet |
| TMDB notice | – | text "This product uses the TMDB API …", logo only with asset `TMDBLogo` | The TMDB logo is not in the repo (license/trademark rules, owner) |
| Typeface | Inter | SF Pro (system), sizes 1:1 on tvOS | Task |

## App icon

**Chosen by the owner on 11.12.2026:** iridescent disc behind a glossy wave. Built in with
`scripts/app-icon-install.py` from the templates in `~/Testdaten/icon/` (not in the repo; the ChatGPT source image with
baked-in corners is not used). Running it again only replaces the PNG files; names and `Contents.json` stay.
Do not run `scripts/app-icon.py` (single-color placeholders) anymore; it would overwrite the icon.

| Slot | Status |
|---|---|
| [x] iOS/iPadOS `ios-1024.png` | copy of `icon-1024.png` (full-bleed, no alpha; the system rounds it) |
| [x] macOS `mac-16…512@1x/@2x` | from `icon-master-1174.png`: rounded square 824 in 1024 (corner radius 185), border and soft shadow, as macOS 11 to 15 expect; Icon Composer not needed (deployment macOS 15) |
| [x] tvOS App Icon 400×240 @1x/@2x | three layers from `tvos-ebenen/` (owner, touched up by the owner representative): back = gradient (opaque), middle = disc, front = wave |
| [x] tvOS App Store 1280×768 | the same three layers at 1280×768 |
| [x] Top Shelf 1920×720 and wide 2320×720 @1x/@2x | from the master: disc centered at full height, gradient softly continued to the left and right, no text |
| [x] Parallax layers tvOS | delivered 11.12.2026, built in (see above) |

| Platform | Slot | Files | Dimensions | Layers |
|---|---|---|---|---|
| tvOS | `App Icon & Top Shelf Image.brandassets/App Icon.imagestack` | `Hinten` (back), `Vorn` (front) (each `Content.imageset` with @1x/@2x) | 400×240 pt (@1x 400×240, @2x 800×480 px) | 2 to 5 layers (parallax); back opaque without transparency, front with alpha; no text at the edge (safe zone approx. 10 %) |
| tvOS App Store | `…/App Icon - App Store.imagestack` | `Hinten`, `Vorn` | 1280×768 px (@1x) | as above, the same motifs |
| tvOS Top Shelf | `…/Top Shelf Image.imageset` | `1920x720@1x.png`, `@2x` (3840×1440) | 1920×720 pt | one layer; only shown if the extension provides no content |
| tvOS Top Shelf wide | `…/Top Shelf Image Wide.imageset` | `2320x720@1x.png`, `@2x` (4640×1440) | 2320×720 pt | one layer |
| iOS/iPadOS | `AppIcon.appiconset` | `ios-1024.png` | 1024×1024 px | one layer, opaque (no transparency), without rounded corners (the system rounds them); optional dark/tinted variant (iOS 18) |
| macOS | `AppIcon.appiconset` | `mac-16…mac-512` each @1x/@2x | 16, 32, 128, 256, 512 pt (up to 1024 px) | one layer with its own shape and shadow following the macOS grid (824×824 area in 1024) |
