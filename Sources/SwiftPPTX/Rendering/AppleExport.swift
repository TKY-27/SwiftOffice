import SwiftOfficeRender
import SwiftOfficeCore
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO

extension Presentation {
    /// Draws the slide at a zero-based index with `maxPixelSize` pixels on its longer side.
    public func thumbnail(at index: Int, maxPixelSize: Int = 320) throws -> CGImage {
        try page(at: index).thumbnail(maxPixelSize: maxPixelSize)
    }
}
#endif
