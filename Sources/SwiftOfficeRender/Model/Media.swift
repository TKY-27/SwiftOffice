import SwiftOfficeCore
import Foundation

/// Format of a picture, recognized from its first bytes.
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

    /// Whether Office files can hold this format as it is. HEIC and WebP are converted when a presentation is saved, on
    /// Apple platforms only. For SVG and unknown formats, saving throws `OfficeError.unsupportedPicture`.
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

/// Image dimensions and color metadata parsed from the file header.
public struct ImageMetadata: Sendable, Hashable, Codable {
    public var format: ImageFormat
    /// Width as stored. Swap it with `pixelHeight` when `exifOrientation` is 5 to 8.
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Pixels per inch. 96 when the picture does not say it.
    public var dpiX: Double
    public var dpiY: Double
    /// How the stored pixels must be turned: 1 means upright, 2 to 8 are the values of the EXIF standard.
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

/// How a picture fills its frame. A saved file holds only the result, so pictures read from a file have `stretch`.
public enum ImagePlacement: String, Sendable, Hashable, Codable, CaseIterable {
    /// Preserves aspect ratio, centered inside the target frame.
    case fit
    /// Fills the frame and cuts off what does not fit, equally on both sides.
    case fill
    /// Stretches to fill the target frame without preserving aspect ratio.
    case stretch
    /// Real size, from the pixels and dpi of the picture, centered in the frame.
    case center
}

/// How much to cut off each side, in percent of the width or height of the picture. The initializer limits each value
/// to 0 through 99.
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

/// The bytes of a picture file.
public struct ImageAsset: Sendable, Hashable, Codable {
    public var data: Data
    /// For your own use. The format is always recognized from `data`.
    public var formatHint: ImageFormat?
    /// Name of the original file, if known. Files in a document get their own names.
    public var suggestedFileName: String?

    public init(data: Data, formatHint: ImageFormat? = nil, suggestedFileName: String? = nil) {
        self.data = data
        self.formatHint = formatHint
        self.suggestedFileName = suggestedFileName
    }

    /// Reads a local file without checking that it is a picture. Throws `OfficeError.fileAccess` when it cannot be read.
    public init(contentsOf url: URL) throws {
        guard url.isFileURL else { throw OfficeError.invalidArgument("A local image file is required") }
        let loaded = try OfficeError.accessingFile("Cannot read '\(url.path)'") { try Data(contentsOf: url) }
        self.init(data: loaded, suggestedFileName: url.lastPathComponent)
    }
}
