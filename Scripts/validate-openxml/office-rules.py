#!/usr/bin/env python3
"""Checks rules that Office enforces and neither the schemas nor Microsoft's Open XML SDK know.

office-rules.py <file or folder>... prints one JSON object per file and fails if any file breaks a rule.
"""
import collections
import json
import posixpath
import re
import sys
import urllib.parse
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
S = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
P = "{http://schemas.openxmlformats.org/presentationml/2006/main}"
A = "{http://schemas.openxmlformats.org/drawingml/2006/main}"
R = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
WP = "{http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing}"
XDR = "{http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing}"
W14 = "{http://schemas.microsoft.com/office/word/2010/wordml}"
P14 = "{http://schemas.microsoft.com/office/powerpoint/2010/main}"
FALLBACK = "{http://schemas.openxmlformats.org/markup-compatibility/2006}Fallback"
STRICT = [
    ("http://purl.oclc.org/ooxml/officeDocument/relationships", "http://schemas.openxmlformats.org/officeDocument/2006/relationships"),
    ("http://purl.oclc.org/ooxml/drawingml/", "http://schemas.openxmlformats.org/drawingml/2006/"),
    ("http://purl.oclc.org/ooxml/wordprocessingml/main", "http://schemas.openxmlformats.org/wordprocessingml/2006/main"),
    ("http://purl.oclc.org/ooxml/spreadsheetml/main", "http://schemas.openxmlformats.org/spreadsheetml/2006/main"),
    ("http://purl.oclc.org/ooxml/presentationml/main", "http://schemas.openxmlformats.org/presentationml/2006/main"),
    ("http://purl.oclc.org/ooxml/officeDocument/", "http://schemas.openxmlformats.org/officeDocument/2006/"),
]
EXTENSIONS = {".docx", ".docm", ".dotx", ".dotm", ".xlsx", ".xlsm", ".xltx", ".xltm", ".pptx", ".pptm", ".potx", ".potm", ".ppsx", ".ppsm"}
# The end of the content type that Office expects behind a relationship type.
TYPES = {
    "styles": "styles+xml", "numbering": "numbering+xml", "footnotes": "footnotes+xml", "endnotes": "endnotes+xml", "header": "header+xml",
    "footer": "footer+xml", "settings": "settings+xml", "fontTable": "fontTable+xml", "theme": "theme+xml", "worksheet": "worksheet+xml",
    "sharedStrings": "sharedStrings+xml", "table": "table+xml", "drawing": "drawing+xml", "chart": "drawingml.chart+xml",
    "pivotTable": "pivotTable+xml", "pivotCacheDefinition": "pivotCacheDefinition+xml", "pivotCacheRecords": "pivotCacheRecords+xml",
    "calcChain": "calcChain+xml", "slide": "slide+xml", "slideLayout": "slideLayout+xml", "slideMaster": "slideMaster+xml",
    "notesSlide": "notesSlide+xml", "notesMaster": "notesMaster+xml", "presProps": "presProps+xml", "viewProps": "viewProps+xml",
    "tableStyles": "tableStyles+xml", "commentAuthors": "commentAuthors+xml", "vmlDrawing": "vmlDrawing", "image": "image/",
    "core-properties": "core-properties+xml", "extended-properties": "extended-properties+xml", "custom-properties": "custom-properties+xml",
}
# Excel repairs a file that stores one of the newer errors, such as #SPILL!, as the value of a cell.
ERRORS = {None, "#NULL!", "#DIV/0!", "#VALUE!", "#REF!", "#NAME?", "#NUM!", "#N/A", "#GETTING_DATA"}
CELL = re.compile(r"\$?([A-Z]{1,3})\$?([0-9]{1,7})$")
NAME = re.compile(r"[^\W\d][\w.?\\]*$|[_\\][\w.?\\]*$")
# Functions newer than Excel 2007 need the prefix in the file, or Excel shows #NAME?.
PREFIXED = re.compile(
    r"(?<![\w.])(IFNA|IFS|SWITCH|CONCAT|TEXTJOIN|MAXIFS|MINIFS|XLOOKUP|XMATCH|FILTER|SORT|SORTBY|UNIQUE|SEQUENCE|RANDARRAY|LET|LAMBDA|"
    r"STDEV\.S|STDEV\.P|VAR\.S|VAR\.P|BYROW|BYCOL|MAP|REDUCE|SCAN|MAKEARRAY|VSTACK|HSTACK|TAKE|DROP|TEXTSPLIT|TEXTBEFORE|TEXTAFTER)\(", re.I)


def column(letters):
    number = 0
    for letter in letters:
        number = number * 26 + ord(letter) - 64
    return number


def cell(reference):
    match = CELL.match(reference)
    if not match:
        return None
    place = int(match[2]), column(match[1])
    return place if 1 <= place[0] <= 1_048_576 and place[1] <= 16_384 else None


def area(reference):
    ends = [cell(end) for end in reference.split(":")]
    return (*ends[0], *ends[-1]) if len(ends) <= 2 and all(ends) else None


def overlaps(areas):
    """The first two areas that share a cell, found with a sweep over the rows."""
    active = []
    for current in sorted(areas):
        active = [other for other in active if other[2] >= current[0]]
        for other in active:
            if other[1] <= current[3] and other[3] >= current[1]:
                return other, current
        active.append(current)
    return None


def repeated(values):
    return [value for value, count in collections.Counter(values).items() if count > 1]


class Package:
    def __init__(self, path):
        self.found = []
        self.archive = zipfile.ZipFile(path)
        stored = [name for name in self.archive.namelist() if not name.endswith("/")]
        self.names = [urllib.parse.unquote(name) for name in stored]
        self.known = {urllib.parse.unquote(name).lower(): name for name in stored}
        for name in repeated([name.lower() for name in self.names]):
            self.add("part-twice", name)
        # Measured with Word and PowerPoint 16.112: no spelling of other characters opens, and a space only as %20.
        for raw, name in zip(stored, self.names):
            if not name.isascii() or " " in raw:
                self.add("part-name-not-ascii", name)
        self.trees = {}
        self.read_types()
        self.relations = {}
        for name in self.names:
            if name.endswith(".rels"):
                self.read_relations(name)

    def add(self, rule, detail):
        self.found.append((rule, str(detail)[:200]))

    def tree(self, name):
        if name not in self.trees:
            data = self.archive.read(self.known[name.lower()])
            for strict, transitional in STRICT:
                data = data.replace(strict.encode(), transitional.encode())
            self.trees[name] = ET.fromstring(data)
        return self.trees[name]

    def read_types(self):
        root = self.tree("[Content_Types].xml")
        self.defaults = {e.get("Extension", "").lower(): e.get("ContentType", "") for e in root if e.tag.endswith("}Default")}
        self.overrides = {urllib.parse.unquote(e.get("PartName", "")).lstrip("/").lower(): e.get("ContentType", "")
                          for e in root if e.tag.endswith("}Override")}
        entries = [(e.tag, (e.get("Extension") or e.get("PartName") or "").lower()) for e in root]
        for entry in repeated(entries):
            self.add("content-type-twice", entry[1])
        for part in self.overrides:
            if part not in self.known:
                self.add("content-type-without-part", part)
        for name in self.names:
            if name != "[Content_Types].xml" and not self.type(name):
                self.add("part-without-content-type", name)

    def type(self, name):
        return self.overrides.get(name.lower()) or self.defaults.get(name.rsplit(".", 1)[-1].lower(), "")

    def read_relations(self, name):
        folder, file = posixpath.split(name)
        source = posixpath.join(posixpath.dirname(folder), file[:-5]).lstrip("/")
        if source and source.lower() not in self.known:
            self.add("relationships-without-part", name)
        table = {}
        for relation in self.tree(name):
            key, target = relation.get("Id"), relation.get("Target", "")
            kind = relation.get("Type", "").rsplit("/", 1)[-1]
            if key in table:
                self.add("relationship-id-twice", f"{name} {key}")
            path = None
            if relation.get("TargetMode") != "External" and not target.startswith("#"):
                path = urllib.parse.unquote(target.split("#")[0])
                path = posixpath.normpath(posixpath.join("/", posixpath.dirname(source), path)).lstrip("/")
                if path.lower() not in self.known:
                    self.add("relationship-target-missing", f"{name} {target}")
                elif kind in TYPES and TYPES[kind] not in self.type(path) and not (kind == "drawing" and "drawingml" in self.type(path)):
                    self.add("relationship-content-type", f"{kind} -> {self.type(path)}")
            table[key] = (kind, path)
        self.relations[source.lower()] = table

    def targets(self, part, kind):
        found = [path for key, path in self.relations.get(part.lower(), {}).values() if key == kind]
        return [path for path in found if path and path.lower() in self.known]

    def parts(self, ending):
        return [name for name in self.names if self.type(name).endswith(ending)]

    def check(self):
        for name in self.names:
            if name.endswith((".xml", ".vml")) and name != "[Content_Types].xml":
                table = self.relations.get(name.lower(), {})
                for element in self.tree(name).iter():
                    for key, value in element.attrib.items():
                        if key.startswith(R) and value and value not in table:
                            self.add("relationship-id-missing", f"{name} {element.tag.split('}')[-1]} {value}")
        for name in self.parts("document.main+xml") + self.parts("template.main+xml") + self.parts("macroEnabled.main+xml"):
            root = self.tree(name)
            for tag, check in ((W + "document", Word), (S + "workbook", Excel), (P + "presentation", PowerPoint)):
                if root.tag == tag:
                    check(self, name)
        for name in self.parts("sheet.main+xml"):
            Excel(self, name)
        for name in self.parts("presentation.main+xml") + self.parts("slideshow.main+xml"):
            PowerPoint(self, name)
        played = {(path, kind) for table in self.relations.values() for kind, path in table.values() if kind in ("video", "audio") and path}
        for path in repeated([path for path, _ in played]):
            self.add("media-as-video-and-audio", path)
        return sorted(set(self.found))


def shown(element):
    """All elements that a current application reads: everything except the fallbacks for older ones."""
    yield element
    for child in element:
        if child.tag != FALLBACK:
            yield from shown(child)


LIMITED = [W + "text", W + "date", W + "dropDownList", W + "comboBox", W14 + "checkbox", W + "picture"]


def holds_bookmark(element):
    """Whether a bookmark has content in `element`. Its start and end may stand side by side, and a text box is its own story."""
    children = [] if element is None else list(element)
    for index, child in enumerate(children):
        if child.tag == W + "bookmarkStart":
            after = children[index + 1] if index + 1 < len(children) else None
            if after is None or after.tag != W + "bookmarkEnd" or after.get(W + "id") != child.get(W + "id"):
                return True
        elif child.tag != W + "txbxContent" and holds_bookmark(child):
            return True
    return False


class Word:
    def __init__(self, package, main):
        self.package = package
        self.numbers, self.notes = set(), {}
        for part in package.targets(main, "numbering"):
            root = package.tree(part)
            abstract = [e.get(W + "abstractNumId") for e in root.iter(W + "abstractNum")]
            numbers = [(e.get(W + "numId"), e.find(W + "abstractNumId")) for e in root.iter(W + "num")]
            self.numbers = {number for number, _ in numbers}
            for value in repeated(abstract) + repeated([number for number, _ in numbers]):
                package.add("numbering-id-twice", value)
            for number, link in numbers:
                if link is None or link.get(W + "val") not in abstract:
                    package.add("numbering-without-definition", number)
        for kind in ("footnote", "endnote", "comment"):
            ids = [e.get(W + "id") for part in package.targets(main, kind + "s") for e in package.tree(part).iter(W + kind)]
            self.notes[kind] = set(ids)
            for value in repeated(ids):
                package.add(kind + "-id-twice", value)
        for part in package.targets(main, "styles"):
            styles = [e.get(W + "styleId") for e in package.tree(part).iter(W + "style")]
            names = [e.find(W + "name").get(W + "val").lower() for e in package.tree(part).iter(W + "style") if e.find(W + "name") is not None]
            for value in repeated(styles) + repeated(names):
                package.add("style-twice", value)
        parts = [main] + [p for kind in ("header", "footer", "footnotes", "endnotes", "comments") for p in package.targets(main, kind)]
        drawings, bookmarks, controls, paragraphs = [], [], [], []
        self.references = []
        for part in dict.fromkeys(parts):
            elements = list(shown(package.tree(part)))
            drawings += [e.get("id") for e in elements if e.tag == WP + "docPr"]
            bookmarks += [e.get(W + "name", "") for e in elements if e.tag == W + "bookmarkStart"]
            controls += [e.find(W + "id").get(W + "val") for e in elements if e.tag == W + "sdtPr" and e.find(W + "id") is not None]
            paragraphs += [e.get(W14 + "paraId") for e in elements if e.tag == W + "p" and e.get(W14 + "paraId")]
            self.part(part, elements, main)
        for rule, values in (("drawing-id-twice", drawings), ("content-control-id-twice", controls), ("paragraph-id-twice", paragraphs),
                             ("bookmark-twice", [name.lower() for name in bookmarks])):
            for value in repeated(values):
                package.add(rule, value)
        # Measured in Word 16.112: a note with only text may lack its reference, one with a picture or a chart may not.
        for kind in ("footnote", "endnote"):
            for note in (e for part in package.targets(main, kind + "s") for e in package.tree(part).iter(W + kind)):
                if note.get(W + "type", "normal") == "normal" and f"{kind} {note.get(W + 'id')}" not in self.references:
                    if any(True for name in ("drawing", "pict", "object") for _ in note.iter(W + name)):
                        package.add("drawing-in-note-without-reference", f"{kind} {note.get(W + 'id')}")
        for value in repeated(self.references):
            package.add("referenced-twice", value)
        for name in bookmarks:
            if len(name) > 40:
                package.add("bookmark-too-long", name)

    def part(self, part, elements, main):
        add = self.package.add
        depth, starts, ends = 0, [], []
        for e in elements:
            tag = e.tag.rsplit("}", 1)[-1] if e.tag.startswith(W) else ""
            if tag in ("tc", "txbxContent", "comment") or (tag in ("footnote", "endnote", "hdr", "ftr")):
                content = [child for child in e if child.tag not in (W + "tcPr", W + "bookmarkEnd", W + "bookmarkStart", W + "commentRangeEnd")]
                if not content or content[-1].tag not in (W + "p", W + "sdt", W + "ins", W + "del", W + "customXml", W + "altChunk"):
                    add("text-does-not-end-with-paragraph", f"{part} {tag}")
                if tag not in ("tc", "hdr", "ftr") and any(box.tag == W + "txbxContent" for child in e for box in shown(child)):
                    add("text-box-in-story", f"{part} {tag}")
            # Measured in Word 16.112, which refuses the document: an item without text, a bookmark around content in a
            # control of these kinds (assumed for pictures), a picture control without a picture, a reference to a note or
            # comment that is missing, and two references to one.
            elif tag == "listItem" and not e.get(W + "displayText", e.get(W + "value")):
                add("list-item-without-text", part)
            elif tag == "sdt" and e.find(W + "sdtPr") is not None:
                kinds, content = [child.tag for child in e.find(W + "sdtPr")], e.find(W + "sdtContent")
                if any(kind in LIMITED for kind in kinds) and holds_bookmark(content):
                    add("bookmark-in-control", part)
                if W + "picture" in kinds and not any(
                    True for name in ("drawing", "pict", "object") for _ in (content if content is not None else e).iter(W + name)
                ):
                    add("picture-control-without-picture", part)
            elif tag == "tr" and not any(child.tag in (W + "tc", W + "sdt", W + "customXml", W + "ins", W + "del") for child in e):
                add("row-without-cell", part)
            elif tag == "tbl" and not any(child.tag in (W + "tr", W + "sdt", W + "customXml", W + "ins", W + "del") for child in e):
                add("table-without-row", part)
            elif tag == "numId" and e.get(W + "val") != "0" and e.get(W + "val") not in self.numbers:
                add("numbering-missing", f"{part} {e.get(W + 'val')}")
            elif tag in ("footnoteReference", "endnoteReference", "commentReference"):
                kind = tag[:-9]
                if e.get(W + "id") not in self.notes[kind]:
                    add(kind + "-missing", f"{part} {e.get(W + 'id')}")
                self.references.append(f"{kind} {e.get(W + 'id')}")
                if part != main and kind != "comment":
                    add("note-reference-outside-text", part)
            elif tag == "fldChar":
                depth += {"begin": 1, "end": -1}.get(e.get(W + "fldCharType"), 0)
                if depth < 0:
                    add("field-end-without-begin", part)
                    depth = 0
            elif tag == "del":
                if any(True for _ in e.iter(W + "t")):
                    add("plain-text-in-deletion", part)
            elif tag == "bookmarkStart":
                starts.append(e.get(W + "id"))
            elif tag == "bookmarkEnd":
                ends.append(e.get(W + "id"))
        if depth:
            add("field-not-closed", part)
        if set(starts) != set(ends) or repeated(starts):
            add("bookmark-pairs", part)


class Excel:
    def __init__(self, package, main):
        self.package = package
        root = package.tree(main)
        table = package.relations.get(main.lower(), {})
        sheets = root.findall(f"{S}sheets/{S}sheet")
        names = [e.get("name", "") for e in sheets]
        for name in names:
            if not 1 <= len(name.encode("utf-16-le")) // 2 <= 31 or re.search(r"[\[\]:*?/\\\x00-\x1f]", name) or name[0] == "'" or name[-1] == "'":
                package.add("sheet-name", name)
            if name.lower() == "history":
                package.add("sheet-name", name)
        for value in repeated([name.lower() for name in names]) + repeated([e.get("sheetId") for e in sheets]):
            package.add("sheet-twice", value)
        if sheets and all(e.get("state", "visible") != "visible" for e in sheets):
            package.add("no-visible-sheet", main)
        for view in root.iter(S + "workbookView"):
            active = int(view.get("activeTab", 0))
            if active >= len(sheets) or sheets[active].get("state", "visible") != "visible":
                package.add("active-sheet-hidden-or-missing", active)
        self.read_shared(main)
        self.table_names, self.table_ids = [], []
        self.defined = [((e.get("name") or "").lower(), e.get("localSheetId")) for e in root.iter(S + "definedName")]
        for e in root.iter(S + "definedName"):
            self.defined_name(e, len(sheets))
        for value in repeated(self.defined):
            package.add("defined-name-twice", value)
        for e in sheets:
            kind, path = table.get(e.get(R + "id"), (None, None))
            if kind == "worksheet" and path and path.lower() in package.known:
                self.sheet(path)
        for value in repeated(self.table_ids):
            package.add("table-id-twice", value)
        for value in repeated(self.table_names + [name for name, scope in self.defined if scope is None and not name.startswith("_xlnm.")]):
            package.add("table-name-twice", value)

    def read_shared(self, main):
        self.strings, self.formats, self.differences = [], 0, 0
        for part in self.package.targets(main, "sharedStrings"):
            self.strings = ["".join(t.text or "" for t in item.iter(S + "t")) for item in self.package.tree(part).iter(S + "si")]
        for part in self.package.targets(main, "styles"):
            root = self.package.tree(part)
            count = {name: len(root.find(S + name) if root.find(S + name) is not None else []) for name in
                     ("fonts", "fills", "borders", "cellStyleXfs", "cellXfs", "dxfs")}
            self.formats, self.differences = count["cellXfs"], count["dxfs"]
            custom = {e.get("numFmtId") for e in root.iter(S + "numFmt")}
            formats = [e.get("numFmtId") for e in root.findall(f"{S}numFmts/{S}numFmt")]
            for value in repeated(formats):
                self.package.add("number-format-twice", value)
            for e in root.findall(f"{S}cellXfs/{S}xf") + root.findall(f"{S}cellStyleXfs/{S}xf"):
                for key, group in (("fontId", "fonts"), ("fillId", "fills"), ("borderId", "borders"), ("xfId", "cellStyleXfs")):
                    if int(e.get(key, 0)) >= max(count[group], 1):
                        self.package.add("style-index", f"{key} {e.get(key)}")
                if int(e.get("numFmtId", 0)) >= 164 and e.get("numFmtId") not in custom:
                    self.package.add("number-format-missing", e.get("numFmtId"))
            names = [e.get("name", "").lower() for e in root.iter(S + "cellStyle")]
            for value in repeated(names):
                self.package.add("cell-style-twice", value)

    def defined_name(self, e, sheets):
        name, text = e.get("name") or "", e.text or ""
        plain = name[6:] if name.lower().startswith("_xlnm.") else name
        if not NAME.match(plain) or len(plain) > 255 or cell(plain.upper()) or re.fullmatch(r"(?i)r|c|r\d*c\d*|r\d+|c\d+", plain):
            self.package.add("defined-name", name)
        if not text:
            self.package.add("defined-name-empty", name)
        if e.get("localSheetId") and int(e.get("localSheetId")) >= sheets:
            self.package.add("defined-name-sheet", name)
        self.formula(text, f"name {name}")

    def formula(self, text, place, limit=8192):
        add = self.package.add
        if len(text) > limit:
            add("formula-too-long", f"{place} {len(text)}")
        if text.startswith("="):
            add("formula-starts-with-equals", f"{place} {text}")
        texts = re.findall(r'"((?:[^"]|"")*)"', text)
        if any(len(part.replace('""', '"')) > 255 for part in texts):
            add("formula-text-too-long", place)
        plain = re.sub(r"'(?:[^']|'')*'", "'s'", re.sub(r'"(?:[^"]|"")*"', '""', text))
        plain = re.sub(r"\[(?:'.|[^\[\]']|\[(?:'.|[^\[\]'])*\])*\]", "[]", plain)
        if plain.count("(") != plain.count(")") or plain.count("{") != plain.count("}") or plain.count('"') % 2:
            add("formula-unbalanced", f"{place} {text}")
        if "@" in plain or re.search(r"[A-Z0-9)]#", re.sub(r"#(REF|N/A|NAME|DIV/0|VALUE|NUM|NULL)[!?]?", "", plain)):
            add("formula-operator-of-the-screen", f"{place} {text}")
        match = PREFIXED.search(plain)
        if match:
            add("formula-prefix-missing", f"{place} {text}")

    def sheet(self, part):
        add, root = self.package.add, self.package.tree(part)
        cells, last_row, texts = set(), 0, {}
        for row in root.findall(f"{S}sheetData/{S}row"):
            number = int(row.get("r", last_row + 1))
            if number <= last_row or number > 1_048_576:
                add("row-order", f"{part} {number}")
            last_row, last_column = number, 0
            if float(row.get("ht", 0)) > 409.5:
                add("row-height", f"{part} {number}")
            if int(row.get("s", 0)) >= max(self.formats, 1):
                add("style-index", f"{part} row {number}")
            for c in row.findall(S + "c"):
                place = cell(c.get("r")) if c.get("r") else (number, last_column + 1)
                if not place or place[0] != number or place[1] <= last_column:
                    add("cell-order", f"{part} {c.get('r')}")
                    continue
                last_column = place[1]
                cells.add(place)
                texts[place] = self.cell(part, c)
        last = 0
        for e in root.findall(f"{S}cols/{S}col"):
            first, end = int(e.get("min")), int(e.get("max"))
            if first <= last or end < first or end > 16_384 or float(e.get("width", 0)) > 255 or int(e.get("style", 0)) >= max(self.formats, 1):
                add("column", f"{part} {first}:{end} {e.get('width')}")
            last = end
        merged = [area(e.get("ref", "")) for e in root.iter(S + "mergeCell")]
        if None in merged or any(a[:2] == a[2:] or a[0] > a[2] or a[1] > a[3] for a in merged if a):
            add("merge", f"{part} {[e.get('ref') for e in root.iter(S + 'mergeCell')][:3]}")
        tables = self.tables(part, root, texts)
        pair = overlaps([a for a in merged if a] + tables)
        if pair:
            add("merges-or-tables-overlap", f"{part} {pair}")
        self.rules(part, root)
        self.drawings(part)

    def cell(self, part, c):
        add, kind, value, formula = self.package.add, c.get("t", "n"), c.find(S + "v"), c.find(S + "f")
        place, text = f"{part} {c.get('r')}", value.text if value is not None else None
        if int(c.get("s", 0)) >= max(self.formats, 1):
            add("style-index", place)
        if formula is not None:
            self.formula(formula.text or "", place)
        if kind == "s":
            if not (text or "").strip().isdigit() or int(text) >= len(self.strings):
                add("shared-string-index", f"{place} {text}")
                return None
            text = self.strings[int(text)]
        elif kind == "inlineStr":
            text = "".join(t.text or "" for t in c.iter(S + "t"))
        elif kind == "b" and text not in ("0", "1", None):
            add("cell-value", f"{place} {text}")
        elif kind == "e" and text not in ERRORS:
            add("cell-value", f"{place} {text}")
        elif kind == "n" and text is not None:
            try:
                if not abs(float(text)) < 1e308:
                    raise ValueError
            except ValueError:
                add("cell-value", f"{place} {text}")
        plain = re.sub(r"_x[0-9A-Fa-f]{4}_", "x", text or "")
        if len(plain.encode("utf-16-le")) // 2 > 32_767:
            add("cell-text-too-long", place)
        return text

    def tables(self, part, root, texts):
        add, places = self.package.add, []
        for name in self.package.targets(part, "table"):
            table = self.package.tree(name)
            title = table.get("displayName", "")
            self.table_names.append(title.lower())
            self.table_ids.append(table.get("id"))
            if not NAME.match(title) or len(title) > 255 or cell(title.upper()) or re.fullmatch(r"(?i)r|c|r\d*c\d*|r\d+|c\d+", title):
                add("table-name", title)
            place = area(table.get("ref", ""))
            if not place:
                add("table-range", table.get("ref"))
                continue
            places.append(place)
            columns = [e.get("name", "") for e in table.iter(S + "tableColumn")]
            header, totals = int(table.get("headerRowCount", 1)), int(table.get("totalsRowCount", 0))
            if len(columns) != place[3] - place[1] + 1:
                add("table-column-count", title)
            if place[2] - place[0] + 1 < header + totals + 1:
                add("table-without-data-row", title)
            for value in repeated([column.lower() for column in columns]) + repeated([e.get("id") for e in table.iter(S + "tableColumn")]):
                add("table-column-twice", f"{title} {value}")
            for index, name in enumerate(columns):
                shown_name = texts.get((place[0], place[1] + index))
                if not name or len(re.sub(r"_x[0-9A-Fa-f]{4}_", "x", name)) > 255:
                    add("table-column-name", f"{title} {name}")
                elif header and self.unescaped(shown_name) != self.unescaped(name):
                    add("table-header-differs", f"{title} {name!r} {shown_name!r}")
            for e in table.iter():
                for key in ("dataDxfId", "headerRowDxfId", "totalsRowDxfId", "headerRowBorderDxfId", "tableBorderDxfId", "dxfId"):
                    if e.get(key) and int(e.get(key)) >= self.differences:
                        add("dxf-index", f"{title} {e.get(key)}")
                if e.tag in (S + "calculatedColumnFormula", S + "totalsRowFormula"):
                    self.formula(e.text or "", f"table {title}")
        parts = len(root.findall(f"{S}tableParts/{S}tablePart"))
        if parts != len(places) and parts != len(self.package.targets(part, "table")):
            add("table-part-count", part)
        return places

    @staticmethod
    def unescaped(text):
        text = re.sub(r"_x([0-9A-Fa-f]{4})_", lambda match: chr(int(match[1], 16)), text or "")
        return text.replace("\r\n", "\n").replace("\r", "\n")

    def rules(self, part, root):
        add = self.package.add
        for e in root.iter(S + "cfRule"):
            if int(e.get("priority", 1)) < 1:
                add("rule-priority", f"{part} {e.get('priority')}")
            if e.get("dxfId") and int(e.get("dxfId")) >= self.differences:
                add("dxf-index", f"{part} {e.get('dxfId')}")
            for formula in e.findall(S + "formula"):
                self.formula(formula.text or "", f"{part} rule")
        for e in root.iter(S + "dataValidation"):
            for key, limit in (("promptTitle", 32), ("errorTitle", 32), ("prompt", 255), ("error", 255)):
                if len(re.sub(r"_x[0-9A-Fa-f]{4}_", "x", e.get(key, ""))) > limit:
                    add("validation-text-too-long", f"{part} {key}")
            for formula in list(e):
                self.formula(formula.text or "", f"{part} validation", limit=8192)
            first = e.find(S + "formula1")
            if e.get("type") == "list" and first is not None and (first.text or "").startswith('"') and len(first.text) > 257:
                add("validation-list-too-long", part)
        for e in root.iter():
            if e.tag in (S + "conditionalFormatting", S + "dataValidation"):
                if not e.get("sqref") or not all(area(reference) for reference in e.get("sqref").split()):
                    add("range", f"{part} {e.get('sqref')}")
            elif e.tag == S + "hyperlink":
                if not area(e.get("ref", "")):
                    add("range", f"{part} {e.get('ref')}")
            elif e.tag == S + "autoFilter" and not area(e.get("ref", "")):
                add("range", f"{part} {e.get('ref')}")
        links = [e.get("ref") for e in root.iter(S + "hyperlink")]
        for value in repeated(links):
            add("link-twice", f"{part} {value}")

    def drawings(self, part):
        add = self.package.add
        for name in self.package.targets(part, "drawing"):
            ids = [e.get("id") for e in shown(self.package.tree(name)) if e.tag == XDR + "cNvPr"]
            for value in repeated(ids):
                add("drawing-id-twice", f"{name} {value}")
        for name in self.package.targets(part, "comments"):
            root = self.package.tree(name)
            authors = len(list(root.iter(S + "author")))
            for e in root.iter(S + "comment"):
                if not cell(e.get("ref", "")) or int(e.get("authorId", 0)) >= authors:
                    add("cell-comment", f"{name} {e.get('ref')} {e.get('authorId')}")
                if len("".join(t.text or "" for t in e.iter(S + "t"))) > 32_767:
                    add("cell-text-too-long", f"{name} {e.get('ref')}")
            for value in repeated([e.get("ref") for e in root.iter(S + "comment")]):
                add("cell-comment-twice", f"{name} {value}")


class PowerPoint:
    def __init__(self, package, main):
        root = package.tree(main)
        table = package.relations.get(main.lower(), {})
        slides = [int(e.get("id")) for e in root.iter(P + "sldId")]
        if repeated(slides) or any(not 256 <= value < 2**31 for value in slides):
            package.add("slide-id", slides)
        masters = [int(e.get("id", 2**31)) for e in root.iter(P + "sldMasterId")]
        for _, path in table.values():
            if path and "slideMaster+xml" in package.type(path):
                masters += [int(e.get("id", 2**31)) for e in package.tree(path).iter(P + "sldLayoutId")]
        if repeated(masters) or any(not 2**31 <= value < 2**32 for value in masters):
            package.add("master-or-layout-id", repeated(masters) or masters)
        listed = [e.get("id") for e in root.iter(P14 + "sldId")]
        if repeated(listed) or not {int(value) for value in listed} <= set(slides):
            package.add("section-slides", listed)
        for value in repeated([e.get("id") for e in root.iter(P14 + "section")]):
            package.add("section-id-twice", value)
        for size in root.iter(P + "sldSz"):
            if not all(914_400 <= int(size.get(key)) <= 51_206_400 for key in ("cx", "cy")):
                package.add("slide-size", size.attrib)
        for ending in ("slide+xml", "slideLayout+xml", "slideMaster+xml", "notesSlide+xml", "notesMaster+xml"):
            for part in package.parts(ending):
                self.part(package, part)
        for part in package.parts("slide+xml"):
            if len(package.targets(part, "slideLayout")) != 1:
                package.add("slide-layout-count", part)

    @staticmethod
    def part(package, part):
        elements = list(shown(package.tree(part)))
        for value in repeated([e.get("id") for e in elements if e.tag == P + "cNvPr"]):
            package.add("shape-id-twice", f"{part} {value}")
        for e in elements:
            if e.tag == A + "tbl":
                columns = len(e.findall(f"{A}tblGrid/{A}gridCol"))
                rows = e.findall(A + "tr")
                if not columns or not rows or any(len(row.findall(A + "tc")) != columns for row in rows):
                    package.add("table-grid", part)
            elif e.tag in (A + "hlinkClick", A + "hlinkHover") and not e.get(R + "id") and not e.get("action"):
                package.add("link-without-target", part)
            elif e.tag == A + "gsLst" and len(e) < 2:
                package.add("gradient-stops", part)


def check(path):
    try:
        return Package(path).check()
    except (zipfile.BadZipFile, ET.ParseError, KeyError, ValueError, TypeError, AttributeError, RecursionError, NotImplementedError) as error:
        return [("unreadable", f"{type(error).__name__}: {error}")]


def main():
    files = []
    for argument in map(Path, sys.argv[1:]):
        files += sorted(p for p in argument.rglob("*") if p.suffix.lower() in EXTENSIONS) if argument.is_dir() else [argument]
    if not files:
        sys.exit("usage: office-rules.py <file or folder>...   (no Office file found)")
    broken = 0
    for path in files:
        errors = [{"id": rule, "text": text} for rule, text in check(path)]
        broken += bool(errors)
        print(json.dumps({"file": str(path), "errors": errors}, ensure_ascii=False))
    print(f"{len(files)} files, {broken} with errors", file=sys.stderr)
    return 1 if broken else 0


if __name__ == "__main__":
    sys.exit(main())
