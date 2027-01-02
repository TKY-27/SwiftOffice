import CFuzzer
import Foundation
@testable import SwiftOfficeCore

// Bytes changed at random almost never survive a ZIP checksum, DEFLATE or a PNG checksum. This mutator unpacks the
// file, changes one part and packs it again, so inputs stay real files and most of them reach the parsers inside.

#if LIBFUZZER
@_cdecl("LLVMFuzzerCustomMutator")
public func customMutator(_ bytes: UnsafeMutablePointer<UInt8>, _ size: Int, _ maxSize: Int, _ seed: UInt32) -> Int {
    var random = Random(state: UInt64(seed) << 1 | 1)
    let input = Data(bytes: bytes, count: size)
    // Some raw changes remain, for the container formats themselves.
    if random.below(20) > 0, let changed = mutated(input, &random), changed.count <= maxSize, changed != input {
        changed.copyBytes(to: bytes, count: changed.count)
        return changed.count
    }
    return LLVMFuzzerMutate(bytes, size, maxSize)
}

/// Puts parts of one package into another, which byte-wise crossover cannot do.
@_cdecl("LLVMFuzzerCustomCrossOver")
public func customCrossOver(
    _ first: UnsafePointer<UInt8>, _ firstSize: Int, _ second: UnsafePointer<UInt8>, _ secondSize: Int,
    _ out: UnsafeMutablePointer<UInt8>, _ maxSize: Int, _ seed: UInt32
) -> Int {
    var random = Random(state: UInt64(seed) << 1 | 1)
    guard var target = try? ZIPArchive(data: Data(bytes: first, count: firstSize), limits: limits), !target.entries.isEmpty,
          let source = try? ZIPArchive(data: Data(bytes: second, count: secondSize), limits: limits) else { return 0 }
    var common = target.entries.indices.filter { index in source.entries.contains { $0.path == target.entries[index].path } }
    common.shuffle(using: &random)
    for index in common.prefix(1 + random.below(3)) {
        if let entry = source.entries.first(where: { $0.path == target.entries[index].path }) { target.entries[index] = entry }
    }
    guard !common.isEmpty, let packed = try? target.serialize(limits: limits), packed.count <= maxSize else { return 0 }
    packed.copyBytes(to: out, count: packed.count)
    return packed.count
}
#endif

struct Random: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    mutating func below(_ bound: Int) -> Int { bound < 2 ? 0 : Int(next() % UInt64(bound)) }
}

private func mutated(_ data: Data, _ random: inout Random) -> Data? {
    if data.starts(with: [0x50, 0x4B]) { return mutatedZIP(data, &random) }
    if CFBContainer.hasCFBSignature(data) { return mutatedCompoundFile(data, &random) }
    if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return mutatedPNG(data, &random) }
    // A byte order mark can come first, and the description of an encrypted file has eight bytes there.
    if let start = data.prefix(16).firstIndex(of: UInt8(ascii: "<")), random.below(5) > 0 {
        return mutatedXML([UInt8](data[start...]), &random).map { data[..<start] + $0 }
    }
    return rawMutated(data)
}

private func rawMutated(_ data: Data) -> Data {
    #if LIBFUZZER
    var buffer = [UInt8](data)
    let room = data.count + 256
    buffer.append(contentsOf: repeatElement(0, count: 256))
    let size = buffer.withUnsafeMutableBufferPointer { LLVMFuzzerMutate($0.baseAddress, data.count, room) }
    return Data(buffer.prefix(size))
    #else
    return data
    #endif
}

private func mutatedZIP(_ data: Data, _ random: inout Random) -> Data? {
    guard var archive = try? ZIPArchive(data: data, limits: limits), !archive.entries.isEmpty else { return nil }
    let index = random.below(archive.entries.count)
    var entry = archive.entries[index]
    switch random.below(40) {
    case 0:
        archive.entries.remove(at: index)
    case 1:
        entry.path = archive.entries[random.below(archive.entries.count)].path
        archive.entries[index].payload = entry.payload
    case 2:
        // The password that the target tries. Few rounds, because each one costs time.
        return try? OOXMLCrypto.encrypt(data, password: "fuzz", spinCount: 10)
    default:
        guard let part = try? entry.decodedData(limits: limits), let changed = mutated(part, &random) else { return nil }
        // Stored, so that libFuzzer sees the content and raw changes can reach it.
        archive.entries[index] = ZIPEntry(path: entry.path, data: changed, compress: changed.count > 20_000)
    }
    return try? archive.serialize(limits: limits)
}

private func mutatedCompoundFile(_ data: Data, _ random: inout Random) -> Data? {
    guard var container = try? CFBContainer(data: data, limits: limits) else { return nil }
    let paths = container.allStreamPaths
    guard !paths.isEmpty else { return nil }
    let path = paths[random.below(paths.count)]
    guard let stream = container.streamData(atPath: path) else { return nil }
    container.setStream(mutated(stream, &random) ?? stream, atPath: path)
    return try? container.serialize()
}

private func mutatedPNG(_ data: Data, _ random: inout Random) -> Data? {
    let bytes = [UInt8](data)
    var chunks: [(type: ArraySlice<UInt8>, body: Data)] = []
    var at = 8
    while at + 12 <= bytes.count {
        let length = bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
        guard at + 12 + length <= bytes.count else { break }
        chunks.append((bytes[at + 4..<at + 8], Data(bytes[at + 8..<at + 8 + length])))
        at += 12 + length
    }
    guard !chunks.isEmpty else { return nil }
    let index = random.below(chunks.count)
    if Array(chunks[index].type) == Array("IDAT".utf8), let pixels = try? Compression.zlibDecompress(chunks[index].body),
       let packed = try? Compression.zlibCompress(rawMutated(pixels)) {
        chunks[index].body = packed
    } else {
        chunks[index].body = rawMutated(chunks[index].body)
    }
    var out = Data(bytes.prefix(8))
    func append(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { out.append(contentsOf: $0) } }
    for chunk in chunks {
        append(UInt32(chunk.body.count))
        out.append(contentsOf: chunk.type)
        out.append(chunk.body)
        append(CRC32.checksum(Data(chunk.type) + chunk.body))
    }
    return out
}

// MARK: - XML

private let interestingValues = [
    "", "0", "1", "-1", "2", "255", "256", "32767", "65535", "65536", "1048576", "1048577", "16384", "16385", "2147483647",
    "2147483648", "-2147483648", "4294967295", "9223372036854775807", "-9223372036854775808", "18446744073709551616",
    "0.5", "1e308", "-1e308", "1e-320", "NaN", "INF", "true", "100%", "-100000%", "1E400", "A1", "XFD1048576", "A1:XFD1048576",
    "B2:A1", "#REF!", "$A:$A", "Sheet1!A1", "rId1", "../../x", "/", "auto", "none", "FFFFFF", "0x10", "\u{65E5}\u{672C}", "&#x202E;"
]

private struct Tag {
    var range: Range<Int>
    var isEnd: Bool
    var isEmpty: Bool
}

private func tags(of xml: [UInt8]) -> [Tag] {
    var found: [Tag] = []
    var at = 0
    while let start = xml[at...].firstIndex(of: UInt8(ascii: "<")), let last = xml[start...].firstIndex(of: UInt8(ascii: ">")) {
        at = last + 1
        guard last > start + 1, xml[start + 1] != UInt8(ascii: "?"), xml[start + 1] != UInt8(ascii: "!") else { continue }
        found.append(Tag(range: start..<at, isEnd: xml[start + 1] == UInt8(ascii: "/"), isEmpty: xml[last - 1] == UInt8(ascii: "/")))
    }
    return found
}

/// The bytes of the element that starts with this tag.
private func element(at index: Int, of tags: [Tag]) -> Range<Int> {
    var depth = 0
    for tag in tags[index...] {
        if tag.isEnd { depth -= 1 } else if !tag.isEmpty { depth += 1 }
        if depth <= 0 { return tags[index].range.lowerBound..<tag.range.upperBound }
    }
    return tags[index].range
}

private func mutatedXML(_ input: [UInt8], _ random: inout Random) -> Data? {
    var xml = input
    let tags = tags(of: xml)
    let starts = tags.indices.filter { !tags[$0].isEnd }
    guard starts.count > 1 else { return rawMutated(Data(xml)) }
    // Not the root element.
    let picked = element(at: starts[1 + random.below(starts.count - 1)], of: tags)
    let other = element(at: starts[1 + random.below(starts.count - 1)], of: tags)
    switch random.below(12) {
    case 0:
        xml.removeSubrange(picked)
    case 1:
        let copies = random.below(4) == 0 ? 2 + random.below(200) : 1
        guard picked.count * copies < 200_000 else { return nil }
        xml.insert(contentsOf: Array(repeatElement(xml[picked], count: copies).joined()), at: picked.upperBound)
    case 2:
        xml.insert(contentsOf: xml[other], at: picked.lowerBound)
    case 3:
        xml.replaceSubrange(picked, with: Array(xml[other]))
    case 4:
        // Inside another element, right after its start tag.
        let parent = tags[starts[random.below(starts.count)]]
        guard !parent.isEmpty else { return nil }
        xml.insert(contentsOf: xml[other], at: parent.range.upperBound)
    default:
        mutateValue(of: &xml, tags: tags, starts: starts, &random)
    }
    return Data(xml)
}

/// Changes one attribute value or one text.
private func mutateValue(of xml: inout [UInt8], tags: [Tag], starts: [Int], _ random: inout Random) {
    let index = starts[random.below(starts.count)]
    let tag = tags[index]
    let quotes = xml[tag.range].indices.filter { xml[$0] == UInt8(ascii: "\"") }
    var value: Range<Int>
    if quotes.count >= 2, random.below(4) > 0 {
        let pair = random.below(quotes.count / 2) * 2
        value = quotes[pair] + 1..<quotes[pair + 1]
    } else {
        let end = index + 1 < tags.count ? tags[index + 1].range.lowerBound : tag.range.upperBound
        value = tag.range.upperBound..<max(end, tag.range.upperBound)
    }
    let text = String(decoding: xml[value], as: UTF8.self)
    let new: String
    switch random.below(4) {
    case 0:
        xml.replaceSubrange(value, with: rawMutated(Data(xml[value])))
        return
    case 1 where Double(text) != nil:
        let number = Double(text) ?? 0
        let results = [-number, number + 1, number - 1, number * 1_000, number / 1_000, number * 1e12]
        let result = results[random.below(results.count)]
        new = result == result.rounded() && abs(result) < 1e18 ? String(Int(result)) : String(result)
    case 2:
        // The value of another attribute of the same part: identifiers, references and enumeration names.
        let source = tags[starts[random.below(starts.count)]].range
        let marks = xml[source].indices.filter { xml[$0] == UInt8(ascii: "\"") }
        guard marks.count >= 2 else { return }
        let pair = random.below(marks.count / 2) * 2
        new = String(decoding: xml[marks[pair] + 1..<marks[pair + 1]], as: UTF8.self)
    default:
        new = interestingValues[random.below(interestingValues.count)]
    }
    xml.replaceSubrange(value, with: Array(new.utf8))
}
