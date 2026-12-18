import Foundation

/// Ход работы: этап и "сделано из всего"; total 0 - этап без счётчика.
public struct JobProgress: Codable, Sendable, Equatable {
    public var stage: String
    public var done: Int
    public var total: Int

    public init(stage: String, done: Int = 0, total: Int = 0) {
        self.stage = stage
        self.done = done
        self.total = total
    }
}

public typealias ProgressHandler = @Sendable (JobProgress) -> Void

/// Python-окружение с моделями: файлы воркера, uv, вызов с JSON на входе и выходе.
/// Ход работы воркер пишет в stderr строками "stage <этап>" и "progress <сделано> <всего>".
public struct Worker: Sendable {
    /// Файлы воркера в папке-источнике: скрипт и зависимости.
    public static func files(in src: URL) -> [String] {
        ["talk.py", "pyproject.toml", "uv.lock"]
    }

    /// Откуда брать файл воркера. Зависимости для Windows свои (torch с CUDA, разбивка по голосам без MLX),
    /// чтобы окружение на Маке от них не менялось; talk.py общий.
    static func source(_ name: String, in src: URL) -> URL {
        deps.contains(name) ? depsFolders(in: src)[0].appendingPathComponent(name) : src.appendingPathComponent(name)
    }

    static let deps = ["pyproject.toml", "uv.lock"]

    /// Наборы зависимостей: основной (PyPI, два пакета без готовых колес - со своего сервера) и запасной в pypi/
    /// (только открытые источники).
    static func depsFolders(in src: URL) -> [URL] {
        #if os(Windows)
        let main = src.appendingPathComponent("windows")
        #else
        let main = src
        #endif
        let fallback = main.appendingPathComponent("pypi")
        return FileManager.default.fileExists(atPath: fallback.appendingPathComponent("uv.lock").path) ? [main, fallback] : [main]
    }

    /// Набор зависимостей этой версии, пакеты которого уже стоят в окружении, или nil.
    static func matchingDeps(_ dir: URL, _ src: URL) -> URL? {
        guard let have = packages(dir.appendingPathComponent("uv.lock")) else { return nil }
        return depsFolders(in: src).first { packages($0.appendingPathComponent("uv.lock")) == have }
    }

    static func depsMatch(_ dir: URL, _ src: URL) -> Bool { matchingDeps(dir, src) != nil }

    /// Пакеты из uv.lock: имя, версия и откуда. Индекс не различаем: смена индекса при тех же версиях
    /// не должна переустанавливать окружение; адрес архива или git различаем - пакет из него другой.
    static func packages(_ lock: URL) -> Set<String>? {
        guard let text = try? String(contentsOf: lock, encoding: .utf8) else { return nil }
        var out: Set<String> = []
        var name = "", version = "", source = ""
        func flush() {
            if !name.isEmpty { out.insert(name + " " + version + " " + source) }
            name = ""; version = ""; source = ""
        }
        var inPackage = false
        // CRLF после git на Windows: "\r\n" - один символ, по "\n" он не делится.
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.hasPrefix("[") {
                if inPackage { flush() }
                inPackage = line == "[[package]]"
            } else if inPackage {
                if line.hasPrefix("name = ") { name = String(line.dropFirst(7)) }
                else if line.hasPrefix("version = ") { version = String(line.dropFirst(10)) }
                else if line.hasPrefix("source = ") { source = line.contains("registry = ") ? "registry" : String(line.dropFirst(9)) }
            }
        }
        if inPackage { flush() }
        return out.isEmpty ? nil : out
    }

    /// Воркер берёт модели из папки приложения, если они там есть; иначе библиотеки качают их сами.
    /// PYTHONUTF8: на Windows Python иначе читает JSON и пишет ошибки в cp1251, и русские пути портятся.
    static var env: [String: String] { ["SIMPLE_TALK_MODELS": Models.dir.path, "PYTHONUTF8": "1"] }
    /// Меньше загрузок разом и таймаут длиннее: на десятках соединений сразу CDN обрывает часть по таймауту.
    /// Только свой Python uv: системный python3 на чистом Маке - заглушка, которая предлагает ставить инструменты Xcode.
    /// fallback - Python со своего сервера, если с первоисточника не скачался.
    static func uvEnv(fallback: Bool) -> [String: String] {
        var e = ["UV_CONCURRENT_DOWNLOADS": "4", "UV_HTTP_TIMEOUT": "120", "UV_PYTHON_PREFERENCE": "only-managed"]
        if fallback { e["UV_PYTHON_INSTALL_MIRROR"] = Models.mirror.appendingPathComponent("python").absoluteString }
        return e
    }

    public let dir: URL

    public init(dir: URL = Paths.environment) {
        self.dir = dir
    }

    /// Кладёт свой talk.py и файлы зависимостей, если пакеты те же: окружение общее у сборки и разработки.
    public func refresh() {
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(".venv").path),
              let src = Paths.workerSource, let folder = Self.matchingDeps(dir, src) else { return }
        func same(_ from: URL, _ name: String) -> Bool {
            let a = try? Data(contentsOf: from)
            return a != nil && a == (try? Data(contentsOf: dir.appendingPathComponent(name)))
        }
        if !same(src.appendingPathComponent("talk.py"), "talk.py") { Self.place(["talk.py"], from: src, to: dir) }
        for name in Self.deps where !same(folder.appendingPathComponent(name), name) {
            Self.copy(folder.appendingPathComponent(name), to: dir.appendingPathComponent(name))
        }
    }

    /// Кладёт файлы воркера в окружение; обработку машинным кодом от прежних сборок убирает.
    static func place(_ names: [String], from src: URL, to dir: URL) {
        let stale = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("stcore.") }
        for name in stale { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        for name in names { copy(source(name, in: src), to: dir.appendingPathComponent(name)) }
    }

    static func copy(_ from: URL, to: URL) {
        try? FileManager.default.removeItem(at: to)
        try? FileManager.default.copyItem(at: from, to: to)
    }

    /// Мак на Apple Silicon: только на нём работают MLX-части (Whisper, голоса, выжимка).
    public static let appleSilicon: Bool = {
        #if os(macOS)
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &v, &size, nil, 0) == 0 && v == 1
        #else
        return false
        #endif
    }()

    /// Каких программ не хватает в системе.
    public static var missingTools: [String] {
        ["uv", "ffmpeg", "ffprobe"].filter { !Exec.has($0) }
    }

    /// Что поставить через Homebrew: у ffprobe своей формулы нет, он приходит вместе с ffmpeg.
    public static func brewFormulas(_ tools: [String]) -> [String] {
        var out: [String] = []
        for f in tools.map({ $0 == "ffprobe" ? "ffmpeg" : $0 }) where !out.contains(f) { out.append(f) }
        return out
    }

    /// Команда установки недостающего. brew - полным путём: сразу после установки Homebrew его ещё нет в PATH Терминала.
    public static func brewCommand(_ tools: [String]) -> String {
        let brew = Exec.find("brew")?.path ?? (appleSilicon ? "/opt/homebrew/bin/brew" : "/usr/local/bin/brew")
        return "\(brew) install " + brewFormulas(tools).joined(separator: " ")
    }

    /// Как поставить недостающее на этой системе.
    public static func installHint(_ tools: [String]) -> String {
        #if os(macOS)
        return "Команда установки: " + brewCommand(tools)
        #elseif os(Windows)
        return "Поставьте Simple Talk заново."
        #else
        return "Команда установки: sudo apt install " + brewFormulas(tools).joined(separator: " ")
        #endif
    }

    /// Официальная установка Homebrew, если его на Маке нет.
    public static let homebrewCommand = #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#

    /// Окружение стоит и совпадает с файлами воркера этой версии.
    public var ready: Bool {
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(".venv").path),
              let src = Paths.workerSource else { return false }
        return Self.depsMatch(dir, src)
            && Self.files(in: src).filter { !Self.deps.contains($0) }.allSatisfy { name in
                let a = try? Data(contentsOf: Self.source(name, in: src))
                let b = try? Data(contentsOf: dir.appendingPathComponent(name))
                return a != nil && a == b
            }
    }

    /// Раскладывает файлы воркера и ставит зависимости через uv; строки uv уходят в onLine.
    public func install(onLine: (@Sendable (String) -> Void)? = nil) async throws {
        try await Self.fetchTools { Self.missingTools } onLine: { onLine?($0) }
        guard let src = Paths.workerSource else { throw WorkerError.noSource }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let names = Self.files(in: src)
        Self.place(names, from: src, to: dir)
        guard names.allSatisfy({ FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }) else {
            throw WorkerError.noSource
        }
        let sets = Self.depsFolders(in: src)
        do {
            for (i, folder) in sets.enumerated() {
                if i > 0 {
                    onLine?("пакеты не ставятся, пробую запасной набор из открытых источников")
                    for name in Self.deps {
                        let to = dir.appendingPathComponent(name)
                        try? FileManager.default.removeItem(at: to)
                        try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: to)
                    }
                }
                do {
                    try await sync(fallback: i > 0, onLine: onLine)
                    break
                } catch where i + 1 < sets.count && !Task.isCancelled {
                    continue
                }
            }
        } catch let e as ExecError {
            // Недоставленное окружение не должно считаться готовым: без uv.lock ready - false, кнопка установки остаётся.
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("uv.lock"))
            Log.error("установка", e.tail.isEmpty ? e.localizedDescription : e.tail)
            throw WorkerError.setup(e.tail.split(separator: "\n").last.map(String.init) ?? e.localizedDescription)
        } catch {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("uv.lock"))
            throw error
        }
        let step = Shared(Int64(-1))
        let start = Date()
        try await Models.fetch { done, total in
            // Строка на каждые 50 МБ: журнал установки не должен утонуть в процентах.
            let mb = done >> 20
            guard mb / 50 != step.value / 50 || done == total else { return }
            step.value = mb
            onLine?("модели: " + Models.progressText(done, total, since: start))
        }
    }

    /// Докачивает недостающие программы со своего сервера; чего так и не хватает - ошибка с командой установки.
    static func fetchTools(_ missing: () -> [String], onLine: @escaping @Sendable (String) -> Void) async throws {
        if !missing().isEmpty && Models.canFetchTools {
            let need = Models.tools(for: missing())
            let step = Shared(Int64(-1))
            let start = Date()
            do {
                try await Models.fetch(need) { done, total in
                    let mb = done >> 20
                    guard mb / 2 != step.value / 2 || done == total else { return }
                    step.value = mb
                    onLine("программы: " + Models.progressText(done, total, since: start))
                }
                Models.makeExecutable(need)
            } catch {
                // Сервер не ответил - дальше ошибка с командой установки через brew.
                onLine("программы: \(error.localizedDescription)")
            }
        }
        let left = missing()
        guard left.isEmpty else { throw WorkerError.tools(left) }
    }

    /// Сеть дома рвётся, а torch весит гигабайты: скачанное лежит в кэше uv, повтор продолжает с того же места.
    private func sync(fallback: Bool, onLine: (@Sendable (String) -> Void)?) async throws {
        for attempt in 1...3 {
            do {
                // false: строки и показываются, и копятся для текста ошибки, если установка упадёт.
                try await Exec.run("uv", ["sync", "--frozen", "--project", dir.path], env: Self.uvEnv(fallback: fallback)) { line in
                    onLine?(line)
                    return false
                }
                return
            } catch let e as ExecError where attempt < 3 && !Task.isCancelled && !Self.refused(e.tail) {
                onLine?("связь оборвалась, пробую ещё раз")
            }
        }
    }

    /// Сервер отказал во входе: повтор не поможет, сразу запасной набор.
    static func refused(_ tail: String) -> Bool { tail.contains("401 Unauthorized") || tail.contains("403 Forbidden") }

    /// Отдаёт запрос подкоманде воркера (asr, llm) и разбирает ответ.
    public func call<Res: Decodable>(_ sub: String, _ request: some Encodable, progress: ProgressHandler? = nil) async throws -> Res {
        refresh()
        guard ready else { throw WorkerError.notInstalled }
        let body = try JSONEncoder().encode(request)
        let stage = Shared("распознаю")
        let out: Data
        do {
            out = try await Exec.run("uv", ["run", "--frozen", "--project", dir.path, "python", dir.appendingPathComponent("talk.py").path, sub],
                                     cwd: dir, stdin: body, env: Self.env) { line in
                let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
                switch parts.first {
                case "stage":
                    let s = parts.count > 1 ? parts[1] : ""
                    stage.value = s
                    progress?(JobProgress(stage: s))
                    return true
                case "progress":
                    let n = parts.count > 1 ? parts[1].split(separator: " ").compactMap { Int($0) } : []
                    if n.count == 2 { progress?(JobProgress(stage: stage.value, done: n[0], total: n[1])) }
                    return true
                default:
                    return false
                }
            }
        } catch let e as ExecError {
            throw WorkerError.from(e.tail.split(separator: "\n").last.map(String.init) ?? e.localizedDescription)
        }
        return try JSONDecoder().decode(Res.self, from: out)
    }
}

public enum WorkerError: LocalizedError {
    case tools([String])
    case noSource
    case notInstalled
    case crashed(String)
    case badAudio(String)
    case setup(String)

    /// Последняя строка ошибки воркера; BadAudio приходит как "BadAudio: ..." или "stcore.BadAudio: ...".
    /// Техническая строка остаётся в журнале, человек видит понятные слова.
    static func from(_ line: String) -> WorkerError {
        if let r = line.range(of: "BadAudio: ") { return .badAudio(String(line[r.upperBound...])) }
        Log.error("обработка", line)
        return .crashed(line)
    }

    public var errorDescription: String? {
        switch self {
        case .tools(let t): return "Не хватает программ для звука: \(t.joined(separator: ", ")). \(Worker.installHint(t))"
        case .noSource: return "Программа установлена не полностью. Скачайте и поставьте Simple Talk заново."
        case .notInstalled: return "Компоненты для расшифровки не установлены: перезапустите программу и нажмите \"Скачать и поставить\"."
        case .crashed(let line): return Self.explain(line)
        case .badAudio(let why): return why
        case .setup(let line): return Self.explain(line, setup: true)
        }
    }

    /// Что сказать человеку по последней строке ошибки: частые причины - своими словами, остальное - общим.
    static func explain(_ line: String, setup: Bool = false) -> String {
        let l = line.lowercased()
        let again = setup ? "попробуйте поставить ещё раз" : "нажмите \"Расшифровать заново\""
        if ["out of memory", "memoryerror", "cannot allocate", "killed"].contains(where: l.contains) {
            return "Не хватило памяти. Закройте тяжёлые программы и \(again)."
        }
        if l.contains("no space left") || l.contains("not enough space") {
            return "На диске закончилось место. Освободите место и \(again)."
        }
        if l.contains("operation not permitted") || l.contains("permission denied") || l.contains("access is denied") {
            #if os(macOS)
            return "Нет доступа к файлу. Разрешите Simple Talk доступ к папке: Системные настройки -> Конфиденциальность и безопасность -> Файлы и папки."
            #else
            return "Нет доступа к файлу. Проверьте, что он не открыт в другой программе, и \(again)."
            #endif
        }
        if l.contains("no such file") || l.contains("cannot find the file") {
            return "Файл не найден: его переместили или удалили."
        }
        if setup, ["timed out", "connect", "network", "dns", "resolve", "certificate", "ssl"].contains(where: l.contains) {
            return "Не удалось скачать компоненты: проверьте интернет и попробуйте ещё раз."
        }
        #if os(macOS)
        let log = "Настройки -> Состояние -> Открыть журнал"
        #else
        let log = "журнал - в папке данных, logs/simple-talk.log"
        #endif
        return (setup ? "Не удалось поставить компоненты" : "Не удалось обработать запись")
            + ". Попробуйте ещё раз; если повторится, пришлите нам журнал (\(log))."
    }
}
