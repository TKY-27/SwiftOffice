# swiftoffice (Python SDK)

Zero-dependency `ctypes` bindings for `libSwiftOfficeC`, providing Office document inspection, formula evaluation, Content Disarm & Reconstruction (CDR), cryptographic `[MS-OFFCRYPTO]` encryption/decryption, structural Myers LCS diffing, and vector/raster/PDF export across `.docx`, `.xlsx`, `.pptx`, `.odt`, `.ods`, `.odp`, and legacy `.doc`/`.xls`/`.ppt`/`.xlsb`.

## Requirements

- Python 3.9+
- Built `SwiftOfficeC` shared library (`libSwiftOfficeC.dylib`, `libSwiftOfficeC.so`, or `SwiftOfficeC.dll`)

## Installation

```bash
swift build -c release --product SwiftOfficeC
pip install ./Bindings/Python
```

Set `SWIFTOFFICE_LIB_PATH` if the shared library is outside `.build/release`, `.build/debug`, or standard system library paths:

```bash
export SWIFTOFFICE_LIB_PATH=/path/to/libSwiftOfficeC.dylib
```

## Usage

```python
from swiftoffice import (
    Document,
    convert_bytes,
    export_bytes,
    extract_text_bytes,
    recalculate_bytes,
    replace_text_bytes,
    sanitize_bytes,
)

# Stateless buffer operations (macro-enabled variants blocked unless allow_macros=True)
recalculated = recalculate_bytes(xlsx_bytes)
updated, count = replace_text_bytes(recalculated, {"{{QUARTER}}": "Q4"})
pdf_bytes = export_bytes(updated, "pdf")
clean_bytes, cdr_report = sanitize_bytes(xlsm_bytes, profile="government")

# Context-managed document handle
with Document.from_file("model.xlsx", allow_macros=False) as doc:
    doc.set_cell_formula("D2", "=SUM(B2:C2)")
    doc.recalculate()
    info = doc.summary()
    svg_bytes = doc.export_svg(page=0)
```

## License

MIT
