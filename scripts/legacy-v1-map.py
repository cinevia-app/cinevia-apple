#!/usr/bin/env python3
"""Generates CineviaControl/Sources/CineviaControl/LegacyV1/LegacyV1+Map.swift from the server's
protocol/legacy-v1-map.tsv (submodule Dependencies/cinevia), the same table the server's LegacyV1 layer uses.

  python3 scripts/legacy-v1-map.py          write the Swift file
  python3 scripts/legacy-v1-map.py --check  exit 1 if the Swift file is out of date (CI)
"""
import json, os, sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
tsv = os.path.join(root, "Dependencies", "cinevia", "protocol", "legacy-v1-map.tsv")
out = os.path.join(root, "CineviaControl", "Sources", "CineviaControl", "LegacyV1", "LegacyV1+Map.swift")
MARK = " // wire-compat for servers before 2.0.0, remove after 2.0.0"
SECTIONS = [("key", "keys", "v1 -> v2 key names."), ("value", "values", "v1 -> v2 enum values and codes."),
            ("segment", "segments", "v1 -> v2 path segments.")]

rows = {}
for line in open(tsv, encoding="utf-8"):
    if line.startswith("#") or not line.strip():
        continue
    kind, old, new = line.rstrip("\n").split("\t")[:3]
    rows.setdefault(kind, {})[old] = new

text = ["// Generated from Dependencies/cinevia/protocol/legacy-v1-map.tsv (v1 name -> v2 name) by", 
        "// scripts/legacy-v1-map.py. Do not edit.", "", "extension LegacyV1 {"]
for kind, name, doc in SECTIONS:
    text.append(f"    /// {doc}")
    text.append(f"    static let {name}: [String: String] = [")
    for old in sorted(rows.get(kind, {})):
        text.append(f"        {json.dumps(old, ensure_ascii=False)}: {json.dumps(rows[kind][old], ensure_ascii=False)},{MARK}")
    text.append("    ]")
    text.append("")
text[-1] = "}"
result = "\n".join(text) + "\n"

if "--check" in sys.argv:
    current = open(out, encoding="utf-8").read() if os.path.exists(out) else ""
    if current != result:
        sys.exit("LegacyV1+Map.swift is out of date: run python3 scripts/legacy-v1-map.py")
    print("LegacyV1+Map.swift is up to date")
else:
    open(out, "w", encoding="utf-8").write(result)
