from concurrent.futures import ThreadPoolExecutor
import io
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

import swiftoffice
from swiftoffice import Document, sanitize_bytes

from test_swiftoffice import make_xlsx


def make_percent_styled_xlsx(value: str = "0.5", number_format: int = 9) -> bytes:
    """One sheet with one number, by default with the built-in number format 9 ("0%")."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(
            "[Content_Types].xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
            '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
            '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
            "</Types>",
        )
        zf.writestr(
            "_rels/.rels",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
            "</Relationships>",
        )
        zf.writestr(
            "xl/workbook.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
            'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
            '<sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>',
        )
        zf.writestr(
            "xl/_rels/workbook.xml.rels",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
            '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
            "</Relationships>",
        )
        zf.writestr(
            "xl/styles.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            '<fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>'
            '<fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>'
            '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
            '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
            '<cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
            f'<xf numFmtId="{number_format}" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/></cellXfs>'
            "</styleSheet>",
        )
        zf.writestr(
            "xl/worksheets/sheet1.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
            f'<row r="1"><c r="A1" s="1"><v>{value}</v></c></row></sheetData></worksheet>',
        )
    return buf.getvalue()


class BindingContractTests(unittest.TestCase):
    def test_bundled_library_precedes_checkout_unless_explicitly_overridden(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            (root / "Package.swift").touch()
            package = root / "Bindings" / "Python" / "swiftoffice"
            bundled = package / "libSwiftOfficeC.so"
            local = root / ".build" / "release" / bundled.name
            for library in (bundled, local):
                library.parent.mkdir(parents=True)
                library.touch()
            for env, expected in [({}, bundled), ({"SWIFTOFFICE_LIB_PATH": str(local)}, local)]:
                with mock.patch.object(swiftoffice, "__file__", str(package / "__init__.py")), \
                        mock.patch.object(swiftoffice, "_LIB", None), \
                        mock.patch.object(sys, "platform", "linux"), \
                        mock.patch.dict(os.environ, env, clear=True), \
                        mock.patch.object(swiftoffice.ctypes, "CDLL") as load:
                    swiftoffice._get_lib()
                    load.assert_called_once_with(str(expected))

    def test_library_in_the_current_directory_is_ignored(self) -> None:
        name = {"darwin": "libSwiftOfficeC.dylib", "win32": "SwiftOfficeC.dll"}.get(sys.platform, "libSwiftOfficeC.so")
        environment = {key: value for key, value in os.environ.items() if key != "SWIFTOFFICE_LIB_PATH"}
        with tempfile.TemporaryDirectory() as folder, tempfile.TemporaryDirectory() as site:
            # A copy outside the checkout looks for the library as an installed package does.
            package = Path(site, "python", "packages", "swiftoffice")
            shutil.copytree(Path(swiftoffice.__file__).parent, package)
            environment["PYTHONPATH"] = str(package.parent)
            Path(folder, ".build", "release").mkdir(parents=True)
            for planted in (Path(folder, name), Path(folder, ".build", "release", name)):
                planted.write_text("not a library", encoding="utf-8")
            result = subprocess.run(
                [sys.executable, "-c", "import swiftoffice; swiftoffice._get_lib()"],
                cwd=folder, env=environment, capture_output=True, text=True, check=False,
            )
            self.assertNotIn("dlopen", result.stderr)
            self.assertNotIn("OSError", result.stderr)

    def test_dates_keep_fractions_of_a_second(self) -> None:
        for value, expected in [("46068.55157262731", "2026-02-15T13:14:15.875Z"), ("46068.5", "2026-02-15T12:00:00Z")]:
            cell = Document.from_bytes(make_percent_styled_xlsx(value, 22)).read_cell("A1")
            self.assertEqual((cell["type"], cell["value"]), ("date", expected))

    def test_cell_setters_preserve_existing_number_format(self) -> None:
        doc = Document.from_bytes(make_percent_styled_xlsx())
        self.assertEqual(doc.get_cell("A1"), "50%")
        doc.set_cell_number("A1", 0.25)
        self.assertEqual(doc.get_cell("A1"), "25%")
        doc.set_cell_formula("A1", "=0.125*2")
        doc.recalculate()
        self.assertEqual(doc.get_cell("A1"), "25%")
        doc.set_cell_number("B1", 0.25)  # new cells still get the default style
        self.assertEqual(doc.get_cell("B1"), "0.25")
        reopened = Document.from_bytes(doc.save_bytes())
        self.assertEqual(reopened.get_cell("A1"), "25%")
        self.assertEqual(reopened.read_cell("A1"), {"type": "number", "value": 0.25, "text": "25%", "formula": "0.125*2"})
        self.assertEqual(reopened.read_cell("Z9"), {"type": "blank", "value": None, "text": "", "formula": None})

    def test_concurrent_writes_to_one_handle_are_serialized(self) -> None:
        doc = Document.from_bytes(make_xlsx())
        columns = "CD"

        def worker(col: str) -> None:
            for row in range(1, 151):
                doc.set_cell_number(f"{col}{row}", row)
                self.assertEqual(doc.get_cell(f"{col}{row}"), str(row))

        with ThreadPoolExecutor(max_workers=len(columns)) as pool:
            list(pool.map(worker, columns))
        for col in columns:
            self.assertEqual(doc.get_cell(f"{col}150"), "150")

    def test_sanitize_bytes_frees_report_when_buffer_copy_fails(self) -> None:
        lib = swiftoffice._get_lib()
        real_string_free, real_buffer_free = lib.swiftoffice_string_free, lib.swiftoffice_buffer_free
        frees: list[str] = []

        def string_free(ptr: object) -> None:
            frees.append("string")
            real_string_free(ptr)

        def buffer_free(ptr: object) -> None:
            frees.append("buffer")
            real_buffer_free(ptr)

        real_string_at = swiftoffice.ctypes.string_at
        calls = {"n": 0}

        def failing_buffer_copy(*args: object) -> bytes:
            calls["n"] += 1
            if calls["n"] == 2:
                raise MemoryError("simulated copy failure")
            return real_string_at(*args)

        with mock.patch.object(lib, "swiftoffice_string_free", string_free), \
                mock.patch.object(lib, "swiftoffice_buffer_free", buffer_free), \
                mock.patch.object(swiftoffice.ctypes, "string_at", failing_buffer_copy):
            with self.assertRaises(MemoryError):
                sanitize_bytes(make_xlsx(), profile="standard")
        self.assertEqual(sorted(frees), ["buffer", "string"])



if __name__ == "__main__":
    unittest.main()
