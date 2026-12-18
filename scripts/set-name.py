#!/usr/bin/env python3
"""Set the product name for the release in all central places in one step.

    python3 scripts/set-name.py                 # only show what is where
    python3 scripts/set-name.py "New Name"      # set it (then xcodegen generate)
    python3 scripts/set-name.py "New Name" --scheme newname   # fix the URL scheme

Set are:
  project.yml          CINEVIA_PRODUCT_NAME (from it PRODUCT_NAME, CFBundleDisplayName on all platforms,
                       Produkt.name in the code, texts "Allow <Name> to use the local network")
                       CINEVIA_URL_SCHEME only with --scheme or if the name gives no valid scheme
  release/release.env  APP_NAME (<Name>.app), ARTIFACT_BASENAME (DMG name, without spaces)
  release/RELEASE_NOTES.md, .en.md   H1 "# <Name> <Version> (Build <n>)" (the hook checks it against project.yml)
Not touched (the owner's own decision): bundle ID, schemes/targets (Cinevia-iOS etc.), project file,
Bonjour services, MCP service name, package names. Store texts carry the placeholder {{Produkt}}
(check the length: PRODUCT_LENGTH=<n> python3 scripts/store-texts.py).
--root DIR works on a copy (test).
"""
import argparse
import pathlib
import re
import sys

VALID_SCHEME = re.compile(r"^[a-z][a-z0-9+.-]*$")


def read(p):
    return p.read_text(encoding="utf-8")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("name", nargs="?")
    ap.add_argument("--scheme", help="URL scheme of the deep links (default: the name in lower case, derived)")
    ap.add_argument("--root", default=str(pathlib.Path(__file__).resolve().parent.parent))
    a = ap.parse_args()
    w = pathlib.Path(a.root)
    yml, env = w / "project.yml", w / "release/release.env"
    notes = [w / "release/RELEASE_NOTES.md", w / "release/RELEASE_NOTES.en.md"]

    y = read(yml)
    m = re.search(r'^(\s*CINEVIA_PRODUCT_NAME:\s*)"?([^"#\n]*?)"?(\s*(#.*)?)$', y, re.M)
    s = re.search(r'^(\s*CINEVIA_URL_SCHEME:\s*)(\S+)', y, re.M)
    if not m or not s:
        sys.exit("project.yml: CINEVIA_PRODUCT_NAME or CINEVIA_URL_SCHEME not found")
    old = m.group(2).strip()
    e = read(env)

    def show():
        print(f"project.yml        CINEVIA_PRODUCT_NAME: {re.search(r'^\s*CINEVIA_PRODUCT_NAME:\s*(.*)$', read(yml), re.M).group(1)}")
        print(f"project.yml        CINEVIA_URL_SCHEME: {re.search(r'^\s*CINEVIA_URL_SCHEME:\s*(\S+)', read(yml), re.M).group(1)}")
        for k in ("APP_NAME", "ARTIFACT_BASENAME"):
            print(f"release.env        {k}={re.search(rf'^{k}=(\"[^\"]*\")', read(env), re.M).group(1)}")
        for n in notes:
            print(f"{n.relative_to(w)}  {read(n).splitlines()[0]}")

    if not a.name:
        show()
        return
    new = a.name.strip()
    if not new or any(c in new for c in '"#$()\n/\\'):
        sys.exit("Name empty or with characters that break project.yml or file names (\" # $ ( ) / \\)")
    scheme = a.scheme
    if scheme is None and not VALID_SCHEME.match(new.lower()):
        sys.exit(f"\"{new.lower()}\" is not a valid URL scheme: give --scheme <lower case, a-z0-9+.->")
    if scheme is not None and not VALID_SCHEME.match(scheme):
        sys.exit(f"--scheme {scheme}: only a-z, 0-9, + . - and starting with a letter")

    value = f'"{new}"' if " " in new else new
    y = re.sub(r'^(\s*CINEVIA_PRODUCT_NAME:\s*)"?[^"#\n]*?"?(\s*(#.*)?)$', lambda x: x.group(1) + value + x.group(2),
               y, count=1, flags=re.M)
    if scheme is not None:
        y = re.sub(r'^(\s*CINEVIA_URL_SCHEME:\s*)\S+', lambda x: x.group(1) + scheme, y, count=1, flags=re.M)
    yml.write_text(y, encoding="utf-8")

    file_name = re.sub(r"\s+", "-", new)
    e = re.sub(r'^APP_NAME="[^"]*"', f'APP_NAME="{new}"', e, count=1, flags=re.M)
    e = re.sub(r'^ARTIFACT_BASENAME="[^"]*"', f'ARTIFACT_BASENAME="{file_name}"', e, count=1, flags=re.M)
    env.write_text(e, encoding="utf-8")

    for n in notes:
        t = read(n)
        lines = t.split("\n")
        if not lines[0].startswith(f"# {old} "):
            sys.exit(f"{n.relative_to(w)}: H1 does not start with \"# {old} \": {lines[0]}")
        lines[0] = f"# {new} " + lines[0][len(f"# {old} "):]
        n.write_text("\n".join(lines), encoding="utf-8")

    print(f"Name \"{old}\" -> \"{new}\"" + (f", URL scheme {scheme}" if scheme else ", URL scheme derived (name in lower case)"))
    show()
    print("Next: xcodegen generate, builds, JKS_DRY_RUN=true bash release/hooks/pre-package.sh, "
          "PRODUCT_LENGTH=%d python3 scripts/store-texts.py" % len(new))


if __name__ == "__main__":
    main()
