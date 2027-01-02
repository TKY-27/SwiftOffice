# SwiftOffice for Node.js

Read, change, calculate, convert and export Word, Excel and PowerPoint files from Node.js 20 or later. The package runs in your process through Node-API, has no dependencies and includes TypeScript types.

## Install

Download the npm package from the [GitHub release](https://github.com/TKY-27/SwiftOffice/releases) and install it with `npm install <tarball>`. It contains the native library, so you do not need Swift:

- macOS 14 or later, on arm64 and x86-64.
- Linux with glibc 2.35 or later, on arm64 and x86-64. It also needs zlib, libgcc and libstdc++ with `GLIBCXX_3.4.30`.
- Windows on x86-64, checked on Windows Server 2022. It also needs the [Microsoft Visual C++ runtime](https://aka.ms/vs/17/release/vc_redist.x64.exe).

On other systems, or from a checkout, build the library yourself:

```sh
swift build -c release --product SwiftOfficeC
npm install ./Bindings/Node
export SWIFTOFFICE_LIB_PATH="$PWD/.build/release/libSwiftOfficeC.dylib"
```

The library is called `libSwiftOfficeC.so` on Linux and `SwiftOfficeC.dll` on Windows. On Windows, the DLLs of the Swift runtime must be beside a library that you built, or on `PATH`.

## Open a document, change it and save it

On Node.js 24 or later, `using` closes the document at the end of the scope.

```js
import { writeFileSync } from "node:fs";
import { Document, StatusCode, SwiftOfficeError } from "@swiftoffice/sdk";

try {
  using doc = new Document("report.xlsx", { limits: { maxEntryCount: 4096 } });
  for (const hit of doc.search("total")) console.log(hit.location, hit.match);
  doc.setCellNumber("B2", 42);
  for (const issue of doc.recalculate()) console.log(issue.location, issue.error);
  writeFileSync("updated.xlsx", doc.saveBytes());
} catch (error) {
  if (!(error instanceof SwiftOfficeError) || error.code !== StatusCode.PASSWORD_REQUIRED) throw error;
  console.error("Supply a password when opening this workbook.");
}
```

On earlier versions, use `close()` in a `finally` block. Closing twice is safe. A call on a closed document throws `SwiftOfficeError` with `StatusCode.INVALID_ARG`.

```js
import { Document } from "@swiftoffice/sdk";

const doc = new Document(Buffer.from("item,price\ntea,3"), { filename: "items.csv" });
try {
  console.log(doc.getCell("A2"));
} finally {
  doc.close();
}
```

Pass a path, Buffer, Uint8Array or ArrayBuffer. For CSV or TSV bytes, supply a `filename` hint, or `csv` to choose how text is read, such as `{ csv: { separator: ";", infersTypes: false } }`. With `csv`, the input is read as CSV whatever its name is. The constructor also takes `password`, `allowMacros` (default false) and `limits`. See [SecurityLimits](src/index.d.ts) for the accepted keys. Values are nonnegative safe integers. Zero or omission keeps a default. All calls are synchronous and a document belongs to the worker that opened it.

- Read `format` and `pageCount`, or call `info()`, `validate()`, `diff(other)`, `placeholders()` or `extractText({ markdown: true, includeNotes: true })`.
- `doc.info()` returns `summary`, `properties` and `pageCount`. If layout fails, `pageCount` is `null`. Read `doc.pageCount` separately to get the error. Custom integer properties outside the safe JavaScript integer range are decimal strings.
- `getCell("B2")` returns the text that Excel shows, such as `"25%"`. `readCell("B2")` returns `{ type, value, text, formula }`, here with the number `0.25`.
- `sheetNames()` lists the worksheets in index order. `getRange("A1:C5")` returns rows of displayed text, up to 1,000,000 cells. `setRows("B2", [["Tea", 3], ["Coffee", 4]])` writes literal strings and numbers starting at B2.
- Write cells with `setCellText`, `setCellNumber`, `setCellBool`, `setCellDate`, `setCellFormula` and `setCellBlank`. They keep the formatting. Dates are a `Date`, written in UTC, or ISO 8601 text. `setCellFormula` does not check the formula: `validate()` reports an invalid one as `XLSX_INVALID_FORMULA`, and saving it throws `StatusCode.CONTENT`.
- `replaceText({ "{{name}}": "Ada" })` returns a count. `sanitize()` edits the document and returns a report. The default profile is `"standard"`. Pass `"strict"` or `"maximum"` for more removal.
- `export("pdf")` and `export("html")` default to the whole document. For one page use `export("jpeg", { page: 0, scale: 2, quality: 0.9 })`. SVG, PNG and JPEG default to page zero. Sheet indexes also start at zero.
- `const { data, issues } = doc.conversion("ods")` gives you a Buffer and warnings from one conversion. `conversionIssues("ods")` returns conversion warnings. `convert("ods")` changes file type. For CSV and TSV, `convert("csv", { sheet: "Totals", csv: { separator: ";", formulaEscaping: "formulasOnly" } })` chooses the worksheet by name or index and how it is written. `CSVOptions` in the types lists the keys. Output is unencrypted unless you pass a password to `saveBytes(password)` or `convert("xlsx", { password })`. Closing never saves changes.
- For raw bytes, import `detectFormat`, `inspect` or `decrypt` directly.

`detectFormat` and `inspect` accept only `password` and `limits` as options. Unknown option keys throw `SwiftOfficeError` with `StatusCode.INVALID_ARG`. In particular, use `doc.convert("xlsx", { password: "pw" })` to encrypt the result.

`StatusCode.UNSUPPORTED` means that the document cannot become the format. An unknown format name is `INVALID_ARG`. `UNSUPPORTED_ENCRYPTION` and `UNSUPPORTED_PICTURE` identify unsupported encryption and picture formats separately.
