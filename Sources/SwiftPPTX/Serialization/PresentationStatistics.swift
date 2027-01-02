import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// What `docProps/app.xml` says about the slides.
struct PresentationStatistics {
    private(set) var words = 0
    private(set) var paragraphs = 0
    private(set) var notes = 0
    private(set) var hiddenSlides = 0
    private(set) var mediaClips = 0

    init(_ slides: [Slide]) {
        for slide in slides {
            if slide.isHidden { hiddenSlides += 1 }
            if slide.elementIndex(of: .title) == nil, let title = slide.storedTitle { add(title) }
            if slide.elementIndex(of: .subtitle) == nil, let subtitle = slide.storedSubtitle { add(subtitle) }
            add(slide.elements)
            if let body = slide.notes?.body {
                notes += 1
                add(body)
            }
        }
    }

    private mutating func add(_ body: TextBody) {
        for paragraph in body.paragraphs { add(paragraph.plainText) }
    }

    private mutating func add(_ text: String) {
        let count = text.split(whereSeparator: \.isWhitespace).count
        guard count > 0 else { return }
        paragraphs += 1
        words += count
    }

    private mutating func add(_ elements: [PageElement], depth: Int = 0) {
        guard depth <= 256 else { return }
        for element in elements {
            switch element {
            case .textBox(let box): add(box.text)
            case .shape(let shape): shape.text.map { add($0) }
            case .table(let table): table.table.rows.flatMap(\.cells).forEach { add($0.text) }
            case .group(let group): add(group.elements, depth: depth + 1)
            case .picture(let picture): if picture.media != nil { mediaClips += 1 }
            case .chart, .connector, .preserved: break
            }
        }
    }
}

extension Presentation {
    /// Saving then writes new property parts instead of keeping what the source has besides `properties`.
    package mutating func forgetSourceProperties() {
        preservedStore?.propertyParts = []
    }
}

extension PackageSerializer {
    private static let untitled = "PowerPoint Presentation"

    /// Starts from the property parts of the source, with the counts that changed.
    mutating func writeExtendedProperties(application: String) throws(OfficeError) {
        let path = "/docProps/app.xml"
        let source = presentation.preservedStore?.originalPresentation.map { OPCPackage.canonicalKey($0.path) }
        let parts = presentation.preservedStore?.propertyParts.filter {
            !Self.isPresentationPart($0.path) && OPCPackage.canonicalKey($0.path) != source
        } ?? []
        guard let store = presentation.preservedStore, !parts.isEmpty else {
            try package.setXMLPart(
                path, contentType: OPCContentTypes.extendedProperties, document: newExtendedProperties(application: application)
            )
            package.addRelationship(
                from: "", type: OPCRelationshipTypes.extendedProperties, target: "docProps/app.xml", preferredId: "rId3"
            )
            return
        }
        for part in parts {
            package.setBinaryPart(part.path, contentType: part.contentType, data: part.bytes)
            package.addRelationship(from: "", type: part.type, target: String(part.path.dropFirst()), preferredId: part.id)
        }
        guard let part = parts.first(where: \.isExtended),
              let source = try package.xmlPart(part.path, limits: options.limits)?.root else { return }
        var root = source
        let originals = store.originalSlidePaths.compactMap { store.originalSlides[$0]?.model }
        let before = PresentationStatistics(originals), after = PresentationStatistics(presentation.slides)
        // PowerPoint counts words its own way, so only the difference is ours to add.
        for (name, old, new) in [
            ("Words", before.words, after.words), ("Paragraphs", before.paragraphs, after.paragraphs),
            ("Slides", originals.count, presentation.slides.count), ("Notes", before.notes, after.notes),
            ("HiddenSlides", before.hiddenSlides, after.hiddenSlides), ("MMClips", before.mediaClips, after.mediaClips)
        ] where old != new {
            guard let value = root.firstChild(localName: name).flatMap({ Int32($0.textContent) }) else { continue }
            OPCPackage.upsertElementChild(name, value: String(max(0, Int64(value) + Int64(new - old))), in: &root)
        }
        if store.originalSlideSize != presentation.slideSize, root.firstChild(localName: "PresentationFormat") != nil {
            OPCPackage.upsertElementChild("PresentationFormat", value: formatName, in: &root)
        }
        updateSlideTitles(in: &root, originals: originals, store: store)
        guard root != source else { return }
        try package.setXMLPart(part.path, contentType: part.contentType, document: .init(root: root))
    }

    /// `TitlesOfParts` lists fonts, themes and slide titles, and `HeadingPairs` how many of each. The names of these
    /// groups are in the language of the program, so the slides are found by their number.
    private func updateSlideTitles(
        in root: inout SwiftOfficeCore.XMLElement, originals: [Slide], store: PreservedPackageStore
    ) {
        let sources = presentation.slides.map { slide in
            store.original(for: slide).flatMap { store.originalSlidePaths.firstIndex(of: $0.part.path) }
        }
        let isSame = sources.elementsEqual(originals.indices.map(Optional.some))
            && zip(presentation.slides, originals).allSatisfy { $0.title.isExactly($1.title) }
        guard !isSame, let pairsIndex = root.childIndex("HeadingPairs"), let titlesIndex = root.childIndex("TitlesOfParts"),
              case .element(var pairs) = root.children[pairsIndex], case .element(var titles) = root.children[titlesIndex] else {
            return
        }
        guard var counts = pairs.elementChildren.first, var names = titles.elementChildren.first,
              let last = counts.elementChildren.lastIndex(where: { Int($0.textContent) == originals.count }), last % 2 == 1,
              names.elementChildren.count >= originals.count else {
            // Titles of slides that may be gone must not stay.
            root.children.removeAll { child in
                if case .element(let node) = child { ["HeadingPairs", "TitlesOfParts"].contains(node.localName) } else { false }
            }
            return
        }
        let countNodes = counts.elementChildren, nameNodes = names.elementChildren
        let start = stride(from: 1, to: last, by: 2).reduce(0) { total, index in
            total + min(max(0, Int(countNodes[index].textContent) ?? 0), nameNodes.count)
        }
        guard start + originals.count <= nameNodes.count else { return }
        let updated = zip(presentation.slides, sources).map { slide, source -> SwiftOfficeCore.XMLElement in
            if let source, originals[source].title.isExactly(slide.title) { return nameNodes[start + source] }
            let title = (slide.title ?? "").replacingOccurrences(of: "\n", with: " ")
            return .init(nameNodes.first?.name ?? "vt:lpstr", text: title.isEmpty ? Self.untitled : title)
        }
        let all: [SwiftOfficeCore.XMLElement] = Array(nameNodes[..<start]) + updated + Array(nameNodes[(start + originals.count)...])
        names.children = all.map(XMLChild.element)
        names[attribute: "size"] = String(all.count)
        titles.children = [.element(names)]
        counts.children = countNodes.enumerated().map { index, node in
            .element(index == last ? node.replacingLeafText(with: String(updated.count)) : node)
        }
        pairs.children = [.element(counts)]
        root.children[pairsIndex] = .element(pairs)
        root.children[titlesIndex] = .element(titles)
    }

    private var formatName: String {
        switch presentation.slideSize {
        case .widescreen16x9: "Widescreen"
        case .standard4x3: "On-screen Show (4:3)"
        default: "Custom"
        }
    }

    private func newExtendedProperties(application: String) -> SwiftOfficeCore.XMLDocument {
        let statistics = PresentationStatistics(presentation.slides)
        let properties = presentation.properties
        func nonEmpty(_ text: String?) -> String? {
            text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let values: [(String, String?)] = [
            ("TotalTime", String(max(0, properties.totalEditingMinutes ?? 0))), ("Words", String(statistics.words)),
            ("Application", nonEmpty(properties.application) ?? application), ("PresentationFormat", formatName),
            ("Paragraphs", String(statistics.paragraphs)), ("Slides", String(presentation.slides.count)),
            ("Notes", String(statistics.notes)), ("HiddenSlides", String(statistics.hiddenSlides)),
            ("MMClips", String(statistics.mediaClips)), ("ScaleCrop", "false"), ("Manager", properties.manager),
            ("Company", properties.company), ("LinksUpToDate", "false"), ("SharedDoc", "false"),
            ("HyperlinksChanged", "false"), ("AppVersion", nonEmpty(properties.appVersion) ?? "16.0000")
        ]
        return .init(root: .init(
            "Properties",
            [("xmlns", OPCNamespaces.extendedProperties), ("xmlns:vt", OPCPackage.docPropsVTypesNamespace)],
            elements: values.compactMap { name, value in value.map { DrawingMLXML.textElement(name, text: $0) } }
        ))
    }
}

private extension SwiftOfficeCore.XMLElement {
    /// `<vt:variant><vt:i4>3</vt:i4></vt:variant>` with another number.
    func replacingLeafText(with text: String) -> Self {
        var copy = self
        if let child = elementChildren.first {
            copy.children = [.element(child.replacingLeafText(with: text))]
        } else {
            copy.children = [.text(text)]
        }
        return copy
    }
}
