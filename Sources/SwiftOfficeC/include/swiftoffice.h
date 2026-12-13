#ifndef SWIFTOFFICE_H
#define SWIFTOFFICE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct swiftoffice_doc swiftoffice_doc_t;

typedef enum {
    SWIFTOFFICE_OK = 0,
    SWIFTOFFICE_ERR_INVALID_ARG = 1,
    SWIFTOFFICE_ERR_IO = 2,
    SWIFTOFFICE_ERR_PARSE = 3,
    SWIFTOFFICE_ERR_ENCRYPTED = 4,
    SWIFTOFFICE_ERR_SECURITY = 5,
    SWIFTOFFICE_ERR_RENDER = 6
} swiftoffice_status_t;

const char *swiftoffice_version(void);
const char *swiftoffice_last_error(void);
char *swiftoffice_copy_last_error(void);

swiftoffice_status_t swiftoffice_doc_open_bytes(
    const uint8_t *bytes,
    size_t len,
    const char *password_or_null,
    swiftoffice_doc_t **out_doc
);
swiftoffice_status_t swiftoffice_doc_open_file(
    const char *path,
    const char *password_or_null,
    swiftoffice_doc_t **out_doc
);
void swiftoffice_doc_close(swiftoffice_doc_t *doc);

const char *swiftoffice_doc_format(const swiftoffice_doc_t *doc);
swiftoffice_status_t swiftoffice_doc_extract_text(const swiftoffice_doc_t *doc, char **out_utf8);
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
swiftoffice_status_t swiftoffice_doc_save_bytes(
    const swiftoffice_doc_t *doc,
    const char *password_or_null,
    uint8_t **out_bytes,
    size_t *out_len
);

swiftoffice_status_t swiftoffice_doc_sanitize(swiftoffice_doc_t *doc, char **out_report_json);
swiftoffice_status_t swiftoffice_doc_diff_json(
    const swiftoffice_doc_t *lhs,
    const swiftoffice_doc_t *rhs,
    char **out_diff_json
);
swiftoffice_status_t swiftoffice_inspect_bytes_json(
    const uint8_t *bytes,
    size_t len,
    char **out_report_json
);

swiftoffice_status_t swiftoffice_xlsx_recalculate(swiftoffice_doc_t *doc);
swiftoffice_status_t swiftoffice_xlsx_get_cell_text(
    const swiftoffice_doc_t *doc,
    int32_t sheet_index,
    const char *cell_a1,
    char **out_utf8
);
swiftoffice_status_t swiftoffice_xlsx_set_cell_text(
    const swiftoffice_doc_t *doc,
    int32_t sheet_index,
    const char *cell_a1,
    const char *utf8_value
);
swiftoffice_status_t swiftoffice_xlsx_set_cell_number(
    const swiftoffice_doc_t *doc,
    int32_t sheet_index,
    const char *cell_a1,
    double value
);
swiftoffice_status_t swiftoffice_xlsx_set_cell_formula(
    const swiftoffice_doc_t *doc,
    int32_t sheet_index,
    const char *cell_a1,
    const char *formula
);

void swiftoffice_buffer_free(uint8_t *ptr);
void swiftoffice_string_free(char *str);

#ifdef __cplusplus
}
#endif

#endif /* SWIFTOFFICE_H */
