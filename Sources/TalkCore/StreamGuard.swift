import Foundation

/// Стражи потока ответа модели: где начался повтор, петля или разросшийся раздел. Те же правила, что у воркера
/// (looped, repeated, overflow, cycled), на растущем тексте; позиции - в скалярах Unicode, как в Python.
public enum StreamGuard {
    public typealias Scalars = [Unicode.Scalar]

    /// Повтор в конце текста ("Да, Да, Да, ..."): кусок с буквами до 60 знаков подряд 8 раз. Начало повтора; nil - нет.
    public static func looped(_ s: Scalars, times: Int = 8, longest: Int = 60) -> Int? {
        for u in 2...longest {
            let n = u * times
            if s.count < n { break }
            let unit = Array(s[(s.count - u)...])
            guard unit.contains(where: isAlpha) else { continue }
            let from = s.count - n
            guard (0..<times).allSatisfy({ s[(from + $0 * u)..<(from + ($0 + 1) * u)].elementsEqual(unit) }) else { continue }
            var start = from
            while start >= u, s[(start - u)..<start].elementsEqual(s[start..<(start + u)]) { start -= u }
            return start
        }
        return nil
    }

    /// Петля из целых строк: пункт списка встретился в разделе пятый раз. Начало его второго появления; nil - нет.
    public static func repeated(_ s: Scalars, times: Int = 5) -> Int? {
        var seen: [String: [Int]] = [:]
        for (pos, line) in lines(s).dropLast() {
            if isHead(line) {
                seen = [:]
                continue
            }
            let key = itemKey(line)
            guard key.unicodeScalars.contains(where: isAlnum) else { continue }
            seen[key, default: []].append(pos)
            if let at = seen[key], at.count >= times { return at[1] }
        }
        return nil
    }

    /// Раздел разросся: строка в разделе сверх limit (у 14B больше 11 не бывает). Начало лишней строки; nil - нет.
    public static func overflow(_ s: Scalars, limit: Int = 20) -> Int? {
        var n = 0
        for (pos, line) in lines(s).dropLast() {
            if isHead(line) {
                n = 0
            } else if line.contains(where: { !$0.properties.isWhitespace }) {
                n += 1
                if n > limit { return pos }
            }
        }
        return nil
    }

    /// Петля из предложений внутри строки: предложение от 20 знаков в разделе третий раз, и между появлениями та же
    /// цепочка предложений. Начало последнего полного круга; nil - нет.
    public static func cycled(_ s: Scalars, shortest: Int = 20) -> Int? {
        var keys: [String] = [], starts: [Int] = [], seen: [String: [Int]] = [:]
        for (pos, line) in lines(s) {
            if isHead(line) {
                keys = []
                starts = []
                seen = [:]
                continue
            }
            for (offset, sentence) in sentences(line) {
                let key = collapsed(sentence)
                guard key.unicodeScalars.count >= shortest, key.unicodeScalars.contains(where: isAlpha) else { continue }
                seen[key, default: []].append(keys.count)
                keys.append(key)
                starts.append(pos + offset)
                let at = seen[key]!
                if at.count >= 3, keys[at[at.count - 3]..<at[at.count - 2]].elementsEqual(keys[at[at.count - 2]..<at[at.count - 1]]) {
                    return starts[at[at.count - 2]]
                }
            }
        }
        return nil
    }

    /// Текст до петли или разросшегося раздела и имя правила; (text, nil) - обрыва нет.
    /// Петля из предложений режется по предложению, остальное - по целой строке.
    public static func cut(_ text: String) -> (kept: String, rule: String?) {
        let s = Array(text.unicodeScalars)
        let rules: [(String, (Scalars) -> Int?)] = [
            ("looped", { looped($0) }), ("repeated", { repeated($0) }), ("overflow", { overflow($0) }), ("cycled", { cycled($0) }),
        ]
        for (name, rule) in rules {
            guard let at = rule(s) else { continue }
            if name == "cycled" {
                var end = at
                while end > 0, s[end - 1].properties.isWhitespace { end -= 1 }
                return (string(s[..<end]) + "\n", name)
            }
            let nl = s[..<at].lastIndex(of: "\n")
            return (nl.map { string(s[...$0]) } ?? "", name)
        }
        return (text, nil)
    }

    /// Где кончился раздел "## title": начало следующего заголовка после него; nil - раздел ещё пишется или его нет.
    /// Нужен, чтобы вызов, от которого берут один раздел, не писал остальные.
    public static func sectionEnd(_ text: String, after title: String) -> String.Index? {
        var inside = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) where line.hasPrefix("## ") {
            if inside { return line.startIndex }
            inside = line.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased() == title.lowercased()
        }
        return nil
    }

    /// Заголовки разделов подсказки по порядку: строки "## ...".
    public static func heads(in system: String) -> [String] {
        system.split(separator: "\n").filter { $0.hasPrefix("## ") }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// С какого раздела дописывать ответ, оборвавшийся в text: следующий за текущим; без заголовков - с первого;
    /// nil - разделы кончились или текущий не из подсказки.
    public static func nextHead(after text: String, heads: [String]) -> String? {
        guard let current = text.split(separator: "\n").last(where: { $0.hasPrefix("## ") }) else { return heads.first }
        guard let i = heads.firstIndex(of: current.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return heads.dropFirst(i + 1).first
    }

    static func isAlpha(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    static func isAlnum(_ c: Unicode.Scalar) -> Bool {
        if isAlpha(c) { return true }
        switch c.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    public static func string(_ s: ArraySlice<Unicode.Scalar>) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: s)
        return String(out)
    }

    static func isHead(_ line: ArraySlice<Unicode.Scalar>) -> Bool {
        line.starts(with: "## ".unicodeScalars)
    }

    /// Строки с позицией начала, включая последнюю незаконченную.
    static func lines(_ s: Scalars) -> [(Int, ArraySlice<Unicode.Scalar>)] {
        var out: [(Int, ArraySlice<Unicode.Scalar>)] = []
        var start = 0
        for i in 0..<s.count where s[i] == "\n" {
            out.append((start, s[start..<i]))
            start = i + 1
        }
        out.append((start, s[start...]))
        return out
    }

    /// Ключ пункта: без пробелов по краям, маркера списка и точки в конце, в нижнем регистре.
    static func itemKey(_ line: ArraySlice<Unicode.Scalar>) -> String {
        var a = line.startIndex, b = line.endIndex
        while a < b, line[a].properties.isWhitespace { a += 1 }
        while a < b, line[b - 1].properties.isWhitespace { b -= 1 }
        while a < b, "-*. ".unicodeScalars.contains(line[a]) { a += 1 }
        while a < b, " .".unicodeScalars.contains(line[b - 1]) { b -= 1 }
        return string(line[a..<b]).lowercased()
    }

    /// Предложения строки с их смещением: кусок без знаков конца и знаки конца за ним; хвост без точки - не предложение.
    static func sentences(_ line: ArraySlice<Unicode.Scalar>) -> [(Int, ArraySlice<Unicode.Scalar>)] {
        let ends = ".!?".unicodeScalars
        var out: [(Int, ArraySlice<Unicode.Scalar>)] = []
        var i = line.startIndex
        while i < line.endIndex {
            if ends.contains(line[i]) {
                i += 1
                continue
            }
            let start = i
            while i < line.endIndex, !ends.contains(line[i]) { i += 1 }
            if i == line.endIndex { break }
            while i < line.endIndex, ends.contains(line[i]) { i += 1 }
            out.append((start - line.startIndex, line[start..<i]))
        }
        return out
    }

    /// В нижнем регистре, пробелы схлопнуты.
    static func collapsed(_ s: ArraySlice<Unicode.Scalar>) -> String {
        string(s).lowercased().split(whereSeparator: { $0.unicodeScalars.allSatisfy { $0.properties.isWhitespace } }).joined(separator: " ")
    }
}
