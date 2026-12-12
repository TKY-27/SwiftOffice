import SwiftOfficeRender
import SwiftOfficeCore
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO

extension Presentation {
    public func renderSlide(at index: Int, scale: Double = 2) throws -> CGImage {
        try page(at: index).render(scale: scale)
    }

    public func thumbnail(at index: Int, maxPixelSize: Int = 320) throws -> CGImage {
        try page(at: index).thumbnail(maxPixelSize: maxPixelSize)
    }
}
#endif
