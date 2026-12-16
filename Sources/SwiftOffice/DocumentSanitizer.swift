import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

// MARK: - CDR Document Sanitizer

enum DocumentSanitizer {
    static func sanitizeWord(_ doc: inout WordDocument, options: SanitizeOptions) -> SanitizeReport {
        var report = SanitizeReport()
        let shouldStripHidden = options.stripHiddenContent || options.removeHiddenContent
        let shouldStripUnmodeled = options.stripUnmodeledParts || options.cleanRoomRebuild
        let shouldFlattenRevisions = options.stripComments || options.cleanRoomRebuild || shouldStripHidden

        let savedProps = doc.properties
        let savedComments = doc.comments
        let savedVariant = doc.variant
        report.removedUnmodeledItems += countUnmodeledPackageParts(data: try? doc.data(), enabled: shouldStripUnmodeled)

        if shouldStripHidden {
            let removedVanish = WordXMLVanishStripper.stripVanishedRunsIfPresent(&doc)
            if removedVanish > 0 {
                doc.properties = savedProps
                doc.comments = savedComments
                doc.variant = savedVariant
                report.removedHiddenItems += removedVanish
            }
        }

        if options.stripMetadata {
            report.clearedMetadataFields = clearMetadata(&doc.properties)
        }
        if options.stripComments {
            report.removedComments = doc.comments.count
            doc.comments.removeAll()
        }

        let ctx = WordWalkContext(
            stripComments: options.stripComments,
            stripExternalLinks: options.stripExternalLinks,
            stripHidden: shouldStripHidden,
            stripUnmodeled: shouldStripUnmodeled,
            flattenRevisions: shouldFlattenRevisions,
            cleanRoomRebuild: options.cleanRoomRebuild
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

        if options.cleanRoomRebuild {
            doc = rebuildCleanWordDocument(from: doc, sections: sections)
            report.performedCleanRoomRebuild = true
        } else {
            doc.sections = sections
        }
        if options.stripExternalLinks {
            DocumentSanitizerPackageScrubber.scrubWordIfNeeded(&doc, report: &report)
        }
        return report
    }

    private static func countUnmodeledPackageParts(data: Data?, enabled: Bool) -> Int {
        guard enabled,
              let origData = data,
              let origPkg = try? OPCPackage(data: origData) else {
            return 0
        }
        return origPkg.partPaths.filter { path in
            let lower = path.lowercased()
            return lower.hasPrefix("/customxml/") || lower.contains("/activex/")
                || lower.contains("vbaproject") || lower.contains("/embeddings/")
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
                differentFirstPage: sec.differentFirstPage,
                columnCount: sec.columnCount,
                columnSpacing: sec.columnSpacing,
                pageNumberStart: sec.pageNumberStart,
                pageBorders: sec.pageBorders,
                textDirection: sec.textDirection,
                isRightToLeft: sec.isRightToLeft
            )
        }
        return WordDocument(
            sections: cleanSections,
            evenAndOddHeaders: doc.evenAndOddHeaders,
            footnotes: doc.footnotes,
            endnotes: doc.endnotes,
            comments: doc.comments,
            properties: doc.properties,
            variant: .docx
        )
    }

    static func sanitizeWorkbook(_ book: inout Workbook, options: SanitizeOptions) -> SanitizeReport {
        var report = SanitizeReport()
        let shouldStripHidden = options.stripHiddenContent || options.removeHiddenContent
        let shouldStripUnmodeled = options.stripUnmodeledParts || options.cleanRoomRebuild
        report.removedUnmodeledItems += countUnmodeledPackageParts(
            data: try? book.data(),
            enabled: shouldStripUnmodeled
        )

        if options.stripMetadata {
            report.clearedMetadataFields = clearMetadata(&book.properties)
        }

        let needsPivotReconcile = shouldStripHidden || options.stripExternalLinks || shouldStripUnmodeled
        let prePivotState = needsPivotReconcile
            ? PivotTableEngine.capturePreSanitizeState(in: book)
            : nil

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

        if options.stripExternalLinks {
            for (name, expr) in book.definedNames where spreadsheetFormulaHasExternalTarget(expr) {
                book.definedNames.removeValue(forKey: name)
                report.removedExternalLinks += 1
            }
        }

        for idx in book.sheets.indices {
            if options.stripComments {
                report.removedComments += book.sheets[idx].comments.count
                book.sheets[idx].comments.removeAll()
            }
            if options.stripExternalLinks {
                report.removedExternalLinks += stripSheetLinks(&book.sheets[idx])
            }
            if shouldStripHidden {
                report.removedHiddenItems += stripHiddenSheetRowsAndColumns(&book.sheets[idx])
            }
            if shouldStripUnmodeled && !options.cleanRoomRebuild {
                book.sheets[idx].drawings = book.sheets[idx].drawings.map(rebuildCleanDrawing)
            }
        }

        if let prePivotState {
            let removedPivots = PivotTableEngine.reconcileAfterSanitize(
                in: &book,
                preState: prePivotState,
                stripHidden: shouldStripHidden
            )
            if shouldStripHidden {
                report.removedHiddenItems += removedPivots
            }
        }

        if options.cleanRoomRebuild {
            let cleanSheets: [Worksheet] = book.sheets.map(rebuildCleanWorksheet)
            book = Workbook(
                sheets: cleanSheets.isEmpty ? [Worksheet(name: "Sheet1")] : cleanSheets,
                uses1904DateSystem: book.uses1904DateSystem,
                definedNames: book.definedNames,
                properties: book.properties,
                variant: .xlsx,
                pivotTables: book.pivotTables
            )
            report.performedCleanRoomRebuild = true
        } else if options.stripExternalLinks {
            DocumentSanitizerPackageScrubber.scrubWorkbookIfNeeded(&book, report: &report)
        }
        return report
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
        dst.columnWidths = src.columnWidths
        dst.rowHeights = src.rowHeights
        dst.hiddenRows = src.hiddenRows
        dst.hiddenColumns = src.hiddenColumns
        dst.visibility = src.visibility
        return dst
    }

    static func sanitizePresentation(
        _ pres: inout Presentation,
        options: SanitizeOptions
    ) -> SanitizeReport {
        var report = SanitizeReport()
        let shouldStripHidden = options.stripHiddenContent || options.removeHiddenContent
        let shouldStripUnmodeled = options.stripUnmodeledParts || options.cleanRoomRebuild
        report.removedUnmodeledItems += countUnmodeledPackageParts(
            data: try? pres.data(),
            enabled: shouldStripUnmodeled
        )

        if options.stripMetadata {
            report.clearedMetadataFields = clearMetadata(&pres.properties)
        }

        let removedSlideIDs = removeHiddenSlidesIfNeeded(&pres, shouldStripHidden: shouldStripHidden, report: &report)

        for idx in pres.slides.indices {
            if options.stripSpeakerNotes, pres.slides[idx].notes != nil {
                pres.slides[idx].notes = nil
                report.removedSpeakerNotes += 1
            } else if options.stripExternalLinks, var notes = pres.slides[idx].notes {
                report.removedExternalLinks += sanitizeSlideTextBody(&notes.body, removedSlides: removedSlideIDs)
                pres.slides[idx].notes = notes
            }

            if options.stripComments, !pres.slides[idx].comments.isEmpty {
                report.removedComments += pres.slides[idx].comments.count
                pres.slides[idx].comments.removeAll()
            }

            sanitizeSlideElements(
                &pres.slides[idx].elements,
                stripExternalLinks: options.stripExternalLinks,
                stripUnmodeled: shouldStripUnmodeled,
                removedSlides: removedSlideIDs,
                report: &report
            )
        }

        if options.cleanRoomRebuild {
            let cleanSlides = pres.slides.map { src in
                Slide(
                    id: src.id,
                    layout: src.layout,
                    title: src.title,
                    subtitle: src.subtitle,
                    elements: src.elements,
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
            report.performedCleanRoomRebuild = true
        } else if options.stripExternalLinks {
            DocumentSanitizerPackageScrubber.scrubPresentationIfNeeded(&pres, report: &report)
        }

        return report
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
        let stripComments: Bool
        let stripExternalLinks: Bool
        let stripHidden: Bool
        let stripUnmodeled: Bool
        let flattenRevisions: Bool
        let cleanRoomRebuild: Bool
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
                    report.removedUnmodeledItems += 1
                    continue
                }
                if ctx.stripExternalLinks && (pres.xml.localName == "altChunk" || pres.xml.localName == "subDoc") {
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
                if !ctx.stripComments { out.append(inline) }
            case .preserved(var pres):
                if ctx.stripUnmodeled {
                    report.removedUnmodeledItems += 1
                } else if ctx.stripExternalLinks && (pres.xml.localName == "altChunk" || pres.xml.localName == "subDoc") {
                    report.removedExternalLinks += max(1, pres.relationships.count)
                } else {
                    sanitizeWordPreserved(&pres, ctx: ctx, report: &report)
                    out.append(.preserved(pres))
                }
            case .revision(var rev):
                sanitizeRevision(&rev, into: &out, ctx: ctx, report: &report)
            case .text(var run):
                if ctx.stripExternalLinks, let link = run.link, UnsafeLinkDetector.isUnsafeOrExternal(link) {
                    run.link = nil
                    report.removedExternalLinks += 1
                }
                out.append(.text(run))
            case .field(let field):
                sanitizeWordField(field, into: &out, ctx: ctx, report: &report)
            case .shape(var shape):
                sanitizeWordBlocks(&shape.textBlocks, ctx: ctx, report: &report)
                out.append(.shape(shape))
            case .image(let img):
                out.append(.image(ctx.cleanRoomRebuild ? WordImage(
                    asset: img.asset,
                    width: img.width,
                    height: img.height,
                    altText: img.altText,
                    placement: img.placement,
                    horizontalAnchor: img.horizontalAnchor,
                    verticalAnchor: img.verticalAnchor
                ) : img))
            case .chart(let chart):
                out.append(.chart(ctx.cleanRoomRebuild ? WordChart(
                    chart.chart,
                    width: chart.width,
                    height: chart.height,
                    altText: chart.altText
                ) : chart))
            case .math(let math):
                out.append(.math(ctx.cleanRoomRebuild ? WordMath(math.text, isDisplay: math.isDisplay) : math))
            case .tab, .lineBreak, .pageBreak, .columnBreak, .ruby, .footnoteReference, .endnoteReference:
                out.append(inline)
            }
        }
        inlines = out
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
        if ctx.stripExternalLinks,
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
        if ctx.stripExternalLinks {
            var keptRels: [PreservedRelationship] = []
            var removedRelIDs = Set<String>()
            for rel in pres.relationships {
                if rel.isExternal || UnsafeLinkDetector.isUnsafeOrExternal(rel.target) {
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

    static func stripXMLRelationshipAttributes(in element: inout CoreXMLElement, matching ids: Set<String>) {
        element.attributes.removeAll { ids.contains($0.value) }
        for idx in element.children.indices {
            if case .element(var child) = element.children[idx] {
                stripXMLRelationshipAttributes(in: &child, matching: ids)
                element.children[idx] = .element(child)
            }
        }
    }
}
