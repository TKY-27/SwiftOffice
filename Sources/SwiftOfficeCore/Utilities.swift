import Foundation

@inline(__always)
package func clampedInt(_ value: Double, min lower: Int, max upper: Int, fallback: Int = 0) -> Int {
    guard value.isFinite else { return fallback }
    if lower >= upper { return upper }
    let r = value.rounded()
    if r <= Double(lower) { return lower }
    if r >= Double(upper) { return upper }
    return Int(r)
}

extension Data {
    @inline(__always)
    package func withTypedUnsafeBytes<R, E: Error>(
        _ body: (UnsafeRawBufferPointer) throws(E) -> R
    ) throws(E) -> R {
        let outcome: Result<R, E> = self.withUnsafeBytes { rawBuffer in
            do throws(E) {
                return .success(try body(rawBuffer))
            } catch {
                return .failure(error)
            }
        }
        return try outcome.get()
    }
}

extension String {
    @inline(__always)
    package mutating func withTypedUTF8<R, E: Error>(
        _ body: (UnsafeBufferPointer<UInt8>) throws(E) -> R
    ) throws(E) -> R {
        let outcome: Result<R, E> = self.withUTF8 { utf8Buffer in
            do throws(E) {
                return .success(try body(utf8Buffer))
            } catch {
                return .failure(error)
            }
        }
        return try outcome.get()
    }
}
