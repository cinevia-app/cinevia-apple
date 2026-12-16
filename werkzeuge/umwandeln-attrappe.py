#!/usr/bin/env python3
"""Attrappe fuer DVDs ohne MPEG-2 vor dem Demo-Server: Fassung umgewandelt, Vorschlag video_umwandeln, Warteschlange.

Der Beispielserver kennt `GET /auftraege` per REST nicht und schlaegt bei DVDs nur eine allgemeine Umwandlung vor. Die
Attrappe bildet nach, was der echte Server (Server-Sitzung 15, docs/server.md Auftraege und Aushandeln) tut, und reicht
alles andere an den Demo-Server weiter (auch Videos mit Range):

- Titel --dvd (Standard tit-2005 "Die letzte Faehre nach Isenwerd") ist eine DVD: Fassung dat-2005 als `iso` mit MPEG-2
  PAL 720x576 (Zeilensprung-Kennzeichen), 4,3 GB. Abgespielt wird darunter weiter die H.264-Datei des Demo-Servers.
- `POST /wiedergabe/aushandeln` fuer den Titel: meldet der Client kein `mpeg2`, ist die DVD abgelehnt (`video_codec`) und
  der Vorschlag ist `umwandlung_anfordern` mit `auftrag.art video_umwandeln` (Meldung `vorschlag_video_umwandeln`), wie
  der Server. Mit MPEG-2 (Mac) bleibt das Original vorn. Ist die Umwandlung fertig, kommt die Fassung dat-9005
  (`rolle umwandlung`, `herkunft umwandler`, `abgeleitet_von dat-2005`, Bezeichnung "umgewandelt", H.264 MKV) dazu und
  wird angeboten.
- `POST /auftraege` (art video_umwandeln, Recht pflegen) legt einen Auftrag an; ein gleicher offener kommt mit 200
  zurueck. Er durchlaeuft je --schritt Sekunden: wartet Platz 2 (ein fremder video_umwandeln laeuft), wartet Platz 1
  (mit --nachtfenster zwei Schritte mit `meldung_code wartet_auf_nachtfenster`), laeuft drei Schritte mit `fortschritt`
  und `restzeit`, dann fertig mit `ergebnis_datei_id dat-9005`. Mit --halten bleibt er auf Platz 2.
- `GET /auftraege` (neueste zuerst, mit platz/restzeit), `GET /auftraege/{id}`, `DELETE /auftraege/{id}` (abgebrochen).
  Dazu ein fremder fertiger `ton_umwandeln` (auf-1) und ein fremder laufender `video_umwandeln` fuer tit-2008 (auf-2).
- Folgen-DVDs (Server-Sitzung 16/17): die Folgen von --dvd-serie Staffel --dvd-staffel (Standard Hafenamt Lindholm,
  Staffel 1) gelten als DVDs ohne Umwandlung. `GET /titel` und `GET /serien/{id}/folgen` tragen bei ihnen und beim
  DVD-Titel `umwandlung` (moeglich, wartet, laeuft, fertig); `GET /titel?umwandlung=...` filtert danach (mit `gesamt`).
  `POST /auftraege/stapel` mit `serie_id` (und `staffel`) oder `titel_ids` legt je Folge-DVD einen Auftrag an
  (`StapelErgebnis`; schon offene kommen mit, Titel ohne DVD unter `abgelehnt` mit `video_umwandeln_nur_dvd`); diese
  Auftraege warten (Platz 3, 4, …), bis `POST /attrappe/fertig`.
- Alle DVDs einreihen (Server-Sitzung 18/19): `POST /auftraege/einreihen` (mit `probe` bzw. `?probe=1` nur zaehlen) nimmt
  den DVD-Titel und die Folgen-DVDs mit `umwandlung moeglich` (Filme zuerst), legt wartende Auftraege an (wie der
  Stapel) und nennt `uebersprungen` (offene Auftraege, dazu fest ein fehlendes Abbild "Hafenamt Lindholm S02" mit 4
  Folgen und eine gleiche Datei), `nachtfenster` aus den Einstellungen und `meldung_code einreihung(_probe)`.
- `GET /auftraege/uebersicht`: Zahlen aus den Auftraegen der Attrappe, Geschwindigkeit 2,8 (2 gemessen), naechster
  Start und Ende; Nachtfenster und Grenzen aus `GET /einstellungen` des Demo-Servers (der haelt sie im Speicher).
- --ohne-pflegen: `GET /ich` ohne `pflegen`, `POST /auftraege`, `einreihen` und `DELETE` 403.
- --ohne-verwalten: `GET /ich` ohne `verwalten`, `GET/PATCH /einstellungen` 403.
- --ohne-tmdb: `/einstellungen` ohne `tmdb_schluessel_gesetzt`, PATCH mit `tmdb_schluessel` 400, wie ein Server vor
  Sitzung 65 (Auftrag Engine 43; der Demo-Server kennt die Einstellung seit Submodul 26959f1).
- --umgewandelt: die Fassung umgewandelt ist schon da.
- Nicht verfuegbare Titel (Server-Sitzungen 20/21, `verfuegbar_grund`): `POST /attrappe/weg` mit
  `{"titel_id": "tit-2001", "grund": "abbild_fehlt"}` (auch `wird_kopiert`, `quelle_nicht_erreichbar`) laesst die Datei
  verschwinden: Titelliste und Folgen mit `verfuegbar: false` und Grund, `GET /titel?verfuegbar=false|true` filtert (mit
  `gesamt`), die Detailseite hat keinen erreichbaren Speicherort, das Aushandeln lehnt jede Fassung mit `quelle_offline`
  ab (Vorschlag `quelle_pruefen`) und der Stream antwortet `404` mit `detail_code datei_fehlt` (zaehlt `stream_404`).
  Mit `"nur_stream": true` fehlt nur die Datei (Liste und Aushandeln wissen es noch nicht, wie zwischen zwei Einlesen).
  `POST /attrappe/da` (`{"titel_id": ...}`, ohne: alle) bringt sie zurueck; Kennung, Fortschritt und Merkliste bleiben,
  weil der Demo-Server sie haelt. `GET /attrappe/stand` zeigt die verschwundenen Titel und die 404 je Datei.
- Fehlgeschlagene Auftraege (Auftrag Engine 11, Punkt 2): `POST /attrappe/fehler` nimmt vier fremde dazu: auf-90 `fehler`
  mit `ergebnis_unstimmig` und Einzelheiten der Selbstpruefung, auf-91 `platz_knapp`, auf-92 `dvd_unlesbar`, auf-93
  `abgebrochen`. `POST /auftraege/{id}/wiederholen` (Recht pflegen; --ohne-pflegen 403) legt nach `fehler` oder
  `abgebrochen` einen neuen wartenden Auftrag an (201, `Location`), ist schon einer offen, kommt der (200); sonst 409
  `auftrag_nicht_wiederholbar`. Der alte bleibt, wie er ist.
- Vorschaubilder (Server-Sitzung 22): `POST /attrappe/ohne-poster` mit `{"titel_id": "tit-2003"}` nimmt dem Titel das
  Poster (Liste und Detail ohne Pfad, `GET /titel/{id}/bilder/poster` 404) und zeigt einen wartenden Auftrag
  `vorschaubild`; `POST /attrappe/vorschaubild` liefert danach das Bild (das Poster des Demo-Servers steht dafuer), nennt
  den Pfad und meldet den Auftrag fertig. `GET /attrappe/stand` zaehlt die Bildanfragen (`vorschau.anfragen`).
- Umwandler ohne ffmpeg (Server-Sitzung 33): --ohne-ffmpeg oder `POST /attrappe/ohne-ffmpeg` (`{"an": false}` schaltet
  ab). Dann nennt `GET /auftraege/uebersicht` den Umwandler "umwandler-pi" mit `arten: []` und `fehlt: ["ffmpeg"]`, und
  `GET /gesundheit` meldet `status: eingeschraenkt` mit dem Grund `umwandler_ohne_werkzeug`. Sonst nennt die Uebersicht
  keinen Umwandler (wie ein Server vor Sitzung 33).
- `POST /attrappe/zuruecksetzen[?halten=1]` (ohne Anmeldung): Auftraege und Umwandlung vergessen (fuer UI-Tests
  nacheinander), mit halten=1 bleiben neue Auftraege auf Platz 2;
  `POST /attrappe/fertig`: offene eigene Auftraege sofort fertig.

Aufruf:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/umwandeln-attrappe.py [--port 8795] [--ziel http://127.0.0.1:8799] [--schritt 3] [--nachtfenster]
    App: -server http://127.0.0.1:8795 -server-token demo

Merkt sich nichts auf der Platte.
"""
import argparse
import copy
import datetime
import http.client
import json
import os
import re
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SPERRE = threading.Lock()
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
DVD_DATEI = "dat-2005"
UMG_DATEI = "dat-9005"
AUFTRAEGE = []      # eigene: {"id", "titel_id", "datei_id", "angelegt", "abgebrochen", "fertig_sofort"}
ZUSTAND = {"umgewandelt": False, "naechste": 3}
# Feste Kennungen der fremden und fehlgeschlagenen Auftraege: neue eigene Auftraege bekommen sie nie (eine lange laufende
# Attrappe kam sonst bei auf-92 an und verdeckte den festen fehlgeschlagenen, Pruefung App-Sitzung Engine 23)
FEST = {"auf-1", "auf-2", "auf-90", "auf-91", "auf-92", "auf-93"}


def neue_kennung():
    """Naechste freie Kennung fuer einen eigenen Auftrag (unter SPERRE rufen)"""
    while "auf-%d" % ZUSTAND["naechste"] in FEST:
        ZUSTAND["naechste"] += 1
    k = "auf-%d" % ZUSTAND["naechste"]
    ZUSTAND["naechste"] += 1
    return k
WEG = {}            # nicht verfuegbare Titel: titel_id -> {"grund", "dateien"} (POST /attrappe/weg, /attrappe/da)
WIEDERHOLT = []     # Kennungen, die POST /auftraege/{id}/wiederholen neu angelegt hat
VORSCHAU = {}       # Poster-Rueckfall: titel_id -> {"stand": "ohne"|"da", "seit", "anfragen"} (POST /attrappe/ohne-poster, /attrappe/vorschaubild)
STREAM_404 = {}     # datei_id -> Zahl der Stream-Anfragen, die 404 datei_fehlt bekamen
DAUER = 5738.0


def iso(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def stand(a, jetzt):
    """Auftrag in der Form des Servers zum Zeitpunkt jetzt"""
    if a.get("folge"):
        o = {"id": a["id"], "art": "video_umwandeln", "titel_id": a["titel_id"], "datei_id": a["datei_id"],
             "ziel": {"container": "mkv", "video": "h264"}, "angelegt_am": iso(a["angelegt"]), "fortschritt": 0}
        if a.get("abgebrochen"):
            o.update(status="abgebrochen", meldung="Abgebrochen", beendet_am=iso(a["abgebrochen"]))
        elif a.get("fertig_sofort"):
            o.update(status="fertig", fortschritt=1, meldung="Fertig", ergebnis_datei_id="dat-u-" + a["titel_id"])
        else:
            o.update(status="wartet", platz=a["platz"], meldung="Wartet auf einen Umwandler")
        return o
    s = ARGS.schritt
    t = jetzt - a["angelegt"]
    o = {"id": a["id"], "art": "video_umwandeln", "titel_id": a["titel_id"], "datei_id": a["datei_id"],
         "ziel": {"container": "mkv", "video": "h264"},
         "parameter": {"crf": 18, "dvd_titel": 1, "dauer": DAUER, "norm": "pal", "seitenverhaeltnis": "16:9", "bild": "zeilensprung"},
         "angelegt_am": iso(a["angelegt"]), "fortschritt": 0}
    nacht = 2 if ARGS.nachtfenster else 0
    laeuft_ab = 2 * s + nacht * s
    fertig_ab = laeuft_ab + 3 * s
    if a.get("abgebrochen"):
        o.update(status="abgebrochen", meldung="Abgebrochen", beendet_am=iso(a["abgebrochen"]))
    elif a.get("fertig_sofort") or (not ARGS.halten and t >= fertig_ab):
        o.update(status="fertig", fortschritt=1, meldung="Fertig", ergebnis_datei_id=UMG_DATEI, bearbeiter="Umwandler-Attrappe",
                 begonnen_am=iso(a["angelegt"] + laeuft_ab), beendet_am=iso(a["angelegt"] + fertig_ab))
        ZUSTAND["umgewandelt"] = True
    elif ARGS.halten or t < s:
        o.update(status="wartet", platz=2, meldung="Wartet auf einen Umwandler")
    elif t < laeuft_ab:
        o.update(status="wartet", platz=1, meldung="Wartet auf einen Umwandler")
        if nacht:
            o.update(meldung="Wartet auf das Nachtfenster (23:00 bis 06:30)", meldung_code="wartet_auf_nachtfenster",
                     meldung_werte={"von": "23:00", "bis": "06:30"})
    else:
        f = (t - laeuft_ab) / (3 * s)
        o.update(status="laeuft", fortschritt=round(f, 4), restzeit=int(round((1 - f) * 2400)), bearbeiter="Umwandler-Attrappe",
                 begonnen_am=iso(a["angelegt"] + laeuft_ab),
                 meldung="Abschnitt %d von 20, progressiv trotz Kennzeichen (idet: 0 Halbbild-, 1499 Vollbilder)" % (1 + int(f * 20)))
    return o


def fremde(jetzt):
    """Fremde Auftraege: einer fertig, einer laeuft (der vor dem eigenen in der Schlange)"""
    start = ZUSTAND.setdefault("start", jetzt)
    f = min(0.99, 0.4 + (jetzt - start) / 600)
    return [
        {"id": "auf-2", "art": "video_umwandeln", "titel_id": "tit-2008", "datei_id": "dat-2008", "status": "laeuft",
         "ziel": {"container": "mkv", "video": "h264"}, "fortschritt": round(f, 4), "restzeit": int((1 - f) * 3000),
         "meldung": "Abschnitt 9 von 18", "angelegt_am": iso(start - 3600), "begonnen_am": iso(start - 1800),
         "bearbeiter": "Umwandler-Pi"},
        {"id": "auf-1", "art": "ton_umwandeln", "titel_id": "tit-2002", "datei_id": "dat-2002", "status": "fertig",
         "ziel": {"container": "mkv", "audio": "eac3"}, "fortschritt": 1, "meldung": "Fertig", "angelegt_am": iso(start - 86400),
         "beendet_am": iso(start - 85000), "ergebnis_datei_id": "dat-2902", "bearbeiter": "Umwandler4"},
    ]


def fehlgeschlagen(jetzt):
    """Fremde fehlgeschlagene bzw. abgebrochene Auftraege (POST /attrappe/fehler), wie der Server sie meldet"""
    if not ZUSTAND.get("fehler"):
        return []
    start = ZUSTAND.setdefault("start", jetzt)
    v = {"container": "mkv", "video": "h264"}
    befunde = ["Ton 1: Luecke von 0,12 s an Fuge 3", "Dauer 5730,2 s statt 5738,0 s", "Bild: doppelter Zeitstempel bei 2440,04 s"]
    return [
        {"id": "auf-90", "art": "video_umwandeln", "titel_id": "tit-2006", "datei_id": "dat-2006", "status": "fehler", "ziel": v,
         "fortschritt": 1, "meldung": "Selbstpruefung des Ergebnisses: 3 Befunde: " + "; ".join(befunde),
         "meldung_code": "ergebnis_unstimmig",
         "meldung_werte": {"anzahl": 3, "befunde": befunde, "einzelheiten": [
             {"art": "luecke", "fuge": 3, "spur": "Ton 1", "zeit": 1234.5, "wert": 0.12, "erwartet": 0, "text": befunde[0]},
             {"art": "dauer", "wert": 5730.2, "erwartet": 5738.0, "text": befunde[1]},
             {"art": "doppelt", "spur": "Bild", "zeit": 2440.04, "text": befunde[2]}]},
         "angelegt_am": iso(start - 7200), "begonnen_am": iso(start - 7000), "beendet_am": iso(start - 4000), "bearbeiter": "Umwandler-Pi"},
        {"id": "auf-91", "art": "video_umwandeln", "titel_id": "tit-2007", "datei_id": "dat-2007", "status": "fehler", "ziel": v,
         "meldung": "Platz knapp in /mnt/filme: 3 GB frei, mindestens 12 GB", "meldung_code": "platz_knapp",
         "meldung_werte": {"ordner": "/mnt/filme", "frei_gb": 3, "mindestens_gb": 12},
         "angelegt_am": iso(start - 9000), "beendet_am": iso(start - 8900)},
        {"id": "auf-92", "art": "video_umwandeln", "titel_id": "tit-2003", "datei_id": "dat-2003", "status": "fehler", "ziel": v,
         "meldung": "DVD nicht lesbar: VIDEO_TS.IFO beschaedigt", "meldung_code": "dvd_unlesbar",
         "meldung_werte": {"grund": "VIDEO_TS.IFO beschaedigt"}, "angelegt_am": iso(start - 10000), "beendet_am": iso(start - 9990)},
        {"id": "auf-93", "art": "ton_umwandeln", "titel_id": "tit-2004", "datei_id": "dat-2004", "status": "abgebrochen",
         "ziel": {"container": "mkv", "audio": "eac3"}, "meldung": "Abgebrochen", "angelegt_am": iso(start - 12000),
         "beendet_am": iso(start - 11000)},
    ]


def liste(jetzt):
    with SPERRE:
        eigene = [stand(a, jetzt) for a in AUFTRAEGE]
    return sorted(eigene, key=lambda a: a["angelegt_am"], reverse=True) + vorschau_auftraege() + fremde(jetzt) + fehlgeschlagen(jetzt)


def vorschau_auftraege():
    """Je Titel aus VORSCHAU ein Auftrag vorschaubild: wartet, solange es kein Bild gibt, danach fertig"""
    l = []
    for i, (tid, v) in enumerate(sorted(VORSCHAU.items())):
        o = {"id": "auf-%d" % (95 + i), "art": "vorschaubild", "titel_id": tid, "angelegt_am": iso(v["angelegt"]),
             "parameter": {"sekunde": "574", "breite": "600"}}
        if v["stand"] == "da":
            o.update(status="fertig", fortschritt=1, meldung="Vorschaubild 600x338", bearbeiter="Umwandler-Attrappe",
                     begonnen_am=iso(v["seit"] - 4), beendet_am=iso(v["seit"]))
        else:
            o.update(status="wartet", fortschritt=0, platz=1, meldung="Wartet auf einen Umwandler")
        l.append(o)
    return l


def dvd_fassung(f):
    """Fassung des Demo-Servers als DVD-Abbild mit MPEG-2"""
    d = copy.deepcopy(f)
    d.update(art="iso", bezeichnung="DVD", groesse=4613734400)
    t = d["technik"]
    t.update(container="iso", dauer=DAUER, bitrate=6400000, kapitel_anzahl=10)
    t["video"] = {"codec": "mpeg2", "breite": 720, "hoehe": 576, "bildrate": 25, "zeilensprung": True, "hdr": ["sdr"]}
    t["playlist"] = {"nummer": 1, "name": "titel-1"}
    t["untertitel"] = [{"spur": 3, "format": "vobsub", "sprache": "ger"}, {"spur": 4, "format": "vobsub", "sprache": "eng"}]
    for o in d.get("speicherorte", []):
        o["pfad"] = "DVD/Die letzte Faehre nach Isenwerd.iso"
        o["groesse"] = 4613734400
    return d


def umg_fassung(f):
    d = copy.deepcopy(f)
    d.update(id=UMG_DATEI, art="mkv", rolle="umwandlung", herkunft="umwandler", abgeleitet_von=DVD_DATEI, bezeichnung="umgewandelt")
    d["technik"]["dauer"] = DAUER - 1
    for o in d.get("speicherorte", []):
        o["id"] = "so-9005"
        o["pfad"] = "DVD/.umwandlungen/Die letzte Faehre nach Isenwerd.titel-1.h264.mkv"
    return d


class Weiter(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def ziel(self, methode, pfad, koerper=None, kopf=None):
        u = urllib.parse.urlsplit(ARGS.ziel)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in (kopf if kopf is not None else self.headers).items() if k.lower() not in HOP}
        if koerper is not None:
            h = {k: v for k, v in h.items() if k.lower() != "content-length"}
            h["Content-Length"] = str(len(koerper))
        c.request(methode, pfad, body=koerper, headers=h)
        return c, c.getresponse()

    def antwort(self, status, daten=b"", typ="application/json"):
        self.send_response(status)
        if daten or status != 204:
            self.send_header("Content-Type", typ)
        self.send_header("Content-Length", str(len(daten)))
        self.end_headers()
        if daten and self.command != "HEAD":
            self.wfile.write(daten)

    def json(self, status, o):
        self.antwort(status, json.dumps(o, ensure_ascii=False).encode())

    def problem(self, status, code, detail, detail_code=None, werte=None):
        o = {"type": "about:blank", "title": code, "status": status, "code": code, "detail": detail}
        if detail_code:
            o.update(detail_code=detail_code, detail_werte=werte or {})
        self.antwort(status, json.dumps(o, ensure_ascii=False).encode(), "application/problem+json")

    def koerper(self):
        laenge = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(laenge) if laenge else b""

    def durchreichen(self, pfad=None, koerper=None):
        if koerper is None:
            koerper = self.koerper() or None
        c, r = self.ziel(self.command, pfad or self.path, koerper)
        self.send_response(r.status)
        for k, v in r.getheaders():
            if k.lower() not in HOP:
                self.send_header(k, v)
        lang = r.getheader("Content-Length")
        if lang is None:
            self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        try:
            while True:
                stueck = r.read(256 * 1024)
                if not stueck:
                    break
                if lang is None:
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(stueck), stueck))
                else:
                    self.wfile.write(stueck)
            if lang is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            c.close()

    def datei_senden(self, pfad):
        """Lokale Datei mit Range (eine Spanne), wie der Server sie streamt"""
        groesse = os.path.getsize(pfad)
        von, bis = 0, groesse - 1
        m = re.fullmatch(r"bytes=(\d*)-(\d*)", self.headers.get("Range", "") or "")
        if m and (m.group(1) or m.group(2)):
            if m.group(1):
                von = int(m.group(1))
                bis = min(int(m.group(2)), groesse - 1) if m.group(2) else groesse - 1
            else:
                von = max(0, groesse - int(m.group(2)))
            self.send_response(206)
            self.send_header("Content-Range", "bytes %d-%d/%d" % (von, bis, groesse))
        else:
            self.send_response(200)
        self.send_header("Content-Type", "video/x-matroska")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(bis - von + 1))
        self.end_headers()
        if self.command == "HEAD":
            return
        try:
            with open(pfad, "rb") as f:
                f.seek(von)
                rest = bis - von + 1
                while rest > 0:
                    stueck = f.read(min(rest, 256 * 1024))
                    if not stueck:
                        break
                    self.wfile.write(stueck)
                    rest -= len(stueck)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def hole(self, methode, pfad, koerper=None):
        kopf = {"Authorization": self.headers.get("Authorization", ""), "Accept": "application/json"}
        if koerper is not None:
            kopf["Content-Type"] = "application/json"
        c, r = self.ziel(methode, pfad, koerper, kopf=kopf)
        d = r.read()
        c.close()
        return r.status, d, r.getheader("Content-Type") or "application/json"

    def titel(self, pfad):
        st, d, typ = self.hole("GET", pfad)
        if st != 200:
            return self.antwort(st, d, typ)
        t = json.loads(d)
        self.fassungen_umbauen(t)
        self.json(200, t)

    def fassungen_umbauen(self, t):
        liste(time.time())  # Stand nachziehen (fertig -> umgewandelt)
        neu = []
        for f in t.get("fassungen", []):
            if f.get("id") == DVD_DATEI:
                neu.append(dvd_fassung(f))
                if ZUSTAND["umgewandelt"]:
                    neu.append(umg_fassung(f))
            else:
                neu.append(f)
        t["fassungen"] = neu

    def aushandeln(self, roh):
        anfrage = json.loads(roh or b"{}")
        w = WEG.get(anfrage.get("titel_id"))
        if w and not w.get("nur_stream"):
            # Wie der Server (Aushandeln.swift): jede Fassung quelle_offline, Vorschlag quelle_pruefen
            return self.json(200, {"titel_id": anfrage["titel_id"], "angebote": [],
                                   "abgelehnt": [{"datei_id": d, "gruende": [{"code": "quelle_offline", "text": "Kein Speicherort erreichbar",
                                                                                "text_code": "kein_speicherort"}]} for d in w["dateien"]],
                                   "vorschlag": {"aktion": "quelle_pruefen", "text": "Quelle pruefen", "text_code": "vorschlag_quelle_pruefen"}})
        if anfrage.get("titel_id") != ARGS.dvd:
            return self.durchreichen(koerper=roh)
        st, d, typ = self.hole("POST", self.path, roh)
        if st != 200:
            return self.antwort(st, d, typ)
        a = json.loads(d)
        liste(time.time())
        video = (anfrage.get("faehigkeiten") or {}).get("video") or []
        orig = next((x for x in a.get("angebote", []) if x.get("datei_id") == DVD_DATEI), None)
        angebote = []
        if orig and ZUSTAND["umgewandelt"]:
            u = copy.deepcopy(orig)
            u.update(art="umwandlung", datei_id=UMG_DATEI, url=u["url"].replace(DVD_DATEI, UMG_DATEI), container="mkv", video_codec="h264")
            u.pop("playlist", None)
        else:
            u = None
        abgelehnt = [x for x in a.get("abgelehnt", []) if x.get("datei_id") != DVD_DATEI]
        if "mpeg2" in video and orig:
            o = copy.deepcopy(orig)
            o.update(container="iso", video_codec="mpeg2")
            angebote = [o] + ([u] if u else [])
        else:
            abgelehnt.append({"datei_id": DVD_DATEI, "gruende": [{"code": "video_codec", "text": "Video-Codec MPEG-2 nicht unterstuetzt",
                                                                   "text_code": "video_codec", "text_werte": {"codec": "mpeg2"}}]})
            angebote = [u] if u else []
        for i, x in enumerate(angebote):
            x["rang"] = i + 1
        a.update(angebote=angebote, abgelehnt=abgelehnt, vorschlag=None)
        if not angebote and "h264" in video:
            a["vorschlag"] = {"aktion": "umwandlung_anfordern",
                              "text": "Video von %s nach h264 umwandeln lassen (das Geraet kann MPEG-2 nicht)" % DVD_DATEI,
                              "text_code": "vorschlag_video_umwandeln", "text_werte": {"datei_id": DVD_DATEI, "codec": "h264"},
                              "auftrag": {"art": "video_umwandeln", "datei_id": DVD_DATEI, "ziel": {"container": "mkv", "video": "h264"}}}
        print("ATTRAPPE aushandeln %s video=%s -> %s%s" % (ARGS.dvd, ",".join(video), [x["datei_id"] for x in angebote],
                                                          " vorschlag video_umwandeln" if a.get("vorschlag") else ""), flush=True)
        self.json(200, a)

    def auftrag_anlegen(self, roh):
        if ARGS.ohne_pflegen:
            return self.problem(403, "kein_zugriff", "Dem Token fehlt das Recht pflegen.", "recht_fehlt", {"recht": "pflegen"})
        e = json.loads(roh or b"{}")
        if e.get("art") != "video_umwandeln":
            return self.problem(400, "ungueltige_anfrage", "Die Attrappe kennt nur video_umwandeln.")
        if "nur_sekunden" in (e.get("parameter") or {}):
            print("ATTRAPPE FEHLER: Auftrag mit nur_sekunden", flush=True)
        datei = e.get("datei_id") or (DVD_DATEI if e.get("titel_id") == ARGS.dvd else None)
        if datei != DVD_DATEI:
            return self.problem(400, "ungueltige_anfrage", "video_umwandeln gibt es nur fuer DVD-Titel in einem Abbild",
                                "video_umwandeln_nur_dvd", {})
        jetzt = time.time()
        with SPERRE:
            offen = [a for a in AUFTRAEGE if not a.get("folge") and stand(a, jetzt)["status"] in ("wartet", "laeuft")]
            if offen:
                return self.json(200, stand(offen[0], jetzt))
            if ZUSTAND["umgewandelt"]:
                return self.problem(400, "ungueltige_anfrage", "Das Video ist schon h264", "video_schon", {"codec": "h264"})
            a = {"id": neue_kennung(), "titel_id": ARGS.dvd, "datei_id": DVD_DATEI, "angelegt": jetzt}
            AUFTRAEGE.append(a)
            o = stand(a, jetzt)
        print("ATTRAPPE auftrag angelegt %s" % a["id"], flush=True)
        self.json(201, o)

    def wiederholen(self, aid):
        if ARGS.ohne_pflegen:
            return self.problem(403, "kein_zugriff", "Dem Token fehlt das Recht pflegen.", "recht_fehlt", {"recht": "pflegen"})
        jetzt = time.time()
        alt = next((x for x in liste(jetzt) if x["id"] == aid), None)
        if alt is None:
            return self.problem(404, "nicht_gefunden", "Auftrag %s gibt es nicht." % aid)
        if alt["status"] not in ("fehler", "abgebrochen"):
            return self.problem(409, "auftrag_nicht_wiederholbar", "%s ist %s; wiederholen geht nur nach fehler oder abgebrochen." % (aid, alt["status"]),
                                "auftrag_nicht_wiederholbar", {"auftrag_id": aid, "status": alt["status"]})
        with SPERRE:
            offen = [a for a in AUFTRAEGE if a["titel_id"] == alt.get("titel_id") and stand(a, jetzt)["status"] in ("wartet", "laeuft")]
            if offen:
                return self.json(200, stand(offen[0], jetzt))
            a = {"id": neue_kennung(), "titel_id": alt.get("titel_id"), "datei_id": alt.get("datei_id"), "angelegt": jetzt,
                 "folge": alt.get("titel_id") != ARGS.dvd, "platz": 2, "wiederholt_von": aid}
            AUFTRAEGE.append(a)
            o = stand(a, jetzt)
        WIEDERHOLT.append(aid)
        print("ATTRAPPE auftrag wiederholt %s -> %s" % (aid, a["id"]), flush=True)
        self.send_response(201)
        d = json.dumps(o, ensure_ascii=False).encode()
        self.send_header("Content-Type", "application/json")
        self.send_header("Location", "/api/v1/auftraege/" + a["id"])
        self.send_header("Content-Length", str(len(d)))
        self.end_headers()
        self.wfile.write(d)

    def folgen_dvds(self):
        """Folgen der DVD-Staffel (vom Demo-Server, einmal geholt): Liste von TitelKurz"""
        if "folgen" not in ZUSTAND:
            st, d, _ = self.hole("GET", "/api/v1/serien/%s/folgen?limit=500" % urllib.parse.quote(ARGS.dvd_serie))
            alle = json.loads(d)["eintraege"] if st == 200 else []
            ZUSTAND["folgen"] = [f for f in alle if (f.get("serie") or {}).get("staffel") == ARGS.dvd_staffel]
        return ZUSTAND["folgen"]

    def umwandlung(self, tid, jetzt):
        """Stand der Umwandlung eines Titels wie im Server (moeglich, wartet, laeuft, fertig) oder None (keine DVD)"""
        if tid == ARGS.dvd:
            if ZUSTAND["umgewandelt"]:
                return "fertig"
            with SPERRE:
                st = [stand(a, jetzt)["status"] for a in AUFTRAEGE if not a.get("folge")]
            return "laeuft" if "laeuft" in st else "wartet" if "wartet" in st else "fertig" if ZUSTAND["umgewandelt"] else "moeglich"
        if tid in {f["id"] for f in self.folgen_dvds()}:
            with SPERRE:
                st = [stand(a, jetzt)["status"] for a in AUFTRAEGE if a.get("folge") and a["titel_id"] == tid]
            return "fertig" if "fertig" in st else "wartet" if "wartet" in st else "moeglich"
        return None

    def kennzeichnen(self, eintraege):
        jetzt = time.time()
        for e in eintraege:
            u = self.umwandlung(e.get("id"), jetzt)
            if u:
                e["umwandlung"] = u
            v = VORSCHAU.get(e.get("id"))
            if v:
                e["poster"] = "/api/v1/titel/%s/bilder/poster" % e["id"] if v["stand"] == "da" else None
            w = WEG.get(e.get("id"))
            if w and not w.get("nur_stream"):
                e["verfuegbar"] = False
                e["verfuegbar_grund"] = w["grund"]
        return eintraege

    def alle_titel(self):
        """Alle Titel des Demo-Servers (Kurzform), seitenweise"""
        nach, alle = None, []
        for _ in range(20):
            st, d, _ = self.hole("GET", "/api/v1/titel?limit=500" + ("&nach=" + urllib.parse.quote(nach) if nach else ""))
            if st != 200:
                break
            o = json.loads(d)
            alle += o["eintraege"]
            if not o.get("weiter") or not o["eintraege"]:
                break
            nach = o["weiter"]
        return alle

    def weg(self, roh, da):
        e = json.loads(roh or b"{}")
        tid = e.get("titel_id")
        if da:
            with SPERRE:
                for t in ([tid] if tid else list(WEG)):
                    WEG.pop(t, None)
            print("ATTRAPPE wieder da: %s" % (tid or "alle"), flush=True)
            return self.json(200, {"weg": sorted(WEG)})
        grund = e.get("grund", "abbild_fehlt")
        if not tid or grund not in ("abbild_fehlt", "wird_kopiert", "quelle_nicht_erreichbar"):
            return self.problem(400, "ungueltige_anfrage", "titel_id und grund (abbild_fehlt, wird_kopiert, quelle_nicht_erreichbar)")
        c, r = self.ziel("GET", "/api/v1/titel/" + urllib.parse.quote(tid), None,
                         kopf={"Authorization": "Bearer " + ARGS.token, "Accept": "application/json"})
        d = r.read()
        c.close()
        if r.status != 200:
            return self.antwort(r.status, d)
        dateien = [f["id"] for f in json.loads(d).get("fassungen", [])]
        with SPERRE:
            WEG[tid] = {"grund": grund, "dateien": dateien, "nur_stream": bool(e.get("nur_stream"))}
        print("ATTRAPPE weg: %s (%s, %s)" % (tid, grund, ", ".join(dateien)), flush=True)
        return self.json(200, {"weg": sorted(WEG), "dateien": dateien})

    def weg_datei(self, pfad):
        m = re.search(r"/api/v1/dateien/([^/]+)/stream", pfad)
        if not m:
            return None
        d = urllib.parse.unquote(m.group(1))
        return d if any(d in w["dateien"] for w in WEG.values()) else None

    def titelliste(self):
        """GET /titel: mit umwandlung= gefiltert aus DVD-Titel und Folgen-DVDs, sonst durchgereicht und gekennzeichnet"""
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        if "verfuegbar" in q and "umwandlung" not in q:
            # Der Demo-Server hat alles verfuegbar; die Attrappe filtert selbst
            soll = q["verfuegbar"][0] == "true"
            alle = self.kennzeichnen(self.alle_titel())
            treffer = [e for e in alle if e.get("verfuegbar", True) == soll]
            limit = int(q.get("limit", ["50"])[0])
            print("ATTRAPPE titel verfuegbar=%s: %d" % (q["verfuegbar"][0], len(treffer)), flush=True)
            return self.json(200, {"eintraege": treffer[:limit], "weiter": None, "gesamt": len(treffer)})
        if "umwandlung" not in q:
            st, d, typ = self.hole("GET", self.path)
            if st != 200:
                return self.antwort(st, d, typ)
            o = json.loads(d)
            self.kennzeichnen(o.get("eintraege", []))
            return self.json(200, o)
        gewollt = set(",".join(q["umwandlung"]).split(","))
        if "dvd_kurz" not in ZUSTAND:
            # Kurzform des DVD-Titels aus der Liste des Demo-Servers (die Detailseite hat eine andere Form)
            nach, kurz = None, None
            for _ in range(20):
                st, d, _ = self.hole("GET", "/api/v1/titel?limit=500" + ("&nach=" + urllib.parse.quote(nach) if nach else ""))
                if st != 200:
                    break
                o = json.loads(d)
                kurz = next((e for e in o["eintraege"] if e["id"] == ARGS.dvd), None)
                if kurz or not o.get("weiter") or not o["eintraege"]:
                    break
                nach = o["weiter"]
            ZUSTAND["dvd_kurz"] = kurz
        kandidaten = [copy.deepcopy(ZUSTAND["dvd_kurz"])] if ZUSTAND["dvd_kurz"] else []
        kandidaten += copy.deepcopy(self.folgen_dvds())
        treffer = [e for e in self.kennzeichnen(kandidaten) if e.get("umwandlung") in gewollt]
        limit = int(q.get("limit", ["50"])[0])
        print("ATTRAPPE titel umwandlung=%s: %d" % (",".join(sorted(gewollt)), len(treffer)), flush=True)
        return self.json(200, {"eintraege": treffer[:limit], "weiter": None, "gesamt": len(treffer)})

    def stapel(self, roh):
        if ARGS.ohne_pflegen:
            return self.problem(403, "kein_zugriff", "Dem Token fehlt das Recht pflegen.")
        try:
            e = json.loads(roh or b"{}")
        except ValueError:
            return self.problem(400, "ungueltige_anfrage", "Koerper ist kein JSON.")
        if e.get("art") != "video_umwandeln":
            return self.problem(400, "ungueltige_anfrage", "Die Attrappe kennt nur video_umwandeln.")
        ids, serie, staffel = e.get("titel_ids"), e.get("serie_id"), e.get("staffel")
        if staffel is not None and not serie:
            return self.problem(400, "ungueltige_anfrage", "staffel ohne serie_id", "staffel_ohne_serie", {})
        if bool(ids) == bool(serie):
            return self.problem(400, "ungueltige_anfrage", "genau eines von titel_ids und serie_id", "stapel_titel_oder_serie", {})
        if serie:
            st, d, _ = self.hole("GET", "/api/v1/serien/%s/folgen?limit=500" % urllib.parse.quote(serie))
            if st == 404:
                return self.problem(404, "nicht_gefunden", "Serie %s gibt es nicht" % serie, "serie_unbekannt", {"serie_id": serie})
            folgen = json.loads(d)["eintraege"] if st == 200 else []
            ids = [f["id"] for f in folgen if staffel is None or (f.get("serie") or {}).get("staffel") == staffel]
        dvds = {f["id"] for f in self.folgen_dvds()}
        jetzt = time.time()
        eintraege, abgelehnt, neu = [], [], 0
        with SPERRE:
            for tid in ids:
                if tid not in dvds:
                    abgelehnt.append({"titel_id": tid, "grund": "video_umwandeln gibt es nur fuer DVD-Titel in einem Abbild",
                                      "grund_code": "video_umwandeln_nur_dvd", "grund_werte": {}})
                    continue
                offen = next((a for a in AUFTRAEGE if a.get("folge") and a["titel_id"] == tid
                              and stand(a, jetzt)["status"] in ("wartet", "laeuft", "fertig")), None)
                if offen and stand(offen, jetzt)["status"] == "fertig":
                    abgelehnt.append({"titel_id": tid, "grund": "Es gibt schon eine Fassung umgewandelt",
                                      "grund_code": "schon_umgewandelt", "grund_werte": {}})
                    continue
                if offen is None:
                    platz = 3 + sum(1 for a in AUFTRAEGE if a.get("folge") and stand(a, jetzt)["status"] == "wartet")
                    offen = {"id": neue_kennung(), "titel_id": tid, "datei_id": "dat-dvd-" + tid,
                             "angelegt": jetzt, "folge": True, "platz": platz}
                    AUFTRAEGE.append(offen)
                    neu += 1
                eintraege.append(stand(offen, jetzt))
        print("ATTRAPPE stapel %s: neu %d, %d eintraege, %d abgelehnt" % (serie or "titel_ids", neu, len(eintraege), len(abgelehnt)),
              flush=True)
        self.json(201 if neu else 200, {"eintraege": eintraege, "neu": neu, "abgelehnt": abgelehnt})

    def einstellungen_ohne_tmdb(self):
        """--ohne-tmdb: wie ein Server vor Sitzung 65: `tmdb_schluessel_gesetzt` fehlt in der Antwort, PATCH mit
        `tmdb_schluessel` ist 400 (unbekanntes Feld). Der Rest geht an den Demo-Server."""
        koerper = self.koerper() if self.command == "PATCH" else None
        if koerper and "tmdb_schluessel" in json.loads(koerper or b"{}"):
            return self.problem(400, "ungueltige_anfrage", "Unbekanntes Feld tmdb_schluessel.")
        st, d, typ = self.hole(self.command, "/api/v1/einstellungen", koerper or None)
        if st != 200:
            return self.antwort(st, d, typ)
        e = json.loads(d)
        e.pop("tmdb_schluessel_gesetzt", None)
        (e.get("herkunft") or {}).pop("tmdb_schluessel", None)
        return self.json(200, e)

    def einstellungen(self):
        st, d, _ = self.hole("GET", "/api/v1/einstellungen")
        return json.loads(d) if st == 200 else {}

    def einreihen(self, roh):
        if ARGS.ohne_pflegen:
            return self.problem(403, "kein_zugriff", "Dem Token fehlt das Recht pflegen.")
        try:
            e = json.loads(roh or b"{}")
        except ValueError:
            return self.problem(400, "ungueltige_anfrage", "Koerper ist kein JSON.")
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        probe = bool(e.get("probe")) or q.get("probe", ["0"])[0] in ("1", "true")
        grenze = int(e.get("grenze") or 100)
        if not 1 <= grenze <= 500:
            return self.problem(400, "ungueltige_anfrage", "grenze 1 bis 500")
        jetzt = time.time()
        kandidaten = []
        if self.umwandlung(ARGS.dvd, jetzt) == "moeglich":
            kandidaten.append({"titel_id": ARGS.dvd, "titel": (ZUSTAND.get("dvd_kurz") or {}).get("titel", "DVD"), "dauer": DAUER})
        uebersprungen = []
        for f in self.folgen_dvds():
            u = self.umwandlung(f["id"], jetzt)
            s_ = f.get("serie") or {}
            if u == "moeglich":
                kandidaten.append({"titel_id": f["id"], "titel": f["titel"], "serie_id": ARGS.dvd_serie, "staffel": s_.get("staffel"),
                                   "folge": s_.get("folge"), "dauer": 2700.0})
            elif u in ("wartet", "laeuft"):
                with SPERRE:
                    a = next((x for x in AUFTRAEGE if x.get("folge") and x["titel_id"] == f["id"]), None)
                aid = a["id"] if a else "-"
                uebersprungen.append({"titel_id": f["id"], "grund": "Auftrag %s ist offen (%s)" % (aid, u),
                                      "grund_code": "uebersprungen_auftrag_offen", "grund_werte": {"auftrag_id": aid, "status": u}})
        uebersprungen += [
            {"quelle_id": "qu-demo", "pfad": "Hafenamt Lindholm S02E01-E04.iso", "folgen": 4,
             "grund": "Abbild fehlt, nur die Sidecar ist da (verschoben oder geloescht)", "grund_code": "uebersprungen_abbild_fehlt",
             "grund_werte": {}},
            {"quelle_id": "qu-archiv", "pfad": "archiv/Die letzte Faehre.iso", "grund": "Gleiche Datei wie Die letzte Faehre.iso (%s), dort gezaehlt" % ARGS.dvd,
             "grund_code": "uebersprungen_gleiche_datei", "grund_werte": {"pfad": "Die letzte Faehre.iso", "titel_id": ARGS.dvd}},
        ]
        moeglich = len(kandidaten)
        dran = kandidaten[:grenze]
        neu = 0
        if not probe:
            with SPERRE:
                platz = 3 + sum(1 for a in AUFTRAEGE if stand(a, jetzt)["status"] == "wartet")
                for k in dran:
                    a = {"id": neue_kennung(), "titel_id": k["titel_id"], "datei_id": "dat-dvd-" + k["titel_id"],
                         "angelegt": jetzt, "folge": True, "platz": platz}
                    if k["titel_id"] == ARGS.dvd:
                        # wie POST /auftraege: durchlaeuft die Warteschlange (mit halten bleibt er auf Platz 2)
                        a = {"id": a["id"], "titel_id": ARGS.dvd, "datei_id": DVD_DATEI, "angelegt": jetzt}
                    AUFTRAEGE.append(a)
                    k["auftrag_id"], k["platz"] = a["id"], platz
                    platz += 1
                    neu += 1
        else:
            neu = len(dran)
        filme = sum(1 for k in dran if "serie_id" not in k)
        folgen = len(dran) - filme
        dauer = sum(k["dauer"] for k in dran)
        stunden = int(round(dauer / 3600))
        uebrig = moeglich - len(dran) if probe else moeglich - neu
        werte = {"neu": neu, "filme": filme, "folgen": folgen, "stunden": stunden, "uebrig": uebrig}
        if probe:
            meldung = "%d Auftraege video_umwandeln wuerden angelegt (%d Filme, %d Folgen, %d h Film), %d DVD-Titel blieben" % (
                neu, filme, folgen, stunden, uebrig)
        else:
            meldung = "%d Auftraege video_umwandeln angelegt (%d Filme, %d Folgen, %d h Film), %d DVD-Titel bleiben" % (
                neu, filme, folgen, stunden, uebrig)
        o = {"probe": probe, "moeglich": moeglich, "neu": neu, "uebrig": uebrig, "filme": filme, "folgen": folgen, "dauer": dauer,
             "titel": dran, "abgelehnt": [], "uebersprungen": uebersprungen, "meldung": meldung,
             "meldung_code": "einreihung_probe" if probe else "einreihung", "meldung_werte": werte}
        fenster = self.einstellungen().get("umwandlung_nachtfenster")
        if fenster:
            o["nachtfenster"], o["nachtfenster_offen"] = fenster, False
        print("ATTRAPPE einreihen probe=%s: moeglich %d, neu %d" % (probe, moeglich, neu), flush=True)
        self.json(201 if neu and not probe else 200, o)

    def uebersicht(self):
        jetzt = time.time()
        l = liste(jetzt)
        anzahl, video = {}, {}
        for a in l:
            anzahl[a["status"]] = anzahl.get(a["status"], 0) + 1
            if a["art"] == "video_umwandeln":
                video[a["status"]] = video.get(a["status"], 0) + 1
        offen = [a for a in l if a["art"] == "video_umwandeln" and a["status"] in ("wartet", "laeuft")]
        film = sum(DAUER if a["titel_id"] in (ARGS.dvd, "tit-2008") else 2700.0 for a in offen)
        e = self.einstellungen()
        o = {"anzahl": anzahl, "video": video, "heute_begonnen": 1, "film_sekunden": film, "gemessen": 2, "geschwindigkeit": 2.8,
             "restzeit": round(film / 2.8), "belegt": 3123468628, "belegt_video": 3123468628, "platz_geschaetzt": int(film * 950000),
             "frei": [{"quelle_id": "qu-demo", "frei": 1200000000000}]}
        if e.get("umwandlung_nachtfenster"):
            o["nachtfenster"], o["nachtfenster_offen"] = e["umwandlung_nachtfenster"], False
        je_tag = e.get("umwandlung_je_tag")
        if je_tag:
            o["je_tag"] = je_tag
        if e.get("umwandlung_gleichzeitig"):
            o["gleichzeitig"] = e["umwandlung_gleichzeitig"]
        if video.get("wartet"):
            o["naechster_start"] = iso(jetzt + 3600)
            o["fertig_etwa"] = iso(jetzt + 3600 + film / 2.8)
            if e.get("umwandlung_nachtfenster"):
                o["wartet_auf"] = "nachtfenster"
        # Server-Sitzung 22: Beginn der am laengsten laufenden, Ende der naechsten (kleinste restzeit)
        laufend = [a for a in offen if a["status"] == "laeuft"]
        seit = [a["begonnen_am"] for a in laufend if a.get("begonnen_am")]
        rest = [a["restzeit"] for a in laufend if a.get("restzeit") is not None]
        if seit:
            o["laeuft_seit"] = min(seit)
        if rest:
            o["naechster_fertig"] = iso(jetzt + min(rest))
        w, la, fe = video.get("wartet", 0), video.get("laeuft", 0), video.get("fertig", 0)
        st = int(round(film / 3600))
        o.update(meldung="%d warten (%d h Film), %d laufen, %d fertig; bei 2.8-facher Echtzeit %d h Rechenzeit" % (w, st, la, fe, round(film / 2.8 / 3600)),
                 meldung_code="auftraege_uebersicht_zeit",
                 meldung_werte={"wartet": w, "laeuft": la, "fertig": fe, "stunden": st, "geschwindigkeit": 2.8,
                                "rechenstunden": int(round(film / 2.8 / 3600))})
        if ZUSTAND.get("ohne_ffmpeg"):
            o["umwandler"] = [{"name": "umwandler-pi", "umwandler": {"name": "filmhort-umwandler", "version": "0.3.0"},
                               "zuletzt": iso(jetzt - 40), "arten": [], "fehlt": ["ffmpeg"]}]
        self.json(200, o)

    def bearbeite(self):
        pfad = urllib.parse.urlsplit(self.path).path
        if pfad == "/attrappe/zuruecksetzen" and self.command == "POST":
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
            with SPERRE:
                AUFTRAEGE.clear()
                WEG.clear()
                WIEDERHOLT.clear()
                VORSCHAU.clear()
                ZUSTAND["fehler"] = False
                STREAM_404.clear()
                ZUSTAND["umgewandelt"] = ARGS.umgewandelt
                ZUSTAND["ohne_ffmpeg"] = ARGS.ohne_ffmpeg
                ARGS.halten = q.get("halten", ["0"])[0] == "1" or ARGS.halten_start
            print("ATTRAPPE zurueckgesetzt", flush=True)
            return self.json(200, {"zurueckgesetzt": True})
        if pfad in ("/attrappe/weg", "/attrappe/da") and self.command == "POST":
            return self.weg(self.koerper(), pfad.endswith("/da"))
        if pfad == "/attrappe/stand" and self.command == "GET":
            return self.json(200, {"weg": WEG, "stream_404": STREAM_404, "wiederholt": WIEDERHOLT, "vorschau": VORSCHAU})
        if pfad in ("/attrappe/ohne-poster", "/attrappe/vorschaubild") and self.command == "POST":
            tid = json.loads(self.koerper() or b"{}").get("titel_id", "tit-2003")
            with SPERRE:
                v = VORSCHAU.setdefault(tid, {"angelegt": time.time(), "anfragen": 0})
                v["stand"] = "da" if pfad.endswith("vorschaubild") else "ohne"
                v["seit"] = time.time()
            print("ATTRAPPE %s %s" % (tid, v["stand"]), flush=True)
            return self.json(200, {"titel_id": tid, "stand": v["stand"]})
        m = re.fullmatch(r"/api/v1/titel/([^/]+)/bilder/poster", pfad)
        if m and os.environ.get("ATTRAPPE_BILDER"):
            print("ATTRAPPE bild %s %s" % (self.path, "vorschau" if m.group(1) in VORSCHAU else "durch"), flush=True)
        if m and m.group(1) in VORSCHAU and self.command == "GET":
            v = VORSCHAU[m.group(1)]
            v["anfragen"] += 1
            if v["stand"] != "da":
                return self.problem(404, "nicht_gefunden", "Kein Poster fuer %s." % m.group(1))
            # Das Bild selbst: das Poster des Demo-Servers steht fuer das Vorschaubild
            st, d, typ = self.hole("GET", self.path)
            return self.antwort(st, d, typ)
        m = re.fullmatch(r"/api/v1/titel/([^/]+)", pfad)
        if m and m.group(1) in VORSCHAU and m.group(1) not in WEG and m.group(1) != ARGS.dvd and self.command == "GET":
            st, dd, typ = self.hole("GET", self.path)
            if st != 200:
                return self.antwort(st, dd, typ)
            t = json.loads(dd)
            t.setdefault("bilder", {})["poster"] = ("/api/v1/titel/%s/bilder/poster" % m.group(1)) if VORSCHAU[m.group(1)]["stand"] == "da" else None
            return self.json(200, t)
        d = self.weg_datei(pfad)
        if d:
            STREAM_404[d] = STREAM_404.get(d, 0) + 1
            print("ATTRAPPE stream 404 %s (%d.)" % (d, STREAM_404[d]), flush=True)
            return self.problem(404, "nicht_gefunden", "Datei %s fehlt (verschoben oder geloescht); ihre Sidecar ist noch da." % d,
                                "datei_fehlt", {"datei_id": d})
        m = re.fullmatch(r"/api/v1/titel/([^/]+)", pfad)
        if m and m.group(1) in WEG and not WEG[m.group(1)].get("nur_stream") and self.command == "GET":
            st, dd, typ = self.hole("GET", self.path)
            if st != 200:
                return self.antwort(st, dd, typ)
            t = json.loads(dd)
            if WEG[m.group(1)]["grund"] != "wird_kopiert":
                for f in t.get("fassungen", []):
                    for o in f.get("speicherorte", []):
                        o["erreichbar"] = False
            return self.json(200, t)
        if pfad == "/attrappe/fehler" and self.command == "POST":
            ZUSTAND["fehler"] = True
            return self.json(200, {"fehler": [a["id"] for a in fehlgeschlagen(time.time())]})
        m = re.fullmatch(r"/api/v1/auftraege/([^/]+)/wiederholen", pfad)
        if m and self.command == "POST":
            self.koerper()
            return self.wiederholen(urllib.parse.unquote(m.group(1)))
        if pfad == "/attrappe/ohne-ffmpeg" and self.command == "POST":
            k = json.loads(self.koerper() or b"{}")
            ZUSTAND["ohne_ffmpeg"] = bool(k.get("an", True))
            print("ATTRAPPE ohne ffmpeg: %s" % ZUSTAND["ohne_ffmpeg"], flush=True)
            return self.json(200, {"ohne_ffmpeg": ZUSTAND["ohne_ffmpeg"]})
        if pfad == "/api/v1/gesundheit" and self.command == "GET" and ZUSTAND.get("ohne_ffmpeg"):
            st, d, typ = self.hole("GET", self.path)
            if st != 200:
                return self.antwort(st, d, typ)
            o = json.loads(d)
            o["status"] = "eingeschraenkt"
            o["gruende"] = [g for g in o.get("gruende", []) if g != "umwandler_ohne_werkzeug"] + ["umwandler_ohne_werkzeug"]
            return self.json(200, o)
        if pfad == "/attrappe/fertig" and self.command == "POST":
            with SPERRE:
                for a in AUFTRAEGE:
                    a["fertig_sofort"] = True
            return self.json(200, {"fertig": True})
        if pfad == "/api/v1/ich" and self.command == "GET" and (ARGS.ohne_pflegen or ARGS.ohne_verwalten):
            st, d, typ = self.hole("GET", self.path)
            if st == 200:
                o = json.loads(d)
                weg = ({"pflegen"} if ARGS.ohne_pflegen else set()) | ({"verwalten"} if ARGS.ohne_verwalten else set())
                o["rechte"] = [r for r in o.get("rechte", []) if r not in weg]
                return self.json(200, o)
            return self.antwort(st, d, typ)
        if pfad == "/api/v1/einstellungen" and ARGS.ohne_verwalten:
            return self.problem(403, "kein_zugriff", "Dem Token fehlt das Recht verwalten.")
        if pfad == "/api/v1/einstellungen" and ARGS.ohne_tmdb and self.command in ("GET", "PATCH"):
            return self.einstellungen_ohne_tmdb()
        if pfad == "/api/v1/auftraege/einreihen" and self.command == "POST":
            return self.einreihen(self.koerper())
        if pfad == "/api/v1/auftraege/uebersicht" and self.command == "GET":
            return self.uebersicht()
        if pfad == "/api/v1/titel/" + ARGS.dvd and self.command == "GET":
            return self.titel(self.path)
        if pfad == "/api/v1/titel/%s/fassungen" % ARGS.dvd and self.command == "GET":
            st, d, typ = self.hole("GET", "/api/v1/titel/" + ARGS.dvd)
            if st != 200:
                return self.antwort(st, d, typ)
            t = json.loads(d)
            self.fassungen_umbauen(t)
            return self.json(200, {"eintraege": t["fassungen"], "weiter": None})
        if pfad == "/api/v1/titel" and self.command == "GET":
            return self.titelliste()
        if re.fullmatch(r"/api/v1/serien/[^/]+/folgen", pfad) and self.command == "GET":
            st, d, typ = self.hole("GET", self.path)
            if st != 200:
                return self.antwort(st, d, typ)
            o = json.loads(d)
            self.kennzeichnen(o.get("eintraege", []))
            return self.json(200, o)
        if pfad == "/api/v1/auftraege/stapel" and self.command == "POST":
            return self.stapel(self.koerper())
        if pfad == "/api/v1/wiedergabe/aushandeln" and self.command == "POST":
            return self.aushandeln(self.koerper())
        if pfad == "/api/v1/auftraege":
            if self.command == "POST":
                return self.auftrag_anlegen(self.koerper())
            if self.command in ("GET", "HEAD"):
                q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
                l = liste(time.time())
                if "art" in q:
                    l = [a for a in l if a["art"] in q["art"]]
                if "status" in q:
                    l = [a for a in l if a["status"] in q["status"]]
                return self.json(200, {"eintraege": l, "weiter": None})
        m = re.fullmatch(r"/api/v1/auftraege/([^/]+)", pfad)
        if m:
            aid = urllib.parse.unquote(m.group(1))
            jetzt = time.time()
            if self.command in ("GET", "HEAD"):
                a = next((x for x in liste(jetzt) if x["id"] == aid), None)
                return self.json(200, a) if a else self.problem(404, "nicht_gefunden", "Auftrag %s gibt es nicht." % aid)
            if self.command == "DELETE":
                if ARGS.ohne_pflegen:
                    return self.problem(403, "kein_zugriff", "Dem Token fehlt das Recht pflegen.")
                with SPERRE:
                    a = next((x for x in AUFTRAEGE if x["id"] == aid), None)
                    if a is None:
                        return self.problem(404, "nicht_gefunden", "Auftrag %s gibt es nicht." % aid)
                    if stand(a, jetzt)["status"] not in ("wartet", "laeuft"):
                        return self.problem(409, "konflikt", "Auftrag %s ist schon beendet." % aid)
                    a["abgebrochen"] = jetzt
                    o = stand(a, jetzt)
                print("ATTRAPPE auftrag abgebrochen %s" % aid, flush=True)
                return self.json(200, o)
        # Medien und Kapitel der Umwandlung: die Datei des Demo-Servers, oder mit --umgewandelt-datei eine eigene
        # (etwa Testdaten/dvd_umgewandelt_169.mkv, 720x576 anamorph 16:9, fuer die Pruefung des Seitenverhaeltnisses)
        if ARGS.umgewandelt_datei and re.search(r"/dateien/%s/stream" % UMG_DATEI, pfad) and self.command in ("GET", "HEAD"):
            return self.datei_senden(ARGS.umgewandelt_datei)
        if UMG_DATEI in self.path:
            return self.durchreichen(pfad=self.path.replace(UMG_DATEI, DVD_DATEI))
        roh = self.koerper()
        if UMG_DATEI.encode() in roh:
            roh = roh.replace(UMG_DATEI.encode(), DVD_DATEI.encode())
        return self.durchreichen(koerper=roh or None)

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.bearbeite()


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8795)
    p.add_argument("--ziel", default="http://127.0.0.1:8799")
    p.add_argument("--dvd", default="tit-2005", help="Titel, der als DVD erscheint (Fassung dat-2005)")
    p.add_argument("--dvd-serie", default="ser-n-hafenamt-lindholm", help="Serie, deren Folgen DVDs sind")
    p.add_argument("--dvd-staffel", type=int, default=1, help="Staffel dieser Serie mit DVDs")
    p.add_argument("--schritt", type=float, default=3, help="Sekunden je Schritt der Warteschlange")
    p.add_argument("--nachtfenster", action="store_true", help="vor dem Laufen zwei Schritte wartet_auf_nachtfenster")
    p.add_argument("--halten", action="store_true", help="eigene Auftraege bleiben auf Platz 2")
    p.add_argument("--ohne-pflegen", action="store_true", help="Token ohne pflegen (GET /ich, POST/DELETE 403)")
    p.add_argument("--ohne-verwalten", action="store_true", help="Token ohne verwalten (GET /ich, /einstellungen 403)")
    p.add_argument("--ohne-tmdb", action="store_true", help="/einstellungen wie ein Server vor Sitzung 65 (ohne tmdb_schluessel_gesetzt)")
    p.add_argument("--token", default="demo", help="Token des Demo-Servers fuer /attrappe/weg")
    p.add_argument("--ohne-ffmpeg", action="store_true", help="Umwandler ohne ffmpeg (Uebersicht umwandler, /gesundheit Grund)")
    p.add_argument("--umgewandelt", action="store_true", help="Fassung umgewandelt ist von Anfang an da")
    p.add_argument("--umgewandelt-datei", help="lokale MKV fuer den Stream der Umwandlung (sonst die Datei des Demo-Servers)")
    ARGS = p.parse_args()
    ARGS.halten_start = ARGS.halten
    ZUSTAND["umgewandelt"] = ARGS.umgewandelt
    ZUSTAND["ohne_ffmpeg"] = ARGS.ohne_ffmpeg
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Weiter)
    print("Umwandeln-Attrappe: http://127.0.0.1:%d -> %s (DVD %s)" % (ARGS.port, ARGS.ziel, ARGS.dvd), flush=True)
    s.serve_forever()


if __name__ == "__main__":
    main()
