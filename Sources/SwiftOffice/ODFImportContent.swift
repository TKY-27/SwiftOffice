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
            case "object-ole", "applet", "plugin", "floating-frame": report.dropped("Embedded objects")
            case "control": report.dropped("Interactive forms")
            case "forms" where !node.elementChildren.isEmpty: report.dropped("Interactive forms")
            case "tracked-changes" where !node.elementChildren.isEmpty: report.dropped("Revision history")
            case "data-pilot-table": report.dropped("Pivot tables")
            case "scenario": report.dropped("Scenarios")
            case "filter": report.dropped("Filters")
            case "note": report.dropped("Notes")
            case "animation", "animate", "animateMotion", "animateTransform", "transitionFilter", "set", "animations":
                report.dropped("Slide animations or transitions")
            case "audio", "video", "sound": report.dropped("Media playback")
            case "scene": report.dropped("3D scenes")
            case "measure": report.dropped("Dimension annotations")
            case "table-cell", "covered-table-cell":
                if node.elementChildren.filter({ hasLocalName($0, "annotation") }).count > 1 { report.dropped("Additional cell notes") }
            default:
                if sheet && ODTContentReader.isDrawing(node) && name != "frame" { report.dropped("Worksheet drawings") }
                if sheet && name == "text-box" { report.dropped("Worksheet text boxes") }
            }
            stack.append(contentsOf: node.elementChildren)
        }
    }
}
