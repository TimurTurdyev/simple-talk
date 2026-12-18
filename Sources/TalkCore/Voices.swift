import Foundation

/// Отпечатки голосов: склейка лишних голосов в записи и узнавание людей по прошлым записям.
public enum Voices {
    /// Косинусное сходство нормированных векторов: 1 - тот же голос, около 0 - разные.
    public static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        return na > 0 && nb > 0 ? dot / (na.squareRoot() * nb.squareRoot()) : 0
    }

    /// Пороги склейки. Разметка иногда делит одного человека на два голоса, особенно на коротких репликах:
    /// похожий голос склеивается всегда, а мелкий (мало речи) - и при сходстве пониже.
    public struct MergeRule: Sendable {
        public var same: Float
        public var minorSame: Float
        public var minorShare: Double

        public init(same: Float = 0.75, minorSame: Float = 0.6, minorShare: Double = 0.08) {
            self.same = same
            self.minorSame = minorSame
            self.minorShare = minorShare
        }
    }

    /// Имена голосов в готовом тексте: выжимка написана до того, как голос назвали, и в ней "Голос 2" или
    /// "по словам Голоса 2". Падеж имени не меняется - лучше "по словам Аркадий", чем безымянный голос.
    public static func named(_ text: String, _ names: [String: String]) -> String {
        guard !names.isEmpty, text.localizedCaseInsensitiveContains("голос") else { return text }
        return text.replacing(/([Гг]олос(?:ом|а|у|е)?)\s+(\d+)/) { m in
            names["голос \(m.output.2)"].flatMap { $0.isEmpty ? nil : $0 } ?? String(m.output.0)
        }
    }

    /// Кто в обещании: имя голоса, если его назвали; модель пишет метку и с заглавной ("Голос 2").
    public static func speaker(_ who: String, _ names: [String: String]) -> String {
        names[who] ?? names[who.lowercased()] ?? who
    }

    /// Какие метки склеить и с кем: метка -> метка, в которую она уходит. Цель - голос, у которого больше речи.
    public static func merges(prints: [String: [Float]], talk: [String: Double], rule: MergeRule = MergeRule()) -> [String: String] {
        let total = max(talk.values.reduce(0, +), 0.001)
        // От меньших к большим: мелкий голос уходит в самый похожий из тех, что говорили больше него.
        let order = prints.keys.sorted { (talk[$0] ?? 0) < (talk[$1] ?? 0) }
        var into: [String: String] = [:]
        for (i, label) in order.enumerated() {
            let bigger = order[(i + 1)...].filter { into[$0] == nil }
            guard let best = bigger.max(by: { similarity(prints[label]!, prints[$0]!) < similarity(prints[label]!, prints[$1]!) })
            else { continue }
            let s = similarity(prints[label]!, prints[best]!)
            let minor = (talk[label] ?? 0) / total < rule.minorShare
            if s >= rule.same || (minor && s >= rule.minorSame) {
                into[label] = best
            }
        }
        // Цепочки a -> b -> c сворачиваются в a -> c.
        for k in into.keys {
            var t = into[k]!
            while let next = into[t] { t = next }
            into[k] = t
        }
        return into
    }

    /// Переносит куски склеенных голосов и перенумеровывает метки "голос N" по первому появлению.
    public static func relabel(_ segs: [Seg], merges: [String: String]) -> (segments: [Seg], renamed: [String: String]) {
        var renamed: [String: String] = [:]
        var n = 0
        let out = segs.map { s -> Seg in
            var s = s
            let label = merges[s.speaker] ?? s.speaker
            guard label.hasPrefix("голос ") else {
                s.speaker = label
                return s
            }
            if renamed[label] == nil {
                n += 1
                renamed[label] = "голос \(n)"
            }
            s.speaker = renamed[label]!
            return s
        }
        for (from, to) in merges where renamed[to] != nil {
            renamed[from] = renamed[to]
        }
        return (out, renamed)
    }

    /// Узнаёт людей: метка -> имя. Каждый человек достаётся не больше чем одной метке, той, что похожа сильнее.
    /// С какого сходства голос подписывается сам (ERes2Net): чужие голоса на звонках не выше 0.45, свой - от 0.6.
    public static let recognizeAt: Float = 0.65
    /// С какого сходства голос предлагается как знакомый, если человек известен по тому же каналу. Замер
    /// на голосах, названных руками: с 0.6 верных 24 и чужой 1, с 0.65 верных 19.
    public static let suggestAt: Float = 0.6
    /// То же через другой канал (звонок против микрофона или Телемоста): с 0.6 верный 1 и чужих 4, с 0.7 чужих нет.
    public static let suggestAcross: Float = 0.7

    public static func recognize(prints: [String: [Float]], book: [String: [[Float]]], threshold: Float = recognizeAt) -> [String: String] {
        var pairs: [(label: String, name: String, score: Float)] = []
        for (label, p) in prints {
            for (name, known) in book {
                let score = known.map { similarity(p, $0) }.max() ?? 0
                if score >= threshold { pairs.append((label, name, score)) }
            }
        }
        var out: [String: String] = [:]
        var taken = Set<String>()
        for pair in pairs.sorted(by: { $0.score > $1.score }) where out[pair.label] == nil && !taken.contains(pair.name) {
            out[pair.label] = pair.name
            taken.insert(pair.name)
        }
        return out
    }
}
