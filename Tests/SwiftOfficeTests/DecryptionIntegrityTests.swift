import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
import Testing

@Suite("MS-OFFCRYPTO decryption failures")
struct DecryptionIntegrityTests {
    private static let password = "Right-1"
    private static let plaintext = Data((0 ..< 9_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    private static let encrypted = Result { try OOXMLCrypto.encrypt(plaintext, password: password, spinCount: 1_000) }

    private func altered(_ stream: String, _ change: (inout [UInt8]) throws -> Void) throws -> Data {
        var container = try CFBContainer(data: Self.encrypted.get())
        var bytes = Array(try #require(container.streamData(atPath: stream)))
        try change(&bytes)
        container.setStream(Data(bytes), atPath: stream)
        return try container.serialize()
    }

    /// Replaces the value of the `occurrence`-th attribute called `name` in the descriptor.
    private func descriptor(_ name: String, occurrence: Int = 0, _ value: (String) -> String) throws -> Data {
        try altered("EncryptionInfo") { bytes in
            var parts = String(decoding: bytes[8...], as: UTF8.self).components(separatedBy: " \(name)=\"")
            let index = occurrence + 1
            try #require(parts.count > index)
            let end = try #require(parts[index].firstIndex(of: "\""))
            parts[index] = value(String(parts[index][..<end])) + parts[index][end...]
            bytes = Array(bytes[..<8]) + Array(parts.joined(separator: " \(name)=\"").utf8)
        }
    }

    private func failure(_ data: Data, password: String = password) -> OfficeError? {
        do {
            _ = try OOXMLCrypto.decrypt(data, password: password)
            return nil
        } catch {
            return error
        }
    }

    private static func isIntegrityFailure(_ error: OfficeError?) -> Bool {
        if case .damaged(let reason, _) = error { return reason.contains("integrity") }
        return false
    }

    private static func flipFirstByte(_ base64: String) -> String {
        var bytes = Data(base64Encoded: base64) ?? Data()
        bytes[0] ^= 1
        return bytes.base64EncodedString()
    }

    @Test("The right password returns the plaintext and a wrong one says so")
    func passwords() throws {
        #expect(try OOXMLCrypto.decrypt(Self.encrypted.get(), password: Self.password) == Self.plaintext)
        #expect(failure(try Self.encrypted.get(), password: "Wrong-1") == .wrongPassword)
    }

    @Test("Any changed byte of the encrypted stream is an integrity failure, including the declared size", arguments: [0, 8, 5_000, -1])
    func changedCiphertext(position: Int) throws {
        let data = try altered("EncryptedPackage") { bytes in
            bytes[position < 0 ? bytes.count + position : position] ^= 1
        }
        #expect(Self.isIntegrityFailure(failure(data)))
    }

    @Test("A shortened or extended encrypted stream is an integrity failure")
    func changedLength() throws {
        #expect(Self.isIntegrityFailure(failure(try altered("EncryptedPackage") { $0.removeLast(16) })))
        #expect(Self.isIntegrityFailure(failure(try altered("EncryptedPackage") { $0 += [UInt8](repeating: 0, count: 16) })))
        #expect(Self.isIntegrityFailure(failure(try altered("EncryptedPackage") { $0.removeAll() })))
    }

    @Test("A changed HMAC key, HMAC value or package salt is an integrity failure")
    func changedIntegrityData() throws {
        for name in ["encryptedHmacKey", "encryptedHmacValue", "saltValue"] {
            #expect(Self.isIntegrityFailure(failure(try descriptor(name, Self.flipFirstByte))), "\(name)")
        }
    }

    @Test("A descriptor without data integrity is refused")
    func missingIntegrity() throws {
        let data = try altered("EncryptionInfo") { bytes in
            let text = String(decoding: bytes[8...], as: UTF8.self)
            bytes = Array(bytes[..<8]) + Array(text.replacingOccurrences(of: "dataIntegrity", with: "dataNothing").utf8)
        }
        #expect(failure(data) != nil)
    }

    @Test("Sizes and counts outside the specification are refused before they are used", arguments: [
        ("spinCount", "5000001"), ("spinCount", "99999999999999999999"), ("spinCount", "-1"), ("blockSize", "0"), ("blockSize", "4096"),
        ("keyBits", "0"), ("keyBits", "40"), ("keyBits", "4096"), ("hashSize", "0"), ("hashSize", "20"), ("saltSize", "0"),
        ("saltSize", "15"), ("saltSize", "2147483647"), ("cipherChaining", "ChainingModeCFB"), ("hashAlgorithm", "MD5"),
        ("cipherAlgorithm", "RC2")
    ])
    func boundedParameters(name: String, value: String) throws {
        let clock = ContinuousClock()
        let data = try descriptor(name) { _ in value }
        let elapsed = clock.measure { #expect(failure(data) != nil) }
        #expect(elapsed < .seconds(2))
    }

    @Test("Standard encryption has no integrity check: a wrong password is detected, a changed byte is not")
    func standardEncryption() throws {
        let url = try #require(Bundle.module.url(
            forResource: "standard_v42_encrypted", withExtension: "xlsx", subdirectory: "Fixtures/Interop"
        ))
        let data = try Data(contentsOf: url)
        #expect(failure(data, password: "Wrong-1") == .wrongPassword)
        #expect(try OOXMLCrypto.inspect(data).scheme == .standard)

        let right = "StandardV42!2026"
        var container = try CFBContainer(data: data)
        var stream = Array(try #require(container.streamData(atPath: "EncryptedPackage")))
        stream[8 + 4_096] ^= 1
        container.setStream(Data(stream), atPath: "EncryptedPackage")
        let changed = try OOXMLCrypto.decrypt(container.serialize(), password: right)
        #expect(try changed != OOXMLCrypto.decrypt(data, password: right))

        // A declared size beyond the ciphertext must not read past it.
        stream.replaceSubrange(0 ..< 8, with: [0xFF, 0xFF, 0xFF, 0x00, 0, 0, 0, 0])
        container.setStream(Data(stream), atPath: "EncryptedPackage")
        #expect(failure(try container.serialize(), password: right) != nil)
    }

    /// The stream was encrypted by a separate script after [MS-OFFCRYPTO] §2.3.5.2. Exportable versions of Office wrote such keys.
    @Test("An .xls stream with a 40-bit CryptoAPI key opens")
    func fortyBitRC4() throws {
        let hex = Array((
            "09081000000000000000000000000000000000002f00720001000200020004000000280000000400000000000000016800000480000028"
            + "000000010000000000000000000000520043003400000010000000000102030405060708090a0b0c0d0e0fdf83769a8b9846bebbda1a08"
            + "30dfc72214000000eb9b7d43f8ce23805727c1638747bbe8267df1c504020a00ffbe9b8eb316d868ce580a000000"
        ).utf8)
        let stream = stride(from: 0, to: hex.count, by: 2).map {
            UInt8(String(decoding: hex[$0 ..< $0 + 2], as: UTF8.self), radix: 16) ?? 0
        }
        let plain = try BIFF8StreamDecryptor.decryptIfNeeded(stream: Data(stream), password: "secret")
        #expect(plain.range(of: Data("forty bits".utf8)) != nil)
        #expect(throws: OfficeError.wrongPassword) { try BIFF8StreamDecryptor.decryptIfNeeded(stream: Data(stream), password: "Secret") }
    }
}
