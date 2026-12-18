import Foundation

/// Тема: несколько разговоров об одном деле ("гарантия", "сайт Kedr"). Люди темы помогают предложить её
/// новой записи; тема общая с телефоном, удалённая хранится с пометкой.
public struct Topic: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var people: [Member]
    public var archived: Bool
    public var deleted: Bool
    public var updated_ms: Int

    /// Человек темы: имя и номера; телефон узнаёт его по номеру, Мак - по номеру или имени.
    public struct Member: Codable, Sendable, Equatable {
        public var name: String
        public var numbers: [String]
        public var deleted: Bool
        public var updated_ms: Int

        public init(name: String, numbers: [String] = [], deleted: Bool = false, updated_ms: Int) {
            self.name = name
            self.numbers = numbers
            self.deleted = deleted
            self.updated_ms = updated_ms
        }

        /// Общий номер - тот же человек; разные номера у обоих - разные, даже с одним именем; иначе по имени.
        public func same(_ o: Member) -> Bool {
            let a = Set(numbers.map(Topic.digits)), b = Set(o.numbers.map(Topic.digits))
            if !a.isDisjoint(with: b) { return true }
            if !a.isEmpty && !b.isEmpty { return false }
            return !name.isEmpty && !o.name.isEmpty && Glossary.samePerson(name, o.name)
        }
    }

    public init(id: String = Topic.newID(), name: String, people: [Member] = [], archived: Bool = false,
                deleted: Bool = false, updated_ms: Int) {
        self.id = id
        self.name = name
        self.people = people
        self.archived = archived
        self.deleted = deleted
        self.updated_ms = updated_ms
    }

    public var active: [Member] { people.filter { !$0.deleted } }

    /// Люди записи, которых добавить в тему при привязке: только новые и названные именем или номером.
    /// Убранного из темы вручную не возвращаем - он остаётся в people с пометкой deleted.
    public func newcomers(_ members: [Member]) -> [Member] {
        members.filter { m in
            (!m.name.isEmpty || !m.numbers.isEmpty) && !Self.unnamedVoice(m.name) && !people.contains { $0.same(m) }
        }
    }

    static func unnamedVoice(_ name: String) -> Bool {
        let w = name.lowercased().split(separator: " ")
        return w.count == 2 && w[0] == "голос" && Int(w[1]) != nil
    }

    /// Когда тема менялась вместе с людьми: по этому времени она уходит на телефон.
    public var changed_ms: Int { max(updated_ms, people.map(\.updated_ms).max() ?? 0) }

    public static func newID() -> String {
        "t-" + (0..<6).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    /// Последние 10 цифр: +7 и 8 в начале номера не важны.
    static func digits(_ number: String) -> String {
        String(number.filter(\.isNumber).suffix(10))
    }

    /// Та же тема с двух устройств: имя, архив и удаление - по более позднему изменению, при равенстве
    /// побеждает удаление; люди сливаются по одному, так же.
    public static func merge(_ a: Topic, _ b: Topic) -> Topic {
        var out = a.updated_ms > b.updated_ms || a.updated_ms == b.updated_ms && a.deleted ? a : b
        out.updated_ms = max(a.updated_ms, b.updated_ms)
        var people = a.people
        for m in b.people {
            guard let i = people.firstIndex(where: { $0.same(m) }) else {
                people.append(m)
                continue
            }
            let p = people[i]
            var won = m.updated_ms > p.updated_ms || m.updated_ms == p.updated_ms && m.deleted ? m : p
            won.numbers = Array(Set(p.numbers + m.numbers)).sorted()
            if won.name.isEmpty { won.name = m.name.isEmpty ? p.name : m.name }
            people[i] = won
        }
        out.people = people
        return out
    }

    /// Списки тем с двух устройств: по id, каждая через merge.
    public static func merge(_ mine: [Topic], _ incoming: [Topic]) -> [Topic] {
        var out = mine
        for t in incoming {
            if let i = out.firstIndex(where: { $0.id == t.id }) {
                out[i] = merge(out[i], t)
            } else {
                out.append(t)
            }
        }
        return out
    }

    /// Основы слов от пяти букв с частотой: короткие слова в разговоре почти все служебные.
    public static func terms(_ text: String) -> [String: Int] {
        var counts: [String: Int] = [:]
        for w in Stemmer.words(text) where w.count >= 5 && w.allSatisfy(\.isLetter) { counts[Stemmer.russian(w), default: 0] += 1 }
        return counts
    }

    /// Косинус tf-idf двух наборов основ; df - в скольких из count записей встречается основа.
    public static func similarity(_ a: [String: Int], _ b: [String: Int], df: [String: Int], count: Int) -> Double {
        func vector(_ t: [String: Int]) -> [String: Double] {
            var v: [String: Double] = [:]
            for (k, c) in t { if let d = df[k], d < count { v[k] = (1 + log(Double(c))) * log(Double(count) / Double(d)) } }
            let norm = v.values.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return norm > 0 ? v.mapValues { $0 / norm } : v
        }
        let va = vector(a), vb = vector(b)
        return va.reduce(0) { $0 + $1.value * (vb[$1.key] ?? 0) }
    }

    /// Тема, названная в вопросе ("что решили по гарантии"): все слова названия есть в вопросе в любой форме;
    /// из подходящих - с самым длинным названием. Удалённые не ищутся.
    public static func named(in question: String, _ topics: [Topic]) -> Topic? {
        let asked = Set(Stemmer.words(question).map(Stemmer.russian))
        return topics.filter { !$0.deleted }.compactMap { t -> (Topic, Int)? in
            let need = Stemmer.words(t.name).map(Stemmer.russian)
            return !need.isEmpty && need.allSatisfy(asked.contains) ? (t, need.count) : nil
        }.max { $0.1 < $1.1 }?.0
    }

    /// Тема для записи по людям: больше всего общих людей, при равенстве - менявшаяся позже. Архивные
    /// и удалённые не предлагаются; без общих людей - nil.
    public static func suggest(_ topics: [Topic], for people: [Member]) -> Topic? {
        byPeople(topics, for: people).first
    }

    /// Все темы с наибольшим числом общих людей, менявшиеся позже - первыми.
    public static func byPeople(_ topics: [Topic], for people: [Member]) -> [Topic] {
        let scored = topics.filter { !$0.archived && !$0.deleted }.map { t in
            (t, people.filter { p in t.active.contains { $0.same(p) } }.count)
        }
        guard let top = scored.map(\.1).max(), top > 0 else { return [] }
        return scored.filter { $0.1 == top }.map(\.0).sorted { $0.changed_ms > $1.changed_ms }
    }
}

/// Разделы выжимки записи: "## Договорились", "## Не решили" и другие.
public enum Summary {
    /// Строки раздела `## title` до следующего заголовка: без пустых, без маркеров списка и без "Ничего конкретного".
    public static func section(_ text: String, _ title: String) -> [String] {
        var out: [String] = []
        var inside = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                inside = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).lowercased() == title.lowercased()
                continue
            }
            guard inside else { continue }
            let item = line.replacingOccurrences(of: #"^([-*•]|\d+[.)])\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if item.isEmpty || item.lowercased().hasPrefix("ничего конкретного") { continue }
            out.append(item)
        }
        return out
    }
}
