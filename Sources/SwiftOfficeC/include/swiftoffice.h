#ifndef SWIFTOFFICE_H
#define SWIFTOFFICE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct swiftoffice_doc swiftoffice_doc_t;

enum {
    SWIFTOFFICE_OK = 0,
    SWIFTOFFICE_ERR_INVALID_ARG = 1,
    SWIFTOFFICE_ERR_IO = 2,
    SWIFTOFFICE_ERR_PARSE = 3,
    SWIFTOFFICE_ERR_ENCRYPTED = 4,
    SWIFTOFFICE_ERR_SECURITY = 5,
    SWIFTOFFICE_ERR_RENDER = 6,
    SWIFTOFFICE_ERR_VALIDATION = 7
};

/* Fixed-width 32-bit status code matching Swift @_cdecl Int32 across all C99 compiler flags (including -fshort-enums). */
typedef int32_t swiftoffice_status_t;

const char *swiftoffice_version(void);
const char *swiftoffice_last_error(void);
char *swiftoffice_copy_last_error(void);

/* Document handle lifecycle */
swiftoffice_status_t swiftoffice_doc_open_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    swiftoffice_doc_t **out_doc
);
swiftoffice_status_t swiftoffice_doc_open_bytes_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    int32_t allow_macros,
    swiftoffice_doc_t **out_doc
);
swiftoffice_status_t swiftoffice_doc_open_file(
    const char *path,
    const char *password_or_null,
    swiftoffice_doc_t **out_doc
);
swiftoffice_status_t swiftoffice_doc_open_file_ex(
    const char *path,
    const char *password_or_null,
    int32_t allow_macros,
    swiftoffice_doc_t **out_doc
);
void swiftoffice_doc_close(swiftoffice_doc_t *doc);

/* Format detection, inspection, summary & validation */
const char *swiftoffice_doc_format(const swiftoffice_doc_t *doc);
swiftoffice_status_t swiftoffice_detect_format_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    char **out_format_utf8
);
swiftoffice_status_t swiftoffice_detect_format_bytes_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    int32_t allow_macros,
    char **out_format_utf8
);
swiftoffice_status_t swiftoffice_inspect_bytes_json(
    const uint8_t *bytes,
    size_t len,
    char **out_report_json
);
swiftoffice_status_t swiftoffice_inspect_bytes_json_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    int32_t allow_macros,
    char **out_report_json
);
swiftoffice_status_t swiftoffice_inspect_file_json(
    const char *path,
    char **out_report_json
);
swiftoffice_status_t swiftoffice_inspect_file_json_ex(
    const char *path,
    const char *password_or_null,
    int32_t allow_macros,
    char **out_report_json
);
swiftoffice_status_t swiftoffice_doc_summary_json(
    const swiftoffice_doc_t *doc,
    char **out_summary_json
);
swiftoffice_status_t swiftoffice_doc_validate_json(
    const swiftoffice_doc_t *doc,
    char **out_report_json
);
swiftoffice_status_t swiftoffice_validate_bytes_json(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    char **out_report_json
);
swiftoffice_status_t swiftoffice_validate_bytes_json_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    int32_t allow_macros,
    char **out_report_json
);

/* Text extraction & template replacement */
swiftoffice_status_t swiftoffice_doc_extract_text(
    const swiftoffice_doc_t *doc,
    char **out_utf8
);
swiftoffice_status_t swiftoffice_extract_text_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    int32_t markdown,
    int32_t include_notes,
    char **out_utf8
);
swiftoffice_status_t swiftoffice_extract_text_bytes_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    int32_t markdown,
    int32_t include_notes,
    int32_t allow_macros,
    char **out_utf8
);
swiftoffice_status_t swiftoffice_doc_replace_text_json(
    swiftoffice_doc_t *doc,
    const char *replacements_json_utf8,
    int32_t *out_count
);
swiftoffice_status_t swiftoffice_replace_text_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    const char *replacements_json_utf8,
    uint8_t **out_bytes,
    size_t *out_len,
    int32_t *out_count
);
swiftoffice_status_t swiftoffice_replace_text_bytes_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    const char *replacements_json_utf8,
    int32_t allow_macros,
    uint8_t **out_bytes,
    size_t *out_len,
    int32_t *out_count
);

/* Rendering, export & cross-format conversion */
int32_t swiftoffice_doc_page_count(const swiftoffice_doc_t *doc);
swiftoffice_status_t swiftoffice_doc_export_pdf(
    const swiftoffice_doc_t *doc,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_doc_export_svg(
    const swiftoffice_doc_t *doc,
    int32_t page_index,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_doc_export_png(
    const swiftoffice_doc_t *doc,
    int32_t page_index,
    double scale,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_doc_export(
    const swiftoffice_doc_t *doc,
    const char *format_utf8,
    int32_t page_index,
    double scale,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_export_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    const char *format_utf8,
    int32_t page_index,
    double scale,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_export_bytes_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    const char *format_utf8,
    int32_t page_index,
    double scale,
    int32_t allow_macros,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_doc_convert(
    const swiftoffice_doc_t *doc,
    const char *target_format_utf8,
    const char *output_password_or_null,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_convert_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *target_format_utf8,
    const char *password_or_null,
    const char *output_password_or_null,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_convert_bytes_ex(
    const uint8_t *bytes,
    size_t len,
    const char *target_format_utf8,
    const char *password_or_null,
    const char *output_password_or_null,
    int32_t allow_macros,
    uint8_t **out_bytes,
    size_t *out_len
);

/* Save, encryption & decryption */
swiftoffice_status_t swiftoffice_doc_save_bytes(
    const swiftoffice_doc_t *doc,
    const char *password_or_null,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_encrypt_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *password_utf8,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_encrypt_bytes_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_utf8,
    int32_t allow_macros,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_decrypt_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *password_utf8,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_decrypt_bytes_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_utf8,
    int32_t allow_macros,
    uint8_t **out_bytes,
    size_t *out_len
);

/* Sanitization (CDR) & structural diff */
swiftoffice_status_t swiftoffice_doc_sanitize(
    swiftoffice_doc_t *doc,
    char **out_report_json
);
swiftoffice_status_t swiftoffice_doc_sanitize_profile(
    swiftoffice_doc_t *doc,
    const char *profile_utf8,
    char **out_report_json
);
swiftoffice_status_t swiftoffice_sanitize_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    const char *profile_utf8,
    uint8_t **out_bytes,
    size_t *out_len,
    char **out_report_json
);
swiftoffice_status_t swiftoffice_sanitize_bytes_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    const char *profile_utf8,
    int32_t allow_macros,
    uint8_t **out_bytes,
    size_t *out_len,
    char **out_report_json
);
swiftoffice_status_t swiftoffice_doc_diff_json(
    const swiftoffice_doc_t *lhs,
    const swiftoffice_doc_t *rhs,
    char **out_diff_json
);
swiftoffice_status_t swiftoffice_diff_bytes_json(
    const uint8_t *lhs_bytes,
    size_t lhs_len,
    const uint8_t *rhs_bytes,
    size_t rhs_len,
    const char *password_or_null,
    char **out_diff_json
);
swiftoffice_status_t swiftoffice_diff_bytes_json_ex(
    const uint8_t *lhs_bytes,
    size_t lhs_len,
    const uint8_t *rhs_bytes,
    size_t rhs_len,
    const char *password_or_null,
    int32_t allow_macros,
    char **out_diff_json
);

/* Spreadsheet recalculation & cell access */
swiftoffice_status_t swiftoffice_xlsx_recalculate(swiftoffice_doc_t *doc);
swiftoffice_status_t swiftoffice_recalculate_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_recalculate_bytes_ex(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    int32_t allow_macros,
    uint8_t **out_bytes,
    size_t *out_len
);
swiftoffice_status_t swiftoffice_xlsx_get_cell_text(
    const swiftoffice_doc_t *doc,
    int32_t sheet_index,
    const char *cell_a1,
    char **out_utf8
);
swiftoffice_status_t swiftoffice_xlsx_set_cell_text(
    swiftoffice_doc_t *doc,
    int32_t sheet_index,
    const char *cell_a1,
    const char *utf8_value
);
swiftoffice_status_t swiftoffice_xlsx_set_cell_number(
    swiftoffice_doc_t *doc,
    int32_t sheet_index,
    const char *cell_a1,
    double value
);
swiftoffice_status_t swiftoffice_xlsx_set_cell_formula(
    swiftoffice_doc_t *doc,
    int32_t sheet_index,
    const char *cell_a1,
    const char *formula
);

/* Memory deallocation */
void swiftoffice_buffer_free(uint8_t *ptr);
void swiftoffice_string_free(char *str);

#ifdef __cplusplus
}
#endif

#endif /* SWIFTOFFICE_H */
