import Foundation
import SwiftOfficeCore

// MARK: - Big Unsigned Integer and Montgomery Arithmetic

package struct BigUInt: Sendable, Equatable {
    package var limbs: [UInt64] // Little-endian 64-bit limbs, normalized (no trailing zero limbs)

    package static let zero = BigUInt(limbs: [])
    package static let one = BigUInt(limbs: [1])

    package init(limbs: [UInt64]) {
        var copy = limbs
        while copy.last == 0 { copy.removeLast() }
        self.limbs = copy
    }

    package init(word: UInt64) {
        self.limbs = word == 0 ? [] : [word]
    }

    package init(bigEndianBytes bytes: ArraySlice<UInt8>) {
        var slice = bytes
        while slice.first == 0 { slice = slice.dropFirst() }
        if slice.isEmpty {
            self.limbs = []
            return
        }
        let limbCount = (slice.count + 7) / 8
        var out = [UInt64](repeating: 0, count: limbCount)
        var cursor = slice.endIndex
        var limbIdx = 0
        while cursor > slice.startIndex {
            let dist = slice.distance(from: slice.startIndex, to: cursor)
            let chunkStart = slice.index(cursor, offsetBy: -min(8, dist))
            var word: UInt64 = 0
            for idx in chunkStart ..< cursor {
                word = (word << 8) | UInt64(slice[idx])
            }
            out[limbIdx] = word
            limbIdx += 1
            cursor = chunkStart
        }
        while out.last == 0 { out.removeLast() }
        self.limbs = out
    }

    package init(bigEndianBytes bytes: [UInt8]) {
        self.init(bigEndianBytes: bytes[...])
    }

    package init?(hex: String) {
        var clean: [UInt8] = []
        clean.reserveCapacity(hex.utf8.count / 2 + 1)
        var digits: [UInt8] = []
        for byte in hex.utf8 {
            let val: UInt8
            if byte >= 0x30 && byte <= 0x39 {
                val = byte - 0x30
            } else if byte >= 0x41 && byte <= 0x46 {
                val = byte - 0x41 + 10
            } else if byte >= 0x61 && byte <= 0x66 {
                val = byte - 0x61 + 10
            } else if byte == 0x20 || byte == 0x5F || byte == 0x0A {
                continue
            } else {
                return nil
            }
            digits.append(val)
        }
        var idx = 0
        if digits.count % 2 == 1 {
            clean.append(digits[0])
            idx = 1
        }
        while idx < digits.count {
            clean.append((digits[idx] << 4) | digits[idx + 1])
            idx += 2
        }
        self.init(bigEndianBytes: clean)
    }

    package var isZero: Bool { limbs.isEmpty }
    package var isOdd: Bool { (limbs.first ?? 0) & 1 == 1 }

    package var bitLength: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 64 + (64 - top.leadingZeroBitCount)
    }

    package func testBit(_ bit: Int) -> Bool {
        let wordIdx = bit >> 6
        guard wordIdx >= 0 && wordIdx < limbs.count else { return false }
        return ((limbs[wordIdx] >> UInt64(bit & 63)) & 1) == 1
    }

    package func toBigEndianBytes(paddedTo byteCount: Int) -> [UInt8] {
        let needed = max(byteCount, (bitLength + 7) / 8)
        if needed == 0 { return [] }
        var out = [UInt8](repeating: 0, count: needed)
        for idx in 0 ..< needed {
            let limbIdx = idx >> 3
            if limbIdx < limbs.count {
                let shift = UInt64((idx & 7) * 8)
                out[needed - 1 - idx] = UInt8(truncatingIfNeeded: limbs[limbIdx] >> shift)
            }
        }
        if out.count > byteCount && byteCount > 0 {
            return Array(out.suffix(byteCount))
        }
        return out
    }

    package static func compare(_ lhs: BigUInt, _ rhs: BigUInt) -> Int {
        if lhs.limbs.count != rhs.limbs.count {
            return lhs.limbs.count < rhs.limbs.count ? -1 : 1
        }
        for idx in stride(from: lhs.limbs.count - 1, through: 0, by: -1) where lhs.limbs[idx] != rhs.limbs[idx] {
            return lhs.limbs[idx] < rhs.limbs[idx] ? -1 : 1
        }
        return 0
    }

    package static func add(_ lhs: BigUInt, _ rhs: BigUInt) -> BigUInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        var out = [UInt64](repeating: 0, count: count + 1)
        var carry: UInt64 = 0
        for idx in 0 ..< count {
            let aVal = idx < lhs.limbs.count ? lhs.limbs[idx] : 0
            let bVal = idx < rhs.limbs.count ? rhs.limbs[idx] : 0
            let (s1, o1) = aVal.addingReportingOverflow(bVal)
            let (s2, o2) = s1.addingReportingOverflow(carry)
            out[idx] = s2
            carry = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        out[count] = carry
        return BigUInt(limbs: out)
    }

    /// Precondition: `lhs >= rhs`.
    package static func sub(_ lhs: BigUInt, _ rhs: BigUInt) -> BigUInt {
        var out = [UInt64](repeating: 0, count: lhs.limbs.count)
        var borrow: UInt64 = 0
        for idx in 0 ..< lhs.limbs.count {
            let aVal = lhs.limbs[idx]
            let bVal = idx < rhs.limbs.count ? rhs.limbs[idx] : 0
            let (d1, o1) = aVal.subtractingReportingOverflow(bVal)
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            out[idx] = d2
            borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        return BigUInt(limbs: out)
    }

    package static func mod(_ value: BigUInt, _ modulus: BigUInt) -> BigUInt {
        precondition(!modulus.isZero)
        if compare(value, modulus) < 0 { return value }
        var rem = BigUInt.zero
        for bit in stride(from: value.bitLength - 1, through: 0, by: -1) {
            var carry: UInt64 = value.testBit(bit) ? 1 : 0
            for idx in 0 ..< rem.limbs.count {
                let nextCarry = rem.limbs[idx] >> 63
                rem.limbs[idx] = (rem.limbs[idx] << 1) | carry
                carry = nextCarry
            }
            if carry != 0 { rem.limbs.append(carry) }
            if compare(rem, modulus) >= 0 {
                rem = sub(rem, modulus)
            }
        }
        return rem
    }
}

package struct MontgomeryContext: Sendable {
    package let modulus: BigUInt
    private let k: Int
    private let n0Inv: UInt64
    private let rSquaredModN: BigUInt
    package let montOne: BigUInt

    package init?(modulus: BigUInt) {
        guard modulus.isOdd else { return nil }
        self.modulus = modulus
        self.k = modulus.limbs.count
        let n0 = modulus.limbs[0]
        var x: UInt64 = 1
        for _ in 0 ..< 6 {
            x = x &* (2 &- (n0 &* x))
        }
        self.n0Inv = 0 &- x

        var r2Limbs = [UInt64](repeating: 0, count: 2 * k + 1)
        r2Limbs[2 * k] = 1
        let r2 = BigUInt.mod(BigUInt(limbs: r2Limbs), modulus)
        self.rSquaredModN = r2
        self.montOne = Self.reduce(lhs: BigUInt.one, rhs: r2, modulus: modulus, k: k, n0Inv: n0Inv)
    }

    package func toMont(_ value: BigUInt) -> BigUInt {
        let reduced = BigUInt.compare(value, modulus) >= 0 ? BigUInt.mod(value, modulus) : value
        return montMul(reduced, rSquaredModN)
    }

    package func fromMont(_ montValue: BigUInt) -> BigUInt {
        montMul(montValue, .one)
    }

    package func modAdd(_ lhs: BigUInt, _ rhs: BigUInt) -> BigUInt {
        let sum = BigUInt.add(lhs, rhs)
        return BigUInt.compare(sum, modulus) >= 0 ? BigUInt.sub(sum, modulus) : sum
    }

    package func modSub(_ lhs: BigUInt, _ rhs: BigUInt) -> BigUInt {
        if BigUInt.compare(lhs, rhs) >= 0 {
            return BigUInt.sub(lhs, rhs)
        }
        return BigUInt.sub(BigUInt.add(lhs, modulus), rhs)
    }

    package func montMul(_ lhs: BigUInt, _ rhs: BigUInt) -> BigUInt {
        Self.reduce(lhs: lhs, rhs: rhs, modulus: modulus, k: k, n0Inv: n0Inv)
    }

    package func powMod(base: BigUInt, exponent: BigUInt) -> BigUInt {
        if exponent.isZero { return BigUInt.compare(.one, modulus) < 0 ? .one : .zero }
        let montBase = toMont(base)
        var acc = montOne
        for bit in stride(from: exponent.bitLength - 1, through: 0, by: -1) {
            acc = montMul(acc, acc)
            if exponent.testBit(bit) {
                acc = montMul(acc, montBase)
            }
        }
        return fromMont(acc)
    }

    private static func reduce(
        lhs: BigUInt,
        rhs: BigUInt,
        modulus: BigUInt,
        k: Int,
        n0Inv: UInt64
    ) -> BigUInt {
        var t = [UInt64](repeating: 0, count: 2 * k + 2)
        for i in 0 ..< k {
            let ai = i < lhs.limbs.count ? lhs.limbs[i] : 0
            var carry: UInt64 = 0
            for j in 0 ..< k {
                let bj = j < rhs.limbs.count ? rhs.limbs[j] : 0
                let (hi, lo) = ai.multipliedFullWidth(by: bj)
                let (s1, o1) = lo.addingReportingOverflow(t[i + j])
                let (s2, o2) = s1.addingReportingOverflow(carry)
                t[i + j] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            let (sumK, overK) = t[i + k].addingReportingOverflow(carry)
            t[i + k] = sumK
            if overK { t[i + k + 1] &+= 1 }
        }

        for i in 0 ..< k {
            let m = t[i] &* n0Inv
            var carry: UInt64 = 0
            for j in 0 ..< k {
                let (hi, lo) = m.multipliedFullWidth(by: modulus.limbs[j])
                let (s1, o1) = lo.addingReportingOverflow(t[i + j])
                let (s2, o2) = s1.addingReportingOverflow(carry)
                t[i + j] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            var idx = i + k
            while carry > 0 && idx < t.count {
                let (sum, over) = t[idx].addingReportingOverflow(carry)
                t[idx] = sum
                carry = over ? 1 : 0
                idx += 1
            }
        }

        let res = BigUInt(limbs: Array(t[k ..< (2 * k + 2)]))
        return BigUInt.compare(res, modulus) >= 0 ? BigUInt.sub(res, modulus) : res
    }
}

// MARK: - Strict ASN.1 DER Reader and X.509 Key Extractor

package enum X509PublicKey: Sendable, Equatable {
    case rsa(modulus: [UInt8], exponent: [UInt8])
    case ecP256(qx: [UInt8], qy: [UInt8])
    case ecP384(qx: [UInt8], qy: [UInt8])
}

package struct X509ParsedCertificate: Sendable, Equatable {
    package let subjectCommonName: String?
    package let notBefore: String?
    package let notAfter: String?
    package let notBeforeDate: Date?
    package let notAfterDate: Date?
    package let basicConstraintsCA: Bool?
    package let publicKey: X509PublicKey
    let tbsBytes: Data
    let issuerRaw: [UInt8]
    let subjectRaw: [UInt8]
    let signatureAlgorithmURI: String
    let signatureBytes: [UInt8]
}

struct ASN1Node {
    let tag: UInt8
    let value: ArraySlice<UInt8>
    let rawSlice: ArraySlice<UInt8>
}

enum ASN1DER {
    static func readNode(_ bytes: [UInt8], at cursor: inout Int, end: Int) -> ASN1Node? {
        guard cursor < end else { return nil }
        let nodeStart = cursor
        let tag = bytes[cursor]
        cursor += 1
        guard cursor < end else { return nil }
        let lenByte = bytes[cursor]
        cursor += 1

        let length: Int
        if (lenByte & 0x80) == 0 {
            length = Int(lenByte)
        } else {
            let countBytes = Int(lenByte & 0x7F)
            guard countBytes >= 1 && countBytes <= 4 && cursor + countBytes <= end else { return nil }
            // ITU-T X.690 §10.1: reject non-minimal leading zero byte in definite long-form length
            guard bytes[cursor] != 0x00 else { return nil }
            var acc = 0
            for _ in 0 ..< countBytes {
                acc = (acc << 8) | Int(bytes[cursor])
                cursor += 1
            }
            // ITU-T X.690 §10.1: lengths < 128 MUST use short-form encoding
            guard acc >= 128 else { return nil }
            length = acc
        }
        guard length >= 0 && length <= end - cursor else { return nil }
        let nodeEnd = cursor + length
        let slice = bytes[cursor ..< nodeEnd]
        let raw = bytes[nodeStart ..< nodeEnd]
        cursor = nodeEnd
        return ASN1Node(tag: tag, value: slice, rawSlice: raw)
    }

    static func readChildren(of slice: ArraySlice<UInt8>, in bytes: [UInt8]) -> [ASN1Node]? {
        var cursor = slice.startIndex
        let end = slice.endIndex
        var out: [ASN1Node] = []
        while cursor < end {
            guard let child = readNode(bytes, at: &cursor, end: end) else { return nil }
            out.append(child)
        }
        return out
    }

    static func decodePositiveInteger(_ node: ASN1Node) -> [UInt8]? {
        guard node.tag == 0x02, !node.value.isEmpty else { return nil }
        let first = node.value[node.value.startIndex]
        if (first & 0x80) != 0 { return nil }
        if node.value.count == 1 {
            return first == 0x00 ? nil : [first]
        }
        if first == 0x00 {
            let secondIdx = node.value.index(after: node.value.startIndex)
            // ITU-T X.690 §8.3.2: leading 0x00 is valid iff MSB of next octet is 1
            guard (node.value[secondIdx] & 0x80) != 0 else { return nil }
            return Array(node.value.dropFirst())
        }
        return Array(node.value)
    }

    static func decodeBitStringZeroUnused(_ node: ASN1Node) -> [UInt8]? {
        guard node.tag == 0x03, node.value.count >= 2, node.value.first == 0x00 else { return nil }
        return Array(node.value.dropFirst())
    }
}

package enum X509CertificateParser {
    private static let oidRSAEncryption: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
    private static let oidECPublicKey: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
    private static let oidSecp256r1: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
    private static let oidSecp384r1: [UInt8] = [0x2B, 0x81, 0x04, 0x00, 0x22]
    private static let oidCommonName: [UInt8] = [0x55, 0x04, 0x03]
    private static let oidOrganization: [UInt8] = [0x55, 0x04, 0x0A]

    package static func parse(derBytes: [UInt8]) -> X509ParsedCertificate? {
        var topCursor = 0
        guard let certSeq = ASN1DER.readNode(derBytes, at: &topCursor, end: derBytes.count),
              certSeq.tag == 0x30,
              topCursor == derBytes.count,
              let certChildren = ASN1DER.readChildren(of: certSeq.value, in: derBytes),
              certChildren.count == 3,
              certChildren[0].tag == 0x30,
              let outerAlgOID = extractAlgorithmOID(certChildren[1], in: derBytes),
              let certSigURI = mapCertSignatureOID(outerAlgOID),
              let certSigBytes = ASN1DER.decodeBitStringZeroUnused(certChildren[2]),
              let tbsChildren = ASN1DER.readChildren(of: certChildren[0].value, in: derBytes) else {
            return nil
        }

        var idx = 0
        if idx < tbsChildren.count && tbsChildren[idx].tag == 0xA0 {
            idx += 1
        }
        guard idx + 5 < tbsChildren.count,
              let innerAlgOID = extractAlgorithmOID(tbsChildren[idx + 1], in: derBytes),
              innerAlgOID == outerAlgOID else {
            return nil
        }
        let issuerNode = tbsChildren[idx + 2]
        let validityNode = tbsChildren[idx + 3]
        let subjectNode = tbsChildren[idx + 4]
        let spkiNode = tbsChildren[idx + 5]

        let validity = parseValidityWithDates(validityNode, in: derBytes)
        guard validity.notBeforeDate != nil, validity.notAfterDate != nil else { return nil }
        let subjectCN = parseSubjectCommonName(subjectNode, in: derBytes)
        guard let publicKey = parseSPKI(spkiNode, in: derBytes) else { return nil }
        let basicCA = parseBasicConstraintsCA(from: tbsChildren.dropFirst(idx + 6), in: derBytes)

        let issuerRaw = Array(issuerNode.rawSlice)
        let subjectRaw = Array(subjectNode.rawSlice)
        let tbsData = Data(certChildren[0].rawSlice)

        if issuerRaw == subjectRaw {
            guard XMLDSigCryptoVerifier.verify(
                signedBytes: tbsData,
                signatureBytes: certSigBytes,
                algorithmURI: certSigURI,
                publicKey: publicKey,
                allowDERECDSA: true
            ) else {
                return nil
            }
        }

        return X509ParsedCertificate(
            subjectCommonName: subjectCN,
            notBefore: validity.notBefore,
            notAfter: validity.notAfter,
            notBeforeDate: validity.notBeforeDate,
            notAfterDate: validity.notAfterDate,
            basicConstraintsCA: basicCA,
            publicKey: publicKey,
            tbsBytes: tbsData,
            issuerRaw: issuerRaw,
            subjectRaw: subjectRaw,
            signatureAlgorithmURI: certSigURI,
            signatureBytes: certSigBytes
        )
    }

    private static func extractAlgorithmOID(_ algSeq: ASN1Node, in bytes: [UInt8]) -> [UInt8]? {
        guard algSeq.tag == 0x30,
              let kids = ASN1DER.readChildren(of: algSeq.value, in: bytes),
              !kids.isEmpty,
              kids[0].tag == 0x06 else {
            return nil
        }
        return Array(kids[0].value)
    }

    private static func mapCertSignatureOID(_ oid: [UInt8]) -> String? {
        switch oid {
        case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x05]:
            return "http://www.w3.org/2000/09/xmldsig#rsa-sha1"
        case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B]:
            return "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"
        case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0C]:
            return "http://www.w3.org/2001/04/xmldsig-more#rsa-sha384"
        case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0D]:
            return "http://www.w3.org/2001/04/xmldsig-more#rsa-sha512"
        case [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x01]:
            return "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha1"
        case [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]:
            return "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha256"
        case [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x03]:
            return "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha384"
        case [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x04]:
            return "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha512"
        default:
            return nil
        }
    }

    /// Common name (or organization) of a DER-encoded X.501 `Name`, e.g. `X509ParsedCertificate.issuerRaw`.
    package static func commonName(ofEncodedName raw: [UInt8]) -> String? {
        var cursor = 0
        guard let node = ASN1DER.readNode(raw, at: &cursor, end: raw.count) else { return nil }
        return parseSubjectCommonName(node, in: raw)
    }

    private static func parseSubjectCommonName(_ node: ASN1Node, in bytes: [UInt8]) -> String? {
        guard node.tag == 0x30, let rdns = ASN1DER.readChildren(of: node.value, in: bytes) else { return nil }
        var fallbackOrg: String?
        for rdn in rdns where rdn.tag == 0x31 {
            guard let avas = ASN1DER.readChildren(of: rdn.value, in: bytes) else { continue }
            for ava in avas where ava.tag == 0x30 {
                guard let pair = ASN1DER.readChildren(of: ava.value, in: bytes),
                      pair.count >= 2,
                      pair[0].tag == 0x06 else { continue }
                let oid = Array(pair[0].value)
                if oid == oidCommonName, let str = decodeASN1String(pair[1]) {
                    return str
                }
                if oid == oidOrganization, fallbackOrg == nil {
                    fallbackOrg = decodeASN1String(pair[1])
                }
            }
        }
        return fallbackOrg
    }

    private static func decodeASN1String(_ node: ASN1Node) -> String? {
        switch node.tag {
        case 0x0C, 0x13, 0x16, 0x14:
            let str = String(decoding: node.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return str.isEmpty ? nil : str
        case 0x1E where node.value.count.isMultiple(of: 2):
            var units: [UInt16] = []
            var pos = node.value.startIndex
            while pos < node.value.endIndex {
                let hi = UInt16(node.value[pos]) << 8
                let lo = UInt16(node.value[pos + 1])
                units.append(hi | lo)
                pos += 2
            }
            let str = String(decoding: units, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return str.isEmpty ? nil : str
        default:
            return nil
        }
    }

    private static func parseSPKI(_ spkiNode: ASN1Node, in bytes: [UInt8]) -> X509PublicKey? {
        guard spkiNode.tag == 0x30,
              let kids = ASN1DER.readChildren(of: spkiNode.value, in: bytes),
              kids.count >= 2,
              kids[0].tag == 0x30,
              let algKids = ASN1DER.readChildren(of: kids[0].value, in: bytes),
              !algKids.isEmpty,
              algKids[0].tag == 0x06,
              let keyBitBytes = ASN1DER.decodeBitStringZeroUnused(kids[1]) else {
            return nil
        }
        let algOID = Array(algKids[0].value)
        if algOID == oidRSAEncryption {
            return parseRSAPublicKey(keyBitBytes)
        }
        if algOID == oidECPublicKey, algKids.count >= 2, algKids[1].tag == 0x06 {
            let curveOID = Array(algKids[1].value)
            if curveOID == oidSecp256r1 {
                return parseECPoint(keyBitBytes, coordLen: 32, isP256: true)
            }
            if curveOID == oidSecp384r1 {
                return parseECPoint(keyBitBytes, coordLen: 48, isP256: false)
            }
        }
        return nil
    }

    private static func parseRSAPublicKey(_ der: [UInt8]) -> X509PublicKey? {
        var cursor = 0
        guard let seq = ASN1DER.readNode(der, at: &cursor, end: der.count),
              seq.tag == 0x30,
              cursor == der.count,
              let kids = ASN1DER.readChildren(of: seq.value, in: der),
              kids.count == 2,
              let modulus = ASN1DER.decodePositiveInteger(kids[0]),
              let exponent = ASN1DER.decodePositiveInteger(kids[1]),
              modulus.count <= 1024,
              BigUInt(bigEndianBytes: modulus).bitLength >= 2048,
              (modulus.last ?? 0) & 1 == 1,
              !exponent.isEmpty else {
            return nil
        }
        return .rsa(modulus: modulus, exponent: exponent)
    }

    static func parseECPoint(_ raw: [UInt8], coordLen: Int, isP256: Bool) -> X509PublicKey? {
        if raw.count == 1 + 2 * coordLen && raw[0] == 0x04 {
            let qx = Array(raw[1 ..< (1 + coordLen)])
            let qy = Array(raw[(1 + coordLen) ..< (1 + 2 * coordLen)])
            let curve = isP256 ? ECCurveParams.p256 : ECCurveParams.p384
            guard curve.isOnCurve(qx: BigUInt(bigEndianBytes: qx), qy: BigUInt(bigEndianBytes: qy)) else {
                return nil
            }
            return isP256 ? .ecP256(qx: qx, qy: qy) : .ecP384(qx: qx, qy: qy)
        }
        if raw.count == 1 + coordLen && (raw[0] == 0x02 || raw[0] == 0x03) {
            let qx = Array(raw[1 ..< (1 + coordLen)])
            let curve = isP256 ? ECCurveParams.p256 : ECCurveParams.p384
            guard let qy = curve.decompressY(qxBytes: qx, isOdd: raw[0] == 0x03) else { return nil }
            return isP256 ? .ecP256(qx: qx, qy: qy) : .ecP384(qx: qx, qy: qy)
        }
        return nil
    }
}

// MARK: - RSA PKCS#1 v1.5 and ECDSA (P-256 / P-384) Verifiers

struct ECCurveParams: Sendable {
    let coordByteLength: Int
    let pCtx: MontgomeryContext
    let nCtx: MontgomeryContext
    let bMont: BigUInt
    let gxMont: BigUInt
    let gyMont: BigUInt

    static let p256: ECCurveParams = {
        let p = BigUInt(hex: "ffffffff00000001000000000000000000000000ffffffffffffffffffffffff")!
        let n = BigUInt(hex: "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551")!
        let b = BigUInt(hex: "5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b")!
        let gx = BigUInt(hex: "6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296")!
        let gy = BigUInt(hex: "4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5")!
        let pCtx = MontgomeryContext(modulus: p)!
        let nCtx = MontgomeryContext(modulus: n)!
        return ECCurveParams(
            coordByteLength: 32,
            pCtx: pCtx,
            nCtx: nCtx,
            bMont: pCtx.toMont(b),
            gxMont: pCtx.toMont(gx),
            gyMont: pCtx.toMont(gy)
        )
    }()

    static let p384: ECCurveParams = {
        let p = BigUInt(hex: "fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff")!
        let n = BigUInt(hex: "ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973")!
        let b = BigUInt(hex: "b3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef")!
        let gx = BigUInt(hex: "aa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7")!
        let gy = BigUInt(hex: "3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f")!
        let pCtx = MontgomeryContext(modulus: p)!
        let nCtx = MontgomeryContext(modulus: n)!
        return ECCurveParams(
            coordByteLength: 48,
            pCtx: pCtx,
            nCtx: nCtx,
            bMont: pCtx.toMont(b),
            gxMont: pCtx.toMont(gx),
            gyMont: pCtx.toMont(gy)
        )
    }()

    struct JacobianPoint {
        var x: BigUInt
        var y: BigUInt
        var z: BigUInt
    }

    func decompressY(qxBytes: [UInt8], isOdd: Bool) -> [UInt8]? {
        let qx = BigUInt(bigEndianBytes: qxBytes)
        guard BigUInt.compare(qx, pCtx.modulus) < 0 else { return nil }
        let xM = pCtx.toMont(qx)
        let x2 = pCtx.montMul(xM, xM)
        let x3 = pCtx.montMul(x2, xM)
        let threeX = pCtx.modAdd(pCtx.modAdd(xM, xM), xM)
        let rhs = pCtx.fromMont(pCtx.modAdd(pCtx.modSub(x3, threeX), bMont))
        let pPlus1 = BigUInt.add(pCtx.modulus, .one)
        var expLimbs = pPlus1.limbs
        var carry: UInt64 = 0
        for idx in stride(from: expLimbs.count - 1, through: 0, by: -1) {
            let nextCarry = (expLimbs[idx] & 3) << 62
            expLimbs[idx] = (expLimbs[idx] >> 2) | carry
            carry = nextCarry
        }
        var y = pCtx.powMod(base: rhs, exponent: BigUInt(limbs: expLimbs))
        let yM = pCtx.toMont(y)
        guard pCtx.fromMont(pCtx.montMul(yM, yM)) == rhs else { return nil }
        if y.isOdd != isOdd {
            y = BigUInt.sub(pCtx.modulus, y)
        }
        return y.toBigEndianBytes(paddedTo: coordByteLength)
    }

    func isOnCurve(qx: BigUInt, qy: BigUInt) -> Bool {
        guard !qx.isZero || !qy.isZero,
              BigUInt.compare(qx, pCtx.modulus) < 0,
              BigUInt.compare(qy, pCtx.modulus) < 0 else {
            return false
        }
        let xM = pCtx.toMont(qx)
        let yM = pCtx.toMont(qy)
        let lhs = pCtx.montMul(yM, yM)
        let x2 = pCtx.montMul(xM, xM)
        let x3 = pCtx.montMul(x2, xM)
        let threeX = pCtx.modAdd(pCtx.modAdd(xM, xM), xM)
        let rhs = pCtx.modAdd(pCtx.modSub(x3, threeX), bMont)
        return lhs == rhs
    }

    private func pointDouble(_ pt: JacobianPoint) -> JacobianPoint {
        if pt.z.isZero || pt.y.isZero {
            return JacobianPoint(x: .zero, y: pCtx.montOne, z: .zero)
        }
        let y2 = pCtx.montMul(pt.y, pt.y)
        let xy2 = pCtx.montMul(pt.x, y2)
        let s2 = pCtx.modAdd(xy2, xy2)
        let s = pCtx.modAdd(s2, s2)
        let z2 = pCtx.montMul(pt.z, pt.z)
        let xMinusZ2 = pCtx.modSub(pt.x, z2)
        let xPlusZ2 = pCtx.modAdd(pt.x, z2)
        let prod = pCtx.montMul(xMinusZ2, xPlusZ2)
        let m = pCtx.modAdd(pCtx.modAdd(prod, prod), prod)
        let m2 = pCtx.montMul(m, m)
        let x3 = pCtx.modSub(m2, pCtx.modAdd(s, s))
        let y4 = pCtx.montMul(y2, y2)
        let twoY4 = pCtx.modAdd(y4, y4)
        let fourY4 = pCtx.modAdd(twoY4, twoY4)
        let eightY4 = pCtx.modAdd(fourY4, fourY4)
        let y3 = pCtx.modSub(pCtx.montMul(m, pCtx.modSub(s, x3)), eightY4)
        let yz = pCtx.montMul(pt.y, pt.z)
        let z3 = pCtx.modAdd(yz, yz)
        return JacobianPoint(x: x3, y: y3, z: z3)
    }

    private func pointAdd(_ p1: JacobianPoint, _ p2: JacobianPoint) -> JacobianPoint {
        if p1.z.isZero { return p2 }
        if p2.z.isZero { return p1 }
        let z1z1 = pCtx.montMul(p1.z, p1.z)
        let z2z2 = pCtx.montMul(p2.z, p2.z)
        let u1 = pCtx.montMul(p1.x, z2z2)
        let u2 = pCtx.montMul(p2.x, z1z1)
        let s1 = pCtx.montMul(p1.y, pCtx.montMul(p2.z, z2z2))
        let s2 = pCtx.montMul(p2.y, pCtx.montMul(p1.z, z1z1))
        if u1 == u2 {
            if s1 != s2 {
                return JacobianPoint(x: .zero, y: pCtx.montOne, z: .zero)
            }
            return pointDouble(p1)
        }
        let h = pCtx.modSub(u2, u1)
        let r = pCtx.modSub(s2, s1)
        let hh = pCtx.montMul(h, h)
        let hhh = pCtx.montMul(h, hh)
        let v = pCtx.montMul(u1, hh)
        let x3 = pCtx.modSub(pCtx.modSub(pCtx.montMul(r, r), hhh), pCtx.modAdd(v, v))
        let y3 = pCtx.modSub(pCtx.montMul(r, pCtx.modSub(v, x3)), pCtx.montMul(s1, hhh))
        let z3 = pCtx.montMul(pCtx.montMul(p1.z, p2.z), h)
        return JacobianPoint(x: x3, y: y3, z: z3)
    }

    private func scalarMul(_ k: BigUInt, point: JacobianPoint) -> JacobianPoint {
        var acc = JacobianPoint(x: .zero, y: pCtx.montOne, z: .zero)
        for bit in stride(from: k.bitLength - 1, through: 0, by: -1) {
            acc = pointDouble(acc)
            if k.testBit(bit) {
                acc = pointAdd(acc, point)
            }
        }
        return acc
    }

    func verifyECDSA(
        qxBytes: [UInt8],
        qyBytes: [UInt8],
        signature: [UInt8],
        digest: [UInt8],
        allowDER: Bool = false
    ) -> Bool {
        let qx = BigUInt(bigEndianBytes: qxBytes)
        let qy = BigUInt(bigEndianBytes: qyBytes)
        guard isOnCurve(qx: qx, qy: qy),
              let (r, s) = parseECDSASignature(signature, allowDER: allowDER) else {
            return false
        }
        let n = nCtx.modulus
        guard !r.isZero && BigUInt.compare(r, n) < 0,
              !s.isZero && BigUInt.compare(s, n) < 0 else {
            return false
        }

        let zBytes = digest.count > coordByteLength ? Array(digest.prefix(coordByteLength)) : digest
        let zRaw = BigUInt(bigEndianBytes: zBytes)
        let z = BigUInt.compare(zRaw, n) >= 0 ? BigUInt.sub(zRaw, n) : zRaw

        let nMinus2 = BigUInt.sub(n, BigUInt(word: 2))
        let w = nCtx.powMod(base: s, exponent: nMinus2)
        let wMont = nCtx.toMont(w)
        let u1 = nCtx.fromMont(nCtx.montMul(nCtx.toMont(z), wMont))
        let u2 = nCtx.fromMont(nCtx.montMul(nCtx.toMont(r), wMont))

        let gPt = JacobianPoint(x: gxMont, y: gyMont, z: pCtx.montOne)
        let qPt = JacobianPoint(x: pCtx.toMont(qx), y: pCtx.toMont(qy), z: pCtx.montOne)
        let sumPt = pointAdd(scalarMul(u1, point: gPt), scalarMul(u2, point: qPt))
        guard !sumPt.z.isZero else { return false }

        let z2Raw = pCtx.fromMont(pCtx.montMul(sumPt.z, sumPt.z))
        let pMinus2 = BigUInt.sub(pCtx.modulus, BigUInt(word: 2))
        let z2Inv = pCtx.powMod(base: z2Raw, exponent: pMinus2)
        let xAffine = pCtx.fromMont(pCtx.montMul(sumPt.x, pCtx.toMont(z2Inv)))
        let v = BigUInt.compare(xAffine, n) >= 0 ? BigUInt.sub(xAffine, n) : xAffine
        return v == r
    }

    private func parseECDSASignature(_ raw: [UInt8], allowDER: Bool) -> (r: BigUInt, s: BigUInt)? {
        if raw.count == 2 * coordByteLength {
            let r = BigUInt(bigEndianBytes: raw[0 ..< coordByteLength])
            let s = BigUInt(bigEndianBytes: raw[coordByteLength ..< (2 * coordByteLength)])
            return (r, s)
        }
        guard allowDER else { return nil }
        var cursor = 0
        if raw.first == 0x30,
           let seq = ASN1DER.readNode(raw, at: &cursor, end: raw.count),
           seq.tag == 0x30,
           cursor == raw.count,
           let kids = ASN1DER.readChildren(of: seq.value, in: raw),
           kids.count == 2,
           let rBytes = ASN1DER.decodePositiveInteger(kids[0]),
           let sBytes = ASN1DER.decodePositiveInteger(kids[1]) {
            return (BigUInt(bigEndianBytes: rBytes), BigUInt(bigEndianBytes: sBytes))
        }
        return nil
    }
}

package enum XMLDSigCryptoVerifier {
    package enum SignatureScheme {
        case rsa(OfficeHashAlgorithm)
        case ecdsa(OfficeHashAlgorithm)

        package init?(algorithmURI: String) {
            switch algorithmURI.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "http://www.w3.org/2000/09/xmldsig#rsa-sha1": self = .rsa(.sha1)
            case "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256": self = .rsa(.sha256)
            case "http://www.w3.org/2001/04/xmldsig-more#rsa-sha384": self = .rsa(.sha384)
            case "http://www.w3.org/2001/04/xmldsig-more#rsa-sha512": self = .rsa(.sha512)
            case "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha1": self = .ecdsa(.sha1)
            case "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha256": self = .ecdsa(.sha256)
            case "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha384": self = .ecdsa(.sha384)
            case "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha512": self = .ecdsa(.sha512)
            default: return nil
            }
        }

        package var hashAlgorithm: OfficeHashAlgorithm {
            switch self {
            case .rsa(let alg), .ecdsa(let alg): return alg
            }
        }
    }

    package static func verify(
        signedBytes: Data,
        signatureBytes: [UInt8],
        algorithmURI: String,
        publicKey: X509PublicKey,
        allowDERECDSA: Bool = false
    ) -> Bool {
        guard let scheme = SignatureScheme(algorithmURI: algorithmURI) else { return false }
        let digest = OfficeCryptoPrimitives.hash(scheme.hashAlgorithm, signedBytes)
        switch (scheme, publicKey) {
        case let (.rsa(hashAlg), .rsa(modulus, exponent)):
            return verifyRSAPKCS1v15(
                modulusBytes: modulus,
                exponentBytes: exponent,
                signatureBytes: signatureBytes,
                digest: digest,
                hashAlgorithm: hashAlg
            )
        case let (.ecdsa(_), .ecP256(qx, qy)):
            return ECCurveParams.p256.verifyECDSA(
                qxBytes: qx,
                qyBytes: qy,
                signature: signatureBytes,
                digest: digest,
                allowDER: allowDERECDSA
            )
        case let (.ecdsa(_), .ecP384(qx, qy)):
            return ECCurveParams.p384.verifyECDSA(
                qxBytes: qx,
                qyBytes: qy,
                signature: signatureBytes,
                digest: digest,
                allowDER: allowDERECDSA
            )
        default:
            return false
        }
    }

    private static func verifyRSAPKCS1v15(
        modulusBytes: [UInt8],
        exponentBytes: [UInt8],
        signatureBytes: [UInt8],
        digest: [UInt8],
        hashAlgorithm: OfficeHashAlgorithm
    ) -> Bool {
        let k = modulusBytes.count
        let n = BigUInt(bigEndianBytes: modulusBytes)
        guard n.bitLength >= 2048, k <= 1024, signatureBytes.count == k else { return false }
        let e = BigUInt(bigEndianBytes: exponentBytes)
        let s = BigUInt(bigEndianBytes: signatureBytes)
        // An exponent is odd, and every signer in practice stays below 64 bits; a wider one only costs time.
        guard !s.isZero, BigUInt.compare(s, n) < 0,
              e.isOdd, e.bitLength <= 64, BigUInt.compare(e, BigUInt(word: 3)) >= 0,
              let mont = MontgomeryContext(modulus: n) else {
            return false
        }

        let m = mont.powMod(base: s, exponent: e)
        let em = m.toBigEndianBytes(paddedTo: k)
        let prefixWithNull = derDigestInfoPrefix(for: hashAlgorithm, withNullParam: true)
        if matchesStrictEMSA(em: em, k: k, prefix: prefixWithNull, digest: digest) {
            return true
        }
        let prefixNoNull = derDigestInfoPrefix(for: hashAlgorithm, withNullParam: false)
        return matchesStrictEMSA(em: em, k: k, prefix: prefixNoNull, digest: digest)
    }

    private static func matchesStrictEMSA(em: [UInt8], k: Int, prefix: [UInt8], digest: [UInt8]) -> Bool {
        let tLen = prefix.count + digest.count
        let psLen = k - 3 - tLen
        guard psLen >= 8 else { return false }
        var expected = [UInt8]()
        expected.reserveCapacity(k)
        expected.append(0x00)
        expected.append(0x01)
        expected.append(contentsOf: repeatElement(0xFF, count: psLen))
        expected.append(0x00)
        expected.append(contentsOf: prefix)
        expected.append(contentsOf: digest)
        return OfficeCryptoPrimitives.constantTimeEqual(em, expected)
    }

    private static func derDigestInfoPrefix(for algorithm: OfficeHashAlgorithm, withNullParam: Bool) -> [UInt8] {
        let sha2OID: [UInt8] = [0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02]
        switch (algorithm, withNullParam) {
        case (.sha1, true):
            return [0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2B, 0x0E, 0x03, 0x02, 0x1A, 0x05, 0x00, 0x04, 0x14]
        case (.sha1, false):
            return [0x30, 0x1F, 0x30, 0x07, 0x06, 0x05, 0x2B, 0x0E, 0x03, 0x02, 0x1A, 0x04, 0x14]
        case (.sha256, true):
            return [0x30, 0x31, 0x30, 0x0D] + sha2OID + [0x01, 0x05, 0x00, 0x04, 0x20]
        case (.sha256, false):
            return [0x30, 0x2F, 0x30, 0x0B] + sha2OID + [0x01, 0x04, 0x20]
        case (.sha384, true):
            return [0x30, 0x41, 0x30, 0x0D] + sha2OID + [0x02, 0x05, 0x00, 0x04, 0x30]
        case (.sha384, false):
            return [0x30, 0x3F, 0x30, 0x0B] + sha2OID + [0x02, 0x04, 0x30]
        case (.sha512, true):
            return [0x30, 0x51, 0x30, 0x0D] + sha2OID + [0x03, 0x05, 0x00, 0x04, 0x40]
        case (.sha512, false):
            return [0x30, 0x4F, 0x30, 0x0B] + sha2OID + [0x03, 0x04, 0x40]
        }
    }
}
