import Foundation

/// A file from the folder `Fixtures`. Its place in the sources is known on WebAssembly too, which has no bundles.
func fixtureData(_ path: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(path)"))
}
