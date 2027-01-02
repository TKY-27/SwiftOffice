# Third-Party Notices

SwiftOffice has no external SwiftPM package dependencies. It uses system zlib on Apple platforms and Linux. Binary distributions for Linux and Windows bundle Swift runtime libraries as listed below.

## Unicode Character Database

These files contain data derived from the Unicode Character Database 16.0:

- `Sources/SwiftOfficeRender/Text/UnicodeTextData.swift`
- `Tests/SwiftOfficeTests/Fixtures/Bidi/`

They are used under the following license.

```text
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```

## ECMA-376

Two files hold facts from the standard [ECMA-376](https://ecma-international.org/publications-and-standards/standards/ecma-376/),
Office Open XML File Formats, so that documents look as the standard describes them. No text of the standard is included.

- `Sources/SwiftXLSX/BuiltInTableStyles.swift`: the values of the preset table and pivot table styles, from the file
  `presetTableStyles.xml` published with Part 1.
- `Sources/SwiftDOCX/WordNumberFormats.swift`: the characters and rules of the numbering formats, from Part 1, §17.18.59.

## Swift runtime

The files of a release for Linux and Windows contain the runtime libraries of Swift, Foundation, libdispatch and ICU. Their
licenses are in `SWIFT_RUNTIME_LICENSES.txt` in every release archive, Python wheel and npm package.
