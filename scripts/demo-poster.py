#!/usr/bin/env python3
"""Posters for the demo catalog: one color, with title and year, without an image or logo.

    python3 scripts/demo-poster.py [--catalog scripts/demo/catalog.json] [--target build/demo/poster]
                                     [--candidates build/demo/candidates] [--origin]

One `<id>.png` per title (600 x 900, 2:3). Episodes get the poster of their series (series name, without year), so
that series tile and episodes look alike. The color follows from the title (same title, same color), from a set of
muted tones on which white text reaches at least 7:1.
With --candidates one image `<identifier>.png` per matching candidate (identifier as on the server: Wikidata ID,
otherwise `tmdb-<id>`; title and year, "Candidate" below), except the identifiers in the catalog's
`candidates_without_image`: with those the app checks the placeholder. The example server names `frame` only if the file
exists (server session 54).
With --origin (DEMO_POSTER_ORIGIN=1 scripts/demo-server.sh, own folder) the script rewrites the catalog so that the
example server (from 220baa8) delivers posters from the candidate image like the server: tit-2006 and tit-2003 lose
their poster and name the identifier of their candidate; its image is landscape (tit-2006 a cut-out lettering 500x194
with a full `image_attribution`, tit-2003 a still 500x281 with the credit only `source: commons`). `PosterOriginTests`
checks the fitted image and the image credit with it. The names in the credit are made up.
In addition (example server from fa8a8ae, server session 64): tit-2004 loses its poster and gets an image from the
movie `thumbnail/tit-2004.png` (640x360, next to poster/; origin `thumbnail`, credit `transcoder`), tit-2005
loses its poster and carries `poster_reason` `image_photo` (no poster, placeholder).
The catalog keys, folder names and values in it are those of the example server in the submodule.
Needs Pillow (pip install pillow); font: Helvetica or DejaVu Sans, otherwise the built-in one.
"""
import argparse, hashlib, json, os, sys

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    sys.exit("Pillow missing: pip install pillow")

HERE = os.path.dirname(os.path.abspath(__file__))
# Muted tones (white on them >= 7:1)
COLORS = ["#2E4A62", "#5B3A29", "#2F5D50", "#4B3F72", "#6B2D3C", "#3B4A2A", "#30475E", "#5A4632"]
FONTS = ["/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/Supplemental/Arial.ttf",
         "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"]
WIDTH, HEIGHT = 600, 900
# Folder of the image from the movie, next to poster/ (name of the example server)
STILL_FOLDER = "thumbnail"


def font(size):
    for s in FONTS:
        if os.path.exists(s):
            return ImageFont.truetype(s, size)
    return ImageFont.load_default(size=size)


def wrap(drawer, text, f, width):
    lines, line = [], ""
    for word in text.split():
        probe = (line + " " + word).strip()
        if drawer.textlength(probe, font=f) <= width or not line:
            line = probe
        else:
            lines.append(line)
            line = word
    return lines + [line] if line else lines


def poster(title, subline, path):
    color = COLORS[int(hashlib.sha256(title.encode()).hexdigest(), 16) % len(COLORS)]
    image = Image.new("RGB", (WIDTH, HEIGHT), color)
    z = ImageDraw.Draw(image)
    # Largest font at which the title fits in at most four lines
    for g in range(84, 30, -4):
        f = font(g)
        lines = wrap(z, title, f, WIDTH - 96)
        if len(lines) <= 4 and all(z.textlength(l, font=f) <= WIDTH - 96 for l in lines):
            break
    height = len(lines) * int(g * 1.15)
    y = (HEIGHT - height) // 2 - 40
    for l in lines:
        z.text(((WIDTH - z.textlength(l, font=f)) / 2, y), l, font=f, fill="white")
        y += int(g * 1.15)
    if subline:
        fk = font(34)
        z.text(((WIDTH - z.textlength(subline, font=fk)) / 2, y + 30), subline, font=fk, fill=(255, 255, 255, 220))
    # Thin frame inside, so that the poster stays readable as an area on a dark background
    z.rectangle([18, 18, WIDTH - 19, HEIGHT - 19], outline=(255, 255, 255), width=2)
    image.save(path, optimize=True)


def lettering(text, path, width=500, height=194):
    """Cut-out lettering: dark bars and text on a transparent background (like a logo from Commons)"""
    b = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    z = ImageDraw.Draw(b)
    z.rectangle([10, 10, width - 10, 40], fill=(20, 20, 20, 255))
    z.rectangle([10, height - 40, width - 10, height - 10], fill=(180, 90, 30, 255))
    z.text((width // 2, height // 2), text, fill=(20, 20, 20, 255), anchor="mm", font=font(44))
    b.save(path, "PNG")


def still(color, path, width=500, height=281):
    """Landscape still: gradient with a light frame right at the edge (shows whether the app crops the image)"""
    b = Image.new("RGB", (width, height), color)
    z = ImageDraw.Draw(b)
    for x in range(width):
        z.line([(x, 0), (x, height)], fill=tuple(int(c * (0.5 + 0.5 * x / width)) for c in color))
    z.rectangle([0, 0, width - 1, height - 1], outline=(255, 255, 255), width=6)
    b.save(path, "PNG")


def origin(a, catalog):
    """Catalog and images for posters from the candidate image (see above)"""
    titles = {t["id"]: t for t in catalog["title"]}
    t6, t3 = titles["tit-2006"], titles["tit-2003"]
    k6 = t6["candidates"][0]
    t6["tmdb_id"] = k6["tmdb_id"]
    k6["image_attribution"] = {"source": "commons", "page": "https://commons.wikimedia.org/wiki/File:Kupfergarten%20Logo.png",
                           "license": "CC BY-SA 4.0", "license_url": "https://creativecommons.org/licenses/by-sa/4.0",
                           "author": "Mara Beispiel"}
    t3["wikidata_id"] = "Q99000003"
    t3["candidates"] = [{"wikidata_id": "Q99000003", "title": t3["title"], "year": t3.get("year"), "points": 0.9, "source": "wikidata",
                         "image_attribution": {"source": "commons"}}]
    t4, t5 = titles["tit-2004"], titles["tit-2005"]
    t5["poster_reason"] = "image_photo"
    for t in (t6, t3, t4, t5):
        path = os.path.join(a.target, t["id"] + ".png")
        if os.path.exists(path):
            os.remove(path)
    lettering("KUPFERGARTEN", os.path.join(a.candidates, "tmdb-%d.png" % k6["tmdb_id"]))
    still((60, 110, 150), os.path.join(a.candidates, "Q99000003.png"))
    # Image from the movie: the example server looks for it in <folder>/thumbnail next to poster/
    stills = os.path.join(os.path.dirname(os.path.normpath(a.target)), STILL_FOLDER)
    os.makedirs(stills, exist_ok=True)
    still((150, 90, 50), os.path.join(stills, "tit-2004.png"), width=640, height=360)
    json.dump(catalog, open(a.catalog, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print("Poster origin: tit-2006 (lettering, full credit) and tit-2003 (still, short credit) without a poster, "
          "tit-2004 image from the movie, tit-2005 without a poster with poster_reason image_photo")


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--catalog", default=os.path.join(HERE, "demo", "catalog.json"))
    p.add_argument("--target", default=os.path.join(HERE, "..", "build", "demo", "poster"))
    p.add_argument("--candidates", help="folder for the candidates' images (next to poster/)")
    p.add_argument("--origin", action="store_true", help="catalog (--catalog is overwritten) and images for posters "
                   "from the candidate image; needs --candidates")
    a = p.parse_args()
    catalog = json.load(open(a.catalog, encoding="utf-8"))
    os.makedirs(a.target, exist_ok=True)
    for t in catalog["title"]:
        series = t.get("series")
        if series:
            poster(series["title"], "", os.path.join(a.target, t["id"] + ".png"))
        else:
            poster(t["title"], str(t.get("year", "")), os.path.join(a.target, t["id"] + ".png"))
    print("%d posters in %s" % (len(catalog["title"]), os.path.normpath(a.target)))
    if a.candidates:
        os.makedirs(a.candidates, exist_ok=True)
        without = set(catalog.get("candidates_without_image") or [])
        n = 0
        for t in catalog["title"]:
            for k in t.get("candidates") or []:
                identifier = k.get("wikidata_id") or ("tmdb-%d" % k["tmdb_id"] if k.get("tmdb_id") is not None else None)
                path = identifier and os.path.join(a.candidates, identifier + ".png")
                if not identifier or identifier in without:
                    if path and os.path.exists(path):
                        os.remove(path)
                    continue
                poster(k["title"], "%s · Candidate" % k["year"] if k.get("year") else "Candidate", path)
                n += 1
        print("%d candidate images in %s" % (n, os.path.normpath(a.candidates)))
        if a.origin:
            origin(a, catalog)


if __name__ == "__main__":
    main()
