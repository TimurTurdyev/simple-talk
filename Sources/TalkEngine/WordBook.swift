import Foundation
import TalkCore

/// Личный словарь: имена и термины, которые распознавание узнаёт по подсказке. Удалённые слова хранятся
/// с пометкой, чтобы телефон при обмене не вернул их обратно.
public final class WordBook: Sendable {
    private let file: URL
    private let list: Shared<[WordEntry]>

    public init(file: URL = Paths.data.appendingPathComponent("dictionary.json")) {
        self.file = file
        list = Shared((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([WordEntry].self, from: $0) } ?? [])
    }

    /// Вместе с удалёнными: для обмена с телефоном.
    public var all: [WordEntry] { list.value }

    public var active: [WordEntry] { list.value.filter { !$0.isDeleted } }

    static var now: Int { Int(Date().timeIntervalSince1970 * 1000) }

    /// Добавляет слова. Удалённое возвращается только по действию человека (правка, имя голоса, вручную),
    /// а не из контактов и календаря.
    public func add(_ entries: [WordEntry]) {
        guard !entries.isEmpty else { return }
        let manual: Set<String> = ["edit", "voice", "manual"]
        change { all in
            for e in entries {
                if let i = all.firstIndex(where: { $0.key == e.key }) {
                    guard all[i].isDeleted, manual.contains(e.source) else { continue }
                    all[i] = e
                } else {
                    all.append(e)
                }
            }
        }
    }

    public func add(word: String, kind: String, source: String = "manual") {
        guard let e = Glossary.entry(word, kind: kind, source: source, at: Self.now) else { return }
        add([e])
    }

    public func remove(_ key: String) {
        change { all in
            guard let i = all.firstIndex(where: { $0.key == key }), !all[i].isDeleted else { return }
            all[i].deleted = true
            all[i].updated_ms = max(Self.now, all[i].updated_ms + 1)
        }
    }

    /// Список с другого устройства: сливается со своим, возвращается итог.
    @discardableResult
    public func merge(_ incoming: [WordEntry]) -> [WordEntry] {
        change { all in all = Glossary.merge(all, incoming) }
        return list.value
    }

    private func change(_ body: (inout [WordEntry]) -> Void) {
        let data = list.withLock { all -> Data? in
            body(&all)
            all.sort { $0.key < $1.key }
            return try? JSONEncoder().encode(all)
        }
        try? data?.save(to: file)
    }
}
