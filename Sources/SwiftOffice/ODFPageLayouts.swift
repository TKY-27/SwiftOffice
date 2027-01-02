import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender

/// The paper of an OpenDocument file, by the names of its master pages.
struct ODFPageLayouts {
    private var pages: [String: WordPageSetup] = [:]
    private var first: String?

    init() {}

    /// `root` is that of `styles.xml`.
    init(_ root: SwiftOfficeCore.XMLElement) {
        var layouts: [String: SwiftOfficeCore.XMLElement] = [:]
        for styles in root.elementChildren where ["automatic-styles", "styles"].contains(ODFXML.localName(of: styles.name)) {
            for node in styles.elementChildren where ODFXML.hasLocalName(node, "page-layout") {
                guard let name = ODFXML.attr(node, "style:name", local: "name") else { continue }
                layouts[name] = node
            }
        }
        for master in ODFXML.firstChild(root, local: "master-styles")?.elementChildren ?? []
        where ODFXML.hasLocalName(master, "master-page") {
            guard let name = ODFXML.attr(master, "style:name", local: "name") else { continue }
            if first == nil { first = name }
            let layout = ODFXML.attr(master, "style:page-layout-name", local: "page-layout-name").flatMap { layouts[$0] }
            pages[name] = layout.flatMap { Self.page($0, master: master) }
        }
    }

    /// The paper of a master page, or that of the first one.
    func page(of master: String?) -> WordPageSetup? {
        master.flatMap { pages[$0] } ?? first.flatMap { pages[$0] }
    }

    private static func page(_ layout: SwiftOfficeCore.XMLElement, master: SwiftOfficeCore.XMLElement) -> WordPageSetup? {
        guard let properties = ODFXML.firstChild(layout, local: "page-layout-properties") else { return nil }
        func length(_ name: String, in node: SwiftOfficeCore.XMLElement?) -> Double? {
            node.flatMap { ODFXML.parseLengthPoints(ODFXML.attr($0, "fo:" + name, local: name)) }.map { min(1_584, max(0, $0)) }
        }
        guard let width = length("page-width", in: properties), let height = length("page-height", in: properties),
              width >= 1, height >= 1 else { return nil }
        /// Room between the margin and the text, which only pages with a header or footer have. The height in the file includes
        /// the space beside the text. Without dynamic spacing the lines push the text away, so their height is estimated.
        func room(_ story: String, _ side: String) -> Double? {
            let node = ODFXML.firstChild(layout, local: story + "-style").flatMap {
                ODFXML.firstChild($0, local: "header-footer-properties")
            }
            guard let node, let content = ODFXML.firstChild(master, local: story),
                  ODFXML.attr(content, "style:display", local: "display") != "false" else { return nil }
            if let fixed = ODFXML.parseLengthPoints(ODFXML.attr(node, "svg:height", local: "height")) { return min(1_584, max(0, fixed)) }
            let least = length("min-height", in: node) ?? 0
            if ODFXML.attr(node, "style:dynamic-spacing", local: "dynamic-spacing") == "true" { return least }
            let lines = Double(min(20, ODFXML.paragraphs(in: content).count))
            return max(least, lines * 13.8 + (length(side, in: node) ?? 0))
        }
        let all = length("margin", in: properties) ?? 0
        func margin(_ side: String) -> Double { length("margin-" + side, in: properties) ?? all }
        var margins = WordMargins(top: margin("top"), left: margin("left"), bottom: margin("bottom"), right: margin("right"))
        if let room = room("header", "margin-bottom") {
            margins.header = margins.top
            margins.top += room
        }
        if let room = room("footer", "margin-top") {
            margins.footer = margins.bottom
            margins.bottom += room
        }
        // Margins that leave no room for text say nothing.
        guard margins.left + margins.right < width, margins.top + margins.bottom < height else {
            return WordPageSetup(width: width, height: height, margins: WordMargins(top: 0, left: 0, bottom: 0, right: 0))
        }
        return WordPageSetup(width: width, height: height, margins: margins)
    }
}

extension ODFWriterRegistry {
    func pageLayout(_ dims: ODFPageDimensions, name: String, margin: Double) -> SwiftOfficeCore.XMLElement {
        let margins = dims.margins ?? WordMargins(top: margin, left: margin, bottom: margin, right: margin)
        return XMLElement(odfName: "style:page-layout", ["style:name": name], elements: [
            XMLElement(odfName: "style:page-layout-properties", [
                "fo:page-width": ODFXML.formatPoints(dims.widthPt), "fo:page-height": ODFXML.formatPoints(dims.heightPt),
                "style:print-orientation": dims.widthPt > dims.heightPt ? "landscape" : "portrait",
                "fo:margin-top": ODFXML.formatPoints(margins.top), "fo:margin-bottom": ODFXML.formatPoints(margins.bottom),
                "fo:margin-left": ODFXML.formatPoints(margins.left), "fo:margin-right": ODFXML.formatPoints(margins.right)
            ])
        ])
    }
}

extension ODTContentReader {
    func readSections(_ root: XMLElement, pkg: LoadedODFPackage, state: inout ReadState) throws(OfficeError) -> [WordSection] {
        var masters: [String: XMLElement] = [:]
        for master in pkg.masterStyles?.elementChildren ?? [] where master.localName == "master-page" {
            if let name = master.attribute(localName: "name") { masters[name] = master }
        }
        var sections: [WordSection] = []
        var current = state.flow.master
        var nodes: [XMLElement] = []
        func finish() throws(OfficeError) {
            state.report.location = .section(sections.count)
            state.flow = Flow(master: current)
            let container = XMLElement(odfName: "office:text", [:], elements: nodes)
            var section = WordSection(blocks: try parseBlocks(in: container, listStack: [], state: &state))
            if let page = pkg.pageLayouts.page(of: current) { section.pageSetup = page }
            if let current, let master = masters[current], let styles = pkg.masterCatalog {
                let reader = ODTContentReader(pictures: pictures, limits: limits, catalog: styles)
                var pages = [master]
                var seen: Set<String> = [current]
                while let next = pages.last?.attribute(localName: "next-style-name"), seen.insert(next).inserted,
                      let following = masters[next] {
                    pages.append(following)
                }
                let selected = XMLElement(odfName: "office:master-styles", [:], elements: pages)
                try reader.readHeaders(selected, section: &section, state: &state)
            }
            sections.append(section)
            nodes.removeAll(keepingCapacity: true)
        }
        var started = false
        for child in root.elementChildren {
            if ["p", "h", "table", "list"].contains(child.localName) {
                var first = child
                while first.localName == "list", let item = first.firstChild(localName: "list-item"),
                      let block = item.elementChildren.first(where: { ["p", "h", "list"].contains($0.localName) }) {
                    first = block
                }
                let style = first.attribute(localName: "style-name") ?? child.attribute(localName: "style-name")
                let family = child.localName == "table" ? "table" : "paragraph"
                if let name = catalog.resolve(styleName: style, family: family).masterPage, masters[name] != nil, name != current {
                    if started { try finish() }
                    current = name
                    if style == "Start" + name && child.children.isEmpty { started = true; continue }
                }
            }
            if ["p", "h", "table", "list", "section", "frame"].contains(child.localName) { started = true }
            nodes.append(child)
        }
        try finish()
        return sections
    }
}
