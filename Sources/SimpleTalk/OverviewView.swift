import SwiftUI
import TalkAPI
import TalkCore
import TalkEngine

/// Главный экран, пока запись не выбрана: слева что ждёт решения и последние разговоры, справа месяц в цифрах.
/// В узком окне колонки встают одна под другую.
struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @State private var wide = true

    var body: some View {
        if model.records.isEmpty {
            EmptyHome()
        } else {
            let s = Stats(model.records)
            Page(Self.today(), subtitle: s.lately, width: 1120) {
                // По ширине, а не ViewThatFits: длинная строка о разговоре раздувала бы колонку и роняла раскладку в одну.
                if wide {
                    HStack(alignment: .top, spacing: 48) {
                        main.frame(minWidth: 480, maxWidth: .infinity, alignment: .leading)
                        side(s).frame(width: 340)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 36) {
                        main
                        side(s)
                    }
                }
            }
            .onGeometryChange(for: Bool.self) { $0.size.width >= 1000 } action: { wide = $0 }
        }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 32) {
            DecisionBlock()
            GuessBlock()
            TwinBlock()
            AttentionBlock()
            RecentBlock(records: Array(model.records.prefix(8)))
        }
    }

    private func side(_ s: Stats) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            MonthBlock(stats: s)
            TopPeople()
            if let sp = model.monthSpeech {
                VStack(alignment: .leading, spacing: 8) {
                    SpeechBlock(stats: sp.stats, hours: sp.hours, compact: true)
                    Text("За 30 дней, \(spoken(sp.hours * 3600)) с раздельными голосами.").font(.caption).foregroundStyle(.tertiary)
                }
            }
            AppBlock()
        }
    }

    /// "Пятница, 24 октября".
    static func today(_ now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "EEEE, d MMMM"
        let s = f.string(from: now)
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}

/// Предложения помощника, которые ждут решения: одной строкой с переходом к разбору.
struct DecisionBlock: View {
    @Environment(AppModel.self) private var model
    /// Что делает "Разобрать": по умолчанию - переход на страницу обещаний.
    var open: (() -> Void)?

    var body: some View {
        let n = model.suggestedCount
        if n > 0 {
            Button {
                if let open { return open() }
                model.reviewPromises = true
                model.selection = Nav.promises
            } label: {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: "sparkle").font(.title2).foregroundStyle(Theme.voices[3])
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(n) \(plural(n, "дело ждёт", "дела ждут", "дел ждут")) вашего решения").font(.system(size: 15, weight: .semibold))
                        Text("Помощник нашёл их в разговорах: оставить в списке или убрать.").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Text("Разобрать").font(.callout.weight(.medium)).foregroundStyle(Theme.ink)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.ink)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(Theme.voices[3].opacity(0.09), in: .rect(cornerRadius: 12))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Голоса, похожие на знакомых: подтвердить одной кнопкой, не открывая запись. Пока не подтвердили,
/// разговор не засчитывается человеку.
struct GuessBlock: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let list = model.guessed
        if !list.isEmpty || model.confirmed != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionTitle("Кто говорит")
                    Text("\(list.count)").foregroundStyle(.secondary)
                }
                if let c = model.confirmed {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                        Text("\(Theme.speaker(c.label)) подписан: \(c.name)").foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("Отменить") { model.undoConfirm() }
                    }
                }
                ForEach(list.prefix(3)) { r in
                    ForEach((r.guesses ?? [:]).sorted { $0.key < $1.key }, id: \.key) { label, g in
                        HStack(spacing: 10) {
                            Image(systemName: "person.wave.2").foregroundStyle(Theme.person(g.name))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(Theme.speaker(label)): похоже, это \(g.name)"
                                     + (GuessText.channel(g, meta: r.meta, stereo: r.settings.stereo, label, contacts: model.engine.contacts.all).map { " (\($0))" } ?? ""))
                                    .lineLimit(1)
                                Button { model.selection = r.id } label: {
                                    Text("\(model.title(r)), \(Theme.when(r.recorded))").font(.caption).foregroundStyle(Theme.ink)
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer(minLength: 8)
                            Button("Да") { model.confirmGuess(r.id, voice: label, name: g.name) }
                            Button("Не он") { model.rejectGuess(r.id, voice: label) }
                        }
                    }
                }
                if list.count > 3 {
                    Text("Ещё \(list.count - 3) \(plural(list.count - 3, "запись", "записи", "записей")): голос подтверждается на странице записи.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Один человек под двумя именами: собрать в одно или запомнить, что это разные люди.
struct TwinBlock: View {
    @Environment(AppModel.self) private var model
    @State private var joining: (from: String, into: String)?

    var body: some View {
        let list = model.twins
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Один человек?")
                ForEach(list.map { [$0.0, $0.1] }, id: \.self) { pair in
                    let a = pair[0], b = pair[1]
                    HStack(spacing: 10) {
                        Image(systemName: "person.2").foregroundStyle(Theme.person(a))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(a) и \(b)").lineLimit(1)
                            Text([a, b].map { n in "\(n): " + count(n) }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Menu("Объединить") {
                            Button("Оставить имя \(a)") { joining = (b, a) }
                            Button("Оставить имя \(b)") { joining = (a, b) }
                        }
                        .fixedSize()
                        Button("Разные") { model.keepApart(a, b) }
                    }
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
                Text(joining.map { "Останется \"\($0.into)\": разговоры, голос, задачи, номера и темы соберутся к нему." } ?? "")
            }
        }
    }

    private func count(_ name: String) -> String {
        let n = model.person(name)?.records.count ?? 0
        return "\(n) \(plural(n, "разговор", "разговора", "разговоров"))"
    }
}

/// Месяц в цифрах: два главных числа, сравнение с прошлым месяцем словами и 30 дней столбиками. Долю речи
/// показывает "Как вы говорите" за те же 30 дней: вторая цифра по другим записям спорила бы с ней.
struct MonthBlock: View {
    let stats: Stats

    var body: some View {
        let s = stats
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(s.monthTitle)
            HStack(alignment: .firstTextBaseline, spacing: 22) {
                number("\(s.monthCount)", plural(s.monthCount, "разговор", "разговора", "разговоров"))
                number(spoken(s.monthSeconds), "вместе")
            }
            Text(s.compared).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ActivityStrip(days: s.days)
            Text("Всего в архиве \(s.totalCount) \(plural(s.totalCount, "запись", "записи", "записей")), \(spoken(s.totalSeconds)).")
                .font(.caption).foregroundStyle(.tertiary)
        }
    }

    private func number(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(Theme.voice(36, bold: true)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Цифры для обзора; считаются из записей в памяти, это быстро даже на сотнях записей.
struct Stats {
    struct Day: Identifiable {
        var date: Date
        var seconds: Double
        var count: Int
        var id: Date { date }
    }

    var monthCount = 0
    var monthSeconds = 0.0
    var monthWords = 0
    var lastMonthCount = 0
    var lastMonthSeconds = 0.0
    var totalCount = 0
    var totalSeconds = 0.0
    var queued = 0
    var days: [Day] = []

    static let months = ["январе", "феврале", "марте", "апреле", "мае", "июне", "июле", "августе", "сентябре", "октябре", "ноябре", "декабре"]
    static let named = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь", "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"]

    var monthTitle = ""
    var lastMonthName = ""
    var todayCount = 0
    var todaySeconds = 0.0
    var yesterdayCount = 0
    var yesterdaySeconds = 0.0
    var monthWordsText: String { monthWords.formatted() }

    /// Подзаголовок обзора: что было сегодня или вчера и что в очереди.
    var lately: String {
        let talk = { (n: Int, secs: Double) in "\(n) \(plural(n, "разговор", "разговора", "разговоров")), \(spoken(secs))" }
        var parts: [String] = []
        if todayCount > 0 { parts.append("Сегодня " + talk(todayCount, todaySeconds)) }
        if yesterdayCount > 0 { parts.append((todayCount > 0 ? "вчера " : "Вчера ") + talk(yesterdayCount, yesterdaySeconds)) }
        if parts.isEmpty { parts.append("Сегодня и вчера разговоров не было") }
        if queued > 0 { parts.append("\(queued) \(plural(queued, "запись", "записи", "записей")) в очереди на расшифровку") }
        return parts.joined(separator: ", ")
    }

    /// С прошлым месяцем словами: "+51" при одном разговоре в сентябре ничего не говорит.
    var compared: String {
        let words = "\(monthWordsText) \(plural(monthWords, "слово", "слова", "слов")) расшифровано"
        guard lastMonthCount > 0 else { return words + ". В \(lastMonthName) записей не было." }
        return words + ". В \(lastMonthName) - \(lastMonthCount) \(plural(lastMonthCount, "разговор", "разговора", "разговоров")), \(spoken(lastMonthSeconds))."
    }

    init(_ records: [RecordCard], now: Date = Date()) {
        let cal = Calendar.current
        monthTitle = Self.named[cal.component(.month, from: now) - 1]
        lastMonthName = Self.months[(cal.component(.month, from: now) + 10) % 12]
        let today = cal.startOfDay(for: now)
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        var byDay: [Date: Day] = [:]
        for r in records {
            if r.status == .queued || r.status == .running { queued += 1 }
            guard let duration = r.duration else { continue }
            let when = r.recorded
            totalCount += 1
            totalSeconds += duration
            if cal.isDate(when, equalTo: now, toGranularity: .month) {
                monthCount += 1
                monthSeconds += duration
                monthWords += r.words
            } else if let prev = cal.date(byAdding: .month, value: -1, to: now), cal.isDate(when, equalTo: prev, toGranularity: .month) {
                lastMonthCount += 1
                lastMonthSeconds += duration
            }
            let day = cal.startOfDay(for: when)
            if day == today { todayCount += 1; todaySeconds += duration }
            if day == yesterday { yesterdayCount += 1; yesterdaySeconds += duration }
            byDay[day, default: Day(date: day, seconds: 0, count: 0)].seconds += duration
            byDay[day]!.count += 1
        }
        days = (0..<30).reversed().map { back in
            let d = cal.date(byAdding: .day, value: -back, to: today)!
            return byDay[d] ?? Day(date: d, seconds: 0, count: 0)
        }
    }
}

/// Последние 30 дней столбиками: высота - сколько минут разговаривали.
struct ActivityStrip: View {
    let days: [Stats.Day]
    @State private var hover: Date?

    var body: some View {
        let peak = max(days.map(\.seconds).max() ?? 0, 60)
        VStack(alignment: .leading, spacing: 6) {
            Text("Самый долгий день - \(spoken(peak))").font(.caption).foregroundStyle(.tertiary)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(days) { d in
                    let today = Calendar.current.isDateInToday(d.date)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(d.seconds > 0 ? Theme.voices[0].opacity(today ? 1 : 0.75) : Color.secondary.opacity(0.15))
                        .frame(height: d.seconds > 0 ? max(6, 64 * d.seconds / peak) : 3)
                        .frame(maxWidth: .infinity)
                        .onHover { hover = $0 ? d.date : (hover == d.date ? nil : hover) }
                }
            }
            .frame(height: 64, alignment: .bottom)
            HStack {
                if let h = hover, let d = days.first(where: { $0.date == h }) {
                    Text(Format.date(d.date) + (d.count > 0
                        ? ": \(d.count) \(plural(d.count, "разговор", "разговора", "разговоров")), \(spoken(d.seconds))" : ": тихо"))
                } else {
                    Text(days.first.map { Theme.day($0.date) } ?? "")
                    Spacer()
                    Text("сегодня")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// С кем больше всего говорили за 30 дней: по именам и номерам, полоской - сколько минут.
struct TopPeople: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let since = Date().addingTimeInterval(-30 * 86400)
        let rows = model.people.map { p in
            (p, p.records.compactMap { model.record($0) }.filter { $0.recorded >= since }
                .reduce(0.0) { $0 + ($1.duration ?? 0) })
        }
        .filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(5)
        let peak = rows.first?.1 ?? 1
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Чаще всего на связи")
                ForEach(Array(rows), id: \.0.name) { p, secs in
                    Button { model.selection = Nav.person(p.name) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(p.name.hasPrefix("+") ? Theme.phone(p.name) : p.name).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(spoken(secs)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            GeometryReader { g in
                                Capsule().fill(Theme.person(p.name).opacity(0.8)).frame(width: max(4, g.size.width * secs / peak), height: 4)
                            }
                            .frame(height: 4)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                Text("За последние 30 дней.").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }
}

/// Что ждёт внимания: просроченные и ближайшие сроки обещаний и своих задач.
struct AttentionBlock: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let soon = cal.date(byAdding: .day, value: 3, to: today)!
        let promises = model.records.flatMap { r in (r.promises ?? []).filter(\.open).compactMap { p in
            p.dueDate(said: r.recorded).flatMap { $0 < soon ? (r, p, $0) : nil }
        } }.sorted { $0.2 < $1.2 }
        let todos = model.todos.filter { !$0.done }.compactMap { t in t.dueDate.flatMap { $0 < soon ? (t, $0) : nil } }
        let late = promises.filter { $0.2 < today }.count + todos.filter { $0.1 < today }.count
        if !promises.isEmpty || !todos.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SectionTitle("Ближайшие сроки", count: promises.count + todos.count)
                    if late > 0 {
                        Text("\(late) просрочено").font(.callout).foregroundStyle(Theme.voices[3])
                    }
                    Spacer()
                    Button("Все задачи") { model.selection = Nav.promises }.buttonStyle(.link)
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(promises.prefix(5), id: \.1.id) { PromiseRow(record: $0.0, promise: $0.1, compact: true) }
                    ForEach(todos.prefix(max(0, 5 - promises.count)), id: \.0.id) { TodoRow(todo: $0.0, compact: true) }
                }
            }
        }
    }
}

/// Само приложение: версия, телефоны, память, место на диске. Подробности - в настройках, вкладка "Состояние".
struct AppBlock: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var appMem: UInt64 = 0
    @State private var workerMem: UInt64?
    @State private var data: UInt64?
    @State private var models: UInt64?
    @State private var free: Int64?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Simple Talk \(TalkAPI.version)").font(.callout.weight(.medium))
                Spacer()
                Button("Подробнее") {
                    UserDefaults.standard.set("status", forKey: "settingsTab")
                    openSettings()
                }
                .buttonStyle(.link)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                row("Распознавание", model.ready ? "готово" : "не установлено")
                if model.sources.phoneOn {
                    if model.sources.phoneDevices.isEmpty { phone("Телефон", "не подключён") }
                    ForEach(model.sources.phoneDevices) { d in phone(d.name, d.status()) }
                }
                row(workerMem == nil ? "Память, модели выгружены" : "Память с моделями", Usage.text(appMem + (workerMem ?? 0)))
                row("Записи и индекс", data.map(Usage.text) ?? "...")
                row("Модели", models.map(Usage.text) ?? "...")
                row("Свободно на диске", free.map { Usage.text(UInt64(max(0, $0))) } ?? "...")
            }
            .font(.callout)
        }
        .padding(14)
        .background(Color.primary.opacity(0.03), in: .rect(cornerRadius: 12))
        .task {
            let sizes = await Task.detached(priority: .utility) {
                let env = Usage.size(Paths.environment)
                let weights = Usage.modelDirs.reduce(UInt64(0)) { $0 + Usage.size($1.1) }
                let free = (try? Paths.data.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                    .volumeAvailableCapacityForImportantUsage
                return (Usage.size(Paths.data) - env, weights, free)
            }.value
            (data, models, free) = sizes
        }
        .task {
            while !Task.isCancelled {
                model.sources.refreshPhones()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .task {
            while !Task.isCancelled {
                appMem = Usage.appMemory
                if let pid = await model.helper.assistant.workerPID() { workerMem = Usage.memory(pid) } else { workerMem = nil }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

extension AppBlock {
    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).monospacedDigit()
        }
    }

    private func phone(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary).lineLimit(1)
            Button(v) {
                UserDefaults.standard.set("phones", forKey: "settingsTab")
                openSettings()
            }
            .buttonStyle(.link)
        }
    }
}

struct RecentBlock: View {
    let records: [RecordCard]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle("Последние разговоры")
            ForEach(records) { r in RecordLine(record: r, about: true) }
        }
    }
}

/// Пустое приложение - приглашение начать: перетащить файл или записать созвон.
struct EmptyHome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page("Перетащите сюда запись разговора",
             subtitle: "Звонок, созвон или диктофон: ogg, mp3, wav, m4a, видео. Текст будет по репликам, с таймкодами и голосами. Файлы остаются на этом Маке.") {
            EmptyState("Или запишите созвон", "Телемост, Zoom, Telegram, браузер: две дорожки - вы и собеседник.") {
                HStack(spacing: 12) {
                    Button("Выбрать файлы...") { model.openFiles() }
                        .buttonStyle(.borderedProminent)
                    Button {
                        model.call.startRecording(app: UserDefaults.standard.string(forKey: "recApp"))
                    } label: {
                        Label("Записать созвон", systemImage: "record.circle")
                    }
                }
                .controlSize(.large)
            }
        }
    }
}
