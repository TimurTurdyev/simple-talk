import AppKit
import Foundation
import Observation
import TalkAPI
import TalkCore
import TalkEngine
import TalkRecorder

/// Состояние приложения для окон и строки меню. Движок и запись живут в процессе, сокет - для внешних клиентов.
@MainActor @Observable
final class AppModel {
    let engine: Engine
    private let server: APIServer
    /// Части приложения: запись созвона, помощник, источники записей. Здесь - записи, выбор и общие ошибки.
    @ObservationIgnored private(set) var call: CallModel!
    @ObservationIgnored private(set) var helper: HelperModel!
    @ObservationIgnored private(set) var sources: SourcesModel!
    @ObservationIgnored private(set) var phoneCall: PhoneCallPanel!

    /// Карточки всех записей: текста разговоров в них нет, он читается, когда запись открывают.
    private(set) var records: [RecordCard] = []
    /// Темы без удалённых, вместе с архивными.
    private(set) var topics: [Topic] = []
    private(set) var trash: [RecordCard] = []
    /// Люди и речь за месяц считаются по всем записям, поэтому один раз на reload, а не при каждой отрисовке.
    private(set) var people: [Person] = []
    /// Пары имён, про которые сказали "это разные люди".
    private(set) var apart = Set(UserDefaults.standard.stringArray(forKey: "apartPeople") ?? [])
    @ObservationIgnored private var byID: [String: RecordCard] = [:]
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    private(set) var monthSpeech: (stats: SpeechStats, hours: Double)?
    private(set) var progress: (id: String, progress: JobProgress)?
    var quickOpen = false
    private(set) var todos: [Todo] = [] {
        didSet { reminders.update(todos) }
    }
    @ObservationIgnored private let reminders = TaskReminders()
    /// Начало сегодняшнего дня: в полночь меняется, и сроки "сегодня" и "просрочено" пересчитываются.
    private(set) var today = Calendar.current.startOfDay(for: Date())
    private(set) var vaultStatus: String?
    @ObservationIgnored private var vaultTask: Task<Void, Never>?
    private(set) var serverError: String?
    private(set) var ready: Bool
    private(set) var missingTools: [String]
    private(set) var installing = false
    private(set) var installLog: [String] = []
    private(set) var installProgress = InstallProgress()
    var alert: String?
    var selection: String? = Nav.overview {
        didSet {
            if let s = selection, unseen.remove(s) != nil { UserDefaults.standard.set(Array(unseen), forKey: "unseen") }
            if oldValue != selection { back = oldValue }
        }
    }
    /// Откуда пришли: "Готово" в задаче возвращает туда, а не всегда в список задач.
    private(set) var back: String?
    /// Записи с телефона, которые ещё не открывали: метка "новая" в списке.
    private(set) var unseen: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "unseen") ?? [])
    @ObservationIgnored private var known: Set<String>?
    /// Куда перемотать плеер, когда откроется запись: ссылка из ответа или обещания.
    var pendingSeek: (id: String, at: Double)?
    /// Запрос поиска в боковой панели: найденные слова подсвечены в открытой записи.
    var query = ""
    /// Поиск нашёл записи только после исправления опечатки: так и пишем над списком.
    private(set) var searchFixed: String?
    /// Открыть страницу обещаний сразу на разборе предложений (кнопка "Разобрать" на обзоре).
    var reviewPromises = false
    @ObservationIgnored private var meetings: MeetingWatch?
    @ObservationIgnored private(set) var notesPanel: NotesPanel?

    init() throws {
        engine = try Engine()
        let recorder = CallRecorder(engine: engine, models: { AppModel.defaultSettings().models })
        // Без помощника "Спросить" ищет по смыслу и показывает места в записях, ответ своими словами - только с ним.
        let assistant = Assistant(engine: engine, searchOnly: { HelperModel.light || !UserDefaults.standard.bool(forKey: "assistant") },
                                  autoSummary: { UserDefaults.standard.bool(forKey: "summary") }) { HelperModel.model() }
        let api = API(engine: engine, recorder: RecorderBridge(recorder: recorder), assistant: assistant)
        server = APIServer(handler: api.handle)
        engine.me.value = UserDefaults.standard.string(forKey: "selfName") ?? ""
        Self.moveWordsToDictionary(engine.words)
        engine.attendees.value = { MeetingWatch.attendees(near: $0) }
        engine.transcriber.worker.refresh()
        ready = engine.transcriber.ready
        missingTools = engine.transcriber.missingTools
        call = CallModel(app: self, recorder: recorder)
        helper = HelperModel(app: self, assistant: assistant)
        sources = SourcesModel(app: self, watcher: FolderWatcher(engine: engine) { AppModel.defaultSettings() },
                               chatWatcher: ChatWatcher(engine: engine) { AppModel.defaultSettings() },
                               phone: PhoneInbox(engine: engine, assistant: assistant) { AppModel.defaultSettings() })
        phoneCall = PhoneCallPanel(model: self)
        reload()
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.today = Calendar.current.startOfDay(for: Date())
            }
        }
    }

    /// Запуск: очередь, восстановление оборванных записей созвона, сокет API, подписка на события.
    func start() async {
        Task.detached(priority: .utility) { [engine, weak self] in
            // Отпечатки прежней модели с новыми несравнимы: один раз пересчитываем все записи.
            if UserDefaults.standard.string(forKey: "voiceModel") != "eres2net" {
                await engine.reprintAll()
                UserDefaults.standard.set("eres2net", forKey: "voiceModel")
            } else {
                engine.refreshGuesses()
            }
            engine.fillWords()
            if engine.fillTopicPeople() { await self?.reload() }
        }
        let events = engine.bus.subscribe()
        Task { [weak self] in
            for await e in events {
                self?.handle(e)
            }
        }
        do {
            try server.start()
        } catch {
            serverError = error.localizedDescription
        }
        await call.start()
        await sources.start()
        await helper.start()
        syncVault(after: .zero)
        notesPanel = NotesPanel(model: self)
        meetings = MeetingWatch(model: self)
        meetings?.start()
        do {
            try await engine.queue.start()
        } catch {
            fail(error)
        }
        await engine.purgeTrash()
        reload()
    }

    func shutdown() async {
        await helper.assistant.shutdown()
        await sources.shutdown()
        await call.shutdown()
        await engine.queue.stop()
        server.stop()
    }

    private func handle(_ e: Event) {
        switch e.kind {
        case .record, .deleted:
            if let id = e.id { refresh(id) }
            reloadSoon()
            if e.kind == .deleted, let id = e.id {
                if selection == id { selection = Nav.overview }
                Task { await helper.assistant.forget(id) }
            }
            if e.kind == .record, e.status == .done, let id = e.id {
                Task { await helper.assistant.enqueue(id) }
            }
        case .progress:
            if let id = e.id, let p = e.progress { progress = (id, p) }
        case .phone:
            if let s = e.phone { sources.handle(s) }
        case .recorder:
            if let s = e.recorder { call.handle(s) }
        case .call:
            if let c = e.call { phoneCall.handle(c) }
        case .todos:
            reloadSoon()
        case .chats:
            sources.reloadChats()
        case .detected:
            // На Маке созвоны замечает само приложение (CallModel).
            break
        }
    }

    /// Карточка одной записи - сразу, без ожидания общего пересчёта: правка видна в тот же кадр.
    private func refresh(_ id: String) {
        let card = engine.store.card(id)
        byID[id] = card
        if let i = records.firstIndex(where: { $0.id == id }) {
            if let card, card.recorded == records[i].recorded { records[i] = card } else if card == nil { records.remove(at: i) }
        }
    }

    /// События записей идут пачками (переименование голоса правит десятки записей): пересчёт один на пачку.
    private func reloadSoon() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            reload()
            syncVault()
        }
    }

    func reload() {
        // Голоса заметок - не разговоры: в списках их нет, открыть можно из заметки. Голос удалённой заметки - обычная запись.
        let all = engine.store.cards()
        let gone = Set(engine.todos.all.filter(\.deleted).map(\.id))
        records = all.filter { $0.task.map(gone.contains) ?? true }
        trash = engine.store.trash()
        markNew()
        byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        people = People.build(records, contacts: engine.contacts.all, selfName: engine.me.value)
        monthSpeech = speech(days: 30)
        todos = engine.todos.live
        topics = engine.topics.all.filter { !$0.deleted }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        if let p = engine.queue.progress {
            progress = p
        } else {
            progress = nil
        }
    }

    /// Новые записи из папки приёма с телефона получают метку, пока их не откроют. При запуске метим только новое.
    private func markNew() {
        let ids = Set(records.map(\.id))
        defer { known = ids }
        guard let known else { return }
        let inbox = sources.phone.inbox.standardizedFileURL.path
        let fresh = records.filter { !known.contains($0.id) && $0.files.first?.hasPrefix(inbox) == true }.map(\.id)
        guard !fresh.isEmpty else { return }
        unseen.formUnion(fresh)
        UserDefaults.standard.set(Array(unseen), forKey: "unseen")
    }

    /// Название для показа. Своё название записи - как есть; иначе по смыслу: названные собеседники или контакт,
    /// номер группами, "Диктофон", "Созвон · Телемост" - без даты и имени файла, дата и так в заголовке дня.
    func title(_ r: RecordCard) -> String {
        let meta = r.meta ?? r.files.first.flatMap { Meta(path: $0) }
        // Своя запись без названия - ровно "Созвон 20.10.2026 16:33" или с приложением в скобках.
        let own = r.settings.stereo && r.title.wholeMatch(of: /Созвон \d\d\.\d\d\.\d{4} \d\d:\d\d( \(.+\))?/) != nil
        // Имя файла заменяем только у звонков и диктофона телефона: у обычного файла его имя и есть название.
        let generic = own || r.title == "Диктофон"
            || (meta != nil && (r.title == Call(files: r.files, meta: r.meta).title || r.title == Call(files: r.files, meta: meta).title))
        guard generic else { return r.title }
        let who = People.participants(r, contacts: engine.contacts.all, selfName: engine.me.value)
        if !who.isEmpty { return who.map(Theme.phone).joined(separator: ", ") }
        if own {
            let app = r.title.firstMatch(of: /\((.+)\)$/).map { String($0.1) }
            return app.map { "Созвон · \($0)" } ?? "Созвон"
        }
        if let m = meta {
            if m.isCall { return m.number.isEmpty ? r.title : Theme.phone(m.number) }
            return "Диктофон"
        }
        return r.title
    }

    /// О чём запись, если названия нет: строка выжимки или первая фраза в несколько слов. Отличает "Диктофон" от "Диктофона".
    func snippet(_ r: RecordCard) -> String? {
        let t = title(r)
        guard t == "Диктофон" || t == "Созвон" || t.hasPrefix("Созвон · ") else { return nil }
        // Первая фраза - сказанное на самом деле; выжимка - только если фраз нет.
        if let phrase = r.firstPhrase { return phrase }
        let summary = r.summary
        guard !summary.isEmpty, summary != Assistant.noSpeech else { return nil }
        return summary.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#-* ")) }
            .first { $0.split(separator: " ").count >= 3 }
    }

    /// Что это за запись - для иконки в списке.
    enum Kind {
        case incoming, outgoing, call, meeting, dictaphone, chat, file

        var icon: String {
            switch self {
            case .incoming: "phone.arrow.down.left"
            case .outgoing: "phone.arrow.up.right"
            case .call: "phone"
            case .meeting: "person.2.wave.2"
            case .dictaphone: "mic"
            case .chat: "paperplane"
            case .file: "waveform"
            }
        }

        var help: String {
            switch self {
            case .incoming: "Входящий звонок"
            case .outgoing: "Исходящий звонок"
            case .call: "Звонок"
            case .meeting: "Запись созвона"
            case .dictaphone: "Диктофон"
            case .chat: "Голосовое из Telegram"
            case .file: "Файл"
            }
        }
    }

    func kind(_ r: RecordCard) -> Kind {
        if r.chat != nil { return .chat }
        if r.settings.stereo { return .meeting }
        if let m = r.meta ?? r.files.first.flatMap({ Meta(path: $0) }) {
            return !m.isCall ? .dictaphone : m.direction == "in" ? .incoming : m.direction == "out" ? .outgoing : .call
        }
        if r.files.first.flatMap({ VoiceMemo.date(path: $0) }) != nil { return .dictaphone }
        return .file
    }

    /// Программы ставят в Терминале, пока открыто окно первого запуска: оно проверяет их само.
    func recheckTools() {
        let now = engine.transcriber.missingTools
        if now != missingTools { missingTools = now }
    }

    /// Повторить все записи, которые не расшифровались.
    func retryFailed() {
        for r in records where r.status == .failed { retry(r.id) }
    }

    /// Счётчик у раздела "Задачи": что просрочено или на сегодня среди принятых дел и своих задач.
    var dueCount: Int {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
        return records.reduce(0) { n, r in
            n + (r.promises ?? []).filter { $0.open && !$0.suggested && ($0.dueDate(said: r.recorded) ?? .distantFuture) < end }.count
        } + todos.filter { !$0.done && ($0.dueDate ?? .distantFuture) < end }.count
    }

    /// Предложения помощника, по которым пользователь ещё не решил; сомнительные не в счёт.
    var suggestedCount: Int {
        records.reduce(0) { $0 + ($1.promises ?? []).filter { $0.suggested && $0.shown }.count }
    }

    /// Голос или "кто" обещания - это вы: "я" или голос, названный вашим именем.
    func isMe(_ label: String, in r: RecordCard) -> Bool {
        People.isSelf(r.names[label] ?? label, selfName: engine.me.value)
    }

    /// Кто в обещании, как его узнает человек: "Я", имя голоса, а безымянный "собеседник" записи с одним
    /// другим участником - этот участник (контакт звонка). Голос "голос N" не угадываем: им может быть и сам пользователь.
    func who(_ label: String, in r: RecordCard) -> String {
        if isMe(label, in: r) { return "Я" }
        let named = Voices.speaker(label, r.names)
        guard named == stereoSpeakers[1] else { return Theme.speaker(named) }
        let others = People.participants(r, contacts: engine.contacts.all, selfName: engine.me.value)
        guard others.count == 1, let other = others.first else { return Theme.speaker(named) }
        return other.hasPrefix("+") ? Theme.phone(other) : other
    }

    // byID не наблюдается, поэтому оба чтения трогают records: экран, показавший запись, перерисуется после её правки.
    func record(_ id: String?) -> RecordCard? {
        _ = records
        guard let id else { return nil }
        return byID[id]
    }

    /// Запись с текстом разговора: из памяти, если её недавно открывали, иначе с диска.
    func full(_ id: String?) -> Record? {
        _ = records
        guard let id, byID[id] != nil else { return nil }
        return try? engine.store.get(id)
    }

    /// Записи под поиск: слова в тексте, выжимке и пометках - по каталогу; название - как его видно в списке,
    /// с именами из контактов. nil - запроса нет.
    func search(_ query: String) -> Set<String>? {
        let q = query.trimmingCharacters(in: .whitespaces)
        searchFixed = nil
        guard !q.isEmpty else { return nil }
        let (found, fixed) = engine.store.searchFixing(q)
        var ids = found
        searchFixed = fixed
        for r in records where !ids.contains(r.id) && title(r).range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            ids.insert(r.id)
        }
        return ids
    }

    /// Свои задачи под поиск: слова в заголовке, тексте и пунктах по тем же основам, что у поиска записей,
    /// и задачи, чей наговоренный голос нашёлся среди записей voices.
    func searchTasks(_ query: String, voices: Set<String>) -> [Todo] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let spoken = Set(voices.compactMap { byID[$0]?.task })
        return todos.filter { t in
            spoken.contains(t.id) || !Stemmer.hits(q, in: ([t.title, t.body] + t.items.filter { !$0.deleted }.map(\.text)).joined(separator: "\n")).isEmpty
        }
    }

    // MARK: настройки по умолчанию

    var defaults: Settings { Self.defaultSettings() }

    /// Настройки расшифровки из окна настроек; читаются и из очереди, поэтому без привязки к главному потоку.
    nonisolated static func defaultSettings() -> Settings {
        let d = UserDefaults.standard
        let models = (d.string(forKey: "models") ?? Settings.defaultModels).split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let llm = HelperModel.model()
        return Settings(models: models.isEmpty ? [Settings.defaultModel, Settings.plainModel] : models, diarize: Worker.appleSilicon,
                        llm: Worker.appleSilicon ? llm : "", summary: Worker.appleSilicon && !llm.isEmpty && d.bool(forKey: "summary"))
    }

    /// Список "Имена и термины" из настроек переезжает в словарь: подсказки теперь берутся оттуда.
    private static func moveWordsToDictionary(_ book: WordBook) {
        let d = UserDefaults.standard
        guard let list = d.string(forKey: "words") else { return }
        for w in list.split(separator: ",") {
            let w = w.trimmingCharacters(in: .whitespaces)
            let kind = w.first?.isUppercase == true ? "name" : "term"
            for part in w.split(separator: " ") { book.add(word: String(part), kind: kind) }
        }
        d.removeObject(forKey: "words")
    }

    // MARK: люди и итоги

    func person(_ name: String) -> Person? {
        people.first { $0.name == name }
    }

    func setSelfName(_ name: String) {
        UserDefaults.standard.set(name, forKey: "selfName")
        engine.me.value = name
        reload()
    }

    /// Назвать номер: звонки с него соберутся к этому человеку.
    func nameNumber(_ number: String, _ name: String) {
        engine.nameNumber(number, name)
        reload()
    }

    var twins: [(String, String)] { People.twins(people, apart: apart) }

    func keepApart(_ a: String, _ b: String) {
        apart.insert(People.pair(a, b))
        UserDefaults.standard.set(apart.sorted(), forKey: "apartPeople")
    }

    /// Новое имя человека везде; имя, которое уже есть, соединяет двоих.
    func renamePerson(_ old: String, to new: String) {
        act { try engine.renamePerson(old, to: new) }
        reload()
        selection = Nav.person(new.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func open(_ id: String, at: Double) {
        pendingSeek = (id, at)
        selection = id
    }

    func setPromise(_ id: String, promise: String, done: Bool) {
        act { try engine.setPromise(id, promise: promise, done: done) }
    }

    func setPromiseState(_ id: String, promise: String, state: String) {
        act { try engine.setPromise(id, promise: promise, state: state) }
    }

    /// Срок, поставленный руками; nil - без срока.
    func setPromiseDue(_ id: String, promise: String, due: Date?) {
        act { try engine.setPromise(id, promise: promise, due: due.map(Promise.dayFormat.string) ?? "") }
    }

    func setPromiseText(_ id: String, promise: String, what: String) {
        let w = what.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return }
        act { try engine.setPromise(id, promise: promise, what: w) }
    }

    // MARK: действия

    func add(_ urls: [URL]) {
        Task {
            do {
                let recs = try await engine.add(urls.map(\.path), settings: defaults)
                if let first = recs.first { selection = first.id }
                if recs.isEmpty { alert = "Среди файлов нет записей" }
            } catch {
                fail(error)
            }
        }
    }

    func openFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Записи разговоров или папки с ними"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func retry(_ id: String) {
        Task { await act { try await engine.queue.add(id) } }
    }

    func cancel(_ id: String) {
        Task { await act { try await engine.queue.cancel(id) } }
    }

    func delete(_ id: String) {
        Task { await act { try await engine.delete(id) } }
    }

    /// В корзину на Маке и на телефоне; насовсем - через 30 дней или кнопкой в корзине.
    func trashRecord(_ id: String) {
        if selection == id { selection = Nav.overview }
        Task { await act { try await engine.trash(id) } }
    }

    func restore(_ id: String) {
        act { try engine.restore(id) }
    }

    func purge(_ id: String) {
        Task { await engine.purge(id) }
    }

    /// Убрать только с Мака: на телефоне остаётся, а Мак её больше не принимает.
    func forgetHere(_ id: String) {
        Task { await act { try await engine.forgetHere(id) } }
    }

    func rename(_ id: String, voice: String, to name: String) {
        act { try engine.rename(id, voice: voice, to: name) }
    }

    /// "Не он" на догадку по голосу.
    func rejectGuess(_ id: String, voice: String) {
        act { try engine.rejectGuess(id, voice: voice) }
    }

    func swapNames(_ id: String, _ a: String, _ b: String) {
        act { try engine.swapNames(id, a, b) }
    }

    /// Записи, где сказали "имена верные": подсказка о перепутанных голосах там больше не показывается.
    private(set) var namesChecked = Set(UserDefaults.standard.stringArray(forKey: "namesChecked") ?? [])

    func checkNames(_ id: String) {
        namesChecked.insert(id)
        UserDefaults.standard.set(namesChecked.sorted(), forKey: "namesChecked")
    }

    /// Последнее "Да" на догадку: полминуты его можно отменить, если нажали не туда.
    private(set) var confirmed: (record: String, label: String, name: String)?

    func confirmGuess(_ id: String, voice: String, name: String) {
        rename(id, voice: voice, to: name)
        confirmed = (id, voice, name)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if self?.confirmed?.record == id && self?.confirmed?.label == voice { self?.confirmed = nil }
        }
    }

    /// Голос снова без имени, отпечаток уходит из книги; догадка возвращается, и можно ответить "Не он".
    func undoConfirm() {
        guard let c = confirmed else { return }
        confirmed = nil
        rename(c.record, voice: c.label, to: "")
    }

    /// Записи, где голоса ждут подтверждения: свежие сверху.
    var guessed: [RecordCard] {
        records.filter { !($0.guesses ?? [:]).isEmpty }
    }

    func retitle(_ id: String, _ title: String) {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        act { try engine.update(id) { $0.title = t } }
    }

    func edit(_ id: String, reply: Reply, text: String, speaker: String?) {
        act { try engine.edit(id, from: reply.first, to: reply.last, text: text == reply.text ? nil : text, speaker: speaker) }
    }

    func relocate(_ id: String, to urls: [URL]) {
        act { try engine.store.relocate(id, to: urls.map(\.path)) }
        reload()
    }

    func install() {
        guard !installing else { return }
        installing = true
        installLog = []
        installProgress = InstallProgress()
        Task {
            defer {
                installing = false
                ready = engine.transcriber.ready
                missingTools = engine.transcriber.missingTools
            }
            do {
                try await engine.transcriber.install { line in
                    Task { @MainActor in
                        self.installLog.append(line)
                        if self.installLog.count > 200 { self.installLog.removeFirst() }
                        self.installProgress.feed(line)
                    }
                }
                await engine.queue.poke()
            } catch {
                fail(error)
            }
        }
    }

    // MARK: выгрузка в Obsidian

    static var vaultFolder: URL? {
        UserDefaults.standard.string(forKey: "vaultPath").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func setVault(_ url: URL?) {
        UserDefaults.standard.set(url?.path, forKey: "vaultPath")
        vaultStatus = nil
        syncVault(after: .zero)
    }

    /// Сводит папку заметок к записям; частые изменения подряд склеиваются в одну выгрузку.
    func syncVault(after delay: Duration = .seconds(3)) {
        guard let folder = Self.vaultFolder else { return }
        vaultTask?.cancel()
        let records = records, people = people, todos = todos, me = engine.me.value, store = engine.store
        vaultTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) {
                Result { try Vault(folder: folder).sync(cards: records, stamp: store.stamp, load: { try? store.get($0) },
                                                        people: people, todos: todos, selfName: me) }
            }.value
            switch result {
            case .success(let r):
                vaultStatus = "Выгружено \(Theme.when(Date()))" + (r.written + r.removed > 0 ? ": обновлено \(r.written), убрано \(r.removed)" : "")
            case .failure(let e):
                Log.error("выгрузка в заметки", e)
                vaultStatus = "Не удалось выгрузить: \(e.localizedDescription)"
            }
        }
    }

    // MARK: речь

    /// Как вы говорите в записи: по исходным меткам голосов, "я" - это вы, как и голос с вашим именем.
    func speech(_ r: RecordCard) -> SpeechStats? {
        let me = engine.me.value
        return r.talk.map(\.speaker).first { People.isSelf(r.names[$0] ?? $0, selfName: me) }.flatMap { r.speech[$0] }
    }

    /// Сумма по записям за последние days дней.
    private func speech(days: Double) -> (stats: SpeechStats, hours: Double)? {
        let from = Date().addingTimeInterval(-days * 86400)
        let parts = records.filter { $0.done && $0.recorded >= from }.compactMap { r in speech(r).map { (r, $0) } }
        guard let first = parts.first else { return nil }
        let sum = parts.dropFirst().reduce(first.1) { $0 + $1.1 }
        return (sum, parts.reduce(0) { $0 + ($1.0.duration ?? 0) } / 3600)
    }

    // MARK: задачи

    /// due - срок словами, как в поле ввода: "до пятницы", "25 октября"; непонятый уходит в текст задачи.
    /// Своя задача из строки ввода; день срока уже разобран. Возвращает id, чтобы сразу открыть.
    @discardableResult
    func addTodo(_ text: String, day: Date? = nil, person: Person? = nil, record: String? = nil, at: Double? = nil) -> String {
        var t = Todo(title: text.trimmingCharacters(in: .whitespaces), dueOn: day.map(Todo.day.string), record: record, at: at)
        t.person = person.map { Todo.Person(name: $0.name, numbers: $0.numbers) }
        engine.todos.add(t)
        todos = engine.todos.live
        return t.id
    }

    /// Через todos, за которыми следит интерфейс: иначе срок и человек в открытой задаче не перерисовываются.
    func todo(_ id: String) -> Todo? { todos.first { $0.id == id } ?? engine.todos.get(id) }

    /// Пустая задача-заметка, сразу открытая в редакторе.
    func newTask(topic: String? = nil, person: Person? = nil) {
        var t = Todo(title: "")
        t.topic = topic
        t.person = person.map { Todo.Person(name: $0.name, numbers: $0.numbers) }
        engine.todos.create(t)
        todos = engine.todos.live
        selection = Nav.task(t.id)
    }

    func editTodo(_ id: String, _ fields: [Todo.Field], _ change: (inout Todo) -> Void) {
        engine.todos.edit(id, fields, change)
        todos = engine.todos.live
    }

    /// Наговоренная на телефоне запись заметки.
    func voice(for task: String) -> RecordCard? {
        byID.values.filter { $0.task == task }.max { $0.recorded < $1.recorded }
    }

    func setTodo(_ id: String, done: Bool) {
        engine.todos.edit(id, [.done]) { $0.done = done }
        todos = engine.todos.live
    }

    func removeTodo(_ id: String) {
        engine.todos.remove(id)
        reload()
    }

    // MARK: пометки

    func removeMark(_ id: String, at: Double) {
        act { try engine.removeMark(id, at: at) }
    }

    func signMark(_ id: String, at: Double, _ text: String) {
        act { try engine.signMark(id, at: at, text: text) }
    }

    func addNote(_ id: String, _ text: String, at: Double?) {
        act { try engine.addNote(id, text: text, at: at) }
    }

    func editNote(_ id: String, note: String, _ text: String) {
        act { try engine.editNote(id, note: note, text: text) }
    }

    func moveNote(_ id: String, note: String, at: Double?) {
        act { try engine.moveNote(id, note: note, at: at) }
    }

    func addPromise(_ id: String, who: String, what: String, due: String, at: Double) {
        act { try engine.addPromise(id, who: who, what: what, due: due, at: at) }
    }

    func setPeople(_ id: String, add: [String] = [], remove: [String] = []) {
        act { try engine.setPeople(id, add: add, remove: remove) }
    }

    // MARK: темы

    func topic(_ id: String?) -> Topic? {
        id.flatMap { id in topics.first { $0.id == id } }
    }

    func suggestedTopic(_ card: RecordCard) -> Topic? {
        _ = topics
        return engine.suggestedTopic(card)
    }

    func setTopic(_ id: String, _ topic: String?) {
        let was = record(id)?.topic
        act { try engine.setTopic(id, topic: topic) }
        if topic != nil && topic != was { Task { await helper.assistant.topicChanged(id) } }
    }

    /// Подсказку "похоже, сделано" подтвердили или отклонили.
    func answerDoneHint(_ record: String, _ promise: String, done: Bool) {
        if done { return setPromise(record, promise: promise, done: true) }
        act {
            try engine.update(record) { rec in
                guard let i = rec.promises?.firstIndex(where: { $0.id == promise }) else { return }
                rec.promises?[i].doneHint?.dismissed = true
            }
        }
    }

    func newTopic(_ name: String, for id: String?) {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        act { try engine.newTopic(name, for: id) }
        reload()
        if let id { Task { await helper.assistant.topicChanged(id) } }
    }

    /// Имя, архив или удаление: правка темы целиком, позднее время побеждает и на телефоне.
    func editTopic(_ id: String, _ change: (inout Topic) -> Void) {
        guard var t = engine.topics.get(id) else { return }
        change(&t)
        t.updated_ms = max(Engine.ms(Date()), t.updated_ms + 1)
        act { try engine.putTopic(t) }
        reload()
    }

    func mergeTopic(_ from: String, into: String) {
        act { try engine.mergeTopic(from, into: into) }
        if selection == Nav.topic(from) { selection = Nav.topic(into) }
        reload()
    }

    // MARK: команда для терминала

    /// Ставит ссылку ~/.local/bin/simple-talk на команду внутри приложения.
    func installCLI() {
        let src = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/simple-talk")
        guard FileManager.default.isExecutableFile(atPath: src.path) else {
            alert = "Команда есть только в собранном приложении (scripts/build-app.sh)"
            return
        }
        let bin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
        let link = bin.appendingPathComponent("simple-talk")
        do {
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: src)
            let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
            alert = "Команда установлена: \(link.path)" + (path.contains(bin.path) ? "" :
                "\n\nПапки нет в PATH, добавьте в ~/.zshrc:\nexport PATH=\"$HOME/.local/bin:$PATH\"")
        } catch {
            fail(error)
        }
    }

    func act(_ body: () throws -> Void) {
        do { try body() } catch { fail(error) }
    }

    func act(_ body: () async throws -> Void) async {
        do { try await body() } catch { fail(error) }
    }

    /// Ошибка - в журнал и алертом; отмена - молча: это ушедший экран или остановленная задача, а не сбой.
    func fail(_ error: Error, _ area: String = "приложение") {
        if error is CancellationError { return }
        Log.error(area, error)
        alert = error.localizedDescription
    }
}
