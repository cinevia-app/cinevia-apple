#!/usr/bin/env python3
"""Erzeugt CineviaEngine/Sources/DTSCore/DTSTables.swift aus ETSI TS 102 114 V1.6.1 (2019-08),
Anhang D. Eingabe ist der Text der oeffentlichen PDF (pdftotext -layout ts_102114v010601p.pdf ts.txt).

    werkzeuge/dts-tabellen.py ts.txt > CineviaEngine/Sources/DTSCore/DTSTables.swift

Geprueft wird: Index-Tabellen lueckenlos, jede Huffman-Tabelle vollstaendig (Kraft-Summe 1), praefixfrei und
mit der erwarteten Zahl von Stufen. Zwei Druckfehler der V1.6.1 werden korrigiert (siehe unten).
Nicht enthalten, weil die Norm sie nicht abdruckt: D.10.1 (ADPCM-VQ) und D.10.2 (HF-VQ).
"""
import re, sys

lines = open(sys.argv[1], encoding='utf-8').read().split('\n')
def L(a, b): return lines[a - 1:b]
def num(s): return float(s.replace(',', '.').replace(' ', ''))
def find(pattern, start=1):
    for i in range(start - 1, len(lines)):
        if re.match(pattern, lines[i]) and '.....' not in lines[i]: return i + 1
    sys.exit('nicht gefunden: ' + pattern)

d11 = find(r'^D\.1\.1\s'); d12 = find(r'^D\.1\.2\s'); d2 = find(r'^D\.2\s', d12)
d22 = find(r'^D\.2\.2\s', d2); d3 = find(r'^D\.3\s', d22); d4 = find(r'^D\.4\s', d3)
d5 = find(r'^D\.5\s', d4); d6 = find(r'^D\.6\s', d5); d8 = find(r'^D\.8\s', d6); d9 = find(r'^D\.9\s', d8)

def index_table(a, b, n):
    t = {}
    for l in L(a, b):
        for m in re.finditer(r'(\d+)\s+(\d+)\s+\d+,\d', l):
            t[int(m.group(1))] = int(m.group(2))
    assert sorted(t) == list(range(n)), (a, sorted(t))
    return [t[i] for i in range(n)]

def step(a, b):
    t = {}
    for l in L(a, b):
        m = re.match(r'\s*(\d+)\s+(\d+)\s+\d', l)
        if m: t[int(m.group(1))] = int(m.group(2))
    assert sorted(t) == list(range(27)), sorted(t)
    return [t[i] for i in range(27)]

rms6 = index_table(d11, d12 - 1, 63)
rms7 = index_table(d12, d2 - 1, 125)
step_lossy = step(d2, d22 - 1)
step_lossless = step(d22, d3 - 1)
t = {}
for l in L(d3, d4 - 1):
    for m in re.finditer(r'(\d+)\s+(\d+,\d+|\d+)(?=\s|$)', l):
        t[int(m.group(1))] = num(m.group(2))
assert sorted(t) == list(range(129)), sorted(t)
joint = [t[i] for i in range(129)]

# D.5: Tabellen stehen einzeln, nebeneinander oder ueber Seiten verteilt; Zeilen = (Stufe, Laenge, Code)-Tripel,
# zugeordnet nach der Spaltenposition der Tabellenueberschrift.
huff, active, last_header = {}, [], -10
for i, l in enumerate(L(d5, d6 - 1)):
    names = [(m.group(1), m.start()) for m in re.finditer(r'Table ([A-Z]+\d+)', l)]
    if names:
        active = (active if i - last_header <= 2 else []) + names
        last_header = i
        for n, _ in names: huff.setdefault(n, [])
        continue
    if 'ETSI' in l or not active or re.match(r'\s*D\.\d', l): continue
    toks = [(m.group(0), m.start()) for m in re.finditer(r'-?\d+(?: \d{3})*', l)]
    if len(toks) < 3 or len(toks) % 3: continue
    for k in range(0, len(toks), 3):
        (v, p), (ln, _), (c, _) = toks[k:k + 3]
        name = active[0][0] if len(active) == 1 else min(active, key=lambda a: abs(a[1] - p))[0]
        huff[name].append((int(v), int(ln), int(c.replace(' ', ''))))

# Druckfehler in V1.6.1: D65 ohne +-31/+-32 (in V1.2.1 vorhanden), D129 zweimal 37 (das zweite ist -37)
assert not any(abs(v) >= 31 for v, _, _ in huff['D65'])
huff['D65'] += [(31, 15, 28851), (-31, 15, 28850), (32, 15, 28849), (-32, 15, 28848)]
huff['D129'] = [(-37 if (v, c) == (37, 1581) else v, ln, c) for v, ln, c in huff['D129']]

for name, rows in huff.items():
    size = int(re.sub(r'^[A-Z]+', '', name))
    s = sorted(format(c, '0%db' % ln) for _, ln, c in rows)
    assert len(rows) == size and len(set(v for v, _, _ in rows)) == size, name
    assert sum(2.0 ** -ln for _, ln, _ in rows) == 1.0, name
    assert all(c < (1 << ln) for _, ln, c in rows), name
    assert all(not s[j + 1].startswith(s[j]) for j in range(len(s) - 1)), name
assert len(huff) == 62, len(huff)

qmf = {}
for l in L(d8, d9 - 1):
    m = re.match(r'\s*(\d+)' + r'\s+(-?\d,\d+e[-+]\d+)' * 4, l)
    if m: qmf[int(m.group(1))] = [num(m.group(k)) for k in range(2, 6)]
assert sorted(qmf) == list(range(512))

def ints(xs, per=16):
    return ',\n'.join('        ' + ', '.join(str(x) for x in xs[i:i + per]) for i in range(0, len(xs), per))
def floats(xs, per=6):
    return ',\n'.join('        ' + ', '.join(repr(float(x)) for x in xs[i:i + per]) for i in range(0, len(xs), per))

o = []
o.append('// Erzeugt von werkzeuge/dts-tabellen.py aus ETSI TS 102 114 V1.6.1 (2019-08), Anhang D. Nicht von Hand aendern.')
o.append('// Korrigierte Druckfehler: D65 um +-31/+-32 ergaenzt (wie V1.2.1), in D129 das zweite "37" als -37.')
o.append('// Fehlen in der Norm: D.10.1 (ADPCM-Koeffizienten) und D.10.2 (Hochfrequenz-VQ).\n')
o.append('enum DTSTables {')
o.append('    /// D.1.1 Skalenfaktoren 6 Bit (Index 0...62)\n    static let rms6: [Int32] = [\n%s,\n    ]' % ints(rms6))
o.append('    /// D.1.2 Skalenfaktoren 7 Bit (Index 0...124)\n    static let rms7: [Int32] = [\n%s,\n    ]' % ints(rms7))
o.append('    /// D.2.1 Schrittweite verlustbehaftet, mal 2^22, Index ABITS\n    static let stepLossy: [Int32] = [\n%s,\n    ]' % ints(step_lossy))
o.append('    /// D.2.2 Schrittweite verlustfrei (RATE 0x1F), mal 2^22\n    static let stepLossless: [Int32] = [\n%s,\n    ]' % ints(step_lossless))
o.append('    /// D.3 Skalenfaktor Joint Intensity, Index 0...128 (64 = 1,0)\n    static let joint: [Float] = [\n%s,\n    ]' % floats(joint))
order = sorted(huff, key=lambda n: (int(re.sub(r'^[A-Z]+', '', n)), n))
o.append('    /// D.5 Huffman-Tabellen: je Eintrag (Stufe, Codelaenge, Code)')
o.append('    static let huffmanNames: [String] = [%s]' % ', '.join('"%s"' % n for n in order))
o.append('    static let huffman: [[Int32]] = [')
for n in order:
    flat = [x for row in huff[n] for x in row]
    o.append('        // %s\n        [\n%s,\n        ],' % (n, ',\n'.join('            ' + ', '.join(str(x) for x in flat[i:i + 15]) for i in range(0, len(flat), 15))))
o.append('    ]')
for k, name, doc in ((0, 'qmfPerfect', 'D.8 32-Band-Synthese, perfekte Rekonstruktion (FILTS 1)'),
                     (1, 'qmfLossy', 'D.8 32-Band-Synthese, nicht perfekt (FILTS 0)'),
                     (2, 'lfe64', 'D.8 LFE-Interpolation 64-fach (LFF 2)'),
                     (3, 'lfe128', 'D.8 LFE-Interpolation 128-fach (LFF 1)')):
    o.append('    /// %s\n    static let %s: [Float] = [\n%s,\n    ]' % (doc, name, floats([qmf[i][k] for i in range(512)])))
o.append('}')
print('\n'.join(o))
