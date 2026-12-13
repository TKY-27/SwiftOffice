# Security policy

## Reporting

Please [report vulnerabilities privately](https://github.com/TKY-27/SwiftOffice/security/advisories/new) through GitHub. Share the affected revision, Swift version, platform, and a minimal reproduction privately. Remove confidential content from any example files.

## Handling untrusted files

SwiftOffice reads ZIP entries in memory and parses XML without resolving external entities. It does not run embedded code. Editing a document can carry forward embedded objects, external links, and XML that the library does not interpret. Review these before distributing a document.

Use trusted local file URLs for `OfficeDocument(contentsOf:)`, the format-specific readers and `ImageAsset(contentsOf:)`. These initializers load the input into memory. For uploads, enforce a size limit while receiving the data and pass the bounded bytes to `OfficeDocument(data:limits:)`.

### Default limits

`SecurityLimits.standard` defines the following limits. Lower them to match the resources available to your application.

| Resource | Default |
|---|---|
| Input archive | 512 MiB |
| ZIP entries | 32,768 |
| Uncompressed data | 256 MiB per entry, 1 GiB total |
| Compression ratio | 200:1 for expanded entry data over 64 KiB (256 KiB archive total) |
| XML per part | 64 levels, 250,000 elements, 1,024 attributes per element (1,000,000 attributes total) |
| Image dimensions | 30,000 pixels per axis, 250 million pixels total |
| Presentation | 5,000 slides, 5,000 elements per slide |

### Writing files

Keep a copy of the original. Native Office saves can retain unmodeled data, including deleted text, embedded files and comments. Text and JSON may expose hidden sheets, notes and external links. Do not treat conversion as redaction. CSV export escapes text resembling spreadsheet formulas by default. Only disable this for trusted data.

For presentations, validation is optional. Use `WriteOptions(validateBeforeWrite: true)` to reject model errors before writing. The validator permits `http`, `https`, `mailto`, and `file` hyperlinks. Apply your own destination policy if you accept links from other users.
