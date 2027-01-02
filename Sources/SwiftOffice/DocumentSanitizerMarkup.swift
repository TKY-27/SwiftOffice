import Foundation
import SwiftOfficeCore
import SwiftXLSX

// MARK: - Namespaces

/// Namespace names, not prefixes, identify markup: a producer may bind any prefix.
enum SanitizerNamespace {
    static let word: Set<String> = [
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main", "http://purl.oclc.org/ooxml/wordprocessingml/main"
    ]
    static let spreadsheet: Set<String> = [
        "http://schemas.openxmlformats.org/spreadsheetml/2006/main", "http://purl.oclc.org/ooxml/spreadsheetml/main"
    ]
    /// Everything whose `f` element holds a spreadsheet formula. `f` is a fraction in Office Math.
    static let formula: Set<String> = spreadsheet.union([
        "http://schemas.openxmlformats.org/drawingml/2006/chart", "http://purl.oclc.org/ooxml/drawingml/chart",
        "http://schemas.microsoft.com/office/drawing/2014/chartex", "http://schemas.microsoft.com/office/excel/2006/main"
    ])
    static let relationships: Set<String> = [
        OPCNamespaces.relationships, "http://purl.oclc.org/ooxml/officeDocument/relationships"
    ]
    static let vmlOffice = "urn:schemas-microsoft-com:office:office"

    /// Bindings in effect inside `element`; an unchanged dictionary is shared, not copied.
    static func scope(of element: CoreXMLElement, in outer: [String: String]) -> [String: String] {
        var scope = outer
        for attribute in element.attributes {
            if attribute.name == "xmlns" {
                scope[""] = attribute.value
            } else if attribute.prefix == "xmlns" {
                scope[attribute.localName] = attribute.value
            }
        }
        return scope
    }

    /// The children of `wrapper`, ready to take its place: they keep the prefixes that it declared.
    static func unwrappedChildren(of wrapper: CoreXMLElement) -> [SwiftOfficeCore.XMLChild] {
        let declarations = wrapper.attributes.filter(\.isNamespaceDeclaration)
        guard !declarations.isEmpty else { return wrapper.children }
        return wrapper.children.map { node in
            guard case .element(var child) = node else { return node }
            child.attributes += declarations.filter { declared in !child.attributes.contains { $0.name == declared.name } }
            return .element(child)
        }
    }

    static func name(of element: CoreXMLElement, in scope: [String: String]) -> String {
        scope[element.prefix ?? ""] ?? ""
    }
}

// MARK: - Decoys

/// The models look attributes and properties up by local name. `<w:vanish x:val="0"/>` would then read as visible,
/// although Office ignores `x:val` and hides the text. Removing such twins first keeps both readings the same.
enum SanitizerDecoys {
    private static let math: Set<String> = [
        "http://schemas.openxmlformats.org/officeDocument/2006/math", "http://purl.oclc.org/ooxml/officeDocument/math"
    ]
    private static let wordAttributes: Set<String> = ["val", "instr", "fldCharType", "type", "styleId", "default"]
    private static let slideAttributes: Set<String> = ["show", "action"]
    private static let wordProperties: Set<String> = [
        "rPr", "pPr", "trPr", "tcPr", "tblPr", "vanish", "webHidden", "hidden", "rStyle", "pStyle", "tblStyle", "basedOn", "del", "cellDel"
    ]

    /// Returns whether anything was removed.
    static func remove(from element: inout CoreXMLElement, scope outer: [String: String] = [:]) -> Bool {
        let scope = SanitizerNamespace.scope(of: element, in: outer)
        let namespace = SanitizerNamespace.name(of: element, in: scope)
        let isWord = SanitizerNamespace.word.contains(namespace)
        let before = element.attributes.count
        let attributes = element.attributes
        element.attributes.removeAll { attribute in
            guard !attribute.isNamespaceDeclaration else { return false }
            if !isWord { return attribute.prefix != nil && Self.slideAttributes.contains(attribute.localName) }
            guard Self.wordAttributes.contains(attribute.localName), !Self.isWordAttribute(attribute, scope) else { return false }
            return attribute.prefix != nil
                || attributes.contains { $0.localName == attribute.localName && Self.isWordAttribute($0, scope) }
        }
        var removed = element.attributes.count != before
        let ownsProperties = isWord || math.contains(namespace)
        element.children = element.children.compactMap { node in
            guard case .element(var child) = node else { return node }
            if ownsProperties, wordProperties.contains(child.localName) {
                let name = SanitizerNamespace.name(of: child, in: SanitizerNamespace.scope(of: child, in: scope))
                if !SanitizerNamespace.word.contains(name), !math.contains(name) {
                    removed = true
                    return nil
                }
            }
            if remove(from: &child, scope: scope) { removed = true }
            return .element(child)
        }
        return removed
    }

    private static func isWordAttribute(_ attribute: XMLAttribute, _ scope: [String: String]) -> Bool {
        attribute.prefix.flatMap { scope[$0] }.map(SanitizerNamespace.word.contains) ?? false
    }
}

// MARK: - Markup Scrubber

/// Removes links, active references and hidden workbook data from one XML part.
struct SanitizerMarkup {
    let options: SanitizeOptions
    /// IDs of this part's remaining relationships. A reference to any other one is lost, whoever removed it.
    let relationshipIDs: Set<String>
    /// Lowercased names of the remaining sheets when hidden content is stripped from a workbook.
    let sheetNames: Set<String>?
    let redactions: WorkbookRedactions

    private(set) var scrubbedDerivedCaches = 0
    private(set) var removedLinks = 0
    private(set) var removedHiddenItems = 0
    private(set) var changed = false
    private(set) var usedSharedStrings = Set<Int>()

    private var stripsHidden: Bool { options.removesHiddenContent }

    init(options: SanitizeOptions, relationshipIDs: Set<String>, sheetNames: Set<String>?, redactions: WorkbookRedactions) {
        self.options = options
        self.relationshipIDs = relationshipIDs
        self.sheetNames = sheetNames
        self.redactions = redactions
    }

    mutating func scrub(_ root: inout CoreXMLElement) {
        if options.removesExternalLinks, root.localName == "svg" {
            SanitizerSVG.scrub(&root)
            // Always written back, because the parser drops stylesheet instructions.
            changed = true
            return
        }
        scrubChildren(of: &root, scope: ["r": OPCNamespaces.relationships, "o": SanitizerNamespace.vmlOffice])
    }

    private enum Verdict {
        case keep, drop
        /// Replaces the element by its scrubbed children.
        case unwrap
        case replace(CoreXMLElement)
    }

    private mutating func scrubChildren(of element: inout CoreXMLElement, scope outer: [String: String]) {
        let scope = SanitizerNamespace.scope(of: element, in: outer)
        if options.removesMetadata { scrubMetadataAttributes(of: &element, scope: scope) }
        if options.removesExternalLinks { scrubAttributes(of: &element, scope: scope) }
        noteSharedString(element, scope: scope)
        guard !element.children.isEmpty else { return }

        var kept: [SwiftOfficeCore.XMLChild] = []
        kept.reserveCapacity(element.children.count)
        for node in element.children {
            guard case .element(var child) = node else {
                kept.append(node)
                continue
            }
            let childScope = SanitizerNamespace.scope(of: child, in: scope)
            var verdict = verdict(for: &child, in: element, scope: childScope)
            if case .replace(let replacement) = verdict {
                child = replacement
                changed = true
                verdict = .keep
            }
            if case .drop = verdict {
                changed = true
                continue
            }
            let hadElements = !child.elementChildren.isEmpty
            scrubChildren(of: &child, scope: scope)
            if case .unwrap = verdict {
                changed = true
                kept.append(contentsOf: SanitizerNamespace.unwrappedChildren(of: child))
            } else if hadElements && Self.isEmptied(child) {
                changed = true
            } else {
                kept.append(.element(child))
            }
        }
        element.children = kept
    }

    /// Containers that are invalid once their last entry is gone.
    private static let containers: Set<String> = [
        "hyperlinks", "oleObjects", "externalReferences", "definedNames", "dataValidations", "conditionalFormatting",
        "conditionalFormattings", "sparklines", "webPublishItems", "custShowLst", "custDataLst", "childTnLst", "ext", "extLst"
    ]

    private static func isEmptied(_ element: CoreXMLElement) -> Bool {
        if element.localName == "AlternateContent" { return element.elementChildren.allSatisfy { $0.elementChildren.isEmpty } }
        return containers.contains(element.localName) && element.elementChildren.isEmpty
    }

    private mutating func verdict(for child: inout CoreXMLElement, in parent: CoreXMLElement, scope: [String: String]) -> Verdict {
        // The path of the author's copy of a workbook sits in an extension namespace.
        if options.removesMetadata, child.localName == "absPath" { return .drop }
        let namespace = SanitizerNamespace.name(of: child, in: scope)
        if SanitizerNamespace.spreadsheet.contains(namespace), let verdict = workbookVerdict(for: &child) { return verdict }
        if options.removesMetadata, SanitizerNamespace.word.contains(namespace),
           ["rsids", "rsid", "printerSettings"].contains(child.localName) { return .drop }
        if stripsHidden {
            if child.localName == "docVars" || child.localName == "tags" && lostRelationship(child, scope: scope) {
                removedHiddenItems += 1
                return .drop
            }
            if child.localName == "custShow", child.firstChild(localName: "sldLst")?.elementChildren.isEmpty != false { return .drop }
        }
        if stripsHidden || options.removesExternalLinks { dropStaleChartCache(in: &child, namespace: namespace) }
        guard options.removesExternalLinks else { return .keep }
        if SanitizerNamespace.word.contains(namespace), let verdict = wordVerdict(for: &child, scope: scope) { return verdict }
        if SanitizerNamespace.formula.contains(namespace), let verdict = formulaVerdict(for: &child, in: parent) { return verdict }
        return linkVerdict(for: &child, in: parent, scope: scope)
    }

    static func stripHiddenDrawings(in parent: inout CoreXMLElement, removed: SheetRedactions?) -> Int {
        var count = 0
        let vmlGroup = parent.localName == "group"
        parent.children = parent.children.compactMap { node in
            guard case .element(var child) = node else { return node }
            if vmlGroup && hiddenVML(child) || hiddenDrawing(child, removed: removed) {
                count += 1
                return nil
            }
            if !child.children.isEmpty {
                let nested = stripHiddenDrawings(in: &child, removed: removed)
                // A partially redacted group can have an uneditable VML copy of all its original children.
                if nested > 0, child.localName == "AlternateContent" {
                    child.children.removeAll {
                        guard case .element(let item) = $0 else { return false }
                        return item.localName == "Fallback"
                    }
                }
                count += nested
            }
            return .element(child)
        }
        return count
    }

    private static func hiddenDrawing(_ child: CoreXMLElement, removed: SheetRedactions?) -> Bool {
        switch child.localName {
        case "AlternateContent":
            return child.children(localName: "Choice").contains { branch in
                branch.elementChildren.contains { item in
                    if item.localName == "r" { return item.elementChildren.contains { hiddenDrawing($0, removed: removed) } }
                    return hiddenDrawing(item, removed: removed)
                }
            }
        case "pict":
            return child.elementChildren.contains(where: hiddenVML)
        case "twoCellAnchor":
            if let removed, collapsed(child, removed: removed) { return true }
            fallthrough
        case "oneCellAnchor", "absoluteAnchor", "drawing", "graphic", "graphicData":
            return child.elementChildren.contains { hiddenDrawing($0, removed: removed) }
        case "inline", "anchor":
            if hidden(child.firstChild(localName: "docPr")) { return true }
            return child.elementChildren.contains { hiddenDrawing($0, removed: removed) }
        case "sp", "pic", "cxnSp", "graphicFrame", "grpSp", "contentPart", "wsp", "wgp":
            if hidden(child.firstChild(localName: "cNvPr")) { return true }
            return child.elementChildren.contains {
                $0.localName.hasPrefix("nv") && $0.localName.hasSuffix("Pr") && hidden($0.firstChild(localName: "cNvPr"))
            }
        default:
            return false
        }
    }

    private static func hiddenVML(_ shape: CoreXMLElement) -> Bool {
        let style = (shape[attribute: "style"] ?? "").lowercased().filter { !$0.isWhitespace }
        return style.split(separator: ";").contains { $0 == "visibility:hidden" || $0 == "visibility:hidden!important" }
    }

    private static func hidden(_ element: CoreXMLElement?) -> Bool {
        guard let mark = element?[attribute: "hidden"] else { return false }
        return ["1", "true", "on"].contains(mark.lowercased())
    }

    private static func collapsed(_ anchor: CoreXMLElement, removed: SheetRedactions) -> Bool {
        func value(_ point: CoreXMLElement, _ name: String) -> Int? {
            point.firstChild(localName: name).flatMap { Int($0.textContent.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        func address(_ point: CoreXMLElement) -> CellAddress? {
            guard let row = value(point, "row"), let col = value(point, "col"),
                  (0..<CellAddress.maxRow).contains(row), (0..<CellAddress.maxColumn).contains(col) else { return nil }
            return CellAddress(uncheckedRow: row + 1, column: col + 1)
        }
        guard let start = anchor.firstChild(localName: "from"), let end = anchor.firstChild(localName: "to"),
              let from = address(start), let to = address(end) else { return false }
        return removed.collapses(from: from, to: to, endsAtLeft: (value(end, "colOff") ?? 0) == 0,
                                 endsAtTop: (value(end, "rowOff") ?? 0) == 0)
    }

    // MARK: Workbook metadata and hidden names

    private mutating func workbookVerdict(for child: inout CoreXMLElement) -> Verdict? {
        if options.removesMetadata, child.localName == "fileSharing", child[attribute: "userName"] != nil {
            child.attributes.removeAll { $0.name == "userName" }
            changed = true
        }
        if stripsHidden, child.localName == "definedName",
           let hidden = child[attribute: "hidden"], hidden != "0", hidden != "false",
           child[attribute: "name"]?.lowercased().hasPrefix("_xlnm.") != true {
            removedHiddenItems += 1
            return .drop
        }
        return nil
    }

    private mutating func noteSharedString(_ element: CoreXMLElement, scope: [String: String]) {
        guard sheetNames != nil, element.localName == "c", element[attribute: "t"] == "s",
              SanitizerNamespace.spreadsheet.contains(SanitizerNamespace.name(of: element, in: scope)),
              let value = element.firstChild(localName: "v")?.textContent.trimmingCharacters(in: .whitespacesAndNewlines),
              let index = Int(value) else { return }
        usedSharedStrings.insert(index)
    }

    /// A chart keeps a copy of the values it last read, including values of removed sheets, rows and columns.
    private mutating func dropStaleChartCache(in element: inout CoreXMLElement, namespace: String) {
        guard SanitizerNamespace.formula.contains(namespace),
              let formula = element.firstChild(localName: "f")?.textContent else { return }
        let caches: Set<String> = ["strCache", "numCache", "multiLvlStrCache", "lvl"]
        guard element.elementChildren.contains(where: { caches.contains($0.localName) }) else { return }
        let external = DocumentSanitizer.spreadsheetFormulaHasExternalTarget(formula)
        let sheets = Self.sheetNames(in: formula).subtracting(["[0]"])
        let isMissing = !external && (sheetNames.map { !sheets.isSubset(of: $0) } ?? false)
        guard isMissing || redactions.affectsChart(formula) else { return }
        element.children = element.children.compactMap { node in
            guard case .element(var child) = node else { return node }
            if caches.contains(child.localName) { return nil }
            if isMissing, child.localName == "f" { child.children = [.text("#REF!")] }
            return .element(child)
        }
        removedHiddenItems += 1
        scrubbedDerivedCaches += 1
        changed = true
    }

    /// Lowercased sheet names used by a chart reference such as `('My Sheet'!$A$1,Data!$B$2)`.
    static func sheetNames(in formula: String) -> Set<String> {
        var names = Set<String>()
        var current = ""
        var quoted = false
        for character in formula {
            if character == "'" {
                // A doubled quote inside a quoted name toggles twice; the lookups below undouble it.
                quoted.toggle()
                current.append(character)
            } else if !quoted, character == "!" {
                var name = current
                if name.hasPrefix("'"), name.hasSuffix("'"), name.count > 1 {
                    name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
                }
                names.insert(name.lowercased())
                current = ""
            } else if !quoted, "(),;: ".contains(character) {
                current = ""
            } else {
                current.append(character)
            }
        }
        return names
    }

    // MARK: Word

    private static let droppedWordElements: Set<String> = [
        "attachedTemplate", "mailMerge", "frameset", "altChunk", "subDoc", "saveThroughXslt", "smartTagType"
    ]

    private mutating func wordVerdict(for child: inout CoreXMLElement, scope: [String: String]) -> Verdict? {
        if Self.droppedWordElements.contains(child.localName) { return .drop }
        if child.localName == "fldSimple", let code = child.attribute(localName: "instr"), UnsafeLinkDetector.wordFieldIsUnsafe(code) {
            removedLinks += 1
            return .unwrap
        }
        if child.localName == "hyperlink", lostRelationship(child, scope: scope) {
            return child.attribute(localName: "anchor") == nil ? .unwrap : .keep
        }
        return nil
    }

    // MARK: Formulas

    private static let formulaElements: Set<String> = [
        "f", "formula", "formula1", "formula2", "definedName", "calculatedColumnFormula", "totalsRowFormula", "oldFormula"
    ]
    /// Rules that mean nothing without their formula.
    private static let formulaOwners: Set<String> = ["dataValidation", "cfRule", "sparkline"]

    private mutating func formulaVerdict(for child: inout CoreXMLElement, in parent: CoreXMLElement) -> Verdict? {
        guard Self.formulaElements.contains(child.localName) || Self.formulaOwners.contains(child.localName) else { return nil }
        guard Self.readsExternalData(child) else { return nil }
        removedLinks += 1
        if child.localName == "f", parent.localName != "c" {
            child.children = [.text("#REF!")]
            return .replace(child)
        }
        return .drop
    }

    private static func readsExternalData(_ element: CoreXMLElement) -> Bool {
        if formulaElements.contains(element.localName), element.elementChildren.isEmpty {
            return DocumentSanitizer.spreadsheetFormulaHasExternalTarget(element.textContent)
        }
        if element.localName == "cfvo", let value = element[attribute: "val"],
           DocumentSanitizer.spreadsheetFormulaHasExternalTarget(value) {
            return true
        }
        return element.elementChildren.contains(where: readsExternalData)
    }

    // MARK: Links in any kind of part

    /// Elements that are invalid or meaningless once the relationship they name is gone.
    private static let relationshipCarriers: Set<String> = [
        "OLEObject", "oleObject", "videoFile", "audioFile", "quickTimeFile", "externalData", "htmlPubPr", "picture", "picAttrSrcUrl"
    ]

    private mutating func linkVerdict(for child: inout CoreXMLElement, in parent: CoreXMLElement, scope: [String: String]) -> Verdict {
        let lost = lostRelationship(child, scope: scope)
        switch child.localName {
        case "hlinkClick", "hlinkHover", "hlinkMouseOver":
            return isUnsafeLink(child, lostRelationship: lost, scope: scope) ? .drop : .keep
        case "hyperlink" where parent.localName == "hyperlinks":
            let location = child[attribute: "location"]
            let leavesWorkbook = location.map(DocumentSanitizer.spreadsheetFormulaHasExternalTarget) ?? false
            if leavesWorkbook { removedLinks += 1 }
            if leavesWorkbook || (lost && location == nil) { return .drop }
            if lost { child.attributes.removeAll { $0.hasLocalName("display") } }
        case "externalReferences", "webVideoPr", "webPublishItem", "schemaLibrary":
            return .drop
        case let name where name.hasPrefix("Fmla") && DocumentSanitizer.spreadsheetFormulaHasExternalTarget(child.textContent):
            // Form controls in VML: `x:FmlaMacro`, `x:FmlaLink` and others.
            removedLinks += 1
            return .drop
        case "OLEObject" where child[attribute: "Type"] == "Link", "oleObject" where child[attribute: "link"] != nil:
            if !lost { removedLinks += 1 }
            return .drop
        case "audio":
            // The sound of a slide animation. Its target is invalid without the file.
            let target = child.firstChild(localName: "cMediaNode")?.firstChild(localName: "tgtEl")?.firstChild(localName: "sndTgt")
            if let target, lostRelationship(target, scope: scope) { return .drop }
        case "media" where lost && child.attribute(localName: "embed") == nil:
            return .drop
        case "graphicFrame":
            guard let object = Self.linkedObject(in: child) else { break }
            // The cached picture of a linked object may stay on the slide.
            return object.firstChild(localName: "pic").map { .replace($0) } ?? .drop
        case let name where lost && Self.relationshipCarriers.contains(name):
            return .drop
        default:
            break
        }
        return .keep
    }

    private static func linkedObject(in element: CoreXMLElement) -> CoreXMLElement? {
        if element.localName == "oleObj" { return element.firstChild(localName: "link") == nil ? nil : element }
        return element.elementChildren.lazy.compactMap(linkedObject).first
    }

    private mutating func isUnsafeLink(_ link: CoreXMLElement, lostRelationship lost: Bool, scope: [String: String]) -> Bool {
        if lost { return true }
        let id = link.attributes.first { Self.isRelationshipReference($0, scope: scope) }?.value ?? ""
        guard let action = link[attribute: "action"], !action.isEmpty else { return id.isEmpty }
        // Only links inside the presentation still have a relationship here.
        if !id.isEmpty, action.lowercased() == "ppaction://hlinksldjump" { return false }
        guard UnsafeLinkDetector.isUnsafeActionURI(action) else { return false }
        removedLinks += 1
        return true
    }

    // MARK: Attributes

    /// Attributes that name a resource directly instead of through a relationship.
    private static let addressAttributes: Set<String> = ["src", "href", "althref", "invalidurl"]
    private static let formulaAttributes: Set<String> = [
        "textlink", "macro", "fmlaLink", "fmlaRange", "fmlaMacro", "fmlaGroup", "fmlaTxbx", "linkedCell", "listFillRange"
    ]
    private static let queryAttributes: Set<String> = ["connectionId", "queryTableFieldId"]

    /// The numbers of Word's editing sessions, which tie documents and authors together, and references to removed printer settings.
    private mutating func scrubMetadataAttributes(of element: inout CoreXMLElement, scope: [String: String]) {
        let before = element.attributes.count
        let isPageSetup = element.localName == "pageSetup"
        element.attributes.removeAll { attribute in
            if isPageSetup, isLost(attribute, scope: scope) { return true }
            return attribute.localName.hasPrefix("rsid") && SanitizerNamespace.word.contains(attribute.prefix.flatMap { scope[$0] } ?? "")
        }
        if element.attributes.count != before { changed = true }
    }

    private mutating func scrubAttributes(of element: inout CoreXMLElement, scope: [String: String]) {
        let before = element.attributes.count
        let isTable = element.localName == "table" || element.localName == "tableColumn"
        var links = 0
        element.attributes.removeAll { attribute in
            guard !attribute.isNamespaceDeclaration else { return false }
            if isLost(attribute, scope: scope) { return true }
            let name = attribute.localName
            let isAddress = Self.addressAttributes.contains(name.lowercased())
                && !attribute.value.isEmpty && !attribute.value.hasPrefix("#")
            let isFormula = Self.formulaAttributes.contains(name)
                && DocumentSanitizer.spreadsheetFormulaHasExternalTarget(attribute.value)
            if isAddress || isFormula {
                links += 1
                return true
            }
            if isTable {
                return Self.queryAttributes.contains(name) || (name == "tableType" && attribute.value == "queryTable")
            }
            return false
        }
        removedLinks += links
        if element.attributes.count != before { changed = true }
    }

    private func lostRelationship(_ element: CoreXMLElement, scope: [String: String]) -> Bool {
        element.attributes.contains { isLost($0, scope: scope) }
    }

    private func isLost(_ attribute: XMLAttribute, scope: [String: String]) -> Bool {
        !attribute.value.isEmpty && !relationshipIDs.contains(attribute.value) && Self.isRelationshipReference(attribute, scope: scope)
    }

    static func isRelationshipReference(_ attribute: XMLAttribute, scope: [String: String]) -> Bool {
        guard let prefix = attribute.prefix, prefix != "xmlns", let namespace = scope[prefix] else { return false }
        return SanitizerNamespace.relationships.contains(namespace)
            || (namespace == SanitizerNamespace.vmlOffice && attribute.localName == "relid")
    }
}

// MARK: - SVG

enum SanitizerSVG {
    private static let droppedElements: Set<String> = ["script", "foreignobject", "handler", "listener", "iframe", "object", "embed"]
    private static let rasterPrefixes = ["data:image/png", "data:image/jpeg", "data:image/jpg", "data:image/gif", "data:image/webp"]

    /// Keeps drawing content; removes scripts, event handlers and every reference that leaves the file.
    static func scrub(_ element: inout CoreXMLElement, scope outer: [String: String] = [:], cleanImages: Bool = false) {
        element.attributes.removeAll { attribute in
            let name = attribute.localName.lowercased()
            if attribute.isNamespaceDeclaration { return false }
            if name.hasPrefix("on") || name == "base" { return true }
            if name == "href" || name == "src" { return !isLocal(attribute.value, cleanImages: cleanImages) }
            return stylesReachOutside(attribute.value, cleanImages: cleanImages)
        }
        let scope = SanitizerNamespace.scope(of: element, in: outer)
        element.children = element.children.compactMap { node in
            guard case .element(var child) = node else { return node }
            let name = child.localName.lowercased()
            let namespace = SanitizerNamespace.name(of: child, in: SanitizerNamespace.scope(of: child, in: scope))
            if droppedElements.contains(name) || namespace == "http://www.w3.org/1999/xhtml" { return nil }
            if name == "style", stylesReachOutside(child.textContent, cleanImages: cleanImages) { return nil }
            // An animation can set an address after the file is opened.
            if child.attribute(localName: "attributeName")?.lowercased().hasSuffix("href") == true { return nil }
            scrub(&child, scope: scope, cleanImages: cleanImages)
            return .element(child)
        }
    }

    private static func isLocal(_ address: String, cleanImages: Bool) -> Bool {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cleanImages && trimmed.hasPrefix("data:image/svg+xml;base64,") { return true }
        return trimmed.hasPrefix("#") || rasterPrefixes.contains { trimmed.hasPrefix($0) }
    }

    private static func stylesReachOutside(_ css: String, cleanImages: Bool) -> Bool {
        let compact = css.lowercased().filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
        // A backslash can spell `url` or `@import` in escapes, and a comment can split them.
        if compact.contains("@import") || compact.contains("\\") && compact.contains("(") || compact.contains("/*") { return true }
        // These take an address without `url()`.
        if compact.contains("image-set(") || compact.contains("image(") || compact.contains("src(") { return true }
        return compact.components(separatedBy: "url(").dropFirst().contains {
            !$0.hasPrefix("#") && !(cleanImages && isLocal($0, cleanImages: true))
        }
    }
}
