# Contributing to SwiftPPTX

Issues and pull requests are welcome in English or Japanese. 日本語での報告・提案も歓迎します。

## Reporting a problem

Check [existing issues](https://github.com/TKY-27/SwiftPPTX/issues) first. Include the SwiftPPTX version, Swift toolchain, operating system, and a short example that reproduces the problem. For differences in rendering, name the viewer and version.

Use a newly created sample when possible. Presentations can contain author names, speaker notes, hidden slides, and embedded files. Please [report security concerns privately](../SECURITY.md).

## Sending a change

1. Create a branch from `main` and keep the change focused on one problem.
2. For a bug fix, add a regression test that fails before the fix. For file format changes, check the generated XML or test with an independently created presentation.
3. Run `swift test` and `swift test -c release`. CI runs both configurations on macOS and Linux.
4. Describe the expected behavior and what you verified. If usage changes, update [README.md](../README.md) and [README.ja.md](../README.ja.md) together.

For a sample presentation, run `SWIFTPPTX_SHOWCASE_OUT="$PWD/showcase.pptx" swift test --filter VisualShowcaseTests`. If you check it in a viewer, mention which application you used.
