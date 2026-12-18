#!/usr/bin/env python3
"""Maintain the app's string catalog (App/Shared/Localizable.xcstrings, source language English, plus German).

    scripts/localization.py collect build/dd-mac build/dd-ios build/dd-tv   # take the keys over from the build
    scripts/localization.py translate file.json                             # set German (and English plurals)
    scripts/localization.py check                                           # anything missing? (exit 1)

The keys are the English source texts. `collect` reads the .stringsdata that Xcode writes when building the app
targets (SWIFT_EMIT_LOC_STRINGS, project.yml): every SwiftUI literal and every String(localized:). New keys are added
(English = key, nothing else to set), keys no longer found are removed. So build all three platforms (the #if branches
differ), then collect.

`translate` takes {"key": "German"} or for plurals {"key": {"one": "...", "other": "..."}}; English plurals under
"_en": {"key": {"one": ..., "other": ...}}; "_skip": [...] marks keys that are not translated (placeholders like
"47811", names like "MCP").

`check` reports keys without German, placeholders that do not match the key, and plurals without "other".

    --catalog PATH   another catalog with English source (default App/Shared/Localizable.xcstrings)
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = os.path.join(ROOT, "App/Shared/Localizable.xcstrings")
SOURCE = "en"
TARGET = "de"
PLACEHOLDER = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|@|lf|f|u|llu)")


def load():
    with open(CATALOG, encoding="utf-8") as f:
        k = json.load(f)
    if k.get("sourceLanguage") != SOURCE:
        sys.exit("%s: source language %r, expected %r" % (os.path.relpath(CATALOG, ROOT), k.get("sourceLanguage"), SOURCE))
    return k


def save(k):
    # Like Xcode: sorted, two spaces, " : "
    text = json.dumps(k, ensure_ascii=False, indent=2, sort_keys=True, separators=(",", " : "))
    with open(CATALOG, "w", encoding="utf-8") as f:
        f.write(text + "\n")


def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}


def plural(forms):
    return {"variations": {"plural": {f: unit(v) for f, v in forms.items()}}}


def collected_keys(folders):
    keys = {}
    for dd in folders:
        pattern = os.path.join(dd, "Build/Intermediates.noindex/Cinevia.build/*/Cinevia-*.build/**/*.stringsdata")
        for path in glob.glob(pattern, recursive=True):
            if "UITests" in path:
                continue
            with open(path, encoding="utf-8") as f:
                d = json.load(f)
            for entry in d.get("tables", {}).get("Localizable", []):
                keys.setdefault(entry["key"], entry.get("comment") or "")
    return keys


def collect(folders):
    found = collected_keys(folders)
    if not found:
        sys.exit("No .stringsdata found (build first, SWIFT_EMIT_LOC_STRINGS=YES)")
    k = load()
    s = k.setdefault("strings", {})
    new = [x for x in found if x not in s]
    gone = [x for x in s if x not in found]
    for x in gone:
        del s[x]
    for x, comment in found.items():
        e = s.setdefault(x, {})
        if comment:
            e["comment"] = comment
        e.pop("extractionState", None)
        # The key is the English text: no "en" entry needed (Xcode creates en.lproj from the source language).
        # German comes with translate; until then check reports the key.
    save(k)
    print(f"{len(found)} keys, {len(new)} new, {len(gone)} removed")
    for x in new:
        print("  new:", x)
    for x in gone:
        print("  removed:", x)


def translate(path):
    with open(path, encoding="utf-8") as f:
        t = json.load(f)
    k = load()
    s = k["strings"]
    unknown = []
    # Placeholders, numbers, names: do not translate
    for x in t.pop("_skip", []):
        if x in s:
            s[x]["shouldTranslate"] = False
        else:
            unknown.append(x)
    for language, table in ((SOURCE, t.pop("_en", {})), (TARGET, t)):
        for x, value in table.items():
            if x not in s:
                unknown.append(x)
                continue
            loc = s[x].setdefault("localizations", {})
            loc[language] = plural(value) if isinstance(value, dict) else unit(value)
    save(k)
    for x in unknown:
        print("  not in the catalog:", x)


def values(loc):
    if "stringUnit" in loc:
        return [loc["stringUnit"]["value"]]
    return [v["stringUnit"]["value"] for v in loc.get("variations", {}).get("plural", {}).values()]


def placeholders(text):
    return sorted(re.sub(r"^%(\d+\$)?", "", p) for p in PLACEHOLDER.findall(text.replace("%%", "")))


def check():
    k = load()
    findings = []
    for x, e in sorted(k["strings"].items()):
        if e.get("shouldTranslate") is False:
            continue
        loc = e.get("localizations", {})
        if TARGET not in loc:
            findings.append(f"without German: {x!r}")
            continue
        expected = placeholders(x)
        for language in (TARGET, SOURCE):
            if language not in loc:
                continue
            p = loc[language].get("variations", {}).get("plural")
            if p is not None and "other" not in p:
                findings.append(f"{language} plural without other: {x!r}")
            for v in values(loc[language]):
                # Plural "one" may leave out the number ("One season")
                if placeholders(v) != expected and not (p is not None and v in (p.get("one", {}).get("stringUnit", {}).get("value"),)):
                    findings.append(f"{language} placeholders {placeholders(v)} instead of {expected}: {x!r} -> {v!r}")
    for f in findings:
        print(f)
    print(f"{len(k['strings'])} keys, {len(findings)} findings")
    return 1 if findings else 0


if __name__ == "__main__":
    args = sys.argv[1:]
    if "--catalog" in args:
        i = args.index("--catalog")
        CATALOG = os.path.abspath(args[i + 1])
        del args[i:i + 2]
    if not args:
        sys.exit(__doc__)
    command = args[0]
    if command == "collect":
        collect(args[1:] or [os.path.join(ROOT, "build", d) for d in ("dd-mac", "dd-ios", "dd-tv")])
    elif command == "translate":
        translate(args[1])
    elif command == "check":
        sys.exit(check())
    else:
        sys.exit(__doc__)
