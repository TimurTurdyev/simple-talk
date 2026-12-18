import SwiftUI
import TalkCore
import TalkEngine
import UniformTypeIdentifiers

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var dropping = false
    @State private var welcome = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar(search: $search)
                .navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 360)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.paper.ignoresSafeArea())
                // Отдельная полоса панели инструментов вставала на пару точек левее границы колонок;
                // без неё бумага идёт до верха окна и стыка нет.
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { model.openFiles() } label: { Label("Добавить записи", systemImage: "plus") }
                    .help("Добавить записи (⌘O)")
                RecordButton()
            }
        }
        .overlay {
            if dropping {
                ZStack {
                    Theme.ink.opacity(0.06)
                    VStack(spacing: 10) {
                        Image(systemName: "waveform.badge.plus").font(.system(size: 44, weight: .light))
                        Text("Отпустите, чтобы расшифровать").font(.title3)
                    }
                    .foregroundStyle(Theme.ink)
                }
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.ink.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [7, 5])).padding(10))
                .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return !urls.isEmpty
        } isTargeted: { dropping = $0 }
        .alert("Simple Talk", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: {
            Text(model.alert ?? "")
        }
        .sheet(isPresented: $welcome) { WelcomeSheet() }
        .sheet(isPresented: $model.quickOpen) { QuickOpen() }
        .onAppear { welcome = !model.ready || !model.missingTools.isEmpty }
        .onChange(of: model.ready) { if model.ready && model.missingTools.isEmpty { welcome = false } }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection {
        case Nav.live?:
            if model.call.rec.state != .idle { LiveRecordingView() } else { OverviewView() }
        case Nav.ask?: AskView()
        case Nav.promises?: PromisesView()
        case Nav.people?: PeopleView()
        case Nav.week?: WeekView()
        case Nav.calendar?: CalendarView()
        case Nav.trash?: TrashView()
        case let s? where s.hasPrefix(Nav.personPrefix):
            PersonView(name: String(s.dropFirst(Nav.personPrefix.count)))
        case Nav.topics?: TopicsView()
        case let s? where s.hasPrefix(Nav.topicPrefix):
            TopicView(id: String(s.dropFirst(Nav.topicPrefix.count)))
        case let s? where s.hasPrefix(Nav.taskPrefix):
            TaskView(id: String(s.dropFirst(Nav.taskPrefix.count)))
        default:
            if let r = model.full(model.selection) {
                RecordView(record: r)
                    .id(r.id)
            } else {
                OverviewView()
            }
        }
    }
}

/// Кнопка записи созвона в панели инструментов: красная точка и время, пока идёт запись.
struct RecordButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let rec = model.call.rec
        Button { model.call.toggleRecording() } label: {
            switch rec.state {
            case .recording, .paused:
                HStack(spacing: 6) {
                    Circle().fill(Theme.recording).frame(width: 8, height: 8)
                        .opacity(rec.state == .paused ? 0.4 : 1)
                    Text(Format.clock(rec.elapsed)).monospacedDigit()
                }
            default:
                Label("Записать созвон", systemImage: "record.circle")
            }
        }
        .help(rec.state == .idle ? "Записать созвон (⌃⌥⌘R)" : "Остановить и расшифровать")
    }
}

/// Боковая панель: библиотека разделов, записи по дням, внизу - что сейчас расшифровывается.
struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var search: String
    @State private var retitling: RecordCard?
    @State private var calling: RecordCard?
    /// Найденное по поиску; считается с задержкой, чтобы не искать на каждую букву.
    @State private var found: Set<String>?

    var body: some View {
        @Bindable var model = model
        let groups = groups
        List(selection: $model.selection) {
            if search.isEmpty {
                Section {
                    Group {
                    Label("Обзор", systemImage: "square.grid.2x2").labelStyle(NavLabel()).tag(Nav.overview)
                    Label("Спросить", systemImage: "text.bubble").labelStyle(NavLabel()).tag(Nav.ask)
                    // Метка выбора - последней: обёртка счётчика поверх неё прячет её от списка, и клик не срабатывает.
                    Label("Задачи", systemImage: "checklist").labelStyle(NavLabel())
                        .badge(model.dueCount)
                        .tag(Nav.promises)
                    Label("Люди", systemImage: "person.2").labelStyle(NavLabel()).tag(Nav.people)
                    Label("Темы", systemImage: "folder").labelStyle(NavLabel()).tag(Nav.topics)
                    Label("Календарь", systemImage: "calendar").labelStyle(NavLabel()).tag(Nav.calendar)
                    Label("Итоги недели", systemImage: "text.badge.checkmark").labelStyle(NavLabel()).tag(Nav.week)
                    if !model.trash.isEmpty {
                        Label("Корзина", systemImage: "trash").labelStyle(NavLabel()).badge(model.trash.count).tag(Nav.trash)
                    }
                    }
                    .listItemTint(Theme.ink)
                }
            }
            if model.call.rec.state != .idle {
                Section("Сейчас") { LiveRecordingRow().tag(Nav.live) }
            }
            if !search.isEmpty, case let tasks = model.searchTasks(search, voices: found ?? []), !tasks.isEmpty {
                Section("Задачи") {
                    ForEach(tasks) { t in
                        Label(t.heading.isEmpty ? "Без названия" : t.heading, systemImage: t.done ? "checkmark.circle" : "circle")
                            .lineLimit(1)
                            .tag(Nav.task(t.id))
                    }
                }
            }
            ForEach(groups, id: \.title) { g in
                Section(g.title) {
                    ForEach(g.records) { r in
                        RecordRow(record: r)
                            .contextMenu { menu(r) }
                            .tag(r.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                SearchField(text: $search)
                if let fixed = model.searchFixed, !search.isEmpty {
                    Text("Нашлось по «\(fixed)»").font(.caption).foregroundStyle(.secondary).padding(.leading, 4)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 6)
        }
        .overlay {
            if model.records.isEmpty && search.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text("Записей пока нет").foregroundStyle(.secondary)
                    Text("Перетащите файл в окно").font(.caption).foregroundStyle(.tertiary)
                    Spacer().frame(height: 120)
                }
            } else if groups.isEmpty && !search.isEmpty && model.searchTasks(search, voices: found ?? []).isEmpty {
                // По словам пусто: тот же запрос по смыслу находит разговор, где сказали иначе.
                VStack(spacing: 8) {
                    Text("По словам ничего не нашлось").foregroundStyle(.secondary)
                    Button("Найти по смыслу") {
                        model.selection = Nav.ask
                        model.helper.ask(search)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { WorkFooter() }
        .task(id: "\(search)|\(model.records.count)") {
            if search.isEmpty {
                found = nil
                model.query = ""
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            found = model.search(search)
            // Подсветка в записи - по исправленным словам, иначе опечатка ничего не отметит.
            model.query = model.searchFixed ?? search
        }
        .sheet(item: $retitling) { r in
            NamePopover(title: "Название записи", name: r.title, hint: "Так запись будет называться в списке и при выгрузке.",
                        placeholder: "Название", save: { model.retitle(r.id, $0); retitling = nil }, cancel: { retitling = nil })
        }
        .sheet(item: $calling) { r in
            let number = r.meta?.number ?? ""
            NamePopover(title: "Кто звонил?", name: model.engine.contacts.name(number) ?? "",
                        hint: "Все звонки с \(number) соберутся к этому человеку.", person: true,
                        except: model.engine.contacts.name(number),
                        save: { model.nameNumber(number, $0); calling = nil }, cancel: { calling = nil })
        }
    }

    /// Записи по дням: сегодня, вчера, дальше по датам.
    private var groups: [(title: String, records: [RecordCard])] {
        let cal = Calendar.current
        var out: [(title: String, records: [RecordCard])] = []
        for r in model.records where found?.contains(r.id) ?? true {
            let when = r.recorded
            let title = cal.isDateInToday(when) ? "Сегодня" : cal.isDateInYesterday(when) ? "Вчера" : Theme.day(when)
            if out.last?.title == title {
                out[out.count - 1].records.append(r)
            } else {
                out.append((title, [r]))
            }
        }
        return out
    }

    @ViewBuilder
    private func menu(_ r: RecordCard) -> some View {
        Button("Переименовать...") { retitling = r }
        if r.meta?.isCall == true { Button("Кто звонил...") { calling = r } }
        Divider()
        if r.status == .queued || r.status == .running {
            Button("Остановить расшифровку") { model.cancel(r.id) }
        } else {
            Button("Расшифровать заново") { model.retry(r.id) }
        }
        Button("Показать в Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(r.files.map { URL(fileURLWithPath: $0) })
        }
        Divider()
        Button("Удалить везде", role: .destructive) { model.trashRecord(r.id) }
            .help("В корзину на Маке и на телефоне; насовсем - через 30 дней")
        Button("Убрать только с Мака") { model.forgetHere(r.id) }
            .help("На телефоне запись остаётся, Мак её больше не принимает")
    }
}

/// Низ боковой панели: ход текущей расшифровки и сколько ждёт; пусто - ничего не показываем.
struct WorkFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            PhoneSyncLine()
            ChatExportLine()
            FailedLine()
            progress
        }
    }

    @ViewBuilder private var progress: some View {
        let waiting = model.records.filter { $0.status == .queued }.count
        if let p = model.progress, let r = model.record(p.id) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(r.title).lineLimit(1)
                    Spacer()
                    if waiting > 0 { Text("ещё \(waiting)").foregroundStyle(.secondary) }
                }
                .font(.caption)
                if p.progress.total > 0 {
                    ProgressView(value: Double(p.progress.done), total: Double(p.progress.total)).controlSize(.small)
                } else {
                    ProgressView().progressViewStyle(.linear).controlSize(.small)
                }
                Text(p.progress.stage).font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)
        } else if !model.ready || !model.missingTools.isEmpty {
            Label("Модели не установлены", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.bar)
        }
    }
}

/// Пункт меню слева: иконки разной ширины стоят в одной колонке, и названия начинаются ровно.
struct NavLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
                .symbolRenderingMode(.hierarchical)
                .frame(width: 22, alignment: .center)
            configuration.title
        }
    }
}

/// Приём с телефона: что приходит сейчас, а после - сколько получено. Итог висит 15 минут.
struct PhoneSyncLine: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        if let s = model.sources.phoneSync, s.active || recent(s) {
            VStack(alignment: .leading, spacing: 5) {
                Label(title(s), systemImage: s.active ? "iphone.and.arrow.forward" : "iphone")
                    .font(.caption)
                    .lineLimit(2)
                if s.active {
                    if s.total > 0, !s.file.isEmpty {
                        ProgressView(value: Double(s.bytes), total: Double(s.total)).controlSize(.small)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.small)
                    }
                }
                if let e = s.error {
                    Text(e).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                }
            }
            .padding(.horizontal, compact ? 0 : 14)
            .padding(.vertical, compact ? 0 : 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(compact ? AnyShapeStyle(.clear) : AnyShapeStyle(.bar))
        }
    }

    private func recent(_ s: PhoneSync) -> Bool {
        guard let at = s.finished else { return false }
        return Date().timeIntervalSince(at) < 15 * 60
    }

    private func title(_ s: PhoneSync) -> String {
        let n = s.received
        if s.active {
            let of = s.expected > 0 ? " из \(s.expected)" : ""
            if s.file.isEmpty { return "\(s.device): проверяю, чего нет на Маке" + (n > 0 ? ", принято \(n)\(of)" : "") }
            let pct = s.total > 0 ? ", \(s.bytes * 100 / s.total)%" : ""
            return "Принимаю с \(s.device): \(n + 1)\(of)\(pct)"
        }
        let at = s.finished.map(Format.time) ?? ""
        return n == 0 ? "\(s.device): новых записей нет, \(at)"
            : "Получено \(n) \(plural(n, "запись", "записи", "записей")) с телефона, \(at)"
    }
}

/// Записи, которые не расшифровались: видно сразу, повторить одной кнопкой.
struct FailedLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let n = model.records.filter { $0.status == .failed }.count
        if n > 0 {
            HStack {
                Label("Не расшифровалось: \(n)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Spacer()
                Button("Повторить") { model.retryFailed() }.buttonStyle(.borderless)
            }
            .font(.caption)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }
}

/// Идущая запись созвона наверху списка: время и кнопка остановки.
struct LiveRecordingRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Theme.recording).frame(width: 8, height: 8)
                .opacity(model.call.rec.state == .paused ? 0.4 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.call.rec.state == .paused ? "Пауза" : model.call.rec.state == .saving ? "Сохраняю" : "Идёт запись")
                if !model.call.rec.app.isEmpty { Text(model.call.rec.app).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(Format.clock(model.call.rec.elapsed)).monospacedDigit().foregroundStyle(.secondary)
            Button { model.call.stopRecording() } label: { Image(systemName: "stop.fill") }
                .buttonStyle(.borderless)
                .help("Остановить и расшифровать")
        }
    }
}

struct RecordRow: View {
    @Environment(AppModel.self) private var model
    /// Выделенная строка залита чернилами: иконка чернилами на ней пропала бы.
    @Environment(\.backgroundProminence) private var prominence
    let record: RecordCard

    /// Ход читается только в идущей строке: тики расшифровки не перерисовывают весь список.
    private var progress: JobProgress? {
        guard record.status == .running, let p = model.progress, p.id == record.id else { return nil }
        return p.progress
    }

    var body: some View {
        let kind = model.kind(record)
        let fresh = model.unseen.contains(record.id)
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: kind.icon)
                .font(.system(size: 13))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(record.status == .failed ? AnyShapeStyle(.orange)
                                 : prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.ink))
                .frame(width: 18, height: 18)
                .overlay(alignment: .topLeading) {
                    if fresh {
                        Circle().fill(Theme.ink).frame(width: 7, height: 7).offset(x: -3, y: -2)
                    }
                }
                .help(fresh ? "\(kind.help), новая с телефона" : kind.help)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(model.title(record))
                        .fontWeight(fresh ? .semibold : .regular)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Format.time(record.recorded))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    if let d = record.duration {
                        Text(Format.clock(d)).font(.caption.monospacedDigit())
                        ShareBar(shares: talkTime(record), palette: VoicePalette(record))
                            .frame(width: 44)
                    }
                    if record.meta?.incomplete == true {
                        Text("оборвалась").font(.caption)
                    }
                    Spacer(minLength: 0)
                    StatusBadge(status: record.status, progress: progress)
                }
                .foregroundStyle(.secondary)
                if let s = model.snippet(record) {
                    Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

struct StatusBadge: View {
    let status: Status
    let progress: JobProgress?

    var body: some View {
        switch status {
        case .done: EmptyView()
        case .queued: Text("в очереди").font(.caption)
        case .running:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                if let p = progress, p.total > 0 {
                    Text("\(p.done * 100 / p.total)%").font(.caption.monospacedDigit())
                } else {
                    Text(progress?.stage ?? "готовлю").font(.caption).lineLimit(1)
                }
            }
        case .failed: Text("ошибка").font(.caption).foregroundStyle(.orange).help("Не расшифровалась: правый клик -> Расшифровать заново")
        case .canceled: Text("не расшифрована").font(.caption).help("Расшифровать: правый клик или кнопка в записи")
        }
    }
}

/// Первый запуск: что поставить, что скачается и сколько весит. Без этого расшифровка не заработает.
struct WelcomeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Simple Talk").font(Theme.title)
                    Text("Расшифровка разговоров на этом Маке. Записи никуда не отправляются.").foregroundStyle(.secondary)
                }
            }
            step(1, done: model.missingTools.isEmpty, title: "Программы для звука",
                 text: model.missingTools.isEmpty ? "Нужные программы установлены." : tools.text) {
                if !model.missingTools.isEmpty && !Models.canFetchTools {
                    ForEach(tools.commands, id: \.self) { TerminalCommand(command: $0) }
                    Text("Когда Терминал закончит, вернитесь сюда: галочка появится сама.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            step(2, done: model.ready, title: "Модели распознавания",
                 text: "Около 1.6 ГБ моделей, один раз. Скачивание только по этой кнопке.")
            if model.installing {
                VStack(alignment: .leading, spacing: 6) {
                    if let f = model.installProgress.fraction {
                        ProgressView(value: f)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(model.installProgress.text).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.leading, 38)
            }
            step(3, done: false, title: "Запись созвонов - по желанию",
                 text: "При первой записи macOS спросит доступ к микрофону и к звуку системы. Видео не пишется.")
            HStack {
                Button("Позже") { dismiss() }
                Spacer()
                Button(model.installing ? "Ставлю..." : model.ready ? "Готово" : "Скачать и поставить") {
                    if model.ready { dismiss() } else { model.install() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.installing || (!model.missingTools.isEmpty && !Models.canFetchTools))
            }
        }
        .padding(28)
        .frame(width: 520)
        .task {
            while !Task.isCancelled && !model.missingTools.isEmpty {
                try? await Task.sleep(for: .seconds(2))
                model.recheckTools()
            }
        }
    }

    /// Что сказать и что дать скопировать: без Homebrew сначала его установка.
    private var tools: (text: String, commands: [String]) {
        if Models.canFetchTools {
            let mb = Models.tools(for: model.missingTools).reduce(Int64(0)) { $0 + $1.size } >> 20
            return ("Скачаются сами при установке, около \(max(mb, 1)) МБ. Терминал не нужен.", [])
        }
        let install = Worker.brewCommand(model.missingTools)
        if Exec.find("brew") == nil {
            return ("Нужен Homebrew - бесплатный установщик программ для Мака. Откройте Терминал, вставьте по очереди две команды "
                + "и нажмите Return после каждой. Первая попросит пароль от Мака.", [Worker.homebrewCommand, install])
        }
        return ("Откройте Терминал, вставьте команду и нажмите Return.", [install])
    }

    private func step(_ n: Int, done: Bool, title: String, text: String, @ViewBuilder more: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Theme.voices[1] : Theme.ink.opacity(0.12)).frame(width: 26, height: 26)
                if done {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
                } else {
                    Text("\(n)").font(.callout.weight(.semibold)).foregroundStyle(Theme.ink)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                more()
            }
        }
    }
}

/// Команда для Терминала с кнопкой копирования: набирать её руками не нужно.
private struct TerminalCommand: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(command).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(copied ? "Скопировано" : "Скопировать") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 6))
    }
}

/// Разделы, которые живут в той же выборке, что и записи.
enum Nav {
    static let overview = "@overview"
    static let live = "@live"
    static let ask = "@ask"
    static let promises = "@promises"
    static let people = "@people"
    static let week = "@week"
    static let calendar = "@calendar"
    static let trash = "@trash"
    static let personPrefix = "@person:"
    static let topics = "@topics"
    static let topicPrefix = "@topic:"
    static let taskPrefix = "@task:"

    static func topic(_ id: String) -> String { topicPrefix + id }

    static func task(_ id: String) -> String { taskPrefix + id }

    static func person(_ name: String) -> String { personPrefix + name }
}
