import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Areas That Text Flows Around

/// A part of a column that text goes around, in points from the top left corner of the column.
struct WordWrapArea: Hashable {
    struct Point: Hashable { var x: Double, y: Double }

    var left: Double
    var right: Double
    var top: Double
    var bottom: Double
    /// Outline of a tight wrap; a rectangle has none.
    var outline: [Point] = []
    /// Space beside the outline. The edges of a rectangle include it.
    var margins = (left: 0.0, right: 0.0)

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.left == rhs.left && lhs.right == rhs.right && lhs.top == rhs.top && lhs.bottom == rhs.bottom && lhs.outline == rhs.outline
    }

    func hash(into hasher: inout Hasher) {
        for value in [left, right, top, bottom] { hasher.combine(value) }
    }

    /// The part of a line from `top` to `bottom` that the area covers.
    func span(from top: Double, to bottom: Double) -> (left: Double, right: Double)? {
        guard self.top < bottom, top < self.bottom, left < right else { return nil }
        guard outline.count > 2 else { return (left, right) }
        var (low, high) = (Double.infinity, -Double.infinity)
        for (index, start) in outline.enumerated() {
            let end = outline[(index + 1) % outline.count]
            // The part of this edge at the height of the line.
            let (first, last) = start.y <= end.y ? (start, end) : (end, start)
            guard first.y <= bottom, last.y >= top else { continue }
            for y in [max(top, first.y), min(bottom, last.y)] {
                let share = last.y > first.y ? (y - first.y) / (last.y - first.y) : 0
                let x = first.x + (last.x - first.x) * share
                (low, high) = (min(low, x), max(high, x))
            }
            if last.y == first.y { (low, high) = (min(low, first.x, last.x), max(high, first.x, last.x)) }
        }
        guard low <= high else { return nil }
        // An open side of the area stays open.
        return (left == -.infinity ? left : low - margins.left, right == .infinity ? right : high + margins.right)
    }

    /// The area as text that runs from right to left counts, from the right edge of a column of `width`.
    func mirrored(in width: Double) -> WordWrapArea {
        var result = self
        (result.left, result.right) = (width - right, width - left)
        result.outline = outline.map { Point(x: width - $0.x, y: $0.y) }
        result.margins = (margins.right, margins.left)
        return result
    }

    func moved(x: Double, y: Double) -> WordWrapArea {
        var result = self
        result.left += x
        result.right += x
        result.top += y
        result.bottom += y
        result.outline = outline.map { Point(x: $0.x + x, y: $0.y + y) }
        return result
    }
}

/// Where the lines of a paragraph find room beside such areas.
struct WordWrapSpace {
    /// Narrower gaps stay empty: 300 twips, as in LibreOffice, which measured it in documents of Word.
    static let smallestGap = 15.0

    private(set) var areas: [WordWrapArea]
    /// Those of the next column, for lines that this one has no room for.
    private var following: [WordWrapArea]
    /// Where the next line starts.
    private(set) var y: Double
    private var limit: Double

    init(areas: [WordWrapArea], following: [WordWrapArea], y: Double, limit: Double) {
        (self.areas, self.following, self.y, self.limit) = (areas, following, y, limit)
    }

    mutating func advance(by height: Double) { y += height }

    /// Moves on to the next column if a line of `height` does not fit into this one.
    mutating func turn(forLineOf height: Double) {
        guard y + height > limit, y > 0 else { return }
        (areas, following, y, limit) = (following, [], 0, .infinity)
    }

    /// The gaps for a line of `height` between `left` and `right`, and how far down the line has to go for them.
    func gaps(height: Double, left: Double, right: Double) -> (skipped: Double, gaps: [(left: Double, right: Double)]) {
        var top = y
        while true {
            var free = [(left: left, right: right)]
            var next = Double.infinity
            for area in areas {
                guard let span = area.span(from: top, to: top + height) else { continue }
                next = min(next, area.bottom)
                free = free.flatMap { gap -> [(left: Double, right: Double)] in
                    guard span.left < gap.right, gap.left < span.right else { return [gap] }
                    return [(gap.left, span.left), (span.right, gap.right)].filter { $0.0 < $0.1 }
                }
            }
            guard next < .infinity else { return (top - y, free) }
            let wide = free.filter { $0.right - $0.left >= min(Self.smallestGap, right - left) }
            if !wide.isEmpty { return (top - y, wide) }
            top = max(next, top + 0.5)
        }
    }
}

// MARK: - Floating Objects

private struct WordFloatingFrame {
    var x: Double
    /// From the top of the page or, for `isOnPage == false`, of the paragraph.
    var y: Double
    var width: Double
    var height: Double
    var isOnPage = false
}

/// Where a floating object stands (`wp:positionH` and `wp:positionV`) and how text goes around it.
struct WordFloatingObject: Sendable {
    let width: Double
    let height: Double
    let rotation: Double
    private(set) var horizontal: WordHorizontalAnchor
    private(set) var vertical: WordVerticalAnchor
    let wrap: WordWrapMode
    private let horizontalOffset: Double
    private(set) var verticalOffset: Double
    /// `wp:align`, which the file has instead of an offset.
    private var horizontalAlignment: String?
    private var verticalAlignment: String?
    /// Offsets as a share of what they count in (`wp14:pctPosHOffset`).
    private var horizontalShare: Double?
    private var verticalShare: Double?
    /// Whether a cell grows with the object.
    private(set) var isLaidOutInCell = true
    /// `bothSides`, `left`, `right` or `largest`.
    private var side = "bothSides"
    /// Distances from the text. These are those that saving writes.
    private var distances = (top: 0.0, bottom: 0.0, left: 9.0, right: 9.0)
    /// Outline of a tight wrap, in shares of the size.
    private var outline: [WordWrapArea.Point] = []

    init?(_ inline: WordInline) {
        switch inline {
        case .image(let image):
            self.init(
                size: (image.width, image.height), rotation: image.rotation, placement: image.placement,
                horizontal: image.horizontalAnchor, vertical: image.verticalAnchor, source: image.source.value?.core.first
            )
        case .shape(let shape):
            self.init(
                size: (shape.width, shape.height), rotation: shape.rotation, placement: shape.placement,
                horizontal: shape.horizontalAnchor, vertical: shape.verticalAnchor, source: shape.source.value?.core.first
            )
        case .chart(let chart):
            self.init(
                size: (chart.width, chart.height), rotation: 0, placement: chart.placement,
                horizontal: chart.horizontalAnchor, vertical: chart.verticalAnchor, source: chart.source.value?.core.first
            )
        case .preserved(let node):
            guard let object = node.drawing.value?.object?.floating else { return nil }
            self = object
        default: return nil
        }
    }

    /// `source` holds the `wp:anchor`, if there is one.
    init?(
        size: (width: Double, height: Double), rotation: Double, placement: WordImagePlacement,
        horizontal: WordHorizontalAnchor, vertical: WordVerticalAnchor, source: SwiftOfficeCore.XMLElement?
    ) {
        (width, height, self.rotation) = (size.width, size.height, rotation)
        (self.horizontal, self.vertical) = (horizontal, vertical)
        guard case .floating(let horizontalOffset, let verticalOffset, let wrap) = placement else { return nil }
        guard [width, height, horizontalOffset, verticalOffset].allSatisfy(\.isFinite), max(width, height) > 0 else { return nil }
        (self.horizontalOffset, self.verticalOffset, self.wrap) = (horizontalOffset, verticalOffset, wrap)

        guard let anchor = source?.localName == "anchor" ? source : source?.firstDescendant(localName: "anchor") else { return }
        func text(_ element: SwiftOfficeCore.XMLElement?) -> String? {
            element?.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        isLaidOutInCell = !["0", "false", "off"].contains(anchor.attribute(localName: "layoutInCell"))
        // An offset set after loading replaces the alignment.
        if horizontalOffset == 0 { horizontalAlignment = text(anchor.firstChild(localName: "positionH")?.firstChild(localName: "align")) }
        if verticalOffset == 0 { verticalAlignment = text(anchor.firstChild(localName: "positionV")?.firstChild(localName: "align")) }
        // Shares stand in a choice for newer versions, which the reader does not look into.
        func share(_ axis: String) -> (share: Double, relativeFrom: String?)? {
            for choice in anchor.children(localName: "AlternateContent").compactMap({ $0.firstChild(localName: "Choice") }) {
                guard let position = choice.firstChild(localName: "position\(axis)"),
                      let value = text(position.firstChild(localName: "pctPos\(axis)Offset")).flatMap(Double.init),
                      abs(value) <= 1_000_000 else { continue }
                return (value / 100_000, position.attribute(localName: "relativeFrom"))
            }
            return nil
        }
        if horizontalOffset == 0, let found = share("H") {
            horizontalShare = found.share
            self.horizontal = found.relativeFrom.flatMap(WordHorizontalAnchor.init) ?? horizontal
        }
        if verticalOffset == 0, let found = share("V") {
            verticalShare = found.share
            self.vertical = found.relativeFrom.flatMap(WordVerticalAnchor.init) ?? vertical
        }
        func distance(_ name: String) -> Double {
            let value = anchor.attribute(localName: name).flatMap(Double.init) ?? 0
            return value.isFinite ? min(720, max(0, value / WordXML.emuPerPoint)) : 0
        }
        distances = (distance("distT"), distance("distB"), distance("distL"), distance("distR"))
        let element = anchor.elementChildren.first { $0.localName.hasPrefix("wrap") }
        side = element?.attribute(localName: "wrapText") ?? side
        if wrap == .tight || wrap == .through {
            outline = (element?.firstChild(localName: "wrapPolygon")?.elementChildren ?? []).prefix(2_000).compactMap { point in
                guard let x = point.attribute(localName: "x").flatMap(Double.init),
                      let y = point.attribute(localName: "y").flatMap(Double.init), abs(x) < 1e6, abs(y) < 1e6 else { return nil }
                return WordWrapArea.Point(x: x / 21_600, y: y / 21_600)
            }
        }
    }

    /// A VML element with the position in its style. `offset` is that of the element, in points.
    init?(
        vml style: WordVMLStyle, wrap element: SwiftOfficeCore.XMLElement?, outline points: String?, offset: (x: Double, y: Double),
        size: (width: Double, height: Double), rotation: Double
    ) {
        guard max(size.width, size.height) > 0 else { return nil }
        (width, height, self.rotation) = (size.width, size.height, rotation)
        horizontal = switch style["mso-position-horizontal-relative"] ?? element?.attribute(localName: "anchorx") {
        case "page": .page
        case "margin": .margin
        case "left-margin-area": .leftMargin
        case "right-margin-area": .rightMargin
        case "inner-margin-area": .insideMargin
        case "outer-margin-area": .outsideMargin
        case "char": .character
        default: .column
        }
        vertical = switch style["mso-position-vertical-relative"] ?? element?.attribute(localName: "anchory") {
        case "page": .page
        case "margin": .margin
        case "top-margin-area": .topMargin
        case "bottom-margin-area": .bottomMargin
        case "inner-margin-area": .insideMargin
        case "outer-margin-area": .outsideMargin
        case "line": .line
        default: .paragraph
        }
        wrap = switch element?.attribute(localName: "type") {
        case "square": .square
        case "tight": .tight
        case "through": .through
        case "topAndBottom": .topAndBottom
        default: (style["z-index"].flatMap(Double.init) ?? 0) < 0 ? .behindText : .inFrontOfText
        }
        (horizontalOffset, verticalOffset) = offset
        horizontalAlignment = style["mso-position-horizontal"]
        verticalAlignment = style["mso-position-vertical"]
        horizontalShare = style["mso-left-percent"].flatMap(Double.init).flatMap { abs($0) <= 10_000 ? $0 / 1_000 : nil }
        verticalShare = style["mso-top-percent"].flatMap(Double.init).flatMap { abs($0) <= 10_000 ? $0 / 1_000 : nil }
        side = element?.attribute(localName: "side").map { $0 == "both" ? "bothSides" : $0 } ?? side
        func distance(_ name: String, _ standard: Double) -> Double {
            style.points("mso-wrap-distance-" + name).map { min(720, max(0, $0)) } ?? standard
        }
        distances = (distance("top", 0), distance("bottom", 0), distance("left", 9), distance("right", 9))
        if wrap == .tight || wrap == .through {
            let numbers = (points ?? "").split { $0 == " " || $0 == "," }.prefix(4_000).map { Double($0) ?? 0 }
            outline = stride(from: 0, to: numbers.count - 1, by: 2).compactMap {
                abs(numbers[$0]) < 1e6 && abs(numbers[$0 + 1]) < 1e6
                    ? WordWrapArea.Point(x: numbers[$0] / 21_600, y: numbers[$0 + 1] / 21_600) : nil
            }
        }
    }

    init(_ frame: WordFrame, width: Double, height: Double) {
        (self.width, self.height, rotation) = (width, height, 0)
        let isInMargin = frame.dropCap == .margin
        (horizontal, vertical) = (isInMargin ? .column : frame.horizontalAnchor, frame.isAtText ? .paragraph : frame.verticalAnchor)
        horizontalOffset = isInMargin ? -width - frame.rightSpace : frame.x
        verticalOffset = frame.verticalAlignment == nil ? frame.y : 0
        horizontalAlignment = isInMargin ? nil : frame.horizontalAlignment
        verticalAlignment = frame.isAtText ? nil : frame.verticalAlignment
        // The space above does not reach into the paragraph above, which would move the frame together with its own paragraph.
        let above = frame.isAtText ? min(frame.topSpace, max(0, verticalOffset)) : frame.topSpace
        distances = (above, frame.bottomSpace, frame.leftSpace, frame.rightSpace)
        wrap = switch frame.wrap {
        case .around, .largerSide: isInMargin ? .inFrontOfText : .square
        case .below: .topAndBottom
        case .none: .inFrontOfText
        }
        if frame.wrap == .largerSide { side = "largest" }
        // A drop cap is as high as the lines beside it, but only about.
        if frame.dropCap == .drop { distances.bottom -= 2 }
    }

    func moved(down distance: Double) -> WordFloatingObject {
        var result = self
        result.verticalOffset += distance
        return result
    }

    /// Text goes around the object, or continues below it.
    var movesText: Bool {
        switch wrap {
        case .square, .tight, .through, .topAndBottom: true
        case .inline, .behindText, .inFrontOfText: false
        }
    }

    fileprivate func x(in length: Double, size: Double, slack: Double = 0) -> Double {
        horizontalShare.map { $0 * length } ?? Self.offset(horizontalOffset, horizontalAlignment, in: length, size: size, slack: slack)
    }

    fileprivate func y(in length: Double, size: Double, slack: Double = 0) -> Double {
        verticalShare.map { $0 * length } ?? Self.offset(verticalOffset, verticalAlignment, in: length, size: size, slack: slack)
    }

    /// `slack` is how far a turned object reaches out of its frame on either side.
    private static func offset(_ distance: Double, _ alignment: String?, in length: Double, size: Double, slack: Double) -> Double {
        switch alignment {
        case "left", "top", "inside": slack
        case "center": (length - size) / 2
        case "right", "bottom", "outside": length - size - slack
        default: distance
        }
    }

    /// The part of the page that the height counts from, unless that is the text.
    fileprivate func verticalArea(on page: WordPageSetup) -> (start: Double, length: Double)? {
        let margins = page.margins
        return switch vertical {
        case .paragraph, .line: nil
        case .page: (0, page.height)
        case .margin: (margins.top, page.height - margins.top - margins.bottom)
        case .topMargin, .insideMargin: (0, margins.top)
        case .bottomMargin, .outsideMargin: (page.height - margins.bottom, margins.bottom)
        }
    }

    /// What the object at `frame` takes from a column of `width`.
    fileprivate func area(at frame: WordFloatingFrame, columnWidth: Double) -> WordWrapArea {
        // A turned object takes the room of the box around it.
        let angle = rotation * .pi / 180
        let turnedWidth = abs(frame.width * cos(angle)) + abs(frame.height * sin(angle))
        let turnedHeight = abs(frame.width * sin(angle)) + abs(frame.height * cos(angle))
        let (centerX, centerY) = (frame.x + frame.width / 2, frame.y + frame.height / 2)
        var area = WordWrapArea(
            left: centerX - turnedWidth / 2 - distances.left, right: centerX + turnedWidth / 2 + distances.right,
            top: centerY - turnedHeight / 2 - distances.top, bottom: centerY + turnedHeight / 2 + distances.bottom
        )
        if wrap == .topAndBottom {
            (area.left, area.right) = (-.infinity, .infinity)
            return area
        }
        if outline.count > 2 {
            area.outline = outline.map {
                let (x, y) = (($0.x - 0.5) * frame.width, ($0.y - 0.5) * frame.height)
                return .init(x: centerX + x * cos(angle) - y * sin(angle), y: centerY + x * sin(angle) + y * cos(angle))
            }
            area.margins = (distances.left, distances.right)
        }
        let isLeftLarger = area.left > columnWidth - area.right
        if side == "right" || (side == "largest" && !isLeftLarger) { area.left = -.infinity }
        if side == "left" || (side == "largest" && isLeftLarger) { area.right = .infinity }
        return area
    }
}

extension WordImage {
    /// Clockwise, as in the file it was read from.
    var rotation: Double {
        let transform = source.value?.core.first?.firstDescendant(localName: "spPr")?.firstChild(localName: "xfrm")
        let angle = (transform?.attribute(localName: "rot").flatMap(Double.init) ?? 0) / 60_000
        return angle.isFinite ? angle.truncatingRemainder(dividingBy: 360) : 0
    }
}

extension WordFlow {
    /// What text goes around in a column: objects in the text, in the header and in the footer.
    func areas(ofColumn index: Int) -> [WordWrapArea] {
        let own = wrapAreas[index] ?? []
        guard !marginAreas.isEmpty else { return own }
        let columns = max(1, fieldContext.columnsPerPage)
        let page = index / columns
        let (x, y) = (-columnStart(index % columns), -top(ofColumn: index))
        return own + marginAreas[WordPageBody.index(ofPage: page)].map { $0.moved(x: x, y: y) }
    }

    var currentWrapAreas: [WordWrapArea] { areas(ofColumn: completed.count) }

    /// The areas on the last page of the text, from the corner of that page.
    func areasOnLastPage(leftMargin: Double) -> [WordWrapArea] {
        let columns = max(1, fieldContext.columnsPerPage)
        let first = completed.count - completed.count % columns
        var result: [WordWrapArea] = []
        for column in first..<(first + columns) {
            let (x, y) = (leftMargin + columnStart(column - first), top(ofColumn: column))
            for area in (wrapAreas[column] ?? []).lazy.map({ $0.moved(x: x, y: y) }) where !result.contains(area) { result.append(area) }
        }
        return result
    }

    /// Where a column begins on its page.
    private func top(ofColumn index: Int) -> Double {
        let page = index / max(1, fieldContext.columnsPerPage)
        guard !bodies.isEmpty else { return marginTop }
        let body = bodies[WordPageBody.index(ofPage: page)]
        return body.start + (page < leadingPageHeights.count ? body.height - leadingPageHeights[page] : 0)
    }

    private var columnTop: Double { top(ofColumn: completed.count) }

    /// Where a column of the page starts, from the left edge of the text.
    func columnStart(_ index: Int) -> Double {
        if !columnStarts.isEmpty { return columnStarts[index % columnStarts.count] }
        let columns = Double(max(1, fieldContext.columnsPerPage))
        return columns > 1 ? Double(index) * (width + max(0, fullPageTextWidth - width * columns) / (columns - 1)) : 0
    }

    /// The frame of an object that counts from `paragraphTop`, where its paragraph starts: from there, or from the top of the
    /// page. Horizontally, everything counts from the left edge of the column.
    private func frame(of object: WordFloatingObject, paragraphTop: Double) -> WordFloatingFrame {
        let (maxWidth, maxHeight) = (pageSetup?.width ?? width, pageSetup?.height ?? activeColumnMaxHeight)
        let factor = min(1, maxWidth / max(1, object.width), maxHeight / max(1, object.height))
        let (drawW, drawH) = (object.width * factor, object.height * factor)
        guard let page = pageSetup else {
            let x = object.x(in: width, size: drawW)
            let y = max(0, object.y(in: 0, size: 0))
            return WordFloatingFrame(x: max(0, min(width - drawW, x)), y: y, width: drawW, height: drawH)
        }
        let textLeft = -columnStart(completed.count % max(1, fieldContext.columnsPerPage))
        let pageLeft = textLeft - page.margins.left
        let area: (start: Double, length: Double) = switch object.horizontal {
        case .column, .character: (0, width)
        case .margin: (textLeft, page.textWidth)
        case .page: (pageLeft, page.width)
        case .leftMargin, .insideMargin: (pageLeft, page.margins.left)
        case .rightMargin, .outsideMargin: (textLeft + page.textWidth, page.margins.right)
        }
        // The edges of a turned object are aligned, not those of its frame.
        let angle = object.rotation * .pi / 180
        let slackX = (abs(drawW * cos(angle)) + abs(drawH * sin(angle)) - drawW) / 2
        let slackY = (abs(drawW * sin(angle)) + abs(drawH * cos(angle)) - drawH) / 2
        let (left, right) = (pageLeft + min(0, slackX), pageLeft + page.width - drawW - min(0, slackX))
        let x = max(left, min(right, area.start + object.x(in: area.length, size: drawW, slack: slackX)))
        if let area = object.verticalArea(on: page) {
            let y = area.start + object.y(in: area.length, size: drawH, slack: slackY)
            let (top, bottom) = (min(0, slackY), page.height - drawH - min(0, slackY))
            return WordFloatingFrame(x: x, y: max(top, min(bottom, y)), width: drawW, height: drawH, isOnPage: true)
        }
        // An object that text goes around stays on the page of its paragraph.
        let room = object.movesText ? page.height - columnTop - paragraphTop - drawH : .infinity
        return WordFloatingFrame(x: x, y: min(room, object.y(in: 0, size: 0)), width: drawW, height: drawH)
    }

    /// `frame` below those of `others` that it would cover.
    func placed(_ frame: WordFloatingObject, below others: [WordFloatingObject]) -> WordFloatingObject {
        let top = current.height + spacing
        func area(_ object: WordFloatingObject) -> WordWrapArea {
            object.area(at: self.frame(of: object, paragraphTop: top), columnWidth: width)
        }
        return others.map(area).sorted { $0.top < $1.top }.reduce(frame) {
            let (own, other) = (area($0), $1)
            let isBeside = own.right <= other.left || own.left >= other.right
            return isBeside || own.top >= other.bottom || own.bottom <= other.top ? $0 : $0.moved(down: other.bottom - own.top)
        }
    }

    /// Key in `wrapAreas` for objects in headers and footers that only the text of the page goes around.
    static let bodyOnly = -1

    /// Text of a header or footer does not make way for top-and-bottom objects there, and for others only since Word 2013.
    /// LibreOffice found that out from documents of Word.
    private func leavesText(_ object: WordFloatingObject) -> Bool {
        isMargin && (object.wrap == .topAndBottom || resolvedStyles.layout.compatibilityMode < 15)
    }

    /// Reserves the room of the objects anchored in a paragraph before its lines are laid out. `lead` is the part of the
    /// distance above the paragraph that its own space before adds.
    mutating func reserveAreas(for inlines: ArraySlice<WordInline>, paragraphTop: Double, lead: Double) {
        let columns = max(1, fieldContext.columnsPerPage)
        let index = completed.count
        for object in inlines.lazy.compactMap(WordFloatingObject.init) where object.movesText {
            let origin = paragraphTop - (object.vertical == .paragraph ? lead : 0)
            var frame = frame(of: object, paragraphTop: origin)
            frame.y += frame.isOnPage ? -columnTop : origin
            let area = object.area(at: frame, columnWidth: width)
            if object.isLaidOutInCell { objectBottom = max(objectBottom, area.bottom) }
            if leavesText(object) {
                wrapAreas[Self.bodyOnly, default: []].append(area)
                continue
            }
            // Text above the paragraph, and in the other columns of the page, goes around the object too.
            let firstColumn = index - index % columns
            for column in firstColumn..<(firstColumn + columns) where column == index || pageSetup != nil {
                let own = area.moved(x: columnStart(index - firstColumn) - columnStart(column - firstColumn), y: 0)
                let width = columnWidths.isEmpty ? width : columnWidths[column - firstColumn]
                guard own.left < width, own.right > 0, column == index || object.wrap != .topAndBottom else { continue }
                if wrapAreas[column]?.contains(own) != true { wrapAreas[column, default: []].append(own) }
                let isAbove = column < index || (column == index && own.top < min(paragraphTop, current.height) - 0.5)
                if isAbove, pageSetup != nil, earlierAreas[column]?.contains(own) != true {
                    earlierAreas[column, default: []].append(own)
                    raisedAnchors.insert(anchorCount)
                }
            }
        }
    }

    /// The room beside objects for a paragraph that starts at `top`; `nil` where nothing stands in its way.
    func wrapSpace(from top: Double, isRightToLeft: Bool) -> WordWrapSpace? {
        let (own, following) = (currentWrapAreas.filter { $0.bottom > top }, areas(ofColumn: completed.count + 1))
        guard !own.isEmpty || !following.isEmpty else { return nil }
        func ordered(_ list: [WordWrapArea]) -> [WordWrapArea] { isRightToLeft ? list.map { $0.mirrored(in: width) } : list }
        return WordWrapSpace(areas: ordered(own), following: ordered(following), y: top, limit: effectiveColumnLimit(adding: []))
    }

    /// Goes below objects that leave a table between `left` and `right` no room.
    mutating func skipAreas(from left: Double, to right: Double) {
        let top = current.height + spacing
        guard let space = wrapSpace(from: top, isRightToLeft: false) else { return }
        // The height of the first row is not known yet.
        var y = top
        while let bottom = space.areas.lazy.filter({ area in
            area.span(from: y, to: y + 12).map { $0.left < right - 1 && $0.right > left + 1 } ?? false
        }).map(\.bottom).max() { y = max(bottom, y + 0.5) }
        spacing += y - top
    }

    /// Places a drawing that is not part of a line.
    func placeFloatingDrawing(_ drawing: PageElement, _ object: WordFloatingObject, state: inout WordParagraphLayoutState) {
        placeFloatingDrawing(drawing, object, top: state.top, lead: state.lead, in: &state.objects)
        state.hasObjects = true
    }

    /// Places an object in a column that starts at `top`. For `lead`, see `reserveAreas`.
    func placeFloatingDrawing(
        _ drawing: PageElement, _ object: WordFloatingObject, top: Double, lead: Double, in column: inout WordColumn
    ) {
        let lead = object.vertical == .paragraph ? lead : 0
        var frame = frame(of: object, paragraphTop: top - lead)
        if !frame.isOnPage { frame.y -= lead }
        var element = drawing
        element.frame = .pt(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
        switch (frame.isOnPage, object.wrap == .behindText) {
        case (true, true): column.pageBackgroundElements.append(element)
        case (true, false): column.pageElements.append(element)
        case (false, true): column.backgroundElements.append(element)
        case (false, false): column.elements.append(element)
        }
    }
}
