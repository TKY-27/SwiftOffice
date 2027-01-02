# SwiftOffice

[English](README.md) | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | 한국어

[![CI](https://github.com/TKY-27/SwiftOffice/actions/workflows/ci.yml/badge.svg)](https://github.com/TKY-27/SwiftOffice/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/TKY-27/SwiftOffice)](https://github.com/TKY-27/SwiftOffice/releases/latest)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%20%7C%20iOS%20%7C%20Linux%20%7C%20Windows%20%7C%20WASI-blue.svg)](docs/COMPATIBILITY.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

Word, Excel, PowerPoint, OpenDocument, CSV/TSV 문서를 순수 Swift로 읽기·편집·수식 계산·변환·렌더링하는 라이브러리, CLI 및 C99 / Python / Node.js SDK입니다. 외부 SwiftPM 의존성과 Microsoft Office 설치가 필요하지 않습니다.

![SwiftOffice로 생성하고 렌더링한 PowerPoint 슬라이드 예시](docs/images/quickstart.png)

| Word | Excel |
|---|---|
| ![텍스트 줄바꿈, 세로 막대 차트, 표가 포함된 Word 보고서 렌더링](docs/images/report.png) | ![수식, 색조, 막대 차트가 포함된 Excel 예산표 렌더링](docs/images/budget.png) |

위 결과물은 SwiftOffice로 생성해 PNG로 렌더링했습니다: [QuickStart.swift](Examples/Sources/QuickStart/QuickStart.swift) · [Gallery.swift](Examples/Sources/Gallery/Gallery.swift).

## 주요 기능

- **OOXML 인플레이스 편집**: 텍스트 치환, 셀 수정, 슬라이드 병합 시 수정하지 않은 패키지 파트를 최대한 보존합니다. 구조 변경이나 포맷 변환 시 지원되지 않는 요소는 재구성되거나 생략될 수 있습니다([Round-Trip Preservation](docs/COMPATIBILITY.md#round-trip-preservation)).
- **Excel 수식 계산 엔진**: 동적 배열, `LAMBDA`, `LET`, `XLOOKUP`, `TRIMRANGE`, `GETPIVOTDATA`, `FORECAST.ETS*`, 채권·재무 함수를 포함해 450개 이상의 Excel 함수를 계산합니다.
- **오프라인 렌더링**: Microsoft Office 없이 모든 플랫폼에서 PDF, SVG, PNG, JPEG, HTML, Markdown, 일반 텍스트로 내보낼 수 있으며, PDF/A-2(2b/2u/2a)와 태그가 지정된 PDF(PDF/UA-1)를 지원합니다.
- **포맷 변환**: `.docx`, `.xlsx`, `.pptx`, 레거시 바이너리(`.doc`, `.xls`, `.ppt`, `.xlsb`), OpenDocument(`.odt`, `.ods`, `.odp`), CSV/TSV를 읽고 OOXML(Transitional / Strict), OpenDocument, CSV/TSV로 저장합니다.
- **보안 및 파서 한도**: `SecurityLimits`로 아카이브 크기, XML 중첩 깊이, 확장 폭탄을 제한합니다. 매크로는 실행하지 않으며 외부 링크에 접속하지 않습니다. 신뢰할 수 없는 업로드 파일은 외부에서 프로세스 격리와 메모리·시간 제한을 적용하세요.
- **암호화·전자서명·살균(Sanitization)**: 암호화된 Office/OpenDocument 문서 입출력, OPC XMLDSig 서명 검증 및 생성, 메타데이터·주석·숨김 콘텐츠·외부 링크·매크로 제거를 지원합니다.

## 설치

**Swift 6.0+**가 필요합니다. macOS 14+, iOS 17+, tvOS 17+, watchOS 10+, visionOS 1+, Linux, Windows, WebAssembly(WASI)를 지원합니다. Linux에서는 먼저 zlib 개발 헤더를 설치하세요(`apt-get install zlib1g-dev`).

### Swift Package Manager

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftOffice.git", from: "1.0.0")
]
```

전체 포맷이 필요하면 `SwiftOffice`를, 단일 포맷만 필요하면 `SwiftDOCX`, `SwiftXLSX`, `SwiftPPTX` 중 하나를 타깃에 추가하세요. 최신 호환 릴리스로 업데이트하려면 `swift package update SwiftOffice`를 실행합니다.

### Homebrew 및 사전 빌드 바이너리

```bash
# Homebrew (macOS / Linux)
brew install https://github.com/TKY-27/SwiftOffice/releases/latest/download/swiftoffice.rb

# 소스에서 CLI 빌드
swift build -c release --product swiftoffice
```

사전 빌드된 CLI 아카이브, C99 공유 라이브러리, Python wheel, Node.js 패키지는 [GitHub Releases](https://github.com/TKY-27/SwiftOffice/releases/latest)에서 받을 수 있으며 런타임에 Swift 설치가 필요하지 않습니다.

## 빠른 시작

`template.pptx`의 플레이스홀더를 치환하고 업데이트된 프레젠테이션과 PDF를 저장합니다.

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

통합 문서를 생성하고 수식을 재계산합니다.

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

플랫 `Codable` 레코드를 시트에 기록하고 헤더 기준으로 디코딩한 뒤 경고와 함께 ODS로 변환합니다.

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

대용량 통합 문서를 한 행씩 스트리밍으로 읽습니다.

```swift
let reader = try StreamingXLSXReader(url: url)
for try await row in try reader.rows(ofSheetAt: 0) {
    print(row.rowIndex, row.value(atColumn: 1))
}
```

암호화, 살균, 비교, 검증은 [API Guide](docs/SwiftOffice.md)를, 실행 예제는 [Examples](Examples)를 참고하세요.

## 명령줄(CLI)

```bash
swiftoffice convert report.docx -o report.pdf
swiftoffice text slides.pptx --markdown
swiftoffice recalc budget.xlsx -o budget.xlsx
swiftoffice placeholders letter.docx
swiftoffice replace letter.docx -o out.docx --set "{{NAME}}=Aiko"
swiftoffice export slides.pptx -o slide.png
swiftoffice diff old.xlsx new.xlsx
```

전체 옵션은 `swiftoffice --help` 또는 `swiftoffice <command> --help`로 확인할 수 있으며, `-`를 지정하면 표준 입출력을 사용합니다.

## C, Python, Node.js 바인딩

세 언어 모두 [GitHub Releases](https://github.com/TKY-27/SwiftOffice/releases/latest)에 포함된 단일 `SwiftOfficeC` 네이티브 라이브러리를 공유합니다.

| 플랫폼 | 아키텍처 | 런타임 요구 사항 |
|---|---|---|
| macOS 14+ | arm64, x86-64 | 없음 |
| Linux (glibc 2.35+, 예: Ubuntu 22.04+) | arm64, x86-64 | `zlib`, `libgcc`, `libstdc++` |
| Windows (Windows Server 2022 검증) | x86-64 | [Microsoft Visual C++ 재배포 가능 패키지](https://aka.ms/vs/17/release/vc_redist.x64.exe) |

| 언어 | 패키지 | 인터페이스 |
|---|---|---|
| C99 | [`swiftoffice.h`](Sources/SwiftOfficeC/include/swiftoffice.h) | 불투명 핸들, 상태 코드, 스레드 로컬 오류 메시지 |
| Python | [`Bindings/Python`](Bindings/Python) | 표준 라이브러리 `ctypes` 기반 타입 지원 `Document` 컨텍스트 매니저 |
| Node.js | [`Bindings/Node`](Bindings/Node) | 동기 Node-API `Document`(`using` / `close()` 지원) 및 TypeScript 타입 선언 |

업그레이드 시 최신 릴리스의 wheel 또는 tarball을 설치하세요(`pip install --upgrade ./swiftoffice-*.whl` 또는 `npm install ./swiftoffice-sdk-*.tgz`). 기타 플랫폼이나 소스에서 직접 빌드할 때는 `swift build -c release --product SwiftOfficeC` 후 `SWIFTOFFICE_LIB_PATH`를 지정합니다.

동일 릴리스의 `SHA256SUMS.txt`와 GitHub SLSA 빌드 증명으로 아티팩트를 검증할 수 있습니다.

```bash
asset=swiftoffice-1.0.0-macos-universal.tar.gz
awk -v file="$asset" '$2 == file' SHA256SUMS.txt | shasum -a 256 -c -
gh attestation verify "$asset" --repo TKY-27/SwiftOffice
```

## 지원 포맷

| 구분 | 읽기 | 쓰기 |
|---|---|---|
| Word | `.docx` `.docm` `.dotx` `.dotm` `.doc` `.odt` | `.docx` `.docm` `.dotx` `.dotm` `.odt` |
| Excel | `.xlsx` `.xlsm` `.xltx` `.xltm` `.xlsb` `.xls` `.ods` `.csv` `.tsv` | `.xlsx` `.xlsm` `.xltx` `.xltm` `.ods` `.csv` `.tsv` |
| PowerPoint | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.ppt` `.odp` | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.odp` |
| 내보내기 전용 | — | PDF, PDF/A-2, SVG, PNG, JPEG, HTML, Markdown, 일반 텍스트 |

매크로 포함 파일은 명시적 허용(`allowMacros: true` / `--allow-macros`)이 필요합니다. 세부 사항은 [Compatibility](docs/COMPATIBILITY.md)를 참고하세요.

## 살균(Sanitization)

`OfficeDocument.sanitize(options:)`는 세 가지 프로필을 제공합니다.

- **`.standard`**(기본값): 메타데이터, 메모, 발표자 노트를 제거하고 Word 변경 내용을 수락합니다. 매크로는 유지합니다.
- **`.strict`**: 외부 링크, 숨김 콘텐츠, 파생 캐시, JPEG/PNG/SVG 이미지 메타데이터를 추가로 제거합니다. 매크로는 유지합니다.
- **`.maximum`**: 매크로, 전자서명, 미지원 개체를 제외하고 패키지를 재구성하며 JPEG/PNG/SVG 메타데이터를 제거합니다.

자세한 내용은 [Security](docs/SECURITY.md#sanitizing)를 참고하세요.

## 제한 사항

- **레이아웃 차이**: 페이지 레이아웃은 Word/PowerPoint와 유사하지만 픽셀 단위로 동일하지 않으며, 폰트가 없으면 줄바꿈과 페이지 나누기가 달라질 수 있습니다.
- **레거시 바이너리 가져오기**: `.doc`는 본문·표·머리글·바닥글·각주·직접 서식을 복원합니다(스타일·이미지 제외). `.ppt`는 텍스트·표·대부분의 이미지를 복원합니다(마스터/슬라이드 디자인 제외).
- **메모리 사용**: 일반 저장은 전체 워크시트를 메모리에 적재합니다. 대용량 파일에는 `StreamingXLSXReader` / `StreamingXLSXWriter`를 사용하세요.
- **Office 테스트 범위**: [Office for Mac 16 검증](docs/CONFORMANCE.md#files-opened-in-office)은 Word/Excel/PowerPoint의 스크립트 열기 검사와 일부 시각 점검에 한정됩니다. Windows/웹/모바일 Office는 미검증입니다.
- **플랫폼 테스트 범위**: 자동 테스트는 macOS, Linux(x86-64), Windows(x86-64), WebAssembly, iOS 시뮬레이터에서 실행됩니다. iOS/tvOS/watchOS/visionOS 실기기 타깃은 컴파일만 검증합니다.
- **WebAssembly**: 파일 I/O를 지원하지 않으므로 `Data`로 입출력하고 최소 [1 MB 스택](docs/COMPATIBILITY.md#platforms)을 할당하세요.
- **외부 보안 감사**: 암호화 및 살균 기능은 독립 제3자 감사를 받지 않았습니다([Security](docs/SECURITY.md)).

## 문서

[API Guide](docs/SwiftOffice.md) · [Architecture](docs/ARCHITECTURE.md) · [Compatibility](docs/COMPATIBILITY.md) · [Rendering](docs/Rendering.md) · [Security](docs/SECURITY.md) · [Standards](docs/CONFORMANCE.md) · [Benchmarks](docs/BENCHMARKS.md) · [Verification](docs/Verification.md) · [Changelog](CHANGELOG.md)

## 기여 및 라이선스

이슈 및 Pull Request는 영어 또는 일본어로 환영합니다([CONTRIBUTING.md](.github/CONTRIBUTING.md)). 보안 취약점은 [SECURITY.md](SECURITY.md)를 통해 비공개로 제보해 주세요.

[MIT License](LICENSE) · [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
