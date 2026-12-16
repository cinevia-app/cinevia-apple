#!/usr/bin/env python3
"""Faehigkeiten der Server pruefen (Auftrag Engine 23, Punkt 3; Checkliste Protokoll 1.0.0 Abschnitt 4).

Die App bietet Befunde, Aktualisierung und "Quelle hinzufuegen" nur an, wenn der Server sie kann, und laeuft nicht auf
404. Gegen werkzeuge/faehigkeiten-attrappe.py (vor dem Demo-Server) in allen Arten:

    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/faehigkeiten-attrappe.py &
    werkzeuge/faehigkeiten-pruefen.py [--mac <Cinevia.app>] [--sim <udid>] [--attrappe http://127.0.0.1:8789]

Je Art: server_lesen (`faehigkeiten`: je Operation, herkunft, aus_404), quelle_befunde_lesen, server_aktualisierung_lesen,
Bildschirm server_stand (Knopf "Befunde anzeigen", Formular "Quelle hinzufuegen", Aktualisierung) und die Zaehler der
Attrappe: wie viele Anfragen an nicht vorhandene Routen gingen (Soll 0; bei der Art luege genau eine je Operation, danach
lernt die App). Ende 0 = alles wie erwartet.
"""
import argparse, json, os, subprocess, sys, time, urllib.error, urllib.request

HIER = os.path.dirname(os.path.abspath(__file__))
a = argparse.ArgumentParser()
a.add_argument("--mac", default=os.path.join(HIER, "..", "build", "dd-mac", "Build", "Products", "Debug", "Cinevia.app"))
a.add_argument("--sim", help="iOS- oder tvOS-Simulator statt der Mac-App")
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--attrappe", default="http://127.0.0.1:8789")
a.add_argument("--quelle", default="qu-demo")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"
APP = "software.juergenkoller.cinevia"
fehler = []


def anfrage(url, m="GET", k=None, token=None):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    r = urllib.request.Request(url, method=m, data=json.dumps(k).encode() if k is not None else None, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=60) as x:
            return x.status, json.loads(x.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}
    except (urllib.error.URLError, ConnectionError):
        return 0, {}


def st(m, p, k=None):
    return anfrage(B + p, m, k, args.token)


def pruefe(text, ok, extra=""):
    print(("ok    " if ok else "FEHLER") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        fehler.append(text)


def ids():
    st("POST", "/ansicht", {"bildschirm": "server_stand"})
    time.sleep(2)
    return [e["id"] for e in st("GET", "/ansicht")[1].get("elemente", [])]


def attrappe(pfad, k=None):
    return anfrage(args.attrappe + pfad, "POST" if k is not None else "GET", k)[1]


# App gegen die Attrappe starten
port = args.attrappe.rsplit(":", 1)[1]
start = ["-server", f"http://127.0.0.1:{port}", "-server-token", "demo", "-steuerung-port", args.port, "-steuerung-token",
         args.token, "-einrichtung-hinweise", "aus", "-profilwahl", "aus"]
attrappe("/attrappe/modus", {"modus": "referenz"})
if args.sim:
    subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", args.sim, APP] + start, capture_output=True)
else:
    subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
    time.sleep(1)
    subprocess.run(["open", "-n", "-a", os.path.abspath(args.mac), "--args"] + start, check=True)
for _ in range(60):
    if st("GET", "/server/stand")[0] == 200:
        break
    time.sleep(0.5)
time.sleep(2)


def art(modus, **w):
    attrappe("/attrappe/modus", dict(modus=modus, **w))
    s, sv = st("GET", "/server/stand")
    f = sv.get("faehigkeiten") or {}
    return f.get("je") or {}, f


def lauf(name, modus, herkunft, angeboten, abgewiesen_soll, **w):
    """angeboten: Operationen, die die App anbieten soll (befunde, aktualisierung, quellen_laufzeit)"""
    print(f"\n--- {name} ---", flush=True)
    je, f = art(modus, **w)
    pruefe(f"{name}: server_lesen herkunft {herkunft}", f.get("herkunft") == herkunft, json.dumps(f))
    s, b = st("GET", f"/server/quellen/befunde?quelle={args.quelle}")
    if "befunde" in angeboten:
        pruefe(f"{name}: quelle_befunde_lesen 200", s == 200, f"{s} {json.dumps(b)[:200]}")
    else:
        pruefe(f"{name}: quelle_befunde_lesen 409 nicht_unterstuetzt", s == 409 and b.get("code") == "nicht_unterstuetzt",
               f"{s} {json.dumps(b)[:200]}")
    s, ak = st("GET", "/server/aktualisierung")
    soll = "da" if "aktualisierung" in angeboten else "nicht_unterstuetzt"
    pruefe(f"{name}: server_aktualisierung_lesen stand {soll}", s == 200 and ak.get("stand") == soll, f"{s} {json.dumps(ak)[:200]}")
    # Nach den Anfragen (die Art luege lernt erst aus dem 404): was die App jetzt anbietet
    s, sv = st("GET", "/server/stand")
    f = sv.get("faehigkeiten") or {}
    je = f.get("je") or {}
    for o in ("befunde", "aktualisierung", "quellen_laufzeit"):
        pruefe(f"{name}: {o} {'angeboten' if o in angeboten else 'nicht angeboten'}", je.get(o) is (o in angeboten), json.dumps(je))
    v = ids()
    pruefe(f"{name}: Knopf Befunde {'da' if 'befunde' in angeboten else 'weg'}",
           (f"quelle_befunde:{args.quelle}" in v) is ("befunde" in angeboten), str([i for i in v if "quelle" in i])[:300])
    pruefe(f"{name}: Quelle hinzufuegen {'da' if 'quellen_laufzeit' in angeboten else 'weg'}",
           ("quelle_anlegen" in v) is ("quellen_laufzeit" in angeboten), str([i for i in v if "quelle" in i])[:300])
    pruefe(f"{name}: keine Fehlermeldung zu Befunden", not any(i.startswith("befunde_meldung") for i in v), str(v)[:300])
    if "aktualisierung" not in angeboten:
        pruefe(f"{name}: Abschnitt Aktualisierung weg", not any(i.startswith("aktualisierung_") for i in v),
               str([i for i in v if i.startswith("aktualisierung")]))
    z = attrappe("/attrappe/stand")
    pruefe(f"{name}: Anfragen an fehlende Routen {abgewiesen_soll or 'keine'}", (z.get("abgewiesen") or {}) == abgewiesen_soll,
           json.dumps(z.get("abgewiesen")))
    return f


lauf("Referenz (Beispielserver 0.3.0, ohne Liste)", "referenz", "referenz_version", {"befunde", "aktualisierung", "quellen_laufzeit"}, {})
lauf("Alter Server (filmhort-server 0.2.0)", "alt", "aelter", set(), {})
lauf("Fremder Server ohne Liste", "fremd", "unbekannt", set(), {})
# Behauptet 0.3.0, kennt die Routen aber nicht: je Operation genau eine Anfrage, danach ausgeblendet
f = lauf("Server behauptet 0.3.0, Routen fehlen", "luege", "referenz_version", {"quellen_laufzeit"},
         {"befunde": 1, "aktualisierung": 1})
pruefe("luege: aus_404 befunde und aktualisierung", sorted(f.get("aus_404") or []) == ["aktualisierung", "befunde"], json.dumps(f))
# Noch einmal: die App fragt nicht wieder (Zaehler bleiben 0 nach dem Zuruecksetzen)
attrappe("/attrappe/zuruecksetzen", {})
st("GET", f"/server/quellen/befunde?quelle={args.quelle}")
st("GET", "/server/aktualisierung")
ids()
pruefe("luege, zweites Mal: keine Anfrage mehr", (attrappe("/attrappe/stand").get("abgewiesen") or {}) == {},
       json.dumps(attrappe("/attrappe/stand")))
f = lauf("Liste in erweiterungen: nur befunde", "liste", "liste", {"befunde"}, {}, liste=["befunde"])
pruefe("liste: aus_404 geleert (die Liste gilt)", not f.get("aus_404"), json.dumps(f))
lauf("Liste im Feld faehigkeiten: alle drei", "liste", "liste", {"befunde", "aktualisierung", "quellen_laufzeit"}, {},
     liste=["befunde", "aktualisierung", "quellen_laufzeit"], feld=True)
# Server-Stand 7b67be9 (Auftrag Engine 24, Punkt 4): der Pi nennt zwoelf Namen, der Demo-Server sieben
ALLE = {"befunde", "aktualisierung", "quellen_laufzeit"}
f = lauf("Pi-Stand 7b67be9: zwoelf Namen in erweiterungen", "pi", "liste", ALLE, {})
je = f.get("je") or {}
pruefe("pi: alle sechs Operationen der App (auch einrichtung, winkel, treffer_grund)",
       all(je.get(o) is True for o in ("befunde", "aktualisierung", "quellen_laufzeit", "einrichtung", "winkel", "treffer_grund")),
       json.dumps(je))
v = ids()
pruefe("pi: Hinweis 'Wiederhergestellt aus der Sicherung' sichtbar", "sicherung_wiederhergestellt" in v,
       str([i for i in v if i.startswith("sicherung")]))
s, sv = st("GET", "/server/stand")
w = (sv.get("sicherung") or {}).get("wiederhergestellt") or {}
pruefe("pi: server_lesen sicherung.wiederhergestellt (stand, am, version, text)",
       w.get("stand") == "2026-11-10T02:30:04Z" and w.get("version") == "0.3.0" and "Sicherung" in (w.get("text") or ""),
       json.dumps(w, ensure_ascii=False))
f = lauf("Demo-Server unveraendert (Beispielserver 7b67be9, sieben Namen)", "durch", "liste", ALLE, {})
pruefe("durch: einrichtung genannt, winkel und treffer_grund nicht (Beispielserver ohne die Felder)",
       (f.get("je") or {}).get("einrichtung") is True and (f.get("je") or {}).get("winkel") is False, json.dumps(f.get("je")))
lauf("Zurueck zur Referenz", "referenz", "referenz_version", ALLE, {})
pruefe("referenz: kein Hinweis zur Wiederherstellung", "sicherung_wiederhergestellt" not in ids(), "")

print(f"\n{len(fehler)} Fehler" + (": " + "; ".join(fehler) if fehler else ""))
sys.exit(1 if fehler else 0)
