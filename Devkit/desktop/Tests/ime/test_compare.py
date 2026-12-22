from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class CompareTests(unittest.TestCase):
    step = "LoomDesktop: step convert\n"
    field = 'LoomDesktop: field 1 "日" selection 1..1 marked none undo 1 caret 2 3 1 12\n'

    def run_compare(self, left, right):
        with tempfile.TemporaryDirectory() as directory:
            paths = [Path(directory, name) for name in ("linux.log", "windows.log")]
            for path, trace in zip(paths, (left, right)):
                path.write_text(trace, encoding="utf-8")
            return subprocess.run([sys.executable, Path(__file__).with_name("check.py"), "compare", *paths],
                                  capture_output=True, encoding="utf-8")

    def test_without_comparable_field_states(self):
        for trace in ("", self.step, self.step + self.field.replace("marked none", "marked 0..1")):
            with self.subTest(trace=trace):
                result = self.run_compare(trace, trace)
                self.assertEqual(result.returncode, 1)
                self.assertIn("linux.log", result.stderr)
                self.assertIn("windows.log", result.stderr)

    def test_matching_and_differing_field_states(self):
        trace = self.step + self.field
        self.assertEqual(self.run_compare(trace, trace).returncode, 0)
        self.assertEqual(self.run_compare(trace, trace.replace("undo 1", "undo 2")).returncode, 1)

    def test_only_the_empty_side_is_reported(self):
        trace = self.step + self.field
        for left, right, missing, present in ((self.step, trace, "linux.log", "windows.log"),
                                              (trace, self.step, "windows.log", "linux.log")):
            with self.subTest(missing=missing):
                result = self.run_compare(left, right)
                self.assertEqual(result.returncode, 1)
                self.assertIn(missing, result.stderr)
                self.assertNotIn(present, result.stderr)
