import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Presentation {
    struct RenderingContext: Sendable {
        let package: OPCPackage
        let slideIDs: [String: SlideID]
    }

    var renderingContext: RenderingContext {
        var ids: [String: SlideID] = [:]
        for slide in slides {
            guard let path = slide.sourcePartPath else { continue }
            let key = OPCPackage.normalizePartPath(path)
            if ids[key] == nil { ids[key] = slide.id }
        }
        return RenderingContext(package: renderingPackage, slideIDs: ids)
    }

    private var renderingPackage: OPCPackage {
        var package = preservedStore?.sourcePackage ?? OPCPackage()
        if let store = preservedStore {
            for (path, data) in store.rawParts {
                package.setBinaryPart(path, data: data)
            }
            package.relationshipsByPart = store.preservedRelationshipsByPart
            package.relationshipsByPart["/ppt/presentation.xml"] = store.presentationRelationships.map {
                OPCRelationship(id: $0.oldId, type: $0.type, target: $0.target, isExternal: $0.isExternal)
            }
        }
        return package
    }

    func effectiveTheme(for slide: Slide) -> Theme {
        let package = renderingPackage
        let (layout, master) = resolveRenderingLayers(for: slide, hasPlaceholders: false, in: package)
        return effectiveTheme(for: slide, layout: layout, master: master, in: package)
    }

    private func effectiveTheme(
        for slide: Slide, layout: RenderingLayer?, master: RenderingLayer?, in package: OPCPackage
    ) -> Theme {
        var result = theme
        let firstMaster = package.firstSlideMasterPath
        let primary = master.map { OPCPackage.canonicalKey($0.path) } == firstMaster.map(OPCPackage.canonicalKey)
        if !primary, let path = master?.themePath, let root = try? package.themeRoot(path, limits: .standard) {
            result = PackageReader.parseTheme(root, usesDarkMaster: false)
        }

        let changedMaster = primary && preservedStore?.importedTheme?.usesDarkMasterBackground != theme.usesDarkMasterBackground
        let colors = slide.preservedSlideNodes.first { $0.localName == "clrMapOvr" }
        let layoutMap = colors?.firstChild(localName: "masterClrMapping") == nil ? layout?.colorMap : nil
        let override = colors?.firstChild(localName: "overrideClrMapping")
        var mapping: [SchemeColor: SchemeColor] = [:]
        for node in [changedMaster ? nil : master?.colorMap, layoutMap, override].compactMap({ $0 }) {
            for slot: SchemeColor in [
                .background1, .text1, .background2, .text2, .accent1, .accent2, .accent3, .accent4, .accent5, .accent6,
                .hyperlink, .followedHyperlink
            ] {
                if let raw = node[attribute: slot.rawValue], let color = SchemeColor(rawValue: raw) {
                    mapping[slot] = color
                }
            }
        }
        if let bg = mapping[.background1] {
            result.usesDarkMasterBackground = bg == .dark1 || bg == .dark2
        }
        result.colorMap = mapping.isEmpty ? nil : mapping
        return result
    }

    func resolvedSlideForRendering(_ slide: Slide, slideIndex: Int = 0) -> Slide {
        renderingContent(for: slide, slideIndex: slideIndex, using: renderingContext).slide
    }

    /// Resolve inheritance onto a transient copy without freezing the saved slide model.
    func renderingContent(for slide: Slide, slideIndex: Int, using render: RenderingContext) -> (slide: Slide, theme: Theme) {
        let package = render.package
        let placeholders = slide.elements.contains { $0.renderingPlaceholder != nil }
        let (layout, master) = resolveRenderingLayers(for: slide, hasPlaceholders: placeholders, in: package)
        let resolvedTheme = effectiveTheme(for: slide, layout: layout, master: master, in: package)
        var context = PackageReader.SlideReadContext(
            package: package,
            limits: .standard,
            theme: resolvedTheme,
            slideSize: slideSize,
            themePath: master?.themePath,
            slidePath: "",
            relsById: [:],
            slideIDByPartPath: render.slideIDs
        )

        let defaultTextStyleXML = preservedStore == nil
            ? ThemeAndMasterSerializer.buildDefaultTextStyle(defaultLanguage: defaultLanguage)
            : preservedStore?.preservedPresentationNodes.first { $0.localName == "defaultTextStyle" }

        var result = slide
        // Background cascade: slide.background ?? layout.background ?? master.background
        if result.background == nil {
            for candidate in [layout, master] {
                guard let layer = candidate, let background = layer.background else { continue }
                context.slidePath = layer.path
                context.relsById = layer.relationships
                if let resolved = try? PackageReader.parseBackground(background, context: &context) {
                    result.background = resolved
                    break
                }
            }
        }

        var artwork: [PageElement] = []
        for (isMaster, candidate) in [(true, master), (false, layout)] {
            guard let layer = candidate else { continue }
            if isMaster && (!slide.showsMasterShapes || layout?.showsMaster == false) {
                continue
            }
            context.slidePath = layer.path
            context.relsById = layer.relationships
            if let shapes = try? PackageReader.parseShapeTree(
                layer.artwork,
                slide: &result,
                context: &context,
                isTopLevel: false
            ) {
                artwork += Self.visible(shapes).map { $0.asArtifact() }
            }
        }

        func placeholderFrame(_ role: SlideTextRole) -> OfficeFrame {
            guard slide.placeholderSources[.role(role)] == nil else { return .zero }
            return slide.explicitPlaceholderFrame(for: role, size: slideSize) ?? .zero
        }
        if slide.elementIndex(of: .title) == nil, let title = slide.storedTitle {
            artwork.append(.textBox(TextBox(
                foldedBody(of: slide, \.storedTitle) ?? TextBody.placeholder(title, isTitle: true),
                frame: placeholderFrame(.title),
                placeholder: .init(kind: slide.layout == .titleSlide ? .centeredTitle : .title)
            )))
        }
        if slide.elementIndex(of: .subtitle) == nil, let subtitle = slide.storedSubtitle {
            let isTitleSlide = slide.layout == .titleSlide
            artwork.append(.textBox(TextBox(
                foldedBody(of: slide, \.storedSubtitle) ?? TextBody.placeholder(subtitle, suppressesBullets: !isTitleSlide),
                frame: placeholderFrame(.subtitle),
                placeholder: .init(kind: isTitleSlide ? .subtitle : .body, index: 1)
            )))
        }

        let customStyles = preservedStore?.customTableStyles ?? [:]
        result.elements = (artwork + Self.visible(slide.elements)).map { rawElement in
            resolveInheritedElement(
                rawElement,
                on: slide,
                slideIndex: slideIndex,
                layout: layout,
                master: master,
                defaultTextStyleXML: defaultTextStyleXML,
                customStyles: customStyles,
                context: &context
            )
        }
        return (result, resolvedTheme)
    }

    /// The text that the file has for a title or subtitle which the model keeps as a string only.
    private func foldedBody(of slide: Slide, _ stored: KeyPath<Slide, String?>) -> TextBody? {
        guard let text = slide[keyPath: stored], let original = preservedStore?.original(for: slide),
              let old = original.model[keyPath: stored],
              let body = original.foldedShapes.values.first(where: { $0.plainText == old }) else { return nil }
        return text == old ? body : body.replacingText(with: text)
    }

    private func resolveRenderingLayers(
        for slide: Slide,
        hasPlaceholders: Bool,
        in package: OPCPackage
    ) -> (layout: RenderingLayer?, master: RenderingLayer?) {
        let needsSynthetic = slide.title != nil || slide.subtitle != nil || hasPlaceholders
        if let path = slide.customLayoutPartPath, package.hasPart(path),
           preservedStore?.original(for: slide).map({ $0.model.layout == slide.layout }) ?? true {
            let lay = RenderingLayer(path: path, package: package)
            let mst = lay?.masterPath.flatMap { RenderingLayer(path: $0, package: package) }
            return (lay, mst)
        }
        let stdMasterPath = package.firstSlideMasterPath
        if let stdLayoutPath = package.matchingLayout(for: slide.layout, limits: .standard) {
            let lay = RenderingLayer(path: stdLayoutPath, package: package)
            let mst = lay?.masterPath.flatMap { RenderingLayer(path: $0, package: package) }
                ?? stdMasterPath.flatMap { RenderingLayer(path: $0, package: package) }
            return (lay, mst)
        }
        if let stdMasterPath, package.hasPart(stdMasterPath) {
            let lay = needsSynthetic
                ? RenderingLayer(root: ThemeAndMasterSerializer.buildSlideLayoutDocument(
                    kind: slide.layout, slideSize: slideSize, defaultLanguage: defaultLanguage
                ).root)
                : nil
            let mst = RenderingLayer(path: stdMasterPath, package: package)
            return (lay, mst)
        }
        guard needsSynthetic else { return (nil, nil) }
        let lay = RenderingLayer(root: ThemeAndMasterSerializer.buildSlideLayoutDocument(
            kind: slide.layout, slideSize: slideSize, defaultLanguage: defaultLanguage
        ).root)
        let mst = RenderingLayer(root: ThemeAndMasterSerializer.buildSlideMasterDocument(
            theme: theme, slideSize: slideSize, layoutRelIds: [], defaultLanguage: defaultLanguage
        ).root)
        return (lay, mst)
    }

    private func resolveInheritedElement(
        _ rawElement: PageElement,
        on slide: Slide,
        slideIndex: Int,
        layout: RenderingLayer?,
        master: RenderingLayer?,
        defaultTextStyleXML: SwiftOfficeCore.XMLElement?,
        customStyles: [String: ResolvedTableStylePalette],
        context: inout PackageReader.SlideReadContext
    ) -> PageElement {
        var element = Self.applyRuntimeSubstitutions(
            rawElement,
            slideNumber: slideIndex + 1,
            language: defaultLanguage,
            customTableStyles: customStyles
        )
        guard let slot = element.renderingPlaceholder else {
            return Self.styled(element, base: defaultTextStyleXML, context: &context)
        }

        let layoutShape = layout?.matchPlaceholder(slot)
        let rawType = slot.kind?.rawValue ?? layoutShape?.placeholder?.attribute(localName: "type") ?? "obj"
        let role: String = switch rawType {
        case "title", "ctrTitle": "title"
        case "dt", "ftr", "sldNum", "hdr": rawType
        default: "body"
        }

        let masterShape = master?.matchMasterPlaceholder(role: role, fallbackIndex: slot.index)
        let sources = [layoutShape, masterShape].compactMap { $0 }

        let source = slide.placeholderSources[.init(slot, id: element.shapeID)]
        // A newly authored box with a frame writes its own anchor, direction and insets.
        let inheritsBodyProperties = source != nil || element.frame == .zero
        if element.frame == .zero {
            var inherited = role == "title"
                ? slide.layout.defaultTitleFrame(for: slideSize)
                : slide.layout.defaultContentFrame(for: slideSize)
            for shape in sources.reversed() {
                inherited = Slide.PlaceholderSource(shape).applyingGeometry(to: inherited)
            }
            element.frame = source?.applyingGeometry(to: inherited) ?? inherited
        }

        let bodies = sources.compactMap { $0.firstChild(localName: "txBody") }
        var lists = bodies.compactMap { $0.firstChild(localName: "lstStyle") }
        let styleName = (role == "title" || role == "body") ? (role + "Style") : "otherStyle"
        if let masterStyle = master?.styles?.firstChild(localName: styleName) {
            lists.append(masterStyle)
        }

        switch element {
        case .textBox(var box):
            box.text = Self.styleInheritedPlaceholderBody(
                box.text, bodies: bodies, lists: lists, base: defaultTextStyleXML, role: role,
                isTitleSlide: slide.layout == .titleSlide,
                inheritsBodyProperties: inheritsBodyProperties, ownProperties: source?.bodyProperties, context: &context
            )
            return .textBox(box)
        case .shape(var shape):
            shape.text = shape.text.map {
                Self.styleInheritedPlaceholderBody(
                    $0, bodies: bodies, lists: lists, base: defaultTextStyleXML, role: role,
                    isTitleSlide: slide.layout == .titleSlide,
                    inheritsBodyProperties: inheritsBodyProperties, ownProperties: source?.bodyProperties, context: &context
                )
            }
            return .shape(shape)
        default:
            return element
        }
    }

    private static func visible(_ elements: [PageElement]) -> [PageElement] {
        elements.compactMap { element in
            if element.isHidden { return nil }
            guard case .group(var group) = element else { return element }
            group.elements = visible(group.elements)
            return .group(group)
        }
    }
}

// MARK: - Placeholder Body Styling and Runtime Field Substitutions

extension Presentation {
    /// Formats that `body` does not name, from the strongest to the weakest source: its own list style, `lists`, the style
    /// of the shape and `base`, which is the text style of the presentation.
    fileprivate static func styleInheritedPlaceholderBody(
        _ body: TextBody,
        bodies: [SwiftOfficeCore.XMLElement],
        lists: [SwiftOfficeCore.XMLElement],
        base: SwiftOfficeCore.XMLElement?,
        role: String,
        isTitleSlide: Bool,
        inheritsBodyProperties: Bool = false,
        ownProperties: SwiftOfficeCore.XMLElement? = nil,
        context: inout PackageReader.SlideReadContext
    ) -> TextBody {
        var text = body
        let bodyProps = bodies.compactMap { $0.firstChild(localName: "bodyPr") }
        text.spacesEnds = text.spacesEnds ?? bodyProps.lazy.compactMap {
            PackageReader.parseOptionalBool($0.attribute(localName: "spcFirstLastPara"))
        }.first
        if text.inheritsAutofit, text.autofit == .none {
            let stated = bodyProps.lazy.flatMap(\.elementChildren).first { $0.localName.hasSuffix("utofit") || $0.localName == "spAutoFit" }
            if stated?.localName == "normAutofit" { text.autofit = .shrinkText() }
        }
        if inheritsBodyProperties {
            if text.verticalAnchor == .top, ownProperties?[attribute: "anchor"] == nil {
                text.verticalAnchor = bodyProps.lazy.compactMap {
                    $0.attribute(localName: "anchor").flatMap(VerticalTextAnchor.init(rawValue:))
                }.first ?? (role == "title" ? .middle : .top)
            }
            if text.direction == .horizontal, ownProperties?[attribute: "vert"] == nil,
               let inheritedDir = bodyProps.lazy.compactMap({
                   $0.attribute(localName: "vert").flatMap(TextDirection.init(rawValue:))
               }).first {
                text.direction = inheritedDir
            }
            for (name, edge) in [
                ("lIns", \OfficeInsets.leading), ("tIns", \OfficeInsets.top),
                ("rIns", \OfficeInsets.trailing), ("bIns", \OfficeInsets.bottom)
            ]
            where ownProperties?[attribute: name] == nil && text.insets[keyPath: edge] == OfficeInsets.defaultText[keyPath: edge] {
                if let value = bodyProps.lazy.compactMap({ $0[attribute: name].flatMap(Int64.init) }).first {
                    text.insets[keyPath: edge] = .emu(value)
                }
            }
        }

        for index in text.paragraphs.indices {
            var paragraph = text.paragraphs[index]
            let level = min(8, max(0, paragraph.style.indentLevel)) + 1
            func levels(_ list: SwiftOfficeCore.XMLElement?) -> SwiftOfficeCore.XMLElement? {
                list?.firstChild(localName: "lvl\(level)pPr") ?? (level == 1 ? list?.firstChild(localName: "defPPr") : nil)
            }
            let own = ([body.listStyle] + lists).compactMap(levels)
            let properties = own + [levels(base)].compactMap { $0 }
            func style(_ properties: SwiftOfficeCore.XMLElement?) -> TextStyle? {
                properties?.firstChild(localName: "defRPr").map { PackageReader.parseRunProperties($0, context: &context).0 }
            }
            // The color that the shape names for its text goes before the styles of the layout and the master.
            let defaults = [style(levels(body.listStyle)), body.shapeStyle.map { TextStyle(color: $0.color) }].compactMap { $0 }
                + lists.compactMap(levels).compactMap(style) + [body.shapeStyle, style(levels(base))].compactMap { $0 }

            if paragraph.style.alignment == nil {
                paragraph.style.alignment = properties.lazy.compactMap {
                    $0.attribute(localName: "algn").flatMap(OfficeTextAlignment.init(rawValue:))
                }.first ?? (isTitleSlide ? .center : nil)
            }
            if paragraph.style.statedDirection == nil {
                paragraph.style.statedDirection = properties.lazy.compactMap {
                    PackageReader.parseOptionalBool($0.attribute(localName: "rtl"))
                }.first
            }
            var look = paragraph.style.look ?? ParagraphLook()
            if paragraph.style.look == nil {
                // Saving gives such a paragraph these places.
                switch paragraph.style.bullet {
                case .character, .numbered:
                    let starts = paragraph.style.starts(bulletWidth: 0)
                    (look.margin, look.indent) = (starts.margin, starts.bullet - starts.margin)
                case .none: look.margin = level > 1 ? paragraph.style.starts(bulletWidth: nil).margin : nil
                case .inherited: break
                }
            }
            for level in properties { look.inherit(ParagraphLook(level)) }
            if paragraph.style.lineSpacingMultiple == nil, case .percent(let share)? = look.lineSpacing {
                paragraph.style.lineSpacingMultiple = share
            }
            if paragraph.style.bullet == .inherited {
                paragraph.style.bullet = resolveInheritedBullet(from: properties)
            }
            if case .character(let sign, _) = paragraph.style.bullet, let font = look.bulletFont {
                paragraph.style.bullet = .character(sign, font: font.isEmpty ? nil : font)
            }
            paragraph.style.look = look
            for run in paragraph.runs.indices {
                for style in defaults {
                    paragraph.runs[run].style.inherit(style)
                }
                if paragraph.runs[run].style.fontSize == nil {
                    paragraph.runs[run].style.fontSize = ["title": 36, "text": 18][role] ?? 20
                }
            }
            text.paragraphs[index] = paragraph
        }
        return text
    }

    /// Text outside of placeholders in the formats of its shape and of the presentation. The text of tables takes only its
    /// direction from there, because the style of the table has the rest.
    private static func styled(
        _ element: PageElement, base: SwiftOfficeCore.XMLElement?, context: inout PackageReader.SlideReadContext
    ) -> PageElement {
        func formatted(_ body: TextBody) -> TextBody {
            styleInheritedPlaceholderBody(
                body, bodies: [], lists: [], base: base, role: "text", isTitleSlide: false, context: &context
            )
        }
        switch element {
        case .textBox(var box):
            box.text = formatted(box.text)
            return .textBox(box)
        case .shape(var shape):
            shape.text = shape.text.map(formatted)
            return .shape(shape)
        case .table(var table):
            for row in table.table.rows.indices {
                for cell in table.table.rows[row].cells.indices {
                    var body = table.table.rows[row].cells[cell].text
                    if body.listStyle != nil {
                        body = styleInheritedPlaceholderBody(
                            body, bodies: [], lists: [], base: nil, role: "text", isTitleSlide: false,
                            context: &context
                        )
                    }
                    if let base { inheritDirection(of: &body, from: base) }
                    table.table.rows[row].cells[cell].text = body
                }
            }
            return .table(table)
        case .group(var group):
            group.elements = group.elements.map { styled($0, base: base, context: &context) }
            return .group(group)
        default:
            return element
        }
    }

    private static func inheritDirection(of body: inout TextBody, from list: SwiftOfficeCore.XMLElement) {
        for index in body.paragraphs.indices where body.paragraphs[index].style.statedDirection == nil {
            let level = min(8, max(0, body.paragraphs[index].style.indentLevel)) + 1
            guard let properties = list.firstChild(localName: "lvl\(level)pPr"),
                  PackageReader.parseOptionalBool(properties.attribute(localName: "rtl")) == true else { continue }
            body.paragraphs[index].style.isRightToLeft = true
            body.paragraphs[index].style.alignment = body.paragraphs[index].style.alignment
                ?? properties.attribute(localName: "algn").flatMap(OfficeTextAlignment.init(rawValue:))
        }
    }

    private static func resolveInheritedBullet(from properties: [SwiftOfficeCore.XMLElement]) -> BulletStyle {
        for prop in properties {
            if prop.firstChild(localName: "buNone") != nil {
                return .none
            }
            let bFont = prop.firstChild(localName: "buFont")?.attribute(localName: "typeface")
            if let char = prop.firstChild(localName: "buChar")?.attribute(localName: "char"), !char.isEmpty {
                return .character(char, font: bFont)
            }
            if let autoNum = prop.firstChild(localName: "buAutoNum"),
               let scheme = autoNum.attribute(localName: "type"), !scheme.isEmpty {
                let startAt = max(1, autoNum.attribute(localName: "startAt").flatMap(Int.init) ?? 1)
                return .numbered(scheme: scheme, startAt: startAt)
            }
        }
        return .inherited
    }

    private static func applyRuntimeSubstitutions(
        _ element: PageElement,
        slideNumber: Int,
        language: String,
        customTableStyles: [String: ResolvedTableStylePalette]
    ) -> PageElement {
        func updateBody(_ body: inout TextBody) {
            for pIdx in body.paragraphs.indices {
                for rIdx in body.paragraphs[pIdx].runs.indices {
                    body.paragraphs[pIdx].runs[rIdx].style.language = body.paragraphs[pIdx].runs[rIdx].style.language ?? language
                    if case .field(.slideNumber, let id, _) = body.paragraphs[pIdx].runs[rIdx].content {
                        body.paragraphs[pIdx].runs[rIdx].content = .field(
                            .slideNumber, id: id, displayText: String(slideNumber)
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
                applyRuntimeSubstitutions($0, slideNumber: slideNumber, language: language, customTableStyles: customTableStyles)
            }
            return .group(group)
        default:
            return element
        }
    }
}

private struct RenderingLayer {
    let path: String
    let relationships: [String: OPCRelationship]
    let masterPath: String?
    let themePath: String?
    let colorMap: SwiftOfficeCore.XMLElement?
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
        themePath = rels.first { !$0.isExternal && $0.type.hasSuffix("/theme") }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: path) }
        colorMap = root.firstChild(localName: "clrMap")
            ?? root.firstChild(localName: "clrMapOvr")?.firstChild(localName: "overrideClrMapping")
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
        if let t = slot.kind?.rawValue {
            if let hit = byType[t] { return hit }
            if t == "ctrTitle", let hit = byType["title"] { return hit }
            if t == "title", let hit = byType["ctrTitle"] { return hit }
            if t == "subTitle", let hit = byType["body"] { return hit }
        }
        if slot.index == nil && slot.kind == nil {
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

extension SwiftOfficeCore.XMLElement {
    var placeholder: SwiftOfficeCore.XMLElement? {
        elementChildren.first { $0.localName.hasPrefix("nv") }?
            .firstChild(localName: "nvPr")?.firstChild(localName: "ph")
    }
}

private extension PageElement {
    var renderingPlaceholder: PlaceholderDescriptor? {
        switch self {
        case .textBox(let box): box.placeholder
        case .shape(let shape): shape.placeholder
        case .picture(let picture): picture.placeholder
        default: nil
        }
    }
}

private extension TextStyle {
    mutating func inherit(_ style: TextStyle) {
        fontSize = fontSize ?? style.fontSize
        isBold = isBold ?? style.isBold
        isItalic = isItalic ?? style.isItalic
        isUnderlined = isUnderlined ?? style.isUnderlined
        isStrikethrough = isStrikethrough ?? style.isStrikethrough
        color = color ?? style.color
        highlightColor = highlightColor ?? style.highlightColor
        characterSpacing = characterSpacing ?? style.characterSpacing
        fonts.latin = fonts.latin ?? style.fonts.latin
        fonts.eastAsian = fonts.eastAsian ?? style.fonts.eastAsian
        fonts.complexScript = fonts.complexScript ?? style.fonts.complexScript
    }
}
