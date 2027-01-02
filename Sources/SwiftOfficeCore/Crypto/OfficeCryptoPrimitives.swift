import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif
#if canImport(Security)
import Security
#endif

/// Hash algorithms defined by `[MS-OFFCRYPTO]` for Agile and Standard OOXML encryption.
package enum OfficeHashAlgorithm: String, Sendable, Codable, Equatable {
    case sha1 = "SHA1"
    case sha256 = "SHA256"
    case sha384 = "SHA384"
    case sha512 = "SHA512"

    /// Creates a hash algorithm from an OOXML `hashAlgorithm` attribute value.
    package init?(ooxmlName: String) {
        switch ooxmlName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "SHA1", "SHA-1": self = .sha1
        case "SHA256", "SHA-256": self = .sha256
        case "SHA384", "SHA-384": self = .sha384
        case "SHA512", "SHA-512": self = .sha512
        default: return nil
        }
    }

    /// Output digest length in bytes.
    package var digestSize: Int {
        switch self {
        case .sha1: return 20
        case .sha256: return 32
        case .sha384: return 48
        case .sha512: return 64
        }
    }

    /// Internal compression block size in bytes.
    package var blockSize: Int {
        switch self {
        case .sha1, .sha256: return 64
        case .sha384, .sha512: return 128
        }
    }

    /// Alias for `digestSize`.
    package var digestByteCount: Int { digestSize }

    /// Alias for `blockSize`.
    package var blockByteCount: Int { blockSize }
}

/// Low-level cryptographic primitives for `[MS-OFFCRYPTO]` encryption and decryption.
package enum OfficeCryptoPrimitives: Sendable {
    package typealias PureSHA1 = SwiftOfficeCore.PureSHA1
    package typealias PureSHA256 = SwiftOfficeCore.PureSHA256
    package typealias PureSHA512 = SwiftOfficeCore.PureSHA512
    package typealias PureHMAC = SwiftOfficeCore.PureHMAC
    package typealias PureAES = SwiftOfficeCore.PureAES

    package static func hash(_ algorithm: OfficeHashAlgorithm, _ bytes: [UInt8]) -> [UInt8] {
        #if canImport(CommonCrypto)
        if bytes.count <= Int(CC_LONG.max) {
            return commonCryptoHash(algorithm, bytes)
        }
        #endif
        return pureHash(algorithm, bytes)
    }

    package static func hash(_ algorithm: OfficeHashAlgorithm, _ data: Data) -> [UInt8] {
        hash(algorithm, [UInt8](data))
    }

    package static func sha1(_ data: Data) -> [UInt8] { hash(.sha1, data) }
    package static func sha256(_ data: Data) -> [UInt8] { hash(.sha256, data) }
    package static func sha384(_ data: Data) -> [UInt8] { hash(.sha384, data) }
    package static func sha512(_ data: Data) -> [UInt8] { hash(.sha512, data) }

    package static func pureHash(_ algorithm: OfficeHashAlgorithm, _ bytes: [UInt8]) -> [UInt8] {
        switch algorithm {
        case .sha1: return PureSHA1.hash(bytes)
        case .sha256: return PureSHA256.hash(bytes)
        case .sha384: return PureSHA512.hash384(bytes)
        case .sha512: return PureSHA512.hash(bytes)
        }
    }

    /// Executes the `[MS-OFFCRYPTO]` iterative spin hash: `for i in 0..<spinCount { H = H(LE32(i) + H) }`.
    package static func iterativeSpinHash(
        initialDigest: [UInt8],
        spinCount: Int,
        algorithm: OfficeHashAlgorithm
    ) -> [UInt8] {
        guard spinCount > 0 else { return initialDigest }
        #if canImport(CommonCrypto)
        let digestLen = algorithm.digestSize
        var inputBuffer = [UInt8](repeating: 0, count: 4 + digestLen)
        for idx in 0..<min(initialDigest.count, digestLen) {
            inputBuffer[4 + idx] = initialDigest[idx]
        }
        var digestBuffer = [UInt8](repeating: 0, count: digestLen)
        for iteration in 0..<spinCount {
            writeLE32(UInt32(truncatingIfNeeded: iteration), into: &inputBuffer)
            commonCryptoHashInto(algorithm, input: inputBuffer, output: &digestBuffer)
            for idx in 0..<digestLen { inputBuffer[4 + idx] = digestBuffer[idx] }
        }
        return digestBuffer
        #else
        return pureIterativeSpinHash(initialDigest: initialDigest, spinCount: spinCount, algorithm: algorithm)
        #endif
    }

    /// Zero-allocation single-block pure-Swift `[MS-OFFCRYPTO]` iterative spin hash.
    package static func pureIterativeSpinHash(
        initialDigest: [UInt8],
        spinCount: Int,
        algorithm: OfficeHashAlgorithm
    ) -> [UInt8] {
        guard spinCount > 0 else { return initialDigest }
        switch algorithm {
        case .sha1:
            return PureSHA1.spinHash(initialDigest: initialDigest, spinCount: spinCount)
        case .sha256:
            return PureSHA256.spinHash(initialDigest: initialDigest, spinCount: spinCount)
        case .sha384:
            return PureSHA512.spinHash(initialDigest: initialDigest, spinCount: spinCount, isSHA384: true)
        case .sha512:
            return PureSHA512.spinHash(initialDigest: initialDigest, spinCount: spinCount, isSHA384: false)
        }
    }

    package static func hmac(_ algorithm: OfficeHashAlgorithm, key: [UInt8], message: [UInt8]) -> [UInt8] {
        #if canImport(CommonCrypto)
        return commonCryptoHMAC(algorithm, key: key, message: message)
        #else
        return PureHMAC.compute(algorithm, key: key, message: message)
        #endif
    }

    package static func hmac(_ algorithm: OfficeHashAlgorithm, key: [UInt8], data: Data) -> [UInt8] {
        hmac(algorithm, key: key, message: [UInt8](data))
    }

    package static func aesCBCEncrypt(data: [UInt8], key: [UInt8], iv initVector: [UInt8]) throws(OfficeError) -> [UInt8] {
        #if canImport(CommonCrypto)
        return try commonCryptoAES(operation: CCOperation(kCCEncrypt), options: 0, data: data, key: key, initVector: initVector)
        #else
        return try PureAES.cbcEncrypt(data, key: key, iv: initVector)
        #endif
    }

    package static func aesCBCDecrypt(data: [UInt8], key: [UInt8], iv initVector: [UInt8]) throws(OfficeError) -> [UInt8] {
        #if canImport(CommonCrypto)
        return try commonCryptoAES(operation: CCOperation(kCCDecrypt), options: 0, data: data, key: key, initVector: initVector)
        #else
        return try PureAES.cbcDecrypt(data, key: key, iv: initVector)
        #endif
    }

    package static func aesECBEncrypt(data: [UInt8], key: [UInt8]) throws(OfficeError) -> [UInt8] {
        #if canImport(CommonCrypto)
        let opts = CCOptions(kCCOptionECBMode)
        return try commonCryptoAES(operation: CCOperation(kCCEncrypt), options: opts, data: data, key: key, initVector: nil)
        #else
        return try PureAES.ecbEncrypt(data, key: key)
        #endif
    }

    package static func aesECBDecrypt(data: [UInt8], key: [UInt8]) throws(OfficeError) -> [UInt8] {
        #if canImport(CommonCrypto)
        let opts = CCOptions(kCCOptionECBMode)
        return try commonCryptoAES(operation: CCOperation(kCCDecrypt), options: opts, data: data, key: key, initVector: nil)
        #else
        return try PureAES.ecbDecrypt(data, key: key)
        #endif
    }

    /// Generates `count` cryptographically secure random bytes.
    package static func randomBytes(count: Int) throws(OfficeError) -> [UInt8] {
        guard count >= 0 else { throw .systemFailure("Negative random byte count requested: \(count)") }
        guard count > 0 else { return [] }
        #if canImport(Security)
        var buffer = [UInt8](repeating: 0, count: count)
        let status = buffer.withTypedUnsafeMutableBytes { (rawBuf: UnsafeMutableRawBufferPointer) -> OSStatus in
            guard let baseAddress = rawBuf.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, baseAddress)
        }
        guard status == errSecSuccess else {
            throw .systemFailure("SecRandomCopyBytes failed with OSStatus \(status)")
        }
        return buffer
        #else
        var generator = SystemRandomNumberGenerator()
        var buffer = [UInt8](repeating: 0, count: count)
        var idx = 0
        while idx + 8 <= count {
            let word = generator.next()
            buffer[idx] = UInt8(truncatingIfNeeded: word)
            buffer[idx + 1] = UInt8(truncatingIfNeeded: word >> 8)
            buffer[idx + 2] = UInt8(truncatingIfNeeded: word >> 16)
            buffer[idx + 3] = UInt8(truncatingIfNeeded: word >> 24)
            buffer[idx + 4] = UInt8(truncatingIfNeeded: word >> 32)
            buffer[idx + 5] = UInt8(truncatingIfNeeded: word >> 40)
            buffer[idx + 6] = UInt8(truncatingIfNeeded: word >> 48)
            buffer[idx + 7] = UInt8(truncatingIfNeeded: word >> 56)
            idx += 8
        }
        if idx < count {
            var tail = generator.next()
            while idx < count {
                buffer[idx] = UInt8(truncatingIfNeeded: tail)
                tail >>= 8
                idx += 1
            }
        }
        return buffer
        #endif
    }

    /// Constant-time byte array equality check resistant to timing side-channels.
    package static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var accumulator: UInt8 = 0
        for idx in 0..<lhs.count {
            accumulator |= lhs[idx] ^ rhs[idx]
        }
        return accumulator == 0
    }
}

#if canImport(CommonCrypto)
extension OfficeCryptoPrimitives {
    private static func commonCryptoHash(_ algorithm: OfficeHashAlgorithm, _ bytes: [UInt8]) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: algorithm.digestSize)
        commonCryptoHashInto(algorithm, input: bytes, output: &digest)
        return digest
    }

    private static func commonCryptoHashInto(_ algorithm: OfficeHashAlgorithm, input: [UInt8], output: inout [UInt8]) {
        var placeholder: UInt8 = 0
        input.withTypedUnsafeBytes { (inputRaw: UnsafeRawBufferPointer) in
            output.withTypedUnsafeMutableBytes { (outputRaw: UnsafeMutableRawBufferPointer) in
                guard let outPtr = outputRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                withUnsafePointer(to: &placeholder) { fallbackPtr in
                    let inPtr = inputRaw.baseAddress ?? UnsafeRawPointer(fallbackPtr)
                    let len = CC_LONG(inputRaw.count)
                    switch algorithm {
                    case .sha1: _ = CC_SHA1(inPtr, len, outPtr)
                    case .sha256: _ = CC_SHA256(inPtr, len, outPtr)
                    case .sha384: _ = CC_SHA384(inPtr, len, outPtr)
                    case .sha512: _ = CC_SHA512(inPtr, len, outPtr)
                    }
                }
            }
        }
    }

    private static func commonCryptoHMAC(_ algorithm: OfficeHashAlgorithm, key: [UInt8], message: [UInt8]) -> [UInt8] {
        let ccAlg: CCHmacAlgorithm
        switch algorithm {
        case .sha1: ccAlg = CCHmacAlgorithm(kCCHmacAlgSHA1)
        case .sha256: ccAlg = CCHmacAlgorithm(kCCHmacAlgSHA256)
        case .sha384: ccAlg = CCHmacAlgorithm(kCCHmacAlgSHA384)
        case .sha512: ccAlg = CCHmacAlgorithm(kCCHmacAlgSHA512)
        }
        var mac = [UInt8](repeating: 0, count: algorithm.digestSize)
        var placeholder: UInt8 = 0
        key.withTypedUnsafeBytes { (keyRaw: UnsafeRawBufferPointer) in
            message.withTypedUnsafeBytes { (msgRaw: UnsafeRawBufferPointer) in
                mac.withTypedUnsafeMutableBytes { (macRaw: UnsafeMutableRawBufferPointer) in
                    guard let macPtr = macRaw.baseAddress else { return }
                    withUnsafePointer(to: &placeholder) { fallbackPtr in
                        let keyPtr = keyRaw.baseAddress ?? UnsafeRawPointer(fallbackPtr)
                        let msgPtr = msgRaw.baseAddress ?? UnsafeRawPointer(fallbackPtr)
                        CCHmac(ccAlg, keyPtr, keyRaw.count, msgPtr, msgRaw.count, macPtr)
                    }
                }
            }
        }
        return mac
    }

    private static func commonCryptoAES(
        operation: CCOperation,
        options: CCOptions,
        data: [UInt8],
        key: [UInt8],
        initVector: [UInt8]?
    ) throws(OfficeError) -> [UInt8] {
        guard key.count == 16 || key.count == 24 || key.count == 32 else {
            throw .unsupportedEncryption("Unsupported AES key size: \(key.count * 8) bits")
        }
        if let vec = initVector, vec.count != 16 {
            throw .damaged("Invalid AES IV length: \(vec.count) bytes")
        }
        guard data.count.isMultiple(of: 16) else {
            throw .damaged("AES buffer length (\(data.count)) is not a multiple of 16 bytes")
        }
        guard !data.isEmpty else { return [] }

        var output = [UInt8](repeating: 0, count: data.count)
        let status = invokeCCCrypt(
            operation: operation,
            options: options,
            data: data,
            key: key,
            initVector: initVector,
            output: &output
        )
        guard status == CCCryptorStatus(kCCSuccess) else {
            throw .damaged("CommonCrypto AES operation failed with status \(status)")
        }
        return output
    }

    private static func invokeCCCrypt(
        operation: CCOperation,
        options: CCOptions,
        data: [UInt8],
        key: [UInt8],
        initVector: [UInt8]?,
        output: inout [UInt8]
    ) -> CCCryptorStatus {
        var moved: Int = 0
        let alg = CCAlgorithm(kCCAlgorithmAES)
        return key.withTypedUnsafeBytes { (keyRaw: UnsafeRawBufferPointer) -> CCCryptorStatus in
            data.withTypedUnsafeBytes { (dataRaw: UnsafeRawBufferPointer) -> CCCryptorStatus in
                output.withTypedUnsafeMutableBytes { (outRaw: UnsafeMutableRawBufferPointer) -> CCCryptorStatus in
                    if let vec = initVector {
                        return vec.withTypedUnsafeBytes { (ivRaw: UnsafeRawBufferPointer) -> CCCryptorStatus in
                            CCCrypt(
                                operation, alg, options, keyRaw.baseAddress, keyRaw.count,
                                ivRaw.baseAddress, dataRaw.baseAddress, dataRaw.count,
                                outRaw.baseAddress, outRaw.count, &moved
                            )
                        }
                    }
                    return CCCrypt(
                        operation, alg, options, keyRaw.baseAddress, keyRaw.count,
                        nil, dataRaw.baseAddress, dataRaw.count,
                        outRaw.baseAddress, outRaw.count, &moved
                    )
                }
            }
        }
    }
}
#endif

// MARK: - SHA-1 (FIPS 180-4)

package enum PureSHA1: Sendable {
    static let initial: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]

    package static func hash(_ data: Data) -> [UInt8] { hash([UInt8](data)) }

    package static func hash(_ bytes: [UInt8]) -> [UInt8] {
        let padded = padMD64(bytes)
        var state = initial
        var words = [UInt32](repeating: 0, count: 80)
        for blockStart in stride(from: 0, to: padded.count, by: 64) {
            compressBlock(padded, offset: blockStart, state: &state, words: &words)
        }
        var digest = [UInt8](repeating: 0, count: 20)
        for idx in 0..<5 { storeBE32(state[idx], into: &digest, offset: idx * 4) }
        return digest
    }

    package static func spinHash(initialDigest: [UInt8], spinCount: Int) -> [UInt8] {
        var block = [UInt8](repeating: 0, count: 64)
        for idx in 0..<min(initialDigest.count, 20) {
            block[4 + idx] = initialDigest[idx]
        }
        block[24] = 0x80
        block[63] = 192 // 24 bytes * 8 bits
        var state = [UInt32](repeating: 0, count: 5)
        var words = [UInt32](repeating: 0, count: 80)
        for iteration in 0..<spinCount {
            writeLE32(UInt32(truncatingIfNeeded: iteration), into: &block)
            hashPaddedBlock(&block, digestOffset: 4, state: &state, words: &words)
        }
        return Array(block[4..<24])
    }

    /// Hash one already padded SHA-1 block, reusing the caller's scratch space.
    package static func hashPaddedBlock(
        _ block: inout [UInt8], digestOffset: Int, state: inout [UInt32], words: inout [UInt32]
    ) {
        for i in 0..<5 { state[i] = initial[i] }
        compressBlock(block, offset: 0, state: &state, words: &words)
        for i in 0..<5 { storeBE32(state[i], into: &block, offset: digestOffset + i * 4) }
    }

    static func compressBlock(
        _ padded: [UInt8],
        offset: Int,
        state: inout [UInt32],
        words: inout [UInt32]
    ) {
        for idx in 0..<16 {
            let pos = offset + idx * 4
            words[idx] = (UInt32(padded[pos]) << 24) | (UInt32(padded[pos + 1]) << 16)
                | (UInt32(padded[pos + 2]) << 8) | UInt32(padded[pos + 3])
        }
        compressWords(words: &words, state: &state)
    }

    static func compressWords(words: inout [UInt32], state: inout [UInt32]) {
        for idx in 16..<80 {
            let xored = words[idx - 3] ^ words[idx - 8] ^ words[idx - 14] ^ words[idx - 16]
            words[idx] = (xored << 1) | (xored >> 31)
        }
        var regA = state[0], regB = state[1], regC = state[2], regD = state[3], regE = state[4]
        for round in 0..<20 {
            let f = (regB & regC) | ((~regB) & regD)
            let temp = ((regA << 5) | (regA >> 27)) &+ f &+ regE &+ 0x5A827999 &+ words[round]
            regE = regD; regD = regC; regC = (regB << 30) | (regB >> 2); regB = regA; regA = temp
        }
        for round in 20..<40 {
            let temp = ((regA << 5) | (regA >> 27)) &+ (regB ^ regC ^ regD) &+ regE &+ 0x6ED9EBA1 &+ words[round]
            regE = regD; regD = regC; regC = (regB << 30) | (regB >> 2); regB = regA; regA = temp
        }
        for round in 40..<60 {
            let f = (regB & regC) | (regB & regD) | (regC & regD)
            let temp = ((regA << 5) | (regA >> 27)) &+ f &+ regE &+ 0x8F1BBCDC &+ words[round]
            regE = regD; regD = regC; regC = (regB << 30) | (regB >> 2); regB = regA; regA = temp
        }
        for round in 60..<80 {
            let temp = ((regA << 5) | (regA >> 27)) &+ (regB ^ regC ^ regD) &+ regE &+ 0xCA62C1D6 &+ words[round]
            regE = regD; regD = regC; regC = (regB << 30) | (regB >> 2); regB = regA; regA = temp
        }
        state[0] &+= regA
        state[1] &+= regB
        state[2] &+= regC
        state[3] &+= regD
        state[4] &+= regE
    }
}

// MARK: - SHA-256 (FIPS 180-4)

package enum PureSHA256: Sendable {
    private static let roundConstants: [UInt32] = [
        0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
        0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
        0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
        0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
        0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
        0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
        0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
        0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2
    ]

    static let initial: [UInt32] = [
        0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
        0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19
    ]

    package static func hash(_ data: Data) -> [UInt8] { hash([UInt8](data)) }

    package static func hash(_ bytes: [UInt8]) -> [UInt8] {
        let padded = padMD64(bytes)
        var state = initial
        var words = [UInt32](repeating: 0, count: 64)
        for blockStart in stride(from: 0, to: padded.count, by: 64) {
            compressBlock(padded, offset: blockStart, state: &state, words: &words)
        }
        var digest = [UInt8](repeating: 0, count: 32)
        for idx in 0..<8 { storeBE32(state[idx], into: &digest, offset: idx * 4) }
        return digest
    }

    package static func spinHash(initialDigest: [UInt8], spinCount: Int) -> [UInt8] {
        var block = [UInt8](repeating: 0, count: 64)
        for idx in 0..<min(initialDigest.count, 32) {
            block[4 + idx] = initialDigest[idx]
        }
        block[36] = 0x80
        block[62] = 0x01
        block[63] = 0x20 // 36 bytes * 8 bits = 288 = 0x0120
        var state = [UInt32](repeating: 0, count: 8)
        var words = [UInt32](repeating: 0, count: 64)
        for iteration in 0..<spinCount {
            writeLE32(UInt32(truncatingIfNeeded: iteration), into: &block)
            state[0] = 0x6A09E667; state[1] = 0xBB67AE85; state[2] = 0x3C6EF372; state[3] = 0xA54FF53A
            state[4] = 0x510E527F; state[5] = 0x9B05688C; state[6] = 0x1F83D9AB; state[7] = 0x5BE0CD19
            compressBlock(block, offset: 0, state: &state, words: &words)
            for idx in 0..<8 { storeBE32(state[idx], into: &block, offset: 4 + idx * 4) }
        }
        return Array(block[4..<36])
    }

    static func compressBlock(
        _ padded: [UInt8],
        offset: Int,
        state: inout [UInt32],
        words: inout [UInt32]
    ) {
        for idx in 0..<16 {
            let pos = offset + idx * 4
            words[idx] = (UInt32(padded[pos]) << 24) | (UInt32(padded[pos + 1]) << 16)
                | (UInt32(padded[pos + 2]) << 8) | UInt32(padded[pos + 3])
        }
        compressWords(words: &words, state: &state)
    }

    static func compressWords(words: inout [UInt32], state: inout [UInt32]) {
        for idx in 16..<64 {
            let prev15 = words[idx - 15], prev2 = words[idx - 2]
            let sig0 = rotr32(prev15, 7) ^ rotr32(prev15, 18) ^ (prev15 >> 3)
            let sig1 = rotr32(prev2, 17) ^ rotr32(prev2, 19) ^ (prev2 >> 10)
            words[idx] = words[idx - 16] &+ sig0 &+ words[idx - 7] &+ sig1
        }
        var regA = state[0], regB = state[1], regC = state[2], regD = state[3]
        var regE = state[4], regF = state[5], regG = state[6], regH = state[7]
        for round in 0..<64 {
            let sum1 = rotr32(regE, 6) ^ rotr32(regE, 11) ^ rotr32(regE, 25)
            let choice = (regE & regF) ^ ((~regE) & regG)
            let temp1 = regH &+ sum1 &+ choice &+ roundConstants[round] &+ words[round]
            let sum0 = rotr32(regA, 2) ^ rotr32(regA, 13) ^ rotr32(regA, 22)
            let temp2 = sum0 &+ ((regA & regB) ^ (regA & regC) ^ (regB & regC))
            regH = regG
            regG = regF
            regF = regE
            regE = regD &+ temp1
            regD = regC
            regC = regB
            regB = regA
            regA = temp1 &+ temp2
        }
        state[0] &+= regA; state[1] &+= regB; state[2] &+= regC; state[3] &+= regD
        state[4] &+= regE; state[5] &+= regF; state[6] &+= regG; state[7] &+= regH
    }
}

// MARK: - SHA-384 and SHA-512 (FIPS 180-4)

package enum PureSHA512: Sendable {
    private static let initialSHA512: [UInt64] = [
        0x6A09E667F3BCC908, 0xBB67AE8584CAA73B, 0x3C6EF372FE94F82B, 0xA54FF53A5F1D36F1,
        0x510E527FADE682D1, 0x9B05688C2B3E6C1F, 0x1F83D9ABFB41BD6B, 0x5BE0CD19137E2179
    ]

    private static let initialSHA384: [UInt64] = [
        0xCBBB9D5DC1059ED8, 0x629A292A367CD507, 0x9159015A3070DD17, 0x152FECD8F70E5939,
        0x67332667FFC00B31, 0x8EB44A8768581511, 0xDB0C2E0D64F98FA7, 0x47B5481DBEFA4FA4
    ]

    private static let roundConstants: [UInt64] = [
        0x428A2F98D728AE22, 0x7137449123EF65CD, 0xB5C0FBCFEC4D3B2F, 0xE9B5DBA58189DBBC,
        0x3956C25BF348B538, 0x59F111F1B605D019, 0x923F82A4AF194F9B, 0xAB1C5ED5DA6D8118,
        0xD807AA98A3030242, 0x12835B0145706FBE, 0x243185BE4EE4B28C, 0x550C7DC3D5FFB4E2,
        0x72BE5D74F27B896F, 0x80DEB1FE3B1696B1, 0x9BDC06A725C71235, 0xC19BF174CF692694,
        0xE49B69C19EF14AD2, 0xEFBE4786384F25E3, 0x0FC19DC68B8CD5B5, 0x240CA1CC77AC9C65,
        0x2DE92C6F592B0275, 0x4A7484AA6EA6E483, 0x5CB0A9DCBD41FBD4, 0x76F988DA831153B5,
        0x983E5152EE66DFAB, 0xA831C66D2DB43210, 0xB00327C898FB213F, 0xBF597FC7BEEF0EE4,
        0xC6E00BF33DA88FC2, 0xD5A79147930AA725, 0x06CA6351E003826F, 0x142929670A0E6E70,
        0x27B70A8546D22FFC, 0x2E1B21385C26C926, 0x4D2C6DFC5AC42AED, 0x53380D139D95B3DF,
        0x650A73548BAF63DE, 0x766A0ABB3C77B2A8, 0x81C2C92E47EDAEE6, 0x92722C851482353B,
        0xA2BFE8A14CF10364, 0xA81A664BBC423001, 0xC24B8B70D0F89791, 0xC76C51A30654BE30,
        0xD192E819D6EF5218, 0xD69906245565A910, 0xF40E35855771202A, 0x106AA07032BBD1B8,
        0x19A4C116B8D2D0C8, 0x1E376C085141AB53, 0x2748774CDF8EEB99, 0x34B0BCB5E19B48A8,
        0x391C0CB3C5C95A63, 0x4ED8AA4AE3418ACB, 0x5B9CCA4F7763E373, 0x682E6FF3D6B2B8A3,
        0x748F82EE5DEFB2FC, 0x78A5636F43172F60, 0x84C87814A1F0AB72, 0x8CC702081A6439EC,
        0x90BEFFFA23631E28, 0xA4506CEBDE82BDE9, 0xBEF9A3F7B2C67915, 0xC67178F2E372532B,
        0xCA273ECEEA26619C, 0xD186B8C721C0C207, 0xEADA7DD6CDE0EB1E, 0xF57D4F7FEE6ED178,
        0x06F067AA72176FBA, 0x0A637DC5A2C898A6, 0x113F9804BEF90DAE, 0x1B710B35131C471B,
        0x28DB77F523047D84, 0x32CAAB7B40C72493, 0x3C9EBE0A15C9BEBC, 0x431D67C49C100D4C,
        0x4CC5D4BECB3E42B6, 0x597F299CFC657E2A, 0x5FCB6FAB3AD6FAEC, 0x6C44198C4A475817
    ]

    package static func hash(_ data: Data) -> [UInt8] { hash([UInt8](data)) }
    package static func hash(_ bytes: [UInt8]) -> [UInt8] { compute(bytes, initial: initialSHA512, outWords: 8) }
    package static func hash512(_ data: Data) -> [UInt8] { hash([UInt8](data)) }
    package static func hash512(_ bytes: [UInt8]) -> [UInt8] { hash(bytes) }
    package static func hash384(_ data: Data) -> [UInt8] { hash384([UInt8](data)) }
    package static func hash384(_ bytes: [UInt8]) -> [UInt8] { compute(bytes, initial: initialSHA384, outWords: 6) }

    private static func compute(_ bytes: [UInt8], initial: [UInt64], outWords: Int) -> [UInt8] {
        let padded = padMD128(bytes)
        var state = initial
        var words = [UInt64](repeating: 0, count: 80)
        for blockStart in stride(from: 0, to: padded.count, by: 128) {
            compressBlock(padded, offset: blockStart, state: &state, words: &words)
        }
        var digest = [UInt8](repeating: 0, count: outWords * 8)
        for idx in 0..<outWords { storeBE64(state[idx], into: &digest, offset: idx * 8) }
        return digest
    }

    package static func spinHash(initialDigest: [UInt8], spinCount: Int, isSHA384: Bool) -> [UInt8] {
        let digestLen = isSHA384 ? 48 : 64
        let outWords = isSHA384 ? 6 : 8
        let initial = isSHA384 ? initialSHA384 : initialSHA512
        var block = [UInt8](repeating: 0, count: 128)
        for idx in 0..<min(initialDigest.count, digestLen) {
            block[4 + idx] = initialDigest[idx]
        }
        block[4 + digestLen] = 0x80
        let bitLen = (4 + digestLen) * 8 // 416 (0x01A0) or 544 (0x0220)
        block[126] = UInt8(truncatingIfNeeded: bitLen >> 8)
        block[127] = UInt8(truncatingIfNeeded: bitLen)
        var state = [UInt64](repeating: 0, count: 8)
        var words = [UInt64](repeating: 0, count: 80)
        for iteration in 0..<spinCount {
            writeLE32(UInt32(truncatingIfNeeded: iteration), into: &block)
            for idx in 0..<8 { state[idx] = initial[idx] }
            compressBlock(block, offset: 0, state: &state, words: &words)
            for idx in 0..<outWords { storeBE64(state[idx], into: &block, offset: 4 + idx * 8) }
        }
        return Array(block[4..<(4 + digestLen)])
    }

    private static func compressBlock(
        _ padded: [UInt8],
        offset: Int,
        state: inout [UInt64],
        words: inout [UInt64]
    ) {
        for idx in 0..<16 {
            let pos = offset + idx * 8
            let high = (UInt64(padded[pos]) << 56) | (UInt64(padded[pos + 1]) << 48)
                | (UInt64(padded[pos + 2]) << 40) | (UInt64(padded[pos + 3]) << 32)
            let low = (UInt64(padded[pos + 4]) << 24) | (UInt64(padded[pos + 5]) << 16)
                | (UInt64(padded[pos + 6]) << 8) | UInt32To64(padded[pos + 7])
            words[idx] = high | low
        }
        for idx in 16..<80 {
            let prev15 = words[idx - 15], prev2 = words[idx - 2]
            let sig0 = rotr64(prev15, 1) ^ rotr64(prev15, 8) ^ (prev15 >> 7)
            let sig1 = rotr64(prev2, 19) ^ rotr64(prev2, 61) ^ (prev2 >> 6)
            words[idx] = words[idx - 16] &+ sig0 &+ words[idx - 7] &+ sig1
        }
        var regA = state[0], regB = state[1], regC = state[2], regD = state[3]
        var regE = state[4], regF = state[5], regG = state[6], regH = state[7]
        for round in 0..<80 {
            let sum1 = rotr64(regE, 14) ^ rotr64(regE, 18) ^ rotr64(regE, 41)
            let choice = (regE & regF) ^ ((~regE) & regG)
            let temp1 = regH &+ sum1 &+ choice &+ roundConstants[round] &+ words[round]
            let sum0 = rotr64(regA, 28) ^ rotr64(regA, 34) ^ rotr64(regA, 39)
            let temp2 = sum0 &+ ((regA & regB) ^ (regA & regC) ^ (regB & regC))
            regH = regG
            regG = regF
            regF = regE
            regE = regD &+ temp1
            regD = regC
            regC = regB
            regB = regA
            regA = temp1 &+ temp2
        }
        state[0] &+= regA; state[1] &+= regB; state[2] &+= regC; state[3] &+= regD
        state[4] &+= regE; state[5] &+= regF; state[6] &+= regG; state[7] &+= regH
    }

    @inline(__always)
    private static func UInt32To64(_ byte: UInt8) -> UInt64 { UInt64(byte) }
}

// MARK: - HMAC (FIPS 198-1 / RFC 2104)

package enum PureHMAC: Sendable {
    package static func compute(_ algorithm: OfficeHashAlgorithm, key: [UInt8], data: Data) -> [UInt8] {
        compute(algorithm, key: key, message: [UInt8](data))
    }

    package static func compute(_ algorithm: OfficeHashAlgorithm, key: [UInt8], message: [UInt8]) -> [UInt8] {
        let blockLen = algorithm.blockSize
        let effectiveKey = key.count > blockLen ? OfficeCryptoPrimitives.pureHash(algorithm, key) : key
        var innerPad = [UInt8](repeating: 0x36, count: blockLen)
        var outerPad = [UInt8](repeating: 0x5C, count: blockLen)
        for idx in 0..<effectiveKey.count {
            innerPad[idx] ^= effectiveKey[idx]
            outerPad[idx] ^= effectiveKey[idx]
        }
        var innerInput = [UInt8]()
        innerInput.reserveCapacity(blockLen + message.count)
        innerInput.append(contentsOf: innerPad)
        innerInput.append(contentsOf: message)
        let innerHash = OfficeCryptoPrimitives.pureHash(algorithm, innerInput)

        var outerInput = [UInt8]()
        outerInput.reserveCapacity(blockLen + innerHash.count)
        outerInput.append(contentsOf: outerPad)
        outerInput.append(contentsOf: innerHash)
        return OfficeCryptoPrimitives.pureHash(algorithm, outerInput)
    }
}

// MARK: - AES-128/192/256 (FIPS 197)

package struct PureAES: Sendable {
    private static let forwardSBox: [UInt8] = [
        0x63, 0x7C, 0x77, 0x7B, 0xF2, 0x6B, 0x6F, 0xC5, 0x30, 0x01, 0x67, 0x2B, 0xFE, 0xD7, 0xAB, 0x76,
        0xCA, 0x82, 0xC9, 0x7D, 0xFA, 0x59, 0x47, 0xF0, 0xAD, 0xD4, 0xA2, 0xAF, 0x9C, 0xA4, 0x72, 0xC0,
        0xB7, 0xFD, 0x93, 0x26, 0x36, 0x3F, 0xF7, 0xCC, 0x34, 0xA5, 0xE5, 0xF1, 0x71, 0xD8, 0x31, 0x15,
        0x04, 0xC7, 0x23, 0xC3, 0x18, 0x96, 0x05, 0x9A, 0x07, 0x12, 0x80, 0xE2, 0xEB, 0x27, 0xB2, 0x75,
        0x09, 0x83, 0x2C, 0x1A, 0x1B, 0x6E, 0x5A, 0xA0, 0x52, 0x3B, 0xD6, 0xB3, 0x29, 0xE3, 0x2F, 0x84,
        0x53, 0xD1, 0x00, 0xED, 0x20, 0xFC, 0xB1, 0x5B, 0x6A, 0xCB, 0xBE, 0x39, 0x4A, 0x4C, 0x58, 0xCF,
        0xD0, 0xEF, 0xAA, 0xFB, 0x43, 0x4D, 0x33, 0x85, 0x45, 0xF9, 0x02, 0x7F, 0x50, 0x3C, 0x9F, 0xA8,
        0x51, 0xA3, 0x40, 0x8F, 0x92, 0x9D, 0x38, 0xF5, 0xBC, 0xB6, 0xDA, 0x21, 0x10, 0xFF, 0xF3, 0xD2,
        0xCD, 0x0C, 0x13, 0xEC, 0x5F, 0x97, 0x44, 0x17, 0xC4, 0xA7, 0x7E, 0x3D, 0x64, 0x5D, 0x19, 0x73,
        0x60, 0x81, 0x4F, 0xDC, 0x22, 0x2A, 0x90, 0x88, 0x46, 0xEE, 0xB8, 0x14, 0xDE, 0x5E, 0x0B, 0xDB,
        0xE0, 0x32, 0x3A, 0x0A, 0x49, 0x06, 0x24, 0x5C, 0xC2, 0xD3, 0xAC, 0x62, 0x91, 0x95, 0xE4, 0x79,
        0xE7, 0xC8, 0x37, 0x6D, 0x8D, 0xD5, 0x4E, 0xA9, 0x6C, 0x56, 0xF4, 0xEA, 0x65, 0x7A, 0xAE, 0x08,
        0xBA, 0x78, 0x25, 0x2E, 0x1C, 0xA6, 0xB4, 0xC6, 0xE8, 0xDD, 0x74, 0x1F, 0x4B, 0xBD, 0x8B, 0x8A,
        0x70, 0x3E, 0xB5, 0x66, 0x48, 0x03, 0xF6, 0x0E, 0x61, 0x35, 0x57, 0xB9, 0x86, 0xC1, 0x1D, 0x9E,
        0xE1, 0xF8, 0x98, 0x11, 0x69, 0xD9, 0x8E, 0x94, 0x9B, 0x1E, 0x87, 0xE9, 0xCE, 0x55, 0x28, 0xDF,
        0x8C, 0xA1, 0x89, 0x0D, 0xBF, 0xE6, 0x42, 0x68, 0x41, 0x99, 0x2D, 0x0F, 0xB0, 0x54, 0xBB, 0x16
    ]

    private static let inverseSBox: [UInt8] = [
        0x52, 0x09, 0x6A, 0xD5, 0x30, 0x36, 0xA5, 0x38, 0xBF, 0x40, 0xA3, 0x9E, 0x81, 0xF3, 0xD7, 0xFB,
        0x7C, 0xE3, 0x39, 0x82, 0x9B, 0x2F, 0xFF, 0x87, 0x34, 0x8E, 0x43, 0x44, 0xC4, 0xDE, 0xE9, 0xCB,
        0x54, 0x7B, 0x94, 0x32, 0xA6, 0xC2, 0x23, 0x3D, 0xEE, 0x4C, 0x95, 0x0B, 0x42, 0xFA, 0xC3, 0x4E,
        0x08, 0x2E, 0xA1, 0x66, 0x28, 0xD9, 0x24, 0xB2, 0x76, 0x5B, 0xA2, 0x49, 0x6D, 0x8B, 0xD1, 0x25,
        0x72, 0xF8, 0xF6, 0x64, 0x86, 0x68, 0x98, 0x16, 0xD4, 0xA4, 0x5C, 0xCC, 0x5D, 0x65, 0xB6, 0x92,
        0x6C, 0x70, 0x48, 0x50, 0xFD, 0xED, 0xB9, 0xDA, 0x5E, 0x15, 0x46, 0x57, 0xA7, 0x8D, 0x9D, 0x84,
        0x90, 0xD8, 0xAB, 0x00, 0x8C, 0xBC, 0xD3, 0x0A, 0xF7, 0xE4, 0x58, 0x05, 0xB8, 0xB3, 0x45, 0x06,
        0xD0, 0x2C, 0x1E, 0x8F, 0xCA, 0x3F, 0x0F, 0x02, 0xC1, 0xAF, 0xBD, 0x03, 0x01, 0x13, 0x8A, 0x6B,
        0x3A, 0x91, 0x11, 0x41, 0x4F, 0x67, 0xDC, 0xEA, 0x97, 0xF2, 0xCF, 0xCE, 0xF0, 0xB4, 0xE6, 0x73,
        0x96, 0xAC, 0x74, 0x22, 0xE7, 0xAD, 0x35, 0x85, 0xE2, 0xF9, 0x37, 0xE8, 0x1C, 0x75, 0xDF, 0x6E,
        0x47, 0xF1, 0x1A, 0x71, 0x1D, 0x29, 0xC5, 0x89, 0x6F, 0xB7, 0x62, 0x0E, 0xAA, 0x18, 0xBE, 0x1B,
        0xFC, 0x56, 0x3E, 0x4B, 0xC6, 0xD2, 0x79, 0x20, 0x9A, 0xDB, 0xC0, 0xFE, 0x78, 0xCD, 0x5A, 0xF4,
        0x1F, 0xDD, 0xA8, 0x33, 0x88, 0x07, 0xC7, 0x31, 0xB1, 0x12, 0x10, 0x59, 0x27, 0x80, 0xEC, 0x5F,
        0x60, 0x51, 0x7F, 0xA9, 0x19, 0xB5, 0x4A, 0x0D, 0x2D, 0xE5, 0x7A, 0x9F, 0x93, 0xC9, 0x9C, 0xEF,
        0xA0, 0xE0, 0x3B, 0x4D, 0xAE, 0x2A, 0xF5, 0xB0, 0xC8, 0xEB, 0xBB, 0x3C, 0x83, 0x53, 0x99, 0x61,
        0x17, 0x2B, 0x04, 0x7E, 0xBA, 0x77, 0xD6, 0x26, 0xE1, 0x69, 0x14, 0x63, 0x55, 0x21, 0x0C, 0x7D
    ]

    private static let rconTable: [UInt8] = [0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1B, 0x36]

    private let roundCount: Int
    private let roundKeys: [UInt8]

    package init(key: [UInt8]) throws(OfficeError) {
        guard key.count == 16 || key.count == 24 || key.count == 32 else {
            throw .unsupportedEncryption("Unsupported AES key size: \(key.count * 8) bits")
        }
        let keyWords = key.count / 4
        let rounds = keyWords + 6
        let totalWords = 4 * (rounds + 1)
        var words = [UInt32](repeating: 0, count: totalWords)
        for idx in 0..<keyWords {
            let pos = idx * 4
            words[idx] = (UInt32(key[pos]) << 24) | (UInt32(key[pos + 1]) << 16)
                | (UInt32(key[pos + 2]) << 8) | UInt32(key[pos + 3])
        }
        for idx in keyWords..<totalWords {
            var temp = words[idx - 1]
            if idx.isMultiple(of: keyWords) {
                let rotated = (temp << 8) | (temp >> 24)
                temp = Self.subWord(rotated) ^ (UInt32(Self.rconTable[idx / keyWords]) << 24)
            } else if keyWords > 6 && (idx % keyWords) == 4 {
                temp = Self.subWord(temp)
            }
            words[idx] = words[idx - keyWords] ^ temp
        }
        var expanded = [UInt8](repeating: 0, count: totalWords * 4)
        for idx in 0..<totalWords { storeBE32(words[idx], into: &expanded, offset: idx * 4) }
        self.roundCount = rounds
        self.roundKeys = expanded
    }

    package func encryptBlock(_ block: [UInt8]) throws(OfficeError) -> [UInt8] {
        guard block.count == 16 else { throw .damaged("AES block length (\(block.count)) must be 16 bytes") }
        var state = block
        encryptBlockInPlace(&state, offset: 0)
        return state
    }

    package func decryptBlock(_ block: [UInt8]) throws(OfficeError) -> [UInt8] {
        guard block.count == 16 else { throw .damaged("AES block length (\(block.count)) must be 16 bytes") }
        var state = block
        decryptBlockInPlace(&state, offset: 0)
        return state
    }

    package func cbcEncrypt(_ plaintext: [UInt8], iv initVector: [UInt8]) throws(OfficeError) -> [UInt8] {
        guard initVector.count == 16 else { throw .damaged("Invalid AES IV length: \(initVector.count)") }
        guard plaintext.count.isMultiple(of: 16) else {
            throw .damaged("AES-CBC plaintext (\(plaintext.count)) is not a multiple of 16 bytes")
        }
        guard !plaintext.isEmpty else { return [] }
        var output = plaintext
        var prevBlock = initVector
        for blockOffset in stride(from: 0, to: output.count, by: 16) {
            for idx in 0..<16 { output[blockOffset + idx] ^= prevBlock[idx] }
            encryptBlockInPlace(&output, offset: blockOffset)
            for idx in 0..<16 { prevBlock[idx] = output[blockOffset + idx] }
        }
        return output
    }

    package func cbcDecrypt(_ ciphertext: [UInt8], iv initVector: [UInt8]) throws(OfficeError) -> [UInt8] {
        guard initVector.count == 16 else { throw .damaged("Invalid AES IV length: \(initVector.count)") }
        guard ciphertext.count.isMultiple(of: 16) else {
            throw .damaged("AES-CBC ciphertext (\(ciphertext.count)) is not a multiple of 16 bytes")
        }
        guard !ciphertext.isEmpty else { return [] }
        var output = ciphertext
        var prevCipher = initVector
        var nextCipher = [UInt8](repeating: 0, count: 16)
        for blockOffset in stride(from: 0, to: output.count, by: 16) {
            for idx in 0..<16 { nextCipher[idx] = output[blockOffset + idx] }
            decryptBlockInPlace(&output, offset: blockOffset)
            for idx in 0..<16 {
                output[blockOffset + idx] ^= prevCipher[idx]
                prevCipher[idx] = nextCipher[idx]
            }
        }
        return output
    }

    package func ecbEncrypt(_ plaintext: [UInt8]) throws(OfficeError) -> [UInt8] {
        guard plaintext.count.isMultiple(of: 16) else {
            throw .damaged("AES-ECB plaintext (\(plaintext.count)) is not a multiple of 16 bytes")
        }
        var output = plaintext
        for blockOffset in stride(from: 0, to: output.count, by: 16) {
            encryptBlockInPlace(&output, offset: blockOffset)
        }
        return output
    }

    package func ecbDecrypt(_ ciphertext: [UInt8]) throws(OfficeError) -> [UInt8] {
        guard ciphertext.count.isMultiple(of: 16) else {
            throw .damaged("AES-ECB ciphertext (\(ciphertext.count)) is not a multiple of 16 bytes")
        }
        var output = ciphertext
        for blockOffset in stride(from: 0, to: output.count, by: 16) {
            decryptBlockInPlace(&output, offset: blockOffset)
        }
        return output
    }

    package static func encryptBlock(_ block: [UInt8], key: [UInt8]) throws(OfficeError) -> [UInt8] {
        try PureAES(key: key).encryptBlock(block)
    }

    package static func decryptBlock(_ block: [UInt8], key: [UInt8]) throws(OfficeError) -> [UInt8] {
        try PureAES(key: key).decryptBlock(block)
    }

    package static func cbcEncrypt(_ data: [UInt8], key: [UInt8], iv initVector: [UInt8]) throws(OfficeError) -> [UInt8] {
        try PureAES(key: key).cbcEncrypt(data, iv: initVector)
    }

    package static func cbcDecrypt(_ data: [UInt8], key: [UInt8], iv initVector: [UInt8]) throws(OfficeError) -> [UInt8] {
        try PureAES(key: key).cbcDecrypt(data, iv: initVector)
    }

    package static func ecbEncrypt(_ data: [UInt8], key: [UInt8]) throws(OfficeError) -> [UInt8] {
        try PureAES(key: key).ecbEncrypt(data)
    }

    package static func ecbDecrypt(_ data: [UInt8], key: [UInt8]) throws(OfficeError) -> [UInt8] {
        try PureAES(key: key).ecbDecrypt(data)
    }
}

extension PureAES {
    private static let forwardRowPerm: [Int] = [0, 5, 10, 15, 4, 9, 14, 3, 8, 13, 2, 7, 12, 1, 6, 11]
    private static let inverseRowPerm: [Int] = [0, 13, 10, 7, 4, 1, 14, 11, 8, 5, 2, 15, 12, 9, 6, 3]

    private static func subWord(_ word: UInt32) -> UInt32 {
        let byte0 = UInt32(forwardSBox[Int((word >> 24) & 0xFF)]) << 24
        let byte1 = UInt32(forwardSBox[Int((word >> 16) & 0xFF)]) << 16
        let byte2 = UInt32(forwardSBox[Int((word >> 8) & 0xFF)]) << 8
        let byte3 = UInt32(forwardSBox[Int(word & 0xFF)])
        return byte0 | byte1 | byte2 | byte3
    }

    private static func xtime(_ byte: UInt8) -> UInt8 {
        let shifted = byte << 1
        return (byte & 0x80) == 0 ? shifted : (shifted ^ 0x1B)
    }

    private static func gfMul(_ lhs: UInt8, _ rhs: UInt8) -> UInt8 {
        var result: UInt8 = 0
        var multiplicand = lhs
        var multiplier = rhs
        while multiplier != 0 {
            if (multiplier & 1) != 0 { result ^= multiplicand }
            multiplicand = xtime(multiplicand)
            multiplier >>= 1
        }
        return result
    }

    private func encryptBlockInPlace(_ buf: inout [UInt8], offset: Int) {
        for idx in 0..<16 { buf[offset + idx] ^= roundKeys[idx] }
        var scratch = [UInt8](repeating: 0, count: 16)
        for round in 1...roundCount {
            for idx in 0..<16 { scratch[idx] = Self.forwardSBox[Int(buf[offset + idx])] }
            for idx in 0..<16 { buf[offset + idx] = scratch[Self.forwardRowPerm[idx]] }
            if round < roundCount { mixColumnsForward(&buf, offset: offset) }
            let rkBase = round * 16
            for idx in 0..<16 { buf[offset + idx] ^= roundKeys[rkBase + idx] }
        }
    }

    private func decryptBlockInPlace(_ buf: inout [UInt8], offset: Int) {
        let lastRK = roundCount * 16
        for idx in 0..<16 { buf[offset + idx] ^= roundKeys[lastRK + idx] }
        var scratch = [UInt8](repeating: 0, count: 16)
        for round in stride(from: roundCount - 1, through: 0, by: -1) {
            for idx in 0..<16 { scratch[idx] = buf[offset + Self.inverseRowPerm[idx]] }
            let rkBase = round * 16
            for idx in 0..<16 { buf[offset + idx] = Self.inverseSBox[Int(scratch[idx])] ^ roundKeys[rkBase + idx] }
            if round > 0 { mixColumnsInverse(&buf, offset: offset) }
        }
    }

    private func mixColumnsForward(_ buf: inout [UInt8], offset: Int) {
        for col in 0..<4 {
            let base = offset + col * 4
            let el0 = buf[base], el1 = buf[base + 1], el2 = buf[base + 2], el3 = buf[base + 3]
            let sum = el0 ^ el1 ^ el2 ^ el3
            buf[base] = el0 ^ sum ^ Self.xtime(el0 ^ el1)
            buf[base + 1] = el1 ^ sum ^ Self.xtime(el1 ^ el2)
            buf[base + 2] = el2 ^ sum ^ Self.xtime(el2 ^ el3)
            buf[base + 3] = el3 ^ sum ^ Self.xtime(el3 ^ el0)
        }
    }

    private func mixColumnsInverse(_ buf: inout [UInt8], offset: Int) {
        for col in 0..<4 {
            let base = offset + col * 4
            let el0 = buf[base], el1 = buf[base + 1], el2 = buf[base + 2], el3 = buf[base + 3]
            buf[base] = Self.gfMul(el0, 0x0E) ^ Self.gfMul(el1, 0x0B) ^ Self.gfMul(el2, 0x0D) ^ Self.gfMul(el3, 0x09)
            buf[base + 1] = Self.gfMul(el0, 0x09) ^ Self.gfMul(el1, 0x0E) ^ Self.gfMul(el2, 0x0B) ^ Self.gfMul(el3, 0x0D)
            buf[base + 2] = Self.gfMul(el0, 0x0D) ^ Self.gfMul(el1, 0x09) ^ Self.gfMul(el2, 0x0E) ^ Self.gfMul(el3, 0x0B)
            buf[base + 3] = Self.gfMul(el0, 0x0B) ^ Self.gfMul(el1, 0x0D) ^ Self.gfMul(el2, 0x09) ^ Self.gfMul(el3, 0x0E)
        }
    }
}

// MARK: - Bitwise and Padding Helpers

@inline(__always)
private func rotr32(_ value: UInt32, _ shift: UInt32) -> UInt32 { (value >> shift) | (value << (32 - shift)) }

@inline(__always)
private func rotr64(_ value: UInt64, _ shift: UInt64) -> UInt64 { (value >> shift) | (value << (64 - shift)) }

@inline(__always)
private func writeLE32(_ value: UInt32, into buffer: inout [UInt8]) {
    buffer[0] = UInt8(truncatingIfNeeded: value)
    buffer[1] = UInt8(truncatingIfNeeded: value >> 8)
    buffer[2] = UInt8(truncatingIfNeeded: value >> 16)
    buffer[3] = UInt8(truncatingIfNeeded: value >> 24)
}

@inline(__always)
func storeBE32(_ value: UInt32, into buffer: inout [UInt8], offset: Int) {
    buffer[offset] = UInt8(truncatingIfNeeded: value >> 24)
    buffer[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
    buffer[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
    buffer[offset + 3] = UInt8(truncatingIfNeeded: value)
}

@inline(__always)
func storeBE64(_ value: UInt64, into buffer: inout [UInt8], offset: Int) {
    for idx in 0..<8 {
        buffer[offset + idx] = UInt8(truncatingIfNeeded: value >> ((7 - idx) * 8))
    }
}

private func padMD64(_ bytes: [UInt8]) -> [UInt8] {
    let bitLength = UInt64(bytes.count) &* 8
    let remainder = (bytes.count + 1) % 64
    let zeroPadCount = remainder <= 56 ? (56 - remainder) : (120 - remainder)
    var padded = [UInt8]()
    padded.reserveCapacity(bytes.count + 1 + zeroPadCount + 8)
    padded.append(contentsOf: bytes)
    padded.append(0x80)
    if zeroPadCount > 0 { padded.append(contentsOf: repeatElement(UInt8(0), count: zeroPadCount)) }
    var lenBytes = [UInt8](repeating: 0, count: 8)
    storeBE64(bitLength, into: &lenBytes, offset: 0)
    padded.append(contentsOf: lenBytes)
    return padded
}

private func padMD128(_ bytes: [UInt8]) -> [UInt8] {
    let byteCount64 = UInt64(bytes.count)
    let remainder = (bytes.count + 1) % 128
    let zeroPadCount = remainder <= 112 ? (112 - remainder) : (240 - remainder)
    var padded = [UInt8]()
    padded.reserveCapacity(bytes.count + 1 + zeroPadCount + 16)
    padded.append(contentsOf: bytes)
    padded.append(0x80)
    if zeroPadCount > 0 { padded.append(contentsOf: repeatElement(UInt8(0), count: zeroPadCount)) }
    var lenBytes = [UInt8](repeating: 0, count: 16)
    storeBE64(byteCount64 >> 61, into: &lenBytes, offset: 0)
    storeBE64(byteCount64 << 3, into: &lenBytes, offset: 8)
    padded.append(contentsOf: lenBytes)
    return padded
}
