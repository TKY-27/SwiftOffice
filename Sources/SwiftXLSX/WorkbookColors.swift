import SwiftOfficeCore
import SwiftOfficeRender

/// Colors of the theme are written as the RGB color that they stand for.
extension Workbook {
    func withResolvedColors() -> Workbook {
        guard sheets.contains(where: \.usesThemeColors) else { return self }
        let theme = (importedAppearance ?? WorkbookAppearance()).theme
        var copy = self
        for index in copy.sheets.indices { copy.sheets[index].mapColors { $0.resolved(in: theme) } }
        return copy
    }
}

extension Worksheet {
    fileprivate var usesThemeColors: Bool {
        if tabColor?.needsTheme == true { return true }
        var checkedCleanStyles: Set<ObjectIdentifier> = []
        for cell in cells.values {
            let style = cell.style
            if style.isDefaultStorage { continue }
            let id = style.storageIdentity
            if checkedCleanStyles.contains(id) { continue }
            if style.hasThemeColor { return true }
            checkedCleanStyles.insert(id)
        }
        if conditionalFormats.contains(where: { rule in
            rule.colorScaleColors.contains { $0.needsTheme } || rule.style?.hasThemeColor == true
        }) {
            return true
        }
        return sparklineGroups.contains { group in SparklineGroup.colors.contains { group[keyPath: $0].needsTheme } }
    }

    fileprivate mutating func mapColors(_ change: (OfficeColor) -> OfficeColor) {
        tabColor = tabColor.map(change)
        var cleanStyles: Set<ObjectIdentifier> = []
        for (address, cell) in cells {
            let style = cell.style
            if style.isDefaultStorage { continue }
            let id = style.storageIdentity
            if cleanStyles.contains(id) { continue }
            if style.hasThemeColor {
                cells[address]?.style.mapColors(change)
            } else {
                cleanStyles.insert(id)
            }
        }
        for index in conditionalFormats.indices {
            conditionalFormats[index].colorScaleColors = conditionalFormats[index].colorScaleColors.map(change)
            conditionalFormats[index].style?.mapColors(change)
        }
        for index in sparklineGroups.indices {
            var group = sparklineGroups[index]
            for path in SparklineGroup.colors { group[keyPath: path] = change(group[keyPath: path]) }
            sparklineGroups[index] = group
        }
    }
}

extension CellStyle {
    private static var edges: [WritableKeyPath<CellBorders, CellBorderEdge?>] { [\.left, \.right, \.top, \.bottom, \.diagonal] }

    var colors: [OfficeColor?] { [fontColor, backgroundColor] + Self.edges.map { borders?[keyPath: $0]?.color } }

    fileprivate mutating func mapColors(_ change: (OfficeColor) -> OfficeColor) {
        fontColor = fontColor.map(change)
        backgroundColor = backgroundColor.map(change)
        guard var copy = borders else { return }
        for path in Self.edges {
            let color = copy[keyPath: path]?.color.map(change)
            copy[keyPath: path]?.color = color
        }
        borders = copy
    }
}

extension SparklineGroup {
    static var colors: [WritableKeyPath<SparklineGroup, OfficeColor>] { [
        \.seriesColor, \.negativeColor, \.axisColor, \.markersColor, \.firstPointColor, \.lastPointColor, \.highPointColor, \.lowPointColor
    ] }
}
