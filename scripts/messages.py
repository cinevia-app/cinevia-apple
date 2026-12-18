#!/usr/bin/env python3
"""Server message codes for the app: string catalog App/Shared/ServerMessages.xcstrings (table "ServerMessages").

    scripts/messages.py generate     # write the catalog from scripts/messages/translations.json
    scripts/messages.py check        # every server code translated, same placeholders, catalog up to date (exit 1)

The server's codes and English templates are in Dependencies/cinevia/CineviaProtocol/.../MessageCatalog+English.swift
(protocol/messages.md, protocol v2). translations.json holds [German with umlauts, English] per code; `{name}` as on
the server, the app fills in the values (ServerMessage.swift). Entries with a dot in the name are additions of the app.
New server codes: check names them; add them to translations.json, then generate. The catalog's source language is
English.
"""
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SERVER = os.path.join(ROOT, "Dependencies/cinevia/CineviaProtocol/Sources/CineviaProtocol/MessageCatalog+English.swift")
TRANSLATIONS = os.path.join(HERE, "messages", "translations.json")
CATALOG = os.path.join(ROOT, "App/Shared/ServerMessages.xcstrings")


def server():
    s = open(SERVER, encoding="utf-8").read()
    return dict(re.findall(r'^        "([a-z0-9_]+)": "((?:[^"\\]|\\.)*)",?$', s, re.M))


def names(t):
    return set(re.findall(r"\{([a-z0-9_]+)\}", t))


def catalog(u):
    strings = {}
    for code in sorted(u):
        de, en = u[code]
        strings[code] = {"extractionState": "manual", "localizations": {
            "de": {"stringUnit": {"state": "translated", "value": de}},
            "en": {"stringUnit": {"state": "translated", "value": en}}}}
    return json.dumps({"sourceLanguage": "en", "strings": strings, "version": "1.0"}, ensure_ascii=False, indent=2,
                      separators=(",", " : ")) + "\n"


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("generate", "check"):
        sys.exit(__doc__)
    s = server()
    u = json.load(open(TRANSLATIONS, encoding="utf-8"))
    findings = []
    for code, template in s.items():
        if code not in u:
            findings.append("missing: %s (%s)" % (code, template))
            continue
        for language, t in zip(("de", "en"), u[code]):
            if names(t) != names(template):
                findings.append("placeholders %s %s: %s instead of %s" % (code, language, sorted(names(t)), sorted(names(template))))
    for code in u:
        if code not in s and "." not in code:
            findings.append("no longer on the server: %s" % code)
    if sys.argv[1] == "generate":
        open(CATALOG, "w", encoding="utf-8").write(catalog(u))
        print("%d entries in %s" % (len(u), os.path.relpath(CATALOG, ROOT)))
    elif not os.path.exists(CATALOG) or open(CATALOG, encoding="utf-8").read() != catalog(u):
        findings.append("catalog out of date: scripts/messages.py generate")
    for f in findings:
        print(f)
    print("%d codes on the server, %d translated, %d findings" % (len(s), len([c for c in u if c in s]), len(findings)))
    sys.exit(1 if findings else 0)


if __name__ == "__main__":
    main()
