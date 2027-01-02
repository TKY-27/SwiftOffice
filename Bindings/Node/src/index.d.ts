export type Bytes = Uint8Array | ArrayBuffer;
export type ExportFormat = "pdf" | "pdfa-2b" | "pdfa-2u" | "pdfa-2a" | "pdf-tagged" | "html" | "htm" | "svg" | "png" | "jpeg" | "jpg";
export type SanitizeProfile = "standard" | "strict" | "maximum";
export interface SecurityLimits {
  maxArchiveSize?: number; maxEntryUncompressedSize?: number; maxTotalUncompressedSize?: number;
  maxEntryCount?: number; maxCompressionRatio?: number; maxXMLDepth?: number; maxXMLNodeCount?: number;
  maxImageDimension?: number; maxImagePixels?: number; maxSlideCount?: number; maxElementsPerSlide?: number;
}
export interface OpenOptions {
  password?: string; filename?: string; allowMacros?: boolean; limits?: SecurityLimits;
  /** Reads the input as CSV or TSV, whatever its name is. */
  csv?: CSVOptions;
}
/** How CSV and TSV are read and written. A missing key keeps the default. */
export interface CSVOptions {
  /** One character. Default: a comma, or a tab for TSV. */
  separator?: string;
  /** Default: true. With false, every field stays text. */
  infersTypes?: boolean;
  /** Which written text that looks like a formula gets an apostrophe in front. Default: "all". */
  formulaEscaping?: "all" | "formulasOnly" | "none";
  /** Removes that apostrophe when reading. Default: false. */
  unescapesProtectedFormulas?: boolean;
  /** Takes a first line such as `sep=;` for the separator. Default: false. */
  readsSeparatorLine?: boolean;
}
export interface ConvertOptions {
  /** Encrypts Office formats. */
  password?: string;
  /** Index or name of the worksheet for CSV and TSV. Default: the first one. */
  sheet?: number | string;
  csv?: CSVOptions;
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

export type ConversionIssue = ValidationIssue;
export interface ConversionResult {
  data: Buffer;
  issues: ConversionIssue[];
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
  scheme: "agile" | "standard" | "odf";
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
  isPasswordProtected: boolean;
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

/** A custom property with its type, with integers outside the safe number range represented as decimal strings. */
export type CustomPropertyValue =
  | { string: string }
  | { integer: number | string }
  | { unsignedInteger: number | string }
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
  revision?: number | string;
  company?: string;
  manager?: string;
  application?: string;
  appVersion?: string;
  totalEditingMinutes?: number | string;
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
  readonly code: number;
  constructor(message: string, code?: number, options?: ErrorOptions);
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
  convert(extension: string, options?: ConvertOptions): Buffer;
  conversion(extension: string, options?: ConvertOptions): ConversionResult;
  saveBytes(password?: string): Buffer;
  sanitize(profile?: SanitizeProfile): SanitizeReport;
  recalculate(): FormulaError[];
  /** In sheet index order. */
  sheetNames(): string[];
  /** The text that Excel shows. */
  getCell(a1: string, sheet?: number): string;
  /** The stored value with its type. Dates are ISO 8601 text in UTC. */
  readCell(a1: string, sheet?: number): CellReading;
  /** Displayed text in row order, for example of "A1:C4". At most 1,000,000 cells. */
  getRange(a1: string, sheet?: number): string[][];
  /** Writes text and numbers from the top-left cell. Strings are always literal text. */
  setRows(start: string, rows: ReadonlyArray<ReadonlyArray<string | number>>, sheet?: number): void;
  setCellText(a1: string, value: string, sheet?: number): void;
  setCellNumber(a1: string, value: number, sheet?: number): void;
  setCellBool(a1: string, value: boolean, sheet?: number): void;
  /** A Date in UTC, or ISO 8601 text. Excel has no time zones. */
  setCellDate(a1: string, value: Date | string, sheet?: number): void;
  /** Removes the value and the formula, and keeps the formatting. */
  setCellBlank(a1: string, sheet?: number): void;
  /** Does not check the formula. validate() reports XLSX_INVALID_FORMULA and saving throws StatusCode.CONTENT. */
  setCellFormula(a1: string, formula: string, sheet?: number): void;
}
