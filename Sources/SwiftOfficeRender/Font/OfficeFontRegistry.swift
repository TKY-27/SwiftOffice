import Foundation
import SwiftOfficeCore

/// Thread-safe cross-platform font discovery and in-memory SFNT/OpenType CFF registration engine.
///
/// Shared by both `SoftwareCanvas` (scanline rasterizer) and `PortablePDFWriter` (`PDFDrawing`).
public final class OfficeFontRegistry: @unchecked Sendable {
    public static let shared = OfficeFontRegistry()

    private struct FontEntry {
        let id: Int
        let path: URL?
        let customFaces: [SFNTFontFace]
        let normalizedKeys: [String]
    }

    private let lock = NSLock()
    private var didDiscoverSystem = false
    private var nextFontID = 1
    private var customFaces: [(id: Int, alias: String?, face: SFNTFontFace)] = []
    private var systemFontPaths: [URL] = []
    private var loadedSystemByPath: [String: [SFNTFontFace]] = [:]
    private var familyIndex: [String: [SFNTFontFace]] = [:]
    private var orderedFallbacks: [SFNTFontFace] = []
    private var didLoadFallbacks = false

    private init() {}

    /// Registers an in-memory `.ttf`, `.otf`, `.ttc`, or `.otc` font container for deterministic rendering & PDF embedding.
    @discardableResult
    public static func registerFontData(_ data: Data, familyAlias: String? = nil) -> Bool {
        shared.registerFontData(data, familyAlias: familyAlias)
    }

    @discardableResult
    public func registerFontData(_ data: Data, familyAlias: String? = nil) -> Bool {
        let parsed = SFNTFontFace.parseFaces(from: data, familyAlias: familyAlias)
        guard !parsed.isEmpty else { return false }

        lock.lock()
        defer { lock.unlock() }
        for face in parsed {
            let id = nextFontID
            nextFontID += 1
            customFaces.insert((id: id, alias: familyAlias, face: face), at: 0)
            indexFaceLocked(face, extraAlias: familyAlias, prepend: true)
        }
        return true
    }

    /// Returns `true` for zero-width characters and unconsumed variation selectors that should never render `.notdef` tofu.
    public static func isZeroWidthIgnorable(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0x200B...0x200D, 0x2060, 0xFEFF, 0xFE00...0xFE0F, 0xE0100...0xE01EF:
            return true
        default:
            return false
        }
    }

    public static func isVariationSelector(_ scalar: UInt32) -> Bool {
        (0xFE00...0xFE0F).contains(scalar) || (0xE0100...0xE01EF).contains(scalar)
    }
}

// MARK: - Font & Glyph Resolution

extension OfficeFontRegistry {
    package struct ResolvedGlyph: Sendable {
        package let font: SFNTFontFace
        package let glyphID: UInt16
        package let fontKey: String
    }

    package enum ShapedScalarToken: Sendable {
        case newline
        case tab
        case resolved(scalar: UInt32, glyph: ResolvedGlyph)
        case fallbackScalar(UInt32)
    }

    /// Resolves an explicitly registered in-memory custom font matching `family` (case/punctuation-insensitive).
    package func resolveCustomFont(family: String?, bold: Bool, italic: Bool) -> SFNTFontFace? {
        guard let family, !family.isEmpty else { return nil }
        let key = Self.normalizeKey(family)
        guard !key.isEmpty else { return nil }
        lock.lock()
        let matches = customFaces.compactMap { entry -> SFNTFontFace? in
            if let alias = entry.alias, Self.normalizeKey(alias) == key { return entry.face }
            if Self.normalizeKey(entry.face.familyName) == key
                || Self.normalizeKey(entry.face.typographicFamilyName) == key
                || Self.normalizeKey(entry.face.postScriptName) == key
                || entry.face.localizedNames.contains(where: { Self.normalizeKey($0) == key }) {
                return entry.face
            }
            return nil
        }
        lock.unlock()
        guard !matches.isEmpty else { return nil }
        return Self.selectBestStyle(from: matches, bold: bold, italic: italic)
    }

    package func resolveFont(family: String?, bold: Bool, italic: Bool) -> SFNTFontFace? {
        lock.lock()
        ensureDiscoveredLocked()

        var candidates = [SFNTFontFace]()
        if let family, !family.isEmpty {
            let key = Self.normalizeKey(family)
            if let direct = familyIndex[key], !direct.isEmpty {
                candidates.append(contentsOf: direct)
            } else {
                loadMatchingSystemFontPathsLocked(matchingKey: key)
                if let loaded = familyIndex[key], !loaded.isEmpty {
                    candidates.append(contentsOf: loaded)
                }
            }
            if candidates.isEmpty {
                for aliasKey in Self.fallbackFamilyKeys(for: key) {
                    loadMatchingSystemFontPathsLocked(matchingKey: aliasKey)
                    if let hit = familyIndex[aliasKey], !hit.isEmpty {
                        candidates.append(contentsOf: hit)
                        break
                    }
                }
            }
        }

        if candidates.isEmpty {
            ensureFallbackPoolLocked()
            candidates = customFaces.map(\.face) + orderedFallbacks
        }
        let best = Self.selectBestStyle(from: candidates, bold: bold, italic: italic)
        lock.unlock()
        return best
    }

    package func resolveGlyph(
        primary: SFNTFontFace?,
        scalar: UInt32,
        bold: Bool,
        italic: Bool
    ) -> ResolvedGlyph? {
        if let primary, let gid = primary.glyphID(for: scalar) {
            return ResolvedGlyph(font: primary, glyphID: gid, fontKey: Self.faceIdentityKey(primary))
        }

        lock.lock()
        ensureDiscoveredLocked()
        for entry in customFaces {
            if let gid = entry.face.glyphID(for: scalar) {
                let res = ResolvedGlyph(font: entry.face, glyphID: gid, fontKey: "custom-\(entry.id)")
                lock.unlock()
                return res
            }
        }
        ensureFallbackPoolLocked()
        let pool = orderedFallbacks
        lock.unlock()

        // Prefer style-matching fallback first, then any fallback containing `scalar`.
        for pass in 0..<2 {
            for face in pool {
                if pass == 0 && (face.isBoldFace != bold || face.isItalicFace != italic) {
                    continue
                }
                if let gid = face.glyphID(for: scalar) {
                    return ResolvedGlyph(font: face, glyphID: gid, fontKey: Self.faceIdentityKey(face))
                }
            }
        }
        return nil
    }

    package func resolveUVSGlyph(
        primary: SFNTFontFace?,
        baseScalar: UInt32,
        variationSelector: UInt32,
        bold: Bool,
        italic: Bool
    ) -> ResolvedGlyph? {
        if let primary, let gid = primary.glyphID(for: baseScalar, variationSelector: variationSelector) {
            return ResolvedGlyph(font: primary, glyphID: gid, fontKey: Self.faceIdentityKey(primary))
        }

        lock.lock()
        ensureDiscoveredLocked()
        for entry in customFaces {
            if let gid = entry.face.glyphID(for: baseScalar, variationSelector: variationSelector) {
                let res = ResolvedGlyph(font: entry.face, glyphID: gid, fontKey: "custom-\(entry.id)")
                lock.unlock()
                return res
            }
        }
        ensureFallbackPoolLocked()
        let pool = orderedFallbacks
        lock.unlock()

        for face in pool {
            if let gid = face.glyphID(for: baseScalar, variationSelector: variationSelector) {
                return ResolvedGlyph(font: face, glyphID: gid, fontKey: Self.faceIdentityKey(face))
            }
        }
        return nil
    }

    /// Normalizes `text` to Unicode NFC, resolves UVS sequences (`cmap` format 14), and skips zero-width characters.
    package func shapeText(
        _ text: String,
        primary: SFNTFontFace?,
        bold: Bool,
        italic: Bool
    ) -> [ShapedScalarToken] {
        guard !text.isEmpty else { return [] }
        let nfc = text.precomposedStringWithCanonicalMapping
        let scalars = Array(nfc.unicodeScalars)
        var out = [ShapedScalarToken]()
        out.reserveCapacity(scalars.count)

        var idx = 0
        while idx < scalars.count {
            let val = scalars[idx].value
            if val == 0x0A {
                out.append(.newline)
                idx += 1
                continue
            }
            if val == 0x0D {
                idx += 1
                continue
            }
            if val == 0x09 {
                out.append(.tab)
                idx += 1
                continue
            }
            if Self.isZeroWidthIgnorable(val) {
                idx += 1
                continue
            }

            if idx + 1 < scalars.count {
                let nextVal = scalars[idx + 1].value
                if Self.isVariationSelector(nextVal),
                   let uvsHit = resolveUVSGlyph(
                       primary: primary,
                       baseScalar: val,
                       variationSelector: nextVal,
                       bold: bold,
                       italic: italic
                   ) {
                    out.append(.resolved(scalar: val, glyph: uvsHit))
                    idx += 2
                    continue
                }
            }

            if let hit = resolveGlyph(primary: primary, scalar: val, bold: bold, italic: italic) {
                out.append(.resolved(scalar: val, glyph: hit))
            } else {
                out.append(.fallbackScalar(val))
            }
            idx += 1
        }
        return out
    }
}

// MARK: - Cross-Platform System Font Discovery & Indexing

extension OfficeFontRegistry {
    private static let supportedExtensions: Set<String> = ["ttf", "ttc", "otf", "otc"]

    private static let preferredFallbackPatterns: [String] = [
        "helvetica", "arial", "liberationsans", "dejavusans", "notosans-", "notosansregular",
        "segoeui", "calibri", "hiragino", "ヒラギノ角ゴシック", "notosanscjk", "notosansjp",
        "yugothic", "meiryo", "pingfang", "applesdgothic", "malgun", "arialuni"
    ]

    fileprivate static func faceIdentityKey(_ face: SFNTFontFace) -> String {
        "\(face.postScriptName)|\(face.isBoldFace ? 1 : 0)|\(face.isItalicFace ? 1 : 0)|\(face.numGlyphs)"
    }

    fileprivate static func normalizeKey(_ name: String) -> String {
        let scalars = name.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars.filter {
            $0.value > 0x20 && $0 != "-" && $0 != "_"
        }
        return String(String.UnicodeScalarView(scalars))
    }

    fileprivate static func selectBestStyle(from faces: [SFNTFontFace], bold: Bool, italic: Bool) -> SFNTFontFace? {
        guard !faces.isEmpty else { return nil }
        var (bestFace, bestScore): (SFNTFontFace?, Int) = (nil, Int.min)
        for face in faces {
            var score = 0
            score += (face.isBoldFace == bold) ? 10 : -5
            score += (face.isItalicFace == italic) ? 8 : -4
            if !bold && !italic && face.subfamilyName.lowercased() == "regular" { score += 3 }
            if score > bestScore {
                bestScore = score
                bestFace = face
            }
        }
        return bestFace
    }

    fileprivate static func fallbackFamilyKeys(for key: String) -> [String] {
        if key.contains("mincho") || key.contains("serif") || key.contains("times") || key.contains("georgia") {
            return ["timesnewroman", "times", "liberationserif", "dejavuserif", "notoserifcjkjp", "hiraginominchopron"]
        }
        if key.contains("mono") || key.contains("consolas") || key.contains("courier") || key.contains("menlo") {
            return ["menlo", "consolas", "couriernew", "liberationmono", "dejavusansmono", "notosansmono"]
        }
        return [
            "helveticaneue", "helvetica", "arial", "segoeui", "liberationsans",
            "dejavusans", "notosans", "notosanscjkjp", "hiraginosans"
        ]
    }

    fileprivate func indexFaceLocked(_ face: SFNTFontFace, extraAlias: String?, prepend: Bool) {
        var keys = Set<String>()
        keys.insert(Self.normalizeKey(face.familyName))
        keys.insert(Self.normalizeKey(face.typographicFamilyName))
        keys.insert(Self.normalizeKey(face.fullName))
        keys.insert(Self.normalizeKey(face.postScriptName))
        for loc in face.localizedNames {
            keys.insert(Self.normalizeKey(loc))
        }
        if let extraAlias, !extraAlias.isEmpty {
            keys.insert(Self.normalizeKey(extraAlias))
        }
        for key in keys where !key.isEmpty {
            if prepend {
                familyIndex[key, default: []].insert(face, at: 0)
            } else {
                familyIndex[key, default: []].append(face)
            }
        }
    }

    fileprivate func ensureDiscoveredLocked() {
        guard !didDiscoverSystem else { return }
        didDiscoverSystem = true

        #if !os(WASI)
        let fm = FileManager.default
        var roots = [URL]()
        let env = ProcessInfo.processInfo.environment

        #if os(macOS)
        roots.append(URL(fileURLWithPath: "/System/Library/Fonts", isDirectory: true))
        roots.append(URL(fileURLWithPath: "/System/Library/Fonts/Supplemental", isDirectory: true))
        roots.append(URL(fileURLWithPath: "/Library/Fonts", isDirectory: true))
        if let home = env["HOME"], !home.isEmpty {
            roots.append(URL(fileURLWithPath: "\(home)/Library/Fonts", isDirectory: true))
        }
        #elseif os(Windows)
        let winDir = env["WINDIR"] ?? "C:\\Windows"
        roots.append(URL(fileURLWithPath: "\(winDir)\\Fonts", isDirectory: true))
        if let localApp = env["LOCALAPPDATA"], !localApp.isEmpty {
            roots.append(URL(fileURLWithPath: "\(localApp)\\Microsoft\\Windows\\Fonts", isDirectory: true))
        }
        #else
        roots.append(URL(fileURLWithPath: "/usr/share/fonts", isDirectory: true))
        roots.append(URL(fileURLWithPath: "/usr/local/share/fonts", isDirectory: true))
        if let home = env["HOME"], !home.isEmpty {
            roots.append(URL(fileURLWithPath: "\(home)/.local/share/fonts", isDirectory: true))
            roots.append(URL(fileURLWithPath: "\(home)/.fonts", isDirectory: true))
        }
        #endif

        var seenPaths = Set<String>()
        for root in roots {
            collectFontFiles(in: root, fm: fm, depth: 0, seen: &seenPaths, into: &systemFontPaths)
        }
        #endif
    }

    #if !os(WASI)
    private func collectFontFiles(
        in dir: URL,
        fm: FileManager,
        depth: Int,
        seen: inout Set<String>,
        into out: inout [URL]
    ) {
        guard depth <= 5, out.count < 8_192,
              let items = try? fm.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return
        }
        for item in items {
            if out.count >= 8_192 { break }
            let ext = item.pathExtension.lowercased()
            if Self.supportedExtensions.contains(ext) {
                let p = item.path
                if seen.insert(p).inserted { out.append(item) }
            } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                collectFontFiles(in: item, fm: fm, depth: depth + 1, seen: &seen, into: &out)
            }
        }
    }
    #endif

    fileprivate func loadFontFileLocked(_ url: URL) -> [SFNTFontFace] {
        let key = url.path
        if let cached = loadedSystemByPath[key] { return cached }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: key),
              let fileSize = attrs[.size] as? NSNumber,
              fileSize.intValue > 16,
              fileSize.intValue <= 64_000_000,
              let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
            loadedSystemByPath[key] = []
            return []
        }
        let faces = SFNTFontFace.parseFaces(from: data)
        loadedSystemByPath[key] = faces
        for face in faces {
            indexFaceLocked(face, extraAlias: nil, prepend: false)
        }
        return faces
    }

    private static func stemAliasPatterns(for key: String) -> [String] {
        var out = [key]
        if key.contains("hiragino") || key.contains("ヒラギノ") {
            out += ["hiragino", "ヒラギノ"]
        }
        if key.contains("yugothic") || key.contains("游ゴシック") {
            out += ["yugoth", "游ゴシック"]
        }
        if key.contains("yumincho") || key.contains("游明朝") {
            out += ["yumin", "游明朝"]
        }
        if key.contains("pingfang") || key.contains("苹方") {
            out += ["pingfang", "苹方"]
        }
        if key.contains("applesdgothic") {
            out.append("applesdgothic")
        }
        if key.contains("arialunicode") {
            out.append("arialunicode")
        }
        return out
    }

    fileprivate func loadMatchingSystemFontPathsLocked(matchingKey: String) {
        guard !matchingKey.isEmpty else { return }
        let patterns = Self.stemAliasPatterns(for: matchingKey)
        var loadedCount = 0
        for url in systemFontPaths {
            let stem = Self.normalizeKey(url.deletingPathExtension().lastPathComponent)
            if patterns.contains(where: { stem.contains($0) || $0.contains(stem) }) {
                _ = loadFontFileLocked(url)
                loadedCount += 1
                if loadedCount >= 24 { break }
            }
        }
    }

    fileprivate func ensureFallbackPoolLocked() {
        guard !didLoadFallbacks else { return }
        didLoadFallbacks = true

        var matchedURLs = [URL]()
        for pattern in Self.preferredFallbackPatterns {
            let normPattern = Self.normalizeKey(pattern)
            var patCount = 0
            for url in systemFontPaths {
                let stem = Self.normalizeKey(url.deletingPathExtension().lastPathComponent)
                if stem.contains(normPattern) && !matchedURLs.contains(url) {
                    matchedURLs.append(url)
                    patCount += 1
                    if patCount >= 2 { break }
                }
            }
        }
        if matchedURLs.count < 8 {
            for url in systemFontPaths where !matchedURLs.contains(url) {
                matchedURLs.append(url)
                if matchedURLs.count >= 12 { break }
            }
        }

        for url in matchedURLs {
            let faces = loadFontFileLocked(url)
            for face in faces.prefix(4) where orderedFallbacks.count < 128 {
                orderedFallbacks.append(face)
            }
        }
    }
}
