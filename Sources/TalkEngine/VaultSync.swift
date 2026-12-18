import Foundation

/// Выгрузка в Obsidian без приложения Мака (Windows, Linux): после изменений, частые подряд - одной пачкой.
public actor VaultSync {
    public struct State: Codable, Sendable, Equatable {
        public var folder: String
        public var synced: Date?
        public var written = 0
        public var removed = 0
        public var error: String?

        public init(folder: String, synced: Date? = nil) {
            self.folder = folder
            self.synced = synced
        }
    }

    private let engine: Engine
    private let folder: @Sendable () -> URL?
    private var pending: Task<Void, Never>?
    private var last: State?

    public init(engine: Engine, folder: @escaping @Sendable () -> URL?) {
        self.engine = engine
        self.folder = folder
    }

    /// Что было в последний раз; пустая папка - выгрузка выключена.
    public var state: State {
        guard let f = folder() else { return State(folder: "") }
        return last.flatMap { $0.folder == f.path ? $0 : nil } ?? State(folder: f.path)
    }

    public func poke(after delay: Duration = .seconds(3)) {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await run()
        }
    }

    public func run() async {
        guard let f = folder() else { return }
        let engine = engine
        let result = await Task.detached(priority: .utility) {
            // Голоса удалённых заметок - не разговоры, как в списке записей.
            let gone = Set(engine.todos.all.filter(\.deleted).map(\.id))
            let cards = engine.store.cards().filter { $0.task.map(gone.contains) ?? true }
            return Result {
                try Vault(folder: f).sync(cards: cards, stamp: engine.store.stamp, load: { try? engine.store.get($0) },
                                          people: engine.people(), todos: engine.todos.live, selfName: engine.me.value)
            }
        }.value
        var s = State(folder: f.path, synced: Date())
        switch result {
        case .success(let r):
            s.written = r.written
            s.removed = r.removed
        case .failure(let e):
            Log.error("выгрузка в заметки", e)
            s.error = e.localizedDescription
        }
        last = s
    }
}
