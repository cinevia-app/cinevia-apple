#!/usr/bin/env python3
"""Checks the demo mode for App Review ("View Demo") in English and German on the Mac, without XCTest.

Launches the built macOS app per language with a control port, goes through the demo like
App/UITests-Shared/DemoTests.swift (demo button, library with the demo catalog, series with episodes, detail page,
playing the built-in clip, settings, ending the demo) and checks that the visible texts are in that language.

  scripts/demo-check.py [--app build/dd-en-macOS/Build/Products/Debug/Cinevia.app] [--languages en,de] [--port <free port>]

Exit code 0 if everything holds in every language. Needs a Debug or Release-Test build (control API).
"""
import argparse, json, os, socket, subprocess, sys, tempfile, time, urllib.request

# Visible texts per language (String Catalog: English source, German translation)
TEXTS = {
    "en": {"demo": "View Demo", "settings": "Settings"},
    "de": {"demo": "Demo ansehen", "settings": "Einstellungen"},  # language-check: german-data (German interface)
}

p = argparse.ArgumentParser()
p.add_argument("--app", default="build/dd-en-macOS/Build/Products/Debug/Cinevia.app")
p.add_argument("--languages", default="en,de")
p.add_argument("--port", type=int, default=0, help="0: a free port per language")
args = p.parse_args()
binary = os.path.join(args.app, "Contents", "MacOS", "Cinevia")
if not os.path.exists(binary):
    sys.exit(f"app not found: {binary}")
TOKEN = "demo-check"
failures = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else f"  [{str(detail)[:300]}]"))
    if not ok:
        failures.append(label)


def free_port():
    with socket.socket() as k:
        k.bind(("127.0.0.1", 0))
        return k.getsockname()[1]


port = args.port


def call(method, path, body=None, timeout=40):
    r = urllib.request.Request(f"http://127.0.0.1:{port}/api/v2{path}", method=method,
                               data=json.dumps(body).encode() if body is not None else None,
                               headers={"Authorization": f"Bearer {TOKEN}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=timeout) as a:
            return a.status, json.loads(a.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")
    except Exception as e:  # not up yet, connection refused
        return 0, {"error": str(e)}


def texts(view):
    return [str(e.get("text") or "") for e in view.get("elements") or []]


def ids(view):
    return [e.get("id") for e in view.get("elements") or []]


for language in args.languages.split(","):
    print(f"== {language}")
    port = args.port or free_port()
    log = tempfile.NamedTemporaryFile("w+", prefix=f"demo-check-{language}-", suffix=".log", delete=False)
    app = subprocess.Popen([binary, "-AppleLanguages", f"({language})", "-AppleLocale", language,
                            "-without-server", "-setup-hints", "off", "-restore", "off", "-profile-picker", "off",
                            "-control-port", str(port), "-control-token", TOKEN],
                           stdout=log, stderr=subprocess.STDOUT)
    try:
        view = {}
        # In a VM the first start can take 30 s and more (VideoToolbox decoder list via paravirtualization)
        for _ in range(180):
            s, view = call("GET", "/view", timeout=5)
            if s == 200 and "demo" in ids(view):
                break
            time.sleep(1)
        check(f"{language}: demo button at first launch", "demo" in ids(view), ids(view)[:20])
        demo = next((e for e in view.get("elements") or [] if e.get("id") == "demo"), {})
        check(f"{language}: demo button reads \"{TEXTS[language]['demo']}\"", demo.get("text") == TEXTS[language]["demo"], demo.get("text"))

        s, library = call("POST", "/view", {"activate": "demo"})
        time.sleep(2)
        s, library = call("GET", "/view")
        check(f"{language}: demo opens the library", library.get("screen") == "library", library.get("screen"))
        check(f"{language}: movie and series of the demo catalog",
              "title:tit-2001" in ids(library) and "series:ser-n-hafenamt-lindholm" in ids(library), ids(library)[:30])

        s, series = call("POST", "/view", {"activate": "series:ser-n-hafenamt-lindholm"})
        time.sleep(1)
        s, series = call("GET", "/view")
        check(f"{language}: episodes of the demo series", any(str(i).startswith("episode:") for i in ids(series)), ids(series)[:30])

        call("POST", "/view", {"screen": "library"})
        time.sleep(1)
        s, detail = call("POST", "/view", {"activate": "title:tit-2001"})
        time.sleep(1)
        s, detail = call("GET", "/view")
        check(f"{language}: play on the detail page", "play:dat-2001" in ids(detail), ids(detail))
        call("POST", "/view", {"activate": "play:dat-2001"})
        position = 0
        for _ in range(30):
            time.sleep(1.1)
            s, state = call("GET", "/state")
            position = state.get("position") or 0
            if position > 1:
                break
        check(f"{language}: the built-in clip plays", position > 1, f"position {position}, status {state.get('status')}")
        call("POST", "/commands", {"command": "stop"})
        time.sleep(1)

        s, settings = call("POST", "/view", {"screen": "settings"})
        time.sleep(1)
        s, settings = call("GET", "/view")
        check(f"{language}: settings reachable", settings.get("screen") == "settings", settings.get("screen"))
        shown = " | ".join(texts(settings))
        other = [t for l, m in TEXTS.items() if l != language for t in m.values()]
        check(f"{language}: settings texts in the language (no text of the other language)",
              not any(t in texts(settings) for t in other), shown[:300])

        s, end = call("POST", "/view", {"activate": "demo_quit"})
        time.sleep(2)
        s, end = call("GET", "/view")
        check(f"{language}: ending the demo leads back to the server screen", end.get("screen") == "server", end.get("screen"))
        check(f"{language}: demo offered again", "demo" in ids(end), ids(end)[:20])
    finally:
        app.terminate()
        try:
            app.wait(10)
        except subprocess.TimeoutExpired:
            app.kill()
        log.close()
        print(f"      app log: {log.name}")
        time.sleep(2)

print("demo-check: " + ("all ok" if not failures else f"{len(failures)} failed"))
sys.exit(1 if failures else 0)
