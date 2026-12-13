import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Presentation {
    /// Resolves presentation-only master/layout inheritance, slide-number fields, and custom table style palettes
    /// onto a transient copy for rendering without mutating or freezing the saved slide model.
    func resolvedSlideForRendering(_ slide: Slide, slideIndex: Int = 0) -> Slide {
        var package = preservedStore?.sourcePackage ?? OPCPackage()
        if let store = preservedStore {
            for (path, data) in store.rawParts {
                package.setBinaryPart(path, data: data)
            }
            package.relationshipsByPart = store.preservedRelationshipsByPart
        }

        let slideIDMap = Dictionary(
            slides.compactMap { s -> (String, SlideID)? in
                guard let p = s.sourcePartPath else { return nil }
                return (OPCPackage.normalizePartPath(p), s.id)
            },
            uniquingKeysWith: { first, _ in first }
        )

        var context = PackageReader.SlideReadContext(
            package: package,
            limits: .standard,
            theme: theme,
            slideSize: slideSize,
            slidePath: "",
            relsById: [:],
            slideIDByPartPath: slideIDMap
        )

        let placeholders = slide.elements.compactMap(\.renderingPlaceholder)
        let layout: RenderingLayer?
        let master: RenderingLayer?
        let defaultTextStyleXML = preservedStore?.preservedPresentationNodes.first {
            $0.localName == "defaultTextStyle"
        }

        if let path = slide.customLayoutPartPath {
            layout = RenderingLayer(path: path, package: package)
            master = layout?.masterPath.flatMap { RenderingLayer(path: $0, package: package) }
        } else if slide.title != nil || slide.subtitle != nil || !placeholders.isEmpty {
            layout = RenderingLayer(root: ThemeAndMasterSerializer.buildSlideLayoutDocument(
                kind: slide.layout,
                slideSize: slideSize,
                defaultLanguage: defaultLanguage
            ).root)
            master = RenderingLayer(root: ThemeAndMasterSerializer.buildSlideMasterDocument(
                theme: theme,
                slideSize: slideSize,
                layoutRelIds: [],
                defaultLanguage: defaultLanguage
            ).root)
        } else {
            layout = nil
            master = nil
        }

        var result = slide
        var artwork: [SlideElement] = []
        for (isMaster, candidate) in [(true, master), (false, layout)] {
            guard let layer = candidate else { continue }
            context.slidePath = layer.path
            context.relsById = layer.relationships
            if result.background == nil,
               let background = layer.background,
               let resolved = try? PackageReader.parseBackground(background, context: &context) {
                result.background = resolved
            }
            if isMaster && (!slide.showsMasterShapes || layout?.showsMaster == false) {
                continue
            }
            if let shapes = try? PackageReader.parseShapeTree(
                layer.artwork,
                slide: &result,
                context: &context,
                isTopLevel: false
            ) {
                artwork += shapes
            }
        }

        if let title = slide.title, !placeholders.contains(where: { $0.isTitle }) {
            artwork.append(.textBox(TextBox(
                TextBody(title),
                placeholder: .init(type: slide.layout.titlePlaceholderType ?? "title")
            )))
        }
        if let subtitle = slide.subtitle,
           !placeholders.contains(where: { $0.index == 1 || $0.type == "subTitle" }) {
            artwork.append(.textBox(TextBox(
                TextBody(subtitle),
                placeholder: .init(type: slide.layout == .titleSlide ? "subTitle" : "body", index: 1)
            )))
        }

        let customStyles = preservedStore?.customTableStyles ?? [:]
        result.elements = (artwork + slide.elements).map { rawElement in
            var element = Self.applyRuntimeSubstitutions(
                rawElement,
                slideNumber: slideIndex + 1,
                customTableStyles: customStyles
            )
            guard let slot = element.renderingPlaceholder else { return element }

            let layoutShape = layout?.matchPlaceholder(slot)
            let rawType = slot.type ?? layoutShape?.placeholder?.attribute(localName: "type") ?? "obj"
            let role: String
            switch rawType {
            case "title", "ctrTitle":
                role = "title"
            case "dt", "ftr", "sldNum", "hdr":
                role = rawType
            default:
                role = "body"
            }

            // Always include masterShape after layoutShape even when layoutShape is nil!
            let masterShape = master?.matchMasterPlaceholder(role: role, fallbackIndex: slot.index)
            let sources = [layoutShape, masterShape].compactMap { $0 }

            let inheritedZeroFrame = element.frame == .zero
            if inheritedZeroFrame {
                element.frame = sources.lazy.compactMap { shape -> SlideFrame? in
                    let transform = PackageReader.parseTransform(
                        shape.firstChild(localName: "spPr")?.firstChild(localName: "xfrm")
                    )
                    return transform.hasExplicit ? transform.frame : nil
                }.first ?? (
                    role == "title"
                        ? slide.layout.defaultTitleFrame(for: slideSize)
                        : slide.layout.defaultContentFrame(for: slideSize)
                )
            }

            let bodies = sources.compactMap { $0.firstChild(localName: "txBody") }
            var lists = bodies.compactMap { $0.firstChild(localName: "lstStyle") }
            let styleName = (role == "title" || role == "body") ? (role + "Style") : "otherStyle"
            if let masterStyle = master?.styles?.firstChild(localName: styleName) {
                lists.append(masterStyle)
            }
            if let defaultTextStyleXML {
                lists.append(defaultTextStyleXML)
            }

            func styled(_ body: TextBody) -> TextBody {
                var text = body
                let bodyProps = bodies.compactMap { $0.firstChild(localName: "bodyPr") }
                if inheritedZeroFrame {
                    if text.verticalAnchor == .top {
                        text.verticalAnchor = bodyProps.lazy.compactMap {
                            $0.attribute(localName: "anchor").flatMap(VerticalTextAnchor.init(rawValue:))
                        }.first ?? (role == "title" ? .middle : .top)
                    }
                    if text.direction == .horizontal,
                       let inheritedDir = bodyProps.lazy.compactMap({
                           $0.attribute(localName: "vert").flatMap(TextDirection.init(rawValue:))
                       }).first {
                        text.direction = inheritedDir
                    }
                    if text.insets == .defaultText, let bp = bodyProps.first {
                        if let l = bp.attribute(localName: "lIns").flatMap(Int64.init) { text.insets.leading = .emu(l) }
                        if let t = bp.attribute(localName: "tIns").flatMap(Int64.init) { text.insets.top = .emu(t) }
                        if let r = bp.attribute(localName: "rIns").flatMap(Int64.init) { text.insets.trailing = .emu(r) }
                        if let b = bp.attribute(localName: "bIns").flatMap(Int64.init) { text.insets.bottom = .emu(b) }
                    }
                }

                for index in text.paragraphs.indices {
                    var paragraph = text.paragraphs[index]
                    let level = min(8, max(0, paragraph.style.indentLevel)) + 1
                    let properties = lists.compactMap {
                        $0.firstChild(localName: "lvl\(level)pPr") ?? (level == 1 ? $0.firstChild(localName: "defPPr") : nil)
                    }
                    let defaults = properties.compactMap { $0.firstChild(localName: "defRPr") }.map {
                        PackageReader.parseRunProperties($0, context: &context).0
                    }

                    if paragraph.style.alignment == nil {
                        paragraph.style.alignment = properties.lazy.compactMap {
                            $0.attribute(localName: "algn").flatMap(TextAlignment.init(rawValue:))
                        }.first ?? (slide.layout == .titleSlide ? .center : nil)
                    }
                    if paragraph.style.lineSpacingMultiple == nil {
                        paragraph.style.lineSpacingMultiple = properties.lazy.compactMap {
                            Self.parseLineSpacingMultiple($0.firstChild(localName: "lnSpc"))
                        }.first
                    }
                    if paragraph.style.spaceBeforePoints == nil {
                        paragraph.style.spaceBeforePoints = properties.lazy.compactMap {
                            Self.parseSpacingPoints($0.firstChild(localName: "spcBef"))
                        }.first
                    }
                    if paragraph.style.spaceAfterPoints == nil {
                        paragraph.style.spaceAfterPoints = properties.lazy.compactMap {
                            Self.parseSpacingPoints($0.firstChild(localName: "spcAft"))
                        }.first
                    }

                    if paragraph.style.bullet == .inherited {
                        for prop in properties {
                            if prop.firstChild(localName: "buNone") != nil {
                                paragraph.style.bullet = .none
                                break
                            }
                            let bFont = prop.firstChild(localName: "buFont")?.attribute(localName: "typeface")
                            if let char = prop.firstChild(localName: "buChar")?.attribute(localName: "char"),
                               !char.isEmpty {
                                paragraph.style.bullet = .character(char, font: bFont)
                                break
                            }
                            if let autoNum = prop.firstChild(localName: "buAutoNum"),
                               let scheme = autoNum.attribute(localName: "type"),
                               !scheme.isEmpty {
                                let startAt = max(1, autoNum.attribute(localName: "startAt").flatMap(Int.init) ?? 1)
                                paragraph.style.bullet = .numbered(scheme: scheme, startAt: startAt)
                                break
                            }
                        }
                    }

                    for run in paragraph.runs.indices {
                        for style in defaults {
                            paragraph.runs[run].style.inherit(style)
                        }
                        if paragraph.runs[run].style.fontSize == nil {
                            paragraph.runs[run].style.fontSize = role == "title" ? 36 : 20
                        }
                    }
                    text.paragraphs[index] = paragraph
                }
                return text
            }

            switch element {
            case .textBox(var box):
                box.text = styled(box.text)
                return .textBox(box)
            case .shape(var shape):
                shape.text = shape.text.map(styled)
                return .shape(shape)
            default:
                return element
            }
        }
        return result
    }

    private static func applyRuntimeSubstitutions(
        _ element: SlideElement,
        slideNumber: Int,
        customTableStyles: [String: ResolvedTableStylePalette]
    ) -> SlideElement {
        func updateBody(_ body: inout TextBody) {
            for pIdx in body.paragraphs.indices {
                for rIdx in body.paragraphs[pIdx].runs.indices {
                    if case .field(.slideNumber, let id, _) = body.paragraphs[pIdx].runs[rIdx].content {
                        body.paragraphs[pIdx].runs[rIdx].content = .field(
                            .slideNumber,
                            id: id,
                            displayText: String(slideNumber)
                        )
                    }
                }
            }
        }

        switch element {
        case .textBox(var box):
            updateBody(&box.text)
            return .textBox(box)
        case .shape(var shape):
            if var body = shape.text {
                updateBody(&body)
                shape.text = body
            }
            return .shape(shape)
        case .table(var tblEl):
            if let guid = tblEl.table.styleGUID?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
               let custom = customTableStyles[guid] {
                tblEl.table.customStylePalette = custom
            }
            for r in tblEl.table.rows.indices {
                for c in tblEl.table.rows[r].cells.indices {
                    updateBody(&tblEl.table.rows[r].cells[c].text)
                }
            }
            return .table(tblEl)
        case .group(var group):
            group.elements = group.elements.map {
                applyRuntimeSubstitutions($0, slideNumber: slideNumber, customTableStyles: customTableStyles)
            }
            return .group(group)
        default:
            return element
        }
    }

    private static func parseLineSpacingMultiple(_ element: SwiftOfficeCore.XMLElement?) -> Double? {
        guard let pct = element?.firstChild(localName: "spcPct")?.attribute(localName: "val"),
              let val = Int(pct)
        else { return nil }
        return Double(val) / 100_000.0
    }

    private static func parseSpacingPoints(_ element: SwiftOfficeCore.XMLElement?) -> Double? {
        guard let element else { return nil }
        if let pts = element.firstChild(localName: "spcPts")?.attribute(localName: "val"),
           let val = Int(pts) {
            return Double(val) / 100.0
        }
        return nil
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
                if let idx = placeholder.attribute(localName: "idx").flatMap(Int.init) {
                    byIndex[idx] = shape
                } else if byIndex[0] == nil && placeholder.attribute(localName: "type") == nil {
                    byIndex[0] = shape
                }
                let typeKey = placeholder.attribute(localName: "type") ?? "obj"
                if byType[typeKey] == nil {
                    byType[typeKey] = shape
                }
            } else {
                artwork.children.append(.element(shape))
            }
        }
    }

    func matchPlaceholder(_ slot: PlaceholderDescriptor) -> SwiftOfficeCore.XMLElement? {
        if let idx = slot.index, let hit = byIndex[idx] {
            return hit
        }
        if let t = slot.type {
            if let hit = byType[t] { return hit }
            if t == "ctrTitle", let hit = byType["title"] { return hit }
            if t == "title", let hit = byType["ctrTitle"] { return hit }
            if t == "subTitle", let hit = byType["body"] { return hit }
        }
        if slot.index == nil && slot.type == nil {
            return byIndex[0] ?? byType["obj"] ?? byType["body"]
        }
        return nil
    }

    func matchMasterPlaceholder(role: String, fallbackIndex: Int?) -> SwiftOfficeCore.XMLElement? {
        if let hit = byType[role] { return hit }
        if role == "title", let hit = byType["ctrTitle"] { return hit }
        if role == "body", let hit = byType["obj"] ?? byType["subTitle"] { return hit }
        if let idx = fallbackIndex, let hit = byIndex[idx] { return hit }
        return nil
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
        isStrikethrough = isStrikethrough ?? style.isStrikethrough
        color = color ?? style.color
        highlight = highlight ?? style.highlight
        characterSpacingPoints = characterSpacingPoints ?? style.characterSpacingPoints
        fonts.latin = fonts.latin ?? style.fonts.latin
        fonts.eastAsian = fonts.eastAsian ?? style.fonts.eastAsian
        fonts.complexScript = fonts.complexScript ?? style.fonts.complexScript
    }
}
