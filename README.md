# SwiftOffice

[日本語](README.ja.md)

Read, author, edit, recalculate, validate, and render Word (`.docx`), Excel (`.xlsx`), and PowerPoint (`.pptx`) documents in pure Swift 6. All processing runs locally in memory or on disk with zero third-party Swift package dependencies, zero network access, and no Microsoft Office installation required.

## Modules

| Product | Description |
| --- | --- |
| `SwiftOffice` | Unified `OfficeDocument` API for format detection, metadata, placeholder replacement, formula recalculation, validation, and export |
| `SwiftDOCX` | WordprocessingML reader, writer, template editor, validator, and two-pass paginator |
| `SwiftXLSX` | SpreadsheetML reader, writer, 160+ function formula & dynamic array engine, ECMA-376 formatter, and validator |
| `SwiftPPTX` | PresentationML reader, writer, declarative `@PresentationBuilder` / `@SlideBuilder` DSL, layout inheritance, and validator |
| `SwiftOfficeRender` | DrawingML geometry engine (`a:custGeom` + 85+ presets), 19-kind ChartML renderer, CoreGraphics/CoreText PDF & rasterizer, and cross-platform SVG renderer |
| `SwiftOfficeCore` | Pure-Swift ZIP / ZIP64 archive engine, OLE2/CFB detector, streaming XML parser/serializer, OPC relationships, `MarkupCompatibility`, `DocumentProperties`, and `SecurityLimits` |

## Requirements & Installation

- Swift 6.0+ (`Sendable` strict concurrency throughout)
- macOS 14+, iOS / iPadOS 17+, tvOS 17+, watchOS 10+, visionOS 1+, or Linux (`zlib1g-dev` on Debian/Ubuntu)

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "YourApp",
    platforms: [.iOS(.v17), .macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/TKY-27/SwiftOffice.git", branch: "main")
    ],
    targets: [
        .target(name: "YourApp", dependencies: [
            .product(name: "SwiftOffice", package: "SwiftOffice")
        ])
    ]
)
```

Individual format modules (`SwiftDOCX`, `SwiftXLSX`, `SwiftPPTX`) can also be linked directly when only one format is needed.

## Unified Document Workflow

`OfficeDocument` inspects the Open Packaging Conventions (OPC) root relationship rather than trusting filename extensions. Unedited packages round-trip byte-for-byte; edited packages preserve unrelated parts (`customXml`, themes, styles, macros/drawings).

```swift
import Foundation
import SwiftOffice

var document = try OfficeDocument(contentsOf: inputURL)
document.replaceText(["{{CLIENT}}": "Example Corp", "{{YEAR}}": "2026"])
document.recalculate()

let report = document.validate()
precondition(!report.hasErrors, report.description)

let pages = try document.pages()
let markdown = try document.export(.markdown())
let html = try document.export(.html)
let svgFirstPage = try pages.page(at: 0).export(.svg)

#if canImport(CoreGraphics)
let pdf = try pages.export(.pdf)
let png = try pages.page(at: 0).export(.png(scale: 2))
let thumbnail = try document.thumbnail(at: 0, maxPixelSize: 320)
#endif

try document.write(to: outputURL)
```

Template and macro-enabled variants (`.dotx`, `.docm`, `.xltx`, `.xlsm`, `.potx`, `.ppsx`, `.pptm`) are rejected by default for safety and can be opted into with `allowMacroAndTemplateVariants: true`. Password-encrypted MS-OFFCRYPTO containers and legacy binary `.doc` / `.xls` / `.ppt` OLE2 files throw distinct `.encryptedDocument` and `.legacyBinaryFormat` errors.

## Word (`SwiftDOCX`)

Supports multi-section page setups (portrait/landscape, multi-column layouts, default/first-page/even-page headers and footers), dynamic fields (`PAGE`, `NUMPAGES`, `DATE`, `TOC` with two-pass pagination), footnotes, endnotes, comments, tracked revisions (`acceptAllRevisions()` / `rejectAllRevisions()`), structured document tags (`w:sdt`), East Asian Ruby (`w:ruby`), borders, shading, tab stops with leaders, merged tables, floating and inline images, DrawingML shapes, and 19-kind embedded charts.

```swift
import SwiftDOCX

var doc = WordDocument(
    blocks: [
        .paragraph("Annual Review", style: .title),
        .heading("Summary", level: 1),
        .paragraph("Prepared for {{branch}}."),
        .table(WordTable([["Quarter", "Revenue"], ["Q4", "$1.84M"]]))
    ],
    pageSetup: .a4,
    header: [.paragraph("Confidential")],
    footer: [.paragraph(WordParagraph(content: [
        .text(WordRun("Page ")), .field(.page()), .text(WordRun(" of ")), .field(.numPages())
    ], alignment: .center))]
)
doc.replaceText("{{branch}}", with: "Tokyo HQ")
try doc.write(to: wordURL)
```

## Excel (`SwiftXLSX`)

Includes a deterministic dependency-ordered recalculation engine supporting 160+ Excel functions (`XLOOKUP`, `FILTER`, `UNIQUE`, `SORT`, `SEQUENCE`, `LET`, `LAMBDA`, `MAP`, `REDUCE`, `SCAN`, `BYROW`, `BYCOL`, `MAKEARRAY`, `SUMIFS`, `INDEX`/`MATCH`, `OFFSET`, `INDIRECT`, `SUBTOTAL`, `PMT`/`NPV`/`IRR`/`XIRR`, `NETWORKDAYS`/`WORKDAY`, `TEXT`/`TEXTSPLIT`), dynamic array spilling (`#` and `#SPILL!`), 3D sheet ranges (`Jan:Mar!B2`), structured tables (`Deals[Amount]`), defined names, shared formulas, and optional Gauss-Seidel iterative convergence for circular models.

`SpreadsheetFormat` implements 4-section ECMA-376 custom number/date format strings, conditional thresholds, color overrides (`[Red]`, `[Color1..56]`), continued-fraction formatting, elapsed time (`[h]:mm:ss`), 1900/1904 date epochs, Japanese era dates (`ggge"年"m"月"d"日"` including `元年`), and `[DBNum1..3]` numeral transliteration.

```swift
import SwiftXLSX

var sheet = Worksheet(name: "Forecast", rows: [
    ["Region", "Q1", "Q2"],
    ["APAC", 1200, 1450],
    ["EMEA", 980, 1120]
])
sheet.freezePane = WorksheetFreezePane(frozenRows: 1)
try sheet.set(Cell(.blank, style: CellStyle(numberFormat: "$#,##0.00"), formula: "SUM(B2:C2)"), at: "D2")
try sheet.set(Cell(.blank, formula: "SORT(UNIQUE(A2:A3))"), at: "F2")

var workbook = Workbook(sheets: [sheet])
workbook.recalculate()
try workbook.write(to: workbookURL)
```

## PowerPoint (`SwiftPPTX`)

Author decks declaratively with `@PresentationBuilder` and `@SlideBuilder` (`Row`, `Column`, `GridBox`, `OverlayStack`, `Card`), or inspect and edit existing `.pptx` templates while preserving slide masters, layouts, embedded media, and SmartArt diagrams (`dsp:drawing` fallback rendering). Supports all 19 ChartML chart types (with embedded `.xlsx` workbooks), custom vector geometry (`a:custGeom`), 85+ parametric preset shapes, linear/radial gradients, and picture-filled shapes.

```swift
import SwiftPPTX

let chart = SlideChart(
    .columnClustered,
    title: "Quarterly Revenue",
    categories: ["Q1", "Q2", "Q3", "Q4"],
    series: [ChartSeries(name: "FY26", values: [120, 145, 168, 210])]
)

var deck = Presentation {
    Slide(layout: .titleSlide, title: "FY26 Business Review", subtitle: "Platform Division")
    Slide(title: "Revenue Trajectory") {
        Row(spacing: .pt(20)) {
            Card(title: "ARR", value: "$210M")
            ChartElement(chart, altText: "Quarterly revenue growth from Q1 to Q4")
        }
    }
}

precondition(!deck.validate().hasErrors)
try deck.write(to: deckURL)
```

## Documentation & Security

- [API & Format Coverage](docs/SwiftOffice.md)
- [Rendering & Layout Architecture](docs/Rendering.md)
- [OPC & Serialization Specification](docs/SPECIFICATION.md)
- [Security Limits & Reporting](SECURITY.md)

## Development

```sh
swift build
swift test
swift run --package-path Examples Convert input.docx output_dir
```

## License

[MIT](LICENSE) © 2026 TKY-27
