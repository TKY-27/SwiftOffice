# SwiftOffice

外部依存ゼロで Office 文書の読み込み・作成・暗号化・数式再計算・無害化（CDR）・構造差分・検証・描画を行う Swift 6 SDK、C99 共有ライブラリ、Python / Node.js バインディング、および CLI です。

## 対応フォーマット

| 分類 | 読み込み | 書き出し / 変換 |
|---|---|---|
| WordprocessingML | `.docx`, `.docm`, `.dotx`, `.dotm` | `.docx`, `.docm`, `.dotx`, `.dotm` |
| SpreadsheetML | `.xlsx`, `.xlsm`, `.xltx`, `.xltm` | `.xlsx`, `.xlsm`, `.xltx`, `.xltm` |
| PresentationML | `.pptx`, `.pptm`, `.potx`, `.potm`, `.ppsx`, `.ppsm` | `.pptx`, `.pptm`, `.potx`, `.potm`, `.ppsx`, `.ppsm` |
| OpenDocument 1.2 / 1.3 | `.odt`, `.ods`, `.odp` | `.odt`, `.ods`, `.odp` |
| 旧バイナリ形式 | `.doc` (`[MS-DOC]`), `.xls` (`[MS-XLS]` BIFF8), `.ppt` (`[MS-PPT]`), `.xlsb` (`[MS-XLSB]`) | OOXML / ODF / PDF / CSV / TSV へ変換 |
| 区切りテキスト | `.csv` (RFC-4180), `.tsv` | `.csv`, `.tsv` |
| 暗号化 OOXML | `[MS-OFFCRYPTO]` Agile v4.4 (AES-256-CBC / SHA-512) および Standard v2.2–4.2 (AES-ECB / SHA-1) | Agile v4.4 (AES-256-CBC / SHA-512) |
| 描画・テキスト出力 | — | ベクター PDF 1.4, SVG, PNG, JPEG, HTML5, Markdown, プレーンテキスト, OMML → LaTeX / MathML |

## 動作要件

- Swift 6.0 以降（全公開型で `Sendable` Strict Concurrency 準拠）
- 対応環境: macOS 14+、iOS 17+、tvOS 17+、watchOS 10+、visionOS 1+、Linux (`x86_64` / `aarch64`)、Windows、`wasm32-unknown-wasi`
- 外部 Swift パッケージ依存ゼロ（`FoundationXML`・`FoundationNetworking` 不使用）

## クイックスタート (Swift)

`Package.swift` に追加します。

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftOffice.git", from: "1.0.0")
]
```

パスワード付き文書の復号、プレースホルダ置換、数式再計算、メタデータ無害化、PDF / PNG 描画、再暗号化まで単一の API で完結します。

```swift
import SwiftOffice

var doc = try OfficeDocument(contentsOf: inputURL, password: "Secret!2026")
doc.replaceText(["{{CLIENT}}": "明石株式会社", "{{QUARTER}}": "第4四半期"])
doc.recalculate()
_ = doc.sanitize(options: .government)

let pdf = try doc.export(.pdf)
let png = try doc.pages().page(at: 0).softwarePNGData(scale: 2.0)
let encrypted = try doc.data(password: "NextSecret!2026")
```

大容量ブックは `StreamingXLSXReader` / `StreamingXLSXWriter` で行単位の定数メモリ（O(1)）で処理できます。

## 他言語バインディング (C99 / Python / Node.js)

`swift build -c release --product SwiftOfficeC` で C99 共有ライブラリを生成できます。

- **C99 ヘッダ**: `Sources/SwiftOfficeC/include/swiftoffice.h`
- **Python (`ctypes`・外部依存ゼロ)**: `PYTHONPATH=Bindings/Python python3 -m unittest discover -s Bindings/Python/tests`
- **Node.js / TypeScript (ESM + `.d.ts`・外部依存ゼロ)**: `node --test Bindings/Node/test/swiftoffice.test.mjs`

## CLI (`swiftoffice`)

```text
swiftoffice info <file|-> [--password <pw>] [--json]
swiftoffice inspect <file|-> [--json]
swiftoffice validate <file|-> [--strict] [--password <pw>] [--json]
swiftoffice recalc <file.xlsx|-> [-o <out.xlsx|->]
swiftoffice replace <file|-> --find <k=v> [-o <out|->]
swiftoffice convert <input|-> -o <output> [--to <fmt>] [--password <pw>]
swiftoffice encrypt <input|-> -o <output|-> --password <pw>
swiftoffice decrypt <input|-> -o <output|-> --password <pw>
swiftoffice sanitize <input|-> -o <output|-> [--profile standard|strict|government] [--json]
swiftoffice diff <lhs> <rhs> [--json]
swiftoffice export <file|-> --format pdf|svg|png|jpeg|html|markdown|text [-o <out|->]
swiftoffice text <file|-> [--include-notes] [--password <pw>]
swiftoffice completions zsh|bash|fish
swiftoffice bench [--json]
```

## アーキテクチャ

| ターゲット | 役割 |
|---|---|
| `SwiftOfficeCore` | ZIP/ZIP64、`PureDeflateCodec` (RFC 1951/1950)、OLE2/CFB v3/v4、`[MS-OFFCRYPTO]` Agile / Standard 暗号、OPC、ストリーミング XML、`SecurityLimits` |
| `SwiftOfficeRender` | シーングラフ、DrawingML / ChartML、`[MS-EMF]`/`[MS-WMF]` `MetafileDecoder`、`SoftwareCanvas` アンチエイリアス描画、`JPEGCodec`、SVG・PDF 1.4 |
| `SwiftDOCX` | WordprocessingML モデル、分割ラン対応テンプレート置換、変更履歴、脚注、ルビ、OMML (`toLaTeX`/`toMathML`)、マルチセクション組版 |
| `SwiftXLSX` | SpreadsheetML モデル、300+ Excel 365 関数 (`GROUPBY`, `PIVOTBY`, `LINEST`, `REGEX*`, 統計分布, 証券関数)、`PivotTable`、`x14` スパークライン、`StreamingXLSXReader`/`Writer`、和暦（元年）・`[DBNum1..3]` 書式 |
| `SwiftPPTX` | PresentationML モデル、マスター/レイアウト/テーマ継承、チャート、表、スライド結合、ベクター描画 |
| `SwiftOffice` | 統合フォーマット自動判定、旧バイナリ `.doc`/`.xls`/`.ppt`/`.xlsb` 読込、OpenDocument `.odt`/`.ods`/`.odp` 読み書き、CDR 無害化 `sanitize`、構造差分 `diff`、XML-DSig 検証 `inspect` |
| `SwiftOfficeC` | C99 ABI (`swiftoffice.h`) |
| `SwiftOfficeCLI` | `swiftoffice` コマンドライン実行ファイル |

## ライセンス

[MIT](LICENSE) — Copyright (c) 2026 TKY-27.
