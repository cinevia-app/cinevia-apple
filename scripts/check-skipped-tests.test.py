#!/usr/bin/env python3
"""Tests of scripts/check-skipped-tests.py: python3 -I scripts/check-skipped-tests.test.py"""

import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))

# As written by `swift test --xunit-output` (Swift 6.4): with and without a reason, and a skipped suite as its tests
REPORT = """<?xml version="1.0" encoding="UTF-8"?>
<testsuites>
  <testsuite name="TestResults" errors="0" tests="2" failures="0" skipped="3" time="0.1">
    <testcase classname="AppTests.Discs" name="realDisc()" ><skipped /></testcase>
    <testcase classname="AppTests.Discs" name="files(_:)" ><skipped>No test cases found.</skipped></testcase>
    <testcase classname="AppTests.Media" name="remux()" ><skipped>no ffmpeg</skipped></testcase>
    <testcase classname="AppTests.Media" name="names()" time="0.1" />
    <testcase classname="AppTests.Media" name="fails()" time="0.1" ><failure message="1 == 2" /></testcase>
  </testsuite>
</testsuites>
"""
RAN = '<testsuites><testsuite><testcase classname="AppTests.Media" name="remux()" time="1" /></testsuite></testsuites>'
DISCS = "AppTests.Discs/realDisc() | real disc\nAppTests.Discs/files(_:) | real discs\n"


class CheckSkippedTests(unittest.TestCase):
    def run_check(self, allow, *reports, names=None):
        with tempfile.TemporaryDirectory() as d:
            with open(d + "/allow.txt", "w") as f:
                f.write(allow)
            for i, content in enumerate(reports):
                with open("%s/r%d-swift-testing.xml" % (d, i), "w") as f:
                    f.write(content)
            names = names or ["%s/r%d.xml" % (d, i) for i in range(len(reports))]
            r = subprocess.run([sys.executable, "-I", HERE + "/check-skipped-tests.py", "--allow", d + "/allow.txt"] + names,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
            return r.returncode, r.stdout

    def test_unlisted_skip_is_red_and_named(self):
        code, text = self.run_check(DISCS, REPORT)
        self.assertEqual(code, 1, text)
        self.assertIn("AppTests.Media/remux() (no ffmpeg)", text)
        self.assertNotIn("realDisc", text)

    def test_listed_skips_are_green(self):
        code, text = self.run_check(DISCS + "# comment\n\nAppTests.Media/remux() | why not\n", REPORT)
        self.assertEqual((code, text.strip()), (0, "2 tests ran, 3 skipped, 3 of them allowed"))

    def test_test_without_arguments_counts_as_skipped(self):
        code, text = self.run_check("AppTests.Discs/realDisc() | real disc\nAppTests.Media/remux() | x\n", REPORT)
        self.assertEqual(code, 1, text)
        self.assertIn("AppTests.Discs/files(_:) (No test cases found.)", text)

    def test_ran_in_the_other_report(self):
        self.assertEqual(self.run_check(DISCS, REPORT, RAN)[0], 0)

    def test_missing_and_empty_and_broken_report_are_red(self):
        code, text = self.run_check("", names=["/nowhere/a.xml"])
        self.assertEqual(code, 1)
        self.assertIn("/nowhere/a-swift-testing.xml: no report", text)
        self.assertEqual(self.run_check("", "<testsuites></testsuites>")[0], 1)
        self.assertEqual(self.run_check("", "<testsuites>")[0], 1)

    def test_entry_without_a_test_is_red_only_for_modules_in_the_reports(self):
        listed = DISCS + "AppTests.Media/remux() | x\n"
        code, text = self.run_check(listed + "AppTests.Media/renamed() | x\n", REPORT)
        self.assertEqual(code, 1)
        self.assertIn("AppTests.Media/renamed()", text)
        self.assertEqual(self.run_check(listed + "OtherTests.Media/renamed() | x\n", REPORT)[0], 0)

    def test_entry_needs_a_reason_and_is_exact(self):
        self.assertEqual(self.run_check("AppTests.Media/remux()\n", REPORT)[0], 2)
        self.assertEqual(self.run_check("AppTests.Media/remux() |\n", REPORT)[0], 2)
        self.assertEqual(self.run_check(DISCS + DISCS, REPORT)[0], 2)
        self.assertEqual(self.run_check(DISCS + "AppTests.Media/* | all\n", REPORT)[0], 1)

    def test_the_real_list_is_valid_and_keeps_the_media_tests_out(self):
        code, text = self.run_check("", REPORT)     # the script itself runs
        self.assertEqual(code, 1)
        with open(HERE + "/allowed-skips.txt", encoding="utf-8") as f:
            real = f.read()
        self.assertNotEqual(self.run_check(real, REPORT)[0], 2)
        for never in ("titleIdentityAndSidecar", "smoothAndConvertAudio"):
            self.assertNotIn(never, real)


if __name__ == "__main__":
    unittest.main()
