import Foundation

/// Отрывок разговора для поиска по смыслу: несколько соседних реплик с таймкодами.
public struct Passage: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }

    /// Нарезает расшифровку на отрывки до maxChars; соседние отрывки перекрываются одной репликой,
    /// чтобы мысль на стыке не потерялась.
    public static func make(_ t: Transcript, maxChars: Int = 700) -> [Passage] {
        let replies = Format.replies(t.segments)
        var out: [Passage] = []
        var i = 0
        while i < replies.count {
            var j = i
            var text = ""
            while j < replies.count {
                let line = Format.speaker(replies[j].speaker) + replies[j].text
                if !text.isEmpty && text.count + line.count > maxChars { break }
                text += (text.isEmpty ? "" : "\n") + line
                j += 1
            }
            out.append(Passage(start: replies[i].start, end: replies[j - 1].end, text: text))
            if j >= replies.count { break }
            i = max(i + 1, j - 1)
        }
        return out
    }
}

/// Найденный отрывок с тем, откуда он: для подсказки модели и ссылок в ответе.
public struct Source: Codable, Sendable, Equatable {
    public var record: String
    public var title: String
    public var date: Date
    public var passage: Passage

    public init(record: String, title: String, date: Date, passage: Passage) {
        self.record = record
        self.title = title
        self.date = date
        self.passage = passage
    }
}

/// Обещание или задача из разговора.
/// Место в записи, найденное по теме, и дело из него, если оно там прозвучало.
public struct Found: Codable, Sendable, Equatable {
    public var at: Double
    public var quote: String
    public var who: String
    public var what: String
    public var due: String
}

public struct Promise: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var who: String
    public var what: String
    /// Срок словами, как прозвучал: "до пятницы", "завтра"; пусто - без срока.
    public var due: String
    /// Срок, поставленный руками: "yyyy-MM-dd"; "" - срок сняли; nil - срок как прозвучал.
    public var dueOn: String?
    public var dueChanged: Date?
    /// Когда текст дела правили руками.
    public var whatChanged: Date?
    /// Свой текст под делом, дописанный руками; nil - не писали.
    public var body: String?
    public var bodyChanged: Date?
    /// Секунда разговора, где это прозвучало.
    public var at: Double
    public var done: Bool
    /// Когда меняли отметку "сделано": с телефона и с Мака побеждает более поздняя.
    public var doneChanged: Date?
    /// Третий человек, которого дело касается: кому передать, у кого спросить, кому обещано; nil - никого.
    public var about: String?
    /// Пункты, если дело - список: что купить, взять, привезти.
    public var items: [String]?
    /// Предложение модели или решение пользователя: suggested, accepted, rejected; nil у старых записей - suggested.
    public var state: String?
    public var stateChanged: Date?
    /// Внимательная проверка не уверена, что это дело: предложение остаётся, но уходит в свёрнутые.
    public var doubt: Bool?
    /// В более поздней записи той же темы сказано, что это сделано: подсказка, само дело не закрывается.
    public var doneHint: DoneHint?

    /// Нашёл помощник, пользователь ещё не решил; отметка "сделано" решает сама собой.
    public var suggested: Bool { (state ?? "suggested") == "suggested" && !done }

    /// На виду в списках: не отклонено и не свёрнуто внимательной проверкой как сомнительное предложение.
    public var shown: Bool { state != "rejected" && !(suggested && doubt == true) }

    /// Ещё надо сделать: на виду и не отмечено сделанным.
    public var open: Bool { !done && shown }

    /// Что сделать вместе с пунктами списка, одной строкой.
    public var full: String {
        guard let items, !items.isEmpty else { return what }
        return what + ": " + items.joined(separator: ", ")
    }

    public init(id: String, who: String, what: String, due: String = "", at: Double = 0, done: Bool = false) {
        self.id = id
        self.who = who
        self.what = what
        self.due = due
        self.at = at
        self.done = done
    }
}

/// Где сказано, что дело сделано: запись, секунда и фраза из неё.
public struct DoneHint: Codable, Sendable, Equatable {
    public var record: String
    public var at: Double
    public var quote: String
    /// Пользователь ответил "нет": из этой записи больше не предлагать.
    public var dismissed: Bool?

    public init(record: String, at: Double, quote: String) {
        self.record = record
        self.at = at
        self.quote = quote
    }

    /// Показывать: пользователь не отказался, а дело ещё не отмечено сделанным.
    public var open: Bool { dismissed != true }
}

extension Prompts {
    public static let askSystem = PromptTexts.text("askSystem")

    /// Вопрос с источниками: отрывок под номером, откуда он и когда.
    public static func ask(_ question: String, sources: [Source]) -> String {
        var b = ""
        for (i, s) in sources.enumerated() {
            b += "[\(i + 1)] \(s.title), \(Format.dateTime(s.date)), с \(Format.clock(s.passage.start)):\n\(s.passage.text)\n\n"
        }
        return b + "Вопрос: \(question)"
    }

    /// Номера отрывков, на которые сослался ответ, по порядку первого упоминания: [2], [1, 3], [2][3].
    public static func citations(_ answer: String) -> [Int] {
        var out: [Int] = []
        for m in answer.matches(of: /\[([\d,\s]+)\]/) {
            for n in m.1.split(whereSeparator: { $0 == "," || $0 == " " }).compactMap({ Int($0) }) where !out.contains(n) {
                out.append(n)
            }
        }
        return out
    }

    public static let briefSystem = PromptTexts.text("briefSystem")

    public static let weekSystem = PromptTexts.text("weekSystem")

    /// Данные для подготовки или итога: выжимки разговоров и открытые обещания.
    public static func digest(_ items: [(title: String, date: Date, summary: String)], open: [String]) -> String {
        var b = ""
        for i in items {
            b += "### \(i.title), \(Format.dateTime(i.date))\n\(i.summary.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
        }
        b += "### Открытые обещания\n" + (open.isEmpty ? "нет" : open.map { "- " + $0 }.joined(separator: "\n"))
        return b
    }

    public static let promisesSystem = PromptTexts.text("promisesSystem")

    /// Текст разговора с таймкодами для выписки обещаний, окнами до maxChars: на длинном тексте целиком
    /// модель теряет детали середины.
    public static func promises(_ segs: [Seg], maxChars: Int = 6000) -> [String] {
        var windows: [String] = []
        var cur = ""
        for r in Format.replies(segs) {
            let line = "[\(Format.clock(r.start))] \(Format.speaker(r.speaker))\(r.text)"
            if !cur.isEmpty && cur.count + line.count > maxChars {
                windows.append(cur)
                cur = ""
            }
            cur += (cur.isEmpty ? "" : "\n") + line
        }
        if !cur.isEmpty { windows.append(cur) }
        return windows
    }

    /// Разбирает ответ модели; лишний текст вокруг массива и кривые записи пропускаются.
    public static func parsePromises(_ answer: String, record: String) -> [Promise] {
        guard let a = answer.firstIndex(of: "["), let b = answer.lastIndex(of: "]"), a < b,
              let data = String(answer[a...b]).data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        var out: [Promise] = []
        for case let item as [String: Any] in items {
            let what = (item["what"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // "Сделать", "поправить" без предмета - не задача; "перезвонить" - задача.
            guard !what.isEmpty, !vague.contains(Vote.norm(what)) else { continue }
            let who = (item["who"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let due = (item["when"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var p = Promise(id: "\(record)-\(out.count)", who: who, what: what, due: due, at: seconds(item["time"] as? String ?? ""))
            let about = (item["about"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            p.about = about.isEmpty ? nil : about
            let items = (item["items"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            p.items = items.isEmpty ? nil : items
            guard !out.contains(where: { same($0, p) }) else { continue }
            out.append(p)
        }
        return out
    }

    /// Второй вопрос по каждой выписанной задаче с окрестностью: первый проход принимает за дела обсуждение
    /// и показ на экране, проверка их отсекает и поправляет исполнителя.
    public static let verifySystem = PromptTexts.text("verifySystem")

    /// Добавка к verifySystem для внимательной проверки по кнопке: действия, которые показывают на экране.
    public static let verifyScreen = PromptTexts.text("verifyScreen")

    /// Окрестность задачи (+-45 с) и сама задача - вопрос для verifySystem.
    public static func verifyAsk(_ segs: [Seg], _ p: Promise) -> String {
        let near = Format.replies(segs).filter { abs($0.start - p.at) <= 45 }
            .map { "[\(Format.clock($0.start))] \(Format.speaker($0.speaker))\($0.text)" }
        return near.joined(separator: "\n") + "\n\nДело [\(Format.clock(p.at))]: \(p.who): \(p.full)"
    }

    /// Ответ проверки: оставить ли задачу и кто взялся; непонятный ответ - nil, такую задачу не оставляем.
    public static func parseVerdict(_ answer: String) -> (keep: Bool, who: String)? {
        guard let a = answer.firstIndex(of: "{"), let b = answer.lastIndex(of: "}"), a < b,
              let data = String(answer[a...b]).data(using: .utf8),
              let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let said = "\(item["commitment"] ?? "")".trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let who = (item["who"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (said.hasPrefix("да"), who)
    }

    /// Сказано ли в новой записи темы, что дело прошлой встречи сделано.
    public static let doneSystem = PromptTexts.text("doneSystem")

    public static func doneAsk(_ segs: [Seg], at: Double, _ p: Promise) -> String {
        let near = Format.replies(segs).filter { abs($0.start - at) <= 45 }
            .map { "[\(Format.clock($0.start))] \(Format.speaker($0.speaker))\($0.text)" }
        return "Дело с прошлой встречи: \(p.who): \(p.full)\n\nКусок новой встречи:\n" + near.joined(separator: "\n")
    }

    public static func parseDone(_ answer: String) -> (done: Bool, quote: String)? {
        guard let a = answer.firstIndex(of: "{"), let b = answer.lastIndex(of: "}"), a < b,
              let data = String(answer[a...b]).data(using: .utf8),
              let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let said = "\(item["done"] ?? "")".trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (said.hasPrefix("да"), (item["quote"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Фраза разговора, откуда взято дело, чтобы решить по нему, не открывая запись: из реплик в 20 секундах
    /// от его места - предложение с наибольшим числом общих с делом основ, при равенстве ближе к месту.
    public static func evidence(_ replies: [Reply], for p: Promise, limit: Int = 220) -> (speaker: String, at: Double, text: String)? {
        let stems = { (t: String) in Set(Stemmer.words(t).filter { $0.count > 2 }.map(Stemmer.russian)) }
        let want = stems(p.full)
        var best: (score: Int, distance: Double, speaker: String, at: Double, text: String)?
        for r in replies where r.start <= p.at + 20 && r.end >= p.at - 20 {
            let distance = r.start <= p.at && p.at <= r.end ? 0 : min(abs(r.start - p.at), abs(r.end - p.at))
            for sentence in sentences(r.text) {
                let got = stems(sentence)
                let score = want.filter { w in got.contains { $0 == w || sameRoot($0, w) } }.count
                if best.map({ score > $0.score || score == $0.score && distance < $0.distance }) ?? true {
                    best = (score, distance, r.speaker, r.start, sentence)
                }
            }
        }
        guard let b = best else { return nil }
        return (b.speaker, b.at, b.text.count > limit ? String(b.text.prefix(limit - 3)) + "..." : b.text)
    }

    /// Снежок режет глагол по-разному: "корректировать" -> "корректирова", "корректируй" -> "корректир".
    /// Одна основа начинается с другой, не короче пяти букв, - то же слово.
    static func sameRoot(_ a: String, _ b: String) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        return short.count >= 5 && long.hasPrefix(short)
    }

    static func sentences(_ text: String) -> [String] {
        var out: [String] = [], cur = ""
        for ch in text {
            if ch.isWhitespace, let last = cur.last, ".!?…".contains(last) {
                out.append(cur)
                cur = ""
            } else if !(ch.isWhitespace && cur.isEmpty) {
                cur.append(ch)
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Где в новой записи скорее всего говорят о деле: реплики с общими основами слов, редкие в записи весят
    /// больше ("гарантия" на встрече про гарантию ничего не говорит); до трёх мест не ближе 45 секунд друг к другу.
    public static func doneSpots(_ replies: [Reply], _ p: Promise, top: Int = 3) -> [Double] {
        let stems = { (t: String) in Set(Stemmer.words(t).filter { $0.count > 2 }.map(Stemmer.russian)) }
        let terms = replies.map { stems($0.text) }
        var df: [String: Int] = [:]
        for t in terms { for k in t { df[k, default: 0] += 1 } }
        let want = stems(p.full), n = Double(replies.count)
        let scored = zip(terms, replies).map { t, r in (want.intersection(t).reduce(0.0) { $0 + log(n / Double(df[$1] ?? 1)) }, r.start) }
            .filter { $0.0 > 0 }.sorted { $0.0 > $1.0 }
        var spots: [Double] = []
        for (_, at) in scored where spots.count < top && spots.allSatisfy({ abs($0 - at) > 45 }) { spots.append(at) }
        return spots
    }

    /// Общая фраза ("можно считать, что готово"), которую модель приложила к нескольким делам сразу: про
    /// конкретное дело она ничего не говорит. На замере три из четырёх ложных "сделано" были такими.
    public static func generalQuotes(_ quotes: [(task: String, quote: String)]) -> Set<Int> {
        let words = quotes.map { Set(Stemmer.words($0.quote)) }
        return Set(quotes.indices.filter { i in
            !words[i].isEmpty && quotes.indices.contains { j in
                j != i && quotes[j].task != quotes[i].task && !words[j].isEmpty
                    && Double(words[i].intersection(words[j]).count) / Double(min(words[i].count, words[j].count)) >= 0.6
            }
        })
    }

    /// Поиск места по теме: участник помнит, что о чём-то договаривались, и хочет найти, где.
    public static let findSystem = PromptTexts.text("findSystem")

    public static func parseFound(_ answer: String) -> [Found] {
        guard let a = answer.firstIndex(of: "["), let b = answer.lastIndex(of: "]"), a < b,
              let data = String(answer[a...b]).data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        let field = { (item: [String: Any], key: String) in (item[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        return items.compactMap { item in
            guard let item = item as? [String: Any] else { return nil }
            let quote = field(item, "quote")
            guard !quote.isEmpty else { return nil }
            return Found(at: seconds(field(item, "time")), quote: quote, who: field(item, "who"), what: field(item, "what"), due: field(item, "when"))
        }
    }

    static let vague: Set<String> = ["сделать", "поправить", "исправить", "доработать", "реализовать", "показать",
                                     "продемонстрировать", "попробовать", "посмотреть", "подумать", "проверить"]

    /// Одно и то же дело, выписанное дважды: тот же исполнитель и почти те же слова рядом по времени или везде.
    public static func same(_ a: Promise, _ b: Promise) -> Bool {
        guard a.who.lowercased() == b.who.lowercased() else { return false }
        let wa = Set(a.what.lowercased().split(separator: " ").map { Vote.norm(String($0)) })
        let wb = Set(b.what.lowercased().split(separator: " ").map { Vote.norm(String($0)) })
        let overlap = Double(wa.intersection(wb).count) / Double(max(1, min(wa.count, wb.count)))
        return overlap >= 1 || (abs(a.at - b.at) <= 30 && overlap >= 0.5)
    }

    /// "12:30" или "1:02:03" -> секунды; непонятное - 0.
    static func seconds(_ clock: String) -> Double {
        let parts = clock.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return 0 }
        return parts.reduce(0) { $0 * 60 + $1! }
    }
}
