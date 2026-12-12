# SwiftOffice

[English](README.md)

SwiftでWord（DOCX）、Excel（XLSX）、PowerPoint（PPTX）を読み込み、作成・編集・変換できます。iOS・iPadOS・macOSでオフライン動作し、Officeアプリや外部サービス、追加のSwiftパッケージは不要です。

## 導入

Swift 6.0以降、iOS・iPadOS 17以降、macOS 14以降に対応します。Linuxではシステムのzlib開発パッケージが必要です。Xcodeの「パッケージの依存関係を追加」でこのリポジトリのURLを入力し、ブランチ `main` と製品 `SwiftOffice` を選択してください。旧版タグ `0.1.0` はPowerPoint専用です。

SwiftPMでは `repository` にGitHub上のリポジトリ名を指定します。改名前は `SwiftPPTX`、改名後は `SwiftOffice` です。

```swift
// swift-tools-version: 6.0
import PackageDescription

let repository = "SwiftOffice"
let package = Package(
    name: "YourApp",
    platforms: [.iOS(.v17), .macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/TKY-27/\(repository).git", branch: "main")
    ],
    targets: [
        .target(name: "YourApp", dependencies: [
            .product(name: "SwiftOffice", package: repository)
        ])
    ]
)
```

形式別に `SwiftDOCX`、`SwiftXLSX`、`SwiftPPTX` だけを選択することもできます。描画は `SwiftOfficeRender`、ZIP・XML・OPC処理は `SwiftOfficeCore` が担当します。

## ファイルの判定と変換

`OfficeDocument` はファイル内部の情報で形式を判定します。ページ番号は0始まりです。ページ送りや一括変換では `pages()` の結果を再利用できます。

```swift
import Foundation
import SwiftOffice

let document = try OfficeDocument(contentsOf: inputURL)
let pages = try document.pages()
let markdown = try document.export(.markdown())
let html = try document.export(.html)
let json = try document.export(.json)
try pages.exportPages(.svg, to: outputDirectory)

#if canImport(CoreGraphics)
let thumbnail = try pages.page(at: 0).thumbnail(maxPixelSize: 320)
let pdf = try pages.export(.pdf)
let firstPage = try pages.page(at: 0).export(.png(scale: 2))
#endif
```

Apple環境ではPDF・PNG・JPEGと画面表示用のCGImageに、Linuxを含む環境ではSVG・HTML・Markdown・テキスト・JSONに変換できます。WordとExcelの `document.export(.html)` は文書構造、`pages.export(.html)` は印刷レイアウトを出力します。

[変換サンプル](Examples/Convert.swift)はリポジトリ直下から実行できます。出力先には新しいフォルダ名を指定してください。

```sh
swift run --package-path Examples Convert report.docx output
```

## Word

```swift
import SwiftOffice

var report = WordDocument(blocks: [
    .heading("Library visits"),
    .paragraph("Branch: {{branch}}"),
    .table(WordTable([["Month", "Visits"], ["May", "1840"]]))
])
report.replaceText("{{branch}}", with: "Central")
try report.write(to: wordURL)
```

## Excel

```swift
import SwiftOffice

var sheet = Worksheet(name: "Visits", rows: [["Month", "Visits"], ["May", 1840]])
try sheet.set(Cell(.number(3680), formula: "B2*2"), at: "C2")
let book = Workbook(sheets: [sheet])
try book.write(to: workbookURL)
let csv = try sheet.csv()
```

数式は式と保存済みの計算結果を保持します。再計算はExcelなどの表計算アプリが行います。複雑な文書では元のアプリと改ページや書式が異なり、モデル外の要素が編集時に失われる場合があります。詳しくは[共通APIと制約](docs/SwiftOffice.md)、[描画ガイド](docs/Rendering.md)、[セキュリティポリシー](SECURITY.md)を参照してください。

## スライドの作成

発表者ノート付きの資料を2枚のスライドで作成します。`Row` はスライドの幅に合わせてカードを横に並べます。

```swift
import Foundation
import SwiftPPTX

var deck = Presentation(defaultLanguage: "ja-JP") {
    Slide(layout: .titleSlide, title: "図書館の利用状況", subtitle: "2026年 春")

    Slide(title: "5月の実績", notes: "5月に閲覧室を再開しました。") {
        Row(spacing: .pt(16)) {
            Card(title: "来館者数", value: "1,840人")
            Card(title: "新規登録者数", value: "76人")
        }
    }
}

try deck.write(to: URL(fileURLWithPath: "visits.pptx"))
```

`Column`、`GridBox`、`OverlayStack` を組み合わせて要素を配置できます。位置と大きさの直接指定にも対応しています。Apple環境では文字の計測にCore Text、画像変換にImageIOを使用します。Linuxでは文字幅を推定し、回転補正の不要なPNG、JPEG、GIF、BMP、TIFF画像をそのまま埋め込みます。

## グラフと表

先ほどの資料に、グラフと表を並べたスライドを追加します。グラフにはExcelブックが埋め込まれるため、PowerPointで元のデータを編集できます。

```swift
let chart = SlideChart(
    .columnClustered,
    categories: ["3月", "4月", "5月"],
    series: [ChartSeries(name: "来館者数", values: [1260, 1510, 1840])]
)
let table = SlideTable(
    headers: ["月", "来館者数"],
    rows: [["3月", "1,260"], ["4月", "1,510"], ["5月", "1,840"]]
)

deck.addSlide(Slide(title: "月別の来館者数") {
    Row(spacing: .pt(20)) {
        ChartElement(chart, altText: "来館者数は3月の1,260人から5月の1,840人に増加。")
        TableElement(table, altText: "3月から5月までの月別来館者数")
    }
})

try deck.write(to: URL(fileURLWithPath: "report.pptx"))
```

## テンプレートの編集

`template.pptx` にある `{{BRANCH}}` を置き換え、本文と発表者ノートをMarkdownで取り出します。段落内でプレースホルダーが複数の書式に分かれていても置換できます。

```swift
import Foundation
import SwiftPPTX

var template = try Presentation(contentsOf: URL(fileURLWithPath: "template.pptx"))
template.replaceText(["{{BRANCH}}": "中央図書館"])
print(template.extractMarkdown(includeNotes: true))
try template.write(to: URL(fileURLWithPath: "proposal.pptx"))
```

カスタムレイアウトや埋め込みメディアなど、編集していない多くの部品は保存時に引き継がれます。書式や拡張機能によっては完全に再現できないため、原本を残し、配布前に利用先のアプリで表示を確認してください。

## 検証

`validate()` は文書構造のエラーに加え、文字のはみ出し、タイトルや代替テキストの不足、コントラストに関する警告を返します。書き出し時の検証を有効にすると、エラーがある場合に保存を中止します。

```swift
print(deck.validate())
try deck.write(
    to: URL(fileURLWithPath: "checked.pptx"),
    options: WriteOptions(validateBeforeWrite: true)
)
```

入力の上限と脆弱性の非公開報告については、[セキュリティポリシー](SECURITY.md)をご覧ください。

## 開発

リポジトリのルートで `swift build` と `swift test` を実行します。次のコマンドで[サンプル資料](Tests/SwiftPPTXTests/VisualShowcaseTests.swift)を書き出せます。

```sh
SWIFTPPTX_SHOWCASE_OUT="$PWD/showcase.pptx" swift test --filter VisualShowcaseTests
```

レイアウトやファイル構造、書き出しの仕組みは[技術仕様](docs/SPECIFICATION.md)にまとめています。不具合の報告やプルリクエストについては[貢献ガイド](.github/CONTRIBUTING.md)をご覧ください。

## ライセンス

[MIT](LICENSE) © 2026 TKY-27
