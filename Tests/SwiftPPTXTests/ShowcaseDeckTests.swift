import Foundation
import Testing
@testable import SwiftPPTX

@Suite("End-to-End Multi-Slide Showcase Deck Generation")
struct ShowcaseDeckTests {

    private static func makeGradientBMP(width: Int, height: Int) -> Data {
        let rowStride = ((width * 3 + 3) / 4) * 4
        let pixelArraySize = rowStride * height
        let fileSize = 54 + pixelArraySize
        var data = Data(capacity: fileSize)

        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendI32(_ v: Int32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: [0x42, 0x4D])
        appendU32(UInt32(fileSize))
        appendU16(0)
        appendU16(0)
        appendU32(54)

        appendU32(40)
        appendI32(Int32(width))
        appendI32(Int32(height))
        appendU16(1)
        appendU16(24)
        appendU32(0)
        appendU32(UInt32(pixelArraySize))
        appendI32(3780)
        appendI32(3780)
        appendU32(0)
        appendU32(0)

        for y in 0..<height {
            var row = [UInt8](repeating: 0, count: rowStride)
            for x in 0..<width {
                let blueLevel: Int = 160 + (x * 95) / max(1, width)
                let greenLevel: Int = 80 + (y * 130) / max(1, height)
                let b = UInt8(min(255, blueLevel))
                let g = UInt8(min(255, greenLevel))
                let r = UInt8(35)
                row[x * 3] = b
                row[x * 3 + 1] = g
                row[x * 3 + 2] = r
            }
            data.append(contentsOf: row)
        }
        return data
    }

    private static func makeDashboardSlide() -> Slide {
        Slide(
            id: "dashboard",
            layout: .titleOnly,
            title: "Q4 Platform Telemetry & Growth",
            notes: "All coordinates on this slide were computed automatically by the declarative EMU layout solver."
        ) {
            Column(spacing: .pt(16)) {
                Row(height: .inches(1.3), spacing: .pt(16)) {
                    Card(title: "Quarterly ARR", value: "$19.4M", detail: "+44% YoY", accent: .hex("156082"))
                    Card(title: "Build Time", value: "1.9 sec", detail: "Zero external deps", accent: .hex("196B24"))
                    Card(title: "p99 Export", value: "14.2 ms", detail: "100-slide batch", accent: .hex("E97132"))
                }
                Row(spacing: .pt(18)) {
                    ChartElement(
                        OfficeChart(
                            .columnClustered,
                            title: "ARR by Quarter ($M)",
                            categories: ["Q1", "Q2", "Q3", "Q4"],
                            series: [
                                ChartSeries(name: "FY25", values: [9.8, 10.9, 12.1, 13.5], color: .hex("94A3B8")),
                                ChartSeries(name: "FY26", values: [14.1, 15.8, 17.6, 19.4], color: .hex("156082"))
                            ]
                        ),
                        altText: "Clustered column chart comparing FY25 and FY26 quarterly ARR"
                    )
                    SlideTableElement(
                        SlideTable(
                            headers: ["Region", "ARR", "YoY", "Net Retention"],
                            rows: [
                                ["North America", "$9.1M", "+39%", "129%"],
                                ["Europe", "$5.4M", "+35%", "124%"],
                                ["Asia-Pacific", "$4.9M", "+58%", "136%"]
                            ]
                        ),
                        altText: "Regional revenue breakdown table"
                    )
                }
            }
        }
    }

    private static func makeArchitectureSlide(heroImage: ImageAsset) -> Slide {
        Slide(
            id: "architecture",
            layout: .titleOnly,
            title: "Two-Tier Hybrid Architecture & Media Pipeline"
        ) {
            AutoShape(
                .roundedRectangle,
                frame: .inches(x: 0.9, y: 2.0, width: 3.1, height: 1.4),
                fill: .solid(.hex("0E2841")),
                shadow: .subtle,
                text: TextBody(
                    "OPC + zlib Archive",
                    style: TextStyle(fontSize: 18, isBold: true, color: .white),
                    alignment: .center,
                    verticalAnchor: .middle
                ),
                altText: "OPC Archive box"
            )
            Connector(
                from: .inches(x: 4.0, y: 2.7),
                to: .inches(x: 4.9, y: 2.7),
                stroke: OfficeStrokeStyle(width: .pt(2.5), color: .hex("156082"), tailArrow: .triangle)
            )
            AutoShape(
                .roundedRectangle,
                frame: .inches(x: 4.9, y: 2.0, width: 3.3, height: 1.4),
                fill: .solid(.hex("156082")),
                shadow: .subtle,
                text: TextBody(
                    "Hybrid XML & Layout",
                    style: TextStyle(fontSize: 18, isBold: true, color: .white),
                    alignment: .center,
                    verticalAnchor: .middle
                ),
                altText: "Hybrid XML and Layout box"
            )
            Connector(
                from: .inches(x: 8.2, y: 2.7),
                to: .inches(x: 9.1, y: 2.7),
                stroke: OfficeStrokeStyle(width: .pt(2.5), color: .hex("E97132"), tailArrow: .triangle)
            )
            Picture(
                heroImage,
                frame: .inches(x: 9.1, y: 1.9, width: 3.2, height: 1.6),
                placement: .fill,
                stroke: OfficeStrokeStyle(width: .pt(1.5), color: .hex("0E2841")),
                altText: "Rendered gradient telemetry preview"
            )
            TextBox(
                TextBody.bullets([
                    "Preserves untouched OPC parts (SmartArt, custom masters, media) byte-for-byte",
                    "Computes symmetric a:srcRect cropping without enlarging target shape bounds",
                    "Deduplicates repeated media assets via SHA-256 content addressing"
                ]),
                frame: .inches(x: 0.9, y: 4.0, width: 11.4, height: 2.3)
            )
        }
    }

    private static func makeAnalyticsAndJapaneseSlides() -> (Slide, Slide) {
        let analytics = Slide(
            id: "analytics",
            layout: .titleOnly,
            title: "Latency Trend & Workload Distribution"
        ) {
            GridBox(columns: 2, columnSpacing: .pt(20)) {
                ChartElement(
                    OfficeChart(
                        .line,
                        title: "p99 Serialization Latency (ms)",
                        categories: ["v0.7", "v0.8", "v0.9", "v1.0"],
                        series: [
                            ChartSeries(name: "macOS arm64", values: [31.0, 24.5, 18.0, 14.2], color: .hex("156082")),
                            ChartSeries(name: "Linux aarch64", values: [34.0, 26.2, 19.4, 15.1], color: .hex("E97132"))
                        ]
                    ),
                    altText: "Line chart showing serialization latency reduction"
                )
                ChartElement(
                    OfficeChart(
                        .doughnut,
                        title: "Workload Mix",
                        categories: ["Enterprise Templates", "Automated Reports", "CJK Decks"],
                        series: [
                            ChartSeries(name: "Share", values: [48.0, 34.0, 18.0])
                        ],
                        showsDataLabels: true
                    ),
                    altText: "Doughnut chart showing workload distribution"
                )
            }
        }

        let japanese = Slide(
            id: "japanese",
            layout: .titleOnly,
            title: "日本語組版・縦書き・禁則処理のサポート"
        ) {
            Row(spacing: .pt(20)) {
                TextBox(
                    TextBody.bullets([
                        "和欧混植フォント（Latin / East Asian）の個別指定",
                        "禁則処理を考慮したテキスト折り返し・高さ計測",
                        "PowerPoint・Keynote・LibreOffice間での高い再現性"
                    ], style: TextStyle(fontSize: 18, fonts: .japanese(), language: "ja-JP")),
                    altText: "日本語機能の箇条書き"
                )
                TextBox(
                    TextBody(
                        "縦書きレイアウトと組み文字（2026年）にも標準対応しています。",
                        style: TextStyle(fontSize: 18, fonts: .japanese(), language: "ja-JP", isKumimoji: true),
                        direction: .eastAsianVertical
                    ),
                    fill: .solid(.hex("F8FAFC")),
                    stroke: OfficeStrokeStyle(width: .pt(1), color: .hex("CBD5E1")),
                    altText: "縦書きサンプルボックス"
                )
            }
        }
        return (analytics, japanese)
    }

    @Test("Builds complete 5-slide executive showcase deck and validates zero structural errors")
    func buildCompleteShowcaseDeck() throws {
        let heroBlob = Self.makeGradientBMP(width: 240, height: 150)
        let heroImage = ImageAsset(data: heroBlob, suggestedFileName: "telemetry.bmp")
        let (analyticsSlide, japaneseSlide) = Self.makeAnalyticsAndJapaneseSlides()

        let deck = Presentation(
            slideSize: .widescreen16x9,
            theme: .office,
            defaultLanguage: "en-US",
            properties: DocumentProperties(
                title: "SwiftPPTX Engineering Showcase",
                subject: "Cross-Platform OOXML Presentation Engine",
                author: "SwiftPPTX",
                company: "Open Source"
            )
        ) {
            Slide(
                id: "cover",
                layout: .titleSlide,
                title: "SwiftPPTX 1.0",
                subtitle: "Zero-Dependency PresentationML Authoring & Lossless Round-Trip Engine",
                notes: "Welcome to the SwiftPPTX end-to-end verification deck."
            )
            Self.makeDashboardSlide()
            Self.makeArchitectureSlide(heroImage: heroImage)
            analyticsSlide
            japaneseSlide
        }

        let report = deck.validate()
        #expect(!report.hasErrors, "Unexpected validation errors: \(report)")

        let bytes = try deck.data()
        #expect(bytes.count > 15_000)

        let pkg = try OPCPackage(data: bytes)
        let layout1Doc = try #require(try pkg.xmlPart("/ppt/slideLayouts/slideLayout1.xml"))
        let layout1Shapes = layout1Doc.root
            .firstChild(named: "p:cSld")?
            .firstChild(named: "p:spTree")?
            .children(named: "p:sp") ?? []
        let subtitlePlaceholder = try #require(layout1Shapes.first { sp in
            sp.firstChild(named: "p:nvSpPr")?
                .firstChild(named: "p:nvPr")?
                .firstChild(named: "p:ph")?[attribute: "type"] == "subTitle"
        })
        let subtitleLvl1 = try #require(
            subtitlePlaceholder
                .firstChild(named: "p:txBody")?
                .firstChild(named: "a:lstStyle")?
                .firstChild(named: "a:lvl1pPr")
        )
        #expect(subtitleLvl1[attribute: "algn"] == "ctr")
        #expect(subtitleLvl1.firstChild(named: "a:buNone") != nil)

        let env = ProcessInfo.processInfo.environment
        if let exportPath = env["SWIFTOFFICE_SHOWCASE_OUT"] ?? env["SWIFTPPTX_SHOWCASE_OUT"], !exportPath.isEmpty {
            try deck.write(to: URL(fileURLWithPath: exportPath))
        }
    }
}
