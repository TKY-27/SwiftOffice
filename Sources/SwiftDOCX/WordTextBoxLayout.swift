import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Content of Shapes and Text Boxes

/// Content of a shape that is more than text, laid out like a page of its own.
struct WordShapeContents {
    let size: OfficeSize
    let elements: [PageElement]

    /// `shape` with the content on top. The content takes part in any scaling and rotation of the shape.
    func group(with shape: AutoShape) -> PageElement {
        let area = OfficeFrame(origin: .zero, size: size)
        var background = shape
        background.frame = area
        background.rotation = .zero
        return .group(ShapeGroup(
            frame: shape.frame, childCoordinateFrame: area, elements: [.shape(background)] + elements, rotation: shape.rotation
        ))
    }
}

extension WordFlow {
    /// Lays out the content of a shape that holds pictures, charts, other shapes or tables; `nil` if it is only text,
    /// unless text shall be laid out too.
    func layOutDrawings(in shape: WordShape, look: WordShapeLook, flowsText: Bool) throws -> WordShapeContents? {
        if look.textRotation != 0 { return try layOutTurnedText(in: shape, look: look) }
        guard !shape.textBlocks.isEmpty, flowsText || shape.textBlocks.contains(where: Self.isMoreThanText) else { return nil }
        var padding = shape.padding
        // Ellipses and many others keep text away from their corners.
        if shape.customGeometry == nil, let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
            let area = preset.resolveTextRect(
                width: shape.width, height: shape.height, adjustValues: look.adjustments.mapValues(Double.init)
            )
            padding.left += max(0, area.x)
            padding.top += max(0, area.y)
            padding.right += max(0, shape.width - area.x - area.width)
            padding.bottom += max(0, shape.height - area.y - area.height)
        }
        // The box does not limit its content: Word lets it grow or run over the edge.
        var flow = WordFlow(
            width: max(1, shape.width - padding.left - padding.right),
            height: 100_000,
            depth: depth + 1,
            resolvedStyles: resolvedStyles.coloured(shape.styleTextColor),
            numberingMap: numberingMap,
            fieldContext: fieldContext
        )
        flow.fieldContext.columnsPerPage = 1
        try flow.compose(shape.textBlocks)
        let column = flow.completed.first ?? flow.current
        let room = shape.height - padding.top - padding.bottom - column.height
        let offset: Double = switch shape.verticalAlignment {
        case .top: 0
        case .center: max(0, room / 2)
        case .bottom: max(0, room)
        }
        let (x, y) = (padding.left, padding.top + offset)
        return WordShapeContents(
            size: OfficeSize(width: .pt(shape.width), height: .pt(shape.height)),
            elements: column.placedBackground(x: x, y: y) + column.placed(x: x, y: y)
        )
    }

    /// Text that runs up or down is laid out in a box on its side.
    private func layOutTurnedText(in shape: WordShape, look: WordShapeLook) throws -> WordShapeContents? {
        var (turned, plain) = (shape, look)
        (turned.width, turned.height, plain.textRotation) = (shape.height, shape.width, 0)
        let (own, isDown) = (shape.padding, look.textRotation < 180)
        turned.padding = WordCellPadding(
            top: isDown ? own.right : own.left, bottom: isDown ? own.left : own.right,
            left: isDown ? own.top : own.bottom, right: isDown ? own.bottom : own.top
        )
        return try layOutDrawings(in: turned, look: plain, flowsText: true).map {
            let frame = OfficeFrame.pt(
                x: (shape.width - shape.height) / 2, y: (shape.height - shape.width) / 2, width: shape.height, height: shape.width
            )
            let area = OfficeFrame(origin: .zero, size: $0.size)
            return WordShapeContents(size: OfficeSize(width: .pt(shape.width), height: .pt(shape.height)), elements: [
                .group(ShapeGroup(
                    frame: frame, childCoordinateFrame: area, elements: $0.elements, rotation: look.textRotation
                ))
            ])
        }
    }

    private static func isMoreThanText(_ block: WordBlock) -> Bool {
        func isDrawing(_ inline: WordInline) -> Bool {
            switch inline {
            case .image, .chart, .shape: true
            case .preserved(let node): node.drawing.value != nil
            case .revision(let revision): revision.type == .insertion && revision.content.contains(where: isDrawing)
            default: false
            }
        }
        switch block {
        case .paragraph(let paragraph): return paragraph.content.contains(where: isDrawing)
        case .table: return true
        case .pageBreak, .preserved: return false
        }
    }

    /// The text of a shape that holds nothing else.
    func buildShapeTextBody(_ wordShape: WordShape) -> TextBody? {
        var shapeCounters = WordListCounters()
        let resolvedStyles = resolvedStyles.coloured(wordShape.styleTextColor)
        let textParagraphs: [TextParagraph] = wordShape.textBlocks.compactMap { blk in
            guard case .paragraph(let p) = blk else { return nil }
            let cascade = WordTextCascade(sheet: resolvedStyles, table: [], paragraph: p)
            let pStyle = cascade.appearance().style
            var tRuns: [TextRun] = []
            if let list = p.list {
                let mText = WordNumberingFormatter.formatMarker(
                    for: list, numbering: numberingMap, counters: &shapeCounters
                ).marker
                if !mText.isEmpty { tRuns.append(TextRun("\(mText) ", style: pStyle)) }
            } else {
                shapeCounters.endAnonymousLists()
            }
            for item in flattenForRendering(p.content) {
                switch item {
                case .text(let r):
                    let look = cascade.appearance(of: r.format, link: r.hyperlink)
                    guard !look.isHidden else { break }
                    tRuns += look.runs(of: look.rendered(r.text), hyperlink: r.hyperlink.map { .url($0) })
                case .math(let m):
                    var mStyle = pStyle
                    mStyle.isItalic = true
                    tRuns.append(TextRun(m.text, style: mStyle))
                case .ruby(let rb):
                    tRuns.append(TextRun(rb.base, style: pStyle))
                case .lineBreak:
                    tRuns.append(.lineBreak)
                default:
                    break
                }
            }
            if tRuns.isEmpty { tRuns = [TextRun("", style: pStyle)] }
            // In right-to-left paragraphs, Word's left is where lines start.
            let isRTL = p.isRightToLeft ?? cascade.inherited(\.isRightToLeftParagraph) ?? false
            let align: OfficeTextAlignment = switch p.alignment ?? cascade.inherited(\.alignment) {
            case .left, nil: isRTL ? .trailing : .leading
            case .right: isRTL ? .leading : .trailing
            case .justified: .justified
            case .center: .center
            }
            var paraStyle = ParagraphStyle(alignment: align)
            paraStyle.isRightToLeft = isRTL
            return TextParagraph(runs: tRuns, style: paraStyle)
        }
        guard !textParagraphs.isEmpty else { return nil }
        let anchor: VerticalTextAnchor = switch wordShape.verticalAlignment {
        case .top: .top
        case .center: .middle
        case .bottom: .bottom
        }
        return TextBody(
            paragraphs: textParagraphs,
            insets: OfficeInsets(
                top: .pt(wordShape.padding.top),
                leading: .pt(wordShape.padding.left),
                bottom: .pt(wordShape.padding.bottom),
                trailing: .pt(wordShape.padding.right)
            ),
            verticalAnchor: anchor
        )
    }
}
