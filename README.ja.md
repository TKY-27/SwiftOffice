# SwiftOffice

[English](README.md) | 日本語

SwiftOffice は外部依存ゼロで Office 文書および OpenDocument 文書の読み込み・作成・暗号化・数式再計算・無害化（CDR）・構造差分・署名検証・妥当性検査・描画を行う Swift 6 SDK、C99 共有ライブラリ (`libSwiftOfficeC`)、Python / Node.js バインディング、および CLI (`swiftoffice`) です。

## 対応フォーマット

| 分類 | 読み込み | 書き出し / 変換 |
|---|---|---|
| WordprocessingML | `.docx`, `.docm`, `.dotx`, `.dotm` | `.docx`, `.docm`, `.dotx`, `.dotm` |
| SpreadsheetML | `.xlsx`, `.xlsm`, `.xltx`, `.xltm` | `.xlsx`, `.xlsm`, `.xltx`, `.xltm` |
| PresentationML | `.pptx`, `.pptm`, `.potx`, `.potm`, `.ppsx`, `.ppsm` | `.pptx`, `.pptm`, `.potx`, `.potm`, `.ppsx`, `.ppsm` |
| OpenDocument 1.0–1.3 | `.odt`, `.ods`, `.odp` (1.0–1.3) | `.odt`, `.ods`, `.odp`（ODF 1.3 既定出力・`XFD1048576` スパース `.ods`・3D OpenFormula 対応） |
| 旧バイナリ形式 | `.doc` (`[MS-DOC]`), `.xls` (`[MS-XLS]` BIFF8 + `FILEPASS`), `.ppt` (`[MS-PPT]`), `.xlsb` (`[MS-XLSB]`) | OOXML / ODF / PDF / SVG / PNG / JPEG / HTML5 / CSV / TSV / Markdown / テキストへ変換 |
| 区切りテキスト | `.csv` (RFC 4180), `.tsv` | `.csv`, `.tsv`（数式インジェクション自動エスケープ） |
| 暗号化 OOXML | `[MS-OFFCRYPTO]` Agile v4.4 (AES-256-CBC / SHA-512) および Standard v2.2–4.2 (AES-ECB / SHA-1) | `[MS-OFFCRYPTO]` Agile v4.4 (AES-256-CBC / SHA-512) |
| 描画・数式出力 | — | ベクター PDF 1.4, SVG, PNG, JPEG, HTML5, Markdown, プレーンテキスト, JSON, OMML ↔ LaTeX / MathML |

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

パスワード付き文書の復号、プレースホルダ置換、数式再計算、クリーンルーム無害化（`.government` CDR）、XML-DSig 暗号署名検証、PDF / PNG 描画、暗号化変換まで単一の API で実行できます。

```swift
import SwiftOffice

var doc = try OfficeDocument(contentsOf: inputURL, password: "Secret!2026")
doc.replaceText(["{{CLIENT}}": "明石株式会社", "{{QUARTER}}": "第4四半期"])
doc.recalculate()

let cdrReport = doc.sanitize(options: .government)
let inspection = try OfficeDocument.inspect(data: try doc.data())
let pdf = try doc.export(.pdf)
let png = try doc.pages().page(at: 0).softwarePNGData(scale: 2.0)
let encrypted = try doc.convertData(to: .xlsx, password: "NextSecret!2026")
```

数百 MB 規模のワークブックは、64 KB チャンク駆動の `StreamingXLSXReader` と ZIP64 対応 `StreamingXLSXWriter` により O(1) メモリで行単位に処理できます。

```swift
import SwiftXLSX

let reader = try StreamingXLSXReader(url: largeWorkbookURL)
for try await row in try reader.rows(sheetIndex: 0) {
    print(row.rowIndex, row.value(atColumn: 1))
}
```

## 他言語バインディング (C99 / Node.js N-API / Python)

`swift build -c release --product SwiftOfficeC` で共有ライブラリ (`libSwiftOfficeC.dylib` / `libSwiftOfficeC.so` / `SwiftOfficeC.dll`) をビルドできます。

- **C99 (`swiftoffice.h`)**: `Sources/SwiftOfficeC/include/swiftoffice.h` にて不透明ハンドル `swiftoffice_doc_t`、OS ネイティブ TLS によるスレッドセーフなエラー保持 (`swiftoffice_last_error`)、および `_ex`（`allow_macros` 対応）を含むバイト列 API（検査・検証・テキスト抽出・置換・再計算・変換・暗号化・`.government` CDR・Myers LCS 差分・PDF/SVG/PNG 出力）を公開しています。
- **Node.js / TypeScript (インプロセス N-API / `process.dlopen`)**: `Bindings/Node` は `process.dlopen` を通じて `libSwiftOfficeC` をインプロセス Node-API アドオンとして直接ロードし、`allowMacros` や非ゼロ `byteOffset` を持つ `Buffer.subarray` / `Uint8Array` ビュー、`.d.ts` 型定義に対応します（外部 npm 依存ゼロ: `node --test Bindings/Node/test/swiftoffice.test.mjs`）。
- **Python (`ctypes` + Wheel)**: `Bindings/Python`（`pip install ./Bindings/Python`・`py.typed` 同梱）は標準ライブラリ `ctypes` のみで `libSwiftOfficeC` を呼び出し、`allow_macros` 制御に対応します（外部パッケージ依存ゼロ: `PYTHONPATH=Bindings/Python python3 -m unittest discover -s Bindings/Python/tests`）。

## CLI (`swiftoffice`)

各サブコマンドは `-`（標準入力）、`-o -`（標準出力）、および `--password <pw>`、`--password-stdin`、`--password-env <VAR>`、`SWIFTOFFICE_PASSWORD` に対応しています（`convert` は出力暗号化用に `--output-password <pw>`、`--output-password-stdin`、`--output-password-env <VAR>`、`SWIFTOFFICE_OUTPUT_PASSWORD` も指定可能です）。

```text
swiftoffice info [--json] [--password <pw>] [--password-stdin] [--allow-macros] <file|->
swiftoffice inspect [--json] [--password <pw>] [--password-stdin] <input|->
swiftoffice validate [--strict] [--json] [--password <pw>] [--password-stdin] [--allow-macros] <file|->...
swiftoffice recalc [--allow-macros] [--password <pw>] [--password-stdin] <input.xlsx|-> [-o <output.xlsx|->]
swiftoffice replace [--allow-macros] [--password <pw>] [--password-stdin] <input|-> -o <output|-> [--set KEY=VALUE ...] [--map-json <json>]
swiftoffice convert [--allow-macros] <input|-> -o <output|-> [--to <docx|xlsx|pptx|odt|ods|odp|csv|tsv|pdf|html|md|txt>] [--password-stdin] [--output-password <pw>] [--output-password-stdin]
swiftoffice encrypt [--allow-macros] <input|-> -o <output|-> (--password <pw> | --password-stdin | --password-env <VAR>)
swiftoffice decrypt [--allow-macros] <input|-> -o <output|-> (--password <pw> | --password-stdin | --password-env <VAR>)
swiftoffice sanitize [--profile <standard|strict|government>] [--json] [--password <pw>] [--password-stdin] <input|-> -o <output|->
swiftoffice diff [--json] [--exit-code] [--password <pw>] [--password-stdin] [--allow-macros] <left|-> <right|->
swiftoffice export [--allow-macros] <file|-> --format <pdf|svg|png|jpeg|html|md|txt|json|csv|tsv> [-o <path|->] [--page <n>] [--scale <n>] [--password-stdin]
swiftoffice text [--markdown] [--notes] [--password <pw>] [--password-stdin] [--allow-macros] <file|->
swiftoffice completions <zsh|bash|fish>
swiftoffice bench [--iterations <n>] [--json]
```

## アーキテクチャ

| ターゲット | 役割 |
|---|---|
| `SwiftOfficeCore` | ZIP/ZIP64、64 KB `StreamingZIPEntryStream`、`PureDeflateCodec` (RFC 1951/1950)、OLE2/CFB v3/v4、`[MS-OFFCRYPTO]` Agile v4.4 / Standard v2.2–4.2、OPC、ストリーミング XML、`SecurityLimits` |
| `SwiftOfficeRender` | 統合シーングラフ、OpenType CFF `'OTTO'` / TrueType `'glyf'`/`'ttcf'` フォントエンジン (`SFNTFontFace`, `CFFCharStringInterpreter`)、DrawingML・19種 ChartML、`[MS-EMF]`/`[MS-WMF]` `MetafileDecoder`、`SoftwareCanvas` アンチエイリアス描画、`PNGCodec`/`JPEGCodec`、SVG・PDF 1.4 |
| `SwiftDOCX` | WordprocessingML モデル、分割ラン対応テンプレート置換、変更履歴、コメント、脚注、ルビ、全19種 ECMA-376 §22.1 OMML AST + LaTeX パーサ (`toLaTeX`/`toMathML`)、マルチセクション組版 |
| `SwiftXLSX` | SpreadsheetML モデル、全456種 Excel 関数（全26種 債券・証券関数 `PRICE`, `YIELD`, `PRICEMAT`, `YIELDMAT`, `DURATION`, `MDURATION`, `COUP*`, `ODDF*`, `ODDL*`, `TBILL*` および `GROUPBY`, `PIVOTBY`, `LINEST`, `REGEX*` を含む）、`PivotTable`、`x14` スパークライン、O(1) 64 KB `StreamingXLSXReader` / ZIP64 `StreamingXLSXWriter`、和暦（元年）・`[DBNum1..3]` 書式 |
| `SwiftPPTX` | PresentationML モデル、マスター/レイアウト/テーマ継承、チャート、表、スライド結合、SmartArt `dsp:drawing` 描画、WCAG・構造検証 |
| `SwiftOffice` | 統合フォーマット自動判定（ネイティブ保存 `write(to:)` と変換 `convert(to:)`/`convertData(to:)` の分離）、旧バイナリ `.doc`/`.xls`/`.ppt`/`.xlsb` 読込、OpenDocument `.odt`/`.ods`/`.odp` 読み書き、`.government` クリーンルーム CDR `sanitize`、Myers LCS 構造差分 `diff`、RSA/ECDSA XML-DSig 暗号署名検証 `inspect` |
| `SwiftOfficeC` | C99 ABI (`swiftoffice.h`) および N-API ネイティブエントリ (`libSwiftOfficeC`) |
| `SwiftOfficeCLI` | `swiftoffice` コマンドライン実行ファイル |

## ドキュメント

- [アーキテクチャ](docs/ARCHITECTURE.md)
- [セキュリティと無害化 (CDR)](docs/SECURITY.md)
- [仕様準拠マトリクス](docs/CONFORMANCE.md)
- [ベンチマーク](docs/BENCHMARKS.md)
- [互換性マトリクス](docs/COMPATIBILITY.md)
- [描画・エクスポートガイド](docs/Rendering.md)
- [技術仕様書](docs/SPECIFICATION.md)
- [SwiftOffice API ガイド](docs/SwiftOffice.md)

## ライセンス

[MIT](LICENSE) — Copyright (c) 2026 TKY-27.
