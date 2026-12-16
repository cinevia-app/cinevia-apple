#!/usr/bin/env python3
"""App-Icon-Platzhalter erzeugen: einfarbig, ohne Namen und ohne Logo (der Produktname ist Arbeitstitel).

    werkzeuge/app-icon.py          # schreibt App/Gemeinsam/Assets.xcassets neu

Die Farbe steht in project.yml (APP_ICON_FARBE, "#RRGGBB"). Erzeugt werden:
  AppIcon.appiconset                         iOS (1024, eine Groesse) und macOS (16 bis 1024)
  App Icon & Top Shelf Image.brandassets     tvOS: App Icon (400x240, zwei Ebenen), App Store (1280x768),
                                             Top Shelf (1920x720) und Top Shelf Wide (2320x720), je @1x/@2x
Die PNG schreibt das Skript selbst (zlib), ohne Pakete. Das echte Icon ersetzt die Bilder spaeter; Namen und
Contents.json bleiben gleich.
"""
import json
import os
import re
import shutil
import struct
import zlib

WURZEL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ZIEL = os.path.join(WURZEL, "App/Gemeinsam/Assets.xcassets")


def farbe():
    with open(os.path.join(WURZEL, "project.yml"), encoding="utf-8") as f:
        m = re.search(r'APP_ICON_FARBE:\s*"?#([0-9A-Fa-f]{6})', f.read())
    if not m:
        raise SystemExit('APP_ICON_FARBE: "#RRGGBB" fehlt in project.yml')
    h = m.group(1)
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def png(pfad, breite, hoehe, rgb=None):
    """Einfarbig (RGB, ohne Alpha) bzw. ganz durchsichtig (rgb=None, RGBA)."""
    if rgb is None:
        zeile, art = b"\x00" + b"\x00\x00\x00\x00" * breite, 6
    else:
        zeile, art = b"\x00" + bytes(rgb) * breite, 2
    roh = zlib.compress(zeile * hoehe, 9)

    def block(typ, daten):
        return struct.pack(">I", len(daten)) + typ + daten + struct.pack(">I", zlib.crc32(typ + daten) & 0xFFFFFFFF)

    kopf = struct.pack(">IIBBBBB", breite, hoehe, 8, art, 0, 0, 0)
    with open(pfad, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + block(b"IHDR", kopf) + block(b"IDAT", roh) + block(b"IEND", b""))


def contents(ordner, daten):
    os.makedirs(ordner, exist_ok=True)
    daten.setdefault("info", {"author": "xcode", "version": 1})
    with open(os.path.join(ordner, "Contents.json"), "w", encoding="utf-8") as f:
        json.dump(daten, f, indent=2, sort_keys=True)
        f.write("\n")


def imageset(ordner, breite, hoehe, rgb, skalen=(1, 2), idiom="tv"):
    os.makedirs(ordner, exist_ok=True)
    bilder = []
    for s in skalen:
        name = f"{breite}x{hoehe}@{s}x.png"
        png(os.path.join(ordner, name), breite * s, hoehe * s, rgb)
        bilder.append({"filename": name, "idiom": idiom, "scale": f"{s}x"})
    contents(ordner, {"images": bilder})


def imagestack(ordner, breite, hoehe, rgb, skalen):
    # Zwei Ebenen (Mindestzahl fuer tvOS): hinten die Farbe, vorn durchsichtig
    ebenen = [("Vorn", None), ("Hinten", rgb)]
    contents(ordner, {"layers": [{"filename": f"{n}.imagestacklayer"} for n, _ in ebenen]})
    for n, f in ebenen:
        lage = os.path.join(ordner, f"{n}.imagestacklayer")
        contents(lage, {})
        imageset(os.path.join(lage, "Content.imageset"), breite, hoehe, f, skalen)


def main():
    rgb = farbe()
    if os.path.isdir(ZIEL):
        shutil.rmtree(ZIEL)
    contents(ZIEL, {})

    # iOS und macOS
    icon = os.path.join(ZIEL, "AppIcon.appiconset")
    os.makedirs(icon)
    bilder = []
    png(os.path.join(icon, "ios-1024.png"), 1024, 1024, rgb)
    bilder.append({"filename": "ios-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"})
    for g in (16, 32, 128, 256, 512):
        for s in (1, 2):
            name = f"mac-{g}@{s}x.png"
            png(os.path.join(icon, name), g * s, g * s, rgb)
            bilder.append({"filename": name, "idiom": "mac", "scale": f"{s}x", "size": f"{g}x{g}"})
    contents(icon, {"images": bilder})

    # tvOS
    marke = os.path.join(ZIEL, "App Icon & Top Shelf Image.brandassets")
    teile = [
        ("App Icon.imagestack", "primary-app-icon", "400x240", lambda o: imagestack(o, 400, 240, rgb, (1, 2))),
        ("App Icon - App Store.imagestack", "primary-app-icon", "1280x768", lambda o: imagestack(o, 1280, 768, rgb, (1,))),
        ("Top Shelf Image.imageset", "top-shelf-image", "1920x720", lambda o: imageset(o, 1920, 720, rgb)),
        ("Top Shelf Image Wide.imageset", "top-shelf-image-wide", "2320x720", lambda o: imageset(o, 2320, 720, rgb)),
    ]
    assets = []
    for name, rolle, groesse, bauen in teile:
        bauen(os.path.join(marke, name))
        assets.append({"filename": name, "idiom": "tv", "role": rolle, "size": groesse})
    contents(marke, {"assets": assets})
    print(f"{ZIEL}: Farbe #{''.join(f'{c:02X}' for c in rgb)}")


if __name__ == "__main__":
    main()
