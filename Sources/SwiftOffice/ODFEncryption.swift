import Foundation
import SwiftOfficeCore

private typealias Element = SwiftOfficeCore.XMLElement
private typealias Crypto = OfficeCryptoPrimitives

/// ODF 1.2 Part 3 §3.4 and 1.3 Part 2 §3.4. The checksum protects only the first KiB of the DEFLATE stream.
enum ODFEncryption {
    private static let aes = "http://www.w3.org/2001/04/xmlenc#aes256-cbc"
    private static let sha256 = "http://www.w3.org/2000/09/xmldsig#sha256"
    private static let checksum = ODFNamespaces.manifest + "#sha256-1k"
    static let defaultIterations = 100_000

    static func encrypt(
        _ parts: inout [ODFArchivePart],
        manifest: inout SwiftOfficeCore.XMLDocument,
        password: String,
        iterations: Int = defaultIterations
    ) throws(OfficeError) {
        guard !password.isEmpty else { throw .invalidArgument("Empty OpenDocument password") }
        guard iterations > 0 else { throw .invalidArgument("Invalid OpenDocument iteration count") }
        guard parts.count <= SecurityLimits.standard.maxEntryCount - 2 else {
            throw .limitExceeded("OpenDocument entry count limit")
        }
        let start = Crypto.hash(.sha256, Array(password.utf8))
        var indices = [String: Int]()
        for (index, child) in manifest.root.children.enumerated() {
            if case .element(let entry) = child, let path = entry[attribute: "manifest:full-path"] { indices[path] = index }
        }
        for i in parts.indices {
            guard let index = indices[parts[i].path], case .element(var entry) = manifest.root.children[index] else {
                throw .damaged("Missing OpenDocument manifest entry")
            }
            let salt = try Crypto.randomBytes(count: 16)
            let iv = try Crypto.randomBytes(count: 16)
            let key = try Crypto.pbkdf2(start, salt: salt, rounds: iterations, prf: .sha1)
            let packed = try Compression.deflateWithinRatio(parts[i].data)
            let digest = Crypto.hash(.sha256, Array(packed.prefix(1024)))
            let padding = 16 - packed.count % 16
            var bytes = Array(packed)
            bytes += try Crypto.randomBytes(count: padding - 1)
            bytes.append(UInt8(padding))
            entry[attribute: "manifest:size"] = String(parts[i].data.count)
            entry.children.append(.element(Element(odfName: "manifest:encryption-data", [
                "manifest:checksum-type": checksum, "manifest:checksum": Data(digest).base64EncodedString()
            ], elements: [
                Element(odfName: "manifest:algorithm", [
                    "manifest:algorithm-name": aes, "manifest:initialisation-vector": Data(iv).base64EncodedString()
                ], elements: []),
                Element(odfName: "manifest:key-derivation", [
                    "manifest:key-derivation-name": "PBKDF2", "manifest:key-size": "32",
                    "manifest:iteration-count": String(iterations), "manifest:salt": Data(salt).base64EncodedString()
                ], elements: []),
                Element(odfName: "manifest:start-key-generation", [
                    "manifest:start-key-generation-name": sha256, "manifest:key-size": "32"
                ], elements: [])
            ])))
            manifest.root.children[index] = .element(entry)
            parts[i].data = Data(try Crypto.aesCBCEncrypt(data: bytes, key: key, iv: iv))
            parts[i].compress = false
        }
    }

    static func metadata(_ encryption: SwiftOfficeCore.XMLElement) -> EncryptionMetadata? {
        guard let algorithm = encryption.firstChild(localName: "algorithm"), algorithm.attribute(localName: "algorithm-name") == aes,
              let kdf = encryption.firstChild(localName: "key-derivation"),
              let count = Int(kdf.attribute(localName: "iteration-count") ?? "") else { return nil }
        let hash = encryption.firstChild(localName: "start-key-generation")?.attribute(localName: "start-key-generation-name")
        return EncryptionMetadata(scheme: .odf, cipherAlgorithm: "AES", keyBits: 256,
                                  hashAlgorithm: hash == sha256 ? "SHA256" : "SHA1", spinCount: count)
    }

    static func decrypt(
        _ archive: ZIPArchive, manifest: SwiftOfficeCore.XMLElement, password: String, limits: SecurityLimits
    ) throws(OfficeError) -> ZIPArchive {
        var entries = archive.entries
        var paths = [String: Int]()
        for (index, entry) in entries.enumerated() {
            guard paths.updateValue(index, forKey: entry.path) == nil else { throw .damaged("Duplicate ZIP entry") }
        }
        var jobs: [(Int, Parameters)] = []
        var budget = limits.maxEncryptionIterations
        var total = limits.maxTotalUncompressedSize
        for file in manifest.elementChildren where file.localName == "file-entry" {
            guard let encrypted = file.firstChild(localName: "encryption-data") else { continue }
            guard let path = file.attribute(localName: "full-path"), path != "mimetype", !path.hasPrefix("META-INF/"),
                  let index = paths.removeValue(forKey: path), !entries[index].compress else {
                throw .damaged("Invalid encrypted OpenDocument entry")
            }
            let params = try Parameters(file, encrypted)
            guard params.rounds <= OOXMLCrypto.maxAllowedSpinCount, params.rounds <= budget,
                  params.size <= limits.maxEntryUncompressedSize, params.size <= total else {
                throw .limitExceeded("OpenDocument iteration or size limit")
            }
            total -= params.size
            budget -= params.rounds
            jobs.append((index, params))
        }
        for path in ["content.xml", "styles.xml", "meta.xml", "settings.xml"] where paths[path] != nil {
            throw .damaged("Unencrypted primary part in encrypted OpenDocument", part: path)
        }
        for index in paths.values {
            guard entries[index].uncompressedSize <= total else { throw .limitExceeded("OpenDocument total size limit") }
            total -= entries[index].uncompressedSize
        }
        var unlocked = false
        for (index, params) in jobs {
            let cipher = try entries[index].decodedData(limits: limits)
            do {
                let data = try params.open(cipher, password: password, limits: limits)
                entries[index].payload = .uncompressed(data)
                unlocked = true
            } catch OfficeError.wrongPassword where unlocked {
                throw .damaged("Inconsistent encrypted OpenDocument entries")
            }
        }
        return ZIPArchive(entries: entries)
    }

    private struct Parameters {
        let size: Int
        let rounds: Int
        let iv: Data
        let salt: Data
        let digest: Data
        let start: OfficeHashAlgorithm
        let prf: OfficeHashAlgorithm
        let hash: OfficeHashAlgorithm

        init(_ file: Element, _ encryption: Element) throws(OfficeError) {
            guard let algorithm = encryption.firstChild(localName: "algorithm"),
                  let kdf = encryption.firstChild(localName: "key-derivation") else {
                throw .damaged("Missing OpenDocument encryption parameters")
            }
            guard algorithm.attribute(localName: "algorithm-name") == aes else {
                throw .unsupportedEncryption("Expected AES-256-CBC")
            }
            let derivation = kdf.attribute(localName: "key-derivation-name")
            switch derivation {
            case "PBKDF2", ODFNamespaces.manifest + "#pbkdf2":
                switch kdf.attribute(localName: "prf") {
                case nil, "HMAC-SHA1", "http://www.w3.org/2000/09/xmldsig#hmac-sha1": prf = .sha1
                case "HMAC-SHA256", ODFNamespaces.manifest + "#sha256", "http://www.w3.org/2001/04/xmldsig-more#hmac-sha256":
                    prf = .sha256
                default: throw .unsupportedEncryption("Unknown PBKDF2 PRF")
                }
            case ODFNamespaces.manifest + "#sha256": prf = .sha256
            default: throw .unsupportedEncryption("Unknown OpenDocument key derivation")
            }
            guard kdf.attribute(localName: "key-size") == "32" else { throw .unsupportedEncryption("Expected a 256-bit key") }
            guard let size = Int(file.attribute(localName: "size") ?? ""), size >= 0,
                  let rounds = Int(kdf.attribute(localName: "iteration-count") ?? ""), rounds > 0,
                  let iv = Data(base64Encoded: algorithm.attribute(localName: "initialisation-vector") ?? ""), iv.count == 16,
                  let salt = Data(base64Encoded: kdf.attribute(localName: "salt") ?? ""), (8...1024).contains(salt.count),
                  let digest = Data(base64Encoded: encryption.attribute(localName: "checksum") ?? "") else {
                throw .damaged("Invalid OpenDocument encryption parameters")
            }
            self.size = size
            self.rounds = rounds
            self.iv = iv
            self.salt = salt
            self.digest = digest
            let generation = encryption.firstChild(localName: "start-key-generation")
            switch generation?.attribute(localName: "start-key-generation-name") {
            case nil, "SHA1", "sha1", "http://www.w3.org/2000/09/xmldsig#sha1": start = .sha1
            case sha256, "http://www.w3.org/2001/04/xmlenc#sha256": start = .sha256
            default: throw .unsupportedEncryption("Unknown OpenDocument start key")
            }
            if let bits = generation?.attribute(localName: "key-size"), Int(bits) != start.digestSize {
                throw .unsupportedEncryption("Unexpected OpenDocument start key length")
            }
            switch encryption.attribute(localName: "checksum-type") {
            case checksum, "SHA256/1K": hash = .sha256
            case "SHA1/1K", ODFNamespaces.manifest + "#sha1-1k": hash = .sha1
            default: throw .unsupportedEncryption("Unknown OpenDocument checksum")
            }
            guard digest.count == hash.digestSize else { throw .damaged("Invalid OpenDocument checksum length") }
        }

        func open(_ cipher: Data, password: String, limits: SecurityLimits) throws(OfficeError) -> Data {
            guard !cipher.isEmpty, cipher.count.isMultiple(of: 16) else { throw .damaged("Truncated AES ciphertext") }
            let key = try Crypto.pbkdf2(Crypto.hash(start, Array(password.utf8)), salt: Array(salt), rounds: rounds, prf: prf)
            var packed = try Crypto.aesCBCDecrypt(data: Array(cipher), key: key, iv: Array(iv))
            guard let length = packed.last, (1...16).contains(length) else { throw .wrongPassword }
            packed.removeLast(Int(length))
            guard Crypto.constantTimeEqual(Crypto.hash(hash, Array(packed.prefix(1024))), Array(digest)) else {
                throw .wrongPassword
            }
            let bytes = try Compression.inflate(
                Data(packed), maxUncompressedSize: max(1, size), maxCompressionRatio: limits.maxCompressionRatio
            )
            guard bytes.count == size else { throw .damaged("OpenDocument size mismatch") }
            return bytes
        }
    }
}
