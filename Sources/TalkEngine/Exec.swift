import Foundation
import Synchronization

/// Единственная точка запуска внешних программ (uv, ffmpeg, ffprobe, open).
public enum Exec {
    #if os(Windows)
    static let pathSeparator = ";"
    static let suffixes = [".exe", ".cmd", ".bat", ""]
    #else
    static let pathSeparator = ":"
    static let suffixes = [""]
    #endif
    // В Windows переменная окружения пишется как Path, а имена без учёта регистра.
    static let pathKey = ProcessInfo.processInfo.environment.keys.first { $0.uppercased() == "PATH" } ?? "PATH"

    /// Где искать программы. У приложения, запущенного из Finder, PATH короткий, поэтому добавляем места Homebrew и uv.
    static let searchPath: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let env = (ProcessInfo.processInfo.environment[pathKey] ?? "").split(separator: Character(pathSeparator)).map(String.init)
        var seen = Set<String>()
        #if os(Windows)
        // Свои uv и ffmpeg из установки - раньше системных: новый uv из winget не скачивает torch (обрывается по таймауту).
        let own = [URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("tools").path]
        #else
        let own: [String] = []
        #endif
        return (own + env + ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.cargo/bin", "/usr/bin", "/bin", Models.toolsDir.path])
            .filter { seen.insert($0).inserted }
    }()

    /// Полный путь к программе или nil.
    public static func find(_ name: String) -> URL? {
        // Путь, а не имя: на Windows URL.path даёт "D:/..." с прямыми чертами.
        if name.contains("/") || name.contains("\\") {
            return FileManager.default.fileExists(atPath: name) && FileManager.default.isExecutableFile(atPath: name) ? URL(fileURLWithPath: name) : nil
        }
        for dir in searchPath {
            for suffix in suffixes {
                let p = (dir as NSString).appendingPathComponent(name + suffix)
                // В Windows isExecutableFile смотрит на расширение и бывает true для файла, которого нет.
                if FileManager.default.fileExists(atPath: p), FileManager.default.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
            }
        }
        return nil
    }

    public static func has(_ name: String) -> Bool { find(name) != nil }

    /// Запускает программу и ждёт её. stdout возвращается целиком, stderr построчно уходит в onLine;
    /// строки, которые onLine не принял (false), копятся для текста ошибки. Отмена задачи убивает программу.
    @discardableResult
    public static func run(_ name: String, _ args: [String], cwd: URL? = nil, stdin: Data? = nil, env extra: [String: String] = [:],
                           onLine: (@Sendable (String) -> Bool)? = nil) async throws -> Data {
        guard let exe = find(name) else { throw ExecError.missing(name) }
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment.merging(extra) { $1 }
        env[pathKey] = searchPath.joined(separator: pathSeparator)
        p.environment = env
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = err
        #if os(Windows)
        // nullDevice на Windows - негодный handle: его наследуют потомки uv, и сборка пакетов падает с os error 6.
        p.standardInput = inp
        #else
        p.standardInput = stdin == nil ? FileHandle.nullDevice : inp
        #endif

        return try await withTaskCancellationHandler {
            let done = AsyncStream<Int32> { cont in
                p.terminationHandler = { cont.yield($0.terminationStatus); cont.finish() }
            }
            let stdout = Shared(Data())
            let closed = Shared(0)
            out.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty {
                    h.readabilityHandler = nil
                    closed.withLock { $0 += 1 }
                } else {
                    stdout.withLock { $0.append(d) }
                }
            }
            let rest = Shared([String]())
            err.fileHandleForReading.readabilityHandler = lineReader({ line in
                if onLine?(line) != true {
                    rest.withLock { r in
                        r.append(line)
                        if r.count > 20 { r.removeFirst() }
                    }
                }
            }, done: { closed.withLock { $0 += 1 } })
            try p.run()
            if let stdin {
                let h = inp.fileHandleForWriting
                Thread.detachNewThread {
                    try? h.write(contentsOf: stdin)
                    try? h.close()
                }
            } else {
                try? inp.fileHandleForWriting.close()
            }
            var status: Int32 = -1
            for await s in done { status = s }
            // Обычно оба канала закрываются вместе с программой; если их держит её фоновый потомок - не ждём больше секунды.
            for _ in 0..<100 where closed.value < 2 {
                try? await Task.sleep(for: .milliseconds(10))
            }
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            try Task.checkCancellation()
            guard status == 0 else { throw ExecError.failed(name: name, status: status, tail: rest.value.joined(separator: "\n")) }
            return stdout.value
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
    }
}

public enum ExecError: LocalizedError, Equatable {
    case missing(String)
    case failed(name: String, status: Int32, tail: String)

    public var errorDescription: String? {
        switch self {
        case .missing(let name): return "не найдена программа \(name). \(Worker.installHint([name]))"
        case .failed(let name, let status, let tail):
            let last = tail.split(separator: "\n").last.map(String.init) ?? ""
            return "\(name) завершился с кодом \(status)" + (last.isEmpty ? "" : ": \(last)")
        }
    }

    /// Последние строки stderr, если программа упала.
    public var tail: String {
        if case .failed(_, _, let t) = self { return t }
        return ""
    }
}

/// Долго живущая программа: пишем в stdin, читаем stdout и stderr построчно.
public final class LongProcess: Sendable {
    private let process: Process
    private let input: FileHandle
    public let lines: AsyncStream<String>

    init(_ process: Process, input: FileHandle, lines: AsyncStream<String>) {
        self.process = process
        self.input = input
        self.lines = lines
    }

    public var running: Bool { process.isRunning }
    public var pid: Int32 { process.processIdentifier }

    public func send(_ line: String) throws {
        try input.write(contentsOf: Data((line + "\n").utf8))
    }

    public func terminate() {
        try? input.close()
        if process.isRunning { process.terminate() }
    }
}

extension Exec {
    static func lineReader(_ line: @escaping @Sendable (String) -> Void, done: @escaping @Sendable () -> Void) -> @Sendable (FileHandle) -> Void {
        let buf = Shared(Data())
        return { h in
            let chunk = h.availableData
            if chunk.isEmpty {
                h.readabilityHandler = nil
                let rest = buf.withLock { b in defer { b = Data() }; return b }
                if !rest.isEmpty { line(String(decoding: rest, as: UTF8.self)) }
                done()
                return
            }
            let ready: [Data] = buf.withLock { b in
                b.append(chunk)
                var out: [Data] = []
                while let i = b.firstIndex(of: 0x0A) {
                    // Программы на Windows кончают строку на \r\n.
                    let end = i > b.startIndex && b[b.index(before: i)] == 0x0D ? b.index(before: i) : i
                    out.append(b[b.startIndex..<end])
                    b.removeSubrange(b.startIndex...i)
                }
                return out
            }
            for l in ready { line(String(decoding: l, as: UTF8.self)) }
        }
    }

    /// Запускает программу и не ждёт её: она переживает приложение, например чтобы открыть его снова после обновления.
    public static func detach(_ name: String, _ args: [String]) throws {
        guard let exe = find(name) else { throw ExecError.missing(name) }
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
    }

    /// Запускает программу надолго: stdout построчно в lines, stderr построчно в onError.
    public static func spawn(_ name: String, _ args: [String], cwd: URL? = nil, env extra: [String: String] = [:],
                             onError: @escaping @Sendable (String) -> Void) throws -> LongProcess {
        guard let exe = find(name) else { throw ExecError.missing(name) }
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment.merging(extra) { $1 }
        env[pathKey] = searchPath.joined(separator: pathSeparator)
        p.environment = env
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = inp
        let (lines, cont) = AsyncStream<String>.makeStream()
        // Строки ответа бывают по сотне килобайт: читаем кусками, как пришли, и режем по переводу строки сами.
        out.fileHandleForReading.readabilityHandler = Self.lineReader({ cont.yield($0) }, done: { cont.finish() })
        err.fileHandleForReading.readabilityHandler = Self.lineReader(onError, done: {})
        try p.run()
        #if os(Windows)
        Task.detached { await hideConsole(of: exe.lastPathComponent) }
        #endif
        return LongProcess(p, input: inp.fileHandleForWriting, lines: lines)
    }
}

#if os(Windows)
import WinSDK

extension Exec {
    private struct ConsoleFinder {
        var name: String
        var hidden = false
    }

    /// Консольная программа, запущенная из программы без консоли, получает чёрное окно: Foundation его не прячет.
    /// Окно появляется чуть позже запуска, заголовок у него - путь программы.
    static func hideConsole(of name: String, tries: Int = 30) async {
        for _ in 0..<tries {
            try? await Task.sleep(for: .milliseconds(100))
            if hideWindow(named: name) { return }
        }
    }

    private static func hideWindow(named name: String) -> Bool {
        var finder = ConsoleFinder(name: name.lowercased())
        withUnsafeMutablePointer(to: &finder) { p in
            _ = EnumWindows({ hwnd, lparam in
                guard let finder = UnsafeMutablePointer<ConsoleFinder>(bitPattern: Int(lparam)) else { return true }
                var buf = [WCHAR](repeating: 0, count: 512)
                let n = GetWindowTextW(hwnd, &buf, Int32(buf.count))
                let title = String(decoding: buf.prefix(Int(max(0, n))), as: UTF16.self).lowercased()
                guard n > 0, title.hasSuffix(finder.pointee.name) else { return true }
                _ = ShowWindow(hwnd, SW_HIDE)
                finder.pointee.hidden = true
                return false
            }, LPARAM(Int(bitPattern: p)))
        }
        return finder.hidden
    }
}
#endif
