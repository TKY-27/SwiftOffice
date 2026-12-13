import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

export class SwiftOfficeError extends Error {
  constructor(message, cause) {
    super(message, cause ? { cause } : undefined);
    this.name = "SwiftOfficeError";
  }
}

const REPO_ROOT = fileURLToPath(new URL("../../../", import.meta.url));
const EXE = process.platform === "win32" ? "swiftoffice.exe" : "swiftoffice";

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

const ffi = () => globalThis.__swiftofficeFFI ?? null;

function withTemp(fn) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "swiftoffice-"));
  try {
    return fn(dir, (input, name = "input.bin") => {
      if (typeof input === "string") return input;
      const p = path.join(dir, name);
      fs.writeFileSync(p, input);
      return p;
    });
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

function runCli(args) {
  try {
    return execFileSync(resolveCli(), args, { stdio: ["ignore", "pipe", "pipe"], maxBuffer: 64 * 1024 * 1024 });
  } catch (err) {
    const stderr = err?.stderr ? err.stderr.toString("utf8").trim() : "";
    throw new SwiftOfficeError(stderr || err.message || "swiftoffice CLI failed", err);
  }
}

const pwArgs = (opts) => (opts?.password ? ["--password", opts.password] : []);

export function version() {
  if (ffi()?.version) return ffi().version();
  return runCli(["--version"]).toString("utf8").trim();
}

export function info(input, opts) {
  if (ffi()?.info) return ffi().info(input, opts);
  return withTemp((_, stage) =>
    JSON.parse(runCli(["info", "--json", stage(input, opts?.filename), ...pwArgs(opts)]).toString("utf8"))
  );
}

export function inspect(input, opts) {
  if (ffi()?.inspect) return ffi().inspect(input, opts);
  return withTemp((_, stage) =>
    JSON.parse(runCli(["inspect", "--json", stage(input, opts?.filename)]).toString("utf8"))
  );
}

export function extractText(input, opts) {
  if (ffi()?.extractText) return ffi().extractText(input, opts);
  return withTemp((_, stage) => runCli(["text", stage(input, opts?.filename), ...pwArgs(opts)]).toString("utf8"));
}

export function render(input, opts = {}) {
  if (ffi()?.render) return ffi().render(input, opts);
  const format = opts.format ?? "pdf";
  return withTemp((dir, stage) => {
    const out = path.join(dir, `out.${format}`);
    const args = ["export", stage(input, opts.filename), "--format", format, "--output", out, ...pwArgs(opts)];
    if (opts.page != null) args.push("--page", String(opts.page + 1));
    if (opts.scale != null) args.push("--scale", String(opts.scale));
    const stdout = runCli(args);
    return fs.existsSync(out) ? fs.readFileSync(out) : stdout;
  });
}

export function encrypt(input, password, opts) {
  if (ffi()?.encrypt) return ffi().encrypt(input, password, opts);
  return withTemp((dir, stage) => {
    const out = path.join(dir, "encrypted.bin");
    runCli(["encrypt", stage(input, opts?.filename), "--password", password, "--output", out]);
    return fs.readFileSync(out);
  });
}

export function decrypt(input, password, opts) {
  if (ffi()?.decrypt) return ffi().decrypt(input, password, opts);
  return withTemp((dir, stage) => {
    const out = path.join(dir, "decrypted.bin");
    runCli(["decrypt", stage(input, opts?.filename), "--password", password, "--output", out]);
    return fs.readFileSync(out);
  });
}

export function sanitize(input, opts) {
  if (ffi()?.sanitize) return ffi().sanitize(input, opts);
  return withTemp((dir, stage) => {
    const src = stage(input, opts?.filename);
    const out = path.join(dir, "sanitized.bin");
    const report = JSON.parse(runCli(["sanitize", "--json", src, "--output", out, ...pwArgs(opts)]).toString("utf8"));
    return { data: fs.readFileSync(fs.existsSync(out) ? out : src), report };
  });
}

export function diff(lhs, rhs) {
  if (ffi()?.diff) return ffi().diff(lhs, rhs);
  return withTemp((_, stage) =>
    JSON.parse(runCli(["diff", "--json", stage(lhs, "lhs.bin"), stage(rhs, "rhs.bin")]).toString("utf8"))
  );
}

export function convert(input, targetFormat = "pdf", opts) {
  if (ffi()?.convert) return ffi().convert(input, targetFormat, opts);
  return withTemp((dir, stage) => {
    const out = path.join(dir, `converted.${targetFormat.replace(/^\./, "")}`);
    runCli(["convert", stage(input, opts?.filename), "--output", out, ...pwArgs(opts)]);
    return fs.readFileSync(out);
  });
}
