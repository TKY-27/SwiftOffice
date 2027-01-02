import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
import Testing

@Suite("OPC signature generation")
struct OPCSignatureWriterTests {
    struct ExternalRSA: DocumentSigner {
        var certificateChain: [Data] { [Data(TestKey.rsa.certificate)] }
        func sign(_ data: Data) throws -> Data { Data(try RSAFixture.sign(data)) }
    }

    func identity(mismatch: Bool = false) throws -> OfficeSigningIdentity {
        let secret = try #require(BigUInt(hex: "6e23ce417bb90365411746474e761c07247fe2477a357d3ca07d17a82d7ed800"))
        let curve = TestCertificate.der(0xa0, TestCertificate.der(6, [42, 134, 72, 206, 61, 3, 1, 7]))
        var bytes = secret.toBigEndianBytes(paddedTo: 32)
        if mismatch { bytes[31] ^= 1 }
        let key = TestCertificate.der(0x30, [2, 1, 1] + TestCertificate.der(4, bytes) + curve)
        return try OfficeSigningIdentity(privateKey: Data(key), certificateChain: [Data(TestKey.ecP256.certificate)])
    }

    private let time = Date(timeIntervalSince1970: 1_800_000_000)
    private let word = OfficeDocument(WordDocument(blocks: [.paragraph("Signed")]))
    private let book = OfficeDocument(Workbook(sheets: [Worksheet(name: "Data", rows: [["Signed"]])]))
    private let deck = OfficeDocument(Presentation(slides: [Slide(title: "Signed")]))

    @Test func verifyAndCosign() throws {
        let key = try identity()
        let options = OfficeSignatureOptions(signingTime: time)
        for document in [word, book, deck] {
            let bytes = try document.signedData(using: key, options: options)
            let report = try OfficeDocument.inspect(data: bytes)
            let detail = try #require(report.signatureDetails.first)
            #expect(report.verifiedSignatures == 1)
            #expect(detail.isDigestVerified && detail.isSignatureVerified && detail.coversAllContentParts)
            #expect(detail.isChainVerifiedWithinPackage && detail.signingTime == time)
            let signed = try OfficeDocument(data: bytes).signedData(using: key, options: options)
            let both = try OfficeDocument.inspect(data: signed)
            #expect(both.verifiedSignatures == 2, "\(document.format) \(both.signatureDetails)")
            #expect(both.digitalSignatureParts == ["/_xmlsignatures/sig1.xml", "/_xmlsignatures/sig2.xml"])
        }
        let rsa = try word.signedData(using: ExternalRSA(), options: options)
        #expect(try OfficeDocument.inspect(data: rsa).verifiedSignatures == 1)
    }

    @Test func rejectsDifferentKeyAtInitialization() {
        #expect(throws: OfficeError.self) { try identity(mismatch: true) }
    }

    @Test func editedPackagesStartANewSignatureSet() throws {
        let key = try identity()
        let options = OfficeSignatureOptions(signingTime: time)
        for document in [word, book, deck] {
            var edited = try OfficeDocument(data: document.signedData(using: key, options: options))
            try #require(edited.replaceText("Signed", with: "Edited") == 1)
            let bytes = try edited.signedData(using: key, options: options)
            let report = try OfficeDocument.inspect(data: bytes)
            #expect(report.digitalSignatureParts == ["/_xmlsignatures/sig1.xml"])
            #expect(report.verifiedSignatures == 1 && report.failedSignatures == 0)
            #expect(try OfficeDocument(data: bytes).plainText().contains("Edited"))
        }
    }

    @Test func signingDoesNotOverwriteAnUnrelatedOriginPart() throws {
        var package = try OPCPackage(data: word.data())
        package.setBinaryPart("/_xmlsignatures/origin.sigs", contentType: "application/octet-stream", data: Data([42]))
        let document = try OfficeDocument(data: package.serialize())
        let key = try identity()
        #expect(throws: OfficeError.damaged("Occupied signature origin path")) {
            try document.signedData(using: key)
        }
    }

    @Test func escapedContentType() throws {
        var package = try OPCPackage(data: word.data())
        package.setBinaryPart("/word/data.bin", contentType: "application/test; a=1&b=#%23", data: Data([42]))
        let doc = try OfficeDocument(data: package.serialize())
        let signed = try doc.signedData(using: identity(), options: .init(signingTime: time))
        let signature = try #require(ZIPArchive(data: signed)["_xmlsignatures/sig1.xml"])
        #expect(String(decoding: signature, as: UTF8.self).contains("%20a%3D1%26b%3D%23%2523"))
        #expect(try OfficeDocument.inspect(data: signed).verifiedSignatures == 1)
    }

    @Test func relationshipsChooseTheSignaturePart() throws {
        var package = try OPCPackage(data: word.signedData(using: identity(), options: .init(signingTime: time)))
        let old = "/_xmlsignatures/sig1.xml"
        let bytes = try #require(package.partData(old))
        let path = "/Custom/Signature.xml"
        package.setBinaryPart(path, contentType: package.contentType(forPart: old), data: bytes)
        package.relationshipsByPart["/_xmlsignatures/origin.sigs"]?[0].target = path
        package.removePart(old)
        let result = try OfficeDocument.inspect(data: package.serialize())
        #expect(result.digitalSignatureParts == [path])
        #expect(result.verifiedSignatures == 1)
    }

    @Test func changedReferencesFail() throws {
        let signed = try word.signedData(using: identity(), options: .init(signingTime: time))
        let signature = "_xmlsignatures/sig1.xml"
        let mutations = [
            ("word/document.xml", "Signed", "Altered"),
            ("[Content_Types].xml", "package.relationships+xml", "package.changed+xml"),
            ("_rels/.rels", "word/document.xml", "word/other.xml"),
            (signature, "2027-", "2028-"),
            (signature, "http://www.w3.org/2000/09/xmldsig#", "urn:foreign"),
            (signature, "http://schemas.openxmlformats.org/package/2006/digital-signature", "urn:foreign")
        ]
        for (path, old, new) in mutations {
            var archive = try ZIPArchive(data: signed)
            let index = try #require(archive.entries.firstIndex { $0.path == path })
            let xml = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
            try #require(xml.contains(old))
            archive.entries[index].payload = .uncompressed(Data(xml.replacingOccurrences(of: old, with: new).utf8))
            let result = try OfficeDocument.inspect(data: archive.serialize())
            #expect(result.verifiedSignatures == 0 && result.failedSignatures == 1)
            #expect(result.signatureDetails.first?.isDigestVerified == false)
        }
    }
}
