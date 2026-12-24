#!/usr/bin/env python3
"""Deterministic CycloneDX 1.5 & SPDX 2.3 SBOM generator for SwiftOffice."""
import argparse, datetime, hashlib, json, os, pathlib, re, uuid

REPO = "https://github.com/TKY-27/SwiftOffice"
DEFAULT_TARGETS = [
    "SwiftOfficeCore", "SwiftOfficeRender", "SwiftDOCX", "SwiftXLSX",
    "SwiftPPTX", "SwiftOffice", "SwiftOfficeC", "SwiftOfficeCLIKit", "SwiftOfficeCLI",
]


def parse_targets(pkg_path: pathlib.Path) -> list[str]:
    if not pkg_path.is_file():
        return list(DEFAULT_TARGETS)
    text = pkg_path.read_text(encoding="utf-8")
    found = re.findall(r'\.(?:executableTarget|target)\(\s*name:\s*"([^"]+)"', text)
    ordered = [t for t in DEFAULT_TARGETS if t in found]
    return ordered or list(DEFAULT_TARGETS)


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def deterministic_timestamp(version: str) -> str:
    epoch = os.environ.get("SOURCE_DATE_EPOCH")
    if epoch:
        dt = datetime.datetime.fromtimestamp(int(epoch), tz=datetime.timezone.utc)
        return dt.strftime("%Y-%m-%dT%H:%M:%SZ")
    return "2026-01-01T00:00:00Z"


def build_cyclonedx(version: str, targets: list[str], binaries: list[tuple[str, str]]) -> dict:
    ns = uuid.uuid5(uuid.NAMESPACE_URL, f"{REPO}@{version}")
    root_ref = f"pkg:swift/github.com/TKY-27/SwiftOffice@{version}"
    components = [
        {
            "bom-ref": f"{root_ref}#{t}",
            "type": "application" if t == "SwiftOfficeCLI" else "library",
            "name": t,
            "version": version,
            "licenses": [{"license": {"id": "MIT"}}],
            "purl": f"{root_ref}#{t}",
        }
        for t in targets
    ]
    for name, digest in binaries:
        components.append({
            "bom-ref": f"{root_ref}?artifact={name}",
            "type": "file",
            "name": name,
            "version": version,
            "hashes": [{"alg": "SHA-256", "content": digest}],
        })
    return {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "serialNumber": f"urn:uuid:{ns}",
        "version": 1,
        "metadata": {
            "timestamp": deterministic_timestamp(version),
            "component": {
                "bom-ref": root_ref,
                "type": "library",
                "name": "SwiftOffice",
                "version": version,
                "licenses": [{"license": {"id": "MIT"}}],
                "purl": root_ref,
            },
        },
        "components": components,
        "dependencies": [{"ref": root_ref, "dependsOn": [c["bom-ref"] for c in components]}],
    }


def build_spdx(version: str, targets: list[str], binaries: list[tuple[str, str]]) -> dict:
    ns = uuid.uuid5(uuid.NAMESPACE_URL, f"{REPO}/spdx@{version}")
    pkgs = [{
        "SPDXID": "SPDXRef-Package-SwiftOffice",
        "name": "SwiftOffice",
        "versionInfo": version,
        "downloadLocation": f"{REPO}/releases/tag/v{version}",
        "filesAnalyzed": False,
        "licenseConcluded": "MIT",
        "licenseDeclared": "MIT",
        "copyrightText": "Copyright (c) 2026 TKY-27",
    }]
    rels = [{
        "spdxElementId": "SPDXRef-DOCUMENT",
        "relationshipType": "DESCRIBES",
        "relatedSpdxElement": "SPDXRef-Package-SwiftOffice",
    }]
    for t in targets:
        sid = f"SPDXRef-Target-{t}"
        pkgs.append({
            "SPDXID": sid,
            "name": t,
            "versionInfo": version,
            "downloadLocation": REPO,
            "filesAnalyzed": False,
            "licenseConcluded": "MIT",
            "licenseDeclared": "MIT",
            "copyrightText": "NOASSERTION",
        })
        rels.append({
            "spdxElementId": "SPDXRef-Package-SwiftOffice",
            "relationshipType": "CONTAINS",
            "relatedSpdxElement": sid,
        })
    for idx, (name, digest) in enumerate(binaries):
        sid = f"SPDXRef-Artifact-{idx}"
        pkgs.append({
            "SPDXID": sid,
            "name": name,
            "versionInfo": version,
            "downloadLocation": f"{REPO}/releases/tag/v{version}",
            "filesAnalyzed": False,
            "licenseConcluded": "MIT",
            "licenseDeclared": "MIT",
            "copyrightText": "NOASSERTION",
            "checksums": [{"algorithm": "SHA256", "checksumValue": digest}],
        })
        rels.append({
            "spdxElementId": "SPDXRef-Package-SwiftOffice",
            "relationshipType": "GENERATED_FROM",
            "relatedSpdxElement": sid,
        })
    return {
        "spdxVersion": "SPDX-2.3",
        "dataLicense": "CC0-1.0",
        "SPDXID": "SPDXRef-DOCUMENT",
        "name": f"SwiftOffice-{version}",
        "documentNamespace": f"{REPO}/spdx/{ns}",
        "creationInfo": {
            "created": deterministic_timestamp(version),
            "creators": ["Tool: SwiftOffice-generate-sbom-1.0"],
        },
        "packages": pkgs,
        "relationships": rels,
    }


def main() -> None:
    ap = argparse.ArgumentParser(description="Generate deterministic SwiftOffice SBOMs.")
    ap.add_argument("--version", required=True)
    ap.add_argument("--out-dir", default=None)
    ap.add_argument("--output", default=None)
    ap.add_argument("--package-swift", default="Package.swift")
    ap.add_argument("--binary", action="extend", nargs="+", default=[])
    args = ap.parse_args()

    if not args.out_dir and not args.output:
        ap.error("At least one of --out-dir or --output is required.")

    targets = parse_targets(pathlib.Path(args.package_swift))
    binaries = sorted(
        (pathlib.Path(b).name, sha256_file(pathlib.Path(b)))
        for b in args.binary
        if pathlib.Path(b).is_file()
    )
    cdx_json = json.dumps(build_cyclonedx(args.version, targets, binaries), indent=2, sort_keys=True) + "\n"
    spdx_json = json.dumps(build_spdx(args.version, targets, binaries), indent=2, sort_keys=True) + "\n"

    if args.out_dir:
        out_dir = pathlib.Path(args.out_dir)
        out_dir.mkdir(parents=True, exist_ok=True)
        (out_dir / f"swiftoffice-{args.version}.cdx.json").write_text(cdx_json, encoding="utf-8")
        (out_dir / f"swiftoffice-{args.version}.spdx.json").write_text(spdx_json, encoding="utf-8")

    if args.output:
        out_path = pathlib.Path(args.output)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        payload = spdx_json if out_path.name.endswith(".spdx.json") else cdx_json
        out_path.write_text(payload, encoding="utf-8")


if __name__ == "__main__":
    main()
