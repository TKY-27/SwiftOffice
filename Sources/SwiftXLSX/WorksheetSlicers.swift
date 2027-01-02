import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// Buttons on a sheet that filter a table or a pivot table. Saving keeps slicers as they were read, so this is for reading only.
public struct WorksheetSlicer: Sendable, Hashable, Codable {
    /// Unique in the workbook.
    public let name: String
    /// The title above the buttons.
    public let caption: String?
    /// The name under which the workbook stores what is selected. Slicers with the same cache select together.
    public let cacheName: String
    /// The name of the column as the cache knows it.
    public let sourceName: String
    /// The column of the table or the field of the pivot table that is filtered.
    public let columnName: String
    /// The texts of the selected buttons, or `nil` if nothing is filtered.
    public let selectedItems: [String]?
    /// The number of the first visible button, counted from 0.
    public let startItem: Int
    /// The cells that the slicer covers, if the file says so.
    public let anchor: CellRange?
}

/// A slider on a sheet that filters a pivot table by dates. Saving keeps timelines as they were read, so this is for reading only.
public struct WorksheetTimeline: Sendable, Hashable, Codable {
    /// The unit of the slider.
    public enum Level: Int, Sendable, Hashable, Codable, CaseIterable {
        case years, quarters, months, days
    }

    /// Unique in the workbook.
    public let name: String
    public let caption: String?
    public let cacheName: String
    /// The date field of the pivot table.
    public let sourceName: String
    public let level: Level
    /// The first selected day at midnight UTC, or `nil` if nothing is filtered.
    public let selectionStart: Date?
    /// The last selected day at midnight UTC.
    public let selectionEnd: Date?
}

/// A comment of a conversation about a cell, as newer versions of Excel have them. Saving keeps them as they were read, so this is
/// for reading only. `Worksheet.comments` has a note with the same text for older versions.
public struct WorksheetThreadedComment: Sendable, Hashable, Codable, Identifiable {
    /// A GUID in braces.
    public let id: String
    public let cellAddress: CellAddress
    /// The name of the person, or an empty text if the file does not have it.
    public let author: String
    public let timestamp: Date?
    public let text: String
    /// The first comment of the conversation, for a reply.
    public let parentId: String?
    /// Whether the conversation is closed.
    public let isResolved: Bool
    /// The names of the people that the text mentions.
    public let mentions: [String]
}

extension Worksheet {
    /// The slicers on the sheet. Empty for a sheet that does not come from a file.
    public var slicers: [WorksheetSlicer] {
        guard let parts = SheetParts(self) else { return [] }
        let caches = parts.workbookParts("slicerCache")
        return parts.roots("slicer").flatMap { $0.children(localName: "slicer") }.compactMap { node in
            guard let name = node[attribute: "name"], let cacheName = node[attribute: "cache"] else { return nil }
            let cache = caches.first { $0[attribute: "name"] == cacheName }
            let sourceName = cache?[attribute: "sourceName"] ?? ""
            let (column, items) = cache.map { parts.filter(of: $0, sourceName: sourceName) } ?? (nil, nil)
            return WorksheetSlicer(
                name: name, caption: node[attribute: "caption"], cacheName: cacheName, sourceName: sourceName,
                columnName: column ?? sourceName, selectedItems: items, startItem: node[attribute: "startItem"].flatMap(Int.init) ?? 0,
                anchor: preservedDrawingAnchors.lazy.compactMap { $0.place(ofSlicer: name) }.first
            )
        }
    }

    /// The timelines on the sheet. Empty for a sheet that does not come from a file.
    public var timelines: [WorksheetTimeline] {
        guard let parts = SheetParts(self) else { return [] }
        let caches = parts.workbookParts("timelineCache")
        return parts.roots("timeline").flatMap { $0.children(localName: "timeline") }.compactMap { node in
            guard let name = node[attribute: "name"], let cacheName = node[attribute: "cache"] else { return nil }
            let cache = caches.first { $0[attribute: "name"] == cacheName }
            let selection = cache?.firstChild(localName: "state")?.firstChild(localName: "selection")
            func date(_ name: String) -> Date? { selection?[attribute: name].flatMap(ExcelDateEngine.parseISO8601Date) }
            return WorksheetTimeline(
                name: name, caption: node[attribute: "caption"], cacheName: cacheName, sourceName: cache?[attribute: "sourceName"] ?? "",
                level: node[attribute: "level"].flatMap(Int.init).flatMap(WorksheetTimeline.Level.init) ?? .months,
                selectionStart: date("startDate"), selectionEnd: date("endDate")
            )
        }
    }

    /// The conversations on the sheet by their cells, each comment before its replies. Empty for a sheet that does not come from a
    /// file. If you remove the note that a file has for a conversation from `comments`, or move it to another cell,
    /// the conversation goes with it.
    public var threadedComments: [WorksheetThreadedComment] {
        guard !hasNoThreads, let parts = SheetParts(self) else { return [] }
        let found = parts.roots("threadedComment").flatMap { $0.children(localName: "threadedComment") }
        guard !found.isEmpty else { return [] }
        let places = ThreadPlaces(notes: comments, before: parts.roots("comments").reduce(into: [:]) { notes, root in
            notes.merge(CellComment.notes(in: root)) { _, new in new }
        })
        let people = parts.workbookParts("person").flatMap { $0.children(localName: "person") }
        let names = Dictionary(people.compactMap { person in
            person[attribute: "id"].map { ($0.lowercased(), person[attribute: "displayName"] ?? "") }
        }, uniquingKeysWith: { first, _ in first })
        func person(_ id: String?) -> String { id.flatMap { names[$0.lowercased()] } ?? "" }
        let list = found.compactMap { node -> WorksheetThreadedComment? in
            guard let id = node[attribute: "id"], let address = places.cell(of: node) else { return nil }
            return WorksheetThreadedComment(
                id: id, cellAddress: address, author: person(node[attribute: "personId"]),
                timestamp: node[attribute: "dT"].flatMap(ExcelDateEngine.parseISO8601Date),
                text: SpreadsheetXML.unescape(node.firstChild(localName: "text")?.textContent ?? ""), parentId: node[attribute: "parentId"],
                isResolved: SpreadsheetXML.flag(node[attribute: "done"]),
                mentions: (node.firstChild(localName: "mentions")?.children(localName: "mention") ?? []).map {
                    person($0[attribute: "mentionpersonId"])
                }.filter { !$0.isEmpty }
            )
        }
        let closed = Set(list.filter(\.isResolved).map(\.id)), order = Dictionary(
            list.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first }
        )
        return list.enumerated().sorted { first, second in
            func key(_ item: (offset: Int, element: WorksheetThreadedComment)) -> (CellAddress, Int, Int) {
                let parent = item.element.parentId.flatMap { order[$0] }
                return (item.element.cellAddress, parent ?? item.offset, parent == nil ? -1 : item.offset)
            }
            return key(first) < key(second)
        }.map { _, comment in
            // Files mark only the first comment of a conversation.
            guard let parent = comment.parentId, closed.contains(parent), !comment.isResolved else { return comment }
            return WorksheetThreadedComment(
                id: comment.id, cellAddress: comment.cellAddress, author: comment.author, timestamp: comment.timestamp, text: comment.text,
                parentId: parent, isResolved: true, mentions: comment.mentions
            )
        }
    }

    /// The SmartArt objects on the sheet, from back to front. Empty for a sheet that does not come from a file.
    public var smartArt: [SmartArtDiagram] {
        guard let home else { return [] }
        return preservedDrawingAnchors.flatMap(\.relationships).filter { $0.type.hasSuffix("/diagramData") }.compactMap { link in
            link.part.flatMap { try? home.package.xmlPart($0, limits: home.limits)?.root }.flatMap(SmartArtDiagram.init)
        }
    }

    /// Whether a note only repeats a conversation for older versions of Excel.
    package func isCopyOfThread(at address: CellAddress) -> Bool { comments[address]?.author.hasPrefix("tc={") == true }
}

/// Finds the cells of conversations after their notes have changed.
private struct ThreadPlaces {
    private let notes: [CellAddress: CellComment]
    private let before: [CellAddress: CellComment]
    /// Where the notes are now that repeat a conversation, by the number of its first comment.
    private let copies: [String: CellAddress]

    init(notes: [CellAddress: CellComment], before: [CellAddress: CellComment]) {
        (self.notes, self.before) = (notes, before)
        copies = Dictionary(notes.compactMap { cell, note in
            note.author.hasPrefix("tc=") ? (note.author.dropFirst(3).lowercased(), cell) : nil
        }, uniquingKeysWith: min)
    }

    /// `nil` if someone removed the note. Excel keeps a note for each conversation, but not every program does, so one that was never
    /// there means nothing. Another note in the cell does not bring the conversation back.
    func cell(of thread: SwiftOfficeCore.XMLElement) -> CellAddress? {
        guard let cell = thread[attribute: "ref"].flatMap({ try? CellAddress($0) }) else { return nil }
        guard let old = before[cell] else { return cell }
        if let note = notes[cell], note.author == old.author || !old.author.hasPrefix("tc=") { return cell }
        return (thread[attribute: "parentId"] ?? thread[attribute: "id"]).flatMap { copies[$0.lowercased()] }
    }
}

extension Worksheet {
    /// Removes the conversations whose notes are gone from the parts of the sheet, and moves those whose notes have moved.
    func updateThreads(of part: String, original: Worksheet, limits: SecurityLimits, in package: inout OPCPackage) throws {
        let places = ThreadPlaces(notes: comments, before: original.comments)
        for link in package.relationships(for: part) where !link.isExternal && link.type.hasSuffix("/threadedComment") {
            let path = OPCPackage.resolveTarget(link.target, relativeTo: part)
            // A damaged part shows no conversations, and is kept like others.
            guard var document = try? package.xmlPart(path, limits: limits) else { continue }
            let before = document.root
            document.root.children = before.children.compactMap { child -> SwiftOfficeCore.XMLChild? in
                guard case .element(var thread) = child, thread.localName == "threadedComment",
                      let old = thread[attribute: "ref"].flatMap({ try? CellAddress($0) }) else { return child }
                guard let cell = places.cell(of: thread) else { return nil }
                if cell != old { thread[attribute: "ref"] = cell.description }
                return .element(thread)
            }
            guard document.root != before else { continue }
            if document.root.firstChild(localName: "threadedComment") == nil {
                package.relationshipsByPart[part]?.removeAll { $0.id == link.id }
                Workbook.purgePart(path, from: &package)
            } else {
                try package.setXMLPart(path, contentType: nil, document: document)
            }
        }
    }
}

/// The parts of a file that belong to a sheet. They are read when somebody asks, because the model does not need them.
private struct SheetParts {
    let package: OPCPackage
    private let limits: SecurityLimits
    let path: String
    private let workbookPath: String

    init?(_ sheet: Worksheet) {
        guard let home = sheet.home, let path = sheet.sourcePath, let workbook = home.package.relationships(for: "/").first(where: {
            !$0.isExternal && $0.type.hasSuffix("/officeDocument")
        }) else { return nil }
        (package, limits) = (home.package, home.limits)
        (self.path, workbookPath) = (path, OPCPackage.resolveTarget(workbook.target, relativeTo: "/"))
    }

    /// A damaged part is left out, because saving keeps it anyway.
    private func root(_ path: String) -> SwiftOfficeCore.XMLElement? {
        try? package.xmlPart(path, limits: limits)?.root
    }

    private func roots(_ type: String, of source: String) -> [SwiftOfficeCore.XMLElement] {
        package.relationships(for: source).filter { !$0.isExternal && $0.type.hasSuffix("/" + type) }.compactMap {
            root(OPCPackage.resolveTarget($0.target, relativeTo: source))
        }
    }

    func roots(_ type: String) -> [SwiftOfficeCore.XMLElement] { roots(type, of: path) }
    func workbookParts(_ type: String) -> [SwiftOfficeCore.XMLElement] { roots(type, of: workbookPath) }

    /// The column that the cache of a slicer filters, and the items that it leaves.
    func filter(of cache: SwiftOfficeCore.XMLElement, sourceName: String) -> (column: String?, items: [String]?) {
        let extensions = cache.firstChild(localName: "extLst")?.elementChildren ?? []
        if let link = extensions.lazy.compactMap({ $0.firstChild(localName: "tableSlicerCache") }).first {
            return tableFilter(id: link[attribute: "tableId"], column: link[attribute: "column"])
        }
        guard let data = cache.firstChild(localName: "data")?.firstChild(localName: "tabular"),
              let items = data.firstChild(localName: "items")?.children(localName: "i"),
              let id = data[attribute: "pivotCacheId"] else { return (nil, nil) }
        let chosen = items.filter { SpreadsheetXML.flag($0[attribute: "s"]) }
        guard chosen.count < items.count, let texts = pivotItems(cacheID: id, field: sourceName) else { return (nil, nil) }
        return (nil, chosen.compactMap { $0[attribute: "x"].flatMap(Int.init) }.filter(texts.indices.contains).map { texts[$0] })
    }

    private func tableFilter(id: String?, column: String?) -> (column: String?, items: [String]?) {
        for sheet in package.relationships(for: workbookPath) where !sheet.isExternal && sheet.type.hasSuffix("/worksheet") {
            let path = OPCPackage.resolveTarget(sheet.target, relativeTo: workbookPath)
            guard let table = roots("table", of: path).first(where: { $0[attribute: "id"] == id }) else { continue }
            let columns = table.firstChild(localName: "tableColumns")?.children(localName: "tableColumn") ?? []
            guard let index = columns.firstIndex(where: { $0[attribute: "id"] == column }) else { return (nil, nil) }
            let filter = table.firstChild(localName: "autoFilter")?.children(localName: "filterColumn").first {
                $0[attribute: "colId"] == String(index)
            }?.firstChild(localName: "filters")
            let blank = SpreadsheetXML.flag(filter?[attribute: "blank"]) ? [""] : []
            let items = filter.map { $0.children(localName: "filter").compactMap { $0[attribute: "val"] } + blank }
            return (columns[index][attribute: "name"].map(SpreadsheetXML.unescape), items)
        }
        return (nil, nil)
    }

    /// The texts of a field in the cache of a pivot table. Slicers use a number of their own for the cache, which it repeats.
    private func pivotItems(cacheID: String, field: String) -> [String]? {
        let links = Dictionary(package.relationships(for: workbookPath).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listed = root(workbookPath)?.firstChild(localName: "pivotCaches")?.children(localName: "pivotCache") ?? []
        var caches: [(id: String?, root: SwiftOfficeCore.XMLElement)] = []
        for link in links.values.sorted(by: { $0.id < $1.id }) where !link.isExternal && link.type.hasSuffix("/pivotCacheDefinition") {
            guard let root = root(OPCPackage.resolveTarget(link.target, relativeTo: workbookPath)) else { continue }
            caches.append((listed.first { $0.attribute(localName: "id") == link.id }?[attribute: "cacheId"], root))
        }
        let own = caches.first { cache in
            (cache.root.firstChild(localName: "extLst")?.elementChildren ?? []).contains {
                $0.firstChild(localName: "pivotCacheDefinition")?[attribute: "pivotCacheId"] == cacheID
            }
        } ?? caches.first { $0.id == cacheID }
        let fields = own?.root.firstChild(localName: "cacheFields")?.children(localName: "cacheField")
        return fields?.first { $0[attribute: "name"] == field }?.firstChild(localName: "sharedItems")?.elementChildren.map {
            SpreadsheetXML.unescape($0[attribute: "v"] ?? "")
        }
    }
}

private extension PreservedDrawingAnchor {
    /// The cells of this drawing, if it shows the slicer with a name.
    func place(ofSlicer name: String) -> CellRange? {
        func shows(_ node: SwiftOfficeCore.XMLElement) -> Bool {
            node.localName == "slicer" && node[attribute: "name"] == name || node.elementChildren.contains(where: shows)
        }
        guard shows(element) else { return nil }
        let anchor = element.localName == "AlternateContent" ? element.firstChild(localName: "Choice")?.elementChildren.first : element
        guard let anchor, let place = try? Worksheet.parseAnchorPlacement(anchor), !place.isAbsolute else { return nil }
        return CellRange(uncheckedStart: place.start.0, end: place.end?.0 ?? place.start.0)
    }
}
