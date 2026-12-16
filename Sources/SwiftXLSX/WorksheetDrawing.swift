import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// An imported DrawingML object. Its anchor is relative to the top-left corner
/// of a one-based cell. A two-cell anchor has an end marker instead of a fixed size.
public struct WorksheetDrawing: Sendable, Hashable, Codable {
    public enum Content: Sendable, Hashable, Codable {
        case picture(ImageAsset)
        case chart(SlideChart)
    }

    public let from: CellAddress
    public let fromOffset: SlidePoint
    public let to: CellAddress?
    public let toOffset: SlidePoint
    public let size: SlideSize?
    public let name: String?
    public let altText: String?
    public let crop: ImageCrop
    /// Chart snapshot at load time. Rendering resolves referenced values again after edits.
    public let content: Content
    var chartXML: SwiftOfficeCore.XMLElement?
    var isAuthored: Bool = false
    var isAbsoluteAnchor: Bool = false

    public init(
        from: CellAddress,
        fromOffset: SlidePoint = .zero,
        to: CellAddress? = nil,
        toOffset: SlidePoint = .zero,
        size: SlideSize? = nil,
        name: String? = nil,
        altText: String? = nil,
        crop: ImageCrop = .none,
        content: Content,
        chartXML: SwiftOfficeCore.XMLElement? = nil,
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
        self.isAuthored = isAuthored
        self.isAbsoluteAnchor = isAbsoluteAnchor
    }

    enum CodingKeys: CodingKey {
        case from, fromOffset, to, toOffset, size, name, altText, crop, content
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.from == rhs.from &&
        lhs.fromOffset == rhs.fromOffset &&
        lhs.to == rhs.to &&
        lhs.toOffset == rhs.toOffset &&
        lhs.size == rhs.size &&
        lhs.name == rhs.name &&
        lhs.altText == rhs.altText &&
        lhs.crop == rhs.crop &&
        lhs.content == rhs.content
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
    }
}

/// Share a bounded lookup budget across all charts, including repeated references
/// to the same range. Only literal A1 addresses are resolved, never expressions.
final class WorksheetReferences {
    private let sheets: [String: Worksheet]
    private let epoch1904: Bool
    private var remaining: Int
    private var textBytes: Int
    private var exceeded = false

    init(sheets: [Worksheet], limits: SecurityLimits, epoch1904: Bool = false) {
        self.sheets = Dictionary(sheets.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        self.epoch1904 = epoch1904
        remaining = limits.maxXMLNodeCount
        textBytes = limits.maxEntryUncompressedSize
    }

    func chart(_ xml: SwiftOfficeCore.XMLElement, on sheet: Worksheet) throws -> SlideChart? {
        let chart = DrawingMLChartReader.read(xml) { self.values($0, on: sheet) }
        guard !exceeded else { throw OfficeError.securityLimitExceeded("Chart reference budget exceeded") }
        return chart
    }

    private func values(_ expression: String, on sheet: Worksheet) -> [String] {
        guard !exceeded, expression.utf8.count <= 1024 else { return [] }
        var range = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if range.hasPrefix("=") { range.removeFirst() }
        var target = sheet
        if let separator = range.lastIndex(of: "!") {
            var name = String(range[..<separator])
            if name.hasPrefix("'"), name.hasSuffix("'") {
                name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            guard !name.contains("["), let found = sheets[name.lowercased()] else { return [] }
            target = found
            range = String(range[range.index(after: separator)...])
        }
        let endpoints = range.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(endpoints.count),
              let first = try? CellAddress(String(endpoints[0])),
              let last = try? CellAddress(String(endpoints[endpoints.count - 1])),
              first.column <= last.column, first.row <= last.row else { return [] }
        let count = (last.row - first.row + 1) * (last.column - first.column + 1)
        guard count <= remaining else { exceeded = true; return [] }
        remaining -= count
        var result = [String]()
        result.reserveCapacity(count)
        for row in first.row...last.row {
            for col in first.column...last.column {
                let cell = target[row, col] ?? Cell()
                let value: String
                switch cell.value {
                case .number(let number): value = SpreadsheetFormat.general(number)
                case .blank: value = ""
                default: value = SpreadsheetFormat.display(cell, epoch1904: epoch1904)
                }
                guard value.utf8.count <= textBytes else { exceeded = true; return [] }
                textBytes -= value.utf8.count
                result.append(value)
            }
        }
        return result
    }
}

extension Worksheet {
    mutating func readDrawings(id: String, package: OPCPackage, references: WorksheetReferences,
                               limits: SecurityLimits, remaining: inout Int) throws {
        guard let sourcePath, let drawing = package.relationships(for: sourcePath).first(where: {
            $0.id == id && $0.type.hasSuffix("/drawing")
        }) else { throw SpreadsheetError.invalidWorkbook("Missing worksheet drawing") }
        let path = try SpreadsheetXML.path(drawing, from: sourcePath)
        let root = try SpreadsheetXML.part(package, path, limits)
        let links = Dictionary(package.relationships(for: path).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func resource(_ id: String, kind: String) throws -> (String, Data) {
            guard let rel = links[id], rel.type.hasSuffix("/" + kind) else {
                throw SpreadsheetError.invalidWorkbook("Invalid drawing relationship \(id)")
            }
            let part = try SpreadsheetXML.path(rel, from: path)
            guard let bytes = package.partData(part) else { throw OfficeError.missingRequiredPart(part) }
            guard bytes.count <= remaining else { throw OfficeError.securityLimitExceeded("Repeated drawing resources") }
            remaining -= bytes.count
            return (part, bytes)
        }
        for anchor in root.elementChildren
        where ["oneCellAnchor", "twoCellAnchor", "absoluteAnchor"].contains(anchor.localName) {
            let hasPicOrChart = anchor.firstChild(localName: "pic") != nil
                || (anchor.firstChild(localName: "graphicFrame")?
                    .firstChild(localName: "graphic")?
                    .firstChild(localName: "graphicData")?
                    .firstChild(localName: "chart") != nil)
            guard hasPicOrChart else {
                preservedDrawingAnchors.append(
                    Self.collectPreservedDrawingAnchor(anchor, links: links, basePath: path)
                )
                continue
            }
            guard drawings.count < limits.maxElementsPerSlide else {
                throw OfficeError.securityLimitExceeded("Too many worksheet drawings")
            }
            guard let placement = try Self.parseAnchorPlacement(anchor) else { continue }
            var metadata: SwiftOfficeCore.XMLElement?
            var chartXML: SwiftOfficeCore.XMLElement?
            var crop = ImageCrop.none
            let content: WorksheetDrawing.Content
            if let picture = anchor.firstChild(localName: "pic"),
               let fill = picture.firstChild(localName: "blipFill"),
               let blip = fill.firstChild(localName: "blip") {
                guard let id = blip.attribute(localName: "embed") else {
                    if blip.attribute(localName: "link") != nil {
                        throw SpreadsheetError.invalidWorkbook("External picture links are not supported")
                    }
                    continue
                }
                let (part, data) = try resource(id, kind: "image")
                let asset = ImageAsset(data: data, suggestedFileName: part.split(separator: "/").last.map(String.init))
                if let rect = fill.firstChild(localName: "srcRect") {
                    func percent(_ name: String) -> Double {
                        (rect[attribute: name].flatMap(Double.init) ?? 0) / 1000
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
                let xml = try XMLTreeParser.parse(data, partName: part, limits: limits).root
                guard let model = try references.chart(xml, on: self) else { continue }
                metadata = frame.firstChild(localName: "nvGraphicFramePr")?.firstChild(localName: "cNvPr")
                chartXML = xml
                content = .chart(model)
            } else { continue }
            if SpreadsheetXML.flag(metadata?[attribute: "hidden"]) { continue }
            drawings.append(WorksheetDrawing(
                from: placement.start.0, fromOffset: placement.start.1,
                to: placement.end?.0, toOffset: placement.end?.1 ?? .zero,
                size: placement.size, name: metadata?[attribute: "name"],
                altText: metadata?[attribute: "descr"], crop: crop,
                content: content, chartXML: chartXML, isAbsoluteAnchor: placement.isAbsolute
            ))
        }
    }

    private static func parseAnchorPlacement(
        _ anchor: SwiftOfficeCore.XMLElement
    ) throws -> (
        start: (CellAddress, SlidePoint),
        end: (CellAddress, SlidePoint)?,
        size: SlideSize?,
        isAbsolute: Bool
    )? {
        if anchor.localName == "absoluteAnchor" {
            let pos = anchor.firstChild(localName: "pos")
            let posX = pos?[attribute: "x"].flatMap(Int64.init) ?? 0
            let posY = pos?[attribute: "y"].flatMap(Int64.init) ?? 0
            let start = (CellAddress(uncheckedRow: 1, column: 1), SlidePoint(x: .emu(posX), y: .emu(posY)))
            guard let extent = anchor.firstChild(localName: "ext"),
                  let width = extent[attribute: "cx"].flatMap(Int64.init),
                  let height = extent[attribute: "cy"].flatMap(Int64.init), width > 0, height > 0 else {
                return nil
            }
            return (start, nil, SlideSize(width: .emu(width), height: .emu(height)), true)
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
        return (start, nil, SlideSize(width: .emu(width), height: .emu(height)), false)
    }

    private static func collectPreservedDrawingAnchor(
        _ anchor: SwiftOfficeCore.XMLElement,
        links: [String: OPCRelationship],
        basePath: String
    ) -> PreservedDrawingAnchor {
        var seen = Set<String>()
        var rels: [PreservedPartRelationship] = []
        func visit(_ el: SwiftOfficeCore.XMLElement) {
            for attr in el.attributes where attr.name.hasPrefix("r:") {
                if seen.insert(attr.value).inserted, let rel = links[attr.value] {
                    let resolved = rel.isExternal
                        ? rel.target
                        : OPCPackage.resolveTarget(rel.target, relativeTo: basePath)
                    rels.append(PreservedPartRelationship(
                        oldId: rel.id, type: rel.type, resolvedTarget: resolved, isExternal: rel.isExternal
                    ))
                }
            }
            for child in el.elementChildren { visit(child) }
        }
        visit(anchor)
        return PreservedDrawingAnchor(element: anchor, relationships: rels)
    }

    private static func marker(_ node: SwiftOfficeCore.XMLElement?) throws -> (CellAddress, SlidePoint) {
        func value(_ key: String) -> Int? {
            node?.firstChild(localName: key).flatMap { Int($0.textContent.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        guard let row = value("row"), let column = value("col"),
              (0..<CellAddress.maxRow).contains(row), (0..<CellAddress.maxColumn).contains(column) else {
            throw SpreadsheetError.invalidWorkbook("Invalid worksheet drawing anchor")
        }
        let point = SlidePoint(x: .emu(Int64(value("colOff") ?? 0)), y: .emu(Int64(value("rowOff") ?? 0)))
        return (try CellAddress(row: row + 1, column: column + 1), point)
    }
}
