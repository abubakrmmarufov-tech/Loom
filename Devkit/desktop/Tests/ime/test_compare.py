from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
import tempfile
import unittest


if __package__:
    from .check import compare
else:
    from check import compare


class CompareTests(unittest.TestCase):
    step = "LoomDesktop: step convert\n"
    field = 'LoomDesktop: field 1 "日" selection 1..1 marked none undo 1 caret 2 3 1 12\n'

    def run_compare(self, left, right):
        with tempfile.TemporaryDirectory() as directory:
            paths = [Path(directory, name) for name in ("linux.log", "windows.log")]
            for path, trace in zip(paths, (left, right)):
                path.write_text(trace, encoding="utf-8")
            errors = StringIO()
            with redirect_stdout(StringIO()), redirect_stderr(errors):
                failed = compare(*paths)
            return failed, errors.getvalue()

    def test_without_comparable_field_states(self):
        for trace in ("", self.step, self.step + self.field.replace("marked none", "marked 0..1")):
            with self.subTest(trace=trace):
                failed, errors = self.run_compare(trace, trace)
                self.assertTrue(failed)
                self.assertIn("linux.log", errors)
                self.assertIn("windows.log", errors)

    def test_matching_and_differing_field_states(self):
        trace = self.step + self.field
        self.assertFalse(self.run_compare(trace, trace)[0])
        self.assertTrue(self.run_compare(trace, trace.replace("undo 1", "undo 2"))[0])

    def test_only_the_empty_side_is_reported(self):
        trace = self.step + self.field
        for left, right, missing, present in ((self.step, trace, "linux.log", "windows.log"),
                                              (trace, self.step, "windows.log", "linux.log")):
            with self.subTest(missing=missing):
                failed, errors = self.run_compare(left, right)
                self.assertTrue(failed)
                self.assertIn(missing, errors)
                self.assertNotIn(present, errors)
