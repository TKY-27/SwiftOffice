import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX

/// Numbers in the cell formats of `.xls` and `.xlsb` files, which mean the same in both.
enum LegacyCellLook {
    static func edge(_ style: Int, color: String?) -> CellBorderEdge? {
        let styles: [CellBorderLineStyle] = [
            .none, .thin, .medium, .dashed, .dotted, .thick, .double, .hair, .mediumDashed, .dashDot, .mediumDashDot,
            .dashDotDot, .mediumDashDotDot, .slantDashDot
        ]
        guard style > 0, styles.indices.contains(style) else { return nil }
        return CellBorderEdge(style: styles[style], color: color.map(OfficeColor.hex))
    }

    static func alignment(_ value: Int) -> CellStyle.Alignment? {
        let all: [CellStyle.Alignment?] = [nil, .left, .center, .right, .fill, .justified, .centerContinuous, .distributed]
        return all[value & 7]
    }

    /// `nil` at the bottom, where Excel puts text by itself.
    static func verticalAlignment(_ value: Int) -> CellStyle.VerticalAlignment? {
        let all: [CellStyle.VerticalAlignment?] = [.top, .center, nil, .justified, .distributed]
        return all.indices.contains(value & 7) ? all[value & 7] : nil
    }

    /// Files count clockwise turns from 91 on. 255 stands for upright letters below each other.
    static func rotation(_ value: UInt8) -> Int? {
        switch value {
        case 1...90, 255: Int(value)
        case 91...180: 90 - Int(value)
        default: nil
        }
    }

    static func protection(isLocked: Bool, isHidden: Bool) -> CellProtection? {
        isLocked && !isHidden ? nil : CellProtection(isLocked: isLocked, isHidden: isHidden)
    }
}
