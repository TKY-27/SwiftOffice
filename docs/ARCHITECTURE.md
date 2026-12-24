# Architecture

This page is for contributors. It explains how the code is divided, how a file moves through it, and the rules that keep saved files intact.

## Targets

```text
SwiftOfficeCore          ZIP, OPC packages, XML, compound files, encryption, limits
└── SwiftOfficeRender    fonts, colours, shapes, charts, page drawing, PDF, SVG, PNG, JPEG
    ├── SwiftDOCX        Word documents
    ├── SwiftXLSX        workbooks, formulas, CSV, streaming
    └── SwiftPPTX        presentations
        └── SwiftOffice  one API over the three, old formats, OpenDocument, sanitizing, comparing, signatures
            ├── SwiftOfficeC       C interface, also loaded by Python and Node.js
            └── SwiftOfficeCLIKit  commands of the `swiftoffice` tool
```

The three format modules never import each other. Code they share belongs in `SwiftOfficeRender` or `SwiftOfficeCore`.

`SwiftOfficeCLI` contains only the `main.swift` that starts `SwiftOfficeCLIKit`. Tests link the kit, because SwiftPM 6.0 cannot test an executable on Windows.

There are no package dependencies. Apple platforms and Linux use the system zlib. Windows and WebAssembly use the DEFLATE code in `PureDeflateCodec.swift`.

## Opening a file

1. `OfficeDocument` looks at the content, not the file name, to choose a format. Only CSV and TSV depend on the extension.
2. `ZIPArchive` or `StreamingZIPArchive` reads the central directory and checks it against `SecurityLimits`. Parts are decompressed when something asks for them.
3. `OPCPackage` resolves content types and relationships.
4. The format module reads parts into a value-type model: `WordDocument`, `Workbook` or `Presentation`. Worksheet rows and shared strings are handed over one at a time, so no full XML tree of a sheet exists.

Old binary formats and OpenDocument have their own readers in `SwiftOffice`. They produce the same models.

## Saving without losing anything

The models describe less than the file formats do. To keep the rest, each model remembers what it was read from, and a save compares the two. What is equal is written back as it was. Everything else is patched or generated.

| Format | Unit that is kept | Where |
|---|---|---|
| Word | Paragraph, table, row, cell, run, picture or content control | `WordSource.swift`, `WordWriterSources.swift`, `WordPropertyPreservation.swift` |
| Excel | The whole workbook if nothing changed, otherwise each cell and each part | `Workbook.data`, `WorksheetWriter.swift` |
| PowerPoint | Slide, then element and text run inside an edited slide | `ImportedSlideWriter.swift`, `SlideXMLPatch.swift`, `CommentPlan.swift` |

Three rules follow from this:

- **A comparison that decides to reuse source XML must cover everything the source can hold.** If a caller removes something that the public `==` does not see, the original must not come back. `Worksheet.isUnchanged(from:)` is stricter than `==` for this reason.
- **Source XML belongs to one package.** Word blocks carry an import token. In another document, or after the sanitizer rebuilt the file, they are generated from the model.
- **Names are resolved by namespace, not by prefix.** Producers choose their own prefixes, and some switch them inside a part.

Text replacement in Word (`replaceText`) edits the text nodes of the original XML directly and does not rebuild anything.

## Formulas

`FormulaParser` builds a tree. `FormulaDependencyScheduler` orders the cells, finds cycles, and hands them to `FormulaEvaluationEngine`. Results of dynamic arrays spill into neighbouring cells and are tracked so that a later calculation can remove them.

A formula from a file without dynamic arrays is calculated the way it was entered, with implicit intersection: where one value is expected, a range gives the cell in the same row or column. `Cell.usesImplicitIntersection` records this. Assigning `formula` turns it off, so formulas that you write are dynamic.

A formula that needs another workbook or an unknown function records a `MissingInput`. Its cell keeps the value that the last application saved.

## Drawing pages

Each module lays its content out into `OfficePages`. A page is a list of drawing commands that does not depend on the output. PDF, SVG and bitmaps are written from the same commands, so they agree with each other.

Layout and drawing must measure text with the same font. If they do not, lines overflow. Do not measure with a system API in one place and with font tables in another.

## Handling hostile input

Every reader treats the file as untrusted.

- Sizes, counts, depths and ratios are checked before memory is reserved. Limits come from `SecurityLimits`.
- Numbers from files go through failing or clamping conversions. `Int(someDouble)` crashes on a crafted value.
- Work must grow linearly with the size of the file. Watch for `contains`, `first(where:)` and array copies inside loops.
- No code opens a network connection or a file that a document names.

[Security](SECURITY.md) describes sanitizing, signatures and encryption.

## Checks

| Check | How |
|---|---|
| Unit and round-trip tests | `swift test` |
| Style | `swiftlint lint --strict` |
| Saved files against the ECMA-376 schemas | `Scripts/validate-ecma376-xsd.py` |
| Saved files against Microsoft's Open XML SDK, and rules that only Office knows | `Scripts/validate-openxml` |
| Pictures of pages against LibreOffice | `Scripts/visual-diff.py` |
| [Seeded mutation sample](Verification.md#mutation-testing) | `Scripts/mutation-test.py` |
| [Changed and damaged files](Verification.md#fuzzing) | `Fuzz/fuzz.sh`, on Linux |
| Speed and memory against other libraries | `Scripts/compare-libraries.py` |
| [Z3 models, bounds and comparisons with Swift](Verification.md) | `Scripts/formal-verify.py` |

Continuous integration builds with Swift 6.0.3, whose type checker is slower than newer ones. Split long expressions and give intermediate values a type.
