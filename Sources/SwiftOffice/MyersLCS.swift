import Foundation
import SwiftOfficeCore

// MARK: - Bounded-Memory Myers O(ND) + Patience Anchor LCS Alignment Engine

package enum MyersLCS {
    package enum EditStep: Sendable, Equatable {
        case equal(lhsIndex: Int, rhsIndex: Int)
        case delete(lhsIndex: Int)
        case insert(rhsIndex: Int)
    }

    private static let maxMyersTraceCells = 262_144

    package static func align<T>(
        _ lhs: [T],
        _ rhs: [T],
        equals: (T, T) -> Bool
    ) -> [EditStep] {
        alignRange(lhs: lhs, lStart: 0, lEnd: lhs.count, rhs: rhs, rStart: 0, rEnd: rhs.count, equals: equals)
    }

    package static func align<T: Equatable>(_ lhs: [T], _ rhs: [T]) -> [EditStep] {
        align(lhs, rhs, equals: ==)
    }

    package static func align<T: Hashable>(_ lhs: [T], _ rhs: [T]) -> [EditStep] {
        alignHashableRange(lhs: lhs, lStart: 0, lEnd: lhs.count, rhs: rhs, rStart: 0, rEnd: rhs.count)
    }

    private static func alignHashableRange<T: Hashable>(
        lhs: [T],
        lStart: Int,
        lEnd: Int,
        rhs: [T],
        rStart: Int,
        rEnd: Int
    ) -> [EditStep] {
        var ls = lStart
        var rs = rStart
        while ls < lEnd && rs < rEnd && lhs[ls] == rhs[rs] {
            ls += 1
            rs += 1
        }
        var le = lEnd
        var re = rEnd
        while le > ls && re > rs && lhs[le - 1] == rhs[re - 1] {
            le -= 1
            re -= 1
        }

        var steps: [EditStep] = (0 ..< (ls - lStart)).map {
            .equal(lhsIndex: lStart + $0, rhsIndex: rStart + $0)
        }
        let n = le - ls
        let m = re - rs
        if n == 0 && m > 0 {
            for j in 0 ..< m { steps.append(.insert(rhsIndex: rs + j)) }
        } else if m == 0 && n > 0 {
            for i in 0 ..< n { steps.append(.delete(lhsIndex: ls + i)) }
        } else if n > 0 && m > 0 {
            if let exact = tryBoundedMyers(lhs: lhs, lBase: ls, n: n, rhs: rhs, rBase: rs, m: m, equals: ==) {
                steps.append(contentsOf: exact)
            } else {
                steps.append(contentsOf: patienceOrWindowAlign(
                    lhs: lhs,
                    lStart: ls,
                    lEnd: le,
                    rhs: rhs,
                    rStart: rs,
                    rEnd: re
                ))
            }
        }
        for s in 0 ..< (lEnd - le) {
            steps.append(.equal(lhsIndex: le + s, rhsIndex: re + s))
        }
        return steps
    }

    private static func patienceOrWindowAlign<T: Hashable>(
        lhs: [T],
        lStart: Int,
        lEnd: Int,
        rhs: [T],
        rStart: Int,
        rEnd: Int
    ) -> [EditStep] {
        let anchors = findUniqueLISAnchors(lhs: lhs, lStart: lStart, lEnd: lEnd, rhs: rhs, rStart: rStart, rEnd: rEnd)
        guard !anchors.isEmpty else {
            return windowFallbackAlign(
                lhs: lhs,
                lStart: lStart,
                lEnd: lEnd,
                rhs: rhs,
                rStart: rStart,
                rEnd: rEnd,
                equals: ==
            )
        }
        var out: [EditStep] = []
        var curL = lStart
        var curR = rStart
        for (anchorL, anchorR) in anchors {
            if anchorL > curL || anchorR > curR {
                out.append(contentsOf: alignHashableRange(
                    lhs: lhs,
                    lStart: curL,
                    lEnd: anchorL,
                    rhs: rhs,
                    rStart: curR,
                    rEnd: anchorR
                ))
            }
            out.append(.equal(lhsIndex: anchorL, rhsIndex: anchorR))
            curL = anchorL + 1
            curR = anchorR + 1
        }
        if curL < lEnd || curR < rEnd {
            out.append(contentsOf: alignHashableRange(
                lhs: lhs,
                lStart: curL,
                lEnd: lEnd,
                rhs: rhs,
                rStart: curR,
                rEnd: rEnd
            ))
        }
        return out
    }

    private static func findUniqueLISAnchors<T: Hashable>(
        lhs: [T],
        lStart: Int,
        lEnd: Int,
        rhs: [T],
        rStart: Int,
        rEnd: Int
    ) -> [(Int, Int)] {
        var lhsPos: [T: Int] = [:]
        lhsPos.reserveCapacity(lEnd - lStart)
        for idx in lStart ..< lEnd {
            lhsPos[lhs[idx]] = (lhsPos[lhs[idx]] == nil) ? idx : -1
        }
        var rhsPos: [T: Int] = [:]
        rhsPos.reserveCapacity(rEnd - rStart)
        for idx in rStart ..< rEnd where lhsPos[rhs[idx]] != nil && lhsPos[rhs[idx]] != -1 {
            rhsPos[rhs[idx]] = (rhsPos[rhs[idx]] == nil) ? idx : -1
        }

        var pairs: [(l: Int, r: Int)] = []
        for idx in lStart ..< lEnd where lhsPos[lhs[idx]] == idx {
            if let rIdx = rhsPos[lhs[idx]], rIdx >= 0 {
                pairs.append((idx, rIdx))
            }
        }
        guard !pairs.isEmpty else { return [] }

        var tails: [Int] = []
        var prev = [Int](repeating: -1, count: pairs.count)
        for pIdx in pairs.indices {
            let rVal = pairs[pIdx].r
            var lo = 0
            var hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if pairs[tails[mid]].r < rVal { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { prev[pIdx] = tails[lo - 1] }
            if lo == tails.count { tails.append(pIdx) } else { tails[lo] = pIdx }
        }
        var lis: [(Int, Int)] = []
        var cur = tails.last ?? -1
        while cur >= 0 {
            lis.append((pairs[cur].l, pairs[cur].r))
            cur = prev[cur]
        }
        return lis.reversed()
    }

    private static func alignRange<T>(
        lhs: [T],
        lStart: Int,
        lEnd: Int,
        rhs: [T],
        rStart: Int,
        rEnd: Int,
        equals: (T, T) -> Bool
    ) -> [EditStep] {
        var ls = lStart
        var rs = rStart
        while ls < lEnd && rs < rEnd && equals(lhs[ls], rhs[rs]) {
            ls += 1
            rs += 1
        }
        var le = lEnd
        var re = rEnd
        while le > ls && re > rs && equals(lhs[le - 1], rhs[re - 1]) {
            le -= 1
            re -= 1
        }

        var steps: [EditStep] = (0 ..< (ls - lStart)).map {
            .equal(lhsIndex: lStart + $0, rhsIndex: rStart + $0)
        }
        let n = le - ls
        let m = re - rs
        if n == 0 && m > 0 {
            for j in 0 ..< m { steps.append(.insert(rhsIndex: rs + j)) }
        } else if m == 0 && n > 0 {
            for i in 0 ..< n { steps.append(.delete(lhsIndex: ls + i)) }
        } else if n > 0 && m > 0 {
            if let exact = tryBoundedMyers(lhs: lhs, lBase: ls, n: n, rhs: rhs, rBase: rs, m: m, equals: equals) {
                steps.append(contentsOf: exact)
            } else {
                steps.append(contentsOf: windowFallbackAlign(
                    lhs: lhs,
                    lStart: ls,
                    lEnd: le,
                    rhs: rhs,
                    rStart: rs,
                    rEnd: re,
                    equals: equals
                ))
            }
        }
        for s in 0 ..< (lEnd - le) {
            steps.append(.equal(lhsIndex: le + s, rhsIndex: re + s))
        }
        return steps
    }

    private static func tryBoundedMyers<T>(
        lhs: [T],
        lBase: Int,
        n: Int,
        rhs: [T],
        rBase: Int,
        m: Int,
        equals: (T, T) -> Bool
    ) -> [EditStep]? {
        let maxD = n + m
        let dCap = min(maxD, max(4, Int(sqrt(Double(maxMyersTraceCells)))))
        let rowWidth = 2 * dCap + 3
        guard rowWidth * (dCap + 2) <= maxMyersTraceCells * 4 else { return nil }
        let diagOffset = dCap + 1
        var v = [Int](repeating: 0, count: rowWidth)
        var trace: [[Int]] = []
        trace.reserveCapacity(min(dCap + 1, 128))
        var foundD: Int?

        for d in 0 ... dCap {
            trace.append(v)
            var k = -d
            while k <= d {
                let idx = k + diagOffset
                var x: Int
                if k == -d || (k != d && v[idx - 1] < v[idx + 1]) {
                    x = v[idx + 1]
                } else {
                    x = v[idx - 1] + 1
                }
                var y = x - k
                while x < n && y < m && equals(lhs[lBase + x], rhs[rBase + y]) {
                    x += 1
                    y += 1
                }
                v[idx] = x
                if x >= n && y >= m {
                    foundD = d
                    break
                }
                k += 2
            }
            if foundD != nil { break }
        }

        guard let finalD = foundD else { return nil }
        return backtrackMyers(
            trace: trace,
            finalD: finalD,
            diagOffset: diagOffset,
            lBase: lBase,
            rBase: rBase,
            n: n,
            m: m
        )
    }

    private static func backtrackMyers(
        trace: [[Int]],
        finalD: Int,
        diagOffset: Int,
        lBase: Int,
        rBase: Int,
        n: Int,
        m: Int
    ) -> [EditStep] {
        var reversedSteps: [EditStep] = []
        var x = n
        var y = m
        for d in stride(from: finalD, through: 1, by: -1) {
            let vPrev = trace[d]
            let k = x - y
            let idx = k + diagOffset
            let prevK = (k == -d || (k != d && vPrev[idx - 1] < vPrev[idx + 1])) ? (k + 1) : (k - 1)
            let prevX = vPrev[prevK + diagOffset]
            let prevY = prevX - prevK

            while x > prevX && y > prevY {
                x -= 1
                y -= 1
                reversedSteps.append(.equal(lhsIndex: lBase + x, rhsIndex: rBase + y))
            }
            if x == prevX {
                y -= 1
                reversedSteps.append(.insert(rhsIndex: rBase + y))
            } else {
                x -= 1
                reversedSteps.append(.delete(lhsIndex: lBase + x))
            }
        }
        while x > 0 && y > 0 {
            x -= 1
            y -= 1
            reversedSteps.append(.equal(lhsIndex: lBase + x, rhsIndex: rBase + y))
        }
        return reversedSteps.reversed()
    }

    private static func windowFallbackAlign<T>(
        lhs: [T],
        lStart: Int,
        lEnd: Int,
        rhs: [T],
        rStart: Int,
        rEnd: Int,
        equals: (T, T) -> Bool
    ) -> [EditStep] {
        var steps: [EditStep] = []
        steps.reserveCapacity((lEnd - lStart) + (rEnd - rStart))
        var li = lStart
        var ri = rStart
        let window = 16
        while li < lEnd && ri < rEnd {
            if equals(lhs[li], rhs[ri]) {
                steps.append(.equal(lhsIndex: li, rhsIndex: ri))
                li += 1
                ri += 1
                continue
            }
            var synced = false
            for delta in 1 ... window {
                if ri + delta < rEnd && equals(lhs[li], rhs[ri + delta]) {
                    for ins in 0 ..< delta { steps.append(.insert(rhsIndex: ri + ins)) }
                    ri += delta
                    synced = true
                    break
                }
                if li + delta < lEnd && equals(lhs[li + delta], rhs[ri]) {
                    for del in 0 ..< delta { steps.append(.delete(lhsIndex: li + del)) }
                    li += delta
                    synced = true
                    break
                }
            }
            if !synced {
                steps.append(.delete(lhsIndex: li))
                steps.append(.insert(rhsIndex: ri))
                li += 1
                ri += 1
            }
        }
        while li < lEnd {
            steps.append(.delete(lhsIndex: li))
            li += 1
        }
        while ri < rEnd {
            steps.append(.insert(rhsIndex: ri))
            ri += 1
        }
        return steps
    }
}

// MARK: - Typed Document Properties Formatter (Zero Mirror Reflection)

enum TypedPropertiesInspector {
    static func entries(from props: DocumentProperties) -> [(key: String, value: String?)] {
        var list: [(key: String, value: String?)] = [
            ("title", nonEmpty(props.title)),
            ("subject", nonEmpty(props.subject)),
            ("author", nonEmpty(props.author)),
            ("lastModifiedBy", nonEmpty(props.lastModifiedBy)),
            ("keywords", props.keywords.isEmpty ? nil : props.keywords.joined(separator: ", ")),
            ("description", nonEmpty(props.description)),
            ("category", nonEmpty(props.category)),
            ("contentStatus", nonEmpty(props.contentStatus)),
            ("revision", props.revision.map(String.init)),
            ("company", nonEmpty(props.company)),
            ("manager", nonEmpty(props.manager)),
            ("application", nonEmpty(props.application)),
            ("appVersion", nonEmpty(props.appVersion)),
            ("totalEditingMinutes", props.totalEditingMinutes.map(String.init)),
            ("created", props.created.map { OPCPackage.formatW3CDTF($0) }),
            ("modified", props.modified.map { OPCPackage.formatW3CDTF($0) }),
            ("lastPrinted", props.lastPrinted.map { OPCPackage.formatW3CDTF($0) })
        ]
        for customKey in props.customProperties.keys.sorted() {
            list.append(("custom.\(customKey)", formatCustomValue(props.customProperties[customKey])))
        }
        return list
    }

    static func populatedFieldCount(in props: DocumentProperties) -> Int {
        entries(from: props).reduce(0) { $0 + ($1.value == nil ? 0 : 1) }
    }

    private static func nonEmpty(_ str: String?) -> String? {
        guard let str, !str.isEmpty else { return nil }
        return str
    }

    private static func formatCustomValue(_ val: DocumentProperties.CustomValue?) -> String? {
        guard let val else { return nil }
        switch val {
        case .string(let s): return s.isEmpty ? nil : s
        case .integer(let i): return String(i)
        case .unsignedInteger(let u): return String(u)
        case .double(let d): return String(d)
        case .boolean(let b): return b ? "true" : "false"
        case .date(let date): return OPCPackage.formatW3CDTF(date)
        }
    }
}
