import Foundation

/// Воркер в долгом режиме (talk.py serve): модели для поиска и ответов остаются загруженными между запросами.
/// Запросы выполняются по одному; после простоя idle процесс закрывается и отдаёт память.
public actor WorkerSession {
    private let worker: Worker
    private let idle: Duration
    private var proc: LongProcess?
    private var reader: Task<Void, Never>?
    private var closer: Task<Void, Never>?
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var order: [Int] = []
    private var progress: [Int: ProgressHandler] = [:]
    private var next = 1
    private let stage = Shared("")

    /// Простой до выгрузки: веса лежат в буферах Metal, и на машине с малой памятью простаивающая модель
    /// отнимает место у расшифровки и остальных программ; между вызовами одной выжимки пауз нет, они не выгружают.
    public static var defaultIdle: Duration {
        let gb = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        return gb <= 8.5 ? .seconds(5) : gb <= 16.5 ? .seconds(60) : .seconds(600)
    }

    public init(worker: Worker = Worker(), idle: Duration = WorkerSession.defaultIdle) {
        self.worker = worker
        self.idle = idle
    }

    struct Message<Req: Encodable>: Encodable {
        var id: Int
        var cmd: String
        var req: Req
    }

    struct Reply: Decodable {
        var id: Int
        var error: String?
    }

    struct ResultBox<R: Decodable>: Decodable {
        var result: R
    }

    public func call<Res: Decodable & Sendable>(_ cmd: String, _ req: some Encodable & Sendable,
                                                progress: ProgressHandler? = nil) async throws -> Res {
        let p = try running()
        closer?.cancel()
        // И после ошибки: иначе процесс с моделями в памяти не закроется по простою.
        defer { scheduleClose() }
        let id = next
        next += 1
        let line = String(decoding: try JSONEncoder().encode(Message(id: id, cmd: cmd, req: req)), as: UTF8.self)
        if let progress { self.progress[id] = progress }
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                pending[id] = cont
                order.append(id)
                do {
                    try p.send(line)
                } catch {
                    pending[id] = nil
                    order.removeAll { $0 == id }
                    cont.resume(throwing: error)
                }
            }
        } onCancel: {
            // Отменили ожидание (ушли с экрана): бросаем только его. Модель досчитает и ответ выкинется,
            // а процесс с загруженными моделями и чужие запросы живут дальше.
            Task { await self.abandon(id) }
        }
        return try JSONDecoder().decode(ResultBox<Res>.self, from: data).result
    }

    /// Номер процесса моделей, если он сейчас поднят.
    public var pid: Int32? {
        guard let proc, proc.running else { return nil }
        return proc.pid
    }

    /// Закрывает процесс сразу (выход из приложения).
    public func shutdown() {
        reset(CancellationError())
    }

    private func running() throws -> LongProcess {
        if let proc, proc.running { return proc }
        worker.refresh()
        guard worker.ready else { throw WorkerError.notInstalled }
        let dir = worker.dir
        let stage = stage
        let p = try Exec.spawn("uv", ["run", "--frozen", "--project", dir.path, "python", dir.appendingPathComponent("talk.py").path, "serve"],
                               cwd: dir, env: Worker.env) { [weak self] line in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            switch parts.first {
            case "stage": stage.value = parts.count > 1 ? parts[1] : ""
            case "progress":
                let n = parts.count > 1 ? parts[1].split(separator: " ").compactMap { Int($0) } : []
                if n.count == 2 { Task { await self?.report(JobProgress(stage: stage.value, done: n[0], total: n[1])) } }
            default: break
            }
        }
        proc = p
        reader = Task { [weak self] in
            for await line in p.lines {
                await self?.receive(line)
            }
            await self?.reset(WorkerError.crashed("процесс обработки завершился"))
        }
        return p
    }

    private func abandon(_ id: Int) {
        progress[id] = nil
        pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func report(_ p: JobProgress) {
        if let id = order.first { progress[id]?(p) }
    }

    private func receive(_ line: String) {
        guard let data = line.data(using: .utf8), let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            Log.error("воркер", "непонятная строка: \(line.prefix(200))")
            return
        }
        order.removeAll { $0 == reply.id }
        // Ответ на брошенное ожидание: он уже никому не нужен.
        guard let cont = pending.removeValue(forKey: reply.id) else { return }
        progress[reply.id] = nil
        if let e = reply.error {
            Log.error("воркер", e)
            cont.resume(throwing: WorkerError.from(e))
        } else {
            cont.resume(returning: data)
        }
    }

    private func reset(_ error: Error) {
        proc?.terminate()
        proc = nil
        reader?.cancel()
        reader = nil
        for (_, c) in pending { c.resume(throwing: error) }
        pending = [:]
        order = []
        progress = [:]
    }

    private func scheduleClose() {
        closer?.cancel()
        closer = Task { [idle] in
            try? await Task.sleep(for: idle)
            guard !Task.isCancelled else { return }
            if pending.isEmpty { reset(CancellationError()) }
        }
    }
}
