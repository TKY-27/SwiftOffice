import Foundation

public struct XMLAttribute: Sendable, Hashable, Codable {
    public var name: String
    public var value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }

    public var localName: String {
        guard let colon = name.firstIndex(of: ":") else { return name }
        return String(name[name.index(after: colon)...])
    }

    public var prefix: String? {
        guard let colon = name.firstIndex(of: ":") else { return nil }
        return String(name[..<colon])
    }
}

public enum XMLChild: Sendable, Hashable, Codable {
    case element(XMLElement)
    case text(String)
}

public struct XMLElement: Sendable, Hashable, Codable {
    public var name: String
    public var attributes: [XMLAttribute]
    public var children: [XMLChild]

    public init(
        _ name: String,
        attributes: [XMLAttribute] = [],
        children: [XMLChild] = []
    ) {
        self.name = name
        self.attributes = attributes
        self.children = children
    }

    public init(
        _ name: String,
        _ attributes: [(String, String)],
        elements: [XMLElement] = []
    ) {
        self.name = name
        self.attributes = attributes.map { XMLAttribute($0.0, $0.1) }
        self.children = elements.map { .element($0) }
    }

    public init(
        _ name: String,
        elements: [XMLElement]
    ) {
        self.name = name
        self.attributes = []
        self.children = elements.map { .element($0) }
    }

    public init(
        _ name: String,
        _ attributes: [(String, String)] = [],
        text: String
    ) {
        self.name = name
        self.attributes = attributes.map { XMLAttribute($0.0, $0.1) }
        self.children = text.isEmpty ? [] : [.text(text)]
    }

    public var localName: String {
        guard let colon = name.firstIndex(of: ":") else { return name }
        return String(name[name.index(after: colon)...])
    }

    public var prefix: String? {
        guard let colon = name.firstIndex(of: ":") else { return nil }
        return String(name[..<colon])
    }

    public subscript(attribute attrName: String) -> String? {
        get {
            attributes.first(where: { $0.name == attrName })?.value
        }
        set {
            if let index = attributes.firstIndex(where: { $0.name == attrName }) {
                if let newValue {
                    attributes[index].value = newValue
                } else {
                    attributes.remove(at: index)
                }
            } else if let newValue {
                attributes.append(XMLAttribute(attrName, newValue))
            }
        }
    }

    public func attribute(localName target: String) -> String? {
        attributes.first(where: { $0.localName == target })?.value
    }

    public var elementChildren: [XMLElement] {
        children.compactMap { child in
            if case .element(let el) = child { return el }
            return nil
        }
    }

    public var textContent: String {
        var result = ""
        for child in children {
            switch child {
            case .text(let s):
                result.append(s)
            case .element(let el):
                result.append(el.textContent)
            }
        }
        return result
    }

    public func firstChild(named target: String) -> XMLElement? {
        for child in children {
            if case .element(let el) = child, el.name == target {
                return el
            }
        }
        return nil
    }

    public func firstChild(localName target: String) -> XMLElement? {
        for child in children {
            if case .element(let el) = child, el.localName == target {
                return el
            }
        }
        return nil
    }

    public func children(named target: String) -> [XMLElement] {
        elementChildren.filter { $0.name == target }
    }

    public func children(localName target: String) -> [XMLElement] {
        elementChildren.filter { $0.localName == target }
    }

    public mutating func append(_ element: XMLElement) {
        children.append(.element(element))
    }
}

public struct XMLDocument: Sendable, Hashable, Codable {
    public var root: XMLElement
    public var standalone: Bool

    public init(root: XMLElement, standalone: Bool = true) {
        self.root = root
        self.standalone = standalone
    }
}
