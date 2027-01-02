from __future__ import annotations

from contextlib import contextmanager
import ctypes
from ctypes import POINTER, byref, c_char_p, c_double, c_int32, c_size_t, c_void_p
import ctypes.util
import datetime
from enum import IntEnum
import json
import math
import os
import platform
import re
from pathlib import Path
import sys
import threading
from typing import Any, Iterator, Literal, NamedTuple, Sequence, TypedDict, Union


__all__ = [
    "ConversionResult", "CSVOptions", "ValidationIssue", "CellReading", "load_library",
    "Document", "StatusCode", "SwiftOfficeError", "version", "detect_format", "inspect_bytes", "decrypt_bytes",
    "convert_bytes", "export_bytes", "extract_text_bytes", "replace_text_bytes", "recalculate_bytes", "sanitize_bytes",
    "DocumentInfo", "DocumentLocation", "DocumentTextMatch", "FormulaError", "DocumentDiff", "ValidationReport",
    "SanitizeReport", "PackageInspectionReport",
]

Bytes = Union[bytes, bytearray, memoryview]
Limits = dict[str, int]
ExportFormat = Literal["pdf", "pdfa-2b", "pdfa-2u", "pdfa-2a", "pdf-tagged", "html", "htm", "svg", "png", "jpeg", "jpg"]
Profile = Literal["standard", "strict", "maximum"]


class StatusCode(IntEnum):
    """Why a call failed."""

    OK = 0
    INVALID_ARG = 1  # NULL where a value is required, text that is not UTF-8, a wrong index, or an unknown format or profile.
    FILE_ACCESS = 2  # A file cannot be read or written.
    FILE_TYPE = 3  # The data is not an Office document, or one of another kind than asked for.
    DAMAGED = 4  # The document is damaged.
    PASSWORD_REQUIRED = 5  # The document needs a password and none was given.
    WRONG_PASSWORD = 6  # The password does not open the document.
    MACROS = 7  # The document contains macros and allow_macros is 0.
    LIMIT = 8  # The document is larger, deeper or more complex than the limits allow.
    UNSUPPORTED = 9  # The document cannot be converted to the requested format.
    CONTENT = 10  # The document has content that Office would not accept, so it was not saved.
    SYSTEM = 11  # The operating system could not do its part, or memory ran out.
    UNSUPPORTED_ENCRYPTION = 12
    UNSUPPORTED_PICTURE = 13


class SwiftOfficeError(RuntimeError):
    def __init__(self, message: str, status_code: StatusCode | int = StatusCode.INVALID_ARG) -> None:
        super().__init__(message)
        self.status_code: StatusCode | int
        try:
            self.status_code = StatusCode(status_code)
        except ValueError:
            self.status_code = status_code


class DocumentLocation(TypedDict, total=False):
    slide: int
    section: int
    sheet: int
    name: str
    cell: str
    part: str


class DocumentTextMatch(TypedDict):
    location: DocumentLocation
    place: str
    match: str
    before: str
    after: str


class CellReading(TypedDict):
    type: Literal["blank", "text", "number", "boolean", "date", "error"]
    value: Union[str, float, bool, None]
    text: str
    formula: Union[str, None]


class FormulaError(TypedDict):
    location: DocumentLocation
    formula: str
    error: str
    unknownFunctions: list[str]


class _Summary(TypedDict):
    format: Literal["docx", "xlsx", "pptx"]
    variant: str
    unitCount: int
    tableCount: int
    formulaCount: int


class DocumentSummary(_Summary, total=False):
    title: str
    author: str


class _Properties(TypedDict):
    keywords: list[str]
    customProperties: dict[str, dict[str, Union[str, int, float, bool]]]


class DocumentProperties(_Properties, total=False):
    title: str
    subject: str
    author: str
    lastModifiedBy: str
    description: str
    category: str
    contentStatus: str
    revision: int
    company: str
    manager: str
    application: str
    appVersion: str
    totalEditingMinutes: int
    created: str
    modified: str
    lastPrinted: str


class DocumentInfo(TypedDict):
    summary: DocumentSummary
    pageCount: int | None
    properties: DocumentProperties


class _Issue(TypedDict):
    severity: Literal["info", "warning", "error"]
    code: str
    message: str


class ValidationIssue(_Issue, total=False):
    location: DocumentLocation
    elementName: str


class CSVOptions(TypedDict, total=False):
    """How CSV and TSV are read and written. A missing key keeps the default."""

    separator: str  # One character. Default: a comma, or a tab for TSV.
    infers_types: bool  # Default: True. False keeps every field as text.
    formula_escaping: Literal["all", "formulasOnly", "none"]  # Default: "all". The apostrophe in front of written text like =1+1.
    unescapes_protected_formulas: bool  # Default: False. True removes that apostrophe when reading.
    reads_separator_line: bool  # Default: False. True takes a first line such as sep=; for the separator.


class ConversionResult(NamedTuple):
    data: bytes
    issues: list[ValidationIssue]


class ValidationReport(TypedDict):
    valid: bool
    errorCount: int
    warningCount: int
    issues: list[ValidationIssue]


class _Change(TypedDict):
    path: str
    kind: Literal["added", "removed", "modified"]


class DiffEntry(_Change, total=False):
    before: str
    after: str


class DocumentDiff(TypedDict):
    isIdentical: bool
    entries: list[DiffEntry]


class SanitizeReport(TypedDict):
    clearedMetadataFields: int
    removedComments: int
    removedSpeakerNotes: int
    removedExternalLinks: int
    removedHiddenItems: int
    removedUnsupportedItems: int
    removedRevisions: int
    rebuiltFile: bool


class EncryptionMetadata(TypedDict):
    scheme: Literal["agile", "standard", "odf"]
    cipherAlgorithm: str
    keyBits: int
    hashAlgorithm: str
    spinCount: int


class _Signature(TypedDict):
    partPath: str
    isSelfSigned: bool
    isDigestVerified: bool
    isSignatureVerified: bool
    coversAllContentParts: bool
    uncoveredParts: list[str]
    usesWeakAlgorithms: bool
    isChainVerifiedWithinPackage: bool
    timeSource: Literal["signatureProperty", "unverifiedSignatureProperty", "currentClock"]


class SignatureInspectionDetail(_Signature, total=False):
    signerSubject: str
    issuerSubject: str
    signingTime: str


class _Inspection(TypedDict):
    isCFBContainer: bool
    isEncryptedOOXML: bool
    isPasswordProtected: bool
    partCount: int
    parts: list[str]
    externalTargets: list[str]
    hasVBAMacros: bool
    hasActiveXOrOLE: bool
    hasCustomXML: bool
    digitalSignatureParts: list[str]
    verifiedSignatureDigests: int
    failedSignatureDigests: int
    verifiedSignatures: int
    failedSignatures: int
    signerSubjects: list[str]
    signatureDetails: list[SignatureInspectionDetail]


class PackageInspectionReport(_Inspection, total=False):
    detectedFormat: str
    encryptionMetadata: EncryptionMetadata


_LIMITS = (
    "max_archive_size", "max_entry_uncompressed_size", "max_total_uncompressed_size", "max_entry_count",
    "max_compression_ratio", "max_xml_depth", "max_xml_node_count", "max_image_dimension", "max_image_pixels",
    "max_slide_count", "max_elements_per_slide",
)


class _Options(ctypes.Structure):
    _fields_ = [("struct_size", c_size_t), ("password", c_char_p), ("allow_macros", c_int32)] + [
        (name, ctypes.c_int64) for name in _LIMITS
    ] + [("csv_options_json", c_char_p)]

    def __init__(self, password: str | None, allow_macros: bool, limits: Limits | None, csv: CSVOptions | None = None) -> None:
        super().__init__(ctypes.sizeof(type(self)), _opt_str(password), _flag(allow_macros))
        if limits is not None:
            if not isinstance(limits, dict):
                raise SwiftOfficeError("limits must be a dictionary.")
            for key, value in limits.items():
                if key not in _LIMITS or type(value) is not int or not 0 <= value <= 2**63 - 1:
                    raise SwiftOfficeError(f"Invalid security limit {key!r}.")
                setattr(self, key, value)
        self.csv_options_json = _csv_options(csv)


_PTR, _OUT, _LEN, _OPT = c_void_p, POINTER(c_void_p), POINTER(c_size_t), POINTER(_Options)
_SIGS: dict[str, tuple[list[Any], Any]] = {
    "abi_version": ([], ctypes.c_uint32),
    "version": ([], c_char_p),
    "last_error": ([], c_char_p),
    "copy_last_error": ([], _PTR),
    "buffer_free": ([_PTR], None),
    "string_free": ([_PTR], None),
    "doc_open_bytes": ([_PTR, c_size_t, c_char_p, _OPT, _OUT], c_int32),
    "doc_open_file": ([c_char_p, _OPT, _OUT], c_int32),
    "doc_close": ([_PTR], None),
    "doc_format": ([_PTR], c_char_p),
    "detect_format": ([_PTR, c_size_t, _OPT, _OUT], c_int32),
    "inspect_json": ([_PTR, c_size_t, _OPT, _OUT], c_int32),
    "decrypt": ([_PTR, c_size_t, c_char_p, _OUT, _LEN], c_int32),
    "doc_info_json": ([_PTR, _OUT], c_int32),
    "doc_validate_json": ([_PTR, _OUT], c_int32),
    "doc_conversion_issues_json": ([_PTR, c_char_p, _OUT], c_int32),
    "doc_diff_json": ([_PTR, _PTR, _OUT], c_int32),
    "doc_placeholders_json": ([_PTR, _OUT], c_int32),
    "doc_search_json": ([_PTR, c_char_p, c_int32, _OUT], c_int32),
    "doc_extract_text": ([_PTR, c_int32, c_int32, _OUT], c_int32),
    "doc_replace_text_json": ([_PTR, c_char_p, POINTER(c_int32)], c_int32),
    "doc_page_count": ([_PTR, POINTER(c_int32)], c_int32),
    "doc_export": ([_PTR, c_char_p, c_int32, c_double, c_double, _OUT, _LEN], c_int32),
    "doc_convert_ex": ([_PTR, c_char_p, c_char_p, c_char_p, _OUT, _LEN, _OUT], c_int32),
    "doc_save_bytes": ([_PTR, c_char_p, _OUT, _LEN], c_int32),
    "doc_sanitize": ([_PTR, c_char_p, _OUT], c_int32),
    "xlsx_sheet_names_json": ([_PTR, _OUT], c_int32),
    "xlsx_recalculate": ([_PTR, _OUT], c_int32),
    "xlsx_get_cell_text": ([_PTR, c_int32, c_char_p, _OUT], c_int32),
    "xlsx_read_cell_json": ([_PTR, c_int32, c_char_p, _OUT], c_int32),
    "xlsx_set_cell_text": ([_PTR, c_int32, c_char_p, c_char_p], c_int32),
    "xlsx_set_cell_number": ([_PTR, c_int32, c_char_p, c_double], c_int32),
    "xlsx_set_cell_bool": ([_PTR, c_int32, c_char_p, c_int32], c_int32),
    "xlsx_set_cell_date": ([_PTR, c_int32, c_char_p, c_char_p], c_int32),
    "xlsx_set_cell_blank": ([_PTR, c_int32, c_char_p], c_int32),
    "xlsx_set_cell_formula": ([_PTR, c_int32, c_char_p, c_char_p], c_int32),
}

_LIB: ctypes.CDLL | None = None
_LIB_LOCK = threading.Lock()


_DLL_DIR_HANDLES: list[Any] = []


def _register_windows_dll_dirs(lib_dir: Path) -> list[Any]:
    """Expose the library's own directory and the Swift runtime directory to the Windows DLL loader."""
    candidates = [lib_dir]
    runtime_override = os.environ.get("SWIFTOFFICE_SWIFT_RUNTIME_DIR")
    if runtime_override:
        candidates.append(Path(runtime_override))
    elif not (lib_dir / "swiftCore.dll").is_file():
        runtime = next(
            (
                Path(d)
                for d in os.environ.get("PATH", "").split(os.pathsep)
                if d and (Path(d) / "swiftCore.dll").is_file()
            ),
            None,
        )
        if runtime is not None:
            candidates.append(runtime)
    handles: list[Any] = []
    seen: set[str] = set()
    try:
        for directory in candidates:
            if not directory.is_dir():
                continue
            resolved = str(directory.resolve())
            norm_key = os.path.normcase(resolved)
            if norm_key in seen:
                continue
            seen.add(norm_key)
            handles.append(os.add_dll_directory(resolved))
    except Exception:
        for handle in handles:
            close_fn = getattr(handle, "close", None)
            if callable(close_fn):
                close_fn()
        raise
    return handles


def _library_candidates(name: str) -> list[str]:
    # Never look in the current directory: it can belong to someone else, and this loads native code.
    package = Path(__file__).resolve().parent
    checkout = package.parent.parent.parent
    roots = [checkout] if (checkout / "Package.swift").is_file() else []
    candidates = [str(package / name)]
    for root in roots:
        for cfg in ("release", "debug"):
            candidates.append(str(root / ".build" / cfg / name))
        build_dir = root / ".build"
        if build_dir.is_dir():
            for child in build_dir.iterdir():
                if child.is_dir():
                    for cfg in ("release", "debug"):
                        candidates.append(str(child / cfg / name))
    for env_key in ("DYLD_LIBRARY_PATH", "LD_LIBRARY_PATH", "PATH" if sys.platform == "win32" else ""):
        if env_key and os.environ.get(env_key):
            for dir_entry in os.environ[env_key].split(os.pathsep):
                if dir_entry:
                    candidates.append(str(Path(dir_entry) / name))
    for sys_dir in ("/opt/homebrew/lib", "/usr/local/lib", "/usr/lib", "/usr/lib64"):
        candidates.append(str(Path(sys_dir) / name))
    return candidates


def load_library(path: str | os.PathLike[str]) -> None:
    """Select a native library before the first call. Live handles cannot switch libraries."""
    _get_lib(os.fspath(path))


def _get_lib(path: str | None = None) -> ctypes.CDLL:
    global _LIB
    if _LIB is not None and path is None:
        return _LIB
    with _LIB_LOCK:
        explicit = path if path is not None else os.environ.get("SWIFTOFFICE_LIB_PATH")
        if _LIB is not None:
            if path is not None and os.path.abspath(path) != os.path.abspath(_LIB._name):
                raise SwiftOfficeError(f"SwiftOfficeC already loaded from {_LIB._name}, cannot switch to {path}.",
                                       StatusCode.FILE_ACCESS)
            return _LIB
        name = {"darwin": "libSwiftOfficeC.dylib", "win32": "SwiftOfficeC.dll"}.get(sys.platform, "libSwiftOfficeC.so")
        candidates = [explicit] if explicit is not None else []
        new_handles: list[Any] = []
        try:
            if explicit is None:
                candidates = _library_candidates(name)
            found = next((os.path.abspath(p) for p in candidates if Path(p).is_file()), None)
            if not found and explicit is None and sys.platform != "darwin":  # macOS also searches the current directory.
                found = ctypes.util.find_library("SwiftOfficeC")
            if not found:
                raise FileNotFoundError(f"Could not locate {name}")
            candidates = [found]
            if sys.platform == "win32":
                new_handles = _register_windows_dll_dirs(Path(found).resolve().parent)
            lib = ctypes.CDLL(found)
            for sym, (args, res) in _SIGS.items():
                fn = getattr(lib, "swiftoffice_" + sym)
                fn.argtypes, fn.restype = args, res
            abi = lib.swiftoffice_abi_version()
            if abi != 1:
                raise OSError(f"Expected SwiftOffice ABI 1, found {abi}")
        except (OSError, AttributeError, ValueError) as exc:
            for handle in new_handles:
                handle.close()
            attempted = ", ".join(candidates) or "(empty path)"
            raise SwiftOfficeError(
                f"Cannot load SwiftOfficeC on {sys.platform}/{platform.machine()} from {attempted}. {exc}. "
                "Check SWIFTOFFICE_LIB_PATH and install the matching Swift runtime.",
                StatusCode.FILE_ACCESS,
            ) from exc
        _DLL_DIR_HANDLES.extend(new_handles)
        _LIB = lib
        return lib


def _flag(value: bool) -> int:
    if type(value) is not bool:
        raise SwiftOfficeError("Expected a boolean.")
    return int(value)


def _opt_str(text: str | None) -> bytes | None:
    if text is None:
        return None
    if not isinstance(text, str) or "\0" in text:
        raise SwiftOfficeError("Expected a string without NUL characters.")
    return text.encode("utf-8")


_CSV_KEYS = {
    "separator": "separator", "infers_types": "infersTypes", "formula_escaping": "formulaEscaping",
    "unescapes_protected_formulas": "unescapesProtectedFormulas", "reads_separator_line": "readsSeparatorLine",
}


def _csv_options(csv: CSVOptions | None, sheet: int | str | None = None) -> bytes | None:
    """The options as the JSON of the C library, which checks the values."""
    if csv is None and sheet is None:
        return None
    options: dict[str, Any] = {}
    if csv is not None:
        if not isinstance(csv, dict):
            raise SwiftOfficeError("csv must be a dictionary.")
        for key, value in csv.items():
            if key not in _CSV_KEYS or not isinstance(value, (str, bool)):
                raise SwiftOfficeError(f"Invalid CSV option {key!r}.")
            options[_CSV_KEYS[key]] = value
    if isinstance(sheet, str):
        options["sheetName"] = sheet
    elif sheet is not None:
        options["sheetIndex"] = _index(sheet)
    return json.dumps(options).encode()


def _buf(data: Bytes) -> tuple[bytes, int]:
    if not isinstance(data, (bytes, bytearray, memoryview)):
        raise SwiftOfficeError("Expected bytes, bytearray or memoryview.")
    raw = bytes(data)
    return raw, len(raw)


def _index(value: int) -> int:
    if type(value) is not int or not -(2**31) <= value < 2**31:
        raise SwiftOfficeError("Expected a 32-bit index.")
    return value


def _number(value: float) -> float:
    if not isinstance(value, (float, int)) or isinstance(value, bool):
        raise SwiftOfficeError("Expected a number.")
    try:
        return float(value)
    except OverflowError as exc:
        raise SwiftOfficeError("Number is too large.") from exc


def _address(a1: str) -> tuple[int, int]:
    match = re.fullmatch(r"\$?([a-zA-Z]{1,3})\$?([1-9][0-9]{0,6})", a1) if isinstance(a1, str) else None
    if not match:
        raise SwiftOfficeError("Expected an A1 cell address.")
    column = 0
    for letter in match[1].upper():
        column = column * 26 + ord(letter) - ord("A") + 1
    row = int(match[2])
    if row > 1_048_576 or column > 16_384:
        raise SwiftOfficeError("Cell outside the Excel grid.")
    return row, column


def _column(index: int) -> str:
    name = ""
    while index:
        index, offset = divmod(index - 1, 26)
        name = chr(ord("A") + offset) + name
    return name


def _check(rc: int) -> None:
    if rc:
        msg = _get_lib().swiftoffice_last_error() or b"SwiftOffice call failed."
        raise SwiftOfficeError(msg.decode("utf-8", errors="replace"), rc)


def _string(fn: Any, *args: Any) -> str:
    ptr = c_void_p()
    _check(fn(*args, byref(ptr)))
    try:
        return ctypes.string_at(ptr).decode("utf-8")
    finally:
        _get_lib().swiftoffice_string_free(ptr)


def _bytes(fn: Any, *args: Any) -> bytes:
    ptr, size = c_void_p(), c_size_t()
    _check(fn(*args, byref(ptr), byref(size)))
    try:
        return ctypes.string_at(ptr, size.value)
    finally:
        _get_lib().swiftoffice_buffer_free(ptr)


def version() -> str:
    return _get_lib().swiftoffice_version().decode("utf-8")


def detect_format(data: Bytes, *, password: str | None = None, limits: Limits | None = None) -> str:
    return _string(_get_lib().swiftoffice_detect_format, *_buf(data), byref(_Options(password, False, limits)))


def inspect_bytes(data: Bytes, *, password: str | None = None, limits: Limits | None = None) -> PackageInspectionReport:
    return json.loads(_string(_get_lib().swiftoffice_inspect_json, *_buf(data), byref(_Options(password, False, limits))))


def decrypt_bytes(data: Bytes, password: str) -> bytes:
    return _bytes(_get_lib().swiftoffice_decrypt, *_buf(data), _opt_str(password))


class _Handle(c_void_p):
    # ctypes retains this argument until the call returns, even when another thread closes the Document.
    def __del__(self) -> None:
        if self.value and _LIB is not None:
            _LIB.swiftoffice_doc_close(self)


class Document:
    """Open with from_file or from_bytes. Use a with block to release the native handle."""

    def __init__(self, handle: _Handle) -> None:
        if not isinstance(handle, _Handle) or not handle.value:
            raise SwiftOfficeError("Use Document.from_file or Document.from_bytes.")
        self._handle: _Handle | None = handle

    @classmethod
    def from_file(cls, path: str | os.PathLike[str], password: str | None = None, *, allow_macros: bool = False,
                  limits: Limits | None = None, csv: CSVOptions | None = None) -> Document:
        """With csv, the file is read as CSV or TSV, whatever its name is."""
        options = _Options(password, allow_macros, limits, csv)
        out = _Handle()
        _check(_get_lib().swiftoffice_doc_open_file(_opt_str(os.fspath(path)), byref(options), byref(out)))
        return cls(out)

    @classmethod
    def from_bytes(cls, data: Bytes, password: str | None = None, *, filename: str | None = None,
                   allow_macros: bool = False, limits: Limits | None = None, csv: CSVOptions | None = None) -> Document:
        """With csv, the data is read as CSV or TSV, whatever the filename is."""
        options = _Options(password, allow_macros, limits, csv)
        out = _Handle()
        _check(_get_lib().swiftoffice_doc_open_bytes(*_buf(data), _opt_str(filename), byref(options), byref(out)))
        return cls(out)

    @property
    def _ptr(self) -> _Handle:
        handle = self._handle
        if handle is None:
            raise SwiftOfficeError("Document is closed.")
        return handle

    def close(self) -> None:
        self._handle = None

    def __enter__(self) -> Document:
        if self._handle is None:
            raise SwiftOfficeError("Document is closed.")
        return self

    def __exit__(self, *_: Any) -> None:
        self.close()

    @property
    def format(self) -> str:
        return _get_lib().swiftoffice_doc_format(self._ptr).decode("utf-8")

    @property
    def page_count(self) -> int:
        count = c_int32()
        _check(_get_lib().swiftoffice_doc_page_count(self._ptr, byref(count)))
        return count.value

    def info(self) -> DocumentInfo:
        return json.loads(_string(_get_lib().swiftoffice_doc_info_json, self._ptr))

    def conversion_issues(self, target: str) -> list[ValidationIssue]:
        return json.loads(_string(_get_lib().swiftoffice_doc_conversion_issues_json, self._ptr, _opt_str(target)))

    def validate(self) -> ValidationReport:
        return json.loads(_string(_get_lib().swiftoffice_doc_validate_json, self._ptr))

    def diff(self, other: Document) -> DocumentDiff:
        if not isinstance(other, Document):
            raise SwiftOfficeError("Expected another document.")
        return json.loads(_string(_get_lib().swiftoffice_doc_diff_json, self._ptr, other._ptr))

    def placeholders(self) -> list[str]:
        return json.loads(_string(_get_lib().swiftoffice_doc_placeholders_json, self._ptr))

    def search(self, text: str, *, case_sensitive: bool = False) -> list[DocumentTextMatch]:
        return json.loads(_string(_get_lib().swiftoffice_doc_search_json, self._ptr, _opt_str(text), _flag(case_sensitive)))

    def extract_text(self, *, markdown: bool = False, include_notes: bool = False) -> str:
        return _string(_get_lib().swiftoffice_doc_extract_text, self._ptr, _flag(markdown), _flag(include_notes))

    def replace_text(self, replacements: dict[str, str], *, recalculate: bool = False) -> int:
        """Return the number of replacements. With recalculate, a changed workbook also calculates its formulas."""
        _flag(recalculate)
        if not isinstance(replacements, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in replacements.items()):
            raise SwiftOfficeError("Expected a dictionary mapping strings to strings.")
        count = c_int32()
        _check(_get_lib().swiftoffice_doc_replace_text_json(self._ptr, json.dumps(replacements).encode(), byref(count)))
        if recalculate and count.value and self.format == "xlsx":
            self.recalculate()
        return count.value

    def export(self, format: ExportFormat = "pdf", *, page: int | None = None,
               scale: float = 2.0, quality: float = 0.9) -> bytes:
        if page is None:
            page = -1 if str(format).lower().strip(". ").startswith(("pdf", "htm")) else 0
        return _bytes(_get_lib().swiftoffice_doc_export, self._ptr, _opt_str(format), _index(page), _number(scale), _number(quality))

    def convert(self, target: str, *, password: str | None = None, sheet: int | str | None = None,
                csv: CSVOptions | None = None) -> bytes:
        """For CSV and TSV, sheet is the index or name of the worksheet. The default is the first one."""
        convert_ex = _get_lib().swiftoffice_doc_convert_ex
        return _bytes(lambda *args: convert_ex(*args, None), self._ptr, _opt_str(target), _opt_str(password),
                      _csv_options(csv, sheet))

    def conversion(self, format: str, *, password: str | None = None, sheet: int | str | None = None,
                   csv: CSVOptions | None = None) -> ConversionResult:
        """Return the converted bytes and issues from the same conversion. Options as in convert."""
        lib = _get_lib()
        data, size, issues = c_void_p(), c_size_t(), c_void_p()
        _check(lib.swiftoffice_doc_convert_ex(
            self._ptr, _opt_str(format), _opt_str(password), _csv_options(csv, sheet), byref(data), byref(size), byref(issues)
        ))
        try:
            return ConversionResult(ctypes.string_at(data, size.value), json.loads(ctypes.string_at(issues)))
        finally:
            lib.swiftoffice_string_free(issues)
            lib.swiftoffice_buffer_free(data)

    def save_bytes(self, password: str | None = None) -> bytes:
        return _bytes(_get_lib().swiftoffice_doc_save_bytes, self._ptr, _opt_str(password))

    def sanitize(self, profile: Profile = "standard") -> SanitizeReport:
        return json.loads(_string(_get_lib().swiftoffice_doc_sanitize, self._ptr, _opt_str(profile)))

    def recalculate(self) -> list[FormulaError]:
        return json.loads(_string(_get_lib().swiftoffice_xlsx_recalculate, self._ptr))

    def read_cell(self, a1: str, sheet: int = 0) -> CellReading:
        """The stored value with its type. Dates are ISO 8601 text in UTC."""
        return json.loads(_string(_get_lib().swiftoffice_xlsx_read_cell_json, self._ptr, _index(sheet), _opt_str(a1)))

    def get_cell(self, a1: str, sheet: int = 0) -> str:
        """The text that Excel shows."""
        return _string(_get_lib().swiftoffice_xlsx_get_cell_text, self._ptr, _index(sheet), _opt_str(a1))

    @property
    def sheet_names(self) -> list[str]:
        return json.loads(_string(_get_lib().swiftoffice_xlsx_sheet_names_json, self._ptr))

    def get_range(self, a1: str, sheet: int = 0) -> list[list[str]]:
        """Read displayed text in row order, e.g. get_range("A1:C4")."""
        if not isinstance(a1, str):
            raise SwiftOfficeError("Expected an A1 range.")
        start, _, end = a1.partition(":")
        row, column = _address(start)
        last_row, last_column = _address(end)
        if last_row < row or last_column < column:
            raise SwiftOfficeError("Expected the top-left and bottom-right cells, in order.")
        if (last_row - row + 1) * (last_column - column + 1) > 1_000_000:
            raise SwiftOfficeError("Read at most 1,000,000 cells at once.", StatusCode.LIMIT)
        columns = [_column(i) for i in range(column, last_column + 1)]
        return [[self.get_cell(f"{name}{i}", sheet) for name in columns] for i in range(row, last_row + 1)]

    def set_rows(self, start: str, rows: Sequence[Sequence[str | float]], sheet: int = 0) -> None:
        """Write text and numbers from the top-left cell. Strings are always literal text."""
        _ = self._ptr
        row, column = _address(start)
        if not isinstance(rows, Sequence) or isinstance(rows, (str, bytes)) or row + len(rows) - 1 > 1_048_576:
            raise SwiftOfficeError("Expected rows that fit in the Excel grid.")
        # Check the entire input before mutating the first cell.
        for values in rows:
            if not isinstance(values, Sequence) or isinstance(values, (str, bytes)) or column + len(values) - 1 > 16_384:
                raise SwiftOfficeError("Expected columns that fit in the Excel grid.")
            for value in values:
                if isinstance(value, str):
                    _opt_str(value)
                    if len(value.encode("utf-16-le")) > 65_534:
                        raise SwiftOfficeError("Cell text exceeds 32,767 UTF-16 code units.")
                elif not math.isfinite(_number(value)):
                    raise SwiftOfficeError("Number must be finite.")
        for i, values in enumerate(rows, row):
            for j, value in enumerate(values, column):
                cell = f"{_column(j)}{i}"
                if isinstance(value, str):
                    self.set_cell_text(cell, value, sheet)
                else:
                    self.set_cell_number(cell, value, sheet)

    def set_cell_text(self, a1: str, value: str, sheet: int = 0) -> None:
        _check(_get_lib().swiftoffice_xlsx_set_cell_text(self._ptr, _index(sheet), _opt_str(a1), _opt_str(value)))

    def set_cell_number(self, a1: str, value: float, sheet: int = 0) -> None:
        _check(_get_lib().swiftoffice_xlsx_set_cell_number(self._ptr, _index(sheet), _opt_str(a1), _number(value)))

    def set_cell_bool(self, a1: str, value: bool, sheet: int = 0) -> None:
        _check(_get_lib().swiftoffice_xlsx_set_cell_bool(self._ptr, _index(sheet), _opt_str(a1), _flag(value)))

    def set_cell_date(self, a1: str, value: datetime.date | str, sheet: int = 0) -> None:
        """Write a date, a datetime or ISO 8601 text. Excel has no time zones: a value with one is written in UTC."""
        if isinstance(value, datetime.datetime) and value.utcoffset() is not None:
            value = value.astimezone(datetime.timezone.utc)
        text = value.isoformat() if isinstance(value, datetime.date) else value
        _check(_get_lib().swiftoffice_xlsx_set_cell_date(self._ptr, _index(sheet), _opt_str(a1), _opt_str(text)))

    def set_cell_blank(self, a1: str, sheet: int = 0) -> None:
        """Remove the value and the formula, and keep the formatting."""
        _check(_get_lib().swiftoffice_xlsx_set_cell_blank(self._ptr, _index(sheet), _opt_str(a1)))

    def set_cell_formula(self, a1: str, formula: str, sheet: int = 0) -> None:
        """Does not check the formula. validate() reports XLSX_INVALID_FORMULA and saving raises StatusCode.CONTENT."""
        _check(_get_lib().swiftoffice_xlsx_set_cell_formula(self._ptr, _index(sheet), _opt_str(a1), _opt_str(formula)))


def convert_bytes(data: Bytes, target: str, *, output_password: str | None = None, **options: Any) -> bytes:
    with Document.from_bytes(data, **options) as doc:
        return doc.convert(target, password=output_password)


def export_bytes(data: Bytes, format: ExportFormat = "pdf", *, page: int | None = None,
                 scale: float = 2.0, quality: float = 0.9, **options: Any) -> bytes:
    with Document.from_bytes(data, **options) as doc:
        return doc.export(format, page=page, scale=scale, quality=quality)


def extract_text_bytes(data: Bytes, *, markdown: bool = False, include_notes: bool = False, **options: Any) -> str:
    with Document.from_bytes(data, **options) as doc:
        return doc.extract_text(markdown=markdown, include_notes=include_notes)


@contextmanager
def _edit(data: Bytes, options: dict[str, Any], output_password: str | None,
          remove_password: bool) -> Iterator[tuple[Document, str | None]]:
    raw, _ = _buf(data)
    with Document.from_bytes(raw, **options) as doc:
        if _flag(remove_password):
            if output_password is not None:
                raise SwiftOfficeError("Cannot combine remove_password=True with output_password.")
        elif output_password is None and options.get("password") is not None:
            # Office encryption uses compound files; encrypted OpenDocument packages are ZIP archives.
            # An unused password must not lock a plain file.
            if raw.startswith((b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1", b"PK\x03\x04")):
                report = inspect_bytes(raw, limits=options.get("limits"))
                if report["isEncryptedOOXML"] or report.get("encryptionMetadata") is not None:
                    output_password = options["password"]
        yield doc, output_password


def replace_text_bytes(data: Bytes, replacements: dict[str, str], *, output_password: str | None = None,
                       remove_password: bool = False, recalculate: bool = True, **options: Any) -> tuple[bytes, int]:
    with _edit(data, options, output_password, remove_password) as (doc, password):
        count = doc.replace_text(replacements, recalculate=recalculate)
        return doc.save_bytes(password), count


def recalculate_bytes(data: Bytes, *, output_password: str | None = None,
                      remove_password: bool = False, **options: Any) -> bytes:
    with _edit(data, options, output_password, remove_password) as (doc, password):
        doc.recalculate()
        return doc.save_bytes(password)


def sanitize_bytes(data: Bytes, *, profile: Profile = "standard", output_password: str | None = None,
                   remove_password: bool = False, **options: Any) -> tuple[bytes, SanitizeReport]:
    with _edit(data, options, output_password, remove_password) as (doc, password):
        report = doc.sanitize(profile)
        return doc.save_bytes(password), report
