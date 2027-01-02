import Foundation

/// How a file is encrypted, readable without the password. The algorithms are names, such as `AES`.
public struct EncryptionMetadata: Sendable, Hashable, Codable {
    /// `agile` is used by Office 2010 and later. `standard` is older, and also stands for `.xls` encryption.
    public enum Scheme: String, Sendable, Hashable, Codable {
        case agile
        case standard
        case odf
    }

    public var scheme: Scheme
    public var cipherAlgorithm: String
    public var keyBits: Int
    public var hashAlgorithm: String
    public var spinCount: Int

    package init(scheme: Scheme, cipherAlgorithm: String, keyBits: Int, hashAlgorithm: String, spinCount: Int) {
        self.scheme = scheme
        self.cipherAlgorithm = cipherAlgorithm
        self.keyBits = keyBits
        self.hashAlgorithm = hashAlgorithm
        self.spinCount = spinCount
    }
}

/// `[MS-OFFCRYPTO]` Agile (v4.4) and Standard (v2.2 / v3.2 / v4.2) OOXML encryption and decryption.
package enum OOXMLCrypto: Sendable {
    /// Upper bound on KDF spin iterations accepted during decryption or inspection.
    package static let maxAllowedSpinCount = 5_000_000

    private static let encryptionInfoStreamName = "EncryptionInfo"
    private static let encryptedPackageStreamName = "EncryptedPackage"
    private static let agileSegmentSize = 4096
    private static let standardSpinCount = 50_000
    private static let passwordEncryptorURI = "http://schemas.microsoft.com/office/2006/keyEncryptor/password"

    private enum AgileBlockKeys {
        static let verifierInput: [UInt8] = [0xFE, 0xA7, 0xD2, 0x76, 0x3B, 0x4B, 0x9E, 0x79]
        static let verifierHash: [UInt8] = [0xD7, 0xAA, 0x0F, 0x6D, 0x30, 0x61, 0x34, 0x4E]
        static let keyValue: [UInt8] = [0x14, 0x6E, 0x0B, 0xE7, 0xAB, 0xAC, 0xD0, 0xD6]
        static let hmacKey: [UInt8] = [0x5F, 0xB2, 0xAD, 0x01, 0x0C, 0xB9, 0xE1, 0xF6]
        static let hmacValue: [UInt8] = [0xA0, 0x67, 0x7F, 0x02, 0xB2, 0x2C, 0x84, 0x33]
    }

    /// Returns `true` if and only if `data` is a valid CFB container whose root contains
    /// both `"EncryptionInfo"` and `"EncryptedPackage"`.
    package static func isEncryptedOOXML(_ data: Data, limits: SecurityLimits = .standard) -> Bool {
        guard CFBContainer.hasCFBSignature(data),
              let container = try? CFBContainer(data: data, limits: limits) else {
            return false
        }
        let infoName = resolveRootEntry(named: encryptionInfoStreamName, in: container)
        let pkgName = resolveRootEntry(named: encryptedPackageStreamName, in: container)
        return infoName != nil && pkgName != nil
    }

    /// Parses `EncryptionInfo` from an encrypted OOXML container without requiring a password.
    package static func inspect(_ data: Data, limits: SecurityLimits = .standard) throws(OfficeError) -> EncryptionMetadata {
        let streams = try extractCryptoStreams(from: data, limits: limits)
        let version = try readEncryptionVersion(from: streams.encryptionInfo)
        if version.major == 4 && version.minor == 4 {
            let agile = try parseAgileDescriptor(from: streams.encryptionInfo, limits: limits)
            return EncryptionMetadata(
                scheme: .agile,
                cipherAlgorithm: agile.keyData.cipherAlgorithm,
                keyBits: agile.keyData.keyBits,
                hashAlgorithm: agile.keyData.hashAlgorithm.rawValue,
                spinCount: agile.passwordKey.spinCount
            )
        }
        if (2...4).contains(version.major) && version.minor == 2 {
            let standard = try parseStandardDescriptor(from: streams.encryptionInfo)
            return EncryptionMetadata(
                scheme: .standard,
                cipherAlgorithm: "AES",
                keyBits: standard.keyBits,
                hashAlgorithm: OfficeHashAlgorithm.sha1.rawValue,
                spinCount: standardSpinCount
            )
        }
        throw .unsupportedEncryption("Unsupported Office encryption version \(version.major).\(version.minor)")
    }

    /// Decrypts an `[MS-OFFCRYPTO]` Agile (v4.4) or Standard (v2.2, v3.2, v4.2) encrypted OOXML package.
    /// Agile verifies an HMAC before it decrypts the package and throws `.damaged` for a changed file. Standard has no integrity check.
    package static func decrypt(
        _ data: Data,
        password: String,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        guard !password.isEmpty else { throw .passwordRequired }
        let streams = try extractCryptoStreams(from: data, limits: limits)
        let version = try readEncryptionVersion(from: streams.encryptionInfo)
        if version.major == 4 && version.minor == 4 {
            let agile = try parseAgileDescriptor(from: streams.encryptionInfo, limits: limits)
            return try decryptAgilePackage(
                descriptor: agile,
                encryptedPackage: streams.encryptedPackage,
                password: password,
                limits: limits
            )
        }
        if (2...4).contains(version.major) && version.minor == 2 {
            let standard = try parseStandardDescriptor(from: streams.encryptionInfo)
            return try decryptStandardPackage(
                descriptor: standard,
                encryptedPackage: streams.encryptedPackage,
                password: password,
                limits: limits
            )
        }
        throw .unsupportedEncryption("Unsupported Office encryption version \(version.major).\(version.minor)")
    }

    /// Encrypts an OOXML ZIP package into an `[MS-OFFCRYPTO]` Agile v4.4 (`AES-256-CBC` / `SHA512`) CFB container.
    package static func encrypt(
        _ packageData: Data,
        password: String,
        spinCount: Int = 100_000,
        limits: SecurityLimits = .default
    ) throws(OfficeError) -> Data {
        // EncryptedPackage starts with an eight-byte length and pads the last AES block.
        let padding = (16 - packageData.count % 16) % 16
        let (streamSize, overflow) = packageData.count.addingReportingOverflow(8 + padding)
        guard !overflow, streamSize <= min(limits.maxEntryUncompressedSize, limits.maxTotalUncompressedSize, limits.maxArchiveSize) else {
            throw .limitExceeded("EncryptedPackage exceeds the configured size limit")
        }
        let effectiveSpinCount = min(max(spinCount, 0), maxAllowedSpinCount)
        let keyDataSalt = try OfficeCryptoPrimitives.randomBytes(count: 16)
        let secretKey = try OfficeCryptoPrimitives.randomBytes(count: 32)
        let wrappedPassword = try buildAgilePasswordWrap(
            password: password,
            secretKey: secretKey,
            spinCount: effectiveSpinCount
        )
        let encryptedPackageBytes = try encryptAgileSegments(
            packageData: packageData,
            secretKey: secretKey,
            keyDataSalt: keyDataSalt
        )
        let integrity = try buildAgileDataIntegrity(
            encryptedPackageBytes: encryptedPackageBytes,
            secretKey: secretKey,
            keyDataSalt: keyDataSalt
        )
        let xmlParams = AgileXMLBuildParameters(
            spinCount: effectiveSpinCount,
            keyDataSalt: keyDataSalt,
            passwordWrap: wrappedPassword,
            integrity: integrity
        )
        let encryptionInfoStream = buildAgileEncryptionInfoStream(xmlParams)
        _ = try parseAgileDescriptor(from: Array(encryptionInfoStream), limits: limits)
        return try assembleEncryptedCFB(
            encryptionInfo: encryptionInfoStream,
            encryptedPackage: Data(encryptedPackageBytes),
            limits: limits
        )
    }
}

// MARK: - Models

private struct CryptoStreamPair {
    let encryptionInfo: [UInt8]
    let encryptedPackage: [UInt8]
}

private struct EncryptionVersion {
    let major: UInt16
    let minor: UInt16
    let flags: UInt32
}

private struct AgileCipherParameters {
    let saltSize: Int
    let blockSize: Int
    let keyBits: Int
    let hashSize: Int
    let cipherAlgorithm: String
    let hashAlgorithm: OfficeHashAlgorithm
    let saltValue: [UInt8]
}

private struct AgilePasswordEncryptor {
    let spinCount: Int
    let cipher: AgileCipherParameters
    let encryptedVerifierHashInput: [UInt8]
    let encryptedVerifierHashValue: [UInt8]
    let encryptedKeyValue: [UInt8]
}

private struct AgileDataIntegrity {
    let encryptedHmacKey: [UInt8]
    let encryptedHmacValue: [UInt8]
}

private struct AgileDescriptor {
    let keyData: AgileCipherParameters
    let dataIntegrity: AgileDataIntegrity
    let passwordKey: AgilePasswordEncryptor
}

private struct StandardDescriptor {
    let keyBits: Int
    let salt: [UInt8]
    let encryptedVerifier: [UInt8]
    let verifierHashSize: Int
    let encryptedVerifierHash: [UInt8]
}

private struct AgilePasswordWrapResult {
    let passwordSalt: [UInt8]
    let encVerifierInput: [UInt8]
    let encVerifierHash: [UInt8]
    let encKeyValue: [UInt8]
}

private struct AgileXMLBuildParameters {
    let spinCount: Int
    let keyDataSalt: [UInt8]
    let passwordWrap: AgilePasswordWrapResult
    let integrity: AgileDataIntegrity
}

// MARK: - CFB Stream Resolution and Version Parsing

extension OOXMLCrypto {
    private static func resolveRootEntry(named target: String, in container: CFBContainer) -> String? {
        if container.rootEntryNames.contains(target) { return target }
        return container.rootEntryNames.first { $0.caseInsensitiveCompare(target) == .orderedSame }
    }

    private static func extractCryptoStreams(from data: Data, limits: SecurityLimits) throws(OfficeError) -> CryptoStreamPair {
        guard CFBContainer.hasCFBSignature(data) else {
            throw .damaged("Input data does not have an OLE2 Compound File Binary signature")
        }
        let container = try CFBContainer(data: data, limits: limits)
        guard
            let infoEntry = resolveRootEntry(named: encryptionInfoStreamName, in: container),
            let pkgEntry = resolveRootEntry(named: encryptedPackageStreamName, in: container),
            let infoData = container.streamData(atPath: infoEntry),
            let pkgData = container.streamData(atPath: pkgEntry)
        else {
            throw .damaged("CFB container is missing EncryptionInfo or EncryptedPackage stream")
        }
        return CryptoStreamPair(encryptionInfo: [UInt8](infoData), encryptedPackage: [UInt8](pkgData))
    }

    private static func readEncryptionVersion(from infoBytes: [UInt8]) throws(OfficeError) -> EncryptionVersion {
        guard infoBytes.count >= 8 else {
            throw .damaged("EncryptionInfo stream too short (\(infoBytes.count) bytes)")
        }
        return EncryptionVersion(
            major: readLE16(infoBytes, offset: 0),
            minor: readLE16(infoBytes, offset: 2),
            flags: readLE32(infoBytes, offset: 4)
        )
    }
}

// MARK: - Agile XML Descriptor Parsing ([MS-OFFCRYPTO] §2.3.4.10)

extension OOXMLCrypto {
    private static func parseAgileDescriptor(from infoBytes: [UInt8], limits: SecurityLimits) throws(OfficeError) -> AgileDescriptor {
        let xmlData = try sliceAgileXMLPayload(from: infoBytes)
        let root = try XMLTreeParser.parse(xmlData, partName: encryptionInfoStreamName, limits: limits).root
        guard root.localName == "encryption" else {
            throw .damaged("Expected <encryption> root element", part: encryptionInfoStreamName)
        }
        guard let keyDataElem = root.firstChild(localName: "keyData") else {
            throw .damaged("Missing <keyData> element", part: encryptionInfoStreamName)
        }
        let keyData = try parseAgileCipherParams(from: keyDataElem, context: "keyData")
        guard let integrityElem = root.firstChild(localName: "dataIntegrity") else {
            throw .damaged("Missing <dataIntegrity> element", part: encryptionInfoStreamName)
        }
        let hmacKey = try decodeRequiredBase64Attribute("encryptedHmacKey", on: integrityElem, blockSize: keyData.blockSize)
        let hmacVal = try decodeRequiredBase64Attribute("encryptedHmacValue", on: integrityElem, blockSize: keyData.blockSize)
        guard hmacKey.count >= keyData.hashSize, hmacVal.count >= keyData.hashSize else {
            throw .damaged("The integrity check is shorter than its hash (\(keyData.hashSize) bytes)", part: encryptionInfoStreamName)
        }
        let dataIntegrity = AgileDataIntegrity(encryptedHmacKey: hmacKey, encryptedHmacValue: hmacVal)
        let encryptedKeyElem = try findPasswordEncryptedKeyElement(in: root)
        let passwordKey = try parseAgilePasswordEncryptor(from: encryptedKeyElem, packageKeyByteCount: keyData.keyBits / 8)
        return AgileDescriptor(keyData: keyData, dataIntegrity: dataIntegrity, passwordKey: passwordKey)
    }

    private static func sliceAgileXMLPayload(from infoBytes: [UInt8]) throws(OfficeError) -> Data {
        guard infoBytes.count > 8 else {
            throw .damaged("Missing Agile XML descriptor", part: encryptionInfoStreamName)
        }
        var endIndex = infoBytes.count
        while endIndex > 8 && infoBytes[endIndex - 1] == 0 {
            endIndex -= 1
        }
        guard endIndex > 8 else {
            throw .damaged("Empty Agile XML descriptor", part: encryptionInfoStreamName)
        }
        return Data(infoBytes[8..<endIndex])
    }

    private static func findPasswordEncryptedKeyElement(in root: XMLElement) throws(OfficeError) -> XMLElement {
        guard let encryptorsElem = root.firstChild(localName: "keyEncryptors") else {
            throw .damaged("Missing <keyEncryptors> element", part: encryptionInfoStreamName)
        }
        for encryptor in encryptorsElem.children(localName: "keyEncryptor") {
            let uri = encryptor.attribute(localName: "uri")
            if uri == nil || uri == passwordEncryptorURI,
               let encKey = encryptor.firstChild(localName: "encryptedKey") {
                return encKey
            }
        }
        throw .unsupportedEncryption("Agile EncryptionInfo does not contain a password keyEncryptor")
    }

    private static func parseAgileCipherParams(from element: XMLElement, context: String) throws(OfficeError) -> AgileCipherParameters {
        let saltSize = try readRequiredIntAttribute("saltSize", on: element)
        let blockSize = try readRequiredIntAttribute("blockSize", on: element)
        let keyBits = try readRequiredIntAttribute("keyBits", on: element)
        let hashSize = try readRequiredIntAttribute("hashSize", on: element)
        let cipherAlg = try readRequiredStringAttribute("cipherAlgorithm", on: element)
        let chaining = try readRequiredStringAttribute("cipherChaining", on: element)
        let hashName = try readRequiredStringAttribute("hashAlgorithm", on: element)

        let hashAlg = try validateAgileCipherAlgorithms(
            cipherAlg: cipherAlg,
            chaining: chaining,
            blockSize: blockSize,
            keyBits: keyBits,
            hashName: hashName,
            hashSize: hashSize,
            context: context
        )
        guard (1...65_536).contains(saltSize) else {
            throw .damaged("Invalid saltSize in \(context)", part: encryptionInfoStreamName)
        }
        let saltValue = try decodeBase64Attribute("saltValue", on: element)
        guard saltValue.count == saltSize else {
            throw .damaged("saltValue byte length (\(saltValue.count)) != saltSize (\(saltSize))", part: encryptionInfoStreamName)
        }
        return AgileCipherParameters(
            saltSize: saltSize,
            blockSize: blockSize,
            keyBits: keyBits,
            hashSize: hashSize,
            cipherAlgorithm: cipherAlg,
            hashAlgorithm: hashAlg,
            saltValue: saltValue
        )
    }

    private static func validateAgileCipherAlgorithms(
        cipherAlg: String,
        chaining: String,
        blockSize: Int,
        keyBits: Int,
        hashName: String,
        hashSize: Int,
        context: String
    ) throws(OfficeError) -> OfficeHashAlgorithm {
        guard cipherAlg == "AES" else {
            throw .unsupportedEncryption("Unsupported Agile cipherAlgorithm in \(context): \(cipherAlg)")
        }
        guard chaining == "ChainingModeCBC" else {
            throw .unsupportedEncryption("Unsupported Agile cipherChaining in \(context): \(chaining)")
        }
        guard blockSize == 16 else {
            throw .unsupportedEncryption("Unsupported AES blockSize in \(context): \(blockSize)")
        }
        guard keyBits == 128 || keyBits == 192 || keyBits == 256 else {
            throw .unsupportedEncryption("Unsupported AES keyBits in \(context): \(keyBits)")
        }
        guard let hashAlg = OfficeHashAlgorithm(ooxmlName: hashName) else {
            throw .unsupportedEncryption("Unsupported Agile hashAlgorithm in \(context): \(hashName)")
        }
        guard hashSize == hashAlg.digestSize else {
            throw .damaged("Mismatched hashSize (\(hashSize)) in \(context)", part: encryptionInfoStreamName)
        }
        return hashAlg
    }

    private static func parseAgilePasswordEncryptor(
        from element: XMLElement,
        packageKeyByteCount: Int
    ) throws(OfficeError) -> AgilePasswordEncryptor {
        let spinCount = try readRequiredIntAttribute("spinCount", on: element)
        guard spinCount >= 0 else {
            throw .damaged("Negative spinCount (\(spinCount))", part: encryptionInfoStreamName)
        }
        guard spinCount <= maxAllowedSpinCount else {
            throw .limitExceeded("Agile spinCount (\(spinCount)) exceeds maximum allowed (\(maxAllowedSpinCount))")
        }
        let cipher = try parseAgileCipherParams(from: element, context: "encryptedKey")
        let verIn = try decodeRequiredBase64Attribute("encryptedVerifierHashInput", on: element, blockSize: cipher.blockSize)
        let verHash = try decodeRequiredBase64Attribute("encryptedVerifierHashValue", on: element, blockSize: cipher.blockSize)
        let keyVal = try decodeRequiredBase64Attribute("encryptedKeyValue", on: element, blockSize: cipher.blockSize)
        guard verIn.count >= cipher.saltSize else {
            throw .damaged("encryptedVerifierHashInput too short", part: encryptionInfoStreamName)
        }
        guard verHash.count >= cipher.hashSize else {
            throw .damaged("encryptedVerifierHashValue too short", part: encryptionInfoStreamName)
        }
        guard keyVal.count >= packageKeyByteCount else {
            throw .damaged("encryptedKeyValue too short", part: encryptionInfoStreamName)
        }
        return AgilePasswordEncryptor(
            spinCount: spinCount,
            cipher: cipher,
            encryptedVerifierHashInput: verIn,
            encryptedVerifierHashValue: verHash,
            encryptedKeyValue: keyVal
        )
    }
}

// MARK: - Agile Decryption and HMAC Verification ([MS-OFFCRYPTO] §2.3.4.11–§2.3.4.15)

extension OOXMLCrypto {
    private static func decryptAgilePackage(
        descriptor: AgileDescriptor,
        encryptedPackage: [UInt8],
        password: String,
        limits: SecurityLimits
    ) throws(OfficeError) -> Data {
        let secretKey = try unlockAgileSecretKey(descriptor: descriptor, password: password)
        try verifyAgileDataIntegrity(descriptor: descriptor, secretKey: secretKey, encryptedPackage: encryptedPackage)

        guard encryptedPackage.count >= 8 else {
            throw .damaged("EncryptedPackage stream too short (\(encryptedPackage.count) bytes)")
        }
        guard limits.maxEntryUncompressedSize >= 0 else {
            throw .limitExceeded(
                "Invalid negative maxEntryUncompressedSize limit (\(limits.maxEntryUncompressedSize))"
            )
        }
        let origSize = readLE64(encryptedPackage, offset: 0)
        guard origSize <= UInt64(limits.maxEntryUncompressedSize),
              let origSizeInt = Int(exactly: origSize) else {
            throw .limitExceeded(
                "EncryptedPackage uncompressed size (\(origSize)) exceeds limit (\(limits.maxEntryUncompressedSize))"
            )
        }
        let ciphertextCount = encryptedPackage.count - 8
        guard ciphertextCount.isMultiple(of: descriptor.keyData.blockSize), UInt64(ciphertextCount) >= origSize else {
            throw .damaged("EncryptedPackage ciphertext length (\(ciphertextCount)) is invalid")
        }
        return try decryptAgileSegments(
            keyData: descriptor.keyData,
            secretKey: secretKey,
            encryptedPackage: encryptedPackage,
            origSize: origSizeInt
        )
    }

    private static func unlockAgileSecretKey(descriptor: AgileDescriptor, password: String) throws(OfficeError) -> [UInt8] {
        let pwCipher = descriptor.passwordKey.cipher
        let hSpin = deriveSpinDigest(
            password: password,
            salt: pwCipher.saltValue,
            spinCount: descriptor.passwordKey.spinCount,
            algorithm: pwCipher.hashAlgorithm
        )
        let pwKeyLen = pwCipher.keyBits / 8
        let passwordIV = fitBytes(pwCipher.saltValue, length: pwCipher.blockSize, padByte: 0x36)

        let kVerIn = deriveAgileKey(
            hSpin: hSpin, blockKey: AgileBlockKeys.verifierInput, algorithm: pwCipher.hashAlgorithm, keyByteCount: pwKeyLen
        )
        let kVerHash = deriveAgileKey(
            hSpin: hSpin, blockKey: AgileBlockKeys.verifierHash, algorithm: pwCipher.hashAlgorithm, keyByteCount: pwKeyLen
        )
        let decVerIn = try OfficeCryptoPrimitives.aesCBCDecrypt(
            data: descriptor.passwordKey.encryptedVerifierHashInput, key: kVerIn, iv: passwordIV
        )
        let decVerHash = try OfficeCryptoPrimitives.aesCBCDecrypt(
            data: descriptor.passwordKey.encryptedVerifierHashValue, key: kVerHash, iv: passwordIV
        )
        let expectedHash = Array(decVerHash.prefix(pwCipher.hashSize))
        let actualHash = OfficeCryptoPrimitives.hash(pwCipher.hashAlgorithm, decVerIn)
        guard OfficeCryptoPrimitives.constantTimeEqual(actualHash, expectedHash) else {
            throw .wrongPassword
        }

        let kKeyVal = deriveAgileKey(
            hSpin: hSpin, blockKey: AgileBlockKeys.keyValue, algorithm: pwCipher.hashAlgorithm, keyByteCount: pwKeyLen
        )
        let decKeyVal = try OfficeCryptoPrimitives.aesCBCDecrypt(
            data: descriptor.passwordKey.encryptedKeyValue, key: kKeyVal, iv: passwordIV
        )
        return Array(decKeyVal.prefix(descriptor.keyData.keyBits / 8))
    }

    private static func verifyAgileDataIntegrity(
        descriptor: AgileDescriptor,
        secretKey: [UInt8],
        encryptedPackage: [UInt8]
    ) throws(OfficeError) {
        let kdParams = descriptor.keyData
        let ivKey = deriveKeyDataIV(
            salt: kdParams.saltValue, suffix: AgileBlockKeys.hmacKey,
            algorithm: kdParams.hashAlgorithm, blockSize: kdParams.blockSize
        )
        let ivVal = deriveKeyDataIV(
            salt: kdParams.saltValue, suffix: AgileBlockKeys.hmacValue,
            algorithm: kdParams.hashAlgorithm, blockSize: kdParams.blockSize
        )
        let hmacKeyRaw = try OfficeCryptoPrimitives.aesCBCDecrypt(
            data: descriptor.dataIntegrity.encryptedHmacKey, key: secretKey, iv: ivKey
        )
        let hmacValRaw = try OfficeCryptoPrimitives.aesCBCDecrypt(
            data: descriptor.dataIntegrity.encryptedHmacValue, key: secretKey, iv: ivVal
        )
        let hmacKey = Array(hmacKeyRaw.prefix(kdParams.hashSize))
        let expectedHmac = Array(hmacValRaw.prefix(kdParams.hashSize))
        let actualHmac = OfficeCryptoPrimitives.hmac(kdParams.hashAlgorithm, key: hmacKey, message: encryptedPackage)
        guard OfficeCryptoPrimitives.constantTimeEqual(actualHmac, expectedHmac) else {
            throw .damaged("EncryptedPackage HMAC integrity check failed")
        }
    }

    private static func decryptAgileSegments(
        keyData: AgileCipherParameters,
        secretKey: [UInt8],
        encryptedPackage: [UInt8],
        origSize: Int
    ) throws(OfficeError) -> Data {
        guard origSize > 0 else { return Data() }
        var plaintext = [UInt8]()
        plaintext.reserveCapacity(encryptedPackage.count - 8)

        var segmentIndex: UInt32 = 0
        for segStart in stride(from: 8, to: encryptedPackage.count, by: agileSegmentSize) {
            let segEnd = min(segStart + agileSegmentSize, encryptedPackage.count)
            let segmentBytes = Array(encryptedPackage[segStart..<segEnd])
            let segIV = deriveKeyDataIV(
                salt: keyData.saltValue,
                suffix: encodeLE32(segmentIndex),
                algorithm: keyData.hashAlgorithm,
                blockSize: keyData.blockSize
            )
            let decryptedSeg = try OfficeCryptoPrimitives.aesCBCDecrypt(data: segmentBytes, key: secretKey, iv: segIV)
            plaintext.append(contentsOf: decryptedSeg)
            segmentIndex &+= 1
        }
        return Data(plaintext.prefix(origSize))
    }
}

// MARK: - Standard Encryption Parsing and Decryption ([MS-OFFCRYPTO] §2.3.4.5–§2.3.4.9)

extension OOXMLCrypto {
    private static func parseStandardDescriptor(from infoBytes: [UInt8]) throws(OfficeError) -> StandardDescriptor {
        guard infoBytes.count >= 12 else { throw .damaged("Standard EncryptionInfo header too short") }
        let topFlags = readLE32(infoBytes, offset: 4)
        guard (topFlags & 0x0000_0010) == 0 else {
            throw .unsupportedEncryption("External Standard Encryption is not supported")
        }
        guard (topFlags & 0x0000_0020) != 0 else {
            throw .unsupportedEncryption("Non-AES Standard Encryption (RC4) is not supported")
        }
        let headerSize32 = readLE32(infoBytes, offset: 8)
        guard headerSize32 >= 32,
              let headerSize = Int(exactly: headerSize32),
              headerSize <= infoBytes.count - 12 else {
            throw .damaged("Invalid Standard EncryptionHeader size (\(headerSize32))")
        }
        let algID = readLE32(infoBytes, offset: 20)
        let algIDHash = readLE32(infoBytes, offset: 24)
        let rawKeyBits = readLE32(infoBytes, offset: 28)
        guard algIDHash == 0x0000_8004 || algIDHash == 0 else {
            throw .unsupportedEncryption("Unsupported Standard AlgIDHash: 0x\(String(algIDHash, radix: 16))")
        }
        let keyBits = try resolveStandardAESKeyBits(algID: algID, rawKeyBits: rawKeyBits)

        let verifierOffset = 12 + headerSize
        guard verifierOffset <= infoBytes.count - 72 else {
            throw .damaged("Standard EncryptionVerifier truncated")
        }
        let saltSize = readLE32(infoBytes, offset: verifierOffset)
        guard saltSize == 16 else {
            throw .damaged("Invalid Standard AES EncryptionVerifier saltSize (\(saltSize))")
        }
        let verifierHashSize = readLE32(infoBytes, offset: verifierOffset + 36)
        guard verifierHashSize == 20 else {
            throw .damaged("Invalid Standard SHA-1 verifierHashSize (\(verifierHashSize))")
        }
        return StandardDescriptor(
            keyBits: keyBits,
            salt: Array(infoBytes[(verifierOffset + 4)..<(verifierOffset + 20)]),
            encryptedVerifier: Array(infoBytes[(verifierOffset + 20)..<(verifierOffset + 36)]),
            verifierHashSize: Int(verifierHashSize),
            encryptedVerifierHash: Array(infoBytes[(verifierOffset + 40)..<(verifierOffset + 72)])
        )
    }

    private static func resolveStandardAESKeyBits(algID: UInt32, rawKeyBits: UInt32) throws(OfficeError) -> Int {
        switch algID {
        case 0x0000_660E:
            guard rawKeyBits == 0 || rawKeyBits == 128 else { throw .damaged("Mismatched AES-128 keySize") }
            return 128
        case 0x0000_660F:
            guard rawKeyBits == 0 || rawKeyBits == 192 else { throw .damaged("Mismatched AES-192 keySize") }
            return 192
        case 0x0000_6610:
            guard rawKeyBits == 0 || rawKeyBits == 256 else { throw .damaged("Mismatched AES-256 keySize") }
            return 256
        case 0:
            if rawKeyBits == 0 {
                return 128
            }
            guard rawKeyBits == 128 || rawKeyBits == 192 || rawKeyBits == 256 else {
                throw .unsupportedEncryption("Unsupported Standard AES keySize (\(rawKeyBits))")
            }
            return Int(rawKeyBits)
        default:
            throw .unsupportedEncryption("Unsupported Standard AlgID: 0x\(String(algID, radix: 16))")
        }
    }

    private static func decryptStandardPackage(
        descriptor: StandardDescriptor,
        encryptedPackage: [UInt8],
        password: String,
        limits: SecurityLimits
    ) throws(OfficeError) -> Data {
        guard encryptedPackage.count >= 8 else {
            throw .damaged("EncryptedPackage stream too short (\(encryptedPackage.count) bytes)")
        }
        let derivedKey = deriveStandardKey(password: password, salt: descriptor.salt, keyByteCount: descriptor.keyBits / 8)
        let verifier = try OfficeCryptoPrimitives.aesECBDecrypt(data: descriptor.encryptedVerifier, key: derivedKey)
        let verifierHashRaw = try OfficeCryptoPrimitives.aesECBDecrypt(data: descriptor.encryptedVerifierHash, key: derivedKey)
        let expectedHash = Array(verifierHashRaw.prefix(descriptor.verifierHashSize))
        let actualHash = OfficeCryptoPrimitives.hash(.sha1, verifier)
        guard OfficeCryptoPrimitives.constantTimeEqual(actualHash, expectedHash) else {
            throw .wrongPassword
        }

        guard limits.maxEntryUncompressedSize >= 0 else {
            throw .limitExceeded(
                "Invalid negative maxEntryUncompressedSize limit (\(limits.maxEntryUncompressedSize))"
            )
        }
        let origSize = readLE64(encryptedPackage, offset: 0)
        guard origSize <= UInt64(limits.maxEntryUncompressedSize),
              let origSizeInt = Int(exactly: origSize) else {
            throw .limitExceeded(
                "EncryptedPackage uncompressed size (\(origSize)) exceeds limit (\(limits.maxEntryUncompressedSize))"
            )
        }
        let ciphertextLen = encryptedPackage.count - 8
        guard ciphertextLen.isMultiple(of: 16), UInt64(ciphertextLen) >= origSize else {
            throw .damaged("Standard EncryptedPackage ciphertext length (\(ciphertextLen)) is invalid")
        }
        guard origSizeInt > 0 else { return Data() }
        let ciphertext = Array(encryptedPackage[8..<encryptedPackage.count])
        let decrypted = try OfficeCryptoPrimitives.aesECBDecrypt(data: ciphertext, key: derivedKey)
        return Data(decrypted.prefix(origSizeInt))
    }

    private static func deriveStandardKey(password: String, salt: [UInt8], keyByteCount: Int) -> [UInt8] {
        var blockInput = deriveSpinDigest(password: password, salt: salt, spinCount: standardSpinCount, algorithm: .sha1)
        blockInput.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        let hFinal = OfficeCryptoPrimitives.hash(.sha1, blockInput)

        var pad36 = [UInt8](repeating: 0x36, count: 64)
        var pad5C = [UInt8](repeating: 0x5C, count: 64)
        for idx in 0..<hFinal.count {
            pad36[idx] ^= hFinal[idx]
            pad5C[idx] ^= hFinal[idx]
        }
        var combined = OfficeCryptoPrimitives.hash(.sha1, pad36)
        combined.append(contentsOf: OfficeCryptoPrimitives.hash(.sha1, pad5C))
        return Array(combined.prefix(keyByteCount))
    }
}

// MARK: - Key Derivation and Agile Encryption

extension OOXMLCrypto {
    private static func buildAgilePasswordWrap(
        password: String,
        secretKey: [UInt8],
        spinCount: Int
    ) throws(OfficeError) -> AgilePasswordWrapResult {
        let passwordSalt = try OfficeCryptoPrimitives.randomBytes(count: 16)
        let verifierInput = try OfficeCryptoPrimitives.randomBytes(count: 16)
        let hSpin = deriveSpinDigest(password: password, salt: passwordSalt, spinCount: spinCount, algorithm: .sha512)
        let kVerIn = deriveAgileKey(hSpin: hSpin, blockKey: AgileBlockKeys.verifierInput, algorithm: .sha512, keyByteCount: 32)
        let kVerHash = deriveAgileKey(hSpin: hSpin, blockKey: AgileBlockKeys.verifierHash, algorithm: .sha512, keyByteCount: 32)
        let kKeyVal = deriveAgileKey(hSpin: hSpin, blockKey: AgileBlockKeys.keyValue, algorithm: .sha512, keyByteCount: 32)

        let encVerIn = try OfficeCryptoPrimitives.aesCBCEncrypt(data: verifierInput, key: kVerIn, iv: passwordSalt)
        let verifierDigest = OfficeCryptoPrimitives.hash(.sha512, verifierInput)
        let encVerHash = try OfficeCryptoPrimitives.aesCBCEncrypt(data: verifierDigest, key: kVerHash, iv: passwordSalt)
        let encKeyVal = try OfficeCryptoPrimitives.aesCBCEncrypt(data: secretKey, key: kKeyVal, iv: passwordSalt)
        return AgilePasswordWrapResult(
            passwordSalt: passwordSalt,
            encVerifierInput: encVerIn,
            encVerifierHash: encVerHash,
            encKeyValue: encKeyVal
        )
    }

    private static func buildAgileDataIntegrity(
        encryptedPackageBytes: [UInt8],
        secretKey: [UInt8],
        keyDataSalt: [UInt8]
    ) throws(OfficeError) -> AgileDataIntegrity {
        let hmacKey = try OfficeCryptoPrimitives.randomBytes(count: 64)
        let hmacDigest = OfficeCryptoPrimitives.hmac(.sha512, key: hmacKey, message: encryptedPackageBytes)
        let ivKey = deriveKeyDataIV(salt: keyDataSalt, suffix: AgileBlockKeys.hmacKey, algorithm: .sha512, blockSize: 16)
        let ivVal = deriveKeyDataIV(salt: keyDataSalt, suffix: AgileBlockKeys.hmacValue, algorithm: .sha512, blockSize: 16)
        return AgileDataIntegrity(
            encryptedHmacKey: try OfficeCryptoPrimitives.aesCBCEncrypt(data: hmacKey, key: secretKey, iv: ivKey),
            encryptedHmacValue: try OfficeCryptoPrimitives.aesCBCEncrypt(data: hmacDigest, key: secretKey, iv: ivVal)
        )
    }

    private static func deriveSpinDigest(
        password: String,
        salt: [UInt8],
        spinCount: Int,
        algorithm: OfficeHashAlgorithm
    ) -> [UInt8] {
        let utf16Units = Array(password.utf16)
        var initialInput = [UInt8]()
        initialInput.reserveCapacity(salt.count + utf16Units.count * 2)
        initialInput.append(contentsOf: salt)
        for unit in utf16Units {
            initialInput.append(UInt8(truncatingIfNeeded: unit))
            initialInput.append(UInt8(truncatingIfNeeded: unit >> 8))
        }
        let initialDigest = OfficeCryptoPrimitives.hash(algorithm, initialInput)
        return OfficeCryptoPrimitives.iterativeSpinHash(initialDigest: initialDigest, spinCount: spinCount, algorithm: algorithm)
    }

    private static func deriveAgileKey(
        hSpin: [UInt8],
        blockKey: [UInt8],
        algorithm: OfficeHashAlgorithm,
        keyByteCount: Int
    ) -> [UInt8] {
        var input = [UInt8]()
        input.reserveCapacity(hSpin.count + blockKey.count)
        input.append(contentsOf: hSpin)
        input.append(contentsOf: blockKey)
        return fitBytes(OfficeCryptoPrimitives.hash(algorithm, input), length: keyByteCount, padByte: 0x36)
    }

    private static func deriveKeyDataIV(
        salt: [UInt8],
        suffix: [UInt8],
        algorithm: OfficeHashAlgorithm,
        blockSize: Int
    ) -> [UInt8] {
        var input = [UInt8]()
        input.reserveCapacity(salt.count + suffix.count)
        input.append(contentsOf: salt)
        input.append(contentsOf: suffix)
        return fitBytes(OfficeCryptoPrimitives.hash(algorithm, input), length: blockSize, padByte: 0x36)
    }

    private static func fitBytes(_ bytes: [UInt8], length: Int, padByte: UInt8) -> [UInt8] {
        if bytes.count == length { return bytes }
        if bytes.count > length { return Array(bytes.prefix(length)) }
        var padded = bytes
        padded.append(contentsOf: repeatElement(padByte, count: length - bytes.count))
        return padded
    }

    private static func encryptAgileSegments(
        packageData: Data,
        secretKey: [UInt8],
        keyDataSalt: [UInt8]
    ) throws(OfficeError) -> [UInt8] {
        let plainBytes = [UInt8](packageData)
        var output = [UInt8]()
        output.reserveCapacity(8 + ((plainBytes.count + 15) / 16) * 16)
        output.append(contentsOf: encodeLE64(UInt64(plainBytes.count)))

        var segmentIndex: UInt32 = 0
        for segStart in stride(from: 0, to: plainBytes.count, by: agileSegmentSize) {
            let segEnd = min(segStart + agileSegmentSize, plainBytes.count)
            var chunk = Array(plainBytes[segStart..<segEnd])
            let remainder = chunk.count % 16
            if remainder != 0 {
                chunk.append(contentsOf: repeatElement(UInt8(0), count: 16 - remainder))
            }
            let segIV = deriveKeyDataIV(salt: keyDataSalt, suffix: encodeLE32(segmentIndex), algorithm: .sha512, blockSize: 16)
            output.append(contentsOf: try OfficeCryptoPrimitives.aesCBCEncrypt(data: chunk, key: secretKey, iv: segIV))
            segmentIndex &+= 1
        }
        return output
    }
}

// MARK: - Agile XML and DataSpaces Container Serialization ([MS-OFFCRYPTO] §2.2.1)

extension OOXMLCrypto {
    private static func buildAgileEncryptionInfoStream(_ params: AgileXMLBuildParameters) -> Data {
        let kdSaltB64 = Data(params.keyDataSalt).base64EncodedString()
        let pwSaltB64 = Data(params.passwordWrap.passwordSalt).base64EncodedString()
        let hmacKeyB64 = Data(params.integrity.encryptedHmacKey).base64EncodedString()
        let hmacValB64 = Data(params.integrity.encryptedHmacValue).base64EncodedString()
        let verInB64 = Data(params.passwordWrap.encVerifierInput).base64EncodedString()
        let verHashB64 = Data(params.passwordWrap.encVerifierHash).base64EncodedString()
        let keyValB64 = Data(params.passwordWrap.encKeyValue).base64EncodedString()

        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
        xml += "<encryption xmlns=\"http://schemas.microsoft.com/office/2006/encryption\""
        xml += " xmlns:p=\"http://schemas.microsoft.com/office/2006/keyEncryptor/password\""
        xml += " xmlns:c=\"http://schemas.microsoft.com/office/2006/keyEncryptor/certificate\">"
        xml += "<keyData saltSize=\"16\" blockSize=\"16\" keyBits=\"256\" hashSize=\"64\""
        xml += " cipherAlgorithm=\"AES\" cipherChaining=\"ChainingModeCBC\""
        xml += " hashAlgorithm=\"SHA512\" saltValue=\"\(kdSaltB64)\"/>"
        xml += "<dataIntegrity encryptedHmacKey=\"\(hmacKeyB64)\" encryptedHmacValue=\"\(hmacValB64)\"/>"
        xml += "<keyEncryptors><keyEncryptor uri=\"\(passwordEncryptorURI)\">"
        xml += "<p:encryptedKey spinCount=\"\(params.spinCount)\" saltSize=\"16\" blockSize=\"16\""
        xml += " keyBits=\"256\" hashSize=\"64\" cipherAlgorithm=\"AES\""
        xml += " cipherChaining=\"ChainingModeCBC\" hashAlgorithm=\"SHA512\""
        xml += " saltValue=\"\(pwSaltB64)\" encryptedVerifierHashInput=\"\(verInB64)\""
        xml += " encryptedVerifierHashValue=\"\(verHashB64)\" encryptedKeyValue=\"\(keyValB64)\"/>"
        xml += "</keyEncryptor></keyEncryptors></encryption>"

        var stream = Data([0x04, 0x00, 0x04, 0x00, 0x40, 0x00, 0x00, 0x00])
        stream.append(Data(xml.utf8))
        return stream
    }

    private static func assembleEncryptedCFB(
        encryptionInfo: Data, encryptedPackage: Data, limits: SecurityLimits
    ) throws(OfficeError) -> Data {
        var container = CFBContainer()
        container.setStream(makeDataSpacesVersionStream(), atPath: "\u{0006}DataSpaces/Version")
        container.setStream(makeDataSpaceMapStream(), atPath: "\u{0006}DataSpaces/DataSpaceMap")
        container.setStream(
            makeStrongEncryptionDataSpaceStream(),
            atPath: "\u{0006}DataSpaces/DataSpaceInfo/StrongEncryptionDataSpace"
        )
        container.setStream(
            makeTransformPrimaryStream(),
            atPath: "\u{0006}DataSpaces/TransformInfo/StrongEncryptionTransform/\u{0006}Primary"
        )
        container.setStream(encryptionInfo, atPath: encryptionInfoStreamName)
        container.setStream(encryptedPackage, atPath: encryptedPackageStreamName)

        return try container.serialize(limits: limits)
    }

    private static func makeDataSpacesVersionStream() -> Data {
        var bytes = encodeUnicodeLPP4("Microsoft.Container.DataSpaces")
        let version10: [UInt8] = [0x01, 0x00, 0x00, 0x00]
        bytes.append(contentsOf: version10)
        bytes.append(contentsOf: version10)
        bytes.append(contentsOf: version10)
        return Data(bytes)
    }

    private static func makeDataSpaceMapStream() -> Data {
        var entryBody = [UInt8]()
        entryBody.append(contentsOf: encodeLE32(1))
        entryBody.append(contentsOf: encodeLE32(0))
        entryBody.append(contentsOf: encodeUnicodeLPP4(encryptedPackageStreamName))
        entryBody.append(contentsOf: encodeUnicodeLPP4("StrongEncryptionDataSpace"))

        var bytes = [UInt8]()
        bytes.append(contentsOf: encodeLE32(8))
        bytes.append(contentsOf: encodeLE32(1))
        bytes.append(contentsOf: encodeLE32(UInt32(4 + entryBody.count)))
        bytes.append(contentsOf: entryBody)
        return Data(bytes)
    }

    private static func makeStrongEncryptionDataSpaceStream() -> Data {
        var bytes = [UInt8]()
        bytes.append(contentsOf: encodeLE32(8))
        bytes.append(contentsOf: encodeLE32(1))
        bytes.append(contentsOf: encodeUnicodeLPP4("StrongEncryptionTransform"))
        return Data(bytes)
    }

    private static func makeTransformPrimaryStream() -> Data {
        let transformID = encodeUnicodeLPP4("{FF9A3F03-56EF-4613-BDD5-5A41C1D07246}")
        let headerPrefixLen = UInt32(8 + transformID.count)
        let version10: [UInt8] = [0x01, 0x00, 0x00, 0x00]

        var bytes = [UInt8]()
        bytes.append(contentsOf: encodeLE32(headerPrefixLen))
        bytes.append(contentsOf: encodeLE32(1))
        bytes.append(contentsOf: transformID)
        bytes.append(contentsOf: encodeUnicodeLPP4("Microsoft.Container.EncryptionTransform"))
        bytes.append(contentsOf: version10)
        bytes.append(contentsOf: version10)
        bytes.append(contentsOf: version10)
        bytes.append(contentsOf: encodeLE32(4))
        bytes.append(contentsOf: encodeLE32(0))
        bytes.append(contentsOf: encodeLE32(4))
        return Data(bytes)
    }

    private static func encodeUnicodeLPP4(_ text: String) -> [UInt8] {
        let units = Array(text.utf16)
        let byteLen = units.count * 2
        let padCount = (4 - (byteLen % 4)) % 4
        var out = [UInt8]()
        out.reserveCapacity(4 + byteLen + padCount)
        out.append(contentsOf: encodeLE32(UInt32(byteLen)))
        for unit in units {
            out.append(UInt8(truncatingIfNeeded: unit))
            out.append(UInt8(truncatingIfNeeded: unit >> 8))
        }
        if padCount > 0 { out.append(contentsOf: repeatElement(UInt8(0), count: padCount)) }
        return out
    }
}

// MARK: - XML Attribute and Little-Endian Binary Helpers

extension OOXMLCrypto {
    private static func readRequiredStringAttribute(_ name: String, on element: XMLElement) throws(OfficeError) -> String {
        guard let rawValue = element.attribute(localName: name), !rawValue.isEmpty else {
            throw .damaged("Missing attribute '\(name)'", part: encryptionInfoStreamName)
        }
        return rawValue
    }

    private static func readRequiredIntAttribute(_ name: String, on element: XMLElement) throws(OfficeError) -> Int {
        let raw = try readRequiredStringAttribute(name, on: element)
        guard let parsed = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw .damaged("Invalid integer attribute '\(name)'", part: encryptionInfoStreamName)
        }
        return parsed
    }

    private static func decodeBase64Attribute(_ name: String, on element: XMLElement) throws(OfficeError) -> [UInt8] {
        let raw = try readRequiredStringAttribute(name, on: element)
        var cleanedBytes: [UInt8] = []
        cleanedBytes.reserveCapacity(raw.utf8.count)
        for byte in raw.utf8 {
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                continue
            }
            cleanedBytes.append(byte)
        }
        let cleaned = String(decoding: cleanedBytes, as: UTF8.self)
        guard let decoded = Data(base64Encoded: cleaned) else {
            throw .damaged("Invalid Base64 in '\(name)'", part: encryptionInfoStreamName)
        }
        return [UInt8](decoded)
    }

    private static func decodeRequiredBase64Attribute(
        _ name: String,
        on element: XMLElement,
        blockSize: Int
    ) throws(OfficeError) -> [UInt8] {
        let decoded = try decodeBase64Attribute(name, on: element)
        guard !decoded.isEmpty, decoded.count.isMultiple(of: blockSize) else {
            throw .damaged("The length of '\(name)' (\(decoded.count)) is not a multiple of \(blockSize)", part: encryptionInfoStreamName)
        }
        return decoded
    }

    @inline(__always)
    private static func readLE16(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    @inline(__always)
    private static func readLE32(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }

    @inline(__always)
    private static func readLE64(_ bytes: [UInt8], offset: Int) -> UInt64 {
        UInt64(readLE32(bytes, offset: offset)) | (UInt64(readLE32(bytes, offset: offset + 4)) << 32)
    }

    @inline(__always)
    private static func encodeLE32(_ value: UInt32) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: value),
            UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value >> 16),
            UInt8(truncatingIfNeeded: value >> 24)
        ]
    }

    @inline(__always)
    private static func encodeLE64(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
}
