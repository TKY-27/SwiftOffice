#!/usr/bin/env python3
"""Check trusted, macro-free Office fixtures on a dedicated macOS desktop.

Requires Microsoft Office and Automation and Accessibility access for the
calling terminal. Leave the selected app idle with no documents open. The
script uses background opens, never activates or quits Office, and works on
uniquely named temporary copies. Do not use it to open untrusted files.

validate emits one JSON object per input. "repaired" means Office displayed
a repair notice or marked the opened copy as repaired. A blocked open,
timeout or automation failure is "refused" with a reason. Exit status is
nonzero unless every file opened cleanly.

excel-recalc returns the name, absolute used range and raw Value2 values of
each worksheet. Dates are Excel serial numbers and empty cells are null.
Office calculates in memory. No changes are saved.
"""

import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
import xml.etree.ElementTree as ET
import zipfile

APPS = {
    "word": ("Microsoft Word", "document", ".docx"),
    "excel": ("Microsoft Excel", "workbook", ".xlsx"),
    "powerpoint": ("Microsoft PowerPoint", "presentation", ".pptx"),
}
REPAIR = re.compile(r"repair|recover|unreadable|修復|回復|復元|読み取れない", re.I)


def check_package(path):
    """Skip active content and external data sources before invoking Office."""
    with zipfile.ZipFile(path) as package:
        for name in package.namelist():
            if re.search(r"externalLinks?/|connections\.xml|vbaProject|queryTables?/|activeX/|macrosheets?/", name, re.I):
                raise ValueError(f"active content or external data in {name}")
            if name == "[Content_Types].xml":
                for entry in ET.fromstring(package.read(name)):
                    if re.search(r"macroEnabled|vbaProject|activeX", entry.get("ContentType", ""), re.I):
                        raise ValueError("active Office content type")
            if name.lower().endswith(".rels"):
                for rel in ET.fromstring(package.read(name)):
                    if rel.get("TargetMode", "").lower() == "external" and not rel.get("Type", "").endswith("/hyperlink"):
                        raise ValueError(f"external relationship in {name}")


def run(command, timeout):
    result = subprocess.run(command, capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or f"{command[0]} failed")
    return result.stdout.strip()


def ask(script, *args, timeout=4):
    return run(["osascript", "-e", script, *args], timeout)


# Never send keystrokes or press a default button. Only dismiss a prompt
# tied to this copy. Ignore ordinary document windows and their controls.
DIALOGS = """
on run argv
    set appName to item 1 of argv
    set token to item 2 of argv
    tell application "System Events"
        if not (exists application process appName) then return "launching"
    end tell
    tell application "System Events" to tell application process appName
        set titles to name of every window
        repeat with w in windows
            set winRef to contents of w
            set panels to sheets of winRef
            if subrole of winRef is in {"AXDialog", "AXSystemDialog"} then set panels to {winRef}
            repeat with panel in panels
                set panelRef to contents of panel
                set msg to (name of winRef as text) & " "
                try
                    repeat with child in (entire contents of panelRef)
                        try
                            set childRef to contents of child
                            if role of childRef is "AXStaticText" then set msg to msg & (value of childRef as text) & " "
                        end try
                    end repeat
                end try
                if msg contains token then
                    repeat with labelText in {"Cancel", "No", "Close", "キャンセル", "いいえ", "閉じる", "OK"}
                        if exists button (contents of labelText) of panelRef then
                            click button (contents of labelText) of panelRef
                            return "dismissed " & msg
                        end if
                    end repeat
                end if
                return "blocked " & msg
            end repeat
        end repeat
        repeat with t in titles
            if t contains token then return "title " & t
        end repeat
    end tell
    return "clear"
end run
"""

# AppleScript's printed list syntax loses precision and confuses embedded
# commas with cell boundaries. Pass native values directly to Foundation.
RECALC = """
use framework "Foundation"
use scripting additions
on run argv
    set bookName to item 1 of argv
    set results to {}
    tell application "Microsoft Excel"
        if (count of workbooks) is not 1 then error "Excel is no longer idle"
        if not (exists workbook bookName) then error "The temporary workbook is no longer open"
        set targetBook to workbook bookName
        calculate full rebuild
        repeat with ws in worksheets of targetBook
            set cellBlock to used range of ws
            set rangeAddress to (get address cellBlock)
            set rawValues to value2 of cellBlock
            if class of rawValues is not list then set rawValues to {{rawValues}}
            set end of results to {name of ws, rangeAddress, rawValues}
        end repeat
    end tell
    set payload to current application's NSJSONSerialization's dataWithJSONObject:results options:0 |error|:(missing value)
    if payload is missing value then error "Excel returned a value that JSON cannot represent"
    return (current application's NSString's alloc()'s initWithData:payload encoding:4) as text
end run
"""


def inspect_copy(app, kind, path, recalc):
    token = path.stem
    count = f'if application "{app}" is running then tell application "{app}" to return count of {kind}s\nreturn 0'
    # Office may add a repair suffix to the displayed name. Never infer
    # ownership from the active window or from a change in document count.
    owned = f"""
    on run argv
        if not (application "{app}" is running) then return ""
        tell application "{app}"
            repeat with doc in (get every {kind})
                set docName to name of doc
                if docName contains (item 1 of argv) or (full name of doc) contains (item 1 of argv) then
                    if item 2 of argv is "close" then close doc saving no
                    return docName
                end if
            end repeat
        end tell
        return ""
    end run
    """
    if ask(f'return application "{app}" is running') == "true":
        if ask(count, timeout=15) != "0" or ask(DIALOGS, app, token) != "clear":
            raise RuntimeError("Office already has a document or dialog open")
    if ask('tell application "System Events" to return UI elements enabled') != "true":
        raise RuntimeError("Accessibility access is required to check Office dialogs")

    repaired = False
    try:
        run(["open", "-g", "-a", app, str(path)], 10)
        deadline = time.monotonic() + 30
        opened = ""
        while time.monotonic() < deadline:
            time.sleep(0.3)
            status = ask(DIALOGS, app, token)
            if status == "launching":
                continue
            if status.startswith("blocked"):
                raise RuntimeError("unrecognized Office dialog")
            repaired |= bool(REPAIR.search(status))
            if status.startswith("dismissed"):
                if not repaired:
                    raise RuntimeError("Office refused the file")
                continue
            try:
                found = ask(owned, token, "find", timeout=2)
            except subprocess.TimeoutExpired:
                continue  # A modal dialog can block Apple events.
            if found and found == opened:
                repaired |= found != path.name
                result = {"verdict": "repaired" if repaired else "ok"}
                if recalc:
                    rows = json.loads(ask(RECALC, found, timeout=90))
                    result["sheets"] = [dict(name=name, range=ref, values=values) for name, ref, values in rows]
                return result
            opened = found
        raise RuntimeError("Office did not open the copy within 30 seconds")
    finally:
        # Never address the active document. A timeout can occur after the
        # open request reached the application but before it answered.
        ask(owned, token, "close", timeout=10)
        if ask(count) != "0":
            raise RuntimeError("Unexpected document remains open. Check Office before continuing")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    validate = commands.add_parser("validate", help="open and check one or more files")
    validate.add_argument("app", choices=APPS)
    validate.add_argument("files", type=Path, nargs="+")
    recalc = commands.add_parser("excel-recalc", help="calculate an .xlsx file and read each sheet")
    recalc.set_defaults(app="excel")
    recalc.add_argument("files", type=Path, nargs=1, metavar="file.xlsx")
    args = parser.parse_args()
    app, kind, suffix = APPS[args.app]
    failed = False
    for source in args.files:
        try:
            if source.suffix.lower() != suffix:
                raise ValueError(f"expected a {suffix} file")
            with tempfile.TemporaryDirectory(prefix="office-oracle-") as directory:
                path = Path(directory) / (uuid.uuid4().hex + suffix)
                shutil.copy2(source, path)
                check_package(path)
                if sys.platform != "darwin":
                    raise RuntimeError("live Microsoft Office requires macOS")
                result = inspect_copy(app, kind, path, args.command == "excel-recalc")
        except subprocess.TimeoutExpired:
            result = {"verdict": "refused", "reason": "Office automation timed out, check for a pending dialog"}
        except (OSError, RuntimeError, ValueError, ET.ParseError, zipfile.BadZipFile) as exc:
            result = {"verdict": "refused", "reason": str(exc)}
        print(json.dumps({"file": str(source), **result}, ensure_ascii=False), flush=True)
        failed |= result["verdict"] != "ok"
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
