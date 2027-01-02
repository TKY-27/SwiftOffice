import Foundation

/// Selects the namespace and relationship vocabulary used when saving an OOXML document.
public enum OOXMLConformance: String, Sendable, Codable, Hashable {
    case preserve, transitional, strict
}

extension OPCPackage {
    private static let strictAddress = "http://purl.oclc.org/ooxml/"

    // ECMA-376, 5th edition, Parts 1 and 4, Annex A (Strict and Transitional XML schemas).
    private static let strictNamespaces: [String: String] = {
        let names = [
            "drawingml": ["chart", "chartDrawing", "diagram", "lockedCanvas", "main", "picture", "spreadsheetDrawing",
                          "wordprocessingDrawing", "table"],
            "officeDocument": ["bibliography", "characteristics", "customXml", "docPropsVTypes", "math", "relationships", "sharedTypes"],
            "presentationml": ["main", "ole"], "schemaLibrary": ["main"], "spreadsheetml": ["main"], "wordprocessingml": ["main"]
        ]
        var result = [
            strictAddress + "officeDocument/customProperties": customPropertiesNamespace,
            strictAddress + "officeDocument/extendedProperties": OPCNamespaces.extendedProperties
        ]
        for (group, names) in names {
            for name in names {
                result[strictAddress + group + "/" + name] = "http://schemas.openxmlformats.org/" + group + "/2006/" + name
            }
        }
        return result
    }()

    // ECMA-376 Part 1, clauses 11–15. Package relationships use their own namespace.
    private static let strictRelationshipTypes: [String: String] = {
        let base = strictAddress + "officeDocument/relationships/"
        let names = [
            "aFChunk", "attachedTemplate", "audio", "calcChain", "chart", "chartUserShapes", "chartsheet", "commentAuthors",
            "comments", "connections", "control", "customProperty", "customXml", "customXmlProps", "diagramColors", "diagramData",
            "diagramLayout", "diagramQuickStyle", "dialogsheet", "drawing", "endnotes", "externalLink", "externalLinkPath", "font",
            "fontTable", "footer", "footnotes", "frame", "glossaryDocument", "handoutMaster", "header", "htmlPubSaveAs", "hyperlink",
            "image", "mailMergeHeaderSource", "mailMergeSource", "movie", "notesMaster", "notesSlide", "numbering", "officeDocument",
            "oleObject", "package", "pivotCacheDefinition", "pivotCacheRecords", "pivotTable", "presProps", "printerSettings",
            "queryTable", "revisionHeaders", "revisionLog", "settings", "sharedStrings", "sheetMetadata", "slide", "slideLayout",
            "slideMaster", "slideUpdateInfo", "slideUpdateUrl", "styles", "subDocument", "table", "tableSingleCells", "tableStyles",
            "tags", "theme", "themeOverride", "transform", "usernames", "video", "viewProps", "volatileDependencies", "webSettings",
            "worksheet", "xmlMaps"
        ]
        var result = [
            base + "customProperties": customPropertiesRelType,
            base + "extendedProperties": OPCRelationshipTypes.extendedProperties,
            base + "metadata/thumbnail": OPCRelationshipTypes.thumbnail
        ]
        for name in names { result[base + name] = OPCNamespaces.relationships + "/" + name }
        return result
    }()

    private static let toStrict = Dictionary(uniqueKeysWithValues: strictNamespaces.map { ($1, $0) })
    private static let toStrictType = Dictionary(uniqueKeysWithValues: strictRelationshipTypes.compactMap { key, value in
        value == OPCRelationshipTypes.thumbnail ? nil : (value, key)
    })

    package static func strictURI(_ value: String) -> String {
        if let mapped = toStrict[value] ?? toStrictType[value] { return mapped }
        let prefix = OPCNamespaces.relationships + "/"
        guard value.hasPrefix(prefix) else { return value }
        return strictAddress + "officeDocument/relationships/" + value.dropFirst(prefix.count)
    }

    package static func transitionalAddress(_ address: String) -> String {
        if let mapped = strictNamespaces[address] ?? strictRelationshipTypes[address] { return mapped }
        let prefix = strictAddress + "officeDocument/relationships/"
        guard address.hasPrefix(prefix) else { return address }
        return OPCNamespaces.relationships + "/" + address.dropFirst(prefix.count)
    }

    package static func strictRoot(_ attributes: [XMLAttribute]) -> Bool {
        attributes.contains { $0.isNamespaceDeclaration && strictNamespaces[$0.value] != nil }
    }

    package func isStrict(limits: SecurityLimits) throws(OfficeError) -> Bool {
        guard let link = relationships(for: "/").first(where: { Self.transitionalAddress($0.type) == OPCRelationshipTypes.officeDocument }),
              let path = Self.resolveInternalTarget(of: link, relativeTo: "/") else { return false }
        if link.type.hasPrefix(Self.strictAddress) { return true }
        return try usesStrictAddresses(in: path, limits: limits)
    }

    package func usesStrictAddresses(in path: String, limits: SecurityLimits) throws(OfficeError) -> Bool {
        guard let document = try xmlPart(path, limits: limits) else { return false }
        var stack = [document.root]
        while let element = stack.popLast() {
            if element.attributes.contains(where: { $0.isNamespaceDeclaration && Self.strictNamespaces[$0.value] != nil }) {
                return true
            }
            for case .element(let child) in element.children { stack.append(child) }
        }
        return false
    }

    /// Custom XML can live anywhere and need not fit the parser limits for Office markup.
    private func strictMarkupPaths() -> [String] {
        var customData = Set<String>(), markup = Set<String>()
        let knownTypes = Set(Self.strictRelationshipTypes.values)
        for (source, links) in relationshipsByPart {
            for link in links {
                let type = Self.transitionalAddress(link.type)
                guard knownTypes.contains(type),
                      let target = Self.resolveInternalTarget(of: link, relativeTo: source) else { continue }
                let key = Self.canonicalKey(target)
                switch type.split(separator: "/").last {
                case "customXml": customData.insert(key)
                case "aFChunk", "package", "image", "hyperlink", "audio", "video", "oleObject": continue
                default: markup.insert(key)
                }
            }
        }
        let standalone = relationships(for: "/").isEmpty
        return partPaths.filter { path in
            let key = Self.canonicalKey(path)
            guard !customData.contains(key), key.hasSuffix(".xml") || key.hasSuffix(".vml") else { return false }
            let type = contentType(forPart: path)?.lowercased() ?? ""
            if markup.contains(key) || type.hasPrefix("application/vnd.openxmlformats-officedocument.")
                || (type.hasPrefix("application/vnd.ms-") && type.hasSuffix("+xml")) { return true }
            guard type.isEmpty || type == "application/xml" || type == "text/xml" else { return false }
            // Standalone parts sometimes have only the generic XML default and no incoming relationship.
            if key.contains("/customxml/") { return key.wholeMatch(of: /\/customxml\/itemprops[0-9]+\.xml/) != nil }
            return standalone && (key.hasPrefix("/word/") || key.hasPrefix("/ppt/") || key.hasPrefix("/xl/"))
        }
    }

    package mutating func translateStrictAddresses(limits: SecurityLimits, toStrict strict: Bool = false) throws(OfficeError) {
        for path in strictMarkupPaths() {
            guard var document = try xmlPart(path, limits: limits) else { continue }
            if Self.translateAddresses(in: &document.root, inheriting: [:], strict: strict) {
                try setXMLPart(path, contentType: nil, document: document)
            }
        }
        for (part, relationships) in relationshipsByPart {
            for (index, link) in relationships.enumerated() {
                let type = strict ? Self.strictURI(link.type) : Self.transitionalAddress(link.type)
                if type != link.type { relationshipsByPart[part]?[index].type = type }
            }
        }
    }

    private static let transitionalPrefixes = ["drawingml", "presentationml", "wordprocessingml", "spreadsheetml", "officeDocument"]
        .map { "http://schemas.openxmlformats.org/" + $0 + "/" }

    private static func isTransitional(_ uri: String) -> Bool {
        toStrict[uri] != nil || transitionalPrefixes.contains { uri.hasPrefix($0) }
    }

    package func verifyStrictMarkup(limits: SecurityLimits = .standard) throws(OfficeError) {
        for links in relationshipsByPart.values where links.contains(where: { Self.isTransitional($0.type) }) {
            throw .damaged("Transitional relationship in Strict document")
        }
        for path in strictMarkupPaths() {
            guard let document = try xmlPart(path, limits: limits) else { continue }
            var stack = [document.root]
            while let node = stack.popLast() {
                for attr in node.attributes where attr.isNamespaceDeclaration || (node.localName == "graphicData" && attr.name == "uri") {
                    if Self.isTransitional(attr.value) { throw .damaged("Transitional namespace in Strict document", part: path) }
                }
                stack.append(contentsOf: node.elementChildren)
            }
        }
    }

    /// The regions of a table in the order of the digits of `w:val`, which Strict files leave out.
    private static let tableRegions = [
        "firstRow", "lastRow", "firstColumn", "lastColumn", "oddVBand", "evenVBand", "oddHBand", "evenHBand",
        "firstRowFirstColumn", "firstRowLastColumn", "lastRowFirstColumn", "lastRowLastColumn"
    ]

    private static func translateAddresses(
        in element: inout XMLElement, inheriting parent: [String: String], strict: Bool, parentName: String = ""
    ) -> Bool {
        let scope = MarkupCompatibility.collectNamespaces(on: element, inheriting: parent)
        let namespace = scope[element.prefix ?? ""] ?? ""
        let vocabulary = transitionalAddress(namespace)
        let isGraphicData = element.hasLocalName("graphicData") && vocabulary == OPCNamespaces.drawingML
        var changed = translateValues(in: &element, namespace: vocabulary, scope: scope, parent: parentName, strict: strict)
        if strict, vocabulary == word,
           element.hasLocalName("cnfStyle"), let digits = element.attribute(localName: "val"), digits.count == tableRegions.count {
            let prefix = (element.prefix.map { $0 + ":" } ?? "")
            element.attributes.removeAll { $0.name == prefix + "val" }
            for (name, bit) in zip(tableRegions, digits) where element[attribute: prefix + name] == nil {
                element[attribute: prefix + name] = String(bit)
            }
            changed = true
        }
        if !strict, namespace == strictAddress + "wordprocessingml/main", element.hasLocalName("cnfStyle"),
           element.attribute(localName: "val") == nil {
            let digits = tableRegions.map { ["1", "true", "on"].contains(element.attribute(localName: $0) ?? "0") ? "1" : "0" }
            element.attributes.append(XMLAttribute((element.prefix.map { $0 + ":" } ?? "") + "val", digits.joined()))
            changed = true
        }
        if strictNamespaces[namespace] != nil || toStrict[namespace] != nil,
           ["document", "workbook", "presentation"].contains(element.localName) {
            let count = element.attributes.count
            element.attributes.removeAll { attribute in
                attribute.hasLocalName("conformance") && (strict || attribute.value == "strict")
                    && (attribute.prefix == nil || attribute.prefix.flatMap { scope[$0] } == namespace)
            }
            if strict {
                let prefix = element.localName == "document" ? (element.prefix.map { $0 + ":" } ?? "") : ""
                element[attribute: prefix + "conformance"] = "strict"
            }
            changed = changed || strict || element.attributes.count != count
        }
        for index in element.attributes.indices {
            let attribute = element.attributes[index]
            guard attribute.isNamespaceDeclaration || (isGraphicData && attribute.name == "uri"),
                  let translated = (strict ? toStrict : strictNamespaces)[attribute.value] else { continue }
            element.attributes[index].value = translated
            changed = true
        }
        let name = element.localName
        for index in element.children.indices {
            guard case .element(var child) = element.children[index],
                  translateAddresses(in: &child, inheriting: scope, strict: strict, parentName: name) else {
                continue
            }
            element.children[index] = .element(child)
            changed = true
        }
        return changed
    }

    private static let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let spreadsheet = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let tableSides: Set<String> = ["tblBorders", "tcBorders", "tblCellMar", "tcMar"]
    private static let widths: Set<String> = ["tblW", "tcW", "tblInd", "wBefore", "wAfter", "tblCellSpacing"]

    // ISO/IEC 29500-4 §14.11.7. Strict names describe the progression of lines.
    private static let textDirections = [
        "tb": "lrTb", "rl": "tbRl", "lr": "btLr", "tbV": "lrTbV", "rlV": "tbRlV", "lrV": "tbLrV"
    ]

    package static func transitionalTextDirection(_ value: String) -> String {
        textDirections[value] ?? value
    }

    private static func side(_ name: String, strict: Bool) -> String? {
        switch name {
        case "left" where strict: "start"
        case "right" where strict: "end"
        case "start" where !strict: "left"
        case "end" where !strict: "right"
        default: nil
        }
    }

    private static func translateValues(
        in element: inout XMLElement, namespace: String, scope: [String: String], parent: String, strict: Bool
    ) -> Bool {
        let name = element.localName
        var changed = false
        // CT_PBdr and CT_PageBorders still use physical sides in Strict.
        if (namespace == word && tableSides.contains(parent)) || (namespace == spreadsheet && parent == "border"),
           let newName = side(name, strict: strict) {
            element.name = (element.prefix.map { $0 + ":" } ?? "") + newName
            changed = true
        }
        if namespace == spreadsheet {
            if strict && name == "worksheet" {
                let count = element.children.count
                element.children.removeAll { child in
                    guard case .element(let node) = child, ["legacyDrawing", "legacyDrawingHF"].contains(node.localName) else {
                        return false
                    }
                    let bindings = MarkupCompatibility.collectNamespaces(on: node, inheriting: scope)
                    return transitionalAddress(bindings[node.prefix ?? ""] ?? "") == spreadsheet
                }
                return count != element.children.count
            }
            return changed
        }
        for index in element.attributes.indices {
            let attr = element.attributes[index]
            if attr.isNamespaceDeclaration { continue }
            if namespace == word, let prefix = attr.prefix, transitionalAddress(scope[prefix] ?? "") == word {
                if name == "ind" {
                    let suffix = attr.localName.hasSuffix("Chars") ? "Chars" : ""
                    guard let newSide = side(String(attr.localName.dropLast(suffix.count)), strict: strict) else { continue }
                    element.attributes[index].name = prefix + ":" + newSide + suffix
                } else if ["jc", "lvlJc", "tab"].contains(name), attr.localName == "val", let value = side(attr.value, strict: strict) {
                    element.attributes[index].value = value
                } else if name == "textDirection", attr.localName == "val" {
                    let value = strict ? textDirections.first { $0.value == attr.value }?.key : textDirections[attr.value]
                    guard let value else { continue }
                    element.attributes[index].value = value
                } else if (name == "w" && parent == "rPr" && attr.localName == "val") || (name == "zoom" && attr.localName == "percent") {
                    guard let value = scaled(attr.value, factor: 1, unit: "%", strict: strict) else { continue }
                    element.attributes[index].value = value
                } else if attr.localName == "w", widths.contains(name) || parent == "tblCellMar" || parent == "tcMar" {
                    let percent = element.attribute(localName: "type") == "pct"
                    guard let value = scaled(attr.value, factor: percent ? 50 : 20, unit: percent ? "%" : "pt", strict: strict) else {
                        continue
                    }
                    element.attributes[index].value = value
                } else { continue }
            } else if attr.prefix == nil, let factor = percentageFactor(namespace, name, attr.name),
                      let value = scaled(attr.value, factor: factor, unit: "%", strict: strict) {
                element.attributes[index].value = value
            } else { continue }
            changed = true
        }
        return changed
    }

    private static func scaled(_ raw: String, factor: Double, unit: String, strict: Bool) -> String? {
        if strict {
            guard let number = Int32(raw) else { return nil }
            // ST_FixedPercentage and ST_PositiveFixedPercentage allow two fractional digits.
            let value = factor == 1_000 ? (Double(number) / 10).rounded() / 100 : Double(number) / factor
            return (Int32(exactly: value).map(String.init) ?? String(value)) + unit
        }
        guard raw.hasSuffix(unit), let number = Double(raw.dropLast(unit.count)),
              let value = Int32(exactly: (number * factor).rounded()) else { return nil }
        return String(value)
    }

    private static let drawingPercentages: Set<String> = [
        "alpha", "alphaMod", "alphaOff", "tint", "shade", "hueMod", "lum", "lumMod", "lumOff", "sat", "satMod", "satOff",
        "red", "redMod", "redOff", "green", "greenMod", "greenOff", "blue", "blueMod", "blueOff", "buSzPct", "spcPct"
    ]
    private static let chartPercentages: Set<String> = [
        "gapWidth", "gapDepth", "lblOffset", "overlap", "holeSize", "secondPieSize", "hPercent", "depthPercent", "thickness", "bubbleScale"
    ]

    private static func percentageFactor(_ namespace: String, _ name: String, _ attribute: String) -> Double? {
        switch namespace {
        case OPCNamespaces.chartML:
            return attribute == "val" && chartPercentages.contains(name) ? 1 : nil
        case OPCNamespaces.presentationML:
            switch (name, attribute) {
            case ("rgb", "r"), ("rgb", "g"), ("rgb", "b"), ("hsl", "s"), ("hsl", "l"),
                 ("by", "x"), ("by", "y"), ("from", "x"), ("from", "y"), ("to", "x"), ("to", "y"), ("rCtr", "x"), ("rCtr", "y"),
                 ("restoredTop", "sz"), ("restoredLeft", "sz"), ("tmPct", "val"), ("presentation", "serverZoom"),
                 ("cTn", "spd"), ("cTn", "accel"), ("cTn", "decel"), ("cMediaNode", "vol"): return 1_000
            default: return nil
            }
        case OPCNamespaces.drawingML:
            if attribute == "val" && drawingPercentages.contains(name) { return 1_000 }
            switch attribute {
            case "pos" where name == "gs", "lim" where name == "miter", "d" where name == "ds", "sp" where name == "ds",
                 "a" where name == "alphaRepl", "zoom" where name == "camera",
                 "sx", "sy", "baseline", "fontScale", "lnSpcReduction", "stA", "endA", "stPos", "endPos", "bright", "contrast",
                 "lum", "sat", "thresh": return 1_000
            case "tx", "ty": return name == "relOff" ? 1_000 : nil
            case "amt": return ["tint", "alphaModFix"].contains(name) ? 1_000 : nil
            case "l", "t", "r", "b", "g":
                return ["srcRect", "fillRect", "tileRect", "fillToRect", "scrgbClr"].contains(name) ? 1_000 : nil
            default: return nil
            }
        default: return nil
        }
    }
}
