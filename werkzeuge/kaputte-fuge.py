#!/usr/bin/env python3
"""Baut eine kaputte Abschnittsfuge in eine Matroska-Datei, wie sie der Umwandler an Abschnittsgrenzen schrieb:
an jeder genannten Stelle (Sekunden) wird der letzte AC-3-Rahmen davor auf die Haelfte abgeschnitten
("ac3 incomplete frame"), vom naechsten bleibt nur die zweite Haelfte ohne Sync, und der dritte bekommt dessen
Zeitstempel ("non monotonically increasing dts"). So sah die Fuge in dat-995 bei 1500 und 1800 s aus.

Alle Groessen und Positionen bleiben gleich: der SimpleBlock behaelt die Breite seiner Groessenangabe, der
abgeschnittene Rest wird ein EBML-Void. Cues und SeekHead stimmen deshalb weiter.

    werkzeuge/kaputte-fuge.py ein.mkv aus.mkv 20 40
"""
import sys

SEGMENT, CLUSTER, TRACKS, TRACK_ENTRY, TRACK_NUMBER, TRACK_TYPE = 0x18538067, 0x1F43B675, 0x1654AE6B, 0xAE, 0xD7, 0x83
INFO, TIMESTAMP_SCALE, TIMESTAMP, SIMPLE_BLOCK, VOID = 0x1549A966, 0x2AD7B1, 0xE7, 0xA3, 0xEC


def vint(b, i):
    """(Wert, Breite) einer EBML-Groesse ab i"""
    first = b[i]
    w = 1
    while w <= 8 and not first & (0x80 >> (w - 1)):
        w += 1
    v = first & (0xFF >> w)
    for k in range(1, w):
        v = (v << 8) | b[i + k]
    if v == (1 << (7 * w)) - 1:
        v = None  # unbekannte Groesse
    return v, w


def ebml_id(b, i):
    first = b[i]
    w = 1
    while not first & (0x80 >> (w - 1)):
        w += 1
    return int.from_bytes(b[i:i + w], "big"), w


def elemente(b, start, ende):
    i = start
    while i < ende:
        eid, iw = ebml_id(b, i)
        size, sw = vint(b, i + iw)
        daten = i + iw + sw
        size = (ende - daten) if size is None else size
        yield eid, i, daten, size
        i = daten + size


def uint(b, i, n):
    return int.from_bytes(b[i:i + n], "big")


def groesse(v, w):
    """EBML-Groesse v mit fester Breite w"""
    return ((1 << (7 * w)) | v).to_bytes(w, "big") if w < 8 else bytes([1]) + v.to_bytes(7, "big")


def kuerze(b, a, d, size, kopf, weg, vorne):
    """SimpleBlock ab a (Daten ab d) um weg Bytes kuerzen: hinten, oder vorne (die ersten weg Bytes des Rahmens).
    Die Groessenangabe behaelt ihre Breite, die frei gewordenen Bytes werden ein EBML-Void."""
    if vorne:
        b[d + kopf:d + size - weg] = b[d + kopf + weg:d + size]
    _, sw = vint(b, a + 1)  # SimpleBlock-ID A3 ist ein Byte
    neu = size - weg
    b[a + 1:a + 1 + sw] = groesse(neu, sw)
    void = d + neu
    if weg - 2 < 127:
        b[void:void + weg] = bytes([VOID, 0x80 | (weg - 2)]) + bytes(weg - 2)
    else:
        b[void:void + weg] = bytes([VOID]) + groesse(weg - 9, 8) + bytes(weg - 9)


def main():
    ein, aus, *stellen = sys.argv[1:]
    b = bytearray(open(ein, "rb").read())
    stellen = sorted(float(s) for s in stellen)
    _, hw = ebml_id(b, 0)
    hs, hsw = vint(b, hw)
    seg = hw + hsw + hs
    sid, siw = ebml_id(b, seg)
    assert sid == SEGMENT, "kein Segment"
    ss, ssw = vint(b, seg + siw)
    s0 = seg + siw + ssw
    s1 = len(b) if ss is None else s0 + ss
    skala, ton = 1_000_000, None
    bloecke = []  # (zeit_ms, block_start, daten, size, cluster_ts)
    for eid, _, d, size in elemente(b, s0, s1):
        if eid == INFO:
            for e2, _, d2, z2 in elemente(b, d, d + size):
                if e2 == TIMESTAMP_SCALE:
                    skala = uint(b, d2, z2)
        elif eid == TRACKS:
            for e2, _, d2, z2 in elemente(b, d, d + size):
                if e2 != TRACK_ENTRY:
                    continue
                nr = typ = None
                for e3, _, d3, z3 in elemente(b, d2, d2 + z2):
                    if e3 == TRACK_NUMBER:
                        nr = uint(b, d3, z3)
                    elif e3 == TRACK_TYPE:
                        typ = uint(b, d3, z3)
                if typ == 2 and ton is None:
                    ton = nr
        elif eid == CLUSTER:
            cts = 0
            for e2, a2, d2, z2 in elemente(b, d, d + size):
                if e2 == TIMESTAMP:
                    cts = uint(b, d2, z2)
                elif e2 == SIMPLE_BLOCK:
                    nr, nw = vint(b, d2)
                    if nr != ton:
                        continue
                    rel = int.from_bytes(b[d2 + nw:d2 + nw + 2], "big", signed=True)
                    bloecke.append(((cts + rel) * skala / 1e6, a2, d2, z2, cts, nw))
    assert ton is not None and bloecke, "keine Tonspur"
    for t in stellen:
        ms = t * 1000
        k = max(i for i, x in enumerate(bloecke) if x[0] < ms)
        while k + 2 < len(bloecke) and bloecke[k + 2][4] != bloecke[k][4]:
            k -= 1  # Nachfolger im selben Cluster, damit der relative Zeitstempel passt
        zeit, a, d, size, cts, nw = bloecke[k]
        flags = b[d + nw + 2]
        assert flags & 0x06 == 0, "Lacing wird nicht unterstuetzt"
        kopf = nw + 3
        rahmen = size - kopf
        weg = rahmen // 2
        if weg < 2:
            continue
        kuerze(b, a, d, size, kopf, weg, vorne=False)
        # Zweiter Block: nur noch der Rest eines Rahmens, ohne Sync (vorne abgeschnitten)
        z1, a1, d1, s1, cts1, nw1 = bloecke[k + 1]
        kuerze(b, a1, d1, s1, nw1 + 3, (s1 - nw1 - 3) // 2, vorne=True)
        # Dritter Block: derselbe Zeitstempel wie der zweite
        _, _, d2, _, cts2, nw2 = bloecke[k + 2]
        rel = round(z1 * 1e6 / skala) - cts2
        b[d2 + nw2:d2 + nw2 + 2] = rel.to_bytes(2, "big", signed=True)
        print(f"{t:.1f} s: Tonblock {zeit / 1000:.3f} s auf {rahmen - weg} von {rahmen} Bytes gekuerzt, "
              f"{z1 / 1000:.3f} s ohne Sync, {bloecke[k + 2][0] / 1000:.3f} s auf {z1 / 1000:.3f} s gesetzt")
    open(aus, "wb").write(b)


if __name__ == "__main__":
    main()
