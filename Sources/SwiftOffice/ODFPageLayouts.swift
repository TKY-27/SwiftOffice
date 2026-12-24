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
