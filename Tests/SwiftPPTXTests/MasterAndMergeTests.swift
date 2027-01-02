import Foundation
import Testing
@testable import SwiftPPTX

@Suite("PowerPoint masters, color maps and merging")
struct MasterAndMergeTests {
    private let layout = "/ppt/slideLayouts/slideLayout7.xml"
    private let master = "/ppt/slideMasters/slideMaster1.xml"
    private let styles = "/ppt/tableStyles.xml"

    private func replace(_ old: String, with replacement: String, in path: String, package: inout OPCPackage) throws {
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        try #require(xml.contains(old))
        package.setBinaryPart(path, data: Data(xml.replacingOccurrences(of: old, with: replacement).utf8))
    }

    private func svg(_ deck: Presentation, _ index: Int) throws -> String {
        String(decoding: try deck.page(at: index).export(.svg), as: UTF8.self).uppercased()
    }

    private func mergedDeck() throws -> Presentation {
        let first = Presentation(slides: [Slide(background: .solid(.scheme(.accent1)))])
        let second = Presentation(theme: .midnight, slides: [
            Slide(background: .solid(.scheme(.accent1))), Slide(background: .solid(.scheme(.background1)))
        ])
        var target = try Presentation(data: first.data())
        var incoming = try OPCPackage(data: second.data())
        try replace("accent1=\"accent1\"", with: "accent1=\"accent2\"", in: master, package: &incoming)
        target.appendSlides(of: try Presentation(data: incoming.serialize()))
        return target
    }

    @Test func masterAndLayoutIDsShareOneSpace() throws {
        let package = try OPCPackage(data: mergedDeck().data())
        let presentation = try #require(try package.xmlPart("/ppt/presentation.xml"))
        let masters = try #require(presentation.root.firstChild(localName: "sldMasterIdLst"))
        var ids = masters.children(localName: "sldMasterId").compactMap { $0[attribute: "id"] }
        #expect(ids.count == 2)
        for path in package.partPaths where path.hasPrefix("/ppt/slideMasters/") && path.hasSuffix(".xml") {
            let list = try #require(try package.xmlPart(path)?.root.firstChild(localName: "sldLayoutIdLst"))
            ids += list.children(localName: "sldLayoutId").compactMap { $0[attribute: "id"] }
        }
        #expect(ids.count == 24)
        #expect(Set(ids).count == ids.count)
    }

    @Test func eachMasterSuppliesItsOwnColors() throws {
        let merged = try mergedDeck()
        for deck in [merged, try Presentation(data: merged.data())] {
            #expect(try svg(deck, 0).contains("#156082"))
            #expect(try svg(deck, 1).contains("#818CF8"))
            #expect(try svg(deck, 2).contains("#0F172A"))
        }
    }

    @Test func layoutAndSlideMapsLeaveDirectPaletteReferencesIntact() throws {
        let colors: [SchemeColor] = [.background1, .background1, .dark1, .light1, .accent1, .background1]
        var package = try OPCPackage(data: Presentation(slides: colors.map { Slide(background: .solid(.scheme($0))) }).data())
        let mapping = """
        <a:overrideClrMapping bg1="accent3" tx1="accent4" bg2="dk2" tx2="lt2"
        accent1="accent2" accent2="accent1" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6"
        hlink="hlink" folHlink="folHlink"/>
        """
        try replace("<a:masterClrMapping/>", with: mapping, in: layout, package: &package)
        // Only slides without an explicit color mapping inherit the layout override.
        for index in 5...6 {
            try replace("<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>", with: "",
                        in: "/ppt/slides/slide\(index).xml", package: &package)
        }
        for index in 2...4 {
            try replace("<a:masterClrMapping/>", with: mapping.replacingOccurrences(of: "bg1=\"accent3\"", with: "bg1=\"accent5\""),
                        in: "/ppt/slides/slide\(index).xml", package: &package)
        }
        let deck = try Presentation(data: package.serialize())
        for (index, expected) in ["#FFFFFF", "#A02B93", "#000000", "#FFFFFF", "#E97132", "#196B24"].enumerated() {
            #expect(try svg(deck, index).contains("FILL=\"\(expected)\""))
        }
    }

    @Test func differingLayoutRemainsRegistered() throws {
        let data = try Presentation(slides: [Slide()]).data()
        var target = try Presentation(data: data)
        var source = try OPCPackage(data: data)
        try replace("name=\"Blank\"", with: "name=\"Imported Blank\"", in: layout, package: &source)
        target.appendSlides(of: try Presentation(data: source.serialize()))
        let saved = try OPCPackage(data: target.data())
        let slide = "/ppt/slides/slide2.xml"
        let layoutPath = try relatedPart(from: slide, type: OPCRelationshipTypes.slideLayout, in: saved)
        #expect(layoutPath != layout)
        let masterPath = try relatedPart(from: layoutPath, type: OPCRelationshipTypes.slideMaster, in: saved)
        let list = try #require(try saved.xmlPart(masterPath)?.root.firstChild(localName: "sldLayoutIdLst"))
        let ids = list.children(localName: "sldLayoutId").compactMap { $0[attribute: "r:id"] }
        #expect(saved.relationships(for: masterPath).contains {
            ids.contains($0.id) && OPCPackage.resolveTarget($0.target, relativeTo: masterPath) == layoutPath
        })
    }

    private func relatedPart(from path: String, type: String, in package: OPCPackage) throws -> String {
        let rel = try #require(package.relationships(for: path).first { $0.type == type })
        return OPCPackage.resolveTarget(rel.target, relativeTo: path)
    }

    @Test func mergeKeepsBothTableStyleDefinitions() throws {
        func styled(_ number: Int) throws -> Presentation {
            var package = try OPCPackage(data: Presentation(slides: [Slide()]).data())
            let xml = """
            <a:tblStyleLst xmlns:a="\(OPCNamespaces.drawingML)" def="{00000000-0000-0000-0000-00000000000\(number)}">
              <a:tblStyle styleId="{00000000-0000-0000-0000-00000000000\(number)}" styleName="Style \(number)"/>
            </a:tblStyleLst>
            """
            package.setBinaryPart(styles, data: Data(xml.utf8))
            return try Presentation(data: package.serialize())
        }
        var deck = try styled(1)
        deck.appendSlides(of: try styled(2))
        let saved = try OPCPackage(data: deck.data())
        let list = try #require(try saved.xmlPart(styles)?.root)
        #expect(list.children(localName: "tblStyle").compactMap { $0[attribute: "styleName"] } == ["Style 1", "Style 2"])
    }

    @Test func emptyDestinationAdoptsSourceSize() throws {
        var deck = Presentation()
        deck.appendSlides(of: Presentation(slideSize: .standard4x3, slides: [Slide()]))
        #expect(try Presentation(data: deck.data()).slideSize == .standard4x3)
    }

    @Test func differentDefinitionsOfOneTableStyleRemainDistinct() throws {
        let id = "{AA112233-4455-6677-8899-000000000000}"
        let table = SlideTable(columnWidths: [.pt(100)], rows: [SlideTableRow(cells: ["Cell"])], styleGUID: id)
        let element = SlideTableElement(table, frame: .pt(x: 0, y: 0, width: 100, height: 24))
        let data = try Presentation(slides: [Slide(elements: [.table(element)])]).data()
        func makeDeck(_ color: String) throws -> Presentation {
            var package = try OPCPackage(data: data)
            let xml = """
            <a:tblStyleLst xmlns:a="\(OPCNamespaces.drawingML)" def="\(id)">
              <a:tblStyle styleId="\(id)" styleName="\(color)"><a:wholeTbl><a:tcStyle><a:fill>
                <a:solidFill><a:srgbClr val="\(color)"/></a:solidFill>
              </a:fill></a:tcStyle></a:wholeTbl></a:tblStyle>
            </a:tblStyleLst>
            """
            package.setBinaryPart(styles, data: Data(xml.utf8))
            return try Presentation(data: package.serialize())
        }
        var deck = try makeDeck("990011")
        deck.appendSlides(of: try makeDeck("2200FF"))
        let package = try OPCPackage(data: deck.data())
        let definitions = try #require(try package.xmlPart(styles)?.root.children(localName: "tblStyle"))
        let loaded = try Presentation(data: package.serialize())
        for (index, expected) in ["990011", "2200FF"].enumerated() {
            guard case .table(let item) = loaded.slides[index].elements.first else {
                Issue.record("Missing table")
                return
            }
            let style = definitions.first { $0[attribute: "styleId"] == item.table.styleGUID }
            #expect(style?[attribute: "styleName"] == expected)
        }
    }

    @Test func widescreenContentFitsAnExistingNarrowDeck() throws {
        var deck = Presentation(slideSize: .standard4x3, slides: [Slide()])
        let shape = AutoShape(.rectangle, frame: .inches(x: 12, y: 3, width: 1, height: 1))
        deck.appendSlides(of: Presentation(slides: [Slide(elements: [.shape(shape)])]))
        let saved = try Presentation(data: deck.data())
        #expect(saved.slideSize == .standard4x3)
        let frame = try #require(saved.slides[1].elements.first?.frame)
        #expect(frame.maxX <= saved.slideSize.width)
        #expect(frame.width == frame.height && frame.width > .zero)
    }

    @Test func numericSlideIDsWrapWithinTheSchemaRange() throws {
        let slides = [Slide(id: SlideID("slide-2147483647")), Slide(), Slide()]
        let package = try OPCPackage(data: Presentation(slides: slides).data())
        let root = try #require(try package.xmlPart("/ppt/presentation.xml")?.root)
        let list = try #require(root.firstChild(localName: "sldIdLst"))
        let ids = list.children(localName: "sldId").compactMap { $0[attribute: "id"].flatMap(UInt32.init) }
        #expect(Set(ids).count == 3)
        #expect(ids.allSatisfy { (256...2_147_483_647).contains($0) })
    }

    @Test func authoredSlidesKeepTheirThemeWhenAppended() throws {
        var first = Presentation(slides: [Slide()])
        let second = Presentation(theme: .midnight, slides: [Slide(background: .solid(.scheme(.accent1)))])
        first.appendSlides(of: second)
        #expect(try svg(first, 1).contains("#38BDF8"))
        #expect(try svg(Presentation(data: first.data()), 1).contains("#38BDF8"))
    }

    @Test func emptyCustomDestinationKeepsItsChosenCanvas() throws {
        var first = Presentation(slideSize: .standard4x3)
        first.appendSlides(of: Presentation(slides: [Slide()]))
        #expect(first.slideSize == .standard4x3)
    }
}
