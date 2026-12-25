import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension WordDocument {
    /// Validates ECMA-376 WordprocessingML structure, links, notes, tables, images, math, and accessibility.
    public func validate(limits: SecurityLimits = .standard) -> ValidationReport {
        // An unedited document is saved as it is, with all its errors.
        if isUnmodifiedSinceImport() { return ValidationReport(issues: issues(limits: limits)) }
        let (document, hasStray, hasUnreached) = resolvingReferences(keepsOrphans: true)
        var issues = document.issues(limits: limits)
        if hasUnreached {
            issues.append(ValidationIssue(
                severity: .warning,
                code: "DOCX_UNREFERENCED_NOTE",
                location: nil,
                message: "A new note or a copied comment has no reference in the text, so readers do not see it. "
                    + "Saving leaves out such notes."
            ))
        }
        if hasStray {
            issues.append(ValidationIssue(
                severity: .warning,
                code: "DOCX_FOREIGN_NOTE_REFERENCE",
                location: nil,
                message: "Text copied from another document refers to notes or comments that were not copied. "
                    + "Saving drops the references."
            ))
        }
        return ValidationReport(issues: issues)
    }

    private func issues(limits: SecurityLimits) -> [ValidationIssue] {
        var issues = importIssues + colorIssues() + nestedTextBoxIssues()
        if let sourcePackage, let package = try? OPCPackage(data: sourcePackage, limits: limits) {
            issues += package.missingRelationshipIssues(code: "DOCX_MISSING_RELATIONSHIP", limits: limits)
        }
        let allSections = sections
        let footnoteIDs = Set(footnotes.map(\.id))
        let endnoteIDs = Set(endnotes.map(\.id))
        let commentIDs = Set(comments.map(\.id))

        if variant.baseFormat != .word {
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
            limits: limits,
            styles: resolvedStyles.completed(home: importToken)
        )

        for (secIdx, section) in allSections.enumerated() {
            let loc = DocumentLocation.section(secIdx)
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

        return issues
    }

    private struct ValidationContext {
        let bookmarks: Set<String>
        let footnoteIDs: Set<Int>
        let endnoteIDs: Set<Int>
        let commentIDs: Set<Int>
        let limits: SecurityLimits
        let styles: WordResolvedStyleSheet
    }

    private struct BookmarkCollector {
        var names: Set<String> = []
        var reportedDuplicateNames: Set<String> = []
        var preservedIDs: Set<String> = []
        var reportedDuplicateIDs: Set<String> = []
    }

    static func collectAllBookmarks(
        sections: [WordSection],
        footnotes: [WordNote],
        endnotes: [WordNote],
        comments: [WordComment],
        into issues: inout [ValidationIssue]
    ) -> Set<String> {
        var collector = BookmarkCollector()
        var scannedPreservedHFPaths = Set<String>()
        for (secIdx, sec) in sections.enumerated() {
            let loc = DocumentLocation.section(secIdx)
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
        location: DocumentLocation,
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
                            severity: .warning,
                            code: "DOCX_DUPLICATE_BOOKMARK",
                            location: location,
                            message: "Duplicate bookmark anchor '\(bm)' found in document."
                        ))
                    }
                }
                p.content.forEachShape {
                    collectBookmarks(in: $0.textBlocks, location: location, collector: &collector, into: &issues)
                }
                for inline in p.content {
                    if case .preserved(let node) = inline {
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
        location: DocumentLocation,
        collector: inout BookmarkCollector,
        into issues: inout [ValidationIssue]
    ) {
        if element.localName == "bookmarkStart" {
            if let name = element.attribute(localName: "name"), !name.isEmpty, name != "_GoBack" {
                if !collector.names.insert(name).inserted
                    && collector.reportedDuplicateNames.insert(name).inserted {
                    issues.append(ValidationIssue(
                        severity: .warning,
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
        location: DocumentLocation,
        context: ValidationContext,
        into issues: inout [ValidationIssue]
    ) {
        for block in blocks {
            switch block {
            case .pageBreak, .preserved:
                break
            case .paragraph(let para):
                if case .custom(let id) = para.style, context.styles.paragraphChain(for: para).isEmpty {
                    issues.append(unknownStyle(id, location: location))
                }
                validateInlines(para.content, location: location, context: context, into: &issues)
            case .table(let tbl):
                validateTable(tbl, location: location, context: context, into: &issues)
            }
        }
    }

    private static func unknownStyle(_ id: String, location: DocumentLocation) -> ValidationIssue {
        ValidationIssue(
            severity: .warning,
            code: "DOCX_UNKNOWN_STYLE",
            location: location,
            message: "The document has no style with the ID '\(id)'. Saving drops the name, and the content looks plain."
        )
    }

    private static func validateInlines(
        _ inlines: [WordInline],
        location: DocumentLocation,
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
                if let link = run.hyperlink {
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
        location: DocumentLocation,
        context: ValidationContext,
        into issues: inout [ValidationIssue]
    ) {
        switch inline {
        case .footnoteReference(let reference):
            if !context.footnoteIDs.contains(reference.id) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_UNRESOLVED_FOOTNOTE",
                    location: location,
                    message: "Footnote reference \(reference.id) has no matching entry in footnotes."
                ))
            }
        case .endnoteReference(let reference):
            if !context.endnoteIDs.contains(reference.id) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_UNRESOLVED_ENDNOTE",
                    location: location,
                    message: "Endnote reference \(reference.id) has no matching entry in endnotes."
                ))
            }
        case .commentReference(let reference):
            if !context.commentIDs.contains(reference.id) {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_UNRESOLVED_COMMENT",
                    location: location,
                    message: "Comment reference \(reference.id) has no matching entry in comments."
                ))
            }
        default:
            break
        }
    }

    private static func validateMediaAndMathInline(
        _ inline: WordInline,
        location: DocumentLocation,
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
                    elementName: img.image.suggestedFileName ?? "WordImage",
                    message: "Image has no alternative text description."
                ))
            }
            if !img.image.data.isEmpty, (try? img.image.metadata(limits: limits)) == nil {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "DOCX_INVALID_IMAGE",
                    location: location,
                    elementName: img.image.suggestedFileName ?? "WordImage",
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
            if let reason = wordChart.chartSource?.workbookProblem(for: wordChart.chart, limits: limits) {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "DOCX_CHART_WORKBOOK_NOT_UPDATED",
                    location: location,
                    elementName: wordChart.chart.title ?? "Chart",
                    message: ChartSource.warning(reason, program: "Word")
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
        location: DocumentLocation,
        context: ValidationContext,
        into issues: inout [ValidationIssue]
    ) {
        // Files may name styles that they do not have; only a name set in code can be a mistake of the caller.
        if let id = table.styleID, !id.isEmpty, table.source.value?.original.styleID != id,
           context.styles.resolvedTableStyle(for: id, readBy: table.source.value?.token) == nil {
            issues.append(unknownStyle(id, location: location))
        }
        let expectedCols = table.columnCount
        var activeMergeRanges = Set<Range<Int>>()

        for (rIdx, row) in table.rows.enumerated() {
            let rowCols = row.cells.reduce(0) { $0 + $1.columnSpan }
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
                let span = cell.columnSpan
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
                let span = cell.columnSpan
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
        location: DocumentLocation,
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
        if LinkSafety.isUnsafe(link) {
            issues.append(ValidationIssue(
                severity: .warning,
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
