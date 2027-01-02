import SwiftOfficeCore
import SwiftOfficeRender

/// The two placeholders whose text is also a property of the slide.
package enum SlideTextRole: Sendable {
    case title, subtitle

    init?(_ placeholder: PlaceholderDescriptor?) {
        guard let placeholder else { return nil }
        switch placeholder.kind {
        case .title, .centeredTitle: self = .title
        case .subtitle: self = .subtitle
        case nil, .body, .content:
            guard placeholder.index == 1 else { return nil }
            self = .subtitle
        default: return nil
        }
    }
}

extension Slide {
    /// A convenience title or subtitle needs its own text box when the layout has no matching slot.
    func explicitPlaceholderFrame(for role: SlideTextRole, size: OfficeSize) -> OfficeFrame? {
        switch role {
        case .title: layout == .blank ? layout.defaultTitleFrame(for: size) : nil
        case .subtitle: layout == .blank || layout == .titleOnly ? layout.defaultContentFrame(for: size) : nil
        }
    }

    /// The element that holds the text of a role. If there are several, the first one with text.
    package func elementIndex(of role: SlideTextRole) -> Int? {
        let found = elements.indices.filter { elements[$0].textRole == role }
        return found.first { !elements[$0].roleText.isEmpty } ?? found.first
    }

    func text(of role: SlideTextRole, stored: String?) -> String? {
        guard let index = elementIndex(of: role) else { return stored }
        let text = elements[index].roleText
        return text.isEmpty ? nil : text
    }

    mutating func setText(_ text: String?, of role: SlideTextRole, stored: WritableKeyPath<Slide, String?>) {
        if let index = elementIndex(of: role) {
            if elements[index].roleText != text ?? "" { elements[index].setRoleText(text ?? "", role) }
        } else {
            self[keyPath: stored] = text
        }
    }
}

extension PageElement {
    var textRole: SlideTextRole? {
        switch self {
        case .textBox(let box): SlideTextRole(box.placeholder)
        case .shape(let shape): SlideTextRole(shape.placeholder)
        case .preserved(let preserved): preserved.xml.textRole
        default: nil
        }
    }

    fileprivate var roleText: String {
        switch self {
        case .textBox(let box): box.text.plainText
        case .shape(let shape): shape.text?.plainText ?? ""
        case .preserved(let preserved): TemplateExtractor.extractPreservedXMLText(preserved.xml)
        default: ""
        }
    }

    fileprivate mutating func setRoleText(_ text: String, _ role: SlideTextRole) {
        switch self {
        case .textBox(var box):
            box.text = box.text.replacingText(with: text)
            self = .textBox(box)
        case .shape(var shape):
            shape.text = (shape.text ?? TextBody(paragraphs: [])).replacingText(with: text)
            self = .shape(shape)
        case .preserved(var preserved):
            preserved.xml.replaceText(of: role, with: text)
            for index in preserved.fallbackElements.indices where preserved.fallbackElements[index].textRole == role {
                preserved.fallbackElements[index].setRoleText(text, role)
            }
            self = .preserved(preserved)
        default:
            break
        }
    }
}

extension SwiftOfficeCore.XMLElement {
    /// The role of a shape, or of the first shape in alternate content.
    var textRole: SlideTextRole? {
        switch localName {
        case "sp":
            let node = firstChild(localName: "nvSpPr")?.firstChild(localName: "nvPr")?.firstChild(localName: "ph")
            return SlideTextRole(PackageReader.parsePlaceholderDescriptor(node))
        case "AlternateContent":
            return elementChildren.lazy.compactMap { $0.elementChildren.first?.textRole }.first
        default:
            return nil
        }
    }

    /// Writes the text into every version of the shape.
    fileprivate mutating func replaceText(of role: SlideTextRole, with text: String) {
        guard localName == "sp" else {
            mapElements { $0.replaceText(of: role, with: text) }
            return
        }
        guard textRole == role, let index = childIndex("txBody"), case .element(var body) = children[index] else { return }
        body.replaceParagraphs(with: text)
        children[index] = .element(body)
    }
}

extension Slide {
    enum PlaceholderKey: Hashable, Sendable {
        case shape(UInt32)
        case role(SlideTextRole)
        case slot(PlaceholderDescriptor)

        init(_ slot: PlaceholderDescriptor, id: UInt32?) {
            if let id {
                self = .shape(id)
            } else if let role = SlideTextRole(slot) {
                self = .role(role)
            } else {
                self = .slot(slot)
            }
        }
    }

    /// Zero, top and horizontal can all be explicit values in the file.
    struct PlaceholderSource: Sendable {
        let transform: SwiftOfficeCore.XMLElement?
        let bodyProperties: SwiftOfficeCore.XMLElement?

        init(_ shape: SwiftOfficeCore.XMLElement) {
            transform = shape.firstChild(localName: "spPr")?.firstChild(localName: "xfrm")
            bodyProperties = shape.firstChild(localName: "txBody")?.firstChild(localName: "bodyPr")
        }

        func applyingGeometry(to inherited: OfficeFrame) -> OfficeFrame {
            var frame = inherited
            let off = transform?.firstChild(localName: "off")
            let ext = transform?.firstChild(localName: "ext")
            if let x = off?[attribute: "x"].flatMap(Int64.init) { frame.x = .emu(x) }
            if let y = off?[attribute: "y"].flatMap(Int64.init) { frame.y = .emu(y) }
            if let cx = ext?[attribute: "cx"].flatMap(Int64.init) { frame.width = .emu(cx) }
            if let cy = ext?[attribute: "cy"].flatMap(Int64.init) { frame.height = .emu(cy) }
            return frame
        }
    }
}
