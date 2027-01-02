import Foundation
import SwiftOfficeCore

/// A signing key, optionally backed by a hardware token. The leaf certificate determines the algorithm.
public protocol DocumentSigner {
    /// DER certificates in leaf-first order.
    var certificateChain: [Data] { get }

    /// Sign the canonical bytes with SHA-256 and RSA PKCS#1 v1.5 or P-256 (64-byte r || s).
    func sign(_ data: Data) throws -> Data
}

/// An unencrypted software key. Use a hardware-backed DocumentSigner when key isolation or timing resistance is required.
public struct OfficeSigningIdentity: DocumentSigner, Sendable {
    public let certificateChain: [Data]
    private let key: Key
    private static let invalid = OfficeError.invalidArgument("Invalid signing key or certificate chain")

    /// Accepts PEM or DER PKCS#8, PKCS#1 RSA or SEC1 P-256 and leaf-first PEM or DER X.509 certificates.
    public init(privateKey: Data, certificateChain: [Data]) throws {
        guard (1...16).contains(certificateChain.count) else { throw Self.invalid }
        let chain = try certificateChain.map { try Self.der($0, labels: ["CERTIFICATE"]) }
        let parsed = chain.compactMap { X509CertificateParser.parse(derBytes: Array($0)) }
        guard parsed.count == chain.count, let leaf = parsed.first else { throw Self.invalid }
        let der = try Self.der(privateKey, labels: ["PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY"])
        key = try Key(Array(der), publicKey: leaf.publicKey)
        self.certificateChain = chain
        let challenge = Data(try OfficeCryptoPrimitives.randomBytes(count: 32))
        let signature = try sign(challenge)
        guard XMLDSigCryptoVerifier.verify(
            signedBytes: challenge, signatureBytes: Array(signature), algorithmURI: try leaf.publicKey.signingAlgorithm(),
            publicKey: leaf.publicKey
        ) else { throw Self.invalid }
    }

    public func sign(_ data: Data) throws -> Data {
        let digest = OfficeCryptoPrimitives.hash(.sha256, data)
        switch key {
        case .rsa(let context, let exponent, let period):
            let size = (context.modulus.bitLength + 7) / 8
            let info = XMLDSigCryptoVerifier.derDigestInfoPrefix(for: .sha256, withNullParam: true) + digest
            var encoded: [UInt8] = [0, 1]
            encoded += repeatElement(0xff, count: size - info.count - 3)
            encoded.append(0)
            encoded += info
            // Randomize the private exponent by a multiple of e*d-1 for every operation.
            let random = BigUInt(bigEndianBytes: try OfficeCryptoPrimitives.randomBytes(count: 16))
            let blinded = BigUInt.add(exponent, Self.product(period, random))
            let value = context.powMod(base: BigUInt(bigEndianBytes: encoded), exponent: blinded)
            return Data(value.toBigEndianBytes(paddedTo: size))
        case .p256(let secret):
            return try ECCurveParams.p256.sign(digest, secret: secret)
        }
    }

    private static func product(_ value: BigUInt, _ factor: BigUInt) -> BigUInt {
        var result = BigUInt.zero
        for bit in (0..<factor.bitLength).reversed() {
            result = BigUInt.add(result, result)
            if factor.testBit(bit) { result = BigUInt.add(result, value) }
        }
        return result
    }

    private static func der(_ data: Data, labels: [String]) throws -> Data {
        guard !data.isEmpty, data.count <= 100_000 else { throw invalid }
        if data.first == 0x30 { return data }
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        let text = lines.joined()
        for label in labels {
            let name = label.filter { !$0.isWhitespace }
            let start = "-----BEGIN\(name)-----"
            let end = "-----END\(name)-----"
            guard text.hasPrefix(start), text.hasSuffix(end),
                  let bytes = Data(base64Encoded: String(text.dropFirst(start.count).dropLast(end.count))) else { continue }
            return bytes
        }
        throw invalid
    }

    private enum Key: Sendable {
        case rsa(MontgomeryContext, BigUInt, BigUInt)
        case p256(BigUInt)

        static func sequence(_ bytes: [UInt8]) throws -> [ASN1Node] {
            var cursor = 0
            guard let node = ASN1DER.readNode(bytes, at: &cursor, end: bytes.count),
                  cursor == bytes.count, node.tag == 0x30,
                  let children = ASN1DER.readChildren(of: node.value, in: bytes), children.count >= 2,
                  children[0].tag == 2 else { throw invalid }
            return children
        }

        init(_ bytes: [UInt8], publicKey: X509PublicKey) throws {
            var fields = try Self.sequence(bytes)
            var namedCurve = false
            if fields[1].tag == 0x30 {
                guard fields.count >= 3, fields[2].tag == 4, fields[0].value.elementsEqual([0]),
                      let algorithm = ASN1DER.readChildren(of: fields[1].value, in: bytes),
                      let oid = algorithm.first, oid.tag == 6 else { throw invalid }
                switch publicKey {
                case .rsa:
                    guard oid.value.elementsEqual(X509CertificateParser.oidRSAEncryption) else { throw invalid }
                case .ecP256:
                    guard oid.value.elementsEqual(X509CertificateParser.oidECPublicKey), algorithm.count == 2,
                          algorithm[1].tag == 6, algorithm[1].value.elementsEqual(X509CertificateParser.oidSecp256r1) else { throw invalid }
                    namedCurve = true
                default: throw invalid
                }
                fields = try Self.sequence(Array(fields[2].value))
            }
            switch publicKey {
            case .rsa(let modulus, let exponent):
                let n = BigUInt(bigEndianBytes: modulus)
                let e = BigUInt(bigEndianBytes: exponent)
                guard fields.count == 9, fields[0].value.elementsEqual([0]),
                      (2048...8192).contains(n.bitLength), e.isOdd, (2...64).contains(e.bitLength),
                      ASN1DER.decodePositiveInteger(fields[1]) == modulus, ASN1DER.decodePositiveInteger(fields[2]) == exponent,
                      let d = ASN1DER.decodePositiveInteger(fields[3]), d.count <= modulus.count,
                      fields.dropFirst(4).allSatisfy({ ASN1DER.decodePositiveInteger($0) != nil }),
                      let context = MontgomeryContext(modulus: n) else { throw invalid }
                let secret = BigUInt(bigEndianBytes: d)
                guard BigUInt.compare(secret, n) < 0 else { throw invalid }
                self = .rsa(context, secret, BigUInt.sub(product(secret, e), .one))
            case .ecP256:
                guard fields[0].value.elementsEqual([1]), fields[1].tag == 4, fields[1].value.count == 32 else { throw invalid }
                for field in fields.dropFirst(2) {
                    if field.tag == 0xa1 { continue }
                    guard field.tag == 0xa0, field.value.elementsEqual([6, 8] + X509CertificateParser.oidSecp256r1) else { throw invalid }
                    namedCurve = true
                }
                let secret = BigUInt(bigEndianBytes: fields[1].value)
                guard namedCurve, !secret.isZero, BigUInt.compare(secret, ECCurveParams.p256.nCtx.modulus) < 0 else { throw invalid }
                self = .p256(secret)
            default: throw invalid
            }
        }
    }
}

private extension ECCurveParams {
    func sign(_ digest: [UInt8], secret: BigUInt) throws -> Data {
        let generator = JacobianPoint(x: gxMont, y: gyMont, z: pCtx.montOne)
        let z = nCtx.toMont(BigUInt(bigEndianBytes: digest))
        while true {
            let k = BigUInt(bigEndianBytes: try OfficeCryptoPrimitives.randomBytes(count: 32))
            guard !k.isZero, BigUInt.compare(k, nCtx.modulus) < 0 else { continue }
            let point = scalarMul(k, point: generator)
            let square = pCtx.fromMont(pCtx.montMul(point.z, point.z))
            let inverse = pCtx.powMod(base: square, exponent: BigUInt.sub(pCtx.modulus, BigUInt(word: 2)))
            let x = pCtx.fromMont(pCtx.montMul(point.x, pCtx.toMont(inverse)))
            let r = BigUInt.mod(x, nCtx.modulus)
            guard !r.isZero else { continue }
            let kInverse = nCtx.powMod(base: k, exponent: BigUInt.sub(nCtx.modulus, BigUInt(word: 2)))
            let sum = nCtx.modAdd(z, nCtx.montMul(nCtx.toMont(r), nCtx.toMont(secret)))
            let s = nCtx.montMul(kInverse, sum)
            guard !s.isZero else { continue }
            return Data(r.toBigEndianBytes(paddedTo: 32) + s.toBigEndianBytes(paddedTo: 32))
        }
    }
}

extension X509PublicKey {
    func signingAlgorithm() throws -> String {
        switch self {
        case .rsa: return "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"
        case .ecP256: return "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha256"
        default: throw OfficeError.invalidArgument("Expected an RSA or P-256 certificate")
        }
    }
}
