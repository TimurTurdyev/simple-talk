import TalkCore

/// Выжимка по репликам: короткий разговор - одним вызовом и вторым таким же для проверки "Договорились"; встреча
/// от 25 минут - по частям около 15 минут, списки и пересказы частей сводятся без модели, "Коротко" всего
/// разговора - ещё одним коротким вызовом.
enum Summarizer {
    /// stopAfter - нужен только этот раздел ответа: вызов обрывается, как только начат следующий.
    typealias Ask = @Sendable (_ system: String, _ prompt: String, _ maxTokens: Int, _ stopAfter: String?) async throws -> String

    static func write(_ t: Transcript, ask: Ask, progress: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let parts = Summary.parts(t.segments, duration: t.duration)
        var texts: [String] = []
        for (k, part) in parts.enumerated() {
            if parts.count > 1 { progress?("пишу выжимку: часть \(k + 1) из \(parts.count)") }
            let said = Prompts.summary(part.segs)
            let text = Prompts.checkNumbers(try await ask(Prompts.summarySystem, said, 2048, nil), against: said)
            texts.append(Prompts.dropEmpty(Prompts.dropRepeats(text)))
        }
        guard texts.count > 1 else {
            return Prompts.dropNoDecisions(try await confirmed(texts[0], said: Prompts.summary(parts[0].segs), ask: ask, progress: progress))
        }
        progress?("свожу выжимку")
        let lists = Summary.merge(texts)
        let items = lists.flatMap(\.items)
        let at = Summary.times(items, in: Format.replies(t.segments), of: t.segments)
        let times = Dictionary(zip(items, at).compactMap { i, t in t.map { (i, $0) } }, uniquingKeysWith: { a, _ in a })
        let short = try await ask(Prompts.summaryShortSystem, Summary.shortPrompt(texts), 300, nil)
        return Prompts.dropNoDecisions(Prompts.dropEmpty(Summary.join(short: short, parts: parts, texts: texts, lists: lists, times: times)))
    }

    /// Второй прогон того же вызова проверяет "Договорились": пункт, которого он не повторил, верен вдвое реже.
    /// На длинных встречах сигнал слабее, там без него. Не удался второй вызов - выжимка как есть.
    /// Из второго прогона нужен один раздел: на "Не решили" и "Цифры" он не тратится, это пятая часть его времени.
    private static func confirmed(_ text: String, said: String, ask: Ask, progress: (@Sendable (String) -> Void)?) async throws -> String {
        guard !Summary.section(text, "Договорились").isEmpty else { return text }
        progress?("проверяю договорённости")
        let second: String
        do {
            second = try await ask(Prompts.summarySystem, said, 2048, "Договорились")
        } catch {
            if Task.isCancelled { throw error }
            return text
        }
        return Summary.confirm(text, by: Prompts.dropRepeats(second))
    }
}
