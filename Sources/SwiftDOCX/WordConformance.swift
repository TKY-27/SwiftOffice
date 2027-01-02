import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// Repairs ECMA-376 5th Ed. schema violations that producers such as Pages and python-docx leave
/// in parts `WordDocument` patches in place for text-only edits (unedited imports stay
/// byte-for-byte by contract). Only parts with a detected violation are rewritten.
enum WordConformance {
    /// Prefixes that only ever carry attribute-level extensions and must be declared ignorable
    /// (MCE §10.2) for strict ECMA-376 consumers. Shape prefixes (`wps`, `wpg`) are excluded:
    /// Word wraps those in `mc:AlternateContent` instead.
    private static let attributeExtensionPrefixes: Set<String> = ["w14", "w15", "wp14"]
    private static let extensionMarkers: [Data] = ["w14:", "w15:", "w16", "wp14:"].map { Data($0.utf8) }
    private static let elementRepairMarkers: [Data] = ["pgMar", "miterlimit", "roundrect", "lrBt"].map { Data($0.utf8) }

    /// Repairs the main document and its related WordprocessingML parts in place.
    @discardableResult
    static func repair(
        _ package: inout OPCPackage,
        mainPath: String,
        limits: SecurityLimits,
        skipping alreadyRepairedCanons: Set<String> = []
    ) throws(OfficeError) -> Bool {
        var changed = false
        var paths = [(mainPath, "document")]
        var seen = WordPartRole.reservedPaths(in: package, mainPath: mainPath)
        for rel in package.relationships(for: mainPath) {
            guard let role = WordPartRole(rel), role != .theme else { continue }
            let path = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
            let key = OPCPackage.canonicalKey(path)
            guard !key.hasPrefix("/customxml/"), seen.insert(key).inserted else { continue }
            paths.append((path, role.rootName))
        }
        for (path, name) in paths {
            if !alreadyRepairedCanons.isEmpty,
               alreadyRepairedCanons.contains(OPCPackage.canonicalKey(OPCPackage.normalizePartPath(path))) {
                continue
            }
            guard let bytes = try package.partData(path, limits: limits) else { continue }
            let isSettings = name == "settings"
            let mayNeedRepair = isSettings
                || (elementRepairMarkers + extensionMarkers).contains { bytes.range(of: $0) != nil }
            guard mayNeedRepair else { continue }
            var document = try XMLTreeParser.parse(bytes, partName: path, limits: limits)
            guard document.root.localName == name, repairRoot(&document.root, isSettings: isSettings) else { continue }
            try package.setXMLPart(path, contentType: nil, document: document)
            changed = true
        }
        return changed
    }

    @discardableResult
    static func repairRoot(_ root: inout SwiftOfficeCore.XMLElement, isSettings: Bool) -> Bool {
        guard WordSchema.isWordRoot(root) else { return false }
        var partChanged = declareIgnorableExtensions(on: &root)
        partChanged = repairElements(in: &root) || partChanged
        if isSettings { partChanged = normalizeSettings(&root) || partChanged }
        return partChanged
    }

    /// Adds root-declared extension prefixes that are used in the part to `mc:Ignorable`.
    static func declareIgnorableExtensions(on root: inout SwiftOfficeCore.XMLElement) -> Bool {
        // A part made of extension markup, such as `commentsExtended.xml`, must not ignore itself.
        guard root.prefix.map({ !attributeExtensionPrefixes.contains($0) && !$0.hasPrefix("w16") }) ?? true else { return false }
        let ignorableIndex = root.attributes.firstIndex { $0.hasLocalName("Ignorable") }
        var tokens = ignorableIndex.map {
            root.attributes[$0].value.split(whereSeparator: \.isWhitespace).map(String.init)
        } ?? []
        var candidateExtensions = Set<String>()
        for attr in root.attributes where attr.prefix == "xmlns" {
            let nsPrefix = attr.localName
            let isExtension = attributeExtensionPrefixes.contains(nsPrefix) || nsPrefix.hasPrefix("w16")
            if isExtension, !tokens.contains(nsPrefix) {
                candidateExtensions.insert(nsPrefix)
            }
        }
        guard !candidateExtensions.isEmpty else { return false }
        var used = Set<String>()
        collectPrefixes(in: root, targets: candidateExtensions, into: &used)
        let missing = used.sorted()
        guard !missing.isEmpty else { return false }
        tokens += missing
        if root.attributes.firstIndex(where: { $0.name == "xmlns:mc" }) == nil {
            root.attributes.append(SwiftOfficeCore.XMLAttribute("xmlns:mc", OPCNamespaces.markupCompatibility))
        }
        let value = tokens.joined(separator: " ")
        if let ignorableIndex {
            root.attributes[ignorableIndex].value = value
        } else {
            root.attributes.append(SwiftOfficeCore.XMLAttribute("mc:Ignorable", value))
        }
        return true
    }

    /// Applies element-local repairs depth-first; returns whether anything changed.
    private static func repairElements(
        in element: inout SwiftOfficeCore.XMLElement, inheriting parent: [String: String] = [:]
    ) -> Bool {
        let scope = MarkupCompatibility.collectNamespaces(on: element, inheriting: parent)
        let uri = scope[element.prefix ?? ""].map(OPCPackage.transitionalAddress)
        var changed = false
        if uri == WordNamespaces.w {
            changed = addMissingGutter(to: &element, scope: scope)
            changed = convertLegacyTextDirection(on: &element, scope: scope) || changed
        } else if uri == WordSchema.vmlNamespace {
            changed = convertPercentMiterLimit(on: &element)
            changed = convertRoundRectAdjustment(on: &element) || changed
        }
        for index in element.children.indices {
            guard case .element(var child) = element.children[index] else { continue }
            if repairElements(in: &child, inheriting: scope) {
                element.children[index] = .element(child)
                changed = true
            }
        }
        return changed
    }

    /// `CT_PageMar/@w:gutter` is `use="required"`; Pages omits it.
    private static func addMissingGutter(to element: inout SwiftOfficeCore.XMLElement, scope: [String: String]) -> Bool {
        guard element.localName == "pgMar", element.attribute(localName: "gutter") == nil else { return false }
        let prefix = element.prefix ?? "w"
        if element.prefix == nil, scope["w"] != scope[""] { element[attribute: "xmlns:w"] = scope[""] }
        element[attribute: "\(prefix):gutter"] = "0"
        return true
    }

    /// VML `v:stroke/@miterlimit` is `xs:decimal`; Pages writes a percentage such as `"400.0%"`.
    private static func convertPercentMiterLimit(on element: inout SwiftOfficeCore.XMLElement) -> Bool {
        guard element.localName == "stroke",
              let index = element.attributes.firstIndex(where: { $0.name == "miterlimit" }),
              element.attributes[index].value.hasSuffix("%"),
              let percent = Double(element.attributes[index].value.dropLast()),
              percent.isFinite else { return false }
        let ratio = percent / 100
        if ratio == ratio.rounded(), abs(ratio) < 1e15 {
            element.attributes[index].value = String(Int(ratio))
        } else {
            element.attributes[index].value = String(ratio)
        }
        return true
    }

    /// `v:roundrect` has no `adj` attribute; Pages writes the corner radius there in 1/21600
    /// units of the shorter side, which is exactly VML's `arcsize` fraction.
    private static func convertRoundRectAdjustment(on element: inout SwiftOfficeCore.XMLElement) -> Bool {
        guard element.localName == "roundrect",
              let index = element.attributes.firstIndex(where: { $0.name == "adj" }) else { return false }
        let rawAdjustment = Double(element.attributes[index].value) ?? 0
        let adjustment = rawAdjustment.isFinite ? rawAdjustment : 0
        element.attributes.remove(at: index)
        if element.attributes.contains(where: { $0.name == "arcsize" }) { return true }
        let fraction: Double = min(1, max(0, adjustment / 21_600))
        let rounded: Double = (fraction * 10_000).rounded() / 10_000
        element.attributes.append(SwiftOfficeCore.XMLAttribute("arcsize", String(rounded)))
        return true
    }

    /// `lrBt` is not an `ST_TextDirection` value; producers that write it mean `btLr`.
    private static func convertLegacyTextDirection(
        on element: inout SwiftOfficeCore.XMLElement, scope: [String: String]
    ) -> Bool {
        guard element.localName == "textDirection",
              let index = element.attributes.firstIndex(where: {
                  $0.localName == "val" && $0.value == "lrBt" && $0.prefix.flatMap { scope[$0] }
                      .map(OPCPackage.transitionalAddress) == WordNamespaces.w
              })
        else { return false }
        element.attributes[index].value = "btLr"
        return true
    }

    private static func normalizeSettings(_ root: inout SwiftOfficeCore.XMLElement) -> Bool {
        var normalized = WordSchema.normalizedRoot(root)
        let before = normalized.elementChildren
        WordSchema.normalizeSettingsRoot(&normalized)
        guard normalized.elementChildren != before else { return false }
        root = normalized
        return true
    }

    private static func collectPrefixes(
        in element: SwiftOfficeCore.XMLElement,
        targets: Set<String>,
        into set: inout Set<String>
    ) {
        if set.count == targets.count { return }
        if let prefix = element.prefix, targets.contains(prefix) { set.insert(prefix) }
        for attr in element.attributes {
            if let prefix = attr.prefix, prefix != "xmlns", targets.contains(prefix) { set.insert(prefix) }
        }
        for case .element(let child) in element.children {
            if set.count == targets.count { return }
            collectPrefixes(in: child, targets: targets, into: &set)
        }
    }
}
