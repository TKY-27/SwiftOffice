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

// MARK: - N-API (`napi_register_module_v1`)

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
    typealias GetBufferInfo = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafeMutablePointer<Int>?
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
    typealias GetValueDouble = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutablePointer<Double>?
    ) -> NapiStatus
    typealias CreateInt32 = @convention(c) (
        NapiEnv?, Int32, UnsafeMutablePointer<NapiValue?>?
    ) -> NapiStatus
    typealias CreateObject = @convention(c) (
        NapiEnv?, UnsafeMutablePointer<NapiValue?>?
    ) -> NapiStatus
    typealias IsExceptionPending = @convention(c) (NapiEnv?, UnsafeMutablePointer<Bool>?) -> NapiStatus
    typealias ThrowError = @convention(c) (
        NapiEnv?, UnsafePointer<CChar>?, UnsafePointer<CChar>?
    ) -> NapiStatus

    typealias Finalizer = @convention(c) (NapiEnv?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
    typealias Wrap = @convention(c) (
        NapiEnv?, NapiValue?, UnsafeMutableRawPointer?, Finalizer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
    ) -> NapiStatus
    typealias Unwrap = @convention(c) (NapiEnv?, NapiValue?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> NapiStatus
    typealias Tag = @convention(c) (NapiEnv?, NapiValue?, UnsafeRawPointer?) -> NapiStatus
    typealias CheckTag = @convention(c) (NapiEnv?, NapiValue?, UnsafeRawPointer?, UnsafeMutablePointer<Bool>?) -> NapiStatus

    let wrap: Wrap
    let unwrap: Unwrap
    let removeWrap: Unwrap
    let tag: Tag
    let checkTag: CheckTag
    let createFunction: CreateFunction
    let setNamedProperty: SetNamedProperty
    let getCbInfo: GetCbInfo
    let typeof: Typeof
    let isBuffer: IsBuffer
    let getBufferInfo: GetBufferInfo
    let createBufferCopy: CreateBufferCopy
    let getValueStringUtf8: GetValueStringUtf8
    let createStringUtf8: CreateStringUtf8
    let getValueBool: GetValueBool
    let getValueDouble: GetValueDouble
    let createInt32: CreateInt32
    let createObject: CreateObject
    let isExceptionPending: IsExceptionPending
    let throwError: ThrowError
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
            let wrap = sym("napi_wrap", as: NapiTable.Wrap.self),
            let unwrap = sym("napi_unwrap", as: NapiTable.Unwrap.self),
            let removeWrap = sym("napi_remove_wrap", as: NapiTable.Unwrap.self),
            let tag = sym("napi_type_tag_object", as: NapiTable.Tag.self),
            let checkTag = sym("napi_check_object_type_tag", as: NapiTable.CheckTag.self),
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
            let getValueDouble = sym("napi_get_value_double", as: NapiTable.GetValueDouble.self),
            let createInt32 = sym("napi_create_int32", as: NapiTable.CreateInt32.self),
            let createObject = sym("napi_create_object", as: NapiTable.CreateObject.self),
            let isExceptionPending = sym("napi_is_exception_pending", as: NapiTable.IsExceptionPending.self),
            let throwError = sym("napi_throw_error", as: NapiTable.ThrowError.self) else {
            return nil
        }

        return NapiTable(
            wrap: wrap, unwrap: unwrap, removeWrap: removeWrap, tag: tag, checkTag: checkTag,
            createFunction: createFunction,
            setNamedProperty: setNamedProperty,
            getCbInfo: getCbInfo,
            typeof: typeof,
            isBuffer: isBuffer,
            getBufferInfo: getBufferInfo,
            createBufferCopy: createBufferCopy,
            getValueStringUtf8: getValueStringUtf8,
            createStringUtf8: createStringUtf8,
            getValueBool: getValueBool,
            getValueDouble: getValueDouble,
            createInt32: createInt32,
            createObject: createObject,
            isExceptionPending: isExceptionPending,
            throwError: throwError
        )
    }
}

// MARK: - N-API Argument and Return Value Helpers

private enum NapiBridge {
    static func args(_ env: NapiEnv?, _ info: NapiCallbackInfo?, maxCount: Int, api: NapiTable) throws -> [NapiValue?] {
        var argc = maxCount
        var argv = [NapiValue?](repeating: nil, count: max(maxCount, 1))
        let status = argv.withUnsafeMutableBufferPointer { buf in
            api.getCbInfo(env, info, &argc, buf.baseAddress, nil, nil)
        }
        guard status == 0 else { throw CStatusError(code: StatusCode.system, message: "Cannot read Node arguments.") }
        return Array(argv.prefix(min(argc, maxCount)))
    }

    static func typeOf(_ env: NapiEnv?, _ val: NapiValue?, api: NapiTable) throws(CStatusError) -> NapiValueType {
        guard let val else { return .undefined }
        var raw: Int32 = 0
        guard api.typeof(env, val, &raw) == 0, let kind = NapiValueType(rawValue: raw) else {
            throw CStatusError(code: StatusCode.system, message: "Cannot read Node value type.")
        }
        return kind
    }

    static func throwJS(_ env: NapiEnv?, _ error: any Error, api: NapiTable) -> NapiValue? {
        var pending = false
        if api.isExceptionPending(env, &pending) == 0 && pending { return nil }
        let status = recordFailure(error, fallback: StatusCode.system)
        let msg = lastErrorMessage()
        let codeName = String(status)
        msg.withCString { cMsg in
            _ = codeName.withCString { cCode in
                api.throwError(env, cCode, cMsg)
            }
        }
        return nil
    }

    static func readBuffer(
        _ env: NapiEnv?,
        _ val: NapiValue?,
        label: String, maxBytes: Int,
        api: NapiTable
    ) throws(CStatusError) -> Data {
        guard let val else {
            throw CStatusError(code: StatusCode.invalidArg, message: "\(label) expects a Buffer or Uint8Array")
        }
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
                    code: StatusCode.limit,
                    message: "Input buffer (\(len) bytes) exceeds maximum archive size (\(maxBytes) bytes)."
                )
            }
            return Data(bytes: ptr, count: len)
        }
        throw CStatusError(code: StatusCode.invalidArg, message: "\(label) expects a Buffer or Uint8Array")
    }

    static func readOptionalBool(_ env: NapiEnv?, _ val: NapiValue?, api: NapiTable) throws(CStatusError) -> Bool? {
        let kind = try typeOf(env, val, api: api)
        if kind == .undefined || kind == .null { return nil }
        guard kind == .boolean else { return nil }
        var flag = false
        return api.getValueBool(env, val, &flag) == 0 ? flag : nil
    }

    static func readOptionalStringStrict(
        _ env: NapiEnv?, _ val: NapiValue?, label: String, api: NapiTable
    ) throws(CStatusError) -> String? {
        let kind = try typeOf(env, val, api: api)
        if kind == .undefined || kind == .null { return nil }
        let invalid = CStatusError(code: StatusCode.invalidArg, message: "\(label) must be a string without NUL characters.")
        guard kind == .string else { throw invalid }
        let failure = CStatusError(code: StatusCode.system, message: "Cannot read Node string.")
        var byteLen: Int = 0
        guard api.getValueStringUtf8(env, val, nil, 0, &byteLen) == 0, (0..<Int.max).contains(byteLen) else { throw failure }
        var buf = [CChar](repeating: 0, count: byteLen + 1)
        var copied: Int = 0
        let status = buf.withUnsafeMutableBufferPointer { ptr in
            api.getValueStringUtf8(env, val, ptr.baseAddress, byteLen + 1, &copied)
        }
        guard status == 0, copied == byteLen else { throw failure }
        guard !buf.prefix(copied).contains(0) else { throw invalid }
        return String(decoding: buf.prefix(copied).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func created(_ status: NapiStatus, _ value: NapiValue?, _ type: String) throws -> NapiValue {
        guard status == 0, let value else {
            throw CStatusError(code: StatusCode.system, message: "Cannot create Node \(type) (status \(status)).")
        }
        return value
    }

    static func makeString(_ env: NapiEnv?, _ text: String, api: NapiTable) throws -> NapiValue {
        var result: NapiValue?
        let status = text.withCString { api.createStringUtf8(env, $0, text.utf8.count, &result) }
        return try created(status, result, "string")
    }

    static func makeBuffer(_ env: NapiEnv?, _ data: Data, api: NapiTable) throws -> NapiValue {
        var result: NapiValue?
        let status = data.withUnsafeBytes { raw -> NapiStatus in
            api.createBufferCopy(env, raw.count, raw.baseAddress, nil, &result)
        }
        return try created(status, result, "Buffer")
    }

    static func makeInt32(_ env: NapiEnv?, _ value: Int32, api: NapiTable) throws -> NapiValue {
        var result: NapiValue?
        let status = api.createInt32(env, value, &result)
        return try created(status, result, "integer")
    }
}

/// A Node wrapper owns one retained box. remove_wrap cancels its finalizer on explicit close.
private struct NodeCall {
    let env: NapiEnv?
    let api: NapiTable
    let args: [NapiValue?]
    private static let tag: (UInt64, UInt64) = (0x18764a3062914fcc, 0xaa788a587135b0de)

    private func argument(_ i: Int) -> NapiValue? { args.indices.contains(i) ? args[i] : nil }

    private func optional(_ i: Int) throws -> String? {
        try NapiBridge.readOptionalStringStrict(env, argument(i), label: "Argument \(i)", api: api)
    }

    private func text(_ i: Int) throws -> String {
        guard let s = try optional(i) else { throw OfficeError.invalidArgument("Expected a string at argument \(i).") }
        return s
    }

    private func flag(_ i: Int) throws -> Bool {
        guard let value = try NapiBridge.readOptionalBool(env, argument(i), api: api) else {
            throw OfficeError.invalidArgument("Expected a boolean at argument \(i).")
        }
        return value
    }

    private func number(_ i: Int) throws -> Double {
        var value = 0.0
        guard let arg = argument(i), api.getValueDouble(env, arg, &value) == 0, value.isFinite else {
            throw OfficeError.invalidArgument("Expected a finite number at argument \(i).")
        }
        return value
    }

    private func index(_ i: Int) throws -> Int {
        guard let value = Int32(exactly: try number(i)) else { throw OfficeError.invalidArgument("Invalid index.") }
        return Int(value)
    }

    private func handle(_ i: Int, closing: Bool = false) throws -> DocumentBox {
        var valid = false, tag = Self.tag
        var raw: UnsafeMutableRawPointer?
        let unwrap = closing ? api.removeWrap : api.unwrap
        guard let obj = argument(i), try NapiBridge.typeOf(env, obj, api: api) == .object,
              api.checkTag(env, obj, &tag, &valid) == 0, valid,
              unwrap(env, obj, &raw) == 0, let raw else { throw OfficeError.invalidArgument("Invalid or closed document.") }
        let ref = Unmanaged<DocumentBox>.fromOpaque(raw)
        return closing ? ref.takeRetainedValue() : ref.takeUnretainedValue()
    }

    private func wrap(_ box: DocumentBox) throws -> NapiValue {
        var obj: NapiValue?, tag = Self.tag
        let ptr = Unmanaged.passRetained(box).toOpaque()
        guard api.createObject(env, &obj) == 0, let obj, api.tag(env, obj, &tag) == 0,
              api.wrap(env, obj, ptr, { _, ptr, _ in swiftofficeDocClose(ptr) }, nil, nil) == 0 else {
            swiftofficeDocClose(ptr)
            throw CStatusError(code: StatusCode.system, message: "Cannot create a Node document.")
        }
        return obj
    }

    private func options() throws -> OpenOptions {
        var opts = try OpenOptions(password: optional(2), allowMacros: flag(3))
        let json = try text(4)
        guard var limits = try? JSONDecoder().decode([String: Int64].self, from: Data(json.utf8)) else {
            throw OfficeError.invalidArgument("Expected integer security limits.")
        }
        for (name, field) in OpenOptions.fields {
            if let n = limits.removeValue(forKey: name) { try opts.set(n, for: field) }
        }
        if let name = limits.keys.first { throw OfficeError.invalidArgument("Unknown security limit '\(name)'.") }
        opts.csv = try textFileOptions(6)
        return opts
    }

    private func textFileOptions(_ i: Int) throws -> TextFileOptions? {
        try optional(i).map(TextFileOptions.init(json:))
    }

    private func count(_ value: Int) throws -> NapiValue {
        guard let n = Int32(exactly: value) else { throw OfficeError.limitExceeded("Count exceeds Int32.") }
        return try NapiBridge.makeInt32(env, n, api: api)
    }

    func run() throws -> NapiValue? {
        func string(_ value: String) throws -> NapiValue { try NapiBridge.makeString(env, value, api: api) }
        func json<T: Encodable>(_ value: T) throws -> NapiValue { try string(SwiftOfficeCoreOps.encodeJSONString(value)) }
        func buffer(_ value: Data) throws -> NapiValue { try NapiBridge.makeBuffer(env, value, api: api) }
        let op = try text(0)
        switch op {
        case "version": return try string(String(describing: SwiftOfficeVersion.current))
        case "openFile", "open", "detect", "inspect", "decrypt": return try read(op)
        case "close":
            _ = try handle(1, closing: true)
            return nil
        default: break
        }
        // A wrapped object belongs to one JS environment. Calls are synchronous.
        let box = try handle(1)
        switch op {
        case "format": return try string(box.document.format.rawValue)
        case "info": return try json(SwiftOfficeCoreOps.InfoPayload(document: box.document))
        case "validate": return try string(SwiftOfficeCoreOps.validateJSON(for: box.document, limits: box.limits))
        case "diff": return try json(box.document.diff(against: handle(2).document))
        case "placeholders": return try json(box.document.placeholders())
        case "search": return try json(box.document.search(text(2), caseSensitive: flag(3)))
        case "extract": return try string(box.extractText(markdown: flag(2), notes: flag(3)))
        case "replace": return try count(box.replace(text(2)))
        case "pageCount": return try count(box.document.pageCount())
        case "export": return try buffer(box.export(text(2), page: index(3), scale: number(4), quality: number(5)))
        case "conversionIssues": return try json(box.conversionIssues(text(2)))
        case "convertWithIssues": return try conversion(box.document)
        case "convert":
            let options = try textFileOptions(4) ?? TextFileOptions()
            return try buffer(box.document.convertData(to: text(2), password: optional(3), options: options))
        case "save": return try buffer(box.document.data(password: optional(2)))
        case "sanitize":
            let options = try SwiftOfficeCoreOps.parseSanitizeOptions(optional(2))
            return try json(box.document.sanitize(options: options, limits: box.limits))
        case "recalculate": return try json(box.recalculate(report: true))
        case "sheetNames": return try json(box.sheetNames())
        case "getCell": return try string(box.cellText(text(2), sheet: index(3)))
        case "readCell": return try json(box.readCell(text(2), sheet: index(3)))
        default:
            try setCell(op, in: box)
            return nil
        }
    }

    private func setCell(_ op: String, in box: DocumentBox) throws {
        switch op {
        case "setCellText": try box.setCell(text(2), sheet: index(3), value: .text(text(4)))
        case "setCellNumber": try box.setCell(text(2), sheet: index(3), value: .number(number(4)))
        case "setCellBool": try box.setCell(text(2), sheet: index(3), value: .boolean(flag(4)))
        case "setCellDate": try box.setCellDate(text(2), sheet: index(3), iso8601: text(4))
        case "setCellBlank": try box.setCell(text(2), sheet: index(3))
        case "setCellFormula": try box.setCell(text(2), sheet: index(3), formula: text(4))
        default: throw OfficeError.invalidArgument("Unknown document operation.")
        }
    }

    private func conversion(_ document: OfficeDocument) throws -> NapiValue {
        let options = try textFileOptions(4) ?? TextFileOptions()
        let result = try document.conversion(to: text(2), password: optional(3), options: options)
        let data = try NapiBridge.makeBuffer(env, result.data, api: api)
        let issues = try NapiBridge.makeString(env, SwiftOfficeCoreOps.encodeJSONString(result.issues), api: api)
        var object: NapiValue?
        guard api.createObject(env, &object) == 0, let object,
              api.setNamedProperty(env, object, "data", data) == 0,
              api.setNamedProperty(env, object, "issues", issues) == 0 else {
            throw CStatusError(code: StatusCode.system, message: "Cannot create Node conversion result.")
        }
        return object
    }

    private func read(_ op: String) throws -> NapiValue {
        func input(_ limits: SecurityLimits) throws -> Data {
            try NapiBridge.readBuffer(env, argument(1), label: "Input", maxBytes: limits.maxArchiveSize, api: api)
        }
        if op == "decrypt" {
            return try NapiBridge.makeBuffer(env, OOXMLCrypto.decrypt(input(.standard), password: text(2)), api: api)
        }
        let opts = try options()
        if op == "openFile" { return try wrap(opts.openFile(text(1))) }
        let data = try input(opts.limits)
        if op == "detect" { return try NapiBridge.makeString(env, opts.detect(data), api: api) }
        if op == "inspect" {
            return try NapiBridge.makeString(env, SwiftOfficeCoreOps.encodeJSONString(opts.inspect(data)), api: api)
        }
        return try wrap(opts.open(data, filename: optional(5)))
    }
}

private func napiCall(_ env: NapiEnv?, _ info: NapiCallbackInfo?) -> NapiValue? {
    guard let api = NapiSymbolCache.shared.table() else { return nil }
    return withCEntryPoint {
        do {
            let args = try NapiBridge.args(env, info, maxCount: 7, api: api)
            return try NodeCall(env: env, api: api, args: args).run()
        } catch {
            return NapiBridge.throwJS(env, error, api: api)
        }
    }
}

@_cdecl("napi_register_module_v1")
public func swiftofficeNapiRegister(
    _ env: UnsafeMutableRawPointer?, _ exports: UnsafeMutableRawPointer?
) -> UnsafeMutableRawPointer? {
    var function: NapiValue?
    guard let api = NapiSymbolCache.shared.table() else { return nil }
    guard api.createFunction(env, "call", -1, napiCall, nil, &function) == 0, let function,
          api.setNamedProperty(env, exports, "call", function) == 0 else {
        let failure = CStatusError(code: StatusCode.system, message: "Cannot register SwiftOffice Node module.")
        return NapiBridge.throwJS(env, failure, api: api)
    }
    return exports
}
#endif
