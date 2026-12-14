# Rendering and Exporting Pages and Slides

`SwiftOfficeRender` provides a unified vector scene graph (`OfficePages` / `OfficePage`) shared across `SwiftDOCX`, `SwiftXLSX`, `SwiftPPTX`, and `SwiftOffice`. Rendering runs entirely in-process with zero network access and no installed Office suite.

## Export Formats

| Call | Output | Platforms |
| --- | --- | --- |
| `try document.pages()` | Paginated `OfficePages` collection for Word, Excel, or PowerPoint | Apple, Linux, Windows & WASI |
| `try document.export(.pdf)` | Multi-page vector PDF 1.4 (`PDFDrawing` with compact `/MediaBox [0 0 W H]` or CoreGraphics/CoreText on Apple platforms) | Apple, Linux, Windows & WASI |
| `try pages.page(at: 0).export(.svg)` | Standalone vector SVG with embedded media | Apple, Linux, Windows & WASI |
| `try pages.exportPages(.svg, to: directory)` | Numbered per-page files (`page-0001.svg`, ...) across all pages | Apple, Linux, Windows & WASI |
| `try document.export(.html)` | Semantic HTML5 (`SwiftDOCX` / `SwiftXLSX`) or inline-SVG deck HTML (`SwiftPPTX`) with Content-Security-Policy | Apple, Linux, Windows & WASI |
| `try document.export(.markdown())` | GitHub-flavored Markdown | Apple, Linux, Windows & WASI |
| `try document.export(.plainText())` | UTF-8 plain text | Apple, Linux, Windows & WASI |
| `try document.export(.json)` | `Codable` JSON representation (excluding raw source archive bytes) | Apple, Linux, Windows & WASI |
| `try pages.page(at: 0).softwarePNGData(scale: 2)` | Headless pure-Swift anti-aliased PNG (`SoftwareCanvas` + `PNGCodec`) | Apple, Linux, Windows & WASI |
| `try pages.page(at: 0).softwareJPEGData(scale: 1, quality: 0.9)` | Headless pure-Swift anti-aliased JPEG (`SoftwareCanvas` + `JPEGCodec`) | Apple, Linux, Windows & WASI |
| `try pages.page(at: 0).export(.png(scale: 2))` | PNG raster data (CoreGraphics/ImageIO on Apple; `SoftwareCanvas` elsewhere) | Apple, Linux, Windows & WASI |
| `try pages.page(at: 0).export(.jpeg(scale: 1, quality: 0.9))` | JPEG raster data (CoreGraphics/ImageIO on Apple; `SoftwareCanvas` elsewhere) | Apple, Linux, Windows & WASI |
| `try document.thumbnail(at: 0, maxPixelSize: 320)` | Fitted sRGB `CGImage` thumbnail | Apple platforms |

## Font Engine, DrawingML, ChartML & Metafiles

- **OpenType CFF `'OTTO'` & TrueType `'glyf'` Font Engine**: `SFNTFontFace`, `CFFCharStringInterpreter`, and `OfficeFontRegistry` parse TrueType outlines, OpenType Compact Font Format (`'OTTO'` / `'CFF '` Type 2 CharStrings with local/global subroutines and cubic Bézier curves), and font collections (`'ttcf'`, `.ttc` / `.otc`) in pure Swift for glyph metrics, subset/embedded PDF 1.4 fonts, and `SoftwareCanvas` scanline rasterization.
- **Vector Geometry**: Evaluates ECMA-376 `a:custGeom` custom shape guide DAGs (19 formula operations, adjustment handles, and elliptical `arcTo` cubic Bézier conversion) and 85+ parametric `DrawingMLPresetShape` definitions with 3D facet shading.
- **Metafiles**: `MetafileDecoder` decodes `[MS-EMF]` and `[MS-WMF]` vector metafiles embedded in Word, Excel, and PowerPoint packages into vector paths and text runs across SVG, PDF 1.4, and `SoftwareCanvas`.
- **Charts & Office Math**: Renders all 19 ChartML chart kinds and all 19 ECMA-376 §22.1 OMML mathematical constructs (`WordMath`).
- **CJK Typography**: Enforces Japanese Kinsoku Shori line-breaking rules (prohibiting leading closing punctuation and trailing opening punctuation), East Asian `w:ruby` phonetic guide layout, and vertical/RTL text flow.

## Resource Bounds

- Bitmap rendering enforces `1x1` to `16,384x16,384` pixels per edge and at most `32,000,000` total pixels per image.
- Tables and charts enforce grid bounds (`256` columns per table, `32,768` grid slots, `64` group nesting depth) and throw `OfficeExportError.sceneTooComplex` before allocation if exceeded.
- External URLs and remote images are never fetched during rendering.
