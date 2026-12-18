#!/usr/bin/env python3
"""Checks docs/store/texte-*.md against the lengths of App Store Connect.

Sections are recognized by the limit in the heading: "## Subtitle (30 characters)".
The placeholders {{Produkt}} and {{Server}} count with the length from PRODUCT_LENGTH (default 12).
Keywords: comma-separated, without a space after the comma.
Usage: python3 scripts/store-texts.py  (exit 1 on findings)
"""
import glob, os, re, sys

placeholder_length = int(os.environ.get("PRODUCT_LENGTH", "12"))
findings = 0
for file in sorted(glob.glob(os.path.join(os.path.dirname(__file__), "..", "docs", "store", "texte-*.md"))):
    text = open(file, encoding="utf-8").read()
    for heading, limit, body in re.findall(r"^## (.+?) \((\d+) [^)]*\)\n(.*?)(?=^## |\Z)", text, re.S | re.M):
        value = body.strip()
        n = len(re.sub(r"\{\{\w+\}\}", "x" * placeholder_length, value))
        line = f"{os.path.basename(file)}: {heading}: {n}/{limit}"
        if n > int(limit):
            line += "  TOO LONG"; findings += 1
        # Keyword section in the English and the German text ("Schl" as in its German heading)
        if "Keyword" in heading or "Schl" in heading:
            if ", " in value:
                line += "  space after comma"; findings += 1
        print(line)
print(f"{findings} findings")
sys.exit(1 if findings else 0)
