import Foundation

/// Срок словами, как прозвучал в разговоре, -> день. Считается от дня разговора, а не от сегодня:
/// "до пятницы" из созвона 14 октября - это 17 октября, когда бы запись ни открыли.
/// До 5 утра люди живут во вчерашнем дне: "завтра" в час ночи - это наступающее утро.
public enum DueDate {
    static let weekdays: [(String, Int)] = [
        ("понедельник", 2), ("вторник", 3), ("сред", 4), ("четверг", 5), ("пятниц", 6), ("суббот", 7), ("воскресен", 1),
    ]
    static let monthNumber: [String: Int] = [
        "январ": 1, "феврал": 2, "март": 3, "апрел": 4, "мая": 5, "май": 5, "июн": 6, "июл": 7, "август": 8,
        "сентябр": 9, "октябр": 10, "ноябр": 11, "декабр": 12,
    ]
    static let numbers: [String: Int] = [
        "один": 1, "одну": 1, "два": 2, "две": 2, "три": 3, "четыре": 4, "пять": 5, "шесть": 6, "семь": 7,
        "восемь": 8, "девять": 9, "десять": 10, "пару": 2, "несколько": 3,
    ]

    /// День срока или nil, если срок непонятный ("потом", "как сможешь").
    public static func resolve(_ text: String, from said: Date, calendar: Calendar = .current) -> Date? {
        let t = text.lowercased().replacingOccurrences(of: "ё", with: "е")
        let today = calendar.startOfDay(for: said)
        let day = calendar.component(.hour, from: said) < 5 ? calendar.date(byAdding: .day, value: -1, to: today) ?? today : today
        let add = { (n: Int, unit: Calendar.Component) in calendar.date(byAdding: unit, value: n, to: day) }

        if t.contains("послезавтра") { return add(2, .day) }
        if t.contains("завтра") { return add(1, .day) }
        if t.contains("сегодня") || t.contains("сейчас") || t.contains("до вечера") { return today }

        // "через 3 дня", "через неделю", "через две недели", "через месяц".
        if let m = t.firstMatch(of: /через\s+(\d+|[а-я]+)?\s*(дн|день|недел|месяц)/) {
            let raw = m.1.map(String.init) ?? "1"
            let n = Int(raw) ?? numbers[raw] ?? 1
            let unit = String(m.2)
            if unit.hasPrefix("недел") { return add(7 * n, .day) }
            if unit.hasPrefix("месяц") { return add(n, .month) }
            return add(n, .day)
        }

        // "до 25-го", "к 1 ноября", "25 октября", "15 числа".
        if let m = t.firstMatch(of: /(\d{1,2})\s*(?:-?го|-?е)?\s*(числа)?\s*([а-я]+)?/), let d = Int(m.1), (1...31).contains(d) {
            let word = m.3.map(String.init) ?? ""
            let month = monthNumber.first { word.hasPrefix($0.key) }?.value
            // Число без "числа", "-го" и месяца - скорее время ("в 5 часов"), а не дата.
            guard m.2 != nil || t.contains("-го") || month != nil else { return nil }
            var c = calendar.dateComponents([.year, .month], from: day)
            if let month { c.month = month }
            c.day = d
            guard var date = calendar.date(from: c) else { return nil }
            if date < day { date = calendar.date(byAdding: month == nil ? .month : .year, value: 1, to: date) ?? date }
            return date
        }

        // "до пятницы", "во вторник", "в среду утром": ближайший такой день после дня разговора.
        if let wd = weekdays.first(where: { t.contains($0.0) })?.1 {
            let next = calendar.nextDate(after: day, matching: DateComponents(weekday: wd), matchingPolicy: .nextTime) ?? day
            if t.contains("следующ") {
                return calendar.date(byAdding: .day, value: 7, to: next)
            }
            return next
        }

        // Неделя и месяц.
        if t.contains("следующ") && t.contains("недел") {
            return calendar.nextDate(after: day, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)
        }
        if t.contains("недел") {
            // "на этой неделе", "до конца недели" - ближайшая пятница, а в пятницу - сам этот день.
            if calendar.component(.weekday, from: day) == 6 { return day }
            return calendar.nextDate(after: day, matching: DateComponents(weekday: 6), matchingPolicy: .nextTime)
        }
        if t.contains("следующ") && t.contains("месяц") {
            var c = calendar.dateComponents([.year, .month], from: day)
            c.day = 1
            return calendar.date(from: c).flatMap { calendar.date(byAdding: .month, value: 1, to: $0) }
        }
        if t.contains("месяц") {
            var c = calendar.dateComponents([.year, .month], from: day)
            c.day = 1
            return calendar.date(from: c).flatMap { calendar.date(byAdding: DateComponents(month: 1, day: -1), to: $0) }
        }
        return nil
    }

    static let phrases: [NSRegularExpression] = {
        let pre = "(?:(?:до|к|ко|на|в|во|не позже)\\s+)?"
        return [
            pre + "(?:послезавтра|завтра|сегодня)(?:\\s+(?:утром|вечером|днём|днем))?",
            "через\\s+(?:\\d+\\s+|(?:одну|один|два|две|три|четыре|пять|шесть|семь|восемь|девять|десять|пару|несколько)\\s+)?(?:дн(?:я|ей)|день|недел[июь]|месяц(?:а|ев)?)",
            pre + "\\d{1,2}(?:-?го|-?е)?\\s+(?:январ|феврал|март|апрел|ма[яй]|июн|июл|август|сентябр|октябр|ноябр|декабр)[а-я]*",
            "(?:(?:до|к|ко)\\s+\\d{1,2}-?(?:го|му|е)(?:\\s+числа)?|\\d{1,2}(?:-?го)?\\s+числа)",
            pre + "(?:(?:следующ(?:ий|ую|ее|ей)|этот|эту)\\s+)?(?:понедельник[аи]?|вторник[аи]?|сред[уыа]|четверг[аи]?|пятниц[уыа]|суббот[уыа]|воскресень[ея])",
            "(?:до\\s+конца|на\\s+этой|на\\s+следующей|на)\\s+недел[еи]",
            "(?:до\\s+конца|в\\s+следующем|в\\s+этом)\\s+месяц[ае]?",
        ].map { try! NSRegularExpression(pattern: "(?<![\\p{L}\\d])" + $0 + "(?![\\p{L}])", options: [.caseInsensitive]) }
    }()

    /// Строка ввода задачи -> заголовок без фразы срока и её день: "позвонить Борису в пятницу" -> ("позвонить Борису", пятница).
    /// Из нескольких фраз берётся последняя: срок обычно говорят в конце. Без понятного срока строка не меняется.
    public static func split(_ text: String, from now: Date, calendar: Calendar = .current) -> (title: String, due: Date?, phrase: String?) {
        let ns = text as NSString
        let found = phrases.flatMap { $0.matches(in: text, range: NSRange(location: 0, length: ns.length)) }
            .map(\.range)
            .sorted { $0.location != $1.location ? $0.location > $1.location : $0.length > $1.length }
        for r in found {
            let phrase = ns.substring(with: r)
            guard let day = resolve(phrase.replacingOccurrences(of: "-му", with: "-го"), from: now, calendar: calendar) else { continue }
            let rest = ns.replacingCharacters(in: r, with: " ")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .replacingOccurrences(of: " ,", with: ",")
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",.;:-")))
            return (rest.isEmpty ? text.trimmingCharacters(in: .whitespaces) : rest, day, phrase)
        }
        return (text.trimmingCharacters(in: .whitespaces), nil, nil)
    }
}
