import Foundation

/// Своя задача-заметка: заголовок, текст, пункты, срок. Общая с телефоном: у каждого поля своё время правки,
/// и при слиянии поле берётся у той стороны, где его правили позже. Удалённая хранится с пометкой.
public struct Todo: Codable, Sendable, Equatable, Identifiable {
    /// Пункт списка с кружком; пункты сливаются по id, у каждого своё время правки.
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var text: String
        public var done: Bool
        public var deleted: Bool
        public var updated_ms: Int

        public init(id: String = UUID().uuidString, text: String, done: Bool = false, deleted: Bool = false, updated_ms: Int) {
            self.id = id
            self.text = text
            self.done = done
            self.deleted = deleted
            self.updated_ms = updated_ms
        }
    }

    /// Человек задачи - как люди в темах: один и тот же по номеру, без номеров - по имени.
    public struct Person: Codable, Sendable, Equatable {
        public var name: String
        public var numbers: [String]

        public init(name: String, numbers: [String] = []) {
            self.name = name
            self.numbers = numbers
        }

        public func same(_ o: Person) -> Bool {
            Topic.Member(name: name, numbers: numbers, updated_ms: 0).same(Topic.Member(name: o.name, numbers: o.numbers, updated_ms: 0))
        }
    }

    /// Поля со своим временем правки. Срок - одно поле: дата и время приезжают из одной правки.
    public enum Field: String, CaseIterable, Sendable {
        case title, body, items, due, done, deleted, pinned, topic, person
    }

    public var id: String
    public var title: String
    public var body: String
    public var items: [Item]
    /// "yyyy-MM-dd" и "HH:mm" в местном времени; время без дня не берётся.
    public var dueOn: String?
    public var dueTime: String?
    public var done: Bool
    public var deleted: Bool
    public var pinned: Bool
    public var topic: String?
    public var person: Person?
    public var created: Date
    /// Время последней правки по полю, мс; поля нет - не правили с создания.
    public var changed: [String: Int]
    /// Откуда задача на Маке: запись и секунда в ней; телефону не уходит.
    public var record: String?
    public var at: Double?

    public init(id: String = UUID().uuidString, title: String, body: String = "", items: [Item] = [], dueOn: String? = nil,
                dueTime: String? = nil, record: String? = nil, at: Double? = nil, created: Date = Date()) {
        self.id = id
        self.title = title
        self.body = body
        self.items = items
        self.dueOn = dueOn
        self.dueTime = dueTime
        done = false
        deleted = false
        pinned = false
        self.created = created
        changed = [:]
        self.record = record
        self.at = at
    }

    enum CodingKeys: String, CodingKey {
        case id, title, body, items, dueOn, dueTime, done, deleted, pinned, topic, person, created, changed, record, at
        // Прежний вид: одна строка и срок словами.
        case text, due
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        created = try c.decode(Date.self, forKey: .created)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? c.decodeIfPresent(String.self, forKey: .text) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        dueOn = try c.decodeIfPresent(String.self, forKey: .dueOn)
        dueTime = try c.decodeIfPresent(String.self, forKey: .dueTime)
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        topic = try c.decodeIfPresent(String.self, forKey: .topic)
        person = try c.decodeIfPresent(Person.self, forKey: .person)
        changed = try c.decodeIfPresent([String: Int].self, forKey: .changed) ?? [:]
        record = try c.decodeIfPresent(String.self, forKey: .record)
        at = try c.decodeIfPresent(Double.self, forKey: .at)
        // Срок словами переводится в день от даты, когда задачу записали; непонятый остаётся в тексте.
        if dueOn == nil, let words = try c.decodeIfPresent(String.self, forKey: .due), !words.isEmpty {
            if let d = DueDate.resolve(words, from: created) {
                dueOn = Self.day.string(from: d)
            } else {
                body = body.isEmpty ? "Срок: \(words)" : body
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(body, forKey: .body)
        try c.encode(items, forKey: .items)
        try c.encodeIfPresent(dueOn, forKey: .dueOn)
        try c.encodeIfPresent(dueTime, forKey: .dueTime)
        try c.encode(done, forKey: .done)
        try c.encode(deleted, forKey: .deleted)
        try c.encode(pinned, forKey: .pinned)
        try c.encodeIfPresent(topic, forKey: .topic)
        try c.encodeIfPresent(person, forKey: .person)
        try c.encode(created, forKey: .created)
        try c.encode(changed, forKey: .changed)
        try c.encodeIfPresent(record, forKey: .record)
        try c.encodeIfPresent(at, forKey: .at)
    }

    public static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Строка в списке: заголовок, у заметки без заголовка - первая строка текста.
    public var heading: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? String(body.split(separator: "\n", omittingEmptySubsequences: true).first ?? "") : t
    }

    /// Вторая строка в списке: текст под заголовком или пункты "2 из 5".
    public var preview: String? {
        let rest = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? body.split(separator: "\n", omittingEmptySubsequences: true).dropFirst().joined(separator: " ") : body
        let live = items.filter { !$0.deleted }
        // Точка в конце текста перед "1 из 2" дала бы "цена 4 200., 1 из 2".
        let text = rest.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
        let parts = [text, live.isEmpty ? "" : "\(live.filter(\.done).count) из \(live.count)"].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// День срока в начале суток.
    public var dueDate: Date? {
        dueOn.flatMap(Self.day.date).map { Calendar.current.startOfDay(for: $0) }
    }

    /// Срок с временем, если оно есть; без времени - начало дня.
    public var dueAt: Date? {
        guard let d = dueDate else { return nil }
        let p = (dueTime ?? "").split(separator: ":").compactMap { Int($0) }
        guard p.count == 2 else { return d }
        return Calendar.current.date(bySettingHour: p[0], minute: p[1], second: 0, of: d)
    }

    /// Когда задача последний раз менялась: по этому времени она уходит в since.
    public var updated_ms: Int {
        max(changed.values.max() ?? 0, items.map(\.updated_ms).max() ?? 0, Int((created.timeIntervalSince1970 * 1000).rounded()))
    }

    /// Правка полей с этой стороны: значение и время правки каждого поля.
    public mutating func edit(_ fields: [Field], at ms: Int, _ change: (inout Todo) -> Void) {
        change(&self)
        for f in fields { changed[f.rawValue] = max(ms, (changed[f.rawValue] ?? 0) + 1) }
    }

    /// Та же задача с двух сторон: каждое поле - от стороны, где его правили позже; при равном времени
    /// удаление побеждает, остальное остаётся как у mine. Пункты - по id, порядок от более поздней правки списка.
    /// Создана - раньше из двух; запись и секунда разговора остаются свои.
    public static func merge(_ mine: Todo, _ theirs: Todo) -> Todo {
        var out = mine
        func later(_ f: Field) -> Bool {
            let a = mine.changed[f.rawValue] ?? 0, b = theirs.changed[f.rawValue] ?? 0
            return b > a || (b == a && f == .deleted && theirs.deleted && !mine.deleted)
        }
        if later(.title) { out.title = theirs.title }
        if later(.body) { out.body = theirs.body }
        if later(.due) {
            out.dueOn = theirs.dueOn
            out.dueTime = theirs.dueTime
        }
        if later(.done) { out.done = theirs.done }
        if later(.deleted) { out.deleted = theirs.deleted }
        if later(.pinned) { out.pinned = theirs.pinned }
        if later(.topic) { out.topic = theirs.topic }
        if later(.person) { out.person = theirs.person }
        out.items = mergeItems(mine.items, theirs.items, theirsOrder: later(.items))
        out.changed = mine.changed.merging(theirs.changed, uniquingKeysWith: max)
        out.created = min(mine.created, theirs.created)
        if out.dueOn == nil { out.dueTime = nil }
        return out
    }

    static func mergeItems(_ mine: [Item], _ theirs: [Item], theirsOrder: Bool) -> [Item] {
        var byID = Dictionary(mine.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for t in theirs {
            guard let m = byID[t.id] else {
                byID[t.id] = t
                continue
            }
            if t.updated_ms > m.updated_ms || (t.updated_ms == m.updated_ms && t.deleted && !m.deleted) { byID[t.id] = t }
        }
        let (first, second) = theirsOrder ? (theirs, mine) : (mine, theirs)
        var order = first.map(\.id)
        for i in second where !order.contains(i.id) { order.append(i.id) }
        return order.compactMap { byID[$0] }
    }
}
