import Foundation
#if !os(WASI)
#if canImport(WinSDK)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#endif

/// Cross-platform atomic file writer preserving existing POSIX mode bits and syncing data + directory metadata.
package enum SharedAtomicFileWriter {
    package static func write(_ data: Data, to destinationURL: URL) throws(OfficeError) {
        guard destinationURL.isFileURL else {
            throw .ioError("A local file URL is required")
        }
        #if os(WASI)
        throw .ioError("Local atomic file writes are unavailable on WASI targets")
        #elseif canImport(WinSDK)
        try writeAtomicWindows(data, to: destinationURL)
        #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        try writeAtomicPOSIX(data, to: destinationURL)
        #else
        do {
            try data.write(to: destinationURL, options: .atomic)
        } catch {
            throw .ioError("Failed to write '\(destinationURL.path)': \(error.localizedDescription)")
        }
        #endif
    }

    #if !os(WASI) && canImport(WinSDK)
    private static func win32Succeeded(_ result: Bool) -> Bool { result }
    private static func win32Succeeded(_ result: Int32) -> Bool { result != 0 }

    private static func windowsWidePath(for url: URL) -> [UInt16] {
        var path = url.withUnsafeFileSystemRepresentation { ptr -> String in
            guard let ptr else { return url.path }
            return String(cString: ptr)
        }
        if path.count >= 3,
           path.hasPrefix("/"),
           path[path.index(path.startIndex, offsetBy: 2)] == ":" {
            path.removeFirst()
        }
        path = path.replacingOccurrences(of: "/", with: "\\")
        return Array(path.utf16) + [0]
    }

    private static func writeAtomicWindows(_ data: Data, to destinationURL: URL) throws(OfficeError) {
        let dstWide = windowsWidePath(for: destinationURL)
        let existingAttrs = dstWide.withUnsafeBufferPointer { dstBuf in
            GetFileAttributesW(dstBuf.baseAddress)
        }
        if existingAttrs != INVALID_FILE_ATTRIBUTES {
            if (existingAttrs & DWORD(FILE_ATTRIBUTE_REPARSE_POINT)) != 0 {
                throw .ioError("Refusing to overwrite symbolic link or reparse point '\(destinationURL.path)'")
            }
            if (existingAttrs & DWORD(FILE_ATTRIBUTE_DIRECTORY)) != 0 {
                throw .ioError("Destination '\(destinationURL.path)' is a directory")
            }
        }

        let dirURL = destinationURL.deletingLastPathComponent()
        let tempName = ".\(destinationURL.lastPathComponent).swiftoffice-\(UUID().uuidString).tmp"
        let tempURL = dirURL.appendingPathComponent(tempName)
        do {
            try data.write(to: tempURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            let msg = "Failed to write temporary file for '\(destinationURL.path)': \(error.localizedDescription)"
            throw .ioError(msg)
        }

        let srcWide = windowsWidePath(for: tempURL)
        let flags = DWORD(MOVEFILE_REPLACE_EXISTING) | DWORD(MOVEFILE_WRITE_THROUGH)
        let ok = srcWide.withUnsafeBufferPointer { srcBuf in
            dstWide.withUnsafeBufferPointer { dstBuf in
                win32Succeeded(MoveFileExW(srcBuf.baseAddress, dstBuf.baseAddress, flags))
            }
        }
        if !ok {
            let errCode = GetLastError()
            try? FileManager.default.removeItem(at: tempURL)
            throw .ioError("Atomic MoveFileExW failed for '\(destinationURL.path)' (Win32 error \(errCode))")
        }
    }
    #endif

    #if !os(WASI) && !canImport(WinSDK) && (canImport(Darwin) || canImport(Glibc) || canImport(Musl))
    private static func inspectExistingPOSIXTarget(at dstPath: String) throws(OfficeError) -> mode_t? {
        var dstStat = stat()
        if lstat(dstPath, &dstStat) == 0 {
            let fileType = dstStat.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw .ioError("Refusing to overwrite symbolic link '\(dstPath)'")
            }
            if fileType == S_IFDIR {
                throw .ioError("Destination '\(dstPath)' is a directory")
            }
            if fileType != S_IFREG {
                throw .ioError("Destination '\(dstPath)' is not a regular file")
            }
            return dstStat.st_mode & mode_t(0o0777)
        }
        let err = errno
        if err != ENOENT {
            let msg = String(cString: strerror(err))
            throw .ioError("Cannot inspect destination '\(dstPath)': \(msg)")
        }
        return nil
    }

    private static func writeAtomicPOSIX(_ data: Data, to destinationURL: URL) throws(OfficeError) {
        let dstPath = destinationURL.path
        let dirURL = destinationURL.deletingLastPathComponent()
        let dirPath = dirURL.path
        let preservedMode = try inspectExistingPOSIXTarget(at: dstPath)

        let tempName = ".\(destinationURL.lastPathComponent).swiftoffice-\(UUID().uuidString).tmp"
        let tempPath = dirURL.appendingPathComponent(tempName).path
        let createMode = preservedMode == nil ? mode_t(0o666) : mode_t(0o600)
        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, createMode)
        guard fd >= 0 else {
            let msg = String(cString: strerror(errno))
            throw .ioError("Failed to create temporary file in '\(dirPath)': \(msg)")
        }

        do throws(OfficeError) {
            try writeAllBytes(data, toFD: fd, path: tempPath)
            if let preservedMode, fchmod(fd, preservedMode) != 0 {
                let msg = String(cString: strerror(errno))
                throw .ioError("Failed to apply file permissions on '\(tempPath)': \(msg)")
            }
            if fsync(fd) != 0 {
                let msg = String(cString: strerror(errno))
                throw .ioError("Failed to fsync temporary file '\(tempPath)': \(msg)")
            }
        } catch {
            _ = close(fd)
            _ = unlink(tempPath)
            throw error
        }

        if close(fd) != 0 {
            let msg = String(cString: strerror(errno))
            _ = unlink(tempPath)
            throw .ioError("Failed to close temporary file '\(tempPath)': \(msg)")
        }

        if rename(tempPath, dstPath) != 0 {
            let msg = String(cString: strerror(errno))
            _ = unlink(tempPath)
            throw .ioError("Failed to atomically rename '\(tempPath)' to '\(dstPath)': \(msg)")
        }

        let dirFD = open(dirPath, O_RDONLY)
        if dirFD >= 0 {
            _ = fsync(dirFD)
            _ = close(dirFD)
        }
    }

    private static func writeAllBytes(_ data: Data, toFD fd: Int32, path: String) throws(OfficeError) {
        guard !data.isEmpty else { return }
        try data.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let ptr = base.advanced(by: offset)
                let written = DarwinOrLibcWrite.writeChunk(fd: fd, ptr: ptr, count: raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    let msg = String(cString: strerror(errno))
                    throw .ioError("Failed while writing '\(path)': \(msg)")
                }
            }
        }
    }
    #endif
}

#if !os(WASI) && !canImport(WinSDK) && (canImport(Darwin) || canImport(Glibc) || canImport(Musl))
private enum DarwinOrLibcWrite {
    static func writeChunk(fd: Int32, ptr: UnsafeRawPointer, count: Int) -> Int {
        #if canImport(Darwin)
        return Darwin.write(fd, ptr, count)
        #elseif canImport(Glibc)
        return Glibc.write(fd, ptr, count)
        #elseif canImport(Musl)
        return Musl.write(fd, ptr, count)
        #endif
    }
}
#endif
