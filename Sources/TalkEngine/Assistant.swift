#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(os)
import os
#endif
import TalkCore

/// Помощник по всем разговорам: индекс по смыслу, ответы на вопросы со ссылками, обещания из каждой записи.
/// Модели работают в долгом сеансе воркера; разбор новых записей идёт фоном по одной.
public actor Assistant {
    /// Ответ на вопрос и отрывки, на которые он ссылается (номера [n] в тексте - индексы sources с единицы).
    public struct Answer: Codable, Sendable {
        public var question: String
        public var text: String
        public var sources: [Source]
        public var cited: [Int]
    }

    struct EmbedRequest: Encodable, Sendable {
        var texts: [String]
        var kind: String
    }

    struct EmbedResult: Decodable, Sendable {
        var vectors: [[Float]]
    }

    struct LLMRequest: Encodable, Sendable {
        var model: String
        var system: String
        var prompt: String
        var max_tokens: Int
        var think: Bool? = nil
        var stop_after: String? = nil
    }

    struct LLMResult: Decodable, Sendable {
        var text: String
    }

    private let engine: Engine
    private let session: WorkerSession
    private let llm: (any LLM)?
    private let dir: URL
    private let model: @Sendable () -> String
    private let searchOnly: @Sendable () -> Bool
    private let autoSummary: @Sendable () -> Bool
    /// Что сейчас идёт по записи по просьбе (кнопкой на Маке или с телефона): review, summary.
    private var busy: [String: Set<String>] = [:]
    private var loaded: MeaningIndex?
    /// Индекс читается при первом обращении, уже не в главном потоке: на тысячах записей это заметное время.
    private var index: MeaningIndex {
        get {
            if let loaded { return loaded }
            let ix = MeaningIndex(dir: dir)
            loaded = ix
            return ix
        }
        set { loaded = newValue }
    }
    private var backlog: [String] = []
    private var working: Task<Void, Never>?
    /// Последняя ошибка фонового разбора: показывается в настройках помощника.
    public private(set) var lastError: String?
    static let log = Logger(subsystem: "com.timurturdyev.SimpleTalk", category: "assistant")

    /// model - имя ответной модели из настроек; пусто - помощник выключен. searchOnly - модели текста нет,
    /// но индекс для поиска по смыслу строится: на Маке с малой памятью.
    /// llm - модель текста вместо воркера (сервер GGUF вне Мака).
    public init(engine: Engine, session: WorkerSession = WorkerSession(), llm: (any LLM)? = nil,
                dir: URL = Paths.data.appendingPathComponent("index", isDirectory: true),
                searchOnly: @escaping @Sendable () -> Bool = { false },
                autoSummary: @escaping @Sendable () -> Bool = { true },
                model: @escaping @Sendable () -> String) {
        self.engine = engine
        self.session = session
        self.llm = llm
        self.dir = dir
        self.searchOnly = searchOnly
        self.autoSummary = autoSummary
        self.model = model
    }

    public var enabled: Bool { !model().isEmpty || searchOnly() }

    /// Есть модель текста: выжимка и проверка задач возможны.
    public var writes: Bool { !model().isEmpty }

    /// Идущие по записи долгие шаги: {"review": "running"}; nil - ничего не идёт.
    public func work(_ id: String) -> [String: String]? {
        guard let kinds = busy[id], !kinds.isEmpty else { return nil }
        return Dictionary(uniqueKeysWithValues: kinds.map { ($0, "running") })
    }

    /// Просьба с телефона: review - внимательная проверка задач, summary - выжимка. Уже идущее не повторяется.
    public func request(_ kind: String, for id: String) -> Bool {
        guard writes, ["review", "summary"].contains(kind) else { return false }
        guard busy[id]?.contains(kind) != true else { return true }
        Task {
            do {
                if kind == "review" { try await recheck(id) } else { try await summarize(id) }
            } catch {
                Log.error("помощник: \(kind) \(id)", error)
            }
        }
        return true
    }

    private func begin(_ kind: String, _ id: String) -> Bool {
        guard busy[id]?.contains(kind) != true else { return false }
        busy[id, default: []].insert(kind)
        return true
    }

    private func end(_ kind: String, _ id: String) {
        busy[id]?.remove(kind)
        if busy[id]?.isEmpty == true { busy[id] = nil }
    }

    /// Сколько записей уже в индексе и сколько ждут разбора.
    public var state: (indexed: Int, waiting: Int) { (index.entries.count, backlog.count) }

    /// Меньше стольких слов - пересказывать нечего: на пустой расшифровке модель выдумывает разговор.
    static let minWords = 25
    public static let noSpeech = "Речи почти нет, выжимки не будет."

    static func words(_ r: Record) -> Int {
        r.view.segments.reduce(0) { $0 + $1.text.split(separator: " ").count }
    }

    /// Ставит в фоновый разбор все готовые записи, у которых нет индекса или обещаний.
    public func catchUp() {
        // Выжимки, выдуманные раньше на записях без речи, заменяются честной строкой.
        let cards = engine.store.cards()
        for r in cards where r.done && r.words < Self.minWords && !r.summary.isEmpty && r.summary != Self.noSpeech {
            _ = try? engine.update(r.id) { $0.result?.summary = Self.noSpeech }
        }
        let writes = !model().isEmpty, summaries = autoSummary()
        for r in cards where r.done
            && (index.entries[r.id]?.hash != r.textHash
                || writes && r.task == nil && (r.promises == nil || (summaries || r.topic != nil) && r.summary.isEmpty
                              || r.notes.contains { $0.at != nil && $0.enhanced == nil })) {
            enqueue(r.id)
        }
    }

    public func enqueue(_ id: String) {
        guard enabled, !backlog.contains(id) else { return }
        backlog.append(id)
        guard working == nil else { return }
        working = Task {
            while let id = takeNext() {
                do {
                    try await digest(id)
                } catch {
                    // Запись удалили или модель не поднялась: остальное разбираем дальше, эту - при следующем catchUp.
                    Log.error("помощник: разбор \(id)", error)
                    lastError = error.localizedDescription
                }
            }
        }
    }

    private func takeNext() -> String? {
        if backlog.isEmpty {
            working = nil
            return nil
        }
        return backlog.removeFirst()
    }

    /// Процесс моделей помощника, если он сейчас держит модели в памяти.
    public func workerPID() async -> Int32? {
        await session.pid
    }

    /// Выгрузить модели помощника сейчас, не дожидаясь простоя.
    public func unload() async {
        await session.shutdown()
    }

    public func shutdown() async {
        working?.cancel()
        backlog = []
        await session.shutdown()
    }

    /// Индекс и обещания для одной записи.
    public func digest(_ id: String) async throws {
        Self.log.info("разбираю \(id, privacy: .public)")
        let r = try engine.store.get(id)
        guard r.status == .done else { return }
        if index.entries[id]?.hash != r.textHash {
            try await reindex(r)
        }
        // Голос заметки - только в поиск.
        guard !model().isEmpty, r.task == nil else { return }
        if r.promises == nil {
            try await extractPromises(r)
            if r.topic != nil { try await checkDone(id) }
        }
        // Запись в теме важна: выжимка нужна странице темы и контексту следующих разговоров.
        if autoSummary() || r.topic != nil, (r.result?.summary ?? "").isEmpty {
            try await summarize(id)
        }
        if r.notes.contains(where: { $0.at != nil && $0.enhanced == nil }) {
            try await enhanceNotes(id)
        }
    }

    /// Дописывает пометки по тому, что прозвучало рядом с ними. Пустой ответ тоже запоминается,
    /// чтобы не спрашивать модель второй раз о пометке, к которой в разговоре ничего нет.
    public func enhanceNotes(_ id: String, fresh: Bool = false) async throws {
        let llm = model()
        guard !llm.isEmpty else { throw TranscribeError.noLLM }
        let r = try engine.store.get(id)
        let segs = r.view.segments
        var done: [String: String] = [:]
        for n in r.notes where n.at != nil && (fresh || n.enhanced == nil) {
            let w = Notes.window(segs, at: n.at!)
            let text = w.isEmpty ? "" : try await ask(llm, Prompts.enhanceSystem, Prompts.enhance(n, window: w), 300)
            done[n.id] = Prompts.acceptEnhanced(text) ?? ""
        }
        guard !done.isEmpty else { return }
        try engine.update(id) { rec in
            for i in rec.notes.indices { if let e = done[rec.notes[i].id] { rec.notes[i].enhanced = e } }
        }
    }

    public func reindex(_ r: Record) async throws {
        try await Models.fetch(NativeEmbed.available ? Models.native.filter { $0.path.hasPrefix("onnx/e5/") } : Models.core)
        let passages = Passage.make(r.view)
        let res: EmbedResult = passages.isEmpty ? EmbedResult(vectors: []) : try await embed(passages.map(\.text), kind: "passage")
        try index.put(r.id, hash: r.textHash, passages: passages, vectors: res.vectors)
    }

    /// Векторы смысла: в самом движке, если модель ONNX на месте, иначе через воркер.
    func embed(_ texts: [String], kind: String) async throws -> EmbedResult {
        if NativeEmbed.available {
            return EmbedResult(vectors: try await NativeEmbed.shared.vectors(texts, query: kind == "query"))
        }
        return try await session.call("embed", EmbedRequest(texts: texts, kind: kind))
    }

    public func forget(_ id: String) {
        index.remove(id)
    }

    /// Выписывает обещания; отметки "сделано" у совпавших пунктов сохраняются.
    public func extractPromises(_ r: Record) async throws {
        let llm = model()
        guard !llm.isEmpty else { throw TranscribeError.noLLM }
        let found = try await findPromises(r.view.segments, record: r.id, llm: llm, context: engine.topicContext(r))
        try engine.update(r.id) { rec in
            let done = Set((rec.promises ?? []).filter(\.done).map(\.what))
            rec.promises = found.map { p in
                var p = p
                p.done = done.contains(p.what)
                return p
            }
        }
    }

    /// Обещания из реплик: окна текста, ответ модели на каждое, разбор и склейка повторов между окнами,
    /// потом проверочный вопрос по каждому. context - что было раньше по теме записи, перед каждым окном.
    public func findPromises(_ segs: [Seg], record: String, llm: String, context: String = "") async throws -> [Promise] {
        var found: [Promise] = []
        let speakers = Set(segs.map(\.speaker))
        for window in Prompts.promises(segs) {
            let text = try await ask(llm, Prompts.promisesSystem, context.isEmpty ? window : context + "\n\n" + window, 1200)
            for var p in Prompts.parsePromises(text, record: record) where !found.contains(where: { Prompts.same($0, p) }) {
                p.id = "\(record)-\(found.count)"
                // "Кого ещё касается" - третий человек, а не участник разговора.
                if let about = p.about, speakers.contains(where: { Glossary.sameName($0, about) }) || Glossary.key(about) == "я" { p.about = nil }
                found.append(p)
            }
        }
        var kept: [Promise] = []
        for var p in found {
            let answer = try await ask(llm, Prompts.verifySystem, Prompts.verifyAsk(segs, p), 60)
            guard let verdict = Prompts.parseVerdict(answer), verdict.keep else { continue }
            if !verdict.who.isEmpty { p.who = verdict.who }
            p.id = "\(record)-\(kept.count)"
            kept.append(p)
        }
        return kept
    }

    /// Тему записи поставили или сменили: проверить, не сказано ли в ней, что дела прошлых встреч темы сделаны,
    /// и дописать выжимку, если её нет.
    public func topicChanged(_ id: String) {
        guard writes else { return }
        Task {
            do {
                try await checkDone(id)
            } catch {
                Log.error("помощник: сделанное по теме \(id)", error)
            }
            enqueue(id)
        }
    }

    /// Принятые несделанные дела прошлых встреч темы, о которых в этой записи сказано "сделано". Быстрый вопрос
    /// по трём местам на дело; общая фраза, подошедшая к нескольким делам, отбрасывается; остальное перепроверяется
    /// с размышлением - без этого шага на замере ложных было вдвое больше верных. Дело не закрывается, у него
    /// появляется подсказка.
    public func checkDone(_ id: String) async throws {
        let llm = model()
        guard !llm.isEmpty else { throw TranscribeError.noLLM }
        let r = try engine.store.get(id)
        guard let topic = r.topic, r.status == .done, begin("topic", id) else { return }
        defer { end("topic", id) }
        let segs = r.view.segments, replies = Format.replies(segs)
        let open = engine.store.cards().filter { $0.topic == topic && $0.id != id && $0.done && $0.recorded < r.recorded }
            .flatMap { c in
                (c.promises ?? []).filter { p in
                    p.state == "accepted" && !p.done && p.doneHint.map { $0.record != id && !$0.open } ?? true
                }.map { (record: c.id, promise: $0) }
            }
        var said: [(record: String, promise: Promise, at: Double, quote: String)] = []
        for (record, p) in open {
            for at in Prompts.doneSpots(replies, p) {
                guard let v = Prompts.parseDone(try await ask(llm, Prompts.doneSystem, Prompts.doneAsk(segs, at: at, p), 120)), v.done else { continue }
                said.append((record, p, at, v.quote))
                break
            }
        }
        let general = Prompts.generalQuotes(said.map { ($0.record + "/" + $0.promise.id, $0.quote) })
        var hints: [String: [String: DoneHint]] = [:]
        for (i, s) in said.enumerated() where !general.contains(i) {
            let answer = try await ask(llm, Prompts.doneSystem, Prompts.doneAsk(segs, at: s.at, s.promise), 1500, think: true)
            guard Prompts.parseDone(answer)?.done == true else { continue }
            hints[s.record, default: [:]][s.promise.id] = DoneHint(record: id, at: s.at, quote: s.quote)
        }
        for (record, found) in hints {
            try engine.update(record) { rec in
                rec.promises = rec.promises?.map { p in
                    var p = p
                    if let h = found[p.id], !p.done { p.doneHint = h }
                    return p
                }
            }
        }
    }

    /// Внимательная проверка по кнопке: каждое ещё не решённое предложение модель перечитывает с размышлениями
    /// и вопросом про показ на экране. Отклонённые не убираются, а помечаются сомнительными: вместе с лишними
    /// проверка отсекает и почти половину настоящих дел. Решения пользователя не трогаются.
    public func recheck(_ id: String, progress: (@Sendable (Int, Int) -> Void)? = nil) async throws {
        let llm = model()
        guard !llm.isEmpty else { throw TranscribeError.noLLM }
        guard begin("review", id) else { return }
        defer { end("review", id) }
        let r = try engine.store.get(id)
        let segs = r.view.segments
        let todo = (r.promises ?? []).filter(\.suggested)
        var verdicts: [String: String?] = [:]
        for (n, p) in todo.enumerated() {
            progress?(n, todo.count)
            let answer = try await ask(llm, Prompts.verifySystem + Prompts.verifyScreen, Prompts.verifyAsk(segs, p), 1500, think: true)
            guard let v = Prompts.parseVerdict(answer) else { continue }
            verdicts[p.id] = v.keep ? (v.who.isEmpty ? p.who : v.who) : nil
        }
        try engine.update(id) { rec in
            rec.promises = (rec.promises ?? []).map { p in
                guard p.suggested, let v = verdicts[p.id] else { return p }
                var p = p
                p.doubt = v == nil
                if let who = v { p.who = who }
                return p
            }
        }
    }

    /// Выжимка по репликам; числа, которых в разговоре не было, убираются.
    public func writeSummary(_ t: Transcript, llm: String) async throws -> String {
        try await Summarizer.write(t) { try await self.ask(llm, $0, $1, $2, stopAfter: $3) }
    }

    /// Выжимка одной записи: о чём, договорённости, нерешённое, цифры.
    public func summarize(_ id: String) async throws {
        let llm = model()
        guard !llm.isEmpty else { throw TranscribeError.noLLM }
        guard begin("summary", id) else { return }
        defer { end("summary", id) }
        let r = try engine.store.get(id)
        guard Self.words(r) >= Self.minWords else {
            try engine.update(id) { $0.result?.summary = Self.noSpeech }
            return
        }
        let text = try await writeSummary(r.view, llm: llm)
        try engine.update(id) { $0.result?.summary = text }
    }

    /// Готовый текст подготовки или итога и по каким данным он посчитан.
    public struct Note: Codable, Sendable {
        public var key: String
        public var text: String
        public var at: Date
    }

    static let dayWords: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d MMMM"
        f.locale = Locale(identifier: "ru_RU")
        return f
    }()

    /// Подготовка к разговору с человеком: последние разговоры с ним, открытые обещания и свои задачи о нём.
    /// Пересчитывается, только если появились новые разговоры или обещания.
    public func brief(_ person: Person, fresh: Bool = false) async throws -> Note {
        let llm = model()
        guard !llm.isEmpty else { throw TranscribeError.noLLM }
        let recent = person.records.prefix(5).compactMap { engine.store.card($0) }
        let open = (person.mine + person.theirs).filter { !$0.promise.done }
            .map { ref in "\(ref.promise.who.isEmpty ? "?" : ref.promise.who): \(ref.promise.what)" + (ref.promise.dueWords.isEmpty ? "" : " (\(ref.promise.dueWords))") }
            + engine.todos.live.filter { t in !t.done && t.person?.same(Todo.Person(name: person.name, numbers: person.numbers)) == true }
            .map { t in "я: \(t.heading)" + (t.dueDate.map { " (\(Self.dayWords.string(from: $0)))" } ?? "") }
        let mine = recent.flatMap { r in r.notes.map { "\($0.text) (пометка к \(r.title))" } }
        let key = Self.key(recent.map(\.id) + open + mine)
        let file = notes("briefs").appendingPathComponent(Self.safe(person.name) + ".json")
        if !fresh, let n = Self.load(file), n.key == key { return n }
        let items = try await summaries(recent)
        let own = mine.isEmpty ? "" : "\n\n### Заметки пользователя\n" + mine.map { "- " + $0 }.joined(separator: "\n")
        let text = try await ask(llm, Prompts.briefSystem, "Человек: \(person.name)\n\n" + Prompts.digest(items, open: open) + own, 700)
        let note = Note(key: key, text: text, at: Date())
        try JSONEncoder.iso.encode(note).save(to: file)
        return note
    }

    /// Итог недели, которая заканчивается в end: выжимки разговоров за 7 дней и открытые обещания.
    public func week(ending end: Date = Date(), fresh: Bool = false) async throws -> Note {
        let llm = model()
        guard !llm.isEmpty else { throw TranscribeError.noLLM }
        let start = end.addingTimeInterval(-7 * 86400)
        let cards = engine.store.cards().filter { $0.task == nil }
        let recs = cards.filter { $0.done && $0.recorded >= start && $0.recorded <= end }
        // Только принятые пользователем: непроверенные предложения в "Что висит" - в основном шум.
        let open = cards.flatMap { r in (r.promises ?? []).filter { $0.state == "accepted" && !$0.done }.map { (r, $0) } }
            .map { r, p in
                let who = p.who.isEmpty ? "?" : Voices.speaker(p.who, r.names)
                return "\(who): \(p.what)" + (p.dueWords.isEmpty ? "" : " (\(p.dueWords))") + " - \(engine.spokenTitle(r))"
            }
        let key = Self.key(recs.map(\.id) + open)
        let file = notes("weeks").appendingPathComponent("last.json")
        if !fresh, let n = Self.load(file), n.key == key { return n }
        guard !recs.isEmpty else {
            return Note(key: key, text: "За неделю разговоров не было.", at: Date())
        }
        let items = try await summaries(recs)
        let text = try await ask(llm, Prompts.weekSystem, Prompts.digest(items, open: open), 900)
        let note = Note(key: key, text: text, at: Date())
        try JSONEncoder.iso.encode(note).save(to: file)
        return note
    }

    /// Последний посчитанный итог недели, без модели.
    public func lastWeek() -> Note? {
        Self.load(notes("weeks").appendingPathComponent("last.json"))
    }

    /// Выжимки записей; у кого её нет - пишется сейчас.
    private func summaries(_ recs: [RecordCard]) async throws -> [(title: String, date: Date, summary: String)] {
        var out: [(title: String, date: Date, summary: String)] = []
        for r in recs {
            var text = r.summary
            if text.isEmpty {
                try await summarize(r.id)
                text = (try? engine.store.get(r.id).view.summary) ?? ""
            }
            out.append((engine.spokenTitle(r), r.recorded, text))
        }
        return out
    }

    private func notes(_ kind: String) -> URL {
        let d = dir.deletingLastPathComponent().appendingPathComponent(kind, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func key(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\u{1}").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func load(_ file: URL) -> Note? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder.iso.decode(Note.self, from: $0) }
    }

    static func safe(_ name: String) -> String {
        String(name.map { $0.isLetter || $0.isNumber ? $0 : "_" }.prefix(60))
    }

    /// Ответ на вопрос по всем разговорам: поиск отрывков по смыслу, затем ответ модели только по ним.
    /// topic - искать только в записях темы; без него тема берётся из вопроса, если она там названа.
    public func ask(_ question: String, topic: String? = nil, limit: Int = 8) async throws -> Answer {
        let llm = model()
        guard !llm.isEmpty || searchOnly() else { throw TranscribeError.noLLM }
        let q = try await embed([question], kind: "query")
        guard let qv = q.vectors.first else { return Answer(question: question, text: "В записях этого нет", sources: [], cited: []) }
        var only = records(for: AskScope.of(question))
        if let t = topic.flatMap({ engine.topics.get($0) }) ?? Topic.named(in: question, engine.topics.all) {
            let inTopic = Set(engine.store.cards().filter { $0.topic == t.id }.map(\.id))
            only = only.map { $0.intersection(inTopic) } ?? inTopic
            if only?.isEmpty == true {
                return Answer(question: question, text: "По теме \"\(t.name)\" записей за это время нет.", sources: [], cited: [])
            }
        }
        if let only, only.isEmpty {
            return Answer(question: question, text: "Записей за это время нет.", sources: [], cited: [])
        }
        let sources = search(qv, query: question, limit: limit, only: only)
        guard !sources.isEmpty else {
            return Answer(question: question, text: "Пока не по чему искать: записи ещё не разобраны.", sources: [], cited: [])
        }
        guard !llm.isEmpty else { return Answer(question: question, text: "Вот где об этом говорили.", sources: sources, cited: []) }
        let text = try await ask(llm, Prompts.askSystem, Prompts.ask(question, sources: sources), 700)
        return Answer(question: question, text: text, sources: sources, cited: Prompts.citations(text).filter { $0 >= 1 && $0 <= sources.count })
    }

    /// Где в записи говорили про тему: отрывки по смыслу, затем модель называет место и дело, если оно там есть.
    /// Пока запись не в индексе, модель читает расшифровку окнами.
    public func find(_ id: String, about topic: String) async throws -> [Found] {
        let llm = model()
        guard !llm.isEmpty else { throw TranscribeError.noLLM }
        let r = try engine.store.get(id)
        var texts: [String] = []
        if let q = try? await embed([topic], kind: "query"), let qv = q.vectors.first {
            let sources = search(qv, query: topic, limit: 4, only: [id]).sorted { $0.passage.start < $1.passage.start }
            if !sources.isEmpty {
                texts = [sources.map { "с \(Format.clock($0.passage.start)):\n\($0.passage.text)" }.joined(separator: "\n\n")]
            }
        }
        if texts.isEmpty { texts = Prompts.promises(r.view.segments) }
        var out: [Found] = []
        for t in texts {
            out += Prompts.parseFound(try await ask(llm, Prompts.findSystem, t + "\n\nТема: \(topic)", 500))
        }
        return out
    }

    /// Записи, о которых вопрос; nil - все.
    func records(for scope: AskScope) -> Set<String>? {
        let ix = index
        let done = engine.store.cards().filter { $0.done && ix.entries[$0.id] != nil }
        switch scope {
        case .all:
            return nil
        case .latest(let calls):
            let pick = done.first { !calls || $0.settings.stereo || $0.meta?.isCall == true } ?? done.first
            return pick.map { [$0.id] } ?? []
        case .day(let d):
            return Set(done.filter { Calendar.current.isDate($0.recorded, inSameDayAs: d) }.map(\.id))
        }
    }

    /// Лучшие отрывки: сходство по смыслу плюс прибавка за слова вопроса (по основе, без окончаний), чтобы маленькая
    /// модель поиска не теряла отрывок, где прямо названо то, о чём спрашивают. Из одной записи - не больше трёх,
    /// а если вопрос про одну запись - все лучшие места из неё.
    func search(_ q: [Float], query: String = "", limit: Int, only: Set<String>? = nil) -> [Source] {
        let ix = index
        let perLimit = only?.count == 1 ? limit : 3
        var perRecord: [String: Int] = [:]
        var texts: [String: [Passage]] = [:]
        var out: [Source] = []
        for hit in ix.score(q, stems: MeaningIndex.stemHashes(query), only: only) {
            guard out.count < limit else { break }
            guard perRecord[hit.id, default: 0] < perLimit, let card = engine.store.card(hit.id) else { continue }
            if texts[hit.id] == nil { texts[hit.id] = ix.passages(hit.id) }
            guard let passages = texts[hit.id], hit.index < passages.count else { continue }
            perRecord[hit.id, default: 0] += 1
            out.append(Source(record: card.id, title: card.title, date: card.recorded, passage: passages[hit.index]))
        }
        return out
    }

    private func ask(_ model: String, _ system: String, _ prompt: String, _ maxTokens: Int, think: Bool = false,
                     stopAfter: String? = nil) async throws -> String {
        try await Models.fetch(Models.files(for: model))
        let text: String = try await Lane.shared.run {
            if let llm = self.llm {
                return try await llm.ask(model, system: system, prompt: prompt, maxTokens: maxTokens, think: think, stopAfter: stopAfter)
            }
            let res: LLMResult = try await self.session.call("llm", LLMRequest(model: model, system: system, prompt: prompt,
                                                                               max_tokens: maxTokens, think: think ? true : nil,
                                                                               stop_after: stopAfter))
            return res.text
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
