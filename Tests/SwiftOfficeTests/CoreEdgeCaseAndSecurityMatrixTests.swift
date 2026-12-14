import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftDOCX
@testable import SwiftXLSX
@testable import SwiftPPTX

@Suite("SwiftOfficeCore, MarkupCompatibility, HyperlinkSanitizer & Render Boundary Matrix")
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
        let first = try ZIPArchive(entries: entries).serialize(deterministicTimestamps: true)
        let second = try ZIPArchive(entries: entries).serialize(deterministicTimestamps: true)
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

    @Test func hyperlinkSanitizerBlocksUnsafeSchemesAndAllowsSafeWebAndSlideLinks() {
        #expect(HyperlinkSanitizer.safeExternalURLString("javascript:alert(1)") == nil)
        #expect(HyperlinkSanitizer.safeExternalURLString("data:text/html,<h1>x</h1>") == nil)
        #expect(HyperlinkSanitizer.safeExternalURLString("vbscript:msgbox(1)") == nil)
        #expect(HyperlinkSanitizer.safeExternalURLString("https://example.com/a?b=1") == "https://example.com/a?b=1")
        #expect(HyperlinkSanitizer.safeExternalURLString("mailto:sec@example.com") == "mailto:sec@example.com")
        #expect(HyperlinkSanitizer.svgHref(for: .nextSlide()) == "#next-slide")
        #expect(HyperlinkSanitizer.svgHref(for: .slide(SlideID("s2"))) == "#slide-s2")
    }

    @Test func japaneseKinsokuProhibitsLeadingClosersAndTrailingOpeners() throws {
        let box = AutoShape(
            .rectangle,
            frame: SlideFrame(x: .zero, y: .zero, width: .pt(96), height: .pt(120)),
            text: TextBody("東京都渋谷区「新製品」の発表会。", style: TextStyle(fontSize: 16))
        )
        let page = OfficePage(size: SlideSize(width: .pt(200), height: .pt(200)), elements: [.shape(box)])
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
        #expect(throws: OfficeExportError.singlePageRequired) {
            try OfficePages([p1, p2]).export(.svg)
        }
        #expect(throws: OfficeExportError.emptyDocument) {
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
        #expect(throws: OfficeError.ioError("A local file URL is required")) {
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
        #expect(ValidationLocation.slide(2).description == "slide 3")
        #expect(ValidationLocation.section(0).description == "section 1")
        #expect(ValidationLocation.sheet(1, name: "P&L", cell: "B4").description == "sheet 2 \"P&L\" (B4)")
    }

    @Test func colorTransformThousandthsClampingAndLuminanceMath() {
        let c = SlideColor.hex("4472C4").tinted(50).shaded(80).withOpacity(75)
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
        let duplicateZip = try ZIPArchive(entries: [
            ZIPEntry(path: "[Content_Types].xml", data: Data(contentTypes.utf8)),
            ZIPEntry(path: "word/document.xml", data: Data("<a/>".utf8)),
            ZIPEntry(path: "WORD\\document.xml", data: Data("<b/>".utf8))
        ]).serialize()
        #expect(throws: OfficeError.self) {
            _ = try OPCPackage(data: duplicateZip)
        }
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
            _ = try OfficeDocument(data: spoofedBytes, allowMacroAndTemplateVariants: false)
        }
        let allowed = try OfficeDocument(data: spoofedBytes, allowMacroAndTemplateVariants: true)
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

        let tightLimits = SecurityLimits(maxArchiveSize: 32)
        #if !os(Windows)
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
