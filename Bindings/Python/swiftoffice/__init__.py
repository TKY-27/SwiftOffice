from __future__ import annotations
import ctypes
from ctypes import POINTER, byref, c_char_p, c_double, c_int, c_int32, c_size_t, c_uint8, c_void_p
import ctypes.util
import json
import os
from pathlib import Path
import sys
from typing import Any

__all__ = ["SwiftOfficeError", "Document", "version", "inspect_bytes"]


class SwiftOfficeError(RuntimeError):
    pass


_SIGS: dict[str, tuple[list[Any], Any]] = {
    "swiftoffice_version": ([], c_char_p),
    "swiftoffice_copy_last_error": ([], c_void_p),
    "swiftoffice_doc_open_bytes": ([POINTER(c_uint8), c_size_t, c_char_p, POINTER(c_void_p)], c_int),
    "swiftoffice_doc_open_file": ([c_char_p, c_char_p, POINTER(c_void_p)], c_int),
    "swiftoffice_doc_close": ([c_void_p], None),
    "swiftoffice_doc_format": ([c_void_p], c_char_p),
    "swiftoffice_doc_extract_text": ([c_void_p, POINTER(c_void_p)], c_int),
    "swiftoffice_doc_page_count": ([c_void_p], c_int32),
    "swiftoffice_doc_export_pdf": ([c_void_p, POINTER(c_void_p), POINTER(c_size_t)], c_int),
    "swiftoffice_doc_export_svg": ([c_void_p, c_int32, POINTER(c_void_p), POINTER(c_size_t)], c_int),
    "swiftoffice_doc_export_png": ([c_void_p, c_int32, c_double, POINTER(c_void_p), POINTER(c_size_t)], c_int),
    "swiftoffice_doc_save_bytes": ([c_void_p, c_char_p, POINTER(c_void_p), POINTER(c_size_t)], c_int),
    "swiftoffice_doc_sanitize": ([c_void_p, POINTER(c_void_p)], c_int),
    "swiftoffice_doc_diff_json": ([c_void_p, c_void_p, POINTER(c_void_p)], c_int),
    "swiftoffice_inspect_bytes_json": ([POINTER(c_uint8), c_size_t, POINTER(c_void_p)], c_int),
    "swiftoffice_xlsx_recalculate": ([c_void_p], c_int),
    "swiftoffice_xlsx_get_cell_text": ([c_void_p, c_int32, c_char_p, POINTER(c_void_p)], c_int),
    "swiftoffice_xlsx_set_cell_text": ([c_void_p, c_int32, c_char_p, c_char_p], c_int),
    "swiftoffice_xlsx_set_cell_number": ([c_void_p, c_int32, c_char_p, c_double], c_int),
    "swiftoffice_xlsx_set_cell_formula": ([c_void_p, c_int32, c_char_p, c_char_p], c_int),
    "swiftoffice_buffer_free": ([c_void_p], None),
    "swiftoffice_string_free": ([c_void_p], None),
}
_LIB: ctypes.CDLL | None = None


def _get_lib() -> ctypes.CDLL:
    global _LIB
    if _LIB is not None:
        return _LIB
    name = {"darwin": "libSwiftOfficeC.dylib", "win32": "SwiftOfficeC.dll"}.get(sys.platform, "libSwiftOfficeC.so")
    roots = [Path.cwd(), Path(__file__).resolve().parents[3]]
    candidates = [os.environ["SWIFTOFFICE_LIB_PATH"]] if os.environ.get("SWIFTOFFICE_LIB_PATH") else []
    candidates += [str(r / ".build" / cfg / name) for r in roots for cfg in ("release", "debug")]
    found = next((p for p in candidates if Path(p).is_file()), None) or ctypes.util.find_library("SwiftOfficeC")
    if not found:
        raise SwiftOfficeError(f"Could not locate {name}; set SWIFTOFFICE_LIB_PATH or run `swift build`.")
    lib = ctypes.CDLL(found)
    for sym, (args, res) in _SIGS.items():
        fn = getattr(lib, sym)
        fn.argtypes, fn.restype = args, res
    _LIB = lib
    return lib


def _buf(data: bytes | bytearray | memoryview) -> tuple[Any, int]:
    raw = bytes(data)
    return (c_uint8 * len(raw)).from_buffer_copy(raw), len(raw)


def _check(rc: int) -> None:
    if rc == 0:
        return
    lib = _get_lib()
    err_ptr = lib.swiftoffice_copy_last_error()
    msg = f"SwiftOffice error (code {rc})"
    if err_ptr:
        try:
            msg = ctypes.string_at(err_ptr).decode("utf-8", errors="replace")
        finally:
            lib.swiftoffice_string_free(err_ptr)
    raise SwiftOfficeError(msg)


def _take_str(ptr: c_void_p) -> str:
    if not ptr.value:
        return ""
    try:
        return ctypes.string_at(ptr.value).decode("utf-8")
    finally:
        _get_lib().swiftoffice_string_free(ptr)


def _take_bytes(ptr: c_void_p, length: c_size_t) -> bytes:
    if not ptr.value:
        return b""
    try:
        return ctypes.string_at(ptr.value, length.value)
    finally:
        _get_lib().swiftoffice_buffer_free(ptr)


def version() -> str:
    raw = _get_lib().swiftoffice_version()
    return raw.decode("utf-8") if raw else ""


def inspect_bytes(data: bytes | bytearray | memoryview) -> dict[str, Any]:
    arr, n = _buf(data)
    out = c_void_p()
    _check(_get_lib().swiftoffice_inspect_bytes_json(arr, n, byref(out)))
    return json.loads(_take_str(out))


class Document:
    _handle: c_void_p | None = None

    def __init__(self, handle: c_void_p) -> None:
        self._handle = handle

    @classmethod
    def from_file(cls, path: str | os.PathLike[str], password: str | None = None) -> Document:
        out = c_void_p()
        pw = password.encode("utf-8") if password is not None else None
        _check(_get_lib().swiftoffice_doc_open_file(os.fsencode(path), pw, byref(out)))
        return cls(out)

    @classmethod
    def from_bytes(cls, data: bytes | bytearray | memoryview, password: str | None = None) -> Document:
        arr, n = _buf(data)
        out = c_void_p()
        pw = password.encode("utf-8") if password is not None else None
        _check(_get_lib().swiftoffice_doc_open_bytes(arr, n, pw, byref(out)))
        return cls(out)

    @property
    def _ptr(self) -> c_void_p:
        if not self._handle or not self._handle.value:
            raise SwiftOfficeError("Document is closed")
        return self._handle

    def close(self) -> None:
        h, self._handle = self._handle, None
        if h and h.value and _LIB is not None:
            _LIB.swiftoffice_doc_close(h)

    def __enter__(self) -> Document:
        return self

    def __exit__(self, *_: Any) -> None:
        self.close()

    def __del__(self) -> None:
        self.close()

    @property
    def format(self) -> str:
        raw = _get_lib().swiftoffice_doc_format(self._ptr)
        return raw.decode("utf-8") if raw else ""

    @property
    def page_count(self) -> int:
        n = int(_get_lib().swiftoffice_doc_page_count(self._ptr))
        if n < 0:
            _check(n)
        return n

    def extract_text(self) -> str:
        out = c_void_p()
        _check(_get_lib().swiftoffice_doc_extract_text(self._ptr, byref(out)))
        return _take_str(out)

    def export_pdf(self) -> bytes:
        ptr, n = c_void_p(), c_size_t()
        _check(_get_lib().swiftoffice_doc_export_pdf(self._ptr, byref(ptr), byref(n)))
        return _take_bytes(ptr, n)

    def export_svg(self, page: int = 0) -> bytes:
        ptr, n = c_void_p(), c_size_t()
        _check(_get_lib().swiftoffice_doc_export_svg(self._ptr, page, byref(ptr), byref(n)))
        return _take_bytes(ptr, n)

    def export_png(self, page: int = 0, scale: float = 2.0) -> bytes:
        ptr, n = c_void_p(), c_size_t()
        _check(_get_lib().swiftoffice_doc_export_png(self._ptr, page, float(scale), byref(ptr), byref(n)))
        return _take_bytes(ptr, n)

    def save_bytes(self, password: str | None = None) -> bytes:
        ptr, n = c_void_p(), c_size_t()
        pw = password.encode("utf-8") if password is not None else None
        _check(_get_lib().swiftoffice_doc_save_bytes(self._ptr, pw, byref(ptr), byref(n)))
        return _take_bytes(ptr, n)

    def sanitize(self) -> dict[str, Any]:
        out = c_void_p()
        _check(_get_lib().swiftoffice_doc_sanitize(self._ptr, byref(out)))
        return json.loads(_take_str(out))

    def diff(self, other: Document) -> dict[str, Any]:
        out = c_void_p()
        _check(_get_lib().swiftoffice_doc_diff_json(self._ptr, other._ptr, byref(out)))
        return json.loads(_take_str(out))

    def recalculate(self) -> None:
        _check(_get_lib().swiftoffice_xlsx_recalculate(self._ptr))

    def get_cell(self, a1: str, sheet: int = 0) -> str:
        out = c_void_p()
        _check(_get_lib().swiftoffice_xlsx_get_cell_text(self._ptr, sheet, a1.encode("utf-8"), byref(out)))
        return _take_str(out)

    def set_cell_text(self, a1: str, value: str, sheet: int = 0) -> None:
        _check(_get_lib().swiftoffice_xlsx_set_cell_text(self._ptr, sheet, a1.encode("utf-8"), value.encode("utf-8")))

    def set_cell_number(self, a1: str, value: float, sheet: int = 0) -> None:
        _check(_get_lib().swiftoffice_xlsx_set_cell_number(self._ptr, sheet, a1.encode("utf-8"), float(value)))

    def set_cell_formula(self, a1: str, formula: str, sheet: int = 0) -> None:
        _check(_get_lib().swiftoffice_xlsx_set_cell_formula(self._ptr, sheet, a1.encode("utf-8"), formula.encode("utf-8")))
