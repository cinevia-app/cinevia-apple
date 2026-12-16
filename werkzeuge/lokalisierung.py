#!/usr/bin/env python3
"""String Catalog der App pflegen (App/Gemeinsam/Localizable.xcstrings, Basis Deutsch, dazu Englisch).

    werkzeuge/lokalisierung.py sammeln build/dd-mac build/dd-ios build/dd-tv   # Schluessel aus dem Bau uebernehmen
    werkzeuge/lokalisierung.py uebersetzen datei.json                           # Englisch (und deutsche Plurale) setzen
    werkzeuge/lokalisierung.py pruefen                                          # fehlt etwas? (Exit 1)

`sammeln` liest die .stringsdata, die Xcode beim Bauen der App-Ziele schreibt (SWIFT_EMIT_LOC_STRINGS, project.yml):
jedes SwiftUI-Literal und jedes String(localized:). Neue Schluessel kommen dazu (Deutsch = Schluessel), nicht mehr
gefundene werden entfernt. Darum alle drei Plattformen bauen (die #if-Zweige unterscheiden sich), dann sammeln.

`uebersetzen` nimmt {"Schluessel": "English"} oder fuer Plurale {"Schluessel": {"one": "...", "other": "..."}};
deutsche Plurale unter "_de": {"Schluessel": {"one": ..., "other": ...}}; "_nicht": [...] markiert Schluessel, die
nicht uebersetzt werden (Platzhalter wie "47811", Namen wie "MCP").

`pruefen` meldet Schluessel ohne Englisch, Platzhalter, die nicht zusammenpassen, und Plurale ohne "other".
"""
import glob
import json
import os
import re
import sys

WURZEL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KATALOG = os.path.join(WURZEL, "App/Gemeinsam/Localizable.xcstrings")
PLATZHALTER = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|@|lf|f|u|llu)")


def laden():
    with open(KATALOG, encoding="utf-8") as f:
        return json.load(f)


def speichern(k):
    # Wie Xcode: sortiert, zwei Leerzeichen, " : "
    text = json.dumps(k, ensure_ascii=False, indent=2, sort_keys=True, separators=(",", " : "))
    with open(KATALOG, "w", encoding="utf-8") as f:
        f.write(text + "\n")


def einheit(wert):
    return {"stringUnit": {"state": "translated", "value": wert}}


def plural(formen):
    return {"variations": {"plural": {f: einheit(v) for f, v in formen.items()}}}


def gesammelte_schluessel(ordner):
    schluessel = {}
    for dd in ordner:
        muster = os.path.join(dd, "Build/Intermediates.noindex/Cinevia.build/*/Cinevia-*.build/**/*.stringsdata")
        for datei in glob.glob(muster, recursive=True):
            if "UITests" in datei:
                continue
            with open(datei, encoding="utf-8") as f:
                d = json.load(f)
            for eintrag in d.get("tables", {}).get("Localizable", []):
                schluessel.setdefault(eintrag["key"], eintrag.get("comment") or "")
    return schluessel


def sammeln(ordner):
    gefunden = gesammelte_schluessel(ordner)
    if not gefunden:
        sys.exit("Keine .stringsdata gefunden (erst bauen, SWIFT_EMIT_LOC_STRINGS=YES)")
    k = laden()
    s = k.setdefault("strings", {})
    neu = [x for x in gefunden if x not in s]
    weg = [x for x in s if x not in gefunden]
    for x in weg:
        del s[x]
    for x, kommentar in gefunden.items():
        e = s.setdefault(x, {})
        if kommentar:
            e["comment"] = kommentar
        e.pop("extractionState", None)
        lok = e.setdefault("localizations", {})
        # Deutsch ausdruecklich, damit de.lproj entsteht (sonst faellt ein deutsches System auf Englisch)
        if "de" not in lok:
            lok["de"] = einheit(x)
    speichern(k)
    print(f"{len(gefunden)} Schluessel, {len(neu)} neu, {len(weg)} entfernt")
    for x in neu:
        print("  neu:", x)
    for x in weg:
        print("  weg:", x)


def uebersetzen(datei):
    with open(datei, encoding="utf-8") as f:
        t = json.load(f)
    k = laden()
    s = k["strings"]
    unbekannt = []
    # Platzhalter, Zahlen, Namen: nicht uebersetzen
    for x in t.pop("_nicht", []):
        if x in s:
            s[x]["shouldTranslate"] = False
        else:
            unbekannt.append(x)
    for sprache, tabelle in (("de", t.pop("_de", {})), ("en", t)):
        for x, wert in tabelle.items():
            if x not in s:
                unbekannt.append(x)
                continue
            lok = s[x].setdefault("localizations", {})
            lok[sprache] = plural(wert) if isinstance(wert, dict) else einheit(wert)
    speichern(k)
    for x in unbekannt:
        print("  nicht im Katalog:", x)


def werte(lok):
    if "stringUnit" in lok:
        return [lok["stringUnit"]["value"]]
    return [v["stringUnit"]["value"] for v in lok.get("variations", {}).get("plural", {}).values()]


def platzhalter(text):
    return sorted(re.sub(r"^%(\d+\$)?", "", p) for p in PLATZHALTER.findall(text.replace("%%", "")))


def pruefen():
    k = laden()
    fehler = []
    for x, e in sorted(k["strings"].items()):
        if e.get("shouldTranslate") is False:
            continue
        lok = e.get("localizations", {})
        if "en" not in lok:
            fehler.append(f"ohne Englisch: {x!r}")
            continue
        soll = platzhalter(x)
        for sprache in ("de", "en"):
            if sprache not in lok:
                continue
            p = lok[sprache].get("variations", {}).get("plural")
            if p is not None and "other" not in p:
                fehler.append(f"{sprache} Plural ohne other: {x!r}")
            for w in werte(lok[sprache]):
                # Plural "one" darf die Zahl weglassen ("Eine Staffel")
                if platzhalter(w) != soll and not (p is not None and w in (p.get("one", {}).get("stringUnit", {}).get("value"),)):
                    fehler.append(f"{sprache} Platzhalter {platzhalter(w)} statt {soll}: {x!r} -> {w!r}")
    for f in fehler:
        print(f)
    print(f"{len(k['strings'])} Schluessel, {len(fehler)} Befunde")
    return 1 if fehler else 0


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    befehl = sys.argv[1]
    if befehl == "sammeln":
        sammeln(sys.argv[2:] or [os.path.join(WURZEL, "build", d) for d in ("dd-mac", "dd-ios", "dd-tv")])
    elif befehl == "uebersetzen":
        uebersetzen(sys.argv[2])
    elif befehl == "pruefen":
        sys.exit(pruefen())
    else:
        sys.exit(__doc__)
