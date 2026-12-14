# Benchmarks

SwiftOffice ships a deterministic, self-contained benchmark suite in `swiftoffice bench` (`Sources/SwiftOfficeCLI/CLIEnterpriseCommands.swift`) covering spreadsheet dependency-graph recalculation, surgical WordprocessingML template substitution, and multi-slide PresentationML vector rendering.

## Reproducing Benchmarks

Build in release configuration and run `swiftoffice bench`:

```bash
swift build -c release
.build/release/swiftoffice bench --iterations 5 --json
```

## Built-In Workloads

| Workload | Description | Median Latency (Release, Apple Silicon) |
|---|---|---|
| `xlsx_recalc_10k_dag` | Build and evaluate a 2,500-row, 10,000-cell formula DAG (`B*1.1`), full-column `SUM(C1:Z20000)`, and 250 exact `VLOOKUP` queries | ~21.2 ms |
| `docx_template_replace_20keys` | Simultaneous 20-placeholder `TemplateReplacementPlan` substitution and full `.docx` re-serialization across a multi-paragraph Word document | ~0.91 ms |
| `pptx_10slides_svg_and_pdf` | Paginate a 10-slide presentation (shapes, text, and geometry) and render both standalone SVG and multi-page vector PDF 1.4 | ~2.53 ms |

## Streaming & Memory Complexity

- **O(1) 64 KB `StreamingXLSXReader`**: `StreamingRowStream` decompresses `xl/worksheets/sheetN.xml` via a fixed 64 KB `StreamingZIPEntryStream` window (`for try await row in try reader.rows(sheetIndex: 0)`), keeping resident row memory proportional to a single row plus the shared string table rather than the full uncompressed XML DOM.
- **O(1) ZIP64 `StreamingXLSXWriter`**: Streams `<row>` fragments directly through a single deflate compressor to an output sink or file descriptor without buffering worksheet XML in RAM, emitting 64-bit ZIP64 data descriptors automatically when archive or entry sizes exceed 4 GiB.
- **Sparse `XFD1048576` ODF `.ods`**: `ODSContentWriter` encodes unpopulated row and column spans with `table:number-rows-repeated` and `table:number-columns-repeated`, serializing a full `1,048,576 x 16,384` sparse grid in under 5 KB (verified `< 50 KB` in `EnterpriseCDRSignatureDiffAndLegacyTests`).
- **Myers O(ND) LCS `diff`**: `MyersLCS.align` strips common prefixes and suffixes in O(N) before running shortest-edit-script alignment solely over the differing middle window, avoiding quadratic blowups on minor edits to large documents.
- **In-Process Node.js N-API (`process.dlopen`)**: Loading `libSwiftOfficeC` directly into the V8/Node.js process via Node-API eliminates child-process spawn and temporary-file overhead on per-document operations.
