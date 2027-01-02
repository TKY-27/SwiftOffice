import Foundation

extension OOXMLCrypto {
    /// `data` without its encryption. Data that is not encrypted, or no password, returns `data` itself.
    package static func open(_ data: Data, password: String?, limits: SecurityLimits) throws(OfficeError) -> Data {
        guard let password, !password.isEmpty, isEncryptedOOXML(data, limits: limits) else { return data }
        return try decrypt(data, password: password, limits: limits)
    }

    /// `data` encrypted with `password`, or `data` itself if there is none.
    package static func protect(
        _ data: Data, password: String?, limits: SecurityLimits = .default
    ) throws(OfficeError) -> Data {
        guard let password else { return data }
        // Saving a file unprotected although a password was asked for would be worse than failing.
        guard !password.isEmpty else { throw .invalidArgument("An empty password cannot protect a file") }
        return try encrypt(data, password: password, limits: limits)
    }
}
