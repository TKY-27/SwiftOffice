"""Offline checks for the Office oracle. No GUI, permissions or Office installation required."""

import importlib
from io import BytesIO
from pathlib import Path
import subprocess
import unittest
import zipfile
from unittest.mock import patch

oracle = importlib.import_module("office-oracle")


@patch.object(oracle.time, "sleep")
@patch.object(oracle, "run")
class OracleTests(unittest.TestCase):
    def inspect(self, recalc=False):
        return oracle.inspect_copy("Microsoft Excel", "workbook", Path("/tmp/token.xlsx"), recalc)

    def test_busy_app_does_not_receive_a_file_or_close_request(self, run, _):
        run.side_effect = ["true", "1"]
        with self.assertRaisesRegex(RuntimeError, "already has a document"):
            self.inspect()
        self.assertEqual(run.call_count, 2)

    def test_external_data_is_refused_before_launch(self, run, _):
        data = BytesIO()
        with zipfile.ZipFile(data, "w") as package:
            package.writestr("_rels/.rels", "<Relationships><Relationship TargetMode='External'/></Relationships>")
        with self.assertRaisesRegex(ValueError, "external relationship"):
            oracle.check_package(data)
        run.assert_not_called()

    def test_repaired_copy_closes_under_its_new_name(self, run, _):
        name = "token.xlsx [Repaired]"
        run.side_effect = ["true", "0", "clear", "true", "", "dismissed 修復", "clear", name, "clear", name, name, "0"]
        self.assertEqual(self.inspect(), {"verdict": "repaired"})
        self.assertEqual(run.call_args_list[-2].args[0][-2:], ["token", "close"])

    def test_recalc_timeout_still_closes_the_copy(self, run, _):
        run.side_effect = ["true", "0", "clear", "true", "", "clear", "token.xlsx", "clear", "token.xlsx",
                           subprocess.TimeoutExpired("osascript", 90), "token.xlsx", "0"]
        with self.assertRaises(subprocess.TimeoutExpired):
            self.inspect(recalc=True)
        self.assertEqual(run.call_args_list[-2].args[0][-2:], ["token", "close"])

    def test_values_keep_types_and_precision(self, run, _):
        rows = '[["Sales", "$B$1:$E$1", [[1.2345678901234567, true, null, "a,b"]]]]'
        run.side_effect = ["true", "0", "clear", "true", "", "clear", "token.xlsx", "clear", "token.xlsx", rows, "token.xlsx", "0"]
        result = self.inspect(recalc=True)
        self.assertEqual(result["sheets"], [{"name": "Sales", "range": "$B$1:$E$1", "values": [[1.2345678901234567, True, None, "a,b"]]}])


if __name__ == "__main__":
    unittest.main()
