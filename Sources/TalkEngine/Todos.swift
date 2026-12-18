import Foundation
import TalkCore

/// Свои задачи в todos.json рядом с записями; удалённые остаются с пометкой, чтобы обмен с телефоном их не вернул.
public final class TodoList: Sendable {
    private let file: URL
    private let items: Shared<[Todo]>

    public init(file: URL) {
        self.file = file
        items = Shared((try? Data(contentsOf: file)).flatMap { try? JSONDecoder.iso.decode([Todo].self, from: $0) } ?? [])
    }

    /// Вместе с удалёнными: для обмена с телефоном.
    public var all: [Todo] { items.value }

    /// Для показа: без удалённых, закреплённые сверху, потом новые.
    public var live: [Todo] {
        items.value.filter { !$0.deleted }.sorted { ($0.pinned ? 1 : 0, $0.created) > ($1.pinned ? 1 : 0, $1.created) }
    }

    public func get(_ id: String) -> Todo? { items.value.first { $0.id == id } }

    public func add(_ todo: Todo) {
        guard !todo.title.trimmingCharacters(in: .whitespaces).isEmpty || !todo.body.isEmpty else { return }
        create(todo)
    }

    /// Новая задача, даже пустая: её сразу открывают в редакторе.
    public func create(_ todo: Todo) {
        var t = todo
        let ms = Engine.ms(t.created)
        t.edit(Todo.Field.allCases, at: ms) { _ in }
        items.withLock { $0.append(t) }
        save()
    }

    /// Правка с Мака: поля получают время правки сейчас.
    public func edit(_ id: String, _ fields: [Todo.Field], at: Date = Date(), _ change: (inout Todo) -> Void) {
        items.withLock { all in
            if let i = all.firstIndex(where: { $0.id == id }) { all[i].edit(fields, at: Engine.ms(at), change) }
        }
        save()
    }

    public func remove(_ id: String) {
        edit(id, [.deleted]) { $0.deleted = true }
    }

    /// Задача с телефона: сливается со своей по полям, возвращается итог.
    @discardableResult
    public func put(_ incoming: Todo) -> Todo {
        let out = items.withLock { all -> Todo in
            if let i = all.firstIndex(where: { $0.id == incoming.id }) {
                all[i] = Todo.merge(all[i], incoming)
                return all[i]
            }
            all.append(incoming)
            return incoming
        }
        save()
        return out
    }

    /// Заметки о людях прежнего вида (person-notes.json) становятся своими задачами с этим человеком; файл остаётся рядом.
    public func adoptPersonNotes(_ old: URL, numbers: (String) -> [String]) {
        guard let data = try? Data(contentsOf: old) else { return }
        do {
            for (name, notes) in try JSONDecoder.iso.decode([String: [Note]].self, from: data) {
                for n in notes where get(n.id) == nil {
                    var t = Todo(id: n.id, title: n.text, created: n.created)
                    t.person = Todo.Person(name: name, numbers: numbers(name))
                    create(t)
                }
            }
            try FileManager.default.moveItem(at: old, to: old.deletingPathExtension().appendingPathExtension("migrated.json"))
        } catch {
            Log.error("заметки о людях", error)
        }
    }

    private func save() {
        do {
            try JSONEncoder.iso.encode(items.value).save(to: file)
        } catch {
            Log.error("задачи", error)
        }
    }
}

extension Promise {
    /// День срока обещания: поставленный руками или от дня разговора, в котором его дали.
    public func dueDate(said: Date) -> Date? {
        if let dueOn { return Self.dayFormat.date(from: dueOn).map { Calendar.current.startOfDay(for: $0) } }
        return due.isEmpty ? nil : DueDate.resolve(due, from: said)
    }

    /// Срок для подсказок помощнику и выгрузки: как прозвучал или поставленный день ("27 октября").
    public var dueWords: String {
        guard let dueOn else { return due }
        return Self.dayFormat.date(from: dueOn).map(Self.wordsFormat.string) ?? ""
    }

    /// Обмен с телефоном: "yyyy-MM-dd" в поясе Мака.
    public static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static let wordsFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d MMMM"
        f.locale = Locale(identifier: "ru_RU")
        return f
    }()
}
