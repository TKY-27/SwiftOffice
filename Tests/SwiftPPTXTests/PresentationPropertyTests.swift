import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

@Suite("PowerPoint document properties")
struct PresentationPropertyTests {
    private let vt = "http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"

    private func package() throws -> OPCPackage {
        let slides = [Slide(title: "One"), Slide(title: "Two"), Slide()]
        var package = try OPCPackage(data: Presentation(properties: DocumentProperties(title: "Plan"), slides: slides).data())
        package.setBinaryPart("/docProps/core.xml", data: Data("""
        <cp:coreProperties xmlns:cp="\(OPCNamespaces.coreProperties)" xmlns:dc="\(OPCNamespaces.dc)">
        <dc:language>de-CH</dc:language><dc:title xml:lang="de">Plan</dc:title><cp:version>7</cp:version></cp:coreProperties>
        """.utf8))
        package.setBinaryPart("/docProps/app.xml", data: Data("""
        <Properties xmlns="\(OPCNamespaces.extendedProperties)" xmlns:vt="\(vt)"><Template>Haus</Template><Words>40</Words>
        <PresentationFormat>Breitbild</PresentationFormat><Slides>3</Slides><Notes>1</Notes><HiddenSlides>0</HiddenSlides>
        <MMClips>4</MMClips><HeadingPairs><vt:vector size="4" baseType="variant"><vt:variant><vt:lpstr>Design</vt:lpstr></vt:variant>
        <vt:variant><vt:i4>1</vt:i4></vt:variant><vt:variant><vt:lpstr>Folientitel</vt:lpstr></vt:variant>
        <vt:variant><vt:i4>3</vt:i4></vt:variant></vt:vector></HeadingPairs><TitlesOfParts><vt:vector size="4" baseType="lpstr">
        <vt:lpstr>Office</vt:lpstr><vt:lpstr>One</vt:lpstr><vt:lpstr>Two</vt:lpstr><vt:lpstr>PowerPoint-Präsentation</vt:lpstr>
        </vt:vector></TitlesOfParts><Company>ACME</Company><HyperlinkBase>https://example.org</HyperlinkBase></Properties>
        """.utf8))
        package.setBinaryPart("/docProps/custom.xml", contentType: OPCPackage.customPropertiesContentType, data: Data("""
        <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/custom-properties" xmlns:vt="\(vt)">
        <property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="5" name="Code"><vt:lpstr>A</vt:lpstr></property>
        <property fmtid="{11111111-2E9C-101B-9397-08002B2CF9AE}" pid="9" name="When"><vt:filetime>odd</vt:filetime></property>
        </Properties>
        """.utf8))
        package.addRelationship(from: "/", type: OPCPackage.customPropertiesRelType, target: "docProps/custom.xml")
        return package
    }

    private func children(_ package: OPCPackage, _ name: String) throws -> [String: String] {
        let root = try #require(try package.xmlPart("/docProps/\(name).xml")?.root)
        return Dictionary(root.elementChildren.map { ($0.localName, $0.textContent) }, uniquingKeysWith: { first, _ in first })
    }

    @Test func anEditThatDoesNotConcernThePropertiesKeepsTheirBytes() throws {
        let source = try package()
        var deck = try Presentation(data: source.serialize())
        deck.slides[0].background = .solid(.rgb(1, 2, 3))
        let saved = try OPCPackage(data: deck.data())
        for part in ["core", "app", "custom"] {
            #expect(saved.partData("/docProps/\(part).xml") == source.partData("/docProps/\(part).xml"), "\(part)")
        }
    }

    @Test func onlyTheCountsThatChangeAreUpdated() throws {
        var deck = try Presentation(data: package().serialize())
        deck.slides[1].isHidden = true
        deck.slides[2].title = "Three more words"
        deck.slides.removeFirst()
        let saved = try OPCPackage(data: deck.data())
        let app = try children(saved, "app")
        #expect(app["Slides"] == "2")
        #expect(app["HiddenSlides"] == "1")
        #expect(app["Words"] == "42")
        #expect(app["MMClips"] == "4")
        #expect(app["PresentationFormat"] == "Breitbild")
        #expect(app["Template"] == "Haus")
        #expect(app["HyperlinkBase"] == "https://example.org")
        let root = try #require(try saved.xmlPart("/docProps/app.xml")?.root)
        let titles = root.firstChild(localName: "TitlesOfParts")?.elementChildren.first
        #expect(titles?[attribute: "size"] == "3")
        #expect(titles?.elementChildren.map(\.textContent) == ["Office", "Two", "Three more words"])
        let counts = root.firstChild(localName: "HeadingPairs")?.elementChildren.first?.elementChildren.map(\.textContent)
        #expect(counts == ["Design", "1", "Folientitel", "2"])
        #expect(try children(saved, "core")["language"] == "de-CH")
    }

    @Test func aChangedPropertyLeavesTheOthersAsTheyAre() throws {
        var deck = try Presentation(data: package().serialize())
        deck.properties.subject = "New"
        deck.properties.customProperties["Code"] = .string("B")
        deck.properties.customProperties["Extra"] = .integer(3)
        let saved = try OPCPackage(data: deck.data())
        let core = String(decoding: try #require(saved.partData("/docProps/core.xml")), as: UTF8.self)
        #expect(core.contains("<dc:title xml:lang=\"de\">Plan</dc:title>"))
        #expect(core.contains("<cp:version>7</cp:version>"))
        #expect(core.contains("<dc:subject>New</dc:subject>"))
        #expect(!core.contains("SwiftOffice"))
        let custom = try #require(try saved.xmlPart("/docProps/custom.xml")?.root).elementChildren
        #expect(custom.map { $0[attribute: "name"] } == ["Code", "When", "Extra"])
        #expect(custom.map { $0[attribute: "pid"] } == ["5", "9", "10"])
        #expect(custom.map(\.textContent) == ["B", "odd", "3"])
        #expect(try Presentation(data: saved.serialize()).properties == deck.properties)
    }

    @Test func aNewDeckCountsItsMedia() throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")
        let picture = Picture(
            ImageAsset(data: try #require(png)), frame: .inches(x: 1, y: 1, width: 1, height: 1),
            media: PictureMedia(kind: .audio, data: Data([1, 2, 3]))
        )
        let saved = try OPCPackage(data: Presentation(slides: [Slide(title: "Two words", elements: [.picture(picture)])]).data())
        let app = try children(saved, "app")
        #expect(app["MMClips"] == "1")
        #expect(app["Words"] == "2")
    }
}
