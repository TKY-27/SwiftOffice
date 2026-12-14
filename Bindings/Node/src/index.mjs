import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

export class SwiftOfficeError extends Error {
  constructor(message, cause, code) {
    super(message, cause ? { cause } : undefined);
    this.name = "SwiftOfficeError";
    if (code) this.code = code;
  }
}

const REPO_ROOT = fileURLToPath(new URL("../../../", import.meta.url));
const EXE = process.platform === "win32" ? "swiftoffice.exe" : "swiftoffice";
const LIB_NAME =
  process.platform === "darwin"
    ? "libSwiftOfficeC.dylib"
    : process.platform === "win32"
      ? "SwiftOfficeC.dll"
      : "libSwiftOfficeC.so";

let cachedAddon = undefined;

function resolveNativeLibraryPath() {
  if (process.env.SWIFTOFFICE_LIB_PATH && fs.existsSync(process.env.SWIFTOFFICE_LIB_PATH)) {
    return process.env.SWIFTOFFICE_LIB_PATH;
  }
  for (const root of [process.cwd(), REPO_ROOT]) {
    for (const cfg of ["release", "debug"]) {
      const direct = path.join(root, ".build", cfg, LIB_NAME);
      if (fs.existsSync(direct)) return direct;
    }
    const buildDir = path.join(root, ".build");
    if (fs.existsSync(buildDir)) {
      try {
        for (const entry of fs.readdirSync(buildDir, { withFileTypes: true })) {
          if (!entry.isDirectory()) continue;
          for (const cfg of ["release", "debug"]) {
            const nested = path.join(buildDir, entry.name, cfg, LIB_NAME);
            if (fs.existsSync(nested)) return nested;
          }
        }
      } catch {
        // Ignore unreadable build subdirectories
      }
    }
  }

  const envPathVars = [
    process.env.DYLD_LIBRARY_PATH,
    process.env.LD_LIBRARY_PATH,
    process.platform === "win32" ? process.env.PATH : null,
  ];
  for (const rawList of envPathVars) {
    if (!rawList) continue;
    for (const dir of rawList.split(path.delimiter)) {
      if (!dir) continue;
      const candidate = path.join(dir, LIB_NAME);
      if (fs.existsSync(candidate)) return candidate;
    }
  }

  const systemDirs = ["/opt/homebrew/lib", "/usr/local/lib", "/usr/lib", "/usr/lib64"];
  for (const dir of systemDirs) {
    const candidate = path.join(dir, LIB_NAME);
    if (fs.existsSync(candidate)) return candidate;
  }
  return null;
}

function getNativeAddon() {
  if (process.env.SWIFTOFFICE_FORCE_CLI === "1") {
    if (process.env.SWIFTOFFICE_REQUIRE_NAPI === "1") {
      throw new SwiftOfficeError(
        "SWIFTOFFICE_REQUIRE_NAPI=1 conflicts with SWIFTOFFICE_FORCE_CLI=1.",
        null,
        "SWIFTOFFICE_ERR_IO"
      );
    }
    return null;
  }
  if (cachedAddon === undefined) {
    const libPath = resolveNativeLibraryPath();
    if (!libPath) {
      cachedAddon = null;
    } else {
      try {
        const mod = { exports: {} };
        process.dlopen(mod, libPath);
        cachedAddon = mod.exports;
      } catch {
        cachedAddon = null;
      }
    }
  }
  if (!cachedAddon && process.env.SWIFTOFFICE_REQUIRE_NAPI === "1") {
    throw new SwiftOfficeError(
      `SWIFTOFFICE_REQUIRE_NAPI=1 is set, but ${LIB_NAME} could not be loaded.`,
      null,
      "SWIFTOFFICE_ERR_IO"
    );
  }
  return cachedAddon;
}

function resolveCli() {
  if (process.env.SWIFTOFFICE_CLI_PATH) return process.env.SWIFTOFFICE_CLI_PATH;
  for (const root of [process.cwd(), REPO_ROOT]) {
    for (const cfg of ["release", "debug"]) {
      const p = path.join(root, ".build", cfg, EXE);
      if (fs.existsSync(p)) return p;
    }
  }
  return EXE;
}

function toBuffer(input) {
  if (typeof input === "string") {
    try {
      return fs.readFileSync(input);
    } catch (err) {
      throw new SwiftOfficeError(`Failed to read file '${input}': ${err.message}`, err, "SWIFTOFFICE_ERR_IO");
    }
  }
  if (Buffer.isBuffer(input)) return input;
  if (
    input instanceof Uint8Array ||
    input instanceof Uint8ClampedArray ||
    input instanceof Int8Array
  ) {
    return Buffer.from(input.buffer, input.byteOffset, input.byteLength);
  }
  if (ArrayBuffer.isView(input)) {
    throw new TypeError(
      "Expected Buffer, 1-byte Uint8Array, or ArrayBuffer; multi-byte TypedArrays are not supported."
    );
  }
  if (input instanceof ArrayBuffer) return Buffer.from(input);
  throw new SwiftOfficeError(
    "Expected file path string, Buffer, Uint8Array, or ArrayBuffer.",
    null,
    "SWIFTOFFICE_ERR_INVALID_ARG"
  );
}

function invokeNative(fn) {
  try {
    return fn();
  } catch (err) {
    if (err instanceof SwiftOfficeError || err instanceof TypeError) throw err;
    throw new SwiftOfficeError(err?.message || String(err), err, err?.code);
  }
}

function buildCliEnv(opts) {
  const env = { ...process.env };
  delete env.SWIFTOFFICE_PASSWORD;
  delete env.SWIFTOFFICE_OUTPUT_PASSWORD;
  if (opts?.password != null && opts.password !== "") {
    env.SWIFTOFFICE_PASSWORD = String(opts.password);
  }
  if (opts?.outputPassword != null && opts.outputPassword !== "") {
    env.SWIFTOFFICE_OUTPUT_PASSWORD = String(opts.outputPassword);
  }
  return env;
}

function runCli(args, { stdinBuffer = null, opts = null, allowExit1WithStdout = false } = {}) {
  try {
    return execFileSync(resolveCli(), args, {
      input: stdinBuffer ?? undefined,
      env: buildCliEnv(opts),
      stdio: [stdinBuffer != null ? "pipe" : "ignore", "pipe", "pipe"],
      maxBuffer: 128 * 1024 * 1024,
    });
  } catch (err) {
    if (allowExit1WithStdout && err?.status === 1 && err?.stdout && err.stdout.length > 0) {
      return Buffer.from(err.stdout);
    }
    const stderr = err?.stderr ? err.stderr.toString("utf8").trim() : "";
    throw new SwiftOfficeError(stderr || err.message || "swiftoffice CLI failed", err);
  }
}

function withTempDir(fn) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "swiftoffice-"));
  try {
    return fn(dir);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

const macroFlags = (opts) => (opts?.allowMacros ? ["--allow-macros"] : []);

export function backendMode() {
  return getNativeAddon() ? "napi" : "cli";
}

export function version() {
  const addon = getNativeAddon();
  if (addon) return invokeNative(() => addon.version());
  return runCli(["--version"]).toString("utf8").replace(/^swiftoffice\s+/i, "").trim();
}

export function detectFormat(input, opts = {}) {
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) return invokeNative(() => addon.detectFormat(buf, opts.password ?? null));
  if (opts.password) {
    const summary = info(buf, opts);
    return summary?.summary?.variant ?? summary?.summary?.format ?? "unknown";
  }
  const rep = inspect(buf, opts);
  if (rep?.isEncryptedOOXML) return "encrypted-ooxml";
  if (rep?.detectedFormat) return rep.detectedFormat;
  const summary = info(buf, { ...opts, allowMacros: true });
  return summary?.summary?.variant ?? summary?.summary?.format ?? "unknown";
}

export function inspect(input, opts = {}) {
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon && !opts.password) {
    return invokeNative(() => JSON.parse(addon.inspect(buf)));
  }
  if (addon && opts.password) {
    return invokeNative(() => {
      const plain = addon.decryptDocument(buf, String(opts.password));
      return JSON.parse(addon.inspect(plain));
    });
  }
  return JSON.parse(runCli(["inspect", "--json", "-"], { stdinBuffer: buf, opts }).toString("utf8"));
}

export function info(input, opts = {}) {
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) {
    return invokeNative(() => JSON.parse(addon.info(buf, opts.password ?? null, Boolean(opts.allowMacros))));
  }
  return JSON.parse(
    runCli(["info", "--json", ...macroFlags(opts), "-"], { stdinBuffer: buf, opts }).toString("utf8")
  );
}

export function validate(input, opts = {}) {
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) {
    return invokeNative(() => JSON.parse(addon.validate(buf, opts.password ?? null, Boolean(opts.allowMacros))));
  }
  const arr = JSON.parse(
    runCli(["validate", "--json", ...macroFlags(opts), "-"], {
      stdinBuffer: buf,
      opts,
      allowExit1WithStdout: true,
    }).toString("utf8")
  );
  const first = Array.isArray(arr) ? arr[0] : arr;
  return {
    valid: Boolean(first?.valid),
    errorCount: Number(first?.errorCount ?? 0),
    warningCount: Number(first?.warningCount ?? 0),
    issues: Array.isArray(first?.issues) ? first.issues : [],
  };
}

export function extractText(input, opts = {}) {
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) {
    return invokeNative(() =>
      addon.extractText(
        buf,
        opts.password ?? null,
        Boolean(opts.markdown),
        opts.includeNotes !== undefined ? Boolean(opts.includeNotes) : true,
        Boolean(opts.allowMacros)
      )
    );
  }
  const args = ["text", ...macroFlags(opts)];
  if (opts.markdown) args.push("--markdown");
  if (opts.includeNotes !== false) args.push("--notes");
  args.push("-");
  return runCli(args, { stdinBuffer: buf, opts }).toString("utf8");
}

export function exportDocument(input, opts = {}) {
  const format = String(opts.format ?? "pdf").toLowerCase();
  const page = opts.page != null ? Number(opts.page) : -1;
  const scale = opts.scale != null ? Number(opts.scale) : 2.0;
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) {
    return invokeNative(() =>
      Buffer.from(
        addon.exportDocument(buf, format, opts.password ?? null, page, scale, Boolean(opts.allowMacros))
      )
    );
  }
  const args = ["export", "-", "--format", format, "-o", "-", ...macroFlags(opts)];
  if (page >= 0) args.push("--page", String(page + 1));
  if (opts.scale != null) args.push("--scale", String(scale));
  return Buffer.from(runCli(args, { stdinBuffer: buf, opts }));
}

export function render(input, opts = {}) {
  return exportDocument(input, opts);
}

export function convertDocument(input, targetFormat = "pdf", opts = {}) {
  const cleanFmt = String(targetFormat).replace(/^\./, "").toLowerCase();
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) {
    return invokeNative(() =>
      Buffer.from(
        addon.convertDocument(
          buf,
          cleanFmt,
          opts.password ?? null,
          opts.outputPassword ?? null,
          Boolean(opts.allowMacros)
        )
      )
    );
  }
  return Buffer.from(
    runCli(["convert", "-", "--to", cleanFmt, "-o", "-", ...macroFlags(opts)], {
      stdinBuffer: buf,
      opts,
    })
  );
}

export function convert(input, targetFormat = "pdf", opts = {}) {
  return convertDocument(input, targetFormat, opts);
}

export function encryptDocument(input, password, opts = {}) {
  if (!password) {
    throw new SwiftOfficeError("Encryption password must not be empty.", null, "SWIFTOFFICE_ERR_INVALID_ARG");
  }
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) {
    return invokeNative(() => Buffer.from(addon.encryptDocument(buf, String(password))));
  }
  return Buffer.from(
    runCli(["encrypt", "-", "-o", "-", ...macroFlags(opts)], {
      stdinBuffer: buf,
      opts: { ...opts, password: String(password) },
    })
  );
}

export function encrypt(input, password, opts = {}) {
  return encryptDocument(input, password, opts);
}

export function decryptDocument(input, password, opts = {}) {
  if (password == null) {
    throw new SwiftOfficeError("Decryption password is required.", null, "SWIFTOFFICE_ERR_INVALID_ARG");
  }
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) {
    return invokeNative(() => Buffer.from(addon.decryptDocument(buf, String(password))));
  }
  return Buffer.from(
    runCli(["decrypt", "-", "-o", "-", ...macroFlags(opts)], {
      stdinBuffer: buf,
      opts: { ...opts, password: String(password) },
    })
  );
}

export function decrypt(input, password, opts = {}) {
  return decryptDocument(input, password, opts);
}

export function sanitizeDocument(input, opts = {}) {
  const profile = opts.profile ?? "government";
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) {
    const allowArg = opts.allowMacros === undefined ? undefined : Boolean(opts.allowMacros);
    return invokeNative(() => {
      const res = addon.sanitizeDocument(buf, profile, opts.password ?? null, allowArg);
      return {
        data: Buffer.from(res.data),
        report: JSON.parse(res.reportJson),
      };
    });
  }
  return withTempDir((dir) => {
    const outPath = path.join(dir, "sanitized.bin");
    const stdout = runCli(
      ["sanitize", "--profile", profile, "--json", ...macroFlags(opts), "-", "-o", outPath],
      { stdinBuffer: buf, opts }
    );
    return {
      data: fs.readFileSync(outPath),
      report: JSON.parse(stdout.toString("utf8")),
    };
  });
}

export function sanitize(input, opts = {}) {
  return sanitizeDocument(input, opts);
}

export function diffDocuments(lhs, rhs, opts = {}) {
  const lhsBuf = toBuffer(lhs);
  const rhsBuf = toBuffer(rhs);
  const addon = getNativeAddon();
  if (addon) {
    return invokeNative(() =>
      JSON.parse(addon.diffDocuments(lhsBuf, rhsBuf, opts.password ?? null, Boolean(opts.allowMacros)))
    );
  }
  return withTempDir((dir) => {
    const rightPath = path.join(dir, "rhs.bin");
    fs.writeFileSync(rightPath, rhsBuf);
    const stdout = runCli(["diff", "--json", ...macroFlags(opts), "-", rightPath], {
      stdinBuffer: lhsBuf,
      opts,
    });
    return JSON.parse(stdout.toString("utf8"));
  });
}

export function diff(lhs, rhs, opts = {}) {
  return diffDocuments(lhs, rhs, opts);
}

export function recalculateWorkbook(input, opts = {}) {
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) {
    return invokeNative(() =>
      Buffer.from(addon.recalculateWorkbook(buf, opts.password ?? null, Boolean(opts.allowMacros)))
    );
  }
  return Buffer.from(
    runCli(["recalc", ...macroFlags(opts), "-", "-o", "-"], { stdinBuffer: buf, opts })
  );
}

export function replaceText(input, replacements, opts = {}) {
  if (!replacements || typeof replacements !== "object" || Array.isArray(replacements)) {
    throw new SwiftOfficeError("replacements must be a key-value object.", null, "SWIFTOFFICE_ERR_INVALID_ARG");
  }
  const buf = toBuffer(input);
  const addon = getNativeAddon();
  if (addon) {
    return invokeNative(() => {
      const res = addon.replaceText(
        buf,
        JSON.stringify(replacements),
        opts.password ?? null,
        Boolean(opts.allowMacros)
      );
      return { data: Buffer.from(res.data), count: Number(res.count) };
    });
  }
  const setArgs = [];
  for (const [k, v] of Object.entries(replacements)) {
    setArgs.push("--set", `${k}=${v}`);
  }
  return withTempDir((dir) => {
    const outPath = path.join(dir, "replaced.bin");
    const stdout = runCli(
      ["replace", ...macroFlags(opts), "-", "-o", outPath, ...setArgs],
      { stdinBuffer: buf, opts }
    ).toString("utf8");
    const match = stdout.match(/Replaced\s+(\d+)\s+occurrence/i);
    return {
      data: fs.readFileSync(outPath),
      count: match ? Number(match[1]) : 0,
    };
  });
}
