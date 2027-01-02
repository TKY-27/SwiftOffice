import Foundation

#if LIBFUZZER
@_cdecl("LLVMFuzzerTestOneInput")
public func testOneInput(_ bytes: UnsafePointer<UInt8>?, _ size: Int) -> Int32 {
    fuzzTarget(bytes.map { Data(bytes: $0, count: size) } ?? Data())
    return 0
}
#else
/// Without libFuzzer, runs each file or folder once: to debug a crash on any platform, and to measure coverage.
@main
enum Replay {
    static func main() throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        for argument in CommandLine.arguments.dropFirst() {
            let url = URL(fileURLWithPath: argument)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: argument))?.sorted()
            for file in names?.map({ url.appendingPathComponent($0) }) ?? [url] {
                print("run \(file.path)")
                let start = Date()
                fuzzTarget(try Data(contentsOf: file))
                let seconds = Date().timeIntervalSince(start)
                if seconds > 1 { print("slow \(seconds) s") }
            }
        }
    }
}
#endif
