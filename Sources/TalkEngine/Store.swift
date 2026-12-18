#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Synchronization
import TalkCore

/// Где запись в очереди.
public enum Status: String, Codable, Sendable {
    case queued, running, done, failed, canceled
}

/// Правка куска поверх распознанного; nil - не трогали.
public struct Edit: Codable, Sendable, Equatable {
    public var text: String?
    public var speaker: String?
    /// Текст покрывает куски до этого номера, конец реплики берётся от него.
    public var until: Int?
}

/// Одна запись: откуда звук, как расшифровывать, что получилось и что поправили руками.
public struct Record: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var files: [String]
    public var hash: String
    public var size: Int64
    public var meta: Meta?
    public var created: Date
    /// Когда разговор состоялся: из имени Simple Record или по дате файла.
    public var recorded: Date
    public var settings: Settings
    public var status: Status
    public var queuedAt: Date?
    public var error: String?
    public var result: Transcript?
    /// Метка голоса -> имя.
    public var names: [String: String]
    /// Номер куска в result.segments -> правка.
    public var edits: [String: Edit]
    public var marks: [Mark]
    /// Отпечатки голосов по меткам (до переименования).
    public var voiceprints: [String: [Float]]
    /// Метки, которым имя дало узнавание, а не человек: их показываем с пометкой.
    public var recognized: [String]
    /// Дела, которые прежние версии выписывали из разговора: не читаются, но хранятся как были, чтобы откат их вернул.
    public var promises: RawJSON?
    /// Пометки пользователя: по ходу созвона - со временем, после - без.
    public var notes: [Note] = []
    /// Участники, добавленные руками на Маке или с телефона; убранные остаются с deleted, чтобы слияние их не вернуло.
    public var people: [Participant] = []
    /// В корзине с какого момента; через 30 дней запись стирается насовсем. restored - когда вернули из корзины:
    /// с телефоном побеждает более позднее из двух.
    public var trashed: Date?
    public var restored: Date?
    /// Удалённые пометки: телефон может прислать их снова, и они не должны воскреснуть.
    public var deletedNotes: [String] = []
    /// Тема записи (id из topics.json) и когда её меняли: с телефона и с Мака побеждает более позднее.
    public var topic: String?
    public var topicChanged: Date?
    /// Голос заметки: id своей задачи, к которой телефон наговорил эту запись. Это не разговор: её нет
    /// в списке разговоров, у неё нет выжимки и выписки задач, текст идёт в поиск.
    public var task: String?
    /// Голосовое из переписки: какой чат, сообщение и кто его прислал.
    public var chat: ChatRef?
    /// На кого похожи неназванные голоса: имя предлагается, ставит его человек. Метка -> догадка.
    public var guesses: [String: Guess] = [:]
    /// Кого человек отверг для голоса: метка -> имена; их этому голосу больше не предлагаем.
    public var notThem: [String: [String]] = [:]

    public var call: Call { Call(files: files, meta: meta) }

    /// Кладёт новый результат распознавания; старые правки к нему не подходят и сбрасываются, имена голосов остаются.
    public mutating func setResult(_ t: Transcript) {
        result = t
        edits = [:]
        voiceprints = t.voiceprints
    }

    /// Правит реплику из кусков from...to: весь текст ложится в первый кусок, остальные пустеют.
    /// speaker, если задан, меняет говорящего у всех кусков.
    public mutating func edit(from: Int, to: Int, text: String?, speaker: String?) throws {
        guard let r = result, from >= 0, to >= from, to < r.segments.count else { throw StoreError.badRange(from, to) }
        for i in from...to {
            var e = edits[String(i)] ?? Edit()
            if let text {
                e.text = i == from ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if i == from { e.until = to > from ? to : nil }
            }
            if let speaker, !speaker.isEmpty { e.speaker = speaker }
            edits[String(i)] = e
        }
    }

    /// Расшифровка с правками, именами голосов и отметками, как её надо показать и выгрузить.
    public var view: Transcript {
        var t = result ?? Transcript(models: settings.models)
        t.title = title
        t.meta = meta
        let original = t.segments
        for i in t.segments.indices {
            if let e = edits[String(i)] {
                if let text = e.text {
                    t.segments[i].text = text
                    t.segments[i].unsure = []
                }
                if let sp = e.speaker { t.segments[i].speaker = sp }
                if let u = e.until, u > i, u < original.count { t.segments[i].end = original[u].end }
            }
            if let name = names[t.segments[i].speaker], !name.isEmpty { t.segments[i].speaker = name }
        }
        if !marks.isEmpty { t.marks = marks }
        t.summary = Voices.named(t.summary, names)
        return t
    }

    /// Файлы записи, которых нет на старом месте.
    public var missing: [String] {
        files.filter { !FileManager.default.fileExists(atPath: $0) }
    }
}

extension Record {
    enum CodingKeys: String, CodingKey {
        case id, title, files, hash, size, meta, created, recorded, settings, status, queuedAt = "queued_at", error, result, names, edits, marks, voiceprints, recognized, promises, notes, deletedNotes = "deleted_notes", people, trashed, restored, topic, topicChanged = "topic_changed", task, chat, guesses, notThem = "not_them"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        files = try c.decode([String].self, forKey: .files)
        hash = try c.decode(String.self, forKey: .hash)
        size = try c.decode(Int64.self, forKey: .size)
        meta = try c.decodeIfPresent(Meta.self, forKey: .meta)
        created = try c.decode(Date.self, forKey: .created)
        recorded = try c.decodeIfPresent(Date.self, forKey: .recorded) ?? meta?.time ?? files.first.flatMap(Store.fileDate) ?? created
        settings = try c.decode(Settings.self, forKey: .settings)
        status = try c.decode(Status.self, forKey: .status)
        queuedAt = try c.decodeIfPresent(Date.self, forKey: .queuedAt)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        result = try c.decodeIfPresent(Transcript.self, forKey: .result)
        names = try c.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
        edits = try c.decodeIfPresent([String: Edit].self, forKey: .edits) ?? [:]
        marks = try c.decodeIfPresent([Mark].self, forKey: .marks) ?? []
        voiceprints = try c.decodeIfPresent([String: [Float]].self, forKey: .voiceprints) ?? [:]
        recognized = try c.decodeIfPresent([String].self, forKey: .recognized) ?? []
        promises = try c.decodeIfPresent(RawJSON.self, forKey: .promises)
        notes = try c.decodeIfPresent([Note].self, forKey: .notes) ?? []
        deletedNotes = try c.decodeIfPresent([String].self, forKey: .deletedNotes) ?? []
        people = try c.decodeIfPresent([Participant].self, forKey: .people) ?? []
        trashed = try c.decodeIfPresent(Date.self, forKey: .trashed)
        restored = try c.decodeIfPresent(Date.self, forKey: .restored)
        topic = try c.decodeIfPresent(String.self, forKey: .topic)
        topicChanged = try c.decodeIfPresent(Date.self, forKey: .topicChanged)
        task = try c.decodeIfPresent(String.self, forKey: .task)
        chat = try c.decodeIfPresent(ChatRef.self, forKey: .chat)
        guesses = try c.decodeIfPresent([String: Guess].self, forKey: .guesses) ?? [:]
        notThem = try c.decodeIfPresent([String: [String]].self, forKey: .notThem) ?? [:]
    }
}

/// Догадка по голосу: на кого похож и по какому каналу этот человек знаком.
public struct Guess: Codable, Sendable, Equatable {
    public var name: String
    public var score: Float
    /// Канал самого похожего отпечатка в книге.
    public var kind: VoiceKind

    public init(name: String, score: Float, kind: VoiceKind) {
        self.name = name
        self.score = score
        self.kind = kind
    }
}

public struct Participant: Codable, Sendable, Equatable {
    public var name: String
    public var deleted: Bool
    public var updated: Date

    public init(name: String, deleted: Bool = false, updated: Date = Date()) {
        self.name = name
        self.deleted = deleted
        self.updated = updated
    }
}

public enum StoreError: LocalizedError, Equatable {
    case notFound(String)
    case badRange(Int, Int)
    case otherAudio
    case blocked(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let id): return "запись \(id) не найдена"
        case .badRange(let a, let b): return "нет кусков \(a)...\(b)"
        case .otherAudio: return "это другой звук: хэш не совпал"
        case .blocked(let id): return "запись \(id) убрана с Мака и больше не принимается"
        }
    }
}

/// Записи на диске, по файлу JSON на запись. В памяти - карточки всех записей и несколько последних полных:
/// текст разговора большой, и тысяча записей целиком заняла бы сотни мегабайт.
/// Карточки и поиск лежат в каталоге SQLite; при открытии пересобираются только изменившиеся файлы.
public final class Store: Sendable {
    public let dir: URL
    private let state: Mutex<State>
    /// Сколько полных записей держать: открытая, соседние и те, что сейчас разбирает помощник.
    static let cacheSize = 24
    /// Списки удалённых и заблокированных лежат рядом с записями, но записями не являются.
    static let lists: Set<String> = ["deleted", "blocked"]

    private struct State: ~Copyable {
        var cards: [String: RecordCard] = [:]
        var stamps: [String: String] = [:]
        var cache: [String: Record] = [:]
        var recent: [String] = []
        /// Когда какую запись удалили: телефон узнаёт об удалении, даже если встретил Мак много позже.
        var deleted: [String: Date] = [:]
        /// Убранные только с Мака: такой звук с телефона не принимается снова.
        var blocked: Set<String> = []
        let catalog: Catalog

        /// Полная запись из памяти или с диска.
        mutating func load(_ id: String, from dir: URL) throws -> Record {
            if let r = cache[id] {
                remember(r)
                return r
            }
            guard cards[id] != nil else { throw StoreError.notFound(id) }
            let r = try JSONDecoder.iso.decode(Record.self, from: Data(contentsOf: dir.appendingPathComponent(id + ".json")))
            remember(r)
            return r
        }

        mutating func remember(_ r: Record) {
            cache[r.id] = r
            recent.removeAll { $0 == r.id }
            recent.append(r.id)
            while recent.count > Store.cacheSize { cache[recent.removeFirst()] = nil }
        }
    }

    /// Открывает папку с записями, создавая её при необходимости, и сводит каталог к файлам.
    public init(dir: URL = Paths.records) throws {
        self.dir = dir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let catalog = try Catalog(file: dir.appendingPathComponent("catalog.sqlite"))
        var st = State(catalog: catalog)
        st.deleted = (try? JSONDecoder.iso.decode([String: Date].self, from: Data(contentsOf: dir.appendingPathComponent("deleted.json")))) ?? [:]
        st.blocked = (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: dir.appendingPathComponent("blocked.json")))) ?? []
        var known: [String: (stamp: String, card: RecordCard)] = [:]
        for row in try catalog.all() { known[row.card.id] = row }
        var onDisk = Set<String>()
        var stale: [(url: URL, stamp: String)] = []
        for url in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])
        where url.pathExtension == "json" {
            let id = url.deletingPathExtension().lastPathComponent
            guard !Self.lists.contains(id) else { continue }
            onDisk.insert(id)
            let stamp = Self.stamp(url)
            if let k = known[id], k.stamp == stamp {
                st.cards[id] = k.card
                st.stamps[id] = stamp
            } else {
                stale.append((url, stamp))
            }
        }
        // Новые и изменённые файлы разбираются на всех ядрах: при первом запуске их могут быть тысячи.
        let built = Mutex([Result<(RecordCard, Record.SearchText), StoreLoadError>?](repeating: nil, count: stale.count))
        let pending = stale
        DispatchQueue.concurrentPerform(iterations: stale.count) { i in
            let url = pending[i].url
            let res: Result<(RecordCard, Record.SearchText), StoreLoadError>
            do {
                let r = try JSONDecoder.iso.decode(Record.self, from: Data(contentsOf: url))
                res = .success((RecordCard(r), r.searchText))
            } catch {
                res = .failure(StoreLoadError(file: url.lastPathComponent, underlying: error))
            }
            built.withLock { $0[i] = res }
        }
        let results = built.withLock { $0 }
        try catalog.batch {
            for (i, res) in results.enumerated() {
                guard let (card, text) = try res?.get() else { continue }
                try catalog.put(card, stamp: stale[i].stamp, text: text)
                st.cards[card.id] = card
                st.stamps[card.id] = stale[i].stamp
            }
            for id in known.keys where !onDisk.contains(id) { try catalog.remove(id) }
        }
        state = Mutex(st)
    }

    /// Заводит запись для разговора. Тот же звук второй раз даёт ту же запись (created = false).
    /// unblock - звук убирали только с Мака, а теперь его вручную прислали с телефона заново.
    public func create(_ call: Call, settings: Settings, unblock: Bool = false) throws -> (record: Record, created: Bool) {
        let (hash, size) = try Self.hash(call.files)
        let id = String(hash.prefix(12))
        return try state.withLock { st in
            if st.cards[id] != nil { return (try st.load(id, from: dir), false) }
            if st.blocked.contains(id) {
                guard unblock else { throw StoreError.blocked(id) }
                st.blocked.remove(id)
                try? JSONEncoder().encode(st.blocked).save(to: dir.appendingPathComponent("blocked.json"))
            }
            // Иначе телефон получил бы заведенную заново запись еще и как удаленную.
            if st.deleted.removeValue(forKey: id) != nil {
                try? JSONEncoder.iso.encode(st.deleted).save(to: dir.appendingPathComponent("deleted.json"))
            }
            let now = Date()
            let r = Record(
                id: id, title: call.title, files: call.files.map { URL(fileURLWithPath: $0).standardizedFileURL.path },
                hash: hash, size: size, meta: call.meta, created: now, recorded: call.meta?.time ?? VoiceMemo.date(path: call.files[0]) ?? Self.fileDate(call.files[0]) ?? now,
                settings: settings, status: .queued, queuedAt: now,
                error: nil, result: nil, names: [:], edits: [:], marks: [], voiceprints: [:], recognized: [], promises: nil
            )
            try save(r, into: &st)
            return (r, true)
        }
    }

    /// Полная запись с текстом; читается с диска, если её нет среди последних.
    public func get(_ id: String) throws -> Record {
        try state.withLock { try $0.load(id, from: dir) }
    }

    public func card(_ id: String) -> RecordCard? {
        state.withLock { $0.cards[id] }
    }

    /// Отметка версии файла записи: меняется при каждой записи на диск.
    public func stamp(_ id: String) -> String? {
        state.withLock { $0.stamps[id] }
    }

    /// Когда файл записи меняли последний раз.
    public func changed(_ id: String) -> Date? {
        stamp(id).flatMap { $0.split(separator: "-").first }.flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0) }
    }

    /// Меняет запись под замком: прочитать, поправить, записать.
    @discardableResult
    public func update(_ id: String, _ body: (inout Record) throws -> Void) throws -> Record {
        try state.withLock { st in
            var r = try st.load(id, from: dir)
            try body(&r)
            try save(r, into: &st)
            return r
        }
    }

    /// Карточки всех записей, свежие разговоры сверху.
    /// Все записи, кроме корзины, свежие сверху.
    public func cards() -> [RecordCard] {
        state.withLock { Array($0.cards.values) }.filter { $0.trashed == nil }.sorted { a, b in
            a.recorded != b.recorded ? a.recorded > b.recorded : a.id < b.id
        }
    }

    /// Записи, где есть все слова запроса: в названии, именах, выжимке, тексте и пометках.
    /// Поиск с исправлением опечаток: если по словам как есть ничего нет, слова без совпадений заменяются ближайшими
    /// из каталога. fixed - исправленный запрос, если он и нашёл записи.
    public func searchFixing(_ query: String) -> (ids: Set<String>, fixed: String?) {
        let ids = search(query)
        guard ids.isEmpty else { return (ids, nil) }
        let words = Stemmer.words(query)
        var fixed = words
        for (i, w) in words.enumerated() where search(w).isEmpty {
            if let c = state.withLock({ st in (try? st.catalog.correction(w)) ?? nil }) { fixed[i] = c }
        }
        guard fixed != words else { return (ids, nil) }
        let text = fixed.joined(separator: " ")
        let found = search(text)
        return found.isEmpty ? (ids, nil) : (found, text)
    }

    public func search(_ query: String) -> Set<String> {
        state.withLock { st in
            do {
                return try st.catalog.search(query)
            } catch {
                Log.error("поиск", error)
                return []
            }
        }
    }

    /// Убирает запись; звуковые файлы остаются на месте.
    public func delete(_ id: String) throws {
        try state.withLock { st in
            guard st.cards[id] != nil else { throw StoreError.notFound(id) }
            try? FileManager.default.removeItem(at: file(id))
            try st.catalog.remove(id)
            st.cards[id] = nil
            st.stamps[id] = nil
            st.cache[id] = nil
            st.recent.removeAll { $0 == id }
            st.deleted[id] = Date()
            try? JSONEncoder.iso.encode(st.deleted).save(to: dir.appendingPathComponent("deleted.json"))
        }
    }

    /// Удалённые записи и когда их удалили.
    public func deletions() -> [String: Date] {
        state.withLock { $0.deleted }
    }

    public func blocked() -> Set<String> {
        state.withLock { $0.blocked }
    }

    /// Больше не принимать этот звук с телефона: запись убрали только с Мака.
    public func block(_ id: String) {
        state.withLock { st in
            st.blocked.insert(id)
            try? JSONEncoder().encode(st.blocked).save(to: dir.appendingPathComponent("blocked.json"))
        }
    }

    /// Записи в корзине, свежие сверху.
    public func trash() -> [RecordCard] {
        state.withLock { Array($0.cards.values) }.filter { $0.trashed != nil }
            .sorted { ($0.trashed ?? .distantPast) > ($1.trashed ?? .distantPast) }
    }

    /// Переносит запись на новые пути, если звук тот же.
    @discardableResult
    public func relocate(_ id: String, to files: [String]) throws -> Record {
        let (hash, _) = try Self.hash(files)
        return try update(id) { r in
            guard r.hash == hash else { throw StoreError.otherAudio }
            r.files = files
        }
    }

    private func file(_ id: String) -> URL {
        dir.appendingPathComponent(id + ".json")
    }

    /// Пишет через временный файл: оборванная запись на диск не ломает старую.
    private func save(_ r: Record, into st: inout State) throws {
        let data = try JSONEncoder.pretty.encode(r)
        let url = file(r.id)
        try data.save(to: url)
        let card = RecordCard(r)
        let stamp = Self.stamp(url)
        try st.catalog.put(card, stamp: stamp, text: r.searchText)
        st.cards[r.id] = card
        st.stamps[r.id] = stamp
        st.remember(r)
    }

    static func stamp(_ url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return "\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)-\(v?.fileSize ?? 0)"
    }

    /// Дата файла: самая ранняя из создания и изменения - копирование обычно сохраняет одну из них.
    static func fileDate(_ path: String) -> Date? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return [a[.creationDate], a[.modificationDate]].compactMap { $0 as? Date }.min()
    }

    /// sha256 содержимого файлов подряд и их общий размер.
    public static func hash(_ files: [String]) throws -> (String, Int64) {
        var h = SHA256()
        var size: Int64 = 0
        for f in files {
            let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: f))
            defer { try? fh.close() }
            while let chunk = try fh.read(upToCount: 1 << 20), !chunk.isEmpty {
                h.update(data: chunk)
                size += Int64(chunk.count)
            }
        }
        return (h.finalize().map { String(format: "%02x", $0) }.joined(), size)
    }
}

public struct StoreLoadError: LocalizedError {
    public var file: String
    public var underlying: Error
    public var errorDescription: String? { "запись \(file) испорчена: \(underlying.localizedDescription)" }
}
