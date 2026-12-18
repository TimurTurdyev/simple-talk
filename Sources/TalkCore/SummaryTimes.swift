import Foundation

extension Summary {
    /// Решение, сказанное за пару ходов, остаётся одним местом.
    static let window = 3

    /// Где в разговоре прозвучал каждый пункт выжимки; nil - общих кусочков нет. Модель ставит время хуже и на
    /// длинных встречах выдумывает, поиск - нет. Сначала - самое похожее окно из трёх реплик, потом внутри него
    /// то же по кускам расшифровки: монолог без пауз - одна реплика на минуты.
    /// TF-IDF по кусочкам слов, как TfidfVectorizer(analyzer="char_wb", ngram_range=(3, 5), sublinear_tf=True).
    public static func times(_ items: [String], in replies: [Reply], of segs: [Seg]) -> [Double?] {
        guard !items.isEmpty, !replies.isEmpty else { return items.map { _ in nil } }
        let own = replies.map { grams($0.text) }
        let windows = (0..<max(1, replies.count - window + 1)).map { sum(own[$0..<min(own.count, $0 + window)]) }
        let queries = items.map(grams)
        // Редкость кусочка считается по окнам и пунктам вместе.
        var df: [UInt64: Int] = [:]
        for d in windows + queries { for g in d.keys { df[g, default: 0] += 1 } }
        let n = Double(windows.count + queries.count)
        var index: [UInt64: [(Int, Double)]] = [:]
        for (i, w) in windows.enumerated() {
            for (g, x) in weights(w, df: df, n: n) { index[g, default: []].append((i, x)) }
        }
        return queries.map { q in
            let qw = weights(q, df: df, n: n)
            var score = [Double](repeating: 0, count: windows.count)
            for (g, x) in qw {
                for (i, y) in index[g] ?? [] { score[i] += x * y }
            }
            guard let best = score.indices.max(by: { score[$0] < score[$1] }), score[best] > 0 else { return nil }
            let parts = (replies[best].first...replies[min(best + window, replies.count) - 1].last)
                .filter { !segs[$0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard parts.count > window else { return replies[best].start }
            let pieces = parts.map { grams(segs[$0].text) }
            var top = 0.0, at = replies[best].start
            for k in 0...(parts.count - window) {
                let s = weights(sum(pieces[k..<(k + window)]), df: df, n: n).reduce(0) { $0 + $1.value * (qw[$1.key] ?? 0) }
                if s > top { (top, at) = (s, segs[parts[k]].start) }
            }
            return at
        }
    }

    /// Вес кусочка, как у sklearn: tf 1+ln(c), idf ln((1+n)/(1+df))+1, норма l2.
    static func weights(_ counts: [UInt64: Int], df: [UInt64: Int], n: Double) -> [UInt64: Double] {
        var w = counts.reduce(into: [UInt64: Double]()) { w, e in
            w[e.key] = (1 + log(Double(e.value))) * (log((1 + n) / (1 + Double(df[e.key] ?? 0))) + 1)
        }
        let norm = sqrt(w.values.reduce(0) { $0 + $1 * $1 })
        if norm > 0 { for g in w.keys { w[g]! /= norm } }
        return w
    }

    /// Веса набора текстов, редкость кусочка - по этому же набору.
    static func tfidf(_ docs: [[UInt64: Int]]) -> [[UInt64: Double]] {
        var df: [UInt64: Int] = [:]
        for d in docs { for g in d.keys { df[g, default: 0] += 1 } }
        return docs.map { weights($0, df: df, n: Double(docs.count)) }
    }

    static func dot(_ a: [UInt64: Double], _ b: [UInt64: Double]) -> Double {
        let (small, big) = a.count <= b.count ? (a, b) : (b, a)
        return small.reduce(0) { $0 + $1.value * (big[$1.key] ?? 0) }
    }

    static func sum(_ counts: ArraySlice<[UInt64: Int]>) -> [UInt64: Int] {
        counts.reduce(into: [:]) { $0.merge($1, uniquingKeysWith: +) }
    }

    /// Кусочки в 3-5 знаков внутри слова с пробелом по краям: у "комплектацию" и "комплектация" почти все общие.
    /// Кусочек упакован в число по 12 бит на знак; редкие знаки за пределами 0xFFF сливаются в один.
    static func grams(_ text: String) -> [UInt64: Int] {
        var out: [UInt64: Int] = [:]
        for word in text.lowercased().split(whereSeparator: \.isWhitespace) {
            let s: [UInt32] = [32] + word.unicodeScalars.map { min($0.value, 0xFFF) } + [32]
            for len in 3...5 {
                var at = 0
                repeat {
                    var key: UInt64 = 0
                    for c in s[at..<min(s.count, at + len)] { key = key << 12 | UInt64(c) }
                    out[key, default: 0] += 1
                    at += 1
                } while at + len <= s.count
                // Короткое слово целиком считается один раз.
                if s.count <= len { break }
            }
        }
        return out
    }
}
