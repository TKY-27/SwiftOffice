import Foundation

/// Big-endian numbers of a font table. Fonts are untrusted: whatever lies outside of the table reads as 0,
/// which every caller treats as "nothing there".
struct FontTableBytes: Sendable {
    private let bytes: [UInt8]

    init(_ data: Data) { bytes = [UInt8](data) }

    var isEmpty: Bool { bytes.isEmpty }

    func u16(_ offset: Int) -> Int {
        guard offset >= 0, offset < bytes.count - 1 else { return 0 }
        return Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
    }

    func i16(_ offset: Int) -> Int { Int(Int16(truncatingIfNeeded: u16(offset))) }
    /// The offset stored at `position`. One that leaves the table leads to its end, where everything reads as 0.
    func offset32(_ position: Int) -> Int { Int(min(tag(position), UInt32(clamping: bytes.count))) }

    func tag(_ offset: Int) -> UInt32 { UInt32(u16(offset)) << 16 | UInt32(u16(offset + 2)) }

    /// Position in a coverage table, or `nil` for glyphs that the lookup leaves alone.
    func coverage(_ table: Int, of glyph: UInt16) -> Int? {
        let (glyph, count) = (Int(glyph), u16(table + 2))
        var (low, high) = (0, count)
        switch u16(table) {
        case 1:
            while low < high {
                let middle = (low + high) / 2
                let value = u16(table + 4 + middle * 2)
                if value == glyph { return middle }
                if value < glyph { low = middle + 1 } else { high = middle }
            }
        case 2:
            while low < high {
                let middle = (low + high) / 2
                let range = table + 4 + middle * 6
                if glyph < u16(range) {
                    high = middle
                } else if glyph > u16(range + 2) {
                    low = middle + 1
                } else {
                    return u16(range + 4) + glyph - u16(range)
                }
            }
        default: break
        }
        return nil
    }

    /// The class of a glyph; 0 for those that the table does not list.
    func glyphClass(_ table: Int, of glyph: UInt16) -> Int {
        let glyph = Int(glyph)
        switch u16(table) {
        case 1:
            let index = glyph - u16(table + 2)
            return index >= 0 && index < u16(table + 4) ? u16(table + 6 + index * 2) : 0
        case 2:
            var (low, high) = (0, u16(table + 2))
            while low < high {
                let middle = (low + high) / 2
                let range = table + 4 + middle * 6
                if glyph < u16(range) {
                    high = middle
                } else if glyph > u16(range + 2) {
                    low = middle + 1
                } else {
                    return u16(range + 4)
                }
            }
            return 0
        default: return 0
        }
    }
}

/// `GDEF`: what kind of glyph each one is.
struct GlyphDefinitions: Sendable {
    static let mark = 3

    private let bytes: FontTableBytes
    private let classes: Int
    private let attachmentClasses: Int
    private let markSets: Int

    var hasClasses: Bool { classes != 0 }

    init(_ data: Data?) {
        bytes = FontTableBytes(data ?? Data())
        classes = bytes.u16(4)
        attachmentClasses = bytes.u16(10)
        markSets = bytes.u16(2) >= 2 ? bytes.u16(12) : 0
    }

    /// 1 base, 2 ligature, 3 mark, 4 component; 0 unknown.
    func kind(of glyph: UInt16) -> Int { classes == 0 ? 0 : bytes.glyphClass(classes, of: glyph) }

    func attachmentClass(of glyph: UInt16) -> Int { attachmentClasses == 0 ? 0 : bytes.glyphClass(attachmentClasses, of: glyph) }

    func isInMarkSet(_ set: Int, _ glyph: UInt16) -> Bool {
        guard markSets != 0, set < bytes.u16(markSets + 2) else { return false }
        return bytes.coverage(markSets + bytes.offset32(markSets + 4 + set * 4), of: glyph) != nil
    }
}

/// `GSUB` or `GPOS`: scripts, features and lookups.
struct OpenTypeLayoutTable: Sendable {
    struct Lookup: Sendable {
        let type: Int
        let flag: Int
        let markSet: Int
        let subtables: [Int]
    }

    let bytes: FontTableBytes
    let lookups: [Lookup]
    private let scriptList: Int
    private let featureList: Int

    /// `extensionType` is the lookup type that only points to a subtable of another type.
    init?(_ data: Data?, extensionType: Int) {
        guard let data, data.count >= 10 else { return nil }
        let bytes = FontTableBytes(data)
        guard bytes.u16(0) == 1 else { return nil }
        self.bytes = bytes
        scriptList = bytes.u16(4)
        featureList = bytes.u16(6)
        let list = bytes.u16(8)
        // Every lookup takes at least 8 bytes and every subtable 2, which bounds hostile counts.
        var subtableBudget = data.count / 2
        lookups = (0..<min(bytes.u16(list), data.count / 8)).map { index in
            let table = list + bytes.u16(list + 2 + index * 2)
            var type = bytes.u16(table)
            let count = min(bytes.u16(table + 4), max(0, subtableBudget))
            subtableBudget -= count
            var subtables = (0..<count).map { table + bytes.u16(table + 6 + $0 * 2) }
            if type == extensionType, let first = subtables.first {
                type = bytes.u16(first + 2)
                subtables = subtables.map { $0 + bytes.offset32($0 + 4) }
            }
            let flag = bytes.u16(table + 2)
            return Lookup(type: type, flag: flag, markSet: flag & 0x10 == 0 ? -1 : bytes.u16(table + 6 + count * 2), subtables: subtables)
        }
    }

    private func script(_ tag: UInt32) -> Int? {
        (0..<bytes.u16(scriptList)).first { bytes.tag(scriptList + 2 + $0 * 6) == tag }
            .map { scriptList + bytes.u16(scriptList + 6 + $0 * 6) }
    }

    func hasScript(_ tag: UInt32) -> Bool { script(tag) != nil }

    /// Offset of the first language system that the scripts have: for each of them that of the language, or else its default.
    private func languageSystem(scripts: [UInt32], language: UInt32?) -> Int? {
        for script in scripts.lazy.compactMap(script) {
            let count = bytes.u16(script + 2)
            let own = language.flatMap { tag in (0..<count).first { bytes.tag(script + 4 + $0 * 6) == tag } }
            let offset = own.map { bytes.u16(script + 8 + $0 * 6) } ?? bytes.u16(script)
            if offset != 0 { return script + offset }
        }
        return nil
    }

    /// The lookups of the features that a script has in a language, by feature tag. Tag 0 holds the required feature.
    func features(scripts: [UInt32], language: UInt32?) -> [UInt32: [Int]] {
        guard let system = languageSystem(scripts: scripts, language: language) else { return [:] }
        var result: [UInt32: [Int]] = [:]
        func add(_ index: Int, as tag: UInt32?) {
            guard index < bytes.u16(featureList) else { return }
            let record = featureList + 2 + index * 6
            let table = featureList + bytes.u16(record + 4)
            let count = min(bytes.u16(table + 2), lookups.count)
            result[tag ?? bytes.tag(record), default: []] += (0..<count).map { bytes.u16(table + 4 + $0 * 2) }
        }
        let required = bytes.u16(system + 2)
        if required != 0xFFFF { add(required, as: 0) }
        for index in 0..<min(bytes.u16(system + 4), 512) { add(bytes.u16(system + 6 + index * 2), as: nil) }
        return result
    }
}

extension UInt32 {
    /// An OpenType tag such as `init`, padded with spaces.
    init(tag: StaticString) {
        self = tag.withUTF8Buffer { bytes in
            (0..<4).reduce(0) { $0 << 8 | UInt32($1 < bytes.count ? bytes[$1] : 0x20) }
        }
    }
}
