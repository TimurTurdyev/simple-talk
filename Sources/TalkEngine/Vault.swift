import Foundation
import TalkCore

/// Выгрузка в папку заметок (Obsidian и подобные): разговор - markdown-файл, у людей свои страницы со ссылками [[Имя]].
/// Пишет только изменившиеся файлы и удаляет только свои: созданные файлы с версией записи лежат в .simple-talk.json,
/// поэтому страница разговора пересобирается, только когда запись поменялась.
public struct Vault: Sendable {
    public let folder: URL
    static let stateFile = ".simple-talk.json"

    public init(folder: URL) {
        self.folder = folder
    }

    /// Имя файла без символов, которые не любят файловые системы и ссылки Obsidian.
    public static func safe(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|#^[]")
        return String(s.unicodeScalars.map { bad.contains($0) ? "-" : Character($0) }).trimmingCharacters(in: .whitespaces)
    }

    static func day(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// Имя страницы разговора: дата и название - сортируется по времени и читается в ссылках.
    static func page(_ r: RecordCard) -> String {
        safe("\(day(r.recorded)) \(r.title)")
    }

    /// Собеседники разговора для ссылок: названные голоса, кроме себя.
    static func people(_ names: [String: String], selfName: String) -> [String] {
        var seen = Set<String>()
        return names.values.filter { !People.isSelf($0, selfName: selfName) && seen.insert($0).inserted }.sorted()
    }

    static func markdown(_ r: Record, selfName: String) -> String {
        let v = r.view
        let who = people(r.names, selfName: selfName)
        var b = "---\n"
        b += "date: \(day(r.recorded))T\(Format.time(r.recorded))\n"
        b += "duration: \(Int(v.duration))\n"
        if !who.isEmpty { b += "people: [\(who.map { "\"[[\($0)]]\"" }.joined(separator: ", "))]\n" }
        b += "source: simple-talk\nid: \(r.id)\n---\n\n"
        b += "# \(r.title)\n\n"
        b += "\(Format.dateTime(r.recorded)) · \(Format.clock(v.duration))"
        b += who.isEmpty ? "\n\n" : " · " + who.map { "[[\($0)]]" }.joined(separator: ", ") + "\n\n"

        let summary = v.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            // Заголовки выжимки на уровень ниже, чтобы не спорить с заголовком страницы.
            b += "## Выжимка\n\n" + summary.replacingOccurrences(of: "\n## ", with: "\n### ").replacingOccurrences(of: "^## ", with: "### ", options: .regularExpression) + "\n\n"
        }
        if let promises = r.promises, !promises.isEmpty {
            b += "## Обещания\n\n"
            for p in promises {
                let name = Voices.speaker(p.who, r.names)
                let whoP = p.who.isEmpty ? "" : (People.isSelf(name, selfName: selfName) ? "Я" : name) + ": "
                var line = "- [\(p.done ? "x" : " ")] \(whoP)\(p.what)"
                if !p.dueWords.isEmpty { line += " (\(p.dueWords))" }
                // Формат поля срока понимают плагины Tasks и Dataview.
                if let d = p.dueDate(said: r.recorded) { line += " [due:: \(day(d))]" }
                b += line + " - \(Format.clock(p.at))\n"
            }
            b += "\n"
        }
        if !r.notes.isEmpty {
            b += "## Заметки\n\n"
            for n in r.notes {
                b += "- " + (n.at.map { "\(Format.clock($0)) " } ?? "") + n.text + "\n"
                if let e = n.enhanced, !e.isEmpty { b += "  - \(e)\n" }
            }
            b += "\n"
        }
        b += "## Разговор\n\n"
        for rep in Format.replies(v.segments) {
            b += "**\(Format.clock(rep.start))** " + (rep.speaker.isEmpty ? "" : "**\(rep.speaker):** ") + rep.text + "\n\n"
        }
        return b
    }

    static func personMarkdown(_ p: Person, records: [String: RecordCard], notes: [Todo]) -> String {
        var b = "---\ntype: person\nsource: simple-talk\n---\n\n# \(p.name)\n\n"
        b += "\(p.records.count) \(plural(p.records.count, "разговор", "разговора", "разговоров")) · последний \(Format.dateTime(p.last))"
        if !p.numbers.isEmpty { b += " · " + p.numbers.joined(separator: ", ") }
        b += "\n\n"
        if !notes.isEmpty {
            b += "## Заметки\n\n" + notes.map { "- [\($0.done ? "x" : " ")] \($0.heading)" + ($0.dueOn.map { " (\($0))" } ?? "") + "\n" }.joined() + "\n"
        }
        let open = (p.mine + p.theirs).filter { !$0.promise.done }
        if !open.isEmpty {
            b += "## Открытые обещания\n\n"
            for ref in open {
                guard let r = records[ref.record] else { continue }
                b += "- [ ] \(ref.promise.what)" + (ref.promise.dueWords.isEmpty ? "" : " (\(ref.promise.dueWords))") + " - [[\(page(r))]]\n"
            }
            b += "\n"
        }
        b += "## Разговоры\n\n"
        for id in p.records {
            if let r = records[id] { b += "- [[\(page(r))]]\n" }
        }
        return b
    }

    static func index(_ records: [RecordCard], people: [Person]) -> String {
        var b = "# Simple Talk\n\nРазговоры и люди из Simple Talk. Файлы обновляются сами; правки в них перезапишутся.\n\n"
        if !people.isEmpty { b += "## Люди\n\n" + people.map { "- [[\($0.name)]]\n" }.joined() + "\n" }
        b += "## Разговоры\n\n" + records.map { "- [[\(page($0))]]\n" }.joined()
        return b
    }

    /// Сводит папку к текущему состоянию. stamp - версия записи; load читает запись с текстом, когда страницу надо пересобрать.
    /// Возвращает, сколько файлов записано и удалено.
    @discardableResult
    public func sync(cards: [RecordCard], stamp: (String) -> String?, load: (String) -> Record?, people: [Person],
                     todos: [Todo], selfName: String) throws -> (written: Int, removed: Int) {
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("Разговоры"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appendingPathComponent("Люди"), withIntermediateDirectories: true)
        let stateURL = folder.appendingPathComponent(Self.stateFile)
        let data = try? Data(contentsOf: stateURL)
        // Раньше здесь лежал просто список файлов: тогда версий нет, и всё пересобирается один раз.
        let before = data.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
            ?? Dictionary(uniqueKeysWithValues: (data.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []).map { ($0, "") })

        let done = cards.filter(\.done)
        let byID = Dictionary(done.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var state: [String: String] = [:]
        var written = 0
        func put(_ path: String, _ version: String, _ text: () -> String?) throws {
            state[path] = version
            let url = folder.appendingPathComponent(path)
            if !version.isEmpty, before[path] == version, fm.fileExists(atPath: url.path) { return }
            guard let text = text() else { return }
            if (try? String(contentsOf: url, encoding: .utf8)) == text { return }
            try Data(text.utf8).save(to: url)
            written += 1
        }
        try put("Simple Talk.md", "") { Self.index(done, people: people) }
        for r in done {
            try put("Разговоры/\(Self.page(r)).md", (stamp(r.id) ?? "") + "|" + selfName) { load(r.id).map { Self.markdown($0, selfName: selfName) } }
        }
        for p in people {
            try put("Люди/\(Self.safe(p.name)).md", "") { Self.personMarkdown(p, records: byID, notes: todos.filter { $0.person?.same(Todo.Person(name: p.name, numbers: p.numbers)) == true }) }
        }
        // Удаляем только то, что создали сами и чего больше нет: переименованная запись, убранный человек.
        var removed = 0
        for old in before.keys where state[old] == nil {
            if (try? fm.removeItem(at: folder.appendingPathComponent(old))) != nil { removed += 1 }
        }
        try JSONEncoder().encode(state).save(to: stateURL)
        return (written, removed)
    }
}
