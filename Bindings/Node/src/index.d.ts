export type DocumentInput = string | Uint8Array;
export type RenderFormat = "pdf" | "svg" | "png";

export interface OpenOptions {
  password?: string;
  filename?: string;
}

export interface RenderOptions extends OpenOptions {
  format?: RenderFormat;
  page?: number;
  scale?: number;
}

export interface SanitizeResult {
  data: Buffer;
  report: Record<string, unknown>;
}

export interface SwiftOfficeFFIBackend {
  version?(): string;
  info?(input: DocumentInput, opts?: OpenOptions): Record<string, unknown>;
  inspect?(input: DocumentInput, opts?: OpenOptions): Record<string, unknown>;
  extractText?(input: DocumentInput, opts?: OpenOptions): string;
  render?(input: DocumentInput, opts?: RenderOptions): Buffer;
  encrypt?(input: DocumentInput, password: string, opts?: OpenOptions): Buffer;
  decrypt?(input: DocumentInput, password: string, opts?: OpenOptions): Buffer;
  sanitize?(input: DocumentInput, opts?: OpenOptions): SanitizeResult;
  diff?(lhs: DocumentInput, rhs: DocumentInput): Record<string, unknown>;
  convert?(input: DocumentInput, targetFormat?: string, opts?: OpenOptions): Buffer;
}

declare global {
  var __swiftofficeFFI: SwiftOfficeFFIBackend | undefined;
}

export class SwiftOfficeError extends Error {}
export function version(): string;
export function info(input: DocumentInput, opts?: OpenOptions): Record<string, unknown>;
export function inspect(input: DocumentInput, opts?: OpenOptions): Record<string, unknown>;
export function extractText(input: DocumentInput, opts?: OpenOptions): string;
export function render(input: DocumentInput, opts?: RenderOptions): Buffer;
export function encrypt(input: DocumentInput, password: string, opts?: OpenOptions): Buffer;
export function decrypt(input: DocumentInput, password: string, opts?: OpenOptions): Buffer;
export function sanitize(input: DocumentInput, opts?: OpenOptions): SanitizeResult;
export function diff(lhs: DocumentInput, rhs: DocumentInput): Record<string, unknown>;
export function convert(input: DocumentInput, targetFormat?: string, opts?: OpenOptions): Buffer;
