import Foundation

extension Summary {
    public static let maybeAgreed = "Возможно, договорились"
    /// Пункт первого прогона есть и во втором: сходство кусочков слов не ниже этого.
    static let confirmedFrom = 0.3

    /// "Договорились" с проверкой вторым прогоном того же вызова: пункт, которого второй прогон не повторил, верен
    /// вдвое реже (56% против 90%) и уходит в "Возможно, договорились" сразу за "Договорились" и "Решили не делать".
    /// Пункты только второго прогона не добавляются; без подтверждённых "Договорились" не пишется.
    public static func confirm(_ summary: String, by second: String) -> String {
        let agreed = section(summary, "Договорились")
        guard !agreed.isEmpty else { return summary }
        let others = section(second, "Договорились").map { grams($0.trimmingCharacters(in: CharacterSet(charactersIn: " ."))) }
        let kept = Set(agreed.filter { item in
            let w = tfidf([grams(item.trimmingCharacters(in: CharacterSet(charactersIn: " .")))] + others)
            return w.dropFirst().contains { dot(w[0], $0) >= confirmedFrom }
        })
        var blocks: [(title: String, lines: [String])] = [(title: "", lines: [])]
        for raw in summary.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                blocks.append((title: line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).lowercased(), lines: [raw]))
            } else {
                blocks[blocks.count - 1].lines.append(raw)
            }
        }
        guard let i = blocks.firstIndex(where: { $0.title == "договорились" }) else { return summary }
        let maybe = agreed.filter { !kept.contains($0) }
        var at = i + 1
        if at < blocks.count, blocks[at].title == "решили не делать" { at += 1 }
        if !maybe.isEmpty { blocks.insert((title: "", lines: ["## \(maybeAgreed)"] + maybe.map { "- \($0)" } + [""]), at: at) }
        let confirmed = agreed.filter(kept.contains)
        if confirmed.isEmpty {
            blocks.remove(at: i)
        } else {
            blocks[i].lines = ["## Договорились"] + confirmed.map { "- \($0)" } + [""]
        }
        return blocks.flatMap(\.lines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
