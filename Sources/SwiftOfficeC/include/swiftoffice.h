#ifndef SWIFTOFFICE_H
#define SWIFTOFFICE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* An open document. Only pointers to it are used. */
typedef struct swiftoffice_doc swiftoffice_doc_t;

/* Minor releases may add status codes. Include a default case when switching on a status. */
enum {
    SWIFTOFFICE_OK = 0,
    /* NULL where a value is required, text that is not UTF-8, a wrong index, or an unknown format or profile. */
    SWIFTOFFICE_ERR_INVALID_ARG = 1,
    /* A file cannot be read or written. */
    SWIFTOFFICE_ERR_FILE_ACCESS = 2,
    /* The data is not an Office document, or one of another kind than asked for. */
    SWIFTOFFICE_ERR_FILE_TYPE = 3,
    /* The document is damaged. */
    SWIFTOFFICE_ERR_DAMAGED = 4,
    /* The document needs a password and none was given. */
    SWIFTOFFICE_ERR_PASSWORD_REQUIRED = 5,
    /* The password does not open the document. */
    SWIFTOFFICE_ERR_WRONG_PASSWORD = 6,
    /* The document contains macros and allow_macros is 0. */
    SWIFTOFFICE_ERR_MACROS = 7,
    /* The document is larger, deeper or more complex than the limits allow. */
    SWIFTOFFICE_ERR_LIMIT = 8,
    /* The document cannot be converted to the requested format. */
    SWIFTOFFICE_ERR_UNSUPPORTED = 9,
    /* The document has content that Office would not accept, so it was not saved. */
    SWIFTOFFICE_ERR_CONTENT = 10,
    /* The operating system could not do its part, or memory ran out. */
    SWIFTOFFICE_ERR_SYSTEM = 11,
    /* The encryption method is not supported. */
    SWIFTOFFICE_ERR_UNSUPPORTED_ENCRYPTION = 12,
    /* The picture cannot be read or converted. */
    SWIFTOFFICE_ERR_UNSUPPORTED_PICTURE = 13
};

/* Fixed-width 32-bit status code matching Swift @_cdecl Int32 across all C99 compiler flags (including -fshort-enums). */
typedef int32_t swiftoffice_status_t;

/*
 * Ownership
 *   - `const char *` results of swiftoffice_version() and swiftoffice_doc_format() are static: never free them.
 *   - Every `char **out_*` result (and swiftoffice_copy_last_error()) is caller-owned: release it once with
 *     swiftoffice_string_free(). Every `uint8_t **out_bytes` result is caller-owned: release it once with
 *     swiftoffice_buffer_free(). Out pointers are reset to NULL (lengths to 0) before any work starts.
 *   - A swiftoffice_doc_t from swiftoffice_doc_open_* is caller-owned: release it once with
 *     swiftoffice_doc_close() after its last use. Input buffers and strings are only borrowed for the call.
 *
 * Errors
 *   - swiftoffice_last_error() describes the most recent failure on the calling thread (POSIX thread / Windows
 *     fiber; WASI has a single slot). The returned pointer is borrowed: it stays valid only until the next
 *     failing call on the same thread or thread exit. Use swiftoffice_copy_last_error() to keep the message.
 *
 * All inputs are borrowed. Strings are NUL-terminated UTF-8. Page and sheet indexes start at zero.
 * Calls on a handle are serialized. Close it only after every call has returned. Closing or freeing NULL is safe.
 * Output pointers are required unless marked optional. On failure they are reset to NULL or zero.
 */
typedef struct {
    size_t struct_size;
    const char *password;
    int32_t allow_macros;
    int64_t max_archive_size;
    int64_t max_entry_uncompressed_size;
    int64_t max_total_uncompressed_size;
    int64_t max_entry_count;
    int64_t max_compression_ratio;
    int64_t max_xml_depth;
    int64_t max_xml_node_count;
    int64_t max_image_dimension;
    int64_t max_image_pixels;
    int64_t max_slide_count;
    int64_t max_elements_per_slide;
} swiftoffice_open_options_t;

/* Pass NULL for defaults. Zero limits select defaults. A shorter struct supplies only complete fields.
 * struct_size must include itself and describe readable storage. Unknown trailing bytes must be zero.
 * Macros are refused on open unless allow_macros is nonzero. Inspection never executes macros. */
#define SWIFTOFFICE_OPEN_OPTIONS_INIT { sizeof(swiftoffice_open_options_t), NULL, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }

const char *swiftoffice_version(void);
const char *swiftoffice_last_error(void);
char *swiftoffice_copy_last_error(void);
void swiftoffice_buffer_free(uint8_t *bytes);
void swiftoffice_string_free(char *text);

/* filename_or_null is only a hint. Supply the extension for CSV or TSV input. */
swiftoffice_status_t swiftoffice_doc_open_bytes(const uint8_t *bytes, size_t len, const char *filename_or_null,
    const swiftoffice_open_options_t *options_or_null, swiftoffice_doc_t **out_doc);
swiftoffice_status_t swiftoffice_doc_open_file(const char *path, const swiftoffice_open_options_t *options_or_null,
    swiftoffice_doc_t **out_doc);
void swiftoffice_doc_close(swiftoffice_doc_t *doc);
/* Returns docx, xlsx, or pptx. A NULL handle returns NULL. */
const char *swiftoffice_doc_format(const swiftoffice_doc_t *doc);

/* Detection and inspection accept files with macros. Decryption returns the original bytes without opening them. An empty
 * password returns SWIFTOFFICE_ERR_PASSWORD_REQUIRED. */
swiftoffice_status_t swiftoffice_detect_format(const uint8_t *bytes, size_t len,
    const swiftoffice_open_options_t *options_or_null, char **out_format);
swiftoffice_status_t swiftoffice_inspect_json(const uint8_t *bytes, size_t len,
    const swiftoffice_open_options_t *options_or_null, char **out_json);
swiftoffice_status_t swiftoffice_decrypt(const uint8_t *bytes, size_t len, const char *password,
    uint8_t **out_bytes, size_t *out_len);

/* JSON object with summary, properties and pageCount. If layout fails, pageCount is null.
 * Call swiftoffice_doc_page_count separately for the layout error. */
swiftoffice_status_t swiftoffice_doc_info_json(const swiftoffice_doc_t *doc, char **out_json);
/* An array of conversion warnings for an editable target extension. */
swiftoffice_status_t swiftoffice_doc_conversion_issues_json(const swiftoffice_doc_t *doc, const char *target_extension, char **out_json);
swiftoffice_status_t swiftoffice_doc_validate_json(const swiftoffice_doc_t *doc, char **out_json);
swiftoffice_status_t swiftoffice_doc_diff_json(const swiftoffice_doc_t *doc, const swiftoffice_doc_t *other, char **out_json);
swiftoffice_status_t swiftoffice_doc_placeholders_json(const swiftoffice_doc_t *doc, char **out_json);
swiftoffice_status_t swiftoffice_doc_search_json(const swiftoffice_doc_t *doc, const char *text, int32_t case_sensitive,
    char **out_json);
/* include_notes adds speaker notes. In plain text it also adds Word headers, footers,
 * notes and comments, and notes attached to spreadsheet cells. */
swiftoffice_status_t swiftoffice_doc_extract_text(const swiftoffice_doc_t *doc, int32_t markdown, int32_t include_notes,
    char **out_text);
/* replacements is a JSON object mapping strings to strings. This and the xlsx_set_ functions do not calculate formulas:
 * call swiftoffice_xlsx_recalculate() after the last change if you need the results. */
swiftoffice_status_t swiftoffice_doc_replace_text_json(swiftoffice_doc_t *doc, const char *replacements, int32_t *out_count);
swiftoffice_status_t swiftoffice_doc_page_count(const swiftoffice_doc_t *doc, int32_t *out_count);
/* pdf and html accept -1 for all pages. svg, png and jpeg require one page. Suggested scale 2, JPEG quality 0.9. */
swiftoffice_status_t swiftoffice_doc_export(const swiftoffice_doc_t *doc, const char *format, int32_t page_index,
    double scale, double quality, uint8_t **out_bytes, size_t *out_len);
/* Output is unencrypted unless a nonempty password is supplied. An empty password fails. */
swiftoffice_status_t swiftoffice_doc_convert(const swiftoffice_doc_t *doc, const char *target_extension,
    const char *password_or_null, uint8_t **out_bytes, size_t *out_len);
swiftoffice_status_t swiftoffice_doc_save_bytes(const swiftoffice_doc_t *doc, const char *password_or_null,
    uint8_t **out_bytes, size_t *out_len);
/* Changes the open document. Profiles are standard (NULL), strict and maximum. */
swiftoffice_status_t swiftoffice_doc_sanitize(swiftoffice_doc_t *doc, const char *profile_or_null, char **out_json);

/* Optional JSON output is an array of formula errors in sheet and cell order. */
swiftoffice_status_t swiftoffice_xlsx_recalculate(swiftoffice_doc_t *doc, char **out_json_or_null);
/* The text that Excel shows. */
swiftoffice_status_t swiftoffice_xlsx_get_cell_text(const swiftoffice_doc_t *doc, int32_t sheet, const char *a1, char **out_text);
/* {"type": "blank", "text", "number", "boolean", "date" or "error", "value": ..., "text": as shown, "formula": text or null} */
swiftoffice_status_t swiftoffice_xlsx_read_cell_json(const swiftoffice_doc_t *doc, int32_t sheet, const char *a1, char **out_json);
swiftoffice_status_t swiftoffice_xlsx_set_cell_text(swiftoffice_doc_t *doc, int32_t sheet, const char *a1, const char *value);
swiftoffice_status_t swiftoffice_xlsx_set_cell_number(swiftoffice_doc_t *doc, int32_t sheet, const char *a1, double value);
swiftoffice_status_t swiftoffice_xlsx_set_cell_formula(swiftoffice_doc_t *doc, int32_t sheet, const char *a1, const char *formula);

#ifdef __cplusplus
}
#endif
#endif
