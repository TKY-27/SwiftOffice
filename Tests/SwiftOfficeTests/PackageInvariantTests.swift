import Foundation
import SwiftOffice
import SwiftOfficeCore
import Testing

struct PackageInvariantTests {
    @Test func existingArchiveHonorsNewLimits() throws {
        let data = try WordDocument(blocks: [.paragraph("Sample")]).data()
        let archive = try ZIPArchive(data: data)
        let total = archive.entries.reduce(0) { $0 + $1.uncompressedSize }
        let largest = try #require(archive.entries.map(\.uncompressedSize).max())
        let exact = SecurityLimits(maxEntryUncompressedSize: largest, maxTotalUncompressedSize: total, maxEntryCount: archive.entries.count)
        let package = try OPCPackage(archive: archive, limits: exact)
        #expect(try package.xmlPart("/word/document.xml")?.root.textContent == "Sample")
        for limits in [
            SecurityLimits(maxEntryCount: archive.entries.count - 1),
            SecurityLimits(maxEntryUncompressedSize: largest - 1),
            SecurityLimits(maxTotalUncompressedSize: total - 1)
        ] {
            do {
                _ = try OPCPackage(archive: archive, limits: limits)
                Issue.record("Expected the existing archive to exceed the new limits")
            } catch OfficeError.limitExceeded {
                continue
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test func onlyStandardAddressesAreTranslated() throws {
        let path = "/ppt/slides/slide1.xml"
        let strict = "http://purl.oclc.org/ooxml/drawingml/main"
        let url = "https://example.org/2006/files/2006/report.xml"
        let xml = """
        <a:graphic xmlns:a="\(strict)" url="\(url)" userValue="\(strict)">
        <a:graphicData uri="http://purl.oclc.org/ooxml/drawingml/chart"/></a:graphic>
        """
        var package = OPCPackage()
        package.setBinaryPart(path, data: Data(xml.utf8))
        package.addRelationship(from: path, type: "http://purl.oclc.org/ooxml/officeDocument/relationships/image", target: "../media/a.png")
        try package.translateStrictAddresses(limits: .standard)
        let root = try #require(try package.xmlPart(path)?.root)
        #expect(root[attribute: "xmlns:a"] == OPCNamespaces.drawingML)
        #expect(root.firstChild(localName: "graphicData")?[attribute: "uri"] == OPCNamespaces.chartML)
        #expect(root[attribute: "url"] == url)
        #expect(root[attribute: "userValue"] == strict)
        #expect(package.relationships(for: path).first?.type == OPCRelationshipTypes.image)
    }

    @Test(arguments: [true, false])
    func selectedBranchKeepsNamespaceBindings(supported: Bool) throws {
        let xml = """
        <mc:AlternateContent xmlns:mc="\(OPCNamespaces.markupCompatibility)" xmlns:x="urn:outer" xmlns="urn:default">
          <mc:Choice Requires="x" xmlns:z="urn:choice"><x:item z:value="yes"/><item xmlns:x="urn:own"/></mc:Choice>
          <mc:Fallback xmlns:z="urn:fallback"><x:item z:value="no"/><item xmlns:x="urn:own"/></mc:Fallback>
        </mc:AlternateContent>
        """
        let root = try XMLTreeParser.parse(Data(xml.utf8)).root
        let children = MarkupCompatibility.unwrap(root, supportedNamespaces: supported ? ["urn:outer"] : [])
        try #require(children.count == 2)
        #expect(children[0][attribute: "xmlns:x"] == "urn:outer")
        #expect(children[0][attribute: "xmlns:z"] == (supported ? "urn:choice" : "urn:fallback"))
        #expect(children[0][attribute: "z:value"] == (supported ? "yes" : "no"))
        #expect(children[1][attribute: "xmlns:x"] == "urn:own")
        #expect(children[1][attribute: "xmlns"] == "urn:default")
    }

    @Test func propertyWritesAvoidCaseAliasesAndUseRootPrefix() throws {
        var package = OPCPackage()
        let main = "/word/document.xml", custom = "/docProps/custom.xml"
        let original = Data("<document/>".utf8)
        package.setBinaryPart(main, contentType: OfficePackageVariant.docx.mainContentType, data: original)
        package.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
        package.addRelationship(from: "/", type: OPCRelationshipTypes.coreProperties, target: "WORD/DOCUMENT.XML")
        let xml = #"<cp:Properties xmlns:cp="\#(OPCPackage.customPropertiesNamespace)"/>"#
        package.setBinaryPart(custom, contentType: OPCPackage.customPropertiesContentType, data: Data(xml.utf8))
        package.addRelationship(from: "/", type: OPCPackage.customPropertiesRelType, target: "docProps/custom.xml")
        var properties = DocumentProperties()
        properties.title = "Revised"
        properties.customProperties["Team"] = .string("Testing")
        try package.writeDocumentProperties(properties)
        let saved = try OPCPackage(data: package.serialize())
        #expect(saved.partData(main) == original)
        #expect(try saved.xmlPart(custom)?.root.elementChildren.map(\.name) == ["cp:property"])
        let metadata = try saved.readDocumentProperties()
        #expect(metadata.title == "Revised")
        #expect(metadata.customProperties["Team"] == .string("Testing"))
    }

    @Test func protectionIncludesLengthAndPaddingInLimits() {
        let plain = Data(repeating: 1, count: 17)
        for limit in [
            SecurityLimits(maxArchiveSize: 39), SecurityLimits(maxEntryUncompressedSize: 39),
            SecurityLimits(maxTotalUncompressedSize: 39)
        ] {
            do {
                _ = try OOXMLCrypto.protect(plain, password: "fixture", limits: limit)
                Issue.record("Expected the protected package to exceed the size limit")
            } catch OfficeError.limitExceeded {
                continue
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test func finalDateIn1904System() throws {
        let date = try #require(ExcelDateEngine.serialToDate(2_957_003, uses1904: true))
        let calendar = ExcelDateEngine.utcCalendar()
        #expect(calendar.component(.year, from: date) == 9999)
        #expect(calendar.component(.month, from: date) == 12)
        #expect(calendar.component(.day, from: date) == 31)
        #expect(ExcelDateEngine.serialToDate(2_957_004, uses1904: true) == nil)
    }
}
