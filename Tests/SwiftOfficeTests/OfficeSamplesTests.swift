import Foundation
import SwiftOffice
import Testing

@Suite("Files that use every feature")
struct OfficeSamplesTests {
    /// Every file opens again. With `SWIFTOFFICE_SAMPLES` set to a folder, the files stay there for `Scripts/validate-openxml`.
    @Test("Every sample is written, sanitized, converted and opened again")
    func writesSamples() throws {
        #if os(WASI) // There are no threads.
        for (_, data) in try OfficeSamples.files() { _ = try OfficeDocument(data: data) }
        #else
        let kept = ProcessInfo.processInfo.environment["SWIFTOFFICE_SAMPLES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        nonisolated(unsafe) var result: Result<Void, any Error>?
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = Result {
                for (name, data) in try OfficeSamples.files() {
                    _ = try OfficeDocument(data: data)
                    guard let kept else { continue }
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
    static func files() throws -> [(name: String, data: Data)] {
        var documents = word().map { ("word-\($0.0)", OfficeDocument($0.1)) }
        documents += try excel().map { ("excel-\($0.0)", OfficeDocument($0.1)) }
        documents += powerPoint().map { ("powerpoint-\($0.0)", OfficeDocument($0.1)) }
        var files = [("excel-streamed.xlsx", try streamed())]
        for (name, document) in documents {
            let type = document.variant.rawValue
            let data = try document.data()
            files.append(("\(name).\(type)", data))
            var edited = try OfficeDocument(data: data)
            edited.replaceText("a", with: "ä & <b>")
            files.append(("\(name)-edited.\(type)", try edited.data()))
            files.append(("\(name)-sanitized.\(type)", try edited.sanitized(options: .strict).document.data()))
            files.append(("\(name)-rebuilt.\(type)", try edited.sanitized(options: .maximum).document.data()))
            let base = document.format
            let open: OfficeSaveFormat = base == .word ? .odt : base == .spreadsheet ? .ods : .odp
            guard let saved = OfficeSaveFormat(rawValue: base.rawValue) else { continue }
            let converted = try OfficeDocument(data: document.convertData(to: open)).convertData(to: saved)
            files.append(("\(name)-opendocument.\(base.rawValue)", converted))
        }
        return files
    }
}
