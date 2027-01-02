#!/usr/bin/env python3
"""ECMA-376 5th Ed. (Merged XSD + MCE §10.2) & OASIS ODF 1.2/1.3 RelaxNG Package Validator."""

from __future__ import annotations

import argparse
import io
import json
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

try:
    from lxml import etree as LET
except ImportError:
    LET = None

OLE2_MAGIC = b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1"
XML_NS = "http://www.w3.org/XML/1998/namespace"
XS_NS = "http://www.w3.org/2001/XMLSchema"
MCE_NS = "http://schemas.openxmlformats.org/markup-compatibility/2006"
ODF_OFFICE_NS = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"
ODF_MANIFEST_NS = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"

OOXML_EXTS = {
    ".docx", ".docm", ".dotx", ".dotm",
    ".xlsx", ".xlsm", ".xltx", ".xltm",
    ".pptx", ".pptm", ".potx", ".potm", ".ppsx", ".ppsm",
}
ODF_EXTS = {".odt", ".ods", ".odp"}

ROOT_NS_XSD = {
    "http://schemas.openxmlformats.org/package/2006/content-types": "opc-contentTypes.xsd",
    "http://schemas.openxmlformats.org/package/2006/relationships": "opc-relationships.xsd",
    "http://schemas.openxmlformats.org/package/2006/metadata/core-properties": "opc-coreProperties.xsd",
    "http://schemas.openxmlformats.org/package/2006/digital-signature": "opc-digSig.xsd",
    "http://schemas.openxmlformats.org/officeDocument/2006/extended-properties": "shared-documentPropertiesExtended.xsd",
    "http://schemas.openxmlformats.org/officeDocument/2006/custom-properties": "shared-documentPropertiesCustom.xsd",
    "http://schemas.openxmlformats.org/officeDocument/2006/customXml": "shared-customXmlDataProperties.xsd",
    "http://schemas.openxmlformats.org/officeDocument/2006/bibliography": "shared-bibliography.xsd",
    "http://schemas.openxmlformats.org/officeDocument/2006/characteristics": "shared-additionalCharacteristics.xsd",
    "http://schemas.openxmlformats.org/officeDocument/2006/math": "shared-math.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/chart": "dml-chart.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/chartDrawing": "dml-chartDrawing.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing": "dml-spreadsheetDrawing.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing": "dml-wordprocessingDrawing.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/diagram": "dml-diagram.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/main": "dml-main.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/picture": "dml-picture.xsd",
    "http://schemas.openxmlformats.org/drawingml/2006/lockedCanvas": "dml-lockedCanvas.xsd",
    "http://schemas.openxmlformats.org/wordprocessingml/2006/main": "wml.xsd",
    "http://schemas.openxmlformats.org/spreadsheetml/2006/main": "sml.xsd",
    "http://schemas.openxmlformats.org/presentationml/2006/main": "pml.xsd",
    "urn:schemas-microsoft-com:vml": "vml-main.xsd",
}

# Known Microsoft Office 2010/2013/2016/2019/2021+ & W3C standalone extension root namespaces
MS_OFFICE_EXT_PREFIXES = (
    "http://schemas.microsoft.com/office/",
    "http://schemas.microsoft.com/ink/",
    "http://www.w3.org/2000/09/xmldsig#",
)
MS_OFFICE_EXPECTED_ROOTS = {
    "http://schemas.microsoft.com/office/drawing/2012/chartStyle": {"chartStyle", "colorStyle"},
    "http://schemas.microsoft.com/office/word/2012/wordml": {"commentsEx", "people"},
    "http://schemas.microsoft.com/office/word/2016/wordml/cid": {"commentsIds"},
    "http://schemas.microsoft.com/office/word/2018/wordml/cex": {"commentsExtensible"},
}


def ns_of(tag: str) -> str:
    return tag[1:].split("}", 1)[0] if tag.startswith("{") else ""


def loc_of(tag: str) -> str:
    return tag.split("}", 1)[-1]


def resolve_xsd_name(part: str, root_ns: str, root_local: str) -> tuple[str | None, str | None]:
    """Return (xsd_filename_or_None, error_or_None) for an OOXML XML/rels part."""
    if part == "[Content_Types].xml":
        return "opc-contentTypes.xsd", None
    if part.endswith(".rels"):
        return "opc-relationships.xsd", None
    if part == "docProps/core.xml":
        return "opc-coreProperties.xsd", None
    if part == "docProps/app.xml":
        return "shared-documentPropertiesExtended.xsd", None
    if part == "docProps/custom.xml":
        return "shared-documentPropertiesCustom.xsd", None
    if part.startswith("customXml/"):
        if "Props" in Path(part).name and root_ns in ROOT_NS_XSD:
            return ROOT_NS_XSD[root_ns], None
        return None, None
    if root_ns in ROOT_NS_XSD:
        return ROOT_NS_XSD[root_ns], None
    if any(root_ns.startswith(pfx) for pfx in MS_OFFICE_EXT_PREFIXES):
        expected = MS_OFFICE_EXPECTED_ROOTS.get(root_ns)
        if expected and root_local not in expected:
            return None, f"Unexpected root <{root_local}> for extension namespace {root_ns}"
        return None, None
    if part.lower().endswith(".vml"):
        # The unqualified <xml> wrapper of a VML drawing has no global XSD declaration.
        return None, None
    if part.startswith("word/"):
        return "wml.xsd", None
    if part.startswith("xl/"):
        return "sml.xsd", None
    if part.startswith("ppt/"):
        return "pml.xsd", None
    return None, None


def build_umbrella_xsd_bytes(xsd_dir: Path, use_file_uris: bool = False) -> bytes | None:
    """Synthesize a merged <xs:schema> importing all ECMA-376 XSDs with collision-free so_ns* prefixes."""
    xsd_files = sorted(p for p in xsd_dir.glob("*.xsd") if not p.name.startswith("_"))
    if not xsd_files:
        return None
    used_prefixes: set[str] = {"xs", "xsd", "xml"}
    imports: list[tuple[str, str]] = []
    seen_tns: set[str] = set()

    for xsd_path in xsd_files:
        if LET is not None:
            r = LET.parse(str(xsd_path)).getroot()
            used_prefixes.update(k for k in r.nsmap if k)
            tns = r.attrib.get("targetNamespace", "")
        else:
            for ev, val in ET.iterparse(str(xsd_path), events=("start-ns", "start")):
                if ev == "start-ns" and val[0]:
                    used_prefixes.add(val[0])
                elif ev == "start":
                    tns = val.attrib.get("targetNamespace", "")
                    break
            else:
                tns = ""
        if tns and tns not in seen_tns:
            seen_tns.add(tns)
            loc = xsd_path.resolve().as_uri() if use_file_uris else xsd_path.name
            imports.append((tns, loc))

    if not imports:
        return None

    idx = 0
    ns_attrs = [f'xmlns:xs="{XS_NS}"']
    for tns, _ in imports:
        if tns in (XML_NS, XS_NS):
            continue
        while f"so_ns{idx}" in used_prefixes:
            idx += 1
        pfx = f"so_ns{idx}"
        used_prefixes.add(pfx)
        ns_attrs.append(f'xmlns:{pfx}="{tns}"')
        idx += 1

    lines = ['<?xml version="1.0" encoding="UTF-8"?>', f'<xs:schema {" ".join(ns_attrs)}>']
    for tns, loc in imports:
        lines.append(f'  <xs:import namespace="{tns}" schemaLocation="{loc}"/>')
    lines.append("</xs:schema>")
    return "\n".join(lines).encode("utf-8")


def is_unknown_to_schema(tag: str, attribute: str) -> bool:
    """Attributes that Office writes and the schemas do not have. Excel marks spaces in <t> with xml:space."""
    return attribute == "{urn:schemas-microsoft-com:office:office}gfxdata" or (
        attribute == f"{{{XML_NS}}}space" and tag == "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}t"
    )


def strip_mce(raw: bytes) -> tuple[bytes, str, str]:
    """Preprocess ECMA-376 Part 3 §10.2 MCE Ignorable / AlternateContent & [MS-ODRAWXML] o:gfxdata."""
    if LET is not None:
        root = LET.fromstring(raw)

        def clean_l(el, inherited: set[str]):
            ign = set(inherited) | {MCE_NS}
            for pfx in el.attrib.get(f"{{{MCE_NS}}}Ignorable", "").split():
                if pfx in el.nsmap and el.nsmap[pfx]:
                    ign.add(el.nsmap[pfx])
            for key in [a for a in el.attrib if ns_of(a) in ign or is_unknown_to_schema(el.tag, a)]:
                del el.attrib[key]
            for ch in list(el):
                idx = el.index(ch)
                if ch.tag == f"{{{MCE_NS}}}AlternateContent":
                    fb = ch.find(f"{{{MCE_NS}}}Fallback")
                    el.remove(ch)
                    if fb is not None:
                        clean_l(fb, ign)
                        for sub in reversed(list(fb)):
                            el.insert(idx, sub)
                elif ns_of(ch.tag) in ign:
                    el.remove(ch)
                else:
                    had = len(ch) > 0
                    clean_l(ch, ign)
                    if had and len(ch) == 0 and loc_of(ch.tag) in ("ext", "extLst"):
                        el.remove(ch)

        clean_l(root, set())
        return LET.tostring(root, encoding="utf-8", xml_declaration=True), ns_of(root.tag), loc_of(root.tag)

    ns_stack, ign_stack, ign_map, root = [], [{MCE_NS}], {}, None
    declared_prefixes: set[str] = {"xml"}
    unmapped_uris: list[str] = []
    for ev, val in ET.iterparse(io.BytesIO(raw), events=("start-ns", "end-ns", "start", "end")):
        if ev == "start-ns":
            ns_stack.append(val)
            pfx, uri = val
            if pfx and pfx != "xml":
                declared_prefixes.add(pfx)
                ET.register_namespace(pfx, uri)
            elif not pfx and uri and uri != XML_NS:
                unmapped_uris.append(uri)
        elif ev == "end-ns":
            ns_stack.pop()
        elif ev == "start":
            if root is None:
                root = val
            cur = set(ign_stack[-1])
            for pfx in val.attrib.get(f"{{{MCE_NS}}}Ignorable", "").split():
                for sp, su in reversed(ns_stack):
                    if sp == pfx:
                        cur.add(su)
                        break
            ign_stack.append(cur)
            ign_map[id(val)] = cur
        elif ev == "end":
            ign_stack.pop()

    synth_idx = 0
    for uri in unmapped_uris:
        while f"so_ns{synth_idx}" in declared_prefixes:
            synth_idx += 1
        pfx = f"so_ns{synth_idx}"
        declared_prefixes.add(pfx)
        ET.register_namespace(pfx, uri)
        synth_idx += 1

    def clean_e(el, fallback_ign: set[str]):
        ign = ign_map.get(id(el), fallback_ign)
        for key in [a for a in el.attrib if ns_of(a) in ign or is_unknown_to_schema(el.tag, a)]:
            del el.attrib[key]
        i = 0
        while i < len(el):
            ch = el[i]
            if ch.tag == f"{{{MCE_NS}}}AlternateContent":
                fb = ch.find(f"{{{MCE_NS}}}Fallback")
                el.remove(ch)
                if fb is not None:
                    clean_e(fb, ign)
                    for off, sub in enumerate(list(fb)):
                        el.insert(i + off, sub)
                    i += len(fb)
            elif ns_of(ch.tag) in ign:
                el.remove(ch)
            else:
                had = len(ch) > 0
                clean_e(ch, ign)
                if had and len(ch) == 0 and loc_of(ch.tag) in ("ext", "extLst"):
                    el.remove(ch)
                else:
                    i += 1

    clean_e(root, {MCE_NS})
    return ET.tostring(root, encoding="utf-8", xml_declaration=True), ns_of(root.tag), loc_of(root.tag)


def detect_odf_version(zf: zipfile.ZipFile, names: set[str]) -> str:
    """Detect ODF '1.2' vs '1.3' from office:version or manifest:version."""
    for part in ("content.xml", "styles.xml", "meta.xml", "META-INF/manifest.xml"):
        if part not in names:
            continue
        root = ET.fromstring(zf.read(part))
        ver = root.attrib.get(f"{{{ODF_OFFICE_NS}}}version") or root.attrib.get(f"{{{ODF_MANIFEST_NS}}}version")
        if ver:
            return ver
    return "unspecified"


def find_odf_rng_files(base_dir: Path | None, version: str) -> tuple[Path | None, Path | None]:
    """Locate (doc_schema_rng, manifest_schema_rng) for ODF 1.2 or 1.3."""
    schemas = {
        "1.2": ("odf12", "OpenDocument-v1.2-os-schema.rng", "OpenDocument-v1.2-os-manifest-schema.rng"),
        "1.3": ("odf13", "OpenDocument-v1.3-schema.rng", "OpenDocument-v1.3-manifest-schema.rng"),
    }
    if base_dir is None or version not in schemas:
        return None, None
    tag, document, manifest = schemas[version]
    for folder in (base_dir / tag, base_dir, base_dir.parent / tag):
        if (folder / document).is_file() and (folder / manifest).is_file():
            return folder / document, folder / manifest
    return None, None


def validate_rng_part(raw_xml: bytes, rng_path: Path, rng_cache: dict, xmllint: str) -> str | None:
    if LET is not None:
        key = str(rng_path.resolve())
        if key not in rng_cache:
            rng_cache[key] = LET.RelaxNG(LET.parse(key))
        doc = LET.fromstring(raw_xml)
        if not rng_cache[key].validate(doc):
            return str(rng_cache[key].error_log.last_error)
        return None
    with tempfile.NamedTemporaryFile(suffix=".xml") as tf:
        tf.write(raw_xml)
        tf.flush()
        res = subprocess.run([xmllint, "--noout", "--relaxng", str(rng_path), tf.name], capture_output=True, text=True)
        return None if res.returncode == 0 else res.stderr.strip()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--xsd-dir", default="/tmp/ecma376_xsd")
    ap.add_argument("--odf-rng-dir", default="")
    ap.add_argument("--require-schemas", action="store_true")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("paths", nargs="+")
    args = ap.parse_args()

    xsd_dir = Path(args.xsd_dir)
    xsd_index = {p.name: p for p in xsd_dir.rglob("*.xsd")} if xsd_dir.exists() else {}
    odf_base: Path | None = Path(args.odf_rng_dir) if args.odf_rng_dir else None
    if odf_base is None:
        for auto_p in (Path("/tmp/swiftoffice-oracle/schemas"), Path("/tmp/odf_rng")):
            if auto_p.exists():
                odf_base = auto_p
                break

    xmllint = shutil.which("xmllint") or "/usr/bin/xmllint"
    umbrella_schema = None
    umbrella_tmp_file: Path | None = None
    if xsd_index:
        if LET is not None:
            umb_bytes = build_umbrella_xsd_bytes(xsd_dir, use_file_uris=False)
            if umb_bytes:
                umb_doc = LET.fromstring(umb_bytes, base_url=(xsd_dir.resolve() / "_umbrella.xsd").as_uri())
                umbrella_schema = LET.XMLSchema(umb_doc)
        else:
            umb_bytes = build_umbrella_xsd_bytes(xsd_dir, use_file_uris=True)
            if umb_bytes:
                tf = tempfile.NamedTemporaryFile(suffix=".xsd", delete=False)
                tf.write(umb_bytes)
                tf.close()
                umbrella_tmp_file = Path(tf.name)

    rng_cache: dict = {}
    targets: list[Path] = []
    for raw_p in args.paths:
        p = Path(raw_p)
        if p.is_dir():
            targets.extend(sorted(f for f in p.rglob("*") if f.is_file() and f.suffix.lower() in (OOXML_EXTS | ODF_EXTS)))
        else:
            targets.append(p)

    validated = well_formed_only = unmapped = ole2_skipped = 0
    errs, notes = [], []
    try:
        for pkg in targets:
            ext = pkg.suffix.lower()
            try:
                with pkg.open("rb") as fh:
                    head8 = fh.read(8)
                if head8 == OLE2_MAGIC:
                    ole2_skipped += 1
                    notes.append(f"{pkg}: skipped XML schema validation ([MS-OFFCRYPTO] / OLE2 CFB container)")
                    continue
                with zipfile.ZipFile(pkg, "r") as zf:
                    infos, names = zf.infolist(), set(zf.namelist())
                    if ext in ODF_EXTS:
                        if not infos or infos[0].filename != "mimetype":
                            errs.append(f"{pkg}: ODF entry[0] must be 'mimetype'")
                        else:
                            if infos[0].compress_type != zipfile.ZIP_STORED:
                                errs.append(f"{pkg}: mimetype compress_type={infos[0].compress_type} != 0")
                            if len(infos[0].extra) != 0:
                                errs.append(f"{pkg}: mimetype extra len={len(infos[0].extra)} != 0")
                        for req in ("META-INF/manifest.xml", "content.xml"):
                            if req not in names:
                                errs.append(f"{pkg}: missing required ODF part {req}")
                        ver = detect_odf_version(zf, names)
                        doc_rng, manifest_rng = find_odf_rng_files(odf_base, ver)
                        if (args.require_schemas or args.odf_rng_dir) and (doc_rng is None or manifest_rng is None):
                            errs.append(f"{pkg}: missing ODF {ver} RelaxNG schemas in {odf_base}")
                        for n in sorted(names):
                            if not n.lower().endswith(".xml"):
                                continue
                            raw_part = zf.read(n)
                            ET.fromstring(raw_part)
                            if n == "META-INF/manifest.xml":
                                rng_target = manifest_rng
                            elif n in ("content.xml", "styles.xml", "meta.xml", "settings.xml"):
                                rng_target = doc_rng
                            else:
                                unmapped += 1
                                continue
                            if rng_target is None:
                                well_formed_only += 1
                                continue
                            # Extended ODF permits foreign attributes and elements. LibreOffice uses calcext
                            # for cell errors and color-scale / data-bar conditional formatting.
                            raw_part = re.sub(rb' calcext:value-type="error"', b"", raw_part)
                            raw_part = re.sub(
                                rb"<calcext:conditional-formats\b[^>]*>.*?</calcext:conditional-formats>",
                                b"",
                                raw_part,
                                flags=re.S,
                            )
                            r_err = validate_rng_part(raw_part, rng_target, rng_cache, xmllint)
                            if r_err:
                                errs.append(f"{pkg}:{n} ({rng_target.name}): {r_err}")
                            else:
                                validated += 1
                    else:
                        if "[Content_Types].xml" not in names or "_rels/.rels" not in names:
                            errs.append(f"{pkg}: missing OPC [Content_Types].xml or _rels/.rels")
                        for n in sorted(x for x in names if x.lower().endswith((".xml", ".rels", ".vml"))):
                            cleaned, root_ns, root_local = strip_mce(zf.read(n))
                            xsd_name, ext_err = resolve_xsd_name(n, root_ns, root_local)
                            if ext_err:
                                errs.append(f"{pkg}:{n}: {ext_err}")
                                continue
                            if xsd_name is None:
                                unmapped += 1
                                continue
                            xsd_path = xsd_index.get(xsd_name)
                            if not xsd_path:
                                well_formed_only += 1
                                errs.append(f"{pkg}:{n}: missing schema {xsd_name} in {xsd_dir}")
                                continue
                            if LET is not None and umbrella_schema is not None:
                                doc = LET.fromstring(cleaned)
                                if not umbrella_schema.validate(doc):
                                    errs.append(f"{pkg}:{n} ({xsd_name}): {umbrella_schema.error_log.last_error}")
                                else:
                                    validated += 1
                            else:
                                schema_arg = str(umbrella_tmp_file or xsd_path)
                                with tempfile.NamedTemporaryFile(suffix=".xml") as tf:
                                    tf.write(cleaned)
                                    tf.flush()
                                    res = subprocess.run([xmllint, "--noout", "--schema", schema_arg, tf.name], capture_output=True, text=True)
                                    if res.returncode != 0:
                                        errs.append(f"{pkg}:{n} ({xsd_name}): {res.stderr.strip()}")
                                    else:
                                        validated += 1
            except Exception as exc:
                errs.append(f"{pkg}: {exc}")
    finally:
        if umbrella_tmp_file is not None:
            umbrella_tmp_file.unlink(missing_ok=True)

    if not targets:
        errs.append("No target OOXML/ODF packages found")
    rep = {
        "files_checked": len(targets),
        "schema_validated": validated,
        "xml_well_formed_only": well_formed_only,
        "unmapped": unmapped,
        "ole2_skipped": ole2_skipped,
        "errors": len(errs),
        "notes": notes,
        "error_details": errs,
    }
    if args.json:
        print(json.dumps(rep, indent=2))
    else:
        for note in notes:
            print(f"[INFO] {note}")
        summary = (f"files_checked={len(targets)} schema-validated={validated} xml-well-formed-only={well_formed_only} "
                   f"unmapped={unmapped} ole2_skipped={ole2_skipped} errors={len(errs)}")
        print(summary + ("" if not errs else "\n" + "\n".join(errs)))
    return 0 if not errs else 1


if __name__ == "__main__":
    sys.exit(main())
