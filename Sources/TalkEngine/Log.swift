import Foundation
#if canImport(os)
import os
#endif

/// Журнал ошибок в папке данных (logs/simple-talk.log), чтобы сбой можно было разобрать после.
/// Плюс системный журнал. Файл ограничен мегабайтом: старое уходит в simple-talk.log.1.
public enum Log {
    static let system = Logger(subsystem: "com.timurturdyev.SimpleTalk", category: "app")
    private static let lock = NSLock()
    static let limit = 1 << 20

    public static var file: URL {
        Paths.data.appendingPathComponent("logs", isDirectory: true).appendingPathComponent("simple-talk.log")
    }

    public static func error(_ area: String, _ message: String) {
        system.error("\(area, privacy: .public): \(message, privacy: .public)")
        write("ошибка", area, message)
    }

    public static func info(_ area: String, _ message: String) {
        system.info("\(area, privacy: .public): \(message, privacy: .public)")
        write("инфо", area, message)
    }

    /// Ошибку отмены не пишем: это не сбой, а ушедший с экрана пользователь или остановленная задача.
    public static func error(_ area: String, _ error: Error) {
        if error is CancellationError { return }
        self.error(area, "\(error.localizedDescription) [\(String(reflecting: type(of: error)))]")
    }

    private static func write(_ level: String, _ area: String, _ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(level) \(area): \(message)\n"
        lock.lock()
        defer { lock.unlock() }
        let url = file
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int, size > limit {
            let old = url.appendingPathExtension("1")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
