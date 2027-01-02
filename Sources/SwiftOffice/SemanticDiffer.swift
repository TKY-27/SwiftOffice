import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

/// The differences between two documents.
public struct DocumentDiff: Sendable, Hashable, Codable {
    /// Whether something is only in the new document, only in the old one, or differs.
    public enum ChangeKind: String, Sendable, Hashable, Codable {
        case added
        case removed
        case modified
    }

    /// One difference.
    public struct Entry: Sendable, Hashable, Codable {
        /// Where the difference is, such as `Sheet1!B2`, `slide[1].title`, `block[1]` or `metadata.title`. All
        /// numbers count from 1. Blocks of a Word document count in each section; from the second one on, the section
        /// is part of the path, as in `section[2].block[1]`.
        public let path: String
        public let kind: ChangeKind
        /// `nil` when something was added.
        public let before: String?
        /// `nil` when something was removed.
        public let after: String?
    }

    public let isIdentical: Bool
    public let entries: [Entry]

    init(entries: [Entry]) {
        self.isIdentical = entries.isEmpty
        self.entries = entries
    }
}

extension OfficeDocument {
    /// Compares text, values, formulas, structure and metadata. This document is the old one, `other` the new one.
    ///
    /// Cell styles, column widths and the places of pictures and charts are not compared, so documents without
    /// differences here can still be unequal. For documents of different families the only entry is the format.
    public func diff(against other: OfficeDocument) -> DocumentDiff {
        DocumentDiff(entries: SemanticDiffer.diffDocuments(lhs: self, rhs: other))
    }
}

// MARK: - Structural Differ across Word, Excel and PowerPoint

enum SemanticDiffer {
    static func diffDocuments(lhs: OfficeDocument, rhs: OfficeDocument) -> [DocumentDiff.Entry] {
        switch (lhs, rhs) {
        case let (.word(lhsDoc), .word(rhsDoc)):
            return diffMetadata(lhsDoc.properties, rhsDoc.properties) + diffWord(lhsDoc, rhsDoc)
        case let (.spreadsheet(lhsBook), .spreadsheet(rhsBook)):
            return diffMetadata(lhsBook.properties, rhsBook.properties) + diffWorkbook(lhsBook, rhsBook)
        case let (.presentation(lhsPres), .presentation(rhsPres)):
            return diffMetadata(lhsPres.properties, rhsPres.properties) + diffPresentation(lhsPres, rhsPres)
        default:
            return [DocumentDiff.Entry(
                path: "document.format",
                kind: .modified,
                before: lhs.format.rawValue,
                after: rhs.format.rawValue
            )]
        }
    }

    private static func fnv1aHex(_ data: Data) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        let hex = String(hash, radix: 16, uppercase: false)
        return hex.count < 16 ? String(repeating: "0", count: 16 - hex.count) + hex : hex
    }

    private static func recordChange(
        into entries: inout [DocumentDiff.Entry],
        path: String,
        before: String?,
        after: String?
    ) {
        guard before != after else { return }
        let kind: DocumentDiff.ChangeKind = before == nil ? .added : (after == nil ? .removed : .modified)
        entries.append(DocumentDiff.Entry(path: path, kind: kind, before: before, after: after))
    }

    private static func diffMetadata(
        _ lhs: DocumentProperties,
        _ rhs: DocumentProperties
    ) -> [DocumentDiff.Entry] {
        let lhsMap = Dictionary(uniqueKeysWithValues: TypedPropertiesInspector.entries(from: lhs))
        let rhsMap = Dictionary(uniqueKeysWithValues: TypedPropertiesInspector.entries(from: rhs))
        var entries: [DocumentDiff.Entry] = []
        for key in Set(lhsMap.keys).union(rhsMap.keys).sorted() {
            recordChange(
                into: &entries,
                path: "metadata.\(key)",
                before: lhsMap[key] ?? nil,
                after: rhsMap[key] ?? nil
            )
        }
        return entries
    }

    private static func emitAlignedStrings(
        lhs: [String],
        rhs: [String],
        prefix: String,
        into entries: inout [DocumentDiff.Entry]
    ) {
        let steps = MyersLCS.align(lhs, rhs)
        var usedLocations = Set<String>()
        var stepIdx = 0
        while stepIdx < steps.count {
            switch steps[stepIdx] {
            case .equal:
                stepIdx += 1

            case .delete, .insert:
                var delIndices: [Int] = []
                var insIndices: [Int] = []
                while stepIdx < steps.count {
                    if case .delete(let li) = steps[stepIdx] {
                        delIndices.append(li)
                        stepIdx += 1
                    } else if case .insert(let ri) = steps[stepIdx] {
                        insIndices.append(ri)
                        stepIdx += 1
                    } else {
                        break
                    }
                }
                let paired = min(delIndices.count, insIndices.count)
                for pairIdx in 0 ..< paired {
                    let li = delIndices[pairIdx]
                    let ri = insIndices[pairIdx]
                    let lDisp = li + 1
                    let rDisp = ri + 1
                    let baseLoc = "\(prefix)[\(rDisp)]"
                    let loc = usedLocations.contains(baseLoc) ? "\(prefix)[\(lDisp)->\(rDisp)]" : baseLoc
                    usedLocations.insert(loc)
                    recordChange(into: &entries, path: loc, before: lhs[li], after: rhs[ri])
                }
                for idx in paired ..< delIndices.count {
                    let li = delIndices[idx]
                    let lDisp = li + 1
                    let baseLoc = "\(prefix)[\(lDisp)]"
                    let loc = usedLocations.contains(baseLoc) ? "\(prefix)[-\(lDisp)]" : baseLoc
                    usedLocations.insert(loc)
                    recordChange(into: &entries, path: loc, before: lhs[li], after: nil)
                }
                for idx in paired ..< insIndices.count {
                    let ri = insIndices[idx]
                    let rDisp = ri + 1
                    let baseLoc = "\(prefix)[\(rDisp)]"
                    let loc = usedLocations.contains(baseLoc) ? "\(prefix)[+\(rDisp)]" : baseLoc
                    usedLocations.insert(loc)
                    recordChange(into: &entries, path: loc, before: nil, after: rhs[ri])
                }
            }
        }
    }

    // MARK: - Word Structural LCS Diff

    private static func diffWord(_ lhs: WordDocument, _ rhs: WordDocument) -> [DocumentDiff.Entry] {
        var entries: [DocumentDiff.Entry] = []
        for idx in 0 ..< max(lhs.sections.count, rhs.sections.count) {
            let lSec = idx < lhs.sections.count ? lhs.sections[idx] : nil
            let rSec = idx < rhs.sections.count ? rhs.sections[idx] : nil
            let scope = idx == 0 ? "" : "section[\(idx + 1)]."
            diffBlockList(lSec?.blocks ?? [], rSec?.blocks ?? [], prefix: "\(scope)block", into: &entries)
            diffSectionHeadersAndFooters(lSec, rSec, scopePrefix: scope, into: &entries)
        }

        let lhsFootnotes = lhs.footnotes.map { "\($0.id): \($0.blocks.map(describeWordBlock).joined(separator: " "))" }
        let rhsFootnotes = rhs.footnotes.map { "\($0.id): \($0.blocks.map(describeWordBlock).joined(separator: " "))" }
        emitAlignedStrings(lhs: lhsFootnotes, rhs: rhsFootnotes, prefix: "footnote", into: &entries)

        let lhsEndnotes = lhs.endnotes.map { "\($0.id): \($0.blocks.map(describeWordBlock).joined(separator: " "))" }
        let rhsEndnotes = rhs.endnotes.map { "\($0.id): \($0.blocks.map(describeWordBlock).joined(separator: " "))" }
        emitAlignedStrings(lhs: lhsEndnotes, rhs: rhsEndnotes, prefix: "endnote", into: &entries)

        let lhsComments = lhs.comments.map { "\($0.author): \($0.blocks.map(describeWordBlock).joined(separator: " "))" }
        let rhsComments = rhs.comments.map { "\($0.author): \($0.blocks.map(describeWordBlock).joined(separator: " "))" }
        emitAlignedStrings(lhs: lhsComments, rhs: rhsComments, prefix: "comment", into: &entries)
        return entries
    }

    private static func diffSectionHeadersAndFooters(
        _ lhs: WordSection?,
        _ rhs: WordSection?,
        scopePrefix: String,
        into entries: inout [DocumentDiff.Entry]
    ) {
        diffOptionalBlockList(lhs?.header, rhs?.header, prefix: "\(scopePrefix)header.block", into: &entries)
        diffOptionalBlockList(lhs?.footer, rhs?.footer, prefix: "\(scopePrefix)footer.block", into: &entries)
        diffOptionalBlockList(
            lhs?.firstPageHeader,
            rhs?.firstPageHeader,
            prefix: "\(scopePrefix)firstPageHeader.block",
            into: &entries
        )
        diffOptionalBlockList(
            lhs?.firstPageFooter,
            rhs?.firstPageFooter,
            prefix: "\(scopePrefix)firstPageFooter.block",
            into: &entries
        )
        diffOptionalBlockList(
            lhs?.evenPageHeader,
            rhs?.evenPageHeader,
            prefix: "\(scopePrefix)evenPageHeader.block",
            into: &entries
        )
        diffOptionalBlockList(
            lhs?.evenPageFooter,
            rhs?.evenPageFooter,
            prefix: "\(scopePrefix)evenPageFooter.block",
            into: &entries
        )
    }

    private static func diffOptionalBlockList(
        _ lhs: [WordBlock]?,
        _ rhs: [WordBlock]?,
        prefix: String,
        into entries: inout [DocumentDiff.Entry]
    ) {
        guard lhs != nil || rhs != nil else { return }
        diffBlockList(lhs ?? [], rhs ?? [], prefix: prefix, into: &entries)
    }

    private static func diffBlockList(
        _ lhs: [WordBlock],
        _ rhs: [WordBlock],
        prefix: String,
        into entries: inout [DocumentDiff.Entry]
    ) {
        emitAlignedStrings(
            lhs: lhs.map(describeWordBlock),
            rhs: rhs.map(describeWordBlock),
            prefix: prefix,
            into: &entries
        )
    }

    private static func describeWordBlock(_ block: WordBlock) -> String {
        switch block {
        case .paragraph(let para):
            var parts: [String] = []
            switch para.style {
            case .normal: break
            case .title: parts.append("[title]")
            case .heading(let lvl): parts.append("[h\(lvl)]")
            case .custom(let id): parts.append("[style:\(id)]")
            }
            if let list = para.list {
                parts.append("[\(list.kind.rawValue):\(list.level)]")
            }
            parts.append(para.content.map(describeWordInline).joined())
            return "paragraph:" + parts.joined(separator: " ")

        case .table(let table):
            let rows = table.rows.map { row in
                row.cells.map { cell in
                    cell.blocks.map(describeWordBlock).joined(separator: " ")
                }.joined(separator: " | ")
            }.joined(separator: "\n")
            return "table:\(rows)"

        case .pageBreak:
            return "pageBreak"

        case .preserved(let node):
            return "preserved(\(node.elementName)):\(node.plainText)"
        }
    }

    private static func describeWordInline(_ inline: WordInline) -> String {
        switch inline {
        case .text(let run):
            if let link = run.hyperlink, !link.isEmpty { return "\(run.text)<\(link)>" }
            return run.text
        case .tab:
            return "\t"
        case .lineBreak:
            return "\n"
        case .pageBreak:
            return "[pageBreak]"
        case .columnBreak:
            return "[colBreak]"
        case .field(let field):
            return "[field:\(field.instructionText)=\(field.cachedResult ?? "")]"
        case .ruby(let ruby):
            return "\(ruby.base)(\(ruby.phonetic))"
        case .footnoteReference(let reference):
            return "[fn:\(reference.id)]"
        case .endnoteReference(let reference):
            return "[en:\(reference.id)]"
        case .commentReference(let reference):
            return "[cm:\(reference.id)]"
        case .revision(let rev):
            let inner = rev.content.map(describeWordInline).joined()
            return "[rev:\(rev.type.rawValue):\(inner)]"
        case .shape(let shape):
            let txt = shape.textBlocks.map(describeWordBlock).joined(separator: " ")
            return "[shape:\(shape.geometry.ooxmlName):\(txt)]"
        case .chart(let chart):
            return "[\(describeChart(chart.chart))]"
        case .math(let math):
            return "[math:\(math.text)]"
        case .preserved(let pres):
            return "[preserved:\(pres.elementName):\(pres.plainText)]"
        case .image(let img):
            let size = (clampedInt(img.width, min: 0, max: 1_000_000), clampedInt(img.height, min: 0, max: 1_000_000))
            return "[image:\(size.0)x\(size.1):\(img.image.data.count)B:\(fnv1aHex(img.image.data))]"
        }
    }
}

// MARK: - Excel Workbook and PowerPoint Diff Extensions

extension SemanticDiffer {
    static func diffWorkbook(_ lhs: Workbook, _ rhs: Workbook) -> [DocumentDiff.Entry] {
        var entries: [DocumentDiff.Entry] = []
        for name in Set(lhs.definedNames.keys).union(rhs.definedNames.keys).sorted() {
            recordChange(
                into: &entries,
                path: "definedName.\(name)",
                before: lhs.definedNames[name],
                after: rhs.definedNames[name]
            )
        }

        let lhsByName = Dictionary(
            lhs.sheets.enumerated().map { ($0.element.name, $0.offset) },
            uniquingKeysWith: { a, _ in a }
        )
        let rhsByName = Dictionary(
            rhs.sheets.enumerated().map { ($0.element.name, $0.offset) },
            uniquingKeysWith: { a, _ in a }
        )

        let unmatchedLHS = lhs.sheets.indices.filter { rhsByName[lhs.sheets[$0].name] == nil }
        let unmatchedRHS = rhs.sheets.indices.filter { lhsByName[rhs.sheets[$0].name] == nil }
        let renamedPairs = renamedSheets(lhs, unmatchedLHS, rhs, unmatchedRHS)
        let renamedIndices = Set(renamedPairs.values)
        let oldOrder = lhs.sheets.enumerated().compactMap { index, sheet in
            (rhsByName[sheet.name] ?? renamedPairs[index]).map { rhs.sheets[$0].name }
        }
        let newOrder = rhs.sheets.enumerated().compactMap { index, sheet in
            lhsByName[sheet.name] != nil || renamedIndices.contains(index) ? sheet.name : nil
        }
        if oldOrder != newOrder {
            recordChange(into: &entries, path: "sheet.order", before: "\(oldOrder)", after: "\(newOrder)")
        }

        for (li, lhsSheet) in lhs.sheets.enumerated() {
            if let ri = rhsByName[lhsSheet.name] {
                diffWorksheet(lhsSheet, rhs.sheets[ri], sheetLabel: lhsSheet.name, into: &entries)
            } else if let ri = renamedPairs[li] {
                let rhsSheet = rhs.sheets[ri]
                recordChange(
                    into: &entries,
                    path: "sheet.\(lhsSheet.name).name",
                    before: lhsSheet.name,
                    after: rhsSheet.name
                )
                diffWorksheet(lhsSheet, rhsSheet, sheetLabel: rhsSheet.name, into: &entries)
            } else {
                recordChange(
                    into: &entries,
                    path: "sheet.\(lhsSheet.name)",
                    before: "\(lhsSheet.cells.count) cells",
                    after: nil
                )
            }
        }
        for ri in unmatchedRHS where !renamedIndices.contains(ri) {
            let rhsSheet = rhs.sheets[ri]
            recordChange(
                into: &entries,
                path: "sheet.\(rhsSheet.name)",
                before: nil,
                after: "\(rhsSheet.cells.count) cells"
            )
        }
        return entries
    }

    private struct CellContent: Hashable {
        let address: CellAddress
        let value: CellValue
        let formula: ExactText?
        let hyperlink: ExactText?

        init?(_ address: CellAddress, _ cell: Cell?) {
            guard let cell, cell.value != .blank || cell.formula != nil || cell.hyperlink != nil else { return nil }
            self.address = address
            value = cell.value
            formula = cell.formula.map(ExactText.init)
            hyperlink = cell.hyperlink.map(ExactText.init)
        }
    }

    private static func renamedSheets(_ lhs: Workbook, _ left: [Int], _ rhs: Workbook, _ right: [Int]) -> [Int: Int] {
        guard !left.isEmpty, !right.isEmpty else { return [:] }
        // Index each cell once, retaining the first matching sheet in workbook order.
        var candidates: [CellContent: [Int]] = [:]
        var sizes: [Int: Int] = [:]
        for index in right {
            for (address, cell) in rhs.sheets[index].cells {
                guard let content = CellContent(address, cell) else { continue }
                candidates[content, default: []].append(index)
                sizes[index, default: 0] += 1
            }
        }
        var pairs: [Int: Int] = [:]
        for index in left {
            var size = 0
            var overlap: [Int: Int] = [:]
            for (address, cell) in lhs.sheets[index].cells {
                guard let content = CellContent(address, cell) else { continue }
                size += 1
                for candidate in candidates[content] ?? [] where sizes[candidate] != nil {
                    overlap[candidate, default: 0] += 1
                }
            }
            let match = overlap.compactMap { candidate, count in
                count * 2 >= max(size, sizes[candidate] ?? 0) ? candidate : nil
            }.min()
            if let match {
                pairs[index] = match
                sizes[match] = nil
            }
        }
        return pairs
    }

    private static func diffWorksheet(
        _ lhs: Worksheet,
        _ rhs: Worksheet,
        sheetLabel: String,
        into entries: inout [DocumentDiff.Entry]
    ) {
        if lhs.visibility != rhs.visibility {
            recordChange(
                into: &entries,
                path: "sheet.\(sheetLabel).visibility",
                before: lhs.visibility.rawValue,
                after: rhs.visibility.rawValue
            )
        }
        for name in Set(lhs.definedNames.keys).union(rhs.definedNames.keys).sorted() {
            recordChange(
                into: &entries,
                path: "\(sheetLabel)!definedName.\(name)",
                before: lhs.definedNames[name],
                after: rhs.definedNames[name]
            )
        }
        let addresses = Set(lhs.cells.keys).union(rhs.cells.keys).sorted {
            $0.row != $1.row ? $0.row < $1.row : $0.column < $1.column
        }
        for addr in addresses {
            let old = CellContent(addr, lhs.cells[addr])
            let new = CellContent(addr, rhs.cells[addr])
            guard old != new else { continue }
            let before = old.map(describeCell)
            let after = new.map(describeCell)
            let sameDisplay = before == after
            entries.append(DocumentDiff.Entry(
                path: "\(sheetLabel)!\(addr.description)",
                kind: old == nil ? .added : (new == nil ? .removed : .modified),
                before: sameDisplay ? old.map(describeTypedCell) : before,
                after: sameDisplay ? new.map(describeTypedCell) : after
            ))
        }
        for addr in Set(lhs.comments.keys).union(rhs.comments.keys).sorted() {
            recordChange(
                into: &entries,
                path: "\(sheetLabel)!\(addr.description).note",
                before: lhs.comments[addr].map { "\($0.author): \($0.text)" },
                after: rhs.comments[addr].map { "\($0.author): \($0.text)" }
            )
        }
        emitAlignedStrings(
            lhs: lhs.drawings.map(describeDrawing),
            rhs: rhs.drawings.map(describeDrawing),
            prefix: "\(sheetLabel)!drawing",
            into: &entries
        )
        let lhsTables = Dictionary(
            lhs.tables.map { ($0.name, describeSpreadsheetTable($0)) },
            uniquingKeysWith: { a, _ in a }
        )
        let rhsTables = Dictionary(
            rhs.tables.map { ($0.name, describeSpreadsheetTable($0)) },
            uniquingKeysWith: { a, _ in a }
        )
        for tName in Set(lhsTables.keys).union(rhsTables.keys).sorted() {
            recordChange(
                into: &entries,
                path: "\(sheetLabel)!table.\(tName)",
                before: lhsTables[tName],
                after: rhsTables[tName]
            )
        }
    }

    private static func describeDrawing(_ drawing: WorksheetDrawing) -> String {
        switch drawing.content {
        case .picture(let image): describePicture(image)
        case .chart(let chart): describeChart(chart)
        }
    }

    private static func describePicture(_ image: ImageAsset) -> String {
        "picture(\(image.data.count)B:\(fnv1aHex(image.data)))"
    }

    private static func describeChart(_ chart: OfficeChart) -> String {
        func list(_ values: [Double]) -> String { "[\(values.map { String($0) }.joined(separator: ","))]" }
        let series = chart.series.map { item in
            var text = "\(item.name)=\(list(item.values))"
            if let values = item.xValues { text += " x=\(list(values))" }
            if let sizes = item.bubbleSizes { text += " size=\(list(sizes))" }
            if !item.blankPoints.isEmpty { text += " blank=\(item.blankPoints.sorted())" }
            return text
        }.joined(separator: ";")
        let axes = [chart.categoryAxisTitle, chart.valueAxisTitle, chart.secondaryValueAxisTitle].map { $0 ?? "" }
        let titles = axes.allSatisfy(\.isEmpty) ? "" : " axes=\(axes)"
        let labels = chart.categories.isEmpty ? "" : " labels=\(chart.categories)"
        return "chart(\(chart.kind.rawValue),\(chart.title ?? ""))\(titles)\(labels):\(series)"
    }

    private static func describeSpreadsheetTable(_ table: SpreadsheetTable) -> String {
        "\(table.range.description)[\(table.columnNames.joined(separator: ","))]"
    }

    private static func describeTypedCell(_ cell: CellContent) -> String {
        let value: String
        if case .date(let date) = cell.value {
            value = "date(\(date.timeIntervalSinceReferenceDate))"
        } else {
            value = String(describing: cell.value)
        }
        let formula = cell.formula.map { " formula=\(String(reflecting: $0.text))" } ?? ""
        let link = cell.hyperlink.map { " hyperlink=\(String(reflecting: $0.text))" } ?? ""
        return value + formula + link
    }

    private static func describeCell(_ cell: CellContent) -> String {
        let valStr: String?
        switch cell.value {
        case .blank:
            valStr = nil
        case .text(let s):
            valStr = s
        case .number(let n):
            valStr = (n.isFinite && n == n.rounded() && abs(n) < 1e15) ? String(Int64(n)) : String(n)
        case .boolean(let b):
            valStr = b ? "TRUE" : "FALSE"
        case .date(let d):
            valStr = OPCPackage.formatW3CDTF(d)
        case .error(let err):
            valStr = err.rawValue
        }
        let formula = cell.formula.flatMap { $0.text.isEmpty ? nil : "=\($0.text)" }
        let link = cell.hyperlink.flatMap { $0.text.isEmpty ? nil : " <\($0.text)>" } ?? ""
        switch (formula, valStr) {
        case let (form?, val?): return "\(form) (\(val))\(link)"
        case let (form?, nil): return "\(form)\(link)"
        case let (nil, val?): return "\(val)\(link)"
        case (nil, nil): return link
        }
    }

    // MARK: - PowerPoint Slide and Element LCS Diff

    private static func diffPresentation(
        _ lhs: Presentation,
        _ rhs: Presentation
    ) -> [DocumentDiff.Entry] {
        var entries: [DocumentDiff.Entry] = []
        let steps = MyersLCS.align(lhs.slides, rhs.slides, equals: slidesMatchForAlignment)
        var usedSlideLocations = Set<String>()
        var stepIdx = 0

        while stepIdx < steps.count {
            switch steps[stepIdx] {
            case let .equal(li, ri):
                let loc = "slide[\(ri + 1)]"
                usedSlideLocations.insert(loc)
                diffSingleSlide(lhs.slides[li], rhs.slides[ri], of: (lhs, rhs), loc: loc, into: &entries)
                stepIdx += 1

            case .delete, .insert:
                var delSlides: [Int] = []
                var insSlides: [Int] = []
                while stepIdx < steps.count {
                    if case .delete(let li) = steps[stepIdx] {
                        delSlides.append(li)
                        stepIdx += 1
                    } else if case .insert(let ri) = steps[stepIdx] {
                        insSlides.append(ri)
                        stepIdx += 1
                    } else {
                        break
                    }
                }
                let paired = min(delSlides.count, insSlides.count)
                for idx in 0 ..< paired {
                    let li = delSlides[idx]
                    let ri = insSlides[idx]
                    let baseLoc = "slide[\(ri + 1)]"
                    let loc = usedSlideLocations.contains(baseLoc) ? "slide[\(li + 1)->\(ri + 1)]" : baseLoc
                    usedSlideLocations.insert(loc)
                    diffSingleSlide(lhs.slides[li], rhs.slides[ri], of: (lhs, rhs), loc: loc, into: &entries)
                }
                for idx in paired ..< delSlides.count {
                    let li = delSlides[idx]
                    let baseLoc = "slide[\(li + 1)]"
                    let loc = usedSlideLocations.contains(baseLoc) ? "slide[-\(li + 1)]" : baseLoc
                    usedSlideLocations.insert(loc)
                    recordChange(into: &entries, path: loc, before: describeSlideSummary(lhs.slides[li]), after: nil)
                }
                for idx in paired ..< insSlides.count {
                    let ri = insSlides[idx]
                    let baseLoc = "slide[\(ri + 1)]"
                    let loc = usedSlideLocations.contains(baseLoc) ? "slide[+\(ri + 1)]" : baseLoc
                    usedSlideLocations.insert(loc)
                    recordChange(into: &entries, path: loc, before: nil, after: describeSlideSummary(rhs.slides[ri]))
                }
            }
        }
        return entries
    }

    private static func slidesMatchForAlignment(_ lhs: Slide, _ rhs: Slide) -> Bool {
        if let lt = nonEmpty(lhs.title), let rt = nonEmpty(rhs.title) {
            return lt == rt
        }
        return describeSlideSummary(lhs) == describeSlideSummary(rhs)
    }

    private static func diffSingleSlide(
        _ lhs: Slide,
        _ rhs: Slide,
        of decks: (lhs: Presentation, rhs: Presentation),
        loc: String,
        into entries: inout [DocumentDiff.Entry]
    ) {
        recordChange(
            into: &entries,
            path: "\(loc).title",
            before: nonEmpty(lhs.title),
            after: nonEmpty(rhs.title)
        )
        recordChange(
            into: &entries,
            path: "\(loc).subtitle",
            before: nonEmpty(lhs.subtitle),
            after: nonEmpty(rhs.subtitle)
        )
        if lhs.isHidden != rhs.isHidden {
            recordChange(
                into: &entries,
                path: "\(loc).visibility",
                before: lhs.isHidden ? "hidden" : "visible",
                after: rhs.isHidden ? "hidden" : "visible"
            )
        }
        emitAlignedStrings(
            lhs: lhs.elements.map(describeSlideElement),
            rhs: rhs.elements.map(describeSlideElement),
            prefix: "\(loc).element",
            into: &entries
        )
        recordChange(
            into: &entries,
            path: "\(loc).notes",
            before: lhs.notes.flatMap { nonEmpty($0.plainText) },
            after: rhs.notes.flatMap { nonEmpty($0.plainText) }
        )
        let lhsComments = lhs.comments.map { "\($0.author): \($0.text)" } + decks.lhs.modernComments(on: lhs)
        let rhsComments = rhs.comments.map { "\($0.author): \($0.text)" } + decks.rhs.modernComments(on: rhs)
        emitAlignedStrings(lhs: lhsComments, rhs: rhsComments, prefix: "\(loc).comment", into: &entries)
    }

    private static func describeSlideSummary(_ slide: Slide) -> String {
        var pieces: [String] = []
        if let title = nonEmpty(slide.title) { pieces.append(title) }
        if let sub = nonEmpty(slide.subtitle) { pieces.append(sub) }
        for elem in slide.elements {
            let desc = describeSlideElement(elem)
            if !desc.isEmpty { pieces.append(desc) }
        }
        if let notes = slide.notes.flatMap({ nonEmpty($0.plainText) }) {
            pieces.append("notes:\(notes)")
        }
        return pieces.isEmpty ? "blank-slide" : pieces.joined(separator: " | ")
    }

    private static func describeSlideElement(_ element: PageElement) -> String {
        switch element {
        case .textBox(let box):
            return "textBox:\(box.text.plainText)"
        case .shape(let shape):
            let txt = shape.text?.plainText ?? ""
            return txt.isEmpty ? "shape(\(shape.geometry.ooxmlName))" : "shape(\(shape.geometry.ooxmlName)):\(txt)"
        case .picture(let pic):
            return describePicture(pic.image)
        case .table(let tblElem):
            let grid = tblElem.table.rows.map { row in
                row.cells.map(\.text.plainText).joined(separator: " | ")
            }.joined(separator: "\n")
            return "table:\(grid)"
        case .chart(let chartElem):
            return describeChart(chartElem.chart)
        case .connector(let conn):
            return "connector(\(conn.geometry))"
        case .group(let grp):
            let children = grp.elements.map(describeSlideElement).joined(separator: ", ")
            return "group[\(children)]"
        case .preserved(let pres):
            return "preserved(\(pres.name ?? pres.xml.localName))"
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
