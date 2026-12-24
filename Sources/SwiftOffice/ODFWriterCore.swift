import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

private typealias XMLElement = SwiftOfficeCore.XMLElement
private typealias XMLDocument = SwiftOfficeCore.XMLDocument

// MARK: - Shared ODF Writer Style Registry and Package Builder

struct ODFMediaEntry: Sendable {
    var path: String
    var mediaType: String
    var data: Data
}

struct ODFArchivePart: Sendable {
    var path: String
    var data: Data
    var compress: Bool
}

struct ODFTextFormatSpec: Sendable {
    var hidden: Bool = false
    var bold: Bool = false
    var italic: Bool = false
    var underline: Bool = false
    var fontSize: Double?
    var fontName: String?
    var color: String?
}

struct ODFPageDimensions: Sendable {
    var widthPt: Double
    var heightPt: Double
    var margins: WordMargins?
}

struct ODFWriterRegistry {
    var report: ConversionIssues?
    var masterPages: [SwiftOfficeCore.XMLElement] = []
    var changes: [SwiftOfficeCore.XMLElement] = []
    var openComments: Set<Int> = []
    var depth = 0
    var inMaster = false
    var theme: Theme = .office
    var listNumbers = WordListNumbers()
    var tooDeep = false
    var autoStyles: [SwiftOfficeCore.XMLElement] = []
    var styleKeys: [String: String] = [:]
    var fontNames: Set<String> = ["Liberation Sans", "Liberation Serif"]
    var mediaEntries: [ODFMediaEntry] = []

    mutating func registerImage(_ data: Data) -> String {
        let info = ODFArchiveHelper.detectImageMediaInfo(data)
        let idx = mediaEntries.count + 1
        let path = "Pictures/image\(idx).\(info.ext)"
        mediaEntries.append(ODFMediaEntry(path: path, mediaType: info.mime, data: data))
        return path
    }

    mutating func internParagraphStyle(
        parent: String,
        alignment: WordAlignment?,
        before: ODFBreak
    ) -> String {
        var alignVal: String?
        if let align = alignment {
            switch align {
            case .left: alignVal = "start"
            case .center: alignVal = "center"
            case .right: alignVal = "end"
            case .justified: alignVal = "justify"
            }
        }
        let key = "P|\(parent)|\(alignVal ?? "")|\(before.rawValue)"
        if let existing = styleKeys[key] { return existing }

        let name = "P\(styleKeys.count + 1)"
        styleKeys[key] = name
        var props: [String: String] = [:]
        if let alignStr = alignVal { props["fo:text-align"] = alignStr }
        if before != .auto { props["fo:break-before"] = before.rawValue }
        autoStyles.append(XMLElement(
            odfName: "style:style",
            ["style:name": name, "style:family": "paragraph", "style:parent-style-name": parent],
            elements: [XMLElement(odfName: "style:paragraph-properties", props, elements: [])]
        ))
        return name
    }

    mutating func internTextStyle(_ spec: ODFTextFormatSpec) -> String? {
        let hex = ODFXML.normalizeHexColor(spec.color)
        if let fName = spec.fontName, !fName.isEmpty { fontNames.insert(fName) }
        if !spec.hidden, !spec.bold, !spec.italic, !spec.underline, spec.fontSize == nil, spec.fontName == nil, hex == nil {
            return nil
        }
        let sizeTok = spec.fontSize.map(ODFXML.formatPoints) ?? ""
        let key = "T|\(spec.hidden)|\(spec.bold)|\(spec.italic)|\(spec.underline)|\(sizeTok)|\(spec.fontName ?? "")|\(hex ?? "")"
        if let existing = styleKeys[key] { return existing }

        let name = "T\(styleKeys.count + 1)"
        styleKeys[key] = name
        var props: [String: String] = [:]
        if spec.hidden { props["text:display"] = "none" }
        if spec.bold { props["fo:font-weight"] = "bold" }
        if spec.italic { props["fo:font-style"] = "italic" }
        if spec.underline {
            props["style:text-underline-style"] = "solid"
            props["style:text-underline-width"] = "auto"
        }
        if let sizePt = spec.fontSize, sizePt > 0 {
            let formatted = ODFXML.formatPoints(sizePt)
            props["fo:font-size"] = formatted
            props["style:font-size-asian"] = formatted
        }
        if let fName = spec.fontName, !fName.isEmpty {
            props["style:font-name"] = fName
            props["fo:font-family"] = fName
        }
        if let hexVal = hex { props["fo:color"] = "#\(hexVal)" }

        autoStyles.append(XMLElement(
            odfName: "style:style",
            ["style:name": name, "style:family": "text"],
            elements: [XMLElement(odfName: "style:text-properties", props, elements: [])]
        ))
        return name
    }

    mutating func internCellStyle(_ style: CellStyle) -> String? {
        let fgHex = style.fontColor?.hexString
        let bgHex = style.backgroundColor?.hexString
        if let fName = style.fontName, !fName.isEmpty { fontNames.insert(fName) }
        if style.fontName == nil, style.fontSize == nil, fgHex == nil,
           bgHex == nil, !style.isBold, !style.isItalic, style.numberFormat == nil {
            return nil
        }
        let szTok = style.fontSize.map(ODFXML.formatPoints) ?? ""
        let key = "CE|\(style.fontName ?? "")|\(szTok)|\(fgHex ?? "")|\(bgHex ?? "")|"
            + "\(style.isBold)|\(style.isItalic)|\(style.numberFormat ?? "")"
        if let existing = styleKeys[key] { return existing }

        var dataStyleName: String?
        if let fmt = style.numberFormat, !fmt.isEmpty { dataStyleName = internDataFormat(fmt) }

        let name = "ce\(styleKeys.count + 1)"
        styleKeys[key] = name
        var attrs: [String: String] = ["style:name": name, "style:family": "table-cell"]
        if let dsName = dataStyleName { attrs["style:data-style-name"] = dsName }

        var children: [XMLElement] = []
        if let bgVal = bgHex {
            children.append(XMLElement(
                odfName: "style:table-cell-properties",
                ["fo:background-color": "#\(bgVal)"],
                elements: []
            ))
        }
        var tProps: [String: String] = [:]
        if style.isBold { tProps["fo:font-weight"] = "bold" }
        if style.isItalic { tProps["fo:font-style"] = "italic" }
        if let sizePt = style.fontSize, sizePt > 0 { tProps["fo:font-size"] = ODFXML.formatPoints(sizePt) }
        if let fName = style.fontName, !fName.isEmpty {
            tProps["style:font-name"] = fName
            tProps["fo:font-family"] = fName
        }
        if let fgVal = fgHex { tProps["fo:color"] = "#\(fgVal)" }
        if !tProps.isEmpty { children.append(XMLElement(odfName: "style:text-properties", tProps, elements: [])) }

        autoStyles.append(XMLElement(odfName: "style:style", attrs, elements: children))
        return name
    }

    private mutating func internDataFormat(_ formatCode: String) -> String {
        let key = "NF|\(formatCode)"
        if let existing = styleKeys[key] { return existing }
        let name = "N\(styleKeys.count + 1)"
        styleKeys[key] = name
        let lower = formatCode.lowercased()
        let dec = lower.contains(".00") ? "2" : (lower.contains(".0") ? "1" : "0")

        if lower.contains("%") {
            autoStyles.append(XMLElement(odfName: "number:percentage-style", ["style:name": name], elements: [
                XMLElement(
                    odfName: "number:number",
                    ["number:decimal-places": dec, "number:min-integer-digits": "1"],
                    elements: []
                ),
                XMLElement.odfText("number:text", [:], "%")
            ]))
        } else if lower.contains("y") && (lower.contains("m") || lower.contains("d")) {
            autoStyles.append(XMLElement(odfName: "number:date-style", ["style:name": name], elements: [
                XMLElement(odfName: "number:year", ["number:style": "long"], elements: []),
                XMLElement.odfText("number:text", [:], "-"),
                XMLElement(odfName: "number:month", ["number:style": "long"], elements: []),
                XMLElement.odfText("number:text", [:], "-"),
                XMLElement(odfName: "number:day", ["number:style": "long"], elements: [])
            ]))
        } else {
            let grp = lower.contains(",") ? "true" : "false"
            autoStyles.append(XMLElement(odfName: "number:number-style", ["style:name": name], elements: [
                XMLElement(
                    odfName: "number:number",
                    ["number:decimal-places": dec, "number:min-integer-digits": "1", "number:grouping": grp],
                    elements: []
                )
            ]))
        }
        return name
    }

    mutating func internColumnStyle(widthPt: Double) -> String {
        let formatted = ODFXML.formatPoints(widthPt)
        let key = "CO|\(formatted)"
        if let existing = styleKeys[key] { return existing }
        let name = "co\(styleKeys.count + 1)"
        styleKeys[key] = name
        autoStyles.append(XMLElement(
            odfName: "style:style",
            ["style:name": name, "style:family": "table-column"],
            elements: [XMLElement(
                odfName: "style:table-column-properties",
                ["style:column-width": formatted],
                elements: []
            )]
        ))
        return name
    }

    mutating func internTableStyle(display: Bool) -> String {
        let key = "TA|\(display)"
        if let existing = styleKeys[key] { return existing }
        let name = "ta\(styleKeys.count + 1)"
        styleKeys[key] = name
        autoStyles.append(XMLElement(
            odfName: "style:style",
            ["style:name": name, "style:family": "table"],
            elements: [XMLElement(
                odfName: "style:table-properties",
                ["table:display": display ? "true" : "false"],
                elements: []
            )]
        ))
        return name
    }

    mutating func internRowStyle(heightPt: Double) -> String {
        let formatted = ODFXML.formatPoints(heightPt)
        let key = "RO|\(formatted)"
        if let existing = styleKeys[key] { return existing }
        let name = "ro\(styleKeys.count + 1)"
        styleKeys[key] = name
        autoStyles.append(XMLElement(
            odfName: "style:style",
            ["style:name": name, "style:family": "table-row"],
            elements: [XMLElement(
                odfName: "style:table-row-properties",
                ["style:row-height": formatted, "style:use-optimal-row-height": "false"],
                elements: []
            )]
        ))
        return name
    }

    func makeFontFaceDecls() -> SwiftOfficeCore.XMLElement {
        let faces = fontNames.sorted().map {
            XMLElement(odfName: "style:font-face", ["style:name": $0, "svg:font-family": $0], elements: [])
        }
        return XMLElement(odfName: "office:font-face-decls", [:], elements: faces)
    }

    func finalizePackage(
        format: OpenDocumentCodec.ODFFormat,
        properties: DocumentProperties,
        pageDims: ODFPageDimensions,
        bodyChild: SwiftOfficeCore.XMLElement
    ) throws(OfficeError) -> Data {
        if tooDeep { throw .unsupportedConversion("OpenDocument content is nested too deeply") }
        let contentDoc = XMLDocument(root: XMLElement(
            odfName: "office:document-content",
            ODFNamespaces.contentRootAttributes(),
            elements: [
                makeFontFaceDecls(),
                XMLElement(odfName: "office:automatic-styles", [:], elements: autoStyles),
                XMLElement(odfName: "office:body", [:], elements: [bodyChild])
            ]
        ))
        var parts: [ODFArchivePart] = [
            ODFArchivePart(
                path: "META-INF/manifest.xml",
                data: try XMLWriter.serialize(buildManifest(format: format)),
                compress: true
            ),
            ODFArchivePart(
                path: "meta.xml",
                data: try XMLWriter.serialize(buildMeta(properties)),
                compress: true
            ),
            ODFArchivePart(
                path: "styles.xml",
                data: try XMLWriter.serialize(buildStyles(format: format, pageDims: pageDims)),
                compress: true
            ),
            ODFArchivePart(
                path: "content.xml",
                data: try XMLWriter.serialize(contentDoc),
                compress: true
            )
        ]
        for media in mediaEntries {
            parts.append(ODFArchivePart(path: media.path, data: media.data, compress: false))
        }
        return try ODFZIPPacker.pack(mimeType: format.mimeType, parts: parts)
    }

    private func buildMeta(_ props: DocumentProperties) -> XMLDocument {
        var nodes: [XMLElement] = [XMLElement.odfText("meta:generator", [:], "SwiftOffice/1.0")]
        if let title = props.title, !title.isEmpty { nodes.append(XMLElement.odfText("dc:title", [:], title)) }
        if let subject = props.subject, !subject.isEmpty { nodes.append(XMLElement.odfText("dc:subject", [:], subject)) }
        if let desc = props.description, !desc.isEmpty { nodes.append(XMLElement.odfText("dc:description", [:], desc)) }
        if let author = props.author, !author.isEmpty {
            nodes.append(XMLElement.odfText("meta:initial-creator", [:], author))
        }
        if let editor = props.lastModifiedBy ?? props.author, !editor.isEmpty {
            nodes.append(XMLElement.odfText("dc:creator", [:], editor))
        }
        for rawToken in props.keywords {
            let clean = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { nodes.append(XMLElement.odfText("meta:keyword", [:], clean)) }
        }
        return XMLDocument(root: XMLElement(
            odfName: "office:document-meta",
            ODFNamespaces.metaRootAttributes(),
            elements: [XMLElement(odfName: "office:meta", [:], elements: nodes)]
        ))
    }

    private func buildStyles(format: OpenDocumentCodec.ODFFormat, pageDims: ODFPageDimensions) -> XMLDocument {
        let titleAttrs = ["style:name": "Title", "style:family": "paragraph", "style:parent-style-name": "Standard"]
        var named: [XMLElement] = [
            XMLElement(odfName: "style:style", ["style:name": "Standard", "style:family": "paragraph"], elements: []),
            XMLElement(odfName: "style:style", titleAttrs, elements: [
                XMLElement(odfName: "style:text-properties", ["fo:font-size": "24pt", "fo:font-weight": "bold"], elements: [])
            ])
        ]
        let sizes = [20, 16, 14, 12, 11, 10]
        for lvl in 1 ... 6 {
            let textProps = ["fo:font-size": "\(sizes[lvl - 1])pt", "fo:font-weight": "bold"]
            named.append(XMLElement(
                odfName: "style:style",
                [
                    "style:name": "Heading_20_\(lvl)", "style:display-name": "Heading \(lvl)",
                    "style:family": "paragraph", "style:parent-style-name": "Standard",
                    "style:default-outline-level": "\(lvl)"
                ],
                elements: [XMLElement(odfName: "style:text-properties", textProps, elements: [])]
            ))
        }
        let margin = format == .odp ? 0.0 : 54.0
        let margins = pageDims.margins ?? WordMargins(top: margin, left: margin, bottom: margin, right: margin)
        let pageLayout = XMLElement(odfName: "style:page-layout", ["style:name": "PM1"], elements: [
            XMLElement(odfName: "style:page-layout-properties", [
                "fo:page-width": ODFXML.formatPoints(pageDims.widthPt),
                "fo:page-height": ODFXML.formatPoints(pageDims.heightPt),
                "style:print-orientation": pageDims.widthPt > pageDims.heightPt ? "landscape" : "portrait",
                "fo:margin-top": ODFXML.formatPoints(margins.top), "fo:margin-bottom": ODFXML.formatPoints(margins.bottom),
                "fo:margin-left": ODFXML.formatPoints(margins.left), "fo:margin-right": ODFXML.formatPoints(margins.right)
            ], elements: [])
        ])
        let storyStyles = masterPages.contains { !$0.children.isEmpty } ? autoStyles : []
        let masterAttrs = ["style:name": "Standard", "style:page-layout-name": "PM1"]
        return XMLDocument(root: XMLElement(
            odfName: "office:document-styles",
            ODFNamespaces.stylesRootAttributes(),
            elements: [
                makeFontFaceDecls(),
                XMLElement(odfName: "office:styles", [:], elements: named),
                XMLElement(odfName: "office:automatic-styles", [:], elements: [pageLayout] + storyStyles),
                XMLElement(odfName: "office:master-styles", [:], elements: masterPages.isEmpty ? [
                    XMLElement(odfName: "style:master-page", masterAttrs, elements: [])
                ] : masterPages)
            ]
        ))
    }

    private func buildManifest(format: OpenDocumentCodec.ODFFormat) -> XMLDocument {
        let rootAttrs = [
            "manifest:full-path": "/",
            "manifest:version": "1.3",
            "manifest:media-type": format.mimeType
        ]
        var entries: [XMLElement] = [
            XMLElement(odfName: "manifest:file-entry", rootAttrs, elements: []),
            XMLElement(
                odfName: "manifest:file-entry",
                ["manifest:full-path": "meta.xml", "manifest:media-type": "text/xml"],
                elements: []
            ),
            XMLElement(
                odfName: "manifest:file-entry",
                ["manifest:full-path": "styles.xml", "manifest:media-type": "text/xml"],
                elements: []
            ),
            XMLElement(
                odfName: "manifest:file-entry",
                ["manifest:full-path": "content.xml", "manifest:media-type": "text/xml"],
                elements: []
            )
        ]
        for media in mediaEntries {
            entries.append(XMLElement(
                odfName: "manifest:file-entry",
                ["manifest:full-path": media.path, "manifest:media-type": media.mediaType],
                elements: []
            ))
        }
        return XMLDocument(root: XMLElement(
            odfName: "manifest:manifest",
            ["xmlns:manifest": ODFNamespaces.manifest, "manifest:version": "1.3"],
            elements: entries
        ))
    }
}

// MARK: - ZIP Packer (ODF 1.2 Part 3 §3.3)

enum ODFZIPPacker {
    private struct PreparedSlice {
        var pathBytes: [UInt8]
        var flags: UInt16
        var method: UInt16
        var crc32: UInt32
        var uncompressedSize: UInt32
        var payload: Data.SubSequence
    }

    static func pack(mimeType: String, parts: [ODFArchivePart]) throws(OfficeError) -> Data {
        let mimePayload = Data(mimeType.utf8)
        var fullParts = [ODFArchivePart(path: "mimetype", data: mimePayload, compress: false)]
        fullParts.append(contentsOf: parts)

        let candidate = try ZIPArchive(
            entries: fullParts.map { ZIPEntry(path: $0.path, data: $0.data, compress: $0.compress) }
        ).serialize()
        if satisfiesODFMimetypeHeader(candidate, mimeLength: mimePayload.count) {
            return candidate
        }

        let compressedSub = try ZIPArchive(
            entries: parts.map { ZIPEntry(path: $0.path, data: $0.data, compress: $0.compress) }
        ).serialize()
        var slices = [
            PreparedSlice(
                pathBytes: Array("mimetype".utf8),
                flags: 0,
                method: 0,
                crc32: PureCRC32.checksum(mimePayload),
                uncompressedSize: UInt32(mimePayload.count),
                payload: mimePayload[mimePayload.startIndex ..< mimePayload.endIndex]
            )
        ]
        slices.append(contentsOf: try extractSlices(from: compressedSub))
        return try serializeCleanArchive(slices: slices)
    }

    private static func satisfiesODFMimetypeHeader(_ zip: Data, mimeLength: Int) -> Bool {
        guard zip.count >= 38 + mimeLength else { return false }
        let base = zip.startIndex
        guard readU32(zip, at: base) == 0x0403_4B50,
              (readU16(zip, at: base + 6) & 0x0008) == 0,
              readU16(zip, at: base + 8) == 0,
              Int(readU32(zip, at: base + 18)) == mimeLength,
              Int(readU32(zip, at: base + 22)) == mimeLength,
              Int(readU16(zip, at: base + 26)) == 8,
              Int(readU16(zip, at: base + 28)) == 0 else {
            return false
        }
        return Array(zip[(base + 30) ..< (base + 38)]) == Array("mimetype".utf8)
    }

    private static func extractSlices(from archiveData: Data) throws(OfficeError) -> [PreparedSlice] {
        let base = archiveData.startIndex
        let foundEOCD = try findEOCDOffset(in: archiveData)
        let entryCount = Int(readU16(archiveData, at: base + foundEOCD + 10))
        var cursor = Int(readU32(archiveData, at: base + foundEOCD + 16))
        var results: [PreparedSlice] = []
        results.reserveCapacity(entryCount)

        for _ in 0 ..< entryCount {
            guard cursor + 46 <= foundEOCD, readU32(archiveData, at: base + cursor) == 0x0201_4B50 else {
                throw .damaged("Corrupted Central Directory in intermediate ODF ZIP")
            }
            let slice = try readOnePreparedSlice(archiveData, cdCursor: cursor, eocd: foundEOCD, nextCursor: &cursor)
            results.append(slice)
        }
        return results
    }

    private static func findEOCDOffset(in archiveData: Data) throws(OfficeError) -> Int {
        guard archiveData.count >= 22 else {
            throw .damaged("Invalid intermediate ZIP container during ODF serialization")
        }
        let base = archiveData.startIndex
        let minOffset = max(0, archiveData.count - 65_557)
        for pos in stride(from: archiveData.count - 22, through: minOffset, by: -1)
        where readU32(archiveData, at: base + pos) == 0x0605_4B50 {
            let commentLen = Int(readU16(archiveData, at: base + pos + 20))
            if pos + 22 + commentLen == archiveData.count { return pos }
        }
        throw .damaged("Missing EOCD in intermediate ODF ZIP container")
    }

    private static func readOnePreparedSlice(
        _ archiveData: Data,
        cdCursor: Int,
        eocd: Int,
        nextCursor: inout Int
    ) throws(OfficeError) -> PreparedSlice {
        let base = archiveData.startIndex
        let method = readU16(archiveData, at: base + cdCursor + 10)
        let crc = readU32(archiveData, at: base + cdCursor + 16)
        let compSize = Int(readU32(archiveData, at: base + cdCursor + 20))
        let uncompSize = readU32(archiveData, at: base + cdCursor + 24)
        let nameLen = Int(readU16(archiveData, at: base + cdCursor + 28))
        let extraLen = Int(readU16(archiveData, at: base + cdCursor + 30))
        let commentLen = Int(readU16(archiveData, at: base + cdCursor + 32))
        let localOffset = Int(readU32(archiveData, at: base + cdCursor + 42))

        guard cdCursor + 46 + nameLen + extraLen + commentLen <= eocd, localOffset + 30 <= eocd else {
            throw .damaged("Truncated entry header in intermediate ODF ZIP")
        }
        let pathBytes = Array(archiveData[(base + cdCursor + 46) ..< (base + cdCursor + 46 + nameLen)])
        let localNameLen = Int(readU16(archiveData, at: base + localOffset + 26))
        let localExtraLen = Int(readU16(archiveData, at: base + localOffset + 28))
        let dataStart = localOffset + 30 + localNameLen + localExtraLen
        guard dataStart >= 0, compSize >= 0, dataStart + compSize <= eocd else {
            throw .damaged("Truncated compressed payload in intermediate ODF ZIP")
        }
        nextCursor = cdCursor + 46 + nameLen + extraLen + commentLen
        return PreparedSlice(
            pathBytes: pathBytes,
            flags: pathBytes.contains(where: { $0 >= 0x80 }) ? 0x0800 : 0x0000,
            method: method,
            crc32: crc,
            uncompressedSize: uncompSize,
            payload: archiveData[(base + dataStart) ..< (base + dataStart + compSize)]
        )
    }

    private static func serializeCleanArchive(slices: [PreparedSlice]) throws(OfficeError) -> Data {
        guard slices.count <= Int(UInt16.max) else {
            throw .limitExceeded("ODF archive entry count exceeds 16-bit ZIP limit")
        }
        var buffer: [UInt8] = []
        var localOffsets: [UInt32] = []
        localOffsets.reserveCapacity(slices.count)

        for item in slices {
            guard buffer.count <= Int(UInt32.max) - 1024 else {
                throw .limitExceeded("ODF archive exceeds 4 GiB standard ZIP boundary")
            }
            localOffsets.append(UInt32(buffer.count))
            writeLocalHeader(for: item, into: &buffer)
        }
        let cdOffset = UInt32(buffer.count)
        for (idx, item) in slices.enumerated() {
            writeCentralHeader(for: item, localOffset: localOffsets[idx], into: &buffer)
        }
        let cdSize = UInt32(buffer.count) - cdOffset
        appendU32(&buffer, 0x0605_4B50)
        appendU16(&buffer, 0)
        appendU16(&buffer, 0)
        appendU16(&buffer, UInt16(slices.count))
        appendU16(&buffer, UInt16(slices.count))
        appendU32(&buffer, cdSize)
        appendU32(&buffer, cdOffset)
        appendU16(&buffer, 0)
        return Data(buffer)
    }

    private static func writeLocalHeader(for item: PreparedSlice, into buffer: inout [UInt8]) {
        appendU32(&buffer, 0x0403_4B50)
        appendU16(&buffer, 20)
        appendU16(&buffer, item.flags)
        appendU16(&buffer, item.method)
        appendU16(&buffer, 0x0000)
        appendU16(&buffer, 0x0021)
        appendU32(&buffer, item.crc32)
        appendU32(&buffer, UInt32(item.payload.count))
        appendU32(&buffer, item.uncompressedSize)
        appendU16(&buffer, UInt16(item.pathBytes.count))
        appendU16(&buffer, 0)
        buffer.append(contentsOf: item.pathBytes)
        buffer.append(contentsOf: item.payload)
    }

    private static func writeCentralHeader(for item: PreparedSlice, localOffset: UInt32, into buffer: inout [UInt8]) {
        appendU32(&buffer, 0x0201_4B50)
        appendU16(&buffer, 20)
        appendU16(&buffer, 20)
        appendU16(&buffer, item.flags)
        appendU16(&buffer, item.method)
        appendU16(&buffer, 0x0000)
        appendU16(&buffer, 0x0021)
        appendU32(&buffer, item.crc32)
        appendU32(&buffer, UInt32(item.payload.count))
        appendU32(&buffer, item.uncompressedSize)
        appendU16(&buffer, UInt16(item.pathBytes.count))
        appendU16(&buffer, 0)
        appendU16(&buffer, 0)
        appendU16(&buffer, 0)
        appendU16(&buffer, 0)
        appendU32(&buffer, 0)
        appendU32(&buffer, localOffset)
        buffer.append(contentsOf: item.pathBytes)
    }

    private static func readU16(_ data: Data, at pos: Int) -> UInt16 {
        UInt16(data[pos]) | (UInt16(data[pos + 1]) << 8)
    }

    private static func readU32(_ data: Data, at pos: Int) -> UInt32 {
        let low = UInt32(data[pos]) | (UInt32(data[pos + 1]) << 8)
        let high = (UInt32(data[pos + 2]) << 16) | (UInt32(data[pos + 3]) << 24)
        return low | high
    }

    private static func appendU16(_ out: inout [UInt8], _ value: UInt16) {
        out.append(UInt8(truncatingIfNeeded: value))
        out.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    private static func appendU32(_ out: inout [UInt8], _ value: UInt32) {
        out.append(UInt8(truncatingIfNeeded: value))
        out.append(UInt8(truncatingIfNeeded: value >> 8))
        out.append(UInt8(truncatingIfNeeded: value >> 16))
        out.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
