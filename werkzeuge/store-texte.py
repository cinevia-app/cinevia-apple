#!/usr/bin/env python3
"""Prueft docs/store/texte-*.md gegen die Laengen von App Store Connect.

Abschnitte werden ueber die Grenze in der Ueberschrift erkannt: "## Untertitel (30 Zeichen)".
Platzhalter {{Produkt}} und {{Server}} zaehlen mit der Laenge aus PRODUKT_LAENGE (Standard 12).
Schluesselwoerter: mit Komma getrennt, ohne Leerzeichen nach dem Komma.
Aufruf: python3 werkzeuge/store-texte.py  (Exit 1 bei Befunden)
"""
import glob, os, re, sys

laenge_platzhalter = int(os.environ.get("PRODUKT_LAENGE", "12"))
befunde = 0
for datei in sorted(glob.glob(os.path.join(os.path.dirname(__file__), "..", "docs", "store", "texte-*.md"))):
    text = open(datei, encoding="utf-8").read()
    for kopf, grenze, inhalt in re.findall(r"^## (.+?) \((\d+) [^)]*\)\n(.*?)(?=^## |\Z)", text, re.S | re.M):
        wert = inhalt.strip()
        n = len(re.sub(r"\{\{\w+\}\}", "x" * laenge_platzhalter, wert))
        zeile = f"{os.path.basename(datei)}: {kopf}: {n}/{grenze}"
        if n > int(grenze):
            zeile += "  ZU LANG"; befunde += 1
        if "Schl" in kopf or "Keyword" in kopf:
            if ", " in wert:
                zeile += "  Leerzeichen nach Komma"; befunde += 1
        print(zeile)
print(f"{befunde} Befunde")
sys.exit(1 if befunde else 0)
