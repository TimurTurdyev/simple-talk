import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import TalkCore

/// Сервер GGUF (сборка ggml) скрытым дочерним процессом на 127.0.0.1: модель GGUF, те же подсказки и стражи потока,
/// что у воркера; после простоя процесс закрывается и отдаёт память. Сборки пробуются по порядку (CUDA, Vulkan,
/// процессор), не поднялась одна - следующая; не влезла в видеопамять - та же сборка без выгрузки слоёв.
public actor LLMServer: LLM {
    public struct Binary: Sendable, Equatable {
        public var kind: String
        public var url: URL

        public init(kind: String, url: URL) {
            self.kind = kind
            self.url = url
        }
    }

    private struct Running {
        var binary: Binary
        var model: String
        var port: UInt16
        var key: String
        var layers: Int
    }

    public static let executable = "gguf-server"
    private let binaries: [Binary]
    private let idle: Duration
    private let context: Int
    private var proc: LongProcess?
    private var running: Running?
    private var closer: Task<Void, Never>?
    private let tail = Shared<[String]>([])

    /// context - окно модели: часть разговора 15 минут - до 7 тысяч токенов плюс ответ 2048.
    public init(binaries: [Binary], idle: Duration = .seconds(1800), context: Int = 10240) {
        self.binaries = binaries
        self.idle = idle
        self.context = context
    }

    /// Какая сборка и как работает, для экрана состояния; пусто - сервер не поднят.
    public var state: String {
        guard let r = running, proc?.running == true else { return "" }
        return r.binary.kind + (r.layers == 0 && r.binary.kind != "cpu" ? ", без видеокарты" : "")
    }

    public var pid: Int32? { proc?.running == true ? proc?.pid : nil }

    public func shutdown() {
        closer?.cancel()
        stop()
    }

    public func ask(_ model: String, system: String, prompt: String, maxTokens: Int, think: Bool, stopAfter: String?) async throws -> String {
        let r = try await start(model)
        closer?.cancel()
        defer { scheduleClose() }
        let base = try await template(r, system: system, prompt: prompt, think: think)
        let heads = StreamGuard.heads(in: system)
        var text = ""
        var budget = maxTokens
        while true {
            let (all, used, rule) = try await stream(r, prompt: base + text, text: text, budget: budget, think: think, stopAfter: stopAfter)
            budget -= used
            text = all
            guard let rule, rule != Self.done else { break }
            Log.info("модель", "ответ сорвался (\(rule)), обрезан до \(text.unicodeScalars.count) знаков")
            // Сорвавшись в одном разделе подсказки, модель дописывает ответ со следующего: списки важнее пересказа.
            guard let head = StreamGuard.nextHead(after: text, heads: heads), budget >= 64 else { break }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + head + "\n"
        }
        // Размышления идут в <think> или в канале <|channel>thought ... <channel|>, ответ - после них.
        for mark in ["</think>", "<channel|>"] {
            if let range = text.range(of: mark, options: .backwards) { text = String(text[range.upperBound...]) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func start(_ model: String) async throws -> Running {
        if let r = running, r.model == model, proc?.running == true { return r }
        stop()
        let path: String
        if FileManager.default.fileExists(atPath: model) {
            path = model
        } else {
            guard let file = Models.files(for: model).first else { throw LLMError.noModel(model) }
            try await Models.fetch([file])
            path = Models.url(file).path
        }
        var failures: [String] = []
        for b in binaries where FileManager.default.fileExists(atPath: b.url.path) {
            for layers in b.kind == "cpu" ? [0] : [99, 0] {
                let port = UInt16.random(in: 49152...65535)
                let key = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
                let args = ["-m", path, "--host", "127.0.0.1", "--port", "\(port)", "--api-key", key, "-ngl", "\(layers)",
                            "-np", "1", "-c", "\(context)", "--jinja", "--reasoning-budget", "0", "--no-webui"]
                tail.value = []
                let p: LongProcess
                do {
                    p = try Exec.spawn(b.url.path, args) { [tail] line in
                        tail.withLock {
                            $0.append(line)
                            if $0.count > 40 { $0.removeFirst() }
                        }
                    }
                } catch {
                    failures.append("\(b.kind): \(error.localizedDescription)")
                    continue
                }
                let r = Running(binary: b, model: model, port: port, key: key, layers: layers)
                if await healthy(p, r) {
                    proc = p
                    running = r
                    Log.info("модель", "сервер GGUF: \(b.kind), слоёв на видеокарте \(layers), порт \(port)")
                    return r
                }
                p.terminate()
                let why = tail.value.filter { $0.lowercased().contains("error") || $0.contains("failed") }.suffix(2).joined(separator: " | ")
                failures.append("\(b.kind), слоёв \(layers): " + (why.isEmpty ? "не ответил" : why))
            }
        }
        throw LLMError.noServer(failures.isEmpty ? "нет ни одной сборки сервера GGUF" : failures.joined(separator: "; "))
    }

    /// Ждёт /health: загрузка модели с диска на слабой машине идёт минуты.
    private func healthy(_ p: LongProcess, _ r: Running, within seconds: Int = 300) async -> Bool {
        for _ in 0..<seconds {
            guard p.running else { return false }
            if (try? await get(r, "/health")) != nil { return true }
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    private func stop() {
        proc?.terminate()
        proc = nil
        running = nil
    }

    private func scheduleClose() {
        closer?.cancel()
        closer = Task { [idle] in
            try? await Task.sleep(for: idle)
            guard !Task.isCancelled else { return }
            stop()
        }
    }

    /// Подсказка в формате модели, как её соберёт сам сервер по шаблону чата.
    private func template(_ r: Running, system: String, prompt: String, think: Bool) async throws -> String {
        struct Out: Decodable { var prompt: String }
        let body: [String: Any] = [
            "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]],
            "chat_template_kwargs": ["enable_thinking": think],
        ]
        return try JSONDecoder().decode(Out.self, from: try await post(r, "/apply-template", body)).prompt
    }

    /// Поток ответа поверх уже написанного text: (весь текст, сколько токенов ушло, правило обрыва или nil).
    /// cache_prompt: сервер держит разобранную подсказку, продолжение после обрыва не читает её заново.
    /// "Правило" для ответа, оборванного по stopAfter: нужный раздел дописан, продолжать не надо.
    private static let done = "done"

    private func stream(_ r: Running, prompt: String, text: String, budget: Int, think: Bool,
                        stopAfter: String?) async throws -> (String, Int, String?) {
        struct Event: Decodable {
            var content: String?
            var stop: Bool?
        }
        let body: [String: Any] = [
            "prompt": prompt, "n_predict": budget, "temperature": think ? 0.6 : 0.2, "top_k": 0, "top_p": 1, "min_p": 0,
            "repeat_penalty": 1, "stream": true, "cache_prompt": true,
        ]
        let reader = StreamReader()
        let session = URLSession(configuration: .default, delegate: reader, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: try request(r, "/completion", body, timeout: 3600))
        task.resume()
        var all = text
        var count = 0
        var buffer = Data()
        do {
            for try await chunk in reader.stream {
                buffer.append(chunk)
                while let range = buffer.range(of: Data("\n\n".utf8)) {
                    let event = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                    buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                    guard let line = String(data: event, encoding: .utf8)?.split(separator: "\n").first(where: { $0.hasPrefix("data: ") }),
                          let e = try? JSONDecoder().decode(Event.self, from: Data(line.dropFirst(6).utf8)) else { continue }
                    all += e.content ?? ""
                    count += 1
                    // Нужный раздел дописан, как только начат следующий заголовок: проверяем по каждому куску, это дёшево.
                    if let stopAfter, let nl = all.lastIndex(of: "\n"), all[all.index(after: nl)...].hasPrefix("## "),
                       let end = StreamGuard.sectionEnd(all, after: stopAfter) {
                        task.cancel()
                        return (String(all[..<end]), count, Self.done)
                    }
                    if count % 16 == 0 {
                        let (kept, rule) = StreamGuard.cut(all)
                        if let rule {
                            task.cancel()
                            return (kept, count, rule)
                        }
                    }
                    if e.stop == true { return (all, count, nil) }
                }
            }
        } catch {
            // Поток оборван сервером: ошибка только если он не дал статуса 200.
            if reader.status.value != 200 { throw LLMError.server(reader.status.value, String(data: buffer.prefix(300), encoding: .utf8) ?? "") }
        }
        guard reader.status.value == 200 else { throw LLMError.server(reader.status.value, String(data: buffer.prefix(300), encoding: .utf8) ?? "") }
        return (all, count, nil)
    }

    private func request(_ r: Running, _ path: String, _ body: [String: Any]?, timeout: TimeInterval) throws -> URLRequest {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(r.port)\(path)")!)
        req.timeoutInterval = timeout
        req.setValue("Bearer \(r.key)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    private func post(_ r: Running, _ path: String, _ body: [String: Any]) async throws -> Data {
        let (data, resp) = try await URLSession.shared.data(for: try request(r, path, body, timeout: 600))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw LLMError.server(code, String(data: data.prefix(300), encoding: .utf8) ?? "") }
        return data
    }

    private func get(_ r: Running, _ path: String) async throws -> Data {
        let (data, resp) = try await URLSession.shared.data(for: try request(r, path, nil, timeout: 5))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw LLMError.server(code, "") }
        return data
    }

    /// Сборки сервера этой машины по порядку проб: на Windows CUDA при драйвере NVIDIA, Vulkan, процессор; на Linux
    /// Vulkan и процессор. SIMPLE_TALK_GGUF_SERVER - путь к готовому серверу для проверок (на Маке помощник на MLX).
    public static func binaries() -> [Binary] {
        let root = Models.dir.appendingPathComponent("tools/gguf", isDirectory: true)
        var out: [Binary] = []
        #if os(Windows)
        let nvidia = Exec.has("nvidia-smi") || FileManager.default.fileExists(atPath: "C:\\Windows\\System32\\nvidia-smi.exe")
        for kind in (nvidia ? ["cuda"] : []) + ["vulkan", "cpu"] {
            out.append(Binary(kind: kind, url: root.appendingPathComponent(kind + "/" + executable + ".exe")))
        }
        #else
        for kind in ["vulkan", "cpu"] { out.append(Binary(kind: kind, url: root.appendingPathComponent(kind + "/" + executable))) }
        #endif
        if let own = ProcessInfo.processInfo.environment["SIMPLE_TALK_GGUF_SERVER"], !own.isEmpty {
            out.append(Binary(kind: "system", url: URL(fileURLWithPath: own)))
        }
        return out
    }

    /// Скачивает сборку kind с зеркала и раскладывает в tools/gguf/kind; сервер уже на месте - ничего не делает.
    public static func install(_ kind: String, progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws {
        let files = Models.ggufServers[kind] ?? []
        guard !files.isEmpty else { return }
        let dir = Models.dir.appendingPathComponent("tools/gguf/" + kind, isDirectory: true)
        let exe = dir.appendingPathComponent(binaries().first { $0.kind == kind }?.url.lastPathComponent ?? executable)
        guard !FileManager.default.fileExists(atPath: exe.path) else { return }
        try await Models.fetch(files, progress: progress)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for f in files {
            try await Exec.run("tar", ["-xf", Models.url(f).path, "-C", dir.path])
        }
        for f in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appendingPathComponent(f).path)
        }
    }
}

/// Куски ответа сервера по мере прихода: URLSession с делегатом работает и на Маке, и в FoundationNetworking.
private final class StreamReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let stream: AsyncThrowingStream<Data, Error>
    private let cont: AsyncThrowingStream<Data, Error>.Continuation
    let status = Shared(0)

    override init() {
        (stream, cont) = AsyncThrowingStream<Data, Error>.makeStream()
        super.init()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status.value = (response as? HTTPURLResponse)?.statusCode ?? 0
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        cont.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { cont.finish(throwing: error) } else { cont.finish() }
    }
}
