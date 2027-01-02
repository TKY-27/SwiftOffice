import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(CRT)
import CRT
#elseif canImport(ucrt)
import ucrt
#elseif canImport(WASILibc)
import WASILibc
#endif
import SwiftOfficeCore

// MARK: - Per-Page Content Stream and Graphics State Context

struct PDFAlphaKey: Hashable {
    let fillPermille: Int
    let strokePermille: Int
}

struct PDFExtGStateInfo {
    let name: String
}

struct PDFNamedResource {
    let name: String
    let objectID: Int
}

struct PDFLinkAnnotation {
    let rect: String
    /// What a click does.
    let action: String
    /// What the link is for, in words.
    let contents: String
    /// Its structure element.
    var owner: Int?
}

struct PDFPageContext {
    let pageIndex: Int
    let pageCount: Int
    let pageWidth: Double
    let pageHeight: Double
    let theme: Theme
    let pageObjIDs: [Int]
    let slideIDToIndex: [SlideID: Int]

    var commands = ""
    var ctmStack: [PDFAffineMatrix] = []
    var currentCTM: PDFAffineMatrix = .identity
    var currentAlpha = PDFAlphaKey(fillPermille: 1_000, strokePermille: 1_000)
    var alphaStack: [PDFAlphaKey] = []
    /// The most graphics states inside each other, with the one of the page.
    private(set) var deepestState = 1

    var extGStates: [PDFAlphaKey: PDFExtGStateInfo] = [:]
    var shadings: [PDFNamedResource] = []
    /// Graphics states that carry a soft mask.
    var softMasks: [PDFNamedResource] = []
    var xObjects: [String: Int] = [:]
    var xObjectByObjID: [Int: String] = [:]
    var fonts: [String: Int] = [:]
    var fontByObjID: [Int: String] = [:]
    var annotations: [PDFLinkAnnotation] = []
    /// `nil` in a file without tags.
    var tags: PDFTagState?

    mutating func beginPage() {
        commands.reserveCapacity(8_192)
        commands += "q\n"
        concatCTM(PDFAffineMatrix(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: pageHeight))
        commands += "1 J 1 j\n"
    }

    mutating func endPage() {
        endMark()
        commands += "Q\n"
    }

    mutating func saveState() {
        ctmStack.append(currentCTM)
        alphaStack.append(currentAlpha)
        deepestState = max(deepestState, ctmStack.count + 1)
        commands += "q\n"
    }

    mutating func restoreState() {
        endMarkBeforeRestoring()
        if let m = ctmStack.popLast() { currentCTM = m }
        if let a = alphaStack.popLast() { currentAlpha = a }
        commands += "Q\n"
    }

    mutating func concatCTM(_ m: PDFAffineMatrix) {
        currentCTM = currentCTM.concatenating(m)
        commands += "\(PDFNum.fmt(m.a, precision: 5)) \(PDFNum.fmt(m.b, precision: 5)) "
            + "\(PDFNum.fmt(m.c, precision: 5)) \(PDFNum.fmt(m.d, precision: 5)) "
            + "\(PDFNum.fmt(m.tx)) \(PDFNum.fmt(m.ty)) cm\n"
    }

    mutating func withTransform(
        around rect: ResolvedRect,
        rotationDegrees: Double,
        flipH: Bool = false,
        flipV: Bool = false,
        _ body: (inout PDFPageContext) -> Void
    ) {
        guard rotationDegrees != 0 || flipH || flipV else {
            body(&self)
            return
        }
        endMarkBeforeSaving()
        saveState()
        let cx = rect.x + rect.width * 0.5
        let cy = rect.y + rect.height * 0.5
        let step1 = PDFAffineMatrix.translation(cx, cy)
        let step2 = rotationDegrees != 0 ? PDFAffineMatrix.rotation(rotationDegrees * .pi / 180.0) : .identity
        let step3 = (flipH || flipV) ? PDFAffineMatrix.scale(flipH ? -1 : 1, flipV ? -1 : 1) : .identity
        let step4 = PDFAffineMatrix.translation(-cx, -cy)
        concatCTM(step1.concatenating(step2).concatenating(step3).concatenating(step4))
        body(&self)
        restoreState()
    }

    mutating func withUnmirroredText(
        around box: ResolvedRect,
        mapping: PDFFrameMapping,
        _ body: (inout PDFPageContext) -> Void
    ) {
        guard mapping.mirrorX || mapping.mirrorY else {
            body(&self)
            return
        }
        endMarkBeforeSaving()
        saveState()
        let cx = box.x + box.width * 0.5
        let cy = box.y + box.height * 0.5
        let m = PDFAffineMatrix.translation(cx, cy)
            .concatenating(.scale(mapping.mirrorX ? -1.0 : 1.0, mapping.mirrorY ? -1.0 : 1.0))
            .concatenating(.translation(-cx, -cy))
        concatCTM(m)
        body(&self)
        restoreState()
    }

    mutating func setAlpha(fill fillAlpha: Double, stroke strokeAlpha: Double) {
        let fp = min(max(Int((fillAlpha * 1000.0).rounded()), 0), 1000)
        let sp = min(max(Int((strokeAlpha * 1000.0).rounded()), 0), 1000)
        let key = PDFAlphaKey(fillPermille: fp, strokePermille: sp)
        guard key != currentAlpha else { return }
        currentAlpha = key
        let info: PDFExtGStateInfo
        if let existing = extGStates[key] {
            info = existing
        } else {
            let created = PDFExtGStateInfo(name: "GS\(extGStates.count + 1)")
            extGStates[key] = created
            info = created
        }
        commands += "/\(info.name) gs\n"
    }

    mutating func setFillRGB(_ r: Double, _ g: Double, _ b: Double) {
        commands += "\(PDFNum.fmt(r)) \(PDFNum.fmt(g)) \(PDFNum.fmt(b)) rg\n"
    }

    mutating func setStrokeRGB(_ r: Double, _ g: Double, _ b: Double) {
        commands += "\(PDFNum.fmt(r)) \(PDFNum.fmt(g)) \(PDFNum.fmt(b)) RG\n"
    }

    mutating func xObjectName(for objectID: Int) -> String {
        if let existing = xObjectByObjID[objectID] { return existing }
        let name = "Im\(xObjects.count + 1)"
        xObjects[name] = objectID
        xObjectByObjID[objectID] = name
        return name
    }

    mutating func fontResourceName(for objectID: Int) -> String {
        if let existing = fontByObjID[objectID] { return existing }
        let name = "F\(fonts.count + 1)"
        fonts[name] = objectID
        fontByObjID[objectID] = name
        return name
    }

}

// MARK: - Element Dispatch

extension PDFPageContext {

    mutating func drawElements(
        _ elements: [PageElement],
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        for element in elements {
            let scope = enter(element, mapping: mapping)
            defer { leave(to: scope) }
            switch element {
            case .textBox(let box):
                drawTextBox(box, mapping: mapping, doc: &doc)
            case .shape(let shape):
                drawShape(shape, mapping: mapping, doc: &doc)
            case .picture(let picture):
                drawPicture(picture, mapping: mapping, doc: &doc)
            case .connector(let connector):
                drawConnector(connector, mapping: mapping)
            case .group(let group):
                drawGroup(group, mapping: mapping, doc: &doc)
            case .table, .chart:
                if let expanded = try? VisualElements.expand([element], theme: theme) {
                    drawElements(expanded, mapping: mapping, doc: &doc)
                }
            case .preserved(let preserved):
                if !preserved.fallbackElements.isEmpty {
                    drawElements(preserved.fallbackElements, mapping: mapping, doc: &doc)
                }
            }
        }
    }

    private mutating func drawTextBox(
        _ box: TextBox,
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        let rect = mapping.rect(box.frame)
        let usesMajor = box.placeholder?.isTitle == true
        withTransform(around: rect, rotationDegrees: box.rotation) { ctx in
            ctx.recordBounds(rect)
            let rectSubpath = Self.rectSubpath(width: rect.width, height: rect.height)
            ctx.paintSubpaths([rectSubpath], in: rect, fill: box.fill, stroke: box.stroke, shadow: nil, doc: &doc)
            ctx.recordHyperlink(box.hyperlink, localRect: rect, isWholeElement: true)
            ctx.withUnmirroredText(around: rect, mapping: mapping) { textCtx in
                textCtx.drawTextBody(box.text, in: rect, usesMajorFont: usesMajor, doc: &doc)
            }
        }
    }

    private mutating func drawShape(
        _ shape: AutoShape,
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        let rect = mapping.rect(shape.frame)
        let rotation = shape.rotation
        let adjOverrides = Dictionary(uniqueKeysWithValues: shape.adjustments.map { ($0.key, Double($0.value)) })

        if shape.customGeometry == nil && shape.geometry == .line {
            if let stroke = shape.stroke {
                withTransform(around: rect, rotationDegrees: rotation) { ctx in
                    ctx.recordBounds(rect)
                    ctx.strokeConnector(
                        preset: "line",
                        in: rect,
                        flipH: shape.isFlippedHorizontally,
                        flipV: shape.isFlippedVertically,
                        adjustments: shape.adjustments,
                        stroke: stroke
                    )
                    ctx.recordHyperlink(shape.hyperlink, localRect: rect, isWholeElement: true)
                }
            }
        } else {
            let subpaths = resolveShapeSubpaths(shape, width: rect.width, height: rect.height, adjustOverrides: adjOverrides)
            withTransform(
                around: rect,
                rotationDegrees: rotation,
                flipH: shape.isFlippedHorizontally,
                flipV: shape.isFlippedVertically
            ) { ctx in
                ctx.recordBounds(rect)
                ctx.paintSubpaths(subpaths, in: rect, fill: shape.fill, stroke: shape.stroke, shadow: shape.shadow, doc: &doc)
                ctx.recordHyperlink(shape.hyperlink, localRect: rect, isWholeElement: true)
            }
        }

        guard let body = shape.text else { return }
        let textRect = resolveShapeTextRect(shape, in: rect, adjustOverrides: adjOverrides)
        let usesMajor = shape.placeholder?.isTitle == true
        withTransform(around: rect, rotationDegrees: rotation) { ctx in
            ctx.withUnmirroredText(around: textRect, mapping: mapping) { textCtx in
                textCtx.drawTextBody(body, in: textRect, usesMajorFont: usesMajor, doc: &doc)
            }
        }
    }

    private func resolveShapeSubpaths(
        _ shape: AutoShape,
        width w: Double,
        height h: Double,
        adjustOverrides: [String: Double]
    ) -> [ResolvedSubpath] {
        if let customGeom = shape.customGeometry {
            return customGeom.resolve(width: w, height: h, adjustOverrides: adjustOverrides)
        }
        if let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
            return preset.resolveSubpaths(width: w, height: h, adjustValues: adjustOverrides)
        }
        return [Self.rectSubpath(width: w, height: h)]
    }

    private func resolveShapeTextRect(
        _ shape: AutoShape,
        in rect: ResolvedRect,
        adjustOverrides: [String: Double]
    ) -> ResolvedRect {
        var tr: ResolvedRect
        if let customGeom = shape.customGeometry {
            tr = customGeom.resolveTextRect(width: rect.width, height: rect.height, adjustOverrides: adjustOverrides)
        } else if let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
            tr = preset.resolveTextRect(width: rect.width, height: rect.height, adjustValues: adjustOverrides)
        } else {
            return rect
        }
        if shape.isFlippedHorizontally {
            tr = ResolvedRect(x: rect.width - tr.x - tr.width, y: tr.y, width: tr.width, height: tr.height)
        }
        if shape.isFlippedVertically {
            tr = ResolvedRect(x: tr.x, y: rect.height - tr.y - tr.height, width: tr.width, height: tr.height)
        }
        return ResolvedRect(x: rect.x + tr.x, y: rect.y + tr.y, width: tr.width, height: tr.height)
    }

    private mutating func drawConnector(_ connector: Connector, mapping: PDFFrameMapping) {
        let rect = mapping.rect(connector.frame)
        withTransform(around: rect, rotationDegrees: connector.rotation) { ctx in
            ctx.recordBounds(rect)
            ctx.strokeConnector(
                preset: connector.geometry.ooxmlName,
                in: rect,
                flipH: connector.isFlippedHorizontally,
                flipV: connector.isFlippedVertically,
                adjustments: connector.adjustments,
                stroke: connector.stroke
            )
        }
    }

    private mutating func drawGroup(
        _ group: ShapeGroup,
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        let rect = mapping.rect(group.frame)
        let child = group.childCoordinateFrame ?? group.frame
        var inner = PDFFrameMapping()
        inner.scaleX = child.width.points > 0 ? rect.width / child.width.points : 1
        inner.scaleY = child.height.points > 0 ? rect.height / child.height.points : 1
        inner.offsetX = rect.x - child.x.points * inner.scaleX
        inner.offsetY = rect.y - child.y.points * inner.scaleY
        inner.mirrorX = mapping.mirrorX != group.isFlippedHorizontally
        inner.mirrorY = mapping.mirrorY != group.isFlippedVertically

        withTransform(
            around: rect,
            rotationDegrees: group.rotation,
            flipH: group.isFlippedHorizontally,
            flipV: group.isFlippedVertically
        ) { ctx in
            guard group.clipsToFrame else { return ctx.drawElements(group.elements, mapping: inner, doc: &doc) }
            ctx.endMarkBeforeSaving()
            ctx.saveState()
            let area = [Self.rectSubpath(width: rect.width, height: rect.height)]
            ctx.appendSubpaths(area, offsetX: rect.x, offsetY: rect.y, includeStrokeOnly: false)
            ctx.commands += "W n\n"
            ctx.drawElements(group.elements, mapping: inner, doc: &doc)
            ctx.restoreState()
        }
    }

    private mutating func drawPicture(
        _ picture: Picture,
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        if MetafileDecoder.isEMF(picture.image.data) || MetafileDecoder.isWMF(picture.image.data) {
            drawMetafilePicture(picture, mapping: mapping, doc: &doc)
            return
        }
        guard let meta = try? picture.image.metadata() else {
            drawMissingImagePlaceholder(mapping.rect(picture.frame), rotation: picture.rotation)
            return
        }
        let rotated = (5...8).contains(meta.exifOrientation)
        let oriented = rotated
            ? (width: meta.pixelHeight, height: meta.pixelWidth)
            : (width: meta.pixelWidth, height: meta.pixelHeight)
        let placement = ImageAsset.computePlacement(
            imageSize: oriented,
            dpi: (x: meta.dpiX, y: meta.dpiY),
            targetFrame: picture.frame,
            placement: picture.placement,
            manualCrop: picture.crop
        )
        let rect = mapping.rect(placement.frame)
        guard rect.width > 0, rect.height > 0 else { return }
        guard let embedded = doc.embedImage(picture.image) else {
            drawMissingImagePlaceholder(rect, rotation: picture.rotation)
            return
        }

        let maskSubpaths: [ResolvedSubpath]
        if let preset = DrawingMLPresetShape(rawValue: picture.maskGeometry.ooxmlName) {
            maskSubpaths = preset.resolveSubpaths(width: rect.width, height: rect.height)
        } else {
            maskSubpaths = [Self.rectSubpath(width: rect.width, height: rect.height)]
        }

        let opacity = min(max(picture.opacityPercent / 100.0, 0.0), 1.0)
        withTransform(around: rect, rotationDegrees: picture.rotation) { ctx in
            ctx.recordBounds(rect)
            if let shadow = picture.shadow {
                ctx.drawShadowPass(subpaths: maskSubpaths, in: rect, shadow: shadow, opacityScale: opacity)
            }
            ctx.saveState()
            ctx.setAlpha(fill: opacity, stroke: opacity)
            ctx.appendSubpaths(maskSubpaths, offsetX: rect.x, offsetY: rect.y, includeStrokeOnly: false)
            ctx.commands += "W* n\n"
            ctx.drawEmbeddedImage(embedded, in: rect, crop: placement.crop, opacity: opacity)
            ctx.restoreState()

            if let stroke = picture.stroke {
                ctx.strokeSubpaths(maskSubpaths, in: rect, stroke: stroke, opacityScale: opacity)
            }
            ctx.recordHyperlink(picture.hyperlink, localRect: rect, isWholeElement: true)
        }
    }

    private mutating func drawMetafilePicture(
        _ picture: Picture,
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        let rect = mapping.rect(picture.frame)
        guard rect.width > 0, rect.height > 0,
              let cmds = try? MetafileDecoder.decode(
                  picture.image.data, targetWidthPt: rect.width, targetHeightPt: rect.height
              ) else {
            drawMissingImagePlaceholder(rect, rotation: picture.rotation)
            return
        }
        let maskSubpaths: [ResolvedSubpath]
        if let preset = DrawingMLPresetShape(rawValue: picture.maskGeometry.ooxmlName) {
            maskSubpaths = preset.resolveSubpaths(width: rect.width, height: rect.height)
        } else {
            maskSubpaths = [Self.rectSubpath(width: rect.width, height: rect.height)]
        }
        let opacity = min(max(picture.opacityPercent / 100.0, 0.0), 1.0)
        withTransform(around: rect, rotationDegrees: picture.rotation) { ctx in
            ctx.recordBounds(rect)
            if let shadow = picture.shadow {
                ctx.drawShadowPass(subpaths: maskSubpaths, in: rect, shadow: shadow, opacityScale: opacity)
            }
            ctx.saveState()
            ctx.appendSubpaths(maskSubpaths, offsetX: rect.x, offsetY: rect.y, includeStrokeOnly: false)
            ctx.commands += "W* n\n"
            ctx.drawMetafileCommands(cmds, offsetX: rect.x, offsetY: rect.y, opacity: opacity, doc: &doc)
            ctx.restoreState()

            if let stroke = picture.stroke {
                ctx.strokeSubpaths(maskSubpaths, in: rect, stroke: stroke, opacityScale: opacity)
            }
            ctx.recordHyperlink(picture.hyperlink, localRect: rect, isWholeElement: true)
        }
    }

    mutating func drawMetafileCommands(
        _ cmds: [MetafileCommand],
        offsetX: Double,
        offsetY: Double,
        opacity: Double,
        doc: inout PDFDocumentBuilder
    ) {
        for cmd in cmds {
            switch cmd {
            case let .path(subpaths, evenOdd, fill, stroke, strokeWidth, dash):
                guard !subpaths.isEmpty else { continue }
                saveState()
                for sub in subpaths {
                    for seg in sub {
                        switch seg {
                        case let .moveTo(px, py):
                            commands += "\(PDFNum.fmt(offsetX + px)) \(PDFNum.fmt(offsetY + py)) m\n"
                        case let .lineTo(px, py):
                            commands += "\(PDFNum.fmt(offsetX + px)) \(PDFNum.fmt(offsetY + py)) l\n"
                        case let .cubicTo(c1x, c1y, c2x, c2y, px, py):
                            commands += "\(PDFNum.fmt(offsetX + c1x)) \(PDFNum.fmt(offsetY + c1y)) "
                                + "\(PDFNum.fmt(offsetX + c2x)) \(PDFNum.fmt(offsetY + c2y)) "
                                + "\(PDFNum.fmt(offsetX + px)) \(PDFNum.fmt(offsetY + py)) c\n"
                        case .close:
                            commands += "h\n"
                        }
                    }
                }
                if let fl = fill, let st = stroke, strokeWidth > 0 {
                    let fa = (Double(fl.3) / 255.0) * opacity
                    let sa = (Double(st.3) / 255.0) * opacity
                    setAlpha(fill: fa, stroke: sa)
                    setFillRGB(Double(fl.0) / 255.0, Double(fl.1) / 255.0, Double(fl.2) / 255.0)
                    setStrokeRGB(Double(st.0) / 255.0, Double(st.1) / 255.0, Double(st.2) / 255.0)
                    let dashStr = dash.map { PDFNum.fmt($0) }.joined(separator: " ")
                    commands += "\(PDFNum.fmt(strokeWidth)) w [\(dashStr)] 0 d \(evenOdd ? "B*" : "B")\n"
                } else if let fl = fill {
                    setAlpha(fill: (Double(fl.3) / 255.0) * opacity, stroke: opacity)
                    setFillRGB(Double(fl.0) / 255.0, Double(fl.1) / 255.0, Double(fl.2) / 255.0)
                    commands += evenOdd ? "f*\n" : "f\n"
                } else if let st = stroke, strokeWidth > 0 {
                    setAlpha(fill: opacity, stroke: (Double(st.3) / 255.0) * opacity)
                    setStrokeRGB(Double(st.0) / 255.0, Double(st.1) / 255.0, Double(st.2) / 255.0)
                    let dashStr = dash.map { PDFNum.fmt($0) }.joined(separator: " ")
                    commands += "\(PDFNum.fmt(strokeWidth)) w [\(dashStr)] 0 d S\n"
                } else {
                    commands += "n\n"
                }
                restoreState()

            case let .text(str, xPt, yPt, fsPt, family, clr, bold, italic, rotDeg):
                let style = TextStyle(
                    fontSize: fsPt,
                    isBold: bold,
                    isItalic: italic,
                    color: .rgb(clr.0, clr.1, clr.2),
                    fonts: FontSet(latin: family, eastAsian: family)
                )
                let span = KinsokuStyledSpan(
                    text: str, style: style, hyperlink: nil, fontSize: fsPt, widthPoints: fsPt * Double(str.count)
                )
                saveState()
                if abs(rotDeg) > 1e-4 {
                    let m = PDFAffineMatrix.translation(offsetX + xPt, offsetY + yPt)
                        .concatenating(.rotation(rotDeg * .pi / 180.0))
                    concatCTM(m)
                    drawSpan(span, atX: 0, baselineY: fsPt * 0.80, fontScale: 1.0, usesMajorFont: false, doc: &doc)
                } else {
                    drawSpan(
                        span, atX: offsetX + xPt, baselineY: offsetY + yPt + fsPt * 0.80,
                        fontScale: 1.0, usesMajorFont: false, doc: &doc
                    )
                }
                restoreState()

            case let .bitmap(rgba, pw, ph, xPt, yPt, wPt, hPt):
                if let info = doc.embedRawRGBAImage(width: pw, height: ph, rgba: rgba) {
                    drawEmbeddedImage(
                        info,
                        in: ResolvedRect(x: offsetX + xPt, y: offsetY + yPt, width: wPt, height: hPt),
                        crop: .none,
                        opacity: opacity
                    )
                }
            }
        }
    }

    mutating func drawMissingImagePlaceholder(_ rect: ResolvedRect, rotation: Double) {
        guard rect.width > 0, rect.height > 0 else { return }
        withTransform(around: rect, rotationDegrees: rotation) { ctx in
            ctx.recordBounds(rect)
            ctx.saveState()
            ctx.setAlpha(fill: 1.0, stroke: 1.0)
            ctx.setFillRGB(0.9, 0.9, 0.9)
            ctx.setStrokeRGB(0.6, 0.6, 0.6)
            ctx.commands += "1 w [] 0 d\n"
            ctx.commands += "\(PDFNum.fmt(rect.x)) \(PDFNum.fmt(rect.y)) "
                + "\(PDFNum.fmt(rect.width)) \(PDFNum.fmt(rect.height)) re B\n"
            ctx.restoreState()
        }
    }

}
