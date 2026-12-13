# Contributing to SwiftOffice

Issues and pull requests are welcome in English or Japanese. 日本語での報告・提案も歓迎します。

## Reporting a problem

Check [existing issues](https://github.com/TKY-27/SwiftOffice/issues) first. Include the SwiftOffice version, Swift toolchain, operating system, and a minimal example that reproduces the problem. For rendering differences, name the viewer and version.

Use a newly created sample when possible. Office files can contain author names, speaker notes, hidden slides, and embedded files. Please [report security concerns privately](../SECURITY.md).

## Sending a change

1. Create a branch from `main` and keep the change focused on one problem.
2. For a bug fix, add a regression test that fails before the fix. For file format changes, check the generated XML or verify against an independently created document.
3. Run `swift test`, `swift test -c release`, and `swift build --product swiftoffice`. CI runs Debug and Release configurations on macOS and Linux.
4. Describe the expected behavior and what you verified. If usage changes, update [README.md](../README.md) and [README.ja.md](../README.ja.md) together.

To write a sample presentation to disk, run `SWIFTOFFICE_SHOWCASE_OUT="$PWD/showcase.pptx" swift test --filter VisualShowcaseTests`. If you inspect it in a viewer, mention which application you used.
