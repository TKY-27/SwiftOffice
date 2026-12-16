#if !os(WASI)
#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import SwiftOffice
import SwiftOfficeCore

// MARK: - Dynamic Runtime-Resolved N-API (`napi_register_module_v1`)

typealias NapiEnv = UnsafeMutableRawPointer
typealias NapiValue = UnsafeMutableRawPointer
typealias NapiCallbackInfo = UnsafeMutableRawPointer
typealias NapiStatus = Int32
typealias NapiCallback = @convention(c) (NapiEnv?, NapiCallbackInfo?) -> NapiValue?

private enum NapiValueType: Int32 {
    case undefined = 0
    case null = 1
    case boolean = 2
    case number = 3
    case string = 4
    case symbol = 5
    case object = 6
    case function = 7
    case external = 8
    case bigint = 9
}

private struct NapiTable {
    typealias CreateFunction = @convention(c) (
        NapiEnv?, UnsafePointer<CChar>?, Int, NapiCallback?, UnsafeMutableRawPointer?, UnsafeMutablePointer<NapiValue?>?
    ) -> NapiStatus
    typealias SetNamedProperty = @convention(c) (
        NapiEnv?, NapiValue?, UnsafePointer<CChar>?, NapiValue?
    ) -> NapiStatus
    typealias GetCbInfo = @convention(c) (
        NapiEnv?, NapiCallbackInfo?, UnsafeMutablePointer<Int>?, UnsafeMutablePointer<NapiValue?>?,
        UnsafeMutablePointer<NapiValue?>?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    ) -> NapiStatus
    typealias Typeof = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<Int32>?
    ) -> NapiStatus
    typealias IsBuffer = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<Bool>?
    ) -> NapiStatus
    typealias IsTypedArray = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<Bool>?
    ) -> NapiStatus
    typealias GetBufferInfo = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafeMutablePointer<Int>?
    ) -> NapiStatus
    typealias GetTypedArrayInfo = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<Int32>?, UnsafeMutablePointer<Int>?,
        UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafeMutablePointer<NapiValue?>?, UnsafeMutablePointer<Int>?
    ) -> NapiStatus
    typealias CreateBufferCopy = @convention(c) (
        NapiEnv?, Int, UnsafeRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafeMutablePointer<NapiValue?>?
    ) -> NapiStatus
    typealias GetValueStringUtf8 = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<CChar>?, Int, UnsafeMutablePointer<Int>?
    ) -> NapiStatus
    typealias CreateStringUtf8 = @convention(c) (
        NapiEnv?, UnsafePointer<CChar>?, Int, UnsafeMutablePointer<NapiValue?>?
    ) -> NapiStatus
    typealias GetValueBool = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<Bool>?
    ) -> NapiStatus
    typealias GetValueInt32 = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<Int32>?
    ) -> NapiStatus
    typealias GetValueUint32 = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<UInt32>?
    ) -> NapiStatus
    typealias GetValueDouble = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<Double>?
    ) -> NapiStatus
    typealias CreateInt32 = @convention(c) (
        NapiEnv?, Int32, UnsafeMutablePointer<NapiValue?>?
    ) -> NapiStatus
    typealias CreateObject = @convention(c) (
        NapiEnv?, UnsafeMutablePointer<NapiValue?>?
    ) -> NapiStatus
    typealias ThrowError = @convention(c) (
        NapiEnv?, UnsafePointer<CChar>?, UnsafePointer<CChar>?
    ) -> NapiStatus

    let createFunction: CreateFunction
    let setNamedProperty: SetNamedProperty
    let getCbInfo: GetCbInfo
    let typeof: Typeof
    let isBuffer: IsBuffer
    let isTypedArray: IsTypedArray?
    let getBufferInfo: GetBufferInfo
    let getTypedArrayInfo: GetTypedArrayInfo?
    let createBufferCopy: CreateBufferCopy
    let getValueStringUtf8: GetValueStringUtf8
    let createStringUtf8: CreateStringUtf8
    let getValueBool: GetValueBool
    let getValueInt32: GetValueInt32
    let getValueUint32: GetValueUint32
    let getValueDouble: GetValueDouble
    let createInt32: CreateInt32
    let createObject: CreateObject
    let throwError: ThrowError
    let throwTypeError: ThrowError?
}

private final class NapiSymbolCache: @unchecked Sendable {
    static let shared = NapiSymbolCache()

    private let lock = NSLock()
    private var cached: NapiTable?

    func table() -> NapiTable? {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let loaded = Self.resolveSymbols()
        cached = loaded
        return loaded
    }

    private static func loadRawSymbol(_ name: String, handle: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
        #if os(Windows)
        let moduleNames: [String?] = [nil, "node.exe", "node.dll", "libnode.dll"]
        return name.withCString { cName in
            for modName in moduleNames {
                let mod: HMODULE? = if let modName {
                    modName.withCString { GetModuleHandleA($0) }
                } else {
                    GetModuleHandleA(nil)
                }
                if let mod, let proc = GetProcAddress(mod, cName) {
                    return unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
                }
            }
            return nil
        }
        #else
        guard let handle else { return nil }
        return name.withCString { cName in dlsym(handle, cName) }
        #endif
    }

    private static func resolveSymbols() -> NapiTable? {
        #if os(Windows)
        let handle: UnsafeMutableRawPointer? = nil
        #else
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        #endif

        func sym<T>(_ name: String, as _: T.Type) -> T? {
            guard let ptr = loadRawSymbol(name, handle: handle) else { return nil }
            return unsafeBitCast(ptr, to: T.self)
        }

        guard
            let createFunction = sym("napi_create_function", as: NapiTable.CreateFunction.self),
            let setNamedProperty = sym("napi_set_named_property", as: NapiTable.SetNamedProperty.self),
            let getCbInfo = sym("napi_get_cb_info", as: NapiTable.GetCbInfo.self),
            let typeof = sym("napi_typeof", as: NapiTable.Typeof.self),
            let isBuffer = sym("napi_is_buffer", as: NapiTable.IsBuffer.self),
            let getBufferInfo = sym("napi_get_buffer_info", as: NapiTable.GetBufferInfo.self),
            let createBufferCopy = sym("napi_create_buffer_copy", as: NapiTable.CreateBufferCopy.self),
            let getValueStringUtf8 = sym("napi_get_value_string_utf8", as: NapiTable.GetValueStringUtf8.self),
            let createStringUtf8 = sym("napi_create_string_utf8", as: NapiTable.CreateStringUtf8.self),
            let getValueBool = sym("napi_get_value_bool", as: NapiTable.GetValueBool.self),
            let getValueInt32 = sym("napi_get_value_int32", as: NapiTable.GetValueInt32.self),
            let getValueUint32 = sym("napi_get_value_uint32", as: NapiTable.GetValueUint32.self),
            let getValueDouble = sym("napi_get_value_double", as: NapiTable.GetValueDouble.self),
            let createInt32 = sym("napi_create_int32", as: NapiTable.CreateInt32.self),
            let createObject = sym("napi_create_object", as: NapiTable.CreateObject.self),
            let throwError = sym("napi_throw_error", as: NapiTable.ThrowError.self) else {
            return nil
        }

        return NapiTable(
            createFunction: createFunction,
            setNamedProperty: setNamedProperty,
            getCbInfo: getCbInfo,
            typeof: typeof,
            isBuffer: isBuffer,
            isTypedArray: sym("napi_is_typedarray", as: NapiTable.IsTypedArray.self),
            getBufferInfo: getBufferInfo,
            getTypedArrayInfo: sym("napi_get_typedarray_info", as: NapiTable.GetTypedArrayInfo.self),
            createBufferCopy: createBufferCopy,
            getValueStringUtf8: getValueStringUtf8,
            createStringUtf8: createStringUtf8,
            getValueBool: getValueBool,
            getValueInt32: getValueInt32,
            getValueUint32: getValueUint32,
            getValueDouble: getValueDouble,
            createInt32: createInt32,
            createObject: createObject,
            throwError: throwError,
            throwTypeError: sym("napi_throw_type_error", as: NapiTable.ThrowError.self)
        )
    }
}

// MARK: - N-API Argument & Return Value Helpers

private enum NapiBridge {
    static func args(_ env: NapiEnv?, _ info: NapiCallbackInfo?, maxCount: Int, api: NapiTable) -> [NapiValue?] {
        var argc = maxCount
        var argv = [NapiValue?](repeating: nil, count: max(maxCount, 1))
        _ = argv.withUnsafeMutableBufferPointer { buf in
            api.getCbInfo(env, info, &argc, buf.baseAddress, nil, nil)
        }
        return Array(argv.prefix(min(argc, maxCount)))
    }

    static func typeOf(_ env: NapiEnv?, _ val: NapiValue?, api: NapiTable) -> NapiValueType {
        guard let val else { return .undefined }
        var raw: Int32 = 0
        guard api.typeof(env, val, &raw) == 0, let kind = NapiValueType(rawValue: raw) else {
            return .undefined
        }
        return kind
    }

    static func errorCodeName(for status: Int32) -> String {
        switch status {
        case StatusCode.invalidArg: return "SWIFTOFFICE_ERR_INVALID_ARG"
        case StatusCode.ioFailure: return "SWIFTOFFICE_ERR_IO"
        case StatusCode.parseFailure: return "SWIFTOFFICE_ERR_PARSE"
        case StatusCode.encryptedFailure: return "SWIFTOFFICE_ERR_ENCRYPTED"
        case StatusCode.securityFailure: return "SWIFTOFFICE_ERR_SECURITY"
        case StatusCode.renderFailure: return "SWIFTOFFICE_ERR_RENDER"
        case StatusCode.validationFailure: return "SWIFTOFFICE_ERR_VALIDATION"
        default: return "SWIFTOFFICE_ERR"
        }
    }

    static func throwJS(_ env: NapiEnv?, _ error: any Error, api: NapiTable) -> NapiValue? {
        let status = recordFailure(error, fallback: StatusCode.parseFailure)
        let msg = lastErrorMessage()
        let codeName = errorCodeName(for: status)
        msg.withCString { cMsg in
            _ = codeName.withCString { cCode in
                api.throwError(env, cCode, cMsg)
            }
        }
        return nil
    }

    static func throwMsg(_ env: NapiEnv?, _ message: String, api: NapiTable) -> NapiValue? {
        setLastError(message)
        message.withCString { cMsg in
            _ = "SWIFTOFFICE_ERR_INVALID_ARG".withCString { cCode in
                if let throwType = api.throwTypeError {
                    return throwType(env, cCode, cMsg)
                }
                return api.throwError(env, cCode, cMsg)
            }
        }
        return nil
    }

    static func readBuffer(
        _ env: NapiEnv?,
        _ val: NapiValue?,
        label: String,
        api: NapiTable
    ) throws(CStatusError) -> Data {
        guard let val else {
            throw CStatusError(code: StatusCode.invalidArg, message: "\(label) expects a Buffer or Uint8Array")
        }
        let maxBytes = SecurityLimits.standard.maxArchiveSize
        var isBuf = false
        if api.isBuffer(env, val, &isBuf) == 0 && isBuf {
            var ptr: UnsafeMutableRawPointer?
            var len: Int = 0
            guard api.getBufferInfo(env, val, &ptr, &len) == 0, len >= 0 else {
                throw CStatusError(code: StatusCode.invalidArg, message: "\(label) received an invalid Buffer")
            }
            if len == 0 { return Data() }
            guard let ptr else {
                throw CStatusError(code: StatusCode.invalidArg, message: "\(label) received a NULL Buffer pointer")
            }
            guard len <= maxBytes else {
                throw CStatusError(
                    code: StatusCode.securityFailure,
                    message: "Input buffer (\(len) bytes) exceeds maximum archive size (\(maxBytes) bytes)."
                )
            }
            return Data(bytes: ptr, count: len)
        }
        var isTA = false
        if let checkTA = api.isTypedArray, let getTA = api.getTypedArrayInfo,
           checkTA(env, val, &isTA) == 0 && isTA {
            var taType: Int32 = 0
            var length: Int = 0
            var dataPtr: UnsafeMutableRawPointer?
            var arrayBuf: NapiValue?
            var byteOffset: Int = 0
            guard getTA(env, val, &taType, &length, &dataPtr, &arrayBuf, &byteOffset) == 0, length >= 0 else {
                throw CStatusError(code: StatusCode.invalidArg, message: "\(label) received an invalid TypedArray")
            }
            // Only 1-byte TypedArrays are valid byte buffers: Int8Array (0), Uint8Array (1), Uint8ClampedArray (2).
            // Note: In Node-API, `dataPtr` returned by `napi_get_typedarray_info` already includes `byteOffset`.
            guard taType == 0 || taType == 1 || taType == 2 else {
                throw CStatusError(
                    code: StatusCode.invalidArg,
                    message: "\(label) expects a 1-byte Buffer or Uint8Array"
                )
            }
            if length == 0 { return Data() }
            guard let dataPtr else {
                throw CStatusError(code: StatusCode.invalidArg, message: "\(label) received a NULL TypedArray pointer")
            }
            guard length <= maxBytes else {
                throw CStatusError(
                    code: StatusCode.securityFailure,
                    message: "Input buffer (\(length) bytes) exceeds maximum archive size (\(maxBytes) bytes)."
                )
            }
            return Data(bytes: dataPtr, count: length)
        }
        throw CStatusError(code: StatusCode.invalidArg, message: "\(label) expects a Buffer or Uint8Array")
    }

    static func readOptionalBool(_ env: NapiEnv?, _ val: NapiValue?, api: NapiTable) -> Bool? {
        let kind = typeOf(env, val, api: api)
        if kind == .undefined || kind == .null { return nil }
        guard kind == .boolean else { return nil }
        var flag = false
        return api.getValueBool(env, val, &flag) == 0 ? flag : nil
    }

    static func readOptionalString(_ env: NapiEnv?, _ val: NapiValue?, api: NapiTable) -> String? {
        let kind = typeOf(env, val, api: api)
        guard kind == .string else { return nil }
        var byteLen: Int = 0
        guard api.getValueStringUtf8(env, val, nil, 0, &byteLen) == 0 else { return nil }
        var buf = [CChar](repeating: 0, count: byteLen + 1)
        var copied: Int = 0
        let status = buf.withUnsafeMutableBufferPointer { ptr in
            api.getValueStringUtf8(env, val, ptr.baseAddress, byteLen + 1, &copied)
        }
        guard status == 0 else { return nil }
        let utf8 = buf.prefix(copied).map { UInt8(bitPattern: $0) }
        return String(decoding: utf8, as: UTF8.self)
    }

    static func readBool(_ env: NapiEnv?, _ val: NapiValue?, default fallback: Bool, api: NapiTable) -> Bool {
        guard typeOf(env, val, api: api) == .boolean else { return fallback }
        var flag = fallback
        return api.getValueBool(env, val, &flag) == 0 ? flag : fallback
    }

    static func readValidatedInt32(
        _ env: NapiEnv?,
        _ val: NapiValue?,
        default fallback: Int32,
        label: String,
        api: NapiTable
    ) throws(CStatusError) -> Int32 {
        let kind = typeOf(env, val, api: api)
        if kind == .undefined || kind == .null { return fallback }
        guard kind == .number else {
            throw CStatusError(code: StatusCode.invalidArg, message: "\(label) must be a finite 32-bit integer.")
        }
        var dbl: Double = .nan
        guard api.getValueDouble(env, val, &dbl) == 0,
              dbl.isFinite,
              dbl.rounded(.towardZero) == dbl,
              dbl >= Double(Int32.min),
              dbl <= Double(Int32.max) else {
            throw CStatusError(code: StatusCode.invalidArg, message: "\(label) must be a finite 32-bit integer.")
        }
        return Int32(dbl)
    }

    static func readValidatedDouble(
        _ env: NapiEnv?,
        _ val: NapiValue?,
        default fallback: Double,
        label: String,
        api: NapiTable
    ) throws(CStatusError) -> Double {
        let kind = typeOf(env, val, api: api)
        if kind == .undefined || kind == .null { return fallback }
        guard kind == .number else {
            throw CStatusError(code: StatusCode.invalidArg, message: "\(label) must be a finite number.")
        }
        var num = fallback
        guard api.getValueDouble(env, val, &num) == 0, num.isFinite else {
            throw CStatusError(code: StatusCode.invalidArg, message: "\(label) must be a finite number.")
        }
        return num
    }

    static func makeString(_ env: NapiEnv?, _ text: String, api: NapiTable) -> NapiValue? {
        let utf8 = Array(text.utf8)
        var result: NapiValue?
        let status = utf8.withUnsafeBytes { raw -> NapiStatus in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: CChar.self)
            return api.createStringUtf8(env, ptr, utf8.count, &result)
        }
        return status == 0 ? result : nil
    }

    static func makeBuffer(_ env: NapiEnv?, _ data: Data, api: NapiTable) -> NapiValue? {
        var result: NapiValue?
        let status = data.withUnsafeBytes { raw -> NapiStatus in
            api.createBufferCopy(env, raw.count, raw.baseAddress, nil, &result)
        }
        return status == 0 ? result : nil
    }

    static func makeInt32(_ env: NapiEnv?, _ value: Int32, api: NapiTable) -> NapiValue? {
        var result: NapiValue?
        return api.createInt32(env, value, &result) == 0 ? result : nil
    }
}

// MARK: - N-API Exported Callbacks

private func napiVersion(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    guard let api = NapiSymbolCache.shared.table() else { return nil }
    return NapiBridge.makeString(env, "1.0.0", api: api)
}

private func napiDetectFormat(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 3, api: api)
        let pwd = argv.count > 1 ? NapiBridge.readOptionalString(env, argv[1], api: api) : nil
        let allowMacros = argv.count > 2 ? NapiBridge.readBool(env, argv[2], default: true, api: api) : true
        do {
            let data = try NapiBridge.readBuffer(env, argv.first ?? nil, label: "detectFormat", api: api)
            let detected = try SwiftOfficeCoreOps.detectFormat(data: data, password: pwd, allowMacros: allowMacros)
            return NapiBridge.makeString(env, detected, api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiInspect(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 2, api: api)
        let pwd = argv.count > 1 ? NapiBridge.readOptionalString(env, argv[1], api: api) : nil
        do {
            let data = try NapiBridge.readBuffer(env, argv.first ?? nil, label: "inspect", api: api)
            let report = try OfficeDocument.inspect(data: data, password: pwd)
            return NapiBridge.makeString(env, try SwiftOfficeCoreOps.encodeJSONString(report), api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiInfo(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 3, api: api)
        let pwd = argv.count > 1 ? NapiBridge.readOptionalString(env, argv[1], api: api) : nil
        let allowMacros = argv.count > 2 ? NapiBridge.readBool(env, argv[2], default: false, api: api) : false
        do {
            let data = try NapiBridge.readBuffer(env, argv.first ?? nil, label: "info", api: api)
            let doc = try OfficeDocument(data: data, password: pwd, allowMacroAndTemplateVariants: allowMacros)
            return NapiBridge.makeString(env, try SwiftOfficeCoreOps.summaryJSON(for: doc, byteSize: data.count), api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiValidate(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 3, api: api)
        let pwd = argv.count > 1 ? NapiBridge.readOptionalString(env, argv[1], api: api) : nil
        let allowMacros = argv.count > 2 ? NapiBridge.readBool(env, argv[2], default: false, api: api) : false
        do {
            let data = try NapiBridge.readBuffer(env, argv.first ?? nil, label: "validate", api: api)
            let doc = try OfficeDocument(data: data, password: pwd, allowMacroAndTemplateVariants: allowMacros)
            return NapiBridge.makeString(env, try SwiftOfficeCoreOps.validateJSON(for: doc), api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiExtractText(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 5, api: api)
        let pwd = argv.count > 1 ? NapiBridge.readOptionalString(env, argv[1], api: api) : nil
        let asMarkdown = argv.count > 2 ? NapiBridge.readBool(env, argv[2], default: false, api: api) : false
        let includeNotes = argv.count > 3 ? NapiBridge.readBool(env, argv[3], default: true, api: api) : true
        let allowMacros = argv.count > 4 ? NapiBridge.readBool(env, argv[4], default: false, api: api) : false
        do {
            let data = try NapiBridge.readBuffer(env, argv.first ?? nil, label: "extractText", api: api)
            let doc = try OfficeDocument(data: data, password: pwd, allowMacroAndTemplateVariants: allowMacros)
            let text = asMarkdown ? doc.markdown(includeNotes: includeNotes) : doc.plainText(includeNotes: includeNotes)
            return NapiBridge.makeString(env, text, api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiExportDocument(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 6, api: api)
        let fmt = (argv.count > 1 ? NapiBridge.readOptionalString(env, argv[1], api: api) : nil) ?? "pdf"
        let pwd = argv.count > 2 ? NapiBridge.readOptionalString(env, argv[2], api: api) : nil
        let allowMacros = argv.count > 5 ? NapiBridge.readBool(env, argv[5], default: false, api: api) : false
        do {
            let data = try NapiBridge.readBuffer(env, argv.first ?? nil, label: "exportDocument", api: api)
            let pageIdx = argv.count > 3
                ? Int(try NapiBridge.readValidatedInt32(env, argv[3], default: -1, label: "page", api: api))
                : -1
            let scale = argv.count > 4
                ? try NapiBridge.readValidatedDouble(env, argv[4], default: 2.0, label: "scale", api: api)
                : 2.0
            let doc = try OfficeDocument(data: data, password: pwd, allowMacroAndTemplateVariants: allowMacros)
            let exported = try SwiftOfficeCoreOps.exportDocument(doc, formatRaw: fmt, pageIndex: pageIdx, scale: scale)
            return NapiBridge.makeBuffer(env, exported, api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiConvertDocument(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 5, api: api)
        guard let targetFmt = argv.count > 1 ? NapiBridge.readOptionalString(env, argv[1], api: api) : nil else {
            return NapiBridge.throwMsg(env, "convertDocument expects (Buffer, targetFormat)", api: api)
        }
        let inPwd = argv.count > 2 ? NapiBridge.readOptionalString(env, argv[2], api: api) : nil
        let outPwd = argv.count > 3 ? NapiBridge.readOptionalString(env, argv[3], api: api) : nil
        let allowMacros = argv.count > 4 ? NapiBridge.readBool(env, argv[4], default: false, api: api) : false
        do {
            let data = try NapiBridge.readBuffer(env, argv.first ?? nil, label: "convertDocument", api: api)
            let doc = try OfficeDocument(data: data, password: inPwd, allowMacroAndTemplateVariants: allowMacros)
            let converted = try doc.convertData(to: targetFmt, password: outPwd)
            return NapiBridge.makeBuffer(env, converted, api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiSanitizeDocument(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 4, api: api)
        let profile = argv.count > 1 ? NapiBridge.readOptionalString(env, argv[1], api: api) : nil
        let pwd = argv.count > 2 ? NapiBridge.readOptionalString(env, argv[2], api: api) : nil
        do {
            let data = try NapiBridge.readBuffer(env, argv.first ?? nil, label: "sanitizeDocument", api: api)
            let opts = try SwiftOfficeCoreOps.parseSanitizeOptions(profile)
            let explicitAllow: Bool? = argv.count > 3 ? NapiBridge.readOptionalBool(env, argv[3], api: api) : nil
            let allowMacros = explicitAllow ?? opts.cleanRoomRebuild
            var doc = try OfficeDocument(data: data, password: pwd, allowMacroAndTemplateVariants: allowMacros)
            let report = doc.sanitize(options: opts)
            let cleanBytes = try doc.data()
            let reportJSON = try SwiftOfficeCoreOps.encodeJSONString(report)

            var obj: NapiValue?
            guard api.createObject(env, &obj) == 0,
                  let bufVal = NapiBridge.makeBuffer(env, cleanBytes, api: api),
                  let repVal = NapiBridge.makeString(env, reportJSON, api: api) else {
                return nil
            }
            _ = "data".withCString { api.setNamedProperty(env, obj, $0, bufVal) }
            _ = "reportJson".withCString { api.setNamedProperty(env, obj, $0, repVal) }
            return obj
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiDiffDocuments(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 4, api: api)
        guard argv.count >= 2 else {
            return NapiBridge.throwMsg(env, "diffDocuments expects (lhsBuffer, rhsBuffer)", api: api)
        }
        let pwd = argv.count > 2 ? NapiBridge.readOptionalString(env, argv[2], api: api) : nil
        let allowMacros = argv.count > 3 ? NapiBridge.readBool(env, argv[3], default: false, api: api) : false
        do {
            let lhsData = try NapiBridge.readBuffer(env, argv[0], label: "diffDocuments", api: api)
            let rhsData = try NapiBridge.readBuffer(env, argv[1], label: "diffDocuments", api: api)
            let lhsDoc = try OfficeDocument(data: lhsData, password: pwd, allowMacroAndTemplateVariants: allowMacros)
            let rhsDoc = try OfficeDocument(data: rhsData, password: pwd, allowMacroAndTemplateVariants: allowMacros)
            let diff = lhsDoc.diff(against: rhsDoc)
            return NapiBridge.makeString(env, try SwiftOfficeCoreOps.encodeJSONString(diff), api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiRecalculateWorkbook(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 3, api: api)
        let pwd = argv.count > 1 ? NapiBridge.readOptionalString(env, argv[1], api: api) : nil
        let allowMacros = argv.count > 2 ? NapiBridge.readBool(env, argv[2], default: false, api: api) : false
        do {
            let data = try NapiBridge.readBuffer(env, argv.first ?? nil, label: "recalculateWorkbook", api: api)
            var doc = try OfficeDocument(data: data, password: pwd, allowMacroAndTemplateVariants: allowMacros)
            guard case .spreadsheet = doc else {
                throw CStatusError(code: StatusCode.invalidArg, message: "Document is not an XLSX spreadsheet.")
            }
            doc.recalculate()
            return NapiBridge.makeBuffer(env, try doc.data(), api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiReplaceText(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 4, api: api)
        guard argv.count >= 2,
              let jsonText = NapiBridge.readOptionalString(env, argv[1], api: api) else {
            return NapiBridge.throwMsg(env, "replaceText expects (Buffer, replacementsJson)", api: api)
        }
        let pwd = argv.count > 2 ? NapiBridge.readOptionalString(env, argv[2], api: api) : nil
        let allowMacros = argv.count > 3 ? NapiBridge.readBool(env, argv[3], default: false, api: api) : false
        do {
            let data = try NapiBridge.readBuffer(env, argv[0], label: "replaceText", api: api)
            let map = try SwiftOfficeCoreOps.parseReplacementsJSON(jsonText)
            var doc = try OfficeDocument(data: data, password: pwd, allowMacroAndTemplateVariants: allowMacros)
            let count = doc.replaceText(map)
            doc.recalculate()
            let saved = try doc.data()

            var obj: NapiValue?
            guard api.createObject(env, &obj) == 0,
                  let bufVal = NapiBridge.makeBuffer(env, saved, api: api),
                  let countVal = NapiBridge.makeInt32(env, Int32(clamping: count), api: api) else {
                return nil
            }
            _ = "data".withCString { api.setNamedProperty(env, obj, $0, bufVal) }
            _ = "count".withCString { api.setNamedProperty(env, obj, $0, countVal) }
            return obj
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiEncryptDocument(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 3, api: api)
        guard argv.count >= 2,
              let pwd = NapiBridge.readOptionalString(env, argv[1], api: api), !pwd.isEmpty else {
            return NapiBridge.throwMsg(env, "encryptDocument expects (Buffer, nonEmptyPassword)", api: api)
        }
        let allowMacros = argv.count > 2 ? NapiBridge.readBool(env, argv[2], default: false, api: api) : false
        do {
            let data = try NapiBridge.readBuffer(env, argv[0], label: "encryptDocument", api: api)
            let doc = try OfficeDocument(data: data, allowMacroAndTemplateVariants: allowMacros)
            return NapiBridge.makeBuffer(env, try doc.data(password: pwd), api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

private func napiDecryptDocument(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    withCEntryPoint {
        guard let api = NapiSymbolCache.shared.table() else { return nil }
        let argv = NapiBridge.args(env, info, maxCount: 3, api: api)
        guard argv.count >= 2,
              let pwd = NapiBridge.readOptionalString(env, argv[1], api: api) else {
            return NapiBridge.throwMsg(env, "decryptDocument expects (Buffer, password)", api: api)
        }
        let allowMacros = argv.count > 2 ? NapiBridge.readBool(env, argv[2], default: false, api: api) : false
        do {
            let data = try NapiBridge.readBuffer(env, argv[0], label: "decryptDocument", api: api)
            let decrypted = try OOXMLCrypto.decrypt(data, password: pwd)
            _ = try OfficeDocument(data: decrypted, allowMacroAndTemplateVariants: allowMacros)
            return NapiBridge.makeBuffer(env, decrypted, api: api)
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

@_cdecl("napi_register_module_v1")
public func swiftofficeNapiRegister(
    _ env: UnsafeMutableRawPointer?,
    _ exports: UnsafeMutableRawPointer?
) -> UnsafeMutableRawPointer? {
    guard let env, let exports, let api = NapiSymbolCache.shared.table() else {
        return exports
    }

    let bindings: [(String, NapiCallback)] = [
        ("version", napiVersion),
        ("detectFormat", napiDetectFormat),
        ("inspect", napiInspect),
        ("info", napiInfo),
        ("validate", napiValidate),
        ("extractText", napiExtractText),
        ("exportDocument", napiExportDocument),
        ("convertDocument", napiConvertDocument),
        ("sanitizeDocument", napiSanitizeDocument),
        ("diffDocuments", napiDiffDocuments),
        ("recalculateWorkbook", napiRecalculateWorkbook),
        ("replaceText", napiReplaceText),
        ("encryptDocument", napiEncryptDocument),
        ("decryptDocument", napiDecryptDocument)
    ]

    for (name, callback) in bindings {
        name.withCString { cName in
            var fnVal: NapiValue?
            if api.createFunction(env, cName, -1, callback, nil, &fnVal) == 0, let fnVal {
                _ = api.setNamedProperty(env, exports, cName, fnVal)
            }
        }
    }
    return exports
}
#endif
