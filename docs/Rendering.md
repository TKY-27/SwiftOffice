# Rendering and Exporting Pages and Slides

`SwiftOfficeRender` provides a unified vector scene graph (`OfficePages` / `OfficePage`) shared across `SwiftDOCX`, `SwiftXLSX`, `SwiftPPTX`, and `SwiftOffice`. Rendering runs entirely in process with zero network access and no Microsoft Office, LibreOffice, or Keynote installation required.

## Export Formats

| Call | Output | Platforms |
| --- | --- | --- |
| `try document.pages()` | Paginated `OfficePages` collection for Word, Excel, or PowerPoint | Apple & Linux |
| `try document.export(.pdf)` | Multi-page vector PDF at native point dimensions (CoreGraphics/CoreText on Apple platforms; pure-Swift PDF 1.4 engine on Linux) | Apple & Linux |
| `try pages.page(at: 0).export(.svg)` | Standalone vector SVG with embedded media | Apple & Linux |
| `try pages.exportPages(.svg, to: directory)` | Numbered per-page files (`page-0001.svg`, ...) across all pages | Apple & Linux |
| `try document.export(.html)` | Semantic HTML5 (`SwiftDOCX` / `SwiftXLSX`) or inline-SVG deck HTML (`SwiftPPTX`) | Apple & Linux |
| `try document.export(.markdown())` | Structured GitHub-flavored Markdown | Apple & Linux |
| `try document.export(.plainText())` | UTF-8 plain text | Apple & Linux |
| `try document.export(.json)` | `Codable` JSON representation (excluding raw source ZIP bytes) | Apple & Linux |
| `try pages.page(at: 0).export(.png(scale: 2))` | PNG raster data at 2x scale | Apple platforms |
| `try pages.page(at: 0).export(.jpeg(scale: 1, quality: 0.9))` | JPEG raster data with quality in `0...1` | Apple platforms |
| `try document.thumbnail(at: 0, maxPixelSize: 320)` | Fitted sRGB `CGImage` thumbnail | Apple platforms |

`Presentation` also provides slide-specific conveniences (`renderSlide(at:scale:)`, `export(_:slideAt:)`, and `exportSlides(_:to:)`).

## DrawingML, ChartML & Typography Capabilities

- **Vector Geometry**: Evaluates full ECMA-376 `a:custGeom` custom shape guide DAGs (19 formula operations, adjustment handles, elliptical `arcTo` cubic Bézier conversion, and custom `a:rect` text bounds) alongside 85+ parametric `DrawingMLPresetShape` definitions with multi-subpath 3D facet shading (`norm`, `lighten`, `lightenLess`, `darken`, `darkenLess`).
- **Fills & Effects**: Supports solid colors (sRGB, scheme tokens, system colors, preset colors, and luminance/tint/shade transforms), linear gradients, radial/path gradients (`FillStyle.radialGradient`), picture fills (`FillStyle.picture` with cropping and custom shape clipping masks), strokes/dashes, and drop shadows.
- **Charts**: Renders all 19 ChartML chart kinds (`columnClustered`, `columnStacked`, `columnPercentStacked`, `barClustered`, `barStacked`, `barPercentStacked`, `line`, `lineStacked`, `linePercentStacked`, `pie`, `doughnut`, `area`, `areaStacked`, `areaPercentStacked`, `scatter`, `scatterLines`, `bubble`, `radar`, `radarFilled`) across PDF, SVG, and CoreGraphics bitmaps.
- **SmartArt & Markup Compatibility**: Resolves `mc:AlternateContent` branches and renders cached SmartArt `ppt/diagrams/drawingN.xml` (`dsp:drawing`) shape trees while preserving the editable SmartArt XML parts on save.
- **Word & Excel Pagination**:
  - `SwiftDOCX` performs two-pass pagination across multi-section documents (mixed portrait/landscape sizes, multi-column layouts, default/first/even headers and footers, `PAGE`/`NUMPAGES`/`DATE`/`TOC` fields, footnotes, endnotes, East Asian `w:ruby` annotations, borders, shading, leader tab stops, and repeating table headers).
  - `SwiftXLSX` tiles non-empty worksheet regions onto pages with merged cells, row/column dimensions, hidden row/column filtering, cell borders, vertical/horizontal alignment, `[Red]`/`[ColorN]` format colors, and anchored pictures/charts.

## SwiftUI / AppKit / UIKit Integration

Render large pages off the main actor and display the resulting `CGImage` with [`SlidePreview`](../Examples/SlidePreview.swift), `NSImage`, or `UIImage`:

```swift
import SwiftOffice
import SwiftUI

@MainActor
func makePreview(for document: OfficeDocument, pageIndex: Int) async throws -> CGImage {
    try await Task.detached(priority: .userInitiated) {
        try document.thumbnail(at: pageIndex, maxPixelSize: 640)
    }.value
}
```

## Resource Bounds

- Apple bitmap rendering enforces at least `1x1` pixels, at most `16,384` pixels per edge, and at most `32,000,000` total pixels per image.
- Tables and charts enforce grid bounds (`256` columns per table, `32,768` grid slots, `64` group nesting depth) and throw `OfficeExportError.sceneTooComplex` before allocation if exceeded.
- External URLs and remote images are never fetched during rendering.
