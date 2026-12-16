#!/usr/bin/env python3
"""Selbstaktualisierung auf der Server-Seite der App pruefen (Auftrag Engine 19, Punkt 3), gegen die Attrappe.

    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/aktualisierung-attrappe.py --schritt 2.5 --neustart 4 &
    werkzeuge/aktualisierung-pruefen.py --sim <udid> [--attrappe http://127.0.0.1:8791]

Ablauf: App startet gegen die Attrappe (Fassung 0.3.0, angeboten 0.3.1). server_lesen und server_aktualisierung_lesen
zeigen das Angebot; der Bildschirm server_stand hat Zustand, "Jetzt nachsehen" und "Einspielen" (aktivieren gibt 409,
nur nach Rueckfrage auf dem Bildschirm). Jetzt nachsehen setzt zuletzt_geprueft. Einspielen mit falscher Fassung 409
version_passt_nicht, mit der angebotenen 0.3.1: laeuft; die Seite verfolgt den Lauf (Schritte, Neustart mit Port zu,
neustart_wartet), danach fertig mit Version 0.3.1, server_lesen zeigt 0.3.1 und kein Angebot mehr. Zum Schluss mit
--ohne-verwalten (zweite Attrappe noetig) nicht; das prueft der Vollstaendigkeitslauf (403). Ende 0 = alles wie erwartet.
"""
import argparse, json, subprocess, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--sim", required=True)
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--attrappe", default="http://127.0.0.1:8791")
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
    except OSError:
        return 0, {}


def st(m, p, k=None):
    return anfrage(B + p, m, k, args.token)


def pruefe(text, ok, extra=""):
    print(("ok    " if ok else "FEHLER") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        fehler.append(text)


def ids(v):
    return [e["id"] for e in v.get("elemente", [])]


anfrage(args.attrappe + "/attrappe/zuruecksetzen", "POST", {})
port = args.attrappe.rsplit(":", 1)[1]
subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", args.sim, APP, "-server", f"http://127.0.0.1:{port}",
                "-server-token", "demo", "-steuerung-port", args.port, "-steuerung-token", args.token, "-einrichtung-hinweise", "aus"],
               capture_output=True, text=True)
for _ in range(60):
    if st("GET", "/server")[0] == 200:
        break
    time.sleep(0.5)
time.sleep(3)

s, sv = st("GET", "/server/stand")
ak = sv.get("aktualisierung") or {}
pruefe("server_lesen: Fassung 0.3.0, aktualisierung_verfuegbar 0.3.1", s == 200 and sv.get("version") == "0.3.0"
       and ak.get("verfuegbar_laut_server") == "0.3.1", json.dumps(sv)[:300])
s, a1 = st("GET", "/server/aktualisierung")
pruefe("server_aktualisierung_lesen: verfuegbar 0.3.1, weg automatisch, darf_einspielen", s == 200 and a1.get("stand") == "da"
       and (a1.get("verfuegbar") or {}).get("version") == "0.3.1" and a1.get("weg") == "automatisch"
       and a1.get("darf_einspielen") is True and a1.get("zustand") == "verfuegbar", json.dumps(a1)[:300])
s, v = st("POST", "/ansicht", {"bildschirm": "server_stand"})
time.sleep(1.5)
s, v = st("GET", "/ansicht")
pruefe("Bildschirm server_stand: Zustand, Jetzt nachsehen, Einspielen",
       all(i in ids(v) for i in ("aktualisierung_zustand", "aktualisierung_pruefen", "aktualisierung_einspielen")), str(ids(v))[:300])
s, _ = st("POST", "/ansicht", {"aktivieren": "aktualisierung_einspielen"})
pruefe("aktivieren aktualisierung_einspielen: 409 (nur nach Rueckfrage)", s == 409, str(s))
s, _ = st("POST", "/ansicht", {"aktivieren": "aktualisierung_pruefen"})
s, a2 = st("GET", "/server/aktualisierung")
pruefe("Jetzt nachsehen: zuletzt_geprueft gesetzt", bool(a2.get("zuletzt_geprueft")), json.dumps(a2)[:200])
s, f = st("POST", "/server/aktualisierung/einspielen", {"version": "9.9.9"})
pruefe("einspielen 9.9.9: 409 version_passt_nicht", s == 409 and f.get("code") == "version_passt_nicht", f"{s} {f}")
s, e = st("POST", "/server/aktualisierung/einspielen", {"version": "0.3.1"})
pruefe("einspielen 0.3.1: laeuft, verfolgt", s == 200 and e.get("zustand") == "laeuft" and e.get("verfolgt") is True, f"{s} {json.dumps(e)[:300]}")

schritte, neustart_gesehen, ende, letzt = [], False, time.time() + 90, {}
while time.time() < ende:
    time.sleep(0.7)
    # Ohne Neuladen lesen: Bildschirm-Stand der Seite (server_lesen laedt nur /server)
    s, sv = st("GET", "/server/stand")
    letzt = sv.get("aktualisierung") or {}
    if letzt.get("schritt") and (not schritte or schritte[-1] != letzt["schritt"]):
        schritte.append(letzt["schritt"])
    neustart_gesehen |= letzt.get("neustart_wartet") is True
    if letzt.get("zustand") in ("fertig", "fehlgeschlagen") and not letzt.get("verfolgt"):
        break
pruefe("Schritte gesehen (laden ... neustart)", "laden" in schritte and "neustart" in schritte, str(schritte))
pruefe("Neustart: Server kurz weg (neustart_wartet)", neustart_gesehen)
pruefe("Ende: fertig, Fassung 0.3.1", letzt.get("zustand") == "fertig" and letzt.get("version") == "0.3.1", json.dumps(letzt)[:300])
s, sv = st("GET", "/server/stand")
pruefe("server_lesen danach: Version 0.3.1, kein Angebot", sv.get("version") == "0.3.1"
       and (sv.get("aktualisierung") or {}).get("verfuegbar_laut_server") is None, json.dumps(sv)[:300])
s, f = st("POST", "/server/aktualisierung/einspielen", {"version": "0.3.1"})
pruefe("einspielen danach: 409 keine_aktualisierung", s == 409 and f.get("code") == "keine_aktualisierung", f"{s} {f}")

print(f"\n{len(fehler)} Fehler" + (": " + "; ".join(fehler) if fehler else ""))
sys.exit(1 if fehler else 0)
