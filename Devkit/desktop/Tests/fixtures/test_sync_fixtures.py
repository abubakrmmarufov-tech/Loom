import pathlib
import runpy
import tempfile
import unittest


closure = runpy.run_path(str(pathlib.Path(__file__).resolve().parents[2] / "sync-fixtures.py"))["closure"]


class SyncFixturesTests(unittest.TestCase):
    def test_nested_relative_imports_keep_their_paths(self):
        files = {
            "sample.loom": 'import "./summary.loom"\nimport "./left/item.loom"\nimport "./right/item.loom"',
            "summary.loom": 'Text("Summary")',
            "left/item.loom": 'import "./detail/label.loom"',
            "left/detail/label.loom": 'Text("Left")',
            "right/item.loom": 'Text("Right")',
            "sample.mock.json": "{}",
        }
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            for name, source in files.items():
                file = root / "screens" / name
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text(source, encoding="utf-8")
            self.assertEqual(closure(root, {"sample": "screens"}), files)
