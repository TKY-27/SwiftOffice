import Foundation

/// A glyph while its run is shaped, in font units.
struct ShaperGlyph {
    var id: UInt16
    /// Index of the first character it stands for.
    var cluster: Int
    /// Features that apply to it.
    var mask: UInt32
    var kind: Int
    /// Ligature that it is, or belongs to as a mark; 0 for none.
    var ligature = 0
    /// Of a mark, the part of the ligature it stands on, counted from 1.
    var component = 0
    /// Of a ligature, how many parts it has.
    var componentCount = 1
    var advance = 0
    var x = 0
    var y = 0
    /// The glyph that it is attached to, as a distance in the run; 0 for none.
    var attachment = 0
    var isCursive = false

    // What the order of a syllable depends on, see `SyllableLayout`.
    var category = SyllableKind.other
    var place = SyllablePlace.end
    var syllable = 0
    var isSubstituted = false
    var isLigated = false
    var isMultiplied = false

    /// Made of several glyphs, and not one of the glyphs that such a one was taken apart to.
    var isMerged: Bool { isLigated && !isMultiplied }
    /// The category of a glyph that still looks like its character.
    var shownCategory: SyllableKind { isLigated ? .other : category }

    init(id: UInt16, cluster: Int, mask: UInt32, kind: Int) {
        self.id = id
        self.cluster = cluster
        self.mask = mask
        self.kind = kind
    }
}

/// Applies the lookups of a font to one run of glyphs in reading order (OpenType 1.9, GSUB and GPOS).
struct GlyphShaper {
    static let allGlyphs: UInt32 = 1

    private enum Stage { case substitution, positioning }
    private struct Match { var positions: [Int]; var end: Int }

    var glyphs: [ShaperGlyph]
    private let definitions: GlyphDefinitions
    private let isRightToLeft: Bool
    private var nextLigature = 1
    /// Work left for the run. Real fonts use a small part of it; what a hostile one asks beyond that is not applied.
    private var budget: Int
    private let lengthLimit: Int
    /// The lookup that is being applied only sees the syllable it is in.
    private var staysInSyllable = false

    init(_ glyphs: [ShaperGlyph], definitions: GlyphDefinitions, isRightToLeft: Bool) {
        self.glyphs = glyphs
        self.definitions = definitions
        self.isRightToLeft = isRightToLeft
        budget = 40_000 + glyphs.count * 20_000
        lengthLimit = glyphs.count * 8 + 32
    }

    mutating func substitute(_ index: Int, mask: UInt32, staysInSyllable: Bool = false, in table: OpenTypeLayoutTable) {
        self.staysInSyllable = staysInSyllable
        run(index, mask: mask, in: table, stage: .substitution)
    }

    mutating func position(_ index: Int, mask: UInt32, in table: OpenTypeLayoutTable) {
        staysInSyllable = false
        run(index, mask: mask, in: table, stage: .positioning)
    }

    private mutating func run(_ index: Int, mask: UInt32, in table: OpenTypeLayoutTable, stage: Stage) {
        guard table.lookups.indices.contains(index) else { return }
        let lookup = table.lookups[index]
        if stage == .substitution, lookup.type == 8 {
            for position in glyphs.indices.reversed() where glyphs[position].mask & mask != 0 && !isIgnored(position, lookup) {
                _ = apply(lookup, at: position, in: table, stage: stage, depth: 0)
            }
            return
        }
        var position = 0
        while position < glyphs.count, budget > 0 {
            let count = glyphs.count
            if glyphs[position].mask & mask != 0, !isIgnored(position, lookup),
               let next = apply(lookup, at: position, in: table, stage: stage, depth: 0) {
                // A lookup may also delete the glyph.
                position = glyphs.count < count && next == position ? position : max(next, position + 1)
            } else {
                position += 1
            }
        }
    }

    // MARK: Skipped glyphs

    private func isIgnored(_ position: Int, _ lookup: OpenTypeLayoutTable.Lookup) -> Bool {
        guard lookup.flag & 0xFF1E != 0 else { return false }
        let glyph = glyphs[position]
        switch glyph.kind {
        case 1: return lookup.flag & 2 != 0
        case 2: return lookup.flag & 4 != 0
        case GlyphDefinitions.mark:
            if lookup.flag & 8 != 0 { return true }
            if lookup.markSet >= 0 { return !definitions.isInMarkSet(lookup.markSet, glyph.id) }
            let wanted = lookup.flag >> 8
            return wanted != 0 && definitions.attachmentClass(of: glyph.id) != wanted
        default: return false
        }
    }

    private func isReachable(_ index: Int, from position: Int) -> Bool {
        !staysInSyllable || glyphs[index].syllable == glyphs[position].syllable
    }

    private mutating func next(after position: Int, _ lookup: OpenTypeLayoutTable.Lookup) -> Int? {
        var index = position + 1
        while index < glyphs.count, isReachable(index, from: position) {
            budget -= 1
            if !isIgnored(index, lookup) { return index }
            index += 1
        }
        return nil
    }

    private mutating func previous(before position: Int, _ lookup: OpenTypeLayoutTable.Lookup) -> Int? {
        var index = position - 1
        while index >= 0, isReachable(index, from: position) {
            budget -= 1
            if !isIgnored(index, lookup) { return index }
            index -= 1
        }
        return nil
    }

    // MARK: Lookups

    /// Applies the first subtable that matches at `position`, and returns where to go on.
    private mutating func apply(
        _ lookup: OpenTypeLayoutTable.Lookup, at position: Int, in table: OpenTypeLayoutTable, stage: Stage, depth: Int
    ) -> Int? {
        for subtable in lookup.subtables {
            budget -= 1
            guard budget > 0 else { return nil }
            let next: Int? = switch (stage, lookup.type) {
            case (.substitution, 1): substituteSingle(subtable, at: position, table.bytes)
            case (.substitution, 2): substituteMultiple(subtable, at: position, table.bytes)
            case (.substitution, 3): substituteAlternate(subtable, at: position, table.bytes)
            case (.substitution, 4): substituteLigature(subtable, at: position, lookup, table.bytes)
            case (.substitution, 5), (.positioning, 7):
                applyContext(subtable, at: position, lookup, in: table, stage: stage, depth: depth)
            case (.substitution, 6), (.positioning, 8):
                applyChain(subtable, at: position, lookup, in: table, stage: stage, depth: depth)
            case (.substitution, 8): substituteReverse(subtable, at: position, lookup, table.bytes)
            case (.positioning, 1): positionSingle(subtable, at: position, table.bytes)
            case (.positioning, 2): positionPair(subtable, at: position, lookup, table.bytes)
            case (.positioning, 3): attachCursive(subtable, at: position, lookup, table.bytes)
            case (.positioning, 4), (.positioning, 5), (.positioning, 6):
                attachMark(subtable, at: position, lookup, table.bytes)
            default: nil
            }
            if let next { return next }
        }
        return nil
    }

    private mutating func replace(_ position: Int, with glyph: Int) {
        glyphs[position].id = UInt16(truncatingIfNeeded: glyph)
        glyphs[position].isSubstituted = true
        if definitions.hasClasses { glyphs[position].kind = definitions.kind(of: glyphs[position].id) }
    }
}

// MARK: - Substitution

extension GlyphShaper {
    private mutating func substituteSingle(_ table: Int, at position: Int, _ bytes: FontTableBytes) -> Int? {
        guard let index = bytes.coverage(table + bytes.u16(table + 2), of: glyphs[position].id) else { return nil }
        if bytes.u16(table) == 1 {
            replace(position, with: Int(glyphs[position].id) + bytes.i16(table + 4))
        } else {
            guard index < bytes.u16(table + 4) else { return nil }
            replace(position, with: bytes.u16(table + 6 + index * 2))
        }
        return position + 1
    }

    private mutating func substituteMultiple(_ table: Int, at position: Int, _ bytes: FontTableBytes) -> Int? {
        guard let index = bytes.coverage(table + bytes.u16(table + 2), of: glyphs[position].id), index < bytes.u16(table + 4)
        else { return nil }
        let sequence = table + bytes.u16(table + 6 + index * 2)
        let count = bytes.u16(sequence)
        guard glyphs.count + count <= lengthLimit else { return nil }
        let original = glyphs[position]
        glyphs.replaceSubrange(position...position, with: Array(repeating: original, count: count))
        for part in 0..<count {
            replace(position + part, with: bytes.u16(sequence + 2 + part * 2))
            if count > 1 { glyphs[position + part].isMultiplied = true }
        }
        return position + count
    }

    private mutating func substituteAlternate(_ table: Int, at position: Int, _ bytes: FontTableBytes) -> Int? {
        guard let index = bytes.coverage(table + bytes.u16(table + 2), of: glyphs[position].id), index < bytes.u16(table + 4)
        else { return nil }
        let set = table + bytes.u16(table + 6 + index * 2)
        guard bytes.u16(set) > 0 else { return nil }
        replace(position, with: bytes.u16(set + 2))
        return position + 1
    }

    private mutating func substituteLigature(
        _ table: Int, at position: Int, _ lookup: OpenTypeLayoutTable.Lookup, _ bytes: FontTableBytes
    ) -> Int? {
        guard let index = bytes.coverage(table + bytes.u16(table + 2), of: glyphs[position].id), index < bytes.u16(table + 4)
        else { return nil }
        let set = table + bytes.u16(table + 6 + index * 2)
        for candidate in 0..<bytes.u16(set) {
            budget -= 1
            guard budget > 0 else { return nil }
            let ligature = set + bytes.u16(set + 2 + candidate * 2)
            let count = bytes.u16(ligature + 2)
            guard count > 0, count <= 64 else { continue }
            var positions = [position]
            for part in 1..<max(1, count) {
                guard let next = next(after: positions[part - 1], lookup),
                      Int(glyphs[next].id) == bytes.u16(ligature + 2 + part * 2) else { break }
                positions.append(next)
            }
            guard positions.count == count else { continue }
            join(positions, into: bytes.u16(ligature))
            return position + 1
        }
        return nil
    }

    /// Replaces the glyphs at `positions` by one. Marks between them stay behind it and remember the part they stand on.
    private mutating func join(_ positions: [Int], into ligature: Int) {
        budget -= glyphs.count
        let isOfMarks = positions.allSatisfy { glyphs[$0].kind == GlyphDefinitions.mark }
        let identifier = nextLigature
        nextLigature += 1
        var parts = 0
        var (lastParts, lastLigature) = (0, 0)
        let end = positions[positions.count - 1]
        var next = 0
        for index in positions[0]..<glyphs.count {
            if next < positions.count, index == positions[next] {
                (lastParts, lastLigature) = (glyphs[index].componentCount, glyphs[index].ligature)
                parts += lastParts
                next += 1
            } else if index < end || (lastLigature != 0 && glyphs[index].ligature == lastLigature) {
                guard !isOfMarks, glyphs[index].kind == GlyphDefinitions.mark else { continue }
                let own = glyphs[index].component == 0 ? lastParts : min(glyphs[index].component, lastParts)
                glyphs[index].component = parts - lastParts + own
                glyphs[index].ligature = identifier
            } else {
                break
            }
        }
        let first = glyphs[positions[0]...end].map(\.cluster).min() ?? glyphs[positions[0]].cluster
        for index in positions[0]...end { glyphs[index].cluster = first }
        replace(positions[0], with: ligature)
        if positions.count > 1 { (glyphs[positions[0]].isLigated, glyphs[positions[0]].isMultiplied) = (true, false) }
        if !isOfMarks {
            glyphs[positions[0]].ligature = identifier
            glyphs[positions[0]].component = 0
            glyphs[positions[0]].componentCount = parts
            if !definitions.hasClasses { glyphs[positions[0]].kind = 2 }
        }
        for index in positions.dropFirst().reversed() { glyphs.remove(at: index) }
    }

    private mutating func substituteReverse(
        _ table: Int, at position: Int, _ lookup: OpenTypeLayoutTable.Lookup, _ bytes: FontTableBytes
    ) -> Int? {
        guard bytes.u16(table) == 1, let index = bytes.coverage(table + bytes.u16(table + 2), of: glyphs[position].id)
        else { return nil }
        let backtrack = table + 4
        let lookahead = backtrack + 2 + bytes.u16(backtrack) * 2
        guard matches(backtrack, from: position, isForward: false, lookup, bytes, covering: table),
              matches(lookahead, from: position, isForward: true, lookup, bytes, covering: table) else { return nil }
        let substitutes = lookahead + 2 + bytes.u16(lookahead) * 2
        guard index < bytes.u16(substitutes) else { return nil }
        replace(position, with: bytes.u16(substitutes + 2 + index * 2))
        return position + 1
    }
}

// MARK: - Context

extension GlyphShaper {
    /// Whether the glyphs beside `position` are in the coverage tables listed at `list`.
    private mutating func matches(
        _ list: Int, from position: Int, isForward: Bool, _ lookup: OpenTypeLayoutTable.Lookup,
        _ bytes: FontTableBytes, covering table: Int
    ) -> Bool {
        var current = position
        for index in 0..<bytes.u16(list) {
            guard let next = isForward ? next(after: current, lookup) : previous(before: current, lookup),
                  bytes.coverage(table + bytes.u16(list + 2 + index * 2), of: glyphs[next].id) != nil else { return false }
            current = next
        }
        return true
    }

    /// Whether the glyphs beside `position` have the values listed at `list`: glyphs, or classes of `classes`.
    private mutating func matches(
        _ list: Int, count: Int, from position: Int, isForward: Bool, _ lookup: OpenTypeLayoutTable.Lookup,
        _ bytes: FontTableBytes, classes: Int?, positions: inout [Int]
    ) -> Bool {
        var current = position
        for index in 0..<count {
            guard let next = isForward ? next(after: current, lookup) : previous(before: current, lookup) else { return false }
            let value = classes.map { bytes.glyphClass($0, of: glyphs[next].id) } ?? Int(glyphs[next].id)
            guard value == bytes.u16(list + index * 2) else { return false }
            positions.append(next)
            current = next
        }
        return true
    }

    private mutating func applyContext(
        _ table: Int, at position: Int, _ lookup: OpenTypeLayoutTable.Lookup, in layout: OpenTypeLayoutTable, stage: Stage, depth: Int
    ) -> Int? {
        let bytes = layout.bytes
        if bytes.u16(table) == 3 {
            let (count, records) = (bytes.u16(table + 2), bytes.u16(table + 4))
            guard count > 0, bytes.coverage(table + bytes.u16(table + 6), of: glyphs[position].id) != nil else { return nil }
            var positions = [position]
            for index in 1..<max(1, count) {
                guard let next = next(after: positions[index - 1], lookup),
                      bytes.coverage(table + bytes.u16(table + 6 + index * 2), of: glyphs[next].id) != nil else { return nil }
                positions.append(next)
            }
            return applyRecords(table + 6 + count * 2, count: records, to: positions, in: layout, stage: stage, depth: depth)
        }
        let isClass = bytes.u16(table) == 2
        guard isClass || bytes.u16(table) == 1,
              let covered = bytes.coverage(table + bytes.u16(table + 2), of: glyphs[position].id) else { return nil }
        let classes = isClass ? table + bytes.u16(table + 4) : nil
        let index = classes.map { bytes.glyphClass($0, of: glyphs[position].id) } ?? covered
        let sets = table + (isClass ? 6 : 4)
        guard index < bytes.u16(sets), bytes.u16(sets + 2 + index * 2) != 0 else { return nil }
        let set = table + bytes.u16(sets + 2 + index * 2)
        for number in 0..<bytes.u16(set) {
            budget -= 1
            guard budget > 0 else { return nil }
            let rule = set + bytes.u16(set + 2 + number * 2)
            let count = bytes.u16(rule)
            var positions = [position]
            guard count > 0, matches(
                rule + 4, count: count - 1, from: position, isForward: true, lookup, bytes, classes: classes, positions: &positions
            ) else { continue }
            return applyRecords(
                rule + 4 + (count - 1) * 2, count: bytes.u16(rule + 2), to: positions, in: layout, stage: stage, depth: depth
            )
        }
        return nil
    }

    private mutating func applyChain(
        _ table: Int, at position: Int, _ lookup: OpenTypeLayoutTable.Lookup, in layout: OpenTypeLayoutTable, stage: Stage, depth: Int
    ) -> Int? {
        let bytes = layout.bytes
        if bytes.u16(table) == 3 {
            let backtrack = table + 2
            let input = backtrack + 2 + bytes.u16(backtrack) * 2
            let count = bytes.u16(input)
            guard count > 0, bytes.coverage(table + bytes.u16(input + 2), of: glyphs[position].id) != nil else { return nil }
            var positions = [position]
            for index in 1..<max(1, count) {
                guard let next = next(after: positions[index - 1], lookup),
                      bytes.coverage(table + bytes.u16(input + 2 + index * 2), of: glyphs[next].id) != nil else { return nil }
                positions.append(next)
            }
            let lookahead = input + 2 + count * 2
            guard matches(backtrack, from: position, isForward: false, lookup, bytes, covering: table),
                  matches(lookahead, from: positions[count - 1], isForward: true, lookup, bytes, covering: table) else { return nil }
            let records = lookahead + 2 + bytes.u16(lookahead) * 2
            return applyRecords(records + 2, count: bytes.u16(records), to: positions, in: layout, stage: stage, depth: depth)
        }
        let isClass = bytes.u16(table) == 2
        guard isClass || bytes.u16(table) == 1,
              let covered = bytes.coverage(table + bytes.u16(table + 2), of: glyphs[position].id) else { return nil }
        func classes(_ offset: Int) -> Int? { isClass ? table + bytes.u16(table + offset) : nil }
        let index = classes(6).map { bytes.glyphClass($0, of: glyphs[position].id) } ?? covered
        let sets = table + (isClass ? 10 : 4)
        guard index < bytes.u16(sets), bytes.u16(sets + 2 + index * 2) != 0 else { return nil }
        let set = table + bytes.u16(sets + 2 + index * 2)
        for number in 0..<bytes.u16(set) {
            budget -= 1
            guard budget > 0 else { return nil }
            let rule = set + bytes.u16(set + 2 + number * 2)
            let input = rule + 2 + bytes.u16(rule) * 2
            let count = bytes.u16(input)
            guard count > 0 else { continue }
            let lookahead = input + 2 + (count - 1) * 2
            var (positions, others) = ([position], [Int]())
            guard matches(
                input + 2, count: count - 1, from: position, isForward: true, lookup, bytes, classes: classes(6), positions: &positions
            ), matches(
                rule + 2, count: bytes.u16(rule), from: position, isForward: false, lookup, bytes, classes: classes(4), positions: &others
            ), matches(
                lookahead + 2, count: bytes.u16(lookahead), from: positions[count - 1], isForward: true, lookup, bytes,
                classes: classes(8), positions: &others
            ) else { continue }
            let records = lookahead + 2 + bytes.u16(lookahead) * 2
            return applyRecords(records + 2, count: bytes.u16(records), to: positions, in: layout, stage: stage, depth: depth)
        }
        return nil
    }

    /// Applies the lookups that a context asks for to the glyphs it matched.
    private mutating func applyRecords(
        _ records: Int, count: Int, to matched: [Int], in layout: OpenTypeLayoutTable, stage: Stage, depth: Int
    ) -> Int? {
        var positions = matched
        var end = matched[matched.count - 1] + 1
        guard depth < 8 else { return end }
        for record in 0..<count {
            let (sequence, index) = (layout.bytes.u16(records + record * 4), layout.bytes.u16(records + record * 4 + 2))
            budget -= 1
            guard budget > 0 else { break }
            guard sequence < positions.count, positions[sequence] < glyphs.count, layout.lookups.indices.contains(index) else { continue }
            let (position, before) = (positions[sequence], glyphs.count)
            guard apply(layout.lookups[index], at: position, in: layout, stage: stage, depth: depth + 1) != nil else { continue }
            let change = glyphs.count - before
            guard change != 0 else { continue }
            end = max(position, end + change)
            if change > 0 {
                positions.insert(contentsOf: (1...change).map { position + $0 }, at: sequence + 1)
                for later in positions.indices where later > sequence + change { positions[later] += change }
            } else {
                let removed = min(-change, positions.count - sequence - 1)
                positions.removeSubrange((sequence + 1)..<(sequence + 1 + removed))
                for later in positions.indices where later > sequence { positions[later] = max(position + 1, positions[later] + change) }
            }
        }
        return end
    }
}

// MARK: - Positioning

extension GlyphShaper {
    /// Adds a value record to a glyph. Only the horizontal advance matters in horizontal text.
    private mutating func adjust(_ position: Int, by record: Int, format: Int, _ bytes: FontTableBytes) {
        var offset = record
        func take(_ bit: Int) -> Int {
            guard format & bit != 0 else { return 0 }
            defer { offset += 2 }
            return bytes.i16(offset)
        }
        glyphs[position].x += take(1)
        glyphs[position].y += take(2)
        glyphs[position].advance += take(4)
    }

    private mutating func positionSingle(_ table: Int, at position: Int, _ bytes: FontTableBytes) -> Int? {
        guard let index = bytes.coverage(table + bytes.u16(table + 2), of: glyphs[position].id) else { return nil }
        let format = bytes.u16(table + 4)
        if bytes.u16(table) == 1 {
            adjust(position, by: table + 6, format: format, bytes)
        } else {
            guard index < bytes.u16(table + 6) else { return nil }
            adjust(position, by: table + 8 + index * format.nonzeroBitCount * 2, format: format, bytes)
        }
        return position + 1
    }

    private mutating func positionPair(
        _ table: Int, at position: Int, _ lookup: OpenTypeLayoutTable.Lookup, _ bytes: FontTableBytes
    ) -> Int? {
        guard let index = bytes.coverage(table + bytes.u16(table + 2), of: glyphs[position].id),
              let second = next(after: position, lookup) else { return nil }
        let (first, last) = (bytes.u16(table + 4), bytes.u16(table + 6))
        let (firstSize, lastSize) = (first.nonzeroBitCount * 2, last.nonzeroBitCount * 2)
        let glyph = Int(glyphs[second].id)
        let record: Int
        if bytes.u16(table) == 1 {
            guard index < bytes.u16(table + 8) else { return nil }
            let set = table + bytes.u16(table + 10 + index * 2)
            let size = 2 + firstSize + lastSize
            var (low, high) = (0, bytes.u16(set))
            while low < high {
                let middle = (low + high) / 2
                if bytes.u16(set + 2 + middle * size) < glyph { low = middle + 1 } else { high = middle }
            }
            guard low < bytes.u16(set), bytes.u16(set + 2 + low * size) == glyph else { return nil }
            record = set + 4 + low * size
        } else {
            let row = bytes.glyphClass(table + bytes.u16(table + 8), of: glyphs[position].id)
            let column = bytes.glyphClass(table + bytes.u16(table + 10), of: glyphs[second].id)
            let (rows, columns) = (bytes.u16(table + 12), bytes.u16(table + 14))
            guard bytes.u16(table) == 2, row < rows, column < columns else { return nil }
            record = table + 16 + (row * columns + column) * (firstSize + lastSize)
        }
        adjust(position, by: record, format: first, bytes)
        adjust(second, by: record + firstSize, format: last, bytes)
        return last == 0 ? second : second + 1
    }

    private func anchor(_ offset: Int, _ bytes: FontTableBytes) -> (x: Int, y: Int) {
        (bytes.i16(offset + 2), bytes.i16(offset + 4))
    }

    /// Joins the exit of the glyph before to the entry of this one.
    private mutating func attachCursive(
        _ table: Int, at position: Int, _ lookup: OpenTypeLayoutTable.Lookup, _ bytes: FontTableBytes
    ) -> Int? {
        let coverage = table + bytes.u16(table + 2)
        guard let index = bytes.coverage(coverage, of: glyphs[position].id), index < bytes.u16(table + 4),
              case let entryOffset = bytes.u16(table + 6 + index * 4), entryOffset != 0,
              let before = previous(before: position, lookup),
              let exitIndex = bytes.coverage(coverage, of: glyphs[before].id), exitIndex < bytes.u16(table + 4),
              case let exitOffset = bytes.u16(table + 8 + exitIndex * 4), exitOffset != 0 else { return nil }
        let (entry, exit) = (anchor(table + entryOffset, bytes), anchor(table + exitOffset, bytes))
        if isRightToLeft {
            let distance = exit.x + glyphs[before].x
            glyphs[before].advance -= distance
            glyphs[before].x -= distance
            glyphs[position].advance = entry.x + glyphs[position].x
        } else {
            glyphs[before].advance = exit.x + glyphs[before].x
            let distance = entry.x + glyphs[position].x
            glyphs[position].advance -= distance
            glyphs[position].x -= distance
        }
        // The flag says which end of the word stays on the baseline.
        let isFirstMoved = lookup.flag & 1 != 0
        let (child, parent) = isFirstMoved ? (before, position) : (position, before)
        // A glyph that hung on the child before would now go round in circles.
        if glyphs[parent].attachment != 0, parent + glyphs[parent].attachment == child { glyphs[parent].attachment = 0 }
        glyphs[child].attachment = parent - child
        glyphs[child].isCursive = true
        glyphs[child].y = isFirstMoved ? entry.y - exit.y : exit.y - entry.y
        return position + 1
    }

    /// Places a mark on the letter, the part of a ligature or the mark before it.
    private mutating func attachMark(
        _ table: Int, at position: Int, _ lookup: OpenTypeLayoutTable.Lookup, _ bytes: FontTableBytes
    ) -> Int? {
        guard bytes.u16(table) == 1, let index = bytes.coverage(table + bytes.u16(table + 2), of: glyphs[position].id),
              let base = markBase(of: position, lookup),
              let baseIndex = bytes.coverage(table + bytes.u16(table + 4), of: glyphs[base].id) else { return nil }
        let classes = bytes.u16(table + 6)
        let (marks, bases) = (table + bytes.u16(table + 8), table + bytes.u16(table + 10))
        guard index < bytes.u16(marks), baseIndex < bytes.u16(bases) else { return nil }
        let markClass = bytes.u16(marks + 2 + index * 4)
        guard markClass < classes else { return nil }
        var record = bases + 2 + baseIndex * classes * 2
        var origin = bases
        if lookup.type == 5 {
            origin = bases + bytes.u16(bases + 2 + baseIndex * 2)
            let count = bytes.u16(origin)
            guard count > 0 else { return nil }
            let isOnLigature = glyphs[position].ligature != 0 && glyphs[position].ligature == glyphs[base].ligature
                && glyphs[position].component > 0
            record = origin + 2 + (isOnLigature ? min(glyphs[position].component, count) - 1 : count - 1) * classes * 2
        }
        let offset = bytes.u16(record + markClass * 2)
        guard offset != 0 else { return nil }
        let target = anchor(origin + offset, bytes)
        let own = anchor(marks + bytes.u16(marks + 4 + index * 4), bytes)
        glyphs[position].x = target.x - own.x
        glyphs[position].y = target.y - own.y
        glyphs[position].attachment = base - position
        glyphs[position].isCursive = false
        return position + 1
    }

    private mutating func markBase(of position: Int, _ lookup: OpenTypeLayoutTable.Lookup) -> Int? {
        let mark = GlyphDefinitions.mark
        guard lookup.type == 6 else {
            var index = position - 1
            while index >= 0, glyphs[index].kind == mark {
                budget -= 1
                index -= 1
            }
            return index >= 0 ? index : nil
        }
        let marksOnly = OpenTypeLayoutTable.Lookup(type: 6, flag: lookup.flag & ~0xE, markSet: lookup.markSet, subtables: [])
        guard let before = previous(before: position, marksOnly), glyphs[before].kind == mark else { return nil }
        let (one, two) = (glyphs[position], glyphs[before])
        let isSamePlace = one.ligature == two.ligature
            ? one.ligature == 0 || one.component == two.component
            : (one.ligature > 0 && one.component == 0) || (two.ligature > 0 && two.component == 0)
        return isSamePlace ? before : nil
    }

    mutating func zeroMarks() {
        for index in glyphs.indices where glyphs[index].kind == GlyphDefinitions.mark { glyphs[index].advance = 0 }
    }

    /// Turns distances to other glyphs into offsets from each glyph's own place, after all lookups.
    mutating func finishPositions(zeroesMarks: Bool) {
        if zeroesMarks { zeroMarks() }
        // Where each glyph starts without any offsets.
        var starts = [0]
        for glyph in glyphs { starts.append(starts[starts.count - 1] + glyph.advance) }
        var isDone = Array(repeating: false, count: glyphs.count)
        for start in glyphs.indices {
            // Chains are followed without recursion: a long word can hang on its last letter.
            var chain: [Int] = []
            var index = start
            while !isDone[index] {
                isDone[index] = true
                chain.append(index)
                let parent = index + glyphs[index].attachment
                guard glyphs[index].attachment != 0, glyphs.indices.contains(parent) else { break }
                index = parent
            }
            for index in chain.reversed() where glyphs[index].attachment != 0 {
                let parent = index + glyphs[index].attachment
                guard glyphs.indices.contains(parent) else { continue }
                glyphs[index].y += glyphs[parent].y
                guard !glyphs[index].isCursive else { continue }
                glyphs[index].x += glyphs[parent].x
                guard parent < index else { continue }
                if isRightToLeft {
                    glyphs[index].x += starts[index + 1] - starts[parent + 1]
                } else {
                    glyphs[index].x -= starts[index] - starts[parent]
                }
            }
        }
    }
}
