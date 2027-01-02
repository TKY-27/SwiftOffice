from concurrent.futures import ThreadPoolExecutor
import ctypes
import datetime
import io
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

import swiftoffice
from swiftoffice import Document, StatusCode, SwiftOfficeError, sanitize_bytes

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
    def test_future_status_codes_keep_the_native_error(self) -> None:
        with mock.patch.object(swiftoffice, "_LIB") as lib:
            lib.swiftoffice_last_error.return_value = b"native failure"
            for code in (int(StatusCode.LIMIT), 9876):
                lib.swiftoffice_detect_format.return_value = code
                with self.assertRaisesRegex(SwiftOfficeError, "native failure") as error:
                    swiftoffice.detect_format(b"data")
                self.assertEqual(error.exception.status_code, code)
                self.assertIs(type(error.exception.status_code), int if code == 9876 else StatusCode)

    def test_explicit_library_failures_never_fall_back(self) -> None:
        with mock.patch.object(swiftoffice, "_LIB", None), mock.patch.object(swiftoffice.ctypes, "CDLL") as load:
            missing = Path(__file__).with_name("missing-SwiftOfficeC")
            with mock.patch.dict(os.environ, {"SWIFTOFFICE_LIB_PATH": str(missing)}):
                with self.assertRaises(SwiftOfficeError) as error:
                    swiftoffice.version()
                self.assertEqual(error.exception.status_code, StatusCode.FILE_ACCESS)
                for part in (str(missing), sys.platform, platform.machine(), "Swift runtime"):
                    self.assertIn(part, str(error.exception))
                load.assert_not_called()
            load.side_effect = OSError("wrong architecture")
            with self.assertRaisesRegex(SwiftOfficeError, "wrong architecture") as error:
                swiftoffice.load_library(__file__)
            self.assertIn(__file__, str(error.exception))
            load.assert_called_once_with(os.path.abspath(__file__))

    def test_incompatible_native_library(self) -> None:
        with mock.patch.object(swiftoffice, "_LIB", None), mock.patch.object(swiftoffice.ctypes, "CDLL") as load:
            load.return_value.swiftoffice_abi_version.return_value = 2
            with self.assertRaisesRegex(SwiftOfficeError, "ABI 1"):
                swiftoffice.load_library(__file__)
            del load.return_value.swiftoffice_version
            with self.assertRaisesRegex(SwiftOfficeError, "swiftoffice_version"):
                swiftoffice.load_library(__file__)

    def test_conversion_owns_both_outputs_even_if_decoding_fails(self) -> None:
        data = ctypes.create_string_buffer(b"a\0b")
        issues = ctypes.create_string_buffer(b"[]")

        def convert(handle, target, password, options, out_data, size, out_issues) -> int:
            self.assertEqual((target, password, options), (b"xlsx", b"pw", None))
            ctypes.cast(out_data, ctypes.POINTER(ctypes.c_void_p))[0] = ctypes.addressof(data)
            ctypes.cast(size, ctypes.POINTER(ctypes.c_size_t))[0] = 3
            ctypes.cast(out_issues, ctypes.POINTER(ctypes.c_void_p))[0] = ctypes.addressof(issues)
            return 0

        handle = mock.Mock(spec=swiftoffice._Handle, value=1)
        with mock.patch.object(swiftoffice, "_LIB") as lib, Document(handle) as doc:
            lib.swiftoffice_doc_convert_ex.side_effect = convert
            self.assertEqual(doc.conversion("xlsx", password="pw"), (b"a\0b", []))
            lib.swiftoffice_doc_convert_ex.assert_called_once()
            lib.swiftoffice_doc_conversion_issues_json.assert_not_called()
            issues.value = b"["
            with self.assertRaises(ValueError):
                doc.conversion("xlsx", password="pw")
            self.assertEqual(lib.swiftoffice_buffer_free.call_count, 2)
            self.assertEqual(lib.swiftoffice_string_free.call_count, 2)

    def test_conversion_returns_bytes_and_issues(self) -> None:
        with Document.from_bytes(make_xlsx()) as doc:
            doc.recalculate()
            result = doc.conversion("csv")
            self.assertIn(b"60,Q1 {{DEPT}}", result.data)
            self.assertIn("CSV_FORMULAS_AS_VALUES", [issue["code"] for issue in result.issues])
            with self.assertRaises(SwiftOfficeError) as error:
                doc.conversion("docx")
            self.assertEqual(error.exception.status_code, StatusCode.UNSUPPORTED)
            encrypted, _ = doc.conversion("xlsx", password="pw")
            self.assertEqual(swiftoffice.detect_format(encrypted), "encrypted-ooxml")

    def test_sheet_range_and_rows(self) -> None:
        with Document.from_bytes(make_xlsx()) as doc:
            self.assertEqual(doc.sheet_names, ["Sheet1"])
            doc.set_rows("Z2", [["Header", 42], ["=A1", 2.5]])
            self.assertEqual(doc.get_range("$z$2:AA3"), [["Header", "42"], ["=A1", "2.5"]])
            self.assertIsNone(doc.read_cell("Z3")["formula"])
            for address in ("B2:A1", "A0:A1", "A1:XFE1", "A1:XFD1048576"):
                with self.assertRaises(SwiftOfficeError):
                    doc.get_range(address)
            for invalid in (float("nan"), "x" * 32_768, "😀" * 16_384):
                with self.assertRaises(SwiftOfficeError):
                    doc.set_rows("A1", [[99], [invalid]])
                self.assertEqual(doc.get_cell("A1"), "10")
            limit = "😀" * 16_383 + "x"
            doc.set_rows("A1", [[limit]])
            self.assertEqual(doc.get_cell("A1"), limit)

    def refused(self, code: StatusCode, fn, *args, **kwargs) -> None:
        with self.assertRaises(SwiftOfficeError) as error:
            fn(*args, **kwargs)
        self.assertEqual(error.exception.status_code, code)

    def test_formats_resolve_as_in_the_other_bindings(self) -> None:
        unsupported, unknown = StatusCode.UNSUPPORTED, StatusCode.INVALID_ARG
        formats = [
            ("xlsx", None, unsupported), (".CSV", None, unsupported), ("Markdown", None, unsupported), ("text", None, unsupported),
            ("docx", unsupported, unsupported), ("jpg", None, None), ("JPEG", None, None), ("htm", None, None),
            ("nope", unknown, unknown), ("", unknown, unknown),
        ]

        def status(fn, *args, **kwargs) -> object:
            try:
                fn(*args, **kwargs)
            except SwiftOfficeError as error:
                return error.status_code
            return None

        with Document.from_bytes(make_xlsx()) as doc:
            for name, convert, export in formats:
                with self.subTest(name=name):
                    self.assertEqual(status(doc.convert, name), convert)
                    self.assertEqual(status(doc.export, name, scale=0.25), export)
                    self.assertEqual(status(doc.conversion_issues, name), unknown if convert == unknown else None)

    def test_csv_options(self) -> None:
        # The Swift, C and Node.js tests use the same text and expect the same results.
        text = b"code;note;amount\n007;'=1+1;-5\n"
        with Document.from_bytes(text, csv={"separator": ";", "unescapes_protected_formulas": True}) as doc:
            self.assertEqual(doc.get_range("A2:C2"), [["007", "=1+1", "-5"]])
            self.assertEqual(doc.convert("csv"), b"code,note,amount\r\n007,'=1+1,-5")
            result = doc.conversion("csv", sheet="SHEET1", csv={"separator": "|", "formula_escaping": "none"})
            self.assertEqual(result, (b"code|note|amount\r\n007|=1+1|-5", []))
            for options in ({"sheet": 1}, {"sheet": "x"}, {"sheet": True}, {"csv": {"seperator": ";"}}, {"csv": []},
                            {"csv": {"separator": ";;"}}, {"csv": {"infers_types": "no"}}, {"csv": {"formula_escaping": "some"}}):
                with self.subTest(options=options):
                    self.refused(StatusCode.INVALID_ARG, doc.convert, "csv", **options)
            self.refused(StatusCode.INVALID_ARG, doc.convert, "ods", sheet=0)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder, "export.txt")
            path.write_bytes(text)
            with Document.from_file(path, csv={"separator": ";", "infers_types": False}) as doc:
                self.assertEqual(doc.sheet_names, ["export"])
                self.assertEqual(doc.convert("csv"), b"code,note,amount\r\n007,''=1+1,'-5")
                self.assertEqual(doc.convert("csv", csv={"formula_escaping": "formulasOnly"}), b"code,note,amount\r\n007,''=1+1,-5")
        self.assertEqual(swiftoffice.convert_bytes(b"sep=;\na;b", "csv", csv={"reads_separator_line": True}), b"a,b")
        self.refused(StatusCode.FILE_TYPE, Document.from_bytes, make_xlsx(), csv={})

    def test_csv_of_a_chosen_sheet(self) -> None:
        fixture = Path(__file__).resolve().parents[3] / "Tests/SwiftOfficeTests/Fixtures/ms_excel_mac.xlsx"
        with Document.from_file(fixture) as doc:
            self.assertEqual(doc.sheet_names, ["Formulas", "Dashboard"])
            self.assertIn("CSV_FIRST_SHEET_ONLY", [issue["code"] for issue in doc.conversion("csv").issues])
            for sheet in (1, "dashboard"):
                data, issues = doc.conversion("csv", sheet=sheet)
                self.assertTrue(data.startswith(b"Segment,ARR\r\n"))
                self.assertEqual([issue["location"]["sheet"] for issue in issues], [1] * len(issues))

    def test_typed_cells(self) -> None:
        with Document.from_bytes(make_percent_styled_xlsx()) as doc:
            doc.set_cell_bool("B1", True)
            self.assertIs(doc.read_cell("B1")["value"], True)
            zone = datetime.timezone(datetime.timedelta(hours=9))
            for value, expected in (
                (datetime.date(2026, 2, 15), "2026-02-15T00:00:00Z"), ("2026-02-15", "2026-02-15T00:00:00Z"),
                (datetime.datetime(2026, 2, 15, 13, 14, 15, 500_000), "2026-02-15T13:14:15.500Z"),
                (datetime.datetime(2026, 2, 15, 0, 0, 0, 1_000), "2026-02-15T00:00:00.001Z"),
                ("2026-02-15T13:14:15.123Z", "2026-02-15T13:14:15.123Z"),
                (datetime.datetime(2026, 2, 15, 13, 14, 15, tzinfo=zone), "2026-02-15T04:14:15Z"),
            ):
                doc.set_cell_date("C1", value)
                cell = doc.read_cell("C1")
                self.assertEqual((cell["type"], cell["value"]), ("date", expected))
            with Document.from_bytes(doc.save_bytes()) as reopened:
                self.assertEqual(reopened.read_cell("C1")["value"], "2026-02-15T04:14:15Z")
            doc.set_cell_blank("A1")
            self.assertEqual(doc.read_cell("A1")["type"], "blank")
            doc.set_cell_number("A1", 0.25)
            self.assertEqual(doc.get_cell("A1"), "25%")  # Blank keeps the number format.
            self.refused(StatusCode.INVALID_ARG, doc.set_cell_bool, "B1", 1)
            for wrong in (1771113600, "15.02.2026", None, "9999-12-31T23:30:00-01:00"):
                self.refused(StatusCode.INVALID_ARG, doc.set_cell_date, "C1", wrong)
            doc.set_cell_formula("D1", "1+")
            [issue] = doc.validate()["issues"]
            self.assertEqual((issue["code"], issue["location"]["cell"]), ("XLSX_INVALID_FORMULA", "D1"))

    def test_dates_in_the_1904_system(self) -> None:
        buf = io.BytesIO()
        with zipfile.ZipFile(io.BytesIO(make_xlsx())) as source, zipfile.ZipFile(buf, "w") as out:
            for name in source.namelist():
                out.writestr(name, source.read(name).replace(b"<sheets>", b'<workbookPr date1904="1"/><sheets>'))
        with Document.from_bytes(buf.getvalue()) as doc:
            for wrong in ("9999-12-31T23:30:00-01:00", "1903-12-31"):
                self.refused(StatusCode.INVALID_ARG, doc.set_cell_date, "C1", wrong)
            doc.set_cell_date("C1", "9999-12-31T23:59:59.123Z")
            with Document.from_bytes(doc.save_bytes()) as reopened:
                self.assertEqual(reopened.read_cell("C1")["type"], "date")

    def test_replace_text_calculates_only_when_asked(self) -> None:
        raw, replacements = make_xlsx(), {"{{DEPT}}": "Sales"}
        for options, expected in (({}, "0"), ({"recalculate": False}, "0"), ({"recalculate": True}, "60")):
            with self.subTest(options=options), Document.from_bytes(raw) as doc:
                self.assertEqual(doc.replace_text(replacements, **options), 1)
                self.assertEqual(doc.get_cell("A4"), expected)
        for options, expected in (({}, "60"), ({"recalculate": False}, "0")):
            with self.subTest(options=options), \
                    Document.from_bytes(swiftoffice.replace_text_bytes(raw, replacements, **options)[0]) as doc:
                self.assertEqual(doc.get_cell("A4"), expected)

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
                    load.return_value.swiftoffice_abi_version.return_value = 1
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
