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
                case .chart(let chart): if let path = chart.source?.path { uses[OPCPackage.canonicalKey(path), default: 0] += 1 }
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
                uses[OPCPackage.canonicalKey(OPCPackage.resolveTarget(relationship.target, relativeTo: part)), default: 0] += 1
            }
        }
        for slide in presentation.slides { count(slide.elements, of: slide.sourcePartPath ?? "/ppt/slides/slide1.xml") }
        for (part, relationships) in store.preservedRelationshipsByPart { count(relationships, of: part) }
        return uses
    }

    /// Whether the part of the source is in this package, and not another one with its name.
    private func isAtHome(_ source: ChartSource) -> Bool {
        guard let store = presentation.preservedStore, package.hasPart(source.path) else { return false }
        return store.partsMatching(source.originalPath, of: PreservedPackageStore(sourcePackage: source.package), from: source.path) != nil
    }

    /// The part for a chart, with its workbook. An opened chart keeps everything that did not change.
    mutating func writeChartPart(_ element: ChartElement) throws(OfficeError) -> String {
        if let source = element.source, isAtHome(source), isBaseline || chartUses[OPCPackage.canonicalKey(source.path)] == 1 {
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

extension PreservedPackageStore {
    /// The keys of the parts of `other` from `path` on with those of this store, if it has the same at `place`. Two files can have
    /// an equal chart with different workbooks, so everything that the relationships reach counts.
    func partsMatching(_ path: String, of other: Self, from place: String) -> [String: String]? {
        var pending = [(place, path)]
        // Each part has one partner. Without that, two pictures could stand for one.
        var seen: [String: String] = [:], partners: [String: String] = [:]
        while let (here, there) = pending.popLast() {
            let (place, path) = (OPCPackage.canonicalKey(here), OPCPackage.canonicalKey(there))
            if seen[path] != nil || partners[place] != nil {
                guard seen[path] == place, partners[place] == path else { return nil }
                continue
            }
            seen[path] = place
            partners[place] = path
            guard contentType(for: here) == other.contentType(for: there) else { return nil }
            if entryPayload(for: here) != other.entryPayload(for: there) {
                guard let bytes = partData(here), bytes == other.partData(there) else { return nil }
            }
            let own = relationships(for: here), read = other.relationships(for: there)
            guard own.count == read.count else { return nil }
            for (own, read) in zip(own, read) {
                guard own.id == read.id, own.type == read.type, own.isExternal == read.isExternal else { return nil }
                if own.isExternal {
                    guard own.target == read.target else { return nil }
                } else {
                    pending.append((
                        OPCPackage.resolveTarget(own.target, relativeTo: here), OPCPackage.resolveTarget(read.target, relativeTo: there)
                    ))
                }
            }
        }
        return seen
    }
}

extension [PageElement] {
    /// Stricter than `==`, which does not see that an equal chart was read from another file and has other data behind it.
    func isAsRead(_ read: Self) -> Bool {
        self == read && zip(self, read).allSatisfy { $0.hasSameCharts(as: $1) }
    }
}

extension PageElement {
    func isAsRead(_ read: Self) -> Bool { self == read && hasSameCharts(as: read) }

    /// A chart without a source is one that the caller made. If it is equal, the original stands for it.
    fileprivate func hasSameCharts(as other: Self) -> Bool {
        switch (self, other) {
        case (.chart(let lhs), .chart(let rhs)): lhs.source == nil || lhs.source?.id == rhs.source?.id
        case (.group(let lhs), .group(let rhs)): zip(lhs.elements, rhs.elements).allSatisfy { $0.hasSameCharts(as: $1) }
        default: true
        }
    }
}
