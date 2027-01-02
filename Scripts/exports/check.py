"""Check a release library against the C header."""
from pathlib import Path
import re
import subprocess
import sys

header = Path(__file__).resolve().parents[2] / "Sources/SwiftOfficeC/include/swiftoffice.h"
source = re.sub(r"/\*.*?\*/", "", header.read_text(), flags=re.S)
expected = set(re.findall(r"\b(swiftoffice_\w+)\s*\(", source)) | {"napi_register_module_v1"}
library = sys.argv[1]


def check(arch, actual):
    if expected != actual:
        sys.exit(f"{arch} exports differ. Missing {sorted(expected - actual)}, extra {sorted(actual - expected)}")
    print(f"{arch} verified {len(expected) - 1} C exports and the Node-API entry point")


if library.lower().endswith(".dll"):
    symbols = subprocess.check_output(["llvm-readobj", "--coff-exports", library], text=True)
    # Windows also exports Swift symbols outside the C and Node-API namespaces.
    check("Windows", set(re.findall(r"^\s*Name: ((?:swiftoffice_|napi_)\S+)", symbols, re.M)))
elif sys.platform == "darwin":
    for arch in subprocess.check_output(["lipo", "-archs", library], text=True).split():
        names = subprocess.check_output(["nm", "-arch", arch, "-gjU", library], text=True)
        check(arch, {name.removeprefix("_") for name in names.splitlines()})
else:
    symbols = subprocess.check_output(["nm", "-D", "--defined-only", library], text=True)
    check("Linux", {line.split()[-1] for line in symbols.splitlines() if line.strip()})
