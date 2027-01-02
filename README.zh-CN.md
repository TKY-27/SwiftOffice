# SwiftOffice

[English](README.md) | [日本語](README.ja.md) | 简体中文 | [한국어](README.ko.md)

[![CI](https://github.com/TKY-27/SwiftOffice/actions/workflows/ci.yml/badge.svg)](https://github.com/TKY-27/SwiftOffice/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/TKY-27/SwiftOffice)](https://github.com/TKY-27/SwiftOffice/releases/latest)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%20%7C%20iOS%20%7C%20Linux%20%7C%20Windows%20%7C%20WASI-blue.svg)](docs/COMPATIBILITY.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

纯 Swift 编写的 Office 文档库、命令行工具及 C99 / Python / Node.js SDK，支持读写、编辑、公式计算、格式转换与离线渲染 Word、Excel、PowerPoint、OpenDocument 和 CSV/TSV 文件。无任何外部 SwiftPM 依赖，无需安装 Microsoft Office。

![由 SwiftOffice 生成并渲染的 PowerPoint 幻灯片示例](docs/images/quickstart.png)

| Word | Excel |
|---|---|
| ![包含文字环绕、柱状图和表格的 Word 报告渲染示例](docs/images/report.png) | ![包含公式、色阶和条形图的 Excel 预算表渲染示例](docs/images/budget.png) |

以上示例均由 SwiftOffice 生成并渲染为 PNG：[QuickStart.swift](Examples/Sources/QuickStart/QuickStart.swift) · [Gallery.swift](Examples/Sources/Gallery/Gallery.swift)。

## 核心特性

- **原位编辑 OOXML**：替换文本、更新单元格、合并幻灯片时尽可能保留未修改的原始包部件；结构性变更或格式转换可能重写或省略不支持的元素，详见 [Round-Trip Preservation](docs/COMPATIBILITY.md#round-trip-preservation)。
- **Excel 公式引擎**：支持 450+ Excel 函数，涵盖动态数组、`LAMBDA`、`LET`、`XLOOKUP`、`TRIMRANGE`、`GETPIVOTDATA`、`FORECAST.ETS*` 及债券/财务函数。
- **跨平台离线渲染**：无需 Office 即可导出为 PDF、SVG、PNG、JPEG、HTML、Markdown 和纯文本，支持 PDF/A-2（2b/2u/2a）和带标签 PDF（PDF/UA-1）。
- **多格式转换**：支持读取 `.docx` / `.xlsx` / `.pptx`、旧版二进制格式（`.doc` / `.xls` / `.ppt` / `.xlsb`）、OpenDocument（`.odt` / `.ods` / `.odp`）与 CSV/TSV，并输出 OOXML（Transitional 与 Strict）、OpenDocument 和 CSV/TSV。
- **安全边界与解析限额**：通过 `SecurityLimits` 限制归档体积、XML 深度与放大攻击。永不执行宏，永不请求外部链接。处理不可信上传文件时请在外部实施进程隔离及内存/超时限制。
- **加密、数字签名与脱敏清理**：支持读写加密的 Office 与 OpenDocument 文档、校验与签发 OPC XMLDSig 数字签名，并清理元数据、批注、隐藏内容、外部链接与宏。

## 安装

需要 **Swift 6.0+**。支持 macOS 14+、iOS 17+、tvOS 17+、watchOS 10+、visionOS 1+、Linux、Windows 与 WebAssembly（WASI）。Linux 环境请先安装 zlib 开发头文件（`apt-get install zlib1g-dev`）。

### Swift Package Manager

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftOffice.git", from: "1.0.0")
]
```

在目标中添加 `SwiftOffice` 以使用全部格式，或按需单独引入 `SwiftDOCX`、`SwiftXLSX`、`SwiftPPTX`。执行 `swift package update SwiftOffice` 即可升级到最新兼容版本。

### Homebrew 与预编译发行包

```bash
# Homebrew（macOS / Linux）
brew install https://github.com/TKY-27/SwiftOffice/releases/latest/download/swiftoffice.rb

# 从源码构建 CLI
swift build -c release --product swiftoffice
```

预编译 CLI 压缩包、C99 动态库、Python wheel 与 Node.js 包均发布在 [GitHub Releases](https://github.com/TKY-27/SwiftOffice/releases/latest)，运行时无需安装 Swift。

## 快速开始

替换 `template.pptx` 中的占位符并导出更新后的演示文稿与 PDF：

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

构建并重算工作簿：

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

写入扁平 `Codable` 记录、按表头解码，并附带诊断信息转换为 ODS：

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

逐行流式读取大型工作簿：

```swift
let reader = try StreamingXLSXReader(url: url)
for try await row in try reader.rows(ofSheetAt: 0) {
    print(row.rowIndex, row.value(atColumn: 1))
}
```

加密、脱敏清理、差异对比与校验详见 [API Guide](docs/SwiftOffice.md)，完整示例见 [Examples](Examples)。

## 命令行工具

```bash
swiftoffice convert report.docx -o report.pdf
swiftoffice text slides.pptx --markdown
swiftoffice recalc budget.xlsx -o budget.xlsx
swiftoffice placeholders letter.docx
swiftoffice replace letter.docx -o out.docx --set "{{NAME}}=Aiko"
swiftoffice export slides.pptx -o slide.png
swiftoffice diff old.xlsx new.xlsx
```

运行 `swiftoffice --help` 或 `swiftoffice <command> --help` 查看全部选项。路径传入 `-` 可读写标准输入输出。

## C、Python 与 Node.js 绑定

三种语言共享 [GitHub Releases](https://github.com/TKY-27/SwiftOffice/releases/latest) 发布的同一个 `SwiftOfficeC` 原生库：

| 平台 | 架构 | 运行时依赖 |
|---|---|---|
| macOS 14+ | arm64, x86-64 | 无 |
| Linux（glibc 2.35+，如 Ubuntu 22.04+） | arm64, x86-64 | `zlib`, `libgcc`, `libstdc++` |
| Windows（已于 Windows Server 2022 验证） | x86-64 | [Microsoft Visual C++ 运行库](https://aka.ms/vs/17/release/vc_redist.x64.exe) |

| 语言 | 包目录 | 接口说明 |
|---|---|---|
| C99 | [`swiftoffice.h`](Sources/SwiftOfficeC/include/swiftoffice.h) | 不透明句柄、状态码与线程局部错误信息 |
| Python | [`Bindings/Python`](Bindings/Python) | 基于标准库 `ctypes` 的强类型 `Document` 上下文管理器 |
| Node.js | [`Bindings/Node`](Bindings/Node) | 同步 Node-API `Document`（支持 `using` / `close()`）及 TypeScript 类型声明 |

升级时直接安装最新发布的 wheel 或压缩包（`pip install --upgrade ./swiftoffice-*.whl` 或 `npm install ./swiftoffice-sdk-*.tgz`）。其他平台或从源码构建时，运行 `swift build -c release --product SwiftOfficeC` 并设置 `SWIFTOFFICE_LIB_PATH`。

使用同一发行版的 `SHA256SUMS.txt` 与 GitHub SLSA 构建证明校验下载文件：

```bash
asset=swiftoffice-1.0.0-macos-universal.tar.gz
awk -v file="$asset" '$2 == file' SHA256SUMS.txt | shasum -a 256 -c -
gh attestation verify "$asset" --repo TKY-27/SwiftOffice
```

## 支持格式

| 类型 | 读取 | 写入 |
|---|---|---|
| Word | `.docx` `.docm` `.dotx` `.dotm` `.doc` `.odt` | `.docx` `.docm` `.dotx` `.dotm` `.odt` |
| Excel | `.xlsx` `.xlsm` `.xltx` `.xltm` `.xlsb` `.xls` `.ods` `.csv` `.tsv` | `.xlsx` `.xlsm` `.xltx` `.xltm` `.ods` `.csv` `.tsv` |
| PowerPoint | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.ppt` `.odp` | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.odp` |
| 仅导出 | — | PDF, PDF/A-2, SVG, PNG, JPEG, HTML, Markdown, 纯文本 |

含宏文件需显式允许（`allowMacros: true` / `--allow-macros`）方可打开。各格式与平台细则见 [Compatibility](docs/COMPATIBILITY.md)。

## 脱敏清理（Sanitization）

`OfficeDocument.sanitize(options:)` 提供三种级别：

- **`.standard`**（默认）：清除元数据、批注与演讲者备注，接受 Word 修订；保留宏。
- **`.strict`**：额外移除外部链接、隐藏内容、派生缓存以及 JPEG/PNG/SVG 图片元数据；保留宏。
- **`.maximum`**：重建文件包并移除宏、数字签名与不支持的嵌入对象，同时清理 JPEG/PNG/SVG 元数据。

详见 [Security](docs/SECURITY.md#sanitizing)。

## 已知限制

- **排版差异**：页面布局接近 Word / PowerPoint 但非像素级一致，缺少字体时换行与分页可能偏移。
- **旧版二进制导入**：`.doc` 恢复正文、表格、页眉页脚、脚注及直接字符格式（不含样式与图片）；`.ppt` 恢复文本、表格与大部分图片（不含母版/版式样式）。
- **内存占用**：常规保存会将完整工作表载入内存；大文件请使用 `StreamingXLSXReader` / `StreamingXLSXWriter`。
- **Office 实测范围**：[Office for Mac 16 测试](docs/CONFORMANCE.md#files-opened-in-office)覆盖 Word / Excel / PowerPoint 的脚本打开校验与部分视觉抽检；Windows / Web / 移动端 Office 未测试。
- **平台测试范围**：自动化测试覆盖 macOS、Linux（x86-64）、Windows（x86-64）、WebAssembly 与 iOS 模拟器；iOS / tvOS / watchOS / visionOS 真机目标仅做编译验证。
- **WebAssembly**：不支持直接文件 I/O，请通过 `Data` 读写并分配至少 [1 MB 栈空间](docs/COMPATIBILITY.md#platforms)。
- **安全审计**：加密与清理模块尚未经过独立第三方安全审计，详见 [Security](docs/SECURITY.md)。

## 文档

[API Guide](docs/SwiftOffice.md) · [Architecture](docs/ARCHITECTURE.md) · [Compatibility](docs/COMPATIBILITY.md) · [Rendering](docs/Rendering.md) · [Security](docs/SECURITY.md) · [Standards](docs/CONFORMANCE.md) · [Benchmarks](docs/BENCHMARKS.md) · [Verification](docs/Verification.md) · [Changelog](CHANGELOG.md)

## 参与贡献与许可证

欢迎提交英文或日文 Issue 与 Pull Request，详见 [CONTRIBUTING.md](.github/CONTRIBUTING.md)。安全漏洞请通过 [SECURITY.md](SECURITY.md) 私密上报。

采用 [MIT 许可证](LICENSE) 发布，第三方声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
