import Foundation
import SwiftOfficeCore

// MARK: - Structure Tree of Tagged PDF (ISO 32000-1, 14.7 and 14.8)

/// The structure elements of a document, collected while its pages are painted. All pages share one.
final class PDFStructureTree {
    /// Left, bottom, right and top in the page.
    typealias Box = (llx: Double, lly: Double, urx: Double, ury: Double)

    private enum Kid {
        case element(Int)
        case content(page: Int, mcid: Int)
        case annotation(page: Int, objectID: Int)
    }

    private struct Node {
        var role: SemanticRole
        let id: Int
        let isLocal: Bool
        var title: String?
        var kids: [Kid] = []
        /// Where it stands on the first page that has some of it.
        var place: (page: Int, box: Box)?
        /// For a cell, the repetition that it was painted in first: 0 for the cell itself, and `nil` if its first row is on no page.
        var repetition: Int?
    }

    private struct Key: Hashable {
        let parent: Int
        let id: Int
        /// The page of a node that only means something there.
        let page: Int?
    }

    static let root = 0
    private var nodes = [Node(role: .document, id: 0, isLocal: false)]
    private var known: [Key: Int] = [:]
    /// By page, the structure element of each marked-content ID.
    private var owners: [[Int]] = []
    /// The structure element of each annotation. Their keys in the parent tree follow those of the pages.
    private var annotationOwners: [Int] = []
    private let pageCount: Int
    /// Why the tree cannot be written.
    private(set) var failure: OfficeError?

    init(pageCount: Int) {
        self.pageCount = pageCount
        owners = Array(repeating: [], count: pageCount)
    }

    func role(of node: Int) -> SemanticRole { nodes[node].role }

    /// Beyond every ID that a layout gives, and higher for elements that are added later.
    var unusedID: Int { Int(Int32.max) / 2 + nodes.count }

    /// Adds an element behind what `parent` has.
    func add(_ role: SemanticRole, to parent: Int, title: String? = nil) -> Int {
        append(SemanticNode(role, isLocal: true, title: title), to: parent)
    }

    /// The element that `node` stands for below `parent`, which pages and elements share.
    func element(for node: SemanticNode, in parent: Int, page: Int) -> Int {
        let key = Key(parent: parent, id: node.id, page: node.isLocal ? page : nil)
        if let existing = known[key] { return existing }
        let index = append(node, to: parent)
        known[key] = index
        if case .table(let table) = node.role {
            // Cells without text belong to the table as well.
            do throws(OfficeError) {
                for (row, cells) in try table.rows() {
                    let rowIndex = element(for: row, in: index, page: page)
                    for cell in cells { _ = element(for: cell, in: rowIndex, page: page) }
                }
            } catch {
                failure = failure ?? error
            }
        }
        return index
    }

    /// The elements along `path`, for something that is painted now: in the repetition with this number, or 0 at its own place.
    /// `nil` if it was painted before, and is only repeated here.
    func elements(along path: some Sequence<SemanticNode>, in container: Int, page: Int, repetition: Int) -> [Int]? {
        var result = [container]
        for node in path {
            if case .artifact = node.role { break }
            let index = element(for: node, in: result[result.count - 1], page: page)
            if nodes[index].role.isCell, !node.isContinued {
                let first = nodes[index].repetition ?? repetition
                guard repetition == 0 || first == repetition else { return nil }
                nodes[index].repetition = first
            }
            result.append(index)
        }
        return result
    }

    private func append(_ node: SemanticNode, to parent: Int) -> Int {
        nodes.append(Node(role: node.role, id: node.id, isLocal: node.isLocal, title: node.title))
        nodes[parent].kids.append(.element(nodes.count - 1))
        return nodes.count - 1
    }

    /// The marked-content ID of a new piece of `node` on a page.
    func addContent(to node: Int, page: Int) -> Int {
        owners[page].append(node)
        nodes[node].kids.append(.content(page: page, mcid: owners[page].count - 1))
        return owners[page].count - 1
    }

    /// The key of an annotation in the parent tree.
    func addAnnotation(objectID: Int, to node: Int, page: Int) -> Int {
        nodes[node].kids.append(.annotation(page: page, objectID: objectID))
        annotationOwners.append(node)
        return pageCount + annotationOwners.count - 1
    }

    func extendBox(of node: Int, page: Int, by box: Box) {
        guard let (first, old) = nodes[node].place else {
            nodes[node].place = (page, box)
            return
        }
        guard first == page else { return }
        nodes[node].place?.box = (min(old.llx, box.llx), min(old.lly, box.lly), max(old.urx, box.urx), max(old.ury, box.ury))
    }

    // MARK: Writing

    /// Writes all elements. Returns what the catalog says about them.
    func write(pageObjectIDs: [Int], into store: inout PDFObjectStore) -> String {
        nodes.indices.forEach { sortKids(of: $0) }
        for index in nodes.indices { if case .table = nodes[index].role { fitRows(of: index) } }
        let isUsed = usedNodes()
        let levels = headingLevels()
        let treeID = store.reserveID()
        let objectIDs = nodes.indices.map { isUsed[$0] ? store.reserveID() : 0 }
        var noteNames: [(name: String, objectID: Int)] = []
        var parents = Array(repeating: treeID, count: nodes.count)
        for index in nodes.indices where isUsed[index] {
            for case .element(let kid) in nodes[index].kids { parents[kid] = objectIDs[index] }
        }
        for index in nodes.indices where isUsed[index] {
            let tag = levels[index].map { "H\(min($0, 6))" } ?? nodes[index].role.tag
            var entries = "<< /Type /StructElem /S /\(tag) /P \(parents[index]) 0 R"
            entries += attributes(of: nodes[index])
            if case .note = nodes[index].role {
                let name = String(format: "note-%08d", index)
                noteNames.append((name, objectIDs[index]))
                entries += " /ID (\(name))"
            }
            entries += kidEntries(of: nodes[index], objectIDs: objectIDs, isUsed: isUsed, pageObjectIDs: pageObjectIDs)
            store.setObject(objectIDs[index], body: entries + " >>")
        }

        var numbers: [String] = []
        for (page, owners) in owners.enumerated() where !owners.isEmpty {
            numbers.append("\(page) [ \(owners.map { "\(objectIDs[$0]) 0 R" }.joined(separator: " ")) ]")
        }
        for (offset, owner) in annotationOwners.enumerated() { numbers.append("\(pageCount + offset) \(objectIDs[owner]) 0 R") }
        let parentTreeID = store.addObject("<< /Nums [ \(numbers.joined(separator: " ")) ] >>")
        var tree = "<< /Type /StructTreeRoot /K \(objectIDs[Self.root]) 0 R /ParentTree \(parentTreeID) 0 R "
            + "/ParentTreeNextKey \(pageCount + annotationOwners.count)"
        if !noteNames.isEmpty {
            let names = noteNames.map { "(\($0.name)) \($0.objectID) 0 R" }.joined(separator: " ")
            tree += " /IDTree << /Names [ \(names) ] >>"
        }
        store.setObject(treeID, body: tree + " >>")
        return " /MarkInfo << /Marked true >> /StructTreeRoot \(treeID) 0 R"
    }

    /// Children that know their place go there. The others stay where they were painted.
    private func sortKids(of index: Int) {
        let kids = nodes[index].kids
        let slots = kids.indices.filter { slot in
            guard case .element(let kid) = kids[slot] else { return false }
            return !nodes[kid].isLocal
        }
        func id(_ slot: Int) -> Int {
            guard case .element(let kid) = kids[slot] else { return 0 }
            return nodes[kid].id
        }
        for (slot, source) in zip(slots, slots.sorted { (id($0), $0) < (id($1), $1) }) { nodes[index].kids[slot] = kids[source] }
    }

    /// Leaves only the rows of a table that the exported pages show, with everything between them, and counts the rows that
    /// cells span among those. Cells that reach into them from above move to the first row that they reach.
    private func fitRows(of table: Int) {
        func elements(_ node: Int) -> [Int] { nodes[node].kids.compactMap { if case .element(let kid) = $0 { kid } else { nil } } }
        let rows = elements(table)
        let cells = rows.map(elements)
        let ids = rows.map { nodes[$0].id }
        var shown = Array(rows.indices)
        if !nodes[table].isLocal {
            /// The repetition that each row is shown in.
            let repetitions = cells.map { $0.compactMap { nodes[$0].repetition }.min() }
            let own = repetitions.firstIndex(of: 0).flatMap { first in repetitions.lastIndex(of: 0).map { first...$0 } }
            let onPage = rows.indices.filter { repetitions[$0] != nil || own?.contains($0) == true }
            // A cell that goes on here, but reaches no row with anything else, keeps its own row. Nothing painted is ever lost.
            let kept = rows.indices.filter { place in
                repetitions[place] == nil && cells[place].contains { cell in
                    let end = ids[place] + nodes[cell].role.rowSpan
                    return !nodes[cell].kids.isEmpty && !onPage.contains { $0 >= place && ids[$0] < end }
                }
            }
            shown = (onPage + kept).sorted()
        }
        var below = shown[...]
        for (place, row) in cells.enumerated() {
            while let next = below.first, next < place { below.removeFirst() }
            for cell in row where nodes[cell].role.rowSpan > 1 {
                let end = ids[place] + nodes[cell].role.rowSpan
                let reached = below.prefix { ids[$0] < end }
                guard let first = reached.first else { continue }
                nodes[cell].role = nodes[cell].role.spanning(rows: reached.count)
                if first != place {
                    nodes[rows[first]].kids.append(.element(cell))
                    sortKids(of: rows[first])
                }
            }
        }
        nodes[table].kids = shown.map { .element(rows[$0]) }
    }

    /// The level of each heading, so that the first has level 1 and none is more than one below the heading it belongs to
    /// (ISO 14289-1, 7.4.2). Headings that had the same one above them still have.
    private func headingLevels() -> [Int: Int] {
        var result: [Int: Int] = [:]
        var open: [Int] = []
        visit { index in
            guard case .heading(let level) = nodes[index].role, firstPage(of: index) != nil else { return }
            while let last = open.last, last >= level { open.removeLast() }
            open.append(level)
            result[index] = open.count
        }
        return result
    }

    /// Goes through all elements in reading order.
    private func visit(_ body: (Int) -> Void) {
        var pending = [Self.root]
        while let index = pending.popLast() {
            body(index)
            for case .element(let kid) in nodes[index].kids.reversed() { pending.append(kid) }
        }
    }

    /// Elements that hold something. An empty cell counts, because its row needs it.
    private func usedNodes() -> [Bool] {
        var isUsed = Array(repeating: false, count: nodes.count)
        var order: [Int] = []
        visit { index in
            order.append(index)
            isUsed[index] = switch nodes[index].role {
            case .document, .tableRow, .tableHeader, .tableCell: true
            default: nodes[index].kids.contains { if case .element = $0 { false } else { true } }
            }
        }
        // Children before their parents.
        for index in order.reversed() where !isUsed[index] {
            isUsed[index] = nodes[index].kids.contains { if case .element(let kid) = $0 { isUsed[kid] } else { false } }
        }
        return isUsed
    }

    private func attributes(of node: Node) -> String {
        switch node.role {
        case .section:
            return node.title.map { " /T \(PDFNum.textString($0))" } ?? ""
        case .list(let isOrdered):
            return " /A << /O /List /ListNumbering /\(isOrdered ? "Decimal" : "Disc") >>"
        case .tableHeader(let scope, let rowSpan, let columnSpan):
            return " /A << /O /Table /Scope /\(scope.rawValue)\(Self.spans(rowSpan, columnSpan)) >>"
        case .tableCell(let rowSpan, let columnSpan):
            let spans = Self.spans(rowSpan, columnSpan)
            return spans.isEmpty ? "" : " /A << /O /Table\(spans) >>"
        case .figure(let altText):
            let box: [Double] = node.place.map { [$0.box.llx, $0.box.lly, $0.box.urx, $0.box.ury] } ?? [0, 0, 0, 0]
            let corners = box.map { PDFNum.fmt($0) }.joined(separator: " ")
            return " /Alt \(PDFNum.textString(altText)) /A << /O /Layout /Placement /Block /BBox [\(corners)] >>"
        default:
            return ""
        }
    }

    private static func spans(_ rows: Int, _ columns: Int) -> String {
        (rows > 1 ? " /RowSpan \(rows)" : "") + (columns > 1 ? " /ColSpan \(columns)" : "")
    }

    private func kidEntries(of node: Node, objectIDs: [Int], isUsed: [Bool], pageObjectIDs: [Int]) -> String {
        let ownPage = node.kids.lazy.compactMap { kid -> Int? in
            switch kid {
            case .element: nil
            case .content(let page, _), .annotation(let page, _): page
            }
        }.first ?? node.place?.page
        let kids = node.kids.compactMap { kid -> String? in
            switch kid {
            case .element(let index):
                return isUsed[index] ? "\(objectIDs[index]) 0 R" : nil
            case .content(let page, let mcid):
                return page == ownPage ? "\(mcid)" : "<< /Type /MCR /Pg \(pageObjectIDs[page]) 0 R /MCID \(mcid) >>"
            case .annotation(let page, let objectID):
                return "<< /Type /OBJR /Pg \(pageObjectIDs[page]) 0 R /Obj \(objectID) 0 R >>"
            }
        }
        return (ownPage.map { " /Pg \(pageObjectIDs[$0]) 0 R" } ?? "") + (kids.isEmpty ? "" : " /K [ \(kids.joined(separator: " ")) ]")
    }

    // MARK: Headings

    struct Heading {
        let level: Int
        let title: String
        let page: Int
        /// Distance from the bottom of the page, if known.
        let top: Double?
    }

    /// The headings with text, in reading order. Call it after `write`, which puts the elements in order.
    func headings() -> [Heading] {
        var result: [Heading] = []
        let levels = headingLevels()
        visit { index in
            let node = nodes[index]
            if let level = levels[index], let title = node.title, !title.isEmpty, let page = firstPage(of: index) {
                result.append(Heading(level: level, title: title, page: page, top: node.place?.box.ury))
            }
        }
        return result
    }

    private func firstPage(of index: Int) -> Int? {
        for kid in nodes[index].kids {
            switch kid {
            case .content(let page, _), .annotation(let page, _): return page
            case .element(let child): if let page = firstPage(of: child) { return page }
            }
        }
        return nil
    }

    /// Writes bookmarks for `headings`. Returns what the catalog says about them.
    static func writeOutline(_ headings: [Heading], pageObjectIDs: [Int], into store: inout PDFObjectStore) -> String {
        guard !headings.isEmpty else { return "" }
        let rootID = store.reserveID()
        let ids = headings.map { _ in store.reserveID() }
        /// By parent, `nil` for the root.
        var children: [Int?: [Int]] = [:]
        var parents: [Int?] = []
        var open: [Int] = []
        for (index, heading) in headings.enumerated() {
            while let last = open.last, headings[last].level >= heading.level { open.removeLast() }
            parents.append(open.last)
            children[open.last, default: []].append(index)
            open.append(index)
        }
        var counts = Array(repeating: 0, count: headings.count)
        for index in headings.indices.reversed() {
            if let parent = parents[index] { counts[parent] += counts[index] + 1 }
        }
        for siblings in children.values {
            for (place, index) in siblings.enumerated() {
                let heading = headings[index]
                let top = heading.top.map { PDFNum.fmt($0) } ?? "null"
                var entries = "<< /Title \(PDFNum.textString(heading.title)) /Parent \(parents[index].map { ids[$0] } ?? rootID) 0 R "
                    + "/Dest [\(pageObjectIDs[heading.page]) 0 R /XYZ null \(top) null]"
                if place > 0 { entries += " /Prev \(ids[siblings[place - 1]]) 0 R" }
                if place + 1 < siblings.count { entries += " /Next \(ids[siblings[place + 1]]) 0 R" }
                if let own = children[index], let first = own.first, let last = own.last {
                    entries += " /First \(ids[first]) 0 R /Last \(ids[last]) 0 R /Count \(counts[index])"
                }
                store.setObject(ids[index], body: entries + " >>")
            }
        }
        let top = children[nil] ?? []
        store.setObject(
            rootID, body: "<< /Type /Outlines /First \(ids[top[0]]) 0 R /Last \(ids[top[top.count - 1]]) 0 R /Count \(headings.count) >>"
        )
        return " /Outlines \(rootID) 0 R"
    }
}

extension SemanticRole {
    var isCell: Bool {
        switch self {
        case .tableCell, .tableHeader: true
        default: false
        }
    }

    var rowSpan: Int {
        switch self {
        case .tableCell(let rows, _), .tableHeader(_, let rows, _): rows
        default: 1
        }
    }

    func spanning(rows: Int) -> SemanticRole {
        switch self {
        case .tableCell(_, let columns): .tableCell(rowSpan: rows, columnSpan: columns)
        case .tableHeader(let scope, _, let columns): .tableHeader(scope: scope, rowSpan: rows, columnSpan: columns)
        default: self
        }
    }

    /// The standard structure type.
    var tag: String {
        switch self {
        case .document: "Document"
        case .section: "Sect"
        // The level is only known at the end, when all headings are.
        case .heading: "H"
        case .paragraph: "P"
        case .list: "L"
        case .listItem: "LI"
        case .listLabel: "Lbl"
        case .listBody: "LBody"
        case .table: "Table"
        case .tableRow: "TR"
        case .tableHeader: "TH"
        case .tableCell: "TD"
        case .figure: "Figure"
        case .link: "Link"
        case .ruby: "Ruby"
        case .rubyBase: "RB"
        case .rubyText: "RT"
        case .note: "Note"
        case .artifact: "Artifact"
        }
    }
}

// MARK: - Marked Content of a Page

/// What the content that is painted next belongs to. `nil` in a page context that writes no tags.
struct PDFTagState {
    enum Mark: Equatable {
        case artifact(SemanticRole.Artifact)
        case element(Int)
    }

    /// What an element changes for everything inside it.
    struct Scope {
        /// The structure element that new ones go into.
        var container = PDFStructureTree.root
        /// Where all content goes, whatever it is: inside a figure or an artifact.
        var leaf: Mark?
        /// By paragraph of the current text, where its text goes.
        var paragraphs: [Int: (label: Int?, text: Int)] = [:]
        var lists = SemanticLists()
        /// Tells the lists of this text from those of all others.
        var firstListID = 0
        var text: TextBody?
        var isTitle = false
        /// Annotations of the whole element, whose link the next text becomes.
        var openLinks: [Int] = []
        /// The link around the current element, or the one that the element became in a paragraph.
        var link: (paragraph: Int?, node: Int)?
    }

    let tree: PDFStructureTree
    let page: Int
    var scope = Scope()
    fileprivate var open: (mark: Mark, depth: Int)?

    init(tree: PDFStructureTree, page: Int) { (self.tree, self.page) = (tree, page) }
}

extension PDFPageContext {
    /// Puts what follows into `mark`, unless the whole element belongs elsewhere.
    mutating func mark(_ mark: PDFTagState.Mark) {
        guard let tags else { return }
        let target = tags.scope.leaf ?? mark
        guard tags.open?.mark != target else { return }
        endMark()
        switch target {
        case .artifact(.layout), .artifact(.repetition): commands += "/Artifact BMC\n"
        case .artifact(.pageHeader): commands += "/Artifact << /Type /Pagination /Subtype /Header >> BDC\n"
        case .artifact(.pageFooter): commands += "/Artifact << /Type /Pagination /Subtype /Footer >> BDC\n"
        case .element(let node):
            let mcid = tags.tree.addContent(to: node, page: tags.page)
            commands += "/\(tags.tree.role(of: node).tag) <</MCID \(mcid)>> BDC\n"
        }
        self.tags?.open = (target, ctmStack.count)
    }

    mutating func endMark() {
        guard tags?.open != nil else { return }
        tags?.open = nil
        commands += "EMC\n"
    }

    /// Ends the marked content that began inside the graphics state which is about to be restored.
    mutating func endMarkBeforeRestoring() {
        if let open = tags?.open, open.depth >= ctmStack.count { endMark() }
    }

    /// Ends the marked content before a graphics state in which another one can begin, so that both nest.
    mutating func endMarkBeforeSaving() {
        if let tags, tags.scope.leaf == nil { endMark() }
    }

    // MARK: Elements

    /// Goes into what `element` belongs to. Returns the scope to go back to.
    mutating func enter(_ element: PageElement, mapping: PDFFrameMapping) -> PDFTagState.Scope? {
        guard let outer = tags?.scope, let page = tags?.page else { return nil }
        guard outer.leaf == nil else { return outer }
        tags?.scope = PDFTagState.Scope(container: outer.container)
        var path = element.semantics
        var repetition = 0
        if let index = path.firstIndex(where: { if case .artifact(.repetition) = $0.role { true } else { false } }) {
            repetition = path.remove(at: index).id
        }
        if let nodes = tags?.tree.elements(along: path, in: outer.container, page: page, repetition: repetition) {
            tags?.scope.container = nodes[nodes.count - 1]
            for (node, index) in zip(path, nodes.dropFirst()) {
                if case .figure = node.role { tags?.scope.leaf = .element(index) }
                // Bookmarks lead to the place of a heading.
                if case .heading = node.role, let frame = element.frame {
                    tags?.tree.extendBox(of: index, page: page, by: currentCTM.boundingBox(of: mapping.rect(frame)))
                }
            }
            if nodes.count <= path.count, case .artifact(let kind) = path[nodes.count - 1].role { tags?.scope.leaf = .artifact(kind) }
        } else {
            tags?.scope.leaf = .artifact(.layout)
        }
        if tags?.scope.leaf == nil { chooseLeaf(for: element) }
        if let leaf = tags?.scope.leaf { mark(leaf) }
        return outer
    }

    /// Adds what is painted in `rect` now to the place of the picture that it belongs to.
    func recordBounds(_ rect: ResolvedRect) {
        guard case .element(let figure) = tags?.scope.leaf, let page = tags?.page else { return }
        let box = currentCTM.boundingBox(of: rect)
        tags?.tree.extendBox(
            of: figure, page: page, by: (max(0, box.llx), max(0, box.lly), min(pageWidth, box.urx), min(pageHeight, box.ury))
        )
    }

    mutating func leave(to outer: PDFTagState.Scope?) {
        guard let outer else { return }
        // No text took the link, so it stands for itself.
        if let links = tags?.scope.openLinks, !links.isEmpty {
            let link = tags?.tree.add(.link, to: outer.container)
            for index in links { annotations[index].owner = link }
        }
        tags?.scope = outer
    }

    /// Decides for an element without a path of its own whether it is a picture, decoration or text.
    private mutating func chooseLeaf(for element: PageElement) {
        func hasText(_ body: TextBody?) -> Bool { body?.paragraphs.contains { !$0.plainText.isEmpty } == true }
        /// Files often have an empty description, which says nothing. Only the mark for decoration does.
        func first(_ texts: String?...) -> String? { texts.lazy.compactMap { $0 }.first { !$0.isEmpty } }
        switch element {
        case .textBox(let box):
            if box.placeholder?.isPageFurniture == true { tags?.scope.leaf = .artifact(.layout) }
        case .shape(let shape):
            if shape.placeholder?.isPageFurniture == true {
                tags?.scope.leaf = .artifact(.layout)
            } else if !hasText(shape.text) {
                let altText = first(shape.altText) ?? (shape.hyperlink == nil ? nil : first(shape.name, "Link"))
                beginFigure(altText: shape.isDecorative ? nil : altText, link: shape.hyperlink)
            }
        case .picture(let picture):
            beginFigure(altText: picture.isDecorative ? nil : first(picture.altText, picture.name, "Picture"), link: picture.hyperlink)
        case .connector:
            tags?.scope.leaf = .artifact(.layout)
        case .group(let group):
            if let altText = first(group.altText) { beginFigure(altText: altText, link: nil) }
        case .table, .chart, .preserved:
            break
        }
    }

    private mutating func beginFigure(altText: String?, link: OfficeHyperlink?) {
        guard let altText, var container = tags?.scope.container else {
            tags?.scope.leaf = .artifact(.layout)
            return
        }
        if let link, isShown(link), let node = tags?.tree.add(.link, to: container) {
            tags?.scope.link = (nil, node)
            container = node
        }
        if let figure = tags?.tree.add(.figure(altText: altText), to: container) { tags?.scope.leaf = .element(figure) }
    }

    // MARK: Text

    /// Prepares the structure elements for the paragraphs of `body`.
    mutating func enterText(_ body: TextBody, isTitle: Bool) {
        guard let firstListID = tags?.tree.unusedID else { return }
        tags?.scope.text = body
        tags?.scope.isTitle = isTitle
        tags?.scope.paragraphs = [:]
        tags?.scope.lists.end()
        tags?.scope.firstListID = firstListID
    }

    /// Puts the text that follows into a paragraph, or into its bullet.
    mutating func markText(paragraph: Int, isBullet: Bool = false, link: OfficeHyperlink?) {
        guard let scope = tags?.scope else { return }
        if let leaf = scope.leaf { return mark(leaf) }
        let place = scope.paragraphs[paragraph] ?? addParagraph(paragraph)
        tags?.scope.paragraphs[paragraph] = place
        var node = isBullet ? place.label ?? place.text : place.text
        if !isBullet {
            if let link, isShown(link) {
                node = tags?.tree.add(.link, to: node) ?? node
                tags?.scope.link = (paragraph, node)
            } else if !scope.openLinks.isEmpty {
                node = tags?.tree.add(.link, to: node) ?? node
                for index in scope.openLinks { annotations[index].owner = node }
                tags?.scope.openLinks = []
                tags?.scope.link = (paragraph, node)
            } else if let open = scope.link, open.paragraph == paragraph, scope.text?.hasLinks != true {
                node = open.node
            }
        }
        mark(.element(node))
    }

    private mutating func addParagraph(_ index: Int) -> (label: Int?, text: Int) {
        guard var state = tags else { return (nil, PDFStructureTree.root) }
        defer { tags = state }
        let container = state.scope.container
        guard !state.tree.role(of: container).holdsText, let body = state.scope.text else { return (nil, container) }
        if state.scope.isTitle {
            // All paragraphs of a title are one heading.
            if let first = state.scope.paragraphs.values.first { return first }
            let title = body.plainText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return (nil, state.tree.add(.heading(1), to: container, title: title))
        }
        let paragraph = body.paragraphs.indices.contains(index) ? body.paragraphs[index] : TextParagraph(runs: [])
        let isOrdered: Bool
        switch paragraph.style.bullet {
        case .character: isOrdered = false
        case .numbered: isOrdered = true
        case .none, .inherited:
            state.scope.lists.end()
            return (nil, state.tree.add(.paragraph, to: container))
        }
        let path = state.scope.lists.item(level: paragraph.style.indentLevel, isOrdered: isOrdered, id: state.scope.firstListID + index)
        func element(_ path: [SemanticNode], in parent: Int) -> Int {
            path.reduce(parent) { state.tree.element(for: $1, in: $0, page: state.page) }
        }
        let item = element(path, in: container)
        return (element([SemanticLists.label], in: item), element([SemanticLists.body], in: item))
    }
}

extension TextBody {
    fileprivate var hasLinks: Bool { paragraphs.contains { $0.runs.contains { $0.hyperlink != nil } } }
}

extension PlaceholderDescriptor {
    /// What a slide repeats from its layout.
    fileprivate var isPageFurniture: Bool { [.date, .slideNumber, .footer, .header].contains(kind) }
}
