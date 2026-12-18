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

/// Место в записи, найденное по теме.
public struct Found: Codable, Sendable, Equatable {
    public var at: Double
    public var quote: String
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

    /// Данные для подготовки или итога: выжимки разговоров и, если есть, свои открытые задачи.
    public static func digest(_ items: [(title: String, date: Date, summary: String)], open: [String]? = nil) -> String {
        var b = ""
        for i in items {
            b += "### \(i.title), \(Format.dateTime(i.date))\n\(i.summary.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
        }
        if let open {
            b += "### Свои открытые задачи\n" + (open.isEmpty ? "нет" : open.map { "- " + $0 }.joined(separator: "\n"))
        }
        return b
    }

    /// Текст разговора с таймкодами окнами до maxChars: на длинном тексте целиком модель теряет детали середины.
    public static func windows(_ segs: [Seg], maxChars: Int = 6000) -> [String] {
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
            return Found(at: seconds(field(item, "time")), quote: quote)
        }
    }

    /// "12:30" или "1:02:03" -> секунды; непонятное - 0.
    static func seconds(_ clock: String) -> Double {
        let parts = clock.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return 0 }
        return parts.reduce(0) { $0 * 60 + $1! }
    }
}
