# ``SwiftDOCX``

Read, author, patch, paginate, and validate WordprocessingML (`.docx`) documents and ECMA-376 §22.1 Office Math (OMML).

@Metadata {
    @DisplayName("SwiftDOCX")
}

## Overview

`SwiftDOCX` models multi-section Word documents with per-section page setups, headers and footers, merged tables, dynamic fields (`PAGE`, `NUMPAGES`, `DATE`, `TOC`), footnotes, endnotes, comments, tracked revisions, structured document tags (`w:sdt`), East Asian Ruby (`w:ruby`), all 19 ECMA-376 §22.1 OMML constructs (`toLaTeX()` / `toMathML()` and LaTeX parsing via ``OMMLLaTeXParser``), and DrawingML shapes and charts. Unedited archives round-trip byte-for-byte, and plain-text substitutions patch `<w:t>` runs in place across split runs.

```swift
import SwiftDOCX

var doc = WordDocument()
doc.sections[0].blocks.append(.paragraph(WordParagraph("Quarterly Engineering Summary ({{QUARTER}})")))
_ = doc.replaceText(["{{QUARTER}}": "Q4 2026"])
let docxBytes = try doc.data()
let htmlString = doc.html()
```

## Topics

### Document, Templates, and Sections

- ``WordDocument``
- ``WordTemplate``
- ``WordSection``
- ``WordSectionBreakType``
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
- ``OMMLLaTeXParser``
- ``OMMLFormatter``
- ``OMMLSerializer``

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
- ``WordComment``
- ``WordInlineRevision``
- ``WordRevisionType``
- ``WordRevisionSummary``
- ``WordSDTKind``
- ``WordContentControlInfo``
- ``WordContentControlSummary``
- ``WordTextOptions``
