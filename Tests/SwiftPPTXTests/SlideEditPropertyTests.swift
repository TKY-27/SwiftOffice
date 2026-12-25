import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

private struct Random {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(max(bound, 1)))
    }

    mutating func pick<T>(_ values: [T]) -> T { values[next(values.count)] }
}

/// Random edits through the public API. After each series, the saved file shows every edit, and nothing else changed.
@Suite("Random slide edits")
struct SlideEditPropertyTests {
    /// What the edits did to a slide, in the terms of `SlideEditSnapshot`.
    private struct Track {
        let origin: Int
        /// Beginnings of the facets that may differ.
        var changed: Set<String> = []
        var added: Set<String> = []
        /// A title was set on a slide without a placeholder for it.
        var hasNewPlaceholder = false
        var replacements: [(String, String)] = []
        var kinds: Set<ChartKind> = []
    }

    private struct State {
        let variant: SlideEditVariant
        var deck: Presentation
        var tracks: [SlideID: Track] = [:]
        var nextID: UInt32 = 100
        /// Property parts that an edit concerned.
        var properties: Set<String> = []
        var warned = false
        var replaced: [(String, String)] = []
        var log: [String] = []
    }

    // MARK: Fixture

    private static let words = ["Alpha", "Beta", "Gamma"]

    /// Every kind of element, each with markup that the model does not know.
    private static func source(_ variant: SlideEditVariant) throws -> Data {
        let types = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
        let dgm = "http://schemas.openxmlformats.org/drawingml/2006/diagram"
        let dsp = "http://schemas.microsoft.com/office/drawing/2008/diagram"
        let slide = "/ppt/slides/slide1.xml"
        func shape(_ id: Int, _ placeholder: String, _ text: String, _ rest: String = "") -> String {
            """
            <p:sp><p:nvSpPr><p:cNvPr id="\(id)" name="Shape \(id)"/><p:cNvSpPr/><p:nvPr>\(placeholder)</p:nvPr></p:nvSpPr>
            <p:spPr bwMode="auto"><a:xfrm>
            <a:off x="\(id)00" y="200"/><a:ext cx="5000000" cy="900000"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
            <a:solidFill><a:srgbClr val="112233"/></a:solidFill><a:effectLst><a:glow rad="9"/></a:effectLst></p:spPr>\(rest)
            <p:txBody><a:bodyPr><a:normAutofit/></a:bodyPr><a:lstStyle/><a:p><a:pPr marL="9"/><a:r><a:rPr b="1" err="1"/><a:t>\(text)</a:t>
            </a:r><a:r><a:rPr i="1"/><a:t> tail\(id)</a:t></a:r></a:p></p:txBody></p:sp>
            """
        }
        func frame(_ id: Int, _ graphic: String) -> String {
            """
            <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="\(id)" name="Frame \(id)"/><p:cNvGraphicFramePr/>
            <p:nvPr><p:custDataLst/></p:nvPr></p:nvGraphicFramePr><p:xfrm><a:off x="5" y="6"/><a:ext cx="900000" cy="900000"/></p:xfrm>
            <a:graphic>\(graphic)</a:graphic></p:graphicFrame>
            """
        }
        let cell = "<a:tc><a:txBody><a:bodyPr/><a:p><a:r><a:t>Beta</a:t></a:r></a:p></a:txBody><a:tcPr><a:cell3D/></a:tcPr></a:tc>"
        let table = """
        <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table"><a:tbl><a:tblPr/><a:tblGrid><a:gridCol w="9"/>
        <a:gridCol w="9"/></a:tblGrid><a:tr h="370840">\(cell)\(cell)<a:extLst/></a:tr></a:tbl></a:graphicData>
        """
        let diagram = "<a:graphicData uri=\"\(dgm)\"><dgm:relIds xmlns:dgm=\"\(dgm)\" r:dm=\"rId20\"/></a:graphicData>"
        let picture = """
        <p:pic><p:nvPicPr><p:cNvPr id="10" name="Picture"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="rId30">
        <a:lum bright="9"/></a:blip><a:srcRect l="5000"/><a:tile/></p:blipFill><p:spPr><a:xfrm><a:off x="1" y="2"/>
        <a:ext cx="800000" cy="800000"/></a:xfrm><a:prstGeom prst="rect"/><a:softEdge/></p:spPr></p:pic>
        """
        let group = """
        <p:grpSp><p:nvGrpSpPr><p:cNvPr id="12" name="Group"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="1" y="2"/>
        <a:ext cx="800" cy="800"/><a:chOff x="0" y="0"/><a:chExt cx="800" cy="800"/></a:xfrm></p:grpSpPr>\(shape(13, "", "Gamma"))</p:grpSp>
        """
        let style = "<p:style><a:lnRef idx=\"2\"/><a:fillRef idx=\"3\"/><a:effectRef idx=\"4\"/><a:fontRef idx=\"minor\"/></p:style>"
        let shapes = shape(7, "<p:ph type=\"title\"/>", "Alpha") + shape(8, "<p:ph idx=\"1\"/>", "Beta") + shape(9, "", "Gamma", style)
            + picture + frame(11, table) + group + frame(15, diagram) + """
            <mc:AlternateContent xmlns:mc="\(OPCNamespaces.markupCompatibility)"><mc:Choice xmlns:p14="\(OPCNamespaces.p14)" Requires="p14">
            \(shape(16, "", "Beta wrapped"))</mc:Choice><mc:Fallback>\(shape(16, "", "Beta wrapped"))</mc:Fallback></mc:AlternateContent>
            """
        let timing = "<p:timing><p:tnLst><p:par><p:cTn id=\"1\"/><p:spTgt spid=\"9\"/></p:par></p:tnLst></p:timing>"
        var deck = try variant.deck()
        deck.properties.title = "Plan"
        var package = try OPCPackage(data: deck.data())
        let xml = String(decoding: try #require(package.partData(slide)), as: UTF8.self)
            .replacingOccurrences(of: "</p:spTree>", with: shapes + "</p:spTree>")
            .replacingOccurrences(of: "</p:sld>", with: timing + "<p:extLst><p:ext uri=\"urn:x\"/></p:extLst></p:sld>")
        package.setBinaryPart(slide, data: Data(xml.utf8))
        package.setBinaryPart("/ppt/media/image1.png", defaultExtensionType: ("png", "image/png"), data: png)
        package.addRelationship(from: slide, type: OPCRelationshipTypes.image, target: "../media/image1.png", preferredId: "rId30")
        let paragraph = "<a:p><a:r><a:t>Alpha Beta</a:t></a:r></a:p>"
        package.setBinaryPart("/ppt/diagrams/data1.xml", data: Data("""
        <dgm:dataModel xmlns:dgm="\(dgm)" xmlns:a="\(OPCNamespaces.drawingML)"><dgm:ptLst><dgm:pt><dgm:t><a:bodyPr/>
        \(paragraph)</dgm:t></dgm:pt></dgm:ptLst><dgm:extLst>
        <a:ext uri="urn:x"><dsp:dataModelExt xmlns:dsp="\(dsp)" relId="rId21"/></a:ext></dgm:extLst></dgm:dataModel>
        """.utf8))
        package.setBinaryPart("/ppt/diagrams/drawing1.xml", data: Data("""
        <dsp:drawing xmlns:dsp="\(dsp)" xmlns:a="\(OPCNamespaces.drawingML)"><dsp:spTree><dsp:nvGrpSpPr/><dsp:grpSpPr/>
        <dsp:sp><dsp:nvSpPr><dsp:cNvPr id="0" name=""/></dsp:nvSpPr><dsp:spPr/><dsp:txBody><a:bodyPr/>\(paragraph)</dsp:txBody></dsp:sp>
        </dsp:spTree></dsp:drawing>
        """.utf8))
        package.addRelationship(from: slide, type: types + "diagramData", target: "../diagrams/data1.xml", preferredId: "rId20")
        package.addRelationship(
            from: slide, type: "http://schemas.microsoft.com/office/2007/relationships/diagramDrawing",
            target: "../diagrams/drawing1.xml", preferredId: "rId21"
        )
        let app = String(decoding: try #require(package.partData("/docProps/app.xml")), as: UTF8.self)
            .replacingOccurrences(of: "</Properties>", with: "<Template>Haus</Template></Properties>")
        package.setBinaryPart("/docProps/app.xml", data: Data(app.utf8))
        let core = String(decoding: try #require(package.partData("/docProps/core.xml")), as: UTF8.self)
            .replacingOccurrences(of: "</cp:coreProperties>", with: "<dc:language>de-CH</dc:language></cp:coreProperties>")
        package.setBinaryPart("/docProps/core.xml", data: Data(core.utf8))
        deck = try Presentation(data: package.serialize())
        deck.slides[0].notes = "Alpha notes"
        deck.append(Slide(
            layout: .titleAndContent, title: "Beta second", subtitle: "Gamma body",
            comments: [SlideComment(author: "Ann", text: "Alpha comment")]
        ))
        deck.append(Slide(background: .solid(.rgb(9, 8, 7)), transition: .init(.fade)))
        var finished = try OPCPackage(data: deck.data())
        try variant.finish(&finished)
        return try finished.serialize()
    }

    private static let png = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )!

    // MARK: Edits

    private static func change(_ state: inout State, _ random: inout Random) throws {
        let slide = random.next(state.deck.slides.count), kind = random.next(34)
        state.log.append("\(kind)@\(slide)")
        let text = "\(random.pick(words)) \(random.next(1000))"
        switch kind {
        case 0..<3: changeText(kind, &state, slide, random.next(5) == 0 ? nil : text)
        case 3..<14: changeElement(kind, &state, slide, text, &random)
        case 14..<20: changeChart(kind, &state, slide, text, &random)
        case 20..<25: changeSlide(kind, &state, slide, text, &random)
        case 25..<29: moveSlide(kind, &state, slide)
        case 29:
            let word = random.pick(words), new = "Delta\(random.next(1000))"
            let expected = texts(state.deck).reduce(0) { $0 + $1.components(separatedBy: word).count - 1 }
            for (id, track) in state.tracks {
                var track = track
                track.replacements.append((word, new))
                let hasChart = state.deck.slides.contains { $0.id == id && $0.elements.contains { charts(in: $0).contains(word) } }
                if hasChart { track.changed.formUnion(chartData) }
                state.tracks[id] = track
            }
            state.replaced.append((word, new))
            #expect(state.deck.replaceText(word, with: new) == expected, "\(state.log)")
            #expect(!texts(state.deck).joined(separator: "\n").contains(word), "\(state.log)")
        case 30:
            state.deck.properties.subject = text
            state.deck.properties.customProperties["Count"] = .integer(random.next(9))
            state.properties.formUnion(["core/subject"])
        case 31: try reopen(&state)
        default: changeKind(&state, slide, &random)
        }
    }

    private static func mark(_ state: inout State, _ slide: Int, _ facets: String...) {
        state.tracks[state.deck.slides[slide].id]?.changed.formUnion(facets)
    }

    private static func changeText(_ kind: Int, _ state: inout State, _ slide: Int, _ text: String?) {
        func id(_ role: SlideTextRole) -> String? {
            state.deck.slides[slide].elementIndex(of: role).map { state.deck.slides[slide].elements[$0].shapeID.map(String.init) ?? "?" }
        }
        func markText(_ role: SlideTextRole) {
            if let id = id(role) { return mark(&state, slide, id + "/txBody") }
            // Shapes 2 and 3 of the second slide are its title and its body.
            if state.tracks[state.deck.slides[slide].id]?.origin != 0 { mark(&state, slide, role == .title ? "2/" : "3/") }
            state.tracks[state.deck.slides[slide].id]?.hasNewPlaceholder = true
        }
        switch kind {
        case 0:
            markText(.title)
            state.deck.slides[slide].title = text
            #expect(state.deck.slides[slide].title == text, "\(state.log)")
        case 1:
            markText(.subtitle)
            state.deck.slides[slide].subtitle = text
            #expect(state.deck.slides[slide].subtitle == text, "\(state.log)")
        default:
            mark(&state, slide, "/notesSlide")
            state.deck.slides[slide].notes = text.map { SpeakerNotes($0) }
        }
        // Wherever the text stands, an edit that shows the old one does not count.
        if let text { #expect(state.deck.slides[slide].plainText(options: .everything).contains(text), "\(state.log)") }
    }

    private static func changeElement(_ kind: Int, _ state: inout State, _ slide: Int, _ text: String, _ random: inout Random) {
        guard !state.deck.slides[slide].elements.isEmpty else {
            let box = TextBox(TextBody(text), frame: .inches(x: 1, y: 1, width: 2, height: 1), name: "New", shapeID: state.nextID)
            state.tracks[state.deck.slides[slide].id]?.added.insert(String(state.nextID))
            state.nextID += 1
            state.deck.slides[slide].elements.append(.textBox(box))
            return
        }
        let index = random.next(state.deck.slides[slide].elements.count)
        var element = state.deck.slides[slide].elements[index]
        let id = element.shapeID.map(String.init) ?? "?"
        switch kind {
        case 3, 4, 5:
            guard edit(&element, text) else { return }
            mark(&state, slide, id == "12" ? "13/txBody" : id == "11" ? "11/graphic" : id + "/txBody")
        case 6:
            guard element.frame != nil, element.frame != .zero else { return }
            element.frame?.x = .pt(Double(random.next(300)))
            mark(&state, slide, id + "/spPr", id + "/xfrm", id + "/grpSpPr", id + "/branch0/spPr", id + "/branch1/spPr")
        case 7:
            guard case .shape(var shape) = element else { return }
            shape.fill = .solid(.rgb(UInt8(random.next(200)), 2, 3))
            element = .shape(shape)
            mark(&state, slide, id + "/spPr")
        case 8:
            state.deck.slides[slide].elements.remove(at: index)
            // Objects in a group go with it, and with a title goes the text that it held.
            mark(&state, slide, id + "/", id == "12" ? "13/" : id == "15" ? "/diagram" : id + "/")
            return
        case 9, 10:
            let old = element.shapeID
            element.shapeID = state.nextID
            if case .group(var group) = element {
                group.elements[0].shapeID = state.nextID + 1
                element = .group(group)
                state.tracks[state.deck.slides[slide].id]?.added.insert(String(state.nextID + 1))
            }
            // A slide has one title and one second placeholder; copies of those are texts.
            if case .shape(var shape) = element { shape.placeholder = nil; element = .shape(shape) }
            if case .textBox(var box) = element { box.placeholder = nil; element = .textBox(box) }
            state.tracks[state.deck.slides[slide].id]?.added.insert(String(state.nextID))
            state.nextID += 2
            if element.frame == .zero || old == nil { return }
            state.deck.slides[slide].elements.insert(element, at: random.next(state.deck.slides[slide].elements.count + 1))
            return
        case 11:
            state.deck.slides[slide].elements.swapAt(index, random.next(state.deck.slides[slide].elements.count))
            return
        case 12:
            guard case .picture(var picture) = element else { return }
            picture.altText = text
            element = .picture(picture)
            mark(&state, slide, id + "/nvPicPr")
        default:
            guard case .picture(var picture) = element else { return }
            picture.image = ImageAsset(data: png + Data([UInt8(random.next(9))]))
            element = .picture(picture)
            mark(&state, slide, id + "/blipFill")
        }
        state.deck.slides[slide].elements[index] = element
    }

    private static func edit(_ element: inout PageElement, _ text: String) -> Bool {
        switch element {
        case .textBox(var box):
            box.text.paragraphs[0].runs[0] = TextRun(text, style: box.text.paragraphs[0].runs.first?.style ?? TextStyle())
            element = .textBox(box)
        case .shape(var shape):
            guard shape.text?.paragraphs.first?.runs.isEmpty == false else { return false }
            shape.text?.paragraphs[0].runs[0].content = .text(text)
            element = .shape(shape)
        case .table(var table):
            table.table.rows[0].cells[1].text = TextBody(text)
            element = .table(table)
        case .group(var group):
            guard edit(&group.elements[0], text) else { return false }
            element = .group(group)
        default: return false
        }
        return true
    }

    private static let chartData: Set<String> = [
        "2/chart/plotArea", "2/chart/title", "2/cell/", "2/book/xl/tables/", "2/book/xl/worksheets/sheet1.xml/dimension"
    ]

    private static func changeChart(_ kind: Int, _ state: inout State, _ slide: Int, _ text: String, _ random: inout Random) {
        guard let index = state.deck.slides[slide].elements.firstIndex(where: { $0.shapeID == 2 }),
              case .chart(var element) = state.deck.slides[slide].elements[index] else { return }
        let series = random.next(element.chart.series.count), point = random.next(element.chart.categories.count)
        switch kind {
        case 14: element.chart.series[series].values[point] = Double(random.next(500))
        case 15: element.chart.series[series].name = text
        case 16: element.chart.categories[point] = text
        case 17:
            element.chart.categories.append(text)
            for index in element.chart.series.indices { element.chart.series[index].values.append(Double(random.next(500))) }
        case 18:
            let values = element.chart.categories.map { _ in Double(random.next(500)) }
            element.chart.series.append(ChartSeries(name: text, values: values))
        default:
            element.chart.title = random.next(3) == 0 ? nil : text
            element.chart.legendPosition = random.pick(ChartLegendPosition.allCases)
            mark(&state, slide, "2/chart/title", "2/chart/legend", "2/chart/autoTitleDeleted")
            state.deck.slides[slide].elements[index] = .chart(element)
            return
        }
        state.deck.slides[slide].elements[index] = .chart(element)
        state.tracks[state.deck.slides[slide].id]?.changed.formUnion(chartData)
    }

    private static func changeKind(_ state: inout State, _ slide: Int, _ random: inout Random) {
        guard let index = state.deck.slides[slide].elements.firstIndex(where: { $0.shapeID == 2 }),
              case .chart(var element) = state.deck.slides[slide].elements[index] else { return }
        element.chart.kind = random.pick([.barClustered, .columnStacked, .columnClustered, .line, .areaStacked, .pie, .radar])
        state.deck.slides[slide].elements[index] = .chart(element)
        mark(&state, slide, "2/chart/plotArea", "2/chart/view3D", "2/chart/floor")
        state.tracks[state.deck.slides[slide].id]?.kinds.insert(element.chart.kind)
    }

    private static func changeSlide(_ kind: Int, _ state: inout State, _ slide: Int, _ text: String, _ random: inout Random) {
        switch kind {
        case 20:
            state.deck.slides[slide].isHidden.toggle()
            mark(&state, slide, "/hidden")
        case 21:
            state.deck.slides[slide].background = random.next(3) == 0 ? nil : .solid(.rgb(UInt8(random.next(200)), 1, 1))
            mark(&state, slide, "/bg")
        case 22:
            state.deck.slides[slide].transition = random.next(3) == 0 ? nil : .init(.wipe, direction: .left)
            mark(&state, slide, "/transition")
        default:
            state.deck.slides[slide].comments.append(SlideComment(author: "Bob", text: text))
            mark(&state, slide, "/comments")
        }
    }

    private static func moveSlide(_ kind: Int, _ state: inout State, _ slide: Int) {
        switch kind {
        case 25, 26:
            guard state.deck.slides.count < 6 else { return }
            let old = state.deck.slides[slide].id
            state.deck.insert(state.deck.slides[slide], at: slide)
            state.tracks[state.deck.slides[slide].id] = state.tracks[old]
        case 27: state.deck.slides.swapAt(slide, 0)
        default: if state.deck.slides.count > 1 { state.deck.removeSlide(withID: state.deck.slides[slide].id) }
        }
    }

    private static func reopen(_ state: inout State) throws {
        state.warned = state.warned || state.deck.validate().issues.contains { $0.code == "PPTX_CHART_WORKBOOK_NOT_UPDATED" }
        let tracks = state.deck.slides.map { state.tracks[$0.id] }
        state.deck = try Presentation(data: state.deck.data())
        state.tracks = Dictionary(uniqueKeysWithValues: zip(state.deck.slides.map(\.id), tracks.compactMap { $0 }))
    }

    // MARK: What a deck shows

    private static func charts(in element: PageElement) -> String {
        guard case .chart(let chart) = element else { return "" }
        return ([chart.chart.title ?? ""] + chart.chart.categories + chart.chart.series.map(\.name)).joined(separator: "\n")
    }

    /// Every text, each once. Categories are printed for each series in `plainText()`.
    private static func texts(_ deck: Presentation) -> [String] {
        func collect(_ element: PageElement) -> [String] {
            switch element {
            case .textBox(let box): [box.text.plainText]
            case .shape(let shape): [shape.text?.plainText ?? ""]
            case .table(let table): table.table.rows.flatMap(\.cells).map(\.text.plainText)
            case .chart: [charts(in: element)]
            case .group(let group): group.elements.flatMap(collect)
            case .preserved(let preserved): preserved.fallbackElements.flatMap(collect) + preserved.undrawnText
            default: []
            }
        }
        return deck.slides.flatMap { slide -> [String] in
            // A title that is also an element comes with the elements.
            var result = slide.elementIndex(of: .title) == nil ? [slide.title ?? ""] : []
            if slide.elementIndex(of: .subtitle) == nil { result.append(slide.subtitle ?? "") }
            result += slide.elements.flatMap(collect)
            return result + [slide.notes?.plainText ?? ""] + slide.comments.map(\.text)
        } + [deck.properties.title ?? "", deck.properties.subject ?? ""]
    }

    /// The language of new text is written, so it is there afterwards.
    private static func withoutLanguage(_ body: TextBody?) -> TextBody? {
        guard var body else { return nil }
        for index in body.paragraphs.indices {
            for run in body.paragraphs[index].runs.indices { body.paragraphs[index].runs[run].style.language = nil }
            body.paragraphs[index].endParagraphStyle = nil
            if body.paragraphs[index].style.bullet == .none { body.paragraphs[index].style.bullet = .inherited }
        }
        return body
    }

    private static func isSame(_ a: PageElement, _ b: PageElement) -> Bool {
        func isSame(_ a: TextBody?, _ b: TextBody?) -> Bool { withoutLanguage(a) == withoutLanguage(b) }
        switch (a, b) {
        case (.textBox(let a), .textBox(let b)):
            return a.shapeID == b.shapeID && a.name == b.name && a.frame == b.frame && a.fill == b.fill && isSame(a.text, b.text)
        case (.shape(let a), .shape(let b)):
            return a.shapeID == b.shapeID && a.name == b.name && a.frame == b.frame && a.fill == b.fill && isSame(a.text, b.text)
        case (.table(let a), .table(let b)):
            let old = a.table.rows.flatMap(\.cells), new = b.table.rows.flatMap(\.cells)
            return a.frame == b.frame && old.count == new.count && zip(old, new).allSatisfy { isSame($0.text, $1.text) }
        case (.chart(let a), .chart(var b)) where [.pie, .doughnut].contains(b.chart.kind):
            // Without axes, nothing keeps their limits.
            (b.chart.valueAxisScale, b.chart.secondaryValueAxisScale, b.chart.xAxisScale) = (.init(), .init(), .init())
            return a == b
        case (.preserved(let a), .preserved(let b)):
            return a.name == b.name && a.frame == b.frame && a.fallbackElements.count == b.fallbackElements.count
                && zip(a.fallbackElements, b.fallbackElements).allSatisfy { saved, before in
                    // They take the number of the object when it is saved.
                    var before = before
                    before.shapeID = saved.shapeID
                    return Self.isSame(saved, before)
                }
        case (.group(let a), .group(let b)):
            return a.frame == b.frame && a.elements.count == b.elements.count && zip(a.elements, b.elements).allSatisfy(Self.isSame)
        case (.picture(let a), .picture(let b)):
            return a.image.data == b.image.data && a.frame == b.frame && a.altText == b.altText && a.crop == b.crop
        default: return a == b
        }
    }

    /// Days beside a text are saved as the axis shows them.
    private static func withShownDays(_ chart: OfficeChart) -> OfficeChart {
        guard chart.categories.contains(where: { Double($0) == nil }) else { return chart }
        var copy = chart
        copy.categories = chart.categories.map { text in
            Double(text).map { ChartLabel.text($0, format: "m/d/yyyy", uses1904DateSystem: false) } ?? text
        }
        return copy
    }

    private static func withShownDays(_ deck: Presentation) -> Presentation {
        var deck = deck
        for slide in deck.slides.indices {
            for index in deck.slides[slide].elements.indices {
                guard case .chart(var element) = deck.slides[slide].elements[index] else { continue }
                element.chart = withShownDays(element.chart)
                deck.slides[slide].elements[index] = .chart(element)
            }
        }
        return deck
    }

    private static func check(_ original: State, against source: SlideEditSnapshot) throws {
        let data = try original.deck.data(), log = "\(original.variant) \(original.log)"
        var state = original
        if state.variant == .dates { state.deck = withShownDays(state.deck) }
        let saved = try Presentation(data: data), snapshot = try SlideEditSnapshot(data)
        #expect(texts(saved) == texts(state.deck), "\(log)")
        #expect(saved.plainText(options: .everything) == state.deck.plainText(options: .everything), "\(log)")
        #expect(saved.properties == state.deck.properties, "\(log)")
        for (new, old) in zip(saved.slides, state.deck.slides) {
            #expect(new.title == old.title && new.subtitle == old.subtitle, "\(log)")
            #expect(new.isHidden == old.isHidden && new.background == old.background && new.transition == old.transition, "\(log)")
            #expect(new.elements.count == old.elements.count, "\(log)")
            for (after, before) in zip(new.elements, old.elements) where !isSame(after, before) {
                Issue.record("\(before)\nwas saved as\n\(after)\n\(log)")
            }
        }
        try checkWorkbooks(of: saved, days: state.variant == .dates, warned: state.warned || state.variant == .stale
            || original.deck.validate().issues.contains { $0.code == "PPTX_CHART_WORKBOOK_NOT_UPDATED" }, log)
        let package = try OPCPackage(data: data)
        for path in package.partPaths where path.hasPrefix("/ppt/charts/chart") {
            #expect(try ChartStructure.problems(in: #require(package.xmlPart(path)?.root)) == [], "\(path) \(log)")
        }

        for (path, bytes) in source.parts where !path.contains("/media/") { #expect(snapshot.parts[path] == bytes, "\(path) \(log)") }
        let counted = ["Words", "Paragraphs", "Slides", "Notes", "HiddenSlides", "MMClips", "HeadingPairs", "TitlesOfParts"]
        for (key, value) in source.properties where !counted.contains(String(key.dropFirst(4))) && !state.properties.contains(key) {
            #expect(snapshot.properties[key] == value, "\(key) \(log)")
        }
        #expect(snapshot.facets.count == state.deck.slides.count, "\(log)")
        for (slide, facets) in zip(state.deck.slides, snapshot.facets) {
            let track = try #require(state.tracks[slide.id])
            let before = source.facets[track.origin]
            for (key, value) in before where !track.changed.contains(where: key.hasPrefix) {
                let expected = track.replacements.reduce(value) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
                if facets[key] != expected { Issue.record("\(key) changed from\n\(expected)\nto\n\(facets[key] ?? "nothing")\n\(log)") }
            }
            for key in facets.keys where before[key] == nil && !track.hasNewPlaceholder && !track.changed.contains(where: key.hasPrefix) {
                #expect(track.added.contains(String(key.prefix { $0 != "/" })), "\(key) is new \(log)")
            }
            if let text = facets["/diagramData/text"] { #expect(facets["/diagramDrawing/text"] == text, "\(log)") }
            for (key, value) in before where key.hasPrefix("2/cell/") && facets[key] != nil {
                let look = value.range(of: "s=[0-9]+[ >]", options: .regularExpression).map { String(value[$0].dropLast()) }
                if let look, value.hasPrefix("<c r=B") { #expect(facets[key]?.contains(look) == true, "\(key) \(log)") }
            }
            if let area = facets["2/chart/plotArea"] {
                let isBar = track.kinds.isSubset(of: [.barClustered, .columnStacked, .columnClustered])
                let kept = ["uri=urn:x"] + (track.kinds.contains(.pie) ? [] : ["max val=77"]) + (isBar ? ["gapWidth val=37"] : [])
                    + (track.kinds.isDisjoint(with: [.pie, .radar]) ? ["trendlineType val=linear", "errValType val=fixedVal"] : [])
                for text in kept { #expect(area.contains(text), "\(text) \(log)") }
            }
            for key in state.variant.fixedCells where facets.keys.contains(where: { $0.hasPrefix("2/cell/") }) {
                #expect(facets[key] == before[key], "\(key) \(log)")
            }
        }
    }

    /// The cells that a chart refers to have the data that it shows.
    private static func checkWorkbooks(of deck: Presentation, days: Bool, warned: Bool, _ log: String) throws {
        guard !warned else { return }
        for case .chart(let element) in deck.slides.flatMap(\.elements) {
            guard let source = element.source, let path = source.workbookPath, let data = source.package.partData(path),
                  let root = try source.package.xmlPart(source.path)?.root,
                  let lookup = DrawingMLChartWorkbookCodec.makeLookup(workbookData: data) else { continue }
            var inCells = DrawingMLChartReader.read(root, values: lookup)
            if days { inCells = inCells.map(withShownDays) }
            #expect(inCells?.categories == element.chart.categories && inCells?.series == element.chart.series, "\(log)")
        }
    }

    @Test func randomEditsAreSavedAndChangeNothingElse() throws {
        let fixtures = try SlideEditVariant.allCases.map { variant in
            let data = try Self.source(variant)
            return (variant: variant, source: try SlideEditSnapshot(data), deck: try Presentation(data: data))
        }
        let seeds = ProcessInfo.processInfo.environment["SLIDE_SEEDS"].flatMap(Int.init) ?? 140
        let first = ProcessInfo.processInfo.environment["SLIDE_FIRST"].flatMap(Int.init) ?? 0
        for seed in first..<(first + seeds) {
            let (variant, source, deck) = fixtures[seed % fixtures.count]
            var random = Random(state: UInt64(seed) &* 77 &+ 5)
            var state = State(variant: variant, deck: deck)
            for (index, slide) in deck.slides.enumerated() { state.tracks[slide.id] = Track(origin: index) }
            for _ in 0...random.next(6) { try Self.change(&state, &random) }
            state.log.append("seed \(seed)")
            try Self.check(state, against: source)
        }
    }
}
