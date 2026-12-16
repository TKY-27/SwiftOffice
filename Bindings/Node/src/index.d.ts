export type DocumentInput = string | Buffer | Uint8Array | ArrayBuffer;
export type ExportFormat =
  | "pdf"
  | "svg"
  | "png"
  | "jpeg"
  | "jpg"
  | "html"
  | "md"
  | "markdown"
  | "txt"
  | "text"
  | "json"
  | "csv"
  | "tsv";
export type RenderFormat = ExportFormat;
export type SanitizeProfile = "standard" | "strict" | "government";
export type BackendMode = "napi" | "cli";

export interface OpenOptions {
  password?: string;
  filename?: string;
  allowMacros?: boolean;
}

export interface ExtractTextOptions extends OpenOptions {
  markdown?: boolean;
  includeNotes?: boolean;
}

export interface ExportOptions extends OpenOptions {
  format?: ExportFormat;
  page?: number;
  scale?: number;
}

export type RenderOptions = ExportOptions;

export interface ConvertOptions extends OpenOptions {
  outputPassword?: string;
}

export interface SanitizeOptions extends OpenOptions {
  profile?: SanitizeProfile;
}

export interface SanitizeReport {
  clearedMetadataFields: number;
  removedComments: number;
  removedSpeakerNotes: number;
  removedExternalLinks: number;
  removedHiddenItems: number;
  removedUnmodeledItems?: number;
  removedRevisions?: number;
  performedCleanRoomRebuild?: boolean;
}

export interface SanitizeResult {
  data: Buffer;
  report: SanitizeReport;
}

export interface ReplaceTextResult {
  data: Buffer;
  count: number;
}

export type ValidationLocation =
  | { slide: { _0: number } }
  | { section: { _0: number } }
  | { sheet: { _0: number; name?: string | null; cell?: string | null } }
  | { part: { _0: string } };

export interface ValidationIssue {
  code: string;
  severity: "info" | "warning" | "error";
  message: string;
  location?: ValidationLocation | null;
  elementName?: string | null;
}

export interface ValidationReport {
  valid: boolean;
  errorCount: number;
  warningCount: number;
  issues: ValidationIssue[];
}

export interface DiffEntry {
  location: string;
  kind: "added" | "removed" | "modified";
  before: string | null;
  after: string | null;
}

export interface DocumentDiff {
  isIdentical: boolean;
  entries: DiffEntry[];
}

export interface EncryptionMetadata {
  scheme: "agile" | "standard";
  cipherAlgorithm: string;
  keyBits: number;
  hashAlgorithm: string;
  spinCount: number;
}

export interface PackageInspectionReport {
  isCFBContainer: boolean;
  isEncryptedOOXML: boolean;
  partCount: number;
  parts: string[];
  externalTargets: string[];
  hasVBAMacros: boolean;
  hasActiveXOrOLE: boolean;
  hasCustomXML: boolean;
  digitalSignatureParts: string[];
  verifiedSignatureDigests: number;
  failedSignatureDigests: number;
  detectedFormat?: string | null;
  encryptionMetadata?: EncryptionMetadata | null;
  verifiedSignatures: number;
  failedSignatures: number;
  signerSubjects: string[];
}

export interface DocumentSummary {
  format: "docx" | "xlsx" | "pptx";
  variant: string;
  title?: string | null;
  author?: string | null;
  unitCount: number;
  tableCount: number;
  formulaCount: number;
}

export interface DocumentProperties {
  title?: string | null;
  subject?: string | null;
  creator?: string | null;
  keywords?: string | null;
  description?: string | null;
  lastModifiedBy?: string | null;
  revision?: string | null;
  created?: string | null;
  modified?: string | null;
  category?: string | null;
  contentStatus?: string | null;
  language?: string | null;
  application?: string | null;
  company?: string | null;
  manager?: string | null;
  custom?: Record<string, unknown>;
  [key: string]: unknown;
}

export interface DocumentInfo {
  byteSize: number;
  summary: DocumentSummary;
  pageCount: number;
  properties: DocumentProperties;
}

export class SwiftOfficeError extends Error {
  code?: string;
  constructor(message: string, cause?: unknown, code?: string);
}

export function backendMode(): BackendMode;
export function version(): string;
export function detectFormat(input: DocumentInput, opts?: OpenOptions): string;
export function inspect(input: DocumentInput, opts?: OpenOptions): PackageInspectionReport;
export function info(input: DocumentInput, opts?: OpenOptions): DocumentInfo;
export function validate(input: DocumentInput, opts?: OpenOptions): ValidationReport;
export function extractText(input: DocumentInput, opts?: ExtractTextOptions): string;
export function exportDocument(input: DocumentInput, opts?: ExportOptions): Buffer;
export function render(input: DocumentInput, opts?: RenderOptions): Buffer;
export function convertDocument(input: DocumentInput, targetFormat?: string, opts?: ConvertOptions): Buffer;
export function convert(input: DocumentInput, targetFormat?: string, opts?: ConvertOptions): Buffer;
export function encryptDocument(input: DocumentInput, password: string, opts?: OpenOptions): Buffer;
export function encrypt(input: DocumentInput, password: string, opts?: OpenOptions): Buffer;
export function decryptDocument(input: DocumentInput, password: string, opts?: OpenOptions): Buffer;
export function decrypt(input: DocumentInput, password: string, opts?: OpenOptions): Buffer;
export function sanitizeDocument(input: DocumentInput, opts?: SanitizeOptions): SanitizeResult;
export function sanitize(input: DocumentInput, opts?: SanitizeOptions): SanitizeResult;
export function diffDocuments(lhs: DocumentInput, rhs: DocumentInput, opts?: OpenOptions): DocumentDiff;
export function diff(lhs: DocumentInput, rhs: DocumentInput, opts?: OpenOptions): DocumentDiff;
export function recalculateWorkbook(input: DocumentInput, opts?: OpenOptions): Buffer;
export function replaceText(
  input: DocumentInput,
  replacements: Record<string, string>,
  opts?: OpenOptions
): ReplaceTextResult;
