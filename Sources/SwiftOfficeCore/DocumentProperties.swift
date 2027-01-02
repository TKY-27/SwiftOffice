import Foundation

/// Title, author, dates and other metadata of a document, as shown under File > Info in Office.
///
/// Text that is empty or only spaces reads as `nil`. Dates are written in UTC, in whole seconds.
public struct DocumentProperties: Sendable, Hashable, Codable {
    /// Value of a custom property.
    public enum CustomValue: Sendable, Hashable, Codable {
        case string(String)
        case integer(Int)
        /// For numbers above `Int.max`. A smaller one reads back as `integer`.
        case unsignedInteger(UInt64)
        /// A number that is not finite is written as 0.
        case double(Double)
        case boolean(Bool)
        case date(Date)

        private enum CodingKeys: String, CodingKey { case string, integer, unsignedInteger, double, boolean, date }

        /// Also false for text that only differs in how its characters are encoded.
        public static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.string(let first), .string(let second)): first.isExactly(second)
            case (.integer(let first), .integer(let second)): first == second
            case (.unsignedInteger(let first), .unsignedInteger(let second)): first == second
            case (.double(let first), .double(let second)): first == second
            case (.boolean(let first), .boolean(let second)): first == second
            case (.date(let first), .date(let second)): first == second
            default: false
            }
        }

        /// JSON names the type: `{"string": "Draft"}`, `{"integer": 3}` or `{"date": ...}`.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard let key = container.allKeys.first, container.allKeys.count == 1 else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath, debugDescription: "Expected one type with its value"))
            }
            self = switch key {
            case .string: .string(try container.decode(String.self, forKey: key))
            case .integer: .integer(try container.decode(Int.self, forKey: key))
            case .unsignedInteger: .unsignedInteger(try container.decode(UInt64.self, forKey: key))
            case .double: .double(try container.decode(Double.self, forKey: key))
            case .boolean: .boolean(try container.decode(Bool.self, forKey: key))
            case .date: .date(try container.decode(Date.self, forKey: key))
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .string(let value): try container.encode(value, forKey: .string)
            case .integer(let value): try container.encode(value, forKey: .integer)
            case .unsignedInteger(let value): try container.encode(value, forKey: .unsignedInteger)
            case .double(let value): try container.encode(value, forKey: .double)
            case .boolean(let value): try container.encode(value, forKey: .boolean)
            case .date(let value): try container.encode(value, forKey: .date)
            }
        }
    }

    public var title: String?
    public var subject: String?
    public var author: String?
    /// Name of the person or application that saved last. SwiftOffice does not update it.
    public var lastModifiedBy: String?
    /// Written as one text joined by commas. A keyword that contains a comma or semicolon reads back as several.
    public var keywords: [String]
    /// The field that Office calls Comments.
    public var description: String?
    public var category: String?
    /// Free text, such as `Draft` or `Final`.
    public var contentStatus: String?
    /// How often the document was saved, according to the application. Values below 1 are written as 1.
    public var revision: Int?
    public var company: String?
    public var manager: String?
    /// Name of the application that wrote the file.
    public var application: String?
    /// Version of `application`, such as `16.0000`.
    public var appVersion: String?
    public var totalEditingMinutes: Int?
    /// Saving does not set it.
    public var created: Date?
    /// Saving does not update it, except a presentation saved with `isReproducible: false`.
    public var modified: Date?
    public var lastPrinted: Date?
    /// Properties by name, from the Custom tab in Office. Names must not be empty.
    public var customProperties: [String: CustomValue]

    public init(
        title: String? = nil,
        subject: String? = nil,
        author: String? = nil,
        lastModifiedBy: String? = nil,
        keywords: [String] = [],
        description: String? = nil,
        category: String? = nil,
        contentStatus: String? = nil,
        revision: Int? = nil,
        company: String? = nil,
        manager: String? = nil,
        application: String? = nil,
        appVersion: String? = nil,
        totalEditingMinutes: Int? = nil,
        created: Date? = nil,
        modified: Date? = nil,
        lastPrinted: Date? = nil,
        customProperties: [String: CustomValue] = [:]
    ) {
        self.title = title
        self.subject = subject
        self.author = author
        self.lastModifiedBy = lastModifiedBy
        self.keywords = keywords
        self.description = description
        self.category = category
        self.contentStatus = contentStatus
        self.revision = revision
        self.company = company
        self.manager = manager
        self.application = application
        self.appVersion = appVersion
        self.totalEditingMinutes = totalEditingMinutes
        self.created = created
        self.modified = modified
        self.lastPrinted = lastPrinted
        self.customProperties = customProperties
    }

    public var isEmpty: Bool {
        title == nil && subject == nil && author == nil && lastModifiedBy == nil
            && keywords.isEmpty && description == nil && category == nil && contentStatus == nil
            && revision == nil && company == nil && manager == nil && application == nil
            && appVersion == nil && totalEditingMinutes == nil && created == nil
            && modified == nil && lastPrinted == nil && customProperties.isEmpty
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.title.isExactly(rhs.title), lhs.subject.isExactly(rhs.subject), lhs.author.isExactly(rhs.author) else { return false }
        guard lhs.lastModifiedBy.isExactly(rhs.lastModifiedBy), lhs.keywords.isExactly(rhs.keywords) else { return false }
        guard lhs.description.isExactly(rhs.description), lhs.category.isExactly(rhs.category) else { return false }
        guard lhs.contentStatus.isExactly(rhs.contentStatus), lhs.revision == rhs.revision else { return false }
        guard lhs.company.isExactly(rhs.company), lhs.manager.isExactly(rhs.manager) else { return false }
        guard lhs.application.isExactly(rhs.application), lhs.appVersion.isExactly(rhs.appVersion) else { return false }
        guard lhs.totalEditingMinutes == rhs.totalEditingMinutes, lhs.created == rhs.created else { return false }
        guard lhs.modified == rhs.modified, lhs.lastPrinted == rhs.lastPrinted else { return false }
        return lhs.customProperties == rhs.customProperties
    }
}

extension OPCPackage {
    package static let customPropertiesNamespace =
        "http://schemas.openxmlformats.org/officeDocument/2006/custom-properties"
    package static let docPropsVTypesNamespace =
        "http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"
    package static let customPropertiesRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/custom-properties"
    package static let customPropertiesContentType =
        "application/vnd.openxmlformats-officedocument.custom-properties+xml"

    /// Reads Core, Extended, and Custom document properties from the package.
    package func readDocumentProperties(limits: SecurityLimits = .standard) throws(OfficeError) -> DocumentProperties {
        var props = DocumentProperties()
        let rootRels = relationships(for: "/")

        let corePath = Self.resolveDocPropPartPath(
            rootRels: rootRels,
            suffix: "/core-properties",
            fallback: "/docProps/core.xml"
        )
        if let coreDoc = try xmlPart(corePath, limits: limits) {
            Self.populateCoreProperties(from: coreDoc.root, into: &props)
        }

        let appPath = Self.resolveDocPropPartPath(
            rootRels: rootRels,
            suffix: "/extended-properties",
            fallback: "/docProps/app.xml"
        )
        if let appDoc = try xmlPart(appPath, limits: limits) {
            Self.populateExtendedProperties(from: appDoc.root, into: &props)
        }

        let customPath = Self.resolveDocPropPartPath(
            rootRels: rootRels,
            suffix: "/custom-properties",
            fallback: "/docProps/custom.xml"
        )
        if let customDoc = try xmlPart(customPath, limits: limits) {
            Self.populateCustomProperties(from: customDoc.root, into: &props)
        }

        return props
    }

    /// Writes Core, Extended, and Custom document properties into the package, preserving existing app metrics.
    package mutating func writeDocumentProperties(
        _ props: DocumentProperties,
        defaultApplication: String = "SwiftOffice",
        limits: SecurityLimits = .standard
    ) throws(OfficeError) {
        let rootRels = relationships(for: "/")
        let wasFromOffice2007 = isFromOffice2007(limits: limits)
        try writeCorePropertiesPart(props, rootRels: rootRels, limits: limits)
        try writeExtendedPropertiesPart(
            props,
            rootRels: rootRels,
            defaultApplication: defaultApplication,
            limits: limits
        )
        try writeCustomPropertiesPart(props, rootRels: rootRels, limits: limits)
        if wasFromOffice2007, !isFromOffice2007(limits: limits) { try fillInOffice2007Charts(partPaths, limits: limits) }
    }

    // MARK: - Property Part Readers and Writers

    static func resolveDocPropPartPath(
        rootRels: [OPCRelationship],
        suffix: String,
        fallback: String
    ) -> String {
        if let rel = documentPropertyRelationship(suffix, in: rootRels) {
            let target = resolveTarget(rel.target, relativeTo: "/")
            if target != "/" {
                return target
            }
        }
        return fallback
    }

    /// Strict files write `extendedProperties` for `extended-properties`.
    package static func documentPropertyRelationship(_ suffix: String, in rootRels: [OPCRelationship]) -> OPCRelationship? {
        // A save would replace the document if its own part were taken for the properties.
        let main = Set(rootRels.compactMap { link -> String? in
            guard link.type.hasSuffix("/officeDocument"), let path = resolveInternalTarget(of: link, relativeTo: "/") else { return nil }
            return canonicalKey(path)
        })
        return rootRels.first {
            guard transitionalAddress($0.type).hasSuffix(suffix), let path = resolveInternalTarget(of: $0, relativeTo: "/") else {
                return false
            }
            return !main.contains(canonicalKey(path))
        }
    }

    private static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func populateCoreProperties(from root: XMLElement, into props: inout DocumentProperties) {
        props.title = nonEmptyTrimmed(root.firstChild(localName: "title")?.textContent)
        props.subject = nonEmptyTrimmed(root.firstChild(localName: "subject")?.textContent)
        props.author = nonEmptyTrimmed(root.firstChild(localName: "creator")?.textContent)
        props.lastModifiedBy = nonEmptyTrimmed(root.firstChild(localName: "lastModifiedBy")?.textContent)
        props.description = nonEmptyTrimmed(root.firstChild(localName: "description")?.textContent)
        props.category = nonEmptyTrimmed(root.firstChild(localName: "category")?.textContent)
        props.contentStatus = nonEmptyTrimmed(root.firstChild(localName: "contentStatus")?.textContent)
        if let revText = nonEmptyTrimmed(root.firstChild(localName: "revision")?.textContent) {
            props.revision = Int(revText)
        }
        if let kwElement = root.firstChild(localName: "keywords") {
            let values = kwElement.children(localName: "value").compactMap { nonEmptyTrimmed($0.textContent) }
            if !values.isEmpty {
                props.keywords = values
            } else if let raw = nonEmptyTrimmed(kwElement.textContent) {
                props.keywords = raw
                    .split(whereSeparator: { $0 == "," || $0 == ";" })
                    .compactMap { nonEmptyTrimmed(String($0)) }
            }
        }
        if let created = nonEmptyTrimmed(root.firstChild(localName: "created")?.textContent) {
            props.created = parseW3CDTF(created)
        }
        if let modified = nonEmptyTrimmed(root.firstChild(localName: "modified")?.textContent) {
            props.modified = parseW3CDTF(modified)
        }
        if let printed = nonEmptyTrimmed(root.firstChild(localName: "lastPrinted")?.textContent) {
            props.lastPrinted = parseW3CDTF(printed)
        }
    }

    private static func populateExtendedProperties(from root: XMLElement, into props: inout DocumentProperties) {
        props.company = nonEmptyTrimmed(root.firstChild(localName: "Company")?.textContent)
        props.manager = nonEmptyTrimmed(root.firstChild(localName: "Manager")?.textContent)
        props.application = nonEmptyTrimmed(root.firstChild(localName: "Application")?.textContent)
        props.appVersion = nonEmptyTrimmed(root.firstChild(localName: "AppVersion")?.textContent)
        if let totalTime = nonEmptyTrimmed(root.firstChild(localName: "TotalTime")?.textContent) {
            props.totalEditingMinutes = Int(totalTime)
        }
    }

    private static func populateCustomProperties(from root: XMLElement, into props: inout DocumentProperties) {
        for prop in root.children(localName: "property") {
            guard let name = prop.attribute(localName: "name"), !name.isEmpty,
                  let valNode = prop.elementChildren.first else { continue }
            if let parsed = decodeCustomValue(valNode) {
                props.customProperties[name] = parsed
            }
        }
    }

    private static func decodeCustomValue(_ valNode: XMLElement) -> DocumentProperties.CustomValue? {
        let text = valNode.textContent
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch valNode.localName {
        case "lpwstr", "lpstr", "bstr":
            return .string(text)
        case "i1", "i2", "i4", "i8", "int", "ui1", "ui2", "ui4", "ui8", "uint":
            if let intVal = Int(trimmed) {
                return .integer(intVal)
            }
            if let uintVal = UInt64(trimmed) {
                return .unsignedInteger(uintVal)
            }
            if let i64Val = Int64(trimmed) {
                return .string(String(i64Val))
            }
            return nil
        case "r4", "r8", "decimal":
            guard let val = Double(trimmed), val.isFinite else { return nil }
            return .double(val)
        case "bool":
            let lower = trimmed.lowercased()
            return .boolean(lower == "true" || lower == "1")
        case "filetime", "date":
            return parseW3CDTF(trimmed).map(DocumentProperties.CustomValue.date)
        default:
            return .string(text)
        }
    }

    private mutating func writeCorePropertiesPart(
        _ props: DocumentProperties,
        rootRels: [OPCRelationship],
        limits: SecurityLimits
    ) throws(OfficeError) {
        let existingRel = Self.documentPropertyRelationship("/core-properties", in: rootRels)
        let children = Self.buildCorePropertyElements(props)
        guard !children.isEmpty || existingRel != nil else { return }

        let corePath = existingRel.map { Self.resolveTarget($0.target, relativeTo: "/") }
            ?? unusedPartPath(preferred: "/docProps/core.xml")
        if existingRel == nil {
            addRelationship(
                from: "/",
                type: OPCRelationshipTypes.coreProperties,
                target: ZIPArchive.stripLeadingSlashes(corePath)
            )
        }

        let namespaces: [(String, String)] = [
            ("xmlns:cp", OPCNamespaces.coreProperties),
            ("xmlns:dc", OPCNamespaces.dc),
            ("xmlns:dcterms", OPCNamespaces.dcterms),
            ("xmlns:dcmitype", "http://purl.org/dc/dcmitype/"),
            ("xmlns:xsi", OPCNamespaces.xsi)
        ]
        var root = XMLElement("cp:coreProperties", namespaces, elements: children)
        if let source = try xmlPart(corePath, limits: limits)?.root {
            var before = DocumentProperties()
            Self.populateCoreProperties(from: source, into: &before)
            root = source
            guard Self.applyChanges(from: Self.buildCorePropertyElements(before), to: children, in: &root) else { return }
            for (name, value) in namespaces where root[attribute: name] == nil { root[attribute: name] = value }
        }
        try setXMLPart(corePath, contentType: OPCContentTypes.coreProperties, document: XMLDocument(root: root))
    }

    /// Replaces only the children that differ, so the source keeps what the model does not know. `false` when none does.
    private static func applyChanges(from old: [XMLElement], to new: [XMLElement], in root: inout XMLElement) -> Bool {
        let removed = old.filter { node in !new.contains { $0.localName == node.localName } }
        let changed = new.filter { !old.contains($0) }
        for node in removed + changed {
            let index = root.children.firstIndex {
                if case .element(let child) = $0 { child.localName == node.localName } else { false }
            }
            if let index { root.children.remove(at: index) }
            guard new.contains(node) else { continue }
            root.children.insert(.element(node), at: index ?? root.children.endIndex)
        }
        return !removed.isEmpty || !changed.isEmpty
    }

    private static func buildCorePropertyElements(_ props: DocumentProperties) -> [XMLElement] {
        var children: [XMLElement] = []
        if let title = props.title { children.append(XMLElement("dc:title", text: title)) }
        if let subject = props.subject { children.append(XMLElement("dc:subject", text: subject)) }
        if let author = props.author { children.append(XMLElement("dc:creator", text: author)) }
        if !props.keywords.isEmpty {
            children.append(XMLElement("cp:keywords", text: props.keywords.joined(separator: ", ")))
        }
        if let desc = props.description { children.append(XMLElement("dc:description", text: desc)) }
        if let lastMod = props.lastModifiedBy { children.append(XMLElement("cp:lastModifiedBy", text: lastMod)) }
        if let rev = props.revision { children.append(XMLElement("cp:revision", text: String(max(1, rev)))) }
        if let printed = props.lastPrinted {
            children.append(XMLElement("cp:lastPrinted", text: formatW3CDTF(printed)))
        }
        if let created = props.created {
            children.append(
                XMLElement("dcterms:created", [("xsi:type", "dcterms:W3CDTF")], text: formatW3CDTF(created))
            )
        }
        if let modified = props.modified {
            children.append(
                XMLElement("dcterms:modified", [("xsi:type", "dcterms:W3CDTF")], text: formatW3CDTF(modified))
            )
        }
        if let category = props.category { children.append(XMLElement("cp:category", text: category)) }
        if let status = props.contentStatus { children.append(XMLElement("cp:contentStatus", text: status)) }
        return children
    }

    private mutating func writeExtendedPropertiesPart(
        _ props: DocumentProperties,
        rootRels: [OPCRelationship],
        defaultApplication: String,
        limits: SecurityLimits
    ) throws(OfficeError) {
        let hasAppFields = props.company != nil || props.manager != nil
            || props.application != nil || props.appVersion != nil || props.totalEditingMinutes != nil
        let existingRel = Self.documentPropertyRelationship("/extended-properties", in: rootRels)
        guard hasAppFields || existingRel != nil else { return }

        let appPath = existingRel.map { Self.resolveTarget($0.target, relativeTo: "/") }
            ?? unusedPartPath(preferred: "/docProps/app.xml")
        if existingRel == nil {
            addRelationship(
                from: "/",
                type: OPCRelationshipTypes.extendedProperties,
                target: ZIPArchive.stripLeadingSlashes(appPath)
            )
        }
        let source = try xmlPart(appPath, limits: limits)?.root
        var before = DocumentProperties()
        if let source { Self.populateExtendedProperties(from: source, into: &before) }
        var appRoot = source ?? XMLElement(
            "Properties",
            [
                ("xmlns", OPCNamespaces.extendedProperties),
                ("xmlns:vt", Self.docPropsVTypesNamespace)
            ]
        )
        let application = props.application ?? (existingRel == nil ? defaultApplication : nil)
        let values: [(name: String, old: String?, new: String?)] = [
            ("Application", before.application, application),
            ("TotalTime", before.totalEditingMinutes.map(String.init), props.totalEditingMinutes.map { String(max(0, $0)) }),
            ("Manager", before.manager, props.manager),
            ("Company", before.company, props.company),
            ("AppVersion", before.appVersion, props.appVersion)
        ]
        let changes = values.filter { !$0.old.isExactly($0.new) }
        guard source == nil || !changes.isEmpty else { return }
        for change in changes { Self.upsertElementChild(change.name, value: change.new, in: &appRoot) }
        try setXMLPart(appPath, contentType: OPCContentTypes.extendedProperties, document: XMLDocument(root: appRoot))
    }

    package static func upsertElementChild(_ name: String, value: String?, in root: inout XMLElement) {
        let prefix = root.prefix.map { $0 + ":" } ?? ""
        let tagName = prefix + name
        if let idx = root.children.firstIndex(where: {
            if case .element(let el) = $0 { return el.localName == name }
            return false
        }) {
            if let value {
                root.children[idx] = .element(XMLElement(tagName, text: value))
            } else {
                root.children.remove(at: idx)
            }
        } else if let value {
            root.append(XMLElement(tagName, text: value))
        }
    }

    private mutating func writeCustomPropertiesPart(
        _ props: DocumentProperties,
        rootRels: [OPCRelationship],
        limits: SecurityLimits
    ) throws(OfficeError) {
        let existingRel = Self.documentPropertyRelationship("/custom-properties", in: rootRels)
        guard existingRel != nil || !props.customProperties.isEmpty else { return }
        let customPath = existingRel.map { Self.resolveTarget($0.target, relativeTo: "/") }
            ?? unusedPartPath(preferred: "/docProps/custom.xml")
        let source = existingRel == nil ? nil : try xmlPart(customPath, limits: limits)?.root
        let old = source?.elementChildren ?? []
        let properties = Self.customPropertyElements(props.customProperties, from: old, prefix: source?.prefix)
        guard properties != old else { return }
        if properties.isEmpty {
            removePart(customPath)
            if let existingRel { relationshipsByPart["/"]?.removeAll { $0.id == existingRel.id } }
            return
        }
        if existingRel == nil {
            addRelationship(
                from: "/", type: Self.customPropertiesRelType, target: ZIPArchive.stripLeadingSlashes(customPath)
            )
        }
        var root = source ?? XMLElement("Properties", [("xmlns", Self.customPropertiesNamespace)])
        if root[attribute: "xmlns:vt"] == nil { root[attribute: "xmlns:vt"] = Self.docPropsVTypesNamespace }
        root.children = properties.map { .element($0) }
        try setXMLPart(customPath, contentType: Self.customPropertiesContentType, document: XMLDocument(root: root))
    }

    /// The source elements with changed, new and removed values. Values of a type that the model cannot hold stay.
    private static func customPropertyElements(
        _ values: [String: DocumentProperties.CustomValue], from source: [XMLElement], prefix: String?
    ) -> [XMLElement] {
        var known: Set<String> = []
        var result = source.compactMap { node -> XMLElement? in
            guard node.localName == "property", let name = node.attribute(localName: "name"),
                  let old = node.elementChildren.first.flatMap(decodeCustomValue) else { return node }
            guard let value = values[name] else { return nil }
            known.insert(name)
            guard value != old else { return node }
            var copy = node
            copy[attribute: "linkTarget"] = nil
            copy.children = [.element(encodeCustomValue(value))]
            return copy
        }
        var next = max(2, nextNumber(after: result.compactMap { $0.attribute(localName: "pid").flatMap(Int.init) }))
        for name in values.keys.sorted() where !known.contains(name) {
            guard let value = values[name] else { continue }
            result.append(XMLElement(
                (prefix.map { $0 + ":" } ?? "") + "property",
                [("fmtid", "{D5CDD505-2E9C-101B-9397-08002B2CF9AE}"), ("pid", String(next)), ("name", name)],
                elements: [encodeCustomValue(value)]
            ))
            next += 1
        }
        return result
    }

    private static func encodeCustomValue(_ val: DocumentProperties.CustomValue) -> XMLElement {
        switch val {
        case .string(let str):
            return XMLElement("vt:lpwstr", text: str)
        case .integer(let intVal):
            let i64 = Int64(intVal)
            let intTag = (i64 < Int64(Int32.min) || i64 > Int64(Int32.max)) ? "vt:i8" : "vt:i4"
            return XMLElement(intTag, text: String(intVal))
        case .unsignedInteger(let uintVal):
            let uintTag = uintVal > UInt64(UInt32.max) ? "vt:ui8" : "vt:ui4"
            return XMLElement(uintTag, text: String(uintVal))
        case .double(let dbl):
            return XMLElement("vt:r8", text: dbl.isFinite ? String(dbl) : "0")
        case .boolean(let flag):
            return XMLElement("vt:bool", text: flag ? "true" : "false")
        case .date(let date):
            return XMLElement("vt:filetime", text: formatW3CDTF(date))
        }
    }

    // MARK: - Zero-Formatter W3CDTF (ISO 8601) Parser and Formatter

    package static func parseW3CDTF(_ string: String) -> Date? {
        let bytes = Array(string.utf8)
        var start = 0
        var end = bytes.count
        while start < end && isASCIIWhitespace(bytes[start]) { start += 1 }
        while end > start && isASCIIWhitespace(bytes[end - 1]) { end -= 1 }
        guard end - start >= 4 else { return nil }

        var cursor = start
        guard let datePart = parseW3CDateComponent(bytes, cursor: &cursor, end: end) else {
            return nil
        }
        if cursor == end {
            return Date(timeIntervalSince1970: TimeInterval(datePart.epochDays * 86_400))
        }

        let sep = bytes[cursor]
        guard sep == 0x54 || sep == 0x74 || sep == 0x20 else {
            return nil
        }
        cursor += 1

        guard let timePart = parseW3CTimeAndZone(bytes, cursor: &cursor, end: end),
              cursor == end else {
            return nil
        }

        let daySeconds = datePart.epochDays * 86_400
        let totalSeconds = Double(daySeconds + timePart.intraDaySeconds) + timePart.fracSeconds
        return Date(timeIntervalSince1970: totalSeconds)
    }

    private static func parseW3CDateComponent(
        _ bytes: [UInt8],
        cursor: inout Int,
        end: Int
    ) -> (epochDays: Int64, year: Int)? {
        var yearSign = 1
        if bytes[cursor] == 0x2D {
            yearSign = -1
            cursor += 1
        } else if bytes[cursor] == 0x2B {
            cursor += 1
        }
        guard let rawYear = parse4Digits(bytes, at: cursor, end: end) else { return nil }
        let year = rawYear * yearSign
        cursor += 4

        if cursor == end {
            guard let days = daysSince1970(year: year, month: 1, day: 1) else { return nil }
            return (days, year)
        }
        guard bytes[cursor] == 0x2D,
              let month = parse2Digits(bytes, at: cursor + 1, end: end),
              (1...12).contains(month) else {
            return nil
        }
        cursor += 3

        if cursor == end {
            guard let days = daysSince1970(year: year, month: month, day: 1) else { return nil }
            return (days, year)
        }
        guard bytes[cursor] == 0x2D,
              let day = parse2Digits(bytes, at: cursor + 1, end: end),
              let epochDays = daysSince1970(year: year, month: month, day: day) else {
            return nil
        }
        cursor += 3
        return (epochDays, year)
    }

    private static func parseW3CTimeAndZone(
        _ bytes: [UInt8],
        cursor: inout Int,
        end: Int
    ) -> (intraDaySeconds: Int64, fracSeconds: Double)? {
        guard let hour = parse2Digits(bytes, at: cursor, end: end), (0...24).contains(hour),
              cursor + 2 < end, bytes[cursor + 2] == 0x3A,
              let minute = parse2Digits(bytes, at: cursor + 3, end: end), (0...59).contains(minute) else {
            return nil
        }
        cursor += 5

        var second = 0
        var fracSeconds: Double = 0
        if cursor < end && bytes[cursor] == 0x3A {
            guard let sec = parse2Digits(bytes, at: cursor + 1, end: end), (0...60).contains(sec) else {
                return nil
            }
            second = sec
            cursor += 3

            if cursor < end && (bytes[cursor] == 0x2E || bytes[cursor] == 0x2C) {
                cursor += 1
                let fracStart = cursor
                var scale = 0.1
                while cursor < end, let d = asciiDigit(bytes[cursor]) {
                    fracSeconds += Double(d) * scale
                    scale *= 0.1
                    cursor += 1
                }
                guard cursor > fracStart else { return nil }
            }
        }

        // 24:00:00 is the end of the day and nothing later.
        guard hour < 24 || (minute == 0 && second == 0 && fracSeconds == 0) else { return nil }

        var tzOffsetSeconds = 0
        if cursor < end {
            guard let parsedOffset = parseW3CTimeZoneOffset(bytes, cursor: &cursor, end: end) else {
                return nil
            }
            tzOffsetSeconds = parsedOffset
        }

        let intraDaySeconds = Int64(hour * 3600 + minute * 60 + second - tzOffsetSeconds)
        return (intraDaySeconds, fracSeconds)
    }

    private static func parseW3CTimeZoneOffset(_ bytes: [UInt8], cursor: inout Int, end: Int) -> Int? {
        let tzByte = bytes[cursor]
        if tzByte == 0x5A || tzByte == 0x7A {
            cursor += 1
            return 0
        }
        guard tzByte == 0x2B || tzByte == 0x2D else { return nil }
        let tzSign = tzByte == 0x2D ? -1 : 1
        cursor += 1
        guard let tzHour = parse2Digits(bytes, at: cursor, end: end), (0...23).contains(tzHour) else {
            return nil
        }
        cursor += 2
        var tzMin = 0
        if cursor < end {
            if bytes[cursor] == 0x3A {
                cursor += 1
                guard let parsedMin = parse2Digits(bytes, at: cursor, end: end), (0...59).contains(parsedMin) else {
                    return nil
                }
                tzMin = parsedMin
                cursor += 2
            } else {
                guard let parsedMin = parse2Digits(bytes, at: cursor, end: end), (0...59).contains(parsedMin) else {
                    return nil
                }
                tzMin = parsedMin
                cursor += 2
            }
        }
        return tzSign * (tzHour * 3600 + tzMin * 60)
    }

    @inline(__always)
    private static func asciiDigit(_ byte: UInt8) -> Int? {
        guard byte >= 0x30 && byte <= 0x39 else { return nil }
        return Int(byte - 0x30)
    }

    @inline(__always)
    private static func parse2Digits(_ bytes: [UInt8], at pos: Int, end: Int) -> Int? {
        guard pos + 2 <= end,
              let d0 = asciiDigit(bytes[pos]),
              let d1 = asciiDigit(bytes[pos + 1]) else { return nil }
        return d0 * 10 + d1
    }

    @inline(__always)
    private static func parse4Digits(_ bytes: [UInt8], at pos: Int, end: Int) -> Int? {
        guard pos + 4 <= end,
              let d0 = asciiDigit(bytes[pos]),
              let d1 = asciiDigit(bytes[pos + 1]),
              let d2 = asciiDigit(bytes[pos + 2]),
              let d3 = asciiDigit(bytes[pos + 3]) else { return nil }
        return d0 * 1000 + d1 * 100 + d2 * 10 + d3
    }

    package static func formatW3CDTF(_ date: Date) -> String {
        let rawInterval = date.timeIntervalSince1970
        let clampedInterval: Double
        if !rawInterval.isFinite {
            clampedInterval = 0
        } else {
            clampedInterval = min(max(rawInterval, -62_135_596_800.0), 253_402_300_799.0)
        }
        let wholeSeconds = Int64(clampedInterval.rounded(.towardZero))
        var dayNumber = wholeSeconds / 86_400
        var secOfDay = Int(wholeSeconds % 86_400)
        if secOfDay < 0 {
            secOfDay += 86_400
            dayNumber -= 1
        }
        let hour = secOfDay / 3600
        let minute = (secOfDay % 3600) / 60
        let second = secOfDay % 60
        let (year, month, day) = civilFromDays(dayNumber)

        var out: [UInt8] = []
        out.reserveCapacity(20)
        if year < 0 {
            out.append(0x2D)
        }
        let absYear = abs(year)
        if absYear >= 10_000 {
            out.append(contentsOf: String(absYear).utf8)
        } else {
            append4Digits(absYear, into: &out)
        }
        out.append(0x2D)
        append2Digits(month, into: &out)
        out.append(0x2D)
        append2Digits(day, into: &out)
        out.append(0x54)
        append2Digits(hour, into: &out)
        out.append(0x3A)
        append2Digits(minute, into: &out)
        out.append(0x3A)
        append2Digits(second, into: &out)
        out.append(0x5A)
        return String(decoding: out, as: UTF8.self)
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    @inline(__always)
    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0) && ((year % 100 != 0) || (year % 400 == 0))
    }

    package static func daysSince1970(year: Int, month: Int, day: Int) -> Int64? {
        guard (1...12).contains(month), day >= 1 else { return nil }
        let monthLengths = [31, isLeapYear(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day <= monthLengths[month - 1] else { return nil }

        let adjYear = Int64(year - (month <= 2 ? 1 : 0))
        let era = (adjYear >= 0 ? adjYear : adjYear - 399) / 400
        let yoe = adjYear - era * 400
        let adjMonth = Int64(month + (month > 2 ? -3 : 9))
        let doy = (153 * adjMonth + 2) / 5 + Int64(day - 1)
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    package static func civilFromDays(_ daysSince1970: Int64) -> (year: Int, month: Int, day: Int) {
        let shifted = daysSince1970 + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let doe = shifted - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let yr = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = Int(doy - (153 * mp + 2) / 5 + 1)
        let month = Int(mp + (mp < 10 ? 3 : -9))
        let year = Int(yr + (month <= 2 ? 1 : 0))
        return (year, month, day)
    }

    @inline(__always)
    private static func append2Digits(_ val: Int, into out: inout [UInt8]) {
        out.append(UInt8(0x30 + ((val / 10) % 10)))
        out.append(UInt8(0x30 + (val % 10)))
    }

    @inline(__always)
    private static func append4Digits(_ val: Int, into out: inout [UInt8]) {
        out.append(UInt8(0x30 + ((val / 1000) % 10)))
        out.append(UInt8(0x30 + ((val / 100) % 10)))
        out.append(UInt8(0x30 + ((val / 10) % 10)))
        out.append(UInt8(0x30 + (val % 10)))
    }
}
