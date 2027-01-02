#!/usr/bin/env python3
"""Compile and run the Swift examples of the README and the API guide.

Usage: check-examples.py [--build-path DIR]

Every ```swift block becomes one function in a small package that depends on this checkout. The blocks may use the names
in PRELUDE. A block that shows part of a Package.swift is left out.
"""
import argparse
import pathlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
DOCUMENTS = ["README.md", "README.ja.md", "README.zh-CN.md", "README.ko.md", "docs/SwiftOffice.md", "docs/Rendering.md"]

MANIFEST = """// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DocumentationExamples",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "SwiftOffice", path: "{root}")],
    targets: [.executableTarget(name: "Examples", dependencies: [.product(name: "SwiftOffice", package: "SwiftOffice")])]
)
"""

PRELUDE = """import Foundation
import SwiftOffice

struct Sample {
    let folder: URL
    let url: URL
    let template: URL
    let document: OfficeDocument
    let bytes: Data
    let csvBytes = Data("Name,Value\\nA,1\\n".utf8)
    let pngBytes: Data

    init() throws {
        folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("examples-\\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("book.xlsx")
        try Workbook(sheets: [Worksheet(name: "Data", rows: [["Draft budget", 1]])]).write(to: url)
        template = URL(fileURLWithPath: "template.pptx")
        try Presentation(slides: [Slide(title: "{{CAMPUS}}")]).write(to: template)
        document = OfficeDocument(WordDocument(blocks: [.heading("Draft"), .paragraph("The budget of {{CAMPUS}}")]))
        bytes = try document.data()
        pngBytes = try document.export(.png())
    }
}
"""


def swift_blocks(name: str) -> list[tuple[int, str]]:
    text = (ROOT / name).read_text(encoding="utf-8")
    blocks = [(text.count("\n", 0, m.start()) + 2, m[1]) for m in re.finditer(r"(?ms)^```swift\n(.*?)^```", text)]
    return [(line, code) for line, code in blocks if not code.startswith("dependencies:")]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--build-path", help="keep the build products here to make the next run faster")
    arguments = parser.parse_args()

    source, calls = [PRELUDE], []
    names = ["folder", "url", "template", "document", "bytes", "csvBytes", "pngBytes"]
    for document in DOCUMENTS:
        for line, code in swift_blocks(document):
            function = f"{re.sub(r'[^A-Za-z]', '_', document)}_{line}"
            used = [name for name in names + ["output"] if re.search(rf"\b{name}\b", code)
                    and not re.search(rf"(?m)^(?:let|var) {name}\b", code)]
            lines = [f"func {function}(_ sample: Sample) async throws {{"]
            lines += [f"    let {name} = sample.{'folder' if name == 'output' else name}" for name in used]
            body = re.sub(r"(?m)^import .*\n", "", code)
            lines += ["    do {", f'#sourceLocation(file: "{document}", line: {line})', body.rstrip(), "#sourceLocation()", "    }", "}", ""]
            source.append("\n".join(lines))
            calls.append(f'    print("{document}:{line}")\n    try await {function}(try Sample())')
    source.append("@main struct Main {\n  static func main() async throws {\n" + "\n".join(calls) + "\n  }\n}\n")

    with tempfile.TemporaryDirectory() as folder:
        package = pathlib.Path(folder)
        (package / "Package.swift").write_text(MANIFEST.replace("{root}", str(ROOT)), encoding="utf-8")
        (package / "Sources/Examples").mkdir(parents=True)
        (package / "Sources/Examples/Examples.swift").write_text("\n".join(source), encoding="utf-8")
        command = ["swift", "run", "--package-path", folder, "-j", "4"]
        if arguments.build_path:
            command += ["--build-path", str(pathlib.Path(arguments.build_path).resolve())]
        sys.exit(subprocess.run(command, cwd=folder, check=False).returncode)


if __name__ == "__main__":
    main()
