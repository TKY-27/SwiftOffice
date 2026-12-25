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

/// The first number above `numbers`. Files hold any number: those near the end of what fits into an identifier are
/// passed over, which leaves room for the numbers to come.
package func nextNumber(after numbers: some Sequence<Int>) -> Int {
    numbers.reduce(0) { $1 < Int(Int32.max) / 2 ? max($0, $1) : $0 } + 1
}

extension Data {
    @inline(__always)
    package func withTypedUnsafeBytes<R, E: Error>(
        _ body: (UnsafeRawBufferPointer) throws(E) -> R
    ) throws(E) -> R {
        let outcome: Result<R, E> = self.withUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) -> Result<R, E> in
            do throws(E) {
                return .success(try body(rawBuffer))
            } catch {
                return .failure(error)
            }
        }
        return try outcome.get()
    }

    @inline(__always)
    package mutating func withTypedUnsafeMutableBytes<R, E: Error>(
        _ body: (UnsafeMutableRawBufferPointer) throws(E) -> R
    ) throws(E) -> R {
        let outcome: Result<R, E> = self.withUnsafeMutableBytes { (rawBuffer: UnsafeMutableRawBufferPointer) -> Result<R, E> in
            do throws(E) {
                return .success(try body(rawBuffer))
            } catch {
                return .failure(error)
            }
        }
        return try outcome.get()
    }
}

extension Array where Element == UInt8 {
    @inline(__always)
    package func withTypedUnsafeBytes<R, E: Error>(
        _ body: (UnsafeRawBufferPointer) throws(E) -> R
    ) throws(E) -> R {
        let outcome: Result<R, E> = self.withUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) -> Result<R, E> in
            do throws(E) {
                return .success(try body(rawBuffer))
            } catch {
                return .failure(error)
            }
        }
        return try outcome.get()
    }

    @inline(__always)
    package mutating func withTypedUnsafeMutableBytes<R, E: Error>(
        _ body: (UnsafeMutableRawBufferPointer) throws(E) -> R
    ) throws(E) -> R {
        let outcome: Result<R, E> = self.withUnsafeMutableBytes { (rawBuffer: UnsafeMutableRawBufferPointer) -> Result<R, E> in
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
