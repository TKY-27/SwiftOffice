#include "swiftoffice.h"

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

static uint8_t *build_stored_xlsx(const char *label, int value, size_t *out_len) {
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

    const struct zip_entry entries[5] = {
        {
            "[Content_Types].xml",
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
            "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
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
        { "xl/worksheets/sheet1.xml", sheet_xml }
    };

    uint8_t *buf = (uint8_t *)calloc(1, 16384);
    assert(buf != NULL);
    uint32_t local_offsets[5];
    size_t pos = 0;

    for (int i = 0; i < 5; ++i) {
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
    for (int i = 0; i < 5; ++i) {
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
    put_u16(buf + pos + 8, 5);
    put_u16(buf + pos + 10, 5);
    put_u32(buf + pos + 12, cd_size);
    put_u32(buf + pos + 16, cd_start);
    pos += 22;

    *out_len = pos;
    return buf;
}

int main(void) {
    const char *ver = swiftoffice_version();
    assert(ver != NULL && strlen(ver) > 0);

    /* 1. (NULL, 0) empty buffer yields typed PARSE error; (NULL, >0) yields INVALID_ARG */
    swiftoffice_doc_t *doc = NULL;
    assert(swiftoffice_doc_open_bytes(NULL, 0, NULL, &doc) == SWIFTOFFICE_ERR_PARSE);
    assert(doc == NULL);
    assert(swiftoffice_doc_open_bytes(NULL, 16, NULL, &doc) == SWIFTOFFICE_ERR_INVALID_ARG);

    size_t len_a = 0;
    size_t len_b = 0;
    uint8_t *xlsx_a = build_stored_xlsx("Budget {{TEAM}}", 42, &len_a);
    uint8_t *xlsx_b = build_stored_xlsx("Budget {{TEAM}}", 92, &len_b);

    /* 2. Format detection, inspection & validation */
    char *fmt = NULL;
    assert(swiftoffice_detect_format_bytes(xlsx_a, len_a, NULL, &fmt) == SWIFTOFFICE_OK);
    assert(fmt != NULL && strcmp(fmt, "xlsx") == 0);
    swiftoffice_string_free(fmt);

    char *inspect_json = NULL;
    assert(swiftoffice_inspect_bytes_json(xlsx_a, len_a, &inspect_json) == SWIFTOFFICE_OK);
    assert(inspect_json != NULL && strstr(inspect_json, "\"isCFBContainer\":false") != NULL);
    swiftoffice_string_free(inspect_json);

    char *val_json = NULL;
    assert(swiftoffice_validate_bytes_json(xlsx_a, len_a, NULL, &val_json) == SWIFTOFFICE_OK);
    assert(val_json != NULL && strstr(val_json, "\"valid\":") != NULL);
    swiftoffice_string_free(val_json);

    /* 3. Stateless recalculate, replace, extract text, export */
    uint8_t *recalc_buf = NULL;
    size_t recalc_len = 0;
    assert(swiftoffice_recalculate_bytes(xlsx_a, len_a, NULL, &recalc_buf, &recalc_len) == SWIFTOFFICE_OK);

    uint8_t *rep_buf = NULL;
    size_t rep_len = 0;
    int32_t rep_count = 0;
    assert(swiftoffice_replace_text_bytes(
        recalc_buf, recalc_len, NULL, "{\"{{TEAM}}\":\"Platform\"}", &rep_buf, &rep_len, &rep_count
    ) == SWIFTOFFICE_OK);
    assert(rep_count == 1);

    char *txt = NULL;
    assert(swiftoffice_extract_text_bytes(rep_buf, rep_len, NULL, 0, 1, &txt) == SWIFTOFFICE_OK);
    assert(txt != NULL && strstr(txt, "Budget Platform") != NULL && strstr(txt, "50") != NULL);
    swiftoffice_string_free(txt);

    uint8_t *pdf_buf = NULL;
    size_t pdf_len = 0;
    assert(swiftoffice_export_bytes(rep_buf, rep_len, NULL, "pdf", -1, 2.0, &pdf_buf, &pdf_len) == SWIFTOFFICE_OK);
    assert(pdf_len > 5 && memcmp(pdf_buf, "%PDF-", 5) == 0);
    swiftoffice_buffer_free(pdf_buf);

    /* 4. Convert to ODS and back to encrypted XLSX */
    uint8_t *ods_buf = NULL;
    size_t ods_len = 0;
    assert(swiftoffice_convert_bytes(rep_buf, rep_len, "ods", NULL, NULL, &ods_buf, &ods_len) == SWIFTOFFICE_OK);

    uint8_t *enc_xlsx = NULL;
    size_t enc_len = 0;
    assert(swiftoffice_convert_bytes(ods_buf, ods_len, "xlsx", NULL, "c99-secret!", &enc_xlsx, &enc_len) == SWIFTOFFICE_OK);

    uint8_t *dec_xlsx = NULL;
    size_t dec_len = 0;
    assert(swiftoffice_decrypt_bytes(enc_xlsx, enc_len, "wrong", &dec_xlsx, &dec_len) == SWIFTOFFICE_ERR_ENCRYPTED);
    assert(swiftoffice_decrypt_bytes(enc_xlsx, enc_len, "c99-secret!", &dec_xlsx, &dec_len) == SWIFTOFFICE_OK);

    /* 5. Government CDR sanitize & Myers LCS diff */
    uint8_t *clean_buf = NULL;
    size_t clean_len = 0;
    char *san_json = NULL;
    assert(swiftoffice_sanitize_bytes(
        dec_xlsx, dec_len, NULL, "government", &clean_buf, &clean_len, &san_json
    ) == SWIFTOFFICE_OK);
    assert(clean_len > 0 && san_json != NULL && strstr(san_json, "\"performedCleanRoomRebuild\":true") != NULL);
    swiftoffice_string_free(san_json);
    swiftoffice_buffer_free(clean_buf);

    char *diff_json = NULL;
    assert(swiftoffice_diff_bytes_json(xlsx_a, len_a, xlsx_b, len_b, NULL, &diff_json) == SWIFTOFFICE_OK);
    assert(diff_json != NULL && strstr(diff_json, "\"isIdentical\":false") != NULL);
    swiftoffice_string_free(diff_json);

    /* 6. Handle-based Document API & Wave 6A guarantees */
    uint8_t dummy_byte = 0;
    assert(swiftoffice_doc_open_bytes(&dummy_byte, (size_t)-1, NULL, &doc) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(doc == NULL);
    assert(swiftoffice_doc_open_bytes(&dummy_byte, ((size_t)2048 * (size_t)1024 * (size_t)1024), NULL, &doc) == SWIFTOFFICE_ERR_SECURITY);
    assert(doc == NULL);

    assert(swiftoffice_doc_open_bytes(dec_xlsx, dec_len, NULL, &doc) == SWIFTOFFICE_OK);
    assert(strcmp(swiftoffice_doc_format(doc), "xlsx") == 0);

    char *sum_json = NULL;
    assert(swiftoffice_doc_summary_json(doc, &sum_json) == SWIFTOFFICE_OK);
    assert(sum_json != NULL && strstr(sum_json, "\"byteSize\":0") == NULL);
    char expected_size[64];
    snprintf(expected_size, sizeof(expected_size), "\"byteSize\":%lu", (unsigned long)dec_len);
    assert(strstr(sum_json, expected_size) != NULL);
    swiftoffice_string_free(sum_json);

    /* Invalid UTF-8 password in save_bytes must update swiftoffice_last_error() */
    assert(swiftoffice_doc_open_bytes(NULL, 0, NULL, NULL) == SWIFTOFFICE_ERR_INVALID_ARG);
    assert(strstr(swiftoffice_last_error(), "out_doc") != NULL);
    {
        const char bad_utf8[3] = { (char)0xFF, (char)0xFE, '\0' };
        uint8_t *bad_out = NULL;
        size_t bad_len = 0;
        assert(swiftoffice_doc_save_bytes(doc, bad_utf8, &bad_out, &bad_len) == SWIFTOFFICE_ERR_INVALID_ARG);
        assert(strstr(swiftoffice_last_error(), "UTF-8") != NULL);
    }

    /* Negative page_index rejected in single-page/sheet exports */
    {
        uint8_t *neg_out = NULL;
        size_t neg_len = 0;
        assert(swiftoffice_doc_export(doc, "svg", -99, 1.0, &neg_out, &neg_len) == SWIFTOFFICE_ERR_INVALID_ARG);
        assert(swiftoffice_doc_export(doc, "png", -1, 1.0, &neg_out, &neg_len) == SWIFTOFFICE_ERR_INVALID_ARG);
        assert(swiftoffice_doc_export(doc, "csv", -1, 1.0, &neg_out, &neg_len) == SWIFTOFFICE_ERR_INVALID_ARG);
        assert(swiftoffice_export_bytes_ex(dec_xlsx, dec_len, NULL, "svg", -1, 1.0, 0, &neg_out, &neg_len) == SWIFTOFFICE_ERR_INVALID_ARG);
    }

    /* Exercise _ex stateless entry points */
    {
        char *ex_json = NULL;
        uint8_t *ex_buf = NULL;
        size_t ex_len = 0;
        uint8_t *ex_enc = NULL;
        size_t ex_enc_len = 0;
        assert(swiftoffice_validate_bytes_json_ex(dec_xlsx, dec_len, NULL, 1, &ex_json) == SWIFTOFFICE_OK);
        swiftoffice_string_free(ex_json);
        assert(swiftoffice_extract_text_bytes_ex(dec_xlsx, dec_len, NULL, 1, 1, 1, &ex_json) == SWIFTOFFICE_OK);
        swiftoffice_string_free(ex_json);
        assert(swiftoffice_recalculate_bytes_ex(dec_xlsx, dec_len, NULL, 1, &ex_buf, &ex_len) == SWIFTOFFICE_OK);
        swiftoffice_buffer_free(ex_buf);
        assert(swiftoffice_encrypt_bytes_ex(dec_xlsx, dec_len, "ex-pw!", 1, &ex_enc, &ex_enc_len) == SWIFTOFFICE_OK);
        assert(swiftoffice_inspect_bytes_json_ex(ex_enc, ex_enc_len, "ex-pw!", 1, &ex_json) == SWIFTOFFICE_OK);
        assert(ex_json != NULL && strstr(ex_json, "\"isEncryptedOOXML\":false") != NULL);
        swiftoffice_string_free(ex_json);
        assert(swiftoffice_decrypt_bytes_ex(ex_enc, ex_enc_len, "ex-pw!", 1, &ex_buf, &ex_len) == SWIFTOFFICE_OK);
        swiftoffice_buffer_free(ex_enc);
        swiftoffice_buffer_free(ex_buf);
        assert(swiftoffice_diff_bytes_json_ex(xlsx_a, len_a, xlsx_b, len_b, NULL, 1, &ex_json) == SWIFTOFFICE_OK);
        swiftoffice_string_free(ex_json);
    }

    assert(swiftoffice_xlsx_set_cell_formula(doc, 0, "E1", "=B1*2") == SWIFTOFFICE_OK);
    assert(swiftoffice_xlsx_recalculate(doc) == SWIFTOFFICE_OK);
    char *cell_val = NULL;
    assert(swiftoffice_xlsx_get_cell_text(doc, 0, "E1", &cell_val) == SWIFTOFFICE_OK);
    assert(cell_val != NULL && strcmp(cell_val, "84") == 0);
    swiftoffice_string_free(cell_val);
    swiftoffice_doc_close(doc);

    swiftoffice_buffer_free(recalc_buf);
    swiftoffice_buffer_free(rep_buf);
    swiftoffice_buffer_free(ods_buf);
    swiftoffice_buffer_free(enc_xlsx);
    swiftoffice_buffer_free(dec_xlsx);
    free(xlsx_a);
    free(xlsx_b);

    printf("C99 ABI test suite passed.\n");
    return 0;
}
