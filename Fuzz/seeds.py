#!/usr/bin/env python3
"""Collects the inputs that fuzzing starts from. Usage: seeds.py <output folder> <folder with office files>...

Writes one folder for each corpus, named <target>-<part>. Needs Pillow, fontTools and, for fonts, fontconfig.
The office files are downloaded test files of other projects: this only copies, unzips and never runs them.
"""
import hashlib
import io
import re
import subprocess
import sys
import zipfile
import zlib
from pathlib import Path

LARGEST = 30_000
PER_CORPUS = 400
PER_TEXT = 4_000  # these are tiny
REPOSITORY = Path(__file__).resolve().parent.parent
KINDS = {
    "document-word": {".docx", ".docm", ".dotx"},
    "document-sheet": {".xlsx", ".xlsm", ".xlsb", ".xltx"},
    "document-slides": {".pptx", ".pptm", ".ppsx", ".potx"},
    "document-odf": {".odt", ".ods", ".odp"},
    "document-binary": {".doc", ".xls", ".ppt"},
    "image": {".png", ".jpg", ".jpeg", ".bmp", ".dib", ".emf", ".wmf", ".gif", ".tif"},
}
LOCKED = re.compile(r"protect|passw|encrypt|sign|crypt", re.IGNORECASE)


def main():
    out = Path(sys.argv[1])
    roots = [Path(root) for root in sys.argv[2:]] + [REPOSITORY / "Tests", REPOSITORY / "Fuzz/Seeds"]
    corpora = {name: [] for name in [*KINDS, "document-locked", "archive", "inflate", "xml", "font", "text"]}
    for root in roots:
        for path in root.rglob("*"):
            if not path.is_file() or path.is_symlink() or ".git" in path.parts or path.stat().st_size > LARGEST:
                continue
            data = path.read_bytes()
            for name, suffixes in KINDS.items():
                if path.suffix.lower() in suffixes:
                    locked = name.startswith("document") and LOCKED.search(str(path.relative_to(root)))
                    corpora["document-locked" if locked else name].append(data)
    for name in [name for name in corpora if name.startswith("document")]:
        for data in pick(corpora[name], 40):
            if len(data) < 20_000:
                corpora["archive"].append(data)
            add_parts(data, corpora)
    corpora["image"] += pictures()
    corpora["font"] += fonts()
    corpora["text"] += texts()
    for name, seeds in corpora.items():
        folder = out / name
        folder.mkdir(parents=True, exist_ok=True)
        chosen = pick(seeds, PER_TEXT if name == "text" else PER_CORPUS)
        for data in chosen:
            (folder / hashlib.sha1(data).hexdigest()).write_bytes(data)
        print(f"{name}: {len(chosen)} files, {sum(map(len, chosen))} bytes")
    write_dictionary(out / "words.dict")


def pick(seeds, count):
    """A choice that is the same every time, but not the first files of one folder."""
    unique = {hashlib.sha1(data).hexdigest(): data for data in seeds}
    return [unique[key] for key in sorted(unique)[:count]]


def add_parts(data, corpora):
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            for info in archive.infolist():
                if info.file_size > LARGEST:
                    continue
                part = archive.read(info)
                if part.lstrip(b"\xef\xbb\xbf \r\n").startswith(b"<"):
                    corpora["xml"].append(part)
                packer = zlib.compressobj(9, zlib.DEFLATED, -15)
                corpora["inflate"].append(packer.compress(part[:4_000]) + packer.flush())
    except Exception:  # damaged on purpose, or not a ZIP file
        pass


def pictures():
    from PIL import Image

    base = Image.radial_gradient("L").resize((24, 18))
    colour = Image.merge("RGB", (base, base.rotate(180), base))
    made = []

    def save(image, kind, **options):
        out = io.BytesIO()
        image.save(out, kind, **options)
        made.append(out.getvalue())

    for mode in ("1", "L", "LA", "P", "RGB", "RGBA", "I;16"):
        save(colour.convert("L").convert("I;16") if mode == "I;16" else colour.convert(mode), "PNG")
    save(colour.convert("P"), "PNG", transparency=0, bits=4)
    for mode in ("L", "RGB", "CMYK"):
        for progressive in (False, True):
            save(colour.convert(mode), "JPEG", progressive=progressive)
    for sampling in (0, 1, 2):
        save(colour, "JPEG", subsampling=sampling, restart_marker_blocks=2)
    for mode in ("1", "L", "P", "RGB", "RGBA"):
        save(colour.convert(mode), "BMP")
    return made


def fonts():
    """Small subsets of installed fonts: TrueType and CFF, with the tables that join and place letters."""
    from fontTools import subset, ttLib

    text = "Affinity AVé سلام عليكم שָׁלוֹם क्षत्रिय र्कि ગુજરાતી ક્ર กำลังที่ 漢語"
    listed = subprocess.run(["fc-list", "--format", "%{file}\n"], capture_output=True, text=True, check=True).stdout.split("\n")
    made = []
    for path in sorted({line for line in listed if line.endswith((".ttf", ".otf"))}):
        options = subset.Options(layout_features=["*"], hinting=False, name_IDs=[1, 2, 4, 6], notdef_outline=True)
        try:
            font = ttLib.TTFont(path)
            cutter = subset.Subsetter(options)
            cutter.populate(text=text)
            cutter.subset(font)
            out = io.BytesIO()
            font.save(out)
        except Exception as error:  # a font that fontTools cannot cut
            print(f"skipped {path}: {error}")
            continue
        if out.tell() <= LARGEST:
            made.append(out.getvalue())
    return made


def texts():
    """Formulas, number formats, LaTeX and CSV that the tests use."""
    made = []
    for path in (REPOSITORY / "Tests").rglob("*.swift"):
        for match in re.finditer(r'#?"((?:[^"\\\n]|\\.)+)"#?', path.read_text(encoding="utf-8")):
            text = match.group(1).replace('\\"', '"').replace("\\n", "\n").replace("\\\\", "\\")
            if 2 < len(text) < 500 and re.search(r"[(\\^#,;0]", text) and not text.startswith("<"):
                made.append(text.encode())
    arguments = [
        "", "A1:C3", "A1", "0.3", "-1", '"abc"', "2,3", "0.5,2", "A1:A3,B1:B3", 'A1:C3,">2"', '"a-b","-"', "0.5,2,3", "7,A1:C3,2", "0.5,2,3,TRUE",
        "45000,46000,4,1", "0.05,10,-100,0,1", "45000,46000,0.05,0.06,100,2", "45000,45100,46000,0.05,0.06,100,2,1", "A1:C3,LAMBDA(x,x+1)",
    ]
    for name in function_names():
        made.append("\n".join(f"{name}({values})" for values in arguments).encode())
    return made


def function_names():
    source = (REPOSITORY / "Sources/SwiftXLSX/Formula/FormulaFunctionDomain.swift").read_text(encoding="utf-8")
    return sorted(set(re.findall(r'"([A-Z][A-Z0-9.]*)"', source)))


def write_dictionary(path):
    """Words that random changes would hardly ever spell."""
    commands = set()
    for source in (REPOSITORY / "Sources/SwiftDOCX/Math").glob("*.swift"):
        commands.update(re.findall(r'"([a-zA-Z]{2,20})"', source.read_text(encoding="utf-8")))
    words = [name + "(" for name in function_names()] + ["\\\\" + name for name in sorted(commands)]
    path.write_text("".join(f'"{word}"\n' for word in words))


if __name__ == "__main__":
    main()
