#if canImport(CommonCrypto)
import CommonCrypto
#endif

extension OfficeCryptoPrimitives {
    /// RFC 8018 §5.2, deriving an AES-256 key from the OpenDocument start key.
    package static func pbkdf2(
        _ key: [UInt8], salt: [UInt8], rounds: Int, prf: OfficeHashAlgorithm
    ) throws(OfficeError) -> [UInt8] {
        guard !key.isEmpty, !salt.isEmpty, rounds > 0, let iterations = UInt32(exactly: rounds),
              prf == .sha1 || prf == .sha256 else { throw .invalidArgument("Invalid PBKDF2 parameters") }
        #if canImport(CommonCrypto)
        let algorithm = prf == .sha1 ? kCCPRFHmacAlgSHA1 : kCCPRFHmacAlgSHA256
        var result = [UInt8](repeating: 0, count: 32)
        let status = key.withUnsafeBytes { raw in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), raw.bindMemory(to: Int8.self).baseAddress, key.count,
                                 salt, salt.count, CCPseudoRandomAlgorithm(algorithm), iterations, &result, 32)
        }
        guard status == kCCSuccess else { throw .systemFailure("PBKDF2 failed") }
        return result
        #else
        return purePBKDF2(key, salt: salt, rounds: Int(iterations), prf: prf)
        #endif
    }

    package static func purePBKDF2(_ key: [UInt8], salt: [UInt8], rounds: Int, prf: OfficeHashAlgorithm) -> [UInt8] {
        precondition(rounds > 0 && (prf == .sha1 || prf == .sha256))
        let size = prf.digestSize
        let initial = prf == .sha1 ? PureSHA1.initial : PureSHA256.initial
        let compress = prf == .sha1 ? PureSHA1.compressBlock : PureSHA256.compressBlock
        let password = key.count > 64 ? pureHash(prf, key) : key
        var words = [UInt32](repeating: 0, count: 80)
        func prepared(_ pad: UInt8) -> [UInt32] {
            var block = [UInt8](repeating: pad, count: 64)
            for i in password.indices { block[i] ^= password[i] }
            var state = initial
            compress(block, 0, &state, &words)
            return state
        }
        let inner = prepared(0x36), outer = prepared(0x5c)
        // After U1 every HMAC input is a digest. Its padded suffix occupies exactly one block.
        var block = [UInt8](repeating: 0, count: 64)
        block[size] = 0x80
        storeBE64(UInt64((64 + size) * 8), into: &block, offset: 56)
        var state = initial
        func finish(_ prefix: [UInt32]) {
            for i in state.indices { state[i] = prefix[i] }
            compress(block, 0, &state, &words)
            for i in state.indices { storeBE32(state[i], into: &block, offset: 4 * i) }
        }
        var result = [UInt8](repeating: 0, count: 32)
        for offset in stride(from: 0, to: result.count, by: size) {
            let counter = UInt8(offset / size + 1)
            let first = PureHMAC.compute(prf, key: password, message: salt + [0, 0, 0, counter])
            let length = min(size, result.count - offset)
            for i in first.indices { block[i] = first[i] }
            for i in 0..<length { result[offset + i] = block[i] }
            for _ in 1..<rounds {
                finish(inner)
                finish(outer)
                for i in 0..<length { result[offset + i] ^= block[i] }
            }
        }
        return result
    }
}
