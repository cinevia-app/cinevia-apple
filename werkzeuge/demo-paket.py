#!/usr/bin/env python3
"""Demo-Paket der App (App/Demo/) fuer den eingebauten Demo-Modus ("Demo ansehen", App Review Richtlinie 2.1).

    werkzeuge/demo-server.sh --hintergrund && werkzeuge/demo-server.sh --stopp   # einmal: Poster, Hintergruende, Testmedien
    werkzeuge/demo-paket.py                                                       # App/Demo/ neu schreiben

Quelle ist der frei erfundene Demo-Katalog (werkzeuge/demo/katalog.json) mit den erzeugten Postern und Hintergruenden
aus build/demo/ (werkzeuge/demo-poster.py, FilmhortMCP/scripts/demo-hintergrund.py) und den synthetischen Testmedien
(pruefen/testmedien.sh: Testbild und Pruefton, keine fremden Inhalte). Fuer die App:

- nur drei Testmedien (1080p SDR, 576p PAL, 2160p HDR10; zusammen rund 27 MB); die anderen Fassungen zeigen auf 1080p
- Laufzeiten aus dem Katalog entfallen: die Clips sind 10 s lang, Spulen und Weiterschauen sollen dazu passen;
  Fortschritte werden auf den Clip umgerechnet (Anteil der alten Laufzeit)
- keine Bildnachweise (Hintergruende und Kandidatenbilder sind selbst erzeugt), keine TMDB-Nennung
- Name "Demo"
"""
import json
import os
import shutil
import sys

WURZEL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
QUELLE = os.path.join(WURZEL, "werkzeuge/demo/katalog.json")
BAU = os.path.join(WURZEL, "build/demo")
ZIEL = os.path.join(WURZEL, "App/Demo")
MEDIEN = ["h264-1080p23976-sdr", "h264-576p25-pal", "hevc10-2160p23976-hdr10"]
ERSATZ = "h264-1080p23976-sdr"
CLIP = 10.0


def main():
    for n in MEDIEN:
        if not os.path.exists(os.path.join(BAU, "testmedien", n + ".soll.json")):
            sys.exit(f"{n} fehlt in build/demo/testmedien: zuerst werkzeuge/demo-server.sh einmal starten")
    k = json.load(open(QUELLE, encoding="utf-8"))
    k["_hinweis"] = ("Demo-Katalog der App (werkzeuge/demo-paket.py). Alle Titel, Namen und Inhalte sind frei erfunden; "
                     "Poster, Hintergruende und Medien sind selbst erzeugt (Testbild und Pruefton).")
    k["name"] = "Demo"
    k.pop("kandidaten_ohne_bild", None)
    laufzeit = {}
    for t in k["titel"]:
        if t["medium"] not in MEDIEN:
            t["medium"] = ERSATZ
        laufzeit[t["id"]] = t.pop("laufzeit", None)
        t.pop("hintergrund_nachweis", None)
        t.pop("bilduntertitel", None)
        for x in t.get("kandidaten", []):
            x.pop("nachweis", None)
    for f in k.get("fortschritte", []):
        alt = laufzeit.get(f["titel"]) or 0
        if alt > 0:
            f["position"] = round(min(f["position"] / alt, 0.9) * CLIP, 1)
        else:
            f["position"] = min(f["position"], CLIP * 0.5)
    if os.path.isdir(ZIEL):
        shutil.rmtree(ZIEL)
    os.makedirs(os.path.join(ZIEL, "testmedien"))
    with open(os.path.join(ZIEL, "katalog.json"), "w", encoding="utf-8") as d:
        json.dump(k, d, ensure_ascii=False, indent=1)
        d.write("\n")
    for ordner in ["poster", "hintergrund", "kandidaten"]:
        q = os.path.join(BAU, ordner)
        if os.path.isdir(q):
            shutil.copytree(q, os.path.join(ZIEL, ordner))
    for n in MEDIEN:
        soll = json.load(open(os.path.join(BAU, "testmedien", n + ".soll.json"), encoding="utf-8"))
        shutil.copy(os.path.join(BAU, "testmedien", n + ".soll.json"), os.path.join(ZIEL, "testmedien"))
        shutil.copy(os.path.join(BAU, "testmedien", soll["datei"]), os.path.join(ZIEL, "testmedien"))
    groesse = sum(os.path.getsize(os.path.join(a, f)) for a, _, fs in os.walk(ZIEL) for f in fs)
    print(f"App/Demo: {len(k['titel'])} Titel, {groesse / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
