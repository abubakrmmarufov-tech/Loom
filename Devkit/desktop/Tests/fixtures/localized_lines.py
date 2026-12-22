from pathlib import Path
import runpy
import unittest

localized_lines = runpy.run_path(str(Path(__file__).resolve().parents[2] / "sync-fixtures.py"))["localized_lines"]


class LocalizationTests(unittest.TestCase):
    def test_exact_and_plural_keys(self):
        keys = ["Send", "Transfer.State_2", "Timer.Days_other", "Timer.Days_one",
                "Messages_one", "Messages_other", "OtherMessages_one"]
        lines = [f'"{key}" = "{key}";' for key in keys]
        text = 'l10n("Send") l10n("Transfer.State_2") l10n("Timer.Days_other") l10nPlural("Messages", count)'
        self.assertEqual(localized_lines(lines, text), [lines[i] for i in (0, 1, 2, 4, 5)])


if __name__ == "__main__":
    unittest.main()
