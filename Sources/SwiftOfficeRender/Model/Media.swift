import SwiftOfficeCore
import Foundation

public enum ImageFormat: String, Sendable, Hashable, Codable, CaseIterable {
    case png
    case jpeg
    case gif
    case bmp
    case tiff
    case emf
    case wmf
    case svg
    case heic
    case webp
    case unknown

    public var isNativelyEmbeddable: Bool {
        switch self {
        case .png, .jpeg, .gif, .bmp, .tiff, .emf, .wmf:
            return true
        case .svg, .heic, .webp, .unknown:
            return false
        }
    }

    public var mimeType: String {
        switch self {
        case .png: return "image/png"
        case .jpeg: return "image/jpeg"
        case .gif: return "image/gif"
        case .bmp: return "image/bmp"
        case .tiff: return "image/tiff"
        case .emf: return "image/x-emf"
        case .wmf: return "image/x-wmf"
        case .svg: return "image/svg+xml"
        case .heic: return "image/heic"
        case .webp: return "image/webp"
        case .unknown: return "application/octet-stream"
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpeg"
        case .gif: return "gif"
        case .bmp: return "bmp"
        case .tiff: return "tiff"
        case .emf: return "emf"
        case .wmf: return "wmf"
        case .svg: return "svg"
        case .heic: return "heic"
        case .webp: return "webp"
        case .unknown: return "bin"
        }
    }
}

public struct ImageMetadata: Sendable, Hashable, Codable {
    public var format: ImageFormat
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var dpiX: Double
    public var dpiY: Double
    public var exifOrientation: Int

    public init(
        format: ImageFormat,
        pixelWidth: Int,
        pixelHeight: Int,
        dpiX: Double = 96.0,
        dpiY: Double = 96.0,
        exifOrientation: Int = 1
    ) {
        self.format = format
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.dpiX = dpiX > 0 ? dpiX : 96.0
        self.dpiY = dpiY > 0 ? dpiY : 96.0
        self.exifOrientation = exifOrientation
    }
}

public enum ImagePlacement: String, Sendable, Hashable, Codable, CaseIterable {
    /// Preserves aspect ratio, centered inside the target frame.
    case fit
    /// Fills the target frame, symmetrically cropping overflow via `a:srcRect`.
    case fill
    /// Stretches to fill the target frame without preserving aspect ratio.
    case stretch
    /// Uses native image physical size from pixel dimensions and DPI, centered in frame.
    case center
}

public struct ImageCrop: Sendable, Hashable, Codable {
    public var leadingPercent: Double
    public var topPercent: Double
    public var trailingPercent: Double
    public var bottomPercent: Double

    public init(
        leadingPercent: Double = 0,
        topPercent: Double = 0,
        trailingPercent: Double = 0,
        bottomPercent: Double = 0
    ) {
        self.leadingPercent = min(max(leadingPercent.isFinite ? leadingPercent : 0, 0), 99)
        self.topPercent = min(max(topPercent.isFinite ? topPercent : 0, 0), 99)
        self.trailingPercent = min(max(trailingPercent.isFinite ? trailingPercent : 0, 0), 99)
        self.bottomPercent = min(max(bottomPercent.isFinite ? bottomPercent : 0, 0), 99)
    }

    public static let none = ImageCrop()

    public var isZero: Bool {
        leadingPercent == 0 && topPercent == 0 && trailingPercent == 0 && bottomPercent == 0
    }
}

public struct ImageAsset: Sendable, Hashable, Codable {
    public var data: Data
    public var formatHint: ImageFormat?
    public var suggestedFileName: String?

    public init(data: Data, formatHint: ImageFormat? = nil, suggestedFileName: String? = nil) {
        self.data = data
        self.formatHint = formatHint
        self.suggestedFileName = suggestedFileName
    }

    public init(contentsOf url: URL) throws(OfficeError) {
        guard url.isFileURL else { throw .ioError("A local image file is required") }
        do {
            let loaded = try Data(contentsOf: url)
            self.init(data: loaded, suggestedFileName: url.lastPathComponent)
        } catch {
            throw .ioError("Failed to read image at \(url.path): \(error.localizedDescription)")
        }
    }
}
