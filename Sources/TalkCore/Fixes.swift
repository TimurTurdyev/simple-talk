import Foundation

/// Исправления хозяина: какое распознанное слово он заменил каким. Применяются только в спорных местах,
/// где модели разошлись; слово, которое обе модели услышали одинаково, не трогается.
public enum Fixes {
    /// Слова, которые человек поставил на место одного распознанного: ("фокусов", "Пегас").
    /// Переписанная реплика (больше трёх изменений или половины слов) ничего не даёт: это уже другой текст.
    public static func pairs(old: String, new: String) -> [(heard: String, right: String)] {
        let a = old.split(whereSeparator: \.isWhitespace).map(String.init)
        let b = new.split(whereSeparator: \.isWhitespace).map(String.init)
        var found: [(String, String)] = []
        var changed = 0
        for op in Vote.align(a, b) {
            let same = op.p.flatMap { p in op.h.map { Vote.norm(a[p]) == Vote.norm(b[$0]) } } ?? false
            if !same { changed += 1 }
            guard let p = op.p, let h = op.h else { continue }
            let heard = Vote.norm(a[p]), right = b[h].trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            guard !heard.isEmpty, Vote.norm(right).count >= 3, heard != Vote.norm(right) else { continue }
            found.append((heard, right))
        }
        return changed > 3 || changed * 2 > a.count ? [] : found
    }

    /// Ставит исправления в спорные места реплики. unsure - как у Punctuate и Vote: "выбранное / другой вариант...".
    /// Место берёт исправление, если любой вариант - уже исправленное слово или само исправление.
    public static func apply(_ text: String, unsure: [String], fixes: [String: String]) -> (text: String, unsure: [String]) {
        guard !fixes.isEmpty, !unsure.isEmpty else { return (text, unsure) }
        let rights = Dictionary(fixes.values.map { (Vote.norm($0), $0) }, uniquingKeysWith: { a, _ in a })
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var left: [String] = []
        var from = 0
        for u in unsure {
            let parts = u.components(separatedBy: " / ")
            let chosen = parts[0].split(separator: " ").map(String.init)
            let right = parts.lazy.compactMap { fixes[$0] ?? rights[$0] }.first
            guard let at = find(chosen, in: words, from: from) else {
                left.append(u)
                continue
            }
            from = at + chosen.count
            guard let right else {
                left.append(u)
                continue
            }
            let first = words[at], last = words[at + chosen.count - 1]
            var put = right
            if first.first?.isUppercase == true, let f = put.first, f.isLowercase { put = f.uppercased() + put.dropFirst() }
            let tail = last.reversed().prefix { !$0.isLetter && !$0.isNumber }
            put += String(tail.reversed())
            words.replaceSubrange(at..<(at + chosen.count), with: [put])
            from = at + 1
        }
        return (words.joined(separator: " "), left)
    }

    private static func find(_ seq: [String], in words: [String], from: Int) -> Int? {
        guard !seq.isEmpty, words.count >= seq.count, from <= words.count - seq.count else { return nil }
        return (from...(words.count - seq.count)).first { i in
            seq.indices.allSatisfy { Vote.norm(words[i + $0]) == seq[$0] }
        }
    }
}
