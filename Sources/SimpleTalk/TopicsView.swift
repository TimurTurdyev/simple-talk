import SwiftUI
import TalkCore
import TalkEngine

/// Темы: разговоры об одном деле вместе, с людьми и открытыми задачами.
struct TopicsView: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    private var open: [Topic] { model.topics.filter { !$0.archived } }
    private var archived: [Topic] { model.topics.filter(\.archived) }

    var body: some View {
        Page("Темы", subtitle: "Разговоры об одном деле: записи, люди и задачи вместе. Новую запись с теми же людьми Мак предложит отнести к теме.") {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    TextField("Новая тема", text: $draft).textFieldStyle(.field).onSubmit(create)
                    Button("Создать", action: create).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if open.isEmpty && archived.isEmpty {
                    EmptyState("Тем пока нет", "Тема - это одно дело на несколько разговоров: \"Гарантия\", \"Сайт для Kedr\". Заведите её здесь и добавьте разговоры на её странице или поставьте тему в открытой записи, блок \"Тема\".")
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(open) { TopicLine(topic: $0) }
                }
                if !archived.isEmpty {
                    SectionTitle("Архив", count: archived.count).padding(.top, 16)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(archived) { TopicLine(topic: $0) }
                    }
                }
            }
        }
    }

    private func create() {
        model.newTopic(draft, for: nil)
        draft = ""
    }
}

struct TopicLine: View {
    @Environment(AppModel.self) private var model
    let topic: Topic
    @State private var hover = false

    var body: some View {
        let recs = model.records.filter { $0.topic == topic.id }
        Button { model.selection = Nav.topic(topic.id) } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder").foregroundStyle(Theme.ink).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(topic.name).lineLimit(1)
                    Text(topic.active.map { $0.name.isEmpty ? $0.numbers.first ?? "" : $0.name }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let last = recs.map(\.recorded).max() {
                    Text(Theme.day(last)).font(.callout).foregroundStyle(.secondary)
                }
                Text("\(recs.count) \(plural(recs.count, "запись", "записи", "записей"))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 70, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(hover ? Color.primary.opacity(0.05) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Одна тема: где дело сейчас, люди, задачи темы одним списком, разговоры; переименовать, архив, слить, удалить.
struct TopicView: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var renaming = false
    @State private var name = ""
    @State private var deleting = false
    @State private var question = ""
    @State private var adding = false
    @State private var choosing = false
    @State private var reviewing = false

    var body: some View {
        if let t = model.topic(id) {
            let recs = model.records.filter { $0.topic == id }.sorted { $0.recorded > $1.recorded }
            let rows = tasks(recs)
            let inbox = recs.compactMap { r in
                let ps = (r.promises ?? []).filter { $0.suggested && $0.shown }.sorted { $0.at < $1.at }
                return ps.isEmpty ? nil : (record: r, promises: ps)
            }
            Page(t.name, subtitle: "\(recs.count) \(plural(recs.count, "запись", "записи", "записей"))" + (t.archived ? ", в архиве" : "")) {
                actions(t)
            } content: {
                if renaming {
                    HStack(spacing: 8) {
                        TextField("Название темы", text: $name).textFieldStyle(.field).onSubmit { rename(t) }
                        Button("Сохранить") { rename(t) }
                        Button("Отмена") { renaming = false }
                    }
                }
                people(t)
                if model.helper.on || HelperModel.light {
                    HStack(spacing: 8) {
                        TextField("Спросить по этой теме: что решили, что обещали...", text: $question)
                            .textFieldStyle(.field).onSubmit(ask)
                        Button("Спросить", action: ask).disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if !recs.isEmpty { now(recs, rows) }
                VStack(alignment: .leading, spacing: 4) {
                    SectionTitle("Задачи", count: rows.filter { !$0.done }.count)
                    TaskInput(placeholder: "Новая задача по теме", topic: id)
                    ForEach(TaskRow.grouped(rows.filter { !$0.done }).flatMap(\.rows)) { TaskLine(row: $0, compact: true, showTopic: false) }
                    let done = rows.filter(\.done)
                    if !done.isEmpty {
                        DisclosureGroup("Сделано (\(done.count))") {
                            ForEach(done) { TaskLine(row: $0, compact: true, showTopic: false) }
                        }
                        .foregroundStyle(.secondary)
                    }
                    if !inbox.isEmpty {
                        let n = inbox.reduce(0) { $0 + $1.promises.count }
                        Button { withAnimation(.easeOut(duration: 0.15)) { reviewing.toggle() } } label: {
                            HStack(spacing: 8) {
                                Image(systemName: reviewing ? "chevron.down" : "chevron.right")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12)
                                Image(systemName: "sparkle").foregroundStyle(Theme.voices[3])
                                Text("Разобрать: \(n) \(plural(n, "предложение", "предложения", "предложений")) помощника")
                                Spacer(minLength: 0)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 8)
                        .help("Принятые дела темы Мак сверяет со следующими разговорами и подскажет, что уже сделано")
                        if reviewing { PromiseReview(groups: inbox) }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        SectionTitle("Разговоры", count: recs.count)
                        Spacer()
                        if !adding && !recs.isEmpty {
                            Button("Добавить разговоры") { adding = true }.buttonStyle(.link)
                        }
                    }
                    if adding || recs.isEmpty {
                        AddToTopic(topic: t, done: recs.isEmpty ? nil : { adding = false })
                    }
                    ForEach(recs) { RecordLine(record: $0, about: true) }
                }
            }
            .confirmationDialog("Удалить тему \"\(t.name)\"?", isPresented: $deleting) {
                Button("Удалить тему", role: .destructive) {
                    model.editTopic(id) { $0.deleted = true }
                    model.selection = Nav.topics
                }
            } message: {
                Text("Записи останутся, у них просто не будет темы. На телефоне тема тоже исчезнет.")
            }
        } else {
            Page("Темы нет") {
                EmptyState("Тему удалили или слили с другой", "Записи остались на месте.") {
                    Button("Ко всем темам") { model.selection = Nav.topics }
                }
            }
        }
    }

    /// Свои задачи с этой темой и принятые дела её записей.
    private func tasks(_ recs: [RecordCard]) -> [TaskRow] {
        model.todos.filter { $0.topic == id }.map(TaskRow.own)
            + recs.flatMap { r in (r.promises ?? []).filter { !$0.suggested && $0.shown }.map { TaskRow.promise(r, $0) } }
    }

    /// Люди темы метками в одну строку: крестик убирает, плюс добавляет.
    private func people(_ t: Topic) -> some View {
        FlowRow(spacing: 6) {
            ForEach(Array(t.active.enumerated()), id: \.offset) { _, m in
                HStack(spacing: 4) {
                    Text(m.name.isEmpty ? Theme.phone(m.numbers.first ?? "") : Theme.phone(m.name)).lineLimit(1)
                    Button { removePerson(m) } label: { Image(systemName: "xmark").font(.caption2) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Убрать из темы")
                }
                .chip(false)
            }
            Button { choosing = true } label: {
                Label(t.active.isEmpty ? "Человек" : "", systemImage: "plus")
            }
            .buttonStyle(.plain)
            .chip(true)
            .help("Добавить человека: по людям тема предлагает себя новым записям")
            .popover(isPresented: $choosing) {
                PersonPicker { pick in
                    if let pick { addPerson(pick.name, pick.numbers) }
                    choosing = false
                }
            }
        }
        .font(.callout)
    }

    /// Где дело сейчас - без модели: последний разговор, ближайший срок, что открыто и что решили в последний раз.
    private func now(_ recs: [RecordCard], _ rows: [TaskRow]) -> some View {
        let last = recs.first
        let open = rows.filter { !$0.done && !$0.rejected }
        let next = open.compactMap { r in r.due.map { (r, $0) } }.min { $0.1 < $1.1 }
        let hints = recs.reduce(0) { n, r in n + (r.promises ?? []).filter { $0.doneHint?.open == true && !$0.done }.count }
        let summed = recs.first { !$0.summary.isEmpty && $0.summary != Assistant.noSpeech }
        let agreed = summed.map { Summary.section($0.summary, "Договорились") } ?? []
        let open2 = summed.map { Summary.section($0.summary, "Не решили") } ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Text("Где сейчас").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            if let last {
                Button { model.selection = last.id } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Последний разговор: \(Theme.when(last.recorded)), \(model.title(last))")
                        if let g = last.gist { Text(g).foregroundStyle(.secondary).lineLimit(2) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 14) {
                Text("Открыто \(open.count)")
                if let next {
                    Text("Ближайший срок \(Theme.day(next.1)): \(title(next.0))").lineLimit(1)
                        .foregroundStyle(next.1 < Calendar.current.startOfDay(for: Date()) ? Theme.voices[3] : .primary)
                }
                if hints > 0 { Text("Похоже, сделано: \(hints)").foregroundStyle(Theme.ink) }
            }
            if summed == nil {
                Text("Выжимки пишутся сами у записей темы: здесь появится, о чём договорились и что не решили.")
                    .foregroundStyle(.secondary)
            } else {
                if !agreed.isEmpty { lines("Договорились", agreed, from: summed) }
                if !open2.isEmpty { lines("Не решили", open2, from: summed) }
            }
        }
        .font(.callout)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.ink.opacity(0.05), in: .rect(cornerRadius: 12))
    }

    private func lines(_ head: String, _ items: [String], from r: RecordCard?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(head + (r.map { ", \(Theme.day($0.recorded))" } ?? "")).fontWeight(.semibold)
            ForEach(Array(items.prefix(5).enumerated()), id: \.offset) { _, l in
                Text("- " + l).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func title(_ row: TaskRow) -> String {
        switch row {
        case let .promise(_, p): p.what
        case let .own(t): t.heading
        }
    }

    private func actions(_ t: Topic) -> some View {
        Menu {
            Button("Переименовать") { name = t.name; renaming = true }
            Button(t.archived ? "Вернуть из архива" : "В архив") { model.editTopic(id) { $0.archived.toggle() } }
            let others = model.topics.filter { $0.id != id && !$0.archived }
            if !others.isEmpty {
                Menu("Слить с темой") {
                    ForEach(others) { o in Button(o.name) { model.mergeTopic(id, into: o.id) } }
                }
            }
            Divider()
            Button("Удалить тему...", role: .destructive) { deleting = true }
        } label: {
            Label("Действия", systemImage: "ellipsis.circle")
        }
        .fixedSize()
    }

    /// Ответ появляется в разделе "Спросить", поиск только по записям темы.
    private func ask() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        model.helper.ask(q, topic: id)
        question = ""
        model.selection = Nav.ask
    }

    private func rename(_ t: Topic) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty, n != t.name { model.editTopic(id) { $0.name = n } }
        renaming = false
    }

    private func addPerson(_ n: String, _ numbers: [String]) {
        model.editTopic(id) { $0.people = Topic.merge($0, Topic(id: $0.id, name: $0.name,
            people: [Topic.Member(name: n, numbers: numbers, updated_ms: Engine.ms(Date()))], updated_ms: 0)).people }
    }

    private func removePerson(_ m: Topic.Member) {
        model.editTopic(id) { t in
            guard let i = t.people.firstIndex(where: { $0.same(m) && !$0.deleted }) else { return }
            t.people[i].deleted = true
            t.people[i].updated_ms = max(Engine.ms(Date()), t.people[i].updated_ms + 1)
        }
    }
}

/// Добавить разговоры в тему со страницы темы: сначала те, где есть люди темы, потом свежие; поиск по названию.
private struct AddToTopic: View {
    @Environment(AppModel.self) private var model
    let topic: Topic
    /// nil - в теме ещё нет разговоров, закрывать нечего.
    let done: (() -> Void)?
    @State private var filter = ""

    var body: some View {
        let rows = candidates
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Найти разговор по названию или человеку", text: $filter).textFieldStyle(.field)
                if let done { Button("Готово", action: done) }
            }
            if rows.isEmpty {
                Text(filter.isEmpty ? "Все разговоры уже в темах." : "Ничего не нашлось.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(rows) { r in
                HStack(spacing: 10) {
                    Button { model.setTopic(r.id, topic.id) } label: {
                        Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(Theme.ink)
                    }
                    .buttonStyle(.plain)
                    .help("Добавить в тему")
                    RecordLine(record: r)
                }
            }
        }
        .padding(12)
        .background(Theme.ink.opacity(0.05), in: .rect(cornerRadius: 12))
        .padding(.vertical, 6)
    }

    private var candidates: [RecordCard] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        let people = topic.active
        let free = model.records.filter { $0.topic == nil && $0.status == .done }
            .filter { q.isEmpty || model.title($0).localizedCaseInsensitiveContains(q) || $0.names.values.contains { $0.localizedCaseInsensitiveContains(q) } }
        let shared = { (r: RecordCard) in
            model.engine.participants(r).contains { p in people.contains { $0.same(Topic.Member(name: p.name, numbers: p.numbers, updated_ms: 0)) } }
        }
        return Array((free.filter(shared) + free.filter { !shared($0) }).prefix(10))
    }
}
