# ``SwiftPPTX``

Create, change and draw PowerPoint presentations.

@Metadata {
    @DisplayName("SwiftPPTX")
}

## Overview

A ``Presentation`` has ``Slide`` values, which count from 0. You can place the elements of a slide yourself, or describe its content with ``Column``, ``Row`` and other containers that calculate the positions.

An opened presentation keeps its slide masters, layouts and animations when you save it.

```swift
import SwiftPPTX

let deck = Presentation {
    Slide(layout: .titleOnly, title: "Results 2026", notes: "Start with the good news.") {
        Column {
            Row {
                Card(title: "Orders", value: "1,240", detail: "12% more")
                Card(title: "Returns", value: "31")
            }
            OfficeChart(.columnClustered, categories: ["Q1", "Q2"], series: [ChartSeries(name: "Orders", values: [580, 660])])
        }
    }
}

let file = try deck.data()
let picture = try deck.page(at: 0).export(.png())
print(file.count, picture.count)
```

## Topics

### Presentations and Slides

- ``Presentation``
- ``Slide``
- ``SpeakerNotes``
- ``SlideComment``
- ``SlideAnimation``
- ``AnimationEffect``
- ``PresentationWriteOptions``

### Declarative Layout Containers

- ``Column``
- ``Row``
- ``GridBox``
- ``OverlayStack``
- ``Inset``
- ``Sized``
- ``FlexibleSpace``
- ``Card``

### Custom Layout Protocols

- ``SlideContent``
- ``LayoutContext``
- ``SlideBuilder``
- ``PresentationBuilder``
