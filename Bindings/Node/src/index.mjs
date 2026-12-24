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

function read(op, data, opts) {
  const allowed = op === "open" || op === "openFile"
    ? ["password", "allowMacros", "limits", "filename"] : ["password", "limits"];
  const { password, allowMacros = false, limits = {}, filename } = options(opts, allowed);
  return call(op, op === "openFile" ? data : bytes(data), password, allowMacros,
    record(limits, Number.isSafeInteger), filename);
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
  info() { return JSON.parse(call("info", this.#handle)); }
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
    const { page = ["pdf", "html"].includes(String(format).toLowerCase()) ? -1 : 0, scale = 2, quality = 0.9 } =
      options(opts, ["page", "scale", "quality"]);
    return call("export", this.#handle, format, page, scale, quality);
  }
  convert(extension, opts) {
    const { password } = options(opts, ["password"]);
    return call("convert", this.#handle, extension, password);
  }
  saveBytes(password) { return call("save", this.#handle, password); }
  sanitize(profile = "standard") { return JSON.parse(call("sanitize", this.#handle, profile)); }
  recalculate() { return JSON.parse(call("recalculate", this.#handle)); }
  getCell(a1, sheet = 0) { return call("getCell", this.#handle, a1, sheet); }
  readCell(a1, sheet = 0) { return JSON.parse(call("readCell", this.#handle, a1, sheet)); }
  setCellText(a1, value, sheet = 0) { call("setCellText", this.#handle, a1, sheet, value); }
  setCellNumber(a1, value, sheet = 0) { call("setCellNumber", this.#handle, a1, sheet, value); }
  setCellFormula(a1, formula, sheet = 0) { call("setCellFormula", this.#handle, a1, sheet, formula); }
}
