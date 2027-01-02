# SwiftOffice for Python

Read, change, calculate, convert and export Word, Excel and PowerPoint files from Python 3.9 or later. The package uses only the standard library and includes type information.

## Install

Download the wheel for your platform from the [GitHub release](https://github.com/TKY-27/SwiftOffice/releases) and install it with `python -m pip install <wheel>`. The wheels contain the native library, so you do not need Swift:

- macOS 14 or later, on arm64 and x86-64.
- Linux with glibc 2.35 or later, on arm64 and x86-64. It also needs zlib, libgcc and libstdc++ with `GLIBCXX_3.4.30`.
- Windows on x86-64, checked on Windows Server 2022. It also needs the [Microsoft Visual C++ runtime](https://aka.ms/vs/17/release/vc_redist.x64.exe).

On other systems, or from a checkout, build the library yourself:

```sh
swift build -c release --product SwiftOfficeC
python3 -m pip install ./Bindings/Python
export SWIFTOFFICE_LIB_PATH="$PWD/.build/release/libSwiftOfficeC.dylib"
```

The library is called `libSwiftOfficeC.so` on Linux and `SwiftOfficeC.dll` on Windows. Call `swiftoffice.load_library(path)` before first use or set `SWIFTOFFICE_LIB_PATH` to select a library explicitly. An invalid selection raises `SwiftOfficeError`. Otherwise the SDK searches the package, checkout builds and system library folders. On Windows, set `SWIFTOFFICE_SWIFT_RUNTIME_DIR` if the DLLs of the Swift runtime are neither beside the library nor on `PATH`.

## Open a document, change it and save it

```python
from pathlib import Path
from swiftoffice import Document, StatusCode, SwiftOfficeError

try:
    with Document.from_file("report.xlsx", limits={"max_entry_count": 4096}) as doc:
        for hit in doc.search("total"):
            print(hit["location"], hit["match"])
        doc.set_cell_number("B2", 42)
        for issue in doc.recalculate():
            print(issue["location"], issue["error"])
        Path("updated.xlsx").write_bytes(doc.save_bytes())
except SwiftOfficeError as exc:
    if exc.status_code == StatusCode.PASSWORD_REQUIRED:
        print("Supply password= when opening this workbook.")
    else:
        raise
```

`Document.from_bytes(data, filename="items.csv")` accepts bytes, a bytearray or a memoryview. The filename is a hint for CSV and TSV. To choose how text is read, pass `csv`, for example `csv={"separator": ";", "infers_types": False}`. The data is then read as CSV whatever its name is. Both constructors accept `password`, `allow_macros` (default false) and a `limits` dictionary. Use the snake_case names from [the C header](../../Sources/SwiftOfficeC/include/swiftoffice.h). Zero or omission keeps a default. Sheet and page indexes start at zero.

Use `info()`, `validate()`, `diff(other)`, `placeholders()` and `extract_text(markdown=True, include_notes=True)` to read a document. `replace_text({"{{name}}": "Ada"})` returns the replacement count. Formulas keep their old results unless you pass `recalculate=True`. `replace_text_bytes` calculates them unless you pass `recalculate=False`. `sanitize()` edits the document and returns a report. Its default profile is `"standard"`. Select `"strict"` or `"maximum"` explicitly for more removal.

`get_cell("B2")` returns the text that Excel shows, such as `"25%"`. `read_cell("B2")` returns a dictionary with `type`, `value`, `text` and `formula`, here with the number `0.25`. Dates are ISO 8601 text in UTC.

Write cells with `set_cell_text`, `set_cell_number`, `set_cell_bool`, `set_cell_date`, `set_cell_formula` and `set_cell_blank`. They keep the formatting. Dates are a `date`, a `datetime` or ISO 8601 text. Excel has no time zones, so a `datetime` with one is written in UTC. `set_cell_formula` does not check the formula: `validate()` reports an invalid one as `XLSX_INVALID_FORMULA`, and saving it raises `StatusCode.CONTENT`.

Use `doc.sheet_names` to list worksheets in index order. `doc.get_range("A1:C5")` returns rows of displayed text, up to 1,000,000 cells. `doc.set_rows("B2", [["Tea", 3], ["Coffee", 4]])` writes literal strings and numbers starting at B2. These helpers call the cell APIs individually and do not lock the sheet for the entire operation.

`doc.info()` returns `summary`, `properties` and `pageCount`. If the pages cannot be laid out, `pageCount` is `None`. Read `doc.page_count` separately to get the error.

`export("pdf")` and `export("html")` default to the whole document. Supply `page=0` to export one page. SVG, PNG and JPEG default to page zero. `data, issues = doc.conversion("ods")` returns the bytes and warnings from one conversion. `conversion_issues("ods")` returns conversion warnings. `convert("ods")` changes file type. For CSV and TSV, `convert("csv", sheet="Totals", csv={"separator": ";", "formula_escaping": "formulasOnly"})` chooses the worksheet by name or index and how it is written. `CSVOptions` lists the keys. Saves are unencrypted unless you pass a password to `save_bytes(password)` or `convert("xlsx", password=password)`. Closing releases the handle without saving. Calls after close raise `SwiftOfficeError`.

For raw bytes use `detect_format`, `inspect_bytes` or `decrypt_bytes`. Six shortcuts open and close a document for you. `convert_bytes`, `export_bytes`, `extract_text_bytes` and `recalculate_bytes` return the result directly. `replace_text_bytes` returns `(bytes, count)` and `sanitize_bytes` returns `(bytes, report)`.

The editing shortcuts `replace_text_bytes`, `recalculate_bytes` and `sanitize_bytes` keep the input file's protection by default. Pass `password` to open a protected file. Omit `output_password` or set it to `None` to keep that password. A nonempty `output_password` sets a new password, including for a plain input. Use `remove_password=True` to save a plain copy. Combining removal with a new password or passing an empty output password raises `SwiftOfficeError`.

```python
from swiftoffice import recalculate_bytes

updated = recalculate_bytes(data, password=old_password)
rotated = recalculate_bytes(data, password=old_password, output_password=new_password)
plain = recalculate_bytes(data, password=old_password, remove_password=True)
```

For `convert_bytes`, `password` opens the input and `output_password` protects the result. Conversion defaults to unencrypted output. Unknown keyword arguments raise `TypeError` naming the argument.

`SwiftOfficeError.status_code` keeps unknown status codes as integers. `StatusCode.UNSUPPORTED` means that the document cannot become the format. An unknown format name is `INVALID_ARG`. `UNSUPPORTED_ENCRYPTION` and `UNSUPPORTED_PICTURE` identify unsupported encryption and picture formats separately.
