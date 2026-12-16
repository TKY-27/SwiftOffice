import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { deflateRawSync } from "node:zlib";
import {
  SwiftOfficeError,
  backendMode,
  convert,
  convertDocument,
  decrypt,
  decryptDocument,
  detectFormat,
  diff,
  diffDocuments,
  encrypt,
  encryptDocument,
  exportDocument,
  extractText,
  info,
  inspect,
  recalculateWorkbook,
  render,
  replaceText,
  sanitize,
  sanitizeDocument,
  validate,
  version,
} from "../src/index.mjs";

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

test("SwiftOffice Node SDK native N-API & CLI parity, macro CDR, and schema contract suite", () => {
  const expectedMode = process.env.SWIFTOFFICE_FORCE_CLI === "1" ? "cli" : "napi";
  assert.equal(backendMode(), expectedMode);
  assert.ok(version().length > 0);

  // Reject multi-byte TypedArrays cleanly with TypeError
  assert.throws(() => detectFormat(new Uint16Array([0x504b, 0x0403])), TypeError);
  assert.throws(() => detectFormat(new Uint32Array([0x04034b50])), TypeError);

  const a = makeXlsx("Quarterly {{DEPT}}", 42, 8, "B1+C1");
  const b = makeXlsx("Updated {{DEPT}}", 99, 8, "B1+C1");

  // 1. Format detection, PackageInspectionReport schema & ValidationReport schema
  assert.equal(detectFormat(a), "xlsx");
  const inspection = inspect(a);
  assert.equal(typeof inspection, "object");
  assert.equal(inspection.isCFBContainer, false);
  assert.equal(inspection.isEncryptedOOXML, false);
  assert.equal(typeof inspection.verifiedSignatureDigests, "number");
  assert.equal(typeof inspection.failedSignatureDigests, "number");
  assert.equal(typeof inspection.verifiedSignatures, "number");
  assert.equal(typeof inspection.failedSignatures, "number");
  assert.ok(Array.isArray(inspection.signerSubjects));
  assert.equal("cryptographicallyValidSignatures" in inspection, false);
  assert.equal("encryptionInfo" in inspection, false);

  const summary = info(a);
  assert.equal(typeof summary, "object");

  const valReport = validate(a);
  assert.equal(valReport.valid, true);
  assert.equal(typeof valReport.errorCount, "number");
  assert.equal(typeof valReport.warningCount, "number");
  assert.ok(Array.isArray(valReport.issues));

  const invalidXlsx = makeXlsx("BadFormula", 10, 20, "SUM(1 + )");
  const badVal = validate(invalidXlsx);
  assert.equal(badVal.valid, false);
  assert.ok(badVal.errorCount >= 1);
  assert.equal(typeof badVal.issues[0].code, "string");
  assert.equal(typeof badVal.issues[0].severity, "string");
  assert.equal(typeof badVal.issues[0].message, "string");
  assert.equal(typeof badVal.issues[0].location, "object");

  assert.match(extractText(a), /Quarterly \{\{DEPT\}\}/);
  assert.match(extractText(a, { markdown: true }), /Quarterly \{\{DEPT\}\}/);

  // 2. Recalculate & Replace Text
  const recalced = recalculateWorkbook(a);
  assert.match(extractText(recalced), /50/);

  const replaced = replaceText(recalced, { "{{DEPT}}": "Finance" });
  assert.equal(replaced.count, 1);
  assert.match(extractText(replaced.data), /Quarterly Finance/);

  // 3. Export & Render
  assert.equal(exportDocument(a, { format: "pdf" }).subarray(0, 5).toString(), "%PDF-");
  assert.equal(render(a, { format: "pdf" }).subarray(0, 5).toString(), "%PDF-");
  assert.match(exportDocument(a, { format: "svg", page: 0 }).toString("utf8"), /<svg/);
  const png = exportDocument(a, { format: "png", page: 0, scale: 2 });
  assert.deepEqual(png.subarray(0, 4), Buffer.from([0x89, 0x50, 0x4e, 0x47]));
  assert.match(exportDocument(a, { format: "csv" }).toString("utf8"), /Quarterly/);

  // 4. Convert (ODF, PDF, and password-encrypted OOXML)
  const odsBytes = convertDocument(replaced.data, "ods");
  assert.equal(detectFormat(odsBytes), "ods");
  assert.match(extractText(odsBytes), /Quarterly Finance/);
  assert.equal(convert(a, "pdf").subarray(0, 5).toString(), "%PDF-");

  const encConverted = convertDocument(odsBytes, "xlsx", { outputPassword: "conv-secret!" });
  assert.equal(detectFormat(encConverted), "encrypted-ooxml");
  assert.equal(detectFormat(encConverted, { password: "conv-secret!" }), "xlsx");
  assert.match(extractText(encConverted, { password: "conv-secret!" }), /Quarterly Finance/);

  // 5. Encrypt, Decrypt & Encrypted PackageInspectionReport.encryptionMetadata
  const enc = encryptDocument(a, "node-pass!");
  assert.equal(encrypt(a, "node-pass!").length > 0, true);
  const encInspection = inspect(enc);
  assert.equal(encInspection.isEncryptedOOXML, true);
  assert.equal(encInspection.encryptionMetadata?.scheme, "agile");
  assert.equal(encInspection.encryptionMetadata?.keyBits, 256);
  assert.throws(() => decryptDocument(enc, "wrong"), SwiftOfficeError);
  assert.throws(() => decrypt(enc, "wrong"), SwiftOfficeError);
  assert.match(extractText(decryptDocument(enc, "node-pass!")), /Quarterly/);

  // 6. Sanitize profiles & Macro-enabled .xlsm Disarmament (CDR + allowMacros forwarding)
  for (const profile of ["standard", "strict", "government"]) {
    const clean = sanitizeDocument(a, { profile });
    assert.ok(clean.data.length > 0 && typeof clean.report === "object");
    if (profile === "government") {
      assert.equal(clean.report.performedCleanRoomRebuild, true);
    }
  }
  assert.ok(sanitize(a).data.length > 0);

  const xlsmA = makeMacroXlsm("MacroBook {{UNIT}}", 15, 25);
  const xlsmB = makeMacroXlsm("MacroBook {{UNIT}}", 30, 25);
  assert.equal(inspect(xlsmA).hasVBAMacros, true);
  assert.throws(() => extractText(xlsmA), SwiftOfficeError);
  assert.throws(() => validate(xlsmA), SwiftOfficeError);

  assert.equal(validate(xlsmA, { allowMacros: true }).valid, true);
  assert.match(extractText(xlsmA, { allowMacros: true }), /MacroBook/);
  const xlsmRecalced = recalculateWorkbook(xlsmA, { allowMacros: true });
  assert.match(extractText(xlsmRecalced, { allowMacros: true }), /40/);
  const xlsmReplaced = replaceText(xlsmRecalced, { "{{UNIT}}": "Ops" }, { allowMacros: true });
  assert.equal(xlsmReplaced.count, 1);
  assert.match(exportDocument(xlsmReplaced.data, { format: "csv", allowMacros: true }).toString("utf8"), /Ops/);
  assert.equal(
    convertDocument(xlsmReplaced.data, "xlsx", { allowMacros: true }).length > 0,
    true
  );
  assert.equal(diffDocuments(xlsmA, xlsmB, { allowMacros: true }).isIdentical, false);

  // `.government` CDR disarms `.xlsm` -> `.xlsx` without requiring explicit `allowMacros: true`
  const disarmed = sanitizeDocument(xlsmA, { profile: "government" });
  assert.equal(disarmed.report.performedCleanRoomRebuild, true);
  assert.equal(inspect(disarmed.data).hasVBAMacros, false);
  assert.equal(detectFormat(disarmed.data), "xlsx");
  assert.match(extractText(disarmed.data), /MacroBook/);

  // 7. Myers LCS Diff
  const d = diffDocuments(a, b);
  assert.equal(d.isIdentical, false);
  assert.ok(Array.isArray(d.entries) && d.entries.length >= 1);
  assert.equal(diff(a, a).isIdentical, true);

  // 8. Wave 6A: Subarray / non-zero byteOffset Buffer & Uint8Array views
  const paddedBuf = Buffer.from([0xff, 0xff, ...a, 0xff]);
  const subBuf = paddedBuf.subarray(2, 2 + a.length);
  assert.equal(detectFormat(subBuf), "xlsx");
  assert.match(extractText(subBuf), /Quarterly \{\{DEPT\}\}/);

  const rawAb = new ArrayBuffer(a.length + 3);
  const abView = new Uint8Array(rawAb);
  abView.set([0xff, 0xff], 0);
  abView.set(a, 2);
  abView[2 + a.length] = 0xff;
  const subUint8 = new Uint8Array(rawAb, 2, a.length);
  assert.equal(detectFormat(subUint8), "xlsx");
  assert.match(extractText(subUint8), /Quarterly \{\{DEPT\}\}/);

  // 9. Wave 6A: Empty `{}` and `"A=B"` replacement keys, info/extractText exact parity & Int32 validation
  const eqDoc = makeXlsx("Token A=B here", 10, 5);
  const noopRep = replaceText(eqDoc, {});
  assert.equal(noopRep.count, 0);
  const eqRep = replaceText(eqDoc, { "A=B": "C=D" });
  assert.equal(eqRep.count, 1);
  assert.equal(extractText(eqRep.data), "Sheet1\nToken C=D here\t10\t5");

  const infoObj = info(a);
  assert.equal(infoObj.byteSize, a.length);
  assert.equal("path" in infoObj, false);
  assert.deepEqual(Object.keys(infoObj).sort(), ["byteSize", "pageCount", "properties", "summary"]);

  assert.throws(() => exportDocument(a, { format: "svg", page: -1 }), SwiftOfficeError);
  assert.throws(() => exportDocument(a, { format: "png", page: 1.5 }), SwiftOfficeError);
  assert.throws(() => exportDocument(a, { format: "pdf", page: Number.NaN }), SwiftOfficeError);
  assert.throws(() => exportDocument(a, { format: "pdf", page: 5_000_000_000 }), SwiftOfficeError);
  assert.throws(() => exportDocument(a, { format: "png", scale: -1 }), SwiftOfficeError);

  // 10. Wave 6A: Macro-enabled encryptDocument, decryptDocument & password-authenticated inspect
  assert.throws(() => encryptDocument(xlsmA, "macro-lock!"), SwiftOfficeError);
  const encXlsm = encryptDocument(xlsmA, "macro-lock!", { allowMacros: true });
  assert.equal(inspect(encXlsm).isEncryptedOOXML, true);
  const decInspected = inspect(encXlsm, { password: "macro-lock!" });
  assert.equal(decInspected.isEncryptedOOXML, false);
  assert.equal(decInspected.hasVBAMacros, true);
  assert.throws(() => decryptDocument(encXlsm, "macro-lock!"), SwiftOfficeError);
  const decXlsm = decryptDocument(encXlsm, "macro-lock!", { allowMacros: true });
  assert.match(extractText(decXlsm, { allowMacros: true }), /MacroBook/);
});

if (process.env.SWIFTOFFICE_FORCE_CLI !== "1" && process.env.SWIFTOFFICE_DISABLE_NAPI !== "1") {
  test("SwiftOffice Node SDK explicit CLI fallback & SWIFTOFFICE_REQUIRE_NAPI guard", () => {
    const testFile = fileURLToPath(import.meta.url);
    const cliEnv = { ...process.env, SWIFTOFFICE_FORCE_CLI: "1", SWIFTOFFICE_DISABLE_NAPI: "1" };
    delete cliEnv.SWIFTOFFICE_REQUIRE_NAPI;
    delete cliEnv.NODE_TEST_CONTEXT;
    execFileSync(process.execPath, ["--test", testFile], {
      env: cliEnv,
      stdio: "pipe",
    });

    assert.throws(
      () =>
        execFileSync(
          process.execPath,
          ["--input-type=module", "-e", 'import { backendMode } from "./Bindings/Node/src/index.mjs"; backendMode();'],
          {
            cwd: fileURLToPath(new URL("../../../", import.meta.url)),
            env: { ...process.env, SWIFTOFFICE_FORCE_CLI: "1", SWIFTOFFICE_REQUIRE_NAPI: "1" },
            stdio: "pipe",
          }
        ),
      Error
    );
  });
}
