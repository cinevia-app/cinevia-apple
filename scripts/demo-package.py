#!/usr/bin/env python3
"""Demo package of the app (App/Demo/) for the built-in demo mode ("View Demo", App Review guideline 2.1).

    scripts/demo-server.sh --background && scripts/demo-server.sh --stop   # once: posters, backdrops, test media
    scripts/demo-package.py                                                  # rewrite App/Demo/

The source is the made-up demo catalog (scripts/demo/catalog.json) with the generated posters and backdrops from
build/demo/ (scripts/demo-poster.py, the example server's backdrop tool) and the synthetic test media (the submodule's
test media tool: test pattern and test tone, no third-party content). For the app:

- only three test media (1080p SDR, 576p PAL, 2160p HDR10; about 27 MB together); the other versions point to 1080p
- runtimes from the catalog are dropped: the clips are 10 s long, seeking and Continue Watching should match that;
  progress is converted to the clip (share of the old runtime)
- no image credits (backdrops and candidate images are generated), no mention of TMDB
- name "Demo"

The catalog keys and the folder names catalog.json, poster/, backdrop/ and candidates/ are those of the example
server in the submodule (it reads them in the app too); test_media/ is the app's folder (DemoMode.swift).
"""
import json
import os
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.join(ROOT, "scripts/demo/catalog.json")
BUILD = os.path.join(ROOT, "build/demo")
TARGET = os.path.join(ROOT, "App/Demo")
MEDIA = ["h264-1080p23976-sdr", "h264-576p25-pal", "hevc10-2160p23976-hdr10"]
REPLACEMENT = "h264-1080p23976-sdr"
CLIP = 10.0
TEST_MEDIA = "test_media"
# Folders of build/demo that the example server reads (names of the submodule)
IMAGE_FOLDERS = ["poster", "backdrop", "candidates"]


def main():
    for n in MEDIA:
        if not os.path.exists(os.path.join(BUILD, TEST_MEDIA, n + ".expected.json")):
            sys.exit(f"{n} missing in build/demo/{TEST_MEDIA}: start scripts/demo-server.sh once first")
    k = json.load(open(SOURCE, encoding="utf-8"))
    # Catalog keys are the example server's (German until the submodule moves)
    k["_note"] = ("Demo catalog of the app (scripts/demo-package.py). All titles, names and contents are made up; "
                     "posters, backdrops and media are generated (test pattern and test tone).")
    k["name"] = "Demo"
    k.pop("candidates_without_image", None)
    runtime = {}
    for t in k["title"]:
        if t["medium"] not in MEDIA:
            t["medium"] = REPLACEMENT
        runtime[t["id"]] = t.pop("runtime", None)
        t.pop("backdrop_attribution", None)
        t.pop("bitmapSubtitle", None)
        for x in t.get("candidates", []):
            x.pop("nachweis", None)
    for f in k.get("progressUpdates", []):
        old = runtime.get(f["title"]) or 0
        if old > 0:
            f["position"] = round(min(f["position"] / old, 0.9) * CLIP, 1)
        else:
            f["position"] = min(f["position"], CLIP * 0.5)
    if os.path.isdir(TARGET):
        shutil.rmtree(TARGET)
    os.makedirs(os.path.join(TARGET, TEST_MEDIA))
    with open(os.path.join(TARGET, "catalog.json"), "w", encoding="utf-8") as d:
        json.dump(k, d, ensure_ascii=False, indent=1)
        d.write("\n")
    for folder in IMAGE_FOLDERS:
        q = os.path.join(BUILD, folder)
        if os.path.isdir(q):
            shutil.copytree(q, os.path.join(TARGET, folder))
    for n in MEDIA:
        expected = json.load(open(os.path.join(BUILD, TEST_MEDIA, n + ".expected.json"), encoding="utf-8"))
        shutil.copy(os.path.join(BUILD, TEST_MEDIA, n + ".expected.json"), os.path.join(TARGET, TEST_MEDIA))
        shutil.copy(os.path.join(BUILD, TEST_MEDIA, expected["file"]), os.path.join(TARGET, TEST_MEDIA))
    size = sum(os.path.getsize(os.path.join(a, f)) for a, _, fs in os.walk(TARGET) for f in fs)
    print(f"App/Demo: {len(k['title'])} titles, {size / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
