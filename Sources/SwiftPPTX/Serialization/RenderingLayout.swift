import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

extension Presentation {
    /// Resolve presentation-only inheritance on a copy. Writing the original must
    /// neither duplicate master artwork nor freeze the inherited formatting.
    func resolvedSlideForRendering(_ slide: Slide) -> Slide {
        var package = OPCPackage()
        if let store = preservedStore {
            package.parts = store.rawParts
            package.relationshipsByPart = store.preservedRelationshipsByPart
        }
        var context = PackageReader.SlideReadContext(
            package: package, limits: .standard, theme: theme, slideSize: slideSize,
            slidePath: "", relsById: [:], slideIDByPartPath: [:]
        )
        let placeholders = slide.elements.compactMap(\.renderingPlaceholder)
        let layout: RenderingLayer?
        let master: RenderingLayer?
        if let path = slide.customLayoutPartPath {
            layout = RenderingLayer(path: path, package: package)
            master = layout?.masterPath.flatMap { RenderingLayer(path: $0, package: package) }
        } else {
            guard slide.title != nil || slide.subtitle != nil || !placeholders.isEmpty else { return slide }
            // Reuse the writer's built-in definitions directly, without a ZIP or XML round trip.
            layout = RenderingLayer(root: ThemeAndMasterSerializer.buildSlideLayoutDocument(
                kind: slide.layout, slideSize: slideSize, defaultLanguage: defaultLanguage
            ).root)
            master = RenderingLayer(root: ThemeAndMasterSerializer.buildSlideMasterDocument(
                theme: theme, slideSize: slideSize, layoutRelIds: [], defaultLanguage: defaultLanguage
            ).root)
        }
        var result = slide
        var artwork: [SlideElement] = []
        for (isMaster, candidate) in [(true, master), (false, layout)] {
            guard let layer = candidate else { continue }
            context.slidePath = layer.path
            context.relsById = layer.relationships
            if slide.background == nil, let background = layer.background,
               let resolved = try? PackageReader.parseBackground(background, context: &context) {
                result.background = resolved
            }
            if isMaster && (!slide.showsMasterShapes || layout?.showsMaster == false) { continue }
            if let shapes = try? PackageReader.parseShapeTree(
                layer.artwork, slide: &result, context: &context, isTopLevel: false
            ) {
                artwork += shapes
            }
        }

        if let title = slide.title, !placeholders.contains(where: { $0.isTitle }) {
            artwork.append(.textBox(TextBox(TextBody(title), placeholder: .init(
                type: slide.layout.titlePlaceholderType ?? "title"
            ))))
        }
        if let subtitle = slide.subtitle, !placeholders.contains(where: { $0.index == 1 || $0.type == "subTitle" }) {
            artwork.append(.textBox(TextBox(TextBody(subtitle), placeholder: .init(
                type: slide.layout == .titleSlide ? "subTitle" : "body", index: 1
            ))))
        }

        result.elements = (artwork + slide.elements).map { element in
            guard let slot = element.renderingPlaceholder else { return element }
            // A slide references the layout by index. The layout references
            // the master by role, even when the two placeholder indices differ.
            let layoutShape = layout?.byIndex[slot.index ?? 0]
            let type = slot.type ?? layoutShape?.placeholder?.attribute(localName: "type") ?? "obj"
            let role: String
            switch type {
            case "title", "ctrTitle": role = "title"
            case "dt", "ftr", "sldNum", "hdr": role = type
            default: role = "body"
            }
            let masterShape = layoutShape == nil ? nil : master?.byType[role]
            let sources = [layoutShape, masterShape].compactMap { $0 }
            var resolved = element
            if element.frame == .zero {
                resolved.frame = sources.lazy.compactMap { shape -> SlideFrame? in
                    let transform = PackageReader.parseTransform(
                        shape.firstChild(localName: "spPr")?.firstChild(localName: "xfrm")
                    )
                    return transform.hasExplicit ? transform.frame : nil
                }.first ?? (role == "title" ? slide.layout.defaultTitleFrame(for: slideSize)
                                            : slide.layout.defaultContentFrame(for: slideSize))
            }

            let bodies = sources.compactMap { $0.firstChild(localName: "txBody") }
            var lists = bodies.compactMap { $0.firstChild(localName: "lstStyle") }
            let styleName = role == "title" || role == "body" ? role + "Style" : "otherStyle"
            if let style = master?.styles?.firstChild(localName: styleName) { lists.append(style) }
            func styled(_ body: TextBody) -> TextBody {
                var text = body
                if text.verticalAnchor == .top, element.frame == .zero {
                    text.verticalAnchor = bodies.lazy.compactMap {
                        $0.firstChild(localName: "bodyPr")?.attribute(localName: "anchor")
                            .flatMap(VerticalTextAnchor.init(rawValue:))
                    }.first ?? (role == "title" ? .middle : .top)
                }
                for index in text.paragraphs.indices {
                    var paragraph = text.paragraphs[index]
                    let level = min(8, max(0, paragraph.style.indentLevel)) + 1
                    let properties = lists.compactMap { $0.firstChild(localName: "lvl\(level)pPr") }
                    let defaults = properties.compactMap { $0.firstChild(localName: "defRPr") }.map {
                        PackageReader.parseRunProperties($0, context: &context).0
                    }
                    if paragraph.style.alignment == nil {
                        paragraph.style.alignment = properties.lazy.compactMap {
                            $0.attribute(localName: "algn").flatMap(TextAlignment.init(rawValue:))
                        }.first ?? (slide.layout == .titleSlide ? .center : nil)
                    }
                    if paragraph.style.bullet == .inherited {
                        for property in properties {
                            if property.firstChild(localName: "buNone") != nil { break }
                            if let char = property.firstChild(localName: "buChar")?.attribute(localName: "char") {
                                paragraph.style.bullet = .character(char)
                                break
                            }
                        }
                    }
                    for run in paragraph.runs.indices {
                        for style in defaults { paragraph.runs[run].style.inherit(style) }
                        if paragraph.runs[run].style.fontSize == nil {
                            paragraph.runs[run].style.fontSize = role == "title" ? 36 : 20
                        }
                    }
                    text.paragraphs[index] = paragraph
                }
                return text
            }
            switch resolved {
            case .textBox(var box):
                box.text = styled(box.text)
                return .textBox(box)
            case .shape(var shape):
                shape.text = shape.text.map(styled)
                return .shape(shape)
            default:
                return resolved
            }
        }
        return result
    }
}

private struct RenderingLayer {
    let path: String
    let relationships: [String: OPCRelationship]
    let masterPath: String?
    let showsMaster: Bool
    let background: SwiftOfficeCore.XMLElement?
    let styles: SwiftOfficeCore.XMLElement?
    var artwork = SwiftOfficeCore.XMLElement("p:spTree")
    var byIndex: [Int: SwiftOfficeCore.XMLElement] = [:]
    var byType: [String: SwiftOfficeCore.XMLElement] = [:]

    init?(path: String, package: OPCPackage) {
        guard let root = try? package.xmlPart(path)?.root else { return nil }
        self.init(root: root, path: path, rels: package.relationships(for: path))
    }

    init?(root: SwiftOfficeCore.XMLElement, path: String = "", rels: [OPCRelationship] = []) {
        guard let content = root.firstChild(localName: "cSld") else { return nil }
        self.path = path
        relationships = Dictionary(rels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        masterPath = rels.first { !$0.isExternal && $0.type.hasSuffix("/slideMaster") }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: path) }
        showsMaster = PackageReader.parseOptionalBool(root.attribute(localName: "showMasterSp")) != false
        background = content.firstChild(localName: "bg")
        styles = root.firstChild(localName: "txStyles")
        for shape in content.firstChild(localName: "spTree")?.elementChildren ?? [] {
            if let placeholder = shape.placeholder {
                byIndex[placeholder.attribute(localName: "idx").flatMap(Int.init) ?? 0] = shape
                byType[placeholder.attribute(localName: "type") ?? "obj"] = shape
            } else {
                artwork.children.append(.element(shape))
            }
        }
    }
}

private extension SwiftOfficeCore.XMLElement {
    var placeholder: SwiftOfficeCore.XMLElement? {
        elementChildren.first { $0.localName.hasPrefix("nv") }?
            .firstChild(localName: "nvPr")?.firstChild(localName: "ph")
    }
}

private extension SlideElement {
    var renderingPlaceholder: PlaceholderDescriptor? {
        switch self {
        case .textBox(let box): box.placeholder
        case .shape(let shape): shape.placeholder
        case .picture(let picture): picture.placeholder
        default: nil
        }
    }
}

private extension PlaceholderDescriptor {
    var isTitle: Bool { type == "title" || type == "ctrTitle" }
}

private extension TextStyle {
    mutating func inherit(_ style: TextStyle) {
        fontSize = fontSize ?? style.fontSize
        isBold = isBold ?? style.isBold
        isItalic = isItalic ?? style.isItalic
        isUnderlined = isUnderlined ?? style.isUnderlined
        color = color ?? style.color
        fonts.latin = fonts.latin ?? style.fonts.latin
        fonts.eastAsian = fonts.eastAsian ?? style.fonts.eastAsian
        fonts.complexScript = fonts.complexScript ?? style.fonts.complexScript
    }
}
