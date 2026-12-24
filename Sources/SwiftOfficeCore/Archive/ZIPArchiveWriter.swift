import Foundation

// MARK: - ZIP64 Archive Writer

extension ZIPArchive {
    private struct CentralRecord {
        var pathBytes: [UInt8]
        var flags: UInt16
        var method: UInt16
        var crc: UInt32
        var compressedSize: UInt64
        var uncompressedSize: UInt64
        var localHeaderOffset: UInt64
        var usedLocalZIP64: Bool
    }

    private struct PreparedEntry {
        var pathBytes: [UInt8]
        var uncompSize: Int
        var crc: UInt32
        var method: UInt16
        var payload: Data
    }

    package func serialize(
        isReproducible: Bool = true,
        forceZIP64: Bool = false,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        if entries.count > limits.maxEntryCount {
            throw .limitExceeded(
                "Entry count (\(entries.count)) exceeds maximum limit of \(limits.maxEntryCount)"
            )
        }

        let (dosTime, dosDate) = isReproducible
            ? (Self.deterministicDOSTime, Self.deterministicDOSDate)
            : Self.dosTimestamp(for: Date())

        var totalUncompressed = 0
        var preparedEntries: [PreparedEntry] = []
        preparedEntries.reserveCapacity(entries.count)
        for entry in entries {
            let prepared = try Self.prepareSerializedEntry(
                entry,
                limits: limits,
                totalUncompressed: &totalUncompressed
            )
            preparedEntries.append(prepared)
        }

        var output = Data()
        output.reserveCapacity(min(Self.estimatedArchiveSize(preparedEntries), max(0, limits.maxArchiveSize)))
        var centralRecords: [CentralRecord] = []
        centralRecords.reserveCapacity(entries.count)

        for idx in preparedEntries.indices {
            let record = Self.appendLocalEntry(
                preparedEntries[idx],
                dosTime: dosTime,
                dosDate: dosDate,
                forceZIP64: forceZIP64,
                to: &output
            )
            preparedEntries[idx].payload = Data() // release each deflated payload once copied into `output`
            if output.count > limits.maxArchiveSize {
                throw .limitExceeded(
                    "Serialized archive exceeds maximum size limit of \(limits.maxArchiveSize) bytes"
                )
            }
            centralRecords.append(record)
        }

        let cdOffset64 = UInt64(output.count)
        for record in centralRecords {
            Self.appendCentralDirectoryRecord(
                record,
                dosTime: dosTime,
                dosDate: dosDate,
                forceZIP64: forceZIP64,
                to: &output
            )
        }

        let cdByteCount64 = UInt64(output.count) - cdOffset64
        Self.appendEndOfCentralDirectory(
            recordCount: centralRecords.count,
            cdOffset64: cdOffset64,
            cdByteCount64: cdByteCount64,
            forceZIP64: forceZIP64,
            to: &output
        )

        if output.count > limits.maxArchiveSize {
            throw .limitExceeded(
                "Serialized archive size (\(output.count) bytes) exceeds limit of \(limits.maxArchiveSize) bytes"
            )
        }
        return output
    }

    private static func prepareSerializedEntry(
        _ entry: ZIPEntry,
        limits: SecurityLimits,
        totalUncompressed: inout Int
    ) throws(OfficeError) -> PreparedEntry {
        try validateEntryPath(entry.path)

        let pathBytes = Array(entry.path.utf8)
        guard pathBytes.count <= Int(UInt16.max) else {
            throw .damaged("Entry path exceeds maximum 65535-byte ZIP filename limit")
        }

        let uncompSize: Int
        let crc: UInt32
        let method: UInt16
        let payload: Data

        switch entry.payload {
        case .compressed(let slice) where (slice.method == methodDeflate) == entry.compress:
            uncompSize = slice.uncompressedSize
            crc = slice.crc32
            // An empty DEFLATE stream still has two bytes, so an entry without any can only be stored.
            method = slice.rawCompressed.isEmpty && slice.uncompressedSize == 0 ? methodStored : slice.method
            payload = slice.rawCompressed

        case .compressed:
            // `compress` was changed after reading: decode (CRC-verified) and re-encode with the requested method.
            let rawBytes = try entry.decodedData(limits: limits)
            uncompSize = rawBytes.count
            crc = CRC32.checksum(rawBytes)
            method = entry.compress ? methodDeflate : methodStored
            payload = entry.compress ? try deflateWithinRatio(rawBytes) : rawBytes

        case .uncompressed(let rawBytes):
            uncompSize = rawBytes.count
            crc = CRC32.checksum(rawBytes)
            method = entry.compress ? methodDeflate : methodStored
            payload = entry.compress ? try deflateWithinRatio(rawBytes) : rawBytes
        }

        if uncompSize > limits.maxEntryUncompressedSize {
            let maxEntry = limits.maxEntryUncompressedSize
            throw .limitExceeded(
                "Entry '\(entry.path)' uncompressed size (\(uncompSize) bytes) exceeds limit of \(maxEntry) bytes"
            )
        }
        let (newTotal, totalOverflow) = totalUncompressed.addingReportingOverflow(uncompSize)
        if totalOverflow || newTotal > limits.maxTotalUncompressedSize {
            throw .limitExceeded(
                "Total uncompressed size exceeds limit of \(limits.maxTotalUncompressedSize) bytes"
            )
        }
        totalUncompressed = newTotal

        return PreparedEntry(
            pathBytes: pathBytes,
            uncompSize: uncompSize,
            crc: crc,
            method: method,
            payload: payload
        )
    }

    /// Readers, this one included, refuse content that unpacks to far more than its packed size: Apache POI from 100:1.
    /// Repetitive XML can get there, so its first bytes go into stored blocks, which are not compressed.
    static func deflateWithinRatio(_ data: Data) throws(OfficeError) -> Data {
        let packed = try Compression.deflate(data)
        let storedCount = data.count / 100
        guard packed.count < storedCount else { return packed }

        var output = Data()
        var rest = data.prefix(storedCount)
        while !rest.isEmpty {
            let block = rest.prefix(65_535)
            let length = UInt16(block.count)
            output.append(0) // a stored block that is not the last one
            for field in [length, ~length] { withUnsafeBytes(of: field.littleEndian) { output.append(contentsOf: $0) } }
            output.append(block)
            rest = rest.dropFirst(block.count)
        }
        output.append(try Compression.deflate(Data(data.dropFirst(storedCount))))
        return output
    }

    /// Upper bound: local header + ZIP64 extra, payload, central record + ZIP64 extra, and both EOCD records.
    private static func estimatedArchiveSize(_ prepared: [PreparedEntry]) -> Int {
        var total = 22 + 56 + 20
        for entry in prepared {
            let (doublePath, ov1) = entry.pathBytes.count.multipliedReportingOverflow(by: 2)
            let (withHeaders, ov2) = doublePath.addingReportingOverflow(30 + 20 + 46 + 28)
            let (entryTotal, ov3) = withHeaders.addingReportingOverflow(entry.payload.count)
            let (nextTotal, ov4) = total.addingReportingOverflow(entryTotal)
            if ov1 || ov2 || ov3 || ov4 { return Int.max }
            total = nextTotal
        }
        return total
    }

    private static func appendLocalEntry(
        _ prepared: PreparedEntry,
        dosTime: UInt16,
        dosDate: UInt16,
        forceZIP64: Bool,
        to output: inout Data
    ) -> CentralRecord {
        let localHeaderOffset = UInt64(output.count)
        let compSize64 = UInt64(prepared.payload.count)
        let uncompSize64 = UInt64(prepared.uncompSize)
        let needsLocalZIP64 = forceZIP64
            || compSize64 >= UInt64(UInt32.max)
            || uncompSize64 >= UInt64(UInt32.max)

        let isNonASCII = prepared.pathBytes.contains { $0 >= 0x80 }
        let flags: UInt16 = isNonASCII ? utf8LanguageFlag : 0
        let versionNeeded: UInt16 = needsLocalZIP64 ? 45 : ((prepared.method == methodDeflate) ? 20 : 10)

        var localExtra = Data()
        if needsLocalZIP64 {
            appendUInt16LE(0x0001, to: &localExtra)
            appendUInt16LE(16, to: &localExtra)
            appendUInt64LE(uncompSize64, to: &localExtra)
            appendUInt64LE(compSize64, to: &localExtra)
        }

        // Local file header (30 bytes)
        appendUInt32LE(localHeaderSignature, to: &output)
        appendUInt16LE(versionNeeded, to: &output)
        appendUInt16LE(flags, to: &output)
        appendUInt16LE(prepared.method, to: &output)
        appendUInt16LE(dosTime, to: &output)
        appendUInt16LE(dosDate, to: &output)
        appendUInt32LE(prepared.crc, to: &output)
        appendUInt32LE(needsLocalZIP64 ? 0xFFFF_FFFF : UInt32(compSize64), to: &output)
        appendUInt32LE(needsLocalZIP64 ? 0xFFFF_FFFF : UInt32(uncompSize64), to: &output)
        appendUInt16LE(UInt16(prepared.pathBytes.count), to: &output)
        appendUInt16LE(UInt16(localExtra.count), to: &output)
        output.append(contentsOf: prepared.pathBytes)
        output.append(localExtra)
        output.append(prepared.payload)

        return CentralRecord(
            pathBytes: prepared.pathBytes,
            flags: flags,
            method: prepared.method,
            crc: prepared.crc,
            compressedSize: compSize64,
            uncompressedSize: uncompSize64,
            localHeaderOffset: localHeaderOffset,
            usedLocalZIP64: needsLocalZIP64
        )
    }

    private static func appendCentralDirectoryRecord(
        _ record: CentralRecord,
        dosTime: UInt16,
        dosDate: UInt16,
        forceZIP64: Bool,
        to output: inout Data
    ) {
        let needUncomp64 = forceZIP64 || record.uncompressedSize >= UInt64(UInt32.max)
        let needComp64 = forceZIP64 || record.compressedSize >= UInt64(UInt32.max)
        let needOffset64 = forceZIP64 || record.localHeaderOffset >= UInt64(UInt32.max)
        let needsCDZIP64 = needUncomp64 || needComp64 || needOffset64

        var cdExtra = Data()
        if needsCDZIP64 {
            var payload64 = Data()
            if needUncomp64 { appendUInt64LE(record.uncompressedSize, to: &payload64) }
            if needComp64 { appendUInt64LE(record.compressedSize, to: &payload64) }
            if needOffset64 { appendUInt64LE(record.localHeaderOffset, to: &payload64) }
            appendUInt16LE(0x0001, to: &cdExtra)
            appendUInt16LE(UInt16(payload64.count), to: &cdExtra)
            cdExtra.append(payload64)
        }

        let versionNeeded: UInt16 = (needsCDZIP64 || record.usedLocalZIP64)
            ? 45
            : ((record.method == methodDeflate) ? 20 : 10)
        appendUInt32LE(centralDirSignature, to: &output)
        appendUInt16LE(versionNeeded, to: &output)
        appendUInt16LE(versionNeeded, to: &output)
        appendUInt16LE(record.flags, to: &output)
        appendUInt16LE(record.method, to: &output)
        appendUInt16LE(dosTime, to: &output)
        appendUInt16LE(dosDate, to: &output)
        appendUInt32LE(record.crc, to: &output)
        appendUInt32LE(needComp64 ? 0xFFFF_FFFF : UInt32(record.compressedSize), to: &output)
        appendUInt32LE(needUncomp64 ? 0xFFFF_FFFF : UInt32(record.uncompressedSize), to: &output)
        appendUInt16LE(UInt16(record.pathBytes.count), to: &output)
        appendUInt16LE(UInt16(cdExtra.count), to: &output)
        appendUInt16LE(0, to: &output)
        appendUInt16LE(0, to: &output)
        appendUInt16LE(0, to: &output)
        appendUInt32LE(0, to: &output)
        appendUInt32LE(needOffset64 ? 0xFFFF_FFFF : UInt32(record.localHeaderOffset), to: &output)
        output.append(contentsOf: record.pathBytes)
        output.append(cdExtra)
    }

    private static func appendEndOfCentralDirectory(
        recordCount: Int,
        cdOffset64: UInt64,
        cdByteCount64: UInt64,
        forceZIP64: Bool,
        to output: inout Data
    ) {
        let needsArchiveZIP64 = forceZIP64
            || recordCount >= Int(UInt16.max)
            || cdOffset64 >= UInt64(UInt32.max)
            || cdByteCount64 >= UInt64(UInt32.max)

        if needsArchiveZIP64 {
            let zip64EOCDOffset = UInt64(output.count)
            appendUInt32LE(zip64EOCDSignature, to: &output)
            appendUInt64LE(44, to: &output)
            appendUInt16LE(45, to: &output)
            appendUInt16LE(45, to: &output)
            appendUInt32LE(0, to: &output)
            appendUInt32LE(0, to: &output)
            appendUInt64LE(UInt64(recordCount), to: &output)
            appendUInt64LE(UInt64(recordCount), to: &output)
            appendUInt64LE(cdByteCount64, to: &output)
            appendUInt64LE(cdOffset64, to: &output)

            appendUInt32LE(zip64LocatorSignature, to: &output)
            appendUInt32LE(0, to: &output)
            appendUInt64LE(zip64EOCDOffset, to: &output)
            appendUInt32LE(1, to: &output)
        }

        let eocdEntries16: UInt16 = recordCount >= Int(UInt16.max) || forceZIP64
            ? 0xFFFF : UInt16(recordCount)
        let eocdSize32: UInt32 = cdByteCount64 >= UInt64(UInt32.max) || forceZIP64
            ? 0xFFFF_FFFF : UInt32(cdByteCount64)
        let eocdOffset32: UInt32 = cdOffset64 >= UInt64(UInt32.max) || forceZIP64
            ? 0xFFFF_FFFF : UInt32(cdOffset64)

        appendUInt32LE(eocdSignature, to: &output)
        appendUInt16LE(0, to: &output)
        appendUInt16LE(0, to: &output)
        appendUInt16LE(eocdEntries16, to: &output)
        appendUInt16LE(eocdEntries16, to: &output)
        appendUInt32LE(eocdSize32, to: &output)
        appendUInt32LE(eocdOffset32, to: &output)
        appendUInt16LE(0, to: &output)
    }

    private static func dosTimestamp(for date: Date) -> (time: UInt16, date: UInt16) {
        let rawInterval = date.timeIntervalSince1970
        let clamped = rawInterval.isFinite
            ? min(max(rawInterval, 315_532_800.0), 4_354_819_199.0)
            : 315_532_800.0
        let wholeSeconds = Int64(clamped.rounded(.towardZero))
        var dayNumber = wholeSeconds / 86_400
        var secOfDay = Int(wholeSeconds % 86_400)
        if secOfDay < 0 {
            secOfDay += 86_400
            dayNumber -= 1
        }
        let civil = OPCPackage.civilFromDays(dayNumber)
        let year = min(max(civil.year, 1980), 2107)
        let month = min(max(civil.month, 1), 12)
        let day = min(max(civil.day, 1), 31)
        let hour = min(max(secOfDay / 3600, 0), 23)
        let minute = min(max((secOfDay % 3600) / 60, 0), 59)
        let second = min(max(secOfDay % 60, 0), 59)

        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        let dosTime = UInt16((hour << 11) | (minute << 5) | (second / 2))
        return (dosTime, dosDate)
    }

    private static func appendUInt16LE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func appendUInt64LE(_ value: UInt64, to data: inout Data) {
        appendUInt32LE(UInt32(value & 0xFFFF_FFFF), to: &data)
        appendUInt32LE(UInt32((value >> 32) & 0xFFFF_FFFF), to: &data)
    }
}

// MARK: - OLE2 Detection, Path Decoding and ZIP64 Extra Helpers

extension ZIPArchive {
    // IBM Code Page 437 mapping for bytes 0x80...0xFF (PKWARE APPNOTE Appendix D & ECMA-376 Part 2 Annex A.2)
    static let cp437HighTable: [UInt16] = [
        0x00C7, 0x00FC, 0x00E9, 0x00E2, 0x00E4, 0x00E0, 0x00E5, 0x00E7,
        0x00EA, 0x00EB, 0x00E8, 0x00EF, 0x00EE, 0x00EC, 0x00C4, 0x00C5,
        0x00C9, 0x00E6, 0x00C6, 0x00F4, 0x00F6, 0x00F2, 0x00FB, 0x00F9,
        0x00FF, 0x00D6, 0x00DC, 0x00A2, 0x00A3, 0x00A5, 0x20A7, 0x0192,
        0x00E1, 0x00ED, 0x00F3, 0x00FA, 0x00F1, 0x00D1, 0x00AA, 0x00BA,
        0x00BF, 0x2310, 0x00AC, 0x00BD, 0x00BC, 0x00A1, 0x00AB, 0x00BB,
        0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556,
        0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
        0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F,
        0x255A, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256C, 0x2567,
        0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B,
        0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580,
        0x03B1, 0x00DF, 0x0393, 0x03C0, 0x03A3, 0x03C3, 0x00B5, 0x03C4,
        0x03A6, 0x0398, 0x03A9, 0x03B4, 0x221E, 0x03C6, 0x03B5, 0x2229,
        0x2261, 0x00B1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00F7, 0x2248,
        0x00B0, 0x2219, 0x00B7, 0x221A, 0x207F, 0x00B2, 0x25A0, 0x00A0
    ]

    // MARK: - OLE2 / MS-CFB Directory Inspection

    static func classifyOLE2Container(
        _ raw: UnsafeRawBufferPointer,
        fullData: Data,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) {
        guard raw.count >= 512 else {
            throw .damaged("Truncated OLE2 Compound File Binary header (< 512 bytes)")
        }

        let majorVersion = readUInt16LE(raw, at: 0x1A)
        let byteOrder = readUInt16LE(raw, at: 0x1C)
        let sectorShift = Int(readUInt16LE(raw, at: 0x1E))

        let isValidHeader = byteOrder == 0xFFFE
            && ((majorVersion == 3 && sectorShift == 9) || (majorVersion == 4 && sectorShift == 12))
        if isValidHeader {
            let container = try CFBContainer(data: fullData, limits: limits)
            for name in container.rootEntryNames {
                let isCryptoEntry = asciiEqualsIgnoreCase(name, "EncryptedPackage")
                    || asciiEqualsIgnoreCase(name, "EncryptionInfo")
                    || asciiEqualsIgnoreCase(name, "\u{0006}DataSpaces")
                    || asciiEqualsIgnoreCase(name, "DRMEncryptedDataSpace")
                if isCryptoEntry {
                    throw .passwordRequired
                }
            }
            throw .binaryOffice
        }

        // Synthetic CFB fallback when header byteOrder is uninitialized (bounded to first 64 KB)
        let bounded = fullData.count <= 65_536 ? fullData : fullData.prefix(65_536)
        if containsOLE2UTF16Marker(bounded, marker: "EncryptedPackage")
            || containsOLE2UTF16Marker(bounded, marker: "EncryptionInfo") {
            throw .passwordRequired
        }
        throw .binaryOffice
    }

    private static func containsOLE2UTF16Marker(_ data: Data, marker: String) -> Bool {
        var needle = Data()
        for scalar in marker.utf16 {
            needle.append(UInt8(scalar & 0xFF))
            needle.append(UInt8((scalar >> 8) & 0xFF))
        }
        return data.range(of: needle) != nil
    }

    // MARK: - Entry Path Decoding and ZIP64 Extra Fields

    static func decodeEntryPath(
        _ nameBytes: UnsafeRawBufferPointer,
        rawArchive: UnsafeRawBufferPointer,
        extraOffset: Int,
        extraLength: Int,
        isUTF8FlagSet: Bool
    ) throws(OfficeError) -> String {
        if let unicodeExtra = resolveUnicodePathExtraField(
            rawArchive,
            offset: extraOffset,
            length: extraLength,
            originalNameBytes: nameBytes
        ) {
            return unicodeExtra
        }

        let count = nameBytes.count
        guard count > 0, let base = nameBytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            return ""
        }
        let buf = UnsafeBufferPointer(start: base, count: count)

        var allASCII = true
        for byte in buf where byte >= 0x80 {
            allASCII = false
            break
        }
        if allASCII {
            return String(decoding: buf, as: UTF8.self)
        }

        if isUTF8FlagSet {
            guard let strictUTF8 = decodeStrictUTF8(buf) else {
                throw .damaged("Invalid UTF-8 filename encoding in ZIP entry")
            }
            return strictUTF8
        }

        if let validUTF8 = decodeStrictUTF8(buf) {
            return validUTF8
        }
        var utf16: [UInt16] = []
        utf16.reserveCapacity(count)
        for byte in buf {
            if byte < 0x80 {
                utf16.append(UInt16(byte))
            } else {
                utf16.append(cp437HighTable[Int(byte - 0x80)])
            }
        }
        return String(decoding: utf16, as: UTF16.self)
    }

    private static func resolveUnicodePathExtraField(
        _ raw: UnsafeRawBufferPointer,
        offset: Int,
        length: Int,
        originalNameBytes: UnsafeRawBufferPointer
    ) -> String? {
        guard length >= 9 else { return nil }
        let expectedCRC = CRC32.checksum(originalNameBytes)
        var pos = offset
        let end = offset + length
        while pos + 4 <= end {
            let headerID = readUInt16LE(raw, at: pos)
            let fieldSize = Int(readUInt16LE(raw, at: pos + 2))
            let fieldStart = pos + 4
            let fieldEnd = fieldStart + fieldSize
            guard fieldEnd <= end else { break }
            if headerID == 0x7075 && fieldSize >= 5 && raw[fieldStart] == 1 {
                let storedCRC = readUInt32LE(raw, at: fieldStart + 1)
                if storedCRC == expectedCRC {
                    let utf8Slice = UnsafeRawBufferPointer(rebasing: raw[(fieldStart + 5)..<fieldEnd])
                    if !utf8Slice.contains(0),
                       let base = utf8Slice.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                        let buf = UnsafeBufferPointer(start: base, count: utf8Slice.count)
                        if let str = decodeStrictUTF8(buf) {
                            return str
                        }
                    }
                }
            }
            pos = fieldEnd
        }
        return nil
    }

    private static func decodeStrictUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> String? {
        var idx = 0
        let count = buf.count
        while idx < count {
            let b0 = buf[idx]
            if b0 < 0x80 {
                idx += 1
            } else if b0 >= 0xC2 && b0 <= 0xDF {
                guard idx + 1 < count, (buf[idx + 1] & 0xC0) == 0x80 else { return nil }
                idx += 2
            } else if b0 >= 0xE0 && b0 <= 0xEF {
                guard idx + 2 < count else { return nil }
                let b1 = buf[idx + 1]
                let b2 = buf[idx + 2]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else { return nil }
                if b0 == 0xE0 && b1 < 0xA0 { return nil }
                if b0 == 0xED && b1 >= 0xA0 { return nil }
                idx += 3
            } else if b0 >= 0xF0 && b0 <= 0xF4 {
                guard idx + 3 < count else { return nil }
                let b1 = buf[idx + 1]
                let b2 = buf[idx + 2]
                let b3 = buf[idx + 3]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else { return nil }
                if b0 == 0xF0 && b1 < 0x90 { return nil }
                if b0 == 0xF4 && b1 >= 0x90 { return nil }
                idx += 4
            } else {
                return nil
            }
        }
        return String(decoding: buf, as: UTF8.self)
    }

    static func resolveZIP64ExtraField(
        _ raw: UnsafeRawBufferPointer,
        offset: Int,
        length: Int,
        uncompSize32: UInt32,
        compSize32: UInt32,
        localOffset32: UInt32,
        diskStart16: UInt16,
        cdOffset: UInt64 = .max,
        isValidLocalHeaderOffset: ((UInt64) -> Bool)? = nil
    ) throws(OfficeError) -> (uncompSize: UInt64, compSize: UInt64, localOffset: UInt64, diskStart: UInt32) {
        let needUncomp = uncompSize32 == 0xFFFF_FFFF
        let needComp = compSize32 == 0xFFFF_FFFF
        let needOffset = localOffset32 == 0xFFFF_FFFF
        let needDisk = diskStart16 == 0xFFFF

        if !needUncomp && !needComp && !needOffset && !needDisk {
            return (UInt64(uncompSize32), UInt64(compSize32), UInt64(localOffset32), UInt32(diskStart16))
        }

        var pos = offset
        let end = offset + length
        while pos + 4 <= end {
            let headerID = readUInt16LE(raw, at: pos)
            let fieldSize = Int(readUInt16LE(raw, at: pos + 2))
            let fieldStart = pos + 4
            let fieldEnd = fieldStart + fieldSize
            guard fieldEnd <= end else {
                throw .damaged("Truncated extra field in ZIP central directory")
            }
            if headerID == 0x0001 {
                return try parseZIP64ExtraBlock(
                    raw,
                    fieldStart: fieldStart,
                    fieldSize: fieldSize,
                    uncomp32: uncompSize32,
                    comp32: compSize32,
                    offset32: localOffset32,
                    disk16: diskStart16,
                    cdOffset: cdOffset,
                    isValidLocalHeaderOffset: isValidLocalHeaderOffset
                )
            }
            pos = fieldEnd
        }
        throw .damaged("Missing required ZIP64 extra field (0x0001) for 0xFFFFFFFF entry size/offset")
    }

    private static func parseZIP64ExtraBlock(
        _ raw: UnsafeRawBufferPointer,
        fieldStart: Int,
        fieldSize: Int,
        uncomp32: UInt32,
        comp32: UInt32,
        offset32: UInt32,
        disk16: UInt16,
        cdOffset: UInt64,
        isValidLocalHeaderOffset: ((UInt64) -> Bool)?
    ) throws(OfficeError) -> (uncompSize: UInt64, compSize: UInt64, localOffset: UInt64, diskStart: UInt32) {
        let needUncomp = uncomp32 == 0xFFFF_FFFF
        let needComp = comp32 == 0xFFFF_FFFF
        let needOffset = offset32 == 0xFFFF_FFFF
        let needDisk = disk16 == 0xFFFF

        var requiredBytes = 0
        if needUncomp { requiredBytes += 8 }
        if needComp { requiredBytes += 8 }
        if needOffset { requiredBytes += 8 }
        if needDisk { requiredBytes += 4 }

        guard fieldSize >= requiredBytes else {
            throw .damaged("Truncated ZIP64 extra field")
        }

        // Standard PKWARE APPNOTE §4.5.3 sequential layout first
        var cursor = fieldStart
        var seqUncomp = UInt64(uncomp32)
        var seqComp = UInt64(comp32)
        var seqLoc = UInt64(offset32)
        var seqDisk = UInt32(disk16)
        if needUncomp {
            seqUncomp = readUInt64LE(raw, at: cursor)
            cursor += 8
        }
        if needComp {
            seqComp = readUInt64LE(raw, at: cursor)
            cursor += 8
        }
        if needOffset {
            seqLoc = readUInt64LE(raw, at: cursor)
            cursor += 8
        }
        if needDisk {
            seqDisk = readUInt32LE(raw, at: cursor)
        }
        let sequential = (uncompSize: seqUncomp, compSize: seqComp, localOffset: seqLoc, diskStart: seqDisk)

        // Only consider non-standard fixed 16/24/28-byte blocks when sequential layout fails physical validation
        if let fixed = tryParseFixedZIP64Block(
            raw,
            fieldStart: fieldStart,
            fieldSize: fieldSize,
            requiredBytes: requiredBytes,
            uncomp32: uncomp32,
            comp32: comp32,
            offset32: offset32,
            disk16: disk16
        ) {
            if needOffset, let validateLFH = isValidLocalHeaderOffset {
                if !validateLFH(sequential.localOffset) && validateLFH(fixed.localOffset) {
                    return fixed
                }
            } else if !needOffset, sequential.localOffset <= cdOffset {
                let maxComp = cdOffset - sequential.localOffset
                if sequential.compSize > maxComp && fixed.compSize <= maxComp {
                    return fixed
                }
            }
        }
        return sequential
    }

    private static func tryParseFixedZIP64Block(
        _ raw: UnsafeRawBufferPointer,
        fieldStart: Int,
        fieldSize: Int,
        requiredBytes: Int,
        uncomp32: UInt32,
        comp32: UInt32,
        offset32: UInt32,
        disk16: UInt16
    ) -> (uncompSize: UInt64, compSize: UInt64, localOffset: UInt64, diskStart: UInt32)? {
        let needOffset = offset32 == 0xFFFF_FFFF
        let needDisk = disk16 == 0xFFFF
        let isFixed = (fieldSize == 16 && !needOffset && !needDisk)
            || (fieldSize == 24 && !needDisk)
            || (fieldSize == 28)
        guard isFixed, requiredBytes < fieldSize else { return nil }

        let fixedUncomp = readUInt64LE(raw, at: fieldStart)
        let fixedComp = readUInt64LE(raw, at: fieldStart + 8)
        let needUncomp = uncomp32 == 0xFFFF_FFFF
        let needComp = comp32 == 0xFFFF_FFFF
        guard needUncomp || fixedUncomp == UInt64(uncomp32),
              needComp || fixedComp == UInt64(comp32) else {
            return nil
        }
        let loc = (fieldSize >= 24 && needOffset) ? readUInt64LE(raw, at: fieldStart + 16) : UInt64(offset32)
        let disk = (fieldSize >= 28 && needDisk) ? readUInt32LE(raw, at: fieldStart + 24) : UInt32(disk16)
        return (needUncomp ? fixedUncomp : UInt64(uncomp32), needComp ? fixedComp : UInt64(comp32), loc, disk)
    }
}
