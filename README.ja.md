# SwiftOffice

[English](README.md)

純粋な Swift 6 で Word（`.docx`）、Excel（`.xlsx`）、PowerPoint（`.pptx`）の読み込み、生成、編集、数式再計算、検証、描画を行う SDK です。すべての処理はローカルで完結し、外部 Swift パッケージへの依存、ネットワーク通信、Microsoft Office 本体のインストールはいずれも不要です。

## モジュール構成

| プロダクト | 概要 |
| --- | --- |
| `SwiftOffice` | 形式自動判別、文書プロパティ、テキスト置換、数式再計算、検証、変換を統合する `OfficeDocument` API |
| `SwiftDOCX` | WordprocessingML の読み書き、テンプレート置換、構造検証、2パスページ組版エンジン |
| `SwiftXLSX` | SpreadsheetML の読み書き、160種以上の関数とスピル配列を備えた数式再計算エンジン、ECMA-376 書式フォーマッタ、検証 |
| `SwiftPPTX` | PresentationML の読み書き、`@PresentationBuilder` / `@SlideBuilder` による宣言的レイアウト、マスター継承、検証 |
| `SwiftOfficeRender` | DrawingML ジオメトリエンジン（`a:custGeom` + 85種以上のプリセット図形）、19種の ChartML 描画、PDF/画像出力、マルチプラットフォーム SVG 出力 |
| `SwiftOfficeCore` | 純 Swift 製 ZIP / ZIP64 アーカイブ、OLE2/CFB 判定、XML パーサ/シリアライザ、OPC リレーション、`MarkupCompatibility`、`DocumentProperties`、`SecurityLimits` |

## 動作要件と導入

- Swift 6.0 以降（全モジュールで Strict Concurrency / `Sendable` 対応）
- macOS 14+、iOS / iPadOS 17+、tvOS 17+、watchOS 10+、visionOS 1+、または Linux（Debian/Ubuntu では `zlib1g-dev`）

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "YourApp",
    platforms: [.iOS(.v17), .macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/TKY-27/SwiftOffice.git", branch: "main")
    ],
    targets: [
        .target(name: "YourApp", dependencies: [
            .product(name: "SwiftOffice", package: "SwiftOffice")
        ])
    ]
)
```

特定の形式のみを扱う場合は、`SwiftDOCX`、`SwiftXLSX`、`SwiftPPTX` を個別にリンクできます。

## 統合ドキュメント操作

`OfficeDocument` はファイル拡張子ではなく Open Packaging Conventions（OPC）のルートリレーションから形式を判別します。未編集のパッケージはバイト単位でそのまま出力され、編集時も未変更パーツ（`customXml`、テーマ、スタイル等）を保持します。

```swift
import Foundation
import SwiftOffice

var document = try OfficeDocument(contentsOf: inputURL)
document.replaceText(["{{CLIENT}}": "サンプル株式会社", "{{YEAR}}": "2026"])
document.recalculate()

let report = document.validate()
precondition(!report.hasErrors, report.description)

let pages = try document.pages()
let markdown = try document.export(.markdown())
let html = try document.export(.html)
let svgFirstPage = try pages.page(at: 0).export(.svg)

#if canImport(CoreGraphics)
let pdf = try pages.export(.pdf)
let png = try pages.page(at: 0).export(.png(scale: 2))
let thumbnail = try document.thumbnail(at: 0, maxPixelSize: 320)
#endif

try document.write(to: outputURL)
```

テンプレートやマクロ有効形式（`.dotx` / `.docm` / `.xltx` / `.xlsm` / `.potx` / `.ppsx` / `.pptm`）は既定で安全のため拒否され、`allowMacroAndTemplateVariants: true` の指定時に読み込みを許可します。パスワード暗号化された OOXML（MS-OFFCRYPTO）および旧バイナリ形式（`.doc` / `.xls` / `.ppt`）はそれぞれ `.encryptedDocument` と `.legacyBinaryFormat` として明確に判別されます。

## Word (`SwiftDOCX`)

複数セクション（縦横混在ページサイズ、段組み、標準・先頭ページ・偶数ページのヘッダー/フッター）、動的フィールド（`PAGE`、`NUMPAGES`、`DATE`、`TOC` の2パス組版解決）、脚注・文末脚注、コメント、変更履歴（`acceptAllRevisions()` / `rejectAllRevisions()`）、コンテンツコントロール（`w:sdt`）、ルビ（`w:ruby`）、段落罫線・網掛け・リーダー付きタブ位置、セル結合表、回り込み画像（`wp:anchor`）、DrawingML 図形、19種の埋め込みグラフに対応しています。

```swift
import SwiftDOCX

var doc = WordDocument(
    blocks: [
        .paragraph("年次事業報告", style: .title),
        .heading("概要", level: 1),
        .paragraph("担当拠点: {{branch}}"),
        .table(WordTable([["四半期", "売上高"], ["Q4", "¥184,000,000"]]))
    ],
    pageSetup: .a4,
    header: [.paragraph("社外秘")],
    footer: [.paragraph(WordParagraph(content: [
        .field(.page()), .text(WordRun(" / ")), .field(.numPages())
    ], alignment: .center))]
)
doc.replaceText("{{branch}}", with: "東京本社")
try doc.write(to: wordURL)
```

## Excel (`SwiftXLSX`)

依存グラフ解析に基づく数式再計算エンジンを搭載し、`XLOOKUP`、`FILTER`、`UNIQUE`、`SORT`、`SEQUENCE`、`LET`、`LAMBDA`、`MAP`、`REDUCE`、`SCAN`、`BYROW`、`BYCOL`、`MAKEARRAY`、`SUMIFS`、`INDEX`/`MATCH`、`OFFSET`、`INDIRECT`、`SUBTOTAL`、`PMT`/`NPV`/`IRR`/`XIRR`、`NETWORKDAYS`/`WORKDAY`、`TEXT`/`TEXTSPLIT` など 160種以上の関数、動的スピル配列（`#` 参照および `#SPILL!` 検出）、3D シート参照（`Jan:Mar!B2`）、構造化参照（`Deals[Amount]`）、名前定義、共有数式、反復計算による循環参照の収束演算に対応します。

`SpreadsheetFormat` は ECMA-376 の4セクション書式、条件付き書式トークン、色指定（`[Red]`、`[Color1..56]`）、連分数近似による分数表記、経過時間（`[h]:mm:ss`）、1900/1904 日付システム、和暦（`ggge"年"m"月"d"日"`、`令和元年` を含む）、`[DBNum1..3]`（漢数字・大字・全角数字）をサポートします。

```swift
import SwiftXLSX

var sheet = Worksheet(name: "Forecast", rows: [
    ["地域", "Q1", "Q2"],
    ["APAC", 1200, 1450],
    ["EMEA", 980, 1120]
])
sheet.freezePane = WorksheetFreezePane(frozenRows: 1)
try sheet.set(Cell(.blank, style: CellStyle(numberFormat: "¥#,##0"), formula: "SUM(B2:C2)"), at: "D2")
try sheet.set(Cell(.blank, formula: "SORT(UNIQUE(A2:A3))"), at: "F2")

var workbook = Workbook(sheets: [sheet])
workbook.recalculate()
try workbook.write(to: workbookURL)
```

## PowerPoint (`SwiftPPTX`)

`@PresentationBuilder` と `@SlideBuilder`（`Row`、`Column`、`GridBox`、`OverlayStack`、`Card`）による宣言的なスライド構築と、既存 `.pptx` テンプレートの編集（スライドマスター、レイアウト、埋め込みメディア、SmartArt `dsp:drawing` フォールバック描画の保持）に対応します。全19種の ChartML グラフ（編集可能な埋め込み `.xlsx` 付き）、カスタムジオメトリ（`a:custGeom`）、85種以上のプリセット図形、線形・放射グラデーション、図形への画像塗りつぶしをサポートします。

```swift
import SwiftPPTX

let chart = SlideChart(
    .columnClustered,
    title: "四半期売上推移",
    categories: ["Q1", "Q2", "Q3", "Q4"],
    series: [ChartSeries(name: "FY26", values: [120, 145, 168, 210])]
)

var deck = Presentation {
    Slide(layout: .titleSlide, title: "FY26 事業レビュー", subtitle: "プラットフォーム部門")
    Slide(title: "売上推移") {
        Row(spacing: .pt(20)) {
            Card(title: "ARR", value: "¥21.0B")
            ChartElement(chart, altText: "Q1からQ4までの四半期売上推移")
        }
    }
}

precondition(!deck.validate().hasErrors)
try deck.write(to: deckURL)
```

## ドキュメントとセキュリティ

- [API・対応仕様一覧](docs/SwiftOffice.md)
- [レンダリング・組版アーキテクチャ](docs/Rendering.md)
- [OPC・シリアライズ技術仕様](docs/SPECIFICATION.md)
- [セキュリティ上限と脆弱性報告](SECURITY.md)

## 開発とテスト

```sh
swift build
swift test
swift run --package-path Examples Convert input.docx output_dir
```

## ライセンス

[MIT](LICENSE) © 2026 TKY-27
