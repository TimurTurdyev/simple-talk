import COnnxRuntime
import Foundation

/// Модели ONNX внутри движка: среда выполнения, сеанс модели и тензоры. Тонкая обёртка над C API ONNX Runtime.
public enum ORT {
    static let api: OrtApi = OrtGetApiBase().pointee.GetApi(UInt32(ORT_API_VERSION))!.pointee

    /// Одна среда на процесс: её создание дорогое, а сеансы могут её делить.
    nonisolated(unsafe) static let env: OpaquePointer = {
        var env: OpaquePointer?
        try! check(api.CreateEnv!(ORT_LOGGING_LEVEL_ERROR, "simple-talk", &env))
        return env!
    }()

    nonisolated(unsafe) static let allocator: UnsafeMutablePointer<OrtAllocator> = {
        var a: UnsafeMutablePointer<OrtAllocator>?
        try! check(api.GetAllocatorWithDefaultOptions!(&a))
        return a!
    }()

    static func check(_ status: OpaquePointer?) throws {
        guard let status else { return }
        let message = String(cString: api.GetErrorMessage!(status)!)
        api.ReleaseStatus!(status)
        throw ORTError(message: message)
    }
}

public struct ORTError: LocalizedError {
    public var message: String
    public var errorDescription: String? { "модель: \(message)" }
}

/// Тензор для входа и выхода: числа и форма.
public struct Tensor: Sendable {
    public enum Values: Sendable {
        case float([Float])
        case int64([Int64])
    }

    public var values: Values
    public var shape: [Int]

    public init(_ floats: [Float], _ shape: [Int]) {
        values = .float(floats)
        self.shape = shape
    }

    public init(_ ints: [Int64], _ shape: [Int]) {
        values = .int64(ints)
        self.shape = shape
    }

    public var floats: [Float] {
        if case .float(let v) = values { return v }
        return []
    }

    public var ints: [Int64] {
        if case .int64(let v) = values { return v }
        return []
    }
}

/// Загруженная модель. Сеанс ONNX Runtime можно звать из разных потоков, но движок зовёт его из одного.
public final class Session: @unchecked Sendable {
    private let session: OpaquePointer

    /// threads 0 - сколько решит ONNX Runtime (по числу ядер); маленьким моделям хватает одного.
    public init(_ file: URL, threads: Int = 0) throws {
        let api = ORT.api
        var opts: OpaquePointer?
        try ORT.check(api.CreateSessionOptions!(&opts))
        defer { api.ReleaseSessionOptions!(opts) }
        try ORT.check(api.SetSessionGraphOptimizationLevel!(opts, ORT_ENABLE_ALL))
        if threads > 0 { try ORT.check(api.SetIntraOpNumThreads!(opts, Int32(threads))) }
        var s: OpaquePointer?
        #if os(Windows)
        let path = Array(file.path.utf16) + [0]
        try ORT.check(path.withUnsafeBufferPointer { api.CreateSession!(ORT.env, $0.baseAddress, opts, &s) })
        #else
        try ORT.check(api.CreateSession!(ORT.env, file.path, opts, &s))
        #endif
        session = s!
        inputNames = try Self.names(s!, output: false)
        outputNames = try Self.names(s!, output: true)
    }

    public let inputNames: [String]
    public let outputNames: [String]

    static func names(_ s: OpaquePointer, output: Bool) throws -> [String] {
        let api = ORT.api
        var count = 0
        try ORT.check(output ? api.SessionGetOutputCount!(s, &count) : api.SessionGetInputCount!(s, &count))
        return try (0..<count).map { i in
            var p: UnsafeMutablePointer<CChar>?
            try ORT.check(output ? api.SessionGetOutputName!(s, i, ORT.allocator, &p) : api.SessionGetInputName!(s, i, ORT.allocator, &p))
            defer { _ = api.AllocatorFree!(ORT.allocator, p) }
            return String(cString: p!)
        }
    }

    deinit {
        ORT.api.ReleaseSession!(session)
    }

    /// Прогон: входы по именам, выходы по именам в том же порядке.
    public func run(_ inputs: [(String, Tensor)], outputs: [String]) throws -> [Tensor] {
        let api = ORT.api
        var values: [OpaquePointer?] = []
        defer { for v in values { api.ReleaseValue!(v) } }
        for (_, t) in inputs {
            values.append(try Self.value(t))
        }
        var results = [OpaquePointer?](repeating: nil, count: outputs.count)
        defer { for v in results where v != nil { api.ReleaseValue!(v) } }
        let inNames = inputs.map { strdup($0.0) }
        let outNames = outputs.map { strdup($0) }
        defer {
            inNames.forEach { free($0) }
            outNames.forEach { free($0) }
        }
        var inPtrs = inNames.map { UnsafePointer<CChar>($0) }
        var outPtrs = outNames.map { UnsafePointer<CChar>($0) }
        try values.withUnsafeBufferPointer { v in
            try ORT.check(api.Run!(session, nil, &inPtrs, v.baseAddress, inputs.count, &outPtrs, outputs.count, &results))
        }
        return try results.map { try Self.tensor($0!) }
    }

    static func value(_ t: Tensor) throws -> OpaquePointer? {
        let api = ORT.api
        var shape = t.shape.map(Int64.init)
        var v: OpaquePointer?
        switch t.values {
        case .float(let data):
            try ORT.check(api.CreateTensorAsOrtValue!(ORT.allocator, &shape, shape.count, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &v))
            var p: UnsafeMutableRawPointer?
            try ORT.check(api.GetTensorMutableData!(v, &p))
            data.withUnsafeBytes { p!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        case .int64(let data):
            try ORT.check(api.CreateTensorAsOrtValue!(ORT.allocator, &shape, shape.count, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &v))
            var p: UnsafeMutableRawPointer?
            try ORT.check(api.GetTensorMutableData!(v, &p))
            data.withUnsafeBytes { p!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        return v
    }

    static func tensor(_ v: OpaquePointer) throws -> Tensor {
        let api = ORT.api
        var info: OpaquePointer?
        try ORT.check(api.GetTensorTypeAndShape!(v, &info))
        defer { api.ReleaseTensorTypeAndShapeInfo!(info) }
        var count = 0
        try ORT.check(api.GetDimensionsCount!(info, &count))
        var dims = [Int64](repeating: 0, count: count)
        try ORT.check(api.GetDimensions!(info, &dims, count))
        var type = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED
        try ORT.check(api.GetTensorElementType!(info, &type))
        var n = 0
        try ORT.check(api.GetTensorShapeElementCount!(info, &n))
        var p: UnsafeMutableRawPointer?
        try ORT.check(api.GetTensorMutableData!(v, &p))
        let shape = dims.map(Int.init)
        switch type {
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT:
            return Tensor(Array(UnsafeBufferPointer(start: p!.assumingMemoryBound(to: Float.self), count: n)), shape)
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64:
            return Tensor(Array(UnsafeBufferPointer(start: p!.assumingMemoryBound(to: Int64.self), count: n)), shape)
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32:
            let ints = UnsafeBufferPointer(start: p!.assumingMemoryBound(to: Int32.self), count: n).map(Int64.init)
            return Tensor(ints, shape)
        default:
            throw ORTError(message: "выход типа \(type.rawValue) не поддержан")
        }
    }
}
