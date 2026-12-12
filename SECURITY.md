# Security policy

## Reporting

Please use **Report a vulnerability** on the [Security tab](https://github.com/TKY-27/SwiftPPTX/security) when available. If the button is missing, open an issue asking for a private contact channel without disclosing details. Share the affected revision, Swift version, platform, and a minimal reproduction privately. Remove confidential content from any example files.

## Handling untrusted files

SwiftPPTX reads ZIP entries in memory and parses XML without resolving external entities. It does not run embedded code. Editing a presentation can carry forward embedded objects, external links, and XML that the library does not interpret. Review these before distributing a document.

Use trusted local file URLs for `Presentation(contentsOf:)` and `ImageAsset(contentsOf:)`. These initializers load the input into memory. For uploads, enforce a size limit while receiving the data and pass the bounded bytes to `Presentation(data:limits:)`.

### Default limits

`SecurityLimits.standard` defines the following limits. Lower them to match the resources available to your application.

| Resource | Default |
|---|---|
| Input archive | 512 MiB |
| ZIP entries | 32,768 |
| Uncompressed data | 256 MiB per entry, 1 GiB total |
| Compression ratio | 200:1 for expanded data over 1 MiB |
| XML per part | 64 levels, 250,000 nodes |
| Image dimensions | 30,000 pixels per axis, 250 million pixels total |
| Presentation | 5,000 slides, 5,000 elements per slide |

### Writing files

Validation is optional. Use `WriteOptions(validateBeforeWrite: true)` to reject model errors before writing. The validator permits `http`, `https`, `mailto`, and `file` hyperlinks. Apply your own destination policy if you accept links from other users.
