import Foundation

/// Пометка пользователя: по ходу созвона (с секундой записи) или к готовому разговору и человеку (без неё).
public struct Note: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// Секунда записи, когда пометку начали писать; nil - пометка не привязана ко времени.
    public var at: Double?
    public var text: String
    /// Что дописал помощник по тому, что прозвучало рядом; nil - ещё не дописывал.
    public var enhanced: String?
    public var created: Date
    /// Последняя правка текста: при обмене с телефоном побеждает более поздняя.
    public var updated: Date?

    public init(id: String = UUID().uuidString, at: Double? = nil, text: String, enhanced: String? = nil, created: Date = Date(),
                updated: Date? = nil) {
        self.id = id
        self.at = at
        self.text = text
        self.enhanced = enhanced
        self.created = created
        self.updated = updated
    }

    public var changed: Date { updated ?? created }
}

public enum Notes {
    /// К какой реплике относится пометка: к той, что звучала, когда её начали писать.
    /// Пометка раньше первой реплики - к первой; без времени - никуда.
    public static func place(_ notes: [Note], in replies: [Reply]) -> [Int: [Note]] {
        guard !replies.isEmpty else { return [:] }
        var out: [Int: [Note]] = [:]
        for n in notes.sorted(by: { ($0.at ?? 0) < ($1.at ?? 0) }) {
            guard let at = n.at else { continue }
            let i = replies.lastIndex { $0.start <= at } ?? 0
            out[i, default: []].append(n)
        }
        return out
    }

    /// Что звучало вокруг пометки: обычно её пишут вдогонку сказанному, поэтому окно больше назад, чем вперёд.
    public static func window(_ segs: [Seg], at: Double, before: Double = 75, after: Double = 20) -> [Reply] {
        Format.replies(segs).filter { $0.end >= at - before && $0.start <= at + after }
    }
}

extension Prompts {
    public static let enhanceSystem = PromptTexts.text("enhanceSystem")

    /// Пометка и фрагмент разговора с таймкодами.
    public static func enhance(_ note: Note, window: [Reply]) -> String {
        let lines = window.map { "[\(Format.clock($0.start))] \(Format.speaker($0.speaker))\($0.text)" }.joined(separator: "\n")
        return "Пометка (написана в \(Format.clock(note.at ?? 0))): \(note.text)\n\nФрагмент:\n\(lines)"
    }

    /// Ответ "нет" или пустой - дописывать нечего.
    public static func acceptEnhanced(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Модель иногда приписывает время и к отказу: "нет [0:40]".
        let bare = t.replacing(/\[[\d:,\s]*\]/, with: "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".! "))
        return bare.isEmpty || bare == "нет" ? nil : t
    }
}
