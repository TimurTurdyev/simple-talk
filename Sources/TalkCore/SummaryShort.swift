import Foundation

extension Summary {
    /// Разделы, которые пишет выжимка: по ним видно, что текст разбит на разделы, а не написан руками.
    static let known = ["Коротко", "Пересказ", "Договорились", "Решили не делать", maybeAgreed, "Не решили", "Цифры"]
    static let shown = ["Коротко", "Договорились", maybeAgreed]

    /// Выжимка для показа: только "Коротко", "Договорились" и "Возможно, договорились". В хранилище она полная -
    /// на нее опираются темы, подготовка и итог недели. Текст без известных разделов остается как есть.
    public static func short(_ text: String) -> String {
        var blocks: [(title: String?, lines: [String])] = [(nil, [])]
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                blocks.append((line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).lowercased(), [raw]))
            } else {
                blocks[blocks.count - 1].lines.append(raw)
            }
        }
        let known = Set(Self.known.map { $0.lowercased() }), shown = Set(Self.shown.map { $0.lowercased() })
        guard blocks.contains(where: { $0.title.map(known.contains) == true }) else { return text }
        return blocks.filter { b in b.title.map(shown.contains) ?? true }
            .flatMap(\.lines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
