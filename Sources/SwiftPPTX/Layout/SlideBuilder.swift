import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

public struct LayoutContext: Sendable {
    public var slideSize: SlideSize
    public var theme: Theme
    public var measurer: any TextMeasuring
    internal var isInsideLayoutContainer: Bool

    public init(
        slideSize: SlideSize = .widescreen16x9,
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

public protocol SlideContent: Sendable {
    func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement]
    func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length?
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

private func resolveLeafFrame(existing: SlideFrame, assigned bounds: SlideFrame, context: LayoutContext) -> SlideFrame {
    if !context.isInsideLayoutContainer {
        if existing.width > .zero && existing.height > .zero {
            return existing
        }
        return bounds
    }

    // Inside a layout container, honor size-only frames (`origin == .zero`) while positioning at `bounds.origin`.
    if existing.origin == .zero && (existing.width > .zero || existing.height > .zero) {
        return SlideFrame(
            x: bounds.x,
            y: bounds.y,
            width: existing.width > .zero ? existing.width : bounds.width,
            height: existing.height > .zero ? existing.height : bounds.height
        )
    }
    return bounds
}

private func rescaleTableColumns(_ table: SlideTable, to targetWidth: Length) -> SlideTable {
    guard targetWidth > .zero, !table.columnWidths.isEmpty else { return table }
    let currentTotal = table.totalWidth
    guard currentTotal != targetWidth else { return table }
    var updated = table
    if currentTotal <= .zero {
        updated.columnWidths = SlideTable.distributeWidth(targetWidth, across: table.columnWidths.count)
        return updated
    }

    let count = table.columnWidths.count
    var scaled: [Length] = []
    scaled.reserveCapacity(count)
    var runningSum: Int64 = 0
    for idx in 0..<count {
        if idx == count - 1 {
            scaled.append(Length(emu: max(0, targetWidth.emu - runningSum)))
        } else {
            let ratio = Double(table.columnWidths[idx].emu) / Double(currentTotal.emu)
            let w = Int64((Double(targetWidth.emu) * ratio).rounded())
            scaled.append(Length(emu: max(0, w)))
            runningSum += max(0, w)
        }
    }
    updated.columnWidths = scaled
    return updated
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        var copy = self
        copy.frame = resolveLeafFrame(existing: frame, assigned: bounds, context: context)
        return [.picture(copy)]
    }
}

extension SlideTable: SlideContent {
    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        totalHeight
    }

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        let fitted = rescaleTableColumns(self, to: bounds.width)
        let resolvedFrame = SlideFrame(
            x: bounds.x,
            y: bounds.y,
            width: bounds.width,
            height: bounds.height > .zero ? bounds.height : fitted.totalHeight
        )
        return [.table(TableElement(fitted, frame: resolvedFrame))]
    }
}

extension TableElement: SlideContent, FixedWidthProviding {
    internal var explicitFixedWidth: Length? {
        (frame.origin == .zero && frame.width > .zero) ? frame.width : nil
    }

    public func intrinsicHeight(forWidth width: Length, context: LayoutContext) -> Length? {
        frame.height > .zero ? frame.height : table.totalHeight
    }

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        var copy = self
        let resolved = resolveLeafFrame(existing: frame, assigned: bounds, context: context)
        copy.frame = SlideFrame(
            x: resolved.x,
            y: resolved.y,
            width: resolved.width,
            height: resolved.height > .zero ? resolved.height : copy.table.totalHeight
        )
        if context.isInsideLayoutContainer || frame == .zero {
            copy.table = rescaleTableColumns(copy.table, to: copy.frame.width)
        }
        return [.table(copy)]
    }
}

extension SlideChart: SlideContent {
    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        var copy = self
        let resolved = resolveLeafFrame(existing: frame, assigned: bounds, context: context)
        if copy.childCoordinateFrame == nil && frame != resolved && frame.width > .zero && frame.height > .zero {
            copy.childCoordinateFrame = frame
        }
        copy.frame = resolved
        return [.group(copy)]
    }
}

extension SlideElement: SlideContent, FixedWidthProviding {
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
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

// MARK: - Layout Containers & Primitives

public struct Column: SlideContent, Sendable {
    public var frame: SlideFrame?
    public var spacing: Length
    public var padding: SlideInsets
    public var children: [any SlideContent]

    public init(
        frame: SlideFrame? = nil,
        spacing: Length = .pt(14),
        padding: SlideInsets = .zero,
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        let baseFrame = frame ?? bounds
        let target = baseFrame.inset(by: padding)
        guard !children.isEmpty else { return [] }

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

        var resolved: [SlideElement] = []
        var cursorY = target.y

        for (idx, child) in children.enumerated() {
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

            let childFrame = SlideFrame(
                x: target.x,
                y: cursorY,
                width: target.width,
                height: itemHeight
            )
            resolved.append(contentsOf: child.resolveElements(in: childFrame, context: childContext))
            cursorY = cursorY + itemHeight + spacing
        }

        return resolved
    }
}

public struct Row: SlideContent, Sendable {
    public var frame: SlideFrame?
    public var height: Length?
    public var spacing: Length
    public var padding: SlideInsets
    public var children: [any SlideContent]

    public init(
        frame: SlideFrame? = nil,
        height: Length? = nil,
        spacing: Length = .pt(16),
        padding: SlideInsets = .zero,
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        let baseFrame: SlideFrame
        if let frame {
            baseFrame = frame
        } else if let height, !context.isInsideLayoutContainer {
            baseFrame = SlideFrame(x: bounds.x, y: bounds.y, width: bounds.width, height: max(.zero, height))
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

        var resolved: [SlideElement] = []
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

            let childFrame = SlideFrame(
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

public struct GridBox: SlideContent, Sendable {
    public var frame: SlideFrame?
    public var columns: Int
    public var rowSpacing: Length
    public var columnSpacing: Length
    public var padding: SlideInsets
    public var children: [any SlideContent]

    public init(
        frame: SlideFrame? = nil,
        columns: Int,
        rowSpacing: Length = .pt(16),
        columnSpacing: Length = .pt(16),
        padding: SlideInsets = .zero,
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        guard !children.isEmpty else { return [] }
        let target = (frame ?? bounds).inset(by: padding)
        let colCount = max(1, columns)
        let rowCount = (children.count + colCount - 1) / colCount
        let childContext = context.enteringContainer()

        let cellWidth = max(.zero, (target.width - columnSpacing * (colCount - 1)) / colCount)
        let cellHeight = max(.zero, (target.height - rowSpacing * (rowCount - 1)) / rowCount)

        var resolved: [SlideElement] = []
        for (index, child) in children.enumerated() {
            let row = index / colCount
            let col = index % colCount
            let cellFrame = SlideFrame(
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

public struct OverlayStack: SlideContent, Sendable {
    public var frame: SlideFrame?
    public var padding: SlideInsets
    public var children: [any SlideContent]

    public init(
        frame: SlideFrame? = nil,
        padding: SlideInsets = .zero,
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        let target = (frame ?? bounds).inset(by: padding)
        let childContext = context.enteringContainer()
        return children.flatMap { $0.resolveElements(in: target, context: childContext) }
    }
}

public struct Inset: SlideContent, Sendable {
    public var insets: SlideInsets
    public var frame: SlideFrame?
    public var children: [any SlideContent]

    public init(
        _ insets: SlideInsets,
        frame: SlideFrame? = nil,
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
        if children.count == 1,
           children[0].flexWeight == nil,
           let innerH = children[0].intrinsicHeight(
               forWidth: max(.zero, width - insets.leading - insets.trailing),
               context: context.enteringContainer()
           ) {
            return innerH + insets.top + insets.bottom
        }
        return nil
    }

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        let target = (frame ?? bounds).inset(by: insets)
        let childContext = context.enteringContainer()
        return children.flatMap { $0.resolveElements(in: target, context: childContext) }
    }
}

public struct FlexibleSpace: SlideContent, Sendable, Hashable {
    public var weight: Double

    public init(weight: Double = 1.0) {
        self.weight = max(0.0, weight.isFinite ? weight : 1.0)
    }

    public var flexWeight: Double? { weight }

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        []
    }
}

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
        let wrapped: any SlideContent = items.count == 1 ? items[0] : OverlayStack { items }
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

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        let resolvedFrame = SlideFrame(
            x: bounds.x,
            y: bounds.y,
            width: width ?? bounds.width,
            height: height ?? bounds.height
        )
        return content.resolveElements(in: resolvedFrame, context: context.enteringContainer())
    }
}

/// Executive KPI card that compiles into clean native DrawingML rounded shapes and typography.
public struct Card: SlideContent, Sendable, Hashable {
    public var title: String
    public var value: String
    public var detail: String?
    public var accent: SlideColor
    public var background: SlideColor
    public var border: SlideColor

    public init(
        title: String,
        value: String,
        detail: String? = nil,
        accent: SlideColor = .scheme(.accent1),
        background: SlideColor = .scheme(.bg2),
        border: SlideColor = .scheme(.tx2).withOpacity(25)
    ) {
        self.title = title
        self.value = value
        self.detail = detail
        self.accent = accent
        self.background = background
        self.border = border
    }

    public func resolveElements(in bounds: SlideFrame, context: LayoutContext) -> [SlideElement] {
        let container = AutoShape(
            .roundedRectangle,
            frame: bounds,
            fill: .solid(background),
            stroke: StrokeStyle(width: .pt(1), color: border),
            adjustments: ["adj": 6_000],
            name: "Card: \(title)"
        )

        let barInsetX = min(.pt(10), bounds.width / 6)
        let barInsetY = min(.pt(12), bounds.height / 5)
        let barWidth = min(.pt(4), max(.pt(2), bounds.width / 20))
        let barFrame = SlideFrame(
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
                        style: TextStyle(fontSize: 12, isBold: true, color: .scheme(.tx2))
                    )
                ],
                style: ParagraphStyle(bullet: .none, spaceAfterPoints: 4)
            ),
            TextParagraph(
                runs: [
                    TextRun(
                        value,
                        style: TextStyle(fontSize: 28, isBold: true, color: .scheme(.tx1))
                    )
                ],
                style: ParagraphStyle(bullet: .none, spaceAfterPoints: (detail?.isEmpty == false) ? 4 : 0)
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
        let textFrame = SlideFrame(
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

public typealias MetricCard = Card

// MARK: - Declarative Slide & Presentation Initializers

extension Slide {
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
        slideSize: SlideSize? = nil,
        theme: Theme? = nil,
        measurer: any TextMeasuring = DefaultTextMeasurer.shared,
        @SlideBuilder content: () -> [any SlideContent]
    ) {
        let items = content()
        let resolvedSize = slideSize ?? .widescreen16x9
        let resolvedTheme = theme ?? .office
        let context = LayoutContext(slideSize: resolvedSize, theme: resolvedTheme, measurer: measurer)
        let defaultBounds = layout.defaultContentFrame(for: resolvedSize)
        let resolved = items.flatMap { $0.resolveElements(in: defaultBounds, context: context) }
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
                return items.flatMap { $0.resolveElements(in: bounds, context: ctx) }
            }
        }
    }
}

extension Presentation {
    public init(
        slideSize: SlideSize = .widescreen16x9,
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
