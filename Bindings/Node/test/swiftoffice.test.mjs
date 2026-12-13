import assert from "node:assert/strict";
import test from "node:test";
import { deflateRawSync } from "node:zlib";
import {
  SwiftOfficeError,
  convert,
  decrypt,
  diff,
  encrypt,
  extractText,
  info,
  inspect,
  render,
  sanitize,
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
  for (const [name, xml] of entries) {
    const nb = Buffer.from(name),
      raw = Buffer.from(xml),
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

const makeXlsx = (label, num) =>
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
      `<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>${label}</t></is></c><c r="B1"><v>${num}</v></c></row></sheetData></worksheet>`,
    ],
  ]);

test("SwiftOffice Node SDK CLI & FFI dual-backend suite", () => {
  const a = makeXlsx("QuarterlyRevenue", 42),
    b = makeXlsx("UpdatedRevenue", 99);
  assert.ok(version().length > 0);
  assert.equal(typeof inspect(a), "object");
  assert.equal(typeof info(a), "object");
  assert.match(extractText(a), /QuarterlyRevenue/);

  assert.equal(render(a, { format: "pdf" }).subarray(0, 5).toString(), "%PDF-");
  assert.match(render(a, { format: "svg", page: 0 }).toString("utf8"), /<svg/);
  const png = render(a, { format: "png", page: 0, scale: 2 });
  assert.deepEqual(png.subarray(0, 4), Buffer.from([0x89, 0x50, 0x4e, 0x47]));
  assert.equal(convert(a, "pdf", { filename: "a.xlsx" }).subarray(0, 5).toString(), "%PDF-");

  const enc = encrypt(a, "node-pass!");
  assert.throws(() => decrypt(enc, "wrong"), SwiftOfficeError);
  assert.match(extractText(decrypt(enc, "node-pass!")), /QuarterlyRevenue/);

  const clean = sanitize(a);
  assert.ok(clean.data.length > 0 && typeof clean.report === "object");
  assert.equal(typeof diff(a, b), "object");

  globalThis.__swiftofficeFFI = { version: () => "1.0.0-ffi" };
  try {
    assert.equal(version(), "1.0.0-ffi");
  } finally {
    delete globalThis.__swiftofficeFFI;
  }
});
