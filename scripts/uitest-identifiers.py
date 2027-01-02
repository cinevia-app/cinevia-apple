#!/usr/bin/env python3
"""UI tests ask only for names that exist (regression list BIB-020). Pure text search, no simulator.

After a rename a UI test that still asks for the old name does not fail where the mistake is: it runs into a
timeout, or it finds nothing and skips itself, and nobody looks. This check compares the texts in App/UITests-*
with what app, protocol and demo catalog know today:

  identifier    accessibility identifiers and control API elements  ->  text literals in App/ (without the tests)
  kind          `kind=…` in requests, `["kind"] as? String == "…"`  ->  enum values of CineviaProtocol, kinds of the app
  field         keys of JSON bodies written as text                 ->  names in protocol/openapi.yaml, control API
  gesture       "Sprung per …" (skip indicator in GET /view)        ->  `touchGesture: "…"` in the app
  server        `server=srv-…` in links                             ->  server_id of the example server
  series        `ser-<number>`                                      ->  tmdb_id in the demo catalog
  call          `TEST_RUNNER_CINEVIA_…` and `-only-testing:…/Class` ->  variables the tests read, classes of the tests
                in comments and scripts/ (a wrong one runs nothing or skips, and looks green)
  token         "Bearer …" for the app's control API                ->  "-control-token" of the same file

    scripts/uitest-identifiers.py [--root <checkout>]

Exit 1 with file:line for every unknown name. A name that is missing on purpose carries `uitest-identifiers: absent`
in a comment on its line.
"""
import argparse, glob, json, os, re, sys

LITERAL = re.compile(r'"((?:[^"\\]|\\.)*)"')
IDENTIFIER = re.compile(r"[a-z][a-z0-9]*(?:_[a-z0-9]+)*:?")
# Where a test names an identifier: XCUIElementQuery subscripts and `identifier:`, the helpers of the suites, focus
# comparisons (hasPrefix) and the control API's `activate`
QUERY = re.compile(r'(?:\b(?:element|elementWithID|begins|first|find|tap|waitFor|scrollTo|pressButton|enterText|item)\(\s*[\w.]+,\s*'
                   r'|\b(?:buttons|textFields|staticTexts|switches|otherElements|images|sliders|searchFields)\[\s*'
                   r'|\bidentifier:\s*|"activate":\s*)"((?:[^"\\]|\\.)*)"')
PREDICATE = re.compile(r"identifier\s*==\s*'([^']+)'")
BEGINNING = re.compile(r"""identifier\s+BEGINSWITH\s*'([^']+)'|\bhasPrefix\(\s*"((?:[^"\\]|\\.)*)\"""")
KIND = re.compile(r'[?&]kind=([a-z_]+)|\["kind"\] as\? String [!=]= "([a-z_]+)"')
BODY = re.compile(r'#"(\{.*?\})"#')
GESTURE = re.compile(r"Sprung per ([a-z_]+)")
SERVER = re.compile(r"server=(srv-[a-z0-9-]+)")
SERIES = re.compile(r"\bser-(\d+)\b")
BEARER = re.compile(r'"Bearer ([^"\\]+)"')
CONTROL_TOKEN = re.compile(r'"-control-token",\s*"([^"]+)"')
CALL = re.compile(r"TEST_RUNNER_(CINEVIA_[A-Z0-9_]+)|-only-testing:Cinevia-\w+-UITests/(\w+)")
ABSENT = "uitest-identifiers: absent"
# Unknown on purpose: the 404 case of the links
UNKNOWN_SERVER = "srv-does-not-exist"
# Tokens of the demo server and the mocks, not of the app's control API
SERVER_TOKENS = {"demo"}


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def code(text):
    """Without comment lines and trailing comments (`://` in addresses stays)"""
    return "\n".join(re.sub(r"(?:^|(?<=\s))//.*$", "", line) for line in text.split("\n"))


def swift(root, *folders):
    for folder in folders:
        for path in sorted(glob.glob(os.path.join(root, folder, "**", "*.swift"), recursive=True)):
            yield path


def known_names(root):
    """Complete identifiers and beginnings (up to an interpolation) from the app's text literals"""
    names, beginnings = set(), set()
    for path in swift(root, "App"):
        if "/UITests-" in path or os.path.basename(path).startswith("LegacyBuild18"):
            continue
        for literal in LITERAL.findall(code(read(path))):
            names.add(literal)
            if "\\(" in literal:
                beginnings.add(literal.split("\\(")[0])
    # Composed as `identifier + "_qr"`: the ending is a literal of its own
    endings = {n for n in names if re.fullmatch(r"_[a-z_]+", n)}
    return names, beginnings - {""}, endings


def is_known(name, names, beginnings, endings):
    if name in names or name in beginnings:
        return True
    if any(name.endswith(e) and name[: -len(e)] in names for e in endings):
        return True
    head = name.split(":")[0] + ":"
    return ":" in name and any(n.startswith(head) for n in beginnings | names)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    root = os.path.abspath(p.parse_args().root)
    server = os.path.join(root, "Dependencies", "cinevia")
    names, beginnings, endings = known_names(root)
    app = "\n".join(code(read(f)) for f in swift(root, "App") if "/UITests-" not in f)
    gestures = set(re.findall(r'touchGesture: "([a-z_]+)"', app))
    enums = "\n".join(read(os.path.join(server, "CineviaProtocol/Sources/CineviaProtocol", f)) for f in ("Enums.swift", "PlaybackLog.swift"))
    control = "\n".join(code(read(f)) for f in swift(root, "CineviaControl/Sources") if "LegacyV1" not in f)
    kinds = set(re.findall(r'"([a-z0-9_]+)"', code(enums))) | set(re.findall(r'"kind": \.text\("([a-z_]+)"\)', app))
    fields = set(re.findall(r"^\s+([a-z][a-z0-9_]*):", read(os.path.join(server, "protocol/openapi.yaml")), re.M))
    fields |= set(re.findall(r'"([a-z][a-z0-9_]*)": S\.', control))
    messages = set(json.loads(read(os.path.join(root, "App/Shared/ServerMessages.xcstrings")))["strings"])
    example = "\n".join(read(f) for f in swift(server, "CineviaMCP/Sources"))
    servers = set(re.findall(r'serverId: "([^"]+)"', example)) | {UNKNOWN_SERVER}
    catalog = json.dumps(json.loads(read(os.path.join(root, "scripts/demo/catalog.json"))))
    series = set(re.findall(r'"tmdb_id": (\d+)', catalog))
    for what, found in (("app identifiers", names), ("gestures", gestures), ("protocol kinds", kinds),
                        ("protocol fields", fields), ("example server_id", servers - {UNKNOWN_SERVER})):
        if not found:
            sys.exit(f"uitest-identifiers: no {what} found, the check itself is out of date")

    files, checked, unknown = 0, 0, []
    suites = sorted(glob.glob(os.path.join(root, "App", "UITests-*", "*.swift")))
    all_tests = "\n".join(read(f) for f in suites)
    callable_names = set(re.findall(r'"(CINEVIA_[A-Z0-9_]+)"', all_tests)) | set(re.findall(r"class (\w+): XCTestCase", all_tests))
    for path in suites + sorted(glob.glob(os.path.join(root, "scripts", "*.sh"))):
        for number, line in enumerate(read(path).split("\n"), 1):
            for a, b in CALL.findall(line):
                checked += 1
                if (a or b) not in callable_names:
                    unknown.append(f"{os.path.relpath(path, root)}:{number}: unknown call '{a or b}'")
    for path in suites:
        files += 1
        raw = read(path).split("\n")
        lines = code("\n".join(raw)).split("\n")
        tokens = set(CONTROL_TOKEN.findall("\n".join(lines))) | SERVER_TOKENS
        for number, line in enumerate(lines, 1):
            if ABSENT in raw[number - 1]:
                continue
            asked = []
            for name in QUERY.findall(line) + PREDICATE.findall(line):
                name = name.split("\\(")[0]
                if len(name) > 2 and IDENTIFIER.fullmatch(name.split(":")[0]):
                    asked.append(("identifier", name, is_known(name, names, beginnings, endings)))
            for a, b in BEGINNING.findall(line):
                name = (a or b).split("\\(")[0]
                if len(name) > 2 and re.fullmatch(r"[a-z][a-z0-9_]*:?", name):
                    ok = is_known(name, names, beginnings, endings) or any(n.startswith(name) for n in names | beginnings | messages)
                    asked.append(("identifier", name, ok))
            asked += [("kind", a or b, (a or b) in kinds) for a, b in KIND.findall(line)]
            for body in BODY.findall(line):
                asked += [("field", k, k in fields) for k in re.findall(r'"([^"]+)"\s*:', body)]
            asked += [("gesture", g, g in gestures) for g in GESTURE.findall(line)]
            asked += [("server", s, s in servers) for s in SERVER.findall(line)]
            asked += [("series", "ser-" + s, s in series) for s in SERIES.findall(line)]
            asked += [("token", t, t in tokens) for t in BEARER.findall(line)]
            checked += len(asked)
            unknown += [f"{os.path.relpath(path, root)}:{number}: unknown {what} '{name}'" for what, name, ok in asked if not ok]
    for line in unknown:
        print(line)
    print(f"uitest-identifiers: {checked} names in {files} files, {len(unknown)} unknown")
    sys.exit(1 if unknown or not checked else 0)


if __name__ == "__main__":
    main()
