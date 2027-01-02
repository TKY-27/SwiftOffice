import Foundation
import Testing

/// A file from the folder `Fixtures`. Its place in the sources is known on WebAssembly too, which has no bundles.
func fixtureData(_ path: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(path)"))
}

/// For tests that would never end without the limit that they cover.
#if os(WASI)
/// A time limit there always waits until it is over, because one thread runs both. The CI step has a limit instead.
let stopsEndlessLoops = ConditionTrait.enabled(if: true)
#else
let stopsEndlessLoops = TimeLimitTrait.timeLimit(.minutes(15))
#endif
