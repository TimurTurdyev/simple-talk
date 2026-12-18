import EventKit
import SwiftUI
import TalkCore
import TalkEngine

/// Что лежит на дне календаря: разговор, обещание из разговора или своя задача.
struct DayItems {
    var records: [RecordCard] = []
    var promises: [(record: RecordCard, promise: Promise)] = []
    var todos: [Todo] = []

    var isEmpty: Bool { records.isEmpty && promises.isEmpty && todos.isEmpty }
}

/// Календарь: разговоры по дням и сроки обещаний на настоящих датах.
struct CalendarView: View {
    @Environment(AppModel.self) private var model
    @State private var month = Calendar.current.startOfMonth(Date())
    @State private var picked = Calendar.current.startOfDay(for: Date())
    @State private var wide = true

    private let cal = Calendar.current

    /// Всё, что есть в разговорах и задачах, разложенное по дням.
    private var byDay: [Date: DayItems] {
        var out: [Date: DayItems] = [:]
        for r in model.records where r.status == .done {
            out[cal.startOfDay(for: r.recorded), default: DayItems()].records.append(r)
            for p in r.promises ?? [] where p.open {
                if let d = p.dueDate(said: r.recorded) { out[cal.startOfDay(for: d), default: DayItems()].promises.append((r, p)) }
            }
        }
        for t in model.todos where !t.done {
            if let d = t.dueDate { out[cal.startOfDay(for: d), default: DayItems()].todos.append(t) }
        }
        for k in out.keys { out[k]!.records.sort { $0.recorded < $1.recorded } }
        return out
    }

    var body: some View {
        let days = byDay
        let today = cal.startOfDay(for: Date())
        let overdue = days.filter { $0.key < today }.values.reduce(into: DayItems()) { acc, d in
            acc.promises += d.promises
            acc.todos += d.todos
        }
        Page(monthTitle, subtitle: subtitle(days), width: .infinity) {
            HStack(spacing: 8) {
                Button("Сегодня") { month = cal.startOfMonth(Date()); picked = today }
                ControlGroup {
                    Button { shift(-1) } label: { Image(systemName: "chevron.left") }.help("Прошлый месяц")
                    Button { shift(1) } label: { Image(systemName: "chevron.right") }.help("Следующий месяц")
                }
                .fixedSize()
            }
            .controlSize(.large)
        } content: {
            let side = VStack(alignment: .leading, spacing: 28) {
                DayDetail(day: picked, items: days[picked] ?? DayItems())
                if !overdue.promises.isEmpty || !overdue.todos.isEmpty {
                    OverdueBlock(items: overdue)
                }
            }
            if wide {
                HStack(alignment: .top, spacing: 32) {
                    MonthGrid(month: $month, days: days, picked: $picked)
                    side.frame(width: 340, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 28) {
                    MonthGrid(month: $month, days: days, picked: $picked)
                    side
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1040 } action: { wide = $0 }
    }

    private var monthTitle: String {
        let c = cal.dateComponents([.year, .month], from: month)
        let names = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь", "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"]
        return names[c.month! - 1] + (c.year == cal.component(.year, from: Date()) ? "" : " \(c.year!)")
    }

    private func subtitle(_ days: [Date: DayItems]) -> String {
        let inMonth = days.filter { cal.isDate($0.key, equalTo: month, toGranularity: .month) }.values
        let talks = inMonth.reduce(0) { $0 + $1.records.count }
        let dues = inMonth.reduce(0) { $0 + $1.promises.count + $1.todos.count }
        let said = talks == 0 ? "Разговоров нет" : "\(talks) \(plural(talks, "разговор", "разговора", "разговоров"))"
        return dues == 0 ? said : said + ", \(dues) \(plural(dues, "срок", "срока", "сроков"))"
    }

    private func shift(_ n: Int) {
        month = cal.date(byAdding: .month, value: n, to: month) ?? month
    }
}

extension Calendar {
    func startOfMonth(_ d: Date) -> Date {
        date(from: dateComponents([.year, .month], from: d)) ?? d
    }
}

/// Сетка месяца с понедельника на шесть недель: в клетке разговоры строчками цветом людей и сроки.
struct MonthGrid: View {
    @Environment(AppModel.self) private var model
    @Binding var month: Date
    let days: [Date: DayItems]
    @Binding var picked: Date
    private let cal = Calendar.current

    var body: some View {
        let offset = (cal.component(.weekday, from: month) + 5) % 7
        let start = cal.date(byAdding: .day, value: -offset, to: month) ?? month
        let cells = (0..<42).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
        let weeks = (offset + (cal.range(of: .day, in: .month, for: month)?.count ?? 30) + 6) / 7
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"].enumerated()), id: \.offset) { i, d in
                    Text(d).font(.callout.weight(.medium)).foregroundStyle(i >= 5 ? .tertiary : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                }
            }
            .padding(.bottom, 8)
            VStack(spacing: 0) {
                ForEach(0..<weeks, id: \.self) { w in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { i in
                            let day = cells[w * 7 + i]
                            DayCell(day: day, items: days[day] ?? DayItems(), inMonth: cal.isDate(day, equalTo: month, toGranularity: .month),
                                    weekend: i >= 5, picked: day == picked) {
                                picked = day
                                if !cal.isDate(day, equalTo: month, toGranularity: .month) { month = cal.startOfMonth(day) }
                            }
                            if i < 6 { Divider() }
                        }
                    }
                    if w < weeks - 1 { Divider() }
                }
            }
            .background(Color.primary.opacity(0.015))
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.1)))
        }
    }
}

/// Клетка дня: число, до трёх строчек разговоров и сроков, остальное - "+ ещё".
private struct DayCell: View {
    @Environment(AppModel.self) private var model
    let day: Date
    let items: DayItems
    let inMonth: Bool
    let weekend: Bool
    let picked: Bool
    let pick: () -> Void
    @State private var hover = false

    var body: some View {
        let today = Calendar.current.isDateInToday(day)
        let lines = self.lines
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(Calendar.current.component(.day, from: day))")
                    .font(.callout.weight(today ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(today ? AnyShapeStyle(.white) : inMonth ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .frame(minWidth: 24, minHeight: 24)
                    .background(today ? Theme.ink : .clear, in: .circle)
                    .padding(.bottom, 2)
                ForEach(Array(lines.prefix(3).enumerated()), id: \.offset) { _, l in
                    HStack(spacing: 5) {
                        if l.due {
                            Image(systemName: "calendar").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.voices[3])
                        } else {
                            Capsule().fill(l.color).frame(width: 3, height: 11)
                        }
                        Text(l.text).font(.caption).lineLimit(1)
                            .foregroundStyle(l.due ? AnyShapeStyle(Theme.voices[3]) : AnyShapeStyle(.primary))
                    }
                    .opacity(inMonth ? 1 : 0.5)
                }
                if lines.count > 3 {
                    Text("ещё \(lines.count - 3)").font(.caption2).foregroundStyle(.secondary).padding(.leading, 8)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
            .background(background)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }

    private var background: Color {
        if picked { return Theme.ink.opacity(0.11) }
        if hover { return Color.primary.opacity(0.04) }
        return weekend || !inMonth ? Color.primary.opacity(0.025) : .clear
    }

    private var lines: [(text: String, color: Color, due: Bool)] {
        // Сроки первыми: их нельзя пропустить, а разговоры дня видны и в списке справа.
        items.promises.map { ($0.promise.what, Theme.voices[3], true) }
            + items.todos.map { ($0.heading, Theme.voices[3], true) }
            + items.records.map { r in (Format.time(r.recorded) + " " + model.title(r), color(r), false) }
    }

    /// Строчка разговора - цветом собеседника, если он назван; иначе чернила.
    private func color(_ r: RecordCard) -> Color {
        if let name = r.names.values.first(where: { !People.isSelf($0, selfName: model.engine.me.value) }) { return Theme.person(name) }
        return Theme.ink.opacity(0.6)
    }
}

/// Выбранный день: разговоры, сроки и своя задача на этот день.
struct DayDetail: View {
    @Environment(AppModel.self) private var model
    let day: Date
    let items: DayItems
    @State private var draft = ""

    var body: some View {
        let cal = Calendar.current
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(cal.isDateInToday(day) ? "Сегодня" : cal.isDateInTomorrow(day) ? "Завтра" : cal.isDateInYesterday(day) ? "Вчера" : weekday)
                    .font(.callout).foregroundStyle(.secondary)
                Text(Theme.day(day)).font(Theme.title)
            }
            if items.isEmpty {
                Text("В этот день ни разговоров, ни сроков.").foregroundStyle(.secondary)
            }
            if !items.records.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(items.records) { r in DayRecordRow(record: r) }
                }
            }
            if !items.promises.isEmpty || !items.todos.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    SectionTitle("Сроки", count: items.promises.count + items.todos.count)
                    ForEach(items.promises, id: \.promise.id) { PromiseRow(record: $0.record, promise: $0.promise, compact: true) }
                    ForEach(items.todos) { TodoRow(todo: $0, compact: true) }
                }
            }
            if day >= cal.startOfDay(for: Date()) {
                TextField("Задача на этот день", text: $draft)
                    .textFieldStyle(.field)
                    .onSubmit {
                        guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        model.addTodo(draft, day: day)
                        draft = ""
                    }
            }
        }
    }

    private var weekday: String {
        let names = ["воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота"]
        return names[Calendar.current.component(.weekday, from: day) - 1].capitalized
    }
}

/// Разговор в списке дня: время, вид, название и длительность.
private struct DayRecordRow: View {
    @Environment(AppModel.self) private var model
    let record: RecordCard
    @State private var hover = false

    var body: some View {
        Button { model.selection = record.id } label: {
            HStack(spacing: 10) {
                Text(Format.time(record.recorded)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Image(systemName: model.kind(record).icon).foregroundStyle(Theme.ink).frame(width: 18)
                Text(model.title(record)).lineLimit(1)
                Spacer(minLength: 4)
                if let d = record.duration {
                    Text(Format.clock(d)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(hover ? Color.primary.opacity(0.05) : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .padding(.horizontal, -8)
    }
}

/// Просроченное по всем дням: отдельным блоком, чтобы не терялось в месяце.
private struct OverdueBlock: View {
    @Environment(AppModel.self) private var model
    let items: DayItems

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                SectionTitle("Срок прошёл", count: items.promises.count + items.todos.count)
            }
            .foregroundStyle(Theme.voices[3])
            .padding(.bottom, 2)
            ForEach(items.todos.prefix(6)) { TodoRow(todo: $0, compact: true) }
            ForEach(items.promises.prefix(max(0, 6 - items.todos.count)), id: \.promise.id) { PromiseRow(record: $0.record, promise: $0.promise, compact: true) }
            let total = items.promises.count + items.todos.count
            if total > 6 {
                Button("Все просроченные: \(total)") { model.selection = Nav.promises }.buttonStyle(.link).padding(.top, 6)
            }
        }
        .padding(14)
        .background(Theme.voices[3].opacity(0.07), in: .rect(cornerRadius: 12))
    }
}

/// Своя задача: галочка, текст, срок, ссылка на разговор; правой кнопкой - в Напоминания и Календарь.
struct TodoRow: View {
    @Environment(AppModel.self) private var model
    let todo: Todo
    var compact = false
    var showTopic = true

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Check(on: Binding(get: { todo.done }, set: { model.setTodo(todo.id, done: $0) }), size: compact ? 17 : 19)
            if todo.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 3) {
                Button { model.selection = Nav.task(todo.id) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(todo.heading.isEmpty ? "Без названия" : todo.heading).font(compact ? .callout : Theme.transcript)
                            .strikethrough(todo.done).foregroundStyle(todo.done ? .secondary : .primary)
                        if let more = todo.preview {
                            Text(more).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Открыть задачу")
                HStack(spacing: 8) {
                    if let d = todo.dueDate {
                        Label(Theme.day(d) + (todo.dueTime.map { ", \($0)" } ?? ""), systemImage: "calendar")
                            .foregroundStyle(Theme.voices[3])
                    }
                    if let p = todo.person {
                        Button { model.selection = Nav.person(p.name) } label: { Label(Theme.phone(p.name), systemImage: "person") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    if showTopic, let id = todo.topic, let t = model.topic(id) {
                        Button { model.selection = Nav.topic(t.id) } label: { Label(t.name, systemImage: "folder") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    if let id = todo.record, let r = model.record(id) {
                        Button("\(r.title)" + (todo.at.map { ", \(Format.clock($0))" } ?? "")) { model.open(r.id, at: todo.at ?? 0) }
                            .buttonStyle(.plain).foregroundStyle(Theme.ink)
                    }
                }
                .font(.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, compact ? 6 : 8)
        .contextMenu {
            Button("Добавить в Напоминания") { Task { await AppleTasks.reminder(todo.heading, notes: nil, due: todo.dueDate, model: model) } }
            if let d = todo.dueDate {
                Button("Добавить в Календарь") { Task { await AppleTasks.event(todo.heading, notes: nil, day: d, model: model) } }
            }
            Button("Открыть") { model.selection = Nav.task(todo.id) }
            Divider()
            Button("Удалить", role: .destructive) { model.removeTodo(todo.id) }
        }
    }
}

/// Напоминания и Календарь macOS: задача уходит туда с настоящей датой срока.
enum AppleTasks {
    @MainActor
    static func reminder(_ title: String, notes: String?, due: Date?, model: AppModel) async {
        let store = EKEventStore()
        do {
            guard try await store.requestFullAccessToReminders() else {
                model.alert = "Нет доступа к Напоминаниям: Системные настройки -> Конфиденциальность -> Напоминания"
                return
            }
            let r = EKReminder(eventStore: store)
            r.title = title
            r.notes = notes
            if let due { r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: due) }
            r.calendar = store.defaultCalendarForNewReminders()
            try store.save(r, commit: true)
            model.alert = "Добавлено в Напоминания: \(title)" + (due.map { ", срок \(Theme.day($0))" } ?? "")
        } catch {
            model.fail(error)
        }
    }

    @MainActor
    static func event(_ title: String, notes: String?, day: Date, model: AppModel) async {
        let store = EKEventStore()
        do {
            guard try await store.requestFullAccessToEvents() else {
                model.alert = "Нет доступа к Календарю: Системные настройки -> Конфиденциальность -> Календари"
                return
            }
            let e = EKEvent(eventStore: store)
            e.title = title
            e.notes = notes
            e.isAllDay = true
            e.startDate = Calendar.current.startOfDay(for: day)
            e.endDate = e.startDate
            e.calendar = store.defaultCalendarForNewEvents
            try store.save(e, span: .thisEvent)
            model.alert = "Добавлено в Календарь на \(Theme.day(day)): \(title)"
        } catch {
            model.fail(error)
        }
    }
}
