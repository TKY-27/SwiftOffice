# SwiftOffice

[English](README.md) | 日本語 | [简体中文](README.zh-CN.md) | [한국어](README.ko.md)

[![CI](https://github.com/TKY-27/SwiftOffice/actions/workflows/ci.yml/badge.svg)](https://github.com/TKY-27/SwiftOffice/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/TKY-27/SwiftOffice)](https://github.com/TKY-27/SwiftOffice/releases/latest)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%20%7C%20iOS%20%7C%20Linux%20%7C%20Windows%20%7C%20WASI-blue.svg)](docs/COMPATIBILITY.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

Word・Excel・PowerPoint・OpenDocument・CSV/TSV ファイルを純 Swift で読み込み・編集・数式計算・変換・レンダリングするライブラリ、CLI、および C99 / Python / Node.js バインディングです。SwiftPM の外部依存や Microsoft Office のインストールは不要です。

![KPI カード・縦棒グラフ・表を含む PowerPoint スライドのレンダリング結果](docs/images/quickstart.png)

| Word | Excel |
|---|---|
| ![回り込み本文・棒グラフ・表を含む Word レポートのレンダリング結果](docs/images/report.png) | ![数式・カラースケール・横棒グラフを含む Excel 予算表のレンダリング結果](docs/images/budget.png) |

上図はすべて SwiftOffice で生成し PNG へレンダリングした出力です：[QuickStart.swift](Examples/Sources/QuickStart/QuickStart.swift) · [Gallery.swift](Examples/Sources/Gallery/Gallery.swift)

## 主な機能

- **既存 OOXML のインプレース編集**：未変更パーツを可能な限り保持したままテキスト置換・セル更新・スライド結合を行えます。構造変更やフォーマット変換では一部要素が再構築または省略される場合があります（詳細は [Round-Trip Preservation](docs/COMPATIBILITY.md#round-trip-preservation) 参照）。
- **Excel 数式計算エンジン**：動的配列、`LAMBDA`、`LET`、`XLOOKUP`、`TRIMRANGE`、`GETPIVOTDATA`、`FORECAST.ETS*`、債券・財務関数を含む 450 種以上の Excel 関数を評価します。
- **オフラインレンダリング**：Microsoft Office なしで全プラットフォームから PDF・SVG・PNG・JPEG・HTML・Markdown・プレーンテキストへエクスポートできます。PDF/A-2（2b/2u/2a）とタグ付き PDF（PDF/UA-1）にも対応します。
- **フォーマット変換**：`.docx` / `.xlsx` / `.pptx`、旧バイナリ形式（`.doc` / `.xls` / `.ppt` / `.xlsb`）、OpenDocument（`.odt` / `.ods` / `.odp`）、CSV/TSV を読み込み、OOXML（Transitional / Strict）・OpenDocument・CSV/TSV で出力します。
- **セキュリティと入力制限**：`SecurityLimits` によりアーカイブサイズ・XML 階層深度・展開倍率を制限します。マクロは実行せず外部リンクにも接続しません。信頼できない入力をサーバー処理する場合は、別プロセスへの隔離とメモリ・実行時間上限の設定を併用してください。
- **暗号化・電子署名・サニタイズ**：パスワード暗号化された Office / OpenDocument ファイルの読み書き、OPC XMLDSig 電子署名の検証・生成、メタデータ・コメント・非表示要素・外部リンク・マクロの除去を行えます。

## インストール

**Swift 6.0 以降**が必要です。macOS 14+ / iOS 17+ / tvOS 17+ / watchOS 10+ / visionOS 1+ / Linux / Windows / WebAssembly（WASI）に対応します。Linux では事前に zlib 開発ヘッダーを導入してください（`apt-get install zlib1g-dev`）。

### Swift Package Manager

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftOffice.git", from: "1.0.0")
]
```

全フォーマットを扱う場合は `SwiftOffice` を、個別形式のみ使う場合は `SwiftDOCX`・`SwiftXLSX`・`SwiftPPTX` をターゲットへ追加してください。最新互換版への更新は `swift package update SwiftOffice` を実行します。

### Homebrew・ビルド済みバイナリ

```bash
# Homebrew（macOS / Linux）
brew install https://github.com/TKY-27/SwiftOffice/releases/latest/download/swiftoffice.rb

# ソースから CLI をビルド
swift build -c release --product swiftoffice
```

CLI アーカイブ・C99 共有ライブラリ・Python wheel・Node.js パッケージは [GitHub Releases](https://github.com/TKY-27/SwiftOffice/releases/latest) から取得できます（実行時に Swift 環境は不要です）。

## クイックスタート

`template.pptx` 内のプレースホルダーを置換し、更新済みプレゼンテーションと PDF を出力します。

```swift
import Foundation
import SwiftOffice

let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let template = output.appendingPathComponent("template.pptx")
let inspection = try OfficeDocument.inspect(contentsOf: template)
print(inspection.partCount)
var document = try OfficeDocument(contentsOf: template)
let report = try document.applyTemplate(["{{CAMPUS}}": "North"])
print(report.replacements, report.unresolvedTokens)
try document.write(to: output.appendingPathComponent("report-north.pptx"))
try document.export(.pdf).write(to: output.appendingPathComponent("report-north.pdf"))
```

ワークブックを作成して数式を再計算します。

```swift
var sheet = Worksheet(name: "Budget", rows: [
    [Cell("Item", style: CellStyle(isBold: true)), "Quantity", "Price", "Total"],
    ["Desks", 12, 340.0],
    ["Chairs", 24, 95.5],
    ["Lamps", 12, 28.0]
])
for row in 2...4 {
    sheet["D\(row)"] = Cell(formula: "B\(row)*C\(row)")
}
sheet["D5"] = Cell(formula: "SUM(D2:D4)")
sheet.autoFitColumns()

var workbook = Workbook(sheets: [sheet])
workbook.recalculate()
```

フラットな `Codable` 配列をシートへ書き込み、ヘッダー名でデコードし、警告付きで ODS 変換します。

```swift
struct Item: Codable {
    let name: String
    let quantity: Int
}
var stock = Worksheet(name: "Stock")
try stock.insertRows([Item(name: "Desk", quantity: 12)], startingAt: "A1")
let items = try stock.decodeRows(Item.self)
let result = try OfficeDocument(Workbook(sheets: [stock])).conversion(to: .ods)
print(items.count, result.data.count, result.issues)
```

大規模ワークブックをシート全体を展開せず 1 行ずつストリーミング読み込みします。

```swift
let reader = try StreamingXLSXReader(url: url)
for try await row in try reader.rows(ofSheetAt: 0) {
    print(row.rowIndex, row.value(atColumn: 1))
}
```

暗号化・サニタイズ・差分比較・バリデーションの詳細は [API Guide](docs/SwiftOffice.md) を、実行可能なサンプルは [Examples](Examples) を参照してください。

## CLI

```bash
swiftoffice convert report.docx -o report.pdf
swiftoffice text slides.pptx --markdown
swiftoffice recalc budget.xlsx -o budget.xlsx
swiftoffice placeholders letter.docx
swiftoffice replace letter.docx -o out.docx --set "{{NAME}}=Aiko"
swiftoffice export slides.pptx -o slide.png
swiftoffice diff old.xlsx new.xlsx
```

全コマンドとオプションは `swiftoffice --help` または `swiftoffice <command> --help` で確認できます。ファイル名に `-` を指定すると標準入出力を利用できます。

## C・Python・Node.js バインディング

3 言語すべてが [GitHub Releases](https://github.com/TKY-27/SwiftOffice/releases/latest) で配布される共通ネイティブライブラリ `SwiftOfficeC` を利用します。

| プラットフォーム | アーキテクチャ | 実行時要件 |
|---|---|---|
| macOS 14 以降 | arm64, x86-64 | なし |
| Linux（glibc 2.35 以降 / Ubuntu 22.04+ 等） | arm64, x86-64 | `zlib`, `libgcc`, `libstdc++` |
| Windows（Windows Server 2022 検証済み） | x86-64 | [Microsoft Visual C++ 再頒布可能パッケージ](https://aka.ms/vs/17/release/vc_redist.x64.exe) |

| 言語 | パッケージ | インターフェース |
|---|---|---|
| C99 | [`swiftoffice.h`](Sources/SwiftOfficeC/include/swiftoffice.h) | 不透明ハンドル、ステータスコード、スレッドローカルエラーメッセージ |
| Python | [`Bindings/Python`](Bindings/Python) | 標準ライブラリ `ctypes` ベースの型付き `Document`（`with` 文対応） |
| Node.js | [`Bindings/Node`](Bindings/Node) | 同期 Node-API `Document`（`using` / `close()` 対応・TypeScript 型定義付き） |

アップデート時は最新リリースの wheel または tarball を導入してください（`pip install --upgrade ./swiftoffice-*.whl` または `npm install ./swiftoffice-sdk-*.tgz`）。他環境やソースからビルドする場合は `swift build -c release --product SwiftOfficeC` を実行し、出力先を `SWIFTOFFICE_LIB_PATH` へ指定します。

配布物は同一リリースの `SHA256SUMS.txt` および GitHub SLSA ビルド証明で検証できます。

```bash
asset=swiftoffice-1.0.0-macos-universal.tar.gz
awk -v file="$asset" '$2 == file' SHA256SUMS.txt | shasum -a 256 -c -
gh attestation verify "$asset" --repo TKY-27/SwiftOffice
```

## 対応フォーマット

| 系統 | 読み込み | 書き込み |
|---|---|---|
| Word | `.docx` `.docm` `.dotx` `.dotm` `.doc` `.odt` | `.docx` `.docm` `.dotx` `.dotm` `.odt` |
| Excel | `.xlsx` `.xlsm` `.xltx` `.xltm` `.xlsb` `.xls` `.ods` `.csv` `.tsv` | `.xlsx` `.xlsm` `.xltx` `.xltm` `.ods` `.csv` `.tsv` |
| PowerPoint | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.ppt` `.odp` | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.odp` |
| エクスポート専用 | — | PDF, PDF/A-2, SVG, PNG, JPEG, HTML, Markdown, プレーンテキスト |

マクロ付きファイルは明示的な許可（`allowMacros: true` / `--allow-macros`）が必要です。フォーマット・プラットフォーム別の詳細は [Compatibility](docs/COMPATIBILITY.md) を参照してください。

## サニタイズ

`OfficeDocument.sanitize(options:)` は 3 つのプロファイルを提供します。

- **`.standard`**（既定）：メタデータ・コメント・発表者ノートを削除し、Word の変更履歴を承諾します。マクロは保持します。
- **`.strict`**：上記に加え外部リンク・非表示要素・派生キャッシュ・JPEG/PNG/SVG 画像メタデータを除去します。マクロは保持します。
- **`.maximum`**：マクロ・電子署名・未対応オブジェクトを除いてパッケージを再構築し、JPEG/PNG/SVG メタデータも除去します。

詳細は [Security](docs/SECURITY.md#sanitizing) を参照してください。

## 制限事項

- **レイアウト再現性**：ページレイアウトは Word / PowerPoint に近似しますがピクセル完全一致ではありません。特にフォント未導入環境では改行・改ページ位置が変化します。
- **旧バイナリ形式**：`.doc` は本文・表・ヘッダー・フッター・脚注・直接適用書式を復元します（スタイル・画像は非対応）。`.ppt` はテキスト・表・主要画像を復元します（マスター・スライドデザインは非対応）。
- **メモリ特性**：通常の保存時はシート全体をメモリへ展開します。大量行の入出力には `StreamingXLSXReader` / `StreamingXLSXWriter` を利用してください。
- **Office 実機検証範囲**：[Office for Mac 16 検証](docs/CONFORMANCE.md#files-opened-in-office)は Word / Excel / PowerPoint の自動開閉検査と一部視覚確認に限定されます。Windows 版・Web 版・モバイル版 Office は未検証です。
- **プラットフォーム検証範囲**：自動テストは macOS・Linux（x86-64）・Windows（x86-64）・WebAssembly・iOS シミュレータで実行しています。iOS・tvOS・watchOS・visionOS の実機ターゲットはコンパイル検証のみです。
- **WebAssembly**：ファイル I/O は非対応のため `Data` 経由で入出力し、[1 MB 以上のスタック](docs/COMPATIBILITY.md#platforms)を割り当ててください。
- **第三者監査**：暗号実装およびサニタイザーは外部の第三者セキュリティ監査を受けていません（詳細は [Security](docs/SECURITY.md) 参照）。

## ドキュメント

[API Guide](docs/SwiftOffice.md) · [Architecture](docs/ARCHITECTURE.md) · [Compatibility](docs/COMPATIBILITY.md) · [Rendering](docs/Rendering.md) · [Security](docs/SECURITY.md) · [Standards](docs/CONFORMANCE.md) · [Benchmarks](docs/BENCHMARKS.md) · [Verification](docs/Verification.md) · [Changelog](CHANGELOG.md)（英語）

## コントリビューション・ライセンス

Issue 報告・Pull Request は日本語・英語いずれでも歓迎します。[CONTRIBUTING.md](.github/CONTRIBUTING.md) を参照してください。脆弱性は [SECURITY.md](SECURITY.md) の非公開窓口へご報告ください。

[MIT License](LICENSE) · [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
