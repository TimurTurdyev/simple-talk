import Foundation

/// О каких записях вопрос, если в нём названо время: "в последнем звонке", "вчера обсуждали".
/// Без этого поиск по смыслу берёт похожие места из любых записей и отвечает не про тот разговор.
public enum AskScope: Equatable, Sendable {
    case all
    /// Самая свежая запись; calls - только звонки и созвоны, без диктофона.
    case latest(calls: Bool)
    case day(Date)

    public static func of(_ question: String, now: Date = Date(), calendar: Calendar = .current) -> AskScope {
        let q = question.lowercased().replacingOccurrences(of: "ё", with: "е")
        let talk = ["звон", "разговор", "встреч", "говорил", "обсужд", "диктофон", "запис"].contains { q.contains($0) }
        guard talk else { return .all }
        if q.contains("последн") || q.contains("недавн") {
            let calls = q.contains("звон") || q.contains("созвон") || q.contains("встреч")
            return .latest(calls: calls)
        }
        // "До вчера" и "к сегодня" - это сроки, а не день разговора.
        if q.contains("позавчера") { return calendar.date(byAdding: .day, value: -2, to: calendar.startOfDay(for: now)).map(AskScope.day) ?? .all }
        if q.contains("вчера"), !q.contains("до вчера") { return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)).map(AskScope.day) ?? .all }
        if q.contains("сегодня"), !q.contains("до сегодня"), !q.contains("к сегодня") { return .day(calendar.startOfDay(for: now)) }
        return .all
    }
}
