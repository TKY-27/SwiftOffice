import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

/// Size and theme of the slide that is being laid out.
public struct LayoutContext: Sendable {
    public var slideSize: OfficeSize
    public var theme: Theme
    package var measurer: any TextMeasuring
    internal var isInsideLayoutContainer: Bool

    package init(
        slideSize: OfficeSize = .widescreen16x9,
        theme: Theme = .office,
        measurer: any TextMeasuring = DefaultTextMeasurer.shared
    ) {
        self.slideSize = slideSize
        self.theme = theme
        self.measurer = measurer
        self.isInsideLayoutContainer = false
    }

    internal func enteringContainer() -> LayoutContext {
        var copy = self
        copy.isInsideLayoutContainer = true
        return copy
    }
}

/// Something that a slide layout can place. Conform to it for your own building blocks.
public protocol SlideContent: Sendable {
    /// The finished elements for the area that the layout gives.
    func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement]
    /// The height that the content needs at a width, or `nil` to share the space that is left.
    func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length?
    /// Share of the free space compared with neighbors, or `nil` to use the size of the content.
    var flexWeight: Double? { get }
}

extension SlideContent {
    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        nil
    }

    public var flexWeight: Double? {
        nil
    }
}

internal protocol FixedWidthProviding {
    var explicitFixedWidth: Length? { get }
}

// MARK: - Result Builders

/// Collects the content of a slide or container from a closure.
@resultBuilder
public struct SlideBuilder: Sendable {
    public static func buildExpression(_ expression: any SlideContent) -> [any SlideContent] {
        [expression]
    }

    public static func buildExpression(_ expression: [any SlideContent]) -> [any SlideContent] {
        expression
    }

    public static func buildExpression<C: SlideContent>(_ expression: [C]) -> [any SlideContent] {
        expression.map { $0 as any SlideContent }
    }

    public static func buildExpression(_ expression: (any SlideContent)?) -> [any SlideContent] {
        if let expression { return [expression] }
        return []
    }

    public static func buildBlock(_ components: [any SlideContent]...) -> [any SlideContent] {
        components.flatMap { $0 }
    }

    public static func buildOptional(_ component: [any SlideContent]?) -> [any SlideContent] {
        component ?? []
    }

    public static func buildEither(first component: [any SlideContent]) -> [any SlideContent] {
        component
    }

    public static func buildEither(second component: [any SlideContent]) -> [any SlideContent] {
        component
    }

    public static func buildArray(_ components: [[any SlideContent]]) -> [any SlideContent] {
        components.flatMap { $0 }
    }

    public static func buildLimitedAvailability(_ component: [any SlideContent]) -> [any SlideContent] {
        component
    }
}

/// Collects the slides of a presentation from a closure.
@resultBuilder
public struct PresentationBuilder: Sendable {
    public static func buildExpression(_ expression: Slide) -> [Slide] {
        [expression]
    }

    public static func buildExpression(_ expression: [Slide]) -> [Slide] {
        expression
    }

    public static func buildExpression(_ expression: Slide?) -> [Slide] {
        if let expression { return [expression] }
        return []
    }

    public static func buildBlock(_ components: [Slide]...) -> [Slide] {
        components.flatMap { $0 }
    }

    public static func buildOptional(_ component: [Slide]?) -> [Slide] {
        component ?? []
    }

    public static func buildEither(first component: [Slide]) -> [Slide] {
        component
    }

    public static func buildEither(second component: [Slide]) -> [Slide] {
        component
    }

    public static func buildArray(_ components: [[Slide]]) -> [Slide] {
        components.flatMap { $0 }
    }

    public static func buildLimitedAvailability(_ component: [Slide]) -> [Slide] {
        component
    }
}

// MARK: - Leaf Model Conformances

private func resolveLeafFrame(existing: OfficeFrame, assigned bounds: OfficeFrame, context: LayoutContext) -> OfficeFrame {
    if !context.isInsideLayoutContainer {
        if existing.width > .zero && existing.height > .zero {
            return existing
        }
        return bounds
    }

    // Inside a layout container, honor size-only frames (`origin == .zero`) while positioning at `bounds.origin`.
    if existing.origin == .zero && (existing.width > .zero || existing.height > .zero) {
        return OfficeFrame(
            x: bounds.x,
            y: bounds.y,
            width: existing.width > .zero ? existing.width : bounds.width,
            height: existing.height > .zero ? existing.height : bounds.height
        )
    }
    return bounds
}

extension TextBox: SlideContent, FixedWidthProviding {
    internal var explicitFixedWidth: Length? {
        (frame.origin == .zero && frame.width > .zero) ? frame.width : nil
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        if frame.height > .zero {
            return frame.height
        }
        let targetWidth = (frame.origin == .zero && frame.width > .zero) ? frame.width : width
        return context.measurer.measure(text, availableWidth: targetWidth, defaultFontSize: 18.0).requiredHeight
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        var copy = self
        copy.frame = resolveLeafFrame(existing: frame, assigned: bounds, context: context)
        return [.textBox(copy)]
    }
}

extension AutoShape: SlideContent, FixedWidthProviding {
    internal var explicitFixedWidth: Length? {
        (frame.origin == .zero && frame.width > .zero) ? frame.width : nil
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        frame.height > .zero ? frame.height : nil
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        var copy = self
        copy.frame = resolveLeafFrame(existing: frame, assigned: bounds, context: context)
        return [.shape(copy)]
    }
}

extension Picture: SlideContent, FixedWidthProviding {
    internal var explicitFixedWidth: Length? {
        (frame.origin == .zero && frame.width > .zero) ? frame.width : nil
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        frame.height > .zero ? frame.height : nil
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        var copy = self
        copy.frame = resolveLeafFrame(existing: frame, assigned: bounds, context: context)
        return [.picture(copy)]
    }
}

extension SlideTable: SlideContent {
    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        totalHeight
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        [.table(SlideTableElement(self, frame: tableFrame(in: bounds, context: context)))]
    }

    /// Alone on a slide, a table keeps its height. In a container it fills the place that it gets.
    fileprivate func tableFrame(in bounds: OfficeFrame, context: LayoutContext) -> OfficeFrame {
        var frame = bounds
        if bounds.height <= .zero || !context.isInsideLayoutContainer && totalHeight < bounds.height { frame.height = totalHeight }
        return frame
    }
}

extension SlideTableElement: SlideContent, FixedWidthProviding {
    internal var explicitFixedWidth: Length? {
        (frame.origin == .zero && frame.width > .zero) ? frame.width : nil
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        frame.height > .zero ? frame.height : table.totalHeight
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        let area = frame.height > .zero ? bounds : table.tableFrame(in: bounds, context: context)
        let place = resolveLeafFrame(existing: frame, assigned: area, context: context)
        return [.table(SlideTableElement(table, frame: place, name: name, altText: altText, shapeID: shapeID))]
    }
}

extension OfficeChart: SlideContent {
    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        [.chart(ChartElement(self, frame: bounds))]
    }
}

extension ChartElement: SlideContent, FixedWidthProviding {
    internal var explicitFixedWidth: Length? {
        (frame.origin == .zero && frame.width > .zero) ? frame.width : nil
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        frame.height > .zero ? frame.height : nil
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        var copy = self
        copy.frame = resolveLeafFrame(existing: frame, assigned: bounds, context: context)
        return [.chart(copy)]
    }
}

extension Connector: SlideContent, FixedWidthProviding {
    internal var explicitFixedWidth: Length? {
        (frame.origin == .zero && frame.width > .zero) ? frame.width : nil
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        frame.height > .zero ? frame.height : nil
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        var copy = self
        if !context.isInsideLayoutContainer && (frame.width > .zero || frame.height > .zero || frame.origin != .zero) {
            return [.connector(copy)]
        }
        copy.frame = resolveLeafFrame(existing: frame, assigned: bounds, context: context)
        return [.connector(copy)]
    }
}

extension ShapeGroup: SlideContent, FixedWidthProviding {
    internal var explicitFixedWidth: Length? {
        (frame.origin == .zero && frame.width > .zero) ? frame.width : nil
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        frame.height > .zero ? frame.height : nil
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        var copy = self
        let resolved = resolveLeafFrame(existing: frame, assigned: bounds, context: context)
        if copy.childCoordinateFrame == nil && frame != resolved && frame.width > .zero && frame.height > .zero {
            copy.childCoordinateFrame = frame
        }
        copy.frame = resolved
        return [.group(copy)]
    }
}

extension PageElement: SlideContent, FixedWidthProviding {
    internal var explicitFixedWidth: Length? {
        switch self {
        case .textBox(let v): return v.explicitFixedWidth
        case .shape(let v): return v.explicitFixedWidth
        case .picture(let v): return v.explicitFixedWidth
        case .table(let v): return v.explicitFixedWidth
        case .chart(let v): return v.explicitFixedWidth
        case .connector(let v): return v.explicitFixedWidth
        case .group(let v): return v.explicitFixedWidth
        case .preserved(let v):
            guard let f = v.frame else { return nil }
            return (f.origin == .zero && f.width > .zero) ? f.width : nil
        }
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        switch self {
        case .textBox(let v): return v.intrinsicHeight(forWidth: width, context: context)
        case .shape(let v): return v.intrinsicHeight(forWidth: width, context: context)
        case .picture(let v): return v.intrinsicHeight(forWidth: width, context: context)
        case .table(let v): return v.intrinsicHeight(forWidth: width, context: context)
        case .chart(let v): return v.intrinsicHeight(forWidth: width, context: context)
        case .connector(let v): return v.intrinsicHeight(forWidth: width, context: context)
        case .group(let v): return v.intrinsicHeight(forWidth: width, context: context)
        case .preserved(let v):
            if let h = v.frame?.height, h > .zero { return h }
            return nil
        }
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        switch self {
        case .textBox(let v): return v.resolveElements(in: bounds, context: context)
        case .shape(let v): return v.resolveElements(in: bounds, context: context)
        case .picture(let v): return v.resolveElements(in: bounds, context: context)
        case .table(let v): return v.resolveElements(in: bounds, context: context)
        case .chart(let v): return v.resolveElements(in: bounds, context: context)
        case .connector(let v): return v.resolveElements(in: bounds, context: context)
        case .group(let v): return v.resolveElements(in: bounds, context: context)
        case .preserved(var v):
            if let existing = v.frame {
                v.frame = resolveLeafFrame(existing: existing, assigned: bounds, context: context)
            }
            return [.preserved(v)]
        }
    }
}

// MARK: - Layout Containers and Primitives

/// Places its content from top to bottom. Text, tables and content with a height keep it; the rest shares what is left.
public struct Column: SlideContent, Sendable {
    /// Position on the slide, or `nil` for the area that the surrounding layout gives.
    public var frame: OfficeFrame?
    public var spacing: Length
    public var padding: OfficeInsets
    public var children: [any SlideContent]

    public init(
        frame: OfficeFrame? = nil,
        spacing: Length = .pt(14),
        padding: OfficeInsets = .zero,
        @SlideBuilder content: () -> [any SlideContent]
    ) {
        self.frame = frame
        self.spacing = max(.zero, spacing)
        self.padding = padding
        self.children = content()
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        if let frame, frame.height > .zero {
            return frame.height
        }
        guard !children.isEmpty else {
            return padding.top + padding.bottom
        }

        let innerWidth = max(.zero, width - padding.leading - padding.trailing)
        let childContext = context.enteringContainer()
        var sum = padding.top + padding.bottom + spacing * max(0, children.count - 1)

        for child in children {
            guard child.flexWeight == nil else { return nil }
            let childW = (child as? FixedWidthProviding)?.explicitFixedWidth.map { min(innerWidth, $0) } ?? innerWidth
            guard let h = child.intrinsicHeight(forWidth: childW, context: childContext) else {
                return nil
            }
            sum += h
        }
        return sum
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        zip(children, childFrames(in: bounds, context: context)).flatMap { child, frame in
            child.resolveElements(in: frame, context: context.enteringContainer())
        }
    }

    fileprivate func childFrames(in bounds: OfficeFrame, context: LayoutContext) -> [OfficeFrame] {
        let target = (frame ?? bounds).inset(by: padding)
        let childContext = context.enteringContainer()
        let totalSpacing = spacing * max(0, children.count - 1)
        let availableHeight = max(.zero, target.height - totalSpacing)

        var fixedHeights = [Length?](repeating: nil, count: children.count)
        var flexWeights = [Double](repeating: 0.0, count: children.count)
        var fixedSum: Length = .zero
        var totalFlexWeight = 0.0
        var lastFlexIndex: Int?

        for (idx, child) in children.enumerated() {
            let childWidth = (child as? FixedWidthProviding)?.explicitFixedWidth ?? target.width
            if let explicitFlex = child.flexWeight {
                let w = max(0.0, explicitFlex.isFinite ? explicitFlex : 1.0)
                flexWeights[idx] = w
                totalFlexWeight += w
                if w > 0 { lastFlexIndex = idx }
            } else if let intrinsic = child.intrinsicHeight(forWidth: childWidth, context: childContext) {
                let clamped = max(.zero, intrinsic)
                fixedHeights[idx] = clamped
                fixedSum += clamped
            } else {
                flexWeights[idx] = 1.0
                totalFlexWeight += 1.0
                lastFlexIndex = idx
            }
        }

        let remainingEMU = max(0, (availableHeight - fixedSum).emu)
        var distributedFlexEMU: Int64 = 0

        var frames: [OfficeFrame] = []
        var cursorY = target.y

        for idx in children.indices {
            let itemHeight: Length
            if let fixed = fixedHeights[idx] {
                itemHeight = fixed
            } else if totalFlexWeight > 0 && flexWeights[idx] > 0 {
                if idx == lastFlexIndex {
                    itemHeight = Length(emu: max(0, remainingEMU - distributedFlexEMU))
                } else {
                    let share = Int64((Double(remainingEMU) * (flexWeights[idx] / totalFlexWeight)).rounded())
                    let clampedShare = min(max(0, share), max(0, remainingEMU - distributedFlexEMU))
                    itemHeight = Length(emu: clampedShare)
                    distributedFlexEMU += clampedShare
                }
            } else {
                itemHeight = .zero
            }

            frames.append(OfficeFrame(x: target.x, y: cursorY, width: target.width, height: itemHeight))
            cursorY = cursorY + itemHeight + spacing
        }

        return frames
    }
}

/// Places its content side by side. Content with a width keeps it; the rest shares what is left.
public struct Row: SlideContent, Sendable {
    /// Position on the slide, or `nil` for the area that the surrounding layout gives.
    public var frame: OfficeFrame?
    /// `nil` shares the free height.
    public var height: Length?
    public var spacing: Length
    public var padding: OfficeInsets
    public var children: [any SlideContent]

    public init(
        frame: OfficeFrame? = nil,
        height: Length? = nil,
        spacing: Length = .pt(16),
        padding: OfficeInsets = .zero,
        @SlideBuilder content: () -> [any SlideContent]
    ) {
        self.frame = frame
        self.height = height
        self.spacing = max(.zero, spacing)
        self.padding = padding
        self.children = content()
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        if let height {
            return max(.zero, height)
        }
        if let frame, frame.height > .zero {
            return frame.height
        }
        return nil
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        let baseFrame: OfficeFrame
        if let frame {
            baseFrame = frame
        } else if let height, !context.isInsideLayoutContainer {
            baseFrame = OfficeFrame(x: bounds.x, y: bounds.y, width: bounds.width, height: max(.zero, height))
        } else {
            baseFrame = bounds
        }

        let target = baseFrame.inset(by: padding)
        guard !children.isEmpty else { return [] }

        let childContext = context.enteringContainer()
        let totalSpacing = spacing * max(0, children.count - 1)
        let availableWidth = max(.zero, target.width - totalSpacing)

        var fixedWidths = [Length?](repeating: nil, count: children.count)
        var flexWeights = [Double](repeating: 0.0, count: children.count)
        var fixedSum: Length = .zero
        var totalFlexWeight = 0.0
        var lastFlexIndex: Int?

        for (idx, child) in children.enumerated() {
            if let explicitFlex = child.flexWeight {
                let w = max(0.0, explicitFlex.isFinite ? explicitFlex : 1.0)
                flexWeights[idx] = w
                totalFlexWeight += w
                if w > 0 { lastFlexIndex = idx }
            } else if let fixedW = (child as? FixedWidthProviding)?.explicitFixedWidth {
                let clamped = max(.zero, fixedW)
                fixedWidths[idx] = clamped
                fixedSum += clamped
            } else {
                flexWeights[idx] = 1.0
                totalFlexWeight += 1.0
                lastFlexIndex = idx
            }
        }

        let remainingEMU = max(0, (availableWidth - fixedSum).emu)
        var distributedFlexEMU: Int64 = 0

        var resolved: [PageElement] = []
        var cursorX = target.x

        for (idx, child) in children.enumerated() {
            let itemWidth: Length
            if let fixed = fixedWidths[idx] {
                itemWidth = fixed
            } else if totalFlexWeight > 0 && flexWeights[idx] > 0 {
                if idx == lastFlexIndex {
                    itemWidth = Length(emu: max(0, remainingEMU - distributedFlexEMU))
                } else {
                    let share = Int64((Double(remainingEMU) * (flexWeights[idx] / totalFlexWeight)).rounded())
                    let clampedShare = min(max(0, share), max(0, remainingEMU - distributedFlexEMU))
                    itemWidth = Length(emu: clampedShare)
                    distributedFlexEMU += clampedShare
                }
            } else {
                itemWidth = .zero
            }

            let childFrame = OfficeFrame(
                x: cursorX,
                y: target.y,
                width: itemWidth,
                height: target.height
            )
            resolved.append(contentsOf: child.resolveElements(in: childFrame, context: childContext))
            cursorX = cursorX + itemWidth + spacing
        }

        return resolved
    }
}

/// Places its content in cells of equal size, row by row.
public struct GridBox: SlideContent, Sendable {
    /// Position on the slide, or `nil` for the area that the surrounding layout gives.
    public var frame: OfficeFrame?
    public var columns: Int
    public var rowSpacing: Length
    public var columnSpacing: Length
    public var padding: OfficeInsets
    public var children: [any SlideContent]

    public init(
        frame: OfficeFrame? = nil,
        columns: Int,
        rowSpacing: Length = .pt(16),
        columnSpacing: Length = .pt(16),
        padding: OfficeInsets = .zero,
        @SlideBuilder content: () -> [any SlideContent]
    ) {
        self.frame = frame
        self.columns = max(1, columns)
        self.rowSpacing = max(.zero, rowSpacing)
        self.columnSpacing = max(.zero, columnSpacing)
        self.padding = padding
        self.children = content()
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        if let frame, frame.height > .zero {
            return frame.height
        }
        return nil
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        guard !children.isEmpty else { return [] }
        let target = (frame ?? bounds).inset(by: padding)
        let colCount = max(1, columns)
        let rowCount = (children.count + colCount - 1) / colCount
        let childContext = context.enteringContainer()

        let cellWidth = max(.zero, (target.width - columnSpacing * (colCount - 1)) / colCount)
        let cellHeight = max(.zero, (target.height - rowSpacing * (rowCount - 1)) / rowCount)

        var resolved: [PageElement] = []
        for (index, child) in children.enumerated() {
            let row = index / colCount
            let col = index % colCount
            let cellFrame = OfficeFrame(
                x: target.x + (cellWidth + columnSpacing) * col,
                y: target.y + (cellHeight + rowSpacing) * row,
                width: cellWidth,
                height: cellHeight
            )
            resolved.append(contentsOf: child.resolveElements(in: cellFrame, context: childContext))
        }
        return resolved
    }
}

/// Places its content in the same area. Later content covers earlier content.
public struct OverlayStack: SlideContent, Sendable {
    public var frame: OfficeFrame?
    public var padding: OfficeInsets
    public var children: [any SlideContent]

    public init(
        frame: OfficeFrame? = nil,
        padding: OfficeInsets = .zero,
        @SlideBuilder content: () -> [any SlideContent]
    ) {
        self.frame = frame
        self.padding = padding
        self.children = content()
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        if let frame, frame.height > .zero {
            return frame.height
        }
        return nil
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        let target = (frame ?? bounds).inset(by: padding)
        let childContext = context.enteringContainer()
        return children.flatMap { $0.resolveElements(in: target, context: childContext) }
    }
}

/// Puts space around its content. Several items stand below each other.
public struct Inset: SlideContent, Sendable {
    public var insets: OfficeInsets
    public var frame: OfficeFrame?
    public var children: [any SlideContent]

    public init(
        _ insets: OfficeInsets,
        frame: OfficeFrame? = nil,
        @SlideBuilder content: () -> [any SlideContent]
    ) {
        self.insets = insets
        self.frame = frame
        self.children = content()
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        if let frame, frame.height > .zero {
            return frame.height
        }
        let content: any SlideContent = children.count == 1 ? children[0] : Column { children }
        guard content.flexWeight == nil else { return nil }
        let innerWidth = max(.zero, width - insets.leading - insets.trailing)
        return content.intrinsicHeight(forWidth: innerWidth, context: context.enteringContainer())
            .map { $0 + insets.top + insets.bottom }
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        children.stacked(in: (frame ?? bounds).inset(by: insets), context: context.enteringContainer())
    }
}

/// Empty space that grows inside a `Row` or `Column`.
public struct FlexibleSpace: SlideContent, Sendable, Hashable {
    public var weight: Double

    public init(weight: Double = 1.0) {
        self.weight = max(0.0, weight.isFinite ? weight : 1.0)
    }

    public var flexWeight: Double? { weight }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        []
    }
}

/// Gives its content a fixed width or height, or with `flex` a share of the free space. Several items stand below each
/// other.
public struct Sized: SlideContent, FixedWidthProviding, Sendable {
    public var width: Length?
    public var height: Length?
    public var flex: Double?
    public var content: any SlideContent

    public init(
        width: Length? = nil,
        height: Length? = nil,
        flex: Double? = nil,
        content: any SlideContent
    ) {
        self.width = width.map { max(.zero, $0) }
        self.height = height.map { max(.zero, $0) }
        self.flex = flex.map { max(0.0, $0.isFinite ? $0 : 1.0) }
        self.content = content
    }

    public init(
        width: Length? = nil,
        height: Length? = nil,
        flex: Double? = nil,
        @SlideBuilder content: () -> [any SlideContent]
    ) {
        let items = content()
        let wrapped: any SlideContent = items.count == 1 ? items[0] : Column { items }
        self.init(width: width, height: height, flex: flex, content: wrapped)
    }

    internal var explicitFixedWidth: Length? {
        flex == nil ? width : nil
    }

    public var flexWeight: Double? {
        if let flex { return flex }
        if width == nil && height == nil {
            return content.flexWeight
        }
        return nil
    }

    public func intrinsicHeight(forWidth availableWidth: Length, context: LayoutContext) -> Length? {
        if let height {
            return height
        }
        if flex != nil {
            return nil
        }
        return content.intrinsicHeight(forWidth: width ?? availableWidth, context: context)
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        let resolvedFrame = OfficeFrame(
            x: bounds.x,
            y: bounds.y,
            width: width ?? bounds.width,
            height: height ?? bounds.height
        )
        return content.resolveElements(in: resolvedFrame, context: context.enteringContainer())
    }
}

/// A box with a colored bar, a small title, a large value and an optional detail line.
public struct Card: SlideContent, Sendable, Hashable {
    public var title: String
    public var value: String
    public var detail: String?
    public var accent: OfficeColor
    public var background: OfficeColor
    public var border: OfficeColor

    public init(
        title: String,
        value: String,
        detail: String? = nil,
        accent: OfficeColor = .scheme(.accent1),
        background: OfficeColor = .scheme(.background2),
        border: OfficeColor = .scheme(.text2).withOpacity(25)
    ) {
        self.title = title
        self.value = value
        self.detail = detail
        self.accent = accent
        self.background = background
        self.border = border
    }

    public func resolveElements(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        let container = AutoShape(
            .roundedRectangle,
            frame: bounds,
            fill: .solid(background),
            stroke: OfficeStrokeStyle(width: .pt(1), color: border),
            adjustments: ["adj": 6_000],
            name: "Card: \(title)"
        )

        let barInsetX = min(.pt(10), bounds.width / 6)
        let barInsetY = min(.pt(12), bounds.height / 5)
        let barWidth = min(.pt(4), max(.pt(2), bounds.width / 20))
        let barFrame = OfficeFrame(
            x: bounds.x + barInsetX,
            y: bounds.y + barInsetY,
            width: barWidth,
            height: max(.pt(4), bounds.height - barInsetY * 2)
        )
        let accentBar = AutoShape(
            .roundedRectangle,
            frame: barFrame,
            fill: .solid(accent),
            adjustments: ["adj": 50_000],
            name: "Card Accent: \(title)",
            isDecorative: true
        )

        var paragraphs: [TextParagraph] = [
            TextParagraph(
                runs: [
                    TextRun(
                        title,
                        style: TextStyle(fontSize: 12, isBold: true, color: .scheme(.text2))
                    )
                ],
                style: ParagraphStyle(bullet: .none, spacingAfter: 4)
            ),
            TextParagraph(
                runs: [
                    TextRun(
                        value,
                        style: TextStyle(fontSize: 28, isBold: true, color: .scheme(.text1))
                    )
                ],
                style: ParagraphStyle(bullet: .none, spacingAfter: (detail?.isEmpty == false) ? 4 : 0)
            )
        ]

        if let detail, !detail.isEmpty {
            paragraphs.append(
                TextParagraph(
                    runs: [
                        TextRun(
                            detail,
                            style: TextStyle(fontSize: 12, isBold: true, color: accent)
                        )
                    ],
                    style: ParagraphStyle(bullet: .none)
                )
            )
        }

        let textLeading = barInsetX + barWidth + min(.pt(10), bounds.width / 8)
        let textTrailing = min(.pt(12), bounds.width / 8)
        let textFrame = OfficeFrame(
            x: bounds.x + textLeading,
            y: bounds.y + barInsetY,
            width: max(.pt(8), bounds.width - textLeading - textTrailing),
            height: max(.pt(8), bounds.height - barInsetY * 2)
        )
        let textBody = TextBody(
            paragraphs: paragraphs,
            insets: .zero,
            verticalAnchor: .middle,
            autofit: .shrinkText()
        )
        let textBox = TextBox(textBody, frame: textFrame, name: "Card Text: \(title)")

        return [.shape(container), .shape(accentBar), .textBox(textBox)]
    }
}

// MARK: - Slide and Presentation Initializers

extension Slide {
    /// A slide whose content is placed by a closure into the content area of the layout.
    ///
    /// One item gets the whole area, and several stand below each other as in a `Column`. Items with a `frame` of their
    /// own keep it and take no room. Use an `OverlayStack` for items that shall cover each other. The layout is made for
    /// the default slide size and is repeated when the slide is added to a presentation with another size, unless you
    /// pass `slideSize`.
    public init(
        id: SlideID = SlideID(),
        layout: SlideLayoutKind = .titleOnly,
        title: String? = nil,
        subtitle: String? = nil,
        background: Background? = nil,
        transition: Transition? = nil,
        notes: SpeakerNotes? = nil,
        comments: [SlideComment] = [],
        isHidden: Bool = false,
        showsMasterShapes: Bool = true,
        slideSize: OfficeSize? = nil,
        theme: Theme? = nil,
        @SlideBuilder content: () -> [any SlideContent]
    ) {
        let measurer = DefaultTextMeasurer.shared
        let items = content()
        let resolvedSize = slideSize ?? .widescreen16x9
        let resolvedTheme = theme ?? .office
        let context = LayoutContext(slideSize: resolvedSize, theme: resolvedTheme, measurer: measurer)
        let defaultBounds = layout.defaultContentFrame(for: resolvedSize)
        let resolved = items.stacked(in: defaultBounds, context: context)
        self.init(
            id: id,
            layout: layout,
            title: title,
            subtitle: subtitle,
            elements: resolved,
            background: background,
            transition: transition,
            notes: notes,
            comments: comments,
            isHidden: isHidden,
            showsMasterShapes: showsMasterShapes
        )
        if slideSize == nil {
            let capturedLayout = layout
            let capturedExplicitTheme = theme
            let capturedMeasurer = measurer
            self.deferredLayout = { deckSlideSize, deckTheme in
                let ctx = LayoutContext(
                    slideSize: deckSlideSize,
                    theme: capturedExplicitTheme ?? deckTheme,
                    measurer: capturedMeasurer
                )
                let bounds = capturedLayout.defaultContentFrame(for: deckSlideSize)
                return items.stacked(in: bounds, context: ctx)
            }
        }
    }
}

fileprivate extension [any SlideContent] {
    /// One item gets all of `bounds`, and several stand below each other. Items with a place of their own keep it.
    func stacked(in bounds: OfficeFrame, context: LayoutContext) -> [PageElement] {
        let flowing = indices.filter { !Self.hasOwnFrame(self[$0]) }
        guard flowing.count > 1 else { return flatMap { $0.resolveElements(in: bounds, context: context) } }
        // Every item stays in its place in the drawing order.
        let column = Column { flowing.map { self[$0] } }
        let frames = Dictionary(uniqueKeysWithValues: zip(flowing, column.childFrames(in: bounds, context: context)))
        return indices.flatMap { index in
            frames[index].map { self[index].resolveElements(in: $0, context: context.enteringContainer()) }
                ?? self[index].resolveElements(in: bounds, context: context)
        }
    }

    /// Whether an item at the top level says itself where it stands.
    private static func hasOwnFrame(_ item: any SlideContent) -> Bool {
        func isPlaced(_ frame: OfficeFrame?) -> Bool { frame.map { $0.width > .zero && $0.height > .zero } ?? false }
        switch item {
        case let element as PageElement:
            if case .connector(let connector) = element { return connector.frame != .zero }
            return isPlaced(element.frame)
        case let connector as Connector: return connector.frame != .zero
        case let box as TextBox: return isPlaced(box.frame)
        case let shape as AutoShape: return isPlaced(shape.frame)
        case let picture as Picture: return isPlaced(picture.frame)
        case let table as SlideTableElement: return isPlaced(table.frame)
        case let chart as ChartElement: return isPlaced(chart.frame)
        case let group as ShapeGroup: return isPlaced(group.frame)
        case let column as Column: return column.frame != nil
        case let row as Row: return row.frame != nil
        case let grid as GridBox: return grid.frame != nil
        case let stack as OverlayStack: return stack.frame != nil
        case let inset as Inset: return inset.frame != nil
        default: return false
        }
    }
}

extension Presentation {
    public init(
        slideSize: OfficeSize = .widescreen16x9,
        theme: Theme = .office,
        defaultLanguage: String = "en-US",
        properties: DocumentProperties = DocumentProperties(),
        sections: [Section] = [],
        @PresentationBuilder slides: () -> [Slide]
    ) {
        self.init(
            slideSize: slideSize,
            theme: theme,
            defaultLanguage: defaultLanguage,
            properties: properties,
            sections: sections,
            slides: slides()
        )
    }
}
