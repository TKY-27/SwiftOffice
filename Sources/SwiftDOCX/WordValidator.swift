import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Hardened Hyperlink & UNC Path Safety Policy

enum WordLinkSafety {
    private static let allowedExportSchemes: Set<String> = [
        "http", "https", "mailto", "tel"
    ]

    private static let unsafeValidationSchemes: Set<String> = [
        "file", "smb", "cifs", "javascript", "vbscript", "data",
        "ms-msdt", "ms-officecmd", "ms-word", "ms-excel", "ms-powerpoint",
        "search-ms", "mhtml", "jar", "mk", "its", "ms-its", "res", "hcp", "shell"
    ]

    private static func strippedControlAndWhitespace(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.filter { scalar in
            scalar.value > 0x20 && scalar.value != 0x7F && !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    static func isUNCOrLocalFilesystemPath(_ raw: String) -> Bool {
        let cleaned = strippedControlAndWhitespace(raw)
        guard !cleaned.isEmpty else { return false }
        if cleaned.hasPrefix("\\\\") || cleaned.hasPrefix("//")
            || cleaned.hasPrefix("\\/") || cleaned.hasPrefix("/\\") {
            return true
        }
        let bytes = Array(cleaned.utf8)
        if bytes.count >= 3,
           (bytes[0] >= 0x41 && bytes[0] <= 0x5A) || (bytes[0] >= 0x61 && bytes[0] <= 0x7A),
           bytes[1] == 0x3A,
           bytes[2] == 0x5C || bytes[2] == 0x2F {
            return true
        }
        return false
    }

    static func extractedScheme(_ raw: String) -> String? {
        let cleaned = strippedControlAndWhitespace(raw)
        guard let colon = cleaned.firstIndex(of: ":") else { return nil }
        let prefix = cleaned[..<colon].lowercased()
        guard !prefix.isEmpty,
              prefix.unicodeScalars.allSatisfy({
                  ($0.value >= 0x61 && $0.value <= 0x7A)
                      || ($0.value >= 0x30 && $0.value <= 0x39)
                      || $0 == "+" || $0 == "-" || $0 == "."
              }) else {
            return nil
        }
        return prefix
    }

    static func isUnsafeForValidation(_ rawLink: String) -> Bool {
        let trimmed = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { return false }
        if isUNCOrLocalFilesystemPath(trimmed) { return true }
        if let scheme = extractedScheme(trimmed) {
            if unsafeValidationSchemes.contains(scheme) || scheme.hasPrefix("ms-") {
                return true
            }
        }
        return false
    }

    static func isSafeForExport(_ rawLink: String) -> Bool {
        let trimmed = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isUnsafeForValidation(trimmed) else { return false }
        if trimmed.hasPrefix("#") { return true }
        guard let scheme = extractedScheme(trimmed),
              allowedExportSchemes.contains(scheme) else {
            return false
        }
        if scheme == "http" || scheme == "https" {
            let cleaned = strippedControlAndWhitespace(trimmed)
            guard let range = cleaned.range(of: "://") else { return false }
            let afterScheme = cleaned[range.upperBound...]
            return !afterScheme.isEmpty && !afterScheme.hasPrefix("/")
        }
        return true
    }
}

extension WordDocument {
    /// Validates ECMA-376 WordprocessingML structure, links, notes, tables, images, math, and accessibility.
    public func validate(limits: SecurityLimits = .standard) -> ValidationReport {
        var issues: [ValidationIssue] = []
        let allSections = sections
        let footnoteIDs = Set(footnotes.map(\.id))
        let endnoteIDs = Set(endnotes.map(\.id))
        let commentIDs = Set(comments.map(\.id))

        if variant.baseFormat != .docx {
            issues.append(ValidationIssue(
                severity: .error,
                code: "DOCX_INVALID_PACKAGE_VARIANT",
                location: nil,
                message: "WordDocument variant '\(variant.rawValue)' is not a WordprocessingML package variant."
            ))
        }

        if footnoteIDs.count != footnotes.count {
            issues.append(ValidationIssue(
                severity: .error,
                code: "DOCX_DUPLICATE_FOOTNOTE_ID",
                location: .part("/word/footnotes.xml"),
                message: "Duplicate footnote IDs exist in footnotes collection."
            ))
        }
        if endnoteIDs.count != endnotes.count {
            issues.append(ValidationIssue(
                severity: .error,
                code: "DOCX_DUPLICATE_ENDNOTE_ID",
                location: .part("/word/endnotes.xml"),
                message: "Duplicate endnote IDs exist in endnotes collection."
            ))
        }
        if commentIDs.count != comments.count {
            issues.append(ValidationIssue(
                severity: .error,
                code: "DOCX_DUPLICATE_COMMENT_ID",
                location: .part("/word/comments.xml"),
                message: "Duplicate comment IDs exist in comments collection."
            ))
        }

        var bookmarks = Set<String>()
        for sec in allSections {
            Self.collectBookmarks(in: sec.blocks, into: &bookmarks)
        }

        for (secIdx, section) in allSections.enumerated() {
            let setup = section.pageSetup
            let m = setup.margins
            if !setup.width.isFinite || !setup.height.isFinite || setup.textWidth < 1
                || setup.height <= m.top + m.bottom {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_INVALID_PAGE_SETUP",
                    location: .section(secIdx),
                    message: "Section \(secIdx + 1) has invalid page dimensions or margins leaving no printable body area."
                ))
            }
            Self.validateBlocks(
                section.blocks,
                sectionIndex: secIdx,
                bookmarks: bookmarks,
                footnoteIDs: footnoteIDs,
                endnoteIDs: endnoteIDs,
                commentIDs: commentIDs,
                limits: limits,
                into: &issues
            )
            for hf in [section.header, section.footer, section.firstPageHeader,
                       section.firstPageFooter, section.evenPageHeader, section.evenPageFooter].compactMap({ $0 }) {
                Self.validateBlocks(
                    hf,
                    sectionIndex: secIdx,
                    bookmarks: bookmarks,
                    footnoteIDs: footnoteIDs,
                    endnoteIDs: endnoteIDs,
                    commentIDs: commentIDs,
                    limits: limits,
                    into: &issues
                )
            }
        }

        return ValidationReport(issues: issues)
    }

    private static func collectBookmarks(in blocks: [WordBlock], into set: inout Set<String>) {
        for block in blocks {
            switch block {
            case .pageBreak, .preserved:
                break
            case .paragraph(let p):
                for bm in p.bookmarks where !bm.isEmpty {
                    set.insert(bm)
                }
                for inline in p.content {
                    if case .shape(let shape) = inline {
                        collectBookmarks(in: shape.textBlocks, into: &set)
                    }
                }
            case .table(let t):
                for row in t.rows {
                    for cell in row.cells { collectBookmarks(in: cell.blocks, into: &set) }
                }
            }
        }
    }

    private static func validateBlocks(
        _ blocks: [WordBlock],
        sectionIndex: Int,
        bookmarks: Set<String>,
        footnoteIDs: Set<Int>,
        endnoteIDs: Set<Int>,
        commentIDs: Set<Int>,
        limits: SecurityLimits,
        into issues: inout [ValidationIssue]
    ) {
        for block in blocks {
            switch block {
            case .pageBreak, .preserved:
                break
            case .paragraph(let para):
                validateInlines(
                    para.content,
                    sectionIndex: sectionIndex,
                    bookmarks: bookmarks,
                    footnoteIDs: footnoteIDs,
                    endnoteIDs: endnoteIDs,
                    commentIDs: commentIDs,
                    limits: limits,
                    into: &issues
                )
            case .table(let tbl):
                validateTable(
                    tbl,
                    sectionIndex: sectionIndex,
                    bookmarks: bookmarks,
                    footnoteIDs: footnoteIDs,
                    endnoteIDs: endnoteIDs,
                    commentIDs: commentIDs,
                    limits: limits,
                    into: &issues
                )
            }
        }
    }

    private static func validateInlines(
        _ inlines: [WordInline],
        sectionIndex: Int,
        bookmarks: Set<String>,
        footnoteIDs: Set<Int>,
        endnoteIDs: Set<Int>,
        commentIDs: Set<Int>,
        limits: SecurityLimits,
        into issues: inout [ValidationIssue]
    ) {
        for inline in inlines {
            switch inline {
            case .text(let run):
                if run.text.unicodeScalars.contains(where: { !isValidXMLScalar($0) }) {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "DOCX_INVALID_XML_CHAR",
                        location: .section(sectionIndex),
                        message: "Run text contains control characters forbidden in XML 1.0."
                    ))
                }
                if let link = run.link {
                    validateLink(link, sectionIndex: sectionIndex, bookmarks: bookmarks, into: &issues)
                }
            case .footnoteReference, .endnoteReference, .commentReference:
                validateReferenceInline(
                    inline,
                    sectionIndex: sectionIndex,
                    footnoteIDs: footnoteIDs,
                    endnoteIDs: endnoteIDs,
                    commentIDs: commentIDs,
                    into: &issues
                )
            case .revision(let rev):
                validateInlines(
                    rev.content,
                    sectionIndex: sectionIndex,
                    bookmarks: bookmarks,
                    footnoteIDs: footnoteIDs,
                    endnoteIDs: endnoteIDs,
                    commentIDs: commentIDs,
                    limits: limits,
                    into: &issues
                )
            case .shape(let shape):
                validateBlocks(
                    shape.textBlocks,
                    sectionIndex: sectionIndex,
                    bookmarks: bookmarks,
                    footnoteIDs: footnoteIDs,
                    endnoteIDs: endnoteIDs,
                    commentIDs: commentIDs,
                    limits: limits,
                    into: &issues
                )
            case .image, .chart, .math, .ruby:
                validateMediaAndMathInline(
                    inline,
                    sectionIndex: sectionIndex,
                    limits: limits,
                    into: &issues
                )
            case .tab, .lineBreak, .pageBreak, .columnBreak, .field, .preserved:
                break
            }
        }
    }

    private static func validateReferenceInline(
        _ inline: WordInline,
        sectionIndex: Int,
        footnoteIDs: Set<Int>,
        endnoteIDs: Set<Int>,
        commentIDs: Set<Int>,
        into issues: inout [ValidationIssue]
    ) {
        switch inline {
        case .footnoteReference(let id):
            if !footnoteIDs.contains(id) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_UNRESOLVED_FOOTNOTE",
                    location: .section(sectionIndex),
                    message: "Footnote reference \(id) has no matching entry in footnotes."
                ))
            }
        case .endnoteReference(let id):
            if !endnoteIDs.contains(id) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_UNRESOLVED_ENDNOTE",
                    location: .section(sectionIndex),
                    message: "Endnote reference \(id) has no matching entry in endnotes."
                ))
            }
        case .commentReference(let id):
            if !commentIDs.contains(id) {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_UNRESOLVED_COMMENT",
                    location: .section(sectionIndex),
                    message: "Comment reference \(id) has no matching entry in comments."
                ))
            }
        default:
            break
        }
    }

    private static func validateMediaAndMathInline(
        _ inline: WordInline,
        sectionIndex: Int,
        limits: SecurityLimits,
        into issues: inout [ValidationIssue]
    ) {
        switch inline {
        case .image(let img):
            if img.altText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_MISSING_ALT_TEXT",
                    location: .section(sectionIndex),
                    elementName: img.asset.suggestedFileName ?? "WordImage",
                    message: "Image has no alternative text description."
                ))
            }
            if !img.asset.data.isEmpty, (try? img.asset.inspectMetadata(limits: limits)) == nil {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_INVALID_IMAGE",
                    location: .section(sectionIndex),
                    elementName: img.asset.suggestedFileName ?? "WordImage",
                    message: "Image payload is malformed or exceeds configured security limits."
                ))
            }
        case .chart(let wordChart):
            if wordChart.chart.series.isEmpty {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_EMPTY_CHART",
                    location: .section(sectionIndex),
                    elementName: wordChart.chart.title ?? "Chart",
                    message: "Chart contains no data series."
                ))
            }
        case .math(let math):
            if math.text.unicodeScalars.contains(where: { !isValidXMLScalar($0) }) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_INVALID_XML_CHAR",
                    location: .section(sectionIndex),
                    message: "Math text contains control characters forbidden in XML 1.0."
                ))
            }
        case .ruby(let ruby):
            let combined = ruby.base + ruby.phonetic
            if combined.unicodeScalars.contains(where: { !isValidXMLScalar($0) }) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_INVALID_XML_CHAR",
                    location: .section(sectionIndex),
                    message: "Ruby annotation contains control characters forbidden in XML 1.0."
                ))
            }
        default:
            break
        }
    }

    private static func validateTable(
        _ table: WordTable,
        sectionIndex: Int,
        bookmarks: Set<String>,
        footnoteIDs: Set<Int>,
        endnoteIDs: Set<Int>,
        commentIDs: Set<Int>,
        limits: SecurityLimits,
        into issues: inout [ValidationIssue]
    ) {
        let expectedCols = table.columnCount
        var activeVerticalMerges = Set<Int>()

        for (rIdx, row) in table.rows.enumerated() {
            let rowCols = row.cells.reduce(0) { $0 + max(1, $1.columnSpan) }
            if expectedCols > 0 && rowCols != expectedCols {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_RAGGED_TABLE_ROW",
                    location: .section(sectionIndex),
                    message: "Table row \(rIdx + 1) spans \(rowCols) columns, expected \(expectedCols)."
                ))
            }
            var colCursor = 0
            for cell in row.cells {
                if cell.verticalMerge == .continue && !activeVerticalMerges.contains(colCursor) {
                    let mergeMsg = "Table row \(rIdx + 1), column \(colCursor + 1) continues a vertical merge"
                        + " without a preceding restart cell."
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "DOCX_ORPHAN_VERTICAL_MERGE",
                        location: .section(sectionIndex),
                        message: mergeMsg
                    ))
                }
                if cell.verticalMerge == .restart {
                    activeVerticalMerges.insert(colCursor)
                } else if cell.verticalMerge == nil {
                    activeVerticalMerges.remove(colCursor)
                }
                validateBlocks(
                    cell.blocks,
                    sectionIndex: sectionIndex,
                    bookmarks: bookmarks,
                    footnoteIDs: footnoteIDs,
                    endnoteIDs: endnoteIDs,
                    commentIDs: commentIDs,
                    limits: limits,
                    into: &issues
                )
                colCursor += max(1, cell.columnSpan)
            }
        }
    }

    private static func validateLink(
        _ link: String,
        sectionIndex: Int,
        bookmarks: Set<String>,
        into issues: inout [ValidationIssue]
    ) {
        if link.hasPrefix("#") {
            let target = String(link.dropFirst())
            if !target.isEmpty && !bookmarks.contains(target) {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_UNRESOLVED_BOOKMARK",
                    location: .section(sectionIndex),
                    message: "Internal hyperlink '#\(target)' does not match any bookmark in the document."
                ))
            }
            return
        }
        if WordLinkSafety.isUnsafeForValidation(link) {
            issues.append(ValidationIssue(
                severity: .error,
                code: "DOCX_UNSAFE_HYPERLINK",
                location: .section(sectionIndex),
                message: "Hyperlink uses disallowed URI scheme or UNC path: \(link)"
            ))
        }
    }

    private static func isValidXMLScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return v == 0x09 || v == 0x0A || v == 0x0D
            || (0x20...0xD7FF).contains(v)
            || (0xE000...0xFFFD).contains(v)
            || (0x10000...0x10FFFF).contains(v)
    }
}
