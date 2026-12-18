import Foundation

/// Слово личного словаря: имя или термин, который распознавание должно узнавать. Формат общий с телефоном.
public struct WordEntry: Codable, Sendable, Equatable, Identifiable {
    /// Нижний регистр, ё как е.
    public var key: String
    /// Как пишется: по нему ставятся заглавные.
    public var word: String
    /// Начало слова для подсказки; считает устройство, где запись создана.
    public var stem: String
    /// name или term.
    public var kind: String
    /// contact, calendar, edit, manual или voice.
    public var source: String
    public var created_ms: Int
    public var updated_ms: Int
    public var deleted: Bool?

    public var id: String { key }
    public var isName: Bool { kind == "name" }
    public var isDeleted: Bool { deleted == true }
}

/// Правила словаря: основа, слияние двух устройств, слова из правок, заглавные у имён.
public enum Glossary {
    /// Буквы, которые знает модель распознавания; слово из других букв подсказать нельзя.
    static let letters = Set("абвгдежзийклмнопрстуфхцчшщъыьэюя")
    static let soft = Set("аеиоуыэюяйь")
    /// Падежные окончания, с которыми слово ещё считается тем же именем.
    static let endings: Set<String> = ["а", "я", "у", "ю", "е", "и", "ы", "о", "ой", "ою", "ей", "ем", "ом", "ам", "ям",
                                       "ами", "ями", "ах", "ях", "ов", "ев", "ым", "им"]

    public static func key(_ word: String) -> String {
        Vote.norm(word)
    }

    /// Длиннее 6 букв - первые 5; иначе слово без конечной гласной, й или ь, если остаётся не меньше 4 букв.
    public static func stem(_ key: String) -> String {
        if key.count > 6 { return String(key.prefix(5)) }
        if let last = key.last, soft.contains(last), key.count - 1 >= 4 { return String(key.dropLast()) }
        return key
    }

    /// Запись для слова или nil, если модель такое слово не напишет (латиница, цифры, короче 3 букв).
    public static func entry(_ word: String, kind: String, source: String, at ms: Int) -> WordEntry? {
        let w = word.trimmingCharacters(in: CharacterSet.letters.inverted)
        let k = key(w)
        guard k.count >= 3, k.allSatisfy(letters.contains) else { return nil }
        return WordEntry(key: k, word: w, stem: stem(k), kind: kind, source: source, created_ms: ms, updated_ms: ms)
    }

    /// Слова имени по отдельности: "Глеб Соколов" - два слова словаря. Родство и пометки в имени контакта
    /// ("Злата Дочь", "Мама") - не имена: с ними словарь писал бы с заглавной "моя дочь".
    public static func entries(name: String, source: String, at ms: Int) -> [WordEntry] {
        name.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .filter { !kin.contains(key(String($0))) }
            .compactMap { entry(String($0), kind: "name", source: source, at: ms) }
    }

    static let kin: Set<String> = ["мама", "папа", "мать", "отец", "дочь", "дочка", "сын", "сынок", "жена", "муж", "брат", "сестра",
                                   "бабушка", "дедушка", "баба", "деда", "тетя", "дядя", "теща", "свекровь", "любимая", "любимый",
                                   "работа", "офис", "дом", "такси", "доставка"]

    /// Слова, введённые человеком списком: с заглавной - имена, с маленькой - термины.
    public static func entries(words: [String], source: String = "manual", at ms: Int = 0) -> [WordEntry] {
        words.flatMap { w -> [WordEntry] in
            let kind = w.first?.isUppercase == true ? "name" : "term"
            return w.split(separator: " ").compactMap { entry(String($0), kind: kind, source: source, at: ms) }
        }
    }

    /// Слияние списков двух устройств: по ключу побеждает более поздняя правка, при равном времени - удаление.
    public static func merge(_ a: [WordEntry], _ b: [WordEntry]) -> [WordEntry] {
        var out: [String: WordEntry] = [:]
        for e in a + b {
            guard let old = out[e.key] else { out[e.key] = e; continue }
            if e.updated_ms > old.updated_ms || (e.updated_ms == old.updated_ms && e.isDeleted && !old.isDeleted) {
                out[e.key] = e
            }
        }
        return out.values.sorted { $0.key < $1.key }
    }

    /// Что человек исправил в реплике: слова, которых не было на их месте у распознавания, и имена, которым он
    /// поставил заглавную. Переписанная целиком реплика даёт только имена.
    public static func corrections(old: String, new: String) -> [(word: String, kind: String)] {
        let a = old.split(whereSeparator: \.isWhitespace).map(String.init)
        let b = new.split(whereSeparator: \.isWhitespace).map(String.init)
        var found: [(String, String)] = []
        let had = Set(a.map(key))
        for op in Vote.align(a, b) {
            guard let h = op.h else { continue }
            let w = b[h].trimmingCharacters(in: CharacterSet.letters.inverted)
            let k = key(w)
            guard k.count >= 4, k.allSatisfy(letters.contains) else { continue }
            let capital = w.first?.isUppercase == true && !startsSentence(b, h)
            if let p = op.p, key(a[p]) == k {
                // Тот же текст, но человек поднял букву: это имя.
                if capital && a[p].trimmingCharacters(in: CharacterSet.letters.inverted).first?.isLowercase == true { found.append((w, "name")) }
            } else if !had.contains(k) {
                found.append((w, capital ? "name" : "term"))
            }
        }
        return found.count > 3 ? found.filter { $0.1 == "name" } : found
    }

    private static func startsSentence(_ words: [String], _ i: Int) -> Bool {
        guard i > 0 else { return true }
        return words[i - 1].last.map { ".!?…".contains($0) } ?? false
    }

    /// Один ли это человек: короткое имя совпадает с полным по первому слову ("Нина" и "Нина Андреевна"),
    /// два полных - только целиком: "Нина Соколова" и "Нина Андреевна" - тёзки, а не один человек.
    public static func samePerson(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: " "), y = b.split(separator: " ")
        if x.count > 1 && y.count > 1 {
            return sameName(a, b) && key(x.dropFirst().joined(separator: " ")) == key(y.dropFirst().joined(separator: " "))
        }
        return key(a) == key(b) || sameName(a, b)
    }

    /// Одно ли имя в разных падежах: "Паше" и "Паша Соколов", "Гены" и "Гена".
    public static func sameName(_ a: String, _ b: String) -> Bool {
        let x = key(String(a.split(separator: " ").first ?? "")), y = key(String(b.split(separator: " ").first ?? ""))
        guard x.count >= 3, y.count >= 3 else { return false }
        if x == y { return true }
        let base = { (k: String) in k.last.map(soft.contains) == true ? String(k.dropLast()) : k }
        let (bx, by) = (base(x), base(y))
        return (x.hasPrefix(by) && endings.contains(String(x.dropFirst(by.count))))
            || (y.hasPrefix(bx) && endings.contains(String(y.dropFirst(bx.count))))
            || (bx == by && bx.count >= 3)
    }

    /// Заглавные у имён из словаря, в том числе в падежах: "злату" -> "Злату", а "маринад" остаётся.
    public static func capitalize(_ text: String, names: [WordEntry]) -> String {
        let names = names.filter { $0.isName && !$0.isDeleted && $0.word.first?.isUppercase == true }
        guard !names.isEmpty else { return text }
        let keys = Set(names.map(\.key))
        let bases = Set(names.map { n in n.key.last.map(soft.contains) == true ? String(n.key.dropLast()) : n.key })
        return text.split(separator: " ", omittingEmptySubsequences: false).map { token -> String in
            let t = String(token)
            guard let i = t.firstIndex(where: \.isLetter), t[i].isLowercase else { return t }
            let k = key(t)
            let known = keys.contains(k) || bases.contains { k.hasPrefix($0) && endings.contains(String(k.dropFirst($0.count))) }
            return known ? t.replacingCharacters(in: i...i, with: t[i].uppercased()) : t
        }.joined(separator: " ")
    }
}
