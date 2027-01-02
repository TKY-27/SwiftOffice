# API Guide

`import SwiftOffice` gives you one type, `OfficeDocument`, for Word, Excel and PowerPoint files, and the models behind it: `WordDocument`, `Workbook` and `Presentation`. To work with one format only, import `SwiftDOCX`, `SwiftXLSX` or `SwiftPPTX`.

The [README](../README.md) starts with templates, workbooks and streaming. This page covers the rest. All examples here are compiled and run before they are published.

## Opening Documents

```swift
let document = try OfficeDocument(contentsOf: url)
print(document.format, document.summary().unitCount)
```

The content decides the format, not the file name. Only CSV and TSV need their extension. To open data instead of a file, use `OfficeDocument(data:)`. It does not recognize CSV and TSV text, so use `Workbook(csv:)` for that.

Switch over the document to reach the model. Enums can gain cases in minor releases, so include a `default` branch.

```swift
switch document {
case .word(let word): print(word.blocks.count, "blocks")
case .spreadsheet(let workbook): print(workbook.sheets.map(\.name))
case .presentation(let deck): print(deck.slides.count, "slides")
@unknown default: print("Unknown document family")
}
```

Templates open by default. Files with macros are refused unless you pass `allowMacros: true`. SwiftOffice never runs a macro.

## Error Handling

Every function that throws throws `OfficeError`. Each case stands for something that a program can react to:

```swift
do {
    _ = try OfficeDocument(contentsOf: url, password: "guess")
} catch OfficeError.passwordRequired, OfficeError.wrongPassword {
    print("Ask for the password")
} catch let error as OfficeError {
    print(error)
}
```

| Case | Meaning |
|---|---|
| `.wrongFileType` | Not an Office document, or another kind than you asked for |
| `.damaged` | The file is broken. `part` names the place inside the file. |
| `.passwordRequired`, `.wrongPassword`, `.unsupportedEncryption` | The file is encrypted |
| `.macrosNotAllowed` | The file has macros, and you did not pass `allowMacros: true` |
| `.limitExceeded` | The file is larger or deeper than the limits allow |
| `.invalidContent` | Office would not accept what you want to save. The report says what and where. |
| `.unsupportedConversion`, `.unsupportedPicture` | The format cannot be written, or a picture cannot be read |
| `.invalidArgument` | A parameter has an impossible value, such as a page that does not exist |
| `.fileAccess` | Reading or writing the file failed. `code` tells a missing file from a missing permission, if the system says so. |
| `.systemFailure` | The operating system could not do its part |

Show `description` to people, and test for the case in code. The texts can change between versions.

## API Stability, SemVer & Deprecation Policy

The following commitments begin with the first stable `1.0.0` tag. Development branches and prereleases may change before then. Under [Semantic Versioning](https://semver.org/), patches fix defects, minor releases add compatible features and major releases may break documented contracts.

| Interface | Compatibility within a major version |
|---|---|
| Swift | Public source APIs stay compatible. Include a `default` branch for extensible enums. Rebuild Swift clients when changing toolchains. Internal, package and SPI declarations are outside this policy. |
| C | Compare `swiftoffice_abi_version()` with the header’s `SWIFTOFFICE_ABI_VERSION`. Existing symbol signatures, layouts, status codes and ownership conventions remain compatible. An incompatible ABI requires a new ABI number and major release. New symbols require a library that provides them. |
| CLI | Documented subcommands, flags and exit code meanings remain compatible. Human-readable messages can change. Use JSON for automation. |
| JSON | Documented report keys retain their types and meanings. Readers should ignore additional keys. Model snapshots have the shorter lifetime described below. |
| Python and Node.js | Public functions, methods, documented exceptions and status codes follow the same release policy. Use the native library shipped with the SDK or a compatible version providing the required symbols. |

Before removing or incompatibly changing a public API, document its deprecation, replacement and migration steps in the changelog. Use language-level deprecation annotations where available. Keep the deprecated API through the current major series. A security fix may reject previously accepted unsafe input in a patch release. Such changes are documented in the release notes and security advisory.

## JSON

The models are `Codable`. Use that to keep a document for a while or to send it to another process with the same version of SwiftOffice. The JSON of `WordDocument`, `Workbook`, `Presentation` and the types inside them can change in minor versions, so do not store it for good. Save the file instead.

The JSON of reports is stable: summaries, validation, search, comparison, sanitizing, inspection and document properties. New keys can appear.

## Limits

For untrusted files, combine parser limits with [worker isolation and process limits](SECURITY.md#untrusted-files). Adjust the parser limits to your workload.

```swift
var limits = SecurityLimits.standard
limits.maxArchiveSize = 20 * 1_024 * 1_024
limits.maxTotalUncompressedSize = 200 * 1_024 * 1_024
let checked = try OfficeDocument(contentsOf: url, limits: limits)
```

[Compatibility](COMPATIBILITY.md#limits) lists the defaults.

## Saving and Converting

```swift
for issue in document.conversionIssues(to: .odt) { print(issue.code, issue.message) }
let odt = try document.convertData(to: .odt)
try document.write(to: folder.appendingPathComponent("copy.docx"))
try document.convert(to: folder.appendingPathComponent("copy.odt"))
try document.export(.pdf).write(to: folder.appendingPathComponent("copy.pdf"))
```

`write` saves the document in its own format and throws when the file name has the extension of another one. Within a format the extension decides the type: a template written to a `.docx` file becomes a document. Use `convert` to change the format, which it also takes from the extension. Both replace the file in one step, so a failure does not leave half a file.

For one page as a picture:

```swift
let pages = try document.pages()
let png = try pages.page(at: 0).export(.png(scale: 2))
```

`.export(.pdf(PDFExportOptions(conformance: .pdfA2a, language: "en-US")))` writes PDF/A, and `isTagged: true` writes a tagged PDF. See [Rendering](Rendering.md#pdfa-and-accessible-pdf).

`data(conformance: .strict)` writes Strict Office Open XML. Use `.preserve` to save an edited Strict file as Strict.

## Passwords

```swift
let locked = try document.data(password: "correct horse")
let opened = try OfficeDocument(data: locked, password: "correct horse")
```

`WordDocument`, `Workbook` and `Presentation` take the same `password` parameter. An empty password throws, so that a file is never saved unprotected by mistake.

A document does not remember its password. `data()` and `write(to:)` without `password:` save it unprotected.

This is the encryption that Office uses when you set a password to open a file. For OpenDocument, pass the password to `convertData(to: .odt, password:)`; its encryption does not detect most changes to the file. [Security](SECURITY.md) explains what each type of encryption protects.

## Word documents

```swift
var report = WordDocument(title: "Report", pageSetup: .a4) {
    WordBlock.heading("Results")
    WordParagraph(content: [.text(WordRun("Up 12 %", format: WordRunFormat(isBold: true, color: "#156082")))])
}
report.append(.table(WordTable([["Region", "Sales"], ["North", "120"]])))
report.sections[0].footer = [.paragraph("Internal")]
report.updateParagraphs { paragraph in
    if case .heading = paragraph.style { paragraph.keepsWithNext = true }
}
```

Lists, links, page numbers, notes and page breaks:

```swift
var letter = WordDocument(title: "Minutes") {
    WordBlock.listItem("Budget", kind: .numbered)
    WordBlock.listItem("New shelves", kind: .numbered, level: 1)
    WordParagraph(content: [
        .text(WordRun("See the website", hyperlink: "https://example.com")), .text(WordRun(" for details.")), .footnoteReference(1)
    ])
    WordBlock.pageBreak
    WordBlock.listItem("A bullet")
}
letter.footnotes.append(WordNote(id: 1, text: "Updated every Monday."))
letter.sections[0].footer = [.paragraph(WordParagraph(content: [.text(WordRun("Page ")), .field(.page())], alignment: .center))]
```

A document consists of sections and always has at least one. Page setup, columns, headers and footers belong to a section, notes and comments to the document. `blocks` reads the text of all sections, and `append(_:)` adds to the last one.

`updateParagraphs(_:)` visits every paragraph, also in tables and text boxes. Pass `includesHeadersAndFooters: true` to include those.

Text copied from another document does not bring its notes and comments along. Add them to `footnotes`, `endnotes` or `comments` too, and they get a free number if theirs is taken. Otherwise saving drops the references to them, and `validate()` says so.

Notes work this way in text that was read from a file. In text that you build in code or decode from JSON, a number means the note with that number in the document around it, also after you copy it into another document.

The styles of copied text do come along. If the document already has a style with the same name, that one is used, as in Word. A style ID that you set in code must exist in the document. Otherwise saving drops it, and `validate()` reports `DOCX_UNKNOWN_STYLE`.

When you change a shape or picture, saving drops the simpler version of it that some files carry for older applications, because that would still show the old state.

Word and Excel measure in points, 72 to an inch, and Excel measures column widths in characters. Slides and pictures use `Length`, which you write as `.pt(72)`, `.inches(1)` or `.cm(2.54)`.

A property such as `isBold` is `nil` when the text takes it from its style. `false` turns it off even if the style is bold.

## Slides

```swift
var deck = Presentation {
    Slide(title: "Library visits", subtitle: "Spring term")
    Slide(title: "Results", notes: "Mention the new opening hours.") {
        Row(height: .pt(110), spacing: .pt(16)) {
            Card(title: "Visits", value: "18,240", detail: "+12%")
            Card(title: "Loans", value: "6,915")
        }
        TextBox(.bullets(["Open on Sundays since April", "New study pods on the second floor"]))
        SlideTableElement(
            SlideTable(headers: ["Room", "Seats"], rows: [["Reading room", "120"], ["Media lab", "18"]]), altText: "Seats by room"
        )
    }
}
deck.append(Slide(title: "Questions?"))
deck.slides[2].elements.append(.shape(AutoShape(
    .rightArrow, frame: .pt(x: 60, y: 200, width: 120, height: 60), fill: .solid("#156082"), text: "Next"
)))
```

Several items of a slide stand below each other. `Row`, `Column` and `GridBox` divide the space in other ways, and rows without a `height` share what is left. An `OverlayStack` puts items on top of each other. Give an element of a slide a `frame` to place it yourself: it takes no room, and later elements cover earlier ones. A `frame` of `.zero`, the default, leaves the place to the layout. Inside a container the container decides, and only the size of a frame at the origin counts, such as `.pt(x: 0, y: 0, width: 200, height: 0)` for a fixed width. `append(_:)` and `insert(_:at:)` give a slide a new ID when its ID is taken.

## Charts

On a slide, a chart holds its own numbers. PowerPoint can edit them, because the file contains a small workbook with the data:

```swift
let chart = OfficeChart(
    .columnClustered, title: "Visits", categories: ["Mar", "Apr", "May"],
    series: [ChartSeries(name: "2026", values: [4_720, 4_390, 5_025], color: "#156082")]
)
let slide = Slide(title: "Visits per month") { ChartElement(chart, altText: "Visits rose to 5,025 in May") }
```

On a worksheet, a chart can follow the cells:

```swift
var sales = Worksheet(name: "Sales", rows: [["Month", "North", "South"], ["Mar", 120, 80], ["Apr", 140, 95]])
try sales.addChart(.line, from: "A1:C3", title: "Sales", at: "E2")
```

In Word, put a `WordChart` into the content of a paragraph.

Office draws the first category of a bar chart at the bottom. Set `reversesCategories` to list the categories from top to bottom.

`valueAxisScale` fixes the limits and steps of the value axis, or makes it logarithmic. Whatever stays `nil` is left to Office. A point without a value goes into `blankPoints`, so that a line has a gap there instead of falling to 0:

```swift
var visits = OfficeChart(
    .line, title: "Visits", categories: ["Mar", "Apr", "May"],
    series: [ChartSeries(name: "2026", values: [4_720, 0, 5_025], blankPoints: [1])]
)
visits.valueAxisScale = ChartAxisScale(minimum: 4_000, maximum: 5_500, majorUnit: 500)
```

## Pictures

```swift
let logo = ImageAsset(data: pngBytes)
var letter = WordDocument(blocks: [.paragraph("Dear reader,")])
letter.append(.paragraph(WordParagraph(content: [.image(WordImage(image: logo, width: 120, height: 60, altText: "Logo"))])))

var stock = Worksheet(name: "Stock")
stock.addPicture(logo, at: try CellAddress("B2"), size: .pt(width: 120, height: 60), altText: "Logo")

let cover = Slide(title: "Welcome", elements: [
    .picture(Picture(logo, frame: .pt(x: 60, y: 150, width: 240, height: 120), altText: "Logo"))
])
```

Saving converts formats that Office cannot show, or throws `OfficeError.unsupportedPicture` when the platform cannot read them. Give every picture an `altText` for people who cannot see it.


## Templates

`document.placeholders()` lists tokens such as `{{CAMPUS}}` for `replaceText(_:)`. Use each token as it is returned: `{{DATE}}` does not replace `{{ DATE }}`. A token is found even if its letters have different formats.

To repeat a table row, copy it and fill each copy:

```swift
var letter = WordDocument(blocks: [.table(WordTable([["Item", "Price"], ["{{ITEM}}", "{{PRICE}}"]]))])
if case .table(var table) = letter.blocks[0] {
    let template = table.rows.removeLast()
    for (item, price) in [("Tea", "3.00"), ("Milk", "2.10")] {
        var row = template
        row.replaceText(["{{ITEM}}": item, "{{PRICE}}": price])
        table.rows.append(row)
    }
    letter.sections[0].blocks[0] = .table(table)
}
```

## Cells and formulas

```swift
var book = Workbook(sheets: [Worksheet(name: "Plan", rows: [["Seats", 120], ["Used", 90]])])
book.sheets[0]["B3"] = Cell(style: CellStyle(numberFormat: "0%"), formula: "B2/B1")
book.recalculate()
for problem in book.formulaErrors() { print(problem.location, problem.error.rawValue) }
if let used = book.sheets[0]["B3"] {
    print(used.displayText(uses1904DateSystem: book.uses1904DateSystem))
}
```

Changing a cell does not calculate anything. Call `recalculate()` when you need the results. Otherwise Excel calculates them when it opens the file. A formula that Excel could not read, such as one with a missing bracket, stops the save.

`sheet["B3"] = …` stops the program when the text is not a cell reference. For references that users type, call `try sheet.set(_:at:)`, which throws.

`sheet.rows` starts at the top-left cell of the used range and builds one row at a time. Missing cells are `nil`.

Colors have six hexadecimal digits with or without a leading `#`, such as `"#156082"`. Others are validation errors and stop a save.

## Search

```swift
for match in document.search("budget") {
    print(match.place, match.before + "[" + match.match + "]" + match.after)
}
```

`search` looks everywhere that `replaceText` changes text, and returns every occurrence. `place` is meant for people, such as `table 1, row 2, column 3`, `footnote 4` or `Sheet1!B2`. `location` is meant for code and names the slide, section or cell.

## Compare

```swift
var changed = document
changed.replaceText("Draft", with: "Final")
for entry in document.diff(against: changed).entries {
    print(entry.kind, entry.path)
}
```

## Validate

```swift
let report = document.validate()
for issue in report.errors { print(issue.code, issue) }
```

Errors are structural problems. Warnings are about links, accessibility, content that other applications may show differently, and parts of the file that name a missing relationship.

## Sanitization

```swift
let (clean, removed) = try document.sanitized(options: .strict)
print(removed.removedComments, "comments removed")
```

There are three levels: `.standard`, `.strict` and `.maximum`. [Security](SECURITY.md) lists what each one removes and what it leaves. If a step fails, the call throws and you get no document.

## Digital Signatures and Inspection

```swift
let inspection = try OfficeDocument.inspect(data: bytes)
for signature in inspection.signatureDetails {
    print(signature.signerSubject ?? "unknown signer", signature.coversAllContentParts)
}
```

A verified signature means that the content did not change after signing. It does not mean that you can trust the signer. [Security](SECURITY.md) explains the difference.

To sign an Office file, create an `OfficeSigningIdentity(privateKey:certificateChain:)` and call `document.signedData(using:)`. It returns the signed file; saving the document again does not include the signature. Implement `DocumentSigner` to keep the key in a hardware token.

## Charts Linked to Worksheet Cells

A chart can follow cells on its own sheet or on another sheet. Change the cells to update the chart, including after reopening the workbook.

```swift
var sheet = Worksheet(name: "Orders", rows: [
    ["Month", "Retail", "Wholesale"],
    ["April", 12, 30],
    ["May", 18, 27]
])
try sheet.addChart(.columnClustered, from: "A1:C3", title: "Sales", at: "E2")
var book = Workbook(sheets: [sheet])
book.sheets[0]["B3"] = 21
try book.write(to: folder.appendingPathComponent("sales.xlsx"))
```

Here the first row names the series and the first column supplies the months. Write separate columns as in Excel, such as `from: "A1:A3,C1:C3"`. For series in rows, pass `seriesInRows: true`. An overview sheet can use `from: "Orders!A1:C3"`. SwiftOffice looks up the range when saving or drawing. Call `book.recalculate()` first if you changed the inputs of formulas.

## Streaming Large Workbooks

`StreamingXLSXWriter` writes each row as you hand it over, so memory use does not grow with the number of rows:

```swift
let writer = try StreamingXLSXWriter(url: folder.appendingPathComponent("large.xlsx"), sheetName: "Data")
for row in 1...10_000 {
    try writer.writeRow([.number(Double(row)), .text("Item \(row)")])
}
try writer.finish()
```

Text is stored in each row. `StreamingXLSXReader` reads rows the same way, but keeps the table of shared strings in memory.

## CSV and TSV files

SwiftOffice detects numbers, dates and the text encoding. To preserve identifiers, integers with leading zeros or more than 15 digits stay text. Files with data outside Excel's grid, or with a quote that is never closed, are refused.

CSV and TSV export enough digits to recover the stored number, even when Excel displays fewer. For example, `0.1 + 0.2` stored as `0.30000000000000004` keeps those digits. A decimal fraction or a number in scientific notation imports as a number if its shortest `Double` representation keeps all its significant digits. Whole numbers from 1E15 on are written in scientific notation, such as `9.007199254740994e+15`, and come back as the same number. Plain integers with more than 15 digits are taken for identifiers and import as text. For formatted values use `plainText()`.

A byte order mark identifies UTF-8 and UTF-16. Without one, SwiftOffice uses zero bytes and the alignment of separators and line breaks to detect UTF-16. It distinguishes Shift_JIS and Windows-1252 by how the text looks. Very short fields can be ambiguous. If you know the encoding, decode the text yourself:

```swift
let text = String(decoding: csvBytes, as: UTF8.self)
let sheet = try Worksheet(csv: text)
let tsv = try sheet.csv(options: .tsv)
```

Use `Worksheet(csv: csvBytes)` or `Workbook(csv: csvBytes)` to detect the encoding. Set `infersTypes: false` to keep all fields as text. Dates are exported in UTC as ISO 8601 timestamps, including midnight.

- `formulaEscaping: .all` prefixes formula-like text with an apostrophe, including signed numbers stored as text. This is the default.
- `.formulasOnly` protects formula-like text while leaving signed numbers unchanged.
- `.none` is for files that no spreadsheet program will open.

CSV leaves out types, formulas and styles. Save a sidecar next to the text to keep them:

```swift
let sheet = try Worksheet(csv: csvBytes)
let (csvText, sidecar) = try sheet.csvWithSidecar()
let sidecarJSON = try JSONEncoder().encode(sidecar)
let restored = try Worksheet(csv: csvText, sidecar: JSONDecoder().decode(DelimitedTextSidecar.self, from: sidecarJSON))
print(restored.name)
```

## Command Line

`swiftoffice --help` lists the commands, `swiftoffice <command> --help` the options of one. `swiftoffice completions zsh` writes completions for your shell.

For CSV and TSV, `convert` and `export` take `--sheet`, `--separator`, `--input-separator`, `--no-infer-types` and `--formula-escaping`. For PDF, `export` takes `--conformance`, `--tagged`, `--language` and `--title`. Signing and Strict output are available from Swift only.

Commands end with exit code 0 for success, 1 for a failure or a negative result such as a file that does not validate, and 2 for wrong usage.

`recalc`, `replace` and `sanitize` protect the result with the password that the original needed. `convert` and `export` do not, and print a warning.

Do not put a password in the command itself, where other users of the computer can see it. Use `--password-stdin`, `--password-env` or the variable `SWIFTOFFICE_PASSWORD`.
