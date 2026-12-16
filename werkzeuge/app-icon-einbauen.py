#!/usr/bin/env python3
"""App-Icon aus den Vorlagen des Owners in App/Gemeinsam/Assets.xcassets schreiben (Owner-Wahl 11.12.2026:
irisierende Scheibe hinter einer glaenzenden Welle).

    werkzeuge/app-icon-einbauen.py [VORLAGEN]      # Vorgabe ~/Testdaten/icon

Vorlagen (vom Owner, nicht im Repo):
  icon-1024.png          vollflaechig, ohne Alpha, Ecken aufgefuellt (iOS/iPadOS; das System rundet)
  icon-master-1174.png   groesste Fassung (macOS, Top Shelf)
  tvos-1280x768.png, tvos-800x480.png, tvos-400x240.png   Ausschnitt quer ueber die Scheibe (tvOS-Hintergrundebene)
  quelle-chatgpt-1254.png wird nicht verwendet (eingebrannte Ecken)

Erzeugt (Namen und Contents.json wie bei werkzeuge/app-icon.py, nur die PNG werden ersetzt):
  AppIcon.appiconset/ios-1024.png              Kopie von icon-1024 (ohne Alpha)
  AppIcon.appiconset/mac-<n>@<s>x.png          macOS-Form: abgerundetes Quadrat 824/1024 mit Rand und Schatten
                                               (Raster von macOS 11 bis 15; macOS 26 nimmt es ebenso)
  tvOS App Icon / App Store                    mit tvos-ebenen/ (Owner 11.12.2026): Hinten = Verlauf, Mitte = Scheibe,
                                               Vorn = Welle; ohne den Ordner Hinten = tvos-Bild, Vorn transparent
  Top Shelf 1920x720 und 2320x720 (@1x/@2x)    Verlauf aus dem Master auf volle Breite, Scheibe mittig, kein Text
"""
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

R = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
A = os.path.join(R, "App/Gemeinsam/Assets.xcassets")
V = os.path.expanduser(sys.argv[1] if len(sys.argv) > 1 else "~/Testdaten/icon")
B = os.path.join(A, "App Icon & Top Shelf Image.brandassets")


def lade(name):
    return Image.open(os.path.join(V, name))


def speichere(bild, *pfad):
    ziel = os.path.join(*pfad)
    bild.save(ziel, optimize=True)
    print(os.path.relpath(ziel, R), bild.size, bild.mode)


def mac_form(master, kante=1024):
    """macOS-Icon: Inhalt als abgerundetes Quadrat 824 in 1024 (Eckradius 185.4), weicher Schatten darunter"""
    s = kante / 1024
    innen = round(824 * s)
    rand = (kante - innen) // 2
    radius = 185.4 * s
    inhalt = master.convert("RGB").resize((innen, innen), Image.LANCZOS)
    # Maske in vierfacher Groesse zeichnen und verkleinern: glatte Kante
    m4 = Image.new("L", (innen * 4, innen * 4), 0)
    ImageDraw.Draw(m4).rounded_rectangle((0, 0, innen * 4 - 1, innen * 4 - 1), radius=radius * 4, fill=255)
    maske = m4.resize((innen, innen), Image.LANCZOS)
    bild = Image.new("RGBA", (kante, kante), (0, 0, 0, 0))
    if kante >= 64:
        schatten = Image.new("L", (kante, kante), 0)
        schatten.paste(maske, (rand, rand + round(10 * s)))
        schatten = schatten.filter(ImageFilter.GaussianBlur(12 * s)).point(lambda v: int(v * 0.32))
        bild.putalpha(schatten)  # schwarz mit der Deckkraft des Schattens
    flaeche = Image.new("RGBA", (kante, kante), (0, 0, 0, 0))
    flaeche.paste(inhalt, (rand, rand), maske)
    return Image.alpha_composite(bild, flaeche)


def top_shelf(master, breite, hoehe):
    """Master mittig in voller Hoehe; links und rechts der Verlauf des Masters, weich fortgesetzt"""
    m = master.convert("RGB")
    # Grund: Master auf die volle Breite gezogen und stark weichgezeichnet (nur die Farbverlaeufe bleiben)
    klein = m.resize((24, 24), Image.LANCZOS)
    grund = klein.resize((breite, hoehe), Image.BICUBIC).filter(ImageFilter.GaussianBlur(hoehe / 12))
    # Spalten am Rand des Masters nach aussen fortsetzen, damit Grund und Mitte farblich anschliessen
    seite = hoehe
    mitte = m.resize((seite, seite), Image.LANCZOS)
    links = mitte.crop((0, 0, 1, seite)).resize(((breite - seite) // 2 + 2, seite))
    rechts = mitte.crop((seite - 1, 0, seite, seite)).resize(((breite - seite) // 2 + 2, seite))
    rand = Image.new("RGB", (breite, hoehe))
    rand.paste(links, (0, 0))
    rand.paste(rechts, (breite - rechts.width, 0))
    rand.paste(mitte, ((breite - seite) // 2, 0))  # sonst liefe beim Weichzeichnen Schwarz in die Raender
    rand = rand.filter(ImageFilter.GaussianBlur(hoehe / 30))
    bild = Image.blend(grund, rand, 0.65)
    # Mitte mit weichen Seitenkanten einblenden
    maske = Image.new("L", (seite, seite), 255)
    weich = int(seite * 0.25)
    d = ImageDraw.Draw(maske)
    for x in range(weich):
        v = int(255 * (x / weich) ** 1.5)
        d.line([(x, 0), (x, seite)], fill=v)
        d.line([(seite - 1 - x, 0), (seite - 1 - x, seite)], fill=v)
    bild.paste(mitte, ((breite - seite) // 2, 0), maske)
    return bild


def schreibe_json(pfad, daten):
    import json
    os.makedirs(os.path.dirname(pfad), exist_ok=True)
    with open(pfad, "w") as f:
        json.dump(daten, f, indent=2)
        f.write("\n")


def tvos_ebenen(ordner):
    """Echte Parallax-Ebenen des Owners (tvos-ebenen/1-hintergrund, 2-scheibe, 3-welle, je 1280x768): drei Ebenen,
    in Contents.json von vorn nach hinten Vorn (Welle), Mitte (Scheibe), Hinten (Hintergrund, undurchsichtig)"""
    quellen = (("Vorn", "3-welle.png"), ("Mitte", "2-scheibe.png"), ("Hinten", "1-hintergrund.png"))
    info = {"info": {"author": "xcode", "version": 1}}
    for stack, groessen in (("App Icon.imagestack", (("400x240@1x.png", "1x", (400, 240)), ("400x240@2x.png", "2x", (800, 480)))),
                            ("App Icon - App Store.imagestack", (("1280x768@1x.png", "1x", (1280, 768)),))):
        schreibe_json(os.path.join(B, stack, "Contents.json"),
                      {**info, "layers": [{"filename": f"{n}.imagestacklayer"} for n, _ in quellen]})
        for name, datei in quellen:
            q = Image.open(os.path.join(ordner, datei))
            q = q.convert("RGB") if name == "Hinten" else q.convert("RGBA")
            lage = os.path.join(B, stack, f"{name}.imagestacklayer")
            schreibe_json(os.path.join(lage, "Contents.json"), info)
            schreibe_json(os.path.join(lage, "Content.imageset", "Contents.json"),
                          {"images": [{"filename": d, "idiom": "tv", "scale": sk} for d, sk, _ in groessen], **info})
            for d, _, groesse in groessen:
                speichere(q if q.size == groesse else q.resize(groesse, Image.LANCZOS), lage, "Content.imageset", d)


def main():
    if not os.path.isdir(V):
        sys.exit(f"Vorlagen fehlen: {V}")
    i1024 = lade("icon-1024.png").convert("RGB")
    master = lade("icon-master-1174.png")

    ai = os.path.join(A, "AppIcon.appiconset")
    speichere(i1024, ai, "ios-1024.png")
    for n in (16, 32, 128, 256, 512):
        for f in (1, 2):
            speichere(mac_form(master, n * f), ai, f"mac-{n}@{f}x.png")

    ebenen = os.path.join(V, "tvos-ebenen")
    if os.path.isdir(ebenen):
        tvos_ebenen(ebenen)
    else:
        for stack, groessen in (("App Icon.imagestack", (("400x240@1x.png", "tvos-400x240.png"), ("400x240@2x.png", "tvos-800x480.png"))),
                                ("App Icon - App Store.imagestack", (("1280x768@1x.png", "tvos-1280x768.png"),))):
            for datei, vorlage in groessen:
                hinten = lade(vorlage).convert("RGB")
                speichere(hinten, B, stack, "Hinten.imagestacklayer/Content.imageset", datei)
                speichere(Image.new("RGBA", hinten.size, (0, 0, 0, 0)), B, stack, "Vorn.imagestacklayer/Content.imageset", datei)

    for name, breite in (("Top Shelf Image.imageset", 1920), ("Top Shelf Image Wide.imageset", 2320)):
        gross = top_shelf(master, breite * 2, 1440)
        speichere(gross, B, name, f"{breite}x720@2x.png")
        speichere(gross.resize((breite, 720), Image.LANCZOS), B, name, f"{breite}x720@1x.png")


if __name__ == "__main__":
    main()
