import Foundation
import SwiftOffice
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX
import Testing

/// Slicers, timelines and threaded comments, with parts as Excel writes them ([MS-XLSX] 2.1).
@Suite("Slicers, timelines and threaded comments")
struct WorksheetOverlayTests {
    private static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let x14 = "http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"
    private static let x15 = "http://schemas.microsoft.com/office/spreadsheetml/2010/11/main"
    private static let threads = "http://schemas.microsoft.com/office/spreadsheetml/2018/threadedcomments"
    private static let alice = "{11111111-0000-4000-8000-000000000001}", bob = "{11111111-0000-4000-8000-000000000002}"
    private static let first = "{22222222-0000-4000-8000-000000000001}", reply = "{22222222-0000-4000-8000-000000000002}"

    private struct Part {
        let path: String
        let source: String
        let type: String
        let content: String
        let xml: String

        init(_ path: String, _ source: String, _ type: String, _ content: String, _ xml: String) {
            (self.path, self.source, self.type, self.content, self.xml) = (path, source, type, content, xml)
        }
    }

    private static let parts = [
        Part("/xl/slicers/slicer1.xml", "sheet", "http://schemas.microsoft.com/office/2007/relationships/slicer",
            "application/vnd.ms-excel.slicer+xml", """
        <slicers xmlns="\(x14)"><slicer name="Region" cache="Slicer_Region" caption="Pick a region" startItem="1" rowHeight="241300"/>\
        <slicer name="Kind" cache="Slicer_Kind" rowHeight="241300"/><slicer name="Lost" cache="Slicer_Lost" rowHeight="1"/></slicers>
        """),
        Part("/xl/slicerCaches/slicerCache1.xml", "book", "http://schemas.microsoft.com/office/2007/relationships/slicerCache",
         "application/vnd.ms-excel.slicerCache+xml", """
         <slicerCacheDefinition xmlns="\(x14)" name="Slicer_Region" sourceName="Region"><data><tabular pivotCacheId="77"><items count="3">\
         <i x="2" s="1"/><i x="0" s="1"/><i x="1"/></items></tabular></data></slicerCacheDefinition>
         """),
        Part("/xl/slicerCaches/slicerCache2.xml", "book", "http://schemas.microsoft.com/office/2007/relationships/slicerCache",
         "application/vnd.ms-excel.slicerCache+xml", """
         <slicerCacheDefinition xmlns="\(x14)" name="Slicer_Kind" sourceName="Kind1"><extLst><x:ext xmlns:x="\(main)" \
         uri="{2F2917AC-EB37-4324-AD4E-5DD8C200BD13}"><x15:tableSlicerCache xmlns:x15="\(x15)" tableId="7" column="2"/></x:ext></extLst>\
         </slicerCacheDefinition>
         """),
        Part("/xl/tables/table9.xml", "sheet", OPCNamespaces.relationships + "/table",
         "application/vnd.openxmlformats-officedocument.spreadsheetml.table+xml", """
         <table xmlns="\(main)" id="7" name="T" displayName="T" ref="A1:B4"><autoFilter ref="A1:B4"><filterColumn colId="1"><filters>\
         <filter val="Big"/></filters></filterColumn></autoFilter><tableColumns count="2"><tableColumn id="1" name="Region"/>\
         <tableColumn id="2" name="Kind"/></tableColumns></table>
         """),
        Part("/xl/pivotCache/pivotCacheDefinition9.xml", "book", OPCNamespaces.relationships + "/pivotCacheDefinition",
         "application/vnd.openxmlformats-officedocument.spreadsheetml.pivotCacheDefinition+xml", """
         <pivotCacheDefinition xmlns="\(main)"><cacheSource type="worksheet"><worksheetSource ref="A1:B4" sheet="S"/></cacheSource>\
         <cacheFields count="1"><cacheField name="Region"><sharedItems count="3"><s v="East"/><s v="North"/><s v="West"/></sharedItems>\
         </cacheField></cacheFields><extLst><ext uri="{725AE2AE-9491-48be-B2B4-4EB974FC3084}"><x14:pivotCacheDefinition xmlns:x14="\(x14)" \
         pivotCacheId="77"/></ext></extLst></pivotCacheDefinition>
         """),
        Part("/xl/timelines/timeline1.xml", "sheet", "http://schemas.microsoft.com/office/2011/relationships/timeline",
         "application/vnd.ms-excel.timeline+xml", """
         <timelines xmlns="\(x15)"><timeline name="Sold" cache="NativeTimeline_Sold" caption="Sold on" \
         level="1" selectionLevel="1"/></timelines>
         """),
        Part("/xl/timelineCaches/timelineCache1.xml", "book", "http://schemas.microsoft.com/office/2011/relationships/timelineCache",
         "application/vnd.ms-excel.timelineCache+xml", """
         <timelineCacheDefinition xmlns="\(x15)" name="NativeTimeline_Sold" sourceName="Sold"><state minimalRefreshVersion="6" \
         lastRefreshVersion="6" pivotCacheId="77" filterType="dateBetween"><selection startDate="2024-04-01T00:00:00" \
         endDate="2024-06-30T00:00:00"/><bounds startDate="2024-01-01T00:00:00" endDate="2025-01-01T00:00:00"/>\
         </state></timelineCacheDefinition>
         """),
        Part("/xl/threadedComments/threadedComment1.xml", "sheet",
         "http://schemas.microsoft.com/office/2017/10/relationships/threadedComment", "application/vnd.ms-excel.threadedcomments+xml", """
         <ThreadedComments xmlns="\(threads)"><threadedComment ref="B2" dT="2024-05-06T07:08:09.50" personId="\(bob)" id="\(reply)" \
         parentId="\(first)"><text>Yes, done</text></threadedComment><threadedComment ref="B2" dT="2024-05-05T10:00:00.00" \
         personId="\(alice)" id="\(first)" done="1"><text>@Bob Zimmer please check</text><mentions><mention mentionpersonId="\(bob)" \
         mentionId="{33333333-0000-4000-8000-000000000001}" startIndex="0" length="11"/></mentions></threadedComment></ThreadedComments>
         """),
        Part("/xl/persons/person.xml", "book", "http://schemas.microsoft.com/office/2017/10/relationships/person",
            "application/vnd.ms-excel.person+xml", """
        <personList xmlns="\(threads)"><person displayName="Alice Young" id="\(alice)" userId="a" providerId="None"/>\
        <person displayName="Bob Zimmer" id="\(bob.lowercased())" userId="b" providerId="None"/></personList>
        """)
    ]

    private static let anchor = """
    <mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
    xmlns:sle="http://schemas.microsoft.com/office/drawing/2010/slicer"><mc:Choice Requires="sle"><xdr:twoCellAnchor><xdr:from>\
    <xdr:col>3</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>1</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from><xdr:to><xdr:col>5</xdr:col>\
    <xdr:colOff>0</xdr:colOff><xdr:row>9</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to><xdr:graphicFrame macro=""><xdr:nvGraphicFramePr>\
    <xdr:cNvPr id="5" name="Region"/><xdr:cNvGraphicFramePr/></xdr:nvGraphicFramePr><xdr:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/>\
    </xdr:xfrm><a:graphic><a:graphicData uri="http://schemas.microsoft.com/office/drawing/2010/slicer"><sle:slicer name="Region"/>\
    </a:graphicData></a:graphic></xdr:graphicFrame><xdr:clientData/></xdr:twoCellAnchor></mc:Choice></mc:AlternateContent>
    """

    private static func package() throws -> OPCPackage {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(.text("Region"))
        sheet["A9"] = Cell(.text("check"))
        sheet.comments[try CellAddress("B2")] = CellComment(
            author: "tc=\(first)", text: "[Threaded comment]\n\nComment:\n    @Bob Zimmer please check\nReply:\n    Yes, done"
        )
        sheet.comments[try CellAddress("C3")] = CellComment(author: "Carol", text: "check this note")
        sheet.addPicture(
            ImageAsset(data: try PNGCodec.encodeRGBA(width: 1, height: 1, rgba: [0, 0, 0, 255])), at: try CellAddress("H1"),
            size: .pt(width: 9, height: 9)
        )
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let drawing = try #require(package.partPaths.first { $0.hasPrefix("/xl/drawings/drawing") })
        let shapes = String(decoding: try #require(package.partData(drawing)), as: UTF8.self)
        package.setBinaryPart(drawing, contentType: package.contentType(forPart: drawing), data: Data(
            shapes.replacing("</xdr:wsDr>", with: anchor + "</xdr:wsDr>").utf8
        ))
        for part in parts {
            package.setBinaryPart(part.path, contentType: part.content, data: Data(part.xml.utf8))
            let source = part.source == "book" ? "/xl/workbook.xml" : "/xl/worksheets/sheet1.xml"
            _ = package.addRelationship(from: source, type: part.type, target: OPCPackage.relativeTarget(to: part.path, from: source))
        }
        return package
    }

    private static func book() throws -> Workbook { try Workbook(data: package().serialize()) }

    @Test func slicersAreRead() throws {
        let slicers = try Self.book().sheets[0].slicers
        try #require(slicers.map(\.name) == ["Region", "Kind", "Lost"])
        #expect(slicers[0].caption == "Pick a region" && slicers[0].startItem == 1 && slicers[0].columnName == "Region")
        #expect(slicers[0].anchor?.description == "D2:F10" && slicers[1].anchor == nil)
        #expect(slicers[0].selectedItems == ["West", "East"], "from the cache of the pivot table")
        #expect(slicers[1].sourceName == "Kind1" && slicers[1].columnName == "Kind"
            && slicers[1].selectedItems == ["Big"], "from the table")
        #expect(slicers[2].selectedItems == nil && slicers[2].sourceName.isEmpty, "a cache that is missing")
    }

    @Test func timelinesAreRead() throws {
        let timeline = try #require(Self.book().sheets[0].timelines.first)
        #expect(timeline.name == "Sold" && timeline.caption == "Sold on" && timeline.sourceName == "Sold" && timeline.level == .quarters)
        #expect(timeline.selectionStart == Date(timeIntervalSince1970: 1_711_929_600))
        #expect(timeline.selectionEnd == Date(timeIntervalSince1970: 1_719_705_600))
    }

    @Test func conversationsAreRead() throws {
        let sheet = try Self.book().sheets[0], comments = sheet.threadedComments
        try #require(comments.map(\.id) == [Self.first, Self.reply], "replies come after what they answer")
        #expect(comments.map(\.author) == ["Alice Young", "Bob Zimmer"] && comments.map(\.cellAddress.description) == ["B2", "B2"])
        #expect(comments[0].mentions == ["Bob Zimmer"] && comments[0].parentId == nil && comments[1].parentId == Self.first)
        #expect(comments.allSatisfy(\.isResolved) && comments[1].text == "Yes, done")
        #expect(comments[1].timestamp == Date(timeIntervalSince1970: 1_714_979_289.5))
        #expect(sheet.comments.count == 2, "the notes are still there")
    }

    @Test func searchFindsAConversationOnce() throws {
        let found = try OfficeDocument(Self.book()).search("check")
        #expect(found.map(\.place) == ["S!A9", "note on S!C3", "comment on S!B2"])
        #expect(try OfficeDocument(Self.book()).search("yes, done").map(\.place) == ["comment on S!B2"])
    }

    @Test func savingKeepsTheParts() throws {
        var book = try Self.book()
        let before = book.sheets[0]
        book.sheets[0]["A5"] = Cell(.number(5))
        book.sheets[0].name = "Renamed"
        let saved = try book.data(), package = try OPCPackage(data: saved)
        for part in Self.parts where !part.path.contains("/tables/") && !part.path.contains("/pivotCache/") {
            #expect(package.partData(part.path) == Data(part.xml.utf8), "\(part.path)")
        }
        let after = try Workbook(data: saved).sheets[0]
        #expect(after.timelines == before.timelines && after.threadedComments == before.threadedComments)
        #expect(after.slicers.map(\.name) == before.slicers.map(\.name))
    }

    /// Comments that a caller removed must not come back through the source of the sheet.
    @Test func removedConversationsAreGone() throws {
        var sheet = try Self.book().sheets[0]
        sheet.comments[try CellAddress("B2")] = nil
        #expect(sheet.threadedComments.isEmpty)
        var document = try OfficeDocument(data: Self.package().serialize())
        _ = try document.sanitize()
        for document in [document, try OfficeDocument(data: document.data())] {
            #expect(document.search("check").map(\.place) == ["S!A9"])
            guard case .spreadsheet(let clean) = document else { Issue.record("no workbook"); return }
            #expect(clean.sheets[0].threadedComments.isEmpty)
        }
        let paths = try OPCPackage(data: document.data()).partPaths
        #expect(!paths.contains { $0.contains("threadedComment") || $0.contains("person") })
    }

    /// Also when a new note stands in the cell, and after the next save.
    @Test(arguments: [nil, CellComment(author: "Dora", text: "new")])
    func deletedConversationsStayDeletedInTheFile(replacement: CellComment?) throws {
        var book = try Self.book()
        let cell = try CellAddress("B2")
        book.sheets[0].comments[cell] = replacement
        #expect(book.sheets[0].threadedComments.isEmpty)
        for _ in 0..<2 {
            let data = try book.data(), package = try OPCPackage(data: data)
            #expect(!package.partPaths.contains { $0.contains("threadedComment") })
            let links = package.relationships(for: "/xl/worksheets/sheet1.xml")
            #expect(!links.contains { $0.type.hasSuffix("/threadedComment") } && links.contains { $0.type.hasSuffix("/slicer") })
            book = try Workbook(data: data)
            #expect(book.sheets[0].threadedComments.isEmpty && book.sheets[0].comments[cell] == replacement)
            #expect(OfficeDocument(book).search("yes, done").isEmpty)
            #expect(OfficeDocument(book).search("check").map(\.place) == ["S!A9", "note on S!C3"])
        }
    }

    /// Only the one that was removed goes, and one whose note is in another cell now goes there.
    @Test func otherConversationsStayInTheFile() throws {
        var package = try Self.package()
        let part = try #require(Self.parts.first { $0.path.contains("threadedComments") })
        let other = "<threadedComment ref=\"D4\" personId=\"\(Self.bob)\" id=\"{44444444-0000-4000-8000-000000000001}\">"
            + "<text>Another one</text></threadedComment></ThreadedComments>"
        package.setBinaryPart(part.path, contentType: part.content, data: Data(
            part.xml.replacing("</ThreadedComments>", with: other).utf8
        ))
        let source = try Workbook(data: package.serialize()), old = try CellAddress("B2"), new = try CellAddress("F7")
        var removed = source
        removed.sheets[0].comments[old] = nil
        let left = try Workbook(data: removed.data()).sheets[0].threadedComments
        #expect(left.map(\.text) == ["Another one"] && left.first?.author == "Bob Zimmer")

        var moved = source
        moved.sheets[0].comments[new] = moved.sheets[0].comments.removeValue(forKey: old)
        for sheet in [moved.sheets[0], try Workbook(data: moved.data()).sheets[0]] {
            #expect(sheet.threadedComments.map(\.cellAddress.description) == ["D4", "F7", "F7"])
            #expect(sheet.threadedComments.map(\.id).suffix(2) == [Self.first, Self.reply])
        }
    }

    /// Not every program writes a note for each conversation.
    @Test func conversationsWithoutNotesAreFound() throws {
        var package = try Self.package()
        let path = try #require(package.partPaths.first { $0.hasPrefix("/xl/comments") })
        let notes = String(decoding: try #require(package.partData(path)), as: UTF8.self).replacing("ref=\"B2\"", with: "ref=\"D4\"")
        package.setBinaryPart(path, contentType: package.contentType(forPart: path), data: Data(notes.utf8))
        var document = try OfficeDocument(data: package.serialize())
        #expect(document.search("yes, done").map(\.place).contains("comment on S!B2"))

        guard case .spreadsheet(var book) = document else { Issue.record("no workbook"); return }
        book.sheets[0].comments.removeAll()
        #expect(book.sheets[0].threadedComments.count == 2, "none of the notes was for this conversation")
        #expect(try document.sanitize().removedComments == 3)
        #expect(document.search("yes, done").isEmpty)
        #expect(try OfficeDocument(data: document.data()).search("yes, done").isEmpty)
    }

    /// The parts are read when someone asks for them, but with the limits that the file was opened with.
    @Test func overlaysKeepTheLimitsOfTheFile() throws {
        var package = try Self.package()
        let part = try #require(Self.parts.first { $0.path.contains("threadedComments") })
        let deep = String(repeating: "<x>", count: 30) + String(repeating: "</x>", count: 30)
        let xml = part.xml.replacing("</ThreadedComments>", with: deep + "</ThreadedComments>")
        package.setBinaryPart(part.path, contentType: part.content, data: Data(xml.utf8))
        let data = try package.serialize()
        var limits = SecurityLimits.standard
        #expect(try Workbook(data: data, limits: limits).sheets[0].threadedComments.count == 2)
        limits.maxXMLDepth = 25
        let sheet = try Workbook(data: data, limits: limits).sheets[0]
        #expect(sheet.threadedComments.isEmpty && sheet.slicers.count == 3, "only the part that is too deep is left out")
    }

    @Test func damagedPartsAreHarmless() throws {
        for part in Self.parts where !part.path.contains("/tables/") && !part.path.contains("/pivotCache/") {
            var package = try Self.package()
            package.setBinaryPart(part.path, contentType: part.content, data: Data("<broken".utf8))
            guard let sheet = try? Workbook(data: package.serialize()).sheets[0] else { continue }
            _ = (sheet.slicers, sheet.timelines, sheet.threadedComments)
        }
        let new = Worksheet(name: "New")
        #expect(new.slicers.isEmpty && new.timelines.isEmpty && new.threadedComments.isEmpty)
    }
}
