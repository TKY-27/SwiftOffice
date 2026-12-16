# ``SwiftPPTX``

Build, inspect, template, validate, and render PresentationML (`.pptx`) slide decks.

@Metadata {
    @DisplayName("SwiftPPTX")
}

## Overview

`SwiftPPTX` combines a declarative ``PresentationBuilder`` and ``SlideBuilder`` layout DSL with round-trip editing of existing `.pptx` templates, preserving slide masters, custom layouts, embedded media, animations, comments, and SmartArt `dsp:drawing` diagrams while rendering slides directly to SVG, PDF 1.4, PNG, JPEG, and HTML5.

```swift
import SwiftPPTX

var deck = Presentation(slideSize: .widescreen16x9)
var slide = Slide(layout: .titleAndContent)
slide.elements.append(.textBox(TextBox("Q4 Architecture Review", frame: .inches(x: 0.8, y: 0.8, width: 10.0, height: 1.2))))
deck.slides.append(slide)
let pptxBytes = try deck.data(options: WriteOptions(validateBeforeWrite: true))
```

## Topics

### Presentation, Slides, and Notes

- ``Presentation``
- ``Slide``
- ``SpeakerNotes``
- ``SlideComment``
- ``WriteOptions``

### Declarative Layout DSL

- ``PresentationBuilder``
- ``SlideBuilder``
- ``SlideContent``
- ``LayoutContext``
- ``Row``
- ``Column``
- ``GridBox``
- ``OverlayStack``
- ``Inset``
- ``Sized``
- ``FlexibleSpace``
- ``Card``
- ``MetricCard``
