import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - N-ary Operators, Stretchy Delimiters, Matrices, Limits and Decorators

extension OMMLMathRenderer {
    static func layoutStructure(
        _ node: OMMLNode,
        fontSize: Double,
        style: TextStyle,
        isDisplay: Bool,
        depth: Int
    ) -> OMMLMathBox {
        switch node {
        case .nary(let sym, let sub, let sup, let body, let loc):
            return layoutNary(
                symbol: sym, sub: sub, sup: sup, body: body, loc: loc,
                fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth
            )
        case .delimiter(let open, let close, let sep, let elems):
            return layoutDelimiter(
                open: open, close: close, sep: sep, elems: elems,
                fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth
            )
        case .matrix(let rows):
            return layoutMatrix(rows: rows, fontSize: fontSize, style: style, depth: depth)
        case .equationArray(let eqs):
            return layoutEquationArray(equations: eqs, fontSize: fontSize, style: style, depth: depth)
        case .functionApply(let fn, let arg):
            var upright = style
            upright.isItalic = false
            let fnBox = layoutSequence(fn, fontSize: fontSize, style: upright, isDisplay: false, depth: depth + 1)
            let argBox = layoutSequence(arg, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            let gap = OMMLMathBox(elements: [], width: fontSize * 0.16, ascent: fnBox.ascent, descent: fnBox.descent)
            return layoutSequenceBlocks([fnBox, gap, argBox])
        case .limitLower(let base, let lim):
            let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            let lBox = layoutSequence(
                lim, fontSize: max(6.0, fontSize * 0.68), style: style, isDisplay: false, depth: depth + 1
            )
            let totalW = max(bBox.width, lBox.width)
            var elems = bBox.translated(dx: (totalW - bBox.width) / 2, dy: 0)
            elems += lBox.translated(dx: (totalW - lBox.width) / 2, dy: bBox.height + 1)
            return OMMLMathBox(
                elements: elems, width: totalW, ascent: bBox.ascent, descent: bBox.descent + 1 + lBox.height
            )
        case .limitUpper(let base, let lim):
            let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            let lBox = layoutSequence(
                lim, fontSize: max(6.0, fontSize * 0.68), style: style, isDisplay: false, depth: depth + 1
            )
            let totalW = max(bBox.width, lBox.width)
            var elems = lBox.translated(dx: (totalW - lBox.width) / 2, dy: 0)
            elems += bBox.translated(dx: (totalW - bBox.width) / 2, dy: lBox.height + 1)
            return OMMLMathBox(
                elements: elems, width: totalW, ascent: lBox.height + 1 + bBox.ascent, descent: bBox.descent
            )
        default:
            return OMMLMathBox(elements: [], width: 0, ascent: fontSize * 0.85, descent: fontSize * 0.25)
        }
    }

    private static func layoutNary(
        symbol: String,
        sub: [OMMLNode]?,
        sup: [OMMLNode]?,
        body: [OMMLNode],
        loc: OMMLLimitLocation,
        fontSize: Double,
        style: TextStyle,
        isDisplay: Bool,
        depth: Int
    ) -> OMMLMathBox {
        let opSize = fontSize * (isDisplay ? 1.55 : 1.25)
        var opStyle = style
        opStyle.isItalic = false
        var opBox = layoutText(symbol, fontSize: opSize, style: opStyle)
        let axisShift = fontSize * 0.28
        let opCenter = opBox.height / 2
        opBox.ascent = opCenter + axisShift
        opBox.descent = max(1, opBox.height - opBox.ascent)

        let limSz = max(6.0, fontSize * 0.66)
        let subBox = sub.map { layoutSequence($0, fontSize: limSz, style: style, isDisplay: false, depth: depth + 1) }
        let supBox = sup.map { layoutSequence($0, fontSize: limSz, style: style, isDisplay: false, depth: depth + 1) }

        let opGroup: OMMLMathBox
        if loc == .underOver || (isDisplay && !"∫∬∭∮".contains(symbol)) {
            let groupW = max(opBox.width, subBox?.width ?? 0, supBox?.width ?? 0)
            var elems: [PageElement] = []
            var y = 0.0
            if let supBox {
                elems += supBox.translated(dx: (groupW - supBox.width) / 2, dy: 0)
                y += supBox.height + 1
            }
            let opTop = y
            elems += opBox.translated(dx: (groupW - opBox.width) / 2, dy: opTop)
            y += opBox.height
            if let subBox {
                y += 1
                elems += subBox.translated(dx: (groupW - subBox.width) / 2, dy: y)
                y += subBox.height
            }
            let asc = opTop + opBox.ascent
            opGroup = OMMLMathBox(elements: elems, width: groupW + 2, ascent: asc, descent: max(1, y - asc))
        } else {
            opGroup = placePostScripts(base: opBox, sub: subBox, sup: supBox, fontSize: fontSize)
        }

        guard !body.isEmpty else { return opGroup }
        let bodyBox = layoutSequence(body, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
        let gap = OMMLMathBox(elements: [], width: 2.0, ascent: bodyBox.ascent, descent: bodyBox.descent)
        return layoutSequenceBlocks([opGroup, gap, bodyBox])
    }

    private static func layoutDelimiter(
        open: String,
        close: String,
        sep: String,
        elems: [[OMMLNode]],
        fontSize: Double,
        style: TextStyle,
        isDisplay: Bool,
        depth: Int
    ) -> OMMLMathBox {
        let segBoxes = elems.map {
            layoutSequence($0, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
        }
        let axisShift = fontSize * 0.28
        let maxAbove = segBoxes.map { $0.ascent - axisShift }.max() ?? (fontSize * 0.85 - axisShift)
        let maxBelow = segBoxes.map { $0.descent + axisShift }.max() ?? (fontSize * 0.25 + axisShift)
        let halfSpan = max(fontSize * 0.58, max(maxAbove, maxBelow))
        let delimH = halfSpan * 2.0
        let totalAsc = halfSpan + axisShift
        let totalDesc = max(0.0, delimH - totalAsc)
        let color = strokeColor(from: style)

        var children: [PageElement] = []
        var cursorX = 0.0
        if !open.isEmpty {
            let dBox = stretchyDelimiter(open, height: delimH, fontSize: fontSize, color: color)
            children += dBox.translated(dx: cursorX, dy: 0)
            cursorX += dBox.width + 1.2
        }
        for (idx, seg) in segBoxes.enumerated() {
            if idx > 0 && !sep.isEmpty {
                cursorX += 1.5
                let sBox = stretchyDelimiter(sep, height: delimH, fontSize: fontSize, color: color)
                children += sBox.translated(dx: cursorX, dy: 0)
                cursorX += sBox.width + 1.5
            }
            children += seg.translated(dx: cursorX, dy: totalAsc - seg.ascent)
            cursorX += seg.width
        }
        if !close.isEmpty {
            cursorX += 1.2
            let dBox = stretchyDelimiter(close, height: delimH, fontSize: fontSize, color: color)
            children += dBox.translated(dx: cursorX, dy: 0)
            cursorX += dBox.width
        }
        return OMMLMathBox(elements: children, width: cursorX, ascent: totalAsc, descent: totalDesc)
    }

    private static func cubic(
        _ c1x: Int64, _ c1y: Int64,
        _ c2x: Int64, _ c2y: Int64,
        _ x: Int64, _ y: Int64
    ) -> PathCommand {
        .cubicBezTo(
            control1: GeometryPoint(x: .constant(c1x), y: .constant(c1y)),
            control2: GeometryPoint(x: .constant(c2x), y: .constant(c2y)),
            end: GeometryPoint(x: .constant(x), y: .constant(y))
        )
    }

    private static func stretchyDelimiter(
        _ token: String,
        height: Double,
        fontSize: Double,
        color: OfficeColor
    ) -> OMMLMathBox {
        let w = max(3.5, min(fontSize * 0.75, height * 0.22))
        let stroke = OfficeStrokeStyle(width: .pt(max(0.75, fontSize * 0.065)), color: color)
        let frame = OfficeFrame.pt(x: 0, y: 0, width: w, height: height)

        let commands: [PathCommand]? = switch token {
        case "(":
            [.moveTo(x: 90, y: 0), cubic(10, 22, 10, 78, 90, 100)]
        case ")":
            [.moveTo(x: 10, y: 0), cubic(90, 22, 90, 78, 10, 100)]
        case "[":
            [.moveTo(x: 90, y: 2), .lineTo(x: 18, y: 2), .lineTo(x: 18, y: 98), .lineTo(x: 90, y: 98)]
        case "]":
            [.moveTo(x: 10, y: 2), .lineTo(x: 82, y: 2), .lineTo(x: 82, y: 98), .lineTo(x: 10, y: 98)]
        case "{":
            [
                .moveTo(x: 92, y: 2),
                cubic(45, 2, 45, 20, 45, 38),
                cubic(45, 46, 35, 50, 8, 50),
                cubic(35, 50, 45, 54, 45, 62),
                cubic(45, 80, 45, 98, 92, 98)
            ]
        case "}":
            [
                .moveTo(x: 8, y: 2),
                cubic(55, 2, 55, 20, 55, 38),
                cubic(55, 46, 65, 50, 92, 50),
                cubic(65, 50, 55, 54, 55, 62),
                cubic(55, 80, 55, 98, 8, 98)
            ]
        case "|":
            [.moveTo(x: 50, y: 0), .lineTo(x: 50, y: 100)]
        case "‖", "||":
            [.moveTo(x: 28, y: 0), .lineTo(x: 28, y: 100), .moveTo(x: 72, y: 0), .lineTo(x: 72, y: 100)]
        case "⟨":
            [.moveTo(x: 85, y: 2), .lineTo(x: 15, y: 50), .lineTo(x: 85, y: 98)]
        case "⟩":
            [.moveTo(x: 15, y: 2), .lineTo(x: 85, y: 50), .lineTo(x: 15, y: 98)]
        case "⌊":
            [.moveTo(x: 20, y: 2), .lineTo(x: 20, y: 98), .lineTo(x: 90, y: 98)]
        case "⌋":
            [.moveTo(x: 80, y: 2), .lineTo(x: 80, y: 98), .lineTo(x: 10, y: 98)]
        case "⌈":
            [.moveTo(x: 90, y: 2), .lineTo(x: 20, y: 2), .lineTo(x: 20, y: 98)]
        case "⌉":
            [.moveTo(x: 10, y: 2), .lineTo(x: 80, y: 2), .lineTo(x: 80, y: 98)]
        default:
            nil
        }

        if let commands {
            let geom = CustomGeometry(paths: [CustomPath(width: 100, height: 100, commands: commands)])
            let shape = AutoShape(.rectangle, customGeometry: geom, frame: frame, fill: .none, stroke: stroke)
            return OMMLMathBox(elements: [.shape(shape)], width: w, ascent: height * 0.75, descent: height * 0.25)
        }
        var st = TextStyle(fontSize: fontSize, color: color)
        st.isItalic = false
        return layoutText(token, fontSize: fontSize, style: st)
    }

    private static func layoutMatrix(
        rows: [[[OMMLNode]]],
        fontSize: Double,
        style: TextStyle,
        depth: Int
    ) -> OMMLMathBox {
        let colCount = rows.map(\.count).max() ?? 0
        guard !rows.isEmpty, colCount > 0 else {
            return OMMLMathBox(elements: [], width: 0, ascent: fontSize * 0.85, descent: fontSize * 0.25)
        }
        let cellSz = max(6.5, fontSize * 0.88)
        let grid: [[OMMLMathBox]] = rows.map { row in
            (0..<colCount).map { c in
                c < row.count
                    ? layoutSequence(row[c], fontSize: cellSz, style: style, isDisplay: false, depth: depth + 1)
                    : OMMLMathBox(elements: [], width: 0, ascent: cellSz * 0.85, descent: cellSz * 0.25)
            }
        }
        let colWidths = (0..<colCount).map { c in
            grid.map { $0[c].width }.max() ?? 0
        }
        let colGap = max(6.0, fontSize * 0.65)
        let rowGap = max(3.0, fontSize * 0.30)

        var elems: [PageElement] = []
        var yCursor = 0.0
        for r in grid.indices {
            let rowAsc = grid[r].map(\.ascent).max() ?? (cellSz * 0.85)
            let rowDesc = grid[r].map(\.descent).max() ?? (cellSz * 0.25)
            var xCursor = 0.0
            for c in 0..<colCount {
                let cell = grid[r][c]
                let cx = xCursor + (colWidths[c] - cell.width) / 2
                elems += cell.translated(dx: cx, dy: yCursor + rowAsc - cell.ascent)
                xCursor += colWidths[c] + (c + 1 < colCount ? colGap : 0)
            }
            yCursor += rowAsc + rowDesc + (r + 1 < grid.count ? rowGap : 0)
        }

        let totalW = colWidths.reduce(0, +) + colGap * Double(max(0, colCount - 1))
        let axisShift = fontSize * 0.28
        let asc = yCursor / 2 + axisShift
        return OMMLMathBox(elements: elems, width: totalW, ascent: asc, descent: max(1, yCursor - asc))
    }

    private static func layoutEquationArray(
        equations: [[OMMLNode]],
        fontSize: Double,
        style: TextStyle,
        depth: Int
    ) -> OMMLMathBox {
        guard !equations.isEmpty else {
            return OMMLMathBox(elements: [], width: 0, ascent: fontSize * 0.85, descent: fontSize * 0.25)
        }
        let rowBoxes = equations.map {
            layoutSequence($0, fontSize: fontSize, style: style, isDisplay: true, depth: depth + 1)
        }
        let maxW = rowBoxes.map(\.width).max() ?? 0
        let gap = max(3.0, fontSize * 0.28)
        var elems: [PageElement] = []
        var y = 0.0
        for (idx, b) in rowBoxes.enumerated() {
            elems += b.translated(dx: 0, dy: y)
            y += b.height + (idx + 1 < rowBoxes.count ? gap : 0)
        }
        let axisShift = fontSize * 0.28
        let asc = y / 2 + axisShift
        return OMMLMathBox(elements: elems, width: maxW, ascent: asc, descent: max(1, y - asc))
    }

    static func layoutDecorator(
        _ node: OMMLNode,
        fontSize: Double,
        style: TextStyle,
        isDisplay: Bool,
        depth: Int
    ) -> OMMLMathBox {
        switch node {
        case .accent(let chr, let base):
            let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            let displayAcc: String = switch chr {
            case "\u{0302}", "^": "ˆ"
            case "\u{0303}", "~": "˜"
            case "\u{20D7}": "→"
            case "\u{0307}": "˙"
            case "\u{0308}": "¨"
            case "\u{0304}": "¯"
            default: chr
            }
            var accSt = style
            accSt.isItalic = false
            let accH = fontSize * 0.35
            let accBox = layoutText(displayAcc, fontSize: max(6.5, fontSize * 0.75), style: accSt)
            let totalW = max(bBox.width, accBox.width)
            var elems = accBox.translated(dx: (totalW - accBox.width) / 2, dy: 0)
            elems += bBox.translated(dx: (totalW - bBox.width) / 2, dy: accH)
            return OMMLMathBox(elements: elems, width: totalW, ascent: accH + bBox.ascent, descent: bBox.descent)

        case .bar(let pos, let base):
            let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            let barH = max(0.6, fontSize * 0.06)
            let gap = 1.2
            let color = strokeColor(from: style)
            if pos == .top {
                var elems = [ruleElement(x: 0, y: 0, width: bBox.width, height: barH, color: color)]
                elems += bBox.translated(dx: 0, dy: barH + gap)
                return OMMLMathBox(
                    elements: elems, width: bBox.width, ascent: barH + gap + bBox.ascent, descent: bBox.descent
                )
            } else {
                var elems = bBox.elements
                elems.append(ruleElement(x: 0, y: bBox.height + gap, width: bBox.width, height: barH, color: color))
                return OMMLMathBox(
                    elements: elems, width: bBox.width, ascent: bBox.ascent, descent: bBox.descent + gap + barH
                )
            }

        default:
            return layoutEnclosureDecorator(
                node, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth
            )
        }
    }

    private static func layoutEnclosureDecorator(
        _ node: OMMLNode,
        fontSize: Double,
        style: TextStyle,
        isDisplay: Bool,
        depth: Int
    ) -> OMMLMathBox {
        switch node {
        case .box(let opts, let base):
            return layoutBorderBox(
                opts: opts, base: base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth
            )

        case .groupChar(_, let pos, _, let base):
            let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            let braceH = max(3.5, fontSize * 0.30)
            let stroke = OfficeStrokeStyle(width: .pt(max(0.7, fontSize * 0.06)), color: strokeColor(from: style))
            let cmds: [PathCommand] = pos == .top
                ? [
                    .moveTo(x: 0, y: 100), cubic(0, 45, 20, 45, 40, 45),
                    .lineTo(x: 50, y: 0), .lineTo(x: 60, y: 45),
                    cubic(80, 45, 100, 45, 100, 100)
                ]
                : [
                    .moveTo(x: 0, y: 0), cubic(0, 55, 20, 55, 40, 55),
                    .lineTo(x: 50, y: 100), .lineTo(x: 60, y: 55),
                    cubic(80, 55, 100, 55, 100, 0)
                ]
            let geom = CustomGeometry(paths: [CustomPath(width: 100, height: 100, commands: cmds)])
            if pos == .top {
                let brace = AutoShape(
                    .rectangle, customGeometry: geom,
                    frame: .pt(x: 0, y: 0, width: max(4, bBox.width), height: braceH),
                    fill: .none, stroke: stroke
                )
                let elems = [.shape(brace)] + bBox.translated(dx: 0, dy: braceH + 1)
                return OMMLMathBox(
                    elements: elems, width: bBox.width, ascent: braceH + 1 + bBox.ascent, descent: bBox.descent
                )
            } else {
                let brace = AutoShape(
                    .rectangle, customGeometry: geom,
                    frame: .pt(x: 0, y: bBox.height + 1, width: max(4, bBox.width), height: braceH),
                    fill: .none, stroke: stroke
                )
                return OMMLMathBox(
                    elements: bBox.elements + [.shape(brace)],
                    width: bBox.width,
                    ascent: bBox.ascent,
                    descent: bBox.descent + 1 + braceH
                )
            }

        case .phantom(let opts, let base):
            let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            return OMMLMathBox(
                elements: opts.isVisible ? bBox.elements : [],
                width: opts.hasZeroWidth ? 0 : bBox.width,
                ascent: opts.hasZeroAscent ? 0 : bBox.ascent,
                descent: opts.hasZeroDescent ? 0 : bBox.descent
            )
        default:
            return OMMLMathBox(elements: [], width: 0, ascent: fontSize * 0.85, descent: fontSize * 0.25)
        }
    }

    private static func layoutBorderBox(
        opts: OMMLBoxOptions,
        base: [OMMLNode],
        fontSize: Double,
        style: TextStyle,
        isDisplay: Bool,
        depth: Int
    ) -> OMMLMathBox {
        let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
        guard opts.usesBorderBoxElement else { return bBox }
        let pad = 2.5
        let w = bBox.width + pad * 2
        let h = bBox.height + pad * 2
        let color = strokeColor(from: style)
        let lineT = max(0.6, fontSize * 0.06)
        var elems = bBox.translated(dx: pad, dy: pad)
        if !opts.hidesTop { elems.append(ruleElement(x: 0, y: 0, width: w, height: lineT, color: color)) }
        if !opts.hidesBottom { elems.append(ruleElement(x: 0, y: h - lineT, width: w, height: lineT, color: color)) }
        if !opts.hidesLeft { elems.append(ruleElement(x: 0, y: 0, width: lineT, height: h, color: color)) }
        if !opts.hidesRight { elems.append(ruleElement(x: w - lineT, y: 0, width: lineT, height: h, color: color)) }
        if opts.hasHorizontalStrike {
            elems.append(ruleElement(x: 0, y: h / 2, width: w, height: lineT, color: color))
        }
        if opts.hasVerticalStrike {
            elems.append(ruleElement(x: w / 2, y: 0, width: lineT, height: h, color: color))
        }
        let diagStroke = OfficeStrokeStyle(width: .pt(max(0.7, lineT)), color: color)
        if opts.hasStrikeBottomLeftToTopRight {
            let bltr = CustomGeometry(paths: [CustomPath(
                width: 100, height: 100, commands: [.moveTo(x: 0, y: 100), .lineTo(x: 100, y: 0)]
            )])
            elems.append(.shape(AutoShape(
                .rectangle, customGeometry: bltr,
                frame: .pt(x: 0, y: 0, width: max(1, w), height: max(1, h)),
                fill: .none, stroke: diagStroke
            )))
        }
        if opts.hasStrikeTopLeftToBottomRight {
            let tlbr = CustomGeometry(paths: [CustomPath(
                width: 100, height: 100, commands: [.moveTo(x: 0, y: 0), .lineTo(x: 100, y: 100)]
            )])
            elems.append(.shape(AutoShape(
                .rectangle, customGeometry: tlbr,
                frame: .pt(x: 0, y: 0, width: max(1, w), height: max(1, h)),
                fill: .none, stroke: diagStroke
            )))
        }
        return OMMLMathBox(elements: elems, width: w, ascent: pad + bBox.ascent, descent: bBox.descent + pad)
    }
}
