#!/usr/bin/env python3
"""Erzeugt App/Gemeinsam/CockpitSeite.swift aus werkzeuge/cockpit/ (index.html, cockpit.css, cockpit.js).

Die App liefert die Cockpit-Seite im Testbetrieb selbst aus (/cockpit/, Auftrag Engine 47). Die Dateien stehen
dafuer als Zeichenketten im Quelltext, hinter `#if DEBUG || TESTBETRIEB`: der Kundenbuild enthaelt sie nicht.

    werkzeuge/cockpit-seite.py            # neu erzeugen (nach jeder Aenderung an werkzeuge/cockpit/)
    werkzeuge/cockpit-seite.py --pruefen  # 0, wenn die Datei zum Stand der Seite passt, sonst 1
"""
import os
import sys

HIER = os.path.dirname(os.path.abspath(__file__))
ZIEL = os.path.join(os.path.dirname(HIER), "App", "Gemeinsam", "CockpitSeite.swift")
DATEIEN = (("index.html", "text/html; charset=utf-8"), ("cockpit.css", "text/css; charset=utf-8"),
           ("cockpit.js", "text/javascript; charset=utf-8"))


def erzeuge():
    teile = []
    for name, mime in DATEIEN:
        text = open(os.path.join(HIER, "cockpit", name), encoding="utf-8").read()
        if name == "cockpit.js":
            # Die App-Kopie kennt ihre Betriebsart (keine Anfrage an lokal/info, die die App nicht hat: 404)
            alt = 'const BETRIEB = "erkennen";'
            assert text.count(alt) == 1, "BETRIEB-Zeile in cockpit.js fehlt"
            text = text.replace(alt, 'const BETRIEB = "app";')
        rauten = "#"
        while '"""' + rauten in text or "\\" + rauten in text:
            rauten += "#"
        teile.append('        "%s": SteuerSeite(mime: "%s", text: %s"""\n%s\n"""%s),' % (name, mime, rauten, text.rstrip("\n"), rauten))
    return ("// ERZEUGT von werkzeuge/cockpit-seite.py aus werkzeuge/cockpit/ -- nicht von Hand aendern.\n"
            "// Nur im Testbetrieb: der Kundenbuild enthaelt die Seite nicht und liefert /cockpit/ nicht aus.\n"
            "// swiftlint:disable all\n"
            "#if DEBUG || TESTBETRIEB\n"
            "import FilmhortSteuerung\n\n"
            "enum CockpitSeite {\n"
            "    static let dateien: [String: SteuerSeite] = [\n" + "\n".join(teile) + "\n    ]\n}\n#endif\n")


def main():
    neu = erzeuge()
    if "--pruefen" in sys.argv[1:]:
        alt = open(ZIEL, encoding="utf-8").read() if os.path.exists(ZIEL) else ""
        if alt != neu:
            print("App/Gemeinsam/CockpitSeite.swift passt nicht zu werkzeuge/cockpit/: werkzeuge/cockpit-seite.py")
            return 1
        print("CockpitSeite.swift passt.")
        return 0
    with open(ZIEL, "w", encoding="utf-8") as f:
        f.write(neu)
    print("geschrieben: %s (%d Zeichen)" % (os.path.relpath(ZIEL), len(neu)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
