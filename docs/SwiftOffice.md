# SwiftOffice API guide

[日本語の導入例](../README.ja.md) · [PowerPoint rendering](Rendering.md) · [Runnable converter](../Examples/Convert.swift)

Use `import SwiftOffice` to open all three formats. Apps that already know their input format can import `SwiftDOCX`, `SwiftXLSX` or `SwiftPPTX` and start directly with the corresponding model.

## Open, edit and save

`OfficeDocument(contentsOf:)` accepts a local file URL. `OfficeDocument(data:)` accepts an in-memory package. Both follow the package relationship and content type, so renaming a file won't change its detected format. Pass `limits:` to constrain input processing. Use `OfficeFormat.detect(in:)` when only the type is needed.

```swift
import Foundation
import SwiftOffice

func update(_ input: URL, savingTo output: URL) throws {
    let document = try OfficeDocument(contentsOf: input)
    switch document {
    case .word(var report):
        report.replaceText("{{branch}}", with: "Central")
        try report.write(to: output)
    case .spreadsheet(var book):
        guard let index = book.sheets.firstIndex(where: { $0.name == "Visits" }) else {
            throw SpreadsheetError.invalidSheetName("Visits")
        }
        try book.sheets[index].set(1840, at: "B2")
        try book.write(to: output)
    case .presentation(var deck):
        deck.addSlide(Slide(layout: .titleSlide, title: "Central"))
        try deck.write(to: output)
    }
}
```

Use the same file type for input and output. `data()` serializes the native document to memory. Save edits to a separate file and retain the original for archival use.

## Pages and previews

`OfficeDocumentModel` provides a common API across the enum and all three models. Keep the `OfficePages` snapshot while browsing. Create a fresh snapshot after editing. Word and Excel lay out flowing content when calling `pages()`. PowerPoint builds each page on demand. All page, slide and sheet indices start at zero.

```swift
import Foundation
import SwiftOffice

func convert(_ input: URL, into directory: URL) throws {
    let document = try OfficeDocument(contentsOf: input)
    let pages = try document.pages()
    try pages.exportPages(.svg, to: directory)
    let html = try pages.export(.html)
    try html.write(to: directory.appendingPathComponent("preview.html"), options: .withoutOverwriting)
    #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
    let pdf = try pages.export(.pdf)
    try pdf.write(to: directory.appendingPathComponent("document.pdf"), options: .withoutOverwriting)
    try pages.exportPages(.jpeg(scale: 1, quality: 0.85), to: directory)
    #endif
}
```

On Apple platforms, call `try pages.page(at: 0).render(scale: 2)` for a CGImage at two pixels per point, or `try document.thumbnail(at: 0, maxPixelSize: 320)` for a bounded preview. Render large pages off the main actor. [SlidePreview](../Examples/SlidePreview.swift) accepts a CGImage from any of the three formats. Supply a useful accessibility label.

| Output | Scope and behavior |
| --- | --- |
| PDF | One page or a complete document on Apple platforms |
| PNG, JPEG | One page per image on Apple platforms |
| SVG | One static page per file, with embedded raster assets |
| HTML | Document structure for Word and Excel, visual slides for PowerPoint. Use `pages.export(.html)` for fixed layout in all formats |
| Markdown, plain text | Extract from the model with `document.export(.markdown())` or `.plainText()`. PowerPoint notes are opt-in with `includeNotes: true` |
| JSON | Decode into the corresponding Swift model. Opaque source package state is excluded. The schema follows the model version |
| CSV | Per worksheet via `try sheet.csv()`. Import with `try Worksheet(csv: text, name: "Data")` |

`export` returns Data. Requesting a single PNG, JPEG or SVG for multiple pages throws `OfficeExportError.singlePageRequired`. Use `exportPages(_:to:)` for a directory of numbered files. It creates the directory, stops on an existing file and leaves earlier files intact. An empty layout and an invalid index throw `emptyDocument` and `pageOutOfRange` respectively when exporting and accessing pages.

## Format details

- **Word** supports paragraphs, styled runs, headings, lists, links, inline images, tables, page breaks and a default header and footer. Sizes are points. Text replacement spans adjacent runs. Unedited DOCX output preserves the input bytes. For simple body replacements the writer checks that patching the original XML reproduces the requested model. Structural edits can rebuild the body and lose bookmarks, tracked revisions, footnote references, fields, text boxes, floating placement or custom character styles. Only the last section's page settings and default header and footer are modeled.
- **Excel** uses one-based row and column coordinates, including `sheet[2, 3]` for C2. Sparse cells, merged ranges, date systems, styles, row heights and column widths are supported. Use `try book.pages(forSheetAt: 1)` for the second sheet, even when hidden. Whole-book layout skips hidden sheets and hidden rows and columns. Large sheets are tiled, skipping blank tiles. Excel print areas and exact print scaling may differ. Imported anchored pictures and supported charts render from the source workbook. Chart ranges are read again on layout so cell edits can affect the preview. Creating new worksheet drawings is unsupported. Formulas use saved results, which may be stale, or show the expression if uncached. Set the cached value explicitly when authoring, for example `Cell(.number(84), formula: "B2*2")`. SwiftOffice does not execute formulas.
- **PowerPoint** uses one page per slide, including hidden slides. Use `try deck.export(.markdown(includeNotes: true), slideAt: 0)` for one slide or `try deck.exportSlides(.png(), to: directory)` on Apple platforms. See [rendering coverage](Rendering.md) for layout inheritance, supported charts, shapes, fonts and effects. Animations and embedded programs are not executed.

Hidden content can be present in model exports, including spreadsheet text, JSON and CSV. CSV escapes formula-like strings by default. Treat exported content as sensitive and review it before sharing. See [security limits](../SECURITY.md).

## Choosing an integration

For a system-managed preview, consider [Quick Look](https://developer.apple.com/documentation/quicklook). For focused spreadsheet reading, [CoreXLSX](https://github.com/CoreOffice/CoreXLSX) exposes workbook XML structures. SwiftOffice shares an editable model per format and a page API across formats, enabling offline workflows such as populating a report and exporting selected pages without a viewer or an installed office suite.

SwiftOfficeCore handles ZIP, OPC and XML. SwiftOfficeRender shares text, shapes, images, tables and charts between the format modules, using Core Text, Core Graphics and ImageIO on Apple platforms. The PowerPoint writer uses SwiftXLSX for embedded chart data. There are no runtime downloads. Available fonts and fallback metrics affect wrapping and pagination. SVG rendering depends on the viewer. Legacy binary Office files, encrypted files and macro-enabled formats are outside the supported DOCX, XLSX and PPTX profile.

Run the example from the repository root with a fresh output directory.

```sh
swift run --package-path Examples Convert report.xlsx output
```
