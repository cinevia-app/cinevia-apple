#!/usr/bin/env python3
"""Fails when a test was skipped that is not on the allow list.

    swift test --xunit-output test-results-core.xml
    python3 -I scripts/check-skipped-tests.py test-results-core.xml ...

swift writes the Swift Testing results to <name>-swift-testing.xml next to the given name; that file is read. A missing or
empty report is an error too: then nothing is known about the tests.

Allow list (scripts/allowed-skips.txt), one test per line, then `|` and the reason:

    CineviaCoreTests.DVDTests/gattacaStructure() | real disc image in ~/Testdaten

An entry is exact, without wildcards. It may name a test that runs on this machine; an entry whose test does not exist
any more (its module is in the reports, the test is not) is an error, so that the list does not grow old.

Exit 0 when all is well, 1 with the names otherwise, 2 for a wrong call or list.
"""

import argparse
import os
import sys
import xml.etree.ElementTree as ElementTree

HERE = os.path.dirname(os.path.abspath(__file__))


class ListError(Exception):
    pass


def read_list(path):
    allowed = {}
    with open(path, encoding="utf-8") as f:
        for number, line in enumerate(f, 1):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            test, bar, reason = (x.strip() for x in line.partition("|"))
            if not bar or not reason or "/" not in test:
                raise ListError("%s:%d: expected `Module.Suite/test() | reason`" % (path, number))
            if test in allowed:
                raise ListError("%s:%d: %s is there twice" % (path, number, test))
            allowed[test] = reason
    return allowed


def report_file(path):
    base, extension = os.path.splitext(path)
    if base.endswith("-swift-testing"):
        return path
    return base + "-swift-testing" + extension


def read_report(path):
    """[(test, reason of the skip or None)]"""
    out = []
    for case in ElementTree.parse(path).getroot().iter("testcase"):
        skipped = case.find("skipped")
        reason = None if skipped is None else (skipped.text or "").strip() or "no reason given"
        out.append(("%s/%s" % (case.get("classname"), case.get("name")), reason))
    return out


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--allow", default=os.path.join(HERE, "allowed-skips.txt"), help="allow list")
    p.add_argument("reports", nargs="+", metavar="REPORT")
    a = p.parse_args()
    try:
        allowed = read_list(a.allow)
    except (ListError, OSError) as e:
        print("ERROR %s" % e)
        return 2

    errors, ran, skipped = [], set(), {}
    for name in a.reports:
        path = report_file(name)
        try:
            cases = read_report(path)
        except OSError:
            errors.append("%s: no report, the tests did not run to the end" % path)
            continue
        except ElementTree.ParseError as e:
            errors.append("%s: not readable: %s" % (path, e))
            continue
        if not cases:
            errors.append("%s: no test in the report (filter without a match?)" % path)
        for test, reason in cases:
            if reason is None:
                ran.add(test)
            else:
                skipped[test] = reason
    for test in ran:       # the same test in two reports (parallel and serial step): it counts where it ran
        skipped.pop(test, None)

    unexpected = sorted(t for t in skipped if t not in allowed)
    if unexpected:
        errors.append("%d skipped, not in %s:" % (len(unexpected), os.path.basename(a.allow)))
        errors += ["  %s (%s)" % (t, skipped[t]) for t in unexpected]
    known = ran | set(skipped)
    modules = {t.split(".")[0] for t in known}
    gone = sorted(t for t in allowed if t.split(".")[0] in modules and t not in known)
    if gone:
        errors.append("in %s, but there is no such test any more:" % os.path.basename(a.allow))
        errors += ["  " + t for t in gone]

    print("%d tests ran, %d skipped, %d of them allowed" % (len(ran), len(skipped), len(skipped) - len(unexpected)))
    for e in errors:
        print(e if e.startswith("  ") else "ERROR " + e)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
