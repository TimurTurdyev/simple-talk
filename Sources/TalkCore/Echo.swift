import Foundation

public enum Echo {
    /// Убирает с дорожки микрофона то, что он услышал из колонок: кусок, который по времени совпадает
    /// с куском другой дорожки и почти дословно повторяет его текст. В наушниках эха нет и это ничего не меняет.
    public static func drop(_ segs: [Seg]) -> [Seg] {
        guard Set(segs.map(\.speaker)).count >= 2 else { return segs }
        return segs.enumerated().filter { i, s in
            let n = words(s.text)
            return !segs.enumerated().contains { j, o in
                guard i != j, o.speaker != s.speaker, overlap(s, o) >= 0.5 * (s.end - s.start) else { return false }
                // Эхо всегда тише и короче оригинала: из пары убираем кусок с меньшим числом слов.
                let m = words(o.text)
                return similar(s.text, o.text) >= 0.6 && n <= m && (n < m || i > j)
            }
        }.map(\.element)
    }

    private static func words(_ s: String) -> Int {
        s.split(whereSeparator: \.isWhitespace).count
    }

    private static func overlap(_ a: Seg, _ b: Seg) -> Double {
        max(0, min(a.end, b.end) - max(a.start, b.start))
    }

    /// Доля слов a, которые встречаются в b.
    private static func similar(_ a: String, _ b: String) -> Double {
        let wa = a.split(whereSeparator: \.isWhitespace)
        guard !wa.isEmpty else { return 0 }
        var bag: [String: Int] = [:]
        for w in b.split(whereSeparator: \.isWhitespace) { bag[Vote.norm(String(w)), default: 0] += 1 }
        var hit = 0
        for w in wa {
            let k = Vote.norm(String(w))
            if let c = bag[k], c > 0 {
                bag[k] = c - 1
                hit += 1
            }
        }
        return Double(hit) / Double(wa.count)
    }
}
