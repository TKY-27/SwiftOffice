from __future__ import annotations

import ctypes
from ctypes import POINTER, byref, c_char_p, c_double, c_int32, c_size_t, c_uint8, c_void_p
import ctypes.util
import json
import os
from pathlib import Path
import sys
import threading
from typing import Any

__all__ = [
    "SwiftOfficeError",
    "StatusCode",
    "Document",
    "version",
    "detect_format",
    "inspect_bytes",
    "inspect_file",
    "validate_bytes",
    "extract_text_bytes",
    "replace_text_bytes",
    "export_bytes",
    "convert_bytes",
    "encrypt_bytes",
    "decrypt_bytes",
    "sanitize_bytes",
    "diff_bytes",
    "recalculate_bytes",
]

_SINGLE_PAGE_FORMATS = frozenset({"svg", "png", "jpg", "jpeg", "csv", "tsv"})


class StatusCode:
    OK = 0
    ERR_INVALID_ARG = 1
    ERR_IO = 2
    ERR_PARSE = 3
    ERR_ENCRYPTED = 4
    ERR_SECURITY = 5
    ERR_RENDER = 6
    ERR_VALIDATION = 7


class SwiftOfficeError(RuntimeError):
    def __init__(self, message: str, status_code: int = StatusCode.ERR_PARSE) -> None:
        super().__init__(message)
        self.status_code = status_code


_SIGS: dict[str, tuple[list[Any], Any]] = {
    "swiftoffice_version": ([], c_char_p),
    "swiftoffice_last_error": ([], c_char_p),
    "swiftoffice_copy_last_error": ([], c_void_p),
    "swiftoffice_doc_open_bytes": ([POINTER(c_uint8), c_size_t, c_char_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_doc_open_bytes_ex": ([POINTER(c_uint8), c_size_t, c_char_p, c_int32, POINTER(c_void_p)], c_int32),
    "swiftoffice_doc_open_file": ([c_char_p, c_char_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_doc_open_file_ex": ([c_char_p, c_char_p, c_int32, POINTER(c_void_p)], c_int32),
    "swiftoffice_doc_close": ([c_void_p], None),
    "swiftoffice_doc_format": ([c_void_p], c_char_p),
    "swiftoffice_detect_format_bytes": ([POINTER(c_uint8), c_size_t, c_char_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_detect_format_bytes_ex": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_int32, POINTER(c_void_p)],
        c_int32,
    ),
    "swiftoffice_inspect_bytes_json": ([POINTER(c_uint8), c_size_t, POINTER(c_void_p)], c_int32),
    "swiftoffice_inspect_bytes_json_ex": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_int32, POINTER(c_void_p)],
        c_int32,
    ),
    "swiftoffice_inspect_file_json": ([c_char_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_inspect_file_json_ex": ([c_char_p, c_char_p, c_int32, POINTER(c_void_p)], c_int32),
    "swiftoffice_doc_summary_json": ([c_void_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_doc_validate_json": ([c_void_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_validate_bytes_json": ([POINTER(c_uint8), c_size_t, c_char_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_validate_bytes_json_ex": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_int32, POINTER(c_void_p)],
        c_int32,
    ),
    "swiftoffice_doc_extract_text": ([c_void_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_extract_text_bytes": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_int32, c_int32, POINTER(c_void_p)],
        c_int32,
    ),
    "swiftoffice_extract_text_bytes_ex": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_int32, c_int32, c_int32, POINTER(c_void_p)],
        c_int32,
    ),
    "swiftoffice_doc_replace_text_json": ([c_void_p, c_char_p, POINTER(c_int32)], c_int32),
    "swiftoffice_replace_text_bytes": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_char_p, POINTER(c_void_p), POINTER(c_size_t), POINTER(c_int32)],
        c_int32,
    ),
    "swiftoffice_replace_text_bytes_ex": (
        [
            POINTER(c_uint8),
            c_size_t,
            c_char_p,
            c_char_p,
            c_int32,
            POINTER(c_void_p),
            POINTER(c_size_t),
            POINTER(c_int32),
        ],
        c_int32,
    ),
    "swiftoffice_doc_page_count": ([c_void_p], c_int32),
    "swiftoffice_doc_export_pdf": ([c_void_p, POINTER(c_void_p), POINTER(c_size_t)], c_int32),
    "swiftoffice_doc_export_svg": ([c_void_p, c_int32, POINTER(c_void_p), POINTER(c_size_t)], c_int32),
    "swiftoffice_doc_export_png": ([c_void_p, c_int32, c_double, POINTER(c_void_p), POINTER(c_size_t)], c_int32),
    "swiftoffice_doc_export": ([c_void_p, c_char_p, c_int32, c_double, POINTER(c_void_p), POINTER(c_size_t)], c_int32),
    "swiftoffice_export_bytes": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_char_p, c_int32, c_double, POINTER(c_void_p), POINTER(c_size_t)],
        c_int32,
    ),
    "swiftoffice_export_bytes_ex": (
        [
            POINTER(c_uint8),
            c_size_t,
            c_char_p,
            c_char_p,
            c_int32,
            c_double,
            c_int32,
            POINTER(c_void_p),
            POINTER(c_size_t),
        ],
        c_int32,
    ),
    "swiftoffice_doc_convert": ([c_void_p, c_char_p, c_char_p, POINTER(c_void_p), POINTER(c_size_t)], c_int32),
    "swiftoffice_convert_bytes": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_char_p, c_char_p, POINTER(c_void_p), POINTER(c_size_t)],
        c_int32,
    ),
    "swiftoffice_convert_bytes_ex": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_char_p, c_char_p, c_int32, POINTER(c_void_p), POINTER(c_size_t)],
        c_int32,
    ),
    "swiftoffice_doc_save_bytes": ([c_void_p, c_char_p, POINTER(c_void_p), POINTER(c_size_t)], c_int32),
    "swiftoffice_encrypt_bytes": ([POINTER(c_uint8), c_size_t, c_char_p, POINTER(c_void_p), POINTER(c_size_t)], c_int32),
    "swiftoffice_encrypt_bytes_ex": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_int32, POINTER(c_void_p), POINTER(c_size_t)],
        c_int32,
    ),
    "swiftoffice_decrypt_bytes": ([POINTER(c_uint8), c_size_t, c_char_p, POINTER(c_void_p), POINTER(c_size_t)], c_int32),
    "swiftoffice_decrypt_bytes_ex": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_int32, POINTER(c_void_p), POINTER(c_size_t)],
        c_int32,
    ),
    "swiftoffice_doc_sanitize": ([c_void_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_doc_sanitize_profile": ([c_void_p, c_char_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_sanitize_bytes": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_char_p, POINTER(c_void_p), POINTER(c_size_t), POINTER(c_void_p)],
        c_int32,
    ),
    "swiftoffice_sanitize_bytes_ex": (
        [
            POINTER(c_uint8),
            c_size_t,
            c_char_p,
            c_char_p,
            c_int32,
            POINTER(c_void_p),
            POINTER(c_size_t),
            POINTER(c_void_p),
        ],
        c_int32,
    ),
    "swiftoffice_doc_diff_json": ([c_void_p, c_void_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_diff_bytes_json": (
        [POINTER(c_uint8), c_size_t, POINTER(c_uint8), c_size_t, c_char_p, POINTER(c_void_p)],
        c_int32,
    ),
    "swiftoffice_diff_bytes_json_ex": (
        [POINTER(c_uint8), c_size_t, POINTER(c_uint8), c_size_t, c_char_p, c_int32, POINTER(c_void_p)],
        c_int32,
    ),
    "swiftoffice_xlsx_recalculate": ([c_void_p], c_int32),
    "swiftoffice_recalculate_bytes": (
        [POINTER(c_uint8), c_size_t, c_char_p, POINTER(c_void_p), POINTER(c_size_t)],
        c_int32,
    ),
    "swiftoffice_recalculate_bytes_ex": (
        [POINTER(c_uint8), c_size_t, c_char_p, c_int32, POINTER(c_void_p), POINTER(c_size_t)],
        c_int32,
    ),
    "swiftoffice_xlsx_get_cell_text": ([c_void_p, c_int32, c_char_p, POINTER(c_void_p)], c_int32),
    "swiftoffice_xlsx_set_cell_text": ([c_void_p, c_int32, c_char_p, c_char_p], c_int32),
    "swiftoffice_xlsx_set_cell_number": ([c_void_p, c_int32, c_char_p, c_double], c_int32),
    "swiftoffice_xlsx_set_cell_formula": ([c_void_p, c_int32, c_char_p, c_char_p], c_int32),
    "swiftoffice_buffer_free": ([c_void_p], None),
    "swiftoffice_string_free": ([c_void_p], None),
}
_LIB: ctypes.CDLL | None = None
_LIB_LOCK = threading.Lock()


def _get_lib() -> ctypes.CDLL:
    global _LIB
    if _LIB is not None:
        return _LIB
    with _LIB_LOCK:
        if _LIB is not None:
            return _LIB
        name = {"darwin": "libSwiftOfficeC.dylib", "win32": "SwiftOfficeC.dll"}.get(sys.platform, "libSwiftOfficeC.so")
        roots = [Path.cwd(), Path(__file__).resolve().parents[3]]
        candidates: list[str] = [os.environ["SWIFTOFFICE_LIB_PATH"]] if os.environ.get("SWIFTOFFICE_LIB_PATH") else []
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
        found = next((p for p in candidates if Path(p).is_file()), None) or ctypes.util.find_library("SwiftOfficeC")
        if not found:
            raise SwiftOfficeError(
                f"Could not locate {name}; set SWIFTOFFICE_LIB_PATH or run `swift build`.",
                StatusCode.ERR_IO,
            )
        lib = ctypes.CDLL(found)
        for sym, (args, res) in _SIGS.items():
            fn = getattr(lib, sym)
            fn.argtypes, fn.restype = args, res
        _LIB = lib
        return lib


def _buf(data: bytes | bytearray | memoryview) -> tuple[Any, int]:
    raw = bytes(data)
    if not raw:
        return None, 0
    return (c_uint8 * len(raw)).from_buffer_copy(raw), len(raw)


def _opt_str(text: str | None) -> bytes | None:
    return text.encode("utf-8") if text is not None else None


def _resolve_page(format_raw: str, page: int | None) -> int:
    if page is None:
        return 0 if format_raw.strip().lower() in _SINGLE_PAGE_FORMATS else -1
    if isinstance(page, bool) or not isinstance(page, int) or page < -(2**31) or page > (2**31 - 1):
        raise SwiftOfficeError("Page index must be a 32-bit integer.", StatusCode.ERR_INVALID_ARG)
    return page


def _validate_int32(val: int, label: str) -> int:
    if isinstance(val, bool) or not isinstance(val, int) or val < -(2**31) or val > (2**31 - 1):
        raise SwiftOfficeError(f"{label} must be a 32-bit integer.", StatusCode.ERR_INVALID_ARG)
    return val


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
    raise SwiftOfficeError(msg, int(rc))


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


# MARK: - Stateless Buffer Operations


def version() -> str:
    raw = _get_lib().swiftoffice_version()
    return raw.decode("utf-8") if raw else ""


def detect_format(
    data: bytes | bytearray | memoryview,
    password: str | None = None,
    *,
    allow_macros: bool = False,
) -> str:
    arr, n = _buf(data)
    out = c_void_p()
    _check(
        _get_lib().swiftoffice_detect_format_bytes_ex(
            arr, n, _opt_str(password), int(bool(allow_macros)), byref(out)
        )
    )
    return _take_str(out)


def inspect_bytes(
    data: bytes | bytearray | memoryview,
    *,
    password: str | None = None,
    allow_macros: bool = False,
) -> dict[str, Any]:
    arr, n = _buf(data)
    out = c_void_p()
    _check(
        _get_lib().swiftoffice_inspect_bytes_json_ex(
            arr, n, _opt_str(password), int(bool(allow_macros)), byref(out)
        )
    )
    return json.loads(_take_str(out))


def inspect_file(
    path: str | os.PathLike[str],
    *,
    password: str | None = None,
    allow_macros: bool = False,
) -> dict[str, Any]:
    out = c_void_p()
    _check(
        _get_lib().swiftoffice_inspect_file_json_ex(
            os.fsencode(path), _opt_str(password), int(bool(allow_macros)), byref(out)
        )
    )
    return json.loads(_take_str(out))


def validate_bytes(
    data: bytes | bytearray | memoryview,
    password: str | None = None,
    *,
    allow_macros: bool = False,
) -> dict[str, Any]:
    arr, n = _buf(data)
    out = c_void_p()
    _check(
        _get_lib().swiftoffice_validate_bytes_json_ex(
            arr, n, _opt_str(password), int(bool(allow_macros)), byref(out)
        )
    )
    return json.loads(_take_str(out))


def extract_text_bytes(
    data: bytes | bytearray | memoryview,
    *,
    password: str | None = None,
    markdown: bool = False,
    include_notes: bool = True,
    allow_macros: bool = False,
) -> str:
    arr, n = _buf(data)
    out = c_void_p()
    _check(
        _get_lib().swiftoffice_extract_text_bytes_ex(
            arr,
            n,
            _opt_str(password),
            int(bool(markdown)),
            int(bool(include_notes)),
            int(bool(allow_macros)),
            byref(out),
        )
    )
    return _take_str(out)


def replace_text_bytes(
    data: bytes | bytearray | memoryview,
    replacements: dict[str, str],
    *,
    password: str | None = None,
    allow_macros: bool = False,
) -> tuple[bytes, int]:
    arr, n = _buf(data)
    ptr, out_len, count = c_void_p(), c_size_t(), c_int32(0)
    payload = json.dumps(replacements).encode("utf-8")
    _check(
        _get_lib().swiftoffice_replace_text_bytes_ex(
            arr,
            n,
            _opt_str(password),
            payload,
            int(bool(allow_macros)),
            byref(ptr),
            byref(out_len),
            byref(count),
        )
    )
    return _take_bytes(ptr, out_len), int(count.value)


def export_bytes(
    data: bytes | bytearray | memoryview,
    format: str = "pdf",
    *,
    password: str | None = None,
    page: int | None = None,
    scale: float = 2.0,
    allow_macros: bool = False,
) -> bytes:
    arr, n = _buf(data)
    resolved_page = _resolve_page(format, page)
    ptr, out_len = c_void_p(), c_size_t()
    _check(
        _get_lib().swiftoffice_export_bytes_ex(
            arr,
            n,
            _opt_str(password),
            format.encode("utf-8"),
            resolved_page,
            float(scale),
            int(bool(allow_macros)),
            byref(ptr),
            byref(out_len),
        )
    )
    return _take_bytes(ptr, out_len)


def convert_bytes(
    data: bytes | bytearray | memoryview,
    target_format: str,
    *,
    password: str | None = None,
    output_password: str | None = None,
    allow_macros: bool = False,
) -> bytes:
    arr, n = _buf(data)
    ptr, out_len = c_void_p(), c_size_t()
    _check(
        _get_lib().swiftoffice_convert_bytes_ex(
            arr,
            n,
            target_format.encode("utf-8"),
            _opt_str(password),
            _opt_str(output_password),
            int(bool(allow_macros)),
            byref(ptr),
            byref(out_len),
        )
    )
    return _take_bytes(ptr, out_len)


def encrypt_bytes(
    data: bytes | bytearray | memoryview,
    password: str,
    *,
    allow_macros: bool = False,
) -> bytes:
    arr, n = _buf(data)
    ptr, out_len = c_void_p(), c_size_t()
    _check(
        _get_lib().swiftoffice_encrypt_bytes_ex(
            arr, n, password.encode("utf-8"), int(bool(allow_macros)), byref(ptr), byref(out_len)
        )
    )
    return _take_bytes(ptr, out_len)


def decrypt_bytes(
    data: bytes | bytearray | memoryview,
    password: str,
    *,
    allow_macros: bool = False,
) -> bytes:
    arr, n = _buf(data)
    ptr, out_len = c_void_p(), c_size_t()
    _check(
        _get_lib().swiftoffice_decrypt_bytes_ex(
            arr, n, password.encode("utf-8"), int(bool(allow_macros)), byref(ptr), byref(out_len)
        )
    )
    return _take_bytes(ptr, out_len)


def sanitize_bytes(
    data: bytes | bytearray | memoryview,
    *,
    profile: str = "government",
    password: str | None = None,
    allow_macros: bool = False,
) -> tuple[bytes, dict[str, Any]]:
    arr, n = _buf(data)
    ptr, out_len, rep_ptr = c_void_p(), c_size_t(), c_void_p()
    _check(
        _get_lib().swiftoffice_sanitize_bytes_ex(
            arr,
            n,
            _opt_str(password),
            profile.encode("utf-8"),
            int(bool(allow_macros)),
            byref(ptr),
            byref(out_len),
            byref(rep_ptr),
        )
    )
    return _take_bytes(ptr, out_len), json.loads(_take_str(rep_ptr))


def diff_bytes(
    lhs: bytes | bytearray | memoryview,
    rhs: bytes | bytearray | memoryview,
    *,
    password: str | None = None,
    allow_macros: bool = False,
) -> dict[str, Any]:
    l_arr, l_n = _buf(lhs)
    r_arr, r_n = _buf(rhs)
    out = c_void_p()
    _check(
        _get_lib().swiftoffice_diff_bytes_json_ex(
            l_arr, l_n, r_arr, r_n, _opt_str(password), int(bool(allow_macros)), byref(out)
        )
    )
    return json.loads(_take_str(out))


def recalculate_bytes(
    data: bytes | bytearray | memoryview,
    *,
    password: str | None = None,
    allow_macros: bool = False,
) -> bytes:
    arr, n = _buf(data)
    ptr, out_len = c_void_p(), c_size_t()
    _check(
        _get_lib().swiftoffice_recalculate_bytes_ex(
            arr, n, _opt_str(password), int(bool(allow_macros)), byref(ptr), byref(out_len)
        )
    )
    return _take_bytes(ptr, out_len)


# MARK: - Handle-Based Document Class


class Document:
    _handle: c_void_p | None = None

    def __init__(self, handle: c_void_p) -> None:
        self._handle = handle

    @classmethod
    def from_file(
        cls,
        path: str | os.PathLike[str],
        password: str | None = None,
        *,
        allow_macros: bool = False,
    ) -> Document:
        out = c_void_p()
        _check(
            _get_lib().swiftoffice_doc_open_file_ex(
                os.fsencode(path), _opt_str(password), int(bool(allow_macros)), byref(out)
            )
        )
        return cls(out)

    @classmethod
    def from_bytes(
        cls,
        data: bytes | bytearray | memoryview,
        password: str | None = None,
        *,
        allow_macros: bool = False,
    ) -> Document:
        arr, n = _buf(data)
        out = c_void_p()
        _check(
            _get_lib().swiftoffice_doc_open_bytes_ex(
                arr, n, _opt_str(password), int(bool(allow_macros)), byref(out)
            )
        )
        return cls(out)

    @property
    def _ptr(self) -> c_void_p:
        if not self._handle or not self._handle.value:
            raise SwiftOfficeError("Document is closed", StatusCode.ERR_INVALID_ARG)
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
            _check(StatusCode.ERR_RENDER)
        return n

    def summary(self) -> dict[str, Any]:
        out = c_void_p()
        _check(_get_lib().swiftoffice_doc_summary_json(self._ptr, byref(out)))
        return json.loads(_take_str(out))

    def validate(self) -> dict[str, Any]:
        out = c_void_p()
        _check(_get_lib().swiftoffice_doc_validate_json(self._ptr, byref(out)))
        return json.loads(_take_str(out))

    def extract_text(self) -> str:
        out = c_void_p()
        _check(_get_lib().swiftoffice_doc_extract_text(self._ptr, byref(out)))
        return _take_str(out)

    def replace_text(self, replacements: dict[str, str]) -> int:
        count = c_int32(0)
        payload = json.dumps(replacements).encode("utf-8")
        _check(_get_lib().swiftoffice_doc_replace_text_json(self._ptr, payload, byref(count)))
        return int(count.value)

    def export(self, format: str = "pdf", *, page: int | None = None, scale: float = 2.0) -> bytes:
        resolved_page = _resolve_page(format, page)
        ptr, n = c_void_p(), c_size_t()
        _check(
            _get_lib().swiftoffice_doc_export(
                self._ptr, format.encode("utf-8"), resolved_page, float(scale), byref(ptr), byref(n)
            )
        )
        return _take_bytes(ptr, n)

    def export_pdf(self) -> bytes:
        ptr, n = c_void_p(), c_size_t()
        _check(_get_lib().swiftoffice_doc_export_pdf(self._ptr, byref(ptr), byref(n)))
        return _take_bytes(ptr, n)

    def export_svg(self, page: int = 0) -> bytes:
        checked = _validate_int32(page, "page")
        ptr, n = c_void_p(), c_size_t()
        _check(_get_lib().swiftoffice_doc_export_svg(self._ptr, checked, byref(ptr), byref(n)))
        return _take_bytes(ptr, n)

    def export_png(self, page: int = 0, scale: float = 2.0) -> bytes:
        checked = _validate_int32(page, "page")
        ptr, n = c_void_p(), c_size_t()
        _check(_get_lib().swiftoffice_doc_export_png(self._ptr, checked, float(scale), byref(ptr), byref(n)))
        return _take_bytes(ptr, n)

    def convert(self, target_format: str, *, output_password: str | None = None) -> bytes:
        ptr, n = c_void_p(), c_size_t()
        _check(
            _get_lib().swiftoffice_doc_convert(
                self._ptr, target_format.encode("utf-8"), _opt_str(output_password), byref(ptr), byref(n)
            )
        )
        return _take_bytes(ptr, n)

    def save_bytes(self, password: str | None = None) -> bytes:
        ptr, n = c_void_p(), c_size_t()
        _check(_get_lib().swiftoffice_doc_save_bytes(self._ptr, _opt_str(password), byref(ptr), byref(n)))
        return _take_bytes(ptr, n)

    def sanitize(self, profile: str = "government") -> dict[str, Any]:
        out = c_void_p()
        _check(_get_lib().swiftoffice_doc_sanitize_profile(self._ptr, profile.encode("utf-8"), byref(out)))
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
