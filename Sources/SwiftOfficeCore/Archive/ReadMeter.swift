import Foundation

/// Counts the work of opening one file that its size does not bound: thousands of references can name the same part, and
/// comments can stay open over a whole document. The reader owns it, so a document that is open for long does not add up.
package final class ReadMeter: @unchecked Sendable {
    /// Readers look at some parts two or three times, for example to find the styles before the text.
    private static let freeReads = 4

    private let lock = NSLock()
    private var reads: [String: Int] = [:]
    private var repeatedBytes = 0
    private var links = 0
    private let limits: SecurityLimits

    package init(limits: SecurityLimits) {
        self.limits = limits
    }

    func countRead(of key: String, size: Int) throws(OfficeError) {
        lock.lock()
        defer { lock.unlock() }
        reads[key, default: 0] += 1
        guard reads[key, default: 0] > Self.freeReads else { return }
        guard size <= limits.maxTotalUncompressedSize - repeatedBytes else {
            throw .limitExceeded("Repeated references to the same parts exceed maxTotalUncompressedSize")
        }
        repeatedBytes += size
    }

    /// `count` is the number of comments that a piece of text belongs to.
    package func countCommentLinks(_ count: Int) throws(OfficeError) {
        guard count > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        guard count <= limits.maxXMLNodeCount - links else { throw .limitExceeded("Too many comments span the same text") }
        links += count
    }
}
