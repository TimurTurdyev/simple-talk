import AppKit
import SwiftUI
import TalkAPI
import TalkCore
import TalkEngine

struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = "transcribe"

    var body: some View {
        TabView(selection: $tab) {
            TranscribeSettings()
                .tabItem { Label("Расшифровка", systemImage: "text.quote") }.tag("transcribe")
            SourcesSettings()
                .tabItem { Label("Источники", systemImage: "tray.and.arrow.down") }.tag("sources")
            PhoneSettings()
                .tabItem { Label("Телефоны", systemImage: "iphone.gen3") }.tag("phones")
            VoicesSettings()
                .tabItem { Label("Голоса", systemImage: "person.wave.2") }.tag("voices")
            DictionarySettings()
                .tabItem { Label("Словарь", systemImage: "character.book.closed") }.tag("dictionary")
            AssistantSettings()
                .tabItem { Label("Помощник", systemImage: "sparkles") }.tag("assistant")
            StatusSettings()
                .tabItem { Label("Состояние", systemImage: "gauge.with.dots.needle.33percent") }.tag("status")
        }
        .frame(width: 560)
    }
}

struct TranscribeSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("models") private var models = Settings.defaultModels
    @AppStorage("autoRecord") private var autoRecord = "ask"
    @AppStorage("checkUpdates") private var checkUpdates = false
    @AppStorage("transcribeNow") private var transcribeNow = true

    var body: some View {
        Form {
            Section {
                Picker("Когда начинается созвон", selection: Binding(get: { autoRecord }, set: {
                    autoRecord = $0
                    model.call.setAutoRecord($0)
                })) {
                    Text("Предлагать запись").tag("ask")
                    Text("Записывать сразу").tag("auto")
                    Text("Ничего не делать").tag("off")
                }
            } footer: {
                Text("Созвон замечается, когда Телемост, Zoom, Telegram или браузер держат микрофон дольше 5 секунд. "
                    + "Запись останавливается сама, когда приложение отпустит микрофон.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Расшифровывать запись сразу после остановки", isOn: $transcribeNow)
            } footer: {
                Text("Если выключено, запись остаётся в списке нерасшифрованной, пока вы не нажмёте \"Расшифровать\" в ней самой.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Проверять обновления раз в день", isOn: $checkUpdates)
            } footer: {
                Text("Приложение запрашивает только номер последней версии с simple-talk.ru. Можно проверять вручную: Simple Talk -> Проверить обновления.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Распознавание") {
            Picker("Модель", selection: $models) {
                Text("Точная: две модели вместе, со знаками препинания").tag(Settings.defaultModels)
                Text("Быстрая: одна модель").tag("v3_e2e_rnnt")
                Text("Без знаков препинания").tag("v3_rnnt")
                Text("Три модели: медленнее").tag("v3_rnnt,v3_ctc,v3_e2e_rnnt")
                if Worker.appleSilicon {
                    Text("Запасная модель").tag("whisper")
                }
            }
            }
        }
        .formStyle(.grouped)
    }
}

/// Откуда записи приходят сами: папки с синхронизацией и телефон по Wi-Fi.
struct SourcesSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            if VoiceMemos.available {
                Section {
                    Toggle("Записи Диктофона", isOn: Binding(get: { model.sources.watched.contains { $0.path == memos.path } }, set: { on in
                        if on { model.sources.watch(memos, importExisting: askImportExisting()) } else { model.sources.unwatch(memos) }
                    }))
                } footer: {
                    Text("Всё, что надиктовано в Диктофоне на iPhone (с синхронизацией через iCloud) или на этом Маке, "
                        + "расшифруется само, с названием из Диктофона. macOS один раз спросит разрешение на доступ к его данным.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(model.sources.watched.filter { $0.path != memos.path }, id: \.self) { f in
                    HStack {
                        Image(systemName: "folder")
                        Text(f.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Убрать") { model.sources.unwatch(f) }
                    }
                }
                Button("Добавить папку...") { addFolder() }
            } header: {
                Text("Папки")
            } footer: {
                Text("Новые записи из этих папок расшифровываются сами: например, папка, куда синхронизируются звонки "
                    + "с телефона (Syncthing, Яндекс Диск, Google Drive). Части звонка ждут друг друга.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            ChatsSettings()

            Section {
                HStack {
                    Image(systemName: "folder")
                    Text(AppModel.vaultFolder?.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") ?? "Папка не выбрана")
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if AppModel.vaultFolder != nil {
                        Button("Выгрузить сейчас") { model.syncVault(after: .zero) }
                        Button("Отключить") { model.setVault(nil) }
                    }
                    Button("Выбрать...") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        panel.message = "Папка в хранилище Obsidian, например Хранилище/Разговоры"
                        if panel.runModal() == .OK { model.setVault(panel.url) }
                    }
                }
                if let st = model.vaultStatus { Text(st).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("Выгрузка в Obsidian")
            } footer: {
                Text("Каждый разговор - файл с выжимкой, обещаниями, пометками и текстом; у людей свои страницы со ссылками. "
                    + "Обновляется само. Свои правки в этих файлах перезапишутся - пишите заметки в другие файлы и ссылайтесь на эти.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Папка, куда приходят записи"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.sources.watch(url, importExisting: askImportExisting())
    }

    private var memos: URL { VoiceMemos.folder.standardizedFileURL }

    private func askImportExisting() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Расшифровать записи, которые уже лежат в папке?"
        alert.informativeText = "Иначе возьмём только новые."
        alert.addButton(withTitle: "Только новые")
        alert.addButton(withTitle: "Все")
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// Подключённые телефоны: какой когда был на связи, подключить новый, отвязать старый.
struct PhoneSettings: View {
    @Environment(AppModel.self) private var model
    @State private var unpair: PhoneInbox.Device?

    var body: some View {
        let devices = model.sources.phoneDevices
        Form {
            Section {
                Toggle("Принимать записи с телефона", isOn: Binding(get: { model.sources.phoneOn }, set: { model.sources.setPhone($0) }))
                Toggle("Открывать Simple Talk при входе в систему", isOn: Binding(get: { model.sources.launchAtLogin }, set: { model.sources.setLaunchAtLogin($0) }))
            } footer: {
                Text("Мак виден только в домашней сети и принимает файлы только от подключённого телефона. В интернет ничего не уходит.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.sources.phoneOn {
                Section("Подключённые") {
                    if devices.isEmpty {
                        Text("Пока ни одного").foregroundStyle(.secondary)
                    }
                    ForEach(devices) { d in
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: "iphone.gen3")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.name)
                                Text(d.status() + ", подключён \(Theme.day(d.paired))").font(.caption).foregroundStyle(.secondary)
                                if let again = d.replaced(by: devices) {
                                    Text("Этот телефон подключили заново \(Theme.day(again.paired)), старую связь можно отвязать.")
                                        .font(.caption).foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Button("Отвязать...") { unpair = d }
                        }
                    }
                }
                Section {
                    HStack {
                        if let code = model.sources.phoneCode {
                            Text("Код для телефона:")
                            Text(code).font(.system(.title2, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                            Text("10 минут").foregroundStyle(.secondary)
                        } else {
                            Text("Получите код и введите его в Simple Record на телефоне")
                        }
                        Spacer()
                        Button("Получить код") { model.sources.newPhoneCode() }
                    }
                } header: {
                    Text("Подключить телефон")
                } footer: {
                    Text("Переставили Simple Record - подключите телефон заново, а старую связь отвяжите. "
                        + "Если телефон не находит Мак (роутер изолирует устройства), подключите его кабелем с включённой "
                        + "отладкой по USB - связь пойдёт по кабелю." + (model.sources.phonePort.map { " Порт \($0)." } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            while !Task.isCancelled {
                model.sources.refreshPhones()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .confirmationDialog("Отвязать \(unpair?.name ?? "телефон")?", isPresented: Binding(get: { unpair != nil }, set: { if !$0 { unpair = nil } }),
                            presenting: unpair) { d in
            Button("Отвязать", role: .destructive) { model.sources.forget(d) }
        } message: { _ in
            Text("Телефон перестанет присылать записи и задачи, пока его не подключат заново кодом. Записи на Маке останутся.")
        }
    }
}

extension PhoneInbox.Device {
    /// "на связи сейчас, по кабелю", "был на связи 5 мин назад", "ещё не выходил на связь".
    func status(now: Date = Date()) -> String {
        guard let seen else { return "ещё не выходил на связь" }
        let ago = now.timeIntervalSince(seen)
        if ago < 120 { return "на связи сейчас" + (cable == true ? ", по кабелю" : ", по Wi-Fi") }
        if ago < 3600 { return "был на связи \(Int(ago / 60)) мин назад" }
        if Calendar.current.isDate(seen, inSameDayAs: now) { return "был на связи сегодня в \(Format.time(seen))" }
        return "был на связи \(Theme.when(seen))"
    }

    /// Тот же телефон, подключённый позже, а эта связь с тех пор молчит: Simple Record переставили.
    func replaced(by all: [Self]) -> Self? {
        all.filter { $0.id != id && $0.name == name && $0.paired > (seen ?? paired) }.max { $0.paired < $1.paired }
    }
}

/// Знакомые голоса: кого приложение узнаёт в новых записях.
/// Личный словарь: имена и термины, которые распознавание узнаёт по подсказке.
struct DictionarySettings: View {
    @Environment(AppModel.self) private var model
    @State private var entries: [WordEntry] = []
    @State private var draft = ""
    @State private var filter = ""

    private static let sources = ["voice": "имя человека", "edit": "из правки", "manual": "вручную", "contact": "телефон",
                                  "calendar": "календарь"]

    var body: some View {
        Form {
            Section {
                Text("Словарь копится сам: имена, которые вы дали голосам, имена, исправленные в расшифровке, и словарь "
                    + "телефона. Имя звонящего и участники встречи из Календаря подсказываются для своей записи. "
                    + "По словарю распознавание лучше узнаёт ваших людей и пишет их с заглавной; здесь можно убрать лишнее.")
                    .font(.callout).foregroundStyle(.secondary)
                if entries.count > 20 {
                    TextField("Найти", text: $filter, prompt: Text("слово из словаря"))
                }
            }
            group("Имена", entries.filter { $0.isName && matches($0) })
            group("Термины", entries.filter { !$0.isName && matches($0) })
            Section {
                HStack {
                    TextField("Добавить вручную", text: $draft, prompt: Text("Злата, ромашка"))
                        .onSubmit(add)
                    Button("Добавить", action: add).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text("С заглавной - имя, с маленькой - термин; только русские слова.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minHeight: 360, maxHeight: 560)
        .onAppear(perform: reload)
    }

    @ViewBuilder
    private func group(_ title: String, _ list: [WordEntry]) -> some View {
        Section(title) {
            if list.isEmpty {
                Text("Пока пусто").foregroundStyle(.secondary)
            }
            ForEach(list) { e in
                HStack {
                    Text(e.word)
                    Text(Self.sources[e.source] ?? e.source).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Убрать") {
                        model.engine.words.remove(e.key)
                        reload()
                    }
                }
            }
        }
    }

    private func matches(_ e: WordEntry) -> Bool {
        filter.isEmpty || e.key.contains(Glossary.key(filter))
    }

    private func add() {
        for part in draft.split(separator: ",") {
            let w = part.trimmingCharacters(in: .whitespaces)
            let kind = w.first?.isUppercase == true ? "name" : "term"
            for word in w.split(separator: " ") { model.engine.words.add(word: String(word), kind: kind) }
        }
        draft = ""
        reload()
    }

    private func reload() {
        entries = model.engine.words.active
    }
}

struct VoicesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var people: [VoiceBook.Person] = []
    @AppStorage("selfName") private var selfName = ""

    var body: some View {
        Form {
            Section {
                TextField("Как вас зовут", text: Binding(get: { selfName }, set: { selfName = $0; model.setSelfName($0) }),
                          prompt: Text("Олег"))
            } footer: {
                Text("Голос с этим именем - это вы: ваши обещания отделяются от чужих, а в списке людей вас нет.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                if people.isEmpty {
                    Text("Пока никого. Назовите голос в любой записи - и в следующих он подпишется сам.")
                        .foregroundStyle(.secondary)
                }
                ForEach(people) { p in
                    HStack {
                        Text(People.isSelf(p.name, selfName: model.engine.me.value) ? "Вы" : Theme.phone(p.name))
                        Text("\(p.count) \(plural(p.count, "отпечаток", "отпечатка", "отпечатков"))").foregroundStyle(.secondary)
                        Spacer()
                        Button("Забыть") {
                            model.engine.voices.forget(p.name)
                            people = model.engine.voices.all
                        }
                    }
                }
            } footer: {
                Text("Отпечаток голоса - набор чисел, по которому голос узнаётся; сам звук не хранится. Всё остаётся на этом Маке.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { people = model.engine.voices.all }
    }
}

struct AssistantSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("assistant") private var on = false
    @AppStorage("llm") private var llm = HelperModel.defaultLLM
    @AppStorage("summary") private var summary = false
    @AppStorage("meetingPrep") private var prep = false
    @AppStorage("weekly") private var weekly = false

    var body: some View {
        Form {
            if HelperModel.light {
                Section {
                    Text(HelperModel.lightNote).foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("Помощник включён", isOn: Binding(get: { on }, set: { on = $0; model.helper.setOn($0) }))
                    .disabled(!Worker.appleSilicon || HelperModel.light)
                Picker("Модель", selection: $llm) {
                    Text(HelperModel.accurate.contains("27B") ? "Точнее: 16 ГБ" : "Точнее: 8.3 ГБ").tag(HelperModel.accurate)
                    Text("Быстрее: 5.1 ГБ").tag(HelperModel.fast)
                    if ![HelperModel.accurate, HelperModel.fast].contains(llm) {
                        Text(llm).tag(llm)
                    }
                }
                .disabled(!on)
                .onChange(of: llm) { Task { await model.helper.prepare() } }
                if let d = model.helper.downloading {
                    LabeledContent("Скачиваю модель", value: d).foregroundStyle(.secondary)
                }
                Toggle("Выжимка сразу после расшифровки", isOn: $summary)
                    .disabled(!on)
                Toggle("Подсказка перед встречей из Календаря", isOn: Binding(get: { prep }, set: { v in
                    prep = v
                    if v { Task { if !(await MeetingWatch.requestAccess()) { prep = false } } }
                }))
                .disabled(!on)
                Toggle("Итоги недели по понедельникам", isOn: Binding(get: { weekly }, set: { v in
                    weekly = v
                    if v { Notify.request() }
                }))
                .disabled(!on)
            } footer: {
                Text(Worker.appleSilicon
                    ? "Отвечает на вопросы по всем разговорам, выписывает обещания и пишет выжимку. "
                        + "При включении скачается модель (размер выше) и модель поиска 0.5 ГБ; пока помощник работает, он занимает "
                        + "память, после 10 минут простоя отдаёт её. Всё считается на этом Маке."
                    : "Работает только на Маке с Apple Silicon.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Что приложение занимает и в каком оно состоянии: версия, память, диск, сколько расшифровано.
struct StatusSettings: View {
    @Environment(AppModel.self) private var model
    @State private var appMem: UInt64 = 0
    @State private var workerMem: UInt64?
    @State private var disk: [(String, UInt64)] = []
    @State private var dataSize: UInt64?

    var body: some View {
        let done = model.records.filter { $0.status == .done }
        let hours = done.reduce(0) { $0 + ($1.duration ?? 0) }
        Form {
            Section {
                LabeledContent("Версия", value: "\(TalkAPI.version) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"))")
                LabeledContent("Записей", value: "\(model.records.count), расшифровано \(spoken(hours))")
                LabeledContent("Людей", value: "\(model.people.count)")
                LabeledContent("Распознавание", value: model.ready ? "готово" : "не установлено")
            }
            Section("Память") {
                LabeledContent("Приложение", value: Usage.text(appMem))
                LabeledContent("Модели помощника") {
                    HStack {
                        Text(workerMem.map(Usage.text) ?? "не загружены").foregroundStyle(.secondary)
                        if workerMem != nil {
                            Button("Выгрузить") { Task { await model.helper.assistant.unload(); workerMem = nil } }
                        }
                    }
                }
                Text("Помощник держит модели в памяти, пока им пользуются, и сам выгружает их после 10 минут простоя.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Место на диске") {
                if disk.isEmpty {
                    HStack { ProgressView().controlSize(.small); Text("Считаю...").foregroundStyle(.secondary) }
                }
                ForEach(disk, id: \.0) { name, size in
                    LabeledContent(name, value: Usage.text(size))
                }
                if let dataSize { LabeledContent("Записи, индекс, голоса", value: Usage.text(dataSize)) }
                HStack {
                    Button("Открыть папку данных") { NSWorkspace.shared.open(Paths.data) }
                    Button("Открыть журнал") {
                        if FileManager.default.fileExists(atPath: Log.file.path) {
                            NSWorkspace.shared.activateFileViewerSelecting([Log.file])
                        } else {
                            model.alert = "Журнал пуст: ошибок не было"
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            let found = await Task.detached(priority: .utility) {
                Usage.modelDirs.map { ($0.0, Usage.size($0.1)) }.filter { $0.1 > 0 }
            }.value
            disk = found
            dataSize = await Task.detached(priority: .utility) {
                Usage.size(Paths.data) - Usage.size(Paths.environment)
            }.value
        }
        .task {
            while !Task.isCancelled {
                appMem = Usage.appMemory
                if let pid = await model.helper.assistant.workerPID() { workerMem = Usage.memory(pid) } else { workerMem = nil }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
