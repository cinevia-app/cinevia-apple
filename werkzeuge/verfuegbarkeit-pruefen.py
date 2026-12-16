#!/usr/bin/env python3
"""Nicht verfuegbare Titel gegen die Umwandeln-Attrappe pruefen (Auftrag Engine 11, Punkt 1): Datei weg, Datei wieder da.

Die laufende App (Steuerung) haengt an der Attrappe vor dem Demo-Server:

    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/umwandeln-attrappe.py --port 8794 &
    xcrun simctl launch --terminate-running-process <sim> software.juergenkoller.cinevia \\
        -server http://127.0.0.1:8794 -server-token demo -steuerung-port 47896 -steuerung-token t -einrichtung-hinweise aus
    werkzeuge/verfuegbarkeit-pruefen.py [--titel tit-2001] [--attrappe http://127.0.0.1:8794]

Ablauf: Titel merken, Fortschritt am Server setzen (PUT /fortschritt, Token des Demo-Servers wie die App); Datei weg (abbild_fehlt) -> nicht_verfuegbar_lesen
nennt den Titel mit Grund, die Detailseite zeigt nicht_verfuegbar, Abspielen ist 409 titel_nicht_verfuegbar und fragt den
Stream nicht an; die anderen beiden Gruende erscheinen ebenso. Nur die Datei weg (Liste und Aushandeln wissen es noch nicht): der
Stream bekommt 404 datei_fehlt, Abspielen endet mit 409 titel_nicht_verfuegbar, und niemand fragt nach (Zaehler der
Attrappe bleibt stehen). Datei wieder da: Kennung,
Fortschritt und Merkliste unveraendert, Abspielen geht wieder. Ende 0 = alles wie erwartet.
"""
import argparse, json, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--titel", default="tit-2001")
a.add_argument("--attrappe", default="http://127.0.0.1:8794")
a.add_argument("--server-token", default="demo")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"
T = args.titel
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


def st(m, p, k=None):
    return anfrage(B + p, m, k, args.token)


def attrappe(p, k=None, m="POST"):
    return anfrage(args.attrappe + p, m, k)[1]


def server(p, m="GET", k=None):
    return anfrage(args.attrappe + "/api/v1" + p, m, k, token=args.server_token)


def pruefe(text, ok, extra=""):
    print(("ok    " if ok else "FEHLER") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        fehler.append(text)


def fortschritt():
    s, f = server(f"/fortschritt/{T}")
    return round(f.get("position", -1)) if s == 200 else None


def element(ansicht, eid):
    return next((e for e in ansicht.get("elemente", []) if e["id"] == eid), None)


attrappe("/attrappe/zuruecksetzen")
s, _ = st("GET", "/server")
pruefe("Steuerung erreichbar", s == 200, str(s))
st("POST", "/ansicht", {"bildschirm": "mediathek"})
st("PUT", "/merkliste", {"titel_id": T, "gemerkt": True})
jetzt = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
s, f = server(f"/fortschritt/{T}", "PUT", {"position": 4, "dauer": 6420, "gesehen": False, "geaendert_am": jetzt})
pos_vorher = fortschritt()
pruefe("Fortschritt gesetzt", pos_vorher == 4, f"{s} {pos_vorher}")

# Datei weg
for grund in ["wird_kopiert", "quelle_nicht_erreichbar", "abbild_fehlt"]:
    attrappe("/attrappe/weg", {"titel_id": T, "grund": grund})
    s, n = st("GET", "/nicht-verfuegbar")
    e = next((x for x in n.get("eintraege", []) if x["titel_id"] == T), None)
    pruefe(f"nicht_verfuegbar_lesen nennt {T} mit {grund}", s == 200 and e is not None and e.get("grund") == grund, json.dumps(n)[:300])
    pruefe(f"Anzahl {grund}", n.get("anzahl") == 1 and n.get("je_grund", {}).get(grund) == 1, json.dumps(n.get("je_grund")))
s, v = st("POST", "/ansicht", {"titel_id": T})
el = element(v, "nicht_verfuegbar")
pruefe("Detailseite zeigt nicht_verfuegbar (abbild_fehlt)", el is not None and el.get("details") == "abbild_fehlt", json.dumps(el))
s, v = st("POST", "/ansicht", {"bildschirm": "nicht_abspielbar"})
pruefe("Bildschirm nicht_abspielbar mit Eintrag", v.get("bildschirm") == "nicht_abspielbar" and element(v, f"nicht_abspielbar:{T}") is not None,
       json.dumps(v)[:300])
st("POST", "/ansicht", {"bildschirm": "mediathek"})
vorher_404 = attrappe("/attrappe/stand", m="GET").get("stream_404", {})
s, f = st("POST", "/wiedergabe", {"titel_id": T})
pruefe("Abspielen: 409 titel_nicht_verfuegbar", s == 409 and f.get("code") == "titel_nicht_verfuegbar", f"{s} {json.dumps(f)[:200]}")
pruefe("dabei kein Stream angefragt", attrappe("/attrappe/stand", m="GET").get("stream_404", {}) == vorher_404)
s, m = st("GET", "/merkliste")
pruefe("Merkliste behaelt den Titel", any(x["titel_id"] == T for x in m.get("eintraege", [])))
pruefe("Fortschritt bleibt", fortschritt() == pos_vorher, f"{fortschritt()} statt {pos_vorher}")

# Datei wieder da
attrappe("/attrappe/da", {"titel_id": T})
s, n = st("GET", "/nicht-verfuegbar")
pruefe("wieder da: nicht_verfuegbar_lesen leer", s == 200 and n.get("anzahl") == 0, json.dumps(n)[:200])
s, v = st("POST", "/ansicht", {"titel_id": T})
pruefe("Detailseite ohne Hinweis", element(v, "nicht_verfuegbar") is None)
s, z = st("POST", "/wiedergabe", {"titel_id": T, "position": pos_vorher})
pruefe("wieder abspielbar, gleiche Kennung", s == 200 and z.get("titel_id") == T, f"{s} {json.dumps(z)[:200]}")

time.sleep(3)
st("POST", "/befehle", {"befehl": "stopp"})
time.sleep(1)

# Nur die Datei weg (Liste und Aushandeln wissen es noch nicht): Stream 404 datei_fehlt, kein neuer Versuch
attrappe("/attrappe/weg", {"titel_id": T, "grund": "abbild_fehlt", "nur_stream": True})
s, f = st("POST", "/wiedergabe", {"titel_id": T})
pruefe("Stream 404: Abspielen 409 titel_nicht_verfuegbar", s == 409 and f.get("code") == "titel_nicht_verfuegbar", f"{s} {json.dumps(f)[:200]}")
z1 = sum(attrappe("/attrappe/stand", m="GET").get("stream_404", {}).values())
time.sleep(10)
z2 = sum(attrappe("/attrappe/stand", m="GET").get("stream_404", {}).values())
s, w = st("GET", "/zustand")
pruefe("Stream 404 kam an", z1 >= 1, str(z1))
pruefe("kein neuer Versuch nach 404", z2 == z1, f"{z1} -> {z2}")
pruefe("Wiedergabe steht mit Fehler", w.get("status") == "fehler", json.dumps(w)[:200])
print("      Anfragen mit 404:", z2, "| Meldung:", (w.get("meldung") or "")[:140])
st("POST", "/befehle", {"befehl": "stopp"})
attrappe("/attrappe/da", {})
st("PUT", "/merkliste", {"titel_id": T, "gemerkt": False})
print("Befunde:", len(fehler))
sys.exit(1 if fehler else 0)
