import CFuzzer
import Foundation

_ = fuzzTarget  // reports a wrong name before libFuzzer starts
#if LIBFUZZER
var count = CommandLine.argc
var arguments: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>? = CommandLine.unsafeArgv
exit(LLVMFuzzerRunDriver(&count, &arguments) { bytes, size in
    fuzzTarget(size == 0 ? Data() : Data(bytes: bytes!, count: size))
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
        fuzzTarget(try Data(contentsOf: file))
        let seconds = Date().timeIntervalSince(start)
        if seconds > 1 { print("slow \(seconds) s") }
    }
}
#endif
