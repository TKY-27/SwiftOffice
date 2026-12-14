import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Presentation {
    /// Resolves slide-level `<p:clrMapOvr><a:overrideClrMapping .../>` against the presentation theme.
    func effectiveTheme(for slide: Slide) -> Theme {
        guard let ovr = slide.preservedSlideNodes
            .first(where: { $0.localName == "clrMapOvr" })?
            .firstChild(localName: "overrideClrMapping") else {
            return theme
        }
        var adjusted = theme
        if let bg1 = ovr.attribute(localName: "bg1") {
            adjusted.usesDarkMasterBackground = (bg1 == "dk1" || bg1 == "dk2")
        }
        applyPaletteOverrides(from: ovr, sourcePalette: theme.palette, into: &adjusted)
        return adjusted
    }

    private func applyPaletteOverrides(
        from ovr: SwiftOfficeCore.XMLElement,
        sourcePalette: ThemePalette,
        into adjusted: inout Theme
    ) {
        let lookup: [String: SlideColor] = [
            "dk1": sourcePalette.dark1, "lt1": sourcePalette.light1,
            "dk2": sourcePalette.dark2, "lt2": sourcePalette.light2,
            "accent1": sourcePalette.accent1, "accent2": sourcePalette.accent2,
            "accent3": sourcePalette.accent3, "accent4": sourcePalette.accent4,
            "accent5": sourcePalette.accent5, "accent6": sourcePalette.accent6,
            "hlink": sourcePalette.hyperlink, "folHlink": sourcePalette.followedHyperlink
        ]
        func mapped(_ attr: String) -> SlideColor? {
            ovr.attribute(localName: attr).flatMap { lookup[$0] }
        }
        let isDark = adjusted.usesDarkMasterBackground
        if let c = mapped("bg1") {
            if isDark { adjusted.palette.dark1 = c } else { adjusted.palette.light1 = c }
        }
        if let c = mapped("tx1") {
            if isDark { adjusted.palette.light1 = c } else { adjusted.palette.dark1 = c }
        }
        if let c = mapped("bg2") {
            if isDark { adjusted.palette.dark2 = c } else { adjusted.palette.light2 = c }
        }
        if let c = mapped("tx2") {
            if isDark { adjusted.palette.light2 = c } else { adjusted.palette.dark2 = c }
        }
        applyAccentAndLinkOverrides(mapped: mapped, into: &adjusted.palette)
    }

    private func applyAccentAndLinkOverrides(
        mapped: (String) -> SlideColor?,
        into palette: inout ThemePalette
    ) {
        if let c = mapped("accent1") { palette.accent1 = c }
        if let c = mapped("accent2") { palette.accent2 = c }
        if let c = mapped("accent3") { palette.accent3 = c }
        if let c = mapped("accent4") { palette.accent4 = c }
        if let c = mapped("accent5") { palette.accent5 = c }
        if let c = mapped("accent6") { palette.accent6 = c }
        if let c = mapped("hlink") { palette.hyperlink = c }
        if let c = mapped("folHlink") { palette.followedHyperlink = c }
    }

    /// Resolves presentation-only master/layout inheritance, slide-number fields, and custom table style palettes
    /// onto a transient copy for rendering without mutating or freezing the saved slide model.
    func resolvedSlideForRendering(
        _ slide: Slide,
        slideIndex: Int = 0,
        effectiveTheme: Theme? = nil
    ) -> Slide {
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
            theme: effectiveTheme ?? self.effectiveTheme(for: slide),
            slideSize: slideSize,
            slidePath: "",
            relsById: [:],
            slideIDByPartPath: slideIDMap
        )

        let placeholders = slide.elements.compactMap(\.renderingPlaceholder)
        let (layout, master) = resolveRenderingLayers(
            for: slide,
            hasPlaceholders: !placeholders.isEmpty,
            in: package
        )
        let defaultTextStyleXML = preservedStore?.preservedPresentationNodes.first {
            $0.localName == "defaultTextStyle"
        }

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

        var artwork: [SlideElement] = []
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
        return result
    }

    private func resolveRenderingLayers(
        for slide: Slide,
        hasPlaceholders: Bool,
        in package: OPCPackage
    ) -> (layout: RenderingLayer?, master: RenderingLayer?) {
        let needsSynthetic = slide.title != nil || slide.subtitle != nil || hasPlaceholders
        if let path = slide.customLayoutPartPath {
            let lay = RenderingLayer(path: path, package: package)
            let mst = lay?.masterPath.flatMap { RenderingLayer(path: $0, package: package) }
            return (lay, mst)
        }
        let stdLayoutPath = "/ppt/slideLayouts/slideLayout\(slide.layout.rawValue).xml"
        let stdMasterPath = "/ppt/slideMasters/slideMaster1.xml"
        if package.hasPart(stdLayoutPath) {
            let lay = RenderingLayer(path: stdLayoutPath, package: package)
            let mst = lay?.masterPath.flatMap { RenderingLayer(path: $0, package: package) }
                ?? (package.hasPart(stdMasterPath) ? RenderingLayer(path: stdMasterPath, package: package) : nil)
            return (lay, mst)
        }
        if package.hasPart(stdMasterPath) {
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
        _ rawElement: SlideElement,
        on slide: Slide,
        slideIndex: Int,
        layout: RenderingLayer?,
        master: RenderingLayer?,
        defaultTextStyleXML: SwiftOfficeCore.XMLElement?,
        customStyles: [String: ResolvedTableStylePalette],
        context: inout PackageReader.SlideReadContext
    ) -> SlideElement {
        var element = Self.applyRuntimeSubstitutions(
            rawElement,
            slideNumber: slideIndex + 1,
            customTableStyles: customStyles
        )
        guard let slot = element.renderingPlaceholder else { return element }

        let layoutShape = layout?.matchPlaceholder(slot)
        let rawType = slot.type ?? layoutShape?.placeholder?.attribute(localName: "type") ?? "obj"
        let role: String = switch rawType {
        case "title", "ctrTitle": "title"
        case "dt", "ftr", "sldNum", "hdr": rawType
        default: "body"
        }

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

        switch element {
        case .textBox(var box):
            box.text = Self.styleInheritedPlaceholderBody(
                box.text, bodies: bodies, lists: lists, role: role,
                isTitleSlide: slide.layout == .titleSlide,
                inheritedZeroFrame: inheritedZeroFrame, context: &context
            )
            return .textBox(box)
        case .shape(var shape):
            shape.text = shape.text.map {
                Self.styleInheritedPlaceholderBody(
                    $0, bodies: bodies, lists: lists, role: role,
                    isTitleSlide: slide.layout == .titleSlide,
                    inheritedZeroFrame: inheritedZeroFrame, context: &context
                )
            }
            return .shape(shape)
        default:
            return element
        }
    }
}

// MARK: - Placeholder Body Styling & Runtime Field Substitutions

extension Presentation {
    fileprivate static func styleInheritedPlaceholderBody(
        _ body: TextBody,
        bodies: [SwiftOfficeCore.XMLElement],
        lists: [SwiftOfficeCore.XMLElement],
        role: String,
        isTitleSlide: Bool,
        inheritedZeroFrame: Bool,
        context: inout PackageReader.SlideReadContext
    ) -> TextBody {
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
                }.first ?? (isTitleSlide ? .center : nil)
            }
            if paragraph.style.lineSpacingMultiple == nil {
                paragraph.style.lineSpacingMultiple = properties.lazy.compactMap {
                    parseLineSpacingMultiple($0.firstChild(localName: "lnSpc"))
                }.first
            }
            if paragraph.style.spaceBeforePoints == nil {
                paragraph.style.spaceBeforePoints = properties.lazy.compactMap {
                    parseSpacingPoints($0.firstChild(localName: "spcBef"))
                }.first
            }
            if paragraph.style.spaceAfterPoints == nil {
                paragraph.style.spaceAfterPoints = properties.lazy.compactMap {
                    parseSpacingPoints($0.firstChild(localName: "spcAft"))
                }.first
            }
            if paragraph.style.bullet == .inherited {
                paragraph.style.bullet = resolveInheritedBullet(from: properties)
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
        _ element: SlideElement,
        slideNumber: Int,
        customTableStyles: [String: ResolvedTableStylePalette]
    ) -> SlideElement {
        func updateBody(_ body: inout TextBody) {
            for pIdx in body.paragraphs.indices {
                for rIdx in body.paragraphs[pIdx].runs.indices {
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
