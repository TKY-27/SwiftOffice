import Foundation
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

/// What a saved deck contains, read from its XML without the model: `facets[slide]["7/spPr"]` is the look of shape 7.
struct SlideEditSnapshot {
    private(set) var facets: [[String: String]] = []
    /// Parts that no edit of a slide may change.
    private(set) var parts: [String: Data] = [:]
    private(set) var properties: [String: String] = [:]
    private let package: OPCPackage

    init(_ data: Data) throws {
        package = try OPCPackage(data: data)
        let main = "/ppt/presentation.xml"
        let list = try package.xmlPart(main)?.root.firstChild(localName: "sldIdLst")?.elementChildren ?? []
        for entry in list {
            let id = entry[attribute: "r:id"]
            let target = package.relationships(for: main).first { $0.id == id }?.target ?? ""
            facets.append(try slide(OPCPackage.resolveTarget(target, relativeTo: main)))
        }
        for path in package.partPaths where ["Masters/", "Layouts/", "/theme/", "/media/"].contains(where: path.contains) {
            parts[path] = package.partData(path)
        }
        for name in ["core", "app"] {
            for node in try package.xmlPart("/docProps/\(name).xml")?.root.elementChildren ?? [] {
                properties["\(name)/\(node.localName)"] = describe(node, in: "")
            }
        }
    }

    private func slide(_ path: String) throws -> [String: String] {
        guard let root = try package.xmlPart(path)?.root else { return [:] }
        var result: [String: String] = ["/hidden": root[attribute: "show"] ?? "1"]
        for node in root.elementChildren where node.localName != "cSld" { result["/" + node.localName] = describe(node, in: path) }
        let content = root.firstChild(localName: "cSld")
        result["/bg"] = content?.firstChild(localName: "bg").map { describe($0, in: path) }
        add(content?.firstChild(localName: "spTree")?.elementChildren.dropFirst(2) ?? [], of: path, to: &result)
        for relationship in package.relationships(for: path) where !relationship.isExternal {
            let kind = relationship.type.split(separator: "/").last.map(String.init) ?? ""
            let target = OPCPackage.resolveTarget(relationship.target, relativeTo: path)
            guard ["notesSlide", "comments", "diagramData", "diagramDrawing"].contains(kind),
                  let part = try package.xmlPart(target)?.root else { continue }
            result["/" + kind] = describe(part, in: target)
            if kind.hasPrefix("diagram") { result["/\(kind)/text"] = TemplateExtractor.extractPreservedXMLText(part) }
        }
        return result
    }

    private func add(
        _ shapes: ArraySlice<SwiftOfficeCore.XMLElement>, of path: String, to result: inout [String: String], suffix: String = ""
    ) {
        for shape in shapes {
            if shape.localName == "AlternateContent" {
                for (number, branch) in shape.elementChildren.enumerated() {
                    add(branch.elementChildren[...], of: path, to: &result, suffix: "/branch\(number)")
                }
                continue
            }
            let id = (shape.elementChildren.first?.firstChild(localName: "cNvPr")?[attribute: "id"] ?? "?") + suffix
            if shape.localName == "grpSp" { add(shape.elementChildren.dropFirst(2), of: path, to: &result) }
            for facet in shape.elementChildren where !["sp", "pic", "grpSp", "graphicFrame", "cxnSp"].contains(facet.localName) {
                result["\(id)/\(facet.localName)"] = describe(facet, in: path)
            }
            let data = shape.firstChild(localName: "graphic")?.firstChild(localName: "graphicData")
            guard let chartID = data?.firstChild(localName: "chart")?[attribute: "r:id"],
                  let target = package.relationships(for: path).first(where: { $0.id == chartID })?.target else { continue }
            addChart(OPCPackage.resolveTarget(target, relativeTo: path), to: &result, id)
        }
    }

    /// The chart part, the parts beside it, and its workbook cell by cell.
    private func addChart(_ path: String, to result: inout [String: String], _ id: String) {
        guard let root = try? package.xmlPart(path)?.root else { return }
        let nodes = root.elementChildren.flatMap { $0.localName == "chart" ? $0.elementChildren : [$0] }
        for node in nodes where node.localName != "externalData" {
            result["\(id)/chart/\(node.localName)"] = describe(node, in: path)
        }
        for relationship in package.relationships(for: path) {
            let target = OPCPackage.resolveTarget(relationship.target, relativeTo: path)
            guard let data = package.partData(target) else { continue }
            guard target.hasSuffix(".xlsx"), let workbook = try? OPCPackage(data: data) else {
                result["\(id)/beside/\(relationship.id)"] = data.base64EncodedString()
                continue
            }
            for part in workbook.partPaths {
                guard part.hasSuffix("sheet1.xml") || part.contains("/tables/"), let sheet = try? workbook.xmlPart(part)?.root else {
                    result["\(id)/book\(part)"] = workbook.partData(part)?.base64EncodedString()
                    continue
                }
                for row in sheet.firstChild(localName: "sheetData")?.elementChildren ?? [] {
                    for cell in row.elementChildren { result["\(id)/cell/\(cell[attribute: "r"] ?? "")"] = describe(cell, in: "") }
                }
                for node in sheet.elementChildren where node.localName != "sheetData" {
                    result["\(id)/book\(part)/\(node.localName)"] = describe(node, in: "")
                }
            }
        }
    }

    /// The XML without prefixes' declarations, and with the content of parts instead of relationship numbers.
    private func describe(_ node: SwiftOfficeCore.XMLElement, in part: String) -> String {
        // Comments of copied slides get numbers of their own.
        let known = node.attributes.filter { !$0.isNamespaceDeclaration && !(node.localName == "cm" && $0.name == "idx") }
        let attributes = known.map { attribute -> String in
            guard node.isRelationshipAttribute(attribute),
                  let target = package.relationships(for: part).first(where: { $0.id == attribute.value }) else {
                return "\(attribute.name)=\(attribute.value)"
            }
            if target.isExternal { return "\(attribute.name)->\(target.target)" }
            let path = OPCPackage.resolveTarget(target.target, relativeTo: part)
            // Other slides move, and charts are compared on their own.
            guard path.contains("/media/") else { return "\(attribute.name)->part" }
            return "\(attribute.name)->\(package.partData(path)?.base64EncodedString() ?? "gone")"
        }
        let children = node.children.compactMap { child -> String? in
            switch child {
            case .element(let element): describe(element, in: part)
            case .text(let text): text.allSatisfy(\.isWhitespace) && !node.localName.hasSuffix("t") ? nil : text
            }
        }
        return "<\(node.name) \(attributes.sorted().joined(separator: " "))>\(children.joined())"
    }
}
