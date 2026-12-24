/// Values per part. Part names do not depend on case (ECMA-376 Part 2, 6.2.2.3), so neither do lookups; the last spelling
/// that was stored is kept.
package struct PartDictionary<Value: Sendable>: Sendable, Sequence, ExpressibleByDictionaryLiteral {
    private var entries: [String: (key: String, value: Value)] = [:]

    package init(dictionaryLiteral elements: (String, Value)...) {
        for (path, value) in elements { self[path] = value }
    }

    package init(_ values: [String: Value]) {
        for (path, value) in values { self[path] = value }
    }

    package subscript(path: String) -> Value? {
        get { entries[OPCPackage.canonicalKey(path)]?.value }
        _modify {
            let key = OPCPackage.canonicalKey(path)
            // Taken out while it changes, so that arrays are not copied; drop the tuple before yielding.
            var value = entries.removeValue(forKey: key)?.value
            defer { if let value { entries[key] = (path, value) } }
            yield &value
        }
    }

    package var count: Int { entries.count }
    package var keys: [String] { entries.values.map(\.key) }
    package var values: [Value] { entries.values.map(\.value) }
    var byCanonicalKey: [String: Value] { entries.mapValues(\.value) }

    @discardableResult
    package mutating func removeValue(forKey path: String) -> Value? {
        entries.removeValue(forKey: OPCPackage.canonicalKey(path))?.value
    }

    package mutating func removeAll() { entries.removeAll() }

    package func makeIterator() -> AnyIterator<(key: String, value: Value)> {
        var iterator = entries.values.makeIterator()
        return AnyIterator { iterator.next() }
    }
}

extension PartDictionary: Equatable where Value: Equatable {
    package static func == (lhs: Self, rhs: Self) -> Bool { lhs.byCanonicalKey == rhs.byCanonicalKey }
}
