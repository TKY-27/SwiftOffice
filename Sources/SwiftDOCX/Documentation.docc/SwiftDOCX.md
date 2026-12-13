# ``SwiftDOCX``

Read, author, patch, paginate, and validate WordprocessingML (`.docx`) documents.

@Metadata {
    @DisplayName("SwiftDOCX")
}

## Overview

`SwiftDOCX` models multi-section Word documents with per-section page setups, headers and footers, merged tables, dynamic fields (`PAGE`, `NUMPAGES`, `DATE`, `TOC`), footnotes, endnotes, comments, tracked revisions, structured document tags (`w:sdt`), East Asian Ruby (`w:ruby`), and DrawingML shapes and charts. Unedited archives round-trip byte-for-byte, and plain-text substitutions patch `<w:t>` runs in place.

## Topics

### Document and Sections

- ``WordDocument``
- ``WordSection``
- ``WordSectionBreakType``
- ``WordPageSetup``
- ``WordMargins``

### Blocks, Paragraphs, and Tables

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
