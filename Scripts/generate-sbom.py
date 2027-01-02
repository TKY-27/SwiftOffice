#!/usr/bin/env python3
"""Write the software bills of materials of a release in the formats CycloneDX 1.5 and SPDX 2.3.

generate-sbom.py --version 1.0.0 --out-dir <folder> [--linux-swift 6.0.3] [--windows-swift 6.3.3] [release files...]
"""
import argparse
import datetime
import hashlib
import json
import os
import re
import uuid
from pathlib import Path

REPO = "https://github.com/TKY-27/SwiftOffice"
# The library contains tables of the Unicode Character Database.
LICENSE = "MIT AND Unicode-3.0"
SWIFT = "Apache-2.0 WITH Swift-exception"
# A new version of Swift can come with another ICU and other notices: also update Scripts/SWIFT_RUNTIME_LICENSES.txt.
ICU_OF_SWIFT = {"6.0.3": "74.1", "6.3.3": "76.1"}


def swift_runtime(swift: str) -> list[dict]:
    """The libraries of Swift that the files for Linux and Windows contain."""
    source = "https://github.com/swiftlang/"
    tag = f"swift-{swift}-RELEASE"
    return [
        {"name": name, "version": version, "license": license, "url": f"{source}{repository}/tree/{tag}"}
        for name, version, license, repository in (
            ("Swift runtime and standard library", swift, SWIFT, "swift"),
            # The notices of swift-foundation name parts under BSD-2-Clause and MIT.
            ("swift-foundation", swift, f"{SWIFT} AND BSD-2-Clause AND MIT", "swift-foundation"),
            ("swift-corelibs-foundation", swift, SWIFT, "swift-corelibs-foundation"),
            ("libdispatch", swift, SWIFT, "swift-corelibs-libdispatch"),
            ("ICU", ICU_OF_SWIFT[swift], "Unicode-3.0", "swift-foundation-icu"),
        )
    ]


def describe(file: Path, runtimes: dict[str, list[dict]]) -> dict:
    # The npm package holds the libraries for all systems.
    contents = [part for system, parts in runtimes.items() if system in file.name or file.suffix == ".tgz" for part in parts]
    licenses = dict.fromkeys(name for text in (LICENSE, *(part["license"] for part in contents)) for name in text.split(" AND "))
    return {
        "name": file.name,
        "sha256": hashlib.sha256(file.read_bytes()).hexdigest(),
        "license": " AND ".join(licenses),
        "contents": contents,
    }


def identifier(part: dict) -> str:
    return re.sub(r"[^A-Za-z0-9.]+", "-", f"{part['name']}-{part['version']}")


def cyclonedx(version: str, created: str, files: list[dict], parts: list[dict]) -> dict:
    root = f"pkg:github/tky-27/swiftoffice@{version}"
    components = [
        {
            "bom-ref": identifier(part),
            "type": "library",
            "name": part["name"],
            "version": part["version"],
            "licenses": [{"expression": part["license"]}],
            "externalReferences": [{"type": "vcs", "url": part["url"]}],
        }
        for part in parts
    ] + [
        {
            "bom-ref": file["name"],
            "type": "file",
            "name": file["name"],
            "version": version,
            "licenses": [{"expression": file["license"]}],
            "hashes": [{"alg": "SHA-256", "content": file["sha256"]}],
        }
        for file in files
    ]
    return {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "serialNumber": f"urn:uuid:{uuid.uuid5(uuid.NAMESPACE_URL, f'{REPO}@{version}')}",
        "version": 1,
        "metadata": {
            "timestamp": created,
            "component": {
                "bom-ref": root,
                "type": "library",
                "name": "SwiftOffice",
                "version": version,
                "licenses": [{"expression": LICENSE}],
                "purl": root,
            },
        },
        "components": components,
        "dependencies": [{"ref": root}] + [
            {"ref": file["name"], "dependsOn": [root, *map(identifier, file["contents"])]} for file in files
        ],
    }


def spdx(version: str, created: str, files: list[dict], parts: list[dict]) -> dict:
    def package(reference: str, name: str, version: str, url: str, license: str, **more: object) -> dict:
        return {
            "SPDXID": reference,
            "name": name,
            "versionInfo": version,
            "downloadLocation": url,
            "filesAnalyzed": False,
            "licenseConcluded": license,
            "licenseDeclared": license,
            "copyrightText": "NOASSERTION",
            **more,
        }

    def relation(element: str, kind: str, related: str) -> dict:
        return {"spdxElementId": element, "relationshipType": kind, "relatedSpdxElement": related}

    root = "SPDXRef-SwiftOffice"
    release = f"{REPO}/releases/tag/{version}"
    packages = [package(root, "SwiftOffice", version, release, LICENSE, copyrightText="Copyright (c) 2026 TKY-27")]
    relations = [relation("SPDXRef-DOCUMENT", "DESCRIBES", root)]
    for part in parts:
        packages.append(package(f"SPDXRef-{identifier(part)}", part["name"], part["version"], part["url"], part["license"]))
    for number, file in enumerate(files):
        reference = f"SPDXRef-File-{number}"
        packages.append(package(
            reference, file["name"], version, f"{REPO}/releases/download/{version}/{file['name']}", file["license"],
            checksums=[{"algorithm": "SHA256", "checksumValue": file["sha256"]}],
        ))
        relations.append(relation("SPDXRef-DOCUMENT", "DESCRIBES", reference))
        relations.append(relation(reference, "CONTAINS", root))
        relations.extend(relation(reference, "CONTAINS", f"SPDXRef-{identifier(part)}") for part in file["contents"])
    return {
        "spdxVersion": "SPDX-2.3",
        "dataLicense": "CC0-1.0",
        "SPDXID": "SPDXRef-DOCUMENT",
        "name": f"SwiftOffice-{version}",
        "documentNamespace": f"{REPO}/spdx/{uuid.uuid5(uuid.NAMESPACE_URL, f'{REPO}/spdx@{version}')}",
        "creationInfo": {"created": created, "creators": ["Tool: SwiftOffice-generate-sbom"]},
        "packages": packages,
        "relationships": relations,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", required=True)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--linux-swift", choices=ICU_OF_SWIFT)
    parser.add_argument("--windows-swift", choices=ICU_OF_SWIFT)
    parser.add_argument("files", nargs="*", type=Path)
    options = parser.parse_args()

    epoch = int(os.environ.get("SOURCE_DATE_EPOCH", "1767225600"))
    created = datetime.datetime.fromtimestamp(epoch, tz=datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    # Python calls Windows win_amd64.
    versions = {"linux": options.linux_swift, "-win": options.windows_swift}
    runtimes = {system: swift_runtime(swift) for system, swift in versions.items() if swift}
    files = [describe(file, runtimes) for file in sorted(options.files, key=lambda file: file.name)]
    parts = list({identifier(part): part for runtime in runtimes.values() for part in runtime}.values())
    options.out_dir.mkdir(parents=True, exist_ok=True)
    for kind, build in (("cdx", cyclonedx), ("spdx", spdx)):
        text = json.dumps(build(options.version, created, files, parts), indent=2, sort_keys=True) + "\n"
        (options.out_dir / f"swiftoffice-{options.version}.{kind}.json").write_text(text, encoding="utf-8")


if __name__ == "__main__":
    main()
