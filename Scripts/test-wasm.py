#!/usr/bin/env python3
"""test-wasm.py <build folder> [filter...]: runs the tests that were built for WebAssembly in Wasmtime.

Builds of the tests for WASI have no threads, so each filter gets a process of its own. A trap ends the process: then the
last test that started is named, and the exit status is 1.
"""
import pathlib
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

FILTERS = ["SwiftDOCXTests", "SwiftOfficeTests", "SwiftPPTXTests", "SwiftXLSXTests"]
folder = pathlib.Path(sys.argv[1]).resolve()
module = next(path for name in ("*.wasm", "*.xctest") for path in sorted(folder.glob("*PackageTests" + name[1:])))


def run(name):
    with tempfile.TemporaryDirectory() as scratch:
        # Resources are found by the path that the build wrote down.
        command = ["wasmtime", "run", "-W", "max-wasm-stack=16777216", "--dir", f"{scratch}::/tmp", "--dir", f"{folder}::{folder}"]
        done = subprocess.run(
            [*command, str(module), "--testing-library", "swift-testing", "--filter", name],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace"
        )
    return name, done.returncode, re.sub(r"\x1b\[[0-9;]*m", "", done.stdout)


failed = False
with ThreadPoolExecutor() as pool:
    for name, status, output in pool.map(run, sys.argv[2:] or FILTERS):
        lines = output.splitlines()
        summary = [line for line in lines if "Test run with" in line]
        print(f"== {name}: status {status}", *summary)
        if status == 0 and summary:
            continue
        failed = True
        started = [line for line in lines if re.search(r"Test (?!run|case).* started", line)]
        problems = [line for line in lines if re.search(r"recorded an issue|failed after|↳|Fatal error|wasm trap|^ +\d+: ", line)]
        print(*problems[:200], *([] if summary else ["Last test: " + "".join(started[-1:])] + lines[-15:]), sep="\n")
sys.exit(failed)
