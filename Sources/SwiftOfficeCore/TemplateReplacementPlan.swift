import Foundation

/// Simultaneous single-pass, leftmost-longest multi-placeholder replacement engine.
/// Uses a reversed Aho-Corasick failure-link automaton to locate the longest matching key
/// at every start byte offset in strict O(N) linear time without cascading re-substitution.
package struct TemplateReplacementPlan: Sendable {
    private struct ACNode: Sendable {
        var fail: Int32 = 0
        var directPattern: Int32 = -1
        var bestPattern: Int32 = -1
        var edges: [(byte: UInt8, next: Int32)] = []

        @inline(__always)
        func nextNode(for byte: UInt8) -> Int32 {
            for edge in edges where edge.byte == byte {
                return edge.next
            }
            return -1
        }

        mutating func setEdge(byte: UInt8, next: Int32) {
            for idx in edges.indices where edges[idx].byte == byte {
                edges[idx].next = next
                return
            }
            edges.append((byte, next))
        }
    }

    private struct PatternEntry: Sendable {
        let byteLength: Int32
        let valueIndex: Int32
    }

    private let rootDispatch: [Int32]
    private let nodes: [ACNode]
    private let patterns: [PatternEntry]
    private let replacementBytes: [[UInt8]]

    package let isEmpty: Bool

    package init(_ replacements: [String: String]) {
        let sortedKeys = replacements.keys.filter { !$0.isEmpty }.sorted()
        if sortedKeys.isEmpty {
            self.rootDispatch = []
            self.nodes = []
            self.patterns = []
            self.replacementBytes = []
            self.isEmpty = true
            return
        }

        var root = [Int32](repeating: 0, count: 256)
        var acNodes: [ACNode] = [ACNode()] // state 0 = root
        var patEntries: [PatternEntry] = []
        var values: [[UInt8]] = []
        values.reserveCapacity(sortedKeys.count)

        var registeredUTF8Keys = Set<[UInt8]>()
        var deferredNormalizedVariants: [([UInt8], Int32)] = []

        for key in sortedKeys {
            guard let replacement = replacements[key] else { continue }
            let rawUTF8 = Array(key.utf8)
            guard !rawUTF8.isEmpty else { continue }

            let valueIdx = Int32(values.count)
            values.append(Array(replacement.utf8))

            if registeredUTF8Keys.insert(rawUTF8).inserted {
                Self.insertReversedPattern(
                    rawUTF8,
                    valueIndex: valueIdx,
                    root: &root,
                    nodes: &acNodes,
                    patterns: &patEntries
                )
            }

            #if !os(WASI)
            if rawUTF8.contains(where: { $0 >= 0x80 }) {
                let nfcUTF8 = Array(key.precomposedStringWithCanonicalMapping.utf8)
                if !nfcUTF8.isEmpty && nfcUTF8 != rawUTF8 {
                    deferredNormalizedVariants.append((nfcUTF8, valueIdx))
                }
                let nfdUTF8 = Array(key.decomposedStringWithCanonicalMapping.utf8)
                if !nfdUTF8.isEmpty && nfdUTF8 != rawUTF8 && nfdUTF8 != nfcUTF8 {
                    deferredNormalizedVariants.append((nfdUTF8, valueIdx))
                }
            }
            #endif
        }

        for (variantUTF8, valueIdx) in deferredNormalizedVariants
        where registeredUTF8Keys.insert(variantUTF8).inserted {
            Self.insertReversedPattern(
                variantUTF8,
                valueIndex: valueIdx,
                root: &root,
                nodes: &acNodes,
                patterns: &patEntries
            )
        }

        Self.buildFailureLinks(root: root, nodes: &acNodes)

        self.rootDispatch = root
        self.nodes = acNodes
        self.patterns = patEntries
        self.replacementBytes = values
        self.isEmpty = patEntries.isEmpty
    }

    package init(target: String, replacement: String) {
        if target.isEmpty {
            self.init([:])
        } else {
            self.init([target: replacement])
        }
    }

    private static func insertReversedPattern(
        _ forwardBytes: [UInt8],
        valueIndex: Int32,
        root: inout [Int32],
        nodes: inout [ACNode],
        patterns: inout [PatternEntry]
    ) {
        let patIdx = Int32(patterns.count)
        patterns.append(PatternEntry(byteLength: Int32(forwardBytes.count), valueIndex: valueIndex))

        let lastByte = forwardBytes[forwardBytes.count - 1]
        var nodeIdx = root[Int(lastByte)]
        if nodeIdx == 0 {
            nodeIdx = Int32(nodes.count)
            nodes.append(ACNode())
            root[Int(lastByte)] = nodeIdx
            nodes[0].setEdge(byte: lastByte, next: nodeIdx)
        }

        if forwardBytes.count > 1 {
            var pos = forwardBytes.count - 2
            while pos >= 0 {
                let byte = forwardBytes[pos]
                var nextIdx = nodes[Int(nodeIdx)].nextNode(for: byte)
                if nextIdx < 0 {
                    nextIdx = Int32(nodes.count)
                    nodes.append(ACNode())
                    nodes[Int(nodeIdx)].setEdge(byte: byte, next: nextIdx)
                }
                nodeIdx = nextIdx
                pos -= 1
            }
        }
        nodes[Int(nodeIdx)].directPattern = patIdx
    }

    private static func buildFailureLinks(root: [Int32], nodes: inout [ACNode]) {
        var queue: [Int32] = []
        queue.reserveCapacity(nodes.count)
        for edge in nodes[0].edges {
            let child = edge.next
            nodes[Int(child)].fail = 0
            nodes[Int(child)].bestPattern = nodes[Int(child)].directPattern
            queue.append(child)
        }

        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            let currentEdges = nodes[Int(current)].edges
            let currentFail = nodes[Int(current)].fail
            for edge in currentEdges {
                let child = edge.next
                var fallback = currentFail
                while fallback > 0 && nodes[Int(fallback)].nextNode(for: edge.byte) < 0 {
                    fallback = nodes[Int(fallback)].fail
                }
                let failTarget = fallback == 0
                    ? root[Int(edge.byte)]
                    : nodes[Int(fallback)].nextNode(for: edge.byte)
                nodes[Int(child)].fail = failTarget
                let direct = nodes[Int(child)].directPattern
                nodes[Int(child)].bestPattern = direct >= 0
                    ? direct
                    : nodes[Int(failTarget)].bestPattern
                queue.append(child)
            }
        }
    }

    @inline(__always)
    private func step(from current: Int32, byte: UInt8) -> Int32 {
        var state = current
        while state > 0 {
            let next = nodes[Int(state)].nextNode(for: byte)
            if next >= 0 {
                return next
            }
            state = nodes[Int(state)].fail
        }
        return rootDispatch[Int(byte)]
    }

    package func apply(to text: String) -> (result: String, count: Int) {
        if isEmpty || text.isEmpty {
            return (text, 0)
        }

        var copy = text
        return copy.withUTF8 { buf in
            let total = buf.count
            guard let base = buf.baseAddress else {
                return (text, 0)
            }

            var state: Int32 = 0
            var anyMatch = false
            var matchAt: [Int32] = []
            var idx = total - 1
            while idx >= 0 {
                state = step(from: state, byte: base[idx])
                let best = nodes[Int(state)].bestPattern
                if best >= 0 {
                    if !anyMatch {
                        matchAt = [Int32](repeating: -1, count: total)
                        anyMatch = true
                    }
                    matchAt[idx] = best
                }
                idx -= 1
            }

            if !anyMatch {
                return (text, 0)
            }
            return emitReplacements(base: base, total: total, matchAt: matchAt)
        }
    }

    private func emitReplacements(
        base: UnsafePointer<UInt8>,
        total: Int,
        matchAt: [Int32]
    ) -> (result: String, count: Int) {
        var out: [UInt8] = []
        out.reserveCapacity(total + 32)
        var cursor = 0
        var lastFlush = 0
        var matchCount = 0

        while cursor < total {
            let pat = matchAt[cursor]
            if pat >= 0 {
                if lastFlush < cursor {
                    out.append(
                        contentsOf: UnsafeBufferPointer(start: base + lastFlush, count: cursor - lastFlush)
                    )
                }
                let info = patterns[Int(pat)]
                out.append(contentsOf: replacementBytes[Int(info.valueIndex)])
                matchCount += 1
                cursor += Int(info.byteLength)
                lastFlush = cursor
            } else {
                cursor += 1
            }
        }

        if lastFlush < total {
            out.append(contentsOf: UnsafeBufferPointer(start: base + lastFlush, count: total - lastFlush))
        }
        return (String(decoding: out, as: UTF8.self), matchCount)
    }
}
