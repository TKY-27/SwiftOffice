# SwiftOffice

[日本語](README.ja.md)

Read, create, edit and convert Word (DOCX), Excel (XLSX) and PowerPoint (PPTX) files in Swift. All processing runs locally. No Office installation, web service or third-party Swift package is required.

## Installation

Requires Swift 6.0+, iOS or iPadOS 17+, or macOS 14+. On Linux install the system zlib development package. In Xcode, add this repository as a package dependency, select the `main` branch and choose the `SwiftOffice` product. The older `0.1.0` tag only contains PowerPoint support.

For SwiftPM, set `repository` to the last component of the GitHub repository name, currently `SwiftPPTX` or `SwiftOffice` after renaming.

```swift
// swift-tools-version: 6.0
import PackageDescription

let repository = "SwiftOffice"
let package = Package(
    name: "YourApp",
    platforms: [.iOS(.v17), .macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/TKY-27/\(repository).git", branch: "main")
    ],
    targets: [
        .target(name: "YourApp", dependencies: [
            .product(name: "SwiftOffice", package: repository)
        ])
    ]
)
```

You can also link `SwiftDOCX`, `SwiftXLSX` or `SwiftPPTX` individually. `SwiftOfficeRender` provides page drawing and `SwiftOfficeCore` handles ZIP, XML and OPC.

## Open and convert a file

`OfficeDocument` detects the format from the package contents. Page indices start at zero. Keep the result of `pages()` for browsing or batch conversion.

```swift
import Foundation
import SwiftOffice

let document = try OfficeDocument(contentsOf: inputURL)
let pages = try document.pages()
let markdown = try document.export(.markdown())
let html = try document.export(.html)
let json = try document.export(.json)
try pages.exportPages(.svg, to: outputDirectory)

#if canImport(CoreGraphics)
let thumbnail = try pages.page(at: 0).thumbnail(maxPixelSize: 320)
let pdf = try pages.export(.pdf)
let firstPage = try pages.page(at: 0).export(.png(scale: 2))
#endif
```

On Apple platforms you can export PDF, PNG, JPEG and CGImage previews. SVG, HTML, Markdown, plain text and JSON are available on Linux as well. For Word and Excel, `document.export(.html)` produces semantic content and `pages.export(.html)` preserves page positions.

Run the [conversion example](Examples/Convert.swift) from the repository root with a local input file and a fresh output directory.

```sh
swift run --package-path Examples Convert report.docx output
```

## Word

```swift
import SwiftOffice

var report = WordDocument(blocks: [
    .heading("Library visits"),
    .paragraph("Branch: {{branch}}"),
    .table(WordTable([["Month", "Visits"], ["May", "1840"]]))
])
report.replaceText("{{branch}}", with: "Central")
try report.write(to: wordURL)
```

## Excel

```swift
import SwiftOffice

var sheet = Worksheet(name: "Visits", rows: [["Month", "Visits"], ["May", 1840]])
try sheet.set(Cell(.number(3680), formula: "B2*2"), at: "C2")
let book = Workbook(sheets: [sheet])
try book.write(to: workbookURL)
let csv = try sheet.csv()
```

Formulas retain their expressions and cached results. Recalculation is left to a spreadsheet application. Pagination and styling can differ from Office. Editing may discard unsupported content. Read the [API and limits](docs/SwiftOffice.md), [rendering guide](docs/Rendering.md) and [security policy](SECURITY.md).

## Create a presentation

This example writes a two-slide presentation with speaker notes. `Row` arranges the cards side by side and sizes them to fit the slide.

```swift
import Foundation
import SwiftPPTX

var deck = Presentation {
    Slide(layout: .titleSlide, title: "Library visits", subtitle: "Spring 2026")

    Slide(title: "May highlights", notes: "The reading room reopened in May.") {
        Row(spacing: .pt(16)) {
            Card(title: "Visits", value: "1,840")
            Card(title: "New members", value: "76")
        }
    }
}

try deck.write(to: URL(fileURLWithPath: "visits.pptx"))
```

Use `Column`, `GridBox`, or `OverlayStack` to combine elements, or set frames directly. Apple platforms use Core Text for text measurement and ImageIO for image conversion. Linux estimates text widths and embeds upright PNG, JPEG, GIF, BMP, and TIFF images without conversion.

## Charts and tables

Add a chart and a table to the same slide. SwiftPPTX embeds an Excel workbook so you can edit the chart data in PowerPoint.

```swift
let chart = SlideChart(
    .columnClustered,
    categories: ["March", "April", "May"],
    series: [ChartSeries(name: "Visits", values: [1260, 1510, 1840])]
)
let table = SlideTable(
    headers: ["Month", "Visits"],
    rows: [["March", "1,260"], ["April", "1,510"], ["May", "1,840"]]
)

deck.addSlide(Slide(title: "Monthly visits") {
    Row(spacing: .pt(20)) {
        ChartElement(chart, altText: "Visits rose from 1,260 in March to 1,840 in May.")
        TableElement(table, altText: "Monthly visits from March through May")
    }
})

try deck.write(to: URL(fileURLWithPath: "report.pptx"))
```

## Edit a template

Given a `template.pptx` containing `{{BRANCH}}`, replace the placeholder and extract the slide text and notes as Markdown. The placeholder can span multiple text runs in a paragraph.

```swift
import Foundation
import SwiftPPTX

var template = try Presentation(contentsOf: URL(fileURLWithPath: "template.pptx"))
template.replaceText(["{{BRANCH}}": "Central Library"])
print(template.extractMarkdown(includeNotes: true))
try template.write(to: URL(fileURLWithPath: "proposal.pptx"))
```

SwiftPPTX retains many unedited package parts, including custom layouts and embedded media. Check complex templates in your target application before distributing them. Keep the original file if you need to preserve all formatting and extensions.

## Validation

`validate()` reports structural errors and warnings about text overflow, missing titles, alternative text, and contrast. Enable validation on write to stop the export on errors.

```swift
print(deck.validate())
try deck.write(
    to: URL(fileURLWithPath: "checked.pptx"),
    options: WriteOptions(validateBeforeWrite: true)
)
```

See the [security policy](SECURITY.md) for input limits and private reporting.

## Development

Run `swift build` and `swift test` from the repository root. To generate the [sample deck](Tests/SwiftPPTXTests/VisualShowcaseTests.swift), run the following command.

```sh
SWIFTPPTX_SHOWCASE_OUT="$PWD/showcase.pptx" swift test --filter VisualShowcaseTests
```

The [technical specification](docs/SPECIFICATION.md) covers layout, package structure, and serialization. See [Contributing](.github/CONTRIBUTING.md) for bug reports and pull requests.

## License

[MIT](LICENSE) © 2026 TKY-27
