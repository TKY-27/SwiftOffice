import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX

/// The active document owns one blip store. The same picture may occur on several slides.
final class PPTPictures {
    let report = ConversionIssues()
    var size: OfficeSize?
    private let importer: PPTBinaryImporter
    private let data: Data
    private let limits: SecurityLimits
    private var offsets: [Int?] = []
    private var cache: [Int: ImageAsset] = [:]
    private var failed: Set<Int> = []
    private var remaining: Int
    private var nodes = 0

    init(_ importer: PPTBinaryImporter) {
        self.importer = importer
        limits = importer.limits
        remaining = limits.maxTotalUncompressedSize
        data = importer.cfb.streamData(atPath: "PP97_DUALSTORAGE/Pictures") ?? importer.cfb.streamData(atPath: "Pictures") ?? Data()
    }

    // [MS-PPT] DocumentAtom.slideSize and OfficeArtClientAnchor use 576 master units per inch.
    static func slideSize(_ atom: Data) -> OfficeSize? {
        var cursor = BinaryCursor(atom)
        guard let width = try? cursor.readInt32LE(), let height = try? cursor.readInt32LE(),
              (576...32_256).contains(width), (576...32_256).contains(height) else { return nil }
        return .pt(width: Double(width) / 8, height: Double(height) / 8)
    }

    // Comment10Container is stored under ProgTags / ProgBinaryTag / BinaryTagDataBlob.
    static func containsComment(_ bytes: Data, depth: Int = 0) -> Bool {
        guard depth < 4 else { return false }
        var pos = bytes.startIndex
        while let record = PPTBinaryImporter.readRecordHeader(in: bytes, pos: &pos) {
            if record.recType == 0x2EE0 { return true }
            if record.recType == 0x138A || record.recType == 0x138B,
               containsComment(record.body, depth: depth + 1) { return true }
        }
        return false
    }

    func readStore(_ drawingGroup: Data?) throws(OfficeError) {
        guard let drawingGroup else { return }
        var pending = [drawingGroup]
        while let bytes = pending.popLast() {
            var pos = bytes.startIndex
            while let record = nextDrawingRecord(in: bytes, pos: &pos) {
                try countNode()
                switch record.recType {
                case 0xF000, 0xF001: pending.append(record.body)
                case 0xF007:
                    // [MS-ODRAW] OfficeArtFBSE.foDelay is a byte offset in the Pictures stream.
                    guard offsets.count < limits.maxEntryCount else { throw .limitExceeded("Too many PowerPoint pictures") }
                    let raw = try? BinaryCursor.uint32LE(record.body, at: 28)
                    offsets.append(raw.flatMap { Int(exactly: $0) })
                default: break
                }
            }
        }
    }

    private func nextDrawingRecord(in bytes: Data, pos: inout Int) -> PPTBinaryImporter.RecordHeader? {
        guard pos < bytes.endIndex else { return nil }
        let record = PPTBinaryImporter.readRecordHeader(in: bytes, pos: &pos)
        if record == nil { report.dropped("Drawing records") }
        return record
    }

    private func countNode() throws(OfficeError) {
        guard nodes < limits.maxXMLNodeCount else { throw .limitExceeded("PowerPoint drawing record limit") }
        nodes += 1
    }

    func add(_ container: PPTBinaryImporter.SlideAccumulator?, to slide: inout Slide, index: Int) throws(OfficeError) {
        report.location = .slide(index)
        if container?.hasComments == true { report.dropped("Slide comments") }
        if container?.hasTransition == true { report.dropped("Slide transitions") }
        guard let drawing = container?.drawing else { return }
        var pictures: [PageElement] = []
        try visit(drawing, depth: 0, group: nil, into: &pictures)
        guard pictures.count <= limits.maxElementsPerSlide, slide.elements.count <= limits.maxElementsPerSlide - pictures.count else {
            throw .limitExceeded("Too many slide elements")
        }
        slide.elements.insert(contentsOf: pictures, at: 0)
    }

    private struct Group {
        let frame: OfficeFrame
        let bounds: OfficeFrame

        func map(_ child: OfficeFrame) -> OfficeFrame {
            let sx = frame.width.points / bounds.width.points
            let sy = frame.height.points / bounds.height.points
            return .pt(
                x: frame.x.points + (child.x.points - bounds.x.points) * sx,
                y: frame.y.points + (child.y.points - bounds.y.points) * sy,
                width: child.width.points * sx, height: child.height.points * sy
            )
        }
    }

    private func visit(
        _ bytes: Data, depth: Int, group: Group?, into pictures: inout [PageElement]
    ) throws(OfficeError) {
        guard depth <= min(limits.maxXMLDepth, PPTBinaryImporter.maxRecordDepth) else {
            throw .limitExceeded("PowerPoint drawing depth")
        }
        var pos = bytes.startIndex
        var current = group
        while let record = nextDrawingRecord(in: bytes, pos: &pos) {
            try countNode()
            switch record.recType {
            case 0xF002, 0xF003:
                try visit(record.body, depth: depth + 1, group: current, into: &pictures)
            case 0xF004:
                let shape = try readShape(record.body, group: current)
                if let bounds = shape.bounds, let frame = shape.frame { current = Group(frame: frame, bounds: bounds) }
                guard let id = shape.picture else { continue }
                guard let frame = shape.frame, let asset = try image(id) else { report.dropped("Pictures"); continue }
                guard pictures.count < limits.maxElementsPerSlide else { throw .limitExceeded("Too many pictures on a slide") }
                let picture = Picture(asset, frame: frame, placement: .stretch, crop: shape.crop, rotation: shape.rotation)
                pictures.append(.picture(picture))
            default: break
            }
        }
    }

    private struct Shape {
        var picture: Int?
        var crop = ImageCrop.none
        var rotation: Double = 0
        var bounds: OfficeFrame?
        var frame: OfficeFrame?
    }

    private func readShape(_ bytes: Data, group: Group?) throws(OfficeError) -> Shape {
        var shape = Shape()
        var pos = bytes.startIndex
        while let record = nextDrawingRecord(in: bytes, pos: &pos) {
            try countNode()
            switch record.recType {
            case 0xF010: shape.frame = importer.decodeClientAnchor(record.body)
            case 0xF009: shape.bounds = rect(record.body)
            case 0xF00F:
                if let child = rect(record.body) { shape.frame = group?.map(child) ?? child }
            case 0xF00B, 0xF121, 0xF122:
                // [MS-ODRAW] OfficeArtFOPT.pib is a one-based index, not a stream offset.
                var reader = BinaryCursor(record.body)
                let count = Int(record.verAndInst >> 4)
                if count > reader.remaining / 6 { report.dropped("Drawing properties") }
                for _ in 0..<min(count, reader.remaining / 6) {
                    guard let key = try? reader.readUInt16LE(), let value = try? reader.readUInt32LE() else { break }
                    applyProperty(key & 0x3FFF, value: value, shape: &shape)
                }
            case 0xF00A:
                let type = record.verAndInst >> 4
                if let flags = try? BinaryCursor.uint32LE(record.body, at: 4), flags & 0x10 != 0 { report.dropped("Embedded objects") }
                if type != 0 && type != 75 && type != 202 && type != 1 { report.dropped("Drawing appearance") }
            case 0xF011:
                var childPos = record.body.startIndex
                while let child = nextDrawingRecord(in: record.body, pos: &childPos) {
                    try countNode()
                    // [MS-PPT] ShapeClientData can contain an animation, an object reference and click actions.
                    switch child.recType {
                    case 0x1014: report.dropped("Animations")
                    case 0x0BC1: report.dropped("Embedded objects")
                    case 0x0FF2: report.dropped("Slide actions")
                    default: break
                    }
                }
            default: break
            }
        }
        return shape
    }

    private func applyProperty(_ key: UInt16, value: UInt32, shape: inout Shape) {
        // [MS-ODRAW] rotation is in degrees and crop values are fractions, both signed 16.16.
        let fixed = Double(Int32(bitPattern: value)) / 65_536
        switch key {
        case 4: shape.rotation = fixed
        case 0x0100...0x0103:
            guard fixed >= 0, fixed <= 0.99 else { report.dropped("Picture cropping"); return }
            switch key {
            case 0x0100: shape.crop.topPercent = fixed * 100
            case 0x0101: shape.crop.bottomPercent = fixed * 100
            case 0x0102: shape.crop.leadingPercent = fixed * 100
            default: shape.crop.trailingPercent = fixed * 100
            }
        case 0x0104: shape.picture = Int(exactly: value) ?? 0
        case 0x0186 where value != 0: report.dropped("Picture fills")
        default: break
        }
    }

    private func rect(_ bytes: Data) -> OfficeFrame? {
        var reader = BinaryCursor(bytes)
        guard let left = try? reader.readInt32LE(), let top = try? reader.readInt32LE(),
              let right = try? reader.readInt32LE(), let bottom = try? reader.readInt32LE(), right > left, bottom > top else { return nil }
        return .pt(x: Double(left) / 8, y: Double(top) / 8, width: (Double(right) - Double(left)) / 8,
                   height: (Double(bottom) - Double(top)) / 8)
    }

    private func image(_ id: Int) throws(OfficeError) -> ImageAsset? {
        guard id > 0, id <= offsets.count, let offset = offsets[id - 1], offset < data.count else { return nil }
        if let asset = cache[offset] { return asset }
        guard failed.insert(offset).inserted else { return nil }
        var pos = data.startIndex + offset
        guard let blip = PPTBinaryImporter.readRecordHeader(in: data, pos: &pos) else { return nil }
        let instance = blip.verAndInst >> 4
        // OfficeArtBlip records have either one UID or two, followed by a tag or an OfficeArtMetafileHeader.
        let skip = [0x46B, 0x6E1, 0x217, 0x3D5, 0x6E3, 0x6E5].contains(instance) ? 32 : 16
        guard blip.body.count > skip else { return nil }
        let payload = blip.body.dropFirst(skip)
        let bytes: Data
        guard payload.count <= limits.maxEntryUncompressedSize else { throw .limitExceeded("PowerPoint picture exceeds limit") }
        switch blip.recType {
        case 0xF01D, 0xF01E, 0xF02A, 0xF029:
            bytes = Data(payload.dropFirst())
        case 0xF01A, 0xF01B:
            // OfficeArtMetafileHeader.cbSave excludes padding that can follow the compressed stream.
            guard payload.count >= 34, let raw = try? BinaryCursor.uint32LE(payload, at: 28),
                  let length = Int(exactly: raw), length <= payload.count - 34 else { return nil }
            let packed = Data(payload.dropFirst(34).prefix(length))
            if payload[payload.startIndex + 32] == 0 {
                do {
                    bytes = try Compression.zlibDecompress(
                        packed, maxUncompressedSize: min(remaining, limits.maxEntryUncompressedSize),
                        maxCompressionRatio: limits.maxCompressionRatio
                    )
                } catch {
                    if case .limitExceeded = error { throw error }
                    return nil
                }
            } else {
                bytes = packed
            }
        default: return nil
        }
        guard bytes.count <= remaining else { throw .limitExceeded("PowerPoint picture bytes exceed limit") }
        let asset = ImageAsset(data: bytes)
        do {
            _ = try asset.metadata(limits: limits)
        } catch {
            if case .limitExceeded = error { throw error }
            return nil
        }
        remaining -= bytes.count
        failed.remove(offset)
        cache[offset] = asset
        return asset
    }
}
