import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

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
            case .tab, .lineBreak, .pageBreak, .columnBreak, .field, .preserved:
                break
            }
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
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "DOCX_ORPHAN_VERTICAL_MERGE",
                        location: .section(sectionIndex),
                        message: "Table row \(rIdx + 1), column \(colCursor + 1) continues a vertical merge without a preceding restart cell."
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
        let lower = link.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let unsafePrefixes = ["javascript:", "vbscript:", "data:", "file:"]
        if unsafePrefixes.contains(where: lower.hasPrefix) {
            issues.append(ValidationIssue(
                severity: .error,
                code: "DOCX_UNSAFE_HYPERLINK",
                location: .section(sectionIndex),
                message: "Hyperlink uses disallowed URI scheme: \(link)"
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
