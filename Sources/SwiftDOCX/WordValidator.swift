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

        let bookmarks = Self.collectAllBookmarks(
            sections: allSections,
            footnotes: footnotes,
            endnotes: endnotes,
            comments: comments,
            into: &issues
        )
        let context = ValidationContext(
            bookmarks: bookmarks,
            footnoteIDs: footnoteIDs,
            endnoteIDs: endnoteIDs,
            commentIDs: commentIDs,
            limits: limits
        )

        for (secIdx, section) in allSections.enumerated() {
            let loc = ValidationLocation.section(secIdx)
            let setup = section.pageSetup
            let m = setup.margins
            if !setup.width.isFinite || !setup.height.isFinite || setup.textWidth < 1
                || setup.height <= m.top + m.bottom {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_INVALID_PAGE_SETUP",
                    location: loc,
                    message: "Section \(secIdx + 1) has invalid page dimensions or margins leaving no printable body area."
                ))
            }
            Self.validateBlocks(section.blocks, location: loc, context: context, into: &issues)
            for hf in [section.header, section.footer, section.firstPageHeader,
                       section.firstPageFooter, section.evenPageHeader, section.evenPageFooter].compactMap({ $0 }) {
                Self.validateBlocks(hf, location: loc, context: context, into: &issues)
            }
        }

        for note in footnotes {
            Self.validateBlocks(
                note.blocks, location: .part("/word/footnotes.xml"), context: context, into: &issues
            )
        }
        for note in endnotes {
            Self.validateBlocks(
                note.blocks, location: .part("/word/endnotes.xml"), context: context, into: &issues
            )
        }
        for comment in comments {
            Self.validateBlocks(
                comment.blocks, location: .part("/word/comments.xml"), context: context, into: &issues
            )
        }

        return ValidationReport(issues: issues)
    }

    private struct ValidationContext {
        let bookmarks: Set<String>
        let footnoteIDs: Set<Int>
        let endnoteIDs: Set<Int>
        let commentIDs: Set<Int>
        let limits: SecurityLimits
    }

    private struct BookmarkCollector {
        var names: Set<String> = []
        var reportedDuplicateNames: Set<String> = []
        var preservedIDs: Set<String> = []
        var reportedDuplicateIDs: Set<String> = []
    }

    private static func collectAllBookmarks(
        sections: [WordSection],
        footnotes: [WordNote],
        endnotes: [WordNote],
        comments: [WordComment],
        into issues: inout [ValidationIssue]
    ) -> Set<String> {
        var collector = BookmarkCollector()
        var scannedPreservedHFPaths = Set<String>()
        for (secIdx, sec) in sections.enumerated() {
            let loc = ValidationLocation.section(secIdx)
            collectBookmarks(in: sec.blocks, location: loc, collector: &collector, into: &issues)
            let slots: [(String, [WordBlock]?)] = [
                ("header:default", sec.header), ("footer:default", sec.footer),
                ("header:first", sec.firstPageHeader), ("footer:first", sec.firstPageFooter),
                ("header:even", sec.evenPageHeader), ("footer:even", sec.evenPageFooter)
            ]
            for (slotKey, hfBlocks) in slots {
                guard let hfBlocks else { continue }
                if let snap = sec.preservedHeaderFooters[slotKey],
                   snap.blocks == hfBlocks,
                   !scannedPreservedHFPaths.insert(snap.partPath).inserted {
                    continue
                }
                collectBookmarks(in: hfBlocks, location: loc, collector: &collector, into: &issues)
            }
        }
        for note in footnotes {
            collectBookmarks(
                in: note.blocks, location: .part("/word/footnotes.xml"), collector: &collector, into: &issues
            )
        }
        for note in endnotes {
            collectBookmarks(
                in: note.blocks, location: .part("/word/endnotes.xml"), collector: &collector, into: &issues
            )
        }
        for comment in comments {
            collectBookmarks(
                in: comment.blocks, location: .part("/word/comments.xml"), collector: &collector, into: &issues
            )
        }
        return collector.names
    }

    private static func collectBookmarks(
        in blocks: [WordBlock],
        location: ValidationLocation,
        collector: inout BookmarkCollector,
        into issues: inout [ValidationIssue]
    ) {
        for block in blocks {
            switch block {
            case .pageBreak:
                break
            case .preserved(let node):
                collectPreservedBookmarks(in: node.xml, location: location, collector: &collector, into: &issues)
            case .paragraph(let p):
                for bm in p.bookmarks where !bm.isEmpty && bm != "_GoBack" {
                    if !collector.names.insert(bm).inserted
                        && collector.reportedDuplicateNames.insert(bm).inserted {
                        issues.append(ValidationIssue(
                            severity: .error,
                            code: "DOCX_DUPLICATE_BOOKMARK",
                            location: location,
                            message: "Duplicate bookmark anchor '\(bm)' found in document."
                        ))
                    }
                }
                for inline in p.content {
                    if case .shape(let shape) = inline {
                        collectBookmarks(in: shape.textBlocks, location: location, collector: &collector, into: &issues)
                    } else if case .preserved(let node) = inline {
                        collectPreservedBookmarks(in: node.xml, location: location, collector: &collector, into: &issues)
                    }
                }
            case .table(let t):
                for row in t.rows {
                    for cell in row.cells {
                        collectBookmarks(in: cell.blocks, location: location, collector: &collector, into: &issues)
                    }
                }
            }
        }
    }

    private static func collectPreservedBookmarks(
        in element: SwiftOfficeCore.XMLElement,
        location: ValidationLocation,
        collector: inout BookmarkCollector,
        into issues: inout [ValidationIssue]
    ) {
        if element.localName == "bookmarkStart" {
            if let name = element.attribute(localName: "name"), !name.isEmpty, name != "_GoBack" {
                if !collector.names.insert(name).inserted
                    && collector.reportedDuplicateNames.insert(name).inserted {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "DOCX_DUPLICATE_BOOKMARK",
                        location: location,
                        message: "Duplicate bookmark anchor '\(name)' found in document."
                    ))
                }
            }
            if let id = element.attribute(localName: "id"), !id.isEmpty {
                if !collector.preservedIDs.insert(id).inserted
                    && collector.reportedDuplicateIDs.insert(id).inserted {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "DOCX_DUPLICATE_BOOKMARK_ID",
                        location: location,
                        message: "Duplicate bookmark ID '\(id)' found in document."
                    ))
                }
            }
        }
        for child in element.elementChildren {
            collectPreservedBookmarks(in: child, location: location, collector: &collector, into: &issues)
        }
    }

    private static func validateBlocks(
        _ blocks: [WordBlock],
        location: ValidationLocation,
        context: ValidationContext,
        into issues: inout [ValidationIssue]
    ) {
        for block in blocks {
            switch block {
            case .pageBreak, .preserved:
                break
            case .paragraph(let para):
                validateInlines(para.content, location: location, context: context, into: &issues)
            case .table(let tbl):
                validateTable(tbl, location: location, context: context, into: &issues)
            }
        }
    }

    private static func validateInlines(
        _ inlines: [WordInline],
        location: ValidationLocation,
        context: ValidationContext,
        into issues: inout [ValidationIssue]
    ) {
        for inline in inlines {
            switch inline {
            case .text(let run):
                if run.text.unicodeScalars.contains(where: { !isValidXMLScalar($0) }) {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "DOCX_INVALID_XML_CHAR",
                        location: location,
                        message: "Run text contains control characters forbidden in XML 1.0."
                    ))
                }
                if let link = run.link {
                    validateLink(link, location: location, bookmarks: context.bookmarks, into: &issues)
                }
            case .field(let field):
                if case .custom(let instr) = field.kind,
                   let hlink = WordPartReader.parseHyperlinkFieldTarget(instr) {
                    validateLink(hlink, location: location, bookmarks: context.bookmarks, into: &issues)
                }
            case .footnoteReference, .endnoteReference, .commentReference:
                validateReferenceInline(inline, location: location, context: context, into: &issues)
            case .revision(let rev):
                validateInlines(rev.content, location: location, context: context, into: &issues)
            case .shape(let shape):
                validateBlocks(shape.textBlocks, location: location, context: context, into: &issues)
            case .image, .chart, .math, .ruby:
                validateMediaAndMathInline(inline, location: location, limits: context.limits, into: &issues)
            case .tab, .lineBreak, .pageBreak, .columnBreak, .preserved:
                break
            }
        }
    }

    private static func validateReferenceInline(
        _ inline: WordInline,
        location: ValidationLocation,
        context: ValidationContext,
        into issues: inout [ValidationIssue]
    ) {
        switch inline {
        case .footnoteReference(let id):
            if !context.footnoteIDs.contains(id) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_UNRESOLVED_FOOTNOTE",
                    location: location,
                    message: "Footnote reference \(id) has no matching entry in footnotes."
                ))
            }
        case .endnoteReference(let id):
            if !context.endnoteIDs.contains(id) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_UNRESOLVED_ENDNOTE",
                    location: location,
                    message: "Endnote reference \(id) has no matching entry in endnotes."
                ))
            }
        case .commentReference(let id):
            if !context.commentIDs.contains(id) {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_UNRESOLVED_COMMENT",
                    location: location,
                    message: "Comment reference \(id) has no matching entry in comments."
                ))
            }
        default:
            break
        }
    }

    private static func validateMediaAndMathInline(
        _ inline: WordInline,
        location: ValidationLocation,
        limits: SecurityLimits,
        into issues: inout [ValidationIssue]
    ) {
        switch inline {
        case .image(let img):
            if img.altText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_MISSING_ALT_TEXT",
                    location: location,
                    elementName: img.asset.suggestedFileName ?? "WordImage",
                    message: "Image has no alternative text description."
                ))
            }
            if !img.asset.data.isEmpty, (try? img.asset.inspectMetadata(limits: limits)) == nil {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_INVALID_IMAGE",
                    location: location,
                    elementName: img.asset.suggestedFileName ?? "WordImage",
                    message: "Image payload is malformed or exceeds configured security limits."
                ))
            }
        case .chart(let wordChart):
            if wordChart.chart.series.isEmpty {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_EMPTY_CHART",
                    location: location,
                    elementName: wordChart.chart.title ?? "Chart",
                    message: "Chart contains no data series."
                ))
            }
        case .math(let math):
            if math.text.unicodeScalars.contains(where: { !isValidXMLScalar($0) }) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_INVALID_XML_CHAR",
                    location: location,
                    message: "Math text contains control characters forbidden in XML 1.0."
                ))
            }
        case .ruby(let ruby):
            let combined = ruby.base + ruby.phonetic
            if combined.unicodeScalars.contains(where: { !isValidXMLScalar($0) }) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_INVALID_XML_CHAR",
                    location: location,
                    message: "Ruby annotation contains control characters forbidden in XML 1.0."
                ))
            }
        default:
            break
        }
    }

    private static func validateTable(
        _ table: WordTable,
        location: ValidationLocation,
        context: ValidationContext,
        into issues: inout [ValidationIssue]
    ) {
        let expectedCols = table.columnCount
        var activeMergeRanges = Set<Range<Int>>()

        for (rIdx, row) in table.rows.enumerated() {
            let rowCols = row.cells.reduce(0) { $0 + max(1, $1.columnSpan) }
            if expectedCols > 0 && rowCols != expectedCols {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_RAGGED_TABLE_ROW",
                    location: location,
                    message: "Table row \(rIdx + 1) spans \(rowCols) columns, expected \(expectedCols)."
                ))
            }
            var rowContinueCols = Set<Int>()
            var probeCursor = 0
            for cell in row.cells {
                let span = max(1, cell.columnSpan)
                if cell.verticalMerge == .continue {
                    for c in probeCursor..<(probeCursor + span) { rowContinueCols.insert(c) }
                }
                probeCursor += span
            }
            let continuedActiveRanges = activeMergeRanges.filter { range in
                range.allSatisfy { rowContinueCols.contains($0) }
            }

            var nextActiveRanges = continuedActiveRanges
            var colCursor = 0
            for cell in row.cells {
                let span = max(1, cell.columnSpan)
                let cellRange = colCursor..<(colCursor + span)
                if cell.verticalMerge == .continue {
                    let isCovered = continuedActiveRanges.contains { active in
                        cellRange.lowerBound >= active.lowerBound && cellRange.upperBound <= active.upperBound
                    }
                    if !isCovered {
                        let mergeMsg = "Table row \(rIdx + 1), column \(colCursor + 1) continues a vertical merge"
                            + " without a matching preceding restart cell."
                        issues.append(ValidationIssue(
                            severity: .error,
                            code: "DOCX_ORPHAN_VERTICAL_MERGE",
                            location: location,
                            message: mergeMsg
                        ))
                    }
                } else if cell.verticalMerge == .restart {
                    nextActiveRanges.insert(cellRange)
                }
                validateBlocks(cell.blocks, location: location, context: context, into: &issues)
                colCursor += span
            }
            activeMergeRanges = nextActiveRanges
        }
    }

    private static func validateLink(
        _ link: String,
        location: ValidationLocation,
        bookmarks: Set<String>,
        into issues: inout [ValidationIssue]
    ) {
        if link.hasPrefix("#") {
            let target = String(link.dropFirst())
            if !target.isEmpty && !bookmarks.contains(target) {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_UNRESOLVED_BOOKMARK",
                    location: location,
                    message: "Internal hyperlink '#\(target)' does not match any bookmark in the document."
                ))
            }
            return
        }
        if WordLinkSafety.isUnsafeForValidation(link) {
            issues.append(ValidationIssue(
                severity: .error,
                code: "DOCX_UNSAFE_HYPERLINK",
                location: location,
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
