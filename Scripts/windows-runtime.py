#!/usr/bin/env python3
"""windows-runtime.py <folder>: copy the DLLs of Swift that the programs in a folder load into the same folder.

Every DLL must then be in the folder, belong to Windows, or belong to the Visual C++ runtime, which users install.
"""
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

VISUAL_CPP = re.compile(r"(vcruntime|msvcp)140(_\w+)?\.dll")
# Names that Windows maps to its own DLLs. There are no files for most of them.
API_SET = re.compile(r"(api|ext)-ms-win-.*\.dll")

folder = Path(sys.argv[1])
system = Path(os.environ["SystemRoot"], "System32")
swift_core = shutil.which("swiftCore.dll")
if not swift_core:
    sys.exit("The Swift runtime is not on PATH")
# The toolchain has copies of some DLLs. Prefer the ones made for programs.
search = [Path(swift_core).parent, *map(Path, filter(None, os.environ["PATH"].split(os.pathsep)))]

visual_cpp = set()
waiting = [path for path in folder.iterdir() if path.suffix.lower() in (".exe", ".dll")]
while waiting:
    program = waiting.pop()
    imports = subprocess.check_output(["objdump", "-p", program], text=True, errors="replace")
    names = re.findall(r"DLL Name: (\S+)", imports)
    if not names:
        sys.exit(f"objdump finds no imports in {program}")
    for name in names:
        if VISUAL_CPP.fullmatch(name.lower()):
            visual_cpp.add(name.lower())
        elif not (API_SET.fullmatch(name.lower()) or (folder / name).is_file() or (system / name).is_file()):
            source = next((place / name for place in search if (place / name).is_file()), None)
            if source is None:
                sys.exit(f"{program} needs {name}, which is not on PATH")
            print(f"{name} from {source.parent}")
            waiting.append(Path(shutil.copy(source, folder)))
print("Users need the Visual C++ runtime:", *sorted(visual_cpp))
