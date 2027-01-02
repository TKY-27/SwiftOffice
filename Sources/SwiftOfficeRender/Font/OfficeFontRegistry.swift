import Foundation
import SwiftOfficeCore

/// Fonts for pages, PDF files and pictures, in addition to those installed on the computer.
///
/// Register a font when the computer that draws the pages does not have it. The registration lasts until the process
/// ends and can be made from any thread.
public final class OfficeFontRegistry: @unchecked Sendable {
    package static let shared = OfficeFontRegistry()

    private let lock = NSLock()
    private var didDiscoverSystem = false
    private var customFaces: [(alias: String?, face: SFNTFontFace)] = []
    private var systemFontPaths: [URL] = []
    /// The names of these files as in `normalizeKey`.
    private var systemFontStems: [String] = []
    private var loadedSystemByPath: [String: [SFNTFontFace]] = [:]
    /// Faces by the name they were asked for. They depend on that name and the installed and registered fonts only, never on
    /// what else was loaded before: the same document has to look the same every time.
    private var facesByName: [String: [SFNTFontFace]] = [:]
    private var orderedFallbacks: [SFNTFontFace] = []
    private var didLoadFallbacks = false
    private var resolvedFonts: [FontRequest: SFNTFontFace?] = [:]
    private var textFonts: [TextFontRequest: OfficeTextFont] = [:]
    private var scriptFaces: [ShapingScript: [SFNTFontFace]] = [:]

    private struct FontRequest: Hashable {
        let family: String
        let bold: Bool
        let italic: Bool
    }

    /// The folders with the fonts of the system; `nil` for the usual ones.
    private let folders: [URL]?

    init(folders: [URL]? = nil) { self.folders = folders }

    /// Adds the fonts of a TrueType, OpenType or collection file (`.ttf`, `.otf`, `.ttc`). They take precedence over
    /// installed fonts with the same name. `familyAlias` is another name under which documents may ask for them.
    ///
    /// Gives `false` when the data has no readable font.
    @discardableResult
    public static func registerFontData(_ data: Data, familyAlias: String? = nil) -> Bool {
        shared.registerFontData(data, familyAlias: familyAlias)
    }

    @discardableResult
    package func registerFontData(_ data: Data, familyAlias: String? = nil) -> Bool {
        let parsed = SFNTFontFace.parseFaces(from: data, familyAlias: familyAlias)
        guard !parsed.isEmpty else { return false }

        lock.lock()
        defer { lock.unlock() }
        customFaces.insert(contentsOf: parsed.reversed().map { (familyAlias, $0) }, at: 0)
        facesByName.removeAll()
        resolvedFonts.removeAll()
        textFonts.removeAll()
        scriptFaces.removeAll()
        return true
    }

    /// Returns `true` for zero-width characters and unconsumed variation selectors that should never render `.notdef` tofu, and
    /// for soft hyphens: where a line ends with one, line breaking puts a real hyphen.
    package static func isZeroWidthIgnorable(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0x00AD, 0x200B...0x200D, 0x2060, 0xFEFF, 0xFE00...0xFE0F, 0xE0100...0xE01EF:
            return true
        default:
            return BidirectionalText.isControl(scalar)
        }
    }

    package static func isVariationSelector(_ scalar: UInt32) -> Bool {
        (0xFE00...0xFE0F).contains(scalar) || (0xE0100...0xE01EF).contains(scalar)
    }
}

// MARK: - Font and Glyph Resolution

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
        return Self.selectBestStyle(from: matches, family: key, bold: bold, italic: italic)
    }

    /// What programs have registered, in order.
    var registeredFaces: [SFNTFontFace] {
        lock.lock()
        defer { lock.unlock() }
        return customFaces.map(\.face)
    }

    /// Memoized because layout resolves a font per character and a miss scans every system font path.
    package func resolveFont(family: String?, bold: Bool, italic: Bool) -> SFNTFontFace? {
        lock.lock()
        defer { lock.unlock() }
        let request = FontRequest(family: family ?? "", bold: bold, italic: italic)
        if let known = resolvedFonts[request] { return known }
        let best = resolveFontLocked(family: family, bold: bold, italic: italic)
        // Family names come from untrusted documents, so keep the process-wide memo bounded.
        if resolvedFonts.count >= 1024 { resolvedFonts.removeAll(keepingCapacity: true) }
        resolvedFonts[request] = .some(best)
        return best
    }

    func textFont(_ request: TextFontRequest) -> OfficeTextFont {
        while true {
            lock.lock()
            if let known = textFonts[request] {
                lock.unlock()
                return known
            }
            // Registrations only append faces. Resolving a family takes the same lock, so create outside it.
            let generation = customFaces.count
            lock.unlock()
            let created = OfficeTextFont(request, registry: self)
            lock.lock()
            defer { lock.unlock() }
            guard generation == customFaces.count else { continue }
            if let known = textFonts[request] { return known }
            if textFonts.count >= 1024 { textFonts.removeAll(keepingCapacity: true) }
            textFonts[request] = created
            return created
        }
    }

    /// A font that carries the family name itself, never an alias or a fallback.
    func installedFont(family: String, bold: Bool, italic: Bool) -> SFNTFontFace? {
        lock.lock()
        defer { lock.unlock() }
        ensureDiscoveredLocked()
        let key = Self.normalizeKey(family)
        return Self.selectBestStyle(from: facesLocked(named: key), family: key, bold: bold, italic: italic)
    }

    private func resolveFontLocked(family: String?, bold: Bool, italic: Bool) -> SFNTFontFace? {
        ensureDiscoveredLocked()

        var candidates = [SFNTFontFace]()
        if let family, !family.isEmpty {
            let key = Self.normalizeKey(family)
            candidates = facesLocked(named: key)
            if candidates.isEmpty {
                candidates = Self.fallbackFamilyKeys(for: key).lazy.map(facesLocked).first { !$0.isEmpty } ?? []
            }
        }

        if candidates.isEmpty {
            ensureFallbackPoolLocked()
            candidates = customFaces.map(\.face) + orderedFallbacks
        }
        return Self.selectBestStyle(from: candidates, family: Self.normalizeKey(family ?? ""), bold: bold, italic: italic)
    }

    package func resolveGlyph(
        primary: SFNTFontFace?,
        scalar: UInt32,
        bold: Bool,
        italic: Bool,
        forEmbedding: Bool = false
    ) -> ResolvedGlyph? {
        func isUsable(_ face: SFNTFontFace) -> Bool { !forEmbedding || face.allowsEmbedding }
        if let primary, isUsable(primary), let gid = primary.glyphID(for: scalar) {
            return ResolvedGlyph(font: primary, glyphID: gid, fontKey: Self.faceIdentityKey(primary))
        }

        lock.lock()
        ensureDiscoveredLocked()
        for entry in customFaces where isUsable(entry.face) {
            if let gid = entry.face.glyphID(for: scalar) {
                let res = ResolvedGlyph(font: entry.face, glyphID: gid, fontKey: Self.faceIdentityKey(entry.face))
                lock.unlock()
                return res
            }
        }
        ensureFallbackPoolLocked()
        let pool = orderedFallbacks
        lock.unlock()

        // Prefer style-matching fallback first, then any fallback containing `scalar`.
        for pass in 0..<2 {
            for face in pool where isUsable(face) {
                if pass == 0 && (face.isBoldFace != bold || face.isItalicFace != italic) {
                    continue
                }
                if let gid = face.glyphID(for: scalar) {
                    return ResolvedGlyph(font: face, glyphID: gid, fontKey: Self.faceIdentityKey(face))
                }
            }
        }
        guard let sign = Unicode.Scalar(scalar) else { return nil }
        for (family, _) in SymbolFont.fonts(with: sign) {
            if let face = installedFont(family: family, bold: false, italic: false), isUsable(face), let gid = face.glyphID(for: scalar) {
                return ResolvedGlyph(font: face, glyphID: gid, fontKey: Self.faceIdentityKey(face))
            }
        }
        return SymbolFont.lookalike(sign).flatMap {
            resolveGlyph(primary: primary, scalar: $0.value, bold: bold, italic: italic, forEmbedding: forEmbedding)
        }
    }

    /// Fonts that may have the letters of `script`, the most fitting first: the one asked for, then those with layout
    /// tables for the script, then all others that have its letters.
    func faces(for script: ShapingScript, family: String, bold: Bool, italic: Bool, usesSystemFonts: Bool) -> [SFNTFontFace] {
        var result: [SFNTFontFace] = []
        func add(_ face: SFNTFontFace?) {
            guard let face, face.allowsEmbedding, !result.contains(where: { $0 === face }) else { return }
            result.append(face)
        }
        // Slanted faces often lack the letters that their upright ones have.
        let styles = [(bold, italic), (bold, false), (false, false)]
        for style in styles { add(resolveCustomFont(family: family, bold: style.0, italic: style.1)) }
        guard usesSystemFonts else { return result }
        for style in styles { add(resolveFont(family: family, bold: style.0, italic: style.1)) }
        let isSerif = LatinFontFamily(family).genericName == "serif"
        for family in script.usualFamilies(isSerif: isSerif) {
            for style in styles { add(installedFont(family: family, bold: style.0, italic: style.1)) }
        }
        let fallbacks = fallbackFaces(for: script)
        for style in styles {
            for face in fallbacks where face.isBoldFace == style.0 && face.isItalicFace == style.1 { add(face) }
        }
        fallbacks.forEach(add)
        return result
    }

    private func fallbackFaces(for script: ShapingScript) -> [SFNTFontFace] {
        lock.lock()
        defer { lock.unlock() }
        if let known = scriptFaces[script] { return known }
        ensureDiscoveredLocked()
        ensureFallbackPoolLocked()
        var pool = customFaces.map(\.face) + orderedFallbacks
        for name in script.fontNames {
            let urls = systemFontPaths.filter { Self.normalizeKey($0.deletingPathExtension().lastPathComponent).contains(name) }
            for url in urls.prefix(4) { pool += loadFontFileLocked(url).prefix(8) }
        }
        func hasTables(_ face: SFNTFontFace) -> Bool { face.layoutCache.hasScript(script, in: face) }
        let faces = pool.filter(hasTables) + pool.filter { !hasTables($0) }
        scriptFaces[script] = faces
        return faces
    }

    package func resolveUVSGlyph(
        primary: SFNTFontFace?,
        baseScalar: UInt32,
        variationSelector: UInt32,
        bold: Bool,
        italic: Bool,
        forEmbedding: Bool = false
    ) -> ResolvedGlyph? {
        func isUsable(_ face: SFNTFontFace) -> Bool { !forEmbedding || face.allowsEmbedding }
        if let primary, isUsable(primary), let gid = primary.glyphID(for: baseScalar, variationSelector: variationSelector) {
            return ResolvedGlyph(font: primary, glyphID: gid, fontKey: Self.faceIdentityKey(primary))
        }

        lock.lock()
        ensureDiscoveredLocked()
        for entry in customFaces where isUsable(entry.face) {
            if let gid = entry.face.glyphID(for: baseScalar, variationSelector: variationSelector) {
                let res = ResolvedGlyph(font: entry.face, glyphID: gid, fontKey: Self.faceIdentityKey(entry.face))
                lock.unlock()
                return res
            }
        }
        ensureFallbackPoolLocked()
        let pool = orderedFallbacks
        lock.unlock()

        for face in pool where isUsable(face) {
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

// MARK: - System Font Discovery and Indexing

extension OfficeFontRegistry {
    private static let supportedExtensions: Set<String> = ["ttf", "ttc", "otf", "otc"]

    private static let preferredFallbackPatterns: [String] = [
        "helvetica", "arial", "liberationsans", "dejavusans", "notosans-", "notosansregular",
        "segoeui", "calibri", "hiragino", "ヒラギノ角ゴシック", "notosanscjk", "notosansjp",
        "yugothic", "meiryo", "pingfang", "applesdgothic", "malgun", "arialuni"
    ]

    static func faceIdentityKey(_ face: SFNTFontFace) -> String {
        // Registrations of the same bytes under different family aliases are distinct PDF resources.
        "\(face.identityKey):\(face.familyName)"
    }

    fileprivate static func normalizeKey(_ name: String) -> String {
        let scalars = name.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars.filter {
            $0.value > 0x20 && $0 != "-" && $0 != "_"
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Faces such as Arial Black share the typographic family "Arial" with others, but are the regular face of a family of
    /// their own.
    fileprivate static func selectBestStyle(
        from faces: [SFNTFontFace], family: String, bold: Bool, italic: Bool
    ) -> SFNTFontFace? {
        guard !faces.isEmpty else { return nil }
        var (bestFace, bestScore): (SFNTFontFace?, Int) = (nil, Int.min)
        for face in faces {
            var score = 0
            score += (face.isBoldFace == bold) ? 10 : -5
            score += (face.isItalicFace == italic) ? 8 : -4
            if faces.count > 1, face.styleFamilyNames.contains(where: { normalizeKey($0) == family }) { score += 30 }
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
            "helvetica", "arial", "helveticaneue", "segoeui", "liberationsans",
            "dejavusans", "notosans", "notosanscjkjp", "hiraginosans"
        ]
    }

    private static func has(_ face: SFNTFontFace, name key: String, alias: String? = nil) -> Bool {
        let names = [face.familyName, face.typographicFamilyName, face.fullName, face.postScriptName, alias ?? ""] + face.localizedNames
        return names.contains { normalizeKey($0) == key }
    }

    /// Registered and installed faces with a name.
    private func facesLocked(named key: String) -> [SFNTFontFace] {
        guard !key.isEmpty else { return [] }
        if let known = facesByName[key] { return known }
        func installed(in files: [URL]) -> [SFNTFontFace] {
            files.flatMap(loadFontFileLocked).filter { Self.has($0, name: key) }
        }
        var found = installed(in: filesLocked(for: key))
        if found.isEmpty {
            // Names such as "Arial Gras" stand only inside a file of the family, here "Arial Bold".
            let stems = systemFontStems.filter { $0.count >= 4 && key.hasPrefix($0) }
            if let family = stems.max(by: { ($0.count, $0) < ($1.count, $1) }) { found = installed(in: filesLocked(for: family)) }
        }
        let faces = customFaces.filter { Self.has($0.face, name: key, alias: $0.alias) }.map(\.face) + found
        // Names come from untrusted documents.
        if facesByName.count >= 4_096 { facesByName.removeAll() }
        facesByName[key] = faces
        return faces
    }

    fileprivate func ensureDiscoveredLocked() {
        guard !didDiscoverSystem else { return }
        didDiscoverSystem = true

        #if !os(WASI)
        let fm = FileManager.default
        defer { systemFontStems = systemFontPaths.map { Self.normalizeKey($0.deletingPathExtension().lastPathComponent) } }
        var seenPaths = Set<String>()
        if let folders {
            for folder in folders { collectFontFiles(in: folder, fm: fm, depth: 0, seen: &seenPaths, into: &systemFontPaths) }
            return
        }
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
        // The system gives the files in any order.
        for item in items.sorted(by: { $0.path < $1.path }) {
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

    /// The files whose name suggests a family.
    private func filesLocked(for key: String) -> [URL] {
        let patterns = Self.stemAliasPatterns(for: key)
        let fitting = systemFontStems.indices.lazy.filter { index in
            let stem = self.systemFontStems[index]
            return patterns.contains { stem.contains($0) || $0.contains(stem) }
        }
        return fitting.prefix(24).map { systemFontPaths[$0] }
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
