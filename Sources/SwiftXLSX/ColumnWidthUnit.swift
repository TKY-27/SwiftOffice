import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// What one unit of a stored column width is: the widest digit of the workbook's default font, in whole pixels
/// at 96 dpi (ECMA-376-1 §18.3.1.13). A stored width already includes the padding of the cell.
struct ColumnWidthUnit: Sendable, Hashable {
    /// Calibri 11, which is also what this library writes into new workbooks.
    private(set) var digitPixels = 7.0

    init() {}

    init(fontName: String, fontSize: Double) {
        let key = Self.key(fontName)
        if let hinted = Self.hintedDigits[key]?[fontSize] {
            digitPixels = hinted
            return
        }
        // Windows rounds the pixel size of the font first, then the advance.
        let pixelSize = (min(409, max(1, fontSize)) * 96 / 72).rounded()
        digitPixels = max(1, (pixelSize * (Self.digitAdvances[key] ?? Self.resolvedAdvance(fontName))).rounded())
    }

    func points(_ width: Double) -> Double {
        min(790, max(0, (width * digitPixels).rounded() * 0.75))
    }

    /// Width of columns that nothing describes: `baseColWidth` digits and 5 pixels of padding, in steps of 8 pixels.
    func standardPoints(digits: Double) -> Double {
        min(790, ((digits * digitPixels + 5) / 8).rounded(.up) * 8 * 0.75)
    }

    private static func key(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func resolvedAdvance(_ name: String) -> Double {
        let font = OfficeTextFont.resolve(TextStyle(fonts: FontSet(latin: name)), theme: .office)
        return "0123456789".map(font.advanceFactor).max() ?? 0.5
    }

    /// Sizes at which the hinted digits are narrower than their outlines.
    private static let hintedDigits: [String: [Double: Double]] = [
        "calibri": [11: 7], "calibrilight": [11: 7], "timesnewroman": [10: 6, 11: 7, 14: 9]
    ]

    /// Digit advances in em of default fonts that are often not installed, or have another name where they are.
    private static let digitAdvances: [String: Double] = [
        "calibri": 0.507, "calibrilight": 0.507, "cambria": 0.554, "candara": 0.552, "consolas": 0.55, "constantia": 0.546,
        "corbel": 0.524, "aptos": 0.534, "aptosnarrow": 0.507, "segoeui": 0.539, "arialcyr": 0.556, "garamond": 0.469,
        "bookantiqua": 0.5, "palatinolinotype": 0.5, "gillsansmt": 0.5, "bookmanoldstyle": 0.62, "tmsrmn": 0.5,
        "verdana": 0.636, "tahoma": 0.546, "trebuchetms": 0.524, "georgia": 0.614, "centurygothic": 0.554, "lucidasansunicode": 0.632,
        "mspgothic": 0.5, "mspゴシック": 0.5, "msgothic": 0.5, "msゴシック": 0.5, "mspmincho": 0.5, "msp明朝": 0.5,
        "msmincho": 0.5, "ms明朝": 0.5, "yugothic": 0.556, "游ゴシック": 0.556, "yumincho": 0.542, "游明朝": 0.542,
        "meiryo": 0.621, "メイリオ": 0.621, "simsun": 0.5, "宋体": 0.5, "nsimsun": 0.5, "新宋体": 0.5, "simhei": 0.5, "黑体": 0.5,
        "dengxian": 0.527, "等线": 0.527, "microsoftyahei": 0.586, "微软雅黑": 0.586, "pmingliu": 0.5, "新細明體": 0.5,
        "mingliu": 0.5, "細明體": 0.5, "microsoftjhenghei": 0.58, "微軟正黑體": 0.58, "malgungothic": 0.551, "맑은고딕": 0.551,
        "gulim": 0.574, "굴림": 0.574, "batang": 0.596, "바탕": 0.596
    ]
}
