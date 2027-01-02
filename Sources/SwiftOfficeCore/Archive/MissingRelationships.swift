import Foundation

extension OPCPackage {
    /// A warning for each part whose XML names a relationship that the part does not have. Some real files have such
    /// parts and still open, so it is not an error.
    ///
    /// Scan large parts for potential references before building a tree, since worksheets can be very large.
    package func missingRelationshipIssues(code: String, limits: SecurityLimits) -> [ValidationIssue] {
        partPaths.sorted().compactMap { path in
            // Without `+xml` it can be any XML that somebody stored in the file, such as a piece of another document.
            guard let type = contentType(forPart: path)?.lowercased(), type.hasSuffix("+xml") || type.hasSuffix("vmldrawing") else {
                return nil
            }
            let known = Set(relationships(for: path).map(\.id))
            let root: XMLElement
            do throws(OfficeError) {
                guard let data = try partData(path, limits: limits) else { throw .missingPart(path) }
                guard data.count <= 65_536 || data.canNameRelationship(exceptFor: known) else { return nil }
                root = try XMLTreeParser.parse(data, partName: path, limits: limits).root
            } catch {
                return ValidationIssue(
                    severity: .warning, code: code + "_CHECK_FAILED", location: .part(path),
                    message: "Could not check relationship references. \(error)"
                )
            }
            var missing: [String] = []
            root.collectRelationshipReferences(exceptFor: known, into: &missing)
            guard !missing.isEmpty else { return nil }
            let names = missing.prefix(5).joined(separator: ", ") + (missing.count > 5 ? " and \(missing.count - 5) more" : "")
            return ValidationIssue(
                severity: .warning, code: code, location: .part(path),
                message: "In the file that was read, the part names relationships that it does not have: \(names). "
                    + "What they stood for, such as a picture or a link, is missing."
            )
        }
    }
}

extension XMLAttribute {
    /// Whether this is an attribute such as `r:id` or `r:embed`, which names a relationship of its part.
    package func namesRelationship(in scope: [String: String]) -> Bool {
        guard let prefix, let address = scope[prefix], !value.isEmpty else { return false }
        return OPCPackage.transitionalAddress(address) == OPCNamespaces.relationships
    }
}

private extension XMLElement {
    func collectRelationshipReferences(exceptFor known: Set<String>, scope outer: [String: String] = [:], into found: inout [String]) {
        let scope = MarkupCompatibility.collectNamespaces(on: self, inheriting: outer)
        for attribute in attributes where attribute.namesRelationship(in: scope) {
            if !known.contains(attribute.value), !found.contains(attribute.value) { found.append(attribute.value) }
        }
        for child in elementChildren { child.collectRelationshipReferences(exceptFor: known, scope: scope, into: &found) }
    }
}

private extension Data {
    /// Whether the bytes look as if an attribute named a relationship other than `known`. Text and comments can look
    /// like that too.
    func canNameRelationship(exceptFor known: Set<String>) -> Bool {
        // UTF-16 with or without a byte order mark.
        if let first, first >= 0xFE || prefix(2).contains(0) { return true }
        return withUnsafeBytes { bytes in
            var prefixes: [[UInt8]] = []
            var encodedNamespace = false
            bytes.visitPrefixedAttributes { prefix, name, value in
                guard prefix.elementsEqual("xmlns".utf8), !prefixes.contains(where: { $0.elementsEqual(name) }) else { return }
                if value.contains(0x26) { encodedNamespace = true }
                let address = OPCPackage.transitionalAddress(String(decoding: value, as: UTF8.self))
                if address == OPCNamespaces.relationships { prefixes.append(Array(name)) }
            }
            if encodedNamespace { return true }
            guard !prefixes.isEmpty else { return false }
            var hasSuspect = false
            bytes.visitPrefixedAttributes { prefix, _, value in
                guard !hasSuspect, !value.isEmpty, prefixes.contains(where: { $0.elementsEqual(prefix) }) else { return }
                hasSuspect = !known.contains(String(decoding: value, as: UTF8.self))
            }
            return hasSuspect
        }
    }
}

private extension UnsafeRawBufferPointer {
    typealias Bytes = Slice<UnsafeRawBufferPointer>

    /// Calls `visit` for everything that looks like `prefix:name="value"`.
    func visitPrefixedAttributes(_ visit: (_ prefix: Bytes, _ name: Bytes, _ value: Bytes) -> Void) {
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }
        func endsName(_ byte: UInt8) -> Bool {
            // " ' / : < = >
            isSpace(byte) || byte == 0x22 || byte == 0x27 || byte == 0x2F || byte == 0x3A || (0x3C...0x3E).contains(byte)
        }
        for colon in indices where self[colon] == 0x3A {
            var start = colon
            while start > 0, !endsName(self[start - 1]) { start -= 1 }
            guard start > 0, start < colon, isSpace(self[start - 1]) else { continue }
            var nameEnd = colon + 1
            while nameEnd < count, !endsName(self[nameEnd]) { nameEnd += 1 }
            var next = nameEnd
            while next < count, isSpace(self[next]) { next += 1 }
            guard next < count, self[next] == 0x3D else { continue }
            next += 1
            while next < count, isSpace(self[next]) { next += 1 }
            guard next < count, self[next] == 0x22 || self[next] == 0x27 else { continue }
            var end = next + 1
            while end < count, self[end] != self[next], self[end] != 0x3C { end += 1 }
            visit(self[start..<colon], self[(colon + 1)..<nameEnd], self[(next + 1)..<end])
        }
    }
}
