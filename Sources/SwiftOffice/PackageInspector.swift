import Foundation
import SwiftOfficeCore

private typealias XMLElement = SwiftOfficeCore.XMLElement

public struct PackageInspectionReport: Sendable, Hashable, Codable {
    public let isCFBContainer: Bool
    public let isEncryptedOOXML: Bool
    public let partCount: Int
    public let parts: [String]
    public let externalTargets: [String]
    public let hasVBAMacros: Bool
    public let hasActiveXOrOLE: Bool
    public let hasCustomXML: Bool
    public let digitalSignatureParts: [String]
    public let verifiedSignatureDigests: Int
    public let failedSignatureDigests: Int
    public let detectedFormat: String?
    public let encryptionMetadata: EncryptionMetadata?
    public let verifiedSignatures: Int
    public let failedSignatures: Int
    public let signerSubjects: [String]

    public init(
        isCFBContainer: Bool,
        isEncryptedOOXML: Bool,
        partCount: Int,
        parts: [String],
        externalTargets: [String],
        hasVBAMacros: Bool,
        hasActiveXOrOLE: Bool,
        hasCustomXML: Bool,
        digitalSignatureParts: [String],
        verifiedSignatureDigests: Int,
        failedSignatureDigests: Int,
        detectedFormat: String? = nil,
        encryptionMetadata: EncryptionMetadata? = nil,
        verifiedSignatures: Int = 0,
        failedSignatures: Int = 0,
        signerSubjects: [String] = []
    ) {
        self.isCFBContainer = isCFBContainer
        self.isEncryptedOOXML = isEncryptedOOXML
        self.partCount = partCount
        self.parts = parts
        self.externalTargets = externalTargets
        self.hasVBAMacros = hasVBAMacros
        self.hasActiveXOrOLE = hasActiveXOrOLE
        self.hasCustomXML = hasCustomXML
        self.digitalSignatureParts = digitalSignatureParts
        self.verifiedSignatureDigests = verifiedSignatureDigests
        self.failedSignatureDigests = failedSignatureDigests
        self.detectedFormat = detectedFormat
        self.encryptionMetadata = encryptionMetadata
        self.verifiedSignatures = verifiedSignatures
        self.failedSignatures = failedSignatures
        self.signerSubjects = signerSubjects
    }
}

extension OfficeDocument {
    public static func inspect(
        data: Data,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> PackageInspectionReport {
        try PackageInspector.inspect(data: data, limits: limits)
    }
}

// MARK: - W3C Canonical XML 1.0 & ECMA-376 §13.2.4.24 RelationshipTransform

package enum XMLCanonicalizer {
    private static let xmlNS = "http://www.w3.org/XML/1998/namespace"
    package static let c14n10URI = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315"
    package static let c14n10WithCommentsURI = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315#WithComments"
    package static let excC14NURI = "http://www.w3.org/2001/10/xml-exc-c14n#"
    package static let excC14NWithCommentsURI = "http://www.w3.org/2001/10/xml-exc-c14n#WithComments"
    package static let relationshipTransformURI = "http://schemas.openxmlformats.org/package/2006/RelationshipTransform"

    /// Returns `true` for Exclusive C14N 1.0 (without comments), `false` for Inclusive C14N 1.0 (without comments),
    /// and `nil` for unsupported/comment-preserving transforms.
    package static func supportedExclusiveFlag(for algorithmURI: String) -> Bool? {
        switch algorithmURI.trimmingCharacters(in: .whitespacesAndNewlines) {
        case c14n10URI: return false
        case excC14NURI: return true
        default: return nil
        }
    }

    package static func canonicalize(
        _ element: SwiftOfficeCore.XMLElement,
        inheritedNamespaces: [String: String] = [:],
        exclusive: Bool = false,
        inclusivePrefixes: Set<String> = []
    ) -> Data {
        var out = ""
        var inScope: [String: String] = ["": "", "xml": xmlNS]
        for (prefix, uri) in inheritedNamespaces where prefix != "xml" {
            inScope[prefix] = uri
        }
        let renderedAtStart: [String: String] = ["": "", "xml": xmlNS]
        renderElement(
            element,
            inScope: inScope,
            rendered: renderedAtStart,
            exclusive: exclusive,
            inclusivePrefixes: inclusivePrefixes,
            into: &out
        )
        return Data(out.utf8)
    }

    package static func canonicalizeDocument(
        _ data: Data,
        exclusive: Bool = false,
        inclusivePrefixes: Set<String> = [],
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        let doc = try XMLTreeParser.parse(data, partName: "c14n", limits: limits)
        return canonicalize(doc.root, exclusive: exclusive, inclusivePrefixes: inclusivePrefixes)
    }

    package static func collectNamespaceBindings(
        on element: SwiftOfficeCore.XMLElement,
        into map: inout [String: String]
    ) {
        for attr in element.attributes where attr.isNamespaceDeclaration {
            if attr.name == "xmlns" {
                map[""] = attr.value
            } else if attr.name.hasPrefix("xmlns:") {
                let prefix = String(attr.name.dropFirst(6))
                if prefix != "xml" { map[prefix] = attr.value }
            }
        }
    }

    package static func applyRelationshipTransform(
        relsData: Data,
        transformElement: SwiftOfficeCore.XMLElement,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        let doc = try XMLTreeParser.parse(relsData, partName: "relationships.rels", limits: limits)
        var allowedIDs = Set<String>()
        var allowedTypes = Set<String>()
        collectTransformCriteria(from: transformElement, ids: &allowedIDs, types: &allowedTypes)

        var matched: [(id: String, element: XMLElement)] = []
        for child in doc.root.elementChildren where child.localName == "Relationship" {
            guard let id = child.attribute(localName: "Id"),
                  let relType = child.attribute(localName: "Type"),
                  let target = child.attribute(localName: "Target"),
                  allowedIDs.contains(id) || allowedTypes.contains(relType) else {
                continue
            }
            let targetMode = child.attribute(localName: "TargetMode") ?? "Internal"
            let normalized = XMLElement(
                "Relationship",
                attributes: [
                    XMLAttribute("Id", id),
                    XMLAttribute("Target", target),
                    XMLAttribute("TargetMode", targetMode),
                    XMLAttribute("Type", relType)
                ],
                children: []
            )
            matched.append((id, normalized))
        }
        matched.sort { $0.id < $1.id }
        let root = XMLElement(
            "Relationships",
            attributes: [XMLAttribute("xmlns", OPCNamespaces.packageRelationships)],
            children: matched.map { .element($0.element) }
        )
        return canonicalize(root)
    }

    private static func collectTransformCriteria(
        from element: XMLElement,
        ids: inout Set<String>,
        types: inout Set<String>
    ) {
        for child in element.elementChildren {
            switch child.localName {
            case "RelationshipReference":
                if let srcID = child.attribute(localName: "SourceId"), !srcID.isEmpty {
                    ids.insert(srcID)
                }
            case "RelationshipsGroupReference":
                if let srcType = child.attribute(localName: "SourceType")
                    ?? child.attribute(localName: "RelationshipType"),
                   !srcType.isEmpty {
                    types.insert(srcType)
                }
            default:
                collectTransformCriteria(from: child, ids: &ids, types: &types)
            }
        }
    }

    private static func renderElement(
        _ element: XMLElement,
        inScope parentScope: [String: String],
        rendered parentRendered: [String: String],
        exclusive: Bool,
        inclusivePrefixes: Set<String>,
        into out: inout String
    ) {
        var currentScope = parentScope
        collectNamespaceBindings(on: element, into: &currentScope)

        var visiblyUsed = Set<String>()
        if exclusive {
            visiblyUsed.insert(element.prefix ?? "")
            for attr in element.attributes where !attr.isNamespaceDeclaration {
                if let pfx = attr.prefix { visiblyUsed.insert(pfx) }
            }
            visiblyUsed.formUnion(inclusivePrefixes)
        }

        var nextRendered = parentRendered
        var nsDecls: [(prefix: String, uri: String)] = []
        for (prefix, uri) in currentScope where prefix != "xml" {
            if exclusive && !visiblyUsed.contains(prefix) { continue }
            let prevURI = parentRendered[prefix] ?? ""
            if uri != prevURI && !(prefix.isEmpty && uri.isEmpty && prevURI.isEmpty) {
                nsDecls.append((prefix, uri))
                nextRendered[prefix] = uri
            }
        }
        nsDecls.sort { lhs, rhs in
            lhs.prefix.isEmpty != rhs.prefix.isEmpty ? lhs.prefix.isEmpty : lhs.prefix < rhs.prefix
        }

        var regularAttrs: [(nsURI: String, local: String, qname: String, value: String)] = []
        for attr in element.attributes where !attr.isNamespaceDeclaration {
            let nsURI = attr.prefix.map { $0 == "xml" ? xmlNS : (currentScope[$0] ?? "") } ?? ""
            regularAttrs.append((nsURI, attr.localName, attr.name, normalizeLineEndings(attr.value)))
        }
        regularAttrs.sort { lhs, rhs in
            lhs.nsURI != rhs.nsURI ? lhs.nsURI < rhs.nsURI : lhs.local < rhs.local
        }

        out.append("<")
        out.append(element.name)
        for decl in nsDecls {
            out.append(decl.prefix.isEmpty ? " xmlns=\"" : " xmlns:\(decl.prefix)=\"")
            appendEscapedAttribute(decl.uri, into: &out)
            out.append("\"")
        }
        for attr in regularAttrs {
            out.append(" \(attr.qname)=\"")
            appendEscapedAttribute(attr.value, into: &out)
            out.append("\"")
        }
        out.append(">")

        for child in element.children {
            switch child {
            case .text(let str):
                appendEscapedText(normalizeLineEndings(str), into: &out)
            case .element(let childEl):
                renderElement(
                    childEl,
                    inScope: currentScope,
                    rendered: nextRendered,
                    exclusive: exclusive,
                    inclusivePrefixes: inclusivePrefixes,
                    into: &out
                )
            }
        }
        out.append("</\(element.name)>")
    }

    private static func normalizeLineEndings(_ str: String) -> String {
        if !str.utf8.contains(0x0D) { return str }
        return str.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private static func appendEscapedAttribute(_ str: String, into out: inout String) {
        for scalar in str.unicodeScalars {
            switch scalar.value {
            case 0x26: out.append("&amp;")
            case 0x3C: out.append("&lt;")
            case 0x22: out.append("&quot;")
            case 0x09: out.append("&#x9;")
            case 0x0A: out.append("&#xA;")
            case 0x0D: out.append("&#xD;")
            default: out.unicodeScalars.append(scalar)
            }
        }
    }

    private static func appendEscapedText(_ str: String, into out: inout String) {
        for scalar in str.unicodeScalars {
            switch scalar.value {
            case 0x26: out.append("&amp;")
            case 0x3C: out.append("&lt;")
            case 0x3E: out.append("&gt;")
            case 0x0D: out.append("&#xD;")
            default: out.unicodeScalars.append(scalar)
            }
        }
    }
}

// MARK: - Forensic CFB & Cryptographic XML-DSig Package Inspector

enum PackageInspector {
    static func inspect(data: Data, limits: SecurityLimits) throws(OfficeError) -> PackageInspectionReport {
        if CFBContainer.hasCFBSignature(data) {
            return try inspectCFBContainer(data: data, limits: limits)
        }
        var rawArchive: ZIPArchive?
        if data.starts(with: [0x50, 0x4B]) {
            let archive = try ZIPArchive(data: data, limits: limits)
            rawArchive = archive
            if let odfFormat = OpenDocumentCodec.detect(in: archive, limits: limits) {
                let entryPaths = archive.entries.map(\.path).sorted()
                let hasODFMacros = entryPaths.contains { path in
                    let clean = path.replacingOccurrences(of: "\\", with: "/")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                    return clean == "basic" || clean == "scripts"
                        || clean.hasPrefix("basic/") || clean.hasPrefix("scripts/")
                }
                return PackageInspectionReport(
                    isCFBContainer: false,
                    isEncryptedOOXML: false,
                    partCount: entryPaths.count,
                    parts: entryPaths,
                    externalTargets: [],
                    hasVBAMacros: hasODFMacros,
                    hasActiveXOrOLE: entryPaths.contains { $0.lowercased().hasPrefix("object ") },
                    hasCustomXML: false,
                    digitalSignatureParts: entryPaths.filter { $0.lowercased().contains("documentsignatures") },
                    verifiedSignatureDigests: 0,
                    failedSignatureDigests: 0,
                    detectedFormat: odfFormat.rawValue
                )
            }
        }

        let package = try OPCPackage(data: data, limits: limits)
        let parts = package.partPaths.sorted()
        let detectedFmt: String? = if package.hasPart("/xl/workbook.bin") {
            "xlsb"
        } else {
            (try? package.officeVariant())?.rawValue
        }
        let sigParts = parts.filter { isSignatureXML($0) }
        let outcome = try verifySignatures(sigParts, in: package, rawArchive: rawArchive, limits: limits)
        let hasVBA = package.containsMacroPayloadPartsOrRelationships()
            || parts.contains { hasMacroIndicator($0, in: package) }
        return PackageInspectionReport(
            isCFBContainer: false,
            isEncryptedOOXML: false,
            partCount: parts.count,
            parts: parts,
            externalTargets: collectExternalTargets(from: package, parts: parts),
            hasVBAMacros: hasVBA,
            hasActiveXOrOLE: parts.contains { hasActiveXOrOLEIndicator($0, in: package) },
            hasCustomXML: parts.contains { hasCustomXMLIndicator($0, in: package) },
            digitalSignatureParts: sigParts,
            verifiedSignatureDigests: outcome.verifiedDigests,
            failedSignatureDigests: outcome.failedDigests,
            detectedFormat: detectedFmt,
            encryptionMetadata: nil,
            verifiedSignatures: outcome.verifiedSignatures,
            failedSignatures: outcome.failedSignatures,
            signerSubjects: outcome.signerSubjects
        )
    }

    // MARK: - OLE2 / CFB Inspection

    private static func inspectCFBContainer(
        data: Data,
        limits: SecurityLimits
    ) throws(OfficeError) -> PackageInspectionReport {
        let isEncryptedOOXML = OOXMLCrypto.isEncryptedOOXML(data, limits: limits)
        let encMeta = isEncryptedOOXML ? (try? OOXMLCrypto.inspect(data, limits: limits)) : nil
        let cfb = try CFBContainer(data: data, limits: limits)
        let streams = cfb.allStreamPaths.sorted()
        let rootLower = Set(cfb.rootEntryNames.map { $0.lowercased() })

        let detectedFormat: String
        if isEncryptedOOXML {
            detectedFormat = "encrypted-ooxml"
        } else if rootLower.contains("workbook") || rootLower.contains("book") {
            detectedFormat = "xls"
        } else if rootLower.contains("worddocument") {
            detectedFormat = "doc"
        } else if rootLower.contains("powerpoint document") {
            detectedFormat = "ppt"
        } else {
            detectedFormat = "cfb"
        }

        let hasVBA = OfficeDocument.cfbHasVBAMacros(cfb, rootLower: rootLower)
        let hasOLE = rootLower.contains("objectpool")
            || rootLower.contains("mbd")
            || streams.contains { path in
                let lower = path.lowercased()
                return lower.contains("ole10native")
                    || lower.contains("\u{0001}ole")
                    || lower.hasPrefix("objectpool/")
                    || lower.hasPrefix("mbd/")
            }

        let sigStreams = streams.filter { path in
            let lower = path.lowercased()
            return lower.contains("digitalsignature") || lower.contains("_xmlsignatures")
        }

        return PackageInspectionReport(
            isCFBContainer: true,
            isEncryptedOOXML: isEncryptedOOXML,
            partCount: streams.count,
            parts: streams,
            externalTargets: [],
            hasVBAMacros: hasVBA,
            hasActiveXOrOLE: hasOLE,
            hasCustomXML: false,
            digitalSignatureParts: sigStreams,
            verifiedSignatureDigests: 0,
            failedSignatureDigests: 0,
            detectedFormat: detectedFormat,
            encryptionMetadata: encMeta
        )
    }

    // MARK: - OPC Indicator Classification

    private static func trimSlash(_ path: String) -> String {
        path.hasPrefix("/") ? String(path.dropFirst()) : path
    }

    private static func isSignatureXML(_ part: String) -> Bool {
        let lower = trimSlash(part).lowercased()
        return lower.hasPrefix("_xmlsignatures/") && lower.hasSuffix(".xml")
    }

    private static func hasMacroIndicator(_ part: String, in package: OPCPackage) -> Bool {
        let lower = trimSlash(part).lowercased()
        let ctype = package.contentType(forPart: part)?.lowercased() ?? ""
        return lower.contains("vbaproject") || lower.contains("macrosheets/") || ctype.contains("vbaproject")
    }

    private static func hasActiveXOrOLEIndicator(_ part: String, in package: OPCPackage) -> Bool {
        let lower = trimSlash(part).lowercased()
        let ctype = package.contentType(forPart: part)?.lowercased() ?? ""
        return lower.contains("activex/") || lower.contains("embeddings/")
            || lower.contains("oleobject") || ctype.contains("activex") || ctype.contains("oleobject")
    }

    private static func hasCustomXMLIndicator(_ part: String, in package: OPCPackage) -> Bool {
        let lower = trimSlash(part).lowercased()
        let ctype = package.contentType(forPart: part)?.lowercased() ?? ""
        return lower.hasPrefix("customxml/") || lower.contains("/customxml/") || ctype.contains("customxml")
    }

    private static func collectExternalTargets(from package: OPCPackage, parts: [String]) -> [String] {
        var targets = Set<String>()
        for rel in package.relationships(for: "/") where rel.isExternal { targets.insert(rel.target) }
        for part in parts {
            for rel in package.relationships(for: part) where rel.isExternal { targets.insert(rel.target) }
        }
        return targets.sorted()
    }

    private static func requiredMainDocumentParts(in package: OPCPackage) -> Set<String> {
        var required = Set<String>()
        for rel in package.relationships(for: "/") where !rel.isExternal {
            if rel.type == OPCRelationshipTypes.officeDocument
                || rel.type == "http://purl.oclc.org/ooxml/officeDocument/relationships/officeDocument" {
                required.insert(OPCPackage.normalizePartPath(rel.target).lowercased())
            }
        }
        if required.isEmpty {
            for candidate in ["/word/document.xml", "/xl/workbook.xml", "/xl/workbook.bin", "/ppt/presentation.xml"]
            where package.hasPart(candidate) {
                required.insert(candidate)
            }
        }
        for part in package.partPaths {
            let lower = OPCPackage.normalizePartPath(part).lowercased()
            let isSheet = (lower.hasPrefix("/xl/worksheets/")
                || lower.hasPrefix("/xl/macrosheets/")
                || lower.hasPrefix("/xl/dialogsheets/"))
                && (lower.hasSuffix(".xml") || lower.hasSuffix(".bin"))
            let isSlide = lower.hasPrefix("/ppt/slides/") && lower.hasSuffix(".xml")
            let isWordSubpart = lower == "/word/footnotes.xml"
                || lower == "/word/endnotes.xml"
                || (lower.hasPrefix("/word/header") && lower.hasSuffix(".xml"))
                || (lower.hasPrefix("/word/footer") && lower.hasSuffix(".xml"))
            if isSheet || isSlide || isWordSubpart || hasMacroIndicator(part, in: package) {
                required.insert(lower)
            }
        }
        return required
    }
}

// MARK: - Cryptographic XML-DSig Verification

extension PackageInspector {
    private struct SignatureVerificationOutcome {
        var verifiedDigests = 0
        var failedDigests = 0
        var verifiedSignatures = 0
        var failedSignatures = 0
        var signerSubjects: [String] = []
    }

    private struct IndexedObject {
        var element: XMLElement
        var inheritedNamespaces: [String: String]
    }

    private static func verifySignatures(
        _ sigParts: [String],
        in package: OPCPackage,
        rawArchive: ZIPArchive?,
        limits: SecurityLimits
    ) throws(OfficeError) -> SignatureVerificationOutcome {
        var outcome = SignatureVerificationOutcome()
        let requiredMainParts = requiredMainDocumentParts(in: package)
        for sigPart in sigParts {
            guard let sigData = try loadPart(sigPart, from: package, rawArchive: rawArchive, limits: limits),
                  let xmlDoc = try? XMLTreeParser.parse(sigData, partName: sigPart, limits: limits) else {
                outcome.failedSignatures += 1
                outcome.failedDigests += 1
                continue
            }
            try verifySingleSignatureDocument(
                root: xmlDoc.root,
                requiredMainParts: requiredMainParts,
                in: package,
                rawArchive: rawArchive,
                limits: limits,
                outcome: &outcome
            )
        }
        return outcome
    }

    private static func verifySingleSignatureDocument(
        root: XMLElement,
        requiredMainParts: Set<String>,
        in package: OPCPackage,
        rawArchive: ZIPArchive?,
        limits: SecurityLimits,
        outcome: inout SignatureVerificationOutcome
    ) throws(OfficeError) {
        var rootNS: [String: String] = [:]
        let sigElement: XMLElement
        if root.localName == "Signature" {
            sigElement = root
        } else {
            XMLCanonicalizer.collectNamespaceBindings(on: root, into: &rootNS)
            guard let found = root.firstChild(localName: "Signature") else {
                outcome.failedSignatures += 1
                outcome.failedDigests += 1
                return
            }
            sigElement = found
        }

        var sigNS = rootNS
        XMLCanonicalizer.collectNamespaceBindings(on: sigElement, into: &sigNS)

        var objectsByID: [String: IndexedObject] = [:]
        var hasDuplicateID = false
        indexElementsWithID(in: sigElement, inheritedNS: sigNS, into: &objectsByID, hasDuplicateID: &hasDuplicateID)
        if hasDuplicateID {
            outcome.failedSignatures += 1
            outcome.failedDigests += 1
            return
        }

        guard let signedInfo = sigElement.firstChild(localName: "SignedInfo") else {
            outcome.failedSignatures += 1
            outcome.failedDigests += 1
            return
        }

        let directRefs = signedInfo.children(localName: "Reference")
        var localVerified = 0
        var localFailed = 0
        var coveredParts = Set<String>()
        var visitedFragments = Set<String>()
        var authenticatedObjects: [XMLElement] = []

        if directRefs.isEmpty {
            localFailed += 1
        } else {
            for ref in directRefs {
                try evaluateReference(
                    ref,
                    objectsByID: objectsByID,
                    in: package,
                    rawArchive: rawArchive,
                    limits: limits,
                    visitedFragments: &visitedFragments,
                    coveredParts: &coveredParts,
                    authenticatedObjects: &authenticatedObjects,
                    verifiedCount: &localVerified,
                    failedCount: &localFailed
                )
            }
        }
        outcome.verifiedDigests += localVerified
        outcome.failedDigests += localFailed

        let coversMain = !requiredMainParts.isEmpty && requiredMainParts.isSubset(of: coveredParts)
        verifyCryptographicSignature(
            sigElement: sigElement,
            signedInfo: signedInfo,
            sigNS: sigNS,
            authenticatedObjects: authenticatedObjects,
            localFailed: localFailed,
            coversMainDocument: coversMain,
            outcome: &outcome
        )
    }

    private static func verifyCryptographicSignature(
        sigElement: XMLElement,
        signedInfo: XMLElement,
        sigNS: [String: String],
        authenticatedObjects: [XMLElement],
        localFailed: Int,
        coversMainDocument: Bool,
        outcome: inout SignatureVerificationOutcome
    ) {
        let sigMethodElem = signedInfo.firstChild(localName: "SignatureMethod")
        let sigValElem = sigElement.firstChild(localName: "SignatureValue")
        let hasCrypto = sigMethodElem != nil
            || sigValElem != nil
            || sigElement.firstChild(localName: "KeyInfo") != nil
        guard hasCrypto else { return }

        let c14nElem = signedInfo.firstChild(localName: "CanonicalizationMethod")
        let c14nAlg = c14nElem?.attribute(localName: "Algorithm") ?? XMLCanonicalizer.c14n10URI
        guard let isExclusive = XMLCanonicalizer.supportedExclusiveFlag(for: c14nAlg),
              let sigAlgorithmURI = sigMethodElem?.attribute(localName: "Algorithm"),
              let sigText = sigValElem?.textContent,
              let sigValueData = Data(
                  base64Encoded: sigText.filter { !$0.isWhitespace },
                  options: .ignoreUnknownCharacters
              ),
              let cert = extractCertificate(from: sigElement, authenticatedObjects: authenticatedObjects) else {
            outcome.failedSignatures += 1
            return
        }

        let incPrefixes = extractInclusivePrefixes(from: c14nElem)
        let canonicalSignedInfo = XMLCanonicalizer.canonicalize(
            signedInfo,
            inheritedNamespaces: sigNS,
            exclusive: isExclusive,
            inclusivePrefixes: incPrefixes
        )
        let cryptoValid = XMLDSigCryptoVerifier.verify(
            signedBytes: canonicalSignedInfo,
            signatureBytes: Array(sigValueData),
            algorithmURI: sigAlgorithmURI,
            publicKey: cert.publicKey
        )

        if cryptoValid && localFailed == 0 && coversMainDocument {
            outcome.verifiedSignatures += 1
            if let cn = cert.subjectCommonName, !outcome.signerSubjects.contains(cn) {
                outcome.signerSubjects.append(cn)
            }
        } else {
            outcome.failedSignatures += 1
        }
    }

    private static func evaluateReference(
        _ ref: XMLElement,
        objectsByID: [String: IndexedObject],
        in package: OPCPackage,
        rawArchive: ZIPArchive?,
        limits: SecurityLimits,
        visitedFragments: inout Set<String>,
        coveredParts: inout Set<String>,
        authenticatedObjects: inout [XMLElement],
        verifiedCount: inout Int,
        failedCount: inout Int
    ) throws(OfficeError) {
        guard let uri = ref.attribute(localName: "URI"), !uri.isEmpty,
              let digestMethod = ref.firstChild(localName: "DigestMethod")?.attribute(localName: "Algorithm"),
              let digestText = ref.firstChild(localName: "DigestValue")?.textContent,
              let expectedData = Data(
                  base64Encoded: digestText.filter { !$0.isWhitespace },
                  options: .ignoreUnknownCharacters
              ) else {
            failedCount += 1
            return
        }
        let expectedBytes = Array(expectedData)

        if uri.hasPrefix("#") {
            let fragment = String(uri.dropFirst())
            guard visitedFragments.insert(fragment).inserted,
                  let targetObj = objectsByID[fragment],
                  let transformed = applyFragmentTransforms(
                      targetObj: targetObj,
                      transformsElem: ref.firstChild(localName: "Transforms")
                  ),
                  computeDigest(transformed, algorithm: digestMethod) == expectedBytes else {
                failedCount += 1
                return
            }
            verifiedCount += 1
            authenticatedObjects.append(targetObj.element)

            var manifestRefs: [XMLElement] = []
            collectManifestReferences(in: targetObj.element, into: &manifestRefs)
            for mRef in manifestRefs {
                try evaluateReference(
                    mRef,
                    objectsByID: objectsByID,
                    in: package,
                    rawArchive: rawArchive,
                    limits: limits,
                    visitedFragments: &visitedFragments,
                    coveredParts: &coveredParts,
                    authenticatedObjects: &authenticatedObjects,
                    verifiedCount: &verifiedCount,
                    failedCount: &failedCount
                )
            }
            return
        }

        if let verifiedPart = try verifyPackagePartReference(
            uri: uri,
            transformsElem: ref.firstChild(localName: "Transforms"),
            digestAlgorithm: digestMethod,
            expectedDigest: expectedBytes,
            in: package,
            rawArchive: rawArchive,
            limits: limits
        ) {
            coveredParts.insert(verifiedPart)
            verifiedCount += 1
        } else {
            failedCount += 1
        }
    }

    private static func applyFragmentTransforms(
        targetObj: IndexedObject,
        transformsElem: XMLElement?
    ) -> Data? {
        var exclusive = false
        var incPrefixes = Set<String>()
        if let transforms = transformsElem {
            for tr in transforms.children(localName: "Transform") {
                let alg = tr.attribute(localName: "Algorithm") ?? ""
                guard let isExc = XMLCanonicalizer.supportedExclusiveFlag(for: alg) else {
                    return nil
                }
                exclusive = isExc
                incPrefixes = isExc ? extractInclusivePrefixes(from: tr) : []
            }
        }
        return XMLCanonicalizer.canonicalize(
            targetObj.element,
            inheritedNamespaces: targetObj.inheritedNamespaces,
            exclusive: exclusive,
            inclusivePrefixes: incPrefixes
        )
    }

    private static func verifyPackagePartReference(
        uri: String,
        transformsElem: XMLElement?,
        digestAlgorithm: String,
        expectedDigest: [UInt8],
        in package: OPCPackage,
        rawArchive: ZIPArchive?,
        limits: SecurityLimits
    ) throws(OfficeError) -> String? {
        let splitURI = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(splitURI[0])
        let decodedPath = rawPath.removingPercentEncoding ?? rawPath
        let normPath = OPCPackage.normalizePartPath(decodedPath)

        if splitURI.count == 2,
           let expectedCT = parseContentTypeQuery(String(splitURI[1])) {
            let isRelsPart = normPath == "/_rels/.rels" || normPath.lowercased().hasSuffix(".rels")
            let actualCT = isRelsPart
                ? "application/vnd.openxmlformats-package.relationships+xml"
                : package.contentType(forPart: normPath)
            guard let actualCT, actualCT.caseInsensitiveCompare(expectedCT) == .orderedSame else {
                return nil
            }
        }

        guard var payload = try loadPart(
            decodedPath,
            from: package,
            rawArchive: rawArchive,
            limits: limits
        ) else {
            return nil
        }

        for tr in transformsElem?.children(localName: "Transform") ?? [] {
            let alg = tr.attribute(localName: "Algorithm") ?? ""
            if alg == XMLCanonicalizer.relationshipTransformURI {
                guard let relC14n = try? XMLCanonicalizer.applyRelationshipTransform(
                    relsData: payload,
                    transformElement: tr,
                    limits: limits
                ) else { return nil }
                payload = relC14n
            } else if let isExc = XMLCanonicalizer.supportedExclusiveFlag(for: alg) {
                let incPrefixes = isExc ? extractInclusivePrefixes(from: tr) : []
                guard let xmlC14n = try? XMLCanonicalizer.canonicalizeDocument(
                    payload,
                    exclusive: isExc,
                    inclusivePrefixes: incPrefixes,
                    limits: limits
                ) else { return nil }
                payload = xmlC14n
            } else {
                return nil
            }
        }

        guard computeDigest(payload, algorithm: digestAlgorithm) == expectedDigest else {
            return nil
        }
        return normPath.lowercased()
    }

    private static func parseContentTypeQuery(_ query: String) -> String? {
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0].caseInsensitiveCompare("ContentType") == .orderedSame {
                let val = String(kv[1]).removingPercentEncoding ?? String(kv[1])
                return val.isEmpty ? nil : val
            }
        }
        return nil
    }

    private static func indexElementsWithID(
        in element: XMLElement,
        inheritedNS: [String: String],
        into map: inout [String: IndexedObject],
        hasDuplicateID: inout Bool
    ) {
        var scope = inheritedNS
        XMLCanonicalizer.collectNamespaceBindings(on: element, into: &scope)
        if let idVal = element.attribute(localName: "Id") ?? element.attribute(localName: "id"),
           !idVal.isEmpty {
            if map[idVal] != nil {
                hasDuplicateID = true
            }
            map[idVal] = IndexedObject(element: element, inheritedNamespaces: inheritedNS)
        }
        for child in element.elementChildren {
            indexElementsWithID(in: child, inheritedNS: scope, into: &map, hasDuplicateID: &hasDuplicateID)
        }
    }

    private static func collectManifestReferences(in element: XMLElement, into out: inout [XMLElement]) {
        if element.localName == "Manifest" {
            out.append(contentsOf: element.children(localName: "Reference"))
            return
        }
        for child in element.elementChildren {
            collectManifestReferences(in: child, into: &out)
        }
    }

    private static func extractCertificate(
        from sigElement: XMLElement,
        authenticatedObjects: [XMLElement]
    ) -> X509ParsedCertificate? {
        guard let keyInfo = sigElement.firstChild(localName: "KeyInfo") else { return nil }
        var certTexts: [String] = []
        collectX509CertTexts(in: keyInfo, into: &certTexts)
        guard !certTexts.isEmpty else { return nil }
        var derCerts: [[UInt8]] = []
        for text in certTexts {
            let clean = text.filter { !$0.isWhitespace }
            guard !clean.isEmpty,
                  let der = Data(base64Encoded: clean, options: .ignoreUnknownCharacters) else {
                return nil
            }
            derCerts.append(Array(der))
        }
        let expectedKey = X509CertificateParser.extractKeyValuePublicKey(from: keyInfo)
        let refDate = extractAuthenticatedSigningTime(from: authenticatedObjects) ?? Date()
        return X509CertificateParser.parseVerifiedLeaf(
            from: derCerts,
            expectedKeyValue: expectedKey,
            referenceDate: refDate
        )
    }

    private static func extractAuthenticatedSigningTime(from objects: [XMLElement]) -> Date? {
        for obj in objects {
            if let found = findSigningTimeInSubtree(obj) {
                return found
            }
        }
        return nil
    }

    private static func findSigningTimeInSubtree(_ elem: XMLElement) -> Date? {
        if elem.localName == "SignatureTime",
           let valText = elem.firstChild(localName: "Value")?.textContent,
           let parsed = X509CertificateParser.parseISO8601Timestamp(valText) {
            return parsed
        }
        if elem.localName == "SigningTime",
           let parsed = X509CertificateParser.parseISO8601Timestamp(elem.textContent) {
            return parsed
        }
        for child in elem.elementChildren {
            if let found = findSigningTimeInSubtree(child) {
                return found
            }
        }
        return nil
    }

    private static func collectX509CertTexts(in element: XMLElement, into out: inout [String]) {
        if element.localName == "X509Certificate" {
            out.append(element.textContent)
            return
        }
        for child in element.elementChildren {
            collectX509CertTexts(in: child, into: &out)
        }
    }

    private static func extractInclusivePrefixes(from element: XMLElement?) -> Set<String> {
        guard let elem = element,
              let incNode = elem.firstChild(localName: "InclusiveNamespaces"),
              let list = incNode.attribute(localName: "PrefixList") else {
            return []
        }
        var out = Set<String>()
        for token in list.split(whereSeparator: \.isWhitespace) {
            out.insert(token == "#default" ? "" : String(token))
        }
        return out
    }

    private static func loadPart(
        _ path: String,
        from package: OPCPackage,
        rawArchive: ZIPArchive?,
        limits: SecurityLimits
    ) throws(OfficeError) -> Data? {
        if let direct = try package.partData(path, limits: limits) { return direct }
        let alt = path.hasPrefix("/") ? String(path.dropFirst()) : "/\(path)"
        if let fromPackage = try package.partData(alt, limits: limits) { return fromPackage }
        if let rawArchive {
            let target = trimSlash(OPCPackage.normalizePartPath(path))
            if let entry = rawArchive.entries.first(where: {
                trimSlash(OPCPackage.normalizePartPath($0.path)).caseInsensitiveCompare(target) == .orderedSame
            }) {
                return try entry.decodedData(limits: limits)
            }
        }
        return nil
    }

    private static func computeDigest(_ data: Data, algorithm: String) -> [UInt8]? {
        switch algorithm.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "http://www.w3.org/2000/09/xmldsig#sha1":
            return OfficeCryptoPrimitives.hash(.sha1, data)
        case "http://www.w3.org/2001/04/xmlenc#sha256":
            return OfficeCryptoPrimitives.hash(.sha256, data)
        case "http://www.w3.org/2001/04/xmldsig-more#sha384",
             "http://www.w3.org/2001/04/xmlenc#sha384":
            return OfficeCryptoPrimitives.hash(.sha384, data)
        case "http://www.w3.org/2001/04/xmlenc#sha512":
            return OfficeCryptoPrimitives.hash(.sha512, data)
        default:
            return nil
        }
    }
}
