import Foundation

/// Simultaneous single-pass, longest-match multi-placeholder replacement engine.
/// Evaluates all replacement keys in one forward scan without cascading re-substitution.
public struct TemplateReplacementPlan: Sendable {
    private struct TrieNode: Sendable {
        var matchIndex: Int32 = -1
        var edges: [(byte: UInt8, next: Int32)] = []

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

    private let rootDispatch: [Int32]
    private let nodes: [TrieNode]
    private let replacementBytes: [[UInt8]]

    public let isEmpty: Bool

    public init(_ replacements: [String: String]) {
        var root = [Int32](repeating: -1, count: 256)
        var trieNodes: [TrieNode] = []
        var values: [[UInt8]] = []

        // Deterministic key ordering for reproducible trie layout
        let sortedKeys = replacements.keys.filter { !$0.isEmpty }.sorted()
        if sortedKeys.isEmpty {
            self.rootDispatch = []
            self.nodes = []
            self.replacementBytes = []
            self.isEmpty = true
            return
        }

        values.reserveCapacity(sortedKeys.count)
        for key in sortedKeys {
            guard let replacement = replacements[key] else { continue }
            let utf8 = Array(key.utf8)
            guard let firstByte = utf8.first else { continue }

            let valueIdx = Int32(values.count)
            values.append(Array(replacement.utf8))

            var nodeIndex = root[Int(firstByte)]
            if nodeIndex < 0 {
                nodeIndex = Int32(trieNodes.count)
                trieNodes.append(TrieNode())
                root[Int(firstByte)] = nodeIndex
            }

            for byte in utf8.dropFirst() {
                var nextIndex = trieNodes[Int(nodeIndex)].nextNode(for: byte)
                if nextIndex < 0 {
                    nextIndex = Int32(trieNodes.count)
                    trieNodes.append(TrieNode())
                    trieNodes[Int(nodeIndex)].setEdge(byte: byte, next: nextIndex)
                }
                nodeIndex = nextIndex
            }
            trieNodes[Int(nodeIndex)].matchIndex = valueIdx
        }

        self.rootDispatch = root
        self.nodes = trieNodes
        self.replacementBytes = values
        self.isEmpty = values.isEmpty
    }

    public init(target: String, replacement: String) {
        if target.isEmpty {
            self.init([:])
        } else {
            self.init([target: replacement])
        }
    }

    public func apply(to text: String) -> (result: String, count: Int) {
        if isEmpty || text.isEmpty {
            return (text, 0)
        }

        var copy = text
        return copy.withUTF8 { buf in
            let total = buf.count
            guard let base = buf.baseAddress else {
                return (text, 0)
            }

            var cursor = 0
            var lastFlush = 0
            var matchCount = 0
            var out: [UInt8] = []

            while cursor < total {
                let firstNode = rootDispatch[Int(base[cursor])]
                if firstNode < 0 {
                    cursor += 1
                    continue
                }

                var nodeIdx = firstNode
                var bestMatch = nodes[Int(nodeIdx)].matchIndex
                var bestEnd = cursor + 1
                var scan = cursor + 1

                while scan < total {
                    let nextIdx = nodes[Int(nodeIdx)].nextNode(for: base[scan])
                    if nextIdx < 0 {
                        break
                    }
                    nodeIdx = nextIdx
                    scan += 1
                    let candidate = nodes[Int(nodeIdx)].matchIndex
                    if candidate >= 0 {
                        bestMatch = candidate
                        bestEnd = scan
                    }
                }

                if bestMatch >= 0 {
                    if out.isEmpty {
                        out.reserveCapacity(total + 32)
                    }
                    if lastFlush < cursor {
                        out.append(contentsOf: UnsafeBufferPointer(start: base + lastFlush, count: cursor - lastFlush))
                    }
                    out.append(contentsOf: replacementBytes[Int(bestMatch)])
                    matchCount += 1
                    cursor = bestEnd
                    lastFlush = cursor
                } else {
                    cursor += 1
                }
            }

            if matchCount == 0 {
                return (text, 0)
            }
            if lastFlush < total {
                out.append(contentsOf: UnsafeBufferPointer(start: base + lastFlush, count: total - lastFlush))
            }
            return (String(decoding: out, as: UTF8.self), matchCount)
        }
    }
}
