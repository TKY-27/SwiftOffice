import { existsSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

export const StatusCode = Object.freeze({
  OK: 0, INVALID_ARG: 1, FILE_ACCESS: 2, FILE_TYPE: 3, DAMAGED: 4, PASSWORD_REQUIRED: 5,
  WRONG_PASSWORD: 6, MACROS: 7, LIMIT: 8, UNSUPPORTED: 9, CONTENT: 10, SYSTEM: 11,
  UNSUPPORTED_ENCRYPTION: 12, UNSUPPORTED_PICTURE: 13,
});

export class SwiftOfficeError extends Error {
  constructor(message, code = StatusCode.INVALID_ARG, options) {
    super(message, options);
    this.name = "SwiftOfficeError";
    this.code = code;
  }
}

function load() {
  const name = process.platform === "darwin" ? "libSwiftOfficeC.dylib"
    : process.platform === "win32" ? "SwiftOfficeC.dll" : "libSwiftOfficeC.so";
  const root = fileURLToPath(new URL("../", import.meta.url));
  const checkout = join(root, "../..");
  const dirs = [join(root, "prebuilds", process.platform + "-" + process.arch), join(root, "native")];
  // Never load a library relative to the caller's working directory.
  if (existsSync(join(checkout, "Package.swift"))) {
    dirs.push(join(checkout, ".build/release"), join(checkout, ".build/debug"));
  }
  const paths = dirs.flatMap(dir => [join(dir, "swiftoffice.node"), join(dir, name)]);
  const lib = process.env.SWIFTOFFICE_LIB_PATH || paths.find(existsSync);
  if (!lib) throw new SwiftOfficeError("Set SWIFTOFFICE_LIB_PATH to the SwiftOfficeC library.", StatusCode.FILE_ACCESS);
  const mod = { exports: {} };
  try {
    process.dlopen(mod, lib);
    if (typeof mod.exports.call !== "function") throw new Error("Incompatible SwiftOfficeC library.");
    return mod.exports.call;
  } catch (cause) {
    throw new SwiftOfficeError(cause.message, StatusCode.FILE_ACCESS, { cause });
  }
}

let native;
function call(op, ...args) {
  native ??= load();
  try {
    return native(op, ...args);
  } catch (cause) {
    throw new SwiftOfficeError(cause.message, Number(cause.code) || StatusCode.SYSTEM, { cause });
  }
}

function bytes(data) {
  if (data instanceof ArrayBuffer) return Buffer.from(data);
  if (data instanceof Uint8Array) return Buffer.from(data.buffer, data.byteOffset, data.byteLength);
  throw new SwiftOfficeError("Expected a Buffer, Uint8Array or ArrayBuffer.");
}

function record(value, validate) {
  if (!value || typeof value !== "object" || ![null, Object.prototype].includes(Object.getPrototypeOf(value))
      || !Object.values(value).every(validate)) throw new SwiftOfficeError("Invalid object or value.");
  return JSON.stringify(value);
}

function options(value = {}, allowed) {
  if (!value || typeof value !== "object" || ![null, Object.prototype].includes(Object.getPrototypeOf(value))) {
    throw new SwiftOfficeError("Expected an options object.");
  }
  for (const key of Reflect.ownKeys(value)) {
    if (!allowed.includes(key)) throw new SwiftOfficeError(`Unknown option '${String(key)}'.`);
  }
  return value;
}

const CSV_TYPES = {
  separator: "string", infersTypes: "boolean", formulaEscaping: "string", unescapesProtectedFormulas: "boolean",
  readsSeparatorLine: "boolean",
};

// The C library checks the values. JSON would lose some wrong types, such as NaN and functions.
function csvOptions(csv, sheet) {
  if (csv === undefined && sheet === undefined) return undefined;
  if (sheet !== undefined && typeof sheet !== "string" && !Number.isInteger(sheet)) {
    throw new SwiftOfficeError("Expected a sheet index or name.");
  }
  const values = { ...options(csv, Object.keys(CSV_TYPES)) };
  for (const [key, value] of Object.entries(values)) {
    if (value !== undefined && typeof value !== CSV_TYPES[key]) {
      throw new SwiftOfficeError(`The CSV option '${key}' must be a ${CSV_TYPES[key]}.`);
    }
  }
  return JSON.stringify({ ...values, [typeof sheet === "string" ? "sheetName" : "sheetIndex"]: sheet });
}

const MAX_ROW = 1_048_576, MAX_COLUMN = 16_384;

function address(a1) {
  const match = typeof a1 === "string" && /^\$?([a-z]{1,3})\$?([1-9][0-9]{0,6})$/i.exec(a1);
  if (!match) throw new SwiftOfficeError("Expected an A1 cell address.");
  let column = 0;
  for (const letter of match[1].toUpperCase()) column = column * 26 + letter.charCodeAt(0) - 64;
  const row = Number(match[2]);
  if (row > MAX_ROW || column > MAX_COLUMN) throw new SwiftOfficeError("Cell outside the Excel grid.");
  return { row, column };
}

function columnName(index) {
  let name = "";
  for (; index > 0; index = Math.floor((index - 1) / 26)) name = String.fromCharCode(65 + (index - 1) % 26) + name;
  return name;
}

function read(op, data, opts) {
  const allowed = op === "open" || op === "openFile"
    ? ["password", "allowMacros", "limits", "filename", "csv"] : ["password", "limits"];
  const { password, allowMacros = false, limits = {}, filename, csv } = options(opts, allowed);
  return call(op, op === "openFile" ? data : bytes(data), password, allowMacros,
    record(limits, Number.isSafeInteger), filename, csvOptions(csv));
}

export function version() { return call("version"); }
export function detectFormat(data, options) { return read("detect", data, options); }
export function inspect(data, options) { return JSON.parse(read("inspect", data, options)); }
export function decrypt(data, password) { return call("decrypt", bytes(data), password); }

export class Document {
  #handle;
  constructor(input, options) {
    this.#handle = read(typeof input === "string" ? "openFile" : "open", input, options);
  }

  close() {
    if (this.#handle) call("close", this.#handle);
    this.#handle = undefined;
  }

  [Symbol.dispose]() { this.close(); }
  get format() { return call("format", this.#handle); }
  get pageCount() { return call("pageCount", this.#handle); }
  info() {
    // Node 20 lacks the JSON.parse reviver's source text. Quote unsafe integer fields before parsing.
    const json = call("info", this.#handle);
    return JSON.parse(json.replace(/(?<!\\)("(?:integer|unsignedInteger|revision|totalEditingMinutes)"\s*:\s*)(-?\d{16,})(?=\s*[,}])/g,
      (field, key, digits) => Number.isSafeInteger(Number(digits)) ? field : key + '"' + digits + '"'));
  }
  conversionIssues(extension) { return JSON.parse(call("conversionIssues", this.#handle, extension)); }
  validate() { return JSON.parse(call("validate", this.#handle)); }
  diff(other) {
    if (!(other instanceof Document)) throw new SwiftOfficeError("Expected another document.");
    return JSON.parse(call("diff", this.#handle, other.#handle));
  }
  placeholders() { return JSON.parse(call("placeholders", this.#handle)); }
  search(text, opts) {
    const { caseSensitive = false } = options(opts, ["caseSensitive"]);
    return JSON.parse(call("search", this.#handle, text, caseSensitive));
  }
  extractText(opts) {
    const { markdown = false, includeNotes = false } = options(opts, ["markdown", "includeNotes"]);
    return call("extract", this.#handle, markdown, includeNotes);
  }
  replaceText(replacements) {
    return call("replace", this.#handle, record(replacements, v => typeof v === "string"));
  }
  export(format = "pdf", opts) {
    const { page = /^[. ]*(pdf[a-z0-9-]*|html?)[. ]*$/i.test(format) ? -1 : 0, scale = 2, quality = 0.9 } =
      options(opts, ["page", "scale", "quality"]);
    return call("export", this.#handle, format, page, scale, quality);
  }
  convert(extension, opts) {
    const { password, sheet, csv } = options(opts, ["password", "sheet", "csv"]);
    return call("convert", this.#handle, extension, password, csvOptions(csv, sheet));
  }
  conversion(extension, opts) {
    const { password, sheet, csv } = options(opts, ["password", "sheet", "csv"]);
    const { data, issues } = call("convertWithIssues", this.#handle, extension, password, csvOptions(csv, sheet));
    return { data, issues: JSON.parse(issues) };
  }
  saveBytes(password) { return call("save", this.#handle, password); }
  sanitize(profile = "standard") { return JSON.parse(call("sanitize", this.#handle, profile)); }
  recalculate() { return JSON.parse(call("recalculate", this.#handle)); }
  sheetNames() { return JSON.parse(call("sheetNames", this.#handle)); }
  getCell(a1, sheet = 0) { return call("getCell", this.#handle, a1, sheet); }
  readCell(a1, sheet = 0) { return JSON.parse(call("readCell", this.#handle, a1, sheet)); }
  getRange(a1, sheet = 0) {
    const [start, end, ...rest] = typeof a1 === "string" ? a1.split(":") : [];
    if (end === undefined || rest.length) throw new SwiftOfficeError("Expected an A1 range.");
    const first = address(start), last = address(end);
    if (last.row < first.row || last.column < first.column) {
      throw new SwiftOfficeError("Expected the top-left and bottom-right cells, in order.");
    }
    const rows = last.row - first.row + 1, columns = last.column - first.column + 1;
    if (rows * columns > 1_000_000) throw new SwiftOfficeError("Read at most 1,000,000 cells at once.", StatusCode.LIMIT);
    const names = Array.from({ length: columns }, (_, i) => columnName(first.column + i));
    return Array.from({ length: rows }, (_, i) => names.map(name => this.getCell(name + (first.row + i), sheet)));
  }
  setRows(start, rows, sheet = 0) {
    call("format", this.#handle); // A closed document also fails without any rows.
    const { row, column } = address(start);
    if (!Array.isArray(rows) || row + rows.length - 1 > MAX_ROW) {
      throw new SwiftOfficeError("Expected rows that fit in the Excel grid.");
    }
    // Check the entire input before changing the first cell.
    for (const values of rows) {
      if (!Array.isArray(values) || column + values.length - 1 > MAX_COLUMN) {
        throw new SwiftOfficeError("Expected columns that fit in the Excel grid.");
      }
      for (const value of values) {
        if (typeof value === "string" ? value.includes("\0") || value.length > 32_767 : !Number.isFinite(value)) {
          throw new SwiftOfficeError("Expected finite numbers, and strings without NUL of at most 32,767 UTF-16 code units.");
        }
      }
    }
    for (const [i, values] of rows.entries()) {
      for (const [j, value] of values.entries()) {
        const cell = columnName(column + j) + (row + i);
        if (typeof value === "string") this.setCellText(cell, value, sheet);
        else this.setCellNumber(cell, value, sheet);
      }
    }
  }
  setCellText(a1, value, sheet = 0) { call("setCellText", this.#handle, a1, sheet, value); }
  setCellNumber(a1, value, sheet = 0) { call("setCellNumber", this.#handle, a1, sheet, value); }
  setCellBool(a1, value, sheet = 0) { call("setCellBool", this.#handle, a1, sheet, value); }
  setCellDate(a1, value, sheet = 0) {
    if (value instanceof Date && Number.isNaN(value.getTime())) throw new SwiftOfficeError("Invalid date.");
    call("setCellDate", this.#handle, a1, sheet, value instanceof Date ? value.toISOString() : value);
  }
  setCellBlank(a1, sheet = 0) { call("setCellBlank", this.#handle, a1, sheet); }
  setCellFormula(a1, formula, sheet = 0) { call("setCellFormula", this.#handle, a1, sheet, formula); }
}
