import Foundation
import SwiftOfficeCore

private typealias XMLElement = SwiftOfficeCore.XMLElement

/// Structural and security summary of a package, inspected without constructing a full document model or executing code.
public struct PackageInspectionReport: Sendable, Hashable, Codable {
    /// Type of a file, named like its extension.
    public enum DetectedFormat: String, Sendable, Codable, CaseIterable {
        case docx, dotx, docm, dotm, xlsx, xltx, xlsm, xltm, pptx, potx, ppsx, pptm, potm, ppsm
        /// `cfb` is an old container with unknown content.
        case odt, ods, odp, xlsb, doc, xls, ppt, cfb
        /// An Office file with a password. Its type is unknown until it is decrypted.
        case encryptedOOXML = "encrypted-ooxml"
    }

    /// Whether the file is a container of the old kind: `.doc`, `.xls`, `.ppt`, or a newer file with a password.
    public let isCFBContainer: Bool
    /// Whether the file is an Office file with a password. Its content was not inspected then.
    public let isEncryptedOOXML: Bool
    /// Whether the original file was password-protected, even if inspection succeeded with a password.
    public internal(set) var isPasswordProtected: Bool
    public var isEncrypted: Bool { isPasswordProtected }
    public let partCount: Int
    /// Paths of the parts inside the file.
    public let parts: [String]
    /// Addresses outside the file to which it refers, such as links. Only for Office Open XML files.
    public let externalTargets: [String]
    public internal(set) var hasVBAMacros: Bool
    public let hasActiveXOrOLE: Bool
    /// Whether the file has data that another program stored in it.
    public let hasCustomXML: Bool
    public let digitalSignatureParts: [String]
    /// Number of signed items, mostly parts, that did not change.
    public let verifiedSignatureDigests: Int
    /// Number of signed items, mostly parts, that changed or are missing.
    public let failedSignatureDigests: Int
    /// `nil` when the type is not known.
    public let detectedFormat: DetectedFormat?
    /// Encryption details, when available for the inspected container.
    public internal(set) var encryptionMetadata: EncryptionMetadata?
    /// Signatures that match their parts, cover every content part and relationship, use no SHA-1, and carry a
    /// certificate chain that is consistent and in date. SwiftOffice does not decide whether the signer is trusted.
    public let verifiedSignatures: Int
    /// Signatures that miss at least one of those conditions; `signatureDetails` says which.
    public let failedSignatures: Int
    /// Names of the signers of all verified signatures.
    public let signerSubjects: [String]
    /// One entry per signature part, in inspection order. Absent from JSON written by older
    /// versions, in which case it decodes as empty.
    public let signatureDetails: [SignatureInspectionDetail]

    init(
        isCFBContainer: Bool,
        isEncryptedOOXML: Bool,
        isPasswordProtected: Bool = false,
        partCount: Int,
        parts: [String],
        externalTargets: [String],
        hasVBAMacros: Bool,
        hasActiveXOrOLE: Bool,
        hasCustomXML: Bool,
        digitalSignatureParts: [String],
        verifiedSignatureDigests: Int,
        failedSignatureDigests: Int,
        detectedFormat: DetectedFormat? = nil,
        encryptionMetadata: EncryptionMetadata? = nil,
        verifiedSignatures: Int = 0,
        failedSignatures: Int = 0,
        signerSubjects: [String] = [],
        signatureDetails: [SignatureInspectionDetail] = []
    ) {
        self.isCFBContainer = isCFBContainer
        self.isEncryptedOOXML = isEncryptedOOXML
        self.isPasswordProtected = isPasswordProtected || isEncryptedOOXML || encryptionMetadata != nil
        self.partCount = partCount
        self.parts = parts
        self.externalTargets = externalTargets
        self.hasVBAMacros = hasVBAMacros
        self.hasActiveXOrOLE = hasActiveXOrOLE
        self.hasCustomXML = hasCustomXML
        self.digitalSignatureParts = digitalSignatureParts
        self.verifiedSignatureDigests = verifiedSignatureDigests
        self.failedSignatureDigests = failedSignatureDigests
        self.detectedFormat = detectedFormat
        self.encryptionMetadata = encryptionMetadata
        self.verifiedSignatures = verifiedSignatures
        self.failedSignatures = failedSignatures
        self.signerSubjects = signerSubjects
        self.signatureDetails = signatureDetails
    }

    private enum CodingKeys: String, CodingKey {
        case isCFBContainer, isEncryptedOOXML, isPasswordProtected, partCount, parts, externalTargets, hasVBAMacros
        case hasActiveXOrOLE, hasCustomXML, digitalSignatureParts, verifiedSignatureDigests
        case failedSignatureDigests, detectedFormat, encryptionMetadata, verifiedSignatures
        case failedSignatures, signerSubjects, signatureDetails
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isCFBContainer = try container.decode(Bool.self, forKey: .isCFBContainer)
        isEncryptedOOXML = try container.decode(Bool.self, forKey: .isEncryptedOOXML)
        partCount = try container.decode(Int.self, forKey: .partCount)
        parts = try container.decode([String].self, forKey: .parts)
        externalTargets = try container.decode([String].self, forKey: .externalTargets)
        hasVBAMacros = try container.decode(Bool.self, forKey: .hasVBAMacros)
        hasActiveXOrOLE = try container.decode(Bool.self, forKey: .hasActiveXOrOLE)
        hasCustomXML = try container.decode(Bool.self, forKey: .hasCustomXML)
        digitalSignatureParts = try container.decode([String].self, forKey: .digitalSignatureParts)
        verifiedSignatureDigests = try container.decode(Int.self, forKey: .verifiedSignatureDigests)
        failedSignatureDigests = try container.decode(Int.self, forKey: .failedSignatureDigests)
        detectedFormat = try container.decodeIfPresent(DetectedFormat.self, forKey: .detectedFormat)
        encryptionMetadata = try container.decodeIfPresent(EncryptionMetadata.self, forKey: .encryptionMetadata)
        isPasswordProtected = try container.decodeIfPresent(Bool.self, forKey: .isPasswordProtected)
            ?? (isEncryptedOOXML || encryptionMetadata != nil)
        verifiedSignatures = try container.decode(Int.self, forKey: .verifiedSignatures)
        failedSignatures = try container.decode(Int.self, forKey: .failedSignatures)
        signerSubjects = try container.decode([String].self, forKey: .signerSubjects)
        signatureDetails = try container.decodeIfPresent([SignatureInspectionDetail].self, forKey: .signatureDetails) ?? []
    }
}

/// Per-signature verification provenance. Each property answers one question; no single one means "valid":
/// `isDigestVerified` and `isSignatureVerified` say that the signature matches the parts it lists,
/// and `coversAllContentParts` says that it lists everything. Whether to trust the signer is for you to decide.
///
/// Certificate checks (issuer signatures along the chain, validity windows, BasicConstraints) run only
/// over the X.509 certificates embedded in the signature part. No operating-system or organizational
/// root-CA trust store, CRL, or OCSP lookup is consulted, so `isChainVerifiedWithinPackage == true` means
/// the chain is internally consistent and ends at a self-signed certificate the package itself supplies,
/// not that any relying party trusts that root. Key usage, extended key usage, path length and name constraints are not evaluated either.
public struct SignatureInspectionDetail: Sendable, Hashable, Codable {
    /// Where the time comes from at which the certificates were checked.
    public enum TimeSource: String, Sendable, Codable {
        /// The signature and reference digests authenticate the timestamp.
        case signatureProperty
        /// A timestamp was supplied but could not be authenticated, so the current time was used.
        case unverifiedSignatureProperty
        /// The signature has no readable time, so the current time was used.
        case currentClock
    }

    public var partPath: String
    /// Common name (or organization) of the signing certificate, or of the first readable embedded certificate when
    /// the signer cannot be told. `nil` when the signed XAdES property names a certificate that is not embedded.
    public var signerSubject: String?
    /// Name of the authority that issued the certificate.
    public var issuerSubject: String?
    public var isSelfSigned: Bool
    /// Every `Reference` (including `Manifest` references) matched its `DigestValue`.
    public var isDigestVerified: Bool
    /// `SignatureValue` verifies over the canonical `SignedInfo` with the signing certificate's key, and that
    /// certificate is the one named by the signed XAdES `SigningCertificate` property when there is one.
    public var isSignatureVerified: Bool
    /// The verified references include every content part, with its content type, and every relationship.
    /// Document properties and the thumbnail do not count, because Office does not sign them.
    public var coversAllContentParts: Bool
    /// Content parts and relationships (`/word/_rels/document.xml.rels#rId3`) that the signature does not protect.
    public var uncoveredParts: [String]
    /// The signature, one of its digests, or an issued certificate relies on SHA-1.
    public var usesWeakAlgorithms: Bool
    /// The certificates in the file belong together and were valid at the time that `timeSource` names. It does not
    /// mean that the last one is trusted.
    public var isChainVerifiedWithinPackage: Bool
    /// Authenticated signing time (W3C-DTF), or `nil` when `timeSource` is not `.signatureProperty`.
    public var signingTime: Date?
    public var timeSource: TimeSource

    init(
        partPath: String,
        signerSubject: String? = nil,
        issuerSubject: String? = nil,
        isSelfSigned: Bool = false,
        isDigestVerified: Bool = false,
        isSignatureVerified: Bool = false,
        isChainVerifiedWithinPackage: Bool = false,
        signingTime: Date? = nil,
        timeSource: TimeSource = .currentClock,
        coversAllContentParts: Bool = false,
        uncoveredParts: [String] = [],
        usesWeakAlgorithms: Bool = false
    ) {
        self.partPath = partPath
        self.signerSubject = signerSubject
        self.issuerSubject = issuerSubject
        self.isSelfSigned = isSelfSigned
        self.isDigestVerified = isDigestVerified
        self.isSignatureVerified = isSignatureVerified
        self.isChainVerifiedWithinPackage = isChainVerifiedWithinPackage
        self.signingTime = signingTime
        self.timeSource = timeSource
        self.coversAllContentParts = coversAllContentParts
        self.uncoveredParts = uncoveredParts
        self.usesWeakAlgorithms = usesWeakAlgorithms
    }

    /// JSON from older versions has no coverage fields; it decodes as "not covered".
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        partPath = try container.decode(String.self, forKey: .partPath)
        signerSubject = try container.decodeIfPresent(String.self, forKey: .signerSubject)
        issuerSubject = try container.decodeIfPresent(String.self, forKey: .issuerSubject)
        isSelfSigned = try container.decode(Bool.self, forKey: .isSelfSigned)
        isDigestVerified = try container.decode(Bool.self, forKey: .isDigestVerified)
        isSignatureVerified = try container.decode(Bool.self, forKey: .isSignatureVerified)
        isChainVerifiedWithinPackage = try container.decode(Bool.self, forKey: .isChainVerifiedWithinPackage)
        signingTime = try container.decodeIfPresent(Date.self, forKey: .signingTime)
        timeSource = try container.decode(TimeSource.self, forKey: .timeSource)
        coversAllContentParts = try container.decodeIfPresent(Bool.self, forKey: .coversAllContentParts) ?? false
        uncoveredParts = try container.decodeIfPresent([String].self, forKey: .uncoveredParts) ?? []
        usesWeakAlgorithms = try container.decodeIfPresent(Bool.self, forKey: .usesWeakAlgorithms) ?? false
    }
}

// MARK: - Inspection of Packages and Signatures

enum PackageInspector {
    static func inspect(data: Data, limits: SecurityLimits, password: String? = nil) throws(OfficeError) -> PackageInspectionReport {
        if CFBContainer.hasCFBSignature(data) {
            return try inspectCFBContainer(data: data, limits: limits)
        }
        let archive = try ZIPArchive(data: data, limits: limits)
        let odf = try OpenDocumentCodec(archive: archive, limits: limits, password: password)
        if let odfFormat = odf.format {
            let entryPaths = archive.entries.map(\.path).sorted()
            return PackageInspectionReport(
                isCFBContainer: false,
                isEncryptedOOXML: false,
                isPasswordProtected: odf.isEncrypted,
                partCount: entryPaths.count,
                parts: entryPaths,
                externalTargets: [],
                hasVBAMacros: odf.containsMacros,
                hasActiveXOrOLE: entryPaths.contains { $0.lowercased().hasPrefix("object ") },
                hasCustomXML: false,
                digitalSignatureParts: entryPaths.filter { $0.lowercased().contains("documentsignatures") },
                verifiedSignatureDigests: 0,
                failedSignatureDigests: 0,
                detectedFormat: .init(rawValue: odfFormat.rawValue),
                encryptionMetadata: odf.encryptionMetadata
            )
        }
        let package = try OPCPackage(archive: archive, limits: limits)
        let parts = package.partPaths.sorted()
        let detectedFmt: PackageInspectionReport.DetectedFormat? = if package.hasPart("/xl/workbook.bin") {
            .xlsb
        } else {
            (try? package.officeVariant()).flatMap { .init(rawValue: $0.rawValue) }
        }
        let sigParts = SignatureParts(package).paths(in: package)
        let outcome = try verifySignatures(sigParts, in: package, rawArchive: archive, limits: limits)
        let hasVBA = package.containsMacroPayloadPartsOrRelationships()
            || parts.contains { hasMacroIndicator($0, in: package) }
        return PackageInspectionReport(
            isCFBContainer: false,
            isEncryptedOOXML: false,
            partCount: parts.count,
            parts: parts,
            externalTargets: collectExternalTargets(from: package, parts: parts),
            hasVBAMacros: hasVBA,
            hasActiveXOrOLE: parts.contains { hasActiveXOrOLEIndicator($0, in: package) },
            hasCustomXML: parts.contains { hasCustomXMLIndicator($0, in: package) },
            digitalSignatureParts: sigParts,
            verifiedSignatureDigests: outcome.verifiedDigests,
            failedSignatureDigests: outcome.failedDigests,
            detectedFormat: detectedFmt,
            encryptionMetadata: nil,
            verifiedSignatures: outcome.verifiedSignatures,
            failedSignatures: outcome.failedSignatures,
            signerSubjects: outcome.signerSubjects,
            signatureDetails: outcome.details
        )
    }

    // MARK: - OLE2 / CFB Inspection

    private static func inspectCFBContainer(
        data: Data,
        limits: SecurityLimits
    ) throws(OfficeError) -> PackageInspectionReport {
        let isEncryptedOOXML = OOXMLCrypto.isEncryptedOOXML(data, limits: limits)
        let encMeta = isEncryptedOOXML ? (try? OOXMLCrypto.inspect(data, limits: limits)) : nil
        let cfb = try CFBContainer(data: data, limits: limits)
        let streams = cfb.allStreamPaths.sorted()
        let rootLower = Set(cfb.rootEntryNames.map { $0.lowercased() })

        let detectedFormat: PackageInspectionReport.DetectedFormat
        if isEncryptedOOXML {
            detectedFormat = .encryptedOOXML
        } else if rootLower.contains("workbook") || rootLower.contains("book") {
            detectedFormat = .xls
        } else if rootLower.contains("worddocument") {
            detectedFormat = .doc
        } else if rootLower.contains("powerpoint document") {
            detectedFormat = .ppt
        } else {
            detectedFormat = .cfb
        }

        let hasVBA = OfficeDocument.cfbHasVBAMacros(cfb, rootLower: rootLower)
        let hasOLE = rootLower.contains("objectpool")
            || rootLower.contains("mbd")
            || streams.contains { path in
                let lower = path.lowercased()
                return lower.contains("ole10native")
                    || lower.contains("\u{0001}ole")
                    || lower.hasPrefix("objectpool/")
                    || lower.hasPrefix("mbd/")
            }

        let sigStreams = streams.filter { path in
            let lower = path.lowercased()
            return lower.contains("digitalsignature") || lower.contains("_xmlsignatures")
        }

        return PackageInspectionReport(
            isCFBContainer: true,
            isEncryptedOOXML: isEncryptedOOXML,
            partCount: streams.count,
            parts: streams,
            externalTargets: [],
            hasVBAMacros: hasVBA,
            hasActiveXOrOLE: hasOLE,
            hasCustomXML: false,
            digitalSignatureParts: sigStreams,
            verifiedSignatureDigests: 0,
            failedSignatureDigests: 0,
            detectedFormat: detectedFormat,
            encryptionMetadata: encMeta
        )
    }

    // MARK: - OPC Indicator Classification

    private static func trimSlash(_ path: String) -> String {
        path.hasPrefix("/") ? String(path.dropFirst()) : path
    }

    private static func hasMacroIndicator(_ part: String, in package: OPCPackage) -> Bool {
        let lower = trimSlash(part).lowercased()
        let ctype = package.contentType(forPart: part)?.lowercased() ?? ""
        return lower.contains("vbaproject") || lower.contains("macrosheets/") || ctype.contains("vbaproject")
    }

    private static func hasActiveXOrOLEIndicator(_ part: String, in package: OPCPackage) -> Bool {
        let lower = trimSlash(part).lowercased()
        let ctype = package.contentType(forPart: part)?.lowercased() ?? ""
        return lower.contains("activex/") || lower.contains("embeddings/")
            || lower.contains("oleobject") || ctype.contains("activex") || ctype.contains("oleobject")
    }

    private static func hasCustomXMLIndicator(_ part: String, in package: OPCPackage) -> Bool {
        let lower = trimSlash(part).lowercased()
        let ctype = package.contentType(forPart: part)?.lowercased() ?? ""
        return lower.hasPrefix("customxml/") || lower.contains("/customxml/") || ctype.contains("customxml")
    }

    private static func collectExternalTargets(from package: OPCPackage, parts: [String]) -> [String] {
        var targets = Set<String>()
        for rel in package.relationships(for: "/") where rel.isExternal { targets.insert(rel.target) }
        for part in parts {
            for rel in package.relationships(for: part) where rel.isExternal { targets.insert(rel.target) }
        }
        return targets.sorted()
    }
}

// MARK: - Cryptographic XML-DSig Verification

extension PackageInspector {
    private struct SignatureVerificationOutcome {
        var verifiedDigests = 0
        var failedDigests = 0
        var verifiedSignatures = 0
        var failedSignatures = 0
        var signerSubjects: [String] = []
        var details: [SignatureInspectionDetail] = []
    }

    static let sha1DigestURI = "http://www.w3.org/2000/09/xmldsig#sha1"

    private struct IndexedObject {
        var element: XMLElement
        var scope: NamespaceScope
    }

    /// Declarations of one element and what surrounds it. Copying whole tables for every `Id` would take gigabytes.
    private final class NamespaceScope {
        private let outer: NamespaceScope?
        private let own: [String: String]

        init(_ own: [String: String], in outer: NamespaceScope? = nil) {
            self.own = own
            self.outer = outer
        }

        var bindings: [String: String] { (outer?.bindings ?? [:]).merging(own) { $1 } }
    }

    /// What all signatures of a file may cost together. They can name the same part, object or certificate any number
    /// of times. The caps are far above what Office writes.
    private struct SignatureWork {
        static let maxSignatures = 64
        static let maxCertificates = 16
        static let maxCertificateSize = 65_536
        static let maxTransforms = 4
        static let maxManifestDepth = 8
        /// Parsing and writing XML takes much longer than hashing it.
        static let canonicalizationCost: Int64 = 32

        /// Relationship parts are only known to the archive.
        let entries: [String: ZIPEntry]
        /// 64 bits also where `Int` has 32.
        private var remaining: Int64

        init(archive: ZIPArchive?, limits: SecurityLimits) {
            entries = Dictionary((archive?.entries ?? []).map { (Self.key($0.path), $0) }) { first, _ in first }
            // Each signature of a file hashes all of it once.
            let (total, isHuge) = Int64(limits.maxTotalUncompressedSize).multipliedReportingOverflow(by: 4)
            remaining = isHuge ? Int64.max : total
        }

        static func key(_ path: String) -> String { OPCPackage.canonicalKey(OPCPackage.normalizePartPath(path)) }

        mutating func spend(_ size: Int, cost: Int64 = 1) throws(OfficeError) {
            remaining -= Int64(size) * cost
            guard remaining >= 0 else {
                throw .limitExceeded("Checking the signatures takes more work than maxTotalUncompressedSize allows")
            }
        }
    }

    private static func verifySignatures(
        _ sigParts: [String],
        in package: OPCPackage,
        rawArchive: ZIPArchive?,
        limits: SecurityLimits
    ) throws(OfficeError) -> SignatureVerificationOutcome {
        var outcome = SignatureVerificationOutcome()
        guard !sigParts.isEmpty else { return outcome }
        guard sigParts.count <= SignatureWork.maxSignatures else {
            throw .limitExceeded("The file has more than \(SignatureWork.maxSignatures) signatures")
        }
        var work = SignatureWork(archive: rawArchive, limits: limits)
        for sigPart in sigParts {
            var detail = SignatureInspectionDetail(partPath: sigPart)
            guard let sigData = try loadPart(sigPart, from: package, work: work, limits: limits),
                  let sigRoot = try? XMLCanonicalizer.parseForCanonicalization(sigData, limits: limits) else {
                outcome.failedSignatures += 1
                outcome.failedDigests += 1
                outcome.details.append(detail)
                continue
            }
            try verifySingleSignatureDocument(
                root: sigRoot,
                in: package,
                work: &work,
                limits: limits,
                detail: &detail,
                outcome: &outcome
            )
            outcome.details.append(detail)
        }
        return outcome
    }

    private static func verifySingleSignatureDocument(
        root: XMLElement,
        in package: OPCPackage,
        work: inout SignatureWork,
        limits: SecurityLimits,
        detail: inout SignatureInspectionDetail,
        outcome: inout SignatureVerificationOutcome
    ) throws(OfficeError) {
        let sigElement = root
        guard root.localName == "Signature", XMLCanonicalizer.validSignatureNamespaces(root),
              root.children(localName: "SignedInfo").count == 1,
              root.children(localName: "SignatureValue").count <= 1,
              root.children(localName: "KeyInfo").count <= 1 else {
            outcome.failedSignatures += 1
            outcome.failedDigests += 1
            return
        }
        var sigNS: [String: String] = [:]
        XMLCanonicalizer.collectNamespaceBindings(on: sigElement, into: &sigNS)

        var objectsByID: [String: IndexedObject] = [:]
        var hasDuplicateID = false
        indexElementsWithID(in: sigElement, scope: NamespaceScope(sigNS), into: &objectsByID, hasDuplicateID: &hasDuplicateID)
        if hasDuplicateID {
            outcome.failedSignatures += 1
            outcome.failedDigests += 1
            return
        }

        guard let signedInfo = sigElement.firstChild(localName: "SignedInfo") else {
            outcome.failedSignatures += 1
            outcome.failedDigests += 1
            return
        }

        let directRefs = signedInfo.children(localName: "Reference")
        var localVerified = 0
        var localFailed = 0
        var coverage = SignatureCoverage()
        var visitedFragments = Set<String>()
        var authenticatedObjects: [XMLElement] = []

        if directRefs.isEmpty {
            localFailed += 1
        } else {
            for ref in directRefs {
                try evaluateReference(
                    ref,
                    objectsByID: objectsByID,
                    in: package,
                    work: &work,
                    limits: limits,
                    visitedFragments: &visitedFragments,
                    coverage: &coverage,
                    authenticatedObjects: &authenticatedObjects,
                    verifiedCount: &localVerified,
                    failedCount: &localFailed
                )
            }
        }
        outcome.verifiedDigests += localVerified
        outcome.failedDigests += localFailed
        detail.isDigestVerified = localFailed == 0 && localVerified > 0

        detail.uncoveredParts = coverage.uncoveredContent(in: package)
        detail.coversAllContentParts = detail.uncoveredParts.isEmpty
        detail.usesWeakAlgorithms = coverage.usesWeakDigest
        verifyCryptographicSignature(
            sigElement: sigElement,
            signedInfo: signedInfo,
            sigNS: sigNS,
            authenticatedObjects: authenticatedObjects,
            detail: &detail,
            outcome: &outcome
        )
    }

    private static func verifyCryptographicSignature(
        sigElement: XMLElement,
        signedInfo: XMLElement,
        sigNS: [String: String],
        authenticatedObjects: [XMLElement],
        detail: inout SignatureInspectionDetail,
        outcome: inout SignatureVerificationOutcome
    ) {
        let sigMethodElem = signedInfo.firstChild(localName: "SignatureMethod")
        let sigValElem = sigElement.firstChild(localName: "SignatureValue")
        let certificates = evaluateCertificates(
            from: sigElement,
            authenticatedObjects: authenticatedObjects,
            allowClaimedSigningTime: detail.isDigestVerified
        )
        certificates.record(into: &detail, isAuthenticated: false)
        let c14nElem = signedInfo.firstChild(localName: "CanonicalizationMethod")
        guard signedInfo.children(localName: "SignatureMethod").count == 1,
              signedInfo.children(localName: "CanonicalizationMethod").count == 1,
              let c14nAlg = c14nElem?[attribute: "Algorithm"],
              let isExclusive = XMLCanonicalizer.supportedExclusiveFlag(for: c14nAlg),
              let sigAlgorithmURI = sigMethodElem?.attribute(localName: "Algorithm"),
              let sigText = sigValElem?.textContent,
              let sigValueData = Data(
                  base64Encoded: sigText.filter { !$0.isWhitespace }
              ),
              let cert = certificates.signer else {
            if certificates.signingTime != nil {
                let clockCertificates = evaluateCertificates(
                    from: sigElement,
                    authenticatedObjects: authenticatedObjects,
                    allowClaimedSigningTime: false
                )
                detail.isChainVerifiedWithinPackage = clockCertificates.isChainVerified
            }
            outcome.failedSignatures += 1
            return
        }

        let incPrefixes = extractInclusivePrefixes(from: c14nElem)
        let canonicalSignedInfo = XMLCanonicalizer.canonicalize(
            signedInfo,
            inheritedNamespaces: sigNS,
            exclusive: isExclusive,
            inclusivePrefixes: incPrefixes
        )
        let cryptoValid = XMLDSigCryptoVerifier.verify(
            signedBytes: canonicalSignedInfo,
            signatureBytes: Array(sigValueData),
            algorithmURI: sigAlgorithmURI,
            publicKey: cert.publicKey
        )
        detail.isSignatureVerified = cryptoValid
        let scheme = XMLDSigCryptoVerifier.SignatureScheme(algorithmURI: sigAlgorithmURI)
        if scheme?.hashAlgorithm == .sha1 || certificates.usesWeakAlgorithms { detail.usesWeakAlgorithms = true }
        let timeAuthenticated = cryptoValid && detail.isDigestVerified
        certificates.record(into: &detail, isAuthenticated: timeAuthenticated)
        if !timeAuthenticated && certificates.signingTime != nil {
            let clockCertificates = evaluateCertificates(
                from: sigElement,
                authenticatedObjects: authenticatedObjects,
                allowClaimedSigningTime: false
            )
            detail.isChainVerifiedWithinPackage = clockCertificates.isChainVerified
        }

        if cryptoValid && detail.isDigestVerified && detail.coversAllContentParts
            && detail.isChainVerifiedWithinPackage && !detail.usesWeakAlgorithms {
            outcome.verifiedSignatures += 1
            if let cn = cert.subjectCommonName, !outcome.signerSubjects.contains(cn) {
                outcome.signerSubjects.append(cn)
            }
        } else {
            outcome.failedSignatures += 1
        }
    }

    private static func evaluateReference(
        _ ref: XMLElement,
        objectsByID: [String: IndexedObject],
        in package: OPCPackage,
        work: inout SignatureWork,
        limits: SecurityLimits,
        visitedFragments: inout Set<String>,
        coverage: inout SignatureCoverage,
        authenticatedObjects: inout [XMLElement],
        verifiedCount: inout Int,
        failedCount: inout Int,
        manifestDepth: Int = 0
    ) throws(OfficeError) {
        guard ref.children(localName: "Transforms").count <= 1,
              ref.children(localName: "DigestMethod").count == 1, ref.children(localName: "DigestValue").count == 1,
              let uri = ref[attribute: "URI"], !uri.isEmpty,
              let digestMethod = ref.firstChild(localName: "DigestMethod")?.attribute(localName: "Algorithm"),
              let digestText = ref.firstChild(localName: "DigestValue")?.textContent,
              let expectedData = Data(
                  base64Encoded: digestText.filter { !$0.isWhitespace }
              ) else {
            failedCount += 1
            return
        }
        let expectedBytes = Array(expectedData)
        if digestMethod.trimmingCharacters(in: .whitespacesAndNewlines) == sha1DigestURI { coverage.usesWeakDigest = true }

        if uri.hasPrefix("#") {
            let fragment = String(uri.dropFirst())
            guard manifestDepth < SignatureWork.maxManifestDepth,
                  visitedFragments.insert(fragment).inserted,
                  let targetObj = objectsByID[fragment],
                  let transformed = try transform(
                      .fragment(targetObj), using: ref.firstChild(localName: "Transforms"), work: &work, limits: limits
                  ) else {
                failedCount += 1
                return
            }
            guard computeDigest(transformed, algorithm: digestMethod) == expectedBytes else {
                failedCount += 1
                return
            }
            verifiedCount += 1
            authenticatedObjects.append(targetObj.element)

            var manifestRefs: [XMLElement] = []
            collectManifestReferences(in: targetObj.element, into: &manifestRefs)
            for mRef in manifestRefs {
                try evaluateReference(
                    mRef,
                    objectsByID: objectsByID,
                    in: package,
                    work: &work,
                    limits: limits,
                    visitedFragments: &visitedFragments,
                    coverage: &coverage,
                    authenticatedObjects: &authenticatedObjects,
                    verifiedCount: &verifiedCount,
                    failedCount: &failedCount,
                    manifestDepth: manifestDepth + 1
                )
            }
            return
        }

        let transforms = ref.firstChild(localName: "Transforms")
        if let verifiedPart = try verifyPackagePartReference(
            uri: uri,
            transformsElem: transforms,
            digestAlgorithm: digestMethod,
            expectedDigest: expectedBytes,
            in: package,
            work: &work,
            limits: limits
        ) {
            coverage.add(verifiedPart.path, transforms: transforms, namesContentType: verifiedPart.namesContentType)
            verifiedCount += 1
        } else {
            failedCount += 1
        }
    }

    private enum ReferenceInput {
        case fragment(IndexedObject)
        case part(Data, relationships: Bool)
    }

    private static func transform(
        _ input: ReferenceInput, using list: XMLElement?, work: inout SignatureWork, limits: SecurityLimits
    ) throws(OfficeError) -> Data? {
        let transforms = list?.elementChildren.filter { $0.name != "?" } ?? []
        guard transforms.count <= SignatureWork.maxTransforms,
              list == nil || !transforms.isEmpty, transforms.allSatisfy({ $0.localName == "Transform" }) else { return nil }
        var payload: Data?
        if case .part(let data, _) = input { payload = data }
        for (index, tr) in transforms.enumerated() {
            let algorithm = tr[attribute: "Algorithm"] ?? ""
            if let payload { try work.spend(payload.count, cost: SignatureWork.canonicalizationCost) }
            if algorithm == XMLCanonicalizer.relationshipTransformURI {
                let allowed = ["RelationshipReference", "RelationshipsGroupReference", "?"]
                guard index == 0, case .part(let data, true) = input,
                      tr.elementChildren.allSatisfy({ allowed.contains($0.localName) }) else { return nil }
                payload = try? XMLCanonicalizer.applyRelationshipTransform(relsData: data, transformElement: tr, limits: limits)
            } else if let exclusive = XMLCanonicalizer.supportedExclusiveFlag(for: algorithm) {
                let parameters = tr.elementChildren.filter { $0.name != "?" }
                guard parameters.isEmpty || exclusive && parameters.count == 1 && parameters[0].localName == "InclusiveNamespaces"
                else { return nil }
                let prefixes = exclusive ? extractInclusivePrefixes(from: tr) : []
                if let data = payload {
                    payload = try? XMLCanonicalizer.canonicalizeDocument(
                        data, exclusive: exclusive, inclusivePrefixes: prefixes, limits: limits
                    )
                } else if case .fragment(let target) = input {
                    let bytes = XMLCanonicalizer.canonicalize(
                        target.element, inheritedNamespaces: target.scope.bindings, exclusive: exclusive, inclusivePrefixes: prefixes
                    )
                    try work.spend(bytes.count, cost: SignatureWork.canonicalizationCost)
                    payload = bytes
                }
            } else { return nil }
            guard payload != nil else { return nil }
        }
        if payload == nil, case .fragment(let target) = input {
            let bytes = XMLCanonicalizer.canonicalize(target.element, inheritedNamespaces: target.scope.bindings)
            try work.spend(bytes.count, cost: SignatureWork.canonicalizationCost)
            return bytes
        }
        return payload
    }

    private static func verifyPackagePartReference(
        uri: String,
        transformsElem: XMLElement?,
        digestAlgorithm: String,
        expectedDigest: [UInt8],
        in package: OPCPackage,
        work: inout SignatureWork,
        limits: SecurityLimits
    ) throws(OfficeError) -> (path: String, namesContentType: Bool)? {
        let splitURI = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(splitURI[0])
        let decodedPath = rawPath.removingPercentEncoding ?? rawPath
        let normPath = OPCPackage.normalizePartPath(decodedPath)

        let isRelsPart = OPCPackage.sourcePartForRelsEntryPath(normPath) != nil
        let namedType = splitURI.count == 2 ? parseContentTypeQuery(String(splitURI[1])) : nil
        if splitURI.count == 2 && namedType == nil { return nil }
        if let expectedCT = namedType {
            let actualCT = package.contentType(forPart: normPath)
            guard let actualCT, actualCT.caseInsensitiveCompare(expectedCT) == .orderedSame else {
                return nil
            }
        }

        guard let payload = try loadPart(
            decodedPath,
            from: package,
            work: work,
            limits: limits
        ) else {
            return nil
        }

        try work.spend(payload.count)
        guard let bytes = try transform(
            .part(payload, relationships: isRelsPart), using: transformsElem, work: &work, limits: limits
        ), computeDigest(bytes, algorithm: digestAlgorithm) == expectedDigest else { return nil }
        return (normPath, namedType != nil)
    }

    private static func parseContentTypeQuery(_ query: String) -> String? {
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0].caseInsensitiveCompare("ContentType") == .orderedSame {
                let val = String(kv[1]).removingPercentEncoding ?? String(kv[1])
                return val.isEmpty ? nil : val
            }
        }
        return nil
    }

    private static func indexElementsWithID(
        in element: XMLElement,
        scope: NamespaceScope,
        into map: inout [String: IndexedObject],
        hasDuplicateID: inout Bool
    ) {
        var own: [String: String] = [:]
        XMLCanonicalizer.collectNamespaceBindings(on: element, into: &own)
        let inner = own.isEmpty ? scope : NamespaceScope(own, in: scope)
        if let idVal = element.attribute(localName: "Id") ?? element.attribute(localName: "id"),
           !idVal.isEmpty {
            if map[idVal] != nil {
                hasDuplicateID = true
            }
            map[idVal] = IndexedObject(element: element, scope: scope)
        }
        for child in element.elementChildren {
            indexElementsWithID(in: child, scope: inner, into: &map, hasDuplicateID: &hasDuplicateID)
        }
    }

    private static func collectManifestReferences(in element: XMLElement, into out: inout [XMLElement]) {
        if element.localName == "Manifest" {
            out.append(contentsOf: element.children(localName: "Reference"))
            return
        }
        for child in element.elementChildren {
            collectManifestReferences(in: child, into: &out)
        }
    }

    private struct CertificateEvaluation {
        /// The signing certificate, whether or not its chain verified.
        var signer: X509ParsedCertificate?
        /// What to report as the signer: the signing certificate, else the first parsable embedded certificate.
        var reportedLeaf: X509ParsedCertificate?
        var isChainVerified = false
        var usesWeakAlgorithms = false
        var signingTime: Date?

        func record(into detail: inout SignatureInspectionDetail, isAuthenticated: Bool) {
            detail.isChainVerifiedWithinPackage = isChainVerified
            if let signingTime {
                if isAuthenticated {
                    detail.signingTime = signingTime
                    detail.timeSource = .signatureProperty
                } else {
                    detail.signingTime = nil
                    detail.timeSource = .unverifiedSignatureProperty
                }
            } else {
                detail.signingTime = nil
                detail.timeSource = .currentClock
            }
            guard let leaf = reportedLeaf else { return }
            detail.signerSubject = leaf.subjectCommonName
            detail.issuerSubject = X509CertificateParser.commonName(ofEncodedName: leaf.issuerRaw)
            detail.isSelfSigned = leaf.issuerRaw == leaf.subjectRaw
        }
    }

    private static func evaluateCertificates(
        from sigElement: XMLElement,
        authenticatedObjects: [XMLElement],
        allowClaimedSigningTime: Bool
    ) -> CertificateEvaluation {
        let signingTime = extractAuthenticatedSigningTime(from: authenticatedObjects)
        var evaluation = CertificateEvaluation(signingTime: signingTime)
        guard let keyInfo = sigElement.firstChild(localName: "KeyInfo") else { return evaluation }
        var certTexts: [String] = []
        collectX509CertTexts(in: keyInfo, into: &certTexts)
        guard !certTexts.isEmpty, certTexts.count <= SignatureWork.maxCertificates else { return evaluation }
        var derCerts: [[UInt8]] = []
        for text in certTexts {
            let clean = text.filter { !$0.isWhitespace }
            guard !clean.isEmpty,
                  let der = Data(base64Encoded: clean),
                  der.count <= SignatureWork.maxCertificateSize else {
                return evaluation
            }
            derCerts.append(Array(der))
        }
        let parsed = derCerts.compactMap { der in X509CertificateParser.parse(derBytes: der).map { (der: der, certificate: $0) } }

        // KeyInfo is not signed. When XAdES names the signing certificate, only that one can be the signer.
        var candidates = parsed.map(\.certificate)
        let binding = SigningCertificateBinding(authenticatedObjects)
        if let binding {
            candidates = parsed.filter { binding.matches($0.der) }.map(\.certificate)
        } else {
            evaluation.reportedLeaf = candidates.first
        }
        let expectedKey = X509CertificateParser.extractKeyValuePublicKey(from: keyInfo)
        guard let signer = X509CertificateParser.selectLeafCertificate(from: candidates, expectedKeyValue: expectedKey) else {
            return evaluation
        }
        evaluation.signer = signer
        evaluation.reportedLeaf = signer
        // One unreadable certificate makes the whole chain unverifiable.
        let chain = parsed.count == derCerts.count ? X509CertificateParser.verifiedChain(
            leaf: signer,
            pool: parsed.map(\.certificate),
            referenceDate: (allowClaimedSigningTime ? signingTime : nil) ?? Date()
        ) : nil
        evaluation.isChainVerified = chain != nil
        // A self-signed certificate vouches for itself, so the hash in its own signature protects nothing.
        evaluation.usesWeakAlgorithms = binding?.isWeak == true
            || (chain ?? [signer]).contains { $0.issuerRaw != $0.subjectRaw && $0.signatureAlgorithmURI.hasSuffix("sha1") }
        return evaluation
    }

    /// Digests of the signing certificate from the signed XAdES `SigningCertificate` or `SigningCertificateV2` property.
    private struct SigningCertificateBinding {
        private var digests: [(algorithm: String, value: [UInt8])] = []

        var isWeak: Bool {
            digests.contains { $0.algorithm.trimmingCharacters(in: .whitespacesAndNewlines) == PackageInspector.sha1DigestURI }
        }

        init?(_ signedObjects: [XMLElement]) {
            guard let property = signedObjects.lazy.compactMap(Self.find).first else { return nil }
            for reference in property.children(localName: "Cert").prefix(SignatureWork.maxCertificates) {
                guard let digest = reference.firstChild(localName: "CertDigest"),
                      let algorithm = digest.firstChild(localName: "DigestMethod")?.attribute(localName: "Algorithm"),
                      let text = digest.firstChild(localName: "DigestValue")?.textContent,
                      let value = Data(base64Encoded: text.filter { !$0.isWhitespace }) else { continue }
                digests.append((algorithm, Array(value)))
            }
        }

        private static func find(in element: XMLElement) -> XMLElement? {
            if element.localName == "SigningCertificate" || element.localName == "SigningCertificateV2" { return element }
            return element.elementChildren.lazy.compactMap(find).first
        }

        func matches(_ der: [UInt8]) -> Bool {
            digests.contains { PackageInspector.computeDigest(Data(der), algorithm: $0.algorithm) == $0.value }
        }
    }

    private static func extractAuthenticatedSigningTime(from objects: [XMLElement]) -> Date? {
        for obj in objects {
            if let found = findSigningTimeInSubtree(obj) {
                return found
            }
        }
        return nil
    }

    private static func findSigningTimeInSubtree(_ elem: XMLElement) -> Date? {
        if elem.localName == "SignatureTime",
           let valText = elem.firstChild(localName: "Value")?.textContent,
           let parsed = X509CertificateParser.parseISO8601Timestamp(valText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return parsed
        }
        if elem.localName == "SigningTime",
           let parsed = X509CertificateParser.parseISO8601Timestamp(elem.textContent.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return parsed
        }
        for child in elem.elementChildren {
            if let found = findSigningTimeInSubtree(child) {
                return found
            }
        }
        return nil
    }

    private static func collectX509CertTexts(in element: XMLElement, into out: inout [String]) {
        if element.localName == "X509Certificate" {
            out.append(element.textContent)
            return
        }
        for child in element.elementChildren {
            collectX509CertTexts(in: child, into: &out)
        }
    }

    private static func extractInclusivePrefixes(from element: XMLElement?) -> Set<String> {
        guard let elem = element,
              let incNode = elem.firstChild(localName: "InclusiveNamespaces"),
              let list = incNode.attribute(localName: "PrefixList") else {
            return []
        }
        var out = Set<String>()
        for token in list.split(whereSeparator: \.isWhitespace) {
            out.insert(token == "#default" ? "" : String(token))
        }
        return out
    }

    private static func loadPart(
        _ path: String,
        from package: OPCPackage,
        work: SignatureWork,
        limits: SecurityLimits
    ) throws(OfficeError) -> Data? {
        if let direct = try package.partData(path, limits: limits) { return direct }
        let alt = path.hasPrefix("/") ? String(path.dropFirst()) : "/\(path)"
        if let fromPackage = try package.partData(alt, limits: limits) { return fromPackage }
        return try work.entries[SignatureWork.key(path)]?.decodedData(limits: limits)
    }

    static func computeDigest(_ data: Data, algorithm: String) -> [UInt8]? {
        switch algorithm.trimmingCharacters(in: .whitespacesAndNewlines) {
        case sha1DigestURI:
            return OfficeCryptoPrimitives.hash(.sha1, data)
        case "http://www.w3.org/2001/04/xmlenc#sha256":
            return OfficeCryptoPrimitives.hash(.sha256, data)
        case "http://www.w3.org/2001/04/xmldsig-more#sha384",
             "http://www.w3.org/2001/04/xmlenc#sha384":
            return OfficeCryptoPrimitives.hash(.sha384, data)
        case "http://www.w3.org/2001/04/xmlenc#sha512":
            return OfficeCryptoPrimitives.hash(.sha512, data)
        default:
            return nil
        }
    }
}
