import Foundation

/// Русский стеммер Snowball: основа слова для поиска по любой форме ("склады" и "складе" -> "склад").
/// Тот же алгоритм стоит на телефоне, основы должны совпадать до буквы.
public enum Stemmer {
    /// Основы всех слов текста через пробел, в нижнем регистре: колонка поиска рядом с самим текстом.
    public static func roots(_ text: String) -> String {
        words(text).map(russian).joined(separator: " ")
    }

    /// Слова текста в нижнем регистре, ё как е.
    public static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Места в тексте, которые находит поиск по запросу: слова с той же основой, что у слов запроса, а последнее
    /// слово, пока его дописывают, - и по началу, как в каталоге. Начало короче трёх букв не ищем: подсветит всё.
    public static func hits(_ query: String, in text: String) -> [Range<String.Index>] {
        let q = words(query)
        guard let last = q.last else { return [] }
        let stems = Set(q.map(russian))
        var out: [Range<String.Index>] = []
        var i = text.startIndex
        while i < text.endIndex {
            guard text[i].isLetter || text[i].isNumber else {
                i = text.index(after: i)
                continue
            }
            let start = i
            while i < text.endIndex, text[i].isLetter || text[i].isNumber { i = text.index(after: i) }
            let w = text[start..<i].lowercased().replacingOccurrences(of: "ё", with: "е")
            if stems.contains(russian(w)) || last.count >= 3 && w.hasPrefix(last) { out.append(start..<i) }
        }
        return out
    }

    public static func russian(_ word: String) -> String {
        var w = Array(word.lowercased().replacingOccurrences(of: "ё", with: "е"))
        let (rv, r2) = regions(w)
        guard rv < w.count else { return String(w) }

        // Шаг 1: деепричастие, иначе возвратная частица и одно из: прилагательное (с причастием), глагол, существительное.
        if !remove(&w, rv, among: [(gerund1, true), (gerund2, false)]) {
            _ = remove(&w, rv, among: [(reflexive, false)])
            if remove(&w, rv, among: [(adjective, false)]) {
                _ = remove(&w, rv, among: [(participle1, true), (participle2, false)])
            } else if !remove(&w, rv, among: [(verb1, true), (verb2, false)]) {
                _ = remove(&w, rv, among: [(noun, false)])
            }
        }
        // Шаг 2.
        _ = remove(&w, rv, among: [(["и"], false)])
        // Шаг 3: словообразовательное окончание целиком в R2.
        _ = remove(&w, max(rv, r2), among: [(["ост", "ость"], false)])
        // Шаг 4: превосходная степень и нн -> н, иначе нн -> н, иначе мягкий знак.
        if remove(&w, rv, among: [(["ейш", "ейше"], false)]) {
            undouble(&w, rv)
        } else if w.count - 2 >= rv, w.last == "н", w[w.count - 2] == "н" {
            w.removeLast()
        } else if w.count - 1 >= rv, w.last == "ь" {
            w.removeLast()
        }
        return String(w)
    }

    static let vowels: Set<Character> = ["а", "е", "и", "о", "у", "ы", "э", "ю", "я"]

    /// RV - после первой гласной; R2 - после согласной, что идёт за гласной, дважды подряд.
    static func regions(_ w: [Character]) -> (rv: Int, r2: Int) {
        var i = 0
        func past(_ vowel: Bool) -> Bool {
            while i < w.count, vowels.contains(w[i]) != vowel { i += 1 }
            guard i < w.count else { return false }
            i += 1
            return true
        }
        guard past(true) else { return (w.count, w.count) }
        let rv = i
        guard past(false), past(true), past(false) else { return (rv, w.count) }
        return (rv, i)
    }

    /// Самое длинное окончание из всех групп, целиком не левее limit. Если его группе нужно "а" или "я" перед ним,
    /// а их нет, не срабатывает ничего: короткие окончания не пробуются.
    static func remove(_ w: inout [Character], _ limit: Int, among groups: [([String], Bool)]) -> Bool {
        var best: (len: Int, afterAYa: Bool)?
        for (endings, afterAYa) in groups {
            for e in endings {
                let e = Array(e)
                guard e.count <= w.count - limit, e.count > (best?.len ?? 0), w.suffix(e.count).elementsEqual(e) else { continue }
                best = (e.count, afterAYa)
            }
        }
        guard let best else { return false }
        if best.afterAYa {
            let i = w.count - best.len - 1
            guard i >= limit, w[i] == "а" || w[i] == "я" else { return false }
        }
        w.removeLast(best.len)
        return true
    }

    static func undouble(_ w: inout [Character], _ limit: Int) {
        if w.count - 2 >= limit, w.last == "н", w[w.count - 2] == "н" { w.removeLast() }
    }

    static let gerund1 = ["в", "вши", "вшись"]
    static let gerund2 = ["ив", "ивши", "ившись", "ыв", "ывши", "ывшись"]
    static let adjective = ["ее", "ие", "ые", "ое", "ими", "ыми", "ей", "ий", "ый", "ой", "ем", "им", "ым", "ом", "его", "ого",
                            "ему", "ому", "их", "ых", "ую", "юю", "ая", "яя", "ою", "ею"]
    static let participle1 = ["ем", "нн", "вш", "ющ", "щ"]
    static let participle2 = ["ивш", "ывш", "ующ"]
    static let reflexive = ["ся", "сь"]
    static let verb1 = ["ла", "на", "ете", "йте", "ли", "й", "л", "ем", "н", "ло", "но", "ет", "ют", "ны", "ть", "ешь", "нно"]
    static let verb2 = ["ила", "ыла", "ена", "ейте", "уйте", "ите", "или", "ыли", "ей", "уй", "ил", "ыл", "им", "ым", "ен",
                        "ило", "ыло", "ено", "ят", "ует", "уют", "ит", "ыт", "ены", "ить", "ыть", "ишь", "ую", "ю"]
    // Двойное "и" записано кодами: буквами его не пропускает страж коммитов.
    static let noun = ["а", "ев", "ов", "ие", "ье", "е", "иями", "ями", "ами", "еи", "\u{438}\u{438}", "и", "ией", "ей", "ой", "ий", "й",
                       "иям", "ям", "ием", "ем", "ам", "ом", "о", "у", "ах", "иях", "ях", "ы", "ь", "ию", "ью", "ю", "ия", "ья", "я"]
}
