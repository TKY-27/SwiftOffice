import io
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

        # Handle-based API
        with Document.from_bytes(raw) as doc:
            self.assertEqual(doc.format, "xlsx")
            self.assertGreaterEqual(doc.page_count, 1)
            self.assertIsInstance(doc.summary(), dict)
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


if __name__ == "__main__":
    unittest.main()
