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

Web, mail and phone links work in PDF, SVG and HTML, also those of worksheet cells. Links to files are left out, and so are links to places inside a workbook. Links between slides work in PDF and HTML; an SVG file has only one slide.

All of this works on every platform. On Apple platforms Core Graphics draws the pictures. Elsewhere SwiftOffice draws them itself.

For page comparisons, `Scripts/visual-diff.py` uses Poppler’s `pdftoppm` for PDF input and LibreOffice to convert Office files first. Page counts and aspect ratios must match, including when one input is a single PNG. Only equal-aspect images are resized for pixel comparison.

## PDF/A and accessible PDF

```swift
let archive = try document.export(.pdf(PDFExportOptions(conformance: .pdfA2b)))
let accessible = try document.export(.pdf(PDFExportOptions(conformance: .pdfA2a, language: "en-US", title: "Annual report")))
let tagged = try document.export(.pdf(PDFExportOptions(isTagged: true)))
```

The command line has the same options: `swiftoffice export report.docx -o report.pdf --conformance pdfa-2a --language en-US`. C, Python and Node.js take the format names `pdfa-2b`, `pdfa-2u`, `pdfa-2a` and `pdf-tagged`.

- PDF/A files contain all their fonts. Text in Arial, Times New Roman or Courier New takes an installed font with the same widths, so lines and pages stay the same. When no font that may be embedded has a character, the export throws `OfficeError.unsupportedConversion` and names it: register a font first. On Apple systems this includes most emoji, because their color font cannot be embedded. CMYK pictures are converted to RGB, or the export throws `OfficeError.unsupportedPicture`.
- PDF/A has limits. Pages with a side under 3 or over 14,400 points, groups nested more than about 26 deep and addresses of links over 32,767 bytes throw `OfficeError.limitExceeded`. Longer titles and descriptions are cut.
- Tagged files tell a screen reader what is a heading, a list, a table with its header cells, a picture or a note. Headings also become bookmarks. Where a document skips levels, such as from heading 1 to heading 3, they move up, because PDF/UA allows no gaps. Headers, footers, repeated table rows, lines and backgrounds are skipped.
- A picture or chart is read with its alternative text. Without one, its name or the title of the chart is read. Give pictures an alternative text, or mark them as decorative.
- Language, title, author, subject and keywords come from the document unless you set them, also when you export one of its pages. `language` has to be a language tag (BCP 47). A workbook has no language, so set one.
- The file has a date only if you set `creationDate` or the environment variable `SOURCE_DATE_EPOCH`. The same document then always gives the same file.
- Formulas are read as the characters they consist of, and changes of language inside a document are not marked.

## Fonts

For each font name in a document, the first match is used:

1. A font that you registered with `OfficeFontRegistry.registerFontData(_:familyAlias:)`
2. One of the 14 standard PDF fonts, for Arial, Times New Roman and Courier New. They have the same widths.
3. An installed font
4. A standard font, stretched to the average width of the missing one. Lines then break in about the same places.

The same font measures the text and draws it, in every format. PDF files contain only the characters that they use, if the font permits that. Fonts whose license flags forbid embedding are replaced.

Wingdings, Wingdings 2, Wingdings 3 and Webdings have pictures in the places of letters: an `l` in Wingdings is a black circle. Extracted text contains the Unicode characters that were added for these signs in Unicode 7, such as `⮚` or `🗹`. A saved file keeps its letters and its font. PDF files and images draw a sign with

1. the font that the document names, if it is installed or registered
2. any other font that has the sign
3. an older sign of the same shape that more fonts have, such as `➢` for `⮚` and `☑` for `🗹`

SVG and HTML files use the older signs because the viewer draws them with its own fonts.

When no usable font supplies a character, the PDF exporter can embed a synthetic font with rectangular glyphs. Its `ToUnicode` mapping lets compatible readers extract and search the original text even when the page shows boxes. On a fontless system such as WASI, register a font covering the required Chinese, Japanese or Korean characters before layout. Check the rendered page as well as extracted text.

Fonts are treated as untrusted, like documents. TrueType, OpenType with CFF outlines, and font collections are supported.

## Right-to-left text & complex scripts

Text is ordered with the Unicode bidirectional algorithm (UAX #9), and letters are joined and placed by the rules in the font. The direction comes from the document.

| Script | State |
|---|---|
| Arabic, Persian, Urdu, Hebrew with points, Thai, Hindi | Compared with Core Text and LibreOffice |
| Gujarati, Bengali, Gurmukhi, Oriya, Tamil, Telugu, Kannada, Malayalam, Sinhala, Khmer, Burmese | Syllables are put in the order they are drawn. Compared with HarfBuzz in the fonts of macOS that have OpenType tables |
| Lao, Syriac, Thaana, N'Ko, Tibetan | Letters are joined and marks are placed, not compared |
| Latin, Greek, Cyrillic | Drawn letter by letter. PDF files with an embedded font also have its kerning, ligatures and the forms of the language |

- Where a font lacks a letter, only that letter or its syllable comes from another font.
- Lines are broken without kerning, as Office does unless a document asks for it. In a PDF, kerned words keep the width they have without it, so that lines stay the same.
- Fonts that only have Apple's own layout tables (`morx`), such as the Malayalam fonts of macOS, are drawn without ligatures.
- Copying and searching text in a PDF gives it in reading order. Some tools, `pdftotext` among them, swap the two letters of the Arabic ligature lam-alef.
- In SVG, justified lines with right-to-left text have a ragged edge.
- Arabic lines are not stretched with kashidas, and digits do not change with the text around them.
- Japanese lines do not begin with a closing bracket or end with an opening one. Furigana and vertical text are drawn.

On a Mac, Microsoft Office keeps many of its fonts, Calibri and Cambria among them, inside its own apps. SwiftOffice does not look there. If pages must look as in Word, install these fonts or call `registerFontData(_:)` for each font file.

## Word documents

**Lines and pages** follow rules that were measured in Word 16.112 for Mac: line heights, distances between paragraphs, table rows and borders, sections and columns, and what moves to the next page. [Compatibility](COMPATIBILITY.md#how-this-was-checked) has the results. These differences are known:

- Neighbouring punctuation marks of Chinese and Japanese text stand closer together if the file asks for it. Single marks and the spaces of justified lines do not shrink, so a line can hold a character or a word less than in Word.
- The lines of a page that is aligned to both edges are not spread out.

**Contents.** The entries of a table of contents are those that the file stores, as in Word before you update the field, with the page numbers that SwiftOffice finds. If you add a heading or change its text or style, the entries are made anew.

**HTML** has no pages, so each header and footer is there once: headers where their section starts, and footers where the last section ends that uses them. Those of first and even pages have the classes `first-page` and `even-pages`.

**Footnotes** stand at the bottom of the page in as many columns as its text. A long one goes on on the next pages, and text follows where it ends. As in Word, a page with a footnote ignores the vertical alignment of its section. Where columns differ in width, notes are as wide as the narrowest one. References in headers, footers and text boxes keep their number, but their notes are not shown.

**Text around objects.** Text goes around pictures, shapes and charts as the document says: on both sides, on one side, along the outline, or above and below. This also works in table cells and for objects in headers and footers.

- Text does not enter holes in an object. Gaps narrower than 15 points stay empty.
- An object that does not fit below its paragraph moves up. If it would then push its paragraph to the next page, both go there.
- Positioned tables and paragraph frames stand in the text instead if they are in table cells, notes or text boxes, or if they hold a footnote. So do frames with a page break and tables higher than the text area of a page.

**Drawings.** Shapes, groups and text boxes are drawn, also in the older VML form that Word 2007 and earlier wrote. This includes watermarks, horizontal rules and the preview pictures of embedded objects. [Compatibility](COMPATIBILITY.md#rendering) lists what is left out.

**Numbers.** Lists and notes support the Latin, Arabic, Hebrew, Thai, Hindi, Japanese, Chinese and Korean number formats. Numbers written as words, such as "First" and "Second", show digits.

- Notes are numbered by their place in the text and can start again in each section or on each page. HTML has no pages, so the numbers continue there.
- HTML and Markdown show the same numbers as pages. Markdown only has lists with `1.`, `1)` and bullets, so other numbers, such as `iv.` or `2.1`, stand in the text.
- Page numbers follow the format of their section. A format inside the field, such as `PAGE \* roman`, is ignored.

**Equations** are drawn, not converted to pictures.

## Worksheets

Sheets look as Excel prints them. Paper size, orientation, margins, print areas, print titles, page breaks, scale and fit-to-page are followed. Grid lines and headings appear only if the file asks for them. Text runs into empty neighboring cells, and numbers that do not fit become `###`.

- Headers and footers support all codes. `&D` and `&T` print the time of the export. Set the environment variable `SOURCE_DATE_EPOCH` to print a fixed time, so that the same file always gives the same bytes.
- `&F` prints the name of the opened file. `&Z`, its folder, prints nothing, so that a page never shows a path of your computer.
- Pictures, charts and shapes that cross the edge of a page continue on the next one.
- Shapes lie above pictures and charts, whatever their order in the file. Form controls, slicers, 3-D effects and SmartArt are not drawn.
- Pattern fills have their average color.
- Cells turned by other angles than 90° go over their neighbours. They are not cut at their row, and the best width of a column does not count them.

### Conditional formats

Rules follow Excel. The one with the lowest number decides on each part of the look, "Stop If True" ends the list for a cell, and relative references count from the top-left corner of the area around all ranges of a rule. A blank cell compares as 0, and text is greater than any number.

- `TODAY()` and rules about dates use the time of the export, like `&D`.
- Icons are simple shapes in the colors of recent versions of Excel, not Microsoft's pictures.
- Empty cells are painted as far as the content or the print area reaches. A rule alone does not add pages. Where a range covers more than 100,000 cells, only cells that the file stores are painted.
- Functions that give the same for every cell, such as `MAX($A$1:$A$9)`, are calculated once. A rule is left out if the rules of the workbook would then cover more than 50 million cells, or their formulas read about 500 million. `SUM($A$1:$A1)` does that in about 30,000 rows. A sheet shows at most 200,000 painted cells that the file does not store. `validate()` reports `XLSX_CONDITIONAL_FORMATS_NOT_SHOWN` for a sheet where such a limit leaves something out.

## Slides

Slides show what their master and layout contain. Titles that are too long shrink into their place. Animations are not played: a slide shows all its objects.

A single line is 1.2 times as high as its largest letters, and distances between paragraphs in percent count from that height. The space before the first and after the last paragraph of a text is left out, unless the file asks for it. These rules, and the places of bullets, were measured in PowerPoint for Mac 16. No specification has them.

SmartArt is drawn from the picture that PowerPoint saves with it, or else as a list of its texts. Windows metafiles (`.wmf`, `.emf`) are drawn from their classic records. EMF+ records are ignored.

Shapes take their fills and lines from the theme if they have none of their own. Objects that are switched off in the selection pane are not drawn. Grayscale pictures lose their colors. Other changes of picture colors, such as two shades or more contrast, are not drawn.

## Charts

Single bars and slices keep their own fill, line and distance from the middle, also in the legend. Series and slices without a color take the accents of the theme, or the shades that the style of the chart (`c:style`) asks for. Single points of other charts look like their series.

Tick marks, trendlines and error bars are drawn as the file describes them. A trendline can show its equation and R², and stands in the legend. Limits that a file leaves open make room for forecasts and error bars, as in Excel. The label of a trendline stands at the end of its line, not at the place that a file can give it. Error bars of a number of standard deviations stand around the mean of the series.

Stock charts show their high-low lines and the bars between the first and the last series. Surface charts, also those in 3-D, are drawn from above: categories from left to right, series from bottom to top, and a color for each step of the value axis. Drop lines are not drawn.

Axes run as the file says. As in Office, bar charts start at the bottom, unless their categories are in reverse order. The labels of an axis stand beside it, also when it crosses the middle of the chart. A legend at the side lists clustered bars and stacks in the order in which they stand. Axis titles stay at the left and at the bottom.

Limits, units, logarithmic scales and number formats of value axes are those of the file, also for a second axis and for both axes of a scatter chart. Data beyond the limits is cut off.

Where a file leaves the choice to the program, charts follow PowerPoint. Its rules are in no specification, so they were measured in PowerPoint for Mac 16:

- A value axis ends 5% beyond the data, and then at the next whole step. It starts at 0 unless all data lies in the upper sixth. Steps are 1, 2 or 5 with zeros. There are at most ten, and fewer if the labels need the room.
- Bars are 1.5 bars apart. The parts of a stack stand on each other only if the file says so with `c:overlap`.
- A line without `c:symbol` gets the marker of its number, and one without `c:smooth` is a curve. Negative bars without `c:invertIfNegative` are white.
- In files that Office 2007 wrote, by the name and version in `docProps/app.xml`, lines without `c:smooth` are straight and negative bars keep their color.
- Text has 10 points. Names below the chart wrap, then turn by 45° or 90°, and then every second one is left out.

With a chart too small for its text, PowerPoint cuts the text off. Here it shrinks.

Categories with dates stand at their dates, by day, month or year. Office does the same if the file names a date axis, or if the data has the format of a date and the axis is automatic.

Labels of points show what the file asks for: value, percentage, names, text of its own, with number format, separator and position. Places that someone dragged by hand, the fills of labels and the lines to them are ignored. Labels that cover each other shrink, and then disappear.

Points without a value leave a gap, count as zero, or are bridged by the line, as the file says. As in Office, stacks have no gaps, and without a word in the file the point counts as zero.

## Limits

These throw `OfficeError.limitExceeded`:

- A picture of more than 16,384 pixels on a side or 32 million pixels in total
- A table of more than 256 columns or 32,768 cells on a page
- Groups inside more than 64 others
- A workbook with more than 600,000 grid lines, headings, repeated titles and header texts
- A document of more than 5,000 pages
