#!/usr/bin/env python3
"""Meldungscodes des Servers fuer die App: String Catalog App/Gemeinsam/Meldungen.xcstrings (Tabelle "Meldungen").

    werkzeuge/meldungen.py erzeugen     # Katalog aus werkzeuge/meldungen/uebersetzung.json schreiben
    werkzeuge/meldungen.py pruefen      # jeder Code des Servers uebersetzt, Platzhalter gleich, Katalog aktuell (Exit 1)

Die Codes und deutschen Vorlagen des Servers stehen in Abhaengigkeiten/filmhort/FilmhortProtokoll/.../Meldung.swift
(protokoll/meldungen.md). uebersetzung.json haelt je Code [Deutsch mit Umlauten, Englisch]; `{name}` wie beim Server,
die App setzt die Werte ein (ServerMeldung.swift). Eintraege mit Punkt im Namen (zusatz.*) sind Ergaenzungen der App.
Neue Codes des Servers: pruefen nennt sie; in uebersetzung.json eintragen, dann erzeugen.
"""
import json, os, re, sys

HIER = os.path.dirname(os.path.abspath(__file__))
WURZEL = os.path.dirname(HIER)
SERVER = os.path.join(WURZEL, "Abhaengigkeiten/filmhort/FilmhortProtokoll/Sources/FilmhortProtokoll/Meldung.swift")
UEBERSETZUNG = os.path.join(HIER, "meldungen", "uebersetzung.json")
KATALOG = os.path.join(WURZEL, "App/Gemeinsam/Meldungen.xcstrings")


def server():
    s = open(SERVER, encoding="utf-8").read()
    return dict(re.findall(r'^        "([a-z0-9_]+)": "((?:[^"\\]|\\.)*)",$', s, re.M))


def namen(t):
    return set(re.findall(r"\{([a-z0-9_]+)\}", t))


def katalog(u):
    strings = {}
    for code in sorted(u):
        de, en = u[code]
        strings[code] = {"extractionState": "manual", "localizations": {
            "de": {"stringUnit": {"state": "translated", "value": de}},
            "en": {"stringUnit": {"state": "translated", "value": en}}}}
    return json.dumps({"sourceLanguage": "de", "strings": strings, "version": "1.0"}, ensure_ascii=False, indent=2,
                      separators=(",", " : ")) + "\n"


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("erzeugen", "pruefen"):
        sys.exit(__doc__)
    s = server()
    u = json.load(open(UEBERSETZUNG, encoding="utf-8"))
    befunde = []
    for code, vorlage in s.items():
        if code not in u:
            befunde.append("fehlt: %s (%s)" % (code, vorlage))
            continue
        for sprache, t in zip(("de", "en"), u[code]):
            if namen(t) != namen(vorlage):
                befunde.append("Platzhalter %s %s: %s statt %s" % (code, sprache, sorted(namen(t)), sorted(namen(vorlage))))
    for code in u:
        if code not in s and "." not in code:
            befunde.append("nicht mehr beim Server: %s" % code)
    if sys.argv[1] == "erzeugen":
        open(KATALOG, "w", encoding="utf-8").write(katalog(u))
        print("%d Eintraege in %s" % (len(u), os.path.relpath(KATALOG, WURZEL)))
    elif not os.path.exists(KATALOG) or open(KATALOG, encoding="utf-8").read() != katalog(u):
        befunde.append("Katalog veraltet: werkzeuge/meldungen.py erzeugen")
    for b in befunde:
        print(b)
    print("%d Codes beim Server, %d uebersetzt, %d Befunde" % (len(s), len([c for c in u if c in s]), len(befunde)))
    sys.exit(1 if befunde else 0)


if __name__ == "__main__":
    main()
