#define _POSIX_C_SOURCE 200809L
#include "swiftoffice.h"

#include <assert.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static uint32_t crc32_compute(const uint8_t *data, size_t len) {
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= (uint32_t)data[i];
        for (int b = 0; b < 8; ++b) {
            crc = (crc & 1u) ? (0xEDB88320u ^ (crc >> 1)) : (crc >> 1);
        }
    }
    return crc ^ 0xFFFFFFFFu;
}

static void put_u16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
}

static void put_u32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
    p[2] = (uint8_t)((v >> 16) & 0xFFu);
    p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

struct zip_entry {
    const char *name;
    const char *body;
};

static uint8_t *build_stored_xlsm(const char *label, int value, size_t *out_len) {
    char sheet_xml[512];
    snprintf(
        sheet_xml,
        sizeof(sheet_xml),
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        "<sheetData><row r=\"1\">"
        "<c r=\"A1\" t=\"inlineStr\"><is><t>%s</t></is></c>"
        "<c r=\"B1\"><v>%d</v></c>"
        "<c r=\"C1\"><v>8</v></c>"
        "<c r=\"D1\"><f>B1+C1</f><v>0</v></c>"
        "</row></sheetData></worksheet>",
        label,
        value
    );

    const struct zip_entry entries[6] = {
        {
            "[Content_Types].xml",
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
            "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.ms-excel.sheet.macroEnabled.main+xml\"/>"
            "<Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
            "</Types>"
        },
        {
            "_rels/.rels",
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/>"
            "</Relationships>"
        },
        {
            "xl/workbook.xml",
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
            "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">"
            "<sheets><sheet name=\"Sheet1\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"
        },
        {
            "xl/_rels/workbook.xml.rels",
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/>"
            "</Relationships>"
        },
        { "xl/worksheets/sheet1.xml", sheet_xml }, { "xl/vbaProject.bin", "mock" }
    };

    uint8_t *buf = (uint8_t *)calloc(1, 16384);
    assert(buf != NULL);
    uint32_t local_offsets[6];
    size_t pos = 0;

    for (int i = 0; i < 6; ++i) {
        size_t nlen = strlen(entries[i].name);
        size_t blen = strlen(entries[i].body);
        uint32_t crc = crc32_compute((const uint8_t *)entries[i].body, blen);
        local_offsets[i] = (uint32_t)pos;

        put_u32(buf + pos, 0x04034B50u);
        put_u16(buf + pos + 4, 20);
        put_u16(buf + pos + 6, 0);
        put_u16(buf + pos + 8, 0);
        put_u32(buf + pos + 14, crc);
        put_u32(buf + pos + 18, (uint32_t)blen);
        put_u32(buf + pos + 22, (uint32_t)blen);
        put_u16(buf + pos + 26, (uint16_t)nlen);
        pos += 30;
        memcpy(buf + pos, entries[i].name, nlen);
        pos += nlen;
        memcpy(buf + pos, entries[i].body, blen);
        pos += blen;
    }

    uint32_t cd_start = (uint32_t)pos;
    for (int i = 0; i < 6; ++i) {
        size_t nlen = strlen(entries[i].name);
        size_t blen = strlen(entries[i].body);
        uint32_t crc = crc32_compute((const uint8_t *)entries[i].body, blen);

        put_u32(buf + pos, 0x02014B50u);
        put_u16(buf + pos + 4, 20);
        put_u16(buf + pos + 6, 20);
        put_u16(buf + pos + 10, 0);
        put_u32(buf + pos + 16, crc);
        put_u32(buf + pos + 20, (uint32_t)blen);
        put_u32(buf + pos + 24, (uint32_t)blen);
        put_u16(buf + pos + 28, (uint16_t)nlen);
        put_u32(buf + pos + 42, local_offsets[i]);
        pos += 46;
        memcpy(buf + pos, entries[i].name, nlen);
        pos += nlen;
    }

    uint32_t cd_size = (uint32_t)pos - cd_start;
    put_u32(buf + pos, 0x06054B50u);
    put_u16(buf + pos + 8, 6);
    put_u16(buf + pos + 10, 6);
    put_u32(buf + pos + 12, cd_size);
    put_u32(buf + pos + 16, cd_start);
    pos += 22;

    *out_len = pos;
    return buf;
}

static const uint8_t csv[] = "{{item}},7,2\n";
#define OPEN(options, out) swiftoffice_doc_open_bytes(csv, sizeof(csv) - 1, "data.csv", options, out)

static void check_options(void) {
    swiftoffice_doc_t *doc = NULL;
    swiftoffice_open_options_t options = SWIFTOFFICE_OPEN_OPTIONS_INIT;
    options.max_archive_size = 3;
    assert(OPEN(&options, &doc) == SWIFTOFFICE_ERR_LIMIT && !doc);
    options.struct_size = offsetof(swiftoffice_open_options_t, max_archive_size);
    assert(OPEN(&options, &doc) == SWIFTOFFICE_OK);
    swiftoffice_doc_close(doc);
    size_t *old = malloc(sizeof(size_t));
    assert(old);
    *old = sizeof(size_t);
    assert(OPEN((const swiftoffice_open_options_t *)old, &doc) == SWIFTOFFICE_OK);
    swiftoffice_doc_close(doc);
    free(old);
    options.struct_size = sizeof(size_t) - 1;
    assert(OPEN(&options, &doc) == SWIFTOFFICE_ERR_INVALID_ARG && !doc);
    options.struct_size = SIZE_MAX;
    assert(OPEN(&options, &doc) == SWIFTOFFICE_ERR_INVALID_ARG);
    struct { swiftoffice_open_options_t base; int64_t extra; } future = {SWIFTOFFICE_OPEN_OPTIONS_INIT, 0};
    future.base.struct_size = sizeof(future);
    assert(OPEN(&future.base, &doc) == SWIFTOFFICE_OK);
    swiftoffice_doc_close(doc);
    future.extra = 1;
    assert(OPEN(&future.base, &doc) == SWIFTOFFICE_ERR_INVALID_ARG && !doc);
    future.extra = 0;
    future.base.max_elements_per_slide = -1;
    assert(OPEN(&future.base, &doc) == SWIFTOFFICE_ERR_INVALID_ARG && !doc);
}

static void check_failures(void) {
    swiftoffice_doc_t *doc = NULL;
    char *str = NULL;
    int32_t count = -1;
    size_t len = 99;
    uint8_t *ptr = (uint8_t *)&len;
    assert(swiftoffice_doc_open_bytes(NULL, 1, NULL, NULL, &doc) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(swiftoffice_doc_open_bytes(NULL, 0, NULL, NULL, &doc) == SWIFTOFFICE_ERR_FILE_TYPE);
    assert(swiftoffice_doc_open_bytes((const uint8_t *)"PK", 2, NULL, NULL, &doc) == SWIFTOFFICE_ERR_DAMAGED);
    assert(swiftoffice_doc_open_file("missing-swiftoffice-test-file.xlsx", NULL, &doc) == SWIFTOFFICE_ERR_FILE_ACCESS);
    assert(swiftoffice_doc_open_file(NULL, NULL, &doc) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(OPEN(NULL, NULL) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(!swiftoffice_doc_format(NULL));
    assert(swiftoffice_doc_page_count(NULL, &count) == SWIFTOFFICE_ERR_INVALID_ARG && count == 0);
    assert(swiftoffice_doc_save_bytes(NULL, NULL, NULL, &len) == SWIFTOFFICE_ERR_INVALID_ARG && !len);
    assert(swiftoffice_doc_save_bytes(NULL, NULL, &ptr, NULL) == SWIFTOFFICE_ERR_INVALID_ARG && !ptr);
    assert(swiftoffice_doc_validate_json(NULL, &str) == SWIFTOFFICE_ERR_INVALID_ARG && !str);
    char *saved = swiftoffice_copy_last_error();
    assert(saved && *saved && !strcmp(saved, swiftoffice_last_error()));
    assert(OPEN(NULL, &doc) == SWIFTOFFICE_OK);
    assert(swiftoffice_doc_search_json(doc, "\xff", 0, &str) == SWIFTOFFICE_ERR_INVALID_ARG && !str);
    assert(swiftoffice_doc_page_count(doc, NULL) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(swiftoffice_doc_replace_text_json(doc, "{}", NULL) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(swiftoffice_doc_sanitize(doc, NULL, NULL) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(swiftoffice_doc_diff_json(doc, NULL, &str) == SWIFTOFFICE_ERR_INVALID_ARG && !str);
    assert(swiftoffice_doc_replace_text_json(doc, "[]", &count) == SWIFTOFFICE_ERR_INVALID_ARG && !count);
    assert(swiftoffice_doc_export(doc, "jpeg", 0, 1, NAN, &ptr, &len) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(swiftoffice_doc_convert(doc, "docx", NULL, &ptr, &len) == SWIFTOFFICE_ERR_UNSUPPORTED);
    ptr = (uint8_t *)&len;
    len = 99;
    str = saved;
    assert(swiftoffice_document_convert_with_issues(doc, "docx", NULL, &ptr, &len, &str) == SWIFTOFFICE_ERR_UNSUPPORTED);
    assert(!ptr && !len && !str);
    assert(swiftoffice_document_convert_with_issues(doc, "csv", NULL, &ptr, &len, NULL) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(swiftoffice_xlsx_set_cell_number(doc, 0, "C2", NAN) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(swiftoffice_xlsx_set_cell_text(doc, 0, "C2", NULL) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(swiftoffice_xlsx_set_cell_formula(doc, 0, "C2", "=") == SWIFTOFFICE_OK);
    assert(swiftoffice_doc_save_bytes(doc, NULL, &ptr, &len) == SWIFTOFFICE_ERR_CONTENT && !ptr && !len);
    assert(strcmp(saved, swiftoffice_last_error()));
    swiftoffice_string_free(saved);
    swiftoffice_doc_close(doc);
    swiftoffice_doc_close(NULL);
    swiftoffice_buffer_free(NULL);
    swiftoffice_string_free(NULL);
}

static void check_formats(swiftoffice_doc_t *doc) {
    static const struct { const char *name; swiftoffice_status_t convert, export; } formats[] = {
        {"xlsx", SWIFTOFFICE_OK, SWIFTOFFICE_ERR_UNSUPPORTED},
        {".CSV", SWIFTOFFICE_OK, SWIFTOFFICE_ERR_UNSUPPORTED},
        {"Markdown", SWIFTOFFICE_OK, SWIFTOFFICE_ERR_UNSUPPORTED},
        {"text", SWIFTOFFICE_OK, SWIFTOFFICE_ERR_UNSUPPORTED},
        {"docx", SWIFTOFFICE_ERR_UNSUPPORTED, SWIFTOFFICE_ERR_UNSUPPORTED},
        {"jpg", SWIFTOFFICE_OK, SWIFTOFFICE_OK},
        {"JPEG", SWIFTOFFICE_OK, SWIFTOFFICE_OK},
        {"htm", SWIFTOFFICE_OK, SWIFTOFFICE_OK},
        {"nope", SWIFTOFFICE_ERR_INVALID_ARG, SWIFTOFFICE_ERR_INVALID_ARG},
        {"", SWIFTOFFICE_ERR_INVALID_ARG, SWIFTOFFICE_ERR_INVALID_ARG}
    };
    for (size_t i = 0; i < sizeof(formats) / sizeof(*formats); ++i) {
        uint8_t *raw = NULL;
        size_t len = 0;
        char *issues = NULL;
        assert(swiftoffice_doc_convert(doc, formats[i].name, NULL, &raw, &len) == formats[i].convert);
        swiftoffice_buffer_free(raw);
        assert(swiftoffice_doc_export(doc, formats[i].name, 0, 0.25, 0.9, &raw, &len) == formats[i].export);
        swiftoffice_buffer_free(raw);
        int unknown = formats[i].convert == SWIFTOFFICE_ERR_INVALID_ARG;
        assert(swiftoffice_doc_conversion_issues_json(doc, formats[i].name, &issues)
            == (unknown ? SWIFTOFFICE_ERR_INVALID_ARG : SWIFTOFFICE_OK));
        assert((issues == NULL) == unknown);
        /* For a format that does not suit the document, the reason is an issue. */
        if (issues) assert((strstr(issues, "CONVERSION_FAILED") == NULL) == (formats[i].convert == SWIFTOFFICE_OK));
        swiftoffice_string_free(issues);
    }
}

static int converts_to(const swiftoffice_doc_t *doc, const char *options, const char *expected) {
    uint8_t *raw = NULL;
    size_t len = 0;
    assert(swiftoffice_doc_convert_ex(doc, "csv", NULL, options, &raw, &len, NULL) == SWIFTOFFICE_OK);
    int same = len == strlen(expected) && !memcmp(raw, expected, len);
    swiftoffice_buffer_free(raw);
    return same;
}

/* The Swift, Python and Node.js tests use the same text and expect the same results. */
static void check_csv(void) {
    static const char text[] = "code;note;amount\n007;'=1+1;-5\n";
    swiftoffice_doc_t *doc = NULL;
    swiftoffice_open_options_t options = SWIFTOFFICE_OPEN_OPTIONS_INIT;
    options.csv_options_json = "{\"separator\":\";\",\"unescapesProtectedFormulas\":true}";
    assert(swiftoffice_doc_open_bytes((const uint8_t *)text, sizeof(text) - 1, "data.txt", &options, &doc) == SWIFTOFFICE_OK);
    assert(converts_to(doc, NULL, "code,note,amount\r\n007,'=1+1,-5"));
    assert(converts_to(doc, "{\"separator\":\"|\",\"formulaEscaping\":\"none\",\"sheetName\":\"DATA\"}",
        "code|note|amount\r\n007|=1+1|-5"));
    static const char *const wrong[] = {
        "{\"sheetIndex\":1}", "{\"sheetName\":\"x\"}", "{\"seperator\":\";\"}", "[]", "\xff",
        "{\"separator\":null}", "{\"sheetIndex\":null}"
    };
    uint8_t *raw = NULL;
    size_t len = 0;
    char *issues = NULL;
    for (size_t i = 0; i < sizeof(wrong) / sizeof(*wrong); ++i) {
        assert(swiftoffice_doc_convert_ex(doc, "csv", NULL, wrong[i], &raw, &len, &issues) == SWIFTOFFICE_ERR_INVALID_ARG);
        assert(!raw && !len && !issues);
    }
    assert(swiftoffice_doc_convert_ex(doc, "ods", NULL, "{\"sheetIndex\":0}", &raw, &len, NULL) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(swiftoffice_doc_convert_ex(doc, "csv", NULL, "{\"sheetIndex\":0}", &raw, &len, &issues) == SWIFTOFFICE_OK);
    assert(strstr(issues, "CSV_TEXT_ESCAPED"));
    swiftoffice_buffer_free(raw);
    swiftoffice_string_free(issues);
    assert(swiftoffice_doc_save_bytes(doc, NULL, &raw, &len) == SWIFTOFFICE_OK);
    swiftoffice_doc_close(doc);
    assert(swiftoffice_doc_open_bytes(raw, len, NULL, &options, &doc) == SWIFTOFFICE_ERR_FILE_TYPE && !doc);
    swiftoffice_buffer_free(raw);

    options.csv_options_json = "{\"separator\":\";\",\"infersTypes\":false}";
    assert(swiftoffice_doc_open_bytes((const uint8_t *)text, sizeof(text) - 1, NULL, &options, &doc) == SWIFTOFFICE_OK);
    assert(converts_to(doc, NULL, "code,note,amount\r\n007,''=1+1,'-5"));
    assert(converts_to(doc, "{\"formulaEscaping\":\"formulasOnly\"}", "code,note,amount\r\n007,''=1+1,-5"));
    swiftoffice_doc_close(doc);
    options.csv_options_json = "{\"readsSeparatorLine\":true}";
    assert(swiftoffice_doc_open_bytes((const uint8_t *)"sep=;\na;b", 9, NULL, &options, &doc) == SWIFTOFFICE_OK);
    assert(converts_to(doc, NULL, "a,b"));
    swiftoffice_doc_close(doc);
    options.csv_options_json = "{\"sheetIndex\":0}";
    assert(swiftoffice_doc_open_bytes((const uint8_t *)"a", 1, NULL, &options, &doc) == SWIFTOFFICE_ERR_INVALID_ARG);
}

static int cell_contains(const swiftoffice_doc_t *doc, const char *cell, const char *expected) {
    char *json = NULL;
    assert(swiftoffice_xlsx_read_cell_json(doc, 0, cell, &json) == SWIFTOFFICE_OK);
    int found = strstr(json, expected) != NULL;
    swiftoffice_string_free(json);
    return found;
}

static void check_typed_cells(void) {
    swiftoffice_doc_t *doc = NULL;
    assert(OPEN(NULL, &doc) == SWIFTOFFICE_OK);
    assert(swiftoffice_xlsx_set_cell_bool(doc, 0, "A2", 5) == SWIFTOFFICE_OK && cell_contains(doc, "A2", "\"value\":true"));
    assert(swiftoffice_xlsx_set_cell_bool(doc, 0, "A2", 0) == SWIFTOFFICE_OK && cell_contains(doc, "A2", "\"value\":false"));
    assert(swiftoffice_xlsx_set_cell_date(doc, 0, "B2", "2026-02-15") == SWIFTOFFICE_OK);
    assert(cell_contains(doc, "B2", "\"2026-02-15T00:00:00Z\"") && cell_contains(doc, "B2", "\"type\":\"date\""));
    assert(swiftoffice_xlsx_set_cell_date(doc, 0, "B2", "2026-02-15T13:14:15.5+09:00") == SWIFTOFFICE_OK);
    assert(cell_contains(doc, "B2", "\"2026-02-15T04:14:15.500Z\""));
    static const char *const times[] = {"2026-02-15T00:00:00.001Z", "2026-02-15T13:14:15.123Z", "1905-01-01T00:00:00.999Z"};
    for (size_t i = 0; i < sizeof(times) / sizeof(*times); ++i) {
        assert(swiftoffice_xlsx_set_cell_date(doc, 0, "B2", times[i]) == SWIFTOFFICE_OK && cell_contains(doc, "B2", times[i]));
    }
    static const char *const wrong[] = {
        "15.02.2026", "2026-02-30", "1771113600", "1899-12-29", "9999-12-31T23:30:00-01:00", "", NULL
    };
    for (size_t i = 0; i < sizeof(wrong) / sizeof(*wrong); ++i) {
        assert(swiftoffice_xlsx_set_cell_date(doc, 0, "B2", wrong[i]) == SWIFTOFFICE_ERR_INVALID_ARG);
    }
    assert(cell_contains(doc, "B2", times[2])); /* A refused date leaves the cell alone. */
    assert(swiftoffice_xlsx_set_cell_date(doc, 0, "B2", "9999-12-31T23:59:59Z") == SWIFTOFFICE_OK);
    uint8_t *saved = NULL;
    size_t size = 0;
    assert(swiftoffice_doc_save_bytes(doc, NULL, &saved, &size) == SWIFTOFFICE_OK);
    swiftoffice_buffer_free(saved);
    assert(swiftoffice_xlsx_set_cell_bool(doc, 1, "B2", 1) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(swiftoffice_xlsx_set_cell_blank(doc, 0, NULL) == SWIFTOFFICE_ERR_INVALID_ARG);
    /* Empty cells must not make the sheet larger. */
    static const char *const cells[] = {"A2", "ZZ9"};
    for (size_t i = 0; i < sizeof(cells) / sizeof(*cells); ++i) {
        assert(swiftoffice_xlsx_set_cell_blank(doc, 0, cells[i]) == SWIFTOFFICE_OK);
        assert(cell_contains(doc, cells[i], "\"type\":\"blank\""));
    }
    assert(swiftoffice_xlsx_set_cell_blank(doc, 0, "B2") == SWIFTOFFICE_OK && converts_to(doc, NULL, "{{item}},7,2"));
    char *report = NULL;
    assert(swiftoffice_xlsx_set_cell_formula(doc, 0, "C1", "1+") == SWIFTOFFICE_OK);
    assert(swiftoffice_doc_validate_json(doc, &report) == SWIFTOFFICE_OK);
    assert(strstr(report, "XLSX_INVALID_FORMULA") && strstr(report, "\"cell\":\"C1\""));
    swiftoffice_string_free(report);
    swiftoffice_doc_close(doc);
}

struct writer { swiftoffice_doc_t *doc; const char *cell; };
static void *write_cells(void *context) {
    const struct writer *w = context;
    for (int i = 0; i < 100; ++i) {
        char *text = NULL;
        assert(swiftoffice_xlsx_set_cell_number(w->doc, 0, w->cell, i) == SWIFTOFFICE_OK);
        assert(swiftoffice_xlsx_get_cell_text(w->doc, 0, w->cell, &text) == SWIFTOFFICE_OK);
        assert(atoi(text) == i);
        swiftoffice_string_free(text);
    }
    return NULL;
}

int main(void) {
    assert(SWIFTOFFICE_ABI_VERSION == 1 && swiftoffice_abi_version() == SWIFTOFFICE_ABI_VERSION);
    assert(*swiftoffice_version());
    assert(SWIFTOFFICE_ERR_UNSUPPORTED == 9 && SWIFTOFFICE_ERR_UNSUPPORTED_ENCRYPTION == 12);
    assert(SWIFTOFFICE_ERR_UNSUPPORTED_PICTURE == 13);
    check_options();
    check_failures();
    check_csv();
    check_typed_cells();
    swiftoffice_doc_t *doc = NULL, *other = NULL;
    swiftoffice_open_options_t opts = SWIFTOFFICE_OPEN_OPTIONS_INIT;
    size_t len = 0;
    uint8_t *raw = build_stored_xlsm("macro", 1, &len);
    assert(swiftoffice_doc_open_bytes(raw, len, NULL, NULL, &doc) == SWIFTOFFICE_ERR_MACROS);
    opts.allow_macros = 1;
    assert(swiftoffice_doc_open_bytes(raw, len, NULL, &opts, &doc) == SWIFTOFFICE_OK);
    free(raw);
    char *names = NULL;
    assert(swiftoffice_xlsx_sheet_names_json(doc, &names) == SWIFTOFFICE_OK && !strcmp(names, "[\"Sheet1\"]"));
    swiftoffice_string_free(names);
    swiftoffice_doc_close(doc);
    assert(OPEN(NULL, &doc) == SWIFTOFFICE_OK);
    assert(!strcmp(swiftoffice_doc_format(doc), "xlsx"));
    char *s = NULL;
    int32_t n;
    assert(swiftoffice_doc_page_count(doc, &n) == SWIFTOFFICE_OK && n == 1);
    assert(swiftoffice_doc_info_json(doc, &s) == SWIFTOFFICE_OK);
    assert(strstr(s, "\"pageCount\":1") && strstr(s, "\"summary\":") && strstr(s, "\"properties\":") && !strstr(s, "byteSize"));
    swiftoffice_string_free(s);
    assert(swiftoffice_doc_validate_json(doc, &s) == SWIFTOFFICE_OK && strstr(s, "\"valid\":true"));
    swiftoffice_string_free(s);
    assert(swiftoffice_doc_placeholders_json(doc, &s) == SWIFTOFFICE_OK && strstr(s, "{{item}}"));
    swiftoffice_string_free(s);
    assert(swiftoffice_doc_search_json(doc, "ITEM", 0, &s) == SWIFTOFFICE_OK && strstr(s, "\"cell\":\"A1\""));
    swiftoffice_string_free(s);
    assert(swiftoffice_doc_replace_text_json(doc, "{\"{{item}}\":\"apple\"}", &n) == SWIFTOFFICE_OK && n == 1);
    assert(swiftoffice_doc_extract_text(doc, 0, 0, &s) == SWIFTOFFICE_OK && strstr(s, "apple"));
    swiftoffice_string_free(s);
    assert(swiftoffice_xlsx_set_cell_text(doc, 0, "A2", "test") == SWIFTOFFICE_OK);
    assert(swiftoffice_xlsx_set_cell_formula(doc, 0, "D1", "=B1+C1") == SWIFTOFFICE_OK);
    assert(swiftoffice_xlsx_recalculate(doc, NULL) == SWIFTOFFICE_OK);
    assert(swiftoffice_xlsx_get_cell_text(doc, 0, "D1", &s) == SWIFTOFFICE_OK && !strcmp(s, "9"));
    swiftoffice_string_free(s);
    assert(swiftoffice_xlsx_read_cell_json(doc, 0, "D1", &s) == SWIFTOFFICE_OK && strstr(s, "\"value\":9") && strstr(s, "\"formula\":\"B1+C1\""));
    swiftoffice_string_free(s);
    assert(swiftoffice_xlsx_recalculate(doc, &s) == SWIFTOFFICE_OK && !strcmp(s, "[]"));
    swiftoffice_string_free(s);
    struct writer writers[] = {{doc, "E2"}, {doc, "F2"}};
    pthread_t threads[2];
    for (int i = 0; i < 2; ++i) assert(!pthread_create(&threads[i], NULL, write_cells, &writers[i]));
    for (int i = 0; i < 2; ++i) assert(!pthread_join(threads[i], NULL));
    assert(swiftoffice_doc_diff_json(doc, doc, &s) == SWIFTOFFICE_OK && strstr(s, "\"isIdentical\":true"));
    swiftoffice_string_free(s);
    assert(swiftoffice_doc_sanitize(doc, NULL, &s) == SWIFTOFFICE_OK && strstr(s, "\"rebuiltFile\":false"));
    swiftoffice_string_free(s);
    assert(swiftoffice_doc_export(doc, "pdf", -1, 2, 0.9, &raw, &len) == SWIFTOFFICE_OK && len > 4 && !memcmp(raw, "%PDF", 4));
    swiftoffice_buffer_free(raw);
    assert(swiftoffice_doc_conversion_issues_json(doc, "csv", &s) == SWIFTOFFICE_OK && strstr(s, "CSV_FORMULAS_AS_VALUES"));
    swiftoffice_string_free(s);
    assert(swiftoffice_doc_convert(doc, "csv", NULL, &raw, &len) == SWIFTOFFICE_OK && len > 5 && !memcmp(raw, "apple", 5));
    swiftoffice_buffer_free(raw);
    assert(swiftoffice_doc_convert_with_issues(doc, "csv", NULL, &raw, &len, &s) == SWIFTOFFICE_OK);
    assert(len > 5 && !memcmp(raw, "apple", 5) && strstr(s, "CSV_FORMULAS_AS_VALUES"));
    swiftoffice_buffer_free(raw);
    swiftoffice_string_free(s);
    assert(swiftoffice_document_convert_with_issues(doc, "csv", NULL, &raw, &len, &s) == SWIFTOFFICE_OK);
    assert(len > 5 && !memcmp(raw, "apple", 5) && strstr(s, "CSV_FORMULAS_AS_VALUES"));
    swiftoffice_buffer_free(raw);
    swiftoffice_string_free(s);
    check_formats(doc);
    assert(swiftoffice_doc_save_bytes(doc, "test-password", &raw, &len) == SWIFTOFFICE_OK);
    swiftoffice_doc_close(doc);
    assert(swiftoffice_doc_open_bytes(raw, len, NULL, NULL, &other) == SWIFTOFFICE_ERR_PASSWORD_REQUIRED);
    opts.password = "wrong";
    assert(swiftoffice_doc_open_bytes(raw, len, NULL, &opts, &other) == SWIFTOFFICE_ERR_WRONG_PASSWORD);
    uint8_t *plain = NULL;
    size_t size;
    assert(swiftoffice_decrypt(raw, len, "test-password", &plain, &size) == SWIFTOFFICE_OK);
    swiftoffice_buffer_free(raw);
    assert(swiftoffice_detect_format(plain, size, NULL, &s) == SWIFTOFFICE_OK && !strcmp(s, "xlsx"));
    swiftoffice_string_free(s);
    assert(swiftoffice_inspect_json(plain, size, NULL, &s) == SWIFTOFFICE_OK && strstr(s, "partCount"));
    swiftoffice_string_free(s);
    char file[] = "swiftoffice-test-XXXXXX";
    int fd = mkstemp(file);
    assert(fd >= 0);
    assert(write(fd, plain, size) == (ssize_t)size);
    assert(close(fd) == 0);
    swiftoffice_buffer_free(plain);
    assert(swiftoffice_doc_open_file(file, NULL, &other) == SWIFTOFFICE_OK);
    assert(unlink(file) == 0);
    assert(swiftoffice_xlsx_get_cell_text(other, 0, "A1", &s) == SWIFTOFFICE_OK && !strcmp(s, "apple"));
    swiftoffice_string_free(s);
    assert(OPEN(NULL, &doc) == SWIFTOFFICE_OK);
    assert(swiftoffice_doc_diff_json(doc, other, &s) == SWIFTOFFICE_OK && strstr(s, "\"isIdentical\":false"));
    swiftoffice_string_free(s);
    swiftoffice_doc_close(doc);
    swiftoffice_doc_close(other);
    puts("C API checks passed");
    return 0;
}
