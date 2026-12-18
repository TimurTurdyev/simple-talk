#if !canImport(os)
import Foundation

public struct Logger: Sendable {
    public init(subsystem: String, category: String) {}
    public func info(_ m: LogText) {}
    public func debug(_ m: LogText) {}
    public func notice(_ m: LogText) {}
    // Без консоли stderr не открыт: try?, иначе запись роняет программу.
    public func warning(_ m: LogText) { try? FileHandle.standardError.write(contentsOf: Data((m.text + "\n").utf8)) }
    public func error(_ m: LogText) { try? FileHandle.standardError.write(contentsOf: Data((m.text + "\n").utf8)) }
}

public enum LogPrivacy: Sendable { case `public`, `private`, auto }

public struct LogText: ExpressibleByStringInterpolation, Sendable {
    public var text: String
    public init(stringLiteral s: String) { text = s }
    public init(stringInterpolation i: Interpolation) { text = i.text }
    public struct Interpolation: StringInterpolationProtocol {
        var text = ""
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ s: String) { text += s }
        public mutating func appendInterpolation<T>(_ v: T, privacy: LogPrivacy = .auto) { text += "\(v)" }
    }
}
#endif
