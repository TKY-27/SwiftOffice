# ``SwiftOfficeRender``

Shared vector scene graph, DrawingML geometry and ChartML engine, cross-platform SVG and PDF 1.4 vector renderer, pure-Swift `SoftwareCanvas` PNG/JPEG scanline rasterizer, OpenType/TrueType font engine, and WMF/EMF metafile decoder.

@Metadata {
    @DisplayName("SwiftOfficeRender")
}

## Overview

`SwiftOfficeRender` converts paginated Word documents, worksheets, and slides into ``OfficePages`` for deterministic vector and raster export across **macOS, iOS, Linux, Windows, and WASI**:

- **Cross-Platform Rasterization (``SoftwareCanvas``)**: Pure-Swift anti-aliased scanline rasterizer with scissor-bounded coverage clip masks, linear/radial gradient shading, bilinear image sampling, Kinsoku-aware Latin + East Asian horizontal/vertical typography, and pure-Swift PNG (`PNGCodec`) and baseline JFIF JPEG (``JPEGCodec``) encoding/decoding on every platform (alongside native CoreGraphics/CoreText/ImageIO `CGImage` helpers on Apple platforms).
- **Pure-Swift Font Discovery, Shaping & PDF Embedding (``OfficeFontRegistry``)**: Zero-copy `mmap`-friendly TrueType (`'glyf'` + `'loca'`), OpenType CFF (`'OTTO'` / `'CFF '`), and TrueType/OpenType Collection (`'ttcf'`, `.ttc` / `.otc`) parsing (`SFNTFontFace` and Type 2 CharString interpreter `CFFTable`), Unicode NFC + Variation Selector (`cmap` Format 14) shaping, and ISO 32000-1 `/Type0` (`/CIDFontType2` TrueType with verified OpenType checksums and `/CIDFontType0C` CID-keyed OpenType CFF with `ToUnicode` CMap) PDF 1.4 font embedding (`PDFFontEmbedder`).
- **Legacy Vector Metafile Decoding (``MetafileDecoder``)**: Pure-Swift Windows Metafile (WMF) and Enhanced Metafile (EMF) vector, DIB bitmap, and rotated/Shift-JIS (`CP932`) text interpreter rendering directly into PDF, SVG, and ``SoftwareCanvas`` outputs.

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
- ``PresetGeometry``
- ``CustomGeometry``
- ``CustomPath``
- ``PathCommand``
- ``ImageFormat``
- ``ImageMetadata``
- ``ImagePlacement``
