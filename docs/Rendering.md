# Rendering

SwiftOffice lays out Word documents, worksheets and slides into pages and draws them itself. It needs no installed Office and opens no network connection. This page says what you can export, how fonts are chosen, and where pages differ from Office.

## Export

```swift
let pdf = try document.export(.pdf)
let pages = try document.pages()
let first = try pages.page(at: 0).export(.png(scale: 2))
let files = try pages.exportPages(.svg, to: folder)
```

| Format | Result |
|---|---|
| `.pdf` | All pages, with text that can be selected and searched |
| `.svg` | One page. Text stays text, and pictures are inside the file. |
| `.png(scale:)`, `.jpeg(scale:quality:)` | One page as a picture. A scale of 1 gives 72 pixels to an inch. |
| `.html` | Word and Excel as HTML text and tables, presentations as one drawing for each slide. The tables of a workbook show conditional formats, but no other cell styles. |

`exportPages(_:to:)` writes one numbered file for each page. `pageCount()` counts pages, and for workbooks and presentations it does so without building them. `markdown()` and `plainText(options:)` give the text without pages. Apple platforms also have `thumbnail(at:maxPixelSize:)`.

All of this works on every platform. On Apple platforms Core Graphics draws the pictures. Elsewhere SwiftOffice draws them itself.

## Fonts

For each font name in a document, the first match is used:

1. A font that you registered with `OfficeFontRegistry.registerFontData(_:familyAlias:)`
2. One of the 14 standard PDF fonts, for Arial, Times New Roman and Courier New. They have the same widths.
3. An installed font
4. A standard font, stretched to the average width of the missing one. Lines then break in about the same places.

The same font measures the text and draws it, in every format. PDF files contain only the characters that they use, if the font permits that. Fonts whose license flags forbid embedding are replaced.

Fonts are treated as untrusted, like documents. TrueType, OpenType with CFF outlines, and font collections are supported.

## Right-to-left text & complex scripts

Text is ordered with the Unicode bidirectional algorithm (UAX #9), and letters are joined and placed by the rules in the font. The direction comes from the document.

| Script | State |
|---|---|
| Arabic, Persian, Urdu, Hebrew with points, Thai, Hindi | Compared with Core Text and LibreOffice |
| Gujarati | Same rules as Hindi, not compared |
| Lao, Syriac, Thaana, N'Ko, Sinhala, Khmer, Burmese, Tibetan, other Indic scripts | Letters are joined and marks are placed, but not reordered. Khmer, Burmese and Indic scripts need that. |

- Copying and searching text in a PDF gives it in reading order. Some tools, `pdftotext` among them, swap the two letters of the Arabic ligature lam-alef.
- In SVG, justified lines with right-to-left text have a ragged edge.
- Arabic lines are not stretched with kashidas, and digits do not change with the text around them.
- Japanese lines do not begin with a closing bracket or end with an opening one. Furigana and vertical text are drawn.

## Word documents

**Text around objects.** Text goes around pictures, shapes and charts as the document says: on both sides, on one side, along the outline, or above and below. This also works in table cells and for objects in headers and footers.

- Text does not enter holes in an object. Gaps narrower than 15 points stay empty.
- An object that does not fit below its paragraph moves up. If it would then push its paragraph to the next page, both go there.
- Tables that Word places freely on the page stand in the text instead. So do paragraph frames in table cells, notes and text boxes, and frames that hold a footnote or a page break.

**Drawings.** Shapes, groups and text boxes are drawn, also in the older VML form that Word 2007 and earlier wrote. This includes watermarks, horizontal rules and the preview pictures of embedded objects. [Compatibility](COMPATIBILITY.md#rendering) lists what is left out.

**Numbers.** Lists and notes support the Latin, Arabic, Hebrew, Thai, Hindi, Japanese, Chinese and Korean number formats. Numbers written as words, such as "First" and "Second", show digits.

- Notes are numbered by their place in the text and can start again in each section or on each page. HTML has no pages, so the numbers continue there.
- Page numbers follow the format of their section. A format inside the field, such as `PAGE \* roman`, is ignored.

**Equations** are drawn, not converted to pictures.

## Worksheets

Sheets look as Excel prints them. Paper size, orientation, margins, print areas, print titles, page breaks, scale and fit-to-page are followed. Grid lines and headings appear only if the file asks for them. Text runs into empty neighboring cells, and numbers that do not fit become `###`.

- Headers and footers support all codes. `&D` and `&T` print the time of the export. Set the environment variable `SOURCE_DATE_EPOCH` to print a fixed time, so that the same file always gives the same bytes.
- `&F` prints the name of the opened file. `&Z`, its folder, prints nothing, so that a page never shows a path of your computer.
- Pictures, charts and shapes that cross the edge of a page continue on the next one.
- Shapes lie above pictures and charts, whatever their order in the file. Form controls, slicers, 3-D effects and SmartArt are not drawn.
- Pattern fills have their average color.

### Conditional formats

Rules follow Excel. The one with the lowest number decides on each part of the look, "Stop If True" ends the list for a cell, and relative references count from the top-left corner of the area around all ranges of a rule. A blank cell compares as 0, and text is greater than any number.

- `TODAY()` and rules about dates use the time of the export, like `&D`.
- Icons are simple shapes in the colors of recent versions of Excel, not Microsoft's pictures.
- Empty cells are painted as far as the content or the print area reaches. A rule alone does not add pages. Where a range covers more than 100,000 cells, only cells that the file stores are painted.
- Functions that give the same for every cell, such as `MAX($A$1:$A$9)`, are calculated once. A rule is left out if the rules of the workbook would then cover more than 50 million cells, or their formulas go through more than 200 million. `SUM($A$1:$A1)` does that in about 20,000 rows. A sheet shows at most 200,000 painted cells that the file does not store. `validate()` reports `XLSX_CONDITIONAL_FORMATS_NOT_SHOWN` for a sheet where such a limit leaves something out.

## Slides

Slides show what their master and layout contain. Titles that are too long shrink into their place. Animations are not played: a slide shows all its objects.

SmartArt is drawn from the picture that PowerPoint saves with it. Windows metafiles (`.wmf`, `.emf`) are drawn from their classic records. EMF+ records are ignored.

## Charts

Single bars and slices keep their own fill, line and distance from the middle, also in the legend. Single points of other charts look like their series.

Axes run as the file says. As in Office, bar charts start at the bottom, unless their categories are in reverse order. The labels of an axis stand beside it, also when it crosses the middle of the chart. A legend at the side lists clustered bars and stacks in the order in which they stand. Axis titles stay at the left and at the bottom.

## Limits

These throw `OfficeError.limitExceeded`:

- A picture of more than 16,384 pixels on a side or 32 million pixels in total
- A table of more than 256 columns or 32,768 cells on a page
- Groups inside more than 64 others
- A workbook with more than 600,000 grid lines, headings, repeated titles and header texts
- A document of more than 5,000 pages
