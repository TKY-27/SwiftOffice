#!/usr/bin/env python3
"""package.py <folder> <file.tar.gz>: pack the built files, the C header and the licenses into a release archive.

The same contents always give the same tar file. The gzip bytes also agree between versions of Python, as long as
they use the same zlib. The time of the entries comes from SOURCE_DATE_EPOCH, or from the last commit.
"""
import gzip
import os
import subprocess
import sys
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SHARED = {
    "include/swiftoffice.h": "Sources/SwiftOfficeC/include/swiftoffice.h",
    "LICENSE": "LICENSE",
    "THIRD_PARTY_NOTICES.md": "THIRD_PARTY_NOTICES.md",
    "SWIFT_RUNTIME_LICENSES.txt": "Scripts/SWIFT_RUNTIME_LICENSES.txt",
}

folder, target = map(Path, sys.argv[1:])
epoch = int(os.environ.get("SOURCE_DATE_EPOCH") or subprocess.check_output(["git", "log", "-1", "--format=%ct"]))


def normalized(entry: tarfile.TarInfo) -> tarfile.TarInfo:
    entry.uid = entry.gid = 0
    entry.uname = entry.gname = ""
    entry.mtime = epoch
    # Windows has no permission to run a file, so the place of a file decides.
    entry.mode = 0o755 if entry.name.startswith("bin/") else 0o644
    return entry


files = {name: ROOT / source for name, source in SHARED.items()}
files.update((path.relative_to(folder).as_posix(), path) for path in folder.rglob("*") if path.is_file())
target.parent.mkdir(parents=True, exist_ok=True)
# The default compression level depends on the version of Python.
with open(target, "wb") as raw, gzip.GzipFile(filename="", mode="wb", compresslevel=9, fileobj=raw, mtime=0) as packed:
    with tarfile.open(mode="w", fileobj=packed, format=tarfile.PAX_FORMAT) as archive:
        for name in sorted(files):
            archive.add(files[name], name, recursive=False, filter=normalized)
