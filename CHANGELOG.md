# Changelog

## 1.0.0

SwiftPPTX is now SwiftOffice. The package still writes presentations and also opens, edits, calculates, converts and draws Word documents and Excel workbooks. It has a command-line tool and libraries for C, Python and Node.js. Only version 0.1.0 of SwiftPPTX was published before.

### New

- **One type for every file.** `OfficeDocument` opens Word, Excel and PowerPoint files, OpenDocument, CSV, and the old formats `.doc`, `.xls`, `.ppt` and `.xlsb`. The content decides the format, not the file name.
- **Word.** `WordDocument` reads and writes text, styles, lists, tables, sections, headers, footers, notes, comments, tracked changes, content controls, equations, pictures, shapes and charts.
- **Excel.** `Workbook` reads and writes cells, styles, tables, charts, pictures, pivot tables, conditional formats and data validation. It calculates more than 450 functions, including dynamic arrays and `LAMBDA`. Renaming a sheet, a table or a column updates the formulas that refer to it. `StreamingXLSXReader` and `StreamingXLSXWriter` handle one row at a time.
- **PowerPoint.** A save changes only the shapes and text you edit. The rest of each slide keeps its original XML. Slides can have sections, comments, transitions and embedded media.
- **Pages.** Every document exports to PDF, SVG, PNG, JPEG, HTML and Markdown without Office, on every platform. Arabic, Hebrew, Thai and Hindi text is shaped and ordered.
- **Search, compare and validate.** `search(_:)`, `placeholders()`, `diff(against:)` and `validate()` work on all formats and say where they found something.
- **Passwords, signatures and sanitizing.** Files with a password can be opened and written. `OfficeDocument.inspect(data:)` checks digital signatures. `sanitize(options:)` removes metadata, comments, external links and hidden content, and with `.maximum` also macros.
- **Command line, C, Python and Node.js.** `swiftoffice --help` lists the commands. The three languages share one native library.
- **More platforms.** Windows and WebAssembly.

[Compatibility](docs/COMPATIBILITY.md) lists what each format supports, and what it does not.

### Moving from SwiftPPTX 0.1.0

Change the package URL to `https://github.com/TKY-27/SwiftOffice.git`. The product is still called `SwiftPPTX`. Most code only needs new names:

| SwiftPPTX 0.1.0 | SwiftOffice |
|---|---|
| `addSlide(_:)`, `insertSlide(_:at:)` | `append(_:)`, `insert(_:at:)` |
| `extractPlainText(includeNotes:)` | `plainText(options:)` |
| `extractMarkdown(includeNotes:)` | `markdown(includesSpeakerNotes:)` |
| `WriteOptions` | `PresentationWriteOptions` |
| `SlideChart` | `OfficeChart` |
| `TableCell`, `TableRow`, `TableElement`, `CellBorders` | `SlideTableCell`, `SlideTableRow`, `SlideTableElement`, `SlideTableCellBorders` |
| `MetricCard`, `EMU` | `Card`, `Length` |
| `SlideSize`, `SlidePoint`, `SlideFrame`, `SlideInsets` | `OfficeSize`, `OfficePoint`, `OfficeFrame`, `OfficeInsets` |
| `StrokeStyle`, `FillStyle`, `ShadowStyle`, `TextAlignment` | `OfficeStrokeStyle`, `OfficeFillStyle`, `OfficeShadowStyle`, `OfficeTextAlignment` |
| `.tx1`, `.bg1`, `.dk1`, `.lt1`, `.hlink` | `.text1`, `.background1`, `.dark1`, `.light1`, `.hyperlink` |
| `.lgDash`, `.sysDot`, `.sysDash` | `.longDash`, `.systemDot`, `.systemDash` |
| `TextStyle.system(size:bold:italic:)` | `TextStyle.system(size:isBold:isItalic:)` |
| `SlideColor`, `SlideHyperlink`, `SlideElement` | `OfficeColor`, `OfficeHyperlink`, `PageElement` |
| `RotationAngle`, `.degrees(45)` | `Double`, `45` |
| `TextStyle.highlight`, `characterSpacingPoints` | `highlightColor`, `characterSpacing` |
| `ParagraphStyle.spaceBeforePoints`, `spaceAfterPoints` | `spacingBefore`, `spacingAfter` |
| `PlaceholderDescriptor(type: "ctrTitle")` | `PlaceholderDescriptor(kind: .centeredTitle)` |
| `.arrowRight`, `.arrowLeft`, `.arrowUp`, `.arrowDown` | `.rightArrow`, `.leftArrow`, `.upArrow`, `.downArrow` |
| `Connector.presetGeometry`, a `String` | `Connector.geometry`, a `PresetGeometry` |
| `PPTXError` | `OfficeError`, with one case for each thing a program can react to |

Some behavior changed too:

- `write(to:)` throws when the file name has the extension of another format.
- A color that is not six hexadecimal digits stops a save. It became black before.
- A slide with a title and a subtitle becomes a title slide unless you name a layout.
- A new presentation has no author and no dates unless you set them. They were "SwiftPPTX" and 1 January 1980 before.
- Files with macros are refused unless you pass `allowMacros: true`.
- ZIP archives, XML trees, OPC packages and text measuring are no longer public.
