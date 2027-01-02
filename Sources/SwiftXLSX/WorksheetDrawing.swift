import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

struct PreservedPartRelationship: Sendable, Equatable {
    let oldId: String
    let type: String
    var part: String?
    private var suffix: String
    let isExternal: Bool

    init(_ link: OPCRelationship, from source: String) {
        oldId = link.id
        type = OPCPackage.transitionalAddress(link.type)
        isExternal = link.isExternal
        // A fragment alone targets the drawing itself, even if the writer moves it.
        if link.isExternal || link.target.hasPrefix("#") {
            part = nil
            suffix = link.target
        } else {
            part = OPCPackage.resolveTarget(link.target, relativeTo: source)
            suffix = String(link.target.drop(while: { $0 != "#" }))
        }
    }

    mutating func renameLink(_ changes: SheetRenames) {
        if !isExternal, type.hasSuffix("/hyperlink"), suffix.hasPrefix("#") { suffix = changes.formula(suffix) }
    }

    func target(from source: String) -> String {
        guard let part else { return suffix }
        return OPCPackage.relativeTarget(to: part, from: source) + suffix
    }
}

/// A shape, group, SmartArt or other drawing that the model does not show. `element` declares all its namespaces.
struct PreservedDrawingAnchor: Sendable, Equatable {
    var element: SwiftOfficeCore.XMLElement
    var relationships: [PreservedPartRelationship]

    /// Whether this is what Excel keeps beside a form control or an embedded object. A copy of a sheet does not have those.
    var belongsToControl: Bool {
        func hasLink(_ element: SwiftOfficeCore.XMLElement) -> Bool {
            element.localName == "compatExt" || element.elementChildren.contains(where: hasLink)
        }
        return hasLink(element)
    }
}

/// A picture or chart on a worksheet. It starts in the cell `from` and either has a `size` or ends in the cell `to`.
public struct WorksheetDrawing: Sendable, Hashable, Codable {
    /// Content rendered by the worksheet drawing.
    public enum Content: Sendable, Hashable, Codable {
        case picture(ImageAsset)
        case chart(OfficeChart)
    }

    public let from: CellAddress
    /// Distance from the top-left corner of the cell `from`.
    public let fromOffset: OfficePoint
    /// The cell in which the drawing ends, so that it grows with the cells. `nil` when it has a fixed `size`.
    public let to: CellAddress?
    /// Distance from the top-left corner of the cell `to`.
    public let toOffset: OfficePoint
    /// `nil` when the drawing ends in the cell `to`.
    public let size: OfficeSize?
    public let name: String?
    public let altText: String?
    public let crop: ImageCrop
    /// A linked chart reads available cells on import, falling back to its cache. Rendering reads the cells again.
    /// For a chart added from a range the series are resolved when saving or drawing. Edit the source cells
    /// to keep the links. Assigning new values to an imported chart stores them as literals. LibreOffice Calc
    /// can omit a named series with literal values.
    public var content: Content {
        didSet {
            guard oldValue != content else { return }
            if case .chart(let old) = oldValue, case .chart(let new) = content, let xml = chartXML {
                chartXML = new.literalEdit(of: xml, from: old)
            } else {
                if case .chart(let chart) = content, chart.series.isEmpty, chartSource != nil { return }
                chartSource = nil
                chartPath = nil
                chartXML = nil
                isAuthored = true
            }
        }
    }
    var nonVisualProperties: PreservedDrawingAnchor?
    var compressionState: String?
    var chartSource: WorksheetChartSource?
    var chartPath: String?
    var chartXML: SwiftOfficeCore.XMLElement?
    var isAuthored: Bool = false
    var isAbsoluteAnchor: Bool = false

    package init(
        from: CellAddress,
        fromOffset: OfficePoint = .zero,
        to: CellAddress? = nil,
        toOffset: OfficePoint = .zero,
        size: OfficeSize? = nil,
        name: String? = nil,
        altText: String? = nil,
        crop: ImageCrop = .none,
        content: Content,
        chartXML: SwiftOfficeCore.XMLElement? = nil,
        chartPath: String? = nil,
        isAuthored: Bool = false,
        isAbsoluteAnchor: Bool = false
    ) {
        self.from = from
        self.fromOffset = fromOffset
        self.to = to
        self.toOffset = toOffset
        self.size = size
        self.name = name
        self.altText = altText
        self.crop = crop
        self.content = content
        self.chartXML = chartXML
        self.chartPath = chartPath
        self.isAuthored = isAuthored
        self.isAbsoluteAnchor = isAbsoluteAnchor
    }

    enum CodingKeys: CodingKey {
        case from, fromOffset, to, toOffset, size, name, altText, crop, content, chartSource
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.samePlacement(as: rhs) && lhs.content == rhs.content && lhs.chartSource == rhs.chartSource
    }

    func samePlacement(as rhs: Self) -> Bool {
        from == rhs.from && fromOffset == rhs.fromOffset && to == rhs.to && toOffset == rhs.toOffset
            && size == rhs.size && name == rhs.name && altText == rhs.altText && crop == rhs.crop
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(from)
        hasher.combine(fromOffset)
        hasher.combine(to)
        hasher.combine(toOffset)
        hasher.combine(size)
        hasher.combine(name)
        hasher.combine(altText)
        hasher.combine(crop)
        hasher.combine(content)
        hasher.combine(chartSource)
    }
}

extension Worksheet {
    mutating func readDrawings(id: String, package: OPCPackage, references: WorksheetReferences,
                               limits: SecurityLimits, remaining: inout Int) throws {
        guard let sourcePath, let drawing = package.relationships(for: sourcePath).first(where: {
            $0.id == id && $0.type.hasSuffix("/drawing")
        }) else { throw OfficeError.invalidWorkbook("Missing worksheet drawing") }
        let path = try SpreadsheetXML.path(drawing, from: sourcePath)
        let root = try SpreadsheetXML.part(package, path, limits)
        let links = Dictionary(package.relationships(for: path).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func resource(_ id: String, kind: String) throws -> (String, Data) {
            guard let rel = links[id], rel.type.hasSuffix("/" + kind) else {
                throw OfficeError.invalidWorkbook("Invalid drawing relationship \(id)")
            }
            let part = try SpreadsheetXML.path(rel, from: path)
            guard let bytes = package.partData(part) else { throw OfficeError.missingPart(part) }
            guard bytes.count <= remaining else { throw OfficeError.limitExceeded("Repeated drawing resources") }
            remaining -= bytes.count
            return (part, bytes)
        }
        // Excel puts the whole anchor of a control or of a shape with a formula into alternatives.
        for anchor in root.elementChildren
        where ["oneCellAnchor", "twoCellAnchor", "absoluteAnchor", "AlternateContent"].contains(anchor.localName) {
            func preserve() throws -> PreservedDrawingAnchor {
                try Self.preserved(anchor, of: root, links: links, path: path, package: package, limits: limits)
            }
            let hasPicOrChart = anchor.firstChild(localName: "pic") != nil
                || anchor.firstChild(localName: "graphicFrame")?.firstChild(localName: "graphic")?
                    .firstChild(localName: "graphicData")?.firstChild(localName: "chart") != nil
            guard hasPicOrChart, let placement = try Self.parseAnchorPlacement(anchor) else {
                preservedDrawingAnchors.append(try preserve())
                continue
            }
            guard drawings.count < limits.maxElementsPerSlide else {
                throw OfficeError.limitExceeded("Too many worksheet drawings")
            }
            var metadata: SwiftOfficeCore.XMLElement?
            var chartXML: SwiftOfficeCore.XMLElement?
            var chartPath: String?
            var crop = ImageCrop.none
            var compression: String?
            let content: WorksheetDrawing.Content
            if let picture = anchor.firstChild(localName: "pic"),
               let fill = picture.firstChild(localName: "blipFill"),
               let blip = fill.firstChild(localName: "blip") {
                guard let id = blip.attribute(localName: "embed") else {
                    if blip.attribute(localName: "link") != nil {
                        throw OfficeError.invalidWorkbook("External picture links are not supported")
                    }
                    preservedDrawingAnchors.append(try preserve())
                    continue
                }
                compression = blip[attribute: "cstate"]
                let (part, data) = try resource(id, kind: "image")
                let asset = ImageAsset(data: data, suggestedFileName: part.split(separator: "/").last.map(String.init))
                if let rect = fill.firstChild(localName: "srcRect") {
                    func percent(_ name: String) -> Double {
                        (DrawingMLColorReader.percentageThousandths(rect[attribute: name]) ?? 0) / 1000
                    }
                    crop = ImageCrop(leadingPercent: percent("l"), topPercent: percent("t"),
                                     trailingPercent: percent("r"), bottomPercent: percent("b"))
                }
                metadata = picture.firstChild(localName: "nvPicPr")?.firstChild(localName: "cNvPr")
                content = .picture(asset)
            } else if let frame = anchor.firstChild(localName: "graphicFrame"),
                      let chart = frame.firstChild(localName: "graphic")?.firstChild(localName: "graphicData")?
                        .firstChild(localName: "chart"), let id = chart.attribute(localName: "id") {
                let (part, data) = try resource(id, kind: "chart")
                var xml = try XMLTreeParser.parse(data, partName: part, limits: limits).root
                if package.isFromOffice2007(limits: limits) { xml.fillInOffice2007Chart() }
                guard let model = try references.chart(xml, on: self) else {
                    preservedDrawingAnchors.append(try preserve())
                    continue
                }
                metadata = frame.firstChild(localName: "nvGraphicFramePr")?.firstChild(localName: "cNvPr")
                chartXML = xml
                chartPath = part
                content = .chart(model)
            } else {
                preservedDrawingAnchors.append(try preserve())
                continue
            }
            if SpreadsheetXML.flag(metadata?[attribute: "hidden"]) { preservedDrawingAnchors.append(try preserve()); continue }
            var drawing = WorksheetDrawing(
                from: placement.start.0, fromOffset: placement.start.1,
                to: placement.end?.0, toOffset: placement.end?.1 ?? .zero,
                size: placement.size, name: metadata?[attribute: "name"],
                altText: metadata?[attribute: "descr"], crop: crop,
                content: content, chartXML: chartXML, chartPath: chartPath, isAbsoluteAnchor: placement.isAbsolute
            )
            if let metadata {
                drawing.nonVisualProperties = try Self.preserved(
                    metadata, of: root, links: links, path: path, package: package, limits: limits
                )
            }
            drawing.compressionState = compression
            drawings.append(drawing)
        }
    }

    static func parseAnchorPlacement(
        _ anchor: SwiftOfficeCore.XMLElement
    ) throws -> (
        start: (CellAddress, OfficePoint),
        end: (CellAddress, OfficePoint)?,
        size: OfficeSize?,
        isAbsolute: Bool
    )? {
        if anchor.localName == "absoluteAnchor" {
            let pos = anchor.firstChild(localName: "pos")
            let posX = pos?[attribute: "x"].flatMap(Int64.init) ?? 0
            let posY = pos?[attribute: "y"].flatMap(Int64.init) ?? 0
            let start = (CellAddress(uncheckedRow: 1, column: 1), OfficePoint(x: .emu(posX), y: .emu(posY)))
            guard let extent = anchor.firstChild(localName: "ext"),
                  let width = extent[attribute: "cx"].flatMap(Int64.init),
                  let height = extent[attribute: "cy"].flatMap(Int64.init), width > 0, height > 0 else {
                return nil
            }
            return (start, nil, OfficeSize(width: .emu(width), height: .emu(height)), true)
        }
        let start = try marker(anchor.firstChild(localName: "from"))
        if anchor.localName == "twoCellAnchor" {
            return (start, try marker(anchor.firstChild(localName: "to")), nil, false)
        }
        guard let extent = anchor.firstChild(localName: "ext"),
              let width = extent[attribute: "cx"].flatMap(Int64.init),
              let height = extent[attribute: "cy"].flatMap(Int64.init), width > 0, height > 0 else {
            return nil
        }
        return (start, nil, OfficeSize(width: .emu(width), height: .emu(height)), false)
    }

    private static func preserved(
        _ anchor: SwiftOfficeCore.XMLElement,
        of root: SwiftOfficeCore.XMLElement,
        links: [String: OPCRelationship],
        path: String,
        package: OPCPackage,
        limits: SecurityLimits
    ) throws -> PreservedDrawingAnchor {
        var ids = Set<String>()
        func visit(_ element: SwiftOfficeCore.XMLElement) {
            for attribute in element.attributes where attribute.name.hasPrefix("r:") { ids.insert(attribute.value) }
            element.elementChildren.forEach(visit)
        }
        visit(anchor)
        // Only the data of a SmartArt names the relationship of the drawing that Excel made of it.
        for id in ids {
            guard let link = links[id], !link.isExternal, link.type.hasSuffix("/diagramData") else { continue }
            let data = try package.xmlPart(OPCPackage.resolveTarget(link.target, relativeTo: path), limits: limits)?.root
            for item in data?.firstChild(localName: "extLst")?.elementChildren ?? [] {
                if let id = item.firstChild(localName: "dataModelExt")?[attribute: "relId"] { ids.insert(id) }
            }
        }
        var element = anchor
        for attribute in root.attributes where element[attribute: attribute.name] == nil {
            if attribute.isNamespaceDeclaration || attribute.name == "mc:Ignorable" {
                element[attribute: attribute.name] = OPCPackage.transitionalAddress(attribute.value)
            }
        }
        return PreservedDrawingAnchor(
            element: element, relationships: ids.sorted().compactMap { links[$0] }.map { PreservedPartRelationship($0, from: path) }
        )
    }

    private static func marker(_ node: SwiftOfficeCore.XMLElement?) throws -> (CellAddress, OfficePoint) {
        func value(_ key: String) -> Int? {
            node?.firstChild(localName: key).flatMap { Int($0.textContent.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        guard let row = value("row"), let column = value("col"),
              (0..<CellAddress.maxRow).contains(row), (0..<CellAddress.maxColumn).contains(column) else {
            throw OfficeError.invalidWorkbook("Invalid worksheet drawing anchor")
        }
        let point = OfficePoint(x: .emu(Int64(value("colOff") ?? 0)), y: .emu(Int64(value("rowOff") ?? 0)))
        return (try CellAddress(row: row + 1, column: column + 1), point)
    }
}
