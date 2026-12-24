#!/usr/bin/env python3
"""Print or change the version of SwiftOffice.

version.py            check that all files agree and print the version
version.py 1.0.0      write the version into all files
version.py --notes    print the changelog section of the version
version.py --python   print the version as Python packages spell it
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SEMVER = re.compile(r"\d+\.\d+\.\d+(?:-(?:dev|alpha|beta|rc)(?:\.\d+)?)?")


def python_spelling(version: str) -> str:
    """1.0.0-rc.1 is 1.0.0rc1 in a Python package, and 1.0.0-dev is 1.0.0.dev0."""
    release, _, suffix = version.partition("-")
    if not suffix:
        return release
    kind, _, number = suffix.partition(".")
    return release + {"dev": ".dev", "alpha": "a", "beta": "b", "rc": "rc"}[kind] + (number or "0")


FILES = {
    "Sources/SwiftOfficeCore/SwiftOfficeVersion.swift": (r'(current: StaticString = ")([^"]+)(")', str),
    "Bindings/Node/package.json": (r'("version": ")([^"]+)(")', str),
    "Bindings/Python/pyproject.toml": (r'(?m)(^version = ")([^"]+)(")', python_spelling),
}


def read(name: str) -> str:
    match = re.search(FILES[name][0], (ROOT / name).read_text(encoding="utf-8"))
    if not match:
        sys.exit(f"No version found in {name}")
    return match[2]


def write(version: str) -> None:
    for name, (pattern, spelling) in FILES.items():
        path = ROOT / name
        text = path.read_text(encoding="utf-8")
        changed = re.sub(pattern, lambda match: match[1] + spelling(version) + match[3], text, count=1)
        path.write_text(changed, encoding="utf-8")


def notes(version: str) -> str:
    text = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    match = re.search(rf"(?ms)^## {re.escape(version)}(?=\s)[^\n]*\n(.*?)(?=^## |\Z)", text)
    if not match:
        sys.exit(f"CHANGELOG.md has no section for {version}")
    return match[1].strip()


def main() -> None:
    arguments = sys.argv[1:]
    if len(arguments) == 1 and SEMVER.fullmatch(arguments[0]):
        write(arguments[0])
    elif arguments not in ([], ["--notes"], ["--python"]):
        sys.exit(__doc__)
    version = read("Sources/SwiftOfficeCore/SwiftOfficeVersion.swift")
    for name, (_, spelling) in FILES.items():
        if read(name) != spelling(version):
            sys.exit(f"{name} says {read(name)}, expected {spelling(version)}")
    if arguments == ["--notes"]:
        print(notes(version))
    else:
        print(python_spelling(version) if arguments == ["--python"] else version)


if __name__ == "__main__":
    main()
