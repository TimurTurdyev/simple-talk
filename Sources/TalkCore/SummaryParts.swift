import Foundation

extension Summary {
    /// Встреча от 25 минут пишется по частям около 15 минут: в один проход модель на длинных встречах теряет
    /// нить, и списки превращаются в опись. Списки частей сводятся без модели.
    public static let partsFrom = 25 * 60.0
    static let partLength = 15 * 60.0
    /// Граница части - самая долгая пауза не дальше трёх минут от расчётного места.
    static let partSearch = 180.0
    /// Списки, которые сводятся между частями, по порядку вывода.
    static let lists = ["Договорились", "Решили не делать", "Не решили"]
    /// Пункты двух частей об одном предмете: сходство кусочков слов не ниже этого.
    static let same = 0.45
    static let longest = 300

    public struct Part: Sendable {
        public var from: Double
        public var to: Double
        public var segs: [Seg]
    }

    /// Границы частей по времени; короткий разговор - без границ.
    public static func cuts(_ segs: [Seg], duration: Double) -> [Double] {
        guard duration >= partsFrom, let end = segs.last?.end else { return [] }
        var borders: [Double] = []
        var target = partLength
        while target < end - partLength / 3 {
            var best = target, gap = -1.0
            for (a, b) in zip(segs, segs.dropFirst()) where abs(b.start - target) <= partSearch && b.start - a.end > gap {
                (best, gap) = (b.start, b.start - a.end)
            }
            borders.append(best)
            target = best + partLength
        }
        return borders
    }

    /// Куски расшифровки по частям; короткий разговор - одна часть целиком.
    public static func parts(_ segs: [Seg], duration: Double) -> [Part] {
        let spoken = segs.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let borders = cuts(spoken, duration: duration)
        guard !borders.isEmpty else { return [Part(from: 0, to: duration, segs: segs)] }
        let edges = [0.0] + borders + [(spoken.last?.end ?? duration) + 1]
        return zip(edges, edges.dropFirst()).map { lo, hi in Part(from: lo, to: hi, segs: spoken.filter { lo <= $0.start && $0.start < hi }) }
    }

    /// Разделы выжимки по порядку: заголовок без решёток и строки до следующего заголовка.
    public static func sections(_ text: String) -> [(title: String, lines: [String])] {
        var out: [(title: String, lines: [String])] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                out.append((line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces), []))
            } else if !out.isEmpty {
                out[out.count - 1].lines.append(line)
            }
        }
        return out
    }

    /// Строка, которой модель заполнила раздел вместо пропуска: "нет", "не обсуждали", "нет конкретных решений".
    static func placeholder(_ item: String) -> Bool {
        let l = item.lowercased()
        return ["нет", "не было", "не упоминал", "не обсуждал", "прямых отказов нет", "отказов не было", "нет прямого отказа",
                "нет конкретных", "ничего не решили"].contains { l.hasPrefix($0) }
    }

    /// Списки частей, сведённые в один. Пункты об одном предмете (из одной части в группу не больше одного)
    /// склеиваются, и остаётся пункт поздней части с её разделом: если передумали, так и кончилось.
    public static func merge(_ parts: [String]) -> [(title: String, items: [String])] {
        struct Item { let part: Int; let title: String; let text: String }
        var pool: [Item] = []
        for (k, p) in parts.enumerated() {
            for title in lists {
                for t in section(p, title) where !placeholder(t) { pool.append(Item(part: k, title: title, text: t)) }
            }
        }
        let w = tfidf(pool.map { grams($0.text.trimmingCharacters(in: CharacterSet(charactersIn: " ."))) })
        var pairs: [(Double, Int, Int)] = []
        for i in pool.indices {
            for j in pool.indices where j > i && pool[i].part != pool[j].part {
                let s = dot(w[i], w[j])
                if s >= same { pairs.append((s, i, j)) }
            }
        }
        // Самые похожие пары первыми, чтобы сильную пару не разбила слабая, пришедшая раньше.
        pairs.sort { ($0.0, $0.1, $0.2) > ($1.0, $1.1, $1.2) }
        var groups: [[Int]] = []
        var at: [Int: Int] = [:]
        for (_, i, j) in pairs {
            switch (at[i], at[j]) {
            case (nil, nil):
                groups.append([i, j])
                at[i] = groups.count - 1
                at[j] = groups.count - 1
            case (let g?, nil) where !groups[g].contains(where: { pool[$0].part == pool[j].part }):
                groups[g].append(j)
                at[j] = g
            case (nil, let g?) where !groups[g].contains(where: { pool[$0].part == pool[i].part }):
                groups[g].append(i)
                at[i] = g
            default:
                break
            }
        }
        for i in pool.indices where at[i] == nil { groups.append([i]) }
        var out = lists.map { (title: $0, items: [String]()) }
        for g in groups {
            let last = pool[g.max { pool[$0].part < pool[$1].part }!]
            out[lists.firstIndex(of: last.title)!].items.append(last.text)
        }
        return out.filter { !$0.items.isEmpty }
    }

    /// Пункты списков по времени, когда прозвучали; без найденного места - в конце, как были.
    public static func ordered(_ items: [String], times: [String: Double]) -> [String] {
        items.enumerated().sorted { a, b in
            switch (times[a.element], times[b.element]) {
            case (let x?, let y?): return x != y ? x < y : a.offset < b.offset
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// Строки раздела одним абзацем.
    static func paragraph(_ text: String, _ title: String) -> String {
        (sections(text).first { $0.title == title }?.lines ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Что модель получает для "Коротко" всего разговора: строки "Коротко" частей по порядку, без заголовков частей.
    public static func shortPrompt(_ texts: [String]) -> String {
        texts.map { paragraph($0, "Коротко") }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Итоговая выжимка: "Коротко" от модели (или первой части, если модель его не написала), пересказы частей
    /// абзацами с временем начала отрезка - модель, сводя их, обобщает и путает места, - списки по времени и цифры
    /// всех частей.
    public static func join(short: String, parts: [Part], texts: [String], lists: [(title: String, items: [String])],
                            times: [String: Double]) -> String {
        var head = sections(short).isEmpty ? short.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            : paragraph(short, "Коротко")
        if head.trimmingCharacters(in: .whitespaces).isEmpty, let first = texts.first { head = paragraph(first, "Коротко") }
        let retold = zip(parts, texts).compactMap { part, text -> String? in
            let p = paragraph(text, "Пересказ")
            return p.isEmpty ? nil : "[\(Format.clock(part.from))] \(p)"
        }
        var out = ["## Коротко\n" + head.trimmingCharacters(in: .whitespaces)]
        if !retold.isEmpty { out.append("## Пересказ\n" + retold.joined(separator: "\n\n")) }
        out += lists.map { l in "## \(l.title)\n" + ordered(l.items, times: times).map { "- \($0)" }.joined(separator: "\n") }
        let numbers = texts.flatMap { section($0, "Цифры") }.filter { $0.count <= longest }
        if !numbers.isEmpty { out.append("## Цифры\n" + numbers.map { "- \($0)" }.joined(separator: "\n")) }
        return out.joined(separator: "\n\n")
    }
}
