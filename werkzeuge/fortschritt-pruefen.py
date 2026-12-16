#!/usr/bin/env python3
"""Weiterschauen ueber zwei Geraete gegen einen echten Server pruefen (PUT/GET /fortschritt, 409).

    werkzeuge/fortschritt-pruefen.py --server https://<pi>:48443 --zustand <datei> \
        --code-befehl "ssh <pi> 'grep Kopplung /tmp/filmhort-server-neu.log | tail -1'" \
        --erste tit-270 --zweite tit-655 schritt1|schritt2|pruefen

Beim ersten Lauf koppelt das Skript zwei Geraete ("Fortschritt-Pruefung A/B", Plattform skript) ueber POST /pairing;
den Code liest es mit --code-befehl aus dem Log des Servers. Die Tokens landen nur in --zustand (Rechte 0600), nie
auf stdout.

  schritt1  A meldet die erste Folge mitten drin; aelterer Stand von A gibt 409 mit `aktuell`; B liest den Stand von A,
            meldet weiter, A sieht den Stand von B (Geraet B in geraet_id)
  schritt2  B meldet die erste Folge zu Ende (gesehen), die zweite bleibt ohne Stand
  loeschen  DELETE /fortschritt fuer beide Folgen (Ausgangszustand)
"""
import argparse, json, os, re, ssl, subprocess, sys, time, urllib.request, urllib.error
from datetime import datetime, timezone, timedelta

CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE


def jetzt(versatz=0):
    return (datetime.now(timezone.utc) + timedelta(seconds=versatz)).strftime("%Y-%m-%dT%H:%M:%SZ")


def anfrage(basis, methode, pfad, token=None, koerper=None):
    daten = json.dumps(koerper).encode() if koerper is not None else None
    r = urllib.request.Request(basis + "/api/v1" + pfad, data=daten, method=methode)
    if token:
        r.add_header("Authorization", "Bearer " + token)
    if daten is not None:
        r.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=20) as a:
            roh = a.read()
            return a.status, (json.loads(roh) if roh else None)
    except urllib.error.HTTPError as f:
        roh = f.read()
        try:
            return f.code, json.loads(roh)
        except ValueError:
            return f.code, roh.decode(errors="replace")


def koppeln(basis, name, code_befehl):
    s, v = anfrage(basis, "POST", "/pairing", koerper={"geraet_name": name, "geraet_art": "skript", "plattform": "skript"})
    if s not in (200, 201, 202):
        sys.exit(f"POST /pairing {s}: {v}")
    vid = v["id"]
    code = None
    for _ in range(10):
        zeile = subprocess.run(code_befehl, shell=True, capture_output=True, text=True).stdout
        m = re.search(r"Kopplung " + re.escape(vid) + r":.*Code (\d+)", zeile)
        if m:
            code = m.group(1)
            break
        time.sleep(1)
    if not code:
        sys.exit(f"Code fuer {vid} nicht im Log gefunden")
    s, e = anfrage(basis, "POST", f"/pairing/{vid}/bestaetigen", koerper={"code": code})
    if s != 200:
        sys.exit(f"bestaetigen {s}: {e}")
    return {"geraet": e["geraet_id"], "token": e["token"]}


def lade_zustand(a):
    if os.path.exists(a.zustand):
        with open(a.zustand) as f:
            return json.load(f)
    z = {}
    for k, name in (("A", "Fortschritt-Pruefung A"), ("B", "Fortschritt-Pruefung B")):
        z[k] = koppeln(a.server, name, a.code_befehl)
    fd = os.open(a.zustand, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(z, f)
    return z


fehler = []


def erwarte(text, bedingung):
    print(("ok    " if bedingung else "FEHLER") + "  " + text)
    if not bedingung:
        fehler.append(text)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--server", required=True)
    p.add_argument("--zustand", required=True)
    p.add_argument("--code-befehl", required=True)
    p.add_argument("--erste", required=True)
    p.add_argument("--zweite", required=True)
    p.add_argument("--dauer", type=float, default=2700)
    p.add_argument("schritt", choices=["schritt1", "schritt2", "loeschen"])
    a = p.parse_args()
    z = lade_zustand(a)
    A, B = z["A"], z["B"]
    print(f"Geraete: A = {A['geraet']}, B = {B['geraet']}")
    f1 = "/fortschritt/" + a.erste

    if a.schritt == "schritt1":
        s, v = anfrage(a.server, "PUT", f1, A["token"], {"position": 1200, "dauer": a.dauer, "geaendert_am": jetzt(-120)})
        erwarte(f"A meldet {a.erste} bei 1200 s: {s}, geraet {v.get('geraet_id') if isinstance(v, dict) else v}",
                s == 200 and v.get("geraet_id") == A["geraet"] and v.get("gesehen") is False)
        s, v = anfrage(a.server, "PUT", f1, A["token"], {"position": 300, "dauer": a.dauer, "geaendert_am": jetzt(-3600)})
        akt = v.get("aktuell", {}) if isinstance(v, dict) else {}
        erwarte(f"A meldet aelteren Stand (vor 1 h, 300 s): {s} {v.get('code') if isinstance(v, dict) else v}, aktuell {akt.get('position')}",
                s == 409 and v.get("code") == "fortschritt_veraltet" and akt.get("position") == 1200)
        s, v = anfrage(a.server, "GET", f1, B["token"])
        erwarte(f"B liest {a.erste}: {s}, {v.get('position')} s von {v.get('geraet_id')}",
                s == 200 and v.get("position") == 1200 and v.get("geraet_id") == A["geraet"])
        s, v = anfrage(a.server, "PUT", f1, B["token"], {"position": 1500, "dauer": a.dauer, "geaendert_am": jetzt(-60)})
        erwarte(f"B meldet weiter bei 1500 s: {s}, geraet {v.get('geraet_id')}", s == 200 and v.get("geraet_id") == B["geraet"])
        s, v = anfrage(a.server, "GET", f1, A["token"])
        erwarte(f"A liest {a.erste}: {s}, {v.get('position')} s von {v.get('geraet_id')}",
                s == 200 and v.get("position") == 1500 and v.get("geraet_id") == B["geraet"])
        s, v = anfrage(a.server, "PUT", f1, A["token"], {"position": 1300, "dauer": a.dauer, "geaendert_am": jetzt(-90)})
        erwarte(f"A meldet Stand zwischen den beiden (vor 90 s): {s}, aktuell {v.get('aktuell', {}).get('position') if isinstance(v, dict) else v}",
                s == 409)
        s, v = anfrage(a.server, "GET", "/fortschritt/" + a.zweite, A["token"])
        erwarte(f"{a.zweite} ohne Stand: {s}", s == 404)
    elif a.schritt == "schritt2":
        s, v = anfrage(a.server, "PUT", f1, B["token"], {"position": a.dauer - 30, "dauer": a.dauer, "geaendert_am": jetzt(-10)})
        erwarte(f"B meldet {a.erste} bei {a.dauer - 30:.0f} s (ueber 92 %): {s}, gesehen {v.get('gesehen')}",
                s == 200 and v.get("gesehen") is True)
        s, v = anfrage(a.server, "GET", "/fortschritt?gesehen=true&limit=500", A["token"])
        ids = [e["titel_id"] for e in v.get("eintraege", [])]
        erwarte(f"A sieht {a.erste} unter gesehen=true", a.erste in ids)
    else:
        for t in (a.erste, a.zweite):
            s, _ = anfrage(a.server, "DELETE", "/fortschritt/" + t, A["token"])
            erwarte(f"DELETE {t}: {s}", s in (204, 404))
    print("ERGEBNIS " + ("gut" if not fehler else f"{len(fehler)} Fehler"))
    sys.exit(1 if fehler else 0)


if __name__ == "__main__":
    main()
