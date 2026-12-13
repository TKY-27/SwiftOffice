import Foundation

/// Standard, extended, and custom document properties stored across OOXML packages
/// (`docProps/core.xml`, `docProps/app.xml`, and `docProps/custom.xml`).
public struct DocumentProperties: Sendable, Hashable, Codable {
    public enum CustomValue: Sendable, Hashable, Codable {
        case string(String)
        case integer(Int)
        case double(Double)
        case boolean(Bool)
        case date(Date)
    }

    public var title: String?
    public var subject: String?
    public var author: String?
    public var lastModifiedBy: String?
    public var keywords: [String]
    public var description: String?
    public var category: String?
    public var contentStatus: String?
    public var revision: Int?
    public var company: String?
    public var manager: String?
    public var application: String?
    public var appVersion: String?
    public var totalEditingMinutes: Int?
    public var created: Date?
    public var modified: Date?
    public var lastPrinted: Date?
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
}

extension OPCPackage {
    public static let customPropertiesNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/custom-properties"
    public static let docPropsVTypesNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"
    public static let customPropertiesRelType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/custom-properties"
    public static let customPropertiesContentType = "application/vnd.openxmlformats-officedocument.custom-properties+xml"

    /// Reads Core, Extended, and Custom document properties from the package.
    public func readDocumentProperties(limits: SecurityLimits = .standard) throws(OfficeError) -> DocumentProperties {
        var props = DocumentProperties()
        let rootRels = relationships(for: "/")

        func resolvedPart(matching suffix: String, fallback: String) -> String {
            if let rel = rootRels.first(where: { !$0.isExternal && $0.type.hasSuffix(suffix) }) {
                return Self.resolveTarget(rel.target, relativeTo: "/")
            }
            return fallback
        }

        func nonEmpty(_ text: String?) -> String? {
            guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }

        let corePath = resolvedPart(matching: "/core-properties", fallback: "/docProps/core.xml")
        if let coreDoc = try xmlPart(corePath, limits: limits) {
            let root = coreDoc.root
            props.title = nonEmpty(root.firstChild(localName: "title")?.textContent)
            props.subject = nonEmpty(root.firstChild(localName: "subject")?.textContent)
            props.author = nonEmpty(root.firstChild(localName: "creator")?.textContent)
            props.lastModifiedBy = nonEmpty(root.firstChild(localName: "lastModifiedBy")?.textContent)
            props.description = nonEmpty(root.firstChild(localName: "description")?.textContent)
            props.category = nonEmpty(root.firstChild(localName: "category")?.textContent)
            props.contentStatus = nonEmpty(root.firstChild(localName: "contentStatus")?.textContent)
            if let revText = nonEmpty(root.firstChild(localName: "revision")?.textContent) {
                props.revision = Int(revText)
            }
            if let kwElement = root.firstChild(localName: "keywords") {
                let values = kwElement.children(localName: "value").compactMap { nonEmpty($0.textContent) }
                if !values.isEmpty {
                    props.keywords = values
                } else if let raw = nonEmpty(kwElement.textContent) {
                    props.keywords = raw
                        .split(whereSeparator: { $0 == "," || $0 == ";" })
                        .compactMap { nonEmpty(String($0)) }
                }
            }
            if let created = nonEmpty(root.firstChild(localName: "created")?.textContent) {
                props.created = Self.parseW3CDTF(created)
            }
            if let modified = nonEmpty(root.firstChild(localName: "modified")?.textContent) {
                props.modified = Self.parseW3CDTF(modified)
            }
            if let printed = nonEmpty(root.firstChild(localName: "lastPrinted")?.textContent) {
                props.lastPrinted = Self.parseW3CDTF(printed)
            }
        }

        let appPath = resolvedPart(matching: "/extended-properties", fallback: "/docProps/app.xml")
        if let appDoc = try xmlPart(appPath, limits: limits) {
            let root = appDoc.root
            props.company = nonEmpty(root.firstChild(localName: "Company")?.textContent)
            props.manager = nonEmpty(root.firstChild(localName: "Manager")?.textContent)
            props.application = nonEmpty(root.firstChild(localName: "Application")?.textContent)
            props.appVersion = nonEmpty(root.firstChild(localName: "AppVersion")?.textContent)
            if let totalTime = nonEmpty(root.firstChild(localName: "TotalTime")?.textContent) {
                props.totalEditingMinutes = Int(totalTime)
            }
        }

        let customPath = resolvedPart(matching: "/custom-properties", fallback: "/docProps/custom.xml")
        if let customDoc = try xmlPart(customPath, limits: limits) {
            for prop in customDoc.root.children(localName: "property") {
                guard let name = prop.attribute(localName: "name"), !name.isEmpty,
                      let valNode = prop.elementChildren.first else { continue }
                let text = valNode.textContent
                switch valNode.localName {
                case "lpwstr", "lpstr", "bstr":
                    props.customProperties[name] = .string(text)
                case "i1", "i2", "i4", "i8", "int", "ui1", "ui2", "ui4", "ui8", "uint":
                    if let v = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        props.customProperties[name] = .integer(v)
                    }
                case "r4", "r8", "decimal":
                    if let v = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), v.isFinite {
                        props.customProperties[name] = .double(v)
                    }
                case "bool":
                    let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    props.customProperties[name] = .boolean(lower == "true" || lower == "1")
                case "filetime", "date":
                    if let d = Self.parseW3CDTF(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        props.customProperties[name] = .date(d)
                    }
                default:
                    props.customProperties[name] = .string(text)
                }
            }
        }

        return props
    }

    /// Writes Core, Extended, and Custom document properties into the package, preserving existing app metrics.
    public mutating func writeDocumentProperties(
        _ props: DocumentProperties,
        defaultApplication: String = "SwiftOffice",
        limits: SecurityLimits = .standard
    ) throws(OfficeError) {
        let rootRels = relationships(for: "/")

        // 1. Core properties
        let hasCoreFields = props.title != nil || props.subject != nil || props.author != nil
            || props.lastModifiedBy != nil || !props.keywords.isEmpty || props.description != nil
            || props.category != nil || props.contentStatus != nil || props.revision != nil
            || props.created != nil || props.modified != nil || props.lastPrinted != nil
        let existingCoreRel = rootRels.first { !$0.isExternal && $0.type.hasSuffix("/core-properties") }
        if hasCoreFields || existingCoreRel != nil {
            let corePath = existingCoreRel.map { Self.resolveTarget($0.target, relativeTo: "/") } ?? "/docProps/core.xml"
            if existingCoreRel == nil {
                addRelationship(
                    from: "/",
                    type: OPCRelationshipTypes.coreProperties,
                    target: ZIPArchive.stripLeadingSlashes(corePath)
                )
            }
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
                children.append(XMLElement("cp:lastPrinted", text: Self.formatW3CDTF(printed)))
            }
            if let created = props.created {
                children.append(XMLElement("dcterms:created", [("xsi:type", "dcterms:W3CDTF")], text: Self.formatW3CDTF(created)))
            }
            if let modified = props.modified {
                children.append(XMLElement("dcterms:modified", [("xsi:type", "dcterms:W3CDTF")], text: Self.formatW3CDTF(modified)))
            }
            if let category = props.category { children.append(XMLElement("cp:category", text: category)) }
            if let status = props.contentStatus { children.append(XMLElement("cp:contentStatus", text: status)) }

            let root = XMLElement(
                "cp:coreProperties",
                [
                    ("xmlns:cp", OPCNamespaces.coreProperties),
                    ("xmlns:dc", OPCNamespaces.dc),
                    ("xmlns:dcterms", OPCNamespaces.dcterms),
                    ("xmlns:dcmitype", "http://purl.org/dc/dcmitype/"),
                    ("xmlns:xsi", OPCNamespaces.xsi)
                ],
                elements: children
            )
            try setXMLPart(corePath, contentType: OPCContentTypes.coreProperties, document: XMLDocument(root: root))
        }

        // 2. Extended properties (merge into existing app.xml if present so format-specific fields survive)
        let hasAppFields = props.company != nil || props.manager != nil
            || props.application != nil || props.appVersion != nil || props.totalEditingMinutes != nil
        let existingAppRel = rootRels.first { !$0.isExternal && $0.type.hasSuffix("/extended-properties") }
        if hasAppFields || existingAppRel != nil {
            let appPath = existingAppRel.map { Self.resolveTarget($0.target, relativeTo: "/") } ?? "/docProps/app.xml"
            if existingAppRel == nil {
                addRelationship(
                    from: "/",
                    type: OPCRelationshipTypes.extendedProperties,
                    target: ZIPArchive.stripLeadingSlashes(appPath)
                )
            }
            var appRoot = (try? xmlPart(appPath, limits: limits))?.root ?? XMLElement(
                "Properties",
                [
                    ("xmlns", OPCNamespaces.extendedProperties),
                    ("xmlns:vt", Self.docPropsVTypesNamespace)
                ]
            )
            func upsertAppChild(_ name: String, value: String?) {
                let prefix = appRoot.prefix.map { $0 + ":" } ?? ""
                let tagName = prefix + name
                if let idx = appRoot.children.firstIndex(where: {
                    if case .element(let el) = $0 { return el.localName == name }
                    return false
                }) {
                    if let value {
                        appRoot.children[idx] = .element(XMLElement(tagName, text: value))
                    }
                } else if let value {
                    appRoot.append(XMLElement(tagName, text: value))
                }
            }
            upsertAppChild("Application", value: props.application ?? (existingAppRel == nil ? defaultApplication : nil))
            if let total = props.totalEditingMinutes { upsertAppChild("TotalTime", value: String(max(0, total))) }
            if let manager = props.manager { upsertAppChild("Manager", value: manager) }
            if let company = props.company { upsertAppChild("Company", value: company) }
            if let version = props.appVersion { upsertAppChild("AppVersion", value: version) }
            try setXMLPart(appPath, contentType: OPCContentTypes.extendedProperties, document: XMLDocument(root: appRoot))
        }

        // 3. Custom properties (`docProps/custom.xml`)
        let existingCustomRel = rootRels.first { !$0.isExternal && $0.type.hasSuffix("/custom-properties") }
        if !props.customProperties.isEmpty {
            let customPath = existingCustomRel.map { Self.resolveTarget($0.target, relativeTo: "/") } ?? "/docProps/custom.xml"
            if existingCustomRel == nil {
                addRelationship(
                    from: "/",
                    type: Self.customPropertiesRelType,
                    target: ZIPArchive.stripLeadingSlashes(customPath)
                )
            }
            let fmtid = "{D5CDD505-2E9C-101B-9397-08002B2CF9AE}"
            var pid = 2
            var propElements: [XMLElement] = []
            for key in props.customProperties.keys.sorted() {
                guard let val = props.customProperties[key] else { continue }
                let valueEl: XMLElement
                switch val {
                case .string(let s): valueEl = XMLElement("vt:lpwstr", text: s)
                case .integer(let i): valueEl = XMLElement("vt:i4", text: String(i))
                case .double(let d): valueEl = XMLElement("vt:r8", text: d.isFinite ? String(d) : "0")
                case .boolean(let b): valueEl = XMLElement("vt:bool", text: b ? "true" : "false")
                case .date(let d): valueEl = XMLElement("vt:filetime", text: Self.formatW3CDTF(d))
                }
                propElements.append(XMLElement(
                    "property",
                    [("fmtid", fmtid), ("pid", String(pid)), ("name", key)],
                    elements: [valueEl]
                ))
                pid += 1
            }
            let customRoot = XMLElement(
                "Properties",
                [
                    ("xmlns", Self.customPropertiesNamespace),
                    ("xmlns:vt", Self.docPropsVTypesNamespace)
                ],
                elements: propElements
            )
            try setXMLPart(customPath, contentType: Self.customPropertiesContentType, document: XMLDocument(root: customRoot))
        } else if let existingCustomRel {
            let customPath = Self.resolveTarget(existingCustomRel.target, relativeTo: "/")
            parts[customPath] = nil
            overrideContentTypes[customPath] = nil
            relationshipsByPart["/"]?.removeAll { $0.id == existingCustomRel.id }
        }
    }

    public static func parseW3CDTF(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: trimmed) { return d }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return d }
        let dateOnly = ISO8601DateFormatter()
        dateOnly.formatOptions = [.withFullDate]
        if trimmed.count == 10, let d = dateOnly.date(from: trimmed) { return d }
        if !trimmed.hasSuffix("Z") && !trimmed.dropFirst(10).contains(where: { "+-".contains($0) }) {
            if let d = isoFrac.date(from: trimmed + "Z") ?? iso.date(from: trimmed + "Z") { return d }
        }
        return nil
    }

    public static func formatW3CDTF(_ date: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = TimeZone(secondsFromGMT: 0)
        return iso.string(from: date)
    }
}
