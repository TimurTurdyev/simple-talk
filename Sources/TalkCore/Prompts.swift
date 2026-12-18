import Foundation

/// Подсказки для выжимки.
public enum Prompts {
    public static let summarySystem = PromptTexts.text("summarySystem")
    /// "Коротко" всего разговора по строкам "Коротко" его частей.
    public static let summaryShortSystem = PromptTexts.text("summaryShortSystem")

    /// Убирает из раздела "Цифры" строки с числом, которого в разговоре не было: модель дописывает нули
    /// ("от 12" -> "12 500") и пересчитывает.
    public static func checkNumbers(_ summary: String, against text: String) -> String {
        let said = Set(numbers(text))
        var out: [String] = []
        var inNumbers = false
        for line in summary.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("## ") {
                if inNumbers, out.last?.hasPrefix("## Цифры") == true { out.removeLast() }
                inNumbers = line.hasPrefix("## Цифры")
            } else if inNumbers, !numbers(line).allSatisfy(said.contains) {
                continue
            }
            out.append(line)
        }
        if inNumbers, let i = out.lastIndex(where: { $0.hasPrefix("## Цифры") }), out[(i + 1)...].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            out.removeSubrange(i...)
        }
        return out.joined(separator: "\n")
    }

    /// Убирает разделы, где модель вместо пропуска написала "-", "нет", "ничего" или "нет нерешенных вопросов".
    public static func dropEmpty(_ summary: String) -> String {
        var out: [String] = []
        var section: [String] = []
        func filler(_ item: String) -> Bool {
            let l = item.lowercased().replacingOccurrences(of: "ё", with: "е").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return ["нет", "ничего", "ничего конкретного", "нет нерешенных вопросов", "нет открытых вопросов", "нет открытых задач"].contains(l)
        }
        func flush() {
            let body = section.dropFirst().map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-•*. ").union(.whitespaces)) }
            if section.first?.hasPrefix("## ") != true || body.contains(where: { !$0.isEmpty && !filler($0) }) {
                out += section
            }
            section = []
        }
        for line in summary.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("## ") { flush() }
            section.append(line)
        }
        flush()
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Убирает повтор строки внутри раздела: модель поменьше заикается на пунктах списка, а то и уходит в петлю,
    /// пока воркер её не оборвёт. Остаётся первая строка.
    public static func dropRepeats(_ summary: String) -> String {
        var seen: Set<String> = []
        var out: [String] = []
        for line in summary.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("## ") {
                seen = []
            } else {
                let key = line.trimmingCharacters(in: CharacterSet(charactersIn: "-•*. ").union(.whitespaces)).lowercased()
                if !key.isEmpty, !seen.insert(key).inserted { continue }
            }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    /// Убирает из "Коротко" фразу "разговор завершился без конкретных решений", когда в "Договорились" есть пункты:
    /// модель пишет её по шаблону в каждой пятой выжимке, а список при этом верен. "Без решений по оплате" остаётся.
    public static func dropNoDecisions(_ summary: String) -> String {
        guard !Summary.section(summary, "Договорились").isEmpty || !Summary.section(summary, Summary.maybeAgreed).isEmpty else { return summary }
        let claim = /^(разговор|обсуждение|встреча|созвон|беседа)\s+(завершил|закончил|прош)\w*\s+без\s+(принятия\s+)?((конкретн|окончательн|чётк|четк|определённ|определенн)\w*\s+|каких-либо\s+)?(решени[йя]|договорённост\w*|договоренност\w*|итог\w*)(?!\s+по\s)/
            .ignoresCase()
        var out: [String] = []
        var inShort = false
        for line in summary.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("#") {
                inShort = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).lowercased() == "коротко"
            } else if inShort, !line.trimmingCharacters(in: .whitespaces).isEmpty {
                let kept = line.matches(of: /[^.!?]+[.!?]*/).map { String($0.output).trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && !$0.contains(claim) }
                if kept.isEmpty { continue }
                out.append(kept.joined(separator: " "))
                continue
            }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    /// Числа текста без пробелов внутри: "12 500" и "12500" - одно число.
    static func numbers(_ text: String) -> [String] {
        text.matches(of: /\d(?:[\d\u{00A0} ]*\d)?/).map { String($0.output).filter(\.isNumber) }
    }

    /// Текст разговора для выжимки.
    public static func summary(_ segs: [Seg]) -> String {
        Format.replies(segs).map { "\(Format.speaker($0.speaker))\($0.text)\n" }.joined()
    }
}
