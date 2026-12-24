import SwiftOfficeCore
import SwiftOfficeRender

extension OfficeChart {
    /// Colours the series that name no colour as the style of the chart asks for (`c:style`, ECMA-376-1 §21.2.2.227).
    /// Of every eight styles the first is grey, the second uses all accents and the others shades of a single one.
    func colored(byStyleOf root: SwiftOfficeCore.XMLElement?) -> OfficeChart {
        guard let number = root?.firstChild(localName: "style")?[attribute: "val"].flatMap(Int.init), (1...48).contains(number),
              number % 8 != 2 else { return self }
        let accents: [SchemeColor] = [.accent1, .accent2, .accent3, .accent4, .accent5, .accent6]
        let base = OfficeColor.scheme(number % 8 == 1 ? .text1 : accents[(number - 3) % 8])
        return shaded(in: base)
    }
}
