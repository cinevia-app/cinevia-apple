#!/usr/bin/env python3
"""Kleiner HTTP-Server mit Range-Unterstuetzung (206) fuer Tests der Engine im Simulator.

    werkzeuge/range-server.py [ordner] [port] [--freigabe name=pfad ...] [--mbit N | --drossel KBIT]
                              [--pause MS [--pause-alle S]] [--latenz MS] [--adresse IP]

    ordner      Standard: Testdaten/ neben werkzeuge/
    port        Standard: 8642
    --freigabe  weiteren Ordner unter /name/ einhaengen (z. B. ein eingehaengtes Blu-ray-Abbild),
                ohne etwas zu kopieren: --freigabe disc=/Volumes/TITEL -> http://127.0.0.1:8642/disc/
                (auch mehrteilig wie der Server: --freigabe dvd/inhalt=/Volumes/TITEL)
    --mbit      Uebertragung auf N Mbit/s drosseln, gemeinsam fuer alle Anfragen (wie eine Leitung;
                parallele Anfragen werden so nicht schneller als die Leitung)
    --drossel   dasselbe in kbit/s (Ton unter Last, Lauf AG: --drossel 40000 ist ein Server, der einen
                Blu-ray-Film gerade so schafft)
    --pause     alle --pause-alle Sekunden (Standard 5) steht die Leitung MS Millisekunden still, wie ein Server
                mit iowait 95 % (Sicherung auf demselben RAID); gilt fuer alle Anfragen zugleich
    --latenz    vor jeder Antwort MS Millisekunden warten (Umlaufzeit eines entfernten Servers)
    --adresse   Bind-Adresse, Standard 127.0.0.1. Fuer den Geraetetest (Apple TV im Heimnetz) die
                LAN-Adresse des Macs angeben; der Server hat keine Anmeldung, also nur im eigenen Netz.

Pfade unterhalb der Wurzel sind erlaubt ("BDMV/STREAM/00001.m2ts"); was aus der Wurzel herausfuehrt,
gibt 404. GET auf einen Ordner ("…/PLAYLIST/") liefert die Namen darin als JSON-Array (Vereinbarung mit
HTTPFileProvider der Engine). Nur fuer Tests: kein TLS, keine Anmeldung.
Jede Anfrage wird mit Bereich protokolliert, damit die Zahl der Range-Anfragen pruefbar ist.
"""
import argparse
import http.server
import json
import os
import re
import sys
import threading
import time
import urllib.parse

p = argparse.ArgumentParser()
p.add_argument('ordner', nargs='?', default=os.path.join(os.path.dirname(__file__), '..', 'Testdaten'))
p.add_argument('port', nargs='?', type=int, default=8642)
p.add_argument('--freigabe', action='append', default=[])
p.add_argument('--mbit', type=float, default=0)
p.add_argument('--drossel', type=float, default=0)
p.add_argument('--pause', type=float, default=0)
p.add_argument('--pause-alle', type=float, default=5)
p.add_argument('--latenz', type=float, default=0)
p.add_argument('--adresse', default='127.0.0.1')
ARGS = p.parse_args()

WURZEL = os.path.realpath(ARGS.ordner)
FREIGABEN = {}
for f in ARGS.freigabe:
    name, _, pfad = f.partition('=')
    FREIGABEN[name.strip('/')] = os.path.realpath(pfad)


class Leitung:
    """Gemeinsame Bandbreite: jedes Stueck reserviert seinen Sendeplatz auf einer Zeitachse. Pausen: in den Fenstern
    [k * alle, k * alle + pause) seit dem Start wird nichts gesendet."""
    def __init__(self, mbit, pause_ms=0, alle=5):
        self.rate = mbit * 1e6 / 8 if mbit else 0
        self.pause = pause_ms / 1000
        self.alle = alle
        self.start = time.monotonic()
        self.frei_ab = 0.0
        self.lock = threading.Lock()

    def nach_pause(self, t):
        if not self.pause:
            return t
        k, rest = divmod(t - self.start, self.alle)
        if rest < self.pause:
            return self.start + k * self.alle + self.pause
        return t

    def senden(self, n):
        with self.lock:
            beginn = self.nach_pause(max(time.monotonic(), self.frei_ab))
            self.frei_ab = beginn + (n / self.rate if self.rate else 0)
            ende = self.frei_ab
        warten = ende - time.monotonic()
        if warten > 0:
            time.sleep(warten)


MBIT = ARGS.mbit or ARGS.drossel / 1000
LEITUNG = Leitung(MBIT, ARGS.pause, ARGS.pause_alle) if MBIT or ARGS.pause else None


def aufloesen(url_pfad):
    """URL-Pfad -> Dateipfad innerhalb einer Wurzel, sonst None."""
    teile = [t for t in urllib.parse.unquote(url_pfad).split('/') if t]
    wurzel = WURZEL
    # laengste passende Freigabe; Namen duerfen Schraegstriche haben (dvd/inhalt=/Volumes/TITEL)
    for name in sorted(FREIGABEN, key=len, reverse=True):
        n = name.split('/')
        if teile[:len(n)] == n:
            wurzel = FREIGABEN[name]
            teile = teile[len(n):]
            break
    if any(t in ('.', '..') for t in teile):
        return None
    pfad = os.path.realpath(os.path.join(wurzel, *teile))
    if pfad != wurzel and not pfad.startswith(wurzel + os.sep):
        return None
    return pfad


class RangeHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'  # Keep-Alive, wie bei einem echten Server

    def do_HEAD(self):
        self.antworten(nur_kopf=True)

    def do_GET(self):
        self.antworten(nur_kopf=False)

    def antworten(self, nur_kopf):
        if ARGS.latenz:
            time.sleep(ARGS.latenz / 1000)
        url_pfad = self.path.split('?')[0]
        pfad = aufloesen(url_pfad)
        # Ordnerliste: Pfad endet auf / (auch kodiert als %2F wie bei /dateien/{id}/inhalt/{innerer_pfad})
        if pfad and os.path.isdir(pfad) and urllib.parse.unquote(url_pfad).endswith('/'):
            namen = sorted(n for n in os.listdir(pfad) if not n.startswith('.'))
            daten = json.dumps(namen).encode()
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(daten)))
            self.end_headers()
            if not nur_kopf:
                self.wfile.write(daten)
            return
        if not pfad or not os.path.isfile(pfad):
            self.send_error(404)
            return
        groesse = os.path.getsize(pfad)
        bereich = self.headers.get('Range')
        start, ende, status = 0, groesse - 1, 200
        if bereich:
            m = re.match(r'bytes=(\d*)-(\d*)$', bereich.strip())
            if not m:
                self.send_error(400)
                return
            if m.group(1):
                start = int(m.group(1))
                ende = min(int(m.group(2)) if m.group(2) else groesse - 1, groesse - 1)
            else:  # Suffix: die letzten n Byte
                start = max(groesse - int(m.group(2)), 0)
            if start >= groesse:
                self.send_response(416)
                self.send_header('Content-Range', f'bytes */{groesse}')
                self.send_header('Content-Length', '0')
                self.end_headers()
                return
            status = 206
        laenge = ende - start + 1
        self.send_response(status)
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Type', 'application/octet-stream')
        self.send_header('Content-Length', str(laenge))
        if status == 206:
            self.send_header('Content-Range', f'bytes {start}-{ende}/{groesse}')
        self.end_headers()
        if nur_kopf:
            return
        stueckgroesse = 1 << 16 if LEITUNG else 1 << 20
        try:
            with open(pfad, 'rb') as f:
                f.seek(start)
                rest = laenge
                while rest > 0:
                    stueck = f.read(min(rest, stueckgroesse))
                    if not stueck:
                        break
                    if LEITUNG:
                        LEITUNG.senden(len(stueck))
                    self.wfile.write(stueck)
                    rest -= len(stueck)
        except (BrokenPipeError, ConnectionResetError):
            pass  # Client hat abgebrochen (Spulen)

    def log_message(self, fmt, *args):
        sys.stderr.write('%.3f %s %s Range=%s\n' % (time.time(), self.command, self.path, self.headers.get('Range')))


if __name__ == '__main__':
    print(f'Range-Server: {WURZEL} auf http://{ARGS.adresse}:{ARGS.port}/', flush=True)
    for n, pf in FREIGABEN.items():
        print(f'  /{n}/ -> {pf}', flush=True)
    if MBIT or ARGS.latenz or ARGS.pause:
        print(f'  gedrosselt: {MBIT or "-"} Mbit/s gesamt, Latenz {ARGS.latenz:.0f} ms je Anfrage'
              + (f', Pause {ARGS.pause:.0f} ms alle {ARGS.pause_alle:g} s' if ARGS.pause else ''), flush=True)
    http.server.ThreadingHTTPServer((ARGS.adresse, ARGS.port), RangeHandler).serve_forever()
