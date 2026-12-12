import struct SwiftOfficeCore.XMLDocument
import struct SwiftOfficeCore.XMLElement
import Foundation
import Testing
@testable import SwiftPPTX

@Suite("Archive, Compression, XML, and OPC Engine")
struct ArchiveAndXMLTests {

    private func fixtureURL(_ name: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: "pptx", subdirectory: "Fixtures") else {
            throw OfficeError.ioError("Missing test fixture \(name).pptx")
        }
        return url
    }

    @Test("ZIPArchive round-trips compressed, uncompressed, empty, and UTF-8 named entries")
    func zipRoundTrip() throws {
        let repeated = Data(repeating: 0x41, count: 16_384)
        let binary = Data((0..<512).map { UInt8($0 & 0xFF) })
        let archive = ZIPArchive(entries: [
            ZIPEntry(path: "xml/slide1.xml", data: repeated, compress: true),
            ZIPEntry(path: "media/image1.png", data: binary, compress: false),
            ZIPEntry(path: "empty.txt", data: Data(), compress: true),
            ZIPEntry(path: "日本語/テスト.xml", data: Data("こんにちは".utf8), compress: true)
        ])

        let bytes1 = try archive.serialize(deterministicTimestamps: true)
        let bytes2 = try archive.serialize(deterministicTimestamps: true)
        #expect(bytes1 == bytes2)

        let decoded = try ZIPArchive(data: bytes1)
        #expect(decoded.entries.count == 4)
        #expect(decoded["xml/slide1.xml"] == repeated)
        #expect(decoded["/XML/SLIDE1.XML"] == repeated)
        #expect(decoded["media/image1.png"] == binary)
        #expect(decoded["empty.txt"] == Data())
        #expect(decoded["日本語/テスト.xml"] == Data("こんにちは".utf8))
    }

    @Test("ZIPArchive rejects decompression bombs and path traversal")
    func zipSecurityControls() throws {
        let bombPayload = Data(repeating: 0, count: 200_000)
        let archive = ZIPArchive(entries: [
            ZIPEntry(path: "bomb.xml", data: bombPayload, compress: true)
        ])
        let archiveBytes = try archive.serialize()

        var strictLimits = SecurityLimits.standard
        strictLimits.maxCompressionRatio = 50
        #expect(throws: OfficeError.self) {
            _ = try ZIPArchive(data: archiveBytes, limits: strictLimits)
        }

        let traversal = ZIPArchive(entries: [
            ZIPEntry(path: "../evil.xml", data: Data("x".utf8), compress: false)
        ])
        #expect(throws: OfficeError.self) {
            _ = try traversal.serialize()
        }

        let clean = ZIPArchive(entries: [
            ZIPEntry(path: "xx/evil.xml", data: Data("x".utf8), compress: false)
        ])
        var tamperedBytes = try clean.serialize()
        let needle = Data("xx/evil.xml".utf8)
        let replacement = Data("../evil.xml".utf8)
        while let range = tamperedBytes.range(of: needle) {
            tamperedBytes.replaceSubrange(range, with: replacement)
        }
        #expect(throws: OfficeError.self) {
            _ = try ZIPArchive(data: tamperedBytes)
        }
    }

    @Test("XMLTreeParser and XMLWriter preserve namespaces, escaping, and significant spaces while blocking XXE")
    func xmlRoundTripAndSecurity() throws {
        let root = XMLElement(
            "p:sld",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:p", OPCNamespaces.presentationML)
            ],
            elements: [
                XMLElement("a:t", [("xml:space", "preserve")], text: "  A & B < C > \"D\"\t"),
                XMLElement("a:empty", [("val", "line1\nline2")])
            ]
        )
        let doc = XMLDocument(root: root, standalone: true)
        let xmlData = try XMLWriter.serialize(doc)
        let parsed = try XMLTreeParser.parse(xmlData, partName: "slide1.xml")

        #expect(parsed.standalone == true)
        #expect(parsed.root.name == "p:sld")
        #expect(parsed.root.firstChild(named: "a:t")?.textContent == "  A & B < C > \"D\"\t")
        #expect(parsed.root.firstChild(named: "a:empty")?[attribute: "val"] == "line1\nline2")

        let spaceDoc = try XMLTreeParser.parse("<a:t>   </a:t>")
        #expect(spaceDoc.root.textContent == "   ")

        let xxe = """
        <?xml version="1.0"?>
        <!DOCTYPE lolz [<!ENTITY lol "lol">]>
        <root>&lol;</root>
        """
        #expect(throws: OfficeError.self) {
            _ = try XMLTreeParser.parse(xxe)
        }

        let illegal = XMLDocument(root: XMLElement("a:t", text: "bad\u{0007}char"))
        #expect(throws: OfficeError.self) {
            _ = try XMLWriter.serialize(illegal)
        }
    }

    @Test("OPCPackage parses and round-trips real Microsoft PowerPoint Mac & Windows fixtures")
    func opcReadsPowerPointFixtures() throws {
        for name in ["blank-mac", "blank-win"] {
            let data = try Data(contentsOf: fixtureURL(name))
            let pkg = try OPCPackage(data: data)

            let rootRels = pkg.relationships(for: "/")
            #expect(rootRels.contains { $0.type == OPCRelationshipTypes.officeDocument })

            let presDoc = try pkg.xmlPart("/ppt/presentation.xml")
            #expect(presDoc?.root.name == "p:presentation")

            let slideRels = pkg.relationships(for: "/ppt/slides/slide1.xml")
            #expect(slideRels.count == 1)
            let resolvedLayout = OPCPackage.resolveTarget(slideRels[0].target, relativeTo: "/ppt/slides/slide1.xml")
            #expect(resolvedLayout == "/ppt/slideLayouts/slideLayout7.xml")

            let reserialized = try pkg.serialize()
            let reloaded = try OPCPackage(data: reserialized)
            #expect(reloaded.parts.keys.sorted() == pkg.parts.keys.sorted())
        }
    }
}
