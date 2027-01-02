# Where the test files come from

| File | Saved by |
|---|---|
| `ExcelResults.json`, `ExcelBoundaries.json`, `ExcelIntervals.json`, `ExcelCommon.json`, `ExcelGroups.json`, `ExcelMath.json` | Excel 16.112 for Mac, Japanese region, 2026. The `excel` blocks include errors decoded from the saved rich values. For known differences, `expected` holds the SwiftOffice result and `reason` explains it. |
| `ms_word_mac.docx`, `ms_excel_mac.xlsx` | Word and Excel for Mac, from documents made with SwiftOffice |
| `iwork_pages.docx`, `iwork_numbers.xlsx`, `iwork_keynote.pptx` | Pages, Numbers and Keynote, from documents made with SwiftOffice |
| `ms_powerpoint_mac.pptx` | PowerPoint for Mac. This is [`txt-text.pptx`](https://github.com/scanny/python-pptx/blob/master/features/steps/test_files/txt-text.pptx) of python-pptx, see the license below |
| `openpyxl.xlsx`, `python_docx.docx`, `python_pptx.pptx` | The Python packages of the same names |
| `Wycheproof/` | 91 cases from [Wycheproof](https://github.com/C2SP/wycheproof) `testvectors_v1`, one for each kind of mistake in ECDSA and RSA signatures, unchanged but for the layout of the file. Apache License 2.0, see `Wycheproof/LICENSE` |
| `Bidi/` | The Unicode Character Database, see [THIRD_PARTY_NOTICES.md](../../../THIRD_PARTY_NOTICES.md) |

## License of the file from python-pptx

Copyright (c) 2013 Steve Canny, https://github.com/scanny

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
