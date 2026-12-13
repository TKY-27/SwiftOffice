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
            if let rel = rootRels.first(where: { !$0.isExternal && !Self.hasURIScheme($0.target) && $0.type.hasSuffix(suffix) }) {
                let target = Self.resolveTarget(rel.target, relativeTo: "/")
                if target != "/" {
                    return target
                }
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
                    if let val = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        props.customProperties[name] = .integer(val)
                    }
                case "r4", "r8", "decimal":
                    if let val = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), val.isFinite {
                        props.customProperties[name] = .double(val)
                    }
                case "bool":
                    let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    props.customProperties[name] = .boolean(lower == "true" || lower == "1")
                case "filetime", "date":
                    if let parsed = Self.parseW3CDTF(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        props.customProperties[name] = .date(parsed)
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
        let existingCoreRel = rootRels.first { !$0.isExternal && !Self.hasURIScheme($0.target) && $0.type.hasSuffix("/core-properties") }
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
        let existingAppRel = rootRels.first { !$0.isExternal && !Self.hasURIScheme($0.target) && $0.type.hasSuffix("/extended-properties") }
        if hasAppFields || existingAppRel != nil {
            let appPath = existingAppRel.map { Self.resolveTarget($0.target, relativeTo: "/") } ?? "/docProps/app.xml"
            if existingAppRel == nil {
                addRelationship(
                    from: "/",
                    type: OPCRelationshipTypes.extendedProperties,
                    target: ZIPArchive.stripLeadingSlashes(appPath)
                )
            }
            var appRoot = try xmlPart(appPath, limits: limits)?.root ?? XMLElement(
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
        let existingCustomRel = rootRels.first { !$0.isExternal && !Self.hasURIScheme($0.target) && $0.type.hasSuffix("/custom-properties") }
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
                case .string(let str):
                    valueEl = XMLElement("vt:lpwstr", text: str)
                case .integer(let intVal):
                    let intTag = (intVal < Int(Int32.min) || intVal > Int(Int32.max)) ? "vt:i8" : "vt:i4"
                    valueEl = XMLElement(intTag, text: String(intVal))
                case .double(let dbl):
                    valueEl = XMLElement("vt:r8", text: dbl.isFinite ? String(dbl) : "0")
                case .boolean(let flag):
                    valueEl = XMLElement("vt:bool", text: flag ? "true" : "false")
                case .date(let date):
                    valueEl = XMLElement("vt:filetime", text: Self.formatW3CDTF(date))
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
            removePart(customPath)
            if let rootKey = Self.existingCaseInsensitiveKey(for: "/", in: relationshipsByPart) {
                relationshipsByPart[rootKey]?.removeAll { $0.id == existingCustomRel.id }
            }
        }
    }

    // MARK: - Zero-Formatter Pure-Swift W3CDTF (ISO 8601) Parser & Formatter

    public static func parseW3CDTF(_ string: String) -> Date? {
        let bytes = Array(string.utf8)
        var start = 0
        var end = bytes.count
        while start < end && isASCIIWhitespace(bytes[start]) { start += 1 }
        while end > start && isASCIIWhitespace(bytes[end - 1]) { end -= 1 }
        let len = end - start
        guard len >= 4 else { return nil }

        func digit(_ pos: Int) -> Int? {
            let b = bytes[pos]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            return Int(b - 0x30)
        }

        func parse2(_ pos: Int) -> Int? {
            guard pos + 2 <= end, let d0 = digit(pos), let d1 = digit(pos + 1) else { return nil }
            return d0 * 10 + d1
        }

        func parse4(_ pos: Int) -> Int? {
            guard pos + 4 <= end,
                  let d0 = digit(pos), let d1 = digit(pos + 1),
                  let d2 = digit(pos + 2), let d3 = digit(pos + 3) else { return nil }
            return d0 * 1000 + d1 * 100 + d2 * 10 + d3
        }

        var cursor = start
        var yearSign = 1
        if bytes[cursor] == 0x2D { // '-'
            yearSign = -1
            cursor += 1
        } else if bytes[cursor] == 0x2B { // '+'
            cursor += 1
        }
        guard let rawYear = parse4(cursor) else { return nil }
        let year = rawYear * yearSign
        cursor += 4

        if cursor == end {
            guard let days = daysSince1970(year: year, month: 1, day: 1) else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(days * 86_400))
        }

        guard bytes[cursor] == 0x2D, let month = parse2(cursor + 1), (1...12).contains(month) else {
            return nil
        }
        cursor += 3

        if cursor == end {
            guard let days = daysSince1970(year: year, month: month, day: 1) else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(days * 86_400))
        }

        guard bytes[cursor] == 0x2D, let day = parse2(cursor + 1) else {
            return nil
        }
        cursor += 3
        guard let epochDays = daysSince1970(year: year, month: month, day: day) else {
            return nil
        }

        if cursor == end {
            return Date(timeIntervalSince1970: TimeInterval(epochDays * 86_400))
        }

        let sep = bytes[cursor]
        guard sep == 0x54 || sep == 0x74 || sep == 0x20 else { // 'T', 't', ' '
            return nil
        }
        cursor += 1

        guard let hour = parse2(cursor), (0...23).contains(hour),
              cursor + 2 < end, bytes[cursor + 2] == 0x3A,
              let minute = parse2(cursor + 3), (0...59).contains(minute) else {
            return nil
        }
        cursor += 5

        var second = 0
        var fracSeconds: Double = 0
        if cursor < end && bytes[cursor] == 0x3A {
            guard let sec = parse2(cursor + 1), (0...60).contains(sec) else { return nil }
            second = sec
            cursor += 3

            if cursor < end && (bytes[cursor] == 0x2E || bytes[cursor] == 0x2C) { // '.' or ','
                cursor += 1
                let fracStart = cursor
                var scale = 0.1
                while cursor < end, let d = digit(cursor) {
                    fracSeconds += Double(d) * scale
                    scale *= 0.1
                    cursor += 1
                }
                guard cursor > fracStart else { return nil }
            }
        }

        var tzOffsetSeconds = 0
        if cursor < end {
            let tzByte = bytes[cursor]
            if tzByte == 0x5A || tzByte == 0x7A { // 'Z' or 'z'
                cursor += 1
            } else if tzByte == 0x2B || tzByte == 0x2D {
                let tzSign = tzByte == 0x2D ? -1 : 1
                cursor += 1
                guard let tzHour = parse2(cursor), (0...23).contains(tzHour) else { return nil }
                cursor += 2
                var tzMin = 0
                if cursor < end {
                    if bytes[cursor] == 0x3A {
                        cursor += 1
                    }
                    if cursor < end {
                        guard let parsedMin = parse2(cursor), (0...59).contains(parsedMin) else { return nil }
                        tzMin = parsedMin
                        cursor += 2
                    }
                }
                tzOffsetSeconds = tzSign * (tzHour * 3600 + tzMin * 60)
            } else {
                return nil
            }
        }

        guard cursor == end else { return nil }
        let totalSeconds = Double(epochDays * 86_400 + hour * 3600 + minute * 60 + second - tzOffsetSeconds) + fracSeconds
        return Date(timeIntervalSince1970: totalSeconds)
    }

    public static func formatW3CDTF(_ date: Date) -> String {
        let wholeSeconds = Int64(date.timeIntervalSince1970.rounded(.towardZero))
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

    private static func daysSince1970(year: Int, month: Int, day: Int) -> Int? {
        guard (1...12).contains(month), day >= 1 else { return nil }
        let monthLengths = [31, isLeapYear(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day <= monthLengths[month - 1] else { return nil }

        let adjYear = year - (month <= 2 ? 1 : 0)
        let era = (adjYear >= 0 ? adjYear : adjYear - 399) / 400
        let yoe = adjYear - era * 400
        let adjMonth = month + (month > 2 ? -3 : 9)
        let doy = (153 * adjMonth + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func civilFromDays(_ daysSince1970: Int64) -> (year: Int, month: Int, day: Int) {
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
