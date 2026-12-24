import Foundation
import SwiftOfficeCore

// MARK: - X.509 Validity Window, BasicConstraints, Chain Discovery and Verification

extension X509CertificateParser {
    private static let oidBasicConstraints: [UInt8] = [0x55, 0x1D, 0x13]

    struct ParsedValidity {
        var notBefore: String?
        var notAfter: String?
        var notBeforeDate: Date?
        var notAfterDate: Date?
    }

    package static func parseVerifiedLeaf(
        from derCerts: [[UInt8]],
        expectedKeyValue: X509PublicKey? = nil,
        referenceDate: Date = Date()
    ) -> X509ParsedCertificate? {
        guard !derCerts.isEmpty else { return nil }
        var parsedChain: [X509ParsedCertificate] = []
        parsedChain.reserveCapacity(derCerts.count)
        for der in derCerts {
            guard let cert = parse(derBytes: der) else { return nil }
            parsedChain.append(cert)
        }

        guard let leaf = selectLeafCertificate(from: parsedChain, expectedKeyValue: expectedKeyValue) else {
            return nil
        }
        return verifiedChain(leaf: leaf, pool: parsedChain, referenceDate: referenceDate) == nil ? nil : leaf
    }

    static func selectLeafCertificate(
        from chain: [X509ParsedCertificate],
        expectedKeyValue: X509PublicKey?
    ) -> X509ParsedCertificate? {
        if chain.isEmpty { return nil }
        if chain.count == 1 {
            if let expectedKey = expectedKeyValue, chain[0].publicKey != expectedKey {
                return nil
            }
            return chain[0]
        }

        let nonCACandidates = chain.enumerated().filter { $0.element.basicConstraintsCA != true }
        let candidates = nonCACandidates.isEmpty ? Array(chain.enumerated()) : nonCACandidates

        if let expectedKey = expectedKeyValue {
            return candidates.first { $0.element.publicKey == expectedKey }?.element
        }
        if let trueLeaf = candidates.first(where: { idx, candidate in
            !chain.enumerated().contains { otherIdx, other in
                otherIdx != idx && other.tbsBytes != candidate.tbsBytes && other.issuerRaw == candidate.subjectRaw
            }
        }) {
            return trueLeaf.element
        }
        return candidates.first { $0.element.issuerRaw != $0.element.subjectRaw }?.element
            ?? candidates[0].element
    }

    /// The certificates from `leaf` to a self-signed root in `pool`, or `nil` when a link, date or CA flag is wrong.
    static func verifiedChain(
        leaf: X509ParsedCertificate,
        pool: [X509ParsedCertificate],
        referenceDate: Date
    ) -> [X509ParsedCertificate]? {
        var chain: [X509ParsedCertificate] = []
        var current = leaf
        var visited = Set<Data>()

        for _ in 0 ..< 16 {
            guard visited.insert(current.tbsBytes).inserted,
                  let nb = current.notBeforeDate,
                  let na = current.notAfterDate,
                  nb <= referenceDate,
                  referenceDate <= na else {
                return nil
            }
            chain.append(current)

            if current.issuerRaw == current.subjectRaw {
                return XMLDSigCryptoVerifier.verify(
                    signedBytes: current.tbsBytes,
                    signatureBytes: current.signatureBytes,
                    algorithmURI: current.signatureAlgorithmURI,
                    publicKey: current.publicKey,
                    allowDERECDSA: true
                ) ? chain : nil
            }

            guard let issuer = pool.first(where: { candidate in
                candidate.tbsBytes != current.tbsBytes
                    && candidate.subjectRaw == current.issuerRaw
                    && candidate.basicConstraintsCA == true
            }) else {
                return nil
            }
            guard XMLDSigCryptoVerifier.verify(
                signedBytes: current.tbsBytes,
                signatureBytes: current.signatureBytes,
                algorithmURI: current.signatureAlgorithmURI,
                publicKey: issuer.publicKey,
                allowDERECDSA: true
            ) else {
                return nil
            }
            current = issuer
        }
        return nil
    }

    static func parseBasicConstraintsCA(
        from trailingTBSNodes: ArraySlice<ASN1Node>,
        in bytes: [UInt8]
    ) -> Bool? {
        guard let extWrapper = trailingTBSNodes.first(where: { $0.tag == 0xA3 }),
              let wrapperKids = ASN1DER.readChildren(of: extWrapper.value, in: bytes),
              let extSeq = wrapperKids.first(where: { $0.tag == 0x30 }),
              let exts = ASN1DER.readChildren(of: extSeq.value, in: bytes) else {
            return nil
        }
        for ext in exts where ext.tag == 0x30 {
            guard let fields = ASN1DER.readChildren(of: ext.value, in: bytes),
                  fields.count >= 2,
                  fields[0].tag == 0x06,
                  Array(fields[0].value) == oidBasicConstraints else {
                continue
            }
            let octetNode = fields[fields.count - 1]
            guard octetNode.tag == 0x04 else { return nil }
            let bcBytes = Array(octetNode.value)
            var cursor = 0
            guard let bcSeq = ASN1DER.readNode(bcBytes, at: &cursor, end: bcBytes.count),
                  bcSeq.tag == 0x30,
                  let bcKids = ASN1DER.readChildren(of: bcSeq.value, in: bcBytes) else {
                return nil
            }
            if let boolNode = bcKids.first(where: { $0.tag == 0x01 }),
               boolNode.value.count == 1 {
                return boolNode.value[boolNode.value.startIndex] != 0x00
            }
            return false
        }
        return nil
    }

    static func parseValidityWithDates(_ node: ASN1Node, in bytes: [UInt8]) -> ParsedValidity {
        guard node.tag == 0x30,
              let kids = ASN1DER.readChildren(of: node.value, in: bytes),
              kids.count >= 2 else {
            return ParsedValidity()
        }
        let nbStr = (kids[0].tag == 0x17 || kids[0].tag == 0x18)
            ? String(decoding: kids[0].value, as: UTF8.self)
            : nil
        let naStr = (kids[1].tag == 0x17 || kids[1].tag == 0x18)
            ? String(decoding: kids[1].value, as: UTF8.self)
            : nil
        return ParsedValidity(
            notBefore: nbStr,
            notAfter: naStr,
            notBeforeDate: nbStr.flatMap { parseASN1Time($0, tag: kids[0].tag) },
            notAfterDate: naStr.flatMap { parseASN1Time($0, tag: kids[1].tag) }
        )
    }

    static func parseASN1Time(_ raw: String, tag: UInt8) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix("Z") else { return nil }
        var core = String(trimmed.dropLast())
        if let dot = core.firstIndex(of: ".") {
            core = String(core[..<dot])
        }
        let digits = Array(core.utf8)
        guard digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }

        func twoDigits(_ offset: Int) -> Int {
            Int(digits[offset] - 0x30) * 10 + Int(digits[offset + 1] - 0x30)
        }

        let year: Int
        let restOffset: Int
        if tag == 0x17 {
            guard digits.count == 10 || digits.count == 12 else { return nil }
            let yy = twoDigits(0)
            year = yy >= 50 ? (1900 + yy) : (2000 + yy)
            restOffset = 2
        } else if tag == 0x18 {
            guard digits.count == 12 || digits.count == 14 else { return nil }
            year = twoDigits(0) * 100 + twoDigits(2)
            restOffset = 4
        } else {
            return nil
        }

        let month = twoDigits(restOffset)
        let day = twoDigits(restOffset + 2)
        let hour = twoDigits(restOffset + 4)
        let minute = twoDigits(restOffset + 6)
        let second = (digits.count >= restOffset + 10) ? twoDigits(restOffset + 8) : 0
        return utcDateFromCivil(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
    }

    package static func parseISO8601Timestamp(_ raw: String) -> Date? {
        let str = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(str.utf8)
        guard bytes.count >= 19,
              bytes[4] == 0x2D, bytes[7] == 0x2D,
              bytes[10] == 0x54 || bytes[10] == 0x74 || bytes[10] == 0x20,
              bytes[13] == 0x3A, bytes[16] == 0x3A else {
            return nil
        }
        func parseNum(_ start: Int, _ len: Int) -> Int? {
            var acc = 0
            for idx in start ..< (start + len) {
                guard bytes[idx] >= 0x30 && bytes[idx] <= 0x39 else { return nil }
                acc = acc * 10 + Int(bytes[idx] - 0x30)
            }
            return acc
        }
        guard let year = parseNum(0, 4),
              let month = parseNum(5, 2),
              let day = parseNum(8, 2),
              let hour = parseNum(11, 2),
              let minute = parseNum(14, 2),
              let second = parseNum(17, 2) else {
            return nil
        }
        var cursor = 19
        if cursor < bytes.count && bytes[cursor] == 0x2E {
            cursor += 1
            while cursor < bytes.count && bytes[cursor] >= 0x30 && bytes[cursor] <= 0x39 {
                cursor += 1
            }
        }
        var tzOffsetSeconds = 0
        if cursor < bytes.count {
            if bytes[cursor] == 0x5A || bytes[cursor] == 0x7A {
                guard cursor + 1 == bytes.count else { return nil }
            } else if (bytes[cursor] == 0x2B || bytes[cursor] == 0x2D) && cursor + 6 == bytes.count && bytes[cursor + 3] == 0x3A {
                let sign = bytes[cursor] == 0x2D ? -1 : 1
                guard let tzH = parseNum(cursor + 1, 2),
                      let tzM = parseNum(cursor + 4, 2),
                      tzH <= 23, tzM <= 59 else { return nil }
                tzOffsetSeconds = sign * (tzH * 3_600 + tzM * 60)
            } else {
                return nil
            }
        }
        guard let base = utcDateFromCivil(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        ) else {
            return nil
        }
        return base.addingTimeInterval(TimeInterval(-tzOffsetSeconds))
    }

    private static func utcDateFromCivil(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int
    ) -> Date? {
        guard (1 ... 12).contains(month),
              (1 ... 31).contains(day),
              (0 ... 23).contains(hour),
              (0 ... 59).contains(minute),
              (0 ... 60).contains(second) else {
            return nil
        }
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let epochSeconds = Double(days) * 86_400.0 + Double(hour * 3_600 + minute * 60 + min(second, 59))
        return Date(timeIntervalSince1970: epochSeconds)
    }

    package static func extractKeyValuePublicKey(from keyInfo: SwiftOfficeCore.XMLElement) -> X509PublicKey? {
        guard let kv = keyInfo.firstChild(localName: "KeyValue") else { return nil }
        if let rsaKV = kv.firstChild(localName: "RSAKeyValue"),
           let modB64 = rsaKV.firstChild(localName: "Modulus")?.textContent,
           let expB64 = rsaKV.firstChild(localName: "Exponent")?.textContent,
           let modData = Data(base64Encoded: modB64.filter { !$0.isWhitespace }),
           let expData = Data(base64Encoded: expB64.filter { !$0.isWhitespace }) {
            let mod = Array(modData.drop { $0 == 0 })
            let exp = Array(expData.drop { $0 == 0 })
            guard !mod.isEmpty, !exp.isEmpty else { return nil }
            return .rsa(modulus: mod, exponent: exp)
        }
        if let ecKV = kv.firstChild(localName: "ECKeyValue"),
           let pubB64 = ecKV.firstChild(localName: "PublicKey")?.textContent,
           let pubData = Data(base64Encoded: pubB64.filter { !$0.isWhitespace }) {
            let uri = ecKV.firstChild(localName: "NamedCurve")?.attribute(localName: "URI")?.lowercased() ?? ""
            if uri.contains("1.2.840.10045.3.1.7") || pubData.count == 65 {
                return parseECPoint(Array(pubData), coordLen: 32, isP256: true)
            }
            if uri.contains("1.3.132.0.34") || pubData.count == 97 {
                return parseECPoint(Array(pubData), coordLen: 48, isP256: false)
            }
        }
        return nil
    }
}
