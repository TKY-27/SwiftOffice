import Foundation

/// What all formats think of the address of a link.
package enum LinkSafety {
    private static let exportSchemes: Set<String> = ["http", "https", "mailto", "tel"]

    /// Schemes that run something or open a local or network file. So do all that start with `ms-`.
    private static let unsafeSchemes: Set<String> = [
        "file", "smb", "cifs", "javascript", "vbscript", "data",
        "search-ms", "mhtml", "jar", "mk", "its", "res", "hcp", "shell"
    ]

    /// Applications ignore spaces and control characters in an address, so they cannot hide a scheme.
    package static func withoutSpaces(_ address: String) -> String {
        String(String.UnicodeScalarView(address.unicodeScalars.filter {
            $0.value > 0x20 && $0.value != 0x7F && !CharacterSet.whitespacesAndNewlines.contains($0)
        }))
    }

    /// `\\server\share`, `//server/share` or `C:\folder`.
    package static func isFilePath(_ address: String) -> Bool {
        let bytes = Array(withoutSpaces(address).utf8.prefix(3))
        func isSlash(_ index: Int) -> Bool { bytes.count > index && (bytes[index] == 0x5C || bytes[index] == 0x2F) }
        if isSlash(0), isSlash(1) { return true }
        return bytes.count == 3 && (0x61...0x7A).contains(bytes[0] | 0x20) && bytes[1] == 0x3A && isSlash(2)
    }

    /// In lower case. `nil` for an address without one, such as `folder/file.docx`.
    package static func scheme(of address: String) -> String? {
        let address = withoutSpaces(address)
        guard let colon = address.firstIndex(of: ":") else { return nil }
        let scheme = address[..<colon].lowercased()
        let isName = scheme.unicodeScalars.allSatisfy {
            (0x61...0x7A).contains($0.value) || (0x30...0x39).contains($0.value) || "+-.".unicodeScalars.contains($0)
        }
        return isName && !scheme.isEmpty ? scheme : nil
    }

    /// Opening the link can run something or reach a file. `validate()` warns about it in every format.
    package static func isUnsafe(_ address: String) -> Bool {
        if isFilePath(address) { return true }
        guard let scheme = scheme(of: address) else { return false }
        return unsafeSchemes.contains(scheme) || scheme.hasPrefix("ms-")
    }

    /// The address as pages, HTML and Markdown may contain it, or `nil` if they must not. A web address needs a host.
    package static func exportAddress(_ address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = scheme(of: trimmed), exportSchemes.contains(scheme) else { return nil }
        if scheme == "http" || scheme == "https" {
            let rest = withoutSpaces(trimmed).dropFirst(scheme.count + 1)
            guard rest.hasPrefix("//"), let host = rest.dropFirst(2).first, host != "/" else { return nil }
        }
        let hasSpaces = trimmed.unicodeScalars.contains { $0.value <= 0x20 || $0.value == 0x7F }
        if !hasSpaces, URL(string: trimmed) != nil { return trimmed }
        // Escapes that are there already stay as they are.
        return trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(CharacterSet(charactersIn: "%#")))
            .flatMap { URL(string: $0) == nil ? nil : $0 }
    }

    /// The address for a link in PDF, SVG and HTML, in ASCII: PDF has no other characters there, and viewers read them wrong.
    package static func pageAddress(_ address: String) -> String? {
        exportAddress(address).map { address in
            address.utf8.reduce(into: "") { result, byte in
                result += byte < 0x80 ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
            }
        }
    }
}
