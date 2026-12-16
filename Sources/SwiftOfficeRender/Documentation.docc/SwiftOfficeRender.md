# ``SwiftOfficeRender``

Shared vector scene graph, DrawingML geometry and ChartML engine, cross-platform SVG and PDF 1.4 vector renderer, pure-Swift `SoftwareCanvas` PNG/JPEG scanline rasterizer, OpenType/TrueType font engine, and WMF/EMF metafile decoder.

@Metadata {
    @DisplayName("SwiftOfficeRender")
}

## Overview

`SwiftOfficeRender` converts paginated Word documents, worksheets, and slides into ``OfficePages`` for deterministic vector and raster export across **macOS, iOS, Linux, Windows, and WebAssembly (`wasm32-unknown-wasi`)**:

- **Cross-Platform Rasterization (``SoftwareCanvas``)**: Pure-Swift anti-aliased scanline rasterizer with scissor-bounded coverage clip masks, linear/radial gradient shading, bilinear image sampling, Kinsoku-aware Latin and East Asian horizontal/vertical typography, and pure-Swift PNG and baseline JFIF JPEG (``JPEGCodec``) encoding/decoding on every platform.
- **Pure-Swift Font Discovery, Shaping & PDF Embedding (``OfficeFontRegistry``)**: TrueType (`'glyf'` + `'loca'`), OpenType CFF (`'OTTO'` / `'CFF '`), and TrueType/OpenType Collection (`'ttcf'`, `.ttc` / `.otc`) parsing, Unicode NFC + Variation Selector (`cmap` Format 14) shaping, and ISO 32000-1 `/Type0` PDF 1.4 font embedding.
- **Legacy Vector Metafile Decoding (``MetafileDecoder``)**: Pure-Swift Windows Metafile (`[MS-WMF]`) and Enhanced Metafile (`[MS-EMF]`) vector, DIB bitmap, and Shift-JIS (`CP932`) text interpreter rendering directly into PDF, SVG, and ``SoftwareCanvas`` outputs.

```swift
import SwiftOfficeRender

var canvas = try SoftwareCanvas(width: 640, height: 360, background: CanvasRGBA(r: 255, g: 255, b: 255, a: 255))
canvas.fillRect(CanvasRect(x: 32, y: 32, width: 240, height: 120), color: CanvasRGBA(r: 28, g: 92, b: 196, a: 255))
let jpegBytes = try canvas.exportJPEG(quality: 0.9)
```

## Topics

### Pages and Export

- ``OfficeDocumentModel``
- ``PaginatedDocument``
- ``OfficePages``
- ``OfficePage``
- ``OfficeExportFormat``
- ``OfficeExportError``

### Cross-Platform Software Rasterizer, Fonts, and Metafiles

- ``SoftwareCanvas``
- ``CanvasRGBA``
- ``CanvasPoint``
- ``CanvasRect``
- ``CanvasAffineTransform``
- ``CanvasPath``
- ``CanvasStrokeStyle``
- ``CanvasGradientStop``
- ``OfficeFontRegistry``
- ``JPEGCodec``
- ``MetafileDecoder``
- ``MetafileCommand``

### Units, Geometry, and Media

- ``Length``
- ``SlideSize``
- ``SlideFrame``
- ``PresetGeometry``
- ``CustomGeometry``
- ``CustomPath``
- ``PathCommand``
- ``ImageFormat``
- ``ImageMetadata``
- ``ImagePlacement``
