import SwiftOfficeCore

extension ODFXML {
    /// Cells, notes and presentation text boxes can wrap their paragraphs in sections and nested lists.
    static func paragraphs(in root: XMLElement) -> [XMLElement] {
        var result: [XMLElement] = []
        var stack = Array(root.elementChildren.reversed())
        while let node = stack.popLast() {
            switch localName(of: node.name) {
            case "p", "h": result.append(node)
            case "section", "list", "list-header", "list-item", "numbered-paragraph", "index-body", "index-title",
                 "table-of-content", "illustration-index", "table-index", "object-index", "user-index",
                 "alphabetical-index", "bibliography":
                stack.append(contentsOf: node.elementChildren.reversed())
            default: break
            }
        }
        return result
    }

    static func reportOmissions(in root: XMLElement, sheet: Bool, report: ConversionIssues) {
        var stack = [root]
        while let node = stack.popLast() {
            let name = localName(of: node.name)
            switch name {
            case "object", "object-ole", "applet", "plugin", "floating-frame": report.dropped("Embedded objects")
            case "control": report.dropped("Interactive forms")
            case "forms" where !node.elementChildren.isEmpty: report.dropped("Interactive forms")
            case "tracked-changes" where !node.elementChildren.isEmpty: report.dropped("Revision history")
            case "content-validation": report.dropped("Data validation")
            case "conditional-format": report.dropped("Conditional formatting")
            case "data-pilot-table": report.dropped("Pivot tables")
            case "scenario": report.dropped("Scenarios")
            case "filter": report.dropped("Filters")
            case "note": report.dropped("Notes")
            case "annotation" where !sheet: report.dropped("Slide comments")
            case "animation", "animate", "animateMotion", "animateTransform", "transitionFilter", "set", "animations":
                report.dropped("Slide animations or transitions")
            case "audio", "video", "sound": report.dropped("Media playback")
            case "scene": report.dropped("3D scenes")
            case "connector", "line", "measure": report.dropped("Drawing appearance")
            case "image" where sheet: report.dropped("Worksheet pictures")
            case "table-cell", "covered-table-cell":
                if node.elementChildren.filter({ hasLocalName($0, "annotation") }).count > 1 { report.dropped("Additional cell notes") }
                if !sheet, let count = attr(node, "table:number-columns-repeated", local: "number-columns-repeated"), count != "1" {
                    report.dropped("Repeated table cells")
                }
            case "table-row" where !sheet:
                if let count = attr(node, "table:number-rows-repeated", local: "number-rows-repeated"), count != "1" {
                    report.dropped("Repeated table rows")
                }
            default:
                if sheet && ODTContentReader.isDrawing(node) && name != "frame" { report.dropped("Worksheet drawings") }
                if sheet && name == "text-box" { report.dropped("Worksheet text boxes") }
            }
            stack.append(contentsOf: node.elementChildren)
        }
    }
}
