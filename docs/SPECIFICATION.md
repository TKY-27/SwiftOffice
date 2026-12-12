# SwiftPPTX technical specification

SwiftPPTX reads and writes Office Open XML Transitional presentations (`.pptx`). It targets the PresentationML, DrawingML, and packaging conventions in ECMA-376. Rendering depends on the viewer and installed fonts.

## Package structure

| Source | Responsibility |
|---|---|
| [Core](../Sources/SwiftOfficeRender/Core) and [Model](../Sources/SwiftPPTX/Model) | Presentation, slide and element values, units, themes, styles, and media |
| [Layout](../Sources/SwiftPPTX/Layout) | Result builders, container layout, and PowerPoint layout |
| [Serialization](../Sources/SwiftPPTX/Serialization) | PresentationML, charts, embedded workbooks, template replacement, and validation |
| [Rendering](../Sources/SwiftOfficeRender) | [Static slide rendering and conversion](Rendering.md), SVG, Core Graphics, Core Text and ImageIO |
| [XML](../Sources/SwiftOfficeCore/XML) | UTF-8 XML parsing and serialization |
| [Archive](../Sources/SwiftOfficeCore/Archive) | OPC parts, content types, relationships, and ZIP compression using system zlib |

## Coordinates and layout

`Length` stores a signed 64-bit count of English Metric Units (EMU). One inch is 914,400 EMU, one point is 12,700 EMU, and one centimeter is 360,000 EMU.

The result builders resolve layout containers into slide elements with explicit positions and sizes. A slide without an explicit size starts with 16:9 bounds. The presentation initializer, `addSlide`, and `insertSlide` resolve its layout for the destination size and theme. Editing the slide's elements directly discards the deferred layout. Changing the presentation size after construction does not reflow existing slides.

`DefaultTextMeasurer` selects Core Text where available. `HeuristicTextMeasurer` estimates glyph widths, applies Japanese line-breaking rules, and accounts for vertical text. Both provide estimates for layout and overflow diagnostics.

## Editing existing files

`Presentation(data:)` and `Presentation(contentsOf:)` retain package parts and relationships for reuse during export. Examples include custom masters, layouts, embedded media, and SmartArt data. The reader also retains unrecognized shapes and selected slide-level XML such as `p:timing`.

Saving rebuilds modeled content and can change identifiers, formatting, and extension data. A `Codable` snapshot omits the original package store and slide-level XML. Keep the source presentation for edits that depend on those parts.

`replaceText(_:)` matches across runs within a paragraph. When several keys match at the same position, the longest key wins. The replacement inherits the style of the first matched run.

## Serialization

- **Slides.** The presentation lists slide masters, the optional notes master, and slides in that order. Slide IDs start at 256. Generated master and layout IDs start at 2,147,483,648 and 2,147,483,649 respectively. Slide dimensions use explicit `cx` and `cy` values without the legacy `type` attribute.
- **Notes.** New decks with speaker notes include a notes master and a separate notes theme. The writer omits printer settings.
- **Fonts.** Theme font collections emit `a:latin`, `a:ea`, and `a:cs` in order. Individual text runs omit unset font elements.
- **Charts.** The writer stores category and value caches in the chart XML and embeds a SpreadsheetML workbook under `ppt/embeddings/`.
- **Tables.** Merge origins use `gridSpan` and `rowSpan`. Continuation cells use `hMerge` and `vMerge` to maintain the table grid.
- **Archives.** The writer sorts part names and uses fixed ZIP timestamps by default. Missing creation and modification dates default to `1980-01-01T00:00:00Z` when deterministic timestamps are enabled.

See [SECURITY.md](../SECURITY.md) for resource limits and validation settings.
