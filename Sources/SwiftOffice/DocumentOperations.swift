import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

private typealias XMLElement = SwiftOfficeCore.XMLElement
private typealias XMLDocument = SwiftOfficeCore.XMLDocument

public struct SanitizeOptions: Sendable, Hashable, Codable {
    public var stripMetadata: Bool
    public var stripComments: Bool
    public var stripSpeakerNotes: Bool
    public var stripExternalLinks: Bool
    public var stripHiddenContent: Bool

    public init(
        stripMetadata: Bool = true,
        stripComments: Bool = true,
        stripSpeakerNotes: Bool = true,
        stripExternalLinks: Bool = false,
        stripHiddenContent: Bool = false
    ) {
        self.stripMetadata = stripMetadata
        self.stripComments = stripComments
        self.stripSpeakerNotes = stripSpeakerNotes
        self.stripExternalLinks = stripExternalLinks
        self.stripHiddenContent = stripHiddenContent
    }

    public static let standard = SanitizeOptions()

    public static let strict = SanitizeOptions(
        stripMetadata: true,
        stripComments: true,
        stripSpeakerNotes: true,
        stripExternalLinks: true,
        stripHiddenContent: true
    )

    public static let government = SanitizeOptions(
        stripMetadata: true,
        stripComments: true,
        stripSpeakerNotes: true,
        stripExternalLinks: true,
        stripHiddenContent: true
    )
}

public struct SanitizeReport: Sendable, Hashable, Codable {
    public var clearedMetadataFields: Int
    public var removedComments: Int
    public var removedSpeakerNotes: Int
    public var removedExternalLinks: Int
    public var removedHiddenItems: Int

    public init(
        clearedMetadataFields: Int = 0,
        removedComments: Int = 0,
        removedSpeakerNotes: Int = 0,
        removedExternalLinks: Int = 0,
        removedHiddenItems: Int = 0
    ) {
        self.clearedMetadataFields = clearedMetadataFields
        self.removedComments = removedComments
        self.removedSpeakerNotes = removedSpeakerNotes
        self.removedExternalLinks = removedExternalLinks
        self.removedHiddenItems = removedHiddenItems
    }
}

public struct DocumentDiff: Sendable, Hashable, Codable {
    public enum ChangeKind: String, Sendable, Hashable, Codable {
        case added
        case removed
        case modified
    }

    public struct Entry: Sendable, Hashable, Codable {
        public let location: String
        public let kind: ChangeKind
        public let before: String?
        public let after: String?

        public init(location: String, kind: ChangeKind, before: String?, after: String?) {
            self.location = location
            self.kind = kind
            self.before = before
            self.after = after
        }
    }

    public let isIdentical: Bool
    public let entries: [Entry]

    public init(entries: [Entry]) {
        self.isIdentical = entries.isEmpty
        self.entries = entries
    }
}

public struct PackageInspectionReport: Sendable, Hashable, Codable {
    public let isCFBContainer: Bool
    public let isEncryptedOOXML: Bool
    public let partCount: Int
    public let parts: [String]
    public let externalTargets: [String]
    public let hasVBAMacros: Bool
    public let hasActiveXOrOLE: Bool
    public let hasCustomXML: Bool
    public let digitalSignatureParts: [String]
    public let verifiedSignatureDigests: Int
    public let failedSignatureDigests: Int

    public init(
        isCFBContainer: Bool,
        isEncryptedOOXML: Bool,
        partCount: Int,
        parts: [String],
        externalTargets: [String],
        hasVBAMacros: Bool,
        hasActiveXOrOLE: Bool,
        hasCustomXML: Bool,
        digitalSignatureParts: [String],
        verifiedSignatureDigests: Int,
        failedSignatureDigests: Int
    ) {
        self.isCFBContainer = isCFBContainer
        self.isEncryptedOOXML = isEncryptedOOXML
        self.partCount = partCount
        self.parts = parts
        self.externalTargets = externalTargets
        self.hasVBAMacros = hasVBAMacros
        self.hasActiveXOrOLE = hasActiveXOrOLE
        self.hasCustomXML = hasCustomXML
        self.digitalSignatureParts = digitalSignatureParts
        self.verifiedSignatureDigests = verifiedSignatureDigests
        self.failedSignatureDigests = failedSignatureDigests
    }
}

extension OfficeDocument {
    @discardableResult
    public mutating func sanitize(options: SanitizeOptions = .standard) -> SanitizeReport {
        switch self {
        case .word(var doc):
            let report = DocumentSanitizer.sanitizeWord(&doc, options: options)
            self = .word(doc)
            return report
        case .spreadsheet(var workbook):
            let report = DocumentSanitizer.sanitizeWorkbook(&workbook, options: options)
            self = .spreadsheet(workbook)
            return report
        case .presentation(var presentation):
            let report = DocumentSanitizer.sanitizePresentation(&presentation, options: options)
            self = .presentation(presentation)
            return report
        }
    }

    public func sanitized(
        options: SanitizeOptions = .standard
    ) -> (document: OfficeDocument, report: SanitizeReport) {
        var copy = self
        let report = copy.sanitize(options: options)
        return (copy, report)
    }

    public func diff(against other: OfficeDocument) -> DocumentDiff {
        DocumentDiff(entries: SemanticDiffer.diffDocuments(lhs: self, rhs: other))
    }

    public static func inspect(
        data: Data,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> PackageInspectionReport {
        try PackageInspector.inspect(data: data, limits: limits)
    }
}

private protocol OptionalProtocol {
    var unwrappedValue: Any? { get }
}

extension Optional: OptionalProtocol {
    var unwrappedValue: Any? { self }
}

private enum MetadataReflection {
    static func entries(from properties: DocumentProperties) -> [(key: String, value: String?)] {
        Mirror(reflecting: properties).children.compactMap { child in
            guard let label = child.label else { return nil }
            return (label, stringifyField(child.value))
        }
    }

    private static func stringifyField(_ rawValue: Any) -> String? {
        let candidate: Any
        if let optionalVal = rawValue as? OptionalProtocol {
            guard let inner = optionalVal.unwrappedValue else { return nil }
            candidate = inner
        } else {
            candidate = rawValue
        }
        if let text = candidate as? String {
            return text.isEmpty ? nil : text
        }
        if let list = candidate as? [String] {
            return list.isEmpty ? nil : list.joined(separator: ", ")
        }
        if let date = candidate as? Date {
            return date.ISO8601Format()
        }
        let desc = String(describing: candidate)
        return desc.isEmpty ? nil : desc
    }
}

private enum DocumentSanitizer {
    static func sanitizeWord(_ doc: inout WordDocument, options: SanitizeOptions) -> SanitizeReport {
        var report = SanitizeReport()
        if options.stripMetadata {
            report.clearedMetadataFields = clearMetadata(&doc.properties)
        }
        if options.stripComments {
            report.removedComments = doc.comments.count
            doc.comments.removeAll()
        }
        if options.stripExternalLinks {
            report.removedExternalLinks += sanitizeBlocks(&doc.blocks)
            report.removedExternalLinks += sanitizeOptionalBlocks(&doc.header)
            report.removedExternalLinks += sanitizeOptionalBlocks(&doc.footer)
            report.removedExternalLinks += sanitizeOptionalBlocks(&doc.firstPageHeader)
            report.removedExternalLinks += sanitizeOptionalBlocks(&doc.firstPageFooter)
            report.removedExternalLinks += sanitizeOptionalBlocks(&doc.evenPageHeader)
            report.removedExternalLinks += sanitizeOptionalBlocks(&doc.evenPageFooter)
            for secIdx in doc.additionalSections.indices {
                report.removedExternalLinks += sanitizeBlocks(&doc.additionalSections[secIdx].blocks)
                report.removedExternalLinks += sanitizeOptionalBlocks(&doc.additionalSections[secIdx].header)
                report.removedExternalLinks += sanitizeOptionalBlocks(&doc.additionalSections[secIdx].footer)
                report.removedExternalLinks += sanitizeOptionalBlocks(&doc.additionalSections[secIdx].firstPageHeader)
                report.removedExternalLinks += sanitizeOptionalBlocks(&doc.additionalSections[secIdx].firstPageFooter)
                report.removedExternalLinks += sanitizeOptionalBlocks(&doc.additionalSections[secIdx].evenPageHeader)
                report.removedExternalLinks += sanitizeOptionalBlocks(&doc.additionalSections[secIdx].evenPageFooter)
            }
        }
        return report
    }

    static func sanitizeWorkbook(_ book: inout Workbook, options: SanitizeOptions) -> SanitizeReport {
        var report = SanitizeReport()
        if options.stripMetadata {
            report.clearedMetadataFields = clearMetadata(&book.properties)
        }
        for idx in book.sheets.indices {
            if options.stripComments {
                report.removedComments += book.sheets[idx].comments.count
                book.sheets[idx].comments.removeAll()
            }
            if options.stripExternalLinks {
                report.removedExternalLinks += stripSheetLinks(&book.sheets[idx])
            }
            if options.stripHiddenContent {
                report.removedHiddenItems += stripHiddenSheetItems(&book.sheets[idx])
            }
        }
        return report
    }

    static func sanitizePresentation(
        _ pres: inout Presentation,
        options: SanitizeOptions
    ) -> SanitizeReport {
        var report = SanitizeReport()
        if options.stripMetadata {
            report.clearedMetadataFields = clearMetadata(&pres.properties)
        }
        if options.stripSpeakerNotes {
            for idx in pres.slides.indices where pres.slides[idx].notes != nil {
                pres.slides[idx].notes = nil
                report.removedSpeakerNotes += 1
            }
        }
        return report
    }

    private static func clearMetadata(_ properties: inout DocumentProperties) -> Int {
        let count = MetadataReflection.entries(from: properties).filter { $0.value != nil }.count
        properties = DocumentProperties()
        return count
    }

    private static func sanitizeOptionalBlocks(
        _ blocks: inout [WordBlock]?
    ) -> Int {
        guard var unwrapped = blocks else { return 0 }
        let removed = sanitizeBlocks(&unwrapped)
        blocks = unwrapped
        return removed
    }

    private static func sanitizeBlocks(_ blocks: inout [WordBlock]) -> Int {
        var removed = 0
        for idx in blocks.indices {
            switch blocks[idx] {
            case .paragraph(var para):
                for runIdx in para.content.indices {
                    if case .text(var run) = para.content[runIdx],
                       let link = run.link,
                       isExternalLink(link) {
                        run.link = nil
                        para.content[runIdx] = .text(run)
                        removed += 1
                    }
                }
                blocks[idx] = .paragraph(para)
            case .table(var table):
                for rowIdx in table.rows.indices {
                    for colIdx in table.rows[rowIdx].cells.indices {
                        removed += sanitizeBlocks(&table.rows[rowIdx].cells[colIdx].blocks)
                    }
                }
                blocks[idx] = .table(table)
            case .pageBreak, .preserved:
                break
            }
        }
        return removed
    }

    private static func stripSheetLinks(_ sheet: inout Worksheet) -> Int {
        var removed = 0
        for addr in Array(sheet.cells.keys) {
            if var cell = sheet.cells[addr], let link = cell.hyperlink, isExternalLink(link) {
                cell.hyperlink = nil
                sheet.cells[addr] = cell
                removed += 1
            }
        }
        return removed
    }

    private static func stripHiddenSheetItems(_ sheet: inout Worksheet) -> Int {
        let hiddenRows = Set(sheet.rowHeights.filter { $0.value <= 0 }.map(\.key))
        let hiddenCols = Set(sheet.columnWidths.filter { $0.value <= 0 }.map(\.key))
        guard !hiddenRows.isEmpty || !hiddenCols.isEmpty else { return 0 }
        var removed = 0
        for row in hiddenRows where sheet.rowHeights.removeValue(forKey: row) != nil {
            removed += 1
        }
        for col in hiddenCols where sheet.columnWidths.removeValue(forKey: col) != nil {
            removed += 1
        }
        for addr in Array(sheet.cells.keys)
        where hiddenRows.contains(addr.row) || hiddenCols.contains(addr.column) {
            sheet.cells.removeValue(forKey: addr)
            sheet.comments.removeValue(forKey: addr)
            removed += 1
        }
        return removed
    }

    private static func isExternalLink(_ target: String) -> Bool {
        let lower = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
            || lower.hasPrefix("mailto:") || lower.hasPrefix("file://")
    }
}

private enum SemanticDiffer {
    static func diffDocuments(lhs: OfficeDocument, rhs: OfficeDocument) -> [DocumentDiff.Entry] {
        switch (lhs, rhs) {
        case let (.word(lhsDoc), .word(rhsDoc)):
            return diffMetadata(lhsDoc.properties, rhsDoc.properties) + diffWord(lhsDoc, rhsDoc)
        case let (.spreadsheet(lhsBook), .spreadsheet(rhsBook)):
            return diffMetadata(lhsBook.properties, rhsBook.properties)
                + diffWorkbook(lhsBook, rhsBook)
        case let (.presentation(lhsPres), .presentation(rhsPres)):
            return diffMetadata(lhsPres.properties, rhsPres.properties)
                + diffPresentation(lhsPres, rhsPres)
        default:
            return [DocumentDiff.Entry(
                location: "document.format",
                kind: .modified,
                before: formatLabel(lhs),
                after: formatLabel(rhs)
            )]
        }
    }

    private static func formatLabel(_ doc: OfficeDocument) -> String {
        switch doc {
        case .word: return OfficeFormat.docx.rawValue
        case .spreadsheet: return OfficeFormat.xlsx.rawValue
        case .presentation: return OfficeFormat.pptx.rawValue
        }
    }

    private static func recordChange(
        into entries: inout [DocumentDiff.Entry],
        location: String,
        before: String?,
        after: String?
    ) {
        guard before != after else { return }
        let kind: DocumentDiff.ChangeKind = before == nil ? .added : (after == nil ? .removed : .modified)
        entries.append(DocumentDiff.Entry(location: location, kind: kind, before: before, after: after))
    }

    private static func diffMetadata(
        _ lhs: DocumentProperties,
        _ rhs: DocumentProperties
    ) -> [DocumentDiff.Entry] {
        let lhsMap = Dictionary(uniqueKeysWithValues: MetadataReflection.entries(from: lhs))
        let rhsEntries = MetadataReflection.entries(from: rhs)
        var entries: [DocumentDiff.Entry] = []
        for (key, rhsVal) in rhsEntries {
            recordChange(into: &entries, location: "metadata.\(key)", before: lhsMap[key] ?? nil, after: rhsVal)
        }
        return entries
    }

    private static func diffWord(_ lhs: WordDocument, _ rhs: WordDocument) -> [DocumentDiff.Entry] {
        var entries: [DocumentDiff.Entry] = []
        diffBlockList(lhs.blocks, rhs.blocks, prefix: "block", into: &entries)
        let secTotal = max(lhs.additionalSections.count, rhs.additionalSections.count)
        for idx in 0..<secTotal {
            let lhsBlocks = idx < lhs.additionalSections.count ? lhs.additionalSections[idx].blocks : []
            let rhsBlocks = idx < rhs.additionalSections.count ? rhs.additionalSections[idx].blocks : []
            diffBlockList(lhsBlocks, rhsBlocks, prefix: "section[\(idx)].block", into: &entries)
        }
        return entries
    }

    private static func diffBlockList(
        _ lhs: [WordBlock],
        _ rhs: [WordBlock],
        prefix: String,
        into entries: inout [DocumentDiff.Entry]
    ) {
        for idx in 0..<max(lhs.count, rhs.count) {
            let lhsText = idx < lhs.count ? describeWordBlock(lhs[idx]) : nil
            let rhsText = idx < rhs.count ? describeWordBlock(rhs[idx]) : nil
            recordChange(into: &entries, location: "\(prefix)[\(idx)]", before: lhsText, after: rhsText)
        }
    }

    private static func describeWordBlock(_ block: WordBlock) -> String {
        switch block {
        case .paragraph(let para):
            return "paragraph:\(para.plainText)"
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
            return "preserved:\(node.plainText)"
        }
    }

    private static func diffWorkbook(_ lhs: Workbook, _ rhs: Workbook) -> [DocumentDiff.Entry] {
        var entries: [DocumentDiff.Entry] = []
        for name in Set(lhs.definedNames.keys).union(rhs.definedNames.keys).sorted() {
            recordChange(
                into: &entries,
                location: "definedName.\(name)",
                before: lhs.definedNames[name],
                after: rhs.definedNames[name]
            )
        }
        let lhsByName = Dictionary(lhs.sheets.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let rhsByName = Dictionary(rhs.sheets.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let orderedNames = lhs.sheets.map(\.name)
            + rhs.sheets.map(\.name).filter { lhsByName[$0] == nil }
        for name in orderedNames {
            switch (lhsByName[name], rhsByName[name]) {
            case let (lhsSheet?, rhsSheet?):
                diffWorksheet(lhsSheet, rhsSheet, into: &entries)
            case (let lhsSheet?, nil):
                recordChange(into: &entries, location: "sheet.\(name)", before: "\(lhsSheet.cells.count) cells", after: nil)
            case (nil, let rhsSheet?):
                recordChange(into: &entries, location: "sheet.\(name)", before: nil, after: "\(rhsSheet.cells.count) cells")
            case (nil, nil):
                break
            }
        }
        return entries
    }

    private static func diffWorksheet(
        _ lhs: Worksheet,
        _ rhs: Worksheet,
        into entries: inout [DocumentDiff.Entry]
    ) {
        let addresses = Set(lhs.cells.keys).union(rhs.cells.keys).sorted {
            $0.row != $1.row ? $0.row < $1.row : $0.column < $1.column
        }
        for addr in addresses {
            recordChange(
                into: &entries,
                location: "\(lhs.name)!\(addr.description)",
                before: lhs.cells[addr].flatMap(describeCell),
                after: rhs.cells[addr].flatMap(describeCell)
            )
        }
    }

    private static func describeCell(_ cell: Cell) -> String? {
        let mirror = Mirror(reflecting: cell.value)
        let valStr: String?
        if let child = mirror.children.first {
            valStr = String(describing: child.value)
        } else {
            let label = String(describing: cell.value)
            valStr = label == "empty" || label == "blank" ? nil : label
        }
        let formula = cell.formula.flatMap { $0.isEmpty ? nil : "=\($0)" }
        switch (formula, valStr) {
        case let (form?, val?): return "\(form) (\(val))"
        case let (form?, nil): return form
        case let (nil, val?): return val
        case (nil, nil): return nil
        }
    }

    private static func diffPresentation(
        _ lhs: Presentation,
        _ rhs: Presentation
    ) -> [DocumentDiff.Entry] {
        var entries: [DocumentDiff.Entry] = []
        for idx in 0..<max(lhs.slides.count, rhs.slides.count) {
            let loc = "slide[\(idx + 1)]"
            guard idx < lhs.slides.count else {
                recordChange(into: &entries, location: loc, before: nil, after: describeSlide(rhs.slides[idx]))
                continue
            }
            guard idx < rhs.slides.count else {
                recordChange(into: &entries, location: loc, before: describeSlide(lhs.slides[idx]), after: nil)
                continue
            }
            diffSingleSlide(lhs.slides[idx], rhs.slides[idx], loc: loc, into: &entries)
        }
        return entries
    }

    private static func diffSingleSlide(
        _ lhs: Slide,
        _ rhs: Slide,
        loc: String,
        into entries: inout [DocumentDiff.Entry]
    ) {
        recordChange(into: &entries, location: "\(loc).title", before: nonEmpty(lhs.title), after: nonEmpty(rhs.title))
        recordChange(into: &entries, location: "\(loc).subtitle", before: nonEmpty(lhs.subtitle), after: nonEmpty(rhs.subtitle))
        for idx in 0..<max(lhs.elements.count, rhs.elements.count) {
            let lhsElem = idx < lhs.elements.count ? extractMirrorText(lhs.elements[idx]) : nil
            let rhsElem = idx < rhs.elements.count ? extractMirrorText(rhs.elements[idx]) : nil
            recordChange(into: &entries, location: "\(loc).element[\(idx)]", before: lhsElem, after: rhsElem)
        }
        let lhsNotes = lhs.notes.flatMap { nonEmpty(extractMirrorText($0)) }
        let rhsNotes = rhs.notes.flatMap { nonEmpty(extractMirrorText($0)) }
        recordChange(into: &entries, location: "\(loc).notes", before: lhsNotes, after: rhsNotes)
    }

    private static func describeSlide(_ slide: Slide) -> String {
        [slide.title, slide.subtitle, slide.notes.map(extractMirrorText)].compactMap(nonEmpty).joined(separator: " | ")
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    private static func extractMirrorText(_ subject: Any) -> String {
        var pieces: [String] = []
        collectStrings(from: subject, label: nil, into: &pieces)
        return pieces.isEmpty ? String(describing: subject) : pieces.joined(separator: " ")
    }

    private static func collectStrings(from value: Any, label: String?, into pieces: inout [String]) {
        if let opt = value as? OptionalProtocol {
            if let unwrapped = opt.unwrappedValue { collectStrings(from: unwrapped, label: label, into: &pieces) }
            return
        }
        if let str = value as? String {
            if ["text", "plainText", "title"].contains(label ?? "text"), !str.isEmpty {
                pieces.append(str)
            }
            return
        }
        for child in Mirror(reflecting: value).children {
            collectStrings(from: child.value, label: child.label, into: &pieces)
        }
    }
}

private struct SignatureReference {
    let uri: String
    let algorithm: String
    let digestBase64: String
}

private enum SignatureReferenceExtractor {
    static func extract(from root: XMLElement) -> [SignatureReference] {
        var out: [SignatureReference] = []
        visit(root, into: &out)
        return out
    }

    private static func visit(_ element: XMLElement, into out: inout [SignatureReference]) {
        if localTag(element.name) == "Reference",
           let uri = attributeValue(element, local: "URI"),
           !uri.isEmpty,
           !uri.hasPrefix("#") {
            var algorithm = ""
            var digestBase64 = ""
            for child in element.elementChildren {
                let tag = localTag(child.name)
                if tag == "DigestMethod" {
                    algorithm = attributeValue(child, local: "Algorithm") ?? ""
                } else if tag == "DigestValue" {
                    digestBase64 = plainText(of: child)
                }
            }
            out.append(SignatureReference(uri: uri, algorithm: algorithm, digestBase64: digestBase64))
            return
        }
        for child in element.elementChildren {
            visit(child, into: &out)
        }
    }

    private static func attributeValue(_ element: XMLElement, local: String) -> String? {
        if let direct = element[attribute: local] { return direct }
        for attr in element.attributes where localTag(attr.name) == local { return attr.value }
        return nil
    }

    private static func plainText(of element: XMLElement) -> String {
        var result = ""
        for node in element.children {
            if case .text(let str) = node { result.append(str) }
        }
        return result
    }

    private static func localTag(_ name: String) -> String {
        guard let idx = name.lastIndex(of: ":") else { return name }
        return String(name[name.index(after: idx)...])
    }
}

private enum PackageInspector {
    static func inspect(data: Data, limits: SecurityLimits) throws(OfficeError) -> PackageInspectionReport {
        if CFBContainer.hasCFBSignature(data) {
            return PackageInspectionReport(
                isCFBContainer: true,
                isEncryptedOOXML: OOXMLCrypto.isEncryptedOOXML(data, limits: limits),
                partCount: 0,
                parts: [],
                externalTargets: [],
                hasVBAMacros: false,
                hasActiveXOrOLE: false,
                hasCustomXML: false,
                digitalSignatureParts: [],
                verifiedSignatureDigests: 0,
                failedSignatureDigests: 0
            )
        }
        let package = try OPCPackage(data: data, limits: limits)
        let parts = package.partPaths.sorted()
        let sigParts = parts.filter { isSignatureXML($0) }
        let (verified, failed) = try verifySignatures(sigParts, in: package, limits: limits)
        return PackageInspectionReport(
            isCFBContainer: false,
            isEncryptedOOXML: false,
            partCount: parts.count,
            parts: parts,
            externalTargets: collectExternalTargets(from: package, parts: parts),
            hasVBAMacros: parts.contains { hasMacroIndicator($0, in: package) },
            hasActiveXOrOLE: parts.contains { hasActiveXOrOLEIndicator($0, in: package) },
            hasCustomXML: parts.contains { hasCustomXMLIndicator($0, in: package) },
            digitalSignatureParts: sigParts,
            verifiedSignatureDigests: verified,
            failedSignatureDigests: failed
        )
    }

    private static func trimSlash(_ path: String) -> String {
        path.hasPrefix("/") ? String(path.dropFirst()) : path
    }

    private static func isSignatureXML(_ part: String) -> Bool {
        let lower = trimSlash(part).lowercased()
        return lower.hasPrefix("_xmlsignatures/") && lower.hasSuffix(".xml")
    }

    private static func hasMacroIndicator(_ part: String, in package: OPCPackage) -> Bool {
        let lower = trimSlash(part).lowercased()
        let ctype = package.contentType(forPart: part)?.lowercased() ?? ""
        return lower.contains("vbaproject") || lower.contains("macrosheets/") || ctype.contains("vbaproject")
    }

    private static func hasActiveXOrOLEIndicator(_ part: String, in package: OPCPackage) -> Bool {
        let lower = trimSlash(part).lowercased()
        let ctype = package.contentType(forPart: part)?.lowercased() ?? ""
        return lower.contains("activex/") || lower.contains("embeddings/")
            || lower.contains("oleobject") || ctype.contains("activex") || ctype.contains("oleobject")
    }

    private static func hasCustomXMLIndicator(_ part: String, in package: OPCPackage) -> Bool {
        let lower = trimSlash(part).lowercased()
        let ctype = package.contentType(forPart: part)?.lowercased() ?? ""
        return lower.hasPrefix("customxml/") || lower.contains("/customxml/") || ctype.contains("customxml")
    }

    private static func collectExternalTargets(from package: OPCPackage, parts: [String]) -> [String] {
        var targets = Set<String>()
        for rel in package.relationships(for: "/") where rel.isExternal { targets.insert(rel.target) }
        for part in parts {
            for rel in package.relationships(for: part) where rel.isExternal { targets.insert(rel.target) }
        }
        return targets.sorted()
    }

    private static func verifySignatures(
        _ sigParts: [String],
        in package: OPCPackage,
        limits: SecurityLimits
    ) throws(OfficeError) -> (verified: Int, failed: Int) {
        var verified = 0
        var failed = 0
        for sigPart in sigParts {
            guard let sigData = try loadPart(sigPart, from: package, limits: limits) else { continue }
            guard let xmlDoc = try? XMLTreeParser.parse(sigData, partName: sigPart, limits: limits) else {
                failed += 1
                continue
            }
            for ref in SignatureReferenceExtractor.extract(from: xmlDoc.root) {
                if try verifyReference(ref, in: package, limits: limits) { verified += 1 } else { failed += 1 }
            }
        }
        return (verified, failed)
    }

    private static func verifyReference(
        _ ref: SignatureReference,
        in package: OPCPackage,
        limits: SecurityLimits
    ) throws(OfficeError) -> Bool {
        let rawTarget = ref.uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ref.uri
        let decodedTarget = rawTarget.removingPercentEncoding ?? rawTarget
        guard let expected = Data(base64Encoded: ref.digestBase64, options: .ignoreUnknownCharacters),
              let partBytes = try loadPart(decodedTarget, from: package, limits: limits) else { return false }
        let expectedBytes = Array(expected)
        if computeDigest(partBytes, algorithm: ref.algorithm) == expectedBytes { return true }
        let lowerPath = decodedTarget.lowercased()
        let isXML = lowerPath.hasSuffix(".xml") || lowerPath.hasSuffix(".rels")
        if isXML,
           let c14nBytes = canonicalizeXML(partBytes),
           computeDigest(c14nBytes, algorithm: ref.algorithm) == expectedBytes { return true }
        return false
    }

    private static func loadPart(
        _ path: String,
        from package: OPCPackage,
        limits: SecurityLimits
    ) throws(OfficeError) -> Data? {
        if let direct = try package.partData(path, limits: limits) { return direct }
        let alt = path.hasPrefix("/") ? String(path.dropFirst()) : "/\(path)"
        return try package.partData(alt, limits: limits)
    }

    private static func computeDigest(_ data: Data, algorithm: String) -> [UInt8]? {
        let lower = algorithm.lowercased()
        if lower.contains("sha256") || lower.contains("sha-256") { return OfficeCryptoPrimitives.hash(.sha256, data) }
        if lower.contains("sha512") || lower.contains("sha-512") { return OfficeCryptoPrimitives.hash(.sha512, data) }
        if lower.contains("sha1") || lower.contains("sha-1") { return OfficeCryptoPrimitives.hash(.sha1, data) }
        return nil
    }

    private static func canonicalizeXML(_ data: Data) -> Data? {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<?xml"), let endDecl = text.range(of: "?>") {
            text = String(text[endDecl.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return Data(text.utf8)
    }
}
