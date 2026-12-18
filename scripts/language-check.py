#!/usr/bin/env python3
"""Language check: all code, identifiers, comments, docs and commit messages are English.

Fails on umlauts/sharp s and on typical German words in every tracked text file, except the files listed in
scripts/language-check/allow.txt (German translations, internal files). In string catalogs (*.xcstrings) only keys,
comments and English values are checked; German translations are allowed there.

    scripts/language-check.py            check the repository
    scripts/language-check.py FILE...    check only these files
Same rules and word lists as cinevia-setup (scripts/language-check.mjs).
"""
import fnmatch
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
BINARY = re.compile(r"\.(png|jpe?g|gif|ico|icns|pdf|zip|gz|tgz|woff2?|ttf|otf|mp4|mkv|mov|m2ts|ts|wav|car|xcassets)$", re.I)
UMLAUT = re.compile("[\u00e4\u00f6\u00fc\u00c4\u00d6\u00dc\u00df]")


def word_list(name):
    with open(os.path.join(HERE, "language-check", name), encoding="utf-8") as f:
        return [l.strip() for l in f if l.strip() and not l.startswith("#")]


STEMS = [s.lower() for s in word_list("german-stems.txt")]
WORDS = {w.lower() for w in word_list("german-words.txt")}
ALLOW = word_list("allow.txt")
# English identifiers of Apple and other APIs that contain a German-looking word (e.g. CryptoKit derRepresentation)
API_NAMES = re.compile(r"\b(?:" + "|".join(map(re.escape, word_list("api-names.txt"))) + r")\b")


def allowed(path):
    for g in ALLOW:
        if fnmatch.fnmatchcase(path, g) or (g.endswith("/**") and path.startswith(g[:-3] + "/")):
            return True
        if g.startswith("**/") and fnmatch.fnmatchcase(os.path.basename(path), g[3:]):
            return True
    return False


def tokens(line):
    out = []
    for w in re.split(r"[^A-Za-z]+", API_NAMES.sub(" ", line)):
        out += [t for t in re.split(r"(?<=[a-z])(?=[A-Z])", w) if t]
    return out


# ISO 639 codes that are German words as well (undetermined, Japanese), only as a quoted value
LANGUAGE_CODES = re.compile(r"""(["'])(?:und|ja)\1""")  # language-check: german-data


def check_path(path, findings):
    """File and folder names are checked like a line (same rule as the server repository's check)."""
    for t in tokens(path):
        low = t.lower()
        if next((s for s in STEMS if low.startswith(s)), None) or low in WORDS:
            findings.append(f'{path}: German name "{t}" in the path')


def check_lines(path, lines, findings):
    for i, line in enumerate(lines, 1):
        where = f"{path}:{i}"
        # Data that must stay German (external file names, ids of other systems) carries this marker
        if "language-check: german-data" in line:
            continue
        line = LANGUAGE_CODES.sub(" ", line)
        m = UMLAUT.search(line)
        if m:
            findings.append(f'{where}: umlaut "{m.group(0)}"')
        for t in tokens(line):
            low = t.lower()
            stem = next((s for s in STEMS if low.startswith(s)), None)
            if stem:
                findings.append(f'{where}: German word "{t}" (stem {stem})')
            elif low in WORDS and t != t.upper():
                findings.append(f'{where}: German word "{t}"')


def catalog_lines(text):
    """Keys, comments and English values of a string catalog; German translations are allowed."""
    d = json.loads(text)
    out = []
    for key, entry in d.get("strings", {}).items():
        out.append(key)
        if entry.get("comment"):
            out.append(entry["comment"])
        out.append(json.dumps(entry.get("localizations", {}).get("en", {}), ensure_ascii=False))
    return out


def main(argv):
    if argv:
        files = [os.path.relpath(os.path.abspath(f), ROOT) for f in argv]
    else:
        files = subprocess.check_output(["git", "ls-files", "--cached", "--others", "--exclude-standard"],
                                        cwd=ROOT, text=True).split("\n")
    findings = []
    for path in filter(None, files):
        if BINARY.search(path) or allowed(path) or os.path.isdir(os.path.join(ROOT, path)):
            continue
        try:
            with open(os.path.join(ROOT, path), encoding="utf-8") as f:
                text = f.read()
        except (UnicodeDecodeError, FileNotFoundError, IsADirectoryError):
            continue
        lines = catalog_lines(text) if path.endswith(".xcstrings") else text.split("\n")
        check_path(path, findings)
        check_lines(path, lines, findings)
    if findings:
        print("\n".join(findings), file=sys.stderr)
        print(f"\nlanguage-check: {len(findings)} finding(s). Code and docs are English; German belongs only in the "
              "files of scripts/language-check/allow.txt.", file=sys.stderr)
        return 1
    print("language-check: 0 findings")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
