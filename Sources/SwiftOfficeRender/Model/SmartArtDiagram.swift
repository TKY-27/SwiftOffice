import SwiftOfficeCore

/// The content of a SmartArt object: its texts as a tree, and which layout, style and colors it uses.
///
/// Files keep SmartArt as it was read, so this is for reading only. Changing it does not change the object.
public struct SmartArtDiagram: Sendable, Hashable, Codable {
    /// The name of the layout, such as `urn:microsoft.com/office/officeart/2005/8/layout/process1`.
    public let layoutID: String?
    public let styleID: String?
    public let colorID: String?
    /// The entries of the outermost level, in their order.
    public let nodes: [SmartArtNode]
}

/// An entry of a SmartArt object with the entries below it.
public struct SmartArtNode: Sendable, Hashable, Codable, Identifiable {
    /// A number or a GUID that is unique in the object.
    public let id: String
    /// Paragraphs are separated by line breaks.
    public let text: String
    public let children: [SmartArtNode]
    public let altText: String?
}

extension SmartArtDiagram {
    /// Deeper entries are left out. PowerPoint itself has far fewer levels.
    private static let maximumDepth = 64

    /// Reads `dgm:dataModel`. Points that only belong to the layout are not entries.
    package init?(_ model: XMLElement) {
        guard model.localName == "dataModel", let list = model.firstChild(localName: "ptLst") else { return nil }
        var points: [String: XMLElement] = [:]
        var root: (id: String, point: XMLElement)?
        for point in list.children(localName: "pt") {
            guard let id = point.attribute(localName: "modelId") else { continue }
            switch point.attribute(localName: "type") ?? "node" {
            case "doc": root = root ?? (id, point)
            case "node", "asst": points[id] = points[id] ?? point
            default: break
            }
        }
        guard let root else { return nil }
        let settings = root.point.firstChild(localName: "prSet")
        layoutID = settings?.attribute(localName: "loTypeId")
        styleID = settings?.attribute(localName: "qsTypeId")
        colorID = settings?.attribute(localName: "csTypeId")

        var links: [String: [(order: Int, id: String)]] = [:]
        for link in model.firstChild(localName: "cxnLst")?.children(localName: "cxn") ?? [] {
            guard (link.attribute(localName: "type") ?? "parOf") == "parOf", let parent = link.attribute(localName: "srcId"),
                  let child = link.attribute(localName: "destId"), points[child] != nil else { continue }
            links[parent, default: []].append((link.attribute(localName: "srcOrd").flatMap(Int.init) ?? 0, child))
        }
        // Each entry has one place, also in a damaged file whose connections run in a circle.
        var placed: Set<String> = [root.id]
        func entries(below parent: String, depth: Int) -> [SmartArtNode] {
            guard depth < Self.maximumDepth else { return [] }
            let children = (links[parent] ?? []).enumerated().sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }
            return children.compactMap { _, link in
                guard placed.insert(link.id).inserted, let point = points[link.id] else { return nil }
                return SmartArtNode(
                    id: link.id, text: Self.text(of: point), children: entries(below: link.id, depth: depth + 1),
                    altText: Self.altText(of: point)
                )
            }
        }
        nodes = entries(below: root.id, depth: 0)
    }

    private static func text(of point: XMLElement) -> String {
        (point.firstChild(localName: "t")?.children(localName: "p") ?? []).map { paragraph in
            paragraph.elementChildren.map { $0.localName == "br" ? "\n" : $0.firstChild(localName: "t")?.textContent ?? "" }.joined()
        }.joined(separator: "\n")
    }

    /// `dgm14:cNvPr` in the extensions of a point.
    private static func altText(of point: XMLElement) -> String? {
        let extensions = point.firstChild(localName: "extLst")?.elementChildren ?? []
        let description = extensions.lazy.compactMap { $0.firstChild(localName: "cNvPr")?.attribute(localName: "descr") }.first
        return description.flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension SmartArtDiagram {
    /// The texts as a list in a frame, for files without a drawing of the object. `nil` if there are none.
    package func outline(in frame: OfficeFrame) -> PageElement? {
        var lines: [(text: String, level: Int)] = []
        func add(_ nodes: [SmartArtNode], level: Int) {
            for node in nodes {
                lines += node.text.split(separator: "\n").map { (String($0), level) }
                add(node.children, level: level + 1)
            }
        }
        add(nodes, level: 0)
        return Self.outline(lines, in: frame)
    }

    package static func outline(_ lines: [(text: String, level: Int)], in frame: OfficeFrame) -> PageElement? {
        guard !lines.isEmpty, frame.width > .zero, frame.height > .zero else { return nil }
        let paragraphs = lines.map { line in
            TextParagraph(
                runs: [TextRun(line.text, style: TextStyle(fontSize: 18))],
                style: ParagraphStyle(indentLevel: min(line.level, 8), bullet: .disc)
            )
        }
        let text = TextBody(paragraphs: paragraphs, verticalAnchor: .middle, autofit: .shrinkText())
        return .shape(AutoShape(
            .rectangle, frame: frame, fill: .none, stroke: OfficeStrokeStyle(width: .pt(1), color: .scheme(.accent1)), text: text
        ))
    }

    /// Where Office keeps a drawing of the object whose data is in the part at `path`.
    package static func pairedDrawing(for path: String) -> String? {
        guard let slash = path.lastIndex(of: "/") else { return nil }
        let name = path[path.index(after: slash)...]
        guard name.lowercased().hasPrefix("data") else { return nil }
        return String(path[...slash]) + "drawing" + name.dropFirst(4)
    }
}
