import SwiftUI
import TalkCore
import TalkEngine

/// Задачи: свои и дела из разговоров одной лентой по срокам; клик по делу - то место в записи.
/// Две части: список и разбор того, что нашёл помощник. Если список пуст, открывается разбор.
struct PromisesView: View {
    @Environment(AppModel.self) private var model
    @State private var mode: Mode?
    @State private var filter = Filter.open
    @State private var whose = Whose.mine
    @State private var shown = 100

    enum Mode: Hashable {
        case list, review
    }

    enum Filter: String, CaseIterable {
        case open = "Открытые"
        case all = "Все"
    }

    /// Чьи дела, как на телефоне: свои задачи всегда "Мои", дела из разговоров - по тому, кто обещал.
    enum Whose: String, CaseIterable {
        case mine = "Мои"
        case theirs = "Жду от других"
        case all = "Все"
    }

    private var rows: [TaskRow] {
        let own = whose == .theirs ? [] : model.todos.filter { filter == .all || !$0.done }.map(TaskRow.own)
        let said = model.records.flatMap { r in (r.promises ?? []).map { (r, $0) } }
            .filter { !$0.1.suggested && (filter == .all || $0.1.open) }
            .filter { whose == .all || (whose == .mine) == model.isMe($0.1.who, in: $0.0) }
            .map { TaskRow.promise($0.0, $0.1) }
        return own + said
    }

    /// Нашёл помощник, пользователь ещё не решил: по разговорам, свежие сверху. Сомнительные после внимательной
    /// проверки сюда не попадают: они видны в своей записи, свёрнутыми.
    private var inbox: [(record: RecordCard, promises: [Promise])] {
        model.records.compactMap { r in
            let ps = (r.promises ?? []).filter { $0.suggested && $0.shown }.sorted { $0.at < $1.at }
            return ps.isEmpty ? nil : (r, ps)
        }
    }

    /// С какого разговора предложения старые: старше двух недель, как на телефоне.
    private func oldFrom(_ inbox: [(record: RecordCard, promises: [Promise])]) -> Int? {
        let edge = Date().addingTimeInterval(-14 * 86400)
        return inbox.firstIndex { $0.record.recorded < edge }
    }

    private var openCount: Int {
        model.records.reduce(0) { $0 + ($1.promises ?? []).filter { $0.open && !$0.suggested }.count }
            + model.todos.filter { !$0.done }.count
    }

    private var waiting: Int {
        model.records.filter { $0.status == .done && $0.promises == nil }.count
    }

    var body: some View {
        let inbox = inbox
        let suggested = inbox.reduce(0) { $0 + $1.promises.count }
        let current = mode ?? (openCount == 0 && suggested > 0 ? .review : .list)
        return Page(current == .review ? reviewTitle(suggested) : "Задачи", subtitle: subtitle(current, suggested), width: 820) {
            HStack(spacing: 14) {
                if current == .list {
                    Picker("", selection: $whose) {
                        ForEach(Whose.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Picker("", selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Picker("", selection: Binding(get: { current }, set: { mode = $0 })) {
                    Text("Список").tag(Mode.list)
                    Text(suggested > 0 ? "Разобрать \(suggested)" : "Разобрать").tag(Mode.review)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        } content: {
            if current == .review {
                if inbox.isEmpty {
                    EmptyState("Всё разобрано", "Новые предложения появятся после следующих разговоров. Отклонённые можно вернуть в списке, фильтр \"Все\".") {
                        Button("К списку") { mode = .list }
                    }
                } else {
                    PromiseReview(groups: inbox, oldFrom: oldFrom(inbox))
                }
            } else {
                list(suggested)
            }
        }
        .onChange(of: filter) { shown = 100 }
        .onChange(of: whose) { shown = 100 }
        .task(id: model.reviewPromises) {
            guard model.reviewPromises else { return }
            mode = .review
            model.reviewPromises = false
        }
        // Выбор по умолчанию закрепляется при входе: иначе первое принятое дело перебросило бы разбор на список.
        .onAppear { if mode == nil { mode = current } }
    }

    @ViewBuilder
    private func list(_ suggested: Int) -> some View {
        if suggested > 0 {
            DecisionBlock { mode = .review }
        }
        if whose != .theirs {
            TaskInput(placeholder: "Новая задача: позвонить Борису в пятницу")
        }
        let rows = rows
        if rows.isEmpty {
            if whose == .theirs {
                EmptyState("Ничего не ждёте", "Здесь будет то, что вам пообещали в разговорах: \"пришлю счёт до пятницы\", \"перезвоню во вторник\".")
            } else if HelperModel.light {
                EmptyState("Задачи здесь - ваши", HelperModel.lightNote + " Свои задачи добавляйте строкой выше.")
            } else if !model.helper.on {
                EmptyState("Задачи из разговоров собирает помощник", "Он перечитывает каждый разговор и выписывает, кто что пообещал и к какому сроку. Свои задачи добавляйте строкой выше.") {
                    SettingsLink { Text("Включить помощника") }
                }
            } else {
                EmptyState(filter == .open ? "Открытых задач нет" : "Задач пока нет",
                           suggested > 0 ? "Принятые в разборе дела будут здесь вместе со своими задачами."
                                         : "Здесь появятся свои задачи и обещания из разговоров: \"пришлю счёт до пятницы\", \"перезвоню во вторник\".")
            }
        }
        ForEach(TaskRow.grouped(Array(rows.prefix(shown))), id: \.title) { g in
            VStack(alignment: .leading, spacing: 0) {
                Text(g.title).font(.callout.weight(.semibold)).foregroundStyle(g.late ? Theme.voices[3] : .secondary)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(g.rows) { row in
                        TaskLine(row: row)
                        Divider().opacity(0.5)
                    }
                }
            }
        }
        MoreButton(left: rows.count - shown) { shown += 200 }
    }

    private func reviewTitle(_ n: Int) -> String {
        n == 0 ? "Разбирать нечего" : "\(n) \(plural(n, "предложение ждёт", "предложения ждут", "предложений ждут")) решения"
    }

    private func subtitle(_ mode: Mode, _ suggested: Int) -> String? {
        var parts: [String] = []
        if mode == .review && suggested > 0 {
            parts.append("Стрелки - по списку, Return - в список, Delete - не задача, пробел - послушать место. Решение видно и на телефоне.")
        } else if mode == .list {
            let n = openCount
            let due = model.dueCount
            parts.append(n == 0 ? "Открытых задач нет." : "\(n) \(plural(n, "открыта", "открыты", "открыто"))" + (due > 0 ? ", на сегодня и просрочено \(due)." : "."))
        }
        if waiting > 0 { parts.append("Ещё \(waiting) \(plural(waiting, "запись ждёт", "записи ждут", "записей ждут")) разбора помощником.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Строка раздела "Задачи": дело из разговора или своя задача; у обоих срок, "сделано" и время появления.
enum TaskRow: Identifiable {
    case promise(RecordCard, Promise)
    case own(Todo)

    var id: String {
        switch self {
        case let .promise(r, p): "\(r.id)/\(p.id)"
        case let .own(t): t.id
        }
    }

    var due: Date? {
        switch self {
        case let .promise(r, p): p.dueDate(said: r.recorded)
        case let .own(t): t.dueAt
        }
    }

    var done: Bool {
        switch self {
        case let .promise(_, p): p.done
        case let .own(t): t.done
        }
    }

    var rejected: Bool {
        if case let .promise(_, p) = self { p.state == "rejected" } else { false }
    }

    var pinned: Bool {
        if case let .own(t) = self { t.pinned } else { false }
    }

    /// Когда появилось: для лент без срока - свежие сверху.
    var made: Date {
        switch self {
        case let .promise(r, p): r.recorded.addingTimeInterval(p.at)
        case let .own(t): t.created
        }
    }

    /// По сроку: просроченные сверху, без срока - после датированных, сделанные и отклонённые - в конце.
    /// Закреплённые свои задачи - первыми в своей группе.
    static func grouped(_ rows: [TaskRow]) -> [(title: String, late: Bool, rows: [TaskRow])] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        let week = cal.date(byAdding: .day, value: 7, to: today)!
        var out: [(title: String, late: Bool, rows: [TaskRow])] = [
            ("Просрочено", true, []), ("Сегодня", false, []), ("Завтра", false, []), ("На неделе", false, []),
            ("Позже", false, []), ("Без срока", false, []), ("Сделано", false, []), ("Не задачи", false, []),
        ]
        for row in rows {
            let i: Int
            if row.rejected { i = 7 } else if row.done { i = 6 } else if let d = row.due.map(cal.startOfDay) {
                i = d < today ? 0 : d == today ? 1 : d == tomorrow ? 2 : d < week ? 3 : 4
            } else { i = 5 }
            out[i].rows.append(row)
        }
        for i in out.indices {
            out[i].rows.sort { a, b in
                if a.pinned != b.pinned { return a.pinned }
                if i <= 4, a.due != b.due { return (a.due ?? .distantFuture) < (b.due ?? .distantFuture) }
                return a.made > b.made
            }
        }
        return out.filter { !$0.rows.isEmpty }
    }
}

struct TaskLine: View {
    let row: TaskRow
    var compact = false
    /// На странице темы её название у каждой строки лишнее.
    var showTopic = true

    var body: some View {
        switch row {
        case let .promise(r, p): PromiseRow(record: r, promise: p, compact: compact, showTopic: showTopic)
        case let .own(t): TodoRow(todo: t, compact: compact, showTopic: showTopic)
        }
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

/// Предложения помощника по длинной записи одной строкой: раскрываются по щелчку.
struct SuggestedFold: View {
    let record: RecordCard
    let promises: [Promise]
    var inRecord = false
    var title = "Предложено помощником"
    @Environment(AppModel.self) private var model
    @State private var open = false

    /// На длинных созвонах лишних предложений большинство: там они свёрнуты, у коротких звонков - открыты.
    static func folds(_ r: RecordCard) -> Bool { (r.duration ?? 0) >= 600 }

    var body: some View {
        if !promises.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12)
                        Image(systemName: "sparkle").foregroundStyle(Theme.voices[3])
                        Text(inRecord ? "\(title): \(promises.count)"
                             : "\(model.title(record)), \(Theme.day(record.recorded)): предложено \(promises.count)")
                        Spacer(minLength: 0)
                    }
                    .font(inRecord ? .callout : Theme.transcript)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, inRecord ? 6 : 12)
                .help("Длинный созвон: среди предложений много лишнего, проверьте по одному")
                if open {
                    ForEach(promises) { p in
                        PromiseRow(record: record, promise: p, inRecord: inRecord, compact: inRecord).padding(.leading, 20)
                    }
                }
            }
        }
    }
}

struct PromiseRow: View {
    @Environment(AppModel.self) private var model
    let record: RecordCard
    let promise: Promise
    var inRecord = false
    var compact = false
    var showTopic = true
    @State private var picking = false
    @State private var day = Date()
    @State private var editing = false
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        let rejected = promise.state == "rejected"
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if promise.suggested {
                Image(systemName: "sparkle").foregroundStyle(Theme.voices[3]).font(compact ? .callout : .body)
                    .help("Нашёл помощник, решение за вами")
            } else {
                Check(on: Binding(get: { promise.done }, set: { model.setPromise(record.id, promise: promise.id, done: $0) }),
                      size: compact ? 17 : 19)
            }
            VStack(alignment: .leading, spacing: 3) {
                if editing {
                    TextField("Что сделать", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            model.setPromiseText(record.id, promise: promise.id, what: text)
                            editing = false
                        }
                        .onExitCommand { editing = false }
                        .focused($typing)
                        .onAppear { typing = true }
                } else {
                    // Одним текстом: длинное обещание переносится под имя, а не столбиком справа от него.
                    (Text(promise.who.isEmpty ? "" : who + "  ").fontWeight(.semibold)
                        + Text(promise.full).strikethrough(promise.done || rejected).foregroundStyle(promise.done || rejected ? .secondary : .primary))
                        .font(compact ? .callout : Theme.transcript)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let body = promise.body, !body.isEmpty {
                    Text(body).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                }
                let meta = compact && !inRecord ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
                meta {
                    if promise.suggested {
                        HStack(spacing: 6) {
                            Button("В список") { model.setPromiseState(record.id, promise: promise.id, state: "accepted") }
                                .buttonStyle(.borderedProminent)
                            Button("Не задача") { model.setPromiseState(record.id, promise: promise.id, state: "rejected") }
                                .buttonStyle(.bordered)
                        }
                        .controlSize(.small)
                    }
                    if rejected {
                        Text("не задача").foregroundStyle(.secondary)
                        Button("Вернуть") { model.setPromiseState(record.id, promise: promise.id, state: "suggested") }
                            .buttonStyle(.plain).foregroundStyle(Theme.ink)
                    }
                    if let due = promise.dueLabel(said: record.recorded) {
                        Button { pickDay() } label: { Label(due, systemImage: "calendar") }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.voices[3])
                            .help("Поменять срок")
                            .popover(isPresented: $picking) { dayPicker }
                    }
                    if !inRecord, showTopic, let id = record.topic, let t = model.topic(id) {
                        Button { model.selection = Nav.topic(t.id) } label: { Label(t.name, systemImage: "folder") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    Button(inRecord ? Format.clock(promise.at) : "\(model.title(record)), \(Theme.day(record.recorded)), \(Format.clock(promise.at))") {
                        model.open(record.id, at: promise.at)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.ink)
                    .help("Открыть запись на этом месте")
                }
                .font(.caption)
                if let h = promise.doneHint, h.open, !promise.done {
                    doneHint(h)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, compact ? 6 : 12)
        .contextMenu {
            Button("Добавить в Напоминания") {
                Task { await AppleTasks.reminder(promise.full, notes: notes, due: promise.dueDate(said: record.recorded), model: model) }
            }
            if let d = promise.dueDate(said: record.recorded) {
                Button("Добавить в Календарь") { Task { await AppleTasks.event(promise.full, notes: notes, day: d, model: model) } }
            }
            Button("Открыть запись") { model.open(record.id, at: promise.at) }
            Divider()
            Menu("Срок") {
                Button("Сегодня") { setDue(0) }
                Button("Завтра") { setDue(1) }
                Button("В понедельник") {
                    model.setPromiseDue(record.id, promise: promise.id,
                                        due: Calendar.current.nextDate(after: Date(), matching: DateComponents(weekday: 2), matchingPolicy: .nextTime))
                }
                Button("Выбрать день...") { pickDay() }
                if promise.dueDate(said: record.recorded) != nil {
                    Divider()
                    Button("Без срока") { model.setPromiseDue(record.id, promise: promise.id, due: nil) }
                }
            }
            Button("Изменить текст...") {
                text = promise.what
                editing = true
            }
        }
        // Выбор дня из меню, когда срока ещё нет и подписи, к которой привязано окошко, тоже нет.
        .popover(isPresented: Binding(get: { picking && promise.dueLabel(said: record.recorded) == nil }, set: { picking = $0 })) { dayPicker }
    }

    private var dayPicker: some View {
        VStack(alignment: .trailing, spacing: 10) {
            DatePicker("", selection: $day, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
            HStack {
                Button("Отмена") { picking = false }
                Button("Поставить") {
                    model.setPromiseDue(record.id, promise: promise.id, due: day)
                    picking = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
    }

    private func pickDay() {
        day = promise.dueDate(said: record.recorded) ?? Date()
        picking = true
    }

    private func setDue(_ days: Int) {
        model.setPromiseDue(record.id, promise: promise.id,
                            due: Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: Date())))
    }

    /// В более поздней записи темы сказали, что это сделано: решает пользователь.
    private func doneHint(_ h: DoneHint) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "checkmark.bubble").foregroundStyle(Theme.ink)
                Text("Похоже, уже сделано" + (h.quote.isEmpty ? "" : ": \u{AB}\(h.quote)\u{BB}"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Button("Сделано") { model.answerDoneHint(record.id, promise.id, done: true) }
                    .buttonStyle(.borderedProminent)
                Button("Нет") { model.answerDoneHint(record.id, promise.id, done: false) }
                    .buttonStyle(.bordered)
                if let r = model.record(h.record) {
                    Button("\(model.title(r)), \(Theme.day(r.recorded)), \(Format.clock(h.at))") { model.open(r.id, at: h.at) }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.ink)
                        .help("Открыть запись, где это сказали")
                }
            }
            .controlSize(.small)
        }
        .font(.caption)
        .padding(8)
        .background(Theme.ink.opacity(0.06), in: .rect(cornerRadius: 8))
    }

    private var notes: String {
        [promise.who.isEmpty ? nil : "Кто: \(who)", promise.dueWords.isEmpty ? nil : "Срок: \(promise.dueWords)",
         "Из записи: \(record.title), \(Theme.when(record.recorded)), \(Format.clock(promise.at))"]
            .compactMap { $0 }.joined(separator: "\n")
    }

    /// Кто обещал, с именем голоса, если его назвали уже после выписки обещаний.
    private var who: String { model.who(promise.who, in: record) }
}

extension Promise {
    /// Подпись срока: как прозвучал и день, или только день, если его поставили руками; nil - без срока.
    func dueLabel(said: Date) -> String? {
        let day = dueDate(said: said)
        if dueOn != nil { return day.map(Theme.day) }
        guard !due.isEmpty else { return nil }
        return day.map { "\(due), \(Theme.day($0))" } ?? due
    }
}
