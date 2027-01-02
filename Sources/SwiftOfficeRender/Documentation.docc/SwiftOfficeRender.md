# ``SwiftOfficeRender``

Shapes, text, charts and colors for all Office formats, and pages that you can export as PDF, SVG, HTML, PNG or JPEG.

@Metadata {
    @DisplayName("SwiftOfficeRender")
}

## Overview

Word documents, workbooks and presentations turn into ``OfficePages`` when you call `pages()`. You can also build a page yourself.

Positions start at the top-left corner of the page. Every distance is a ``Length``, which you create from points, inches, centimeters or millimeters. Angles are in degrees, clockwise. An ``OfficeColor`` is either a fixed color or one that the theme decides.

```swift
import SwiftOfficeRender

let label = TextBox("Delivery note", style: .heading, frame: .cm(x: 2, y: 2, width: 12, height: 1.5))
let box = AutoShape(.roundedRectangle, frame: .cm(x: 2, y: 4, width: 8, height: 3), fill: .hex("#156082"))
let page = OfficePage(size: .a4Portrait, elements: [.textBox(label), .shape(box)])

let pdf = try page.export(.pdf)
let picture = try page.export(.png(scale: 2))
print(pdf.count, picture.count)
```

## Topics

### Pages and Export

- ``OfficePages``
- ``OfficePage``
- ``OfficeExportFormat``
- ``OfficeError``
- ``OfficeFontRegistry``

### Distances and Positions

- ``Length``
- ``OfficePoint``
- ``OfficeSize``
- ``OfficeFrame``
- ``OfficeInsets``

### Objects on a Page

- ``PageElement``
- ``TextBox``
- ``AutoShape``
- ``Picture``
- ``Connector``
- ``ShapeGroup``
- ``SlideTableElement``
- ``ChartElement``
- ``PreservedElement``
- ``SmartArtDiagram``
- ``SmartArtNode``
- ``PlaceholderDescriptor``

### Text

- ``TextBody``
- ``TextParagraph``
- ``TextRun``
- ``TextStyle``
- ``ParagraphStyle``
- ``BulletStyle``
- ``OfficeTextAlignment``
- ``VerticalTextAnchor``
- ``TextDirection``
- ``TextAutofit``
- ``TextFieldKind``
- ``OfficeHyperlink``
- ``SlideID``

### Colors, Lines and Themes

- ``OfficeColor``
- ``SchemeColor``
- ``ColorTransform``
- ``OfficeFillStyle``
- ``GradientStop``
- ``GradientPath``
- ``OfficeStrokeStyle``
- ``LineDash``
- ``ArrowHead``
- ``OfficeShadowStyle``
- ``Theme``
- ``ThemePalette``
- ``ThemeFonts``
- ``FontSet``
- ``SlideLayoutKind``

### Tables and Charts

- ``SlideTable``
- ``SlideTableRow``
- ``SlideTableCell``
- ``SlideTableCellBorders``
- ``OfficeChart``
- ``ChartSeries``
- ``ChartKind``
- ``ChartLegendPosition``
- ``ChartAxisCrosses``
- ``ChartAxisScale``

### Pictures and Media

- ``ImageAsset``
- ``ImageFormat``
- ``ImageMetadata``
- ``ImagePlacement``
- ``ImageCrop``
- ``PictureMedia``
- ``MediaKind``

### Custom Shapes

- ``PresetGeometry``
- ``CustomGeometry``
- ``CustomPath``
- ``PathCommand``
- ``PathFillMode``
- ``GeometryPoint``
- ``GeometryCoordinate``
- ``GeometryGuide``
- ``CustomTextRect``
