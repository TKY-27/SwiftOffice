# SwiftPPTX

[日本語](README.ja.md)

Create, inspect, and edit PowerPoint presentations (`.pptx`) in Swift. SwiftPPTX runs on Apple platforms and Linux with no external Swift package dependencies.

## Installation

Add SwiftPPTX to your package dependencies and link it to your target.

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftPPTX.git", .upToNextMinor(from: "0.1.0"))
],
targets: [
    .target(name: "YourTarget", dependencies: ["SwiftPPTX"])
]
```

Requires Swift 6.0 or later and system zlib. The minimum deployment targets are macOS 14, iOS 17, tvOS 17, watchOS 10, and visionOS 1. On Debian or Ubuntu, install `zlib1g-dev`.

## Offline rendering and conversion

On iOS, iPadOS and macOS, render a slide as a CGImage, create thumbnails, export a multipage PDF or save PNG and JPEG files. SVG, self-contained HTML, Markdown, plain text and JSON also work without Apple graphics frameworks. See the [API guide](docs/Rendering.md) and [conversion example](Examples/Convert.swift).

```swift
import Foundation
import SwiftPPTX

let deck = try Presentation(contentsOf: URL(fileURLWithPath: "report.pptx"))
let image = try deck.renderSlide(at: 0)
let thumbnail = try deck.thumbnail(at: 0, maxPixelSize: 240)
let pdf = try deck.export(.pdf)
let firstSlide = try deck.export(.png(scale: 2), slideAt: 0)
try deck.exportSlides(.svg, to: URL(fileURLWithPath: "pages"))
```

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
