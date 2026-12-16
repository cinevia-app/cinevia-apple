#!/usr/bin/env python3
"""Vollstaendigkeit der Steuerung: jede Ansicht und jede Aktion der App einmal per REST und einmal per MCP.

    werkzeuge/steuerung-vollstaendig.py                       # iOS-Simulator, beide Wege, Demo-Server
    werkzeuge/steuerung-vollstaendig.py --wege mcp            # nur MCP
    werkzeuge/steuerung-vollstaendig.py --geraet "iPhone 18 Pro Max" --bericht build/steuerung-bericht.md
    werkzeuge/steuerung-vollstaendig.py --ohne-start --app http://127.0.0.1:47881 --token t   # laufende App

Gestartet wird die im Simulator installierte App, nicht der letzte Bau: vorher
`xcrun simctl install <UDID> build/dd-ios/Build/Products/Debug-iphonesimulator/Cinevia.app`. Laufen zwei Simulatoren
mit demselben Namen, `--geraet <UDID>` angeben (sonst nimmt simctl einen davon).

Ablauf je Weg (REST, dann MCP), jeweils mit frisch gestartetem Demo-Server (werkzeuge/demo-server.sh) und frisch
gestarteter App (`-ohne-server`, Steuerung auf --port mit Token):
  Erststart und Kopplung (server_verbinden, server_koppeln mit dem Code aus dem Log des Demo-Servers),
  Mediathek (Suche, Nachladen, Weiterschauen), Serie und Folge, Detailseite mit Technik und Spuren,
  Zuordnung (Kandidat waehlen, bestaetigen, Rueckgaengig, Aendern mit Suchbegriff und als Folge, Hinweis bei Zweifeln,
  Aenderung von einem anderen Geraet ueber zuordnung.geaendert, gleiche Filme getrennt halten und zusammenlegen),
  Wiedergabe (Ton, Untertitel, Steuerbefehle, Geschwindigkeit, Kapitel, Einblenden, Bild, Diagnose, Glaettung),
  Einstellungen (lesen, setzen und zuruecksetzen, dienste.* nur lesen), Zugaenge, Protokoll, Fernbedienungs-Kopplung
  (Anfrage, Status, falscher Code, Abbruch), Trennen vom Server, Token erneuern.

Am Ende eine Tabelle je Werkzeug (aus openapi.json und tools/list der App): per REST / per MCP aufgerufen und mit
erwartetem Ergebnis. Werkzeuge ohne Aufruf stehen als Luecke darin. Exit 0 nur ohne Fehler und ohne Luecke.
Der Demo-Server haelt alles im Speicher; am Pi oder einem echten Server wird nichts geaendert (er wird nicht benutzt).
"""
import argparse, base64, json, os, re, struct, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

HIER = os.path.dirname(os.path.abspath(__file__))
WURZEL = os.path.dirname(HIER)
BUNDLE = "software.juergenkoller.cinevia"

# Aufrufe, die es nur auf einem Weg gibt (mit Grund)
NUR_REST = {
    "gesundheit": "ohne Anmeldung, fuer Erreichbarkeit",
    "pairingAnfragen": "Kopplung einer neuen Fernbedienung (vor dem Token)",
    "pairingStatus": "Kopplung einer neuen Fernbedienung (vor dem Token)",
    "pairingBestaetigen": "Kopplung einer neuen Fernbedienung (vor dem Token)",
}


class Fehler(Exception):
    pass


def png_groesse(daten):
    """Breite und Hoehe aus dem IHDR eines PNG"""
    return list(struct.unpack(">II", daten[16:24])) if len(daten) >= 24 and daten[:4] == b"\x89PNG" else [0, 0]


class App:
    def __init__(self, url, token):
        self.url, self.token = url.rstrip("/"), token
        self.routen = {}      # operationId -> (methode, pfad)
        self.sitzung = None
        self.nummer = 0

    def http(self, methode, pfad, koerper=None, kopf=None, roh=False):
        daten = json.dumps(koerper).encode() if koerper is not None else None
        k = {"Authorization": "Bearer " + self.token}
        if daten is not None:
            k["Content-Type"] = "application/json"
        k.update(kopf or {})
        r = urllib.request.Request(self.url + pfad, data=daten, method=methode, headers=k)
        try:
            with urllib.request.urlopen(r, timeout=30) as a:
                inhalt, status, kopf_a = a.read(), a.status, dict(a.headers)
        except urllib.error.HTTPError as e:
            inhalt, status, kopf_a = e.read(), e.code, dict(e.headers)
        if roh:
            return status, inhalt, kopf_a
        try:
            return status, json.loads(inhalt) if inhalt else None
        except ValueError:
            return status, inhalt

    def lade_routen(self):
        s, d = self.http("GET", "/api/v1/openapi.json")
        if s != 200:
            raise Fehler("openapi.json: %s" % s)
        for pfad, m in d["paths"].items():
            for methode, op in m.items():
                if isinstance(op, dict) and op.get("operationId"):
                    self.routen[op["operationId"]] = (methode.upper(), pfad)
        return self.routen

    def rest(self, werkzeug, args):
        methode, pfad = self.routen[werkzeug]
        args = dict(args)
        for p in re.findall(r"{(\w+)}", pfad):
            pfad = pfad.replace("{%s}" % p, urllib.parse.quote(str(args.pop(p)), safe=""))
        if methode in ("GET", "DELETE") and args:
            pfad += "?" + urllib.parse.urlencode({k: json.dumps(v) if isinstance(v, (list, dict)) else v for k, v in args.items()})
            args = None
        if werkzeug in ("bildschirmfoto", "ansicht_bild"):
            s, inhalt, kopf = self.http(methode, pfad, roh=True)
            k = {a.lower(): b for a, b in kopf.items()}
            return s, {"bytes": len(inhalt), "typ": k.get("content-type"), "link": k.get("x-ansicht-link"),
                       "bildschirm": k.get("x-bildschirm"), "png": png_groesse(inhalt)}
        return self.http(methode, pfad, args if methode not in ("GET", "DELETE") else None)

    def mcp_roh(self, methode, params=None, mitteilung=False):
        kopf = {"Accept": "application/json, text/event-stream", "MCP-Protocol-Version": "2025-11-25"}
        if self.sitzung:
            kopf["Mcp-Session-Id"] = self.sitzung
        nachricht = {"jsonrpc": "2.0", "method": methode}
        if params is not None:
            nachricht["params"] = params
        if not mitteilung:
            self.nummer += 1
            nachricht["id"] = self.nummer
        s, inhalt, k = self.http("POST", "/mcp", nachricht, kopf, roh=True)
        sid = {a.lower(): b for a, b in k.items()}.get("mcp-session-id")
        if sid:
            self.sitzung = sid
        if mitteilung or not inhalt:
            return s, None
        text = inhalt.decode("utf-8", "replace")
        if not text.lstrip().startswith("{"):   # SSE: letzte data-Zeile
            daten = [z[5:].strip() for z in text.splitlines() if z.startswith("data:")]
            text = daten[-1] if daten else "{}"
        return s, json.loads(text)

    def mcp_start(self):
        self.sitzung = None
        s, d = self.mcp_roh("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                           "clientInfo": {"name": "steuerung-vollstaendig", "version": "1"}})
        if s != 200 or "result" not in d:
            raise Fehler("MCP initialize: %s %s" % (s, d))
        self.mcp_roh("notifications/initialized", mitteilung=True)
        s, d = self.mcp_roh("tools/list")
        return [w["name"] for w in d["result"]["tools"]]

    def mcp(self, werkzeug, args):
        s, d = self.mcp_roh("tools/call", {"name": werkzeug, "arguments": args})
        if "error" in d:
            return 400, {"mcp_fehler": d["error"]}
        r = d["result"]
        if werkzeug in ("bildschirmfoto", "ansicht_bild"):
            # PNG als image-Inhalt (MCP-Kern, mcp.md 6.3); dasselbe Bild als png_base64 in structuredContent
            bild = [c for c in r.get("content", []) if c.get("type") == "image"]
            sc = r.get("structuredContent") or {}
            if not bild or bild[0].get("data") != sc.get("png_base64"):
                return 500, {"fehlt": "image-Inhalt gleich png_base64", "image": len(bild), "structured": bool(sc.get("png_base64"))}
            b64 = bild[0]["data"]
            roh = base64.b64decode(b64) if b64 else b""
            return (200 if b64 else 500), {"bytes": len(roh), "typ": bild[0].get("mimeType") if bild else sc.get("mime"),
                                           "image_inhalt": bool(bild), "link": sc.get("link"), "bildschirm": sc.get("bildschirm"),
                                           "png": png_groesse(roh)}
        wert = r.get("structuredContent")
        if wert is None:
            texte = [c.get("text", "") for c in r.get("content", []) if c.get("type") == "text"]
            try:
                wert = json.loads(texte[0]) if texte else None
            except ValueError:
                wert = {"text": " ".join(texte)}
        if r.get("isError"):
            # Fachlicher Fehler: Status aus den Daten, sonst 400
            st = (wert or {}).get("status") if isinstance(wert, dict) else None
            return st or 400, wert
        return 200, wert


class Lauf:
    def __init__(self, app, weg, demo_log):
        self.app, self.weg, self.demo_log = app, weg, demo_log
        self.ergebnisse = []    # (weg, schritt, werkzeug, ok, detail)

    def ruf(self, werkzeug, args=None, erwartet=(200, 201, 202, 204), schritt=""):
        args = args or {}
        for versuch in range(3):
            if self.weg == "rest" or werkzeug in NUR_REST:
                s, d = self.app.rest(werkzeug, args)
                weg = "rest"
            else:
                s, d = self.app.mcp(werkzeug, args)
                weg = "mcp"
            # Drosselung (zustand_lesen hoechstens 1/s): REST 429, MCP -32015 mit retry_after_ms
            text = json.dumps(d) if d is not None else ""
            if s == 429 or "-32015" in text or "zu_viele_aufrufe" in text:
                time.sleep(1.2)
                continue
            break
        if weg == "mcp" and s != 200 and any(e >= 300 for e in erwartet):
            # MCP meldet fachliche Fehler ohne HTTP-Status: dann genuegt "ist Fehler"
            s = next(e for e in erwartet if e >= 300)
        ok = s in erwartet
        self.ergebnisse.append([weg, schritt or werkzeug, werkzeug, ok, "" if ok else "Status %s: %s" % (s, str(d)[:300])])
        return d if ok else None

    def pruefe(self, schritt, bedingung, detail=""):
        self.ergebnisse.append([self.weg, schritt, "-", bool(bedingung), "" if bedingung else detail])
        return bool(bedingung)

    def ansicht(self, **args):
        """ansicht_navigieren; gibt die Ansicht danach (beide Wege liefern sie zurueck)"""
        a = self.ruf("ansicht_navigieren", args, schritt="ansicht_navigieren " + json.dumps(args, ensure_ascii=False))
        time.sleep(1.2)
        return self.ruf("ansicht_lesen") or a or {}

    @staticmethod
    def ids(a):
        return [e["id"] for e in (a or {}).get("elemente", [])]

    @staticmethod
    def element(a, eid):
        return next((e for e in (a or {}).get("elemente", []) if e["id"] == eid), None)

    def kopplungscode(self, nach):
        for _ in range(20):
            try:
                zeilen = open(self.demo_log, encoding="utf-8", errors="replace").read().splitlines()[nach:]
            except OSError:
                zeilen = []
            for z in reversed(zeilen):
                m = re.search(r"Kopplung pair-\w+: .*Code (\d+)", z)
                if m:
                    return m.group(1)
            time.sleep(0.5)
        return None

    def demo(self, methode, pfad, koerper=None):
        """Direkt am Demo-Server (Token demo), wie ein anderes Geraet: fuer den Versatz am Server"""
        q = urllib.request.Request(self.demo_adresse + "/api/v1" + pfad, method=methode,
                                   data=json.dumps(koerper).encode() if koerper is not None else None,
                                   headers={"Authorization": "Bearer demo", "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(q, timeout=10) as a:
                return a.status, json.loads(a.read() or b"null")
        except urllib.error.HTTPError as e:
            return e.code, None

    def zuordnung_weg(self):
        """Der Weg bei einer Fehlzuordnung (Auftrag Engine 32, Punkt 2): Herkunft, Rueckgaengig, Aendern mit Fehler,
        Suchbegriff, Folge statt Film, Hinweis oben bei Zweifeln, Aenderung von einem anderen Geraet (zuordnung.geaendert)."""
        r = self.ruf
        a = self.ruf("ansicht_lesen", schritt="Zuordnung tit-2006: Herkunft und Rueckgaengig")
        self.pruefe("Zuordnung: Herkunft genannt", self.element(a, "zuordnung_herkunft"), str(self.ids(a))[:300])
        self.pruefe("Zuordnung: Rueckgaengig nach Bestaetigen", "zuordnung_rueckgaengig" in self.ids(a), str(self.ids(a))[:300])
        a = self.ansicht(aktivieren="zuordnung_rueckgaengig")
        z = self.element(a, "zuordnung")
        self.pruefe("Rueckgaengig: wieder Vorschlag", z and z.get("text", "").startswith("Vorschlag"), "%s / %s" % (z, a.get("hinweis")))
        self.pruefe("Rueckgaengig: Knopf weg", "zuordnung_rueckgaengig" not in self.ids(a), str(self.ids(a))[:300])
        # Formular ueber die Ansicht: oeffnen, Felder sichtbar, abbrechen
        a = self.ansicht(aktivieren="zuordnung_aendern")
        self.pruefe("Aendern: Formular mit Feldern", {"zuordnung_feld_titel", "zuordnung_feld_jahr", "zuordnung_senden"} <= set(self.ids(a)),
                    str(self.ids(a))[:300])
        a = self.ansicht(aktivieren="zuordnung_abbrechen")
        self.pruefe("Aendern: abgebrochen", "zuordnung_feld_titel" not in self.ids(a), str(self.ids(a))[:300])
        # zuordnung_aendern: falsches Jahr (400), dann Suchbegriff mit Jahr, dann Rueckgaengig
        r("zuordnung_aendern", {"titel_id": "tit-2008", "titel": "Kupfergarten", "jahr": "20x"}, erwartet=(400,),
          schritt="zuordnung_aendern: Jahr ungueltig (400)")
        z = r("zuordnung_aendern", {"titel_id": "tit-2008", "titel": "Kupfergarten Langfassung", "jahr": "2022"},
              schritt="zuordnung_aendern: Suchbegriff und Jahr")
        self.pruefe("Aendern: Vorschlag mit neuem Titel", z and z.get("status") == "vorschlag"
                    and (z.get("identitaet") or {}).get("titel") == "Kupfergarten Langfassung" and z.get("rueckgaengig") is True, str(z)[:300])
        time.sleep(1.5)
        a = self.ruf("ansicht_lesen", schritt="nach zuordnung_aendern: ansicht_lesen")
        self.pruefe("Aendern: Hinweis auf den Abgleich", "zuordnung_abgleich" in self.ids(a), str(self.ids(a))[:300])
        a = self.ansicht(aktivieren="zuordnung_rueckgaengig")
        self.pruefe("Aendern zurueckgenommen: alter Titel", (a.get("titel") or "").startswith("Kupfergarten") and "Langfassung" not in (a.get("titel") or ""),
                    "%s / %s" % (a.get("titel"), a.get("hinweis")))
        # Folge statt Film
        # Staffel 3: eine Folge in Staffel 1 waere die naechste Folge von S01E03 (der Lauf prueft spaeter "letzte der Staffel")
        z = r("zuordnung_aendern", {"titel_id": "tit-2008", "titel": "Leuchtfeuer", "jahr": "", "art": "folge",
                                    "serie": "Hafenamt Lindholm", "staffel": 3, "folge": 1}, schritt="zuordnung_aendern: Folge statt Film")
        serie = ((z or {}).get("identitaet") or {}).get("serie") or {}
        self.pruefe("Folge: Serie, Staffel 3, Folge 1", serie.get("titel") == "Hafenamt Lindholm" and serie.get("staffel") == 3, str(z)[:300])
        # Eigene Aenderung: Sammelpause 0,8 s, dann Titel und Mediathek neu; bis zu 8 s nachsehen statt fest zu warten
        for _ in range(16):
            time.sleep(0.5)
            a = self.ansicht(bildschirm="mediathek")
            if "titel:tit-2008" not in self.ids(a):
                break
        self.pruefe("Folge: nicht mehr als Film in der Mediathek", "titel:tit-2008" not in self.ids(a), str(self.ids(a))[:300])
        # Zweifel oben auf der Seite: ein anderes Geraet setzt tit-2003 auf offen (zuordnung.geaendert)
        st, _ = self.demo("PUT", "/titel/tit-2003/identitaet", {"status": "offen"})
        self.pruefe("Anderes Geraet: tit-2003 offen gesetzt (Demo-Server)", st == 200, "Status %s" % st)
        a = self.ansicht(titel_id="tit-2003")
        h = self.element(a, "zuordnung_hinweis")
        self.pruefe("Hinweis oben: Zuordnung pruefen (offen)", h and h.get("aktiv"), str(self.ids(a))[:300])
        a = self.ansicht(aktivieren="zuordnung_hinweis")
        self.pruefe("Hinweis fuehrt zu Aendern (ohne Kandidaten)", a.get("auswahl") == "zuordnung_aendern", "auswahl %s" % a.get("auswahl"))
        # Kandidaten mit Bild, Jahr, Originaltitel, Quelle und Gruenden (Engine 34, Server 1172964): tit-2006 offen
        st, _ = self.demo("PUT", "/titel/tit-2006/identitaet", {"status": "offen", "tmdb_id": None, "gesperrt": False})
        self.pruefe("Anderes Geraet: tit-2006 offen gesetzt (Demo-Server)", st == 200, "Status %s" % st)
        a = self.ansicht(titel_id="tit-2006")
        for _ in range(20):
            h = self.element(a, "zuordnung_hinweis")
            if h and "Kupfergarten (2022)" in (h.get("text") or ""):
                break
            time.sleep(0.5)
            a = self.ruf("ansicht_lesen") or {}
        h = self.element(a, "zuordnung_hinweis") or {}
        self.pruefe("Hinweis oben: bester Kandidat mit Jahr und Grund", "Kupfergarten (2022)" in (h.get("text") or ""), str(h)[:300])
        k0 = (self.element(a, "kandidat:0") or {}).get("details") or ""
        for teil in ("jahr 2022", "originaltitel The Copper Garden", "quelle tmdb", "gruende kandidat_titel_gleich", "grund_text ", "vorgelesen "):
            self.pruefe("ansicht_lesen kandidat:0 nennt %s" % teil.strip(), teil in k0, k0[:300])
        k1 = (self.element(a, "kandidat:1") or {}).get("details") or ""
        self.pruefe("ansicht_lesen kandidat:1 ohne Bild, Gegen-Grund", "bild ohne" in k1 and "kandidat_jahr_anders" in k1, k1[:300])
        a = self.ansicht(aktivieren="zuordnung_hinweis")
        self.pruefe("Hinweis fuehrt zum ersten Kandidaten", a.get("auswahl") == "kandidat:0", "auswahl %s" % a.get("auswahl"))
        for _ in range(20):
            k0 = (self.element(a, "kandidat:0") or {}).get("details") or ""
            if "bild da (" in k0:
                break
            time.sleep(0.5)
            a = self.ruf("ansicht_lesen") or {}
        self.pruefe("Kandidatenbild ueber den Server geladen", "bild da (" in k0, k0[:300])
        st, _ = self.demo("PUT", "/titel/tit-2006/identitaet", {"status": "vorschlag", "tmdb_id": None, "gesperrt": False})
        self.pruefe("tit-2006 wieder Vorschlag (Demo-Server)", st == 200, "Status %s" % st)
        # Anderes Geraet benennt einen Titel um: Mediathek und Suche ohne Neustart
        st, _ = self.demo("PUT", "/titel/tit-2001/identitaet", {"titel": "Die Uhrmacherin von Kessendorf Neu"})
        self.pruefe("Anderes Geraet: tit-2001 umbenannt (Demo-Server)", st == 200, "Status %s" % st)
        time.sleep(2.5)
        s = r("suche", {"text": "Kessendorf Neu"}, schritt="suche nach zuordnung.geaendert")
        self.pruefe("zuordnung.geaendert: Suche findet den neuen Namen", s is not None and "tit-2001" in json.dumps(s), str(s)[:300])
        d = r("diagnose_lesen", schritt="diagnose_lesen: zuordnung")
        zn = (d or {}).get("zuordnung") or {}
        self.pruefe("zuordnung.geaendert angekommen (diagnose zuordnung.ereignisse)", zn.get("ereignisse", 0) >= 1, str(zn))
        self.ansicht(bildschirm="mediathek")

    def ablauf(self, demo_adresse):
        self.demo_adresse = demo_adresse
        r = self.ruf
        # --- Erststart und Kopplung mit dem Server
        r("gesundheit")
        g = r("geraet_info")
        self.pruefe("geraet_info nennt die Plattform", g and (g.get("geraet") or g).get("plattform"), str(g)[:200])
        # Schema der Deep Links aus der App (Build-Einstellung PRODUKT_URL_SCHEMA), nicht im Skript festgeschrieben
        e = self.ruf("einstellungen_lesen", schritt="einstellungen_lesen: app.url_schema")
        liste = (e or {}).get("einstellungen", e if isinstance(e, list) else [])
        self.schema = next((x.get("wert") for x in liste if x.get("name") == "app.url_schema"), None) or "?"
        r("top_shelf_lesen", erwartet=(422,), schritt="top_shelf_lesen (nur tvOS, hier 422; tvOS: werkzeuge/topshelf-pruefen.py)")
        self.pruefe("app.url_schema gesetzt", self.schema != "?" and "$(" not in self.schema, str(self.schema))
        a = self.ruf("ansicht_lesen", schritt="Erststart: ansicht_lesen")
        self.pruefe("Erststart zeigt server oder auswahl", a and a.get("bildschirm") in ("server", "auswahl"), str(a)[:200])
        r("server_liste")
        r("server_verbinden", {"adresse": demo_adresse})
        log_zeilen = len(open(self.demo_log, errors="replace").read().splitlines()) if os.path.exists(self.demo_log) else 0
        k = r("server_koppeln", {}, schritt="server_koppeln (Anfrage)")
        code = self.kopplungscode(log_zeilen)
        self.pruefe("Kopplungscode im Log des Demo-Servers", code, "kein Code in %s" % self.demo_log)
        if code:
            k = r("server_koppeln", {"code": code}, schritt="server_koppeln (Code)")
        sl = r("server_liste", schritt="server_liste nach Kopplung")
        self.pruefe("gekoppelt", "gekoppelt" in json.dumps(sl or {}) and '"gekoppelt": true' in json.dumps(sl or {}), str(sl)[:300])
        time.sleep(2)

        # --- Mediathek
        a = self.ansicht(bildschirm="mediathek")
        time.sleep(2)
        a = self.ruf("ansicht_lesen", schritt="Mediathek: ansicht_lesen")
        ids = self.ids(a)
        self.pruefe("Mediathek: Weiterschauen", any(i.startswith("weiterschauen:") for i in ids), str(ids)[:300])
        self.pruefe("Mediathek: Serien", "serie:ser-n-hafenamt-lindholm" in ids, str(ids)[:300])
        self.pruefe("Mediathek: Filme", "titel:tit-2001" in ids, str(ids)[:300])
        a = self.ansicht(suche="Kupfer")
        self.pruefe("Suche Kupfer: zwei Titel", {"titel:tit-2006", "titel:tit-2008"} <= set(self.ids(a)), str(self.ids(a))[:300])
        self.ansicht(auswahl="titel:tit-2006")
        a = self.ansicht(suche="")
        self.pruefe("Suche geleert: alle Titel wieder da", "titel:tit-2001" in self.ids(a) and any(i.startswith("serie:") for i in self.ids(a)),
                    str(self.ids(a))[:300])
        self.ansicht(nachladen=True)
        s = r("suche", {"text": "Hafenamt", "grenze": 5})
        self.pruefe("suche Hafenamt: Treffer", s and "Hafenamt" in json.dumps(s, ensure_ascii=False), str(s)[:200])

        # --- Filterleiste, Suche ueber Metadaten, Detailseite mit Metadaten (Engine-Sitzung 6)
        a = r("mediathek_filter_setzen", {"genre": "Q959790"}, schritt="mediathek_filter_setzen genre Krimi")
        ids = self.ids(a)
        self.pruefe("Filter Krimi: Faehre und Hafenamt, nicht die Uhrmacherin",
                    a and "titel:tit-2005" in ids and "serie:ser-n-hafenamt-lindholm" in ids and "titel:tit-2001" not in ids, str(ids)[:300])
        # Filter mit der Q-ID; die Leiste zeigt Familien, Q959790 liegt in "krimi"
        a = r("mediathek_filter_setzen", {"genre": "Krimi"}, schritt="mediathek_filter_setzen genre Familie per Name")
        g = self.element(a, "genre:krimi") or {}
        self.pruefe("Familie Krimi mit Zahl und Haken", "6 " in (g.get("details") or "") and "✓" in (g.get("text") or ""), str(g))
        self.pruefe("Familie Krimi: gleiche Titel wie Q959790", ids == self.ids(a), str(self.ids(a))[:200])
        k = self.element(a, "genre:sonstiges") or {}
        self.pruefe("Sonstiges zugeklappt, ohne Einzelgenre", k.get("art") == "klappe" and "zugeklappt" in (k.get("details") or "")
                    and "genre:Q5398426" not in self.ids(a), str(k))
        a = self.ansicht(aktivieren="genre:sonstiges")
        self.pruefe("Sonstiges aufgeklappt: Fernsehserie (Q5398426)", "genre:Q5398426" in self.ids(a), str(self.ids(a))[:300])
        a = self.ansicht(aktivieren="genre:Q5398426")
        self.pruefe("Einzelgenre aus Sonstiges gewaehlt", "✓" in ((self.element(a, "genre:Q5398426") or {}).get("text") or ""), "")
        self.ansicht(aktivieren="genre:sonstiges")
        a = self.ansicht(aktivieren="genre:alle")
        self.pruefe("aktivieren genre:alle hebt den Filter auf", "titel:tit-2001" in self.ids(a), str(self.ids(a))[:200])
        a = r("mediathek_filter_setzen", {"sortierung": "-jahr", "jahr_von": 2020, "jahr_bis": 2029}, schritt="mediathek_filter_setzen -jahr 2020er")
        t = [i for i in self.ids(a) if i.startswith(("titel:", "serie:"))]
        self.pruefe("2020er, neueste zuerst: Halbmond-7 (2024) vorn, nichts vor 2020", t[:1] == ["titel:tit-2004"] and "titel:tit-2005" not in t, str(t))
        r("mediathek_filter_setzen", {"sortierung": "falsch"}, erwartet=(400,), schritt="mediathek_filter_setzen falsche Sortierung (400)")
        a = r("mediathek_filter_setzen", {"sortierung": "", "jahr_von": 0, "jahr_bis": 0, "genre": "", "suche": "Sundermann"},
              schritt="mediathek_filter_setzen zurueck, Suche Besetzung")
        self.pruefe("Suche ueber die Besetzung (Sundermann): Faehre", "titel:tit-2005" in self.ids(a), str(self.ids(a))[:200])
        self.ansicht(suche="")
        a = self.ansicht(titel_id="tit-2002")
        for feld, soll in (("fsk", "FSK 12"), ("originaltitel", "Norrsken"), ("besetzung", "Maja"), ("regie", "Ebberfeld"),
                           ("genres", ""), ("erschienen", "2019"), ("laufzeit", ""), ("beschreibung", "Ebberfeld")):
            e = self.element(a, "meta:%s" % feld) or {}
            self.pruefe("Detail: meta:%s" % feld, e and soll in (e.get("details") or ""), str(e))
        # Merkliste am Beispielserver (seit Server c6e8e76)
        # Server ohne Merkliste: MerklisteTests (tvOS) gegen werkzeuge/merkliste-attrappe.py --ohne-merkliste
        time.sleep(1)
        a = self.ruf("ansicht_lesen", schritt="Detail: Herz und Hintergrundbild")
        h = self.element(a, "hintergrund") or {}
        # Hintergruende von tit-2001 und tit-2002 erzeugt demo-server.sh mit FilmhortMCP/scripts/demo-hintergrund.py (Engine 30)
        for _ in range(10):
            if str(h.get("details", "")).startswith("da"):
                break
            time.sleep(0.5)
            h = self.element(self.ruf("ansicht_lesen", schritt="Detail: Hintergrundbild nachgesehen"), "hintergrund") or {}
        self.pruefe("Detail: Hintergrundbild geladen (demo-hintergrund.py)", str(h.get("details", "")).startswith("da"), str(h))
        self.pruefe("Detail: Herz (merken)", (self.element(a, "merken") or {}).get("details") in ("gemerkt", "nicht gemerkt"), str(self.ids(a))[:200])
        r("merkliste_setzen", {"titel_id": "tit-2002", "gemerkt": False}, schritt="merkliste_setzen tit-2002 aus (Ausgang)")
        m = r("merkliste_setzen", {"titel_id": "tit-2002", "gemerkt": True}, schritt="merkliste_setzen tit-2002 an")
        m = r("merkliste_lesen")
        self.pruefe("merkliste_lesen: Nordlicht vorn, mit Namen", m and m.get("verfuegbar") is True
                    and (m.get("eintraege") or [{}])[0].get("titel") == "Nordlicht über Varnsholm", str(m)[:300])
        a = self.ruf("ansicht_lesen", schritt="Detail nach dem Merken")
        self.pruefe("Detail: Herz gemerkt", (self.element(a, "merken") or {}).get("details") == "gemerkt", str(self.element(a, "merken")))
        a = self.ansicht(aktivieren="merken")
        self.pruefe("aktivieren merken nimmt es wieder weg", (self.element(a, "merken") or {}).get("details") == "nicht gemerkt",
                    str(self.element(a, "merken")))
        r("merkliste_setzen", {"titel_id": "tit-9999", "gemerkt": True}, erwartet=(404,), schritt="merkliste_setzen unbekannter Titel (404)")
        r("merkliste_setzen", {"titel_id": "tit-2003", "gemerkt": True}, schritt="merkliste_setzen tit-2003 an")
        a = self.ansicht(bildschirm="mediathek")
        self.pruefe("Mediathek: Reihe Merkliste mit dem Kartografen", "merkliste:tit-2003" in self.ids(a), str(self.ids(a))[:300])
        r("merkliste_setzen", {"titel_id": "tit-2003", "gemerkt": False}, schritt="merkliste_setzen tit-2003 aus")

        self.ansicht(bildschirm="mediathek")

        # --- Profile am Beispielserver (Familie, Kinder bis FSK 12)
        p = r("profil_lesen")
        self.pruefe("profil_lesen: zwei Profile, Familie aktiv", p and p.get("stand") == "da" and len(p.get("profile") or []) == 2
                    and p.get("aktiv") == "pro-1", str(p)[:300])
        a = self.ansicht(bildschirm="mediathek")
        familie = len([i for i in self.ids(a) if i.startswith(("titel:", "serie:"))])
        p = r("profil_waehlen", {"profil_id": "pro-2"}, schritt="profil_waehlen Kinder")
        self.pruefe("profil_waehlen: Kinder aktiv", p and p.get("aktiv") == "pro-2", str(p)[:200])
        time.sleep(3)
        a = self.ansicht(bildschirm="mediathek")
        kinder = len([i for i in self.ids(a) if i.startswith(("titel:", "serie:"))])
        self.pruefe("Kinder sieht weniger Titel (%d statt %d)" % (kinder, familie), 0 < kinder < familie, str(self.ids(a))[:200])
        f = r("altersfreigabe_lesen", schritt="altersfreigabe_lesen mit Profil")
        self.pruefe("altersfreigabe_lesen: profil_fsk 12", f and f.get("profil_fsk") == 12, str(f))
        r("profil_waehlen", {"profil_id": "pro-9"}, erwartet=(404,), schritt="profil_waehlen unbekannt (404)")
        r("profil_waehlen", {}, erwartet=(400,), schritt="profil_waehlen ohne Angabe (400)")
        p = r("profil_waehlen", {"karte": True}, schritt="profil_waehlen karte")
        a = self.ruf("ansicht_lesen", schritt="Karte Wer schaut?")
        self.pruefe("ansicht: profilwahl mit profil:pro-1", a and a.get("bildschirm") == "profilwahl" and "profil:pro-1" in self.ids(a), str(a)[:200])
        a = self.ansicht(aktivieren="profil:pro-1")
        self.pruefe("aktivieren profil:pro-1: Familie, Karte zu", a and a.get("bildschirm") != "profilwahl", str(a)[:200])
        p = r("profil_lesen", schritt="profil_lesen danach")
        self.pruefe("Familie wieder aktiv", p and p.get("aktiv") == "pro-1", str(p)[:200])
        time.sleep(2)
        self.ansicht(bildschirm="mediathek")

        # --- Altersfreigabe (PIN, Ausblenden, Sperre, Freigeben, Abschalten)
        f = r("altersfreigabe_lesen")
        self.pruefe("Altersfreigabe am Anfang aus", f and f.get("stufe") is None, str(f))
        r("altersfreigabe_setzen", {"stufe": 12}, erwartet=(400,), schritt="altersfreigabe_setzen ohne neue PIN (400)")
        f = r("altersfreigabe_setzen", {"stufe": 12, "neue_pin": "4711"}, schritt="altersfreigabe_setzen bis FSK 12")
        self.pruefe("bis FSK 12: drei ausgeblendet (16, 18, ohne FSK)", f and f.get("stufe") == 12 and f.get("ausgeblendet") == 3, str(f))
        a = self.ansicht(bildschirm="mediathek")
        self.pruefe("Mediathek ohne tit-2004/2005/2009", not ({"titel:tit-2004", "titel:tit-2005", "titel:tit-2009"} & set(self.ids(a)))
                    and "titel:tit-2002" in self.ids(a), str(self.ids(a))[:300])
        # Naechste Folge automatisch aus, bis zu ihrem Abschnitt: sonst startet nach jedem Folgenende (Schlummer,
        # Spulen ans Ende) die naechste Folge von selbst und die folgenden Pruefungen laufen gegen einen anderen Titel
        r("einstellungen_setzen", {"name": "app.naechste_folge", "wert": False}, schritt="einstellungen_setzen app.naechste_folge aus")
        r("einstellungen_setzen", {"name": "app.altersfreigabe", "wert": 18}, erwartet=(409,), schritt="einstellungen_setzen app.altersfreigabe (409)")
        # Dolby Digital selbst dekodieren (Hoervergleich): setzen geht immer, diagnose_lesen nennt den Weg, wieder aus
        tp = r("einstellungen_setzen", {"name": "app.ton_pcm", "wert": True}, schritt="einstellungen_setzen app.ton_pcm an")
        self.pruefe("app.ton_pcm an", isinstance(tp, dict) and tp.get("wert") is True, str(tp)[:200])
        dg = r("diagnose_lesen", schritt="diagnose_lesen ton_pcm")
        tpd = (dg or {}).get("ton_pcm") if isinstance(dg, dict) else None
        self.pruefe("diagnose_lesen: ton_pcm aktiv aus der Einstellung", isinstance(tpd, dict) and tpd.get("aktiv") is True
                    and tpd.get("quelle") == "einstellung", str(tpd)[:200])
        el = r("einstellungen_lesen", schritt="einstellungen_lesen mit app.ton_pcm (an, also sichtbar)")
        self.pruefe("einstellungen_lesen nennt app.ton_pcm, solange an", "app.ton_pcm" in str(el), str(el)[:120])
        r("einstellungen_setzen", {"name": "app.ton_pcm", "wert": "ja"}, erwartet=(400,), schritt="einstellungen_setzen app.ton_pcm kein boolean (400)")
        r("einstellungen_setzen", {"name": "app.ton_pcm", "wert": False}, schritt="einstellungen_setzen app.ton_pcm aus")
        dg = r("diagnose_lesen", schritt="diagnose_lesen ton_pcm aus")
        self.pruefe("diagnose_lesen: ton_pcm aus", isinstance(dg, dict) and (dg.get("ton_pcm") or {}).get("quelle") == "aus",
                    str((dg or {}).get("ton_pcm") if isinstance(dg, dict) else dg)[:200])
        r("altersfreigabe_setzen", {"stufe": 18, "pin": "0000"}, erwartet=(403,), schritt="altersfreigabe_setzen falsche PIN (403)")
        a = self.ansicht(titel_id="tit-2005")
        self.pruefe("tit-2005 direkt geoeffnet: gesperrt, ohne Abspielen", "gesperrt" in self.ids(a)
                    and not any(i.startswith("abspielen:") for i in self.ids(a)), str(self.ids(a)))
        r("wiedergabe_starten", {"titel_id": "tit-2005"}, erwartet=(403,), schritt="wiedergabe_starten gesperrt (403)")
        f = r("altersfreigabe_setzen", {"titel_id": "tit-2005", "pin": "4711"}, schritt="altersfreigabe_setzen titel_id (freigeben)")
        a = self.ruf("ansicht_lesen", schritt="tit-2005 nach dem Freigeben")
        self.pruefe("tit-2005 freigegeben: Abspielen da", "abspielen:dat-2005" in self.ids(a), str(self.ids(a))[:200])
        f = r("altersfreigabe_setzen", {"aus": True, "pin": "4711"}, schritt="altersfreigabe_setzen aus")
        self.pruefe("Altersfreigabe aus, PIN geloescht", f and f.get("stufe") is None and f.get("pin_gesetzt") is False, str(f))
        self.ansicht(bildschirm="mediathek")

        # --- Einrichtungshinweise (iOS: nichts erkennbar, also nichts zeigen; tvOS siehe EinrichtungTests)
        e = r("anzeige_anpassung_lesen")
        hs = (e or {}).get("hinweise") or []
        self.pruefe("Einrichtung: inhalt_anpassen und hdr_ausgabe, auf iOS unbekannt, keine Karte",
                    [h.get("id") for h in hs] == ["inhalt_anpassen", "hdr_ausgabe"] and all(h.get("zustand") == "unbekannt" for h in hs)
                    and e.get("karte") is None and e.get("anpassen_erlaubt") is None, str(e)[:300])
        r("einrichtungshinweis_bestaetigen", {"id": "inhalt_anpassen", "aktion": "zeigen"}, erwartet=(409,),
          schritt="einrichtungshinweis_bestaetigen zeigen, nicht offen (409)")
        r("einrichtungshinweis_bestaetigen", {"id": "gibtsnicht", "aktion": "spaeter"}, erwartet=(404,),
          schritt="einrichtungshinweis_bestaetigen unbekannt (404)")
        e = r("einrichtungshinweis_bestaetigen", {"id": "inhalt_anpassen", "aktion": "nicht_mehr_fragen"},
              schritt="einrichtungshinweis_bestaetigen nicht_mehr_fragen")
        self.pruefe("Einrichtung: nicht_mehr_fragen gesetzt", e and e["hinweise"][0].get("nicht_mehr_fragen") is True, str(e)[:200])
        e = r("einrichtungshinweis_bestaetigen", {"id": "inhalt_anpassen", "aktion": "wieder_fragen"},
              schritt="einrichtungshinweis_bestaetigen wieder_fragen")
        self.pruefe("Einrichtung: wieder_fragen", e and e["hinweise"][0].get("nicht_mehr_fragen") is False, str(e)[:200])

        # --- Serie und Folge (aus der Mediathek)
        a = self.ansicht(aktivieren="serie:ser-n-hafenamt-lindholm")
        self.pruefe("Serie: Bildschirm serie", a.get("bildschirm") == "serie", str(a)[:200])
        self.pruefe("Serie: fuenf Folgen und Weiter mit", {"folge:tit-2101", "folge:tit-2105", "naechste:tit-2102"} <= set(self.ids(a)),
                    str(self.ids(a)))
        a = self.ansicht(aktivieren="folge:tit-2104")
        hdr = self.element(a, "technik:dat-2104:hdr")
        self.pruefe("Folge: Detailseite mit Technik (HDR10)", hdr and hdr.get("details") == "HDR10", str(hdr))
        self.ansicht(bildschirm="zurueck")
        self.ansicht(bildschirm="zurueck")

        # --- Detailseite: Technik
        a = self.ansicht(titel_id="tit-2007")
        br = self.element(a, "technik:dat-2007:bildrate")
        self.pruefe("Detail: Pulldown in der Bildrate", br and "23,976" in br.get("details", "") + br.get("details", "").replace(".", ","),
                    str(br))
        self.pruefe("Detail: Spurzeilen", any(i.startswith("spur:dat-2007:audio-") for i in self.ids(a)), str(self.ids(a))[:300])
        for feld in ("container", "video", "aufloesung", "bildrate", "hdr", "bitrate", "ton"):
            self.pruefe("Detail: technik:%s" % feld, "technik:dat-2007:%s" % feld in self.ids(a), "fehlt")

        # --- Zuordnung: gleiche Filme zusammenlegen (tit-2007 + tit-2009)
        time.sleep(1.5)
        a = self.ruf("ansicht_lesen", schritt="Zuordnung tit-2007: ansicht_lesen")
        zl = [i for i in self.ids(a) if i.startswith("gleiche_zusammenlegen:")]
        self.pruefe("Zuordnung: gleiche Filme tit-2007/tit-2009", zl, str(self.ids(a))[:400])
        if zl:
            self.ansicht(aktivieren=zl[0])
            time.sleep(2)
            s = r("suche", {"text": "Funkstille"}, schritt="suche nach Zusammenlegen")
            self.pruefe("Zusammenlegen: tit-2009 weg", s is not None and "tit-2009" not in json.dumps(s), str(s)[:300])

        # --- Zuordnung: Kandidat, bestaetigen, getrennt halten (tit-2006 + tit-2008)
        self.ansicht(bildschirm="mediathek")
        a = self.ansicht(titel_id="tit-2006")
        time.sleep(2)
        a = self.ruf("ansicht_lesen", schritt="Zuordnung tit-2006: ansicht_lesen")
        ids = self.ids(a)
        rechte = self.element(a, "rechte")
        self.pruefe("Zuordnung: Recht pflegen", rechte and rechte.get("text") == "pflegen", str(rechte))
        self.pruefe("Zuordnung: Status, Belege, Kandidaten", {"zuordnung", "beleg:0", "kandidat:0", "kandidat:1"} <= set(ids), str(ids)[:400])
        getrennt = [i for i in ids if i.startswith("gleiche_getrennt:")]
        self.pruefe("Zuordnung: gleiche Filme tit-2006/tit-2008", getrennt, str(ids)[:400])
        if getrennt:
            a = self.ansicht(aktivieren=getrennt[0])
            time.sleep(1.5)
            a = self.ruf("ansicht_lesen", schritt="nach getrennt: ansicht_lesen")
            self.pruefe("Getrennt: Gruppe weg", not any(i.startswith("gleiche:") for i in self.ids(a)), str(self.ids(a))[:300])
        a = self.ansicht(aktivieren="kandidat:0")
        time.sleep(1.5)
        a = self.ruf("ansicht_lesen", schritt="nach Kandidat: ansicht_lesen")
        k0 = self.element(a, "kandidat:0")
        self.pruefe("Kandidat 0 gewaehlt (✓)", k0 and "✓" in k0.get("text", ""), "%s / hinweis %s" % (k0, a.get("hinweis")))
        if "zuordnung_bestaetigen" in self.ids(a):
            self.ansicht(aktivieren="zuordnung_bestaetigen")
            time.sleep(1.5)
            a = self.ruf("ansicht_lesen", schritt="nach Bestaetigen: ansicht_lesen")
        z = self.element(a, "zuordnung")
        self.pruefe("Zuordnung bestaetigt", z and "bestätigt" in z.get("text", "").lower() + " " or z and "bestaetigt" in z.get("text", "").lower(),
                    "%s / hinweis %s" % (z, a.get("hinweis")))
        self.zuordnung_weg()

        # --- Wiedergabe aus der Detailseite (Folge mit Weiterschauen)
        self.ansicht(bildschirm="mediathek")
        a = self.ansicht(titel_id="tit-2102")
        w = [i for i in self.ids(a) if i.startswith("weiter:")]
        self.pruefe("Detail tit-2102: Weiterschauen ab", w, str(self.ids(a))[:300])
        a = self.ansicht(aktivieren="abspielen:dat-2102")
        time.sleep(2)
        z = r("zustand_lesen")
        self.pruefe("Wiedergabe: spielt", z and z.get("status") in ("spielt", "laedt", "puffert"), str(z)[:300])
        sp = r("spuren_auflisten")
        r("tonspur_waehlen", {"sprache": "en"})
        z = r("zustand_lesen", schritt="zustand nach tonspur")
        audio = [x for x in (sp or {}).get("spuren", []) if x.get("art") == "audio" and x.get("nummer") == (z or {}).get("audio_spur")]
        self.pruefe("Ton englisch", audio and str(audio[0].get("sprache", "")).startswith("en"),
                    "audio_spur %s: %s" % ((z or {}).get("audio_spur"), audio))
        ut = [x for x in (sp or {}).get("spuren", []) if x.get("art") == "untertitel"]
        self.pruefe("Medium hat Untertitel", ut, "keine Untertitelspur")
        if ut:
            r("untertitel_waehlen", {"spur": ut[0]["nummer"]}, schritt="untertitel_waehlen spur")
            z = r("zustand_lesen", schritt="zustand nach untertitel")
            self.pruefe("Untertitel gewaehlt", z and z.get("untertitel_spur") == ut[0]["nummer"], str(z)[:200])
        r("untertitel_waehlen", {"aus": True}, schritt="untertitel_waehlen aus")
        r("kapitel_auflisten")
        r("wiedergabe_steuern", {"befehl": "kapitel", "kapitel": 2}, schritt="wiedergabe_steuern kapitel 2")
        r("wiedergabe_steuern", {"befehl": "pause"}, schritt="wiedergabe_steuern pause")
        r("wiedergabe_steuern", {"befehl": "relativ", "sekunden": -2}, schritt="wiedergabe_steuern relativ")
        r("wiedergabe_steuern", {"befehl": "springen", "position": 3}, schritt="wiedergabe_steuern springen")
        r("wiedergabe_steuern", {"befehl": "lautstaerke", "wert": 0.5}, schritt="wiedergabe_steuern lautstaerke")
        r("wiedergabe_steuern", {"befehl": "weiter"}, schritt="wiedergabe_steuern weiter")
        r("wiedergabe_geschwindigkeit", {"rate": 1.5})
        r("wiedergabe_geschwindigkeit", {"rate": 1.0}, schritt="wiedergabe_geschwindigkeit 1.0")
        r("warteschlange_lesen")
        r("diagnose_lesen")
        h = r("diagnose_anzeige_setzen", {"an": True})
        self.pruefe("HUD: an mit Zahlen", h and h.get("an") is True and "ausgabe_hz_gemessen" in (h.get("werte") or {}), str(h)[:300])
        h = r("diagnose_anzeige_setzen", {"an": False}, schritt="diagnose_anzeige_setzen aus")
        self.pruefe("HUD: aus", h and h.get("an") is False, str(h)[:200])
        # Bildraender pruefen (Befund Apple TV 15): an, Raender wie geometrie, nichts abgeschnitten; verkleinert bleibt
        # alles im Fenster, vergroessert wird abgeschnitten; zuruecksetzen und aus legt die Ebene zurueck ins Fenster
        b = r("bildraender_lesen")
        self.pruefe("Bildraender: aus, Versatz 0, Groesse 100", b and b.get("aktiv") is False and b.get("groesse") == 100, str(b)[:200])
        b = r("bildraender_setzen", {"aktiv": True})
        self.pruefe("Bildraender: an, nichts abgeschnitten", b and b.get("aktiv") is True and b.get("nichts_abgeschnitten") is True
                    and "raender" in b and "video" in b, str(b)[:300])
        b = r("bildraender_setzen", {"groesse": 90, "versatz_x": 20}, schritt="bildraender_setzen kleiner")
        self.pruefe("Bildraender: 90 %, verschoben, nichts abgeschnitten, Raender ungleich",
                    b and b.get("groesse") == 90 and b.get("nichts_abgeschnitten") is True
                    and (b.get("raender") or {}).get("links", 0) > (b.get("raender") or {}).get("rechts", 0), str(b)[:300])
        b = r("bildraender_setzen", {"groesse": 110}, schritt="bildraender_setzen groesser")
        self.pruefe("Bildraender: 110 % schneidet ab", b and b.get("nichts_abgeschnitten") is False, str(b)[:300])
        # Overscan-Ausgleich je Geraet (Auftrag Engine 36): gespeichert gilt er auch nach dem Ausschalten, Ungespeichertes
        # verwirft das Ausschalten, zuruecksetzen loescht ihn (am Ende immer zurueck, der Simulator behaelt ihn sonst)
        b = r("bildraender_setzen", {"groesse": 95, "versatz_x": 0, "speichern": True}, schritt="bildraender_setzen speichern")
        self.pruefe("Bildraender: 95 % gespeichert", b and b.get("ausgleich_gespeichert") is True and b.get("ungespeichert") is False
                    and (b.get("gespeichert") or {}).get("groesse") == 95, str(b)[:300])
        b = r("bildraender_setzen", {"groesse": 120, "aktiv": False}, schritt="bildraender_setzen aus mit Ausgleich")
        w = (b or {}).get("wirksam") or {}
        self.pruefe("Bildraender: aus, Ungespeichertes verworfen, gespeicherter Ausgleich wirkt",
                    b and b.get("aktiv") is False and b.get("groesse") == 95 and w.get("groesse") == 95
                    and b.get("nichts_abgeschnitten") is True and (b.get("raender") or {}).get("links", 0) > 0, str(b)[:300])
        g = (r("diagnose_lesen", schritt="diagnose_lesen mit Ausgleich") or {}).get("geometrie") or {}
        self.pruefe("Bildraender: diagnose_lesen.geometrie nennt den Ausgleich", (g.get("bild_ausgleich") or {}).get("groesse") == 95, str(g)[:300])
        b = r("bildraender_setzen", {"zuruecksetzen": True, "aktiv": False}, schritt="bildraender_setzen aus")
        self.pruefe("Bildraender: aus und zurueck", b and b.get("aktiv") is False and b.get("groesse") == 100
                    and b.get("ausgleich_gespeichert") is False
                    and b.get("nichts_abgeschnitten") is True, str(b)[:300])
        # Kanal (seit Cinevia 1.0 nichts fest eingebaut): lesen, je Geraet einen Testwert setzen und zuruecksetzen;
        # der Demo-Server hat keinen Kanal, server_bestaetigen endet mit 409 oder 403
        k = r("aktualisierung_kanal_lesen")
        self.pruefe("Kanal: keine eingebaute Vorgabe",
                    k and k.get("vorgabe") is None and k.get("fingerabdruck_fest") is None
                    and k.get("fingerabdruck_quelle") in ("fehlt", "gesetzt"), str(k)[:300])
        test_fp = base64.b64encode(bytes([7]) * 32).decode()
        k = r("aktualisierung_kanal_setzen", {"fingerabdruck": test_fp}, schritt="aktualisierung_kanal_setzen Testwert")
        self.pruefe("Kanal: Fingerabdruck je Geraet gesetzt", k and k.get("fingerabdruck") == test_fp
                    and k.get("fingerabdruck_quelle") == "gesetzt", str(k)[:300])
        # 409 (Server ohne Kanal) oder 403 (Zugang der App ohne Recht verwalten, je nach Stand des Laufs): abgelehnt, nichts abgelegt
        r("aktualisierung_kanal_setzen", {"server_bestaetigen": True}, erwartet=(403, 409),
          schritt="aktualisierung_kanal_setzen server_bestaetigen abgelehnt (409/403)")
        k = r("aktualisierung_kanal_setzen", {"zuruecksetzen": True}, schritt="aktualisierung_kanal_setzen zuruecksetzen")
        self.pruefe("Kanal: Fingerabdruck entfernt", k and k.get("fingerabdruck_quelle") == "fehlt"
                    and k.get("fingerabdruck") is None, str(k)[:300])
        # Diagnose-Export: im Simulator ohne pfad (Inhalt in der Antwort), mit den Teilen fuer Geraetelaeufe
        e = r("diagnose_exportieren", {})
        inhalt = (e or {}).get("inhalt") or {}
        self.pruefe("Diagnose-Export: eine Datei mit Ruckel-Protokoll, Kadenz, Hoertest, Feedback-Anhang",
                    all(k in inhalt for k in ("ruckeln", "kadenz", "hoertest", "feedback_anhang", "app", "diagnose"))
                    and str((e or {}).get("datei_name", "")).startswith("cinevia-diagnose-"), str(e)[:200])
        g = r("glaettung_lesen")
        # Automatik (Auftrag Engine 18): Standard automatisch, Wuensche mit automatisch, Probe im Simulator ohne Prozessor
        self.pruefe("Glaettung: Wunsch automatisch, Wahl mit Grund und Probe",
                    (g or {}).get("modus") == "automatisch" and (g or {}).get("automatisch") is True and bool((g or {}).get("grund"))
                    and isinstance((g or {}).get("probe"), list), str(g)[:200])
        g = r("glaettung_setzen", {"modus": "aus"})
        self.pruefe("Glaettung: aus gesetzt", (g or {}).get("modus") == "aus", str(g)[:200])
        g = r("glaettung_setzen", {"modus": "automatisch"}, schritt="glaettung_setzen automatisch (zurueck)")
        self.pruefe("Glaettung: wieder automatisch", (g or {}).get("modus") == "automatisch", str(g)[:200])
        # A/B-Vergleich (Auftrag Engine 27, Punkt 3): im Simulator ohne Prozessor laeuft kein Wandler, dann 409
        # nicht_moeglich mit Einblendungstext; mit Wandler zweimal umschalten, damit der Zustand wieder an ist
        v = r("glaettung_umschalten", {}, erwartet=(200, 409), schritt="glaettung_umschalten (A/B)")
        vf = (v or {}).get("fehler") or (v or {}).get("error") or {}
        code = vf.get("code") if isinstance(vf, dict) else vf
        if isinstance(v, dict) and "aus" in v:
            self.pruefe("A/B: aus, mit Einblendung", v.get("aus") is True and bool(v.get("einblendung")), str(v)[:200])
            v = r("glaettung_umschalten", {}, schritt="glaettung_umschalten (zurueck)")
            self.pruefe("A/B: wieder an", (v or {}).get("aus") is False, str(v)[:200])
        else:
            self.pruefe("A/B: ohne Wandler nicht_moeglich", any(k in str(code or v) for k in ("nicht_moeglich", "Glättung läuft nicht")), str(v)[:200])
        # Winkel: das Demo-Medium hat einen (Lesen 200, Waehlen 409 keine_winkel; Winkel-Medien pruefen die UI-Tests
        # WinkelTests und werkzeuge/mac-alltag-pruefen.py)
        w = r("winkel_waehlen", {}, schritt="winkel_waehlen lesen")
        self.pruefe("Winkel: einer, Winkel 1", w and w.get("winkel") == 1 and w.get("winkel_anzahl") == 1, str(w))
        r("winkel_waehlen", {"winkel": 2}, erwartet=(409,), schritt="winkel_waehlen 2 (409 keine_winkel)")
        # Tasten wie am Mac und mit Tastatur am iPad: i zweimal (HUD an und aus), hoch (Lautstaerke)
        t1 = r("taste_druecken", {"taste": "i"}, schritt="taste_druecken i")
        t2 = r("taste_druecken", {"taste": "i"}, schritt="taste_druecken i (zurueck)")
        self.pruefe("Taste i schaltet das HUD", t1 and t2 and t1.get("hud") != t2.get("hud"), "%s / %s" % (t1, t2))
        t = r("taste_druecken", {"taste": "hoch"}, schritt="taste_druecken hoch")
        self.pruefe("Taste hoch: Lautstaerke", t and "lautstaerke" in t, str(t))
        r("taste_druecken", {"taste": "x"}, erwartet=(400,), schritt="taste_druecken unbekannt (400)")
        a = self.ansicht(einblenden=["spuren"])
        self.pruefe("Einblenden spuren", "spuren" in (a.get("eingeblendet") or []), str(a.get("eingeblendet")))
        # --- Versatz (je Fassung gemerkt)
        r("wiedergabe_versatz_lesen")
        v = r("wiedergabe_versatz_setzen", {"ton_ms": 120, "untertitel_ms": -300})
        self.pruefe("Versatz gesetzt und gemerkt", v and v.get("ton_ms") == 120 and v.get("untertitel_ms") == -300 and v.get("gespeichert"),
                    str(v))
        r("wiedergabe_versatz_setzen", {"ton_ms": 9000}, erwartet=(400,), schritt="wiedergabe_versatz_setzen ausserhalb (400)")
        a = self.ansicht(aktivieren="versatz:ton+10")
        v = r("wiedergabe_versatz_lesen", schritt="versatz nach versatz:ton+10")
        self.pruefe("Versatz ueber die Ansicht +10 ms", v and v.get("ton_ms") == 130, str(v))
        self.pruefe("Versatz in der Bedienung", self.element(a, "versatz") is not None, str(self.ids(a))[:300])
        self.ansicht(ausblenden=["spuren"])
        # Am Server (PUT /dateien/{id}/versatz eine halbe Sekunde nach der letzten Aenderung)
        time.sleep(1.2)
        v = r("wiedergabe_versatz_lesen", schritt="versatz am Server?")
        self.pruefe("Versatz am Server (am_server)", v and v.get("am_server") is True, str(v))
        st, sv = self.demo("GET", "/dateien/dat-2102/versatz")
        self.pruefe("Demo-Server hat den Versatz", st == 200 and sv and sv.get("ton_ms") == 130 and sv.get("untertitel_ms") == -300, "%s %s" % (st, sv))
        b = r("bildschirmfoto", {"max_breite": 400})
        self.pruefe("Bildschirmfoto PNG", b and b.get("bytes", 0) > 1000, str(b))
        b = r("ansicht_bild", {"max_breite": 300, "max_hoehe": 300})
        breite, hoehe = (b or {}).get("png") or (0, 0)
        self.pruefe("ansicht_bild: PNG hoechstens 300x300", b and b.get("typ") == "image/png" and 0 < breite <= 300 and 0 < hoehe <= 300,
                    "%sx%s %s" % (breite, hoehe, {k: v for k, v in (b or {}).items() if k != "png"}))
        self.pruefe("ansicht_bild: Link zur Wiedergabe", b and (b.get("link") or "").startswith(self.schema + "://abspielen/tit-2102"),
                    str((b or {}).get("link")))
        self.pruefe("ansicht_bild: Bildschirm wiedergabe", b and b.get("bildschirm") == "wiedergabe", str((b or {}).get("bildschirm")))
        # --- Untertitel-Darstellung (Wiedergabe > Einstellung > System)
        d = r("untertitel_darstellung_lesen")
        self.pruefe("Darstellung: Systemwerte", d and (d.get("system") or {}).get("farbe", "").startswith("#"), str(d)[:200])
        d = r("untertitel_darstellung_setzen", {"farbe": "gelb", "position": "oben"}, schritt="untertitel_darstellung_setzen (Wiedergabe)")
        self.pruefe("Darstellung nur fuer die Wiedergabe", d and d["wirksam"].get("farbe") == "#FFE600" and d["quelle"].get("farbe") == "wiedergabe",
                    str(d)[:300])
        d = r("untertitel_darstellung_setzen", {"groesse": 1.5, "dauerhaft": True}, schritt="untertitel_darstellung_setzen (dauerhaft)")
        self.pruefe("Darstellung als Einstellung", d and d["einstellung"].get("groesse") == 1.5, str(d)[:300])
        r("untertitel_darstellung_setzen", {"hintergrund": "bunt"}, erwartet=(400,), schritt="untertitel_darstellung_setzen falsch (400)")
        a = self.ansicht(einblenden=["spuren"], aktivieren="untertitel:groesse+")
        d = r("untertitel_darstellung_lesen", schritt="Darstellung nach untertitel:groesse+")
        self.pruefe("Ansicht: Untertitel groesser (1,6)", d and abs(d["wirksam"].get("groesse", 0) - 1.6) < 0.01, str(d)[:300])
        self.ansicht(aktivieren="untertitel:standard")
        self.ansicht(ausblenden=["spuren"])
        r("einstellungen_setzen", {"name": "app.untertitel_farbe", "wert": "cyan"}, schritt="einstellungen_setzen app.untertitel_farbe")
        d = r("untertitel_darstellung_lesen", schritt="Darstellung nach einstellungen_setzen")
        self.pruefe("Einstellung und Ansicht: Wiedergabe-Ebene leer, Farbe cyan", d and d["wirksam"].get("farbe") == "#00FFFF"
                    and not any(v == "wiedergabe" for v in d["quelle"].values()), str(d)[:300])
        r("untertitel_darstellung_setzen", {"groesse": "system", "farbe": "system", "dauerhaft": True}, schritt="Darstellung zuruecksetzen")
        # --- Geschwindigkeit, Kapitel und Schlummer
        r("wiedergabe_geschwindigkeit", {"rate": 0.5}, erwartet=(400,), schritt="wiedergabe_geschwindigkeit 0.5 (unter 0,75: 400)")
        a = self.ansicht(einblenden=["spuren"], aktivieren="geschwindigkeit:1.25")
        z = r("zustand_lesen", schritt="zustand nach geschwindigkeit:1.25")
        self.pruefe("Geschwindigkeit ueber die Ansicht", self.element(a, "geschwindigkeit") and "1,25" in self.element(a, "geschwindigkeit")["text"]
                    or "1.25" in str(self.element(a, "geschwindigkeit")), str(self.element(a, "geschwindigkeit")))
        r("wiedergabe_geschwindigkeit", {"rate": 1.0}, schritt="wiedergabe_geschwindigkeit zurueck auf 1")
        self.ansicht(ausblenden=["spuren"])
        a = self.ansicht(einblenden=["kapitel"])
        self.pruefe("Kapitelleiste eingeblendet", "kapitel" in (a.get("eingeblendet") or []) and "kapitel:1" in self.ids(a), str(a)[:300])
        self.ansicht(aktivieren="kapitel:1")
        self.ansicht(ausblenden=["kapitel"])
        s1 = r("schlummer_setzen", {"minuten": 30})
        self.pruefe("Schlummer 30 min", s1 and s1.get("aktiv") and 1790 < (s1.get("rest_s") or 0) <= 1800, str(s1))
        r("schlummer_lesen")
        r("schlummer_setzen", {"minuten": 5, "aus": True}, erwartet=(400,), schritt="schlummer_setzen zwei Angaben (400)")
        kap = (r("kapitel_auflisten", schritt="kapitel_auflisten fuer Schlummer") or {}).get("kapitel", [])
        k1 = kap[0] if kap else None
        ende = (k1 or {}).get("ende") or (kap[1]["start"] if len(kap) > 1 else None)
        if ende:
            r("wiedergabe_steuern", {"befehl": "springen", "position": max(0, ende - 2)}, schritt="springen kurz vor Kapitelende")
            r("wiedergabe_steuern", {"befehl": "weiter"}, schritt="weiter fuer Schlummer")
            s2 = r("schlummer_setzen", {"bis": "kapitelende"}, schritt="schlummer_setzen bis kapitelende")
            self.pruefe("Schlummer bis Kapitelende: Rest unter 3 s", s2 and (s2.get("rest_s") or 99) < 3, str(s2))
            time.sleep(4)
            z = r("zustand_lesen", schritt="zustand nach Schlummer")
            s3 = r("schlummer_lesen", schritt="schlummer_lesen nach Ausloesen")
            self.pruefe("Schlummer hat angehalten (Kapitelende)", z and z.get("status") == "pausiert" and abs((z.get("position") or 0) - ende) < 0.6
                        and s3 and not s3.get("aktiv"), "%s / %s / Ende %s" % (str(z)[:200], s3, ende))
            r("wiedergabe_steuern", {"befehl": "weiter"}, schritt="weiter nach Schlummer")
        else:
            self.pruefe("Medium hat Kapitel mit Ende", False, str(kap)[:200])
        r("schlummer_setzen", {"aus": True}, schritt="schlummer_setzen aus")
        # --- Bild-in-Bild. Der iOS-Simulator kann es nicht (isPictureInPictureSupported false): dann den Weg
        # "nicht unterstuetzt" pruefen; der echte Ablauf laeuft gegen die Mac-App (werkzeuge/bildimbild-pruefen.py)
        b = r("bild_im_bild_lesen")
        r("bild_im_bild_setzen", {}, erwartet=(400,), schritt="bild_im_bild_setzen leer (400)")
        a = self.ansicht()
        if b and b.get("unterstuetzt"):
            self.pruefe("Element bild_im_bild", self.element(a, "bild_im_bild") is not None, str(self.ids(a))[:300])
            b = r("bild_im_bild_setzen", {"an": True}, schritt="bild_im_bild_setzen an")
            self.pruefe("Bild-in-Bild an", b and b.get("aktiv"), str(b))
            b = r("bild_im_bild_setzen", {"an": False}, schritt="bild_im_bild_setzen aus")
            self.pruefe("Bild-in-Bild aus", b and not b.get("aktiv"), str(b))
        else:
            self.pruefe("Ohne Bild-in-Bild kein Element bild_im_bild", self.element(a, "bild_im_bild") is None, str(self.ids(a))[:300])
            r("bild_im_bild_setzen", {"an": True}, erwartet=(501,), schritt="bild_im_bild_setzen an (Simulator: 501 nicht_unterstuetzt)")
        # Gleiche Fassung neu starten: der Versatz kommt wieder (Server vor lokal), dann zuruecksetzen
        r("wiedergabe_starten", {"titel_id": "tit-2102", "datei_id": "dat-2102"}, schritt="wiedergabe_starten (gleiche Fassung)")
        v = r("wiedergabe_versatz_lesen", schritt="versatz nach Neustart")
        self.pruefe("Versatz je Fassung wieder da", v and v.get("ton_ms") == 130 and v.get("untertitel_ms") == -300, str(v))
        # Ein anderes Geraet stellt den Versatz am Server um: beim naechsten Start gilt der Wert des Servers
        st, sv = self.demo("PUT", "/dateien/dat-2102/versatz", {"ton_ms": 250, "untertitel_ms": 0})
        self.pruefe("Anderes Geraet setzt Versatz am Server", st == 200, "%s %s" % (st, sv))
        r("wiedergabe_starten", {"titel_id": "tit-2102", "datei_id": "dat-2102"}, schritt="wiedergabe_starten (Versatz vom Server)")
        v = r("wiedergabe_versatz_lesen", schritt="versatz vom Server")
        self.pruefe("Wert des Servers vor dem lokalen", v and v.get("ton_ms") == 250 and v.get("untertitel_ms") == 0 and v.get("am_server") is True, str(v))
        self.ansicht(einblenden=["spuren"])
        self.ansicht(aktivieren="versatz:null")
        v = r("wiedergabe_versatz_lesen", schritt="versatz nach versatz:null")
        self.pruefe("Versatz zurueckgesetzt", v and v.get("ton_ms") == 0 and not v.get("gespeichert"), str(v))
        time.sleep(1.2)
        st, sv = self.demo("GET", "/dateien/dat-2102/versatz")
        self.pruefe("Zuruecksetzen auch am Server", st == 200 and sv and sv.get("ton_ms") == 0 and sv.get("untertitel_ms") == 0, "%s %s" % (st, sv))
        # --- Naechste Folge (Engine-Sitzung 8): Hafenamt S01E01 -> Karte fuer S01E02, Abbrechen, ohne Karte 409
        r("einstellungen_setzen", {"name": "app.naechste_folge", "wert": True}, schritt="einstellungen_setzen app.naechste_folge an")
        r("wiedergabe_starten", {"titel_id": "tit-2101"}, schritt="wiedergabe_starten Hafenamt S01E01")
        time.sleep(2)
        n = r("naechste_folge_lesen")
        self.pruefe("naechste_folge_lesen: Kandidat S01E02", n and (n.get("kandidat") or {}).get("titel_id") == "tit-2102" and n.get("an") is True, str(n))
        r("naechste_folge_steuern", {"aktion": "jetzt"}, erwartet=(409,), schritt="naechste_folge_steuern ohne Karte (409)")
        r("naechste_folge_steuern", {"aktion": "spaeter"}, erwartet=(400,), schritt="naechste_folge_steuern falsche aktion (400)")
        z = r("zustand_lesen")
        r("wiedergabe_steuern", {"befehl": "springen", "position": max(0, (z or {}).get("dauer", 10) - 1)}, schritt="wiedergabe_steuern ans Ende")
        time.sleep(4)
        n = r("naechste_folge_lesen", schritt="naechste_folge_lesen am Ende")
        self.pruefe("am Ende: Karte S01E02 mit Restzeit", n and (n.get("karte") or {}).get("titel_id") == "tit-2102"
                    and 0 < (n.get("karte") or {}).get("rest_s", 0) <= 10, str(n))
        a = self.ruf("ansicht_lesen", schritt="Wiedergabe: Element naechste_folge")
        self.pruefe("Element naechste_folge mit Jetzt und Abbrechen", {"naechste_folge", "naechste_folge_jetzt", "naechste_folge_abbrechen"} <= set(self.ids(a)),
                    str(self.ids(a))[:300])
        n = r("naechste_folge_steuern", {"aktion": "abbrechen"}, schritt="naechste_folge_steuern abbrechen")
        self.pruefe("abgebrochen, Karte zu", n and n.get("abgebrochen") is True and n.get("karte") is None, str(n))
        r("wiedergabe_starten", {"titel_id": "tit-2103"}, schritt="wiedergabe_starten Hafenamt S01E03")
        time.sleep(2)
        n = r("naechste_folge_lesen", schritt="naechste_folge_lesen letzte der Staffel")
        self.pruefe("S01E03: letzte der Staffel, kein Kandidat", n and n.get("kandidat") is None and n.get("grund") == "letzte_der_staffel", str(n))
        r("wiedergabe_steuern", {"befehl": "stopp"}, schritt="wiedergabe_steuern stopp")
        r("einstellungen_setzen", {"name": "app.naechste_folge", "wert": False}, schritt="einstellungen_setzen app.naechste_folge wieder aus")

        r("wiedergabe_starten", {"titel_id": "tit-2201", "position": 30})
        z = r("zustand_lesen", schritt="zustand nach wiedergabe_starten")
        self.pruefe("wiedergabe_starten titel_id", z and z.get("titel_id") == "tit-2201", str(z)[:200])
        r("wiedergabe_steuern", {"befehl": "stopp"}, schritt="wiedergabe_steuern stopp")
        self.ansicht(bildschirm="zurueck")

        # --- Deep Links (wie Top Shelf und openurl)
        a = r("link_oeffnen", {"url": self.schema + "://titel/tit-2007"}, schritt="link_oeffnen titel")
        self.pruefe("Link titel: Detailseite", a and a.get("bildschirm") == "titel" and "abspielen:dat-2007" in self.ids(a), str(a)[:200])
        # Build 12: Rahmen in ansicht_lesen und fokus_bewegen (ein Schritt, ehrliche Antwort; unbekannte Richtung 400)
        v = r("ansicht_lesen", schritt="ansicht_lesen mit Rahmen (Detailseite)")
        self.pruefe("ansicht_lesen: fenster_breite und mindestens ein Element mit rahmen",
                    v and (v.get("fenster_breite") or 0) > 0 and any(e.get("rahmen") for e in v.get("elemente", [])),
                    "fenster_breite %s" % ((v or {}).get("fenster_breite"),))
        f = r("fokus_bewegen", {"richtung": "runter"}, schritt="fokus_bewegen runter")
        self.pruefe("fokus_bewegen: Antwort mit richtung, bewegt und weg", f and f.get("richtung") == "runter" and "bewegt" in f and f.get("weg"),
                    json.dumps(f, ensure_ascii=False)[:200])
        r("fokus_bewegen", {"richtung": "quer"}, erwartet=(400,), schritt="fokus_bewegen unbekannt (400)")
        b = r("ansicht_bild", {"max_breite": 200}, schritt="ansicht_bild auf der Detailseite")
        # Stufe B der Serverwahl: der Link nennt den Server (server=<server_id>)
        self.pruefe("ansicht_bild: Link zur Detailseite", b and re.fullmatch(re.escape(self.schema) + r"://titel/tit-2007\?server=srv-[\w-]+",
                                                                          b.get("link") or ""), str((b or {}).get("link")))
        a = r("link_oeffnen", {"url": self.schema + "://serie/ser-n-hafenamt-lindholm"}, schritt="link_oeffnen serie")
        self.pruefe("Link serie: Folgen", a and a.get("bildschirm") == "serie" and "folge:tit-2101" in self.ids(a), str(a)[:200])
        a = r("link_oeffnen", {"url": self.schema + "://abspielen/tit-2201?position=4"}, schritt="link_oeffnen abspielen")
        z = r("zustand_lesen", schritt="zustand nach link abspielen")
        self.pruefe("Link abspielen: tit-2201 ab 4 s", z and z.get("titel_id") == "tit-2201" and (z.get("position") or 0) >= 3.5,
                    str(z)[:200])
        r("link_oeffnen", {"url": "https://example.org/x"}, erwartet=(400,), schritt="link_oeffnen fremdes Schema (400)")
        a = r("link_oeffnen", {"url": self.schema + "://mediathek"}, schritt="link_oeffnen mediathek")
        self.pruefe("Link mediathek: Liste, Wiedergabe zu", a and a.get("bildschirm") == "mediathek", str(a)[:200])

        # --- Einstellungen
        a = self.ansicht(bildschirm="einstellungen")
        self.pruefe("Einstellungen: Bildschirm", a.get("bildschirm") == "einstellungen", str(a)[:200])
        e = r("einstellungen_lesen")
        alt = None
        for x in (e or {}).get("einstellungen", e if isinstance(e, list) else []):
            if x.get("name") == "app.spulschritt":
                alt = x.get("wert")
        r("einstellungen_setzen", {"name": "app.spulschritt", "wert": 15})
        if alt is not None:
            r("einstellungen_setzen", {"name": "app.spulschritt", "wert": alt}, schritt="einstellungen_setzen zuruecksetzen")
        r("einstellungen_setzen", {"name": "dienste.feedback", "wert": False}, erwartet=(409,), schritt="einstellungen_setzen dienste.* (409)")
        self.ansicht(bildschirm="zurueck")

        # --- Verwaltung
        zg = r("zugaenge_auflisten")
        r("protokoll_lesen", {"anzahl": 5})
        r("kopplung_lesen")
        r("zuletzt_leeren")
        eigene = None
        for x in (zg or {}).get("zugaenge", zg if isinstance(zg, list) else []):
            eigene = eigene or x.get("id")
        if eigene:
            r("zugang_rolle_setzen", {"id": eigene, "rolle": "verwalten"}, schritt="zugang_rolle_setzen (Start-Zugang, gleiche Rolle)")
        r("zugang_widerrufen", {"id": "gibt-es-nicht"}, erwartet=(404,), schritt="zugang_widerrufen (unbekannt, 404)")
        # Auftraege (video_umwandeln): der Beispielserver kennt /auftraege per REST (Server d6ea225), hat aber keine
        # DVD-Abbilder; Anlegen gibt sein 400 video_umwandeln_nur_dvd weiter (als 502 "Server: ..."), der Stapel lehnt jede
        # Folge ab. Den Weg mit DVD und Warteschlange pruefen die UI-Tests gegen werkzeuge/umwandeln-attrappe.py
        # (UmwandelnTests). Am Pi wird nichts angelegt.
        au = r("auftraege_lesen", {"titel_id": "tit-2005"})
        self.pruefe("auftraege_lesen: Stand da (Beispielserver mit /auftraege)",
                    isinstance(au, dict) and au.get("stand") == "da", str(au)[:200])
        r("auftrag_anlegen", {"titel_id": "tit-2005"}, erwartet=(400, 502), schritt="auftrag_anlegen (Beispielserver ohne DVD-Abbild)")
        # untertitel_erkennen am Beispielserver (Submodul 539b00f, demo-server.sh mit --umwandler-demo): tit-2001 hat die
        # Bildspuren 3 (VobSub ger) und 6 (PGS eng); der simulierte Umwandler erkennt in knapp 4 s und legt Spur 10001 ab.
        # Ohne spur prueft die App selbst; eine Textspur lehnt der Server mit dem Code spur_kein_bild ab.
        r("auftrag_anlegen", {"art": "untertitel_erkennen", "datei_id": "dat-2001"}, erwartet=(400,),
          schritt="auftrag_anlegen untertitel_erkennen ohne spur (400)")
        f = r("auftrag_anlegen", {"art": "untertitel_erkennen", "datei_id": "dat-2001", "spur": 4}, erwartet=(400, 502),
              schritt="auftrag_anlegen untertitel_erkennen Textspur 4 (Server lehnt ab)")
        # REST reicht die Meldung des Servers als detail_code/detail_werte weiter (der Server: feld_ungueltig mit der
        # Teilmeldung meldung_code spur_kein_bild); der MCP-Kern (Submodul) zeigt bei
        # Fehlern nur den Text, dort genuegt der deutsche Text des Servers
        if self.weg == "rest":
            self.pruefe("Erkennen Textspur: detail_code spur_kein_bild vom Server", isinstance(f, dict)
                        and (f.get("detail_code") == "spur_kein_bild" or (f.get("detail_werte") or {}).get("meldung_code") == "spur_kein_bild"),
                        str(f)[:300])
        else:
            self.pruefe("Erkennen Textspur: Text des Servers (kein Bilduntertitel)",
                        "kein Bilduntertitel" in json.dumps(f or {}, ensure_ascii=False), str(f)[:300])
        e1 = r("auftrag_anlegen", {"art": "untertitel_erkennen", "datei_id": "dat-2001", "spur": 3},
               schritt="auftrag_anlegen untertitel_erkennen Spur 3 (Beispielserver --umwandler-demo)") or {}
        e2 = r("auftrag_anlegen", {"art": "untertitel_erkennen", "datei_id": "dat-2001", "spur": 3},
               schritt="auftrag_anlegen untertitel_erkennen Spur 3 noch einmal (offen: derselbe)") or {}
        self.pruefe("Erkennen: zweites Anlegen liefert denselben Auftrag", e1.get("auftrag_id") and e1.get("auftrag_id") == e2.get("auftrag_id"),
                    "%s / %s" % (e1.get("auftrag_id"), e2.get("auftrag_id")))
        fertig = {}
        for _ in range(30):
            au = r("auftraege_lesen", {"titel_id": "tit-2001"}, schritt="auftraege_lesen tit-2001 (Erkennen laeuft)") or {}
            fertig = next((x for x in au.get("eintraege") or [] if x.get("auftrag_id") == e1.get("auftrag_id")), {})
            if fertig.get("status") in ("fertig", "fehler"):
                break
            time.sleep(0.5)
        self.pruefe("Erkennen fertig mit Code untertitel_erkannt und deutschem Text",
                    fertig.get("status") == "fertig" and fertig.get("meldung_code") == "untertitel_erkannt"
                    and "ocr.vtt" in (fertig.get("meldung") or ""), str(fertig)[:300])
        a = self.ansicht(titel_id="tit-2001")
        st = self.element(a, "erkennen_stand:dat-2001:3") or {}
        self.pruefe("Detail: erkannte Spur 10001 im Stand, Knopf fuer Spur 6 bleibt",
                    "erkannt 10001" in (st.get("details") or "") and self.element(a, "erkennen:dat-2001:6") is not None
                    and self.element(a, "erkennen:dat-2001:3") is None, str(st)[:300])
        r("auftrag_anlegen", {"art": "glaetten", "titel_id": "tit-2001"}, erwartet=(400,), schritt="auftrag_anlegen art glaetten (400)")
        st = r("auftraege_anlegen", {"serie_id": "ser-n-hafenamt-lindholm", "staffel": 1})
        self.pruefe("auftraege_anlegen: Stapel ohne DVDs legt nichts an, lehnt ab",
                    isinstance(st, dict) and st.get("neu") == 0 and len(st.get("abgelehnt") or []) > 0, str(st)[:200])
        r("auftraege_anlegen", {"staffel": 1}, erwartet=(400,), schritt="auftraege_anlegen staffel ohne serie_id (400)")
        uz = r("umzuwandeln_lesen")
        self.pruefe("umzuwandeln_lesen: Beispielserver ohne DVDs, anzahl 0",
                    isinstance(uz, dict) and uz.get("anzahl") == 0 and uz.get("titel") == [], str(uz)[:200])
        r("auftrag_abbrechen", {"auftrag_id": "gibt-es-nicht"}, erwartet=(404,), schritt="auftrag_abbrechen (unbekannt, 404)")
        # Wiederholen (Engine 11, Punkt 2): unbekannter Auftrag 404; den Weg mit fehlgeschlagenen Auftraegen pruefen die
        # UI-Tests gegen die Attrappe (testFehlgeschlageneWiederholen)
        r("auftrag_wiederholen", {"auftrag_id": "gibt-es-nicht"}, erwartet=(403, 404), schritt="auftrag_wiederholen (unbekannt, 404)")
        # Nicht verfuegbare Titel (Engine 11, Punkt 1): am Demo-Server ist alles da; Datei weg/wieder da prueft
        # werkzeuge/verfuegbarkeit-pruefen.py gegen die Attrappe
        nv = r("nicht_verfuegbar_lesen")
        self.pruefe("nicht_verfuegbar_lesen: Demo-Server ohne fehlende Dateien, anzahl 0",
                    isinstance(nv, dict) and nv.get("anzahl") == 0 and nv.get("eintraege") == [], str(nv)[:200])
        na = self.ansicht(bildschirm="nicht_abspielbar")
        self.pruefe("Bildschirm nicht_abspielbar: leer", na.get("bildschirm") == "nicht_abspielbar" and "nicht_abspielbar_leer" in self.ids(na),
                    str(self.ids(na))[:200])
        self.ansicht(bildschirm="mediathek")
        # Alle DVDs einreihen, Uebersicht und Einstellungen des Umwandlers (Engine 10, Schritte 2 und 3): Vorschau und
        # Anlegen legen ohne DVDs nichts an; die Einstellung wird auf ihren eigenen Wert gesetzt (Demo-Server im Speicher)
        ev = r("dvds_einreihen")
        self.pruefe("dvds_einreihen: Vorschau (probe), Beispielserver ohne DVDs, neu 0",
                    isinstance(ev, dict) and ev.get("probe") is True and ev.get("neu") == 0, str(ev)[:200])
        ea = r("dvds_einreihen", {"probe": False})
        self.pruefe("dvds_einreihen probe false: nichts angelegt", isinstance(ea, dict) and ea.get("neu") == 0, str(ea)[:200])
        ue = r("auftraege_uebersicht")
        self.pruefe("auftraege_uebersicht: Zaehler da", isinstance(ue, dict) and len(ue) > 0, str(ue)[:200])
        # Lesen und Setzen brauchen das Recht verwalten; der hier gekoppelte Zugang hat es nicht (403 kein_zugriff, die App
        # zeigt dann nur die Werte aus der Uebersicht). Mit verwalten: auf den eigenen Wert setzen.
        ue_e = r("umwandler_einstellungen_lesen", erwartet=(200, 403), schritt="umwandler_einstellungen_lesen (ohne verwalten 403)")
        reihenfolge = ue_e.get("umwandlung_reihenfolge") if isinstance(ue_e, dict) else None
        ue_s = r("umwandler_einstellungen_setzen", {"umwandlung_reihenfolge": reihenfolge or "weiterschauen"}, erwartet=(200, 403),
                 schritt="umwandler_einstellungen_setzen (eigener Wert; ohne verwalten 403)")
        if reihenfolge:
            self.pruefe("umwandler_einstellungen_setzen: gleicher Wert zurueck",
                        isinstance(ue_s, dict) and ue_s.get("umwandlung_reihenfolge") == reihenfolge, str(ue_s)[:200])
        # Server weg und wieder da, Server-Seite, Serverwahl (Engine 12): hier nur verbunden; Ausfall und Rueckkehr prueft
        # werkzeuge/verbindung-pruefen.py gegen die verbindung-attrappe
        vb = r("verbindung_lesen", {"pruefen": True})
        self.pruefe("verbindung_lesen pruefen: verbunden", isinstance(vb, dict) and vb.get("zustand") == "verbunden", str(vb)[:200])
        self.pruefe("verbindung_lesen: Probe /gesundheit (Demo-Server ab Protokoll 1.0.0-rc.1)", isinstance(vb, dict)
                    and vb.get("probe") == "/gesundheit" and vb.get("probenweg") == "gesundheit", str(vb)[:300])
        sv = r("server_lesen")
        self.pruefe("server_lesen: stand da, ampel, app_version",
                    isinstance(sv, dict) and sv.get("stand") == "da" and sv.get("ampel") in ("ruhig", "belastet", "ueberlastet", "unbekannt")
                    and sv.get("app_version"), str(sv)[:200])
        ql = r("quellen_lesen", {"vorschau": True})
        self.pruefe("quellen_lesen vorschau: stand da, eintraege", isinstance(ql, dict) and ql.get("stand") == "da"
                    and isinstance(ql.get("eintraege"), list), str(ql)[:200])
        # Befunde je Quelle (Engine 23): nur lesen; unbekannte Quelle 404, sonst 200 (verwalten) oder 403 (ohne)
        r("quelle_befunde_lesen", {"quelle": "qu-gibt-es-nicht"}, erwartet=(404,), schritt="quelle_befunde_lesen (unbekannt, 404)")
        qid = next((e.get("id") for e in (ql.get("eintraege") or []) if isinstance(e, dict) and e.get("id")), None) \
            if isinstance(ql, dict) else None
        if qid:
            r("quelle_befunde_lesen", {"quelle": qid}, erwartet=(200, 403), schritt="quelle_befunde_lesen (200 oder 403)")
        # Selbstaktualisierung (Engine 19): der Beispielserver hat keinen Kanal; der Demo-Zugang hat kein verwalten
        sa = r("server_aktualisierung_lesen", {"jetzt": True})
        self.pruefe("server_aktualisierung_lesen: stand da (Kanal aus) oder kein_zugriff, darf_einspielen",
                    isinstance(sa, dict) and sa.get("stand") in ("da", "kein_zugriff") and "darf_einspielen" in sa
                    and (sa.get("stand") != "da" or (sa.get("kanal") is None and sa.get("zustand") == "keine")), str(sa)[:300])
        self.pruefe("server_lesen: aktualisierung als Block", isinstance(sv, dict) and isinstance(sv.get("aktualisierung"), dict),
                    str(sv.get("aktualisierung") if isinstance(sv, dict) else sv)[:200])
        r("server_aktualisierung_einspielen", {}, erwartet=(400, 422), schritt="server_aktualisierung_einspielen ohne version (422)")
        r("server_aktualisierung_einspielen", {"version": "9.9.9"}, erwartet=(403, 409),
          schritt="server_aktualisierung_einspielen (ohne verwalten 403, Beispielserver ohne Kanal 409)")
        r("sicherung_einstellen", {}, erwartet=(400, 422), schritt="sicherung_einstellen ohne uhrzeit (422)")
        r("sicherung_einstellen", {"aus": True}, erwartet=(200, 403), schritt="sicherung_einstellen aus (ohne verwalten 403)")
        r("server_umschalten", {"adresse": "http://127.0.0.1:1"}, erwartet=(404,), schritt="server_umschalten (kein weiterer Server, 404)")
        # Serverwahl: Entfernen nur als Vorschau (eingetragener Server), unbekannte Kennung 404, Ausfuehren ueber die
        # Ansicht 409; Bildschirm server_wahl mit dem eingetragenen
        ev = r("server_entfernen", {}, schritt="server_entfernen (Vorschau, eingetragener Server)")
        self.pruefe("server_entfernen: Vorschau mit Text, aendert nichts", isinstance(ev, dict) and ev.get("text")
                    and ev.get("aktiv") is True, str(ev)[:200])
        r("server_entfernen", {"kennung": "srv-gibt-es-nicht"}, erwartet=(404,), schritt="server_entfernen (unbekannt, 404)")
        sw = self.ansicht(bildschirm="server_wahl")
        zeile = next((i for i in self.ids(sw) if i.startswith("server_entfernen:")), None)
        self.pruefe("Bildschirm server_wahl: Server mit Entfernen", sw.get("bildschirm") == "server_wahl" and zeile, str(self.ids(sw))[:200])
        if zeile:
            self.ruf("ansicht_navigieren", {"aktivieren": zeile}, erwartet=(409,), schritt="aktivieren server_entfernen (409, nur am Bildschirm)")
        self.ansicht(bildschirm="mediathek")
        ss = self.ansicht(bildschirm="server_stand")
        self.pruefe("Bildschirm server_stand: Version und Sicherung", ss.get("bildschirm") == "server_stand"
                    and "server_version" in self.ids(ss) and "app_version" in self.ids(ss), str(self.ids(ss))[:200])
        ei = self.ansicht(bildschirm="einstellungen")
        self.pruefe("Einstellungen: Ueber mit App- und Serverversion", "ueber_app_version" in self.ids(ei)
                    and "ueber_server_version" in self.ids(ei), str(self.ids(ei))[:300])
        self.ansicht(bildschirm="mediathek")
        # Fernbedienung koppeln: Anfrage, Status, falscher Code, Abbruch (nur REST, vor dem Token)
        p = r("pairingAnfragen", {"geraet_art": "skript", "geraet_name": "Vollstaendigkeit", "plattform": "python"})
        pid = (p or {}).get("id") if isinstance(p, dict) else None
        if pid:
            r("pairingStatus", {"pairing_id": pid})
            r("pairingBestaetigen", {"pairing_id": pid, "code": "000000"}, erwartet=(400, 410))
        r("kopplung_abbrechen", erwartet=(200, 204, 404))

        # --- Trennen und Token erneuern (zuletzt)
        r("server_trennen")
        a = self.ruf("ansicht_lesen", schritt="nach server_trennen: ansicht_lesen")
        t = r("token_erneuern")
        neu = (t or {}).get("token") if isinstance(t, dict) else None
        self.pruefe("token_erneuern liefert ein Token", neu, str(t)[:100] if t else "-")


def demo_neu(port):
    subprocess.run([os.path.join(HIER, "demo-server.sh"), "--hintergrund"], check=True,
                   env=dict(os.environ, DEMO_PORT=str(port)), stdout=subprocess.DEVNULL)


def app_neu(geraet, port, token):
    subprocess.run(["xcrun", "simctl", "terminate", geraet, BUNDLE], stderr=subprocess.DEVNULL)
    subprocess.run(["xcrun", "simctl", "launch", geraet, BUNDLE, "-ohne-server", "-steuerung-port", str(port),
                    "-steuerung-token", token, "-AppleLanguages", "(de)"], check=True, stdout=subprocess.DEVNULL)
    for _ in range(60):
        try:
            urllib.request.urlopen("http://127.0.0.1:%d/api/v1/gesundheit" % port, timeout=2)
            return
        except Exception:
            time.sleep(0.5)
    raise Fehler("App antwortet nicht auf Port %d" % port)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--wege", default="rest,mcp")
    p.add_argument("--geraet", default="iPhone 18 Pro Max")
    p.add_argument("--port", type=int, default=47891)
    p.add_argument("--token", default="vollstaendig")
    p.add_argument("--demo-port", type=int, default=int(os.environ.get("DEMO_PORT", 8799)))
    p.add_argument("--ohne-start", action="store_true", help="App und Demo-Server laufen schon")
    p.add_argument("--app", help="Adresse der App (Standard http://127.0.0.1:<port>)")
    p.add_argument("--bericht", help="Markdown-Bericht hierhin")
    a = p.parse_args()
    adresse = a.app or "http://127.0.0.1:%d" % a.port
    demo = "http://127.0.0.1:%d" % a.demo_port
    log = os.path.join(WURZEL, "build", "demo", "server.log")

    alle, werkzeuge_mcp, routen = [], set(), {}
    for weg in a.wege.split(","):
        if not a.ohne_start:
            demo_neu(a.demo_port)
            app_neu(a.geraet, a.port, a.token)
            time.sleep(2)
        app = App(adresse, a.token)
        routen = app.lade_routen()
        werkzeuge_mcp |= set(app.mcp_start())
        lauf = Lauf(app, weg, log)
        try:
            lauf.ablauf(demo)
        except Exception as e:
            lauf.ergebnisse.append([weg, "Abbruch", "-", False, "%s: %s" % (type(e).__name__, e)])
        alle += lauf.ergebnisse
        n_fehl = sum(1 for x in lauf.ergebnisse if not x[3])
        print("== %s: %d Schritte, %d Fehler" % (weg, len(lauf.ergebnisse), n_fehl))
        for x in lauf.ergebnisse:
            if not x[3]:
                print("   FEHLER %-40s %s" % (x[1][:40], x[4]))

    # Abdeckung je Werkzeug
    namen = sorted(set(routen) | werkzeuge_mcp)
    zeilen, luecken = [], []
    for n in namen:
        rest = [x for x in alle if x[2] == n and x[0] == "rest"]
        mcp = [x for x in alle if x[2] == n and x[0] == "mcp"]
        def zelle(l, gibt):
            if not gibt:
                return "–"
            if not l:
                return "LUECKE"
            return "ok (%d)" % len(l) if all(x[3] for x in l) else "FEHLER"
        zr = zelle(rest, n in routen)
        zm = zelle(mcp, n in werkzeuge_mcp) if n not in NUR_REST else "– (%s)" % NUR_REST[n]
        if "rest" not in a.wege:
            zr = zr if zr != "LUECKE" else "–"
        if "mcp" not in a.wege:
            zm = zm if zm != "LUECKE" else "–"
        if "LUECKE" in (zr, zm):
            luecken.append(n)
        zeilen.append("| `%s` | %s | %s |" % (n, zr, zm))
    pruef = [x for x in alle if x[2] == "-"]
    text = ["| Werkzeug | REST | MCP |", "|---|---|---|"] + zeilen
    text += ["", "Pruefungen: %d, davon %d ok." % (len(pruef), sum(1 for x in pruef if x[3]))]
    fehler = [x for x in alle if not x[3]]
    if fehler:
        text += ["", "| Weg | Schritt | Befund |", "|---|---|---|"]
        text += ["| %s | %s | %s |" % (x[0], x[1].replace("|", "/"), x[4].replace("|", "/")[:200]) for x in fehler]
    print("\n".join(text))
    if a.bericht:
        os.makedirs(os.path.dirname(os.path.abspath(a.bericht)), exist_ok=True)
        open(a.bericht, "w").write("\n".join(text) + "\n")
    print("\n%d Werkzeuge, %d Luecken, %d Fehler" % (len(namen), len(luecken), len(fehler)))
    sys.exit(0 if not luecken and not fehler else 1)


if __name__ == "__main__":
    main()
