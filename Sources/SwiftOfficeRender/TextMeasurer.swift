import Foundation
#if canImport(WASILibc)
import WASILibc
#elseif canImport(ucrt)
import ucrt
#endif
import SwiftOfficeCore
#if canImport(CoreText)
import CoreGraphics
import CoreText
#endif

package struct TextLayoutMetrics: Sendable, Hashable {
    package var lineCount: Int
    package var requiredHeight: Length
    package var widestLine: Length
    package var recommendedFontScalePercent: Int

    package init(
        lineCount: Int,
        requiredHeight: Length,
        widestLine: Length,
        recommendedFontScalePercent: Int
    ) {
        self.lineCount = max(0, lineCount)
        self.requiredHeight = max(.zero, requiredHeight)
        self.widestLine = max(.zero, widestLine)
        self.recommendedFontScalePercent = min(max(recommendedFontScalePercent, 25), 100)
    }
}

package protocol TextMeasuring: Sendable {
    func measure(_ body: TextBody, availableWidth: Length, defaultFontSize: Double) -> TextLayoutMetrics
}

package protocol ScaledTextMeasuring: TextMeasuring {
    func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double,
        fontScale: Double
    ) -> TextLayoutMetrics
}

extension TextMeasuring {
    /// Measures `body` against both horizontal and vertical constraints, computing a `25...100`
    /// shrink-to-fit `recommendedFontScalePercent` when the text overflows `availableSize`.
    package func measure(
        _ body: TextBody,
        in availableSize: OfficeSize,
        defaultFontSize: Double = 18.0
    ) -> TextLayoutMetrics {
        var base = measure(body, availableWidth: availableSize.width, defaultFontSize: defaultFontSize)
        guard availableSize.height > .zero, base.requiredHeight > availableSize.height else {
            return base
        }

        let scaledMeasurer = self as? any ScaledTextMeasuring
        var low = 25
        var high = base.recommendedFontScalePercent
        var best = 25
        while low <= high {
            let mid = (low + high) / 2
            let factor = Double(mid) / 100.0
            let trial: TextLayoutMetrics
            if let scaledMeasurer {
                trial = scaledMeasurer.measure(
                    body,
                    availableWidth: availableSize.width,
                    defaultFontSize: defaultFontSize,
                    fontScale: factor
                )
            } else {
                let scaled = Self.scaledBody(body, factor: factor, defaultFontSize: defaultFontSize)
                trial = measure(
                    scaled,
                    availableWidth: availableSize.width,
                    defaultFontSize: defaultFontSize * factor
                )
            }
            if trial.requiredHeight <= availableSize.height && trial.recommendedFontScalePercent == 100 {
                best = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        base.recommendedFontScalePercent = min(base.recommendedFontScalePercent, best)
        return base
    }

    private static func scaledBody(_ body: TextBody, factor: Double, defaultFontSize: Double) -> TextBody {
        var copy = body
        copy.paragraphs = body.paragraphs.map { paragraph in
            var p = paragraph
            p.style.spacingBefore = p.style.spacingBefore.map { $0 * factor }
            p.style.spacingAfter = p.style.spacingAfter.map { $0 * factor }
            if var endStyle = p.endParagraphStyle {
                endStyle.fontSize = (endStyle.fontSize ?? defaultFontSize) * factor
                p.endParagraphStyle = endStyle
            }
            p.runs = p.runs.map { run in
                var r = run
                r.style.fontSize = (r.style.fontSize ?? defaultFontSize) * factor
                r.style.characterSpacing = r.style.characterSpacing.map { $0 * factor }
                return r
            }
            return p
        }
        return copy
    }
}

package enum DefaultTextMeasurer {
    package static var shared: any TextMeasuring {
        #if canImport(CoreText)
        return CoreTextMeasurer()
        #else
        return HeuristicTextMeasurer()
        #endif
    }
}

// MARK: - Heuristic Measurer

package struct HeuristicTextMeasurer: ScaledTextMeasuring, Sendable {
    private static let defaultLineSpacing = 1.2
    private static let indentStepPoints = 24.0

    package init() {}

    package func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double = 18.0
    ) -> TextLayoutMetrics {
        measure(body, availableWidth: availableWidth, defaultFontSize: defaultFontSize, fontScale: 1.0)
    }

    package func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double,
        fontScale: Double
    ) -> TextLayoutMetrics {
        let scale = (fontScale.isFinite && fontScale > 0) ? fontScale : 1.0
        let baseFontSize = ((defaultFontSize.isFinite && defaultFontSize > 0) ? defaultFontSize : 18.0) * scale
        let isVertical = body.direction == .eastAsianVertical

        let flowPadding = isVertical
            ? (body.insets.top + body.insets.bottom)
            : (body.insets.leading + body.insets.trailing)
        let stackPadding = isVertical
            ? (body.insets.leading + body.insets.trailing)
            : (body.insets.top + body.insets.bottom)

        let colCount = max(1, body.columnCount)
        let totalColumnGap = body.columnSpacing * (colCount - 1)
        let interiorFlowLength = max(.zero, availableWidth - flowPadding)
        let singleColumnLimitPoints = max(0.0, (interiorFlowLength - totalColumnGap).points / Double(colCount))

        var allLineHeights: [Double] = []
        var maxSingleColumnLinePoints = 0.0
        var totalLineCount = 0
        let wrapsWithConstraint = body.wrapsText && availableWidth > .zero

        for paragraph in body.paragraphs {
            let measured = Self.measureParagraph(
                paragraph: paragraph,
                baseFontSize: baseFontSize,
                scale: scale,
                singleColumnLimitPoints: singleColumnLimitPoints,
                wrapsWithConstraint: wrapsWithConstraint,
                isVertical: isVertical
            )
            allLineHeights.append(contentsOf: measured.heights)
            totalLineCount += measured.heights.count
            if measured.maxAdvance > maxSingleColumnLinePoints {
                maxSingleColumnLinePoints = measured.maxAdvance
            }
        }

        let stackedPoints = Self.distributeAcrossColumns(lineHeights: allLineHeights, columns: colCount)
        let activeColumns = min(colCount, max(1, totalLineCount))
        let multiColumnFlowPoints: Double
        if activeColumns <= 1 || singleColumnLimitPoints <= 0 {
            multiColumnFlowPoints = maxSingleColumnLinePoints
        } else {
            multiColumnFlowPoints = Double(activeColumns - 1) * (singleColumnLimitPoints + body.columnSpacing.points)
                + min(singleColumnLimitPoints, maxSingleColumnLinePoints)
        }

        let recommendedScale = Self.computeRecommendedScale(
            body: body,
            maxLinePoints: maxSingleColumnLinePoints,
            limitPoints: singleColumnLimitPoints,
            hasWidthConstraint: availableWidth > .zero,
            appliedFontScale: scale
        )

        if isVertical {
            return TextLayoutMetrics(
                lineCount: totalLineCount,
                requiredHeight: Length.pt(maxSingleColumnLinePoints) + flowPadding,
                widestLine: Length.pt(stackedPoints) + stackPadding,
                recommendedFontScalePercent: recommendedScale
            )
        }
        return TextLayoutMetrics(
            lineCount: totalLineCount,
            requiredHeight: Length.pt(stackedPoints) + stackPadding,
            widestLine: Length.pt(multiColumnFlowPoints),
            recommendedFontScalePercent: recommendedScale
        )
    }

    private static func measureParagraph(
        paragraph: TextParagraph,
        baseFontSize: Double,
        scale: Double,
        singleColumnLimitPoints: Double,
        wrapsWithConstraint: Bool,
        isVertical: Bool
    ) -> (heights: [Double], maxAdvance: Double) {
        let lineSpacing = max(0.5, paragraph.style.lineSpacingMultiple ?? defaultLineSpacing)
        let spaceBefore = max(0.0, (paragraph.style.spacingBefore ?? 0.0) * scale)
        let spaceAfter = max(0.0, (paragraph.style.spacingAfter ?? 0.0) * scale)
        let paragraphDefaultSize = dominantFontSize(in: paragraph, fallback: baseFontSize, fontScale: scale)

        let indentPoints = Double(paragraph.style.indentLevel) * indentStepPoints
        let bulletPrefixPoints: Double = switch paragraph.style.bullet {
        case .character, .numbered:
            paragraph.plainText.isEmpty ? 0.0 : paragraphDefaultSize * 1.1
        case .inherited, .none:
            0.0
        }

        let effectiveLimitPoints = wrapsWithConstraint
            ? max(1.0, singleColumnLimitPoints - indentPoints - bulletPrefixPoints)
            : .greatestFiniteMagnitude

        let hardSegments = splitOnHardLineBreaks(
            paragraph: paragraph,
            defaultFontSize: paragraphDefaultSize,
            fontScale: scale
        )
        var lineHeights: [Double] = []
        var maxAdvance = 0.0

        for (segIdx, segment) in hardSegments.enumerated() {
            let wrappedLines = wrapSegment(segment, limitPoints: effectiveLimitPoints, isVertical: isVertical)
            for (lineIdx, line) in wrappedLines.enumerated() {
                let isFirst = (segIdx == 0 && lineIdx == 0)
                let isLast = (segIdx == hardSegments.count - 1 && lineIdx == wrappedLines.count - 1)
                let fullAdvance = indentPoints + (isFirst ? bulletPrefixPoints : 0.0) + line.widthPoints
                if fullAdvance > maxAdvance {
                    maxAdvance = fullAdvance
                }
                var stackPts = line.maxFontSize * lineSpacing
                if isFirst { stackPts += spaceBefore }
                if isLast { stackPts += spaceAfter }
                lineHeights.append(stackPts)
            }
        }
        return (lineHeights, maxAdvance)
    }
}

// MARK: - CoreText Font Cache and Measurer (Apple Platforms)

#if canImport(CoreText)
package enum CoreTextFontCache {
    package struct ResolvedCTFont: @unchecked Sendable {
        package let font: CTFont
        package let syntheticBold: Bool
    }

    private struct CacheKey: Hashable {
        let name: String
        let sizeTenths: Int
        let bold: Bool
        let italic: Bool
    }

    private final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var resolvedCache: [CacheKey: ResolvedCTFont] = [:]
        private var installedLookup: [String: String?] = [:]
        private var registeredDescriptors: [ObjectIdentifier: CTFontDescriptor] = [:]

        /// Registered fonts live in memory, where CoreText cannot find them by name.
        func registeredFont(_ face: SFNTFontFace, size: CGFloat) -> CTFont? {
            lock.lock()
            defer { lock.unlock() }
            if let known = registeredDescriptors[ObjectIdentifier(face)] { return CTFontCreateWithFontDescriptor(known, size, nil) }
            let found = CTFontManagerCreateFontDescriptorsFromData(face.containerData as CFData) as? [CTFontDescriptor]
            let descriptor = found?.first {
                CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String == face.postScriptName
            } ?? found?.first
            guard let descriptor else { return nil }
            registeredDescriptors[ObjectIdentifier(face)] = descriptor
            return CTFontCreateWithFontDescriptor(descriptor, size, nil)
        }

        func resolve(
            candidates: [String?],
            fallback: String,
            size: CGFloat,
            bold: Bool,
            italic: Bool
        ) -> ResolvedCTFont {
            let quantized = clampedInt(Double(size) * 10.0, min: 1, max: 1_000_000, fallback: 1)
            let primaryName = candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? fallback
            let key = CacheKey(
                name: "\(primaryName)|\(fallback)",
                sizeTenths: quantized,
                bold: bold,
                italic: italic
            )

            lock.lock()
            if let hit = resolvedCache[key] {
                lock.unlock()
                return hit
            }
            lock.unlock()

            let ptSize = CGFloat(quantized) / 10.0
            let unwrappedBase = resolveBaseCTFont(candidates: candidates, fallback: fallback, ptSize: ptSize)
            let resolved = Self.applyTraits(unwrappedBase, bold: bold, italic: italic, size: ptSize)

            lock.lock()
            if resolvedCache.count >= 2_048 {
                resolvedCache.removeAll(keepingCapacity: true)
            }
            resolvedCache[key] = resolved
            lock.unlock()
            return resolved
        }

        private func resolveBaseCTFont(
            candidates: [String?],
            fallback: String,
            ptSize: CGFloat
        ) -> CTFont {
            for case let rawName? in candidates {
                let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("+") else { continue }
                if let matchedName = matchedInstalledFontName(for: trimmed) {
                    return CTFontCreateWithName(matchedName as CFString, ptSize, nil)
                }
                if let aliased = CoreTextFontCache.alias(for: trimmed),
                   let matchedAlias = matchedInstalledFontName(for: aliased) {
                    return CTFontCreateWithName(matchedAlias as CFString, ptSize, nil)
                }
            }
            if let fbName = matchedInstalledFontName(for: fallback) {
                return CTFontCreateWithName(fbName as CFString, ptSize, nil)
            }
            return CTFontCreateWithName(fallback as CFString, ptSize, nil)
        }

        private func matchedInstalledFontName(for requested: String) -> String? {
            let norm = CoreTextFontCache.normalized(requested)
            guard !norm.isEmpty else { return nil }

            lock.lock()
            if let cached = installedLookup[norm] {
                lock.unlock()
                return cached
            }
            lock.unlock()

            var foundPostScript: String?
            let descriptor = CTFontDescriptorCreateWithAttributes(
                [kCTFontFamilyNameAttribute: requested] as CFDictionary
            )
            let byFamily = CTFontCreateWithFontDescriptor(descriptor, 12.0, nil)
            if CoreTextFontCache.normalized(CTFontCopyFamilyName(byFamily) as String) == norm {
                foundPostScript = CTFontCopyPostScriptName(byFamily) as String
            } else {
                let byName = CTFontCreateWithName(requested as CFString, 12.0, nil)
                let ps = CTFontCopyPostScriptName(byName) as String
                let full = CTFontCopyFullName(byName) as String
                let fam = CTFontCopyFamilyName(byName) as String
                if CoreTextFontCache.normalized(ps) == norm
                    || CoreTextFontCache.normalized(full) == norm
                    || CoreTextFontCache.normalized(fam) == norm {
                    foundPostScript = ps
                }
            }

            lock.lock()
            if installedLookup.count >= 1_024 {
                installedLookup.removeAll(keepingCapacity: true)
            }
            installedLookup[norm] = foundPostScript
            lock.unlock()
            return foundPostScript
        }

        static func applyTraits(
            _ font: CTFont,
            bold: Bool,
            italic: Bool,
            size: CGFloat
        ) -> ResolvedCTFont {
            guard bold || italic else {
                return ResolvedCTFont(font: font, syntheticBold: false)
            }
            var wanted: CTFontSymbolicTraits = []
            if bold { wanted.insert(.traitBold) }
            if italic { wanted.insert(.traitItalic) }
            if let styled = CTFontCreateCopyWithSymbolicTraits(font, size, nil, wanted, wanted) {
                return ResolvedCTFont(font: styled, syntheticBold: false)
            }
            var result = font
            var syntheticBold = bold
            if bold, let boldFont = CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitBold, .traitBold) {
                result = boldFont
                syntheticBold = false
            }
            if italic {
                var skew = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
                result = CTFontCreateCopyWithAttributes(result, size, &skew, nil)
            }
            return ResolvedCTFont(font: result, syntheticBold: syntheticBold)
        }
    }

    private static let storage = Storage()

    package static func resolve(
        candidates: [String?],
        fallback: String,
        size: CGFloat,
        bold: Bool,
        italic: Bool
    ) -> ResolvedCTFont {
        storage.resolve(candidates: candidates, fallback: fallback, size: size, bold: bold, italic: italic)
    }

    /// The CoreText counterpart of `font`, stretched where it stands in for another family.
    package static func latin(_ font: OfficeTextFont, size: CGFloat) -> ResolvedCTFont {
        let registry = OfficeFontRegistry.shared
        if let face = registry.resolveCustomFont(family: font.latinFamily, bold: font.isBold, italic: font.isItalic),
           let registered = storage.registeredFont(face, size: size) {
            return Storage.applyTraits(
                registered, bold: font.isBold && !face.isBoldFace, italic: font.isItalic && !face.isItalicFace, size: size
            )
        }
        let base = resolve(
            candidates: [font.latinFamily], fallback: String(font.baseFont.prefix { $0 != "-" }),
            size: size, bold: font.isBold, italic: font.isItalic
        )
        return stretched(base, by: font.latinWidthScale)
    }

    /// The very font that the other painters take the glyphs of a shaped word from.
    static func shaped(_ face: SFNTFontFace, for font: OfficeTextFont, size: CGFloat) -> ResolvedCTFont {
        guard let registered = storage.registeredFont(face, size: size) else { return latin(font, size: size) }
        return Storage.applyTraits(
            registered, bold: font.isBold && !face.isBoldFace, italic: font.isItalic && !face.isItalicFace, size: size
        )
    }

    /// The font with wider or narrower characters.
    static func stretched(_ base: ResolvedCTFont, by scale: Double) -> ResolvedCTFont {
        guard scale != 1 else { return base }
        var matrix = CTFontGetMatrix(base.font).concatenating(CGAffineTransform(scaleX: scale, y: 1))
        return ResolvedCTFont(font: CTFontCreateCopyWithAttributes(base.font, 0, &matrix, nil), syntheticBold: base.syntheticBold)
    }

    package static func normalized(_ name: String) -> String {
        name.lowercased().filter { !$0.isWhitespace && $0 != "-" }
    }

    package static func alias(for name: String) -> String? {
        let key = normalized(name)
        let table: [(prefixes: [String], replacement: String)] = [
            (
                [
                    "yugothic", "游ゴシック", "meiryo", "メイリオ", "msgothic", "mspgothic",
                    "ｍｓゴシック", "ｍｓｐゴシック", "bizud", "notosansjp", "notosanscjk"
                ],
                "Hiragino Sans"
            ),
            (["yumincho", "游明朝", "msmincho", "mspmincho", "ｍｓ明朝", "ｍｓｐ明朝"], "Hiragino Mincho ProN"),
            (["dengxian", "等线", "microsoftyahei", "simhei", "simsun"], "PingFang SC"),
            (["malgungothic", "맑은고딕"], "Apple SD Gothic Neo"),
            (["aptos", "calibri", "segoeui", "arial", "tahoma", "verdana"], "Helvetica"),
            (["cambria", "timesnewroman", "georgia"], "Times New Roman"),
            (["consolas", "couriernew", "cascadia"], "Menlo")
        ]
        return table.first { entry in entry.prefixes.contains { key.hasPrefix($0) } }?.replacement
    }
}

package struct CoreTextMeasurer: ScaledTextMeasuring, Sendable {
    private static let indentStepPoints: CGFloat = 24.0

    package init() {}

    package func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double = 18.0
    ) -> TextLayoutMetrics {
        measure(body, availableWidth: availableWidth, defaultFontSize: defaultFontSize, fontScale: 1.0)
    }

    package func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double,
        fontScale: Double
    ) -> TextLayoutMetrics {
        let scale = (fontScale.isFinite && fontScale > 0) ? fontScale : 1.0
        let cleanDefault = (defaultFontSize.isFinite && defaultFontSize > 0) ? defaultFontSize : 18.0
        let baseFontSize = CGFloat(cleanDefault * scale)
        let isVertical = body.direction == .eastAsianVertical

        let flowPadding = isVertical
            ? (body.insets.top + body.insets.bottom)
            : (body.insets.leading + body.insets.trailing)
        let stackPadding = isVertical
            ? (body.insets.leading + body.insets.trailing)
            : (body.insets.top + body.insets.bottom)

        let colCount = max(1, body.columnCount)
        let totalColumnGap = body.columnSpacing * (colCount - 1)
        let interiorFlowLength = max(.zero, availableWidth - flowPadding)
        let singleColumnLimitPoints = max(
            0.0,
            CGFloat((interiorFlowLength - totalColumnGap).points) / CGFloat(colCount)
        )
        let wrapLimit: CGFloat = (body.wrapsText && availableWidth > .zero)
            ? max(1.0, singleColumnLimitPoints)
            : 10_000_000.0

        let attributed = Self.buildAttributedString(
            for: body,
            defaultFontSize: baseFontSize,
            fontScale: CGFloat(scale),
            isVertical: isVertical
        )
        let ctMeasured = Self.measureCTFrame(
            attributed: attributed,
            wrapLimit: wrapLimit,
            isVertical: isVertical,
            minParagraphCount: body.paragraphs.count
        )

        var recommendedScale = 100
        if scale == 1.0, case .shrinkText(let explicitScale, _) = body.autofit {
            recommendedScale = min(max(explicitScale, 25), 100)
        }
        if availableWidth > .zero && singleColumnLimitPoints > 0
            && ctMeasured.maxLineAdvance > singleColumnLimitPoints {
            let ratio = Int(floor((Double(singleColumnLimitPoints) / Double(ctMeasured.maxLineAdvance)) * 100.0))
            recommendedScale = min(recommendedScale, min(max(ratio, 25), 100))
        }

        if isVertical {
            let flowExtent = max(Double(ctMeasured.suggestedSize.height), Double(ctMeasured.maxLineAdvance))
            let stackExtent = Double(ctMeasured.suggestedSize.width) / Double(colCount)
            return TextLayoutMetrics(
                lineCount: ctMeasured.lineCount,
                requiredHeight: Length.pt(flowExtent) + flowPadding,
                widestLine: Length.pt(stackExtent) + stackPadding,
                recommendedFontScalePercent: recommendedScale
            )
        }

        let balancedHeight = Double(ctMeasured.suggestedSize.height) / Double(colCount)
        let activeCols = min(colCount, max(1, ctMeasured.lineCount))
        let totalWidthPoints: Double
        if activeCols <= 1 || singleColumnLimitPoints <= 0 {
            totalWidthPoints = max(Double(ctMeasured.maxLineAdvance), Double(ctMeasured.suggestedSize.width))
        } else {
            let colSpan = Double(singleColumnLimitPoints) + body.columnSpacing.points
            totalWidthPoints = Double(activeCols - 1) * colSpan
                + min(Double(singleColumnLimitPoints), Double(ctMeasured.maxLineAdvance))
        }
        return TextLayoutMetrics(
            lineCount: ctMeasured.lineCount,
            requiredHeight: Length.pt(balancedHeight) + stackPadding,
            widestLine: Length.pt(totalWidthPoints),
            recommendedFontScalePercent: recommendedScale
        )
    }

    private struct CTFrameMeasurement {
        let suggestedSize: CGSize
        let lineCount: Int
        let maxLineAdvance: CGFloat
    }

    private static func measureCTFrame(
        attributed: NSAttributedString,
        wrapLimit: CGFloat,
        isVertical: Bool,
        minParagraphCount: Int
    ) -> CTFrameMeasurement {
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let frameAttributes: CFDictionary?
        let suggestConstraints: CGSize
        let frameRect: CGRect

        if isVertical {
            frameAttributes = [
                kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue
            ] as CFDictionary
            suggestConstraints = CGSize(width: CGFloat.greatestFiniteMagnitude, height: wrapLimit)
            frameRect = CGRect(x: 0, y: 0, width: 10_000_000.0, height: wrapLimit)
        } else {
            frameAttributes = nil
            suggestConstraints = CGSize(width: wrapLimit, height: CGFloat.greatestFiniteMagnitude)
            frameRect = CGRect(x: 0, y: 0, width: wrapLimit, height: 10_000_000.0)
        }

        var fitRange = CFRange(location: 0, length: 0)
        let suggestedSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: attributed.length),
            frameAttributes,
            suggestConstraints,
            &fitRange
        )

        let path = CGPath(rect: frameRect, transform: nil)
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: attributed.length),
            path,
            frameAttributes
        )
        let ctLines = CTFrameGetLines(frame)
        let rawLineCount = CFArrayGetCount(ctLines)
        let lineCount = max(minParagraphCount, rawLineCount)

        var maxLineAdvance: CGFloat = 0.0
        for idx in 0..<rawLineCount {
            let unsafePtr = CFArrayGetValueAtIndex(ctLines, idx)
            let ctLine = unsafeBitCast(unsafePtr, to: CTLine.self)
            var (ascent, descent, leading): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
            let typoWidth = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
            let trailing = CGFloat(CTLineGetTrailingWhitespaceWidth(ctLine))
            let indentOffset = headIndentForLine(ctLine, in: attributed)
            let visible = max(0.0, typoWidth - trailing) + indentOffset
            if visible > maxLineAdvance {
                maxLineAdvance = visible
            }
        }
        return CTFrameMeasurement(
            suggestedSize: suggestedSize,
            lineCount: lineCount,
            maxLineAdvance: maxLineAdvance
        )
    }

    private static func headIndentForLine(_ line: CTLine, in attributed: NSAttributedString) -> CGFloat {
        let range = CTLineGetStringRange(line)
        guard range.location >= 0, range.location < attributed.length,
              let pStyle = attributed.attribute(
                  NSAttributedString.Key(kCTParagraphStyleAttributeName as String),
                  at: range.location,
                  effectiveRange: nil
              ),
              CFGetTypeID(pStyle as CFTypeRef) == CTParagraphStyleGetTypeID() else {
            return 0.0
        }
        let ctStyle = unsafeBitCast(pStyle as AnyObject, to: CTParagraphStyle.self)
        var indent: CGFloat = 0.0
        if CTParagraphStyleGetValueForSpecifier(
            ctStyle,
            .headIndent,
            MemoryLayout<CGFloat>.size,
            &indent
        ) {
            return max(0.0, indent)
        }
        return 0.0
    }
}

// MARK: - CoreText Attributed String and Style Construction

extension CoreTextMeasurer {
    package static func buildAttributedString(
        for body: TextBody,
        defaultFontSize: CGFloat,
        fontScale: CGFloat = 1.0,
        isVertical: Bool
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var numbering: [Int: Int] = [:]

        for (pIndex, paragraph) in body.paragraphs.enumerated() {
            if pIndex > 0 {
                let prev = body.paragraphs[pIndex - 1]
                let prevStyle = prev.endParagraphStyle ?? TextStyle()
                let prevParagraphStyle = makeCTParagraphStyle(for: prev, fontScale: fontScale)
                let nlAttrs = makeAttributes(
                    style: prevStyle,
                    paragraphStyle: prevParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    fontScale: fontScale,
                    isVertical: isVertical,
                    sampleText: "\n"
                )
                result.append(NSAttributedString(string: "\n", attributes: nlAttrs))
            }

            let ctParagraphStyle = makeCTParagraphStyle(for: paragraph, fontScale: fontScale)
            appendBulletPrefix(
                for: paragraph,
                ctParagraphStyle: ctParagraphStyle,
                defaultFontSize: defaultFontSize,
                fontScale: fontScale,
                isVertical: isVertical,
                numbering: &numbering,
                into: result
            )

            var appendedContent = false
            for run in paragraph.runs {
                let textPiece: String = switch run.content {
                case .text(let s): s
                case .lineBreak: "\u{2028}"
                case .field(_, _, let display): display
                }
                guard !textPiece.isEmpty else { continue }
                let attrs = makeAttributes(
                    style: run.style,
                    paragraphStyle: ctParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    fontScale: fontScale,
                    isVertical: isVertical,
                    sampleText: textPiece
                )
                result.append(NSAttributedString(string: textPiece, attributes: attrs))
                appendedContent = true
            }

            if !appendedContent {
                let emptyStyle = paragraph.endParagraphStyle ?? TextStyle()
                let attrs = makeAttributes(
                    style: emptyStyle,
                    paragraphStyle: ctParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    fontScale: fontScale,
                    isVertical: isVertical,
                    sampleText: " "
                )
                result.append(NSAttributedString(string: "\u{200B}", attributes: attrs))
            }
        }

        return result
    }

    private static func appendBulletPrefix(
        for paragraph: TextParagraph,
        ctParagraphStyle: CTParagraphStyle,
        defaultFontSize: CGFloat,
        fontScale: CGFloat,
        isVertical: Bool,
        numbering: inout [Int: Int],
        into result: NSMutableAttributedString
    ) {
        let level = paragraph.style.indentLevel
        switch paragraph.style.bullet {
        case .character(let symbol, let bulletFont) where !paragraph.plainText.isEmpty:
            var bStyle = paragraph.runs.first?.style ?? paragraph.endParagraphStyle ?? TextStyle()
            if let bulletFont {
                bStyle.fonts = .uniform(bulletFont)
            }
            let prefix = "\(symbol) "
            let bAttrs = makeAttributes(
                style: bStyle,
                paragraphStyle: ctParagraphStyle,
                defaultFontSize: defaultFontSize,
                fontScale: fontScale,
                isVertical: isVertical,
                sampleText: prefix
            )
            result.append(NSAttributedString(string: prefix, attributes: bAttrs))
        case .numbered(let scheme, let startAt) where !paragraph.plainText.isEmpty:
            let idx = numbering[level].map { $0 == Int.max ? $0 : $0 + 1 } ?? startAt
            numbering[level] = idx
            let bStyle = paragraph.runs.first?.style ?? paragraph.endParagraphStyle ?? TextStyle()
            let prefix = "\(KinsokuTextLayout.autoNumber(idx, scheme: scheme)) "
            let bAttrs = makeAttributes(
                style: bStyle,
                paragraphStyle: ctParagraphStyle,
                defaultFontSize: defaultFontSize,
                fontScale: fontScale,
                isVertical: isVertical,
                sampleText: prefix
            )
            result.append(NSAttributedString(string: prefix, attributes: bAttrs))
        default:
            numbering[level] = nil
        }
        numbering = numbering.filter { $0.key <= level }
    }

    private static func makeCTParagraphStyle(
        for paragraph: TextParagraph,
        fontScale: CGFloat
    ) -> CTParagraphStyle {
        var lineHeightMultiple = CGFloat(max(0.5, paragraph.style.lineSpacingMultiple ?? 1.2))
        var spaceBefore = CGFloat(max(0.0, paragraph.style.spacingBefore ?? 0.0)) * fontScale
        var spaceAfter = CGFloat(max(0.0, paragraph.style.spacingAfter ?? 0.0)) * fontScale
        var headIndent = CGFloat(paragraph.style.indentLevel) * indentStepPoints
        var firstLineIndent = headIndent

        return withUnsafePointer(to: &lineHeightMultiple) { lhmPtr in
            withUnsafePointer(to: &spaceBefore) { sbPtr in
                withUnsafePointer(to: &spaceAfter) { saPtr in
                    withUnsafePointer(to: &headIndent) { hiPtr in
                        withUnsafePointer(to: &firstLineIndent) { fliPtr in
                            let settings: [CTParagraphStyleSetting] = [
                                CTParagraphStyleSetting(
                                    spec: .lineHeightMultiple,
                                    valueSize: MemoryLayout<CGFloat>.size,
                                    value: lhmPtr
                                ),
                                CTParagraphStyleSetting(
                                    spec: .paragraphSpacingBefore,
                                    valueSize: MemoryLayout<CGFloat>.size,
                                    value: sbPtr
                                ),
                                CTParagraphStyleSetting(
                                    spec: .paragraphSpacing,
                                    valueSize: MemoryLayout<CGFloat>.size,
                                    value: saPtr
                                ),
                                CTParagraphStyleSetting(
                                    spec: .headIndent,
                                    valueSize: MemoryLayout<CGFloat>.size,
                                    value: hiPtr
                                ),
                                CTParagraphStyleSetting(
                                    spec: .firstLineHeadIndent,
                                    valueSize: MemoryLayout<CGFloat>.size,
                                    value: fliPtr
                                )
                            ]
                            return settings.withUnsafeBufferPointer { buf in
                                CTParagraphStyleCreate(buf.baseAddress, settings.count)
                            }
                        }
                    }
                }
            }
        }
    }

    private static func makeAttributes(
        style: TextStyle,
        paragraphStyle: CTParagraphStyle,
        defaultFontSize: CGFloat,
        fontScale: CGFloat,
        isVertical: Bool,
        sampleText: String
    ) -> [NSAttributedString.Key: Any] {
        let size: CGFloat
        if let s = style.fontSize, s.isFinite, s > 0 {
            size = CGFloat(s) * fontScale
        } else {
            size = defaultFontSize
        }

        let containsEastAsian = sampleText.unicodeScalars.contains {
            (0x2E80...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value)
        }

        let candidates: [String?] = containsEastAsian
            ? [style.fonts.eastAsian, style.fonts.latin]
            : [style.fonts.latin, style.fonts.eastAsian]
        let fallback = containsEastAsian ? "Hiragino Sans" : "Helvetica Neue"
        let resolved = CoreTextFontCache.resolve(
            candidates: candidates,
            fallback: fallback,
            size: size,
            bold: style.isBold == true,
            italic: style.isItalic == true
        )

        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): resolved.font,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle
        ]

        if let tracking = style.characterSpacing, tracking.isFinite, tracking != 0 {
            attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = CGFloat(tracking) * fontScale
        }
        if isVertical {
            attrs[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true
        }
        return attrs
    }
}
#endif
