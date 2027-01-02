import Foundation
import SwiftOffice
import Testing

@Suite("Files that use every feature")
struct OfficeSamplesTests {
    /// Every file opens again. With `SWIFTOFFICE_SAMPLES` set to a folder, the files stay there for `Scripts/validate-openxml`.
    @Test("Every sample is written, sanitized, converted and opened again")
    func writesSamples() throws {
        #if os(WASI) // There are no threads.
        try OfficeSamples.forEachFile { _, data in _ = try OfficeDocument(data: data) }
        #else
        let kept = ProcessInfo.processInfo.environment["SWIFTOFFICE_SAMPLES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        nonisolated(unsafe) var result: Result<Void, any Error>?
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = Result {
                try OfficeSamples.forEachFile { name, data in
                    _ = try OfficeDocument(data: data)
                    guard let kept else { return }
                    try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
                    try data.write(to: kept.appendingPathComponent(name))
                }
            }
            done.signal()
        }
        #if DEBUG
        thread.stackSize = 4 * 1024 * 1024 // Frames are several times larger without optimization.
        #else
        thread.stackSize = 512 * 1024
        #endif
        thread.start()
        done.wait()
        try result?.get()
        #endif
    }
}

extension OfficeSamples {
    /// All samples, and what sanitizing, reopening with an edit, and a round trip through OpenDocument make of them.
    static func forEachFile(_ verify: (String, Data) throws -> Void) throws {
        func emit(_ name: String, _ document: OfficeDocument) throws {
            let type = document.variant.rawValue
            let data = try document.data()
            try verify("\(name).\(type)", data)
            var edited = try OfficeDocument(data: data)
            edited.replaceText("a", with: "ä & <b>")
            try verify("\(name)-edited.\(type)", edited.data())
            try verify("\(name)-sanitized.\(type)", edited.sanitized(options: .strict).document.data())
            try verify("\(name)-rebuilt.\(type)", edited.sanitized(options: .maximum).document.data())
            let base = document.format
            let open: OfficeSaveFormat = base == .word ? .odt : base == .spreadsheet ? .ods : .odp
            let saved = try #require(OfficeSaveFormat(rawValue: base.rawValue))
            let converted = try OfficeDocument(data: document.convertData(to: open)).convertData(to: saved)
            try verify("\(name)-opendocument.\(base.rawValue)", converted)
        }

        try verify("excel-streamed.xlsx", streamed())
        for (name, doc) in word() { try emit("word-\(name)", OfficeDocument(doc)) }
        for (name, book) in try excel() { try emit("excel-\(name)", OfficeDocument(book)) }
        for (name, deck) in powerPoint() { try emit("powerpoint-\(name)", OfficeDocument(deck)) }
    }
}
