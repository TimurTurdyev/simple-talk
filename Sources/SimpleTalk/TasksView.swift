import SwiftUI
import TalkCore
import TalkEngine

/// Задачи: свои, лентой по срокам.
struct TasksView: View {
    @Environment(AppModel.self) private var model
    @State private var filter = Filter.open
    @State private var shown = 100

    enum Filter: String, CaseIterable {
        case open = "Открытые"
        case all = "Все"
    }

    private var rows: [Todo] {
        model.todos.filter { filter == .all || !$0.done }
    }

    var body: some View {
        Page("Задачи", subtitle: subtitle, width: 820) {
            Picker("", selection: $filter) {
                ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        } content: {
            TaskInput(placeholder: "Новая задача: позвонить Борису в пятницу")
            let rows = rows
            if rows.isEmpty {
                EmptyState(filter == .open ? "Открытых задач нет" : "Задач пока нет",
                           "Добавляйте строкой выше: срок берется из слов, \"в пятницу\", \"до 25 октября\".")
            }
            ForEach(Todo.grouped(Array(rows.prefix(shown))), id: \.title) { g in
                VStack(alignment: .leading, spacing: 0) {
                    Text(g.title).font(.callout.weight(.semibold)).foregroundStyle(g.late ? Theme.voices[3] : .secondary)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(g.rows) { todo in
                            TodoRow(todo: todo)
                            Divider().opacity(0.5)
                        }
                    }
                }
            }
            MoreButton(left: rows.count - shown) { shown += 200 }
        }
        .onChange(of: filter) { shown = 100 }
    }

    private var subtitle: String {
        let n = model.todos.filter { !$0.done }.count
        let due = model.dueCount
        return n == 0 ? "Открытых задач нет." : "\(n) \(plural(n, "открыта", "открыты", "открыто"))" + (due > 0 ? ", на сегодня и просрочено \(due)." : ".")
    }
}

extension Todo {
    /// По сроку: просроченные сверху, без срока - после датированных, сделанные - в конце.
    /// Закрепленные - первыми в своей группе.
    static func grouped(_ todos: [Todo]) -> [(title: String, late: Bool, rows: [Todo])] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        let week = cal.date(byAdding: .day, value: 7, to: today)!
        var out: [(title: String, late: Bool, rows: [Todo])] = [
            ("Просрочено", true, []), ("Сегодня", false, []), ("Завтра", false, []), ("На неделе", false, []),
            ("Позже", false, []), ("Без срока", false, []), ("Сделано", false, []),
        ]
        for t in todos {
            let i: Int
            if t.done { i = 6 } else if let d = t.dueAt.map(cal.startOfDay) {
                i = d < today ? 0 : d == today ? 1 : d == tomorrow ? 2 : d < week ? 3 : 4
            } else { i = 5 }
            out[i].rows.append(t)
        }
        for i in out.indices {
            out[i].rows.sort { a, b in
                if a.pinned != b.pinned { return a.pinned }
                if i <= 4, a.dueAt != b.dueAt { return (a.dueAt ?? .distantFuture) < (b.dueAt ?? .distantFuture) }
                return a.created > b.created
            }
        }
        return out.filter { !$0.rows.isEmpty }
    }
}

/// Одна строка ввода задачи: срок берётся из самой строки ("в пятницу", "до 25 октября"), его можно снять.
/// Return - создать, Cmd-Return - создать и открыть редактор.
struct TaskInput: View {
    @Environment(AppModel.self) private var model
    let placeholder: String
    var person: Person?
    var topic: String?
    @State private var draft = ""
    @State private var keepDue = true

    var body: some View {
        let parsed = DueDate.split(draft, from: Date())
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField(placeholder, text: $draft).textFieldStyle(.field).onSubmit { add(open: false) }
                Button("Подробнее") { add(open: true) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Создать и открыть: текст, пункты, человек, тема (Cmd-Return)")
            }
            if keepDue, let d = parsed.due, let phrase = parsed.phrase {
                HStack(spacing: 6) {
                    Label("срок \(Theme.day(d))", systemImage: "calendar").foregroundStyle(Theme.voices[3])
                    Text("из слов \"\(phrase)\"").foregroundStyle(.secondary)
                    Button { keepDue = false } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Без срока: слова останутся в названии")
                }
                .font(.caption)
            }
        }
        .onChange(of: draft) { if draft.isEmpty { keepDue = true } }
    }

    private func add(open: Bool) {
        let parsed: (title: String, due: Date?, phrase: String?) = keepDue ? DueDate.split(draft, from: Date()) : (draft.trimmingCharacters(in: .whitespaces), nil, nil)
        guard !parsed.title.isEmpty else {
            if open { model.newTask(topic: topic, person: person) }
            return
        }
        let id = model.addTodo(parsed.title, day: parsed.due, person: person)
        if let topic { model.editTodo(id, [.topic]) { $0.topic = topic } }
        if open { model.selection = Nav.task(id) }
        draft = ""
    }
}
