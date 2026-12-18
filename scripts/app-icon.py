#!/usr/bin/env python3
"""Generate app icon placeholders: one color, without a name and without a logo (the product name is a working title).

    scripts/app-icon.py          # rewrites App/Shared/Assets.xcassets

The color is in project.yml (APP_ICON_COLOR, "#RRGGBB"). Generated:
  AppIcon.appiconset                         iOS (1024, one size) and macOS (16 to 1024)
  App Icon & Top Shelf Image.brandassets     tvOS: App Icon (400x240, two layers), App Store (1280x768),
                                             Top Shelf (1920x720) and Top Shelf Wide (2320x720), each @1x/@2x
The script writes the PNGs itself (zlib), without packages. The real icon replaces the images later; names and
Contents.json stay the same.
"""
import json
import os
import re
import shutil
import struct
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TARGET = os.path.join(ROOT, "App/Shared/Assets.xcassets")
# Folder names of the tvOS layers in the asset catalog (kept as they are in the repo)
LAYER_FRONT, LAYER_BACK = "Vorn", "Hinten"


def color():
    with open(os.path.join(ROOT, "project.yml"), encoding="utf-8") as f:
        m = re.search(r'APP_ICON_COLOR:\s*"?#([0-9A-Fa-f]{6})', f.read())
    if not m:
        raise SystemExit('APP_ICON_COLOR: "#RRGGBB" missing in project.yml')
    h = m.group(1)
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def png(path, width, height, rgb=None):
    """One color (RGB, without alpha) or fully transparent (rgb=None, RGBA)."""
    if rgb is None:
        row, kind = b"\x00" + b"\x00\x00\x00\x00" * width, 6
    else:
        row, kind = b"\x00" + bytes(rgb) * width, 2
    raw = zlib.compress(row * height, 9)

    def chunk(typ, data):
        return struct.pack(">I", len(data)) + typ + data + struct.pack(">I", zlib.crc32(typ + data) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, kind, 0, 0, 0)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", raw) + chunk(b"IEND", b""))


def contents(folder, data):
    os.makedirs(folder, exist_ok=True)
    data.setdefault("info", {"author": "xcode", "version": 1})
    with open(os.path.join(folder, "Contents.json"), "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, sort_keys=True)
        f.write("\n")


def imageset(folder, width, height, rgb, scales=(1, 2), idiom="tv"):
    os.makedirs(folder, exist_ok=True)
    images = []
    for s in scales:
        name = f"{width}x{height}@{s}x.png"
        png(os.path.join(folder, name), width * s, height * s, rgb)
        images.append({"filename": name, "idiom": idiom, "scale": f"{s}x"})
    contents(folder, {"images": images})


def imagestack(folder, width, height, rgb, scales):
    # Two layers (minimum for tvOS): the color at the back, transparent at the front
    layers = [(LAYER_FRONT, None), (LAYER_BACK, rgb)]
    contents(folder, {"layers": [{"filename": f"{n}.imagestacklayer"} for n, _ in layers]})
    for n, f in layers:
        layer = os.path.join(folder, f"{n}.imagestacklayer")
        contents(layer, {})
        imageset(os.path.join(layer, "Content.imageset"), width, height, f, scales)


def main():
    rgb = color()
    if os.path.isdir(TARGET):
        shutil.rmtree(TARGET)
    contents(TARGET, {})

    # iOS and macOS
    icon = os.path.join(TARGET, "AppIcon.appiconset")
    os.makedirs(icon)
    images = []
    png(os.path.join(icon, "ios-1024.png"), 1024, 1024, rgb)
    images.append({"filename": "ios-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"})
    for g in (16, 32, 128, 256, 512):
        for s in (1, 2):
            name = f"mac-{g}@{s}x.png"
            png(os.path.join(icon, name), g * s, g * s, rgb)
            images.append({"filename": name, "idiom": "mac", "scale": f"{s}x", "size": f"{g}x{g}"})
    contents(icon, {"images": images})

    # tvOS
    brand = os.path.join(TARGET, "App Icon & Top Shelf Image.brandassets")
    parts = [
        ("App Icon.imagestack", "primary-app-icon", "400x240", lambda o: imagestack(o, 400, 240, rgb, (1, 2))),
        ("App Icon - App Store.imagestack", "primary-app-icon", "1280x768", lambda o: imagestack(o, 1280, 768, rgb, (1,))),
        ("Top Shelf Image.imageset", "top-shelf-image", "1920x720", lambda o: imageset(o, 1920, 720, rgb)),
        ("Top Shelf Image Wide.imageset", "top-shelf-image-wide", "2320x720", lambda o: imageset(o, 2320, 720, rgb)),
    ]
    assets = []
    for name, role, size, build in parts:
        build(os.path.join(brand, name))
        assets.append({"filename": name, "idiom": "tv", "role": role, "size": size})
    contents(brand, {"assets": assets})
    print(f"{TARGET}: color #{''.join(f'{c:02X}' for c in rgb)}")


if __name__ == "__main__":
    main()
