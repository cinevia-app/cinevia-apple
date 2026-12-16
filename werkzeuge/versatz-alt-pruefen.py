#!/usr/bin/env python3
"""Versatz gegen einen Server ohne /dateien/{id}/versatz (wie der Pi vor 968fa43): die App merkt ihn lokal weiter.

    werkzeuge/versatz-alt-pruefen.py [--geraet "iPhone 18 Pro Max"]     # App vorher bauen und installieren

Davor sitzt ein kleiner Vermittler (Port --vermittler), der alles an den Demo-Server weiterreicht, nur die Versatz-Route
nicht: dort 404 `pfad_unbekannt` wie ein alter Server. Erwartet: Abspielen klappt, `wiedergabe_versatz_setzen` wirkt,
`am_server` ist false, `gespeichert` true, nach Neustart der Fassung ist der Wert wieder da (lokal); der Vermittler
zaehlt hoechstens eine Anfrage an die Route je Start (danach fragt die App diesen Server nicht mehr).
"""
import argparse, http.server, importlib.util, json, os, re, sys, threading, time, urllib.error, urllib.request

HIER = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("voll", os.path.join(HIER, "steuerung-vollstaendig.py"))
voll = importlib.util.module_from_spec(spec)
spec.loader.exec_module(voll)
VERSATZ = re.compile(r"^/api/v1/dateien/[^/]+/versatz")
abgelehnt = []


def vermittler(port, ziel):
    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def weiter(self):
            pfad = self.path
            laenge = int(self.headers.get("Content-Length") or 0)
            koerper = self.rfile.read(laenge) if laenge else None
            if VERSATZ.match(pfad):
                abgelehnt.append(self.command + " " + pfad)
                d = json.dumps({"code": "nicht_gefunden", "detail": "Unbekannter Pfad " + pfad.split("?")[0],
                                "detail_code": "pfad_unbekannt", "detail_werte": {"pfad": pfad.split("?")[0]},
                                "status": 404, "title": "Not Found", "type": "about:blank"}).encode()
                self.send_response(404)
                self.send_header("Content-Type", "application/problem+json")
                self.send_header("Content-Length", str(len(d)))
                self.end_headers()
                self.wfile.write(d)
                return
            kopf = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection", "content-length")}
            q = urllib.request.Request(ziel + pfad, data=koerper, method=self.command, headers=kopf)
            try:
                a = urllib.request.urlopen(q, timeout=30)
                status, akopf, daten = a.status, a.headers, a.read()
            except urllib.error.HTTPError as e:
                status, akopf, daten = e.code, e.headers, e.read()
            self.send_response(status)
            for k, v in akopf.items():
                if k.lower() not in ("transfer-encoding", "connection", "content-length"):
                    self.send_header(k, v)
            self.send_header("Content-Length", str(len(daten)))
            self.end_headers()
            self.wfile.write(daten)

        do_GET = do_PUT = do_POST = do_PATCH = do_DELETE = weiter

    s = http.server.ThreadingHTTPServer(("127.0.0.1", port), H)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return s


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--geraet", default="iPhone 18 Pro Max")
    p.add_argument("--port", type=int, default=47895)
    p.add_argument("--demo-port", type=int, default=8799)
    p.add_argument("--vermittler", type=int, default=8796)
    a = p.parse_args()
    voll.demo_neu(a.demo_port)
    vermittler(a.vermittler, "http://127.0.0.1:%d" % a.demo_port)
    voll.app_neu(a.geraet, a.port, "versatzalt")
    time.sleep(2)
    app = voll.App("http://127.0.0.1:%d" % a.port, "versatzalt")
    app.lade_routen()
    lauf = voll.Lauf(app, "rest", os.path.join(voll.WURZEL, "build", "demo", "server.log"))
    r = lauf.ruf
    r("server_verbinden", {"adresse": "http://127.0.0.1:%d" % a.vermittler})
    zeilen = len(open(lauf.demo_log, errors="replace").read().splitlines())
    r("server_koppeln", {})
    r("server_koppeln", {"code": lauf.kopplungscode(zeilen)}, schritt="server_koppeln (Code)")
    r("wiedergabe_starten", {"titel_id": "tit-2104", "datei_id": "dat-2104"}, schritt="wiedergabe_starten (alter Server)")
    z = r("zustand_lesen")
    lauf.pruefe("Spielt trotz 404 beim Versatz", z and z.get("status") in ("spielt", "pausiert") and z.get("datei_id") == "dat-2104", str(z)[:200])
    v = r("wiedergabe_versatz_setzen", {"ton_ms": -80, "untertitel_ms": 200})
    time.sleep(1.2)
    v = r("wiedergabe_versatz_lesen", schritt="versatz nach setzen")
    lauf.pruefe("Lokal gemerkt, nicht am Server", v and v.get("ton_ms") == -80 and v.get("gespeichert") and v.get("am_server") is False, str(v))
    n = len(abgelehnt)
    lauf.pruefe("Nach dem ersten 404 fragt die App nicht mehr", n == 1, str(abgelehnt))
    r("wiedergabe_starten", {"titel_id": "tit-2104", "datei_id": "dat-2104"}, schritt="wiedergabe_starten (gleiche Fassung)")
    v = r("wiedergabe_versatz_lesen", schritt="versatz nach Neustart")
    lauf.pruefe("Nach Neustart lokal wieder da", v and v.get("ton_ms") == -80 and v.get("untertitel_ms") == 200, str(v))
    r("wiedergabe_versatz_setzen", {"ton_ms": 0, "untertitel_ms": 0}, schritt="versatz zuruecksetzen")
    r("wiedergabe_steuern", {"befehl": "stopp"})
    r("server_trennen")
    fehler = [x for x in lauf.ergebnisse if not x[3]]
    for x in lauf.ergebnisse:
        print("%s %-45s %s" % ("ok    " if x[3] else "FEHLER", x[1][:45], x[4][:300]))
    print("%d Schritte, %d Fehler; Versatz-Route abgelehnt: %s" % (len(lauf.ergebnisse), len(fehler), abgelehnt))
    sys.exit(1 if fehler else 0)


if __name__ == "__main__":
    main()
