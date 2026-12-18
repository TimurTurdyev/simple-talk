import SwiftUI
import TalkCore
import TalkEngine

/// Все, с кем разговаривали: по голосам и номерам. Клик - страница человека.
struct PeopleView: View {
    @Environment(AppModel.self) private var model
    @State private var filter = ""
    @AppStorage("peopleOrder") private var order = Order.recent.rawValue

    enum Order: String, CaseIterable {
        case recent = "Недавние"
        case most = "Больше всего"
        case name = "По имени"
    }

    private func sorted(_ people: [Person]) -> [Person] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let found = q.isEmpty ? people : people.filter {
            $0.name.lowercased().contains(q) || $0.numbers.contains { $0.contains(q.filter(\.isNumber)) && !q.filter(\.isNumber).isEmpty }
        }
        switch Order(rawValue: order) ?? .recent {
        case .recent: return found.sorted { $0.last > $1.last }
        case .most: return found.sorted { $0.seconds > $1.seconds }
        case .name: return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    var body: some View {
        let people = model.people
        let shown = sorted(people)
        Page("Люди", subtitle: people.isEmpty ? nil : "\(people.count) \(plural(people.count, "человек", "человека", "человек")) по голосам и номерам",
             width: 980) {
            if people.isEmpty {
                EmptyState("Пока никого", "Назовите голос в любой записи, и все разговоры с этим человеком соберутся здесь. "
                    + "Звонки с номеров появятся сами.")
            } else {
                RelationsMap(people: Array(people.prefix(18)))
                PulseBlock(people: people)
                HStack(spacing: 12) {
                    SectionTitle("Все", count: people.count)
                    Spacer()
                    if people.count > 6 {
                        TextField("Имя или номер", text: $filter).textFieldStyle(.field).frame(maxWidth: 240)
                    }
                    Picker("", selection: $order) {
                        ForEach(Order.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                    ForEach(shown) { p in
                        Button { model.selection = Nav.person(p.name) } label: { PersonRow(person: p) }
                            .buttonStyle(.plain)
                    }
                }
                if shown.isEmpty {
                    Text("Никого не нашлось.").foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Карточка человека: цвет, имя, сколько говорили и открытые обещания.
struct PersonRow: View {
    let person: Person
    @State private var hover = false

    var body: some View {
        let open = (person.mine + person.theirs).filter(\.promise.open).count
        HStack(spacing: 12) {
            Text(initials).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Theme.person(person.name), in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                Text(person.name.hasPrefix("+") ? Theme.phone(person.name) : person.name)
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text("\(person.records.count) \(plural(person.records.count, "разговор", "разговора", "разговоров")), \(spoken(person.seconds))")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Text("последний \(Theme.day(person.last))").font(.caption).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            if open > 0 {
                Label("\(open)", systemImage: "checklist").font(.callout.weight(.medium)).foregroundStyle(Theme.voices[3])
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Theme.voices[3].opacity(0.12), in: .capsule)
                    .help("Открытые обещания в разговорах с этим человеком")
            }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color.primary.opacity(hover ? 0.06 : 0.03), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(hover ? 0.12 : 0.06)))
        .contentShape(.rect)
        .onHover { hover = $0 }
    }

    private var initials: String {
        if person.name.hasPrefix("+") { return "#" }
        return person.name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}

/// Страница человека: подготовка к разговору, обещания в обе стороны, все разговоры.
struct PersonView: View {
    @Environment(AppModel.self) private var model
    let name: String
    @State private var naming = false
    @State private var newName = ""
    @State private var shown = 30
    @State private var renaming = false
    @State private var merging = false
    /// Двое станут одним: (кто, в кого) - ждёт подтверждения.
    @State private var joining: (from: String, into: String)?

    var body: some View {
        if let p = model.person(name) {
            Page(Theme.phone(p.name), subtitle: ([p.numbers.filter { $0 != p.name }.map(Theme.phone).joined(separator: ", ")].filter { !$0.isEmpty } +
                  ["\(p.records.count) \(plural(p.records.count, "разговор", "разговора", "разговоров")) на \(spoken(p.seconds))",
                   "последний \(Theme.when(p.last))"]).joined(separator: "  ·  ")) {
                if p.name.hasPrefix("+") {
                    Button("Назвать") {
                        newName = ""
                        naming = true
                    }
                } else if !People.isSelf(p.name, selfName: model.engine.me.value) {
                    Menu {
                        Button("Переименовать...") { renaming = true }
                        Button("Объединить с...") { merging = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Имя человека: поправить или соединить с тем же человеком под другим именем")
                }
            } content: {
                ForEach(model.twins.filter { $0.0 == p.name || $0.1 == p.name }.map { [$0.0, $0.1] }, id: \.self) { pair in
                    let a = pair[0], b = pair[1]
                    Notice(text: "Похоже, это тот же человек, что \(a == p.name ? b : a).", icon: "person.2") {
                        Button("Объединить...") { joining = (from: b, into: a) }
                        Button("Разные") { model.keepApart(a, b) }
                    }
                }
                if let r = Rhythm.of(p.dates) {
                    HStack(spacing: 8) {
                        Circle().fill(r.overdue ? Theme.voices[3] : Theme.voices[1]).frame(width: 8, height: 8)
                        Text(r.overdue ? "Обычно говорите \(r.usualText), а не говорили \(Int(r.sinceDays)) \(plural(Int(r.sinceDays), "день", "дня", "дней")). Пора связаться?"
                             : "Говорите \(r.usualText), последний раз \(Int(r.sinceDays)) \(plural(Int(r.sinceDays), "день", "дня", "дней")) назад.")
                    }
                    .foregroundStyle(r.overdue ? Theme.voices[3] : Color.secondary)
                }
                TalkBalance(person: p)
                prep(p)
                notes(p)
                promises(p)
                talks(p)
            }
            .task(id: p.name) {
                if model.helper.briefs[p.name] == nil, model.helper.on { await model.helper.brief(p) }
            }
            .sheet(isPresented: $naming) {
                NamePopover(title: "Кто это?", name: newName,
                            hint: "Звонки с номера \(Theme.phone(p.numbers.first ?? "")) будут собираться к этому имени.",
                            save: { name in
                                if let n = p.numbers.first { model.nameNumber(n, name) }
                                model.selection = Nav.person(name)
                                naming = false
                            }, cancel: { naming = false })
            }
            .sheet(isPresented: $renaming) {
                NamePopover(title: "Имя человека", name: p.name,
                            hint: "Имя поменяется везде: в записях, голосах, задачах, темах и контактах.", person: true, except: p.name,
                            save: { n in
                                renaming = false
                                let n = n.trimmingCharacters(in: .whitespaces)
                                if n != p.name, model.person(n) != nil { joining = (p.name, n) } else { model.renamePerson(p.name, to: n) }
                            }, cancel: { renaming = false })
            }
            .popover(isPresented: $merging, arrowEdge: .bottom) {
                PersonPicker(first: []) { picked in
                    merging = false
                    if let picked, picked.name != p.name { joining = (p.name, picked.name) }
                }
            }
            .confirmationDialog(joining.map { "Объединить \"\($0.from)\" и \"\($0.into)\"?" } ?? "",
                                isPresented: Binding(get: { joining != nil }, set: { if !$0 { joining = nil } })) {
                Button("Объединить") {
                    if let j = joining { model.renamePerson(j.from, to: j.into) }
                    joining = nil
                }
                Button("Отмена", role: .cancel) { joining = nil }
            } message: {
                Text(joining.map { "Останется \"\($0.into)\": разговоры, голос, задачи, номера и темы соберутся к нему. "
                    + "Это один человек под двумя именами? Тёзок не объединяйте." } ?? "")
            }
        } else {
            ContentUnavailableView("Человек не найден", systemImage: "person.slash")
        }
    }

    @ViewBuilder
    private func prep(_ p: Person) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle("Перед разговором")
                Spacer()
                if model.helper.briefing.contains(p.name) {
                    ProgressView().controlSize(.small)
                } else {
                    Button(model.helper.briefs[p.name] == nil ? "Подготовить" : "Обновить") { Task { await model.helper.brief(p, fresh: true) } }
                        .disabled(!model.helper.on)
                }
            }
            if let note = model.helper.briefs[p.name] {
                SummaryBox(text: note.text)
            } else if !model.helper.on {
                Text(HelperModel.light ? HelperModel.lightNote
                     : "Включите помощника в настройках - и здесь будет короткая памятка: о чём говорили в прошлый раз и что не забыть.")
                    .foregroundStyle(.secondary)
            } else if model.helper.briefing.contains(p.name) {
                Text("Перечитываю разговоры...").foregroundStyle(.secondary)
            }
        }
    }

    /// Заметки о человеке - свои задачи с ним, без привязки к разговору: видны на телефоне, в памятке и в окне звонка.
    private func notes(_ p: Person) -> some View {
        let me = Todo.Person(name: p.name, numbers: p.numbers)
        let list = model.todos.filter { $0.person?.same(me) == true }
        let open = TaskRow.grouped(list.filter { !$0.done }.map(TaskRow.own)).flatMap(\.rows)
        let done = list.filter(\.done)
        return VStack(alignment: .leading, spacing: 4) {
            SectionTitle("Заметки", count: open.isEmpty ? nil : open.count)
            TaskInput(placeholder: "Записать: вернуть дрель, спросить про отпуск в пятницу", person: p)
            ForEach(open) { TaskLine(row: $0) }
            if !done.isEmpty {
                DisclosureGroup("Сделано (\(done.count))") {
                    ForEach(done) { TodoRow(todo: $0) }
                }
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private func promises(_ p: Person) -> some View {
        // Отклонённые и сомнительные здесь не нужны: они видны в своей записи. "Обещал" не годится: имя бывает женским.
        let visible = { (refs: [Person.Ref]) in refs.filter(\.promise.shown) }
        let groups = [("Вы обещали", visible(p.mine)), ("\(p.name.hasPrefix("+") ? "Собеседник" : p.name): обещания", visible(p.theirs))]
        ForEach(groups, id: \.0) { title, refs in
            if !refs.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    SectionTitle(title, count: refs.filter { !$0.promise.done }.count).padding(.bottom, 2)
                    // Открытые сверху; сделанных за годы набираются сотни, здесь хватит последних.
                    let sorted = refs.filter { !$0.promise.done } + refs.filter(\.promise.done)
                    ForEach(sorted.prefix(20), id: \.promise.id) { ref in
                        if let r = model.record(ref.record) { PromiseRow(record: r, promise: ref.promise) }
                    }
                    if sorted.count > 20 {
                        Button("Остальные \(sorted.count - 20) - в Задачах") { model.selection = Nav.promises }.buttonStyle(.link).padding(.top, 6)
                    }
                }
            }
        }
    }

    private func talks(_ p: Person) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            SectionTitle("Разговоры", count: p.records.count)
            ForEach(p.records.prefix(shown), id: \.self) { id in
                if let r = model.record(id) {
                    Button { model.selection = r.id } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(Theme.when(r.recorded)).monospacedDigit().foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
                            Text(model.title(r)).lineLimit(1)
                            Spacer()
                            if let d = r.duration {
                                ShareBar(shares: talkTime(r), palette: VoicePalette(r)).frame(width: 60)
                                Text(Format.clock(d)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if !r.summary.isEmpty {
                        Text(Notify.plain(r.summary).split(separator: "\n").first.map(String.init) ?? "")
                            .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            .padding(.leading, 158).padding(.bottom, 8)
                    }
                }
            }
            MoreButton(left: p.records.count - shown) { shown += 200 }
        }
    }
}

/// Итог недели: цифры, разговоры по дням и выжимка помощника.
struct WeekView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: Date()))!
        let recs = model.records.filter { $0.status == .done && $0.recorded >= start }
        let seconds = recs.reduce(0) { $0 + ($1.duration ?? 0) }
        let people = Set(recs.flatMap { $0.names.values }.filter { !People.isSelf($0, selfName: model.engine.me.value) }).count
        // Дела недели без отклонённых и сомнительных; ещё не разобранные отдельно - их видно в "Разобрать".
        let promises = recs.flatMap { $0.promises ?? [] }.filter(\.shown)
        Page("Итоги недели", subtitle: "\(Theme.day(start)) - \(Theme.day(Date()))", width: 860) {
            Button(model.helper.week == nil ? "Подвести итог" : "Пересчитать") { model.helper.makeWeek(fresh: true) }
                .controlSize(.large)
                .disabled(model.helper.weekBusy || !model.helper.on)
        } content: {
            HStack(spacing: 12) {
                StatTile(value: "\(recs.count)", label: plural(recs.count, "разговор", "разговора", "разговоров"))
                StatTile(value: spoken(seconds), label: "вместе")
                StatTile(value: "\(people)", label: plural(people, "собеседник", "собеседника", "собеседников"))
                StatTile(value: "\(promises.count)", label: plural(promises.count, "дело из разговоров", "дела из разговоров", "дел из разговоров"))
            }
            WeekDays(records: recs, start: start)
            DecisionBlock()
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Что было")
                if model.helper.weekBusy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Перечитываю разговоры недели...").foregroundStyle(.secondary)
                    }
                }
                if let w = model.helper.week {
                    SummaryBox(text: w.text)
                    Text("Посчитан \(Theme.when(w.at))").font(.caption).foregroundStyle(.secondary)
                } else if HelperModel.light {
                    Text(HelperModel.lightNote).foregroundStyle(.secondary)
                } else if !model.helper.on {
                    EmptyState("Итог пишет помощник", "Он перечитает разговоры за неделю: с кем говорили, о чём договорились, что висит.") {
                        SettingsLink { Text("Включить помощника") }
                    }
                } else if !model.helper.weekBusy {
                    Text("Помощник перечитает разговоры за 7 дней: с кем говорили, о чём договорились, что висит.")
                        .foregroundStyle(.secondary)
                }
            }
            if !recs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionTitle("Разговоры недели", count: recs.count)
                    ForEach(recs) { r in RecordLine(record: r, about: true) }
                }
            }
        }
    }
}

/// Крупная цифра с подписью; change - разница с прошлым периодом.
struct StatTile: View {
    let value: String
    let label: String
    var change: Int?
    var unit = ""
    var small = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(Theme.voice(small ? 20 : 26, bold: true)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                if let change, change != 0 {
                    Text((change > 0 ? "+" : "-") + "\(abs(change))" + unit)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(change > 0 ? Theme.voices[1] : .secondary)
                        .help("Разница с прошлым месяцем")
                }
            }
            Text(label).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, small ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: .rect(cornerRadius: 12))
    }
}

/// Семь дней недели столбиками: сколько минут говорили в каждый.
private struct WeekDays: View {
    let records: [RecordCard]
    let start: Date

    var body: some View {
        let cal = Calendar.current
        let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
        let secs = days.map { d in records.filter { cal.isDate($0.recorded, inSameDayAs: d) }.reduce(0) { $0 + ($1.duration ?? 0) } }
        let peak = max(secs.max() ?? 0, 60)
        let names = ["вс", "пн", "вт", "ср", "чт", "пт", "сб"]
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(0..<7, id: \.self) { i in
                VStack(spacing: 6) {
                    Text(secs[i] > 0 ? spoken(secs[i]) : "").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(secs[i] > 0 ? Theme.ink.opacity(cal.isDateInToday(days[i]) ? 1 : 0.7) : Color.secondary.opacity(0.15))
                        .frame(height: secs[i] > 0 ? max(8, 70 * secs[i] / peak) : 4)
                    Text(names[cal.component(.weekday, from: days[i]) - 1])
                        .font(.caption.weight(cal.isDateInToday(days[i]) ? .bold : .regular))
                        .foregroundStyle(cal.isDateInToday(days[i]) ? .primary : .secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 110, alignment: .bottom)
    }
}

/// Строчка разговора в списках страниц: когда, вид, название, доли голосов и длительность.
struct RecordLine: View {
    @Environment(AppModel.self) private var model
    let record: RecordCard
    /// Под названием - первая строка выжимки или первая фраза: о чём был разговор.
    var about = false
    @State private var hover = false

    private var gist: String? { about ? record.gist : nil }

    var body: some View {
        Button { model.selection = record.id } label: {
            HStack(spacing: 12) {
                Image(systemName: model.kind(record).icon).foregroundStyle(Theme.ink).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.title(record)).lineLimit(1)
                    Text(Theme.when(record.recorded)).font(.caption).foregroundStyle(.secondary)
                    if let g = gist {
                        Text(g).font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.top, 2)
                    }
                }
                Spacer(minLength: 8)
                if let d = record.duration {
                    ShareBar(shares: talkTime(record), palette: VoicePalette(record)).frame(width: 60)
                    Text(Format.clock(d)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(minWidth: 44, alignment: .trailing)
                } else {
                    StatusBadge(status: record.status, progress: model.progress?.id == record.id ? model.progress?.progress : nil)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(hover ? Color.primary.opacity(0.05) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -10)
        .onHover { hover = $0 }
    }
}

extension RecordCard {
    /// О чём был разговор: первая строка выжимки или первая фраза.
    var gist: String? {
        if !summary.isEmpty, summary != Assistant.noSpeech,
           let line = Notify.plain(summary).split(separator: "\n").first(where: { $0.split(separator: " ").count >= 4 }) {
            return String(line)
        }
        return firstPhrase
    }
}

/// Под полем имени: люди с таким же или похожим именем. Выбрать - тот же человек; тёзку подписать иначе,
/// иначе двое сольются в одного: человек в приложении - это его имя.
struct NameHint: View {
    @Environment(AppModel.self) private var model
    let name: String
    var except: String?
    let pick: (String) -> Void

    var body: some View {
        let n = name.trimmingCharacters(in: .whitespaces)
        let found = matches(n)
        if !found.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(found, id: \.name) { p in
                    Button { pick(p.name) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "person.crop.circle").foregroundStyle(Theme.person(p.name))
                            Text(p.name)
                            Text(p.detail).foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Это он: подставить имя")
                }
                Text(found.contains { Glossary.key($0.name) == Glossary.key(n) }
                     ? "Такой человек уже есть - всё соберётся к нему. Если это тёзка, допишите фамилию или пометку."
                     : "Если это другой человек, допишите фамилию или пометку, чтобы двое не слились в одного.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
        }
    }

    private func matches(_ n: String) -> [(name: String, detail: String)] {
        guard n.count >= 2, !People.isSelf(n, selfName: model.engine.me.value) else { return [] }
        let skip = { (s: String) in except.map { Glossary.key($0) == Glossary.key(s) } == true }
        var out: [(name: String, detail: String)] = []
        for p in model.people where !p.name.hasPrefix("+") && !skip(p.name) && Self.alike(p.name, n) {
            let k = p.records.count
            out.append((p.name, "\(k) \(plural(k, "разговор", "разговора", "разговоров")), \(Format.date(p.last))"))
        }
        for c in Set(model.engine.contacts.all.values) where !skip(c) && Self.alike(c, n) && !out.contains(where: { $0.name == c }) {
            out.append((c, "контакт"))
        }
        return Array(out.prefix(4))
    }

    /// Тот же человек или тёзка по первому имени: "Нина" показывает и Нину Андреевну, и Нину Соколову.
    static func alike(_ a: String, _ b: String) -> Bool {
        Glossary.key(a) == Glossary.key(b) || Glossary.sameName(a, b)
    }
}
