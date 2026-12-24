import CFuzzer
import Foundation

let targets: [String: (Data) -> Void] = [
    "document": fuzzDocument, "archive": fuzzArchive, "inflate": fuzzInflate, "xml": fuzzXML,
    "image": fuzzImage, "font": fuzzFont, "text": fuzzText
]

let name = ProcessInfo.processInfo.environment["FUZZ_TARGET"] ?? ""
guard let target = targets[name] else {
    fatalError("Set FUZZ_TARGET to one of \(targets.keys.sorted().joined(separator: ", "))")
}

#if LIBFUZZER
// Names the target by environment, because libFuzzer starts itself again with the same arguments.
var count = CommandLine.argc
var arguments: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>? = CommandLine.unsafeArgv
exit(LLVMFuzzerRunDriver(&count, &arguments) { bytes, size in
    target(Data(bytes: bytes!, count: size))
    return 0
})
#else
// Without libFuzzer, run each file or folder once: to debug a crash on any platform, and to measure coverage.
setvbuf(stdout, nil, _IOLBF, 0)
for argument in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: argument)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: argument))?.sorted()
    for file in names?.map({ url.appendingPathComponent($0) }) ?? [url] {
        print("run \(file.path)")
        let start = Date()
        target(try Data(contentsOf: file))
        let seconds = Date().timeIntervalSince(start)
        if seconds > 1 { print("slow \(seconds) s") }
    }
}
#endif
