from concurrent.futures import ThreadPoolExecutor
import io
from pathlib import Path
import os
import tempfile
import unittest
from unittest import mock
import zipfile

import swiftoffice
from swiftoffice import (
    Document,
    StatusCode,
    SwiftOfficeError,
    convert_bytes,
    decrypt_bytes,
    detect_format,
    export_bytes,
    extract_text_bytes,
    inspect_bytes,
    recalculate_bytes,
    replace_text_bytes,
    sanitize_bytes,
    version,
)


def make_xlsx(values: tuple[int, int, int] = (10, 20, 30), label: str = "Q1 {{DEPT}}") -> bytes:
    buf = io.BytesIO()
    rows = "".join(f'<row r="{i}"><c r="A{i}"><v>{v}</v></c></row>' for i, v in enumerate(values, 1))
    rows += (
        f'<row r="4"><c r="A4"><f>SUM(A1:A3)</f><v>0</v></c>'
        f'<c r="B4" t="inlineStr"><is><t>{label}</t></is></c></row>'
    )
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(
            "[Content_Types].xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
            '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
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
            "</Relationships>",
        )
        zf.writestr(
            "xl/worksheets/sheet1.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            f'<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>{rows}</sheetData></worksheet>',
        )
    return buf.getvalue()


class SwiftOfficeTests(unittest.TestCase):
    def failure(self, code, fn, *args, **kwargs):
        with self.assertRaises(SwiftOfficeError) as ctx:
            fn(*args, **kwargs)
        self.assertEqual(ctx.exception.status_code, code)
        self.assertTrue(str(ctx.exception))

    def test_document(self):
        raw = make_xlsx()
        self.assertTrue(version())
        self.assertEqual(detect_format(raw), "xlsx")
        self.assertFalse(inspect_bytes(raw)["isCFBContainer"])
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder, "work.xlsx")
            path.write_bytes(raw)
            with Document.from_file(path) as doc, Document.from_bytes(raw) as original:
                self.assertEqual(doc.format, "xlsx")
                self.assertEqual(doc.page_count, 1)
                info = doc.info()
                self.assertEqual(set(info), {"summary", "properties", "pageCount"})
                self.assertEqual((info["summary"]["format"], info["pageCount"]), ("xlsx", 1))
                self.assertEqual(info["properties"], {"keywords": [], "customProperties": {}})
                self.assertEqual(swiftoffice.DocumentProperties.__required_keys__, {"keywords", "customProperties"})
                self.assertTrue(doc.validate()["valid"])
                self.assertTrue(doc.diff(original)["isIdentical"])
                self.assertEqual(doc.placeholders(), ["{{DEPT}}"])
                self.assertEqual(doc.search("dept", case_sensitive=True), [])
                match = doc.search("dept")[0]
                self.assertEqual((match["match"], match["location"]["cell"]), ("DEPT", "B4"))
                self.assertEqual(doc.replace_text({"{{DEPT}}": "Sales"}), 1)
                self.assertIn("Q1 Sales", doc.extract_text(markdown=True, include_notes=True))
                self.assertIn("B4", str(doc.diff(original)["entries"]))
                doc.set_cell_text("B1", "Total")
                doc.set_cell_number("A3", 25)
                doc.set_cell_formula("A4", "=SUM(A1:A3)")
                self.assertEqual(doc.recalculate(), [])
                self.assertEqual(doc.get_cell("A4"), "55")
                self.assertIn("CSV_FORMULAS_AS_VALUES", [issue["code"] for issue in doc.conversion_issues("csv")])
                doc.set_cell_formula("C1", "=1/0")
                error = doc.recalculate()[0]
                self.assertEqual((error["error"], error["location"]["cell"]), ("#DIV/0!", "C1"))
                self.assertFalse(doc.sanitize()["rebuiltFile"])
                with Document.from_bytes(doc.save_bytes()) as reopened:
                    self.assertEqual(reopened.get_cell("B1"), "Total")
            self.assertEqual(path.read_bytes(), raw)
            doc.close()
            for operation in (doc.info, doc.save_bytes, doc.__enter__, lambda: doc.format):
                self.failure(StatusCode.INVALID_ARG, operation)

    def test_plain_text_notes_and_table_header(self):
        fixtures = Path(__file__).resolve().parents[3] / "Tests/SwiftOfficeTests/Fixtures"
        with Document.from_file(fixtures / "ms_word_mac.docx") as doc:
            body = doc.extract_text()
            annotated = doc.extract_text(include_notes=True)
            for text in ("SwiftOffice Report Header", "Approved for release.", "ECMA-376 5th Edition Part 1."):
                self.assertNotIn(text, body)
                self.assertIn(text, annotated)
        with Document.from_file(fixtures / "ms_excel_mac.xlsx") as doc:
            self.assertNotIn("Verified ARR", doc.extract_text())
            self.assertIn("Verified ARR", doc.extract_text(include_notes=True))
            self.assertEqual(doc.get_cell("A1", sheet=1), "Segment")
            doc.set_cell_text("A1", "Area", sheet=1)
            with zipfile.ZipFile(io.BytesIO(doc.save_bytes())) as package:
                self.assertIn(b'name="Area"', package.read("xl/tables/table1.xml"))

    def test_helpers_and_rendering(self):
        raw = make_xlsx()
        self.assertIn("60", extract_text_bytes(recalculate_bytes(raw)))
        changed, count = replace_text_bytes(raw, {"{{DEPT}}": "Sales"})
        self.assertEqual(count, 1)
        self.assertIn("Sales", extract_text_bytes(changed))
        for fmt, prefix in (("pdf", b"%PDF-1.4"), ("pdf-tagged", b"%PDF-1.7"), ("html", b"<!doctype"), ("png", b"\x89PNG"),
                            ("jpeg", b"\xff\xd8"), ("svg", b"<svg")):
            self.assertTrue(export_bytes(raw, fmt, scale=0.25, quality=0.7).startswith(prefix))
        deck = Path(__file__).parents[3] / "Tests/SwiftOfficeTests/Fixtures/iwork_keynote.pptx"
        with Document.from_file(deck) as doc:
            self.assertGreater(doc.page_count, 1)
            self.assertEqual(doc.export("PDF"), doc.export("pdf"))
        self.assertEqual(detect_format(convert_bytes(raw, "ods")), "ods")
        for profile in ("standard", "strict", "maximum"):
            saved, report = sanitize_bytes(raw, profile=profile)
            self.assertEqual(report["rebuiltFile"], profile == "maximum")
            self.assertEqual(detect_format(saved), "xlsx")
        self.assertFalse(sanitize_bytes(raw)[1]["rebuiltFile"])
        self.assertIn("tea", extract_text_bytes(b"tea\t3", filename="items.tsv"))
        # A NUL in a cell must not end the text for C and Python.
        self.assertIn("a\ufffdb\tlast", extract_text_bytes(b"a\0b,last\n", filename="items.csv"))

    def test_encryption(self):
        encrypted = convert_bytes(make_xlsx(), "xlsx", output_password="abc")
        self.assertEqual(detect_format(encrypted), "encrypted-ooxml")
        self.assertEqual(detect_format(encrypted, password="abc"), "xlsx")
        self.failure(StatusCode.PASSWORD_REQUIRED, Document.from_bytes, encrypted)
        self.failure(StatusCode.WRONG_PASSWORD, Document.from_bytes, encrypted, password="bad")
        with Document.from_bytes(encrypted, password="abc") as doc:
            self.assertEqual(detect_format(decrypt_bytes(doc.save_bytes("def"), "def")), "xlsx")

    def test_edit_helpers_preserve_password_unless_explicitly_changed(self):
        encrypted = convert_bytes(make_xlsx(), "xlsx", output_password="abc")
        for helper, args in ((recalculate_bytes, ()), (replace_text_bytes, ({"{{DEPT}}": "Sales"},)), (sanitize_bytes, ())):
            for options, expected in (({}, "abc"), ({"output_password": None}, "abc"),
                                      ({"output_password": "def"}, "def"), ({"remove_password": True}, None)):
                with self.subTest(helper=helper.__name__, options=options):
                    result = helper(encrypted, *args, password="abc", **options)
                    saved = result if isinstance(result, bytes) else result[0]
                    if expected:
                        self.failure(StatusCode.PASSWORD_REQUIRED, Document.from_bytes, saved)
                    with Document.from_bytes(saved, password=expected) as doc:
                        self.assertEqual(doc.format, "xlsx")
                        if helper == replace_text_bytes:
                            self.assertEqual(doc.get_cell("B4"), "Q1 Sales")
                        if helper == recalculate_bytes:
                            self.assertEqual(doc.get_cell("A4"), "60")
        self.failure(StatusCode.INVALID_ARG, recalculate_bytes, make_xlsx(), output_password="abc", remove_password=True)
        self.failure(StatusCode.INVALID_ARG, recalculate_bytes, make_xlsx(), output_password="")

    def test_unused_input_password_does_not_protect_plain_input(self):
        saved = recalculate_bytes(make_xlsx(), password="unused")
        self.assertEqual(detect_format(saved), "xlsx")

    def test_conversion_password_and_unknown_options(self):
        raw = make_xlsx()
        with Document.from_bytes(raw) as doc:
            encrypted = doc.convert(target="xlsx", password="abc")
            with self.assertRaisesRegex(TypeError, "output_password"):
                doc.convert("xlsx", output_password="abc")
        changed = convert_bytes(encrypted, "xlsx", password="abc", output_password="def")
        self.assertEqual(detect_format(decrypt_bytes(changed, "def")), "xlsx")
        for helper, args in ((convert_bytes, ("xlsx",)), (export_bytes, ()), (extract_text_bytes, ()),
                             (replace_text_bytes, ({},)), (recalculate_bytes, ()), (sanitize_bytes, ())):
            with self.subTest(helper=helper.__name__), self.assertRaisesRegex(TypeError, "passwrod"):
                helper(raw, *args, passwrod="abc")

    def test_info_when_page_layout_exceeds_limit(self):
        # A nonempty cell on each of more than 5,000 pages.
        rows = "".join(f'<row r="{i}"><c r="A{i}"><v>1</v></c></row>' for i in range(100, 500101, 100))
        buf = io.BytesIO()
        with zipfile.ZipFile(io.BytesIO(make_xlsx())) as source, zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as out:
            for name in source.namelist():
                out.writestr(name, source.read(name).replace(b"</sheetData>", rows.encode() + b"</sheetData>"))
        with Document.from_bytes(buf.getvalue()) as doc:
            self.failure(StatusCode.LIMIT, lambda: doc.page_count)
            info = doc.info()
            self.assertIsNone(info["pageCount"])
            self.assertEqual(info["summary"]["formulaCount"], 1)
            self.assertIsInstance(info["properties"], dict)

    def test_unsupported_encryption_and_picture(self):
        raw = bytearray(make_xlsx())
        raw[6] |= 1  # Encrypted entry in both ZIP headers.
        raw[raw.index(b"PK\x01\x02") + 8] |= 1
        self.failure(StatusCode.UNSUPPORTED_ENCRYPTION, Document.from_bytes, raw)
        fixture = Path(__file__).resolve().parents[3] / "Tests/SwiftOfficeTests/Fixtures/ms_word_mac.docx"
        buf = io.BytesIO()
        with zipfile.ZipFile(fixture) as source, zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as out:
            for name in source.namelist():
                out.writestr(name, b"bad picture" if name.startswith("word/media/") else source.read(name))
        with Document.from_bytes(buf.getvalue()) as doc:
            self.failure(StatusCode.UNSUPPORTED_PICTURE, doc.sanitize, "maximum")

    def test_macros(self):
        buf = io.BytesIO(make_xlsx())
        with zipfile.ZipFile(buf, "a") as zf:
            zf.writestr("xl/vbaProject.bin", b"mock")
        raw = buf.getvalue()
        self.assertTrue(inspect_bytes(raw)["hasVBAMacros"])
        self.failure(StatusCode.MACROS, Document.from_bytes, raw)
        clean, report = sanitize_bytes(raw, allow_macros=True, profile="maximum")
        self.assertTrue(report["rebuiltFile"])
        self.assertFalse(inspect_bytes(clean)["hasVBAMacros"])

    def test_failures(self):
        raw = make_xlsx()
        self.assertEqual(list(StatusCode), list(range(14)))
        for empty in (b"", bytearray(), memoryview(b"")):
            self.failure(StatusCode.FILE_TYPE, Document.from_bytes, empty)
        self.failure(StatusCode.FILE_ACCESS, Document.from_file, "absent-office-document.xlsx")
        self.failure(StatusCode.DAMAGED, Document.from_bytes, b"PK")
        for fn in (Document.from_bytes, inspect_bytes, detect_format):
            self.failure(StatusCode.LIMIT, fn, raw, limits={"max_archive_size": 2})
        for limits in ({"unknown": 1}, {"max_entry_count": -1}, {"max_xml_depth": True}, {"max_image_pixels": 2**63}):
            self.failure(StatusCode.INVALID_ARG, Document.from_bytes, raw, limits=limits)
        with Document.from_bytes(raw, limits={"max_archive_size": 0}) as doc:
            self.failure(StatusCode.INVALID_ARG, doc.export, "svg", page=-1)
            self.failure(StatusCode.INVALID_ARG, doc.export, "pdf", page=-2)
            self.failure(StatusCode.INVALID_ARG, doc.sanitize, "unknown")
            self.failure(StatusCode.INVALID_ARG, doc.get_cell, "A1", 2**32)
            self.failure(StatusCode.INVALID_ARG, doc.set_cell_number, "A1", float("nan"))
            self.failure(StatusCode.INVALID_ARG, doc.set_cell_text, "A1", "bad\0value")
            self.failure(StatusCode.UNSUPPORTED, doc.convert, "docx")
            doc.set_cell_formula("A1", "=")
            self.failure(StatusCode.CONTENT, doc.save_bytes)

    def test_multithreaded_tls_concurrency(self) -> None:
        valid = make_xlsx((5, 10, 15), "ThreadTest")

        def worker(idx: int) -> None:
            if idx % 3 == 0:
                with self.assertRaises(SwiftOfficeError) as ctx:
                    Document.from_bytes(b"")
                self.assertEqual(ctx.exception.status_code, StatusCode.FILE_TYPE)
                self.assertGreater(len(str(ctx.exception)), 0)
            elif idx % 3 == 1:
                with self.assertRaises(SwiftOfficeError) as ctx:
                    export_bytes(valid, "svg", page=-7)
                self.assertEqual(ctx.exception.status_code, StatusCode.INVALID_ARG)
                self.assertIn("page", str(ctx.exception))
            else:
                recalced = recalculate_bytes(valid)
                self.assertIn("30", extract_text_bytes(recalced))

        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(worker, range(64)))

    def test_encrypted_odf_edit_preserves_password(self) -> None:
        secret = "odf-py-pass"
        encrypted_ods = convert_bytes(make_xlsx((10, 20, 30), "Hello {{NAME}}"), "ods", output_password=secret)
        self.assertTrue(inspect_bytes(encrypted_ods)["isPasswordProtected"])
        sanitized, _report = sanitize_bytes(encrypted_ods, profile="standard", password=secret)
        with self.assertRaises(SwiftOfficeError) as ctx:
            Document.from_bytes(sanitized)
        self.assertEqual(ctx.exception.status_code, StatusCode.PASSWORD_REQUIRED)
        with Document.from_bytes(sanitized, password=secret) as reopened:
            self.assertIn("Hello {{NAME}}", reopened.extract_text())
        replaced, count = replace_text_bytes(encrypted_ods, {"{{NAME}}": "World"}, password=secret)
        self.assertEqual(count, 1)
        with self.assertRaises(SwiftOfficeError) as ctx:
            Document.from_bytes(replaced)
        self.assertEqual(ctx.exception.status_code, StatusCode.PASSWORD_REQUIRED)
        with Document.from_bytes(replaced, password=secret) as reopened:
            self.assertIn("Hello World", reopened.extract_text())


class _FakeDLLDirHandle:
    def __init__(self, path: str) -> None:
        self.path = path
        self.closed = False

    def close(self) -> None:
        self.closed = True


class WindowsDLLDirectoryTests(unittest.TestCase):
    """Python 3.8+ on Windows ignores PATH for DLL dependencies; the loader must register the Swift runtime."""

    def _register(self, lib_dir: Path, env: dict[str, str]) -> list[str]:
        added: list[str] = []

        def fake_add(p: str) -> _FakeDLLDirHandle:
            added.append(p)
            return _FakeDLLDirHandle(p)

        with mock.patch.object(os, "add_dll_directory", side_effect=fake_add, create=True), \
                mock.patch.dict(os.environ, env, clear=True):
            handles = swiftoffice._register_windows_dll_dirs(lib_dir)
            self.assertEqual([h.path for h in handles], added)
        return added

    def test_registers_library_dir_and_swift_runtime_found_on_path(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            lib_dir, runtime, other = Path(tmp, "lib"), Path(tmp, "runtime"), Path(tmp, "other")
            for d in (lib_dir, runtime, other):
                d.mkdir()
            (runtime / "swiftCore.dll").write_bytes(b"")
            path = os.pathsep.join([str(other), str(runtime)])
            self.assertEqual(
                self._register(lib_dir, {"PATH": path}),
                [str(lib_dir.resolve()), str(runtime.resolve())],
            )

    def test_explicit_runtime_override_wins_and_missing_dirs_are_skipped(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            lib_dir, runtime = Path(tmp, "lib"), Path(tmp, "runtime")
            lib_dir.mkdir()
            runtime.mkdir()
            (runtime / "swiftCore.dll").write_bytes(b"")
            override = Path(tmp, "pinned")
            override.mkdir()
            env = {"PATH": str(runtime), "SWIFTOFFICE_SWIFT_RUNTIME_DIR": str(override)}
            self.assertEqual(
                self._register(lib_dir, env),
                [str(lib_dir.resolve()), str(override.resolve())],
            )
            env = {"PATH": "", "SWIFTOFFICE_SWIFT_RUNTIME_DIR": str(Path(tmp, "absent"))}
            self.assertEqual(self._register(lib_dir, env), [str(lib_dir.resolve())])

    def test_resolves_relative_paths_to_absolute_for_windows_api(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            lib_dir = base / "rel_lib"
            runtime = base / "rel_runtime"
            override = base / "rel_override"
            for d in (lib_dir, runtime, override):
                d.mkdir()
            (runtime / "swiftCore.dll").write_bytes(b"")
            prev_cwd = Path.cwd()
            try:
                os.chdir(base)
                self.assertEqual(
                    self._register(Path("rel_lib"), {"PATH": "rel_runtime"}),
                    [str(lib_dir), str(runtime)],
                )
                self.assertEqual(
                    self._register(Path("rel_lib"), {"SWIFTOFFICE_SWIFT_RUNTIME_DIR": "rel_override"}),
                    [str(lib_dir), str(override)],
                )
            finally:
                os.chdir(prev_cwd)

    def test_failed_cdll_load_closes_registered_handles_without_leaking(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            lib_dir = base / "lib"
            runtime = base / "runtime"
            lib_dir.mkdir()
            runtime.mkdir()
            fake_dll = lib_dir / "SwiftOfficeC.dll"
            fake_dll.write_bytes(b"not-a-dll")
            (runtime / "swiftCore.dll").write_bytes(b"")
            created_handles: list[_FakeDLLDirHandle] = []

            def fake_add(p: str) -> _FakeDLLDirHandle:
                self.assertTrue(Path(p).is_absolute())
                h = _FakeDLLDirHandle(p)
                created_handles.append(h)
                return h

            stored_handles: list[_FakeDLLDirHandle] = []
            env = {"SWIFTOFFICE_LIB_PATH": str(fake_dll), "PATH": str(runtime)}
            with mock.patch.object(swiftoffice, "_LIB", None), \
                    mock.patch.object(swiftoffice, "_DLL_DIR_HANDLES", stored_handles), \
                    mock.patch.object(swiftoffice.sys, "platform", "win32"), \
                    mock.patch.object(os, "add_dll_directory", side_effect=fake_add, create=True), \
                    mock.patch.object(swiftoffice.ctypes, "CDLL", side_effect=OSError("load failed")), \
                    mock.patch.dict(os.environ, env, clear=True):
                for _ in range(2):
                    with self.assertRaisesRegex(SwiftOfficeError, "load failed") as ctx:
                        swiftoffice._get_lib()
                    self.assertEqual(ctx.exception.status_code, StatusCode.FILE_ACCESS)
                    self.assertIsInstance(ctx.exception.__cause__, OSError)
            self.assertEqual(len(created_handles), 4)
            self.assertTrue(all(h.closed for h in created_handles))
            self.assertEqual(stored_handles, [])


class PackagingTests(unittest.TestCase):
    def test_package_carries_the_current_licenses(self):
        package = Path(__file__).resolve().parent.parent
        names = ["LICENSE", "THIRD_PARTY_NOTICES.md"]
        project = (package / "pyproject.toml").read_text("utf-8")
        self.assertIn('license-files = ["*LICENSE*", "THIRD_PARTY_NOTICES.md"]', project)
        for name in names:
            self.assertEqual((package / name).read_text("utf-8"), (package.parent.parent / name).read_text("utf-8"))


if __name__ == "__main__":
    unittest.main()
