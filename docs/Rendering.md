# Rendering and exporting slides

Use `SwiftPPTX` or `SwiftOffice`. See [SwiftOffice](SwiftOffice.md) for Word and Excel. No Keynote, Office installation, network connection, external process or third-party runtime is required. Pass a local file URL or use `Presentation(data:)` with bytes already in memory. A document picker may require the host app to obtain security-scoped access before reading the file.

## Choosing an API

| Call | Result |
| --- | --- |
| `try deck.renderSlide(at: 0, scale: 2)` | sRGB `CGImage`, 2 pixels per point |
| `try deck.thumbnail(at: 0, maxPixelSize: 320)` | `CGImage` fitted to a 320-pixel longest edge |
| `try deck.export(.pdf)` | One PDF with a page per slide at the original point size |
| `try deck.export(.pdf, slideAt: 2)` | A one-page PDF of the third slide |
| `try deck.export(.png(), slideAt: 0)` | PNG data at the default scale of 2 |
| `try deck.export(.jpeg(scale: 1, quality: 0.9), slideAt: 0)` | JPEG data, quality in 0...1 |
| `try deck.export(.svg, slideAt: 0)` | Static SVG with a point-based viewBox and embedded raster images |
| `try deck.export(.html)` | Self-contained HTML with one inline SVG per slide and print page breaks |
| `try deck.export(.markdown())` | UTF-8 Markdown using the existing structured extractor |
| `try deck.export(.plainText(includeNotes: true))` | UTF-8 text including speaker notes |
| `try deck.export(.json)` | JSON decodable as `Presentation` with `JSONDecoder()` |
| `try deck.exportSlides(.png(), to: directory)` | Ordered file URLs, one per slide |

All formats accept a zero-based `slideAt:` argument. The default includes every slide in presentation order, including hidden slides. PNG, JPEG and SVG require a single slide when returning data. For multiple files, `exportSlides` accepts every format and creates the local directory if needed. It writes `slide-0001.png`, `slide-0002.png` and so on. An existing destination file stops the operation without replacing it. Earlier files remain on disk. For a single file, write the returned data with `Data.write(to:options:)`.

## Display in an app

Render off the main actor for large slides. Pass the result to [SlidePreview](../Examples/SlidePreview.swift) in SwiftUI, `UIImage(cgImage:)` in UIKit or `NSImage(cgImage:size:)` in AppKit. The example keeps layout and accessibility in the host app. Regenerate at a higher scale for zooming.

```swift
import SwiftPPTX
import SwiftUI

@MainActor
func preview(_ deck: Presentation, index: Int) async throws -> SlidePreview {
    let image = try await Task.detached(priority: .userInitiated) {
        try deck.renderSlide(at: index)
    }.value
    return SlidePreview(image: image, label: deck.slides[index].extractPlainText())
}
```

For a complete command-line conversion example, add [Convert.swift](../Examples/Convert.swift) to a macOS executable target linked against SwiftOffice and pass an input file and output directory.

## Behavior and limits

- The Apple drawing APIs require Core Graphics, Core Text and ImageIO. SVG, HTML, Markdown, text and JSON use Foundation. Existing package deployment targets are unchanged.
- Bitmap dimensions are rounded to whole pixels. A render must be at least one pixel on both axes, at most 16,384 pixels per edge and at most 32 million pixels total. Thumbnails draw at the requested resolution. For large decks, use per-slide output to bound memory. HTML, JSON and multipage PDF outputs are assembled in memory.
- `OfficeExportError` distinguishes invalid slide indices, empty presentations, formats requiring one slide, invalid slide or image dimensions, invalid JPEG quality, excessive scene complexity, encoding failures and nonlocal output directories. XML, JSON and filesystem errors can also propagate.
- A rendered slide supports up to 256 columns per table and 32,768 grid positions across tables and charts, counting empty cells and missing series values. Excessive grids and groups deeper than 64 levels throw `sceneTooComplex` before drawing.
- Markdown and plain text omit notes unless requested. Markdown preserves links and is intended for trusted readers. JSON includes model data such as notes, document properties, links and embedded image bytes. A single-slide JSON export keeps the theme, size and matching section membership. JSON omits the backing package and cannot replace the original PPTX for lossless editing.
- The static render uses model elements, common placeholder defaults, master and layout artwork, and theme colors. Rendering a slide does not modify its source. Missing fonts fall back to local fonts. Browser font metrics, line wrapping, chart layout, table styles and effects can differ from PowerPoint. Unknown shapes may use rectangles. Preserved XML such as SmartArt, animations, video and active content is not played or interpreted. Unreadable media can be omitted. Links and external images are never fetched by the renderer.
- Quick Look provides system file previews and representative thumbnails. Its public interfaces do not expose a portable PowerPoint slide drawing context. SwiftPPTX shares a static scene between SVG and Quartz, uses Core Text for Apple text layout and ImageIO for image codecs. PDF pages draw directly into a PDF context.

See [QLPreviewController](https://developer.apple.com/documentation/quicklook/qlpreviewcontroller), [QLThumbnailGenerator](https://developer.apple.com/documentation/quicklookthumbnailing/qlthumbnailgenerator), [CGContext](https://developer.apple.com/documentation/coregraphics/cgcontext) and [Core Text](https://developer.apple.com/documentation/coretext).
