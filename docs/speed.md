# How fast the app starts and reacts

Test builds (Debug, Release-Test) measure themselves with `-speed`; the store build contains none of it. Code: `App/Shared/Speed.swift`.

| Value | From … to | Target |
|---|---|---|
| `tile`, `header_image`, `images` | process start to first tile, header picture, all visible pictures | under 1 s |
| `focus` | process start to the first focus (the remote has an effect) | under 1 s |
| `focus_ms` | press of a key to the moved focus (real keys only) | under 50 ms |
| `openings[].ms` | title chosen to its content on the page | under 100 ms |
| `sections[].gap_ms`, `openings[].gap_ms` | longest time the main thread was busy | under 100 ms |
| `headers` | titles the header showed one after another | one |

    scripts/speed-measure.py -g <UDID> [-H <Mac next to the device>] [-n 20] [--titles 8] [--label before] [-o before.json]

Each run starts the app, waits, opens titles, goes back and changes the sections; the result is appended to `Documents/Diagnostics/speed.jsonl`
(tvOS: `Library/Caches/Diagnostics`). The script prints the median and the slowest 5 %. Rules for a fair comparison: same device, same server,
Release-Test build on both sides, nobody using the device, and at least ten launches, because single launches differ by a factor of two.

Two things that mislead: the app starts in the section it was left in, so bring it to the same one before comparing launches; and launches
in quick succession reach the server's request limit (`Request limit` in its log), after which background requests wait 0.4 s each.

Apple TV 4K (1st generation), 1 January 2027, medians before and after: open a title 234 to 124 ms, open one never seen before right after the
launch 251 to 169 ms (slowest 1666 to 190 ms), return to a visited section 211-293 to 134-230 ms of main thread, press to focus 56 ms (slowest
110 ms). Most of what is left of a section change is the transition of tvOS itself.
