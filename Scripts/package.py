#!/usr/bin/env python3
"""package.py <folder> <file.tar.gz>: pack a folder so that the same contents always give the same bytes.

The time of the entries comes from SOURCE_DATE_EPOCH, or from the last commit.
"""
import gzip
import os
import subprocess
import sys
import tarfile
from pathlib import Path

folder, target = map(Path, sys.argv[1:])
epoch = int(os.environ.get("SOURCE_DATE_EPOCH") or subprocess.check_output(["git", "log", "-1", "--format=%ct"]))


def normalized(entry: tarfile.TarInfo) -> tarfile.TarInfo:
    entry.uid = entry.gid = 0
    entry.uname = entry.gname = ""
    entry.mtime = epoch
    # Windows has no permission to run a file, so the place of a file decides.
    entry.mode = 0o755 if entry.isdir() or entry.name.startswith("bin/") else 0o644
    return entry


target.parent.mkdir(parents=True, exist_ok=True)
with open(target, "wb") as raw, gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as packed:
    with tarfile.open(mode="w", fileobj=packed, format=tarfile.PAX_FORMAT) as archive:
        for path in sorted(folder.rglob("*")):
            archive.add(path, path.relative_to(folder).as_posix(), recursive=False, filter=normalized)
