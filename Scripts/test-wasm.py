#!/usr/bin/env python3
"""test-wasm.py <build folder> [filter]: runs the tests that were built for WebAssembly in Wasmtime.

The build makes one program for each test target. They have no threads, so the programs run side by side. A trap ends a
program: then the last test that started is named, and the exit status is 1.
"""
import pathlib
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

folder = pathlib.Path(sys.argv[1]).resolve()
tests = pathlib.Path(__file__).resolve().parent.parent / "Tests"
targets = sorted(path.name for path in tests.glob("*Tests"))
programs = [path for path in sorted(folder.glob("*-test-runner*")) if path.is_file() and path.open("rb").read(4) == b"\0asm"]


def run(program):
    with tempfile.TemporaryDirectory() as scratch:
        # The tests find their files by the path of the source. Tests that start together would share their time limits.
        command = ["wasmtime", "run", "-W", "max-wasm-stack=16777216", "--dir", f"{scratch}::/tmp", "--dir", f"{tests}::{tests}"]
        done = subprocess.run(
            [*command, str(program), "--testing-library", "swift-testing", "--no-parallel", *(f"--filter={name}" for name in sys.argv[2:])],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace"
        )
    return program.name, done.returncode, re.sub(r"\x1b\[[0-9;]*m", "", done.stdout)


failed = [program.name.split("-")[0] for program in programs] != targets
if failed:
    print("There is not one program for each target:", *sorted(path.name for path in folder.iterdir()), sep="\n")
with ThreadPoolExecutor() as pool:
    for name, status, output in pool.map(run, programs):
        lines = output.splitlines()
        summary = [line for line in lines if "Test run with" in line]
        print(f"== {name}: status {status}", *summary)
        if status == 0 and summary:
            continue
        failed = True
        started = [line for line in lines if re.search(r"Test (?!run|case).* started", line)]
        problems = [line for line in lines if re.search(r"recorded an issue|failed after|↳|Fatal error|wasm trap|^ +\d+: ", line)]
        print(*problems[:200], *([] if summary else ["Last test: " + "".join(started[-1:]), *lines[-5:]]), sep="\n")
sys.exit(failed)
