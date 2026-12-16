from concurrent.futures import ThreadPoolExecutor
import io
from pathlib import Path
import tempfile
import unittest
import zipfile

from swiftoffice import (
    Document,
    StatusCode,
    SwiftOfficeError,
    convert_bytes,
    decrypt_bytes,
    detect_format,
    diff_bytes,
    encrypt_bytes,
    export_bytes,
    extract_text_bytes,
    inspect_bytes,
    inspect_file,
    recalculate_bytes,
    replace_text_bytes,
    sanitize_bytes,
    validate_bytes,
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
    def test_handle_and_stateless_parity(self) -> None:
        self.assertTrue(version())
        raw = make_xlsx((10, 20, 30), "Q1 {{DEPT}}")

        # Empty (NULL, 0) slice yields typed ERR_PARSE instead of ERR_INVALID_ARG or crash
        with self.assertRaises(SwiftOfficeError) as empty_ctx:
            Document.from_bytes(b"")
        self.assertEqual(empty_ctx.exception.status_code, StatusCode.ERR_PARSE)

        self.assertEqual(detect_format(raw), "xlsx")
        insp = inspect_bytes(raw)
        self.assertFalse(insp["isCFBContainer"])
        val = validate_bytes(raw)
        self.assertIsInstance(val["valid"], bool)

        recalced = recalculate_bytes(raw)
        self.assertIn("60", extract_text_bytes(recalced))

        replaced_bytes, count = replace_text_bytes(recalced, {"{{DEPT}}": "Security"})
        self.assertEqual(count, 1)
        self.assertIn("Q1 Security", extract_text_bytes(replaced_bytes, markdown=True))

        # Stateless export & conversion with output_password
        self.assertTrue(export_bytes(replaced_bytes, "pdf").startswith(b"%PDF-"))
        self.assertIn(b"<svg", export_bytes(replaced_bytes, "svg", page=0))
        self.assertTrue(export_bytes(replaced_bytes, "png", page=0, scale=2.0).startswith(b"\x89PNG"))

        ods_bytes = convert_bytes(replaced_bytes, "ods")
        self.assertEqual(detect_format(ods_bytes), "ods")

        enc_conv = convert_bytes(ods_bytes, "xlsx", output_password="py-conv-pass!")
        self.assertEqual(detect_format(enc_conv), "encrypted-ooxml")
        self.assertEqual(detect_format(enc_conv, password="py-conv-pass!"), "xlsx")
        with self.assertRaises(SwiftOfficeError) as wrong_pw_ctx:
            decrypt_bytes(enc_conv, "wrong-password")
        self.assertEqual(wrong_pw_ctx.exception.status_code, StatusCode.ERR_ENCRYPTED)

        dec_conv = decrypt_bytes(enc_conv, "py-conv-pass!")
        self.assertIn("Q1 Security", extract_text_bytes(dec_conv))

        enc_direct = encrypt_bytes(replaced_bytes, "direct-pass!")
        self.assertIn("Q1 Security", extract_text_bytes(decrypt_bytes(enc_direct, "direct-pass!")))

        # Sanitize profiles (including macro-bearing .xlsm disarmament under .government CDR)
        for prof in ("standard", "strict", "government"):
            clean_data, rep = sanitize_bytes(replaced_bytes, profile=prof)
            self.assertGreater(len(clean_data), 0)
            self.assertEqual(rep.get("performedCleanRoomRebuild"), prof == "government")

        macro_buf = io.BytesIO()
        with zipfile.ZipFile(io.BytesIO(replaced_bytes), "r") as zin, zipfile.ZipFile(
            macro_buf, "w", zipfile.ZIP_DEFLATED
        ) as zout:
            for item in zin.infolist():
                zout.writestr(item, zin.read(item.filename))
            zout.writestr("xl/vbaProject.bin", b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1")
        xlsm_bytes = macro_buf.getvalue()
        with self.assertRaises(SwiftOfficeError) as macro_ctx:
            Document.from_bytes(xlsm_bytes, allow_macros=False)
        self.assertEqual(macro_ctx.exception.status_code, StatusCode.ERR_SECURITY)
        with Document.from_bytes(xlsm_bytes, allow_macros=True) as macro_doc:
            self.assertEqual(macro_doc.format, "xlsx")
        disarmed_bytes, disarmed_rep = sanitize_bytes(xlsm_bytes, profile="government")
        self.assertTrue(disarmed_rep.get("performedCleanRoomRebuild"))
        self.assertGreaterEqual(disarmed_rep.get("removedUnmodeledItems", 0), 1)
        self.assertFalse(inspect_bytes(disarmed_bytes).get("hasVBAMacros"))

        # Myers LCS diff
        diff = diff_bytes(raw, make_xlsx((10, 25, 30), "Q1 {{DEPT}}"))
        self.assertFalse(diff["isIdentical"])
        self.assertGreaterEqual(len(diff["entries"]), 1)

        # Handle-based API & accurate byteSize
        with Document.from_bytes(raw) as doc:
            self.assertEqual(doc.format, "xlsx")
            self.assertGreaterEqual(doc.page_count, 1)
            summary = doc.summary()
            self.assertIsInstance(summary, dict)
            self.assertEqual(summary["byteSize"], len(raw))
            self.assertIsInstance(doc.validate(), dict)
            doc.set_cell_formula("A4", "=SUM(A1:A3)")
            doc.set_cell_text("B1", "Total")
            doc.set_cell_number("B2", 12.5)
            doc.recalculate()
            self.assertEqual(doc.get_cell("A4"), "60")
            self.assertEqual(doc.replace_text({"{{DEPT}}": "Treasury"}), 1)
            self.assertIn("Treasury", doc.extract_text())
            self.assertTrue(doc.export_pdf().startswith(b"%PDF-"))
            self.assertTrue(doc.export_png(page=0, scale=2.0).startswith(b"\x89PNG"))
            self.assertIn(b"<svg", doc.export_svg(page=0))
            self.assertTrue(doc.convert("pdf").startswith(b"%PDF-"))
            self.assertIsInstance(doc.sanitize("government"), dict)

    def test_wave6a_allow_macros_bytesize_negative_page_and_zero_byte(self) -> None:
        base = make_xlsx((12, 18, 30), "Macro {{DEPT}}")
        macro_buf = io.BytesIO()
        with zipfile.ZipFile(io.BytesIO(base), "r") as zin, zipfile.ZipFile(
            macro_buf, "w", zipfile.ZIP_DEFLATED
        ) as zout:
            for item in zin.infolist():
                zout.writestr(item, zin.read(item.filename))
            zout.writestr("xl/vbaProject.bin", b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1")
        xlsm = macro_buf.getvalue()

        # 1. Zero-byte buffers acrossbytes/bytearray/memoryview return ERR_PARSE, never crash or ERR_INVALID_ARG
        for empty in (b"", bytearray(), memoryview(b"")):
            with self.assertRaises(SwiftOfficeError) as ctx:
                extract_text_bytes(empty)
            self.assertEqual(ctx.exception.status_code, StatusCode.ERR_PARSE)

        # 2. Negative page_index rejected with ERR_INVALID_ARG instead of clamping to 0
        for neg_call in (
            lambda: export_bytes(base, "svg", page=-1),
            lambda: export_bytes(base, "png", page=-99),
            lambda: export_bytes(base, "csv", page=-2),
            lambda: export_bytes(base, "pdf", page=-2),
        ):
            with self.assertRaises(SwiftOfficeError) as ctx:
                neg_call()
            self.assertEqual(ctx.exception.status_code, StatusCode.ERR_INVALID_ARG)

        with Document.from_bytes(base) as doc:
            for handle_neg in (
                lambda: doc.export_svg(page=-1),
                lambda: doc.export_png(page=-1),
                lambda: doc.export("svg", page=-5),
                lambda: doc.export("csv", page=-1),
            ):
                with self.assertRaises(SwiftOfficeError) as ctx:
                    handle_neg()
                self.assertEqual(ctx.exception.status_code, StatusCode.ERR_INVALID_ARG)

        # 3. allow_macros across all stateless functions & Document.from_file + accurate file byteSize
        with self.assertRaises(SwiftOfficeError) as ctx:
            validate_bytes(xlsm, allow_macros=False)
        self.assertEqual(ctx.exception.status_code, StatusCode.ERR_SECURITY)
        self.assertTrue(validate_bytes(xlsm, allow_macros=True)["valid"])
        self.assertIn("Macro", extract_text_bytes(xlsm, allow_macros=True))
        recalced = recalculate_bytes(xlsm, allow_macros=True)
        self.assertIn("60", extract_text_bytes(recalced, allow_macros=True))
        rep_bytes, rep_cnt = replace_text_bytes(recalced, {"{{DEPT}}": "Legal"}, allow_macros=True)
        self.assertEqual(rep_cnt, 1)
        self.assertIn(b"Legal", export_bytes(rep_bytes, "csv", allow_macros=True))
        self.assertGreater(len(convert_bytes(rep_bytes, "xlsx", allow_macros=True)), 0)
        std_clean, _ = sanitize_bytes(rep_bytes, profile="standard", allow_macros=True)
        self.assertGreater(len(std_clean), 0)
        self.assertFalse(diff_bytes(xlsm, rep_bytes, allow_macros=True)["isIdentical"])

        with self.assertRaises(SwiftOfficeError) as ctx:
            encrypt_bytes(xlsm, "pw!", allow_macros=False)
        self.assertEqual(ctx.exception.status_code, StatusCode.ERR_SECURITY)
        enc_xlsm = encrypt_bytes(xlsm, "pw!", allow_macros=True)
        self.assertTrue(inspect_bytes(enc_xlsm, password="pw!")["hasVBAMacros"])
        with self.assertRaises(SwiftOfficeError) as ctx:
            decrypt_bytes(enc_xlsm, "pw!", allow_macros=False)
        self.assertEqual(ctx.exception.status_code, StatusCode.ERR_SECURITY)
        dec_xlsm = decrypt_bytes(enc_xlsm, "pw!", allow_macros=True)
        self.assertIn(detect_format(dec_xlsm, allow_macros=True), ("xlsx", "xlsm"))

        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "macro.xlsm"
            p.write_bytes(xlsm)
            self.assertTrue(inspect_file(p)["hasVBAMacros"])
            with self.assertRaises(SwiftOfficeError):
                Document.from_file(p, allow_macros=False)
            with Document.from_file(p, allow_macros=True) as fdoc:
                self.assertEqual(fdoc.summary()["byteSize"], len(xlsm))

    def test_multithreaded_tls_concurrency(self) -> None:
        valid = make_xlsx((5, 10, 15), "ThreadTest")

        def worker(idx: int) -> None:
            if idx % 3 == 0:
                with self.assertRaises(SwiftOfficeError) as ctx:
                    Document.from_bytes(b"")
                self.assertEqual(ctx.exception.status_code, StatusCode.ERR_PARSE)
                self.assertGreater(len(str(ctx.exception)), 0)
            elif idx % 3 == 1:
                with self.assertRaises(SwiftOfficeError) as ctx:
                    export_bytes(valid, "svg", page=-7)
                self.assertEqual(ctx.exception.status_code, StatusCode.ERR_INVALID_ARG)
                self.assertIn("non-negative", str(ctx.exception))
            else:
                recalced = recalculate_bytes(valid)
                self.assertIn("30", extract_text_bytes(recalced))

        with ThreadPoolExecutor(max_workers=16) as pool:
            list(pool.map(worker, range(64)))


if __name__ == "__main__":
    unittest.main()
