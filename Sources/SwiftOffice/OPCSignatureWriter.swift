import Foundation
import SwiftOfficeCore

private typealias Element = SwiftOfficeCore.XMLElement

public struct OfficeSignatureOptions: Sendable {
    /// A signed claim by the signer, not an independently trusted timestamp.
    public var signingTime: Date

    public init(signingTime: Date = Date()) {
        self.signingTime = signingTime
    }
}

extension OfficeDocument {
    /// Signs the OOXML serialization, including its properties and content relationships.
    public func signedData(using signer: any DocumentSigner, options: OfficeSignatureOptions = .init()) throws -> Data {
        try OPCSignatureWriter.sign(data(), using: signer, options: options)
    }
}

private enum OPCSignatureWriter {
    static let dsig = XMLCanonicalizer.dsig
    static let c14n = XMLCanonicalizer.c14n10URI
    static let digestURI = "http://www.w3.org/2001/04/xmlenc#sha256"
    static let queryCharacters = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "%&#=?"))
    static let signatureContentType = "application/vnd.openxmlformats-package.digital-signature-xmlsignature+xml"
    static let originContentType = "application/vnd.openxmlformats-package.digital-signature-origin"

    static func sign(_ data: Data, using signer: any DocumentSigner, options: OfficeSignatureOptions) throws -> Data {
        let chain = signer.certificateChain
        guard (1...16).contains(chain.count), chain.allSatisfy({ $0.count <= 65_536 }),
              let first = chain.first, let leaf = X509CertificateParser.parse(derBytes: Array(first)),
              chain.dropFirst().allSatisfy({ X509CertificateParser.parse(derBytes: Array($0)) != nil }) else {
            throw OfficeError.invalidArgument("A leaf-first X.509 certificate chain is required")
        }
        let algorithm = try leaf.publicKey.signingAlgorithm()
        var package = try OPCPackage(data: data)
        var graph = SignatureParts(package)
        if !graph.origins.isEmpty {
            let report = try PackageInspector.inspect(data: data, limits: .standard)
            if report.failedSignatures > 0 || report.verifiedSignatures == 0 {
                try removeStaleSignatures(graph, from: &package)
                graph = SignatureParts(package)
            }
        }
        guard graph.signatures.count < 64 else { throw OfficeError.limitExceeded("At most 64 signatures per package") }
        let origin = graph.origins.first ?? "/_xmlsignatures/origin.sigs"
        if graph.origins.isEmpty {
            guard !package.hasPart(origin) else { throw OfficeError.damaged("Occupied signature origin path") }
            package.setBinaryPart(origin, contentType: originContentType, data: Data())
            package.addRelationship(from: "/", type: SignatureParts.originType, target: origin)
        } else if graph.origins.count != 1 || !package.hasPart(origin) {
            throw OfficeError.damaged("Invalid signature origin")
        }
        var index = 1
        while package.hasPart("/_xmlsignatures/sig\(index).xml") { index += 1 }
        let path = "/_xmlsignatures/sig\(index).xml"
        package.setBinaryPart(path, contentType: signatureContentType, data: Data())
        package.addRelationship(from: origin, type: SignatureParts.signatureType, target: OPCPackage.relativeTarget(to: path, from: origin))

        // Hash the actual output part names and relationship bytes, including any URI escaping by the OPC serializer.
        var archive = try ZIPArchive(data: package.serialize())
        let manifest = try manifest(in: archive)
        let objects = signatureObjects(manifest, time: options.signingTime)
        let certs = chain.map { Element("X509Certificate", text: $0.base64EncodedString()) }
        let keyInfo = Element("KeyInfo", [("Id", "idKeyInfo")], elements: [Element("X509Data", elements: certs)])
        var methods = [Element("CanonicalizationMethod", [("Algorithm", c14n)]), Element("SignatureMethod", [("Algorithm", algorithm)])]
        for object in objects + [keyInfo] {
            guard let id = object[attribute: "Id"] else { throw OfficeError.damaged("Missing signature object Id") }
            methods.append(reference("#" + id, bytes: canonical(object), object: object.name == "Object"))
        }
        let info = Element("SignedInfo", elements: methods)
        let bytes = canonical(info)
        let value = try signer.sign(bytes)
        guard XMLDSigCryptoVerifier.verify(
            signedBytes: bytes, signatureBytes: Array(value), algorithmURI: algorithm, publicKey: leaf.publicKey
        ) else { throw OfficeError.invalidArgument("Signature does not match the signing certificate") }
        let children = [info, Element("SignatureValue", text: value.base64EncodedString()), keyInfo] + objects
        let root = Element("Signature", [("xmlns", dsig), ("Id", "idPackageSignature")], elements: children)
        guard let slot = archive.entries.firstIndex(where: { $0.path == path.dropFirst() }) else {
            throw OfficeError.damaged("Missing signature part")
        }
        archive.entries[slot].payload = .uncompressed(try XMLWriter.serialize(.init(root: root)))
        return try archive.serialize()
    }

    private static func removeStaleSignatures(_ graph: SignatureParts, from package: inout OPCPackage) throws {
        // A malformed signature relationship must never cause a document part to be deleted.
        let removed = graph.origins.union(graph.signatures)
        for path in removed where package.hasPart(path) {
            let expected = graph.origins.contains(path) ? originContentType : signatureContentType
            guard package.contentType(forPart: path) == expected else { throw OfficeError.damaged("Invalid signature part type") }
        }
        package.relationshipsByPart["/"]?.removeAll { $0.type == SignatureParts.originType }
        for (source, links) in package.relationshipsByPart where !removed.contains(OPCPackage.canonicalPartKey(source)) {
            for link in links {
                if let path = OPCPackage.resolveInternalTarget(of: link, relativeTo: source),
                   removed.contains(OPCPackage.canonicalPartKey(path)) {
                    throw OfficeError.damaged("Signature part is also used as document content")
                }
            }
        }
        for path in removed { package.removePart(path) }
    }

    private static func canonical(_ element: Element) -> Data {
        XMLCanonicalizer.canonicalize(element, inheritedNamespaces: ["": dsig])
    }

    private static func signatureObjects(_ manifest: Element, time: Date) -> [Element] {
        let stamp = Element("mdssi:SignatureTime", [("xmlns:mdssi", XMLCanonicalizer.opc)], elements: [
            Element("mdssi:Format", text: "YYYY-MM-DDThh:mm:ssTZD"),
            Element("mdssi:Value", text: OPCPackage.formatW3CDTF(time))
        ])
        let property = Element("SignatureProperty", [("Id", "idSignatureTime"), ("Target", "#idPackageSignature")], elements: [stamp])
        let properties = Element("SignatureProperties", elements: [property])
        let office = Element("SignatureInfoV1", [("xmlns", "http://schemas.microsoft.com/office/2006/digsig")], elements: [
            Element("ManifestHashAlgorithm", text: digestURI)
        ])
        let officeProperty = Element("SignatureProperty", [("Id", "idOfficeV1Details"), ("Target", "#idPackageSignature")],
                                     elements: [office])
        return [
            Element("Object", [("Id", "idPackageObject")], elements: [manifest, properties]),
            Element("Object", [("Id", "idOfficeObject")], elements: [Element("SignatureProperties", elements: [officeProperty])])
        ]
    }

    private static func reference(_ uri: String, bytes: Data, transforms: [Element] = [], object: Bool = false) -> Element {
        let hash = Data(OfficeCryptoPrimitives.hash(.sha256, bytes)).base64EncodedString()
        var children = transforms.isEmpty ? [] : [Element("Transforms", elements: transforms)]
        children.append(Element("DigestMethod", [("Algorithm", digestURI)]))
        children.append(Element("DigestValue", text: hash))
        var attributes = [("URI", uri)]
        if object { attributes.append(("Type", dsig + "Object")) }
        return Element("Reference", attributes, elements: children)
    }

    private static func manifest(in archive: ZIPArchive) throws -> Element {
        let package = try OPCPackage(archive: archive, limits: .standard)
        let graph = SignatureParts(package)
        let excluded = graph.signatures.union(graph.origins)
        var references = [Element]()
        for entry in archive.entries where entry.path != "[Content_Types].xml" {
            let uri = "/" + entry.path
            let path = OPCPackage.percentDecodePath(uri)
            guard !excluded.contains(OPCPackage.canonicalPartKey(path)) else { continue }
            let bytes = try entry.decodedData()
            if let source = OPCPackage.sourcePartForRelsEntryPath(path) {
                let root = try XMLCanonicalizer.parseForCanonicalization(bytes)
                var selected = [Element]()
                for link in root.elementChildren {
                    guard let id = link[attribute: "Id"], let type = link[attribute: "Type"] else {
                        throw OfficeError.damaged("Malformed OPC relationship")
                    }
                    if source == "/", type == SignatureParts.originType { continue }
                    if graph.origins.contains(OPCPackage.canonicalPartKey(source)), type == SignatureParts.signatureType { continue }
                    selected.append(Element("mdssi:RelationshipReference", [("SourceId", id)]))
                }
                guard !selected.isEmpty else { continue }
                let transform = Element("Transform", [
                    ("Algorithm", XMLCanonicalizer.relationshipTransformURI), ("xmlns:mdssi", XMLCanonicalizer.opc)
                ], elements: selected)
                let payload = try XMLCanonicalizer.applyRelationshipTransform(relsData: bytes, transformElement: transform)
                let transforms = [transform, Element("Transform", [("Algorithm", c14n)])]
                let query = "?ContentType=application/vnd.openxmlformats-package.relationships+xml"
                references.append(reference(uri + query, bytes: payload, transforms: transforms))
            } else {
                guard let type = package.contentType(forPart: path)?.addingPercentEncoding(withAllowedCharacters: queryCharacters) else {
                    throw OfficeError.damaged("Missing content type", part: path)
                }
                references.append(reference(uri + "?ContentType=" + type, bytes: bytes))
            }
        }
        return Element("Manifest", elements: references)
    }
}
