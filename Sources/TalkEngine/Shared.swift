import Foundation
import Synchronization

/// Значение под замком, которое можно передать в замыкание: сам Mutex не копируется.
public final class Shared<Value: Sendable>: Sendable {
    private let lock: Mutex<Value>

    public init(_ value: Value) {
        lock = Mutex(value)
    }

    public var value: Value {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    public func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        try lock.withLock { try body(&$0) }
    }
}

extension Data {
    /// Пишет через временный файл. Windows не даёт заменить файл, пока его держит кто-то ещё (Защитник проверяет
    /// каждый новый файл), поэтому там несколько попыток.
    public func save(to url: URL) throws {
        #if os(Windows)
        for attempt in 1...12 {
            do {
                return try write(to: url, options: .atomic)
            } catch where attempt < 12 {
                Thread.sleep(forTimeInterval: 0.05 * Double(attempt))
            }
        }
        #else
        try write(to: url, options: .atomic)
        #endif
    }
}
