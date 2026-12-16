#!/usr/bin/env python3
"""Produktnamen fuer die Veroeffentlichung an allen zentralen Stellen in einem Schritt setzen.

    python3 werkzeuge/name-setzen.py                 # nur zeigen, was wo steht
    python3 werkzeuge/name-setzen.py "Neuer Name"    # setzen (danach xcodegen generate)
    python3 werkzeuge/name-setzen.py "Neuer Name" --schema neuername   # URL-Schema festlegen

Gesetzt werden:
  project.yml          PRODUKT_NAME (daraus PRODUCT_NAME, CFBundleDisplayName auf allen Plattformen,
                       Produkt.name im Code, Texte "Lokales Netzwerk <Name> erlauben")
                       PRODUKT_URL_SCHEMA nur mit --schema oder wenn der Name kein gueltiges Schema ergibt
  release/release.env  APP_NAME (<Name>.app), ARTIFACT_BASENAME (DMG-Name, ohne Leerzeichen)
  release/RELEASE_NOTES.md, .en.md   H1 "# <Name> <Version> (Build <n>)" (der Hook prueft sie gegen project.yml)
Nicht angefasst (eigene Entscheidung des Owners): Bundle-ID, Schemata/Ziele (Cinevia-iOS usw.), Projektdatei,
Bonjour-Dienste, MCP-Dienstname, Paketnamen. Store-Texte tragen den Platzhalter {{Produkt}}
(Laenge pruefen: PRODUKT_LAENGE=<n> python3 werkzeuge/store-texte.py).
--wurzel DIR arbeitet auf einer Kopie (Test).
"""
import argparse
import pathlib
import re
import sys

SCHEMA_GUELTIG = re.compile(r"^[a-z][a-z0-9+.-]*$")


def lesen(p):
    return p.read_text(encoding="utf-8")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("name", nargs="?")
    ap.add_argument("--schema", help="URL-Schema der Deep Links (Standard: Name klein, abgeleitet)")
    ap.add_argument("--wurzel", default=str(pathlib.Path(__file__).resolve().parent.parent))
    a = ap.parse_args()
    w = pathlib.Path(a.wurzel)
    yml, env = w / "project.yml", w / "release/release.env"
    notes = [w / "release/RELEASE_NOTES.md", w / "release/RELEASE_NOTES.en.md"]

    y = lesen(yml)
    m = re.search(r'^(\s*PRODUKT_NAME:\s*)"?([^"#\n]*?)"?(\s*(#.*)?)$', y, re.M)
    s = re.search(r'^(\s*PRODUKT_URL_SCHEMA:\s*)(\S+)', y, re.M)
    if not m or not s:
        sys.exit("project.yml: PRODUKT_NAME oder PRODUKT_URL_SCHEMA nicht gefunden")
    alt = m.group(2).strip()
    e = lesen(env)

    def zeigen():
        print(f"project.yml        PRODUKT_NAME: {re.search(r'^\s*PRODUKT_NAME:\s*(.*)$', lesen(yml), re.M).group(1)}")
        print(f"project.yml        PRODUKT_URL_SCHEMA: {re.search(r'^\s*PRODUKT_URL_SCHEMA:\s*(\S+)', lesen(yml), re.M).group(1)}")
        for k in ("APP_NAME", "ARTIFACT_BASENAME"):
            print(f"release.env        {k}={re.search(rf'^{k}=(\"[^\"]*\")', lesen(env), re.M).group(1)}")
        for n in notes:
            print(f"{n.relative_to(w)}  {lesen(n).splitlines()[0]}")

    if not a.name:
        zeigen()
        return
    neu = a.name.strip()
    if not neu or any(c in neu for c in '"#$()\n/\\'):
        sys.exit("Name leer oder mit Zeichen, die project.yml oder Dateinamen stoeren (\" # $ ( ) / \\)")
    schema = a.schema
    if schema is None and not SCHEMA_GUELTIG.match(neu.lower()):
        sys.exit(f"\"{neu.lower()}\" ist kein gueltiges URL-Schema: --schema <klein, a-z0-9+.-> angeben")
    if schema is not None and not SCHEMA_GUELTIG.match(schema):
        sys.exit(f"--schema {schema}: nur a-z, 0-9, + . - und mit Buchstaben beginnend")

    wert = f'"{neu}"' if " " in neu else neu
    y = re.sub(r'^(\s*PRODUKT_NAME:\s*)"?[^"#\n]*?"?(\s*(#.*)?)$', lambda x: x.group(1) + wert + x.group(2),
               y, count=1, flags=re.M)
    if schema is not None:
        y = re.sub(r'^(\s*PRODUKT_URL_SCHEMA:\s*)\S+', lambda x: x.group(1) + schema, y, count=1, flags=re.M)
    yml.write_text(y, encoding="utf-8")

    datei = re.sub(r"\s+", "-", neu)
    e = re.sub(r'^APP_NAME="[^"]*"', f'APP_NAME="{neu}"', e, count=1, flags=re.M)
    e = re.sub(r'^ARTIFACT_BASENAME="[^"]*"', f'ARTIFACT_BASENAME="{datei}"', e, count=1, flags=re.M)
    env.write_text(e, encoding="utf-8")

    for n in notes:
        t = lesen(n)
        zeilen = t.split("\n")
        if not zeilen[0].startswith(f"# {alt} "):
            sys.exit(f"{n.relative_to(w)}: H1 beginnt nicht mit \"# {alt} \": {zeilen[0]}")
        zeilen[0] = f"# {neu} " + zeilen[0][len(f"# {alt} "):]
        n.write_text("\n".join(zeilen), encoding="utf-8")

    print(f"Name \"{alt}\" -> \"{neu}\"" + (f", URL-Schema {schema}" if schema else ", URL-Schema abgeleitet (Name klein)"))
    zeigen()
    print("Weiter: xcodegen generate, Builds, JKS_DRY_RUN=true bash release/hooks/pre-package.sh, "
          "PRODUKT_LAENGE=%d python3 werkzeuge/store-texte.py" % len(neu))


if __name__ == "__main__":
    main()
