import Foundation
import SwiftOfficeCore

// MARK: - [MS-OFFCRYPTO] BIFF8 FILEPASS Decryptor (XOR Method 1, Binary RC4 MD5, CryptoAPI RC4 SHA-1)

enum BIFF8StreamDecryptor {
    static let defaultVelvetSweatshop = "VelvetSweatshop"

    private static let padArray: [UInt8] = [
        0xBB, 0xFF, 0xFF, 0xBA, 0xFF, 0xFF, 0xB9, 0x80,
        0x00, 0xBE, 0x0F, 0x00, 0xBF, 0x0F, 0x00
    ]

    private static let initialCode: [UInt16] = [
        0xE1F0, 0x1D0F, 0xCC9C, 0x84C0, 0x110C, 0x0E10, 0xF1CE, 0x313E,
        0x1872, 0xE139, 0xD40F, 0x84F9, 0x280C, 0xA96A, 0x4EC3
    ]

    private static let xorMatrix: [UInt16] = [
        0xAEFC, 0x4DD9, 0x9BB2, 0x2745, 0x4E8A, 0x9D14, 0x2A09,
        0x7B61, 0xF6C2, 0xFDA5, 0xEB6B, 0xC6F7, 0x9DCF, 0x2BBF,
        0x4563, 0x8AC6, 0x05AD, 0x0B5A, 0x16B4, 0x2D68, 0x5AD0,
        0x0375, 0x06EA, 0x0DD4, 0x1BA8, 0x3750, 0x6EA0, 0xDD40,
        0xD849, 0xA0B3, 0x5147, 0xA28E, 0x553D, 0xAA7A, 0x44D5,
        0x6F45, 0xDE8A, 0xAD35, 0x4A4B, 0x9496, 0x390D, 0x721A,
        0xEB23, 0xC667, 0x9CEF, 0x29FF, 0x53FE, 0xA7FC, 0x5FD9,
        0x47D3, 0x8FA6, 0x0F6D, 0x1EDA, 0x3DB4, 0x7B68, 0xF6D0,
        0xB861, 0x60E3, 0xC1C6, 0x93AD, 0x377B, 0x6EF6, 0xDDEC,
        0x45A0, 0x8B40, 0x06A1, 0x0D42, 0x1A84, 0x3508, 0x6A10,
        0xAA51, 0x4483, 0x8906, 0x022D, 0x045A, 0x08B4, 0x1168,
        0x76B4, 0xED68, 0xCAF1, 0x85C3, 0x1BA7, 0x374E, 0x6E9C,
        0x3730, 0x6E60, 0xDCC0, 0xA9A1, 0x4363, 0x86C6, 0x1DAD,
        0x3331, 0x6662, 0xCCC4, 0x89A9, 0x0373, 0x06E6, 0x0DCC,
        0x1021, 0x2042, 0x4084, 0x8108, 0x1231, 0x2462, 0x48C4
    ]

    private static let unencryptedRecordTypes: Set<UInt16> = [
        0x0809, 0x0409, 0x0209, // BOF
        0x002F,                 // FILEPASS
        0x0194,                 // USREXCL
        0x0195,                 // FILELOCK
        0x00E1,                 // INTERFACEHDR
        0x0196,                 // RRDINFO
        0x0138                  // RRDHEAD
    ]

    static func decryptIfNeeded(stream: Data, password: String?) throws(OfficeError) -> Data {
        guard let filePassPayload = locateFilePass(in: stream) else {
            return stream
        }
        let candidates: [String]
        if let pwd = password, !pwd.isEmpty {
            candidates = pwd == defaultVelvetSweatshop ? [pwd] : [pwd, defaultVelvetSweatshop]
        } else {
            candidates = [defaultVelvetSweatshop]
        }

        guard filePassPayload.count >= 2 else {
            throw .damaged("Malformed BIFF8 FILEPASS record")
        }
        let encType = try BinaryCursor.uint16LE(Data(filePassPayload), at: 0)
        switch encType {
        case 0x0000:
            return try decryptXORStream(stream: stream, filePass: Data(filePassPayload), candidates: candidates)
        case 0x0001:
            return try decryptRC4Stream(stream: stream, filePass: Data(filePassPayload), candidates: candidates)
        default:
            throw .unsupportedEncryption("Unsupported BIFF8 FILEPASS encryption type 0x\(String(encType, radix: 16))")
        }
    }

    /// Files without a password of their own use the default one, so it is always tried.
    private static func passwordError(_ candidates: [String]) -> OfficeError {
        candidates == [defaultVelvetSweatshop] ? .passwordRequired : .wrongPassword
    }

    private static func locateFilePass(in stream: Data) -> Data.SubSequence? {
        var cursor = BinaryCursor(stream)
        while cursor.hasBytes(4) {
            guard let recType = try? cursor.readUInt16LE(),
                  let recLen16 = try? cursor.readUInt16LE() else { break }
            let recLen = Int(recLen16)
            guard let payload = try? cursor.readSlice(recLen) else { break }
            if recType == 0x002F { return payload }
            if recType == 0x000A { break }
        }
        return nil
    }

    // MARK: Method 1 XOR Obfuscation ([MS-OFFCRYPTO] §2.3.7)

    static func createPasswordVerifierMethod1(_ passwordASCII: [UInt8]) -> UInt16 {
        let pw = Array(passwordASCII.prefix(15))
        var verifier: UInt16 = 0
        var arr: [UInt8] = [UInt8(pw.count)]
        arr.append(contentsOf: pw)
        for byte in arr.reversed() {
            let high: UInt16 = (verifier & 0x4000) != 0 ? 1 : 0
            verifier = ((verifier << 1) & 0x7FFF) | high
            verifier ^= UInt16(byte)
        }
        return verifier ^ 0xCE4B
    }

    static func createXorKeyMethod1(_ passwordASCII: [UInt8]) -> UInt16 {
        let pw = Array(passwordASCII.prefix(15))
        guard !pw.isEmpty else { return 0 }
        var key = initialCode[pw.count - 1]
        var currentElem = 0x68
        for var byte in pw.reversed() {
            for _ in 0 ..< 7 {
                if (byte & 0x40) != 0 {
                    key ^= xorMatrix[currentElem]
                }
                byte &<<= 1
                currentElem -= 1
            }
        }
        return key
    }

    static func createXorArrayMethod1(_ passwordASCII: [UInt8]) -> [UInt8] {
        let pw = Array(passwordASCII.prefix(15))
        let xorKey = createXorKeyMethod1(pw)
        let keyMSB = UInt8((xorKey >> 8) & 0xFF)
        let keyLSB = UInt8(xorKey & 0xFF)
        var obf = [UInt8](repeating: 0, count: 16)
        var idx = pw.count
        if idx % 2 == 1 {
            obf[idx] = xorRor(padArray[0], keyMSB)
            idx -= 1
            obf[idx] = xorRor(pw[pw.count - 1], keyLSB)
        }
        while idx > 0 {
            idx -= 1
            obf[idx] = xorRor(pw[idx], keyMSB)
            idx -= 1
            obf[idx] = xorRor(pw[idx], keyLSB)
        }
        idx = 15
        var padIdx = 15 - pw.count
        while padIdx > 0 {
            obf[idx] = xorRor(padArray[padIdx], keyMSB)
            idx -= 1
            padIdx -= 1
            obf[idx] = xorRor(padArray[padIdx], keyLSB)
            idx -= 1
            padIdx -= 1
        }
        return obf
    }

    private static func xorRor(_ b1: UInt8, _ b2: UInt8) -> UInt8 {
        let x = b1 ^ b2
        return (x >> 1) | (x << 7)
    }

    private static func decryptXORStream(
        stream: Data,
        filePass: Data,
        candidates: [String]
    ) throws(OfficeError) -> Data {
        guard filePass.count >= 6 else {
            throw .damaged("Truncated BIFF8 XOR FILEPASS payload")
        }
        let expectedKey = try BinaryCursor.uint16LE(filePass, at: 2)
        let expectedHash = try BinaryCursor.uint16LE(filePass, at: 4)

        var matchedArray: [UInt8]?
        for candidate in candidates {
            let ascii = Array(candidate.utf8.prefix(15))
            guard !ascii.isEmpty else { continue }
            if createPasswordVerifierMethod1(ascii) == expectedHash && createXorKeyMethod1(ascii) == expectedKey {
                matchedArray = createXorArrayMethod1(ascii)
                break
            }
        }
        guard let xorArray = matchedArray else {
            throw Self.passwordError(candidates)
        }

        var bytes = [UInt8](stream)
        var pos = 0
        while pos + 4 <= bytes.count {
            let recType = UInt16(bytes[pos]) | (UInt16(bytes[pos + 1]) << 8)
            let recLen = Int(UInt16(bytes[pos + 2]) | (UInt16(bytes[pos + 3]) << 8))
            let payloadStart = pos + 4
            guard payloadStart + recLen <= bytes.count else { break }

            if recType == 0x002F {
                bytes[pos] = 0x00
                bytes[pos + 1] = 0x00
            } else if !unencryptedRecordTypes.contains(recType) && recLen > 0 {
                let skipPrefix = (recType == 0x0085) ? min(4, recLen) : 0
                let baseXorIdx = (payloadStart + recLen) % 16
                for i in skipPrefix ..< recLen {
                    var val = bytes[payloadStart + i] ^ xorArray[(baseXorIdx + i) % 16]
                    val = (val >> 5) | (val << 3)
                    bytes[payloadStart + i] = val
                }
            }
            pos = payloadStart + recLen
        }
        return Data(bytes)
    }

    // MARK: Binary RC4 ([MS-OFFCRYPTO] §2.3.6) and CryptoAPI RC4 (§2.3.5)

    private static func decryptRC4Stream(
        stream: Data,
        filePass: Data,
        candidates: [String]
    ) throws(OfficeError) -> Data {
        guard filePass.count >= 6 else {
            throw .damaged("Truncated BIFF8 RC4 FILEPASS header")
        }
        let vMajor = try BinaryCursor.uint16LE(filePass, at: 2)
        let vMinor = try BinaryCursor.uint16LE(filePass, at: 4)

        if vMajor == 1 && vMinor == 1 {
            guard filePass.count >= 54 else {
                throw .damaged("Truncated BIFF8 Binary RC4 verifier")
            }
            let salt = Array(filePass[6 ..< 22])
            let encVerifier = Array(filePass[22 ..< 38])
            let encVerifierHash = Array(filePass[38 ..< 54])

            for candidate in candidates {
                let baseHash = deriveBinaryRC4BaseHash(password: candidate, salt: salt)
                let block0Key = deriveBinaryRC4BlockKey(baseHash: baseHash, block: 0)
                var rc4 = PureRC4State(key: block0Key)
                let verifier = rc4.process(encVerifier)
                let verifierHash = rc4.process(encVerifierHash)
                if OfficeCryptoPrimitives.constantTimeEqual(PureMD5.hash(verifier), verifierHash) {
                    return applyRC4RecordDecryption(stream: stream) { block in
                        deriveBinaryRC4BlockKey(baseHash: baseHash, block: block)
                    }
                }
            }
            throw Self.passwordError(candidates)
        }

        if (2 ... 4).contains(vMajor) && vMinor == 2 {
            return try decryptCryptoAPIRC4(stream: stream, filePass: filePass, candidates: candidates)
        }

        throw .unsupportedEncryption("Unsupported BIFF8 RC4 version \(vMajor).\(vMinor)")
    }

    private static func decryptCryptoAPIRC4(
        stream: Data,
        filePass: Data,
        candidates: [String]
    ) throws(OfficeError) -> Data {
        guard filePass.count >= 14 else {
            throw .damaged("Truncated BIFF8 CryptoAPI RC4 header")
        }
        let rawHeaderSize = try BinaryCursor.uint32LE(filePass, at: 10)
        guard UInt64(rawHeaderSize) <= UInt64(filePass.count),
              let headerSize = Int(exactly: rawHeaderSize) else {
            throw .damaged("Malformed BIFF8 CryptoAPI EncryptionHeader")
        }
        let headerStart = 14
        let (verifierOffset, verOv) = headerStart.addingReportingOverflow(headerSize)
        let (verifierMinEnd, endOv) = verifierOffset.addingReportingOverflow(40)
        guard !verOv, !endOv, headerSize >= 32, verifierMinEnd <= filePass.count else {
            throw .damaged("Malformed BIFF8 CryptoAPI EncryptionHeader")
        }
        let rawKeyBits32 = try BinaryCursor.uint32LE(filePass, at: headerStart + 16)
        guard rawKeyBits32 <= 1_024 else {
            throw .damaged("Malformed BIFF8 CryptoAPI EncryptionHeader keySize")
        }
        let keyBits = rawKeyBits32 == 0 ? 40 : Int(rawKeyBits32)
        let keyByteLen = max(5, min(16, keyBits / 8))

        let rawSaltSize = try BinaryCursor.uint32LE(filePass, at: verifierOffset)
        guard rawSaltSize == 16 else {
            throw .damaged("Malformed BIFF8 CryptoAPI EncryptionVerifier")
        }
        let salt = Array(filePass[(verifierOffset + 4) ..< (verifierOffset + 20)])
        let encVerifier = Array(filePass[(verifierOffset + 20) ..< (verifierOffset + 36)])
        let rawHashSize = try BinaryCursor.uint32LE(filePass, at: verifierOffset + 36)
        guard rawHashSize <= 64 else {
            throw .damaged("Malformed BIFF8 CryptoAPI verifierHashSize")
        }
        let hashSize = Int(rawHashSize)
        let encHashEnd = min(filePass.count, verifierOffset + 40 + max(20, hashSize))
        guard encHashEnd >= verifierOffset + 60 else {
            throw .damaged("Truncated BIFF8 CryptoAPI verifier hash")
        }
        let encVerifierHash = Array(filePass[(verifierOffset + 40) ..< (verifierOffset + 60)])

        for candidate in candidates {
            let h0 = deriveCryptoAPIBaseHash(password: candidate, salt: salt)
            let block0Key = deriveCryptoAPIBlockKey(h0: h0, block: 0, keyByteLen: keyByteLen, is40Bit: keyBits == 40)
            var rc4 = PureRC4State(key: block0Key)
            let verifier = rc4.process(encVerifier)
            let verifierHash = rc4.process(encVerifierHash)
            let expected = OfficeCryptoPrimitives.sha1(Data(verifier))
            if OfficeCryptoPrimitives.constantTimeEqual(Array(expected.prefix(20)), verifierHash) {
                return applyRC4RecordDecryption(stream: stream) { block in
                    deriveCryptoAPIBlockKey(h0: h0, block: block, keyByteLen: keyByteLen, is40Bit: keyBits == 40)
                }
            }
        }
        throw Self.passwordError(candidates)
    }

    private static func deriveBinaryRC4BaseHash(password: String, salt: [UInt8]) -> [UInt8] {
        var utf16Bytes: [UInt8] = []
        for unit in password.prefix(16).utf16 {
            utf16Bytes.append(UInt8(truncatingIfNeeded: unit))
            utf16Bytes.append(UInt8(truncatingIfNeeded: unit >> 8))
        }
        let h0 = PureMD5.hash(utf16Bytes)
        let trunc5 = Array(h0.prefix(5))
        var combined: [UInt8] = []
        combined.reserveCapacity(21 * 16)
        for _ in 0 ..< 16 {
            combined.append(contentsOf: trunc5)
            combined.append(contentsOf: salt)
        }
        return Array(PureMD5.hash(combined).prefix(5))
    }

    private static func deriveBinaryRC4BlockKey(baseHash: [UInt8], block: UInt32) -> [UInt8] {
        var input = baseHash
        input.append(UInt8(truncatingIfNeeded: block))
        input.append(UInt8(truncatingIfNeeded: block >> 8))
        input.append(UInt8(truncatingIfNeeded: block >> 16))
        input.append(UInt8(truncatingIfNeeded: block >> 24))
        return PureMD5.hash(input)
    }

    private static func deriveCryptoAPIBaseHash(password: String, salt: [UInt8]) -> [UInt8] {
        var buf = salt
        for unit in password.prefix(255).utf16 {
            buf.append(UInt8(truncatingIfNeeded: unit))
            buf.append(UInt8(truncatingIfNeeded: unit >> 8))
        }
        return OfficeCryptoPrimitives.sha1(Data(buf))
    }

    private static func deriveCryptoAPIBlockKey(
        h0: [UInt8],
        block: UInt32,
        keyByteLen: Int,
        is40Bit: Bool
    ) -> [UInt8] {
        var buf = h0
        buf.append(UInt8(truncatingIfNeeded: block))
        buf.append(UInt8(truncatingIfNeeded: block >> 8))
        buf.append(UInt8(truncatingIfNeeded: block >> 16))
        buf.append(UInt8(truncatingIfNeeded: block >> 24))
        let digest = OfficeCryptoPrimitives.sha1(Data(buf))
        // §2.3.5.2: a 40-bit key is filled with zeros to 128 bits, which RC4 does not treat like the short key.
        return is40Bit ? digest.prefix(5) + [UInt8](repeating: 0, count: 11) : Array(digest.prefix(keyByteLen))
    }

    private static func applyRC4RecordDecryption(
        stream: Data,
        blockKey: (UInt32) -> [UInt8]
    ) -> Data {
        var bytes = [UInt8](stream)
        var currentBlock: UInt32 = UInt32.max
        var rc4 = PureRC4State(key: [0])

        func stepByte(at streamPos: Int, decrypt: Bool) {
            let blk = UInt32(streamPos / 1024)
            if blk != currentBlock {
                currentBlock = blk
                rc4 = PureRC4State(key: blockKey(blk))
            }
            let ks = rc4.nextByte()
            if decrypt { bytes[streamPos] ^= ks }
        }

        var pos = 0
        while pos + 4 <= bytes.count {
            let recType = UInt16(bytes[pos]) | (UInt16(bytes[pos + 1]) << 8)
            let recLen = Int(UInt16(bytes[pos + 2]) | (UInt16(bytes[pos + 3]) << 8))
            let payloadStart = pos + 4
            guard payloadStart + recLen <= bytes.count else { break }

            for hPos in pos ..< payloadStart { stepByte(at: hPos, decrypt: false) }

            if recType == 0x002F {
                for pPos in payloadStart ..< (payloadStart + recLen) { stepByte(at: pPos, decrypt: false) }
                bytes[pos] = 0x00
                bytes[pos + 1] = 0x00
            } else if unencryptedRecordTypes.contains(recType) {
                for pPos in payloadStart ..< (payloadStart + recLen) { stepByte(at: pPos, decrypt: false) }
            } else if recType == 0x0085 {
                let plainPrefix = min(4, recLen)
                for pPos in payloadStart ..< (payloadStart + plainPrefix) { stepByte(at: pPos, decrypt: false) }
                for pPos in (payloadStart + plainPrefix) ..< (payloadStart + recLen) { stepByte(at: pPos, decrypt: true) }
            } else {
                for pPos in payloadStart ..< (payloadStart + recLen) { stepByte(at: pPos, decrypt: true) }
            }
            pos = payloadStart + recLen
        }
        return Data(bytes)
    }
}

// MARK: - RFC 1321 MD5 and RC4 Primitives

private struct PureRC4State {
    private var s: [UInt8]
    private var i: Int = 0
    private var j: Int = 0

    init(key: [UInt8]) {
        var state = Array(UInt8(0) ... UInt8(255))
        if !key.isEmpty {
            var jAcc = 0
            for idx in 0 ..< 256 {
                jAcc = (jAcc + Int(state[idx]) + Int(key[idx % key.count])) & 0xFF
                state.swapAt(idx, jAcc)
            }
        }
        self.s = state
    }

    mutating func nextByte() -> UInt8 {
        i = (i + 1) & 0xFF
        j = (j + Int(s[i])) & 0xFF
        s.swapAt(i, j)
        return s[(Int(s[i]) + Int(s[j])) & 0xFF]
    }

    mutating func process(_ input: [UInt8]) -> [UInt8] {
        input.map { $0 ^ nextByte() }
    }
}

private enum PureMD5 {
    private static let shifts: [UInt32] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
    ]

    private static let kTable: [UInt32] = [
        0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
        0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
        0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
        0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
        0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
        0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
        0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
        0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
    ]

    static func hash(_ message: [UInt8]) -> [UInt8] {
        var msg = message
        let bitLen = UInt64(message.count) &* 8
        msg.append(0x80)
        while (msg.count % 64) != 56 { msg.append(0x00) }
        for shift in stride(from: 0, to: 64, by: 8) {
            msg.append(UInt8(truncatingIfNeeded: bitLen >> shift))
        }

        var a0: UInt32 = 0x67452301
        var b0: UInt32 = 0xefcdab89
        var c0: UInt32 = 0x98badcfe
        var d0: UInt32 = 0x10325476

        var m = [UInt32](repeating: 0, count: 16)
        for chunkStart in stride(from: 0, to: msg.count, by: 64) {
            for w in 0 ..< 16 {
                let p = chunkStart + w * 4
                m[w] = UInt32(msg[p])
                    | (UInt32(msg[p + 1]) << 8)
                    | (UInt32(msg[p + 2]) << 16)
                    | (UInt32(msg[p + 3]) << 24)
            }
            var a = a0, b = b0, c = c0, d = d0
            for i in 0 ..< 64 {
                let f: UInt32
                let g: Int
                if i < 16 {
                    f = (b & c) | ((~b) & d)
                    g = i
                } else if i < 32 {
                    f = (d & b) | ((~d) & c)
                    g = (5 * i + 1) % 16
                } else if i < 48 {
                    f = b ^ c ^ d
                    g = (3 * i + 5) % 16
                } else {
                    f = c ^ (b | (~d))
                    g = (7 * i) % 16
                }
                let temp = d
                d = c
                c = b
                let sum = a &+ f &+ kTable[i] &+ m[g]
                let s = shifts[i]
                b = b &+ ((sum << s) | (sum >> (32 - s)))
                a = temp
            }
            a0 &+= a
            b0 &+= b
            c0 &+= c
            d0 &+= d
        }

        var out = [UInt8](repeating: 0, count: 16)
        for (idx, word) in [a0, b0, c0, d0].enumerated() {
            out[idx * 4] = UInt8(truncatingIfNeeded: word)
            out[idx * 4 + 1] = UInt8(truncatingIfNeeded: word >> 8)
            out[idx * 4 + 2] = UInt8(truncatingIfNeeded: word >> 16)
            out[idx * 4 + 3] = UInt8(truncatingIfNeeded: word >> 24)
        }
        return out
    }
}
