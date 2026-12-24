import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
import Testing

// MARK: - Test certificates, built in memory from the two published test keys

enum TestKey {
    case rsa, ecP256

    var certificate: [UInt8] {
        let text = self == .rsa ? RSAFixture.certBase64 : SanitizerSignatureAndDiffTests.ecdsaCertBase64
        return Array(Data(base64Encoded: text)!)
    }

    /// SubjectPublicKeyInfo of the published certificate.
    func publicKeyInfo() throws -> [UInt8] {
        var cursor = 0
        let bytes = certificate
        let outer = try #require(ASN1DER.readNode(bytes, at: &cursor, end: bytes.count))
        let signed = try #require(ASN1DER.readChildren(of: outer.value, in: bytes)?.first)
        return Array(try #require(ASN1DER.readChildren(of: signed.value, in: bytes))[6].rawSlice)
    }
}

enum TestCertificate {
    static func der(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
        if body.count < 128 { return [tag, UInt8(body.count)] + body }
        var length: [UInt8] = []
        var rest = body.count
        while rest > 0 {
            length.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return [tag, 0x80 | UInt8(length.count)] + length + body
    }

    private static func name(_ commonName: String) -> [UInt8] {
        der(0x30, der(0x31, der(0x30, der(0x06, [0x55, 0x04, 0x03]) + der(0x0C, Array(commonName.utf8)))))
    }

    private static func integer(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        let trimmed = Array(bytes.drop { $0 == 0 })
        return der(0x02, trimmed[0] & 0x80 == 0 ? trimmed : [0] + trimmed)
    }

    /// `isCA == nil` leaves BasicConstraints out.
    static func make(
        subject: String, key: TestKey, issuer: String, issuerKey: TestKey, isCA: Bool?, hash: OfficeHashAlgorithm = .sha256
    ) throws -> [UInt8] {
        let ecdsaSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
        let ecdsaSHA1: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x01]
        let rsaSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B]
        let algorithm = issuerKey == .rsa
            ? der(0x30, der(0x06, rsaSHA256) + der(0x05, []))
            : der(0x30, der(0x06, hash == .sha1 ? ecdsaSHA1 : ecdsaSHA256))
        let validity = der(0x30, der(0x17, Array("260101000000Z".utf8)) + der(0x17, Array("351230000000Z".utf8)))
        var body = der(0xA0, der(0x02, [2])) + der(0x02, [0x51]) + algorithm + name(issuer) + validity + name(subject)
        body += try key.publicKeyInfo()
        if let isCA {
            let constraints = der(0x30, isCA ? der(0x01, [0xFF]) : [])
            body += der(0xA3, der(0x30, der(0x30, der(0x06, [0x55, 0x1D, 0x13]) + der(0x04, constraints))))
        }
        let signed = der(0x30, body)
        let signature: [UInt8]
        if issuerKey == .rsa {
            signature = try RSAFixture.sign(Data(signed))
        } else {
            let raw = try SanitizerSignatureAndDiffTests.signECDSAP256(Data(signed), hash: hash)
            signature = der(0x30, integer(raw[..<32]) + integer(raw[32...]))
        }
        return der(0x30, signed + algorithm + der(0x03, [0] + signature))
    }
}

// MARK: - Signer

/// Signs a package the way Office does: a manifest over parts and relationships inside `idPackageObject`.
struct TestPackageSigner {
    static let dsig = "http://www.w3.org/2000/09/xmldsig#"
    static let sha1 = "http://www.w3.org/2000/09/xmldsig#sha1"
    static let sha256 = "http://www.w3.org/2001/04/xmlenc#sha256"
    static let relationshipsType = "application/vnd.openxmlformats-package.relationships+xml"

    var key = TestKey.rsa
    var certificates: [[UInt8]] = [TestKey.rsa.certificate]
    /// Digest recorded in the signed XAdES `SigningCertificate` property.
    var boundCertificate: [UInt8]?
    var digestURI = sha256
    var signatureURI = "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"
    var omittedParts: Set<String> = []
    var omitsContentType = false

    private func digest(_ data: Data) -> String {
        Data(OfficeCryptoPrimitives.hash(digestURI == Self.sha1 ? .sha1 : .sha256, data)).base64EncodedString()
    }

    private func reference(_ uri: String, _ data: Data, transforms: String = "") -> String {
        "<Reference URI=\"\(uri)\">\(transforms)<DigestMethod Algorithm=\"\(digestURI)\"></DigestMethod>"
            + "<DigestValue>\(digest(data))</DigestValue></Reference>"
    }

    private func query(_ type: String?) -> String {
        omitsContentType ? "" : "?ContentType=\(type ?? "")"
    }

    private func manifest(of data: Data) throws -> String {
        let archive = try ZIPArchive(data: data)
        let package = try OPCPackage(data: data)
        var references = ""
        for entry in archive.entries {
            let path = "/" + entry.path
            guard !path.hasPrefix("/docProps/"), path != "/[Content_Types].xml", !omittedParts.contains(path) else { continue }
            let bytes = try entry.decodedData()
            guard path.hasSuffix(".rels") else {
                references += reference(path + query(package.contentType(forPart: path)), bytes)
                continue
            }
            let relationships = try XMLTreeParser.parse(String(decoding: bytes, as: UTF8.self)).root.elementChildren
            let ids = relationships.filter { $0[attribute: "Target"]?.hasPrefix("docProps/") == false }.compactMap { $0[attribute: "Id"] }
            let marks = ids.map {
                "<m:RelationshipReference xmlns:m=\"http://schemas.openxmlformats.org/package/2006/digital-signature\" SourceId=\"\($0)\">"
                    + "</m:RelationshipReference>"
            }.joined()
            let transform = "<Transform Algorithm=\"\(XMLCanonicalizer.relationshipTransformURI)\">\(marks)</Transform>"
            let element = try XMLTreeParser.parse(transform).root
            let transformed = try XMLCanonicalizer.applyRelationshipTransform(relsData: bytes, transformElement: element)
            references += reference(path + query(Self.relationshipsType), transformed, transforms: "<Transforms>\(transform)</Transforms>")
        }
        return references
    }

    /// Canonical form of an element whose only inherited namespace is XML-DSig.
    private func canonical(_ xml: String) throws -> Data {
        let root = try XMLCanonicalizer.parseForCanonicalization(Data("<S xmlns=\"\(Self.dsig)\">\(xml)</S>".utf8))
        return XMLCanonicalizer.canonicalize(root.elementChildren[0], inheritedNamespaces: ["": Self.dsig])
    }

    func sign(_ data: Data, tail: String = "") throws -> Data {
        var objects = ["<Object Id=\"idPackageObject\"><Manifest>\(try manifest(of: data))</Manifest></Object>"]
        var targets = ["idPackageObject"]
        if let boundCertificate {
            let hash = digest(Data(boundCertificate))
            objects.append("<Object><x:QualifyingProperties xmlns:x=\"http://uri.etsi.org/01903/v1.3.2#\" Target=\"#idPackageSignature\">"
                + "<x:SignedProperties Id=\"idSignedProperties\"><x:SignedSignatureProperties><x:SigningCertificate><x:Cert><x:CertDigest>"
                + "<DigestMethod Algorithm=\"\(digestURI)\"></DigestMethod><DigestValue>\(hash)</DigestValue></x:CertDigest></x:Cert>"
                + "</x:SigningCertificate></x:SignedSignatureProperties></x:SignedProperties></x:QualifyingProperties></Object>")
            targets.append("idSignedProperties")
        }
        var references = reference("#idPackageObject", try canonical(objects[0]))
        if boundCertificate != nil {
            let root = try XMLCanonicalizer.parseForCanonicalization(Data("<S xmlns=\"\(Self.dsig)\">\(objects[1])</S>".utf8))
            let properties = try #require(root.elementChildren[0].elementChildren[0].elementChildren.first)
            let scope = ["": Self.dsig, "x": "http://uri.etsi.org/01903/v1.3.2#"]
            references += reference("#idSignedProperties", XMLCanonicalizer.canonicalize(properties, inheritedNamespaces: scope))
        }
        let info = "<SignedInfo><CanonicalizationMethod Algorithm=\"\(XMLCanonicalizer.c14n10URI)\"></CanonicalizationMethod>"
            + "<SignatureMethod Algorithm=\"\(signatureURI)\"></SignatureMethod>\(references)</SignedInfo>"
        let message = try canonical(info)
        let value = switch key {
        case .rsa: try RSAFixture.sign(message)
        case .ecP256:
            try SanitizerSignatureAndDiffTests.signECDSAP256(message, hash: signatureURI.hasSuffix("sha1") ? .sha1 : .sha256)
        }
        let certs = certificates.map { "<X509Certificate>\(Data($0).base64EncodedString())</X509Certificate>" }.joined()
        let xml = "<Signature xmlns=\"\(Self.dsig)\" Id=\"idPackageSignature\">\(info)<SignatureValue>\(Data(value).base64EncodedString())"
            + "</SignatureValue><KeyInfo><X509Data>\(certs)</X509Data></KeyInfo>\(objects.joined())\(tail)</Signature>"
        var archive = try ZIPArchive(data: data)
        archive.entries.append(ZIPEntry(path: "_xmlsignatures/sig1.xml", data: Data(xml.utf8)))
        return try archive.serialize()
    }
}

// MARK: - Tests

@Suite("What a signature report claims")
struct SignatureCoverageTests {
    private static let document = Result { try WordDocument(
        blocks: [.paragraph("Signed text")], properties: DocumentProperties(title: "T", author: "A")
    ).data() }

    private func inspect(_ data: Data) throws -> (report: PackageInspectionReport, detail: SignatureInspectionDetail) {
        let report = try OfficeDocument.inspect(data: data)
        return (report, try #require(report.signatureDetails.first))
    }

    /// Replaces text in one ZIP entry after signing.
    private func alter(_ data: Data, _ path: String, _ old: String, _ new: String) throws -> Data {
        var archive = try ZIPArchive(data: data)
        let index = try #require(archive.entries.firstIndex { $0.path == path })
        let text = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
        try #require(text.contains(old))
        archive.entries[index] = ZIPEntry(path: path, data: Data(text.replacingOccurrences(of: old, with: new).utf8))
        return try archive.serialize()
    }

    private func expectRejected(_ report: PackageInspectionReport) {
        #expect(report.verifiedSignatures == 0)
        #expect(report.failedSignatures == 1)
        #expect(report.signerSubjects.isEmpty)
    }

    @Test("A signature over every content part verifies, and trust is reported as not evaluated")
    func completeSignature() throws {
        let (report, detail) = try inspect(TestPackageSigner().sign(Self.document.get()))
        #expect(report.verifiedSignatures == 1 && report.failedSignatures == 0)
        #expect(detail.isDigestVerified && detail.isSignatureVerified)
        #expect(detail.coversAllContentParts)
        #expect(detail.uncoveredParts.isEmpty)
        #expect(!detail.usesWeakAlgorithms)
        #expect(detail.isChainVerifiedWithinPackage)
    }

    @Test("A signature that leaves out a content part is not valid for the document")
    func omittedPart() throws {
        let signer = TestPackageSigner(omittedParts: ["/word/styles.xml"])
        let (report, detail) = try inspect(signer.sign(Self.document.get()))
        expectRejected(report)
        #expect(detail.isDigestVerified && detail.isSignatureVerified)
        #expect(!detail.coversAllContentParts)
        #expect(detail.uncoveredParts == ["/word/styles.xml"])
    }

    @Test("A signature that leaves out a relationships part reports its relationships")
    func omittedRelationships() throws {
        let signer = TestPackageSigner(omittedParts: ["/word/_rels/document.xml.rels"])
        let (report, detail) = try inspect(signer.sign(Self.document.get()))
        expectRejected(report)
        #expect(detail.uncoveredParts == ["/word/_rels/document.xml.rels#rId1", "/word/_rels/document.xml.rels#rId2"])
    }

    @Test("A part changed after signing fails its digest")
    func changedPart() throws {
        let signed = try TestPackageSigner().sign(Self.document.get())
        let (report, detail) = try inspect(alter(signed, "word/document.xml", "Signed text", "Forged text"))
        expectRejected(report)
        #expect(!detail.isDigestVerified)
    }

    @Test("A relationship added after signing is reported")
    func addedRelationship() throws {
        let signed = try TestPackageSigner().sign(Self.document.get())
        let added = "<Relationship Id=\"rIdEvil\" Type=\"\(OOX.rel)/attachedTemplate\" Target=\"https://example.invalid/t.dotm\""
            + " TargetMode=\"External\"/></Relationships>"
        let (report, detail) = try inspect(alter(signed, "word/_rels/document.xml.rels", "</Relationships>", added))
        expectRejected(report)
        #expect(detail.isDigestVerified, "the signed relationships themselves did not change")
        #expect(detail.uncoveredParts == ["/word/_rels/document.xml.rels#rIdEvil"])
    }

    @Test("A part added after signing is reported")
    func addedPart() throws {
        var archive = try ZIPArchive(data: TestPackageSigner().sign(Self.document.get()))
        archive.entries.append(ZIPEntry(path: "word/extra.xml", data: Data("<x/>".utf8)))
        let (report, detail) = try inspect(archive.serialize())
        expectRejected(report)
        #expect(detail.uncoveredParts == ["/word/extra.xml"])
    }

    @Test("A relationship retargeted behind a namespaced decoy attribute fails its digest")
    func decoyRelationshipAttribute() throws {
        let signed = try TestPackageSigner().sign(Self.document.get())
        let decoy = "xmlns:x=\"urn:x\" x:Target=\"styles.xml\" Target=\"https://example.invalid/styles.xml\""
        let (report, detail) = try inspect(alter(signed, "word/_rels/document.xml.rels", "Target=\"styles.xml\"", decoy))
        expectRejected(report)
        #expect(!detail.isDigestVerified)
    }

    @Test("A reference must name the content type, and a changed content type fails")
    func contentTypes() throws {
        let unnamed = try inspect(TestPackageSigner(omitsContentType: true).sign(Self.document.get()))
        expectRejected(unnamed.report)
        #expect(unnamed.detail.uncoveredParts.contains("/word/document.xml"))

        let signed = try TestPackageSigner().sign(Self.document.get())
        let changed = try inspect(alter(signed, "[Content_Types].xml", "wordprocessingml.styles+xml", "wordprocessingml.numbering+xml"))
        expectRejected(changed.report)
        #expect(!changed.detail.isDigestVerified)
    }

    @Test("SHA-1 signatures and digests match but never count as verified", arguments: [true, false])
    func weakAlgorithms(weakSignature: Bool) throws {
        let ecdsa = "http://www.w3.org/2001/04/xmldsig-more#ecdsa-"
        let signer = TestPackageSigner(
            key: .ecP256,
            certificates: [TestKey.ecP256.certificate],
            digestURI: weakSignature ? TestPackageSigner.sha256 : TestPackageSigner.sha1,
            signatureURI: ecdsa + (weakSignature ? "sha1" : "sha256")
        )
        let (report, detail) = try inspect(signer.sign(Self.document.get()))
        expectRejected(report)
        #expect(detail.isDigestVerified && detail.isSignatureVerified && detail.coversAllContentParts)
        #expect(detail.usesWeakAlgorithms)
    }

    @Test("An unknown signature algorithm is a failure")
    func unknownAlgorithm() throws {
        let signer = TestPackageSigner(signatureURI: "http://www.w3.org/2001/04/xmldsig-more#rsa-md5")
        let (report, detail) = try inspect(signer.sign(Self.document.get()))
        expectRejected(report)
        #expect(!detail.isSignatureVerified)
    }

    @Test("A signature without a value counts as failed")
    func missingValue() throws {
        let signed = try TestPackageSigner().sign(Self.document.get())
        var archive = try ZIPArchive(data: signed)
        let index = try #require(archive.entries.firstIndex { $0.path == "_xmlsignatures/sig1.xml" })
        let text = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
        let start = try #require(text.range(of: "<SignatureValue>"))
        let end = try #require(text.range(of: "</KeyInfo>"))
        var stripped = text
        stripped.removeSubrange(start.lowerBound ..< end.upperBound)
        stripped = stripped.replacingOccurrences(
            of: "<SignatureMethod Algorithm=\"http://www.w3.org/2001/04/xmldsig-more#rsa-sha256\"></SignatureMethod>", with: ""
        )
        archive.entries[index] = ZIPEntry(path: "_xmlsignatures/sig1.xml", data: Data(stripped.utf8))
        expectRejected(try inspect(archive.serialize()).report)
    }

    @Test("An unsigned manifest cannot claim parts, and a duplicate Id is refused")
    func wrapping() throws {
        let data = try Self.document.get()
        let styles = try #require(ZIPArchive(data: data)["word/styles.xml"])
        let hash = Data(OfficeCryptoPrimitives.hash(.sha256, styles)).base64EncodedString()
        let claim = "<Manifest><Reference URI=\"/word/styles.xml?ContentType=\(OOX.wordType)styles+xml\"><DigestMethod"
            + " Algorithm=\"\(TestPackageSigner.sha256)\"/><DigestValue>\(hash)</DigestValue></Reference></Manifest>"
        let signer = TestPackageSigner(omittedParts: ["/word/styles.xml"])

        let unsigned = try inspect(signer.sign(data, tail: "<Object Id=\"idOther\">\(claim)</Object>"))
        expectRejected(unsigned.report)
        #expect(unsigned.detail.uncoveredParts == ["/word/styles.xml"])

        let duplicate = try inspect(signer.sign(data, tail: "<Object Id=\"idPackageObject\">\(claim)</Object>"))
        expectRejected(duplicate.report)
        #expect(!duplicate.detail.isDigestVerified)
    }

    // MARK: Certificates

    @Test("A certificate swapped for another one with the same key is refused when XAdES names the signer")
    func substitutedCertificate() throws {
        let root = try TestCertificate.make(subject: "Impostor Root", key: .ecP256, issuer: "Impostor Root", issuerKey: .ecP256, isCA: true)
        let impostor = try TestCertificate.make(subject: "Impostor", key: .rsa, issuer: "Impostor Root", issuerKey: .ecP256, isCA: false)
        let genuine = TestKey.rsa.certificate
        let honest = try inspect(TestPackageSigner(boundCertificate: genuine).sign(Self.document.get()))
        #expect(honest.report.verifiedSignatures == 1)
        #expect(honest.report.signerSubjects == ["SwiftOffice Gov RSA Signer"])

        let swapped = TestPackageSigner(certificates: [impostor, root], boundCertificate: genuine)
        let (report, detail) = try inspect(swapped.sign(Self.document.get()))
        expectRejected(report)
        #expect(!detail.isSignatureVerified)
        #expect(!detail.isChainVerifiedWithinPackage)
        #expect(detail.signerSubject == nil)
    }

    @Test("A signature whose issuer is not embedded still matches, but its chain is not verified")
    func missingIssuer() throws {
        let leaf = try TestCertificate.make(subject: "Leaf", key: .rsa, issuer: "Absent Root", issuerKey: .ecP256, isCA: false)
        let (report, detail) = try inspect(TestPackageSigner(certificates: [leaf]).sign(Self.document.get()))
        expectRejected(report)
        #expect(detail.isSignatureVerified && detail.isDigestVerified)
        #expect(detail.signerSubject == "Leaf" && detail.issuerSubject == "Absent Root")
        #expect(!detail.isChainVerifiedWithinPackage)
    }

    @Test("An issuer must say it is a certificate authority")
    func issuerWithoutBasicConstraints() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for (isCA, expected) in [(true, "Leaf"), (false, nil), (nil, nil)] as [(Bool?, String?)] {
            let issuer = try TestCertificate.make(subject: "Issuer", key: .ecP256, issuer: "Issuer", issuerKey: .ecP256, isCA: isCA)
            let leaf = try TestCertificate.make(subject: "Leaf", key: .rsa, issuer: "Issuer", issuerKey: .ecP256, isCA: false)
            let verified = X509CertificateParser.parseVerifiedLeaf(from: [leaf, issuer], referenceDate: date)
            #expect(verified?.subjectCommonName == expected, "isCA: \(String(describing: isCA))")
        }
    }

    @Test("A certificate signed with SHA-1 makes the signature weak")
    func weakCertificate() throws {
        let root = try TestCertificate.make(subject: "Root", key: .ecP256, issuer: "Root", issuerKey: .ecP256, isCA: true)
        let leaf = try TestCertificate.make(subject: "Leaf", key: .rsa, issuer: "Root", issuerKey: .ecP256, isCA: false, hash: .sha1)
        let (report, detail) = try inspect(TestPackageSigner(certificates: [leaf, root]).sign(Self.document.get()))
        expectRejected(report)
        #expect(detail.isSignatureVerified && detail.usesWeakAlgorithms)
    }

    // MARK: Primitives

    @Test("RFC 6979 A.2.5 and A.2.6 ECDSA vectors verify; r and s outside 1..<n and points off the curve do not")
    func ecdsaVectors() throws {
        func bytes(_ hex: String) throws -> [UInt8] { try #require(BigUInt(hex: hex)).toBigEndianBytes(paddedTo: hex.count / 2) }
        let ecdsa = "http://www.w3.org/2001/04/xmldsig-more#ecdsa-"
        let message = Data("sample".utf8)
        let x = try bytes("60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6")
        let y = try bytes("7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299")
        let r = try bytes("EFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716")
        let s = try bytes("F7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8")
        func verify256(_ signature: [UInt8], y: [UInt8]) -> Bool {
            XMLDSigCryptoVerifier.verify(
                signedBytes: message, signatureBytes: signature, algorithmURI: ecdsa + "sha256", publicKey: .ecP256(qx: x, qy: y)
            )
        }
        #expect(verify256(r + s, y: y))
        let order = try bytes("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551")
        let zero = [UInt8](repeating: 0, count: 32)
        for bad in [zero + s, r + zero, order + s, r + order, zero + zero] { #expect(!verify256(bad, y: y)) }
        var offCurve = y
        offCurve[31] ^= 1
        #expect(!verify256(r + s, y: offCurve))
        #expect(X509CertificateParser.parseECPoint([4] + x + offCurve, coordLen: 32, isP256: true) == nil)

        let x384 = "EC3A4E415B4E19A4568618029F427FA5DA9A8BC4AE92E02E06AAE5286B300C64DEF8F0EA9055866064A254515480BC13"
        let y384 = "8015D9B72D7D57244EA8EF9AC0C621896708A59367F9DFB9F54CA84B3F1C9DB1288B231C3AE0D4FE7344FD2533264720"
        let r384 = "94EDBB92A5ECB8AAD4736E56C691916B3F88140666CE9FA73D64C4EA95AD133C81A648152E44ACF96E36DD1E80FABE46"
        let s384 = "99EF4AEB15F178CEA1FE40DB2603138F130E740A19624526203B6351D0A3A94FA329C145786E679E7B82C71A38628AC8"
        #expect(XMLDSigCryptoVerifier.verify(
            signedBytes: message, signatureBytes: try bytes(r384) + bytes(s384), algorithmURI: ecdsa + "sha384",
            publicKey: .ecP384(qx: try bytes(x384), qy: try bytes(y384))
        ))
    }

    @Test("RSA exponents that are even, too small or wider than 64 bits are refused before use")
    func rsaExponentBounds() throws {
        let message = Data("sample".utf8)
        let signature = try RSAFixture.sign(message)
        let certificate = try #require(X509CertificateParser.parse(derBytes: TestKey.rsa.certificate))
        guard case .rsa(let modulus, let exponent) = certificate.publicKey else {
            Issue.record("expected an RSA key")
            return
        }
        func verify(_ exponent: [UInt8]) -> Bool {
            XMLDSigCryptoVerifier.verify(
                signedBytes: message, signatureBytes: signature,
                algorithmURI: "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256", publicKey: .rsa(modulus: modulus, exponent: exponent)
            )
        }
        #expect(verify(exponent))
        // e·d is congruent to 1, so e + (e·d - 1) verifies the same signatures but is 2,000 bits wide.
        #expect(!verify(try RSAFixture.wideEquivalentExponent()))
        #expect(!verify([1]) && !verify([2]) && !verify([1, 0, 0]))
    }
}
