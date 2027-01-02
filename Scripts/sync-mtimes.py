#!/usr/bin/env python3
"""Assign deterministic content-hashed mtimes to Swift package inputs.

GitHub Actions `actions/checkout` stamps every file with the current wall-clock time,
which causes SwiftPM/llbuild and Xcode to recompile unchanged files even after restoring
`.build` from cache. Setting each file's mtime from its SHA-256 digest preserves exact
`(size, mtime)` identity for unchanged files while guaranteeing a new mtime on any edit.
"""
from __future__ import annotations

import hashlib
import os
import pathlib
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
TARGETS = [
    ROOT / "Package.swift",
    ROOT / "Sources",
    ROOT / "Tests",
    ROOT / "Examples" / "Package.swift",
    ROOT / "Examples" / "Sources",
]
EPOCH_BASE = 1_700_000_000  # 2023-11-14T22:13:20Z
EPOCH_SPAN = 100_000_000    # ~3.17 years; whole seconds avoid filesystem sub-second rounding


def sync_file(path: pathlib.Path) -> None:
    digest = hashlib.sha256(path.read_bytes()).digest()
    ts = EPOCH_BASE + (int.from_bytes(digest[:4], "big") % EPOCH_SPAN)
    os.utime(path, (ts, ts))


def main() -> None:
    started = time.monotonic()
    count = 0
    for target in TARGETS:
        if target.is_file():
            sync_file(target)
            count += 1
        elif target.is_dir():
            for path in target.rglob("*"):
                if path.is_file() and ".build" not in path.parts:
                    sync_file(path)
                    count += 1
    elapsed = time.monotonic() - started
    print(f"Synced deterministic mtimes for {count} files in {elapsed:.2f}s")


if __name__ == "__main__":
    main()
