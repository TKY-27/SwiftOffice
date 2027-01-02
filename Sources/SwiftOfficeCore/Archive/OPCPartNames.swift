extension OPCPackage {
    /// Includes dangling references so that adding a part cannot give an unrelated link a new target.
    package var reservedPartKeys: Set<String> {
        var keys = Set(partRecords.keys)
        keys.insert("/[content_types].xml")
        keys.insert("/_rels/.rels")
        keys.formUnion(overrideContentTypes.keys.map(Self.canonicalPartKey))
        for (source, links) in relationshipsByPart {
            keys.insert(Self.canonicalPartKey(source))
            for link in links {
                if let target = Self.resolveInternalTarget(of: link, relativeTo: source) {
                    keys.insert(Self.canonicalKey(target))
                }
            }
        }
        return keys
    }

    /// Returns a normalized path. Insert the part before requesting the next one.
    package func unusedPartPath(preferred path: String) -> String {
        let normalized = Self.normalizePartPath(path)
        let candidate = normalized == "/" || Self.sourcePartForRelsEntryPath(normalized) != nil ? "/part.xml" : normalized
        let taken = reservedPartKeys
        guard taken.contains(Self.canonicalKey(candidate)) else { return candidate }
        let file = candidate.split(separator: "/").last ?? ""
        let dot = file.lastIndex(of: ".") ?? candidate.endIndex
        let ending = candidate[dot...]
        var stem = candidate[..<dot]
        while let last = stem.last, last.isASCII && last.isNumber { stem = stem.dropLast() }
        var number = 2
        while taken.contains(Self.canonicalKey("\(stem)\(number)\(ending)")) { number += 1 }
        return "\(stem)\(number)\(ending)"
    }

    /// Office 16.112 opens no file that has a part with a character outside ASCII in its name, escaped or not. Such parts
    /// get a new name here, and everything that leads to them follows.
    func withASCIIPartNames() -> OPCPackage {
        let records = partRecords.filter { !Self.isASCII($0.value.originalPath) }
        guard !records.isEmpty else { return self }
        var result = self
        var taken = reservedPartKeys
        var numbers: [String: Int] = [:]
        var renamed: [String: String] = [:]
        for old in records.keys.sorted() {
            guard let record = records[old] else { continue }
            let (stem, ending) = Self.asciiName(of: Self.normalizePartPath(record.originalPath))
            var number = numbers[stem + ending] ?? 0
            var path = stem + ending
            while !taken.insert(Self.canonicalKey(path)).inserted {
                number += 1
                path = "\(stem)\(number)\(ending)"
            }
            numbers[stem + ending] = number
            renamed[old] = path
            result.partRecords[old] = nil
            result.partRecords[Self.canonicalKey(path)] = PartRecord(originalPath: path, payload: record.payload)
            // An ending that is gone does not name the type any more.
            let type = overrideContentTypes[record.originalPath]
                ?? (ending.isEmpty ? defaultContentTypes[Self.ending(of: record.originalPath)] : nil)
            result.overrideContentTypes[record.originalPath] = nil
            if let type { result.overrideContentTypes[path] = type }
        }
        result.defaultContentTypes = defaultContentTypes.filter { Self.isASCII($0.key) }
        for (source, relationships) in relationshipsByPart {
            let newSource = renamed[Self.canonicalKey(source)]
            if newSource != nil { result.relationshipsByPart[source] = nil }
            result.relationshipsByPart[newSource ?? source] = relationships.map { relationship in
                guard let target = Self.resolveInternalTarget(of: relationship, relativeTo: source), hasPart(target),
                      !relationship.target.hasPrefix("#") else { return relationship }
                let newTarget = renamed[Self.canonicalKey(target)]
                guard newTarget != nil || newSource != nil else { return relationship }
                let fragment = relationship.target.firstIndex(of: "#").map { relationship.target[$0...] } ?? ""
                var updated = relationship
                updated.target = Self.relativeTarget(to: newTarget ?? target, from: newSource ?? source) + fragment
                return updated
            }
        }
        return result
    }

    private static func isASCII(_ text: String) -> Bool { text.utf8.allSatisfy { $0 < 0x80 } }

    private static func ending(of path: String) -> String {
        let name = path.split(separator: "/").last ?? ""
        return name.lastIndex(of: ".").map { name[name.index(after: $0)...].lowercased() } ?? ""
    }

    /// The path with only letters and digits in the parts of it that change, before and from the last dot.
    private static func asciiName(of path: String) -> (stem: String, ending: String) {
        func plain(_ text: Substring) -> String {
            let kept = String(text.filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
            return kept.isEmpty ? "part" : kept
        }
        let segments = path.split(separator: "/")
        let folders = segments.dropLast().map { isASCII(String($0)) ? String($0) : plain($0) }
        let name = segments.last ?? ""
        let ending = ending(of: path)
        let hasEnding = !ending.isEmpty && isASCII(ending)
        let stem = name.lastIndex(of: ".").map { name[..<$0] } ?? name
        let newStem = isASCII(String(stem)) && !stem.isEmpty ? String(stem) : plain(stem)
        return ("/" + (folders + [newStem]).joined(separator: "/"), hasEnding ? "." + ending : "")
    }
}
