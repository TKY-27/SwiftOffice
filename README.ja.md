# SwiftOffice

[English](README.md) | 日本語

Word、Excel、PowerPointのファイルを、Swiftだけで読み込み、編集、計算、変換、描画できるライブラリです。外部パッケージに依存せず、Officeのインストールも必要ありません。Appleプラットフォーム、Linux、Windows、WebAssemblyで動作します。コマンドラインツールと、C、Python、Node.js用のライブラリもあります。

![SwiftOfficeで描画したスライド。3つの数値、棒グラフ、表が並んでいる](docs/images/quickstart.png)

| Word | Excel |
|---|---|
| ![棒グラフの横に本文が回り込み、下に表がある報告書](docs/images/report.png) | ![数式、カラースケール、セルから作った棒グラフのある予算表](docs/images/budget.png) |

どれもSwiftOfficeで作成し、PNGに書き出したものです。プログラムはそれぞれ1つのファイルに収まっています（[スライド](Examples/Sources/QuickStart/QuickStart.swift)、[報告書と予算表](Examples/Sources/Gallery/Gallery.swift)）。

## できること

- **既存ファイルの編集**：文字の置き換え、セルの変更、スライドの結合ができます。変更していない内容は、SwiftOfficeが解釈しない要素も含めてそのまま残ります。詳しくは[保存時に保持される内容](docs/COMPATIBILITY.md#what-a-save-preserves)（英語）をご覧ください。
- **ブックの計算**：動的配列、`LAMBDA`、`XLOOKUP`、債券関数を含む450以上のExcel関数を計算できます。
- **Officeなしでの描画**：PDF、SVG、PNG、JPEG、HTML、Markdownに書き出せます。
- **形式の変換**：`.doc`、`.xls`、`.ppt`、`.xlsb`、OpenDocument、CSVを読み込み、OOXML、OpenDocument、CSVで保存できます。
- **信頼できないファイルへの備え**：すべての読み込み処理で、サイズ、階層の深さ、メモリ量を制限しています。マクロは実行せず、外部リンクにもアクセスしません。
- **保護されたファイルの処理**：パスワード付き文書の読み書き、デジタル署名の検証、メタデータ・マクロ・外部リンクの除去ができます。

## インストール

Swift 6.0以降が必要です。macOS 14、iOS 17、tvOS 17、watchOS 10、visionOS 1、Linux、Windows、WASIに対応しています。Linuxでは先にzlibのヘッダーを入れてください（`apt-get install zlib1g-dev`）。現在のコードにはまだリリースタグがないため、`main`ブランチを指定してください。

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftOffice.git", branch: "main")
]
```

すべての形式を扱う場合は、ターゲットに`SwiftOffice`を追加します。必要な形式だけなら、`SwiftDOCX`、`SwiftXLSX`、`SwiftPPTX`を個別に追加できます。

## Swiftから使う

テンプレートに値を入れて書き出す例です。

```swift
import SwiftOffice

var document = try OfficeDocument(contentsOf: template)
print(document.placeholders())
document.replaceText(["{{CAMPUS}}": "North"])
try document.write(to: output.appendingPathComponent("report-north.pptx"))
try document.export(.pdf).write(to: output.appendingPathComponent("report-north.pdf"))
```

ブックを作成して計算する例です。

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

大きなブックを1行ずつ読み込む例です。

```swift
let reader = try StreamingXLSXReader(url: url)
for try await row in try reader.rows(ofSheetAt: 0) {
    print(row.rowIndex, row.value(atColumn: 1))
}
```

暗号化、サニタイズ、文書の比較と検証については[APIガイド](docs/SwiftOffice.md)をご覧ください。実行できるプログラムは[Examples](Examples)にあります。

## コマンドラインから使う

```bash
swift build -c release --product swiftoffice

swiftoffice convert report.docx -o report.pdf
swiftoffice text slides.pptx --markdown
swiftoffice recalc budget.xlsx -o budget.xlsx
swiftoffice placeholders letter.docx
swiftoffice replace letter.docx -o out.docx --set "{{NAME}}=Aiko"
swiftoffice export slides.pptx -o slide.png
swiftoffice diff old.xlsx new.xlsx
```

すべてのコマンドは`swiftoffice --help`で確認できます。`-`を指定すると、標準入力から読み込み、標準出力に書き出せます。

## C、Python、Node.jsから使う

リリースでは、次の環境向けに、コマンドラインツールとCライブラリのアーカイブ、Python wheel、npmパッケージを配布します。Swiftのインストールは必要ありません。

| 環境 | プロセッサ | 別途必要なもの |
|---|---|---|
| macOS 14以降 | arm64、x86-64 | |
| glibc 2.35以降のLinux（Ubuntu 22.04など） | arm64、x86-64 | zlib、libgcc、libstdc++ |
| Windows（Windows Server 2022で確認） | x86-64 | [Microsoft Visual C++ランタイム](https://aka.ms/vs/17/release/vc_redist.x64.exe) |

それ以外の環境やソースから使う場合は、`swift build -c release --product SwiftOfficeC`でビルドし、`SWIFTOFFICE_LIB_PATH`にそのパスを指定してください。

| 言語 | パッケージ | 特徴 |
|---|---|---|
| C99 | [`swiftoffice.h`](Sources/SwiftOfficeC/include/swiftoffice.h) | 不透明ハンドル、ステータスコード、スレッドごとのエラーメッセージ |
| Python | [`Bindings/Python`](Bindings/Python) | `with`で開く`Document`、標準ライブラリの`ctypes`を使用、型情報付き |
| Node.js | [`Bindings/Node`](Bindings/Node) | Node-APIで動作する`Document`、`using`または`close()`で解放、TypeScriptの型定義付き |

## 対応形式

| | 読み込み | 書き込み |
|---|---|---|
| Word | `.docx` `.docm` `.dotx` `.dotm` `.doc` `.odt` | `.docx` `.docm` `.dotx` `.dotm` `.odt` |
| Excel | `.xlsx` `.xlsm` `.xltx` `.xltm` `.xlsb` `.xls` `.ods` `.csv` `.tsv` | `.xlsx` `.xlsm` `.xltx` `.xltm` `.ods` `.csv` `.tsv` |
| PowerPoint | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.ppt` `.odp` | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.odp` |
| 書き出し専用 | | PDF、SVG、PNG、JPEG、HTML、Markdown、テキスト |

マクロを含むファイルは、明示的に許可した場合だけ開けます。形式とプラットフォームごとの制限は[互換性](docs/COMPATIBILITY.md)（英語）にまとめています。

## 使う前に知っておくこと

- ページのレイアウトはWordやPowerPointに近いものの、同一ではありません。特にフォントがない環境では、改行や改ページの位置が変わることがあります。
- `.doc`からは文字、表、ヘッダー、フッター、脚注と、文字に直接付けた書式を取り込みます。`.ppt`からはスライドの文字、表、ほとんどの画像を取り込みます。スタイル、スライドのデザイン、`.doc`の画像は取り込みません。
- 保存時にはシート全体をメモリに読み込みます。`StreamingXLSXReader`での読み込みでは、その必要はありません。
- 保存したファイルをMicrosoft Officeで網羅的に開く確認はしていません。確認にはLibreOffice、公式スキーマ、ほかのライブラリを使っています。
- macOS、Linux（Intel版）、Windows、WebAssemblyでは変更のたびに、iOSシミュレータではマージのたびにテストを実行しています。iOS、tvOS、watchOS、visionOSの実機向けはビルドの確認だけで、実機でのテストは行っていません。
- WebAssemblyではファイルを直接開いたり保存したりできません。`Data`で読み書きしてください。また、[1 MBのスタック](docs/COMPATIBILITY.md#platforms)が必要です。
- 暗号処理とサニタイズ機能は、第三者による監査を受けていません。詳しくは[セキュリティ](docs/SECURITY.md)（英語）をご覧ください。

## 関連資料

[設計](docs/ARCHITECTURE.md) · [互換性](docs/COMPATIBILITY.md) · [描画](docs/Rendering.md) · [セキュリティ](docs/SECURITY.md) · [標準規格](docs/CONFORMANCE.md) · [ベンチマーク](docs/BENCHMARKS.md) · [変更履歴](CHANGELOG.md)（いずれも英語）

不具合の報告やプルリクエストは、日本語でも英語でも歓迎します。まず[コントリビューションガイド](.github/CONTRIBUTING.md)をご覧ください。セキュリティ上の問題は[非公開で報告](SECURITY.md)してください。

[MITライセンス](LICENSE)・[第三者の著作物に関する表示](THIRD_PARTY_NOTICES.md)
