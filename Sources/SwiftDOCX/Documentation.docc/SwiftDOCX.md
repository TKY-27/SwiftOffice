# ``SwiftDOCX``

Read, change, lay out and write Word documents.

@Metadata {
    @DisplayName("SwiftDOCX")
}

## Overview

A ``WordDocument`` has ``WordSection`` values, and a section has ``WordBlock`` values: paragraphs and tables. The text of a paragraph consists of ``WordInline`` values such as a ``WordRun``. Page layout, headers and footers belong to the section, notes and comments to the document.

Lengths are points, 72 to an inch. Colors have six hexadecimal digits, with or without `#`. Sections and pages count from 0.

```swift
import SwiftDOCX

var document = WordDocument(title: "Report", pageSetup: .a4) {
    WordBlock.heading("Results")
    WordParagraph("Sales in {{QUARTER}}")
}
document.append(.table(WordTable([["Region", "Sales"], ["North", "120"]])))
document.sections[0].footer = [.paragraph("Internal")]
document.replaceText(["{{QUARTER}}": "Q4"])
print(document.plainText())
let file = try document.data()
print(file.count)
```

## Topics

### Document, Templates, and Sections

- ``WordDocument``
- ``WordSection``
- ``WordSectionBreakType``
- ``WordTextDirection``
- ``WordPageSetup``
- ``WordMargins``

### Blocks, Paragraphs, Tables, and Math

- ``WordBlock``
- ``WordParagraph``
- ``WordParagraphStyle``
- ``WordAlignment``
- ``WordListKind``
- ``WordListItem``
- ``WordTable``
- ``WordTableRow``
- ``WordTableCell``
- ``WordVerticalMerge``
- ``WordMath``
- ``OMMLNode``

### Inline Content and Styling

- ``WordInline``
- ``WordRun``
- ``WordRunFormat``
- ``WordUnderlineStyle``
- ``WordVerticalPosition``
- ``WordField``
- ``WordRuby``
- ``WordImage``
- ``WordImagePlacement``
- ``WordHorizontalAnchor``
- ``WordVerticalAnchor``
- ``WordWrapMode``
- ``WordShape``
- ``WordChart``
- ``WordBorder``
- ``WordBorders``
- ``WordBorderStyle``
- ``WordCellPadding``
- ``WordTabStop``
- ``WordTabStopAlignment``
- ``WordTabLeader``
- ``WordLineSpacingRule``
- ``WordVerticalAlignment``

### Review, Notes, and Text Extraction

- ``WordNote``
- ``WordReference``
- ``WordComment``
- ``WordInlineRevision``
- ``WordRevisionType``
- ``WordRevisionSummary``
- ``WordContentControlKind``
- ``WordContentControlInfo``
- ``WordContentControlSummary``
- ``PlainTextOptions``
