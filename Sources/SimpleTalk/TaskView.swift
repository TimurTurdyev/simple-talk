import AppKit
import SwiftUI
import TalkCore
import TalkEngine

/// Своя задача как заметка: заголовок - само поле, под ним метки срока, человека и темы, дальше текст и пункты.
/// Правка сохраняется сама.
struct TaskView: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var title = ""
    @State private var text = ""
    @State private var drafts: [String: String] = [:]
    @State private var loaded: String?
    @State private var saving: Task<Void, Never>?
    @State private var saved = false
    @State private var deleting = false
    @State private var item: String?
    @FocusState private var focus: Field?

    enum Field: Hashable {
        case title, body
    }

    var body: some View {
        if let t = model.todo(id), !t.deleted {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header(t)
                    TaskChips(todo: t)
                    note
                    items(t)
                    if let v = model.voice(for: id) { HeardCard(record: v, at: nil) }
                    if let r = t.record.flatMap(model.record) { HeardCard(record: r, at: t.at ?? 0) }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, 48)
                .padding(.top, 36)
                .padding(.bottom, 48)
                .frame(maxWidth: .infinity)
            }
            .onAppear { load(t) }
            .onChange(of: id) { if let t = model.todo(id) { load(t) } }
            .task(id: id) {
                // Фокус ставится после появления окна: сразу при открытии поле ещё не в нём.
                try? await Task.sleep(for: .milliseconds(150))
                if title.isEmpty && text.isEmpty { focus = .title }
            }
            .onDisappear {
                saveNow()
                // Открыли новую задачу и ничего не написали - пустую не оставляем.
                if let t = model.todo(id), t.title.isEmpty, t.body.isEmpty, t.items.allSatisfy(\.deleted), t.dueOn == nil, t.person == nil {
                    model.removeTodo(id)
                }
            }
            .confirmationDialog("Удалить задачу?", isPresented: $deleting) {
                Button("Удалить", role: .destructive) {
                    model.removeTodo(id)
                    model.selection = Nav.promises
                }
            } message: {
                Text("На телефоне она тоже пропадёт." + (model.voice(for: id) == nil ? "" : " Голос останется обычной записью."))
            }
        } else {
            Page("Задачи нет") {
                EmptyState("Задачу удалили", "На телефоне или здесь.") {
                    Button("К задачам") { model.selection = Nav.promises }
                }
            }
        }
    }

    private func header(_ t: Todo) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if !title.trimmingCharacters(in: .whitespaces).isEmpty {
                Check(on: Binding(get: { t.done }, set: { done in model.editTodo(id, [.done]) { $0.done = done } }), size: 24)
            }
            VStack(alignment: .leading, spacing: 6) {
                TextField("Новая задача", text: $title, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.headline)
                    .strikethrough(t.done)
                    .focused($focus, equals: .title)
                    .onChange(of: title) { saveSoon() }
                    .onSubmit { focus = .body }
                Text(stamp(t)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            Menu {
                Button("Удалить...", role: .destructive) { deleting = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            Button("Готово") {
                saveNow()
                let to = model.back.flatMap { $0 == Nav.task(id) ? nil : $0 } ?? Nav.promises
                model.selection = to
            }
            .keyboardShortcut(.cancelAction)
            .help("Всё сохраняется само; вернуться туда, откуда открыли задачу (Esc)")
        }
    }

    private func stamp(_ t: Todo) -> String {
        "создана \(Theme.when(t.created))" + (t.done ? ", сделано" : "") + (saved ? ", сохранено" : ", сохраняется само")
    }

    /// Текст без рамки, растёт вместе с собой: высоту задаёт невидимая копия текста.
    private var note: some View {
        ZStack(alignment: .topLeading) {
            Text(text.isEmpty ? " " : text + "\n")
                .font(Theme.transcript)
                .padding(.horizontal, 5)
                .opacity(0)
            TextEditor(text: $text)
                .font(Theme.transcript)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .focused($focus, equals: .body)
                .onChange(of: text) { saveSoon() }
            if text.isEmpty {
                Text("Заметка").font(Theme.transcript).foregroundStyle(.tertiary).padding(.horizontal, 5).allowsHitTesting(false)
            }
        }
        .frame(minHeight: 60, alignment: .topLeading)
    }

    @ViewBuilder
    private func items(_ t: Todo) -> some View {
        let live = t.items.filter { !$0.deleted }
        let ordered = live.filter { !$0.done } + live.filter(\.done)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(ordered) { i in
                HStack(spacing: 10) {
                    Check(on: Binding(get: { i.done }, set: { done in editItem(i.id) { $0.done = done } }), size: 17)
                    ItemTextField(text: Binding(get: { drafts[i.id] ?? i.text }, set: { drafts[i.id] = $0; saveSoon() }),
                                  done: i.done, focused: item == i.id,
                                  onFocus: { on in
                                      if on { item = i.id } else { leave(i.id) }
                                  },
                                  onReturn: { addItem(after: i.id) },
                                  onEmptyBackspace: { removeItem(i.id, ordered) })
                }
                .padding(.vertical, 3)
                .draggable(i.id)
                .dropDestination(for: String.self) { ids, _ in
                    guard let moved = ids.first, moved != i.id else { return false }
                    move(moved, before: i.id)
                    return true
                }
            }
            Button { addItem(after: nil) } label: {
                Label("Добавить пункт", systemImage: "plus")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.top, 4)
        }
    }

    private func editItem(_ item: String, _ change: @escaping (inout Todo.Item) -> Void) {
        let ms = Engine.ms(Date())
        model.editTodo(id, []) { t in
            guard let i = t.items.firstIndex(where: { $0.id == item }) else { return }
            change(&t.items[i])
            t.items[i].updated_ms = max(ms, t.items[i].updated_ms + 1)
        }
    }

    /// Return в пункте: следующий пункт сразу под ним, курсор - в него.
    private func addItem(after: String?) {
        saveNow()
        let new = Todo.Item(text: "", updated_ms: Engine.ms(Date()))
        model.editTodo(id, [.items]) { t in
            let at = after.flatMap { a in t.items.firstIndex { $0.id == a } }.map { $0 + 1 } ?? t.items.count
            t.items.insert(new, at: at)
        }
        item = new.id
    }

    /// Backspace в пустом пункте: пункт уходит, курсор - в конец предыдущего.
    private func removeItem(_ i: String, _ ordered: [Todo.Item]) {
        let prev = ordered.firstIndex { $0.id == i }.flatMap { $0 > 0 ? ordered[$0 - 1].id : nil }
        drafts[i] = nil
        editItem(i) { $0.deleted = true }
        item = prev
        if prev == nil { focus = .body }
    }

    /// Ушли из пункта: текст сохраняется, пустой пункт убирается.
    private func leave(_ i: String) {
        if item == i { item = nil }
        guard let t = model.todo(id), let it = t.items.first(where: { $0.id == i }), !it.deleted else { return }
        let w = (drafts[i] ?? it.text).trimmingCharacters(in: .whitespacesAndNewlines)
        drafts[i] = nil
        if w.isEmpty {
            editItem(i) { $0.deleted = true }
        } else if w != it.text {
            editItem(i) { $0.text = w }
        }
    }

    private func move(_ moved: String, before target: String) {
        model.editTodo(id, [.items]) { t in
            guard let from = t.items.firstIndex(where: { $0.id == moved }) else { return }
            let it = t.items.remove(at: from)
            let to = t.items.firstIndex { $0.id == target } ?? t.items.count
            t.items.insert(it, at: to)
        }
    }

    private func load(_ t: Todo) {
        guard loaded != t.id else { return }
        loaded = t.id
        title = t.title
        text = t.body
        drafts = [:]
        saved = false
    }

    /// Текст сохраняется не на каждую букву: через полсекунды после последней.
    private func saveSoon() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    private func saveNow() {
        guard loaded == id, let t = model.todo(id) else { return }
        var fields: [Todo.Field] = []
        if title != t.title { fields.append(.title) }
        if text != t.body { fields.append(.body) }
        let typed = drafts.filter { d in t.items.contains { $0.id == d.key && $0.text != d.value && !d.value.isEmpty } }
        guard !fields.isEmpty || !typed.isEmpty else { return }
        let (title, text) = (title, text)
        if !fields.isEmpty { model.editTodo(id, fields) { $0.title = title; $0.body = text } }
        for (i, w) in typed { editItem(i) { $0.text = w } }
        saved = true
    }
}

/// Метки под заголовком: срок, человек, тема, закрепить. Пустая метка бледная и с плюсом.
private struct TaskChips: View {
    @Environment(AppModel.self) private var model
    let todo: Todo
    @State private var picking = false
    @State private var choosing = false
    @State private var day = Date()
    @State private var timed = false
    @State private var time = Date()

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button("Сегодня") { setDue(offset(0), todo.dueTime) }
                Button("Завтра") { setDue(offset(1), todo.dueTime) }
                Button("В понедельник") {
                    setDue(Calendar.current.nextDate(after: Date(), matching: DateComponents(weekday: 2), matchingPolicy: .nextTime), todo.dueTime)
                }
                Button("Выбрать день и время...") { openDay() }
                if todo.dueDate != nil {
                    Divider()
                    Button("Без срока") { setDue(nil, nil) }
                }
            } label: {
                Label(todo.dueDate.map { Theme.day($0) + (todo.dueTime.map { ", \($0)" } ?? "") } ?? "Срок", systemImage: "calendar")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .chip(todo.dueDate == nil)
            .popover(isPresented: $picking) { dayPicker }

            Button { choosing = true } label: {
                Label(todo.person.map { Theme.phone($0.name) } ?? "Человек", systemImage: "person")
            }
            .buttonStyle(.plain)
            .chip(todo.person == nil)
            .popover(isPresented: $choosing) {
                PersonPicker(first: model.topic(todo.topic)?.active ?? [], none: todo.person == nil ? nil : "Без человека") { pick in
                    model.editTodo(todo.id, [.person]) { $0.person = pick.map { Todo.Person(name: $0.name, numbers: $0.numbers) } }
                    choosing = false
                }
            }

            Menu {
                ForEach(model.topics.filter { !$0.archived || $0.id == todo.topic }) { t in
                    Button(t.name) { model.editTodo(todo.id, [.topic]) { $0.topic = t.id } }
                }
                if todo.topic != nil {
                    Divider()
                    Button("Без темы") { model.editTodo(todo.id, [.topic]) { $0.topic = nil } }
                }
            } label: {
                Label(model.topic(todo.topic)?.name ?? "Тема", systemImage: "folder")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .chip(todo.topic == nil)

            Button { model.editTodo(todo.id, [.pinned]) { $0.pinned.toggle() } } label: {
                Label(todo.pinned ? "Закреплено" : "Закрепить", systemImage: todo.pinned ? "pin.fill" : "pin")
            }
            .buttonStyle(.plain)
            .chip(!todo.pinned)
            .help("Закреплённые задачи стоят первыми в своей группе")
        }
        .font(.callout)
    }

    private var dayPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            DatePicker("", selection: $day, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
            Toggle("Время", isOn: $timed)
            if timed { DatePicker("", selection: $time, displayedComponents: .hourAndMinute).labelsHidden() }
            HStack {
                Spacer()
                Button("Отмена") { picking = false }
                Button("Поставить") {
                    setDue(day, timed ? Self.clock.string(from: time) : nil)
                    picking = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
    }

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Время без дня не ставится.
    private func setDue(_ day: Date?, _ time: String?) {
        model.editTodo(todo.id, [.due]) { $0.dueOn = day.map(Todo.day.string); $0.dueTime = day == nil ? nil : time }
    }

    private func offset(_ days: Int) -> Date? {
        Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: Date()))
    }

    private func openDay() {
        day = todo.dueDate ?? Date()
        timed = todo.dueTime != nil
        time = todo.dueAt ?? Date()
        picking = true
    }
}

extension View {
    /// Метка-капсула; пустая - бледнее.
    func chip(_ empty: Bool) -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(empty ? 0.035 : 0.08), in: .capsule)
            .foregroundStyle(empty ? .secondary : .primary)
            .tint(empty ? .secondary : .primary)
    }
}

/// Выбор человека: сверху люди темы, потом недавние собеседники; поиск по имени и номеру, свободное имя тоже можно.
struct PersonPicker: View {
    @Environment(AppModel.self) private var model
    var first: [Topic.Member] = []
    /// Подпись строки "убрать человека"; nil - строки нет.
    var none: String?
    let pick: ((name: String, numbers: [String])?) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let list = candidates(q)
        VStack(alignment: .leading, spacing: 6) {
            TextField("Имя или номер", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit {
                    if let c = list.first { pick(c) } else if !q.isEmpty { pick(free(q)) }
                }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.offset) { _, c in
                        row(Theme.phone(c.name), c.numbers.first.map(Theme.phone)) { pick(c) }
                    }
                    if !q.isEmpty && !list.contains(where: { Glossary.key($0.name) == Glossary.key(q) }) {
                        row("+ \(q)", list.isEmpty ? nil : "новый человек") { pick(free(q)) }
                    }
                    if let none {
                        Divider().padding(.vertical, 4)
                        row(none, nil) { pick(nil) }
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(10)
        .frame(width: 300)
        .onAppear { focused = true }
    }

    private func row(_ title: String, _ detail: String?, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).lineLimit(1)
                Spacer(minLength: 8)
                if let detail, detail != title { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func free(_ name: String) -> (name: String, numbers: [String]) {
        (name, model.engine.contacts.all.filter { Glossary.samePerson($0.value, name) }.map(\.key).sorted())
    }

    private func candidates(_ q: String) -> [(name: String, numbers: [String])] {
        let digits = q.filter(\.isNumber)
        var out: [(name: String, numbers: [String])] = []
        let all = first.map { ($0.name.isEmpty ? $0.numbers.first ?? "" : $0.name, $0.numbers) }
            + model.people.sorted { $0.last > $1.last }.map { ($0.name, $0.numbers) }
        for c in all where !c.0.isEmpty && !out.contains(where: { $0.name == c.0 }) {
            let hit = q.isEmpty || c.0.localizedCaseInsensitiveContains(q)
                || (digits.count >= 3 && c.1.contains { $0.filter(\.isNumber).contains(digits) })
            if hit { out.append((c.0, c.1)) }
            if out.count == 12 { break }
        }
        return out
    }
}

/// Запись при задаче: голос заметки или разговор, откуда задача. Послушать, прочитать, открыть.
private struct HeardCard: View {
    @Environment(AppModel.self) private var model
    let record: RecordCard
    /// Секунда разговора, откуда задача; nil - это голос самой заметки.
    let at: Double?
    @State private var player: Player?
    @State private var lines: [Reply] = []
    @State private var all = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button(action: listen) {
                    Image(systemName: player?.playing == true ? "pause.circle.fill" : "play.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink)
                .help(at == nil ? "Послушать" : "Послушать это место")
                VStack(alignment: .leading, spacing: 1) {
                    Text(at == nil ? "Голосовая заметка, \(Format.clock(record.duration ?? 0))"
                         : "Из разговора: \(model.title(record)), \(Theme.day(record.recorded))")
                    if let p = player, p.duration > 0 {
                        Text("\(Format.clock(p.time)) из \(Format.clock(p.duration))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Button(at == nil ? "Открыть запись" : "Открыть разговор") { model.open(record.id, at: at ?? 0) }
                    .buttonStyle(.link)
            }
            if record.status != .done {
                Text("Расшифровывается").font(.callout).foregroundStyle(.secondary)
            } else if let quote {
                Text(quote).font(Theme.transcript).textSelection(.enabled).lineLimit(all ? nil : 6)
                if at == nil && lines.count > 6 {
                    Button(all ? "Свернуть" : "Показать всё") { all.toggle() }.buttonStyle(.link)
                }
            }
        }
        .padding(12)
        .background(Theme.ink.opacity(0.06), in: .rect(cornerRadius: 10))
        .task(id: "\(record.id)|\(record.status)") {
            lines = model.full(record.id).map { Format.replies($0.view.segments) } ?? []
        }
        .onDisappear { player?.stop() }
    }

    /// Голос - весь текст репликами подряд; разговор - одна реплика у места задачи.
    private var quote: String? {
        guard let at else { return lines.isEmpty ? nil : lines.map(\.text).joined(separator: "\n") }
        let r = lines.first { $0.start - 0.5 <= at && at <= $0.end + 0.5 } ?? lines.min { abs($0.start - at) < abs($1.start - at) }
        return r.map { "\u{AB}\($0.text)\u{BB}" }
    }

    private func listen() {
        if let player {
            player.toggle()
            return
        }
        let p = Player(files: record.files)
        player = p
        p.seek(max(0, (at ?? 0) - 0.5))
    }
}

/// Поле пункта как в Заметках: Return - следующий пункт, Backspace в пустом - убрать пункт и вернуться к прошлому.
private struct ItemTextField: NSViewRepresentable {
    @Binding var text: String
    var done: Bool
    var focused: Bool
    var onFocus: (Bool) -> Void
    var onReturn: () -> Void
    var onEmptyBackspace: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.usesSingleLineMode = true
        f.lineBreakMode = .byTruncatingTail
        f.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
        f.placeholderString = "Пункт"
        f.delegate = context.coordinator
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.currentEditor() == nil {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: f.font ?? .systemFont(ofSize: NSFont.systemFontSize),
                .foregroundColor: done ? NSColor.secondaryLabelColor : NSColor.labelColor,
                .strikethroughStyle: done ? NSUnderlineStyle.single.rawValue : 0,
            ]
            if f.attributedStringValue.string != text || context.coordinator.done != done {
                f.attributedStringValue = NSAttributedString(string: text, attributes: attrs)
                context.coordinator.done = done
            }
        }
        if focused && f.currentEditor() == nil {
            DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ItemTextField
        var done = false

        init(_ parent: ItemTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ n: Notification) { parent.onFocus(true) }

        func controlTextDidEndEditing(_ n: Notification) { parent.onFocus(false) }

        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSTextField { parent.text = f.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                parent.onReturn()
                return true
            }
            if selector == #selector(NSResponder.deleteBackward(_:)), textView.string.isEmpty {
                parent.onEmptyBackspace()
                return true
            }
            return false
        }
    }
}
