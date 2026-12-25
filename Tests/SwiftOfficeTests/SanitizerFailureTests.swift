import Foundation
import SwiftOffice
import Testing

@Suite("Sanitizer failure propagation")
struct SanitizerFailureTests {
    private func document(extraPart: String, bytes: Data, limits: SecurityLimits = .standard) throws -> OfficeDocument {
        let word = WordDocument(blocks: [.paragraph("Visible")], properties: DocumentProperties(author: "Author"))
        var package = try OPCPackage(data: word.data())
        package.setBinaryPart(extraPart, contentType: "application/xml", data: bytes)
        // Parts that nothing refers to are removed without reading them.
        package.addRelationship(from: "/word/document.xml", type: OPCNamespaces.relationships + "/customXml", target: extraPart)
        return try OfficeDocument(data: package.serialize(limits: limits), limits: limits)
    }

    @Test("Malformed preserved XML aborts link removal without committing metadata changes",
          arguments: ["/customXml/item1.xml", "/customXml/item1.dat"])
    func malformedPart(path: String) throws {
        var doc = try document(extraPart: path, bytes: Data("<item>".utf8))
        let original = try doc.data()
        do {
            try doc.sanitize(options: SanitizeOptions(removesExternalLinks: true))
            Issue.record("Sanitization succeeded despite malformed XML")
        } catch OfficeError.damaged(_, let part) {
            #expect(part == path)
        }
        #expect(doc.properties.author == "Author")
        #expect(try doc.data() == original)
    }

    @Test("Hidden-text removal reports a malformed Word part even without a marker")
    func malformedHiddenTextPart() throws {
        let doc = try document(extraPart: "/word/extra.xml", bytes: Data("<item>".utf8))
        #expect(throws: OfficeError.self) {
            try doc.sanitized(options: SanitizeOptions(removesHiddenContent: true))
        }
    }

    @Test("Both strict scrubbing and clean-room accounting propagate a workbook writer failure",
          arguments: [SanitizeOptions.strict, .maximum])
    func writerFailure(options: SanitizeOptions) {
        let book = Workbook(sheets: [Worksheet(name: "Bad/Name")], properties: DocumentProperties(author: "Author"))
        var doc = OfficeDocument(book)
        #expect(throws: OfficeError.invalidSheetName("Bad/Name")) {
            try doc.sanitize(options: options)
        }
        #expect(doc.properties.author == "Author")
    }

    @Test("Link removal reports an XML depth limit instead of skipping a preserved part")
    func depthLimit() throws {
        let depth = SecurityLimits.standard.maxXMLDepth + 1
        let xml = String(repeating: "<item>", count: depth) + String(repeating: "</item>", count: depth)
        let limits = SecurityLimits(maxXMLDepth: depth + 2)
        let doc = try document(extraPart: "/customXml/item1.xml", bytes: Data(xml.utf8), limits: limits)
        do {
            _ = try doc.sanitized(options: .strict)
            Issue.record("Sanitization ignored the XML depth limit")
        } catch OfficeError.limitExceeded {
            // The same input must succeed with the caller's larger limit below.
        }
        let (clean, _) = try doc.sanitized(options: .strict, limits: limits)
        let output = try OPCPackage(data: clean.data(), limits: limits)
        #expect(try output.partData("/customXml/item1.xml", limits: limits) == Data(xml.utf8))
    }

    @Test("Link removal reads UTF-16 XML and preserves unrelated elements")
    func utf16Links() throws {
        let xml = """
        <w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:attachedTemplate/><w:zoom w:percent="100"/>
        </w:settings>
        """
        let path = "/word/extra.xml"
        var doc = try document(extraPart: path, bytes: #require(xml.data(using: .utf16)))
        try doc.sanitize(options: SanitizeOptions(removesExternalLinks: true))
        let output = try OPCPackage(data: doc.data())
        let root = try #require(try output.xmlPart(path)).root
        #expect(root.elementChildren.map(\.localName) == ["zoom"])
    }

    @Test("Hidden text in a UTF-16 Word part is removed while visible text remains")
    func utf16HiddenText() throws {
        let xml = """
        <w:p xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:r><w:rPr><w:vanish/></w:rPr><w:t>Hidden</w:t></w:r>
          <w:r><w:t>Visible</w:t></w:r>
        </w:p>
        """
        let path = "/word/extra.xml"
        var doc = try document(extraPart: path, bytes: #require(xml.data(using: .utf16)))
        let report = try doc.sanitize(options: SanitizeOptions(removesHiddenContent: true))
        let output = try OPCPackage(data: doc.data())
        let text = try #require(try output.xmlPart(path)).root.textContent
        #expect(report.removedHiddenItems == 1)
        #expect(!text.contains("Hidden"))
        #expect(text.contains("Visible"))
    }
}
