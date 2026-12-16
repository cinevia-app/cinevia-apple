#!/usr/bin/env python3
"""Attrappe vor dem Demo-Server: Bilduntertitel (`format=bilder`), Quelleninhalt und "Jetzt einlesen" (Server 0.2.0).

Der Beispielserver (FilmhortMCP) kennt die Erweiterung `untertitel_bilder`, `GET /quellen/{id}/inhalt` und
`POST /quellen/{id}/scannen` nicht. Die Attrappe bildet nach, was der echte Server ab Server-Sitzung 26 (cc8f6a3) tut,
und reicht alles andere an den Demo-Server weiter (auch Videos mit Range):

- `GET /server`: `erweiterungen` mit `untertitel_bilder`.
- `GET /dateien/{id}/untertitel` (jede Datei): Spur 3 VobSub `ger` und Spur 4 PGS `eng` (erzwungen), beide mit
  `angeboten: [bilder, roh]`; mit --ohne-angebot ohne `bilder` (wie ein Server vor 0.2.0 oder DVD-Abbilder heute).
- `GET /dateien/{id}/untertitel/{3|4}?format=bilder`: Zeitplan, alle 2 s ein Eintrag (0,3 bis 1,7 s), 600 s lang
  (mit `--wird-gelesen N` die ersten N Abrufe `503 untertitel_wird_gelesen` mit `prozent` und `Retry-After: 2`),
  VobSub 720x576, PGS 1920x1080 mit jedem fuenften Eintrag `erzwungen`. Ohne `format=bilder` 406.
- `GET /dateien/{id}/untertitel/{spur}/bilder/{nummer}`: PNG mit Transparenz und der Nummer als Text ("Untertitel 12"),
  Groesse wie im Zeitplan; unbekannte Nummer 404 `untertitelbild_unbekannt`. --verzoegerung MS haelt jedes Bild auf
  (Pi nachbilden). Zaehlt Anfragen und wie viele gleichzeitig liefen.
- `GET /quellen/{id}/inhalt` (Recht `verwalten`, --ohne-verwalten 403): 51 Dateien nach `pfad` sortiert (Filme mit
  Sidecar, ohne Sidecar, Serien-Abbilder, drei verwaiste Sidecars mit `verfuegbar_grund abbild_fehlt`, eine Datei ohne
  Titel), Filter `pfad`, `medienart`, `sidecar`, Seiten mit `limit` (Standard 50) und `nach` (`s50`).
- `POST /quellen/{id}/scannen` (Recht `pflegen`, --ohne-pflegen 403): 202 mit Auftrag `art scan`, `Location`; er
  wartet einen Schritt (`scan_wartet`), laeuft drei (`scan_liest`, `fortschritt`), dann `fertig` mit `scan_fertig`
  (Werte `gesamt` 63, `neu` 2 …). Laeuft schon einer: 409 `scan_laeuft` / `scan_laeuft_schon` mit `auftrag_id`.
  Mit `pruefsummen: true` (Server 0.3.0): danach vier Schritte `scan_pruefsummen` (Fortschritt nach Bytes, Werte
  `fertig`, `gesamt`, `gb_fertig`, `gb_gesamt`), dann `scan_fertig_mit_pruefsummen`; die Videos und Abbilder haben
  danach `sha256` in der Dateiliste. Mit `--nachtfenster 23:00-06:30` wartet er statt dessen
  (`scan_pruefsummen_wartet`, Wert `nachtfenster`), bis `DELETE /auftraege/{id}` ihn abbricht (200, `abgebrochen`).
  --schritt S (Standard 2). `GET /auftraege/{id}` liefert ihn; andere Auftraege gehen an den Demo-Server.
- `GET /quellen` und `GET /quellen/{id}` (Server 1d90169): die erste Quelle des Demo-Servers bekommt `links` (vier
  `Quellenlink`: Ordner verfolgt, Datei verfolgt, `ziel_fehlt`, ein unbekannter Grund; `ziel` fehlt mit --ohne-pflegen)
  und `nicht_lesbar` (Server-Sitzung 65: Dateien, die der Dienst nicht lesen darf; --nicht-lesbar N, Standard 143 wie
  am Pi in Lauf 59, 0 laesst das Feld weg wie der Server).
- Laufzeit-Hinweise (Server-Sitzung 65, Abgleich-Stand 14): `GET /titel/tit-2006` bekommt einen Laufzeit-Beleg
  `passt: null` mit `hinweis_code laufzeit_andere_fassung` (Werte `minuten` 12, `prozent` 13, `fassung` "super duper
  cut"), `GET /titel/tit-2008` einen mit `passt: true` und `laufzeit_teile` (Werte `teile` 2, `minuten` 90); der
  Beispielserver liest Belege ohne Hinweis.
- `GET /quellen/{id}/befunde` (Server 51709bd, Recht `verwalten`, --ohne-verwalten 403): vier Befunde, je Vorschlag
  einer (`verschieben` mit Kandidat `name_und_groesse` in `qu-archiv`, `neu_rechnen` mit Kandidat `groesse`,
  `behalten` und `sidecar_verwaisen` ohne), mit Zaehlern; Texte und Codes wie der Server (`befund_*`).
- `POST /quellen` (Recht `verwalten`): `/`, Systemordner (`/etc` und alles darin, `/var`, `/media` genau …) und alles unter
  `/var/lib/filmhort` (Datenverzeichnis) `400 quelle_gesperrt` mit `pfad`; ein Pfad in einer Quelle (`/media/filme/…`)
  `409 quelle_ueberschneidung`; sonst `400 kein_ordner` wie der Beispielserver (kein Dateisystem).
- Untertitel erkennen (Server ad55d70, Server-Sitzung 46, docs/umwandler.md 11): `GET /titel/{--erkennen-titel}`
  (Standard tit-2001) nennt in jeder Fassung die Bildspuren 3 und 4 in `technik.untertitel`, damit die Detailseite das
  Erkennen anbietet. `POST /auftraege` mit `art untertitel_erkennen` (Recht `pflegen`, --ohne-pflegen 403) prueft wie der
  Server (`ganzzahl_ab`, `spur_unbekannt`, `spur_kein_bild`, `sprachcode`), ergaenzt `format` und `tesseract_sprache`,
  liefert einen offenen Auftrag derselben Datei und Spur mit 200 zurueck und legt sonst einen an (201): ein Schritt
  `wartet` (Platz 1), drei `laeuft` ("Bild n von 300", `fortschritt`, `restzeit`), dann `fertig` ("Untertitel erkannt:
  … .de.ocr.vtt"). Danach steht die Datei in `GET /dateien/{id}/untertitel` als Spur ab 10001 (`webvtt`, `datei`
  `….ocr.vtt`, `angeboten` webvtt und roh) und `GET /dateien/{id}/untertitel/10001` liefert WebVTT ("Erkannt n" alle
  2 s). Mit --ohne-tesseract oder `POST /attrappe/ohne-tesseract` (`{"an": false}` schaltet ab) bleibt der Auftrag auf
  Platz 1, und `GET /auftraege/uebersicht` nennt den Umwandler "umwandler-pi" mit seinen anderen Arten und `fehlt:
  ["tesseract"]`. `POST /attrappe/erkennen-fehler` (`{"an": false}` schaltet ab): neue Auftraege enden mit `fehler`,
  `meldung_code untertitel_ungueltig`. `GET /auftraege` liefert, sobald es einen solchen Auftrag gibt, die Auftraege der
  Attrappe (Scans und Erkennen; vorher die Liste des Demo-Servers ohne dessen Erkennen-Auftraege, damit ein dort schon
  erkannter Auftrag fuer tit-2001 nicht durchschlaegt), `GET`/`DELETE /auftraege/{id}` auch fuer sie.
- `GET /attrappe/stand`: Zaehler (Zeitplaene, Bilder, hoechstens gleichzeitig, Nummern), Scans.
  `POST /attrappe/zuruecksetzen` setzt die Zaehler auf null; mit `{"schritt": S}` gilt S fuer die danach
  angelegten Scans (ohne: wieder --schritt), etwa damit ein Test einen laufenden Scan sicher erwischt; mit
  `{"wird_gelesen": N}` antworten die ersten N Zeitplan-Abrufe mit 503 (ohne: wieder --wird-gelesen).
  Zuruecksetzen vergisst auch die Erkennen-Auftraege, die erkannten Spuren und schaltet ohne-tesseract und
  erkennen-fehler auf die Startwerte.

Aufruf:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/bilder-quellen-attrappe.py [--port 8792] [--ziel http://127.0.0.1:8799] [--verzoegerung 150]
    App: -server http://127.0.0.1:8792 -server-token demo

Haelt nichts auf der Platte. Gegen den Pi nie: dort scannt der echte Server.
"""
import argparse
import datetime
import http.client
import io
import json
import re
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SPERRE = threading.Lock()
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
STAND = {"zeitplaene": 0, "bilder": 0, "gleichzeitig": 0, "hoechstens_gleichzeitig": 0, "nummern": [], "inhalt": 0,
         "scans": 0, "scan_409": 0, "befunde": 0, "quelle_anlegen": 0}
SCANS = {}       # auftrag_id -> {"angelegt": t, "quelle_id", "pfad", "schritt"}
SCHRITT = None   # aus /attrappe/zuruecksetzen, sonst --schritt
WIRD_GELESEN = None   # aus /attrappe/zuruecksetzen, sonst --wird-gelesen
NAECHSTE = [500]
BILD_CACHE = {}
ERKENNEN = {}    # auftrag_id -> {"angelegt", "angelegt_am", "datei_id", "spur", "sprache", "schritt", "fehler", "abgebrochen"}
SCHALTER = {"ohne_tesseract": None, "erkennen_fehler": False}
ZWEI = {"ger": "de", "eng": "en", "fre": "fr", "spa": "es", "ita": "it", "dut": "nl"}
T_SPRACHE = {"ger": "deu", "fre": "fra", "cze": "ces", "dut": "nld", "chi": "chi_sim", "gre": "ell", "und": "eng"}

SPUREN = [
    {"spur": 3, "format": "vobsub", "sprache": "ger", "erzwungen": False, "standard": False, "aufloesung": (720, 576)},
    {"spur": 4, "format": "pgs", "sprache": "eng", "erzwungen": True, "standard": False, "aufloesung": (1920, 1080)},
]
DAUER = 600


def jetzt(versatz=0.0):
    t = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=versatz)
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


def eintraege(spur):
    """Zeitplan einer Spur: alle 2 s ein Bild, 1,4 s sichtbar"""
    b, h = spur["aufloesung"]
    r = []
    for n in range(DAUER // 2):
        breite, hoehe = (b * 5 // 9, h // 10)
        e = {"nummer": n, "start": round(n * 2 + 0.3, 3), "ende": round(n * 2 + 1.7, 3),
             "x": (b - breite) // 2, "y": h - hoehe - h // 12, "breite": breite, "hoehe": hoehe}
        if spur["format"] == "pgs" and n % 5 == 0:
            e["erzwungen"] = True
        r.append(e)
    return r


def png(breite, hoehe, text):
    from PIL import Image, ImageDraw, ImageFont
    schluessel = (breite, hoehe, text)
    if schluessel in BILD_CACHE:
        return BILD_CACHE[schluessel]
    bild = Image.new("RGBA", (breite, hoehe), (0, 0, 0, 0))
    d = ImageDraw.Draw(bild)
    groesse = max(10, hoehe * 6 // 10)
    try:
        schrift = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", groesse)
    except OSError:
        schrift = ImageFont.load_default()
    w = d.textlength(text, font=schrift)
    x, y = (breite - w) / 2, (hoehe - groesse) / 2
    d.text((x, y), text, font=schrift, fill=(255, 255, 255, 255), stroke_width=max(1, groesse // 12), stroke_fill=(0, 0, 0, 255))
    puffer = io.BytesIO()
    bild.save(puffer, "PNG")
    BILD_CACHE[schluessel] = puffer.getvalue()
    return BILD_CACHE[schluessel]


# Wie Quellenverwaltung am Server (51709bd): Systemordner samt allem darin, andere nur genau, dazu das Datenverzeichnis
SYSTEMORDNER = ["/proc", "/sys", "/dev", "/run", "/etc", "/boot", "/root", "/usr", "/bin", "/sbin", "/lib", "/private/etc", "/System"]
SYSTEMORDNER_GENAU = ["/", "/var", "/var/lib", "/private", "/private/var", "/home", "/Users", "/mnt", "/media"]
DATENVERZEICHNIS = "/var/lib/filmhort"


def liegt_in(p, ordner):
    return p == ordner or p.startswith(ordner.rstrip("/") + "/")


def gesperrt(pfad):
    """Wie Quellenverwaltung.gesperrt am Server: Wurzel, Systemordner, Ueberschneidung mit dem Datenverzeichnis"""
    p = "/" + pfad.strip("/") if pfad.strip("/") else "/"
    if p in SYSTEMORDNER_GENAU or any(liegt_in(p, o) for o in SYSTEMORDNER):
        return True
    return liegt_in(p, DATENVERZEICHNIS) or liegt_in(DATENVERZEICHNIS, p)


# Laufzeit-Belege mit Hinweis wie der Server ab Abgleich-Stand 14 (Server-Sitzung 65, Abgleich.swift)
LAUFZEIT_HINWEISE = {
    "tit-2006": {"feld": "laufzeit", "quelle": "disc", "wert": 6120, "vergleich_quelle": "tmdb", "vergleich_wert": 5400,
                 "toleranz": 180, "passt": None,
                 "hinweis": "Andere Fassung moeglich: die Datei laeuft 12 min (13 %) laenger",
                 "hinweis_code": "laufzeit_andere_fassung",
                 "hinweis_werte": {"minuten": 12, "prozent": 13, "fassung": "super duper cut"}},
    "tit-2008": {"feld": "laufzeit", "quelle": "disc", "wert": 2700, "vergleich_quelle": "wikidata", "vergleich_wert": 5400,
                 "toleranz": 180, "passt": True,
                 "hinweis": "Teil einer Fassung: 2 Teile laufen zusammen 90 min",
                 "hinweis_code": "laufzeit_teile", "hinweis_werte": {"teile": 2, "minuten": 90}},
}


def links():
    """Links der ersten Quelle wie GET /quellen am Server ab 1d90169: ein verfolgter Ordner-Link auf eine zweite Platte,
    ein verfolgter Datei-Link aus den Quellen heraus, ein Ordner-Link ohne Ziel, einer mit einem Grund, den die App
    nicht kennt (offene Aufzaehlung). `ziel` nur mit Recht pflegen."""
    l = [{"pfad": "serien-archiv", "ziel": "/media/raid2/serien-archiv", "art": "ordner", "verfolgt": True},
         {"pfad": "Filme/Hafenlicht (2019).mkv", "ziel": "/media/raid2/filme/Hafenlicht (2019).mkv", "art": "datei", "verfolgt": True},
         {"pfad": "alt", "ziel": "../platte-weg/alt", "art": "ordner", "verfolgt": False, "grund": "ziel_fehlt"},
         {"pfad": "fremd", "ziel": "/srv/fremd", "art": "ordner", "verfolgt": False, "grund": "kuenftiger_grund"}]
    if ARGS.ohne_pflegen:
        for k in l:
            del k["ziel"]
    return l


def befunde(quelle_id):
    """Befunde wie GET /quellen/{id}/befunde am Server (je Vorschlag einer)"""
    def titel(i, name, jahr, im):
        return {"id": i, "titel": name, "jahr": jahr, "im_katalog": im}
    b = [
        {"pfad": "Filme/Der Kartograf der Wolken (2019).iso", "grund": "abbild_fehlt", "art": "iso", "groesse": 7834583040,
         "fehlt_seit": jetzt(-7200), "titel": [titel("tit-2003", "Der Kartograf der Wolken", 2019, True)],
         "kandidat": {"quelle_id": "qu-archiv", "pfad": "umzug/Der Kartograf der Wolken (2019).iso", "groesse": 7834583040,
                      "passt": "name_und_groesse", "datei_ids": ["dat-2003-b"]},
         "kandidaten": 1, "vorschlag": "verschieben",
         "vorschlag_text": "qu-archiv:umzug/Der Kartograf der Wolken (2019).iso hat Namen und Groesse der fehlenden Datei: an Filme/Der Kartograf der Wolken (2019).iso zurueckverschieben",
         "vorschlag_code": "befund_verschieben",
         "vorschlag_werte": {"kandidat": "qu-archiv:umzug/Der Kartograf der Wolken (2019).iso", "pfad": "Filme/Der Kartograf der Wolken (2019).iso"}},
        {"pfad": "Filme/Projekt Halbmond-7 (2021).mkv", "grund": "abbild_fehlt", "art": "mkv", "groesse": 2147483648,
         "fehlt_seit": jetzt(-3600), "titel": [titel("tit-2004", "Projekt Halbmond-7", 2021, True)],
         "kandidat": {"quelle_id": quelle_id, "pfad": "Neu/halbmond.mkv", "groesse": 2147483648, "passt": "groesse"},
         "kandidaten": 2, "vorschlag": "neu_rechnen",
         "vorschlag_text": "%s:Neu/halbmond.mkv passt nur nach groesse: Pruefsumme vergleichen, dann verschieben oder aufraeumen" % quelle_id,
         "vorschlag_code": "befund_neu_rechnen", "vorschlag_werte": {"kandidat": "%s:Neu/halbmond.mkv" % quelle_id, "passt": "groesse"}},
        {"pfad": "Filme/Nordlicht über Varnsholm (2018).iso", "grund": "abbild_fehlt", "art": "iso", "groesse": 4214403072,
         "fehlt_seit": None, "titel": [titel("tit-2002", "Nordlicht über Varnsholm", 2018, True)], "kandidaten": 0,
         "vorschlag": "behalten",
         "vorschlag_text": "Keine passende Datei in den Quellen; an tit-2002 haengt Fortschritt: Datei zurueckbringen oder bewusst aufgeben",
         "vorschlag_code": "befund_behalten", "vorschlag_werte": {"titel_ids": "tit-2002", "haengt": "Fortschritt"}},
        {"pfad": "Alt/Gattaca (1997).iso", "grund": "sidecar_verwaist", "art": "iso", "groesse": 4214403072,
         "titel": [titel("tit-88", "Gattaca", 1997, False)], "kandidaten": 0, "vorschlag": "sidecar_verwaisen",
         "vorschlag_text": "Keine Datei gleichen Namens oder gleicher Groesse in den Quellen: Sidecar nach .verwaist (aufraeumen)",
         "vorschlag_code": "befund_sidecar_verwaisen", "vorschlag_werte": {"ziel": ".verwaist"}},
    ]
    vorschlaege = {}
    for e in b:
        vorschlaege[e["vorschlag"]] = vorschlaege.get(e["vorschlag"], 0) + 1
    return {"quelle_id": quelle_id, "gelesen_am": jetzt(), "abbild_fehlt": 3, "sidecar_verwaist": 1, "titel_im_katalog": 3,
            "mit_kandidat": 2, "vorschlaege": vorschlaege, "befunde": sorted(b, key=lambda e: e["pfad"])}


def inhalt_liste():
    """Dateien der Quelle wie der Server sie meldet (Quelleneintrag), nach pfad sortiert"""
    r = []
    def datei(pfad, groesse, art, ids=None, sidecar=None, grund=None, tage=3):
        e = {"pfad": pfad, "groesse": groesse, "geaendert_am": jetzt(-86400 * tage), "medienart": art}
        if ids:
            e["datei_ids"] = ids
        if sidecar:
            e["sidecar"] = sidecar
        if grund:
            e["verfuegbar_grund"] = grund
        return e
    for i in range(1, 21):
        p = "Filme/Demo-Film %02d (20%02d).mkv" % (i, i)
        r.append(datei(p, 1_800_000_000 + i * 10_000_000, "video", ["dat-%d" % (2000 + i)], "vorhanden" if i % 4 else "fehlt"))
        if i % 4:
            r.append(datei(p + ".mediathek.json", 2400 + i, "sonstige", ["dat-%d" % (2000 + i)], None, None, 1))
    for s in range(1, 6):
        p = "Serien/Hafenamt Lindholm/S%02d_D1.img" % s
        ids = ["dat-%d" % (2100 + s * 10 + k) for k in range(4)]
        r.append(datei(p, 7_900_000_000, "abbild", ids, "vorhanden"))
        r.append(datei(p + ".mediathek.json", 3100 + s, "sonstige", ids, None, None, 1))
    for n, ids in (("Serien/Dr. Demo/S02E01-E04.iso", ["dat-51", "dat-52", "dat-53", "dat-54"]),
                   ("Filme/Weggezogen (1999).img", ["dat-77"]), ("Filme/Alte Kopie (2003).mkv", None)):
        r.append(datei(n + ".mediathek.json", 2817, "sonstige", ids, "verwaist", "abbild_fehlt" if ids else None, 9))
    r.append(datei("Filme/ohne Titel/probe.mkv", 12_345_678, "video", None, "fehlt"))
    r.append(datei("Filme/ohne Titel/liesmich.txt", 412, "sonstige"))
    r.append(datei("Filme/Demo-Film 01 (2001).de.srt", 41_000, "untertitel", ["dat-2001"]))
    if STAND.get("pruefsummen_fertig"):
        import hashlib
        for e in r:
            if e["medienart"] in ("video", "abbild"):
                e["sha256"] = hashlib.sha256(e["pfad"].encode()).hexdigest()
    return sorted(r, key=lambda e: e["pfad"])


def scan_stand(aid):
    s = SCANS[aid]
    schritt = max(0.2, s.get("schritt") or ARGS.schritt)
    phase = int((time.time() - s["angelegt"]) / schritt)
    a = {"id": aid, "art": "scan", "quelle_id": s["quelle_id"], "parameter": {"pfad": s["pfad"]} if s["pfad"] else {},
         "angelegt_am": s["angelegt_am"], "fortschritt": 0}
    unter = (" (%s)" % s["pfad"]) if s["pfad"] else ""
    if s.get("pruefsummen"):
        a["parameter"]["pruefsummen"] = True
    if s.get("abgebrochen"):
        a.update(status="abgebrochen", fortschritt=s.get("fortschritt_bei_abbruch", 0), beendet_am=s["abgebrochen"],
                 meldung="Abgebrochen", meldung_code="auftrag_abgebrochen")
        return a
    gesamt_gb, dateien = 63.2, 26
    if s.get("pruefsummen") and phase >= 4:
        if ARGS.nachtfenster:
            a.update(status="laeuft", fortschritt=0, begonnen_am=s["angelegt_am"], meldung_code="scan_pruefsummen_wartet",
                     meldung="SHA-256 wartet auf das Nachtfenster %s (0 von %d Dateien fertig)" % (ARGS.nachtfenster, dateien),
                     meldung_werte={"nachtfenster": ARGS.nachtfenster, "fertig": 0, "gesamt": dateien})
            return a
        if phase < 8:
            anteil = (phase - 4 + 0.5) / 4
            fertig = int(dateien * anteil)
            a.update(status="laeuft", fortschritt=round(anteil, 3), begonnen_am=s["angelegt_am"], meldung_code="scan_pruefsummen",
                     meldung="SHA-256: %d von %d Dateien (%.1f von %.1f GB)" % (fertig, dateien, gesamt_gb * anteil, gesamt_gb),
                     meldung_werte={"fertig": fertig, "gesamt": dateien, "gb_fertig": round(gesamt_gb * anteil, 1),
                                    "gb_gesamt": gesamt_gb})
            return a
        STAND["pruefsummen_fertig"] = True
        w = {"gesamt": 63, "neu": 2, "geaendert": 1, "entfernt": 0, "titel_neu": 1, "titel_entfernt": 0,
             "pruefsummen": dateien, "uebersprungen": 0}
        a.update(status="fertig", fortschritt=1, begonnen_am=s["angelegt_am"], beendet_am=jetzt(),
                 meldung="%(gesamt)d Dateien gelesen, %(neu)d neu, %(geaendert)d geaendert, %(entfernt)d entfernt; "
                         "%(titel_neu)d Titel neu, %(titel_entfernt)d entfernt. SHA-256 fuer %(pruefsummen)d Dateien, "
                         "%(uebersprungen)d uebersprungen" % w,
                 meldung_code="scan_fertig_mit_pruefsummen", meldung_werte=w)
        return a
    if phase < 1:
        a.update(status="wartet", meldung="Wartet auf das laufende Einlesen", meldung_code="scan_wartet")
    elif phase < 4:
        a.update(status="laeuft", fortschritt=round((phase - 1 + 0.5) / 3, 2), begonnen_am=s["angelegt_am"],
                 meldung="Liest %s ein%s" % (s["quelle_id"], unter), meldung_code="scan_liest",
                 meldung_werte={"quelle_id": s["quelle_id"], "unterordner": unter})
    else:
        w = {"gesamt": 63, "neu": 2, "geaendert": 1, "entfernt": 0, "titel_neu": 1, "titel_entfernt": 0}
        a.update(status="fertig", fortschritt=1, begonnen_am=s["angelegt_am"], beendet_am=jetzt(),
                 meldung="%(gesamt)d Dateien gelesen, %(neu)d neu, %(geaendert)d geaendert, %(entfernt)d entfernt; "
                         "%(titel_neu)d Titel neu, %(titel_entfernt)d entfernt" % w,
                 meldung_code="scan_fertig", meldung_werte=w)
    return a


def ohne_tesseract():
    return ARGS.ohne_tesseract if SCHALTER["ohne_tesseract"] is None else SCHALTER["ohne_tesseract"]


def erkennen_stand(aid):
    """Auftrag untertitel_erkennen in der Form des Servers"""
    e = ERKENNEN[aid]
    sprache = e["sprache"]
    p = {"spur": e["spur"], "sprache": sprache, "format": next(x["format"] for x in SPUREN if x["spur"] == e["spur"]),
         "tesseract_sprache": T_SPRACHE.get(sprache, sprache)}
    a = {"id": aid, "art": "untertitel_erkennen", "datei_id": e["datei_id"], "parameter": p, "angelegt_am": e["angelegt_am"],
         "fortschritt": 0}
    if e.get("titel_id"):
        a["titel_id"] = e["titel_id"]
    if e.get("abgebrochen"):
        a.update(status="abgebrochen", beendet_am=e["abgebrochen"], meldung="Abgebrochen")
        return a
    phase = int((time.time() - e["angelegt"]) / e["schritt"])
    if phase < 1 or ohne_tesseract():
        a.update(status="wartet", platz=1, meldung="Wartet auf einen Umwandler")
    elif phase < 4:
        f = round((phase - 1 + 0.5) / 3, 3)
        a.update(status="laeuft", fortschritt=f, begonnen_am=e["angelegt_am"], bearbeiter="umwandler-pi",
                 restzeit=int(round((4 - phase) * e["schritt"])), meldung="Bild %d von 300" % int(300 * f))
    elif e.get("fehler"):
        a.update(status="fehler", fortschritt=1, begonnen_am=e["angelegt_am"], beendet_am=jetzt(), bearbeiter="umwandler-pi",
                 meldung="Kein gueltiges WebVTT: Zeitmarke 01:41:03.200 nach der Laufzeit", meldung_code="untertitel_ungueltig",
                 meldung_werte={"grund": "Zeitmarke 01:41:03.200 nach der Laufzeit"})
    else:
        a.update(status="fertig", fortschritt=1, begonnen_am=e["angelegt_am"], beendet_am=jetzt(), bearbeiter="umwandler-pi",
                 meldung="Untertitel erkannt: " + erkannt_name(e))
    return a


def erkannt_name(e):
    z = ZWEI.get(e["sprache"])
    return "Demo %s%s.ocr.vtt" % (e["datei_id"], ("." + z) if z else "")


def erkannte_spuren(datei_id):
    """Fertige Erkennen-Auftraege einer Datei als Untertiteldateien ab 10001 (nach Anlage)"""
    r = []
    for aid in sorted(ERKENNEN, key=lambda a: ERKENNEN[a]["angelegt"]):
        e = ERKENNEN[aid]
        if e["datei_id"] == datei_id and erkennen_stand(aid)["status"] == "fertig":
            r.append({"spur": 10001 + len(r), "format": "webvtt", "sprache": e["sprache"], "erzwungen": False, "standard": False,
                      "sdh": False, "angeboten": ["webvtt", "roh"], "datei": erkannt_name(e)})
    return r


def erkannt_vtt(spur):
    z = ["WEBVTT", ""]
    for n in range(DAUER // 2):
        a, b = n * 2 + 0.3, n * 2 + 1.7
        z += ["00:%02d:%06.3f --> 00:%02d:%06.3f" % (a // 60, a % 60, b // 60, b % 60), "Erkannt %d (Spur %d)" % (n, spur), ""]
    return "\n".join(z).encode()


class Weiter(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def ziel(self, methode, pfad, koerper=None, kopf=None):
        u = urllib.parse.urlsplit(ARGS.ziel)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in (kopf if kopf is not None else self.headers).items() if k.lower() not in HOP}
        c.request(methode, pfad, body=koerper, headers=h)
        return c, c.getresponse()

    def antwort(self, status, daten=b"", typ="application/json", kopf=None):
        self.send_response(status)
        if daten or status != 204:
            self.send_header("Content-Type", typ)
        for k, v in (kopf or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(daten)))
        self.end_headers()
        if daten and self.command != "HEAD":
            self.wfile.write(daten)

    def json(self, status, obj, kopf=None):
        self.antwort(status, json.dumps(obj, ensure_ascii=False).encode(), kopf=kopf)

    def problem(self, status, code, detail, detail_code=None, werte=None, kopf=None, **mehr):
        p = {"type": "about:blank", "title": code, "status": status, "code": code, "detail": detail,
             "detail_code": detail_code or code}
        if werte:
            p["detail_werte"] = werte
        p.update(mehr)
        self.antwort(status, json.dumps(p, ensure_ascii=False).encode(), "application/problem+json", kopf)

    def durchreichen(self, koerper=None):
        if koerper is None:
            laenge = int(self.headers.get("Content-Length") or 0)
            koerper = self.rfile.read(laenge) if laenge else None
        c, r = self.ziel(self.command, self.path, koerper)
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

    def json_vom_ziel(self, pfad):
        c, r = self.ziel("GET", pfad, kopf={"Authorization": self.headers.get("Authorization", "")})
        daten = r.read()
        c.close()
        return r.status, (json.loads(daten) if daten else None)

    def angemeldet(self):
        status, _ = self.json_vom_ziel("/api/v1/ich")
        if status == 401:
            self.problem(401, "nicht_angemeldet", "Nicht angemeldet.")
            return False
        return True

    def koerper(self):
        laenge = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(laenge) if laenge else b""

    def erkennen(self, pfad):
        """untertitel_erkennen: Titel mit Bildspuren, Anlegen, Auftraege, Uebersicht, Schalter. True, wenn erledigt."""
        if pfad == "/attrappe/ohne-tesseract" and self.command == "POST":
            k = json.loads(self.koerper() or b"{}") or {}
            SCHALTER["ohne_tesseract"] = k.get("an", True) is not False
            self.json(200, {"ohne_tesseract": SCHALTER["ohne_tesseract"]})
            return True
        if pfad == "/attrappe/erkennen-fehler" and self.command == "POST":
            k = json.loads(self.koerper() or b"{}") or {}
            SCHALTER["erkennen_fehler"] = k.get("an", True) is not False
            self.json(200, {"erkennen_fehler": SCHALTER["erkennen_fehler"]})
            return True
        m = re.fullmatch(r"/api/v1/titel/([^/]+)", pfad)
        if m and self.command == "GET" and m.group(1) in LAUFZEIT_HINWEISE and m.group(1) != ARGS.erkennen_titel:
            status, d = self.json_vom_ziel(self.path)
            if status == 200 and isinstance(d, dict):
                i = d.setdefault("identitaet", {})
                i["belege"] = [b for b in (i.get("belege") or []) if b.get("feld") != "laufzeit"] + [LAUFZEIT_HINWEISE[m.group(1)]]
            self.json(status, d)
            return True
        if m and self.command == "GET" and m.group(1) == ARGS.erkennen_titel:
            status, d = self.json_vom_ziel(self.path)
            if status == 200 and isinstance(d, dict):
                for f in d.get("fassungen") or []:
                    t = f.setdefault("technik", {})
                    u = [x for x in (t.get("untertitel") or []) if x.get("spur") not in (3, 4)]
                    t["untertitel"] = u + [{"spur": x["spur"], "format": x["format"], "sprache": x["sprache"],
                                            "erzwungen": x["erzwungen"], "standard": x["standard"]} for x in SPUREN]
            self.json(status, d)
            return True
        if pfad == "/api/v1/auftraege" and self.command == "POST":
            k = self.koerper()
            try:
                anfrage = json.loads(k or b"{}") or {}
            except ValueError:
                anfrage = {}
            if anfrage.get("art") != "untertitel_erkennen":
                self.durchreichen(k)
                return True
            if not self.angemeldet():
                return True
            if ARGS.ohne_pflegen:
                self.problem(403, "recht_fehlt", "Dafuer fehlt das Recht pflegen.", werte={"recht": "pflegen"})
                return True
            datei = anfrage.get("datei_id")
            if not datei:
                self.problem(400, "ungueltige_anfrage", "datei_id fehlt.", "pflichtfeld", {"feld": "datei_id"})
                return True
            par = anfrage.get("parameter") or {}
            spur = par.get("spur")
            if not isinstance(spur, int) or isinstance(spur, bool) or spur < 1:
                self.problem(400, "ungueltige_anfrage", "parameter.spur: ganze Zahl ab 1 erwartet", "ganzzahl_ab", {"von": 1})
                return True
            with SPERRE:
                erkannt = next((x for x in erkannte_spuren(datei) if x["spur"] == spur), None)
            if erkannt:
                self.problem(400, "ungueltige_anfrage", "Spur %d ist webvtt, kein Bilduntertitel (pgs, vobsub)" % spur,
                             "spur_kein_bild", {"spur": spur, "format": "webvtt"})
                return True
            bild = next((x for x in SPUREN if x["spur"] == spur), None)
            if bild is None:
                self.problem(400, "ungueltige_anfrage", "Spur %d gibt es nicht" % spur, "spur_unbekannt", {"spur": spur})
                return True
            sprache = par.get("sprache") or bild["sprache"]
            if not isinstance(sprache, str) or not re.fullmatch(r"[a-z]{2,3}(-[A-Za-z]{2})?", sprache):
                self.problem(400, "ungueltige_anfrage", "Sprachcode wie ger, de oder de-DE", "sprachcode")
                return True
            sprache = {v: k for k, v in ZWEI.items()}.get(sprache[:2], sprache) if len(sprache.split("-")[0]) == 2 else sprache
            with SPERRE:
                offen = next((a for a, e in ERKENNEN.items() if e["datei_id"] == datei and e["spur"] == spur
                              and erkennen_stand(a)["status"] in ("wartet", "laeuft")), None)
                if offen is None:
                    NAECHSTE[0] += 1
                    aid = "auf-%d" % NAECHSTE[0]
                    ERKENNEN[aid] = {"angelegt": time.time(), "angelegt_am": jetzt(), "datei_id": datei, "spur": spur,
                                     "sprache": sprache, "schritt": SCHRITT or ARGS.schritt, "fehler": SCHALTER["erkennen_fehler"],
                                     "titel_id": anfrage.get("titel_id")}
                    STAND["erkennen"] = STAND.get("erkennen", 0) + 1
                    a = erkennen_stand(aid)
                else:
                    STAND["erkennen_doppelt"] = STAND.get("erkennen_doppelt", 0) + 1
                    a = erkennen_stand(offen)
            if offen:
                self.json(200, a)
            else:
                self.json(201, a, {"Location": "/api/v1/auftraege/" + a["id"]})
            return True
        if pfad == "/api/v1/auftraege" and self.command == "GET" and ERKENNEN:
            if not self.angemeldet():
                return True
            with SPERRE:
                l = [erkennen_stand(a) for a in ERKENNEN] + [scan_stand(a) for a in SCANS]
            l.sort(key=lambda a: (a["angelegt_am"], int(a["id"].split("-")[-1])), reverse=True)
            self.json(200, {"eintraege": l, "weiter": None})
            return True
        if pfad == "/api/v1/auftraege" and self.command == "GET":
            # Noch kein eigener Erkennen-Auftrag: die Liste des Ziels, aber ohne dessen Erkennen-Auftraege. Das Erkennen
            # gehoert der Attrappe; sonst saehe die App vor dem Demo-Server mit --umwandler-demo dessen fertigen Auftrag
            # fuer Spur 3 (ErkennenTests.testErkennenUndSpurwahl) und boete keinen Knopf (Testreihenfolge, Engine 34).
            status, d = self.json_vom_ziel(self.path)
            if status == 200 and isinstance(d, dict):
                d["eintraege"] = [a for a in d.get("eintraege") or [] if a.get("art") != "untertitel_erkennen"]
            self.json(status, d if d is not None else {})
            return True
        if pfad == "/api/v1/auftraege/uebersicht" and self.command == "GET" and (ohne_tesseract() or ERKENNEN):
            if not self.angemeldet():
                return True
            with SPERRE:
                l = [erkennen_stand(a) for a in ERKENNEN]
            anzahl = {}
            for a in l:
                anzahl[a["status"]] = anzahl.get(a["status"], 0) + 1
            o = {"anzahl": anzahl, "video": {}, "heute_begonnen": 0, "film_sekunden": 0, "gemessen": 0, "belegt": 0,
                 "belegt_video": 0, "frei": [], "meldung": "%d warten, %d laufen, %d fertig" % (
                     anzahl.get("wartet", 0), anzahl.get("laeuft", 0), anzahl.get("fertig", 0))}
            arten = ["ton_umwandeln", "video_umwandeln", "vorschaubild"]
            u = {"name": "umwandler-pi", "umwandler": {"name": "filmhort-umwandler", "version": "0.3.0"},
                 "zuletzt": jetzt(-40), "arten": arten if ohne_tesseract() else arten + ["untertitel_erkennen"]}
            if ohne_tesseract():
                u["fehlt"] = ["tesseract"]
            o["umwandler"] = [u]
            self.json(200, o)
            return True
        m = re.fullmatch(r"/api/v1/auftraege/([^/]+)", pfad)
        if m and m.group(1) in ERKENNEN and self.command in ("GET", "DELETE"):
            if not self.angemeldet():
                return True
            with SPERRE:
                a = erkennen_stand(m.group(1))
                if self.command == "DELETE":
                    if a["status"] not in ("wartet", "laeuft"):
                        self.problem(409, "auftrag_beendet", "Auftrag %s ist schon beendet." % m.group(1))
                        return True
                    ERKENNEN[m.group(1)]["abgebrochen"] = jetzt()
                    a = erkennen_stand(m.group(1))
            self.json(200, a)
            return True
        return False

    def bearbeite(self):
        u = urllib.parse.urlsplit(self.path)
        pfad, abfrage = u.path, urllib.parse.parse_qs(u.query)

        if pfad == "/attrappe/stand":
            with SPERRE:
                s = dict(STAND, nummern=sorted(set(STAND["nummern"])), scan_auftraege=sorted(SCANS),
                         erkennen_auftraege={a: erkennen_stand(a)["status"] for a in ERKENNEN}, ohne_tesseract=ohne_tesseract())
            return self.json(200, s)
        if pfad == "/attrappe/zuruecksetzen" and self.command == "POST":
            global SCHRITT, WIRD_GELESEN
            try:
                k = json.loads(self.koerper() or b"{}") or {}
                SCHRITT = float(k.get("schritt") or 0) or None
                WIRD_GELESEN = int(k["wird_gelesen"]) if "wird_gelesen" in k else None
            except (ValueError, AttributeError, TypeError):
                SCHRITT = None
                WIRD_GELESEN = None
            with SPERRE:
                ERKENNEN.clear()
                SCHALTER.update(ohne_tesseract=None, erkennen_fehler=False)
                STAND.update(zeitplaene=0, bilder=0, hoechstens_gleichzeitig=0, nummern=[], inhalt=0, scans=0, scan_409=0, befunde=0, quelle_anlegen=0,
                             scans_mit_pruefsummen=0, abgebrochen=0, pruefsummen_fertig=False)
            return self.json(200, {"ok": True})

        if pfad == "/api/v1/server" and self.command == "GET":
            status, d = self.json_vom_ziel(self.path)
            if status == 200 and isinstance(d, dict):
                d["erweiterungen"] = sorted(set(d.get("erweiterungen") or []) | {"untertitel_bilder"})
            return self.json(status, d)
        if pfad == "/api/v1/ich" and self.command == "GET" and (ARGS.ohne_verwalten or ARGS.ohne_pflegen):
            status, d = self.json_vom_ziel(self.path)
            if status == 200:
                weg = ({"verwalten"} if ARGS.ohne_verwalten else set()) | ({"pflegen"} if ARGS.ohne_pflegen else set())
                d["rechte"] = [r for r in d.get("rechte", []) if r not in weg]
            return self.json(status, d)

        if self.erkennen(pfad):
            return

        # Bilduntertitel
        m = re.fullmatch(r"/api/v1/dateien/([^/]+)/untertitel", pfad)
        if m and self.command == "GET":
            if not self.angemeldet():
                return
            e = [{"spur": s["spur"], "format": s["format"], "sprache": s["sprache"], "erzwungen": s["erzwungen"],
                  "standard": s["standard"], "angeboten": ["roh"] if ARGS.ohne_angebot else ["bilder", "roh"]} for s in SPUREN]
            with SPERRE:
                e += erkannte_spuren(m.group(1))
            return self.json(200, {"eintraege": e})
        m = re.fullmatch(r"/api/v1/dateien/([^/]+)/untertitel/(\d+)", pfad)
        if m and self.command == "GET":
            spur = next((s for s in SPUREN if s["spur"] == int(m.group(2))), None)
            with SPERRE:
                erkannt = next((x for x in erkannte_spuren(m.group(1)) if x["spur"] == int(m.group(2))), None)
            if erkannt is not None:
                if abfrage.get("format", ["webvtt"])[0] not in ("webvtt", "roh"):
                    return self.problem(406, "format_nicht_verfuegbar", "Erkannte Untertitel gibt es als webvtt und roh.")
                if not self.angemeldet():
                    return
                with SPERRE:
                    STAND["erkannt_abrufe"] = STAND.get("erkannt_abrufe", 0) + 1
                return self.antwort(200, erkannt_vtt(erkannt["spur"]), "text/vtt; charset=utf-8")
            if spur is None:
                return self.problem(404, "nicht_gefunden", "Untertitelspur %s gibt es in %s nicht." % (m.group(2), m.group(1)),
                                    "untertitelspur_unbekannt", {"spur": int(m.group(2)), "datei_id": m.group(1)})
            if abfrage.get("format", [""])[0] != "bilder" or ARGS.ohne_angebot:
                return self.problem(406, "format_nicht_verfuegbar", "Nur format=bilder in der Attrappe.")
            if not self.angemeldet():
                return
            with SPERRE:
                STAND["zeitplaene"] += 1
                # Server 0.3.0 liest Bildspuren aus Abbildern beim ersten Mal: 503 untertitel_wird_gelesen mit prozent
                n = STAND["zeitplaene"]
            wg = ARGS.wird_gelesen if WIRD_GELESEN is None else WIRD_GELESEN
            if n <= wg:
                return self.problem(503, "untertitel_wird_gelesen", "Die Untertitel werden noch gelesen.", werte={
                    "datei_id": m.group(1), "prozent": int(100 * (n - 1) / max(1, wg)), "vor": 0},
                    kopf={"Retry-After": "2"})
            basis = "/api/v1/dateien/%s/untertitel/%d/bilder/" % (m.group(1), spur["spur"])
            e = [dict(x, bild=basis + str(x["nummer"])) for x in eintraege(spur)]
            b, h = spur["aufloesung"]
            return self.json(200, {"spur": spur["spur"], "aufloesung": {"breite": b, "hoehe": h}, "eintraege": e})
        m = re.fullmatch(r"/api/v1/dateien/([^/]+)/untertitel/(\d+)/bilder/(\d+)", pfad)
        if m and self.command == "GET":
            spur = next((s for s in SPUREN if s["spur"] == int(m.group(2))), None)
            n = int(m.group(3))
            liste = eintraege(spur) if spur else []
            if n >= len(liste):
                return self.problem(404, "nicht_gefunden", "Bild %d gibt es in Untertitelspur %s von %s nicht." % (n, m.group(2), m.group(1)),
                                    "untertitelbild_unbekannt", {"nummer": n, "spur": int(m.group(2)), "datei_id": m.group(1)})
            with SPERRE:
                STAND["bilder"] += 1
                STAND["gleichzeitig"] += 1
                STAND["hoechstens_gleichzeitig"] = max(STAND["hoechstens_gleichzeitig"], STAND["gleichzeitig"])
                STAND["nummern"].append(n)
            try:
                if ARGS.verzoegerung:
                    time.sleep(ARGS.verzoegerung / 1000)
                e = liste[n]
                text = ("Untertitel %d" % n) + (" (erzwungen)" if e.get("erzwungen") else "")
                daten = png(e["breite"], e["hoehe"], text)
            finally:
                with SPERRE:
                    STAND["gleichzeitig"] -= 1
            return self.antwort(200, daten, "image/png")

        # Quellen: Links (Server 1d90169, `Quelle.links`); der Beispielserver nennt keine
        m = re.fullmatch(r"/api/v1/quellen(?:/([^/]+))?", pfad)
        if m and self.command == "GET":
            status, d = self.json_vom_ziel(self.path)
            if status != 200 or not isinstance(d, dict):
                return self.durchreichen()
            for q in ([d] if m.group(1) else d.get("eintraege") or [])[:1]:
                q["links"] = links()
                if ARGS.nicht_lesbar > 0:
                    q["nicht_lesbar"] = ARGS.nicht_lesbar
            return self.json(200, d)
        m = re.fullmatch(r"/api/v1/quellen/([^/]+)/befunde", pfad)
        if m and self.command == "GET":
            if not self.angemeldet():
                return
            if ARGS.ohne_verwalten:
                return self.problem(403, "recht_fehlt", "Dafuer fehlt das Recht verwalten.", werte={"recht": "verwalten"})
            status, _ = self.json_vom_ziel("/api/v1/quellen/" + m.group(1))
            if status == 404:
                return self.problem(404, "nicht_gefunden", "Quelle %s gibt es nicht." % m.group(1), "quelle_unbekannt",
                                    {"quelle_id": m.group(1)})
            with SPERRE:
                STAND["befunde"] += 1
            return self.json(200, befunde(m.group(1)))
        if pfad == "/api/v1/quellen" and self.command == "POST":
            k = self.koerper()
            if not self.angemeldet():
                return
            if ARGS.ohne_verwalten:
                return self.problem(403, "recht_fehlt", "Dafuer fehlt das Recht verwalten.", werte={"recht": "verwalten"})
            try:
                ordner = (json.loads(k or b"{}") or {}).get("pfad")
            except ValueError:
                ordner = None
            with SPERRE:
                STAND["quelle_anlegen"] += 1
            if not isinstance(ordner, str) or not ordner.startswith("/"):
                return self.problem(400, "ungueltige_anfrage", "pfad: ein absoluter Ordner des Servers.", "ungueltige_anfrage",
                                    {"feld": "pfad"})
            if gesperrt(ordner):
                return self.problem(400, "ungueltige_anfrage",
                                    "%s kann keine Quelle sein (Wurzel, Systemordner oder Datenverzeichnis des Servers)" % ordner,
                                    "quelle_gesperrt", {"pfad": ordner})
            if ordner.rstrip("/") == "/media/filme" or ordner.startswith("/media/filme/"):
                return self.problem(409, "quelle_ueberschneidung", "%s liegt in der Quelle qu-filme." % ordner,
                                    "quelle_ueberschneidung", {"pfad": ordner, "quelle_id": "qu-filme"})
            return self.problem(400, "ungueltige_anfrage", "%s ist kein Ordner auf diesem Server." % ordner, "kein_ordner",
                                {"pfad": ordner})
        m = re.fullmatch(r"/api/v1/quellen/([^/]+)/inhalt", pfad)
        if m and self.command == "GET":
            if not self.angemeldet():
                return
            if ARGS.ohne_verwalten:
                return self.problem(403, "recht_fehlt", "Dafuer fehlt das Recht verwalten.", werte={"recht": "verwalten"})
            status, q = self.json_vom_ziel("/api/v1/quellen/" + m.group(1))
            if status == 404:
                return self.problem(404, "nicht_gefunden", "Quelle %s gibt es nicht." % m.group(1), "quelle_unbekannt",
                                    {"quelle_id": m.group(1)})
            liste = inhalt_liste()
            unter = abfrage.get("pfad", [""])[0].strip("/")
            if unter:
                if unter.startswith(".") or ".." in unter.split("/"):
                    return self.problem(400, "ungueltige_anfrage", "pfad: Ein Ordner der Quelle, relativ.", "ungueltige_anfrage",
                                        {"feld": "pfad", "meldung_code": "unterordner"})
                liste = [e for e in liste if e["pfad"].startswith(unter + "/")]
                if not liste:
                    return self.problem(404, "nicht_gefunden", "Ordner %s gibt es in Quelle %s nicht." % (unter, m.group(1)),
                                        "ordner_unbekannt", {"pfad": unter, "quelle_id": m.group(1)})
            arten = [a for v in abfrage.get("medienart", []) for a in v.split(",") if a]
            if arten:
                liste = [e for e in liste if e["medienart"] in arten]
            sc = abfrage.get("sidecar", [""])[0]
            if sc:
                liste = [e for e in liste if e.get("sidecar") == sc]
            limit = max(1, min(200, int(abfrage.get("limit", ["50"])[0])))
            ab = int(abfrage.get("nach", ["s0"])[0][1:] or 0)
            seite = liste[ab:ab + limit]
            with SPERRE:
                STAND["inhalt"] += 1
            return self.json(200, {"eintraege": seite, "weiter": ("s%d" % (ab + limit)) if ab + limit < len(liste) else None})
        m = re.fullmatch(r"/api/v1/quellen/([^/]+)/scannen", pfad)
        if m and self.command == "POST":
            k = self.koerper()
            if not self.angemeldet():
                return
            if ARGS.ohne_pflegen:
                return self.problem(403, "recht_fehlt", "Dafuer fehlt das Recht pflegen.", werte={"recht": "pflegen"})
            status, _ = self.json_vom_ziel("/api/v1/quellen/" + m.group(1))
            if status == 404:
                return self.problem(404, "nicht_gefunden", "Quelle %s gibt es nicht." % m.group(1), "quelle_unbekannt",
                                    {"quelle_id": m.group(1)})
            try:
                anfrage = json.loads(k or b"{}") or {}
                unter = anfrage.get("pfad") or ""
                pruefsummen = anfrage.get("pruefsummen") is True
            except ValueError:
                return self.problem(400, "ungueltige_anfrage", "Koerper ist kein JSON.")
            with SPERRE:
                laufend = next((a for a, s in SCANS.items() if s["quelle_id"] == m.group(1) and scan_stand(a)["status"] in ("wartet", "laeuft")), None)
                if laufend:
                    STAND["scan_409"] += 1
                else:
                    NAECHSTE[0] += 1
                    aid = "auf-%d" % NAECHSTE[0]
                    SCANS[aid] = {"angelegt": time.time(), "angelegt_am": jetzt(), "quelle_id": m.group(1), "pfad": unter,
                                  "schritt": SCHRITT or ARGS.schritt, "pruefsummen": pruefsummen}
                    STAND["scans_mit_pruefsummen"] = STAND.get("scans_mit_pruefsummen", 0) + (1 if pruefsummen else 0)
                    STAND["scans"] += 1
            if laufend:
                return self.problem(409, "scan_laeuft", "Fuer Quelle %s laeuft schon ein Scan (%s)." % (m.group(1), laufend),
                                    "scan_laeuft_schon", {"quelle_id": m.group(1), "auftrag_id": laufend}, auftrag_id=laufend)
            return self.json(202, scan_stand(aid), {"Location": "/api/v1/auftraege/" + aid})
        m = re.fullmatch(r"/api/v1/auftraege/([^/]+)", pfad)
        if m and self.command == "GET" and m.group(1) in SCANS:
            if not self.angemeldet():
                return
            return self.json(200, scan_stand(m.group(1)))
        if m and self.command == "DELETE" and m.group(1) in SCANS:
            if not self.angemeldet():
                return
            with SPERRE:
                a = scan_stand(m.group(1))
                if a["status"] not in ("wartet", "laeuft"):
                    return self.problem(409, "auftrag_beendet", "Auftrag %s ist schon beendet." % m.group(1))
                SCANS[m.group(1)]["abgebrochen"] = jetzt()
                SCANS[m.group(1)]["fortschritt_bei_abbruch"] = a.get("fortschritt", 0)
                STAND["abgebrochen"] = STAND.get("abgebrochen", 0) + 1
            return self.json(200, scan_stand(m.group(1)))
        return self.durchreichen()

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.bearbeite()


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8792)
    p.add_argument("--ziel", default="http://127.0.0.1:8799")
    p.add_argument("--verzoegerung", type=int, default=0, help="jedes Untertitelbild so viele ms aufhalten")
    p.add_argument("--schritt", type=float, default=2.0, help="Sekunden je Schritt des Scan-Auftrags")
    p.add_argument("--ohne-angebot", action="store_true", help="Untertitelspuren ohne bilder in angeboten")
    p.add_argument("--wird-gelesen", type=int, default=0,
                   help="die ersten N Zeitplan-Abrufe mit 503 untertitel_wird_gelesen (prozent, Retry-After 2 s)")
    p.add_argument("--ohne-verwalten", action="store_true", help="GET /ich ohne verwalten, inhalt 403")
    p.add_argument("--ohne-pflegen", action="store_true", help="GET /ich ohne pflegen, scannen 403")
    p.add_argument("--erkennen-titel", default="tit-2001", help="Titel, dessen Fassungen die Bildspuren 3 und 4 in technik.untertitel nennen")
    p.add_argument("--ohne-tesseract", action="store_true", help="dem Umwandler fehlt tesseract: untertitel_erkennen bleibt wartend")
    p.add_argument("--nicht-lesbar", type=int, default=143, help="nicht_lesbar der ersten Quelle (0: Feld fehlt)")
    p.add_argument("--nachtfenster", help="Pruefsummen warten auf dieses Nachtfenster (etwa 23:00-06:30) statt zu rechnen")
    ARGS = p.parse_args()
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Weiter)
    print("Bilder-Quellen-Attrappe: http://127.0.0.1:%d -> %s" % (ARGS.port, ARGS.ziel), flush=True)
    s.serve_forever()


if __name__ == "__main__":
    main()
