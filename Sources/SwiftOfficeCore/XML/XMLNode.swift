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

    @inline(__always)
    package var isNamespaceDeclaration: Bool {
        name == "xmlns" || name.hasPrefix("xmlns:")
    }

    @inline(__always)
    package func hasLocalName(_ target: StaticString) -> Bool {
        guard !isNamespaceDeclaration else { return false }
        return XMLNameMatch.hasLocalName(name, target: target)
    }

    @inline(__always)
    package func hasLocalName(_ target: String) -> Bool {
        guard !isNamespaceDeclaration else { return false }
        return XMLNameMatch.hasLocalName(name, target: target)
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

    @inline(__always)
    package func hasLocalName(_ target: StaticString) -> Bool {
        XMLNameMatch.hasLocalName(name, target: target)
    }

    @inline(__always)
    package func hasLocalName(_ target: String) -> Bool {
        XMLNameMatch.hasLocalName(name, target: target)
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
        for attr in attributes where attr.hasLocalName(target) {
            return attr.value
        }
        return nil
    }

    public var elementChildren: [XMLElement] {
        var result: [XMLElement] = []
        for case .element(let el) in children {
            result.append(el)
        }
        return result
    }

    /// Iteratively collects all descendant text nodes without recursive intermediate String allocations.
    public var textContent: String {
        if children.isEmpty {
            return ""
        }
        if children.count == 1, case .text(let single) = children[0] {
            return single
        }
        var result = ""
        var stack: [(list: [XMLChild], index: Int)] = [(children, 0)]
        while !stack.isEmpty {
            let top = stack.count - 1
            let idx = stack[top].index
            if idx >= stack[top].list.count {
                stack.removeLast()
                continue
            }
            stack[top].index = idx + 1
            switch stack[top].list[idx] {
            case .text(let str):
                result.append(str)
            case .element(let el):
                if !el.children.isEmpty {
                    stack.append((el.children, 0))
                }
            }
        }
        return result
    }

    public func firstChild(named target: String) -> XMLElement? {
        for case .element(let el) in children where el.name == target {
            return el
        }
        return nil
    }

    public func firstChild(localName target: String) -> XMLElement? {
        for case .element(let el) in children where el.hasLocalName(target) {
            return el
        }
        return nil
    }

    public func children(named target: String) -> [XMLElement] {
        var result: [XMLElement] = []
        for case .element(let el) in children where el.name == target {
            result.append(el)
        }
        return result
    }

    public func children(localName target: String) -> [XMLElement] {
        var result: [XMLElement] = []
        for case .element(let el) in children where el.hasLocalName(target) {
            result.append(el)
        }
        return result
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

private enum XMLNameMatch {
    @inline(__always)
    static func hasLocalName(_ fullName: String, target: StaticString) -> Bool {
        let targetLen = target.utf8CodeUnitCount
        var copy = fullName
        return copy.withUTF8 { utf8 in
            var localStart = 0
            for idx in 0..<utf8.count where utf8[idx] == 0x3A {
                localStart = idx + 1
                break
            }
            let len = utf8.count - localStart
            guard len == targetLen else { return false }
            return target.withUTF8Buffer { targetBuf in
                for offset in 0..<len where utf8[localStart + offset] != targetBuf[offset] {
                    return false
                }
                return true
            }
        }
    }

    @inline(__always)
    static func hasLocalName(_ fullName: String, target: String) -> Bool {
        var lhs = fullName
        var rhs = target
        return lhs.withUTF8 { utf8 in
            var localStart = 0
            for idx in 0..<utf8.count where utf8[idx] == 0x3A {
                localStart = idx + 1
                break
            }
            let len = utf8.count - localStart
            return rhs.withUTF8 { targetBuf in
                guard len == targetBuf.count else { return false }
                for offset in 0..<len where utf8[localStart + offset] != targetBuf[offset] {
                    return false
                }
                return true
            }
        }
    }
}
