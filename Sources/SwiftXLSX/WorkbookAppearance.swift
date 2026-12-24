import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// What the theme and the styles part of a workbook decide for all of its pages.
struct WorkbookAppearance: Sendable {
    var columnWidthUnit = ColumnWidthUnit()
    var palette = officePalette
    /// Colours and fonts of charts. Workbooks built in code use the theme of new documents.
    var theme = Theme.office
    var tableStyles = TableStyleSheet(palette: officePalette)
    /// Font of the Normal style, which headers, footers and headings are set in.
    var fontName = "Calibri"
    var fontSize = 11.0
    var fontColor: OfficeColor? = "000000"
    /// Of the sheet that is laid out. It is laid out from left to right and then mirrored, see `SheetLayout.mirrored`.
    var isRightToLeft = false

    /// The colours of `Theme.office`, which new workbooks are saved with, in the order of spreadsheets.
    private static let officePalette = [
        "FFFFFF", "000000", "E8E8E8", "0E2841", "156082", "E97132", "196B24", "0F9ED5", "A02B93", "4EA72E", "467886", "96607D"
    ]

    init() {}

    init(fontName: String, fontSize: Double) {
        columnWidthUnit = ColumnWidthUnit(fontName: fontName, fontSize: fontSize)
        (self.fontName, self.fontSize) = (fontName, fontSize)
    }

    init(
        styles: SwiftOfficeCore.XMLElement?,
        dxfs: [CellStyle],
        theme themeRoot: SwiftOfficeCore.XMLElement?,
        palette: [String]
    ) {
        let font = styles?.firstChild(localName: "fonts")?.firstChild(localName: "font")
        if let name = font?.firstChild(localName: "name")?[attribute: "val"],
           let size = font?.firstChild(localName: "sz")?[attribute: "val"].flatMap(Double.init), size.isFinite, size > 0 {
            (fontName, fontSize) = (name, min(409, size))
            columnWidthUnit = ColumnWidthUnit(fontName: name, fontSize: min(409, size))
        }
        fontColor = SpreadsheetStyles.resolveColor(font?.firstChild(localName: "color"), theme: palette)
        self.palette = palette
        tableStyles = TableStyleSheet(styles: styles, dxfs: dxfs, palette: palette)

        // Spreadsheets count the colours of a theme from the light one.
        let colors = palette.map(OfficeColor.hex)
        if colors.count >= 12 {
            theme.palette = ThemePalette(
                dark1: colors[1], light1: colors[0], dark2: colors[3], light2: colors[2],
                accent1: colors[4], accent2: colors[5], accent3: colors[6], accent4: colors[7],
                accent5: colors[8], accent6: colors[9], hyperlink: colors[10], followedHyperlink: colors[11]
            )
        }
        let fonts = themeRoot?.firstChild(localName: "themeElements")?.firstChild(localName: "fontScheme")
        func typeface(_ group: String) -> String? {
            fonts?.firstChild(localName: group)?.firstChild(localName: "latin")?[attribute: "typeface"].flatMap { $0.isEmpty ? nil : $0 }
        }
        theme.fonts.major.latin = typeface("majorFont") ?? fontName
        theme.fonts.minor.latin = typeface("minorFont") ?? fontName
    }
}

/// The moment a printed page names with `&D` and `&T`.
package enum SheetPrintClock {
    /// Date and time to print instead of the current one, as the wall clock shows it in UTC.
    @TaskLocal package static var fixed: Date?

    static var now: Date {
        if let fixed = fixed ?? moment(fromEpoch: ProcessInfo.processInfo.environment["SOURCE_DATE_EPOCH"]) { return fixed }
        let now = Date()
        return now.addingTimeInterval(Double(TimeZone.current.secondsFromGMT(for: now)))
    }

    /// Seconds since 1970, which reproducible builds set for all their tools. They are printed as UTC.
    package static func moment(fromEpoch value: String?) -> Date? {
        value.flatMap(Int64.init).flatMap { (0...253_402_300_799).contains($0) ? Date(timeIntervalSince1970: Double($0)) : nil }
    }
}

extension Workbook {
    /// Tells the layout the default font of a workbook in another format, which its column widths are counted in.
    package mutating func setDefaultFont(name: String, size: Double) {
        importedAppearance = WorkbookAppearance(fontName: name, fontSize: size)
    }
}
