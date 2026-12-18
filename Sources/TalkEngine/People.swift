import Foundation
import TalkCore

/// Человек, с которым разговаривали: собран из имён голосов в записях и номеров звонков.
public struct Person: Codable, Sendable, Identifiable, Equatable {
    public var name: String
    public var numbers: [String]
    /// Записи с этим человеком, свежие сверху.
    public var records: [String]
    public var last: Date
    /// Сколько всего длились разговоры с ним.
    public var seconds: Double
    /// Что он обещал и что обещали ему (обещания "я" из разговоров с ним).
    public var theirs: [Ref]
    public var mine: [Ref]
    /// Когда разговаривали, по возрастанию.
    public var dates: [Date] = []
    /// Сколько говорил я и сколько он, секунд, по всем разговорам с раздельными голосами.
    public var myTalk: Double = 0
    public var theirTalk: Double = 0

    public var id: String { name }

    /// Обещание с записью, откуда оно.
    public struct Ref: Codable, Sendable, Equatable {
        public var record: String
        public var promise: Promise
    }
}

/// Записная книжка: номер -> имя. Заполняется сама, когда в звонке с номера назван голос собеседника.
public final class Contacts: Sendable {
    private let file: URL
    private let map: Shared<[String: String]>

    public init(file: URL) {
        self.file = file
        map = Shared((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:])
    }

    public var all: [String: String] { map.value }

    public func name(_ number: String) -> String? { map.value[number] }

    public func set(_ number: String, _ name: String?) {
        map.withLock { $0[number] = name?.isEmpty == false ? name : nil }
        try? JSONEncoder().encode(map.value).save(to: file)
    }
}

public enum People {
    /// Своё имя и метки, которыми в записях обозначен сам пользователь.
    public static func isSelf(_ name: String, selfName: String) -> Bool {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        return n == "я" || (!selfName.isEmpty && n == selfName.lowercased().trimmingCharacters(in: .whitespaces))
    }

    /// Похоже, один человек под двумя именами: "Людмила" и "Людмила Work". Тёзки с разными номерами не в счёт,
    /// решает человек. Первым идёт имя, у которого больше разговоров: к нему и предлагается собрать.
    public static func twins(_ people: [Person], apart: Set<String>) -> [(String, String)] {
        var out: [(String, String)] = []
        for (i, p) in people.enumerated() {
            for q in people[(i + 1)...] where Glossary.key(p.name) != Glossary.key(q.name) && Glossary.samePerson(p.name, q.name) {
                if !p.numbers.isEmpty, !q.numbers.isEmpty, Set(p.numbers).isDisjoint(with: q.numbers) { continue }
                guard !apart.contains(pair(p.name, q.name)) else { continue }
                out.append(p.records.count >= q.records.count ? (p.name, q.name) : (q.name, p.name))
            }
        }
        return out
    }

    /// Пара имён без порядка: так помнится "это разные люди".
    public static func pair(_ a: String, _ b: String) -> String {
        [Glossary.key(a), Glossary.key(b)].sorted().joined(separator: "|")
    }

    /// Собеседники записи: имена голосов (кроме себя) и контакт по номеру звонка.
    public static func participants(_ r: RecordCard, contacts: [String: String], selfName: String) -> [String] {
        var out: [String] = []
        for name in r.names.values + (r.people ?? []) where !isSelf(name, selfName: selfName) && !out.contains(where: { Glossary.samePerson($0, name) }) {
            out.append(name)
        }
        if let number = r.meta?.number, !number.isEmpty {
            let who = contacts[number] ?? number
            if !out.contains(who) && !isSelf(who, selfName: selfName) {
                // Звонок вдвоём: если голос собеседника назван, номер - тот же человек, отдельной карточки не нужно.
                if out.count == 1 && contacts[number] == nil {
                    return out
                }
                out.append(who)
            }
        }
        return out
    }

    /// Номер звонка, у которого назван ровно один собеседник: такой номер можно записать за ним.
    public static func numberLinks(_ records: [RecordCard], selfName: String) -> [String: String] {
        var out: [String: String] = [:]
        for r in records {
            guard let number = r.meta?.number, !number.isEmpty else { continue }
            let named = Set(r.names.values.filter { !isSelf($0, selfName: selfName) })
            if named.count == 1 { out[number] = named.first }
        }
        return out
    }

    /// Все люди по записям, кто разговаривал недавно - сверху.
    public static func build(_ records: [RecordCard], contacts: [String: String], selfName: String) -> [Person] {
        var byName: [String: Person] = [:]
        for r in records where r.status == .done {
            let people = participants(r, contacts: contacts, selfName: selfName)
            for name in people {
                var p = byName[name] ?? Person(name: name, numbers: [], records: [], last: .distantPast, seconds: 0, theirs: [], mine: [])
                p.records.append(r.id)
                p.last = max(p.last, r.recorded)
                p.seconds += r.duration ?? 0
                p.dates.append(r.recorded)
                for t in r.talk {
                    let who = r.names[t.speaker].flatMap { $0.isEmpty ? nil : $0 } ?? t.speaker
                    if isSelf(who, selfName: selfName) {
                        p.myTalk += t.seconds
                    } else if who == name || (people.count == 1 && !who.isEmpty) {
                        p.theirTalk += t.seconds
                    }
                }
                if let n = r.meta?.number, (contacts[n] ?? n) == name || people.count == 1, !p.numbers.contains(n) {
                    p.numbers.append(n)
                }
                for promise in r.promises ?? [] where promise.state != "rejected" {
                    // Обещание могли выписать до того, как голос назвали: метку - в имя.
                    let who = Voices.speaker(promise.who, r.names)
                    if isSelf(who, selfName: selfName) {
                        p.mine.append(Person.Ref(record: r.id, promise: promise))
                    } else if matches(who, name) || (people.count == 1 && !who.isEmpty) {
                        p.theirs.append(Person.Ref(record: r.id, promise: promise))
                    }
                }
                byName[name] = p
            }
        }
        let order = Dictionary(records.map { ($0.id, $0.recorded) }, uniquingKeysWith: { a, _ in a })
        return byName.values.map { p in
            var p = p
            p.records.sort { (order[$0] ?? .distantPast) > (order[$1] ?? .distantPast) }
            p.dates.sort()
            return p
        }.sorted { $0.last != $1.last ? $0.last > $1.last : $0.name < $1.name }
    }

    /// "Глеб" в обещании совпадает с "Глеб Соколов" и наоборот, без учёта регистра и падежного хвоста.
    static func matches(_ who: String, _ name: String) -> Bool {
        let a = who.lowercased(), b = name.lowercased()
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a.contains(b) || b.contains(a) { return true }
        let first = { (s: String) in String(s.split(separator: " ").first ?? "").prefix(4) }
        return first(a).count >= 3 && first(a) == first(b)
    }
}

/// Ритм разговоров с человеком: как часто обычно говорите и не пропал ли он.
public struct Rhythm: Equatable, Sendable {
    /// Обычный промежуток между разговорами, дней (медиана).
    public var usualDays: Double
    /// Сколько дней с последнего разговора.
    public var sinceDays: Double
    /// Пауза заметно длиннее обычной: пора связаться.
    public var overdue: Bool

    /// Ритм виден от трёх разговоров в разные дни; разговоры одного дня считаются одним.
    public static func of(_ dates: [Date], now: Date = Date()) -> Rhythm? {
        let cal = Calendar.current
        let days = Array(Set(dates.map { cal.startOfDay(for: $0) })).sorted()
        guard days.count >= 3, let last = days.last else { return nil }
        let gaps = zip(days, days.dropFirst()).map { $1.timeIntervalSince($0) / 86400 }.sorted()
        let usual = gaps[gaps.count / 2]
        let since = now.timeIntervalSince(last) / 86400
        // Вдвое дольше обычного и не меньше недели: иначе ежедневные созвоны "пропадали" бы за выходные.
        return Rhythm(usualDays: usual, sinceDays: since, overdue: since > max(usual * 2, 7))
    }

    /// "раз в неделю", "раз в 3 дня", "раз в месяц".
    public var usualText: String {
        switch usualDays {
        case ..<1.5: return "каждый день"
        case ..<6: return "раз в \(Int(usualDays.rounded())) дня"
        case ..<10: return "раз в неделю"
        case ..<18: return "раз в две недели"
        case ..<45: return "раз в месяц"
        default: return "раз в \(Int((usualDays / 30).rounded())) мес."
        }
    }
}

extension People {
    /// Открытые дела из любых разговоров, которые касаются человека: "передам Паше", "уточню у Гены".
    public static func about(_ name: String, in cards: [RecordCard]) -> [Person.Ref] {
        cards.flatMap { c in
            (c.promises ?? []).filter { p in !p.done && p.state != "rejected" && p.about.map { Glossary.sameName($0, name) } == true }
                .map { Person.Ref(record: c.id, promise: $0) }
        }
    }
}

extension Engine {
    /// Человек под другим именем везде: голоса, участники и дела записей, контакты, книга голосов, темы, задачи
    /// и переписки. Имя, которое уже есть, соединяет двоих в одного.
    public func renamePerson(_ old: String, to new: String, at: Date = Date()) throws {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != old else { return }
        let same = { (s: String) in !s.isEmpty && Glossary.key(s) == Glossary.key(old) }
        for card in store.cards() + store.trash() {
            let hit = card.names.values.contains(where: same) || (card.people ?? []).contains(where: same)
                || (card.promises ?? []).contains { same($0.who) || $0.about.map(same) == true } || card.chat.map { same($0.who) } == true
            guard hit else { continue }
            try update(card.id) { r in
                for (label, n) in r.names where same(n) { r.names[label] = new }
                for i in r.people.indices where same(r.people[i].name) && !r.people[i].deleted {
                    r.people[i].deleted = true
                    r.people[i].updated = at
                }
                if let i = r.people.firstIndex(where: { $0.name == new }) {
                    r.people[i].deleted = false
                    r.people[i].updated = at
                } else if card.people?.contains(where: same) == true {
                    r.people.append(Participant(name: new, updated: at))
                }
                for i in (r.promises ?? []).indices {
                    if same(r.promises![i].who) { r.promises![i].who = new }
                    if r.promises![i].about.map(same) == true { r.promises![i].about = new }
                }
                if let c = r.chat, same(c.who) { r.chat?.who = new }
            }
        }
        for (number, name) in contacts.all where same(name) { contacts.set(number, new) }
        voices.rename(old, to: new)
        if !new.hasPrefix("+"), !People.isSelf(new, selfName: me.value) {
            words.add(Glossary.entries(name: new, source: "voice", at: WordBook.now))
        }
        let ms = Self.ms(at)
        for t in topics.all where !t.deleted && t.people.contains(where: { !$0.deleted && same($0.name) }) {
            topics.edit(t.id) { t in
                let olds = t.people.indices.filter { !t.people[$0].deleted && same(t.people[$0].name) }
                let numbers = olds.flatMap { t.people[$0].numbers }
                // Правка позже всех прежних: при слиянии на другом устройстве она побеждает, ничья ушла бы удалению.
                let stamp = max(ms, (t.people.map(\.updated_ms).max() ?? 0) + 1)
                if let e = t.people.firstIndex(where: { !$0.deleted && $0.name == new }) {
                    for i in olds {
                        t.people[i].deleted = true
                        t.people[i].updated_ms = stamp
                    }
                    t.people[e].numbers = Array(Set(t.people[e].numbers + numbers)).sorted()
                    t.people[e].updated_ms = stamp + 1
                } else if let first = olds.first {
                    // Переименование на месте: другое устройство узнает участника по номеру или имени и возьмёт новое.
                    let was = t.people[first]
                    for i in olds.dropFirst() {
                        t.people[i].deleted = true
                        t.people[i].updated_ms = stamp
                    }
                    t.people[first].name = new
                    t.people[first].numbers = Array(Set(numbers)).sorted()
                    t.people[first].updated_ms = stamp + 1
                    if was.numbers.isEmpty && !Glossary.samePerson(was.name, new) {
                        t.people.append(Topic.Member(name: was.name, deleted: true, updated_ms: stamp))
                    }
                }
                t.updated_ms = max(t.updated_ms, stamp + 1)
            }
        }
        var todosChanged = false
        for t in todos.all where !t.deleted && t.person.map({ same($0.name) }) == true {
            todos.edit(t.id, [.person], at: at) { $0.person?.name = new }
            todosChanged = true
        }
        if todosChanged { bus.publish(Event(kind: .todos)) }
        for c in chats.all where c.names.values.contains(where: same) {
            chats.change(c.id) { info in
                for (from, n) in info?.names ?? [:] where same(n) { info?.names[from] = new }
            }
            writeChatTexts(c.id)
        }
        bus.publish(Event(kind: .chats))
    }
}
