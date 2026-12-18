import Foundation

/// Склейка двух прогонов GigaAM: слова от модели без пунктуации (она слышит больше, особенно речь внахлёст),
/// знаки, заглавные и цифры - от модели с пунктуацией. Замер на 63 спорных местах с ответами пользователя:
/// без пунктуации 29 верных, с пунктуацией 21, склейка - как без пунктуации, но читается как с ней.
public enum Punctuate {
    public static func merge(punct: String, plain: String) -> String {
        marked(punct: punct, plain: plain).text
    }

    /// Склейка и места, где модели услышали разные слова: "взятое / другое", как у голосования.
    public static func marked(punct: String, plain: String) -> (text: String, unsure: [String]) {
        let pw = punct.split(whereSeparator: \.isWhitespace).map(String.init)
        let qw = plain.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !qw.isEmpty else { return (punct, []) }
        guard !pw.isEmpty else { return (plain, []) }
        // Слово может дать несколько токенов ("4200" -> "четыре тысячи двести"): выравниваем токены, помня хозяина.
        var pt: [String] = [], pOwner: [Int] = []
        for (k, w) in pw.enumerated() { for t in tokens(w) { pt.append(t); pOwner.append(k) } }
        var qt: [String] = [], qOwner: [Int] = []
        for (k, w) in qw.enumerated() { for t in tokens(w) { qt.append(t); qOwner.append(k) } }
        // Слитно или раздельно ("также" и "так же", "ввиду" и "в виду") - не другое слово: пишется как с пунктуацией.
        split(&qt, &qOwner, by: pt)
        split(&pt, &pOwner, by: qt)

        // Для каждого слова с пунктуацией: все ли его токены совпали и какие слова без пунктуации стоят на его месте.
        var matched = Array(repeating: true, count: pw.count)
        var hasTokens = Array(repeating: false, count: pw.count)
        var under = Array(repeating: [Int](), count: pw.count)
        // Слова без пунктуации, которых нет у другой модели, - вставки перед словом k (pw.count - в конце).
        var inserts = Array(repeating: [Int](), count: pw.count + 1)
        var lastOwner = -1
        for op in Vote.align(pt, qt) {
            if let p = op.p {
                let k = pOwner[p]
                hasTokens[k] = true
                lastOwner = k
                if let h = op.h {
                    if pt[p] != qt[h] { matched[k] = false }
                    if under[k].last != qOwner[h] { under[k].append(qOwner[h]) }
                } else {
                    matched[k] = false
                }
            } else if let h = op.h {
                let at = lastOwner + 1
                if inserts[at].last != qOwner[h] && !under.contains(where: { $0.contains(qOwner[h]) }) { inserts[at].append(qOwner[h]) }
            }
        }

        var out: [String] = []
        var unsure: [String] = []
        // Выкинули первое слово фразы: заглавную получит следующее.
        var capNext = false
        func emit(_ words: [String]) {
            var words = words
            if capNext, let f = words.first {
                words[0] = f.prefix(1).uppercased() + f.dropFirst()
                capNext = false
            }
            out += words
        }
        for k in 0...pw.count {
            emit(inserts[k].map { qw[$0] })
            guard k < pw.count else { break }
            let w = pw[k]
            if !hasTokens[k] || matched[k] {
                emit([w])
            } else if under[k].isEmpty {
                // Слово слышала только модель с пунктуацией: выкидываем, конец фразы переносим на предыдущее.
                if let tail = trailing(w), let last = out.last, trailing(last) == nil { out[out.count - 1] = last + tail }
                if w.first?.isUppercase == true { capNext = true }
            } else {
                var words = under[k].map { qw[$0] }
                unsure.append(words.map(Vote.norm).joined(separator: " ") + " / " + Vote.norm(w))
                if w.first?.isUppercase == true, let f = words.first { words[0] = f.prefix(1).uppercased() + f.dropFirst() }
                if let tail = trailing(w), let l = words.last, trailing(l) == nil { words[words.count - 1] = l + tail }
                emit(words)
            }
        }
        return (out.joined(separator: " "), unsure)
    }

    /// Токен, который у другого прогона записан двумя соседними, делится на эти два с тем же хозяином.
    private static func split(_ tokens: inout [String], _ owner: inout [Int], by other: [String]) {
        var halves: [String: (String, String)] = [:]
        for (a, b) in zip(other, other.dropFirst()) where halves[a + b] == nil { halves[a + b] = (a, b) }
        var i = 0
        while i < tokens.count {
            if let (a, b) = halves[tokens[i]], !other.contains(tokens[i]) {
                tokens.replaceSubrange(i...i, with: [a, b])
                owner.insert(owner[i], at: i)
                i += 2
            } else {
                i += 1
            }
        }
    }

    /// Нормализованные токены слова: без регистра и знаков, ё как е, числа словами.
    static func tokens(_ w: String) -> [String] {
        let n = Vote.norm(w)
        guard !n.isEmpty else { return [] }
        var out: [String] = []
        for part in n.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            if part.allSatisfy(\.isNumber), let v = Int(part), let s = spell.string(from: NSNumber(value: v)) {
                out += s.split(separator: " ").map { String($0).replacingOccurrences(of: "ё", with: "е") }
            } else {
                out.append(String(part))
            }
        }
        if w.contains("%") { out.append("процентов") }
        return out
    }

    nonisolated(unsafe) private static let spell: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.numberStyle = .spellOut
        return f
    }()

    private static func trailing(_ w: String) -> String? {
        let tail = w.reversed().prefix { ".,!?:;…»\")".contains($0) }
        return tail.isEmpty ? nil : String(tail.reversed())
    }
}
