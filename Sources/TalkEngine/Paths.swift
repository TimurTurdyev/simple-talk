import Foundation

/// Где что лежит.
public enum Paths {
    /// Данные приложения: записи, окружение моделей, сокет. SIMPLE_TALK_DATA переопределяет.
    public static var data: URL {
        if let d = ProcessInfo.processInfo.environment["SIMPLE_TALK_DATA"], !d.isEmpty {
            return URL(fileURLWithPath: d, isDirectory: true)
        }
        #if os(Windows)
        // Не Roaming: окружение моделей и записи - гигабайты, им незачем ездить за профилем по сети.
        if let d = ProcessInfo.processInfo.environment["LOCALAPPDATA"], !d.isEmpty {
            return URL(fileURLWithPath: d, isDirectory: true).appendingPathComponent("simple-talk", isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("simple-talk", isDirectory: true)
    }

    public static var records: URL { data.appendingPathComponent("records", isDirectory: true) }
    public static var recordings: URL { data.appendingPathComponent("recordings", isDirectory: true) }
    public static var environment: URL { data.appendingPathComponent("env", isDirectory: true) }
    public static var socket: URL { data.appendingPathComponent("talk.sock") }

    /// Исходные файлы воркера (talk.py, pyproject.toml, uv.lock). В приложении - Contents/Resources/worker,
    /// у команды из Contents/Helpers - соседняя Resources, на Windows - worker рядом с программой,
    /// при разработке - папка worker в корне пакета.
    public static var workerSource: URL? {
        var candidates: [URL] = []
        if let d = ProcessInfo.processInfo.environment["SIMPLE_TALK_WORKER"] {
            candidates.append(URL(fileURLWithPath: d))
        }
        if let r = Bundle.main.resourceURL {
            candidates.append(r.appendingPathComponent("worker"))
        }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        candidates.append(exe.deletingLastPathComponent().appendingPathComponent("../Resources/worker").standardized)
        candidates.append(exe.deletingLastPathComponent().appendingPathComponent("worker"))
        candidates.append(URL(fileURLWithPath: #filePath).appendingPathComponent("../../../worker").standardized)
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("talk.py").path) }
    }
}
