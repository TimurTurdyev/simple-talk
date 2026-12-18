import Foundation
import Observation
import TalkCore
import TalkEngine

/// Помощник в окне: вопросы по разговорам, выжимки, памятки о людях, итог недели, дописанные пометки.
@MainActor @Observable
final class HelperModel {
    @ObservationIgnored unowned let app: AppModel
    let assistant: Assistant
    private(set) var answers: [Assistant.Answer] = []
    private(set) var asking: String?
    private(set) var summarizing: Set<String> = []
    private(set) var enhancing: Set<String> = []
    private(set) var finding: Set<String> = []
    /// Найденные по теме места, по записям.
    private(set) var found: [String: [Found]] = [:]
    private(set) var briefs: [String: Assistant.Note] = [:]
    private(set) var briefing: Set<String> = []
    private(set) var week: Assistant.Note?
    private(set) var weekBusy = false
    /// Модель помощника качается: "512 из 8300 МБ, 3.1 МБ/с" для настроек.
    private(set) var downloading: String?

    init(app: AppModel, assistant: Assistant) {
        self.app = app
        self.assistant = assistant
    }

    func start() async {
        if on { Task { await prepare() } }
        await assistant.catchUp()
        week = await assistant.lastWeek()
    }

    /// "Точнее": большая модель только от 32 ГБ (пик 17 ГБ рядом с распознаванием), иначе 14B.
    nonisolated static var accurate: String {
        ProcessInfo.processInfo.physicalMemory >= 30 << 30 ? "mlx-community/Qwen3.6-27B-4bit" : "mlx-community/Qwen3-14B-4bit"
    }
    /// "Быстрее": лёгкая модель частями покрывает как 14B, ошибается реже и вдвое быстрее при 5 ГБ.
    nonisolated static let fast = "mlx-community/gemma-4-e4b-it-4bit"
    /// На 16 ГБ по умолчанию лёгкая: 14B рядом с распознаванием там впритык.
    nonisolated static var defaultLLM: String { ProcessInfo.processInfo.physicalMemory < 20 << 30 ? fast : accurate }

    /// Памяти мало, чтобы модель текста жила рядом с распознаванием: остаются поиск по смыслу, люди и телефон.
    /// Проверить на большом Маке: defaults write com.timurturdyev.SimpleTalk light -bool YES.
    nonisolated static var light: Bool {
        Worker.appleSilicon && (ProcessInfo.processInfo.physicalMemory < 12 << 30 || UserDefaults.standard.bool(forKey: "light"))
    }

    nonisolated static let lightNote = "На этом Маке мало памяти для модели текста: выжимки, задачи и памятки не пишутся. Распознавание, поиск, люди и телефон работают."

    /// Ответная модель, если помощник включён; пусто - выключен.
    nonisolated static func model() -> String {
        let d = UserDefaults.standard
        guard Worker.appleSilicon, !light, d.bool(forKey: "assistant") else { return "" }
        let m = (d.string(forKey: "llm") ?? "").trimmingCharacters(in: .whitespaces)
        return m.isEmpty ? defaultLLM : m
    }

    var on: Bool { !Self.model().isEmpty }

    func setOn(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "assistant")
        if on {
            Task {
                await prepare()
                await assistant.catchUp()
            }
        }
    }

    /// Модель помощника (8 ГБ) качается заранее и с ходом в настройках, иначе первая выжимка молча ждала бы загрузку.
    func prepare() async {
        let files = Models.files(for: Self.model())
        let worker = app.engine.transcriber.worker
        guard downloading == nil, !Models.missing(files).isEmpty || !worker.ready else { return }
        let start = Date()
        downloading = "начинаю"
        defer { downloading = nil }
        do {
            // Расшифровка обходится без Python, а модель текста работает в нём: окружение ставится, когда включили помощника.
            if !worker.ready {
                try await worker.install { line in Task { @MainActor in if self.downloading != nil { self.downloading = line } } }
            }
            try await Models.fetch(files) { done, total in
                let text = Models.progressText(done, total, since: start)
                Task { @MainActor in if self.downloading != nil { self.downloading = text } }
            }
        } catch {
            app.fail(error, "модель помощника")
        }
    }

    /// Помощник выбран в настройках; иначе подсказать, где его включить.
    private func ready() -> Bool {
        if on { return true }
        app.alert = Self.light ? Self.lightNote : "Включите помощника в настройках: Simple Talk -> Настройки -> Помощник"
        return false
    }

    // MARK: вопросы

    func ask(_ question: String, topic: String? = nil) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, asking == nil else { return }
        asking = q
        Task {
            defer { asking = nil }
            do {
                answers.append(try await assistant.ask(q, topic: topic))
            } catch {
                app.fail(error, "вопрос")
            }
        }
    }

    func clearAnswers() {
        answers = []
    }

    // MARK: записи

    /// Записи на внимательной проверке задач: сколько предложений проверено из скольких.
    private(set) var rechecking: [String: (done: Int, total: Int)] = [:]

    func recheck(_ id: String) {
        guard rechecking[id] == nil, ready() else { return }
        rechecking[id] = (0, 0)
        Task {
            defer { rechecking[id] = nil }
            await app.act {
                try await assistant.recheck(id) { n, total in Task { @MainActor in if self.rechecking[id] != nil { self.rechecking[id] = (n, total) } } }
            }
        }
    }

    func summarize(_ id: String) {
        guard ready() else { return }
        summarizing.insert(id)
        Task {
            defer { summarizing.remove(id) }
            await app.act { try await assistant.summarize(id) }
        }
    }

    /// "Было что-то про...": место в записи по теме и дело из него.
    func find(_ id: String, about topic: String) {
        let t = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !finding.contains(id), ready() else { return }
        finding.insert(id)
        Task {
            defer { finding.remove(id) }
            do {
                found[id] = try await assistant.find(id, about: t)
            } catch {
                app.fail(error, "поиск по теме")
            }
        }
    }

    func clearFound(_ id: String) {
        found[id] = nil
    }

    func enhance(_ id: String) {
        guard ready() else { return }
        enhancing.insert(id)
        Task {
            defer { enhancing.remove(id) }
            await app.act { try await assistant.enhanceNotes(id, fresh: true) }
        }
    }

    // MARK: люди и неделя

    /// Памятка о человеке. Считается в своей задаче: экран может уйти, а результат всё равно сохранится в briefs.
    @discardableResult
    func brief(_ p: Person, fresh: Bool = false) async -> Assistant.Note? {
        guard ready() else { return nil }
        if briefing.contains(p.name) { return briefs[p.name] }
        briefing.insert(p.name)
        let work = Task { [assistant] in try await assistant.brief(p, fresh: fresh) }
        defer { briefing.remove(p.name) }
        do {
            let n = try await work.value
            briefs[p.name] = n
            return n
        } catch {
            app.fail(error, "памятка \(p.name)")
            return nil
        }
    }

    func makeWeek(fresh: Bool = false) {
        guard !weekBusy, ready() else { return }
        weekBusy = true
        Task {
            defer { weekBusy = false }
            do {
                week = try await assistant.week(fresh: fresh)
            } catch {
                app.fail(error, "итог недели")
            }
        }
    }

    /// Итог недели в понедельник утром, если включено: считается фоном и приходит уведомлением.
    func weeklyIfDue() async {
        guard UserDefaults.standard.bool(forKey: "weekly"), on else { return }
        let cal = Calendar.current
        let now = Date()
        guard cal.component(.weekday, from: now) == 2, cal.component(.hour, from: now) >= 9 else { return }
        if let w = week, now.timeIntervalSince(w.at) < 6 * 86400 { return }
        guard let note = try? await assistant.week() else { return }
        week = note
        Notify.send(title: "Итоги недели", body: Notify.plain(note.text), open: Nav.week)
    }
}
