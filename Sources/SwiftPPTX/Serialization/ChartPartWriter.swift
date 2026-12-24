import SwiftOfficeCore
import SwiftOfficeRender

extension PackageSerializer {
    /// How many places show each chart part of the source. A part that only one shows can be changed where it is.
    static func countChartUses(in presentation: Presentation) -> [String: Int] {
        guard let store = presentation.preservedStore else { return [:] }
        var uses: [String: Int] = [:]
        func count(_ elements: [PageElement], of slide: String) {
            for element in elements {
                switch element {
                case .chart(let chart): if let path = chart.source?.path { uses[path, default: 0] += 1 }
                case .group(let group): count(group.elements, of: slide)
                case .preserved(let preserved): count(preserved.relationships.map {
                    OPCRelationship(id: $0.oldId, type: $0.type, target: $0.target, isExternal: $0.isExternal)
                }, of: slide)
                default: break
                }
            }
        }
        func count(_ relationships: [OPCRelationship], of part: String) {
            for relationship in relationships where !relationship.isExternal && relationship.type.hasSuffix("/chart") {
                uses[OPCPackage.resolveTarget(relationship.target, relativeTo: part), default: 0] += 1
            }
        }
        for slide in presentation.slides { count(slide.elements, of: slide.sourcePartPath ?? "/ppt/slides/slide1.xml") }
        for (part, relationships) in store.preservedRelationshipsByPart { count(relationships, of: part) }
        return uses
    }

    /// Whether the part of the source is in this package, and not another one with its name.
    private func isAtHome(_ source: ChartSource) -> Bool {
        guard let store = presentation.preservedStore, package.hasPart(source.path) else { return false }
        return store.partData(source.path) == source.package.partData(source.originalPath)
    }

    /// The part for a chart, with its workbook. An opened chart keeps everything that did not change.
    mutating func writeChartPart(_ element: ChartElement) throws(OfficeError) -> String {
        if let source = element.source, isAtHome(source), isBaseline || chartUses[source.path] == 1 {
            if !isBaseline {
                try package.updateChart(
                    source, to: element.chart, at: source.path, language: defaultLanguage, limits: options.limits
                )
            }
            return source.path
        }
        let path = "/" + allocateAvailablePartPath(directory: "ppt/charts", prefix: "chart", ext: "xml", counter: &nextChartIndex)
        if let source = element.source {
            try package.copyChart(source, to: path, limits: options.limits)
            try package.updateChart(source, to: element.chart, at: path, language: defaultLanguage, limits: options.limits)
            return path
        }
        let workbookPath = allocateAvailablePartPath(
            directory: "ppt/embeddings", prefix: "Microsoft_Excel_Worksheet", ext: "xlsx", counter: &nextWorkbookIndex
        )
        let workbook = try DrawingMLChartWorkbookCodec.buildWorkbookData(
            for: element.chart, isReproducible: options.isReproducible, limits: options.limits
        )
        package.setBinaryPart(workbookPath, defaultExtensionType: (ext: "xlsx", mime: OPCContentTypes.xlsx), data: workbook)
        let workbookID = package.addRelationship(
            from: path, type: OPCRelationshipTypes.package,
            target: OPCPackage.relativeTarget(to: workbookPath, from: path), preferredId: "rId1"
        )
        let document = DrawingMLChartWriter.buildChartDocument(
            for: element.chart, workbookRelId: workbookID, defaultLanguage: defaultLanguage
        )
        try package.setXMLPart(path, contentType: OPCContentTypes.chart, document: document)
        return path
    }
}
