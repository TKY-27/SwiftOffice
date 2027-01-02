import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftDOCX
@testable import SwiftXLSX
@testable import SwiftPPTX

@Suite("Archives, markup compatibility, links and drawing at their limits")
struct CoreEdgeCaseAndSecurityMatrixTests {
    @Test func zipEmptyZeroEntryArchiveRoundTrips() throws {
        let data = try ZIPArchive(entries: []).serialize()
        let parsed = try ZIPArchive(data: data)
        #expect(parsed.entries.isEmpty)
    }

    @Test func zipZeroByteStoredAndDeflatedEntriesRoundTrip() throws {
        let entries = [
            ZIPEntry(path: "empty_stored.bin", data: Data(), compress: false),
            ZIPEntry(path: "empty_deflated.bin", data: Data(), compress: true)
        ]
        let parsed = try ZIPArchive(data: ZIPArchive(entries: entries).serialize())
        #expect(parsed.entries.count == 2)
        for entry in parsed.entries {
            #expect(try entry.decodedData().isEmpty)
        }
    }

    @Test func zipDeterministicTimestampsProduceByteIdenticalArchives() throws {
        let entries = [ZIPEntry(path: "a.txt", data: Data("deterministic".utf8), compress: true)]
        let first = try ZIPArchive(entries: entries).serialize(isReproducible: true)
        let second = try ZIPArchive(entries: entries).serialize(isReproducible: true)
        #expect(first == second)
    }

    @Test func zipRejectsMaxEntryCountOverflow() {
        let entries = (0..<5).map { ZIPEntry(path: "f\($0).txt", data: Data([0x41])) }
        let limits = SecurityLimits(maxEntryCount: 3)
        #expect(throws: OfficeError.self) {
            try ZIPArchive(entries: entries).serialize(limits: limits)
        }
    }

    @Test func zipRejectsMaxEntryUncompressedSizeOverflow() throws {
        let archive = try ZIPArchive(
            entries: [ZIPEntry(path: "big.bin", data: Data(repeating: 0x5A, count: 256))]
        ).serialize()
        let limits = SecurityLimits(maxEntryUncompressedSize: 128)
        #expect(throws: OfficeError.self) {
            let parsed = try ZIPArchive(data: archive, limits: limits)
            _ = try parsed.entries[0].decodedData(limits: limits)
        }
    }

    @Test func zipRejectsCumulativeUncompressedSizeOverflow() {
        let entries = [
            ZIPEntry(path: "a.bin", data: Data(repeating: 1, count: 120)),
            ZIPEntry(path: "b.bin", data: Data(repeating: 2, count: 120))
        ]
        let limits = SecurityLimits(maxTotalUncompressedSize: 200)
        #expect(throws: OfficeError.self) {
            try ZIPArchive(entries: entries).serialize(limits: limits)
        }
    }

    @Test func zipRejectsHighCompressionRatioBombOverGraceThreshold() throws {
        let zeroes = Data(repeating: 0, count: 100_000)
        let archive = try ZIPArchive(entries: [ZIPEntry(path: "bomb.xml", data: zeroes, compress: true)]).serialize()
        let tightRatio = SecurityLimits(maxCompressionRatio: 5)
        #expect(throws: OfficeError.self) {
            let parsed = try ZIPArchive(data: archive, limits: tightRatio)
            _ = try parsed.entries[0].decodedData(limits: tightRatio)
        }
    }

    @Test func opcPackageCaseInsensitivePartAndRelationshipLookup() throws {
        let bytes = try WordDocument(blocks: [.paragraph("Case Test")]).data()
        let pkg = try OPCPackage(data: bytes)
        #expect(pkg.hasPart("/WORD/DOCUMENT.XML"))
        #expect(pkg.partData("/Word/Document.xml") != nil)
        #expect(!pkg.relationships(for: "/WORD/DOCUMENT.XML").isEmpty)
    }

    @Test func opcPackagePercentEncodedTargetFragmentAndRelativeResolution() {
        let resolved1 = OPCPackage.resolveTarget("slides/slide%201.xml#anchor", relativeTo: "/ppt/presentation.xml")
        #expect(resolved1 == "/ppt/slides/slide 1.xml")
        let resolved2 = OPCPackage.resolveTarget("../media/image1.png", relativeTo: "/ppt/slides/slide1.xml")
        #expect(resolved2 == "/ppt/media/image1.png")
        let rel = OPCPackage.relativeTarget(to: "/ppt/media/image1.png", from: "/ppt/slides/slide1.xml")
        #expect(rel == "../media/image1.png")
    }

    @Test func opcPackageDotfileExtensionContentTypeResolution() throws {
        let pkg = try OPCPackage(data: WordDocument(blocks: [.paragraph("Dotfile")]).data())
        #expect(pkg.contentType(forPart: "/_rels/.rels") == OPCContentTypes.relationships)
    }

    @Test func xmlParserCDATAAndNumericCharacterReferences() throws {
        let xml = "<r><![CDATA[<raw>&tag</raw>]]><t>&#65;&#x3042;&#x1F680;</t></r>"
        let doc = try XMLTreeParser.parse(xml)
        #expect(doc.root.textContent == "<raw>&tag</raw>Aあ🚀")
    }

    @Test func xmlParserNestedPreserveAndDefaultSpaceOverride() throws {
        let xml = "<r xml:space=\"preserve\"><a>   </a><b xml:space=\"default\">   </b></r>"
        let doc = try XMLTreeParser.parse(xml)
        #expect(doc.root.firstChild(localName: "a")?.textContent == "   ")
        #expect(doc.root.firstChild(localName: "b")?.textContent.isEmpty == true)
    }

    @Test func xmlWriterRejectsInvalidXML10ControlCharacters() {
        #expect(XMLWriter.containsInvalidXMLCharacters("bad\u{0001}char") != nil)
        let bad = SwiftOfficeCore.XMLElement("r", children: [.text("bad\u{0001}char")])
        #expect(throws: OfficeError.self) {
            try XMLWriter.serialize(XMLDocument(root: bad))
        }
    }

    @Test func markupCompatibilityUnwrapsSupportedChoiceAndUnsupportedFallback() throws {
        let supportedXML = try XMLTreeParser.parse("""
        <mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
                             xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main"
                             xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <mc:Choice Requires="p14"><p:chosen/></mc:Choice>
          <mc:Fallback><p:fallback/></mc:Fallback>
        </mc:AlternateContent>
        """).root
        #expect(MarkupCompatibility.unwrap(supportedXML).map(\.localName) == ["chosen"])

        let fallbackXML = try XMLTreeParser.parse("""
        <mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
                             xmlns:zzz="http://example.com/unsupported"
                             xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <mc:Choice Requires="zzz"><p:chosen/></mc:Choice>
          <mc:Fallback><p:fallback/></mc:Fallback>
        </mc:AlternateContent>
        """).root
        #expect(MarkupCompatibility.unwrap(fallbackXML).map(\.localName) == ["fallback"])
    }

    @Test func documentPropertiesFractionalISODatesAndNegativeCustomIntegers() throws {
        let created = Date(timeIntervalSince1970: 1_710_000_123)
        let props = DocumentProperties(
            title: "Timestamps",
            created: created,
            customProperties: [
                "Delta": .integer(-99),
                "Enabled": .boolean(false),
                "Milestone": .date(created)
            ]
        )
        let doc = WordDocument(blocks: [.paragraph("Props")], properties: props)
        let reopened = try WordDocument(data: doc.data())
        #expect(reopened.properties.created == created)
        #expect(reopened.properties.customProperties["Delta"] == .integer(-99))
        #expect(reopened.properties.customProperties["Enabled"] == .boolean(false))
        #expect(reopened.properties.customProperties["Milestone"] == .date(created))
    }

    @Test func customPropertiesNameTheirTypeInJSON() throws {
        let values: [DocumentProperties.CustomValue] = [
            .string("Draft"), .integer(3), .unsignedInteger(.max), .double(1.5), .boolean(true), .date(Date(timeIntervalSince1970: 0))
        ]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = try values.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        #expect(json == [
            #"{"string":"Draft"}"#, #"{"integer":3}"#, #"{"unsignedInteger":18446744073709551615}"#, #"{"double":1.5}"#,
            #"{"boolean":true}"#, #"{"date":"1970-01-01T00:00:00Z"}"#
        ])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try json.map { try decoder.decode(DocumentProperties.CustomValue.self, from: Data($0.utf8)) } == values)
    }

    @Test func hyperlinkSanitizerBlocksUnsafeSchemesAndAllowsSafeWebLinks() {
        #expect(LinkSafety.exportAddress("javascript:alert(1)") == nil)
        #expect(LinkSafety.exportAddress("data:text/html,<h1>x</h1>") == nil)
        #expect(LinkSafety.exportAddress("vbscript:msgbox(1)") == nil)
        #expect(LinkSafety.exportAddress("https://example.com/a?b=1") == "https://example.com/a?b=1")
        #expect(LinkSafety.exportAddress("mailto:sec@example.com") == "mailto:sec@example.com")
        #expect(LinkSafety.exportAddress(" https://example.com/a%20b c\nd#e ") == "https://example.com/a%20b%20c%0Ad#e")
        for address in ["https://", "http:/a", "http:///a", "https:a", "other.docx", "ftp://example.com"] {
            #expect(LinkSafety.exportAddress(address) == nil, "\(address)")
        }
    }

    @Test("All formats warn about the same links", arguments: [
        ("ms-msdt:/id x", true), ("smb://server/share", true), ("java\tscript:alert(1)", true), ("\\\\server\\share", true),
        ("C:/x.exe", true), (" FILE:///etc/passwd", true), ("tel:+49123", false), ("ftp://example.com/a", false),
        ("https://example.com/a:b", false), ("mailto:a@example.com", false), ("other.docx", false), ("a:b", false)
    ])
    func linksInAllFormats(address: String, isUnsafe: Bool) throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell("x", hyperlink: address)
        let text = TextRun("x", hyperlink: .url(address))
        let slide = Slide(elements: [.textBox(TextBox(TextBody(paragraphs: [
            TextParagraph(runs: [text])
        ])))])
        let documents = [
            OfficeDocument(WordDocument(blocks: [.paragraph(WordParagraph(content: [.text(WordRun("x", hyperlink: address))]))])),
            OfficeDocument(Workbook(sheets: [sheet])), OfficeDocument(Presentation(slides: [slide]))
        ]
        let codes = ["DOCX_UNSAFE_HYPERLINK", "XLSX_UNSAFE_HYPERLINK", "PPTX_UNSAFE_HYPERLINK"]
        for (document, code) in zip(documents, codes) {
            #expect(document.validate().issues.contains { $0.code == code } == isUnsafe, "\(code)")
        }
    }

    @Test func japaneseKinsokuProhibitsLeadingClosersAndTrailingOpeners() throws {
        let box = AutoShape(
            .rectangle,
            frame: OfficeFrame(x: .zero, y: .zero, width: .pt(96), height: .pt(120)),
            text: TextBody("東京都渋谷区「新製品」の発表会。", style: TextStyle(fontSize: 16))
        )
        let page = OfficePage(size: OfficeSize(width: .pt(200), height: .pt(200)), elements: [.shape(box)])
        let svgDoc = try XMLTreeParser.parse(page.export(.svg))
        let tspans = svgDoc.root.children(localName: "text").flatMap { $0.children(localName: "tspan") }
        for span in tspans {
            let trimmed = span.textContent.trimmingCharacters(in: .whitespaces)
            #expect(!trimmed.hasPrefix("。"))
            #expect(!trimmed.hasPrefix("」"))
        }
    }

    @Test func officePagesHTMLExportIncludesContentSecurityPolicyAndSections() throws {
        let p1 = OfficePage(size: .widescreen16x9, elements: [])
        let p2 = OfficePage(size: .widescreen16x9, elements: [])
        let html = String(decoding: try OfficePages([p1, p2]).export(.html), as: UTF8.self)
        #expect(html.contains("Content-Security-Policy"))
        #expect(html.contains("aria-label=\"Page 1\""))
        #expect(html.contains("aria-label=\"Page 2\""))
    }

    @Test func officePagesRejectsMultiPageSinglePageFormatsAndEmptyCollection() {
        let p1 = OfficePage(size: .widescreen16x9, elements: [])
        let p2 = OfficePage(size: .widescreen16x9, elements: [])
        #expect(throws: OfficeError.singlePageRequired) {
            try OfficePages([p1, p2]).export(.svg)
        }
        #expect(throws: OfficeError.emptyDocument) {
            try OfficePages([]).export(.pdf)
        }
    }

    @Test func officeDocumentSearchHonorsCaseSensitivityAcrossFormats() {
        let docs: [OfficeDocument] = [
            .word(WordDocument(blocks: [.paragraph("SwiftOffice SDK")])),
            .spreadsheet(Workbook(sheets: [Worksheet(name: "S", rows: [["SwiftOffice SDK"]])])),
            .presentation(Presentation(slides: [Slide(title: "SwiftOffice SDK")]))
        ]
        for doc in docs {
            #expect(doc.search("swiftoffice", caseSensitive: false).count == 1)
            #expect(doc.search("swiftoffice", caseSensitive: true).isEmpty)
            #expect(doc.search("").isEmpty)
        }
    }

    @Test func officeDocumentWriteRejectsNonFileURL() throws {
        let doc = OfficeDocument(WordDocument(blocks: [.paragraph("Local only")]))
        let remote = try #require(URL(string: "https://example.invalid/out.docx"))
        #expect(throws: OfficeError.invalidArgument("A local file URL is required")) {
            try doc.write(to: remote)
        }
    }

    @Test func all14OfficePackageVariantsRoundTripMainContentTypesCaseInsensitively() {
        for variant in OfficePackageVariant.allCases {
            let upper = variant.mainContentType.uppercased()
            #expect(OfficePackageVariant.from(mainContentType: upper) == variant)
        }
        #expect(OfficePackageVariant.dotx.isTemplate && !OfficePackageVariant.dotx.isMacroEnabled)
        #expect(OfficePackageVariant.docm.isMacroEnabled && !OfficePackageVariant.docm.isTemplate)
        #expect(OfficePackageVariant.dotm.isMacroEnabled && OfficePackageVariant.dotm.isTemplate)
    }

    @Test func validationSeverityOrderingAndLocationFormatting() {
        #expect(ValidationIssue.Severity.info < .warning)
        #expect(ValidationIssue.Severity.warning < .error)
        #expect(DocumentLocation.slide(2).description == "slide 3")
        #expect(DocumentLocation.section(0).description == "section 1")
        #expect(DocumentLocation.sheet(1, name: "P&L", cell: "B4").description == "sheet 2 \"P&L\" (B4)")
    }

    @Test func colorTransformThousandthsClampingAndLuminanceMath() {
        let c = OfficeColor.hex("4472C4").tinted(50).shaded(80).withOpacity(75)
        #expect(c.hexString == "4472C4")
        #expect(ColorTransform.alpha(75).ooxmlThousandthsValue == 75_000)
        #expect(ColorTransform.luminanceOffset(-150).ooxmlThousandthsValue == -100_000)
    }

    @Test func unitConversionsBetweenEMUInchesPointsAndCentimeters() {
        #expect(Length.inches(1).emu == 914_400)
        #expect(Length.pt(72).emu == 914_400)
        #expect(Length.cm(2.54).emu == 914_400)
        #expect(RotationAngle.degrees(90).units == 5_400_000)
    }

    @Test func cfbContainerRejectsCrossStreamSharedRegularSectors() throws {
        var cfb = CFBContainer()
        cfb.setStream(Data(repeating: 0x41, count: 4_096), atPath: "StreamA")
        cfb.setStream(Data(repeating: 0x42, count: 4_096), atPath: "StreamB")
        var tampered = try cfb.serialize()
        let markerA = Data("StreamA".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        let markerB = Data("StreamB".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        let dirA = try #require(tampered.range(of: markerA)).lowerBound
        let dirB = try #require(tampered.range(of: markerB)).lowerBound
        tampered.replaceSubrange((dirB + 0x74)..<(dirB + 0x78), with: tampered[(dirA + 0x74)..<(dirA + 0x78)])
        #expect(throws: OfficeError.self) {
            _ = try CFBContainer(data: tampered)
        }
    }

    @Test func opcPackageRejectsDuplicateNormalizedPartEntries() throws {
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="xml" ContentType="application/xml"/>
        </Types>
        """
        let alias = "WORD\\document.xml"
        let entries = [
            ZIPEntry(path: "[Content_Types].xml", data: Data(contentTypes.utf8)),
            ZIPEntry(path: "word/document.xml", data: Data("<a/>".utf8))
        ]
        let duplicate = ZIPEntry(path: alias, data: Data("<b/>".utf8))
        #expect(throws: OfficeError.self) { try ZIPArchive(entries: entries + [duplicate]).serialize() }

        // Replace the equal-length name in both the local header and the central directory.
        let unique = ZIPEntry(path: "word/documen2.xml", data: Data("<b/>".utf8))
        var bytes = try ZIPArchive(entries: entries + [unique]).serialize()
        for _ in 0..<2 {
            let range = try #require(bytes.range(of: Data(unique.path.utf8)))
            bytes.replaceSubrange(range, with: alias.utf8)
        }
        #expect(throws: OfficeError.self) { try ZIPArchive(data: bytes) }
        #expect(throws: OfficeError.self) { try OPCPackage(data: bytes) }
    }

    @Test("Page sizes, fonts and list levels far outside every range are exported to HTML and OpenDocument")
    func extremeWordSizes() throws {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("Text")]).data())
        let xml = String(decoding: try #require(package.partData("/word/document.xml")), as: UTF8.self)
        let huge = "9223372036854775807"
        let body = "<w:p><w:pPr><w:tabs><w:tab w:val=\"left\" w:leader=\"dot\" w:pos=\"\(huge)\"/></w:tabs>"
            + "<w:ind w:left=\"\(huge)\"/></w:pPr>"
            + "<w:r><w:rPr><w:sz w:val=\"1e308\"/></w:rPr><w:tab/><w:t>Big</w:t></w:r></w:p>"
        let damaged = xml.replacingOccurrences(of: "<w:body>", with: "<w:body>" + body).replacingOccurrences(
            of: "<w:pgSz ", with: "<w:pgSz w:code=\"9\" "
        ).replacingOccurrences(of: "w:w=\"[0-9]+\"", with: "w:w=\"1e308\"", options: .regularExpression)
        #expect(damaged.contains("1e308") && damaged.contains(huge))
        package.setBinaryPart(
            "/word/document.xml", contentType: OfficePackageVariant.docx.mainContentType, data: Data(damaged.utf8)
        )
        let numbering = "<w:numbering xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">"
            + "<w:abstractNum w:abstractNumId=\"1\"><w:lvl w:ilvl=\"\(huge)\"><w:start w:val=\"\(huge)\"/></w:lvl></w:abstractNum>"
            + "<w:num w:numId=\"1\"><w:abstractNumId w:val=\"1\"/><w:lvlOverride w:ilvl=\"\(huge)\"><w:startOverride "
            + "w:val=\"1\"/></w:lvlOverride></w:num></w:numbering>"
        package.setBinaryPart(
            "/word/numbering.xml", contentType: "application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml",
            data: Data(numbering.utf8)
        )
        _ = package.addRelationship(
            from: "/word/document.xml", type: OPCNamespaces.relationships + "/numbering", target: "numbering.xml"
        )
        let document = try OfficeDocument(data: package.serialize())
        for target in ["html", "odt", "docx"] {
            #expect(try document.convertData(to: target).isEmpty == false, "\(target)")
        }
        _ = try? document.convertData(to: "pdf")
    }

    private static let macroCases: [(OfficeDocument, OfficePackageVariant, String, String)] = [
        (.word(WordDocument(blocks: [.paragraph("Text")])), .docm, "/word/document.xml", "docx"),
        (.spreadsheet(Workbook(sheets: [Worksheet(name: "Data", rows: [["Text"]])])), .xlsm, "/xl/workbook.xml", "xlsx"),
        (.presentation(Presentation(slides: [Slide(title: "Text")])), .pptm, "/ppt/presentation.xml", "pptx")
    ]

    @Test("Macros stay in a macro-enabled type and are removed from a macro-free one", arguments: macroCases)
    func macrosFollowTheType(plain: OfficeDocument, variant: OfficePackageVariant, main: String, target: String) throws {
        var package = try OPCPackage(data: plain.data())
        let folder = String(main.prefix { $0 != "." }.split(separator: "/")[0])
        package.overrideContentTypes[main] = variant.mainContentType
        // Office declares macros through the default type of their extension, which other parts share.
        package.defaultContentTypes["bin"] = "application/vnd.ms-office.vbaProject"
        for name in ["vbaProject.bin", "other.bin"] { package.setBinaryPart("/\(folder)/\(name)", contentType: nil, data: Data([1])) }
        let types = "http://schemas.microsoft.com/office/2006/relationships/"
        _ = package.addRelationship(from: main, type: types + "vbaProject", target: "vbaProject.bin")
        _ = package.addRelationship(from: main, type: types + "other", target: "other.bin")

        let document = try OfficeDocument(data: package.serialize(), allowMacros: true)
        #expect(try OPCPackage(data: document.convertData(to: variant.rawValue)).hasPart("/\(folder)/vbaProject.bin"))
        #expect(try OPCPackage(data: document.convertData(to: target)).containsMacroPayloadPartsOrRelationships() == false)
        // Opens without permission for macros.
        #expect(try OfficeDocument(data: document.convertData(to: target)).plainText().contains("Text"))
    }

    @Test("Smuggled vbaProject.bin inside standard .docx content type is blocked by default macro policy")
    func docxContentTypeSmugglingVBAProjectRejectedUnlessMacrosAllowed() throws {
        var pkg = try OPCPackage(data: WordDocument(blocks: [.paragraph("Smuggled VBA")]).data())
        pkg.setBinaryPart(
            "/word/vbaProject.bin",
            contentType: "application/vnd.ms-office.vbaProject",
            data: Data([0xD0, 0xCF, 0x11, 0xE0])
        )
        let spoofedBytes = try pkg.serialize()
        let inspection = try OfficeDocument.inspect(data: spoofedBytes)
        #expect(inspection.hasVBAMacros)
        #expect(throws: OfficeError.self) {
            _ = try OfficeDocument(data: spoofedBytes, allowMacros: false)
        }
        let allowed = try OfficeDocument(data: spoofedBytes, allowMacros: true)
        #expect(allowed.plainText().contains("Smuggled VBA"))
    }

    @Test("SecurityLimits.readLocalFile resolves symlinks for size caps, blocks directories, and atomic write keeps mode")
    func readLocalFileSymlinkSizeEnforcementAndAtomicWriteModePreservation() throws {
        #if !os(WASI)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftoffice-sec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        #expect(throws: OfficeError.self) {
            _ = try SecurityLimits.standard.readLocalFile(tempDir)
        }

        let targetURL = tempDir.appendingPathComponent("payload.docx")
        let doc = OfficeDocument(WordDocument(blocks: [.paragraph("Atomic Mode Check")]))
        try doc.write(to: targetURL)

        #if !os(Windows)
        let tightLimits = SecurityLimits(maxArchiveSize: 32)
        let linkURL = tempDir.appendingPathComponent("link.docx")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)
        #expect(throws: OfficeError.self) {
            _ = try tightLimits.readLocalFile(linkURL)
        }

        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: targetURL.path)
        let updated = OfficeDocument(WordDocument(blocks: [.paragraph("Atomic Overwrite Preserves 0600")]))
        try updated.write(to: targetURL)
        let attrs = try FileManager.default.attributesOfItem(atPath: targetURL.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((mode & 0o777) == 0o600)
        #endif

        let reopened = try OfficeDocument(contentsOf: targetURL)
        #expect(reopened.plainText().contains("0600") || reopened.plainText().contains("Atomic"))
        #endif
    }

    @Test("Worksheet.visibility value semantics isolate identical sheets without global registry collision")
    func worksheetVisibilityValueSemanticsWithoutRegistryCollision() {
        var first = Worksheet(name: "Template", rows: [["Key", 1]])
        var second = Worksheet(name: "Template", rows: [["Key", 1]])
        first.visibility = .veryHidden
        second.visibility = .visible
        #expect(first.visibility == .veryHidden && first.isHidden)
        #expect(second.visibility == .visible && !second.isHidden)
    }
}
