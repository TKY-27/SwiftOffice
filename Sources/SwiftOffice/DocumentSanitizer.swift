import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

// MARK: - CDR Document Sanitizer

enum DocumentSanitizer {
    static func sanitizeWord(
        _ doc: inout WordDocument, options: SanitizeOptions, limits: SecurityLimits, depth: Int = 0
    ) throws -> SanitizeReport {
        var report = SanitizeReport()
        let shouldStripHidden = options.removesHiddenContent
        let shouldStripUnmodeled = options.removesUnsupportedObjects || options.rebuildsFile
        let shouldFlattenRevisions = options.removesComments || options.rebuildsFile || shouldStripHidden

        let savedProps = doc.properties
        let savedComments = doc.comments
        let savedVariant = doc.variant
        report.removedUnsupportedItems += try countUnmodeledPackageParts(
            data: doc.data(limits: limits),
            enabled: shouldStripUnmodeled,
            limits: limits
        )

        if shouldStripHidden || shouldFlattenRevisions || options.removesExternalLinks {
            let modified = try WordXMLVanishStripper.normalize(
                &doc,
                options: options,
                stripsHidden: shouldStripHidden,
                stripsRevisions: shouldFlattenRevisions,
                depth: depth,
                report: &report,
                limits: limits
            )
            if modified {
                doc.properties = savedProps
                doc.comments = savedComments
                doc.variant = savedVariant
            }
        }

        if options.removesMetadata {
            report.clearedMetadataFields = clearMetadata(&doc.properties)
        }
        if options.removesComments {
            report.removedComments = doc.comments.count
            doc.comments.removeAll()
        }

        let ctx = WordWalkContext(
            removesComments: options.removesComments,
            removesExternalLinks: options.removesExternalLinks,
            stripHidden: shouldStripHidden,
            stripUnmodeled: shouldStripUnmodeled,
            flattenRevisions: shouldFlattenRevisions,
            rebuildsFile: options.rebuildsFile
        )

        var sections = doc.sections
        for idx in sections.indices {
            sanitizeWordSection(&sections[idx], ctx: ctx, report: &report)
        }
        for idx in doc.footnotes.indices {
            sanitizeWordBlocks(&doc.footnotes[idx].blocks, ctx: ctx, report: &report)
        }
        for idx in doc.endnotes.indices {
            sanitizeWordBlocks(&doc.endnotes[idx].blocks, ctx: ctx, report: &report)
        }
        for idx in doc.comments.indices {
            sanitizeWordBlocks(&doc.comments[idx].blocks, ctx: ctx, report: &report)
        }

        if options.rebuildsFile {
            doc = rebuildCleanWordDocument(from: doc, sections: sections)
            report.rebuiltFile = true
        } else {
            doc.sections = sections
        }
        // What referred to a note may have been removed above. Nobody would see the note.
        if shouldFlattenRevisions, !doc.footnotes.isEmpty || !doc.endnotes.isEmpty,
           let rest = try WordDocument.withoutUnreferencedNotes(doc.data(limits: limits), limits: limits) {
            let variant = doc.variant
            doc = try WordDocument(data: rest.data, limits: limits, allowMacros: true)
            doc.variant = variant
            report.removedHiddenItems += rest.count
        }
        var scrubber = DocumentSanitizerPackageScrubber(options: options, limits: limits, depth: depth)
        if let clean = try scrubber.scrub(doc.data(limits: limits)) {
            let variant = doc.variant
            doc = try WordDocument(data: clean, limits: limits, allowMacros: true)
            doc.variant = variant
        }
        report.add(scrubber.report)
        return report
    }

    /// `data` is lazy so a disabled count never serializes the whole document.
    private static func countUnmodeledPackageParts(
        data: @autoclosure () throws -> Data,
        enabled: Bool,
        limits: SecurityLimits
    ) throws -> Int {
        guard enabled else { return 0 }
        let origPkg = try OPCPackage(data: data(), limits: limits)
        // A modeled chart gets another workbook on every rebuild. It is not a discarded OLE object.
        var chartBooks = Set<String>()
        for (source, links) in origPkg.relationshipsByPart where origPkg.contentType(forPart: source) == OPCContentTypes.chart {
            for link in links where link.type.hasSuffix("/package") {
                if let target = OPCPackage.resolveInternalTarget(of: link, relativeTo: source) { chartBooks.insert(target.lowercased()) }
            }
        }
        return origPkg.partPaths.filter { path in
            let lower = path.lowercased()
            return lower.hasPrefix("/customxml/") || lower.contains("/activex/")
                || lower.contains("vbaproject") || lower.contains("/embeddings/") && !chartBooks.contains(lower)
                || lower.contains("/oleobjects/")
        }.count
    }

    private static func rebuildCleanWordDocument(
        from doc: WordDocument,
        sections: [WordSection]
    ) -> WordDocument {
        let cleanSections = sections.map { sec in
            WordSection(
                blocks: sec.blocks,
                pageSetup: sec.pageSetup,
                header: sec.header,
                footer: sec.footer,
                firstPageHeader: sec.firstPageHeader,
                firstPageFooter: sec.firstPageFooter,
                evenPageHeader: sec.evenPageHeader,
                evenPageFooter: sec.evenPageFooter,
                breakType: sec.breakType,
                hasDifferentFirstPage: sec.hasDifferentFirstPage,
                columnCount: sec.columnCount,
                columnSpacing: sec.columnSpacing,
                pageNumberStart: sec.pageNumberStart,
                pageBorders: sec.pageBorders,
                textDirection: sec.textDirection,
                isRightToLeft: sec.isRightToLeft
            )
        }
        var clean = WordDocument(
            sections: cleanSections,
            hasDifferentEvenPages: doc.hasDifferentEvenPages,
            footnotes: doc.footnotes,
            endnotes: doc.endnotes,
            comments: doc.comments,
            properties: doc.properties,
            variant: .docx
        )
        // Other programs write text boxes where Word does not open them.
        _ = clean.unpackNestedTextBoxes()
        return clean
    }

    static func sanitizeWorkbook(
        _ book: inout Workbook, options: SanitizeOptions, limits: SecurityLimits, depth: Int, redactions: inout WorkbookRedactions
    ) throws -> SanitizeReport {
        var report = SanitizeReport()
        let shouldStripHidden = options.removesHiddenContent
        let shouldStripUnmodeled = options.removesUnsupportedObjects || options.rebuildsFile
        let needsPivotReconcile = shouldStripHidden || options.removesExternalLinks || shouldStripUnmodeled
        let prePivotState = needsPivotReconcile
            ? try PivotTableEngine.capturePreSanitizeState(in: book, limits: limits)
            : nil

        // Remove formulas with external targets before the first intermediate save.
        dropReferences(
            toWorkbooksAfter: book.externalLinkCount, in: &book, removeExternal: options.removesExternalLinks,
            report: &report
        )
        report.removedUnsupportedItems += try countUnmodeledPackageParts(
            data: book.data(isReproducible: true, limits: limits),
            enabled: shouldStripUnmodeled,
            limits: limits
        )

        if options.removesMetadata {
            report.clearedMetadataFields = clearMetadata(&book.properties)
        }

        if shouldStripHidden {
            var keptSheets: [Worksheet] = []
            for sheet in book.sheets {
                if sheet.isHidden || sheet.visibility != .visible {
                    report.removedHiddenItems += 1
                } else {
                    keptSheets.append(sheet)
                }
            }
            if keptSheets.isEmpty && !book.sheets.isEmpty {
                report.removedHiddenItems += book.pivotTables.count
                book.pivotTables.removeAll()
                keptSheets = [Worksheet(name: "Sheet1")]
            }
            book.sheets = keptSheets
        }

        for idx in book.sheets.indices {
            if options.removesComments {
                report.removedComments += book.sheets[idx].removeComments()
            }
            if options.removesExternalLinks {
                for (address, cell) in book.sheets[idx].cells {
                    if let link = cell.hyperlink, UnsafeLinkDetector.isUnsafeOrExternal(link) {
                        book.sheets[idx].cells[address]?.hyperlink = nil
                        report.removedExternalLinks += 1
                    }
                }
            }
            if let removed = redactions.sheets[book.sheets[idx].name.lowercased()] {
                let count = stripHiddenSheetRowsAndColumns(&book.sheets[idx], removed: removed, report: &report)
                stripMaskedCells(&book.sheets[idx], removed: removed, report: &report)
                report.removedHiddenItems += count
            }
            if shouldStripUnmodeled && !options.rebuildsFile {
                book.sheets[idx].drawings = book.sheets[idx].drawings.map(rebuildCleanDrawing)
            }
        }

        if let state = prePivotState {
            fillMissingPivotInputs(in: &book, redactions: redactions)
            let pivots = book.pivotTables
            repeat {
                // The captured fields and output rectangles are indexed by the original pivot list.
                book.pivotTables = pivots
                let before = book
                _ = try PivotTableEngine.reconcileAfterSanitize(
                    in: &book, preState: state, stripHidden: shouldStripHidden, limits: limits,
                    invalidSource: redactions.invalidPivotSource
                )
                guard shouldStripHidden else { break }
                redactions.trackPivotChanges(state.footprints, before: before, after: &book, report: &report)
                // Each additional pass permanently excludes at least one new downstream pivot.
            } while book.pivotTables.contains(where: redactions.invalidPivotSource)
            if shouldStripHidden { report.removedHiddenItems += pivots.count - book.pivotTables.count }
        }

        // Before the rebuild, because the rebuild copies cached chart text and table definitions into the model.
        try scrub(&book, options: options, limits: limits, depth: depth, redactions: redactions, report: &report)
        if options.rebuildsFile {
            // The rebuilt file has no links to other workbooks.
            dropReferences(
                toWorkbooksAfter: 0, in: &book, removeExternal: false, report: &report
            )
            let cleanSheets: [Worksheet] = book.sheets.map(rebuildCleanWorksheet)
            var clean = Workbook(
                sheets: cleanSheets.isEmpty ? [Worksheet(name: "Sheet1")] : cleanSheets,
                uses1904DateSystem: book.uses1904DateSystem,
                definedNames: book.definedNames,
                properties: book.properties,
                variant: .xlsx,
                pivotTables: book.pivotTables
            )
            report.removedUnsupportedItems += clean.dropUnsupportedRuleFormulas()
            clean.iteration = book.iteration
            clean.precisionAsShown = book.precisionAsShown
            book = clean
            report.rebuiltFile = true
            try scrub(&book, options: options, limits: limits, depth: depth, redactions: WorkbookRedactions(), report: &report)
        }
        return report
    }

    private static func scrub(
        _ book: inout Workbook, options: SanitizeOptions, limits: SecurityLimits, depth: Int,
        redactions: WorkbookRedactions, report: inout SanitizeReport
    ) throws {
        var scrubber = DocumentSanitizerPackageScrubber(options: options, limits: limits, depth: depth, redactions: redactions)
        if let clean = try scrubber.scrub(book.data(isReproducible: true, limits: limits)) {
            let variant = book.variant
            book = try Workbook(data: clean, limits: limits, allowMacros: true)
            book.variant = variant
        }
        report.add(scrubber.report)
    }

    private static func rebuildCleanDrawing(_ src: WorksheetDrawing) -> WorksheetDrawing {
        WorksheetDrawing(
            from: src.from,
            fromOffset: src.fromOffset,
            to: src.to,
            toOffset: src.toOffset,
            size: src.size,
            name: src.name,
            altText: src.altText,
            crop: src.crop,
            content: src.content,
            chartXML: nil,
            isAuthored: true
        )
    }

    private static func rebuildCleanWorksheet(_ src: Worksheet) -> Worksheet {
        var dst = Worksheet(
            name: src.name,
            definedNames: src.definedNames,
            tables: src.tables,
            comments: src.comments,
            autoFilterRange: src.autoFilterRange,
            freezePane: src.freezePane,
            tabColor: src.tabColor,
            drawings: src.drawings.map(rebuildCleanDrawing),
            pageSetup: src.pageSetup,
            dataValidations: src.dataValidations,
            conditionalFormats: src.conditionalFormats,
            sparklineGroups: src.sparklineGroups
        )
        dst.cells = src.cells
        dst.mergedRanges = src.mergedRanges
        // Files can hold slightly more than what Excel allows, and only unchanged values may stay so.
        dst.columnWidths = src.columnWidths.mapValues { min(255, $0) }
        dst.importedColumnStyles = src.importedColumnStyles
        dst.rowHeights = src.rowHeights.mapValues { min(409.5, $0) }
        dst.hiddenRows = src.hiddenRows
        dst.hiddenColumns = src.hiddenColumns
        dst.visibility = src.visibility
        dst.recordArrayResults()
        return dst
    }

    static func sanitizePresentation(
        _ pres: inout Presentation,
        options: SanitizeOptions,
        limits: SecurityLimits,
        depth: Int = 0
    ) throws -> SanitizeReport {
        var report = SanitizeReport()
        let shouldStripHidden = options.removesHiddenContent
        let shouldStripUnmodeled = options.removesUnsupportedObjects || options.rebuildsFile
        // Excel's reader compares whole attribute names, so only slides need this before they are read.
        let original = try pres.data(options: .init(limits: limits))
        var preparation = DocumentSanitizerPackageScrubber(options: options, limits: limits, depth: depth)
        if options.removesExternalLinks || shouldStripHidden, let clean = try preparation.prepareSlides(from: original) {
            report.removedHiddenShapes += preparation.report.removedHiddenShapes
            report.scrubbedDerivedCaches += preparation.report.scrubbedDerivedCaches
            report.removedHiddenItems += preparation.report.scrubbedDerivedCaches
            let variant = pres.variant
            pres = try Presentation(data: clean, limits: limits, allowMacros: true)
            pres.variant = variant
        }
        report.removedUnsupportedItems += try countUnmodeledPackageParts(
            data: pres.data(options: .init(limits: limits)),
            enabled: shouldStripUnmodeled,
            limits: limits
        )

        if options.removesMetadata {
            report.clearedMetadataFields = clearMetadata(&pres.properties)
            pres.forgetSourceProperties()
        }

        let removedSlideIDs = removeHiddenSlidesIfNeeded(&pres, shouldStripHidden: shouldStripHidden, report: &report)

        for idx in pres.slides.indices {
            if options.removesSpeakerNotes, pres.slides[idx].notes != nil {
                pres.slides[idx].notes = nil
                report.removedSpeakerNotes += 1
            } else if options.removesExternalLinks, var notes = pres.slides[idx].notes {
                report.removedExternalLinks += sanitizeSlideTextBody(&notes.body, removedSlides: removedSlideIDs)
                pres.slides[idx].notes = notes
            }

            // The scrubber takes out modern comments with their part.
            if options.removesComments {
                report.removedComments += pres.slides[idx].comments.count + pres.modernComments(on: pres.slides[idx]).count
                pres.slides[idx].comments.removeAll()
            }

            sanitizeSlideElements(
                &pres.slides[idx].elements,
                stripHidden: shouldStripHidden,
                removesExternalLinks: options.removesExternalLinks,
                stripUnmodeled: shouldStripUnmodeled,
                removedSlides: removedSlideIDs,
                report: &report
            )
        }

        if options.rebuildsFile {
            let cleanSlides = pres.slides.map { src in
                Slide(
                    id: src.id,
                    layout: src.layout,
                    title: src.title,
                    subtitle: src.subtitle,
                    elements: src.elements.map(withoutChartSource),
                    background: src.background,
                    transition: src.transition,
                    notes: src.notes,
                    comments: src.comments,
                    isHidden: src.isHidden,
                    showsMasterShapes: src.showsMasterShapes
                )
            }
            pres = Presentation(
                slideSize: pres.slideSize,
                theme: pres.theme,
                defaultLanguage: pres.defaultLanguage,
                properties: pres.properties,
                sections: pres.sections,
                slides: cleanSlides,
                variant: .pptx
            )
            report.rebuiltFile = true
        }
        var scrubber = DocumentSanitizerPackageScrubber(options: options, limits: limits, depth: depth)
        if let clean = try scrubber.scrub(pres.data(options: .init(limits: limits))) {
            let variant = pres.variant
            pres = try Presentation(data: clean, limits: limits, allowMacros: true)
            pres.variant = variant
            if options.removesMetadata {
                // The presentation writer supplies its own application name on save.
                pres.properties = DocumentProperties()
                pres.forgetSourceProperties()
            }
        }
        report.add(scrubber.report)
        return report
    }

    /// A chart brings the workbook that it was read with, which can have more in it than the chart shows.
    private static func withoutChartSource(_ element: PageElement) -> PageElement {
        switch element {
        case .chart(var chart):
            chart.source = nil
            return .chart(chart)
        case .group(var group):
            group.elements = group.elements.map(withoutChartSource)
            return .group(group)
        default:
            return element
        }
    }

    private static func removeHiddenSlidesIfNeeded(
        _ pres: inout Presentation,
        shouldStripHidden: Bool,
        report: inout SanitizeReport
    ) -> Set<SlideID> {
        guard shouldStripHidden else { return [] }
        var removedSlideIDs = Set<SlideID>()
        var visibleSlides: [Slide] = []
        for slide in pres.slides {
            if slide.isHidden {
                removedSlideIDs.insert(slide.id)
                report.removedHiddenItems += 1
            } else {
                visibleSlides.append(slide)
            }
        }
        if visibleSlides.isEmpty && !pres.slides.isEmpty {
            visibleSlides = [Slide(layout: .blank)]
        }
        pres.slides = visibleSlides
        if !removedSlideIDs.isEmpty {
            pres.sections = pres.sections.compactMap { sec in
                let remaining = sec.slideIDs.filter { !removedSlideIDs.contains($0) }
                return remaining.isEmpty ? nil : Presentation.Section(name: sec.name, slideIDs: remaining)
            }
        }
        return removedSlideIDs
    }

    private static func clearMetadata(_ properties: inout DocumentProperties) -> Int {
        let stringFields: [String?] = [
            properties.title, properties.subject, properties.author, properties.lastModifiedBy,
            properties.description, properties.category, properties.contentStatus, properties.company,
            properties.manager, properties.application, properties.appVersion
        ]
        var count = stringFields.reduce(0) { $0 + ($1?.isEmpty == false ? 1 : 0) }
        if !properties.keywords.isEmpty { count += 1 }
        if properties.revision != nil { count += 1 }
        if properties.totalEditingMinutes != nil { count += 1 }
        if properties.created != nil { count += 1 }
        if properties.modified != nil { count += 1 }
        if properties.lastPrinted != nil { count += 1 }
        count += properties.customProperties.count
        properties = DocumentProperties()
        return count
    }
}

// MARK: - Word Sanitization Walkers

extension DocumentSanitizer {
    private struct WordWalkContext {
        let removesComments: Bool
        let removesExternalLinks: Bool
        let stripHidden: Bool
        let stripUnmodeled: Bool
        let flattenRevisions: Bool
        let rebuildsFile: Bool
    }

    private static func sanitizeWordSection(
        _ section: inout WordSection,
        ctx: WordWalkContext,
        report: inout SanitizeReport
    ) {
        sanitizeWordBlocks(&section.blocks, ctx: ctx, report: &report)
        sanitizeOptionalWordBlocks(&section.header, ctx: ctx, report: &report)
        sanitizeOptionalWordBlocks(&section.footer, ctx: ctx, report: &report)
        sanitizeOptionalWordBlocks(&section.firstPageHeader, ctx: ctx, report: &report)
        sanitizeOptionalWordBlocks(&section.firstPageFooter, ctx: ctx, report: &report)
        sanitizeOptionalWordBlocks(&section.evenPageHeader, ctx: ctx, report: &report)
        sanitizeOptionalWordBlocks(&section.evenPageFooter, ctx: ctx, report: &report)
    }

    private static func sanitizeOptionalWordBlocks(
        _ blocks: inout [WordBlock]?,
        ctx: WordWalkContext,
        report: inout SanitizeReport
    ) {
        guard var unwrapped = blocks else { return }
        sanitizeWordBlocks(&unwrapped, ctx: ctx, report: &report)
        blocks = unwrapped
    }

    private static func sanitizeWordBlocks(
        _ blocks: inout [WordBlock],
        ctx: WordWalkContext,
        report: inout SanitizeReport
    ) {
        var output: [WordBlock] = []
        output.reserveCapacity(blocks.count)
        for block in blocks {
            switch block {
            case .pageBreak:
                output.append(.pageBreak)
            case .preserved(var pres):
                if ctx.stripUnmodeled {
                    report.removedUnsupportedItems += 1
                    continue
                }
                if ctx.removesExternalLinks && (pres.xml.localName == "altChunk" || pres.xml.localName == "subDoc") {
                    report.removedExternalLinks += max(1, pres.relationships.count)
                    continue
                }
                sanitizeWordPreserved(&pres, ctx: ctx, report: &report)
                output.append(.preserved(pres))
            case .paragraph(var para):
                sanitizeWordInlines(&para.content, ctx: ctx, report: &report)
                output.append(.paragraph(para))
            case .table(var table):
                for rIdx in table.rows.indices {
                    for cIdx in table.rows[rIdx].cells.indices {
                        sanitizeWordBlocks(&table.rows[rIdx].cells[cIdx].blocks, ctx: ctx, report: &report)
                    }
                }
                output.append(.table(table))
            }
        }
        blocks = output
    }

    private static func sanitizeWordInlines(
        _ inlines: inout [WordInline],
        ctx: WordWalkContext,
        report: inout SanitizeReport
    ) {
        var out: [WordInline] = []
        out.reserveCapacity(inlines.count)
        for inline in inlines {
            switch inline {
            case .commentReference:
                if !ctx.removesComments { out.append(inline) }
            case .preserved(var pres):
                if ctx.stripUnmodeled {
                    report.removedUnsupportedItems += 1
                } else if ctx.removesExternalLinks && (pres.xml.localName == "altChunk" || pres.xml.localName == "subDoc") {
                    report.removedExternalLinks += max(1, pres.relationships.count)
                } else {
                    sanitizeWordPreserved(&pres, ctx: ctx, report: &report)
                    out.append(.preserved(pres))
                }
            case .revision(var rev):
                sanitizeRevision(&rev, into: &out, ctx: ctx, report: &report)
            case .text(var run):
                if ctx.removesExternalLinks, let link = run.hyperlink, UnsafeLinkDetector.isUnsafeOrExternal(link) {
                    run.hyperlink = nil
                    report.removedExternalLinks += 1
                }
                out.append(.text(run))
            case .field(let field):
                sanitizeWordField(field, into: &out, ctx: ctx, report: &report)
            case .shape(var shape):
                sanitizeWordBlocks(&shape.textBlocks, ctx: ctx, report: &report)
                out.append(.shape(shape))
            case .image(let img):
                out.append(.image(ctx.rebuildsFile ? WordImage(
                    image: img.image,
                    width: img.width,
                    height: img.height,
                    altText: img.altText,
                    placement: img.placement,
                    horizontalAnchor: img.horizontalAnchor,
                    verticalAnchor: img.verticalAnchor
                ) : img))
            case .chart(let chart):
                out.append(.chart(ctx.rebuildsFile ? WordChart(
                    chart.chart,
                    width: chart.width,
                    height: chart.height,
                    altText: chart.altText
                ) : chart))
            case .math(let math):
                out.append(.math(ctx.rebuildsFile ? cleanRoomMath(math) : math))
            case .tab, .lineBreak, .pageBreak, .columnBreak, .ruby, .footnoteReference, .endnoteReference:
                out.append(inline)
            }
        }
        inlines = out
    }

    /// Rebuilds from the modeled OMML tree (fractions, radicals, matrices keep their structure) while
    /// dropping the raw preserved XML; plain text is only the fallback for an empty tree.
    private static func cleanRoomMath(_ math: WordMath) -> WordMath {
        math.nodes.isEmpty
            ? WordMath(math.text, isDisplay: math.isDisplay)
            : WordMath(nodes: math.nodes, isDisplay: math.isDisplay)
    }

    private static func sanitizeRevision(
        _ rev: inout WordInlineRevision,
        into out: inout [WordInline],
        ctx: WordWalkContext,
        report: inout SanitizeReport
    ) {
        if ctx.flattenRevisions {
            report.removedRevisions += 1
            if rev.type == .deletion {
                if ctx.stripHidden { report.removedHiddenItems += 1 }
                return
            }
            var inner = rev.content
            sanitizeWordInlines(&inner, ctx: ctx, report: &report)
            out.append(contentsOf: inner)
        } else {
            sanitizeWordInlines(&rev.content, ctx: ctx, report: &report)
            out.append(.revision(rev))
        }
    }

    private static func sanitizeWordField(
        _ field: WordField,
        into out: inout [WordInline],
        ctx: WordWalkContext,
        report: inout SanitizeReport
    ) {
        if ctx.removesExternalLinks,
           case .custom(let instr) = field.kind,
           UnsafeLinkDetector.wordFieldIsUnsafe(instr) {
            report.removedExternalLinks += 1
            if let cached = field.cachedResult, !cached.isEmpty {
                out.append(.text(WordRun(cached, format: field.format)))
            }
        } else {
            out.append(.field(field))
        }
    }

    private static func sanitizeWordPreserved(
        _ pres: inout WordPreservedElement,
        ctx: WordWalkContext,
        report: inout SanitizeReport
    ) {
        if ctx.stripHidden {
            let stripped = WordXMLVanishStripper.stripVanishedNodes(in: &pres.xml, styles: .init())
            if stripped > 0 {
                report.removedHiddenItems += stripped
            }
        }
        if ctx.removesExternalLinks {
            var keptRels: [PreservedRelationship] = []
            var removedRelIDs = Set<String>()
            for rel in pres.relationships {
                if isExternalRelationship(rel) {
                    removedRelIDs.insert(rel.oldId)
                    report.removedExternalLinks += 1
                } else {
                    keptRels.append(rel)
                }
            }
            pres.relationships = keptRels
            if !removedRelIDs.isEmpty {
                stripXMLRelationshipAttributes(in: &pres.xml, matching: removedRelIDs)
            }
        }
    }

    /// A preserved relationship leaves the package when its OPC `TargetMode` is `External`, or when an
    /// `Internal` target still names a URI scheme / UNC host and so cannot resolve to a package part.
    /// Internal media targets (`/word/media/image1.png`, `../media/image1.png`) always resolve and are kept.
    static func isExternalRelationship(_ rel: PreservedRelationship) -> Bool {
        rel.isExternal || isUnresolvableInternalTarget(rel.target)
    }

    static func isUnresolvableInternalTarget(_ rawTarget: String) -> Bool {
        let target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, !target.hasPrefix("#") else { return false }
        // Any deep source works: only a scheme/UNC target collapses to the "/" sentinel.
        return OPCPackage.resolveTarget(target, relativeTo: "/a/b/c/d/e/f/g/h/part.xml") == "/"
    }

    /// Removes only relationship-reference attributes (`r:id`, `r:embed`, `r:link`, `r:dm`, `o:relid`, …)
    /// whose value is a removed ID; shape names or labels that happen to equal `"rId1"` are untouched.
    /// Fragments usually inherit `xmlns:r` / `xmlns:o` from the original part root, so those
    /// conventional prefixes count as bound unless the fragment rebinds them.
    @discardableResult
    static func stripXMLRelationshipAttributes(in element: inout CoreXMLElement, matching ids: Set<String>) -> Int {
        guard !ids.isEmpty else { return 0 }
        let defaults = ["r": OPCNamespaces.relationships, "o": SanitizerNamespace.vmlOffice]
        return stripXMLRelationshipAttributes(in: &element, matching: ids, bindings: defaults)
    }

    private static func stripXMLRelationshipAttributes(
        in element: inout CoreXMLElement,
        matching ids: Set<String>,
        bindings inherited: [String: String]
    ) -> Int {
        var bindings = inherited
        for attr in element.attributes where attr.prefix == "xmlns" {
            bindings[attr.localName] = attr.value
        }
        let before = element.attributes.count
        element.attributes.removeAll { ids.contains($0.value) && SanitizerMarkup.isRelationshipReference($0, scope: bindings) }
        var removed = before - element.attributes.count
        for idx in element.children.indices {
            if case .element(var child) = element.children[idx] {
                removed += stripXMLRelationshipAttributes(in: &child, matching: ids, bindings: bindings)
                element.children[idx] = .element(child)
            }
        }
        return removed
    }
}

private extension Worksheet {
    /// Removes the notes and the conversations, and returns the number of cells that had any.
    mutating func removeComments() -> Int {
        let cells = Set(comments.keys).union(threadedComments.map(\.cellAddress))
        comments.removeAll()
        hasNoThreads = true
        return cells.count
    }
}
