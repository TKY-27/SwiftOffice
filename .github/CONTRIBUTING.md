# Contributing to SwiftOffice

Issues and pull requests are welcome in English or Japanese. 日本語での報告・提案も歓迎します。

Please follow the [Code of Conduct](../CODE_OF_CONDUCT.md). It explains how to report concerns and how the maintainer handles them.

## Report a problem

1. Check the [existing issues](https://github.com/TKY-27/SwiftOffice/issues).
2. Include the commit or version, the output of `swift --version`, your operating system, and a small example that shows the problem.
3. For a rendering difference, name the application you compared with and its version.

Office files can contain author names, notes, hidden slides and embedded files. Attach a newly made sample if you can. Report security problems [privately](../SECURITY.md).

## Send a change

1. Create a branch from `main` and keep it to one problem.
2. For a bug fix, add a test that fails without the fix. Test what a user can observe, such as the saved XML or the rendered page.
3. Do not add package dependencies.
4. Run the checks below.
5. In the pull request, say what changed for users and what you verified. If usage changes, update [README.md](../README.md) and [README.ja.md](../README.ja.md) together.

## Checks

```bash
swiftlint lint --strict
swift build --build-tests -Xswiftc -warnings-as-errors
swift test --parallel
python3 Scripts/check-examples.py  # when you change an example in the README or the API guide
```

The code must compile with Swift 6.0 on macOS, Linux and Windows. Swift 6.0 takes much longer than newer compilers to check long arithmetic or array expressions, so split them and add explicit types.

Changes to the C interface also need the C, Python and Node.js tests. The [CI workflow](workflows/ci.yml) shows the commands.

## Release

1. Run `python3 Scripts/version.py --bump patch` (or `minor` / `major`, or `python3 Scripts/version.py 1.2.3`) to update the version in Swift, Python, Node.js, `CITATION.cff` and `Formula/swiftoffice.rb` together, and add a dated `## 1.2.3 (YYYY-MM-DD)` section to `CHANGELOG.md`.
2. Merge that change and rehearse: `gh workflow run release.yml` builds and checks all files, but signs and publishes nothing. The files are in the artifact `release` of the run.
3. Push a tag with the bare number, such as `1.2.3` or `1.2.3-rc.1`. The [release workflow](workflows/release.yml) compares the numbers, runs all checks, builds, attests and publishes the GitHub Release with all platform archives, Python wheels, npm package, Homebrew formula, SBOMs and checksums. Do not move the tag while it runs.

When you change the version of Swift in the release workflow, also update `Scripts/generate-sbom.py` and `Scripts/SWIFT_RUNTIME_LICENSES.txt`.

## Find your way around

| Folder | Contents |
|---|---|
| `Sources/SwiftOfficeCore` | ZIP, XML, package parts, encryption and limits |
| `Sources/SwiftOfficeRender` | Fonts, drawing, and PDF, SVG and image output |
| `Sources/SwiftDOCX`, `SwiftXLSX`, `SwiftPPTX` | One module for each format |
| `Sources/SwiftOffice` | The API for all formats, older formats, OpenDocument and sanitizing |
| `Sources/SwiftOfficeC`, `Bindings` | C interface, Python and Node.js |

[Architecture](../docs/ARCHITECTURE.md) explains how they fit together.
