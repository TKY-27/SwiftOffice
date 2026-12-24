import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - 2D Visual Math Layout Engine for OMML Trees

struct OMMLMathBox {
    var elements: [PageElement]
    var width: Double
    var ascent: Double
    var descent: Double

    var height: Double { ascent + descent }

    func translated(dx: Double, dy: Double) -> [PageElement] {
        elements.map { element in
            guard var frame = element.frame else { return element }
            var copy = element
            frame.x += .pt(dx)
            frame.y += .pt(dy)
            copy.frame = frame
            return copy
        }
    }
}

enum OMMLMathRenderer {
    static let maxLayoutDepth = 48

    /// Returns `true` when `nodes` contain any 2D/structured math construct beyond a single flat text run.
    static func hasStructuredConstructs(_ nodes: [OMMLNode]) -> Bool {
        if nodes.count > 1 {
            return nodes.contains {
                if case .run(_, let st) = $0 { return !st.isDefault }
                return true
            }
        }
        guard let only = nodes.first else { return false }
        if case .run(_, let st) = only { return !st.isDefault }
        return true
    }

    static func layout(
        _ nodes: [OMMLNode],
        baseStyle: TextStyle,
        isDisplay: Bool
    ) -> OMMLMathBox {
        let fontSize = max(6.0, baseStyle.fontSize ?? 11.0)
        var mathBase = baseStyle
        mathBase.fonts = FontSet(
            latin: "Cambria Math",
            eastAsian: baseStyle.fonts.eastAsian ?? "Cambria Math",
            complexScript: "Cambria Math"
        )
        return layoutSequence(nodes, fontSize: fontSize, style: mathBase, isDisplay: isDisplay, depth: 0)
    }

    static func layoutSequence(
        _ nodes: [OMMLNode],
        fontSize: Double,
        style: TextStyle,
        isDisplay: Bool,
        depth: Int
    ) -> OMMLMathBox {
        guard !nodes.isEmpty, depth < maxLayoutDepth else {
            return OMMLMathBox(elements: [], width: 0, ascent: fontSize * 0.85, descent: fontSize * 0.25)
        }
        let boxes = nodes.map {
            layoutNode($0, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
        }
        let maxAsc = boxes.map(\.ascent).max() ?? (fontSize * 0.85)
        let maxDesc = boxes.map(\.descent).max() ?? (fontSize * 0.25)
        var elems: [PageElement] = []
        var cursorX = 0.0
        for box in boxes {
            elems += box.translated(dx: cursorX, dy: maxAsc - box.ascent)
            cursorX += box.width
        }
        return OMMLMathBox(elements: elems, width: cursorX, ascent: maxAsc, descent: maxDesc)
    }

    private static func layoutNode(
        _ node: OMMLNode,
        fontSize: Double,
        style: TextStyle,
        isDisplay: Bool,
        depth: Int
    ) -> OMMLMathBox {
        guard depth < maxLayoutDepth else {
            return layoutText(OMMLSerializer.plainText([node]), fontSize: fontSize, style: style)
        }
        switch node {
        case .run(let text, let runStyle):
            return layoutRun(text: text, runStyle: runStyle, fontSize: fontSize, baseStyle: style)
        case .fraction, .superscript, .subscriptNode, .subSuperscript, .preSubSuperscript, .radical:
            return layoutScriptOrFraction(node, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth)
        case .nary, .delimiter, .matrix, .equationArray, .functionApply, .limitLower, .limitUpper:
            return layoutStructure(node, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth)
        case .accent, .bar, .box, .groupChar, .phantom:
            return layoutDecorator(node, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth)
        }
    }

    // MARK: - Leaf Runs and Glyph Measurement

    private static func layoutRun(
        text: String,
        runStyle: OMMLRunStyle,
        fontSize: Double,
        baseStyle: TextStyle
    ) -> OMMLMathBox {
        var st = baseStyle
        st.fontSize = fontSize
        if runStyle.isBold { st.isBold = true }
        if runStyle.isNormalText {
            st.isItalic = false
        } else if let explicitItalic = runStyle.isItalic {
            st.isItalic = explicitItalic
        } else {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            let isNumberOrOp = !trimmed.isEmpty && trimmed.allSatisfy { ch in
                ch.isNumber || "+-*/=<>()[]{}.,:;!|±∓×÷·≤≥≠≈≡∼∝∞∂∇∀∃∈∉⊂⊆⊃⊇∪∩→←⇒⇐↔⇔∑∏∫∮√".contains(ch)
            }
            st.isItalic = !isNumberOrOp
        }
        return layoutText(text, fontSize: fontSize, style: st)
    }

    static func layoutText(_ text: String, fontSize: Double, style: TextStyle) -> OMMLMathBox {
        let asc = fontSize * 0.88
        let desc = fontSize * 0.27
        guard !text.isEmpty else {
            return OMMLMathBox(elements: [], width: 0, ascent: asc, descent: desc)
        }
        var st = style
        st.fontSize = fontSize
        let width = measureAdvance(text, fontSize: fontSize, style: st)
        var body = TextBody(text, style: st, insets: .zero)
        body.wrapsText = false
        let frame = OfficeFrame.pt(x: 0, y: 0, width: max(1, width + fontSize * 0.18), height: asc + desc)
        return OMMLMathBox(
            elements: [.textBox(TextBox(body, frame: frame))],
            width: width,
            ascent: asc,
            descent: desc
        )
    }

    static func measureAdvance(_ text: String, fontSize: Double, style: TextStyle = TextStyle()) -> Double {
        let bold = style.isBold == true
        let italic = style.isItalic == true
        let primary = OfficeFontRegistry.shared.resolveFont(
            family: style.fonts.latin ?? "Cambria Math",
            bold: bold,
            italic: italic
        )
        let tokens = OfficeFontRegistry.shared.shapeText(
            text,
            primary: primary,
            bold: bold,
            italic: italic
        )
        guard !tokens.isEmpty else { return fontSize * 0.25 }

        var total = 0.0
        for tok in tokens {
            switch tok {
            case .newline:
                break
            case .tab:
                total += fontSize * 1.20
            case .resolved(_, let resolved):
                let upm = Double(max(1, resolved.font.unitsPerEm))
                total += (Double(resolved.font.advanceWidth(for: resolved.glyphID)) / upm) * fontSize
            case .fallbackScalar(let scalar):
                total += fallbackScalarRatio(scalar) * fontSize
            }
        }
        return max(fontSize * 0.25, total)
    }

    private static func fallbackScalarRatio(_ scalar: UInt32) -> Double {
        if (0x0300...0x036F).contains(scalar) || (0x20D0...0x20FF).contains(scalar) {
            return 0.0
        }
        if scalar < 0x80, let u8 = UInt8(exactly: scalar) {
            let ch = Character(UnicodeScalar(u8))
            if ch == " " { return 0.30 }
            if "il1.,:;!'|()[]{}".contains(ch) { return 0.33 }
            if "mwMW@%".contains(ch) { return 0.82 }
            if "+-=<>~^".contains(ch) { return 0.68 }
            return 0.56
        }
        if (0x2008...0x200A).contains(scalar) || scalar == 0x202F || scalar == 0x205F {
            return 0.18
        }
        if scalar == 0x00A0 { return 0.30 }
        if (0x2E80...0x9FFF).contains(scalar)
            || (0xAC00...0xD7AF).contains(scalar)
            || (0xF900...0xFAFF).contains(scalar)
            || (0xFF01...0xFF60).contains(scalar)
            || (0x20000...0x2FA1F).contains(scalar) {
            return 1.00
        }
        if let uni = UnicodeScalar(scalar) {
            let ch = Character(uni)
            if "′″‴∣∥⟨⟩⌊⌋⌈⌉·•".contains(ch) { return 0.38 }
            if "∫∮".contains(ch) { return 0.52 }
            if "∬∭".contains(ch) { return 0.78 }
            if "∑∏∐⋃⋂⨁⨂".contains(ch) { return 0.85 }
        }
        if (0x03B1...0x03C9).contains(scalar)
            || (0x03D0...0x03F6).contains(scalar)
            || scalar == 0x210F || scalar == 0x2113 || scalar == 0x2202 {
            return 0.58
        }
        if (0x0391...0x03A9).contains(scalar) { return 0.68 }
        if (0x2190...0x22FF).contains(scalar)
            || scalar == 0x00B1 || scalar == 0x00D7 || scalar == 0x00F7 {
            return 0.72
        }
        return 0.64
    }

    static func strokeColor(from style: TextStyle) -> OfficeColor {
        style.color ?? .black
    }

    static func ruleElement(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        color: OfficeColor
    ) -> PageElement {
        .shape(AutoShape(
            .rectangle,
            frame: .pt(x: x, y: y, width: max(0.5, width), height: max(0.5, height)),
            fill: .solid(color),
            stroke: nil
        ))
    }

    // MARK: - Fractions, Scripts and Radicals

    private static func layoutScriptOrFraction(
        _ node: OMMLNode,
        fontSize: Double,
        style: TextStyle,
        isDisplay: Bool,
        depth: Int
    ) -> OMMLMathBox {
        let axisShift = fontSize * 0.28
        let scriptSz = max(6.0, fontSize * 0.68)

        switch node {
        case .fraction(let num, let den, let type):
            let childSz = isDisplay ? max(7.0, fontSize * 0.90) : max(6.5, fontSize * 0.76)
            let numBox = layoutSequence(num, fontSize: childSz, style: style, isDisplay: false, depth: depth + 1)
            let denBox = layoutSequence(den, fontSize: childSz, style: style, isDisplay: false, depth: depth + 1)
            if type == .linear || type == .skewed {
                var slashSt = style
                slashSt.isItalic = false
                let slash = layoutText("/", fontSize: fontSize, style: slashSt)
                return layoutSequenceBlocks([numBox, slash, denBox])
            }
            let pad = 2.5
            let totalW = max(numBox.width, denBox.width) + pad * 2
            let gap = max(1.4, fontSize * 0.13)
            let barH = max(0.6, fontSize * 0.06)
            var elems = numBox.translated(dx: (totalW - numBox.width) / 2, dy: 0)
            let barY = numBox.height + gap
            if type == .bar {
                elems.append(ruleElement(
                    x: 1, y: barY, width: max(2, totalW - 2), height: barH, color: strokeColor(from: style)
                ))
            }
            let denY = barY + (type == .bar ? barH : 0) + gap
            elems += denBox.translated(dx: (totalW - denBox.width) / 2, dy: denY)
            let totalH = denY + denBox.height
            let asc = barY + (type == .bar ? barH / 2 : 0) + axisShift
            return OMMLMathBox(elements: elems, width: totalW + 1, ascent: asc, descent: max(1, totalH - asc))

        case .superscript(let base, let sup):
            let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            let sBox = layoutSequence(sup, fontSize: scriptSz, style: style, isDisplay: false, depth: depth + 1)
            return placePostScripts(base: bBox, sub: nil, sup: sBox, fontSize: fontSize)

        case .subscriptNode(let base, let sub):
            let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            let sBox = layoutSequence(sub, fontSize: scriptSz, style: style, isDisplay: false, depth: depth + 1)
            return placePostScripts(base: bBox, sub: sBox, sup: nil, fontSize: fontSize)

        case .subSuperscript(let base, let sub, let sup):
            let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            let subBox = layoutSequence(sub, fontSize: scriptSz, style: style, isDisplay: false, depth: depth + 1)
            let supBox = layoutSequence(sup, fontSize: scriptSz, style: style, isDisplay: false, depth: depth + 1)
            return placePostScripts(base: bBox, sub: subBox, sup: supBox, fontSize: fontSize)

        case .preSubSuperscript(let sub, let sup, let base):
            let bBox = layoutSequence(base, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
            let subBox = sub.isEmpty
                ? nil
                : layoutSequence(sub, fontSize: scriptSz, style: style, isDisplay: false, depth: depth + 1)
            let supBox = sup.isEmpty
                ? nil
                : layoutSequence(sup, fontSize: scriptSz, style: style, isDisplay: false, depth: depth + 1)
            return placePreScripts(sub: subBox, sup: supBox, base: bBox, fontSize: fontSize)

        case .radical(let deg, let rad):
            return layoutRadical(
                degree: deg, radicand: rad, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth
            )
        default:
            return OMMLMathBox(elements: [], width: 0, ascent: fontSize * 0.85, descent: fontSize * 0.25)
        }
    }

    static func layoutSequenceBlocks(_ boxes: [OMMLMathBox]) -> OMMLMathBox {
        let maxAsc = boxes.map(\.ascent).max() ?? 8
        let maxDesc = boxes.map(\.descent).max() ?? 3
        var elems: [PageElement] = []
        var x = 0.0
        for b in boxes {
            elems += b.translated(dx: x, dy: maxAsc - b.ascent)
            x += b.width
        }
        return OMMLMathBox(elements: elems, width: x, ascent: maxAsc, descent: maxDesc)
    }

    static func placePostScripts(
        base: OMMLMathBox,
        sub: OMMLMathBox?,
        sup: OMMLMathBox?,
        fontSize: Double
    ) -> OMMLMathBox {
        let supShift = max(fontSize * 0.38, base.ascent * 0.55)
        let subShift = max(fontSize * 0.20, base.descent * 0.75)
        let newAsc = max(base.ascent, sup.map { supShift + $0.ascent } ?? 0)
        let newDesc = max(base.descent, sub.map { subShift + $0.descent } ?? 0)

        var elems = base.translated(dx: 0, dy: newAsc - base.ascent)
        var scriptW = 0.0
        if let sup {
            let supY = newAsc - supShift - sup.ascent
            elems += sup.translated(dx: base.width + 0.5, dy: supY)
            scriptW = max(scriptW, sup.width)
        }
        if let sub {
            let subY = newAsc + subShift - sub.ascent
            elems += sub.translated(dx: base.width + 0.5, dy: subY)
            scriptW = max(scriptW, sub.width)
        }
        return OMMLMathBox(elements: elems, width: base.width + scriptW + 1.0, ascent: newAsc, descent: newDesc)
    }

    private static func placePreScripts(
        sub: OMMLMathBox?,
        sup: OMMLMathBox?,
        base: OMMLMathBox,
        fontSize: Double
    ) -> OMMLMathBox {
        let supShift = max(fontSize * 0.38, base.ascent * 0.55)
        let subShift = max(fontSize * 0.20, base.descent * 0.75)
        let newAsc = max(base.ascent, sup.map { supShift + $0.ascent } ?? 0)
        let newDesc = max(base.descent, sub.map { subShift + $0.descent } ?? 0)
        let preW = max(sub?.width ?? 0, sup?.width ?? 0)

        var elems: [PageElement] = []
        if let sup {
            let supY = newAsc - supShift - sup.ascent
            elems += sup.translated(dx: preW - sup.width, dy: supY)
        }
        if let sub {
            let subY = newAsc + subShift - sub.ascent
            elems += sub.translated(dx: preW - sub.width, dy: subY)
        }
        elems += base.translated(dx: preW + 0.8, dy: newAsc - base.ascent)
        return OMMLMathBox(elements: elems, width: preW + 0.8 + base.width, ascent: newAsc, descent: newDesc)
    }

    private static func layoutRadical(
        degree: [OMMLNode]?,
        radicand: [OMMLNode],
        fontSize: Double,
        style: TextStyle,
        isDisplay: Bool,
        depth: Int
    ) -> OMMLMathBox {
        let radBox = layoutSequence(radicand, fontSize: fontSize, style: style, isDisplay: isDisplay, depth: depth + 1)
        let barH = max(0.6, fontSize * 0.06)
        let topGap = max(1.5, fontSize * 0.14)
        let symW = max(7.0, fontSize * 0.65)
        let degBox: OMMLMathBox? = if let degree, !degree.isEmpty {
            layoutSequence(degree, fontSize: max(5.5, fontSize * 0.56), style: style, isDisplay: false, depth: depth + 1)
        } else {
            nil
        }

        let leadX = max(0, (degBox?.width ?? 0) - symW * 0.45)
        let barX = leadX + symW
        let totalInnerH = barH + topGap + radBox.height
        let color = strokeColor(from: style)
        let stroke = OfficeStrokeStyle(width: .pt(max(0.7, barH)), color: color)

        var elems: [PageElement] = []
        var topOffset = 0.0
        if let degBox {
            let hookY = totalInnerH * 0.52
            if degBox.height > hookY {
                topOffset = degBox.height - hookY
            }
            elems += degBox.translated(dx: 0, dy: max(0, topOffset + hookY - degBox.height - 1))
        }

        let y0 = topOffset
        let hookStartY = y0 + totalInnerH * 0.56
        let bottomY = y0 + totalInnerH - 0.5
        let checkMidX = leadX + symW * 0.42

        // Radical symbol: hook -> bottom vertex -> top of vinculum + horizontal vinculum bar
        elems.append(.connector(Connector(
            frame: .pt(x: leadX, y: hookStartY, width: checkMidX - leadX, height: bottomY - hookStartY),
            stroke: stroke
        )))
        let upPath = CustomGeometry(paths: [CustomPath(
            width: 100,
            height: 100,
            commands: [.moveTo(x: 0, y: 100), .lineTo(x: 100, y: 0)]
        )])
        elems.append(.shape(AutoShape(
            .rectangle,
            customGeometry: upPath,
            frame: .pt(x: checkMidX, y: y0, width: barX - checkMidX, height: bottomY - y0),
            fill: .none,
            stroke: stroke
        )))
        elems.append(ruleElement(x: barX, y: y0, width: radBox.width + 2, height: barH, color: color))
        elems += radBox.translated(dx: barX + 1, dy: y0 + barH + topGap)

        let asc = y0 + barH + topGap + radBox.ascent
        return OMMLMathBox(elements: elems, width: barX + radBox.width + 3, ascent: asc, descent: radBox.descent)
    }
}
