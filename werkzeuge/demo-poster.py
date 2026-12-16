#!/usr/bin/env python3
"""Poster fuer den Demo-Katalog: einfarbig, mit Titel und Jahr, ohne Bild oder Logo.

    python3 werkzeuge/demo-poster.py [--katalog werkzeuge/demo/katalog.json] [--ziel build/demo/poster]
                                     [--kandidaten build/demo/kandidaten] [--herkunft]

Je Titel `<id>.png` (600 x 900, 2:3). Folgen bekommen das Poster ihrer Serie (Serienname, ohne Jahr), damit
Serienkachel und Folgen gleich aussehen. Die Farbe kommt fest aus dem Titel (gleicher Titel, gleiche Farbe),
aus einer Reihe gedeckter Toene, auf denen weisse Schrift mindestens 7:1 erreicht.
Mit --kandidaten je Kandidat der Zuordnung ein Bild `<kennung>.png` (Kennung wie am Server: Wikidata-ID, sonst
`tmdb-<id>`; Titel und Jahr, unten "Kandidat"), ausser den Kennungen in `kandidaten_ohne_bild` des Katalogs: an
denen prueft die App den Platzhalter. Der Beispielserver nennt `bild` nur, wenn die Datei da ist (Server-Sitzung 54).
Mit --herkunft (DEMO_POSTER_HERKUNFT=1 werkzeuge/demo-server.sh, eigener Ordner) schreibt das Skript den Katalog um, damit
der Beispielserver (ab 220baa8) Poster aus dem Kandidatenbild liefert wie der Server: tit-2006 und tit-2003 verlieren ihr
Plakat und nennen die Kennung ihres Kandidaten; dessen Bild ist ein Querformat (tit-2006 ein freigestellter Schriftzug
500x194 mit vollem `bild_nachweis`, tit-2003 ein Standbild 500x281 mit Nachweis nur `quelle: commons`). Daran prueft
`PosterHerkunftTests` das eingepasste Bild und den Bildnachweis. Die Namen im Nachweis sind frei erfunden.
Dazu (Beispielserver ab fa8a8ae, Server-Sitzung 64): tit-2004 verliert sein Plakat und bekommt ein Bild aus dem Film
`vorschaubild/tit-2004.png` (640x360, neben poster/; Herkunft `vorschaubild`, Nachweis `umwandler`), tit-2005 verliert
sein Plakat und traegt `poster_grund` `bild_foto` (kein Poster, Platzhalter).
Braucht Pillow (pip install pillow); Schrift: Helvetica bzw. DejaVu Sans, sonst die eingebaute.
"""
import argparse, hashlib, json, os, sys

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    sys.exit("Pillow fehlt: pip install pillow")

HIER = os.path.dirname(os.path.abspath(__file__))
# Gedeckte Toene (Weiss darauf >= 7:1)
FARBEN = ["#2E4A62", "#5B3A29", "#2F5D50", "#4B3F72", "#6B2D3C", "#3B4A2A", "#30475E", "#5A4632"]
SCHRIFTEN = ["/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/Supplemental/Arial.ttf",
             "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"]
BREITE, HOEHE = 600, 900


def schrift(groesse):
    for s in SCHRIFTEN:
        if os.path.exists(s):
            return ImageFont.truetype(s, groesse)
    return ImageFont.load_default(size=groesse)


def umbrechen(zeichner, text, f, breite):
    zeilen, zeile = [], ""
    for wort in text.split():
        probe = (zeile + " " + wort).strip()
        if zeichner.textlength(probe, font=f) <= breite or not zeile:
            zeile = probe
        else:
            zeilen.append(zeile)
            zeile = wort
    return zeilen + [zeile] if zeile else zeilen


def poster(titel, unterzeile, pfad):
    farbe = FARBEN[int(hashlib.sha256(titel.encode()).hexdigest(), 16) % len(FARBEN)]
    bild = Image.new("RGB", (BREITE, HOEHE), farbe)
    z = ImageDraw.Draw(bild)
    # Groesste Schrift, bei der der Titel in hoechstens vier Zeilen passt
    for g in range(84, 30, -4):
        f = schrift(g)
        zeilen = umbrechen(z, titel, f, BREITE - 96)
        if len(zeilen) <= 4 and all(z.textlength(l, font=f) <= BREITE - 96 for l in zeilen):
            break
    hoehe = len(zeilen) * int(g * 1.15)
    y = (HOEHE - hoehe) // 2 - 40
    for l in zeilen:
        z.text(((BREITE - z.textlength(l, font=f)) / 2, y), l, font=f, fill="white")
        y += int(g * 1.15)
    if unterzeile:
        fk = schrift(34)
        z.text(((BREITE - z.textlength(unterzeile, font=fk)) / 2, y + 30), unterzeile, font=fk, fill=(255, 255, 255, 220))
    # Duenner Rahmen innen, damit das Poster auf dunklem Grund als Flaeche lesbar bleibt
    z.rectangle([18, 18, BREITE - 19, HOEHE - 19], outline=(255, 255, 255), width=2)
    bild.save(pfad, optimize=True)


def schriftzug(text, pfad, breite=500, hoehe=194):
    """Freigestellter Schriftzug: dunkle Balken und Text auf durchsichtigem Grund (wie ein Logo aus Commons)"""
    b = Image.new("RGBA", (breite, hoehe), (0, 0, 0, 0))
    z = ImageDraw.Draw(b)
    z.rectangle([10, 10, breite - 10, 40], fill=(20, 20, 20, 255))
    z.rectangle([10, hoehe - 40, breite - 10, hoehe - 10], fill=(180, 90, 30, 255))
    z.text((breite // 2, hoehe // 2), text, fill=(20, 20, 20, 255), anchor="mm", font=schrift(44))
    b.save(pfad, "PNG")


def standbild(farbe, pfad, breite=500, hoehe=281):
    """Standbild im Querformat: Verlauf mit einem hellen Rahmen ganz am Rand (zeigt, ob die App das Bild beschneidet)"""
    b = Image.new("RGB", (breite, hoehe), farbe)
    z = ImageDraw.Draw(b)
    for x in range(breite):
        z.line([(x, 0), (x, hoehe)], fill=tuple(int(c * (0.5 + 0.5 * x / breite)) for c in farbe))
    z.rectangle([0, 0, breite - 1, hoehe - 1], outline=(255, 255, 255), width=6)
    b.save(pfad, "PNG")


def herkunft(a, katalog):
    """Katalog und Bilder fuer Poster aus dem Kandidatenbild (siehe oben)"""
    titel = {t["id"]: t for t in katalog["titel"]}
    t6, t3 = titel["tit-2006"], titel["tit-2003"]
    k6 = t6["kandidaten"][0]
    t6["tmdb_id"] = k6["tmdb_id"]
    k6["bild_nachweis"] = {"quelle": "commons", "seite": "https://commons.wikimedia.org/wiki/File:Kupfergarten%20Schriftzug.png",
                           "lizenz": "CC BY-SA 4.0", "lizenz_url": "https://creativecommons.org/licenses/by-sa/4.0",
                           "urheber": "Mara Beispiel"}
    t3["wikidata_id"] = "Q99000003"
    t3["kandidaten"] = [{"wikidata_id": "Q99000003", "titel": t3["titel"], "jahr": t3.get("jahr"), "punkte": 0.9, "quelle": "wikidata",
                         "bild_nachweis": {"quelle": "commons"}}]
    t4, t5 = titel["tit-2004"], titel["tit-2005"]
    t5["poster_grund"] = "bild_foto"
    for t in (t6, t3, t4, t5):
        pfad = os.path.join(a.ziel, t["id"] + ".png")
        if os.path.exists(pfad):
            os.remove(pfad)
    schriftzug("KUPFERGARTEN", os.path.join(a.kandidaten, "tmdb-%d.png" % k6["tmdb_id"]))
    standbild((60, 110, 150), os.path.join(a.kandidaten, "Q99000003.png"))
    # Bild aus dem Film: der Beispielserver sucht es in <ordner>/vorschaubild neben poster/
    vorschau = os.path.join(os.path.dirname(os.path.normpath(a.ziel)), "vorschaubild")
    os.makedirs(vorschau, exist_ok=True)
    standbild((150, 90, 50), os.path.join(vorschau, "tit-2004.png"), breite=640, hoehe=360)
    json.dump(katalog, open(a.katalog, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print("Poster-Herkunft: tit-2006 (Schriftzug, voller Nachweis) und tit-2003 (Standbild, knapper Nachweis) ohne Plakat, "
          "tit-2004 Bild aus dem Film, tit-2005 ohne Poster mit poster_grund bild_foto")


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--katalog", default=os.path.join(HIER, "demo", "katalog.json"))
    p.add_argument("--ziel", default=os.path.join(HIER, "..", "build", "demo", "poster"))
    p.add_argument("--kandidaten", help="Ordner fuer die Bilder der Kandidaten (neben poster/)")
    p.add_argument("--herkunft", action="store_true", help="Katalog (--katalog wird ueberschrieben) und Bilder fuer Poster "
                   "aus dem Kandidatenbild; braucht --kandidaten")
    a = p.parse_args()
    katalog = json.load(open(a.katalog, encoding="utf-8"))
    os.makedirs(a.ziel, exist_ok=True)
    for t in katalog["titel"]:
        serie = t.get("serie")
        if serie:
            poster(serie["titel"], "", os.path.join(a.ziel, t["id"] + ".png"))
        else:
            poster(t["titel"], str(t.get("jahr", "")), os.path.join(a.ziel, t["id"] + ".png"))
    print("%d Poster in %s" % (len(katalog["titel"]), os.path.normpath(a.ziel)))
    if a.kandidaten:
        os.makedirs(a.kandidaten, exist_ok=True)
        ohne = set(katalog.get("kandidaten_ohne_bild") or [])
        n = 0
        for t in katalog["titel"]:
            for k in t.get("kandidaten") or []:
                kennung = k.get("wikidata_id") or ("tmdb-%d" % k["tmdb_id"] if k.get("tmdb_id") is not None else None)
                pfad = kennung and os.path.join(a.kandidaten, kennung + ".png")
                if not kennung or kennung in ohne:
                    if pfad and os.path.exists(pfad):
                        os.remove(pfad)
                    continue
                poster(k["titel"], "%s · Kandidat" % k["jahr"] if k.get("jahr") else "Kandidat", pfad)
                n += 1
        print("%d Kandidatenbilder in %s" % (n, os.path.normpath(a.kandidaten)))
        if a.herkunft:
            herkunft(a, katalog)


if __name__ == "__main__":
    main()
