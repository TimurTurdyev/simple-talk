import Foundation

/// Слово итога голосования: сколько моделей за него и что предлагали остальные.
public struct Word: Sendable, Equatable {
    public var text: String
    public var votes: Int
    public var alts: [String] = []
}

/// Голосование нескольких моделей по словам (ROVER).
public enum Vote {
    /// Сводит варианты в один текст. Первый вариант - опорный: к нему выравниваются остальные,
    /// и он решает при равенстве голосов. Слово без большинства остаётся с вариантами как спорное.
    public static func words(_ hyps: [String]) -> [Word] {
        guard let first = hyps.first else { return [] }
        let pivot = first.split(whereSeparator: \.isWhitespace).map(String.init)
        // cols[i] - варианты для слова опоры i, ins[i] - вставки перед ним (ins[pivot.count] - в конце).
        var cols = pivot.map { [$0] }
        var ins = Array(repeating: [[String]()], count: pivot.count + 1)
        for (k, h) in hyps.dropFirst().enumerated() {
            let words = h.split(whereSeparator: \.isWhitespace).map(String.init)
            for i in cols.indices { cols[i].append("") }
            for i in ins.indices { ins[i].append([]) }
            for op in align(pivot, words) {
                if let p = op.p, let h = op.h {
                    cols[p][k + 1] = words[h]
                } else if let h = op.h {
                    ins[op.at][k + 1].append(words[h])
                }
            }
        }
        var out: [Word] = []
        for i in 0...pivot.count {
            // Вставка проходит, только если её сделало большинство моделей; опора вставок не делает.
            out += insertion(Array(ins[i].dropFirst()), hyps.count)
            if i < pivot.count, let w = pick(cols[i], hyps.count) {
                out.append(w)
            }
        }
        return out
    }

    /// Собирает слова обратно в текст и отдаёт спорные места.
    public static func join(_ words: [Word]) -> (text: String, unsure: [String]) {
        let unsure = words.filter { !$0.alts.isEmpty }.map { ([norm($0.text)] + $0.alts).joined(separator: " / ") }
        return (words.map(\.text).joined(separator: " "), unsure)
    }

    /// Слово для сравнения: без регистра, знаков и разницы е/ё.
    public static func norm(_ w: String) -> String {
        let s = w.lowercased().replacingOccurrences(of: "ё", with: "е")
        let keep = { (c: Character) in c.isLetter || c.isNumber }
        guard let a = s.firstIndex(where: keep), let b = s.lastIndex(where: keep) else { return "" }
        return String(s[a...b])
    }

    private static func pick(_ cands: [String], _ n: Int) -> Word? {
        var counts: [String: Int] = [:]
        var form: [String: String] = [:]
        var order: [String] = []
        for c in cands {
            let k = norm(c)
            if counts[k] == nil { order.append(k); form[k] = c }
            counts[k, default: 0] += 1
        }
        var best = norm(cands[0])
        for k in order where counts[k]! > counts[best]! {
            best = k
        }
        if best.isEmpty { return nil }
        var w = Word(text: form[best]!, votes: counts[best]!)
        if w.votes * 2 <= n {
            w.alts = order.filter { $0 != best && !$0.isEmpty }.map { form[$0]! }.sorted()
        }
        return w
    }

    private static func insertion(_ variants: [[String]], _ n: Int) -> [Word] {
        var counts: [String: Int] = [:]
        var form: [String: [String]] = [:]
        for ws in variants where !ws.isEmpty {
            let k = ws.map(norm).joined(separator: " ")
            counts[k, default: 0] += 1
            form[k] = ws
        }
        for (k, c) in counts where c * 2 > n {
            return form[k]!.map { Word(text: $0, votes: c) }
        }
        return []
    }

    struct Op: Equatable { var p: Int?; var h: Int?; var at: Int }

    /// Выравнивание по Левенштейну на нормализованных словах; at - позиция опоры для вставки.
    static func align(_ a: [String], _ b: [String]) -> [Op] {
        let na = a.map(norm), nb = b.map(norm)
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        if !a.isEmpty && !b.isEmpty {
            for i in 1...a.count {
                for j in 1...b.count {
                    let cost = na[i - 1] == nb[j - 1] ? 0 : 1
                    d[i][j] = min(d[i - 1][j - 1] + cost, d[i - 1][j] + 1, d[i][j - 1] + 1)
                }
            }
        }
        var ops: [Op] = []
        var i = a.count, j = b.count
        while i > 0 || j > 0 {
            if i > 0 && j > 0 && d[i][j] == d[i - 1][j - 1] + (na[i - 1] == nb[j - 1] ? 0 : 1) {
                ops.append(Op(p: i - 1, h: j - 1, at: i - 1))
                i -= 1
                j -= 1
            } else if i > 0 && d[i][j] == d[i - 1][j] + 1 {
                ops.append(Op(p: i - 1, h: nil, at: i - 1))
                i -= 1
            } else {
                ops.append(Op(p: nil, h: j - 1, at: i))
                j -= 1
            }
        }
        return ops.reversed()
    }
}
