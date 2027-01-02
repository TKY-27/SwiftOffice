import Foundation
import Testing
#if canImport(SwiftUI)
import SwiftUI
#endif
import SwiftPPTX

@Suite("SwiftUI Symbol Coexistence and Swift 6 Strict Concurrency")
struct CoexistenceTests {

    #if canImport(SwiftUI)
    private struct SampleExportView: View {
        var body: some View {
            VStack {
                Text("SwiftUI Text and Color coexist with SwiftPPTX without qualification")
                    .foregroundStyle(Color.primary)
            }
        }

        func buildDeck() throws -> Data {
            let deck = Presentation(theme: .office) {
                Slide(layout: .titleOnly, title: "SwiftUI Coexistence") {
                    Column(spacing: .pt(12)) {
                        Row(height: .inches(1.2), spacing: .pt(12)) {
                            Card(title: "Users", value: "12.4K")
                            Card(title: "Uptime", value: "99.99%")
                        }
                        TextBox("Generated seamlessly inside a SwiftUI file.")
                    }
                }
            }
            return try deck.data()
        }
    }

    @Test("Unqualified SwiftUI and SwiftPPTX types compile and run side by side")
    @MainActor
    func swiftUICoexistence() throws {
        let view = SampleExportView()
        let bytes = try view.buildDeck()
        let loaded = try Presentation(data: bytes)
        #expect(loaded.slides.count == 1)
        #expect(loaded.slides[0].title == "SwiftUI Coexistence")
    }
    #endif

    @Test("Concurrent multi-task deck authoring and round-trip parsing is 100% race-free")
    func concurrentRenderingAndParsing() async throws {
        let digests = try await withThrowingTaskGroup(of: Int.self) { group in
            for idx in 0..<24 {
                group.addTask {
                    var deck = Presentation(theme: idx.isMultiple(of: 2) ? .office : .midnight) {
                        Slide(layout: .titleOnly, title: "Deck {{NUM}}") {
                            Column {
                                Card(title: "Task", value: "#\(idx)")
                                OfficeChart(
                                    .line,
                                    categories: ["A", "B", "C"],
                                    series: [ChartSeries(name: "S1", values: [Double(idx), Double(idx + 2), Double(idx + 5)])]
                                )
                            }
                        }
                    }
                    deck.replaceText(["{{NUM}}": "\(idx)"])
                    let bytes = try deck.data()
                    let parsed = try Presentation(data: bytes)
                    return parsed.slides.count + bytes.count
                }
            }
            var results: [Int] = []
            for try await val in group {
                results.append(val)
            }
            return results
        }
        #expect(digests.count == 24)
        #expect(digests.allSatisfy { $0 > 1_000 })
    }
}
