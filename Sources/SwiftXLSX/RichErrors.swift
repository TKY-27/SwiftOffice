import SwiftOfficeCore

// [MS-XLSX] 2.3.6.1.3. These codes are not the numbers returned by ERROR.TYPE.
struct RichError: Hashable, Sendable {
    typealias Node = SwiftOfficeCore.XMLElement
    static let namespace = "http://schemas.microsoft.com/office/spreadsheetml/2017/richdata"
    static let type = "XLRICHVALUE"
    private static let errors: [Int: ExcelError] = [
        0: .null, 1: .div0, 2: .value, 3: .ref, 4: .name, 5: .num, 6: .na, 7: .gettingData,
        8: .spill, 9: .connect, 10: .blocked, 11: .unknown, 12: .field, 13: .calc,
        14: ExcelError(cellText: "#BUSY!"), 17: ExcelError(cellText: "#BUSY!"),
        18: .python, 19: ExcelError(cellText: "#TIMEOUT!")
    ]
    let error: ExcelError
    var column = 0
    var row = 0
    var subtype: Int?

    var code: Int? {
        Self.errors.first { $0.key >= 8 && $0.key != 17 && $0.value == error }?.key
    }

    // vm and metadata type indices start at one. All other indices in this chain start at zero.
    static func read(metadata: Node?, structures: Node?, values: Node?) -> [Int: RichError] {
        guard let metadata, let structures, let values,
              let types = metadata.firstChild(localName: "metadataTypes")?.children(localName: "metadataType"),
              let typeIndex = types.firstIndex(where: { $0[attribute: "name"] == type }),
              let future = metadata.children(localName: "futureMetadata").first(where: { $0[attribute: "name"] == type }),
              let blocks = metadata.firstChild(localName: "valueMetadata")?.children(localName: "bk") else { return [:] }
        let keys = structures.children(localName: "s").map { structure -> [String: Int] in
            guard structure[attribute: "t"] == "_error" else { return [:] }
            var indices = [String: Int]()
            for (i, key) in structure.children(localName: "k").enumerated() where key[attribute: "t"] == "i" {
                if let name = key[attribute: "n"] { indices[name] = i }
            }
            return indices
        }
        let records = values.children(localName: "rv").map { value -> RichError? in
            guard let s = value[attribute: "s"].flatMap(Int.init), keys.indices.contains(s), !keys[s].isEmpty else { return nil }
            let fields = value.children(localName: "v")
            func integer(_ key: String) -> Int? {
                guard let i = keys[s][key], fields.indices.contains(i) else { return nil }
                return Int(fields[i].textContent)
            }
            guard let code = integer("errorType"), let error = errors[code] else { return nil }
            return RichError(error: error, column: integer("colOffset") ?? 0, row: integer("rwOffset") ?? 0, subtype: integer("subType"))
        }
        let links = future.children(localName: "bk").map { block -> Int? in
            let extensions = block.firstChild(localName: "extLst")?.children(localName: "ext") ?? []
            return extensions.lazy.compactMap { $0.firstChild(localName: "rvb")?[attribute: "i"].flatMap(Int.init) }.first
        }
        var result = [Int: RichError]()
        for (index, block) in blocks.enumerated() {
            for rc in block.children(localName: "rc") where rc[attribute: "t"] == String(typeIndex + 1) {
                guard let v = rc[attribute: "v"].flatMap(Int.init), links.indices.contains(v),
                      let i = links[v], records.indices.contains(i) else { continue }
                result[index + 1] = records[i]
            }
        }
        return result
    }
}

/// One per save. Existing records stay in place, including types SwiftOffice does not interpret.
final class RichErrorWriter {
    typealias Node = SwiftOfficeCore.XMLElement
    enum Part: String, CaseIterable {
        case values = "rdRichValue", structures = "rdRichValueStructure", types = "rdRichValueTypes"

        var stem: String { "richData/" + (self == .types ? rawValue : rawValue.lowercased()) }
        var target: String { stem + ".xml" }
        var relationship: String { "http://schemas.microsoft.com/office/2017/06/relationships/" + rawValue }
        var contentType: String { "application/vnd.ms-excel." + rawValue.lowercased() + "+xml" }

        func root() -> Node {
            switch self {
            case .values: Node("rvData", [("xmlns", RichError.namespace)])
            case .structures: Node("rvStructures", [("xmlns", RichError.namespace)])
            case .types: Node("rvTypesInfo", [("xmlns", RichError.namespace + "2")])
            }
        }
    }

    private let existingCount: Int
    private var indices = [RichError: Int]()
    private var records = [RichError]()
    var isEmpty: Bool { records.isEmpty }

    init(metadata: Node? = nil) {
        existingCount = metadata?.firstChild(localName: "valueMetadata")?.children(localName: "bk").count ?? 0
    }

    func index(for record: RichError) -> String? {
        guard record.code != nil else { return nil }
        if let index = indices[record] { return String(index) }
        records.append(record)
        let index = existingCount + records.count
        indices[record] = index
        return String(index)
    }

    func write(to package: inout OPCPackage, workbook: String, metadata: inout Node, limits: SecurityLimits) throws {
        guard !isEmpty else { return }
        var parts = [Part: Node]()
        var paths = [Part: String]()
        let reserved = SpreadsheetPartPaths(package)
        for part in Part.allCases {
            let links = package.relationships(for: workbook)
            let index = links.firstIndex { !$0.isExternal && $0.type == part.relationship }
            let expected = part.root()
            if let index, let path = OPCPackage.resolveInternalTarget(of: links[index], relativeTo: workbook),
               let root = try package.xmlPart(path, limits: limits)?.root,
               root.localName == expected.localName,
               MarkupCompatibility.collectNamespaces(on: root)[root.prefix ?? ""] == expected[attribute: "xmlns"] {
                if part == .types { continue }
                paths[part] = path
                parts[part] = root
                continue
            }
            let path = reserved.available(OPCPackage.resolveTarget(part.stem, relativeTo: workbook))
            let target = OPCPackage.relativeTarget(to: path, from: workbook)
            if let index {
                package.relationshipsByPart[workbook]?[index].target = target
            } else {
                package.addRelationship(from: workbook, type: part.relationship, target: target)
            }
            paths[part] = path
            parts[part] = expected
        }
        append(to: &metadata, parts: &parts)
        for part in Part.allCases {
            guard let path = paths[part], let root = parts[part] else { continue }
            try package.setXMLPart(path, contentType: part.contentType, document: .init(root: root))
        }
    }

    func append(to metadata: inout Node, parts: inout [Part: Node]) {
        guard !isEmpty else { return }
        let order = Workbook.metadataSchemaOrder
        var types = metadata.firstChild(localName: "metadataTypes") ?? Node("metadataTypes")
        let names = types.children(localName: "metadataType").map { $0[attribute: "name"] }
        let type = names.firstIndex(of: RichError.type) ?? names.count
        if type == names.count {
            var node = Workbook.makeXLDAPRTypeElement()
            node[attribute: "name"] = RichError.type
            node[attribute: "cellMeta"] = nil
            types.append(node)
            types[attribute: "count"] = String(type + 1)
            metadata.replaceOrderedChild("metadataTypes", with: types, order: order)
        }

        var groups = metadata.children(localName: "futureMetadata")
        let group = groups.firstIndex { $0[attribute: "name"] == RichError.type } ?? groups.count
        if group == groups.count { groups.append(Node("futureMetadata", [("name", RichError.type)])) }
        let futureStart = groups[group].children(localName: "bk").count
        var blocks = metadata.firstChild(localName: "valueMetadata") ?? Node("valueMetadata")
        var values = parts[.values] ?? Part.values.root()
        var structures = parts[.structures] ?? Part.structures.root()
        let valueStart = values.children(localName: "rv").count
        var schemas = [[String]: Int]()
        let existing = structures.children(localName: "s")
        for (index, structure) in existing.enumerated() where structure[attribute: "t"] == "_error" {
            let keys = structure.children(localName: "k")
            if keys.allSatisfy({ $0[attribute: "t"] == "i" }) { schemas[keys.map { $0[attribute: "n"] ?? "" }] = index }
        }
        var next = existing.count
        for (offset, record) in records.enumerated() {
            guard let code = record.code else { continue }
            var fields = [("errorType", code)]
            if record.error == .spill { fields = [("colOffset", record.column), ("errorType", code), ("rwOffset", record.row)] }
            if let subtype = record.subtype { fields.append(("subType", subtype)) }
            let names = fields.map { $0.0 }
            let schema = schemas[names] ?? next
            if schema == next {
                let keys = names.map { Node("k", [("n", $0), ("t", "i")]) }
                var structure = Node("s", [("t", "_error")], elements: keys)
                if structures[attribute: "xmlns"] != RichError.namespace { structure[attribute: "xmlns"] = RichError.namespace }
                structures.append(structure)
                schemas[names] = next
                next += 1
            }
            let items = fields.map { Node("v", text: String($0.1)) }
            var value = Node("rv", [("s", String(schema))], elements: items)
            if values[attribute: "xmlns"] != RichError.namespace { value[attribute: "xmlns"] = RichError.namespace }
            values.append(value)
            let link = Node("xlrd:rvb", [("xmlns:xlrd", RichError.namespace), ("i", String(valueStart + offset))])
            let ext = Node("ext", [("uri", "{3e2802c4-a4d2-4d8b-9148-e3be6c30e623}")], elements: [link])
            groups[group].append(Node("bk", elements: [Node("extLst", elements: [ext])]))
            let rc = Node("rc", [("t", String(type + 1)), ("v", String(futureStart + offset))])
            blocks.append(Node("bk", elements: [rc]))
        }
        structures[attribute: "count"] = String(next)
        values[attribute: "count"] = String(valueStart + records.count)
        groups[group][attribute: "count"] = String(futureStart + records.count)
        blocks[attribute: "count"] = String(existingCount + records.count)
        metadata.replaceAllOrderedChildren("futureMetadata", with: groups, order: order)
        metadata.replaceOrderedChild("valueMetadata", with: blocks, order: order)
        parts[.values] = values
        parts[.structures] = structures
    }
}
