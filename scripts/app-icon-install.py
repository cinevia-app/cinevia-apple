#!/usr/bin/env python3
"""Write the app icon from the owner's templates into App/Shared/Assets.xcassets (owner choice 11.12.2026:
iridescent disc behind a glossy wave).

    scripts/app-icon-install.py [TEMPLATES]      # default ~/Testdaten/icon

Templates (from the owner, not in the repo; their file names stay as delivered):
  icon-1024.png          full area, without alpha, corners filled (iOS/iPadOS; the system rounds them)
  icon-master-1174.png   largest version (macOS, Top Shelf)
  tvos-1280x768.png, tvos-800x480.png, tvos-400x240.png   crop across the disc (tvOS background layer)
  the 1254 px ChatGPT source image is not used (burned-in corners)

Generated (names and Contents.json as with scripts/app-icon.py, only the PNGs are replaced):
  AppIcon.appiconset/ios-1024.png              copy of icon-1024 (without alpha)
  AppIcon.appiconset/mac-<n>@<s>x.png          macOS shape: rounded square 824/1024 with margin and shadow
                                               (grid from macOS 11 to 15; macOS 26 takes it as well)
  tvOS App Icon / App Store                    with tvos-ebenen/ (owner 11.12.2026): back = gradient, middle = disc,
                                               front = wave; without the folder back = tvos image, front transparent
  Top Shelf 1920x720 and 2320x720 (@1x/@2x)    gradient from the master across the full width, disc centered, no text
"""
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

R = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
A = os.path.join(R, "App/Shared/Assets.xcassets")
V = os.path.expanduser(sys.argv[1] if len(sys.argv) > 1 else "~/Testdaten/icon")
B = os.path.join(A, "App Icon & Top Shelf Image.brandassets")
# Folder names of the tvOS layers in the asset catalog (kept as they are in the repo)
FRONT, MIDDLE, BACK = "Vorn", "Mitte", "Hinten"
# Owner's parallax templates (outside the repo, names as delivered)
LAYER_FOLDER = "tvos-ebenen"
LAYER_FILES = ((FRONT, "3-welle.png"), (MIDDLE, "2-scheibe.png"), (BACK, "1-hintergrund.png"))  # language-check: german-data (file names of the owner's icon template)


def load(name):
    return Image.open(os.path.join(V, name))


def save(image, *path):
    target = os.path.join(*path)
    image.save(target, optimize=True)
    print(os.path.relpath(target, R), image.size, image.mode)


def mac_shape(master, edge=1024):
    """macOS icon: content as a rounded square 824 in 1024 (corner radius 185.4), soft shadow underneath"""
    s = edge / 1024
    inner = round(824 * s)
    margin = (edge - inner) // 2
    radius = 185.4 * s
    content = master.convert("RGB").resize((inner, inner), Image.LANCZOS)
    # Draw the mask at four times the size and scale it down: smooth edge
    m4 = Image.new("L", (inner * 4, inner * 4), 0)
    ImageDraw.Draw(m4).rounded_rectangle((0, 0, inner * 4 - 1, inner * 4 - 1), radius=radius * 4, fill=255)
    mask = m4.resize((inner, inner), Image.LANCZOS)
    image = Image.new("RGBA", (edge, edge), (0, 0, 0, 0))
    if edge >= 64:
        shadow = Image.new("L", (edge, edge), 0)
        shadow.paste(mask, (margin, margin + round(10 * s)))
        shadow = shadow.filter(ImageFilter.GaussianBlur(12 * s)).point(lambda v: int(v * 0.32))
        image.putalpha(shadow)  # black with the opacity of the shadow
    area = Image.new("RGBA", (edge, edge), (0, 0, 0, 0))
    area.paste(content, (margin, margin), mask)
    return Image.alpha_composite(image, area)


def top_shelf(master, width, height):
    """Master centered at full height; left and right the master's gradient, continued softly"""
    m = master.convert("RGB")
    # Base: master stretched to the full width and strongly blurred (only the color gradients remain)
    small = m.resize((24, 24), Image.LANCZOS)
    base = small.resize((width, height), Image.BICUBIC).filter(ImageFilter.GaussianBlur(height / 12))
    # Continue the columns at the edge of the master outwards so that base and middle match in color
    side = height
    middle = m.resize((side, side), Image.LANCZOS)
    left = middle.crop((0, 0, 1, side)).resize(((width - side) // 2 + 2, side))
    right = middle.crop((side - 1, 0, side, side)).resize(((width - side) // 2 + 2, side))
    edges = Image.new("RGB", (width, height))
    edges.paste(left, (0, 0))
    edges.paste(right, (width - right.width, 0))
    edges.paste(middle, ((width - side) // 2, 0))  # otherwise black would run into the edges when blurring
    edges = edges.filter(ImageFilter.GaussianBlur(height / 30))
    image = Image.blend(base, edges, 0.65)
    # Blend in the middle with soft side edges
    mask = Image.new("L", (side, side), 255)
    soft = int(side * 0.25)
    d = ImageDraw.Draw(mask)
    for x in range(soft):
        v = int(255 * (x / soft) ** 1.5)
        d.line([(x, 0), (x, side)], fill=v)
        d.line([(side - 1 - x, 0), (side - 1 - x, side)], fill=v)
    image.paste(middle, ((width - side) // 2, 0), mask)
    return image


def write_json(path, data):
    import json
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")


def tvos_layers(folder):
    """Real parallax layers of the owner (three numbered files, each 1280x768): three layers, in
    Contents.json from front to back: front (wave), middle (disc), back (background, opaque)"""
    info = {"info": {"author": "xcode", "version": 1}}
    for stack, sizes in (("App Icon.imagestack", (("400x240@1x.png", "1x", (400, 240)), ("400x240@2x.png", "2x", (800, 480)))),
                         ("App Icon - App Store.imagestack", (("1280x768@1x.png", "1x", (1280, 768)),))):
        write_json(os.path.join(B, stack, "Contents.json"),
                   {**info, "layers": [{"filename": f"{n}.imagestacklayer"} for n, _ in LAYER_FILES]})
        for name, file in LAYER_FILES:
            q = Image.open(os.path.join(folder, file))
            q = q.convert("RGB") if name == BACK else q.convert("RGBA")
            layer = os.path.join(B, stack, f"{name}.imagestacklayer")
            write_json(os.path.join(layer, "Contents.json"), info)
            write_json(os.path.join(layer, "Content.imageset", "Contents.json"),
                       {"images": [{"filename": d, "idiom": "tv", "scale": sk} for d, sk, _ in sizes], **info})
            for d, _, size in sizes:
                save(q if q.size == size else q.resize(size, Image.LANCZOS), layer, "Content.imageset", d)


def main():
    if not os.path.isdir(V):
        sys.exit(f"Templates missing: {V}")
    i1024 = load("icon-1024.png").convert("RGB")
    master = load("icon-master-1174.png")

    ai = os.path.join(A, "AppIcon.appiconset")
    save(i1024, ai, "ios-1024.png")
    for n in (16, 32, 128, 256, 512):
        for f in (1, 2):
            save(mac_shape(master, n * f), ai, f"mac-{n}@{f}x.png")

    layers = os.path.join(V, LAYER_FOLDER)
    if os.path.isdir(layers):
        tvos_layers(layers)
    else:
        for stack, sizes in (("App Icon.imagestack", (("400x240@1x.png", "tvos-400x240.png"), ("400x240@2x.png", "tvos-800x480.png"))),
                             ("App Icon - App Store.imagestack", (("1280x768@1x.png", "tvos-1280x768.png"),))):
            for file, template in sizes:
                back = load(template).convert("RGB")
                save(back, B, stack, f"{BACK}.imagestacklayer/Content.imageset", file)
                save(Image.new("RGBA", back.size, (0, 0, 0, 0)), B, stack, f"{FRONT}.imagestacklayer/Content.imageset", file)

    for name, width in (("Top Shelf Image.imageset", 1920), ("Top Shelf Image Wide.imageset", 2320)):
        large = top_shelf(master, width * 2, 1440)
        save(large, B, name, f"{width}x720@2x.png")
        save(large.resize((width, 720), Image.LANCZOS), B, name, f"{width}x720@1x.png")


if __name__ == "__main__":
    main()
