import io
import unittest
import zipfile
from swiftoffice import Document, SwiftOfficeError, inspect_bytes, version


def make_xlsx(values: tuple[int, int, int] = (10, 20, 30)) -> bytes:
    buf = io.BytesIO()
    rows = "".join(f'<row r="{i}"><c r="A{i}"><v>{v}</v></c></row>' for i, v in enumerate(values, 1))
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
    def test_end_to_end_abi(self) -> None:
        self.assertTrue(version())
        raw = make_xlsx((10, 20, 30))
        self.assertIsInstance(inspect_bytes(raw), dict)

        with Document.from_bytes(raw) as doc:
            self.assertEqual(doc.format, "xlsx")
            self.assertGreaterEqual(doc.page_count, 1)
            doc.set_cell_formula("A4", "=SUM(A1:A3)")
            doc.set_cell_text("B1", "Total")
            doc.set_cell_number("B2", 12.5)
            doc.recalculate()
            self.assertEqual(doc.get_cell("A4"), "60")
            self.assertIn("Total", doc.extract_text())

            self.assertTrue(doc.export_pdf().startswith(b"%PDF-"))
            self.assertTrue(doc.export_png(page=0, scale=2.0).startswith(b"\x89PNG"))
            self.assertIn(b"<svg", doc.export_svg(page=0))
            self.assertIsInstance(doc.sanitize(), dict)

            with Document.from_bytes(make_xlsx((10, 25, 30))) as other:
                self.assertIsInstance(doc.diff(other), dict)

            enc = doc.save_bytes(password="s3cr3t!")

        with self.assertRaises(SwiftOfficeError):
            Document.from_bytes(enc, password="wrong")
        with Document.from_bytes(enc, password="s3cr3t!") as reopened:
            self.assertEqual(reopened.get_cell("A4"), "60")


if __name__ == "__main__":
    unittest.main()
