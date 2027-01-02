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

const makeXlsx = (label, n1, n2 = 8, formulaExpr = null, extraParts = []) =>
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
    ...extraParts,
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

test("document property integers keep all 64 bits without rewriting text or doubles", () => {
  const xml = [
    '<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/custom-properties"',
    ' xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes">',
    '<property name="safe"><vt:i8>9007199254740991</vt:i8></property>',
    '<property name="next"><vt:i8>9007199254740993</vt:i8></property>',
    '<property name="min"><vt:i8>-9223372036854775808</vt:i8></property>',
    '<property name="max"><vt:ui8>18446744073709551615</vt:ui8></property>',
    '<property name="float"><vt:r8>9007199254740992</vt:r8></property>',
    '<property name="text"><vt:lpwstr>{"integer":9007199254740993}</vt:lpwstr></property>',
    '</Properties>',
  ].join("");
  const doc = new Document(makeXlsx("label", 1, 2, null, [
    ["docProps/custom.xml", xml],
    ["docProps/core.xml", "<coreProperties><revision>9007199254740993</revision></coreProperties>"],
    ["docProps/app.xml", "<Properties><TotalTime>9223372036854775807</TotalTime></Properties>"],
  ]));
  try {
    const properties = doc.info().properties;
    assert.equal(properties.revision, "9007199254740993");
    assert.equal(properties.totalEditingMinutes, "9223372036854775807");
    assert.deepEqual(properties.customProperties, {
      safe: { integer: Number.MAX_SAFE_INTEGER }, next: { integer: "9007199254740993" },
      min: { integer: "-9223372036854775808" }, max: { unsignedInteger: "18446744073709551615" },
      float: { double: 9007199254740992 }, text: { string: '{"integer":9007199254740993}' },
    });
  } finally {
    doc.close();
  }
});

test("conversion returns bytes and warnings together and honors the password", () => {
  const doc = new Document(makeXlsx("total", 5, 8, "B1+C1"));
  try {
    doc.recalculate();
    const { data, issues } = doc.conversion("csv");
    assert.ok(Buffer.isBuffer(data));
    assert.match(data.toString(), /total,5,8,13/);
    assert.ok(issues.some(issue => issue.code === "CSV_FORMULAS_AS_VALUES"));
    assert.equal(detectFormat(doc.conversion("xlsx", { password: "pw" }).data), "encrypted-ooxml");
    failure(StatusCode.UNSUPPORTED, () => doc.conversion("docx"));
    failure(StatusCode.INVALID_ARG, () => doc.conversion("xlsx", { passwrod: "pw" }));
  } finally {
    doc.close();
  }
});

test("formats resolve as in the other bindings", () => {
  const { OK, UNSUPPORTED, INVALID_ARG } = StatusCode;
  const doc = new Document(makeXlsx("x", 1));
  const status = fn => {
    try { fn(); return OK; } catch (error) { return error.code; }
  };
  for (const [name, convert, render] of [
    ["xlsx", OK, UNSUPPORTED], [".CSV", OK, UNSUPPORTED], ["Markdown", OK, UNSUPPORTED], ["text", OK, UNSUPPORTED],
    ["docx", UNSUPPORTED, UNSUPPORTED], ["jpg", OK, OK], ["JPEG", OK, OK], ["htm", OK, OK],
    ["nope", INVALID_ARG, INVALID_ARG], ["", INVALID_ARG, INVALID_ARG],
  ]) {
    assert.equal(status(() => doc.convert(name)), convert, name);
    assert.equal(status(() => doc.export(name, { scale: 0.25 })), render, name);
    assert.equal(status(() => doc.conversionIssues(name)), convert === INVALID_ARG ? INVALID_ARG : OK, name);
  }
  doc.close();
});

test("CSV options and the choice of a worksheet", () => {
  // The Swift, C and Python tests use the same text and expect the same results.
  const text = Buffer.from("code;note;amount\n007;'=1+1;-5\n");
  const doc = new Document(text, { csv: { separator: ";", unescapesProtectedFormulas: true } });
  assert.deepEqual(doc.getRange("A2:C2"), [["007", "=1+1", "-5"]]);
  assert.equal(doc.convert("csv").toString(), "code,note,amount\r\n007,'=1+1,-5");
  const { data, issues } = doc.conversion("csv", { sheet: "SHEET1", csv: { separator: "|", formulaEscaping: "none" } });
  assert.deepEqual([data.toString(), issues], ["code|note|amount\r\n007|=1+1|-5", []]);
  for (const options of [
    { sheet: 1 }, { sheet: "x" }, { sheet: true }, { sheet: NaN }, { csv: { seperator: ";" } }, { csv: [] },
    { csv: { separator: ";;" } }, { csv: { infersTypes: "no" } }, { csv: { formulaEscaping: "some" } },
    ...[null, NaN, Infinity, () => ";", 1n, Symbol("x")].flatMap(wrong => [{ csv: { separator: wrong } }, { csv: { infersTypes: wrong } }]),
  ]) failure(StatusCode.INVALID_ARG, () => doc.convert("csv", options));
  failure(StatusCode.INVALID_ARG, () => doc.convert("ods", { sheet: 0 }));
  doc.close();
  const literal = new Document(text, { csv: { separator: ";", infersTypes: false } });
  assert.equal(literal.convert("csv").toString(), "code,note,amount\r\n007,''=1+1,'-5");
  assert.equal(literal.convert("csv", { csv: { formulaEscaping: "formulasOnly" } }).toString(), "code,note,amount\r\n007,''=1+1,-5");
  literal.close();
  const named = new Document(Buffer.from("sep=;\na;b"), { csv: { readsSeparatorLine: true } });
  assert.equal(named.convert("csv").toString(), "a,b");
  named.close();
  failure(StatusCode.FILE_TYPE, () => new Document(makeXlsx("x", 1), { csv: {} }));

  const book = new Document(fileURLToPath(new URL("../../../Tests/SwiftOfficeTests/Fixtures/ms_excel_mac.xlsx", import.meta.url)));
  assert.deepEqual(book.sheetNames(), ["Formulas", "Dashboard"]);
  assert.ok(book.conversion("csv").issues.some(issue => issue.code === "CSV_FIRST_SHEET_ONLY"));
  for (const sheet of [1, "dashboard"]) {
    const result = book.conversion("csv", { sheet });
    assert.match(result.data.toString(), /^Segment,ARR\r\n/);
    assert.ok(result.issues.every(issue => issue.location.sheet === 1));
  }
  assert.deepEqual(book.getRange("A1:B1", 1), [["Segment", "ARR"]]);
  book.close();
});

test("ranges, rows and typed cells", () => {
  const doc = new Document(makeXlsx("x", 1));
  doc.setRows("Z2", [["Header", 42], ["=A1", 2.5]]);
  assert.deepEqual(doc.getRange("$z$2:AA3"), [["Header", "42"], ["=A1", "2.5"]]);
  assert.equal(doc.readCell("Z3").formula, null);
  for (const range of ["B2:A1", "A0:A1", "A1", "A1:B2:C3", "A1:XFE1", undefined, ["A1:B1"]]) {
    failure(StatusCode.INVALID_ARG, () => doc.getRange(range));
  }
  failure(StatusCode.LIMIT, () => doc.getRange("A1:XFD1048576"));
  for (const value of [NaN, true, null, "x".repeat(32_768), "a\0b"]) {
    failure(StatusCode.INVALID_ARG, () => doc.setRows("A1", [[99], [value]]));
    assert.equal(doc.getCell("A1"), "x");
  }
  for (const rows of ["text", [1], [[1, 2]]]) failure(StatusCode.INVALID_ARG, () => doc.setRows("XFD1", rows));

  doc.setCellBool("B2", true);
  assert.equal(doc.readCell("B2").value, true);
  for (const [value, expected] of [
    ["2026-02-15", "2026-02-15T00:00:00Z"],
    [new Date(Date.UTC(2026, 1, 15, 13, 14, 15, 500)), "2026-02-15T13:14:15.500Z"],
    [new Date("2026-02-15T00:00:00.001Z"), "2026-02-15T00:00:00.001Z"], ["2026-02-15T13:14:15.123Z", "2026-02-15T13:14:15.123Z"],
    ["2026-02-15T13:14:15+09:00", "2026-02-15T04:14:15Z"],
  ]) {
    doc.setCellDate("C2", value);
    const cell = doc.readCell("C2");
    assert.deepEqual([cell.type, cell.value], ["date", expected]);
  }
  const reopened = new Document(doc.saveBytes());
  assert.equal(reopened.readCell("C2").value, "2026-02-15T04:14:15Z");
  reopened.close();
  doc.setCellBlank("B2");
  assert.equal(doc.readCell("B2").type, "blank");
  failure(StatusCode.INVALID_ARG, () => doc.setCellBool("B2", 1));
  for (const wrong of [new Date(NaN), 1771113600, "15.02.2026", "9999-12-31T23:30:00-01:00"]) {
    failure(StatusCode.INVALID_ARG, () => doc.setCellDate("C2", wrong));
  }
  doc.setCellFormula("D2", "1+");
  const [issue] = doc.validate().issues;
  assert.deepEqual([issue.code, issue.location.cell], ["XLSX_INVALID_FORMULA", "D2"]);
  doc.setRows("A1", []);
  doc.close();
  failure(StatusCode.INVALID_ARG, () => doc.setRows("A1", []));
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
  for (const [format, header] of [["pdf", "%PDF-1.4"], ["pdf-tagged", "%PDF-1.7"], ["svg", "<svg"], ["html", "<!doctype"], ["png", "\x89PNG"], ["jpeg", "\xff\xd8"]]) {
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
