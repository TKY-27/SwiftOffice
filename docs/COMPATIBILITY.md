# Compatibility

This page lists what works, what is limited, and how it was checked. If something here is wrong, please [open an issue](https://github.com/TKY-27/SwiftOffice/issues).

## Platforms

| | Apple platforms | Linux | Windows | WebAssembly (WASI) |
|---|---|---|---|---|
| Read, edit and save | Yes | Yes | Yes | Yes, as `Data` |
| Calculate workbooks | Yes | Yes | Yes | Yes |
| Export to PDF, SVG and images | Yes | Yes | Yes | Yes, with registered fonts |
| Command-line tool | macOS | Yes | Yes | No |
| C, Python and Node.js libraries | macOS | Yes | Yes | No |

How each platform is checked. The checks for iOS, tvOS, watchOS and visionOS run after every merge, the others with every change:

| Platform | Check |
|---|---|
| macOS, Linux on Intel, Windows | All tests |
| Linux on ARM | The library and the command-line tool are built for each release. No tests run. |
| iOS | All tests in a simulator. The libraries are compiled for devices. |
| tvOS, watchOS, visionOS | The libraries are compiled for devices, for watchOS also with 32-bit pointers (`arm64_32`). No tests run. |
| WebAssembly | The tests run in Wasmtime, built with Swift 6.4.4 and its Swift SDK for WebAssembly. Tests that need threads or files are left out. |

Minimum versions are macOS 14, iOS 17, tvOS 17, watchOS 10 and visionOS 1.

`Int` has 32 bits on WebAssembly and on Apple Watch Series 4 to 8 and the first two SE models. Sizes in a file that do not fit give an error, as damaged files do. Two results differ from other platforms there: an argument of a function that must be a whole number gives `#NUM!` above 1,073,741,823, and a number above 2,146,483,646 with a date format shows `#####`.

A program for WebAssembly needs a stack of 1 MB. The default is much smaller, and an overflow overwrites other memory instead of stopping the program. With 1 MB, 64 nested functions are calculated, which is the limit of Excel. Much deeper formulas can give `#NUM!`. Link with:

```bash
swift build -c release --swift-sdk swift-6.4.4-RELEASE_wasm -Xlinker -z -Xlinker stack-size=1048576
```

WASI has no system fonts. Register the fonts you need with `OfficeFontRegistry.registerFontData`. Without them, PDF text falls back to the 14 standard PDF fonts, which have no Japanese, Chinese or Korean characters.

## What a save preserves

| | You change nothing | You change something |
|---|---|---|
| Word | The original document parts are kept | Replacing text keeps all other formatting. Structural edits rebuild `document.xml` from the model, and unknown run and paragraph properties are carried over. |
| Excel | The original parts are kept | A sheet rename updates the parts that refer to it. Other edits can rewrite sheets. Unchanged cells keep their original XML, and untouched pivot tables keep their original parts. |
| PowerPoint | Slides, notes, masters and layouts keep their original XML | Only the shapes and text you edit change. The rest of the slide keeps its original XML. |

Text that you copy from one Word document to another brings its styles, table settings and content controls along. The data that a control is linked to and its placeholder text belong to the other document and stay there.

When you duplicate or merge imported PowerPoint slides, unchanged classic replies and modern comments keep their threads. `search` and `replaceText` include the text of modern comments. Copies have their own comment parts. Editing the classic comment list can still rebuild that list without reply metadata.

`appendSlides(of:)` brings the layouts, masters, media, tags, custom XML and sections of the added slides. What belongs to the other presentation as a whole, such as its properties and its own custom XML, stays out. Slides, layouts and masters of another size are scaled to fit the page. Text keeps its size, so long text can need more room than before.

PowerPoint saves drop links from pictures and embedded objects to local files (`file:`) and network shares. The picture that the file stores for them stays. The link from a chart to its workbook is kept, wherever the workbook is, also in copies of the chart. Other links in a chart to such places, for example from its background to a picture, are dropped. The shapes that someone drew on top of a chart keep theirs. Word saves keep all links of a chart. `sanitize` with the `strict` or `maximum` profile removes links to workbooks too.

If a chart names a link or file that the document does not have, PowerPoint asks to repair the document. Saving a presentation or an edited Word document removes such references from charts, and links to deleted slides from layouts and masters. A Word document without edits is saved byte for byte.

Parts that SwiftOffice does not model, such as custom XML and macros in files you allow, are copied unchanged.

## Older and other formats

| Format | What is read | What is not |
|---|---|---|
| `.xls` and `.xlsb` | Values, formulas (`.xls` from Excel 97 on), names, links, number formats, cell styles and cell notes with authors | Charts, pictures, pivot tables and conditional formatting. A formula that cannot be recovered keeps its last value and is reported as `XLSX_LEGACY_FORMULA_LOST`. |
| `.doc` | Text, tables, headers, footers, notes, comments with authors and reference marks, text boxes, and font and paragraph formatting applied directly to text | Formatting that comes from styles, pictures and page layout |
| `.ppt` | Slide text, tables, headers, footers, notes and embedded JPEG, PNG, WMF and EMF pictures at their slide anchors | PICT images, picture fills, editable embedded objects, comments, drawn shapes and design |
| `.odt` | Text, paragraph styles and formatting, tables, lists, text boxes, displayed index entries, notes, comments, headers and footers | Revision history, interactive forms, editable embedded objects and separate layouts for multiple master pages |
| `.ods` | Values and formulas including cells covered by a merge, cell notes and common styles | Worksheet drawings, charts, data validation, conditional formatting, frozen panes, headers and footers |
| `.odp` | Slide and speaker text, tables, pictures, groups and common shapes | Comments, editable embedded objects, animation and slide design |

SwiftOffice does not write `.doc`, `.xls`, `.ppt` or `.xlsb`.

ODT and DOCX conversions keep named paragraph styles and their parents, including headings. They carry paragraph spacing, exact, minimum and proportional line heights, left, right, first-line and hanging indents, list indents, tab stops, keep options, contextual spacing, borders and background colours. Relative margins become lengths. Word has one switch for widows and orphans, so separate line counts become a two-line rule. Font metrics, additive line spacing, custom tab leaders and borders without a matching style can look different. Contextual spacing can differ when only one of two adjacent paragraphs requests it.

When reading ODT, SwiftOffice ignores cached soft page boundaries. Explicit page and column breaks come from paragraph or table styles. Changes of master page start a page. When writing ODT, breaks inside a paragraph split it into paragraphs within the same list item. All ODT master pages use the first Word section’s paper size and four page margins. Different fonts, later section layouts and columns can still change pagination.

LibreOffice can refuse a DOCX containing comment references in notes, headers or footers. ODT imports keep the comment texts and anchor them beside the note reference or at the start of the main text for headers and footers. `ODT_COMMENT_MOVED` reports this change. Word does not open a document with a text box in a note, a comment or another text box. The text of such boxes is put behind their paragraph, which `ODT_TEXT_BOX_UNPACKED` reports.

OpenDocument spreadsheet timestamps retain the time and fractional seconds in UTC. Times and durations without a date import as fractions of a day. The 1904 date system survives conversion.

Errors keep their type. LibreOffice writes them in the language of the user, such as `#WERT!`, and they are read in 16 languages. An error that is not known becomes `#VALUE!`. Number formats keep digits, currencies, words, colors and conditions in both directions. So do dates, times and fractions, with their language and the Japanese and Taiwanese eras. The short dates of Excel (formats 14 and 22) stay in the order of the region. Quarters, weeks and other calendars have no counterpart in Excel, and such a date becomes `yyyy-mm-dd`. A space between references in Excel is the `!` of OpenDocument, and a comma that joins them is `~`.

## Conversion warnings

Call `document.conversionIssues(to: .odt)` before converting. This runs the writer and discards the bytes. A warning identifies a kind of loss and its section, sheet, slide or package part when known. The command `swiftoffice convert` prints the same warnings to standard error. Warnings alone leave the exit status at zero. If writing fails, the query returns the error `CONVERSION_FAILED` with the reason, and `convertData` throws it.

When reading older Office and OpenDocument files, `IMPORT_CONTENT_DROPPED` identifies detected omissions such as unsupported pictures, charts and controls. Check `validate()` or `conversionIssues(to:)` on the document you opened. `IMPORT_SHEET_RENAMED` names a sheet whose name Excel does not allow, for example because it is longer than 31 characters. It gets a shorter one, and formulas, names and links follow. In Word files, it says that another file stands inside the text (`w:altChunk`). SwiftOffice does not read such files, so pages, exports and searches leave them out, but saving keeps them. These warnings belong to that import and are excluded from saved packages, JSON and equality comparisons. They do not cover every difference in layout or formatting.

The table above describes **reading**. When writing OpenDocument, the following limits apply.

- Word headers and footers go in the master pages in `styles.xml`. Page numbers, page counts, dates and some document properties become fields. Other fields keep their displayed text (`ODF_FIELD_AS_TEXT`), including locked page numbers and dates. Dated insertions and deletions in the body become tracked changes. Undated changes and changes in headers and footers keep the final text (`ODF_REVISION_FLATTENED`). Content controls and equations keep their text. Ruby keeps both the base and the pronunciation.
- Charts in Word, Excel and PowerPoint become PNG pictures (`ODF_CHART_AS_PICTURE`). The picture has no editable series, formulas or embedded workbook. Chart dimensions and worksheet placement are approximate.
- `ODF_CONTENT_DROPPED` covers omissions such as Excel validation rules, conditional formatting, frozen panes, print settings, worksheet headers and footers, interactive pivot tables, table definitions and sparklines. On slides it covers comments, transitions, animations, gradients, dashed lines, arrows and media playback. Slide objects keep their place, rotation and solid colors. Unsupported objects can have a visible fallback.
- CSV and TSV keep the first worksheet only and write formula results. Warnings include `CSV_FIRST_SHEET_ONLY`, `CSV_FORMULAS_AS_VALUES` and `CSV_CONTENT_DROPPED`.
- Converting a macro-enabled file to a format that cannot store macros produces `MACROS_DROPPED`. Saving without an output password produces an unencrypted file. The command warns when it opened the input with a password. The in-memory model does not remember the input password.

Warnings describe the content available to the writer. They cannot detect everything omitted when reading the original file or differences in page layout. Keep the original for later editing.

## Excel references and charts

- When reading a numeric cell, SwiftOffice uses the number format section selected by its value, including conditions and sign. A year, month, day, weekday or era makes it a calendar date. Hours, minutes, seconds and elapsed units such as `[h]` alone keep the original number of days. For example, `[<2]hh:mm;yyyy-mm-dd` treats 1.125 as a time and 45000 as a date. Copying between the 1900 and 1904 systems shifts calendar dates by 1,462 days from March 1900 onward. Changing the format after reading leaves the stored value type alone.
- `refreshPivotTables()` preserves an imported layout and cache when the pivot definition, source and result values are unchanged. A changed pivot uses the layout supported by `PivotTable`. Hidden row and column items stay hidden by value, new items appear unless filtered out, and a smaller result clears cells outside its new bounds within the previous grid. Saving after deleting the host sheet removes its pivot parts and any caches no other pivot uses.

- Assigning a new name to `workbook.sheets[index].name` updates references before calculation and saving. This includes 3D ranges, local and hidden names, print ranges, chart series, pivot sources, data validation, conditional formats, sparklines and internal links. External workbook references and text in quotes, including `INDIRECT("Data!A1")`, stay as written.
- Deleting a sheet drops its local names. References elsewhere keep the old name so that adding a sheet with that name restores them. `validate()` reports `XLSX_MISSING_SHEET_REFERENCE` while a sheet is missing. Check these warnings before saving.
- Renaming a table or editing a column name or header cell updates structured references such as `Sales[Amount]` and `[@Amount]`. Header cells become unique text. Tables without headers keep their first data row. External pivot sources stay in the package and are excluded from local refresh.
- When a table or column is removed, `validate()` warns about structured references that still name it (`XLSX_MISSING_TABLE_REFERENCE` or `XLSX_MISSING_TABLE_COLUMN`). An unqualified reference such as `[@Amount]` outside a single identifiable table stays unchanged and produces `XLSX_AMBIGUOUS_TABLE_REFERENCE`.
- Charts created from a cell range follow the cells. Saving refreshes the caches of direct A1 references when their cells change. A newly added range chart needs its source sheet when saving or drawing. Passing an `OfficeChart` instead stores literal values. When opening a linked chart, SwiftOffice reads the cells if available and falls back to the cache. Rendering reads the cells again. Assign `.chart(editedChart)` to `sheet.drawings[index].content` to edit the title, series colors, names or values. Changed data becomes literal and unchanged ranges stay linked. Changing the chart type, series structure or other chart settings can rebuild the chart with literal data.
- Pages show conditional formats of all kinds, also those that Excel 2010 and later store in an extension. Their formulas are calculated by the engine for cells and see the values that the cells show. [Rendering](Rendering.md#conditional-formats) lists the differences from Excel.
- `Worksheet.conditionalFormats` contains data bars, icon sets and rules about dates. You can move, reorder, copy and remove them. In a file that you edit, saving changes only what you changed in a rule: its other attributes, theme colors and unknown extensions stay, and all other rules keep their XML. In another workbook and in JSON, colors of the theme become fixed colors, and unknown extensions are lost.
- Rules that share one element of the file stay together in it, with its extension, as long as they cover the same cells. If you separate them, or change a rule in an element with alternative versions (`mc:AlternateContent`), the extension or the other versions are dropped, and `validate()` reports `XLSX_CONDITIONAL_FORMAT_EXTENSION_LOST`. A pivot table follows when its rules get another priority or are removed.
- Some parts of a conditional format come only from a file and have no property yet: the period of a rule about dates, "Stop If True", the number of standard deviations and whether the average itself counts, the thresholds, colors and icons of bars and icon sets, the thresholds of a color scale, a formula that hides bars or icons, looks that turn something off, patterns and gradients, and the mark of a rule that belongs to a pivot table. They stay when you change other properties. A new `type` drops those that belong to the old type.
- `OfficeChart` has the limits, steps and logarithmic scale of its axes, and the places of points without a value (`blankPoints`). Date axes, labels of single points and other details of an opened chart have no property. They stay in the file when you save, and pages show them, but a chart that you put into another document loses them.
- New range charts plot visible cells only. Empty cells leave gaps in lines. In a value range, a number with the text format `@` keeps its value, while a string such as `"42"` plots as zero.
- Charts in Word and PowerPoint store their values twice: in the chart and in its embedded workbook. If the two disagree, nobody can tell which is right, so saving a changed chart overwrites a cell only if it holds what the chart showed, and puts new values only into empty cells. Otherwise the chart gets the change, the workbook stays as it is, and `validate()` reports `PPTX_CHART_WORKBOOK_NOT_UPDATED` or `DOCX_CHART_WORKBOOK_NOT_UPDATED`. "Edit Data" then shows the data from before the change.
- LibreOffice Calc 26.8 can omit a named series when its values are stored as chart literals. This includes series whose values you change in SwiftOffice. Editing only a title or color keeps the original data references.
- In a copied sheet, formulas that name the sheet itself refer to the copy, in the same workbook and in another one. When the copy joins a workbook, an existing table keeps its name and a duplicate takes a free name such as `Sales_2`. The copy's structured references, local names, rules and charts follow its own table. The copy also has the print area and hidden names of the sheet.
- When copying between files, a formula such as `Other!A1` still refers to the tab named `Other` in the destination workbook. SwiftOffice does not create an external link to the source file. If that tab is missing, `validate()` reports `XLSX_MISSING_SHEET_REFERENCE`.
- SwiftOffice checks new and edited formulas in cells, defined names, validation rules, conditional formats and sparklines before saving. It rejects known errors such as extra arguments to `ABS`. Unchanged formulas from the original XLSX file can still be saved. When importing XLS, XLSB or ODS, SwiftOffice omits names and rules whose formulas Excel cannot read and reports `XLSX_LEGACY_FORMULA_LOST`.
- An array formula with a fixed range, or a what-if data table, fills several cells. As in Excel, you cannot change only some of them: saving throws an error, and `validate()` reports `XLSX_ARRAY_PART_CHANGED`. Change or remove the formula in the first cell instead. `recalculate()` keeps the values of data tables but does not calculate them anew.

## Excel calculation

- More than 450 functions are implemented. Unknown functions return `#NAME?`.
Excel 16.112 for Mac calculated the following formulas with Japanese regional settings. The first column of results shows agreement before we used each recording to change the engine. The last column shows regression results after tuning. All cells in a spill must agree, with a relative tolerance of 1e-9 or an absolute tolerance of 1e-12 for numbers.

| Recording | First comparison | Current engine |
|---|---:|---:|
| [Initial formulas](../Tests/SwiftOfficeTests/Fixtures/ExcelResults.json) | 1,605/1,670 (96.1%) | 1,643/1,670 (98.4%) |
| [Boundary cases](../Tests/SwiftOfficeTests/Fixtures/ExcelBoundaries.json) | 295/346 (85.3%) | 339/346 (98.0%) |
| [Coupon periods, distributions, dates and other boundaries](../Tests/SwiftOfficeTests/Fixtures/ExcelIntervals.json) | 338/398 (84.9%) | 386/398 (97.0%) |
| [Other boundaries and ordinary formulas](../Tests/SwiftOfficeTests/Fixtures/ExcelCommon.json) | 396/400 (99.0%) | 400/400 (100%) |
| [Grouping, lookups and sorting](../Tests/SwiftOfficeTests/Fixtures/ExcelGroups.json) | 133/358 (37.2%) | 209/358 (58.4%) |
| [Mathematics, statistics and unit conversions](../Tests/SwiftOfficeTests/Fixtures/ExcelMath.json) | 267/428 (62.4%) | 407/428 (95.1%) |

We wrote these sets. The fourth set was fixed before the third set informed further changes. On that unseen set the engine matched 196 of 200 boundary cases and all 200 ordinary formulas (100%). We wrote two examples with plain values for each of 100 common functions. These examples are not a sample of real workbooks.

The 149 remaining differences in the grouping set are Japanese labels for totals or generated headers. All 5,306 cells match after translating those labels. `GROUPBY` and `PIVOTBY` accept a vector of aggregations written directly with `HSTACK` or `VSTACK`. In this Excel version, automatic headers can hide field names even with several row levels. Use `field_headers=3` to show existing headers.

The initial comparison counts the rich error in `SEQUENCE(0)` as `#CALC!`. The first two sets previously reached 1,645 and 340 matches. Three of those matches came from rejecting the English format name `General` on a Japanese installation. SwiftOffice now accepts it. Each fixture records the reason and both results for every remaining difference.

- SwiftOffice uses month/day/year for ambiguous short dates and English format names and totals labels. The Japanese recording interprets some dates as year/month/day. In formats combining dates and elapsed hours, SwiftOffice shows the elapsed hours even when this version of Excel displays 12.
- With a perfect exponential fit, `LOGEST` treats the residual as zero and returns `#DIV/0!` for the F statistic. Excel's tiny rounding residuals produced finite F statistics. Decimal midpoints in `MROUND` can round differently.
- Six Bessel results and the roots found by `RATE` and `XIRR` are more accurate in SwiftOffice. For the recorded `XIRR`, the remaining net present value is about 1e-12 in SwiftOffice and 1e-5 in Excel. The last digit printed by `IMSEC` also differs.
- The 21 differences in the mathematics set are upper-tail quantiles from `CHISQ.INV.RT` and `CHIINV`. Excel lost precision or returned `#NUM!`. We checked the finite results by inverting the survival functions for one and ten degrees of freedom using bisection. For example, the probability above x for one degree of freedom is `erfc(sqrt(x/2))`.
- In the recorded Excel version, `PROB` checks that probabilities sum to one at 15 significant digits. It accepts individual values outside [0, 1] when the sum passes, so a selected range can have a negative result.
- `DOLLAR` uses US currency formatting, `CODE` uses Unicode and `CHAR(10)` returns a line feed. The recording has yen, Mac character codes and a CRLF line ending. This Excel installation returned `#NAME?` for `ENCODEURL` and `JIS`. Five `GROUPBY` and `PIVOTBY` formulas in the recording had an extra `_xlfn.` before `_xleta.`. New files use Excel's spelling.
- For bonds with one coupon left, `PRICE` and `YIELD` can use different period lengths on Actual/360 and Actual/365. They need not be exact inverses.
- Newer errors such as `#SPILL!` and `#CALC!` are stored as [rich values](https://learn.microsoft.com/en-us/openspecs/office_standards/ms-xlsx/) with a `#VALUE!` fallback for older readers.
- A formula from a file without dynamic arrays is calculated with implicit intersection, as Excel does. Formulas that you assign are dynamic. If one can fill several cells, it is saved as a dynamic array, even while it gives one value. LibreOffice shows such formulas in braces.
- In about 66,000 formulas of real `.xlsx` files, all but 140 results match the saved ones, not counting one file whose saved values are not consistent. The known causes of the rest are missing sheets or names, and values that were never calculated. OpenDocument files and some bond functions differ more often.
- One array holds at most about four million cells. A formula that needs more gives `#NUM!`, or keeps its saved value.
- `RTD`, cube functions and web requests are not supported. Nothing in a workbook can start a network request.

## Rendering

- Page layout is close to Word and PowerPoint, not identical. Install or register the document's fonts for the best match.
- Arabic, Hebrew, Thai and Devanagari text is shaped and put in order. Khmer, Burmese and most other Indic scripts lack the reordering they need. See [Rendering](Rendering.md#right-to-left-text--complex-scripts).
- Thai, Lao, Khmer and Burmese lines break between words on Apple platforms. On Linux and Windows they can break inside a word.
- Text in Word files flows around pictures, shapes, charts, positioned tables (`w:tblpPr`), paragraph frames and drop caps (`w:framePr`). Tables and frames inside table cells, notes and text boxes stand in the text.
- Word pages show VML shapes (`w:pict`), previews of embedded objects, and groups and canvases of DrawingML. Gradients take the color in their middle. Shadows, arcs, polylines, linked text boxes and shapes whose outline needs formulas are left out; if such a shape has text, the text stands in a plain box. WordArt is neither bent nor stretched. Of text boxes inside more than three others, only the text is shown.
- Excel pages show shapes, lines, groups and text boxes above pictures and charts, whatever their order in the file. Form controls, slicers, 3-D effects and SmartArt are not shown.
- More than 100 preset shapes are drawn with their own geometry.
- Windows metafiles (`.wmf`, `.emf`) are drawn from their classic GDI records. EMF+ records are ignored.
- SmartArt is drawn from the drawing that Office caches in the file. If there is none, it is not shown, but its text is found and replaced.

## Limits

The defaults protect servers from hostile files. Raise them with `SecurityLimits` if you trust the source.

| Limit | Default |
|---|---|
| Compressed file size | 512 MB |
| One part, uncompressed | 256 MB |
| Whole package, uncompressed, and memory for workbook contents | 1 GB |
| Elements held in memory for one part | 2,000,000 |
| Slides | 5,000 |

Worksheet rows are read one at a time, so the element limit does not cap the number of rows.

XML with a `DOCTYPE` is rejected in Office files. OpenDocument files may contain a public `DOCTYPE` without entities, and it is ignored.

## How this was checked

- The pages of 261 real Word files were compared with Word 16.112 for Mac on the same computer, up to 150 paragraphs in each. 247 have as many pages as in Word, and so have 68 of the 80 with two or more. Of 6,075 paragraphs, 93 % are on the same page, 61 % within 1 point of the same height and 67 % within 3 points. One difference moves everything below it, so distances say more: of the 4,546 steps from one paragraph down to the next on a page in Word, 89 % are right within 1.3 points. A step counts as wrong too if the two paragraphs are on different pages here or do not go down. Fonts that Word keeps for itself were available for this. Without them, 246 files have as many pages, and 59 % of the paragraphs are within 1 point.
- Saved files are validated against the official ECMA-376 and OpenDocument schemas as part of the Linux checks.
- In December 2026, about 6,200 real files from the Apache POI, LibreOffice, Open XML SDK, ClosedXML, python-docx and python-pptx projects were opened, converted, validated and exported to PDF, again before every larger change. The scripts and files are not part of this repository.
- Real files were opened and saved without changes, and every element, attribute and text that disappeared was reviewed.
- About 450 real Word, Excel and PowerPoint files were saved and then rendered with LibreOffice 26.8, next to the originals. The remaining differences come from random numbers, the current time and file paths.

Saved files have not been systematically opened in Microsoft Office or Apple iWork.
