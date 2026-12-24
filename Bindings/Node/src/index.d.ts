export type Bytes = Uint8Array | ArrayBuffer;
export type ExportFormat = "pdf" | "html" | "svg" | "png" | "jpeg";
export type SanitizeProfile = "standard" | "strict" | "maximum";
export interface SecurityLimits {
  maxArchiveSize?: number; maxEntryUncompressedSize?: number; maxTotalUncompressedSize?: number;
  maxEntryCount?: number; maxCompressionRatio?: number; maxXMLDepth?: number; maxXMLNodeCount?: number;
  maxImageDimension?: number; maxImagePixels?: number; maxSlideCount?: number; maxElementsPerSlide?: number;
}
export interface OpenOptions {
  password?: string; filename?: string; allowMacros?: boolean; limits?: SecurityLimits;
}
export interface ExportOptions { page?: number; scale?: number; quality?: number }
export type DocumentLocation =
  | { slide: number } | { section: number } | { sheet: number; name?: string; cell?: string } | { part: string };
export interface DocumentTextMatch {
  location: DocumentLocation; place: string; match: string; before: string; after: string;
}
export interface FormulaError {
  location: DocumentLocation; formula: string; error: string; unknownFunctions: string[];
}
export interface SanitizeReport {
  clearedMetadataFields: number;
  removedComments: number;
  removedSpeakerNotes: number;
  removedExternalLinks: number;
  removedHiddenItems: number;
  removedUnsupportedItems: number;
  removedRevisions: number;
  rebuiltFile: boolean;
}

export interface ValidationIssue {
  code: string;
  severity: "info" | "warning" | "error";
  message: string;
  location?: DocumentLocation;
  elementName?: string;
}

export interface ValidationReport {
  valid: boolean;
  errorCount: number;
  warningCount: number;
  issues: ValidationIssue[];
}

export interface DiffEntry {
  path: string;
  kind: "added" | "removed" | "modified";
  /** Omitted for `added` entries. */
  before?: string;
  /** Omitted for `removed` entries. */
  after?: string;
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

export interface SignatureInspectionDetail {
  partPath: string;
  signerSubject?: string;
  issuerSubject?: string;
  isSelfSigned: boolean;
  isDigestVerified: boolean;
  isSignatureVerified: boolean;
  /** The signature protects every content part and relationship; document properties do not count. */
  coversAllContentParts: boolean;
  /** Parts and relationships (`/word/_rels/document.xml.rels#rId3`) that the signature does not protect. */
  uncoveredParts: string[];
  /** The signature, a digest or an issued certificate relies on SHA-1. */
  usesWeakAlgorithms: boolean;
  isChainVerifiedWithinPackage: boolean;
  /** Authenticated signing time (W3C-DTF), omitted when unverified or checked against the current clock. */
  signingTime?: string;
  timeSource: "signatureProperty" | "unverifiedSignatureProperty" | "currentClock";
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
  detectedFormat?: string;
  encryptionMetadata?: EncryptionMetadata;
  verifiedSignatures: number;
  failedSignatures: number;
  signerSubjects: string[];
  signatureDetails: SignatureInspectionDetail[];
}

export interface DocumentSummary {
  format: "docx" | "xlsx" | "pptx";
  variant: string;
  title?: string;
  author?: string;
  unitCount: number;
  tableCount: number;
  formulaCount: number;
}

/** A custom property with its type, such as `{ "string": "x" }`. */
export type CustomPropertyValue =
  | { string: string }
  | { integer: number }
  | { unsignedInteger: number }
  | { double: number }
  | { boolean: boolean }
  /** ISO 8601 timestamp. */
  | { date: string };

/** Mirrors Swift `DocumentProperties`; absent optional values are omitted from the JSON. */
export interface DocumentProperties {
  title?: string;
  subject?: string;
  author?: string;
  lastModifiedBy?: string;
  keywords: string[];
  description?: string;
  category?: string;
  contentStatus?: string;
  revision?: number;
  company?: string;
  manager?: string;
  application?: string;
  appVersion?: string;
  totalEditingMinutes?: number;
  /** ISO 8601 timestamp. */
  created?: string;
  /** ISO 8601 timestamp. */
  modified?: string;
  /** ISO 8601 timestamp. */
  lastPrinted?: string;
  customProperties: Record<string, CustomPropertyValue>;
}

export interface DocumentInfo {
  summary: DocumentSummary;
  /** Null if layout failed. The pageCount getter throws the underlying error. */
  pageCount: number | null;
  properties: DocumentProperties;
}

export const StatusCode: Readonly<{
  OK: 0; INVALID_ARG: 1; FILE_ACCESS: 2; FILE_TYPE: 3; DAMAGED: 4; PASSWORD_REQUIRED: 5;
  WRONG_PASSWORD: 6; MACROS: 7; LIMIT: 8; UNSUPPORTED: 9; CONTENT: 10; SYSTEM: 11;
  UNSUPPORTED_ENCRYPTION: 12; UNSUPPORTED_PICTURE: 13;
}>;
export type StatusCode = typeof StatusCode[keyof typeof StatusCode];
export class SwiftOfficeError extends Error {
  readonly code: StatusCode;
  constructor(message: string, code?: StatusCode, options?: ErrorOptions);
}

export function version(): string;
export function detectFormat(data: Bytes, options?: Pick<OpenOptions, "limits" | "password">): string;
export function inspect(data: Bytes, options?: Pick<OpenOptions, "limits" | "password">): PackageInspectionReport;
export function decrypt(data: Bytes, password: string): Buffer;

export type CellReading = { text: string; formula: string | null } & (
  | { type: "blank"; value: null }
  | { type: "text" | "date" | "error"; value: string }
  | { type: "number"; value: number }
  | { type: "boolean"; value: boolean }
);

export class Document {
  constructor(input: string | Bytes, options?: OpenOptions);
  close(): void;
  [Symbol.dispose](): void;
  readonly format: DocumentSummary["format"];
  readonly pageCount: number;
  info(): DocumentInfo;
  validate(): ValidationReport;
  conversionIssues(extension: string): ValidationIssue[];
  diff(other: Document): DocumentDiff;
  placeholders(): string[];
  search(text: string, options?: { caseSensitive?: boolean }): DocumentTextMatch[];
  extractText(options?: { markdown?: boolean; includeNotes?: boolean }): string;
  replaceText(replacements: Record<string, string>): number;
  export(format?: ExportFormat, options?: ExportOptions): Buffer;
  convert(extension: string, options?: { password?: string }): Buffer;
  saveBytes(password?: string): Buffer;
  sanitize(profile?: SanitizeProfile): SanitizeReport;
  recalculate(): FormulaError[];
  /** The text that Excel shows. */
  getCell(a1: string, sheet?: number): string;
  /** The stored value with its type. Dates are ISO 8601 text in UTC. */
  readCell(a1: string, sheet?: number): CellReading;
  setCellText(a1: string, value: string, sheet?: number): void;
  setCellNumber(a1: string, value: number, sheet?: number): void;
  setCellFormula(a1: string, formula: string, sheet?: number): void;
}
