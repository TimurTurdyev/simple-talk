import Foundation
import TalkCore

/// Расшифровка одной записи; progress сообщает ход работы.
public typealias RunJob = @Sendable (Record, @escaping ProgressHandler) async throws -> Transcript

/// Берёт записи в состоянии queued по порядку постановки и расшифровывает по одной.
/// Состояние живёт в хранилище и переживает перезапуск.
public actor JobQueue {
    private let store: Store
    private let bus: EventBus
    private let run: RunJob
    private let finish: @Sendable (inout Record) -> Void
    private let wake: AsyncStream<Void>.Continuation
    private let wakes: AsyncStream<Void>
    private var loop: Task<Void, Never>?
    private var job: (id: String, task: Task<Transcript, Error>)?
    private var stopping = false
    /// Идет запись созвона: расшифровка и загрузка моделей отнимают сеть и процессор у звонка.
    private var held = false
    private let current = Shared<(id: String, progress: JobProgress)?>(nil)

    /// finish дорабатывает запись в момент готовности, под тем же замком (например, узнаёт голоса).
    public init(store: Store, bus: EventBus,
                finish: @escaping @Sendable (inout Record) -> Void = { _ in }, run: @escaping RunJob) {
        self.store = store
        self.bus = bus
        self.finish = finish
        self.run = run
        (wakes, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    static let moves: [Status: Set<Status>] = [
        .queued: [.running, .canceled],
        .running: [.done, .failed, .canceled, .queued],
        .done: [.queued],
        .failed: [.queued],
        .canceled: [.queued],
    ]

    /// Разрешён ли переход между состояниями.
    public static func canMove(_ from: Status, _ to: Status) -> Bool {
        moves[from]?.contains(to) ?? false
    }

    @discardableResult
    private func move(_ id: String, to: Status, _ body: (inout Record) -> Void = { _ in }) throws -> Record {
        let r = try store.update(id) { r in
            guard Self.canMove(r.status, to) else { throw QueueError.badMove(id, r.status, to) }
            r.status = to
            if to == .queued {
                r.queuedAt = Date()
                r.error = nil
            }
            body(&r)
        }
        bus.publish(Event(kind: .record, id: id, status: r.status, error: r.error))
        return r
    }

    /// Возвращает в очередь то, что шло при прошлом выключении, и запускает разбор очереди.
    public func start() throws {
        for r in store.cards() where r.status == .running {
            try move(r.id, to: .queued)
        }
        guard loop == nil else { return }
        loop = Task { [wakes] in
            wake.yield()
            for await _ in wakes {
                while !stopping, !held, let id = next() {
                    await process(id)
                }
            }
        }
    }

    /// Останавливает очередь; текущая расшифровка прерывается и при следующем запуске пойдёт заново.
    public func stop() {
        stopping = true
        job?.task.cancel()
        loop?.cancel()
        wake.finish()
    }

    /// Ставит запись в очередь заново; settings, если заданы, меняют настройки.
    public func add(_ id: String, settings: Settings? = nil) throws {
        let r = try store.get(id)
        if r.status != .queued {
            try move(id, to: .queued) { r in
                if let settings { r.settings = settings }
            }
        } else if let settings {
            try store.update(id) { $0.settings = settings }
        }
        wake.yield()
    }

    /// Придерживает очередь на время записи созвона: начатая расшифровка доходит до конца, новые ждут.
    public func hold(_ on: Bool) {
        held = on
        if !on { wake.yield() }
    }

    /// Будит очередь после того, как запись в состоянии queued положили в хранилище напрямую.
    public func poke() {
        wake.yield()
    }

    /// Снимает запись с очереди или останавливает текущую расшифровку.
    public func cancel(_ id: String) throws {
        if let job, job.id == id {
            job.task.cancel()
            return
        }
        try move(id, to: .canceled)
    }

    /// Что расшифровывается сейчас.
    public nonisolated var progress: (id: String, progress: JobProgress)? {
        current.value
    }

    private func next() -> String? {
        store.cards().filter { $0.status == .queued }
            .min { ($0.queuedAt ?? $0.created) < ($1.queuedAt ?? $1.created) }?.id
    }

    private func process(_ id: String) async {
        let bus = bus, current = current
        // До перехода: кто увидел running, тот уже находит и ход работы.
        current.value = (id, JobProgress(stage: "готовлю"))
        guard let r = try? move(id, to: .running) else {
            current.value = nil
            return
        }
        let task = Task { [run] in
            try await Lane.shared.run {
                try await run(r) { p in
                    current.value = (id, p)
                    bus.publish(Event(kind: .progress, id: id, progress: p))
                }
            }
        }
        job = (id, task)
        let result = await task.result
        job = nil
        current.value = nil
        if stopping { return }
        switch result {
        case .success(let t):
            _ = try? move(id, to: .done) { [finish] r in
                r.setResult(t)
                finish(&r)
            }
        case .failure(let e) where task.isCancelled || e is CancellationError:
            _ = try? move(id, to: .canceled)
        case .failure(let e):
            // Название и файл: по одному номеру записи после удаления уже не понять, на чём падало.
            Log.error("расшифровка \(id) \"\(r.title)\" (\(r.files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")))", e)
            _ = try? move(id, to: .failed) { $0.error = e.localizedDescription }
        }
    }
}

public enum QueueError: LocalizedError, Equatable {
    case badMove(String, Status, Status)

    public var errorDescription: String? {
        switch self {
        case .badMove(let id, let from, let to): return "запись \(id): из \(from.rawValue) в \(to.rawValue) нельзя"
        }
    }
}
