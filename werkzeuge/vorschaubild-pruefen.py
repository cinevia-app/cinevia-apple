#!/usr/bin/env python3
"""Poster-Rueckfall aus dem Vorschaubild gegen die Umwandeln-Attrappe pruefen (Auftrag Engine 11, Punkt 4).

    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/umwandeln-attrappe.py --port 8794 &
    werkzeuge/vorschaubild-pruefen.py --sim <udid> [--titel tit-2003] [--attrappe http://127.0.0.1:8794]

Ablauf: Attrappe nimmt dem Titel das Poster (Liste und Detail ohne Pfad, Bild 404, Auftrag vorschaubild wartet); die
Platte des Simulators vergisst das Poster des Titels, die App startet neu. Detailseite: Poster "keins". Dann die
Warteschlange offen (Einstellungen > Auftraege), das Vorschaubild kommt (Auftrag fertig, Pfad in Liste und Detail):
die App merkt es ohne Neustart, die Detailseite zeigt das Bild ("da"), und die Attrappe sah eine neue Bildanfrage.
Zum Schluss Uebersicht mit laeuft_seit und naechster_fertig. Ende 0 = alles wie erwartet.
"""
import argparse, glob, json, os, shutil, subprocess, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--sim", required=True)
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--titel", default="tit-2003")
a.add_argument("--attrappe", default="http://127.0.0.1:8794")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"
T = args.titel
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
    except OSError:
        return 0, {}


def st(m, p, k=None):
    return anfrage(B + p, m, k, args.token)


def attrappe(p, k=None, m="POST"):
    return anfrage(args.attrappe + p, m, k)[1]


def pruefe(text, ok, extra=""):
    print(("ok    " if ok else "FEHLER") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        fehler.append(text)


def element(ansicht, eid):
    return next((e for e in ansicht.get("elemente", []) if e["id"] == eid), None)


def poster_stand(warten, soll):
    """Detailseite oeffnen und auf den Stand des Posters warten ("keins", "da ...")"""
    ende, d = time.time() + warten, None
    st("POST", "/ansicht", {"titel_id": T})
    while time.time() < ende:
        _, v = st("GET", "/ansicht")
        d = (element(v, "poster") or {}).get("details")
        if d and d.startswith(soll):
            return d
        time.sleep(0.5)
    return d


def anfragen():
    return attrappe("/attrappe/stand", m="GET").get("vorschau", {}).get(T, {}).get("anfragen", 0)


attrappe("/attrappe/zuruecksetzen")
attrappe("/attrappe/ohne-poster", {"titel_id": T})

# Platte des Simulators: Poster des Titels vergessen (alle Server) und den HTTP-Zwischenspeicher von URLSession (der
# hielte das Bild eines frueheren Laufs nach max-age), dann neu starten
subprocess.run(["xcrun", "simctl", "terminate", args.sim, APP], capture_output=True)
daten = subprocess.run(["xcrun", "simctl", "get_app_container", args.sim, APP, "data"], capture_output=True, text=True).stdout.strip()
weg = glob.glob(os.path.join(daten, "Library/Caches/Poster/*/" + T + ".*")) if daten else []
for f in weg:
    os.remove(f)
if daten:
    shutil.rmtree(os.path.join(daten, "Library/Caches", APP), ignore_errors=True)
print(f"      Platte: {len(weg)} Dateien von {T} entfernt", flush=True)
port = args.attrappe.rsplit(":", 1)[1]
subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", args.sim, APP, "-server", f"http://127.0.0.1:{port}",
                "-server-token", "demo", "-steuerung-port", args.port, "-steuerung-token", args.token, "-einrichtung-hinweise", "aus"],
               capture_output=True, text=True)
for _ in range(60):
    if st("GET", "/server")[0] == 200:
        break
    time.sleep(0.5)
time.sleep(3)

d = poster_stand(10, "keins")
pruefe("ohne Poster: Detailseite zeigt keins", d == "keins", str(d))
pruefe("Bild am Server angefragt (404)", anfragen() >= 1, str(anfragen()))

s, v = st("POST", "/ansicht", {"bildschirm": "auftraege"})
pruefe("Warteschlange offen", v.get("bildschirm") == "auftraege", json.dumps(v)[:200])
time.sleep(6)
vorher = anfragen()
attrappe("/attrappe/vorschaubild", {"titel_id": T})
time.sleep(8)  # Auftragsliste fragt alle 5 s nach, solange ein Auftrag wartet
_, liste = st("GET", "/auftraege")
fertig = next((x for x in liste.get("eintraege", []) if x.get("art") == "vorschaubild" and x.get("titel_id") == T), None)
pruefe("Auftrag vorschaubild fertig in der Liste", fertig is not None and fertig.get("status") == "fertig", json.dumps(fertig)[:200])

d = poster_stand(10, "da")
pruefe("Detailseite zeigt das Vorschaubild", d is not None and d.startswith("da"), str(d))
pruefe("neue Bildanfrage nach dem Vorschaubild", anfragen() > vorher, f"{vorher} -> {anfragen()}")
_, v = st("POST", "/ansicht", {"bildschirm": "mediathek"})
h = v.get("hinweis") or ""
print("      Mediathek:", h[-160:], flush=True)
pruefe("Zaehler erneuert", " 0 erneuert" not in h and "erneuert" in h, h[-120:])

# Uebersicht der Warteschlange: laeuft_seit und naechster_fertig (die Attrappe hat auf-2 laufend)
s, u = st("GET", "/umwandler/uebersicht")
pruefe("Uebersicht mit laeuft_seit und naechster_fertig", s == 200 and "laeuft_seit" in u and "naechster_fertig" in u, json.dumps(u)[:300])
z = u.get("zeilen", [])
pruefe("Zeilen nennen beides", any("läuft seit" in x or "running since" in x for x in z) and any("fertig etwa" in x or "done around" in x for x in z),
       json.dumps(z, ensure_ascii=False))
print("      Zeilen:", " | ".join(z), flush=True)

attrappe("/attrappe/zuruecksetzen")
print("Befunde:", len(fehler))
sys.exit(1 if fehler else 0)
