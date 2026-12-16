#!/usr/bin/env python3
"""Soft-Telecine fuer einen MPEG-2-Elementarstrom mit 23,976 Bildern/s (wie DGPulldown):
Bildrate im Sequenzkopf auf 29,97 (Code 4), progressive_sequence = 0, und in jeder Bildkodierungs-Erweiterung
top_field_first / repeat_first_field im 3:2-Takt nach der Anzeigereihenfolge (temporal_reference):
  Bild 0: TFF 1, RFF 1 (3 Halbbilder) | 1: TFF 0, RFF 0 (2) | 2: TFF 0, RFF 1 (3) | 3: TFF 1, RFF 0 (2)

    werkzeuge/pulldown.py ein.m2v aus.m2v
"""
import sys

MUSTER = [(1, 1), (0, 0), (0, 1), (1, 0)]

b = bytearray(open(sys.argv[1], 'rb').read())
basis = 0          # Anzeigenummer des ersten Bilds der GOP
groesster_tr = -1
bild = None        # Anzeigenummer des aktuellen Bilds
zaehler = {'seq': 0, 'ext': 0, 'bilder': 0, 'rff': 0}
i = 0
while True:
    i = b.find(b'\x00\x00\x01', i)
    if i < 0 or i + 9 > len(b):
        break
    code = b[i + 3]
    if code == 0xB3:                                  # Sequenzkopf: frame_rate_code -> 4 (29,97)
        b[i + 7] = (b[i + 7] & 0xF0) | 4
        zaehler['seq'] += 1
    elif code == 0xB5 and b[i + 4] >> 4 == 1:         # Sequenz-Erweiterung: progressive_sequence = 0
        b[i + 5] &= ~0x08 & 0xFF
    elif code == 0xB8:                                # GOP: temporal_reference beginnt neu
        basis += groesster_tr + 1
        groesster_tr = -1
    elif code == 0x00:
        tr = b[i + 4] << 2 | b[i + 5] >> 6
        groesster_tr = max(groesster_tr, tr)
        bild = basis + tr
        zaehler['bilder'] += 1
    elif code == 0xB5 and b[i + 4] >> 4 == 8 and bild is not None:   # Bildkodierungs-Erweiterung
        tff, rff = MUSTER[bild % 4]
        b[i + 7] = (b[i + 7] & 0x7D) | (tff << 7) | (rff << 1)
        b[i + 8] |= 0x80                              # progressive_frame
        zaehler['ext'] += 1
        zaehler['rff'] += rff
        bild = None
    i += 4
open(sys.argv[2], 'wb').write(b)
print(f"Sequenzkoepfe {zaehler['seq']}, Bilder {zaehler['bilder']}, Erweiterungen {zaehler['ext']}, davon RFF {zaehler['rff']}")
