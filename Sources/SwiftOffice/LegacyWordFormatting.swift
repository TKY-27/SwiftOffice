import Foundation
import SwiftDOCX
import SwiftOfficeCore

/// Formatting runs are keyed by file offset, not by character position in the piece table.
struct LegacyWordFormatting {
    struct Paragraph {
        var style: WordParagraphStyle = .normal
        var alignment: WordAlignment?
        var inTable = false
    }

    struct Character {
        var format = WordRunFormat()
        /// What the run shows. The text itself has a parenthesis in its place.
        var symbol: Unicode.Scalar?

        func resolved(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
            if let symbol, scalar == "(" { return symbol }
            // A picture font stays with its letters, as in newer files.
            guard (0xF000...0xF0FF).contains(scalar.value), !SymbolFont.isPictureFont(format.fontName) else { return scalar }
            return SymbolFont.unicode(scalar, font: format.fontName) ?? scalar
        }
    }

    struct Runs<Value> {
        var entries: [(range: Range<Int>, value: Value)] = []

        func index(at fc: Int) -> Int? {
            var low = 0
            var high = entries.count
            while low < high {
                let mid = low + (high - low) / 2
                if entries[mid].range.upperBound <= fc { low = mid + 1 } else { high = mid }
            }
            return low < entries.count && entries[low].range.contains(fc) ? low : nil
        }
    }

    var paragraphs = Runs<Paragraph>()
    var characters = Runs<Character>()

    init(word: Data, papx: Data, chpx: Data, fonts: Data) {
        let names = Self.fontNames(fonts)
        let toggles: [UInt16: WritableKeyPath<WordRunFormat, Bool?>] = [
            0x0835: \.isBold, 0x0836: \.isItalic, 0x0837: \.isStrikethrough, 0x083A: \.isSmallCaps, 0x083B: \.isAllCaps,
            0x083C: \.isHidden
        ]
        Self.readRuns(word, plc: papx, paragraph: true) { range, page, start, end in
            guard start + 2 <= end, let style = try? BinaryCursor.uint16LE(page, at: start) else { return }
            var format = Paragraph()
            if (1...9).contains(style) { format.style = .heading(Int(style)) }
            Self.properties(page, start + 2, end) { key, pos in
                switch key {
                case 0x2416: format.inTable = page[pos] != 0
                case 0x6649: format.inTable = ((try? BinaryCursor.int32LE(page, at: pos)) ?? 0) > 0
                case 0x2403, 0x2461:
                    let alignments: [WordAlignment] = [.left, .center, .right, .justified]
                    let value = Int(page[pos])
                    if alignments.indices.contains(value) { format.alignment = alignments[value] }
                default: break
                }
            }
            paragraphs.entries.append((range, format))
        }
        Self.readRuns(word, plc: chpx, paragraph: false) { range, page, start, end in
            var format = WordRunFormat()
            var symbol: (font: Int, scalar: Unicode.Scalar)?
            Self.properties(page, start, end) { key, pos in
                switch key {
                case 0x0835...0x083C:
                    // Other values refer to the style, which is not read.
                    if let toggle = toggles[key], page[pos] <= 1 { format[keyPath: toggle] = page[pos] == 1 }
                case 0x2A3E: format.isUnderlined = page[pos] != 0
                case 0x2A48 where (1...2).contains(page[pos]):
                    format.verticalPosition = page[pos] == 1 ? .superscript : .subscript
                case 0x4A43:
                    if let size = try? BinaryCursor.uint16LE(page, at: pos), (2...1638).contains(size) {
                        format.fontSize = Double(size) / 2
                    }
                case 0x4A4F, 0x4A51:
                    if let font = try? BinaryCursor.uint16LE(page, at: pos), names.indices.contains(Int(font)),
                       !names[Int(font)].isEmpty, key == 0x4A4F || format.fontName == nil {
                        format.fontName = names[Int(font)]
                    }
                case 0x6A09:
                    if let font = try? BinaryCursor.uint16LE(page, at: pos), let place = try? BinaryCursor.uint16LE(page, at: pos + 2) {
                        symbol = Unicode.Scalar(place).map { (Int(font), $0) }
                    }
                case 0x6870 where page[pos + 3] == 0:
                    format.color = .rgb(page[pos], page[pos + 1], page[pos + 2])
                case 0x2A42:
                    let colors = ["000000", "0000FF", "00FFFF", "00FF00", "FF00FF", "FF0000", "FFFF00", "FFFFFF",
                                  "000080", "008080", "008000", "800080", "800000", "808000", "808080", "C0C0C0"]
                    let index = Int(page[pos]) - 1
                    if colors.indices.contains(index) { format.color = .hex(colors[index]) }
                default: break
                }
            }
            var shown = symbol?.scalar
            if let symbol, names.indices.contains(symbol.font), !names[symbol.font].isEmpty {
                if !SymbolFont.isPictureFont(names[symbol.font]),
                   let letter = SymbolFont.unicode(symbol.scalar, font: names[symbol.font]) {
                    shown = letter
                } else {
                    format.fontName = names[symbol.font]
                }
            }
            characters.entries.append((range, Character(format: format, symbol: shown)))
        }
    }

    private static func fontNames(_ data: Data) -> [String] {
        guard let count = try? BinaryCursor.uint16LE(data, at: 0) else { return [] }
        var result: [String] = []
        var pos = 4
        for _ in 0..<count {
            guard pos < data.count else { break }
            let next = pos + Int(data[data.startIndex + pos]) + 1
            guard next >= pos + 42, next <= data.count else { break }
            let bytes = data[(data.startIndex + pos + 40)..<(data.startIndex + next)]
            let name = LegacyTextCodec.decodeUTF16LE(bytes).prefix { $0 != "\0" }
            result.append(String(name))
            pos = next
        }
        return result
    }

    private static func readRuns(
        _ word: Data, plc: Data, paragraph: Bool, append: (Range<Int>, Data, Int, Int) -> Void
    ) {
        guard plc.count >= 12, (plc.count - 4).isMultiple(of: 8) else { return }
        let count = (plc.count - 4) / 8
        var lastEnd = 0
        var seen: Set<UInt32> = []
        for index in 0..<count {
            guard let pn = try? BinaryCursor.uint32LE(plc, at: (count + 1 + index) * 4) else { break }
            let pageNumber = pn & 0x003F_FFFF
            guard seen.insert(pageNumber).inserted,
                  let bytes = try? BinaryCursor.slice(word, at: Int(pageNumber) * 512, length: 512) else { continue }
            let page = Data(bytes)
            let runs = Int(page[511])
            let stride = paragraph ? 13 : 1
            let base = (runs + 1) * 4
            guard base + runs * stride <= 511 else { continue }
            for i in 0..<runs {
                guard let start = try? BinaryCursor.int32LE(page, at: i * 4),
                      let end = try? BinaryCursor.int32LE(page, at: i * 4 + 4),
                      start >= lastEnd, end > start else { continue }
                let offset = Int(page[base + i * stride]) * 2
                guard offset >= base + runs * stride, offset < 511, end <= word.count else { continue }
                var pos = offset + 1
                var size = Int(page[offset])
                if paragraph {
                    if size == 0 {
                        guard pos < 511 else { continue }
                        size = Int(page[pos]) * 2
                        pos += 1
                    } else {
                        size = size * 2 - 1
                    }
                }
                // A corrupt entry must not advance the watermark past a later, valid FKP.
                guard pos + size <= 511, size >= (paragraph ? 2 : 1) else { continue }
                append(Int(start)..<Int(end), page, pos, pos + size)
                lastEnd = Int(end)
            }
        }
    }

    private static func properties(_ page: Data, _ start: Int, _ end: Int, apply: (UInt16, Int) -> Void) {
        var pos = start
        while pos + 2 <= end {
            let sprm = UInt16(page[pos]) | (UInt16(page[pos + 1]) << 8)
            pos += 2
            let length: Int
            switch sprm >> 13 {
            case 0, 1: length = 1
            case 2, 4, 5: length = 2
            case 3: length = 4
            case 7: length = 3
            case 6 where sprm == 0xD608 || sprm == 0xD609:
                guard pos + 2 <= end else { return }
                length = Int(page[pos]) + (Int(page[pos + 1]) << 8) + 1
            default:
                guard pos < end else { return }
                length = Int(page[pos]) + 1
            }
            guard pos + length <= end else { return }
            apply(sprm, pos)
            pos += length
        }
    }
}

/// Compressed pieces advance one file byte per CP, UTF-16 pieces advance two.
struct WordPieceTable {
    struct Piece {
        let range: Range<Int>
        let fileOffset: Int
        let compressed: Bool
    }

    var pieces: [Piece] = []
    var units: [UInt16] = []

    func fileOffset(at cp: Int) -> Int? {
        var low = 0
        var high = pieces.count
        while low < high {
            let mid = low + (high - low) / 2
            let piece = pieces[mid]
            if cp < piece.range.lowerBound {
                high = mid
            } else if cp >= piece.range.upperBound {
                low = mid + 1
            } else {
                return piece.fileOffset + (cp - piece.range.lowerBound) * (piece.compressed ? 1 : 2)
            }
        }
        return nil
    }

    static func nextScalar(_ units: ArraySlice<UInt16>, at cp: inout Int) -> Unicode.Scalar {
        let first = units[cp]
        cp += 1
        if let scalar = Unicode.Scalar(first) { return scalar }
        guard UTF16.isLeadSurrogate(first), cp < units.endIndex, UTF16.isTrailSurrogate(units[cp]) else { return "\u{FFFD}" }
        cp += 1
        let high = UInt32(first - 0xD800) << 10
        let low = UInt32(units[cp - 1] - 0xDC00)
        return Unicode.Scalar(0x10000 + high + low) ?? "\u{FFFD}"
    }
}
