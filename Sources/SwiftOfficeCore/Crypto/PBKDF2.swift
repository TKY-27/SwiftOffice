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
        let password = key.count > 64 ? pureHash(prf, key) : key
        if prf == .sha1 {
            return purePBKDF2SHA1(password, salt: salt, rounds: rounds)
        }
        return purePBKDF2SHA256(password, salt: salt, rounds: rounds)
    }

    private static func purePBKDF2SHA1(_ password: [UInt8], salt: [UInt8], rounds: Int) -> [UInt8] {
        var words = [UInt32](repeating: 0, count: 80)
        func prepared(_ pad: UInt8) -> [UInt32] {
            var block = [UInt8](repeating: pad, count: 64)
            for i in password.indices { block[i] ^= password[i] }
            var state = PureSHA1.initial
            PureSHA1.compressBlock(block, offset: 0, state: &state, words: &words)
            return state
        }
        let inner = prepared(0x36), outer = prepared(0x5c)
        let i0 = inner[0], i1 = inner[1], i2 = inner[2], i3 = inner[3], i4 = inner[4]
        let o0 = outer[0], o1 = outer[1], o2 = outer[2], o3 = outer[3], o4 = outer[4]
        var state = [UInt32](repeating: 0, count: 5)
        var result = [UInt8](repeating: 0, count: 32)
        for offset in stride(from: 0, to: 32, by: 20) {
            let counter = UInt8(offset / 20 + 1)
            let first = PureHMAC.compute(.sha1, key: password, message: salt + [0, 0, 0, counter])
            var u0 = loadBE32(first, offset: 0), u1 = loadBE32(first, offset: 4)
            var u2 = loadBE32(first, offset: 8), u3 = loadBE32(first, offset: 12), u4 = loadBE32(first, offset: 16)
            var a0 = u0, a1 = u1, a2 = u2, a3 = u3, a4 = u4
            words[5] = 0x8000_0000
            for idx in 6..<15 { words[idx] = 0 }
            words[15] = 672 // (64 + 20) * 8 bits
            for _ in 1..<rounds {
                words[0] = u0; words[1] = u1; words[2] = u2; words[3] = u3; words[4] = u4
                state[0] = i0; state[1] = i1; state[2] = i2; state[3] = i3; state[4] = i4
                PureSHA1.compressWords(words: &words, state: &state)
                words[0] = state[0]; words[1] = state[1]; words[2] = state[2]; words[3] = state[3]; words[4] = state[4]
                state[0] = o0; state[1] = o1; state[2] = o2; state[3] = o3; state[4] = o4
                PureSHA1.compressWords(words: &words, state: &state)
                u0 = state[0]; u1 = state[1]; u2 = state[2]; u3 = state[3]; u4 = state[4]
                a0 ^= u0; a1 ^= u1; a2 ^= u2; a3 ^= u3; a4 ^= u4
            }
            if offset == 0 {
                storeBE32(a0, into: &result, offset: 0)
                storeBE32(a1, into: &result, offset: 4)
                storeBE32(a2, into: &result, offset: 8)
                storeBE32(a3, into: &result, offset: 12)
                storeBE32(a4, into: &result, offset: 16)
            } else {
                storeBE32(a0, into: &result, offset: 20)
                storeBE32(a1, into: &result, offset: 24)
                storeBE32(a2, into: &result, offset: 28)
            }
        }
        return result
    }

    private static func purePBKDF2SHA256(_ password: [UInt8], salt: [UInt8], rounds: Int) -> [UInt8] {
        var words = [UInt32](repeating: 0, count: 64)
        func prepared(_ pad: UInt8) -> [UInt32] {
            var block = [UInt8](repeating: pad, count: 64)
            for i in password.indices { block[i] ^= password[i] }
            var state = PureSHA256.initial
            PureSHA256.compressBlock(block, offset: 0, state: &state, words: &words)
            return state
        }
        let inner = prepared(0x36), outer = prepared(0x5c)
        let first = PureHMAC.compute(.sha256, key: password, message: salt + [0, 0, 0, 1])
        var acc = [UInt32](repeating: 0, count: 8)
        var current = [UInt32](repeating: 0, count: 8)
        for idx in 0..<8 {
            let word = loadBE32(first, offset: idx * 4)
            current[idx] = word
            acc[idx] = word
        }
        var state = [UInt32](repeating: 0, count: 8)
        words[8] = 0x8000_0000
        for idx in 9..<15 { words[idx] = 0 }
        words[15] = 768 // (64 + 32) * 8 bits
        for _ in 1..<rounds {
            for idx in 0..<8 { words[idx] = current[idx]; state[idx] = inner[idx] }
            PureSHA256.compressWords(words: &words, state: &state)
            for idx in 0..<8 { words[idx] = state[idx]; state[idx] = outer[idx] }
            PureSHA256.compressWords(words: &words, state: &state)
            for idx in 0..<8 {
                let word = state[idx]
                current[idx] = word
                acc[idx] ^= word
            }
        }
        var result = [UInt8](repeating: 0, count: 32)
        for idx in 0..<8 { storeBE32(acc[idx], into: &result, offset: idx * 4) }
        return result
    }

    @inline(__always)
    private static func loadBE32(_ bytes: [UInt8], offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }
}
