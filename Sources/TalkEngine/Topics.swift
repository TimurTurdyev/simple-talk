import Foundation
import TalkCore

/// Темы на диске (topics.json): общие с телефоном, удалённые хранятся с пометкой, чтобы обмен их не вернул.
public final class TopicBook: Sendable {
    private let file: URL
    private let list: Shared<[Topic]>

    public init(file: URL) {
        self.file = file
        list = Shared((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Topic].self, from: $0) } ?? [])
    }

    /// Вместе с удалёнными: для обмена с телефоном.
    public var all: [Topic] { list.value }

    /// Для выбора и предложений: без удалённых и архивных.
    public var open: [Topic] { list.value.filter { !$0.deleted && !$0.archived } }

    public func get(_ id: String) -> Topic? { list.value.first { $0.id == id } }

    /// Тема с другого устройства или после правки: сливается с той, что есть, возвращается итог.
    @discardableResult
    public func put(_ t: Topic) -> Topic {
        change { all in all = Topic.merge(all, [t]) }
        return get(t.id) ?? t
    }

    /// Правка темы на месте, без слияния: при переименовании человека старое имя и новое могут оказаться
    /// одним участником по номеру, и слияние оставило бы только одно из двух изменений.
    public func edit(_ id: String, _ body: (inout Topic) -> Void) {
        change { all in
            if let i = all.firstIndex(where: { $0.id == id }) { body(&all[i]) }
        }
    }

    private func change(_ body: (inout [Topic]) -> Void) {
        let data = list.withLock { all -> Data? in
            body(&all)
            return try? JSONEncoder.pretty.encode(all)
        }
        try? data?.save(to: file)
    }
}

/// Какую тему Мак последний раз предлагал каждой записи и когда предложение поменялось. Предложение считается
/// на лету из тем, людей и слов, а телефону запись должна прийти в /records?since, когда оно сменилось:
/// добавили человека в тему, завели или убрали тему. Файл переживает перезапуск, иначе правка до него терялась бы.
final class SuggestionBook: Sendable {
    struct Entry: Codable, Sendable, Equatable {
        var topic: String?
        var at_ms: Int
    }

    private let file: URL
    let map: Shared<[String: Entry]?>

    init(file: URL) {
        self.file = file
        map = Shared((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) })
    }

    func save() {
        try? map.value.flatMap { try JSONEncoder().encode($0) }?.save(to: file)
    }
}

/// Основы слов записей для сходства тем по словам: считаются один раз на текст записи.
final class TermCache: Sendable {
    struct Terms: Sendable {
        var hash: String
        var counts: [String: Int]
    }

    let byID = Shared<[String: Terms]>([:])
    /// В скольких записях встречается основа; ключ - набор записей с их текстами.
    let corpus = Shared<(key: String, df: [String: Int])?>(nil)
}

extension Engine {
    public static func ms(_ d: Date) -> Int { Int(d.timeIntervalSince1970 * 1000) }

    /// Тема записи: более позднее изменение побеждает, при равном времени - снятие темы. Неизвестная или удалённая
    /// тема (телефон был без связи, тему уже слили) - запись без темы.
    @discardableResult
    public func setTopic(_ id: String, topic: String?, at: Date = Date()) throws -> Record {
        let t = topic.flatMap { topics.get($0) }.flatMap { $0.deleted ? nil : $0.id }
        var applied = false
        let r = try update(id) { r in
            if let c = r.topicChanged, c > at || (c == at && t != nil) { return }
            r.topic = t
            r.topicChanged = at
            applied = true
        }
        // Люди записи переходят в тему: по ним тема предложит себя следующим разговорам.
        if applied, let t, let topic = topics.get(t), let card = store.card(id) {
            let add = topic.newcomers(members(card, at: at))
            if !add.isEmpty { topics.put(Topic(id: t, name: topic.name, people: add, updated_ms: 0)) }
        }
        return r
    }

    /// Новая тема с людьми записи, сразу на эту запись.
    @discardableResult
    public func newTopic(_ name: String, for id: String? = nil, at: Date = Date()) throws -> Topic {
        let people = id.flatMap { store.card($0) }.map { members($0, at: at) } ?? []
        let t = topics.put(Topic(name: name.trimmingCharacters(in: .whitespacesAndNewlines), people: people, updated_ms: Self.ms(at)))
        if let id { try setTopic(id, topic: t.id, at: at) }
        return t
    }

    /// Правка темы (имя, архив, удаление, люди) отсюда или с телефона. Удалённая тема снимается с записей.
    @discardableResult
    public func putTopic(_ t: Topic) throws -> Topic {
        let merged = topics.put(t)
        if merged.deleted { try unlink(merged.id, at: Date(timeIntervalSince1970: Double(merged.updated_ms) / 1000)) }
        return merged
    }

    /// Слияние: записи и люди темы from переходят в into, from помечается удалённой.
    @discardableResult
    public func mergeTopic(_ from: String, into: String, at: Date = Date()) throws -> Topic? {
        guard from != into, var src = topics.get(from), let dst = topics.get(into), !dst.deleted else { return topics.get(into) }
        let joined = topics.put(Topic(id: dst.id, name: dst.name, people: src.people, archived: dst.archived,
                                      updated_ms: max(Self.ms(at), dst.updated_ms + 1)))
        src.deleted = true
        src.updated_ms = max(Self.ms(at), src.updated_ms + 1)
        topics.put(src)
        for card in store.cards() where card.topic == from { try setTopic(card.id, topic: into, at: at) }
        return joined
    }

    private func unlink(_ topic: String, at: Date) throws {
        for card in store.cards() where card.topic == topic { try setTopic(card.id, topic: nil, at: at) }
    }

    /// Название записи для текста помощнику: у звонка с названным номером - имя, а не "Входящий +7...".
    public func spokenTitle(_ r: RecordCard) -> String {
        guard let m = r.meta, m.isCall, let name = contacts.name(m.number), !name.isEmpty,
              r.title == Call(files: r.files, meta: m).title else { return r.title }
        return (m.direction == "in" ? "Входящий от " : m.direction == "out" ? "Исходящий: " : "Звонок: ") + name
    }

    /// Люди записи с номерами: так их узнаёт и тема, и телефон.
    public func participants(_ card: RecordCard) -> [(name: String, numbers: [String])] {
        let contacts = self.contacts.all
        return People.participants(card, contacts: contacts, selfName: me.value).map { name in
            var numbers = contacts.filter { Glossary.samePerson($0.value, name) }.map(\.key).sorted()
            if let n = card.meta?.number, !n.isEmpty, name == n || contacts[n] == name, !numbers.contains(n) { numbers.append(n) }
            return (name == card.meta?.number ? "" : name, numbers)
        }
    }

    /// Дополняет открытые темы людьми их записей, как при привязке; убранных вручную не возвращает.
    @discardableResult
    public func fillTopicPeople() -> Bool {
        let cards = store.cards()
        var changed = false
        for t in topics.open {
            var add: [Topic.Member] = []
            for c in cards where c.topic == t.id {
                add += Topic(id: t.id, name: t.name, people: t.people + add, updated_ms: 0).newcomers(members(c))
            }
            if !add.isEmpty {
                topics.put(Topic(id: t.id, name: t.name, people: add, updated_ms: 0))
                changed = true
            }
        }
        return changed
    }

    func members(_ card: RecordCard, at: Date = Date()) -> [Topic.Member] {
        participants(card).map { Topic.Member(name: $0.name, numbers: $0.numbers, updated_ms: Self.ms(at)) }
    }

    /// Тема, которую стоит предложить записи без темы: по общим людям, иначе по словам; сама не ставится.
    public func suggestedTopic(_ card: RecordCard) -> Topic? {
        guard card.topic == nil else { return nil }
        let tied = Topic.byPeople(topics.all, for: members(card))
        // Человек в нескольких темах: решают слова разговора, без них - тема, менявшаяся позже.
        if tied.count > 1, let t = topicByWords(card, among: tied, least: 0) { return t }
        return tied.first ?? topicByWords(card)
    }

    /// Предложения тем всех записей и когда каждое последний раз поменялось. Сменившиеся получают время now;
    /// при самом первом подсчёте (файла ещё нет) предложенное считается новым, отсутствие предложения - старым.
    public func suggestions(now: Date = Date()) -> [String: (topic: String?, changed: Date)] {
        let current = store.cards().map { ($0.id, suggestedTopic($0)?.id) }
        let ms = Self.ms(now)
        var dirty = false
        let out = suggested.map.withLock { book -> [String: SuggestionBook.Entry] in
            let first = book == nil
            var m = book ?? [:]
            var next: [String: SuggestionBook.Entry] = [:]
            for (id, topic) in current {
                if let e = m[id], e.topic == topic {
                    next[id] = e
                } else {
                    next[id] = SuggestionBook.Entry(topic: topic, at_ms: first && topic == nil ? 0 : ms)
                }
            }
            m = next
            dirty = first || m != book
            book = m
            return m
        }
        if dirty { suggested.save() }
        return out.mapValues { ($0.topic, Date(timeIntervalSince1970: Double($0.at_ms) / 1000)) }
    }

    /// Тема по редким словам (tf-idf основ против записей темы): векторы e5 у длинных записей разных тем почти одинаковы.
    /// Только для свежих записей: предложение нужно новой записи, а считать его по всему архиву дорого.
    func topicByWords(_ card: RecordCard, among: [Topic]? = nil, least: Double = 0.32) -> Topic? {
        let open = among ?? topics.open
        guard card.done, !open.isEmpty, card.recorded > Date().addingTimeInterval(-30 * 86400), let mine = terms(card) else { return nil }
        let all = store.cards().filter(\.done).compactMap { c in terms(c).map { (c, $0) } }
        guard all.count >= 3 else { return nil }
        let key = all.map { $0.0.id + $0.0.textHash }.joined()
        let df = terms.corpus.withLock { cached -> [String: Int] in
            if let cached, cached.key == key { return cached.df }
            var df: [String: Int] = [:]
            for (_, t) in all { for k in t.keys { df[k, default: 0] += 1 } }
            cached = (key, df)
            return df
        }
        var best: (topic: Topic, score: Double)?
        for t in open {
            var sum: [String: Int] = [:]
            for (c, terms) in all where c.topic == t.id && c.id != card.id { sum.merge(terms, uniquingKeysWith: +) }
            guard !sum.isEmpty else { continue }
            let s = Topic.similarity(mine, sum, df: df, count: all.count)
            if s > (best?.score ?? 0) { best = (t, s) }
        }
        // На наборе для замера встречи одной темы сходились на 0.35-0.38, разных тем - не выше 0.23.
        return best.flatMap { $0.score >= least && $0.score > 0 ? $0.topic : nil }
    }

    private func terms(_ card: RecordCard) -> [String: Int]? {
        if let t = terms.byID.value[card.id], t.hash == card.textHash { return t.counts }
        guard let r = try? store.get(card.id) else { return nil }
        let counts = Topic.terms(r.view.segments.map(\.text).joined(separator: " "))
        terms.byID.withLock { $0[card.id] = TermCache.Terms(hash: card.textHash, counts: counts) }
        return counts
    }

    /// Что было раньше по теме записи - для выписки задач: выжимки до трёх прошлых записей темы и их принятые
    /// несделанные задачи. Пусто, если темы нет или прошлых записей нет.
    public func topicContext(_ r: Record) -> String {
        guard let topic = r.topic else { return "" }
        let past = store.cards().filter { $0.topic == topic && $0.id != r.id && $0.done && $0.recorded < r.recorded }
            .sorted { $0.recorded < $1.recorded }.suffix(3)
        guard !past.isEmpty else { return "" }
        let day = DateFormatter()
        day.locale = Locale(identifier: "ru_RU")
        day.dateFormat = "d MMM"
        let blocks = past.map { c in
            let when = day.string(from: c.recorded)
            let open = (c.promises ?? []).filter { $0.state == "accepted" && !$0.done }.map { p in
                "- " + (Glossary.key(p.who) == "я" ? "я" : "\(p.who) (прошлая встреча \(when))") + ": " + p.what
            }
            return "### Прошлый разговор \(when)\n\(c.summary.trimmingCharacters(in: .whitespacesAndNewlines))\n\nОткрытые дела с него:\n"
                + (open.isEmpty ? "нет" : open.joined(separator: "\n"))
        }
        return "Для справки, что было раньше по этой же теме (не выписывай оттуда, только учитывай, кто что уже делает):\n\n"
            + blocks.joined(separator: "\n\n") + "\n\nТеперь текущий разговор:"
    }
}
