import Foundation
import Testing
@testable import SwiftDOCX

/// An edit of a shape or picture changes only the part of its source that says so.
@Suite("DOCX shape edits")
struct WordShapeEditTests {
    typealias Fixture = WordStructurePreservationTests
    typealias Element = SwiftOfficeCore.XMLElement

    private static let blip = "<a:blipFill dpi=\"96\"><a:blip r:embed=\"rIdImg\"/>"

    /// How the shapes are filled and outlined. None of it is what this library writes itself.
    static let looks: [String: String] = [
        "cropped picture": "\(blip)<a:srcRect l=\"5000\"/><a:stretch><a:fillRect t=\"-115561\" b=\"-13789\"/></a:stretch></a:blipFill>",
        "tiled picture": "\(blip)<a:tile tx=\"0\" ty=\"0\" sx=\"100000\" sy=\"100000\" flip=\"none\" algn=\"tl\"/></a:blipFill>",
        "gradient": "<a:gradFill rotWithShape=\"1\"><a:gsLst><a:gs pos=\"0\"><a:srgbClr val=\"FF0000\"/></a:gs></a:gsLst></a:gradFill>",
        "nothing": ""
    ]

    private static func shape(_ look: String, isInline: Bool) throws -> WordDocument {
        let graphic = """
        <wp:cNvGraphicFramePr><a:graphicFrameLocks/></wp:cNvGraphicFramePr><a:graphic><a:graphicData uri="u"><wps:wsp>\
        <wps:cNvPr id="7" name="Inner"/><wps:cNvSpPr txBox="1"/><wps:spPr bwMode="auto">\
        <a:xfrm flipH="1" rot="600000">\
        <a:off x="5" y="6"/><a:ext cx="1270000" cy="635000"/></a:xfrm>\
        <a:prstGeom prst="roundRect"><a:avLst><a:gd name="adj" fmla="9"/></a:avLst></a:prstGeom>\
        \(look)<a:ln w="25400" cap="rnd"><a:gradFill><a:gsLst/></a:gradFill><a:prstDash val="solid"/><a:round/>\
        <a:headEnd type="oval"/></a:ln>\
        <a:effectLst><a:glow rad="9"/></a:effectLst></wps:spPr><wps:style><a:lnRef idx="1"><a:srgbClr val="111111"/></a:lnRef></wps:style>\
        <wps:txbx id="3"><w:txbxContent><w:p w:rsidR="00AA"><w:r><w:t>Label</w:t></w:r></w:p></w:txbxContent></wps:txbx>\
        <wps:bodyPr rot="0" vert="horz" lIns="12700" tIns="25400" rIns="38100" bIns="50800" anchor="t"><a:noAutofit/></wps:bodyPr>\
        </wps:wsp></a:graphicData></a:graphic>
        """
        let properties = "<wp:docPr id=\"9\" name=\"Box\" descr=\"Alt\" title=\"Title\"><a:extLst/></wp:docPr>"
        let extent = "<wp:extent cx=\"1270000\" cy=\"635000\"/><wp:effectExtent l=\"1\" t=\"2\" r=\"3\" b=\"4\"/>"
        let frame = isInline ? "<wp:inline distL=\"7\">\(extent)\(properties)\(graphic)</wp:inline>" : """
        <wp:anchor distT="1" distL="7" behindDoc="0" relativeHeight="77" layoutInCell="0"><wp:simplePos x="0" y="0"/>\
        <wp:positionH relativeFrom="page"><wp:posOffset>127000</wp:posOffset></wp:positionH><wp:positionV relativeFrom="margin">\
        <wp:align>top</wp:align></wp:positionV>\(extent)<wp:wrapSquare wrapText="left" distL="3"/>\(properties)\(graphic)\
        <wp14:sizeRelH relativeFrom="page"><wp14:pctWidth>20000</wp14:pctWidth></wp14:sizeRelH></wp:anchor>
        """
        let extra = "xmlns:wps=\"http://schemas.microsoft.com/office/word/2010/wordprocessingShape\" \(wp14) mc:Ignorable"
        let wrapper = """
        <mc:AlternateContent><mc:Choice Requires="wps"><w:drawing>\(frame)</w:drawing></mc:Choice><mc:Fallback><w:pict/></mc:Fallback>\
        </mc:AlternateContent>
        """
        let run = "<w:r w:rsidRPr=\"00BB\"><w:rPr><w:noProof/><w:lang w:val=\"de-DE\"/></w:rPr>\(wrapper)</w:r>"
        let document = WordFixtures.wrap("<w:p>\(run)</w:p>")
            .replacingOccurrences(of: "mc:Ignorable", with: extra)
        return try WordDocument(data: WordFixtures.package(document: document))
    }

    private static let wp14 = "xmlns:wp14=\"http://schemas.microsoft.com/office/word/2010/wordprocessingDrawing\""

    /// Every attribute, text and element of the drawing by its path.
    private static func facts(_ document: WordDocument) throws -> [String: String] {
        var facts: [String: String] = [:]
        func visit(_ element: Element, _ path: String) {
            facts[path] = element.elementChildren.isEmpty ? element.textContent : ""
            for attribute in element.attributes where attribute.localName != "embed" && !attribute.name.hasPrefix("xmlns") {
                facts["\(path)@\(attribute.localName)"] = attribute.value
            }
            for child in element.elementChildren { visit(child, "\(path)/\(child.localName)") }
        }
        let run = try #require(try Fixture.body(document)[0].firstChild(localName: "r"))
        let drawing = try #require(run.firstDescendant(localName: "drawing")?.elementChildren.first)
        visit(drawing, "")
        facts["run"] = around(run)
        return facts
    }

    /// The run without the drawing in it.
    private static func around(_ element: Element) -> String {
        let attributes = element.attributes.map { "\($0.name)=\($0.value)" }.joined(separator: " ")
        let children = element.localName == "drawing" ? "" : element.elementChildren.map(around).joined()
        return "<\(element.name) \(attributes)>\(children)"
    }

    private static let fallback = "<mc:Fallback ><w:pict >"

    private static let box = "/graphic/graphicData/wsp"
    private static let fills = ["blipFill", "gradFill", "solidFill", "noFill"].map { "\(box)/spPr/\($0)" }

    /// Edits with the paths that they may change, and nothing else.
    private static let edits: [(name: String, paths: [String], edit: @Sendable (inout WordShape) -> Void)] = [
        ("width", ["/sizeRelH", "/extent@cx", "\(box)/spPr/xfrm/ext@cx"], { $0.width += 25 }),
        ("height", ["/extent@cy", "\(box)/spPr/xfrm/ext@cy"], { $0.height += 25 }),
        ("fill color", fills, { ($0.fillColor, $0.fillImage) = ("00FF00", nil) }),
        ("stroke color", ["\(box)/spPr/ln/gradFill", "\(box)/spPr/ln/solidFill"], { $0.strokeColor = "00FF00" }),
        ("no stroke", ["\(box)/spPr/ln/gradFill", "\(box)/spPr/ln/noFill"], { $0.strokeColor = nil }),
        ("stroke width", ["\(box)/spPr/ln@w"], { $0.strokeWidth = 4 }),
        ("dashes", ["\(box)/spPr/ln/prstDash@val"], { $0.isDashed = true }),
        ("rotation", ["\(box)/spPr/xfrm@rot"], { $0.rotation = 45 }),
        ("no rotation", ["\(box)/spPr/xfrm@rot"], { $0.rotation = 0 }),
        ("outline", ["\(box)/spPr/prstGeom"], { $0.geometry = .ellipse }),
        ("alternative text", ["/docPr@descr"], { $0.altText = "Other" }),
        ("no alternative text", ["/docPr@descr", "/docPr@title"], { $0.altText = nil }),
        ("vertical alignment", ["\(box)/bodyPr@anchor"], { $0.verticalAlignment = .bottom }),
        ("left padding", ["\(box)/bodyPr@lIns"], { $0.padding.left = 9 }),
        ("bottom padding", ["\(box)/bodyPr@bIns"], { $0.padding.bottom = 9 }),
        ("text", ["\(box)/txbx/txbxContent"], { $0.textBlocks = [.paragraph("New"), .paragraph("text")] }),
        ("position", ["/positionH/posOffset"], {
            guard case .floating(_, let y, let wrap) = $0.placement else { return }
            $0.placement = .floating(horizontalOffset: 33, verticalOffset: y, wrap: wrap)
        }),
        ("vertical position", ["/positionV"], {
            guard case .floating(let x, _, let wrap) = $0.placement else { return }
            $0.placement = .floating(horizontalOffset: x, verticalOffset: 33, wrap: wrap)
        }),
        ("anchor", ["/positionH@relativeFrom"], { if $0.placement != .inline { $0.horizontalAnchor = .margin } }),
        ("wrapping", ["/wrapSquare", "/wrapNone", "@behindDoc"], {
            guard case .floating(let x, let y, _) = $0.placement else { return }
            $0.placement = .floating(horizontalOffset: x, verticalOffset: y, wrap: .behindText)
        })
    ]

    private static func edited(_ document: WordDocument, _ edit: (inout WordShape) -> Void) throws -> (WordDocument, WordShape) {
        var (copy, result) = (document, WordShape(width: 0, height: 0))
        try Fixture.edit(&copy.sections[0].blocks, at: 0) {
            guard case .shape(var shape) = $0.content[0] else { return }
            edit(&shape)
            $0.content[0] = .shape(shape)
            result = shape
        }
        return (copy, result)
    }

    @Test("One property changes, the rest of the source stays", arguments: edits.indices) func oneProperty(index: Int) throws {
        let (name, paths, edit) = Self.edits[index]
        for (look, xml) in Self.looks {
            for isInline in [true, false] {
                let document = try Self.shape(xml, isInline: isInline)
                var before = try Self.facts(document)
                let (changed, shape) = try Self.edited(document, edit)
                guard changed != document else {
                    #expect(isInline && ["position", "vertical position", "anchor", "wrapping"].contains(name))
                    continue
                }
                let after = try Self.facts(changed)
                // What older applications show instead goes, because it is no longer the same.
                #expect(before["run"]?.contains(Self.fallback) == true)
                before["run"] = before["run"]?.replacingOccurrences(of: Self.fallback, with: "")
                let differences = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
                #expect(!differences.isEmpty, "\(name) of \(look)")
                let others = differences.filter { path in !paths.contains { path.hasPrefix($0) } }.sorted()
                #expect(others.isEmpty, "\(name) of \(look)")
                let reopened = try #require(try WordDocument(data: changed.data()).paragraphs.first?.content.first)
                #expect(reopened == .shape(shape), "\(name) of \(look)")
            }
        }
    }

    @Test func aDrawingCanMoveOutOfTheLineAndBack() throws {
        for isInline in [true, false] {
            let document = try Self.shape(Self.looks["cropped picture"] ?? "", isInline: isInline)
            let before = try Self.facts(document)
            let (changed, shape) = try Self.edited(document) {
                $0.placement = isInline ? .floating(horizontalOffset: 5, verticalOffset: 6, wrap: .square) : .inline
                ($0.horizontalAnchor, $0.verticalAnchor) = (.column, .paragraph)
            }
            let after = try Self.facts(changed)
            for (path, value) in before where path.hasPrefix("/graphic/") || path.hasPrefix("/docPr") { #expect(after[path] == value) }
            #expect(try WordDocument(data: changed.data()).paragraphs.first?.content.first == .shape(shape))
        }
    }

    @Test func anUneditedDrawingBringsItsRunAlong() throws {
        for moves in [true, false] {
            var document = try Self.shape(Self.looks["gradient"] ?? "", isInline: true)
            let before = try Self.facts(document)
            let drawing = document.paragraphs[0].content[0]
            if moves { try Fixture.edit(&document.sections[0].blocks, at: 0) { $0.content = [] } }
            document.append(.paragraph(WordParagraph(content: [.text(WordRun("moved")), drawing])))
            let run = try #require(try Fixture.body(document)[1].elementChildren.last)
            #expect(Self.around(run) == before["run"])
            #expect(try WordDocument(data: document.data()).blocks == document.blocks)
        }
    }

    private static func resized(_ drawing: String) throws -> Element {
        let extra = "xmlns:cx1=\"http://schemas.microsoft.com/office/drawing/2015/9/8/chartex\" \(wp14) mc:Ignorable"
        let xml = WordFixtures.wrap("<w:p><w:r><w:rPr><w:noProof/></w:rPr>\(drawing)</w:r></w:p>")
            .replacingOccurrences(of: "mc:Ignorable", with: extra)
        var document = try WordDocument(data: WordFixtures.package(document: xml))
        try Fixture.edit(&document.sections[0].blocks, at: 0) {
            guard case .image(var image) = $0.content[0] else { return }
            image.width += 10
            $0.content[0] = .image(image)
        }
        let reopened = try WordDocument(data: document.data())
        #expect(reopened.blocks == document.blocks)
        return try Fixture.body(document)[0]
    }

    @Test func aPositionInPercentSurvivesANewSize() throws {
        let place = { (offset: String) in "<wp:positionH relativeFrom=\"page\">\(offset)</wp:positionH>" }
        let inline = pictureXML(1).replacingOccurrences(of: "<w:r>", with: "").replacingOccurrences(of: "</w:r>", with: "")
        let positions = """
        <wp:anchor behindDoc="0"><wp:simplePos x="0" y="0"/><mc:AlternateContent><mc:Choice Requires="wp14">\
        \(place("<wp14:pctPosHOffset>5000</wp14:pctPosHOffset>"))</mc:Choice><mc:Fallback>\(place("<wp:posOffset>1</wp:posOffset>"))\
        </mc:Fallback></mc:AlternateContent><wp:positionV relativeFrom="page"><wp:posOffset>2</wp:posOffset></wp:positionV>
        """
        let saved = try Self.resized(inline.replacingOccurrences(of: "<wp:inline>", with: positions)
            .replacingOccurrences(of: "</wp:inline>", with: "</wp:anchor>"))
        let branches = try #require(saved.firstDescendant(localName: "AlternateContent"))
        let choice = try #require(branches.firstChild(localName: "Choice")?.firstChild(localName: "positionH"))
        let fallback = try #require(branches.firstChild(localName: "Fallback")?.firstChild(localName: "positionH"))
        #expect(choice.firstChild(localName: "pctPosHOffset")?.textContent == "5000")
        #expect(fallback.firstChild(localName: "posOffset")?.textContent == "1")
    }

    @Test func aChartAndThePictureInItsPlaceGrowTogether() throws {
        let picture = pictureXML(1).replacingOccurrences(of: "<w:r>", with: "").replacingOccurrences(of: "</w:r>", with: "")
        let chart = """
        <w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/><wp:docPr id="8" name="C"/><a:graphic>\
        <a:graphicData uri="chartex"><cx1:chart/></a:graphicData></a:graphic></wp:inline></w:drawing>
        """
        let branches = "<mc:Choice Requires=\"cx1\">\(chart)</mc:Choice><mc:Fallback>\(picture)</mc:Fallback>"
        let saved = try Self.resized("<mc:AlternateContent>\(branches)</mc:AlternateContent>")
        let drawings = WordIdentityTests.descendants(saved).filter { ["Choice", "Fallback"].contains($0.localName) }
        #expect(drawings.map { $0.firstDescendant(localName: "extent")?.attribute(localName: "cx") } == ["1397000", "1397000"])
        #expect(drawings.first?.firstDescendant(localName: "graphicData")?.attribute(localName: "uri") == "chartex")
        #expect(drawings.last?.firstDescendant(localName: "srcRect") != nil)
    }

    @Test func aPictureKeepsItsCropWhenItMovesOrGrows() throws {
        var document = try Fixture.open("<w:p>\(pictureXML(1))</w:p>")
        try Fixture.edit(&document.sections[0].blocks, at: 0) {
            guard case .image(var image) = $0.content[0] else { return }
            image.width += 10
            image.placement = .floating(horizontalOffset: 5, verticalOffset: 6, wrap: .square)
            $0.content[0] = .image(image)
        }
        #expect(try Fixture.body(document)[0].firstDescendant(localName: "srcRect")?.attribute(localName: "l") == "10000")
        #expect(try WordDocument(data: document.data()).blocks == document.blocks)
    }

    // MARK: - New documents

    /// The text of the only shape of a document, as pages show it, after the properties in the file have been changed.
    private static func text(_ changes: [(String, String)] = [], isRightToLeft: Bool? = nil) throws -> TextBody {
        let shape = WordShape(width: 90, height: 40, textBlocks: [.paragraph(WordParagraph(
            content: [.text(WordRun("Note"))], isRightToLeft: isRightToLeft
        ))])
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph(WordParagraph(content: [.shape(shape)]))]).data())
        var xml = String(decoding: try #require(package.partData("/word/document.xml")), as: UTF8.self)
        for (old, new) in changes {
            #expect(xml.contains(old))
            xml = xml.replacingOccurrences(of: old, with: new)
        }
        package.setBinaryPart("/word/document.xml", data: Data(xml.utf8))
        let elements = try WordDocument(data: package.serialize()).pages().page(at: 0).elements
        return try #require(elements.compactMap { if case .shape(let shape) = $0 { shape.text } else { nil } }.first)
    }

    @Test func textOfShapesStandsAsTheFileSays() throws {
        #expect(try Self.text().paragraphs[0].style.alignment == .leading, "without an alignment, lines start at the margin")
        let rtl = try Self.text(isRightToLeft: true)
        let stated = try Self.text([("<w:bidi/>", "<w:bidi/><w:jc w:val=\"left\"/>")], isRightToLeft: true)
        #expect(rtl.paragraphs[0].style.alignment == stated.paragraphs[0].style.alignment)
        let anchors = [("anchor=\"ctr\"", VerticalTextAnchor.middle), ("anchor=\"b\"", .bottom), ("anchor=\"t\"", .top), ("", .top)]
        for (anchor, place) in anchors {
            #expect(try Self.text([("anchor=\"ctr\"", anchor)]).verticalAnchor == place, "\(anchor)")
        }
    }

    @Test func buildersLeaveToTheStyleWhatTheyDoNotSay() throws {
        let plain = WordParagraph(style: .heading(1)) { WordRun("Heading") }
        #expect(plain.keepsWithNext == nil && plain.keepsLinesTogether == nil && plain.startsNewPage == nil)
        let package = try OPCPackage(data: WordDocument(blocks: [.paragraph(plain)]).data())
        let xml = String(decoding: try #require(package.partData("/word/document.xml")), as: UTF8.self)
        #expect(!xml.contains("keepNext") && !xml.contains("keepLines") && !xml.contains("pageBreakBefore"))
        #expect(WordParagraph(keepsWithNext: false) { WordRun("a") }.keepsWithNext == false)
    }

    @Test func chartsHaveTheColorsOfATheme() throws {
        let chart = OfficeChart(.line, categories: ["A", "B"], series: [ChartSeries(name: "S", values: [1, 2])])
        let withChart = WordBlock.paragraph(WordParagraph(content: [.chart(WordChart(chart, width: 200, height: 100))]))
        func themes(_ document: WordDocument) throws -> Int {
            let package = try OPCPackage(data: document.data())
            let targets = package.relationships(for: "/word/document.xml").filter { $0.type.hasSuffix("/theme") }
            for target in targets { #expect(package.hasPart("/word/" + target.target)) }
            return targets.count
        }
        let new = WordDocument(blocks: [.heading("Visits"), withChart])
        #expect(try themes(new) == 1)
        #expect(try themes(WordDocument(blocks: [.paragraph("a")])) == 1)
        let saved = try WordDocument(data: new.data())
        #expect(try saved.pages().export(.svg) == new.pages().export(.svg))
        #expect(try themes(saved) == 1)

        // Files without a theme keep it that way until they get a chart.
        var opened = try WordDocument(data: WordFixtures.package())
        #expect(try themes(opened) == 0)
        opened.append(.paragraph("More"))
        #expect(try themes(opened) == 0)
        opened.append(withChart)
        #expect(try themes(opened) == 1)
    }
}
