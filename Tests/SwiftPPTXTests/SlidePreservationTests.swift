import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

@Suite("PowerPoint preserved XML")
struct SlidePreservationTests {
    private let path = "/ppt/slides/slide1.xml"

    @Test func editedSlidePreservesNamespacesAndAlternateShapeIdentity() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide()]).data())
        let shape = """
        <p:sp><p:nvSpPr><p:cNvPr id="42" name="Link"><a:hlinkClick link:id="oldLink"/></p:cNvPr>
        <p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr/></p:sp>
        """
        let xml = """
        <p:sld xmlns:p="\(OPCNamespaces.presentationML)" xmlns:a="\(OPCNamespaces.drawingML)"
            xmlns:link="\(OPCNamespaces.relationships)" xmlns:mc="\(OPCNamespaces.markupCompatibility)"
            xmlns:ext="urn:sample" mc:Ignorable="ext" showMasterPhAnim="0">
        <p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>
        <mc:AlternateContent><mc:Choice Requires="ext">\(shape)</mc:Choice><mc:Fallback>\(shape)</mc:Fallback></mc:AlternateContent>
        </p:spTree></p:cSld><p:extLst><p:ext uri="urn:sample"><ext:flag ext:id="oldLink"/></p:ext></p:extLst></p:sld>
        """
        package.setBinaryPart(path, data: Data(xml.utf8))
        package.addRelationship(
            from: path, type: OPCRelationshipTypes.hyperlink, target: "https://example.org", isExternal: true, preferredId: "oldLink"
        )
        var deck = try Presentation(data: package.serialize())
        deck.slides[0].isHidden = true
        #expect(!deck.validate().hasErrors)
        let saved = try OPCPackage(data: deck.data())
        let root = try #require(try saved.xmlPart(path)?.root)
        #expect(root[attribute: "xmlns:mc"] == OPCNamespaces.markupCompatibility)
        #expect(root[attribute: "xmlns:ext"] == "urn:sample")
        #expect(root[attribute: "mc:Ignorable"] == "ext")
        #expect(root[attribute: "showMasterPhAnim"] == "0")
        #expect(root[attribute: "show"] == "0")
        let flag = root.firstChild(localName: "extLst")?.firstChild(localName: "ext")?.firstChild(localName: "flag")
        #expect(flag?[attribute: "ext:id"] == "oldLink")
        let tree = try #require(root.firstChild(localName: "cSld")?.firstChild(localName: "spTree"))
        let alternate = try #require(tree.firstChild(localName: "AlternateContent"))
        #expect(alternate.elementChildren.count == 2)
        for branch in alternate.elementChildren.reversed() {
            let nv = try #require(branch.firstChild(localName: "sp")?.firstChild(localName: "nvSpPr")?.firstChild(localName: "cNvPr"))
            #expect(nv[attribute: "id"] == "42")
            let click = try #require(nv.firstChild(localName: "hlinkClick"))
            let attr = try #require(click.attributes.first { $0.localName == "id" })
            let prefix = try #require(attr.prefix)
            #expect(root[attribute: "xmlns:\(prefix)"] == OPCNamespaces.relationships)
            #expect(saved.relationships(for: path).contains { $0.id == attr.value && $0.target == "https://example.org" })
        }
    }

    @Test func unboundPrefixesAreReported() throws {
        let invalid = PreservedElement(xml: XMLElement("bad:shape", [("other:ref", "1")]))
        let deck = Presentation(slides: [Slide(elements: [.preserved(invalid)])])
        #expect(deck.validate().issues.contains { $0.severity == .error && $0.message.contains("bad") })
        #expect(throws: OfficeError.self) { try deck.data(options: PresentationWriteOptions(validatesBeforeWriting: true)) }
    }

    @Test func untouchedSlideRetainsOriginalBytesUntilEdited() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(), Slide()]).data())
        let original = try #require(package.partData(path)) + Data("\n<!-- producer metadata -->\n".utf8)
        package.setBinaryPart(path, data: original)
        var deck = try Presentation(data: package.serialize())
        deck.slides[1].isHidden = true
        let saved = try OPCPackage(data: deck.data())
        #expect(saved.partData(path) == original)
        deck.slides[0].isHidden = true
        let edited = try OPCPackage(data: deck.data())
        #expect(try edited.xmlPart(path)?.root[attribute: "show"] == "0")
    }

    @Test func namespaceOnShapeTreeSurvivesAnEdit() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide()]).data())
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let xml = source.replacingOccurrences(of: "<p:spTree>", with: "<p:spTree xmlns:vendor=\"urn:vendor\">")
            .replacingOccurrences(of: "</p:spTree>", with: "<vendor:artwork/></p:spTree>")
        package.setBinaryPart(path, data: Data(xml.utf8))
        var deck = try Presentation(data: package.serialize())
        deck.slides[0].isHidden = true
        #expect(!deck.validate().hasErrors)
        let saved = try OPCPackage(data: deck.data())
        let root = try #require(try saved.xmlPart(path)?.root)
        let tree = try #require(root.firstChild(localName: "cSld")?.firstChild(localName: "spTree"))
        let artwork = try #require(tree.firstChild(localName: "artwork"))
        let binding = artwork[attribute: "xmlns:vendor"] ?? tree[attribute: "xmlns:vendor"] ?? root[attribute: "xmlns:vendor"]
        #expect(binding == "urn:vendor")
    }

    @Test func editingOneShapeKeepsEveryOtherShapeAndChart() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SwiftOfficeTests/Fixtures/iwork_keynote.pptx")
        let bytes = try Data(contentsOf: fixture)
        let source = try OPCPackage(data: bytes)
        let second = "/ppt/slides/slide2.xml"
        var deck = try Presentation(data: bytes)
        let unchanged = try OPCPackage(data: deck.data())
        #expect(unchanged.partData(second) == source.partData(second))

        guard case .textBox(var title) = deck.slides[1].elements.first else {
            Issue.record("Expected the Keynote title text box")
            return
        }
        title.text.paragraphs[0].runs[0].content = .text("Updated analysis")
        deck.slides[1].elements[0] = .textBox(title)
        let saved = try OPCPackage(data: deck.data())
        let original = try #require(source.partData(second))
        let expected = String(decoding: original, as: UTF8.self)
            .replacingOccurrences(of: "Multi-Series Analytics", with: "Updated analysis")
        let expectedTree = try XMLTreeParser.parse(Data(expected.utf8)).root
        let actual = try #require(try saved.xmlPart(second)?.root)
        #expect(actual.textContent.contains("Updated analysis"))
        #expect(actual == expectedTree)
        let chart = "/ppt/charts/chart1.xml"
        let sourceChart = try #require(source.partData(chart))
        #expect(saved.partData(chart) == sourceChart)
        #expect(saved.partData(path) == source.partData(path))
    }

    @Test func importedNotesAndLinksSurviveCopiesAndMoves() throws {
        let box = TextBox(TextBody("Next"), frame: .inches(x: 1, y: 1, width: 2, height: 1), hyperlink: .slide(SlideID("end")))
        let jump = TextParagraph("Notes", hyperlink: .slide("end"))
        let notesBody = SpeakerNotes(TextBody(paragraphs: [jump]))
        let source = Presentation(slides: [
            Slide(elements: [.textBox(box)], notes: notesBody), Slide(id: SlideID("end"))
        ])
        var package = try OPCPackage(data: source.data())
        let notes = "/ppt/notesSlides/notesSlide1.xml"
        let original = try #require(package.partData(notes)) + Data("<!-- notes metadata -->".utf8)
        package.setBinaryPart(notes, data: original)
        var deck = try Presentation(data: package.serialize())
        deck.insert(deck.slides[0], at: 0)
        let saved = try OPCPackage(data: deck.data())
        for number in 1...2 {
            let slide = "/ppt/slides/slide\(number).xml"
            let note = "/ppt/notesSlides/notesSlide\(number).xml"
            #expect(saved.partData(note) == original)
            #expect(saved.relationships(for: note).contains { $0.target == "../slides/slide\(number).xml" })
            #expect(saved.relationships(for: slide).contains { $0.target == "slide3.xml" })
            #expect(saved.relationships(for: note).contains { $0.target == "../slides/slide3.xml" })
        }
        let reopened = try Presentation(data: saved.serialize())
        #expect(Set(reopened.slides.map(\.id)).count == 3)
        for slide in reopened.slides.prefix(2) {
            #expect(slide.notes?.body.paragraphs.first?.runs.first?.hyperlink == .slide("end"))
        }
    }

    @Test func aCopyWithoutNotesDoesNotShowThoseOfTheOriginal() throws {
        var deck = try Presentation(data: Presentation(slides: [Slide(title: "A", notes: "Only here"), Slide()]).data())
        deck.insert(deck.slides[0], at: 0)
        deck.slides[1].notes = nil
        let saved = try OPCPackage(data: deck.data())
        #expect(try Presentation(data: saved.serialize()).slides.map { $0.notes?.plainText } == ["Only here", nil, nil])
        #expect(!saved.relationships(for: "/ppt/slides/slide2.xml").contains { $0.type.hasSuffix("/notesSlide") })
    }

    @Test(arguments: ["minor", "major"])
    func aCopiedShapeKeepsTheTextColourOfItsStyle(font: String) throws {
        let shape = AutoShape(.rectangle, frame: .inches(x: 1, y: 1, width: 3, height: 1), text: "White")
        var package = try OPCPackage(data: Presentation(slides: [Slide(elements: [.shape(shape)])]).data())
        let style = "<p:style><a:lnRef idx=\"0\"/><a:fillRef idx=\"0\"/><a:effectRef idx=\"0\"/><a:fontRef idx=\"\(font)\">"
            + "<a:schemeClr val=\"lt1\"/></a:fontRef></p:style>"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            .replacingOccurrences(of: "<p:txBody>", with: style + "<p:txBody>")
        package.setBinaryPart(path, data: Data(xml.utf8))
        var deck = try Presentation(data: package.serialize())
        var copy = deck.slides[0].elements[0]
        copy.shapeID = 90
        deck.slides[0].elements.append(copy)
        let saved = try Presentation(data: deck.data())
        let bodies = saved.slides[0].elements.compactMap { if case .shape(let shape) = $0 { shape.text } else { nil } }
        #expect(bodies.count == 2)
        #expect(bodies.last?.shapeStyle?.color == .scheme(.light1))
        #expect(bodies.last?.shapeStyle == bodies.first?.shapeStyle)
        #expect(try savedSlideXML(deck).components(separatedBy: "<p:style>").count == 3)
    }

    @Test func changingTextPreservesStyleTabsAndUnknownAttributes() throws {
        let text = TextBox("Original", frame: .inches(x: 1, y: 1, width: 3, height: 1))
        var package = try OPCPackage(data: Presentation(slides: [Slide(elements: [.textBox(text)])]).data())
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let style = """
        <p:style><a:lnRef idx="2"/><a:fillRef idx="3"/><a:effectRef idx="4"/><a:fontRef idx="minor"/></p:style>
        """
        let xml = source.replacingOccurrences(of: "<p:txBody>", with: style + "<p:txBody>")
            .replacingOccurrences(of: "<p:spPr>", with: "<p:spPr bwMode=\"gray\">")
            .replacingOccurrences(of: "<a:p>", with: "<a:p><a:pPr marL=\"4321\"><a:tabLst><a:tab pos=\"2500\"/></a:tabLst></a:pPr>")
            .replacingOccurrences(of: "<a:rPr ", with: "<a:rPr err=\"1\" ")
            .replacingOccurrences(of: "</p:sp>", with: "<p:extLst><p:ext uri=\"urn:test\"/></p:extLst></p:sp>")
        package.setBinaryPart(path, data: Data(xml.utf8))
        var deck = try Presentation(data: package.serialize())
        #expect(deck.replaceText("Original", with: "Changed") == 1)
        let saved = try OPCPackage(data: deck.data())
        let expected = xml.replacingOccurrences(of: "Original", with: "Changed")
        let expectedRoot = try XMLTreeParser.parse(Data(expected.utf8)).root
        #expect(try saved.xmlPart(path)?.root == expectedRoot)
    }

    @Test func unsafePreservedLinkRemovedEvenOnUntouchedSlide() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide()]).data())
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let opaque = """
        <v:item xmlns:v="urn:example"><a:hlinkClick r:id="unsafe"/></v:item>
        """
        let xml = source.replacingOccurrences(of: "</p:spTree>", with: opaque + "</p:spTree>")
        package.setBinaryPart(path, data: Data(xml.utf8))
        package.addRelationship(from: path, type: OPCRelationshipTypes.hyperlink,
                                target: "javascript:bad()", isExternal: true, preferredId: "unsafe")
        let deck = try Presentation(data: package.serialize())
        let saved = try OPCPackage(data: deck.data())
        #expect(!saved.relationships(for: path).contains { $0.target.contains("javascript:") })
        #expect(!String(decoding: try #require(saved.partData(path)), as: UTF8.self).contains("hlinkClick"))
    }

    @Test func deletingLinkDestinationDoesNotRedirectToReplacement() throws {
        let box = TextBox(TextBody("Go"), frame: .inches(x: 1, y: 1, width: 2, height: 1), hyperlink: .slide("target"))
        let deck = Presentation(slides: [Slide(elements: [.textBox(box)]), Slide(id: "target")])
        var source = try OPCPackage(data: deck.data())
        let main = "/ppt/presentation.xml"
        let xml = String(decoding: try #require(source.partData(main)), as: UTF8.self)
        let rel = try #require(source.relationships(for: main).first { $0.target == "slides/slide2.xml" })
        let show = """
        <p:custShowLst><p:custShow name="Show" id="1"><p:sldLst><p:sld r:id="\(rel.id)"/></p:sldLst></p:custShow></p:custShowLst>
        """
        let updated = xml.replacingOccurrences(of: "<p:defaultTextStyle>", with: show + "<p:defaultTextStyle>")
        source.setBinaryPart(main, data: Data(updated.utf8))
        var loaded = try Presentation(data: source.serialize())
        let original = try OPCPackage(data: loaded.data())
        #expect(original.partData(main) == source.partData(main))
        #expect(try original.xmlPart(main)?.root.firstChild(localName: "custShowLst") != nil)
        loaded.insert(loaded.slides[1], at: 1)
        let copied = try OPCPackage(data: loaded.data())
        let list = try #require(try copied.xmlPart(main)?.root.firstChild(localName: "custShowLst"))
        let ref = list.firstChild(localName: "custShow")?.firstChild(localName: "sldLst")?.firstChild(localName: "sld")
        let id = try #require(ref?[attribute: "r:id"])
        #expect(copied.relationships(for: main).contains { $0.id == id && $0.target == "slides/slide3.xml" })
        #expect(copied.relationships(for: path).contains { $0.target == "slide3.xml" })
        loaded.removeSlide(withID: "target")
        let saved = try OPCPackage(data: loaded.data())
        #expect(!saved.relationships(for: path).contains { $0.type == OPCRelationshipTypes.slide })
        #expect(!String(decoding: try #require(saved.partData(path)), as: UTF8.self).contains("hlinkClick"))
        let shows = try #require(try saved.xmlPart(main)?.root.firstChild(localName: "custShowLst"))
        let remaining = try #require(shows.firstChild(localName: "custShow")?.firstChild(localName: "sldLst"))
        #expect(remaining.children(localName: "sld").isEmpty)
    }

    @Test func editingNotesRetainsTheSlideAndUpdatesTheLinkedRun() throws {
        let paragraph = TextParagraph("Read", hyperlink: .url("https://example.org/before"))
        let notes = SpeakerNotes(TextBody(paragraphs: [paragraph]))
        var source = try OPCPackage(data: Presentation(slides: [Slide(notes: notes)]).data())
        let slideBytes = try #require(source.partData(path)) + Data("<!-- slide metadata -->".utf8)
        source.setBinaryPart(path, data: slideBytes)
        var deck = try Presentation(data: source.serialize())
        deck.slides[0].notes?.body.paragraphs[0].runs[0].hyperlink = .url("https://example.org/after")
        let saved = try OPCPackage(data: deck.data())
        #expect(saved.partData(path) == slideBytes)
        let note = "/ppt/notesSlides/notesSlide1.xml"
        let links = saved.relationships(for: note).filter(\.isExternal)
        #expect(links.map(\.target) == ["https://example.org/after"])
        let reopened = try Presentation(data: saved.serialize())
        let run = try #require(reopened.slides[0].notes?.body.paragraphs.first?.runs.first)
        #expect(run.hyperlink == .url("https://example.org/after"))
    }

    @Test func foldedTitleEditReplacesAllOriginalRuns() throws {
        let slide = Slide(layout: .titleSlide, title: "First last")
        var source = try OPCPackage(data: Presentation(slides: [slide]).data())
        let xml = String(decoding: try #require(source.partData(path)), as: UTF8.self)
        let split = xml.replacingOccurrences(of: "First last", with: "First</a:t></a:r><a:r><a:t> last")
        source.setBinaryPart(path, data: Data(split.utf8))
        var deck = try Presentation(data: source.serialize())
        #expect(deck.slides[0].title == "First last")
        deck.slides[0].title = "Updated"
        let reopened = try Presentation(data: deck.data())
        #expect(reopened.slides[0].title == "Updated")
    }

    private func deck(body paragraphs: String, layout: SlideLayoutKind = .titleAndContent) throws -> Presentation {
        let slide = Slide(layout: layout, title: "Title", subtitle: "SEED")
        var source = try OPCPackage(data: Presentation(slides: [slide]).data())
        let xml = String(decoding: try #require(source.partData(path)), as: UTF8.self)
        let paragraph = try #require(xml.range(of: "<a:p>(?:(?!<a:p>).)*SEED.*?</a:p>", options: .regularExpression))
        source.setBinaryPart(path, data: Data(xml.replacingCharacters(in: paragraph, with: paragraphs).utf8))
        return try Presentation(data: source.serialize())
    }

    private func savedSlideXML(_ deck: Presentation) throws -> String {
        String(decoding: try #require(OPCPackage(data: deck.data()).partData(path)), as: UTF8.self)
    }

    @Test func insertingTextBeforeAFieldKeepsTheReadingOrder() {
        let field = TextRun.field(.slideNumber, displayText: "1")
        let updated = TextParagraph(runs: [field]).replacingText(with: "第1")
        #expect(updated.plainText == "第1")
        #expect(updated.runs == [TextRun("第"), field])
    }

    @Test func paragraphDefaultsAndExplicitRunFormatting() throws {
        let paragraphs = """
        <a:p><a:pPr><a:defRPr sz="2800" b="1"/></a:pPr><a:r><a:t>First</a:t></a:r>
        <a:r><a:rPr b="0"/><a:t>Second</a:t></a:r></a:p>
        """
        let deck = try deck(body: paragraphs)
        for version in [deck, try Presentation(data: deck.data())] {
            let paragraphs = version.slides[0].elements.compactMap { element -> TextParagraph? in
                guard case .textBox(let box) = element else { return nil }
                return box.text.paragraphs.first { $0.plainText == "FirstSecond" }
            }
            let runs = try #require(paragraphs.first?.runs)
            #expect(runs.map(\.style.fontSize) == [28, 28])
            #expect(runs.map(\.style.isBold) == [true, false])
        }
    }

    @Test func templateMatchesAnAccentSplitAcrossRuns() throws {
        let runs = "<a:r><a:t>Before {{cafe</a:t></a:r><a:r><a:rPr b=\"1\"/><a:t>\u{301}}} after</a:t></a:r>"
        var deck = try deck(body: "<a:p>\(runs)</a:p>")
        #expect(deck.replaceText(["{{café}}": "Tea"]) == 1)
        #expect(deck.plainText() == "Title\nBefore Tea after")
        #expect(try Presentation(data: deck.data()).plainText() == "Title\nBefore Tea after")
    }

    @Test func changingAnImportedLayoutChangesItsRelationship() throws {
        let bytes = try Presentation(slides: [Slide(layout: .titleAndContent)]).data()
        var deck = try Presentation(data: bytes)
        #expect(deck.slides[0].layout == .titleAndContent)
        deck.slides[0].layout = .blank
        let updated = try deck.data()
        let saved = try OPCPackage(data: updated)
        let rel = try #require(saved.relationships(for: path).first { $0.type == OPCRelationshipTypes.slideLayout })
        let layout = OPCPackage.resolveTarget(rel.target, relativeTo: path)
        #expect(try saved.xmlPart(layout)?.root[attribute: "type"] == "blank")
        #expect(try Presentation(data: updated).slides[0].layout == .blank)
    }

    @Test func notesEditUpdatesTheSameNonemptyBodyThatWasRead() throws {
        var source = try OPCPackage(data: Presentation(slides: [Slide(notes: "Original")]).data())
        let note = "/ppt/notesSlides/notesSlide1.xml"
        let empty = """
        <p:sp><p:nvSpPr><p:cNvPr id="19" name="Empty"/><p:cNvSpPr/><p:nvPr><p:ph type="body" idx="1"/></p:nvPr>
        </p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:p/></p:txBody></p:sp>
        """
        let xml = String(decoding: try #require(source.partData(note)), as: UTF8.self)
        let first = try #require(xml.range(of: "<p:sp>"))
        source.setBinaryPart(note, data: Data(xml.replacingCharacters(in: first, with: empty + "<p:sp>").utf8))
        var deck = try Presentation(data: source.serialize())
        #expect(deck.slides[0].notes?.plainText == "Original")
        deck.slides[0].notes = "Updated"
        let bytes = try deck.data()
        let root = try #require(try OPCPackage(data: bytes).xmlPart(note)?.root)
        let tree = try #require(root.firstChild(localName: "cSld")?.firstChild(localName: "spTree"))
        let bodies = tree.children(localName: "sp").filter {
            $0.firstChild(localName: "nvSpPr")?.firstChild(localName: "nvPr")?.firstChild(localName: "ph")?[attribute: "type"] == "body"
        }
        #expect(bodies.compactMap { $0.firstChild(localName: "txBody")?.textContent } == ["", "Updated"])
        #expect(try Presentation(data: bytes).slides[0].notes?.plainText == "Updated")
    }

    @Test func overlyWideTableIsRejectedInsteadOfTruncated() {
        let table = SlideTable(headers: Array(repeating: "X", count: 1_025), rows: [])
        let deck = Presentation(slides: [Slide(elements: [.table(SlideTableElement(table))])])
        do {
            _ = try deck.data()
            Issue.record("Expected the 1024-column limit to be enforced")
        } catch OfficeError.limitExceeded(let detail) {
            #expect(detail.contains("1024"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func editingOneParagraphKeepsTheOthersInOrder() throws {
        let paragraphs = ["First", "Second", "Third"].map { "<a:p><a:pPr marL=\"9\"/><a:r><a:t>\($0) line</a:t></a:r></a:p>" }
        var deck = try deck(body: paragraphs.joined())
        _ = deck.replaceText("Third", with: "Last")
        let xml = try savedSlideXML(deck)
        #expect(xml.contains(paragraphs[0] + paragraphs[1] + paragraphs[2].replacingOccurrences(of: "Third", with: "Last")))
    }

    @Test func editingAcrossRunsKeepsLineBreaksAndFormattingInPlace() throws {
        let runs = "<a:r><a:rPr b=\"1\"/><a:t>one</a:t></a:r><a:r><a:rPr i=\"1\"/><a:t> two</a:t></a:r><a:br/>"
            + "<a:r><a:t>three </a:t></a:r><a:r><a:rPr b=\"1\"/><a:t>four</a:t></a:r>"
        var deck = try deck(body: "<a:p>\(runs)</a:p>")
        _ = deck.replaceText("one two", with: "1 2")
        #expect(deck.plainText().contains("1 2\nthree four"))
        let reopened = try Presentation(data: deck.data())
        #expect(reopened.plainText().contains("1 2\nthree four"))
        #expect(try savedSlideXML(deck).contains("<a:rPr b=\"1\"/><a:t>four</a:t>"))
    }

    @Test(arguments: [
        ("<b/><c/>", "<a/><b/><c/>"), ("<a/><b/><c/>", "<a/><c/>"), ("<r>1</r><br/><r>2</r>", "<r>1</r><r>x</r><br/><r>2</r>"),
        ("<r>1</r><r>2</r><br/><r>3</r><r>4</r>", "<r>12</r><br/><r>34</r>"), ("<r>1</r>", "<r>1</r><br/><r>2</r><br/><r>3</r>")
    ])
    func patchingACompleteSourceGivesTheNewElement(old: String, new: String) throws {
        let before = try XMLTreeParser.parse("<x>\(old)</x>").root
        let after = try XMLTreeParser.parse("<x>\(new)</x>").root
        var source = before
        source.applyChanges(from: before, to: after)
        #expect(source == after)
    }

    @Test func editingTextWithANewlineInsideARunReplacesIt() throws {
        let runs = "<a:r><a:t>Old </a:t></a:r><a:r><a:t>\n</a:t></a:r><a:r><a:t>second line</a:t></a:r>"
        var deck = try deck(body: "<a:p>\(runs)</a:p>")
        _ = deck.replaceText("Old", with: "New")
        let text = try Presentation(data: deck.data()).plainText()
        #expect(text.contains("New \nsecond line"))
        #expect(!text.contains("Old"))
        #expect(text.components(separatedBy: "second line").count == 2)
    }

    /// The accent joins the letter of the run before it, so counting characters per run gives another total.
    @Test func editingTextWhoseAccentStartsTheNextRun() {
        let bold = TextStyle(isBold: true)
        let paragraph = TextParagraph(runs: [TextRun("e"), TextRun("\u{301}X", style: bold)])
        let edited = paragraph.replacingText(with: "e\u{301}Y")
        #expect(edited.plainText == "e\u{301}Y")
        #expect(edited.runs.last?.style == bold)
    }

    /// PowerPoint shows the SVG version of a picture if there is one.
    @Test func aNewPictureReplacesItsVectorVersionToo() throws {
        let png = try #require(Data(
            base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        ))
        let picture = Picture(ImageAsset(data: png), frame: .inches(x: 1, y: 1, width: 1, height: 1))
        var package = try OPCPackage(data: Presentation(slides: [Slide(elements: [.picture(picture)])]).data())
        let vector = """
        <a:lum bright="9"/><a:extLst><a:ext uri="{96DAC541-7B7A-43D3-8B79-37D633B846F1}"><asvg:svgBlip
        xmlns:asvg="http://schemas.microsoft.com/office/drawing/2016/SVG/main" r:embed="rIdSVG"/></a:ext></a:extLst></a:blip>
        """
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let end = try #require(source.range(of: "<a:blip r:embed=\"[^\"]*\"/>", options: .regularExpression)).upperBound
        let xml = source[..<end].dropLast(2) + ">" + vector + source[end...]
        package.setBinaryPart(path, data: Data(xml.utf8))
        package.setBinaryPart("/ppt/media/a.svg", defaultExtensionType: ("svg", "image/svg+xml"), data: Data("<svg/>".utf8))
        package.addRelationship(from: path, type: OPCRelationshipTypes.image, target: "../media/a.svg", preferredId: "rIdSVG")
        var deck = try Presentation(data: package.serialize())
        guard case .picture(var opened) = deck.slides[0].elements[0] else { Issue.record("Expected a picture"); return }
        opened.altText = "Dot"
        deck.slides[0].elements[0] = .picture(opened)
        #expect(try savedSlideXML(deck).contains("svgBlip"))
        opened.image = ImageAsset(data: png + Data([0]))
        deck.slides[0].elements[0] = .picture(opened)
        let saved = try savedSlideXML(deck)
        #expect(!saved.contains("svgBlip"))
        #expect(saved.contains("bright=\"9\""))
    }

    @Test func patchingKeepsUnmodeledChildrenInSchemaOrder() throws {
        func parse(_ xml: String) throws -> SwiftOfficeCore.XMLElement { try XMLTreeParser.parse("<spPr>\(xml)</spPr>").root }
        var source = try parse("<xfrm/><prstGeom/><effectLst/><extLst/>")
        try source.applyChanges(from: parse("<xfrm/><prstGeom/>"), to: parse("<xfrm/><prstGeom/><solidFill/><ln/>"))
        #expect(try source == parse("<xfrm/><prstGeom/><solidFill/><ln/><effectLst/><extLst/>"))
    }

    /// PowerPoint and Keynote write `100000`, not the `100%` of the newest schema, and LibreOffice misreads the latter.
    @Test func untouchedMastersKeepTheirBulletSizeNotation() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SwiftOfficeTests/Fixtures/iwork_keynote.pptx")
        let bytes = try Data(contentsOf: fixture)
        let master = "/ppt/slideMasters/slideMaster1.xml"
        let source = try #require(try OPCPackage(data: bytes).partData(master))
        #expect(String(decoding: source, as: UTF8.self).contains("buSzPct val=\"100000\""))
        #expect(try OPCPackage(data: Presentation(data: bytes).data()).partData(master) == source)
    }
}
