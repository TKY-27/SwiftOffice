import struct Foundation.Data
import struct Foundation.URL
import struct Foundation.UUID
import SwiftOfficeCore

/// The part that an opened chart was read from. The model holds only some of what is in there.
package struct ChartSource: Sendable {
    /// The same for all copies of the chart in memory.
    package let id = UUID()
    /// Where the part is in the document that holds the chart now.
    package var path: String
    /// Shares its storage with the document.
    package let package: OPCPackage
    package let originalPath: String
    package let chart: OfficeChart

    package init(path: String, package: OPCPackage, chart: OfficeChart) {
        self.path = path
        originalPath = path
        self.package = package
        self.chart = chart
    }

    package var workbookPath: String? {
        package.relationships(for: originalPath).first { !$0.isExternal && $0.type.hasSuffix("/package") }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: originalPath) }
    }

    /// Why the data cannot be reached, if it is not in a workbook inside the document.
    private var missingWorkbook: ChartWorkbookProblem? {
        if workbookPath != nil { return ChartWorkbookProblem("the file does not contain it.") }
        guard let root = try? package.xmlPart(originalPath)?.root,
              let id = root.firstChild(localName: "externalData")?.attribute(localName: "id"),
              let relationship = package.relationships(for: originalPath).first(where: { $0.id == id }) else { return nil }
        return ChartWorkbookProblem(relationship.isExternal ? "it is another file." : "it is not an .xlsx file.")
    }

    package struct Edit {
        package let root: XMLElement
        /// `nil` when the workbook stays as it is.
        package let workbook: Data?
        /// Why the workbook could not follow the change.
        package let problem: String?
    }

    /// The source with the differences between the chart as read and `chart`.
    ///
    /// `root` and `workbook` are the parts as they are now, because two charts can share a workbook.
    package func edit(
        to chart: OfficeChart, root: XMLElement, workbook: Data?, language: String, limits: SecurityLimits
    ) -> Edit {
        var problem = workbook == nil ? missingWorkbook : nil
        if let workbook {
            do {
                var patch = ChartPatch(root, from: self.chart, to: chart, language: language)
                patch.workbook = try ChartWorkbookEditor(workbook, limits: limits)
                try patch.apply()
                return Edit(root: patch.root, workbook: try patch.workbook?.save(), problem: nil)
            } catch {
                problem = error
            }
        }
        var patch = ChartPatch(root, from: self.chart, to: chart, language: language)
        // Without a workbook there is nothing to refuse.
        try? patch.apply()
        return Edit(root: patch.root, workbook: nil, problem: patch.changesData ? problem?.reason : nil)
    }

    package static func warning(_ reason: String, program: String) -> String {
        "The workbook of the chart keeps its old data: \(reason) The chart shows the new data until someone edits it in \(program)."
    }

    /// Why the workbook would not follow a change to `chart`, for a warning before saving.
    package func workbookProblem(for chart: OfficeChart, limits: SecurityLimits) -> String? {
        guard chart != self.chart, let root = try? package.xmlPart(originalPath, limits: limits)?.root else { return nil }
        let workbook = workbookPath.flatMap { try? package.partData($0, limits: limits) }
        return edit(to: chart, root: root, workbook: workbook, language: "en-US", limits: limits).problem
    }
}

extension OfficeChart {
    /// A chart part with its data in place of references to cells.
    package var literalPart: XMLElement {
        ChartPatch.literals(in: DrawingMLChartWriter.buildChartDocument(for: self, workbookRelId: nil).root)
    }

    /// The part of a chart on a worksheet with the differences to `old`. Data that is the same stays linked to its cells,
    /// and changed data becomes part of the chart.
    package func literalEdit(of root: XMLElement, from old: OfficeChart) -> XMLElement {
        var patch = ChartPatch(root, from: old, to: self, language: "en-US")
        patch.writesLiterals = true
        // Only a workbook can refuse a change, and there is none.
        try? patch.apply()
        return patch.root
    }
}

extension OPCPackage {
    /// Writes a changed chart into its part and into the workbook beside it.
    package mutating func updateChart(
        _ source: ChartSource, to chart: OfficeChart, at path: String, language: String = "en-US", limits: SecurityLimits
    ) throws(OfficeError) {
        guard chart != source.chart, let root = try xmlPart(path, limits: limits)?.root else { return }
        var workbookPath = relationships(for: path).first { !$0.isExternal && $0.type.hasSuffix("/package") }
            .map { Self.resolveTarget($0.target, relativeTo: path) }
        let workbook = try workbookPath.flatMap { path throws(OfficeError) in try partData(path, limits: limits) }
        let edit = source.edit(to: chart, root: root, workbook: workbook, language: language, limits: limits)
        try setXMLPart(path, contentType: nil, document: XMLDocument(root: edit.root))
        guard let data = edit.workbook, let shared = workbookPath else { return }
        // Another chart that shows the same workbook keeps it as it is.
        if hasRelationship(to: shared, exceptFrom: path) {
            let own = freePath(like: shared, excluding: [])
            overrideContentTypes[own] = overrideContentTypes[shared]
            relationshipsByPart[Self.normalizePartPath(path)] = relationships(for: path).map { relationship in
                var copy = relationship
                if !copy.isExternal, Self.resolveTarget(copy.target, relativeTo: path) == shared {
                    copy.target = Self.relativeTarget(to: own, from: path)
                }
                return copy
            }
            workbookPath = own
        }
        setBinaryPart(workbookPath ?? shared, data: data)
    }

    private func hasRelationship(to target: String, exceptFrom part: String) -> Bool {
        relationshipsByPart.contains { source, relationships in
            Self.canonicalKey(Self.normalizePartPath(source)) != Self.canonicalKey(Self.normalizePartPath(part))
                && relationships.contains { !$0.isExternal && Self.resolveTarget($0.target, relativeTo: source) == target }
        }
    }

    /// Copies a chart with its workbook, style and pictures into a part of its own.
    package mutating func copyChart(_ source: ChartSource, to path: String, limits: SecurityLimits) throws(OfficeError) {
        var paths = [source.originalPath: Self.normalizePartPath(path)]
        var queue = [source.originalPath]
        while let current = queue.popLast() {
            guard let data = try source.package.partData(current, limits: limits), let target = paths[current] else { continue }
            let ending = URL(fileURLWithPath: current).pathExtension.lowercased()
            setBinaryPart(target, contentType: source.package.overrideContentTypes[current], data: data)
            if defaultContentTypes[ending] == nil { defaultContentTypes[ending] = source.package.defaultContentTypes[ending] }
            var relationships: [OPCRelationship] = []
            var lost = Set<String>()
            for var relationship in source.package.relationships(for: current) {
                if relationship.isExternal {
                    guard let safe = LinkSafety.exportAddress(relationship.target) else {
                        lost.insert(relationship.id)
                        continue
                    }
                    relationship.target = safe
                } else {
                    let old = Self.resolveTarget(relationship.target, relativeTo: current)
                    guard source.package.hasPart(old) else { continue }
                    if paths[old] == nil {
                        paths[old] = freePath(like: old, excluding: Set(paths.values))
                        queue.append(old)
                    }
                    relationship.target = Self.relativeTarget(to: paths[old] ?? old, from: target)
                }
                relationships.append(relationship)
            }
            relationshipsByPart[target] = relationships
            try removeExternalData(from: target, linkedBy: lost, limits: limits)
        }
    }

    /// A chart that names a relationship that is gone makes PowerPoint repair the file.
    package mutating func removeExternalData(from chart: String, linkedBy lost: Set<String>, limits: SecurityLimits) throws(OfficeError) {
        guard !lost.isEmpty, var document = try xmlPart(chart, limits: limits),
              let id = document.root.firstChild(localName: "externalData")?.attribute(localName: "id"), lost.contains(id) else { return }
        document.root.children.removeAll {
            guard case .element(let element) = $0 else { return false }
            return element.localName == "externalData"
        }
        try setXMLPart(chart, contentType: nil, document: document)
    }

    /// `/ppt/media/image7.png` for `/ppt/media/image1.png` when that and those between are taken.
    private func freePath(like path: String, excluding used: Set<String>) -> String {
        let url = URL(fileURLWithPath: path)
        let ending = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        var stem = url.deletingPathExtension().path
        while stem.last?.isNumber == true { stem.removeLast() }
        var number = 1
        while hasPart("\(stem)\(number)\(ending)") || used.contains("\(stem)\(number)\(ending)") { number += 1 }
        return "\(stem)\(number)\(ending)"
    }
}

extension XMLElement {
    /// Replaces the paragraphs of a text body. Each line takes the properties of the paragraph and the first run that
    /// it replaces.
    package mutating func replaceParagraphs(with text: String) {
        let paragraphs = children(localName: "p")
        let prefix = paragraphs.first.map { $0.prefix.map { $0 + ":" } ?? "" } ?? "a:"
        children.removeAll { if case .element(let node) = $0 { node.localName == "p" } else { false } }
        for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let old = paragraphs.isEmpty ? nil : paragraphs[min(number, paragraphs.count - 1)]
            let look = old?.firstChild(localName: "r")?.firstChild(localName: "rPr")
            let words = Self(prefix + "t", text: String(line))
            let run = line.isEmpty ? nil : Self(prefix + "r", [], elements: [look, words].compactMap { $0 })
            append(Self(prefix + "p", [], elements: [
                old?.firstChild(localName: "pPr"), run, old?.firstChild(localName: "endParaRPr")
            ].compactMap { $0 }))
        }
    }
}
