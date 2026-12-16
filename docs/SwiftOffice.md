# SwiftOffice Unified API Reference

`SwiftOffice` exposes the `OfficeDocument` value enum wrapping `WordDocument`, `Workbook`, and `Presentation`, while re-exporting `SwiftOfficeCore`, `SwiftOfficeRender`, `SwiftDOCX`, `SwiftXLSX`, and `SwiftPPTX`.

## Opening, Saving & Converting Documents

- `try OfficeDocument(contentsOf: url, password: pwd, limits: .standard, allowMacroAndTemplateVariants: false)`: Opens any OOXML, encrypted OOXML, legacy `.doc`/`.xls`/`.ppt`/`.xlsb`, OASIS `.odt`/`.ods`/`.odp`, or `.csv`/`.tsv` file.
- `try document.data(password: pwd)`: Serializes native OOXML bytes, optionally encrypting with `[MS-OFFCRYPTO]` Agile v4.4 AES-256-CBC/SHA-512.
- `try document.write(to: url, password: pwd)`: Writes native serialized bytes atomically to a local `file://` URL without format conversion based on `url.pathExtension`.
- `try document.convertData(to: .xlsx, password: "secret")` / `try document.convert(to: url, targetExtension: "ods")`: Explicitly converts to OOXML variants, `.odt`/`.ods`/`.odp`, `.csv`/`.tsv`, `.pdf`, `.svg`, `.png`, `.jpeg`, `.html`, `.md`, or `.txt`.

## Enterprise Security, Inspection & Diff

- `document.sanitize(options: .government)`: Performs clean-room Content Disarm & Reconstruction (CDR), discarding unmodeled OPC parts and `.preserved` XML, converting `.docm`/`.xlsm`/`.pptm` to `.docx`/`.xlsx`/`.pptx`, stripping `<w:vanish/>` hidden runs and `hidden` and `veryHidden` worksheets, removing comments/notes/revisions/metadata, and blocking `smb://`, `ms-msdt:`, DDE, `WEBSERVICE`, and UNC (`\\server\share`) targets.
- `try OfficeDocument.inspect(data: bytes)`: Returns a `PackageInspectionReport` detailing container type, `[MS-OFFCRYPTO]` metadata, external targets, VBA/ActiveX/customXml indicators, and cryptographic RSA/ECDSA XML-DSig verification (`verifiedSignatures`, `failedSignatures`, `verifiedSignatureDigests`, `failedSignatureDigests`, `signerSubjects`).
- `lhs.diff(against: rhs)`: Computes a Myers O(ND) LCS `DocumentDiff` across metadata, Word blocks/sections/comments, Excel sheets/cells/defined names/tables, and PowerPoint slides/elements.

## CLI (`swiftoffice`)

All file subcommands support `-` stdin, `-o -` stdout, and `--password <pw>`, `--password-stdin`, `--password-env <VAR>`, or `SWIFTOFFICE_PASSWORD` (`convert` also accepts `--output-password <pw>`, `--output-password-stdin`, `--output-password-env <VAR>`, or `SWIFTOFFICE_OUTPUT_PASSWORD`):

- `swiftoffice info [--json] [--password <pw>] [--password-stdin] [--allow-macros] <file|->`
- `swiftoffice inspect [--json] [--password <pw>] [--password-stdin] <input|->`
- `swiftoffice validate [--strict] [--json] [--password <pw>] [--password-stdin] [--allow-macros] <file|->...`
- `swiftoffice recalc [--allow-macros] [--password <pw>] [--password-stdin] <input.xlsx|-> [-o <output.xlsx|->]`
- `swiftoffice replace [--allow-macros] [--password <pw>] [--password-stdin] <input|-> -o <output|-> [--set KEY=VALUE ...] [--map-json <json>]`
- `swiftoffice convert <input|-> -o <output|-> [--to <fmt>] [--password-stdin] [--output-password <pw>] [--output-password-stdin]`
- `swiftoffice encrypt <input|-> -o <output|-> (--password <pw> | --password-stdin | --password-env <VAR>)`
- `swiftoffice decrypt <input|-> -o <output|-> (--password <pw> | --password-stdin | --password-env <VAR>)`
- `swiftoffice sanitize [--profile <standard|strict|government>] [--json] [--password <pw>] [--password-stdin] <input|-> -o <output|->`
- `swiftoffice diff [--json] [--exit-code] [--password <pw>] [--password-stdin] [--allow-macros] <left|-> <right|->`
- `swiftoffice export <file|-> --format <pdf|svg|png|jpeg|html|md|txt|json|csv|tsv> [-o <path|->] [--page <n>] [--scale <n>] [--password-stdin]`
- `swiftoffice text [--markdown] [--notes] [--password <pw>] [--password-stdin] [--allow-macros] <file|->`
- `swiftoffice completions <zsh|bash|fish>`
- `swiftoffice bench [--iterations <n>] [--json]`
