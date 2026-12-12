# SwiftPPTX

[English](README.md)

SwiftでPowerPointファイル（`.pptx`）を作成・読み込み・編集できるライブラリです。Appleの各プラットフォームとLinuxで動作し、外部のSwiftパッケージには依存しません。

## インストール

`Package.swift` の依存関係にSwiftPPTXを追加し、利用するターゲットに指定します。

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftPPTX.git", .upToNextMinor(from: "0.1.0"))
],
targets: [
    .target(name: "YourTarget", dependencies: ["SwiftPPTX"])
]
```

Swift 6.0以降とシステムのzlibが必要です。対応するOSの最低バージョンはmacOS 14、iOS 17、tvOS 17、watchOS 10、visionOS 1です。DebianやUbuntuでは `zlib1g-dev` をインストールしてください。

## オフライン描画と変換

iOS・iPadOS・macOSではCGImageによる画面表示、サムネイル生成、複数ページのPDFとPNG・JPEGの書き出しに対応します。SVG・単体で開けるHTML・Markdown・プレーンテキスト・JSONはAppleの描画フレームワークがない環境でも利用できます。[APIガイド](docs/Rendering.md)と[変換サンプル](Examples/Convert.swift)を参照してください。

```swift
import Foundation
import SwiftPPTX

let deck = try Presentation(contentsOf: URL(fileURLWithPath: "report.pptx"))
let image = try deck.renderSlide(at: 0)
let thumbnail = try deck.thumbnail(at: 0, maxPixelSize: 240)
let pdf = try deck.export(.pdf)
let firstSlide = try deck.export(.png(scale: 2), slideAt: 0)
try deck.exportSlides(.svg, to: URL(fileURLWithPath: "pages"))
```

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
