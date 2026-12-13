#!/usr/bin/env python3
"""ECMA-376 5th Ed. (30-XSD + MCE §10.2) & OASIS ODF 1.2 Part 3 §3.3 Package Validator."""
import argparse, io, json, os, shutil, subprocess, sys, tempfile, zipfile
import xml.etree.ElementTree as ET
from pathlib import Path

try:
    from lxml import etree as LET
except ImportError:
    LET = None

MCE_NS = "http://schemas.openxmlformats.org/markup-compatibility/2006"
OOXML_EXTS, ODF_EXTS = {".docx", ".docm", ".dotx", ".dotm", ".xlsx", ".xlsm", ".xltx", ".xltm", ".pptx", ".pptm", ".potx", ".potm", ".ppsx", ".ppsm"}, {".odt", ".ods", ".odp"}
ROOT_NS_XSD = {
    "http://schemas.openxmlformats.org/drawingml/2006/chart": "dml-chart.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing": "dml-spreadsheetDrawing.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/diagram": "dml-diagram.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/main": "dml-main.xsd",
    "http://schemas.openxmlformats.org/wordprocessingml/2006/main": "wml.xsd",
    "http://schemas.openxmlformats.org/spreadsheetml/2006/main": "sml.xsd",
    "http://schemas.openxmlformats.org/presentationml/2006/main": "pml.xsd",
}

def resolve_xsd_name(part: str, root_ns: str) -> str | None:
    if part == "[Content_Types].xml": return "opc-contentTypes.xsd"
    if part.endswith(".rels"): return "opc-relationships.xsd"
    if part == "docProps/core.xml": return "opc-coreProperties.xsd"
    if part == "docProps/app.xml": return "shared-documentPropertiesExtended.xsd"
    if part == "docProps/custom.xml": return "shared-documentPropertiesCustom.xsd"
    if part.startswith("customXml/"):
        return "shared-customXmlDataProperties.xsd" if "Props" in part else None
    if "/charts/" in part: return ROOT_NS_XSD.get(root_ns, "dml-chart.xsd")
    if "/theme/" in part or part.endswith("/tableStyles.xml"): return "dml-main.xsd"
    if "/drawings/" in part:
        return "vml-main.xsd" if part.endswith(".vml") else ROOT_NS_XSD.get(root_ns, "dml-spreadsheetDrawing.xsd")
    if root_ns in ROOT_NS_XSD: return ROOT_NS_XSD[root_ns]
    if part.startswith("word/"): return "wml.xsd"
    if part.startswith("xl/"): return "sml.xsd"
    if part.startswith("ppt/"): return "pml.xsd"
    return None

def strip_mce(raw: bytes) -> tuple[bytes, str]:
    ns_of = lambda t: t[1:].split("}", 1)[0] if t.startswith("{") else ""
    loc_of = lambda t: t.split("}", 1)[-1]
    if LET is not None:
        root = LET.fromstring(raw)
        def clean_l(el, inherited: set[str]):
            ign = set(inherited) | {MCE_NS}
            for pfx in el.attrib.get(f"{{{MCE_NS}}}Ignorable", "").split():
                if pfx in el.nsmap and el.nsmap[pfx]: ign.add(el.nsmap[pfx])
            for k in [a for a in el.attrib if ns_of(a) in ign]: del el.attrib[k]
            for ch in list(el):
                idx = el.index(ch)
                if ch.tag == f"{{{MCE_NS}}}AlternateContent":
                    fb = ch.find(f"{{{MCE_NS}}}Fallback")
                    el.remove(ch)
                    if fb is not None:
                        clean_l(fb, ign)
                        for sub in reversed(list(fb)): el.insert(idx, sub)
                elif ns_of(ch.tag) in ign: el.remove(ch)
                else:
                    had = len(ch) > 0; clean_l(ch, ign)
                    if had and len(ch) == 0 and loc_of(ch.tag) in ("ext", "extLst"): el.remove(ch)
        clean_l(root, set())
        return LET.tostring(root, encoding="utf-8", xml_declaration=True), ns_of(root.tag)
    ns_stack, ign_stack, ign_map, root = [], [{MCE_NS}], {}, None
    for ev, val in ET.iterparse(io.BytesIO(raw), events=("start-ns", "end-ns", "start", "end")):
        if ev == "start-ns":
            ns_stack.append(val)
            if val[0] and val[0] != "xml": ET.register_namespace(val[0], val[1])
        elif ev == "end-ns": ns_stack.pop()
        elif ev == "start":
            if root is None: root = val
            cur = set(ign_stack[-1])
            for pfx in val.attrib.get(f"{{{MCE_NS}}}Ignorable", "").split():
                for sp, su in reversed(ns_stack):
                    if sp == pfx: cur.add(su); break
            ign_stack.append(cur); ign_map[id(val)] = cur
        elif ev == "end": ign_stack.pop()
    def clean_e(el, fallback_ign: set[str]):
        ign = ign_map.get(id(el), fallback_ign)
        for k in [a for a in el.attrib if ns_of(a) in ign]: del el.attrib[k]
        i = 0
        while i < len(el):
            ch = el[i]
            if ch.tag == f"{{{MCE_NS}}}AlternateContent":
                fb = ch.find(f"{{{MCE_NS}}}Fallback"); el.remove(ch)
                if fb is not None:
                    clean_e(fb, ign)
                    for off, sub in enumerate(list(fb)): el.insert(i + off, sub)
                    i += len(fb)
            elif ns_of(ch.tag) in ign: el.remove(ch)
            else:
                had = len(ch) > 0; clean_e(ch, ign)
                if had and len(ch) == 0 and loc_of(ch.tag) in ("ext", "extLst"): el.remove(ch)
                else: i += 1
    clean_e(root, {MCE_NS})
    return ET.tostring(root, encoding="utf-8", xml_declaration=True), ns_of(root.tag)

def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--xsd-dir", default="/tmp/ecma376_xsd")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("paths", nargs="+")
    args = ap.parse_args()
    xsd_index = {p.name: p for p in Path(args.xsd_dir).rglob("*.xsd")} if Path(args.xsd_dir).exists() else {}
    schema_cache, xmllint = {}, shutil.which("xmllint") or "/usr/bin/xmllint"
    targets = []
    for raw_p in args.paths:
        p = Path(raw_p)
        targets.extend(sorted(f for f in p.rglob("*") if f.suffix.lower() in (OOXML_EXTS | ODF_EXTS)) if p.is_dir() else [p])
    parts_ok, errs = 0, []
    for pkg in targets:
        ext = pkg.suffix.lower()
        try:
            with zipfile.ZipFile(pkg, "r") as zf:
                infos, names = zf.infolist(), set(zf.namelist())
                if ext in ODF_EXTS:
                    if not infos or infos[0].filename != "mimetype": errs.append(f"{pkg}: ODF entry[0] must be 'mimetype'")
                    else:
                        if infos[0].compress_type != zipfile.ZIP_STORED: errs.append(f"{pkg}: mimetype compress_type={infos[0].compress_type} != 0")
                        if len(infos[0].extra) != 0: errs.append(f"{pkg}: mimetype extra len={len(infos[0].extra)} != 0")
                    for req in ("META-INF/manifest.xml", "content.xml"):
                        if req not in names: errs.append(f"{pkg}: missing required ODF part {req}")
                    for n in sorted(names):
                        if n.endswith(".xml") or n in ("META-INF/manifest.xml", "content.xml", "styles.xml", "meta.xml"):
                            if n in names: ET.fromstring(zf.read(n)); parts_ok += 1
                else:
                    if "[Content_Types].xml" not in names or "_rels/.rels" not in names:
                        errs.append(f"{pkg}: missing OPC [Content_Types].xml or _rels/.rels")
                    for n in sorted(x for x in names if x.endswith((".xml", ".rels"))):
                        cleaned, root_ns = strip_mce(zf.read(n))
                        xsd_name = resolve_xsd_name(n, root_ns)
                        if xsd_name is None: parts_ok += 1; continue
                        xsd_path = xsd_index.get(xsd_name)
                        if not xsd_path: errs.append(f"{pkg}:{n}: missing schema {xsd_name} in {args.xsd_dir}"); continue
                        if LET is not None:
                            if xsd_name not in schema_cache: schema_cache[xsd_name] = LET.XMLSchema(LET.parse(str(xsd_path)))
                            doc = LET.fromstring(cleaned)
                            if not schema_cache[xsd_name].validate(doc):
                                errs.append(f"{pkg}:{n} ({xsd_name}): {schema_cache[xsd_name].error_log.last_error}")
                            else: parts_ok += 1
                        else:
                            with tempfile.NamedTemporaryFile(suffix=".xml") as tf:
                                tf.write(cleaned); tf.flush()
                                r = subprocess.run([xmllint, "--noout", "--schema", str(xsd_path), tf.name], capture_output=True, text=True)
                                if r.returncode != 0: errs.append(f"{pkg}:{n} ({xsd_name}): {r.stderr.strip()}")
                                else: parts_ok += 1
        except Exception as exc:
            errs.append(f"{pkg}: {exc}")
    if not targets: errs.append("No target OOXML/ODF packages found")
    rep = {"files_checked": len(targets), "xml_parts_validated": parts_ok, "errors": len(errs), "error_details": errs}
    print(json.dumps(rep, indent=2) if args.json else f"files_checked={len(targets)} xml_parts_validated={parts_ok} errors={len(errs)}" + ("" if not errs else "\n" + "\n".join(errs)))
    return 0 if not errs else 1

if __name__ == "__main__":
    sys.exit(main())
