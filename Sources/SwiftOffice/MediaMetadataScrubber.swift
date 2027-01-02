import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

enum MediaMetadataScrubber {
    private static let pngSignature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]

    static func raster(_ data: Data, limits: SecurityLimits = .standard) throws -> Data? {
        let isJPEG = data.starts(with: [0xFF, 0xD8])
        guard isJPEG || data.starts(with: pngSignature) else { return nil }
        do {
            return try isJPEG ? jpeg(data, limits: limits) : png(data, limits: limits)
        } catch OfficeError.unsupportedPicture {
            // Retain the part type and placement, but never copy an unparseable metadata payload.
            if isJPEG {
                let blank = try JPEGCodec.encodeRGBA(width: 1, height: 1, rgba: [255, 255, 255, 255])
                return try jpeg(blank, limits: limits)
            }
            return try PNGCodec.encodeRGBA(width: 1, height: 1, rgba: [0, 0, 0, 0], dpiX: 0, dpiY: 0)
        }
    }

    private static func validICC(_ profile: Data) -> Bool {
        guard profile.count >= 128, profile.dropFirst(36).starts(with: "acsp".utf8) else { return false }
        return profile.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } == profile.count
    }

    private struct JPEGProfile {
        var parts = [Int: Data]()
        var total: Int?

        mutating func append(_ segment: Data) {
            let body = segment.dropFirst(4)
            guard body.count > 14, body.starts(with: "ICC_PROFILE\0".utf8) else { return }
            let index = Int(body[body.startIndex + 12])
            let count = Int(body[body.startIndex + 13])
            guard index > 0, index <= count, parts[index] == nil, total == nil || total == count else {
                total = -1
                return
            }
            total = count
            parts[index] = segment
        }

        func segments() -> Data {
            guard total == parts.count else { return Data() }
            let ordered = parts.sorted { $0.key < $1.key }
            var profile = Data()
            for part in ordered { profile.append(part.value.dropFirst(18)) }
            guard validICC(profile) else { return Data() }
            return ordered.reduce(into: Data()) { $0.append($1.value) }
        }
    }

    // Keep encoded scans, including stuffed bytes and restart markers. APP and COM can occur between scans.
    private static func jpeg(_ data: Data, limits: SecurityLimits) throws -> Data {
        let invalid = OfficeError.unsupportedPicture("Malformed JPEG segment")
        var output = Data([0xFF, 0xD8])
        var cursor = data.startIndex + 2
        var inScan = false
        var sawScan = false
        var exif: Range<Int>?
        var profile = JPEGProfile()
        while cursor < data.endIndex {
            let start = data[cursor...].firstIndex(of: 0xFF) ?? data.endIndex
            if inScan { output.append(data[cursor..<start]) }
            cursor = start
            while cursor < data.endIndex, data[cursor] == 0xFF { cursor += 1 }
            guard cursor < data.endIndex else { break }
            let marker = data[cursor]
            cursor += 1
            if marker == 0xD9 { break }
            if marker == 1 || inScan && (marker == 0 || (0xD0...0xD7).contains(marker)) {
                output.append(data[start..<cursor])
                continue
            }
            guard data.endIndex - cursor >= 2 else { throw invalid }
            let length = Int(data[cursor]) * 256 + Int(data[cursor + 1])
            guard length >= 2, length <= data.endIndex - cursor else { throw invalid }
            let payload = data[(cursor + 2)..<(cursor + length)]
            let segment = data[(cursor - 2)..<(cursor + length)]
            cursor += length
            switch marker {
            case 0xE1 where exif == nil && payload.starts(with: "Exif\0\0".utf8):
                // Read the orientation from the normalized stream even if padding preceded the EXIF header.
                exif = output.count..<(output.count + segment.count)
                output.append(segment)
            case 0xE2:
                profile.append(segment)
            case 0xEE where payload.count == 12 && payload.starts(with: "Adobe".utf8) && (payload.last ?? 3) <= 2:
                output.append(segment)
            case 0xE0...0xEF, 0xFE:
                break
            default:
                output.append(segment)
            }
            if marker == 0xDA { sawScan = true }
            inScan = marker == 0xDA || inScan && marker == 0xDC
        }
        guard sawScan else { throw invalid }
        output.append(contentsOf: [0xFF, 0xD9])
        if let exif {
            let orientation = (try? ImageAsset(data: output).metadata(limits: limits).exifOrientation) ?? 1
            output.removeSubrange(exif)
            if (2...8).contains(orientation) {
                let tag: [UInt8] = [0xFF, 0xE1, 0, 34, 69, 120, 105, 102, 0, 0, 73, 73, 42, 0, 8, 0, 0, 0,
                                    1, 0, 18, 1, 3, 0, 1, 0, 0, 0, UInt8(orientation), 0, 0, 0, 0, 0, 0, 0]
                output.insert(contentsOf: tag, at: 2)
            }
        }
        output.insert(contentsOf: profile.segments(), at: 2)
        return output
    }

    private static func pngProfile(_ payload: Data, limits: SecurityLimits) -> Data? {
        guard let separator = payload.prefix(80).firstIndex(of: 0), separator > payload.startIndex,
              separator + 2 < payload.endIndex, payload[separator + 1] == 0 else { return nil }
        let compressed = payload[(separator + 2)...]
        let bytes = min(limits.maxEntryUncompressedSize, limits.maxTotalUncompressedSize)
        guard let profile = try? SwiftOfficeCore.Compression.zlibDecompress(
            compressed, maxUncompressedSize: bytes, maxCompressionRatio: limits.maxCompressionRatio
        ), validICC(profile) else { return nil }
        // The profile name is arbitrary text.
        let content = Data("iCCPICC\0\0".utf8) + compressed
        let length = UInt32(content.count - 4).bigEndian
        let crc = PureCRC32.checksum(content).bigEndian
        return withUnsafeBytes(of: length) { Data($0) } + content + withUnsafeBytes(of: crc) { Data($0) }
    }

    private static func png(_ data: Data, limits: SecurityLimits) throws -> Data {
        let invalid = OfficeError.unsupportedPicture("Malformed PNG chunk")
        var output = Data(pngSignature)
        var cursor = data.startIndex + pngSignature.count
        var color: UInt8?
        var palette = 0
        var sawPixels = false
        let colorLengths = ["sRGB": 1, "gAMA": 4, "cHRM": 32]
        while data.endIndex - cursor >= 12 {
            let count = data[cursor..<(cursor + 4)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            guard count <= data.endIndex - cursor - 12 else { throw invalid }
            let end = cursor + 8 + Int(count)
            let type = String(decoding: data[(cursor + 4)..<(cursor + 8)], as: UTF8.self)
            let payload = data[(cursor + 8)..<end]
            if type == "IEND" { break }
            if type == "IDAT", count > 0 { sawPixels = true }
            if type == "IHDR" {
                guard color == nil, count == 13 else { throw invalid }
                color = data[cursor + 17]
            }
            if type == "PLTE" {
                guard count > 0, count <= 768, count % 3 == 0 else { throw invalid }
                palette = Int(count) / 3
            }
            let transparency = (color == 0 && count == 2) || (color == 2 && count == 6)
                || (color == 3 && count > 0 && count <= palette)
            let critical = ["IHDR", "PLTE", "IDAT"].contains(type)
            if critical || type == "tRNS" && transparency || colorLengths[type] == Int(count) || type == "iCCP" {
                let crc = PureCRC32.checksum(data[(cursor + 4)..<end])
                let stored = data[end..<(end + 4)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                if crc != stored {
                    guard !critical else { throw invalid }
                    cursor = end + 4
                    continue
                }
                if type == "iCCP" {
                    if let clean = pngProfile(payload, limits: limits) { output.append(clean) }
                } else {
                    output.append(data[cursor..<(end + 4)])
                }
            }
            cursor = end + 4
        }
        guard color != nil, sawPixels else { throw invalid }
        // The canonical empty IEND also repairs a missing or damaged terminator.
        output.append(contentsOf: [0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130])
        return output
    }

    private static let svgURI = "http://www.w3.org/2000/svg"
    private static let allowed: Set<String> = [svgURI, "http://www.w3.org/1999/xlink", "http://www.w3.org/XML/1998/namespace"]

    static func svg(
        _ element: inout CoreXMLElement, limits: SecurityLimits, removeLinks: Bool,
        scope outer: [String: String] = ["xml": "http://www.w3.org/XML/1998/namespace"], depth: Int = 0
    ) throws {
        let scope = SanitizerNamespace.scope(of: element, in: outer)
        element.attributes.removeAll {
            if $0.isNamespaceDeclaration { return !allowed.contains($0.value) }
            guard let prefix = $0.prefix else { return false }
            return !allowed.contains(scope[prefix] ?? "")
        }
        for index in element.attributes.indices {
            let attribute = element.attributes[index]
            let uri = ["href", "src"].contains(attribute.localName.lowercased())
            let value = uri ? attribute.value.trimmingCharacters(in: .whitespacesAndNewlines) : attribute.value
            if uri, value.lowercased().hasPrefix("data:") {
                element.attributes[index].value = try cleanURI(value, limits: limits, removeLinks: removeLinks, depth: depth)
            } else if value.localizedCaseInsensitiveContains("data:image/") {
                element.attributes[index].value = try cleanCSS(value, limits: limits, removeLinks: removeLinks, depth: depth)
            }
        }
        if element.localName.lowercased() == "style" {
            element.children = [.text(try cleanCSS(element.textContent, limits: limits, removeLinks: removeLinks, depth: depth))]
            return
        }
        element.children = try element.children.compactMap { node in
            guard case .element(var child) = node else { return node }
            let bindings = SanitizerNamespace.scope(of: child, in: scope)
            let namespace = bindings[child.prefix ?? ""] ?? (child.prefix == nil ? svgURI : "")
            guard namespace == svgURI, !["metadata", "rdf", "title", "desc"].contains(child.localName.lowercased()) else { return nil }
            try svg(&child, limits: limits, removeLinks: removeLinks, scope: scope, depth: depth)
            return .element(child)
        }
    }

    private static func cleanCSS(_ text: String, limits: SecurityLimits, removeLinks: Bool, depth: Int) throws -> String {
        var rest = text[...]
        var output = ""
        while let start = rest.range(of: "data:image/", options: .caseInsensitive)?.lowerBound {
            let prefix = rest[..<start]
            output += prefix
            let quote = prefix.last(where: { !$0.isWhitespace }).flatMap { "'\"".contains($0) ? $0 : nil }
            rest = rest[start...]
            var value = ""
            while let char = rest.first {
                if let quote {
                    if char == quote { break }
                } else if char.isWhitespace || char == ")" || char == "'" || char == "\"" { break }
                rest.removeFirst()
                if char == "\\", let escaped = rest.popFirst() {
                    value.append(escaped)
                } else {
                    value.append(char)
                }
            }
            let clean = try cleanURI(value, limits: limits, removeLinks: removeLinks, depth: depth)
            output += clean.isEmpty ? "#" : clean
        }
        return output + rest
    }

    private static func cleanURI(_ value: String, limits: SecurityLimits, removeLinks: Bool, depth: Int) throws -> String {
        guard let comma = value.firstIndex(of: ",") else { return "" }
        let header = value[..<comma].lowercased()
        guard header.hasPrefix("data:image/") else { return "" }
        let body = String(value[value.index(after: comma)...])
        let decoded = header.hasSuffix(";base64")
            ? Data(base64Encoded: body, options: .ignoreUnknownCharacters)
            : Data(OPCPackage.percentDecodePath(body).utf8)
        guard let bytes = decoded, bytes.count <= min(limits.maxEntryUncompressedSize, limits.maxTotalUncompressedSize) else { return "" }
        if let clean = try raster(bytes, limits: limits) {
            let mime = clean.starts(with: pngSignature) ? "png" : "jpeg"
            return "data:image/" + mime + ";base64," + clean.base64EncodedString()
        }
        if header.hasPrefix("data:image/svg+xml") {
            guard depth < DocumentSanitizerPackageScrubber.maxEmbeddingDepth else { return "" }
            guard var nested = try? XMLTreeParser.parse(bytes, limits: limits), nested.root.localName == "svg" else { return "" }
            try svg(&nested.root, limits: limits, removeLinks: removeLinks, depth: depth + 1)
            if removeLinks { SanitizerSVG.scrub(&nested.root, cleanImages: true) }
            return "data:image/svg+xml;base64," + (try XMLWriter.serialize(nested)).base64EncodedString()
        }
        if ["data:image/png", "data:image/jpeg", "data:image/jpg"].contains(where: header.hasPrefix) { return "" }
        return value
    }
}
