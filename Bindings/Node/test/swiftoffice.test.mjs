import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { deflateRawSync } from "node:zlib";
import { Document, StatusCode, SwiftOfficeError, decrypt, detectFormat, inspect, version } from "../src/index.mjs";

const CRC = Uint32Array.from({ length: 256 }, (_, n) => {
  for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1;
  return n >>> 0;
});

const crc32 = (buf) => {
  let c = 0xffffffff;
  for (const b of buf) c = CRC[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
};

function makeZip(entries) {
  const locals = [],
    centrals = [];
  let offset = 0;
  for (const [name, content] of entries) {
    const nb = Buffer.from(name),
      raw = Buffer.isBuffer(content) ? content : Buffer.from(content),
      comp = deflateRawSync(raw),
      crc = crc32(raw);
    const lh = Buffer.alloc(30);
    lh.writeUInt32LE(0x04034b50, 0);
    lh.writeUInt16LE(20, 4);
    lh.writeUInt16LE(8, 8);
    lh.writeUInt32LE(crc, 14);
    lh.writeUInt32LE(comp.length, 18);
    lh.writeUInt32LE(raw.length, 22);
    lh.writeUInt16LE(nb.length, 26);
    const ch = Buffer.alloc(46);
    ch.writeUInt32LE(0x02014b50, 0);
    ch.writeUInt16LE(20, 4);
    ch.writeUInt16LE(20, 6);
    ch.writeUInt16LE(8, 10);
    ch.writeUInt32LE(crc, 16);
    ch.writeUInt32LE(comp.length, 20);
    ch.writeUInt32LE(raw.length, 24);
    ch.writeUInt16LE(nb.length, 28);
    ch.writeUInt32LE(offset, 42);
    locals.push(lh, nb, comp);
    centrals.push(ch, nb);
    offset += 30 + nb.length + comp.length;
  }
  const cd = Buffer.concat(centrals),
    eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(cd.length, 12);
  eocd.writeUInt32LE(offset, 16);
  return Buffer.concat([...locals, cd, eocd]);
}

const makeXlsx = (label, n1, n2 = 8, formulaExpr = null) =>
  makeZip([
    [
      "[Content_Types].xml",
      '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>',
    ],
    [
      "_rels/.rels",
      '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>',
    ],
    [
      "xl/workbook.xml",
      '<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>',
    ],
    [
      "xl/_rels/workbook.xml.rels",
      '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>',
    ],
    [
      "xl/worksheets/sheet1.xml",
      `<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>${label}</t></is></c><c r="B1"><v>${n1}</v></c><c r="C1"><v>${n2}</v></c>${
        formulaExpr ? `<c r="D1"><f>${formulaExpr}</f><v>0</v></c>` : ""
      }</row></sheetData></worksheet>`,
    ],
  ]);

const makeMacroXlsm = (label, n1 = 15, n2 = 25) =>
  makeZip([
    [
      "[Content_Types].xml",
      '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="bin" ContentType="application/vnd.ms-office.vbaProject"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.ms-excel.sheet.macroEnabled.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>',
    ],
    [
      "_rels/.rels",
      '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>',
    ],
    [
      "xl/workbook.xml",
      '<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>',
    ],
    [
      "xl/_rels/workbook.xml.rels",
      '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.microsoft.com/office/2006/relationships/vbaProject" Target="vbaProject.bin"/></Relationships>',
    ],
    [
      "xl/worksheets/sheet1.xml",
      `<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>${label}</t></is></c><c r="B1"><v>${n1}</v></c><c r="C1"><v>${n2}</v></c><c r="D1"><f>B1+C1</f><v>0</v></c></row></sheetData></worksheet>`,
    ],
    ["xl/vbaProject.bin", Buffer.from([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1, 0x00, 0x00])],
  ]);

function failure(code, fn) {
  assert.throws(fn, e => e instanceof SwiftOfficeError && e.code === code && !!e.message);
}

test("edit, compare, recalculate, save and close", () => {
  const raw = makeXlsx("Q1 {{Dept}}", 2);
  assert.ok(version());
  assert.equal(detectFormat(raw), "xlsx");
  assert.ok(inspect(raw).partCount > 0);
  const original = new Document(raw);
  const doc = new Document(new Uint8Array(raw));
  assert.equal(doc.format, "xlsx");
  assert.equal(doc.pageCount, 1);
  const info = doc.info();
  assert.deepEqual(Object.keys(info).sort(), ["pageCount", "properties", "summary"]);
  assert.equal(info.pageCount, 1);
  assert.equal(info.summary.format, "xlsx");
  assert.equal(doc.validate().valid, true);
  assert.equal(doc.diff(original).isIdentical, true);
  assert.deepEqual(doc.placeholders(), ["{{Dept}}"]);
  assert.deepEqual(doc.search("dept", { caseSensitive: true }), []);
  const [match] = doc.search("dept");
  assert.deepEqual(match.location, { sheet: 0, name: "Sheet1", cell: "A1" });
  assert.equal(match.match, "Dept");
  assert.equal(doc.replaceText({ "{{Dept}}": "Sales" }), 1);
  assert.match(doc.extractText({ markdown: true }), /Q1 Sales/);
  assert.equal(doc.diff(original).entries[0].path, "Sheet1!A1");
  doc.setCellText("A2", "Total");
  doc.setCellNumber("B1", 5);
  doc.setCellFormula("D1", "=B1+C1");
  assert.deepEqual(doc.recalculate(), []);
  assert.equal(doc.getCell("D1"), "13");
  assert.deepEqual(doc.readCell("D1"), { type: "number", value: 13, text: "13", formula: "B1+C1" });
  assert.equal(doc.readCell("Z9").value, null);
  assert.ok(doc.conversionIssues("csv").some(issue => issue.code === "CSV_FORMULAS_AS_VALUES"));
  doc.setCellFormula("E1", "=1/0");
  const [error] = doc.recalculate();
  assert.equal(error.error, "#DIV/0!");
  assert.equal(error.location.cell, "E1");
  assert.equal(doc.sanitize().rebuiltFile, false);
  const saved = new Document(doc.saveBytes());
  assert.equal(saved.getCell("A2"), "Total");
  saved.close();
  doc.close();
  doc.close();
  for (const fn of [() => doc.format, () => doc.info(), () => doc.saveBytes(), () => original.diff(doc)]) {
    failure(StatusCode.INVALID_ARG, fn);
  }
  original[Symbol.dispose]();
  failure(StatusCode.INVALID_ARG, () => original.pageCount);
});

test("using releases a document on scope exit where supported", { skip: Number(process.versions.node.split(".")[0]) < 24 }, () => {
  const closed = Function("Document", "data", "using doc = new Document(data); return doc;")(Document, makeXlsx("x", 1));
  failure(StatusCode.INVALID_ARG, () => closed.format);
});

test("file and byte input, notes, rendering and conversion", () => {
  const file = fileURLToPath(new URL("../../../Tests/SwiftOfficeTests/Fixtures/iwork_keynote.pptx", import.meta.url));
  const slides = new Document(file);
  for (const markdown of [true, false]) {
    assert.doesNotMatch(slides.extractText({ markdown }), /Opening keynote speaker notes/);
    assert.match(slides.extractText({ markdown, includeNotes: true }), /Opening keynote speaker notes/);
  }
  failure(StatusCode.FILE_TYPE, () => slides.recalculate());
  assert.ok(slides.pageCount > 1);
  assert.ok(slides.export("PDF").equals(slides.export("pdf")));
  slides.close();
  const data = new TextEncoder().encode("widget\t7");
  const doc = new Document(data.buffer, { filename: "missing/path/items.tsv" });
  assert.equal(doc.getCell("B1"), "7");
  assert.match(doc.convert("csv").toString(), /widget,7/);
  for (const [format, header] of [["pdf", "%PDF"], ["svg", "<svg"], ["html", "<!doctype"], ["png", "\x89PNG"], ["jpeg", "\xff\xd8"]]) {
    const output = doc.export(format, { scale: 0.25, quality: 0.7 });
    assert.ok(output.subarray(0, header.length).equals(Buffer.from(header, "latin1")));
  }
  doc.close();
});

test("passwords and macros", () => {
  const raw = makeMacroXlsm("Macro");
  assert.equal(inspect(raw).hasVBAMacros, true);
  failure(StatusCode.MACROS, () => new Document(raw));
  const doc = new Document(raw, { allowMacros: true });
  assert.equal(doc.sanitize("maximum").rebuiltFile, true);
  assert.equal(inspect(doc.saveBytes()).hasVBAMacros, false);
  const encrypted = doc.convert("xlsx", { password: "abc" });
  doc.close();
  assert.equal(detectFormat(encrypted), "encrypted-ooxml");
  failure(StatusCode.PASSWORD_REQUIRED, () => new Document(encrypted));
  failure(StatusCode.WRONG_PASSWORD, () => new Document(encrypted, { password: "wrong" }));
  const unlocked = new Document(encrypted, { password: "abc" });
  assert.equal(detectFormat(decrypt(unlocked.saveBytes("def"), "def")), "xlsx");
  unlocked.close();
});

test("unknown options fail before reading, editing or converting", () => {
  const raw = makeXlsx("Test", 1);
  const doc = new Document(raw);
  for (const fn of [
    () => new Document(raw, { passwrod: "pw" }), () => detectFormat(raw, { filename: "t.csv" }),
    () => inspect(raw, { allowMacros: true }), () => doc.search("Test", { caseSensitve: true }),
    () => doc.extractText({ notes: true }), () => doc.export("pdf", { pages: 1 }),
    () => doc.convert("xlsx", { outputPassword: "pw" }), () => doc.convert("xlsx", { password: "pw", typo: true }),
    () => doc.convert("xlsx", "pw"), () => doc.convert("xlsx", null),
  ]) failure(StatusCode.INVALID_ARG, fn);
  doc.close();
});

test("native status codes and limits", () => {
  assert.deepEqual(Object.values(StatusCode), Array.from({ length: 14 }, (_, i) => i));
  failure(StatusCode.FILE_ACCESS, () => new Document("missing-swiftoffice-test.xlsx"));
  failure(StatusCode.FILE_TYPE, () => new Document(Buffer.alloc(0)));
  failure(StatusCode.DAMAGED, () => new Document(Buffer.from("PK")));
  assert.equal(StatusCode.UNSUPPORTED_ENCRYPTION, 12);
  assert.equal(StatusCode.UNSUPPORTED_PICTURE, 13);
  const raw = makeXlsx("x", 5);
  const unsupported = Buffer.from(raw);
  unsupported[6] |= 1;
  unsupported[unsupported.indexOf(Buffer.from("PK\x01\x02")) + 8] |= 1;
  failure(StatusCode.UNSUPPORTED_ENCRYPTION, () => new Document(unsupported));
  for (const fn of [detectFormat, inspect, (d, o) => new Document(d, o)]) {
    failure(StatusCode.LIMIT, () => fn(raw, { limits: { maxArchiveSize: 1 } }));
  }
  for (const limits of [{ unknown: 1 }, { maxSlideCount: -1 }, { maxXMLDepth: 1.2 }, { maxImagePixels: 2 ** 53 }, []]) {
    failure(StatusCode.INVALID_ARG, () => new Document(raw, { limits }));
  }
  const doc = new Document(raw, { limits: { maxArchiveSize: 0, maxXMLDepth: 100 } });
  for (const fn of [() => doc.getCell("A1", 2 ** 32), () => doc.export("png", { page: -1 }),
    () => doc.export("pdf", { page: -2 }), () => doc.setCellNumber("A1", Infinity),
    () => doc.setCellText("A1", "bad\0text"), () => doc.replaceText({ foo: 1 }), () => doc.sanitize(1)]) {
    failure(StatusCode.INVALID_ARG, fn);
  }
  failure(StatusCode.UNSUPPORTED, () => doc.convert("docx"));
  doc.setCellFormula("A1", "=");
  failure(StatusCode.CONTENT, () => doc.saveBytes());
  doc.close();
});

test("a missing native library fails even with a CLI path", () => {
  const url = new URL("../src/index.mjs", import.meta.url);
  execFileSync(process.execPath, ["--input-type=module", "-e",
    `import {version,StatusCode} from ${JSON.stringify(url)}; try {version(); process.exit(1)} catch (e) {if (e.code !== StatusCode.FILE_ACCESS) throw e}`],
    { env: { ...process.env, SWIFTOFFICE_LIB_PATH: "missing-swiftoffice.node", SWIFTOFFICE_CLI_PATH: process.execPath } });
});

test("the package carries the current licenses", () => {
  const root = fileURLToPath(new URL("..", import.meta.url));
  const { files } = JSON.parse(fs.readFileSync(path.join(root, "package.json"), "utf8"));
  for (const name of ["LICENSE", "THIRD_PARTY_NOTICES.md"]) {
    assert.ok(files.includes(name));
    const read = (...parts) => fs.readFileSync(path.join(root, ...parts, name), "utf8");
    assert.equal(read(), read("..", ".."));
  }
});
